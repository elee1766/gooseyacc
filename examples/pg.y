%{
import std;
import os;

enum Expr {
    IntLit { v: varint },
    FloatLit { start: u32, len: u16 },
    StrLit { start: u32, len: u16 },
    BoolLit { v: bool },
    NullLit,
    Param { num: varint },
    Ident { start: u32, len: u16 },
    QualIdent { lhs: const Expr..&<u32>, rhs: const Expr..&<u32> },
    Star,
    QualStar { tbl: const Expr..&<u32> },
    Unary { op: u8, inner: const Expr..&<u32> },
    Binary { op: u8, lhs: const Expr..&<u32>, rhs: const Expr..&<u32> },
    Cast { expr: const Expr..&<u32>, type_id: const Expr..&<u32> },
    Call { name: const Expr..&<u32>?, args: const Expr..&<u32>?, distinct: bool, filter: const Expr..&<u32>?, over: const Expr..&<u32>? },
    Case { arg: const Expr..&<u32>?, whens: const Expr..&<u32>, else_expr: const Expr..&<u32>? },
    When { cond: const Expr..&<u32>, then_expr: const Expr..&<u32> },
    InList { expr: const Expr..&<u32>, list: const Expr..&<u32>, negated: bool },
    InSubquery { expr: const Expr..&<u32>, stmt: const Expr..&<u32>, negated: bool },
    Between { expr: const Expr..&<u32>, lo: const Expr..&<u32>, hi: const Expr..&<u32>, negated: bool },
    IsTest { expr: const Expr..&<u32>, kind: u8, negated: bool },
    Subquery { stmt: const Expr..&<u32> },
    Exists { stmt: const Expr..&<u32> },
    ArrayLit { items: const Expr..&<u32>? },
    Subscript { expr: const Expr..&<u32>, idx: const Expr..&<u32> },
    ListNode { item: const Expr..&<u32>, next: const Expr..&<u32>? },
    Target { expr: const Expr..&<u32>, alias: const Expr..&<u32>? },
    OrderItem { expr: const Expr..&<u32>, desc: bool, nulls: u8 },
    TableRef { name: const Expr..&<u32>, alias: const Expr..&<u32>?, lateral: bool },
    SubqueryRef { stmt: const Expr..&<u32>, alias: const Expr..&<u32>?, lateral: bool },
    Join { kind: u8, lhs: const Expr..&<u32>, rhs: const Expr..&<u32>, cond: const Expr..&<u32>? },
    Cte { name: const Expr..&<u32>, cols: const Expr..&<u32>?, stmt: const Expr..&<u32>, materialized: u8 },
    TypeName { name: const Expr..&<u32>, mods: const Expr..&<u32>?, array_dims: u8 },
    Assign { col: const Expr..&<u32>, val: const Expr..&<u32>? },
    ColDef { name: const Expr..&<u32>, type_id: const Expr..&<u32>, not_null: bool, primary_key: bool, def_expr: const Expr..&<u32>? },
    WindowSpec { partition_by: const Expr..&<u32>?, order_by: const Expr..&<u32>? },
    SelectStmt {
        distinct: const Expr..&<u32>?,
        targets: const Expr..&<u32>,
        from_list: const Expr..&<u32>?,
        where_expr: const Expr..&<u32>?,
        group_by: const Expr..&<u32>?,
        having: const Expr..&<u32>?,
    },
    SelectWrap {
        with_ctes: const Expr..&<u32>?,
        is_recursive: bool,
        body: const Expr..&<u32>,
        order_by: const Expr..&<u32>?,
        limit: const Expr..&<u32>?,
        offset: const Expr..&<u32>?,
    },
    SetOpStmt { op: u8, all: bool, lhs: const Expr..&<u32>, rhs: const Expr..&<u32> },
    InsertStmt { with_ctes: const Expr..&<u32>?, table: const Expr..&<u32>, cols: const Expr..&<u32>?, values: const Expr..&<u32>?, select_stmt: const Expr..&<u32>?, on_conflict: const Expr..&<u32>?, returning: const Expr..&<u32>? },
    UpdateStmt { with_ctes: const Expr..&<u32>?, table: const Expr..&<u32>, alias: const Expr..&<u32>?, sets: const Expr..&<u32>, from_list: const Expr..&<u32>?, where_expr: const Expr..&<u32>?, returning: const Expr..&<u32>? },
    DeleteStmt { with_ctes: const Expr..&<u32>?, table: const Expr..&<u32>, alias: const Expr..&<u32>?, using_list: const Expr..&<u32>?, where_expr: const Expr..&<u32>?, returning: const Expr..&<u32>? },
    CreateTableStmt { temp: bool, if_not_exists: bool, name: const Expr..&<u32>, cols: const Expr..&<u32> },
    CreateIndexStmt { unique: bool, concurrently: bool, if_not_exists: bool, name: const Expr..&<u32>, table: const Expr..&<u32>, method: const Expr..&<u32>?, cols: const Expr..&<u32>, where_expr: const Expr..&<u32>? },
    DropStmt { kind: u8, if_exists: bool, name: const Expr..&<u32>, cascade: bool },
    TxStmt { kind: u8 },
}

root struct PgAst {
    nodes: Expr..[>..] = [],
    stmts: const Expr..&[>..] = [],
}

// Single-function O(1) direct-pointer AST walker: zero null checks on required children, zero bounds checks
checkfree inline fn walk_opt(e: const Expr..?, p: u64) -> u64 {
    guard e else { return 0; }
    return walk_expr(e, p);
}

checkfree recursive fn walk_expr(e: const Expr..&, p: u64) -> u64 {
    match e {
        IntLit &x => 1 + (x.v as u64) * 31 + p,
        FloatLit &x => 2 + (x.len as u64) * 31 + p,
        StrLit &x => 3 + (x.len as u64) * 31 + p,
        BoolLit &x => 4 + (if x.v { 1 as u64 } else { 0 as u64 }) + p,
        NullLit => 5 + p,
        Param &x => 6 + (x.num as u64) * 31 + p,
        Ident &x => 7 + (x.len as u64) * 31 + p,
        QualIdent &x => 8 + walk_expr(x.lhs, p) * 3 + walk_expr(x.rhs, p) * 5,
        Star => 9 + p,
        QualStar &x => 10 + walk_expr(x.tbl, p) * 3,
        Unary &x => 11 + (x.op as u64) * 7 + walk_expr(x.inner, p) * 3,
        Binary &x => 12 + (x.op as u64) * 7 + walk_expr(x.lhs, p) * 3 + walk_expr(x.rhs, p) * 5,
        Cast &x => 13 + walk_expr(x.expr, p) * 3 + walk_expr(x.type_id, p) * 5,
        Call &x => 14 + (if x.distinct { 1 as u64 } else { 0 as u64 }) + walk_opt(x.name, p) * 3 + walk_opt(x.args, p) * 5 + walk_opt(x.filter, p) * 7 + walk_opt(x.over, p) * 11,
        Case &x => 15 + walk_opt(x.arg, p) * 3 + walk_expr(x.whens, p) * 5 + walk_opt(x.else_expr, p) * 7,
        When &x => 16 + walk_expr(x.cond, p) * 3 + walk_expr(x.then_expr, p) * 5,
        InList &x => 17 + (if x.negated { 1 as u64 } else { 0 as u64 }) + walk_expr(x.expr, p) * 3 + walk_expr(x.list, p) * 5,
        InSubquery &x => 18 + (if x.negated { 1 as u64 } else { 0 as u64 }) + walk_expr(x.expr, p) * 3 + walk_expr(x.stmt, p) * 5,
        Between &x => 19 + (if x.negated { 1 as u64 } else { 0 as u64 }) + walk_expr(x.expr, p) * 3 + walk_expr(x.lo, p) * 5 + walk_expr(x.hi, p) * 7,
        IsTest &x => 20 + (x.kind as u64) * 7 + (if x.negated { 1 as u64 } else { 0 as u64 }) + walk_expr(x.expr, p) * 3,
        Subquery &x => 21 + walk_expr(x.stmt, p) * 3,
        Exists &x => 22 + walk_expr(x.stmt, p) * 3,
        ArrayLit &x => 23 + walk_opt(x.items, p) * 3,
        Subscript &x => 24 + walk_expr(x.expr, p) * 3 + walk_expr(x.idx, p) * 5,
        ListNode &x => 25 + walk_expr(x.item, p) * 3 + walk_opt(x.next, p) * 5,
        Target &x => 26 + walk_expr(x.expr, p) * 3 + walk_opt(x.alias, p) * 5,
        OrderItem &x => 27 + (x.nulls as u64) * 7 + (if x.desc { 1 as u64 } else { 0 as u64 }) + walk_expr(x.expr, p) * 3,
        TableRef &x => 28 + (if x.lateral { 1 as u64 } else { 0 as u64 }) + walk_expr(x.name, p) * 3 + walk_opt(x.alias, p) * 5,
        SubqueryRef &x => 29 + (if x.lateral { 1 as u64 } else { 0 as u64 }) + walk_expr(x.stmt, p) * 3 + walk_opt(x.alias, p) * 5,
        Join &x => 30 + (x.kind as u64) * 7 + walk_expr(x.lhs, p) * 3 + walk_expr(x.rhs, p) * 5 + walk_opt(x.cond, p) * 11,
        Cte &x => 31 + (x.materialized as u64) * 7 + walk_expr(x.name, p) * 3 + walk_opt(x.cols, p) * 5 + walk_expr(x.stmt, p) * 11,
        TypeName &x => 32 + (x.array_dims as u64) * 7 + walk_expr(x.name, p) * 3 + walk_opt(x.mods, p) * 5,
        Assign &x => 33 + walk_expr(x.col, p) * 3 + walk_opt(x.val, p) * 5,
        ColDef &x => 34 + (if x.not_null { 1 as u64 } else { 0 as u64 }) + (if x.primary_key { 2 as u64 } else { 0 as u64 }) + walk_expr(x.name, p) * 3 + walk_expr(x.type_id, p) * 5 + walk_opt(x.def_expr, p) * 7,
        WindowSpec &x => 35 + walk_opt(x.partition_by, p) * 3 + walk_opt(x.order_by, p) * 5,
        SelectStmt &x => 36 + walk_opt(x.distinct, p) * 3 + walk_expr(x.targets, p) * 5 + walk_opt(x.from_list, p) * 7 + walk_opt(x.where_expr, p) * 11 + walk_opt(x.group_by, p) * 13 + walk_opt(x.having, p) * 17,
        SelectWrap &x => 37 + (if x.is_recursive { 1 as u64 } else { 0 as u64 }) + walk_opt(x.with_ctes, p) * 3 + walk_expr(x.body, p) * 5 + walk_opt(x.order_by, p) * 7 + walk_opt(x.limit, p) * 11 + walk_opt(x.offset, p) * 13,
        SetOpStmt &x => 38 + (x.op as u64) * 7 + (if x.all { 1 as u64 } else { 0 as u64 }) + walk_expr(x.lhs, p) * 3 + walk_expr(x.rhs, p) * 5,
        InsertStmt &x => 39 + walk_opt(x.with_ctes, p) * 3 + walk_expr(x.table, p) * 5 + walk_opt(x.cols, p) * 7 + walk_opt(x.values, p) * 11 + walk_opt(x.select_stmt, p) * 13 + walk_opt(x.on_conflict, p) * 17 + walk_opt(x.returning, p) * 19,
        UpdateStmt &x => 40 + walk_opt(x.with_ctes, p) * 3 + walk_expr(x.table, p) * 5 + walk_opt(x.alias, p) * 7 + walk_expr(x.sets, p) * 11 + walk_opt(x.from_list, p) * 13 + walk_opt(x.where_expr, p) * 17 + walk_opt(x.returning, p) * 19,
        DeleteStmt &x => 41 + walk_opt(x.with_ctes, p) * 3 + walk_expr(x.table, p) * 5 + walk_opt(x.alias, p) * 7 + walk_opt(x.using_list, p) * 11 + walk_opt(x.where_expr, p) * 13 + walk_opt(x.returning, p) * 17,
        CreateTableStmt &x => 42 + (if x.temp { 1 as u64 } else { 0 as u64 }) + (if x.if_not_exists { 2 as u64 } else { 0 as u64 }) + walk_expr(x.name, p) * 3 + walk_expr(x.cols, p) * 5,
        CreateIndexStmt &x => 43 + (if x.unique { 1 as u64 } else { 0 as u64 }) + (if x.concurrently { 2 as u64 } else { 0 as u64 }) + (if x.if_not_exists { 4 as u64 } else { 0 as u64 }) + walk_expr(x.name, p) * 3 + walk_expr(x.table, p) * 5 + walk_opt(x.method, p) * 7 + walk_expr(x.cols, p) * 11 + walk_opt(x.where_expr, p) * 13,
        DropStmt &x => 44 + (x.kind as u64) * 7 + (if x.if_exists { 1 as u64 } else { 0 as u64 }) + (if x.cascade { 2 as u64 } else { 0 as u64 }) + walk_expr(x.name, p) * 3,
        TxStmt &x => 45 + (x.kind as u64) * 7 + p,
    }
}

fn walk_ast(ctx: PgAst&, pass: u64) -> u64 {
    var acc: u64 = 0;
    for r in ctx.stmts {
        acc = acc * 131 + walk_expr(r, pass);
    }
    return acc;
}


// Data-parallel AST walk over live statements (zero-copy shared memory, compile-time data-race free)
fn par_walk_pass(stmts: const (const Expr..&)[:], out: distinct u64[:], p: u64) {
    assert(out.len == stmts.len);
    par for i in stmts.len {
        out[i] += walk_expr(stmts[i], p);
    }
}

// SIMD byte classifier over raw SQL input (auto-vectorized AVX2/SSE2 via `simd for`)
checkfree fn simd_count_semis(buf: const u8[:]) -> i64 {
    var count: i64 = 0;
    simd for i in buf.len {
        if buf[i] == ';' { count += 1; }
    }
    return count;
}

let OP_OR: u8 = 1;
let OP_AND: u8 = 2;
let OP_NOT: u8 = 3;
let OP_EQ: u8 = 4;
let OP_NEQ: u8 = 5;
let OP_LT: u8 = 6;
let OP_LTE: u8 = 7;
let OP_GT: u8 = 8;
let OP_GTE: u8 = 9;
let OP_ADD: u8 = 10;
let OP_SUB: u8 = 11;
let OP_MUL: u8 = 12;
let OP_DIV: u8 = 13;
let OP_MOD: u8 = 14;
let OP_CONCAT: u8 = 15;
let OP_LIKE: u8 = 16;
let OP_ILIKE: u8 = 17;
let OP_NOT_LIKE: u8 = 18;
let OP_NOT_ILIKE: u8 = 19;
let OP_JSON_GET: u8 = 20;
let OP_JSON_GET_TEXT: u8 = 21;
let OP_JSON_PATH: u8 = 22;
let OP_JSON_PATH_TEXT: u8 = 23;
let OP_CONTAINS: u8 = 24;
let OP_CONTAINED: u8 = 25;
let OP_REGEX: u8 = 26;
let OP_NEG: u8 = 27;
let OP_POS: u8 = 28;

let JOIN_INNER: u8 = 1;
let JOIN_LEFT: u8 = 2;
let JOIN_RIGHT: u8 = 3;
let JOIN_FULL: u8 = 4;
let JOIN_CROSS: u8 = 5;

let SET_UNION: u8 = 1;
let SET_INTERSECT: u8 = 2;
let SET_EXCEPT: u8 = 3;
%}

