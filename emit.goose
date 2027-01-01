// Goose code emitter: packed tables, summary stats, and LR parser driver.
import .types;
import .lalr;

fn min_signed_type(v: i32[:]) -> const u8[:] {
    guard v.len > 0 else { return "i8"; }
    var mn = v[0];
    var mx = v[0];
    for x in v[1..] {
        if x < mn { mn = x; }
        if x > mx { mx = x; }
    }
    if mn >= -128 && mx <= 127 { return "i8"; }
    if mn >= -32768 && mx <= 32767 { return "i16"; }
    return "i32";
}

fn emit_int_table(cfg: Config&, dst: u8[>..]&, name: const u8[:], v: i32[:], cols: i32) {
    let mt = min_signed_type(v);
    dst.append("\nconst ");
    cfg.emit_prefix(dst);
    format(dst, "_", name, ": ", mt, "[", v.len, "] = [");
    for x, i in v {
        if i % cols == 0 {
            dst.append("\n    ");
        } else {
            dst.push(' ');
        }
        format(dst, x, ",");
    }
    if v.len > 0 { dst.push('\n'); }
    dst.append("];\n");
}

fn emit_exca_and_private(a: Automaton&, cfg: Config&, outs: Outputs&) {
    if !cfg.no_lines {
        outs.out.append("\n// yacctab\n");
    }
    if !a.use_direct {
        let exca_p2 = emit_pow2_table(cfg, outs.out, "exca", a.exca, 2, 0);
        outs.out.append("let ");
        cfg.emit_upper_prefix(outs.out);
        format(outs.out, "_EXCA_CAP = ", exca_p2, ";\n\n");
    }
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_PRIVATE = ", PRIVATE, ";\n");
}

fn next_pow2(n: i32) -> i32 {
    var p: i32 = 1;
    while p < n {
        p <<= 1;
    }
    return p;
}

fn emit_pow2_table(cfg: Config&, dst: u8[>..]&, name: const u8[:], v: i32[:], cols: i32, pad_val: i32) -> i32 {
    let p2 = next_pow2(if v.len > 0 { v.len as! i32 } else { 1 });
    var mn = pad_val;
    var mx = pad_val;
    for x in v {
        if x < mn { mn = x; }
        if x > mx { mx = x; }
    }
    let mt = if mn >= -128 && mx <= 127 {
        "i8"
    } else if mn >= -32768 && mx <= 32767 {
        "i16"
    } else {
        "i32"
    };
    dst.append("\nconst ");
    cfg.emit_prefix(dst);
    format(dst, "_", name, ": ", mt, "[", p2, "] = [");
    for i in 0..p2 {
        if i % cols == 0 {
            dst.append("\n    ");
        } else {
            dst.push(' ');
        }
        let val = if i < v.len { v[i] } else { pad_val };
        format(dst, val, ",");
    }
    dst.append("\n];\n");
    return p2;
}

fn emit_pow2_u32_table(cfg: Config&, dst: u8[>..]&, name: const u8[:], v: u32[:], cols: i32, pad_val: u32) -> i32 {
    let p2 = next_pow2(if v.len > 0 { v.len as! i32 } else { 1 });
    var mx = pad_val;
    for x in v {
        if x > mx { mx = x; }
    }
    let mt = if mx <= 255 {
        "u8"
    } else if mx <= 65535 {
        "u16"
    } else {
        "u32"
    };
    dst.append("\nconst ");
    cfg.emit_prefix(dst);
    format(dst, "_", name, ": ", mt, "[", p2, "] = [");
    for i in 0..p2 {
        if i % cols == 0 {
            dst.append("\n    ");
        } else {
            dst.push(' ');
        }
        let val = if i < v.len { v[i] } else { pad_val };
        format(dst, val, ",");
    }
    dst.append("\n];\n");
    return p2;
}

fn emit_packed_tables(a: Automaton&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    if a.use_direct {
        let st_p2 = emit_pow2_table(cfg, outs.out, "act_row", a.dact_row[..a.nstate], 10, 0);
        let dact_p2 = emit_pow2_table(cfg, outs.out, "dact", a.dact, 12, 0);
        let _ = emit_pow2_u32_table(cfg, outs.out, "dgoto_row", a.dgoto_row[..a.nstate], 10, 0);
        let dgoto_p2 = emit_pow2_u32_table(cfg, outs.out, "dgoto", a.dgoto, 12, 0);

        outs.out.append("let ");
        cfg.emit_upper_prefix(outs.out);
        format(outs.out, "_STATE_CAP = ", st_p2, ";\n");
        outs.out.append("let ");
        cfg.emit_upper_prefix(outs.out);
        format(outs.out, "_DACT_CAP = ", dact_p2, ";\n");
        outs.out.append("let ");
        cfg.emit_upper_prefix(outs.out);
        format(outs.out, "_DGOTO_CAP = ", dgoto_p2, ";\n");
        return;
    }

    outs.out.append("\nlet ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_LAST = ", a.max_act + 1, ";\n");

    let st_p2 = emit_pow2_table(cfg, outs.out, "pact", a.indgo[..a.nstate], 10, YYFLAG);
    let act_p2 = emit_pow2_table(cfg, outs.out, "act", a.amem[..a.max_act + 1], 10, 0);
    let pgo_p2 = emit_pow2_table(cfg, outs.out, "pgo", a.pgo[..g.nnonter() + 1], 10, 0);

    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_STATE_CAP = ", st_p2, ";\n");
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_ACT_CAP = ", act_p2, ";\n");
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_PGO_CAP = ", pgo_p2, ";\n");
}

fn emit_summary(a: Automaton&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    if cfg.has_v {
        format(outs.report, "\n", g.ntokens(), " terminals, ", g.nnonter() + 1, " nonterminals\n");
        format(outs.report, g.nprod(), " grammar rules, ", a.nstate, "/", NSTATES, " states\n");
        format(outs.report, a.sr_conflicts, " shift/reduce, ", a.rr_conflicts, " reduce/reduce conflicts reported\n");
        format(outs.report, a.wsets.len, " working sets used\n");
        format(outs.report, "memory: parser ", a.memp, "/", ACTSIZE, "\n");
        format(outs.report, a.closures - 2 * a.nstate, " extra closures\n");
        format(outs.report, a.shift_entries, " shift entries, ", a.exc_entries, " exceptions\n");
        format(outs.report, a.goto_entries, " goto entries\n");
        format(outs.report, a.goto_saved, " entries saved by goto default\n");
    }
    if a.sr_conflicts != 0 || a.rr_conflicts != 0 {
        var msg: u8[>..] = [];
        msg.append("\nconflicts: ");
        if a.sr_conflicts != 0 { format(msg, a.sr_conflicts, " shift/reduce"); }
        if a.sr_conflicts != 0 && a.rr_conflicts != 0 { msg.append(", "); }
        if a.rr_conflicts != 0 { format(msg, a.rr_conflicts, " reduce/reduce"); }
        print(msg);
    }
}

fn emit_opt_summary(a: Automaton&, cfg: Config&, outs: Outputs&) {
    if !cfg.has_v { return; }
    var zeros: i32 = 0;
    for x in a.amem[..a.max_act + 1] {
        if x == 0 { zeros += 1; }
    }
    format(outs.report, "Optimizer space used: output ", a.max_act + 1, "/", ACTSIZE, "\n");
    format(outs.report, a.max_act + 1, " table entries, ", zeros, " zero\n");
    format(outs.report, "maximum spread: ", a.max_spread, ", maximum offset: ", a.max_offset, "\n");
}

