%{
namespace gooseyacc_jmespath;
import std;

enum JmUnaryOp { Not, Filter, ExpRef }
enum JmBinOp { Pipe, Or, And, Eq, Ne, Lt, Le, Gt, Ge, Dot, Bracket }

// Variable-mode JMESPath AST stored in a contiguous grow-only arena.
// Position-independent (`to_bytes(ast.nodes)` / `from_bytes<JmNode..[>..]>`) with full child links.
enum JmNode {
    Ident { start: u32, len: u32 },
    RawStr { start: u32, len: u32 },
    Lit { start: u32, len: u32 },
    Current,
    Wildcard,
    Flatten,
    Index { n: i64 },
    Slice { has_s: bool, s: i64, has_e: bool, e: i64, has_step: bool, step: i64 },
    Unary { op: JmUnaryOp, child: const JmNode..&<u32> },
    Bin { op: JmBinOp, left: const JmNode..&<u32>, right: const JmNode..&<u32> },
    Elem { item: const JmNode..&<u32>, next: const JmNode..&<u32>? },
    HashEntry { kstart: u32, klen: u32, val: const JmNode..&<u32>, next: const JmNode..&<u32>? },
    Call { start: u32, len: u32, args: const JmNode..&<u32>?, argc: varint },
    List { first: const JmNode..&<u32>?, count: varint },
    Hash { first: const JmNode..&<u32>?, count: varint },
}

root struct JmAst {
    nodes: JmNode..[>..]       = [],
    roots: const JmNode..&[>..] = [],
}

inline fn jm_span(src: const u8[:], n: const JmNode..&) -> const u8[:] {
    match n {
        Ident &x     => src[x.start..x.start + x.len],
        RawStr &x    => src[x.start..x.start + x.len],
        Lit &x       => src[x.start..x.start + x.len],
        Call &x      => src[x.start..x.start + x.len],
        HashEntry &x => src[x.kstart..x.kstart + x.klen],
        _            => "",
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

checkfree inline fn walk_jm_opt(n: const JmNode..?) -> u64 {
    guard n else { return 0; }
    return walk_jmespath(n);
}

checkfree recursive fn walk_jmespath(n: const JmNode..&) -> u64 {
    match n {
        Ident &x     => 1 + (x.len as u64) * 31,
        RawStr &x    => 2 + (x.len as u64) * 31,
        Lit &x       => 3 + (x.len as u64) * 31,
        Current      => 4,
        Wildcard     => 5,
        Flatten      => 6,
        Index &x     => 7 + (x.n as u64) * 31,
        Slice &x     => 8 + (x.s as u64) * 3 + (x.e as u64) * 5 + (x.step as u64) * 7,
        Unary &x     => 9 + enum_tag(x.op) * 7 + walk_jmespath(x.child) * 3,
        Bin &x       => 10 + enum_tag(x.op) * 7 + walk_jmespath(x.left) * 3 + walk_jmespath(x.right) * 5,
        Elem &x      => 11 + walk_jmespath(x.item) * 3 + walk_jm_opt(x.next) * 5,
        HashEntry &x => 12 + (x.klen as u64) * 7 + walk_jmespath(x.val) * 3 + walk_jm_opt(x.next) * 5,
        Call &x      => 13 + (x.len as u64) * 7 + (x.argc as u64) * 11 + walk_jm_opt(x.args) * 3,
        List &x      => 14 + (x.count as u64) * 11 + walk_jm_opt(x.first) * 3,
        Hash &x      => 15 + (x.count as u64) * 13 + walk_jm_opt(x.first) * 3,
    }
}

// Data-parallel AST walk over live JMESPath roots (`par for`, zero-copy shared memory).
fn par_walk_jmespath(roots: const (const JmNode..&)[:], out: distinct u64[:]) {
    assert(out.len == roots.len);
    par for i in roots.len {
        out[i] = walk_jmespath(roots[i]);
    }
}
%}

%union {
    Span { start: u32, len: u32 },
    Num { v: i64 },
    Node { r: JmNode..& },
    List { head: JmNode..&?, n: i64 },
}

%init { if false { jm_vals.push(JmSym.Node { r: ctx.nodes.push(JmNode.Current) }); } }

%scan ws = ' ' | '\t' | '\n' | '\r'

%token <Span> UNQUOTED_IDENT QUOTED_IDENT RAW_STRING LITERAL
%token <Num> NUMBER
%token FLATTEN FILTER OR AND EQ NE LE GE

%left '|'
%left OR
%left AND
%left EQ NE '<' LE '>' GE
%right '!'

%type <Node> doc expr primary postfix rhs_dot bracket_spec slice_spec func_arg
%type <Span> ident
%type <List> expr_list keyval_list opt_args arg_list

%%

doc:
    expr {
        ctx.roots.push($1.r);
        $$ = $1;
    }
    ;

expr:
    postfix                         { $$ = $1; }
    | '!' expr                      { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Unary { op: JmUnaryOp.Not, child: $2.r }) }; }
    | expr '|' expr                 { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Pipe, left: $1.r, right: $3.r }) }; }
    | expr OR expr                  { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Or, left: $1.r, right: $3.r }) }; }
    | expr AND expr                 { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.And, left: $1.r, right: $3.r }) }; }
    | expr EQ expr                  { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Eq, left: $1.r, right: $3.r }) }; }
    | expr NE expr                  { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Ne, left: $1.r, right: $3.r }) }; }
    | expr '<' expr                 { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Lt, left: $1.r, right: $3.r }) }; }
    | expr LE expr                  { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Le, left: $1.r, right: $3.r }) }; }
    | expr '>' expr                 { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Gt, left: $1.r, right: $3.r }) }; }
    | expr GE expr                  { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Ge, left: $1.r, right: $3.r }) }; }
    ;

