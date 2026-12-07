#!/usr/bin/env bash
#
# sync.sh - merge one base branch into another, without a task.
#
# A sync (main -> dev, feature/m5.4 -> release/m5.3) belongs to no feature: no
# PRD, no plan, no tests of its own. So it gets no task, no state file and no
# tasks/ directory. It works in a throwaway worktree under tmp/sync/, opens one
# PR per repo through /sync, and leaves one line in release/syncs.md.
#
# Usage:
#   sync.sh start <from> <into> <repos> [--no-fetch] [--dry-run]
#                         worktree tmp/sync/<repo>_<from>-into-<into>/ on
#                         <prefix>/sync-<from>-into-<into>, from origin/<into>,
#                         then git merge --no-ff origin/<from>. A conflict stops
#                         there, for a session to resolve.
#   sync.sh where <from> <into> <repo>   the worktree's path
#   sync.sh list                         open syncs, one block per worktree
#   sync.sh finish <from> <into> [repos] [--pr <n>] [--force]
#                         remove the worktrees and their local branches (the
#                         pushed branch stays on the remote for its PR), and
#                         record each in release/syncs.md. Refuses while a merge
#                         is stopped, the worktree is dirty, or the merge reached
#                         no remote - unless --force, which discards it unrecorded.
#   sync.sh slash <args...>              dispatcher for the /sync command
#
#   <from> and <into> are branch names on origin, with or without `origin/`.
#   Repos named in REFERENCE_REPOS (.env) are read-only and refused.
#
# Examples:
#   sync.sh start feature/m5.4 release/m5.3 api,web
#   sync.sh finish feature/m5.4 release/m5.3 api --pr 812

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
REPOS_DIR="$ROOT/repos"
SYNC_DIR="$ROOT/tmp/sync"
SYNC_LOG="$ROOT/release/syncs.md"

. "$SCRIPT_DIR/config.sh"
cfg_resolve_renamed TASK_BRANCH_PREFIX SPACE_BRANCH_PREFIX ccs
cfg_resolve REFERENCE_REPOS ""
ENV_GLOBS=(".env" ".env.local" ".env.development" ".env.*.local")

