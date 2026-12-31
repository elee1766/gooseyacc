%{
namespace gooseyacc_graphviz;
import std;

// Complete Graphviz DOT language LALR(1) grammar for gooseyacc
// (https://graphviz.org/doc/info/lang.html).
//
// Features:
//   - 0 shift/reduce and 0 reduce/reduce conflicts
//   - Multi-class `%scan` SIMD + parallel byte classifier (`gv_scan_build_par`)
//     and SIMD ASCII UTF-8 fast-path (`is_ascii_simd`)
//   - Case-insensitive keywords (`strict`, `graph`, `digraph`, `node`, `edge`, `subgraph`)
//   - All 4 DOT ID forms: alphanumeric/UTF-8 identifiers, numerals (`-3.14`, `.5`),
//     double-quoted strings (multiline, `\"`, `\<newline>`, `"a" + "b"` concat),
//     and arbitrarily nested HTML-like labels (`<<TABLE><TR><TD>...</TD></TR></TABLE>>`)
//   - C (`/* ... */`), C++ (`// ...`), and line-start `#` preprocessor comments
//   - Semantic enforcement of `--` (graph) vs `->` (digraph) edge operators
//   - Position-independent variable-mode AST (`DotNode..[>..]`) with 4-byte `&<u32>`
//     links (`to_bytes` / `from_bytes`), check-free walker (`walk_dot`), and `par for`
//     parallel walker (`par_walk_dot`).

enum GraphKind { Graph, Digraph }
enum AttrTarget { Graph, Node, Edge }
enum EdgeOp { Undirected, Directed }
enum IdKind { Ident, Numeral, Quoted, Html }

enum DotNode {
    Id { kind: IdKind, start: u32, len: u32 },
    Concat { lhs: const DotNode..&<u32>, rhs: const DotNode..&<u32> },
    Port { port: const DotNode..&<u32>, compass: const DotNode..&<u32>? },
    NodeId { id: const DotNode..&<u32>, port: const DotNode..&<u32>? },
    Attr { key: const DotNode..&<u32>, val: const DotNode..&<u32>?, next: const DotNode..&<u32>? },
    AttrStmt { target: AttrTarget, attrs: const DotNode..&<u32>? },
    GraphAttr { key: const DotNode..&<u32>, val: const DotNode..&<u32> },
    NodeStmt { node: const DotNode..&<u32>, attrs: const DotNode..&<u32>? },
    EdgeHop { op: EdgeOp, target: const DotNode..&<u32>, next: const DotNode..&<u32>? },
    EdgeStmt { src: const DotNode..&<u32>, hops: const DotNode..&<u32>, attrs: const DotNode..&<u32>? },
    Subgraph { id: const DotNode..&<u32>?, stmts: const DotNode..&<u32>? },
    StmtList { stmt: const DotNode..&<u32>, next: const DotNode..&<u32>? },
    Graph { strict: bool, kind: GraphKind, id: const DotNode..&<u32>?, stmts: const DotNode..&<u32>? },
}

root struct DotDoc {
    nodes:   DotNode..[>..]       = [],
    roots:   const DotNode..&[>..] = [],
    kind:    GraphKind            = GraphKind.Digraph,
    sem_err: bool                 = false,
    err_msg: u8[..128]            = "",
}

fn dot_fail(doc: DotDoc&, msg: const u8[:]) {
    if !doc.sem_err {
        doc.sem_err = true;
        doc.err_msg.clear();
        let n = if msg.len > 128 { 128 } else { msg.len };
        doc.err_msg.append(msg[..n]);
    }
}

inline fn dot_root(doc: const DotDoc&) -> const DotNode..&? {
    if doc.roots.len == 0 { return null; }
    return doc.roots[0];
}

inline fn dot_span(src: const u8[:], n: const DotNode..&) -> const u8[:] {
    match n {
        Id &x => src[x.start..x.start + x.len],
        _     => "",
    }
}

checkfree inline fn enum_tag<E>(v: E) -> u64 {
    var idx: u64 = 0;
    const for <N, V> in variants<E> {
        if v == V { return idx; }
        idx += 1;
    }
    return 0;
}

checkfree inline fn walk_dot_opt(n: const DotNode..?) -> u64 {
    guard n else { return 0; }
    return walk_dot(n);
}

checkfree recursive fn walk_dot(n: const DotNode..&) -> u64 {
    match n {
        Id &x        => 1 + enum_tag(x.kind) * 7 + (x.len as u64) * 31,
        Concat &x    => 2 + walk_dot(x.lhs) * 3 + walk_dot(x.rhs) * 5,
        Port &x      => 3 + walk_dot(x.port) * 3 + walk_dot_opt(x.compass) * 5,
        NodeId &x    => 4 + walk_dot(x.id) * 3 + walk_dot_opt(x.port) * 5,
        Attr &x      => 5 + walk_dot(x.key) * 3 + walk_dot_opt(x.val) * 5 + walk_dot_opt(x.next) * 7,
        AttrStmt &x  => 6 + enum_tag(x.target) * 7 + walk_dot_opt(x.attrs) * 3,
        GraphAttr &x => 7 + walk_dot(x.key) * 3 + walk_dot(x.val) * 5,
        NodeStmt &x  => 8 + walk_dot(x.node) * 3 + walk_dot_opt(x.attrs) * 5,
        EdgeHop &x   => 9 + enum_tag(x.op) * 7 + walk_dot(x.target) * 3 + walk_dot_opt(x.next) * 5,
        EdgeStmt &x  => 10 + walk_dot(x.src) * 3 + walk_dot(x.hops) * 5 + walk_dot_opt(x.attrs) * 7,
        Subgraph &x  => 11 + walk_dot_opt(x.id) * 3 + walk_dot_opt(x.stmts) * 5,
        StmtList &x  => 12 + walk_dot(x.stmt) * 3 + walk_dot_opt(x.next) * 5,
        Graph &x     => 13 + (if x.strict { 1 as u64 } else { 0 as u64 }) + enum_tag(x.kind) * 7 + walk_dot_opt(x.id) * 3 + walk_dot_opt(x.stmts) * 5,
    }
}

// Data-parallel AST walk over live Graphviz graphs (`par for`, zero-copy shared memory).
fn par_walk_dot(roots: const (const DotNode..&)[:], out: distinct u64[:]) {
    assert(out.len == roots.len);
    par for i in roots.len {
        out[i] = walk_dot(roots[i]);
    }
}
%}

