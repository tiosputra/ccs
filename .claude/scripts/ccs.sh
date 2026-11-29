#!/usr/bin/env bash
#
# ccs.sh - health check and improvement notes for the workspace system itself.
#
# task.sh looks after tasks. This one looks after the thing that runs tasks:
# the commands, skills, scripts and rules under .claude/, and whether they
# still describe the workspace as it actually is.
#
# Read-only except `note`, which appends one line to .claude/ccs-notes.md.
#
# Usage:
#   ccs.sh check                 run every check, print findings
#   ccs.sh note <text>           record one line of friction, dated
#   ccs.sh notes                 print recorded notes
#   ccs.sh slash <args...>       dispatcher for the /ccs command
#
# Findings are printed as:
#   finding<TAB><high|med|low><TAB><area><TAB><message>
# and clean areas as:
#   ok<TAB><area><TAB><message>

# No `set -e`: a health check that aborts on the first grep that matches
# nothing reports less than no health check at all. Failures are values here.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CLAUDE_DIR="$ROOT/.claude"
NOTES="$CLAUDE_DIR/ccs-notes.md"
. "$SCRIPT_DIR/config.sh"
. "$SCRIPT_DIR/tasklib.sh"
cfg_resolve_renamed TASK_BRANCH_PREFIX SPACE_BRANCH_PREFIX ccs
BRANCH_PREFIX="$TASK_BRANCH_PREFIX"

usage() { sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

finding() { printf 'finding\t%s\t%s\t%s\n' "$1" "$2" "$3"; }
ok()      { printf 'ok\t%s\t%s\n' "$1" "$2"; }

# Prose files that are supposed to describe the workspace to a reader.
DOCS="$ROOT/README.md $ROOT/USAGE.md $ROOT/CLAUDE.md $CLAUDE_DIR/commands/task.md"

# Repo directory names, read from disk - the same rule task.sh uses.
all_repo_names() {
  local d
  for d in "$ROOT"/repos/*/; do
    [ -e "$d/.git" ] || continue
    basename "$d"
  done
}

# ------------------------------------------------------------------ checks --

check_repos() {
  local n repo doc name bad=0
  n="$(all_repo_names | wc -l | tr -d ' ')"

  # The roster is read from disk on purpose, so the check is not "is every
  # repo listed" - nothing lists them. It is "do the docs still send a reader
  # to the live roster, and do they name any service that no longer exists".
  for doc in "$ROOT/README.md" "$CLAUDE_DIR/commands/task.md"; do
    [ -f "$doc" ] || continue
    grep -qE '(/task|task\.sh) repos' "$doc" \
      || { finding med repos "${doc#$ROOT/} never points at '/task repos' - a reader has no way to learn what is checked out"; bad=$((bad+1)); }
  done

  # A doc naming repos/<something> that is not on disk: a stale example, or a
  # service that was removed and left a dangling reference behind.
  for name in $(grep -rhoE 'repos/[a-z][a-z0-9-]*' \
                  "$ROOT/README.md" "$ROOT/USAGE.md" "$ROOT/CLAUDE.md" "$CLAUDE_DIR"/commands/*.md \
                  "$CLAUDE_DIR"/skills/*/SKILL.md 2>/dev/null \
                | sed 's|repos/||' | sort -u); do
    case "$name" in readme|README) continue;; esac
    if [ ! -d "$ROOT/repos/$name" ]; then
      finding high repos "a doc references repos/$name, which is not checked out"
      bad=$((bad + 1))
    fi
  done

  [ "$bad" -eq 0 ] && ok repos "$n checkout(s) on disk; docs defer to the live roster and name no missing service"
}

