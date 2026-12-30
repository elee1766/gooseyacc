#!/usr/bin/env python3
"""Validate gooseyacc-json5 against json5/json5-tests.

Usage:
    ./contrib/gooseyacc-json5/test_compliance.py [/path/to/json5-tests]
"""
import glob
import os
import subprocess
import sys


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/json5-tests"
    if not os.path.isdir(suite_dir):
        print(f"error: {suite_dir} not found; clone https://github.com/json5/json5-tests first", file=sys.stderr)
        return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_json5.goose")
    j5_bin = os.path.join(out_dir, "json5")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-p", "j5", "-o", "contrib/gooseyacc-json5/gooseyacc_json5.goose",
                        "contrib/gooseyacc-json5/json5.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", j5_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    valid_pass = valid_fail = invalid_pass = invalid_fail = 0
    failures = []
    for path in sorted(glob.glob(os.path.join(suite_dir, "**", "*.*"), recursive=True)):
        rel = os.path.relpath(path, suite_dir)
        if rel.startswith("todo/") or rel.endswith(".md") or rel.endswith(".errorSpec"):
            continue
        ext = os.path.splitext(path)[1]
        if ext in (".json", ".json5"):
            want_ok = True
        elif ext in (".js", ".txt"):
            want_ok = False
        else:
            continue
        r = subprocess.run([j5_bin, "--validate", path], capture_output=True, timeout=5)
        ok = r.returncode == 0
        if want_ok:
            if ok:
                valid_pass += 1
            else:
                valid_fail += 1
                failures.append((rel, f"REJECTED valid ({ext})"))
        else:
            if not ok:
                invalid_pass += 1
            else:
                invalid_fail += 1
                failures.append((rel, f"ACCEPTED invalid ({ext})"))

    total = valid_pass + valid_fail + invalid_pass + invalid_fail
    print(f"json5/json5-tests ({total} cases): valid {valid_pass}/{valid_pass + valid_fail}  "
          f"invalid {invalid_pass}/{invalid_pass + invalid_fail}")
    for rel, why in failures:
        print(f"  FAIL: {rel} -> {why}")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
