# Setup state charts

How `setup.sh` moves an existing config aside and links the clone's copy in its
place, what happens when a step fails or the run is killed, and what a rerun
does. This path was picked because it is where a wrong step can lose a user's
file. `update.sh` leaves files and unrelated links where they are
(`update.sh:336-351`).

Line numbers refer to commit `4a04467`. The same rules are in
[`formal/setup_links.tla`](formal/setup_links.tla) and in a Python checker that
visits every reachable state:

```bash
python3 docs/formal/check_setup_links.py
```

The checker needs only the standard library and takes a few seconds. It covers
two destinations, up to three runs, failures at the backup, link and copy
steps, a kill at any step, and `--force` on or off for each run.

## Findings

With ordinary failures, kills and reruns, no user data is lost and one clean
rerun finishes the job. The checker found four cases outside that. Each was
also reproduced: 1 and 2 with the full script in a temporary home, 3 and 4 by
calling `link_item` with a fixed clock or a write inserted between its steps.
None are fixed here.

### 1. Setup can remove files from its own clone

If `~/.claude` is a symlink to the clone's `claude/` directory, then
`~/.claude/hooks` and `claude/hooks` are the same directory. `.gitignore`
allows for that layout ("safety net if full folder gets symlinked").

`link_item` only checks whether the destination itself is a symlink
(`setup.sh:509`). Here its parent is the symlink, so setup takes the clone's
own directory for a user config:

1. It moves `claude/hooks` to `claude/hooks.backup_<time>` (`setup.sh:485`).
2. It creates `claude/hooks` as a link to itself (`setup.sh:528`).
3. It sees the link is broken, removes it and reports a failure
   (`setup.sh:536-538`).

`claude/scripts` and `claude/CLAUDE.md` go the same way. Every later run stops
at "Source file does not exist" (`setup.sh:503-506`), so rerunning cannot
repair it. With `--force` there is no backup (`setup.sh:459`), and uncommitted
edits and ignored files in those directories are gone.

To recover, move the backups back, or use `git restore claude` for committed
files. Replace the `~/.claude` symlink with a real directory before running
setup again, or the same thing happens. A fix could compare the two paths with `-ef` before the backup and
refuse when they are the same file. The same applies to any destination whose
parent directory links into the clone.

### 2. Setup reports success when the gitconfig.local copy fails

When `cp` fails, `install_gitconfig_local` logs an error but does not call
`record_failure` (`setup.sh:699-701`). Setup then prints "Setup completed
successfully!" and exits 0. A dangling `~/.gitconfig.local` symlink triggers
it. A fix is one `record_failure` call.

### 3. Two backups in the same second overwrite each other

Backup names have one-second resolution (`setup.sh:469-471`) and `mv` replaces
an existing file (`setup.sh:485`). If a run moves a file aside, an app writes a
new one, and a second run starts within the same second, the second backup
replaces the first. This needs very quick reruns or a clock that steps back.
Directories are safe, because the second one lands inside the first. A fix
could pick a name that does not exist yet.

### 4. A file written between the backup and the link is overwritten

`ln -sfn` (`setup.sh:528`) replaces a file that appeared after the `mv`. The
window is a few milliseconds, but an app that saves its config at that moment
loses the save. Plain `ln -s` would fail there, and the existing error path
would report it.

## One run

```mermaid
%%{init: {"theme": "base", "themeVariables": {"background": "#1e1e2e", "primaryColor": "#313244", "primaryTextColor": "#cdd6f4", "primaryBorderColor": "#89b4fa", "lineColor": "#9399b2", "textColor": "#cdd6f4", "edgeLabelBackground": "#1e1e2e", "noteBkgColor": "#45475a", "noteTextColor": "#cdd6f4", "noteBorderColor": "#f9e2af"}}}%%
stateDiagram-v2
    [*] --> Packages
    Packages --> Requirements: installed, or failure noted
    Requirements --> Aborted: user answers no
    Requirements --> Directories
    Directories --> Aborted: mkdir fails
    Directories --> Linking
    Linking --> Linking: next destination
    Linking --> CopyLocal: all destinations handled
    CopyLocal --> LaterSteps: copied, present, or failed (finding 2)
    LaterSteps --> ExitOk: no failure recorded
    LaterSteps --> ExitFailed: at least one failure recorded
    ExitFailed --> Packages: rerun
    Aborted --> Packages: rerun
    ExitOk --> [*]

    classDef good fill:#313244,stroke:#a6e3a1,color:#cdd6f4
    classDef bad fill:#313244,stroke:#f38ba8,color:#cdd6f4
    class ExitOk good
    class ExitFailed,Aborted bad
```

`Linking` runs the next chart once for each row of the link table
(`lib/links.sh:49-77`) that belongs to an active profile (`setup.sh:584-585`).
A failure in one row does not stop the others. The font step and the Rex step
are left out of the chart.

