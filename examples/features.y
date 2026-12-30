%{
import std;

root struct FeatCtx {
    values: i64[>..],
    mid_events: i32,
    err_count: i32,
    last_err: u8[>..],
}
%}

%union {
    Num { v: i64 },
    Flag { ok: bool },
}

%token <Num> NUM
%token LET SEMI

%type <Num> expr opt_init

%nonassoc '<'
%left '+' '-'
%left '*'
%right '^'

%error expr '<' expr '<': "chained comparisons are not allowed"

%%

program:
    /* empty */
    | program stmt
    ;

stmt:
    expr SEMI {
        ctx.values.push($1.v);
    }
    | LET { ctx.mid_events += 1; } opt_init SEMI {
        ctx.values.push($3.v);
    }
    | error SEMI {
        // recovered at semicolon
    }
    ;

opt_init:
    /* empty */ { $$ = FeatSym.Num { v: 999 }; }
    | '=' expr { $$ = $2; }
    ;

expr:
    NUM
    | expr '+' expr { $$ = FeatSym.Num { v: $1.v + $3.v }; }
    | expr '-' expr { $$ = FeatSym.Num { v: $1.v - $3.v }; }
    | expr '*' expr { $$ = FeatSym.Num { v: $1.v * $3.v }; }
    | expr '^' expr {
        var acc: i64 = 1;
        for i in $3.v { acc *= $1.v; }
        $$ = FeatSym.Num { v: acc };
    }
    | expr '<' expr {
        $$ = FeatSym.Num { v: if $1.v < $3.v { 1 } else { 0 } };
    }
    | '(' expr ')' { $$ = $2; }
    ;

%%

struct FeatLexer {
    src: const u8[:],
    pos: i64,
    err_count: i32,
    last_err: u8[..128],
}

fn lex(l: FeatLexer&) -> i32, FeatSym {
    while l.pos < l.src.len && (l.src[l.pos] == ' ' || l.src[l.pos] == '\t' || l.src[l.pos] == '\n') {
        l.pos += 1;
    }
    if l.pos >= l.src.len {
        return 0, FeatSym.Empty;
    }
    let c = l.src[l.pos];
    if c >= '0' && c <= '9' {
        var v: i64 = 0;
        while l.pos < l.src.len && l.src[l.pos] >= '0' && l.src[l.pos] <= '9' {
            v = v * 10 + (l.src[l.pos] - '0');
            l.pos += 1;
        }
        return NUM, FeatSym.Num { v: v };
    }
    if l.pos + 3 <= l.src.len && l.src[l.pos..l.pos + 3] == "let" {
        l.pos += 3;
        return LET, FeatSym.Empty;
    }
    l.pos += 1;
    if c == ';' {
        return SEMI, FeatSym.Empty;
    }
    return c, FeatSym.Empty;
}

fn error(l: FeatLexer&, msg: const u8[:]) {
    l.err_count += 1;
    l.last_err.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.last_err.append(msg[..n]);
}

fn main() {
    // 1. Right-associative ^, empty opt_init, mid-rule action, comparison
    let src1 = "2 ^ 3 ^ 2; let; let = 10 + 5 * 2; 3 < 7;";
    var l1 = FeatLexer { src: src1, pos: 0, err_count: 0, last_err: "" };
    var c1 = FeatCtx { values: [], mid_events: 0, err_count: 0, last_err: [] };
    let rc1 = feat_parse(l1, c1);
    assert(rc1 == 0 && l1.err_count == 0);
    assert(c1.mid_events == 2);
    assert(c1.values.len == 4);
    assert(c1.values[0] == 512);
    assert(c1.values[1] == 999);
    assert(c1.values[2] == 20);
    assert(c1.values[3] == 1);

    // 2. Error recovery at ';' + custom %error message on nonassoc '<'
    let src2 = "1 + 2; 1 < 2 < 3; 40 + 2;";
    var l2 = FeatLexer { src: src2, pos: 0, err_count: 0, last_err: "" };
    var c2 = FeatCtx { values: [], mid_events: 0, err_count: 0, last_err: [] };
    let rc2 = feat_parse(l2, c2);
    assert(rc2 == 0);
    assert(l2.err_count == 1);
    assert(l2.last_err == "syntax error: chained comparisons are not allowed");
    assert(c2.values.len == 2);
    assert(c2.values[0] == 3);
    assert(c2.values[1] == 42);

    print("features tests passed! values=", c1.values, " recovered=", c2.values, " custom_err=", l2.last_err);
}
