#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

if [ -n "${GOOSE_BIN:-}" ]; then
    GOOSE="$GOOSE_BIN"
elif [ -x "/home/a/repo/github.com/aardappel/goose/build/goose" ]; then
    GOOSE="/home/a/repo/github.com/aardappel/goose/build/goose"
else
    GOOSE="goose"
fi

echo "==> Checking formatting"
"$GOOSE" format --check gooseyacc.goose types.goose reader.goose lalr.goose emit.goose scan.goose pull.goose

echo "==> Building gooseyacc"
"$GOOSE" build -o gooseyacc gooseyacc.goose

mkdir -p out

run_example() {
    local name="$1"
    local prefix="$2"
    shift 2
    local yfile="examples/${name}.y"
    local out_file="out/${name}.goose"
    local out_v="out/${name}.output"

    echo "==> Testing example $name (-p $prefix $*)"
    ./gooseyacc "$@" -p "$prefix" -o "$out_file" -v "$out_v" "$yfile"
    grep -q "0 shift/reduce, 0 reduce/reduce conflicts reported" "$out_v"
    "$GOOSE" check "$out_file"
    "$GOOSE" "$out_file"
}

run_contrib() {
    local pkg="$1"
    local prefix="$2"
    local ybase="$3"
    shift 3
    local dir="contrib/gooseyacc-${pkg}"
    local yfile="${dir}/${ybase}.y"
    local pkg_file="${dir}/gooseyacc_${pkg}.goose"
    local cli_file="${dir}/cli.goose"
    local out_v="out/${pkg}.output"

    echo "==> Generating & testing package gooseyacc_${pkg} (-p $prefix $*)"
    ./gooseyacc -l "$@" -p "$prefix" -o "$pkg_file" -v "$out_v" "$yfile"
    grep -q "0 shift/reduce, 0 reduce/reduce conflicts reported" "$out_v"
    "$GOOSE" check "$cli_file"
    if [ "$pkg" = "pgsql" ] || [ "$pkg" = "goose" ]; then
        "$GOOSE" check --stats "$cli_file"
        "$GOOSE" build --stack-reserve 64M -o "out/${pkg}_smoke" "$cli_file"
        "./out/${pkg}_smoke"
    else
        "$GOOSE" "$cli_file"
    fi
}

run_example calc     yy
run_example ast      sql
run_example features feat
run_example par_lalr pl   -fixed-stack

run_contrib json     js   json     -pull
grep -q "0 LL(1) conflicts" out/json.output
run_contrib json5    j5   json5
run_contrib jmespath jm   jmespath
run_contrib toml     tm   toml
run_contrib graphql  gql  graphql
run_contrib wat      wt   wat      -pull
grep -q "0 LL(1) conflicts" out/wat.output
run_contrib lua      lua  lua
run_contrib c        c    c
run_contrib pgsql    pg   pg
run_contrib graphviz gv   graphviz
run_contrib goose    gs   goose    -fixed-stack

echo "==> Testing all 11 contrib packages imported together"
"$GOOSE" check contrib/test_packages.goose
"$GOOSE" build --stack-reserve 64M -o out/test_packages contrib/test_packages.goose
./out/test_packages

echo "==> All tests passed!"
