#!/usr/bin/env python3
"""Compliance test runner for gooseyacc-goose against the upstream Goose compiler repository."""
import os
import subprocess
import sys
import tempfile

DIR = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(DIR))
GOOSE = os.environ.get("GOOSE_BIN", "/home/a/repo/github.com/aardappel/goose/build/goose")
if not os.path.exists(GOOSE):
    GOOSE = "goose"

OUT_BIN = os.path.join(ROOT, "out", "goose_parser")
os.makedirs(os.path.dirname(OUT_BIN), exist_ok=True)
subprocess.run([GOOSE, "build", "-o", OUT_BIN, os.path.join(DIR, "cli.goose")], check=True)

VALID_CASES = [
    ("empty", ""),
    ("generics_nested_gt", "struct Box<T> { v: T }\nfn f(x: Box<Box<i64>>) -> Box<i64> { x.v }"),
    ("array_var_in_generic", "fn f() { let _ = from_bytes<Node[>..]>(b); let _ = from_bytes<Node[>..<]>(b); }"),
    ("contracts_contextual", "fn requires(requires: i64) -> r: i64 requires requires > 0 ensures r > 0 { requires }"),
    ("coro_yield_resume", "coro fn c(x: i64) -> i64 yield i64 resume Ev { match yield x as (A, B) { A => { return yield 1; }, B => 0 } }"),
    ("yield_outside_coro", "fn f(coro: i64) -> i64 { let yield = coro * 2; coro + yield }"),
    ("const_for_empty_types", "fn f() { const for <U> in types<> { let _ = 0; } }"),
    ("const_assert_var", "fn f(n: i64&) { const assert .= n; print(assert); }"),
    ("nested_return_from", "fn g(c: bool) -> i64 { return [1, if c { return 2; } else { 3 }] from w; }"),
    ("break_return", "fn f() { loop { match 1 { _ => break return } } }"),
    ("trailing_block_cast", "fn f() { let a = h.pop() { a, b => a < b } as i64; let ok = each(t) { x => x } == -1; }"),
    ("relative_and_index", "struct S { a: Node&<u32 in pool.items>?, i: u32 in? pool.items, j: u32 upto pool.items }"),
    ("linear_contextual", "type RunH = linear (u8[:])&;\nstruct LinS { h: linear (u8[:])& }\nenum LinE { V { h: linear (u8[:])& } }\nfn linear(x: f32) -> f32 { x }\nfn use_lin(c: float4) -> float4 {\n    var t = linear(c.x);\n    t = linear(c.y);\n    let b = !linear(c.z) > 0.0;\n    let s = S { color: linear(c.w) };\n    let _ = b; let _ = s; let _ = t;\n    float4 { linear(c.x), linear(c.y), linear(c.z), c.w }\n}"),
]

INVALID_CASES = [
    ("unclosed_fn", "fn f() {"),
    ("missing_ident", "struct { a: i64 }"),
    ("bad_let", "fn f() { let = 1; }"),
    ("missing_if_body", "fn f() { if x }"),
    ("bad_binary", "fn f() { let x = 1 + * 2; }"),
    ("dangling_colon", "struct S { a: }"),
    ("missing_semi", "fn f() { let x = 1 let y = 2; }"),
    ("unclosed_paren", "fn f(a: i64 { }"),
]

v_pass = v_fail = i_pass = i_fail = 0
with tempfile.TemporaryDirectory() as td:
    for name, content in VALID_CASES:
        p = os.path.join(td, name + ".goose")
        with open(p, "w") as f:
            f.write(content)
        rc = subprocess.run([OUT_BIN, "--validate", p], capture_output=True).returncode
        if rc == 0:
            v_pass += 1
        else:
            v_fail += 1
            print(f"FAIL valid {name}")
    for name, content in INVALID_CASES:
        p = os.path.join(td, name + ".goose")
        with open(p, "w") as f:
            f.write(content)
        rc = subprocess.run([OUT_BIN, "--validate", p], capture_output=True).returncode
        if rc == 1:
            i_pass += 1
        else:
            i_fail += 1
            print(f"FAIL invalid {name} (rc={rc})")

print(f"builtin spec: valid={v_pass}/{v_pass+v_fail} invalid={i_pass}/{i_pass+i_fail}")

if len(sys.argv) >= 2:
    repo = sys.argv[1]
    files = []
    for base in ["stdlib", "samples", "test"]:
        bpath = os.path.join(repo, base)
        if not os.path.isdir(bpath):
            continue
        for dp, _, fns in os.walk(bpath):
            rel_dp = os.path.relpath(dp, repo)
            if any(seg in ("errors", "errors_tc", "syntax_errors", "lsp") for seg in rel_dp.split(os.sep)):
                continue
            for fn in sorted(fns):
                if fn.endswith(".goose") and fn != "lexer_tokens.goose":
                    files.append(os.path.join(dp, fn))
    files.sort()
    ok_cnt = fail_cnt = 0
    fails = []
    for f in files:
        res = subprocess.run([OUT_BIN, "--validate", f], capture_output=True, text=True)
        if res.returncode == 0:
            ok_cnt += 1
        else:
            fail_cnt += 1
            fails.append((os.path.relpath(f, repo), res.stderr.strip()))
    print(f"upstream goose: {ok_cnt}/{ok_cnt+fail_cnt} passed")
    for rel, err in fails[:20]:
        print(f"  FAIL {rel}: {err}")
    if fail_cnt:
        sys.exit(1)

if v_fail or i_fail:
    sys.exit(1)
