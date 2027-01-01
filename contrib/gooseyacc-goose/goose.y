%{
namespace gooseyacc_goose;
import std;

// Complete Goose language LALR(1) grammar + SIMD `%scan` lexer + full lossless
// variable-mode AST (`GNode..[>..]`) + literal decoding + source spans/LineIndex +
// multi-error diagnostics & recovery + LSP completion mode + Interner & ModuleGraph.
//
// Design:
//   - 0 shift/reduce and 0 reduce/reduce conflicts
//   - `%scan` SIMD whitespace & identifier byte classification + perfect-hash keyword table
//   - Zero-backtrack 1-pass lexer disambiguation for:
//       * generic `<...>` (`TY_LT`/`TY_GT`, splitting `>>`) vs `<` comparison
//       * function-value `{ params => body }` (`LBRACE_FN`) vs block `{ ... }`
//       * combined `const for` / `const if` / `const assert` tokens
//       * contextual keywords (`root`, `pure`, `coro`, `par`, `reduce`, `from`,
//         `requires`, `ensures`, `yield`, `resume`, `linear`, `distinct`, `upto`,
//         `trusted`, `checkfree`, `abortfree`, `inline`, `deprecated`, `simd`, `extern`)
//   - Position-independent flat variable-mode AST arena (`GNode..[>..]`) with
//     4-byte self-relative links (`const GNode..&<u32>`), byte spans on every node,
//     1-pass literal decoding, multi-error recovery, check-free AST walker, and `par for` walk.

// Function modifier bitmask (FnDecl.mods)
const MOD_INLINE:     u32 = 1;
const MOD_CHECKFREE:  u32 = 2;
const MOD_ABORTFREE:  u32 = 4;
const MOD_TRUSTED:    u32 = 8;
const MOD_DEPRECATED: u32 = 16;
const MOD_PURE:       u32 = 32;
const MOD_CORO:       u32 = 64;
const MOD_RECURSIVE:  u32 = 128;
const MOD_SIMD:       u32 = 256;
const MOD_EXTERN:     u32 = 512;
const MOD_EXPORT:     u32 = 1024;
const MOD_THREAD_FN:  u32 = 2048;

// FieldDecl.flags
const FIELD_LET:   u8 = 1;
const FIELD_CONST: u8 = 2;
const FIELD_PAD:   u8 = 4;

// Param.flags
const PARAM_VAR:      u8 = 1;
const PARAM_DISTINCT: u8 = 2;

// VarDecl.flags
const VAR_LET:            u8 = 1;
const VAR_VAR:            u8 = 2;
const VAR_REDUCE:         u8 = 4;
const VAR_CONST:          u8 = 8;
const VAR_REUSABLE:       u8 = 16;
const VAR_REUSABLE_SLICE: u8 = 32;
const VAR_DOTASSIGN:      u8 = 64;

// ForExpr.flags
const FOR_PAR:   u8 = 1;
const FOR_SIMD:  u8 = 2;
const FOR_RANGE: u8 = 4;

// ConstFor.kind
const CFOR_STMT: u8 = 0;
const CFOR_INIT: u8 = 1;
const CFOR_ARMS: u8 = 2;

// Clause.kind
const CL_YIELD:          u8 = 1;
const CL_RESUME:         u8 = 2;
const CL_REQUIRES:       u8 = 3;
const CL_ENSURES:        u8 = 4;
const CL_EXTERN_SYM:     u8 = 5;
const CL_EXPORT_SYM:     u8 = 6;
const CL_DEPRECATED_MSG: u8 = 7;

// ArrayLit.kind
const ARR_ELEMS:  u8 = 0;
const ARR_REPEAT: u8 = 1;
const ARR_CAP:    u8 = 2;

// Primitive & width storage tags (TypeNode.sub)
const PRIM_BOOL:   u8 = 1;
const PRIM_VARINT: u8 = 2;
const PRIM_I8:     u8 = 3;
const PRIM_I16:    u8 = 4;
const PRIM_I32:    u8 = 5;
const PRIM_I64:    u8 = 6;
const PRIM_U8:     u8 = 7;
const PRIM_U16:    u8 = 8;
const PRIM_U32:    u8 = 9;
const PRIM_U64:    u8 = 10;
const PRIM_F32:    u8 = 11;
const PRIM_F64:    u8 = 12;

// Type qualifier bits (TypeNode.sub when kind == TY_QUAL)
const QUAL_CONST:  u8 = 1;
const QUAL_LINEAR: u8 = 2;

// TypeNode.kind
const TY_PRIM:           u8 = 1;
const TY_NAMED:          u8 = 2;
const TY_GENERIC_APP:    u8 = 3;
const TY_FN:             u8 = 4;
const TY_FN_SIG:         u8 = 5;
const TY_FN_RET:         u8 = 6;
const TY_TUPLE:          u8 = 7;
const TY_ARR_VAR:        u8 = 8;
const TY_SLICE:          u8 = 9;
const TY_ARR_FIXED:      u8 = 10;
const TY_ARR_VAR_WIDTH:  u8 = 11;
const TY_ARR_LIMITED:    u8 = 12;
const TY_ARR_GROW:       u8 = 13;
const TY_ARR_GROWSHRINK: u8 = 14;
const TY_REF:            u8 = 15;
const TY_REL_REF:        u8 = 16;
const TY_POOL_REF:       u8 = 17;
const TY_OPT:            u8 = 18;
const TY_VARMODE:        u8 = 19;
const TY_VARIANT:        u8 = 20;
const TY_INDEX_IN:       u8 = 21;
const TY_INDEX_IN_OPT:   u8 = 22;
const TY_INDEX_UPTO:     u8 = 23;
const TY_QUAL:           u8 = 24;

enum GNode {
    Ident        { start: u32, len: u32 },
    Scoped       { ns_start: u32, ns_len: u32, name_start: u32, name_len: u32, start: u32, end: u32 },
    IntLit       { start: u32, len: u32, val: u64, uns: bool },
    FltLit       { start: u32, len: u32, val: f64 },
    StrLit       { start: u32, len: u32, str_off: u32, str_len: u32, multiline: bool },
    BoolLit      { val: bool, start: u32, end: u32 },
    NullLit      { start: u32, end: u32 },
    SelfLit      { start: u32, end: u32 },
    Wildcard     { start: u32, end: u32 },
    ErrorNode    { start: u32, end: u32 },
    Binary       { op: i32, lhs: const GNode..&<u32>, rhs: const GNode..&<u32>, start: u32, end: u32 },
    Unary        { op: i32, expr: const GNode..&<u32>, start: u32, end: u32 },
    RangeExpr    { lo: const GNode..&<u32>, hi: const GNode..&<u32>, start: u32, end: u32 },
    Call         { callee: const GNode..&<u32>, args: const GNode..&<u32>?, trailing: const GNode..&<u32>?, start: u32, end: u32 },
    GenericInst  { callee: const GNode..&<u32>, ty_args: const GNode..&<u32>?, start: u32, end: u32 },
    Index        { obj: const GNode..&<u32>, idx: const GNode..&<u32>, start: u32, end: u32 },
    Slice        { obj: const GNode..&<u32>, lo: const GNode..&<u32>?, hi: const GNode..&<u32>?, start: u32, end: u32 },
    Field        { obj: const GNode..&<u32>, name_start: u32, name_len: u32, start: u32, end: u32 },
    Cast         { expr: const GNode..&<u32>, ty: const GNode..&<u32>, unchecked: bool, start: u32, end: u32 },
    FieldInit    { name: const GNode..&<u32>?, val: const GNode..&<u32>, start: u32, end: u32 },
    StructLit    { name: const GNode..&<u32>, inits: const GNode..&<u32>?, has_rest: bool, start: u32, end: u32 },
    ArrayLit     { elems: const GNode..&<u32>?, repeat_cnt: const GNode..&<u32>?, kind: u8, start: u32, end: u32 },
    FnVal        { params: const GNode..&<u32>?, body: const GNode..&<u32>?, start: u32, end: u32 },
    Block        { stmts: const GNode..&<u32>?, tail: const GNode..&<u32>?, is_early: bool, start: u32, end: u32 },
    IfExpr       { cond: const GNode..&<u32>, then_b: const GNode..&<u32>, else_b: const GNode..&<u32>?, start: u32, end: u32 },
    WhileExpr    { cond: const GNode..&<u32>, body: const GNode..&<u32>, start: u32, end: u32 },
    LoopExpr     { body: const GNode..&<u32>, start: u32, end: u32 },
    ForBinder    { name: const GNode..&<u32>, ty: const GNode..&<u32>?, by_ref: bool, start: u32, end: u32 },
    ForExpr      { binders: const GNode..&<u32>, iter: const GNode..&<u32>, range_hi: const GNode..&<u32>?, body: const GNode..&<u32>, flags: u8, start: u32, end: u32 },
    MatchExpr    { val: const GNode..&<u32>, arms: const GNode..&<u32>?, start: u32, end: u32 },
    MatchArm     { pat: const GNode..&<u32>, body: const GNode..&<u32>, start: u32, end: u32 },
    PatVariant   { variant: const GNode..&<u32>, binder: const GNode..&<u32>, by_ref: bool, start: u32, end: u32 },
    GuardStmt    { cond: const GNode..&<u32>, alt: const GNode..&<u32>?, start: u32, end: u32 },
    DeferStmt    { body: const GNode..&<u32>, start: u32, end: u32 },
    AssignStmt   { op: i32, lhs: const GNode..&<u32>, rhs: const GNode..&<u32>, start: u32, end: u32 },
    IncDecStmt   { op: i32, expr: const GNode..&<u32>, start: u32, end: u32 },
    ReturnStmt   { val: const GNode..&<u32>?, target: const GNode..&<u32>?, start: u32, end: u32 },
    BreakStmt    { val: const GNode..&<u32>?, start: u32, end: u32 },
    ContinueStmt { start: u32, end: u32 },
    YieldStmt    { val: const GNode..&<u32>?, as_binders: const GNode..&<u32>?, start: u32, end: u32 },
    ConstForHead { binders: const GNode..&<u32>, source: const GNode..&<u32>, source_args: const GNode..&<u32>?, start: u32, end: u32 },
    ConstFor     { head: const GNode..&<u32>, body: const GNode..&<u32>, kind: u8, start: u32, end: u32 },
    ConstIf      { cond: const GNode..&<u32>, then_b: const GNode..&<u32>, else_b: const GNode..&<u32>?, start: u32, end: u32 },
    ConstAssert  { cond: const GNode..&<u32>, msg: const GNode..&<u32>, start: u32, end: u32 },
    TypeNode     { kind: u8, sub: u8, inner: const GNode..&<u32>?, extra: const GNode..&<u32>?, start: u32, end: u32 },
    TyParam      { name: const GNode..&<u32>, bound: const GNode..&<u32>?, is_int: bool, start: u32, end: u32 },
    Param        { name: const GNode..&<u32>, ty: const GNode..&<u32>?, default_val: const GNode..&<u32>?, flags: u8, start: u32, end: u32 },
    NamedRet     { name: const GNode..&<u32>?, ty: const GNode..&<u32>, start: u32, end: u32 },
    Clause       { kind: u8, val: const GNode..&<u32>, start: u32, end: u32 },
    FnMods       { bits: u32, clauses: const GNode..&<u32>?, start: u32, end: u32 },
    FieldDecl    { name: const GNode..&<u32>?, ty: const GNode..&<u32>?, default_val: const GNode..&<u32>?, flags: u8, start: u32, end: u32 },
    EnumVariant  { name: const GNode..&<u32>, fields: const GNode..&<u32>?, start: u32, end: u32 },
    VarDecl      { names: const GNode..&<u32>, ty: const GNode..&<u32>?, init: const GNode..&<u32>?, flags: u8, start: u32, end: u32 },
    FnDecl       { name: const GNode..&<u32>, ty_params: const GNode..&<u32>?, params: const GNode..&<u32>?, ret: const GNode..&<u32>?, body: const GNode..&<u32>?, coro: const GNode..&<u32>?, contracts: const GNode..&<u32>?, attr_clauses: const GNode..&<u32>?, mods: u32, start: u32, end: u32 },
    StructDecl   { name: const GNode..&<u32>, ty_params: const GNode..&<u32>?, fields: const GNode..&<u32>?, is_root: bool, start: u32, end: u32 },
    EnumDecl     { name: const GNode..&<u32>, ty_params: const GNode..&<u32>?, variants: const GNode..&<u32>?, start: u32, end: u32 },
    TypeAlias    { name: const GNode..&<u32>, ty: const GNode..&<u32>, start: u32, end: u32 },
    ImportDecl   { path: const GNode..&<u32>, pkg: const GNode..&<u32>?, is_relative: bool, start: u32, end: u32 },
    NsDecl       { name: const GNode..&<u32>, alias_target: const GNode..&<u32>?, start: u32, end: u32 },
    ExternBlk    { abi: const GNode..&<u32>, members: const GNode..&<u32>?, start: u32, end: u32 },
    List         { item: const GNode..&<u32>, next: const GNode..&<u32>?, start: u32, end: u32 },
}

struct Diagnostic {
    start:      u32       = 0,
    end:        u32       = 0,
    line:       u32       = 0,
    col:        u32       = 0,
    msg:        u8[..128] = "",
    note_start: u32       = 0,
    note_line:  u32       = 0,
    note_col:   u32       = 0,
    note_msg:   u8[..64]  = "",
}

struct DecInt {
    start: u32  = 0,
    len:   u32  = 0,
    val:   u64  = 0,
    uns:   bool = false,
}

struct DecFlt {
    start: u32 = 0,
    len:   u32 = 0,
    val:   f64 = 0.0,
}

struct DecStr {
    start:     u32  = 0,
    len:       u32  = 0,
    str_off:   u32  = 0,
    str_len:   u32  = 0,
    multiline: bool = false,
}

root struct GooseAst {
    nodes:       GNode..[>..]       = [],
    roots:       const GNode..&[>..]= [],
    decls:       i32                = 0,
    diagnostics: Diagnostic[>..]    = [],
    str_buf:     u8[>..]            = [],
    dec_ints:    DecInt[>..]        = [],
    dec_flts:    DecFlt[>..]        = [],
    dec_strs:    DecStr[>..]        = [],
}

fn goose_reset(ctx: GooseAst&) {
    ctx.nodes.clear();
    ctx.roots.clear();
    ctx.decls = 0;
    ctx.diagnostics.clear();
    ctx.str_buf.clear();
    ctx.dec_ints.clear();
    ctx.dec_flts.clear();
    ctx.dec_strs.clear();
}

inline fn mk_int_node(ctx: GooseAst&, idx: u32) -> GNode..&, u32, u32 {
    let d = ctx.dec_ints[idx];
    return ctx.nodes.push(GNode.IntLit { start: d.start, len: d.len, val: d.val, uns: d.uns }), d.start, d.start + d.len;
}

inline fn mk_flt_node(ctx: GooseAst&, idx: u32) -> GNode..&, u32, u32 {
    let d = ctx.dec_flts[idx];
    return ctx.nodes.push(GNode.FltLit { start: d.start, len: d.len, val: d.val }), d.start, d.start + d.len;
}

inline fn mk_str_node(ctx: GooseAst&, idx: u32) -> GNode..&, u32, u32 {
    let d = ctx.dec_strs[idx];
    return ctx.nodes.push(GNode.StrLit { start: d.start, len: d.len, str_off: d.str_off, str_len: d.str_len, multiline: d.multiline }), d.start, d.start + d.len;
}

inline fn prim_len(p: u8) -> u32 {
    if p == PRIM_I8 || p == PRIM_U8 { return 2; }
    if p == PRIM_BOOL { return 4; }
    if p == PRIM_VARINT { return 6; }
    return 3;
}

inline fn fn_mod_len(b: u32) -> u32 {
    if b == MOD_INLINE { return 6; }
    if b == MOD_TRUSTED { return 7; }
    return 9;
}

inline fn str_lit_text(ctx: const GooseAst&, n: const GNode..&) -> const u8[:] {
    match n {
        StrLit &x => {
            let e = x.str_off + x.str_len;
            if e <= ctx.str_buf.len { return ctx.str_buf[x.str_off..e]; }
            return "";
        },
        _ => "",
    }
}

checkfree fn node_start(n: const GNode..&) -> u32 {
    match n {
        Ident &x        => x.start,
        Scoped &x       => x.start,
        IntLit &x       => x.start,
        FltLit &x       => x.start,
        StrLit &x       => x.start,
        BoolLit &x      => x.start,
        NullLit &x      => x.start,
        SelfLit &x      => x.start,
        Wildcard &x     => x.start,
        ErrorNode &x    => x.start,
        Binary &x       => x.start,
        Unary &x        => x.start,
        RangeExpr &x    => x.start,
        Call &x         => x.start,
        GenericInst &x  => x.start,
        Index &x        => x.start,
        Slice &x        => x.start,
        Field &x        => x.start,
        Cast &x         => x.start,
        FieldInit &x    => x.start,
        StructLit &x    => x.start,
        ArrayLit &x     => x.start,
        FnVal &x        => x.start,
        Block &x        => x.start,
        IfExpr &x       => x.start,
        WhileExpr &x    => x.start,
        LoopExpr &x     => x.start,
        ForBinder &x    => x.start,
        ForExpr &x      => x.start,
        MatchExpr &x    => x.start,
        MatchArm &x     => x.start,
        PatVariant &x   => x.start,
        GuardStmt &x    => x.start,
        DeferStmt &x    => x.start,
        AssignStmt &x   => x.start,
        IncDecStmt &x   => x.start,
        ReturnStmt &x   => x.start,
        BreakStmt &x    => x.start,
        ContinueStmt &x => x.start,
        YieldStmt &x    => x.start,
        ConstForHead &x => x.start,
        ConstFor &x     => x.start,
        ConstIf &x      => x.start,
        ConstAssert &x  => x.start,
        TypeNode &x     => x.start,
        TyParam &x      => x.start,
        Param &x        => x.start,
        NamedRet &x     => x.start,
        Clause &x       => x.start,
        FnMods &x       => x.start,
        FieldDecl &x    => x.start,
        EnumVariant &x  => x.start,
        VarDecl &x      => x.start,
        FnDecl &x       => x.start,
        StructDecl &x   => x.start,
        EnumDecl &x     => x.start,
        TypeAlias &x    => x.start,
        ImportDecl &x   => x.start,
        NsDecl &x       => x.start,
        ExternBlk &x    => x.start,
        List &x         => x.start,
    }
}

checkfree fn node_end(n: const GNode..&) -> u32 {
    match n {
        Ident &x        => x.start + x.len,
        Scoped &x       => x.end,
        IntLit &x       => x.start + x.len,
        FltLit &x       => x.start + x.len,
        StrLit &x       => x.start + x.len,
        BoolLit &x      => x.end,
        NullLit &x      => x.end,
        SelfLit &x      => x.end,
        Wildcard &x     => x.end,
        ErrorNode &x    => x.end,
        Binary &x       => x.end,
        Unary &x        => x.end,
        RangeExpr &x    => x.end,
        Call &x         => x.end,
        GenericInst &x  => x.end,
        Index &x        => x.end,
        Slice &x        => x.end,
        Field &x        => x.end,
        Cast &x         => x.end,
        FieldInit &x    => x.end,
        StructLit &x    => x.end,
        ArrayLit &x     => x.end,
        FnVal &x        => x.end,
        Block &x        => x.end,
        IfExpr &x       => x.end,
        WhileExpr &x    => x.end,
        LoopExpr &x     => x.end,
        ForBinder &x    => x.end,
        ForExpr &x      => x.end,
        MatchExpr &x    => x.end,
        MatchArm &x     => x.end,
        PatVariant &x   => x.end,
        GuardStmt &x    => x.end,
        DeferStmt &x    => x.end,
        AssignStmt &x   => x.end,
        IncDecStmt &x   => x.end,
        ReturnStmt &x   => x.end,
        BreakStmt &x    => x.end,
        ContinueStmt &x => x.end,
        YieldStmt &x    => x.end,
        ConstForHead &x => x.end,
        ConstFor &x     => x.end,
        ConstIf &x      => x.end,
        ConstAssert &x  => x.end,
        TypeNode &x     => x.end,
        TyParam &x      => x.end,
        Param &x        => x.end,
        NamedRet &x     => x.end,
        Clause &x       => x.end,
        FnMods &x       => x.end,
        FieldDecl &x    => x.end,
        EnumVariant &x  => x.end,
        VarDecl &x      => x.end,
        FnDecl &x       => x.end,
        StructDecl &x   => x.end,
        EnumDecl &x     => x.end,
        TypeAlias &x    => x.end,
        ImportDecl &x   => x.end,
        NsDecl &x       => x.end,
        ExternBlk &x    => x.end,
        List &x         => x.end,
    }
}

checkfree inline fn node_span(n: const GNode..&) -> u32, u32 {
    return node_start(n), node_end(n);
}

inline fn node_text(src: const u8[:], n: const GNode..&) -> const u8[:] {
    let s = node_start(n);
    let e = node_end(n);
    if s <= e && e <= src.len { return src[s..e]; }
    return "";
}

checkfree fn opt_start(n: const GNode..?, fallback: u32) -> u32 {
    guard n else { return fallback; }
    return node_start(n);
}

checkfree fn opt_end(n: const GNode..?, fallback: u32) -> u32 {
    guard n else { return fallback; }
    return node_end(n);
}

checkfree inline fn walk_opt(n: const GNode..?) -> u64 {
    guard n else { return 0; }
    return walk_goose(n);
}

checkfree recursive fn walk_goose(n: const GNode..&) -> u64 {
    match n {
        Ident &x        => 1 + (x.len as u64) * 3,
        Scoped &x       => 2 + (x.ns_len as u64) * 5 + (x.name_len as u64) * 7,
        IntLit &x       => 3 + (x.len as u64) * 11 + x.val,
        FltLit &x       => 4 + (x.len as u64) * 13,
        StrLit &x       => 5 + (x.str_len as u64) * 17,
        BoolLit &x      => if x.val { 6 } else { 7 },
        NullLit &x      => 8 + (x.start as u64),
        SelfLit &x      => 9 + (x.start as u64),
        Wildcard &x     => 10 + (x.start as u64),
        ErrorNode &x    => 60 + (x.start as u64),
        Binary &x       => 11 + (x.op as u64) + walk_goose(x.lhs) * 3 + walk_goose(x.rhs) * 5,
        Unary &x        => 12 + (x.op as u64) + walk_goose(x.expr) * 3,
        RangeExpr &x    => 61 + walk_goose(x.lo) * 3 + walk_goose(x.hi) * 5,
        Call &x         => 13 + walk_goose(x.callee) * 3 + walk_opt(x.args) * 5 + walk_opt(x.trailing) * 7,
        GenericInst &x  => 62 + walk_goose(x.callee) * 3 + walk_opt(x.ty_args) * 5,
        Index &x        => 14 + walk_goose(x.obj) * 3 + walk_goose(x.idx) * 5,
        Slice &x        => 15 + walk_goose(x.obj) * 3 + walk_opt(x.lo) * 5 + walk_opt(x.hi) * 7,
        Field &x        => 16 + walk_goose(x.obj) * 3 + (x.name_len as u64) * 5,
        Cast &x         => 17 + walk_goose(x.expr) * 3 + walk_goose(x.ty) * 5,
        FieldInit &x    => 63 + walk_opt(x.name) * 3 + walk_goose(x.val) * 5,
        StructLit &x    => 18 + walk_goose(x.name) * 3 + walk_opt(x.inits) * 5,
        ArrayLit &x     => 19 + (x.kind as u64) + walk_opt(x.elems) * 3 + walk_opt(x.repeat_cnt) * 5,
        FnVal &x        => 20 + walk_opt(x.params) * 3 + walk_opt(x.body) * 5,
        Block &x        => 21 + (if x.is_early { 1 } else { 0 }) + walk_opt(x.stmts) * 3 + walk_opt(x.tail) * 5,
        IfExpr &x       => 22 + walk_goose(x.cond) * 3 + walk_goose(x.then_b) * 5 + walk_opt(x.else_b) * 7,
        WhileExpr &x    => 23 + walk_goose(x.cond) * 3 + walk_goose(x.body) * 5,
        LoopExpr &x     => 24 + walk_goose(x.body) * 3,
        ForBinder &x    => 64 + walk_goose(x.name) * 3 + walk_opt(x.ty) * 5,
        ForExpr &x      => 25 + (x.flags as u64) + walk_goose(x.binders) * 2 + walk_goose(x.iter) * 3 + walk_opt(x.range_hi) * 5 + walk_goose(x.body) * 7,
        MatchExpr &x    => 26 + walk_goose(x.val) * 3 + walk_opt(x.arms) * 5,
        MatchArm &x     => 27 + walk_goose(x.pat) * 3 + walk_goose(x.body) * 5,
        PatVariant &x   => 65 + walk_goose(x.variant) * 3 + walk_goose(x.binder) * 5,
        GuardStmt &x    => 28 + walk_goose(x.cond) * 3 + walk_opt(x.alt) * 5,
        DeferStmt &x    => 29 + walk_goose(x.body) * 3,
        AssignStmt &x   => 30 + (x.op as u64) + walk_goose(x.lhs) * 3 + walk_goose(x.rhs) * 5,
        IncDecStmt &x   => 31 + (x.op as u64) + walk_goose(x.expr) * 3,
        ReturnStmt &x   => 32 + walk_opt(x.val) * 3 + walk_opt(x.target) * 5,
        BreakStmt &x    => 33 + walk_opt(x.val) * 3,
        ContinueStmt &x => 34 + (x.start as u64),
        YieldStmt &x    => 35 + walk_opt(x.val) * 3 + walk_opt(x.as_binders) * 5,
        ConstForHead &x => 66 + walk_goose(x.binders) * 3 + walk_goose(x.source) * 5 + walk_opt(x.source_args) * 7,
        ConstFor &x     => 36 + (x.kind as u64) + walk_goose(x.head) * 3 + walk_goose(x.body) * 5,
        ConstIf &x      => 37 + walk_goose(x.cond) * 3 + walk_goose(x.then_b) * 5 + walk_opt(x.else_b) * 7,
        ConstAssert &x  => 38 + walk_goose(x.cond) * 3 + walk_goose(x.msg) * 5,
        TypeNode &x     => 39 + (x.kind as u64) + (x.sub as u64) * 2 + walk_opt(x.inner) * 3 + walk_opt(x.extra) * 5,
        TyParam &x      => 67 + walk_goose(x.name) * 3 + walk_opt(x.bound) * 5,
        Param &x        => 68 + (x.flags as u64) + walk_goose(x.name) * 3 + walk_opt(x.ty) * 5 + walk_opt(x.default_val) * 7,
        NamedRet &x     => 69 + walk_opt(x.name) * 3 + walk_goose(x.ty) * 5,
        Clause &x       => 70 + (x.kind as u64) + walk_goose(x.val) * 3,
        FnMods &x       => 71 + (x.bits as u64) + walk_opt(x.clauses) * 3,
        FieldDecl &x    => 72 + (x.flags as u64) + walk_opt(x.name) * 3 + walk_opt(x.ty) * 5 + walk_opt(x.default_val) * 7,
        EnumVariant &x  => 73 + walk_goose(x.name) * 3 + walk_opt(x.fields) * 5,
        VarDecl &x      => 40 + (x.flags as u64) + walk_goose(x.names) * 3 + walk_opt(x.ty) * 5 + walk_opt(x.init) * 7,
        FnDecl &x       => 41 + (x.mods as u64) + walk_goose(x.name) * 3 + walk_opt(x.ty_params) * 5 + walk_opt(x.params) * 7 + walk_opt(x.ret) * 11 + walk_opt(x.body) * 13 + walk_opt(x.coro) * 17 + walk_opt(x.contracts) * 19 + walk_opt(x.attr_clauses) * 23,
        StructDecl &x   => 42 + walk_goose(x.name) * 3 + walk_opt(x.ty_params) * 5 + walk_opt(x.fields) * 7,
        EnumDecl &x     => 43 + walk_goose(x.name) * 3 + walk_opt(x.ty_params) * 5 + walk_opt(x.variants) * 7,
        TypeAlias &x    => 44 + walk_goose(x.name) * 3 + walk_goose(x.ty) * 5,
        ImportDecl &x   => 45 + walk_goose(x.path) * 3 + walk_opt(x.pkg) * 5,
        NsDecl &x       => 46 + walk_goose(x.name) * 3 + walk_opt(x.alias_target) * 5,
        ExternBlk &x    => 47 + walk_goose(x.abi) * 3 + walk_opt(x.members) * 5,
        List &x         => 48 + walk_goose(x.item) * 3 + walk_opt(x.next) * 5,
    }
}

fn par_walk_goose(roots: const (const GNode..&)[:], out: distinct u64[:]) {
    assert(out.len == roots.len);
    par for i in roots.len {
        out[i] = walk_goose(roots[i]);
    }
}
%}

