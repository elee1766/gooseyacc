%{
namespace gooseyacc_lua;
import std;

// Complete Lua 5.4 LALR(1) grammar for gooseyacc (Lua 5.4 Reference Manual §9).
//
// Features:
//   - 0 shift/reduce and 0 reduce/reduce conflicts
//   - %scan SIMD whitespace skipping
//   - Full Lua 5.4 lexer: shebang (#!), short/long comments (--[[...]], --[=[...]=]),
//     short/long strings (with \z, \xXX, \u{...}, \ddd, line continuations),
//     decimal & hexadecimal integers and floats (0x1.fp+3), all 22 keywords & 31 operators
//   - Full Lua 5.4 syntax: <const>/<close> local attributes, goto/::label::,
//     integer division (//), bitwise ops (& | ~ << >>), varargs (...),
//     table constructors with ; or , separators, method calls, call-with-string/table
//   - Enforces LHS assignability (var vs functioncall) and standalone call validity

enum PrefixKind {
    Var,   // assignable variable (Name, prefix[exp], prefix.Name)
    Call,  // function call (prefix args, prefix:Name args)
    Paren, // parenthesized expression (exp) — neither var nor call
}

// Variable-mode Lua 5.4 statement AST stored in a contiguous grow-only arena.
// Position-independent (`to_bytes(doc.nodes)` / `from_bytes<LuaStmt..[>..]>`).
enum LuaStmt {
    Empty,
    Call,
    Assign,
    Label,
    Break,
    Goto,
    Do,
    While,
    Repeat,
    If,
    ForNum,
    ForIn,
    FuncDef,
    LocalFunc,
    Local,
    Return,
}

root struct LuaDoc {
    nodes:   LuaStmt..[>..] = [],
    stmts:   i32            = 0,
    sem_err: bool           = false,
    err_msg: u8[..128]      = "",
}

fn lua_fail(d: LuaDoc&, msg: const u8[:]) {
    if !d.sem_err {
        d.sem_err = true;
        d.err_msg.clear();
        let n = if msg.len > 128 { 128 } else { msg.len };
        d.err_msg.append(msg[..n]);
    }
}
%}

%union {
    N { v: i32 },
    Pk { kind: PrefixKind },
}

%scan ws = ' ' | '\t' | '\n' | '\r' | 11 | 12

%token NAME NUM STR
%token KW_AND KW_BREAK KW_DO KW_ELSE KW_ELSEIF KW_END KW_FALSE KW_FOR
%token KW_FUNCTION KW_GOTO KW_IF KW_IN KW_LOCAL KW_NIL KW_NOT KW_OR
%token KW_REPEAT KW_RETURN KW_THEN KW_TRUE KW_UNTIL KW_WHILE
%token IDIV SHL SHR EQ NE LE GE DOTDOT DOTDOTDOT DCOLON

%left KW_OR
%left KW_AND
%left '<' '>' LE GE NE EQ
%left '|'
%left '~'
%left '&'
%left SHL SHR
%right DOTDOT
%left '+' '-'
%left '*' '/' IDIV '%'
%right UNARY
%right '^'

/* Resolve Lua 5.2+ newline-less statement continuation ambiguity:
   `a = f (g)()` always parses as `a = f(g)()` (shift '(' over reducing statement). */
%nonassoc STMT_END
%nonassoc '('

%type <N> chunk block stat_list opt_retstat retstat stat
%type <N> elseif_list opt_else opt_step opt_semi
%type <N> funcname funcname_dots namelist attnamelist attname attrib opt_assign
%type <N> explist opt_explist exp var_rest
%type <N> funcbody parlist tableconstructor fieldlist field fieldsep opt_fieldsep
%type <Pk> prefixexp args

%start chunk

%%

chunk
    : block { $$ = $1; }
    ;

block
    : stat_list opt_retstat { $$ = LuaSym.N { v: $1.v + $2.v }; }
    ;

stat_list
    : /* empty */    { $$ = LuaSym.N { v: 0 }; }
    | stat_list stat { ctx.stmts += 1; $$ = LuaSym.N { v: $1.v + 1 }; }
    ;

