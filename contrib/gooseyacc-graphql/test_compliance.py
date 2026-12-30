#!/usr/bin/env python3
"""Validate gooseyacc-graphql against graphql/graphql-js official parser test suite.

Extracts:
  - kitchenSinkQuery.ts and kitchenSinkSDL.ts (full GraphQL query + SDL kitchen sinks)
  - Standard parse(...) valid documents and expectSyntaxError(...) invalid documents
    from src/language/__tests__/parser-test.ts and schema-parser-test.ts
    (excluding option-gated / experimental flag tests).

Usage:
    ./contrib/gooseyacc-graphql/test_compliance.py [/path/to/graphql-js]
"""
import os
import re
import subprocess
import sys
import tempfile


def js_unescape(s: str) -> str:
    """Decode JS/TS single-quoted or template string escapes."""
    out = []
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c == "\\" and i + 1 < n:
            nx = s[i + 1]
            if nx == "n":
                out.append("\n"); i += 2
            elif nx == "r":
                out.append("\r"); i += 2
            elif nx == "t":
                out.append("\t"); i += 2
            elif nx == "b":
                out.append("\b"); i += 2
            elif nx == "f":
                out.append("\f"); i += 2
            elif nx in ("'", '"', "`", "\\", "$"):
                out.append(nx); i += 2
            elif nx == "u":
                if i + 2 < n and s[i + 2] == "{":
                    end = s.index("}", i + 3)
                    out.append(chr(int(s[i + 3:end], 16)))
                    i = end + 1
                else:
                    out.append(chr(int(s[i + 2:i + 6], 16)))
                    i += 6
            elif nx == "x":
                out.append(chr(int(s[i + 2:i + 4], 16)))
                i += 4
            else:
                out.append(nx); i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def dedent_ts(s: str) -> str:
    lines = s.split("\n")
    if lines and lines[0].strip() == "":
        lines = lines[1:]
    if lines and lines[-1].strip() == "":
        lines = lines[:-1]
    indents = [len(l) - len(l.lstrip(" ")) for l in lines if l.strip()]
    min_indent = min(indents) if indents else 0
    return "\n".join(l[min_indent:] for l in lines)


def extract_string_arg(src: str, pos: int):
    """Parse a single JS string literal, template literal, String.raw`...`, or dedent`...` at pos.
    Returns (text, end_pos) or (None, pos) if not a pure literal (e.g. contains ${...})."""
    n = len(src)
    while pos < n and src[pos] in " \t\n\r":
        pos += 1
    if pos >= n:
        return None, pos

    is_dedent = False
    is_raw = False
    if src.startswith("dedent`", pos):
        is_dedent = True
        pos += 6
    elif src.startswith("String.raw`", pos):
        is_raw = True
        pos += 10

    q = src[pos]
    if q not in ("'", '"', "`"):
        return None, pos

    pos += 1
    start = pos
    while pos < n:
        c = src[pos]
        if c == "\\" and not is_raw:
            pos += 2
            continue
        if q == "`" and c == "$" and pos + 1 < n and src[pos + 1] == "{":
            return None, pos  # interpolation
        if c == q:
            raw = src[start:pos]
            text = raw if is_raw else js_unescape(raw)
            if is_dedent:
                text = dedent_ts(text)
            return text, pos + 1
        pos += 1
    return None, pos


def extract_ts_tests(path: str):
    """Extract (valid_cases, invalid_cases) from a graphql-js parser test file."""
    src = open(path, encoding="utf-8").read()
    valid = []
    invalid = []

    # Split into `it('...', () => { ... });` blocks so we can skip option/experimental tests
    it_pat = re.compile(r"\bit\(\s*(['\"])(.*?)\1\s*,\s*\(\)\s*=>\s*\{")
    matches = list(it_pat.finditer(src))
    skip_titles = (
        "maxTokens",
        "maxLexicalTokens",
        "maxSourceLength",
        "maxComments",
        "comment",
        "experimental",
        "allowEmptySelectionSets",
        "empty selection set",
        "fragment defined variables",
        "fragment spread arguments",
        "fragment with variable description",
        "allows parsing without source location",
        "legacy",
        "tokenCount",
    )

    for idx, m in enumerate(matches):
        title = m.group(2)
        if any(sk.lower() in title.lower() for sk in skip_titles):
            continue
        start = m.end()
        end = matches[idx + 1].start() if idx + 1 < len(matches) else len(src)
        block = src[start:end]

        # Extract expectSyntaxError(...)
        for em in re.finditer(r"\bexpectSyntaxError\(\s*", block):
            text, after = extract_string_arg(block, em.end())
            if text is None:
                continue
            rest = block[after:after + 20].lstrip()
            if rest.startswith(","):
                continue  # has ParseOptions second arg
            invalid.append((f"{os.path.basename(path)} :: {title}", text))

        # Extract bare parse(...) (not inside expectToThrow / expect(() => parse(...)).to.throw)
        for pm in re.finditer(r"(?<![A-Za-z0-9_.])parse\(\s*", block):
            # Ignore parse calls inside expectSyntaxError or expectToThrow
            prefix = block[max(0, pm.start() - 40):pm.start()]
            if "expectToThrow" in prefix or "expect(() =>" in prefix:
                continue
            text, after = extract_string_arg(block, pm.end())
            if text is None:
                continue
            rest = block[after:after + 20].lstrip()
            if rest.startswith(","):
                continue  # has ParseOptions second arg
            valid.append((f"{os.path.basename(path)} :: {title}", text))

    return valid, invalid


