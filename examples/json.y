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
    Span { start: u32, len: u32 },
    Node { r: Json..& },
    List { head: Json..&, count: i64 },
}

%init { if false { js_vals.push(JsSym.Node { r: ctx.nodes.push(Json.Null) }); } }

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

// RFC 8259 whitespace table: space (0x20), tab (0x09), LF (0x0A), CR (0x0D)
const WS_TBL: u8[256] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
];

// Fast byte classification for string scanning: 0=normal, 1=quote/backslash/control
const STR_SPECIAL: u8[256] = [
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
];

struct JsonLexer {
    src: const u8[:],
    pos: u32,
    had_err: bool,
    err_msg: u8[..128],
}

fn lex(l: JsonLexer&) -> i32, JsTok {
    let src = l.src;
    var pos: u32 = l.pos;

    while pos < src.len && WS_TBL[src[pos]] != 0 {
        pos += 1;
    }
    if pos >= src.len {
        l.pos = pos;
        return 0, JsTok.Empty;
    }

    let c = src[pos];

    // Structural punctuation (most frequent tokens alongside strings)
    if c == '{' || c == '}' || c == '[' || c == ']' || c == ':' || c == ',' {
        l.pos = pos + 1;
        return c, JsTok.Empty;
    }

    // String literal (zero-copy span, validates RFC 8259 escapes & control chars)
    if c == '"' {
        pos += 1;
        let start = pos;
        loop {
            while pos < src.len && STR_SPECIAL[src[pos]] == 0 {
                pos += 1;
            }
            if pos >= src.len {
                l.pos = pos;
                return '?', JsTok.Empty;
            }
            let ch = src[pos];
            if ch == '"' {
                l.pos = pos + 1;
                return STR_T, JsTok.Span { start: start, len: pos - start };
            }
            if ch == '\\' {
                pos += 1;
                if pos >= src.len { l.pos = pos; return '?', JsTok.Empty; }
                let esc = src[pos];
                if esc == '"' || esc == '\\' || esc == '/' || esc == 'b' || esc == 'f' || esc == 'n' || esc == 'r' || esc == 't' {
                    pos += 1;
                    continue;
                }
                if esc == 'u' {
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
                    continue;
                }
                l.pos = pos;
                return '?', JsTok.Empty;
            }
            // Unescaped control character (< 0x20) is illegal in RFC 8259
            l.pos = pos;
            return '?', JsTok.Empty;
        }
    }

    // Numbers: fast integer path, fall back to f64 for fractional/exponent/overflow
    if (c >= '0' && c <= '9') || c == '-' {
        let start = pos;
        var neg = false;
        if c == '-' {
            neg = true;
            pos += 1;
            if pos >= src.len || src[pos] < '0' || src[pos] > '9' {
                l.pos = pos;
                return '?', JsTok.Empty;
            }
        }
        var iv: i64 = 0;
        var digits: u32 = 0;
        if src[pos] == '0' {
            pos += 1;
            digits = 1;
        } else {
            while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
                iv = iv * 10 + (src[pos] - '0');
                pos += 1;
                digits += 1;
            }
        }
        var is_flt = digits > 18;
        if pos < src.len && src[pos] == '.' {
            is_flt = true;
            pos += 1;
            let fstart = pos;
            while pos < src.len && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
            if pos == fstart { l.pos = pos; return '?', JsTok.Empty; }
        }
        if pos < src.len && (src[pos] == 'e' || src[pos] == 'E') {
            is_flt = true;
            pos += 1;
            if pos < src.len && (src[pos] == '+' || src[pos] == '-') { pos += 1; }
            let estart = pos;
            while pos < src.len && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
            if pos == estart { l.pos = pos; return '?', JsTok.Empty; }
        }
        l.pos = pos;
        if !is_flt {
            return INT_T, JsTok.IntVal { v: if neg { -iv } else { iv } };
        }
        let fv, ok = parse_flt(src[start..pos]);
        if !ok { return '?', JsTok.Empty; }
        return FLT_T, JsTok.FltVal { v: fv };
    }

    // Literals: true, false, null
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

fn error(l: JsonLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

fn parse_json(src: const u8[:], doc: JsonDoc&) -> bool, u8[>..] {
    var l = JsonLexer { src: src, pos: 0, had_err: false, err_msg: "" };
    let rc = js_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    return true, str("");
}

fn main() {
    let argv = args();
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
            var doc = JsonDoc { .. };
            var l = JsonLexer { src: src, pos: 0, had_err: false, err_msg: "" };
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

    // Invalid JSON must be rejected
    var bad_doc = JsonDoc { .. };
    let ok2, err2 = parse_json("{\"a\": [1, 2,]}", bad_doc);
    assert(!ok2);
    print("json smoke tests passed! nodes=", doc.nodes.len, " bytes=", bytes_of(doc.nodes).len,
          " checksum=", chk, " err=", err2);
}
