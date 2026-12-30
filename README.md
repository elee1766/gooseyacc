# gooseyacc

A `goyacc`-style LALR(1) parser generator written in [Goose](https://aardappel.github.io/goose/), generating zero-dependency, bounds-check-free Goose parsers.

## Features

- **Standard Yacc grammar syntax**: `%token`, `%type`, `%left` / `%right` / `%nonassoc`, `%prec`, `%start`, `%union`, `%error` custom error messages, `%scan` SIMD byte-class scanners, mid-rule actions, and error recovery (`error` token).
- **1-pass LL(1) pull cursor backend (`-pull`)**: automatically detects left-recursive list nonterminals (`list: item | list sep item`) and delimited container rules (`'{' members '}'`, `'[' elements ']'`), checks LL(1) `FIRST`-set disjointness, and emits zero-DOM `<p>_each_<list>` iterators and `<p>_skip_<nt>` subtree skippers alongside the LALR(1) driver — pairing directly with Goose `const for` typed struct decoding.
- **SIMD byte-class scanner generator (`%scan`)**: emits a multi-versioned `simd for` classifier (`<p>_scan_build`, AVX2/AVX-512 auto-dispatched) plus check-free 8-byte SWAR + `ctz` `<p>_find_<class>` and `<p>_skip_<class>` helpers.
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
  Calls `lex.lex() -> i32, <Prefix>Sym` (or `<Prefix>Tok` when `%union` holds references) and `lex.error(msg: const u8[:])` via UFCS, threading `ctx: C&` into all semantic actions.

## Build & Usage

Requires Goose (`v2026.6+`; `examples/pg.y`'s `par for` / `simd for` modes use Goose `v2026.7+`).

```sh
goose build -o gooseyacc gooseyacc.goose
./gooseyacc [-o output.goose] [-p prefix] [-v y.output] [-l] [-pull] input.y
```

Run the test suite (including `calc`, `ast`, `features`, and the 294-rule / 542-state PostgreSQL grammar):

```sh
chmod +x test.sh
./test.sh
```

## Examples

- [`examples/calc.y`](examples/calc.y) — expression calculator with precedence and expected-token error messages.
- [`examples/ast.y`](examples/ast.y) — variable-mode AST arena (`Expr..[>..]`).
- [`examples/features.y`](examples/features.y) — mid-rule actions, `%nonassoc`, custom `%error`, and error recovery.
- [`examples/json.y`](examples/json.y) — RFC 8259 JSON grammar (16 rules, 27 LALR states, 0 LALR conflicts, 0 LL(1) conflicts; verified 95/95 `y_*`, 188/188 `n_*`, 0 crashes against [`nst/JSONTestSuite`](https://github.com/nst/JSONTestSuite) via [`scripts/test_json_suite.py`](scripts/test_json_suite.py)) showcasing **both** backends from one `.y` spec: a compact self-relative LALR DOM (`Json..[>..]`, ~10.4 B/node, `to_bytes()` / `from_bytes<Json..[>..]>` verified) and a zero-DOM 1-pass `-pull` + `%scan` (`simd for`) + `const for` serde-style struct/enum decoder (`from_json<T>`).
- [`examples/pg.y`](examples/pg.y) — zero-conflict PostgreSQL SQL grammar (169 terminals, 83 nonterminals, 294 rules, 542 LALR(1) states) with `const Expr..&<u32>` self-relative AST links, `checkfree` keyword lookup and AST walker, `to_bytes()` / `from_bytes<Expr..[>..]>` verified serialization, `thread_fn` multi-core parsing (`--par`), and `par for` AST walking (`--parwalk`).

### Running the PostgreSQL example

```sh
./gooseyacc -p pg -o out/pg.goose -v out/pg.output examples/pg.y
goose build --cc clang -O2 --stack-reserve 64M -o out/pg out/pg.goose

./out/pg                                          # smoke tests + from_bytes verification
./out/pg --bench examples/queries.sql 5000        # 60,000 queries parse-only
./out/pg --walk examples/queries.sql 5000 4       # 60,000 queries + 4x AST walk
./out/pg --parwalk examples/queries.sql 5000 16   # 60,000 live ASTs + par for walk + from_bytes cache
./out/pg --par examples/queries.sql 50000 24 0    # 600,000 queries across 24 worker threads
```
