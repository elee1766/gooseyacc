#!/usr/bin/env python3
"""Compliance test runner for gooseyacc-graphviz against Graphviz DOT test graphs."""
import glob
import os
import subprocess
import sys
import tempfile

DIR = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(DIR))
GOOSE = os.environ.get("GOOSE_BIN", "/home/a/repo/github.com/aardappel/goose/build/goose")
if not os.path.exists(GOOSE):
    GOOSE = "goose"

OUT_BIN = os.path.join(ROOT, "out", "graphviz")
os.makedirs(os.path.dirname(OUT_BIN), exist_ok=True)
subprocess.run([GOOSE, "build", "-o", OUT_BIN, os.path.join(DIR, "cli.goose")], check=True)

# 1. Built-in spec edge cases (valid + invalid)
VALID_CASES = [
    ("empty_digraph", "digraph {}"),
    ("empty_strict_graph", "strict graph {}"),
    ("case_insensitive_kws", "STRICT DIGRAPH G { NODE [shape=box] EDGE [dir=both] SUBGRAPH s { a -> b } }"),
    ("chained_edges_subgraphs", "digraph { { a b } -> { c d } -> e [label=\"chain\"] }"),
    ("ports_and_compass", "digraph { a:p1:ne -> b:p2:sw -> c:n -> d:_ }"),
    ("quoted_concat", "digraph { \"hello \" + \"world\" -> \"foo\\\"bar\" [label=\"x\" + \"y\" + \"z\"] }"),
    ("multiline_string_escape", "digraph { a [label=\"line1\\\nline2\nline3\"] }"),
    ("html_nested_table", "digraph { a [label=<<TABLE BORDER=\"0\"><TR><TD ALIGN=\"LEFT\">a<BR/>b</TD><!-- c --></TR></TABLE>>] }"),
    ("attr_separators", "digraph { a [k1=v1, k2=v2; k3=v3 k4=v4] [k5=v5,] }"),
    ("attr_blocks_chained", "digraph { graph [rankdir=LR][bgcolor=white]; node [a=1][b=2]; edge [c=3]; }"),
    ("numerals", "digraph { 0 -> -1 -> 3.14 -> -0.5 -> .25 -> 10. }"),
    ("comments_all", "/* a */ // b\n# c\ndigraph G { /* d */ a -> b // e\n# f\n }"),
    ("utf8_ids", "digraph グラフ { α -> β [label=γ] }"),
    ("stray_semis", "digraph { ; a -> b ;; ; c ; }"),
    ("multi_graph", "graph A { x -- y } digraph B { p -> q }"),
]

INVALID_CASES = [
    ("empty", ""),
    ("undir_in_digraph", "digraph { a -- b }"),
    ("dir_in_graph", "graph { a -> b }"),
    ("missing_rhs", "digraph { a -> }"),
    ("unclosed_brace", "digraph { a -> b"),
    ("unclosed_bracket", "digraph { a [color=red }"),
    ("unclosed_quote", "digraph { a [label=\"oops] }"),
    ("unclosed_html", "digraph { a [label=<<B>oops] }"),
    ("unclosed_html_comment", "digraph { a [label=<<!-- oops>] }"),
    ("unclosed_block_comment", "digraph { /* oops }"),
    ("bad_keyword", "tree G { a -> b }"),
    ("dangling_port", "digraph { a: -> b }"),
]

v_pass = v_fail = i_pass = i_fail = 0
with tempfile.TemporaryDirectory() as td:
    for name, content in VALID_CASES:
        p = os.path.join(td, name + ".gv")
        with open(p, "w") as f:
            f.write(content)
        rc = subprocess.run([OUT_BIN, "--validate", p], capture_output=True).returncode
        if rc == 0:
            v_pass += 1
        else:
            v_fail += 1
            print(f"FAIL valid {name}")
    for name, content in INVALID_CASES:
        p = os.path.join(td, name + ".gv")
        with open(p, "w") as f:
            f.write(content)
        rc = subprocess.run([OUT_BIN, "--validate", p], capture_output=True).returncode
        if rc == 1:
            i_pass += 1
        else:
            i_fail += 1
            print(f"FAIL invalid {name} (rc={rc})")

print(f"builtin spec: valid={v_pass}/{v_pass+v_fail} invalid={i_pass}/{i_pass+i_fail}")

# 2. Optional upstream Graphviz repo test graphs (pass repo path as argv[1])
if len(sys.argv) >= 2:
    repo = sys.argv[1]
    gv_files = sorted(set(
        glob.glob(os.path.join(repo, "rtest", "graphs", "*.gv"))
        + glob.glob(os.path.join(repo, "tests", "graphs", "*.gv"))
        + glob.glob(os.path.join(repo, "graphs", "**", "*.gv"), recursive=True)
    ))
    ok_cnt = fail_cnt = skip_cnt = 0
    fails = []
    for f in gv_files:
        # Skip non-UTF8 legacy Latin-1 files if any
        try:
            with open(f, "rb") as fh:
                fh.read().decode("utf-8")
        except UnicodeDecodeError:
            skip_cnt += 1
            continue
        res = subprocess.run([OUT_BIN, "--validate", f], capture_output=True, text=True)
        if res.returncode == 0:
            ok_cnt += 1
        else:
            fail_cnt += 1
            fails.append((os.path.relpath(f, repo), res.stderr.strip()))
    print(f"upstream graphviz: {ok_cnt}/{ok_cnt+fail_cnt} passed (skipped {skip_cnt} non-UTF8)")
    for rel, err in fails[:20]:
        print(f"  FAIL {rel}: {err}")
    if fail_cnt:
        sys.exit(1)

if v_fail or i_fail:
    sys.exit(1)
