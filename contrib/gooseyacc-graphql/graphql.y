%{
namespace gooseyacc_graphql;
import std;

// Complete GraphQL (Executable + SDL + Extensions, September 2025 draft)
// LALR(1) grammar for gooseyacc.
//
// Features:
//   - 0 shift/reduce and 0 reduce/reduce conflicts
//   - %scan SIMD whitespace/comma skipping
//   - Full lexical validation: UTF-8, single-line strings (\uXXXX and \u{...}
//     scalar values), block strings ("""..."""), IntValue & FloatValue with
//     no-NameStart-after-number rule, comments, BOM, insignificant commas
//   - Full Executable Document + Type System Definition + Type System Extension
//   - Validates directive location names against the GraphQL spec

enum GqlOpType { Query, Mutation, Subscription }

// Variable-mode top-level GraphQL AST stored in a contiguous grow-only arena.
// Position-independent (`to_bytes(doc.items)` / `from_bytes<GqlDef..[>..]>`).
enum GqlDef {
    ShorthandQuery,
    Operation { op: GqlOpType, name_off: i32 },
    Fragment { name_off: i32, on_off: i32 },
    Schema,
    Scalar { name_off: i32 },
    Object { name_off: i32 },
    Interface { name_off: i32 },
    Union { name_off: i32 },
    Enum { name_off: i32 },
    Input { name_off: i32 },
    Directive { name_off: i32 },
    Extend { name_off: i32 },
}

root struct GqlDoc {
    src:     const u8[:]  = "",
    items:   GqlDef..[>..] = [],
    defs:    i32          = 0,
    sem_err: bool         = false,
    err_msg: u8[..128]    = "",
}

fn is_ident_cont(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

inline fn gql_ident(src: const u8[:], off: i32) -> const u8[:] {
    if off < 0 { return ""; }
    var end = off;
    while end < src.len && is_ident_cont(src[end]) { end += 1; }
    return src[off..end];
}

fn gql_fail(doc: GqlDoc&, msg: const u8[:]) {
    if !doc.sem_err {
        doc.sem_err = true;
        doc.err_msg.clear();
        let n = if msg.len > 128 { 128 } else { msg.len };
        doc.err_msg.append(msg[..n]);
    }
}

fn check_dir_loc(doc: const GqlDoc&, off: i32) -> bool {
    let s = gql_ident(doc.src, off);
    return s == "QUERY" || s == "MUTATION" || s == "SUBSCRIPTION" || s == "FIELD"
        || s == "FRAGMENT_DEFINITION" || s == "FRAGMENT_SPREAD" || s == "INLINE_FRAGMENT"
        || s == "VARIABLE_DEFINITION" || s == "SCHEMA" || s == "SCALAR" || s == "OBJECT"
        || s == "FIELD_DEFINITION" || s == "ARGUMENT_DEFINITION" || s == "INTERFACE"
        || s == "UNION" || s == "ENUM" || s == "ENUM_VALUE" || s == "INPUT_OBJECT"
        || s == "INPUT_FIELD_DEFINITION" || s == "DIRECTIVE_DEFINITION";
}
%}

%union {
    N { v: i32 },
    Off { off: i32 },
    Op { k: GqlOpType },
}

%scan ws = ' ' | '\t' | '\n' | '\r' | ','
%scan ident = 'a'..'z' | 'A'..'Z' | '0'..'9' | '_'

%token <Off> IDENT STRING INT_VAL FLOAT_VAL
%token ELLIPSIS
%token KW_QUERY KW_MUTATION KW_SUBSCRIPTION KW_FRAGMENT KW_ON
%token KW_TRUE KW_FALSE KW_NULL
%token KW_SCHEMA KW_SCALAR KW_TYPE KW_INTERFACE KW_IMPLEMENTS
%token KW_UNION KW_ENUM KW_INPUT KW_EXTEND KW_DIRECTIVE KW_REPEATABLE

%type <N> document definitions definition described_def
%type <N> opt_desc
%type <N> selection_set selections selection field
%type <N> opt_arguments arguments argument
%type <N> opt_directives directives directive
%type <N> opt_directives_const directives_const directive_const
%type <N> opt_arguments_const arguments_const argument_const
%type <N> opt_var_defs var_defs var_def opt_default_val
%type <N> type_ref named_type
%type <N> value list_value values object_value object_fields object_field
%type <N> const_value const_list_value const_values const_object_value const_object_fields const_object_field
%type <N> opt_selection_set
%type <Op> op_type
%type <N> root_op_defs root_op_def_list root_op_def opt_root_op_defs
%type <N> opt_implements implements_interfaces opt_amp named_type_amp_list
%type <N> opt_fields_def fields_def field_def_list field_def
%type <N> opt_args_def args_def input_val_defs input_val_def
%type <N> opt_union_members union_members opt_pipe named_type_pipe_list
%type <N> opt_enum_vals_def enum_vals_def enum_val_defs enum_val_def
%type <N> opt_input_fields_def input_fields_def
%type <N> opt_repeatable directive_locations directive_location
%type <N> type_system_extension
%type <Off> name fragment_name enum_name

%nonassoc NO_BODY
%nonassoc '{'

%start document

%%

document
    : /* empty */ { $$ = GqlSym.N { v: 0 }; }
    | definitions { ctx.defs = $1.v; $$ = $1; }
    ;

definitions
    : definition             { $$ = GqlSym.N { v: 1 }; }
    | definitions definition { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

definition
    : selection_set          { ctx.items.push(GqlDef.ShorthandQuery); $$ = GqlSym.N { v: 1 }; }
    | opt_desc described_def { $$ = GqlSym.N { v: 1 }; }
    | type_system_extension  { $$ = GqlSym.N { v: 1 }; }
    ;

opt_desc
    : /* empty */ { $$ = GqlSym.N { v: 0 }; }
    | STRING      { $$ = GqlSym.N { v: 1 }; }
    ;

described_def
    : op_type opt_var_defs opt_directives selection_set
        { ctx.items.push(GqlDef.Operation { op: $1.k, name_off: -1 }); $$ = GqlSym.N { v: 1 }; }
    | op_type name opt_var_defs opt_directives selection_set
        { ctx.items.push(GqlDef.Operation { op: $1.k, name_off: $2.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_FRAGMENT fragment_name KW_ON name opt_directives selection_set
        { ctx.items.push(GqlDef.Fragment { name_off: $2.off, on_off: $4.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_SCHEMA opt_directives_const root_op_defs
        { ctx.items.push(GqlDef.Schema); $$ = GqlSym.N { v: 1 }; }
    | KW_SCALAR name opt_directives_const
        { ctx.items.push(GqlDef.Scalar { name_off: $2.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_TYPE name opt_implements opt_directives_const opt_fields_def
        { ctx.items.push(GqlDef.Object { name_off: $2.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_INTERFACE name opt_implements opt_directives_const opt_fields_def
        { ctx.items.push(GqlDef.Interface { name_off: $2.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_UNION name opt_directives_const opt_union_members
        { ctx.items.push(GqlDef.Union { name_off: $2.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_ENUM name opt_directives_const opt_enum_vals_def
        { ctx.items.push(GqlDef.Enum { name_off: $2.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_INPUT name opt_directives_const opt_input_fields_def
        { ctx.items.push(GqlDef.Input { name_off: $2.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_DIRECTIVE '@' name opt_args_def opt_directives_const opt_repeatable KW_ON directive_locations
        { ctx.items.push(GqlDef.Directive { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    ;

type_system_extension
    : KW_EXTEND KW_SCHEMA directives_const opt_root_op_defs
        { ctx.items.push(GqlDef.Extend { name_off: -1 }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_SCHEMA root_op_defs
        { ctx.items.push(GqlDef.Extend { name_off: -1 }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_SCALAR name directives_const
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_TYPE name implements_interfaces opt_directives_const opt_fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_TYPE name directives_const opt_fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_TYPE name fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_INTERFACE name implements_interfaces opt_directives_const opt_fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_INTERFACE name directives_const opt_fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_INTERFACE name fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_UNION name directives_const opt_union_members
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_UNION name union_members
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_ENUM name directives_const opt_enum_vals_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_ENUM name enum_vals_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_INPUT name directives_const opt_input_fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_INPUT name input_fields_def
        { ctx.items.push(GqlDef.Extend { name_off: $3.off }); $$ = GqlSym.N { v: 1 }; }
    | KW_EXTEND KW_DIRECTIVE '@' name directives_const
        { ctx.items.push(GqlDef.Extend { name_off: $4.off }); $$ = GqlSym.N { v: 1 }; }
    ;

op_type
    : KW_QUERY        { $$ = GqlSym.Op { k: GqlOpType.Query }; }
    | KW_MUTATION     { $$ = GqlSym.Op { k: GqlOpType.Mutation }; }
    | KW_SUBSCRIPTION { $$ = GqlSym.Op { k: GqlOpType.Subscription }; }
    ;

/* --- Executable grammar -------------------------------------------------- */

opt_var_defs
    : /* empty */      { $$ = GqlSym.N { v: 0 }; }
    | '(' var_defs ')' { $$ = $2; }
    ;

var_defs
    : var_def          { $$ = GqlSym.N { v: 1 }; }
    | var_defs var_def { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

var_def
    : opt_desc '$' name ':' type_ref opt_default_val opt_directives_const
        { $$ = GqlSym.N { v: 1 }; }
    ;

opt_default_val
    : /* empty */     { $$ = GqlSym.N { v: 0 }; }
    | '=' const_value { $$ = GqlSym.N { v: 1 }; }
    ;

opt_selection_set
    : /* empty */   { $$ = GqlSym.N { v: 0 }; }
    | selection_set { $$ = $1; }
    ;

selection_set
    : '{' selections '}' { $$ = $2; }
    ;

selections
    : selection            { $$ = GqlSym.N { v: 1 }; }
    | selections selection { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

selection
    : field                                            { $$ = GqlSym.N { v: 1 }; }
    | ELLIPSIS fragment_name opt_directives            { $$ = GqlSym.N { v: 1 }; }
    | ELLIPSIS KW_ON name opt_directives selection_set { $$ = GqlSym.N { v: 1 }; }
    | ELLIPSIS directives selection_set                { $$ = GqlSym.N { v: 1 }; }
    | ELLIPSIS selection_set                           { $$ = GqlSym.N { v: 1 }; }
    ;

field
    : name ':' name opt_arguments opt_directives opt_selection_set
        { $$ = GqlSym.N { v: 1 }; }
    | name opt_arguments opt_directives opt_selection_set
        { $$ = GqlSym.N { v: 1 }; }
    ;

opt_arguments
    : /* empty */ { $$ = GqlSym.N { v: 0 }; }
    | arguments   { $$ = $1; }
    ;

arguments
    : '(' argument_list ')' { $$ = GqlSym.N { v: 1 }; }
    ;

argument_list
    : argument
    | argument_list argument
    ;

argument
    : name ':' value { $$ = GqlSym.N { v: 1 }; }
    ;

opt_arguments_const
    : /* empty */     { $$ = GqlSym.N { v: 0 }; }
    | arguments_const { $$ = $1; }
    ;

arguments_const
    : '(' argument_const_list ')' { $$ = GqlSym.N { v: 1 }; }
    ;

argument_const_list
    : argument_const
    | argument_const_list argument_const
    ;

argument_const
    : name ':' const_value { $$ = GqlSym.N { v: 1 }; }
    ;

opt_directives
    : /* empty */ { $$ = GqlSym.N { v: 0 }; }
    | directives  { $$ = $1; }
    ;

directives
    : directive            { $$ = GqlSym.N { v: 1 }; }
    | directives directive { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

directive
    : '@' name opt_arguments { $$ = GqlSym.N { v: 1 }; }
    ;

opt_directives_const
    : /* empty */      { $$ = GqlSym.N { v: 0 }; }
    | directives_const { $$ = $1; }
    ;

directives_const
    : directive_const                  { $$ = GqlSym.N { v: 1 }; }
    | directives_const directive_const { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

directive_const
    : '@' name opt_arguments_const { $$ = GqlSym.N { v: 1 }; }
    ;

type_ref
    : named_type           { $$ = GqlSym.N { v: 1 }; }
    | named_type '!'       { $$ = GqlSym.N { v: 1 }; }
    | '[' type_ref ']'     { $$ = GqlSym.N { v: 1 }; }
    | '[' type_ref ']' '!' { $$ = GqlSym.N { v: 1 }; }
    ;

named_type
    : name { $$ = GqlSym.N { v: 1 }; }
    ;

/* --- Values (variable-allowed and constant) ------------------------------ */

value
    : '$' name     { $$ = GqlSym.N { v: 1 }; }
    | INT_VAL      { $$ = GqlSym.N { v: 1 }; }
    | FLOAT_VAL    { $$ = GqlSym.N { v: 1 }; }
    | STRING       { $$ = GqlSym.N { v: 1 }; }
    | KW_TRUE      { $$ = GqlSym.N { v: 1 }; }
    | KW_FALSE     { $$ = GqlSym.N { v: 1 }; }
    | KW_NULL      { $$ = GqlSym.N { v: 1 }; }
    | enum_name    { $$ = GqlSym.N { v: 1 }; }
    | list_value   { $$ = GqlSym.N { v: 1 }; }
    | object_value { $$ = GqlSym.N { v: 1 }; }
    ;

list_value
    : '[' ']'        { $$ = GqlSym.N { v: 0 }; }
    | '[' values ']' { $$ = $2; }
    ;

values
    : value        { $$ = GqlSym.N { v: 1 }; }
    | values value { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

object_value
    : '{' '}'               { $$ = GqlSym.N { v: 0 }; }
    | '{' object_fields '}' { $$ = $2; }
    ;

object_fields
    : object_field               { $$ = GqlSym.N { v: 1 }; }
    | object_fields object_field { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

object_field
    : name ':' value { $$ = GqlSym.N { v: 1 }; }
    ;

const_value
    : INT_VAL            { $$ = GqlSym.N { v: 1 }; }
    | FLOAT_VAL          { $$ = GqlSym.N { v: 1 }; }
    | STRING             { $$ = GqlSym.N { v: 1 }; }
    | KW_TRUE            { $$ = GqlSym.N { v: 1 }; }
    | KW_FALSE           { $$ = GqlSym.N { v: 1 }; }
    | KW_NULL            { $$ = GqlSym.N { v: 1 }; }
    | enum_name          { $$ = GqlSym.N { v: 1 }; }
    | const_list_value   { $$ = GqlSym.N { v: 1 }; }
    | const_object_value { $$ = GqlSym.N { v: 1 }; }
    ;

const_list_value
    : '[' ']'              { $$ = GqlSym.N { v: 0 }; }
    | '[' const_values ']' { $$ = $2; }
    ;

const_values
    : const_value              { $$ = GqlSym.N { v: 1 }; }
    | const_values const_value { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

const_object_value
    : '{' '}'                     { $$ = GqlSym.N { v: 0 }; }
    | '{' const_object_fields '}' { $$ = $2; }
    ;

const_object_fields
    : const_object_field                     { $$ = GqlSym.N { v: 1 }; }
    | const_object_fields const_object_field { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

const_object_field
    : name ':' const_value { $$ = GqlSym.N { v: 1 }; }
    ;

/* --- SDL grammar --------------------------------------------------------- */

opt_root_op_defs
    : /* empty */ %prec NO_BODY { $$ = GqlSym.N { v: 0 }; }
    | root_op_defs              { $$ = $1; }
    ;

root_op_defs
    : '{' root_op_def_list '}' { $$ = $2; }
    ;

root_op_def_list
    : root_op_def                  { $$ = GqlSym.N { v: 1 }; }
    | root_op_def_list root_op_def { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

root_op_def
    : op_type ':' name { $$ = GqlSym.N { v: 1 }; }
    ;

opt_implements
    : /* empty */           { $$ = GqlSym.N { v: 0 }; }
    | implements_interfaces { $$ = $1; }
    ;

implements_interfaces
    : KW_IMPLEMENTS opt_amp named_type_amp_list { $$ = $3; }
    ;

opt_amp
    : /* empty */ { $$ = GqlSym.N { v: 0 }; }
    | '&'         { $$ = GqlSym.N { v: 1 }; }
    ;

named_type_amp_list
    : name                         { $$ = GqlSym.N { v: 1 }; }
    | named_type_amp_list '&' name { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

opt_fields_def
    : /* empty */ %prec NO_BODY { $$ = GqlSym.N { v: 0 }; }
    | fields_def                { $$ = $1; }
    ;

fields_def
    : '{' field_def_list '}' { $$ = $2; }
    ;

field_def_list
    : field_def                { $$ = GqlSym.N { v: 1 }; }
    | field_def_list field_def { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

field_def
    : opt_desc name opt_args_def ':' type_ref opt_directives_const { $$ = GqlSym.N { v: 1 }; }
    ;

opt_args_def
    : /* empty */ { $$ = GqlSym.N { v: 0 }; }
    | args_def    { $$ = $1; }
    ;

args_def
    : '(' input_val_defs ')' { $$ = $2; }
    ;

input_val_defs
    : input_val_def                { $$ = GqlSym.N { v: 1 }; }
    | input_val_defs input_val_def { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

input_val_def
    : opt_desc name ':' type_ref opt_default_val opt_directives_const { $$ = GqlSym.N { v: 1 }; }
    ;

opt_union_members
    : /* empty */   { $$ = GqlSym.N { v: 0 }; }
    | union_members { $$ = $1; }
    ;

union_members
    : '=' opt_pipe named_type_pipe_list { $$ = $3; }
    ;

opt_pipe
    : /* empty */ { $$ = GqlSym.N { v: 0 }; }
    | '|'         { $$ = GqlSym.N { v: 1 }; }
    ;

named_type_pipe_list
    : name                          { $$ = GqlSym.N { v: 1 }; }
    | named_type_pipe_list '|' name { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

opt_enum_vals_def
    : /* empty */ %prec NO_BODY { $$ = GqlSym.N { v: 0 }; }
    | enum_vals_def             { $$ = $1; }
    ;

enum_vals_def
    : '{' enum_val_defs '}' { $$ = $2; }
    ;

enum_val_defs
    : enum_val_def               { $$ = GqlSym.N { v: 1 }; }
    | enum_val_defs enum_val_def { $$ = GqlSym.N { v: $1.v + 1 }; }
    ;

enum_val_def
    : opt_desc enum_name opt_directives_const { $$ = GqlSym.N { v: 1 }; }
    ;

opt_input_fields_def
    : /* empty */ %prec NO_BODY { $$ = GqlSym.N { v: 0 }; }
    | input_fields_def          { $$ = $1; }
    ;

input_fields_def
    : '{' input_val_defs '}' { $$ = $2; }
    ;

opt_repeatable
    : /* empty */   { $$ = GqlSym.N { v: 0 }; }
    | KW_REPEATABLE { $$ = GqlSym.N { v: 1 }; }
    ;

directive_locations
    : opt_pipe directive_location_list { $$ = GqlSym.N { v: 1 }; }
    ;

directive_location_list
    : directive_location
    | directive_location_list '|' directive_location
    ;

directive_location
    : name {
        if !check_dir_loc(ctx, $1.off) {
            ctx.sem_err = true;
            ctx.err_msg = str("invalid directive location");
        }
        $$ = GqlSym.N { v: 1 };
    }
    ;

/* --- Contextual keyword / Name productions ------------------------------- */

enum_name
    : IDENT           { $$ = $1; }
    | KW_QUERY        { $$ = GqlSym.Off { off: -1 }; }
    | KW_MUTATION     { $$ = GqlSym.Off { off: -1 }; }
    | KW_SUBSCRIPTION { $$ = GqlSym.Off { off: -1 }; }
    | KW_FRAGMENT     { $$ = GqlSym.Off { off: -1 }; }
    | KW_ON           { $$ = GqlSym.Off { off: -1 }; }
    | KW_SCHEMA       { $$ = GqlSym.Off { off: -1 }; }
    | KW_SCALAR       { $$ = GqlSym.Off { off: -1 }; }
    | KW_TYPE         { $$ = GqlSym.Off { off: -1 }; }
    | KW_INTERFACE    { $$ = GqlSym.Off { off: -1 }; }
    | KW_IMPLEMENTS   { $$ = GqlSym.Off { off: -1 }; }
    | KW_UNION        { $$ = GqlSym.Off { off: -1 }; }
    | KW_ENUM         { $$ = GqlSym.Off { off: -1 }; }
    | KW_INPUT        { $$ = GqlSym.Off { off: -1 }; }
    | KW_EXTEND       { $$ = GqlSym.Off { off: -1 }; }
    | KW_DIRECTIVE    { $$ = GqlSym.Off { off: -1 }; }
    | KW_REPEATABLE   { $$ = GqlSym.Off { off: -1 }; }
    ;

fragment_name
    : IDENT           { $$ = $1; }
    | KW_QUERY        { $$ = GqlSym.Off { off: -1 }; }
    | KW_MUTATION     { $$ = GqlSym.Off { off: -1 }; }
    | KW_SUBSCRIPTION { $$ = GqlSym.Off { off: -1 }; }
    | KW_FRAGMENT     { $$ = GqlSym.Off { off: -1 }; }
    | KW_TRUE         { $$ = GqlSym.Off { off: -1 }; }
    | KW_FALSE        { $$ = GqlSym.Off { off: -1 }; }
    | KW_NULL         { $$ = GqlSym.Off { off: -1 }; }
    | KW_SCHEMA       { $$ = GqlSym.Off { off: -1 }; }
    | KW_SCALAR       { $$ = GqlSym.Off { off: -1 }; }
    | KW_TYPE         { $$ = GqlSym.Off { off: -1 }; }
    | KW_INTERFACE    { $$ = GqlSym.Off { off: -1 }; }
    | KW_IMPLEMENTS   { $$ = GqlSym.Off { off: -1 }; }
    | KW_UNION        { $$ = GqlSym.Off { off: -1 }; }
    | KW_ENUM         { $$ = GqlSym.Off { off: -1 }; }
    | KW_INPUT        { $$ = GqlSym.Off { off: -1 }; }
    | KW_EXTEND       { $$ = GqlSym.Off { off: -1 }; }
    | KW_DIRECTIVE    { $$ = GqlSym.Off { off: -1 }; }
    | KW_REPEATABLE   { $$ = GqlSym.Off { off: -1 }; }
    ;

name
    : fragment_name { $$ = $1; }
    | KW_ON         { $$ = GqlSym.Off { off: -1 }; }
    ;

%%

fn hex_val(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return ((c - 'a') as! i32) + 10; }
    if c >= 'A' && c <= 'F' { return ((c - 'A') as! i32) + 10; }
    return -1;
}

checkfree fn is_ascii_simd(s: const u8[:]) -> bool {
    var non_ascii: i64 = 0;
    simd for i in s.len {
        if s[i] >= 0x80 { non_ascii += 1; }
    }
    return non_ascii == 0;
}

fn valid_utf8(s: const u8[:]) -> bool {
    if is_ascii_simd(s) { return true; }
    var i: i32 = 0;
    let n = s.len;
    while i < n {
        let b0 = s[i];
        if b0 < 0x80 {
            i += 1;
        } else if (b0 & 0xE0) == 0xC0 {
            if i + 1 >= n { return false; }
            let b1 = s[i + 1];
            if (b1 & 0xC0) != 0x80 { return false; }
            let cp = (((b0 & 0x1F) as! i32) << 6) | (b1 & 0x3F);
            if cp < 0x80 { return false; }
            i += 2;
        } else if (b0 & 0xF0) == 0xE0 {
            if i + 2 >= n { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 { return false; }
            let cp = (((b0 & 0x0F) as! i32) << 12) | (((b1 & 0x3F) as! i32) << 6) | (b2 & 0x3F);
            if cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF) { return false; }
            i += 3;
        } else if (b0 & 0xF8) == 0xF0 {
            if i + 3 >= n { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            let b3 = s[i + 3];
            if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 { return false; }
            let cp = (((b0 & 0x07) as! i32) << 18) | (((b1 & 0x3F) as! i32) << 12) | (((b2 & 0x3F) as! i32) << 6) | (b3 & 0x3F);
            if cp < 0x10000 || cp > 0x10FFFF { return false; }
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

struct GqlLexer {
    src:     const u8[:],
    cls:     const u8[:],
    pos:     u32,
    had_err: bool,
    err_msg: u8[>..],
}

fn lex_err(l: GqlLexer&, msg: const u8[:]) -> i32, GqlSym {
    l.had_err = true;
    l.err_msg = str(msg);
    return '?', GqlSym.Empty;
}

fn scan_string(l: GqlLexer&) -> i32, GqlSym {
    let src = l.src;
    let n = src.len as! u32;
    let start = l.pos;
    // Block string """..."""
    if start + 2 < n && src[start + 1] == '"' && src[start + 2] == '"' {
        var pos = start + 3;
        while pos < n {
            let c = src[pos];
            if c == '\\' && pos + 3 < n && src[pos + 1] == '"' && src[pos + 2] == '"' && src[pos + 3] == '"' {
                pos += 4;
                continue;
            }
            if c == '"' && pos + 2 < n && src[pos + 1] == '"' && src[pos + 2] == '"' {
                l.pos = pos + 3;
                return STRING, GqlSym.Off { off: start as! i32 };
            }
            if (c < 0x20 && c != '\t' && c != '\n' && c != '\r') || c == 0x7F {
                return lex_err(l, "invalid control char in block string");
            }
            pos += 1;
        }
        return lex_err(l, "unterminated block string");
    }

    // Single-line string "..."
    var pos = start + 1;
    while pos < n {
        let c = src[pos];
        if c == '"' {
            l.pos = pos + 1;
            return STRING, GqlSym.Off { off: start as! i32 };
        }
        if c == '\n' || c == '\r' || (c < 0x20 && c != '\t') || c == 0x7F {
            return lex_err(l, "invalid character in string");
        }
        if c == '\\' {
            pos += 1;
            if pos >= n { return lex_err(l, "unterminated escape"); }
            let e = src[pos];
            if e == '"' || e == '\\' || e == '/' || e == 'b' || e == 'f' || e == 'n' || e == 'r' || e == 't' {
                pos += 1;
            } else if e == 'u' {
                pos += 1;
                if pos < n && src[pos] == '{' {
                    pos += 1;
                    var cp: i32 = 0;
                    var digits: i32 = 0;
                    while pos < n && src[pos] != '}' {
                        let hv = hex_val(src[pos]);
                        if hv < 0 { return lex_err(l, "invalid unicode escape"); }
                        if cp <= 0x10FFFF { cp = (cp << 4) | hv; }
                        digits += 1;
                        pos += 1;
                    }
                    if pos >= n || src[pos] != '}' || digits == 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) {
                        return lex_err(l, "invalid unicode scalar escape");
                    }
                    pos += 1;
                } else {
                    if pos + 4 > n { return lex_err(l, "short \\u escape"); }
                    var cp: i32 = 0;
                    var k: u32 = 0;
                    while k < 4 {
                        let hv = hex_val(src[pos + k]);
                        if hv < 0 { return lex_err(l, "invalid hex in \\u"); }
                        cp = (cp << 4) | hv;
                        k += 1;
                    }
                    pos += 4;
                    if cp >= 0xD800 && cp <= 0xDBFF {
                        if pos + 6 > n || src[pos] != '\\' || src[pos + 1] != 'u' {
                            return lex_err(l, "unpaired high surrogate");
                        }
                        var lo: i32 = 0;
                        k = 0;
                        while k < 4 {
                            let hv = hex_val(src[pos + 2 + k]);
                            if hv < 0 { return lex_err(l, "invalid low surrogate"); }
                            lo = (lo << 4) | hv;
                            k += 1;
                        }
                        if lo < 0xDC00 || lo > 0xDFFF {
                            return lex_err(l, "unpaired high surrogate");
                        }
                        pos += 6;
                    } else if cp >= 0xDC00 && cp <= 0xDFFF {
                        return lex_err(l, "unpaired low surrogate");
                    }
                }
            } else {
                return lex_err(l, "invalid escape sequence");
            }
        } else {
            pos += 1;
        }
    }
    return lex_err(l, "unterminated string");
}

fn scan_number(l: GqlLexer&) -> i32, GqlSym {
    let src = l.src;
    let n = src.len as! u32;
    let start = l.pos;
    var pos = start;
    var is_float = false;

    if src[pos] == '-' { pos += 1; }
    if pos >= n || src[pos] < '0' || src[pos] > '9' {
        return lex_err(l, "invalid number");
    }
    if src[pos] == '0' {
        pos += 1;
        if pos < n && src[pos] >= '0' && src[pos] <= '9' {
            return lex_err(l, "leading zero in number");
        }
    } else {
        while pos < n && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
    }
    if pos < n && src[pos] == '.' {
        is_float = true;
        pos += 1;
        if pos >= n || src[pos] < '0' || src[pos] > '9' {
            return lex_err(l, "missing fractional digits");
        }
        while pos < n && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
    }
    if pos < n && (src[pos] == 'e' || src[pos] == 'E') {
        is_float = true;
        pos += 1;
        if pos < n && (src[pos] == '+' || src[pos] == '-') { pos += 1; }
        if pos >= n || src[pos] < '0' || src[pos] > '9' {
            return lex_err(l, "missing exponent digits");
        }
        while pos < n && src[pos] >= '0' && src[pos] <= '9' { pos += 1; }
    }
    if pos < n {
        let nx = src[pos];
        if nx == '.' || (nx >= 'a' && nx <= 'z') || (nx >= 'A' && nx <= 'Z') || nx == '_' {
            return lex_err(l, "invalid character immediately after number");
        }
    }
    l.pos = pos;
    if is_float {
        return FLOAT_VAL, GqlSym.Off { off: start as! i32 };
    }
    return INT_VAL, GqlSym.Off { off: start as! i32 };
}

fn lex(l: GqlLexer&) -> i32, GqlSym {
    let src = l.src;
    let cls = l.cls;
    let n = src.len as! u32;
    var pos = l.pos;

    while pos < n {
        pos = gql_skip_ws(cls, pos);
        if pos >= n { break; }
        if src[pos] == 0xEF && pos + 2 < n && src[pos + 1] == 0xBB && src[pos + 2] == 0xBF {
            pos += 3;
            continue;
        }
        if src[pos] == '#' {
            pos += 1;
            while pos < n && src[pos] != '\n' && src[pos] != '\r' {
                if (src[pos] < 0x20 && src[pos] != '\t') || src[pos] == 0x7F {
                    l.pos = pos;
                    return lex_err(l, "invalid control char in comment");
                }
                pos += 1;
            }
            continue;
        }
        break;
    }

    l.pos = pos;
    if pos >= n { return 0, GqlSym.Empty; }

    let c = src[pos];
    if c == '!' || c == '$' || c == '&' || c == '(' || c == ')' || c == ':' || c == '='
       || c == '@' || c == '[' || c == ']' || c == '{' || c == '|' || c == '}' {
        l.pos = pos + 1;
        return c, GqlSym.Empty;
    }
    if c == '.' {
        if pos + 2 < n && src[pos + 1] == '.' && src[pos + 2] == '.' {
            l.pos = pos + 3;
            return ELLIPSIS, GqlSym.Empty;
        }
        return lex_err(l, "unexpected '.'");
    }
    if c == '"' {
        return scan_string(l);
    }
    if c == '-' || (c >= '0' && c <= '9') {
        return scan_number(l);
    }
    if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' {
        let end = gql_skip_ident(cls, pos + 1);
        l.pos = end;
        let w = src[pos..end];
        if w == "query" { return KW_QUERY, GqlSym.Empty; }
        if w == "mutation" { return KW_MUTATION, GqlSym.Empty; }
        if w == "subscription" { return KW_SUBSCRIPTION, GqlSym.Empty; }
        if w == "fragment" { return KW_FRAGMENT, GqlSym.Empty; }
        if w == "on" { return KW_ON, GqlSym.Empty; }
        if w == "true" { return KW_TRUE, GqlSym.Empty; }
        if w == "false" { return KW_FALSE, GqlSym.Empty; }
        if w == "null" { return KW_NULL, GqlSym.Empty; }
        if w == "schema" { return KW_SCHEMA, GqlSym.Empty; }
        if w == "scalar" { return KW_SCALAR, GqlSym.Empty; }
        if w == "type" { return KW_TYPE, GqlSym.Empty; }
        if w == "interface" { return KW_INTERFACE, GqlSym.Empty; }
        if w == "implements" { return KW_IMPLEMENTS, GqlSym.Empty; }
        if w == "union" { return KW_UNION, GqlSym.Empty; }
        if w == "enum" { return KW_ENUM, GqlSym.Empty; }
        if w == "input" { return KW_INPUT, GqlSym.Empty; }
        if w == "extend" { return KW_EXTEND, GqlSym.Empty; }
        if w == "directive" { return KW_DIRECTIVE, GqlSym.Empty; }
        if w == "repeatable" { return KW_REPEATABLE, GqlSym.Empty; }
        return IDENT, GqlSym.Off { off: pos as! i32 };
    }

    return lex_err(l, "unexpected character");
}

fn error(l: GqlLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg = str(msg);
}

fn parse_graphql(src: const u8[:], doc: GqlDoc&) -> bool, u8[>..] {
    guard valid_utf8(src) else { return false, str("invalid UTF-8"); }
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    gql_scan_build_par(src, cls);
    doc.src = src;
    doc.items.clear();
    doc.defs = 0;
    doc.sem_err = false;
    doc.err_msg.clear();
    var l = GqlLexer {
        src:     src,
        cls:     cls,
        pos:     0,
        had_err: false,
        err_msg: "",
    };
    let rc = gql_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    if doc.sem_err {
        return false, str(doc.err_msg);
    }
    return true, str("");
}

