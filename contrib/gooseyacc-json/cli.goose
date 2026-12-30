import std;
import os;
import gooseyacc_json from ".";

// --- Example domain structs for typed decoding smoke tests ---

enum Side { Buy, Sell }
fn gooseyacc_json::decode_val(src: const u8[:], v: const gooseyacc_json::Json..&, out: Side&, err: u8[>..]&) -> bool { gooseyacc_json::decode_enum(src, v, out, err) }
fn gooseyacc_json::pull_val(src: const u8[:], p: gooseyacc_json::JsPull<gooseyacc_json::JsonLexer>&, out: Side&, err: u8[>..]&) -> bool { gooseyacc_json::pull_enum(src, p, out, err) }

struct User {
    uid: const u8[:] = "",
    tier: u8[..16] = "free",
    verified: bool = false,
    score: f64,
    email: u8[>..] = [],
}

struct Fill {
    tx: i64,
    fee: f64 = 0.0,
    maker: bool = false,
}
fn gooseyacc_json::decode_val(src: const u8[:], v: const gooseyacc_json::Json..&, out: Fill[>..]&, err: u8[>..]&) -> bool { gooseyacc_json::decode_array(src, v, out, err) }
fn gooseyacc_json::pull_val(src: const u8[:], p: gooseyacc_json::JsPull<gooseyacc_json::JsonLexer>&, out: Fill[>..]&, err: u8[>..]&) -> bool { gooseyacc_json::pull_array(src, p, out, err) }

root struct Order {
    symbol: const u8[:] = "",
    side: Side = Side.Buy,
    price: f64,
    qty: f64,
    user: User,
    fills: Fill[>..] = [],
    flags: i32[>..] = [],
}

fn run_serde_tests() {
    // 1. 1-pass zero-DOM value-returning decode (including unknown nested field skipped via js_skip_value!)
    let u, uok, uerr = gooseyacc_json::from_json<User>("{\"uid\":\"usr_001\",\"extra\":{\"nested\":[1,true,null]},\"email\":\"a\\u0040b.com\",\"verified\":true,\"score\":98.5}");
    assert(uok && uerr.len == 0);
    assert(u.uid == "usr_001" && u.email == "a@b.com" && u.tier == "free" && u.verified && u.score == 98.5);

    // 2. 1-pass zero-DOM in-place decode into `root struct` (nested struct, enum, struct array, primitive array)
    let payload = "{\"symbol\":\"BTC-USD\",\"side\":\"Sell\",\"price\":95420.5,\"qty\":1.25,\"user\":{\"uid\":\"usr_001\",\"email\":\"a@b.com\",\"verified\":true,\"score\":98.5},\"fills\":[{\"tx\":101,\"fee\":0.0005,\"maker\":true},{\"tx\":102,\"fee\":0.0012}],\"flags\":[1,0,-5,42]}";
    var ord = Order { price: 0.0, qty: 0.0, user: gooseyacc_json::default_or_zero<User>() };
    let ok, err = gooseyacc_json::from_json(payload, ord);
    assert(ok && err.len == 0);
    assert(ord.symbol == "BTC-USD" && ord.side == Side.Sell && ord.price == 95420.5);
    assert(ord.user.uid == "usr_001" && ord.user.tier == "free" && ord.user.score == 98.5);
    assert(ord.fills.len == 2 && ord.fills[0].tx == 101 && ord.fills[1].tx == 102 && !ord.fills[1].maker);
    assert(ord.flags.len == 4 && ord.flags[0] == 1 && ord.flags[2] == -5 && ord.flags[3] == 42);

    // 3. Also verify LALR DOM -> `from_dom` produces identical results
    var doc = gooseyacc_json::JsonDoc { .. };
    let dok, _ = gooseyacc_json::parse_json(payload, doc);
    assert(dok);
    var ord_dom = Order { price: 0.0, qty: 0.0, user: gooseyacc_json::default_or_zero<User>() };
    let dmok, dmerr = gooseyacc_json::from_dom(payload, doc, ord_dom);
    assert(dmok && dmerr.len == 0 && ord_dom.symbol == ord.symbol && ord_dom.fills.len == 2 && ord_dom.flags.len == 4);

    // 4. Missing required fields, bad enum variants, and trailing input fail cleanly
    let bad_u, ok2, err2 = gooseyacc_json::from_json<User>("{\"uid\":\"usr_002\"}");
    assert(!ok2 && err2 == "missing required field 'score'");
    var bad_ord = Order { price: 0.0, qty: 0.0, user: gooseyacc_json::default_or_zero<User>() };
    let ok3, err3 = gooseyacc_json::from_json("{\"price\":1.0,\"qty\":2.0,\"user\":{\"score\":1.0},\"fills\":[{\"fee\":0.1}]}", bad_ord);
    assert(!ok3 && err3 == "missing required field 'tx' (in field 'fills')");
    let ok4, err4 = gooseyacc_json::from_json("{\"side\":\"Hold\",\"price\":1.0,\"qty\":2.0,\"user\":{\"score\":1.0}}", bad_ord);
    assert(!ok4 && err4 == "unknown enum variant (in field 'side')");
}

