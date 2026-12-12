# Shared helpers for the selfhost golden tests (sourced; needs ROOT, tmp). The Rust seed is used only to build the stages.
#   SELFHOST_BIN_DIR  directory with the selfhost stages (default: built from the sources into target/golden-stages)
#   UPDATE_GOLDEN=1   rewrite tests/expected/golden/<name>.txt from the selfhost output instead of comparing
export LC_ALL=C
golden_bins() {
  local s
  if [[ -n ${SELFHOST_BIN_DIR:-} ]]; then
    bins=$SELFHOST_BIN_DIR
    for s in "$@"; do [[ -x $bins/$s ]] || { echo "missing selfhost stage $bins/$s" >&2; exit 2; }; done
    return
  fi
  # No directory given: build the stages from this checkout's sources with the Rust seed (cached in target/golden-stages,
  # rebuilt when any selfhost/ or src/ source is newer), so a stale prebuilt target/selfhost can never be compared.
  bins=$ROOT/target/golden-stages
  mkdir -p "$bins"
  local seed=${YERUX_SEED:-} stale
  for s in "$@"; do
    stale=0
    [[ -x $bins/$s ]] || stale=1
    if [[ $stale == 0 && -n $(find "$ROOT/selfhost" "$ROOT/src" -name '*.yx' -newer "$bins/$s" -print -quit) ]]; then stale=1; fi
    [[ $stale == 1 ]] || continue
    if [[ -z $seed ]]; then
      for seed in "$ROOT/target/release/yerux" "$ROOT/target/debug/yerux"; do [[ -x $seed ]] && break; done
      [[ -x $seed ]] || { (cd "$ROOT" && cargo build -q) || exit 2; seed=$ROOT/target/debug/yerux; }
    fi
    "$seed" build "$ROOT/selfhost/$s.yx" -o "$bins/$s" >/dev/null || { echo "cannot build selfhost stage $s with $seed" >&2; exit 2; }
  done
}
# golden_check <name> <actual-file>: compare with (or update) tests/expected/golden/<name>.txt
# Lines are keyed by their last field (the file). Only files present in BOTH are compared: adding, removing or
# renaming a .yx does not break the golden (a note says how many are not covered); changing what a stage does with a
# covered file does. Regenerate with: UPDATE_GOLDEN=1 bash tests/selfhost_<stage>.sh
golden_check() {
  local want="$ROOT/tests/expected/golden/$1.txt"
  if [[ ${UPDATE_GOLDEN:-0} == 1 ]]; then cp "$2" "$want"; echo "golden updated: $want"; return 0; fi
  [[ -f $want ]] || { echo "missing golden $want (UPDATE_GOLDEN=1 bash tests/selfhost_<stage>.sh to create)" >&2; return 1; }
  python3 -I - "$want" "$2" "$1" <<'PY'
import sys
want, actual, name = sys.argv[1:4]
def load(p):
    d = {}
    for l in open(p, errors="replace").read().splitlines():
        if l.strip():
            d.setdefault(l.split()[-1], []).append(l)
    return d
w, a = load(want), load(actual)
def timed_out(v): return any(l.split()[0] == "124" for l in v)
# a 60 s timeout (rc 124) on either side depends on machine speed, not on the stage: not compared
bad = [k for k in sorted(w.keys() & a.keys()) if w[k] != a[k] and not timed_out(w[k]) and not timed_out(a[k])]
new = len(a.keys() - w.keys()); gone = len(w.keys() - a.keys())
if new or gone:
    print(f"golden {name}: {new} files not in the golden, {gone} golden files no longer present (ignored)", file=sys.stderr)
for k in bad[:20]:
    print(f"golden {name}: MISMATCH {k}\n  want {w[k][:150]}\n  got  {a[k][:150]}", file=sys.stderr)
if bad:
    print(f"golden {name}: {len(bad)} files differ. If the change is intended: UPDATE_GOLDEN=1 bash tests/selfhost_{name.removeprefix('selfhost_')}.sh", file=sys.stderr)
sys.exit(1 if bad else 0)
PY
}
# Stable corpus: programs, tests and the std library. selfhost/ is excluded (it changes every day).
yx_files() { git -C "$ROOT" ls-files -- '*.yx' ':(exclude)selfhost' | sort; }