postfix:
    primary                         { $$ = $1; }
    | postfix '.' rhs_dot           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Dot, left: $1.r, right: $3.r }) }; }
    | postfix bracket_spec          { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Bin { op: JmBinOp.Bracket, left: $1.r, right: $2.r }) }; }
    ;

primary:
    ident                           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Ident { start: $1.start, len: $1.len }) }; }
    | RAW_STRING                    { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.RawStr { start: $1.start, len: $1.len }) }; }
    | LITERAL                       { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Lit { start: $1.start, len: $1.len }) }; }
    | '@'                           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Current) }; }
    | '*'                           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Wildcard) }; }
    | UNQUOTED_IDENT '(' opt_args ')' { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Call { start: $1.start, len: $1.len, args: $3.head, argc: $3.n }) }; }
    | '(' expr ')'                  { $$ = $2; }
    | '{' keyval_list '}'           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Hash { first: $2.head, count: $2.n }) }; }
    | '[' expr_list ']'             { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.List { first: $2.head, count: $2.n }) }; }
    | '[' NUMBER ']'                { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Index { n: $2.v }) }; }
    | '[' slice_spec ']'            { $$ = $2; }
    | FLATTEN                       { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Flatten) }; }
    | FILTER expr ']'               { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Unary { op: JmUnaryOp.Filter, child: $2.r }) }; }
    ;

rhs_dot:
    ident                           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Ident { start: $1.start, len: $1.len }) }; }
    | '*'                           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Wildcard) }; }
    | UNQUOTED_IDENT '(' opt_args ')' { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Call { start: $1.start, len: $1.len, args: $3.head, argc: $3.n }) }; }
    | '{' keyval_list '}'           { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Hash { first: $2.head, count: $2.n }) }; }
    | '[' expr_list ']'             { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.List { first: $2.head, count: $2.n }) }; }
    ;

bracket_spec:
    '[' NUMBER ']'                  { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Index { n: $2.v }) }; }
    | '[' '*' ']'                   { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Wildcard) }; }
    | '[' slice_spec ']'            { $$ = $2; }
    | FLATTEN                       { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Flatten) }; }
    | FILTER expr ']'               { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Unary { op: JmUnaryOp.Filter, child: $2.r }) }; }
    ;

