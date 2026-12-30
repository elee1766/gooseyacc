%{
import std;
import os;

// Variable-mode JSON DOM stored in a single contiguous grow-only data stack.
// Every child link is a 4-byte self-relative offset (`const Json..&<u32>`),
// making the entire parsed DOM position-independent and directly verifiable
// via `to_bytes()` / `from_bytes<Json..[>..]>`.
enum Json {
    Null,
    Bool { v: bool },
    Int { v: varint },
    Float { v: f64 },
    Str { start: u32, len: u32 },
    Elem { val: const Json..&<u32>, next: const Json..&<u32>? },
    Member { kstart: u32, klen: u32, val: const Json..&<u32>, next: const Json..&<u32>? },
    Arr { first: const Json..&<u32>?, count: varint },
    Obj { first: const Json..&<u32>?, count: varint },
}

root struct JsonDoc {
    nodes: Json..[>..] = [],
    roots: const Json..&[>..] = [],
}

// Check-free O(1) direct-pointer walker over the packed variable-mode DOM.
checkfree recursive fn walk_json(v: const Json..&) -> u64 {
    match v {
        Null => 1,
        Bool &b => if b.v { 2 } else { 3 },
        Int &n => 4 + (n.v as u64) * 31,
        Float &f => 5 + ((f.v as! i64) as u64) * 31,
        Str &s => 6 + (s.len as u64) * 31,
        Elem &e => {
            var acc: u64 = 7 + walk_json(e.val) * 3;
            let nxt = e.next;
            if nxt { acc += walk_json(nxt) * 5; }
            acc
        },
        Member &m => {
            var acc: u64 = 8 + (m.klen as u64) * 7 + walk_json(m.val) * 3;
            let nxt = m.next;
            if nxt { acc += walk_json(nxt) * 5; }
            acc
        },
        Arr &a => {
            var acc: u64 = 9 + (a.count as u64) * 11;
            let f = a.first;
            if f { acc += walk_json(f) * 3; }
            acc
        },
        Obj &o => {
            var acc: u64 = 10 + (o.count as u64) * 13;
            let f = o.first;
            if f { acc += walk_json(f) * 3; }
            acc
        },
    }
}
%}

%union {
    IntVal { v: i64 },
    FltVal { v: f64 },
    Span { start: u32, len: u32, escaped: bool },
    Node { r: Json..& },
    List { head: Json..&, count: i64 },
}

%init { if false { js_vals.push(JsSym.Node { r: ctx.nodes.push(Json.Null) }); } }

%scan ws = ' ' | '\t' | '\n' | '\r'
%scan str_special = '"' | '\\' | 0..31

%token NULL_T TRUE_T FALSE_T
%token <IntVal> INT_T
%token <FltVal> FLT_T
%token <Span> STR_T

%type <Node> doc value
%type <List> members elements

%%

doc:
    value {
        ctx.roots.push($1.r);
        $$ = $1;
    }
    ;

value:
    NULL_T   { $$ = JsSym.Node { r: ctx.nodes.push(Json.Null) }; }
    | TRUE_T { $$ = JsSym.Node { r: ctx.nodes.push(Json.Bool { v: true }) }; }
    | FALSE_T { $$ = JsSym.Node { r: ctx.nodes.push(Json.Bool { v: false }) }; }
    | INT_T  { $$ = JsSym.Node { r: ctx.nodes.push(Json.Int { v: $1.v }) }; }
    | FLT_T  { $$ = JsSym.Node { r: ctx.nodes.push(Json.Float { v: $1.v }) }; }
    | STR_T  { $$ = JsSym.Node { r: ctx.nodes.push(Json.Str { start: $1.start, len: $1.len }) }; }
    | '{' '}' { $$ = JsSym.Node { r: ctx.nodes.push(Json.Obj { first: null, count: 0 }) }; }
    | '{' members '}' { $$ = JsSym.Node { r: ctx.nodes.push(Json.Obj { first: $2.head, count: $2.count }) }; }
    | '[' ']' { $$ = JsSym.Node { r: ctx.nodes.push(Json.Arr { first: null, count: 0 }) }; }
    | '[' elements ']' { $$ = JsSym.Node { r: ctx.nodes.push(Json.Arr { first: $2.head, count: $2.count }) }; }
    ;

members:
    STR_T ':' value {
        $$ = JsSym.List {
            head: ctx.nodes.push(Json.Member { kstart: $1.start, klen: $1.len, val: $3.r, next: null }),
            count: 1,
        };
    }
    | members ',' STR_T ':' value {
        $$ = JsSym.List {
            head: ctx.nodes.push(Json.Member { kstart: $3.start, klen: $3.len, val: $5.r, next: $1.head }),
            count: $1.count + 1,
        };
    }
    ;

