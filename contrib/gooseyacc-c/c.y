%{
namespace gooseyacc_c;
import std;

// ANSI C99/C11 LALR(1) grammar with scoped lexer-feedback typedef symbol table
// for gooseyacc.
//
// Features:
//   - 0 shift/reduce and 0 reduce/reduce conflicts
//   - %scan SIMD whitespace skipping
//   - Classic C "lexer hack": scoped typedef symbol table shared between grammar
//     actions and lexer so `(T) * x` (cast vs multiply) parses unambiguously
//   - C89 / C99 / C11: K&R & prototype functions, mixed decls/stmts, for-init
//     decls, designated initializers, compound literals, bitfields, _Static_assert,
//     _Generic, _Atomic, _Alignof, _Alignas, adjacent string literal concatenation
//   - Tolerates common glibc/clang preprocessed header extensions (__extension__,
//     __attribute__((...)), __asm__(...), __restrict, __inline, __builtin_va_list,
//     _Float32/_Float64/_Float128/__float128/__int128) so real `#include <stdio.h>`
//     preprocessed translation units parse out of the box.

struct SymEntry {
    off:        i32  = 0,
    len:        i32  = 0,
    scope:      i32  = 0,
    is_typedef: bool = false,
}

// Variable-mode top-level C AST stored in a contiguous grow-only arena.
// Position-independent (`to_bytes(doc.items)` / `from_bytes<CItem..[>..]>`) with zero globals.
enum CItem {
    FuncDef { name_off: i32, name_len: i32 },
    Decl { name_off: i32, name_len: i32, is_typedef: bool },
    StaticAssert,
}

root struct CDoc {
    items:       CItem..[>..]  = [],
    decls:       i32           = 0,
    funcs:       i32           = 0,
    syms:        SymEntry[>..] = [],
    is_typedef:  bool[>..]     = [],
    scope:       i32           = 0,
    cur_typedef: bool          = false,
    in_params:   i32           = 0,
}

inline fn c_item_name(src: const u8[:], item: const CItem..&) -> const u8[:] {
    match item {
        FuncDef &f   => if f.name_off >= 0 { src[f.name_off..f.name_off + f.name_len] } else { "" },
        Decl &d      => if d.name_off >= 0 { src[d.name_off..d.name_off + d.name_len] } else { "" },
        StaticAssert => "_Static_assert",
    }
}

fn c_reset(ctx: CDoc&) {
    ctx.items.clear();
    ctx.decls = 0;
    ctx.funcs = 0;
    ctx.syms.clear();
    ctx.is_typedef.clear();
    ctx.scope = 0;
    ctx.cur_typedef = false;
    ctx.in_params = 0;
}

fn c_push_scope(ctx: CDoc&) {
    ctx.scope += 1;
}

fn c_pop_scope(ctx: CDoc&) {
    while ctx.syms.len > 0 && ctx.syms[ctx.syms.len - 1].scope == ctx.scope {
        let _ = ctx.syms.pop();
    }
    if ctx.scope > 0 { ctx.scope -= 1; }
}

fn c_push_decl_ctx(ctx: CDoc&) {
    ctx.is_typedef.push(ctx.cur_typedef);
    ctx.cur_typedef = false;
}

fn c_pop_decl_ctx(ctx: CDoc&) {
    if ctx.is_typedef.len > 0 {
        ctx.cur_typedef = ctx.is_typedef.pop();
    } else {
        ctx.cur_typedef = false;
    }
}

fn c_lookup_typedef(ctx: const CDoc&, src: const u8[:], name: const u8[:]) -> bool {
    var i: i32 = (ctx.syms.len as! i32) - 1;
    while i >= 0 {
        let e = ctx.syms[i];
        if e.len == (name.len as! i32) && src[e.off..e.off + e.len] == name {
            return e.is_typedef;
        }
        i -= 1;
    }
    return false;
}

fn c_declare(ctx: CDoc&, off: i32, len: i32) {
    if off < 0 || len <= 0 { return; }
    // Do not register typedefs from parameter lists or struct member fields
    let is_td = ctx.cur_typedef && ctx.in_params == 0;
    ctx.syms.push(SymEntry {
        off:        off,
        len:        len,
        scope:      ctx.scope,
        is_typedef: is_td,
    });
    if ctx.scope == 0 && ctx.in_params == 0 {
        ctx.items.push(CItem.Decl { name_off: off, name_len: len, is_typedef: is_td });
    }
}
%}

%lex_ctx

%union {
    N { v: i32 },
    Span { off: i32, len: i32 },
}

%scan ws = ' ' | '\t' | '\n' | '\r' | 11 | 12
%scan ident = 'a'..'z' | 'A'..'Z' | '0'..'9' | '_' | '$'

%token <Span> IDENT TYPE_NAME
%token CONSTANT STRING_LIT
%token SIZEOF PTR_OP INC_OP DEC_OP LEFT_OP RIGHT_OP LE_OP GE_OP EQ_OP NE_OP
%token AND_OP OR_OP MUL_ASSIGN DIV_ASSIGN MOD_ASSIGN ADD_ASSIGN
%token SUB_ASSIGN LEFT_ASSIGN RIGHT_ASSIGN AND_ASSIGN XOR_ASSIGN OR_ASSIGN
%token ELLIPSIS

%token TYPEDEF EXTERN STATIC AUTO REGISTER INLINE RESTRICT NORETURN THREAD_LOCAL
%token CHAR SHORT INT LONG SIGNED UNSIGNED FLOAT DOUBLE CONST VOLATILE VOID
%token BOOL COMPLEX IMAGINARY ATOMIC ATOMIC_SPEC
%token STRUCT UNION ENUM
%token CASE DEFAULT IF ELSE SWITCH WHILE DO FOR GOTO CONTINUE BREAK RETURN
%token ALIGNAS ALIGNOF GENERIC STATIC_ASSERT BUILTIN_VA_ARG

/* Resolve dangling-else cleanly to 0 conflicts */
%nonassoc LOWER_THAN_ELSE
%nonassoc ELSE

