#!/usr/bin/env bash
#
# epic.sh - the bookkeeping for a /build-epic run: which PRD and milestone is
# next, and what is complete or blocked. The command decides what to build; this
# script only remembers, so a crashed or compacted session resumes exactly where
# the last one stopped.
#
# State is tasks/<date>_<epic>/queue.json, written only by this script. Each
# PRD's own milestones table is kept in step, so the PRD shows progress too.
#
# Usage:
#   epic.sh dir <epic>                    the epic's task directory, absolute
#   epic.sh init <epic> [--force]         read prds/*.md, write queue.json
#   epic.sh check <epic>                  what Gate 1 must show; exit 1 on any ERROR
#   epic.sh approve <epic>                record the Gate 1 yes
#   epic.sh status <epic>                 every PRD and milestone, one line each
#   epic.sh next <epic>                   id<TAB>n<TAB>prd<TAB>milestone<TAB>repos,
#                                         or DONE (all complete) or STUCK (rest blocked)
#   epic.sh mark <epic> <id> <n> <status> [commit | reason]
#   epic.sh repos <epic>                  every repo a milestone names, comma list
#   epic.sh slash <epic> [...]            for /build-epic: a mode line, then status.
#                                         Read-only; extra arguments are ignored.
#     mode new      no tasks/*_<epic>/ directory yet
#     mode init     the directory exists, no queue.json
#     mode gate1    queued, not approved
#     mode resume   approved, work left (next line: what is next, or STUCK)
#     mode done     every milestone complete
#
#   status: pending | in-progress | complete | blocked
#           complete takes the commit(s), blocked takes the reason.
#
# PRDs live in tasks/<date>_<epic>/prds/<id>-<slug>.md, <id> digits (01, 02, ...).
# Each carries a milestones table whose header starts `| # | Milestone |` - the
# /plan-prd shape, with Repos and Status columns - and, optionally, one line
# `Depends on: 03, 07` naming earlier PRDs. Build order is id order.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

