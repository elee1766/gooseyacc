%{
namespace gooseyacc_toml;
import std;

// TOML v1.0.0 value & table tree with strict RFC/spec semantic tracking
// (explicit vs implicit vs dotted vs inline table immutability & duplicate-key checks).

enum ValKind {
    Table,
    Array,
    Str,
    Int,
    Float,
    Bool,
    DtOff,
    DtLoc,
    DateLoc,
    TimeLoc,
}

// Table provenance flags (TOML v1.0.0 §Table / §Inline Table / §Array of Tables)
enum TableKind {
    Implicit,  // auto-created parent from [a.b] -> can still be opened as [a]
    Explicit,  // defined via [a] -> cannot be reopened as [a]
    Dotted,    // created via dotted key a.b = 1 -> cannot be opened as [a]
    Inline,    // inline table { ... } -> immutable once closed
    ArrayElem, // element of [[a]]
}

enum ArrayKind {
    None,
    Static,
    ArrayOfTables,
}

struct StrSpan {
    off: i32 = 0,
    len: i32 = 0,
}

struct TblEntry {
    key:  StrSpan,
    val:  i32,
    next: i32 = -1,
}

struct ArrElem {
    val:  i32,
    next: i32 = -1,
}

struct TomlVal {
    kind:       ValKind   = ValKind.Table,
    tclass:     TableKind = TableKind.Implicit,
    akind:      ArrayKind = ArrayKind.None,
    defined_in: i32       = 0, // header epoch when dotted table was created
    str_val:    StrSpan   = StrSpan { .. },
    head:       i32       = -1,
    tail:       i32       = -1,
}

root struct TomlDoc {
    pool:      u8[>..]      = [],
    vals:      TomlVal[>..] = [],
    entries:   TblEntry[>..] = [],
    elems:     ArrElem[>..] = [],
    path_keys: StrSpan[>..] = [],
    cur_table: i32          = 0,
    epoch:     i32          = 1,
    sem_err:   bool         = false,
    err_msg:   u8[..128]    = "",
}

fn doc_init(d: TomlDoc&) {
    d.pool.clear();
    d.vals.clear();
    d.entries.clear();
    d.elems.clear();
    d.path_keys.clear();
    d.sem_err = false;
    d.err_msg.clear();
    d.vals.push(TomlVal { kind: ValKind.Table, tclass: TableKind.Explicit, .. });
    d.cur_table = 0;
    d.epoch = 1;
}

fn doc_fail(d: TomlDoc&, msg: const u8[:]) {
    if !d.sem_err {
        d.sem_err = true;
        d.err_msg.clear();
        let n = if msg.len > 128 { 128 } else { msg.len };
        d.err_msg.append(msg[..n]);
    }
}

fn pool_add(d: TomlDoc&, s: const u8[:]) -> i32, i32 {
    let off = d.pool.len as! i32;
    d.pool.append(s);
    return off, s.len as! i32;
}

inline fn pool_get(d: const TomlDoc&, sp: StrSpan) -> const u8[:] {
    return d.pool[sp.off..sp.off + sp.len];
}

// Idiomatic navigation helpers on `TomlDoc`
inline fn toml_root(_: const TomlDoc&) -> i32 { 0 }

inline fn toml_kind(d: const TomlDoc&, vid: i32) -> ValKind { d.vals[vid].kind }

inline fn toml_str(d: const TomlDoc&, vid: i32) -> const u8[:] {
    pool_get(d, d.vals[vid].str_val)
}

fn toml_get(d: const TomlDoc&, tid: i32, key: const u8[:]) -> i32 {
    var e = d.vals[tid].head;
    while e >= 0 {
        if pool_get(d, d.entries[e].key) == key {
            return d.entries[e].val;
        }
        e = d.entries[e].next;
    }
    return -1;
}

fn toml_at(d: const TomlDoc&, aid: i32, idx: i64) -> i32 {
    var e = d.vals[aid].head;
    var i: i64 = 0;
    while e >= 0 {
        if i == idx { return d.elems[e].val; }
        e = d.elems[e].next;
        i += 1;
    }
    return -1;
}

fn alloc_val(d: TomlDoc&, v: TomlVal) -> i32 {
    let id = d.vals.len as! i32;
    d.vals.push(v);
    return id;
}

fn tbl_find(d: const TomlDoc&, tid: i32, key: const u8[:]) -> i32 {
    return toml_get(d, tid, key);
}

fn tbl_insert(d: TomlDoc&, tid: i32, ksp: StrSpan, vid: i32) {
    let eid = d.entries.len as! i32;
    d.entries.push(TblEntry { key: ksp, val: vid, next: -1 });
    if d.vals[tid].head < 0 {
        d.vals[tid].head = eid;
        d.vals[tid].tail = eid;
    } else {
        d.entries[d.vals[tid].tail].next = eid;
        d.vals[tid].tail = eid;
    }
}

fn arr_push(d: TomlDoc&, aid: i32, vid: i32) {
    let eid = d.elems.len as! i32;
    d.elems.push(ArrElem { val: vid, next: -1 });
    if d.vals[aid].head < 0 {
        d.vals[aid].head = eid;
        d.vals[aid].tail = eid;
    } else {
        d.elems[d.vals[aid].tail].next = eid;
        d.vals[aid].tail = eid;
    }
}

fn arr_last(d: TomlDoc&, aid: i32) -> i32 {
    if d.vals[aid].tail < 0 { return -1; }
    return d.elems[d.vals[aid].tail].val;
}

// Assign `key_path[off..off+cnt] = vid` inside `base_tid` (either current table or an inline table).
fn assign_key_path(d: TomlDoc&, base_tid: i32, off: i32, cnt: i32, vid: i32, is_inline: bool) {
    if d.sem_err { return; }
    var cur = base_tid;
    for i in 0..cnt - 1 {
        let ksp = d.path_keys[off + i];
        let existing = tbl_find(d, cur, pool_get(d, ksp));
        if existing < 0 {
            let child = alloc_val(d, TomlVal {
                kind:       ValKind.Table,
                tclass:     if is_inline { TableKind.Inline } else { TableKind.Dotted },
                defined_in: d.epoch,
                ..
            });
            tbl_insert(d, cur, ksp, child);
            cur = child;
        } else {
            let ev = d.vals[existing];
            if ev.kind != ValKind.Table {
                doc_fail(d, "cannot extend non-table with dotted key");
                return;
            }
            if is_inline {
                if ev.tclass != TableKind.Inline || ev.defined_in != d.epoch {
                    doc_fail(d, "cannot modify closed inline table");
                    return;
                }
            } else {
                if ev.tclass == TableKind.Inline {
                    doc_fail(d, "cannot add keys to inline table");
                    return;
                }
                if ev.tclass == TableKind.Explicit {
                    doc_fail(d, "cannot extend explicitly defined table via dotted key");
                    return;
                }
                if ev.tclass == TableKind.Dotted && ev.defined_in != d.epoch {
                    doc_fail(d, "cannot extend dotted table from another header section");
                    return;
                }
            }
            cur = existing;
        }
    }
    let last_sp = d.path_keys[off + cnt - 1];
    if tbl_find(d, cur, pool_get(d, last_sp)) >= 0 {
        doc_fail(d, "duplicate key");
        return;
    }
    tbl_insert(d, cur, last_sp, vid);
}

// Open `[a.b.c]` table header.
fn open_table_header(d: TomlDoc&, off: i32, cnt: i32) {
    if d.sem_err { return; }
    d.epoch += 1;
    var cur: i32 = 0;
    for i in 0..cnt - 1 {
        let ksp = d.path_keys[off + i];
        let existing = tbl_find(d, cur, pool_get(d, ksp));
        if existing < 0 {
            let child = alloc_val(d, TomlVal { kind: ValKind.Table, tclass: TableKind.Implicit, .. });
            tbl_insert(d, cur, ksp, child);
            cur = child;
        } else if d.vals[existing].kind == ValKind.Table {
            if d.vals[existing].tclass == TableKind.Inline {
                doc_fail(d, "cannot extend inline table with [table] header");
                return;
            }
            cur = existing;
        } else if d.vals[existing].kind == ValKind.Array && d.vals[existing].akind == ArrayKind.ArrayOfTables {
            cur = arr_last(d, existing);
        } else {
            doc_fail(d, "table header path collides with non-table");
            return;
        }
    }
    let last_sp = d.path_keys[off + cnt - 1];
    let existing = tbl_find(d, cur, pool_get(d, last_sp));
    if existing < 0 {
        let child = alloc_val(d, TomlVal { kind: ValKind.Table, tclass: TableKind.Explicit, .. });
        tbl_insert(d, cur, last_sp, child);
        d.cur_table = child;
    } else if d.vals[existing].kind == ValKind.Table && d.vals[existing].tclass == TableKind.Implicit {
        d.vals[existing].tclass = TableKind.Explicit;
        d.cur_table = existing;
    } else {
        doc_fail(d, "redefinition of table");
    }
}

// Open `[[a.b.c]]` array-of-tables header.
fn open_array_table_header(d: TomlDoc&, off: i32, cnt: i32) {
    if d.sem_err { return; }
    d.epoch += 1;
    var cur: i32 = 0;
    for i in 0..cnt - 1 {
        let ksp = d.path_keys[off + i];
        let existing = tbl_find(d, cur, pool_get(d, ksp));
        if existing < 0 {
            let child = alloc_val(d, TomlVal { kind: ValKind.Table, tclass: TableKind.Implicit, .. });
            tbl_insert(d, cur, ksp, child);
            cur = child;
        } else if d.vals[existing].kind == ValKind.Table {
            if d.vals[existing].tclass == TableKind.Inline {
                doc_fail(d, "cannot extend inline table with [[array]] header");
                return;
            }
            cur = existing;
        } else if d.vals[existing].kind == ValKind.Array && d.vals[existing].akind == ArrayKind.ArrayOfTables {
            cur = arr_last(d, existing);
        } else {
            doc_fail(d, "array-of-tables path collides with non-table");
            return;
        }
    }
    let last_sp = d.path_keys[off + cnt - 1];
    let existing = tbl_find(d, cur, pool_get(d, last_sp));
    var aid: i32 = -1;
    if existing < 0 {
        aid = alloc_val(d, TomlVal { kind: ValKind.Array, akind: ArrayKind.ArrayOfTables, .. });
        tbl_insert(d, cur, last_sp, aid);
    } else if d.vals[existing].kind == ValKind.Array && d.vals[existing].akind == ArrayKind.ArrayOfTables {
        aid = existing;
    } else {
        doc_fail(d, "cannot append [[array]] to static array or table");
        return;
    }
    let elem = alloc_val(d, TomlVal { kind: ValKind.Table, tclass: TableKind.ArrayElem, .. });
    arr_push(d, aid, elem);
    d.cur_table = elem;
}
%}