%type <N> translation_unit external_declaration function_definition
%type <N> declaration declaration_list declaration_specifiers
%type <N> init_declarator_list init_declarator redecl_init_declarator_list redecl_init_declarator
%type <N> storage_class_specifier type_qualifier function_specifier alignment_specifier
%type <N> struct_or_union_specifier struct_or_union struct_declaration_list struct_declaration
%type <N> specifier_qualifier_list struct_declarator_list struct_declarator
%type <N> enum_specifier enumerator_list enumerator
%type <N> pointer type_qualifier_list parameter_type_list parameter_list parameter_declaration
%type <N> identifier_list type_name abstract_declarator direct_abstract_declarator
%type <N> initializer initializer_list designation designator_list designator
%type <N> static_assert_declaration
%type <N> statement labeled_statement compound_statement block_item_list block_item
%type <N> expression_statement selection_statement iteration_statement jump_statement
%type <N> primary_expression generic_selection generic_assoc_list generic_association
%type <N> postfix_expression argument_expression_list unary_expression unary_operator
%type <N> cast_expression multiplicative_expression additive_expression shift_expression
%type <N> relational_expression equality_expression and_expression exclusive_or_expression
%type <N> inclusive_or_expression logical_and_expression logical_or_expression
%type <N> conditional_expression assignment_expression assignment_operator expression constant_expression
%type <N> string_literal
%type <Span> declarator direct_declarator redecl_declarator redecl_direct_declarator any_ident

%start translation_unit

%%

translation_unit
    : /* empty */                           { $$ = CSym.N { v: 0 }; }
    | translation_unit external_declaration { $$ = CSym.N { v: $1.v + 1 }; }
    ;

external_declaration
    : function_definition { ctx.funcs += 1; $$ = CSym.N { v: 1 }; }
    | declaration         { ctx.decls += 1; $$ = CSym.N { v: 1 }; }
    | ';'                 { $$ = CSym.N { v: 0 }; }
    ;

/* --- Expressions --------------------------------------------------------- */

string_literal
    : STRING_LIT                { $$ = CSym.N { v: 1 }; }
    | string_literal STRING_LIT { $$ = CSym.N { v: $1.v + 1 }; }
    ;

any_ident
    : IDENT     { $$ = $1; }
    | TYPE_NAME { $$ = $1; }
    ;

primary_expression
    : IDENT              { $$ = CSym.N { v: 1 }; }
    | CONSTANT           { $$ = CSym.N { v: 1 }; }
    | string_literal     { $$ = CSym.N { v: 1 }; }
    | '(' expression ')' { $$ = CSym.N { v: 1 }; }
    | '(' compound_statement ')' { $$ = CSym.N { v: 1 }; }
    | BUILTIN_VA_ARG '(' assignment_expression ',' type_name ')' { $$ = CSym.N { v: 1 }; }
    | generic_selection  { $$ = CSym.N { v: 1 }; }
    ;

generic_selection
    : GENERIC '(' assignment_expression ',' generic_assoc_list ')' { $$ = CSym.N { v: 1 }; }
    ;

generic_assoc_list
    : generic_association                        { $$ = CSym.N { v: 1 }; }
    | generic_assoc_list ',' generic_association { $$ = CSym.N { v: $1.v + 1 }; }
    ;

generic_association
    : type_name ':' assignment_expression { $$ = CSym.N { v: 1 }; }
    | DEFAULT ':' assignment_expression   { $$ = CSym.N { v: 1 }; }
    ;

postfix_expression
    : primary_expression                                  { $$ = CSym.N { v: 1 }; }
    | postfix_expression '[' expression ']'               { $$ = CSym.N { v: 1 }; }
    | postfix_expression '(' ')'                          { $$ = CSym.N { v: 1 }; }
    | postfix_expression '(' argument_expression_list ')' { $$ = CSym.N { v: 1 }; }
    | postfix_expression '.' any_ident                    { $$ = CSym.N { v: 1 }; }
    | postfix_expression PTR_OP any_ident                 { $$ = CSym.N { v: 1 }; }
    | postfix_expression INC_OP                           { $$ = CSym.N { v: 1 }; }
    | postfix_expression DEC_OP                           { $$ = CSym.N { v: 1 }; }
    | '(' type_name ')' '{' initializer_list '}'          { $$ = CSym.N { v: 1 }; }
    | '(' type_name ')' '{' initializer_list ',' '}'      { $$ = CSym.N { v: 1 }; }
    | '(' type_name ')' '{' '}'                           { $$ = CSym.N { v: 1 }; }
    ;

argument_expression_list
    : assignment_expression                              { $$ = CSym.N { v: 1 }; }
    | argument_expression_list ',' assignment_expression { $$ = CSym.N { v: $1.v + 1 }; }
    ;

unary_expression
    : postfix_expression          { $$ = CSym.N { v: 1 }; }
    | INC_OP unary_expression     { $$ = CSym.N { v: 1 }; }
    | DEC_OP unary_expression     { $$ = CSym.N { v: 1 }; }
    | unary_operator cast_expression { $$ = CSym.N { v: 1 }; }
    | SIZEOF unary_expression     { $$ = CSym.N { v: 1 }; }
    | SIZEOF '(' type_name ')'    { $$ = CSym.N { v: 1 }; }
    | ALIGNOF '(' type_name ')'   { $$ = CSym.N { v: 1 }; }
    ;

unary_operator
    : '&' { $$ = CSym.N { v: 1 }; }
    | '*' { $$ = CSym.N { v: 1 }; }
    | '+' { $$ = CSym.N { v: 1 }; }
    | '-' { $$ = CSym.N { v: 1 }; }
    | '~' { $$ = CSym.N { v: 1 }; }
    | '!' { $$ = CSym.N { v: 1 }; }
    ;

cast_expression
    : unary_expression                  { $$ = CSym.N { v: 1 }; }
    | '(' type_name ')' cast_expression { $$ = CSym.N { v: 1 }; }
    ;

multiplicative_expression
    : cast_expression                               { $$ = CSym.N { v: 1 }; }
    | multiplicative_expression '*' cast_expression { $$ = CSym.N { v: 1 }; }
    | multiplicative_expression '/' cast_expression { $$ = CSym.N { v: 1 }; }
    | multiplicative_expression '%' cast_expression { $$ = CSym.N { v: 1 }; }
    ;

additive_expression
    : multiplicative_expression                         { $$ = CSym.N { v: 1 }; }
    | additive_expression '+' multiplicative_expression { $$ = CSym.N { v: 1 }; }
    | additive_expression '-' multiplicative_expression { $$ = CSym.N { v: 1 }; }
    ;