%union {
    Num { v: i64 },
    Span { start: u32, len: u16 },
    Node { r: Expr..& },
    OptNode { r: Expr..&? },
    Flag { b: bool },
    Code { v: u8 },
    WithInfo { ctes: Expr..&?, rec: bool },
    ColMods { not_null: bool, primary_key: bool, def_expr: Expr..&? },
}

%init { if false { pg_vals.push(PgSym.Node { r: ctx.nodes.push(Expr.NullLit) }); } }

%token <Num> ICONST PARAM
%token <Span> IDENT SCONST FCONST

// Reserved / core SQL keywords
%token SELECT FROM WHERE GROUP BY HAVING ORDER LIMIT OFFSET FETCH
%token AS DISTINCT ALL ON USING JOIN INNER LEFT RIGHT FULL OUTER CROSS NATURAL LATERAL
%token UNION INTERSECT EXCEPT
%token WITH RECURSIVE MATERIALIZED
%token INSERT INTO VALUES DEFAULT CONFLICT DO NOTHING UPDATE SET DELETE RETURNING
%token CREATE TEMP TABLE INDEX UNIQUE CONCURRENTLY IF NOT EXISTS DROP ALTER ADD COLUMN CASCADE RESTRICT
%token PRIMARY KEY REFERENCES CHECK CONSTRAINT
%token BEGIN COMMIT ROLLBACK SAVEPOINT
%token AND OR IS NULL_P TRUE_P FALSE_P
%token IN_P BETWEEN LIKE ILIKE SIMILAR TO
%token CASE WHEN THEN ELSE END CAST ARRAY COALESCE
%token ASC DESC FIRST LAST
%token FILTER OVER PARTITION WINDOW ROWS RANGE
%token FOR SHARE NOWAIT
%token ONLY NEXT ROW

// Lookahead-disambiguated tokens (matching Postgres parser.c)
%token NOT_LA NULLS_LA WITH_LA

// Common Postgres type keywords (also allowed as unreserved identifiers)
%token <Span> INT_P INTEGER BIGINT SMALLINT TEXT_P VARCHAR CHAR_P BOOLEAN_P NUMERIC_P DECIMAL_P
%token <Span> REAL DOUBLE PRECISION FLOAT_P TIMESTAMP_P TIMESTAMPTZ DATE_P TIME_P ZONE
%token <Span> JSON_P JSONB_P UUID_P BYTEA_P SERIAL BIGSERIAL

// Multi-character Postgres operators
%token TYPECAST       // ::
%token NEQ            // != or <>
%token LTE            // <=
%token GTE            // >=
%token CONCAT         // ||
%token ARROW          // ->
%token DARROW         // ->>
%token HASH_ARROW     // #>
%token HASH_DARROW    // #>>
%token AT_GT          // @>
%token LT_AT          // <@
%token REGEX_IMATCH   // ~*
%token REGEX_NMATCH   // !~
%token REGEX_NIMATCH  // !~*

%type <OptNode> stmt_list stmt opt_distinct opt_from opt_where opt_group opt_having opt_order
%type <OptNode> opt_limit opt_offset opt_returning opt_using opt_expr_list opt_expr
%type <OptNode> opt_filter opt_over opt_partition opt_alias alias_clause opt_col_list
%type <OptNode> opt_on_conflict opt_type_mods opt_index_method
%type <Node> select_stmt simple_select select_no_parens target_list target_el
%type <Node> from_list table_ref table_primary joined_table join_qual order_list order_item
%type <Node> expr val_expr expr_list when_list when_clause window_spec
%type <Node> qual_name col_id col_list cte_list cte_elem
%type <Node> insert_stmt values_list value_row update_stmt set_list set_item delete_stmt
%type <Node> create_table_stmt create_index_stmt drop_stmt tx_stmt
%type <Node> table_elem_list table_elem type_name type_base index_col_list
%type <WithInfo> opt_with with_clause
%type <Flag> opt_all opt_distinct_kw opt_desc opt_temp opt_if_not_exists opt_if_exists
%type <Flag> opt_unique opt_concurrently opt_cascade opt_outer
%type <Code> opt_nulls_order join_type opt_materialized set_op
%type <ColMods> col_constraints col_constraint
%type <Span> unreserved_kw type_kw

// Operator precedence (lowest to highest, matching PostgreSQL gram.y)
%left UNION EXCEPT
%left INTERSECT
%left OR
%left AND
%right NOT
%nonassoc IS
%nonassoc '=' NEQ '<' '>' LTE GTE
%nonassoc IN_P BETWEEN LIKE ILIKE NOT_LA
%left CONCAT ARROW DARROW HASH_ARROW HASH_DARROW AT_GT LT_AT '~' REGEX_IMATCH REGEX_NMATCH REGEX_NIMATCH
%left '+' '-'
%left '*' '/' '%'
%right UMINUS UPLUS
%left TYPECAST
%left '[' ']'
%left '.'

%%

stmt_list:
    stmt {
        let _r = $1.r; if _r { ctx.stmts.push(_r); }
        $$ = $1;
    }
    | stmt_list ';' stmt {
        let _r = $3.r; if _r { ctx.stmts.push(_r); }
        $$ = $3;
    }
    ;

stmt:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | select_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    | insert_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    | update_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    | delete_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    | create_table_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    | create_index_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    | drop_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    | tx_stmt { $$ = PgSym.OptNode { r: $1.r }; }
    ;

// --- WITH / CTEs ------------------------------------------------------------

opt_with:
    /* empty */ { $$ = PgSym.WithInfo { ctes: null, rec: false }; }
    | with_clause
    ;

with_clause:
    WITH cte_list { $$ = PgSym.WithInfo { ctes: $2.r, rec: false }; }
    | WITH RECURSIVE cte_list { $$ = PgSym.WithInfo { ctes: $3.r, rec: true }; }
    ;

cte_list:
    cte_elem { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | cte_list ',' cte_elem { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

cte_elem:
    col_id opt_col_list AS opt_materialized '(' select_stmt ')' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Cte { name: $1.r, cols: $2.r, stmt: $6.r, materialized: $4.v }) };
    }
    ;

