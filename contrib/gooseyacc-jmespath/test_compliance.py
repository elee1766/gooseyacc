#!/usr/bin/env python3
"""Validate gooseyacc-jmespath against jmespath/jmespath.test (all 15 test suites).

Usage:
    ./contrib/gooseyacc-jmespath/test_compliance.py [/path/to/jmespath.test]
"""
import glob
import json
import os
import subprocess
import sys
import tempfile


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/jmespath.test"
    tests_dir = os.path.join(suite_dir, "tests")
    if not os.path.isdir(tests_dir):
        print(f"error: {tests_dir} not found; clone https://github.com/jmespath/jmespath.test first", file=sys.stderr)
        return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_jmespath.goose")
    jm_bin = os.path.join(out_dir, "jmespath")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-p", "jm", "-o", "contrib/gooseyacc-jmespath/gooseyacc_jmespath.goose",
                        "contrib/gooseyacc-jmespath/jmespath.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", jm_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    valid_pass = valid_fail = invalid_pass = invalid_fail = 0
    failures = []
    with tempfile.NamedTemporaryFile("wb", suffix=".jmes", delete=False) as tf:
        tmp_path = tf.name
    try:
        for path in sorted(glob.glob(os.path.join(tests_dir, "*.json"))):
            fname = os.path.basename(path)
            if fname == "benchmarks.json":
                continue
            groups = json.load(open(path, encoding="utf-8"))
            for g in groups:
                for c in g["cases"]:
                    expr = c["expression"]
                    want_err = c.get("error") == "syntax"
                    open(tmp_path, "wb").write(expr.encode("utf-8"))
                    r = subprocess.run([jm_bin, "--validate", tmp_path], capture_output=True, timeout=5)
                    ok = r.returncode == 0
                    if want_err:
                        if not ok:
                            invalid_pass += 1
                        else:
                            invalid_fail += 1
                            failures.append((fname, expr, "ACCEPTED syntax error"))
                    else:
                        if ok:
                            valid_pass += 1
                        else:
                            valid_fail += 1
                            failures.append((fname, expr, "REJECTED valid expression"))
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)

    total = valid_pass + valid_fail + invalid_pass + invalid_fail
    print(f"jmespath/jmespath.test ({total} cases): valid {valid_pass}/{valid_pass + valid_fail}  "
          f"syntax-invalid {invalid_pass}/{invalid_pass + invalid_fail}")
    for fname, expr, why in failures[:30]:
        print(f"  FAIL [{fname}] {expr!r} -> {why}")
    if len(failures) > 30:
        print(f"  ... and {len(failures) - 30} more")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