check_scripts() {
  local f name refs bad=0
  for f in "$CLAUDE_DIR"/scripts/*.sh; do
    [ -f "$f" ] || continue
    name="$(basename "$f")"
    if ! bash -n "$f" 2>/dev/null; then
      finding high scripts "$name has a syntax error"
      bad=$((bad + 1))
      continue
    fi
    [ -x "$f" ] || { finding med scripts "$name is not executable"; bad=$((bad + 1)); }
    # Match the bare filename, not just "scripts/<name>": a library script is
    # reached by `. "$SCRIPT_DIR/config.sh"`, which names no directory.
    refs="$( { grep -rl -- "$name" "$CLAUDE_DIR" "$ROOT/README.md" "$ROOT/CLAUDE.md" 2>/dev/null || true; } \
            | grep -v "^$f\$" | wc -l | tr -d ' ')"
    if [ "$refs" -eq 0 ]; then
      finding med scripts "$name is referenced by no command, skill or doc - nothing invokes it"
      bad=$((bad + 1))
    fi
  done
  # JavaScript: a config a skill hands to a runner, or a library imported from
  # elsewhere. A library is only reached when something outside it calls it - its
  # siblings and its own tests requiring it do not count, or an imported chain with
  # no caller would vouch for itself.
  for f in "$CLAUDE_DIR"/scripts/*.js "$CLAUDE_DIR"/scripts/lib/*.js; do
    [ -f "$f" ] || continue
    name="$(basename "$f")"
    if command -v node >/dev/null 2>&1 && ! node --check "$f" 2>/dev/null; then
      finding high scripts "${f#"$CLAUDE_DIR"/} has a syntax error"
      bad=$((bad + 1))
      continue
    fi
    # The filename, or a require/import string naming it without the extension:
    # a bare stem like `utils` would match any prose that mentions utilities.
    refs="$( { grep -rlE -- "${name}|[\"'/]${name%.js}[\"']" "$CLAUDE_DIR" "$ROOT/README.md" "$ROOT/CLAUDE.md" 2>/dev/null || true; } \
            | grep -v "^$f\$" | grep -v "^$CLAUDE_DIR/tests/" | grep -v "^$CLAUDE_DIR/scripts/lib/" \
            | grep -v "^$CLAUDE_DIR/ccs-notes.md\$" | wc -l | tr -d ' ')"
    if [ "$refs" -eq 0 ]; then
      finding med scripts "${f#"$CLAUDE_DIR"/} is called by nothing outside its own library and tests - nothing invokes it"
      bad=$((bad + 1))
    fi
  done
  [ "$bad" -eq 0 ] && ok scripts "every script parses, is executable, and is referenced"
}

check_commands() {
  local f name bad=0 ref
  for f in "$CLAUDE_DIR"/commands/*.md; do
    [ -f "$f" ] || continue
    name="/$(basename "$f" .md)"
    head -1 "$f" | grep -q '^---$' \
      || { finding high commands "$name has no frontmatter"; bad=$((bad+1)); continue; }
    grep -q '^description:' "$f" \
      || { finding high commands "$name has no description - it will show blank in the picker"; bad=$((bad+1)); }
    grep -q '^allowed-tools:' "$f" \
      || { finding med commands "$name declares no allowed-tools - every call prompts"; bad=$((bad+1)); }
    # A command that eagerly runs a script must name a script that exists.
    for ref in $(grep -ohE '\.claude/scripts/[a-z0-9-]+\.sh' "$f" | sort -u); do
      [ -f "$ROOT/$ref" ] || { finding high commands "$name calls $ref, which does not exist"; bad=$((bad+1)); }
    done
  done
  [ "$bad" -eq 0 ] && ok commands "every command has frontmatter and calls only scripts that exist"
}

check_skills() {
  local d name declared bad=0 s
  for d in "$CLAUDE_DIR"/skills/*/; do
    [ -f "$d/SKILL.md" ] || { finding high skills "$(basename "$d")/ has no SKILL.md"; bad=$((bad+1)); continue; }
    name="$(basename "$d")"
    declared="$(sed -n 's/^name: *//p' "$d/SKILL.md" | head -1)"
    [ "$declared" = "$name" ] \
      || { finding high skills "skills/$name declares name: '$declared' - the directory name must match"; bad=$((bad+1)); }
    grep -q '^description:' "$d/SKILL.md" \
      || { finding high skills "skills/$name has no description - it will never auto-trigger"; bad=$((bad+1)); }
  done

  # Skills named in prose that do not exist. A dangling pointer sends a session
  # looking for guidance that was never written.
  for s in $(grep -rhoE '`[a-z][a-z0-9]*(-[a-z0-9]+)+`' "$CLAUDE_DIR"/skills/*/SKILL.md \
             "$CLAUDE_DIR"/commands/*.md "$ROOT/CLAUDE.md" 2>/dev/null \
             | tr -d '`' | grep -E -- '-(patterns|standards|workflow|design|conventions)$' | sort -u); do
    [ -d "$CLAUDE_DIR/skills/$s" ] || { finding med skills "'$s' is referenced but no such skill exists"; bad=$((bad+1)); }
  done
  [ "$bad" -eq 0 ] && ok skills "every skill is well-formed and every reference resolves"
}

# Skills and agents are the method; facts about one repo live in
# .claude/learned/<repo>/. A skill naming a repo this machine knows - a checkout
# under repos/ or a repo something was learned about - is carrying facts that
# belong in a learned file, and is wrong for every other project. The list comes
# from disk, so this check names no project itself.
#
# A name counts only where it is used as a name: backticked, alone or as the
# first segment of a path (`api`, `api/src`). Repos are often named with plain
# words, so a repo called "service" must not flag "a service/repository layer",
# nor "backend" flag "backend logic" or `backend-patterns`. A prefixed path
# (repos/api, spaces/t/api) is check_path_layout's to report.
#
# ccs-conventions is skipped here as it is there: it documents the guard, and
# its examples use the same aliases as guard-test.sh's fixture (`mobile`,
# `partner`), which any machine may also have checked out. knowledge-ops is
# skipped for the same kind of reason: its entity types (`service`, `table`,
# `event`, ...) are graph vocabulary and its examples are made-up aliases
# (`orders`), so a repo that happens to share one of those words is not named.
known_repo_names() {
  local d
  { all_repo_names
    for d in "$CLAUDE_DIR"/learned/*/; do [ -d "$d" ] && basename "$d"; done
  } | sort -u
}

