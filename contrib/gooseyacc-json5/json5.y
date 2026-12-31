%{
namespace gooseyacc_json5;
import std;

// Variable-mode JSON5 DOM stored in a single contiguous grow-only arena.
enum J5Node {
    Null,
    Bool { v: bool },
    Num { start: u32, len: u32 },
    Str { start: u32, len: u32 },
    Elem { val: const J5Node..&<u32>, next: const J5Node..&<u32>? },
    Member { kstart: u32, klen: u32, val: const J5Node..&<u32>, next: const J5Node..&<u32>? },
    Arr { first: const J5Node..&<u32>?, count: varint },
    Obj { first: const J5Node..&<u32>?, count: varint },
}

root struct J5Doc {
    nodes: J5Node..[>..]      = [],
    roots: const J5Node..&[>..] = [],
}

// Idiomatic DOM query & check-free walker helpers on `J5Node..&`.
inline fn j5_root(doc: const J5Doc&) -> const J5Node..&? {
    if doc.roots.len == 0 { return null; }
    return doc.roots[0];
}

inline fn j5_span(src: const u8[:], n: const J5Node..&) -> const u8[:] {
    match n {
        Str &s => src[s.start..s.start + s.len],
        Num &x => src[x.start..x.start + x.len],
        _      => "",
    }
}

fn j5_get(src: const u8[:], obj: const J5Node..&, key: const u8[:]) -> const J5Node..&? {
    var cur: const J5Node..&? = match obj { Obj &o => o.first, _ => null };
    while cur {
        match cur {
            Member &m => {
                let raw = src[m.kstart..m.kstart + m.klen];
                let unq = if raw.len >= 2 && (raw[0] == '"' || raw[0] == '\'') { raw[1..raw.len - 1] } else { raw };
                if unq == key || raw == key { return m.val; }
                cur .= m.next;
            },
            _ => { break; },
        }
    }
    return null;
}

checkfree recursive fn walk_json5(v: const J5Node..&) -> u64 {
    match v {
        Null      => 1,
        Bool &b   => if b.v { 2 } else { 3 },
        Num &x    => 4 + (x.len as u64) * 31,
        Str &s    => 5 + (s.len as u64) * 31,
        Elem &e   => {
            var acc: u64 = 6 + walk_json5(e.val) * 3;
            let nxt = e.next;
            if nxt { acc += walk_json5(nxt) * 5; }
            acc
        },
        Member &m => {
            var acc: u64 = 7 + (m.klen as u64) * 7 + walk_json5(m.val) * 3;
            let nxt = m.next;
            if nxt { acc += walk_json5(nxt) * 5; }
            acc
        },
        Arr &a    => {
            var acc: u64 = 8 + (a.count as u64) * 11;
            let f = a.first;
            if f { acc += walk_json5(f) * 3; }
            acc
        },
        Obj &o    => {
            var acc: u64 = 9 + (o.count as u64) * 13;
            let f = o.first;
            if f { acc += walk_json5(f) * 3; }
            acc
        },
    }
}

// Data-parallel AST walk over live JSON5 roots (`par for`, zero-copy shared memory).
fn par_walk_json5(roots: const (const J5Node..&)[:], out: distinct u64[:]) {
    assert(out.len == roots.len);
    par for i in roots.len {
        out[i] = walk_json5(roots[i]);
    }
}
%}

%union {
    Span { start: u32, len: u32 },
    Node { r: J5Node..& },
    List { head: J5Node..&, count: i64 },
}

%init { if false { j5_vals.push(J5Sym.Node { r: ctx.nodes.push(J5Node.Null) }); } }

%scan ws = ' ' | '\t' | '\n' | '\r' | 11 | 12
%scan str_special = '"' | '\'' | '\\' | '\n' | '\r'

%token <Span> NULL_T TRUE_T FALSE_T NUM_T STR_T IDENT_T

%type <Node> doc value
%type <Span> key
%type <List> members elements

%%

doc:
    value {
        ctx.roots.push($1.r);
        $$ = $1;
    }
    ;

