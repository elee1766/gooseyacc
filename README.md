# gooseyacc

A `goyacc`-style LALR(1) parser generator written in [Goose](https://aardappel.github.io/goose/), generating zero-dependency, bounds-check-free Goose parsers.

## Features

- **Standard Yacc grammar syntax**: `%token`, `%type`, `%left` / `%right` / `%nonassoc`, `%prec`, `%start`, `%union`, `%error` custom error messages, `%scan` SIMD byte-class scanners, `%lex_ctx` context-threaded lexer feedback (zero globals for C typedefs / TOML string pools), mid-rule actions, and error recovery (`error` token).
- **1-pass LL(1) pull cursor backend (`-pull`)**: automatically detects left-recursive list nonterminals (`list: item | list sep item`) and delimited container rules (`'{' members '}'`, `'[' elements ']'`, `'(' list_items ')'`), checks LL(1) `FIRST`-set disjointness, and emits zero-DOM `<p>_each_<list>` iterators and `<p>_skip_<nt>` subtree skippers alongside the LALR(1) driver — pairing directly with Goose `const for` typed struct decoding.
- **SIMD + parallel byte-class scanner generator (`%scan`)**: emits a multi-versioned `simd for` classifier (`<p>_scan_build`, AVX2/AVX-512 auto-dispatched), a multi-core chunked `<p>_scan_build_par` (`par for` × `simd for`), and check-free 8-byte SWAR + `ctz` `<p>_find_<class>` / `<p>_skip_<class>` helpers.
- **Stackless fixed-stack LALR mode (`-fixed-stack`)**: switches the LR stacks to inline power-of-2 `[256]` cursor buffers (`% 256`, zero stack bounds checks / `pop_n` loops) and `[..128]` error formatting so generated `<p>_parse` drivers are 100% stackless and run directly inside Goose `par for` loops without `thread_fn` boilerplate.
- **Typed Goose `enum` semantic values**: `%union` maps directly to a Goose `enum <Prefix>Sym` with automatic `Empty` variant and `inline fn <prefix>_as_<Variant>` payload accessors.
- **Native Goose memory-model support**:
  - Power-of-2 padded `const` `.rodata` LR tables (`pact`, `act`, `chk`, `def`, `pgo`, `r1`, `r2`, `exca`) indexed with `% CAP` so Goose's bounds-check elimination (BCE) proves the entire LR driver check-free.
  - Virtual-memory data stacks (`u16[>..<]` / `<Prefix>Sym[>..<]`) with slice-windowed action reads (`<p>_v[k]`) and in-place stack updates on reductions.
  - Automatic flat `<Prefix>Tok` enum when `%union` contains reference fields (e.g., `Expr..&` / `Expr..&?`), plus `%init { ... }` for root seeding — allowing per-query local variable-mode AST arenas (`Expr..[>..]`) with self-relative pointers (`const Expr..&<u32>`).
  - Zero mutable globals in generated parsers, so generated parsers work inside Goose `thread_fn` workers out of the box.
- **Generic lexer + mutable context protocol**:
  ```goose
  fn <prefix>_parse<L, C>(lex: L&, ctx: C&) -> i32
  ```
  Calls `lex.lex() -> i32, <Prefix>Sym` (or `lex.lex(ctx)` when `%lex_ctx` is declared, returning `<Prefix>Tok` when `%union` holds references) and `lex.error(msg: const u8[:])` via UFCS, threading `ctx: C&` into all semantic actions.

## Build & Usage

Requires Goose (`v2026.6+`; `contrib/gooseyacc-pgsql/`'s `par for` / `simd for` modes use Goose `v2026.7+`).

```sh
goose build -o gooseyacc gooseyacc.goose
./gooseyacc [-o output.goose] [-p prefix] [-v y.output] [-l] [-pull] [-fixed-stack] input.y
```

Run the test suite (checks formatting, regenerates all 11 contrib Goose packages, verifies 0 conflicts, runs every package's `cli.goose` smoke tests, and verifies all 11 packages import together):

```sh
chmod +x test.sh
./test.sh
```

## Examples

- [`examples/calc.y`](examples/calc.y) — expression calculator with precedence and expected-token error messages.
- [`examples/ast.y`](examples/ast.y) — variable-mode AST arena (`Expr..[>..]`).
- [`examples/features.y`](examples/features.y) — mid-rule actions, `%nonassoc`, custom `%error`, and error recovery.
- [`examples/par_lalr.y`](examples/par_lalr.y) — `-fixed-stack` + `%scan` running full LALR(1) parsing directly inside `par for`.

## Contrib Goose Packages & Compliance Suites

Each directory under [`contrib/`](contrib/README.md) ships a pre-compiled, directly importable Goose package (`gooseyacc_<name>.goose` with `namespace gooseyacc_<name>;`), its `.y` source, a `cli.goose` driver, and a `test_compliance.py` harness (see [`contrib/test_packages.goose`](contrib/test_packages.goose) for an example importing all 11 together):

```goose
import gooseyacc_json from "./contrib/gooseyacc-json";
import gooseyacc_toml from "./contrib/gooseyacc-toml";
```

- [`contrib/gooseyacc-json/`](contrib/gooseyacc-json/) (`gooseyacc_json`) — RFC 8259 JSON (LALR DOM + `-pull` + `%scan` + `const for` serde-style struct decoder) — **318/318** on `nst/JSONTestSuite`
- [`contrib/gooseyacc-toml/`](contrib/gooseyacc-toml/) (`gooseyacc_toml`) — TOML v1.0.0 with full table tree & tagged JSON oracle — **717/717** on `toml-lang/toml-test`
- [`contrib/gooseyacc-json5/`](contrib/gooseyacc-json5/) (`gooseyacc_json5`) — JSON5 v1.0.0 — **112/112** on `json5/json5-tests`
- [`contrib/gooseyacc-jmespath/`](contrib/gooseyacc-jmespath/) (`gooseyacc_jmespath`) — JMESPath query language — **892/892** on `jmespath/jmespath.test`
- [`contrib/gooseyacc-graphql/`](contrib/gooseyacc-graphql/) (`gooseyacc_graphql`) — GraphQL Executable + SDL + Extensions — **66/66** on `graphql/graphql-js`
- [`contrib/gooseyacc-wat/`](contrib/gooseyacc-wat/) (`gooseyacc_wat`) — WebAssembly Text Format 3.0 (LALR + `-pull` + `%scan`) — **260/260** on `WebAssembly/spec` `test/core`
- [`contrib/gooseyacc-lua/`](contrib/gooseyacc-lua/) (`gooseyacc_lua`) — Lua 5.4 — **33/33** official PUC-Rio `testes/*.lua` + **15/15** invalid
- [`contrib/gooseyacc-c/`](contrib/gooseyacc-c/) (`gooseyacc_c`) — ANSI C99/C11 with scoped `typedef` lexer feedback — **220/220** on `c-testsuite/c-testsuite` + **10/10** invalid
- [`contrib/gooseyacc-pgsql/`](contrib/gooseyacc-pgsql/) (`gooseyacc_pgsql`) — PostgreSQL SQL subset (294 rules, 542 LALR states, self-relative AST, `thread_fn`, `par for`) — **12/12** builtin queries + `libpg_query` subset probe
- [`contrib/gooseyacc-graphviz/`](contrib/gooseyacc-graphviz/) (`gooseyacc_graphviz`) — Graphviz DOT language (`%scan` SIMD, HTML-like nested labels, self-relative AST, `par for` walk) — **316/316** upstream `graphviz/graphviz` `.gv` graphs + **27/27** spec edge cases
- [`contrib/gooseyacc-goose/`](contrib/gooseyacc-goose/) (`gooseyacc_goose`) — Goose language (`%scan` SIMD, 1-pass generic/lambda/contextual lexer, self-relative `GNode` AST, `par for` walk, `thread_fn` parallel parse) — **1,280/1,280** upstream `aardappel/goose` valid `.goose` files + **20/20** spec edge cases (**1.53×** single-core & **5.73×** 16-thread vs C++ `src/parser.h`)

### Running the PostgreSQL benchmark

```sh
goose build --cc clang -O2 --stack-reserve 64M -o out/pg contrib/gooseyacc-pgsql/cli.goose

./out/pg                                                        # smoke tests + from_bytes verification
./out/pg --bench contrib/gooseyacc-pgsql/queries.sql 5000       # 60,000 queries parse-only
./out/pg --walk contrib/gooseyacc-pgsql/queries.sql 5000 4      # 60,000 queries + 4x AST walk
./out/pg --parwalk contrib/gooseyacc-pgsql/queries.sql 5000 16  # 60,000 live ASTs + par for walk + from_bytes cache
./out/pg --par contrib/gooseyacc-pgsql/queries.sql 50000 24 0   # 600,000 queries across 24 worker threads
```
