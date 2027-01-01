// LALR(1) automaton construction, conflict resolution, and table packing.
import .types;

struct PItem {
    prod_id: i32,
    off:     i32,
    first:   i32,
}

struct StateItem {
    item: PItem,
    look: i32,
}

struct WorkItem {
    item:  PItem,
    dirty: bool,
    look:  i32,
}

root struct Automaton {
    // Productions grouped per nonterminal
    pres_data: i32[>..] = [],
    pres_off:  i32[>..] = [],
    pres_len:  i32[>..] = [],

    // FIRST sets (bitset offsets) and nullability per nonterminal
    first_sets: i32[>..]  = [],
    nullable:   bool[>..] = [],

    // LALR states
    nstate:     i32            = 0,
    pstate:     i32[>..]       = [],
    statemem:   StateItem[>..] = [],
    state_kind: StateKind[>..] = [],
    tstates:    i32[>..]       = [],
    ntstates:   i32[>..]       = [],
    mstates:    i32[>..]       = [],
    defact:     i32[>..]       = [],

    // Closure workspace
    nolook: bool          = false,
    clset:  i32           = 0,
    wsets:  WorkItem[>..] = [],
    cwp:    i32           = 0,

    // Action & goto table packing
    amem:       i32[>..] = [],
    memp:       i32      = 0,
    indgo:      i32[>..] = [],
    opt_data:   i32[>..] = [],
    opt_off:    i32[>..] = [],
    opt_len:    i32[>..] = [],
    yypgo_data: i32[>..] = [],
    yypgo_off:  i32[>..] = [],
    yypgo_len:  i32[>..] = [],
    pgo:        i32[>..] = [],
    exca:       i32[>..] = [],

    // Row-deduplicated direct action & don't-care-packed direct goto tables (when compact)
    dact_row:   i32[>..] = [],
    dact:       i32[>..] = [],
    dact_hash:  u64[>..] = [],
    dgoto_row:  u32[>..] = [],
    dgoto:      u32[>..] = [],
    dgoto_nt:   i32[>..] = [],
    dgoto_dst:  u32[>..] = [],
    dgoto_off:  i32[>..] = [],
    dgoto_cnt:  i32[>..] = [],
    dgoto_hash: u64[>..] = [],
    use_direct: bool     = false,

    // Snapshot for %error state simulation (only populated when %error rules exist)
    st_actions: i32[>..] = [],
    st_stride:  i32      = 0,
    st_defact:  i32[>..] = [],

    // Metrics
    max_act:       i32 = 0,
    max_spread:    i32 = 0,
    max_offset:    i32 = 0,
    goto_entries:  i32 = 0,
    goto_saved:    i32 = 0,
    shift_entries: i32 = 0,
    exc_entries:   i32 = 0,
    closures:      i32 = 0,
    sr_conflicts:  i32 = 0,
    rr_conflicts:  i32 = 0,
}

fn format_item(g: Grammar&, pool: StrPool&, item: PItem, dst: u8[>..]&) {
    let lhs = g.prods[item.prod_id].lhs;
    append_escaped_quotes(dst, pool.get(g.nonterms[lhs].name));
    dst.append(": ");
    var pi: i32 = 1;
    loop {
        dst.push(if pi == item.off { '.' } else { ' ' });
        let sym = g.prod_sym(item.prod_id, pi);
        pi += 1;
        if sym <= 0 { break; }
        append_escaped_quotes(dst, g.sym_name(pool, sym));
    }
    let at_dot = g.prod_sym(item.prod_id, item.off);
    if at_dot < 0 {
        format(dst, "    (", -at_dot, ")");
    }
}

// Group productions by LHS nonterminal.
fn build_nonterm_prods(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&) {
    g.fatal_errors = false;
    for i: i32 in 0..g.nnonter() + 1 {
        let off = a.pres_data.len as! i32;
        let target = i + NTBASE;
        for j: i32 in 0..g.nprod() {
            if g.prod_sym(j, 0) == target {
                a.pres_data.push(j);
            }
        }
        let cnt = (a.pres_data.len as! i32) - off;
        if cnt == 0 {
            g.report_error(cfg, 0, str("nonterminal ", pool.get(g.nonterms[i].name), " not defined"));
        }
        a.pres_off.push(off);
        a.pres_len.push(cnt);
    }
    g.fatal_errors = true;
    if g.nerrors != 0 { exit(1); }
}