elements:
    value {
        $$ = JsSym.List {
            head: ctx.nodes.push(Json.Elem { val: $1.r, next: null }),
            count: 1,
        };
    }
    | elements ',' value {
        $$ = JsSym.List {
            head: ctx.nodes.push(Json.Elem { val: $3.r, next: $1.head }),
            count: $1.count + 1,
        };
    }
    ;

%%

// Exact powers of 10 in IEEE-754 f64 (10^0 .. 10^22 are exact)
const POW10: f64[23] = [
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
];

struct JsonLexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[..128],
}

fn lex_str_escaped(l: JsonLexer&, start: u32, esc_pos: u32) -> i32, JsTok {
    let src = l.src;
    let cls = l.cls;
    var pos: u32 = esc_pos;
    loop {
        if pos >= src.len { l.pos = pos; return '?', JsTok.Empty; }
        let ch = src[pos];
        if ch == '"' {
            l.pos = pos + 1;
            return STR_T, JsTok.Span { start: start, len: pos - start, escaped: true };
        }
        if ch == '\\' {
            pos += 1;
            if pos >= src.len { l.pos = pos; return '?', JsTok.Empty; }
            let esc = src[pos];
            if esc == '"' || esc == '\\' || esc == '/' || esc == 'b' || esc == 'f' || esc == 'n' || esc == 'r' || esc == 't' {
                pos += 1;
            } else if esc == 'u' {
                pos += 1;
                var k: u32 = 0;
                while k < 4 {
                    if pos >= src.len { l.pos = pos; return '?', JsTok.Empty; }
                    let hx = src[pos];
                    if !((hx >= '0' && hx <= '9') || (hx >= 'a' && hx <= 'f') || (hx >= 'A' && hx <= 'F')) {
                        l.pos = pos;
                        return '?', JsTok.Empty;
                    }
                    pos += 1;
                    k += 1;
                }
            } else {
                l.pos = pos;
                return '?', JsTok.Empty;
            }
            pos = js_find_str_special(cls, pos);
            continue;
        }
        l.pos = pos;
        return '?', JsTok.Empty;
    }
}

fn lex_num(l: JsonLexer&, start_pos: u32) -> i32, JsTok {
    let src = l.src;
    var pos: u32 = start_pos;
    let c = src[pos];
    var neg = false;
    if c == '-' {
        neg = true;
        pos += 1;
        if pos >= src.len || src[pos] < '0' || src[pos] > '9' {
            l.pos = pos;
            return '?', JsTok.Empty;
        }
    }
    var iv: u64 = 0;
    var digits: u32 = 0;
    if src[pos] == '0' {
        pos += 1;
        digits = 1;
        // RFC 8259 forbids leading zeros like 01 or -01
        if pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
            l.pos = pos;
            return '?', JsTok.Empty;
        }
    } else {
        while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
            iv = iv * 10 + (src[pos] - '0');
            pos += 1;
            digits += 1;
        }
    }
    var is_flt = digits > 18;
    var frac_digits: u32 = 0;
    var has_exp = false;
    if pos < src.len && src[pos] == '.' {
        is_flt = true;
        pos += 1;
        let fstart = pos;
        while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
            iv = iv * 10 + (src[pos] - '0');
            pos += 1;
        }
        frac_digits = pos - fstart;
        if frac_digits == 0 { l.pos = pos; return '?', JsTok.Empty; }
    }
    if pos < src.len && (src[pos] == 'e' || src[pos] == 'E') {
        is_flt = true;
        has_exp = true;
        pos += 1;
        if pos < src.len && (src[pos] == '+' || src[pos] == '-') { pos += 1; }
        let estart = pos;
        while pos < src.len && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
        if pos == estart { l.pos = pos; return '?', JsTok.Empty; }
    }
    l.pos = pos;
    if !is_flt {
        let sv = if neg { -(iv as! i64) } else { iv as! i64 };
        return INT_T, JsTok.IntVal { v: sv };
    }
    if !has_exp && digits + frac_digits <= 15 && frac_digits <= 22 {
        let fv = iv / POW10[frac_digits];
        return FLT_T, JsTok.FltVal { v: if neg { -fv } else { fv } };
    }
    let fv, ok = parse_flt(src[start_pos..pos]);
    if !ok { return '?', JsTok.Empty; }
    return FLT_T, JsTok.FltVal { v: fv };
}

