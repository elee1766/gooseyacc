// Grammar-driven 1-pass LL(1) pull cursor generator (`-pull`).
// Recognizes left-recursive list nonterminals and delimited container rules
// from the BNF grammar, checks LL(1) FIRST-set disjointness, and emits
// zero-DOM pull cursor primitives, container iterators (`<p>_each_<list>`),
// and recursive subtree skippers (`<p>_skip_<nt>`).
import .types;
import .lalr;

struct ListInfo {
    is_list:     bool = false,
    allow_empty: bool = false,
    sep_tok:     i32  = 0,
    item_prod:   i32  = 0,
    item_start:  i32  = 0,
    item_len:    i32  = 0,
}

struct ContainerInfo {
    owner_nt:   i32,
    list_nt:    i32,
    open_tok:   i32,
    close_tok:  i32,
    can_empty:  bool,
    full_prod:  i32,
    empty_prod: i32,
}

fn emit_tok_lit(pool: StrPool&, g: Grammar&, sym: i32, dst: u8[>..]&) {
    if sym == 1 {
        dst.push('0');
        return;
    }
    if !g.tokens[sym].noconst {
        dst.append(pool.get(g.tokens[sym].name));
        return;
    }
    let v = g.tokens[sym].value;
    if v >= 32 && v < 127 {
        dst.push('\'');
        if v == '\'' || v == '\\' { dst.push('\\'); }
        dst.push(v as! u8);
        dst.push('\'');
    } else {
        format(dst, v);
    }
}

fn emit_lval_type(g: Grammar&, cfg: Config&, dst: u8[>..]&) {
    if g.has_ref_union { cfg.emit_tok_type(dst); } else { cfg.emit_sym_type(dst); }
}

fn emit_tok_accessor_name(g: Grammar&, cfg: Config&, vname: const u8[:], dst: u8[>..]&) {
    cfg.emit_prefix(dst);
    if g.has_ref_union {
        format(dst, "_tok_as_", vname);
    } else {
        format(dst, "_as_", vname);
    }
}

fn tok_has_payload(pool: StrPool&, g: Grammar&, sym: i32) -> bool {
    guard sym > 0 && sym < NTBASE else { return false; }
    let tid = g.tokens[sym].type_id;
    guard tid > 0 else { return false; }
    return g.is_payload_variant(pool, pool.get(g.types[tid]));
}

fn prod_rhs_len(g: Grammar&, pid: i32) -> i32 {
    return g.prods[pid].len - 2;
}

fn detect_lists(a: Automaton&, g: Grammar&, lists: ListInfo[>..]&) {
    let nnt = g.nnonter() + 1;
    lists.clear();
    for _ in nnt {
        lists.push(ListInfo { .. });
    }
    for nt: i32 in 1..nnt {
        if a.pres_len[nt] != 2 { continue; }
        let p0 = a.pres_data[a.pres_off[nt]];
        let p1 = a.pres_data[a.pres_off[nt] + 1];
        let l0 = prod_rhs_len(g, p0);
        let l1 = prod_rhs_len(g, p1);
        let target = NTBASE + nt;
        let rec0 = l0 >= 1 && g.prod_sym(p0, 1) == target;
        let rec1 = l1 >= 1 && g.prod_sym(p1, 1) == target;
        if rec0 == rec1 { continue; }

        let rec = if rec0 { p0 } else { p1 };
        let base = if rec0 { p1 } else { p0 };
        let rlen = prod_rhs_len(g, rec);
        let blen = prod_rhs_len(g, base);

        // Pattern 1: L -> item | L sep item
        if blen >= 1 && rlen == blen + 2 && g.prod_sym(rec, 2) < NTBASE {
            var same = true;
            for k in 0..blen {
                if g.prod_sym(rec, 3 + k) != g.prod_sym(base, 1 + k) {
                    same = false;
                    break;
                }
            }
            if same {
                lists[nt] = ListInfo {
                    is_list:     true,
                    allow_empty: false,
                    sep_tok:     g.prod_sym(rec, 2),
                    item_prod:   base,
                    item_start:  1,
                    item_len:    blen,
                };
                continue;
            }
        }

        // Pattern 2: L -> item | L item
        if blen >= 1 && rlen == blen + 1 {
            var same = true;
            for k in 0..blen {
                if g.prod_sym(rec, 2 + k) != g.prod_sym(base, 1 + k) {
                    same = false;
                    break;
                }
            }
            if same {
                lists[nt] = ListInfo {
                    is_list:     true,
                    allow_empty: false,
                    sep_tok:     0,
                    item_prod:   base,
                    item_start:  1,
                    item_len:    blen,
                };
                continue;
            }
        }

        // Pattern 3: L -> /* empty */ | L item
        if blen == 0 && rlen >= 2 {
            lists[nt] = ListInfo {
                is_list:     true,
                allow_empty: true,
                sep_tok:     0,
                item_prod:   rec,
                item_start:  2,
                item_len:    rlen - 1,
            };
        }
    }
}

