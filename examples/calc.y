%{
import std;
%}

%union {
    Num { v: i64 },
}

%token <Num> NUMBER
%type <Num> expr

%left '+' '-'
%left '*' '/'
%right UMINUS

%%

stmt:
    expr { ctx.result = $1.v; }
    ;

expr:
    NUMBER
    | expr '+' expr { $$ = YySym.Num { v: $1.v + $3.v }; }
    | expr '-' expr { $$ = YySym.Num { v: $1.v - $3.v }; }
    | expr '*' expr { $$ = YySym.Num { v: $1.v * $3.v }; }
    | expr '/' expr { $$ = YySym.Num { v: $1.v / $3.v }; }
    | '-' expr %prec UMINUS { $$ = YySym.Num { v: -$2.v }; }
    | '(' expr ')' { $$ = $2; }
    ;

%%

struct CalcLexer {
    src: const u8[:],
    pos: i64,
    had_err: bool,
    err_msg: u8[..128],
}

fn lex(l: CalcLexer&) -> i32, YySym {
    while l.pos < l.src.len && (l.src[l.pos] == ' ' || l.src[l.pos] == '\t' || l.src[l.pos] == '\n') {
        l.pos += 1;
    }
    if l.pos >= l.src.len {
        return 0, YySym.Empty;
    }
    let c = l.src[l.pos];
    if c >= '0' && c <= '9' {
        var v: i64 = 0;
        while l.pos < l.src.len && l.src[l.pos] >= '0' && l.src[l.pos] <= '9' {
            v = v * 10 + (l.src[l.pos] - '0');
            l.pos += 1;
        }
        return NUMBER, YySym.Num { v: v };
    }
    l.pos += 1;
    return c, YySym.Empty;
}

fn error(l: CalcLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

struct CalcCtx {
    result: i64,
}

fn eval(s: const u8[:]) -> i64, bool {
    var l = CalcLexer { src: s, pos: 0, had_err: false, err_msg: "" };
    var c = CalcCtx { result: 0 };
    let rc = yy_parse(l, c);
    return c.result, rc == 0 && !l.had_err;
}

fn main() {
    let r1, ok1 = eval("1 + 2 * 3");
    assert(ok1 && r1 == 7);

    let r2, ok2 = eval("(1 + 2) * (10 - 4) / 3");
    assert(ok2 && r2 == 6);

    let r3, ok3 = eval("-5 + -3 * -2");
    assert(ok3 && r3 == 1);

    let r4, ok4 = eval("100 - 20 - 5");
    assert(ok4 && r4 == 75);

    var bad_lex = CalcLexer { src: "1 + * 2", pos: 0, had_err: false, err_msg: "" };
    var bad_ctx = CalcCtx { result: 0 };
    let rc = yy_parse(bad_lex, bad_ctx);
    assert(rc == 1 && bad_lex.had_err);
    print("calc tests passed! expected error msg: ", bad_lex.err_msg);
}