opt_retstat
    : /* empty */ { $$ = LuaSym.N { v: 0 }; }
    | retstat     { ctx.stmts += 1; $$ = LuaSym.N { v: 1 }; }
    ;

retstat
    : KW_RETURN opt_explist opt_semi { ctx.nodes.push(LuaStmt.Return); $$ = LuaSym.N { v: 1 }; }
    ;

opt_semi
    : /* empty */ { $$ = LuaSym.N { v: 0 }; }
    | ';'         { $$ = LuaSym.N { v: 1 }; }
    ;

stat
    : ';'
        { ctx.nodes.push(LuaStmt.Empty); $$ = LuaSym.N { v: 1 }; }
    | prefixexp %prec STMT_END
        {
            if $1.kind != PrefixKind.Call { lua_fail(ctx, "syntax error: expression is not a function call statement"); }
            ctx.nodes.push(LuaStmt.Call);
            $$ = LuaSym.N { v: 1 };
        }
    | prefixexp '=' explist %prec STMT_END
        {
            if $1.kind != PrefixKind.Var { lua_fail(ctx, "syntax error: cannot assign to non-variable"); }
            ctx.nodes.push(LuaStmt.Assign);
            $$ = LuaSym.N { v: 1 };
        }
    | prefixexp ',' var_rest '=' explist %prec STMT_END
        {
            if $1.kind != PrefixKind.Var { lua_fail(ctx, "syntax error: cannot assign to non-variable"); }
            ctx.nodes.push(LuaStmt.Assign);
            $$ = LuaSym.N { v: 1 };
        }
    | DCOLON NAME DCOLON
        { ctx.nodes.push(LuaStmt.Label); $$ = LuaSym.N { v: 1 }; }
    | KW_BREAK
        { ctx.nodes.push(LuaStmt.Break); $$ = LuaSym.N { v: 1 }; }
    | KW_GOTO NAME
        { ctx.nodes.push(LuaStmt.Goto); $$ = LuaSym.N { v: 1 }; }
    | KW_DO block KW_END
        { ctx.nodes.push(LuaStmt.Do); $$ = LuaSym.N { v: 1 }; }
    | KW_WHILE exp KW_DO block KW_END
        { ctx.nodes.push(LuaStmt.While); $$ = LuaSym.N { v: 1 }; }
    | KW_REPEAT block KW_UNTIL exp %prec STMT_END
        { ctx.nodes.push(LuaStmt.Repeat); $$ = LuaSym.N { v: 1 }; }
    | KW_IF exp KW_THEN block elseif_list opt_else KW_END
        { ctx.nodes.push(LuaStmt.If); $$ = LuaSym.N { v: 1 }; }
    | KW_FOR NAME '=' exp ',' exp opt_step KW_DO block KW_END
        { ctx.nodes.push(LuaStmt.ForNum); $$ = LuaSym.N { v: 1 }; }
    | KW_FOR namelist KW_IN explist KW_DO block KW_END
        { ctx.nodes.push(LuaStmt.ForIn); $$ = LuaSym.N { v: 1 }; }
    | KW_FUNCTION funcname funcbody
        { ctx.nodes.push(LuaStmt.FuncDef); $$ = LuaSym.N { v: 1 }; }
    | KW_LOCAL KW_FUNCTION NAME funcbody
        { ctx.nodes.push(LuaStmt.LocalFunc); $$ = LuaSym.N { v: 1 }; }
    | KW_LOCAL attnamelist opt_assign %prec STMT_END
        { ctx.nodes.push(LuaStmt.Local); $$ = LuaSym.N { v: 1 }; }
    ;

var_rest
    : prefixexp
        {
            if $1.kind != PrefixKind.Var { lua_fail(ctx, "syntax error: cannot assign to non-variable"); }
            $$ = LuaSym.N { v: 1 };
        }
    | var_rest ',' prefixexp
        {
            if $3.kind != PrefixKind.Var { lua_fail(ctx, "syntax error: cannot assign to non-variable"); }
            $$ = LuaSym.N { v: $1.v + 1 };
        }
    ;

elseif_list
    : /* empty */
        { $$ = LuaSym.N { v: 0 }; }
    | elseif_list KW_ELSEIF exp KW_THEN block
        { $$ = LuaSym.N { v: $1.v + 1 }; }
    ;