fn detect_containers(a: Automaton&, g: Grammar&, lists: ListInfo[:], containers: ContainerInfo[>..]&, absorbed: bool[>..]&) {
    containers.clear();
    absorbed.clear();
    absorbed.resize(g.nprod(), false);
    let nnt = g.nnonter() + 1;
    for nt: i32 in 1..nnt {
        if lists[nt].is_list { continue; }
        let off = a.pres_off[nt];
        let cnt = a.pres_len[nt];
        for i in 0..cnt {
            let pid = a.pres_data[off + i];
            if prod_rhs_len(g, pid) != 3 { continue; }
            let s1 = g.prod_sym(pid, 1);
            let s2 = g.prod_sym(pid, 2);
            let s3 = g.prod_sym(pid, 3);
            if s1 >= NTBASE || s2 < NTBASE || s3 >= NTBASE { continue; }
            let lnt = s2 - NTBASE;
            if !lists[lnt].is_list { continue; }

            var empty_pid: i32 = -1;
            for j in 0..cnt {
                let epid = a.pres_data[off + j];
                if prod_rhs_len(g, epid) == 2 && g.prod_sym(epid, 1) == s1 && g.prod_sym(epid, 2) == s3 {
                    empty_pid = epid;
                    absorbed[epid] = true;
                    break;
                }
            }
            containers.push(ContainerInfo {
                owner_nt:   nt,
                list_nt:    lnt,
                open_tok:   s1,
                close_tok:  s3,
                can_empty:  empty_pid >= 0 || lists[lnt].allow_empty,
                full_prod:  pid,
                empty_prod: empty_pid,
            });
        }
    }
}

fn prod_first_set(a: Automaton&, bs: BitSets&, g: Grammar&, pid: i32, dst: i32) {
    bs.clear(dst);
    let rlen = prod_rhs_len(g, pid);
    for k in 1..rlen + 1 {
        let sym = g.prod_sym(pid, k);
        if sym < NTBASE {
            bs.set(dst, sym);
            return;
        }
        let c = sym - NTBASE;
        let _ = bs.union_into(dst, a.first_sets[c]);
        if !a.nullable[c] {
            return;
        }
    }
}

