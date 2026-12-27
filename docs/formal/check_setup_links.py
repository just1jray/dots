#!/usr/bin/env python3
"""Exhaustive check of the setup.sh link model. Same rules as setup_links.tla.

Usage: python3 docs/formal/check_setup_links.py

Visits every reachable state of each scenario, breadth first, so a printed
counterexample is a shortest one. Exits 0 when each scenario gives the result
listed for it in SCENARIOS, including the known bugs, and 1 otherwise.
"""

import sys
import time
from collections import deque
from itertools import product
from typing import NamedTuple

N_TARGETS = 2
MAX_RUNS = 3

ABSENT = ("absent", "none")
OURS = ("ours", "none")
USER_KINDS = ("file", "dir", "foreign")


class Config(NamedTuple):
    aliased: frozenset = frozenset()
    same_second: bool = False
    idle_writes: bool = False
    race_writes: bool = False
    copy_can_fail: bool = False


class State(NamedTuple):
    pc: str
    i: int
    force: bool
    failed: bool
    runs: int
    clock: int
    dest: tuple  # (kind, id) per target
    backups: frozenset  # (target, slot, stamp, id)
    discarded: frozenset  # (target, id)
    created: frozenset  # (target, id)
    local: bool
    exit: str


# name, config, invariants that must fail (empty: all hold and reruns finish)
SCENARIOS = [
    ("base: failures, kills, reruns, --force", Config(), set()),
    ("apps write between runs, clock moves on", Config(idle_writes=True), set()),
    ("destination resolves into the clone",
     Config(aliased=frozenset({0})), {"CloneIntact", "RerunFinishes"}),
    ("gitconfig.local copy can fail",
     Config(copy_can_fail=True), {"SuccessIsComplete"}),
    ("apps write between runs, same second",
     Config(idle_writes=True, same_second=True), {"NoUserDataLost"}),
    ("app writes between mv and ln",
     Config(race_writes=True), {"NoUserDataLost"}),
]


def source_exists(s, t, cfg):
    return t not in cfg.aliased or s.dest[t][0] == "src"


def put(dest, t, obj):
    return dest[:t] + (obj,) + dest[t + 1:]


def initial_states(cfg):
    choices = [
        [("src", "src")] if t in cfg.aliased
        else [ABSENT, ("stale", "none")] + [(k, "orig") for k in USER_KINDS]
        for t in range(N_TARGETS)
    ]
    for dest in product(*choices):
        created = frozenset((t, "orig") for t, d in enumerate(dest) if d[1] == "orig")
        for local in (False, True):
            yield State("idle", 0, False, False, 0, 0, dest, frozenset(),
                        frozenset(), created, local, "none")


def leave_target(s, bad, **changes):
    s = s._replace(failed=s.failed or bad, **changes)
    if s.i + 1 < N_TARGETS:
        return s._replace(i=s.i + 1, pc="check")
    return s._replace(i=0, pc="copy")


def script_steps(s, cfg):
    """Steps of a running setup.sh as (label, is_fault, next state)."""
    t = s.i
    kind, data = s.dest[t]
    name = f"target {t + 1}"

    if s.pc == "check":
        if not source_exists(s, t, cfg):
            yield f"{name}: source is missing", False, leave_target(s, True)
        elif kind == "ours":
            yield f"{name}: already linked", False, leave_target(s, False)
        else:
            yield f"{name}: needs a link", False, s._replace(pc="backup")

    elif s.pc == "backup":
        gone = put(s.dest, t, ABSENT)
        if kind in ("absent", "stale"):
            yield f"{name}: no backup needed", False, s._replace(dest=gone, pc="link")
            return
        if s.force:
            yield f"{name}: rm -rf {kind} ({data})", False, s._replace(
                dest=gone, pc="link", discarded=s.discarded | {(t, data)})
        else:
            slot = "backup" if kind in ("dir", "src") else "old"
            kept = s.backups
            if slot == "old":  # mv replaces a file, but nests a directory
                kept = frozenset(b for b in kept if b[:3] != (t, slot, s.clock))
            yield f"{name}: mv {kind} ({data}) to .{slot}_{s.clock}", False, s._replace(
                dest=gone, pc="link", backups=kept | {(t, slot, s.clock, data)})
        yield f"{name}: backup or removal fails", True, leave_target(s, True)

    elif s.pc == "link":
        new = ("loop", "none") if t in cfg.aliased else OURS
        yield f"{name}: ln -sfn", False, s._replace(
            dest=put(s.dest, t, new), pc="verify")
        yield f"{name}: ln fails", True, leave_target(s, True)

    elif s.pc == "verify":
        if kind == "ours":
            yield f"{name}: link works", False, leave_target(s, False)
        else:
            yield f"{name}: link is broken, removed", False, leave_target(
                s, True, dest=put(s.dest, t, ABSENT))

    elif s.pc == "copy":
        yield "gitconfig.local is present", False, s._replace(pc="report", local=True)
        if cfg.copy_can_fail and not s.local:
            yield "gitconfig.local copy fails", True, s._replace(pc="report")

    elif s.pc == "report":
        result = "failed" if s.failed else "ok"
        yield f"exit: {result}", False, s._replace(
            pc="idle", force=False, failed=False, exit=result)