opt_else
    : /* empty */   { $$ = LuaSym.N { v: 0 }; }
    | KW_ELSE block { $$ = LuaSym.N { v: 1 }; }
    ;

opt_step
    : /* empty */ { $$ = LuaSym.N { v: 0 }; }
    | ',' exp     { $$ = LuaSym.N { v: 1 }; }
    ;

funcname
    : funcname_dots          { $$ = $1; }
    | funcname_dots ':' NAME { $$ = $1; }
    ;

funcname_dots
    : NAME                   { $$ = LuaSym.N { v: 1 }; }
    | funcname_dots '.' NAME { $$ = LuaSym.N { v: $1.v + 1 }; }
    ;

namelist
    : NAME              { $$ = LuaSym.N { v: 1 }; }
    | namelist ',' NAME { $$ = LuaSym.N { v: $1.v + 1 }; }
    ;

attnamelist
    : attname                 { $$ = LuaSym.N { v: 1 }; }
    | attnamelist ',' attname { $$ = LuaSym.N { v: $1.v + 1 }; }
    ;

attname
    : NAME        { $$ = LuaSym.N { v: 1 }; }
    | NAME attrib { $$ = LuaSym.N { v: 1 }; }
    ;

attrib
    : '<' NAME '>' { $$ = LuaSym.N { v: 1 }; }
    ;

opt_assign
    : /* empty */ %prec STMT_END { $$ = LuaSym.N { v: 0 }; }
    | '=' explist                { $$ = $2; }
    ;

opt_explist
    : /* empty */ %prec STMT_END { $$ = LuaSym.N { v: 0 }; }
    | explist                    { $$ = $1; }
    ;

explist
    : exp             { $$ = LuaSym.N { v: 1 }; }
    | explist ',' exp { $$ = LuaSym.N { v: $1.v + 1 }; }
    ;

exp
    : KW_NIL               { $$ = LuaSym.N { v: 1 }; }
    | KW_FALSE             { $$ = LuaSym.N { v: 1 }; }
    | KW_TRUE              { $$ = LuaSym.N { v: 1 }; }
    | NUM                  { $$ = LuaSym.N { v: 1 }; }
    | STR                  { $$ = LuaSym.N { v: 1 }; }
    | DOTDOTDOT            { $$ = LuaSym.N { v: 1 }; }
    | KW_FUNCTION funcbody { $$ = LuaSym.N { v: 1 }; }
    | prefixexp %prec STMT_END { $$ = LuaSym.N { v: 1 }; }
    | tableconstructor     { $$ = LuaSym.N { v: 1 }; }
    | exp KW_OR exp        { $$ = LuaSym.N { v: 1 }; }
    | exp KW_AND exp       { $$ = LuaSym.N { v: 1 }; }
    | exp '<' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp '>' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp LE exp           { $$ = LuaSym.N { v: 1 }; }
    | exp GE exp           { $$ = LuaSym.N { v: 1 }; }
    | exp NE exp           { $$ = LuaSym.N { v: 1 }; }
    | exp EQ exp           { $$ = LuaSym.N { v: 1 }; }
    | exp '|' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp '~' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp '&' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp SHL exp          { $$ = LuaSym.N { v: 1 }; }
    | exp SHR exp          { $$ = LuaSym.N { v: 1 }; }
    | exp DOTDOT exp       { $$ = LuaSym.N { v: 1 }; }
    | exp '+' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp '-' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp '*' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp '/' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp IDIV exp         { $$ = LuaSym.N { v: 1 }; }
    | exp '%' exp          { $$ = LuaSym.N { v: 1 }; }
    | exp '^' exp          { $$ = LuaSym.N { v: 1 }; }
    | '-' exp %prec UNARY  { $$ = LuaSym.N { v: 1 }; }
    | KW_NOT exp %prec UNARY { $$ = LuaSym.N { v: 1 }; }
    | '#' exp %prec UNARY  { $$ = LuaSym.N { v: 1 }; }
    | '~' exp %prec UNARY  { $$ = LuaSym.N { v: 1 }; }
    ;

