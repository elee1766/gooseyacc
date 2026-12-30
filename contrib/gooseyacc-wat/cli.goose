import std;
import os;
import gooseyacc_wat from ".";

fn assert_ok(src: const u8[:]) {
    var d = gooseyacc_wat::WatDoc { .. };
    let ok1, e1 = gooseyacc_wat::parse_wat(src, d);
    let ok2, e2 = gooseyacc_wat::parse_wat_pull(src);
    if !ok1 || !ok2 {
        write_stderr(str("expected valid WAT, lalr=", e1, " pull=", e2, "\n"));
        assert(false);
    }
}

fn assert_bad(src: const u8[:]) {
    var d = gooseyacc_wat::WatDoc { .. };
    let ok1, _ = gooseyacc_wat::parse_wat(src, d);
    let ok2, _ = gooseyacc_wat::parse_wat_pull(src);
    assert(!ok1 && !ok2);
}

fn main() {
    let argv = args();
    if argv.len >= 3 && (argv[1] == "--validate" || argv[1] == "--validate-pull") {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        if argv[1] == "--validate" {
            var d = gooseyacc_wat::WatDoc { .. };
            let ok, err = gooseyacc_wat::parse_wat(src, d);
            if !ok { write_stderr(str(err, "\n")); exit(1); }
            exit(0);
        } else {
            let ok, err = gooseyacc_wat::parse_wat_pull(src);
            if !ok { write_stderr(str(err, "\n")); exit(1); }
            exit(0);
        }
    }

    assert_ok("(module (func $add (export \"add\") (param i32 i32) (result i32) (i32.add (local.get 0) (local.get 1))))");
    assert_ok("(; outer (; nested ;) comment ;) ;; line comment\n(module (@custom \"meta\" 1 2 [3]) (func $\"hi\\u{21}\" (nop)))");
    assert_bad("(module (func)");
    assert_bad("(; unclosed (; comment ;)");
    assert_bad("(module (func (export \"bad\\z\")))");
    assert_bad("(module (func ,))");
    print("wat smoke tests passed!");
}
