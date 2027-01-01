// .y grammar file lexer and parser (preamble, %union, directives, rules, actions).
import .types;

root struct Reader {
    src:       u8[>..] = [],
    pos:       i64     = 0,
    line:      i32     = 1,
    peek_line: i32     = 0,
    tok_text:  u8[>..] = [],
    num_val:   i32     = 0,
}

fn next_byte(r: Reader&) -> i32 {
    guard r.pos < r.src.len else { return -1; }
    let c = r.src[r.pos];
    r.pos += 1;
    return c;
}

fn unread(r: Reader&) {
    if r.pos > 0 {
        r.pos -= 1;
    }
}

fn fail(r: Reader&, g: Grammar&, cfg: Config&, msg: const u8[:]) {
    g.report_error(cfg, r.line, msg);
}

fn skip_comment(r: Reader&, g: Grammar&, cfg: Config&) -> i32 {
    let c = r.next_byte();
    if c == '/' {
        loop {
            let ch = r.next_byte();
            guard ch >= 0 else { r.fail(g, cfg, "EOF inside comment"); return 0; }
            if ch == '\n' { return 1; }
        }
    }
    guard c == '*' else { r.fail(g, cfg, "illegal comment"); return 0; }
    var nl: i32 = 0;
    var ch = r.next_byte();
    loop {
        guard ch >= 0 else { r.fail(g, cfg, "EOF inside comment"); return nl; }
        if ch == '*' {
            ch = r.next_byte();
            if ch == '/' { return nl; }
            continue;
        }
        if ch == '\n' { nl += 1; }
        ch = r.next_byte();
    }
}

fn read_word(r: Reader&, first: i32) {
    r.tok_text.clear();
    var c = first;
    while c >= 0 && (is_word(c) || is_digit(c) || c == '.' || c == '$') {
        r.tok_text.push(c as! u8);
        c = r.next_byte();
    }
    if c >= 0 { r.unread(); }
}

fn parse_char_literal(r: Reader&, g: Grammar&, cfg: Config&, s: const u8[:]) -> i32 {
    guard s.len >= 3 else { r.fail(g, cfg, "invalid character token"); return 0; }
    var idx: i64 = 1;
    var val: i32 = 0;
    if s[idx] == '\\' {
        idx += 1;
        guard idx < s.len - 1 else { r.fail(g, cfg, "invalid escape in character token"); return 0; }
        let esc = s[idx];
        idx += 1;
        val = match esc {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            'v' => 11,
            'f' => 12,
            'b' => 8,
            'a' => 7,
            '\\' => '\\',
            '\'' => '\'',
            '"' => '"',
            '0' => 0,
            _ => esc,
        };
    } else {
        val = s[idx];
        idx += 1;
    }
    if idx != s.len - 1 {
        r.fail(g, cfg, "character token too long");
    }
    if val == 0 {
        r.fail(g, cfg, "token value 0 is illegal");
    }
    return val;
}

fn define_symbol(r: Reader&, pool: StrPool&, g: Grammar&, cfg: Config&, is_nt: bool, s: const u8[:]) -> i32 {
    if is_nt {
        let id = g.nonterms.len as! i32;
        g.nonterms.push(Nonterm { name: pool.add(s) });
        return NTBASE + id;
    }
    var val: i32 = 0;
    var noconst = false;
    if s.len > 0 && (s[0] == '\'' || s[0] == '"') {
        val = r.parse_char_literal(g, cfg, s);
        noconst = true;
    } else {
        val = g.extval;
        g.extval += 1;
        if s.len > 0 && s[0] == '$' {
            noconst = true;
        }
    }
    let id = g.tokens.len as! i32;
    g.tokens.push(Token { name: pool.add(s), noconst: noconst, value: val });
    return id;
}

// mode: 0 = define as token if missing, 1 = define as nonterm if missing, 2 = must exist
fn find_symbol(r: Reader&, pool: StrPool&, g: Grammar&, cfg: Config&, mode_in: i32, s: const u8[:]) -> i32 {
    var mode = mode_in;
    if s.len > 0 && (s[0] == '"' || s[0] == '\'') {
        mode = 0;
    }
    for i in 0..g.tokens.len {
        if pool.eq(g.tokens[i].name, s) {
            return i as! i32;
        }
    }
    for i in 0..g.nonterms.len {
        if pool.eq(g.nonterms[i].name, s) {
            return NTBASE + (i as! i32);
        }
    }
    if mode > 1 {
        r.fail(g, cfg, str(s, " should have been defined earlier"));
    }
    return r.define_symbol(pool, g, cfg, mode != 0, s);
}

fn lookup_directive(w: const u8[:]) -> GramTok, bool {
    if w == "binary" || w == "nonassoc" { return GramTok.NonAssoc, true; }
    if w == "left" { return GramTok.Left, true; }
    if w == "prec" { return GramTok.Prec, true; }
    if w == "right" { return GramTok.Right, true; }
    if w == "start" { return GramTok.Start, true; }
    if w == "term" || w == "token" { return GramTok.Term, true; }
    if w == "type" { return GramTok.TypeDef, true; }
    if w == "union" || w == "struct" { return GramTok.Union, true; }
    if w == "error" { return GramTok.Error, true; }
    if w == "init" { return GramTok.Init, true; }
    if w == "scan" { return GramTok.Scan, true; }
    if w == "lex_ctx" { return GramTok.LexCtx, true; }
    return GramTok.Eof, false;
}

