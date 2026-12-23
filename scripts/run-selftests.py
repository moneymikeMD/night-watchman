#!/usr/bin/env python3
"""run-selftests.py — run every *selftest*.sh in the repo, several at a time.

CI's selftest step and the local run before a push are both this script. A
suite is any *selftest*.sh outside .git, node_modules, scripts/fixtures and
evals; the largest file starts first, because the slowest suite bounds the
run. A failing suite's output is printed whole and its path is repeated in
the summary; a suite that cannot start or outlives --timeout has failed.

Each suite gets its own session, no stdin, no inherited GIT_* repository
variables, and SIGINT at its default action even when this script was started
with SIGINT ignored, as a background job is.

A run of every suite that passes on a clean checkout records HEAD's tree in
<git common dir>/selftests-passed, which scripts/push-guard.sh reads.

Usage:
  run-selftests.py [-j N] [--timeout SECONDS] [--root DIR] [-v] [--list]
                   [SUITE...]

  -j N       suites at a time (default: every core under CI, else half)
  --timeout  seconds one suite may take (default 600)
  --root     the checkout to test (default: the one holding this script)
  -v         print passing suites' output too
  --list     print the suites that would run, and run nothing
  SUITE      run only these paths, relative to the root; records nothing

Exit 0 every suite found ran and passed, 1 at least one failed, 2 usage
error, no suite found, or fewer suites ran than were found.
"""

import argparse
import os
import signal
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed

SKIP_DIRS = {".git", "node_modules", "evals", "scripts/fixtures"}
STAMP = "selftests-passed"
STAMPS_KEPT = 50

running = set()
lock = threading.Lock()
stopping = threading.Event()


def discover(root):
    found = []
    for base, dirs, files in os.walk(root):
        rel = os.path.relpath(base, root)
        prefix = "" if rel == "." else rel + "/"
        dirs[:] = [d for d in dirs if d not in {".git", "node_modules"} and prefix + d not in SKIP_DIRS]
        found += [prefix + f for f in files if "selftest" in f and f.endswith(".sh")]
    return sorted(found, key=lambda p: (-os.path.getsize(os.path.join(root, p)), p))


def suite_env():
    env = dict(os.environ)
    names = subprocess.run(["git", "rev-parse", "--local-env-vars"], capture_output=True, text=True).stdout.split()
    for name in names:
        env.pop(name, None)
    return env


def kill(proc):
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def run_suite(root, path, env, timeout):
    if stopping.is_set():
        return None
    start = time.monotonic()
    try:
        with lock:
            proc = subprocess.Popen(
                [os.path.join(root, path)], cwd=root, env=env, stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
            running.add(proc)
    except OSError as exc:
        return "could not start", 0, str(exc)
    try:
        out, _ = proc.communicate(timeout=timeout)
        why = "" if proc.returncode == 0 else "exit %d" % proc.returncode
    except subprocess.TimeoutExpired:
        kill(proc)
        out, _ = proc.communicate()
        why = "timed out after %ds" % timeout
    finally:
        with lock:
            running.discard(proc)
    return why, time.monotonic() - start, out.decode("utf-8", "replace")


def git(root, *args):
    done = subprocess.run(["git", "-C", root] + list(args), env=suite_env(), capture_output=True, text=True)
    return done.stdout.strip() if done.returncode == 0 else None


def clean_tree(root):
    """HEAD's tree id when root is the top of a checkout with nothing uncommitted, else None."""
    top = git(root, "rev-parse", "--show-toplevel")
    if not top or os.path.realpath(top) != os.path.realpath(root) or git(root, "status", "--porcelain") != "":
        return None
    return git(root, "rev-parse", "HEAD^{tree}")


def record(root, tree):
    path = os.path.join(root, git(root, "rev-parse", "--git-common-dir"), STAMP)
    try:
        with open(path) as fh:
            old = [t for t in fh.read().split() if t != tree]
    except FileNotFoundError:
        old = []
    tmp = "%s.%d" % (path, os.getpid())
    with open(tmp, "w") as fh:
        fh.write("\n".join((old + [tree])[-STAMPS_KEPT:]) + "\n")
    os.replace(tmp, path)


def on_signal(signum, _frame):
    stopping.set()
    for proc in list(running):
        kill(proc)
    sys.stderr.write("run-selftests: interrupted\n")
    os._exit(128 + signum)


def main():
    cores = os.cpu_count() or 1
    ap = argparse.ArgumentParser(add_help=False)
    ap.add_argument("-h", "--help", action="store_true")
    ap.add_argument("-j", type=int, default=cores if os.environ.get("CI") else max(1, cores // 2))
    ap.add_argument("--timeout", type=int, default=600)
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    ap.add_argument("-v", action="store_true")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("suites", nargs="*")
    args = ap.parse_args()
    if args.help:
        print(__doc__.strip())
        return 0
    if args.j < 1 or args.timeout < 1:
        ap.error("-j and --timeout must be at least 1")

    root = os.path.abspath(args.root)
    found = discover(root)
    unknown = sorted(set(args.suites) - set(found))
    if unknown:
        ap.error("no such suite: " + ", ".join(unknown))
    if args.suites:
        found = [p for p in found if p in args.suites]
    if not found:
        print("run-selftests: no suite found under %s" % root, file=sys.stderr)
        return 2
    if args.list:
        print("\n".join(found))
        return 0

    # A caught signal is reset to its default action in a child; an ignored one is not.
    for sig in (signal.SIGINT, signal.SIGTERM):
        signal.signal(sig, on_signal)

    tree = None if args.suites else clean_tree(root)
    env = suite_env()
    start = time.monotonic()
    results = {}
    with ThreadPoolExecutor(args.j) as pool:
        jobs = {pool.submit(run_suite, root, p, env, args.timeout): p for p in found}
        for job in as_completed(jobs):
            path = jobs[job]
            why, secs, out = results[path] = job.result()
            print("%s %4ds  %s%s" % ("FAIL" if why else "ok  ", secs, path, "  (%s)" % why if why else ""))
            if why or args.v:
                print("".join("    | %s\n" % line for line in out.splitlines()), end="")
            sys.stdout.flush()

    failed = sorted(p for p in results if results[p][0])
    print("\n%d suite(s) found, %d ran, %d passed, %d failed in %ds, %d at a time" % (
        len(found), len(results), len(results) - len(failed), len(failed), time.monotonic() - start, args.j))
    for path in failed:
        print("!!! FAILED: %s (%s)" % (path, results[path][0]))
    if failed:
        return 1
    if len(results) != len(found):
        return 2
    if tree and clean_tree(root) == tree:
        record(root, tree)
        print("recorded: tree %s passed" % tree[:12])
    elif not args.suites:
        print("not recorded for the push guard: the checkout has uncommitted changes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