fn emit_template(g: Grammar&, cfg: Config&, dst: u8[>..]&, tpl: const u8[:]) {
    var i: i64 = 0;
    let n = tpl.len;
    while i < n {
        if tpl[i] == '$' && i + 2 < n && tpl[i + 1] == '$' {
            if i + 3 < n && tpl[i + 2] == 'P' && tpl[i + 3] == '_' {
                cfg.emit_prefix(dst);
                dst.push('_');
                i += 4;
                continue;
            }
            if i + 3 < n && tpl[i + 2] == 'U' && tpl[i + 3] == '_' {
                cfg.emit_upper_prefix(dst);
                dst.push('_');
                i += 4;
                continue;
            }
            if tpl[i + 2] == 'T' {
                cfg.emit_pascal_prefix(dst);
                i += 3;
                continue;
            }
            if tpl[i + 2] == 'L' {
                if g.has_ref_union { cfg.emit_tok_type(dst); } else { cfg.emit_sym_type(dst); }
                i += 3;
                continue;
            }
            if i + 6 < n && tpl[i + 2] == 'X' && tpl[i + 3] == '_' {
                if tpl[i + 4..i + 7] == "SIG" {
                    dst.append(if g.lex_takes_ctx { "<L, C>(lex: L&, ctx: C&)" } else { "<L>(lex: L&)" });
                    i += 7;
                    continue;
                }
                if tpl[i + 4..i + 7] == "LEX" {
                    dst.append(if g.lex_takes_ctx { "lex.lex(ctx)" } else { "lex.lex()" });
                    i += 7;
                    continue;
                }
                if tpl[i + 4..i + 7] == "ARG" {
                    dst.append(if g.lex_takes_ctx { "lex, ctx" } else { "lex" });
                    i += 7;
                    continue;
                }
                if tpl[i + 4..i + 7] == "POP" {
                    cfg.emit_prefix(dst);
                    dst.append("_states.pop_n(");
                    cfg.emit_prefix(dst);
                    dst.append("_rhs_len - 1); ");
                    cfg.emit_prefix(dst);
                    dst.append("_vals.pop_n(");
                    cfg.emit_prefix(dst);
                    dst.append("_rhs_len - 1);");
                    i += 7;
                    continue;
                }
            }
        }
        dst.push(tpl[i]);
        i += 1;
    }
}

fn emit_tok_to_sym_fields(dst: u8[>..]&, body: const u8[:]) {
    // Parse `field1: Type1, field2: Type2` and emit `field1: v.field1, field2: v.field2`
    var i: i64 = 0;
    let n = body.len;
    var first = true;
    var depth: i32 = 0;
    while i < n {
        while i < n && (body[i] == ' ' || body[i] == '\t' || body[i] == '\n' || body[i] == '\r' || body[i] == ',') {
            i += 1;
        }
        if i >= n { break; }
        let st = i;
        while i < n && (is_word(body[i]) || is_digit(body[i])) { i += 1; }
        let fname = body[st..i];
        while i < n && (body[i] == ' ' || body[i] == '\t') { i += 1; }
        if i < n && body[i] == ':' && fname.len > 0 {
            if !first { dst.append(", "); }
            format(dst, fname, ": v.", fname);
            first = false;
            i += 1;
            // Skip type expression until top-level comma
            depth = 0;
            while i < n {
                let c = body[i];
                if c == '(' || c == '[' || c == '{' || c == '<' { depth += 1; }
                else if c == ')' || c == ']' || c == '}' || c == '>' { if depth > 0 { depth -= 1; } }
                else if c == ',' && depth == 0 { i += 1; break; }
                i += 1;
            }
        } else {
            i += 1;
        }
    }
}