fn emit_pull_cursor(a: Automaton&, bs: BitSets&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    var lists:      ListInfo[>..]      = [];
    var containers: ContainerInfo[>..] = [];
    var absorbed:   bool[>..]          = [];
    detect_lists(a, g, lists);
    detect_containers(a, g, lists, containers, absorbed);

    // Check LL(1) disjointness for every non-list nonterminal
    let nnt = g.nnonter() + 1;
    let ntok = g.ntokens();
    let seen = bs.alloc();
    let cur = bs.alloc();
    var ll_conflicts: i32 = 0;

    for nt: i32 in 1..nnt {
        if lists[nt].is_list { continue; }
        bs.clear(seen);
        let off = a.pres_off[nt];
        let cnt = a.pres_len[nt];
        for i in 0..cnt {
            let pid = a.pres_data[off + i];
            if absorbed[pid] { continue; }
            prod_first_set(a, bs, g, pid, cur);
            for tk: i32 in 1..ntok + 1 {
                if bs.has(cur, tk) && bs.has(seen, tk) {
                    ll_conflicts += 1;
                    write_stderr(str("LL(1) conflict in ", pool.get(g.nonterms[nt].name),
                                     " on token ", pool.get(g.tokens[tk].name), "\n"));
                }
            }
            let _ = bs.union_into(seen, cur);
        }
    }
    if ll_conflicts > 0 {
        write_stderr(str("gooseyacc -pull: ", ll_conflicts, " LL(1) conflict(s); grammar is not LL(1)\n"));
        exit(1);
    }

    if !cfg.no_lines {
        outs.out.append("\n// pull cursor (1-pass LL(1))\n");
    }

    // When %union holds references, emit <p>_tok_as_<V> accessors for <T>Tok variants
    if g.has_ref_union {
        for idx in 0..g.tok_variants.len {
            let vname = pool.get(g.tok_variants[idx]);
            outs.out.append("inline fn ");
            cfg.emit_prefix(outs.out);
            format(outs.out, "_tok_as_", vname, "(s: ");
            cfg.emit_tok_type(outs.out);
            outs.out.append(") -> ");
            cfg.emit_tok_type(outs.out);
            format(outs.out, ".", vname, " {\n    match s {\n        ", vname, " v => v,\n        _ => abort(\"");
            cfg.emit_prefix(outs.out);
            outs.out.append(": expected ");
            cfg.emit_tok_type(outs.out);
            format(outs.out, ".", vname, "\"),\n    }\n}\n\n");
        }
    }

    // Pull cursor struct & core inline primitives
    outs.out.append("struct ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L> {\n    lex: L,\n    tok: i32 = -1,\n    lval: ");
    emit_lval_type(g, cfg, outs.out);
    outs.out.append(" = ");
    emit_lval_type(g, cfg, outs.out);
    outs.out.append(".Empty,\n    depth: i32 = 0,\n    max_depth: i32 = 1000,\n    had_err: bool = false,\n    err_msg: u8[..128] = \"\",\n}\n\n");

    // new
    outs.out.append("inline fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_new<L>(lex: L) -> ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L> {\n    return ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L> { lex: lex, .. };\n}\n\n");

    // fail
    outs.out.append("fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_fail<L>(p: ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L>&, msg: const u8[:]) {\n");
    outs.out.append("    if !p.had_err {\n");
    outs.out.append("        p.had_err = true;\n");
    outs.out.append("        p.err_msg.clear();\n");
    outs.out.append("        let n = if msg.len > 128 { 128 } else { msg.len };\n");
    outs.out.append("        p.err_msg.append(msg[..n]);\n");
    outs.out.append("    }\n");
    outs.out.append("    p.tok = 0;\n");
    outs.out.append("}\n\n");

    // peek
    outs.out.append("inline fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_peek<L>(p: ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L>&) -> i32 {\n");
    outs.out.append("    if p.tok < 0 {\n");
    outs.out.append("        p.tok, p.lval = p.lex.lex();\n");
    outs.out.append("    }\n");
    outs.out.append("    return p.tok;\n");
    outs.out.append("}\n\n");

    // consume
    outs.out.append("inline fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_consume<L>(p: ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L>&) {\n");
    outs.out.append("    p.tok = -1;\n");
    outs.out.append("}\n\n");

    // next (consume and return tok, lval)
    outs.out.append("inline fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_next<L>(p: ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L>&) -> i32, ");
    emit_lval_type(g, cfg, outs.out);
    outs.out.append(" {\n");
    outs.out.append("    let tk = ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_peek(p);\n");
    outs.out.append("    let lv = p.lval;\n");
    outs.out.append("    p.tok = -1;\n");
    outs.out.append("    return tk, lv;\n");
    outs.out.append("}\n\n");

    // expect
    outs.out.append("inline fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_expect<L>(p: ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L>&, want: i32) -> bool {\n");
    outs.out.append("    if ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_peek(p) != want {\n");
    outs.out.append("        ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_fail(p, \"unexpected token\");\n");
    outs.out.append("        return false;\n");
    outs.out.append("    }\n");
    outs.out.append("    p.tok = -1;\n");
    outs.out.append("    return true;\n");
    outs.out.append("}\n\n");

    // finish
    outs.out.append("inline fn ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_finish<L>(p: ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Pull<L>&) -> bool {\n");
    outs.out.append("    if p.had_err { return false; }\n");
    outs.out.append("    if ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_peek(p) != 0 {\n");
    outs.out.append("        ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_pull_fail(p, \"trailing input\");\n");
    outs.out.append("        return false;\n");
    outs.out.append("    }\n");
    outs.out.append("    return true;\n");
    outs.out.append("}\n\n");

    // Container iterators: <p>_each_<list_name><L, F>(p)
    for ci in containers {
        let li = lists[ci.list_nt];
        let lname = pool.get(g.nonterms[ci.list_nt].name);

        // Find position of the first nonterminal in the list item (or item_len if all terminals)
        var nt_pos: i32 = li.item_len;
        for k in 0..li.item_len {
            if g.prod_sym(li.item_prod, li.item_start + k) >= NTBASE {
                nt_pos = k;
                break;
            }
        }

        outs.out.append("inline fn ");
        cfg.emit_prefix(outs.out);
        format(outs.out, "_each_", lname, "<L, F>(p: ");
        cfg.emit_pascal_prefix(outs.out);
        outs.out.append("Pull<L>&) -> bool {\n");

        // Expect open_tok
        outs.out.append("    guard ");
        cfg.emit_prefix(outs.out);
        outs.out.append("_pull_expect(p, ");
        emit_tok_lit(pool, g, ci.open_tok, outs.out);
        outs.out.append(") else { return false; }\n");

        // Optional empty check
        if ci.can_empty {
            outs.out.append("    if ");
            cfg.emit_prefix(outs.out);
            outs.out.append("_pull_peek(p) == ");
            emit_tok_lit(pool, g, ci.close_tok, outs.out);
            outs.out.append(" { p.tok = -1; return true; }\n");
        }

        // Nesting depth guard (protects recursive skippers and decoders from untrusted input)
        outs.out.append("    if p.max_depth > 0 && p.depth >= p.max_depth {\n        ");
        cfg.emit_prefix(outs.out);
        outs.out.append("_pull_fail(p, \"exceeded max nesting depth\");\n        return false;\n    }\n");
        outs.out.append("    p.depth += 1;\n");
        outs.out.append("    defer p.depth -= 1;\n");

        outs.out.append("    loop {\n");
        // Parse prefix terminals before the item's nonterminal, capturing payload arguments for F(...)
        var n_args: i32 = 0;
        for k in 0..nt_pos {
            let sym = g.prod_sym(li.item_prod, li.item_start + k);
            if tok_has_payload(pool, g, sym) {
                let vname = pool.get(g.types[g.tokens[sym].type_id]);
                outs.out.append("        guard ");
                cfg.emit_prefix(outs.out);
                outs.out.append("_pull_peek(p) == ");
                emit_tok_lit(pool, g, sym, outs.out);
                outs.out.append(" else { ");
                cfg.emit_prefix(outs.out);
                format(outs.out, "_pull_fail(p, \"expected ", pool.get(g.tokens[sym].name), "\"); return false; }\n");
                format(outs.out, "        let a", n_args, " = ");
                emit_tok_accessor_name(g, cfg, vname, outs.out);
                outs.out.append("(p.lval);\n");
                outs.out.append("        p.tok = -1;\n");
                n_args += 1;
            } else {
                outs.out.append("        guard ");
                cfg.emit_prefix(outs.out);
                outs.out.append("_pull_expect(p, ");
                emit_tok_lit(pool, g, sym, outs.out);
                outs.out.append(") else { return false; }\n");
            }
        }

        // Invoke caller callback F(a0, ...)
        outs.out.append("        F(");
        for k in 0..n_args {
            if k > 0 { outs.out.append(", "); }
            format(outs.out, "a", k);
        }
        outs.out.append(");\n");
        outs.out.append("        if p.had_err { return false; }\n");

        // Any suffix terminals after the item's nonterminal
        if nt_pos + 1 < li.item_len {
            for k in nt_pos + 1..li.item_len {
                let sym = g.prod_sym(li.item_prod, li.item_start + k);
                if sym < NTBASE {
                    outs.out.append("        guard ");
                    cfg.emit_prefix(outs.out);
                    outs.out.append("_pull_expect(p, ");
                    emit_tok_lit(pool, g, sym, outs.out);
                    outs.out.append(") else { return false; }\n");
                }
            }
        }

        // Separator or close token
        outs.out.append("        let nxt = ");
        cfg.emit_prefix(outs.out);
        outs.out.append("_pull_peek(p);\n");
        if li.sep_tok != 0 {
            outs.out.append("        if nxt == ");
            emit_tok_lit(pool, g, li.sep_tok, outs.out);
            outs.out.append(" { p.tok = -1; continue; }\n");
            outs.out.append("        if nxt == ");
            emit_tok_lit(pool, g, ci.close_tok, outs.out);
            outs.out.append(" { p.tok = -1; return true; }\n");
            outs.out.append("        ");
            cfg.emit_prefix(outs.out);
            outs.out.append("_pull_fail(p, \"expected separator or closing delimiter\");\n");
            outs.out.append("        return false;\n");
        } else {
            outs.out.append("        if nxt == ");
            emit_tok_lit(pool, g, ci.close_tok, outs.out);
            outs.out.append(" { p.tok = -1; return true; }\n");
        }
        outs.out.append("    }\n}\n\n");
    }

    // Subtree skippers: recursive fn <p>_skip_<nt><L>(p) -> bool for every non-list nonterminal
    var n_skippers: i32 = 0;
    for nt: i32 in 1..nnt {
        if lists[nt].is_list { continue; }
        n_skippers += 1;
        let ntname = pool.get(g.nonterms[nt].name);
        let off = a.pres_off[nt];
        let cnt = a.pres_len[nt];

        outs.out.append("recursive fn ");
        cfg.emit_prefix(outs.out);
        format(outs.out, "_skip_", ntname, "<L>(p: ");
        cfg.emit_pascal_prefix(outs.out);
        outs.out.append("Pull<L>&) -> bool {\n");
        outs.out.append("    let tk = ");
        cfg.emit_prefix(outs.out);
        outs.out.append("_pull_peek(p);\n");

        // 1. Group single-terminal leaf productions into one fast check
        var leaf_toks: i32[>..] = [];
        for i in 0..cnt {
            let pid = a.pres_data[off + i];
            if absorbed[pid] { continue; }
            if prod_rhs_len(g, pid) == 1 && g.prod_sym(pid, 1) < NTBASE {
                leaf_toks.push(g.prod_sym(pid, 1));
            }
        }
        if leaf_toks.len > 0 {
            outs.out.append("    if ");
            for lt, idx in leaf_toks {
                if idx > 0 { outs.out.append(" || "); }
                outs.out.append("tk == ");
                emit_tok_lit(pool, g, lt, outs.out);
            }
            outs.out.append(" {\n        p.tok = -1;\n        return true;\n    }\n");
        }

        // 2. Container productions owned by this nonterminal
        for ci in containers {
            if ci.owner_nt != nt { continue; }
            let li = lists[ci.list_nt];
            let lname = pool.get(g.nonterms[ci.list_nt].name);
            // Count callback args and find target child nonterminal
            var n_args:   i32 = 0;
            var child_nt: i32 = -1;
            for k in 0..li.item_len {
                let sym = g.prod_sym(li.item_prod, li.item_start + k);
                if sym >= NTBASE {
                    child_nt = sym - NTBASE;
                    break;
                }
                if tok_has_payload(pool, g, sym) {
                    n_args += 1;
                }
            }
            outs.out.append("    if tk == ");
            emit_tok_lit(pool, g, ci.open_tok, outs.out);
            outs.out.append(" {\n        return ");
            cfg.emit_prefix(outs.out);
            format(outs.out, "_each_", lname, "(p) { ");
            if n_args > 0 {
                for k in 0..n_args {
                    if k > 0 { outs.out.append(", "); }
                    outs.out.push('_');
                }
                outs.out.append(" => ");
            }
            if child_nt > 0 {
                outs.out.append("let _ = ");
                cfg.emit_prefix(outs.out);
                format(outs.out, "_skip_", pool.get(g.nonterms[child_nt].name), "(p); ");
            }
            outs.out.append("};\n    }\n");
        }

        // 3. Any remaining non-container, non-single-leaf productions (defer empty fallback to the end)
        var has_empty = false;
        for i in 0..cnt {
            let pid = a.pres_data[off + i];
            if absorbed[pid] { continue; }
            let rlen = prod_rhs_len(g, pid);
            if rlen == 1 && g.prod_sym(pid, 1) < NTBASE { continue; }
            var is_cont = false;
            for ci in containers {
                if ci.full_prod == pid { is_cont = true; break; }
            }
            if is_cont { continue; }

            if rlen == 0 {
                has_empty = true;
                continue;
            }
            prod_first_set(a, bs, g, pid, cur);
            outs.out.append("    if ");
            var first_cond = true;
            for tk: i32 in 1..ntok + 1 {
                if bs.has(cur, tk) {
                    if !first_cond { outs.out.append(" || "); }
                    outs.out.append("tk == ");
                    emit_tok_lit(pool, g, tk, outs.out);
                    first_cond = false;
                }
            }
            if first_cond { outs.out.append("true"); }
            outs.out.append(" {\n");
            for k in 1..rlen + 1 {
                let sym = g.prod_sym(pid, k);
                if sym < NTBASE {
                    outs.out.append("        guard ");
                    cfg.emit_prefix(outs.out);
                    outs.out.append("_pull_expect(p, ");
                    emit_tok_lit(pool, g, sym, outs.out);
                    outs.out.append(") else { return false; }\n");
                } else {
                    outs.out.append("        guard ");
                    cfg.emit_prefix(outs.out);
                    format(outs.out, "_skip_", pool.get(g.nonterms[sym - NTBASE].name), "(p) else { return false; }\n");
                }
            }
            outs.out.append("        return true;\n    }\n");
        }

        if has_empty {
            outs.out.append("    return true;\n}\n\n");
        } else {
            outs.out.append("    ");
            cfg.emit_prefix(outs.out);
            format(outs.out, "_pull_fail(p, \"expected ", ntname, "\");\n");
            outs.out.append("    return false;\n}\n\n");
        }
    }

    if cfg.has_v {
        format(outs.report, "\npull cursor: ", containers.len, " container(s), ", n_skippers, " skipper(s), 0 LL(1) conflicts\n");
    }
}
