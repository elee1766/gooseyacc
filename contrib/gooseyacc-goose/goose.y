%{
namespace gooseyacc_goose;
import std;

// Complete Goose language LALR(1) grammar + SIMD `%scan` lexer + flat variable-mode AST
// (`GNode..[>..]`) for gooseyacc.
//
// Design:
//   - 0 shift/reduce and 0 reduce/reduce conflicts
//   - `%scan` SIMD whitespace & identifier byte classification
//   - Zero-backtrack 1-pass lexer disambiguation for:
//       * generic `<...>` (`TY_LT`/`TY_GT`, splitting `>>`) vs `<` comparison
//       * function-value `{ params => body }` (`LBRACE_FN`) vs block `{ ... }`
//       * combined `const for` / `const if` / `const assert` tokens
//       * contextual keywords (`root`, `pure`, `coro`, `par`, `reduce`, `from`,
//         `requires`, `ensures`, `yield`, `resume`, `linear`, `distinct`, `upto`,
//         `trusted`, `checkfree`, `abortfree`, `inline`, `deprecated`, `simd`, `extern`)
//   - Position-independent flat variable-mode AST arena (`GNode..[>..]`) with
//     4-byte self-relative links (`const GNode..&<u32>`), check-free AST walker,
//     and `par for` parallel AST walk.

enum GNode {
    Ident      { start: u32, len: u32 },
    Scoped     { ns_start: u32, ns_len: u32, name_start: u32, name_len: u32 },
    IntLit     { start: u32, len: u32 },
    FltLit     { start: u32, len: u32 },
    StrLit     { start: u32, len: u32 },
    BoolLit    { val: bool },
    NullLit,
    SelfLit,
    Wildcard,
    Binary     { op: i32, lhs: const GNode..&<u32>, rhs: const GNode..&<u32> },
    Unary      { op: i32, expr: const GNode..&<u32> },
    Call       { callee: const GNode..&<u32>, args: const GNode..&<u32>?, trailing: const GNode..&<u32>? },
    Index      { obj: const GNode..&<u32>, idx: const GNode..&<u32> },
    Slice      { obj: const GNode..&<u32>, lo: const GNode..&<u32>?, hi: const GNode..&<u32>? },
    Field      { obj: const GNode..&<u32>, name_start: u32, name_len: u32 },
    Cast       { expr: const GNode..&<u32>, ty: const GNode..&<u32>, unchecked: bool },
    StructLit  { name: const GNode..&<u32>, inits: const GNode..&<u32>? },
    ArrayLit   { elems: const GNode..&<u32>? },
    FnVal      { params: const GNode..&<u32>?, body: const GNode..&<u32>? },
    Block      { stmts: const GNode..&<u32>? },
    IfExpr     { cond: const GNode..&<u32>, then_b: const GNode..&<u32>, else_b: const GNode..&<u32>? },
    WhileExpr  { cond: const GNode..&<u32>, body: const GNode..&<u32> },
    LoopExpr   { body: const GNode..&<u32> },
    ForExpr    { iter: const GNode..&<u32>, body: const GNode..&<u32>, flags: u8 },
    MatchExpr  { val: const GNode..&<u32>, arms: const GNode..&<u32>? },
    MatchArm   { pat: const GNode..&<u32>, body: const GNode..&<u32> },
    GuardStmt  { cond: const GNode..&<u32>, alt: const GNode..&<u32>? },
    DeferStmt  { body: const GNode..&<u32> },
    AssignStmt { op: i32, lhs: const GNode..&<u32>, rhs: const GNode..&<u32> },
    IncDecStmt { op: i32, expr: const GNode..&<u32> },
    ReturnStmt { val: const GNode..&<u32>?, target: const GNode..&<u32>? },
    BreakStmt  { val: const GNode..&<u32>? },
    ContinueStmt,
    YieldStmt  { val: const GNode..&<u32>? },
    ConstFor   { body: const GNode..&<u32> },
    ConstIf    { cond: const GNode..&<u32>, then_b: const GNode..&<u32>, else_b: const GNode..&<u32>? },
    ConstAssert{ cond: const GNode..&<u32> },
    TypeNode   { kind: u8, inner: const GNode..&<u32>?, extra: const GNode..&<u32>? },
    VarDecl    { names: const GNode..&<u32>, ty: const GNode..&<u32>?, init: const GNode..&<u32>? },
    FnDecl     { name: const GNode..&<u32>, params: const GNode..&<u32>?, ret: const GNode..&<u32>?, body: const GNode..&<u32>? },
    StructDecl { name: const GNode..&<u32>, fields: const GNode..&<u32>?, is_root: bool },
    EnumDecl   { name: const GNode..&<u32>, variants: const GNode..&<u32>? },
    TypeAlias  { name: const GNode..&<u32>, ty: const GNode..&<u32> },
    ImportDecl { path: const GNode..&<u32> },
    NsDecl     { name: const GNode..&<u32> },
    ExternBlk  { members: const GNode..&<u32>? },
    List       { item: const GNode..&<u32>, next: const GNode..&<u32>? },
}

root struct GooseAst {
    nodes: GNode..[>..]       = [],
    roots: const GNode..&[>..] = [],
    decls: i32                = 0,
}

fn goose_reset(ctx: GooseAst&) {
    ctx.nodes.clear();
    ctx.roots.clear();
    ctx.decls = 0;
}

checkfree inline fn walk_opt(n: const GNode..?) -> u64 {
    guard n else { return 0; }
    return walk_goose(n);
}

checkfree recursive fn walk_goose(n: const GNode..&) -> u64 {
    match n {
        Ident &x       => 1 + (x.len as u64) * 3,
        Scoped &x      => 2 + (x.ns_len as u64) * 5 + (x.name_len as u64) * 7,
        IntLit &x      => 3 + (x.len as u64) * 11,
        FltLit &x      => 4 + (x.len as u64) * 13,
        StrLit &x      => 5 + (x.len as u64) * 17,
        BoolLit &x     => if x.val { 6 } else { 7 },
        NullLit        => 8,
        SelfLit        => 9,
        Wildcard       => 10,
        Binary &x      => 11 + (x.op as u64) + walk_goose(x.lhs) * 3 + walk_goose(x.rhs) * 5,
        Unary &x       => 12 + (x.op as u64) + walk_goose(x.expr) * 3,
        Call &x        => 13 + walk_goose(x.callee) * 3 + walk_opt(x.args) * 5 + walk_opt(x.trailing) * 7,
        Index &x       => 14 + walk_goose(x.obj) * 3 + walk_goose(x.idx) * 5,
        Slice &x       => 15 + walk_goose(x.obj) * 3 + walk_opt(x.lo) * 5 + walk_opt(x.hi) * 7,
        Field &x       => 16 + walk_goose(x.obj) * 3 + (x.name_len as u64) * 5,
        Cast &x        => 17 + walk_goose(x.expr) * 3 + walk_goose(x.ty) * 5,
        StructLit &x   => 18 + walk_goose(x.name) * 3 + walk_opt(x.inits) * 5,
        ArrayLit &x    => 19 + walk_opt(x.elems) * 3,
        FnVal &x       => 20 + walk_opt(x.params) * 3 + walk_opt(x.body) * 5,
        Block &x       => 21 + walk_opt(x.stmts) * 3,
        IfExpr &x      => 22 + walk_goose(x.cond) * 3 + walk_goose(x.then_b) * 5 + walk_opt(x.else_b) * 7,
        WhileExpr &x   => 23 + walk_goose(x.cond) * 3 + walk_goose(x.body) * 5,
        LoopExpr &x    => 24 + walk_goose(x.body) * 3,
        ForExpr &x     => 25 + (x.flags as u64) + walk_goose(x.iter) * 3 + walk_goose(x.body) * 5,
        MatchExpr &x   => 26 + walk_goose(x.val) * 3 + walk_opt(x.arms) * 5,
        MatchArm &x    => 27 + walk_goose(x.pat) * 3 + walk_goose(x.body) * 5,
        GuardStmt &x   => 28 + walk_goose(x.cond) * 3 + walk_opt(x.alt) * 5,
        DeferStmt &x   => 29 + walk_goose(x.body) * 3,
        AssignStmt &x  => 30 + (x.op as u64) + walk_goose(x.lhs) * 3 + walk_goose(x.rhs) * 5,
        IncDecStmt &x  => 31 + (x.op as u64) + walk_goose(x.expr) * 3,
        ReturnStmt &x  => 32 + walk_opt(x.val) * 3 + walk_opt(x.target) * 5,
        BreakStmt &x   => 33 + walk_opt(x.val) * 3,
        ContinueStmt   => 34,
        YieldStmt &x   => 35 + walk_opt(x.val) * 3,
        ConstFor &x    => 36 + walk_goose(x.body) * 3,
        ConstIf &x     => 37 + walk_goose(x.cond) * 3 + walk_goose(x.then_b) * 5 + walk_opt(x.else_b) * 7,
        ConstAssert &x => 38 + walk_goose(x.cond) * 3,
        TypeNode &x    => 39 + (x.kind as u64) + walk_opt(x.inner) * 3 + walk_opt(x.extra) * 5,
        VarDecl &x     => 40 + walk_goose(x.names) * 3 + walk_opt(x.ty) * 5 + walk_opt(x.init) * 7,
        FnDecl &x      => 41 + walk_goose(x.name) * 3 + walk_opt(x.params) * 5 + walk_opt(x.ret) * 7 + walk_opt(x.body) * 11,
        StructDecl &x  => 42 + walk_goose(x.name) * 3 + walk_opt(x.fields) * 5,
        EnumDecl &x    => 43 + walk_goose(x.name) * 3 + walk_opt(x.variants) * 5,
        TypeAlias &x   => 44 + walk_goose(x.name) * 3 + walk_goose(x.ty) * 5,
        ImportDecl &x  => 45 + walk_goose(x.path) * 3,
        NsDecl &x      => 46 + walk_goose(x.name) * 3,
        ExternBlk &x   => 47 + walk_opt(x.members) * 3,
        List &x        => 48 + walk_goose(x.item) * 3 + walk_opt(x.next) * 5,
    }
}

fn par_walk_goose(roots: const (const GNode..&)[:], out: distinct u64[:]) {
    assert(out.len == roots.len);
    par for i in roots.len {
        out[i] = walk_goose(roots[i]);
    }
}
%}

%scan ws = ' ' | '\t' | '\n' | '\r'
%scan ident_cont = 'a'..'z' | 'A'..'Z' | '0'..'9' | '_'
%scan nl = '\n' | '\r'

%union {
    Span    { start: u32, len: u32 },
    Op      { op: i32 },
    Node    { r: GNode..& },
    OptNode { r: GNode..&? },
}