prefixexp
    : NAME                    { $$ = LuaSym.Pk { kind: PrefixKind.Var }; }
    | '(' exp ')'             { $$ = LuaSym.Pk { kind: PrefixKind.Paren }; }
    | prefixexp '[' exp ']'   { $$ = LuaSym.Pk { kind: PrefixKind.Var }; }
    | prefixexp '.' NAME      { $$ = LuaSym.Pk { kind: PrefixKind.Var }; }
    | prefixexp args          { $$ = LuaSym.Pk { kind: PrefixKind.Call }; }
    | prefixexp ':' NAME args { $$ = LuaSym.Pk { kind: PrefixKind.Call }; }
    ;

args
    : '(' ')'          { $$ = LuaSym.Pk { kind: PrefixKind.Call }; }
    | '(' explist ')'  { $$ = LuaSym.Pk { kind: PrefixKind.Call }; }
    | tableconstructor { $$ = LuaSym.Pk { kind: PrefixKind.Call }; }
    | STR              { $$ = LuaSym.Pk { kind: PrefixKind.Call }; }
    ;

funcbody
    : '(' ')' block KW_END         { $$ = LuaSym.N { v: 1 }; }
    | '(' parlist ')' block KW_END { $$ = LuaSym.N { v: 1 }; }
    ;

parlist
    : namelist               { $$ = $1; }
    | namelist ',' DOTDOTDOT { $$ = LuaSym.N { v: $1.v + 1 }; }
    | DOTDOTDOT              { $$ = LuaSym.N { v: 1 }; }
    ;

tableconstructor
    : '{' '}'                        { $$ = LuaSym.N { v: 0 }; }
    | '{' fieldlist opt_fieldsep '}' { $$ = $2; }
    ;

fieldlist
    : field                    { $$ = LuaSym.N { v: 1 }; }
    | fieldlist fieldsep field { $$ = LuaSym.N { v: $1.v + 1 }; }
    ;

field
    : '[' exp ']' '=' exp { $$ = LuaSym.N { v: 1 }; }
    | NAME '=' exp        { $$ = LuaSym.N { v: 1 }; }
    | exp                 { $$ = LuaSym.N { v: 1 }; }
    ;

fieldsep
    : ',' { $$ = LuaSym.N { v: 1 }; }
    | ';' { $$ = LuaSym.N { v: 1 }; }
    ;

opt_fieldsep
    : /* empty */ { $$ = LuaSym.N { v: 0 }; }
    | fieldsep    { $$ = $1; }
    ;

%%

fn is_alpha(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

fn is_digit(c: u8) -> bool {
    return c >= '0' && c <= '9';
}

fn is_hex(c: u8) -> bool {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

fn hex_val(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return ((c - 'a') as! i32) + 10; }
    if c >= 'A' && c <= 'F' { return ((c - 'A') as! i32) + 10; }
    return -1;
}

struct LuaLexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[>..],
}

fn lex_err(l: LuaLexer&, msg: const u8[:]) -> i32, LuaSym {
    l.had_err = true;
    l.err_msg = str(msg);
    return '?', LuaSym.Empty;
}

// Check if `src[pos]` starts a long bracket `[=*[` and return eq count (>= 0), or -1.
fn long_bracket_open(src: const u8[:], pos: u32) -> i32 {
    let n = src.len as! u32;
    if pos >= n || src[pos] != '[' { return -1; }
    var p = pos + 1;
    var eqs: i32 = 0;
    while p < n && src[p] == '=' {
        eqs += 1;
        p += 1;
    }
    if p < n && src[p] == '[' {
        return eqs;
    }
    return -1;
}

// Scan long bracket content starting right at opening `[` with `eqs` '=' signs.
// Returns (pos_after_close, ok).
fn scan_long_bracket(src: const u8[:], start: u32, eqs: i32) -> u32, bool {
    let n = src.len as! u32;
    var pos = start + 2 + (eqs as! u32);
    while pos < n {
        if src[pos] == ']' {
            var p = pos + 1;
            var k: i32 = 0;
            while k < eqs && p < n && src[p] == '=' {
                k += 1;
                p += 1;
            }
            if k == eqs && p < n && src[p] == ']' {
                return p + 1, true;
            }
        }
        pos += 1;
    }
    return pos, false;
}