fn lex_word(l: JsonLexer&, pos: u32) -> i32, JsTok {
    let src = l.src;
    let c = src[pos];
    if c == 't' && pos + 3 < src.len {
        let p1: u32 = pos + 1;
        let p2: u32 = pos + 2;
        let p3: u32 = pos + 3;
        if p1 < src.len && p2 < src.len && p3 < src.len && src[p1] == 'r' && src[p2] == 'u' && src[p3] == 'e' {
            l.pos = pos + 4;
            return TRUE_T, JsTok.Empty;
        }
    }
    if c == 'f' && pos + 4 < src.len {
        let p1: u32 = pos + 1;
        let p2: u32 = pos + 2;
        let p3: u32 = pos + 3;
        let p4: u32 = pos + 4;
        if p1 < src.len && p2 < src.len && p3 < src.len && p4 < src.len && src[p1] == 'a' && src[p2] == 'l' && src[p3] == 's' && src[p4] == 'e' {
            l.pos = pos + 5;
            return FALSE_T, JsTok.Empty;
        }
    }
    if c == 'n' && pos + 3 < src.len {
        let p1: u32 = pos + 1;
        let p2: u32 = pos + 2;
        let p3: u32 = pos + 3;
        if p1 < src.len && p2 < src.len && p3 < src.len && src[p1] == 'u' && src[p2] == 'l' && src[p3] == 'l' {
            l.pos = pos + 4;
            return NULL_T, JsTok.Empty;
        }
    }
    l.pos = pos + 1;
    return '?', JsTok.Empty;
}

inline fn lex(l: JsonLexer&) -> i32, JsTok {
    let src = l.src;
    let cls = l.cls;
    let pos: u32 = js_skip_ws(cls, l.pos);
    if pos >= src.len {
        l.pos = pos;
        return 0, JsTok.Empty;
    }

    let c = src[pos];

    // Structural punctuation (inlined directly into pull/LALR callers)
    if c == '{' || c == '}' || c == '[' || c == ']' || c == ':' || c == ',' {
        l.pos = pos + 1;
        return c, JsTok.Empty;
    }

    // String fast path (SIMD-classified 8-byte SWAR scan; escapes go out-of-line)
    if c == '"' {
        let start: u32 = pos + 1;
        let end = js_find_str_special(cls, start);
        if end < src.len && src[end] == '"' {
            l.pos = end + 1;
            return STR_T, JsTok.Span { start: start, len: end - start, escaped: false };
        }
        return lex_str_escaped(l, start, end);
    }

    if (c >= '0' && c <= '9') || c == '-' {
        return lex_num(l, pos);
    }

    return lex_word(l, pos);
}

fn error(l: JsonLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

fn parse_json(src: const u8[:], doc: JsonDoc&) -> bool, u8[>..] {
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    js_scan_build(src, cls);
    var l = JsonLexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" };
    let rc = js_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    return true, str("");
}

// --- Serde-style typed struct decoding via `const for` + `const if` ---
//
// Plain Goose structs decode without macros or `#[derive]`:
//   - Fields without `= ...` are required (`const if !has_default<A>`).
//   - Fields with `= ...` keep their declared defaults when omitted in JSON.
//   - Strings decode into `const u8[:]` (zero-copy slice into `src` when unescaped),
//     `u8[..C]` (inline fixed-cap buffer), or `u8[>..]` (owned growable buffer).
//   - `from_json<T>(src)` returns `T, bool, u8[>..]` for plain structs;
//     `from_json(src, out)` decodes in-place for `root struct` or loop reuse.

fn unescape_json<B>(src: const u8[:], dst: B&) -> bool {
    dst.clear();
    var has_esc = false;
    for c in src {
        if c == '\\' { has_esc = true; break; }
    }
    if !has_esc {
        const if !same<B, u8[>..]> {
            guard src.len <= dst.cap else { return false; }
        }
        dst.append(src);
        return true;
    }
    var i: i64 = 0;
    while i < src.len {
        let c = src[i];
        if c != '\\' {
            const if !same<B, u8[>..]> { guard dst.len < dst.cap else { return false; } }
            dst.push(c);
            i += 1;
            continue;
        }
        i += 1;
        guard i < src.len else { return false; }
        let e = src[i];
        i += 1;
        var out_c: u8 = 0;
        if e == '"' || e == '\\' || e == '/' { out_c = e; }
        else if e == 'b' { out_c = 8; }
        else if e == 'f' { out_c = 12; }
        else if e == 'n' { out_c = '\n'; }
        else if e == 'r' { out_c = '\r'; }
        else if e == 't' { out_c = '\t'; }
        else if e == 'u' {
            guard i + 4 <= src.len else { return false; }
            var cp: i64 = 0;
            for k in 4 {
                let d = ascii::hex_value(src[i + k]);
                guard d >= 0 else { return false; }
                cp = cp * 16 + d;
            }
            i += 4;
            if cp >= 0xD800 && cp < 0xDC00 && i + 6 <= src.len && src[i] == '\\' && src[i + 1] == 'u' {
                var lo: i64 = 0;
                for k in 4 {
                    let d = ascii::hex_value(src[i + 2 + k]);
                    guard d >= 0 else { return false; }
                    lo = lo * 16 + d;
                }
                if lo >= 0xDC00 && lo < 0xE000 {
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                    i += 6;
                }
            }
            if cp < 128 {
                out_c = cp as! u8;
            } else {
                var tmp: u8[>..] = [];
                push_utf8(tmp, cp);
                const if !same<B, u8[>..]> { guard dst.len + tmp.len <= dst.cap else { return false; } }
                dst.append(tmp);
                continue;
            }
        } else {
            return false;
        }
        const if !same<B, u8[>..]> { guard dst.len < dst.cap else { return false; } }
        dst.push(out_c);
    }
    return true;
}

fn default_or_zero<T>() -> T {
    const if same<T, i64> || same<T, i32> || same<T, u32> || same<T, u64> || same<T, i16> || same<T, u16> || same<T, i8> || same<T, u8> {
        return 0;
    } else const if same<T, f64> || same<T, f32> {
        return 0.0;
    } else const if same<T, bool> {
        return false;
    } else const if same<T, const u8[:]> {
        return "";
    } else const if same<T, u8[>..]> {
        var s: u8[>..] = [];
        return s;
    } else {
        const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
            const if same<T, u8[..C]> {
                var s: u8[..C] = "";
                return s;
            }
        }
        return T {
            const for <N, A, U> in fields<T> {
                const if !has_default<A> {
                    A: default_or_zero<U>(),
                }
            },
            ..
        };
    }
}