%union {
    Span { start: u32, len: u32 },
    Flag { b: bool },
    GKind { k: GraphKind },
    Target { t: AttrTarget },
    Op { op: EdgeOp },
    Node { r: DotNode..& },
    OptNode { r: DotNode..&? },
    AttrPair { k: DotNode..&, v: DotNode..&? },
}

%init { if false { gv_vals.push(GvSym.Node { r: ctx.nodes.push(DotNode.Id { kind: IdKind.Ident, start: 0, len: 0 }) }); } }

%scan ws = ' ' | '\t' | '\n' | '\r'
%scan ident = 'a'..'z' | 'A'..'Z' | '0'..'9' | '_' | 128..255
%scan nl = '\n' | '\r'

%token <Span> IDENT NUMERAL QUOTED_STR HTML_STR
%token KW_STRICT KW_GRAPH KW_DIGRAPH KW_NODE KW_EDGE KW_SUBGRAPH
%token DIR_EDGE UNDIR_EDGE

%type <Flag> opt_strict
%type <GKind> graph_kind
%type <Target> attr_target
%type <Op> edge_op
%type <Node> graph id qstr_chain stmt attr_stmt node_id edge_rhs edge_target subgraph
%type <OptNode> opt_id stmt_list opt_attr_list attr_list attr_block opt_a_list a_list
%type <AttrPair> a_item

