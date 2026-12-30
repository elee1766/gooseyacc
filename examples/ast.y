%{
import std;

enum Expr {
    IntLit { v: i64 },
    Col { start: i32, len: i32 },
    BinOp { op: u8, lhs: i32, rhs: i32 },
    UnaryNeg { inner: i32 },
}

root struct AstCtx {
    nodes: Expr[>..],
    root: i32,
}

fn push_node(ctx: AstCtx&, e: Expr) -> i32 {
    let id = ctx.nodes.len as! i32;
    ctx.nodes.push(e);
    return id;
}
%}

%union {
    Num { v: i64 },
    Span { start: i32, len: i32 },
    Node { id: i32 },
}

%token <Num> INT
%token <Span> IDENT
%token SELECT FROM WHERE AND OR EQ

%type <Node> query expr

%left OR
%left AND
%left EQ
%left '+' '-'
%left '*' '/'
%right UMINUS

%%

query:
    SELECT expr FROM IDENT WHERE expr {
        let root_id = push_node(ctx, Expr.BinOp { op: 'W', lhs: $2.id, rhs: $6.id });
        ctx.root = root_id;
        $$ = SqlSym.Node { id: root_id };
    }
    | SELECT expr FROM IDENT {
        ctx.root = $2.id;
        $$ = $2;
    }
    ;

expr:
    INT { $$ = SqlSym.Node { id: push_node(ctx, Expr.IntLit { v: $1.v }) }; }
    | IDENT { $$ = SqlSym.Node { id: push_node(ctx, Expr.Col { start: $1.start, len: $1.len }) }; }
    | expr '+' expr { $$ = SqlSym.Node { id: push_node(ctx, Expr.BinOp { op: '+', lhs: $1.id, rhs: $3.id }) }; }
    | expr '-' expr { $$ = SqlSym.Node { id: push_node(ctx, Expr.BinOp { op: '-', lhs: $1.id, rhs: $3.id }) }; }
    | expr '*' expr { $$ = SqlSym.Node { id: push_node(ctx, Expr.BinOp { op: '*', lhs: $1.id, rhs: $3.id }) }; }
    | expr '/' expr { $$ = SqlSym.Node { id: push_node(ctx, Expr.BinOp { op: '/', lhs: $1.id, rhs: $3.id }) }; }
    | expr EQ expr  { $$ = SqlSym.Node { id: push_node(ctx, Expr.BinOp { op: '=', lhs: $1.id, rhs: $3.id }) }; }
    | expr AND expr { $$ = SqlSym.Node { id: push_node(ctx, Expr.BinOp { op: '&', lhs: $1.id, rhs: $3.id }) }; }
    | expr OR expr  { $$ = SqlSym.Node { id: push_node(ctx, Expr.BinOp { op: '|', lhs: $1.id, rhs: $3.id }) }; }
    | '-' expr %prec UMINUS { $$ = SqlSym.Node { id: push_node(ctx, Expr.UnaryNeg { inner: $2.id }) }; }
    | '(' expr ')' { $$ = $2; }
    ;

%%

struct SqlLexer {
    src: const u8[:],
    pos: i64,
    had_err: bool,
}

fn is_alpha(c: u8) -> bool {
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_'
}

fn lex(l: SqlLexer&) -> i32, SqlSym {
    while l.pos < l.src.len && (l.src[l.pos] == ' ' || l.src[l.pos] == '\t' || l.src[l.pos] == '\n') {
        l.pos += 1;
    }
    if l.pos >= l.src.len {
        return 0, SqlSym.Empty;
    }
    let c = l.src[l.pos];
    if c >= '0' && c <= '9' {
        var v: i64 = 0;
        while l.pos < l.src.len && l.src[l.pos] >= '0' && l.src[l.pos] <= '9' {
            v = v * 10 + (l.src[l.pos] - '0');
            l.pos += 1;
        }
        return INT, SqlSym.Num { v: v };
    }
    if is_alpha(c) {
        let start = l.pos;
        while l.pos < l.src.len && (is_alpha(l.src[l.pos]) || (l.src[l.pos] >= '0' && l.src[l.pos] <= '9')) {
            l.pos += 1;
        }
        let word = l.src[start..l.pos];
        if word == "SELECT" { return SELECT, SqlSym.Empty; }
        if word == "FROM" { return FROM, SqlSym.Empty; }
        if word == "WHERE" { return WHERE, SqlSym.Empty; }
        if word == "AND" { return AND, SqlSym.Empty; }
        if word == "OR" { return OR, SqlSym.Empty; }
        return IDENT, SqlSym.Span { start: start as! i32, len: (l.pos - start) as! i32 };
    }
    l.pos += 1;
    if c == '=' {
        return EQ, SqlSym.Empty;
    }
    return c, SqlSym.Empty;
}

fn error(l: SqlLexer&, msg: const u8[:]) {
    l.had_err = true;
    print("sql error: ", msg);
}

recursive fn dump_expr(nodes: Expr[:], src: const u8[:], id: i32, out: u8[>..]&) {
    match nodes[id] {
        IntLit n => format(out, n.v),
        Col c => out.append(src[c.start..c.start + c.len]),
        UnaryNeg u => {
            out.append("(-");
            dump_expr(nodes, src, u.inner, out);
            out.push(')');
        },
        BinOp b => {
            out.push('(');
            dump_expr(nodes, src, b.lhs, out);
            out.push(' ');
            out.push(b.op);
            out.push(' ');
            dump_expr(nodes, src, b.rhs, out);
            out.push(')');
        },
    }
}

fn main() {
    let q = "SELECT price * qty + 1 FROM orders WHERE active = 1 AND total = -5";
    var l = SqlLexer { src: q, pos: 0, had_err: false };
    var ctx = AstCtx { nodes: [], root: -1 };
    let rc = sql_parse(l, ctx);
    assert(rc == 0 && !l.had_err);
    var out: u8[>..] = [];
    dump_expr(ctx.nodes, q, ctx.root, out);
    print("AST: ", out);
    assert(out == "(((price * qty) + 1) W ((active = 1) & (total = (-5))))");
    print("sql ast test passed! nodes=", ctx.nodes.len);
}