// Verify every nonterminal derives a terminal string, then compute nullability.
fn compute_nullable(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&) {
    let nnt = g.nnonter() + 1;
    var derives: bool[>..] = [];
    derives.resize(nnt, false);

    loop {
        var changed = false;
        for i: i32 in 0..g.nprod() {
            let lhs = g.prods[i].lhs;
            if derives[lhs] { continue; }
            let np = g.prods[i].len - 1;
            var ok = true;
            for p in 1..np {
                let sym = g.prod_sym(i, p);
                if sym >= NTBASE && !derives[sym - NTBASE] {
                    ok = false;
                    break;
                }
            }
            if ok {
                derives[lhs] = true;
                changed = true;
            }
        }
        if !changed { break; }
    }

    for i: i32 in 1..nnt {
        if !derives[i] {
            g.fatal_errors = false;
            g.report_error(cfg, 0, str("nonterminal ", pool.get(g.nonterms[i].name), " never derives any token string"));
        }
    }
    if g.nerrors != 0 { exit(1); }

    a.nullable.resize(nnt, false);
    loop {
        var changed = false;
        for i: i32 in 1..g.nprod() {
            let lhs = g.prods[i].lhs;
            if a.nullable[lhs] { continue; }
            let np = g.prods[i].len - 1;
            var all_empty = true;
            for p in 1..np {
                let sym = g.prod_sym(i, p);
                if sym < NTBASE || !a.nullable[sym - NTBASE] {
                    all_empty = false;
                    break;
                }
            }
            if all_empty {
                a.nullable[lhs] = true;
                changed = true;
            }
        }
        if !changed { break; }
    }
}

fn compute_first_sets(a: Automaton&, bs: BitSets&, g: Grammar&) {
    let nnt = g.nnonter() + 1;
    for i: i32 in 0..nnt {
        a.wsets.push(WorkItem {
            item:  PItem { prod_id: 0, off: 0, first: 0 },
            dirty: false,
            look:  bs.alloc(),
        });
        let fset = bs.alloc();
        a.first_sets.push(fset);

        let po = a.pres_off[i];
        let pl = a.pres_len[i];
        for s in 0..pl {
            let pid = a.pres_data[po + s];
            let np = g.prods[pid].len - 1;
            for p in 1..np {
                let ch = g.prod_sym(pid, p);
                if ch < NTBASE {
                    bs.set(fset, ch);
                    break;
                }
                if !a.nullable[ch - NTBASE] { break; }
            }
        }
    }

    loop {
        var changed = false;
        for i: i32 in 0..nnt {
            let po = a.pres_off[i];
            let pl = a.pres_len[i];
            for s in 0..pl {
                let pid = a.pres_data[po + s];
                let np = g.prods[pid].len - 1;
                for p in 1..np {
                    let ch = g.prod_sym(pid, p) - NTBASE;
                    if ch < 0 { break; }
                    if bs.union_into(a.first_sets[i], a.first_sets[ch]) {
                        changed = true;
                    }
                    if !a.nullable[ch] { break; }
                }
            }
        }
        if !changed { break; }
    }
}

fn push_kernel_item(a: Automaton&, bs: BitSets&, g: Grammar&, p_in: PItem, set_off: i32) {
    let next_off = p_in.off + 1;
    let item = PItem {
        prod_id: p_in.prod_id,
        off:     next_off,
        first:   g.prod_sym(p_in.prod_id, next_off),
    };
    let j = a.pstate[a.nstate + 1];
    while a.statemem.len <= j {
        a.statemem.push(StateItem {
            item: PItem { prod_id: 0, off: 0, first: 0 },
            look: 0,
        });
    }
    var lk: i32 = 0;
    if !a.nolook {
        lk = bs.alloc();
        bs.copy_set(lk, set_off);
    }
    a.statemem[j] = StateItem { item: item, look: lk };
    a.pstate[a.nstate + 1] = j + 1;
}

fn ensure_wset_slot(a: Automaton&, bs: BitSets&, idx: i32) {
    while a.wsets.len <= idx {
        a.wsets.push(WorkItem {
            item:  PItem { prod_id: 0, off: 0, first: 0 },
            dirty: false,
            look:  bs.alloc(),
        });
    }
}

fn close_state(a: Automaton&, bs: BitSets&, g: Grammar&, state_id: i32) {
    a.closures += 1;
    a.cwp = 0;
    for p in a.pstate[state_id]..a.pstate[state_id + 1] {
        ensure_wset_slot(a, bs, a.cwp);
        a.wsets[a.cwp].item = a.statemem[p].item;
        a.wsets[a.cwp].dirty = true;
        bs.copy_set(a.wsets[a.cwp].look, a.statemem[p].look);
        a.cwp += 1;
    }

    loop {
        var work = false;
        var u: i32 = 0;
        while u < a.cwp {
            if !a.wsets[u].dirty {
                u += 1;
                continue;
            }
            let c = a.wsets[u].item.first;
            if c < NTBASE {
                a.wsets[u].dirty = false;
                u += 1;
                continue;
            }

            bs.clear(a.clset);
            for v in u..a.cwp {
                if !a.wsets[v].dirty || a.wsets[v].item.first != c { continue; }
                let pid = a.wsets[v].item.prod_id;
                var ipi = a.wsets[v].item.off + 1;
                a.wsets[v].dirty = false;
                if a.nolook { continue; }

                var ch = g.prod_sym(pid, ipi);
                ipi += 1;
                while ch > 0 {
                    if ch < NTBASE {
                        bs.set(a.clset, ch);
                        break;
                    }
                    let _ = bs.union_into(a.clset, a.first_sets[ch - NTBASE]);
                    if !a.nullable[ch - NTBASE] { break; }
                    ch = g.prod_sym(pid, ipi);
                    ipi += 1;
                }
                if ch <= 0 {
                    let _ = bs.union_into(a.clset, a.wsets[v].look);
                }
            }

            let nt = c - NTBASE;
            let po = a.pres_off[nt];
            let pl = a.pres_len[nt];
            for s in 0..pl {
                let pid = a.pres_data[po + s];
                var found = false;
                for v in 0..a.cwp {
                    if a.wsets[v].item.prod_id == pid && a.wsets[v].item.off == 1 {
                        if !a.nolook && bs.union_into(a.wsets[v].look, a.clset) {
                            a.wsets[v].dirty = true;
                            work = true;
                        }
                        found = true;
                        break;
                    }
                }
                if found { continue; }

                ensure_wset_slot(a, bs, a.cwp);
                a.wsets[a.cwp].item = PItem { prod_id: pid, off: 1, first: g.prod_sym(pid, 1) };
                a.wsets[a.cwp].dirty = true;
                if !a.nolook {
                    work = true;
                    bs.copy_set(a.wsets[a.cwp].look, a.clset);
                } else {
                    bs.clear(a.wsets[a.cwp].look);
                }
                a.cwp += 1;
            }
            u += 1;
        }
        if !work { break; }
    }
}