%start graphs

%%

graphs
    : graph
    | graphs graph
    ;

graph
    : opt_strict graph_kind opt_id '{' stmt_list '}' {
        let g = ctx.nodes.push(DotNode.Graph {
            strict: $1.b,
            kind:   $2.k,
            id:     $3.r,
            stmts:  $5.r,
        });
        ctx.roots.push(g);
        $$ = GvSym.Node { r: g };
    }
    ;

opt_strict
    : /* empty */ { $$ = GvSym.Flag { b: false }; }
    | KW_STRICT   { $$ = GvSym.Flag { b: true }; }
    ;

graph_kind
    : KW_GRAPH   { ctx.kind = GraphKind.Graph; $$ = GvSym.GKind { k: GraphKind.Graph }; }
    | KW_DIGRAPH { ctx.kind = GraphKind.Digraph; $$ = GvSym.GKind { k: GraphKind.Digraph }; }
    ;

opt_id
    : /* empty */ { $$ = GvSym.OptNode { r: null }; }
    | id          { $$ = GvSym.OptNode { r: $1.r }; }
    ;

id
    : IDENT      { $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Id { kind: IdKind.Ident, start: $1.start, len: $1.len }) }; }
    | NUMERAL    { $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Id { kind: IdKind.Numeral, start: $1.start, len: $1.len }) }; }
    | HTML_STR   { $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Id { kind: IdKind.Html, start: $1.start, len: $1.len }) }; }
    | qstr_chain { $$ = $1; }
    ;

qstr_chain
    : QUOTED_STR {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Id { kind: IdKind.Quoted, start: $1.start, len: $1.len }) };
    }
    | qstr_chain '+' QUOTED_STR {
        let rhs = ctx.nodes.push(DotNode.Id { kind: IdKind.Quoted, start: $3.start, len: $3.len });
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Concat { lhs: $1.r, rhs: rhs }) };
    }
    ;

stmt_list
    : /* empty */    { $$ = GvSym.OptNode { r: null }; }
    | stmt_list stmt { $$ = GvSym.OptNode { r: ctx.nodes.push(DotNode.StmtList { stmt: $2.r, next: $1.r }) }; }
    | stmt_list ';'  { $$ = $1; }
    ;

stmt
    : attr_stmt { $$ = $1; }
    | id '=' id {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.GraphAttr { key: $1.r, val: $3.r }) };
    }
    | node_id opt_attr_list {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.NodeStmt { node: $1.r, attrs: $2.r }) };
    }
    | node_id edge_rhs opt_attr_list {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.EdgeStmt { src: $1.r, hops: $2.r, attrs: $3.r }) };
    }
    | subgraph { $$ = $1; }
    | subgraph edge_rhs opt_attr_list {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.EdgeStmt { src: $1.r, hops: $2.r, attrs: $3.r }) };
    }
    ;

attr_stmt
    : attr_target attr_list {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.AttrStmt { target: $1.t, attrs: $2.r }) };
    }
    ;

attr_target
    : KW_GRAPH { $$ = GvSym.Target { t: AttrTarget.Graph }; }
    | KW_NODE  { $$ = GvSym.Target { t: AttrTarget.Node }; }
    | KW_EDGE  { $$ = GvSym.Target { t: AttrTarget.Edge }; }
    ;

opt_attr_list
    : /* empty */ { $$ = GvSym.OptNode { r: null }; }
    | attr_list   { $$ = $1; }
    ;

attr_list
    : attr_block           { $$ = $1; }
    | attr_list attr_block { $$ = if $2.r { $2 } else { $1 }; }
    ;

attr_block
    : '[' opt_a_list ']' { $$ = $2; }
    ;

opt_a_list
    : /* empty */ { $$ = GvSym.OptNode { r: null }; }
    | a_list      { $$ = $1; }
    ;