fn next_token(r: Reader&, pool: StrPool&, g: Grammar&, cfg: Config&) -> GramTok {
    r.tok_text.clear();
    var c: i32 = 0;
    loop {
        r.line += r.peek_line;
        r.peek_line = 0;
        c = r.next_byte();
        while c == ' ' || c == '\n' || c == '\t' || c == 11 || c == '\r' {
            if c == '\n' { r.line += 1; }
            c = r.next_byte();
        }
        if c != '/' { break; }
        r.line += r.skip_comment(g, cfg);
    }

    if c < 0 { return GramTok.Eof; }
    if c == '{' {
        r.unread();
        return GramTok.Char { c: '=' };
    }
    if c == '<' {
        c = r.next_byte();
        while c != '>' && c >= 0 && c != '\n' {
            r.tok_text.push(c as! u8);
            c = r.next_byte();
        }
        guard c == '>' else { r.fail(g, cfg, "unterminated < ... > clause"); return GramTok.Eof; }
        for i in 1..g.types.len {
            if pool.eq(g.types[i], r.tok_text) {
                r.num_val = i as! i32;
                return GramTok.TypeName;
            }
        }
        r.num_val = g.types.len as! i32;
        g.types.push(pool.add(r.tok_text));
        return GramTok.TypeName;
    }
    if c == '"' || c == '\'' {
        let quote = c;
        r.tok_text.push(c as! u8);
        loop {
            c = r.next_byte();
            guard c >= 0 && c != '\n' else { r.fail(g, cfg, "illegal or missing ' or \""); return GramTok.Eof; }
            if c == '\\' {
                r.tok_text.push('\\');
                c = r.next_byte();
                guard c >= 0 else { r.fail(g, cfg, "EOF in literal"); return GramTok.Eof; }
                r.tok_text.push(c as! u8);
            } else if c == quote {
                r.tok_text.push(c as! u8);
                return GramTok.Ident;
            } else {
                r.tok_text.push(c as! u8);
            }
        }
    }
    if c == '%' {
        c = r.next_byte();
        if c == '%' { return GramTok.Mark; }
        if c == '=' { return GramTok.Prec; }
        if c == '{' { return GramTok.LCurly; }
        r.read_word(c);
        let dir, ok = lookup_directive(r.tok_text);
        guard ok else {
            r.fail(g, cfg, str("invalid escape or illegal reserved word: ", r.tok_text));
            return GramTok.Eof;
        }
        return dir;
    }
    if is_digit(c) {
        r.num_val = c - '0';
        loop {
            c = r.next_byte();
            if !is_digit(c) { break; }
            r.num_val = r.num_val * 10 + (c - '0');
        }
        if c >= 0 { r.unread(); }
        return GramTok.Number;
    }
    if !(is_word(c) || c == '.' || c == '$') {
        return GramTok.Char { c: c as! u8 };
    }

    r.read_word(c);

    // Peek ahead to distinguish `name:` (LHS) from `name`
    c = r.next_byte();
    while c == ' ' || c == '\t' || c == '\n' || c == 11 || c == '\r' || c == '/' {
        if c == '\n' { r.peek_line += 1; }
        if c == '/' { r.peek_line += r.skip_comment(g, cfg); }
        c = r.next_byte();
    }
    if c == ':' {
        return GramTok.IdentColon;
    }
    if c >= 0 { r.unread(); }
    return GramTok.Ident;
}

fn body_has_ref(body: const u8[:]) -> bool {
    var i: i64 = 0;
    let n = body.len;
    while i < n {
        let c = body[i];
        if c == '/' && i + 1 < n && body[i + 1] == '/' {
            while i < n && body[i] != '\n' { i += 1; }
            continue;
        }
        if c == '/' && i + 1 < n && body[i + 1] == '*' {
            i += 2;
            while i + 1 < n && !(body[i] == '*' && body[i + 1] == '/') { i += 1; }
            i += 2;
            continue;
        }
        if c == '"' || c == '\'' {
            let q = c;
            i += 1;
            while i < n {
                if body[i] == '\\' { i += 2; continue; }
                if body[i] == q { i += 1; break; }
                i += 1;
            }
            continue;
        }
        if c == '&' { return true; }
        i += 1;
    }
    return false;
}

fn scan_union_variants(pool: StrPool&, g: Grammar&, src: const u8[:]) {
    var depth: i32 = 0;
    var i:     i64 = 0;
    let n = src.len;
    var last_start: i64 = -1;
    var last_end:   i64 = -1;
    var cur_name = StrSpan { off: 0, len: 0 };
    var has_name = false;
    var body_start: i64 = 0;
    while i < n {
        let c = src[i];
        if c == '/' && i + 1 < n && src[i + 1] == '/' {
            while i < n && src[i] != '\n' { i += 1; }
            continue;
        }
        if c == '/' && i + 1 < n && src[i + 1] == '*' {
            i += 2;
            while i + 1 < n && !(src[i] == '*' && src[i + 1] == '/') { i += 1; }
            i += 2;
            continue;
        }
        if c == '"' || c == '\'' {
            let q = c;
            i += 1;
            while i < n {
                if src[i] == '\\' { i += 2; continue; }
                if src[i] == q { i += 1; break; }
                i += 1;
            }
            continue;
        }
        if depth == 0 {
            if is_word(c) {
                let st = i;
                while i < n && (is_word(src[i]) || is_digit(src[i])) { i += 1; }
                last_start = st;
                last_end = i;
                continue;
            }
            if c == '{' {
                if last_start >= 0 && last_end > last_start {
                    let vname = src[last_start..last_end];
                    g.add_payload_variant(pool, vname);
                    cur_name = pool.add(vname);
                    has_name = true;
                } else {
                    has_name = false;
                }
                last_start = -1;
                last_end = -1;
                body_start = i + 1;
                depth += 1;
            } else if c == ',' {
                last_start = -1;
                last_end = -1;
            }
            i += 1;
        } else {
            if c == '{' {
                depth += 1;
            } else if c == '}' {
                depth -= 1;
                if depth == 0 && has_name {
                    let vbody = src[body_start..i];
                    if body_has_ref(vbody) {
                        g.has_ref_union = true;
                    } else {
                        g.tok_variants.push(cur_name);
                        g.tok_bodies.push(pool.add(vbody));
                    }
                    has_name = false;
                }
            }
            i += 1;
        }
    }
}