slice_spec:
    ':'                             { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: false, s: 0, has_e: false, e: 0, has_step: false, step: 0 }) }; }
    | NUMBER ':'                    { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: true, s: $1.v, has_e: false, e: 0, has_step: false, step: 0 }) }; }
    | ':' NUMBER                    { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: false, s: 0, has_e: true, e: $2.v, has_step: false, step: 0 }) }; }
    | NUMBER ':' NUMBER             { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: true, s: $1.v, has_e: true, e: $3.v, has_step: false, step: 0 }) }; }
    | ':' ':'                       { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: false, s: 0, has_e: false, e: 0, has_step: false, step: 0 }) }; }
    | NUMBER ':' ':'                { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: true, s: $1.v, has_e: false, e: 0, has_step: false, step: 0 }) }; }
    | ':' NUMBER ':'                { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: false, s: 0, has_e: true, e: $2.v, has_step: false, step: 0 }) }; }
    | NUMBER ':' NUMBER ':'         { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: true, s: $1.v, has_e: true, e: $3.v, has_step: false, step: 0 }) }; }
    | ':' ':' NUMBER                { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: false, s: 0, has_e: false, e: 0, has_step: true, step: $3.v }) }; }
    | NUMBER ':' ':' NUMBER         { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: true, s: $1.v, has_e: false, e: 0, has_step: true, step: $4.v }) }; }
    | ':' NUMBER ':' NUMBER         { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: false, s: 0, has_e: true, e: $2.v, has_step: true, step: $4.v }) }; }
    | NUMBER ':' NUMBER ':' NUMBER  { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Slice { has_s: true, s: $1.v, has_e: true, e: $3.v, has_step: true, step: $5.v }) }; }
    ;

ident:
    UNQUOTED_IDENT                  { $$ = JmSym.Span { start: $1.start, len: $1.len }; }
    | QUOTED_IDENT                  { $$ = JmSym.Span { start: $1.start, len: $1.len }; }
    ;

expr_list:
    expr                            { $$ = JmSym.List { head: ctx.nodes.push(JmNode.Elem { item: $1.r, next: null }), n: 1 }; }
    | expr_list ',' expr            { $$ = JmSym.List { head: ctx.nodes.push(JmNode.Elem { item: $3.r, next: $1.head }), n: $1.n + 1 }; }
    ;

keyval_list:
    ident ':' expr                  { $$ = JmSym.List { head: ctx.nodes.push(JmNode.HashEntry { kstart: $1.start, klen: $1.len, val: $3.r, next: null }), n: 1 }; }
    | keyval_list ',' ident ':' expr { $$ = JmSym.List { head: ctx.nodes.push(JmNode.HashEntry { kstart: $3.start, klen: $3.len, val: $5.r, next: $1.head }), n: $1.n + 1 }; }
    ;

opt_args:
    /* empty */                     { $$ = JmSym.List { head: null, n: 0 }; }
    | arg_list                      { $$ = $1; }
    ;

arg_list:
    func_arg                        { $$ = JmSym.List { head: ctx.nodes.push(JmNode.Elem { item: $1.r, next: null }), n: 1 }; }
    | arg_list ',' func_arg         { $$ = JmSym.List { head: ctx.nodes.push(JmNode.Elem { item: $3.r, next: $1.head }), n: $1.n + 1 }; }
    ;

func_arg:
    expr                            { $$ = $1; }
    | '&' expr                      { $$ = JmSym.Node { r: ctx.nodes.push(JmNode.Unary { op: JmUnaryOp.ExpRef, child: $2.r }) }; }
    ;

%%

// Minimal RFC 8259 JSON validator for JMESPath `` `literal` `` tokens.
fn json_skip_ws(s: const u8[:], pos: i64) -> i64 {
    var p = pos;
    while p < s.len && (s[p] == ' ' || s[p] == '\t' || s[p] == '\n' || s[p] == '\r') { p += 1; }
    return p;
}