fn intern_state(a: Automaton&, bs: BitSets&, g: Grammar&, cfg: Config&, sym: i32) -> i32 {
    let p1 = a.pstate[a.nstate];
    let p2 = a.pstate[a.nstate + 1];
    if p1 == p2 { return 0; }

    // Sort kernel items by (prod_id, off)
    for k in p1 + 1..p2 {
        var l = k;
        while l > p1 {
            let x = a.statemem[l].item;
            let y = a.statemem[l - 1].item;
            if x.prod_id < y.prod_id || (x.prod_id == y.prod_id && x.off < y.off) {
                let tmp = a.statemem[l];
                a.statemem[l] = a.statemem[l - 1];
                a.statemem[l - 1] = tmp;
                l -= 1;
            } else {
                break;
            }
        }
    }

    let size1 = p2 - p1;
    var i = if sym >= NTBASE { a.ntstates[sym - NTBASE] } else { a.tstates[sym] };
    while i != 0 {
        let q1 = a.pstate[i];
        let q2 = a.pstate[i + 1];
        if q2 - q1 == size1 {
            var same = true;
            var k = p1;
            for l in q1..q2 {
                if a.statemem[l].item.prod_id != a.statemem[k].item.prod_id ||
                   a.statemem[l].item.off != a.statemem[k].item.off {
                    same = false;
                    break;
                }
                k += 1;
            }
            if same {
                a.pstate[a.nstate + 1] = a.pstate[a.nstate];
                if a.nolook { return i; }
                var kk = p1;
                for l in q1..q2 {
                    if bs.union_into(a.statemem[l].look, a.statemem[kk].look) {
                        a.state_kind[i] = StateKind.MustDo;
                    }
                    kk += 1;
                }
                return i;
            }
        }
        i = a.mstates[i];
    }

    if a.nolook { g.report_error(cfg, 0, "yacc state/nolook error"); }
    if a.nstate + 1 >= NSTATES { g.report_error(cfg, 0, "too many states"); }

    a.pstate[a.nstate + 2] = p2;
    if sym >= NTBASE {
        a.mstates[a.nstate] = a.ntstates[sym - NTBASE];
        a.ntstates[sym - NTBASE] = a.nstate;
    } else {
        a.mstates[a.nstate] = a.tstates[sym];
        a.tstates[sym] = a.nstate;
    }
    a.state_kind[a.nstate] = StateKind.MustDo;
    a.nstate += 1;
    return a.nstate - 1;
}

fn pack_row_into_amem(a: Automaton&, g: Grammar&, cfg: Config&, row: i32[:]) -> i32 {
    var pp: i32 = 0;
    var n = (row.len as! i32) - 1;
    var off: i32 = 0;
    while pp <= n && row[pp] == 0 {
        pp += 1;
        off -= 1;
    }
    if pp > n { return 0; }
    while n > pp && row[n] == 0 {
        n -= 1;
    }
    let slice_len = n - pp + 1;
    let limit = (a.amem.len as! i32) - slice_len;

    for rr in 0..limit + 1 {
        var fits = true;
        for k in 0..slice_len {
            let v = row[pp + k];
            if v != 0 && a.amem[rr + k] != 0 && a.amem[rr + k] != v {
                fits = false;
                break;
            }
        }
        if fits {
            for k in 0..slice_len {
                let v = row[pp + k];
                if v != 0 {
                    a.amem[rr + k] = v;
                    if rr + k > a.memp { a.memp = rr + k; }
                }
            }
            return off + rr;
        }
    }
    g.report_error(cfg, 0, "no space in action table");
    return 0;
}

