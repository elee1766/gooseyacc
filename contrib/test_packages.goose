// Integration test importing all 9 pre-compiled contrib Goose packages simultaneously
// alongside stdlib `json` to verify zero namespace or symbol collisions.
import std;
import json;
import gooseyacc_json     from "./gooseyacc-json";
import gooseyacc_json5    from "./gooseyacc-json5";
import gooseyacc_jmespath from "./gooseyacc-jmespath";
import gooseyacc_toml     from "./gooseyacc-toml";
import gooseyacc_graphql  from "./gooseyacc-graphql";
import gooseyacc_wat      from "./gooseyacc-wat";
import gooseyacc_lua      from "./gooseyacc-lua";
import gooseyacc_c        from "./gooseyacc-c";
import gooseyacc_pgsql    from "./gooseyacc-pgsql";

struct Point { x: i64, y: i64 }

fn main() {
    // 1. gooseyacc_json (coexists with stdlib `json`)
    var std_out: u8[>..] = [];
    json::format_string(std_out, "ok");
    assert(std_out == "\"ok\"");
    let pt, jok, _ = gooseyacc_json::from_json<Point>("{\"x\":10,\"y\":20}");
    assert(jok && pt.x == 10 && pt.y == 20);
    assert(gooseyacc_json::validate_pull("[1, true, null, \"hi\"]"));

    // 2. gooseyacc_json5
    var j5 = gooseyacc_json5::J5Doc { .. };
    let j5ok, _ = gooseyacc_json5::parse_json5("{ a: 0xFF, /* ok */ }", j5);
    assert(j5ok && j5.roots.len == 1);

    // 3. gooseyacc_jmespath
    var jm = gooseyacc_jmespath::JmAst { .. };
    let jmok, _ = gooseyacc_jmespath::parse_jmespath("people[?age > `20`].name", jm);
    assert(jmok && jm.roots.len == 1);

    // 4. gooseyacc_toml
    var td = gooseyacc_toml::TomlDoc { .. };
    var tj: u8[>..] = [];
    let tok, _ = gooseyacc_toml::parse_toml("[pkg]\nname = \"gooseyacc\"\n", td, tj, true);
    assert(tok && tj.len > 0);

    // 5. gooseyacc_graphql
    var gd = gooseyacc_graphql::GqlDoc { .. };
    let gok, _ = gooseyacc_graphql::parse_graphql("query Q($id: ID!) { user(id: $id) { name } }", gd);
    assert(gok);

    // 6. gooseyacc_wat (both LALR and -pull)
    var wd = gooseyacc_wat::WatDoc { .. };
    let wok1, _ = gooseyacc_wat::parse_wat("(module (func (nop)))", wd);
    let wok2, _ = gooseyacc_wat::parse_wat_pull("(module (func (nop)))");
    assert(wok1 && wok2);

    // 7. gooseyacc_lua
    var ld = gooseyacc_lua::LuaDoc { .. };
    let lok, _ = gooseyacc_lua::parse_lua("local x <const> = 1 + 2; return x", ld);
    assert(lok);

    // 8. gooseyacc_c
    var cd = gooseyacc_c::CDoc { .. };
    let cok, _ = gooseyacc_c::parse_c("typedef int T; T add(T a, T b) { return a + b; }", cd);
    assert(cok && cd.funcs == 1);

    // 9. gooseyacc_pgsql
    var pd = gooseyacc_pgsql::PgAst { .. };
    let pok, _ = gooseyacc_pgsql::parse_one("SELECT id, name FROM users WHERE active IS TRUE ORDER BY id DESC LIMIT 5", pd);
    assert(pok && pd.stmts.len == 1);

    print("all 9 contrib Goose packages imported and verified together!");
}
