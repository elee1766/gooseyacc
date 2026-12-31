// Native gooseyacc: LALR(1) parser generator written in Goose, emitting Goose parsers.
import std;
import os;
import .types;
import .reader;
import .lalr;
import .emit;
import .scan;
import .pull;

fn usage() {
    write_stderr("usage: gooseyacc [-o output.goose] [-p prefix] [-v y.output] [-l] [-pull] [-fixed-stack] input.y\n");
    exit(1);
}

fn parse_cli(cfg: Config&) {
    cfg.out_path.append("y.goose");
    cfg.prefix.append("yy");
    cfg.v_path.append("y.output");
    cfg.has_v = true;

    let argv = args();
    for i in 1..argv.len {
        if i > 1 { cfg.cmdline.push(' '); }
        cfg.cmdline.append(argv[i]);
    }

    var i: i64 = 1;
    var got_in = false;
    while i < argv.len {
        let a = argv[i];
        if a == "-o" {
            guard i + 1 < argv.len else { usage(); }
            cfg.out_path.clear();
            cfg.out_path.append(argv[i + 1]);
            i += 2;
        } else if a == "-p" {
            guard i + 1 < argv.len else { usage(); }
            cfg.prefix.clear();
            cfg.prefix.append(argv[i + 1]);
            i += 2;
        } else if a == "-v" {
            guard i + 1 < argv.len else { usage(); }
            cfg.v_path.clear();
            cfg.v_path.append(argv[i + 1]);
            cfg.has_v = cfg.v_path.len > 0;
            i += 2;
        } else if a == "-l" {
            cfg.no_lines = true;
            i += 1;
        } else if a == "-pull" || a == "--pull" {
            cfg.emit_pull = true;
            i += 1;
        } else if a == "-fixed-stack" || a == "--fixed-stack" {
            cfg.fixed_stack = true;
            i += 1;
        } else if a == "-h" || a == "--help" {
            usage();
        } else if a.len > 0 && a[0] == '-' {
            write_stderr(str("unknown flag: ", a, "\n"));
            usage();
        } else {
            guard !got_in else { usage(); }
            cfg.infile.append(a);
            got_in = true;
            i += 1;
        }
    }
    guard got_in else { usage(); }
}

fn main() {
    var cfg = Config { .. };
    var pool = StrPool { .. };
    var gram = Grammar { .. };
    var outs = Outputs { .. };
    var reader = Reader { .. };
    var bs = BitSets { .. };
    var auto = Automaton { .. };

    parse_cli(cfg);

    guard read_file(cfg.infile, reader.src) else {
        write_stderr(str("error opening ", cfg.infile, "\n"));
        exit(1);
    }

    read_grammar(reader, pool, gram, cfg, outs);

    bs.stride = (gram.ntokens() + 32) / 32;
    build_nonterm_prods(auto, pool, gram, cfg);
    compute_nullable(auto, pool, gram, cfg);
    compute_first_sets(auto, bs, gram);

    generate_states(auto, bs, gram, cfg);
    build_action_tables(auto, bs, pool, gram, cfg, outs);
    emit_exca_and_private(auto, cfg, outs);
    build_goto_tables(auto, gram);

    check_unused_rules(pool, gram, cfg, outs);
    emit_summary(auto, gram, cfg, outs);

    pack_tables(auto, gram, cfg);
    emit_packed_tables(auto, gram, cfg, outs);
    emit_opt_summary(auto, cfg, outs);
    emit_other_tables(auto, pool, gram, cfg, outs);
    emit_scan_module(pool, gram, cfg, outs);
    if cfg.emit_pull {
        emit_pull_cursor(auto, bs, pool, gram, cfg, outs);
    }

    guard write_file(cfg.out_path, outs.out) else {
        write_stderr(str("error writing ", cfg.out_path, "\n"));
        exit(1);
    }
    if cfg.has_v {
        guard write_file(cfg.v_path, outs.report) else {
            write_stderr(str("error writing ", cfg.v_path, "\n"));
            exit(1);
        }
    }
}