value:
    NULL_T                  { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Null) }; }
    | TRUE_T                { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Bool { v: true }) }; }
    | FALSE_T               { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Bool { v: false }) }; }
    | NUM_T                 { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Num { start: $1.start, len: $1.len }) }; }
    | STR_T                 { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Str { start: $1.start, len: $1.len }) }; }
    | '{' '}'               { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Obj { first: null, count: 0 }) }; }
    | '{' members '}'       { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Obj { first: $2.head, count: $2.count }) }; }
    | '{' members ',' '}'   { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Obj { first: $2.head, count: $2.count }) }; }
    | '[' ']'               { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Arr { first: null, count: 0 }) }; }
    | '[' elements ']'      { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Arr { first: $2.head, count: $2.count }) }; }
    | '[' elements ',' ']'  { $$ = J5Sym.Node { r: ctx.nodes.push(J5Node.Arr { first: $2.head, count: $2.count }) }; }
    ;

key:
    STR_T      { $$ = J5Sym.Span { start: $1.start, len: $1.len }; }
    | IDENT_T  { $$ = J5Sym.Span { start: $1.start, len: $1.len }; }
    | NULL_T   { $$ = J5Sym.Span { start: $1.start, len: $1.len }; }
    | TRUE_T   { $$ = J5Sym.Span { start: $1.start, len: $1.len }; }
    | FALSE_T  { $$ = J5Sym.Span { start: $1.start, len: $1.len }; }
    ;

members:
    key ':' value {
        $$ = J5Sym.List {
            head: ctx.nodes.push(J5Node.Member { kstart: $1.start, klen: $1.len, val: $3.r, next: null }),
            count: 1,
        };
    }
    | members ',' key ':' value {
        $$ = J5Sym.List {
            head: ctx.nodes.push(J5Node.Member { kstart: $3.start, klen: $3.len, val: $5.r, next: $1.head }),
            count: $1.count + 1,
        };
    }
    ;

elements:
    value {
        $$ = J5Sym.List {
            head: ctx.nodes.push(J5Node.Elem { val: $1.r, next: null }),
            count: 1,
        };
    }
    | elements ',' value {
        $$ = J5Sym.List {
            head: ctx.nodes.push(J5Node.Elem { val: $3.r, next: $1.head }),
            count: $1.count + 1,
        };
    }
    ;

%%

struct J5Lexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[..128],
}