if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""
fi
info() { printf '%s\n' "$*"; }
step() { printf '%s==>%s %s\n' "$C_BLUE$C_BOLD" "$C_RESET" "$*"; }
ok()   { printf '  %s+%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
skip() { printf '  %s=%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
warn() { printf '  %s!%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
fail() { printf '  %sx%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
dim()  { printf '    %s%s%s\n' "$C_DIM" "$*" "$C_RESET"; }
die()  { printf '%serror:%s %s\n' "$C_RED$C_BOLD" "$C_RESET" "$*" >&2; exit 1; }
usage() { sed -n '3,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
rel() { printf '%s\n' "${1#"$ROOT"/}"; }

# ----------------------------------------------------------------- names --

# feature/m5.4 or origin/feature/m5.4 -> feature/m5.4
branch_of() { local b="${1#origin/}"; printf '%s\n' "${b#refs/heads/}"; }
slug_of()   { local b; b="$(branch_of "$1")"; printf '%s\n' "${b//\//-}"; }
sync_name() { printf '%s-into-%s\n' "$(slug_of "$1")" "$(slug_of "$2")"; }
sync_dir()  { printf '%s/%s_%s\n' "$SYNC_DIR" "$3" "$(sync_name "$1" "$2")"; }
sync_branch() { printf '%s/sync-%s\n' "$TASK_BRANCH_PREFIX" "$(sync_name "$1" "$2")"; }

is_reference_repo() {
  case ",${REFERENCE_REPOS//[[:space:]]/}," in *",$1,"*) return 0 ;; esac
  return 1
}

# comma list -> checkouts under repos/, one per line. Exact aliases only: a
# sync names its repos on purpose, there is no default set.
parse_repos() {
  local csv="$1" r parts=() out=""
  [ -n "$csv" ] || die "name the repos to sync - there is no default set"
  IFS=',' read -r -a parts <<<"$csv"
  for r in "${parts[@]}"; do
    r="${r//[[:space:]]/}"
    [ -n "$r" ] || continue
    [ -e "$REPOS_DIR/$r/.git" ] || die "unknown repo '$r' - task.sh repos lists them"
    is_reference_repo "$r" && die "'$r' is reference-only (REFERENCE_REPOS in .env) - nothing writes to it"
    case " $out " in *" $r "*) continue ;; esac
    out="$out $r"
  done
  [ -n "$out" ] || die "name the repos to sync - there is no default set"
  printf '%s\n' $out
}

merging() { git -C "$1" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; }

# ----------------------------------------------------------------- start --

start_repo() {
  local from="$1" into="$2" repo="$3" do_fetch="$4" dry="$5"
  local dir="$REPOS_DIR/$repo" wt branch f n=0 behind
  wt="$(sync_dir "$from" "$into" "$repo")"
  branch="$(sync_branch "$from" "$into")"

  if [ -e "$wt" ]; then
    skip "$repo  already open at $(rel "$wt")"
    return 0
  fi
  if [ "$do_fetch" -eq 1 ]; then
    git -C "$dir" fetch --quiet origin 2>/dev/null || warn "$repo  fetch failed, using local refs"
  fi
  git -C "$dir" rev-parse --verify --quiet "origin/$from^{commit}" >/dev/null \
    || { fail "$repo  origin/$from not found"; return 1; }
  git -C "$dir" rev-parse --verify --quiet "origin/$into^{commit}" >/dev/null \
    || { fail "$repo  origin/$into not found"; return 1; }
  if git -C "$dir" show-ref --verify --quiet "refs/heads/$branch"; then
    fail "$repo  branch $branch already exists - an earlier sync was not finished; sync.sh list"
    return 1
  fi
  behind="$(git -C "$dir" rev-list --count "origin/$into..origin/$from")"
  if [ "$behind" -eq 0 ]; then
    skip "$repo  origin/$into already has everything in origin/$from - nothing to sync"
    return 0
  fi
  if [ "$dry" -eq 1 ]; then
    ok "$repo  git -C repos/$repo worktree add $(rel "$wt") -b $branch origin/$into"
    dim "$repo  then git merge --no-ff origin/$from ($behind commit(s))"
    return 0
  fi

  mkdir -p "$SYNC_DIR"
  if ! git -C "$dir" worktree add --no-track "$wt" -b "$branch" "origin/$into" >/dev/null 2>&1; then
    fail "$repo  worktree add failed"
    git -C "$dir" worktree add --no-track "$wt" -b "$branch" "origin/$into" 2>&1 | sed 's/^/      /' >&2 || true
    return 1
  fi
  for f in "${ENV_GLOBS[@]}"; do
    for f in "$dir"/$f; do [ -f "$f" ] && cp -p "$f" "$wt/" && n=$((n + 1)); done
  done
  ok "$repo  ${C_DIM}$(rel "$wt") on $branch from origin/$into${C_RESET}"
  [ "$n" -gt 0 ] && dim "copied $n env file(s)"

  if git -C "$wt" merge --no-ff --no-edit -m "Merge $from into $into" "origin/$from" >/dev/null 2>&1; then
    ok "$repo  merged $behind commit(s) from origin/$from"
    return 0
  fi
  printf 'conflict\t%s\t%s\n' "$repo" "$(rel "$wt")"
  fail "$repo  merge conflict - resolve it in $(rel "$wt"), then git commit there"
  git -C "$wt" diff --name-only --diff-filter=U 2>/dev/null | sed 's/^/      U /' >&2 || true
  return 1
}

cmd_start() {
  local from="" into="" csv="" do_fetch=1 dry=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-fetch) do_fetch=0; shift ;;
      --dry-run)  dry=1; shift ;;
      -h|--help)  usage; return 0 ;;
      -*) die "unknown flag '$1'" ;;
      *)
        if   [ -z "$from" ]; then from="$(branch_of "$1")"
        elif [ -z "$into" ]; then into="$(branch_of "$1")"
        elif [ -z "$csv" ];  then csv="$1"
        else die "unexpected argument '$1'"
        fi
        shift ;;
    esac
  done
  [ -n "$from" ] && [ -n "$into" ] || { usage; die "missing <from> <into>"; }
  [ "$from" != "$into" ] || die "<from> and <into> are the same branch"
  local repos repo failed=0 made=0
  repos="$(parse_repos "$csv")"

  step "sync ${C_BOLD}origin/$from${C_RESET} into ${C_BOLD}origin/$into${C_RESET}  branch ${C_BOLD}$(sync_branch "$from" "$into")${C_RESET}"
  [ "$dry" -eq 1 ] && info "    ${C_YELLOW}dry run - nothing will be written${C_RESET}"
  for repo in $repos; do
    start_repo "$from" "$into" "$repo" "$do_fetch" "$dry" && made=$((made + 1)) || failed=$((failed + 1))
  done
  info ""
  if [ "$failed" -gt 0 ]; then
    info "${C_RED}$failed repo(s) need attention${C_RESET}, $made ready"
    return 1
  fi
  [ "$dry" -eq 1 ] && return 0
  info "${C_GREEN}ready${C_RESET}"
}

