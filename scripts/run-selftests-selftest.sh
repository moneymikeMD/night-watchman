#!/bin/bash
#
# Assertions for run-selftests.py, over throwaway checkouts of tiny suites.
#
# What must not regress: a failing, unstartable or hung suite fails the run and
# is named; every suite found is run; SIGINT reaches a suite at its default
# action even from a parent that ignores it; only a full green run on a clean
# checkout is recorded for push-guard.sh.
#
# Usage: ./scripts/run-selftests-selftest.sh [path-to-run-selftests.py]
# Offline: no network, no credential, nothing written outside the scratch dir.
# Exit 0 if every assertion passes, 1 otherwise.

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${1:-$HERE/run-selftests.py}"
[ -x "$SUT" ] || { echo "cannot execute $SUT" >&2; exit 2; }

FAIL=0
N=0
ok()  { N=$((N + 1)); echo "PASS $N: $1"; }
bad() { N=$((N + 1)); FAIL=$((FAIL + 1)); echo "FAIL $N: $1" >&2; sed 's/^/    | /' "$WORK/out" >&2; }

WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# suite ROOT PATH — write an executable suite whose body is stdin.
suite() {
    mkdir -p "$(dirname "$1/$2")"
    { echo '#!/bin/bash'; cat; } > "$1/$2"
    chmod +x "$1/$2"
}
run() { "$SUT" "$@" >"$WORK/out" 2>&1; RC=$?; }
commit() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -qm x; }

R="$WORK/green"
mkdir -p "$R"; git -C "$R" init -q
suite "$R" scripts/a-selftest.sh <<<'echo quiet-output'
suite "$R" hooks/b-selftest.sh <<<'exit 0'
suite "$R" providers/x/y/c-selftest.sh <<<'exit 0'
for skipped in evals/d-selftest.sh scripts/fixtures/e-selftest.sh docs/node_modules/f-selftest.sh; do
    suite "$R" "$skipped" <<<'exit 1'
done
commit "$R"
STAMP="$R/.git/selftests-passed"

run --root "$R" -j 2
if [ "$RC" = 0 ] && grep -q '^3 suite(s) found, 3 ran, 3 passed, 0 failed' "$WORK/out"; then
    ok "every suite outside the skipped directories runs, and all are counted"
else bad "every suite is run and counted (rc=$RC)"; fi
if grep -q quiet-output "$WORK/out"; then bad "a passing suite's output is held back"
else ok "a passing suite's output is held back"; fi
if [ "$(cat "$STAMP" 2>/dev/null)" = "$(git -C "$R" rev-parse 'HEAD^{tree}')" ]; then
    ok "a full green run on a clean checkout records HEAD's tree"
else bad "a full green run on a clean checkout records HEAD's tree"; fi

run --root "$R" -v
if grep -q quiet-output "$WORK/out"; then ok "-v prints it"; else bad "-v prints it"; fi

rm -f "$STAMP"
run --root "$R" scripts/a-selftest.sh
if [ "$RC" = 0 ] && grep -q '^1 suite(s) found' "$WORK/out" && [ ! -e "$STAMP" ]; then
    ok "a partial run records nothing"
else bad "a partial run records nothing (rc=$RC)"; fi

echo change > "$R/uncommitted"
run --root "$R"
if [ "$RC" = 0 ] && [ ! -e "$STAMP" ]; then ok "a run with uncommitted changes records nothing"
else bad "a run with uncommitted changes records nothing (rc=$RC)"; fi
rm "$R/uncommitted"

run --root "$R" scripts/nope-selftest.sh
if [ "$RC" = 2 ]; then ok "an unknown suite is a usage error"; else bad "an unknown suite is a usage error (rc=$RC)"; fi

suite "$R" scripts/red-selftest.sh <<<'echo the-reason; exit 3'
suite "$R" scripts/mode-selftest.sh <<<'exit 0'
chmod -x "$R/scripts/mode-selftest.sh"
commit "$R"
run --root "$R" -j 3
if [ "$RC" = 1 ] && grep -q '^!!! FAILED: scripts/red-selftest.sh (exit 3)' "$WORK/out" \
    && grep -q 'the-reason' "$WORK/out"; then
    ok "a failing suite fails the run, and is named with its output"
else bad "a failing suite fails the run, and is named with its output (rc=$RC)"; fi
if grep -q '^!!! FAILED: scripts/mode-selftest.sh (could not start)' "$WORK/out" \
    && grep -q '^5 suite(s) found, 5 ran, 3 passed, 2 failed' "$WORK/out"; then
    ok "a suite that cannot start is a failure, and still counted"
else bad "a suite that cannot start is a failure, and still counted"; fi
if [ ! -e "$STAMP" ]; then ok "a red run records nothing"; else bad "a red run records nothing"; fi

H="$WORK/hang"
suite "$H" slow-selftest.sh <<<'sleep 30 & wait'
run --root "$H" --timeout 1
if [ "$RC" = 1 ] && grep -q '^!!! FAILED: slow-selftest.sh (timed out after 1s)' "$WORK/out"; then
    ok "a hung suite is stopped and named"
else bad "a hung suite is stopped and named (rc=$RC)"; fi

mkdir "$WORK/empty"
run --root "$WORK/empty"
if [ "$RC" = 2 ]; then ok "finding no suite is not a pass"; else bad "finding no suite is not a pass (rc=$RC)"; fi

I="$WORK/int"
# shellcheck disable=SC2016  # expanded by the suite, not here
suite "$I" int-selftest.sh <<<'/bin/bash -c '\''kill -INT $$; exit 0'\''; [ $? = 130 ]'
( trap '' INT; "$SUT" --root "$I" ) >"$WORK/out" 2>&1
RC=$?
if [ "$RC" = 0 ]; then ok "SIGINT is at its default in a suite even when the runner's parent ignores it"
else bad "SIGINT is at its default in a suite even when the runner's parent ignores it (rc=$RC)"; fi

# shellcheck disable=SC2016  # expanded by the suite, not here
suite "$I" int-selftest.sh <<<'[ -z "${GIT_DIR:-}" ]'
GIT_DIR="$R/.git" "$SUT" --root "$I" >"$WORK/out" 2>&1
RC=$?
if [ "$RC" = 0 ]; then ok "a hook's GIT_DIR does not reach a suite"
else bad "a hook's GIT_DIR does not reach a suite (rc=$RC)"; fi

echo "$N assertion(s), $((N - FAIL)) passed, $FAIL failed"
[ "$FAIL" = 0 ]
