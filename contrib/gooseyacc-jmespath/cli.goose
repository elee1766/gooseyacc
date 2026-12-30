import std;
import os;
import gooseyacc_jmespath from ".";

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        var ast = gooseyacc_jmespath::JmAst { .. };
        let ok, _ = gooseyacc_jmespath::parse_jmespath(src, ast);
        exit(if ok && ast.roots.len == 1 { 0 } else { 1 });
    }

    for good in [
        "locations[?state == 'WA'].name | sort(@) | {WashingtonCities: join(', ', @)}",
        "people[?age > `20`].[name, age]",
        "sort_by(people, &age)[::-1].name",
        "foo.*.bar[0].\"baz\"[]",
    ] {
        var ast = gooseyacc_jmespath::JmAst { .. };
        let ok, _ = gooseyacc_jmespath::parse_jmespath(good, ast);
        assert(ok);
    }
    for bad in ["", "foo.1", "foo.[0]", "foo[abc]", "a{}", "foo || || bar", "foo[ ?a==`1`]"] {
        var ast = gooseyacc_jmespath::JmAst { .. };
        let ok, _ = gooseyacc_jmespath::parse_jmespath(bad, ast);
        assert(!ok);
    }
    print("jmespath smoke tests passed!");
}
