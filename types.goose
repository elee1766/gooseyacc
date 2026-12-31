// Core data types, enums, string/bitset pools, and grammar model for gooseyacc.
import std;
import os;

let ACTSIZE = 240000;
let NSTATES = 16000;

let PRIVATE = 0xE000; // 57344
let NTBASE = 4096;    // octal 010000
let ERRCODE = 8190;
let ACCEPTCODE = 8191;
let YYLEXUNK = 3;
let TOKSTART = 4;

let YYFLAG = -32768;
let NOMORE = -32768;

enum Assoc {
    None,
    Left,
    Right,
    NonAssoc,
}

enum StateKind {
    Done,
    MustDo,
    MustLookahead,
}

enum GramTok {
    Eof,
    Ident,
    IdentColon,
    Mark,
    Term,
    Left,
    Right,
    NonAssoc,
    Prec,
    LCurly,
    Number,
    Start,
    TypeDef,
    TypeName,
    Union,
    Error,
    Init,
    Scan,
    LexCtx,
    Char { c: u8 },
}

// --- String pool ------------------------------------------------------------

struct StrSpan {
    off: i32,
    len: i32,
}

root struct StrPool {
    bytes: u8[>..] = [],
}

fn add(p: StrPool&, s: const u8[:]) -> StrSpan {
    let off = p.bytes.len as! i32;
    p.bytes.append(s);
    return StrSpan { off: off, len: s.len as! i32 };
}

fn get(p: StrPool&, sp: StrSpan) -> const u8[:] {
    return p.bytes[sp.off..sp.off + sp.len];
}

fn eq(p: StrPool&, sp: StrSpan, s: const u8[:]) -> bool {
    return p.bytes[sp.off..sp.off + sp.len] == s;
}

// --- Flat bitset pool -------------------------------------------------------

root struct BitSets {
    words:  u32[>..] = [],
    stride: i32      = 0,
}

fn alloc(bs: BitSets&) -> i32 {
    let off = bs.words.len as! i32;
    for i in bs.stride {
        bs.words.push(0);
    }
    return off;
}

fn clear(bs: BitSets&, off: i32) {
    for i in bs.stride {
        bs.words[off + i] = 0;
    }
}

fn copy_set(bs: BitSets&, dst: i32, src: i32) {
    for i in bs.stride {
        bs.words[dst + i] = bs.words[src + i];
    }
}

fn has(bs: BitSets&, off: i32, bit: i32) -> bool {
    let w = bit >> 5;
    let b = (bit & 31) as! u32;
    return (bs.words[off + w] & ((1 as u32) << b)) != 0;
}

fn set(bs: BitSets&, off: i32, bit: i32) {
    let w = bit >> 5;
    let b = (bit & 31) as! u32;
    bs.words[off + w] |= (1 as u32) << b;
}

fn union_into(bs: BitSets&, dst: i32, src: i32) -> bool {
    var changed = false;
    for i in bs.stride {
        let old = bs.words[dst + i];
        let nw = old | bs.words[src + i];
        if nw != old {
            bs.words[dst + i] = nw;
            changed = true;
        }
    }
    return changed;
}

// --- CLI configuration and output buffers -----------------------------------

root struct Config {
    out_path:    u8[>..] = [],
    v_path:      u8[>..] = [],
    prefix:      u8[>..] = [],
    infile:      u8[>..] = [],
    cmdline:     u8[>..] = [],
    no_lines:    bool    = false,
    has_v:       bool    = true,
    emit_pull:   bool    = false,
    fixed_stack: bool    = false,
}

fn emit_prefix(cfg: Config&, dst: u8[>..]&) {
    dst.append(cfg.prefix);
}

fn emit_pascal_prefix(cfg: Config&, dst: u8[>..]&) {
    if cfg.prefix.len == 0 {
        dst.append("Yy");
        return;
    }
    let c0 = cfg.prefix[0];
    dst.push(if c0 >= 'a' && c0 <= 'z' { c0 - 'a' + 'A' } else { c0 });
    if cfg.prefix.len > 1 {
        dst.append(cfg.prefix[1..]);
    }
}

fn emit_upper_prefix(cfg: Config&, dst: u8[>..]&) {
    for c in cfg.prefix {
        dst.push(if c >= 'a' && c <= 'z' { c - 'a' + 'A' } else { c });
    }
}

fn emit_sym_type(cfg: Config&, dst: u8[>..]&) {
    cfg.emit_pascal_prefix(dst);
    dst.append("Sym");
}

fn emit_tok_type(cfg: Config&, dst: u8[>..]&) {
    cfg.emit_pascal_prefix(dst);
    dst.append("Tok");
}

root struct Outputs {
    out:       u8[>..] = [],
    actions:   u8[>..] = [],
    init_code: u8[>..] = [],
    report:    u8[>..] = [],
}

// --- Grammar model ----------------------------------------------------------

struct Token {
    name:    StrSpan,
    noconst: bool,
    value:   i32,
    prec:    i32   = 0,
    assoc:   Assoc = Assoc.None,
    type_id: i32   = 0,
}

