# `contrib/` — Compliance-Verified Goose Packages

Each `contrib/gooseyacc-<name>/` directory is a ready-to-import pure-Goose package:

- **`gooseyacc_<name>.goose`** — pre-compiled, zero-dependency Goose library module (`namespace gooseyacc_<name>;`), generated from `<name>.y` via `gooseyacc -l`.
- **`<name>.y`** — source Yacc grammar (0 LALR(1) conflicts; 0 LL(1) conflicts for `-pull` packages).
- **`cli.goose`** — standalone CLI and offline smoke-test program (`import gooseyacc_<name> from ".";`).
- **`test_compliance.py`** — builds `cli.goose` against the package and validates it against the official upstream compliance suite.

See [`test_packages.goose`](test_packages.goose) for a working program that imports all 11 packages simultaneously alongside Goose stdlib `json`.

## Importing a Package

```goose
import std;
import gooseyacc_json from "./contrib/gooseyacc-json";
import gooseyacc_toml from "./contrib/gooseyacc-toml";
import gooseyacc_pgsql from "./contrib/gooseyacc-pgsql";

struct Config { host: const u8[:] = "", port: i64 }

fn main() {
    let cfg, ok, _ = gooseyacc_json::from_json<Config>("{\"host\":\"localhost\",\"port\":5432}");
    assert(ok && cfg.port == 5432);

    var tdoc = gooseyacc_toml::TomlDoc { .. };
    var tjson: u8[>..] = [];
    let tok, _ = gooseyacc_toml::parse_toml("[db]\nport = 5432\n", tdoc, tjson, true);
    assert(tok);

    var ast = gooseyacc_pgsql::PgAst { .. };
    let sok, _ = gooseyacc_pgsql::parse_one("SELECT id FROM users WHERE active IS TRUE", ast);
    assert(sok);
}
```

## Compliance Matrix

