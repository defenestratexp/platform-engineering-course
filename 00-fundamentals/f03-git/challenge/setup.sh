#!/usr/bin/env bash
# Builds the f03 starting state in work/:
#   work/origin.git   a bare repo standing in for the shared remote
#   work/humanize     your clone of it, with some local history you'll need
# History is generated with fixed authors and dates, so it is the same every time.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3

W="$DRILL_DIR/work"
if [ -d "$W" ]; then
    echo "work/ already exists. Run ./teardown.sh first for a fresh start." >&2
    exit 1
fi
mkdir -p "$W"
git init -q --bare -b main "$W/origin.git"
git clone -q "$W/origin.git" "$W/humanize" 2>/dev/null
cd "$W/humanize"
git config user.name "Course Learner"
git config user.email "learner@example.com"
git config commit.gpgsign false

day=0
commit() {  # commit <author> <message>
    day=$((day + 1))
    local d; d=$(printf '2026-04-%02dT10:%02d:00+00:00' $(( (day + 1) / 2 + 1 )) $(( (day * 7) % 60 )))
    local who=$1; shift
    git add -A
    GIT_AUTHOR_NAME="$who" GIT_AUTHOR_EMAIL="$(echo "$who" | tr 'A-Z ' 'a-z.')@example.com" \
    GIT_COMMITTER_NAME="$who" GIT_COMMITTER_EMAIL="$(echo "$who" | tr 'A-Z ' 'a-z.')@example.com" \
    GIT_AUTHOR_DATE="$d" GIT_COMMITTER_DATE="$d" \
        git commit -q -m "$*"
}
note() { mkdir -p docs; printf '%s\n' "$2" >> "docs/$1"; }

# --- the script, version by version -------------------------------------------------
write_v1() {
mkdir -p bin
cat > bin/humanize <<'EOF'
#!/usr/bin/env bash
# humanize: print a byte count using binary units, one decimal place.
set -euo pipefail

n=${1:?usage: humanize BYTES}
units=(B K M G)
i=0
scaled=$((n * 10))
while [ "$scaled" -ge 10240 ] && [ "$i" -lt 3 ]; do
    scaled=$((scaled / 1024))
    i=$((i + 1))
done
if [ "$i" -eq 0 ]; then
    echo "${n}B"
else
    echo "$((scaled / 10)).$((scaled % 10))${units[$i]}"
fi
EOF
chmod +x bin/humanize
}
add_help() {
python3 - <<'EOF'
p = "bin/humanize"; s = open(p).read()
s = s.replace('n=${1:?', 'case ${1:-} in\n    --help) echo "usage: humanize BYTES"; exit 0 ;;\nesac\n\nn=${1:?', 1)
open(p, "w").write(s)
EOF
}
add_t_unit() {
sed -i 's/^units=(B K M G)$/units=(B K M G T)/; s/\[ "\$i" -lt 3 \]/[ "$i" -lt 4 ]/' bin/humanize
}
tidy_loop() {   # the regression hides in here
python3 - <<'EOF'
p = "bin/humanize"; s = open(p).read()
s = s.replace('i=0\nscaled=$((n * 10))\nwhile [ "$scaled" -ge 10240 ] && [ "$i" -lt 4 ]; do',
              'max=$(( ${#units[@]} - 1 ))\ni=0\nscaled=$((n * 10))\nwhile [ "$scaled" -gt 10240 ] && [ "$i" -lt "$max" ]; do', 1)
open(p, "w").write(s)
EOF
}
add_h_alias() {
sed -i 's/^    --help) echo/    -h|--help) echo/' bin/humanize
}
add_si() {
python3 - <<'EOF'
p = "bin/humanize"; s = open(p).read()
s = s.replace('case ${1:-} in\n', 'base=1024\nsuffix=\ncase ${1:-} in\n', 1)
s = s.replace('exit 0 ;;\nesac', 'exit 0 ;;\n    --si) base=1000; suffix=B; shift ;;\nesac', 1)
s = s.replace('units=(B K M G T)\n', 'units=(B K M G T)\nif [ "$base" -eq 1000 ]; then units=(B k M G T); fi\n', 1)
s = s.replace('while [ "$scaled" -ge 10240 ]', 'while [ "$scaled" -ge $((base * 10)) ]', 1)
s = s.replace('    scaled=$((scaled / 1024))', '    scaled=$((scaled / base))', 1)
s = s.replace('${units[$i]}"', '${units[$i]}${suffix}"', 1)
open(p, "w").write(s)
EOF
}
doc_si() {
sed -i 's/echo "usage: humanize BYTES"; exit 0/echo "usage: humanize [--si] BYTES"; exit 0/' bin/humanize
}