fn emit_sym_accessor(dst: u8[>..]&, cfg: Config&, vname: const u8[:]) {
    dst.append("inline fn ");
    cfg.emit_prefix(dst);
    format(dst, "_as_", vname, "(s: ");
    cfg.emit_sym_type(dst);
    dst.append(") -> ");
    cfg.emit_sym_type(dst);
    format(dst, ".", vname, " {\n    match s {\n        ", vname, " v => v,\n        _ => abort(\"");
    cfg.emit_prefix(dst);
    dst.append("\"),\n    }\n}\n\n");
}

fn parse_scan_byte(r: Reader&, g: Grammar&, cfg: Config&) -> i32 {
    var c = r.next_byte();
    while c == ' ' || c == '\t' || c == '\r' {
        c = r.next_byte();
    }
    if c == '\'' {
        var lit: u8[>..] = [];
        lit.push('\'');
        loop {
            c = r.next_byte();
            guard c >= 0 && c != '\n' else { r.fail(g, cfg, "unterminated char in %scan"); return 0; }
            if c == '\\' {
                lit.push('\\');
                c = r.next_byte();
                guard c >= 0 else { r.fail(g, cfg, "EOF in %scan escape"); return 0; }
                lit.push(c as! u8);
            } else if c == '\'' {
                lit.push('\'');
                break;
            } else {
                lit.push(c as! u8);
            }
        }
        return r.parse_char_literal(g, cfg, lit);
    }
    if is_digit(c) {
        var v: i32 = c - '0';
        loop {
            c = r.next_byte();
            if !is_digit(c) { break; }
            v = v * 10 + (c - '0');
        }
        if c >= 0 { r.unread(); }
        guard v >= 0 && v <= 255 else { r.fail(g, cfg, "%scan byte value out of 0..255 range"); return 0; }
        return v;
    }
    r.fail(g, cfg, "expected byte literal or char in %scan");
    return 0;
}

fn parse_scan_decl(r: Reader&, pool: StrPool&, g: Grammar&, cfg: Config&) {
    guard g.scan_classes.len < 8 else {
        r.fail(g, cfg, "at most 8 %scan classes are supported");
        return;
    }
    match r.next_token(pool, g, cfg) {
        Ident => {},
        _ => { r.fail(g, cfg, "expected class name after %scan"); return; },
    }
    let cname = pool.add(r.tok_text);
    let eq_tok = r.next_token(pool, g, cfg);
    guard is_char(eq_tok, '=') else {
        r.fail(g, cfg, "expected '=' after %scan class name");
        return;
    }
    let off = g.scan_ranges.len as! i32;
    loop {
        let lo = parse_scan_byte(r, g, cfg);
        var hi = lo;
        // Check for `..` range operator
        var c = r.next_byte();
        while c == ' ' || c == '\t' || c == '\r' { c = r.next_byte(); }
        if c == '.' {
            let c2 = r.next_byte();
            guard c2 == '.' else { r.fail(g, cfg, "expected '..' in %scan range"); return; }
            hi = parse_scan_byte(r, g, cfg);
            guard hi >= lo else { r.fail(g, cfg, "empty range in %scan"); return; }
            c = r.next_byte();
            while c == ' ' || c == '\t' || c == '\r' { c = r.next_byte(); }
        }
        g.scan_ranges.push(ScanRange { lo: lo as! u8, hi: hi as! u8 });
        if c == '|' { continue; }
        if c == ';' || c == '\n' {
            if c == '\n' { r.line += 1; }
            break;
        }
        if c >= 0 { r.unread(); }
        break;
    }
    let cnt = (g.scan_ranges.len as! i32) - off;
    guard cnt > 0 else { r.fail(g, cfg, "empty %scan class"); return; }
    let bit = g.scan_classes.len as! u8;
    g.scan_classes.push(ScanClass { name: cname, off: off, len: cnt, bit: bit });
}

fn copy_init(r: Reader&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    var level: i32 = 0;
    loop {
        let c = r.next_byte();
        guard c >= 0 else { r.fail(g, cfg, "EOF encountered while processing %init"); return; }
        if c == '\n' {
            r.line += 1;
            if level > 0 { outs.init_code.push('\n'); }
        } else if c == '{' {
            if level > 0 { outs.init_code.push('{'); }
            level += 1;
        } else if c == '}' {
            level -= 1;
            if level == 0 { break; }
            outs.init_code.push('}');
        } else if level > 0 {
            outs.init_code.push(c as! u8);
        }
    }
}