fn is_hex(c: u8) -> bool {
    (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

fn is_id_start(c: u8) -> bool {
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '$' || c >= 0x80
}

fn is_id_cont(c: u8) -> bool {
    is_id_start(c) || (c >= '0' && c <= '9')
}

fn is_unicode_ws(src: const u8[:], pos: u32) -> u32 {
    let n = src.len as! u32;
    if pos + 1 < n && src[pos] == 0xC2 && src[pos + 1] == 0xA0 { return 2; } // NBSP
    if pos + 2 < n {
        let b0 = src[pos];
        let b1 = src[pos + 1];
        let b2 = src[pos + 2];
        if b0 == 0xEF && b1 == 0xBB && b2 == 0xBF { return 3; } // BOM
        if b0 == 0xE2 && b1 == 0x80 && ((b2 >= 0x80 && b2 <= 0x8A) || b2 == 0xA8 || b2 == 0xA9 || b2 == 0xAF) { return 3; }
        if b0 == 0xE2 && b1 == 0x81 && b2 == 0x9F { return 3; }
        if b0 == 0xE3 && b1 == 0x80 && b2 == 0x80 { return 3; }
        if b0 == 0xE1 && b1 == 0x9A && b2 == 0x80 { return 3; }
    }
    return 0;
}

fn is_line_sep(src: const u8[:], pos: u32) -> u32 {
    let n = src.len as! u32;
    if pos + 2 < n && src[pos] == 0xE2 && src[pos + 1] == 0x80 && (src[pos + 2] == 0xA8 || src[pos + 2] == 0xA9) {
        return 3;
    }
    return 0;
}

fn lex(l: J5Lexer&) -> i32, J5Tok {
    let src = l.src;
    let cls = l.cls;
    let n = src.len as! u32;
    var pos = l.pos;

    // Skip whitespace (ASCII via SIMD scan + Unicode Zs/BOM/LS/PS) and comments (// and /* */)
    loop {
        pos = j5_skip_ws(cls, pos);
        if pos >= n {
            l.pos = pos;
            return 0, J5Tok.Empty;
        }
        let uws = is_unicode_ws(src, pos);
        if uws > 0 {
            pos += uws;
            continue;
        }
        if src[pos] == '/' && pos + 1 < n {
            if src[pos + 1] == '/' {
                pos += 2;
                while pos < n {
                    if src[pos] == '\n' || src[pos] == '\r' { break; }
                    if is_line_sep(src, pos) > 0 { break; }
                    pos += 1;
                }
                continue;
            }
            if src[pos + 1] == '*' {
                pos += 2;
                var closed = false;
                while pos + 1 < n {
                    if src[pos] == '*' && src[pos + 1] == '/' {
                        pos += 2;
                        closed = true;
                        break;
                    }
                    pos += 1;
                }
                if !closed {
                    l.pos = n;
                    return '?', J5Tok.Empty;
                }
                continue;
            }
        }
        break;
    }

    let c = src[pos];
    if c == '{' || c == '}' || c == '[' || c == ']' || c == ':' || c == ',' {
        l.pos = pos + 1;
        return c, J5Tok.Empty;
    }

    // Single- or double-quoted string with JSON5 line continuations and ES5 escapes
    if c == '"' || c == '\'' {
        let quote = c;
        pos += 1;
        let start = pos;
        loop {
            pos = j5_find_str_special(cls, pos);
            if pos >= n { l.pos = pos; return '?', J5Tok.Empty; }
            let ch = src[pos];
            if ch == quote {
                l.pos = pos + 1;
                return STR_T, J5Tok.Span { start: start, len: pos - start };
            }
            if ch == '"' || ch == '\'' {
                pos += 1;
                continue;
            }
            if ch == '\n' || ch == '\r' {
                l.pos = pos;
                return '?', J5Tok.Empty;
            }
            if ch == '\\' {
                pos += 1;
                if pos >= n { l.pos = pos; return '?', J5Tok.Empty; }
                let esc = src[pos];
                if esc == '\r' {
                    pos += 1;
                    if pos < n && src[pos] == '\n' { pos += 1; }
                    continue;
                }
                if esc == '\n' { pos += 1; continue; }
                let ls = is_line_sep(src, pos);
                if ls > 0 { pos += ls; continue; }
                if esc == 'u' {
                    pos += 1;
                    for _ in 4 {
                        if pos >= n || !is_hex(src[pos]) { l.pos = pos; return '?', J5Tok.Empty; }
                        pos += 1;
                    }
                    continue;
                }
                if esc == 'x' {
                    pos += 1;
                    for _ in 2 {
                        if pos >= n || !is_hex(src[pos]) { l.pos = pos; return '?', J5Tok.Empty; }
                        pos += 1;
                    }
                    continue;
                }
                if esc == '0' {
                    pos += 1;
                    if pos < n && src[pos] >= '0' && src[pos] <= '9' { l.pos = pos; return '?', J5Tok.Empty; }
                    continue;
                }
                if esc >= '1' && esc <= '9' {
                    l.pos = pos;
                    return '?', J5Tok.Empty;
                }
                pos += 1;
                continue;
            }
            l.pos = pos;
            return '?', J5Tok.Empty;
        }
    }

    // Numbers: optional leading +/-, Infinity, NaN, 0xHEX, decimal with leading/trailing '.'
    if c == '+' || c == '-' || c == '.' || (c >= '0' && c <= '9') {
        let start = pos;
        if c == '+' || c == '-' {
            pos += 1;
            if pos >= n { l.pos = pos; return '?', J5Tok.Empty; }
            if pos + 8 <= n && src[pos..pos + 8] == "Infinity" && (pos + 8 == n || !is_id_cont(src[pos + 8])) {
                l.pos = pos + 8;
                return NUM_T, J5Tok.Span { start: start, len: l.pos - start };
            }
            if pos + 3 <= n && src[pos..pos + 3] == "NaN" && (pos + 3 == n || !is_id_cont(src[pos + 3])) {
                l.pos = pos + 3;
                return NUM_T, J5Tok.Span { start: start, len: l.pos - start };
            }
        }
        let nc = src[pos];
        // Hexadecimal integer: 0x... / 0X...
        if nc == '0' && pos + 1 < n && (src[pos + 1] == 'x' || src[pos + 1] == 'X') {
            pos += 2;
            let hstart = pos;
            while pos < n && is_hex(src[pos]) { pos += 1; }
            if pos == hstart { l.pos = pos; return '?', J5Tok.Empty; }
            if pos < n && (is_id_cont(src[pos]) || src[pos] == '.') { l.pos = pos; return '?', J5Tok.Empty; }
            l.pos = pos;
            return NUM_T, J5Tok.Span { start: start, len: pos - start };
        }
        var has_int = false;
        var has_frac = false;
        if nc == '0' {
            has_int = true;
            pos += 1;
            // Leading zero followed by digit (octal / noctal) is illegal in JSON5
            if pos < n && src[pos] >= '0' && src[pos] <= '9' { l.pos = pos; return '?', J5Tok.Empty; }
        } else if nc >= '1' && nc <= '9' {
            has_int = true;
            while pos < n && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
        }
        if pos < n && src[pos] == '.' {
            pos += 1;
            let fstart = pos;
            while pos < n && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
            has_frac = pos > fstart;
        }
        if !has_int && !has_frac { l.pos = pos; return '?', J5Tok.Empty; }
        if pos < n && (src[pos] == 'e' || src[pos] == 'E') {
            pos += 1;
            if pos < n && (src[pos] == '+' || src[pos] == '-') { pos += 1; }
            let estart = pos;
            while pos < n && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
            if pos == estart { l.pos = pos; return '?', J5Tok.Empty; }
        }
        // Reject trailing junk attached to number (e.g. 1e2.3, 1e0x4, 10twenty)
        if pos < n && (is_id_cont(src[pos]) || src[pos] == '.') { l.pos = pos; return '?', J5Tok.Empty; }
        l.pos = pos;
        return NUM_T, J5Tok.Span { start: start, len: pos - start };
    }

    // Identifiers, keywords (true/false/null/Infinity/NaN), and \uXXXX identifier starts
    if is_id_start(c) || (c == '\\' && pos + 5 < n && src[pos + 1] == 'u') {
        let start = pos;
        while pos < n {
            if src[pos] == '\\' && pos + 5 < n && src[pos + 1] == 'u' {
                pos += 2;
                for _ in 4 {
                    if pos >= n || !is_hex(src[pos]) { l.pos = pos; return '?', J5Tok.Empty; }
                    pos += 1;
                }
                continue;
            }
            if is_unicode_ws(src, pos) > 0 { break; }
            if is_id_cont(src[pos]) {
                pos += 1;
                continue;
            }
            break;
        }
        let w = src[start..pos];
        l.pos = pos;
        if w == "true" { return TRUE_T, J5Tok.Span { start: start, len: pos - start }; }
        if w == "false" { return FALSE_T, J5Tok.Span { start: start, len: pos - start }; }
        if w == "null" { return NULL_T, J5Tok.Span { start: start, len: pos - start }; }
        if w == "Infinity" || w == "NaN" { return NUM_T, J5Tok.Span { start: start, len: pos - start }; }
        return IDENT_T, J5Tok.Span { start: start, len: pos - start };
    }

    l.pos = pos + 1;
    return '?', J5Tok.Empty;
}

fn error(l: J5Lexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

fn parse_json5(src: const u8[:], doc: J5Doc&) -> bool, u8[>..] {
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    j5_scan_build_par(src, cls);
    var l = J5Lexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" };
    let rc = j5_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    return true, str("");
}