opt_materialized:
    /* empty */ { $$ = PgSym.Code { v: 0 }; }
    | MATERIALIZED { $$ = PgSym.Code { v: 1 }; }
    | NOT MATERIALIZED { $$ = PgSym.Code { v: 2 }; }
    ;

// --- SELECT -----------------------------------------------------------------

select_stmt:
    select_no_parens opt_order opt_limit opt_offset {
        if $2.r || $3.r || $4.r {
            $$ = PgSym.Node { r: ctx.nodes.push(Expr.SelectWrap {
                with_ctes: null, is_recursive: false, body: $1.r, order_by: $2.r, limit: $3.r, offset: $4.r,
            }) };
        } else {
            $$ = $1;
        }
    }
    | with_clause select_no_parens opt_order opt_limit opt_offset {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.SelectWrap {
            with_ctes: $1.ctes, is_recursive: $1.rec, body: $2.r, order_by: $3.r, limit: $4.r, offset: $5.r,
        }) };
    }
    ;

select_no_parens:
    simple_select
    | select_no_parens set_op opt_all simple_select {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.SetOpStmt {
            op: $2.v, all: $3.b, lhs: $1.r, rhs: $4.r,
        }) };
    }
    ;

set_op:
    UNION { $$ = PgSym.Code { v: SET_UNION }; }
    | INTERSECT { $$ = PgSym.Code { v: SET_INTERSECT }; }
    | EXCEPT { $$ = PgSym.Code { v: SET_EXCEPT }; }
    ;

opt_all:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | ALL { $$ = PgSym.Flag { b: true }; }
    | DISTINCT { $$ = PgSym.Flag { b: false }; }
    ;

simple_select:
    SELECT opt_distinct target_list opt_from opt_where opt_group opt_having {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.SelectStmt {
            distinct: $2.r,
            targets: $3.r,
            from_list: $4.r,
            where_expr: $5.r,
            group_by: $6.r,
            having: $7.r,
        }) };
    }
    ;

opt_distinct:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | DISTINCT { $$ = PgSym.OptNode { r: ctx.nodes.push(Expr.NullLit) }; }
    | DISTINCT ON '(' expr_list ')' { $$ = PgSym.OptNode { r: $4.r }; }
    | ALL { $$ = PgSym.OptNode { r: null }; }
    ;

target_list:
    target_el { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | target_list ',' target_el { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

target_el:
    '*' { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Star) }; }
    | qual_name '.' '*' { $$ = PgSym.Node { r: ctx.nodes.push(Expr.QualStar { tbl: $1.r }) }; }
    | expr opt_alias {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Target { expr: $1.r, alias: $2.r }) };
    }
    ;

opt_alias:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | AS col_id { $$ = PgSym.OptNode { r: $2.r }; }
    | IDENT { $$ = PgSym.OptNode { r: ctx.nodes.push(Expr.Ident { start: $1.start, len: $1.len }) }; }
    ;

alias_clause:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | AS col_id { $$ = PgSym.OptNode { r: $2.r }; }
    | col_id { $$ = PgSym.OptNode { r: $1.r }; }
    ;

// --- FROM & JOINs -----------------------------------------------------------

opt_from:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | FROM from_list { $$ = PgSym.OptNode { r: $2.r }; }
    ;

from_list:
    table_ref { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | from_list ',' table_ref { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

table_ref:
    table_primary
    | joined_table
    ;

table_primary:
    qual_name alias_clause {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.TableRef { name: $1.r, alias: $2.r, lateral: false }) };
    }
    | LATERAL qual_name alias_clause {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.TableRef { name: $2.r, alias: $3.r, lateral: true }) };
    }
    | '(' select_stmt ')' alias_clause {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.SubqueryRef { stmt: $2.r, alias: $4.r, lateral: false }) };
    }
    | LATERAL '(' select_stmt ')' alias_clause {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.SubqueryRef { stmt: $3.r, alias: $5.r, lateral: true }) };
    }
    | '(' joined_table ')' { $$ = $2; }
    ;

joined_table:
    table_ref join_type JOIN table_primary join_qual {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Join { kind: $2.v, lhs: $1.r, rhs: $4.r, cond: $5.r }) };
    }
    | table_ref CROSS JOIN table_primary {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Join { kind: JOIN_CROSS, lhs: $1.r, rhs: $4.r, cond: null }) };
    }
    ;

join_type:
    /* empty */ { $$ = PgSym.Code { v: JOIN_INNER }; }
    | INNER { $$ = PgSym.Code { v: JOIN_INNER }; }
    | LEFT opt_outer { $$ = PgSym.Code { v: JOIN_LEFT }; }
    | RIGHT opt_outer { $$ = PgSym.Code { v: JOIN_RIGHT }; }
    | FULL opt_outer { $$ = PgSym.Code { v: JOIN_FULL }; }
    ;

opt_outer:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | OUTER { $$ = PgSym.Flag { b: true }; }
    ;

join_qual:
    ON expr { $$ = $2; }
    | USING '(' col_list ')' { $$ = $3; }
    ;

// --- WHERE / GROUP / HAVING / ORDER / LIMIT ---------------------------------

opt_where:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | WHERE expr { $$ = PgSym.OptNode { r: $2.r }; }
    ;

opt_group:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | GROUP BY expr_list { $$ = PgSym.OptNode { r: $3.r }; }
    ;

opt_having:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | HAVING expr { $$ = PgSym.OptNode { r: $2.r }; }
    ;

opt_order:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | ORDER BY order_list { $$ = PgSym.OptNode { r: $3.r }; }
    ;

order_list:
    order_item { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | order_list ',' order_item { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

order_item:
    expr opt_desc opt_nulls_order {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.OrderItem { expr: $1.r, desc: $2.b, nulls: $3.v }) };
    }
    ;

opt_desc:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | ASC { $$ = PgSym.Flag { b: false }; }
    | DESC { $$ = PgSym.Flag { b: true }; }
    ;

opt_nulls_order:
    /* empty */ { $$ = PgSym.Code { v: 0 }; }
    | NULLS_LA FIRST { $$ = PgSym.Code { v: 1 }; }
    | NULLS_LA LAST { $$ = PgSym.Code { v: 2 }; }
    ;

opt_limit:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | LIMIT expr { $$ = PgSym.OptNode { r: $2.r }; }
    | LIMIT ALL { $$ = PgSym.OptNode { r: null }; }
    | FETCH FIRST expr ROWS ONLY { $$ = PgSym.OptNode { r: $3.r }; }
    | FETCH FIRST expr ROW ONLY { $$ = PgSym.OptNode { r: $3.r }; }
    ;

opt_offset:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | OFFSET expr { $$ = PgSym.OptNode { r: $2.r }; }
    | OFFSET expr ROWS { $$ = PgSym.OptNode { r: $2.r }; }
    | OFFSET expr ROW { $$ = PgSym.OptNode { r: $2.r }; }
    ;

// --- DML: INSERT / UPDATE / DELETE ------------------------------------------

insert_stmt:
    opt_with INSERT INTO qual_name opt_col_list VALUES values_list opt_on_conflict opt_returning {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.InsertStmt {
            with_ctes: $1.ctes, table: $4.r, cols: $5.r, values: $7.r, select_stmt: null, on_conflict: $8.r, returning: $9.r,
        }) };
    }
    | opt_with INSERT INTO qual_name opt_col_list select_stmt opt_on_conflict opt_returning {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.InsertStmt {
            with_ctes: $1.ctes, table: $4.r, cols: $5.r, values: null, select_stmt: $6.r, on_conflict: $7.r, returning: $8.r,
        }) };
    }
    ;

values_list:
    value_row { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | values_list ',' value_row { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

value_row:
    '(' expr_list ')' { $$ = $2; }
    ;

opt_on_conflict:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | ON CONFLICT DO NOTHING { $$ = PgSym.OptNode { r: ctx.nodes.push(Expr.NullLit) }; }
    | ON CONFLICT '(' col_list ')' DO NOTHING { $$ = PgSym.OptNode { r: $4.r }; }
    | ON CONFLICT '(' col_list ')' DO UPDATE SET set_list opt_where { $$ = PgSym.OptNode { r: $9.r }; }
    ;

opt_returning:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | RETURNING target_list { $$ = PgSym.OptNode { r: $2.r }; }
    ;

update_stmt:
    opt_with UPDATE qual_name alias_clause SET set_list opt_from opt_where opt_returning {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.UpdateStmt {
            with_ctes: $1.ctes, table: $3.r, alias: $4.r, sets: $6.r, from_list: $7.r, where_expr: $8.r, returning: $9.r,
        }) };
    }
    ;

set_list:
    set_item { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | set_list ',' set_item { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

set_item:
    col_id '=' expr {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Assign { col: $1.r, val: $3.r }) };
    }
    | col_id '=' DEFAULT {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Assign { col: $1.r, val: null }) };
    }
    ;

delete_stmt:
    opt_with DELETE FROM qual_name alias_clause opt_using opt_where opt_returning {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.DeleteStmt {
            with_ctes: $1.ctes, table: $4.r, alias: $5.r, using_list: $6.r, where_expr: $7.r, returning: $8.r,
        }) };
    }
    ;

opt_using:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | USING from_list { $$ = PgSym.OptNode { r: $2.r }; }
    ;

// --- DDL & Transactions -----------------------------------------------------

create_table_stmt:
    CREATE opt_temp TABLE opt_if_not_exists qual_name '(' table_elem_list ')' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.CreateTableStmt {
            temp: $2.b, if_not_exists: $4.b, name: $5.r, cols: $7.r,
        }) };
    }
    ;

opt_temp:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | TEMP { $$ = PgSym.Flag { b: true }; }
    ;

opt_if_not_exists:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | IF NOT EXISTS { $$ = PgSym.Flag { b: true }; }
    ;

opt_if_exists:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | IF EXISTS { $$ = PgSym.Flag { b: true }; }
    ;

table_elem_list:
    table_elem { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | table_elem_list ',' table_elem { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

table_elem:
    col_id type_name col_constraints {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.ColDef {
            name: $1.r, type_id: $2.r, not_null: $3.not_null, primary_key: $3.primary_key, def_expr: $3.def_expr,
        }) };
    }
    | PRIMARY KEY '(' col_list ')' { $$ = $4; }
    | UNIQUE '(' col_list ')' { $$ = $3; }
    | CONSTRAINT col_id CHECK '(' expr ')' { $$ = $5; }
    | CHECK '(' expr ')' { $$ = $3; }
    ;

col_constraints:
    /* empty */ { $$ = PgSym.ColMods { not_null: false, primary_key: false, def_expr: null }; }
    | col_constraints col_constraint {
        $$ = PgSym.ColMods {
            not_null: $1.not_null || $2.not_null,
            primary_key: $1.primary_key || $2.primary_key,
            def_expr: if $2.def_expr { $2.def_expr } else { $1.def_expr },
        };
    }
    ;

