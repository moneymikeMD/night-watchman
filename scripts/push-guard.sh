#!/bin/bash
#
# push-guard.sh — on a Mac, refuse to push script changes the
# selftests have not passed on here.
#
# Pull requests run the selftests on Linux only, so macOS's bash 3.2 and BSD
# tools are covered by a local run before the push and by CI after the merge.
# As a pre-push hook this reads the refs git is about to push, finds the newest
# commits origin does not have that touch hooks/, providers/ or scripts/, and
# requires a run recorded by scripts/run-selftests.py whose content under those
# directories is the same. It runs no suite itself: GitHub drops an SSH
# connection that sits idle behind a long hook.
#
# Off macOS, and for a push without such a commit, it passes. A merge commit is
# not checked itself, only the commits it brings. `git push --no-verify` skips it.
#
# --install arms this clone and all its worktrees: core.hooksPath points at a
# directory inside .git whose hooks each hand over to the global hooks
# directory, or to .git/hooks, so hooks that already ran keep running.
#
# Usage:
#   push-guard.sh --install | --uninstall | --status
#   push-guard.sh REMOTE URL   <the ref lines git writes to a pre-push hook
#
# Exit 0 pushed content is covered (or --status: armed), 1 it is not, 2 usage
# or setup error.

set -euo pipefail

# shellcheck source=lib/kit.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/kit.sh"

stop2() { echo "Error: $*" >&2; exit 2; }

PATHS=(":(top)hooks" ":(top)providers" ":(top)scripts")
HOOKS="applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit
prepare-commit-msg commit-msg post-commit pre-rebase post-checkout post-merge
pre-push post-rewrite pre-auto-gc"

common_dir() { (cd "$(git rev-parse --git-common-dir)" && pwd); }

install_hooks() {
    local dir="$COMMON/selftest-hooks" now name
    now="$(git config --local --get core.hooksPath || true)"
    [ -z "$now" ] || [ "$now" = "$dir" ] \
        || stop2 "this clone already sets core.hooksPath to $now; not replacing it"
    mkdir -p "$dir"
    cat > "$dir/forward" <<'HOOK'
#!/bin/bash
# Written by scripts/push-guard.sh --install; runs as every hook here.
name="$(basename "$0")"
input=""
if [ "$name" = pre-push ]; then
    input="$(cat)"
    guard="$(git rev-parse --show-toplevel 2>/dev/null)/scripts/push-guard.sh"
    if [ -x "$guard" ]; then "$guard" "$@" <<<"$input" || exit 1; fi
fi
global="$(git config --global --type=path --get core.hooksPath)"
for next in "${global:+$global/$name}" "$(git rev-parse --git-common-dir)/hooks/$name"; do
    [ -n "$next" ] && [ -x "$next" ] || continue
    if [ "$name" = pre-push ]; then "$next" "$@" <<<"$input"; exit $?; fi
    exec "$next" "$@"
done
exit 0
HOOK
    chmod +x "$dir/forward"
    for name in $HOOKS; do ln -sf forward "$dir/$name"; done
    git config --local core.hooksPath "$dir"
    echo "armed: a push of script changes from this clone needs a recorded scripts/run-selftests.py run"
}

uninstall_hooks() {
    if [ "$(git config --local --get core.hooksPath || true)" = "$COMMON/selftest-hooks" ]; then
        git config --local --unset core.hooksPath
    fi
    rm -rf "$COMMON/selftest-hooks"
    echo "not armed"
}

# covered COMMIT — true when a recorded tree has COMMIT's content under PATHS.
covered() {
    local tree
    [ -f "$COMMON/selftests-passed" ] || return 1
    while IFS= read -r tree; do
        git cat-file -e "$tree" 2>/dev/null || continue
        if git diff --quiet "$tree" "$1^{tree}" -- "${PATHS[@]}"; then return 0; fi
    done < "$COMMON/selftests-passed"
    return 1
}

check_push() {
    local sha commits tips tip missing=""
    [ "$(uname -s)" = Darwin ] || return 0
    while read -r _ sha _ _; do
        case "$sha" in ''|*[!0]*) ;; *) continue ;; esac
        [ -n "$sha" ] || continue
        commits="$(git rev-list --no-merges "$sha" --not --remotes=origin -- "${PATHS[@]}")" \
            || stop2 "could not list the commits being pushed"
        [ -n "$commits" ] || continue
        # shellcheck disable=SC2086  # one argument per commit
        tips="$(git merge-base --independent $commits)" || stop2 "could not order the commits being pushed"
        for tip in $tips; do covered "$tip" || missing="$missing $tip"; done
    done
    [ -n "$missing" ] || return 0
    {
        echo "pre-push: the selftests have not passed on this Mac for these script changes:"
        for tip in $missing; do git log -1 --format='  %h %s' "$tip"; done
        echo "Commit everything, run scripts/run-selftests.py with that commit checked out, then push again."
    } >&2
    return 1
}

COMMON="$(common_dir)" || stop2 "not in a git checkout"
case "${1:-}" in
    -h|--help) show_help "$0" ;;
    --install) install_hooks ;;
    --uninstall) uninstall_hooks ;;
    --status)
        if [ "$(git config --local --get core.hooksPath || true)" = "$COMMON/selftest-hooks" ] \
            && [ -x "$COMMON/selftest-hooks/pre-push" ]; then echo "armed"
        else echo "not armed"; exit 1; fi ;;
    ''|-*) stop2 "usage: push-guard.sh --install | --uninstall | --status | REMOTE URL" ;;
    *) check_push ;;
esac