a_list
    : a_item opt_a_sep {
        $$ = GvSym.OptNode { r: ctx.nodes.push(DotNode.Attr { key: $1.k, val: $1.v, next: null }) };
    }
    | a_list a_item opt_a_sep {
        $$ = GvSym.OptNode { r: ctx.nodes.push(DotNode.Attr { key: $2.k, val: $2.v, next: $1.r }) };
    }
    ;

a_item
    : id '=' id { $$ = GvSym.AttrPair { k: $1.r, v: $3.r }; }
    | id        { $$ = GvSym.AttrPair { k: $1.r, v: null }; }
    ;

opt_a_sep
    : /* empty */
    | ';'
    | ','
    ;

node_id
    : id {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.NodeId { id: $1.r, port: null }) };
    }
    | id ':' id {
        let p = ctx.nodes.push(DotNode.Port { port: $3.r, compass: null });
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.NodeId { id: $1.r, port: p }) };
    }
    | id ':' id ':' id {
        let p = ctx.nodes.push(DotNode.Port { port: $3.r, compass: $5.r });
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.NodeId { id: $1.r, port: p }) };
    }
    ;

edge_rhs
    : edge_op edge_target {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.EdgeHop { op: $1.op, target: $2.r, next: null }) };
    }
    | edge_rhs edge_op edge_target {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.EdgeHop { op: $2.op, target: $3.r, next: $1.r }) };
    }
    ;

edge_op
    : DIR_EDGE {
        if ctx.kind == GraphKind.Graph {
            dot_fail(ctx, "syntax error: directed edge '->' is not allowed in undirected 'graph'");
        }
        $$ = GvSym.Op { op: EdgeOp.Directed };
    }
    | UNDIR_EDGE {
        if ctx.kind == GraphKind.Digraph {
            dot_fail(ctx, "syntax error: undirected edge '--' is not allowed in directed 'digraph'");
        }
        $$ = GvSym.Op { op: EdgeOp.Undirected };
    }
    ;

edge_target
    : node_id  { $$ = $1; }
    | subgraph { $$ = $1; }
    ;

subgraph
    : '{' stmt_list '}' {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Subgraph { id: null, stmts: $2.r }) };
    }
    | KW_SUBGRAPH '{' stmt_list '}' {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Subgraph { id: null, stmts: $3.r }) };
    }
    | KW_SUBGRAPH id '{' stmt_list '}' {
        $$ = GvSym.Node { r: ctx.nodes.push(DotNode.Subgraph { id: $2.r, stmts: $4.r }) };
    }
    ;

%%

// --- Graphviz DOT Lexer (SIMD %scan + ASCII UTF-8 fast-path + HTML labels) ---

checkfree fn is_ascii_simd(s: const u8[:]) -> bool {
    var non_ascii: i64 = 0;
    simd for i in s.len {
        if s[i] >= 0x80 { non_ascii += 1; }
    }
    return non_ascii == 0;
}