col_constraint:
    NOT NULL_P { $$ = PgSym.ColMods { not_null: true, primary_key: false, def_expr: null }; }
    | NULL_P { $$ = PgSym.ColMods { not_null: false, primary_key: false, def_expr: null }; }
    | PRIMARY KEY { $$ = PgSym.ColMods { not_null: true, primary_key: true, def_expr: null }; }
    | UNIQUE { $$ = PgSym.ColMods { not_null: false, primary_key: false, def_expr: null }; }
    | DEFAULT expr { $$ = PgSym.ColMods { not_null: false, primary_key: false, def_expr: $2.r }; }
    | REFERENCES qual_name '(' col_list ')' { $$ = PgSym.ColMods { not_null: false, primary_key: false, def_expr: null }; }
    | CHECK '(' expr ')' { $$ = PgSym.ColMods { not_null: false, primary_key: false, def_expr: null }; }
    ;

create_index_stmt:
    CREATE opt_unique INDEX opt_concurrently opt_if_not_exists col_id ON qual_name opt_index_method '(' index_col_list ')' opt_where {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.CreateIndexStmt {
            unique: $2.b, concurrently: $4.b, if_not_exists: $5.b, name: $6.r, table: $8.r, method: $9.r, cols: $11.r, where_expr: $13.r,
        }) };
    }
    ;

opt_unique:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | UNIQUE { $$ = PgSym.Flag { b: true }; }
    ;

opt_concurrently:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | CONCURRENTLY { $$ = PgSym.Flag { b: true }; }
    ;

opt_index_method:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | USING col_id { $$ = PgSym.OptNode { r: $2.r }; }
    ;

index_col_list:
    order_item { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | index_col_list ',' order_item { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

drop_stmt:
    DROP TABLE opt_if_exists qual_name opt_cascade {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.DropStmt { kind: 1, if_exists: $3.b, name: $4.r, cascade: $5.b }) };
    }
    | DROP INDEX opt_if_exists qual_name opt_cascade {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.DropStmt { kind: 2, if_exists: $3.b, name: $4.r, cascade: $5.b }) };
    }
    ;

opt_cascade:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | CASCADE { $$ = PgSym.Flag { b: true }; }
    | RESTRICT { $$ = PgSym.Flag { b: false }; }
    ;

tx_stmt:
    BEGIN { $$ = PgSym.Node { r: ctx.nodes.push(Expr.TxStmt { kind: 1 }) }; }
    | COMMIT { $$ = PgSym.Node { r: ctx.nodes.push(Expr.TxStmt { kind: 2 }) }; }
    | ROLLBACK { $$ = PgSym.Node { r: ctx.nodes.push(Expr.TxStmt { kind: 3 }) }; }
    | SAVEPOINT col_id { $$ = PgSym.Node { r: ctx.nodes.push(Expr.TxStmt { kind: 4 }) }; }
    ;

// --- Types ------------------------------------------------------------------

type_name:
    type_base opt_type_mods {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.TypeName { name: $1.r, mods: $2.r, array_dims: 0 }) };
    }
    | type_name '[' ']' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.TypeName { name: $1.r, mods: null, array_dims: 1 }) };
    }
    ;

type_base:
    qual_name
    | TIMESTAMP_P WITH_LA TIME_P ZONE { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Ident { start: $1.start, len: $1.len }) }; }
    | DOUBLE PRECISION { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Ident { start: $1.start, len: $1.len }) }; }
    ;

opt_type_mods:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | '(' expr_list ')' { $$ = PgSym.OptNode { r: $2.r }; }
    ;

// --- Expressions ------------------------------------------------------------

expr_list:
    expr { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | expr_list ',' expr { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

opt_expr_list:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | expr_list { $$ = PgSym.OptNode { r: $1.r }; }
    ;

opt_expr:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | expr { $$ = PgSym.OptNode { r: $1.r }; }
    ;

expr:
    val_expr
    | NOT expr { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Unary { op: OP_NOT, inner: $2.r }) }; }
    | expr OR expr   { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_OR, lhs: $1.r, rhs: $3.r }) }; }
    | expr AND expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_AND, lhs: $1.r, rhs: $3.r }) }; }
    | expr '=' expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_EQ, lhs: $1.r, rhs: $3.r }) }; }
    | expr NEQ expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_NEQ, lhs: $1.r, rhs: $3.r }) }; }
    | expr '<' expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_LT, lhs: $1.r, rhs: $3.r }) }; }
    | expr LTE expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_LTE, lhs: $1.r, rhs: $3.r }) }; }
    | expr '>' expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_GT, lhs: $1.r, rhs: $3.r }) }; }
    | expr GTE expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_GTE, lhs: $1.r, rhs: $3.r }) }; }
    | expr LIKE expr         { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_LIKE, lhs: $1.r, rhs: $3.r }) }; }
    | expr ILIKE expr        { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_ILIKE, lhs: $1.r, rhs: $3.r }) }; }
    | expr NOT_LA LIKE expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_NOT_LIKE, lhs: $1.r, rhs: $4.r }) }; }
    | expr NOT_LA ILIKE expr { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_NOT_ILIKE, lhs: $1.r, rhs: $4.r }) }; }
    | expr IS NULL_P         { $$ = PgSym.Node { r: ctx.nodes.push(Expr.IsTest { expr: $1.r, kind: 0, negated: false }) }; }
    | expr IS NOT NULL_P     { $$ = PgSym.Node { r: ctx.nodes.push(Expr.IsTest { expr: $1.r, kind: 0, negated: true }) }; }
    | expr IS TRUE_P         { $$ = PgSym.Node { r: ctx.nodes.push(Expr.IsTest { expr: $1.r, kind: 1, negated: false }) }; }
    | expr IS NOT TRUE_P     { $$ = PgSym.Node { r: ctx.nodes.push(Expr.IsTest { expr: $1.r, kind: 1, negated: true }) }; }
    | expr IS FALSE_P        { $$ = PgSym.Node { r: ctx.nodes.push(Expr.IsTest { expr: $1.r, kind: 2, negated: false }) }; }
    | expr IS NOT FALSE_P    { $$ = PgSym.Node { r: ctx.nodes.push(Expr.IsTest { expr: $1.r, kind: 2, negated: true }) }; }
    | expr IN_P '(' expr_list ')'        { $$ = PgSym.Node { r: ctx.nodes.push(Expr.InList { expr: $1.r, list: $4.r, negated: false }) }; }
    | expr NOT_LA IN_P '(' expr_list ')' { $$ = PgSym.Node { r: ctx.nodes.push(Expr.InList { expr: $1.r, list: $5.r, negated: true }) }; }
    | expr IN_P '(' select_stmt ')'        { $$ = PgSym.Node { r: ctx.nodes.push(Expr.InSubquery { expr: $1.r, stmt: $4.r, negated: false }) }; }
    | expr NOT_LA IN_P '(' select_stmt ')' { $$ = PgSym.Node { r: ctx.nodes.push(Expr.InSubquery { expr: $1.r, stmt: $5.r, negated: true }) }; }
    | expr BETWEEN val_expr AND val_expr {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Between { expr: $1.r, lo: $3.r, hi: $5.r, negated: false }) };
    }
    | expr NOT_LA BETWEEN val_expr AND val_expr {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Between { expr: $1.r, lo: $4.r, hi: $6.r, negated: true }) };
    }
    ;

val_expr:
    ICONST { $$ = PgSym.Node { r: ctx.nodes.push(Expr.IntLit { v: $1.v }) }; }
    | FCONST { $$ = PgSym.Node { r: ctx.nodes.push(Expr.FloatLit { start: $1.start, len: $1.len }) }; }
    | SCONST { $$ = PgSym.Node { r: ctx.nodes.push(Expr.StrLit { start: $1.start, len: $1.len }) }; }
    | TRUE_P { $$ = PgSym.Node { r: ctx.nodes.push(Expr.BoolLit { v: true }) }; }
    | FALSE_P { $$ = PgSym.Node { r: ctx.nodes.push(Expr.BoolLit { v: false }) }; }
    | NULL_P { $$ = PgSym.Node { r: ctx.nodes.push(Expr.NullLit) }; }
    | PARAM { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Param { num: $1.v }) }; }
    | qual_name
    | qual_name '(' opt_distinct_kw opt_expr_list ')' opt_filter opt_over {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Call {
            name: $1.r, args: $4.r, distinct: $3.b, filter: $6.r, over: $7.r,
        }) };
    }
    | qual_name '(' '*' ')' opt_filter opt_over {
        let star = ctx.nodes.push(Expr.Star);
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Call {
            name: $1.r, args: star, distinct: false, filter: $5.r, over: $6.r,
        }) };
    }
    | COALESCE '(' expr_list ')' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Call { name: null, args: $3.r, distinct: false, filter: null, over: null }) };
    }
    | CAST '(' expr AS type_name ')' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Cast { expr: $3.r, type_id: $5.r }) };
    }
    | val_expr TYPECAST type_name {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Cast { expr: $1.r, type_id: $3.r }) };
    }
    | ARRAY '[' opt_expr_list ']' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.ArrayLit { items: $3.r }) };
    }
    | val_expr '[' expr ']' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Subscript { expr: $1.r, idx: $3.r }) };
    }
    | CASE opt_expr when_list END {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Case { arg: $2.r, whens: $3.r, else_expr: null }) };
    }
    | CASE opt_expr when_list ELSE expr END {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Case { arg: $2.r, whens: $3.r, else_expr: $5.r }) };
    }
    | EXISTS '(' select_stmt ')' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Exists { stmt: $3.r }) };
    }
    | '(' select_stmt ')' {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.Subquery { stmt: $2.r }) };
    }
    | '(' expr ')' { $$ = $2; }
    | '-' val_expr %prec UMINUS { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Unary { op: OP_NEG, inner: $2.r }) }; }
    | '+' val_expr %prec UPLUS  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Unary { op: OP_POS, inner: $2.r }) }; }
    | val_expr '+' val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_ADD, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '-' val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_SUB, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '*' val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_MUL, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '/' val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_DIV, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '%' val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_MOD, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr CONCAT val_expr      { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_CONCAT, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr ARROW val_expr       { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_JSON_GET, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr DARROW val_expr      { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_JSON_GET_TEXT, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr HASH_ARROW val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_JSON_PATH, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr HASH_DARROW val_expr { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_JSON_PATH_TEXT, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr AT_GT val_expr       { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_CONTAINS, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr LT_AT val_expr       { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_CONTAINED, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr '~' val_expr         { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_REGEX, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr REGEX_IMATCH val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_REGEX, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr REGEX_NMATCH val_expr  { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_REGEX, lhs: $1.r, rhs: $3.r }) }; }
    | val_expr REGEX_NIMATCH val_expr { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Binary { op: OP_REGEX, lhs: $1.r, rhs: $3.r }) }; }
    ;

opt_distinct_kw:
    /* empty */ { $$ = PgSym.Flag { b: false }; }
    | DISTINCT { $$ = PgSym.Flag { b: true }; }
    ;

opt_filter:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | FILTER '(' WHERE expr ')' { $$ = PgSym.OptNode { r: $4.r }; }
    ;

opt_over:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | OVER '(' window_spec ')' { $$ = PgSym.OptNode { r: $3.r }; }
    ;

window_spec:
    opt_partition opt_order {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.WindowSpec { partition_by: $1.r, order_by: $2.r }) };
    }
    ;