%init { if false { gs_vals.push(GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }); } }

// Literals & Identifiers
%token <Span> IDENT INTLIT FLTLIT STRLIT

// Multi-char & special punctuation
%token COLONCOLON DOTDOT DOTASSIGN DOTEQ DOTNEQ
%token PLUSEQ MINUSEQ MULEQ DIVEQ MODEQ ANDEQ OREQ XOREQ SHLEQ SHREQ
%token INC DEC EQ NEQ LTEQ GTEQ SHL SHR ANDAND OROR ARROW FATARROW
%token TY_LT TY_GT LBRACE_FN

// Reserved keywords
%token KW_IMPORT KW_NAMESPACE KW_STRUCT KW_ENUM KW_TYPE KW_FN KW_THREADFN
%token KW_EXPORT KW_SIMD KW_RECURSIVE KW_LET KW_VAR KW_EXTERN KW_CONST
%token KW_PAD KW_REUSABLE KW_IF KW_ELSE KW_WHILE KW_FOR KW_IN KW_LOOP
%token KW_BLOCK KW_GUARD KW_MATCH KW_DEFER KW_RETURN KW_BREAK KW_CONTINUE
%token KW_AS KW_TRUE KW_FALSE KW_NULL KW_SELF
%token KW_TBOOL KW_TVARINT KW_TI8 KW_TI16 KW_TI32 KW_TI64
%token KW_TU8 KW_TU16 KW_TU32 KW_TU64 KW_TF32 KW_TF64

// Contextual & combined keywords (disambiguated by lexer 1-token lookahead)
%token KW_ROOT KW_PURE KW_CORO KW_PAR KW_REDUCE KW_FROM
%token KW_FN_MOD KW_DEPRECATED KW_DISTINCT KW_LINEAR KW_UPTO
%token KW_YIELD_SIG KW_RESUME_SIG KW_REQUIRES KW_ENSURES KW_YIELD
%token KW_CONST_FOR KW_CONST_IF KW_CONST_ASSERT KW_EXTERN_BLK KW_SIMD_FOR

// Nonterminals
%type <Node>    top_item ns_decl import_decl import_path qual_name
%type <Node>    struct_decl enum_decl type_alias fn_decl extern_block var_decl
%type <Node>    field_list field_items field_decl enum_variant variant_items extern_member
%type <Node>    params param_items param_item ret_item
%type <Node>    ty ty_no_index postfix_ty index_ty storage_name
%type <Node>    block stmt stmt_no_semi block_expr
%type <Node>    expr expr_ns non_jump_expr val_expr val_expr_ns val_expr_stmt postfix_expr postfix_expr_ns postfix_no_trail
%type <Node>    primary_expr primary_expr_ns trailing_call
%type <Node>    fn_val fn_val_param fn_val_params
%type <Node>    if_expr while_expr loop_expr for_expr match_expr match_arm_item match_arm arm_items
%type <Node>    guard_stmt defer_stmt assign_stmt inc_stmt jump_expr yield_expr
%type <Node>    const_for_stmt const_if_stmt const_if_tail const_assert_stmt
%type <Node>    init_list init_items init_item const_for_init const_if_init const_if_init_tail
%type <Node>    const_for_arms const_if_arms const_if_arms_tail
%type <Node>    pattern pat_list pat_elem pat_bound
%type <Node>    slice_bound array_lit_body
%type <Node>    ty_arg_list ty_param_list ty_param
%type <Node>    expr_list non_jump_expr_list val_expr_list qual_name_list ret_list
%type <OptNode> opt_top_items opt_stmts opt_fields opt_variants opt_extern_members
%type <OptNode> opt_params opt_args opt_ty_args opt_inits opt_arms opt_ty_list
%type <OptNode> opt_var_ty opt_var_init opt_else opt_slice_bound opt_ret_spec
%type <OptNode> opt_fn_body opt_block_body
%type <Op>      assign_op

// Precedence declarations (flat binary ops -> ZERO unit reductions; resolves dangling else,
// greedy `as ty`, empty jump vs `{`, and call vs trailing block cleanly!)
%nonassoc LOWER_ELSE
%nonassoc KW_ELSE
%nonassoc JUMP_EMPTY
%nonassoc CALL_NO_BLOCK
%nonassoc TY_DONE
%nonassoc KW_IN
%left ','
%nonassoc KW_FROM
%left OROR
%left ANDAND
%left EQ NEQ DOTEQ DOTNEQ
%left '<' '>' LTEQ GTEQ
%left '|'
%left '^'
%left '&'
%left SHL SHR
%left '+' '-'
%left '*' '/' '%'
%right UNARY_PREC
%left KW_AS
%left '[' '?' DOTDOT '.' TY_LT '(' '{' LBRACE_FN

%start file

%%

file:
      opt_top_items
        {
            let r = $1.r;
            if r { ctx.roots.push(r); }
        }
    ;

opt_top_items:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | opt_top_items top_item
        {
            ctx.decls += 1;
            $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r }) };
        }
    ;

top_item:
      ns_decl      { $$ = $1; }
    | import_decl  { $$ = $1; }
    | struct_decl  { $$ = $1; }
    | enum_decl    { $$ = $1; }
    | type_alias   { $$ = $1; }
    | fn_decl      { $$ = $1; }
    | extern_block { $$ = $1; }
    | var_decl     { $$ = $1; }
    | ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    ;

ns_decl:
      KW_NAMESPACE IDENT ';'
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.NsDecl { name: id }) };
        }
    | KW_NAMESPACE IDENT '=' IDENT ';'
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.NsDecl { name: id }) };
        }
    ;

import_decl:
      KW_IMPORT import_path ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $2.r }) }; }
    | KW_IMPORT '.' import_path ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $3.r }) }; }
    | KW_IMPORT import_path KW_FROM STRLIT ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $2.r }) }; }
    | KW_IMPORT '.' import_path KW_FROM STRLIT ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $3.r }) }; }
    ;

import_path:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }) }; }
    | import_path '.' IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: id, next: $1.r }) };
        }
    ;

qual_name:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }) }; }
    | IDENT COLONCOLON IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Scoped { ns_start: $1.start, ns_len: $1.len, name_start: $3.start, name_len: $3.len }) }; }
    | COLONCOLON IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Scoped { ns_start: 0, ns_len: 0, name_start: $2.start, name_len: $2.len }) }; }
    ;

qual_name_list:
      qual_name
        { $$ = $1; }
    | qual_name_list ',' qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

// --- Declarations ---

struct_decl:
      KW_STRUCT qual_name opt_ty_params field_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructDecl { name: $2.r, fields: $4.r, is_root: false }) }; }
    | KW_ROOT KW_STRUCT qual_name opt_ty_params field_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructDecl { name: $3.r, fields: $5.r, is_root: true }) }; }
    ;

field_list:
      '{' opt_fields '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $2.r }) }; }
    ;

opt_fields:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | field_items
        { $$ = GsSym.OptNode { r: $1.r }; }
    | field_items ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

field_items:
      field_decl
        { $$ = $1; }
    | field_items ',' field_decl
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

field_decl:
      IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: id, ty: $3.r, init: null }) };
        }
    | IDENT ':' ty '=' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: id, ty: $3.r, init: $5.r }) };
        }
    | KW_LET IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: id, ty: $4.r, init: null }) };
        }
    | KW_LET IDENT ':' ty '=' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: id, ty: $4.r, init: $6.r }) };
        }
    | KW_CONST IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: id, ty: $4.r, init: null }) };
        }
    | KW_CONST IDENT ':' ty '=' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: id, ty: $4.r, init: $6.r }) };
        }
    | KW_PAD
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    | KW_PAD INTLIT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IntLit { start: $2.start, len: $2.len }) }; }
    ;

enum_decl:
      KW_ENUM qual_name opt_ty_params '{' opt_variants '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.EnumDecl { name: $2.r, variants: $5.r }) }; }
    ;

opt_variants:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | variant_items
        { $$ = GsSym.OptNode { r: $1.r }; }
    | variant_items ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

variant_items:
      enum_variant
        { $$ = $1; }
    | variant_items ',' enum_variant
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

enum_variant:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }) }; }
    | IDENT field_list
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructDecl { name: id, fields: $2.r, is_root: false }) };
        }
    ;

type_alias:
      KW_TYPE qual_name '=' ty ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeAlias { name: $2.r, ty: $4.r }) }; }
    ;

opt_ty_params:
      /* empty */
    | TY_LT ty_param_list TY_GT
    | TY_LT ty_param_list ',' TY_GT
    ;

ty_param_list:
      ty_param
        { $$ = $1; }
    | ty_param_list ',' ty_param
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

ty_param:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }) }; }
    | IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 1, inner: id, extra: $3.r }) };
        }
    | KW_TI64 IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len }) }; }
    ;

fn_mods:
      fn_mod
    | fn_mods fn_mod
    ;

fn_mod:
      KW_FN_MOD
    | KW_SIMD
    | KW_RECURSIVE
    | KW_CORO
    | KW_PURE
    | KW_DEPRECATED
    | KW_DEPRECATED STRLIT
    | KW_EXPORT
    | KW_EXPORT STRLIT
    | KW_EXTERN
    | KW_EXTERN STRLIT
    ;

fn_kw:
      KW_FN
    | KW_THREADFN
    ;

fn_decl:
      fn_kw qual_name opt_ty_params params opt_ret_spec opt_coro_clauses opt_contract_clauses opt_fn_body
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl { name: $2.r, params: $4.r, ret: $5.r, body: $8.r }) }; }
    | fn_mods fn_kw qual_name opt_ty_params params opt_ret_spec opt_coro_clauses opt_contract_clauses opt_fn_body
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl { name: $3.r, params: $5.r, ret: $6.r, body: $9.r }) }; }
    ;

opt_ret_spec:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | ARROW ret_list
        { $$ = GsSym.OptNode { r: $2.r }; }
    ;

ret_list:
      ret_item
        { $$ = $1; }
    | ret_list ',' ret_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

ret_item:
      ty
        { $$ = $1; }
    | IDENT ':' ty
        { $$ = $3; }
    ;

opt_coro_clauses:
      /* empty */
    | KW_YIELD_SIG ty
    | KW_RESUME_SIG ty
    | KW_YIELD_SIG ty KW_RESUME_SIG ty
    ;

opt_contract_clauses:
      /* empty */
    | opt_contract_clauses KW_REQUIRES expr_ns
    | opt_contract_clauses KW_ENSURES expr_ns
    ;

opt_fn_body:
      block
        { $$ = GsSym.OptNode { r: $1.r }; }
    | ';'
        { $$ = GsSym.OptNode { r: null }; }
    | '=' STRLIT ';'
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.StrLit { start: $2.start, len: $2.len }) }; }
    ;

