%{
namespace gooseyacc_wat;
import std;

// WebAssembly Text Format (WAT / WAST, WebAssembly 3.0 spec) S-expression grammar
// for gooseyacc — valid as BOTH LALR(1) (0 conflicts) AND LL(1) (`-pull` single-pass
// pull cursor + `%scan` SIMD whitespace skipping).
//
// Features:
//   - UTF-8 validation across entire source
//   - Nested block comments `(; ... (; ... ;) ... ;)` and line comments `;; ...`
//   - WebAssembly string literals `"..."`, quoted identifiers `$"..."`, and quoted
//     annotations `(@"...")` with strict escape validation (`\t \n \r \" \' \\ \XX \u{...}`)
//   - WebAssembly 3.0 annotations `(@id ...)` with balanced S-expression payloads
//   - Both `--validate` (LALR) and `--validate-pull` (single-pass pull cursor) modes

// Variable-mode WAT S-expression AST stored in a contiguous grow-only arena.
// Position-independent (`to_bytes(doc.nodes)` / `from_bytes<WatNode..[>..]>`) with 4-byte `&<u32>` links.
enum WatNode {
    Atom { start: u32, len: u32 },
    Str { start: u32, len: u32 },
    Elem { item: const WatNode..&<u32>, next: const WatNode..&<u32>? },
    List { first: const WatNode..&<u32>?, count: varint },
}

root struct WatDoc {
    nodes: WatNode..[>..]       = [],
    roots: const WatNode..&[>..] = [],
    forms: i32                   = 0,
    atoms: i32                   = 0,
}

inline fn wat_span(src: const u8[:], n: const WatNode..&) -> const u8[:] {
    match n {
        Atom &a => src[a.start..a.start + a.len],
        Str &s  => src[s.start..s.start + s.len],
        _       => "",
    }
}

checkfree inline fn walk_wat_opt(n: const WatNode..?) -> u64 {
    guard n else { return 0; }
    return walk_wat(n);
}

checkfree recursive fn walk_wat(n: const WatNode..&) -> u64 {
    match n {
        Atom &a => 1 + (a.len as u64) * 31,
        Str &s  => 2 + (s.len as u64) * 31,
        Elem &e => 3 + walk_wat(e.item) * 3 + walk_wat_opt(e.next) * 5,
        List &l => 4 + (l.count as u64) * 11 + walk_wat_opt(l.first) * 3,
    }
}

// Data-parallel AST walk over live WAT top-level forms (`par for`, zero-copy shared memory).
fn par_walk_wat(roots: const (const WatNode..&)[:], out: distinct u64[:]) {
    assert(out.len == roots.len);
    par for i in roots.len {
        out[i] = walk_wat(roots[i]);
    }
}
%}

%union {
    Span { start: u32, len: u32 },
    Node { r: WatNode..& },
    List { head: WatNode..&?, n: i64 },
}

%init { if false { wt_vals.push(WtSym.Node { r: ctx.nodes.push(WatNode.List { first: null, count: 0 }) }); } }

%scan ws = ' ' | '\t' | '\n' | '\r'

%token <Span> ATOM STR_T

%type <Node> item
%type <List> script list_items

%%

script
    : /* empty */ { $$ = WtSym.List { head: null, n: 0 }; }
    | item script {
        ctx.forms += 1;
        ctx.roots.push($1.r);
        $$ = WtSym.List { head: $1.r, n: $2.n + 1 };
    }
    ;

list_items
    : item            { $$ = WtSym.List { head: ctx.nodes.push(WatNode.Elem { item: $1.r, next: null }), n: 1 }; }
    | list_items item { $$ = WtSym.List { head: ctx.nodes.push(WatNode.Elem { item: $2.r, next: $1.head }), n: $1.n + 1 }; }
    ;