shift_expression
    : additive_expression                           { $$ = CSym.N { v: 1 }; }
    | shift_expression LEFT_OP additive_expression  { $$ = CSym.N { v: 1 }; }
    | shift_expression RIGHT_OP additive_expression { $$ = CSym.N { v: 1 }; }
    ;

relational_expression
    : shift_expression                             { $$ = CSym.N { v: 1 }; }
    | relational_expression '<' shift_expression   { $$ = CSym.N { v: 1 }; }
    | relational_expression '>' shift_expression   { $$ = CSym.N { v: 1 }; }
    | relational_expression LE_OP shift_expression { $$ = CSym.N { v: 1 }; }
    | relational_expression GE_OP shift_expression { $$ = CSym.N { v: 1 }; }
    ;

equality_expression
    : relational_expression                           { $$ = CSym.N { v: 1 }; }
    | equality_expression EQ_OP relational_expression { $$ = CSym.N { v: 1 }; }
    | equality_expression NE_OP relational_expression { $$ = CSym.N { v: 1 }; }
    ;

and_expression
    : equality_expression                    { $$ = CSym.N { v: 1 }; }
    | and_expression '&' equality_expression { $$ = CSym.N { v: 1 }; }
    ;

exclusive_or_expression
    : and_expression                             { $$ = CSym.N { v: 1 }; }
    | exclusive_or_expression '^' and_expression { $$ = CSym.N { v: 1 }; }
    ;

inclusive_or_expression
    : exclusive_or_expression                             { $$ = CSym.N { v: 1 }; }
    | inclusive_or_expression '|' exclusive_or_expression { $$ = CSym.N { v: 1 }; }
    ;

logical_and_expression
    : inclusive_or_expression                               { $$ = CSym.N { v: 1 }; }
    | logical_and_expression AND_OP inclusive_or_expression { $$ = CSym.N { v: 1 }; }
    ;

logical_or_expression
    : logical_and_expression                             { $$ = CSym.N { v: 1 }; }
    | logical_or_expression OR_OP logical_and_expression { $$ = CSym.N { v: 1 }; }
    ;

conditional_expression
    : logical_or_expression                                           { $$ = CSym.N { v: 1 }; }
    | logical_or_expression '?' expression ':' conditional_expression { $$ = CSym.N { v: 1 }; }
    ;

assignment_expression
    : conditional_expression                                     { $$ = CSym.N { v: 1 }; }
    | unary_expression assignment_operator assignment_expression { $$ = CSym.N { v: 1 }; }
    ;

assignment_operator
    : '='          { $$ = CSym.N { v: 1 }; }
    | MUL_ASSIGN   { $$ = CSym.N { v: 1 }; }
    | DIV_ASSIGN   { $$ = CSym.N { v: 1 }; }
    | MOD_ASSIGN   { $$ = CSym.N { v: 1 }; }
    | ADD_ASSIGN   { $$ = CSym.N { v: 1 }; }
    | SUB_ASSIGN   { $$ = CSym.N { v: 1 }; }
    | LEFT_ASSIGN  { $$ = CSym.N { v: 1 }; }
    | RIGHT_ASSIGN { $$ = CSym.N { v: 1 }; }
    | AND_ASSIGN   { $$ = CSym.N { v: 1 }; }
    | XOR_ASSIGN   { $$ = CSym.N { v: 1 }; }
    | OR_ASSIGN    { $$ = CSym.N { v: 1 }; }
    ;

expression
    : assignment_expression                { $$ = CSym.N { v: 1 }; }
    | expression ',' assignment_expression { $$ = CSym.N { v: 1 }; }
    ;

constant_expression
    : conditional_expression { $$ = CSym.N { v: 1 }; }
    ;

/* --- Declarations -------------------------------------------------------- */

declaration
    : decl_specs_untyped ';'
        { ctx.cur_typedef = false; $$ = CSym.N { v: 1 }; }
    | decl_specs_untyped init_declarator_list ';'
        { ctx.cur_typedef = false; $$ = CSym.N { v: 1 }; }
    | decl_specs_typed ';'
        { ctx.cur_typedef = false; $$ = CSym.N { v: 1 }; }
    | decl_specs_typed redecl_init_declarator_list ';'
        { ctx.cur_typedef = false; $$ = CSym.N { v: 1 }; }
    | static_assert_declaration
        { if ctx.scope == 0 { ctx.items.push(CItem.StaticAssert); } $$ = CSym.N { v: 1 }; }
    ;

/* Split declaration_specifiers into untyped vs typed so TYPE_NAME is never
   ambiguous with a redeclared typedef/variable name (0 LALR conflicts). */
declaration_specifiers
    : decl_specs_untyped { $$ = CSym.N { v: 1 }; }
    | decl_specs_typed   { $$ = CSym.N { v: 1 }; }
    ;

decl_specs_untyped
    : storage_class_specifier
    | storage_class_specifier decl_specs_untyped
    | type_qualifier
    | type_qualifier decl_specs_untyped
    | function_specifier
    | function_specifier decl_specs_untyped
    | alignment_specifier
    | alignment_specifier decl_specs_untyped
    ;

decl_specs_typed
    : type_specifier_non_td
    | type_specifier_non_td decl_specs_after_non_td
    | TYPE_NAME
    | TYPE_NAME decl_specs_untyped
    | storage_class_specifier decl_specs_typed
    | type_qualifier decl_specs_typed
    | function_specifier decl_specs_typed
    | alignment_specifier decl_specs_typed
    ;

decl_specs_after_non_td
    : storage_class_specifier
    | storage_class_specifier decl_specs_after_non_td
    | type_qualifier
    | type_qualifier decl_specs_after_non_td
    | function_specifier
    | function_specifier decl_specs_after_non_td
    | alignment_specifier
    | alignment_specifier decl_specs_after_non_td
    | type_specifier_non_td
    | type_specifier_non_td decl_specs_after_non_td
    ;

init_declarator_list
    : init_declarator                          { $$ = CSym.N { v: 1 }; }
    | init_declarator_list ',' init_declarator { $$ = CSym.N { v: $1.v + 1 }; }
    ;