check_skill_facts() {
  local name f hits bad=0 bt='`'
  for name in $(known_repo_names); do
    for f in "$CLAUDE_DIR"/skills/*/*.md "$CLAUDE_DIR"/agents/*.md; do
      [ -f "$f" ] || continue
      case "$f" in */skills/ccs-conventions/*|*/skills/knowledge-ops/*) continue ;; esac
      hits="$(grep -cE "$bt$name($bt|/)" "$f" 2>/dev/null)"
      [ -n "$hits" ] || hits=0
      if [ "$hits" -gt 0 ]; then
        finding med skills "${f#$ROOT/} names repo '$name' $hits time(s) - repo facts belong in .claude/learned/$name/, not in a skill"
        bad=$((bad+1))
      fi
    done
  done
  [ "$bad" -eq 0 ] && ok skills "no skill or agent names a repo this machine knows ($(known_repo_names | wc -l | tr -d ' ') known)"
}

# Skills and agents are handed a working directory; they never build one. A
# path layout named in one - spaces/, space.sh, a concrete repos/<name> - is
# the task machinery leaking into the method, and breaks the moment a task
# works the other way. ccs-conventions describes that machinery, so it is the
# one skill allowed to name it.
check_path_layout() {
  local f hits bad=0
  for f in "$CLAUDE_DIR"/skills/*/*.md "$CLAUDE_DIR"/agents/*.md; do
    [ -f "$f" ] || continue
    case "$f" in */skills/ccs-conventions/*) continue ;; esac
    hits="$(grep -cE 'spaces/|space\.sh|repos/[a-z]' "$f" 2>/dev/null)"
    [ -n "$hits" ] || hits=0
    if [ "$hits" -gt 0 ]; then
      finding med skills "${f#$ROOT/} names a path layout $hits time(s) - a skill works in the directory it is handed; task.sh where decides where that is"
      bad=$((bad+1))
    fi
  done
  [ "$bad" -eq 0 ] && ok skills "no skill or agent names a path layout - they work where they are handed"
}

# An agent's description is what a session reads when deciding to spawn it, so
# it says when the flow calls the agent. "PROACTIVELY" or "MUST BE USED" pulls
# sessions into spawning it without the working directory and base ref it
# needs. And an agent is reached by something: a command names it in
# backticks, or its description says it is run by hand. One with neither was
# imported and never wired in. ccs-conventions holds the rest of the rules;
# these two are the ones a text match can check without false alarms.
check_agents() {
  local f name desc n=0 bad=0
  for f in "$CLAUDE_DIR"/agents/*.md; do
    [ -f "$f" ] || continue
    n=$((n+1))
    name="$(basename "$f" .md)"
    desc="$(sed -n 's/^description: *//p' "$f" | head -1)"
    case "$desc" in
      *PROACTIVELY*|*"MUST BE USED"*)
        finding med agents "agents/$name.md's description says PROACTIVELY or MUST BE USED - sessions spawn it off the flow; say when the flow calls it instead"
        bad=$((bad+1)) ;;
    esac
    if ! grep -qF "\`$name\`" "$CLAUDE_DIR"/commands/*.md 2>/dev/null; then
      case "$desc" in
        *"by hand"*) ;;
        *) finding med agents "agents/$name.md is named by no command and its description does not say it is run by hand - nothing reaches it"
           bad=$((bad+1)) ;;
      esac
    fi
  done
  [ "$bad" -eq 0 ] && ok agents "every agent ($n) is reached by a command or run by hand, and none claims to be used proactively"
}

check_docs_commands() {
  local c bad=0
  for c in $(grep -rhoE '(^|[ `(])/[a-z][a-z0-9-]{2,}' \
               "$ROOT/README.md" "$ROOT/USAGE.md" "$ROOT/CLAUDE.md" "$CLAUDE_DIR"/commands/*.md \
               "$CLAUDE_DIR"/skills/*/SKILL.md 2>/dev/null \
             | tr -d ' `(' | sed 's|^/||' | sort -u); do
    [ -f "$CLAUDE_DIR/commands/$c.md" ] && continue
    # Skills and built-ins are invoked the same way; only flag names that look
    # like this workspace's own commands and have no file.
    case "$c" in
      space)
        finding high commands "docs reference /space, which /task replaced - start, list and finish tasks with /task"
        bad=$((bad + 1)); continue ;;
      task|plan|plan-prd|pr|ccs|learn|graph|idea|brand|market|decide) ;;
      *) continue ;;
    esac
    finding high commands "docs reference /$c but .claude/commands/$c.md does not exist"
    bad=$((bad + 1))
  done
  [ "$bad" -eq 0 ] && ok docs "every workspace command named in the docs exists"
}