fn scan_short_string(l: LuaLexer&, quote: u8) -> i32, LuaSym {
    let src = l.src;
    let n = src.len as! u32;
    var pos = l.pos + 1;
    while pos < n {
        let c = src[pos];
        if c == quote {
            l.pos = pos + 1;
            return STR, LuaSym.Empty;
        }
        if c == '\n' || c == '\r' {
            l.pos = pos;
            return lex_err(l, "unfinished string");
        }
        if c == '\\' {
            pos += 1;
            if pos >= n {
                l.pos = pos;
                return lex_err(l, "unfinished string escape");
            }
            let e = src[pos];
            if e == 'a' || e == 'b' || e == 'f' || e == 'n' || e == 'r' || e == 't'
               || e == 'v' || e == '\\' || e == '"' || e == '\'' {
                pos += 1;
            } else if e == '\n' || e == '\r' {
                pos += 1;
                if pos < n && (src[pos] == '\n' || src[pos] == '\r') && src[pos] != e {
                    pos += 1;
                }
            } else if e == 'z' {
                pos += 1;
                while pos < n && (src[pos] == ' ' || src[pos] == '\t' || src[pos] == '\n' || src[pos] == '\r' || src[pos] == 11 || src[pos] == 12) {
                    pos += 1;
                }
            } else if e == 'x' {
                if pos + 2 >= n || !is_hex(src[pos + 1]) || !is_hex(src[pos + 2]) {
                    l.pos = pos;
                    return lex_err(l, "invalid \\x escape");
                }
                pos += 3;
            } else if e == 'u' {
                pos += 1;
                if pos >= n || src[pos] != '{' {
                    l.pos = pos;
                    return lex_err(l, "missing '{' in \\u escape");
                }
                pos += 1;
                var digits: i32 = 0;
                var cp: u64 = 0;
                while pos < n && src[pos] != '}' {
                    let hv = hex_val(src[pos]);
                    if hv < 0 {
                        l.pos = pos;
                        return lex_err(l, "invalid hex in \\u escape");
                    }
                    if cp <= 0x7FFFFFFF { cp = (cp << 4) | (hv as u64); }
                    digits += 1;
                    pos += 1;
                }
                if pos >= n || src[pos] != '}' || digits == 0 || cp > 0x7FFFFFFF {
                    l.pos = pos;
                    return lex_err(l, "invalid \\u{} escape");
                }
                pos += 1;
            } else if is_digit(e) {
                var val: i32 = e - '0';
                pos += 1;
                if pos < n && is_digit(src[pos]) {
                    val = val * 10 + (src[pos] - '0');
                    pos += 1;
                    if pos < n && is_digit(src[pos]) {
                        val = val * 10 + (src[pos] - '0');
                        pos += 1;
                    }
                }
                if val > 255 {
                    l.pos = pos;
                    return lex_err(l, "decimal escape too large");
                }
            } else {
                l.pos = pos;
                return lex_err(l, "invalid escape sequence");
            }
        } else {
            pos += 1;
        }
    }
    l.pos = pos;
    return lex_err(l, "unfinished string");
}