init_declarator
    : declarator                 { c_declare(ctx, $1.off, $1.len); $$ = CSym.N { v: 1 }; }
    | declarator '=' initializer { c_declare(ctx, $1.off, $1.len); $$ = CSym.N { v: 1 }; }
    ;

redecl_init_declarator_list
    : redecl_init_declarator                                 { $$ = CSym.N { v: 1 }; }
    | redecl_init_declarator_list ',' redecl_init_declarator { $$ = CSym.N { v: $1.v + 1 }; }
    ;

redecl_init_declarator
    : redecl_declarator                 { c_declare(ctx, $1.off, $1.len); $$ = CSym.N { v: 1 }; }
    | redecl_declarator '=' initializer { c_declare(ctx, $1.off, $1.len); $$ = CSym.N { v: 1 }; }
    ;

storage_class_specifier
    : TYPEDEF      { ctx.cur_typedef = true; $$ = CSym.N { v: 1 }; }
    | EXTERN       { $$ = CSym.N { v: 1 }; }
    | STATIC       { $$ = CSym.N { v: 1 }; }
    | THREAD_LOCAL { $$ = CSym.N { v: 1 }; }
    | AUTO         { $$ = CSym.N { v: 1 }; }
    | REGISTER     { $$ = CSym.N { v: 1 }; }
    ;

type_specifier_non_td
    : VOID
    | CHAR
    | SHORT
    | INT
    | LONG
    | FLOAT
    | DOUBLE
    | SIGNED
    | UNSIGNED
    | BOOL
    | COMPLEX
    | IMAGINARY
    | ATOMIC_SPEC '(' type_name ')'
    | struct_or_union_specifier
    | enum_specifier
    ;

struct_or_union_specifier
    : struct_or_union any_ident '{' { c_push_decl_ctx(ctx); } struct_declaration_list '}' { c_pop_decl_ctx(ctx); $$ = CSym.N { v: 1 }; }
    | struct_or_union any_ident '{' '}' { $$ = CSym.N { v: 1 }; }
    | struct_or_union '{' { c_push_decl_ctx(ctx); } struct_declaration_list '}' { c_pop_decl_ctx(ctx); $$ = CSym.N { v: 1 }; }
    | struct_or_union '{' '}' { $$ = CSym.N { v: 1 }; }
    | struct_or_union any_ident { $$ = CSym.N { v: 1 }; }
    ;

struct_or_union
    : STRUCT { $$ = CSym.N { v: 1 }; }
    | UNION  { $$ = CSym.N { v: 2 }; }
    ;

struct_declaration_list
    : struct_declaration                         { $$ = CSym.N { v: 1 }; }
    | struct_declaration_list struct_declaration { $$ = CSym.N { v: $1.v + 1 }; }
    ;

struct_declaration
    : specifier_qualifier_list struct_declarator_list ';' { $$ = CSym.N { v: 1 }; }
    | specifier_qualifier_list ';'                        { $$ = CSym.N { v: 1 }; }
    | static_assert_declaration                           { $$ = CSym.N { v: 1 }; }
    | ';'                                                 { $$ = CSym.N { v: 0 }; }
    ;

specifier_qualifier_list
    : sq_list_typed { $$ = CSym.N { v: 1 }; }
    ;

sq_list_untyped
    : type_qualifier
    | type_qualifier sq_list_untyped
    | alignment_specifier
    | alignment_specifier sq_list_untyped
    ;

sq_list_typed
    : type_specifier_non_td
    | type_specifier_non_td sq_list_after_non_td
    | TYPE_NAME
    | TYPE_NAME sq_list_untyped
    | type_qualifier sq_list_typed
    | alignment_specifier sq_list_typed
    ;

sq_list_after_non_td
    : type_qualifier
    | type_qualifier sq_list_after_non_td
    | alignment_specifier
    | alignment_specifier sq_list_after_non_td
    | type_specifier_non_td
    | type_specifier_non_td sq_list_after_non_td
    ;

struct_declarator_list
    : struct_declarator                            { $$ = CSym.N { v: 1 }; }
    | struct_declarator_list ',' struct_declarator { $$ = CSym.N { v: $1.v + 1 }; }
    ;

struct_declarator
    : redecl_declarator                         { $$ = CSym.N { v: 1 }; }
    | ':' constant_expression                   { $$ = CSym.N { v: 1 }; }
    | redecl_declarator ':' constant_expression { $$ = CSym.N { v: 1 }; }
    ;

enum_specifier
    : ENUM '{' enumerator_list '}'               { $$ = CSym.N { v: 1 }; }
    | ENUM '{' enumerator_list ',' '}'           { $$ = CSym.N { v: 1 }; }
    | ENUM any_ident '{' enumerator_list '}'     { $$ = CSym.N { v: 1 }; }
    | ENUM any_ident '{' enumerator_list ',' '}' { $$ = CSym.N { v: 1 }; }
    | ENUM any_ident                             { $$ = CSym.N { v: 1 }; }
    ;

enumerator_list
    : enumerator                     { $$ = CSym.N { v: 1 }; }
    | enumerator_list ',' enumerator { $$ = CSym.N { v: $1.v + 1 }; }
    ;

enumerator
    : any_ident                         { $$ = CSym.N { v: 1 }; }
    | any_ident '=' constant_expression { $$ = CSym.N { v: 1 }; }
    ;

type_qualifier
    : CONST    { $$ = CSym.N { v: 1 }; }
    | RESTRICT { $$ = CSym.N { v: 1 }; }
    | VOLATILE { $$ = CSym.N { v: 1 }; }
    | ATOMIC   { $$ = CSym.N { v: 1 }; }
    ;

function_specifier
    : INLINE   { $$ = CSym.N { v: 1 }; }
    | NORETURN { $$ = CSym.N { v: 1 }; }
    ;

alignment_specifier
    : ALIGNAS '(' type_name ')'           { $$ = CSym.N { v: 1 }; }
    | ALIGNAS '(' constant_expression ')' { $$ = CSym.N { v: 1 }; }
    ;

declarator
    : pointer direct_declarator { $$ = $2; }
    | direct_declarator         { $$ = $1; }
    ;