fn generate_states(a: Automaton&, bs: BitSets&, g: Grammar&, cfg: Config&) {
    a.nstate = 0;
    a.pstate.resize(NSTATES + 2, 0);
    a.state_kind.resize(NSTATES, StateKind.Done);
    a.mstates.resize(NSTATES, 0);
    a.defact.resize(NSTATES, 0);
    a.indgo.resize(NSTATES, 0);
    a.tstates.resize(g.ntokens() + 1, 0);
    a.ntstates.resize(g.nnonter() + 1, 0);
    a.amem.resize(ACTSIZE, 0);
    a.memp = 0;

    a.clset = bs.alloc();
    a.pstate[0] = 0;
    a.pstate[1] = 0;
    bs.clear(a.clset);
    push_kernel_item(a, bs, g, PItem { prod_id: 0, off: 0, first: 0 }, a.clset);
    a.state_kind[0] = StateKind.MustDo;
    a.nstate = 1;
    a.pstate[2] = a.pstate[1];

    var nt_gotos: i32[>..] = [];
    nt_gotos.resize(g.nnonter() + 1, 0);

    var first_pass = true;
    loop {
        var more: i32 = 0;
        var i:    i32 = 0;
        while i < a.nstate {
            if a.state_kind[i] != StateKind.MustDo {
                i += 1;
                continue;
            }
            a.state_kind[i] = StateKind.Done;
            fill_i32(nt_gotos, g.nnonter() + 1, 0);
            close_state(a, bs, g, i);

            for p in 0..a.cwp {
                if a.wsets[p].dirty { continue; }
                a.wsets[p].dirty = true;
                let c = a.wsets[p].item.first;
                if c <= 1 {
                    if a.pstate[i + 1] - a.pstate[i] <= p {
                        a.state_kind[i] = StateKind.MustLookahead;
                    }
                    continue;
                }

                push_kernel_item(a, bs, g, a.wsets[p].item, a.wsets[p].look);
                for q in p + 1..a.cwp {
                    if c == a.wsets[q].item.first {
                        push_kernel_item(a, bs, g, a.wsets[q].item, a.wsets[q].look);
                        a.wsets[q].dirty = true;
                    }
                }

                let dst = intern_state(a, bs, g, cfg, c);
                if c >= NTBASE {
                    nt_gotos[c - NTBASE] = dst;
                }
            }

            if first_pass {
                a.indgo[i] = pack_row_into_amem(a, g, cfg, nt_gotos[1..]) - 1;
            }
            more += 1;
            i += 1;
        }
        first_pass = false;
        if more == 0 { break; }
    }
}

fn resolve_shift_reduce(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&, row: i32[:], rule_id: i32, tok_id: i32, state_id: i32) {
    let rp = g.prods[rule_id].prec;
    let tp = g.tokens[tok_id].prec;
    if tp == 0 || rp == 0 {
        if cfg.has_v {
            format(outs.report, "\n", state_id, ": shift/reduce conflict (shift ", row[tok_id], "(", tp, "), red'n ", rule_id, "(", rp, ")) on ", g.sym_name(pool, tok_id));
        }
        a.sr_conflicts += 1;
        return;
    }
    let decision = if tp == rp {
        g.tokens[tok_id].assoc
    } else if tp > rp {
        Assoc.Right
    } else {
        Assoc.Left
    };
    match decision {
        NonAssoc => { row[tok_id] = ERRCODE; },
        Left => { row[tok_id] = -rule_id; },
        Right, None => {},
    }
}

fn write_state_report(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&, row: i32[:], state_id: i32, default_red: i32) {
    if g.err_decls.len > 0 {
        let base = state_id * a.st_stride;
        for k in 0..a.st_stride {
            a.st_actions[base + k] = row[k];
        }
        a.st_defact[state_id] = if default_red != 0 { -default_red } else { ERRCODE };
    }
    if !cfg.has_v { return; }

    format(outs.report, "\nstate ", state_id, "\n");
    for pp in a.pstate[state_id]..a.pstate[state_id + 1] {
        outs.report.push('\t');
        format_item(g, pool, a.statemem[pp].item, outs.report);
        outs.report.push('\n');
    }
    if a.state_kind[state_id] == StateKind.MustLookahead {
        for u in (a.pstate[state_id + 1] - a.pstate[state_id])..a.cwp {
            if a.wsets[u].item.first < 0 {
                outs.report.push('\t');
                format_item(g, pool, a.wsets[u].item, outs.report);
                outs.report.push('\n');
            }
        }
    }
    for tok in 0..g.ntokens() + 1 {
        let act = row[tok];
        if act == 0 { continue; }
        format(outs.report, "\n\t", g.sym_name(pool, tok), "  ");
        if act > 0 {
            if act == ACCEPTCODE { outs.report.append("accept"); }
            else if act == ERRCODE { outs.report.append("error"); }
            else { format(outs.report, "shift ", act); }
        } else {
            format(outs.report, "reduce ", -act, " (src line ", g.prods[-act].line, ")");
        }
    }
    if default_red != 0 {
        format(outs.report, "\n\t.  reduce ", default_red, " (src line ", g.prods[default_red].line, ")\n\n");
    } else {
        outs.report.append("\n\t.  error\n\n");
    }
    for nt in 1..g.nnonter() + 1 {
        let dst = row[g.ntokens() + nt];
        if dst != 0 {
            format(outs.report, "\t", g.sym_name(pool, nt + NTBASE), "  goto ", dst, "\n");
        }
    }
}

