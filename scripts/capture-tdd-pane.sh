#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  capture-tdd-pane.sh [options] [boss|red|green|refactor|test]

Options:
  -s, --session NAME   tmux session name (default: tdd-agents)
  -w, --window NAME    tmux window name/index (default: agents)
  -S, --start LINE     capture start line, passed to tmux capture-pane (default: -200)
  -h, --help           show this help

If no pane is provided, captures the test pane.
USAGE
}

session="${TDD_TMUX_SESSION:-${CODEX_TMUX_SESSION:-tdd-agents}}"
window="${TDD_TMUX_WINDOW:-${CODEX_TMUX_WINDOW:-agents}}"
start_line="-200"
target_name="test"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -s|--session)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      session="$2"
      shift 2
      ;;
    -w|--window)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      window="$2"
      shift 2
      ;;
    -S|--start)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      start_line="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      target_name="$1"
      shift
      ;;
  esac
done

case "$target_name" in
  boss|red|green|refactor|test) ;;
  *)
    echo "unknown pane: $target_name" >&2
    echo "expected one of: boss, red, green, refactor, test" >&2
    exit 2
    ;;
esac

tmux has-session -t "$session" 2>/dev/null || {
  echo "tmux session not found: $session" >&2
  exit 1
}

pane_id_for_role() {
  local role="$1"
  local pane_id panes

  if panes="$(tmux list-panes -t "$session:$window" -F '#{pane_id}	#{@tdd_role}	#{@codex_tdd_role}	#{pane_title}' 2>/dev/null)"; then
    pane_id="$(printf '%s\n' "$panes" | pane_id_from_list "$role")" && {
      printf '%s\n' "$pane_id"
      return 0
    }
  fi

  panes="$(tmux list-panes -s -t "$session" -F '#{pane_id}	#{@tdd_role}	#{@codex_tdd_role}	#{pane_title}' 2>/dev/null)" || return 1
  pane_id="$(printf '%s\n' "$panes" | pane_id_from_list "$role")" && {
    printf '%s\n' "$pane_id"
    return 0
  }

  return 1
}

pane_id_from_list() {
  local role="$1"

  awk -F '\t' -v role="$role" '
    $2 == role || $3 == role { print $1; found = 1; exit }
    $4 == role { fallback = $1 }
    END {
      if (!found && fallback != "") {
        print fallback
        found = 1
      }
      exit !found
    }'
}

pane_id="$(pane_id_for_role "$target_name")" || {
  echo "pane role not found in $session:$window: $target_name" >&2
  exit 1
}

tmux capture-pane -pt "$pane_id" -S "$start_line"