direct_declarator
    : IDENT
        { $$ = $1; }
    | '(' declarator ')'
        { $$ = $2; }
    | direct_declarator '[' ']'
        { $$ = $1; }
    | direct_declarator '[' '*' ']'
        { $$ = $1; }
    | direct_declarator '[' STATIC type_qualifier_list assignment_expression ']'
        { $$ = $1; }
    | direct_declarator '[' STATIC assignment_expression ']'
        { $$ = $1; }
    | direct_declarator '[' type_qualifier_list '*' ']'
        { $$ = $1; }
    | direct_declarator '[' type_qualifier_list STATIC assignment_expression ']'
        { $$ = $1; }
    | direct_declarator '[' type_qualifier_list assignment_expression ']'
        { $$ = $1; }
    | direct_declarator '[' type_qualifier_list ']'
        { $$ = $1; }
    | direct_declarator '[' assignment_expression ']'
        { $$ = $1; }
    | direct_declarator '(' { ctx.in_params += 1; } parameter_type_list ')' { ctx.in_params -= 1; $$ = $1; }
    | direct_declarator '(' ')'
        { $$ = $1; }
    | direct_declarator '(' identifier_list ')'
        { $$ = $1; }
    ;

redecl_declarator
    : pointer redecl_direct_declarator { $$ = $2; }
    | redecl_direct_declarator         { $$ = $1; }
    ;

redecl_direct_declarator
    : any_ident
        { $$ = $1; }
    | '(' redecl_declarator ')'
        { $$ = $2; }
    | redecl_direct_declarator '[' ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' '*' ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' STATIC type_qualifier_list assignment_expression ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' STATIC assignment_expression ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' type_qualifier_list '*' ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' type_qualifier_list STATIC assignment_expression ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' type_qualifier_list assignment_expression ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' type_qualifier_list ']'
        { $$ = $1; }
    | redecl_direct_declarator '[' assignment_expression ']'
        { $$ = $1; }
    | redecl_direct_declarator '(' { ctx.in_params += 1; } parameter_type_list ')' { ctx.in_params -= 1; $$ = $1; }
    | redecl_direct_declarator '(' ')'
        { $$ = $1; }
    | redecl_direct_declarator '(' identifier_list ')'
        { $$ = $1; }
    ;

pointer
    : '*' type_qualifier_list pointer { $$ = CSym.N { v: 1 }; }
    | '*' type_qualifier_list         { $$ = CSym.N { v: 1 }; }
    | '*' pointer                     { $$ = CSym.N { v: 1 }; }
    | '*'                             { $$ = CSym.N { v: 1 }; }
    ;

type_qualifier_list
    : type_qualifier                     { $$ = CSym.N { v: 1 }; }
    | type_qualifier_list type_qualifier { $$ = CSym.N { v: $1.v + 1 }; }
    ;

parameter_type_list
    : parameter_list ',' ELLIPSIS { $$ = $1; }
    | parameter_list              { $$ = $1; }
    ;

parameter_list
    : parameter_declaration                    { $$ = CSym.N { v: 1 }; }
    | parameter_list ',' parameter_declaration { $$ = CSym.N { v: $1.v + 1 }; }
    ;

parameter_declaration
    : declaration_specifiers declarator          { $$ = CSym.N { v: 1 }; }
    | declaration_specifiers abstract_declarator { $$ = CSym.N { v: 1 }; }
    | declaration_specifiers                     { $$ = CSym.N { v: 1 }; }
    ;

identifier_list
    : IDENT                     { $$ = CSym.N { v: 1 }; }
    | identifier_list ',' IDENT { $$ = CSym.N { v: $1.v + 1 }; }
    ;

type_name
    : specifier_qualifier_list abstract_declarator { $$ = CSym.N { v: 1 }; }
    | specifier_qualifier_list                     { $$ = CSym.N { v: 1 }; }
    ;

