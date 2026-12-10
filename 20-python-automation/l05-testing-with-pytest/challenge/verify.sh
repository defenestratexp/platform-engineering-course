#!/usr/bin/env bash
# Grades YOUR TESTS and YOUR FIX for retention.py in work/. Everything runs on temporary
# copies of work/, with the challenge's .venv python, and with a decoy `gcloud` first on PATH
# that fails loudly: your tests must bring their own fake.
#   1. your tests pass on your retention.py, with at least 85% line coverage of it
#   2. hidden acceptance tests pass on your retention.py (the bugs are fixed)
#   3. your tests pass on a correct retention.py (they test the contract, not your code)
#   4. mutation testing: for each mutant, one small change is made to the correct
#      retention.py. Each change breaks a rule in the contract. Your tests must FAIL on every
#      mutant. A mutant your tests pass is a bug they would let through.
# hidden.dat holds the correct implementation, the mutants and the acceptance tests
# (compressed, so you aren't tempted to read them).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
m20_venv_require "$DRILL_DIR/requirements.txt"

W="$DRILL_DIR/work"
[ -f "$W/retention.py" ] || fail "work/retention.py not found. Run ./setup.sh first."
ls "$W"/tests/test_*.py >/dev/null 2>&1 || fail "there are no tests/test_*.py files in work/."

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/decoy"
cat > "$T/decoy/gcloud" <<EOF
#!/bin/sh
touch "$T/decoy/CALLED"
echo "decoy gcloud: your tests called the real gcloud on PATH" >&2
exit 99
EOF
chmod +x "$T/decoy/gcloud"
export PATH="$T/decoy:$PATH"
unset RETENTION_WEBHOOK_URL
export PYTHONDONTWRITEBYTECODE=1

"$M20_PY" - "$DRILL_DIR/hidden.dat" "$T" <<'PY' || unrunnable "could not unpack hidden.dat."
import base64, json, sys, zlib
from pathlib import Path
blob = json.loads(zlib.decompress(base64.b64decode(Path(sys.argv[1]).read_text())))
T = Path(sys.argv[2])
(T / "reference.py").write_text(blob["reference"])
(T / "mutants.json").write_text(json.dumps(blob["mutants"]))
acc = T / "acceptance"
for rel, text in blob["acceptance"].items():
    (acc / rel).parent.mkdir(parents=True, exist_ok=True)
    (acc / rel).write_text(text)
PY

# copy work/ (without caches) to a directory and put the given retention.py in it
tree() {
    local dest=$1 impl=$2
    mkdir -p "$dest"
    ( cd "$W" && tar --exclude=__pycache__ --exclude=.pytest_cache --exclude=.coverage -cf - . ) | ( cd "$dest" && tar -xf - )
    cp "$impl" "$dest/retention.py"
}
pytest_in() {  # pytest_in DIR [extra args...]; output in DIR.out
    local d=$1; shift
    ( cd "$d" && timeout 180 "$M20_PY" -m pytest -q -p no:cacheprovider -x "$@" ) >"$d.out" 2>&1
}
failures() { grep -E '^(FAILED|ERROR)|^E  ' "$1" | head -n "${2:-15}" | sed 's/^/    /' >&2; }

info "1. your tests on your retention.py (with coverage)"
tree "$T/mine" "$W/retention.py"
if ! pytest_in "$T/mine" --cov=retention --cov-report=term; then
    failures "$T/mine.out" 25
    [ -f "$T/decoy/CALLED" ] && fail "your tests ran the real 'gcloud' on PATH. Fake it: a stub executable on a monkeypatched PATH, or patch subprocess.run."
    fail "your tests fail on your own retention.py."
fi
[ -f "$T/decoy/CALLED" ] && fail "your tests ran the real 'gcloud' on PATH. Fake it: a stub executable on a monkeypatched PATH, or patch subprocess.run."
cov=$(awk '$1 == "retention.py" {gsub("%","",$NF); print $NF}' "$T/mine.out")
[ -n "$cov" ] || { tail -n 20 "$T/mine.out" | sed 's/^/    /' >&2; unrunnable "could not read the coverage of retention.py."; }
[ "$cov" -ge 85 ] || fail "your tests cover ${cov}% of retention.py's lines; want at least 85%. (pytest --cov=retention --cov-report=term-missing)"
info "coverage ${cov}%"

info "2. acceptance tests on your retention.py"
mkdir -p "$T/acc" && cp -R "$T/acceptance/." "$T/acc/" && cp "$W/retention.py" "$T/acc/retention.py"
if ! ( cd "$T/acc" && timeout 180 "$M20_PY" -m pytest -q -p no:cacheprovider ) >"$T/acc.out" 2>&1; then
    grep -E '^FAILED' "$T/acc.out" | sed 's/ - .*//; s/^FAILED /    failed: /' | head -n 20 >&2
    fail "your retention.py still breaks the contract (the acceptance tests above fail). Write a test for each, then fix the code."
fi

info "3. your tests on a correct retention.py"
tree "$T/ref" "$T/reference.py"
if ! pytest_in "$T/ref"; then
    failures "$T/ref.out" 25
    fail "your tests fail on a correct implementation of the contract. They test something the contract doesn't promise (or use a function that isn't part of the public API)."
fi

info "4. mutation testing"
n=$("$M20_PY" -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$T/mutants.json")
survivors=()
for ((i = 0; i < n; i++)); do
    desc=$("$M20_PY" - "$T" "$i" <<'PY'
import json, sys
from pathlib import Path
T, i = Path(sys.argv[1]), int(sys.argv[2])
desc, a, b = json.loads((T / "mutants.json").read_text())[i]
src = (T / "reference.py").read_text()
assert src.count(a) == 1
(T / f"mutant{i}.py").write_text(src.replace(a, b))
print(desc)
PY
) || unrunnable "mutant $i could not be built; this is a bug in verify.sh."
    tree "$T/m$i" "$T/mutant$i.py"
    if pytest_in "$T/m$i"; then
        survivors+=("$desc"); info "mutant $((i + 1)) survived"
    else
        info "mutant $((i + 1)) killed"
    fi
done
if [ ${#survivors[@]} -gt 0 ]; then
    printf '  your tests PASSED on %d of %d broken versions of retention.py:\n' "${#survivors[@]}" "$n" >&2
    for s in "${survivors[@]}"; do printf '    - %s\n' "$s" >&2; done
    fail "some mutants survived. Write a test that pins down each rule above."
fi
pass "your tests pass on correct code, catch all $n mutants, and your retention.py meets the contract."