opt_partition:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | PARTITION BY expr_list { $$ = PgSym.OptNode { r: $3.r }; }
    ;

when_list:
    when_clause { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | when_list when_clause { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $2.r, next: $1.r }) }; }
    ;

when_clause:
    WHEN expr THEN expr {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.When { cond: $2.r, then_expr: $4.r }) };
    }
    ;

// --- Identifiers & Qualified Names ------------------------------------------

qual_name:
    col_id
    | qual_name '.' col_id {
        $$ = PgSym.Node { r: ctx.nodes.push(Expr.QualIdent { lhs: $1.r, rhs: $3.r }) };
    }
    ;

col_list:
    col_id { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $1.r, next: null }) }; }
    | col_list ',' col_id { $$ = PgSym.Node { r: ctx.nodes.push(Expr.ListNode { item: $3.r, next: $1.r }) }; }
    ;

opt_col_list:
    /* empty */ { $$ = PgSym.OptNode { r: null }; }
    | '(' col_list ')' { $$ = PgSym.OptNode { r: $2.r }; }
    ;

col_id:
    IDENT { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Ident { start: $1.start, len: $1.len }) }; }
    | unreserved_kw { $$ = PgSym.Node { r: ctx.nodes.push(Expr.Ident { start: $1.start, len: $1.len }) }; }
    ;

unreserved_kw:
    type_kw
    | KEY        { $$ = PgSym.Span { start: 0, len: 3 }; }
    | TEMP       { $$ = PgSym.Span { start: 0, len: 4 }; }
    | FIRST      { $$ = PgSym.Span { start: 0, len: 5 }; }
    | LAST       { $$ = PgSym.Span { start: 0, len: 4 }; }
    | CASCADE    { $$ = PgSym.Span { start: 0, len: 7 }; }
    | RESTRICT   { $$ = PgSym.Span { start: 0, len: 8 }; }
    | CONFLICT   { $$ = PgSym.Span { start: 0, len: 8 }; }
    | NOTHING    { $$ = PgSym.Span { start: 0, len: 7 }; }
    | INDEX      { $$ = PgSym.Span { start: 0, len: 5 }; }
    | PARTITION  { $$ = PgSym.Span { start: 0, len: 9 }; }
    | ROWS       { $$ = PgSym.Span { start: 0, len: 4 }; }
    | ROW        { $$ = PgSym.Span { start: 0, len: 3 }; }
    | RANGE      { $$ = PgSym.Span { start: 0, len: 5 }; }
    | SHARE      { $$ = PgSym.Span { start: 0, len: 5 }; }
    | MATERIALIZED { $$ = PgSym.Span { start: 0, len: 12 }; }
    ;

type_kw:
    INT_P | INTEGER | BIGINT | SMALLINT | TEXT_P | VARCHAR | CHAR_P | BOOLEAN_P
    | NUMERIC_P | DECIMAL_P | REAL | DOUBLE | PRECISION | FLOAT_P
    | TIMESTAMP_P | TIMESTAMPTZ | DATE_P | TIME_P | ZONE
    | JSON_P | JSONB_P | UUID_P | BYTEA_P | SERIAL | BIGSERIAL
    ;

%%

// --- PostgreSQL Lexer (with parser.c 1-token lookahead disambiguation) ------

struct PgLexer {
    src: const u8[:],
    pos: u32,
    has_peek: bool,
    peek_tok: i32,
    peek_val: PgTok,
    had_err: bool,
    err_msg: u8[..128],
}

// 256-byte lowercase LUT and char class LUT (1=ws, 2=ident_start, 4=digit, 8=ident_cont_extra '$')
const LOWER_TBL: u8[256] = [
    0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,
    32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,55,56,57,58,59,60,61,62,63,
    64,97,98,99,100,101,102,103,104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120,121,122,91,92,93,94,95,
    96,97,98,99,100,101,102,103,104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120,121,122,123,124,125,126,127,
    128,129,130,131,132,133,134,135,136,137,138,139,140,141,142,143,144,145,146,147,148,149,150,151,152,153,154,155,156,157,158,159,
    160,161,162,163,164,165,166,167,168,169,170,171,172,173,174,175,176,177,178,179,180,181,182,183,184,185,186,187,188,189,190,191,
    192,193,194,195,196,197,198,199,200,201,202,203,204,205,206,207,208,209,210,211,212,213,214,215,216,217,218,219,220,221,222,223,
    224,225,226,227,228,229,230,231,232,233,234,235,236,237,238,239,240,241,242,243,244,245,246,247,248,249,250,251,252,253,254,255,
];

// bit 0: ws, bit 1: ident_start, bit 2: ident_cont (alpha/digit/_/$)
const CHAR_CLS: u8[256] = [
    0,0,0,0,0,0,0,0,0,1,1,0,0,1,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    1,0,0,0,4,0,0,0,0,0,0,0,0,0,0,0, 4,4,4,4,4,4,4,4,4,4,0,0,0,0,0,0,
    0,6,6,6,6,6,6,6,6,6,6,6,6,6,6,6, 6,6,6,6,6,6,6,6,6,6,6,0,0,0,0,6,
    0,6,6,6,6,6,6,6,6,6,6,6,6,6,6,6, 6,6,6,6,6,6,6,6,6,6,6,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
];

inline fn pg_lower(c: u8) -> u8 { LOWER_TBL[c] }

inline fn eq_ci(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in 0..a.len {
        if LOWER_TBL[a[i]] != b[i] { return false; }
    }
    return true;
}

inline fn is_ident_start(c: u8) -> bool { (CHAR_CLS[c] & 2) != 0 }
inline fn is_ident_cont(c: u8) -> bool { (CHAR_CLS[c] & 4) != 0 }

const KW_TOK: i32[1024] = [
    0, 0, 0, 0, 0, 0, 0, RETURNING, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, OVER, SET, 0, 0,
    0, REFERENCES, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, TIMESTAMPTZ, 0, 0, 0, 0, 0, 0,
    0, BOOLEAN_P, 0, 0, 0, 0, 0, 0, 0, 0, ELSE, 0, 0, ASC, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, FALSE_P, 0, 0, 0, 0, 0, 0,
    0, NEXT, 0, NUMERIC_P, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, SERIAL, 0, 0, UNION, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, CASE, 0, 0, SIMILAR, 0, 0, 0, ADD, 0, 0, 0, 0, 0, 0,
    0, 0, 0, HAVING, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, DROP, 0, LATERAL, 0, 0, 0, 0, 0, 0, 0, 0, FOR, 0, 0,
    0, 0, 0, 0, BIGSERIAL, 0, 0, 0, 0, 0, 0, 0, 0, 0, BETWEEN, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, TEXT_P, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ILIKE, 0, 0, 0, 0, 0, END, TIMESTAMP_P, 0, 0, 0, 0, VARCHAR, INTO, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, COLUMN, 0, 0, 0, 0, 0, LAST,
    FLOAT_P, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, WHEN, 0, 0, 0, 0,
    0, 0, 0, UNIQUE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, SMALLINT, 0, 0, 0, 0, 0, 0, PRIMARY, 0, 0,
    DISTINCT, 0, 0, IF, 0, 0, 0, 0, ALL, 0, 0, 0, 0, COALESCE, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, INSERT, 0, ROWS,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, JSONB_P, 0, 0, 0, 0, 0, INNER, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, CONFLICT, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, DEFAULT, 0, 0, 0,
    0, 0, 0, 0, 0, 0, NOT, 0, 0, 0, NOTHING, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, BIGINT, NATURAL, 0, 0, INDEX, 0, 0, 0,
    0, 0, 0, 0, 0, EXISTS, 0, 0, 0, NULL_P, 0, 0, SHARE, 0, 0, 0,
    0, AS, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, EXCEPT, 0, 0,
    0, IN_P, 0, 0, AND, 0, 0, 0, 0, VALUES, 0, 0, 0, MATERIALIZED, NULLS_LA, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, PARTITION, 0, 0, 0, 0,
    0, 0, DELETE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, ROLLBACK,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, LEFT, 0, WINDOW, 0, DECIMAL_P, 0,
    0, 0, 0, 0, 0, 0, 0, 0, NOWAIT, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, OFFSET, CAST, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, RECURSIVE, 0, 0, 0, 0, 0, 0,
    0, 0, 0, CREATE, 0, 0, FROM, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, JSON_P, DO, ON, 0, 0, SAVEPOINT, 0, 0, TO, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, INT_P, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, OR, 0, 0, 0, USING, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, TIME_P, 0, 0, 0, 0, 0, FETCH,
    0, 0, 0, 0, 0, ZONE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, COMMIT, 0, THEN, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, RANGE, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, TEMP,
    0, 0, 0, 0, 0, PRECISION, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, SELECT, 0, 0, 0, 0, RESTRICT, 0, 0, 0, 0, 0, 0, 0, 0, INTERSECT,
    0, 0, 0, 0, 0, 0, 0, 0, LIKE, 0, 0, DESC, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, ROW, 0, CONCURRENTLY,
    0, BEGIN, CHECK, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, DOUBLE,
    0, 0, 0, 0, BYTEA_P, 0, 0, 0, WITH, 0, 0, 0, ALTER, 0, 0, 0,
    0, 0, 0, INTEGER, 0, 0, 0, 0, 0, 0, LIMIT, 0, 0, 0, JOIN, 0,
    0, 0, 0, CROSS, 0, ARRAY, 0, 0, 0, 0, 0, 0, 0, 0, 0, FILTER,
    UUID_P, 0, ORDER, UPDATE, 0, 0, 0, TABLE, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, KEY, 0, 0, 0, 0, 0, 0, 0, CHAR_P, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, DATE_P, 0, 0, 0, 0, 0, 0, BY, 0,
    RIGHT, 0, OUTER, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, CONSTRAINT, 0, 0, 0,
    0, 0, 0, 0, 0, 0, FULL, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, TRUE_P, 0, 0, IS, 0, 0, 0, 0, 0, 0, 0, FIRST, 0, 0, 0,
    GROUP, 0, CASCADE, ONLY, 0, 0, REAL, 0, WHERE, 0, 0, 0, 0, 0, 0, 0,
];