## One destination

```mermaid
%%{init: {"theme": "base", "themeVariables": {"background": "#1e1e2e", "primaryColor": "#313244", "primaryTextColor": "#cdd6f4", "primaryBorderColor": "#89b4fa", "lineColor": "#9399b2", "textColor": "#cdd6f4", "edgeLabelBackground": "#1e1e2e", "noteBkgColor": "#45475a", "noteTextColor": "#cdd6f4", "noteBorderColor": "#f9e2af"}}}%%
stateDiagram-v2
    [*] --> Check
    Check --> Failed: source missing
    Check --> Linked: already the right link
    Check --> Backup: anything else
    Backup --> PathEmpty: nothing there
    Backup --> PathEmpty: link into a dots checkout, removed
    Backup --> PathEmpty: user config moved to a backup
    Backup --> PathEmpty: user config deleted with --force
    Backup --> Failed: mv or rm fails, config stays in place
    PathEmpty --> Verify: ln -sfn
    PathEmpty --> Failed: mkdir or ln fails
    Verify --> Linked: link resolves
    Verify --> Failed: link is broken, removed
    Linked --> [*]
    Failed --> [*]

    note right of PathEmpty
        A kill or a failed ln here leaves no config
        at the path. The backup is kept, and a
        rerun creates the link.
    end note

    classDef good fill:#313244,stroke:#a6e3a1,color:#cdd6f4
    classDef risky fill:#313244,stroke:#f9e2af,color:#cdd6f4
    classDef bad fill:#313244,stroke:#f38ba8,color:#cdd6f4
    class Linked good
    class PathEmpty risky
    class Failed bad
```

Setup does not put the old config back when linking fails after the backup. The
log line from the backup step names the file to restore by hand.

## Transitions

| From | Event | To | Lines in `setup.sh` |
| --- | --- | --- | --- |
| Check | Source missing, required | Failed | 503-506 |
| Check | Source missing, optional | Skipped (not modelled) | 504 |
| Check | Destination is already the right link | Linked | 509-512 |
| Backup | Link into a dots checkout | PathEmpty, link removed | 434-443 |
| Backup | Nothing at the path | PathEmpty | 452-453 |
| Backup | `--force` and `rm -rf` works | PathEmpty, config deleted | 456-460, 465 |
| Backup | `--force` and `rm -rf` fails | Failed | 461-464, 514-517 |
| Backup | `mv` works | PathEmpty, config in backup | 468-474, 485-486 |
| Backup | `mv` fails | Failed, config stays in place | 487-490, 514-517 |
| PathEmpty | Parent `mkdir -p` fails | Failed | 524-527 |
| PathEmpty | `ln -sfn` works | Verify | 528 |
| PathEmpty | `ln -sfn` fails | Failed | 528-531 |
| Verify | Link resolves | Linked | 532-535 |
| Verify | Link is broken | Failed, link removed | 536-538 |
| Failed | Row counted, next row starts | Check | 590-591 |
| Linking | Any row failed | Failure recorded | 601-603 |
| CopyLocal | `~/.gitconfig.local` is a file already | LaterSteps | 688-691 |
| CopyLocal | `cp` works | LaterSteps | 696-698 |
| CopyLocal | `cp` fails | LaterSteps, nothing recorded | 699-701 |
| LaterSteps | No failures | ExitOk | 1316-1318, 1335 |
| LaterSteps | Failures recorded | ExitFailed | 1311-1315, 1327-1329 |
| Any | Killed | Stopped, rerun starts at Check | none, there is no trap |

## Invariants

| Name | Meaning | Fails in |
| --- | --- | --- |
| `NoUserDataLost` | Every user config is at its path, in a backup, or was deleted by a run with `--force` | 3, 4 |
| `CloneIntact` | Setup does not remove files from the clone it runs from | 1 |
| `SuccessIsComplete` | Exit 0 means every link is in place and `~/.gitconfig.local` exists | 2 |
| `RerunFinishes` | From any stopped state, one run without faults exits 0 | 1 |

The checker runs six scenarios. All four invariants hold in the base scenario
and when apps write new configs between runs with the clock moving on. The
other four scenarios each turn on one finding, and the checker prints a
shortest counterexample. It exits 0 while the results match this table, so
fixing a bug means updating the model and the expected result with it.

`RerunFinishes` is checked in Python only. The TLA+ module has the other three.
TLC has not been run on it, because it is not installed here. To run it, use
`tlc -config setup_links.cfg setup_links.tla` in `docs/formal`. The comments in
the `.cfg` file say which setting turns on each finding.

## Left out of the model

- Package, font, plugin, Rex and agent skills steps.
- The JSON merges into `~/.claude/settings.json` and
  `~/.cursor/cli-config.json`.
- An `rm -rf` or `mv` that stops halfway through a directory. The model treats
  both as one step.
- Two copies of setup running at the same time.
