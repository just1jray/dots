# Spec: dots hardening

Date: 2026-12-23. Status: proposed.

## Goal

Setup and update never lose a user's files or hooks, CI runs every test on every pull request, and GitHub settings live in Terraform.

## Decisions

- GitHub settings for this repo are managed in the owner's infrastructure repo (`infra/terraform/github`), not by hand and not here.
- Dependabot, not Renovate, updates this repo: it only has GitHub Actions to track.
- Branch prefixes `feat/ fix/ chore/ docs/` are for people; `cursor/`, `claude/` and `dependabot/` are for agents. No CI check on branch names.
- Tests must be shown to fail when the behaviour they cover is broken.

## Work

### PR 1: CI runs everything (`chore/ci-hardening`)
- Run `claude/hooks/tests/*.test.sh` on both operating systems.
- Remove both `paths:` filters from the ShellCheck workflow, so its checks can be required.
- `permissions: contents: read` at the top of that workflow. `concurrency` that cancels superseded pull request runs in both workflows.
- Pin every action to a full commit SHA with a version comment. Add `.github/dependabot.yml`: monthly, grouped, 7-day cooldown.
- Pin the ShellCheck version.
- Parse checks: `zsh -n` for `zsh/*` and `jq empty` for JSON, on macOS.
- Review workflow: write "No review ran" to the job summary when the action skipped itself.
- Keep job names `ShellCheck Analysis` and `Regression tests (...)`: the ruleset refers to them.

### PR 2: retire the Stop hook safely (`fix/retire-stop-hook`), supersedes #62
- Delete the Stop hook, its test and its settings stanza.
- Cleanup removes only entries for an explicit list of retired dots scripts, and logs each removal. It never infers staleness from a missing file.
- Tests: `guard.sh --log <hooks dir>/guard.log`, `guard.sh; exit 0`, a user hook moved to a backup, and an untracked hook in the hooks directory all survive.

### PR 3: setup and update keep user data (`fix/setup-data-safety`)
- When setup moves an existing `~/.claude/hooks` aside, the user's own hook files keep working, or setup warns by name.
- Put a freshly found Homebrew on PATH for the rest of the run; missing `jq` in the `ai` profile is a recorded failure.
- Font step: `fc-cache` failure warns rather than aborts; failed download or missing `unzip` is a recorded failure.
- Status line reset times work with GNU `date`.
- New tests, each proven by breaking the code: real file and directory are backed up with contents intact; update leaves a regular file alone; dry run leaves HOME byte-identical; `~/.gitconfig.local` survives a rerun; update against a real local bare remote with a dirty tree and with a diverged branch; `dots_root` depth; completion link cleanup.

### PR 4: force-push hook (`fix/force-push-hook`)
- Recognise shell keywords and grouping as prefixes, respect quotes when splitting, and handle wrapper options that take values.
- Stop blocking commit messages that only mention a force push.
- The hook is a convenience; the server-side ruleset is the control. Say so in its header.

### PR 5: remove dead code (`chore/remove-dead-code`)
- `add_child_links`; the unused function, palettes and duplicate glyph branch in the status line script; the comment-only `profile-macos` and `profile-linux`; `ZSH_PLUGINS_DIR`; `extra_failures`; the `!lib/` ignore rules.
- Cheatsheet: drop generic Git and Vim tutorials, correct stale rows. README: correct what `minimal` installs, fix the broken code fence, link to `--help`.
- Brewfile: `cursor` is now `grok-build-app`.

### PR 6: invariants (`chore/invariants`), supersedes #61
- Keep the bash 3.2 and strict-mode checks and widen the bash 4 patterns (`local -A`, `declare -gA`, `local -n`, `${x^}`, `${x,}`, `|&`). Drop the theme greps and the branch-name rule. Leave the CLAUDE.md files as they are.

## Deferred, needs the owner
- Prune code for the old `llm/skills` layout: after every machine has run `update.sh`.
- Reading usage limits from the status line's stdin instead of the API: needs a live check first.
- `profile-work`: after checking the work machine.

## Done when
All suites pass on macOS bash 3.2 and Ubuntu, every new test has been seen to fail against broken code, and each pull request is reviewable on its own.
