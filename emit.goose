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
    let exca_p2 = emit_pow2_table(cfg, outs.out, "exca", a.exca, 2, 0);
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_EXCA_CAP = ", exca_p2, ";\n\nlet ");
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

fn emit_packed_tables(a: Automaton&, g: Grammar&, cfg: Config&, outs: Outputs&) {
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
                if tpl[i + 4..i + 7] == "STK" {
                    dst.append(if cfg.fixed_stack { "[..128]" } else { "[>..<]" });
                    i += 7;
                    continue;
                }
                if tpl[i + 4..i + 7] == "CHK" {
                    if cfg.fixed_stack {
                        dst.append("if ");
                        cfg.emit_prefix(dst);
                        dst.append("_states.len >= ");
                        cfg.emit_prefix(dst);
                        dst.append("_states.cap { lex.error(\"parser stack overflow\"); return 1; } ");
                    }
                    i += 7;
                    continue;
                }
                if tpl[i + 4..i + 7] == "POP" {
                    if cfg.fixed_stack {
                        dst.append("for _ in 0..");
                        cfg.emit_prefix(dst);
                        dst.append("_rhs_len - 1 { ");
                        cfg.emit_prefix(dst);
                        dst.append("_states.pop(); ");
                        cfg.emit_prefix(dst);
                        dst.append("_vals.pop(); }");
                    } else {
                        cfg.emit_prefix(dst);
                        dst.append("_states.pop_n(");
                        cfg.emit_prefix(dst);
                        dst.append("_rhs_len - 1); ");
                        cfg.emit_prefix(dst);
                        dst.append("_vals.pop_n(");
                        cfg.emit_prefix(dst);
                        dst.append("_rhs_len - 1);");
                    }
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

fn emit_parser_driver(pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    if !cfg.no_lines {
        outs.out.append("\n// yaccpar\n");
    }

    let part0_err = if cfg.fixed_stack {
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
            let act_s: i32 = $$P_act[n % $$U_ACT_CAP];
            if $$P_chk[act_s % $$U_STATE_CAP] == tok {
                if expected.len == expected.cap {
                    return res;
                }
                expected.push(tok);
            }
        }
        tok += 1;
    }

    if $$P_def[state % $$U_STATE_CAP] == -2 {
        var i: u32 = 0;
        while $$P_exca[i % $$U_EXCA_CAP] != -1 || $$P_exca[(i + 1) % $$U_EXCA_CAP] != state {
            i += 2;
        }
        i += 2;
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
            let act_s: i32 = $$P_act[n % $$U_ACT_CAP];
            if $$P_chk[act_s % $$U_STATE_CAP] == tok {
                if expected.len == expected.cap {
                    return res;
                }
                expected.push(tok);
            }
        }
        tok += 1;
    }

    if $$P_def[state % $$U_STATE_CAP] == -2 {
        var i: u32 = 0;
        while $$P_exca[i % $$U_EXCA_CAP] != -1 || $$P_exca[(i + 1) % $$U_EXCA_CAP] != state {
            i += 2;
        }
        i += 2;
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

    let part0 = """

inline fn $$P_lex1$$X_SIG -> i32, i32, $$L {
    let ch, lval = $$X_LEX;
    var tok: i32 = 0;
    if ch >= $$U_PRIVATE && ch < $$U_PRIVATE + $$P_tok2.len {
        tok = $$P_tok2[ch - $$U_PRIVATE];
    } else if ch > 0 && ch < $$P_tok1.len {
        tok = $$P_tok1[ch];
    } else if ch <= 0 {
        tok = $$P_tok1[0];
    } else {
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
    return ch, tok, lval;
}

fn $$P_parse<L, C>(lex: L&, ctx: C&) -> i32 {
    var $$P_states: u16$$X_STK = [];
    var $$P_vals: $$TSym$$X_STK = [];
    var $$P_val: $$TSym = $$TSym.Empty;
    var $$P_lval: $$L = $$L.Empty;
    var $$P_state: u32 = 0;
    var $$P_char: i32 = -1;
    var $$P_token: i32 = -1;
    var $$P_errflag: i32 = 0;
""";

    let part1_shift = """
    $$P_states.push(0);
    $$P_vals.push($$TSym.Empty);

    loop {
        // newstate: try shift (check-free .rodata loads via power-of-2 mask)
        let $$P_sidx = $$P_state % $$U_STATE_CAP;
        var $$P_n: i32 = $$P_pact[$$P_sidx];
        if $$P_n > $$U_FLAG {
            if $$P_char < 0 {
                $$P_char, $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            $$P_n += $$P_token;
            if $$P_n >= 0 && $$P_n < $$U_LAST {
                let $$P_act_s: u32 = ($$P_act[$$P_n % $$U_ACT_CAP] as! u32);
                if $$P_chk[$$P_act_s % $$U_STATE_CAP] == $$P_token {
                    $$P_char = -1;
                    $$P_token = -1;
                    $$P_state = $$P_act_s;
                    if $$P_errflag > 0 {
                        $$P_errflag -= 1;
                    }
                    $$X_CHK$$P_states.push($$P_state as! u16);
""";

    let part1_after_shift = """
                    continue;
                }
            }
        }

        // default state action
        $$P_n = $$P_def[$$P_sidx];
        if $$P_n == -2 {
            if $$P_char < 0 {
                $$P_char, $$P_token, $$P_lval = $$P_lex1($$X_ARG);
            }
            var $$P_xi: u32 = 0;
            loop {
                if $$P_exca[$$P_xi % $$U_EXCA_CAP] == -1 && $$P_exca[($$P_xi + 1) % $$U_EXCA_CAP] == ($$P_state as! i32) {
                    break;
                }
                $$P_xi += 2;
            }
            $$P_xi += 2;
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
                        if $$P_chk[$$P_es % $$U_STATE_CAP] == $$U_ERR_CODE {
                            $$P_state = $$P_es;
                            $$X_CHK$$P_states.push($$P_state as! u16);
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
                $$P_char = -1;
                $$P_token = -1;
                continue;
            }
        }

        // reduction by production $$P_n
        let $$P_nt: i32 = $$P_n;
        let $$P_ridx = ($$P_nt as! u32) % $$U_PROD_CAP;
        let $$P_rhs_len: i64 = $$P_r2[$$P_ridx];
        let $$P_base: i64 = $$P_vals.len - $$P_rhs_len - 1;
        assert($$P_base >= 0 && $$P_base < $$P_states.len && $$P_base < $$P_vals.len);
        var $$P_set_val = true;
        {
            let $$P_v = $$P_vals[$$P_base..];

""";

    let part2 = """
        }

        // consult goto table (check-free .rodata loads via power-of-2 mask)
        let $$P_lhs: u32 = ($$P_r1[$$P_ridx] as! u32);
        let $$P_g: u32 = ($$P_pgo[$$P_lhs % $$U_PGO_CAP] as! u32);
        let $$P_j: u32 = $$P_g + $$P_states[$$P_base] + 1;
        if $$P_j >= $$U_LAST {
            $$P_state = ($$P_act[$$P_g % $$U_ACT_CAP] as! u32);
        } else {
            $$P_state = ($$P_act[$$P_j % $$U_ACT_CAP] as! u32);
            if $$P_chk[$$P_state % $$U_STATE_CAP] != -($$P_lhs as i64) {
                $$P_state = ($$P_act[$$P_g % $$U_ACT_CAP] as! u32);
            }
        }
        if $$P_rhs_len == 0 {
            $$X_CHK$$P_states.push($$P_state as! u16);
            $$P_vals.push($$P_val);
        } else {
            let $$P_top: i64 = $$P_base + 1;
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
""";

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
    if g.has_ref_union {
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

    // r1: LHS nonterminal per production (power-of-2 padded .rodata table)
    var r1: i32[>..] = [];
    r1.push(0);
    for i in 1..np {
        r1.push(g.prods[i].lhs);
    }
    let prod_p2 = emit_pow2_table(cfg, outs.out, "r1", r1, 10, 0);
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    format(outs.out, "_PROD_CAP = ", prod_p2, ";\n");

    // r2: RHS symbol count per production
    var r2: i32[>..] = [];
    r2.push(0);
    for i in 1..np {
        r2.push(g.prods[i].len - 2);
    }
    let _ = emit_pow2_table(cfg, outs.out, "r2", r2, 10, 0);

    // chk: expected incoming symbol per state
    var chk: i32[>..] = [];
    chk.resize(a.nstate, YYFLAG);
    for i: i32 in 0..g.ntokens() + 1 {
        var j = a.tstates[i];
        while j != 0 {
            chk[j] = i;
            j = a.mstates[j];
        }
    }
    for i: i32 in 0..g.nnonter() + 1 {
        var j = a.ntstates[i];
        while j != 0 {
            chk[j] = -i;
            j = a.mstates[j];
        }
    }
    let _ = emit_pow2_table(cfg, outs.out, "chk", chk, 10, YYFLAG);
    let _ = emit_pow2_table(cfg, outs.out, "def", a.defact[..a.nstate], 10, 0);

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
    emit_int_table(cfg, outs.out, "tok1", tok1[..max1 + 1], 10);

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
    emit_int_table(cfg, outs.out, "tok2", tok2[..max2 + 1], 10);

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

    emit_parser_driver(pool, g, cfg, outs);
}