fn encode_state_actions(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&, row: i32[:], state_id: i32) {
    let ntok = g.ntokens();
    var default_red: i32 = 0;
    var best_count:  i32 = 0;
    for j in 0..ntok + 1 {
        if row[j] >= 0 || row[j] + default_red == 0 { continue; }
        let cand = -row[j];
        g.prods[cand].reduced = true;
        var count: i32 = 0;
        for p in 0..ntok + 1 {
            if row[p] + cand == 0 { count += 1; }
        }
        if count > best_count {
            default_red = cand;
            best_count = count;
        }
    }

    // Error recovery needs error default when `error` token shifts
    if row[2] > 0 {
        default_red = 0;
    }

    for p in 0..ntok + 1 {
        if row[p] + default_red == 0 {
            row[p] = 0;
        }
    }

    write_state_report(a, pool, g, cfg, outs, row, state_id, default_red);
    a.defact[state_id] = default_red;

    let o_off = a.opt_data.len as! i32;
    var exc_count: i32 = 0;
    var exc_off:   i32 = 0;
    for p: i32 in 0..ntok + 1 {
        var act = row[p];
        if act == 0 { continue; }
        if act < 0 {
            act = -act;
        } else if act == ACCEPTCODE {
            act = -1;
        } else if act == ERRCODE {
            act = 0;
        } else {
            a.opt_data.push(p);
            a.opt_data.push(act);
            a.shift_entries += 1;
            continue;
        }
        if exc_count == 0 {
            exc_off = a.exca.len as! i32;
        }
        exc_count += 1;
        a.exca.push(p);
        a.exca.push(act);
        a.exc_entries += 1;
    }
    if exc_count != 0 {
        a.defact[state_id] = -(exc_off + 2);
        a.exca.push(-2);
        a.exca.push(default_red);
    }
    a.opt_off[state_id] = o_off;
    a.opt_len[state_id] = (a.opt_data.len as! i32) - o_off;

    // Also populate row-deduplicated direct action & goto tables while compact
    if a.use_direct {
        let act_w = ntok + 1;
        let goto_w = g.nnonter() + 1;
        // 1. Action row: pure LR(0) default-reduce states need no row in dact
        if a.opt_len[state_id] == 0 && exc_count == 0 && default_red > 0 {
            a.dact_row[state_id] = -default_red;
        } else {
            var drow: i32[>..] = [];
            drow.resize(act_w, 0);
            var h: u64 = 14695981039346656037;
            for p: i32 in 0..act_w {
                let act = row[p];
                var v: i32 = 0;
                if act == 0 {
                    v = -default_red;
                } else if act < 0 {
                    v = act;
                } else if act == ACCEPTCODE {
                    v = 32767;
                } else if act == ERRCODE {
                    v = 0;
                } else {
                    v = act + 1;
                }
                drow[p] = v;
                h = (h ^ (v as! u64)) * 1099511628211;
            }
            var found: i32 = -1;
            let nrows = a.dact_hash.len;
            for r in 0..nrows {
                if a.dact_hash[r] != h { continue; }
                let off = (r as! i32) * act_w;
                var eq = true;
                for p in 0..act_w {
                    if a.dact[off + p] != drow[p] { eq = false; break; }
                }
                if eq { found = off; break; }
            }
            if found >= 0 {
                a.dact_row[state_id] = found;
            } else {
                let off = a.dact.len as! i32;
                a.dact_row[state_id] = off;
                a.dact_hash.push(h);
                for p in 0..act_w { a.dact.push(drow[p]); }
            }
        }
        // 2. Record sparse non-zero goto entries for don't-care overlapping packing
        let goff = a.dgoto_nt.len as! i32;
        var gh: u64 = 14695981039346656037;
        for nt: i32 in 1..goto_w {
            let dst = row[ntok + nt] as! u32;
            if dst != 0 {
                a.dgoto_nt.push(nt);
                a.dgoto_dst.push(dst);
                gh = (gh ^ (((nt as! u64) << 16) | dst)) * 1099511628211;
            }
        }
        a.dgoto_off[state_id] = goff;
        a.dgoto_cnt[state_id] = (a.dgoto_nt.len as! i32) - goff;
        a.dgoto_hash[state_id] = gh;
        if a.dact.len > 131072 {
            a.use_direct = false;
        }
    }
}