check_settings() {
  local f="$CLAUDE_DIR/settings.json" ref bad=0
  [ -f "$f" ] || { finding med settings "no settings.json"; return 0; }
  python3 -c "import json,sys;json.load(open('$f'))" 2>/dev/null \
    || { finding high settings "settings.json is not valid JSON"; return 0; }
  for ref in $(grep -ohE '\.claude/scripts/[a-z0-9-]+\.sh' "$f" | sort -u); do
    [ -f "$ROOT/$ref" ] || { finding med settings "settings.json names $ref, which does not exist"; bad=$((bad+1)); }
  done
  # A hook may inform, never gate (see ccs-conventions, "No hook enforces the
  # rules"): each one ends in `exit 0`, so a broken script cannot refuse a session.
  local cmd
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    case "$cmd" in
      *"exit 0") ;;
      *) finding high settings "hook '$cmd' does not end in 'exit 0' - a failure there could block every session"; bad=$((bad+1)) ;;
    esac
  done <<EOF
$(python3 -c "
import json
for evs in json.load(open('$f')).get('hooks', {}).values():
    for m in evs:
        for h in m.get('hooks', []):
            print(h.get('command', '').strip())
" 2>/dev/null)
EOF
  [ "$bad" -eq 0 ] && ok settings "valid, every script it names exists, every hook fails open"
}