extern_block:
      KW_EXTERN_BLK STRLIT '{' opt_extern_members '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ExternBlk { members: $4.r }) }; }
    ;

opt_extern_members:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | opt_extern_members extern_member
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r }) }; }
    ;

extern_member:
      KW_FN qual_name opt_ty_params params opt_ret_spec opt_extern_sym ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl { name: $2.r, params: $4.r, ret: $5.r, body: null }) }; }
    | KW_PURE KW_FN qual_name opt_ty_params params opt_ret_spec opt_extern_sym ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl { name: $3.r, params: $5.r, ret: $6.r, body: null }) }; }
    ;

opt_extern_sym:
      /* empty */
    | '=' STRLIT
    ;

params:
      '(' opt_params ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $2.r }) }; }
    ;

opt_params:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | param_items
        { $$ = GsSym.OptNode { r: $1.r }; }
    | param_items ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

param_items:
      param_item
        { $$ = $1; }
    | param_items ',' param_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

param_item:
      IDENT opt_param_ty opt_param_def
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }) }; }
    | KW_VAR IDENT opt_param_ty opt_param_def
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len }) }; }
    ;

opt_param_ty:
      /* empty */
    | ':' ty
    | ':' KW_DISTINCT ty
    ;

opt_param_def:
      /* empty */
    | '=' expr
    ;

var_decl:
      opt_reusable var_kw qual_name_list opt_var_ty opt_var_init ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: $3.r, ty: $4.r, init: $5.r }) }; }
    ;

opt_reusable:
      /* empty */
    | KW_REUSABLE
    | KW_REUSABLE '[' ']'
    ;

var_kw:
      KW_LET
    | KW_VAR
    | KW_REDUCE KW_VAR
    | KW_CONST
    ;

opt_var_ty:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | ':' ty
        { $$ = GsSym.OptNode { r: $2.r }; }
    ;

opt_var_init:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | '=' expr_list
        { $$ = GsSym.OptNode { r: $2.r }; }
    | DOTASSIGN expr_list
        { $$ = GsSym.OptNode { r: $2.r }; }
    ;

// --- Types ---

ty:
      ty_no_index
        { $$ = $1; }
    | index_ty
        { $$ = $1; }
    ;

ty_no_index:
      postfix_ty %prec TY_DONE
        { $$ = $1; }
    | KW_CONST postfix_ty %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 2, inner: $2.r, extra: null }) }; }
    | KW_LINEAR postfix_ty %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 3, inner: $2.r, extra: null }) }; }
    | KW_LINEAR KW_CONST postfix_ty %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 4, inner: $3.r, extra: null }) }; }
    ;

prim_ty:
      KW_TBOOL | KW_TVARINT
    | KW_TI8 | KW_TI16 | KW_TI32 | KW_TI64
    | KW_TF32 | KW_TF64
    ;

unsigned_ty:
      KW_TU8 | KW_TU16 | KW_TU32 | KW_TU64
    ;

width_ty:
      unsigned_ty | KW_TVARINT
    ;

postfix_ty:
      prim_ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 10, inner: null, extra: null }) }; }
    | unsigned_ty %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 10, inner: null, extra: null }) }; }
    | qual_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 11, inner: $1.r, extra: null }) }; }
    | qual_name TY_LT ty_arg_list TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 12, inner: $1.r, extra: $3.r }) }; }
    | qual_name TY_LT ty_arg_list ',' TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 12, inner: $1.r, extra: $3.r }) }; }
    | KW_FN %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 13, inner: null, extra: null }) }; }
    | KW_FN '(' opt_ty_list ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 14, inner: $3.r, extra: null }) }; }
    | KW_FN '(' opt_ty_list ')' ARROW ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 15, inner: $3.r, extra: $6.r }) }; }
    | '(' ty ')'
        { $$ = $2; }
    | '(' ty ',' ty_arg_list ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 16, inner: $2.r, extra: $4.r }) }; }
    | '(' ty ',' ty_arg_list ',' ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 16, inner: $2.r, extra: $4.r }) }; }
    | postfix_ty '[' ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 20, inner: $1.r, extra: null }) }; }
    | postfix_ty '[' ':' ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 21, inner: $1.r, extra: null }) }; }
    | postfix_ty '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 22, inner: $1.r, extra: $3.r }) }; }
    | postfix_ty '[' width_ty ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 23, inner: $1.r, extra: null }) }; }
    | postfix_ty '[' DOTDOT ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 24, inner: $1.r, extra: null }) }; }
    | postfix_ty '[' DOTDOT expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 25, inner: $1.r, extra: $4.r }) }; }
    | postfix_ty '[' '>' DOTDOT ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 26, inner: $1.r, extra: null }) }; }
    | postfix_ty '[' '>' DOTDOT '<' ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 27, inner: $1.r, extra: null }) }; }
    | postfix_ty '&' %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 28, inner: $1.r, extra: null }) }; }
    | postfix_ty '&' TY_LT width_ty TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 29, inner: $1.r, extra: null }) }; }
    | postfix_ty '&' TY_LT width_ty KW_IN storage_name TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 30, inner: $1.r, extra: $6.r }) }; }
    | postfix_ty '?'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 31, inner: $1.r, extra: null }) }; }
    | postfix_ty DOTDOT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 32, inner: $1.r, extra: null }) }; }
    | postfix_ty '.' IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 33, inner: $1.r, extra: id }) };
        }
    ;

index_ty:
      unsigned_ty KW_IN storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 40, inner: $3.r, extra: null }) }; }
    | unsigned_ty KW_IN '?' storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 41, inner: $4.r, extra: null }) }; }
    | unsigned_ty KW_UPTO storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 42, inner: $3.r, extra: null }) }; }
    | KW_CONST unsigned_ty KW_IN storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 43, inner: $4.r, extra: null }) }; }
    | KW_CONST unsigned_ty KW_IN '?' storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 44, inner: $5.r, extra: null }) }; }
    | KW_CONST unsigned_ty KW_UPTO storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 45, inner: $4.r, extra: null }) }; }
    ;

storage_name:
      qual_name
        { $$ = $1; }
    | storage_name '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len }) }; }
    ;

ty_arg_list:
      ty
        { $$ = $1; }
    | ty_arg_list ',' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

opt_ty_list:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | ty_arg_list
        { $$ = GsSym.OptNode { r: $1.r }; }
    | ty_arg_list ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

// --- Blocks & Statements ---

block:
      '{' opt_block_body '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $2.r }) }; }
    ;

opt_block_body:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | opt_stmts
        { $$ = $1; }
    | opt_stmts val_expr_stmt
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r }) }; }
    | opt_stmts yield_expr
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r }) }; }
    | opt_stmts jump_expr
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r }) }; }
    | val_expr_stmt
        { $$ = GsSym.OptNode { r: $1.r }; }
    | yield_expr
        { $$ = GsSym.OptNode { r: $1.r }; }
    | jump_expr
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

opt_stmts:
      stmt
        { $$ = GsSym.OptNode { r: $1.r }; }
    | opt_stmts stmt
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r }) }; }
    ;

stmt:
      var_decl          { $$ = $1; }
    | fn_decl           { $$ = $1; }
    | const_for_stmt    { $$ = $1; }
    | const_if_stmt     { $$ = $1; }
    | const_assert_stmt { $$ = $1; }
    | guard_stmt        { $$ = $1; }
    | defer_stmt        { $$ = $1; }
    | assign_stmt       { $$ = $1; }
    | inc_stmt          { $$ = $1; }
    | val_expr_stmt ';' { $$ = $1; }
    | yield_expr ';'    { $$ = $1; }
    | jump_expr ';'     { $$ = $1; }
    | stmt_no_semi      { $$ = $1; }
    | ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    ;

stmt_no_semi:
      block_expr    { $$ = $1; }
    | trailing_call { $$ = $1; }
    ;

assign_op:
      '='       { $$ = GsSym.Op { op: 1 }; }
    | DOTASSIGN { $$ = GsSym.Op { op: 2 }; }
    | PLUSEQ    { $$ = GsSym.Op { op: 3 }; }
    | MINUSEQ   { $$ = GsSym.Op { op: 4 }; }
    | MULEQ     { $$ = GsSym.Op { op: 5 }; }
    | DIVEQ     { $$ = GsSym.Op { op: 6 }; }
    | MODEQ     { $$ = GsSym.Op { op: 7 }; }
    | ANDEQ     { $$ = GsSym.Op { op: 8 }; }
    | OREQ      { $$ = GsSym.Op { op: 9 }; }
    | XOREQ     { $$ = GsSym.Op { op: 10 }; }
    | SHLEQ     { $$ = GsSym.Op { op: 11 }; }
    | SHREQ     { $$ = GsSym.Op { op: 12 }; }
    ;

assign_stmt:
      val_expr_list assign_op expr ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.AssignStmt { op: $2.op, lhs: $1.r, rhs: $3.r }) }; }
    ;

val_expr_list:
      val_expr_stmt
        { $$ = $1; }
    | val_expr_list ',' val_expr_stmt
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

inc_stmt:
      val_expr_stmt INC ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IncDecStmt { op: 1, expr: $1.r }) }; }
    | val_expr_stmt DEC ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IncDecStmt { op: 2, expr: $1.r }) }; }
    ;

guard_stmt:
      KW_GUARD expr_ns ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.GuardStmt { cond: $2.r, alt: null }) }; }
    | KW_GUARD expr_ns KW_ELSE block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.GuardStmt { cond: $2.r, alt: $4.r }) }; }
    ;

defer_stmt:
      KW_DEFER assign_stmt
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r }) }; }
    | KW_DEFER inc_stmt
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r }) }; }
    | KW_DEFER val_expr_stmt ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r }) }; }
    | KW_DEFER yield_expr ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r }) }; }
    | KW_DEFER jump_expr ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r }) }; }
    | KW_DEFER stmt_no_semi
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r }) }; }
    ;

// --- Compile-time const for / const if / const assert ---

const_for_head:
      KW_CONST_FOR TY_LT ident_list TY_GT KW_IN IDENT TY_LT opt_ty_list TY_GT
    | KW_CONST_FOR TY_LT ident_list ',' TY_GT KW_IN IDENT TY_LT opt_ty_list TY_GT
    | KW_CONST_FOR TY_LT ident_list TY_GT KW_IN '[' opt_args ']'
    | KW_CONST_FOR TY_LT ident_list ',' TY_GT KW_IN '[' opt_args ']'
    ;

ident_list:
      IDENT
    | ident_list ',' IDENT
    ;

const_for_stmt:
      const_for_head block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstFor { body: $2.r }) }; }
    ;

