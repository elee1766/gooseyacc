#!/usr/bin/env python3
"""Validate gooseyacc-pgsql against queries.sql and measure coverage on pganalyze/libpg_query parse_tests.c.

Usage:
    ./contrib/gooseyacc-pgsql/test_compliance.py [/path/to/libpg_query]
"""
import os
import re
import subprocess
import sys
import tempfile


def extract_libpg_queries(parse_tests_c: str) -> list[str]:
    text = open(parse_tests_c, encoding="utf-8", errors="replace").read()
    # Extract C string literals from `const char* tests[] = { "SQL", "{...json...}", ... };`
    m = re.search(r"const\s+char\*\s+tests\[\]\s*=\s*\{(.*?)\n\};", text, re.S)
    if not m:
        return []
    body = m.group(1)
    lits = re.findall(r'"((?:[^"\\]|\\.)*)"', body)
    # Even indices are SQL strings, odd indices are expected JSON parse trees
    queries = []
    for i in range(0, len(lits) - 1, 2):
        q = bytes(lits[i], "utf-8").decode("unicode_escape")
        queries.append(q)
    return queries


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/libpg_query"

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_pgsql.goose")
    pg_bin = os.path.join(out_dir, "pg")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-p", "pg", "-o", "contrib/gooseyacc-pgsql/gooseyacc_pgsql.goose",
                        "contrib/gooseyacc-pgsql/pg.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "--stack-reserve", "64M", "-o", pg_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    # 1. Verify all built-in queries.sql pass 100%
    qtext = open(os.path.join(pkg_dir, "queries.sql")).read()
    builtin = [q.strip() for q in qtext.split("\n---\n") if q.strip()]
    with tempfile.NamedTemporaryFile("w", suffix=".sql", delete=False) as tf:
        tmp_path = tf.name
    try:
        for idx, q in enumerate(builtin):
            open(tmp_path, "w").write(q)
            r = subprocess.run([pg_bin, "--validate", tmp_path], capture_output=True, text=True)
            if r.returncode != 0:
                print(f"FAIL builtin query #{idx}: {r.stderr.strip()}")
                return 1
        print(f"  builtin queries.sql: {len(builtin)}/{len(builtin)} passed")

        # 2. Measure coverage on pganalyze/libpg_query parse_tests.c (if present)
        pt = os.path.join(suite_dir, "test", "parse_tests.c")
        if os.path.isfile(pt):
            queries = extract_libpg_queries(pt)
            passed = 0
            for q in queries:
                open(tmp_path, "w").write(q)
                r = subprocess.run([pg_bin, "--validate", tmp_path], capture_output=True, timeout=5)
                if r.returncode == 0:
                    passed += 1
            print(f"  libpg_query parse_tests.c (subset coverage): {passed}/{len(queries)} ({100.0 * passed / max(1, len(queries)):.1f}%)")
        else:
            print(f"  (skipping libpg_query: {pt} not found)")
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