# USAGE.md is the one page that lists every command for a newcomer, so unlike
# the other docs it is meant to repeat the truth rather than point at it. What
# can drift is the list: a command added under .claude/commands/ and never
# written up is invisible to anyone reading the guide. The other checks scan it
# like README.md - command names, branch prefixes, repo names.
check_usage() {
  local f="$ROOT/USAGE.md" c bad=0 n=0
  [ -f "$f" ] || { finding med docs "USAGE.md is missing - README.md sends newcomers to it for the command list"; return 0; }
  for c in "$CLAUDE_DIR"/commands/*.md; do
    [ -f "$c" ] || continue
    c="$(basename "$c" .md)"; n=$((n + 1))
    grep -qE "(^|[^a-z0-9-])/$c([^a-z0-9-]|\$)" "$f" \
      || { finding med docs "/$c is a command but USAGE.md never mentions it - add it to the guide"; bad=$((bad + 1)); }
  done
  [ "$bad" -eq 0 ] && ok docs "USAGE.md covers every command ($n)"
}

check_config() {
  # Per-machine settings live in a gitignored .env. The check is not "is the
  # prefix ccs" - there is no right value any more - it is whether the
  # mechanism still works: a template exists, it lists every setting the
  # scripts read, and nobody has committed their own .env.
  local bad=0 var
  if [ ! -f "$ROOT/.env.example" ]; then
    finding high config ".env.example is missing - nothing tells a new machine what is configurable"
    bad=$((bad + 1))
  else
    for var in $(grep -rhoE 'cfg_resolve(_renamed)? +[A-Z_]+' "$CLAUDE_DIR"/scripts/*.sh 2>/dev/null \
                 | awk '{print $2}' | sort -u); do
      grep -qE "^[[:space:]]*#?[[:space:]]*$var[[:space:]]*=" "$ROOT/.env.example" \
        || { finding med config "$var is resolved by a script but absent from .env.example"; bad=$((bad+1)); }
    done
  fi
  if git -C "$ROOT" ls-files --error-unmatch .env >/dev/null 2>&1; then
    finding high config ".env is tracked in git - one person's settings would become everyone's"
    bad=$((bad + 1))
  fi
  [ "$bad" -eq 0 ] && ok config "prefix '$BRANCH_PREFIX' (from $(cfg_source TASK_BRANCH_PREFIX)); .env.example documents every setting and .env is untracked"
}

check_doc_prefix() {
  # No tracked file may name a branch prefix: it differs per machine, so a
  # literal is wrong for everyone but its author. Docs write <prefix>/<task>.
  local f hit bad=0
  for f in "$ROOT/CLAUDE.md" "$ROOT/README.md" "$ROOT/USAGE.md" "$CLAUDE_DIR"/commands/*.md \
           "$CLAUDE_DIR"/skills/*/SKILL.md; do
    [ -f "$f" ] || continue
    for hit in $(grep -ohE '[a-z][a-z0-9-]*/<task>' "$f" 2>/dev/null | sort -u); do
      case "${hit%%/*}" in
        spaces|tasks|repos|docs|project|business|release|testing) continue ;;
      esac
      finding med docs "${f#$ROOT/} hardcodes '$hit' - the prefix is per machine, write '<prefix>/<task>'"
      bad=$((bad + 1))
    done
  done
  [ "$bad" -eq 0 ] && ok docs "no tracked file names a branch prefix"
}

check_branch_prefix() {
  # Open work only. A closed task's PRD, plan and log record what happened
  # under whatever prefix applied then; rewriting them to satisfy a check
  # would be falsifying the record, so they are skipped. A task is closed once
  # its log.md records a Closed date - /task finish writes it just before
  # teardown. A log without one is /save-session's working log of an open task.
  local d f task pfx bad=0
  for d in "$ROOT"/tasks/*_*/; do
    [ -d "$d" ] || continue
    [ -f "$d/log.md" ] && log_closed "$d/log.md" && continue
    task="$(basename "$d")"; task="${task#*_}"
    [ -n "$task" ] || continue
    for f in "$d"prd.md "$d"plan*.md; do
      [ -f "$f" ] || continue
      # The name must end the token. `\b` would stop at a dot, so a file path like
      # services/<task>.service.ts read as a branch called 'services'. A trailing
      # dot still counts when it ends a sentence rather than starts an extension.
      for pfx in $(grep -ohE "[a-z][a-z0-9-]*/$task([^a-zA-Z0-9_/.-]|\.([^a-zA-Z0-9]|$)|$)" "$f" 2>/dev/null | sed 's|/.*||' | sort -u); do
        # Path segments, not branch prefixes: a plan naming
        # docs/testing/... must not read as a branch called 'testing'.
        # The .claude/ subdirectories are here for the same reason - machinery
        # work is named after the artifact it builds, so a PRD for a command
        # called X legitimately writes commands/X and scripts/X.
        case "$pfx" in origin|refs|remotes|spaces|tasks|repos|docs|project|business|testing|release|commands|scripts|skills|agents) continue;; esac
        if [ "$pfx" != "$BRANCH_PREFIX" ]; then
          finding med branch "${f#$ROOT/} names the branch '$pfx/$task', but this machine resolves '$BRANCH_PREFIX/' - a PRD should say '<prefix>/<task>'"
          bad=$((bad + 1))
        fi
      done
    done
  done
  [ "$bad" -eq 0 ] && ok branch "no open task artifact pins a branch prefix"
}

