---
description: "Build a whole epic - a folder of PRDs - unattended, one milestone at a time, each in a fresh agent, on one task branch. Stops at Gate 1 (the queue) and Gate 2 (everything built), and resumes from disk after a crash."
argument-hint: "<epic> from branch <source-ref> [--space] [--prds <folder>]   |   <epic>   (resume)"
allowed-tools: Bash, Read, Write, Edit, Glob, Grep, Skill, Agent
---

## Result

!`.claude/scripts/epic.sh slash $ARGUMENTS`

## What this is

`/plan-prd` builds one PRD. This builds an **epic**: many clean PRDs, already
written, built one after another on **one task** - one branch, one PR per repo -
with no one watching between the two gates. A run of 28 PRDs is many hours.

Three things make that survivable, and every rule below protects one of them:

- **You are the coordinator, not the builder.** Every milestone is built by a fresh
  `epic-builder` agent and reviewed by fresh reviewers. Your context holds only
  their short reports, so it lasts the whole run.
- **Disk is the memory.** `queue.json` (through `epic.sh`, never by hand) says what
  is done; `NOTES.md` carries what builders learned; one local commit per milestone
  holds the code. Nothing important lives only in this conversation. If the session
  dies or compacts, `/build-epic <epic>` picks up at the first unfinished milestone.
- **Checks decide, not reports.** A builder saying GREEN is a claim. You run the
  build and the tests yourself before anything is reviewed or committed.

```
tasks/<date>_<epic>/
  epic.md                 the source epic, if there is one - read, never edited
  prds/<id>-<slug>.md     one PRD each, ids 01, 02, ... in build order
  queue.json              epic.sh's state - never edit it by hand
  NOTES.md                what each milestone learned, for the next builder
  plans/<id>-m<n>.md      one plan per milestone, written by its builder
  evidence/<id>-m<n>.md   RED/GREEN evidence per milestone
  api-contract.md         one per epic, appended by milestones that change a boundary
  testing.md              written at Gate 2, one section per repo, for /pr
```

A PRD needs the `/plan-prd` milestones table - a header starting
`| # | Milestone |` with `Repos` and `Status` columns - and may say
`Depends on: 03, 07` on one line, naming earlier PRDs.

Dispatch on the `mode` line above.

## mode usage / new - set the epic up

Parse `$ARGUMENTS` like `/plan-prd`: the first word is the **epic** name (kebab-case;
it is the task name and the branch), what follows `from branch` / `from` / `--from`
is the **source branch**, `--space` asks for worktrees, `--prds <folder>` is where the
PRDs are now. No source branch: ask. Never default one.

```bash
date +%F
mkdir -p tasks/<YYYY-MM-DD>_<epic>/prds
```

With `--prds`, copy the PRDs in, keeping or giving them `<id>-<slug>.md` names in
the order the user's folder implies - if that order is not obvious, ask. Without
it, tell the user to put them in `prds/` and stop. Write the source branch and
isolation at the top of `epic.md` (create it if the epic has no source file; if it
does, copy it in and add them above its first line):

```
Source branch: origin/<ref>
Isolation: inplace | space
```

Then continue as `init`.

## mode init - build the queue

```bash
.claude/scripts/epic.sh init <epic>
.claude/scripts/epic.sh check <epic>
```

`check` prints ERROR and WARN lines. For each:

- **No milestones table.** Read the PRD's acceptance criteria and write a table into
  it, in `/plan-prd`'s shape: business outcomes, small enough that one agent builds
  each in one pass, Status `pending`. Mark the PRD with an HTML comment
  `<!-- milestones table written by /build-epic -->` so Gate 1 shows it.
