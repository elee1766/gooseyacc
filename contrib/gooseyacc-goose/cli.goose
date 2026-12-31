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
        assert(!bok);
    }
    let _ = err;
    print("gooseyacc-goose smoke ok (nodes=", ast.nodes.len, ", decls=", ast.decls, ")\n");
}
