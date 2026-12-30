import std;
import os;
import gooseyacc_lua from ".";

fn assert_ok(src: const u8[:]) {
    var d = gooseyacc_lua::LuaDoc { .. };
    let ok, err = gooseyacc_lua::parse_lua(src, d);
    if !ok {
        write_stderr(str("expected valid Lua, got error: ", err, "\n"));
        assert(false);
    }
}

fn assert_bad(src: const u8[:]) {
    var d = gooseyacc_lua::LuaDoc { .. };
    let ok, _ = gooseyacc_lua::parse_lua(src, d);
    assert(!ok);
}

fn main() {
    let argv = args();
    if argv.len >= 3 && argv[1] == "--validate" {
        var src: u8[>..] = [];
        guard read_file(argv[2], src) else { write_stderr("cannot read file\n"); exit(2); }
        var d = gooseyacc_lua::LuaDoc { .. };
        let ok, err = gooseyacc_lua::parse_lua(src, d);
        if !ok {
            write_stderr(str(err, "\n"));
            exit(1);
        }
        exit(0);
    }

    assert_ok("#!/usr/bin/env lua\nlocal x <const>, y <close> = 0x1.fp+3, setmetatable({}, { __close = function() end })\nfor i = 1, 10, 2 do if i // 2 == 1 then goto done end end\n::done::\nreturn x ~ y, [=[long [[string]]]=]\n");
    assert_ok("local a = 2 ^ -3; f'hi' { [1] = 2; a = 3, }\n");
    assert_bad("local a = 1 +");
    assert_bad("f() = 1");
    assert_bad("x + 1");
    assert_bad("local x = [=[unclosed]");
    print("lua smoke tests passed!");
}