struct Nonterm {
    name:    StrSpan,
    type_id: i32 = 0,
}

struct Prod {
    off:        i32,
    len:        i32,
    lhs:        i32,
    prec:       i32   = 0,
    assoc:      Assoc = Assoc.None,
    has_action: bool  = false,
    act_id:     i32   = 0,
    reduced:    bool  = false,
    line:       i32   = 0,
}

struct ErrorDecl {
    line:    i32,
    tok_off: i32,
    tok_len: i32,
    msg:     StrSpan,
}

struct ScanRange {
    lo: u8,
    hi: u8,
}

struct ScanClass {
    name: StrSpan,
    off:  i32,
    len:  i32,
    bit:  u8,
}

root struct Grammar {
    // 1-indexed (index 0 unused) to match Yacc internal numbering
    tokens: Token[>..]   = [],
    types:  StrSpan[>..] = [],
    // 0-indexed (nonterms[0] is $accept)
    nonterms: Nonterm[>..] = [],
    // Ordered list of %union variants with `{ ... }` payloads
    payload_variants: StrSpan[>..] = [],
    // Non-reference %union variants emitted into the flat `<Prefix>Tok` enum when `%union` holds references
    tok_variants:  StrSpan[>..] = [],
    tok_bodies:    StrSpan[>..] = [],
    has_ref_union: bool         = false,
    lex_takes_ctx: bool         = false,
    // Flat production symbol storage: each prod is [lhs, rhs1, ..., rhsk, -prod_id]
    prod_syms:  i32[>..]     = [],
    prods:      Prod[>..]    = [],
    act_bodies: StrSpan[>..] = [],
    // Custom %error declarations
    err_toks:  StrSpan[>..]   = [],
    err_decls: ErrorDecl[>..] = [],
    // %scan SIMD byte-class declarations
    scan_ranges:  ScanRange[>..] = [],
    scan_classes: ScanClass[>..] = [],

    start_sym:     i32  = 0,
    extval:        i32  = 0,
    union_emitted: bool = false,
    fatal_errors:  bool = true,
    nerrors:       i32  = 0,
}

fn init_grammar(g: Grammar&) {
    g.tokens.push(Token { name: StrSpan { off: 0, len: 0 }, noconst: true, value: 0 });
    g.types.push(StrSpan { off: 0, len: 0 });
    g.prods.push(Prod { off: 0, len: 0, lhs: 0 });
}

fn ntokens(g: Grammar&) -> i32 { (g.tokens.len as! i32) - 1 }
fn nnonter(g: Grammar&) -> i32 { (g.nonterms.len as! i32) - 1 }
fn ntypes(g: Grammar&) -> i32 { (g.types.len as! i32) - 1 }
fn nprod(g: Grammar&) -> i32 { g.prods.len as! i32 }

fn prod_sym(g: Grammar&, prod_id: i32, idx: i32) -> i32 {
    return g.prod_syms[g.prods[prod_id].off + idx];
}

fn sym_name(g: Grammar&, pool: StrPool&, sym: i32) -> const u8[:] {
    if sym >= NTBASE {
        return pool.get(g.nonterms[sym - NTBASE].name);
    }
    return pool.get(g.tokens[sym].name);
}

fn is_payload_variant(g: Grammar&, pool: StrPool&, name: const u8[:]) -> bool {
    for pv in g.payload_variants {
        if pool.eq(pv, name) {
            return true;
        }
    }
    return false;
}

fn add_payload_variant(g: Grammar&, pool: StrPool&, name: const u8[:]) {
    if !g.is_payload_variant(pool, name) {
        g.payload_variants.push(pool.add(name));
    }
}

fn report_error(g: Grammar&, cfg: Config&, line: i32, msg: const u8[:]) {
    g.nerrors += 1;
    var err: u8[>..] = [];
    format(err, msg, ": ", cfg.infile, ":", line, "\n");
    write_stderr(err);
    if g.fatal_errors {
        exit(1);
    }
}

// --- Character & formatting utilities ---------------------------------------

fn is_digit(c: i32) -> bool { c >= '0' && c <= '9' }

fn is_word(c: i32) -> bool {
    c >= 0xA0 || c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

fn fill_i32(v: i32[:], n: i32, val: i32) {
    for i in n {
        v[i] = val;
    }
}

fn write_escaped_str(dst: u8[>..]&, s: const u8[:]) {
    dst.push('"');
    for c in s {
        match c {
            '"' => dst.append("\\\""),
            '\\' => dst.append("\\\\"),
            '\n' => dst.append("\\n"),
            '\r' => dst.append("\\r"),
            '\t' => dst.append("\\t"),
            _ => dst.push(c),
        }
    }
    dst.push('"');
}

fn append_escaped_quotes(dst: u8[>..]&, s: const u8[:]) {
    for c in s {
        if c == '"' {
            dst.push('\\');
        }
        dst.push(c);
    }
}