check_legacy_branches() {
  # Task branches left over from an earlier prefix. `for-each-ref` gives a
  # stable machine-readable format, which is why it is used here. These branches are the
  # user's to rename or delete - some carry commits that exist on no remote -
  # so they are reported, never touched.
  local tasks task repo ref pfx bad=0
  tasks="$( { ls -d "$ROOT"/tasks/*_*/ 2>/dev/null || true; } \
            | sed -e 's|/$||' -e 's|.*/||' -e 's|^[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}_||' \
            | sort -u)"
  for repo in $(all_repo_names); do
    while read -r ref; do
      [ -n "$ref" ] || continue
      pfx="${ref%%/*}"; task="${ref#*/}"
      [ "$pfx" = "$BRANCH_PREFIX" ] && continue
      case "$pfx" in feature|release|hotfix|bugfix|main|master|develop|dev|staging) continue;; esac
      printf '%s\n' "$tasks" | grep -qx -- "$task" || continue
      finding low legacy "repos/$repo still has '$ref' - a task branch under an older prefix than '$BRANCH_PREFIX/'"
      bad=$((bad + 1))
    done <<EOF
$(git -C "$ROOT/repos/$repo" for-each-ref --format='%(refname:short)' refs/heads 2>/dev/null || true)
EOF
  done
  [ "$bad" -eq 0 ] && ok legacy "no task branches left under an older prefix"
}

check_artifacts() {
  # One task, one directory: tasks/<YYYY-MM-DD>_<task>/ holding prd.md, plan.md,
  # plan-m<N>.md, api-contract.md, testing.md and log.md, plus any supporting
  # file (.sql, .csv, notes). A file loose in tasks/ is a stray, and so is a renamed
  # copy of a standard artifact - plan-v2.md is invisible to every command.
  # Source material the whole project shares lives beside tasks/, in project/.
  local log d f name task bad=0 entry repo
  # tasks/ was called docs/ until 2026-10-13, with the project's source material
  # in docs/_project/. A machine that pulled the rename still has the old layout,
  # and every command now looks in tasks/ - so its task logs read as missing.
  if [ -d "$ROOT/docs" ]; then
    finding high artifacts "docs/ still exists - task directories moved to tasks/ and docs/_project/ to project/; move them (mv docs/_project project; mv docs tasks) or no command finds them"
    bad=$((bad + 1))
  fi
  for entry in "$ROOT"/tasks/*; do
    [ -e "$entry" ] || continue
    name="$(basename "$entry")"
    case "$name" in README.md) continue ;; esac
    if [ ! -d "$entry" ]; then
      finding med artifacts "tasks/$name is a loose file - every task artifact belongs in tasks/<YYYY-MM-DD>_<task>/"
      bad=$((bad + 1))
      continue
    fi
    case "$name" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_?*) ;;
      *) finding med artifacts "tasks/$name is not named <YYYY-MM-DD>_<task> - the date is the day the task opened"
         bad=$((bad + 1)); continue ;;
    esac
    for f in "$entry"/*; do
      [ -e "$f" ] || continue
      case "$(basename "$f")" in
        prd.md|plan.md|log.md|testing.md|api-contract.md) ;;
        plan-m[0-9]*.md)
          # plan-m2.md yes, plan-m2-old.md no.
          basename "$f" | grep -qE '^plan-m[0-9]+\.md$' || {
            finding med artifacts "tasks/$name/$(basename "$f") looks like a renamed plan - commands only read plan.md and plan-m<N>.md"
            bad=$((bad + 1)); } ;;
        prd[-_.]*|plan[-_.]*|testing[-_.]*|api-contract[-_.]*|log[-_.]*)
          finding med artifacts "tasks/$name/$(basename "$f") looks like a renamed copy of a standard artifact - commands read only the exact name, so revise that file instead"
          bad=$((bad + 1)) ;;
        *) ;;  # a supporting file
      esac
    done
  done
  for log in "$ROOT"/tasks/*_*/log.md; do
    [ -f "$log" ] || continue
    d="$(dirname "$log")"; name="$(basename "$d")"; task="${name#*_}"
    if [ ! -f "$d/prd.md" ]; then
      finding low artifacts "tasks/$name/log.md has no prd.md - '$task' ran outside the documented flow"
      bad=$((bad + 1))
    fi
  done
  # Open tasks, read through tasklib.sh so both layouts and legacy metadata count.
  for task in $(task_names); do
    if ! task_meta "$task" >/dev/null 2>&1; then
      finding med artifacts "spaces/$task has no task metadata - report and finish will be thin"
      bad=$((bad + 1))
    fi
    if [ -z "$(task_repos "$task")" ]; then
      finding med artifacts "task '$task' holds no repo - an orphan left by a failed start or finish; task.sh finish $task --force clears it"
      bad=$((bad + 1))
      continue
    fi
    for repo in $(task_repos "$task"); do
      if [ ! -e "$(task_workdir "$task" "$repo")/.git" ]; then
        finding med artifacts "task '$task' lists $repo, but its working directory is gone"
        bad=$((bad + 1))
        continue
      fi
      # An in-place task holds a checkout only while it is on the task branch;
      # moved by hand, the task's work lands on whatever branch it was moved to.
      [ "$(task_isolation "$task")" = inplace ] || continue
      local on
      on="$(git -C "$ROOT/repos/$repo" symbolic-ref --short -q HEAD 2>/dev/null || echo detached)"
      if [ "$on" != "$(task_branch "$task")" ]; then
        finding med artifacts "repos/$repo is on '$on', not task '$task''s branch - edits there no longer land on the task branch; task.sh start $task $repo puts it back"
        bad=$((bad + 1))
      fi
    done
  done
  [ "$bad" -eq 0 ] && ok artifacts "every task doc sits in tasks/<date>_<task>/ under a standard or supporting name, logs trace back to PRDs, no orphan tasks"
}

