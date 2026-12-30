import std;
import os;
import gooseyacc_c from ".";

fn assert_ok(src: const u8[:]) {
    var d = gooseyacc_c::CDoc { .. };
    let ok, err = gooseyacc_c::parse_c(src, d);
    if !ok {
        write_stderr(str("expected valid C, got error: ", err, "\n"));
        assert(false);
    }
}

fn assert_bad(src: const u8[:]) {
    var d = gooseyacc_c::CDoc { .. };
    let ok, _ = gooseyacc_c::parse_c(src, d);
    assert(!ok);
}

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        var d = gooseyacc_c::CDoc { .. };
        let ok, err = gooseyacc_c::parse_c(src, d);
        if !ok {
            write_stderr(str(err, "\n"));
            exit(1);
        }
        exit(0);
    }

    assert_ok("typedef struct { int x; int y; } Point; Point p = { .x = 1, .y = 2 }; int main(void) { Point *q = &p; int a = (int)(q->x); return a; }");
    assert_ok("typedef int T; int f(int *p) { int x = (T)*p; { int T = 3; return T * x; } }");
    assert_ok("int (*apply(int (*fn)(int, int), int a, int b))(int) { for (int i = 0; i < a; i++) b += fn(i, b); return (int (*)(int))0; }");
    assert_ok("_Static_assert(sizeof(int) >= 2, \"int size\"); int g(int x) { return _Generic(x, int: 1, default: 0); }");
    assert_bad("int main(void) { return 1 + ; }");
    assert_bad("struct { int a; ");
    assert_bad("int f(void) { if (1) return 1; else }");
    print("c smoke tests passed!");
}