%lex_ctx

%scan ws = ' ' | '\t' | '\n' | '\r'
%scan ident_cont = 'a'..'z' | 'A'..'Z' | '0'..'9' | '_'
%scan nl = '\n' | '\r'

%union {
    Span    { start: u32, len: u32 },
    Op      { op: i32 },
    Mod     { bits: u32, start: u32 },
    Node    { r: GNode..&, start: u32, end: u32 },
    OptNode { r: GNode..&?, start: u32, end: u32 },
}

%init { if false { gs_vals[0] = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: 0, end: 0 }), start: 0, end: 0 }; } }

// Literals & Identifiers
%token <Span> IDENT INTLIT FLTLIT STRLIT

// Multi-char & special punctuation
%token <Span> COLONCOLON DOTDOT TY_LT TY_GT LBRACE_FN INC DEC
%token <Span> '{' '}' '(' ')' '[' ']' ';' '-' '!' '~' '&' '?' '^' '.'
%token DOTASSIGN DOTEQ DOTNEQ
%token PLUSEQ MINUSEQ MULEQ DIVEQ MODEQ ANDEQ OREQ XOREQ SHLEQ SHREQ
%token EQ NEQ LTEQ GTEQ SHL SHR ANDAND OROR ARROW FATARROW

// Reserved keywords
%token <Span> KW_IMPORT KW_NAMESPACE KW_STRUCT KW_ENUM KW_TYPE KW_FN KW_THREADFN
%token <Span> KW_EXPORT KW_SIMD KW_RECURSIVE KW_LET KW_VAR KW_EXTERN KW_CONST
%token <Span> KW_PAD KW_REUSABLE KW_IF KW_ELSE KW_WHILE KW_FOR KW_IN KW_LOOP
%token <Span> KW_BLOCK KW_GUARD KW_MATCH KW_DEFER KW_RETURN KW_BREAK KW_CONTINUE
%token <Span> KW_AS KW_TRUE KW_FALSE KW_NULL KW_SELF
%token <Span> KW_TBOOL KW_TVARINT KW_TI8 KW_TI16 KW_TI32 KW_TI64
%token <Span> KW_TU8 KW_TU16 KW_TU32 KW_TU64 KW_TF32 KW_TF64

// Contextual & combined keywords (disambiguated by lexer 1-token lookahead)
%token <Span> KW_ROOT KW_PURE KW_CORO KW_PAR KW_REDUCE KW_FROM
%token <Mod>  KW_FN_MOD
%token <Span> KW_DEPRECATED KW_DISTINCT KW_LINEAR KW_UPTO
%token <Span> KW_YIELD_SIG KW_RESUME_SIG KW_REQUIRES KW_ENSURES KW_YIELD
%token <Span> KW_CONST_FOR KW_CONST_IF KW_CONST_ASSERT KW_EXTERN_BLK KW_SIMD_FOR

// Nonterminals
%type <Node>    top_item ns_decl import_decl import_path qual_name
%type <Node>    struct_decl enum_decl type_alias fn_decl extern_block var_decl
%type <Node>    field_list field_items field_decl enum_variant variant_items extern_member
%type <Node>    params param_items param_item ret_item fn_mods fn_mod
%type <Node>    ty ty_no_index postfix_ty index_ty storage_name
%type <Node>    block opt_block_body stmt stmt_no_semi block_expr
%type <Node>    expr expr_ns non_jump_expr val_expr val_expr_ns val_expr_stmt postfix_expr postfix_expr_ns postfix_no_trail
%type <Node>    primary_expr primary_expr_ns trailing_call
%type <Node>    fn_val fn_val_param fn_val_params
%type <Node>    if_expr while_expr loop_expr for_expr for_binders for_binder match_expr match_arm_item match_arm arm_items
%type <Node>    guard_stmt defer_stmt assign_stmt inc_stmt jump_expr yield_expr
%type <Node>    const_for_head ident_list const_for_stmt const_if_stmt const_if_tail const_assert_stmt
%type <Node>    init_list init_items init_item const_for_init const_if_init const_if_init_tail
%type <Node>    const_for_arms const_if_arms const_if_arms_tail
%type <Node>    pattern pat_list pat_elem pat_bound
%type <Node>    slice_bound array_lit_body
%type <Node>    ty_arg_list ty_param_list ty_param
%type <Node>    expr_list non_jump_expr_list val_expr_list qual_name_list ret_list
%type <OptNode> opt_top_items opt_stmts opt_fields opt_variants opt_extern_members
%type <OptNode> opt_params opt_args opt_ty_args opt_inits opt_arms opt_ty_list opt_ty_params
%type <OptNode> opt_var_ty opt_else opt_slice_bound opt_ret_spec opt_coro_clauses opt_contract_clauses
%type <OptNode> opt_fn_body opt_extern_sym opt_param_def
%type <Op>      assign_op
%type <Mod>     fn_kw opt_reusable var_kw for_prefix prim_ty unsigned_ty width_ty
%type <OptNode> opt_param_ty_opt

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
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | opt_top_items top_item
        {
            ctx.decls += 1;
            let st = (if $1.r { $1.start } else { $2.start });
            $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r, start: st, end: $2.end }), start: st, end: $2.end };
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
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | error ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ErrorNode { start: $2.start, end: $2.start + $2.len }), start: $2.start, end: $2.start + $2.len }; }
    ;

ns_decl:
      KW_NAMESPACE IDENT ';'
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.NsDecl { name: id, alias_target: null, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    | KW_NAMESPACE IDENT '=' IDENT ';'
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            let tgt = ctx.nodes.push(GNode.Ident { start: $4.start, len: $4.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.NsDecl { name: id, alias_target: tgt, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len };
        }
    ;

import_decl:
      KW_IMPORT import_path ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $2.r, pkg: null, is_relative: false, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | KW_IMPORT '.' import_path ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $3.r, pkg: null, is_relative: true, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | KW_IMPORT import_path KW_FROM STRLIT ';'
        {
            let pkg, _, _ = mk_str_node(ctx, $4.start);
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $2.r, pkg: pkg, is_relative: false, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len };
        }
    | KW_IMPORT '.' import_path KW_FROM STRLIT ';'
        {
            let pkg, _, _ = mk_str_node(ctx, $5.start);
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ImportDecl { path: $3.r, pkg: pkg, is_relative: true, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len };
        }
    ;

import_path:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | import_path '.' IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: id, next: $1.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    ;

qual_name:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | IDENT COLONCOLON IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Scoped { ns_start: $1.start, ns_len: $1.len, name_start: $3.start, name_len: $3.len, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | COLONCOLON IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Scoped { ns_start: 0, ns_len: 0, name_start: $2.start, name_len: $2.len, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len }; }
    ;

qual_name_list:
      qual_name
        { $$ = $1; }
    | qual_name_list ',' qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

// --- Declarations ---

struct_decl:
      KW_STRUCT qual_name opt_ty_params field_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructDecl { name: $2.r, ty_params: $3.r, fields: $4.r, is_root: false, start: $1.start, end: $4.end }), start: $1.start, end: $4.end }; }
    | KW_ROOT KW_STRUCT qual_name opt_ty_params field_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructDecl { name: $3.r, ty_params: $4.r, fields: $5.r, is_root: true, start: $1.start, end: $5.end }), start: $1.start, end: $5.end }; }
    ;

field_list:
      '{' opt_fields '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $2.r, tail: null, is_early: false, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    ;

opt_fields:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | field_items
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | field_items ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

field_items:
      field_decl
        { $$ = $1; }
    | field_items ',' field_decl
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

field_decl:
      IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: id, ty: $3.r, default_val: null, flags: 0, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
        }
    | IDENT ':' ty '=' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: id, ty: $3.r, default_val: $5.r, flags: 0, start: $1.start, end: $5.end }), start: $1.start, end: $5.end };
        }
    | KW_LET IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: id, ty: $4.r, default_val: null, flags: FIELD_LET, start: $1.start, end: $4.end }), start: $1.start, end: $4.end };
        }
    | KW_LET IDENT ':' ty '=' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: id, ty: $4.r, default_val: $6.r, flags: FIELD_LET, start: $1.start, end: $6.end }), start: $1.start, end: $6.end };
        }
    | KW_CONST IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: id, ty: $4.r, default_val: null, flags: FIELD_CONST, start: $1.start, end: $4.end }), start: $1.start, end: $4.end };
        }
    | KW_CONST IDENT ':' ty '=' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: id, ty: $4.r, default_val: $6.r, flags: FIELD_CONST, start: $1.start, end: $6.end }), start: $1.start, end: $6.end };
        }
    | KW_PAD
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: null, ty: null, default_val: null, flags: FIELD_PAD, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_PAD INTLIT
        {
            let sz, _, sze = mk_int_node(ctx, $2.start);
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldDecl { name: null, ty: null, default_val: sz, flags: FIELD_PAD, start: $1.start, end: sze }), start: $1.start, end: sze };
        }
    ;

enum_decl:
      KW_ENUM qual_name opt_ty_params '{' opt_variants '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.EnumDecl { name: $2.r, ty_params: $3.r, variants: $5.r, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len }; }
    ;

opt_variants:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | variant_items
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | variant_items ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

variant_items:
      enum_variant
        { $$ = $1; }
    | variant_items ',' enum_variant
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

enum_variant:
      IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.EnumVariant { name: id, fields: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len };
        }
    | IDENT field_list
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.EnumVariant { name: id, fields: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end };
        }
    ;

type_alias:
      KW_TYPE qual_name '=' ty ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeAlias { name: $2.r, ty: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    ;

opt_ty_params:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | TY_LT ty_param_list TY_GT
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
    | TY_LT ty_param_list ',' TY_GT
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
    ;

ty_param_list:
      ty_param
        { $$ = $1; }
    | ty_param_list ',' ty_param
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

ty_param:
      IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TyParam { name: id, bound: null, is_int: false, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len };
        }
    | IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TyParam { name: id, bound: $3.r, is_int: false, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
        }
    | KW_TI64 IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TyParam { name: id, bound: null, is_int: true, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len };
        }
    ;

fn_mods:
      fn_mod
        { $$ = $1; }
    | fn_mods fn_mod
        {
            var b1: u32 = 0;
            var c1: const GNode..? = null;
            var s1: u32 = 0;
            match $1.r {
                FnMods &x => { b1 = x.bits; c1 .= x.clauses; s1 = x.start; },
                _ => {},
            }
            var b2: u32 = 0;
            var c2: const GNode..? = null;
            var e2: u32 = 0;
            match $2.r {
                FnMods &x => { b2 = x.bits; c2 .= x.clauses; e2 = x.end; },
                _ => {},
            }
            var merged: const GNode..? = c1;
            if c2 {
                if merged {
                    merged .= ctx.nodes.push(GNode.List { item: c2, next: merged, start: s1, end: e2 });
                } else {
                    merged .= c2;
                }
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: b1 | b2, clauses: merged, start: s1, end: e2 }), start: s1, end: e2 };
        }
    ;