fn scan_number(l: LuaLexer&) -> i32, LuaSym {
    let src = l.src;
    let n = src.len as! u32;
    var pos = l.pos;

    // Hexadecimal integer or hex float: 0x... / 0X...
    if src[pos] == '0' && pos + 1 < n && (src[pos + 1] == 'x' || src[pos + 1] == 'X') {
        pos += 2;
        var has_digits = false;
        while pos < n && is_hex(src[pos]) { has_digits = true; pos += 1; }
        if pos < n && src[pos] == '.' {
            pos += 1;
            while pos < n && is_hex(src[pos]) { has_digits = true; pos += 1; }
        }
        if !has_digits {
            l.pos = pos;
            return lex_err(l, "malformed hex number");
        }
        if pos < n && (src[pos] == 'p' || src[pos] == 'P') {
            pos += 1;
            if pos < n && (src[pos] == '+' || src[pos] == '-') { pos += 1; }
            if pos >= n || !is_digit(src[pos]) {
                l.pos = pos;
                return lex_err(l, "malformed hex float exponent");
            }
            while pos < n && is_digit(src[pos]) { pos += 1; }
        }
        if pos < n && (is_alpha(src[pos]) || is_digit(src[pos]) || src[pos] == '.') {
            l.pos = pos;
            return lex_err(l, "malformed hex number suffix");
        }
        l.pos = pos;
        return NUM, LuaSym.Empty;
    }

    // Decimal integer or float
    var has_digits = false;
    while pos < n && is_digit(src[pos]) { has_digits = true; pos += 1; }
    if pos < n && src[pos] == '.' {
        pos += 1;
        while pos < n && is_digit(src[pos]) { has_digits = true; pos += 1; }
    }
    if !has_digits {
        l.pos = pos;
        return lex_err(l, "malformed number");
    }
    if pos < n && (src[pos] == 'e' || src[pos] == 'E') {
        pos += 1;
        if pos < n && (src[pos] == '+' || src[pos] == '-') { pos += 1; }
        if pos >= n || !is_digit(src[pos]) {
            l.pos = pos;
            return lex_err(l, "malformed float exponent");
        }
        while pos < n && is_digit(src[pos]) { pos += 1; }
    }
    if pos < n && (is_alpha(src[pos]) || is_digit(src[pos]) || src[pos] == '.') {
        l.pos = pos;
        return lex_err(l, "malformed number suffix");
    }
    l.pos = pos;
    return NUM, LuaSym.Empty;
}