fn pack_direct_goto(a: Automaton&, g: Grammar&) {
    if !a.use_direct { return; }
    let goto_w = g.nnonter() + 1;
    // Bucket-sort states by descending non-zero goto count (first-fit decreasing)
    var order: i32[>..] = [];
    order.resize(a.nstate, 0);
    var buckets: i32[>..] = [];
    buckets.resize(goto_w + 1, 0);
    for s in 0..a.nstate {
        buckets[a.dgoto_cnt[s]] += 1;
    }
    var pos: i32 = 0;
    var c:   i32 = goto_w;
    while c >= 0 {
        let cnt = buckets[c];
        buckets[c] = pos;
        pos += cnt;
        c -= 1;
    }
    for s: i32 in 0..a.nstate {
        let cnt = a.dgoto_cnt[s];
        order[buckets[cnt]] = s;
        buckets[cnt] += 1;
    }

    var placed: i32[>..] = [];
    for s in order {
        let cnt = a.dgoto_cnt[s];
        if cnt == 0 {
            a.dgoto_row[s] = 0;
            continue;
        }
        let off_s = a.dgoto_off[s];
        let hs = a.dgoto_hash[s];
        // Reuse an identical already-placed sparse row
        var dup: i32 = -1;
        for ps in placed {
            if a.dgoto_cnt[ps] != cnt || a.dgoto_hash[ps] != hs { continue; }
            let off_p = a.dgoto_off[ps];
            var eq = true;
            for k in 0..cnt {
                if a.dgoto_nt[off_s + k] != a.dgoto_nt[off_p + k]
                    || a.dgoto_dst[off_s + k] != a.dgoto_dst[off_p + k] {
                    eq = false;
                    break;
                }
            }
            if eq { dup = ps; break; }
        }
        if dup >= 0 {
            a.dgoto_row[s] = a.dgoto_row[dup];
            continue;
        }
        // First-fit placement overlapping 0 (don't-care) or identical entries
        let first_nt = a.dgoto_nt[off_s];
        var base: i32 = 0;
        loop {
            var ok = true;
            for k in 0..cnt {
                let idx = base + a.dgoto_nt[off_s + k];
                if idx < a.dgoto.len {
                    let cur = a.dgoto[idx];
                    if cur != 0 && cur != a.dgoto_dst[off_s + k] {
                        ok = false;
                        break;
                    }
                }
            }
            if ok { break; }
            base += 1;
        }
        let last_nt = a.dgoto_nt[off_s + cnt - 1];
        let need = base + last_nt + 1;
        if need > a.dgoto.len {
            a.dgoto.resize(need, 0);
        }
        for k in 0..cnt {
            a.dgoto[base + a.dgoto_nt[off_s + k]] = a.dgoto_dst[off_s + k];
        }
        let _ = first_nt;
        a.dgoto_row[s] = base as! u32;
        placed.push(s);
    }
    if a.dgoto.len < goto_w {
        a.dgoto.resize(goto_w, 0);
    }
    if a.dact.len + a.dgoto.len > 131072 {
        a.use_direct = false;
    }
}

fn build_action_tables(a: Automaton&, bs: BitSets&, pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    a.opt_off.resize(a.nstate, 0);
    a.opt_len.resize(a.nstate, 0);
    a.use_direct = a.nstate < 32766;
    if a.use_direct {
        a.dact_row.resize(a.nstate, 0);
        a.dgoto_row.resize(a.nstate, 0);
        a.dgoto_off.resize(a.nstate, 0);
        a.dgoto_cnt.resize(a.nstate, 0);
        a.dgoto_hash.resize(a.nstate, 0);
    }
    let stride = g.ntokens() + g.nnonter() + 1;
    if g.err_decls.len > 0 {
        a.st_stride = stride;
        a.st_actions.resize(a.nstate * stride, 0);
        a.st_defact.resize(a.nstate, 0);
    }

    var row: i32[>..] = [];
    row.resize(stride, 0);
    let noset = bs.alloc();

    for i: i32 in 0..a.nstate {
        a.nolook = a.state_kind[i] != StateKind.MustLookahead;
        close_state(a, bs, g, i);

        a.nolook = true;
        fill_i32(row, stride, 0);
        for u in 0..a.cwp {
            var c = a.wsets[u].item.first;
            if c > 1 && c < NTBASE && row[c] == 0 {
                for v in u..a.cwp {
                    if c == a.wsets[v].item.first {
                        push_kernel_item(a, bs, g, a.wsets[v].item, noset);
                    }
                }
                row[c] = intern_state(a, bs, g, cfg, c);
            } else if c > NTBASE {
                c -= NTBASE;
                if row[c + g.ntokens()] == 0 {
                    row[c + g.ntokens()] = a.amem[a.indgo[i] + c];
                }
            }
        }
        if i == 1 {
            row[1] = ACCEPTCODE;
        }

        for u in 0..a.cwp {
            let c = a.wsets[u].item.first;
            if c > 0 { continue; }
            let red_rule = -c;
            let us = a.wsets[u].look;
            for k: i32 in 0..g.ntokens() + 1 {
                if !bs.has(us, k) { continue; }
                if row[k] == 0 {
                    row[k] = c;
                } else if row[k] < 0 {
                    if cfg.has_v {
                        format(outs.report, "\n ", i, ": reduce/reduce conflict  (red'ns ", -row[k], " and ", red_rule, ") on ", g.sym_name(pool, k));
                    }
                    if -row[k] > red_rule {
                        row[k] = -red_rule;
                    }
                    a.rr_conflicts += 1;
                } else {
                    resolve_shift_reduce(a, pool, g, cfg, outs, row, red_rule, k, i);
                }
            }
        }
        encode_state_actions(a, pool, g, cfg, outs, row, i);
    }
    pack_direct_goto(a, g);
}