%lex_ctx

%scan hws = ' ' | '\t'
%scan bare = 'a'..'z' | 'A'..'Z' | '0'..'9' | '_' | '-'
%scan nl = '\n' | '\r'

%union {
    Tok { off: i32, len: i32 },
    Path { off: i32, cnt: i32 },
    Val { id: i32 },
}

%token <Tok> BARE_KEY STR_T INT_T FLT_T BOOL_T DT_OFF DT_LOC DATE_LOC TIME_LOC
%token NL_T LBRACK2 RBRACK2

%type <Path> key_path
%type <Tok> key_atom
%type <Val> val array_val arr_items inline_tbl inline_items

%%

doc:
    opt_nls stmts
    ;

opt_nls:
    /* empty */
    | opt_nls NL_T
    ;

nl_sep:
    NL_T
    | nl_sep NL_T
    ;

stmts:
    /* empty */
    | stmt
    | stmt nl_sep
    | stmts_ne stmt
    | stmts_ne stmt nl_sep
    ;

stmts_ne:
    stmt nl_sep
    | stmts_ne stmt nl_sep
    ;

stmt:
    key_path '=' val {
        assign_key_path(ctx, ctx.cur_table, $1.off, $1.cnt, $3.id, false);
    }
    | '[' key_path ']' {
        open_table_header(ctx, $2.off, $2.cnt);
    }
    | LBRACK2 key_path RBRACK2 {
        open_array_table_header(ctx, $2.off, $2.cnt);
    }
    ;