fn emit_parser_driver(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    if !cfg.no_lines {
        outs.out.append("\n// yaccpar\n");
    }

    let part0_err = if cfg.fixed_stack {
        if a.use_direct {
            """

    // parser for gooseyacc output (direct tables + fixed-stack mode, safe inside `par for`)

    const $$U_DEBUG = false;
    let $$P_error_verbose = true;

    let $$U_TOK_START = 4;

    inline fn $$P_err_append(dst: u8[..128]&, s: const u8[:]) {
        let avail = dst.cap - dst.len;
        let n = if s.len > avail { avail } else { s.len };
        if n > 0 { dst.append(s[..n]); }
    }

    fn $$P_tokname(c: i32) -> const u8[:] {
        if c >= 1 && c - 1 < $$P_toknames.len {
            let name = $$P_toknames[c - 1];
            if name.len > 0 {
                return name;
            }
        }
        return "token";
    }

    fn $$P_error_message(state: i32, lookahead: i32) -> u8[..128] {
        var res: u8[..128] = "";
        if !$$P_error_verbose {
            $$P_err_append(res, "syntax error");
            return res;
        }

        for e in $$P_error_messages {
            if e.state == state && e.token == lookahead {
                $$P_err_append(res, "syntax error: ");
                $$P_err_append(res, e.msg);
                return res;
            }
        }

        $$P_err_append(res, "syntax error: unexpected ");
        $$P_err_append(res, $$P_tokname(lookahead));

        var expected: i32[..4] = [];

        let ro: i32 = $$P_act_row[(state as! u32) % $$U_STATE_CAP];
        if ro >= 0 {
            var tok: u32 = $$U_TOK_START;
            while tok - 1 < $$P_toknames.len {
                let act: i32 = $$P_dact[((ro as! u32) + tok) % $$U_DACT_CAP];
                if act != 0 && act != 32767 {
                    if expected.len == expected.cap {
                        return res;
                    }
                    expected.push(tok as! i32);
                }
                tok += 1;
            }
        }

        for etok, idx in expected {
            if idx == 0 {
                $$P_err_append(res, ", expecting ");
            } else {
                $$P_err_append(res, " or ");
            }
            $$P_err_append(res, $$P_tokname(etok));
        }
        return res;
    }
    """
        } else {
            """

    // parser for gooseyacc output (stackless fixed-stack mode, safe inside `par for`)

    const $$U_DEBUG = false;
    let $$P_error_verbose = true;

    let $$U_FLAG = -32768;
    let $$U_TOK_START = 4;

    inline fn $$P_err_append(dst: u8[..128]&, s: const u8[:]) {
        let avail = dst.cap - dst.len;
        let n = if s.len > avail { avail } else { s.len };
        if n > 0 { dst.append(s[..n]); }
    }

    fn $$P_tokname(c: i32) -> const u8[:] {
        if c >= 1 && c - 1 < $$P_toknames.len {
            let name = $$P_toknames[c - 1];
            if name.len > 0 {
                return name;
            }
        }
        return "token";
    }

    fn $$P_error_message(state: i32, lookahead: i32) -> u8[..128] {
        var res: u8[..128] = "";
        if !$$P_error_verbose {
            $$P_err_append(res, "syntax error");
            return res;
        }

        for e in $$P_error_messages {
            if e.state == state && e.token == lookahead {
                $$P_err_append(res, "syntax error: ");
                $$P_err_append(res, e.msg);
                return res;
            }
        }

        $$P_err_append(res, "syntax error: unexpected ");
        $$P_err_append(res, $$P_tokname(lookahead));

        var expected: i32[..4] = [];

        // Look for shiftable tokens.
        let base: i32 = $$P_pact[state % $$U_STATE_CAP];
        var tok: i32 = $$U_TOK_START;
        while tok - 1 < $$P_toknames.len {
            let n: i32 = base + tok;
            if n >= 0 && n < $$U_LAST {
                let act_s: u32 = ($$P_act[n % $$U_ACT_CAP] as! u32);
                if $$P_chk[act_s % $$U_STATE_CAP] == (tok as! u32) {
                    if expected.len == expected.cap {
                        return res;
                    }
                    expected.push(tok);
                }
            }
            tok += 1;
        }

        let def_n: i32 = $$P_def[state % $$U_STATE_CAP];
        if def_n <= -2 {
            var i: u32 = ((-def_n - 2) as! u32);
            while $$P_exca[i % $$U_EXCA_CAP] >= 0 {
                let etok: i32 = $$P_exca[i % $$U_EXCA_CAP];
                if etok >= $$U_TOK_START && $$P_exca[(i + 1) % $$U_EXCA_CAP] != 0 {
                    if expected.len == expected.cap {
                        return res;
                    }
                    expected.push(etok);
                }
                i += 2;
            }
            if $$P_exca[(i + 1) % $$U_EXCA_CAP] != 0 {
                return res;
            }
        }

        for etok, idx in expected {
            if idx == 0 {
                $$P_err_append(res, ", expecting ");
            } else {
                $$P_err_append(res, " or ");
            }
            $$P_err_append(res, $$P_tokname(etok));
        }
        return res;
    }
    """
        }
    } else if a.use_direct {
        """

// parser for gooseyacc output (row-deduplicated direct action & goto tables)

const $$U_DEBUG = false;
let $$P_error_verbose = true;

let $$U_TOK_START = 4;

fn $$P_tokname(c: i32) -> u8[>..] {
    if c >= 1 && c - 1 < $$P_toknames.len {
        let name = $$P_toknames[c - 1];
        if name.len > 0 {
            return str(name);
        }
    }
    return str("tok-", c);
}

fn $$P_error_message(state: i32, lookahead: i32) -> u8[>..] {
    var res: u8[>..] = [];
    if !$$P_error_verbose {
        res.append("syntax error");
        return res;
    }

    for e in $$P_error_messages {
        if e.state == state && e.token == lookahead {
            res.append("syntax error: ");
            res.append(e.msg);
            return res;
        }
    }

    res.append("syntax error: unexpected ");
    res.append($$P_tokname(lookahead));

    var expected: i32[..4] = [];

    let ro: i32 = $$P_act_row[(state as! u32) % $$U_STATE_CAP];
    if ro >= 0 {
        var tok: u32 = $$U_TOK_START;
        while tok - 1 < $$P_toknames.len {
            let act: i32 = $$P_dact[((ro as! u32) + tok) % $$U_DACT_CAP];
            if act != 0 && act != 32767 {
                if expected.len == expected.cap {
                    return res;
                }
                expected.push(tok as! i32);
            }
            tok += 1;
        }
    }

    for etok, idx in expected {
        if idx == 0 {
            res.append(", expecting ");
        } else {
            res.append(" or ");
        }
        res.append($$P_tokname(etok));
    }
    return res;
}
"""
    } else {
        """

// parser for gooseyacc output

const $$U_DEBUG = false;
let $$P_error_verbose = true;

let $$U_FLAG = -32768;
let $$U_TOK_START = 4;

fn $$P_tokname(c: i32) -> u8[>..] {
    if c >= 1 && c - 1 < $$P_toknames.len {
        let name = $$P_toknames[c - 1];
        if name.len > 0 {
            return str(name);
        }
    }
    return str("tok-", c);
}

fn $$P_error_message(state: i32, lookahead: i32) -> u8[>..] {
    var res: u8[>..] = [];
    if !$$P_error_verbose {
        res.append("syntax error");
        return res;
    }

    for e in $$P_error_messages {
        if e.state == state && e.token == lookahead {
            res.append("syntax error: ");
            res.append(e.msg);
            return res;
        }
    }

    res.append("syntax error: unexpected ");
    res.append($$P_tokname(lookahead));

    var expected: i32[..4] = [];

    // Look for shiftable tokens.
    let base: i32 = $$P_pact[state % $$U_STATE_CAP];
    var tok: i32 = $$U_TOK_START;
    while tok - 1 < $$P_toknames.len {
        let n: i32 = base + tok;
        if n >= 0 && n < $$U_LAST {
            let act_s: u32 = ($$P_act[n % $$U_ACT_CAP] as! u32);
            if $$P_chk[act_s % $$U_STATE_CAP] == (tok as! u32) {
                if expected.len == expected.cap {
                    return res;
                }
                expected.push(tok);
            }
        }
        tok += 1;
    }

    let def_n: i32 = $$P_def[state % $$U_STATE_CAP];
    if def_n <= -2 {
        var i: u32 = ((-def_n - 2) as! u32);
        while $$P_exca[i % $$U_EXCA_CAP] >= 0 {
            let etok: i32 = $$P_exca[i % $$U_EXCA_CAP];
            if etok >= $$U_TOK_START && $$P_exca[(i + 1) % $$U_EXCA_CAP] != 0 {
                if expected.len == expected.cap {
                    return res;
                }
                expected.push(etok);
            }
            i += 2;
        }
        if $$P_exca[(i + 1) % $$U_EXCA_CAP] != 0 {
            return res;
        }
    }

    for etok, idx in expected {
        if idx == 0 {
            res.append(", expecting ");
        } else {
            res.append(" or ");
        }
        res.append($$P_tokname(etok));
    }
    return res;
}
"""
    };

    let part0 = if cfg.fixed_stack {
        """

inline fn $$P_lex1$$X_SIG -> i32, $$L {
    let ch, lval = $$X_LEX;
    var tok: i32 = 0;
    let u: u32 = (ch as! u32) - ($$U_PRIVATE as! u32);
    if u < $$P_tok2.len {
        tok = $$P_tok2[u % $$U_TOK2_CAP];
    } else if (ch as! u32) < $$P_tok1.len {
        tok = $$P_tok1[(ch as! u32) % $$U_TOK1_CAP];
    } else if ch < 0 {
        tok = $$P_tok1[0];
    } else if $$P_tok3.len > 1 {
        var i: u32 = 0;
        loop {
            let i1: u32 = i + 1;
            if i >= $$P_tok3.len || i1 >= $$P_tok3.len { break; }
            if $$P_tok3[i] == ch {
                tok = $$P_tok3[i1];
                break;
            }
            i += 2;
        }
    }
    if tok == 0 {
        tok = $$P_tok2[1];
    }
    const if $$U_DEBUG {
        print("lex ", $$P_tokname(tok), "(", ch, ")");
    }
    return tok, lval;
}

fn $$P_parse<L, C>(lex: L&, ctx: C&) -> i32 {
    var $$P_states: u16[256] = [0; 256];
    var $$P_vals: $$TSym[256] = [$$TSym.Empty; 256];
    var $$P_sp: u32 = 1;
    var $$P_val: $$TSym = $$TSym.Empty;
    var $$P_lval: $$L = $$L.Empty;
    var $$P_state: u32 = 0;
    var $$P_token: i32 = -1;
    var $$P_errflag: u32 = 0;
"""
    } else {
        """

inline fn $$P_lex1$$X_SIG -> i32, $$L {
    let ch, lval = $$X_LEX;
    var tok: i32 = 0;
    let u: u32 = (ch as! u32) - ($$U_PRIVATE as! u32);
    if u < $$P_tok2.len {
        tok = $$P_tok2[u % $$U_TOK2_CAP];
    } else if (ch as! u32) < $$P_tok1.len {
        tok = $$P_tok1[(ch as! u32) % $$U_TOK1_CAP];
    } else if ch < 0 {
        tok = $$P_tok1[0];
    } else if $$P_tok3.len > 1 {
        var i: u32 = 0;
        loop {
            let i1: u32 = i + 1;
            if i >= $$P_tok3.len || i1 >= $$P_tok3.len { break; }
            if $$P_tok3[i] == ch {
                tok = $$P_tok3[i1];
                break;
            }
            i += 2;
        }
    }
    if tok == 0 {
        tok = $$P_tok2[1];
    }
    const if $$U_DEBUG {
        print("lex ", $$P_tokname(tok), "(", ch, ")");
    }
    return tok, lval;
}

fn $$P_parse<L, C>(lex: L&, ctx: C&) -> i32 {
    var $$P_states: u16[>..<] = [];
    var $$P_vals: $$TSym[>..<] = [];
    var $$P_val: $$TSym = $$TSym.Empty;
    var $$P_lval: $$L = $$L.Empty;
    var $$P_state: u32 = 0;
    var $$P_token: i32 = -1;
    var $$P_errflag: u32 = 0;
    $$P_states.push(0);
    $$P_vals.push($$TSym.Empty);
"""
    };

    let part1_shift = if a.use_direct {
        if cfg.fixed_stack {
            """

    loop {
        // Direct 1-load action lookup (check-free cursor stack)
        let $$P_ro: i32 = $$P_act_row[$$P_state % $$U_STATE_CAP];
        var $$P_n: u32 = 0;
        if $$P_ro < 0 {
            $$P_n = (0 as! u32) - ($$P_ro as! u32);
        } else {
            if $$P_token < 0 {
                $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            let $$P_a: i32 = $$P_dact[(($$P_ro as! u32) + ($$P_token as! u32)) % $$U_DACT_CAP];
            if $$P_a > 0 {
                if $$P_a == 32767 {
                    return 0;
                }
                $$P_token = -1;
                var $$P_ns: u32 = ($$P_a as! u32) - 1;
                let $$P_ul0: u32 = $$P_unit_lhs[$$P_ns % $$U_STATE_CAP];
                if $$P_ul0 != 0 {
                    let $$P_gr: u32 = $$P_dgoto_row[$$P_state % $$U_STATE_CAP];
                    $$P_ns = $$P_dgoto[($$P_gr + $$P_ul0) % $$U_DGOTO_CAP];
                    loop {
                        let $$P_ul: u32 = $$P_unit_lhs[$$P_ns % $$U_STATE_CAP];
                        if $$P_ul == 0 { break; }
                        $$P_ns = $$P_dgoto[($$P_gr + $$P_ul) % $$U_DGOTO_CAP];
                    }
                }
                $$P_state = $$P_ns;
                if $$P_errflag > 0 {
                    $$P_errflag -= 1;
                }
                if $$P_sp >= 256 { lex.error("parser stack overflow"); return 1; }
                let $$P_si = $$P_sp % 256;
                $$P_states[$$P_si] = $$P_state as! u16;
                $$P_sp += 1;
"""
        } else {
            """

    loop {
        // Direct 1-load action lookup (no comb pact/act/chk/def/exca)
        let $$P_ro: i32 = $$P_act_row[$$P_state % $$U_STATE_CAP];
        var $$P_n: u32 = 0;
        if $$P_ro < 0 {
            $$P_n = (0 as! u32) - ($$P_ro as! u32);
        } else {
            if $$P_token < 0 {
                $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            let $$P_a: i32 = $$P_dact[(($$P_ro as! u32) + ($$P_token as! u32)) % $$U_DACT_CAP];
            if $$P_a > 0 {
                if $$P_a == 32767 {
                    return 0;
                }
                $$P_token = -1;
                var $$P_ns: u32 = ($$P_a as! u32) - 1;
                let $$P_ul0: u32 = $$P_unit_lhs[$$P_ns % $$U_STATE_CAP];
                if $$P_ul0 != 0 {
                    let $$P_gr: u32 = $$P_dgoto_row[$$P_state % $$U_STATE_CAP];
                    $$P_ns = $$P_dgoto[($$P_gr + $$P_ul0) % $$U_DGOTO_CAP];
                    loop {
                        let $$P_ul: u32 = $$P_unit_lhs[$$P_ns % $$U_STATE_CAP];
                        if $$P_ul == 0 { break; }
                        $$P_ns = $$P_dgoto[($$P_gr + $$P_ul) % $$U_DGOTO_CAP];
                    }
                }
                $$P_state = $$P_ns;
                if $$P_errflag > 0 {
                    $$P_errflag -= 1;
                }
                $$P_states.push($$P_state as! u16);
"""
        }
    } else if cfg.fixed_stack {
        """

    loop {
        // newstate: try shift (check-free .rodata loads + cursor stack)
        let $$P_sidx = $$P_state % $$U_STATE_CAP;
        var $$P_n: i32 = $$P_pact[$$P_sidx];
        if $$P_n > $$U_FLAG {
            if $$P_token < 0 {
                $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            let $$P_nu: u32 = ($$P_n as! u32) + ($$P_token as! u32);
            if $$P_nu < $$U_LAST {
                let $$P_act_s: u32 = ($$P_act[$$P_nu % $$U_ACT_CAP] as! u32);
                if $$P_chk[$$P_act_s % $$U_STATE_CAP] == ($$P_token as! u32) {
                    $$P_token = -1;
                    var $$P_ns: u32 = $$P_act_s;
                    loop {
                        let $$P_ul: u32 = $$P_unit_lhs[$$P_ns % $$U_STATE_CAP];
                        if $$P_ul == 0 { break; }
                        let $$P_ug: u32 = ($$P_pgo[$$P_ul % $$U_PGO_CAP] as! u32);
                        let $$P_uj: u32 = $$P_ug + $$P_state + 1;
                        if $$P_uj >= $$U_LAST {
                            $$P_ns = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
                        } else {
                            $$P_ns = ($$P_act[$$P_uj % $$U_ACT_CAP] as! u32);
                            if $$P_chk[$$P_ns % $$U_STATE_CAP] != (0x8000 | $$P_ul) {
                                $$P_ns = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
                            }
                        }
                    }
                    $$P_state = $$P_ns;
                    if $$P_errflag > 0 {
                        $$P_errflag -= 1;
                    }
                    if $$P_sp >= 256 { lex.error("parser stack overflow"); return 1; }
                    let $$P_si = $$P_sp % 256;
                    $$P_states[$$P_si] = $$P_state as! u16;
                    $$P_sp += 1;
"""
    } else {
        """

    loop {
        // newstate: try shift (check-free .rodata loads via power-of-2 mask)
        let $$P_sidx = $$P_state % $$U_STATE_CAP;
        var $$P_n: i32 = $$P_pact[$$P_sidx];
        if $$P_n > $$U_FLAG {
            if $$P_token < 0 {
                $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            let $$P_nu: u32 = ($$P_n as! u32) + ($$P_token as! u32);
            if $$P_nu < $$U_LAST {
                let $$P_act_s: u32 = ($$P_act[$$P_nu % $$U_ACT_CAP] as! u32);
                if $$P_chk[$$P_act_s % $$U_STATE_CAP] == ($$P_token as! u32) {
                    $$P_token = -1;
                    var $$P_ns: u32 = $$P_act_s;
                    loop {
                        let $$P_ul: u32 = $$P_unit_lhs[$$P_ns % $$U_STATE_CAP];
                        if $$P_ul == 0 { break; }
                        let $$P_ug: u32 = ($$P_pgo[$$P_ul % $$U_PGO_CAP] as! u32);
                        let $$P_uj: u32 = $$P_ug + $$P_state + 1;
                        if $$P_uj >= $$U_LAST {
                            $$P_ns = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
                        } else {
                            $$P_ns = ($$P_act[$$P_uj % $$U_ACT_CAP] as! u32);
                            if $$P_chk[$$P_ns % $$U_STATE_CAP] != (0x8000 | $$P_ul) {
                                $$P_ns = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
                            }
                        }
                    }
                    $$P_state = $$P_ns;
                    if $$P_errflag > 0 {
                        $$P_errflag -= 1;
                    }
                    $$P_states.push($$P_state as! u16);
"""
    };

    let part1_after_shift = if a.use_direct {
        if cfg.fixed_stack {
            """
                let $$P_ro2: i32 = $$P_act_row[$$P_state % $$U_STATE_CAP];
                if $$P_ro2 >= 0 {
                    continue;
                }
                $$P_n = (0 as! u32) - ($$P_ro2 as! u32);
            } else {
                $$P_n = (0 as! u32) - ($$P_a as! u32);
            }
        }

        if $$P_n == 0 {
            // syntax error and error recovery
            if $$P_errflag == 0 {
                lex.error($$P_error_message($$P_state as! i32, $$P_token));
            }
            if $$P_errflag < 3 {
                $$P_errflag = 3;
                var $$P_recovered = false;
                while $$P_sp > 0 {
                    let $$P_top_s: u32 = $$P_states[($$P_sp - 1) % 256];
                    let $$P_ero: i32 = $$P_act_row[$$P_top_s % $$U_STATE_CAP];
                    if $$P_ero >= 0 {
                        let $$P_ea: i32 = $$P_dact[(($$P_ero as! u32) + ($$U_ERR_CODE as! u32)) % $$U_DACT_CAP];
                        if $$P_ea > 0 && $$P_ea != 32767 {
                            if $$P_sp >= 256 { lex.error("parser stack overflow"); return 1; }
                            let $$P_ei = $$P_sp % 256;
                            $$P_state = ($$P_ea as! u32) - 1;
                            $$P_states[$$P_ei] = $$P_state as! u16;
                            $$P_vals[$$P_ei] = $$P_val;
                            $$P_sp += 1;
                            $$P_recovered = true;
                            break;
                        }
                    }
                    $$P_sp -= 1;
                }
                if $$P_recovered {
                    continue;
                }
                return 1;
            } else {
                if $$P_token == $$U_EOF_CODE {
                    return 1;
                }
                $$P_token = -1;
                continue;
            }
        }

        // reduction by production $$P_n
        let $$P_ridx: u32 = $$P_n % $$U_PROD_CAP;
        let $$P_p: u32 = $$P_prod[$$P_ridx];
        let $$P_rhs_len: u32 = $$P_p & 255;
        let $$P_base: u32 = $$P_sp - $$P_rhs_len - 1;
        var $$P_set_val = false;
        if ($$P_p & 0x1000000) != 0 {
            $$P_set_val = true;
            let $$P_actk = $$P_act_kind[$$P_ridx];

"""
        } else {
            """
                let $$P_ro2: i32 = $$P_act_row[$$P_state % $$U_STATE_CAP];
                if $$P_ro2 >= 0 {
                    continue;
                }
                $$P_n = (0 as! u32) - ($$P_ro2 as! u32);
            } else {
                $$P_n = (0 as! u32) - ($$P_a as! u32);
            }
        }

        if $$P_n == 0 {
            // syntax error and error recovery
            if $$P_errflag == 0 {
                lex.error($$P_error_message($$P_state as! i32, $$P_token));
            }
            if $$P_errflag < 3 {
                $$P_errflag = 3;
                var $$P_recovered = false;
                while $$P_states.len > 0 {
                    let $$P_top_s: u32 = $$P_states[$$P_states.len - 1];
                    let $$P_ero: i32 = $$P_act_row[$$P_top_s % $$U_STATE_CAP];
                    if $$P_ero >= 0 {
                        let $$P_ea: i32 = $$P_dact[(($$P_ero as! u32) + ($$U_ERR_CODE as! u32)) % $$U_DACT_CAP];
                        if $$P_ea > 0 && $$P_ea != 32767 {
                            $$P_state = ($$P_ea as! u32) - 1;
                            $$P_states.push($$P_state as! u16);
                            $$P_vals.push($$P_val);
                            $$P_recovered = true;
                            break;
                        }
                    }
                    $$P_states.pop();
                    $$P_vals.pop();
                }
                if $$P_recovered {
                    continue;
                }
                return 1;
            } else {
                if $$P_token == $$U_EOF_CODE {
                    return 1;
                }
                $$P_token = -1;
                continue;
            }
        }

        // reduction by production $$P_n
        let $$P_ridx: u32 = $$P_n % $$U_PROD_CAP;
        let $$P_p: u32 = $$P_prod[$$P_ridx];
        let $$P_rhs_len: u32 = $$P_p & 255;
        let $$P_base: u32 = ($$P_vals.len as! u32) - $$P_rhs_len - 1;
        assert($$P_base < $$P_states.len && $$P_base < $$P_vals.len);
        var $$P_set_val = false;
        if ($$P_p & 0x1000000) != 0 {
            $$P_set_val = true;
            let $$P_v = $$P_vals[$$P_base..];
            let $$P_actk = $$P_act_kind[$$P_ridx];

"""
        }
    } else if cfg.fixed_stack {
        """
                    continue;
                }
            }
        }

        // default state action
        $$P_n = $$P_def[$$P_sidx];
        if $$P_n <= -2 {
            if $$P_token < 0 {
                $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            var $$P_xi: u32 = (0 as! u32) - ($$P_n as! u32) - 2;
            loop {
                $$P_n = $$P_exca[$$P_xi % $$U_EXCA_CAP];
                if $$P_n < 0 || $$P_n == $$P_token {
                    break;
                }
                $$P_xi += 2;
            }
            $$P_n = $$P_exca[($$P_xi + 1) % $$U_EXCA_CAP];
            if $$P_n < 0 {
                return 0;
            }
        }

        if $$P_n == 0 {
            // syntax error and error recovery
            if $$P_errflag == 0 {
                lex.error($$P_error_message($$P_state as! i32, $$P_token));
            }
            if $$P_errflag < 3 {
                $$P_errflag = 3;
                var $$P_recovered = false;
                while $$P_sp > 0 {
                    let $$P_top_s: u32 = $$P_states[($$P_sp - 1) % 256];
                    let $$P_en: i32 = $$P_pact[$$P_top_s % $$U_STATE_CAP] + $$U_ERR_CODE;
                    if $$P_en >= 0 && $$P_en < $$U_LAST {
                        let $$P_es: u32 = ($$P_act[$$P_en % $$U_ACT_CAP] as! u32);
                        if $$P_chk[$$P_es % $$U_STATE_CAP] == ($$U_ERR_CODE as! u32) {
                            if $$P_sp >= 256 { lex.error("parser stack overflow"); return 1; }
                            let $$P_ei = $$P_sp % 256;
                            $$P_state = $$P_es;
                            $$P_states[$$P_ei] = $$P_state as! u16;
                            $$P_vals[$$P_ei] = $$P_val;
                            $$P_sp += 1;
                            $$P_recovered = true;
                            break;
                        }
                    }
                    $$P_sp -= 1;
                }
                if $$P_recovered {
                    continue;
                }
                return 1;
            } else {
                if $$P_token == $$U_EOF_CODE {
                    return 1;
                }
                $$P_token = -1;
                continue;
            }
        }

        // reduction by production $$P_n
        let $$P_ridx: u32 = ($$P_n as! u32) % $$U_PROD_CAP;
        let $$P_p: u32 = $$P_prod[$$P_ridx];
        let $$P_rhs_len: u32 = $$P_p & 255;
        let $$P_base: u32 = $$P_sp - $$P_rhs_len - 1;
        var $$P_set_val = false;
        if ($$P_p & 0x1000000) != 0 {
            $$P_set_val = true;
            let $$P_actk = $$P_act_kind[$$P_ridx];

"""
    } else {
        """
                    continue;
                }
            }
        }

        // default state action
        $$P_n = $$P_def[$$P_sidx];
        if $$P_n <= -2 {
            if $$P_token < 0 {
                $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            var $$P_xi: u32 = (0 as! u32) - ($$P_n as! u32) - 2;
            loop {
                $$P_n = $$P_exca[$$P_xi % $$U_EXCA_CAP];
                if $$P_n < 0 || $$P_n == $$P_token {
                    break;
                }
                $$P_xi += 2;
            }
            $$P_n = $$P_exca[($$P_xi + 1) % $$U_EXCA_CAP];
            if $$P_n < 0 {
                return 0;
            }
        }

        if $$P_n == 0 {
            // syntax error and error recovery
            if $$P_errflag == 0 {
                lex.error($$P_error_message($$P_state as! i32, $$P_token));
            }
            if $$P_errflag < 3 {
                $$P_errflag = 3;
                var $$P_recovered = false;
                while $$P_states.len > 0 {
                    let $$P_top_s: u32 = $$P_states[$$P_states.len - 1];
                    let $$P_en: i32 = $$P_pact[$$P_top_s % $$U_STATE_CAP] + $$U_ERR_CODE;
                    if $$P_en >= 0 && $$P_en < $$U_LAST {
                        let $$P_es: u32 = ($$P_act[$$P_en % $$U_ACT_CAP] as! u32);
                        if $$P_chk[$$P_es % $$U_STATE_CAP] == ($$U_ERR_CODE as! u32) {
                            $$P_state = $$P_es;
                            $$P_states.push($$P_state as! u16);
                            $$P_vals.push($$P_val);
                            $$P_recovered = true;
                            break;
                        }
                    }
                    $$P_states.pop();
                    $$P_vals.pop();
                }
                if $$P_recovered {
                    continue;
                }
                return 1;
            } else {
                if $$P_token == $$U_EOF_CODE {
                    return 1;
                }
                $$P_token = -1;
                continue;
            }
        }

        // reduction by production $$P_n
        let $$P_ridx: u32 = ($$P_n as! u32) % $$U_PROD_CAP;
        let $$P_p: u32 = $$P_prod[$$P_ridx];
        let $$P_rhs_len: u32 = $$P_p & 255;
        let $$P_base: u32 = ($$P_vals.len as! u32) - $$P_rhs_len - 1;
        assert($$P_base < $$P_states.len && $$P_base < $$P_vals.len);
        var $$P_set_val = false;
        if ($$P_p & 0x1000000) != 0 {
            $$P_set_val = true;
            let $$P_v = $$P_vals[$$P_base..];
            let $$P_actk = $$P_act_kind[$$P_ridx];

"""
    };

    let part2 = if a.use_direct {
        if cfg.fixed_stack {
            """
        } else if $$P_rhs_len == 0 {
            $$P_val = $$TSym.Empty;
            $$P_set_val = true;
        }

        // Direct 1-load goto + register-resident unit-chain collapse (both LR(0) and lookahead!)
        let $$P_lhs: u32 = ($$P_p >> 8) & 65535;
        let $$P_base_s: u32 = $$P_states[$$P_base % 256];
        let $$P_gr: u32 = $$P_dgoto_row[$$P_base_s % $$U_STATE_CAP];
        $$P_state = $$P_dgoto[($$P_gr + $$P_lhs) % $$U_DGOTO_CAP];
        loop {
            let $$P_ul: u32 = $$P_unit_lhs[$$P_state % $$U_STATE_CAP];
            if $$P_ul != 0 {
                $$P_state = $$P_dgoto[($$P_gr + $$P_ul) % $$U_DGOTO_CAP];
                continue;
            }
            if $$P_token < 0 { break; }
            let $$P_nro: i32 = $$P_act_row[$$P_state % $$U_STATE_CAP];
            if $$P_nro < 0 { break; }
            let $$P_na: i32 = $$P_dact[(($$P_nro as! u32) + ($$P_token as! u32)) % $$U_DACT_CAP];
            if $$P_na >= 0 { break; }
            let $$P_np: u32 = $$P_prod[((0 as! u32) - ($$P_na as! u32)) % $$U_PROD_CAP];
            if ($$P_np & 0x10000FF) != 1 { break; }
            $$P_state = $$P_dgoto[($$P_gr + (($$P_np >> 8) & 65535)) % $$U_DGOTO_CAP];
        }
        let $$P_top: u32 = $$P_base + 1;
        if $$P_top >= 256 { lex.error("parser stack overflow"); return 1; }
        let $$P_ti = $$P_top % 256;
        $$P_states[$$P_ti] = $$P_state as! u16;
        if $$P_set_val {
            $$P_vals[$$P_ti] = $$P_val;
        }
        $$P_sp = $$P_top + 1;
    }
}
"""
        } else {
            """
        } else if $$P_rhs_len == 0 {
            $$P_val = $$TSym.Empty;
            $$P_set_val = true;
        }

        // Direct 1-load goto + register-resident unit-chain collapse (both LR(0) and lookahead!)
        let $$P_lhs: u32 = ($$P_p >> 8) & 65535;
        let $$P_base_s: u32 = $$P_states[$$P_base];
        let $$P_gr: u32 = $$P_dgoto_row[$$P_base_s % $$U_STATE_CAP];
        $$P_state = $$P_dgoto[($$P_gr + $$P_lhs) % $$U_DGOTO_CAP];
        loop {
            let $$P_ul: u32 = $$P_unit_lhs[$$P_state % $$U_STATE_CAP];
            if $$P_ul != 0 {
                $$P_state = $$P_dgoto[($$P_gr + $$P_ul) % $$U_DGOTO_CAP];
                continue;
            }
            if $$P_token < 0 { break; }
            let $$P_nro: i32 = $$P_act_row[$$P_state % $$U_STATE_CAP];
            if $$P_nro < 0 { break; }
            let $$P_na: i32 = $$P_dact[(($$P_nro as! u32) + ($$P_token as! u32)) % $$U_DACT_CAP];
            if $$P_na >= 0 { break; }
            let $$P_np: u32 = $$P_prod[((0 as! u32) - ($$P_na as! u32)) % $$U_PROD_CAP];
            if ($$P_np & 0x10000FF) != 1 { break; }
            $$P_state = $$P_dgoto[($$P_gr + (($$P_np >> 8) & 65535)) % $$U_DGOTO_CAP];
        }
        if $$P_rhs_len == 0 {
            $$P_states.push($$P_state as! u16);
            $$P_vals.push($$P_val);
        } else {
            let $$P_top: u32 = $$P_base + 1;
            assert($$P_top < $$P_states.len && $$P_top < $$P_vals.len);
            $$P_states[$$P_top] = $$P_state as! u16;
            if $$P_set_val {
                $$P_vals[$$P_top] = $$P_val;
            }
            if $$P_rhs_len > 1 {
                $$X_POP
            }
        }
    }
}
"""
        }
    } else if cfg.fixed_stack {
        """
        } else if $$P_rhs_len == 0 {
            $$P_val = $$TSym.Empty;
            $$P_set_val = true;
        }

        // consult goto table (check-free .rodata loads + cursor stack)
        let $$P_lhs: u32 = ($$P_p >> 8) & 65535;
        let $$P_base_s: u32 = $$P_states[$$P_base % 256];
        let $$P_g: u32 = ($$P_pgo[$$P_lhs % $$U_PGO_CAP] as! u32);
        let $$P_j: u32 = $$P_g + $$P_base_s + 1;
        if $$P_j >= $$U_LAST {
            $$P_state = ($$P_act[$$P_g % $$U_ACT_CAP] as! u32);
        } else {
            $$P_state = ($$P_act[$$P_j % $$U_ACT_CAP] as! u32);
            if $$P_chk[$$P_state % $$U_STATE_CAP] != (0x8000 | $$P_lhs) {
                $$P_state = ($$P_act[$$P_g % $$U_ACT_CAP] as! u32);
            }
        }
        loop {
            let $$P_ul: u32 = $$P_unit_lhs[$$P_state % $$U_STATE_CAP];
            if $$P_ul == 0 { break; }
            let $$P_ug: u32 = ($$P_pgo[$$P_ul % $$U_PGO_CAP] as! u32);
            let $$P_uj: u32 = $$P_ug + $$P_base_s + 1;
            if $$P_uj >= $$U_LAST {
                $$P_state = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
            } else {
                $$P_state = ($$P_act[$$P_uj % $$U_ACT_CAP] as! u32);
                if $$P_chk[$$P_state % $$U_STATE_CAP] != (0x8000 | $$P_ul) {
                    $$P_state = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
                }
            }
        }
        let $$P_top: u32 = $$P_base + 1;
        if $$P_top >= 256 { lex.error("parser stack overflow"); return 1; }
        let $$P_ti = $$P_top % 256;
        $$P_states[$$P_ti] = $$P_state as! u16;
        if $$P_set_val {
            $$P_vals[$$P_ti] = $$P_val;
        }
        $$P_sp = $$P_top + 1;
    }
}
"""
    } else {
        """
        } else if $$P_rhs_len == 0 {
            $$P_val = $$TSym.Empty;
            $$P_set_val = true;
        }

        // consult goto table (check-free .rodata loads via power-of-2 mask)
        let $$P_lhs: u32 = ($$P_p >> 8) & 65535;
        let $$P_base_s: u32 = $$P_states[$$P_base];
        let $$P_g: u32 = ($$P_pgo[$$P_lhs % $$U_PGO_CAP] as! u32);
        let $$P_j: u32 = $$P_g + $$P_base_s + 1;
        if $$P_j >= $$U_LAST {
            $$P_state = ($$P_act[$$P_g % $$U_ACT_CAP] as! u32);
        } else {
            $$P_state = ($$P_act[$$P_j % $$U_ACT_CAP] as! u32);
            if $$P_chk[$$P_state % $$U_STATE_CAP] != (0x8000 | $$P_lhs) {
                $$P_state = ($$P_act[$$P_g % $$U_ACT_CAP] as! u32);
            }
        }
        loop {
            let $$P_ul: u32 = $$P_unit_lhs[$$P_state % $$U_STATE_CAP];
            if $$P_ul == 0 { break; }
            let $$P_ug: u32 = ($$P_pgo[$$P_ul % $$U_PGO_CAP] as! u32);
            let $$P_uj: u32 = $$P_ug + $$P_base_s + 1;
            if $$P_uj >= $$U_LAST {
                $$P_state = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
            } else {
                $$P_state = ($$P_act[$$P_uj % $$U_ACT_CAP] as! u32);
                if $$P_chk[$$P_state % $$U_STATE_CAP] != (0x8000 | $$P_ul) {
                    $$P_state = ($$P_act[$$P_ug % $$U_ACT_CAP] as! u32);
                }
            }
        }
        if $$P_rhs_len == 0 {
            $$P_states.push($$P_state as! u16);
            $$P_vals.push($$P_val);
        } else {
            let $$P_top: u32 = $$P_base + 1;
            assert($$P_top < $$P_states.len && $$P_top < $$P_vals.len);
            $$P_states[$$P_top] = $$P_state as! u16;
            if $$P_set_val {
                $$P_vals[$$P_top] = $$P_val;
            }
            if $$P_rhs_len > 1 {
                $$X_POP
            }
        }
    }
}
"""
    };

    emit_template(g, cfg, outs.out, part0_err);
    emit_template(g, cfg, outs.out, part0);
    if outs.init_code.len > 0 {
        outs.out.append("    ");
        outs.out.append(outs.init_code);
        outs.out.push('\n');
    }
    emit_template(g, cfg, outs.out, part1_shift);
    outs.out.append("                    ");
    cfg.emit_prefix(outs.out);
    if cfg.fixed_stack {
        outs.out.append("_vals[");
        cfg.emit_prefix(outs.out);
        outs.out.append("_si] = ");
        if g.has_ref_union {
            outs.out.append("match ");
            cfg.emit_prefix(outs.out);
            outs.out.append("_lval {\n                        Empty => ");
            cfg.emit_sym_type(outs.out);
            outs.out.append(".Empty,\n");
            for idx in 0..g.tok_variants.len {
                let vname = pool.get(g.tok_variants[idx]);
                let vbody = pool.get(g.tok_bodies[idx]);
                format(outs.out, "                        ", vname, " v => ");
                cfg.emit_sym_type(outs.out);
                format(outs.out, ".", vname, " { ");
                emit_tok_to_sym_fields(outs.out, vbody);
                outs.out.append(" },\n");
            }
            outs.out.append("                    };");
        } else {
            cfg.emit_prefix(outs.out);
            outs.out.append("_lval;");
        }
    } else if g.has_ref_union {
        outs.out.append("_vals.push(match ");
        cfg.emit_prefix(outs.out);
        outs.out.append("_lval {\n                        Empty => ");
        cfg.emit_sym_type(outs.out);
        outs.out.append(".Empty,\n");
        for idx in 0..g.tok_variants.len {
            let vname = pool.get(g.tok_variants[idx]);
            let vbody = pool.get(g.tok_bodies[idx]);
            format(outs.out, "                        ", vname, " v => ");
            cfg.emit_sym_type(outs.out);
            format(outs.out, ".", vname, " { ");
            emit_tok_to_sym_fields(outs.out, vbody);
            outs.out.append(" },\n");
        }
        outs.out.append("                    });");
    } else {
        outs.out.append("_vals.push(");
        cfg.emit_prefix(outs.out);
        outs.out.append("_lval);");
    }
    emit_template(g, cfg, outs.out, part1_after_shift);
    outs.out.append("\n        ");
    outs.out.append(outs.actions);
    outs.out.push('\n');
    emit_template(g, cfg, outs.out, part2);
    outs.out.push('\n');
}

