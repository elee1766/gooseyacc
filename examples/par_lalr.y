%{
// Stackless LALR(1) parser (`-fixed-stack`) + `%scan` (`simd for` / `par for`):
// proves generated `<p>_parse` runs directly inside Goose `par for` with zero `thread_fn` boilerplate.
import std;
%}

%scan ws = ' ' | '\t' | '\n' | '\r'
%scan digit = '0'..'9'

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
    | expr '+' expr { $$ = PlSym.Num { v: $1.v + $3.v }; }
    | expr '-' expr { $$ = PlSym.Num { v: $1.v - $3.v }; }
    | expr '*' expr { $$ = PlSym.Num { v: $1.v * $3.v }; }
    | expr '/' expr { $$ = PlSym.Num { v: $1.v / $3.v }; }
    | '-' expr %prec UMINUS { $$ = PlSym.Num { v: -$2.v }; }
    | '(' expr ')' { $$ = $2; }
    ;

%%

struct ParCalcLexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[..128],
}

fn lex(l: ParCalcLexer&) -> i32, PlSym {
    let src = l.src;
    let n = src.len as! u32;
    let pos = pl_skip_ws(l.cls, l.pos);
    l.pos = pos;
    if pos >= n { return 0, PlSym.Empty; }
    let c = src[pos];
    if c >= '0' && c <= '9' {
        let end = pl_skip_digit(l.cls, pos + 1);
        var v: i64 = 0;
        var p = pos;
        while p < end {
            v = v * 10 + (src[p] - '0');
            p += 1;
        }
        l.pos = end;
        return NUMBER, PlSym.Num { v: v };
    }
    l.pos = pos + 1;
    return c, PlSym.Empty;
}

fn error(l: ParCalcLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

struct ParCalcCtx {
    result: i64 = 0,
}

fn main() {
    // Build a 1,000-line batch of arithmetic expressions and parse + evaluate ALL in parallel via `par for`!
    var buf:    u8[>..]  = [];
    var starts: u32[>..] = [];
    var ends:   u32[>..] = [];
    for i in 1000 {
        let s = buf.len as! u32;
        format(buf, "(", i + 1, " + 2) * 3 - ", i % 7);
        let e = buf.len as! u32;
        buf.push('\n');
        starts.push(s);
        ends.push(e);
    }

    var cls: u8[>..] = [];
    cls.resize(buf.len, 0);
    pl_scan_build_par(buf, cls);

    let src_ro: const u8[:]  = buf;
    let cls_ro: const u8[:]  = cls;
    let st_ro:  const u32[:] = starts;
    let en_ro:  const u32[:] = ends;

    var results: i64[>..]  = [];
    var ok_arr:  bool[>..] = [];
    results.resize(1000, 0);
    ok_arr.resize(1000, false);

    par for i in 1000 {
        let s = src_ro[st_ro[i]..en_ro[i]];
        let c = cls_ro[st_ro[i]..en_ro[i]];
        var l = ParCalcLexer { src: s, cls: c, pos: 0, had_err: false, err_msg: "" };
        var ctx = ParCalcCtx { .. };
        let rc = pl_parse(l, ctx);
        results[i] = ctx.result;
        ok_arr[i] = rc == 0 && !l.had_err;
    }

    for i in 1000 {
        assert(ok_arr[i] && results[i] == (i + 3) * 3 - (i % 7));
    }
    print("par_lalr (-fixed-stack + par for + %scan) passed! evaluated=1000");
}
