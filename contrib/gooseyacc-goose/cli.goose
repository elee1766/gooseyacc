import std;
import os;
import gooseyacc_goose from ".";

struct BenchFile {
    src: u8[>..] = [],
}

struct ParJob {
    blob:   u8[],
    starts: i64[],
    ends:   i64[],
    iters:  i64,
    use_scan: bool,
}

struct ParRes {
    files:  i64,
    nodes:  i64,
    bytes:  i64,
    chk:    u64,
}

fn parse_one(s: const u8[:], ast: gooseyacc_goose::GooseAst&, use_scan: bool) -> bool, u8[..128] {
    if use_scan { return gooseyacc_goose::parse_goose(s, ast); }
    return gooseyacc_goose::parse_goose_noscan(s, ast);
}

thread_fn goose_worker() {
    let job = qget<ParJob>();
    var total_nodes: i64 = 0;
    var total_files: i64 = 0;
    var total_bytes: i64 = 0;
    var chk: u64 = 0;
    for _ in job.iters {
        for i in 0..job.starts.len {
            let s = job.blob[job.starts[i]..job.ends[i]];
            var ast = gooseyacc_goose::GooseAst { .. };
            let ok, _ = parse_one(s, ast, job.use_scan);
            assert(ok);
            total_nodes += ast.nodes.len;
            total_files += 1;
            total_bytes += s.len;
            if ast.roots.len > 0 {
                chk += gooseyacc_goose::walk_goose(ast.roots[0]);
            }
        }
    }
    qput(ParRes { files: total_files, nodes: total_nodes, bytes: total_bytes, chk: chk });
}