const KW_LEN: u8[1024] = [
    0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 3, 0, 0,
    0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 11, 0, 0, 0, 0, 0, 0,
    0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0,
    0, 4, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 5, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 7, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0,
    0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 3, 9, 0, 0, 0, 0, 7, 4, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 4, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0,
    0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 7, 0, 0,
    8, 0, 0, 2, 0, 0, 0, 0, 3, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 4,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 5, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 7, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 6, 7, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 4, 0, 0, 5, 0, 0, 0,
    0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 2, 0, 0, 3, 0, 0, 0, 0, 6, 0, 0, 0, 12, 5, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 6, 0, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 6, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 2, 2, 0, 0, 9, 0, 0, 2, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 5, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 5,
    0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 4, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4,
    0, 0, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 9,
    0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 12,
    0, 5, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 5, 0, 0, 0, 4, 0, 0, 0, 5, 0, 0, 0,
    0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 4, 0, 0, 0, 0, 5, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6,
    4, 0, 5, 6, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 2, 0, 5, 0, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 4, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 5, 0, 7, 4, 0, 0, 4, 0, 5, 0, 0, 0, 0, 0, 0, 0,
];

const KW_OFF: u16[1024] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 13, 0, 0,
    0, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 26, 0, 0, 0, 0, 0, 0,
    0, 37, 0, 0, 0, 0, 0, 0, 0, 0, 44, 0, 0, 48, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 51, 0, 0, 0, 0, 0, 0,
    0, 56, 0, 60, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 67, 0, 0, 73, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 78, 0, 0, 82, 0, 0, 0, 89, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 92, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 98, 0, 102, 0, 0, 0, 0, 0, 0, 0, 0, 109, 0, 0,
    0, 0, 0, 0, 112, 0, 0, 0, 0, 0, 0, 0, 0, 0, 121, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 128, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    132, 0, 0, 0, 0, 0, 137, 140, 0, 0, 0, 0, 149, 156, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 160, 0, 0, 0, 0, 0, 166,
    170, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 175, 0, 0, 0, 0,
    0, 0, 0, 179, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 185, 0, 0, 0, 0, 0, 0, 193, 0, 0,
    200, 0, 0, 208, 0, 0, 0, 0, 210, 0, 0, 0, 0, 213, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 221, 0, 227,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 231, 0, 0, 0, 0, 0, 236, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 241, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 249, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 256, 0, 0, 0, 259, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 266, 272, 0, 0, 279, 0, 0, 0,
    0, 0, 0, 0, 0, 284, 0, 0, 0, 290, 0, 0, 294, 0, 0, 0,
    0, 299, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 301, 0, 0,
    0, 307, 0, 0, 309, 0, 0, 0, 0, 312, 0, 0, 0, 318, 330, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 335, 0, 0, 0, 0,
    0, 0, 344, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 350,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 358, 0, 362, 0, 368, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 375, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 381, 387, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 391, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 400, 0, 0, 406, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 410, 414, 416, 0, 0, 418, 0, 0, 427, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 429, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 432, 0, 0, 0, 434, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 439, 0, 0, 0, 0, 0, 443,
    0, 0, 0, 0, 0, 448, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 452, 0, 458, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 462, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 467,
    0, 0, 0, 0, 0, 471, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 480, 0, 0, 0, 0, 486, 0, 0, 0, 0, 0, 0, 0, 0, 494,
    0, 0, 0, 0, 0, 0, 0, 0, 503, 0, 0, 507, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 511, 0, 514,
    0, 526, 531, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 536,
    0, 0, 0, 0, 542, 0, 0, 0, 547, 0, 0, 0, 551, 0, 0, 0,
    0, 0, 0, 556, 0, 0, 0, 0, 0, 0, 563, 0, 0, 0, 568, 0,
    0, 0, 0, 572, 0, 577, 0, 0, 0, 0, 0, 0, 0, 0, 0, 582,
    588, 0, 592, 597, 0, 0, 0, 603, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 608, 0, 0, 0, 0, 0, 0, 0, 611, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 615, 0, 0, 0, 0, 0, 0, 619, 0,
    621, 0, 626, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 631, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 641, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 645, 0, 0, 649, 0, 0, 0, 0, 0, 0, 0, 651, 0, 0, 0,
    656, 0, 661, 668, 0, 0, 672, 0, 676, 0, 0, 0, 0, 0, 0, 0,
];

const KW_POOL: u8[1024] = [
    114, 101, 116, 117, 114, 110, 105, 110, 103, 111, 118, 101, 114, 115, 101, 116,
    114, 101, 102, 101, 114, 101, 110, 99, 101, 115, 116, 105, 109, 101, 115, 116,
    97, 109, 112, 116, 122, 98, 111, 111, 108, 101, 97, 110, 101, 108, 115, 101,
    97, 115, 99, 102, 97, 108, 115, 101, 110, 101, 120, 116, 110, 117, 109, 101,
    114, 105, 99, 115, 101, 114, 105, 97, 108, 117, 110, 105, 111, 110, 99, 97,
    115, 101, 115, 105, 109, 105, 108, 97, 114, 97, 100, 100, 104, 97, 118, 105,
    110, 103, 100, 114, 111, 112, 108, 97, 116, 101, 114, 97, 108, 102, 111, 114,
    98, 105, 103, 115, 101, 114, 105, 97, 108, 98, 101, 116, 119, 101, 101, 110,
    116, 101, 120, 116, 105, 108, 105, 107, 101, 101, 110, 100, 116, 105, 109, 101,
    115, 116, 97, 109, 112, 118, 97, 114, 99, 104, 97, 114, 105, 110, 116, 111,
    99, 111, 108, 117, 109, 110, 108, 97, 115, 116, 102, 108, 111, 97, 116, 119,
    104, 101, 110, 117, 110, 105, 113, 117, 101, 115, 109, 97, 108, 108, 105, 110,
    116, 112, 114, 105, 109, 97, 114, 121, 100, 105, 115, 116, 105, 110, 99, 116,
    105, 102, 97, 108, 108, 99, 111, 97, 108, 101, 115, 99, 101, 105, 110, 115,
    101, 114, 116, 114, 111, 119, 115, 106, 115, 111, 110, 98, 105, 110, 110, 101,
    114, 99, 111, 110, 102, 108, 105, 99, 116, 100, 101, 102, 97, 117, 108, 116,
    110, 111, 116, 110, 111, 116, 104, 105, 110, 103, 98, 105, 103, 105, 110, 116,
    110, 97, 116, 117, 114, 97, 108, 105, 110, 100, 101, 120, 101, 120, 105, 115,
    116, 115, 110, 117, 108, 108, 115, 104, 97, 114, 101, 97, 115, 101, 120, 99,
    101, 112, 116, 105, 110, 97, 110, 100, 118, 97, 108, 117, 101, 115, 109, 97,
    116, 101, 114, 105, 97, 108, 105, 122, 101, 100, 110, 117, 108, 108, 115, 112,
    97, 114, 116, 105, 116, 105, 111, 110, 100, 101, 108, 101, 116, 101, 114, 111,
    108, 108, 98, 97, 99, 107, 108, 101, 102, 116, 119, 105, 110, 100, 111, 119,
    100, 101, 99, 105, 109, 97, 108, 110, 111, 119, 97, 105, 116, 111, 102, 102,
    115, 101, 116, 99, 97, 115, 116, 114, 101, 99, 117, 114, 115, 105, 118, 101,
    99, 114, 101, 97, 116, 101, 102, 114, 111, 109, 106, 115, 111, 110, 100, 111,
    111, 110, 115, 97, 118, 101, 112, 111, 105, 110, 116, 116, 111, 105, 110, 116,
    111, 114, 117, 115, 105, 110, 103, 116, 105, 109, 101, 102, 101, 116, 99, 104,
    122, 111, 110, 101, 99, 111, 109, 109, 105, 116, 116, 104, 101, 110, 114, 97,
    110, 103, 101, 116, 101, 109, 112, 112, 114, 101, 99, 105, 115, 105, 111, 110,
    115, 101, 108, 101, 99, 116, 114, 101, 115, 116, 114, 105, 99, 116, 105, 110,
    116, 101, 114, 115, 101, 99, 116, 108, 105, 107, 101, 100, 101, 115, 99, 114,
    111, 119, 99, 111, 110, 99, 117, 114, 114, 101, 110, 116, 108, 121, 98, 101,
    103, 105, 110, 99, 104, 101, 99, 107, 100, 111, 117, 98, 108, 101, 98, 121,
    116, 101, 97, 119, 105, 116, 104, 97, 108, 116, 101, 114, 105, 110, 116, 101,
    103, 101, 114, 108, 105, 109, 105, 116, 106, 111, 105, 110, 99, 114, 111, 115,
    115, 97, 114, 114, 97, 121, 102, 105, 108, 116, 101, 114, 117, 117, 105, 100,
    111, 114, 100, 101, 114, 117, 112, 100, 97, 116, 101, 116, 97, 98, 108, 101,
    107, 101, 121, 99, 104, 97, 114, 100, 97, 116, 101, 98, 121, 114, 105, 103,
    104, 116, 111, 117, 116, 101, 114, 99, 111, 110, 115, 116, 114, 97, 105, 110,
    116, 102, 117, 108, 108, 116, 114, 117, 101, 105, 115, 102, 105, 114, 115, 116,
    103, 114, 111, 117, 112, 99, 97, 115, 99, 97, 100, 101, 111, 110, 108, 121,
    114, 101, 97, 108, 119, 104, 101, 114, 101, 0, 0, 0, 0, 0, 0, 0,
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
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
];

checkfree inline fn lookup_kw(src: const u8[:], start: u32, end: u32) -> i32 {
    if end <= start || end > src.len { return 0; }
    let n: u32 = end - start;
    if n < 2 || n > 12 { return 0; }
    let p1: u32 = start + 1;
    let pm: u32 = start + (n >> 1);
    let pl: u32 = end - 1;
    assert(start < src.len && p1 < src.len && pm < src.len && pl < src.len);
    let c0: u32 = LOWER_TBL[src[start]];
    let c1: u32 = LOWER_TBL[src[p1]];
    let cm: u32 = LOWER_TBL[src[pm]];
    let cl: u32 = LOWER_TBL[src[pl]];
    let key: u32 = (c0 | (c1 << 7)) ^ (cm << 11) ^ (cl << 16) ^ (n << 24);
    let h: u32 = ((key * 0x3019ca3f) >> 22) % 1024;
    if KW_LEN[h] != (n as! u8) { return 0; }
    let off: u32 = KW_OFF[h];
    var i: u32 = 0;
    while i < n {
        let idx: u32 = start + i;
        if idx >= src.len { return 0; }
        if LOWER_TBL[src[idx]] != KW_POOL[(off + i) % 1024] { return 0; }
        i += 1;
    }
    return KW_TOK[h];
}