fn copy_union(r: Reader&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    if !cfg.no_lines {
        format(outs.out, "\n// ", cfg.infile, ":", r.line, "\n");
    }
    var body:  u8[>..] = [];
    var level: i32     = 0;
    loop {
        let c = r.next_byte();
        guard c >= 0 else { r.fail(g, cfg, "EOF encountered while processing %union"); return; }
        if c == '\n' {
            r.line += 1;
            if level > 0 { body.push('\n'); }
        } else if c == '{' {
            if level > 0 { body.push('{'); }
            level += 1;
        } else if c == '}' {
            level -= 1;
            if level == 0 { break; }
            body.push('}');
        } else if level > 0 {
            body.push(c as! u8);
        }
    }

    scan_union_variants(pool, g, body);

    outs.out.append("enum ");
    cfg.emit_sym_type(outs.out);
    outs.out.append(" {\n    Empty,\n");
    if trim(body).len > 0 {
        outs.out.append(body);
        outs.out.push('\n');
    }
    outs.out.append("}\n\n");
    g.union_emitted = true;

    for pv in g.payload_variants {
        emit_sym_accessor(outs.out, cfg, pool.get(pv));
    }
}

fn copy_preamble(r: Reader&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    let start_line = r.line;
    var c = r.next_byte();
    if c == '\n' {
        c = r.next_byte();
        r.line += 1;
    }
    if !cfg.no_lines {
        format(outs.out, "// ", cfg.infile, ":", r.line, "\n");
    }
    while c >= 0 {
        if c == '%' {
            c = r.next_byte();
            if c == '}' {
                outs.out.push('\n');
                return;
            }
            outs.out.push('%');
            if c < 0 { break; }
        }
        outs.out.push(c as! u8);
        if c == '\n' { r.line += 1; }
        c = r.next_byte();
    }
    r.line = start_line;
    r.fail(g, cfg, "eof before %}");
}

fn is_passthrough_action(raw: const u8[:]) -> bool {
    var s = trim(raw);
    if s.len >= 2 && s[0] == '{' && s[s.len - 1] == '}' {
        s = trim(s[1..s.len - 1]);
    }
    while s.len > 0 && s[s.len - 1] == ';' {
        s = trim(s[..s.len - 1]);
    }
    if s.len == 0 { return true; }
    if s.len < 5 || s[0] != '$' || s[1] != '$' { return false; }
    var p: i64 = 2;
    while p < s.len && (s[p] == ' ' || s[p] == '\t' || s[p] == '\r' || s[p] == '\n') { p += 1; }
    if p >= s.len || s[p] != '=' { return false; }
    p += 1;
    while p < s.len && (s[p] == ' ' || s[p] == '\t' || s[p] == '\r' || s[p] == '\n') { p += 1; }
    return p + 2 == s.len && s[p] == '$' && s[p + 1] == '1';
}