fn build_goto_tables(a: Automaton&, g: Grammar&) {
    let nnt = g.nnonter() + 1;
    a.yypgo_off.resize(nnt, 0);
    a.yypgo_len.resize(nnt, 0);

    var reachable: bool[>..] = [];
    reachable.resize(nnt, false);
    var state_goto: i32[>..] = [];
    state_goto.resize(a.nstate, 0);

    for c: i32 in 1..nnt {
        for i in 0..nnt { reachable[i] = false; }
        reachable[c] = true;
        loop {
            var changed = false;
            for p: i32 in 0..g.nprod() {
                let first_nt = g.prod_sym(p, 1) - NTBASE;
                if first_nt >= 0 && reachable[first_nt] {
                    let lhs = g.prods[p].lhs;
                    if !reachable[lhs] {
                        reachable[lhs] = true;
                        changed = true;
                    }
                }
            }
            if !changed { break; }
        }

        fill_i32(state_goto, a.nstate, 0);
        for s in 0..a.nstate {
            for p in a.pstate[s]..a.pstate[s + 1] {
                let sym = a.statemem[p].item.first;
                if sym >= NTBASE && reachable[sym - NTBASE] {
                    state_goto[s] = a.amem[a.indgo[s] + c];
                    break;
                }
            }
        }

        // Choose most frequent destination as default goto
        var best:     i32 = -1;
        var best_cnt: i32 = 0;
        for j in 0..a.nstate {
            let dst = state_goto[j];
            if dst == 0 || dst == best { continue; }
            var cnt: i32 = 0;
            for k in j..a.nstate {
                if state_goto[k] == dst { cnt += 1; }
            }
            if cnt > best_cnt {
                best = dst;
                best_cnt = cnt;
            }
        }
        a.goto_saved += best_cnt - 1;

        let off = a.yypgo_data.len as! i32;
        for j: i32 in 0..a.nstate {
            if state_goto[j] != 0 && state_goto[j] != best {
                a.yypgo_data.push(j);
                a.yypgo_data.push(state_goto[j]);
                a.goto_entries += 1;
            }
        }
        if best == -1 { best = 0; }
        a.goto_entries += 1;
        a.yypgo_data.push(best);
        a.yypgo_off[c] = off;
        a.yypgo_len[c] = (a.yypgo_data.len as! i32) - off;
    }
}

fn check_unused_rules(pool: StrPool&, g: Grammar&, cfg: Config&, outs: Outputs&) {
    var unused: i32 = 0;
    for i: i32 in 1..g.nprod() {
        if !g.prods[i].reduced {
            var item_s: u8[>..] = [];
            format_item(g, pool, PItem { prod_id: i, off: 1, first: g.prod_sym(i, 1) }, item_s);
            if cfg.has_v {
                format(outs.report, "Rule not reduced: ", item_s, "\n");
            }
            print("rule ", item_s, " never reduced");
            unused += 1;
        }
    }
    if unused != 0 {
        print(unused, " rules never reduced");
    }
}

fn next_table_entry(state_prio: i32[:], goto_prio: i32[:]) -> i32 {
    var mx:   i32 = 0;
    var best: i32 = 0;
    for i: i32 in 1..(goto_prio.len as! i32) {
        if goto_prio[i] >= mx {
            mx = goto_prio[i];
            best = -i;
        }
    }
    for i: i32 in 0..(state_prio.len as! i32) {
        if state_prio[i] >= mx {
            mx = state_prio[i];
            best = i;
        }
    }
    return if mx == 0 { NOMORE } else { best };
}

fn place_goto(a: Automaton&, g: Grammar&, cfg: Config&, nt: i32) {
    let q_off = a.yypgo_off[nt];
    let nq = a.yypgo_len[nt] - 1;

    for p: i32 in 0..ACTSIZE {
        if a.amem[p] != 0 { continue; }
        var ok = true;
        var r: i32 = 0;
        while r < nq {
            let s = p + a.yypgo_data[q_off + r] + 1;
            if s > a.max_act {
                a.max_act = s;
                if a.max_act >= ACTSIZE { g.report_error(cfg, 0, "a array overflow"); }
            }
            if a.amem[s] != 0 { ok = false; break; }
            r += 2;
        }
        if !ok { continue; }

        a.amem[p] = a.yypgo_data[q_off + nq];
        if p > a.max_act { a.max_act = p; }
        r = 0;
        while r < nq {
            let s = p + a.yypgo_data[q_off + r] + 1;
            a.amem[s] = a.yypgo_data[q_off + r + 1];
            r += 2;
        }
        a.pgo[nt] = p;
        return;
    }
    g.report_error(cfg, 0, str("cannot place goto ", nt));
}