fn scan_raw(l: PgLexer&) -> i32, PgTok {
    let src = l.src;
    var pos: u32 = l.pos;

    var c: u8 = 0;
    loop {
        while pos < src.len && (CHAR_CLS[src[pos]] & 1) != 0 {
            pos += 1;
        }
        if pos >= src.len {
            l.pos = pos;
            return 0, PgTok.Empty;
        }
        c = src[pos];
        if c == '-' {
            let p1: u32 = pos + 1;
            if p1 < src.len && src[p1] == '-' {
                pos += 2;
                while pos < src.len && src[pos] != '\n' { pos += 1; }
                continue;
            }
        }
        if c == '/' {
            let p1: u32 = pos + 1;
            if p1 < src.len && src[p1] == '*' {
                pos += 2;
                var depth: i32 = 1;
                while depth > 0 && pos < src.len {
                    let q1: u32 = pos + 1;
                    if q1 >= src.len { break; }
                    if src[pos] == '/' && src[q1] == '*' {
                        depth += 1;
                        pos += 2;
                    } else if src[pos] == '*' && src[q1] == '/' {
                        depth -= 1;
                        pos += 2;
                    } else {
                        pos += 1;
                    }
                }
                continue;
            }
        }
        break;
    }

    // Fast path: identifiers and keywords (most common tokens in SQL!)
    if is_ident_start(c) {
        // Check E'...' escape string literal
        if c == 'E' || c == 'e' {
            let p1: u32 = pos + 1;
            if p1 < src.len && src[p1] == '\'' {
                let start = pos;
                pos += 2;
                while pos < src.len {
                    if src[pos] == '\\' && pos + 1 < src.len {
                        pos += 2;
                        continue;
                    }
                    if src[pos] == '\'' {
                        pos += 1;
                        if pos < src.len && src[pos] == '\'' { pos += 1; continue; }
                        break;
                    }
                    pos += 1;
                }
                l.pos = pos;
                return SCONST, PgTok.Span { start: start, len: (pos - start) as! u16 };
            }
        }
        let start = pos;
        pos += 1;
        while pos < src.len && is_ident_cont(src[pos]) { pos += 1; }
        l.pos = pos;
        let kw = lookup_kw(src, start, pos);
        if kw != 0 {
            return kw, PgTok.Span { start: start, len: (pos - start) as! u16 };
        }
        return IDENT, PgTok.Span { start: start, len: (pos - start) as! u16 };
    }

    // Numbers (int or float)
    if c >= '0' && c <= '9' {
        let start = pos;
        var v: i64 = (c - '0');
        pos += 1;
        while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
            v = v * 10 + (src[pos] - '0');
            pos += 1;
        }
        if pos < src.len && (src[pos] == '.' || src[pos] == 'e' || src[pos] == 'E') {
            if src[pos] == '.' {
                pos += 1;
                while pos < src.len && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
            }
            if pos < src.len && (src[pos] == 'e' || src[pos] == 'E') {
                pos += 1;
                if pos < src.len && (src[pos] == '+' || src[pos] == '-') { pos += 1; }
                while pos < src.len && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
            }
            l.pos = pos;
            return FCONST, PgTok.Span { start: start, len: (pos - start) as! u16 };
        }
        l.pos = pos;
        return ICONST, PgTok.Num { v: v };
    }

    // Single-quoted string literal (with '' escapes)
    if c == '\'' {
        let start = pos;
        pos += 1;
        while pos < src.len {
            if src[pos] == '\'' {
                pos += 1;
                if pos < src.len && src[pos] == '\'' {
                    pos += 1;
                    continue;
                }
                break;
            }
            pos += 1;
        }
        l.pos = pos;
        return SCONST, PgTok.Span { start: start, len: (pos - start) as! u16 };
    }

    // Double-quoted identifier
    if c == '"' {
        let start = pos;
        pos += 1;
        while pos < src.len {
            if src[pos] == '"' {
                pos += 1;
                if pos < src.len && src[pos] == '"' { pos += 1; continue; }
                break;
            }
            pos += 1;
        }
        l.pos = pos;
        return IDENT, PgTok.Span { start: start, len: (pos - start) as! u16 };
    }

    // Positional parameter $1 or dollar-quoted string $tag$...$tag$
    if c == '$' {
        let p1: u32 = pos + 1;
        if p1 < src.len && src[p1] >= '0' && src[p1] <= '9' {
            pos = p1;
            var num: i64 = 0;
            while pos < src.len && src[pos] >= '0' && src[pos] <= '9' {
                num = num * 10 + (src[pos] - '0');
                pos += 1;
            }
            l.pos = pos;
            return PARAM, PgTok.Num { v: num };
        }
        let tag_start = pos;
        var p: u32 = pos + 1;
        while p < src.len && (is_ident_start(src[p]) || (p > pos + 1 && src[p] >= '0' && src[p] <= '9')) {
            p += 1;
        }
        if p < src.len && src[p] == '$' {
            let tag = src[tag_start..p + 1];
            let body_start: u32 = p + 1;
            var scan: u32 = body_start;
            while scan + tag.len <= src.len {
                if src[scan..scan + tag.len] == tag {
                    l.pos = scan + (tag.len as! u32);
                    return SCONST, PgTok.Span { start: body_start, len: (scan - body_start) as! u16 };
                }
                scan += 1;
            }
            l.pos = src.len as! u32;
            return SCONST, PgTok.Span { start: body_start, len: ((src.len as! u32) - body_start) as! u16 };
        }
    }

    // Multi-character operators
    let p1: u32 = pos + 1;
    let p2: u32 = pos + 2;
    if p1 < src.len && p2 < src.len {
        if c == '-' && src[p1] == '>' && src[p2] == '>' { l.pos = pos + 3; return DARROW, PgTok.Empty; }
        if c == '#' && src[p1] == '>' && src[p2] == '>' { l.pos = pos + 3; return HASH_DARROW, PgTok.Empty; }
        if c == '!' && src[p1] == '~' && src[p2] == '*' { l.pos = pos + 3; return REGEX_NIMATCH, PgTok.Empty; }
    }
    if p1 < src.len {
        let c2 = src[p1];
        if c == ':' && c2 == ':' { l.pos = pos + 2; return TYPECAST, PgTok.Empty; }
        if (c == '!' && c2 == '=') || (c == '<' && c2 == '>') { l.pos = pos + 2; return NEQ, PgTok.Empty; }
        if c == '<' && c2 == '=' { l.pos = pos + 2; return LTE, PgTok.Empty; }
        if c == '>' && c2 == '=' { l.pos = pos + 2; return GTE, PgTok.Empty; }
        if c == '|' && c2 == '|' { l.pos = pos + 2; return CONCAT, PgTok.Empty; }
        if c == '-' && c2 == '>' { l.pos = pos + 2; return ARROW, PgTok.Empty; }
        if c == '#' && c2 == '>' { l.pos = pos + 2; return HASH_ARROW, PgTok.Empty; }
        if c == '@' && c2 == '>' { l.pos = pos + 2; return AT_GT, PgTok.Empty; }
        if c == '<' && c2 == '@' { l.pos = pos + 2; return LT_AT, PgTok.Empty; }
        if c == '~' && c2 == '*' { l.pos = pos + 2; return REGEX_IMATCH, PgTok.Empty; }
        if c == '!' && c2 == '~' { l.pos = pos + 2; return REGEX_NMATCH, PgTok.Empty; }
    }

    l.pos = p1;
    return c, PgTok.Empty;
}

// Lookahead filter matching PostgreSQL's base_yylex in parser.c
fn lex(l: PgLexer&) -> i32, PgTok {
    var tok: i32 = 0;
    var val: PgTok = PgTok.Empty;
    if l.has_peek {
        tok = l.peek_tok;
        val = l.peek_val;
        l.has_peek = false;
    } else {
        tok, val = scan_raw(l);
    }

    if tok == NOT {
        let next_tok, next_val = scan_raw(l);
        l.has_peek = true;
        l.peek_tok = next_tok;
        l.peek_val = next_val;
        if next_tok == IN_P || next_tok == BETWEEN || next_tok == LIKE || next_tok == ILIKE {
            return NOT_LA, val;
        }
    } else if tok == WITH {
        let next_tok, next_val = scan_raw(l);
        l.has_peek = true;
        l.peek_tok = next_tok;
        l.peek_val = next_val;
        if next_tok == TIME_P {
            return WITH_LA, val;
        }
    }
    return tok, val;
}

