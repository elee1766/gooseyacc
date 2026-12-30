import std;
import os;
import gooseyacc_json5 from ".";

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        var doc = gooseyacc_json5::J5Doc { .. };
        let ok, _ = gooseyacc_json5::parse_json5(src, doc);
        exit(if ok && doc.roots.len == 1 { 0 } else { 1 });
    }

    let sample = "{ /* comment */ unquoted: 'hello \\'world\\'', hex: 0xDEAD, trailing: [1, .5, 5., +Infinity, -NaN,], }";
    var doc = gooseyacc_json5::J5Doc { .. };
    let ok, _ = gooseyacc_json5::parse_json5(sample, doc);
    assert(ok && doc.roots.len == 1);

    for bad in ["", "010", "0x", "1e2.3", "[1 2]", "{10x: 1}", "/* unterminated", "\"line\nbreak\""] {
        var bd = gooseyacc_json5::J5Doc { .. };
        let bok, _ = gooseyacc_json5::parse_json5(bad, bd);
        assert(!bok);
    }
    print("json5 smoke tests passed! nodes=", doc.nodes.len);
}