item
    : ATOM               { ctx.atoms += 1; $$ = WtSym.Node { r: ctx.nodes.push(WatNode.Atom { start: $1.start, len: $1.len }) }; }
    | STR_T              { ctx.atoms += 1; $$ = WtSym.Node { r: ctx.nodes.push(WatNode.Str { start: $1.start, len: $1.len }) }; }
    | '(' ')'            { $$ = WtSym.Node { r: ctx.nodes.push(WatNode.List { first: null, count: 0 }) }; }
    | '(' list_items ')' { $$ = WtSym.Node { r: ctx.nodes.push(WatNode.List { first: $2.head, count: $2.n }) }; }
    ;

%%

fn hex_val(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return ((c - 'a') as! i32) + 10; }
    if c >= 'A' && c <= 'F' { return ((c - 'A') as! i32) + 10; }
    return -1;
}

fn is_idchar(c: u8) -> bool {
    if (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') { return true; }
    return c == '!' || c == '#' || c == '$' || c == '%' || c == '&' || c == '\''
        || c == '*' || c == '+' || c == '-' || c == '.' || c == '/' || c == ':'
        || c == '<' || c == '=' || c == '>' || c == '?' || c == '@' || c == '\\'
        || c == '^' || c == '_' || c == '`' || c == '|' || c == '~';
}

checkfree fn is_ascii_simd(s: const u8[:]) -> bool {
    var non_ascii: i64 = 0;
    simd for i in s.len {
        if s[i] >= 0x80 { non_ascii += 1; }
    }
    return non_ascii == 0;
}

fn valid_utf8(s: const u8[:]) -> bool {
    if is_ascii_simd(s) { return true; }
    var i: i32 = 0;
    let n = s.len;
    while i < n {
        let b0 = s[i];
        if b0 < 0x80 {
            i += 1;
        } else if (b0 & 0xE0) == 0xC0 {
            if i + 1 >= n { return false; }
            let b1 = s[i + 1];
            if (b1 & 0xC0) != 0x80 { return false; }
            let cp = (((b0 & 0x1F) as! i32) << 6) | (b1 & 0x3F);
            if cp < 0x80 { return false; }
            i += 2;
        } else if (b0 & 0xF0) == 0xE0 {
            if i + 2 >= n { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 { return false; }
            let cp = (((b0 & 0x0F) as! i32) << 12) | (((b1 & 0x3F) as! i32) << 6) | (b2 & 0x3F);
            if cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF) { return false; }
            i += 3;
        } else if (b0 & 0xF8) == 0xF0 {
            if i + 3 >= n { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            let b3 = s[i + 3];
            if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 { return false; }
            let cp = (((b0 & 0x07) as! i32) << 18) | (((b1 & 0x3F) as! i32) << 12) | (((b2 & 0x3F) as! i32) << 6) | (b3 & 0x3F);
            if cp < 0x10000 || cp > 0x10FFFF { return false; }
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

struct WatLexer {
    src:         const u8[:],
    cls:         const u8[:],
    pos:         u32,
    paren_depth: i32,
    annot_depth: i32,
    had_err:     bool,
    err_msg:     u8[..128],
}

fn set_err(l: WatLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

fn lex_err(l: WatLexer&, msg: const u8[:]) -> i32, WtTok {
    set_err(l, msg);
    return '?', WtTok.Empty;
}

// Scan `"..."` starting at the opening `"` at `start`, returning the position after `"`, or 0 on error.
fn scan_quoted(l: WatLexer&, start: u32) -> u32, bool {
    let src = l.src;
    let n = src.len as! u32;
    var pos = start + 1;
    while pos < n {
        let c = src[pos];
        if c == '"' {
            return pos + 1, true;
        }
        if c < 0x20 || c == 0x7F {
            set_err(l, "control character in string");
            return pos, false;
        }
        if c == '\\' {
            pos += 1;
            if pos >= n {
                set_err(l, "unterminated escape");
                return pos, false;
            }
            let e = src[pos];
            if e == 't' || e == 'n' || e == 'r' || e == '"' || e == '\'' || e == '\\' {
                pos += 1;
            } else if e == 'u' {
                pos += 1;
                if pos >= n || src[pos] != '{' {
                    set_err(l, "expected '{' in unicode escape");
                    return pos, false;
                }
                pos += 1;
                var cp: i32 = 0;
                var digits: i32 = 0;
                var prev_sep = false;
                while pos < n && src[pos] != '}' {
                    let ch = src[pos];
                    if ch == '_' {
                        if digits == 0 || prev_sep {
                            set_err(l, "misplaced '_' in unicode escape");
                            return pos, false;
                        }
                        prev_sep = true;
                        pos += 1;
                        continue;
                    }
                    let hv = hex_val(ch);
                    if hv < 0 {
                        set_err(l, "invalid hex digit in unicode escape");
                        return pos, false;
                    }
                    prev_sep = false;
                    if cp <= 0x10FFFF { cp = (cp << 4) | hv; }
                    digits += 1;
                    pos += 1;
                }
                if pos >= n || src[pos] != '}' || digits == 0 || prev_sep || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) {
                    set_err(l, "invalid unicode scalar escape");
                    return pos, false;
                }
                pos += 1;
            } else if hex_val(e) >= 0 && pos + 1 < n && hex_val(src[pos + 1]) >= 0 {
                pos += 2;
            } else {
                set_err(l, "invalid string escape");
                return pos, false;
            }
        } else {
            pos += 1;
        }
    }
    set_err(l, "unterminated string");
    return pos, false;
}

fn lex(l: WatLexer&) -> i32, WtTok {
    let src = l.src;
    let cls = l.cls;
    let n = src.len as! u32;
    var pos = l.pos;

    while pos < n {
        pos = wt_skip_ws(cls, pos);
        if pos >= n { break; }
        // Line comment `;; ...`
        if src[pos] == ';' && pos + 1 < n && src[pos + 1] == ';' {
            pos += 2;
            while pos < n && src[pos] != '\n' { pos += 1; }
            continue;
        }
        // Nested block comment `(; ... ;)`
        if src[pos] == '(' && pos + 1 < n && src[pos + 1] == ';' {
            pos += 2;
            var depth: i32 = 1;
            while pos < n && depth > 0 {
                if src[pos] == '(' && pos + 1 < n && src[pos + 1] == ';' {
                    depth += 1;
                    pos += 2;
                } else if src[pos] == ';' && pos + 1 < n && src[pos + 1] == ')' {
                    depth -= 1;
                    pos += 2;
                } else {
                    pos += 1;
                }
            }
            if depth > 0 {
                l.pos = pos;
                return lex_err(l, "unterminated block comment");
            }
            continue;
        }
        break;
    }

    l.pos = pos;
    if pos >= n { return 0, WtTok.Empty; }

    let c = src[pos];
    if c == '(' {
        l.paren_depth += 1;
        // Start of WebAssembly 3.0 annotation `(@id ...)` or `(@"str" ...)`
        if l.annot_depth == 0 && pos + 1 < n && src[pos + 1] == '@' {
            if pos + 2 >= n {
                return lex_err(l, "unterminated annotation");
            }
            let nx = src[pos + 2];
            if !is_idchar(nx) && nx != '"' {
                return lex_err(l, "malformed annotation id");
            }
            l.annot_depth = l.paren_depth;
        }
        l.pos = pos + 1;
        return '(', WtTok.Empty;
    }
    if c == ')' {
        if l.annot_depth > 0 && l.paren_depth == l.annot_depth {
            l.annot_depth = 0;
        }
        if l.paren_depth > 0 { l.paren_depth -= 1; }
        l.pos = pos + 1;
        return ')', WtTok.Empty;
    }
    if c == '"' {
        let end, ok = scan_quoted(l, pos);
        if !ok {
            l.pos = end;
            return '?', WtTok.Empty;
        }
        l.pos = end;
        return STR_T, WtTok.Span { start: pos, len: end - pos };
    }
    // Quoted identifier `$"..."` (WebAssembly 3.0) or quoted annotation `@"..."`
    if (c == '$' || (c == '@' && l.annot_depth > 0)) && pos + 1 < n && src[pos + 1] == '"' {
        let end, ok = scan_quoted(l, pos + 1);
        if !ok {
            l.pos = end;
            return '?', WtTok.Empty;
        }
        l.pos = end;
        return ATOM, WtTok.Span { start: pos, len: end - pos };
    }

    // Inside annotation `(@...)`: any non-whitespace, non-paren, non-control token
    if l.annot_depth > 0 {
        if c < 0x20 || c == 0x7F {
            return lex_err(l, "illegal control character in annotation");
        }
        var end = pos;
        while end < n {
            let ch = src[end];
            if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == '(' || ch == ')' || ch == '"' {
                break;
            }
            if ch == ';' && end + 1 < n && src[end + 1] == ';' {
                break;
            }
            if ch < 0x20 || ch == 0x7F {
                l.pos = end;
                return lex_err(l, "illegal control character in annotation");
            }
            end += 1;
        }
        l.pos = end;
        return ATOM, WtTok.Span { start: pos, len: end - pos };
    }

    // Normal WAT/WAST token (keyword, number, $id, memarg, etc.)
    if is_idchar(c) {
        var end = pos + 1;
        while end < n && is_idchar(src[end]) { end += 1; }
        l.pos = end;
        return ATOM, WtTok.Span { start: pos, len: end - pos };
    }

    return lex_err(l, "illegal character");
}

fn error(l: WatLexer&, msg: const u8[:]) {
    set_err(l, msg);
}

fn parse_wat(src: const u8[:], doc: WatDoc&) -> bool, u8[>..] {
    guard valid_utf8(src) else { return false, str("invalid UTF-8"); }
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    wt_scan_build_par(src, cls);
    var l = WatLexer {
        src:         src,
        cls:         cls,
        pos:         0,
        paren_depth: 0,
        annot_depth: 0,
        had_err:     false,
        err_msg:     "",
    };
    let rc = wt_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    return true, str("");
}

fn parse_wat_pull(src: const u8[:]) -> bool, u8[>..] {
    guard valid_utf8(src) else { return false, str("invalid UTF-8"); }
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    wt_scan_build_par(src, cls);
    var p = WtPull<WatLexer> {
        lex: WatLexer {
            src:         src,
            cls:         cls,
            pos:         0,
            paren_depth: 0,
            annot_depth: 0,
            had_err:     false,
            err_msg:     "",
        },
        ..
    };
    if !wt_skip_script(p) || !wt_pull_finish(p) || p.lex.had_err {
        return false, if p.lex.err_msg.len > 0 { str(p.lex.err_msg) } else { str(p.err_msg) };
    }
    return true, str("");
}

// Parallel multi-core WAT batch validator (`par for` + stackless `-pull` + shared SIMD `cls`).
fn validate_wat_batch_par(src: const u8[:], starts: const u32[:], ends: const u32[:], ok: distinct bool[:]) {
    assert(starts.len == ends.len && ends.len == ok.len);
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    wt_scan_build_par(src, cls);
    let cls_ro: const u8[:] = cls;
    par for i in starts.len {
        let s = src[starts[i]..ends[i]];
        let c = cls_ro[starts[i]..ends[i]];
        if !valid_utf8(s) {
            ok[i] = false;
        } else {
            var p = WtPull<WatLexer> {
                lex: WatLexer {
                    src:         s,
                    cls:         c,
                    pos:         0,
                    paren_depth: 0,
                    annot_depth: 0,
                    had_err:     false,
                    err_msg:     "",
                },
                ..
            };
            ok[i] = wt_skip_script(p) && wt_pull_finish(p) && !p.lex.had_err;
        }
    }
}