fn place_state(a: Automaton&, g: Grammar&, cfg: Config&, st: i32) {
    let q_off = a.opt_off[st];
    let nq = a.opt_len[st];

    var n = -a.max_offset;
    while n < ACTSIZE {
        var new_slots: i32 = 0;
        var ok = true;
        var r: i32 = 0;
        while r < nq {
            let s = a.opt_data[q_off + r] + n;
            if s < 0 || s >= ACTSIZE { ok = false; break; }
            if a.amem[s] == 0 {
                new_slots += 1;
            } else if a.amem[s] != a.opt_data[q_off + r + 1] {
                ok = false;
                break;
            }
            r += 2;
        }
        if !ok { n += 1; continue; }

        var dup_ok = true;
        for j in 0..a.nstate {
            if a.indgo[j] == n {
                if new_slots != 0 { dup_ok = false; break; }
                if nq == a.opt_len[j] {
                    a.indgo[st] = n;
                    return;
                }
                dup_ok = false;
                break;
            }
        }
        if !dup_ok { n += 1; continue; }

        r = 0;
        while r < nq {
            let s = a.opt_data[q_off + r] + n;
            if s > a.max_act { a.max_act = s; }
            if a.amem[s] != 0 && a.amem[s] != a.opt_data[q_off + r + 1] {
                g.report_error(cfg, 0, str("clobber of a array at ", s));
            }
            a.amem[s] = a.opt_data[q_off + r + 1];
            r += 2;
        }
        a.indgo[st] = n;
        return;
    }
    g.report_error(cfg, 0, str("failure to place state ", st));
}

fn pack_tables(a: Automaton&, g: Grammar&, cfg: Config&) {
    let nnt = g.nnonter() + 1;
    a.pgo.resize(nnt, 0);
    a.max_offset = 0;
    a.max_spread = 0;

    var state_prio: i32[>..] = [];
    state_prio.resize(a.nstate, 0);
    for i in 0..a.nstate {
        var lo: i32 = 32000;
        var hi: i32 = 0;
        let o_off = a.opt_off[i];
        let q = a.opt_len[i];
        var p: i32 = 0;
        while p < q {
            let v = a.opt_data[o_off + p];
            if v > hi { hi = v; }
            if v < lo { lo = v; }
            p += 2;
        }
        if lo <= hi && lo > a.max_offset { a.max_offset = lo; }
        state_prio[i] = q + 2 * hi;
        if hi > a.max_spread { a.max_spread = hi; }
    }

    var goto_prio: i32[>..] = [];
    goto_prio.resize(nnt, 0);
    for i in 1..nnt {
        var prio: i32 = 1;
        var hi:   i32 = 0;
        let o_off = a.yypgo_off[i];
        let q = a.yypgo_len[i] - 1;
        var p: i32 = 0;
        while p < q {
            prio += 2;
            let v = a.yypgo_data[o_off + p];
            if v > hi { hi = v; }
            p += 2;
        }
        goto_prio[i] = prio + 2 * hi;
        if hi > a.max_offset { a.max_offset = hi; }
    }

    fill_i32(a.amem, ACTSIZE, 0);
    a.max_act = 0;
    fill_i32(a.indgo, a.nstate, YYFLAG);

    loop {
        let idx = next_table_entry(state_prio, goto_prio);
        if idx == NOMORE { break; }
        if idx >= 0 {
            state_prio[idx] = 0;
            place_state(a, g, cfg, idx);
        } else {
            goto_prio[-idx] = 0;
            place_goto(a, g, cfg, -idx);
        }
    }
}

fn simulate_error_path(a: Automaton&, pool: StrPool&, g: Grammar&, cfg: Config&, line: i32, tok_off: i32, tok_len: i32) -> i32, i32 {
    var stack: i32[>..<] = [];
    var st:    i32       = 0;
    var i:     i32       = 0;
    var token: i32       = -1;

    loop {
        if token < 0 {
            let name = pool.get(g.err_toks[tok_off + i]);
            var found: i32 = -1;
            for k in 0..g.tokens.len {
                if pool.eq(g.tokens[k].name, name) { found = k as! i32; break; }
            }
            if found < 0 {
                for k in 0..g.nonterms.len {
                    if pool.eq(g.nonterms[k].name, name) { found = NTBASE + (k as! i32); break; }
                }
            }
            if found < 0 {
                g.report_error(cfg, line, str(name, " should have been defined earlier"));
            }
            token = found;
            i += 1;
        }
        let col = if token >= NTBASE { token - NTBASE + g.ntokens() } else { token };
        var action = a.st_actions[st * a.st_stride + col];
        if action == 0 {
            action = a.st_defact[st];
        }
        if action == ACCEPTCODE {
            g.report_error(cfg, line, "tokens are accepted");
            return st, token;
        }
        if action == ERRCODE {
            if token >= NTBASE {
                g.report_error(cfg, line, str("error at non-terminal token ", g.sym_name(pool, token)));
            }
            return st, token;
        }
        if action > 0 {
            stack.push(st);
            st = action;
            token = -1;
            continue;
        }
        let pid = -action;
        let rhs_len = g.prods[pid].len - 2;
        if rhs_len > 0 {
            st = stack[stack.len - rhs_len];
            stack.pop_n(rhs_len);
        }
        if token >= 0 { i -= 1; }
        token = g.prod_sym(pid, 0);
    }
}