fn_mod:
      KW_FN_MOD
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: $1.bits, clauses: null, start: $1.start, end: $1.start + fn_mod_len($1.bits) }), start: $1.start, end: $1.start + fn_mod_len($1.bits) }; }
    | KW_SIMD
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_SIMD, clauses: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_RECURSIVE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_RECURSIVE, clauses: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_CORO
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_CORO, clauses: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_PURE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_PURE, clauses: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_DEPRECATED
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_DEPRECATED, clauses: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_DEPRECATED STRLIT
        {
            let s, _, se = mk_str_node(ctx, $2.start);
            let cl = ctx.nodes.push(GNode.Clause { kind: CL_DEPRECATED_MSG, val: s, start: $1.start, end: se });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_DEPRECATED, clauses: cl, start: $1.start, end: se }), start: $1.start, end: se };
        }
    | KW_EXPORT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_EXPORT, clauses: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_EXPORT STRLIT
        {
            let s, _, se = mk_str_node(ctx, $2.start);
            let cl = ctx.nodes.push(GNode.Clause { kind: CL_EXPORT_SYM, val: s, start: $1.start, end: se });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_EXPORT, clauses: cl, start: $1.start, end: se }), start: $1.start, end: se };
        }
    | KW_EXTERN
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_EXTERN, clauses: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_EXTERN STRLIT
        {
            let s, _, se = mk_str_node(ctx, $2.start);
            let cl = ctx.nodes.push(GNode.Clause { kind: CL_EXTERN_SYM, val: s, start: $1.start, end: se });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnMods { bits: MOD_EXTERN, clauses: cl, start: $1.start, end: se }), start: $1.start, end: se };
        }
    ;

fn_kw:
      KW_FN       { $$ = GsSym.Mod { bits: 0, start: $1.start }; }
    | KW_THREADFN { $$ = GsSym.Mod { bits: MOD_THREAD_FN, start: $1.start }; }
    ;

fn_decl:
      fn_kw qual_name opt_ty_params params opt_ret_spec opt_coro_clauses opt_contract_clauses opt_fn_body
        {
            let e = if $8.r { $8.end } else if $7.r { $7.end } else if $6.r { $6.end } else if $5.r { $5.end } else { $4.end };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl {
                name: $2.r, ty_params: $3.r, params: $4.r, ret: $5.r, body: $8.r,
                coro: $6.r, contracts: $7.r, attr_clauses: null, mods: $1.bits,
                start: $1.start, end: e,
            }), start: $1.start, end: e };
        }
    | fn_mods fn_kw qual_name opt_ty_params params opt_ret_spec opt_coro_clauses opt_contract_clauses opt_fn_body
        {
            var mbits: u32 = 0;
            var mcl: const GNode..? = null;
            var mst: u32 = $2.start;
            match $1.r {
                FnMods &x => { mbits = x.bits; mcl .= x.clauses; mst = x.start; },
                _ => {},
            }
            let e = if $9.r { $9.end } else if $8.r { $8.end } else if $7.r { $7.end } else if $6.r { $6.end } else { $5.end };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl {
                name: $3.r, ty_params: $4.r, params: $5.r, ret: $6.r, body: $9.r,
                coro: $7.r, contracts: $8.r, attr_clauses: mcl, mods: mbits | $2.bits,
                start: mst, end: e,
            }), start: mst, end: e };
        }
    ;

opt_ret_spec:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | ARROW ret_list
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
    ;

ret_list:
      ret_item
        { $$ = $1; }
    | ret_list ',' ret_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

ret_item:
      ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NamedRet { name: null, ty: $1.r, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    | IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.NamedRet { name: id, ty: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
        }
    ;

opt_coro_clauses:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | KW_YIELD_SIG ty
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.Clause { kind: CL_YIELD, val: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_RESUME_SIG ty
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.Clause { kind: CL_RESUME, val: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_YIELD_SIG ty KW_RESUME_SIG ty
        {
            let cy = ctx.nodes.push(GNode.Clause { kind: CL_YIELD, val: $2.r, start: $1.start, end: $2.end });
            let cr = ctx.nodes.push(GNode.Clause { kind: CL_RESUME, val: $4.r, start: $3.start, end: $4.end });
            $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: cr, next: cy, start: $1.start, end: $4.end }), start: $1.start, end: $4.end };
        }
    ;

opt_contract_clauses:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | opt_contract_clauses KW_REQUIRES expr_ns
        {
            let cl = ctx.nodes.push(GNode.Clause { kind: CL_REQUIRES, val: $3.r, start: $2.start, end: $3.end });
            let prev = $1.r;
            if prev {
                $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: cl, next: prev, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
            } else {
                $$ = GsSym.OptNode { r: cl, start: $2.start, end: $3.end };
            }
        }
    | opt_contract_clauses KW_ENSURES expr_ns
        {
            let cl = ctx.nodes.push(GNode.Clause { kind: CL_ENSURES, val: $3.r, start: $2.start, end: $3.end });
            let prev = $1.r;
            if prev {
                $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: cl, next: prev, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
            } else {
                $$ = GsSym.OptNode { r: cl, start: $2.start, end: $3.end };
            }
        }
    ;

opt_fn_body:
      block
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | ';'
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | '=' STRLIT ';'
        { let nd, st, en = mk_str_node(ctx, $2.start); $$ = GsSym.OptNode { r: nd, start: st, end: $3.start + $3.len }; }
    ;

extern_block:
      KW_EXTERN_BLK STRLIT '{' opt_extern_members '}'
        {
            let abi, _, _ = mk_str_node(ctx, $2.start);
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ExternBlk { abi: abi, members: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len };
        }
    ;

opt_extern_members:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | opt_extern_members extern_member
        {
            let st = (if $1.r { $1.start } else { $2.start });
            $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r, start: st, end: $2.end }), start: st, end: $2.end };
        }
    ;

extern_member:
      KW_FN qual_name opt_ty_params params opt_ret_spec opt_extern_sym ';'
        {
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl {
                name: $2.r, ty_params: $3.r, params: $4.r, ret: $5.r, body: $6.r,
                coro: null, contracts: null, attr_clauses: null, mods: MOD_EXTERN,
                start: $1.start, end: $7.start + $7.len,
            }), start: $1.start, end: $7.start + $7.len };
        }
    | KW_PURE KW_FN qual_name opt_ty_params params opt_ret_spec opt_extern_sym ';'
        {
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnDecl {
                name: $3.r, ty_params: $4.r, params: $5.r, ret: $6.r, body: $7.r,
                coro: null, contracts: null, attr_clauses: null, mods: MOD_EXTERN | MOD_PURE,
                start: $1.start, end: $8.start + $8.len,
            }), start: $1.start, end: $8.start + $8.len };
        }
    ;

opt_extern_sym:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | '=' STRLIT
        { let nd, st, en = mk_str_node(ctx, $2.start); $$ = GsSym.OptNode { r: nd, start: st, end: en }; }
    ;

params:
      '(' opt_params ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $2.r, tail: null, is_early: false, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    ;

opt_params:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | param_items
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | param_items ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

param_items:
      param_item
        { $$ = $1; }
    | param_items ',' param_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

param_item:
      IDENT opt_param_ty_opt opt_param_def
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            var ty: const GNode..? = $2.r;
            var fl: u8 = 0;
            if ty {
                match ty {
                    TypeNode &tn => {
                        if tn.kind == TY_QUAL && tn.sub == 4 {
                            fl = PARAM_DISTINCT;
                            ty .= tn.inner;
                        }
                    },
                    _ => {},
                }
            }
            let e = if $3.r { $3.end } else if $2.r { $2.end } else { $1.start + $1.len };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Param { name: id, ty: ty, default_val: $3.r, flags: fl, start: $1.start, end: e }), start: $1.start, end: e };
        }
    | KW_VAR IDENT opt_param_ty_opt opt_param_def
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            var ty: const GNode..? = $3.r;
            var fl: u8 = PARAM_VAR;
            if ty {
                match ty {
                    TypeNode &tn => {
                        if tn.kind == TY_QUAL && tn.sub == 4 {
                            fl |= PARAM_DISTINCT;
                            ty .= tn.inner;
                        }
                    },
                    _ => {},
                }
            }
            let e = if $4.r { $4.end } else if $3.r { $3.end } else { $2.start + $2.len };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Param { name: id, ty: ty, default_val: $4.r, flags: fl, start: $1.start, end: e }), start: $1.start, end: e };
        }
    ;

opt_param_ty_opt:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | ':' ty
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
    | ':' KW_DISTINCT ty
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.TypeNode { kind: TY_QUAL, sub: 4, inner: $3.r, extra: null, start: $2.start, end: $3.end }), start: $2.start, end: $3.end }; }
    ;

opt_param_def:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | '=' expr
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
    ;

var_decl:
      opt_reusable var_kw qual_name_list opt_var_ty ';'
        {
            let st = if $1.bits != 0 { $1.start } else { $2.start };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: $3.r, ty: $4.r, init: null, flags: ($1.bits | $2.bits) as! u8, start: st, end: $5.start + $5.len }), start: st, end: $5.start + $5.len };
        }
    | opt_reusable var_kw qual_name_list opt_var_ty '=' expr_list ';'
        {
            let st = if $1.bits != 0 { $1.start } else { $2.start };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: $3.r, ty: $4.r, init: $6.r, flags: ($1.bits | $2.bits) as! u8, start: st, end: $7.start + $7.len }), start: st, end: $7.start + $7.len };
        }
    | opt_reusable var_kw qual_name_list opt_var_ty DOTASSIGN expr_list ';'
        {
            let st = if $1.bits != 0 { $1.start } else { $2.start };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.VarDecl { names: $3.r, ty: $4.r, init: $6.r, flags: (($1.bits | $2.bits) as! u8) | VAR_DOTASSIGN, start: st, end: $7.start + $7.len }), start: st, end: $7.start + $7.len };
        }
    ;

opt_reusable:
      /* empty */
        { $$ = GsSym.Mod { bits: 0, start: 0 }; }
    | KW_REUSABLE
        { $$ = GsSym.Mod { bits: VAR_REUSABLE, start: $1.start }; }
    | KW_REUSABLE '[' ']'
        { $$ = GsSym.Mod { bits: VAR_REUSABLE_SLICE, start: $1.start }; }
    ;

var_kw:
      KW_LET             { $$ = GsSym.Mod { bits: VAR_LET, start: $1.start }; }
    | KW_VAR             { $$ = GsSym.Mod { bits: VAR_VAR, start: $1.start }; }
    | KW_REDUCE KW_VAR   { $$ = GsSym.Mod { bits: VAR_REDUCE | VAR_VAR, start: $1.start }; }
    | KW_CONST           { $$ = GsSym.Mod { bits: VAR_CONST, start: $1.start }; }
    ;

opt_var_ty:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | ':' ty
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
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
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_QUAL, sub: QUAL_CONST, inner: $2.r, extra: null, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_LINEAR postfix_ty %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_QUAL, sub: QUAL_LINEAR, inner: $2.r, extra: null, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_LINEAR KW_CONST postfix_ty %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_QUAL, sub: QUAL_LINEAR | QUAL_CONST, inner: $3.r, extra: null, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

prim_ty:
      KW_TBOOL   { $$ = GsSym.Mod { bits: PRIM_BOOL, start: $1.start }; }
    | KW_TVARINT { $$ = GsSym.Mod { bits: PRIM_VARINT, start: $1.start }; }
    | KW_TI8     { $$ = GsSym.Mod { bits: PRIM_I8, start: $1.start }; }
    | KW_TI16    { $$ = GsSym.Mod { bits: PRIM_I16, start: $1.start }; }
    | KW_TI32    { $$ = GsSym.Mod { bits: PRIM_I32, start: $1.start }; }
    | KW_TI64    { $$ = GsSym.Mod { bits: PRIM_I64, start: $1.start }; }
    | KW_TF32    { $$ = GsSym.Mod { bits: PRIM_F32, start: $1.start }; }
    | KW_TF64    { $$ = GsSym.Mod { bits: PRIM_F64, start: $1.start }; }
    ;

unsigned_ty:
      KW_TU8  { $$ = GsSym.Mod { bits: PRIM_U8, start: $1.start }; }
    | KW_TU16 { $$ = GsSym.Mod { bits: PRIM_U16, start: $1.start }; }
    | KW_TU32 { $$ = GsSym.Mod { bits: PRIM_U32, start: $1.start }; }
    | KW_TU64 { $$ = GsSym.Mod { bits: PRIM_U64, start: $1.start }; }
    ;

width_ty:
      unsigned_ty { $$ = $1; }
    | KW_TVARINT  { $$ = GsSym.Mod { bits: PRIM_VARINT, start: $1.start }; }
    ;

postfix_ty:
      prim_ty
        {
            let pb = $1.bits as! u8;
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_PRIM, sub: pb, inner: null, extra: null, start: $1.start, end: $1.start + prim_len(pb) }), start: $1.start, end: $1.start + prim_len(pb) };
        }
    | unsigned_ty %prec TY_DONE
        {
            let pb = $1.bits as! u8;
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_PRIM, sub: pb, inner: null, extra: null, start: $1.start, end: $1.start + prim_len(pb) }), start: $1.start, end: $1.start + prim_len(pb) };
        }
    | qual_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_NAMED, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    | qual_name TY_LT ty_arg_list TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_GENERIC_APP, sub: 0, inner: $1.r, extra: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | qual_name TY_LT ty_arg_list ',' TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_GENERIC_APP, sub: 0, inner: $1.r, extra: $3.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    | KW_FN %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_FN, sub: 0, inner: null, extra: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_FN '(' opt_ty_list ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_FN_SIG, sub: 0, inner: $3.r, extra: null, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | KW_FN '(' opt_ty_list ')' ARROW ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_FN_RET, sub: 0, inner: $3.r, extra: $6.r, start: $1.start, end: $6.end }), start: $1.start, end: $6.end }; }
    | '(' ty ')'
        { $$ = $2; }
    | '(' ty ',' ty_arg_list ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_TUPLE, sub: 0, inner: $2.r, extra: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    | '(' ty ',' ty_arg_list ',' ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_TUPLE, sub: 0, inner: $2.r, extra: $4.r, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len }; }
    | postfix_ty '[' ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_ARR_VAR, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | postfix_ty '[' ':' ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_SLICE, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_ty '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_ARR_FIXED, sub: 0, inner: $1.r, extra: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_ty '[' width_ty ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_ARR_VAR_WIDTH, sub: $3.bits as! u8, inner: $1.r, extra: null, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_ty '[' DOTDOT ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_ARR_LIMITED, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_ty '[' DOTDOT expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_ARR_LIMITED, sub: 0, inner: $1.r, extra: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    | postfix_ty '[' '>' DOTDOT ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_ARR_GROW, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    | postfix_ty '[' '>' DOTDOT '<' ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_ARR_GROWSHRINK, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len }; }
    | postfix_ty '&' %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_REF, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len }; }
    | postfix_ty '&' TY_LT width_ty TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_REL_REF, sub: $4.bits as! u8, inner: $1.r, extra: null, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    | postfix_ty '&' TY_LT width_ty KW_IN storage_name TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_POOL_REF, sub: $4.bits as! u8, inner: $1.r, extra: $6.r, start: $1.start, end: $7.start + $7.len }), start: $1.start, end: $7.start + $7.len }; }
    | postfix_ty '?'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_OPT, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len }; }
    | postfix_ty DOTDOT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_VARMODE, sub: 0, inner: $1.r, extra: null, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len }; }
    | postfix_ty '.' IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_VARIANT, sub: 0, inner: $1.r, extra: id, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    ;

index_ty:
      unsigned_ty KW_IN storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_INDEX_IN, sub: $1.bits as! u8, inner: $3.r, extra: null, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | unsigned_ty KW_IN '?' storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_INDEX_IN_OPT, sub: $1.bits as! u8, inner: $4.r, extra: null, start: $1.start, end: $4.end }), start: $1.start, end: $4.end }; }
    | unsigned_ty KW_UPTO storage_name %prec TY_DONE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_INDEX_UPTO, sub: $1.bits as! u8, inner: $3.r, extra: null, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | KW_CONST unsigned_ty KW_IN storage_name %prec TY_DONE
        {
            let inner = ctx.nodes.push(GNode.TypeNode { kind: TY_INDEX_IN, sub: $2.bits as! u8, inner: $4.r, extra: null, start: $2.start, end: $4.end });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_QUAL, sub: QUAL_CONST, inner: inner, extra: null, start: $1.start, end: $4.end }), start: $1.start, end: $4.end };
        }
    | KW_CONST unsigned_ty KW_IN '?' storage_name %prec TY_DONE
        {
            let inner = ctx.nodes.push(GNode.TypeNode { kind: TY_INDEX_IN_OPT, sub: $2.bits as! u8, inner: $5.r, extra: null, start: $2.start, end: $5.end });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_QUAL, sub: QUAL_CONST, inner: inner, extra: null, start: $1.start, end: $5.end }), start: $1.start, end: $5.end };
        }
    | KW_CONST unsigned_ty KW_UPTO storage_name %prec TY_DONE
        {
            let inner = ctx.nodes.push(GNode.TypeNode { kind: TY_INDEX_UPTO, sub: $2.bits as! u8, inner: $4.r, extra: null, start: $2.start, end: $4.end });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.TypeNode { kind: TY_QUAL, sub: QUAL_CONST, inner: inner, extra: null, start: $1.start, end: $4.end }), start: $1.start, end: $4.end };
        }
    ;

storage_name:
      qual_name
        { $$ = $1; }
    | storage_name '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    ;

ty_arg_list:
      ty
        { $$ = $1; }
    | ty_arg_list ',' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

opt_ty_list:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | ty_arg_list
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | ty_arg_list ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

// --- Blocks & Statements ---

block:
      '{' opt_block_body '}'
        {
            var st: const GNode..? = null;
            var tl: const GNode..? = null;
            match $2.r {
                Block &b => { st .= b.stmts; tl .= b.tail; },
                _ => {},
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: st, tail: tl, is_early: false, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    ;

opt_block_body:
      /* empty */
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: null, tail: null, is_early: false, start: 0, end: 0 }), start: 0, end: 0 }; }
    | opt_stmts
        {
            let s = if $1.r { $1.start } else { 0 };
            let e = if $1.r { $1.end } else { 0 };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $1.r, tail: null, is_early: false, start: s, end: e }), start: s, end: e };
        }
    | opt_stmts val_expr_stmt
        {
            let s = (if $1.r { $1.start } else { $2.start });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $1.r, tail: $2.r, is_early: false, start: s, end: $2.end }), start: s, end: $2.end };
        }
    | opt_stmts yield_expr
        {
            let s = (if $1.r { $1.start } else { $2.start });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $1.r, tail: $2.r, is_early: false, start: s, end: $2.end }), start: s, end: $2.end };
        }
    | opt_stmts jump_expr
        {
            let s = (if $1.r { $1.start } else { $2.start });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $1.r, tail: $2.r, is_early: false, start: s, end: $2.end }), start: s, end: $2.end };
        }
    | val_expr_stmt
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: null, tail: $1.r, is_early: false, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    | yield_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: null, tail: $1.r, is_early: false, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    | jump_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: null, tail: $1.r, is_early: false, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    ;

