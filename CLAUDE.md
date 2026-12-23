# CLAUDE.md

## What this repo is

`moneymikeMD/night-watchman` is a public Claude Code plugin. It owns unattended execution — dispatch, waves, session-start, the `land-branch.sh` lifecycle, the closing-state handoff, wave-trail — plus
the advisory token-saving hooks in `hooks/`, and the provider seam in `providers/`. A session runs with no human in it; everything here exists to make that survivable.

That scope is deliberately narrow, and `docs/ethos.md` argues why. A ticket in this repo's backlog that assigns it work outside that scope predates the boundary and is stale.

It explicitly does **not** own what a ticket *is*: schema, lifecycle, conformance and `reference/issues.py` are work-order's (`SPEC.md`, `conformance/`), declared as a dependency
(`.claude-plugin/plugin.json`, `"work-order" "^1.3.0"`), resolved at run time by `scripts/work-order-root.sh` — `$WORK_ORDER_ROOT`, then the installed plugin's path via `claude plugin list --json`,
then a sibling checkout. `skills/to-issues/` keeps only `SKILL.md` and a ticket template; the mining half that turns a settled conversation into a decision list is `skills/to-issues-mine/`, this
repo's own — turning that list into ticket files is work-order's `emit-tickets` skill, run separately.

**What this is and is not**, argued at length with evidence, is `docs/faq.md` and `README.md` — don't re-derive that argument here. Short version: nine agents ship (`agents/*.md`) and none of them
orchestrates; they're dispatched, they don't dispatch. Orchestration lives in skills and hooks.

**The installed plugin is not this checkout.** Claude Code runs `~/.claude/plugins/cache/moneymike-plugins/night-watchman/<version>/`, not whatever is on disk here. A landed and released fix is not a
deployed fix, and a session already open keeps running the version it started with. Check `claude plugin list --json | jq '.[] | select(.id=="night-watchman@moneymike-plugins")'` before trusting that
a fix is live, or run this checkout as the installed plugin with `scripts/dev-install.sh`.

`templates/CLAUDE.md` is not this file and is not read by the plugin. It's what an *adopting* repo merges into its own CLAUDE.md per `docs/adopting.md`. Don't confuse the two, and don't copy this
file's content back into it.

## Provider selection and the private config

`.night-watchman/config.toml` (committed) selects: `tracker = "jira"` (project `NWM`), `secrets = "op"`, `dispatch = "workflow"`, `memory = "lamplighter"`, `publish = "atlassian"`.
`providers/README.md` is the full contract — verb sets, precedence, private config, and how to add an implementation. Read it before calling a provider script directly.

**Nothing exports `$NW_CONFIG` for you.** No shell profile sources it and this repo's `.claude/` is gitignored, so a fresh shell has it unset even when the private file exists. Export it before
running any tracker or publish verb:

```bash
export NW_CONFIG=~/.config/night-watchman/nwm.toml
```

Without it, `providers/tracker/jira/jira-api.sh` dies with `no Jira host configured — expected [tracker.jira] host = "..." in .night-watchman/config.toml, or $NW_JIRA_HOST for testing`. That failure
means the export was skipped, not that the config is broken.

## Landing a ticket: `scripts/land-branch.sh`

The ticket lifecycle is this script's; the merge, lint gate, push and cleanup are ai-toolkit's `scripts/land-core.sh`, resolved at run time by `scripts/ai-toolkit-root.sh --land-core`
(`$AI_TOOLKIT_ROOT`, then a sibling checkout). Without an ai-toolkit checkout every run, `--dry-run` included, stops with exit 2 before touching anything.

Two tracker backends, `--tracker file|jira` (default `file`, zero external accounts). `file` mode moves a ticket markdown file between `{open,in-progress,awaiting-deployment,completed,cancelled}/`.
`jira` mode needs four flags with **no built-in defaults** — omitting any one stops the script before it touches anything:

```
--jira-api PATH --jira-progress-status ID --jira-awaiting-status ID --jira-done-status ID
```

On the `NWM` Jira project, In Progress is status id `3`, Awaiting Deployment is `10012`, Completed is `10014`.

**The lifecycle a ticket must follow is In Progress → Awaiting Deployment → Completed, never a direct In Progress → Completed.** The workflow's `system:previous-status-validator` on the Completed
transition rejects the shortcut with `The issue never transitioned through the desired status: In Progress` — it checks statuses the issue has *left*, not the one it's in. `land-branch.sh` always
moves a ticket to Awaiting Deployment before completing it (`--no-complete` stops there on purpose).

**A ticket cannot leave To Do without `verify` and `touches` set, and cannot reach Completed without `verify`.** Both are workflow-level required fields in the Universal Managed workflow that
work-order provisions (`plugins/work-order-jira/universal-apply.sh`), not merely a convention. Both fields take an Atlassian Document, not a plain string: a string PUT is refused with HTTP 400. An
Epic issue type has no `touches` field at all, so an Epic can never satisfy that gate structurally — `NWM-10` cannot close for this reason and is tracked as **WO-71** (a work-order schema issue, since
the validator applying task-shaped requirements to Epics is work-order-jira's provisioning, not this repo's).

