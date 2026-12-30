import std;
import os;
import gooseyacc_pgsql from ".";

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
            var ctx = gooseyacc_pgsql::PgAst { .. };
            let ok, _ = gooseyacc_pgsql::parse_one(sql, ctx);
            assert(ok);
            total_nodes += ctx.nodes.len;
            for p in 0..job.walk_passes {
                checksum += gooseyacc_pgsql::walk_ast(ctx, p);
            }
            total_queries += 1;
        }
    }
    qput(ParRes { queries: total_queries, nodes: total_nodes, checksum: checksum });
}

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var sql: u8[>..] = [];
        guard read_file(argv[2], sql) else {
            write_stderr("cannot read sql file\n");
            exit(2);
        }
        var ctx = gooseyacc_pgsql::PgAst { .. };
        let ok, err = gooseyacc_pgsql::parse_one(sql, ctx);
        if !ok {
            write_stderr(str(err, "\n"));
            exit(1);
        }
        exit(0);
    }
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

        var batch = gooseyacc_pgsql::PgAst { .. };
        let tp0 = clock_ns();
        for r in iters {
            for q in 0..q_starts.len {
                let sql = corpus[q_starts[q]..q_ends[q]];
                let ok, _ = gooseyacc_pgsql::parse_one(sql, batch);
                assert(ok);
            }
        }
        let tp1 = clock_ns();

        var s_chk: u64 = 0;
        for p in 0..walk_passes {
            for r in batch.stmts {
                s_chk += gooseyacc_pgsql::walk_expr(r, p);
            }
        }
        let ts1 = clock_ns();

        var out: u64[>..] = [];
        out.resize(batch.stmts.len, 0);
        for p in 0..walk_passes {
            gooseyacc_pgsql::par_walk_pass(batch.stmts[..], out[..], p);
        }
        var p_chk: u64 = 0;
        for v in out { p_chk += v; }
        let tw1 = clock_ns();
        assert(s_chk == p_chk);

        let ts_save0 = clock_ns();
        var image: u8[>..] = batch.nodes.to_bytes();
        let ts_save1 = clock_ns();
        var loaded, ok = from_bytes<gooseyacc_pgsql::Expr..[>..]>(image);
        let ts_load1 = clock_ns();
        assert(ok && loaded.len == batch.nodes.len);

        image[image.len - 2] = image[image.len - 2] ^ 0x7F;
        var bad, bok = from_bytes<gooseyacc_pgsql::Expr..[>..]>(image);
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

        var single_bytes: i64 = 0;
        for q in 0..q_starts.len {
            var wctx = gooseyacc_pgsql::PgAst { .. };
            let sql = corpus[q_starts[q]..q_ends[q]];
            single_bytes += sql.len;
            let ok, err = gooseyacc_pgsql::parse_one(sql, wctx);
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
                var ctx = gooseyacc_pgsql::PgAst { .. };
                let ok, _ = gooseyacc_pgsql::parse_one(sql, ctx);
                assert(ok);
                total_nodes += ctx.nodes.len;
                if do_walk {
                    for p in 0..walk_passes {
                        checksum += gooseyacc_pgsql::walk_ast(ctx, p);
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
        var ctx = gooseyacc_pgsql::PgAst { .. };
        let ok, err = gooseyacc_pgsql::parse_one(q, ctx);
        if !ok {
            print("FAIL test ", idx, ": ", err);
            exit(1);
        }
        sum_nodes += ctx.nodes.len;
        sum_bytes += bytes_of(ctx.nodes).len;
        var img: u8[>..] = ctx.nodes.to_bytes();
        var loaded, lok = from_bytes<gooseyacc_pgsql::Expr..[>..]>(img);
        assert(lok && loaded.len == ctx.nodes.len);
        let _ = gooseyacc_pgsql::simd_count_semis(q);
        sum_chk += gooseyacc_pgsql::walk_ast(ctx, 0);
    }
    print("pg smoke tests passed! 6/6 complex queries parsed, total AST nodes=", sum_nodes, " bytes=", sum_bytes, " checksum=", sum_chk);
}
