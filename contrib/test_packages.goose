// Integration test importing all 10 pre-compiled contrib Goose packages simultaneously
// alongside stdlib `json` to verify zero namespace/symbol collisions, navigable ASTs,
// enum tags, zero mutable globals, and `to_bytes` / `from_bytes` binary serialization.
import std;
import json;
import gooseyacc_json from "./gooseyacc-json";
import gooseyacc_json5 from "./gooseyacc-json5";
import gooseyacc_jmespath from "./gooseyacc-jmespath";
import gooseyacc_toml from "./gooseyacc-toml";
import gooseyacc_graphql from "./gooseyacc-graphql";
import gooseyacc_wat from "./gooseyacc-wat";
import gooseyacc_lua from "./gooseyacc-lua";
import gooseyacc_c from "./gooseyacc-c";
import gooseyacc_pgsql from "./gooseyacc-pgsql";
import gooseyacc_graphviz from "./gooseyacc-graphviz";
import gooseyacc_goose from "./gooseyacc-goose";

struct Point { x: i64, y: i64 }

fn main() {
    // 1. gooseyacc_json (coexists with stdlib `json`, DOM helpers + from_bytes + -pull + const for)
    var std_out: u8[>..] = [];
    json::format_string(std_out, "ok");
    assert(std_out == "\"ok\"");
    let pt, jok, _ = gooseyacc_json::from_json<Point>("{\"x\":10,\"y\":20}");
    assert(jok && pt.x == 10 && pt.y == 20);
    assert(gooseyacc_json::validate_pull("[1, true, null, \"hi\"]"));
    let jsrc = "{\"name\":\"goose\",\"nums\":[10,20,30]}";
    var jdoc = gooseyacc_json::JsonDoc { .. };
    let jdok, _ = gooseyacc_json::parse_json(jsrc, jdoc);
    assert(jdok);
    let jr = gooseyacc_json::json_root(jdoc);
    assert(jr != null);
    if jr {
        let nm = gooseyacc_json::json_get(jsrc, jr, "name");
        assert(nm != null);
        if nm { assert(gooseyacc_json::json_str(jsrc, nm) == "goose"); }
        let nums = gooseyacc_json::json_get(jsrc, jr, "nums");
        assert(nums != null);
        if nums {
            let n1 = gooseyacc_json::json_at(nums, 1);
            assert(n1 != null);
            if n1 { assert(match n1 { Int &x => x.v == 20, _ => false }); }
        }
    }
    let jrest, jrok = from_bytes<gooseyacc_json::Json..[>..]>(to_bytes(jdoc.nodes));
    assert(jrok && jrest.len == jdoc.nodes.len);
    var jw: u64[1] = [0];
    gooseyacc_json::par_walk_json(jdoc.roots, jw);
    assert(jw[0] > 0);
    let ndok, ndcnt = gooseyacc_json::validate_lines_par("{\"a\":1}\n[1,2,3]\ntrue\n\"hello\"\n");
    assert(ndok && ndcnt == 4);
    let ndbad, _ = gooseyacc_json::validate_lines_par("{\"a\":1}\n[bad]\n");
    assert(!ndbad);

    // 2. gooseyacc_json5 (DOM helpers + checkfree walk + from_bytes)
    let j5src = "{ a: 0xFF, /* ok */ name: 'goose' }";
    var j5 = gooseyacc_json5::J5Doc { .. };
    let j5ok, _ = gooseyacc_json5::parse_json5(j5src, j5);
    assert(j5ok && j5.roots.len == 1);
    let j5r = gooseyacc_json5::j5_root(j5);
    assert(j5r != null);
    if j5r {
        assert(gooseyacc_json5::walk_json5(j5r) > 0);
        let av = gooseyacc_json5::j5_get(j5src, j5r, "a");
        assert(av != null);
        if av { assert(gooseyacc_json5::j5_span(j5src, av) == "0xFF"); }
    }
    let j5rest, j5rok = from_bytes<gooseyacc_json5::J5Node..[>..]>(to_bytes(j5.nodes));
    assert(j5rok && j5rest.len == j5.nodes.len);
    var j5w: u64[1] = [0];
    gooseyacc_json5::par_walk_json5(j5.roots, j5w);
    assert(j5w[0] > 0);

    // 3. gooseyacc_jmespath (typed JmUnaryOp/JmBinOp + full child links + checkfree walk + from_bytes)
    let jmsrc = "people[?age > `20`].{n: name, args: length(@)}";
    var jm = gooseyacc_jmespath::JmAst { .. };
    let jmok, _ = gooseyacc_jmespath::parse_jmespath(jmsrc, jm);
    assert(jmok && jm.roots.len == 1 && gooseyacc_jmespath::walk_jmespath(jm.roots[0]) > 0);
    let jmrest, jmrok = from_bytes<gooseyacc_jmespath::JmNode..[>..]>(to_bytes(jm.nodes));
    assert(jmrok && jmrest.len == jm.nodes.len);
    var jmw: u64[1] = [0];
    gooseyacc_jmespath::par_walk_jmespath(jm.roots, jmw);
    assert(jmw[0] > 0);

    // 4. gooseyacc_toml (zero globals + enum ValKind/TableKind/LexMode + navigation helpers)
    var td = gooseyacc_toml::TomlDoc { .. };
    var tj: u8[>..] = [];
    let tok, _ = gooseyacc_toml::parse_toml("[pkg]\nname = \"gooseyacc\"\n", td, tj, true);
    assert(tok && tj.len > 0);
    let pkg_id = gooseyacc_toml::toml_get(td, gooseyacc_toml::toml_root(td), "pkg");
    assert(pkg_id >= 0 && gooseyacc_toml::toml_kind(td, pkg_id) == gooseyacc_toml::ValKind.Table);
    let nm_id = gooseyacc_toml::toml_get(td, pkg_id, "name");
    assert(nm_id >= 0 && gooseyacc_toml::toml_kind(td, nm_id) == gooseyacc_toml::ValKind.Str);
    assert(gooseyacc_toml::toml_str(td, nm_id) == "gooseyacc");

    // 5. gooseyacc_graphql (root struct + variable-mode GqlDef AST + from_bytes)
    let gqlsrc = "query Q($id: ID!) { user(id: $id) { name } } type User { name: String }";
    var gd = gooseyacc_graphql::GqlDoc { .. };
    let gok, _ = gooseyacc_graphql::parse_graphql(gqlsrc, gd);
    assert(gok && gd.items.len == 2);
    var saw_q = false;
    var saw_user = false;
    for def in gd.items {
        match def {
            Operation &o => {
                if o.op == gooseyacc_graphql::GqlOpType.Query && gooseyacc_graphql::gql_ident(gqlsrc, o.name_off) == "Q" {
                    saw_q = true;
                }
            },
            Object &obj => {
                if gooseyacc_graphql::gql_ident(gqlsrc, obj.name_off) == "User" { saw_user = true; }
            },
            _ => {},
        }
    }
    assert(saw_q && saw_user);
    let grest, grok = from_bytes<gooseyacc_graphql::GqlDef..[>..]>(to_bytes(gd.items));
    assert(grok && grest.len == 2);

    // 6. gooseyacc_wat (variable-mode S-expr AST + checkfree walk + from_bytes + -pull)
    let watsrc = "(module (func (nop)))";
    var wd = gooseyacc_wat::WatDoc { .. };
    let wok1, _ = gooseyacc_wat::parse_wat(watsrc, wd);
    let wok2, _ = gooseyacc_wat::parse_wat_pull(watsrc);
    assert(wok1 && wok2 && wd.roots.len == 1 && gooseyacc_wat::walk_wat(wd.roots[0]) > 0);
    let wrest, wrok = from_bytes<gooseyacc_wat::WatNode..[>..]>(to_bytes(wd.nodes));
    assert(wrok && wrest.len == wd.nodes.len);
    var ww: u64[1] = [0];
    gooseyacc_wat::par_walk_wat(wd.roots, ww);
    assert(ww[0] > 0);
    let wb = "(module (func (nop)))(module (memory 1))";
    let wstarts: u32[2] = [0, 21];
    let wends:   u32[2] = [21, 40];
    var wok_arr: bool[2] = [false, false];
    gooseyacc_wat::validate_wat_batch_par(wb, wstarts, wends, wok_arr);
    assert(wok_arr[0] && wok_arr[1]);

    // 7. gooseyacc_lua (enum PrefixKind + root struct + LuaStmt AST + from_bytes)
    var ld = gooseyacc_lua::LuaDoc { .. };
    let lok, _ = gooseyacc_lua::parse_lua("local x <const> = 1 + 2; return x", ld);
    assert(lok && ld.nodes.len == 3);
    let lrest, lrok = from_bytes<gooseyacc_lua::LuaStmt..[>..]>(to_bytes(ld.nodes));
    assert(lrok && lrest.len == ld.nodes.len);

    // 8. gooseyacc_c (zero globals via %lex_ctx + CItem AST + from_bytes)
    let csrc = "typedef int T; T add(T a, T b) { return a + b; }";
    var cd = gooseyacc_c::CDoc { .. };
    let cok, _ = gooseyacc_c::parse_c(csrc, cd);
    assert(cok && cd.funcs == 1 && cd.items.len == 2);
    var saw_td = false;
    var saw_fn = false;
    for it in cd.items {
        match it {
            Decl &d => { if d.is_typedef && gooseyacc_c::c_item_name(csrc, it) == "T" { saw_td = true; } },
            FuncDef &_ => { if gooseyacc_c::c_item_name(csrc, it) == "add" { saw_fn = true; } },
            _ => {},
        }
    }
    assert(saw_td && saw_fn);
    let crest, crok = from_bytes<gooseyacc_c::CItem..[>..]>(to_bytes(cd.items));
    assert(crok && crest.len == 2);

    // 9. gooseyacc_pgsql (typed Op/JoinKind/SetOp/IsKind enums + checkfree walk + from_bytes)
    let pgsql = "SELECT id, name FROM users WHERE active IS TRUE ORDER BY id DESC LIMIT 5";
    var pd = gooseyacc_pgsql::PgAst { .. };
    let pok, _ = gooseyacc_pgsql::parse_one(pgsql, pd);
    assert(pok && pd.stmts.len == 1 && gooseyacc_pgsql::walk_ast(pd, 1) > 0);
    let prest, prok = from_bytes<gooseyacc_pgsql::Expr..[>..]>(to_bytes(pd.nodes));
    assert(prok && prest.len == pd.nodes.len);

    // 10. gooseyacc_graphviz (Graphviz DOT, %scan SIMD + HTML labels + par_walk_dot + from_bytes)
    let dotsrc = "strict digraph G { a:p1:ne -> { b c } [label=<<B>ok</B>>]; }";
    var gvd = gooseyacc_graphviz::DotDoc { .. };
    let gvok, _ = gooseyacc_graphviz::parse_dot(dotsrc, gvd);
    assert(gvok && gvd.roots.len == 1);
    let gvr = gooseyacc_graphviz::dot_root(gvd);
    assert(gvr != null);
    if gvr { assert(gooseyacc_graphviz::walk_dot(gvr) > 0); }
    var gvw: u64[1] = [0];
    gooseyacc_graphviz::par_walk_dot(gvd.roots, gvw);
    assert(gvw[0] > 0);
    let gvrest, gvrok = from_bytes<gooseyacc_graphviz::DotNode..[>..]>(to_bytes(gvd.nodes));
    assert(gvrok && gvrest.len == gvd.nodes.len);

    // 11. gooseyacc_goose (full Goose language, %scan SIMD + self-relative GNode AST + par_walk_goose)
    let gssrc = "struct Vec2<T> { x: T, y: T }\nfn dot(a: Vec2<f64>, b: Vec2<f64>) -> f64 { a.x * b.x + a.y * b.y }\n";
    var gsd = gooseyacc_goose::GooseAst { .. };
    let gsok, _ = gooseyacc_goose::parse_goose(gssrc, gsd);
    assert(gsok && gsd.roots.len == 1 && gsd.decls == 2);
    assert(gooseyacc_goose::walk_goose(gsd.roots[0]) > 0);
    var gsw: u64[1] = [0];
    gooseyacc_goose::par_walk_goose(gsd.roots, gsw);
    assert(gsw[0] > 0);
    let gsrest, gsrok = from_bytes<gooseyacc_goose::GNode..[>..]>(to_bytes(gsd.nodes));
    assert(gsrok && gsrest.len == gsd.nodes.len);

    print("all 11 contrib Goose packages imported and verified together!");
}