fn lex(l: LuaLexer&) -> i32, LuaSym {
    let src = l.src;
    let cls = l.cls;
    let n = src.len as! u32;
    var pos = l.pos;

    while pos < n {
        pos = lua_skip_ws(cls, pos);
        if pos >= n { break; }
        // Comments: `--` (either long `--[=[...]=]` or short `--...\n`)
        if src[pos] == '-' && pos + 1 < n && src[pos + 1] == '-' {
            pos += 2;
            let eqs = long_bracket_open(src, pos);
            if eqs >= 0 {
                let end, ok = scan_long_bracket(src, pos, eqs);
                if !ok {
                    l.pos = end;
                    return lex_err(l, "unfinished long comment");
                }
                pos = end;
            } else {
                while pos < n && src[pos] != '\n' && src[pos] != '\r' { pos += 1; }
            }
            continue;
        }
        break;
    }

    l.pos = pos;
    if pos >= n { return 0, LuaSym.Empty; }

    let c = src[pos];

    // Long string `[=[...]=]` vs `[`
    if c == '[' {
        let eqs = long_bracket_open(src, pos);
        if eqs >= 0 {
            let end, ok = scan_long_bracket(src, pos, eqs);
            if !ok {
                l.pos = end;
                return lex_err(l, "unfinished long string");
            }
            l.pos = end;
            return STR, LuaSym.Empty;
        }
        // Invalid `[=` (not followed by `[`)
        if pos + 1 < n && src[pos + 1] == '=' {
            return lex_err(l, "invalid long string delimiter");
        }
        l.pos = pos + 1;
        return '[', LuaSym.Empty;
    }

    if c == '"' || c == '\'' {
        return scan_short_string(l, c);
    }

    if is_digit(c) || (c == '.' && pos + 1 < n && is_digit(src[pos + 1])) {
        return scan_number(l);
    }

    // Identifiers and keywords
    if is_alpha(c) {
        var end = pos + 1;
        while end < n && (is_alpha(src[end]) || is_digit(src[end])) { end += 1; }
        l.pos = end;
        let w = src[pos..end];
        if w == "and" { return KW_AND, LuaSym.Empty; }
        if w == "break" { return KW_BREAK, LuaSym.Empty; }
        if w == "do" { return KW_DO, LuaSym.Empty; }
        if w == "else" { return KW_ELSE, LuaSym.Empty; }
        if w == "elseif" { return KW_ELSEIF, LuaSym.Empty; }
        if w == "end" { return KW_END, LuaSym.Empty; }
        if w == "false" { return KW_FALSE, LuaSym.Empty; }
        if w == "for" { return KW_FOR, LuaSym.Empty; }
        if w == "function" { return KW_FUNCTION, LuaSym.Empty; }
        if w == "goto" { return KW_GOTO, LuaSym.Empty; }
        if w == "if" { return KW_IF, LuaSym.Empty; }
        if w == "in" { return KW_IN, LuaSym.Empty; }
        if w == "local" { return KW_LOCAL, LuaSym.Empty; }
        if w == "nil" { return KW_NIL, LuaSym.Empty; }
        if w == "not" { return KW_NOT, LuaSym.Empty; }
        if w == "or" { return KW_OR, LuaSym.Empty; }
        if w == "repeat" { return KW_REPEAT, LuaSym.Empty; }
        if w == "return" { return KW_RETURN, LuaSym.Empty; }
        if w == "then" { return KW_THEN, LuaSym.Empty; }
        if w == "true" { return KW_TRUE, LuaSym.Empty; }
        if w == "until" { return KW_UNTIL, LuaSym.Empty; }
        if w == "while" { return KW_WHILE, LuaSym.Empty; }
        return NAME, LuaSym.Empty;
    }

    // Multi-char operators
    if c == '.' {
        if pos + 1 < n && src[pos + 1] == '.' {
            if pos + 2 < n && src[pos + 2] == '.' {
                l.pos = pos + 3;
                return DOTDOTDOT, LuaSym.Empty;
            }
            l.pos = pos + 2;
            return DOTDOT, LuaSym.Empty;
        }
        l.pos = pos + 1;
        return '.', LuaSym.Empty;
    }
    if c == '/' {
        if pos + 1 < n && src[pos + 1] == '/' { l.pos = pos + 2; return IDIV, LuaSym.Empty; }
        l.pos = pos + 1;
        return '/', LuaSym.Empty;
    }
    if c == '=' {
        if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return EQ, LuaSym.Empty; }
        l.pos = pos + 1;
        return '=', LuaSym.Empty;
    }
    if c == '~' {
        if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return NE, LuaSym.Empty; }
        l.pos = pos + 1;
        return '~', LuaSym.Empty;
    }
    if c == '<' {
        if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return LE, LuaSym.Empty; }
        if pos + 1 < n && src[pos + 1] == '<' { l.pos = pos + 2; return SHL, LuaSym.Empty; }
        l.pos = pos + 1;
        return '<', LuaSym.Empty;
    }
    if c == '>' {
        if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return GE, LuaSym.Empty; }
        if pos + 1 < n && src[pos + 1] == '>' { l.pos = pos + 2; return SHR, LuaSym.Empty; }
        l.pos = pos + 1;
        return '>', LuaSym.Empty;
    }
    if c == ':' {
        if pos + 1 < n && src[pos + 1] == ':' { l.pos = pos + 2; return DCOLON, LuaSym.Empty; }
        l.pos = pos + 1;
        return ':', LuaSym.Empty;
    }

    // Single-char punctuation & operators
    if c == '+' || c == '-' || c == '*' || c == '%' || c == '^' || c == '#'
       || c == '&' || c == '|' || c == '(' || c == ')' || c == '{' || c == '}'
       || c == ']' || c == ';' || c == ',' {
        l.pos = pos + 1;
        return c, LuaSym.Empty;
    }

    return lex_err(l, "unexpected character");
}

fn error(l: LuaLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg = str(msg);
}

fn parse_lua(src: const u8[:], doc: LuaDoc&) -> bool, u8[>..] {
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    lua_scan_build(src, cls);

    // Lua skips optional UTF-8 BOM and initial `#!...` shebang line
    var start: u32 = 0;
    let n = src.len as! u32;
    if n >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF {
        start = 3;
    }
    if start < n && src[start] == '#' {
        while start < n && src[start] != '\n' { start += 1; }
    }

    doc.nodes.clear();
    doc.stmts = 0;
    doc.sem_err = false;
    doc.err_msg.clear();
    var l = LuaLexer {
        src:     src,
        cls:     cls,
        pos:     start,
        had_err: false,
        err_msg: "",
    };
    let rc = lua_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    if doc.sem_err {
        return false, str(doc.err_msg);
    }
    return true, str("");
}

