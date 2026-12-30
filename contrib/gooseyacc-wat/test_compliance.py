#!/usr/bin/env python3
"""Validate gooseyacc-wat (BOTH LALR and -pull single-pass pull cursor) against
the official W3C WebAssembly/spec test/core/**/*.wast suite.

Usage:
    ./contrib/gooseyacc-wat/test_compliance.py [/path/to/wasm-spec]
"""
import glob
import os
import subprocess
import sys


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/wasm-spec"
    core_dir = os.path.join(suite_dir, "test", "core")
    if not os.path.isdir(core_dir):
        print(f"error: {core_dir} not found; clone https://github.com/WebAssembly/spec first", file=sys.stderr)
        return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_wat.goose")
    wt_bin = os.path.join(out_dir, "wat")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-pull", "-p", "wt", "-o", "contrib/gooseyacc-wat/gooseyacc_wat.goose",
                        "contrib/gooseyacc-wat/wat.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", wt_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    wast_files = sorted(glob.glob(os.path.join(core_dir, "**", "*.wast"), recursive=True))
    if not wast_files:
        print(f"error: no .wast files found under {core_dir}", file=sys.stderr)
        return 2

    lalr_pass = pull_pass = agree = 0
    failures = []
    for path in wast_files:
        rel = os.path.relpath(path, core_dir)
        r1 = subprocess.run([wt_bin, "--validate", path], capture_output=True, timeout=10)
        r2 = subprocess.run([wt_bin, "--validate-pull", path], capture_output=True, timeout=10)
        if r1.returncode == 0:
            lalr_pass += 1
        if r2.returncode == 0:
            pull_pass += 1
        if r1.returncode == r2.returncode:
            agree += 1
        if r1.returncode != 0 or r2.returncode != 0:
            failures.append((rel, r1.returncode, r1.stderr.decode("utf-8", "replace").strip(),
                             r2.returncode, r2.stderr.decode("utf-8", "replace").strip()))

    total = len(wast_files)
    print(f"WebAssembly/spec test/core ({total} .wast files): "
          f"LALR {lalr_pass}/{total}  -pull {pull_pass}/{total}  agreement {agree}/{total}")
    for rel, c1, e1, c2, e2 in failures[:25]:
        print(f"  FAIL: {rel} -> lalr(rc={c1}, {e1}) pull(rc={c2}, {e2})")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