fn valid_utf8(s: const u8[:]) -> bool {
    if is_ascii_simd(s) { return true; }
    var i: i64 = 0;
    let n = s.len;
    while i < n {
        let b0 = s[i];
        if b0 < 0x80 { i += 1; continue; }
        if b0 >= 0xC2 && b0 <= 0xDF {
            guard i + 1 < n && (s[i + 1] & 0xC0) == 0x80 else { return false; }
            i += 2;
        } else if b0 >= 0xE0 && b0 <= 0xEF {
            guard i + 2 < n else { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            guard (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 else { return false; }
            if b0 == 0xE0 && b1 < 0xA0 { return false; }
            if b0 == 0xED && b1 >= 0xA0 { return false; }
            i += 3;
        } else if b0 >= 0xF0 && b0 <= 0xF4 {
            guard i + 3 < n else { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            let b3 = s[i + 3];
            guard (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 else { return false; }
            if b0 == 0xF0 && b1 < 0x90 { return false; }
            if b0 == 0xF4 && b1 > 0x8F { return false; }
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

inline fn lower_ascii(c: u8) -> u8 {
    if c >= 'A' && c <= 'Z' { return c - 'A' + 'a'; }
    return c;
}

inline fn eq_ci(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in a.len {
        if lower_ascii(a[i]) != b[i] { return false; }
    }
    return true;
}

inline fn is_digit(c: u8) -> bool { c >= '0' && c <= '9' }

inline fn is_ident_start(c: u8) -> bool {
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c >= 0x80
}

struct DotLexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[..128],
}

fn set_err(l: DotLexer&, msg: const u8[:]) {
    if !l.had_err {
        l.had_err = true;
        l.err_msg.clear();
        let n = if msg.len > 128 { 128 } else { msg.len };
        l.err_msg.append(msg[..n]);
    }
}

fn lex_err(l: DotLexer&, msg: const u8[:]) -> i32, GvTok {
    set_err(l, msg);
    return '?', GvTok.Empty;
}

fn lex(l: DotLexer&) -> i32, GvTok {
    let src = l.src;
    let cls = l.cls;
    let n = src.len as! u32;
    var pos = l.pos;

    // Skip optional UTF-8 BOM at start of input
    if pos == 0 && n >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF {
        pos = 3;
    }

    // Skip whitespace, C/C++ comments, and `#` preprocessor lines
    loop {
        pos = gv_skip_ws(cls, pos);
        if pos >= n {
            l.pos = pos;
            return 0, GvTok.Empty;
        }
        let c = src[pos];
        if c == '/' && pos + 1 < n && src[pos + 1] == '/' {
            pos = gv_find_nl(cls, pos + 2);
            continue;
        }
        if c == '/' && pos + 1 < n && src[pos + 1] == '*' {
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
                return lex_err(l, "unterminated block comment");
            }
            continue;
        }
        if c == '#' {
            // Graphviz treats `#` at start of line (ignoring leading horizontal ws) as a comment
            var p = pos;
            while p > 0 && (src[p - 1] == ' ' || src[p - 1] == '\t') { p -= 1; }
            if p == 0 || src[p - 1] == '\n' || src[p - 1] == '\r' {
                pos = gv_find_nl(cls, pos + 1);
                continue;
            }
        }
        break;
    }

    l.pos = pos;
    let c = src[pos];

    // Edge operators: `->` and `--`
    if c == '-' && pos + 1 < n {
        let nxt = src[pos + 1];
        if nxt == '>' {
            l.pos = pos + 2;
            return DIR_EDGE, GvTok.Empty;
        }
        if nxt == '-' {
            l.pos = pos + 2;
            return UNDIR_EDGE, GvTok.Empty;
        }
    }

    // Double-quoted string `"..."` (supports `\"` and `\<newline>` line continuation)
    if c == '"' {
        let start = pos;
        pos += 1;
        while pos < n {
            let ch = src[pos];
            if ch == '\\' {
                pos += 1;
                if pos >= n {
                    l.pos = n;
                    return lex_err(l, "unterminated quoted string");
                }
                pos += 1;
                continue;
            }
            if ch == '"' {
                pos += 1;
                l.pos = pos;
                return QUOTED_STR, GvTok.Span { start: start, len: pos - start };
            }
            pos += 1;
        }
        l.pos = n;
        return lex_err(l, "unterminated quoted string");
    }

    // HTML-like string `<...>` with balanced nested `<...>` tags, HTML comments, and quoted attrs
    if c == '<' {
        let start = pos;
        pos += 1;
        var depth: i32 = 1;
        while pos < n && depth > 0 {
            let ch = src[pos];
            if ch == '<' {
                // HTML comment `<!-- ... -->` inside HTML label
                if pos + 3 < n && src[pos + 1] == '!' && src[pos + 2] == '-' && src[pos + 3] == '-' {
                    pos += 4;
                    var closed = false;
                    while pos + 2 < n {
                        if src[pos] == '-' && src[pos + 1] == '-' && src[pos + 2] == '>' {
                            pos += 3;
                            closed = true;
                            break;
                        }
                        pos += 1;
                    }
                    if !closed {
                        l.pos = n;
                        return lex_err(l, "unterminated HTML comment");
                    }
                    continue;
                }
                depth += 1;
                pos += 1;
            } else if ch == '>' {
                depth -= 1;
                pos += 1;
            } else if (ch == '"' || ch == '\'') && depth > 1 {
                // Inside an inner HTML tag `<TD ALIGN="LEFT">`, quotes protect `>`/`<`
                let q = ch;
                pos += 1;
                while pos < n && src[pos] != q { pos += 1; }
                if pos >= n {
                    l.pos = n;
                    return lex_err(l, "unterminated attribute quote in HTML label");
                }
                pos += 1;
            } else {
                pos += 1;
            }
        }
        if depth != 0 {
            l.pos = n;
            return lex_err(l, "unterminated HTML-like string");
        }
        l.pos = pos;
        return HTML_STR, GvTok.Span { start: start, len: pos - start };
    }

    // Numerals: `[-]?(.[0-9]+ | [0-9]+(.[0-9]*)?)`
    if is_digit(c)
       || (c == '.' && pos + 1 < n && is_digit(src[pos + 1]))
       || (c == '-' && pos + 1 < n && (is_digit(src[pos + 1]) || (src[pos + 1] == '.' && pos + 2 < n && is_digit(src[pos + 2])))) {
        let start = pos;
        if src[pos] == '-' { pos += 1; }
        while pos < n && is_digit(src[pos]) { pos += 1; }
        if pos < n && src[pos] == '.' {
            pos += 1;
            while pos < n && is_digit(src[pos]) { pos += 1; }
        }
        l.pos = pos;
        return NUMERAL, GvTok.Span { start: start, len: pos - start };
    }

    // Identifiers and case-insensitive DOT keywords
    if is_ident_start(c) {
        let end = gv_skip_ident(cls, pos + 1);
        let w = src[pos..end];
        l.pos = end;
        let wlen = w.len;
        if wlen == 4 {
            if eq_ci(w, "node") { return KW_NODE, GvTok.Empty; }
            if eq_ci(w, "edge") { return KW_EDGE, GvTok.Empty; }
        } else if wlen == 5 {
            if eq_ci(w, "graph") { return KW_GRAPH, GvTok.Empty; }
        } else if wlen == 6 {
            if eq_ci(w, "strict") { return KW_STRICT, GvTok.Empty; }
        } else if wlen == 7 {
            if eq_ci(w, "digraph") { return KW_DIGRAPH, GvTok.Empty; }
        } else if wlen == 8 {
            if eq_ci(w, "subgraph") { return KW_SUBGRAPH, GvTok.Empty; }
        }
        return IDENT, GvTok.Span { start: pos, len: end - pos };
    }

    // Single-character punctuation
    if c == '{' || c == '}' || c == '[' || c == ']' || c == '=' || c == ';' || c == ',' || c == ':' || c == '+' {
        l.pos = pos + 1;
        return c, GvTok.Empty;
    }

    return lex_err(l, "unexpected character");
}

fn error(l: DotLexer&, msg: const u8[:]) {
    set_err(l, msg);
}

fn parse_dot(src: const u8[:], doc: DotDoc&) -> bool, u8[>..] {
    guard valid_utf8(src) else { return false, str("invalid UTF-8"); }
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    gv_scan_build_par(src, cls);
    doc.sem_err = false;
    doc.err_msg.clear();
    var l = DotLexer {
        src:     src,
        cls:     cls,
        pos:     0,
        had_err: false,
        err_msg: "",
    };
    let rc = gv_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    if doc.sem_err {
        return false, str(doc.err_msg);
    }
    return true, str("");
}