check_business() {
  # The business pipelines find their files by name, the way task commands find
  # prd.md: business.sh prints them, /decide reads them. So the names are
  # standard artifacts, and a renamed copy (brief-v2.md, scan-old.md) or a file
  # outside the layout is invisible to every command. business/README.md maps it.
  local B="$ROOT/business" entry name f bad=0
  [ -d "$B" ] || { ok business "no business pipeline has run yet"; return 0; }
  for entry in "$B"/*; do
    [ -e "$entry" ] || continue
    name="$(basename "$entry")"
    case "$name" in
      README.md|ideas|branding|marketing|decide.md|launch) ;;
      decide[-_.]*) finding med business "business/$name looks like a renamed copy of decide.md - /decide keeps its history inside that file"
                    bad=$((bad + 1)) ;;
      *) finding med business "business/$name is outside the layout - ideas/, branding/, marketing/, decide.md and launch/ are all a command reads"
         bad=$((bad + 1)) ;;
    esac
  done
  for entry in "$B"/ideas/*; do
    [ -e "$entry" ] || continue
    name="$(basename "$entry")"
    if [ ! -d "$entry" ] || ! printf '%s' "$name" | grep -qE '^[a-z0-9]+(-[a-z0-9]+)*$'; then
      finding med business "business/ideas/$name is not a kebab-case idea directory - /idea writes ideas/<idea>/brief.md"
      bad=$((bad + 1)); continue
    fi
    [ -f "$entry/brief.md" ] || { finding low business "business/ideas/$name has no brief.md - /decide has nothing to judge it on"; bad=$((bad + 1)); }
    for f in "$entry"/brief[-_.]*; do
      [ -e "$f" ] && [ "$(basename "$f")" != brief.md ] || continue
      finding med business "business/ideas/$name/$(basename "$f") looks like a renamed brief - /idea revises brief.md in place"
      bad=$((bad + 1))
    done
  done
  for f in "$B"/branding/* "$B"/marketing/*; do
    [ -e "$f" ] || continue
    name="${f#"$B"/}"
    case "$name" in
      branding/state.json|branding/modules|branding/founders|branding/voice.md) ;;
      marketing/scan.md|marketing/compete|marketing/brief.md) ;;
      *) finding med business "business/$name is outside the layout - business/README.md lists what /brand and /market write"
         bad=$((bad + 1)) ;;
    esac
  done
  for entry in "$B"/launch/*; do
    [ -e "$entry" ] || continue
    name="$(basename "$entry")"
    if [ ! -d "$entry" ] || [ ! -d "$B/ideas/$name" ]; then
      finding med business "business/launch/$name has no matching business/ideas/$name - /launch writes launch/<idea>/ for an idea that exists"
      bad=$((bad + 1)); continue
    fi
    for f in "$entry"/*; do
      [ -e "$f" ] || continue
      case "$(basename "$f")" in
        positioning.md|landing-page.md|email-sequence.md|ads.md|video-scripts.md|calendar.md|social.md|articles|review.md) ;;
        *) finding med business "business/launch/$name/$(basename "$f") is outside the layout - business/README.md lists what /launch writes"
           bad=$((bad + 1)) ;;
      esac
    done
  done
  [ "$bad" -eq 0 ] && ok business "business/ holds only what /idea, /brand, /market, /decide and /launch write, under their fixed names"
}

check_notes() {
  local n=0
  # `grep -c` prints 0 and exits 1 when nothing matches, so a `|| echo 0`
  # fallback appends a second line and breaks the comparison below.
  [ -f "$NOTES" ] && n="$(grep -c '^- \[ \]' "$NOTES" 2>/dev/null)"
  [ -n "$n" ] || n=0
  if [ "$n" -gt 0 ]; then
    printf 'notes\t%s\topen improvement notes recorded during real runs\n' "$n"
  else
    ok notes "nothing recorded - use '/ccs note <what got in the way>' during a task"
  fi
}

cmd_check() {
  printf 'root\t%s\n' "$ROOT"
  printf 'prefix\t%s\t%s\n\n' "$BRANCH_PREFIX" "from $(cfg_source TASK_BRANCH_PREFIX)"
  check_repos
  check_scripts
  check_commands
  check_skills
  check_skill_facts
  check_path_layout
  check_agents
  check_settings
  check_docs_commands
  check_usage
  check_config
  check_doc_prefix
  check_branch_prefix
  check_legacy_branches
  check_artifacts
  check_business
  check_notes
}

# ------------------------------------------------------------------- notes --

cmd_note() {
  local text="$*"
  [ -n "$text" ] || { echo "nothing to record - ccs.sh note <text>" >&2; exit 1; }
  if [ ! -f "$NOTES" ]; then
    cat >"$NOTES" <<'HDR'
# ccs notes

Friction found while running real tasks, recorded in the moment so it is still
true when someone reads it. One line each; `/ccs` turns them into a worklist.

Written by `.claude/scripts/ccs.sh note`. Tick a line off when it ships.

HDR
  fi
  printf -- '- [ ] %s — %s\n' "$(date '+%Y-%m-%d')" "$text" >>"$NOTES"
  printf 'recorded\t%s\n' "${NOTES#$ROOT/}"
  tail -1 "$NOTES"
}

cmd_notes() {
  [ -f "$NOTES" ] || { echo "no notes yet"; return 0; }
  cat "$NOTES"
}

# ------------------------------------------------------------------- slash --

cmd_slash() {
  local sub="${1:-check}"
  case "$sub" in
    note)  shift; printf 'mode\tnote\n\n'; cmd_note "$@" ;;
    notes) shift; printf 'mode\tnotes\n\n'; cmd_notes ;;
    check|"") printf 'mode\tcheck\n\n'; cmd_check ;;
    -h|--help) usage ;;
    *) printf 'mode\tnote\n\n'; cmd_note "$@" ;;
  esac
}

case "${1:-}" in
  ""|-h|--help) usage ;;
  check)  shift; cmd_check ;;
  note)   shift; cmd_note "$@" ;;
  notes)  shift; cmd_notes ;;
  slash)  shift; cmd_slash "$@" ;;
  *) usage; echo "unknown command '$1'" >&2; exit 1 ;;
esac