const_if_stmt:
      KW_CONST_IF expr_ns block const_if_tail
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $2.r, then_b: $3.r, else_b: $4.r }) }; }
    ;

const_if_tail:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    | KW_ELSE block
        { $$ = $2; }
    | KW_ELSE KW_CONST_IF expr_ns block const_if_tail
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $3.r, then_b: $4.r, else_b: $5.r }) }; }
    ;

const_assert_stmt:
      KW_CONST_ASSERT expr ',' STRLIT ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstAssert { cond: $2.r }) }; }
    ;

// --- Expressions (full `expr` and no-struct-literal `expr_ns`) ---

non_jump_expr:
      val_expr      { $$ = $1; }
    | block_expr    { $$ = $1; }
    | yield_expr    { $$ = $1; }
    ;

expr:
      non_jump_expr { $$ = $1; }
    | jump_expr     { $$ = $1; }
    ;

expr_ns:
      val_expr_ns   { $$ = $1; }
    | block_expr    { $$ = $1; }
    | KW_YIELD val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: $2.r }) }; }
    ;

block_expr:
      if_expr       { $$ = $1; }
    | match_expr    { $$ = $1; }
    | while_expr    { $$ = $1; }
    | loop_expr     { $$ = $1; }
    | for_expr      { $$ = $1; }
    | KW_BLOCK block { $$ = $2; }
    | block         { $$ = $1; }
    ;

yield_expr:
      KW_YIELD %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null }) }; }
    | KW_YIELD non_jump_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: $2.r }) }; }
    | KW_YIELD KW_AS IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null }) }; }
    | KW_YIELD KW_AS '(' ident_list ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null }) }; }
    | KW_YIELD KW_AS '(' ident_list ',' ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null }) }; }
    ;

jump_expr:
      KW_RETURN %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: null, target: null }) }; }
    | KW_RETURN KW_FROM qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: null, target: $3.r }) }; }
    | KW_RETURN non_jump_expr_list %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: $2.r, target: null }) }; }
    | KW_RETURN non_jump_expr_list KW_FROM qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: $2.r, target: $4.r }) }; }
    | KW_BREAK %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BreakStmt { val: null }) }; }
    | KW_BREAK expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BreakStmt { val: $2.r }) }; }
    | KW_CONTINUE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ContinueStmt) }; }
    ;

non_jump_expr_list:
      non_jump_expr
        { $$ = $1; }
    | non_jump_expr_list ',' non_jump_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

// Flat precedence-climbing binary expressions (ZERO unit reductions!)
val_expr:
      postfix_expr { $$ = $1; }
    | '-' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r }) }; }
    | '!' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 2, expr: $2.r }) }; }
    | '~' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 3, expr: $2.r }) }; }
    | '&' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 4, expr: $2.r }) }; }
    | val_expr OROR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 1, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr ANDAND val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 2, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr EQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 3, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr NEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 4, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr DOTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 5, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr DOTNEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 6, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '<' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 7, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '>' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 8, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr LTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 9, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr GTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 10, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '|' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 11, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '^' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 12, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '&' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 13, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr SHL val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 14, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr SHR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 15, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '+' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 16, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '-' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 17, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '*' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 18, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '/' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 19, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '%' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 20, lhs: $1.r, rhs: $3.r }) }; }
    ;

val_expr_ns:
      postfix_expr_ns { $$ = $1; }
    | '-' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r }) }; }
    | '!' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 2, expr: $2.r }) }; }
    | '~' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 3, expr: $2.r }) }; }
    | '&' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 4, expr: $2.r }) }; }
    | val_expr_ns OROR val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 1, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns ANDAND val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 2, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns EQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 3, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns NEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 4, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns DOTEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 5, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns DOTNEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 6, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '<' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 7, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '>' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 8, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns LTEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 9, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns GTEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 10, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '|' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 11, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '^' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 12, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '&' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 13, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns SHL val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 14, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns SHR val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 15, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '+' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 16, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '-' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 17, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '*' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 18, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '/' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 19, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_ns '%' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 20, lhs: $1.r, rhs: $3.r }) }; }
    ;

val_expr_stmt:
      postfix_no_trail { $$ = $1; }
    | '-' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r }) }; }
    | '!' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 2, expr: $2.r }) }; }
    | '~' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 3, expr: $2.r }) }; }
    | '&' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 4, expr: $2.r }) }; }
    | val_expr_stmt OROR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 1, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt ANDAND val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 2, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt EQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 3, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt NEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 4, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt DOTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 5, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt DOTNEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 6, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '<' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 7, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '>' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 8, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt LTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 9, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt GTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 10, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '|' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 11, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '^' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 12, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '&' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 13, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt SHL val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 14, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt SHR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 15, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '+' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 16, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '-' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 17, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '*' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 18, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '/' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 19, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr_stmt '%' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 20, lhs: $1.r, rhs: $3.r }) }; }
    ;

postfix_no_trail:
      primary_expr { $$ = $1; }
    | postfix_no_trail '(' opt_args ')' %prec CALL_NO_BLOCK
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: null }) }; }
    | postfix_no_trail TY_LT opt_ty_args TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 50, inner: $1.r, extra: $3.r }) }; }
    | postfix_no_trail '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Index { obj: $1.r, idx: $3.r }) }; }
    | postfix_no_trail '[' opt_slice_bound DOTDOT opt_slice_bound ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Slice { obj: $1.r, lo: $3.r, hi: $5.r }) }; }
    | postfix_no_trail '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len }) }; }
    | postfix_no_trail KW_AS ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $3.r, unchecked: false }) }; }
    | postfix_no_trail KW_AS '!' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $4.r, unchecked: true }) }; }
    | postfix_no_trail init_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructLit { name: $1.r, inits: $2.r }) }; }
    ;

postfix_expr:
      postfix_no_trail %prec TY_DONE { $$ = $1; }
    | trailing_call { $$ = $1; }
    | postfix_expr '(' opt_args ')' %prec CALL_NO_BLOCK
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: null }) }; }
    | postfix_expr TY_LT opt_ty_args TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 50, inner: $1.r, extra: $3.r }) }; }
    | postfix_expr '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Index { obj: $1.r, idx: $3.r }) }; }
    | postfix_expr '[' opt_slice_bound DOTDOT opt_slice_bound ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Slice { obj: $1.r, lo: $3.r, hi: $5.r }) }; }
    | postfix_expr '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len }) }; }
    | postfix_expr KW_AS ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $3.r, unchecked: false }) }; }
    | postfix_expr KW_AS '!' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $4.r, unchecked: true }) }; }
    | postfix_expr init_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructLit { name: $1.r, inits: $2.r }) }; }
    ;

postfix_expr_ns:
      primary_expr_ns { $$ = $1; }
    | postfix_expr_ns '(' opt_args ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: null }) }; }
    | postfix_expr_ns TY_LT opt_ty_args TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: 50, inner: $1.r, extra: $3.r }) }; }
    | postfix_expr_ns '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Index { obj: $1.r, idx: $3.r }) }; }
    | postfix_expr_ns '[' opt_slice_bound DOTDOT opt_slice_bound ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Slice { obj: $1.r, lo: $3.r, hi: $5.r }) }; }
    | postfix_expr_ns '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len }) }; }
    | postfix_expr_ns KW_AS ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $3.r, unchecked: false }) }; }
    | postfix_expr_ns KW_AS '!' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $4.r, unchecked: true }) }; }
    ;

// Call with trailing function value `{ ... }` or `{ x => ... }` (ends statement without `;`).
trailing_call:
      postfix_no_trail '(' opt_args ')' fn_val
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: $5.r }) }; }
    ;

fn_val:
      LBRACE_FN fn_val_params FATARROW opt_block_body '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnVal { params: $2.r, body: $4.r }) }; }
    | block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnVal { params: null, body: $1.r }) }; }
    ;

fn_val_params:
      fn_val_param
        { $$ = $1; }
    | fn_val_params ',' fn_val_param
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

fn_val_param:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }) }; }
    | IDENT ':' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }) }; }
    | KW_VAR IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len }) }; }
    | KW_VAR IDENT ':' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len }) }; }
    ;

primary_expr:
      qual_name { $$ = $1; }
    | INTLIT    { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IntLit { start: $1.start, len: $1.len }) }; }
    | FLTLIT    { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FltLit { start: $1.start, len: $1.len }) }; }
    | STRLIT    { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StrLit { start: $1.start, len: $1.len }) }; }
    | KW_TRUE   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: true }) }; }
    | KW_FALSE  { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: false }) }; }
    | KW_NULL   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    | KW_SELF   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.SelfLit) }; }
    | '(' expr ')' { $$ = $2; }
    | '[' array_lit_body ']' { $$ = $2; }
    | LBRACE_FN fn_val_params FATARROW opt_block_body '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnVal { params: $2.r, body: $4.r }) }; }
    ;

primary_expr_ns:
      qual_name { $$ = $1; }
    | INTLIT    { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IntLit { start: $1.start, len: $1.len }) }; }
    | FLTLIT    { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FltLit { start: $1.start, len: $1.len }) }; }
    | STRLIT    { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StrLit { start: $1.start, len: $1.len }) }; }
    | KW_TRUE   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: true }) }; }
    | KW_FALSE  { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: false }) }; }
    | KW_NULL   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    | KW_SELF   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.SelfLit) }; }
    | '(' expr ')' { $$ = $2; }
    | '[' array_lit_body ']' { $$ = $2; }
    ;

opt_ty_args:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | ty_arg_list
        { $$ = GsSym.OptNode { r: $1.r }; }
    | ty_arg_list ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

opt_args:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | expr_list
        { $$ = GsSym.OptNode { r: $1.r }; }
    | expr_list ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

expr_list:
      expr
        { $$ = $1; }
    | expr_list ',' expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

array_lit_body:
      /* empty */
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: null }) }; }
    | expr_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: $1.r }) }; }
    | expr_list ','
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: $1.r }) }; }
    | expr ';' expr
        {
            let pair = ctx.nodes.push(GNode.List { item: $3.r, next: $1.r });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: pair }) };
        }
    | DOTDOT expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: $2.r }) }; }
    ;

opt_slice_bound:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | slice_bound
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

slice_bound:
      expr
        { $$ = $1; }
    | '^' expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 5, expr: $2.r }) }; }
    ;

// --- Struct Initializer Lists ---

init_list:
      '{' opt_inits '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $2.r }) }; }
    ;

opt_inits:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | DOTDOT
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.Wildcard) }; }
    | init_items
        { $$ = GsSym.OptNode { r: $1.r }; }
    | init_items ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    | init_items ',' DOTDOT
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

init_items:
      init_item
        { $$ = $1; }
    | init_items ',' init_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