# --- published history ------------------------------------------------------------
write_v1
mkdir -p tests
cat > tests/basic.sh <<'EOF'
#!/usr/bin/env bash
# Smoke tests for bin/humanize. Exit 0 when all pass.
set -u
h="$(dirname "$0")/../bin/humanize"
ok=0
check() { local got; got=$("$h" "$1"); [ "$got" = "$2" ] || { echo "humanize $1: got '$got', want '$2'"; ok=1; }; }
check 0 0B
check 512 512B
check 1536 1.5K
check 3221225472 3.0G
exit $ok
EOF
chmod +x tests/basic.sh
commit "Alex Chen" "Add humanize: byte counts in binary units"
printf '# humanize\n\nPrint a byte count in human units: `bin/humanize 1536` prints `1.5K`.\n' > README.md
commit "Alex Chen" "Add README"
add_help
commit "Alex Chen" "Add --help"
note design.md "Units are binary (1024). One decimal place, truncated, never rounded up."
commit "Priya Nair" "Document the rounding rule"
printf 'test:\n\ttests/basic.sh\n' > Makefile
commit "Priya Nair" "Add a make target for the tests"
git tag -a v1.0 -m "humanize 1.0" 2>/dev/null
add_t_unit
commit "Alex Chen" "Support terabytes"
printf '# Changelog\n\n## 1.1\n- Terabytes.\n' > CHANGELOG.md
commit "Alex Chen" "Start a changelog"
note design.md "Inputs are whole bytes. Negative numbers are not supported."
commit "Priya Nair" "Note the input rules"
BRANCH_POINT=$(git rev-parse HEAD)
printf 'bin/humanize is the whole tool. Keep it dependency-free.\n' > CONTRIBUTING.md
commit "Jordan Lee" "Add CONTRIBUTING"
note faq.md "Q: Why K and not KiB? A: Short output fits narrow dashboards."
commit "Jordan Lee" "Start an FAQ"
note faq.md "Q: Why truncate? A: So 1023 bytes never displays as 1.0K."
commit "Priya Nair" "FAQ: truncation"
tidy_loop
commit "Jordan Lee" "Tidy the scaling loop: derive the limit from the units table"
note design.md "The units table is the single source of truth for the largest unit."
commit "Jordan Lee" "Design note on the units table"
printf '\n## 1.2\n- Internal tidy-ups.\n' >> CHANGELOG.md
commit "Jordan Lee" "Changelog for 1.2"
add_h_alias
commit "Alex Chen" "Accept -h as well as --help"
note faq.md "Q: Can it read stdin? A: Not yet."
commit "Priya Nair" "FAQ: stdin"
printf '\nRun the tests with `make test`.\n' >> README.md
commit "Priya Nair" "README: how to run the tests"
note design.md "Exit status is 0 on success and non-zero on bad input (set -u, set -e)."
commit "Alex Chen" "Design note on exit status"
printf '\n## 1.3\n- -h alias.\n' >> CHANGELOG.md
commit "Alex Chen" "Changelog for 1.3"
note faq.md "Q: Does it support PB? A: Add a unit to the table."
commit "Jordan Lee" "FAQ: bigger units"
printf '*.swp\n.DS_Store\n' > .gitignore
commit "Jordan Lee" "Add .gitignore"
note design.md "Output always ends with a unit letter."
commit "Priya Nair" "Design note on output format"
git push -q origin main v1.0 2>/dev/null

# --- your local, unpushed work on feature/si --------------------------------------
git switch -q -c feature/si "$BRANCH_POINT"
add_si
commit "Course Learner" "Add --si for decimal units (1000, kB, MB)"
doc_si
commit "Course Learner" "Mention --si in the usage text"
git switch -q main
git pull -q --ff-only 2>/dev/null || true
git branch -q -D feature/si

git rev-parse origin/main > "$W/.published"
echo
echo "Ready. Read README.md for the ticket. Your clone is work/humanize."