fn decode_val(src: const u8[:], v: const Json..&, out: i64&, err: u8[>..]&) -> bool {
    match v { Int &n => { out = n.v; true }, _ => { err.append("expected integer"); false } }
}
fn decode_val(src: const u8[:], v: const Json..&, out: i32&, err: u8[>..]&) -> bool {
    match v { Int &n => { out = n.v as! i32; true }, _ => { err.append("expected integer"); false } }
}
fn decode_val(src: const u8[:], v: const Json..&, out: u32&, err: u8[>..]&) -> bool {
    match v {
        Int &n => {
            guard n.v >= 0 else { err.append("expected non-negative integer"); return false; }
            out = n.v as! u32;
            true
        },
        _ => { err.append("expected integer"); false },
    }
}
fn decode_val(src: const u8[:], v: const Json..&, out: u64&, err: u8[>..]&) -> bool {
    match v {
        Int &n => {
            guard n.v >= 0 else { err.append("expected non-negative integer"); return false; }
            out = n.v as! u64;
            true
        },
        _ => { err.append("expected integer"); false },
    }
}
fn decode_val(src: const u8[:], v: const Json..&, out: f64&, err: u8[>..]&) -> bool {
    match v {
        Float &f => { out = f.v; true },
        Int &n => { out = n.v; true },
        _ => { err.append("expected number"); false },
    }
}
fn decode_val(src: const u8[:], v: const Json..&, out: f32&, err: u8[>..]&) -> bool {
    match v {
        Float &f => { out = f.v as! f32; true },
        Int &n => { out = (n.v as f64) as! f32; true },
        _ => { err.append("expected number"); false },
    }
}
fn decode_val(src: const u8[:], v: const Json..&, out: bool&, err: u8[>..]&) -> bool {
    match v { Bool &b => { out = b.v; true }, _ => { err.append("expected boolean"); false } }
}
fn decode_val(src: const u8[:], v: const Json..&, out: u8[>..]&, err: u8[>..]&) -> bool {
    match v {
        Str &s => {
            if unescape_json(src[s.start..s.start + s.len], out) { return true; }
            err.append("invalid string escape");
            false
        },
        _ => { err.append("expected string"); false },
    }
}
fn decode_val(src: const u8[:], v: const Json..&, out: (const u8[:])&, err: u8[>..]&) -> bool {
    match v {
        Str &s => {
            let raw = src[s.start..s.start + s.len];
            for c in raw {
                if c == '\\' { err.append("escaped string cannot borrow as const u8[:]"); return false; }
            }
            out = raw;
            true
        },
        _ => { err.append("expected string"); false },
    }
}

fn decode_enum<E>(src: const u8[:], v: const Json..&, out: E&, err: u8[>..]&) -> bool {
    match v {
        Str &s => {
            let raw = src[s.start..s.start + s.len];
            const for <N, V> in variants<E> {
                if raw == N { out = V; return true; }
            }
            err.append("unknown enum variant");
            false
        },
        _ => { err.append("expected enum string"); false },
    }
}

fn decode_array<T>(src: const u8[:], v: const Json..&, out: T[>..]&, err: u8[>..]&) -> bool {
    match v {
        Arr &a => {
            out.clear();
            var rev: const Json..&[>..] = [];
            var cur = a.first;
            while cur {
                match cur {
                    Elem &e => { rev.push(e.val); cur .= e.next; },
                    _ => { err.append("corrupt array"); return false; },
                }
            }
            var i: i64 = rev.len - 1;
            while i >= 0 {
                var elem = default_or_zero<T>();
                if !decode_val(src, rev[i], elem, err) { return false; }
                out.push(elem);
                i -= 1;
            }
            true
        },
        _ => { err.append("expected array"); false },
    }
}

