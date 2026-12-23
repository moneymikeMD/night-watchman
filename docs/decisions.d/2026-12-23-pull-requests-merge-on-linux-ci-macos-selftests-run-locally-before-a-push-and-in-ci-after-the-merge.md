---
date: 2026-12-23
slug: pull-requests-merge-on-linux-ci-macos-selftests-run-locally-before-a-push-and-in-ci-after-the-merge
title: "Pull requests merge on Linux CI; macOS selftests run locally before a push and in CI after the merge"
---

# Pull requests merge on Linux CI; macOS selftests run locally before a push and in CI after the merge

## Decision

The required selftest check is selftests (linux). macOS selftests run on the pushing Mac (scripts/push-guard.sh refuses unrecorded script changes) and on main after a merge; release-please starts from
a successful CI run, so a release waits for macOS.

## Why

The owner, 2026-12-23: the Mac has more than enough computing power to run them locally before pushing, so waiting for cloud macOS runners is a waste of time. That day GitHub cancelled macOS jobs that
got no runner within 15 minutes.

## Cost

A macOS-only regression pushed from Linux is found after the merge, not before it. It cannot reach a release, but main can be red until it is fixed.