opt_stmts:
      stmt
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | opt_stmts stmt
        {
            let st = (if $1.r { $1.start } else { $2.start });
            $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: $2.r, next: $1.r, start: st, end: $2.end }), start: st, end: $2.end };
        }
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
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | error ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ErrorNode { start: $2.start, end: $2.start + $2.len }), start: $2.start, end: $2.start + $2.len }; }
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
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.AssignStmt { op: $2.op, lhs: $1.r, rhs: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    ;

val_expr_list:
      val_expr_stmt
        { $$ = $1; }
    | val_expr_list ',' val_expr_stmt
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

inc_stmt:
      val_expr_stmt INC ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IncDecStmt { op: 1, expr: $1.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | val_expr_stmt DEC ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.IncDecStmt { op: 2, expr: $1.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    ;

guard_stmt:
      KW_GUARD expr_ns ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.GuardStmt { cond: $2.r, alt: null, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | KW_GUARD expr_ns KW_ELSE block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.GuardStmt { cond: $2.r, alt: $4.r, start: $1.start, end: $4.end }), start: $1.start, end: $4.end }; }
    ;

defer_stmt:
      KW_DEFER assign_stmt
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_DEFER inc_stmt
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_DEFER val_expr_stmt ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | KW_DEFER yield_expr ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | KW_DEFER jump_expr ';'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | KW_DEFER stmt_no_semi
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.DeferStmt { body: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    ;

// --- Compile-time const for / const if / const assert ---

const_for_head:
      KW_CONST_FOR TY_LT ident_list TY_GT KW_IN IDENT TY_LT opt_ty_list TY_GT
        {
            let src_id = ctx.nodes.push(GNode.Ident { start: $6.start, len: $6.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstForHead { binders: $3.r, source: src_id, source_args: $8.r, start: $1.start, end: $9.start + $9.len }), start: $1.start, end: $9.start + $9.len };
        }
    | KW_CONST_FOR TY_LT ident_list ',' TY_GT KW_IN IDENT TY_LT opt_ty_list TY_GT
        {
            let src_id = ctx.nodes.push(GNode.Ident { start: $7.start, len: $7.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstForHead { binders: $3.r, source: src_id, source_args: $9.r, start: $1.start, end: $10.start + $10.len }), start: $1.start, end: $10.start + $10.len };
        }
    | KW_CONST_FOR TY_LT ident_list TY_GT KW_IN '[' opt_args ']'
        {
            let arr = ctx.nodes.push(GNode.ArrayLit { elems: $7.r, repeat_cnt: null, kind: ARR_ELEMS, start: $6.start, end: $8.start + $8.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstForHead { binders: $3.r, source: arr, source_args: null, start: $1.start, end: $8.start + $8.len }), start: $1.start, end: $8.start + $8.len };
        }
    | KW_CONST_FOR TY_LT ident_list ',' TY_GT KW_IN '[' opt_args ']'
        {
            let arr = ctx.nodes.push(GNode.ArrayLit { elems: $8.r, repeat_cnt: null, kind: ARR_ELEMS, start: $7.start, end: $9.start + $9.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstForHead { binders: $3.r, source: arr, source_args: null, start: $1.start, end: $9.start + $9.len }), start: $1.start, end: $9.start + $9.len };
        }
    ;

ident_list:
      IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | ident_list ',' IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: id, next: $1.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    ;

const_for_stmt:
      const_for_head block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstFor { head: $1.r, body: $2.r, kind: CFOR_STMT, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    ;

const_if_stmt:
      KW_CONST_IF expr_ns block const_if_tail
        {
            let eb: const GNode..? = match $4.r { NullLit &x => null, _ => $4.r };
            let e = if eb { $4.end } else { $3.end };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $2.r, then_b: $3.r, else_b: eb, start: $1.start, end: e }), start: $1.start, end: e };
        }
    ;

const_if_tail:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: 0, end: 0 }), start: 0, end: 0 }; }
    | KW_ELSE block
        { $$ = $2; }
    | KW_ELSE KW_CONST_IF expr_ns block const_if_tail
        {
            let eb: const GNode..? = match $5.r { NullLit &x => null, _ => $5.r };
            let e = if eb { $5.end } else { $4.end };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $3.r, then_b: $4.r, else_b: eb, start: $2.start, end: e }), start: $2.start, end: e };
        }
    ;

const_assert_stmt:
      KW_CONST_ASSERT expr ',' STRLIT ';'
        {
            let msg, _, _ = mk_str_node(ctx, $4.start);
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstAssert { cond: $2.r, msg: msg, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len };
        }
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
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: $2.r, as_binders: null, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    ;

block_expr:
      if_expr       { $$ = $1; }
    | match_expr    { $$ = $1; }
    | while_expr    { $$ = $1; }
    | loop_expr     { $$ = $1; }
    | for_expr      { $$ = $1; }
    | KW_BLOCK block
        {
            var st: const GNode..? = null;
            var tl: const GNode..? = null;
            match $2.r {
                Block &b => { st .= b.stmts; tl .= b.tail; },
                _ => {},
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: st, tail: tl, is_early: true, start: $1.start, end: $2.end }), start: $1.start, end: $2.end };
        }
    | block         { $$ = $1; }
    ;

yield_expr:
      KW_YIELD %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null, as_binders: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_YIELD non_jump_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: $2.r, as_binders: null, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_YIELD KW_AS IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null, as_binders: id, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    | KW_YIELD KW_AS '(' ident_list ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null, as_binders: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    | KW_YIELD KW_AS '(' ident_list ',' ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.YieldStmt { val: null, as_binders: $4.r, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len }; }
    ;

jump_expr:
      KW_RETURN %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: null, target: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_RETURN KW_FROM qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: null, target: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | KW_RETURN non_jump_expr_list %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: $2.r, target: null, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_RETURN non_jump_expr_list KW_FROM qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ReturnStmt { val: $2.r, target: $4.r, start: $1.start, end: $4.end }), start: $1.start, end: $4.end }; }
    | KW_BREAK %prec JUMP_EMPTY
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BreakStmt { val: null, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_BREAK expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BreakStmt { val: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | KW_CONTINUE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ContinueStmt { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    ;

non_jump_expr_list:
      non_jump_expr
        { $$ = $1; }
    | non_jump_expr_list ',' non_jump_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

// Flat precedence-climbing binary expressions (ZERO unit reductions!)
val_expr:
      postfix_expr { $$ = $1; }
    | '-' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '!' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 2, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '~' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 3, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '&' val_expr %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 4, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | val_expr OROR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 1, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr ANDAND val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 2, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr EQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 3, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr NEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 4, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr DOTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 5, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr DOTNEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 6, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '<' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 7, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '>' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 8, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr LTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 9, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr GTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 10, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '|' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 11, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '^' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 12, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '&' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 13, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr SHL val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 14, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr SHR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 15, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '+' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 16, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '-' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 17, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '*' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 18, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '/' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 19, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr '%' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 20, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

val_expr_ns:
      postfix_expr_ns { $$ = $1; }
    | '-' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '!' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 2, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '~' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 3, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '&' val_expr_ns %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 4, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | val_expr_ns OROR val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 1, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns ANDAND val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 2, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns EQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 3, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns NEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 4, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns DOTEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 5, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns DOTNEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 6, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '<' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 7, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '>' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 8, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns LTEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 9, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns GTEQ val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 10, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '|' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 11, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '^' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 12, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '&' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 13, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns SHL val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 14, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns SHR val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 15, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '+' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 16, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '-' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 17, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '*' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 18, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '/' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 19, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_ns '%' val_expr_ns
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 20, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

val_expr_stmt:
      postfix_no_trail { $$ = $1; }
    | '-' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '!' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 2, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '~' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 3, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '&' val_expr_stmt %prec UNARY_PREC
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 4, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | val_expr_stmt OROR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 1, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt ANDAND val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 2, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt EQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 3, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt NEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 4, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt DOTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 5, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt DOTNEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 6, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '<' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 7, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '>' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 8, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt LTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 9, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt GTEQ val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 10, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '|' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 11, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '^' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 12, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '&' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 13, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt SHL val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 14, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt SHR val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 15, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '+' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 16, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '-' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 17, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '*' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 18, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '/' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 19, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | val_expr_stmt '%' val_expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Binary { op: 20, lhs: $1.r, rhs: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

postfix_no_trail:
      primary_expr { $$ = $1; }
    | postfix_no_trail '(' opt_args ')' %prec CALL_NO_BLOCK
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: null, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_no_trail TY_LT opt_ty_args TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.GenericInst { callee: $1.r, ty_args: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_no_trail '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Index { obj: $1.r, idx: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_no_trail '[' opt_slice_bound DOTDOT opt_slice_bound ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Slice { obj: $1.r, lo: $3.r, hi: $5.r, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len }; }
    | postfix_no_trail '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | postfix_no_trail KW_AS ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $3.r, unchecked: false, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | postfix_no_trail KW_AS '!' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $4.r, unchecked: true, start: $1.start, end: $4.end }), start: $1.start, end: $4.end }; }
    | postfix_no_trail init_list
        {
            var ins: const GNode..? = null;
            var hr = false;
            match $2.r {
                Block &b => { ins .= b.stmts; hr = b.is_early; },
                _ => {},
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructLit { name: $1.r, inits: ins, has_rest: hr, start: $1.start, end: $2.end }), start: $1.start, end: $2.end };
        }
    ;

postfix_expr:
      postfix_no_trail %prec TY_DONE { $$ = $1; }
    | trailing_call { $$ = $1; }
    | postfix_expr '(' opt_args ')' %prec CALL_NO_BLOCK
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: null, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_expr TY_LT opt_ty_args TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.GenericInst { callee: $1.r, ty_args: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_expr '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Index { obj: $1.r, idx: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_expr '[' opt_slice_bound DOTDOT opt_slice_bound ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Slice { obj: $1.r, lo: $3.r, hi: $5.r, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len }; }
    | postfix_expr '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | postfix_expr KW_AS ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $3.r, unchecked: false, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | postfix_expr KW_AS '!' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $4.r, unchecked: true, start: $1.start, end: $4.end }), start: $1.start, end: $4.end }; }
    | postfix_expr init_list
        {
            var ins: const GNode..? = null;
            var hr = false;
            match $2.r {
                Block &b => { ins .= b.stmts; hr = b.is_early; },
                _ => {},
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.StructLit { name: $1.r, inits: ins, has_rest: hr, start: $1.start, end: $2.end }), start: $1.start, end: $2.end };
        }
    ;

postfix_expr_ns:
      primary_expr_ns { $$ = $1; }
    | postfix_expr_ns '(' opt_args ')'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: null, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_expr_ns TY_LT opt_ty_args TY_GT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.GenericInst { callee: $1.r, ty_args: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_expr_ns '[' expr ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Index { obj: $1.r, idx: $3.r, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | postfix_expr_ns '[' opt_slice_bound DOTDOT opt_slice_bound ']'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Slice { obj: $1.r, lo: $3.r, hi: $5.r, start: $1.start, end: $6.start + $6.len }), start: $1.start, end: $6.start + $6.len }; }
    | postfix_expr_ns '.' IDENT
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Field { obj: $1.r, name_start: $3.start, name_len: $3.len, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len }; }
    | postfix_expr_ns KW_AS ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $3.r, unchecked: false, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | postfix_expr_ns KW_AS '!' ty
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Cast { expr: $1.r, ty: $4.r, unchecked: true, start: $1.start, end: $4.end }), start: $1.start, end: $4.end }; }
    ;

// Call with trailing function value `{ ... }` or `{ x => ... }` (ends statement without `;`).
trailing_call:
      postfix_no_trail '(' opt_args ')' fn_val
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Call { callee: $1.r, args: $3.r, trailing: $5.r, start: $1.start, end: $5.end }), start: $1.start, end: $5.end }; }
    ;

fn_val:
      LBRACE_FN fn_val_params FATARROW opt_block_body '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnVal { params: $2.r, body: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    | block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnVal { params: null, body: $1.r, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    ;

fn_val_params:
      fn_val_param
        { $$ = $1; }
    | fn_val_params ',' fn_val_param
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

fn_val_param:
      IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Param { name: id, ty: null, default_val: null, flags: 0, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len };
        }
    | IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Param { name: id, ty: $3.r, default_val: null, flags: 0, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
        }
    | KW_VAR IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Param { name: id, ty: null, default_val: null, flags: PARAM_VAR, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len };
        }
    | KW_VAR IDENT ':' ty
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Param { name: id, ty: $4.r, default_val: null, flags: PARAM_VAR, start: $1.start, end: $4.end }), start: $1.start, end: $4.end };
        }
    ;

primary_expr:
      qual_name { $$ = $1; }
    | INTLIT    { let nd, st, en = mk_int_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | FLTLIT    { let nd, st, en = mk_flt_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | STRLIT    { let nd, st, en = mk_str_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | KW_TRUE   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: true, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_FALSE  { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: false, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_NULL   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_SELF   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.SelfLit { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | '(' expr ')' { $$ = $2; }
    | '[' array_lit_body ']'
        {
            var el: const GNode..? = null;
            var rc: const GNode..? = null;
            var ak: u8 = ARR_ELEMS;
            match $2.r {
                ArrayLit &a => { el .= a.elems; rc .= a.repeat_cnt; ak = a.kind; },
                _ => {},
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: el, repeat_cnt: rc, kind: ak, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    | LBRACE_FN fn_val_params FATARROW opt_block_body '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FnVal { params: $2.r, body: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    ;

primary_expr_ns:
      qual_name { $$ = $1; }
    | INTLIT    { let nd, st, en = mk_int_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | FLTLIT    { let nd, st, en = mk_flt_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | STRLIT    { let nd, st, en = mk_str_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | KW_TRUE   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: true, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_FALSE  { $$ = GsSym.Node { r: ctx.nodes.push(GNode.BoolLit { val: false, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_NULL   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | KW_SELF   { $$ = GsSym.Node { r: ctx.nodes.push(GNode.SelfLit { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | '(' expr ')' { $$ = $2; }
    | '[' array_lit_body ']'
        {
            var el: const GNode..? = null;
            var rc: const GNode..? = null;
            var ak: u8 = ARR_ELEMS;
            match $2.r {
                ArrayLit &a => { el .= a.elems; rc .= a.repeat_cnt; ak = a.kind; },
                _ => {},
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: el, repeat_cnt: rc, kind: ak, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    ;

opt_ty_args:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | ty_arg_list
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | ty_arg_list ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

opt_args:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | expr_list
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | expr_list ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

expr_list:
      expr
        { $$ = $1; }
    | expr_list ',' expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

array_lit_body:
      /* empty */
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: null, repeat_cnt: null, kind: ARR_ELEMS, start: 0, end: 0 }), start: 0, end: 0 }; }
    | expr_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: $1.r, repeat_cnt: null, kind: ARR_ELEMS, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    | expr_list ','
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: $1.r, repeat_cnt: null, kind: ARR_ELEMS, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    | expr ';' expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: $1.r, repeat_cnt: $3.r, kind: ARR_REPEAT, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    | DOTDOT expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ArrayLit { elems: $2.r, repeat_cnt: null, kind: ARR_CAP, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    ;

opt_slice_bound:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | slice_bound
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

slice_bound:
      expr
        { $$ = $1; }
    | '^' expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 5, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    ;

// --- Struct Initializer Lists ---

init_list:
      '{' opt_inits '}'
        {
            var ins: const GNode..? = $2.r;
            var hr = false;
            if ins {
                match ins {
                    Wildcard &w => { ins .= null; hr = true; },
                    List &ls => {
                        match ls.item {
                            Wildcard &w => { ins .= ls.next; hr = true; },
                            _ => {},
                        }
                    },
                    _ => {},
                }
            }
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: ins, tail: null, is_early: hr, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    ;

opt_inits:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | DOTDOT
        { $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.Wildcard { start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len }; }
    | init_items
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | init_items ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | init_items ',' DOTDOT
        {
            let wc = ctx.nodes.push(GNode.Wildcard { start: $3.start, end: $3.start + $3.len });
            $$ = GsSym.OptNode { r: ctx.nodes.push(GNode.List { item: wc, next: $1.r, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    ;

init_items:
      init_item
        { $$ = $1; }
    | init_items ',' init_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

init_item:
      IDENT ':' expr
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldInit { name: id, val: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
        }
    | expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.FieldInit { name: null, val: $1.r, start: $1.start, end: $1.end }), start: $1.start, end: $1.end }; }
    | const_for_init
        { $$ = $1; }
    | const_if_init
        { $$ = $1; }
    ;

const_for_init:
      const_for_head init_list
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstFor { head: $1.r, body: $2.r, kind: CFOR_INIT, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    ;

const_if_init:
      KW_CONST_IF expr_ns init_list const_if_init_tail
        {
            let eb: const GNode..? = match $4.r { NullLit &x => null, _ => $4.r };
            let e = if eb { $4.end } else { $3.end };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $2.r, then_b: $3.r, else_b: eb, start: $1.start, end: e }), start: $1.start, end: e };
        }
    ;

const_if_init_tail:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: 0, end: 0 }), start: 0, end: 0 }; }
    | KW_ELSE init_list
        { $$ = $2; }
    | KW_ELSE KW_CONST_IF expr_ns init_list const_if_init_tail
        {
            let eb: const GNode..? = match $5.r { NullLit &x => null, _ => $5.r };
            let e = if eb { $5.end } else { $4.end };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $3.r, then_b: $4.r, else_b: eb, start: $2.start, end: e }), start: $2.start, end: e };
        }
    ;

// --- Control Flow Expressions ---

if_expr:
      KW_IF expr_ns block opt_else
        {
            let e = if $4.r { $4.end } else { $3.end };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.IfExpr { cond: $2.r, then_b: $3.r, else_b: $4.r, start: $1.start, end: e }), start: $1.start, end: e };
        }
    ;

opt_else:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | KW_ELSE block
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
    | KW_ELSE if_expr
        { $$ = GsSym.OptNode { r: $2.r, start: $2.start, end: $2.end }; }
    ;

while_expr:
      KW_WHILE expr_ns block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.WhileExpr { cond: $2.r, body: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

loop_expr:
      KW_LOOP block
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.LoopExpr { body: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    ;

for_expr:
      for_prefix KW_FOR for_binders KW_IN expr_ns block
        {
            let st = if $1.bits != 0 { $1.start } else { $2.start };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForExpr { binders: $3.r, iter: $5.r, range_hi: null, body: $6.r, flags: $1.bits as! u8, start: st, end: $6.end }), start: st, end: $6.end };
        }
    | for_prefix KW_FOR for_binders KW_IN expr_ns DOTDOT expr_ns block
        {
            let st = if $1.bits != 0 { $1.start } else { $2.start };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForExpr { binders: $3.r, iter: $5.r, range_hi: $7.r, body: $8.r, flags: ($1.bits as! u8) | FOR_RANGE, start: st, end: $8.end }), start: st, end: $8.end };
        }
    ;

for_prefix:
      /* empty */        { $$ = GsSym.Mod { bits: 0, start: 0 }; }
    | KW_PAR             { $$ = GsSym.Mod { bits: FOR_PAR, start: $1.start }; }
    | KW_SIMD_FOR        { $$ = GsSym.Mod { bits: FOR_SIMD, start: $1.start }; }
    | KW_PAR KW_SIMD_FOR { $$ = GsSym.Mod { bits: FOR_PAR | FOR_SIMD, start: $1.start }; }
    ;

for_binders:
      for_binder
        { $$ = $1; }
    | for_binder ',' for_binder
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

for_binder:
      IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForBinder { name: id, ty: null, by_ref: false, start: $1.start, end: $1.start + $1.len }), start: $1.start, end: $1.start + $1.len };
        }
    | '&' IDENT
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForBinder { name: id, ty: null, by_ref: true, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len };
        }
    | IDENT ':' ty_no_index
        {
            let id = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForBinder { name: id, ty: $3.r, by_ref: false, start: $1.start, end: $3.end }), start: $1.start, end: $3.end };
        }
    | '&' IDENT ':' ty_no_index
        {
            let id = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ForBinder { name: id, ty: $4.r, by_ref: true, start: $1.start, end: $4.end }), start: $1.start, end: $4.end };
        }
    ;

// --- Match Expressions ---

match_open:
      '{'
    | LBRACE_FN
    ;

match_expr:
      KW_MATCH expr_ns match_open opt_arms '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.MatchExpr { val: $2.r, arms: $4.r, start: $1.start, end: $5.start + $5.len }), start: $1.start, end: $5.start + $5.len }; }
    ;

opt_arms:
      /* empty */
        { $$ = GsSym.OptNode { r: null, start: 0, end: 0 }; }
    | arm_items
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    | arm_items ','
        { $$ = GsSym.OptNode { r: $1.r, start: $1.start, end: $1.end }; }
    ;

