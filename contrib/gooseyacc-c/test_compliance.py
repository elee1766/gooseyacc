#!/usr/bin/env python3
"""Validate gooseyacc-c against c-testsuite/c-testsuite (220 C programs in
tests/single-exec/*.c), preprocessed via `clang -E -P -std=c11`, plus invalid
C syntax checks.

Usage:
    ./contrib/gooseyacc-c/test_compliance.py [/path/to/c-testsuite]
"""
import concurrent.futures
import glob
import os
import subprocess
import sys
import tempfile


INVALID_SNIPPETS = [
    ("dangling binary op", "int main(void) { return 1 + ; }"),
    ("unclosed struct", "struct S { int x;"),
    ("missing semicolon", "int main(void) { int x = 1 return x; }"),
    ("dangling else body", "int main(void) { if (1) return 0; else }"),
    ("unclosed comment", "/* unclosed comment\nint main(void) { return 0; }"),
    ("unclosed string", 'int main(void) { char *s = "abc\n"; }'),
    ("empty enum", "enum E { };"),
    ("double operator", "int main(void) { return 1 * / 2; }"),
    ("bad declarator", "int (a, b);"),
    ("trailing comma in call", "int f(int); int main(void) { return f(1,); }"),
]


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/c-testsuite"
    exec_dir = os.path.join(suite_dir, "tests", "single-exec")
    if not os.path.isdir(exec_dir):
        print(f"error: {exec_dir} not found; clone https://github.com/c-testsuite/c-testsuite first", file=sys.stderr)
        return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_c.goose")
    c_bin = os.path.join(out_dir, "c")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-p", "c", "-o", "contrib/gooseyacc-c/gooseyacc_c.goose",
                        "contrib/gooseyacc-c/c.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", c_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    c_files = sorted(glob.glob(os.path.join(exec_dir, "*.c")))
    if not c_files:
        print(f"error: no .c files found in {exec_dir}", file=sys.stderr)
        return 2

    v_pass = v_fail = i_pass = i_fail = 0
    failures = []

    def check_valid(path: str):
        rel = os.path.basename(path)
        pp = subprocess.run(["clang", "-E", "-P", "-std=c11", path], capture_output=True, timeout=10)
        if pp.returncode != 0:
            return rel, False, f"clang -E failed: {pp.stderr.decode('utf-8', 'replace').strip()[:120]}"
        with tempfile.NamedTemporaryFile("wb", suffix=".i", delete=False) as tf:
            tf.write(pp.stdout)
            tpath = tf.name
        try:
            r = subprocess.run([c_bin, "--validate", tpath], capture_output=True, timeout=10)
            if r.returncode == 0:
                return rel, True, ""
            return rel, False, f"REJECTED valid: {r.stderr.decode('utf-8', 'replace').strip()}"
        finally:
            if os.path.exists(tpath):
                os.unlink(tpath)

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        for rel, ok, msg in ex.map(check_valid, c_files):
            if ok:
                v_pass += 1
            else:
                v_fail += 1
                failures.append((rel, msg))

    with tempfile.NamedTemporaryFile("wb", suffix=".i", delete=False) as tf:
        tmp_path = tf.name
    try:
        for name, code in INVALID_SNIPPETS:
            with open(tmp_path, "wb") as f:
                f.write(code.encode("utf-8"))
            r = subprocess.run([c_bin, "--validate", tmp_path], capture_output=True, timeout=5)
            if r.returncode == 1:
                i_pass += 1
            else:
                i_fail += 1
                failures.append((f"invalid:{name}", f"ACCEPTED invalid (rc={r.returncode})"))
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)

    print(f"c-testsuite/c-testsuite ({v_pass + v_fail} C11 files + {len(INVALID_SNIPPETS)} invalid): "
          f"valid {v_pass}/{v_pass + v_fail}  invalid {i_pass}/{i_pass + i_fail}")
    for name, why in failures[:30]:
        print(f"  FAIL: {name} -> {why}")
    if len(failures) > 30:
        print(f"  ... and {len(failures) - 30} more")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