fn decode_val(src: const u8[:], v: const Json..&, out: i64[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn decode_val(src: const u8[:], v: const Json..&, out: i32[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn decode_val(src: const u8[:], v: const Json..&, out: u32[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn decode_val(src: const u8[:], v: const Json..&, out: u64[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn decode_val(src: const u8[:], v: const Json..&, out: f64[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn decode_val(src: const u8[:], v: const Json..&, out: f32[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn decode_val(src: const u8[:], v: const Json..&, out: bool[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn decode_val(src: const u8[:], v: const Json..&, out: (const u8[:])[>..]&, err: u8[>..]&) -> bool {
    match v {
        Arr &a => {
            out.clear();
            var rev: const Json..&[>..] = [];
            var cur = a.first;
            while cur {
                match cur {
                    Elem &e => { rev.push(e.val); cur .= e.next; },
                    _ => { err.append("corrupt array"); return false; },
                }
            }
            var i: i64 = rev.len - 1;
            while i >= 0 {
                match rev[i] {
                    Str &s => {
                        let raw = src[s.start..s.start + s.len];
                        for c in raw { if c == '\\' { err.append("escaped string in const u8[:] array"); return false; } }
                        out.push(raw);
                    },
                    _ => { err.append("expected string element"); return false; },
                }
                i -= 1;
            }
            true
        },
        _ => { err.append("expected array"); false },
    }
}

// Generic struct & inline-string decoder via compile-time `const for` + `const if`.
fn decode_val<T>(src: const u8[:], v: const Json..&, out: T&, err: u8[>..]&) -> bool {
    const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
        const if same<T, u8[..C]> {
            match v {
                Str &s => {
                    if unescape_json(src[s.start..s.start + s.len], out) { return true; }
                    err.append("string too long or invalid escape");
                    return false;
                },
                _ => { err.append("expected string"); return false; },
            }
        }
    }
    match v {
        Obj &o => {
            var nfields: i64 = 0;
            const for <N, A> in fields<T> { nfields += 1; }
            var seen: bool[..64] = [];
            for k in nfields { seen.push(false); }

            var cur = o.first;
            while cur {
                match cur {
                    Member &m => {
                        let key = src[m.kstart..m.kstart + m.klen];
                        var fi: i64 = 0;
                        const for <N, A> in fields<T> {
                            if key == N {
                                if !decode_val(src, m.val, out.A, err) {
                                    err.append(str(" (in field '", N, "')"));
                                    return false;
                                }
                                seen[fi] = true;
                            }
                            fi += 1;
                        }
                        cur .= m.next;
                    },
                    _ => { err.append("corrupt object"); return false; },
                }
            }

            var fi: i64 = 0;
            const for <N, A> in fields<T> {
                const if !has_default<A> {
                    if !seen[fi] {
                        err.append(str("missing required field '", N, "'"));
                        return false;
                    }
                }
                fi += 1;
            }
            true
        },
        _ => { err.append("expected object"); false },
    }
}

// Decode from an already-parsed LALR DOM (`JsonDoc`).
fn from_dom<T>(src: const u8[:], doc: JsonDoc&, out: T&) -> bool, u8[>..] {
    guard doc.roots.len == 1 else { return false, str("empty document"); }
    var derr: u8[>..] = [];
    if !decode_val(src, doc.roots[0], out, derr) {
        return false, derr;
    }
    return true, str("");
}

// --- 1-pass zero-DOM typed decoder powered by gooseyacc `-pull` + `%scan` (simd for) ---

fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: i64&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    guard tk == INT_T else { err.append("expected integer"); return false; }
    out = js_tok_as_IntVal(lv).v;
    true
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: i32&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    guard tk == INT_T else { err.append("expected integer"); return false; }
    out = js_tok_as_IntVal(lv).v as! i32;
    true
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: u32&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    guard tk == INT_T else { err.append("expected integer"); return false; }
    let v = js_tok_as_IntVal(lv).v;
    guard v >= 0 else { err.append("expected non-negative integer"); return false; }
    out = v as! u32;
    true
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: u64&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    guard tk == INT_T else { err.append("expected integer"); return false; }
    let v = js_tok_as_IntVal(lv).v;
    guard v >= 0 else { err.append("expected non-negative integer"); return false; }
    out = v as! u64;
    true
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: f64&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    if tk == FLT_T { out = js_tok_as_FltVal(lv).v; return true; }
    if tk == INT_T { out = js_tok_as_IntVal(lv).v; return true; }
    err.append("expected number");
    false
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: f32&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    if tk == FLT_T { out = js_tok_as_FltVal(lv).v as! f32; return true; }
    if tk == INT_T { out = (js_tok_as_IntVal(lv).v as f64) as! f32; return true; }
    err.append("expected number");
    false
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: bool&, err: u8[>..]&) -> bool {
    let tk, _ = js_pull_next(p);
    if tk == TRUE_T { out = true; return true; }
    if tk == FALSE_T { out = false; return true; }
    err.append("expected boolean");
    false
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: u8[>..]&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    guard tk == STR_T else { err.append("expected string"); return false; }
    let sp = js_tok_as_Span(lv);
    let raw = src[sp.start..sp.start + sp.len];
    if !sp.escaped {
        out.clear();
        out.append(raw);
        return true;
    }
    if unescape_json(raw, out) { return true; }
    err.append("invalid string escape");
    false
}
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: (const u8[:])&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    guard tk == STR_T else { err.append("expected string"); return false; }
    let sp = js_tok_as_Span(lv);
    guard !sp.escaped else { err.append("escaped string cannot borrow as const u8[:]"); return false; }
    out = src[sp.start..sp.start + sp.len];
    true
}

fn pull_enum<E>(src: const u8[:], p: JsPull<JsonLexer>&, out: E&, err: u8[>..]&) -> bool {
    let tk, lv = js_pull_next(p);
    guard tk == STR_T else { err.append("expected enum string"); return false; }
    let sp = js_tok_as_Span(lv);
    let raw = src[sp.start..sp.start + sp.len];
    const for <N, V> in variants<E> {
        if raw == N { out = V; return true; }
    }
    err.append("unknown enum variant");
    false
}

fn pull_array<T>(src: const u8[:], p: JsPull<JsonLexer>&, out: T[>..]&, err: u8[>..]&) -> bool {
    out.clear();
    return js_each_elements(p) {
        var elem = default_or_zero<T>();
        if !pull_val(src, p, elem, err) {
            return false;
        }
        out.push(elem);
    };
}

fn pull_lim_array<E, A>(src: const u8[:], p: JsPull<JsonLexer>&, out: A&, err: u8[>..]&) -> bool {
    out.clear();
    return js_each_elements(p) {
        if out.len >= out.cap {
            err.append("array exceeds capacity");
            return false;
        }
        var elem = default_or_zero<E>();
        if !pull_val(src, p, elem, err) {
            return false;
        }
        out.push(elem);
    };
}

fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: i64[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: i32[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: u32[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: u64[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: f64[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: f32[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: bool[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }

fn pull_val<T>(src: const u8[:], p: JsPull<JsonLexer>&, out: T&, err: u8[>..]&) -> bool {
    const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
        const if same<T, u8[..C]> {
            let tk, lv = js_pull_next(p);
            guard tk == STR_T else { err.append("expected string"); return false; }
            let sp = js_tok_as_Span(lv);
            let raw = src[sp.start..sp.start + sp.len];
            if !sp.escaped {
                guard raw.len <= out.cap else { err.append("string too long"); return false; }
                out.clear();
                out.append(raw);
                return true;
            }
            if unescape_json(raw, out) { return true; }
            err.append("string too long or invalid escape");
            return false;
        }
    }
    var nfields: i64 = 0;
    const for <N, A> in fields<T> { nfields += 1; }
    var seen: bool[..64] = [];
    for k in nfields { seen.push(false); }

    let iter_ok = js_each_members(p) { kspan =>
        let key = src[kspan.start..kspan.start + kspan.len];
        var matched = false;
        var fi: i64 = 0;
        const for <N, A> in fields<T> {
            if !matched && key == N {
                if !pull_val(src, p, out.A, err) {
                    err.append(str(" (in field '", N, "')"));
                    return false;
                }
                seen[fi] = true;
                matched = true;
            }
            fi += 1;
        }
        if !matched {
            if !js_skip_value(p) {
                return false;
            }
        }
    };
    if !iter_ok {
        if err.len == 0 { err.append(p.err_msg); }
        return false;
    }

    var fi: i64 = 0;
    const for <N, A> in fields<T> {
        const if !has_default<A> {
            if !seen[fi] {
                err.append(str("missing required field '", N, "'"));
                return false;
            }
        }
        fi += 1;
    }
    true
}

// 1-pass zero-DOM typed JSON decoder (in-place, supports `root struct` and loop reuse).
fn from_json<T>(src: const u8[:], out: T&) -> bool, u8[>..] {
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    js_scan_build(src, cls);
    var p = JsPull<JsonLexer> { lex: JsonLexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" }, .. };
    var derr: u8[>..] = [];
    if !pull_val(src, p, out, derr) {
        return false, if derr.len > 0 { derr } else { str(p.err_msg) };
    }
    if !js_pull_finish(p) {
        return false, str(p.err_msg);
    }
    return true, str("");
}

// 1-pass zero-DOM typed JSON decoder (returns plain structs by value, serde style).
fn from_json<T>(src: const u8[:]) -> T, bool, u8[>..] {
    var out = default_or_zero<T>();
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    js_scan_build(src, cls);
    var p = JsPull<JsonLexer> { lex: JsonLexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" }, .. };
    var derr: u8[>..] = [];
    if !pull_val(src, p, out, derr) {
        return out, false, if derr.len > 0 { derr } else { str(p.err_msg) };
    }
    if !js_pull_finish(p) {
        return out, false, str(p.err_msg);
    }
    return out, true, str("");
}

// --- Example domain structs for typed decoding smoke tests ---

enum Side { Buy, Sell }
fn decode_val(src: const u8[:], v: const Json..&, out: Side&, err: u8[>..]&) -> bool { decode_enum(src, v, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: Side&, err: u8[>..]&) -> bool { pull_enum(src, p, out, err) }

struct User {
    uid: const u8[:] = "",
    tier: u8[..16] = "free",
    verified: bool = false,
    score: f64,
    email: u8[>..] = [],
}

struct Fill {
    tx: i64,
    fee: f64 = 0.0,
    maker: bool = false,
}
fn decode_val(src: const u8[:], v: const Json..&, out: Fill[>..]&, err: u8[>..]&) -> bool { decode_array(src, v, out, err) }
fn pull_val(src: const u8[:], p: JsPull<JsonLexer>&, out: Fill[>..]&, err: u8[>..]&) -> bool { pull_array(src, p, out, err) }

root struct Order {
    symbol: const u8[:] = "",
    side: Side = Side.Buy,
    price: f64,
    qty: f64,
    user: User,
    fills: Fill[>..] = [],
    flags: i32[>..] = [],
}

fn run_serde_tests() {
    // 1. 1-pass zero-DOM value-returning decode (including unknown nested field skipped via js_skip_value!)
    let u, uok, uerr = from_json<User>("{\"uid\":\"usr_001\",\"extra\":{\"nested\":[1,true,null]},\"email\":\"a\\u0040b.com\",\"verified\":true,\"score\":98.5}");
    assert(uok && uerr.len == 0);
    assert(u.uid == "usr_001" && u.email == "a@b.com" && u.tier == "free" && u.verified && u.score == 98.5);

    // 2. 1-pass zero-DOM in-place decode into `root struct` (nested struct, enum, struct array, primitive array)
    let payload = "{\"symbol\":\"BTC-USD\",\"side\":\"Sell\",\"price\":95420.5,\"qty\":1.25,\"user\":{\"uid\":\"usr_001\",\"email\":\"a@b.com\",\"verified\":true,\"score\":98.5},\"fills\":[{\"tx\":101,\"fee\":0.0005,\"maker\":true},{\"tx\":102,\"fee\":0.0012}],\"flags\":[1,0,-5,42]}";
    var ord = Order { price: 0.0, qty: 0.0, user: default_or_zero<User>() };
    let ok, err = from_json(payload, ord);
    assert(ok && err.len == 0);
    assert(ord.symbol == "BTC-USD" && ord.side == Side.Sell && ord.price == 95420.5);
    assert(ord.user.uid == "usr_001" && ord.user.tier == "free" && ord.user.score == 98.5);
    assert(ord.fills.len == 2 && ord.fills[0].tx == 101 && ord.fills[1].tx == 102 && !ord.fills[1].maker);
    assert(ord.flags.len == 4 && ord.flags[0] == 1 && ord.flags[2] == -5 && ord.flags[3] == 42);

    // 3. Also verify LALR DOM -> `from_dom` produces identical results
    var doc = JsonDoc { .. };
    let dok, _ = parse_json(payload, doc);
    assert(dok);
    var ord_dom = Order { price: 0.0, qty: 0.0, user: default_or_zero<User>() };
    let dmok, dmerr = from_dom(payload, doc, ord_dom);
    assert(dmok && dmerr.len == 0 && ord_dom.symbol == ord.symbol && ord_dom.fills.len == 2 && ord_dom.flags.len == 4);

    // 4. Missing required fields, bad enum variants, and trailing input fail cleanly
    let bad_u, ok2, err2 = from_json<User>("{\"uid\":\"usr_002\"}");
    assert(!ok2 && err2 == "missing required field 'score'");
    var bad_ord = Order { price: 0.0, qty: 0.0, user: default_or_zero<User>() };
    let ok3, err3 = from_json("{\"price\":1.0,\"qty\":2.0,\"user\":{\"score\":1.0},\"fills\":[{\"fee\":0.1}]}", bad_ord);
    assert(!ok3 && err3 == "missing required field 'tx' (in field 'fills')");
    let ok4, err4 = from_json("{\"side\":\"Hold\",\"price\":1.0,\"qty\":2.0,\"user\":{\"score\":1.0}}", bad_ord);
    assert(!ok4 && err4 == "unknown enum variant (in field 'side')");
}

fn main() {
    let argv = args();
    if argv.len >= 3 && (argv[1] == "--validate" || argv[1] == "--validate-pull") {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else {
            write_stderr("cannot read json file\n");
            exit(2);
        }
        if argv[1] == "--validate" {
            var doc = JsonDoc { .. };
            let ok, _ = parse_json(src, doc);
            exit(if ok && doc.roots.len == 1 { 0 } else { 1 });
        } else {
            var cls: u8[>..] = [];
            cls.resize(src.len, 0);
            js_scan_build(src, cls);
            var p = JsPull<JsonLexer> { lex: JsonLexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" }, .. };
            let ok = js_skip_doc(p) && js_pull_finish(p);
            exit(if ok { 0 } else { 1 });
        }
    }
    if argv.len >= 3 && (argv[1] == "--bench" || argv[1] == "--walk") {
        let do_walk = argv[1] == "--walk";
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else {
            write_stderr("cannot read json file\n");
            exit(1);
        }
        var iters: i64 = 100;
        if argv.len >= 4 {
            let v, ok = parse_int(argv[3]);
            if ok { iters = v; }
        }
        // Warmup + verify
        var wdoc = JsonDoc { .. };
        let wok, werr = parse_json(src, wdoc);
        if !wok {
            write_stderr(str("parse failed: ", werr, "\n"));
            exit(1);
        }
        let dom_bytes = bytes_of(wdoc.nodes).len;
        let dom_nodes = wdoc.nodes.len;

        let t0 = clock_ns();
        var total_nodes: i64 = 0;
        var checksum: u64 = 0;
        for r in iters {
            var cls: u8[>..] = [];
            cls.resize(src.len, 0);
            js_scan_build(src, cls);
            var doc = JsonDoc { .. };
            var l = JsonLexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" };
            let rc = js_parse(l, doc);
            assert(rc == 0 && !l.had_err);
            total_nodes += doc.nodes.len;
            if do_walk && doc.roots.len > 0 {
                checksum += walk_json(doc.roots[0]);
            }
        }
        let dt_ns = clock_ns() - t0;
        let dt_ms = dt_ns / 1000000.0;
        let total_mb = (src.len * iters) / (1024.0 * 1024.0);
        print("gooseyacc_json: iters=", iters, " nodes=", dom_nodes,
              " dom_bytes=", dom_bytes, " B/node=", (dom_bytes as f64) / dom_nodes,
              " checksum=", checksum, " time_ms=", dt_ms,
              " MB/s=", (total_mb * 1000.0) / dt_ms);
        return;
    }

    // Smoke tests
    let sample = "{\"name\":\"gooseyacc\",\"version\":2026,\"pi\":3.14159,\"ok\":true,\"none\":null,\"tags\":[\"lalr\",\"fast\",\"escaped\\n\\\"ok\\\"\",\"\\u0041\"],\"nested\":{\"a\":[1,-2,0,123456789],\"empty_obj\":{},\"empty_arr\":[]}}";
    var doc = JsonDoc { .. };
    let ok, err = parse_json(sample, doc);
    assert(ok);
    assert(doc.roots.len == 1);
    let chk = walk_json(doc.roots[0]);

    // Verified zero-copy to_bytes -> from_bytes round-trip + tamper rejection
    var img: u8[>..] = doc.nodes.to_bytes();
    var loaded, lok = from_bytes<Json..[>..]>(img);
    assert(lok && loaded.len == doc.nodes.len);
    img[img.len - 2] = img[img.len - 2] ^ 0x7F;
    var bad, bok = from_bytes<Json..[>..]>(img);
    assert(!bok && bad.len == 0);

    // Invalid JSON must be rejected (including tricky RFC 8259 / JSONTestSuite edge cases)
    var bad_doc = JsonDoc { .. };
    let ok2, err2 = parse_json("{\"a\": [1, 2,]}", bad_doc);
    assert(!ok2);
    for bad_case in ["", "01", "-01", "1.", ".5", "1e", "\"a\nb\"", "\"a\tb\"", "{\"a\":1", "[1,2", "\xEF\xBB\xBF{}", "1 2"] {
        var d = JsonDoc { .. };
        let ok_l, _ = parse_json(bad_case, d);
        assert(!ok_l);
        var cls: u8[>..] = [];
        cls.resize(bad_case.len, 0);
        js_scan_build(bad_case, cls);
        var p = JsPull<JsonLexer> { lex: JsonLexer { src: bad_case, cls: cls, pos: 0, had_err: false, err_msg: "" }, .. };
        assert(!(js_skip_doc(p) && js_pull_finish(p)));
    }
    for good_case in ["null", "true", "false", "0", "-0", "1e-400", "1e500", "\"\\uD83D\\uDE00\"", "[[[]]]"] {
        var d = JsonDoc { .. };
        let ok_l, _ = parse_json(good_case, d);
        assert(ok_l);
        var cls: u8[>..] = [];
        cls.resize(good_case.len, 0);
        js_scan_build(good_case, cls);
        var p = JsPull<JsonLexer> { lex: JsonLexer { src: good_case, cls: cls, pos: 0, had_err: false, err_msg: "" }, .. };
        assert(js_skip_doc(p) && js_pull_finish(p));
    }

    // Typed serde-style struct decoding tests
    run_serde_tests();

    print("json smoke tests passed! nodes=", doc.nodes.len, " bytes=", bytes_of(doc.nodes).len,
          " checksum=", chk, " err=", err2);
}