def start(s, force, clock):
    return s._replace(pc="check", i=0, force=force, failed=False,
                      runs=s.runs + 1, clock=clock, exit="none")


def successors(s, cfg):
    if s.pc == "idle":
        if s.runs < MAX_RUNS:
            for clock in ([s.clock] if cfg.same_second else []) + [s.clock + 1]:
                for force in (False, True):
                    flag = " --force" if force else ""
                    yield f"start setup.sh{flag} at second {clock}", start(s, force, clock)
    else:
        for label, _, nxt in script_steps(s, cfg):
            yield label, nxt
        yield "killed", s._replace(pc="idle", i=0, force=False, failed=False,
                                   exit="killed")

    for t in range(N_TARGETS):
        if t in cfg.aliased or (t, "new") in s.created:
            continue
        kind = s.dest[t][0]
        idle = cfg.idle_writes and s.pc == "idle" and kind in ("absent", "ours")
        race = cfg.race_writes and s.pc == "link" and t == s.i and kind == "absent"
        if idle or race:
            yield f"an app writes a new file at target {t + 1}", s._replace(
                dest=put(s.dest, t, ("file", "new")),
                created=s.created | {(t, "new")}, exit="none")


def no_user_data_lost(s, cfg):
    return all(
        s.dest[t][1] == data
        or any(b[0] == t and b[3] == data for b in s.backups)
        or (t, data) in s.discarded
        for t, data in s.created)


def clone_intact(s, cfg):
    return all(source_exists(s, t, cfg) for t in range(N_TARGETS))


def success_is_complete(s, cfg):
    return s.exit != "ok" or (s.local and all(d == OURS for d in s.dest))


def rerun_finishes(s, cfg):
    """From any stopped state, one more run without faults must exit ok.

    Checked here only. The TLA+ module does not state it.
    """
    if s.pc != "idle":
        return True
    s = start(s, False, s.clock + 1)
    while s.pc != "idle":
        s = next(nxt for _, fault, nxt in script_steps(s, cfg) if not fault)
    return s.exit == "ok" and success_is_complete(s, cfg)


INVARIANTS = {
    "NoUserDataLost": no_user_data_lost,
    "CloneIntact": clone_intact,
    "SuccessIsComplete": success_is_complete,
    "RerunFinishes": rerun_finishes,
}


def explore(cfg):
    """Return every reachable state with its parent, and the first violations."""
    parent = {s: None for s in initial_states(cfg)}
    queue = deque(parent)
    violations = {}
    while queue:
        s = queue.popleft()
        for name, holds in INVARIANTS.items():
            if name not in violations and not holds(s, cfg):
                violations[name] = s
        for label, nxt in successors(s, cfg):
            if nxt not in parent:
                parent[nxt] = (s, label)
                queue.append(nxt)
    return parent, violations


def describe(s):
    dest = ", ".join(k if d == "none" else f"{k}({d})" for k, d in s.dest)
    backups = ", ".join(f"{t + 1}.{slot}_{stamp}({d})"
                        for t, slot, stamp, d in sorted(s.backups)) or "none"
    return f"at paths: [{dest}]  backups: {backups}"


def print_trace(s, parent):
    trace = []
    while parent[s] is not None:
        prev, label = parent[s]
        trace.append((label, s))
        s = prev
    print(f"      start: {describe(s)}")
    for n, (label, state) in enumerate(reversed(trace), 1):
        print(f"      {n:2}. {label}")
        print(f"          {describe(state)}")


def main():
    began = time.monotonic()
    unexpected = 0
    for title, cfg, expected in SCENARIOS:
        parent, violations = explore(cfg)
        # A run stopped after the mv and before a working link.
        empty = sum(
            1 for s in parent
            if s.pc == "idle" and any(
                s.dest[t] == ABSENT and any(b[0] == t for b in s.backups)
                for t in range(N_TARGETS)))
        print(f"{title}")
        print(f"  reachable states: {len(parent)}")
        print(f"  stopped with a path empty and its config only in a backup: {empty}")
        for name in INVARIANTS:
            if name not in violations:
                print(f"  {name}: holds")
                continue
            note = "known bug" if name in expected else "UNEXPECTED"
            print(f"  {name}: FAILS ({note}), shortest counterexample:")
            print_trace(violations[name], parent)
        if set(violations) != expected:
            unexpected += 1
            print(f"  RESULT DIFFERS: expected failures {sorted(expected)}, "
                  f"got {sorted(violations)}")
        print()
    print(f"{len(SCENARIOS) - unexpected} of {len(SCENARIOS)} scenarios as expected, "
          f"{time.monotonic() - began:.1f}s")
    return 1 if unexpected else 0


if __name__ == "__main__":
    sys.exit(main())