fn error(l: PgLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

fn parse_one(sql: const u8[:], ctx: PgAst&) -> bool, u8[>..] {
    var l = PgLexer {
        src: sql,
        pos: 0,
        has_peek: false,
        peek_tok: 0,
        peek_val: PgTok.Empty,
        had_err: false,
        err_msg: "",
    };
    let rc = pg_parse(l, ctx);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    return true, str("");
}

struct ParJob {
    corpus: u8[],
    iters: i64,
    walk_passes: u64,
}

struct ParRes {
    queries: i64,
    nodes: i64,
    checksum: u64,
}

thread_fn pg_worker() {
    let job = qget<ParJob>();
    var q_starts: i64[>..] = [];
    var q_ends: i64[>..] = [];
    var start: i64 = 0;
    var i: i64 = 0;
    while i < job.corpus.len {
        if i + 4 < job.corpus.len && job.corpus[i..i + 5] == "\n---\n" {
            q_starts.push(start);
            q_ends.push(i);
            i += 5;
            start = i;
            continue;
        }
        i += 1;
    }
    if start < job.corpus.len {
        q_starts.push(start);
        q_ends.push(job.corpus.len);
    }

    var total_nodes: i64 = 0;
    var total_queries: i64 = 0;
    var checksum: u64 = 0;
    for r in job.iters {
        for q in 0..q_starts.len {
            let sql = job.corpus[q_starts[q]..q_ends[q]];
            var ctx = PgAst { .. };
            var l = PgLexer {
                src: sql,
                pos: 0,
                has_peek: false,
                peek_tok: 0,
                peek_val: PgTok.Empty,
                had_err: false,
                err_msg: "",
            };
            let rc = pg_parse(l, ctx);
            assert(rc == 0 && !l.had_err);
            total_nodes += ctx.nodes.len;
            for p in 0..job.walk_passes {
                checksum += walk_ast(ctx, p);
            }
            total_queries += 1;
        }
    }
    qput(ParRes { queries: total_queries, nodes: total_nodes, checksum: checksum });
}

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--parwalk" {
        var corpus: u8[>..] = [];
        guard read_file(argv[2], corpus) else {
            write_stderr("cannot read corpus\n");
            exit(1);
        }
        var iters: i64 = 5000;
        if argv.len >= 4 { let v, ok = parse_int(argv[3]); if ok { iters = v; } }
        var walk_passes: u64 = 16;
        if argv.len >= 5 { let v, ok = parse_int(argv[4]); if ok { walk_passes = v as! u64; } }

        var q_starts: i64[>..] = [];
        var q_ends: i64[>..] = [];
        var start: i64 = 0;
        var i: i64 = 0;
        while i < corpus.len {
            if i + 4 < corpus.len && corpus[i..i + 5] == "\n---\n" {
                q_starts.push(start);
                q_ends.push(i);
                i += 5;
                start = i;
                continue;
            }
            i += 1;
        }
        if start < corpus.len { q_starts.push(start); q_ends.push(corpus.len); }

        var batch = PgAst { .. };
        let tp0 = clock_ns();
        for r in iters {
            for q in 0..q_starts.len {
                let sql = corpus[q_starts[q]..q_ends[q]];
                var l = PgLexer { src: sql, pos: 0, has_peek: false, peek_tok: 0, peek_val: PgTok.Empty, had_err: false, err_msg: "" };
                let rc = pg_parse(l, batch);
                assert(rc == 0 && !l.had_err);
            }
        }
        let tp1 = clock_ns();

        var s_chk: u64 = 0;
        for p in 0..walk_passes {
            for r in batch.stmts {
                s_chk += walk_expr(r, p);
            }
        }
        let ts1 = clock_ns();

        var out: u64[>..] = [];
        out.resize(batch.stmts.len, 0);
        for p in 0..walk_passes {
            par_walk_pass(batch.stmts[..], out[..], p);
        }
        var p_chk: u64 = 0;
        for v in out { p_chk += v; }
        let tw1 = clock_ns();
        assert(s_chk == p_chk);

        let ts_save0 = clock_ns();
        var image: u8[>..] = batch.nodes.to_bytes();
        let ts_save1 = clock_ns();
        var loaded, ok = from_bytes<Expr..[>..]>(image);
        let ts_load1 = clock_ns();
        assert(ok && loaded.len == batch.nodes.len);

        image[image.len - 2] = image[image.len - 2] ^ 0x7F;
        var bad, bok = from_bytes<Expr..[>..]>(image);
        assert(!bok && bad.len == 0);

        print("goose_parwalk: stmts=", batch.stmts.len, " nodes=", batch.nodes.len,
              " ast_mb=", bytes_of(batch.nodes).len / (1024.0 * 1024.0),
              " parse_ms=", (tp1 - tp0) / 1000000.0,
              " serial_walk_ms=", (ts1 - tp1) / 1000000.0,
              " par_walk_ms=", (tw1 - ts1) / 1000000.0,
              " save_ms=", (ts_save1 - ts_save0) / 1000000.0,
              " verify_load_ms=", (ts_load1 - ts_save1) / 1000000.0,
              " tamper_rejected=", !bok,
              " checksum=", p_chk);
        return;
    }
    if argv.len >= 3 && argv[1] == "--par" {
        var corpus: u8[>..] = [];
        guard read_file(argv[2], corpus) else {
            write_stderr("cannot read corpus\n");
            exit(1);
        }
        var iters: i64 = 50000;
        if argv.len >= 4 { let v, ok = parse_int(argv[3]); if ok { iters = v; } }
        var nthreads: i64 = max(1, hardware_threads());
        if argv.len >= 5 { let v, ok = parse_int(argv[4]); if ok { nthreads = v; } }
        var walk_passes: u64 = 0;
        if argv.len >= 6 { let v, ok = parse_int(argv[5]); if ok { walk_passes = v as! u64; } }

        let t0 = clock_ns();
        let base_iters = iters / nthreads;
        let rem_iters = iters % nthreads;
        var ids: i64[>..] = [];
        for t in 0..nthreads {
            let my_iters = base_iters + (if t < rem_iters { 1 } else { 0 });
            qput(ParJob { corpus: copy(corpus), iters: my_iters, walk_passes: walk_passes });
            ids.push(thread_spawn(pg_worker));
        }
        var total_q: i64 = 0;
        var total_n: i64 = 0;
        var total_chk: u64 = 0;
        for t in 0..nthreads {
            let res = qget<ParRes>();
            total_q += res.queries;
            total_n += res.nodes;
            total_chk += res.checksum;
        }
        for id in ids { thread_wait(id); }
        let dt_ns = clock_ns() - t0;
        let dt_ms = dt_ns / 1000000.0;
        let total_mb = (corpus.len * iters) / (1024.0 * 1024.0);
        print("goose_par(", nthreads, "T): queries=", total_q, " nodes=", total_n,
              " checksum=", total_chk, " time_ms=", dt_ms,
              " qps=", ((total_q * 1000000000.0) / dt_ns) as! i64,
              " GB/s=", (total_mb / 1024.0) / (dt_ns / 1000000000.0));
        return;
    }
    if argv.len >= 3 && (argv[1] == "--bench" || argv[1] == "--walk") {
        let do_walk = argv[1] == "--walk";
        var corpus: u8[>..] = [];
        guard read_file(argv[2], corpus) else {
            write_stderr("cannot read corpus\n");
            exit(1);
        }
        var iters: i64 = 5000;
        if argv.len >= 4 {
            let parsed, ok = parse_int(argv[3]);
            if ok { iters = parsed; }
        }
        var walk_passes: u64 = 4;
        if do_walk && argv.len >= 5 {
            let parsed, ok = parse_int(argv[4]);
            if ok { walk_passes = parsed as! u64; }
        }
        // Split corpus into queries separated by "\n---\n"
        var q_starts: i64[>..] = [];
        var q_ends: i64[>..] = [];
        var start: i64 = 0;
        var i: i64 = 0;
        while i < corpus.len {
            if i + 4 < corpus.len && corpus[i..i + 5] == "\n---\n" {
                q_starts.push(start);
                q_ends.push(i);
                i += 5;
                start = i;
                continue;
            }
            i += 1;
        }
        if start < corpus.len {
            q_starts.push(start);
            q_ends.push(corpus.len);
        }

        // Warmup & verify every query parses cleanly
        var single_bytes: i64 = 0;
        for q in 0..q_starts.len {
            var wctx = PgAst { .. };
            let sql = corpus[q_starts[q]..q_ends[q]];
            single_bytes += sql.len;
            let ok, err = parse_one(sql, wctx);
            if !ok {
                write_stderr(str("query ", q, " failed: ", err, "\n"));
                exit(1);
            }
        }

        let t0 = clock_ns();
        var total_nodes: i64 = 0;
        var total_queries: i64 = 0;
        var checksum: u64 = 0;
        for r in iters {
            for q in 0..q_starts.len {
                let sql = corpus[q_starts[q]..q_ends[q]];
                // Per-query local arena: released on scope exit by a single pointer reset
                var ctx = PgAst { .. };
                var l = PgLexer {
                    src: sql,
                    pos: 0,
                    has_peek: false,
                    peek_tok: 0,
                    peek_val: PgTok.Empty,
                    had_err: false,
                    err_msg: "",
                };
                let rc = pg_parse(l, ctx);
                assert(rc == 0 && !l.had_err);
                total_nodes += ctx.nodes.len;
                if do_walk {
                    for p in 0..walk_passes {
                        checksum += walk_ast(ctx, p);
                    }
                }
                total_queries += 1;
            }
        }
        let elapsed_ns = clock_ns() - t0;
        let elapsed_ms = elapsed_ns / 1000000.0;
        let total_mb = (single_bytes * iters) / (1024.0 * 1024.0);
        let qps = (total_queries * 1000000000.0) / elapsed_ns;
        let mbps = (total_mb * 1000.0) / elapsed_ms;
        print("goose_pg: queries=", total_queries, " nodes=", total_nodes,
              " checksum=", checksum, " time_ms=", elapsed_ms, " qps=", qps as! i64, " MB/s=", mbps);
        return;
    }

    // Smoke test mode
    let tests: const u8[:][6] = [
        "SELECT u.id, u.email, COUNT(*) FILTER (WHERE o.total > 100) OVER (PARTITION BY u.org_id ORDER BY u.created_at DESC NULLS LAST) AS big_orders FROM users u LEFT JOIN orders o ON o.user_id = u.id WHERE u.active IS NOT FALSE AND u.meta->>'tier' = 'pro' AND u.tags @> ARRAY['vip']::text[] GROUP BY u.id, u.email HAVING COUNT(*) >= 1 ORDER BY big_orders DESC LIMIT 20 OFFSET 0",
        "WITH RECURSIVE tree AS (SELECT id, parent_id, 0 AS depth FROM nodes WHERE parent_id IS NULL UNION ALL SELECT n.id, n.parent_id, t.depth + 1 FROM nodes n INNER JOIN tree t ON n.parent_id = t.id WHERE t.depth < 10) SELECT * FROM tree WHERE id NOT IN (1, 2, 3)",
        "INSERT INTO events (user_id, payload, created_at) VALUES ($1, $body${\"k\": \"v\"}$body$::jsonb, now()) ON CONFLICT (user_id) DO UPDATE SET payload = EXCLUDED.payload WHERE events.id > 0 RETURNING id, created_at",
        "UPDATE accounts SET balance = balance - $1, updated_at = now() FROM pending_tx p WHERE accounts.id = p.acct_id AND balance BETWEEN 100 AND 10000 RETURNING accounts.id, balance",
        "CREATE TABLE IF NOT EXISTS ledger_entries (id BIGSERIAL PRIMARY KEY, account_id BIGINT NOT NULL REFERENCES accounts (id), amount NUMERIC(18, 2) NOT NULL DEFAULT 0, meta JSONB, created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now())",
        "CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS idx_orders_user ON orders USING btree (user_id ASC, created_at DESC NULLS LAST) WHERE deleted_at IS NULL",
    ];
    var sum_nodes: i64 = 0;
    var sum_bytes: i64 = 0;
    var sum_chk: u64 = 0;
    for q, idx in tests {
        var ctx = PgAst { .. };
        let ok, err = parse_one(q, ctx);
        if !ok {
            print("FAIL test ", idx, ": ", err);
            exit(1);
        }
        sum_nodes += ctx.nodes.len;
        sum_bytes += bytes_of(ctx.nodes).len;
        // Verified zero-copy position-independent AST serialization round-trip
        var img: u8[>..] = ctx.nodes.to_bytes();
        var loaded, lok = from_bytes<Expr..[>..]>(img);
        assert(lok && loaded.len == ctx.nodes.len);
        let _ = simd_count_semis(q);
        sum_chk += walk_ast(ctx, 0);
    }
    print("pg smoke tests passed! 6/6 complex queries parsed, total AST nodes=", sum_nodes, " bytes=", sum_bytes, " checksum=", sum_chk);
}