init_item:
      IDENT ':' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: id }) };
        }
    | expr
        { $$ = $1; }
    | const_for_init
        { $$ = $1; }
    | const_if_init
        { $$ = $1; }
    ;

const_for_init:
      const_for_head init_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstFor { body: $2.r }) }; }
    ;

const_if_init:
      KW_CONST_IF expr_ns init_list const_if_init_tail
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $2.r, then_b: $3.r, else_b: $4.r }) }; }
    ;

const_if_init_tail:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    | KW_ELSE init_list
        { $$ = $2; }
    | KW_ELSE KW_CONST_IF expr_ns init_list const_if_init_tail
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $3.r, then_b: $4.r, else_b: $5.r }) }; }
    ;

// --- Control Flow Expressions ---

if_expr:
      KW_IF expr_ns block opt_else
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IfExpr { cond: $2.r, then_b: $3.r, else_b: $4.r }) }; }
    ;

opt_else:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.OptNode { r: null }; }
    | KW_ELSE block
        { $$ = GsSym.OptNode { r: $2.r }; }
    | KW_ELSE if_expr
        { $$ = GsSym.OptNode { r: $2.r }; }
    ;

while_expr:
      KW_WHILE expr_ns block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.WhileExpr { cond: $2.r, body: $3.r }) }; }
    ;

loop_expr:
      KW_LOOP block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.LoopExpr { body: $2.r }) }; }
    ;

for_expr:
      for_prefix KW_FOR for_binders KW_IN expr_ns block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForExpr { iter: $5.r, body: $6.r, flags: 0 }) }; }
    | for_prefix KW_FOR for_binders KW_IN expr_ns DOTDOT expr_ns block
        {
            let rng = ctx.nodes.push(GNode.Binary { op: 30, lhs: $5.r, rhs: $7.r });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForExpr { iter: rng, body: $8.r, flags: 1 }) };
        }
    ;

for_prefix:
      /* empty */
    | KW_PAR
    | KW_SIMD_FOR
    | KW_PAR KW_SIMD_FOR
    ;

for_binders:
      for_binder
    | for_binder ',' for_binder
    ;

for_binder:
      IDENT
    | '&' IDENT
    | IDENT ':' ty_no_index
    | '&' IDENT ':' ty_no_index
    ;

// --- Match Expressions ---

match_open:
      '{'
    | LBRACE_FN
    ;

match_expr:
      KW_MATCH expr_ns match_open opt_arms '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.MatchExpr { val: $2.r, arms: $4.r }) }; }
    ;

opt_arms:
      /* empty */
        { $$ = GsSym.OptNode { r: null }; }
    | arm_items
        { $$ = GsSym.OptNode { r: $1.r }; }
    | arm_items ','
        { $$ = GsSym.OptNode { r: $1.r }; }
    ;

arm_items:
      match_arm_item
        { $$ = $1; }
    | arm_items ',' match_arm_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

match_arm_item:
      match_arm      { $$ = $1; }
    | const_for_arms { $$ = $1; }
    | const_if_arms  { $$ = $1; }
    ;

const_for_arms:
      const_for_head match_open opt_arms '}'
        {
            let b = ctx.nodes.push(GNode.Block { stmts: $3.r });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstFor { body: b }) };
        }
    ;

const_if_arms:
      KW_CONST_IF expr_ns match_open opt_arms '}' const_if_arms_tail
        {
            let tb = ctx.nodes.push(GNode.Block { stmts: $4.r });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $2.r, then_b: tb, else_b: $6.r }) };
        }
    ;

const_if_arms_tail:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit) }; }
    | KW_ELSE match_open opt_arms '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $3.r }) }; }
    | KW_ELSE KW_CONST_IF expr_ns match_open opt_arms '}' const_if_arms_tail
        {
            let tb = ctx.nodes.push(GNode.Block { stmts: $5.r });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $3.r, then_b: tb, else_b: $7.r }) };
        }
    ;

match_arm:
      pattern FATARROW expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.MatchArm { pat: $1.r, body: $3.r }) }; }
    ;

pattern:
      IDENT IDENT
        {
            let a = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            let b = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: b, next: a }) };
        }
    | IDENT '&' IDENT
        {
            let a = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            let b = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: b, next: a }) };
        }
    | pat_list
        { $$ = $1; }
    ;

pat_list:
      pat_elem
        { $$ = $1; }
    | pat_list ',' pat_elem
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r }) }; }
    ;

pat_elem:
      pat_bound
        { $$ = $1; }
    | pat_bound DOTDOT pat_bound
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 30, lhs: $1.r, rhs: $3.r }) }; }
    ;

pat_bound:
      qual_name
        { $$ = $1; }
    | INTLIT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IntLit { start: $1.start, len: $1.len }) }; }
    | STRLIT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StrLit { start: $1.start, len: $1.len }) }; }
    | '-' qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r }) }; }
    | '-' INTLIT
        {
            let n = ctx.nodes.push(GNode.IntLit { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: n }) };
        }
    ;

%%

// ============================================================================
// High-speed Goose Lexer (`%scan` SIMD + zero-backtrack 1-pass disambiguation)
// ============================================================================