fn is_hex(c: u8) -> bool {
    (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

fn json_scan_str(s: const u8[:], pos: i64) -> i64 {
    guard pos < s.len && s[pos] == '"' else { return -1; }
    var p = pos + 1;
    while p < s.len {
        let c = s[p];
        if c == '"' { return p + 1; }
        if c < 0x20 { return -1; }
        if c == '\\' {
            p += 1;
            guard p < s.len else { return -1; }
            let e = s[p];
            if e == '"' || e == '\\' || e == '/' || e == 'b' || e == 'f' || e == 'n' || e == 'r' || e == 't' {
                p += 1;
            } else if e == 'u' {
                p += 1;
                guard p + 4 <= s.len else { return -1; }
                for k in 4 { guard is_hex(s[p + k]) else { return -1; } }
                p += 4;
            } else {
                return -1;
            }
            continue;
        }
        p += 1;
    }
    return -1;
}

recursive fn json_scan_val(s: const u8[:], pos0: i64, depth: i32) -> i64 {
    guard depth < 256 else { return -1; }
    var p = json_skip_ws(s, pos0);
    guard p < s.len else { return -1; }
    let c = s[p];
    if c == '"' { return json_scan_str(s, p); }
    if c == '{' {
        p = json_skip_ws(s, p + 1);
        if p < s.len && s[p] == '}' { return p + 1; }
        loop {
            p = json_scan_str(s, p);
            guard p >= 0 else { return -1; }
            p = json_skip_ws(s, p);
            guard p < s.len && s[p] == ':' else { return -1; }
            p = json_scan_val(s, p + 1, depth + 1);
            guard p >= 0 else { return -1; }
            p = json_skip_ws(s, p);
            guard p < s.len else { return -1; }
            if s[p] == ',' { p = json_skip_ws(s, p + 1); continue; }
            if s[p] == '}' { return p + 1; }
            return -1;
        }
    }
    if c == '[' {
        p = json_skip_ws(s, p + 1);
        if p < s.len && s[p] == ']' { return p + 1; }
        loop {
            p = json_scan_val(s, p, depth + 1);
            guard p >= 0 else { return -1; }
            p = json_skip_ws(s, p);
            guard p < s.len else { return -1; }
            if s[p] == ',' { p = json_skip_ws(s, p + 1); continue; }
            if s[p] == ']' { return p + 1; }
            return -1;
        }
    }
    if c == 't' { guard p + 4 <= s.len && s[p..p + 4] == "true" else { return -1; } return p + 4; }
    if c == 'f' { guard p + 5 <= s.len && s[p..p + 5] == "false" else { return -1; } return p + 5; }
    if c == 'n' { guard p + 4 <= s.len && s[p..p + 4] == "null" else { return -1; } return p + 4; }
    if c == '-' || (c >= '0' && c <= '9') {
        if c == '-' {
            p += 1;
            guard p < s.len && s[p] >= '0' && s[p] <= '9' else { return -1; }
        }
        if s[p] == '0' {
            p += 1;
            if p < s.len && s[p] >= '0' && s[p] <= '9' { return -1; }
        } else {
            while p < s.len && s[p] >= '0' && s[p] <= '9' { p += 1; }
        }
        if p < s.len && s[p] == '.' {
            p += 1;
            let fs = p;
            while p < s.len && s[p] >= '0' && s[p] <= '9' { p += 1; }
            guard p > fs else { return -1; }
        }
        if p < s.len && (s[p] == 'e' || s[p] == 'E') {
            p += 1;
            if p < s.len && (s[p] == '+' || s[p] == '-') { p += 1; }
            let es = p;
            while p < s.len && s[p] >= '0' && s[p] <= '9' { p += 1; }
            guard p > es else { return -1; }
        }
        return p;
    }
    return -1;
}

fn valid_json_literal(s: const u8[:]) -> bool {
    let end = json_scan_val(s, 0, 0);
    guard end >= 0 else { return false; }
    return json_skip_ws(s, end) == s.len;
}

struct JmLexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[..128],
}

fn lex(l: JmLexer&) -> i32, JmTok {
    let src = l.src;
    let cls = l.cls;
    let n = src.len as! u32;
    var pos = jm_skip_ws(cls, l.pos);
    if pos >= n {
        l.pos = pos;
        return 0, JmTok.Empty;
    }

    let c = src[pos];

    // Unquoted identifier: [A-Za-z_][A-Za-z0-9_]*
    if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' {
        let start = pos;
        pos += 1;
        while pos < n {
            let ch = src[pos];
            if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' {
                pos += 1;
            } else {
                break;
            }
        }
        l.pos = pos;
        return UNQUOTED_IDENT, JmTok.Span { start: start, len: pos - start };
    }

    // Quoted identifier: "..." (JSON string syntax)
    if c == '"' {
        let end = json_scan_str(src, pos);
        if end < 0 { l.pos = n; return '?', JmTok.Empty; }
        l.pos = end as! u32;
        return QUOTED_IDENT, JmTok.Span { start: pos + 1, len: (end as! u32) - pos - 2 };
    }

    // Raw string literal: '...' (only \' and \\ escapes)
    if c == '\'' {
        let start = pos + 1;
        pos += 1;
        while pos < n {
            let ch = src[pos];
            if ch == '\\' {
                pos += 1;
                if pos >= n { l.pos = pos; return '?', JmTok.Empty; }
                pos += 1;
                continue;
            }
            if ch == '\'' {
                l.pos = pos + 1;
                return RAW_STRING, JmTok.Span { start: start, len: pos - start };
            }
            pos += 1;
        }
        l.pos = pos;
        return '?', JmTok.Empty;
    }

    // JSON literal: `...` (unescape \` to ` and validate as RFC 8259 JSON)
    if c == '`' {
        let start = pos + 1;
        pos += 1;
        var unesc: u8[>..] = [];
        var closed = false;
        while pos < n {
            let ch = src[pos];
            if ch == '\\' && pos + 1 < n && src[pos + 1] == '`' {
                unesc.push('`');
                pos += 2;
                continue;
            }
            if ch == '`' {
                pos += 1;
                closed = true;
                break;
            }
            unesc.push(ch);
            pos += 1;
        }
        l.pos = pos;
        if !closed || !valid_json_literal(unesc) { return '?', JmTok.Empty; }
        return LITERAL, JmTok.Span { start: start, len: pos - start - 1 };
    }

    // Number: -?[0-9]+
    if (c >= '0' && c <= '9') || c == '-' {
        var neg = false;
        if c == '-' {
            neg = true;
            pos += 1;
            if pos >= n || src[pos] < '0' || src[pos] > '9' {
                l.pos = pos;
                return '?', JmTok.Empty;
            }
        }
        var v: i64 = 0;
        while pos < n && src[pos] >= '0' && src[pos] <= '9' {
            v = v * 10 + (src[pos] - '0');
            pos += 1;
        }
        l.pos = pos;
        return NUMBER, JmTok.Num { v: if neg { -v } else { v } };
    }

    // Two-character tokens
    if pos + 1 < n {
        let c2 = src[pos + 1];
        if c == '[' && c2 == ']' { l.pos = pos + 2; return FLATTEN, JmTok.Empty; }
        if c == '[' && c2 == '?' { l.pos = pos + 2; return FILTER, JmTok.Empty; }
        if c == '|' && c2 == '|' { l.pos = pos + 2; return OR, JmTok.Empty; }
        if c == '&' && c2 == '&' { l.pos = pos + 2; return AND, JmTok.Empty; }
        if c == '=' && c2 == '=' { l.pos = pos + 2; return EQ, JmTok.Empty; }
        if c == '!' && c2 == '=' { l.pos = pos + 2; return NE, JmTok.Empty; }
        if c == '<' && c2 == '=' { l.pos = pos + 2; return LE, JmTok.Empty; }
        if c == '>' && c2 == '=' { l.pos = pos + 2; return GE, JmTok.Empty; }
    }

    // Valid single-character tokens
    if c == '.' || c == '*' || c == '[' || c == ']' || c == '{' || c == '}'
       || c == '(' || c == ')' || c == ',' || c == ':' || c == '|' || c == '!'
       || c == '@' || c == '&' || c == '<' || c == '>' {
        l.pos = pos + 1;
        return c, JmTok.Empty;
    }

    l.pos = pos + 1;
    return '?', JmTok.Empty;
}

fn error(l: JmLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

fn parse_jmespath(src: const u8[:], ast: JmAst&) -> bool, u8[>..] {
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    jm_scan_build_par(src, cls);
    var l = JmLexer { src: src, cls: cls, pos: 0, had_err: false, err_msg: "" };
    let rc = jm_parse(l, ast);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    return true, str("");
}

