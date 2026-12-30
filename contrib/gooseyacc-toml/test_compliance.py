#!/usr/bin/env python3
"""Validate gooseyacc-toml against toml-lang/toml-test (TOML v1.0.0: 208 valid + 509 invalid).

Usage:
    ./contrib/gooseyacc-toml/test_compliance.py [/path/to/toml-test]
"""
import json
import math
import os
import subprocess
import sys


def norm_dt(s: str) -> str:
    # Normalize lowercase 't'/'z', space separator, and trailing fractional zeros per toml-test rules
    s = s.replace(" ", "T").replace("t", "T").replace("z", "Z")
    if s.endswith("+00:00") or s.endswith("-00:00"):
        s = s[:-6] + "Z"
    # Strip trailing fractional second zeros
    if "." in s:
        dot = s.index(".")
        end = dot + 1
        while end < len(s) and s[end].isdigit():
            end += 1
        frac = s[dot + 1:end].rstrip("0")
        # Truncate to millisecond/microsecond precision only if identical, keep exact digits stripped of trailing 0s
        if frac:
            s = s[:dot + 1] + frac + s[end:]
        else:
            s = s[:dot] + s[end:]
    return s


def compare_toml_json(got, want) -> bool:
    if type(got) is not type(want):
        return False
    if isinstance(want, list):
        return len(got) == len(want) and all(compare_toml_json(g, w) for g, w in zip(got, want))
    if isinstance(want, dict):
        if set(want.keys()) == {"type", "value"} and set(got.keys()) == {"type", "value"} and isinstance(want["type"], str):
            if got["type"] != want["type"]:
                return False
            t = want["type"]
            gv, wv = got["value"], want["value"]
            if t == "float":
                if wv == "nan":
                    return gv == "nan"
                if wv in ("inf", "+inf", "-inf"):
                    return gv == wv.lstrip("+")
                gf, wf = float(gv), float(wf_str := wv)
                if math.isnan(wf):
                    return math.isnan(gf)
                if wf == 0.0 and gf == 0.0:
                    return math.copysign(1.0, gf) == math.copysign(1.0, wf)
                return gf == wf
            if t in ("datetime", "datetime-local", "time-local"):
                return norm_dt(gv) == norm_dt(wv)
            return gv == wv
        if set(got.keys()) != set(want.keys()):
            return False
        return all(compare_toml_json(got[k], want[k]) for k in want)
    return got == want


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/toml-test"
    tests_dir = os.path.join(suite_dir, "tests")
    list_file = os.path.join(tests_dir, "files-toml-1.0.0")
    if not os.path.isfile(list_file):
        print(f"error: {list_file} not found; clone https://github.com/toml-lang/toml-test first", file=sys.stderr)
        return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_toml.goose")
    tm_bin = os.path.join(out_dir, "toml")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-p", "tm", "-o", "contrib/gooseyacc-toml/gooseyacc_toml.goose",
                        "contrib/gooseyacc-toml/toml.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", tm_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    lines = [l.strip() for l in open(list_file) if l.strip()]
    valid_files = [l for l in lines if l.startswith("valid/") and l.endswith(".toml")]
    invalid_files = [l for l in lines if l.startswith("invalid/") and l.endswith(".toml")]

    v_pass = v_fail = i_pass = i_fail = 0
    failures = []

    for rel in valid_files:
        tpath = os.path.join(tests_dir, rel)
        jpath = tpath[:-5] + ".json"
        r = subprocess.run([tm_bin, "--to-json", tpath], capture_output=True, timeout=5)
        if r.returncode != 0:
            v_fail += 1
            failures.append((rel, f"REJECTED valid: {r.stderr.decode('utf-8', 'replace').strip()}"))
            continue
        try:
            got = json.loads(r.stdout.decode("utf-8"))
            want = json.loads(open(jpath, encoding="utf-8").read())
            if compare_toml_json(got, want):
                v_pass += 1
            else:
                v_fail += 1
                failures.append((rel, f"VALUE MISMATCH\n    got : {json.dumps(got)[:180]}\n    want: {json.dumps(want)[:180]}"))
        except Exception as e:
            v_fail += 1
            failures.append((rel, f"BAD JSON OUTPUT: {e}"))

    for rel in invalid_files:
        tpath = os.path.join(tests_dir, rel)
        r = subprocess.run([tm_bin, "--validate", tpath], capture_output=True, timeout=5)
        if r.returncode == 1:
            i_pass += 1
        else:
            i_fail += 1
            failures.append((rel, f"ACCEPTED invalid (rc={r.returncode})"))

    total = v_pass + v_fail + i_pass + i_fail
    print(f"toml-lang/toml-test v1.0.0 ({total} cases): valid {v_pass}/{v_pass + v_fail}  "
          f"invalid {i_pass}/{i_pass + i_fail}")
    for rel, why in failures[:30]:
        print(f"  FAIL: {rel} -> {why}")
    if len(failures) > 30:
        print(f"  ... and {len(failures) - 30} more")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
