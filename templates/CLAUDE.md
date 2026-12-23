<!--
Template. This file is not auto-loaded by the plugin. Copy the rules below into your own project's CLAUDE.md (merge them in, don't just symlink this file) and adapt the specifics — agent names, model
tiers — to what your project actually has defined. Delete this comment once you've merged it. -->

# CLAUDE.md rule templates

## When to delegate to a subagent

Each subagent re-establishes context, re-explores and reports back, so delegate when the payoff clearly exceeds that overhead: sizeable, independent pieces that can run in parallel, or long noisy work
that a defined agent already pins a cheaper model for. Work directly when a handful of tool calls would finish it. Brief a subagent precisely the first time, and do not redo its work after it reports.

**Novel work becomes a capability.** If the main model does something inline because no existing script, skill or agent could take it, author the missing piece before the task is called done. Keep the
knowledge in a script when every run does the same thing, otherwise in a skill, and never in an agent body, which only that agent reads. Where it then runs (the session, a fork or a named agent) is a
separate question; the `capability-ladder` skill answers both.

## Named agents take the recurring follow-ups

Each of these replaces a message an owner otherwise types again and again during a wave. Launch it at its trigger, before anyone asks; typing the follow-up yourself is the signal it was missed.

| When | Agent |
| --- | --- |
| A wave was dispatched through a provider whose workers outlive the turn (`herdr`, `prime-agent`) | `wave-supervisor`, once, in the background |
| Main moved while branches are open, or a landing stopped on a conflict and its worker has exited | `branch-resync` |
| A finished branch lands through a pull request, or a PR's CI is red | `pr-shepherd` |
| An epic has children in triage or awaiting verification, its last child landed, or someone asks what is left on it | the `close-epic` skill (forked) |
| A finished ticket branch, before it lands | `spec-reviewer` |
| A named ticket move, decision, known-issue or wrap-up capture | `librarian` |

## Delegation and claim rules

- You own every subagent's work: review the diff, write your own summary, don't pass through what it said.
- An interrupted-and-resumed agent silently drops directives. Fire a fresh one with consolidated scope instead of resuming it.
- Every claim carries its evidence or its label (measured / inferred / guess) in the same sentence.
- Never hand the human a check you could run yourself.

(Ported from pstack `poteto-mode`, 2026-09-14.)

## Check known-issues before reporting broken

Before telling anyone something is broken, unexplained, or missing — in a report, a PR, or a hand-back — check whatever this project's memory already holds: `grep -ril '<symptom>' docs/known-issues/`
(adapt the path to your project's layout) and, if this project also runs lamplighter, `lampl recall --query "<symptom or question>"`, the whole symptom as one query. A hit is the answer, not a lead to
re-verify from scratch. Reproducing a failure proves it is real; it does not prove it is new.

## Testing a script never touches a live target

Any script with an apply/POST/write/mutate path must be tested with every target-system variable pointed at an unroutable or loopback address, or through a `--dry-run`/`--check` path that stops before
the network call. A comment or a brief saying "do not run this against production" is prose, not a guard — it relies on every future reader noticing and obeying it. The test environment itself must be
structurally unable to reach the real target, so the failure mode is "the request goes nowhere," not "someone forgot to check."

An author once tested a backup-job script exactly this way — by convention, via a documented isolation flag, not a structural block — and it issued a real write against production, rejected only
because one field on that particular request happened to be invalid. The isolation was a convention, not a guarantee, until it was enforced structurally instead.