fn copy_action(r: Reader&, pool: StrPool&, g: Grammar&, cfg: Config&, dst: u8[>..]&, curprod: i32[:]) -> bool {
    let start_line = r.line;
    let raw_start = r.pos;
    let max_len = curprod.len as! i32;
    var brac:    i32     = 0;
    var body:    u8[>..] = [];
    var max_j:   i32     = 0;
    var cse_tag: i32[16] = [0; 16];
    var assigns_top_val = false;
    var writes_val = false;
    var reads_val = false;

    loop {
        var c = r.next_byte();
        guard c >= 0 else {
            r.line = start_line;
            r.fail(g, cfg, "action does not terminate");
            return false;
        }
        if c == ';' {
            body.push(';');
            if brac == 0 { break; }
            continue;
        }
        if c == '{' { brac += 1; body.push('{'); continue; }
        if c == '}' {
            brac -= 1;
            body.push('}');
            if brac == 0 { break; }
            continue;
        }
        if c == '\n' {
            body.append("\n        ");
            r.line += 1;
            continue;
        }
        if c == '$' {
            var sign:   i32 = 1;
            var tag_id: i32 = -1;
            c = r.next_byte();
            if c == '<' {
                r.unread();
                match r.next_token(pool, g, cfg) {
                    TypeName => { tag_id = r.num_val; },
                    _ => r.fail(g, cfg, "bad syntax on $<ident> clause"),
                }
                c = r.next_byte();
            }
            if c == '$' {
                var k = r.pos;
                while k < r.src.len && (r.src[k] == ' ' || r.src[k] == '\t') {
                    k += 1;
                }
                let is_assign = k < r.src.len && r.src[k] == '=' && (k + 1 >= r.src.len || r.src[k + 1] != '=');
                if is_assign {
                    writes_val = true;
                    if brac == 1 { assigns_top_val = true; }
                } else {
                    reads_val = true;
                }
                cfg.emit_prefix(body);
                body.append("_val");
                continue;
            }
            if c == '-' {
                sign = -1;
                c = r.next_byte();
            }
            var j: i32 = 0;
            if is_digit(c) {
                while is_digit(c) {
                    j = j * 10 + (c - '0');
                    c = r.next_byte();
                }
                if c >= 0 { r.unread(); }
                j *= sign;
                if j >= max_len {
                    r.fail(g, cfg, str("illegal use of $", j));
                }
            } else if is_word(c) || c == '.' {
                r.unread();
                match r.next_token(pool, g, cfg) {
                    Ident => {},
                    _ => r.fail(g, cfg, "$ must be followed by an identifier"),
                }
                let tokn = r.find_symbol(pool, g, cfg, 2, r.tok_text);
                var nth: i32 = -1;
                c = r.next_byte();
                if c != '@' {
                    if c >= 0 { r.unread(); }
                } else {
                    match r.next_token(pool, g, cfg) {
                        Number => { nth = r.num_val; },
                        _ => r.fail(g, cfg, "@ must be followed by number"),
                    }
                }
                var found_idx = max_len;
                for k in 1..max_len {
                    if tokn == curprod[k] {
                        nth -= 1;
                        if nth <= 0 {
                            found_idx = k;
                            break;
                        }
                    }
                }
                if found_idx >= max_len {
                    r.fail(g, cfg, "$name or $name@number not found");
                }
                j = found_idx;
            } else {
                body.push('$');
                if sign < 0 { body.push('-'); }
                if c >= 0 { r.unread(); }
                continue;
            }

            if j > max_j { max_j = j; }

            let explicit_tag = tag_id >= 0;
            if tag_id < 0 && g.ntypes() != 0 && j > 0 {
                let sym = curprod[j];
                tag_id = if sym >= NTBASE {
                    g.nonterms[sym - NTBASE].type_id
                } else {
                    g.tokens[sym].type_id
                };
            }

            var wrap = false;
            var tag_span = StrSpan { off: 0, len: 0 };
            if tag_id > 0 {
                tag_span = g.types[tag_id];
                wrap = g.is_payload_variant(pool, pool.get(tag_span));
            }

            if !explicit_tag && wrap && j >= 1 && j < 16 {
                cse_tag[j] = tag_id;
                cfg.emit_prefix(body);
                format(body, "_a", j);
                continue;
            }

            if wrap {
                cfg.emit_prefix(body);
                format(body, "_as_", pool.get(tag_span), "(");
            }
            if cfg.fixed_stack {
                cfg.emit_prefix(body);
                body.append("_vals[");
                if j == 0 {
                    cfg.emit_prefix(body);
                    body.append("_base % 256]");
                } else if j > 0 {
                    body.push('(');
                    cfg.emit_prefix(body);
                    format(body, "_base + ", j, ") % 256]");
                } else {
                    body.push('(');
                    cfg.emit_prefix(body);
                    format(body, "_base - ", -j, ") % 256]");
                }
            } else if j >= 0 {
                cfg.emit_prefix(body);
                format(body, "_v[", j, "]");
            } else {
                cfg.emit_prefix(body);
                body.append("_vals[");
                cfg.emit_prefix(body);
                format(body, "_base - ", -j, "]");
            }
            if wrap { body.push(')'); }
            continue;
        }
        if c == '/' {
            let nc = r.next_byte();
            if nc != '/' && nc != '*' {
                if nc >= 0 { r.unread(); }
                body.push('/');
                continue;
            }
            body.push('/');
            body.push(nc as! u8);
            var cc = r.next_byte();
            var done_com = false;
            while cc >= 0 {
                if cc == '\n' {
                    r.line += 1;
                    body.push('\n');
                    if nc == '/' { done_com = true; break; }
                    cc = r.next_byte();
                    continue;
                }
                if cc == '*' && nc == '*' {
                    let nnc = r.next_byte();
                    if nnc == '/' {
                        body.append("*/");
                        done_com = true;
                        break;
                    }
                    if nnc >= 0 { r.unread(); }
                }
                body.push(cc as! u8);
                cc = r.next_byte();
            }
            if !done_com { r.fail(g, cfg, "EOF inside comment"); }
            continue;
        }
        if c == '\'' || c == '"' {
            let q = c;
            body.push(c as! u8);
            var cc = r.next_byte();
            var closed = false;
            while cc >= 0 {
                if cc == '\\' {
                    body.push('\\');
                    cc = r.next_byte();
                    if cc < 0 { break; }
                    if cc == '\n' { r.line += 1; }
                    body.push(cc as! u8);
                    cc = r.next_byte();
                    continue;
                }
                if cc == q {
                    body.push(cc as! u8);
                    closed = true;
                    break;
                }
                if cc == '\n' { r.fail(g, cfg, "newline in string or char const"); }
                body.push(cc as! u8);
                cc = r.next_byte();
            }
            if !closed { r.fail(g, cfg, "EOF in string or character constant"); }
            continue;
        }
        body.push(c as! u8);
    }

    let raw_end = r.pos;
    if body.len > 0 && body[0] == '{' {
        dst.push('{');
        // Collapse all positive $k stack bounds checks in one arm into a single BCE assert
        if !cfg.fixed_stack && max_j >= 1 {
            dst.append(" assert(");
            cfg.emit_prefix(dst);
            format(dst, "_v.len > ", max_j, ");");
        }
        // Hoist referenced $k unwraps once per slot (CSE across repeated $k.r / $k.start / $k.end)
        for cj: i32 in 1..16 {
            let tid = cse_tag[cj];
            if tid <= 0 { continue; }
            dst.append(" let ");
            cfg.emit_prefix(dst);
            format(dst, "_a", cj, " = ");
            cfg.emit_prefix(dst);
            format(dst, "_as_", pool.get(g.types[tid]), "(");
            if cfg.fixed_stack {
                cfg.emit_prefix(dst);
                dst.append("_vals[(");
                cfg.emit_prefix(dst);
                format(dst, "_base + ", cj, ") % 256]);");
            } else {
                cfg.emit_prefix(dst);
                format(dst, "_v[", cj, "]);");
            }
        }
        if !writes_val && !reads_val {
            // Side-effect-only action: leave $1 in place on the value stack for rhs_len > 0
            dst.append(" if ");
            cfg.emit_prefix(dst);
            dst.append("_rhs_len == 0 { ");
            cfg.emit_prefix(dst);
            dst.append("_val = ");
            cfg.emit_sym_type(dst);
            dst.append(".Empty; } else { ");
            cfg.emit_prefix(dst);
            dst.append("_set_val = false; }");
        } else if !(assigns_top_val && !reads_val) {
            dst.append(" if ");
            cfg.emit_prefix(dst);
            dst.append("_rhs_len > 0 { ");
            cfg.emit_prefix(dst);
            dst.append("_val = ");
            cfg.emit_prefix(dst);
            if cfg.fixed_stack {
                dst.append("_vals[(");
                cfg.emit_prefix(dst);
                dst.append("_base + 1) % 256]; } else { ");
            } else {
                dst.append("_v[1]; } else { ");
            }
            cfg.emit_prefix(dst);
            dst.append("_val = ");
            cfg.emit_sym_type(dst);
            dst.append(".Empty; }");
        }
        dst.append(body[1..body.len]);
    } else {
        dst.append(body);
    }

    if curprod.len >= 2 && raw_end > raw_start && is_passthrough_action(r.src[raw_start..raw_end]) {
        if g.ntypes() == 0 { return true; }
        let lhs_type = g.nonterms[curprod[0] - NTBASE].type_id;
        let sym1 = curprod[1];
        let rhs1_type = if sym1 >= NTBASE {
            g.nonterms[sym1 - NTBASE].type_id
        } else {
            g.tokens[sym1].type_id
        };
        if lhs_type == rhs1_type { return true; }
    }
    return false;
}

