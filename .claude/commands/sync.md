---
description: Merge one base branch into another (main -> dev, a release into the next) without a task - a throwaway worktree, one PR per repo, one line in release/syncs.md
argument-hint: <from> <into> <repos> | list | finish <from> <into>
allowed-tools: Bash(.claude/scripts/sync.sh:*), Bash(git:*), Bash(gh:*), Read, Edit
---

## Result

!`.claude/scripts/sync.sh slash $ARGUMENTS`

## What this is

A **sync** merges one base branch into another: `main` into `dev`, a feature
branch into a release branch, a release back into `main`. It belongs to no
feature - there is no PRD, plan or test of its own - so it is **never a task**:
no `/task start`, no state file, no `tasks/` directory. It works in a throwaway
worktree under `tmp/sync/` and leaves one line in `release/syncs.md`.

It is not a **port**. Carrying one task's commits onto another base - "PR to main
and dev too" - is `task.sh port <task> <repo> --onto <ref>`, which keeps the work
inside that task. Use `/sync` only when whole branches meet.

`sync.sh` holds the facts and does the git: it names the branch
(`<prefix>/sync-<from>-into-<into>`), makes the worktree from `origin/<into>`, runs
`git merge --no-ff origin/<from>`, and on finish removes the worktree and its local
branch. This command decides the rest.

## Your job

The result's first line says which `mode` ran.

### mode: start

Report per repo: the worktree, the branch, how many commits came across, or that
there was nothing to sync. Then, per repo with a worktree:

1. **Conflict** (a `conflict<TAB><repo><TAB><dir>` line). Resolve it in that
   directory, reading both sides - a sync conflict is two lines of work meeting,
   and neither side wins by default. If the right answer is not clear from the
   code, stop and ask; never take one side wholesale to get past it. Then
   `git add` and `git commit --no-edit` there.
2. **Verify.** Build and run the repo's tests in the worktree, the way the repo's
   `AGENTS.md` or its learned facts say. A failure that also fails on plain
   `origin/<into>` is pre-existing: show that, do not fix it here.
3. **Stop and report**: what merged, what conflicted and how it was resolved,
   test results. Pushing and opening a PR are outward-facing - wait for the user
   to say so.
4. When they do: `git push -u origin HEAD` from the worktree, then
   `gh pr create --base <into> --title "chore: merge <from> into <into>"` with a
   body that lists the merged PRs or commits and any conflict resolutions. One PR
   per repo; link siblings in each body. No trailers, no footer, as `/pr` says.
5. Then `sync.sh finish <from> <into> --pr <number>` (one repo at a time when
   their PR numbers differ). It refuses while a merge is stopped, the worktree is
   dirty, or the merge reached no remote; relay that, and never add `--force`
   unless the user asked to throw the sync away.

### mode: list

Relay each open sync: repo, state (`clean`, `dirty`, `conflict`), and whether it
is pushed. An open sync whose PR has merged should be finished.

### mode: finish

The result lists the open syncs - nothing was removed yet. Check the named one is
`clean` with `unpushed 0`, then run `sync.sh finish <from> <into> --pr <n>`
yourself and report what it recorded.

### mode: error

Relay the message.

Never push to `<into>` directly, never delete a source branch, and never sync a
repo in `REFERENCE_REPOS` - `sync.sh` refuses it, and that is not a bug to route
around.
