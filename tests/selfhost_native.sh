#!/usr/bin/env bash
# Check the direct AST emitter's subset and the driver's native ELF path against recorded goldens.
set -euo pipefail
cd "$(dirname "$0")/.."
export LC_ALL=C

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ROOT="$PWD"; source tests/native_bin.sh
driver=$(native_bin) || exit 2
YERUX_GDB_BIN="$driver" bash tests/gdb_native.sh
export YX_IO_TEST=hello_env
"$driver" build selfhost/native.yx -o "$tmp/native" >/dev/null

# expected stdout, exit status and first stderr line: tests/expected/selfhost_native/<name>.{out,code,err1} for the
# hand-written subset programs (recorded once from the Rust native backend), tests/expected/<name>.{out,code,stderr}
# for the corpus (the goldens run_all.sh checks every backend against)
compare() { # file: build with the self-hosted native backend and compare stdout and exit status with the golden
  local file=$1 backend=${2:-ast} name stdin=/dev/null out code err1
  name=$(basename "$file" .yx)
  local -a av=()
  [[ -f tests/$name.stdin ]] && stdin=tests/$name.stdin
  [[ -f tests/$name.args ]] && mapfile -t av <"tests/$name.args"
  [[ -f ${file%.yx}.stdin ]] && stdin=${file%.yx}.stdin
  [[ -f ${file%.yx}.args ]] && mapfile -t av <"${file%.yx}.args"
  if [[ $file == tests/selfhost/native/* ]]; then
    out=tests/expected/selfhost_native/$name.out; code=tests/expected/selfhost_native/$name.code; err1=tests/expected/selfhost_native/$name.err1
  else
    out=tests/expected/$name.out; code=tests/expected/$name.code; err1=
    [[ -f tests/expected/$name.stderr ]] && err1=tests/expected/$name.stderr
  fi
  [[ -f $out && -f $code ]] || return 3
  if [[ $backend == ast ]]; then
    "$driver" --emit-ast "$file" -o "$tmp/prog.ast" >/dev/null 2>"$tmp/native.err" || return 2
    "$tmp/native" "$tmp/prog.ast" -o "$tmp/self.bin" >/dev/null 2>"$tmp/native.err" || return 2
  else
    YERUX_CC="$tmp/no-cc" "$driver" build --native "$file" -o "$tmp/self.bin" >/dev/null 2>"$tmp/native.err" || return 2
  fi
  local rc_self=0
  timeout 10 "$tmp/self.bin" "${av[@]}" <"$stdin" >"$tmp/self.out" 2>"$tmp/self.err" || rc_self=$?
  if [[ $rc_self != "$(cat "$code")" ]] || ! cmp -s "$tmp/self.out" "$out"; then
    printf 'selfhost native: %s differs from its golden (self %s, want %s)\n' "$file" "$rc_self" "$(cat "$code")" >&2
    diff "$out" "$tmp/self.out" | head -n 8 >&2 || true
    return 1
  fi
  # a panic keeps its first line
  if [[ $rc_self == 101 && -n $err1 ]] && [[ $(head -n1 "$tmp/self.err") != "$(head -n1 "$err1")" ]]; then
    printf 'selfhost native: %s panics with a different message\n' "$file" >&2
    return 1
  fi
  return 0
}

failures=0
subset=0
for file in tests/selfhost/native/*.yx; do
  status=0
  compare "$file" || status=$?
  if [[ $status == 0 ]]; then subset=$((subset + 1)); else printf 'selfhost native: %s failed (%s)\n' "$file" "$status" >&2; failures=$((failures + 1)); fi
done
printf 'selfhost native: %d hand-written subset programs match their goldens\n' "$subset"

# the unsupported constructs are named, with exit code 3
printf 'fn main() {\n  let f = 1.5\n  print(f)\n}\n' >"$tmp/out_of_subset.yx"
"$driver" --emit-ast "$tmp/out_of_subset.yx" -o "$tmp/o.ast" >/dev/null 2>&1
status=0
"$tmp/native" "$tmp/o.ast" -o "$tmp/o.bin" >/dev/null 2>"$tmp/o.err" || status=$?
if [[ $status != 3 ]] || ! grep -q '^native: unsupported:' "$tmp/o.err"; then
  printf 'selfhost native: an out-of-subset program should exit 3 naming the construct (exit %s)\n' "$status" >&2
  failures=$((failures + 1))
fi

# A compiler crash is distinct from an unsupported construct, so require these
# programs to compile and run before measuring the optional subset.
required() {
  local file=$1 backend=$2 status=0
  compare "$file" "$backend" || status=$?
  if [[ $status != 0 ]]; then
    printf 'selfhost native (%s): %s failed (%s)\n' "$backend" "$file" "$status" >&2
    cat "$tmp/native.err" >&2
    return 1
  fi
}

# Reproduce the previously overflowing compiler invocation under the ordinary Linux stack limit.
(
  ulimit -S -s 8192
  for backend in ast elf; do
    required tests/nesting_near_limit.yx "$backend"
    required tests/conf_comptime_depth_999.yx "$backend"
  done
)
required examples/01_lists.yx ast
required tests/eval_order_listset.yx ast
required tests/agg_enum_payloads.yx ast
required tests/agg_enum_in_struct.yx ast
required tests/panic_string_place.yx ast

# Common AST emitter rejections are handled by the driver used in releases.
required tests/drop_flow.yx elf
required tests/generic_function_item.yx elf
required tests/std_toml_int_extremes.yx elf

# how much of the corpus is inside the subset
tried=0; inside=0; outside=0
for file in examples/*.yx tests/*.yx; do
  case "${file##*/}" in e[0-9]*) continue ;; esac
  tried=$((tried + 1))
  status=0
  compare "$file" || status=$?
  case $status in
    0) inside=$((inside + 1)) ;;
    1) failures=$((failures + 1)) ;;
    *) outside=$((outside + 1)) ;;
  esac
done
printf 'selfhost native: %d of %d corpus programs compile with the direct AST emitter and match their goldens (%d outside the subset)\n' \
  "$inside" "$tried" "$outside"
if [[ $inside -lt ${SELFHOST_NATIVE_FLOOR:-85} ]]; then
  printf 'selfhost native: fell below %d corpus programs\n' "${SELFHOST_NATIVE_FLOOR:-85}" >&2
  failures=$((failures + 1))
fi
[[ $failures == 0 ]]
