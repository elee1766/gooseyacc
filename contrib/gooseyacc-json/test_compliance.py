#!/usr/bin/env python3
"""Validate gooseyacc-json (LALR and -pull) against nst/JSONTestSuite.

Usage:
    ./contrib/gooseyacc-json/test_compliance.py [/path/to/JSONTestSuite]
"""
import glob
import os
import subprocess
import sys


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/JSONTestSuite"
    parsing_dir = os.path.join(suite_dir, "test_parsing")
    if not os.path.isdir(parsing_dir):
        print(f"error: {parsing_dir} not found; clone https://github.com/nst/JSONTestSuite first", file=sys.stderr)
        return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_json.goose")
    json_bin = os.path.join(out_dir, "json")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-pull", "-p", "js", "-o", "contrib/gooseyacc-json/gooseyacc_json.goose",
                        "contrib/gooseyacc-json/json.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", json_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    files = sorted(glob.glob(os.path.join(parsing_dir, "*.json")))
    print(f"Running {len(files)} nst/JSONTestSuite test_parsing cases...")

    all_ok = True
    results = {}
    for mode in ("--validate", "--validate-pull"):
        y_pass = y_fail = n_pass = n_fail = i_acc = i_rej = crashes = 0
        failures = []
        mode_res = {}
        for path in files:
            name = os.path.basename(path)
            kind = name[0]
            try:
                proc = subprocess.run([json_bin, mode, path], capture_output=True, timeout=5)
                rc = proc.returncode
            except subprocess.TimeoutExpired:
                rc = -999
            mode_res[name] = rc
            if rc not in (0, 1):
                crashes += 1
                failures.append((name, f"CRASH rc={rc}"))
                continue
            if kind == "y":
                if rc == 0:
                    y_pass += 1
                else:
                    y_fail += 1
                    failures.append((name, "REJECTED y_"))
            elif kind == "n":
                if rc == 1:
                    n_pass += 1
                else:
                    n_fail += 1
                    failures.append((name, "ACCEPTED n_"))
            else:
                if rc == 0:
                    i_acc += 1
                else:
                    i_rej += 1

        results[mode] = mode_res
        print(f"  {mode:16s} y_: {y_pass}/{y_pass + y_fail}  n_: {n_pass}/{n_pass + n_fail}  "
              f"i_: {i_acc} accept / {i_rej} reject  crashes: {crashes}")
        if failures:
            all_ok = False
            for name, why in failures:
                print(f"    FAIL: {name} -> {why}")

    diffs = [k for k in results["--validate"] if results["--validate"][k] != results["--validate-pull"][k]]
    print(f"  LALR vs -pull agreement: {len(files) - len(diffs)}/{len(files)}")
    if diffs:
        for k in diffs:
            print(f"    DIFF: {k} lalr={results['--validate'][k]} pull={results['--validate-pull'][k]}")

    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