arm_items:
      match_arm_item
        { $$ = $1; }
    | arm_items ',' match_arm_item
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

match_arm_item:
      match_arm      { $$ = $1; }
    | const_for_arms { $$ = $1; }
    | const_if_arms  { $$ = $1; }
    ;

const_for_arms:
      const_for_head match_open opt_arms '}'
        {
            let b = ctx.nodes.push(GNode.Block { stmts: $3.r, tail: null, is_early: false, start: $1.start, end: $4.start + $4.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstFor { head: $1.r, body: b, kind: CFOR_ARMS, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len };
        }
    ;

const_if_arms:
      KW_CONST_IF expr_ns match_open opt_arms '}' const_if_arms_tail
        {
            let tb = ctx.nodes.push(GNode.Block { stmts: $4.r, tail: null, is_early: false, start: $2.end, end: $5.start + $5.len });
            let eb: const GNode..? = match $6.r { NullLit &x => null, _ => $6.r };
            let e = if eb { $6.end } else { $5.start + $5.len };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $2.r, then_b: tb, else_b: eb, start: $1.start, end: e }), start: $1.start, end: e };
        }
    ;

const_if_arms_tail:
      /* empty */ %prec LOWER_ELSE
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.NullLit { start: 0, end: 0 }), start: 0, end: 0 }; }
    | KW_ELSE match_open opt_arms '}'
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Block { stmts: $3.r, tail: null, is_early: false, start: $1.start, end: $4.start + $4.len }), start: $1.start, end: $4.start + $4.len }; }
    | KW_ELSE KW_CONST_IF expr_ns match_open opt_arms '}' const_if_arms_tail
        {
            let tb = ctx.nodes.push(GNode.Block { stmts: $5.r, tail: null, is_early: false, start: $3.end, end: $6.start + $6.len });
            let eb: const GNode..? = match $7.r { NullLit &x => null, _ => $7.r };
            let e = if eb { $7.end } else { $6.start + $6.len };
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.ConstIf { cond: $3.r, then_b: tb, else_b: eb, start: $2.start, end: e }), start: $2.start, end: e };
        }
    ;

match_arm:
      pattern FATARROW expr
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.MatchArm { pat: $1.r, body: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

pattern:
      IDENT IDENT
        {
            let a = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            let b = ctx.nodes.push(GNode.Ident { start: $2.start, len: $2.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.PatVariant { variant: a, binder: b, by_ref: false, start: $1.start, end: $2.start + $2.len }), start: $1.start, end: $2.start + $2.len };
        }
    | IDENT '&' IDENT
        {
            let a = ctx.nodes.push(GNode.Ident { start: $1.start, len: $1.len });
            let b = ctx.nodes.push(GNode.Ident { start: $3.start, len: $3.len });
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.PatVariant { variant: a, binder: b, by_ref: true, start: $1.start, end: $3.start + $3.len }), start: $1.start, end: $3.start + $3.len };
        }
    | pat_list
        { $$ = $1; }
    ;

pat_list:
      pat_elem
        { $$ = $1; }
    | pat_list ',' pat_elem
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.List { item: $3.r, next: $1.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

pat_elem:
      pat_bound
        { $$ = $1; }
    | pat_bound DOTDOT pat_bound
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.RangeExpr { lo: $1.r, hi: $3.r, start: $1.start, end: $3.end }), start: $1.start, end: $3.end }; }
    ;

pat_bound:
      qual_name
        { $$ = $1; }
    | INTLIT
        { let nd, st, en = mk_int_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | STRLIT
        { let nd, st, en = mk_str_node(ctx, $1.start); $$ = GsSym.Node { r: nd, start: st, end: en }; }
    | '-' qual_name
        { $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: $2.r, start: $1.start, end: $2.end }), start: $1.start, end: $2.end }; }
    | '-' INTLIT
        {
            let n, _, ne = mk_int_node(ctx, $2.start);
            $$ = GsSym.Node { r: ctx.nodes.push(GNode.Unary { op: 1, expr: n, start: $1.start, end: ne }), start: $1.start, end: ne };
        }
    ;

%%

// ============================================================================
// High-speed Goose Lexer (`%scan` SIMD + zero-backtrack 1-pass disambiguation)
// ============================================================================

// 256-byte character class table (bit0=id_start, bit1=id_cont, bit2=digit, bit3=hex, bit4=ws)
const LEX_CLS: u8[256] = [
    0,0,0,0,0,0,0,0,0,16,16,0,0,16,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    16,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    14,14,14,14,14,14,14,14,14,14,0,0,0,0,0,0,
    0,11,11,11,11,11,11,3,3,3,3,3,3,3,3,3,
    3,3,3,3,3,3,3,3,3,3,3,0,0,0,0,3,
    0,11,11,11,11,11,11,3,3,3,3,3,3,3,3,3,
    3,3,3,3,3,3,3,3,3,3,3,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
];

inline fn is_id_start(c: u8) -> bool {
    return (LEX_CLS[c] & 1) != 0;
}

inline fn is_id_cont(c: u8) -> bool {
    return (LEX_CLS[c] & 2) != 0;
}

inline fn is_digit(c: u8) -> bool {
    return (LEX_CLS[c] & 4) != 0;
}

inline fn is_hex(c: u8) -> bool {
    return (LEX_CLS[c] & 8) != 0;
}

const CTX_ROOT:       i32 = -1;
const CTX_PURE:       i32 = -2;
const CTX_CORO:       i32 = -3;
const CTX_PAR:        i32 = -4;
const CTX_REDUCE:     i32 = -5;
const CTX_FN_MOD:     i32 = -6;
const CTX_DEPRECATED: i32 = -7;
const CTX_FROM:       i32 = -8;
const CTX_DISTINCT:   i32 = -9;
const CTX_LINEAR:     i32 = -10;
const CTX_UPTO:       i32 = -11;
const CTX_REQUIRES:   i32 = -12;
const CTX_ENSURES:    i32 = -13;
const CTX_YIELD:      i32 = -14;
const CTX_RESUME:     i32 = -15;

enum KwAct { None, Ctx, Extern, Simd, Const, Import, Type, Struct, Enum, LetVar, In, Return, Fn }

const KW_STR: const u8[:][256] = [
    "", "", "", "", "", "", "", "",
    "", "while", "", "in", "", "", "recursive", "",
    "", "", "coro", "true", "", "", "", "reduce",
    "", "", "", "trusted", "", "", "deprecated", "",
    "", "", "", "", "u32", "", "", "",
    "", "", "", "", "", "simd", "return", "f32",
    "", "", "", "", "", "", "", "",
    "", "i8", "", "", "", "", "", "",
    "upto", "", "", "", "", "", "else", "var",
    "", "from", "as", "", "varint", "checkfree", "", "",
    "", "", "", "defer", "", "", "", "type",
    "", "", "", "ensures", "", "", "", "extern",
    "i32", "", "null", "", "", "", "", "",
    "", "", "", "", "", "", "", "resume",
    "", "", "bool", "", "", "", "", "abortfree",
    "u16", "", "", "", "linear", "import", "u64", "",
    "", "", "", "", "", "", "", "thread_fn",
    "", "f64", "", "", "", "", "", "",
    "", "", "", "", "distinct", "", "", "",
    "", "", "", "", "", "", "", "let",
    "break", "", "", "pure", "", "", "fn", "self",
    "inline", "", "", "pad", "loop", "", "", "",
    "", "", "", "if", "i16", "reusable", "enum", "struct",
    "block", "", "i64", "", "", "", "", "for",
    "", "export", "", "", "", "", "", "",
    "", "", "", "requires", "", "u8", "", "",
    "", "", "false", "", "yield", "", "guard", "",
    "", "", "", "", "", "", "", "",
    "match", "", "", "", "", "par", "", "",
    "", "", "", "", "", "", "namespace", "",
    "", "", "", "", "", "", "const", "",
    "", "", "root", "", "continue", "", "", "",
];

const KW_TOK: i32[256] = [
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT,
    IDENT, KW_WHILE, IDENT, KW_IN, IDENT, IDENT, KW_RECURSIVE, IDENT,
    IDENT, IDENT, CTX_CORO, KW_TRUE, IDENT, IDENT, IDENT, CTX_REDUCE,
    IDENT, IDENT, IDENT, CTX_FN_MOD, IDENT, IDENT, CTX_DEPRECATED, IDENT,
    IDENT, IDENT, IDENT, IDENT, KW_TU32, IDENT, IDENT, IDENT,
    IDENT, IDENT, IDENT, IDENT, IDENT, KW_SIMD, KW_RETURN, KW_TF32,
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT,
    IDENT, KW_TI8, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT,
    CTX_UPTO, IDENT, IDENT, IDENT, IDENT, IDENT, KW_ELSE, KW_VAR,
    IDENT, CTX_FROM, KW_AS, IDENT, KW_TVARINT, CTX_FN_MOD, IDENT, IDENT,
    IDENT, IDENT, IDENT, KW_DEFER, IDENT, IDENT, IDENT, KW_TYPE,
    IDENT, IDENT, IDENT, CTX_ENSURES, IDENT, IDENT, IDENT, KW_EXTERN,
    KW_TI32, IDENT, KW_NULL, IDENT, IDENT, IDENT, IDENT, IDENT,
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, CTX_RESUME,
    IDENT, IDENT, KW_TBOOL, IDENT, IDENT, IDENT, IDENT, CTX_FN_MOD,
    KW_TU16, IDENT, IDENT, IDENT, CTX_LINEAR, KW_IMPORT, KW_TU64, IDENT,
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, KW_THREADFN,
    IDENT, KW_TF64, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT,
    IDENT, IDENT, IDENT, IDENT, CTX_DISTINCT, IDENT, IDENT, IDENT,
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, KW_LET,
    KW_BREAK, IDENT, IDENT, CTX_PURE, IDENT, IDENT, KW_FN, KW_SELF,
    CTX_FN_MOD, IDENT, IDENT, KW_PAD, KW_LOOP, IDENT, IDENT, IDENT,
    IDENT, IDENT, IDENT, KW_IF, KW_TI16, KW_REUSABLE, KW_ENUM, KW_STRUCT,
    KW_BLOCK, IDENT, KW_TI64, IDENT, IDENT, IDENT, IDENT, KW_FOR,
    IDENT, KW_EXPORT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT,
    IDENT, IDENT, IDENT, CTX_REQUIRES, IDENT, KW_TU8, IDENT, IDENT,
    IDENT, IDENT, KW_FALSE, IDENT, CTX_YIELD, IDENT, KW_GUARD, IDENT,
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, IDENT,
    KW_MATCH, IDENT, IDENT, IDENT, IDENT, CTX_PAR, IDENT, IDENT,
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, KW_NAMESPACE, IDENT,
    IDENT, IDENT, IDENT, IDENT, IDENT, IDENT, KW_CONST, IDENT,
    IDENT, IDENT, CTX_ROOT, IDENT, KW_CONTINUE, IDENT, IDENT, IDENT,
];

const KW_ACT: KwAct[256] = [
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.In, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx,
    KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Simd, KwAct.Return, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.LetVar,
    KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Type,
    KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None, KwAct.Extern,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.Import, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Fn,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.LetVar,
    KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.Fn, KwAct.None,
    KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Enum, KwAct.Struct,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
    KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.Const, KwAct.None,
    KwAct.None, KwAct.None, KwAct.Ctx, KwAct.None, KwAct.None, KwAct.None, KwAct.None, KwAct.None,
];

enum LexKind {
    Other, Ident, Digit, LParen, RParen, Comma, Semi, Dot, LBrack, RBrack,
    LBrace, RBrace, Colon, Eq, Quote, SQuote, Lt, Gt, Bang, Minus, Plus,
    Star, Slash, Percent, Amp, Pipe, Caret,
}

const LEX_KIND: LexKind[256] = [
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Bang, LexKind.Quote, LexKind.Other, LexKind.Other, LexKind.Percent, LexKind.Amp, LexKind.SQuote,
    LexKind.LParen, LexKind.RParen, LexKind.Star, LexKind.Plus, LexKind.Comma, LexKind.Minus, LexKind.Dot, LexKind.Slash,
    LexKind.Digit, LexKind.Digit, LexKind.Digit, LexKind.Digit, LexKind.Digit, LexKind.Digit, LexKind.Digit, LexKind.Digit,
    LexKind.Digit, LexKind.Digit, LexKind.Colon, LexKind.Semi, LexKind.Lt, LexKind.Eq, LexKind.Gt, LexKind.Other,
    LexKind.Other, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident,
    LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident,
    LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident,
    LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.LBrack, LexKind.Other, LexKind.RBrack, LexKind.Caret, LexKind.Ident,
    LexKind.Other, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident,
    LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident,
    LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.Ident,
    LexKind.Ident, LexKind.Ident, LexKind.Ident, LexKind.LBrace, LexKind.Pipe, LexKind.RBrace, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
    LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other, LexKind.Other,
];

// O(1) collision-free perfect-hash lookup classifying BOTH reserved (>0) and contextual (<0) keywords.
inline fn lookup_word_slot(s: const u8[:]) -> i32, KwAct {
    let n = s.len;
    if n < 2 || n > 10 { return IDENT, KwAct.None; }
    let c0 = s[0];
    if c0 < 'a' || c0 > 'y' { return IDENT, KwAct.None; }
    let h: u32 = ((c0 as! u32) * 187 + (s[1] as! u32) * 144 + (s[n - 2] as! u32) * 188 + (s[n - 1] as! u32) * 59 + (n as! u32)) % 256;
    let kw = KW_STR[h];
    if kw.len == n && s == kw {
        return KW_TOK[h], KW_ACT[h];
    }
    return IDENT, KwAct.None;
}

inline fn lookup_word(s: const u8[:]) -> i32 {
    let tok, _ = lookup_word_slot(s);
    return tok;
}

inline fn lookup_keyword(s: const u8[:]) -> i32 {
    let tk = lookup_word(s);
    return if tk < 0 { IDENT } else { tk };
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
    src:                const u8[:],
    scan:               const u8[:],
    pos:                i64             = 0,
    prev_tok:           i32             = 0,
    prev_before_id:     i32             = 0,
    prev_start:         i64             = 0,
    prev_len:           i64             = 0,
    tok_start:          u32             = 0,
    tok_end:            u32             = 0,
    angle_depth:        i32             = 0,
    angle_bdepth:       i32[..64]       = [],
    pending_gt:         bool            = false,
    pending_gt_pos:     u32             = 0,
    brace_depth:        i32             = 0,
    paren_depth:        i32             = 0,
    bracket_depth:      i32             = 0,
    delim_pos:          u32[..64]       = [],
    delim_ch:           u8[..64]        = [],
    in_import:          bool            = false,
    in_type_alias:      bool            = false,
    ret_depths:         i32[..32]       = [],
    in_fn_sig_depth:    i32             = -1,
    fn_sig_saw_rp:      bool            = false,
    fn_sig_clause:      i32             = 0, // 0=none, 1=in requires expr, 2=in ensures expr
    pending_coro:       bool            = false,
    coro_depth:         i32             = -1, // brace_depth outside enclosing coro fn (-1 = not in coro)
    in_struct_hdr:      bool            = false,
    in_enum_hdr:        bool            = false,
    struct_body_mask:   u64             = 0,
    enum_body_mask:     u64             = 0,
    in_var_ty:          bool            = false,
    in_fn_lit_params:   bool            = false,
    prev_bang_after_as: bool            = false,
    lsp_mode:           bool            = false,
    has_err:            bool            = false,
    err_pos:            i64             = 0,
    err_msg:            u8[..128]       = "",
    diags:              Diagnostic[>..] = [],
}

inline fn set_msg128(dst: u8[..128]&, s: const u8[:]) {
    dst.clear();
    let n = if s.len <= 128 { s.len } else { 128 };
    if n > 0 { dst.append(s[..n]); }
}

inline fn set_msg64(dst: u8[..64]&, s: const u8[:]) {
    dst.clear();
    let n = if s.len <= 64 { s.len } else { 64 };
    if n > 0 { dst.append(s[..n]); }
}

fn push_diag(l: GooseLex&, st: u32, en: u32, msg: const u8[:], nst: u32, nmsg: const u8[:]) {
    var d = Diagnostic { start: st, end: en, note_start: nst, .. };
    set_msg128(d.msg, msg);
    if nmsg.len > 0 { set_msg64(d.note_msg, nmsg); }
    l.diags.push(d);
    if !l.has_err {
        l.has_err = true;
        l.err_pos = st;
        set_msg128(l.err_msg, msg);
    }
}

fn delim_open_note(open_ch: u8) -> const u8[:] {
    if open_ch == '(' { return "unclosed '(' opened here"; }
    if open_ch == '[' { return "unclosed '[' opened here"; }
    if open_ch == '{' { return "unclosed '{' opened here"; }
    return "";
}

fn pop_delim(l: GooseLex&, close_ch: u8, close_pos: u32) {
    let want: u8 = if close_ch == ')' { '(' } else if close_ch == ']' { '[' } else { '{' };
    if l.delim_ch.len > 0 && l.delim_ch[l.delim_ch.len - 1] == want {
        l.delim_ch.pop();
        l.delim_pos.pop();
        return;
    }
    if l.delim_ch.len > 0 {
        let open_ch = l.delim_ch[l.delim_ch.len - 1];
        let open_pos = l.delim_pos[l.delim_pos.len - 1];
        push_diag(l, close_pos, close_pos + 1, "mismatched closing delimiter", open_pos, delim_open_note(open_ch));
    }
}

// --- Spec-compliant literal decoders (standalone & 1-pass lexer) ---

inline fn hex_val(c: u8) -> u64 {
    if c <= '9' { return c - '0'; }
    return ((c | 0x20) - 'a') + 10;
}

fn decode_hex_float(s: const u8[:]) -> f64, bool {
    var i: i64 = 2;
    let n = s.len;
    var mant: u64 = 0;
    var mant_bits: i64 = 0;
    var frac_hex: i64 = 0;
    var saw_dot = false;
    var saw_digit = false;
    var sticky = false;
    while i < n {
        let c = s[i];
        if c == '_' { i += 1; continue; }
        if c == '.' {
            if saw_dot { return 0.0, false; }
            saw_dot = true;
            i += 1;
            continue;
        }
        if c == 'p' || c == 'P' { i += 1; break; }
        if !is_hex(c) { return 0.0, false; }
        saw_digit = true;
        let d = hex_val(c);
        if mant == 0 && d == 0 {
            if saw_dot { frac_hex += 1; }
            i += 1;
            continue;
        }
        if mant_bits < 60 {
            mant = (mant << 4) | d;
            mant_bits += 4;
            if saw_dot { frac_hex += 1; }
        } else {
            if d != 0 { sticky = true; }
            if !saw_dot { frac_hex -= 1; }
        }
        i += 1;
    }
    if !saw_digit { return 0.0, false; }
    var exp_neg = false;
    if i < n && (s[i] == '+' || s[i] == '-') {
        exp_neg = s[i] == '-';
        i += 1;
    }
    var exp_val: i64 = 0;
    var exp_digits: i64 = 0;
    while i < n {
        let c = s[i];
        if c == '_' { i += 1; continue; }
        if !is_digit(c) { return 0.0, false; }
        exp_digits += 1;
        if exp_val < 1000000 {
            exp_val = exp_val * 10 + (c - '0');
        }
        i += 1;
    }
    if exp_digits == 0 { return 0.0, false; }
    if exp_neg { exp_val = -exp_val; }
    if mant == 0 { return 0.0, true; }
    if sticky { mant |= 1; }
    var total_exp = exp_val - frac_hex * 4;
    var v: f64 = mant;
    while total_exp > 0 {
        if total_exp >= 64 { v *= 18446744073709551616.0; total_exp -= 64; }
        else if total_exp >= 16 { v *= 65536.0; total_exp -= 16; }
        else { v *= 2.0; total_exp -= 1; }
    }
    while total_exp < 0 {
        if total_exp <= -64 { v /= 18446744073709551616.0; total_exp += 64; }
        else if total_exp <= -16 { v /= 65536.0; total_exp += 16; }
        else { v *= 0.5; total_exp += 1; }
    }
    return v, true;
}