fn load_manifest(manifest_path: const u8[:], blob: u8[>..]&, starts: i64[>..]&, ends: i64[>..]&) -> i64 {
    var mtxt: u8[>..] = [];
    guard read_file(manifest_path, mtxt) else {
        write_stderr("cannot read manifest\n");
        exit(2);
    }
    var count: i64 = 0;
    var i: i64 = 0;
    while i < mtxt.len {
        var j = i;
        while j < mtxt.len && mtxt[j] != '\n' && mtxt[j] != '\r' { j += 1; }
        if j > i {
            let fpath = mtxt[i..j];
            let s0 = blob.len;
            var fbuf: u8[>..] = [];
            guard read_file(fpath, fbuf) else {
                write_stderr("cannot read corpus file\n");
                exit(2);
            }
            blob.append(fbuf);
            starts.push(s0);
            ends.push(blob.len);
            count += 1;
        }
        i = j + 1;
    }
    return count;
}

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var failed: i64 = 0;
        var total_nodes: i64 = 0;
        var total_decls: i64 = 0;
        for fi in 2..argv.len {
            var src: u8[>..] = [];
            guard read_file(argv[fi], src) else {
                write_stderr("cannot read file: ");
                write_stderr(argv[fi]);
                write_stderr("\n");
                exit(2);
            }
            var ast = gooseyacc_goose::GooseAst { .. };
            let ok, err = gooseyacc_goose::parse_goose(src, ast);
            if !ok {
                if argv.len == 3 {
                    write_stderr("ERR: ");
                    write_stderr(err);
                    write_stderr("\n");
                } else {
                    write_stderr("FAIL ");
                    write_stderr(argv[fi]);
                    write_stderr(": ");
                    write_stderr(err);
                    write_stderr("\n");
                }
                failed += 1;
            } else {
                total_nodes += ast.nodes.len;
                total_decls += ast.decls;
            }
        }
        if failed > 0 { exit(1); }
        if argv.len == 3 {
            print("OK nodes=", total_nodes, " decls=", total_decls, "\n");
        } else {
            print("OK files=", argv.len - 2, " nodes=", total_nodes, " decls=", total_decls, "\n");
        }
        return;
    }

    if argv.len >= 3 && (argv[1] == "--bench" || argv[1] == "--bench-noscan") {
        let use_scan = argv[1] == "--bench";
        var iters: i64 = 20;
        if argv.len >= 4 { let v, ok = parse_int(argv[3]); if ok { iters = v; } }

        var blob: u8[>..] = [];
        var starts: i64[>..] = [];
        var ends: i64[>..] = [];
        let nfiles = load_manifest(argv[2], blob, starts, ends);

        // Warmup + verify every file
        var nodes_per_iter: i64 = 0;
        for i in 0..starts.len {
            let s = blob[starts[i]..ends[i]];
            var ast = gooseyacc_goose::GooseAst { .. };
            let ok, err = parse_one(s, ast, use_scan);
            if !ok {
                write_stderr("parse failed on file idx=");
                write_stderr(str(i, ": ", err, "\n"));
                exit(1);
            }
            nodes_per_iter += ast.nodes.len;
        }

        // Timed parse loop (in-process, excludes startup & file I/O)
        let t0 = clock_ns();
        var total_nodes: i64 = 0;
        for _ in iters {
            for i in 0..starts.len {
                let s = blob[starts[i]..ends[i]];
                var ast = gooseyacc_goose::GooseAst { .. };
                let ok, _ = parse_one(s, ast, use_scan);
                assert(ok);
                total_nodes += ast.nodes.len;
            }
        }
        let dt_ms = (clock_ns() - t0) / 1000000.0 / iters;
        let mbps = (blob.len / (1024.0 * 1024.0)) / (dt_ms / 1000.0);

        // Also time AST walk + measure persistent live arena bytes for the entire corpus
        var all_ast = gooseyacc_goose::GooseAst { .. };
        for i in 0..starts.len {
            let s = blob[starts[i]..ends[i]];
            let ok, _ = parse_one(s, all_ast, use_scan);
            assert(ok);
        }
        var walk_out: u64[>..] = [];
        walk_out.resize(all_ast.roots.len, 0);
        let tw0 = clock_ns();
        var chk: u64 = 0;
        for _ in iters {
            for r in all_ast.roots {
                chk += gooseyacc_goose::walk_goose(r);
            }
        }
        let tw_ms = (clock_ns() - tw0) / 1000000.0 / iters;

        let tag = if use_scan { "gooseyacc (%scan SIMD)" } else { "gooseyacc (scalar lex)" };
        print(tag, ": ", dt_ms, " ms/iter (", mbps, " MB/s, files=", nfiles,
              ", bytes=", blob.len, ", nodes=", nodes_per_iter, ", walk=", tw_ms, " ms/iter)\n");
        let _ = total_nodes;
        let _ = chk;
        return;
    }

    if argv.len >= 3 && argv[1] == "--par" {
        var iters: i64 = 20;
        if argv.len >= 4 { let v, ok = parse_int(argv[3]); if ok { iters = v; } }
        var nthreads: i64 = 8;
        if argv.len >= 5 { let v, ok = parse_int(argv[4]); if ok { nthreads = v; } }
        var use_scan = true;
        if argv.len >= 6 && argv[5] == "0" { use_scan = false; }

        var blob: u8[>..] = [];
        var starts: i64[>..] = [];
        var ends: i64[>..] = [];
        let nfiles = load_manifest(argv[2], blob, starts, ends);

        // Shard files round-robin across `nthreads` workers
        let t0 = clock_ns();
        var workers: i64 = 0;
        for w in 0..nthreads {
            var w_blob: u8[>..] = [];
            var w_starts: i64[>..] = [];
            var w_ends: i64[>..] = [];
            var idx = w;
            while idx < starts.len {
                let s0 = w_blob.len;
                w_blob.append(blob[starts[idx]..ends[idx]]);
                w_starts.push(s0);
                w_ends.push(w_blob.len);
                idx += nthreads;
            }
            if w_starts.len > 0 {
                qput(ParJob { blob: copy(w_blob), starts: copy(w_starts), ends: copy(w_ends), iters: iters, use_scan: use_scan });
                let _ = thread_spawn(goose_worker);
                workers += 1;
            }
        }
        var total_nodes: i64 = 0;
        var total_bytes: i64 = 0;
        var chk: u64 = 0;
        for _ in 0..workers {
            let r = qget<ParRes>();
            total_nodes += r.nodes;
            total_bytes += r.bytes;
            chk += r.chk;
        }
        let dt_ms = (clock_ns() - t0) / 1000000.0 / iters;
        let mbps = (blob.len / (1024.0 * 1024.0)) / (dt_ms / 1000.0);
        print("gooseyacc par (", workers, " threads): ", dt_ms, " ms/iter (", mbps, " MB/s, files=",
              nfiles, ", bytes=", blob.len, ", nodes=", total_nodes / iters, ")\n");
        let _ = total_bytes;
        let _ = chk;
        return;
    }

    // Default: offline smoke test (called by `test.sh`)
    let sample = """
namespace demo;
import std;
import foo.bar from "github.com/example/pkg";

root struct Pool<T> {
    items: T..[>..] = [],
    pad 8,
}

enum Msg<T> {
    Empty,
    Data { val: T, next: Msg<T>..&<u32>? },
}

fn requires(requires: i64) -> r: i64 requires requires > 0 ensures r >= requires {
    const for <U> in types<> { let _ = 0; }
    const if same<i64, i64> {
        let x = [1, 2, 3];
        let y = x[^2..];
        let _ = y;
    }
    requires
}

coro fn stepper(c: i64) -> i64 yield i64 resume i64 {
    let a = yield c;
    return yield (a + 1);
}

fn main() {
    let p = Pool<i64> { .. };
    let v = (if true { 1 } else { 2 }) + 3;
    let f = { a, b: i64 => a + b };
    par simd for i in 0..16 {
        let _ = i;
    }
    let _ = p;
    let _ = v;
    let _ = f;
}
""";
    var ast = gooseyacc_goose::GooseAst { .. };
    let ok, err = gooseyacc_goose::parse_goose(sample, ast);
    assert(ok && ast.roots.len == 1 && ast.decls == 8);
    assert(gooseyacc_goose::walk_goose(ast.roots[0]) > 0);
    var pw: u64[1] = [0];
    gooseyacc_goose::par_walk_goose(ast.roots, pw);
    assert(pw[0] == gooseyacc_goose::walk_goose(ast.roots[0]));
    let rest, rok = from_bytes<gooseyacc_goose::GNode..[>..]>(to_bytes(ast.nodes));
    assert(rok && rest.len == ast.nodes.len);

    // Invalid syntax rejection checks
    for bad in ["fn (", "struct { a: i64 }", "fn f() { let = 1; }", "fn f() { if x }"] {
        var bast = gooseyacc_goose::GooseAst { .. };
        let bok, _ = gooseyacc_goose::parse_goose(bad, bast);
        assert(!bok && bast.diagnostics.len >= 1);
    }

    // 1. Full lossless AST metadata + exact spans + LineIndex
    let rich_src = """
namespace demo;
namespace d = demo;
import .sub.mod from "pkg/x";
root struct S<T> { let a: u32 = 1, const b: u8[..16], pad 8 }
enum E<T> { Unit, Pay { x: T } }
inline checkfree pure deprecated "old" fn f<T, i64 N>(var x: distinct T = 0) -> res: i64 requires x > 0 ensures res >= 0 {
    reusable[] var r .= x;
    reduce var acc: i64 = 0;
    const assert 1 == 1, "ok";
    const for <F> in fields<S> { let _ = 0; }
    let eb = block { 42 };
    par simd for &v: i32, idx in 0..16 { let _ = idx; }
    let s = S { a: 1, .. };
    let arr1 = [0; 16];
    let arr2 = [..32];
    match eb {
        Pay &p => p,
        0..10 => 1,
        _ => 0,
    }
}
coro fn co() -> i64 yield i64 resume i64 {
    let _ = yield as (A, B);
    0
}
extern "C" { pure fn c_add(a: i32, b: i32) -> i32 = "add"; }
type ComplexTy = linear const u8[>..<];
type PoolRef = S&<u32 in pool>?;
type IdxUpto = u32 upto arr;
""";
    var rast = gooseyacc_goose::GooseAst { .. };
    let rok_rich, _ = gooseyacc_goose::parse_goose(rich_src, rast);
    assert(rok_rich && rast.roots.len == 1 && rast.diagnostics.len == 0);
    let lidx = gooseyacc_goose::build_line_index(rich_src);

    var saw_ns_alias = false;
    var saw_rel_import = false;
    var saw_struct_meta = false;
    var saw_enum_meta = false;
    var saw_fn_meta = false;
    var saw_coro_meta = false;
    var saw_extern_blk = false;
    var saw_qual_ty = false;
    var saw_pool_ref = false;
    var saw_idx_upto = false;

    // Walk top-level decl list and verify every preserved AST detail + span
    var cur: const gooseyacc_goose::GNode..? = rast.roots[0];
    while cur {
        var item: const gooseyacc_goose::GNode..? = cur;
        var next_cur: const gooseyacc_goose::GNode..? = null;
        match cur {
            List &ls => { item .= ls.item; next_cur .= ls.next; },
            _ => {},
        }
        if item {
            let loc = gooseyacc_goose::node_loc(lidx, item);
            assert(loc.start_line >= 1 && loc.end_line >= loc.start_line);
            match item {
                NsDecl &x => {
                    let at = x.alias_target;
                    if at {
                        assert(gooseyacc_goose::node_text(rich_src, x.name) == "d");
                        assert(gooseyacc_goose::node_text(rich_src, at) == "demo");
                        saw_ns_alias = true;
                    }
                },
                ImportDecl &x => {
                    let pk = x.pkg;
                    assert(x.is_relative && pk != null);
                    if pk { assert(gooseyacc_goose::str_lit_text(rast, pk) == "pkg/x"); }
                    saw_rel_import = true;
                },
                StructDecl &x => {
                    assert(x.is_root && x.ty_params != null && x.fields != null);
                    let fblk = x.fields;
                    if fblk {
                        match fblk {
                            Block &b => {
                                var fc: const gooseyacc_goose::GNode..? = b.stmts;
                                var fbits: u8 = 0;
                                while fc {
                                    var fi: const gooseyacc_goose::GNode..? = fc;
                                    var fnx: const gooseyacc_goose::GNode..? = null;
                                    match fc { List &ls => { fi .= ls.item; fnx .= ls.next; }, _ => {} }
                                    if fi {
                                        match fi {
                                            FieldDecl &fd => {
                                                fbits |= fd.flags;
                                                if (fd.flags & gooseyacc_goose::FIELD_PAD) != 0 {
                                                    let dv = fd.default_val;
                                                    assert(dv != null);
                                                    if dv { match dv { IntLit &il => assert(il.val == 8), _ => assert(false) } }
                                                }
                                            },
                                            _ => assert(false),
                                        }
                                    }
                                    fc .= fnx;
                                }
                                assert(fbits == (gooseyacc_goose::FIELD_LET | gooseyacc_goose::FIELD_CONST | gooseyacc_goose::FIELD_PAD));
                            },
                            _ => assert(false),
                        }
                    }
                    saw_struct_meta = true;
                },
                EnumDecl &x => {
                    assert(x.ty_params != null && x.variants != null);
                    var vc: const gooseyacc_goose::GNode..? = x.variants;
                    var ucnt: i32 = 0;
                    var pcnt: i32 = 0;
                    while vc {
                        var vi: const gooseyacc_goose::GNode..? = vc;
                        var vnx: const gooseyacc_goose::GNode..? = null;
                        match vc { List &ls => { vi .= ls.item; vnx .= ls.next; }, _ => {} }
                        if vi {
                            match vi {
                                EnumVariant &ev => { if ev.fields != null { pcnt += 1; } else { ucnt += 1; } },
                                _ => assert(false),
                            }
                        }
                        vc .= vnx;
                    }
                    assert(ucnt == 1 && pcnt == 1);
                    saw_enum_meta = true;
                },
                FnDecl &x => {
                    let fname = gooseyacc_goose::node_text(rich_src, x.name);
                    if fname == "f" {
                        let want_mods = gooseyacc_goose::MOD_INLINE | gooseyacc_goose::MOD_CHECKFREE
                            | gooseyacc_goose::MOD_PURE | gooseyacc_goose::MOD_DEPRECATED;
                        assert(x.mods == want_mods);
                        assert(x.ty_params != null && x.params != null && x.ret != null);
                        assert(x.contracts != null && x.attr_clauses != null && x.body != null);
                        let ret_n = x.ret;
                        if ret_n {
                            match ret_n {
                                NamedRet &nr => {
                                    let rn = nr.name;
                                    assert(rn != null);
                                    if rn { assert(gooseyacc_goose::node_text(rich_src, rn) == "res"); }
                                },
                                _ => assert(false),
                            }
                        }
                        let body_n = x.body;
                        if body_n {
                            match body_n {
                                Block &b => { assert(b.stmts != null && !b.is_early); },
                                _ => assert(false),
                            }
                        }
                        saw_fn_meta = true;
                    } else if fname == "co" {
                        assert((x.mods & gooseyacc_goose::MOD_CORO) != 0 && x.coro != null);
                        let body_n = x.body;
                        assert(body_n != null);
                        if body_n {
                            match body_n {
                                Block &b => { assert(b.stmts != null && b.tail != null && !b.is_early); },
                                _ => assert(false),
                            }
                        }
                        saw_coro_meta = true;
                    }
                },
                ExternBlk &x => {
                    assert(gooseyacc_goose::str_lit_text(rast, x.abi) == "C" && x.members != null);
                    saw_extern_blk = true;
                },
                TypeAlias &x => {
                    let aname = gooseyacc_goose::node_text(rich_src, x.name);
                    if aname == "ComplexTy" {
                        match x.ty {
                            TypeNode &tn => {
                                assert(tn.kind == gooseyacc_goose::TY_QUAL && tn.sub == (gooseyacc_goose::QUAL_LINEAR | gooseyacc_goose::QUAL_CONST));
                                saw_qual_ty = true;
                            },
                            _ => assert(false),
                        }
                    } else if aname == "PoolRef" {
                        match x.ty {
                            TypeNode &tn => {
                                assert(tn.kind == gooseyacc_goose::TY_OPT);
                                let inn = tn.inner;
                                if inn {
                                    match inn {
                                        TypeNode &p => assert(p.kind == gooseyacc_goose::TY_POOL_REF && p.sub == gooseyacc_goose::PRIM_U32),
                                        _ => assert(false),
                                    }
                                }
                                saw_pool_ref = true;
                            },
                            _ => assert(false),
                        }
                    } else if aname == "IdxUpto" {
                        match x.ty {
                            TypeNode &tn => {
                                assert(tn.kind == gooseyacc_goose::TY_INDEX_UPTO && tn.sub == gooseyacc_goose::PRIM_U32);
                                saw_idx_upto = true;
                            },
                            _ => assert(false),
                        }
                    }
                },
                _ => {},
            }
        }
        cur .= next_cur;
    }
    assert(saw_ns_alias && saw_rel_import && saw_struct_meta && saw_enum_meta
        && saw_fn_meta && saw_coro_meta && saw_extern_blk && saw_qual_ty && saw_pool_ref && saw_idx_upto);

    // 2. Literal decoding & validation (ints, u64 overflow, hex floats, char lits, escapes, """ dedent)
    let iv1, uns1, iok1, _ = gooseyacc_goose::decode_int_lit("1_000_000");
    assert(iok1 && iv1 == 1000000 && !uns1);
    let iv2, uns2, iok2, _ = gooseyacc_goose::decode_int_lit("18446744073709551615");
    assert(iok2 && uns2);
    let iv3, _, iok3, _ = gooseyacc_goose::decode_int_lit("0xDEAD_BEEF");
    assert(iok3 && iv3 == 0xDEADBEEF);
    let iv4, _, iok4, _ = gooseyacc_goose::decode_int_lit("'\\x41'");
    assert(iok4 && iv4 == 65);
    let _, _, bad_i1, _ = gooseyacc_goose::decode_int_lit("1__0");
    assert(!bad_i1);
    let _, _, bad_i2, _ = gooseyacc_goose::decode_int_lit("999999999999999999999");
    assert(!bad_i2);
    let _, _, bad_i3, _ = gooseyacc_goose::decode_int_lit("'ab'");
    assert(!bad_i3);

    let fv1, fok1, _ = gooseyacc_goose::decode_flt_lit("1_2.5e-1");
    assert(fok1 && fv1 > 1.2499 && fv1 < 1.2501);
    let fv2, fok2, _ = gooseyacc_goose::decode_flt_lit("0x1.8p3");
    assert(fok2 && fv2 > 11.9999 && fv2 < 12.0001);
    let _, bad_f1, _ = gooseyacc_goose::decode_flt_lit("0x1.8");
    assert(!bad_f1);

    var sbuf: u8[>..] = [];
    let ml1, sok1, _ = gooseyacc_goose::decode_str_lit("\"a\\nb\\x41\\\\\\\"\"", sbuf);
    assert(sok1 && !ml1 && sbuf == "a\nbA\\\"");
    sbuf.clear();
    let ml2, sok2, _ = gooseyacc_goose::decode_str_lit("\"\"\"\n    hi\n      there\n    \"\"\"", sbuf);
    assert(sok2 && ml2 && sbuf == "hi\n  there");
    sbuf.clear();
    let _, bad_s1, _ = gooseyacc_goose::decode_str_lit("\"\\q\"", sbuf);
    assert(!bad_s1);
    sbuf.clear();
    let _, bad_s2, _ = gooseyacc_goose::decode_str_lit("\"\"\"\n  bad\n    \"\"\"", sbuf);
    assert(!bad_s2);

    // Lexical errors caught during full parse
    for bad_lit in ["fn f() { let x = 1__0; }", "fn f() { let s = \"\\q\"; }", "fn f() { /* unterminated }", "fn f() { let c = 'ab'; }"] {
        var last = gooseyacc_goose::GooseAst { .. };
        let lok, _ = gooseyacc_goose::parse_goose(bad_lit, last);
        assert(!lok && last.diagnostics.len >= 1 && last.diagnostics[0].line >= 1);
    }

    // 3. Multi-error recovery + opening-delimiter note + LSP incomplete-`.` recovery
    let multi_err = "fn ok1() -> i64 { 1 }\nlet = ;\nfn ok2() -> i64 {\n  let = 1;\n  let y = 2;\n  y\n}\n";
    var mast = gooseyacc_goose::GooseAst { .. };
    let mok, _ = gooseyacc_goose::parse_goose(multi_err, mast);
    assert(!mok && mast.diagnostics.len >= 2 && mast.decls >= 2);

    let unclosed = "fn f() {\n  let x = (1 + 2;\n}\n";
    var uast = gooseyacc_goose::GooseAst { .. };
    let uok, _ = gooseyacc_goose::parse_goose(unclosed, uast);
    assert(!uok && uast.diagnostics.len >= 1);
    var saw_note = false;
    for d in uast.diagnostics {
        if d.note_msg.len > 0 && d.note_line >= 1 { saw_note = true; }
    }
    assert(saw_note);

    let lsp_src = "fn f(x: S) { let y = x.; let z = 1; }";
    var lsp_ast = gooseyacc_goose::GooseAst { .. };
    let lsp_ok, _ = gooseyacc_goose::parse_goose_lsp(lsp_src, lsp_ast);
    assert(!lsp_ok && lsp_ast.roots.len == 1 && lsp_ast.diagnostics.len >= 1);

    // 4. Interner + ModuleInfo + ModuleGraph (resolution, topo order, cycle detection)
    var it = gooseyacc_goose::Interner { .. };
    let id1 = gooseyacc_goose::intern(it, "alpha");
    let id2 = gooseyacc_goose::intern(it, "beta");
    let id3 = gooseyacc_goose::intern(it, "alpha");
    assert(id1 == id3 && id1 != id2);
    assert(gooseyacc_goose::intern_lookup(it, "beta") == id2);
    assert(gooseyacc_goose::intern_lookup(it, "missing") == -1);
    assert(gooseyacc_goose::intern_str(it, id1) == "alpha");

    var mg = gooseyacc_goose::ModuleGraph { .. };
    var ma1 = gooseyacc_goose::GooseAst { .. };
    var ma2 = gooseyacc_goose::GooseAst { .. };
    var ma3 = gooseyacc_goose::GooseAst { .. };
    let m_app, ok_a = gooseyacc_goose::graph_add_module(mg, it, "app", "import mid;\nimport std;\nfn main() { mid::run(); }\n", ma1);
    let m_mid, ok_m = gooseyacc_goose::graph_add_module(mg, it, "mid", "namespace mid;\nimport leaf;\nfn run() { leaf::hi(); }\n", ma2);
    let m_leaf, ok_l = gooseyacc_goose::graph_add_module(mg, it, "leaf", "namespace leaf;\nfn hi() { const if true { let _ = 1; } }\n", ma3);
    assert(ok_a && ok_m && ok_l);
    gooseyacc_goose::graph_resolve_imports(mg);
    assert(mg.edges.len == 2 && mg.unresolved.len == 0);
    var order: i32[>..] = [];
    let acyclic = gooseyacc_goose::graph_topo_order(mg, order);
    assert(acyclic && order.len == 3 && order[0] == m_leaf && order[1] == m_mid && order[2] == m_app);

    // Cycle detection
    var cg = gooseyacc_goose::ModuleGraph { .. };
    var ca1 = gooseyacc_goose::GooseAst { .. };
    var ca2 = gooseyacc_goose::GooseAst { .. };
    let _, _ = gooseyacc_goose::graph_add_module(cg, it, "a", "import .b;\nfn fa() {}\n", ca1);
    let _, _ = gooseyacc_goose::graph_add_module(cg, it, "b", "import .a;\nfn fb() {}\n", ca2);
    gooseyacc_goose::graph_resolve_imports(cg);
    var cyc_ord: i32[>..] = [];
    assert(!gooseyacc_goose::graph_topo_order(cg, cyc_ord));

    let _ = err;
    print("gooseyacc-goose smoke + full frontend suite ok (nodes=", ast.nodes.len, ", decls=", ast.decls, ")\n");
}