fn intern_action(pool: StrPool&, g: Grammar&, outs: Outputs&, body: const u8[:]) -> i32 {
    let key = trim(body);
    for sp, idx in g.act_bodies {
        if pool.eq(sp, key) {
            return (idx as! i32) + 1;
        }
    }
    let id = (g.act_bodies.len as! i32) + 1;
    g.act_bodies.push(pool.add(key));
    format(outs.actions, "\n        A", id, " => ");
    outs.actions.append(body);
    outs.actions.push(',');
    return id;
}

fn push_prod(g: Grammar&, syms: i32[:], prec: i32, assoc: Assoc, act_id: i32, line: i32) {
    let off = g.prod_syms.len as! i32;
    for s in syms {
        g.prod_syms.push(s);
    }
    g.prods.push(Prod {
        off:        off,
        len:        syms.len as! i32,
        lhs:        syms[0] - NTBASE,
        prec:       prec,
        assoc:      assoc,
        has_action: act_id > 0,
        act_id:     act_id,
        reduced:    false,
        line:       line,
    });
}

fn is_char(t: GramTok, ch: u8) -> bool {
    match t {
        Char c => c.c == ch,
        _ => false,
    }
}

fn read_grammar(r: Reader&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    init_grammar(g);
    format(outs.out, "// Code generated by gooseyacc ", cfg.cmdline, ". DO NOT EDIT.\n\n");

    let _ = r.define_symbol(pool, g, cfg, false, "$end");
    g.extval = PRIVATE;
    let _ = r.define_symbol(pool, g, cfg, false, "error");
    let _ = r.define_symbol(pool, g, cfg, true, "$accept");
    let _ = r.define_symbol(pool, g, cfg, false, "$unk");

    var prec_level: i32 = 0;
    var t = r.next_token(pool, g, cfg);

    // --- Section 1: declarations ---
    loop {
        var done_decls = false;
        match t {
            Mark, Eof => { done_decls = true; },
            Char ch => {
                if ch.c == ';' {
                    t = r.next_token(pool, g, cfg);
                } else {
                    r.fail(g, cfg, str("syntax error near '", ch.c, "'"));
                }
            },
            Start => {
                t = r.next_token(pool, g, cfg);
                match t {
                    Ident => { g.start_sym = r.find_symbol(pool, g, cfg, 1, r.tok_text); },
                    _ => r.fail(g, cfg, "bad %start construction"),
                }
                t = r.next_token(pool, g, cfg);
            },
            Error => {
                let lno = r.line;
                let tok_off = g.err_toks.len as! i32;
                var tok_cnt: i32 = 0;
                loop {
                    let et = r.next_token(pool, g, cfg);
                    if is_char(et, ':') { break; }
                    match et {
                        Ident => {
                            g.err_toks.push(pool.add(r.tok_text));
                            tok_cnt += 1;
                        },
                        IdentColon => {
                            g.err_toks.push(pool.add(r.tok_text));
                            tok_cnt += 1;
                            break;
                        },
                        _ => r.fail(g, cfg, "bad syntax in %error"),
                    }
                }
                match r.next_token(pool, g, cfg) {
                    Ident => {},
                    _ => r.fail(g, cfg, "bad syntax in %error"),
                }
                g.err_decls.push(ErrorDecl {
                    line:    lno,
                    tok_off: tok_off,
                    tok_len: tok_cnt,
                    msg:     pool.add(r.tok_text),
                });
                t = r.next_token(pool, g, cfg);
            },
            TypeDef => {
                match r.next_token(pool, g, cfg) {
                    TypeName => {},
                    _ => r.fail(g, cfg, "bad syntax in %type"),
                }
                let ty = r.num_val;
                loop {
                    t = r.next_token(pool, g, cfg);
                    if is_char(t, ',') { continue; }
                    var is_id = false;
                    match t {
                        Ident => {
                            is_id = true;
                            let sym = r.find_symbol(pool, g, cfg, 1, r.tok_text);
                            if sym < NTBASE {
                                let cur = g.tokens[sym].type_id;
                                if cur != 0 && cur != ty {
                                    r.fail(g, cfg, str("type redeclaration of token ", pool.get(g.tokens[sym].name)));
                                }
                                g.tokens[sym].type_id = ty;
                            } else {
                                let nt = sym - NTBASE;
                                let cur = g.nonterms[nt].type_id;
                                if cur != 0 && cur != ty {
                                    r.fail(g, cfg, str("type redeclaration of nonterminal ", pool.get(g.nonterms[nt].name)));
                                }
                                g.nonterms[nt].type_id = ty;
                            }
                        },
                        _ => {},
                    }
                    if !is_id { break; }
                }
            },
            Union => {
                copy_union(r, pool, g, cfg, outs);
                t = r.next_token(pool, g, cfg);
            },
            Init => {
                copy_init(r, g, cfg, outs);
                t = r.next_token(pool, g, cfg);
            },
            Scan => {
                parse_scan_decl(r, pool, g, cfg);
                t = r.next_token(pool, g, cfg);
            },
            LexCtx => {
                g.lex_takes_ctx = true;
                t = r.next_token(pool, g, cfg);
            },
            Term, Left, Right, NonAssoc => {
                let assoc = match t {
                    Left => Assoc.Left,
                    Right => Assoc.Right,
                    NonAssoc => Assoc.NonAssoc,
                    _ => Assoc.None,
                };
                if assoc != Assoc.None {
                    prec_level += 1;
                }
                var ty: i32 = 0;
                t = r.next_token(pool, g, cfg);
                match t {
                    TypeName => {
                        ty = r.num_val;
                        t = r.next_token(pool, g, cfg);
                    },
                    _ => {},
                }
                loop {
                    if is_char(t, ',') { t = r.next_token(pool, g, cfg); continue; }
                    if is_char(t, ';') { t = r.next_token(pool, g, cfg); break; }
                    var is_id = false;
                    match t {
                        Ident => {
                            is_id = true;
                            let sym = r.find_symbol(pool, g, cfg, 0, r.tok_text);
                            if sym >= NTBASE {
                                r.fail(g, cfg, str(r.tok_text, " defined earlier as nonterminal"));
                            }
                            if assoc != Assoc.None {
                                if g.tokens[sym].assoc != Assoc.None {
                                    r.fail(g, cfg, str("redeclaration of precedence of ", r.tok_text));
                                }
                                g.tokens[sym].assoc = assoc;
                                g.tokens[sym].prec = prec_level;
                            }
                            if ty != 0 {
                                if g.tokens[sym].type_id != 0 {
                                    r.fail(g, cfg, str("redeclaration of type of ", r.tok_text));
                                }
                                g.tokens[sym].type_id = ty;
                            }
                            t = r.next_token(pool, g, cfg);
                            match t {
                                Number => {
                                    g.tokens[sym].value = r.num_val;
                                    t = r.next_token(pool, g, cfg);
                                },
                                _ => {},
                            }
                        },
                        _ => {},
                    }
                    if !is_id { break; }
                }
            },
            LCurly => {
                copy_preamble(r, g, cfg, outs);
                t = r.next_token(pool, g, cfg);
            },
            _ => r.fail(g, cfg, "unexpected token in declarations"),
        }
        if done_decls { break; }
    }

    match t {
        Eof => r.fail(g, cfg, "unexpected EOF before %%"),
        _ => {},
    }

    if !g.union_emitted {
        outs.out.append("enum ");
        cfg.emit_sym_type(outs.out);
        outs.out.append(" {\n    Empty,\n}\n\n");
        g.union_emitted = true;
    }

    // If %union contains references, emit a flat <Prefix>Tok enum with only the %token-used variants
    if g.has_ref_union {
        var kept_v: StrSpan[>..] = [];
        var kept_b: StrSpan[>..] = [];
        for idx in 0..g.tok_variants.len {
            let vname = pool.get(g.tok_variants[idx]);
            var used_by_tok = false;
            for ti in 1..g.tokens.len {
                let tid = g.tokens[ti].type_id;
                if tid > 0 && pool.eq(g.types[tid], vname) {
                    used_by_tok = true;
                    break;
                }
            }
            if used_by_tok {
                kept_v.push(g.tok_variants[idx]);
                kept_b.push(g.tok_bodies[idx]);
            }
        }
        g.tok_variants.clear();
        g.tok_bodies.clear();
        outs.out.append("enum ");
        cfg.emit_tok_type(outs.out);
        outs.out.append(" {\n    Empty,\n");
        for idx in 0..kept_v.len {
            g.tok_variants.push(kept_v[idx]);
            g.tok_bodies.push(kept_b[idx]);
            format(outs.out, "    ", pool.get(kept_v[idx]), " {", pool.get(kept_b[idx]), "},\n");
        }
        outs.out.append("}\n\n");
    }

    outs.actions.append("match ");
    cfg.emit_prefix(outs.actions);
    outs.actions.append("_actk {\n");

    // Production 0: $accept : start_sym $end
    let p0_off = g.prod_syms.len as! i32;
    g.prod_syms.append([NTBASE, g.start_sym, 1, 0]);
    g.prods[0] = Prod { off: p0_off, len: 4, lhs: 0 };

    // --- Section 2: grammar rules ---
    var curprod: i32[>..] = [];
    t = r.next_token(pool, g, cfg);
    match t {
        IdentColon => {
            if g.start_sym == 0 {
                g.prod_syms[p0_off + 1] = r.find_symbol(pool, g, cfg, 1, r.tok_text);
            }
        },
        _ => r.fail(g, cfg, "bad syntax on first rule"),
    }

    loop {
        var at_end = false;
        match t {
            Mark, Eof => { at_end = true; },
            _ => {},
        }
        if at_end { break; }

        curprod.clear();
        let rule_line = r.line;
        var cur_prec: i32 = 0;
        var cur_assoc = Assoc.None;
        var cur_act: i32 = 0;

        if is_char(t, '|') {
            curprod.push(g.prod_sym(g.nprod() - 1, 0));
        } else {
            match t {
                IdentColon => {
                    let lhs = r.find_symbol(pool, g, cfg, 1, r.tok_text);
                    if lhs < NTBASE {
                        g.report_error(cfg, rule_line, "token illegal on LHS of grammar rule");
                    }
                    curprod.push(lhs);
                },
                _ => g.report_error(cfg, rule_line, "illegal rule: missing semicolon or | ?"),
            }
        }

        t = r.next_token(pool, g, cfg);
        loop {
            loop {
                var is_id = false;
                match t {
                    Ident => {
                        is_id = true;
                        let sym = r.find_symbol(pool, g, cfg, 1, r.tok_text);
                        if sym < NTBASE {
                            cur_prec = g.tokens[sym].prec;
                            cur_assoc = g.tokens[sym].assoc;
                        }
                        curprod.push(sym);
                        t = r.next_token(pool, g, cfg);
                    },
                    _ => {},
                }
                if !is_id { break; }
            }
            match t {
                Prec => {
                    match r.next_token(pool, g, cfg) {
                        Ident => {},
                        _ => g.report_error(cfg, rule_line, "illegal %prec syntax"),
                    }
                    let j = r.find_symbol(pool, g, cfg, 2, r.tok_text);
                    if j >= NTBASE {
                        g.report_error(cfg, rule_line, str("nonterminal ", pool.get(g.nonterms[j - NTBASE].name), " illegal after %prec"));
                    }
                    cur_prec = g.tokens[j].prec;
                    cur_assoc = g.tokens[j].assoc;
                    t = r.next_token(pool, g, cfg);
                },
                _ => {},
            }
            if !is_char(t, '=') { break; }

            let pid = g.nprod();
            var act_buf: u8[>..] = [];
            let is_pass = copy_action(r, pool, g, cfg, act_buf, curprod);

            // Mid-rule action becomes a synthetic ε-production `$$<pid>`
            t = r.next_token(pool, g, cfg);
            var is_mid = false;
            match t {
                Ident => { is_mid = true; },
                _ => {},
            }
            if is_mid {
                let aid = intern_action(pool, g, outs, act_buf);
                let mid_nt = r.find_symbol(pool, g, cfg, 1, str("$$", pid));
                let mid_syms: i32[2] = [mid_nt, -pid];
                push_prod(g, mid_syms, 0, Assoc.None, aid, rule_line);
                cur_act = 0;
                curprod.push(mid_nt);
            } else if is_pass {
                cur_act = 0;
            } else {
                cur_act = intern_action(pool, g, outs, act_buf);
            }
        }

        while is_char(t, ';') {
            t = r.next_token(pool, g, cfg);
        }
        let pid = g.nprod();
        curprod.push(-pid);

        // Check default action type compatibility when rule has no explicit action
        let lhs_nt = curprod[0] - NTBASE;
        let lhs_type = g.nonterms[lhs_nt].type_id;
        if g.ntypes() != 0 && cur_act == 0 && lhs_type != 0 {
            let first_rhs = curprod[1];
            if first_rhs < 0 {
                g.report_error(cfg, rule_line, "must return a value, since LHS has a type");
            }
            let rhs_type = if first_rhs >= NTBASE {
                g.nonterms[first_rhs - NTBASE].type_id
            } else {
                g.tokens[first_rhs].type_id
            };
            if rhs_type != lhs_type {
                g.report_error(cfg, rule_line, "default action causes potential type clash");
            }
        }

        push_prod(g, curprod, cur_prec, cur_assoc, cur_act, rule_line);
    }

    outs.actions.append("\n        _ => {},\n    }");

    // Emit non-literal token constants
    for i in TOKSTART..g.tokens.len {
        if !g.tokens[i].noconst {
            format(outs.out, "const ", pool.get(g.tokens[i].name), " = ", g.tokens[i].value, ";\n");
        }
    }

    // Emit token names array
    outs.out.append("\nconst ");
    cfg.emit_prefix(outs.out);
    format(outs.out, "_toknames: const u8[:][", g.ntokens(), "] = [\n");
    for i in 1..g.tokens.len {
        outs.out.append("    ");
        write_escaped_str(outs.out, pool.get(g.tokens[i].name));
        outs.out.append(",\n");
    }
    outs.out.append("];\n\n");

    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    outs.out.append("_EOF_CODE = 1;\n");
    outs.out.append("let ");
    cfg.emit_upper_prefix(outs.out);
    outs.out.append("_ERR_CODE = 2;\n");

    // --- Section 3: postfix code ---
    match t {
        Mark => {
            if !cfg.no_lines {
                format(outs.out, "\n// ", cfg.infile, ":", r.line, "\n");
            }
            loop {
                let c = r.next_byte();
                if c < 0 { break; }
                outs.out.push(c as! u8);
            }
        },
        _ => {},
    }
}