def extract_kitchen_sink(path: str) -> str:
    src = open(path, encoding="utf-8").read()
    idx = src.index("=") + 1
    text, _ = extract_string_arg(src, idx)
    assert text is not None, f"failed to extract string from {path}"
    return text


def main() -> int:
    pkg_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(os.path.dirname(pkg_dir))
    suite_dir = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gooseyacc-suites/graphql-js"

    ks_query_path = os.path.join(suite_dir, "src/__testUtils__/kitchenSinkQuery.ts")
    ks_sdl_path = os.path.join(suite_dir, "src/__testUtils__/kitchenSinkSDL.ts")
    parser_test_path = os.path.join(suite_dir, "src/language/__tests__/parser-test.ts")
    schema_test_path = os.path.join(suite_dir, "src/language/__tests__/schema-parser-test.ts")
    for p in (ks_query_path, ks_sdl_path, parser_test_path, schema_test_path):
        if not os.path.isfile(p):
            print(f"error: {p} not found; clone https://github.com/graphql/graphql-js first", file=sys.stderr)
            return 2

    goose = os.environ.get("GOOSE_BIN", "")
    if not goose:
        cand = "/home/a/repo/github.com/aardappel/goose/build/goose"
        goose = cand if os.path.isfile(cand) else "goose"

    out_dir = os.path.join(repo_root, "out")
    os.makedirs(out_dir, exist_ok=True)
    gy_bin = os.path.join(repo_root, "gooseyacc")
    pkg_goose = os.path.join(pkg_dir, "gooseyacc_graphql.goose")
    gql_bin = os.path.join(out_dir, "graphql")

    if not os.path.isfile(pkg_goose):
        if not os.path.isfile(gy_bin):
            subprocess.run([goose, "build", "-o", gy_bin, os.path.join(repo_root, "gooseyacc.goose")], check=True)
        subprocess.run([gy_bin, "-l", "-p", "gql", "-o", "contrib/gooseyacc-graphql/gooseyacc_graphql.goose",
                        "contrib/gooseyacc-graphql/graphql.y"], cwd=repo_root, check=True)
    subprocess.run([goose, "build", "--cc", "clang", "-O2", "-o", gql_bin,
                    os.path.join(pkg_dir, "cli.goose")], check=True)

    valid_cases = [
        ("kitchenSinkQuery.ts", extract_kitchen_sink(ks_query_path)),
        ("kitchenSinkSDL.ts", extract_kitchen_sink(ks_sdl_path)),
    ]
    invalid_cases = []
    for p in (parser_test_path, schema_test_path):
        v, inv = extract_ts_tests(p)
        valid_cases.extend(v)
        invalid_cases.extend(inv)

    v_pass = v_fail = i_pass = i_fail = 0
    failures = []

    with tempfile.NamedTemporaryFile("wb", suffix=".graphql", delete=False) as tf:
        tmp_path = tf.name
    try:
        for name, text in valid_cases:
            with open(tmp_path, "wb") as f:
                f.write(text.encode("utf-8"))
            r = subprocess.run([gql_bin, "--validate", tmp_path], capture_output=True, timeout=5)
            if r.returncode == 0:
                v_pass += 1
            else:
                v_fail += 1
                failures.append((name, text, f"REJECTED valid: {r.stderr.decode('utf-8', 'replace').strip()}"))

        for name, text in invalid_cases:
            with open(tmp_path, "wb") as f:
                f.write(text.encode("utf-8"))
            r = subprocess.run([gql_bin, "--validate", tmp_path], capture_output=True, timeout=5)
            if r.returncode == 1:
                i_pass += 1
            else:
                i_fail += 1
                failures.append((name, text, f"ACCEPTED invalid (rc={r.returncode})"))
    finally:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)

    total = v_pass + v_fail + i_pass + i_fail
    print(f"graphql/graphql-js parser suite ({total} cases): valid {v_pass}/{v_pass + v_fail}  "
          f"invalid {i_pass}/{i_pass + i_fail}")
    for name, text, why in failures[:25]:
        snippet = text.replace("\n", "\\n")[:90]
        print(f"  FAIL: {name}: {snippet!r} -> {why}")
    return 0 if not failures else 1


if __name__ == "__main__":
    sys.exit(main())