# ----------------------------------------------------------- where, list --

cmd_where() {
  [ $# -eq 3 ] || die "usage: sync.sh where <from> <into> <repo>"
  local wt; wt="$(sync_dir "$(branch_of "$1")" "$(branch_of "$2")" "$3")"
  [ -e "$wt/.git" ] || die "no open sync of $1 into $2 for $3 - sync.sh list shows what is open"
  printf '%s\n' "$wt"
}

# One block per open sync worktree: the facts /sync needs to push and open a PR.
cmd_list() {
  local d name repo branch upstream state found=0
  for d in "$SYNC_DIR"/*/; do
    [ -e "$d/.git" ] || continue
    found=1
    name="$(basename "$d")"; repo="${name%%_*}"
    branch="$(git -C "$d" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
    if merging "$d"; then state=conflict
    elif [ -n "$(git -C "$d" status --porcelain 2>/dev/null)" ]; then state=dirty
    else state=clean
    fi
    upstream="$(git -C "$d" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || echo none)"
    printf 'sync\t%s\nrepo\t%s\nworkdir\t%s\nbranch\t%s\nstate\t%s\nupstream\t%s\nunpushed\t%s\n\n' \
      "${name#*_}" "$repo" "$(rel "${d%/}")" "$branch" "$state" "$upstream" \
      "$(git -C "$d" rev-list --count HEAD --not --remotes 2>/dev/null || echo 0)"
  done
  [ "$found" -eq 1 ] || info "no open syncs"
}

# ---------------------------------------------------------------- finish --

cmd_finish() {
  local from="" into="" csv="" pr="" force=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --pr)            pr="${2:-}"; shift 2 ;;
      --pr=*)          pr="${1#*=}"; shift ;;
      --force|-f)      force=1; shift ;;
      -h|--help)       usage; return 0 ;;
      -*) die "unknown flag '$1'" ;;
      *)
        if   [ -z "$from" ]; then from="$(branch_of "$1")"
        elif [ -z "$into" ]; then into="$(branch_of "$1")"
        elif [ -z "$csv" ];  then csv="$1"
        else die "unexpected argument '$1'"
        fi
        shift ;;
    esac
  done
  [ -n "$from" ] && [ -n "$into" ] || { usage; die "missing <from> <into>"; }

  local repos="" repo wt d blocked=0 unpushed
  if [ -n "$csv" ]; then
    repos="$(parse_repos "$csv")"
  else
    for d in "$SYNC_DIR"/*_"$(sync_name "$from" "$into")"/; do
      [ -e "$d/.git" ] && repos="$repos $(basename "$d" | sed 's/_.*//')"
    done
  fi
  [ -n "${repos// /}" ] || die "no open sync of $from into $into - sync.sh list shows what is open"

  step "finishing sync ${C_BOLD}$from${C_RESET} into ${C_BOLD}$into${C_RESET}"
  # Check every worktree before removing any.
  if [ "$force" -eq 0 ]; then
    for repo in $repos; do
      wt="$(sync_dir "$from" "$into" "$repo")"
      [ -e "$wt/.git" ] || continue
      if merging "$wt"; then fail "$repo  a merge is stopped half way"; blocked=$((blocked + 1))
      elif [ -n "$(git -C "$wt" status --porcelain 2>/dev/null)" ]; then fail "$repo  has uncommitted changes"; blocked=$((blocked + 1))
      fi
      # The local branch goes with the worktree: only what reached the remote survives.
      unpushed="$(git -C "$wt" rev-list --count HEAD --not --remotes 2>/dev/null || echo 0)"
      [ "$unpushed" -gt 0 ] && { fail "$repo  $unpushed commit(s) not pushed to any remote"; blocked=$((blocked + 1)); }
    done
    if [ "$blocked" -gt 0 ]; then
      info ""
      info "nothing changed. Finish the merge and push, or re-run with --force to discard it."
      return 1
    fi
  fi

  local branch head line pushed
  mkdir -p "$(dirname "$SYNC_LOG")"
  [ -f "$SYNC_LOG" ] || printf '# Syncs\n\nOne line per branch-to-branch merge, written by `sync.sh finish`.\n\n' >"$SYNC_LOG"
  for repo in $repos; do
    wt="$(sync_dir "$from" "$into" "$repo")"
    [ -e "$wt/.git" ] || { skip "$repo  no worktree"; continue; }
    branch="$(git -C "$wt" rev-parse --abbrev-ref HEAD)"
    head="$(git -C "$wt" rev-parse --short HEAD)"
    # Recorded only when the merge was committed and reached the remote. A
    # stopped merge leaves HEAD on origin/<into>, which counts as pushed, so
    # what is checked is the merge commit itself.
    pushed=1
    if ! merging "$wt" && git -C "$wt" rev-parse -q --verify 'HEAD^2' >/dev/null 2>&1; then
      pushed="$(git -C "$wt" rev-list --count HEAD --not --remotes 2>/dev/null || echo 1)"
    fi
    [ "$force" -eq 1 ] && merging "$wt" && git -C "$wt" merge --abort >/dev/null 2>&1
    if ! git -C "$REPOS_DIR/$repo" worktree remove $([ "$force" -eq 1 ] && echo --force) "$wt" >/dev/null 2>&1; then
      fail "$repo  worktree remove failed"
      continue
    fi
    ok "$repo  worktree removed"
    # A forced finish of a merge that never reached the remote is discarded,
    # not recorded: release/syncs.md lists only merges a PR can point at.
    if [ "$pushed" -eq 0 ]; then
      line="- $(date '+%Y-%m-%d') · $repo · $from -> $into · ${pr:+PR #$pr · }$branch @ $head"
      printf '%s\n' "$line" >>"$SYNC_LOG"
      dim "$repo  recorded in $(rel "$SYNC_LOG")"
    else
      warn "$repo  discarded - no pushed merge, not recorded"
    fi
    git -C "$REPOS_DIR/$repo" branch -D "$branch" >/dev/null 2>&1 \
      && dim "$repo  deleted branch $branch (local only)" \
      || warn "$repo  could not delete branch $branch"
  done
  rmdir "$SYNC_DIR" 2>/dev/null || true
}

# ----------------------------------------------------------------- slash --

# /sync expands this eagerly, so it never finishes anything: `finish` prints
# the facts and the command decides.
cmd_slash() {
  local sub="${1:-list}"
  [ $# -gt 0 ] && shift
  case "$sub" in
    start)  printf 'mode\tstart\n\n'; cmd_start "$@" ;;
    finish) printf 'mode\tfinish\n\n'; cmd_list ;;
    list|ls) printf 'mode\tlist\n\n'; cmd_list ;;
    -h|--help) usage ;;
    *)
      # /sync <from> <into> <repos> is the common form: start.
      if [ $# -ge 1 ]; then printf 'mode\tstart\n\n'; cmd_start "$sub" "$@"
      else printf 'mode\terror\n\n'; die "usage: /sync <from> <into> <repos> | list | finish <from> <into>"
      fi ;;
  esac
}

case "${1:-}" in
  ""|-h|--help) usage ;;
  start)  shift; cmd_start "$@" ;;
  where)  shift; cmd_where "$@" ;;
  list|ls) shift; cmd_list ;;
  finish) shift; cmd_finish "$@" ;;
  slash)  shift; cmd_slash "$@" ;;
  *) usage; die "unknown command '$1' - use start, where, list, or finish" ;;
esac
