#!/usr/bin/env python3
"""Validate gooseyacc-lua against the official PUC-Rio Lua 5.4.7 test suite
(lua/lua v5.4.7 testes/*.lua) plus syntax-error rejection checks.

Usage:
    ./contrib/gooseyacc-lua/test_compliance.py [/path/to/lua]
"""
import glob
import os
import subprocess
import sys
import tempfile


INVALID_SNIPPETS = [
    ("dangling binary op", "local x = 1 +"),
    ("assign to call", "foo() = 42"),
    ("assign to paren", "(x) = 1"),
    ("expr as statement", "1 + 2"),
    ("var as statement", "x"),
    ("unclosed long string", "local s = [==[hello]=]"),
    ("unclosed short string", "local s = 'hello\nworld'"),
    ("invalid decimal escape", "local s = '\\999'"),
    ("invalid hex escape", "local s = '\\xZZ'"),
    ("return not last in block", "return 1; local x = 2"),
    ("missing end", "if true then local x = 1"),
    ("missing until", "repeat local x = 1"),
    ("malformed hex float", "local x = 0x1p"),
    ("trailing comma in assign", "a, = 1"),
    ("double comma in table", "local t = {1,,2}"),
]


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/lua"
    testes_dir = os.path.join(suite_dir, "testes")
    if not os.path.isdir(testes_dir):
        print(f"error: {testes_dir} not found; clone https://github.com/lua/lua (v5.4.7) first", file=sys.stderr)
        return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_lua.goose")
    lua_bin = os.path.join(out_dir, "lua")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-p", "lua", "-o", "contrib/gooseyacc-lua/gooseyacc_lua.goose",
                        "contrib/gooseyacc-lua/lua.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", lua_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    lua_files = sorted(glob.glob(os.path.join(testes_dir, "**", "*.lua"), recursive=True))
    if not lua_files:
        print(f"error: no .lua files found under {testes_dir}", file=sys.stderr)
        return 2

    v_pass = v_fail = i_pass = i_fail = 0
    failures = []

    for path in lua_files:
        rel = os.path.relpath(path, testes_dir)
        r = subprocess.run([lua_bin, "--validate", path], capture_output=True, timeout=10)
        if r.returncode == 0:
            v_pass += 1
        else:
            v_fail += 1
            failures.append((rel, f"REJECTED valid: {r.stderr.decode('utf-8', 'replace').strip()}"))

    with tempfile.NamedTemporaryFile("wb", suffix=".lua", delete=False) as tf:
        tmp_path = tf.name
    try:
        for name, code in INVALID_SNIPPETS:
            with open(tmp_path, "wb") as f:
                f.write(code.encode("utf-8"))
            r = subprocess.run([lua_bin, "--validate", tmp_path], capture_output=True, timeout=5)
            if r.returncode == 1:
                i_pass += 1
            else:
                i_fail += 1
                failures.append((f"invalid:{name}", f"ACCEPTED invalid (rc={r.returncode})"))
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)

    total = v_pass + v_fail + i_pass + i_fail
    print(f"PUC-Rio Lua 5.4.7 testes ({v_pass + v_fail} files + {len(INVALID_SNIPPETS)} invalid): "
          f"valid {v_pass}/{v_pass + v_fail}  invalid {i_pass}/{i_pass + i_fail}")
    for name, why in failures[:25]:
        print(f"  FAIL: {name} -> {why}")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