inline fn is_id_start(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

inline fn is_id_cont(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

inline fn is_digit(c: u8) -> bool {
    return c >= '0' && c <= '9';
}

inline fn is_hex(c: u8) -> bool {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

// Fast length + first-byte keyword lookup (no hash table, mirrors C++ LookupKeyword).
fn lookup_keyword(s: const u8[:]) -> i32 {
    let n = s.len;
    if n < 2 || n > 9 { return IDENT; }
    let c0 = s[0];
    if c0 < 'a' || c0 > 'w' { return IDENT; }
    if n == 2 {
        if s == "if" { return KW_IF; }
        if s == "fn" { return KW_FN; }
        if s == "in" { return KW_IN; }
        if s == "as" { return KW_AS; }
        if s == "i8" { return KW_TI8; }
        if s == "u8" { return KW_TU8; }
        return IDENT;
    }
    if n == 3 {
        if s == "let" { return KW_LET; }
        if s == "var" { return KW_VAR; }
        if s == "for" { return KW_FOR; }
        if s == "i16" { return KW_TI16; }
        if s == "i32" { return KW_TI32; }
        if s == "i64" { return KW_TI64; }
        if s == "u16" { return KW_TU16; }
        if s == "u32" { return KW_TU32; }
        if s == "u64" { return KW_TU64; }
        if s == "f32" { return KW_TF32; }
        if s == "f64" { return KW_TF64; }
        if s == "pad" { return KW_PAD; }
        return IDENT;
    }
    if n == 4 {
        if s == "else" { return KW_ELSE; }
        if s == "true" { return KW_TRUE; }
        if s == "null" { return KW_NULL; }
        if s == "bool" { return KW_TBOOL; }
        if s == "enum" { return KW_ENUM; }
        if s == "type" { return KW_TYPE; }
        if s == "loop" { return KW_LOOP; }
        if s == "simd" { return KW_SIMD; }
        if s == "self" { return KW_SELF; }
        return IDENT;
    }
    if n == 5 {
        if s == "const" { return KW_CONST; }
        if s == "while" { return KW_WHILE; }
        if s == "break" { return KW_BREAK; }
        if s == "match" { return KW_MATCH; }
        if s == "guard" { return KW_GUARD; }
        if s == "defer" { return KW_DEFER; }
        if s == "false" { return KW_FALSE; }
        if s == "block" { return KW_BLOCK; }
        return IDENT;
    }
    if n == 6 {
        if s == "return" { return KW_RETURN; }
        if s == "struct" { return KW_STRUCT; }
        if s == "import" { return KW_IMPORT; }
        if s == "extern" { return KW_EXTERN; }
        if s == "export" { return KW_EXPORT; }
        if s == "varint" { return KW_TVARINT; }
        return IDENT;
    }
    if n == 8 {
        if s == "continue" { return KW_CONTINUE; }
        if s == "reusable" { return KW_REUSABLE; }
        return IDENT;
    }
    if n == 9 {
        if s == "namespace" { return KW_NAMESPACE; }
        if s == "recursive" { return KW_RECURSIVE; }
        if s == "thread_fn" { return KW_THREADFN; }
        return IDENT;
    }
    return IDENT;
}

fn is_fn_mod_word(s: const u8[:]) -> bool {
    return s == "trusted" || s == "checkfree" || s == "abortfree" || s == "inline"
        || s == "deprecated" || s == "pure" || s == "coro" || s == "simd"
        || s == "recursive" || s == "extern" || s == "export"
        || s == "fn" || s == "thread_fn";
}

fn is_type_starter_tok(src: const u8[:], p: i64) -> bool {
    if p >= src.len { return false; }
    let c = src[p];
    if c == '(' || (c == ':' && p + 1 < src.len && src[p + 1] == ':') { return true; }
    return is_id_start(c);
}

fn is_linear_next_tok(src: const u8[:], scan: const u8[:], p: i64, allow_lparen: bool) -> bool {
    if p >= src.len { return false; }
    let c = src[p];
    if allow_lparen && c == '(' { return true; }
    if c == ':' && p + 1 < src.len && src[p + 1] == ':' { return true; }
    if !is_id_start(c) { return false; }
    var e = p + 1;
    if scan.len == src.len {
        e = gs_skip_ident_cont(scan, e as! u32);
    } else {
        while e < src.len && is_id_cont(src[e]) { e += 1; }
    }
    let tk = lookup_keyword(src[p..e]);
    return tk == IDENT || tk == KW_CONST
        || tk == KW_TBOOL || tk == KW_TVARINT
        || tk == KW_TI8 || tk == KW_TI16 || tk == KW_TI32 || tk == KW_TI64
        || tk == KW_TU8 || tk == KW_TU16 || tk == KW_TU32 || tk == KW_TU64
        || tk == KW_TF32 || tk == KW_TF64;
}

// Skip spaces, newlines, // comments, and nested /* ... */ block comments.
fn skip_ws_comments(src: const u8[:], scan: const u8[:], p0: i64) -> i64 {
    let n = src.len;
    var p = p0;
    while p < n {
        if scan.len == n {
            p = gs_skip_ws(scan, p as! u32);
        } else {
            while p < n && (src[p] == ' ' || src[p] == '\t' || src[p] == '\r' || src[p] == '\n') { p += 1; }
        }
        if p + 2 < n && src[p] == 0xEF && src[p + 1] == 0xBB && src[p + 2] == 0xBF {
            p += 3;
            continue;
        }
        if p + 1 < n && src[p] == '/' && src[p + 1] == '/' {
            p += 2;
            if scan.len == n {
                p = gs_find_nl(scan, p as! u32);
            } else {
                while p < n && src[p] != '\n' { p += 1; }
            }
            continue;
        }
        if p + 1 < n && src[p] == '/' && src[p + 1] == '*' {
            p += 2;
            var depth: i32 = 1;
            while p < n && depth > 0 {
                if p + 1 < n && src[p] == '/' && src[p + 1] == '*' {
                    depth += 1;
                    p += 2;
                } else if p + 1 < n && src[p] == '*' && src[p + 1] == '/' {
                    depth -= 1;
                    p += 2;
                } else {
                    p += 1;
                }
            }
            continue;
        }
        break;
    }
    return p;
}

fn peek_word(src: const u8[:], scan: const u8[:], p0: i64) -> i64, i64 {
    let p = skip_ws_comments(src, scan, p0);
    if p >= src.len || !is_id_start(src[p]) { return p, p; }
    var q = p + 1;
    while q < src.len && is_id_cont(src[q]) { q += 1; }
    return p, q;
}

fn skip_str_lit(src: const u8[:], p0: i64) -> i64 {
    let n = src.len;
    var p = p0;
    if p + 2 < n && src[p + 1] == '"' && src[p + 2] == '"' {
        p += 3;
        while p + 2 < n {
            if src[p] == '"' && src[p + 1] == '"' && src[p + 2] == '"' { return p + 3; }
            p += 1;
        }
        return n;
    }
    p += 1;
    while p < n && src[p] != '"' {
        if src[p] == '\\' && p + 1 < n { p += 2; }
        else { p += 1; }
    }
    if p < n { p += 1; }
    return p;
}

fn is_generic_lt(src: const u8[:], scan: const u8[:], lt_pos: i64, require_call_or_lit: bool) -> bool {
    let n = src.len;
    var p = skip_ws_comments(src, scan, lt_pos + 1);
    if p >= n { return false; }
    // Allow empty `<>` in type/query position (e.g. `const for <T> in types<>`)
    if src[p] == '>' { return !require_call_or_lit; }
    if !is_type_starter_tok(src, p) { return false; }

    var angle: i32 = 1;
    var paren: i32 = 0;
    var bracket: i32 = 0;
    var steps: i32 = 0;
    while p < n && angle > 0 && steps < 256 {
        p = skip_ws_comments(src, scan, p);
        if p >= n { return false; }
        steps += 1;
        let c = src[p];
        if is_id_start(c) {
            p += 1;
            while p < n && is_id_cont(src[p]) { p += 1; }
            continue;
        }
        if is_digit(c) {
            p += 1;
            while p < n && (is_id_cont(src[p]) || src[p] == '.') { p += 1; }
            continue;
        }
        if c == '<' {
            if p + 1 < n && (src[p + 1] == '=' || src[p + 1] == '<') {
                if bracket == 0 && paren == 0 { return false; }
                p += 2;
                continue;
            }
            if bracket == 0 { angle += 1; }
            p += 1;
            continue;
        }
        if c == '>' {
            if bracket > 0 { p += 1; continue; }
            if p + 1 < n && src[p + 1] == '=' { return false; }
            angle -= 1;
            p += 1;
            continue;
        }
        if c == '(' { paren += 1; p += 1; continue; }
        if c == ')' {
            if paren == 0 { return false; }
            paren -= 1;
            p += 1;
            continue;
        }
        if c == '[' { bracket += 1; p += 1; continue; }
        if c == ']' {
            if bracket == 0 { return false; }
            bracket -= 1;
            p += 1;
            continue;
        }
        if c == ',' || c == ':' || c == '&' || c == '?' || c == '.' {
            p += 1;
            continue;
        }
        if c == '-' && p + 1 < n && src[p + 1] == '>' { p += 2; continue; }
        if bracket > 0 || paren > 0 {
            if c == ';' || c == '{' || c == '}' { return false; }
            p += 1;
            continue;
        }
        return false;
    }
    if angle != 0 { return false; }
    if !require_call_or_lit { return true; }

    let after = skip_ws_comments(src, scan, p);
    if after >= n { return false; }
    let ac = src[after];
    if ac == '(' || ac == '{' { return true; }
    if ac == '.' {
        let after_dot = skip_ws_comments(src, scan, after + 1);
        return after_dot < n && is_id_start(src[after_dot]);
    }
    return false;
}

fn is_fn_val_lbrace(src: const u8[:], scan: const u8[:], lb_pos: i64) -> bool {
    let n = src.len;
    var p = skip_ws_comments(src, scan, lb_pos + 1);
    var steps: i32 = 0;
    while p < n && steps < 64 {
        steps += 1;
        let ws, we = peek_word(src, scan, p);
        if we == ws { return false; }
        var word = src[ws..we];
        p = we;
        if word == "var" {
            let ns, ne = peek_word(src, scan, p);
            if ne == ns { return false; }
            word = src[ns..ne];
            p = ne;
        }
        if lookup_keyword(word) != IDENT { return false; }

        p = skip_ws_comments(src, scan, p);
        if p >= n { return false; }
        if src[p] == ':' {
            p += 1;
            var d_paren: i32 = 0;
            var d_brack: i32 = 0;
            var d_angle: i32 = 0;
            while p < n {
                p = skip_ws_comments(src, scan, p);
                if p >= n { return false; }
                let c = src[p];
                if d_paren == 0 && d_brack == 0 && d_angle == 0 {
                    if c == ',' { break; }
                    if c == '=' && p + 1 < n && src[p + 1] == '>' { break; }
                    if c == ';' || c == '{' || c == '}' { return false; }
                }
                if c == '(' { d_paren += 1; p += 1; }
                else if c == ')' { if d_paren == 0 { return false; } d_paren -= 1; p += 1; }
                else if c == '[' { d_brack += 1; p += 1; }
                else if c == ']' { if d_brack == 0 { return false; } d_brack -= 1; p += 1; }
                else if c == '<' { d_angle += 1; p += 1; }
                else if c == '>' { if d_angle > 0 { d_angle -= 1; } p += 1; }
                else { p += 1; }
            }
        }
        if p >= n { return false; }
        if src[p] == ',' {
            p += 1;
            continue;
        }
        if src[p] == '=' && p + 1 < n && src[p + 1] == '>' {
            return true;
        }
        return false;
    }
    return false;
}

fn can_end_expr(tok: i32) -> bool {
    return tok == IDENT || tok == INTLIT || tok == FLTLIT || tok == STRLIT
        || tok == KW_TRUE || tok == KW_FALSE || tok == KW_NULL || tok == KW_SELF
        || tok == ')' || tok == ']' || tok == '}' || tok == TY_GT;
}

struct GooseLex {
    src:             const u8[:],
    scan:            const u8[:],
    pos:             i64      = 0,
    prev_tok:        i32      = 0,
    prev_before_id:  i32      = 0,
    prev_start:      i64      = 0,
    prev_len:        i64      = 0,
    angle_depth:     i32      = 0,
    angle_bdepth:    i32[..64]= [],
    pending_gt:      bool     = false,
    brace_depth:     i32      = 0,
    paren_depth:     i32      = 0,
    bracket_depth:   i32      = 0,
    in_import:       bool     = false,
    in_type_alias:   bool     = false,
    ret_depths:      i32[..32]= [],
    in_fn_sig_depth: i32      = -1,
    fn_sig_saw_rp:   bool     = false,
    fn_sig_clause:   i32      = 0, // 0=none, 1=in requires expr, 2=in ensures expr
    pending_coro:    bool     = false,
    coro_depth:      i32      = -1, // brace_depth outside enclosing coro fn (-1 = not in coro)
    in_struct_hdr:      bool     = false,
    in_enum_hdr:        bool     = false,
    struct_body_mask:   u64      = 0,
    enum_body_mask:     u64      = 0,
    in_var_ty:          bool     = false,
    in_fn_lit_params:   bool     = false,
    prev_bang_after_as: bool     = false,
    has_err:            bool     = false,
    err_pos:         i64      = 0,
    err_msg:         u8[..128]= "",
}

fn lex(l: GooseLex&) -> i32, GsTok {
    if l.pending_gt {
        l.pending_gt = false;
        l.angle_depth -= 1;
        if l.angle_bdepth.len > 0 { l.angle_bdepth.pop(); }
        l.prev_tok = TY_GT;
        return TY_GT, GsTok.Empty;
    }

    let src = l.src;
    let scan = l.scan;
    let n = src.len;
    var p = skip_ws_comments(src, scan, l.pos);
    l.pos = p;
    if p >= n {
        l.prev_tok = 0;
        return 0, GsTok.Empty;
    }

    let c = src[p];

    if is_id_start(c) {
        let start = p;
        if scan.len == n {
            p = gs_skip_ident_cont(scan, (p + 1) as! u32);
        } else {
            p += 1;
            while p < n && is_id_cont(src[p]) { p += 1; }
        }
        let word = src[start..p];
        l.pos = p;
        var tok = lookup_keyword(word);

        // Disambiguate `extern "lib" { ... }` vs `extern fn`
        if tok == KW_EXTERN {
            let ap = skip_ws_comments(src, scan, p);
            if ap < n && src[ap] == '"' {
                let after_str = skip_ws_comments(src, scan, skip_str_lit(src, ap));
                if after_str < n && src[after_str] == '{' {
                    tok = KW_EXTERN_BLK;
                }
            }
        }

        // Disambiguate `simd for` vs `simd fn`
        if tok == KW_SIMD {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && src[ns..ne] == "for" {
                tok = KW_SIMD_FOR;
            }
        }

        // Combined 2-word `const for` / `const if` / `const assert`
        if tok == KW_CONST {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns {
                let nw = src[ns..ne];
                if nw == "for" {
                    l.pos = ne;
                    l.prev_tok = KW_CONST_FOR;
                    l.prev_start = start; l.prev_len = ne - start;
                    return KW_CONST_FOR, GsTok.Empty;
                }
                if nw == "if" {
                    l.pos = ne;
                    l.prev_tok = KW_CONST_IF;
                    l.prev_start = start; l.prev_len = ne - start;
                    return KW_CONST_IF, GsTok.Empty;
                }
                if nw == "assert" {
                    let after_a = skip_ws_comments(src, scan, ne);
                    let is_dotassign = after_a + 1 < n && src[after_a] == '.' && src[after_a + 1] == '=';
                    if after_a < n && src[after_a] != '=' && src[after_a] != ':' && src[after_a] != ',' && !is_dotassign {
                        l.pos = ne;
                        l.prev_tok = KW_CONST_ASSERT;
                        l.prev_start = start; l.prev_len = ne - start;
                        return KW_CONST_ASSERT, GsTok.Empty;
                    }
                }
            }
        }

        // Contextual keywords (only when not following `.` or `::`)
        if tok == IDENT && l.prev_tok != '.' && l.prev_tok != COLONCOLON {
            let ns, ne = peek_word(src, scan, p);
            let has_next = ne > ns;
            if word == "root" && has_next && src[ns..ne] == "struct" {
                tok = KW_ROOT;
            } else if word == "pure" && has_next && src[ns..ne] == "fn" {
                tok = KW_PURE;
            } else if word == "coro" && has_next && src[ns..ne] == "fn" {
                tok = KW_CORO;
                l.pending_coro = true;
            } else if word == "par" && has_next && (src[ns..ne] == "for" || src[ns..ne] == "simd") {
                tok = KW_PAR;
            } else if word == "reduce" && has_next && src[ns..ne] == "var" {
                tok = KW_REDUCE;
            } else if (word == "trusted" || word == "checkfree" || word == "abortfree" || word == "inline")
                && has_next && is_fn_mod_word(src[ns..ne]) {
                tok = KW_FN_MOD;
            } else if word == "deprecated" {
                let ap = skip_ws_comments(src, scan, p);
                if (ap < n && src[ap] == '"') || (has_next && is_fn_mod_word(src[ns..ne])) {
                    tok = KW_DEPRECATED;
                }
            } else if word == "from" {
                let cur_d = l.paren_depth + l.bracket_depth + l.brace_depth;
                if l.in_import {
                    let ap = skip_ws_comments(src, scan, p);
                    if ap < n && src[ap] == '"' { tok = KW_FROM; }
                } else if l.ret_depths.len > 0 && l.ret_depths[l.ret_depths.len - 1] == cur_d {
                    let ap = skip_ws_comments(src, scan, p);
                    if ap < n && (is_id_start(src[ap]) || (ap + 1 < n && src[ap] == ':' && src[ap + 1] == ':')) {
                        tok = KW_FROM;
                        l.ret_depths.pop();
                    }
                }
            } else if word == "distinct" && l.prev_tok == ':' && is_linear_next_tok(src, scan, skip_ws_comments(src, scan, p), false) {
                tok = KW_DISTINCT;
            } else if word == "linear" {
                let ap = skip_ws_comments(src, scan, p);
                if is_linear_next_tok(src, scan, ap, true) {
                    let is_lp = ap < n && src[ap] == '(';
                    let is_as_bang = l.prev_tok == '!' && l.prev_bang_after_as;
                    if !is_lp {
                        if l.prev_tok == ':' || l.prev_tok == ARROW || l.prev_tok == KW_AS || is_as_bang
                            || (l.prev_tok == '=' && l.in_type_alias)
                            || l.prev_tok == ',' || l.prev_tok == '(' || l.prev_tok == TY_LT
                            || l.prev_tok == KW_DISTINCT || l.prev_tok == KW_YIELD_SIG || l.prev_tok == KW_RESUME_SIG {
                            tok = KW_LINEAR;
                        }
                    } else {
                        let in_struct_or_enum = l.brace_depth < 64 && ((l.struct_body_mask & ((1 as! u64) << (l.brace_depth as! u64))) != 0);
                        let in_fn_sig_ty = l.in_fn_sig_depth == l.brace_depth && l.fn_sig_clause == 0;
                        if l.prev_tok == ARROW || l.prev_tok == KW_AS || is_as_bang || l.prev_tok == TY_LT
                            || l.prev_tok == KW_DISTINCT || l.prev_tok == KW_YIELD_SIG || l.prev_tok == KW_RESUME_SIG
                            || (l.prev_tok == '=' && l.in_type_alias)
                            || (l.prev_tok == ':' && (l.in_var_ty || in_fn_sig_ty || l.in_fn_lit_params || in_struct_or_enum))
                            || ((l.prev_tok == ',' || l.prev_tok == '(') && (l.in_type_alias || l.angle_depth > 0 || in_fn_sig_ty || l.in_var_ty)) {
                            tok = KW_LINEAR;
                        }
                    }
                }
            } else if word == "upto"
                && (l.prev_tok == KW_TU8 || l.prev_tok == KW_TU16 || l.prev_tok == KW_TU32 || l.prev_tok == KW_TU64) {
                tok = KW_UPTO;
            } else if l.in_fn_sig_depth == l.brace_depth && l.fn_sig_saw_rp && l.paren_depth == 0 {
                if l.fn_sig_clause == 0 {
                    if word == "requires" { tok = KW_REQUIRES; l.fn_sig_clause = 1; }
                    else if word == "ensures" { tok = KW_ENSURES; l.fn_sig_clause = 2; }
                    else if word == "yield" { tok = KW_YIELD_SIG; }
                    else if word == "resume" { tok = KW_RESUME_SIG; }
                } else if l.fn_sig_clause == 1 && word == "ensures" && can_end_expr(l.prev_tok) {
                    tok = KW_ENSURES;
                    l.fn_sig_clause = 2;
                }
            } else if word == "yield" && l.coro_depth >= 0 {
                tok = KW_YIELD;
            }
        }

        if tok == KW_IMPORT { l.in_import = true; }
        else if tok == KW_TYPE { l.in_type_alias = true; }
        else if tok == KW_STRUCT { l.in_struct_hdr = true; }
        else if tok == KW_ENUM { l.in_struct_hdr = true; l.in_enum_hdr = true; }
        else if tok == KW_LET || tok == KW_VAR { l.in_var_ty = true; }
        else if tok == KW_IN { l.in_var_ty = false; }
        else if tok == KW_RETURN {
            let cur_d = l.paren_depth + l.bracket_depth + l.brace_depth;
            if l.ret_depths.len < 32 { l.ret_depths.push(cur_d); }
        }
        else if tok == KW_FN || tok == KW_THREADFN {
            let ap = skip_ws_comments(src, scan, p);
            if ap < n && src[ap] != '(' {
                l.in_fn_sig_depth = l.brace_depth;
                l.fn_sig_saw_rp = false;
                l.fn_sig_clause = 0;
            }
        }

        if tok == IDENT {
            if l.prev_tok != COLONCOLON { l.prev_before_id = l.prev_tok; }
        }
        l.prev_tok = tok;
        l.prev_start = start;
        l.prev_len = p - start;
        if tok == IDENT {
            return IDENT, GsTok.Span { start: start as! u32, len: (p - start) as! u32 };
        }
        return tok, GsTok.Empty;
    }

    if is_digit(c) {
        let start = p;
        var is_flt = false;
        if c == '0' && p + 1 < n && (src[p + 1] == 'x' || src[p + 1] == 'X') {
            p += 2;
            while p < n && (is_hex(src[p]) || src[p] == '_') { p += 1; }
            if p + 1 < n && src[p] == '.' && is_hex(src[p + 1]) {
                is_flt = true;
                p += 1;
                while p < n && (is_hex(src[p]) || src[p] == '_') { p += 1; }
            }
            if p < n && (src[p] == 'p' || src[p] == 'P') {
                is_flt = true;
                p += 1;
                if p < n && (src[p] == '+' || src[p] == '-') { p += 1; }
                while p < n && (is_digit(src[p]) || src[p] == '_') { p += 1; }
            }
        } else {
            while p < n && (is_digit(src[p]) || src[p] == '_') { p += 1; }
            if p + 1 < n && src[p] == '.' && is_digit(src[p + 1]) {
                is_flt = true;
                p += 1;
                while p < n && (is_digit(src[p]) || src[p] == '_') { p += 1; }
            }
            if p < n && (src[p] == 'e' || src[p] == 'E') {
                is_flt = true;
                p += 1;
                if p < n && (src[p] == '+' || src[p] == '-') { p += 1; }
                while p < n && (is_digit(src[p]) || src[p] == '_') { p += 1; }
            }
        }
        l.pos = p;
        let tk: i32 = if is_flt { FLTLIT } else { INTLIT };
        l.prev_tok = tk;
        return tk, GsTok.Span { start: start as! u32, len: (p - start) as! u32 };
    }

    if c == '"' {
        let start = p;
        p = skip_str_lit(src, p);
        l.pos = p;
        l.prev_tok = STRLIT;
        return STRLIT, GsTok.Span { start: start as! u32, len: (p - start) as! u32 };
    }

    if c == '\'' {
        let start = p;
        p += 1;
        while p < n && src[p] != '\'' {
            if src[p] == '\\' && p + 1 < n { p += 2; }
            else { p += 1; }
        }
        if p < n { p += 1; }
        l.pos = p;
        l.prev_tok = INTLIT;
        return INTLIT, GsTok.Span { start: start as! u32, len: (p - start) as! u32 };
    }

    if c == '<' {
        if p + 1 < n && src[p + 1] == '=' {
            l.pos = p + 2; l.prev_tok = LTEQ; return LTEQ, GsTok.Empty;
        }
        if p + 1 < n && src[p + 1] == '<' {
            if p + 2 < n && src[p + 2] == '=' {
                l.pos = p + 3; l.prev_tok = SHLEQ; return SHLEQ, GsTok.Empty;
            }
            l.pos = p + 2; l.prev_tok = SHL; return SHL, GsTok.Empty;
        }
        var is_ty_lt = false;
        if l.prev_tok == KW_CONST_FOR {
            is_ty_lt = true;
        } else if l.prev_tok == '&' {
            let ws, we = peek_word(src, scan, p + 1);
            if we > ws {
                let w = src[ws..we];
                if w == "u8" || w == "u16" || w == "u32" || w == "u64" || w == "varint" {
                    let after_w = skip_ws_comments(src, scan, we);
                    if after_w < n && (src[after_w] == '>' || (after_w + 2 <= n && src[after_w..after_w + 2] == "in")) {
                        is_ty_lt = true;
                    }
                }
            }
        } else if l.prev_tok == IDENT {
            let pw = src[l.prev_start..l.prev_start + l.prev_len];
            let is_builtin_q = pw == "fields" || pw == "variants" || pw == "types"
                || pw == "same" || pw == "has_default" || pw == "holds_linear";
            let pbi = l.prev_before_id;
            let after_ty_intro = pbi == ':' || pbi == ARROW || pbi == KW_AS || pbi == '!'
                || pbi == KW_CONST || pbi == KW_LINEAR || pbi == KW_DISTINCT
                || pbi == KW_YIELD_SIG || pbi == KW_RESUME_SIG
                || pbi == KW_STRUCT || pbi == KW_ENUM || pbi == KW_FN || pbi == KW_THREADFN;
            let in_ty_ctx = l.angle_depth > 0 || l.in_struct_hdr || l.in_type_alias || after_ty_intro
                || (l.in_fn_sig_depth == l.brace_depth && (!l.fn_sig_saw_rp || l.paren_depth == 0));
            if is_builtin_q || in_ty_ctx {
                is_ty_lt = is_generic_lt(src, scan, p, false);
            } else {
                is_ty_lt = is_generic_lt(src, scan, p, true);
            }
        }
        l.pos = p + 1;
        if is_ty_lt {
            l.angle_depth += 1;
            if l.angle_bdepth.len < 64 { l.angle_bdepth.push(l.bracket_depth); }
            l.prev_tok = TY_LT;
            return TY_LT, GsTok.Empty;
        }
        l.prev_tok = '<';
        return '<', GsTok.Empty;
    }

    if c == '>' {
        let can_close_angle = l.angle_depth > 0
            && (l.angle_bdepth.len == 0 || l.angle_bdepth[l.angle_bdepth.len - 1] == l.bracket_depth);
        if can_close_angle {
            let can_close_two = l.angle_depth >= 2 && l.angle_bdepth.len >= 2
                && l.angle_bdepth[l.angle_bdepth.len - 2] == l.bracket_depth;
            if p + 1 < n && src[p + 1] == '>' && can_close_two {
                l.pos = p + 2;
                l.angle_depth -= 1;
                if l.angle_bdepth.len > 0 { l.angle_bdepth.pop(); }
                l.pending_gt = true;
                l.prev_tok = TY_GT;
                return TY_GT, GsTok.Empty;
            }
            l.pos = p + 1;
            l.angle_depth -= 1;
            if l.angle_bdepth.len > 0 { l.angle_bdepth.pop(); }
            l.prev_tok = TY_GT;
            return TY_GT, GsTok.Empty;
        }
        if p + 1 < n && src[p + 1] == '=' {
            l.pos = p + 2; l.prev_tok = GTEQ; return GTEQ, GsTok.Empty;
        }
        if p + 1 < n && src[p + 1] == '>' {
            if p + 2 < n && src[p + 2] == '=' {
                l.pos = p + 3; l.prev_tok = SHREQ; return SHREQ, GsTok.Empty;
            }
            l.pos = p + 2; l.prev_tok = SHR; return SHR, GsTok.Empty;
        }
        l.pos = p + 1; l.prev_tok = '>'; return '>', GsTok.Empty;
    }

    if c == '{' {
        l.pos = p + 1;
        if l.in_fn_sig_depth == l.brace_depth {
            l.in_fn_sig_depth = -1;
            l.fn_sig_clause = 0;
            if l.pending_coro {
                l.pending_coro = false;
                if l.coro_depth < 0 { l.coro_depth = l.brace_depth; }
            }
        }
        let was_struct_hdr = l.in_struct_hdr;
        let was_enum_hdr = l.in_enum_hdr;
        let in_enum_body = l.brace_depth < 64 && ((l.enum_body_mask & ((1 as! u64) << (l.brace_depth as! u64))) != 0);
        l.in_struct_hdr = false;
        l.in_enum_hdr = false;
        l.in_var_ty = false;
        l.brace_depth += 1;
        if l.brace_depth < 64 {
            let bit = (1 as! u64) << (l.brace_depth as! u64);
            if was_struct_hdr || in_enum_body { l.struct_body_mask |= bit; }
            else { l.struct_body_mask &= ~bit; }
            if was_enum_hdr { l.enum_body_mask |= bit; }
            else { l.enum_body_mask &= ~bit; }
        }
        if is_fn_val_lbrace(src, scan, p) {
            l.in_fn_lit_params = true;
            l.prev_tok = LBRACE_FN;
            return LBRACE_FN, GsTok.Empty;
        }
        l.prev_tok = '{';
        return '{', GsTok.Empty;
    }
    if c == '}' {
        l.pos = p + 1;
        if l.brace_depth < 64 {
            let bit = (1 as! u64) << (l.brace_depth as! u64);
            l.struct_body_mask &= ~bit;
            l.enum_body_mask &= ~bit;
        }
        if l.brace_depth > 0 { l.brace_depth -= 1; }
        l.in_fn_lit_params = false;
        if l.coro_depth >= 0 && l.brace_depth <= l.coro_depth {
            l.coro_depth = -1;
        }
        let cur_d = l.paren_depth + l.bracket_depth + l.brace_depth;
        while l.ret_depths.len > 0 && cur_d < l.ret_depths[l.ret_depths.len - 1] {
            l.ret_depths.pop();
        }
        l.prev_tok = '}';
        return '}', GsTok.Empty;
    }
    if c == '(' {
        l.pos = p + 1; l.paren_depth += 1; l.prev_tok = '('; return '(', GsTok.Empty;
    }
    if c == ')' {
        l.pos = p + 1;
        if l.paren_depth > 0 { l.paren_depth -= 1; }
        if l.in_fn_sig_depth == l.brace_depth && l.paren_depth == 0 { l.fn_sig_saw_rp = true; }
        l.prev_tok = ')';
        return ')', GsTok.Empty;
    }
    if c == '[' {
        l.pos = p + 1; l.bracket_depth += 1; l.prev_tok = '['; return '[', GsTok.Empty;
    }
    if c == ']' {
        l.pos = p + 1;
        if l.bracket_depth > 0 { l.bracket_depth -= 1; }
        l.prev_tok = ']';
        return ']', GsTok.Empty;
    }
    if c == ';' {
        l.pos = p + 1;
        l.in_import = false;
        l.in_type_alias = false;
        l.in_struct_hdr = false;
        l.in_enum_hdr = false;
        l.in_var_ty = false;
        l.in_fn_lit_params = false;
        if l.in_fn_sig_depth == l.brace_depth {
            l.in_fn_sig_depth = -1;
            l.fn_sig_clause = 0;
            l.pending_coro = false;
        }
        let cur_d = l.paren_depth + l.bracket_depth + l.brace_depth;
        while l.ret_depths.len > 0 && cur_d <= l.ret_depths[l.ret_depths.len - 1] {
            l.ret_depths.pop();
        }
        l.prev_tok = ';';
        return ';', GsTok.Empty;
    }

    if c == ':' {
        if p + 1 < n && src[p + 1] == ':' {
            if l.prev_tok != IDENT { l.prev_before_id = l.prev_tok; }
            l.pos = p + 2; l.prev_tok = COLONCOLON; return COLONCOLON, GsTok.Empty;
        }
        l.pos = p + 1; l.prev_tok = ':'; return ':', GsTok.Empty;
    }
    if c == '.' {
        if p + 2 < n && src[p + 1] == '=' && src[p + 2] == '=' {
            l.pos = p + 3; l.prev_tok = DOTEQ; return DOTEQ, GsTok.Empty;
        }
        if p + 2 < n && src[p + 1] == '!' && src[p + 2] == '=' {
            l.pos = p + 3; l.prev_tok = DOTNEQ; return DOTNEQ, GsTok.Empty;
        }
        if p + 1 < n && src[p + 1] == '.' {
            l.pos = p + 2; l.prev_tok = DOTDOT; return DOTDOT, GsTok.Empty;
        }
        if p + 1 < n && src[p + 1] == '=' {
            l.pos = p + 2; l.in_var_ty = false; l.prev_tok = DOTASSIGN; return DOTASSIGN, GsTok.Empty;
        }
        l.pos = p + 1; l.prev_tok = '.'; return '.', GsTok.Empty;
    }
    if c == '=' {
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = EQ; return EQ, GsTok.Empty; }
        if p + 1 < n && src[p + 1] == '>' {
            l.pos = p + 2; l.in_var_ty = false; l.in_fn_lit_params = false; l.prev_tok = FATARROW; return FATARROW, GsTok.Empty;
        }
        l.pos = p + 1; l.in_var_ty = false; l.prev_tok = '='; return '=', GsTok.Empty;
    }
    if c == '!' {
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = NEQ; return NEQ, GsTok.Empty; }
        l.prev_bang_after_as = l.prev_tok == KW_AS;
        l.pos = p + 1; l.prev_tok = '!'; return '!', GsTok.Empty;
    }
    if c == '-' {
        if p + 1 < n && src[p + 1] == '>' { l.pos = p + 2; l.prev_tok = ARROW; return ARROW, GsTok.Empty; }
        if p + 1 < n && src[p + 1] == '-' { l.pos = p + 2; l.prev_tok = DEC; return DEC, GsTok.Empty; }
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = MINUSEQ; return MINUSEQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '-'; return '-', GsTok.Empty;
    }
    if c == '+' {
        if p + 1 < n && src[p + 1] == '+' { l.pos = p + 2; l.prev_tok = INC; return INC, GsTok.Empty; }
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = PLUSEQ; return PLUSEQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '+'; return '+', GsTok.Empty;
    }
    if c == '*' {
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = MULEQ; return MULEQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '*'; return '*', GsTok.Empty;
    }
    if c == '/' {
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = DIVEQ; return DIVEQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '/'; return '/', GsTok.Empty;
    }
    if c == '%' {
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = MODEQ; return MODEQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '%'; return '%', GsTok.Empty;
    }
    if c == '&' {
        if p + 1 < n && src[p + 1] == '&' { l.pos = p + 2; l.prev_tok = ANDAND; return ANDAND, GsTok.Empty; }
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = ANDEQ; return ANDEQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '&'; return '&', GsTok.Empty;
    }
    if c == '|' {
        if p + 1 < n && src[p + 1] == '|' { l.pos = p + 2; l.prev_tok = OROR; return OROR, GsTok.Empty; }
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = OREQ; return OREQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '|'; return '|', GsTok.Empty;
    }
    if c == '^' {
        if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.prev_tok = XOREQ; return XOREQ, GsTok.Empty; }
        l.pos = p + 1; l.prev_tok = '^'; return '^', GsTok.Empty;
    }

    l.pos = p + 1;
    l.prev_tok = c;
    return c, GsTok.Empty;
}

fn error(l: GooseLex&, msg: const u8[:]) {
    if !l.has_err {
        l.has_err = true;
        l.err_pos = l.pos;
        l.err_msg.clear();
        let n = if msg.len <= 128 { msg.len } else { 128 };
        l.err_msg.append(msg[..n]);
    }
}

fn parse_goose(src: const u8[:], ctx: GooseAst&) -> bool, u8[..128] {
    var scan: u8[>..] = [];
    scan.resize(src.len, 0);
    gs_scan_build(src, scan);
    var l = GooseLex { src: src, scan: scan, .. };
    let rc = gs_parse(l, ctx);
    if rc != 0 || l.has_err {
        return false, l.err_msg;
    }
    return true, l.err_msg;
}

fn parse_goose_noscan(src: const u8[:], ctx: GooseAst&) -> bool, u8[..128] {
    let empty: const u8[:] = "";
    var l = GooseLex { src: src, scan: empty, .. };
    let rc = gs_parse(l, ctx);
    if rc != 0 || l.has_err {
        return false, l.err_msg;
    }
    return true, l.err_msg;
}