abstract_declarator
    : pointer                            { $$ = CSym.N { v: 1 }; }
    | pointer direct_abstract_declarator { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator         { $$ = CSym.N { v: 1 }; }
    ;

direct_abstract_declarator
    : '(' abstract_declarator ')'                                           { $$ = CSym.N { v: 1 }; }
    | '[' ']'                                                               { $$ = CSym.N { v: 1 }; }
    | '[' '*' ']'                                                           { $$ = CSym.N { v: 1 }; }
    | '[' STATIC type_qualifier_list assignment_expression ']'              { $$ = CSym.N { v: 1 }; }
    | '[' STATIC assignment_expression ']'                                  { $$ = CSym.N { v: 1 }; }
    | '[' type_qualifier_list STATIC assignment_expression ']'              { $$ = CSym.N { v: 1 }; }
    | '[' type_qualifier_list assignment_expression ']'                     { $$ = CSym.N { v: 1 }; }
    | '[' type_qualifier_list ']'                                           { $$ = CSym.N { v: 1 }; }
    | '[' assignment_expression ']'                                         { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' ']'                                    { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' '*' ']'                                { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' STATIC type_qualifier_list assignment_expression ']' { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' STATIC assignment_expression ']'       { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' type_qualifier_list assignment_expression ']' { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' type_qualifier_list STATIC assignment_expression ']' { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' type_qualifier_list ']'                { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '[' assignment_expression ']'              { $$ = CSym.N { v: 1 }; }
    | '(' ')'                                                               { $$ = CSym.N { v: 1 }; }
    | '(' { ctx.in_params += 1; } parameter_type_list ')'                     { ctx.in_params -= 1; $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '(' ')'                                    { $$ = CSym.N { v: 1 }; }
    | direct_abstract_declarator '(' { ctx.in_params += 1; } parameter_type_list ')' { ctx.in_params -= 1; $$ = CSym.N { v: 1 }; }
    ;

initializer
    : '{' initializer_list '}'     { $$ = CSym.N { v: 1 }; }
    | '{' initializer_list ',' '}' { $$ = CSym.N { v: 1 }; }
    | '{' '}'                      { $$ = CSym.N { v: 0 }; }
    | assignment_expression        { $$ = CSym.N { v: 1 }; }
    ;

initializer_list
    : designation initializer                      { $$ = CSym.N { v: 1 }; }
    | initializer                                  { $$ = CSym.N { v: 1 }; }
    | initializer_list ',' designation initializer { $$ = CSym.N { v: $1.v + 1 }; }
    | initializer_list ',' initializer             { $$ = CSym.N { v: $1.v + 1 }; }
    ;

designation
    : designator_list '=' { $$ = $1; }
    ;

designator_list
    : designator                 { $$ = CSym.N { v: 1 }; }
    | designator_list designator { $$ = CSym.N { v: $1.v + 1 }; }
    ;

designator
    : '[' constant_expression ']'                              { $$ = CSym.N { v: 1 }; }
    | '[' constant_expression ELLIPSIS constant_expression ']' { $$ = CSym.N { v: 1 }; }
    | '.' any_ident                                            { $$ = CSym.N { v: 1 }; }
    ;

static_assert_declaration
    : STATIC_ASSERT '(' constant_expression ',' string_literal ')' ';' { $$ = CSym.N { v: 1 }; }
    | STATIC_ASSERT '(' constant_expression ')' ';'                    { $$ = CSym.N { v: 1 }; }
    ;

/* --- Statements ---------------------------------------------------------- */

statement
    : labeled_statement    { $$ = $1; }
    | compound_statement   { $$ = $1; }
    | expression_statement { $$ = $1; }
    | selection_statement  { $$ = $1; }
    | iteration_statement  { $$ = $1; }
    | jump_statement       { $$ = $1; }
    ;

labeled_statement
    : any_ident ':' statement               { $$ = CSym.N { v: 1 }; }
    | CASE constant_expression ':' statement { $$ = CSym.N { v: 1 }; }
    | DEFAULT ':' statement                 { $$ = CSym.N { v: 1 }; }
    ;

compound_statement
    : '{' '}'                                                { $$ = CSym.N { v: 0 }; }
    | '{' { c_push_scope(ctx); } block_item_list '}'            { c_pop_scope(ctx); $$ = $3; }
    ;

block_item_list
    : block_item                 { $$ = CSym.N { v: 1 }; }
    | block_item_list block_item { $$ = CSym.N { v: $1.v + 1 }; }
    ;

block_item
    : declaration { $$ = $1; }
    | statement   { $$ = $1; }
    ;

expression_statement
    : ';'            { $$ = CSym.N { v: 0 }; }
    | expression ';' { $$ = CSym.N { v: 1 }; }
    ;

selection_statement
    : IF '(' expression ')' statement %prec LOWER_THAN_ELSE { $$ = CSym.N { v: 1 }; }
    | IF '(' expression ')' statement ELSE statement        { $$ = CSym.N { v: 1 }; }
    | SWITCH '(' expression ')' statement                   { $$ = CSym.N { v: 1 }; }
    ;

iteration_statement
    : WHILE '(' expression ')' statement
        { $$ = CSym.N { v: 1 }; }
    | DO statement WHILE '(' expression ')' ';'
        { $$ = CSym.N { v: 1 }; }
    | FOR '(' expression_statement expression_statement ')' statement
        { $$ = CSym.N { v: 1 }; }
    | FOR '(' expression_statement expression_statement expression ')' statement
        { $$ = CSym.N { v: 1 }; }
    | FOR '(' declaration expression_statement ')' statement
        { $$ = CSym.N { v: 1 }; }
    | FOR '(' declaration expression_statement expression ')' statement
        { $$ = CSym.N { v: 1 }; }
    ;

jump_statement
    : GOTO any_ident ';'  { $$ = CSym.N { v: 1 }; }
    | CONTINUE ';'        { $$ = CSym.N { v: 1 }; }
    | BREAK ';'           { $$ = CSym.N { v: 1 }; }
    | RETURN ';'          { $$ = CSym.N { v: 1 }; }
    | RETURN expression ';' { $$ = CSym.N { v: 1 }; }
    ;

function_definition
    : decl_specs_untyped declarator declaration_list compound_statement
        { ctx.cur_typedef = false; ctx.items.push(CItem.FuncDef { name_off: $2.off, name_len: $2.len }); $$ = CSym.N { v: 1 }; }
    | decl_specs_untyped declarator compound_statement
        { ctx.cur_typedef = false; ctx.items.push(CItem.FuncDef { name_off: $2.off, name_len: $2.len }); $$ = CSym.N { v: 1 }; }
    | decl_specs_typed redecl_declarator declaration_list compound_statement
        { ctx.cur_typedef = false; ctx.items.push(CItem.FuncDef { name_off: $2.off, name_len: $2.len }); $$ = CSym.N { v: 1 }; }
    | decl_specs_typed redecl_declarator compound_statement
        { ctx.cur_typedef = false; ctx.items.push(CItem.FuncDef { name_off: $2.off, name_len: $2.len }); $$ = CSym.N { v: 1 }; }
    | declarator declaration_list compound_statement
        { ctx.cur_typedef = false; ctx.items.push(CItem.FuncDef { name_off: $1.off, name_len: $1.len }); $$ = CSym.N { v: 1 }; }
    | declarator compound_statement
        { ctx.cur_typedef = false; ctx.items.push(CItem.FuncDef { name_off: $1.off, name_len: $1.len }); $$ = CSym.N { v: 1 }; }
    ;

declaration_list
    : declaration                  { $$ = CSym.N { v: 1 }; }
    | declaration_list declaration { $$ = CSym.N { v: $1.v + 1 }; }
    ;

%%

fn is_alpha(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '$';
}

fn is_digit(c: u8) -> bool {
    return c >= '0' && c <= '9';
}

fn is_alnum(c: u8) -> bool {
    return is_alpha(c) || is_digit(c);
}

struct CLexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[>..],
}

fn lex_err(l: CLexer&, msg: const u8[:]) -> i32, CSym {
    l.had_err = true;
    l.err_msg = str(msg);
    return '?', CSym.Empty;
}

fn skip_ws_and_comments(src: const u8[:], cls: const u8[:], start: u32) -> u32, bool {
    let n = src.len as! u32;
    var pos = start;
    while pos < n {
        pos = c_skip_ws(cls, pos);
        if pos >= n { break; }
        // Line comment `// ...`
        if src[pos] == '/' && pos + 1 < n && src[pos + 1] == '/' {
            pos += 2;
            while pos < n && src[pos] != '\n' { pos += 1; }
            continue;
        }
        // Block comment `/* ... */`
        if src[pos] == '/' && pos + 1 < n && src[pos + 1] == '*' {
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
            if !closed { return pos, false; }
            continue;
        }
        // Preprocessor line directives `# ...` (if unstripped `# line` markers remain)
        if src[pos] == '#' {
            while pos < n && src[pos] != '\n' {
                if src[pos] == '\\' && pos + 1 < n {
                    pos += 2;
                    continue;
                }
                pos += 1;
            }
            continue;
        }
        break;
    }
    return pos, true;
}

// Skip balanced `(...)` after `__attribute__` or `__asm__`.
fn skip_balanced_parens(src: const u8[:], cls: const u8[:], start: u32) -> u32, bool {
    let n = src.len as! u32;
    let p0, ok0 = skip_ws_and_comments(src, cls, start);
    if !ok0 { return p0, false; }
    if p0 >= n || src[p0] != '(' { return p0, true; }
    var pos = p0 + 1;
    var depth: i32 = 1;
    while pos < n && depth > 0 {
        let c = src[pos];
        if c == '(' { depth += 1; pos += 1; }
        else if c == ')' { depth -= 1; pos += 1; }
        else if c == '"' || c == '\'' {
            let q = c;
            pos += 1;
            while pos < n && src[pos] != q {
                if src[pos] == '\\' && pos + 1 < n { pos += 2; }
                else { pos += 1; }
            }
            if pos < n { pos += 1; }
        } else {
            pos += 1;
        }
    }
    return pos, depth == 0;
}

fn scan_quoted(l: CLexer&, quote: u8) -> u32, bool {
    let src = l.src;
    let n = src.len as! u32;
    var pos = l.pos + 1;
    while pos < n {
        let c = src[pos];
        if c == quote { return pos + 1, true; }
        if c == '\n' { return pos, false; }
        if c == '\\' {
            pos += 1;
            if pos >= n { return pos, false; }
            pos += 1;
        } else {
            pos += 1;
        }
    }
    return pos, false;
}

fn lex(l: CLexer&, ctx: CDoc&) -> i32, CSym {
    let src = l.src;
    let cls = l.cls;
    let n = src.len as! u32;
    var pos = l.pos;

    loop {
        let p, ok = skip_ws_and_comments(src, cls, pos);
        if !ok {
            l.pos = p;
            return lex_err(l, "unterminated block comment");
        }
        pos = p;
        l.pos = pos;
        if pos >= n { return 0, CSym.Empty; }

        let c = src[pos];

        // Prefixed string / char literals: L"...", u"...", U"...", u8"...", L'...', u'...', U'...'
        if (c == 'L' || c == 'u' || c == 'U') && pos + 1 < n && (src[pos + 1] == '"' || src[pos + 1] == '\'') {
            let q = src[pos + 1];
            l.pos = pos + 1;
            let end, qok = scan_quoted(l, q);
            if !qok { l.pos = end; return lex_err(l, "unterminated literal"); }
            l.pos = end;
            return if q == '"' { STRING_LIT } else { CONSTANT }, CSym.Empty;
        }
        if c == 'u' && pos + 2 < n && src[pos + 1] == '8' && (src[pos + 2] == '"' || src[pos + 2] == '\'') {
            let q = src[pos + 2];
            l.pos = pos + 2;
            let end, qok = scan_quoted(l, q);
            if !qok { l.pos = end; return lex_err(l, "unterminated u8 literal"); }
            l.pos = end;
            return if q == '"' { STRING_LIT } else { CONSTANT }, CSym.Empty;
        }

        // Identifiers, keywords, and glibc header extensions
        if is_alpha(c) {
            let end = c_skip_ident(cls, pos + 1);
            let w = src[pos..end];
            // GNU C extensions used in preprocessed glibc headers
            if w == "__extension__" {
                pos = end;
                continue;
            }
            if w == "__attribute__" || w == "__attribute" {
                let p2, aok = skip_balanced_parens(src, cls, end);
                if !aok { l.pos = p2; return lex_err(l, "unterminated __attribute__"); }
                pos = p2;
                continue;
            }
            if w == "__asm__" || w == "__asm" || w == "asm" {
                let p2, aok = skip_balanced_parens(src, cls, end);
                if !aok { l.pos = p2; return lex_err(l, "unterminated __asm__"); }
                pos = p2;
                continue;
            }
            l.pos = end;

            if w == "auto" { return AUTO, CSym.Empty; }
            if w == "break" { return BREAK, CSym.Empty; }
            if w == "case" { return CASE, CSym.Empty; }
            if w == "char" { return CHAR, CSym.Empty; }
            if w == "const" || w == "__const" || w == "__const__" { return CONST, CSym.Empty; }
            if w == "continue" { return CONTINUE, CSym.Empty; }
            if w == "default" { return DEFAULT, CSym.Empty; }
            if w == "do" { return DO, CSym.Empty; }
            if w == "double" { return DOUBLE, CSym.Empty; }
            if w == "else" { return ELSE, CSym.Empty; }
            if w == "enum" { return ENUM, CSym.Empty; }
            if w == "extern" { return EXTERN, CSym.Empty; }
            if w == "float" || w == "__float128" || w == "_Float32" || w == "_Float64" || w == "_Float128" || w == "_Float32x" || w == "_Float64x" { return FLOAT, CSym.Empty; }
            if w == "for" { return FOR, CSym.Empty; }
            if w == "goto" { return GOTO, CSym.Empty; }
            if w == "if" { return IF, CSym.Empty; }
            if w == "inline" || w == "__inline" || w == "__inline__" { return INLINE, CSym.Empty; }
            if w == "int" || w == "__int128" || w == "__int128_t" || w == "__uint128_t" { return INT, CSym.Empty; }
            if w == "long" { return LONG, CSym.Empty; }
            if w == "register" { return REGISTER, CSym.Empty; }
            if w == "restrict" || w == "__restrict" || w == "__restrict__" { return RESTRICT, CSym.Empty; }
            if w == "return" { return RETURN, CSym.Empty; }
            if w == "short" { return SHORT, CSym.Empty; }
            if w == "signed" || w == "__signed" || w == "__signed__" { return SIGNED, CSym.Empty; }
            if w == "sizeof" { return SIZEOF, CSym.Empty; }
            if w == "static" { return STATIC, CSym.Empty; }
            if w == "struct" { return STRUCT, CSym.Empty; }
            if w == "switch" { return SWITCH, CSym.Empty; }
            if w == "typedef" { return TYPEDEF, CSym.Empty; }
            if w == "union" { return UNION, CSym.Empty; }
            if w == "unsigned" { return UNSIGNED, CSym.Empty; }
            if w == "void" { return VOID, CSym.Empty; }
            if w == "volatile" || w == "__volatile" || w == "__volatile__" { return VOLATILE, CSym.Empty; }
            if w == "while" { return WHILE, CSym.Empty; }
            if w == "_Alignas" { return ALIGNAS, CSym.Empty; }
            if w == "_Alignof" || w == "__alignof__" || w == "__alignof" { return ALIGNOF, CSym.Empty; }
            if w == "_Atomic" {
                let p2, _ = skip_ws_and_comments(src, cls, end);
                if p2 < n && src[p2] == '(' { return ATOMIC_SPEC, CSym.Empty; }
                return ATOMIC, CSym.Empty;
            }
            if w == "_Bool" { return BOOL, CSym.Empty; }
            if w == "_Complex" || w == "__complex__" { return COMPLEX, CSym.Empty; }
            if w == "_Generic" { return GENERIC, CSym.Empty; }
            if w == "_Imaginary" { return IMAGINARY, CSym.Empty; }
            if w == "_Noreturn" { return NORETURN, CSym.Empty; }
            if w == "_Static_assert" { return STATIC_ASSERT, CSym.Empty; }
            if w == "_Thread_local" || w == "__thread" { return THREAD_LOCAL, CSym.Empty; }
            if w == "__builtin_va_arg" { return BUILTIN_VA_ARG, CSym.Empty; }
            if w == "__builtin_va_list" { return TYPE_NAME, CSym.Span { off: pos as! i32, len: (end - pos) as! i32 }; }

            if c_lookup_typedef(ctx, src, w) {
                return TYPE_NAME, CSym.Span { off: pos as! i32, len: (end - pos) as! i32 };
            }
            return IDENT, CSym.Span { off: pos as! i32, len: (end - pos) as! i32 };
        }

        // String and character literals
        if c == '"' {
            let end, qok = scan_quoted(l, '"');
            if !qok { l.pos = end; return lex_err(l, "unterminated string literal"); }
            l.pos = end;
            return STRING_LIT, CSym.Empty;
        }
        if c == '\'' {
            let end, qok = scan_quoted(l, '\'');
            if !qok { l.pos = end; return lex_err(l, "unterminated character constant"); }
            l.pos = end;
            return CONSTANT, CSym.Empty;
        }

        // Numeric constants (int, hex, octal, float, hex float, suffixes)
        if is_digit(c) || (c == '.' && pos + 1 < n && is_digit(src[pos + 1])) {
            var end = pos;
            while end < n {
                let ch = src[end];
                if (ch == 'e' || ch == 'E' || ch == 'p' || ch == 'P') && end + 1 < n && (src[end + 1] == '+' || src[end + 1] == '-') {
                    end += 2;
                    continue;
                }
                if is_alnum(ch) || ch == '.' {
                    end += 1;
                } else {
                    break;
                }
            }
            l.pos = end;
            return CONSTANT, CSym.Empty;
        }

        // Multi-char operators
        if c == '.' {
            if pos + 2 < n && src[pos + 1] == '.' && src[pos + 2] == '.' { l.pos = pos + 3; return ELLIPSIS, CSym.Empty; }
            l.pos = pos + 1; return '.', CSym.Empty;
        }
        if c == '-' {
            if pos + 1 < n && src[pos + 1] == '>' { l.pos = pos + 2; return PTR_OP, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '-' { l.pos = pos + 2; return DEC_OP, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return SUB_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '-', CSym.Empty;
        }
        if c == '+' {
            if pos + 1 < n && src[pos + 1] == '+' { l.pos = pos + 2; return INC_OP, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return ADD_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '+', CSym.Empty;
        }
        if c == '<' {
            if pos + 2 < n && src[pos + 1] == '<' && src[pos + 2] == '=' { l.pos = pos + 3; return LEFT_ASSIGN, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '<' { l.pos = pos + 2; return LEFT_OP, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return LE_OP, CSym.Empty; }
            l.pos = pos + 1; return '<', CSym.Empty;
        }
        if c == '>' {
            if pos + 2 < n && src[pos + 1] == '>' && src[pos + 2] == '=' { l.pos = pos + 3; return RIGHT_ASSIGN, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '>' { l.pos = pos + 2; return RIGHT_OP, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return GE_OP, CSym.Empty; }
            l.pos = pos + 1; return '>', CSym.Empty;
        }
        if c == '=' {
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return EQ_OP, CSym.Empty; }
            l.pos = pos + 1; return '=', CSym.Empty;
        }
        if c == '!' {
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return NE_OP, CSym.Empty; }
            l.pos = pos + 1; return '!', CSym.Empty;
        }
        if c == '&' {
            if pos + 1 < n && src[pos + 1] == '&' { l.pos = pos + 2; return AND_OP, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return AND_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '&', CSym.Empty;
        }
        if c == '|' {
            if pos + 1 < n && src[pos + 1] == '|' { l.pos = pos + 2; return OR_OP, CSym.Empty; }
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return OR_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '|', CSym.Empty;
        }
        if c == '*' {
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return MUL_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '*', CSym.Empty;
        }
        if c == '/' {
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return DIV_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '/', CSym.Empty;
        }
        if c == '%' {
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return MOD_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '%', CSym.Empty;
        }
        if c == '^' {
            if pos + 1 < n && src[pos + 1] == '=' { l.pos = pos + 2; return XOR_ASSIGN, CSym.Empty; }
            l.pos = pos + 1; return '^', CSym.Empty;
        }

        if c == ';' || c == '{' || c == '}' || c == ',' || c == ':' || c == '(' || c == ')'
           || c == '[' || c == ']' || c == '~' || c == '?' {
            l.pos = pos + 1;
            return c, CSym.Empty;
        }

        return lex_err(l, "unexpected character");
    }
}

fn error(l: CLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg = str(msg);
}

fn parse_c(src: const u8[:], doc: CDoc&) -> bool, u8[>..] {
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    c_scan_build_par(src, cls);
    c_reset(doc);
    var l = CLexer {
        src:     src,
        cls:     cls,
        pos:     0,
        had_err: false,
        err_msg: "",
    };
    let rc = c_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    return true, str("");
}