fn main() {
    let argv = args();
    if argv.len >= 3 && (argv[1] == "--validate" || argv[1] == "--validate-pull") {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else {
            write_stderr("cannot read json file\n");
            exit(2);
        }
        if argv[1] == "--validate" {
            var doc = gooseyacc_json::JsonDoc { .. };
            let ok, _ = gooseyacc_json::parse_json(src, doc);
            exit(if ok && doc.roots.len == 1 { 0 } else { 1 });
        } else {
            exit(if gooseyacc_json::validate_pull(src) { 0 } else { 1 });
        }
    }
    if argv.len >= 3 && (argv[1] == "--bench" || argv[1] == "--walk") {
        let do_walk = argv[1] == "--walk";
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else {
            write_stderr("cannot read json file\n");
            exit(1);
        }
        var iters: i64 = 100;
        if argv.len >= 4 {
            let v, ok = parse_int(argv[3]);
            if ok { iters = v; }
        }
        var wdoc = gooseyacc_json::JsonDoc { .. };
        let wok, werr = gooseyacc_json::parse_json(src, wdoc);
        if !wok {
            write_stderr(str("parse failed: ", werr, "\n"));
            exit(1);
        }
        let dom_bytes = bytes_of(wdoc.nodes).len;
        let dom_nodes = wdoc.nodes.len;

        let t0 = clock_ns();
        var total_nodes: i64 = 0;
        var checksum: u64 = 0;
        for r in iters {
            var doc = gooseyacc_json::JsonDoc { .. };
            let ok, _ = gooseyacc_json::parse_json(src, doc);
            assert(ok);
            total_nodes += doc.nodes.len;
            if do_walk && doc.roots.len > 0 {
                checksum += gooseyacc_json::walk_json(doc.roots[0]);
            }
        }
        let dt_ns = clock_ns() - t0;
        let dt_ms = dt_ns / 1000000.0;
        let total_mb = (src.len * iters) / (1024.0 * 1024.0);
        print("gooseyacc_json: iters=", iters, " nodes=", dom_nodes,
              " dom_bytes=", dom_bytes, " B/node=", (dom_bytes as f64) / dom_nodes,
              " checksum=", checksum, " time_ms=", dt_ms,
              " MB/s=", (total_mb * 1000.0) / dt_ms);
        return;
    }

    // Smoke tests
    let sample = "{\"name\":\"gooseyacc\",\"version\":2026,\"pi\":3.14159,\"ok\":true,\"none\":null,\"tags\":[\"lalr\",\"fast\",\"escaped\\n\\\"ok\\\"\",\"\\u0041\"],\"nested\":{\"a\":[1,-2,0,123456789],\"empty_obj\":{},\"empty_arr\":[]}}";
    var doc = gooseyacc_json::JsonDoc { .. };
    let ok, err = gooseyacc_json::parse_json(sample, doc);
    assert(ok);
    assert(doc.roots.len == 1);
    let chk = gooseyacc_json::walk_json(doc.roots[0]);

    // Verified zero-copy to_bytes -> from_bytes round-trip + tamper rejection
    var img: u8[>..] = doc.nodes.to_bytes();
    var loaded, lok = from_bytes<gooseyacc_json::Json..[>..]>(img);
    assert(lok && loaded.len == doc.nodes.len);
    img[img.len - 2] = img[img.len - 2] ^ 0x7F;
    var bad, bok = from_bytes<gooseyacc_json::Json..[>..]>(img);
    assert(!bok && bad.len == 0);

    // Invalid JSON must be rejected
    var bad_doc = gooseyacc_json::JsonDoc { .. };
    let ok2, err2 = gooseyacc_json::parse_json("{\"a\": [1, 2,]}", bad_doc);
    assert(!ok2);
    for bad_case in ["", "01", "-01", "1.", ".5", "1e", "\"a\nb\"", "\"a\tb\"", "{\"a\":1", "[1,2", "\xEF\xBB\xBF{}", "1 2"] {
        var d = gooseyacc_json::JsonDoc { .. };
        let ok_l, _ = gooseyacc_json::parse_json(bad_case, d);
        assert(!ok_l);
        assert(!gooseyacc_json::validate_pull(bad_case));
    }
    for good_case in ["null", "true", "false", "0", "-0", "1e-400", "1e500", "\"\\uD83D\\uDE00\"", "[[[]]]"] {
        var d = gooseyacc_json::JsonDoc { .. };
        let ok_l, _ = gooseyacc_json::parse_json(good_case, d);
        assert(ok_l);
        assert(gooseyacc_json::validate_pull(good_case));
    }

    // Typed serde-style struct decoding tests
    run_serde_tests();

    print("json smoke tests passed! nodes=", doc.nodes.len, " bytes=", bytes_of(doc.nodes).len,
          " checksum=", chk, " err=", err2);
}