// Decode a Goose integer or character literal slice (`1_000`, `0xFF`, `'a'`, `'\x41'`).
// Returns (value_bits, is_u64_above_i64_max, ok, err_msg).
fn decode_int_lit(s: const u8[:]) -> u64, bool, bool, u8[..128] {
    var err: u8[..128] = "";
    let n = s.len;
    if n == 0 {
        set_msg128(err, "empty integer literal");
        return 0, false, false, err;
    }
    if s[0] == '\'' {
        if n < 3 || s[n - 1] != '\'' {
            set_msg128(err, "unterminated character literal");
            return 0, false, false, err;
        }
        if s[1] == '\\' {
            if n == 4 {
                let e = s[2];
                let v: u64 = match e {
                    'n' => 10,
                    't' => 9,
                    'r' => 13,
                    '0' => 0,
                    '\\' => 92,
                    '"' => 34,
                    '\'' => 39,
                    _ => 256,
                };
                if v < 256 { return v, false, true, err; }
                set_msg128(err, "unknown escape sequence");
                return 0, false, false, err;
            }
            if n == 6 && s[2] == 'x' && is_hex(s[3]) && is_hex(s[4]) {
                return (hex_val(s[3]) << 4) | hex_val(s[4]), false, true, err;
            }
            if n >= 4 && s[2] == 'x' {
                set_msg128(err, "\\x escape requires two hex digits");
                return 0, false, false, err;
            }
            set_msg128(err, "expected closing ' of character literal");
            return 0, false, false, err;
        }
        if n != 3 {
            set_msg128(err, "expected closing ' of character literal");
            return 0, false, false, err;
        }
        if s[1] == 0 {
            set_msg128(err, "NUL character in source");
            return 0, false, false, err;
        }
        if s[1] == '\n' || s[1] == '\r' {
            set_msg128(err, "unterminated character literal");
            return 0, false, false, err;
        }
        return s[1], false, true, err;
    }
    if n >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') {
        if n == 2 {
            set_msg128(err, "hex digits expected after 0x");
            return 0, false, false, err;
        }
        var u: u64 = 0;
        var i: i64 = 2;
        while i < n {
            let c = s[i];
            if c == '_' {
                if i == 2 || i + 1 >= n || !is_hex(s[i - 1]) || !is_hex(s[i + 1]) {
                    set_msg128(err, "invalid numeric separator");
                    return 0, false, false, err;
                }
                i += 1;
                continue;
            }
            if !is_hex(c) {
                set_msg128(err, "invalid hex digit");
                return 0, false, false, err;
            }
            if u > 0x0FFFFFFFFFFFFFFF {
                set_msg128(err, "hex literal too large for 64 bits");
                return 0, false, false, err;
            }
            u = (u << 4) | hex_val(c);
            i += 1;
        }
        return u, (u >> 63) != 0, true, err;
    }
    var u: u64 = 0;
    var i: i64 = 0;
    let umax: u64 = 0xFFFFFFFFFFFFFFFF;
    while i < n {
        let c = s[i];
        if c == '_' {
            if i == 0 || i + 1 >= n || !is_digit(s[i - 1]) || !is_digit(s[i + 1]) {
                set_msg128(err, "invalid numeric separator");
                return 0, false, false, err;
            }
            i += 1;
            continue;
        }
        if !is_digit(c) {
            set_msg128(err, "invalid decimal digit");
            return 0, false, false, err;
        }
        let d: u64 = c - '0';
        if u > (umax - d) / 10 {
            set_msg128(err, "integer literal too large for 64 bits");
            return 0, false, false, err;
        }
        u = u * 10 + d;
        i += 1;
    }
    return u, (u >> 63) != 0, true, err;
}

// Decode a Goose decimal or C99 hex float literal (`1_000.5e-2`, `0x1.8p3`).
fn decode_flt_lit(s: const u8[:]) -> f64, bool, u8[..128] {
    var err: u8[..128] = "";
    let n = s.len;
    if n >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') {
        var saw_p = false;
        var i: i64 = 2;
        while i < n {
            let c = s[i];
            if c == 'p' || c == 'P' { saw_p = true; }
            if c == '_' {
                let is_exp = saw_p;
                let ok_prev = i > 2 && (if is_exp { is_digit(s[i - 1]) } else { is_hex(s[i - 1]) });
                let ok_next = i + 1 < n && (if is_exp { is_digit(s[i + 1]) } else { is_hex(s[i + 1]) });
                if !ok_prev || !ok_next {
                    set_msg128(err, "invalid numeric separator");
                    return 0.0, false, err;
                }
            }
            i += 1;
        }
        if !saw_p {
            set_msg128(err, "hex float requires a p exponent");
            return 0.0, false, err;
        }
        let v, ok = decode_hex_float(s);
        if !ok {
            set_msg128(err, "exponent digits expected in hex float");
            return 0.0, false, err;
        }
        return v, true, err;
    }
    var has_us = false;
    var i: i64 = 0;
    while i < n {
        if s[i] == '_' {
            has_us = true;
            if i == 0 || i + 1 >= n || !is_digit(s[i - 1]) || !is_digit(s[i + 1]) {
                set_msg128(err, "invalid numeric separator");
                return 0.0, false, err;
            }
        }
        i += 1;
    }
    if !has_us {
        let v, ok = parse_flt(s);
        if !ok { set_msg128(err, "invalid float literal"); }
        return v, ok, err;
    }
    var tmp: u8[..128] = "";
    for b in s {
        if b != '_' && tmp.len < tmp.cap { tmp.push(b); }
    }
    let v, ok = parse_flt(tmp);
    if !ok { set_msg128(err, "invalid float literal"); }
    return v, ok, err;
}

// Decode a Goose regular `"..."` or raw `"""..."""` string literal into `dst`.
// Returns (is_multiline, ok, err_msg).
fn decode_str_lit(s: const u8[:], dst: u8[>..]&) -> bool, bool, u8[..128] {
    var err: u8[..128] = "";
    let n = s.len;
    if n >= 6 && s[0] == '"' && s[1] == '"' && s[2] == '"' {
        if s[n - 3] != '"' || s[n - 2] != '"' || s[n - 1] != '"' {
            set_msg128(err, "unterminated \"\"\" string");
            return false, false, err;
        }
        let body = s[3..n - 3];
        var q: i64 = 0;
        while q < body.len && (body[q] == ' ' || body[q] == '\t') { q += 1; }
        if q < body.len && body[q] == '\r' {
            if q + 1 >= body.len || body[q + 1] != '\n' {
                set_msg128(err, "a carriage return without a line feed after it");
                return false, false, err;
            }
            q += 1;
        }
        let is_ml = q < body.len && body[q] == '\n';
        if !is_ml {
            for b, idx in body {
                if b == 0 {
                    set_msg128(err, "NUL character in source");
                    return false, false, err;
                }
                if b == '\r' || b == '\n' {
                    set_msg128(err, "a multi-line string's text starts on the line after its opening \"\"\"");
                    return false, false, err;
                }
                dst.push(b);
            }
            return false, true, err;
        }
        // Multi-line raw string: find start of closing """ line (margin)
        let first = q + 1;
        var close_line_start = body.len;
        while close_line_start > first && body[close_line_start - 1] != '\n' {
            close_line_start -= 1;
        }
        let margin = body[close_line_start..body.len];
        for mc in margin {
            if mc != ' ' && mc != '\t' {
                set_msg128(err, "only indentation may come before the closing \"\"\" of a multi-line string");
                return true, false, err;
            }
        }
        var lpos = first;
        while lpos < close_line_start {
            var le = lpos;
            while le < close_line_start && body[le] != '\n' {
                if body[le] == 0 {
                    set_msg128(err, "NUL character in source");
                    return true, false, err;
                }
                if body[le] == '\r' && (le + 1 >= close_line_start || body[le + 1] != '\n') {
                    set_msg128(err, "a carriage return without a line feed after it");
                    return true, false, err;
                }
                le += 1;
            }
            var text_end = le;
            if text_end > lpos && body[text_end - 1] == '\r' { text_end -= 1; }
            let line_txt = body[lpos..text_end];
            if lpos != first { dst.push('\n'); }
            if line_txt.len >= margin.len && line_txt[..margin.len] == margin {
                dst.append(line_txt[margin.len..]);
            } else {
                var only_ws = true;
                for lc in line_txt {
                    if lc != ' ' && lc != '\t' { only_ws = false; break; }
                }
                if !only_ws {
                    set_msg128(err, "a line of a multi-line string must start with the indentation of its closing \"\"\"");
                    return true, false, err;
                }
            }
            lpos = le + 1;
        }
        return true, true, err;
    }
    if n < 2 || s[0] != '"' || s[n - 1] != '"' {
        set_msg128(err, "unterminated string literal");
        return false, false, err;
    }
    var i: i64 = 1;
    let lim = n - 1;
    while i < lim {
        let c = s[i];
        if c == 0 {
            set_msg128(err, "NUL character in source");
            return false, false, err;
        }
        if c == '\n' || c == '\r' {
            set_msg128(err, "unterminated string literal");
            return false, false, err;
        }
        if c == '\\' {
            if i + 1 >= lim {
                set_msg128(err, "unterminated string literal");
                return false, false, err;
            }
            let e = s[i + 1];
            match e {
                'n' => { dst.push(10); i += 2; },
                't' => { dst.push(9); i += 2; },
                'r' => { dst.push(13); i += 2; },
                '0' => { dst.push(0); i += 2; },
                '\\' => { dst.push(92); i += 2; },
                '"' => { dst.push(34); i += 2; },
                '\'' => { dst.push(39); i += 2; },
                'x' => {
                    if i + 3 >= lim || !is_hex(s[i + 2]) || !is_hex(s[i + 3]) {
                        set_msg128(err, "\\x escape requires two hex digits");
                        return false, false, err;
                    }
                    dst.push(((hex_val(s[i + 2]) << 4) | hex_val(s[i + 3])) as! u8);
                    i += 4;
                },
                _ => {
                    set_msg128(err, "unknown escape sequence");
                    return false, false, err;
                },
            }
            continue;
        }
        dst.push(c);
        i += 1;
    }
    return false, true, err;
}

fn lex_ctx_word(l: GooseLex&, ctx_k: i32, p: i64) -> i32 {
    if l.prev_tok == '.' || l.prev_tok == COLONCOLON { return IDENT; }
    let src = l.src;
    let scan = l.scan;
    let n = src.len;
    match ctx_k {
        CTX_ROOT => {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && src[ns..ne] == "struct" { return KW_ROOT; }
        },
        CTX_PURE => {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && is_fn_mod_word(src[ns..ne]) { return KW_PURE; }
        },
        CTX_CORO => {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && is_fn_mod_word(src[ns..ne]) { l.pending_coro = true; return KW_CORO; }
        },
        CTX_PAR => {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && (src[ns..ne] == "for" || src[ns..ne] == "simd") { return KW_PAR; }
        },
        CTX_REDUCE => {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && src[ns..ne] == "var" { return KW_REDUCE; }
        },
        CTX_FN_MOD => {
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && is_fn_mod_word(src[ns..ne]) { return KW_FN_MOD; }
        },
        CTX_DEPRECATED => {
            let ap = skip_ws_comments(src, scan, p);
            if ap < n && src[ap] == '"' {
                return KW_DEPRECATED;
            }
            let ns, ne = peek_word(src, scan, p);
            if ne > ns && is_fn_mod_word(src[ns..ne]) { return KW_DEPRECATED; }
        },
        CTX_FROM => {
            let cur_d = l.paren_depth + l.bracket_depth + l.brace_depth;
            if l.in_import {
                let ap = skip_ws_comments(src, scan, p);
                if ap < n && src[ap] == '"' { return KW_FROM; }
            } else if l.ret_depths.len > 0 && l.ret_depths[l.ret_depths.len - 1] == cur_d {
                let ap = skip_ws_comments(src, scan, p);
                if ap < n && (is_id_start(src[ap]) || (ap + 1 < n && src[ap] == ':' && src[ap + 1] == ':')) {
                    l.ret_depths.pop();
                    return KW_FROM;
                }
            }
        },
        CTX_DISTINCT => {
            if l.prev_tok == ':' && is_linear_next_tok(src, scan, skip_ws_comments(src, scan, p), false) {
                return KW_DISTINCT;
            }
        },
        CTX_LINEAR => {
            let ap = skip_ws_comments(src, scan, p);
            if is_linear_next_tok(src, scan, ap, true) {
                let is_lp = ap < n && src[ap] == '(';
                let is_as_bang = l.prev_tok == '!' && l.prev_bang_after_as;
                if !is_lp {
                    if l.prev_tok == ':' || l.prev_tok == ARROW || l.prev_tok == KW_AS || is_as_bang
                        || (l.prev_tok == '=' && l.in_type_alias)
                        || l.prev_tok == ',' || l.prev_tok == '(' || l.prev_tok == TY_LT
                        || l.prev_tok == KW_DISTINCT || l.prev_tok == KW_YIELD_SIG || l.prev_tok == KW_RESUME_SIG {
                        return KW_LINEAR;
                    }
                } else {
                    let in_struct_or_enum = l.brace_depth < 64 && ((l.struct_body_mask & ((1 as! u64) << (l.brace_depth as! u64))) != 0);
                    let in_fn_sig_ty = l.in_fn_sig_depth == l.brace_depth && l.fn_sig_clause == 0;
                    if l.prev_tok == ARROW || l.prev_tok == KW_AS || is_as_bang || l.prev_tok == TY_LT
                        || l.prev_tok == KW_DISTINCT || l.prev_tok == KW_YIELD_SIG || l.prev_tok == KW_RESUME_SIG
                        || (l.prev_tok == '=' && l.in_type_alias)
                        || (l.prev_tok == ':' && (l.in_var_ty || in_fn_sig_ty || l.in_fn_lit_params || in_struct_or_enum))
                        || ((l.prev_tok == ',' || l.prev_tok == '(') && (l.in_type_alias || l.angle_depth > 0 || in_fn_sig_ty || l.in_var_ty)) {
                        return KW_LINEAR;
                    }
                }
            }
        },
        CTX_UPTO => {
            if l.prev_tok == KW_TU8 || l.prev_tok == KW_TU16 || l.prev_tok == KW_TU32 || l.prev_tok == KW_TU64 {
                return KW_UPTO;
            }
        },
        CTX_REQUIRES => {
            if l.in_fn_sig_depth == l.brace_depth && l.fn_sig_saw_rp && l.paren_depth == 0 && l.fn_sig_clause == 0 {
                l.fn_sig_clause = 1;
                return KW_REQUIRES;
            }
        },
        CTX_ENSURES => {
            if l.in_fn_sig_depth == l.brace_depth && l.fn_sig_saw_rp && l.paren_depth == 0
                && (l.fn_sig_clause == 0 || (l.fn_sig_clause == 1 && can_end_expr(l.prev_tok))) {
                l.fn_sig_clause = 2;
                return KW_ENSURES;
            }
        },
        CTX_YIELD => {
            if l.in_fn_sig_depth == l.brace_depth && l.fn_sig_saw_rp && l.paren_depth == 0 && l.fn_sig_clause == 0 {
                return KW_YIELD_SIG;
            } else if l.coro_depth >= 0 {
                return KW_YIELD;
            }
        },
        CTX_RESUME => {
            if l.in_fn_sig_depth == l.brace_depth && l.fn_sig_saw_rp && l.paren_depth == 0 && l.fn_sig_clause == 0 {
                return KW_RESUME_SIG;
            }
        },
        _ => {},
    }
    return IDENT;
}

fn lex_num(l: GooseLex&, ctx: GooseAst&, start_u: u32) -> i32, GsTok {
    let src = l.src;
    let n: u32 = src.len as! u32;
    var p: u32 = start_u;
    var is_flt = false;
    var is_hex_lit = false;
    var has_us = false;
    var uval: u64 = 0;
    var ovf = false;
    let umax: u64 = 0xFFFFFFFFFFFFFFFF;
    let hex_ovf: u64 = 0x0FFFFFFFFFFFFFFF;
    if src[p] == '0' && p + 1 < n && (src[p + 1] == 'x' || src[p + 1] == 'X') {
        is_hex_lit = true;
        p += 2;
        while p < n && (is_hex(src[p]) || src[p] == '_') {
            let ch = src[p];
            if ch == '_' { has_us = true; }
            else {
                if uval > hex_ovf { ovf = true; }
                uval = (uval << 4) | hex_val(ch);
            }
            p += 1;
        }
        if p + 1 < n && src[p] == '.' && is_hex(src[p + 1]) {
            is_flt = true;
            p += 1;
            while p < n && (is_hex(src[p]) || src[p] == '_') {
                if src[p] == '_' { has_us = true; }
                p += 1;
            }
        }
        if p < n && (src[p] == 'p' || src[p] == 'P') {
            is_flt = true;
            p += 1;
            if p < n && (src[p] == '+' || src[p] == '-') { p += 1; }
            while p < n && (is_digit(src[p]) || src[p] == '_') {
                if src[p] == '_' { has_us = true; }
                p += 1;
            }
        }
    } else {
        while p < n && (is_digit(src[p]) || src[p] == '_') {
            let ch = src[p];
            if ch == '_' { has_us = true; }
            else {
                let d: u64 = ch - '0';
                if uval > (umax - d) / 10 { ovf = true; }
                uval = uval * 10 + d;
            }
            p += 1;
        }
        if p + 1 < n && src[p] == '.' && is_digit(src[p + 1]) {
            is_flt = true;
            p += 1;
            while p < n && (is_digit(src[p]) || src[p] == '_') {
                if src[p] == '_' { has_us = true; }
                p += 1;
            }
        }
        if p < n && (src[p] == 'e' || src[p] == 'E')
            && ((p + 1 < n && is_digit(src[p + 1]))
                || (p + 2 < n && (src[p + 1] == '+' || src[p + 1] == '-') && is_digit(src[p + 2]))) {
            is_flt = true;
            p += 1;
            if p < n && (src[p] == '+' || src[p] == '-') { p += 1; }
            while p < n && (is_digit(src[p]) || src[p] == '_') {
                if src[p] == '_' { has_us = true; }
                p += 1;
            }
        }
    }
    l.pos = p;
    l.tok_start = start_u;
    l.tok_end = p;
    let lit = src[start_u..p];
    if is_flt {
        let fv, ok, emsg = decode_flt_lit(lit);
        if !ok { push_diag(l, start_u, p, emsg, 0, ""); }
        let idx = ctx.dec_flts.len as! u32;
        ctx.dec_flts.push(DecFlt { start: start_u, len: p - start_u, val: fv });
        l.prev_tok = FLTLIT;
        return FLTLIT, GsTok.Span { start: idx, len: p - start_u };
    }
    // Fast path: plain decimal/hex int with no `_`, no overflow, and valid hex length
    if !has_us && !ovf && !(is_hex_lit && p - start_u == 2) {
        let idx = ctx.dec_ints.len as! u32;
        ctx.dec_ints.push(DecInt { start: start_u, len: p - start_u, val: uval, uns: (uval >> 63) != 0 });
        l.prev_tok = INTLIT;
        return INTLIT, GsTok.Span { start: idx, len: p - start_u };
    }
    let iv, iuns, ok, emsg = decode_int_lit(lit);
    if !ok { push_diag(l, start_u, p, emsg, 0, ""); }
    let idx = ctx.dec_ints.len as! u32;
    ctx.dec_ints.push(DecInt { start: start_u, len: p - start_u, val: iv, uns: iuns });
    l.prev_tok = INTLIT;
    return INTLIT, GsTok.Span { start: idx, len: p - start_u };
}