die()   { printf 'error: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '3,35p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

command -v jq >/dev/null 2>&1 || die "jq is required (brew install jq)"

# epic_dir <epic> - tasks/<date>_<epic>, found by globbing: the date is not derivable.
epic_dir() {
  local d
  for d in "$ROOT"/tasks/*_"$1"/; do
    [ -d "$d" ] && { printf '%s\n' "${d%/}"; return 0; }
  done
  return 1
}

need_dir()   { epic_dir "$1" || die "no tasks/*_$1/ directory"; }
need_queue() {
  local q
  q="$(need_dir "$1")/queue.json"
  [ -f "$q" ] || die "no queue.json for $1 - run: epic.sh init $1"
  printf '%s\n' "$q"
}

# write_queue <file> - stdin to the queue, atomically.
write_queue() { cat >"$1.tmp" && mv "$1.tmp" "$1"; }

# milestones <prd> - n<TAB>name<TAB>repos<TAB>status per row of the milestones table.
milestones() {
  awk -F'|' '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    !intable && /^\|[ \t]*#[ \t]*\|[ \t]*Milestone/ {
      intable = 1
      for (i = 2; i < NF; i++) col[tolower(trim($i))] = i
      next
    }
    intable && !/^\|/ { exit }
    intable && $0 !~ /[A-Za-z0-9]/ { next }
    intable {
      rp = ("repos" in col)  ? trim($(col["repos"]))  : ""
      st = ("status" in col) ? trim($(col["status"])) : "pending"
      gsub(/`/, "", rp)
      print trim($2) "\t" trim($(col["milestone"])) "\t" rp "\t" tolower(st)
    }
  ' "$1"
}

# sync_prd <prd> <n> <status> - set that row's Status cell in the PRD's table.
sync_prd() {
  local f="$1"
  awk -F'|' -v OFS='|' -v n="$2" -v st="$3" '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    !done && !intable && /^\|[ \t]*#[ \t]*\|[ \t]*Milestone/ {
      intable = 1
      for (i = 2; i < NF; i++) if (tolower(trim($i)) == "status") sc = i
      print; next
    }
    intable && !/^\|/ { intable = 0; done = 1 }
    intable && sc && trim($2) == n { $sc = " " st " "; print; next }
    { print }
  ' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}

cmd_init() {
  local epic="$1" force="${2:-}" dir q items='[]' f base id title deps ms
  dir="$(need_dir "$epic")"
  q="$dir/queue.json"
  if [ -f "$q" ]; then
    [ "$force" = --force ] || die "queue.json exists; --force rebuilds it, and only before Gate 1"
    [ "$(jq -r '.approved' "$q")" = true ] && die "$epic was approved at Gate 1; its queue is not rebuilt after that"
  fi
  for f in "$dir"/prds/*.md; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    id="${base%%-*}"; id="${id%.md}"
    case "$id" in ''|*[!0-9]*) die "prds/$base: the name must start with digits, e.g. 07-password-reset.md" ;; esac
    title="$(sed -n 's/^# //p' "$f" | head -n 1)"
    deps="$({ grep -iE '^[*_ ]*depends on' "$f" || true; } | head -n 1 | sed 's/^[^:]*://' | { grep -oE '[0-9]+' || true; })"
    ms="$(milestones "$f" | jq -R -s '
      split("\n") | map(select(length > 0) | split("\t")
        | {n: .[0], name: .[1], repos: (.[2] // ""),
           status: ((.[3] // "pending") | if IN("pending","in-progress","complete","blocked") then . else "pending" end),
           commit: null, reason: null})')"
    items="$(jq --arg id "$id" --arg prd "prds/$base" --arg title "${title:-$base}" \
      --argjson deps "$(printf '%s\n' $deps | jq -R -s 'split("\n") | map(select(length > 0) | tonumber)')" \
      --argjson ms "$ms" \
      '. + [{id: $id, prd: $prd, title: $title, depends_on: $deps, milestones: $ms}]' <<<"$items")"
  done
  [ "$items" = '[]' ] && die "no PRDs in $dir/prds/"
  jq -n --arg epic "$epic" --arg created "$(date +%F)" --argjson items "$items" \
    '{epic: $epic, created: $created, approved: false, items: ($items | sort_by(.id | tonumber))}' \
    | write_queue "$q"
  printf 'wrote %s  (%s PRDs, %s milestones)\n' "${q#"$ROOT"/}" \
    "$(jq '.items | length' "$q")" "$(jq '[.items[].milestones[]] | length' "$q")"
}

cmd_check() {
  local q out
  q="$(need_queue "$1")"
  out="$(jq -r '
    (.items | map(.id | tonumber)) as $ids
    | ([.items[].id | tonumber] | group_by(.) | map(select(length > 1))[] | "ERROR duplicate PRD id \(.[0])"),
      (.items[] | . as $p
        | (if (.milestones | length) == 0
             then "ERROR \(.id) \(.prd): no milestones table (header must start | # | Milestone |)" else empty end),
          (.depends_on[] | select(. as $d | $ids | index($d) == null)
             | "ERROR \($p.id): depends on \(.), which is not in prds/"),
          (.depends_on[] | select(. >= ($p.id | tonumber))
             | "ERROR \($p.id): depends on \(.), which is not an earlier PRD"),
          (.milestones[] | select(.repos == "" or .repos == "-" or .repos == "—")
             | "WARN  \($p.id) M\(.n): no repos named"),
          (.milestones[] | select(.status == "complete")
             | "WARN  \($p.id) M\(.n): already complete in the PRD - it will be skipped"))
  ' "$q")"
  [ -n "$out" ] && printf '%s\n' "$out"
  if printf '%s\n' "$out" | grep -q '^ERROR'; then return 1; fi
  printf 'ok  %s PRDs, %s milestones, repos: %s\n' \
    "$(jq '.items | length' "$q")" "$(jq '[.items[].milestones[]] | length' "$q")" "$(cmd_repos "$1")"
}

cmd_approve() {
  local q
  q="$(need_queue "$1")"
  jq --arg d "$(date +%F)" '.approved = true | .approved_on = $d' "$q" | write_queue "$q"
  echo "approved $1"
}

cmd_status() {
  local q
  q="$(need_queue "$1")"
  jq -r '
    def done: [.milestones[] | select(.status == "complete")] | length;
    "epic \(.epic)  created \(.created)  \(if .approved then "approved \(.approved_on)" else "NOT approved (Gate 1 pending)" end)",
    "  \([.items[].milestones[] | select(.status == "complete")] | length)/\([.items[].milestones[]] | length) milestones complete, \([.items[].milestones[] | select(.status == "blocked")] | length) blocked",
    (.items[] | "\(.id)  [\(done)/\(.milestones | length)]  \(.title)\(if (.depends_on | length) > 0 then "   (after \(.depends_on | map(tostring) | join(", ")))" else "" end)",
      (.milestones[] | "      M\(.n)  \(.status)\(if .commit then "  " + .commit else "" end)\(if .reason then "  - " + .reason else "" end)   \(.name)"))
  ' "$q"
}

cmd_next() {
  local q
  q="$(need_queue "$1")"
  jq -r '
    . as $q
    | def prd($i): first($q.items[] | select((.id | tonumber) == $i));
      def complete: all(.milestones[]; .status == "complete");
      [ .items[]
        | select(complete | not)
        | select(all(.milestones[]; .status != "blocked"))
        | select(all(.depends_on[]; prd(.) as $p | $p != null and ($p | complete)))
      ] | .[0] as $p
    | if $p == null then (if all($q.items[]; complete) then "DONE" else "STUCK" end)
      else ($p.milestones | map(select(.status != "complete")) | .[0]) as $m
        | "\($p.id)\t\($m.n)\t\($p.prd)\t\($m.name)\t\($m.repos)"
      end
  ' "$q"
}

cmd_mark() {
  local epic="$1" id="$2" n="$3" st="$4" extra="${5:-}" q dir prd
  case "$st" in pending|in-progress|complete|blocked) ;; *) die "status must be pending, in-progress, complete or blocked" ;; esac
  q="$(need_queue "$epic")"
  dir="$(dirname "$q")"
  prd="$(jq -r --arg id "$id" --arg n "$n" '
    first(.items[] | select((.id | tonumber) == ($id | tonumber))
      | select(any(.milestones[]; .n == $n)) | .prd) // empty' "$q")"
  [ -n "$prd" ] || die "no milestone $n in PRD $id"
  jq --arg id "$id" --arg n "$n" --arg st "$st" --arg x "$extra" '
    .items |= map(if (.id | tonumber) == ($id | tonumber)
      then .milestones |= map(if .n == $n
        then .status = $st
          | (if $st == "complete" then .commit = $x | .reason = null
             elif $st == "blocked" then .reason = $x
             else . end)
        else . end)
      else . end)' "$q" | write_queue "$q"
  sync_prd "$dir/$prd" "$n" "$st"
  printf '%s M%s %s\n' "$id" "$n" "$st"
}

cmd_repos() {
  local q
  q="$(need_queue "$1")"
  jq -r '[.items[].milestones[].repos | split(",")[] | gsub("^\\s+|\\s+$"; "")
          | select(. != "" and . != "-" and . != "—")] | unique | join(",")' "$q"
}

cmd_slash() {
  local epic="$1" dir q nx
  case "$epic" in ''|-*|from) echo "mode	usage"; usage; return 0 ;; esac
  if ! dir="$(epic_dir "$epic")"; then
    printf 'mode\tnew\nepic\t%s\n' "$epic"; return 0
  fi
  q="$dir/queue.json"
  printf 'epic\t%s\ndir\t%s\n' "$epic" "${dir#"$ROOT"/}"
  if [ ! -f "$q" ]; then
    printf 'mode\tinit\nprds\t%s\n' "$(find "$dir/prds" -maxdepth 1 -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
    return 0
  fi
  if [ "$(jq -r '.approved' "$q")" != true ]; then
    echo "mode	gate1"
  else
    nx="$(cmd_next "$epic")"
    if [ "$nx" = DONE ]; then echo "mode	done"; else printf 'mode\tresume\nnext\t%s\n' "$nx"; fi
  fi
  cmd_status "$epic"
}

[ $# -ge 1 ] || { usage; exit 1; }
cmd="$1"; shift
case "$cmd" in
  -h|--help|help) usage ;;
  dir)     [ $# -eq 1 ] || die "usage: epic.sh dir <epic>"; need_dir "$1" ;;
  init)    [ $# -ge 1 ] || die "usage: epic.sh init <epic> [--force]"; cmd_init "$@" ;;
  check)   [ $# -eq 1 ] || die "usage: epic.sh check <epic>"; cmd_check "$1" ;;
  approve) [ $# -eq 1 ] || die "usage: epic.sh approve <epic>"; cmd_approve "$1" ;;
  status)  [ $# -eq 1 ] || die "usage: epic.sh status <epic>"; cmd_status "$1" ;;
  next)    [ $# -eq 1 ] || die "usage: epic.sh next <epic>"; cmd_next "$1" ;;
  mark)    [ $# -ge 4 ] || die "usage: epic.sh mark <epic> <id> <n> <status> [commit|reason]"; cmd_mark "$@" ;;
  repos)   [ $# -eq 1 ] || die "usage: epic.sh repos <epic>"; cmd_repos "$1" ;;
  slash)   cmd_slash "${1:-}" ;;
  *)       die "unknown command: $cmd (epic.sh -h)" ;;
esac
