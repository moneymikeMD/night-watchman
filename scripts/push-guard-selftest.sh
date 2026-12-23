#!/bin/bash
#
# Assertions for push-guard.sh: real pushes from a throwaway clone to a local
# bare repository, with `uname` stubbed so both platforms are covered on either.
#
# What must not regress: script changes without a recorded run are refused on a
# Mac and nowhere else; a merge or a docs commit on top of a covered commit is
# not; and arming a clone keeps every hook that already ran there.
#
# Usage: ./scripts/push-guard-selftest.sh [path-to-push-guard.sh]
# Offline: no network, no credential, nothing written outside the scratch dir.
# Exit 0 if every assertion passes, 1 otherwise.

set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${1:-$HERE/push-guard.sh}"
[ -x "$SUT" ] || { echo "cannot execute $SUT" >&2; exit 2; }

FAIL=0
N=0
ok()  { N=$((N + 1)); echo "PASS $N: $1"; }
bad() { N=$((N + 1)); FAIL=$((FAIL + 1)); echo "FAIL $N: $1" >&2; sed 's/^/    | /' "$WORK/out" >&2; }

WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin" "$WORK/global"
# shellcheck disable=SC2016  # expanded by the stub, not here
printf '#!/bin/bash\necho "${FAKE_UNAME:-Darwin}"\n' > "$WORK/bin/uname"
printf '#!/bin/bash\necho global-commit-msg >> "%s/ran"\n' "$WORK" > "$WORK/global/commit-msg"
chmod +x "$WORK/bin/uname" "$WORK/global/commit-msg"
export PATH="$WORK/bin:$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$WORK/gitconfig"
git config --global user.name t
git config --global user.email t@example.invalid
git config --global init.defaultBranch main
git config --global core.hooksPath "$WORK/global"

git init -q --bare "$WORK/origin.git"
C="$WORK/clone"
git clone -q "$WORK/origin.git" "$C" 2>/dev/null
mkdir -p "$C/scripts/lib"
cp "$SUT" "$C/scripts/push-guard.sh"
cp "$HERE/lib/kit.sh" "$C/scripts/lib/kit.sh"
commit() { git -C "$C" add -A && git -C "$C" commit -qm "$1"; }
push() { git -C "$C" push -q origin "$@" >"$WORK/out" 2>&1; RC=$?; }
record() { git -C "$C" rev-parse "${1:-HEAD}^{tree}" >> "$C/.git/selftests-passed"; }
guard() { ( cd "$C" && scripts/push-guard.sh "$@" ) >"$WORK/out" 2>&1; RC=$?; }
commit base
push main

guard --status
if [ "$RC" = 1 ]; then ok "a clone starts unarmed"; else bad "a clone starts unarmed (rc=$RC)"; fi
guard --install
guard --status
if [ "$RC" = 0 ]; then ok "--install arms it"; else bad "--install arms it (rc=$RC)"; fi

rm -f "$WORK/ran"
git -C "$C" switch -qc feature
echo 'echo 1' > "$C/scripts/x.sh"; commit script-change
if [ -s "$WORK/ran" ]; then ok "the global commit-msg hook still runs once armed"
else : >"$WORK/out"; bad "the global commit-msg hook still runs once armed"; fi

push feature
if [ "$RC" != 0 ] && grep -q 'script-change' "$WORK/out" && grep -q 'run-selftests.py' "$WORK/out"; then
    ok "an untested script change is refused, naming the commit and the way out"
else bad "an untested script change is refused (rc=$RC)"; fi
FAKE_UNAME=Linux push feature:linux
if [ "$RC" = 0 ]; then ok "the same push from Linux passes"; else bad "the same push from Linux passes (rc=$RC)"; fi

git -C "$C" switch -q main
echo note > "$C/README.md"; commit docs-only
push main
if [ "$RC" = 0 ]; then ok "a docs-only push needs no run"; else bad "a docs-only push needs no run (rc=$RC)"; fi

git -C "$C" switch -qc second
echo 'echo 2' > "$C/scripts/y.sh"; commit second-change
record
echo more >> "$C/README.md"; commit docs-after
push second
if [ "$RC" = 0 ]; then ok "a recorded run covers a later commit that changes no script"
else bad "a recorded run covers a later docs commit (rc=$RC)"; fi

git -C "$C" switch -qc third main
echo 'echo 3' > "$C/scripts/z.sh"; commit third-change
record
git -C "$C" switch -q main
git -C "$C" merge -q --no-ff -m land-second second
git -C "$C" merge -q --no-ff -m land-third third
push main
if [ "$RC" = 0 ]; then ok "merges of covered branches pass without a run of their own"
else bad "merges of covered branches pass (rc=$RC)"; fi

git -C "$C" switch -qc covered main; echo 'echo 4' > "$C/scripts/p.sh"; commit covered-change; record
git -C "$C" switch -qc uncovered main; echo 'echo 5' > "$C/scripts/q.sh"; commit uncovered-change
git -C "$C" switch -q main
git -C "$C" merge -q --no-ff -m land-uncovered uncovered
git -C "$C" merge -q --no-ff -m land-covered covered
push main
if [ "$RC" != 0 ] && grep -q ' uncovered-change' "$WORK/out" && ! grep -q ' covered-change' "$WORK/out"; then
    ok "an untested branch is found under a later merge of a tested one"
else bad "an untested branch is found under a later merge (rc=$RC)"; fi

push --delete second
if [ "$RC" = 0 ]; then ok "deleting a branch is not checked"; else bad "deleting a branch is not checked (rc=$RC)"; fi

printf '#!/bin/bash\ncat > "%s/stdin"\nexit 1\n' "$WORK" > "$WORK/global/pre-push"
chmod +x "$WORK/global/pre-push"
push second:again
if [ "$RC" != 0 ] && grep -q refs/heads/again "$WORK/stdin"; then
    ok "a global pre-push hook still gets the refs and can still refuse"
else bad "a global pre-push hook still gets the refs and can still refuse (rc=$RC)"; fi
rm "$WORK/global/pre-push"

guard --uninstall
if [ "$RC" = 0 ] && [ -z "$(git -C "$C" config --local --get core.hooksPath)" ]; then
    ok "--uninstall leaves the clone as it was"
else bad "--uninstall leaves the clone as it was (rc=$RC)"; fi

git -C "$C" config core.hooksPath /elsewhere
guard --install
if [ "$RC" = 2 ] && [ "$(git -C "$C" config --local --get core.hooksPath)" = /elsewhere ]; then
    ok "--install does not replace a hooks path someone else set"
else bad "--install does not replace a hooks path someone else set (rc=$RC)"; fi

echo "$N assertion(s), $((N - FAIL)) passed, $FAIL failed"
[ "$FAIL" = 0 ]
