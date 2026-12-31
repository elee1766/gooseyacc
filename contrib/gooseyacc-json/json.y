%{
namespace gooseyacc_json;
import std;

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

// Idiomatic DOM query helpers on `Json..&` (members/elements are stored in reverse parse order).
inline fn json_root(doc: const JsonDoc&) -> const Json..&? {
    if doc.roots.len == 0 { return null; }
    return doc.roots[0];
}

inline fn json_str(src: const u8[:], v: const Json..&) -> const u8[:] {
    match v { Str &s => src[s.start..s.start + s.len], _ => "" }
}

fn json_get(src: const u8[:], obj: const Json..&, key: const u8[:]) -> const Json..&? {
    var cur: const Json..&? = match obj { Obj &o => o.first, _ => null };
    while cur {
        match cur {
            Member &m => {
                if src[m.kstart..m.kstart + m.klen] == key { return m.val; }
                cur .= m.next;
            },
            _ => { break; },
        }
    }
    return null;
}

fn json_at(arr: const Json..&, idx: i64) -> const Json..&? {
    var cur: const Json..&? = null;
    var count: i64 = 0;
    match arr {
        Arr &a => { cur .= a.first; count = a.count; },
        _      => { return null; },
    }
    if idx < 0 || idx >= count { return null; }
    var skip = count - 1 - idx;
    while cur {
        match cur {
            Elem &e => {
                if skip == 0 { return e.val; }
                skip -= 1;
                cur .= e.next;
            },
            _ => { break; },
        }
    }
    return null;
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

// Data-parallel AST walk over live JSON roots (`par for`, zero-copy shared memory).
fn par_walk_json(roots: const (const Json..&)[:], out: distinct u64[:]) {
    assert(out.len == roots.len);
    par for i in roots.len {
        out[i] = walk_json(roots[i]);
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
    js_scan_build_par(src, cls);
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
    js_scan_build_par(src, cls);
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

fn validate_pull(src: const u8[:]) -> bool {
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    js_scan_build_par(src, cls);
    var p = JsPull<JsonLexer> { lex: JsonLexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" }, .. };
    return js_skip_doc(p) && js_pull_finish(p);
}

// Parallel multi-core NDJSON validator (`par for` + stackless `-pull` + shared SIMD `cls`).
// Returns true iff every non-empty line is valid RFC 8259 JSON, plus the count of valid lines.
fn validate_lines_par(src: const u8[:]) -> bool, i64 {
    var starts: u32[>..] = [];
    var ends:   u32[>..] = [];
    var i: i64 = 0;
    let n = src.len;
    while i < n {
        let s = i;
        while i < n && src[i] != '\n' { i += 1; }
        var e = i;
        if e > s && src[e - 1] == '\r' { e -= 1; }
        var lo = s;
        while lo < e && (src[lo] == ' ' || src[lo] == '\t') { lo += 1; }
        if lo < e {
            starts.push(lo as! u32);
            ends.push(e as! u32);
        }
        if i < n { i += 1; }
    }
    let m = starts.len;
    if m == 0 { return true, 0; }
    var cls: u8[>..] = [];
    cls.resize(n, 0);
    js_scan_build_par(src, cls);
    let cls_ro: const u8[:] = cls;
    let st_ro:  const u32[:] = starts;
    let en_ro:  const u32[:] = ends;
    var ok_arr: bool[>..] = [];
    ok_arr.resize(m, false);
    par for k in m {
        let line = src[st_ro[k]..en_ro[k]];
        let lcls = cls_ro[st_ro[k]..en_ro[k]];
        var p = JsPull<JsonLexer> { lex: JsonLexer { src: line, cls: lcls, pos: 0, had_err: false, err_msg: "" }, .. };
        ok_arr[k] = js_skip_doc(p) && js_pull_finish(p) && !p.lex.had_err;
    }
    for v in ok_arr {
        if !v { return false, m; }
    }
    return true, m;
}

// 1-pass zero-DOM typed JSON decoder (returns plain structs by value, serde style).
fn from_json<T>(src: const u8[:]) -> T, bool, u8[>..] {
    var out = default_or_zero<T>();
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    js_scan_build_par(src, cls);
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