**Landing runs in `<parent-of-main-worktree>/night-watchman-land`**, a dedicated integration worktree `land-core.sh` owns and resets to `origin/main` on every run — never in the invoking tree, which
it refuses outright if dirty (`--reset-land` overrides the worktree reset, not the dirty-invoker check).

### Merge commits land directly, and the branch ruleset does not stop them

`land-branch.sh` does `git merge --no-ff` and `git push origin HEAD:main` — a direct push of a two-parent merge commit, no pull request. `protect_main-2` requires linear history and a
code-owner-reviewed PR, but its `bypass_actors` grants the repository-admin role (the owner) `bypass_mode: "always"` on every rule in the ruleset. `git log --merges` on `main` shows the result:
two-parent commits (`NWM-167: merge branch 'nwm-167' into main`) sit directly alongside one-parent PR squash-merges. **So parent count tells the two paths apart:** two parents means `land-branch.sh`,
one means a squash through the UI or `pr-land.sh`. Verify with `git log --format='%h %p' -1 <sha>` rather than reading the ruleset and assuming it was enforced — a bypass actor makes a ruleset an
intent, not an outcome.

The ruleset requires no approving review (owner decision 2026-10-01): an owner-authored PR could never satisfy one, because GitHub blocks self-approval. A PR merges once the required checks are
green, and only accounts with write access can merge. `CODEOWNERS` (`* @moneymikeMD`, with `.github/workflows/`, `docs/preview/website/package.json` and `docs/preview/website/bun.lock` unowned) still
auto-requests the owner's review on every PR.

## CI (`.github/workflows/ci.yml`)

Eight jobs. `selftests` runs on Ubuntu, reports as `selftests (linux)`, the name the ruleset requires, and is what a pull request merges on: it catches bash 5 and GNU coreutils regressions (`stat -f`
is filesystem status on GNU; `cd ""` is an error in bash 5). Its steps, in order:

- **work-order dependency** — resolves work-order's newest `v1.*` tag *live* with `git ls-remote`, clones it, and requires `scripts/work-order-root.sh --issues-py` to find `reference/issues.py` there
  before anything else runs. No version literal to go stale here.
- **ai-toolkit dependency** — clones ai-toolkit's default branch, because `scripts/` there is the unpinned surface with no tag to resolve, and requires `scripts/ai-toolkit-root.sh --known-issue` to
  find it.
- **shellcheck** — `hooks providers scripts`, `-e SC1091` (several scripts source a sibling through a runtime-resolved path shellcheck can't follow).
- **kit.sh cleanup contract** — `scripts/kit-consumer-lint.sh`.
- **selftests** — `scripts/run-selftests.py` discovers every `*selftest*.sh` and runs them in parallel; a new selftest needs no workflow edit.
- **known-issues index is not drifted** — `known-issue.sh --root lint`, run out of the ai-toolkit checkout. `docs/known-issues.md` is **generated** from `docs/known-issues/*.md` frontmatter by
  `known-issue.sh reindex` (`add`/`remove`/`severity` call it too); never hand-edit the index.
- **generated reference docs are not drifted** — `scripts/gen-reference-docs.sh --check` diffs against `docs/preview/website/src/content/docs/reference/`. Those `.mdx` pages are rendered from
  `agents/*.md`, `skills/*/SKILL.md`, script and hook header comments, `templates/night-watchman.config.toml`, `templates/ethos.md`, `docs/faq.md`, `docs/evidence.md` and `docs/cost.md` — never
  hand-edit a page there; edit the source and run `scripts/gen-reference-docs.sh` (no `--check`) to regenerate.

**`selftests-macos`** runs the same dependencies and suites on `macos-latest`, only on a push to `main`. macOS is the target (bash 3.2, the `/bin/bash` it ships), covered in three places:

- **Before a push from a Mac**, by a local `scripts/run-selftests.py`. `scripts/push-guard.sh`, armed once per clone with `--install`, is a pre-push hook that refuses commits touching `hooks/`,
  `providers/` or `scripts/` until a full green run on a clean checkout is recorded for that content. It passes everything on Linux. Run the suites first, then push.
- **After the merge**, by this job. `release-please.yml` posts any CI run on `main` that did not pass to Buzz, cancelled ones included: GitHub cancels a job that gets no macOS runner in about 15
  minutes, which means not run, never passed. `gh run rerun <run-id> --failed` tries again.
- **Before a release**, by `release-please.yml`, which starts from a successful CI run on `main` and tags a release only when CI on the release commit itself succeeded.

The other six jobs run on Ubuntu:

- **comment-lint** — ai-toolkit's `actions/comment-lint@v1`: header comment blocks of at most 80 lines, other blocks of at most 4.
- **no-personal-paths** — ai-toolkit's `actions/no-personal-paths@v1`; exceptions are declared in `.github/personal-paths-allow`.
- **skill-routing** — gates every push and PR on `evals/routing/`: each positive prompt must rank its own skill first (rank-1 floor `1.0`).
- **docs-site** — frozen `bun install` + `astro build` for `docs/preview/website`, catching a desynced lockfile before the real deploy does.
- **agent-skill-lint** — ai-toolkit's `actions/agent-skill-lint@v1` over `agents/` and `skills/` (its rules are in that action's header). Agents kept whole are named, each with its reason,
  in `.agent-skill-lint.json`.
