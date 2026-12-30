#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -n "${GOOSE_BIN:-}" ]; then
    GOOSE="$GOOSE_BIN"
elif [ -x "/home/a/repo/github.com/aardappel/goose/build/goose" ]; then
    GOOSE="/home/a/repo/github.com/aardappel/goose/build/goose"
else
    GOOSE="goose"
fi

echo "==> Checking formatting"
"$GOOSE" format --check "$DIR/gooseyacc.goose" "$DIR/types.goose" "$DIR/reader.goose" "$DIR/lalr.goose" "$DIR/emit.goose" "$DIR/scan.goose" "$DIR/pull.goose"

echo "==> Building gooseyacc"
"$GOOSE" build -o "$DIR/gooseyacc" "$DIR/gooseyacc.goose"

mkdir -p "$DIR/out"

run_case() {
    local name="$1"
    local prefix="$2"
    shift 2
    local yfile="$DIR/examples/${name}.y"
    local out_file="$DIR/out/${name}.goose"
    local out_v="$DIR/out/${name}.output"

    echo "==> Testing $name (-p $prefix $*)"
    "$DIR/gooseyacc" "$@" -p "$prefix" -o "$out_file" -v "$out_v" "$yfile"
    grep -q "0 shift/reduce, 0 reduce/reduce conflicts reported" "$out_v"
    "$GOOSE" check "$out_file"
    "$GOOSE" "$out_file"
}

run_case calc yy
run_case ast sql
run_case features feat
run_case json js -pull
grep -q "0 LL(1) conflicts" "$DIR/out/json.output"

echo "==> Testing pg (-p pg)"
"$DIR/gooseyacc" -p pg -o "$DIR/out/pg.goose" -v "$DIR/out/pg.output" "$DIR/examples/pg.y"
grep -q "0 shift/reduce, 0 reduce/reduce conflicts reported" "$DIR/out/pg.output"
"$GOOSE" check --stats "$DIR/out/pg.goose"
"$GOOSE" build --stack-reserve 64M -o "$DIR/out/pg_smoke" "$DIR/out/pg.goose"
"$DIR/out/pg_smoke"

echo "==> All tests passed!"