key_path:
    key_atom {
        let off = ctx.path_keys.len as! i32;
        ctx.path_keys.push(StrSpan { off: $1.off, len: $1.len });
        $$ = TmSym.Path { off: off, cnt: 1 };
    }
    | key_path '.' key_atom {
        ctx.path_keys.push(StrSpan { off: $3.off, len: $3.len });
        $$ = TmSym.Path { off: $1.off, cnt: $1.cnt + 1 };
    }
    ;

key_atom:
    BARE_KEY { $$ = $1; }
    | STR_T  { $$ = $1; }
    ;

val:
    STR_T      { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.Str, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | INT_T    { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.Int, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | FLT_T    { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.Float, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | BOOL_T   { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.Bool, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | DT_OFF   { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.DtOff, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | DT_LOC   { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.DtLoc, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | DATE_LOC { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.DateLoc, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | TIME_LOC { $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.TimeLoc, str_val: StrSpan { off: $1.off, len: $1.len }, .. }) }; }
    | array_val  { $$ = $1; }
    | inline_tbl { $$ = $1; }
    ;

array_val:
    '[' ']' {
        $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.Array, akind: ArrayKind.Static, .. }) };
    }
    | '[' arr_items ']' {
        $$ = $2;
    }
    | '[' arr_items ',' ']' {
        $$ = $2;
    }
    ;

arr_items:
    val {
        let aid = alloc_val(ctx, TomlVal { kind: ValKind.Array, akind: ArrayKind.Static, .. });
        arr_push(ctx, aid, $1.id);
        $$ = TmSym.Val { id: aid };
    }
    | arr_items ',' val {
        arr_push(ctx, $1.id, $3.id);
        $$ = $1;
    }
    ;

inline_tbl:
    '{' '}' {
        $$ = TmSym.Val { id: alloc_val(ctx, TomlVal { kind: ValKind.Table, tclass: TableKind.Inline, defined_in: -1, .. }) };
    }
    | '{' { ctx.epoch += 1; } inline_items '}' {
        // Seal inline table so outer dotted keys cannot extend it
        ctx.vals[$3.id].defined_in = -1;
        $$ = $3;
    }
    ;

inline_items:
    key_path '=' val {
        let tid = alloc_val(ctx, TomlVal { kind: ValKind.Table, tclass: TableKind.Inline, defined_in: ctx.epoch, .. });
        assign_key_path(ctx, tid, $1.off, $1.cnt, $3.id, true);
        $$ = TmSym.Val { id: tid };
    }
    | inline_items ',' key_path '=' val {
        assign_key_path(ctx, $1.id, $3.off, $3.cnt, $5.id, true);
        $$ = $1;
    }
    ;

%%

// --- TOML v1.0.0 Context-Sensitive Lexer & Strict Validators ----------------

enum LexMode {
    Key,    // expecting key, table header, or '='
    Val,    // expecting value
    Arr,    // inside [ ... ] array (newlines/comments skipped)
    Inline, // inside { ... } inline table (key position, NO newlines!)
    InVal,  // inside { ... } inline table (value position, NO newlines!)
    Hdr,    // inside [a.b] or [[a.b]] header
}

struct TomlLexer {
    src:      const u8[:],
    cls:      const u8[:],
    pos:      i64,
    mode:     LexMode,
    hdr_dbl:  bool,
    stack:    LexMode[..128],
    had_err:  bool,
    err_msg:  u8[..128],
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
    var i: i64 = 0;
    let n = s.len;
    while i < n {
        let b0 = s[i];
        if b0 < 0x80 { i += 1; continue; }
        if b0 >= 0xC2 && b0 <= 0xDF {
            guard i + 1 < n && (s[i + 1] & 0xC0) == 0x80 else { return false; }
            i += 2;
        } else if b0 >= 0xE0 && b0 <= 0xEF {
            guard i + 2 < n else { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            guard (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 else { return false; }
            if b0 == 0xE0 && b1 < 0xA0 { return false; }
            if b0 == 0xED && b1 >= 0xA0 { return false; }
            i += 3;
        } else if b0 >= 0xF0 && b0 <= 0xF4 {
            guard i + 3 < n else { return false; }
            let b1 = s[i + 1];
            let b2 = s[i + 2];
            let b3 = s[i + 3];
            guard (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 else { return false; }
            if b0 == 0xF0 && b1 < 0x90 { return false; }
            if b0 == 0xF4 && b1 > 0x8F { return false; }
            i += 4;
        } else {
            return false;
        }
    }
    return true;
}

fn is_bare_char(c: u8) -> bool {
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
}

fn is_digit(c: u8) -> bool { c >= '0' && c <= '9' }
fn is_hex(c: u8) -> bool { is_digit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F') }

// Control chars forbidden in TOML comments / single-line strings: 0x00..0x08, 0x0A..0x1F, 0x7F
fn is_bad_ctrl(c: u8) -> bool {
    c <= 0x08 || (c >= 0x0A && c <= 0x1F) || c == 0x7F
}

fn skip_ws_only(src: const u8[:], pos0: i64) -> i64 {
    var p = pos0;
    while p < src.len && (src[p] == ' ' || src[p] == '\t') { p += 1; }
    return p;
}

// Skip a '#' comment up to (not consuming) LF or CRLF; returns -1 on illegal control char or lone CR.
fn skip_comment(src: const u8[:], pos0: i64) -> i64 {
    var p = pos0 + 1;
    while p < src.len {
        let c = src[p];
        if c == '\n' { return p; }
        if c == '\r' {
            if p + 1 < src.len && src[p + 1] == '\n' { return p; }
            return -1; // bare CR illegal in TOML
        }
        if is_bad_ctrl(c) { return -1; }
        p += 1;
    }
    return p;
}

fn hex_n(src: const u8[:], pos: i64, n: i64) -> i64, bool {
    guard pos + n <= src.len else { return 0, false; }
    var v: i64 = 0;
    for k in n {
        let d = ascii::hex_value(src[pos + k]);
        guard d >= 0 else { return 0, false; }
        v = v * 16 + d;
    }
    // Unicode scalar value check: <= 0x10FFFF and not surrogate 0xD800..0xDFFF
    guard v <= 0x10FFFF && !(v >= 0xD800 && v <= 0xDFFF) else { return 0, false; }
    return v, true;
}

// Scan basic string ("..." or """...""") into `out`.
fn scan_basic_str(src: const u8[:], pos0: i64, multi: bool, out: u8[>..]&) -> i64 {
    out.clear();
    var p = pos0 + (if multi { 3 } else { 1 });
    if multi {
        // Trim immediate newline after opening """
        if p < src.len && src[p] == '\n' { p += 1; }
        else if p + 1 < src.len && src[p] == '\r' && src[p + 1] == '\n' { p += 2; }
    }
    while p < src.len {
        let c = src[p];
        if c == '"' {
            if !multi { return p + 1; }
            // Count consecutive quotes (up to 5 allowed: 1-2 content quotes + 3 closing quotes)
            var q: i64 = 0;
            while p + q < src.len && src[p + q] == '"' { q += 1; }
            if q >= 3 {
                if q > 5 { return -1; }
                for _ in q - 3 { out.push('"'); }
                return p + q;
            }
            for _ in q { out.push('"'); }
            p += q;
            continue;
        }
        if c == '\\' {
            p += 1;
            guard p < src.len else { return -1; }
            let e = src[p];
            if e == 'b' { out.push(8); p += 1; }
            else if e == 't' { out.push('\t'); p += 1; }
            else if e == 'n' { out.push('\n'); p += 1; }
            else if e == 'f' { out.push(12); p += 1; }
            else if e == 'r' { out.push('\r'); p += 1; }
            else if e == '"' { out.push('"'); p += 1; }
            else if e == '\\' { out.push('\\'); p += 1; }
            else if e == 'u' {
                let cp, ok = hex_n(src, p + 1, 4);
                guard ok else { return -1; }
                push_utf8(out, cp);
                p += 5;
            } else if e == 'U' {
                let cp, ok = hex_n(src, p + 1, 8);
                guard ok else { return -1; }
                push_utf8(out, cp);
                p += 9;
            } else if multi && (e == ' ' || e == '\t' || e == '\n' || e == '\r') {
                // Line-ending backslash: skip spaces/tabs up to newline, then all following ws/newlines
                var saw_nl = false;
                while p < src.len {
                    let w = src[p];
                    if w == ' ' || w == '\t' { p += 1; }
                    else if w == '\n' { saw_nl = true; p += 1; }
                    else if w == '\r' && p + 1 < src.len && src[p + 1] == '\n' { saw_nl = true; p += 2; }
                    else { break; }
                }
                guard saw_nl else { return -1; }
            } else {
                return -1;
            }
            continue;
        }
        if c == '\r' {
            if multi && p + 1 < src.len && src[p + 1] == '\n' {
                out.push('\n');
                p += 2;
                continue;
            }
            return -1;
        }
        if c == '\n' {
            if !multi { return -1; }
            out.push('\n');
            p += 1;
            continue;
        }
        if is_bad_ctrl(c) { return -1; }
        out.push(c);
        p += 1;
    }
    return -1;
}

// Scan literal string ('...' or '''...''') into `out`.
fn scan_lit_str(src: const u8[:], pos0: i64, multi: bool, out: u8[>..]&) -> i64 {
    out.clear();
    var p = pos0 + (if multi { 3 } else { 1 });
    if multi {
        if p < src.len && src[p] == '\n' { p += 1; }
        else if p + 1 < src.len && src[p] == '\r' && src[p + 1] == '\n' { p += 2; }
    }
    while p < src.len {
        let c = src[p];
        if c == '\'' {
            if !multi { return p + 1; }
            var q: i64 = 0;
            while p + q < src.len && src[p + q] == '\'' { q += 1; }
            if q >= 3 {
                if q > 5 { return -1; }
                for _ in q - 3 { out.push('\''); }
                return p + q;
            }
            for _ in q { out.push('\''); }
            p += q;
            continue;
        }
        if c == '\r' {
            if multi && p + 1 < src.len && src[p + 1] == '\n' {
                out.push('\n');
                p += 2;
                continue;
            }
            return -1;
        }
        if c == '\n' {
            if !multi { return -1; }
            out.push('\n');
            p += 1;
            continue;
        }
        if is_bad_ctrl(c) { return -1; }
        out.push(c);
        p += 1;
    }
    return -1;
}

fn is_leap(y: i64) -> bool {
    (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0)
}

fn days_in_month(y: i64, m: i64) -> i64 {
    if m == 2 { return if is_leap(y) { 29 } else { 28 }; }
    if m == 4 || m == 6 || m == 9 || m == 11 { return 30; }
    return 31;
}

fn parse_2d(s: const u8[:], i: i64) -> i64, bool {
    guard i + 2 <= s.len && is_digit(s[i]) && is_digit(s[i + 1]) else { return 0, false; }
    return (s[i] - '0') * 10 + (s[i + 1] - '0'), true;
}

fn parse_4d(s: const u8[:], i: i64) -> i64, bool {
    let hi, ok1 = parse_2d(s, i);
    let lo, ok2 = parse_2d(s, i + 2);
    guard ok1 && ok2 else { return 0, false; }
    return hi * 100 + lo, true;
}

fn check_time(s: const u8[:], i0: i64) -> i64, bool {
    let hh, ok1 = parse_2d(s, i0);
    guard ok1 && hh <= 23 && i0 + 2 < s.len && s[i0 + 2] == ':' else { return 0, false; }
    let mm, ok2 = parse_2d(s, i0 + 3);
    guard ok2 && mm <= 59 && i0 + 5 < s.len && s[i0 + 5] == ':' else { return 0, false; }
    let ss, ok3 = parse_2d(s, i0 + 6);
    guard ok3 && ss <= 59 else { return 0, false; }
    var p = i0 + 8;
    if p < s.len && s[p] == '.' {
        p += 1;
        let fs = p;
        while p < s.len && is_digit(s[p]) { p += 1; }
        guard p > fs else { return 0, false; }
    }
    return p, true;
}

// Validate & classify TOML datetime / date / time literal; returns token kind (0 if not datetime).
fn classify_datetime(s: const u8[:]) -> i32 {
    // Local time: HH:MM:SS(.frac)?
    if s.len >= 8 && s[2] == ':' {
        let end, ok = check_time(s, 0);
        if ok && end == s.len { return TIME_LOC; }
        return 0;
    }
    // Date: YYYY-MM-DD
    guard s.len >= 10 && s[4] == '-' && s[7] == '-' else { return 0; }
    let y, oky = parse_4d(s, 0);
    let m, okm = parse_2d(s, 5);
    let d, okd = parse_2d(s, 8);
    guard oky && okm && okd && m >= 1 && m <= 12 && d >= 1 && d <= days_in_month(y, m) else { return 0; }
    if s.len == 10 { return DATE_LOC; }
    // DateTime separator: T, t, or space
    let sep = s[10];
    guard sep == 'T' || sep == 't' || sep == ' ' else { return 0; }
    let tend, okt = check_time(s, 11);
    guard okt else { return 0; }
    if tend == s.len { return DT_LOC; }
    // Timezone offset: Z, z, or +/-HH:MM
    let z = s[tend];
    if (z == 'Z' || z == 'z') && tend + 1 == s.len { return DT_OFF; }
    if (z == '+' || z == '-') && tend + 6 == s.len && s[tend + 3] == ':' {
        let oh, okh = parse_2d(s, tend + 1);
        let om, okmi = parse_2d(s, tend + 4);
        if okh && okmi && oh <= 23 && om <= 59 { return DT_OFF; }
    }
    return 0;
}

// Validate & parse TOML integer (dec/hex/oct/bin) into canonical base-10 string in `out`.
fn parse_toml_int(s: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    guard s.len > 0 else { return false; }
    var p: i64 = 0;
    var neg = false;
    var has_sign = false;
    if s[0] == '+' || s[0] == '-' {
        neg = s[0] == '-';
        has_sign = true;
        p = 1;
        guard p < s.len else { return false; }
    }
    // Prefixed bases (0x, 0o, 0b): signs forbidden in TOML 1.0.0!
    if s[p] == '0' && p + 1 < s.len && (s[p + 1] == 'x' || s[p + 1] == 'o' || s[p + 1] == 'b') {
        guard !has_sign else { return false; }
        let base: u64 = if s[p + 1] == 'x' { 16 } else if s[p + 1] == 'o' { 8 } else { 2 };
        p += 2;
        guard p < s.len && s[p] != '_' else { return false; }
        var val: u64 = 0;
        var prev_us = false;
        while p < s.len {
            let c = s[p];
            if c == '_' {
                guard !prev_us && p + 1 < s.len else { return false; }
                prev_us = true;
                p += 1;
                continue;
            }
            prev_us = false;
            var d: i64 = -1;
            if base == 16 { d = ascii::hex_value(c); }
            else if base == 8 { if c >= '0' && c <= '7' { d = c - '0'; } }
            else { if c == '0' || c == '1' { d = c - '0'; } }
            guard d >= 0 else { return false; }
            guard val <= (9223372036854775807 - (d as u64)) / base else { return false; }
            val = val * base + (d as u64);
            p += 1;
        }
        format(out, val);
        return true;
    }

    // Decimal integer (no leading zeros like 00 or 01; underscores only between digits)
    guard is_digit(s[p]) else { return false; }
    if s[p] == '0' {
        guard p + 1 == s.len else { return false; }
        out.append("0");
        return true;
    }
    var val: u64 = 0;
    let lim: u64 = if neg { 9223372036854775808 } else { 9223372036854775807 };
    var prev_us = false;
    while p < s.len {
        let c = s[p];
        if c == '_' {
            guard !prev_us && p + 1 < s.len else { return false; }
            prev_us = true;
            p += 1;
            continue;
        }
        guard is_digit(c) else { return false; }
        prev_us = false;
        let d: u64 = c - '0';
        guard val <= (lim - d) / 10 else { return false; }
        val = val * 10 + d;
        p += 1;
    }
    if neg {
        if val == 9223372036854775808 { out.append("-9223372036854775808"); }
        else { format(out, -(val as! i64)); }
    } else {
        format(out, val);
    }
    return true;
}

// Validate & normalize TOML float into `out` (inf/-inf/nan or shortest numeric string).
fn parse_toml_float(s: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    guard s.len > 0 else { return false; }
    if s == "inf" || s == "+inf" { out.append("inf"); return true; }
    if s == "-inf" { out.append("-inf"); return true; }
    if s == "nan" || s == "+nan" || s == "-nan" { out.append("nan"); return true; }

    var clean: u8[>..] = [];
    var p: i64 = 0;
    if s[0] == '+' || s[0] == '-' {
        if s[0] == '-' { clean.push('-'); }
        p = 1;
        guard p < s.len else { return false; }
    }
    // Integer part
    guard is_digit(s[p]) else { return false; }
    if s[p] == '0' {
        clean.push('0');
        p += 1;
        // Next must be '.' or 'e'/'E' (not digit or '_')
        guard p < s.len && (s[p] == '.' || s[p] == 'e' || s[p] == 'E') else { return false; }
    } else {
        var prev_us = false;
        while p < s.len && (is_digit(s[p]) || s[p] == '_') {
            if s[p] == '_' {
                guard !prev_us && p + 1 < s.len && is_digit(s[p + 1]) else { return false; }
                prev_us = true;
            } else {
                prev_us = false;
                clean.push(s[p]);
            }
            p += 1;
        }
    }
    var has_dot_or_exp = false;
    if p < s.len && s[p] == '.' {
        has_dot_or_exp = true;
        clean.push('.');
        p += 1;
        guard p < s.len && is_digit(s[p]) else { return false; }
        var prev_us = false;
        while p < s.len && (is_digit(s[p]) || s[p] == '_') {
            if s[p] == '_' {
                guard !prev_us && p + 1 < s.len && is_digit(s[p + 1]) else { return false; }
                prev_us = true;
            } else {
                prev_us = false;
                clean.push(s[p]);
            }
            p += 1;
        }
    }
    if p < s.len && (s[p] == 'e' || s[p] == 'E') {
        has_dot_or_exp = true;
        clean.push('e');
        p += 1;
        guard p < s.len else { return false; }
        if s[p] == '+' || s[p] == '-' {
            clean.push(s[p]);
            p += 1;
        }
        guard p < s.len && is_digit(s[p]) else { return false; }
        var prev_us = false;
        while p < s.len && (is_digit(s[p]) || s[p] == '_') {
            if s[p] == '_' {
                guard !prev_us && p + 1 < s.len && is_digit(s[p + 1]) else { return false; }
                prev_us = true;
            } else {
                prev_us = false;
                clean.push(s[p]);
            }
            p += 1;
        }
    }
    guard has_dot_or_exp && p == s.len else { return false; }
    // Verify it parses as f64 and preserve exact textual representation for toml-test oracle
    let fv, ok = parse_flt(clean);
    guard ok else { return false; }
    if fv != fv { out.append("nan"); return true; }
    out.append(clean);
    return true;
}

fn lex(l: TomlLexer&, ctx: TomlDoc&) -> i32, TmSym {
    let src = l.src;
    let n = src.len;
    var pos = l.pos;

    // Skip horizontal whitespace (and newlines/comments inside arrays)
    loop {
        pos = tm_skip_hws(l.cls, pos as! u32);
        if pos >= n {
            l.pos = pos;
            return 0, TmSym.Empty;
        }
        let c = src[pos];
        if c == '#' {
            let np = skip_comment(src, pos);
            if np < 0 { l.pos = n; return '?', TmSym.Empty; }
            pos = np;
            if pos >= n { l.pos = pos; return 0, TmSym.Empty; }
            // In arrays, comments + newlines are skipped; elsewhere fall through to emit NL_T
            if l.mode == LexMode.Arr { continue; }
            if l.mode == LexMode.Inline || l.mode == LexMode.InVal { l.pos = n; return '?', TmSym.Empty; }
        }
        if src[pos] == '\n' || (src[pos] == '\r' && pos + 1 < n && src[pos + 1] == '\n') {
            let step = if src[pos] == '\r' { 2 } else { 1 };
            if l.mode == LexMode.Arr {
                pos += step;
                continue;
            }
            if l.mode == LexMode.Inline || l.mode == LexMode.InVal || l.mode == LexMode.Hdr {
                // Newlines illegal inside inline tables and table headers
                l.pos = pos + step;
                return '?', TmSym.Empty;
            }
            l.pos = pos + step;
            l.mode = LexMode.Key;
            return NL_T, TmSym.Empty;
        }
        if src[pos] == '\r' {
            l.pos = n;
            return '?', TmSym.Empty;
        }
        break;
    }

    let c = src[pos];

    // --- KEY / HEADER / INLINE-KEY MODE ---
    if l.mode == LexMode.Key || l.mode == LexMode.Hdr || l.mode == LexMode.Inline {
        if l.mode == LexMode.Key && c == '[' {
            if pos + 1 < n && src[pos + 1] == '[' {
                l.pos = pos + 2;
                l.mode = LexMode.Hdr;
                l.hdr_dbl = true;
                return LBRACK2, TmSym.Empty;
            }
            l.pos = pos + 1;
            l.mode = LexMode.Hdr;
            l.hdr_dbl = false;
            return '[', TmSym.Empty;
        }
        if l.mode == LexMode.Hdr && c == ']' {
            if l.hdr_dbl {
                if pos + 1 < n && src[pos + 1] == ']' {
                    l.pos = pos + 2;
                    l.mode = LexMode.Key;
                    l.hdr_dbl = false;
                    return RBRACK2, TmSym.Empty;
                }
                l.pos = pos + 1;
                return '?', TmSym.Empty;
            }
            l.pos = pos + 1;
            l.mode = LexMode.Key;
            return ']', TmSym.Empty;
        }
        if c == '.' {
            l.pos = pos + 1;
            return '.', TmSym.Empty;
        }
        if c == '=' && l.mode != LexMode.Hdr {
            l.pos = pos + 1;
            l.mode = if l.mode == LexMode.Inline { LexMode.InVal } else { LexMode.Val };
            return '=', TmSym.Empty;
        }
        if l.mode == LexMode.Inline && c == '}' {
            l.pos = pos + 1;
            l.mode = if l.stack.len > 0 { l.stack.pop() } else { LexMode.Key };
            return '}', TmSym.Empty;
        }
        // Quoted key (basic "..." or literal '...'; multiline strings are NOT valid keys in TOML 1.0.0)
        if c == '"' {
            if pos + 2 < n && src[pos + 1] == '"' && src[pos + 2] == '"' { l.pos = n; return '?', TmSym.Empty; }
            var tmp: u8[>..] = [];
            let end = scan_basic_str(src, pos, false, tmp);
            if end < 0 { l.pos = n; return '?', TmSym.Empty; }
            l.pos = end;
            let off, len = pool_add(ctx, tmp);
            return STR_T, TmSym.Tok { off: off, len: len };
        }
        if c == '\'' {
            if pos + 2 < n && src[pos + 1] == '\'' && src[pos + 2] == '\'' { l.pos = n; return '?', TmSym.Empty; }
            var tmp: u8[>..] = [];
            let end = scan_lit_str(src, pos, false, tmp);
            if end < 0 { l.pos = n; return '?', TmSym.Empty; }
            l.pos = end;
            let off, len = pool_add(ctx, tmp);
            return STR_T, TmSym.Tok { off: off, len: len };
        }
        if is_bare_char(c) {
            let start = pos;
            pos = tm_skip_bare(l.cls, pos as! u32);
            l.pos = pos;
            let off, len = pool_add(ctx, src[start..pos]);
            return BARE_KEY, TmSym.Tok { off: off, len: len };
        }
        l.pos = pos + 1;
        return '?', TmSym.Empty;
    }

    // --- VALUE / ARRAY / INLINE-VALUE MODE ---
    if c == '[' {
        if l.stack.len >= l.stack.cap { l.pos = n; return '?', TmSym.Empty; }
        l.stack.push(l.mode);
        l.mode = LexMode.Arr;
        l.pos = pos + 1;
        return '[', TmSym.Empty;
    }
    if c == ']' && l.mode == LexMode.Arr {
        l.mode = if l.stack.len > 0 { l.stack.pop() } else { LexMode.Val };
        l.pos = pos + 1;
        return ']', TmSym.Empty;
    }
    if c == '{' {
        if l.stack.len >= l.stack.cap { l.pos = n; return '?', TmSym.Empty; }
        l.stack.push(l.mode);
        l.mode = LexMode.Inline;
        l.pos = pos + 1;
        return '{', TmSym.Empty;
    }
    if c == '}' && l.mode == LexMode.InVal {
        l.mode = if l.stack.len > 0 { l.stack.pop() } else { LexMode.Val };
        l.pos = pos + 1;
        return '}', TmSym.Empty;
    }
    if c == ',' {
        if l.mode == LexMode.Arr {
            l.pos = pos + 1;
            return ',', TmSym.Empty;
        }
        if l.mode == LexMode.InVal {
            l.mode = LexMode.Inline;
            l.pos = pos + 1;
            return ',', TmSym.Empty;
        }
        l.pos = pos + 1;
        return '?', TmSym.Empty;
    }

    // Basic & multiline basic strings
    if c == '"' {
        let multi = pos + 2 < n && src[pos + 1] == '"' && src[pos + 2] == '"';
        var tmp: u8[>..] = [];
        let end = scan_basic_str(src, pos, multi, tmp);
        if end < 0 { l.pos = n; return '?', TmSym.Empty; }
        l.pos = end;
        let off, len = pool_add(ctx, tmp);
        return STR_T, TmSym.Tok { off: off, len: len };
    }

    // Literal & multiline literal strings
    if c == '\'' {
        let multi = pos + 2 < n && src[pos + 1] == '\'' && src[pos + 2] == '\'';
        var tmp: u8[>..] = [];
        let end = scan_lit_str(src, pos, multi, tmp);
        if end < 0 { l.pos = n; return '?', TmSym.Empty; }
        l.pos = end;
        let off, len = pool_add(ctx, tmp);
        return STR_T, TmSym.Tok { off: off, len: len };
    }

    // Unquoted value atom: bool, datetime (may include one internal space between date and time!), int, float
    let start = pos;
    while pos < n {
        let ch = src[pos];
        if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == ',' || ch == ']' || ch == '}' || ch == '#' {
            break;
        }
        pos += 1;
    }
    // Check for space-separated datetime: YYYY-MM-DD HH:MM:SS...
    if pos - start == 10 && pos + 9 <= n && src[pos] == ' ' && src[start + 4] == '-' && src[start + 7] == '-'
       && is_digit(src[pos + 1]) && is_digit(src[pos + 2]) && src[pos + 3] == ':' {
        pos += 1;
        while pos < n {
            let ch = src[pos];
            if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' || ch == ',' || ch == ']' || ch == '}' || ch == '#' {
                break;
            }
            pos += 1;
        }
    }
    let atom = src[start..pos];
    l.pos = pos;

    if atom == "true" || atom == "false" {
        let off, len = pool_add(ctx, atom);
        return BOOL_T, TmSym.Tok { off: off, len: len };
    }
    let dt_tok = classify_datetime(atom);
    if dt_tok != 0 {
        let off, len = pool_add(ctx, atom);
        return dt_tok, TmSym.Tok { off: off, len: len };
    }
    var norm: u8[>..] = [];
    if parse_toml_int(atom, norm) {
        let off, len = pool_add(ctx, norm);
        return INT_T, TmSym.Tok { off: off, len: len };
    }
    if parse_toml_float(atom, norm) {
        let off, len = pool_add(ctx, norm);
        return FLT_T, TmSym.Tok { off: off, len: len };
    }

    return '?', TmSym.Empty;
}

fn error(l: TomlLexer&, msg: const u8[:]) {
    l.had_err = true;
    l.err_msg.clear();
    let n = if msg.len > 128 { 128 } else { msg.len };
    l.err_msg.append(msg[..n]);
}

// --- Emit toml-test tagged JSON oracle output -------------------------------

fn emit_json_str(out: u8[>..]&, s: const u8[:]) {
    let hex = "0123456789abcdef";
    out.push('"');
    for c in s {
        if c == '"' || c == '\\' { out.push('\\'); out.push(c); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c == 8 { out.append("\\b"); }
        else if c == 12 { out.append("\\f"); }
        else if c < 0x20 {
            out.append("\\u00");
            out.push(hex[(c >> 4) & 15]);
            out.push(hex[c & 15]);
        } else {
            out.push(c);
        }
    }
    out.push('"');
}

recursive fn emit_toml_json(d: const TomlDoc&, vid: i32, out: u8[>..]&) {
    let v = d.vals[vid];
    match v.kind {
        Table => {
            out.push('{');
            var e = v.head;
            var first = true;
            while e >= 0 {
                if !first { out.push(','); }
                first = false;
                emit_json_str(out, pool_get(d, d.entries[e].key));
                out.push(':');
                emit_toml_json(d, d.entries[e].val, out);
                e = d.entries[e].next;
            }
            out.push('}');
            return;
        },
        Array => {
            out.push('[');
            var e = v.head;
            var first = true;
            while e >= 0 {
                if !first { out.push(','); }
                first = false;
                emit_toml_json(d, d.elems[e].val, out);
                e = d.elems[e].next;
            }
            out.push(']');
            return;
        },
        _ => {},
    }
    let tname = match v.kind {
        Str     => "string",
        Int     => "integer",
        Float   => "float",
        Bool    => "bool",
        DtOff   => "datetime",
        DtLoc   => "datetime-local",
        DateLoc => "date-local",
        _       => "time-local",
    };
    out.append("{\"type\":\"");
    out.append(tname);
    out.append("\",\"value\":");
    emit_json_str(out, pool_get(d, v.str_val));
    out.push('}');
}

fn parse_toml(src: const u8[:], doc: TomlDoc&, json_out: u8[>..]&, want_json: bool) -> bool, u8[>..] {
    guard valid_utf8(src) else { return false, str("invalid UTF-8"); }
    var cls: u8[>..] = [];
    cls.resize(src.len, 0);
    tm_scan_build_par(src, cls);
    doc_init(doc);
    var l = TomlLexer {
        src:     src,
        cls:     cls,
        pos:     0,
        mode:    LexMode.Key,
        hdr_dbl: false,
        stack:   [],
        had_err: false,
        err_msg: "",
    };
    let rc = tm_parse(l, doc);
    if rc != 0 || l.had_err {
        return false, str(l.err_msg);
    }
    if doc.sem_err {
        return false, str(doc.err_msg);
    }
    if want_json {
        emit_toml_json(doc, 0, json_out);
    }
    return true, str("");
}