- **notify-failure** — runs only when one of the jobs above failed on a pull request, and posts it to Buzz.

Only `selftests (linux)`, `docs-site` and `comment-lint` are in `protect_main-2`'s required-status-checks list; the other three run on every push and PR but aren't ruleset-required (they still gate a
PR merged through the UI, since GitHub blocks on any check the PR shows as failing, required or not — they just don't independently block a bypassed push).

## A selftest green is not a change exercised

`docs/testing-philosophy.md` requires selftests to be offline and structurally isolated, so they stub the seams that reach outside the process — including the `exec` into a provider implementation. A
change to `hooks/`, `providers/`, or anything reached through `${CLAUDE_PLUGIN_ROOT}` gets run for real before it is called done: `scripts/dev-install.sh` makes this checkout the installed plugin,
live, and `--uninstall` puts it back. `claude plugin update` will not refresh it — at an unchanged version it is a no-op that reports success.

## kit.sh's cleanup contract is linted, not remembered

`kit.sh` removes a script's tempfiles from an `EXIT` trap, and a consumer disables that in exactly two ways: a bare `exec`, which replaces the process image so no trap runs, and a raw `trap ... EXIT`
after sourcing it, which replaces kit's handler rather than adding to it. `scripts/kit-consumer-lint.sh` in CI catches both. Use `kit_exec` and `kit_on_exit`, or exempt one line with `# kit-lint:
allow-exec <reason>` — the reason is required.

## Selftests are the house standard

Every operator script under `scripts/` and `providers/*/*/` is paired with its own `<name>-selftest.sh`, discovered by CI glob, not by an explicit list. Several — `scripts/land-branch-selftest.sh` is
the reference — take an older revision of the script under test as a positional argument, so a fix can be proved red-then-green against a specific historical bug rather than only against current code;
read that file's own header before writing a new selftest in this style. Selftests are offline by construction (`docs/testing-philosophy.md`): each stubs its own HTTP client or CLI target, so none
reaches a network, site, or credential — the reason they can run on a public repo with no secret configured.

## Handoffs

Handoff notes are kept outside this public repo, in the owner's workspace, and never go in a commit or PR here. A handoff is a pointer to tickets and `docs/decisions.d/`, not a substitute for either;
`skills/handoff-docs/` says what goes in one. `docs/handoffs/` is empty on purpose.

## Writing this file

`docs/writing-style.md`'s "Skill and agent prose" section governs `CLAUDE.md` itself, not just `skills/` and `agents/`. Before adding a line here: does it change behavior versus the model's default
(no-op test)? Is the rule already stated in `providers/README.md`, `docs/faq.md` or `docs/ethos.md` — if so, point at it instead of restating it (single source of truth). Prefer stating the target
behavior over banning its opposite. State the world as it is; the path it took is in git.

## Commands

```bash
scripts/dev-install.sh                               # run THIS tree as the installed plugin, live
scripts/dev-install.sh --status | --uninstall
providers/lib/provider.sh doctor                     # what does this repo talk to, and why
scripts/work-order-root.sh --issues-py                # resolve the work-order dependency
scripts/ai-toolkit-root.sh --known-issue              # resolve the ai-toolkit dependency
scripts/land-branch-selftest.sh [old-land-branch.sh] [issues.py]
"$(scripts/ai-toolkit-root.sh --known-issue)" --root . add|reindex|remove <slug>
"$(scripts/ai-toolkit-root.sh --decisions)" --root . add --title T --decision D --why W --cost C
scripts/run-selftests.py                              # every selftest, in parallel; what the push guard asks for
scripts/push-guard.sh --install                       # arm this clone's pre-push check (Mac)
scripts/kit-consumer-lint.sh                          # kit.sh's cleanup contract
scripts/gen-reference-docs.sh --check                 # CI's drift check
scripts/gen-reference-docs.sh                         # regenerate after editing a source
find hooks providers scripts -name '*.sh' -not -path 'scripts/fixtures/*' \
  -print0 | xargs -0 shellcheck -x -e SC1091 -P SCRIPTDIR
```