fn lex_str(l: GooseLex&, ctx: GooseAst&, start_u: u32) -> i32, GsTok {
    let src = l.src;
    let pe = skip_str_lit(src, start_u) as! u32;
    l.pos = pe;
    l.tok_start = start_u;
    l.tok_end = pe;
    let off = ctx.str_buf.len as! u32;
    let ml, ok, emsg = decode_str_lit(src[start_u..pe], ctx.str_buf);
    if !ok { push_diag(l, start_u, pe, emsg, 0, ""); }
    let slen = (ctx.str_buf.len as! u32) - off;
    let idx = ctx.dec_strs.len as! u32;
    ctx.dec_strs.push(DecStr { start: start_u, len: pe - start_u, str_off: off, str_len: slen, multiline: ml });
    l.prev_tok = STRLIT;
    return STRLIT, GsTok.Span { start: idx, len: pe - start_u };
}

fn lex_char(l: GooseLex&, ctx: GooseAst&, start_u: u32) -> i32, GsTok {
    let src = l.src;
    let n: u32 = src.len as! u32;
    var p: u32 = start_u + 1;
    while p < n && src[p] != '\'' && src[p] != '\n' && src[p] != '\r' {
        if src[p] == '\\' && p + 1 < n { p += 2; }
        else { p += 1; }
    }
    if p < n && src[p] == '\'' { p += 1; }
    l.pos = p;
    l.tok_start = start_u;
    l.tok_end = p;
    let iv, iuns, ok, emsg = decode_int_lit(src[start_u..p]);
    if !ok { push_diag(l, start_u, p, emsg, 0, ""); }
    let idx = ctx.dec_ints.len as! u32;
    ctx.dec_ints.push(DecInt { start: start_u, len: p - start_u, val: iv, uns: iuns });
    l.prev_tok = INTLIT;
    return INTLIT, GsTok.Span { start: idx, len: p - start_u };
}

fn lex_ws_and_comments(l: GooseLex&, p0: u32) -> u32 {
    let src = l.src;
    let scan = l.scan;
    let n: u32 = src.len as! u32;
    var p: u32 = p0;
    while p < n {
        while p < n && (LEX_CLS[src[p]] & 16) != 0 {
            if src[p] == '\r' && (p + 1 >= n || src[p + 1] != '\n') {
                push_diag(l, p, p + 1, "a carriage return without a line feed after it", 0, "");
            }
            p += 1;
        }
        if p + 1 < n && src[p] == '/' && src[p + 1] == '/' {
            p += 2;
            if scan.len == src.len {
                p = gs_find_nl(scan, p);
            } else {
                while p < n && src[p] != '\n' && src[p] != '\r' {
                    if src[p] == 0 { push_diag(l, p, p + 1, "NUL character in source", 0, ""); }
                    p += 1;
                }
            }
            continue;
        }
        if p + 1 < n && src[p] == '/' && src[p + 1] == '*' {
            let cstart = p;
            p += 2;
            var depth: i32 = 1;
            while p < n && depth > 0 {
                if src[p] == 0 {
                    push_diag(l, p, p + 1, "NUL character in source", 0, "");
                    p += 1;
                } else if src[p] == '\r' && (p + 1 >= n || src[p + 1] != '\n') {
                    push_diag(l, p, p + 1, "a carriage return without a line feed after it", 0, "");
                    p += 1;
                } else if p + 1 < n && src[p] == '/' && src[p + 1] == '*' {
                    depth += 1;
                    p += 2;
                } else if p + 1 < n && src[p] == '*' && src[p + 1] == '/' {
                    depth -= 1;
                    p += 2;
                } else {
                    p += 1;
                }
            }
            if depth > 0 {
                push_diag(l, cstart, p, "unterminated /* comment", cstart, "comment opened here");
            }
            continue;
        }
        break;
    }
    return p;
}

fn lex_lt(l: GooseLex&, p_u: u32) -> i32, GsTok {
    let src = l.src;
    let scan = l.scan;
    let n: u32 = src.len as! u32;
    let p: i64 = p_u;
    if p_u + 1 < n && src[p_u + 1] == '=' {
        l.pos = p_u + 2; l.tok_start = p_u; l.tok_end = p_u + 2; l.prev_tok = LTEQ; return LTEQ, GsTok.Empty;
    }
    if p_u + 1 < n && src[p_u + 1] == '<' {
        if p_u + 2 < n && src[p_u + 2] == '=' {
            l.pos = p_u + 3; l.tok_start = p_u; l.tok_end = p_u + 3; l.prev_tok = SHLEQ; return SHLEQ, GsTok.Empty;
        }
        l.pos = p_u + 2; l.tok_start = p_u; l.tok_end = p_u + 2; l.prev_tok = SHL; return SHL, GsTok.Empty;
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
                if after_w < src.len && (src[after_w] == '>' || (after_w + 2 <= src.len && src[after_w..after_w + 2] == "in")) {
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
    l.pos = p_u + 1;
    l.tok_start = p_u;
    l.tok_end = p_u + 1;
    if is_ty_lt {
        l.angle_depth += 1;
        if l.angle_bdepth.len < 64 { l.angle_bdepth.push(l.bracket_depth); }
        l.prev_tok = TY_LT;
        return TY_LT, GsTok.Span { start: p_u, len: 1 };
    }
    l.prev_tok = '<';
    return '<', GsTok.Empty;
}

fn lex_gt(l: GooseLex&, p_u: u32) -> i32, GsTok {
    let src = l.src;
    let n: u32 = src.len as! u32;
    let can_close_angle = l.angle_depth > 0
        && (l.angle_bdepth.len == 0 || l.angle_bdepth[l.angle_bdepth.len - 1] == l.bracket_depth);
    if can_close_angle {
        let can_close_two = l.angle_depth >= 2 && l.angle_bdepth.len >= 2
            && l.angle_bdepth[l.angle_bdepth.len - 2] == l.bracket_depth;
        if p_u + 1 < n && src[p_u + 1] == '>' && can_close_two {
            l.pos = p_u + 2;
            l.tok_start = p_u;
            l.tok_end = p_u + 1;
            l.angle_depth -= 1;
            if l.angle_bdepth.len > 0 { l.angle_bdepth.pop(); }
            l.pending_gt = true;
            l.pending_gt_pos = p_u + 1;
            l.prev_tok = TY_GT;
            return TY_GT, GsTok.Span { start: p_u, len: 1 };
        }
        l.pos = p_u + 1;
        l.tok_start = p_u;
        l.tok_end = p_u + 1;
        l.angle_depth -= 1;
        if l.angle_bdepth.len > 0 { l.angle_bdepth.pop(); }
        l.prev_tok = TY_GT;
        return TY_GT, GsTok.Span { start: p_u, len: 1 };
    }
    if p_u + 1 < n && src[p_u + 1] == '=' {
        l.pos = p_u + 2; l.tok_start = p_u; l.tok_end = p_u + 2; l.prev_tok = GTEQ; return GTEQ, GsTok.Empty;
    }
    if p_u + 1 < n && src[p_u + 1] == '>' {
        if p_u + 2 < n && src[p_u + 2] == '=' {
            l.pos = p_u + 3; l.tok_start = p_u; l.tok_end = p_u + 3; l.prev_tok = SHREQ; return SHREQ, GsTok.Empty;
        }
        l.pos = p_u + 2; l.tok_start = p_u; l.tok_end = p_u + 2; l.prev_tok = SHR; return SHR, GsTok.Empty;
    }
    l.pos = p_u + 1; l.tok_start = p_u; l.tok_end = p_u + 1; l.prev_tok = '>'; return '>', GsTok.Empty;
}

inline fn fn_mod_bit(src: const u8[:], start: u32) -> u32 {
    let c = src[start];
    if c == 'i' { return MOD_INLINE; }
    if c == 'c' { return MOD_CHECKFREE; }
    if c == 'a' { return MOD_ABORTFREE; }
    return MOD_TRUSTED;
}

fn lex(l: GooseLex&, ctx: GooseAst&) -> i32, GsTok {
    if l.pending_gt {
        l.pending_gt = false;
        l.angle_depth -= 1;
        if l.angle_bdepth.len > 0 { l.angle_bdepth.pop(); }
        l.tok_start = l.pending_gt_pos;
        l.tok_end = l.pending_gt_pos + 1;
        l.prev_tok = TY_GT;
        return TY_GT, GsTok.Span { start: l.pending_gt_pos, len: 1 };
    }

    let src = l.src;
    let scan = l.scan;
    let n: u32 = src.len as! u32;
    var p: u32 = l.pos as! u32;
    // Fast inline skip for whitespace (space/tab/LF); call lex_ws_and_comments on CR or comments
    while p < n && (src[p] == ' ' || src[p] == '\t' || src[p] == '\n') { p += 1; }
    if p < n && (src[p] == '\r' || (src[p] == '/' && p + 1 < n && (src[p + 1] == '/' || src[p + 1] == '*'))) {
        p = lex_ws_and_comments(l, p);
    }
    l.pos = p;

    // LSP incomplete-`.` completion recovery: synthesize 0-len IDENT after `.` before delim/EOF
    if l.lsp_mode && l.prev_tok == '.' {
        let incomplete = p >= n || src[p] == '}' || src[p] == ';' || src[p] == ')' || src[p] == ']' || src[p] == ',';
        if incomplete {
            push_diag(l, p, p, "expected member name after '.'", 0, "");
            l.tok_start = p;
            l.tok_end = p;
            l.prev_tok = IDENT;
            l.prev_start = p;
            l.prev_len = 0;
            return IDENT, GsTok.Span { start: p, len: 0 };
        }
    }

    if p >= n {
        l.tok_start = p;
        l.tok_end = p;
        l.prev_tok = 0;
        return 0, GsTok.Empty;
    }

    let c = src[p];
    match LEX_KIND[c] {
        Ident => {
            let start = p;
            if scan.len == src.len {
                p = gs_skip_ident_cont(scan, p + 1);
            } else {
                p += 1;
                while p < n && (LEX_CLS[src[p]] & 2) != 0 { p += 1; }
            }
            let word = src[start..p];
            l.pos = p;
            l.tok_start = start;
            l.tok_end = p;
            var tok, kw_act = lookup_word_slot(word);

            // Fast path: ~90% of words are ordinary identifiers
            if tok == IDENT {
                if l.prev_tok != COLONCOLON { l.prev_before_id = l.prev_tok; }
                l.prev_tok = IDENT;
                l.prev_start = start;
                l.prev_len = p - start;
                return IDENT, GsTok.Span { start: start, len: p - start };
            }

            if kw_act != KwAct.None {
                match kw_act {
                    Ctx => {
                        tok = lex_ctx_word(l, tok, p);
                        if tok == IDENT {
                            if l.prev_tok != COLONCOLON { l.prev_before_id = l.prev_tok; }
                            l.prev_tok = IDENT;
                            l.prev_start = start;
                            l.prev_len = p - start;
                            return IDENT, GsTok.Span { start: start, len: p - start };
                        }
                        if tok == KW_FN_MOD {
                            l.prev_tok = KW_FN_MOD;
                            l.prev_start = start;
                            l.prev_len = p - start;
                            return KW_FN_MOD, GsTok.Mod { bits: fn_mod_bit(src, start), start: start };
                        }
                    },
                    Extern => {
                        let ap = skip_ws_comments(src, scan, p);
                        if ap < src.len && src[ap] == '"' {
                            let after_str = skip_ws_comments(src, scan, skip_str_lit(src, ap));
                            if after_str < src.len && src[after_str] == '{' { tok = KW_EXTERN_BLK; }
                        }
                    },
                    Simd => {
                        let ns, ne = peek_word(src, scan, p);
                        if ne > ns && src[ns..ne] == "for" { tok = KW_SIMD_FOR; }
                    },
                    Const => {
                        let ns, ne = peek_word(src, scan, p);
                        if ne > ns {
                            let nw = src[ns..ne];
                            if nw == "for" {
                                let ne_u = ne as! u32;
                                l.pos = ne; l.tok_end = ne_u; l.prev_tok = KW_CONST_FOR; l.prev_start = start; l.prev_len = ne - start;
                                return KW_CONST_FOR, GsTok.Span { start: start, len: ne_u - start };
                            }
                            if nw == "if" {
                                let ne_u = ne as! u32;
                                l.pos = ne; l.tok_end = ne_u; l.prev_tok = KW_CONST_IF; l.prev_start = start; l.prev_len = ne - start;
                                return KW_CONST_IF, GsTok.Span { start: start, len: ne_u - start };
                            }
                            if nw == "assert" {
                                let after_a = skip_ws_comments(src, scan, ne);
                                let is_dotassign = after_a + 1 < src.len && src[after_a] == '.' && src[after_a + 1] == '=';
                                if after_a < src.len && src[after_a] != '=' && src[after_a] != ':' && src[after_a] != ',' && !is_dotassign {
                                    let ne_u = ne as! u32;
                                    l.pos = ne; l.tok_end = ne_u; l.prev_tok = KW_CONST_ASSERT; l.prev_start = start; l.prev_len = ne - start;
                                    return KW_CONST_ASSERT, GsTok.Span { start: start, len: ne_u - start };
                                }
                            }
                        }
                    },
                    Import => { l.in_import = true; },
                    Type => { l.in_type_alias = true; },
                    Struct => { l.in_struct_hdr = true; },
                    Enum => { l.in_struct_hdr = true; l.in_enum_hdr = true; },
                    LetVar => { l.in_var_ty = true; },
                    In => { l.in_var_ty = false; },
                    Return => {
                        let cur_d = l.paren_depth + l.bracket_depth + l.brace_depth;
                        if l.ret_depths.len < 32 { l.ret_depths.push(cur_d); }
                    },
                    Fn => {
                        let ap = skip_ws_comments(src, scan, p);
                        if ap < src.len && src[ap] != '(' {
                            l.in_fn_sig_depth = l.brace_depth;
                            l.fn_sig_saw_rp = false;
                            l.fn_sig_clause = 0;
                        }
                    },
                    None => {},
                }
            }

            l.prev_tok = tok;
            l.prev_start = start;
            l.prev_len = p - start;
            return tok, GsTok.Span { start: start, len: p - start };
        },
        Digit => { return lex_num(l, ctx, p); },
        LParen => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
            l.paren_depth += 1;
            if l.delim_pos.len < 64 { l.delim_pos.push(p); l.delim_ch.push('('); }
            l.prev_tok = '(';
            return '(', GsTok.Span { start: p, len: 1 };
        },
        RParen => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
            if l.paren_depth > 0 { l.paren_depth -= 1; }
            if l.in_fn_sig_depth == l.brace_depth && l.paren_depth == 0 { l.fn_sig_saw_rp = true; }
            pop_delim(l, ')', p);
            l.prev_tok = ')';
            return ')', GsTok.Span { start: p, len: 1 };
        },
        Comma => { l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = ','; return ',', GsTok.Empty; },
        Semi => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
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
            return ';', GsTok.Span { start: p, len: 1 };
        },
        Dot => {
            if p + 1 < n {
                let c1 = src[p + 1];
                if c1 == '.' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = DOTDOT; return DOTDOT, GsTok.Span { start: p, len: 2 }; }
                if c1 == '=' {
                    if p + 2 < n && src[p + 2] == '=' { l.pos = p + 3; l.tok_start = p; l.tok_end = p + 3; l.prev_tok = DOTEQ; return DOTEQ, GsTok.Empty; }
                    l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.in_var_ty = false; l.prev_tok = DOTASSIGN; return DOTASSIGN, GsTok.Empty;
                }
                if c1 == '!' && p + 2 < n && src[p + 2] == '=' {
                    l.pos = p + 3; l.tok_start = p; l.tok_end = p + 3; l.prev_tok = DOTNEQ; return DOTNEQ, GsTok.Empty;
                }
            }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '.'; return '.', GsTok.Span { start: p, len: 1 };
        },
        LBrack => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
            l.bracket_depth += 1;
            if l.delim_pos.len < 64 { l.delim_pos.push(p); l.delim_ch.push('['); }
            l.prev_tok = '[';
            return '[', GsTok.Span { start: p, len: 1 };
        },
        RBrack => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
            if l.bracket_depth > 0 { l.bracket_depth -= 1; }
            pop_delim(l, ']', p);
            l.prev_tok = ']';
            return ']', GsTok.Span { start: p, len: 1 };
        },
        LBrace => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
            if l.delim_pos.len < 64 { l.delim_pos.push(p); l.delim_ch.push('{'); }
            let was_fn_body = l.in_fn_sig_depth == l.brace_depth;
            if was_fn_body {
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
            if !was_fn_body && !was_struct_hdr && !in_enum_body
                && l.prev_tok != KW_ELSE && l.prev_tok != KW_LOOP && l.prev_tok != KW_DEFER && l.prev_tok != KW_EXTERN_BLK
                && is_fn_val_lbrace(src, scan, p) {
                l.in_fn_lit_params = true;
                l.prev_tok = LBRACE_FN;
                return LBRACE_FN, GsTok.Span { start: p, len: 1 };
            }
            l.prev_tok = '{';
            return '{', GsTok.Span { start: p, len: 1 };
        },
        RBrace => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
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
            pop_delim(l, '}', p);
            l.prev_tok = '}';
            return '}', GsTok.Span { start: p, len: 1 };
        },
        Colon => {
            if p + 1 < n && src[p + 1] == ':' {
                if l.prev_tok != IDENT { l.prev_before_id = l.prev_tok; }
                l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = COLONCOLON; return COLONCOLON, GsTok.Span { start: p, len: 2 };
            }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = ':'; return ':', GsTok.Empty;
        },
        Eq => {
            if p + 1 < n {
                if src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = EQ; return EQ, GsTok.Empty; }
                if src[p + 1] == '>' {
                    l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.in_var_ty = false; l.in_fn_lit_params = false; l.prev_tok = FATARROW; return FATARROW, GsTok.Empty;
                }
            }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.in_var_ty = false; l.prev_tok = '='; return '=', GsTok.Empty;
        },
        Quote => { return lex_str(l, ctx, p); },
        SQuote => { return lex_char(l, ctx, p); },
        Lt => { return lex_lt(l, p); },
        Gt => { return lex_gt(l, p); },
        Bang => {
            if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = NEQ; return NEQ, GsTok.Empty; }
            l.prev_bang_after_as = l.prev_tok == KW_AS;
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '!'; return '!', GsTok.Span { start: p, len: 1 };
        },
        Minus => {
            if p + 1 < n {
                if src[p + 1] == '>' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = ARROW; return ARROW, GsTok.Empty; }
                if src[p + 1] == '-' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = DEC; return DEC, GsTok.Span { start: p, len: 2 }; }
                if src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = MINUSEQ; return MINUSEQ, GsTok.Empty; }
            }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '-'; return '-', GsTok.Span { start: p, len: 1 };
        },
        Plus => {
            if p + 1 < n {
                if src[p + 1] == '+' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = INC; return INC, GsTok.Span { start: p, len: 2 }; }
                if src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = PLUSEQ; return PLUSEQ, GsTok.Empty; }
            }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '+'; return '+', GsTok.Empty;
        },
        Star => {
            if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = MULEQ; return MULEQ, GsTok.Empty; }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '*'; return '*', GsTok.Empty;
        },
        Slash => {
            if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = DIVEQ; return DIVEQ, GsTok.Empty; }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '/'; return '/', GsTok.Empty;
        },
        Percent => {
            if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = MODEQ; return MODEQ, GsTok.Empty; }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '%'; return '%', GsTok.Empty;
        },
        Amp => {
            if p + 1 < n {
                if src[p + 1] == '&' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = ANDAND; return ANDAND, GsTok.Empty; }
                if src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = ANDEQ; return ANDEQ, GsTok.Empty; }
            }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '&'; return '&', GsTok.Span { start: p, len: 1 };
        },
        Pipe => {
            if p + 1 < n {
                if src[p + 1] == '|' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = OROR; return OROR, GsTok.Empty; }
                if src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = OREQ; return OREQ, GsTok.Empty; }
            }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '|'; return '|', GsTok.Empty;
        },
        Caret => {
            if p + 1 < n && src[p + 1] == '=' { l.pos = p + 2; l.tok_start = p; l.tok_end = p + 2; l.prev_tok = XOREQ; return XOREQ, GsTok.Empty; }
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1; l.prev_tok = '^'; return '^', GsTok.Span { start: p, len: 1 };
        },
        Other => {
            l.pos = p + 1; l.tok_start = p; l.tok_end = p + 1;
            if c == 0 {
                push_diag(l, p, p + 1, "NUL character in source", 0, "");
            } else if c == '~' || c == '?' {
                l.prev_tok = c;
                return c, GsTok.Span { start: p, len: 1 };
            }
            l.prev_tok = c;
            return c, GsTok.Empty;
        },
    }
}