fn emit_other_tables(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    let np = g.nprod();

    // prod: packed (rhs_len:8 | lhs:16 | has_action:1) per production
    var prod: u32[>..] = [];
    prod.push(0);
    for i in 1..np {
        let rhs_len: u32 = (g.prods[i].len - 2) as! u32;
        let lhs:     u32 = g.prods[i].lhs as! u32;
        let act_bit: u32 = if g.prods[i].has_action { 0x1000000 } else { 0 };
        prod.push((rhs_len & 255) | ((lhs & 65535) << 8) | act_bit);
    }
    let prod_p2 = emit_pow2_u32_table(cfg, outs.out, "prod", prod, 8, 0);
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_PROD_CAP = ", prod_p2, ";\n");

    // unit_lhs: nonzero LHS nonterminal for pure LR(0) unit-passthrough states
    // (no shift/lookahead, default reduce with rhs_len == 1 and no semantic action)
    var unit_lhs: u32[>..] = [];
    unit_lhs.resize(a.nstate, 0);
    for s in 0..a.nstate {
        if a.indgo[s] == YYFLAG && a.defact[s] > 0 {
            let pid = a.defact[s];
            if pid < g.prods.len && g.prods[pid].len - 2 == 1 && !g.prods[pid].has_action {
                unit_lhs[s] = g.prods[pid].lhs as! u32;
            }
        }
    }
    let _ = emit_pow2_u32_table(cfg, outs.out, "unit_lhs", unit_lhs, 16, 0);

    // Dense deduplicated action enum so Goose emits a compact native C `switch` jump table
    outs.out.append("\nenum ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("Act {\n    None,");
    for i in 1..g.act_bodies.len + 1 {
        format(outs.out, "\n    A", i, ",");
    }
    outs.out.append("\n}\n\nconst ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_act_kind: ");
    cfg.emit_pascal_prefix(outs.out);
    format(outs.out, "Act[", prod_p2, "] = [");
    for i in 0..prod_p2 {
        if i % 8 == 0 { outs.out.append("\n    "); } else { outs.out.push(' '); }
        cfg.emit_pascal_prefix(outs.out);
        if i >= 1 && i < np && g.prods[i].act_id > 0 {
            format(outs.out, "Act.A", g.prods[i].act_id, ",");
        } else {
            outs.out.append("Act.None,");
        }
    }
    outs.out.append("\n];\n");

    if !a.use_direct {
        // chk: expected incoming symbol per state (unsigned: tok for terminals, 0x8000|lhs for nonterminals)
        var chk: u32[>..] = [];
        chk.resize(a.nstate, 0xFFFF);
        for i: i32 in 0..g.ntokens() + 1 {
            var j = a.tstates[i];
            while j != 0 {
                chk[j] = i as! u32;
                j = a.mstates[j];
            }
        }
        for i: i32 in 0..g.nnonter() + 1 {
            var j = a.ntstates[i];
            while j != 0 {
                chk[j] = 0x8000 | (i as! u32);
                j = a.mstates[j];
            }
        }
        let _ = emit_pow2_u32_table(cfg, outs.out, "chk", chk, 10, 0xFFFF);
        let _ = emit_pow2_table(cfg, outs.out, "def", a.defact[..a.nstate], 10, 0);
    }

    // tok1: ASCII / 0..255 token map
    var tok1: i32[256] = [0; 256];
    var max1: i32      = 0;
    for i: i32 in 1..g.ntokens() + 1 {
        let v = g.tokens[i].value;
        if v >= 0 && v < 256 {
            if tok1[v] != 0 {
                print("yacc bug -- cannot have 2 different Ts with same value");
                g.nerrors += 1;
            }
            tok1[v] = i;
            if v > max1 { max1 = v; }
        }
    }
    for i in 0..max1 + 1 {
        if tok1[i] == 0 { tok1[i] = YYLEXUNK; }
    }
    let tok1_p2 = emit_pow2_table(cfg, outs.out, "tok1", tok1[..max1 + 1], 10, YYLEXUNK);
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_TOK1_CAP = ", tok1_p2, ";\n");

    // tok2: PRIVATE..PRIVATE+255 token map
    var tok2: i32[256] = [0; 256];
    var max2: i32      = 0;
    for i: i32 in 1..g.ntokens() + 1 {
        let v = g.tokens[i].value - PRIVATE;
        if v >= 0 && v < 256 {
            if tok2[v] != 0 {
                print("yacc bug -- cannot have 2 different Ts with same value");
                g.nerrors += 1;
            }
            tok2[v] = i;
            if v > max2 { max2 = v; }
        }
    }
    let tok2_p2 = emit_pow2_table(cfg, outs.out, "tok2", tok2[..max2 + 1], 10, 0);
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_TOK2_CAP = ", tok2_p2, ";\n");

    // tok3: sparse fallback map for everything else
    outs.out.push('\n');
    var tok3: i32[>..] = [];
    for i: i32 in 1..g.ntokens() + 1 {
        let v = g.tokens[i].value;
        if (v >= 0 && v < 256) || (v >= PRIVATE && v < 256 + PRIVATE) { continue; }
        tok3.push(v);
        tok3.push(i);
    }
    tok3.push(0);
    emit_int_table(cfg, outs.out, "tok3", tok3, 10);
    outs.out.push('\n');

    // Custom %error messages
    outs.out.append("\nstruct ");
    cfg.emit_pascal_prefix(outs.out);
    outs.out.append("ErrorMessage {\n    state: i32,\n    token: i32,\n    msg: const u8[:],\n}\n\nconst ");
    cfg.emit_prefix(outs.out);
    outs.out.append("_error_messages: ");
    cfg.emit_pascal_prefix(outs.out);
    format(outs.out, "ErrorMessage[", g.err_decls.len, "] = [\n");
    for ed in g.err_decls {
        let st, tok = simulate_error_path(a, pool, g, cfg, ed.line, ed.tok_off, ed.tok_len);
        outs.out.append("    ");
        cfg.emit_pascal_prefix(outs.out);
        format(outs.out, "ErrorMessage { state: ", st, ", token: ", tok, ", msg: ", pool.get(ed.msg), " },\n");
    }
    outs.out.append("];\n");

    emit_parser_driver(a, pool, g, cfg, outs);
}