| Package | Module (`namespace`) | Rules / States | Conflicts | Official Compliance Suite | Result |
|---|---|---:|---|---|---|
| [`gooseyacc-json`](gooseyacc-json/) | `gooseyacc_json` (LALR + `-pull` + `%scan` + `const for`) | 16 / 27 | 0 S/R, 0 R/R, 0 LL(1) | [`nst/JSONTestSuite`](https://github.com/nst/JSONTestSuite) | **318/318** (95/95 `y_*`, 188/188 `n_*`, 35/35 `i_*` 0 crashes; 318/318 LALR=`-pull`) |
| [`gooseyacc-toml`](gooseyacc-toml/) | `gooseyacc_toml` (table tree + tagged JSON oracle) | 40 / 56 | 0 S/R, 0 R/R | [`toml-lang/toml-test`](https://github.com/toml-lang/toml-test) v1.0.0 | **717/717** (208/208 valid JSON oracle + 509/509 invalid) |
| [`gooseyacc-json5`](gooseyacc-json5/) | `gooseyacc_json5` (LALR + `%scan`) | 22 / 33 | 0 S/R, 0 R/R | [`json5/json5-tests`](https://github.com/json5/json5-tests) | **112/112** (81/81 valid + 31/31 invalid) |
| [`gooseyacc-jmespath`](gooseyacc-jmespath/) | `gooseyacc_jmespath` (LALR + `%scan`) | 63 / 108 | 0 S/R, 0 R/R | [`jmespath/jmespath.test`](https://github.com/jmespath/jmespath.test) | **892/892** (787/787 valid + 105/105 syntax-invalid) |
| [`gooseyacc-graphql`](gooseyacc-graphql/) | `gooseyacc_graphql` (Executable + SDL + Extensions) | 208 / 340 | 0 S/R, 0 R/R | [`graphql/graphql-js`](https://github.com/graphql/graphql-js) | **66/66** (38/38 valid incl. kitchen sinks + 28/28 invalid) |
| [`gooseyacc-wat`](gooseyacc-wat/) | `gooseyacc_wat` (LALR + `-pull` + `%scan`) | 9 / 12 | 0 S/R, 0 R/R, 0 LL(1) | [`WebAssembly/spec`](https://github.com/WebAssembly/spec) `test/core` | **260/260** `.wast` files (260/260 LALR, 260/260 `-pull`, 100% agreement) |
| [`gooseyacc-lua`](gooseyacc-lua/) | `gooseyacc_lua` (Lua 5.4, `%scan`) | 111 / 213 | 0 S/R, 0 R/R | [`lua/lua`](https://github.com/lua/lua) v5.4.7 `testes/` | **48/48** (33/33 official `.lua` files + 15/15 invalid) |
| [`gooseyacc-c`](gooseyacc-c/) | `gooseyacc_c` (ANSI C99/C11 + scoped `typedef` hack) | 345 / 592 | 0 S/R, 0 R/R | [`c-testsuite/c-testsuite`](https://github.com/c-testsuite/c-testsuite) | **230/230** (220/220 preprocessed C11 files + 10/10 invalid) |
| [`gooseyacc-pgsql`](gooseyacc-pgsql/) | `gooseyacc_pgsql` (PostgreSQL SQL subset, self-relative AST) | 294 / 542 | 0 S/R, 0 R/R | builtin `queries.sql` + [`pganalyze/libpg_query`](https://github.com/pganalyze/libpg_query) probe | **12/12** builtin; **17/47** (36.2%) `libpg_query` subset probe |
| [`gooseyacc-graphviz`](gooseyacc-graphviz/) | `gooseyacc_graphviz` (Graphviz DOT, `%scan`, HTML labels, self-relative AST) | 55 / 79 | 0 S/R, 0 R/R | [`graphviz/graphviz`](https://gitlab.com/graphviz/graphviz) `tests/graphs/` + `graphs/` | **343/343** (316/316 upstream UTF-8 `.gv` + 15/15 spec valid + 12/12 invalid) |
| [`gooseyacc-goose`](gooseyacc-goose/) | `gooseyacc_goose` (Goose language, `-fixed-stack`, `%scan`, lossless 61-node `GNode` AST + spans + literal decoding + multi-error/LSP recovery + `Interner`/`ModuleGraph`) | 490 / 866 | 0 S/R, 0 R/R | [`aardappel/goose`](https://github.com/aardappel/goose) `stdlib/` + `samples/` + `test/` | **1,301/1,301** (1,280/1,280 upstream valid `.goose` + 13/13 spec valid + 8/8 invalid; **121 MB/s** 1T / **685 MB/s** 16T with full AST + literal decoding) |

## Running Compliance Suites

External test suites are kept out of git; clone them into `/tmp/gooseyacc-suites/` (or pass a custom path as the first argument to each `test_compliance.py`):

```sh
# 1. JSON (nst/JSONTestSuite)
git clone --depth 1 https://github.com/nst/JSONTestSuite.git /tmp/JSONTestSuite
./contrib/gooseyacc-json/test_compliance.py /tmp/JSONTestSuite

# 2. TOML v1.0.0 (toml-lang/toml-test)
git clone --depth 1 https://github.com/toml-lang/toml-test.git /tmp/gooseyacc-suites/toml-test
./contrib/gooseyacc-toml/test_compliance.py /tmp/gooseyacc-suites/toml-test

# 3. JSON5 (json5/json5-tests)
git clone --depth 1 https://github.com/json5/json5-tests.git /tmp/gooseyacc-suites/json5-tests
./contrib/gooseyacc-json5/test_compliance.py /tmp/gooseyacc-suites/json5-tests

# 4. JMESPath (jmespath/jmespath.test)
git clone --depth 1 https://github.com/jmespath/jmespath.test.git /tmp/gooseyacc-suites/jmespath.test
./contrib/gooseyacc-jmespath/test_compliance.py /tmp/gooseyacc-suites/jmespath.test

# 5. GraphQL (graphql/graphql-js)
git clone --depth 1 --filter=blob:none --sparse https://github.com/graphql/graphql-js.git /tmp/gooseyacc-suites/graphql-js
git -C /tmp/gooseyacc-suites/graphql-js sparse-checkout set src/language/__tests__ src/__testUtils__
./contrib/gooseyacc-graphql/test_compliance.py /tmp/gooseyacc-suites/graphql-js

# 6. WebAssembly Text Format (WebAssembly/spec)
git clone --depth 1 --filter=blob:none --sparse https://github.com/WebAssembly/spec.git /tmp/gooseyacc-suites/wasm-spec
git -C /tmp/gooseyacc-suites/wasm-spec sparse-checkout set test/core
./contrib/gooseyacc-wat/test_compliance.py /tmp/gooseyacc-suites/wasm-spec

# 7. Lua 5.4 (lua/lua v5.4.7)
git clone --depth 1 --branch v5.4.7 --filter=blob:none --sparse https://github.com/lua/lua.git /tmp/gooseyacc-suites/lua
git -C /tmp/gooseyacc-suites/lua sparse-checkout set testes
./contrib/gooseyacc-lua/test_compliance.py /tmp/gooseyacc-suites/lua

# 8. ANSI C99/C11 (c-testsuite/c-testsuite; uses `clang -E -P -std=c11`)
git clone --depth 1 https://github.com/c-testsuite/c-testsuite.git /tmp/gooseyacc-suites/c-testsuite
./contrib/gooseyacc-c/test_compliance.py /tmp/gooseyacc-suites/c-testsuite

# 9. PostgreSQL SQL subset (pganalyze/libpg_query)
git clone --depth 1 https://github.com/pganalyze/libpg_query.git /tmp/gooseyacc-suites/libpg_query
./contrib/gooseyacc-pgsql/test_compliance.py /tmp/gooseyacc-suites/libpg_query

# 10. Graphviz DOT (graphviz/graphviz)
git clone --depth 1 --filter=blob:none --sparse https://gitlab.com/graphviz/graphviz.git /tmp/gooseyacc-suites/graphviz
git -C /tmp/gooseyacc-suites/graphviz sparse-checkout set graphs tests/graphs
./contrib/gooseyacc-graphviz/test_compliance.py /tmp/gooseyacc-suites/graphviz

# 11. Goose language (aardappel/goose)
git clone --depth 1 https://github.com/aardappel/goose.git /tmp/gooseyacc-suites/goose
./contrib/gooseyacc-goose/test_compliance.py /tmp/gooseyacc-suites/goose
```