fn error(l: GooseLex&, msg: const u8[:]) {
    var nst: u32 = 0;
    var nmsg: const u8[:] = "";
    if l.delim_pos.len > 0 && l.prev_tok == 0 {
        nst = l.delim_pos[l.delim_pos.len - 1];
        nmsg = delim_open_note(l.delim_ch[l.delim_ch.len - 1]);
    }
    push_diag(l, l.tok_start, l.tok_end, msg, nst, nmsg);
}

// ============================================================================
// Line/Column Index (O(log lines) byte-offset -> 1-based line/col lookup)
// ============================================================================

struct LineIndex {
    starts: u32[>..] = [],
}

struct Loc {
    start_line: u32 = 1,
    start_col:  u32 = 1,
    end_line:   u32 = 1,
    end_col:    u32 = 1,
}

fn build_line_index(src: const u8[:]) -> LineIndex {
    var idx = LineIndex { .. };
    idx.starts.push(0);
    var i: u32 = 0;
    let n: u32 = src.len as! u32;
    while i < n {
        if src[i] == '\n' {
            idx.starts.push(i + 1);
        }
        i += 1;
    }
    return idx;
}

fn line_col(idx: const LineIndex&, byte_off: u32) -> u32, u32 {
    if idx.starts.len == 0 { return 1, 1; }
    var lo: u32 = 0;
    var hi: u32 = (idx.starts.len as! u32) - 1;
    while lo < hi {
        let mid = lo + ((hi - lo + 1) >> 1);
        if idx.starts[mid] <= byte_off {
            lo = mid;
        } else {
            hi = mid - 1;
        }
    }
    return lo + 1, (byte_off - idx.starts[lo]) + 1;
}

fn node_loc(idx: const LineIndex&, n: const GNode..&) -> Loc {
    let sl, sc = line_col(idx, node_start(n));
    let el, ec = line_col(idx, node_end(n));
    return Loc { start_line: sl, start_col: sc, end_line: el, end_col: ec };
}

fn finalize_diagnostics(src: const u8[:], l: GooseLex&, ctx: GooseAst&) {
    if l.diags.len == 0 { return; }
    let lidx = build_line_index(src);
    for d in l.diags {
        var dd = d;
        let ln, cl = line_col(lidx, dd.start);
        dd.line = ln;
        dd.col = cl;
        if dd.note_msg.len > 0 {
            let nln, ncl = line_col(lidx, dd.note_start);
            dd.note_line = nln;
            dd.note_col = ncl;
        }
        ctx.diagnostics.push(dd);
    }
}

fn parse_goose_impl(src: const u8[:], ctx: GooseAst&, use_scan: bool, lsp_mode: bool) -> bool, u8[..128] {
    let pos0: i64 = if src.len >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF { 3 } else { 0 };
    if !use_scan || src.len < 65536 {
        let empty: const u8[:] = "";
        var l = GooseLex { src: src, scan: empty, pos: pos0, lsp_mode: lsp_mode, .. };
        let rc = gs_parse(l, ctx);
        finalize_diagnostics(src, l, ctx);
        if rc != 0 || l.has_err { return false, l.err_msg; }
        return true, l.err_msg;
    }
    var scan: u8[>..] = [];
    scan.resize(src.len, 0);
    gs_scan_build(src, scan);
    var l = GooseLex { src: src, scan: scan, pos: pos0, lsp_mode: lsp_mode, .. };
    let rc = gs_parse(l, ctx);
    finalize_diagnostics(src, l, ctx);
    if rc != 0 || l.has_err {
        return false, l.err_msg;
    }
    return true, l.err_msg;
}

fn parse_goose(src: const u8[:], ctx: GooseAst&) -> bool, u8[..128] {
    return parse_goose_impl(src, ctx, true, false);
}

fn parse_goose_noscan(src: const u8[:], ctx: GooseAst&) -> bool, u8[..128] {
    return parse_goose_impl(src, ctx, false, false);
}

// LSP-mode parse: enables incomplete-`.` member completion recovery and returns partial AST + all diagnostics.
fn parse_goose_lsp(src: const u8[:], ctx: GooseAst&) -> bool, u8[..128] {
    return parse_goose_impl(src, ctx, false, true);
}

// ============================================================================
// String / Identifier Interner (FNV-1a open-addressed table)
// ============================================================================

root struct Interner {
    buf:    u8[>..]  = [],
    offs:   u32[>..] = [],
    lens:   u32[>..] = [],
    hashes: u64[>..] = [],
    slots:  u32[>..] = [], // 1-based SymId, 0 = empty, power-of-2 capacity
}

inline fn fnv1a_bytes(s: const u8[:]) -> u64 {
    var h: u64 = 14695981039346656037;
    for b in s {
        h = (h ^ b) * 1099511628211;
    }
    return h;
}

fn interner_rehash(it: Interner&, new_cap: i64) {
    it.slots.clear();
    it.slots.resize(new_cap, 0);
    let mask = (new_cap as! u64) - 1;
    for id in 0..it.offs.len {
        var idx = (it.hashes[id] & mask) as! i64;
        while it.slots[idx] != 0 {
            idx = (((idx + 1) as! u64) & mask) as! i64;
        }
        it.slots[idx] = (id as! u32) + 1;
    }
}

fn intern(it: Interner&, s: const u8[:]) -> u32 {
    if it.slots.len == 0 {
        interner_rehash(it, 64);
    } else if (it.offs.len + 1) * 10 >= it.slots.len * 7 {
        interner_rehash(it, it.slots.len * 2);
    }
    let h = fnv1a_bytes(s);
    let mask = (it.slots.len as! u64) - 1;
    var idx = (h & mask) as! i64;
    loop {
        let slot = it.slots[idx];
        if slot == 0 {
            let id = it.offs.len as! u32;
            let off = it.buf.len as! u32;
            it.buf.append(s);
            it.offs.push(off);
            it.lens.push(s.len as! u32);
            it.hashes.push(h);
            it.slots[idx] = id + 1;
            return id;
        }
        let cid = slot - 1;
        if it.hashes[cid] == h && it.lens[cid] == (s.len as! u32) {
            let o = it.offs[cid];
            if it.buf[o..o + it.lens[cid]] == s {
                return cid;
            }
        }
        idx = (((idx + 1) as! u64) & mask) as! i64;
    }
}

fn intern_lookup(it: const Interner&, s: const u8[:]) -> i64 {
    if it.slots.len == 0 { return -1; }
    let h = fnv1a_bytes(s);
    let mask = (it.slots.len as! u64) - 1;
    var idx = (h & mask) as! i64;
    loop {
        let slot = it.slots[idx];
        if slot == 0 { return -1; }
        let cid = slot - 1;
        if it.hashes[cid] == h && it.lens[cid] == (s.len as! u32) {
            let o = it.offs[cid];
            if it.buf[o..o + it.lens[cid]] == s {
                return cid;
            }
        }
        idx = (((idx + 1) as! u64) & mask) as! i64;
    }
}

fn intern_str(it: const Interner&, id: u32) -> const u8[:] {
    if id >= it.offs.len { return ""; }
    let o = it.offs[id];
    return it.buf[o..o + it.lens[id]];
}

// ============================================================================
// Module Symbol / Import / Const-Expansion Extractor & Multi-File ModuleGraph
// ============================================================================

struct ImportEntry {
    path_id:     u32  = 0,
    pkg_id:      u32  = 0,
    has_pkg:     bool = false,
    is_relative: bool = false,
    start:       u32  = 0,
    end:         u32  = 0,
}

struct NsAlias {
    alias_id:  u32 = 0,
    target_id: u32 = 0,
    start:     u32 = 0,
    end:       u32 = 0,
}

enum SymKind { Fn, Struct, Enum, TypeAlias, Var, Const, ExternFn }

struct SymEntry {
    name_id: u32     = 0,
    kind:    SymKind = SymKind.Fn,
    mods:    u32     = 0,
    start:   u32     = 0,
    end:     u32     = 0,
}

struct ConstExpansionSite {
    kind:  u8  = 0, // 0=const_for_stmt, 1=const_for_init, 2=const_for_arms, 3=const_if, 4=const_assert
    start: u32 = 0,
    end:   u32 = 0,
}

root struct ModuleInfo {
    ns_id:       u32                     = 0,
    has_ns:      bool                    = false,
    ns_aliases:  NsAlias[>..]            = [],
    imports:     ImportEntry[>..]        = [],
    symbols:     SymEntry[>..]           = [],
    const_sites: ConstExpansionSite[>..] = [],
}

recursive fn collect_import_path(src: const u8[:], n: const GNode..&, dst: u8[>..]&) {
    match n {
        List &x => {
            let nx = x.next;
            if nx {
                collect_import_path(src, nx, dst);
                dst.push('.');
            }
            collect_import_path(src, x.item, dst);
        },
        Ident &x => {
            if x.start + x.len <= src.len { dst.append(src[x.start..x.start + x.len]); }
        },
        _ => {},
    }
}

recursive fn collect_var_names(src: const u8[:], n: const GNode..&, kind: SymKind, st: u32, en: u32, it: Interner&, info: ModuleInfo&) {
    match n {
        List &x => {
            let nx = x.next;
            if nx { collect_var_names(src, nx, kind, st, en, it, info); }
            collect_var_names(src, x.item, kind, st, en, it, info);
        },
        _ => {
            let txt = node_text(src, n);
            if txt.len > 0 {
                info.symbols.push(SymEntry { name_id: intern(it, txt), kind: kind, mods: 0, start: st, end: en });
            }
        },
    }
}

recursive fn collect_const_sites_opt(n: const GNode..?, info: ModuleInfo&) {
    guard n else { return; }
    collect_const_sites(n, info);
}

recursive fn collect_const_sites(n: const GNode..&, info: ModuleInfo&) {
    match n {
        ConstFor &x => {
            info.const_sites.push(ConstExpansionSite { kind: x.kind, start: x.start, end: x.end });
            collect_const_sites(x.body, info);
        },
        ConstIf &x => {
            info.const_sites.push(ConstExpansionSite { kind: 3, start: x.start, end: x.end });
            collect_const_sites(x.then_b, info);
            collect_const_sites_opt(x.else_b, info);
        },
        ConstAssert &x => {
            info.const_sites.push(ConstExpansionSite { kind: 4, start: x.start, end: x.end });
        },
        Block &x => {
            collect_const_sites_opt(x.stmts, info);
            collect_const_sites_opt(x.tail, info);
        },
        FnDecl &x => { collect_const_sites_opt(x.body, info); },
        IfExpr &x => {
            collect_const_sites(x.then_b, info);
            collect_const_sites_opt(x.else_b, info);
        },
        WhileExpr &x => { collect_const_sites(x.body, info); },
        LoopExpr &x => { collect_const_sites(x.body, info); },
        ForExpr &x => { collect_const_sites(x.body, info); },
        MatchExpr &x => { collect_const_sites_opt(x.arms, info); },
        MatchArm &x => { collect_const_sites(x.body, info); },
        StructLit &x => { collect_const_sites_opt(x.inits, info); },
        FieldInit &x => { collect_const_sites(x.val, info); },
        FnVal &x => { collect_const_sites_opt(x.body, info); },
        Call &x => {
            collect_const_sites_opt(x.args, info);
            collect_const_sites_opt(x.trailing, info);
        },
        VarDecl &x => { collect_const_sites_opt(x.init, info); },
        AssignStmt &x => { collect_const_sites(x.rhs, info); },
        ReturnStmt &x => { collect_const_sites_opt(x.val, info); },
        GuardStmt &x => { collect_const_sites_opt(x.alt, info); },
        DeferStmt &x => { collect_const_sites(x.body, info); },
        List &x => {
            collect_const_sites_opt(x.next, info);
            collect_const_sites(x.item, info);
        },
        _ => {},
    }
}

recursive fn collect_extern_syms(src: const u8[:], n: const GNode..&, it: Interner&, info: ModuleInfo&) {
    match n {
        List &x => {
            let nx = x.next;
            if nx { collect_extern_syms(src, nx, it, info); }
            collect_extern_syms(src, x.item, it, info);
        },
        FnDecl &x => {
            let nm = node_text(src, x.name);
            if nm.len > 0 {
                info.symbols.push(SymEntry { name_id: intern(it, nm), kind: SymKind.ExternFn, mods: x.mods, start: x.start, end: x.end });
            }
        },
        _ => {},
    }
}

recursive fn extract_top_items(src: const u8[:], ast: const GooseAst&, n: const GNode..&, it: Interner&, info: ModuleInfo&) {
    match n {
        List &x => {
            let nx = x.next;
            if nx { extract_top_items(src, ast, nx, it, info); }
            extract_top_items(src, ast, x.item, it, info);
        },
        NsDecl &x => {
            let nm = node_text(src, x.name);
            let at = x.alias_target;
            if at {
                let tgt = node_text(src, at);
                info.ns_aliases.push(NsAlias { alias_id: intern(it, nm), target_id: intern(it, tgt), start: x.start, end: x.end });
            } else {
                info.ns_id = intern(it, nm);
                info.has_ns = true;
            }
        },
        ImportDecl &x => {
            var pbuf: u8[>..] = [];
            collect_import_path(src, x.path, pbuf);
            let pid = intern(it, pbuf);
            var pkg_id: u32 = 0;
            var has_pkg = false;
            let pk = x.pkg;
            if pk {
                pkg_id = intern(it, str_lit_text(ast, pk));
                has_pkg = true;
            }
            info.imports.push(ImportEntry {
                path_id: pid, pkg_id: pkg_id, has_pkg: has_pkg,
                is_relative: x.is_relative, start: x.start, end: x.end,
            });
        },
        FnDecl &x => {
            let nm = node_text(src, x.name);
            let k = if (x.mods & MOD_EXTERN) != 0 { SymKind.ExternFn } else { SymKind.Fn };
            info.symbols.push(SymEntry { name_id: intern(it, nm), kind: k, mods: x.mods, start: x.start, end: x.end });
            collect_const_sites_opt(x.body, info);
        },
        StructDecl &x => {
            let nm = node_text(src, x.name);
            info.symbols.push(SymEntry { name_id: intern(it, nm), kind: SymKind.Struct, mods: if x.is_root { 1 } else { 0 }, start: x.start, end: x.end });
        },
        EnumDecl &x => {
            let nm = node_text(src, x.name);
            info.symbols.push(SymEntry { name_id: intern(it, nm), kind: SymKind.Enum, mods: 0, start: x.start, end: x.end });
        },
        TypeAlias &x => {
            let nm = node_text(src, x.name);
            info.symbols.push(SymEntry { name_id: intern(it, nm), kind: SymKind.TypeAlias, mods: 0, start: x.start, end: x.end });
        },
        VarDecl &x => {
            let k = if (x.flags & VAR_CONST) != 0 { SymKind.Const } else { SymKind.Var };
            collect_var_names(src, x.names, k, x.start, x.end, it, info);
            collect_const_sites_opt(x.init, info);
        },
        ExternBlk &x => {
            let mb = x.members;
            if mb { collect_extern_syms(src, mb, it, info); }
        },
        _ => {},
    }
}

fn extract_module_info(src: const u8[:], ast: const GooseAst&, it: Interner&, info: ModuleInfo&) {
    for r in ast.roots {
        extract_top_items(src, ast, r, it, info);
    }
}

// Multi-file module graph: shares one Interner, resolves local/named imports, detects cycles & computes topological order.
struct GraphEdge {
    from_mod: i32 = 0,
    to_mod:   i32 = 0,
}

struct UnresolvedImport {
    mod_idx: i32 = 0,
    path_id: u32 = 0,
    start:   u32 = 0,
}

struct ModuleRecord {
    name_id:  u32  = 0,
    ns_id:    u32  = 0,
    has_ns:   bool = false,
    ok:       bool = true,
    imp_off:  u32  = 0,
    imp_len:  u32  = 0,
    sym_off:  u32  = 0,
    sym_len:  u32  = 0,
    site_off: u32  = 0,
    site_len: u32  = 0,
}

root struct ModuleGraph {
    modules:     ModuleRecord[>..]       = [],
    all_imports: ImportEntry[>..]        = [],
    all_symbols: SymEntry[>..]           = [],
    all_sites:   ConstExpansionSite[>..] = [],
    edges:       GraphEdge[>..]          = [],
    unresolved:  UnresolvedImport[>..]   = [],
}

fn graph_add_module(g: ModuleGraph&, it: Interner&, mod_name: const u8[:], src: const u8[:], ast: GooseAst&) -> i32, bool {
    let ok, _ = parse_goose(src, ast);
    var info = ModuleInfo { .. };
    extract_module_info(src, ast, it, info);
    let ioff = g.all_imports.len as! u32;
    for imp in info.imports { g.all_imports.push(imp); }
    let soff = g.all_symbols.len as! u32;
    for sym in info.symbols { g.all_symbols.push(sym); }
    let coff = g.all_sites.len as! u32;
    for st in info.const_sites { g.all_sites.push(st); }
    let idx = g.modules.len as! i32;
    g.modules.push(ModuleRecord {
        name_id: intern(it, mod_name),
        ns_id: info.ns_id,
        has_ns: info.has_ns,
        ok: ok,
        imp_off: ioff,
        imp_len: info.imports.len as! u32,
        sym_off: soff,
        sym_len: info.symbols.len as! u32,
        site_off: coff,
        site_len: info.const_sites.len as! u32,
    });
    return idx, ok;
}

fn graph_find_module(g: const ModuleGraph&, path_id: u32) -> i32 {
    for m, idx in g.modules {
        if m.name_id == path_id || (m.has_ns && m.ns_id == path_id) {
            return idx as! i32;
        }
    }
    return -1;
}

fn graph_resolve_imports(g: ModuleGraph&) {
    g.edges.clear();
    g.unresolved.clear();
    for mi in 0..g.modules.len {
        let m = g.modules[mi];
        let iend = m.imp_off + m.imp_len;
        for k in m.imp_off..iend {
            let imp = g.all_imports[k];
            if imp.has_pkg { continue; }
            let tgt = graph_find_module(g, imp.path_id);
            if tgt >= 0 {
                g.edges.push(GraphEdge { from_mod: mi as! i32, to_mod: tgt });
            } else if imp.is_relative {
                g.unresolved.push(UnresolvedImport { mod_idx: mi as! i32, path_id: imp.path_id, start: imp.start });
            }
        }
    }
}

// Kahn's topological sort: dependencies come BEFORE importers. Returns false if a cycle exists.
fn graph_topo_order(g: const ModuleGraph&, order: i32[>..]&) -> bool {
    order.clear();
    let n = g.modules.len;
    var indeg: i32[>..] = [];
    indeg.resize(n, 0);
    // Edge (from_mod imports to_mod) => to_mod must precede from_mod
    for e in g.edges {
        if e.from_mod >= 0 && e.from_mod < n && e.to_mod >= 0 && e.to_mod < n {
            indeg[e.from_mod] += 1;
        }
    }
    var q: i32[>..] = [];
    for i in 0..n {
        if indeg[i] == 0 { q.push(i as! i32); }
    }
    var qi: i64 = 0;
    while qi < q.len {
        let u = q[qi];
        qi += 1;
        order.push(u);
        for e in g.edges {
            if e.to_mod == u {
                indeg[e.from_mod] -= 1;
                if indeg[e.from_mod] == 0 { q.push(e.from_mod); }
            }
        }
    }
    return order.len == n;
}
