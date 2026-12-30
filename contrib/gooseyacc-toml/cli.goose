import std;
import os;
import gooseyacc_toml from ".";

fn assert_bad(s: const u8[:]) {
    var bd = gooseyacc_toml::TomlDoc { .. };
    var bj: u8[>..] = [];
    let bok, _ = gooseyacc_toml::parse_toml(s, bd, bj, false);
    assert(!bok);
}

fn main() {
    let argv = args();
    if argv.len >= 3 && (argv[1] == "--validate" || argv[1] == "--to-json") {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        var doc = gooseyacc_toml::TomlDoc { .. };
        var jout: u8[>..] = [];
        let want_json = argv[1] == "--to-json";
        let ok, err = gooseyacc_toml::parse_toml(src, doc, jout, want_json);
        if !ok {
            write_stderr(str(err, "\n"));
            exit(1);
        }
        if want_json {
            write_stdout(jout);
            write_stdout("\n");
        }
        exit(0);
    }

    let sample = "title = \"TOML Example\"\n[owner]\nname = \"Tom\"\ndob = 1979-05-27T07:32:00-08:00\n[[products]]\nname = \"Hammer\"\nsku = 738594937\n[[products]]\nname = \"Nail\"\nsku = 284758393\nmeta = { color = 'gray', sizes = [1, 2, 3,] }\n";
    var doc = gooseyacc_toml::TomlDoc { .. };
    var jout: u8[>..] = [];
    let ok, _ = gooseyacc_toml::parse_toml(sample, doc, jout, true);
    assert(ok && jout.len > 0);
    let nvals = doc.vals.len;

    assert_bad("a = 1\na = 2\n");
    assert_bad("[a]\nb = 1\n[a]\nc = 2\n");
    assert_bad("a = { b = 1 }\na.c = 2\n");
    assert_bad("d = 2021-02-29\n");
    assert_bad("x = 01\n");
    print("toml smoke tests passed! vals=", nvals);
}