- **An oversized row** - one that clearly hides several outcomes ("the whole admin
  panel") - split it into rows the same way, and mark it the same way.
- **A dependency that is missing or not earlier.** Do not guess. Report it at Gate 1.
- **No repos named.** Fill the Repos cell from the PRD if it says; otherwise report it.

Rebuild with `epic.sh init <epic> --force` after any PRD edit, re-run `check`, then
go to Gate 1.

## mode gate1 - GATE 1: stop and wait

Read the PRDs only as far as their titles, milestone rows and dependencies. Report
and **stop**:

```
Epic: <epic>    tasks/<date>_<epic>/
  PRDs <n>   milestones <n>   repos <list from epic.sh repos>
  Branch     <prefix>/<epic>  (one, in every repo)  from <source branch>   isolation <inplace|space>
  Start      .claude/scripts/task.sh start <epic> <repos> --from <ref> [--space]

<epic.sh status output>

Tables I wrote or split:  <PRD ids, or "none">
Problems:                 <unresolved check lines, or "none">

Each milestone: fresh builder -> build + tests run by me -> review -> local commit.
Blocked after 2 fix rounds: set aside, its dependents skipped, the rest continues.
I stop again only when nothing buildable is left. Say go, or what to change.
```

Before they say go, tell them once: an unattended run stalls on the first permission
prompt, so it wants auto mode, or a `settings.local.json` that allows the repos' test
and build commands, `git add`, `git commit` and `git stash`. And a laptop that sleeps
stops it.

Anything other than an explicit yes - a reorder, a different branch, a PRD fixed -
means edit, `init --force`, `check`, and stop here again. On yes:

```bash
.claude/scripts/epic.sh approve <epic>
.claude/scripts/task.sh start <epic> <repos> --from <ref>    # plus --space if epic.md says space
```

If a repo fails to join, say why and stop, as `/plan-prd` does. Then read each
repo's `AGENTS.md` once (`task.sh where <epic>` gives the directories) and keep one
line per repo on what it requires of implementation - every builder gets those
lines. Then the loop.

## mode resume - the loop

Coming here from a fresh session, first make the working directories clean. A
crash mid-milestone leaves its partial work uncommitted; it is set aside, never
committed and never deleted:

```bash
.claude/scripts/task.sh report <epic>     # uncommitted per repo
# per repo with uncommitted changes, from its working directory:
git add -A
git reset -q -- ':(glob)**/.env*' ':(glob)**/*.pem' ':(glob)**/*.key' ':(glob)**/id_rsa*' ':(glob)**/*credentials*'
git stash push --staged -m "epic <epic>: partial <id> M<n>, set aside on resume"
```

Then repeat until `epic.sh next` says DONE or STUCK. **Do not stop between
milestones** - not to report, not to ask. Gate 1 approved all of them.

**1. Next.** `epic.sh next <epic>` prints `id  n  prd  name  repos`. Re-read it every
time; never carry the position in your head. `epic.sh mark <epic> <id> <n> in-progress`.
Record each repo's base: `git -C <dir> rev-parse HEAD`.

**2. Build.** One `epic-builder` agent, mode `build`, handed exactly what its file
lists: the milestone, the PRD path, the workspace root (`task.sh root`), the
`repo<TAB>dir` lines for this milestone's repos (`task.sh where <epic> <repo>`), the
plan path `plans/<id>-m<n>.md`, the evidence path `evidence/<id>-m<n>.md`, the base
commits, and the repo-rule lines. Keep its report; do not read its files unless a
later step needs them.

- `STOPPED` on a learned file: run `/learn tdd-workflow <repo>` yourself and start
  the builder again. That is not a failure.
- `STOPPED` on anything else: the milestone is blocked - step 6.

**3. Check it yourself.** Per repo, from its directory, the `<build>` and
`<test-changed>` commands from `.claude/learned/<repo>/tdd-workflow.md`'s Commands
table, with `<base>` = the recorded base. Read the summary and the failures, not the
whole log. Red: an `epic-builder` in mode `fix`, handed the failing output. Two fix
rounds, then blocked.

**4. Review.** Measure the diff: `git diff --stat <base>` per repo.

- **Small** - 80 changed lines or fewer across the milestone, and no security
  trigger: read the diff yourself against the milestone row and the acceptance
  criteria it delivers. You did not write it, so this is still a second reading.
- **Otherwise** - run `/plan-prd` Phase 6 step 5 exactly: `graph.sh review`, then the
  reviewers by language, each handed the base commit, the evidence path and the
  repo's `AGENTS.md` path. Dispatch them together.
- A **security trigger** - payments or balances, auth, webhooks or provider
  callbacks, external provider calls, crypto, user input at a boundary, a dependency
  manifest, a migration - always gets `security-reviewer` (and `database-reviewer`
  for a migration or query), whatever the size.

CRITICAL or HIGH findings: an `epic-builder` in mode `fix` with the findings, then
step 3 again. These share the two fix rounds from step 3 - a milestone gets two in
total. MEDIUM and below are noted for Gate 2 and not fixed.

**5. Commit.** Per repo the milestone changed, from its directory - the only commits
this run makes, local, never pushed:

```bash
git add -A
git reset -q -- ':(glob)**/.env*' ':(glob)**/*.pem' ':(glob)**/*.key' ':(glob)**/id_rsa*' ':(glob)**/*credentials*'
git commit -m "feat(<epic>): <id> M<n> <milestone name>" -m "<one line on what changed>" -m "Task: <epic>
Plan: tasks/<date>_<epic>/plans/<id>-m<n>.md"
```

`/pr`'s rules hold here: a repo's `AGENTS.md` commit format wins; a failing
pre-commit hook is a red check (step 3), never `--no-verify`. Then:

```bash
.claude/scripts/epic.sh mark <epic> <id> <n> complete <repo>@<short-sha>[,<repo>@<short-sha>]
```

Say one line - `07 M2 complete (api@1a2b3c4) - 31/84` - and go to step 1.

**6. Blocked.** Never commit a milestone that is not green and reviewed. Set its
work aside the way a resume does, labelled `epic <epic>: blocked <id> M<n>`, then
`epic.sh mark <epic> <id> <n> blocked "<reason in one line>"`, and append the reason
and the stash name to `NOTES.md` under `## Blocked`. `epic.sh next` now skips that
PRD and every PRD that depends on it. Go to step 1.

When the session compacts, nothing is lost: re-read this file's loop and `epic.sh
next`, and carry on.

## mode done, or STUCK - GATE 2: stop

`next` says DONE (all complete) or STUCK (what is left is blocked or depends on
something blocked). Either way:

1. Write `testing.md`: one `## <repo>` section per repo, combining that repo's
   sections from `evidence/*.md` - what is now guaranteed, and the commands that
   prove it. `/pr` lifts the PR's Testing section from this file.
2. Report and **stop**. No push, no PR.

```
Epic <epic>: <complete>/<total> milestones, <n> blocked     <hh:mm since approval, if known>

<epic.sh status output>

Blocked:
  <id> M<n>  <reason>   work set aside in: git stash list | grep "<id> M<n>"
  dependents skipped: <ids>

Per repo: <repo>  <n> commits on <prefix>/<epic>   tests <pass/total>
Review findings left open (MEDIUM and below): <list, or "none">
Learned files refreshed during the run (unreviewed): <list, or "none">

Ready for /pr? It pushes <prefix>/<epic> and opens one PR per repo against <base>.
```

On yes, run `/pr <epic>`. A blocked milestone, once its cause is fixed, is
`epic.sh mark <epic> <id> <n> pending` and `/build-epic <epic>` - the loop picks it
and its dependents up, on the same branch, before or after the PR.

## What never happens

- No push, no PR, no branch other than the task's, before Gate 2's yes.
- No milestone committed red, unreviewed, or with an open CRITICAL or HIGH finding.
- No editing `queue.json` by hand, and no rebuilding it (`init --force`) after Gate 1.
- No building in this session's own context. Even a one-line milestone goes to a
  builder: the run's length depends on this context staying small.
- No stopping between gates to ask whether to continue.
- No discarding work: anything not committed is stashed, with a label, never reset.

## Integration

- `epic-builder` - the builder and the fixer, a fresh context per milestone.
- `/plan` - the builder follows its PRD artifact mode, without its confirmation stop.
- `tdd-workflow` - the method inside every build.
- `/plan-prd` Phase 6 step 5 - the review dispatch, reused as written.
- `task.sh` - starts the one task; `epic.sh` - the queue; `/pr` - the push and the PR.
- `/plan-prd` - to write one PRD in the right shape before it joins an epic.
