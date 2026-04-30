#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  send-tdd-pane.sh [options] <boss|red|green|refactor|test|all> [message...]

Options:
  -s, --session NAME   tmux session name (default: tdd-agents)
  -w, --window NAME    tmux window name/index (default: agents)
      --enter          press the submit key after sending text/keys
      --no-enter       do not press the submit key after sending text/keys
      --key KEY        send a tmux key name, e.g. Enter, C-c, Up
      --submit-key KEY final submit key used by --enter/auto (default: Enter)
      --no-focus       do not activate a target pane in focus layout
  -h, --help           show this help

Options may be placed before or after the pane name, before the message.
The "all" target sends to agent panes only: boss, red, green, and refactor.
By default, the submit key is pressed after text messages, but not after --key-only sends.
If no message is provided and --key is not used, the message is read from stdin.

Environment:
  TDD_TMUX_SUBMIT_DELAY seconds to wait before the final submit key (default: 0.05)

  CODEX_TMUX_SUBMIT_DELAY is also accepted as a fallback.
USAGE
}

session="${TDD_TMUX_SESSION:-${CODEX_TMUX_SESSION:-tdd-agents}}"
window="${TDD_TMUX_WINDOW:-${CODEX_TMUX_WINDOW:-agents}}"
press_enter=auto
submit_key=Enter
submit_delay="${TDD_TMUX_SUBMIT_DELAY:-${CODEX_TMUX_SUBMIT_DELAY:-0.05}}"
focus_after=1
keys=()
target_name=""
message_parts=()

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
    --enter)
      press_enter=1
      shift
      ;;
    --no-enter)
      press_enter=0
      shift
      ;;
    --key)
      [[ $# -ge 2 ]] || { echo "missing value for --key" >&2; exit 2; }
      keys+=("$2")
      shift 2
      ;;
    --submit-key)
      [[ $# -ge 2 ]] || { echo "missing value for --submit-key" >&2; exit 2; }
      submit_key="$2"
      shift 2
      ;;
    --no-focus)
      focus_after=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      if [[ -z "$target_name" ]]; then
        [[ $# -ge 1 ]] || { usage >&2; exit 2; }
        target_name="$1"
        shift
      fi
      message_parts+=("$@")
      break
      ;;
    -*)
      if [[ -z "$target_name" ]]; then
        echo "unknown option: $1" >&2
        usage >&2
        exit 2
      fi
      message_parts+=("$@")
      break
      ;;
    *)
      if [[ -z "$target_name" ]]; then
        target_name="$1"
        shift
        continue
      fi
      message_parts+=("$@")
      break
      ;;
  esac
done

[[ -n "$target_name" ]] || { usage >&2; exit 2; }

case "$target_name" in
  boss|red|green|refactor|test|all) ;;
  *)
    echo "unknown pane: $target_name" >&2
    echo "expected one of: boss, red, green, refactor, test, all" >&2
    exit 2
    ;;
esac

message=""
if [[ ${#message_parts[@]} -gt 0 ]]; then
  message="${message_parts[*]}"
elif [[ ${#keys[@]} -eq 0 && ! -t 0 ]]; then
  message="$(cat)"
fi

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

session_option() {
  local option="$1"
  local value

  value="$(tmux show-options -qv -t "$session" "$option" 2>/dev/null || true)"
  if [[ -z "$value" && "$option" == @tdd_* ]]; then
    value="$(tmux show-options -qv -t "$session" "@codex_tdd_${option#@tdd_}" 2>/dev/null || true)"
  fi
  printf '%s' "$value"
}

main_worker_pane_id() {
  local main_window_id="$1"
  tmux list-panes -t "$main_window_id" -F '#{pane_id}	#{@tdd_role}	#{@codex_tdd_role}	#{pane_title}' |
    awk -F '\t' '
      $2 ~ /^(red|green|refactor)$/ || $3 ~ /^(red|green|refactor)$/ { print $1; found = 1; exit }
      $4 ~ /^(red|green|refactor)$/ { fallback = $1 }
      END {
        if (!found && fallback != "") {
          print fallback
          found = 1
        }
        exit !found
      }'
}

focus_role() {
  local role="$1"
  local layout main_window_id target_pane target_window_id current_worker_pane

  layout="$(session_option @tdd_layout)"
  [[ "$layout" == "focus" ]] || return 0

  main_window_id="$(session_option @tdd_main_window_id)"
  [[ -n "$main_window_id" ]] || return 0

  target_pane="$(pane_id_for_role "$role")" || return 1
  target_window_id="$(tmux display-message -p -t "$target_pane" '#{window_id}')"

  case "$role" in
    red|green|refactor)
      if [[ "$target_window_id" != "$main_window_id" ]]; then
        current_worker_pane="$(main_worker_pane_id "$main_window_id")" || {
          echo "focus layout worker pane not found in main window" >&2
          return 1
        }
        tmux swap-pane -s "$target_pane" -t "$current_worker_pane"
      fi
      tmux select-window -t "$main_window_id"
      tmux select-pane -t "$target_pane"
      ;;
    boss|test)
      if [[ "$target_window_id" == "$main_window_id" ]]; then
        tmux select-window -t "$main_window_id"
        tmux select-pane -t "$target_pane"
      fi
      ;;
  esac
}

send_to_pane() {
  local pane_id="$1"

  if [[ ${#keys[@]} -gt 0 ]]; then
    tmux send-keys -t "$pane_id" "${keys[@]}"
  fi

  if [[ -n "$message" ]]; then
    tmux send-keys -t "$pane_id" -l "$message"
  fi

  if [[ "$press_enter" == "1" || ( "$press_enter" == "auto" && -n "$message" ) ]]; then
    sleep "$submit_delay"
    tmux send-keys -t "$pane_id" "$submit_key"
  fi
}

targets=()
if [[ "$target_name" == "all" ]]; then
  targets=(boss red green refactor)
else
  targets=("$target_name")
fi

if [[ "$focus_after" -eq 1 && "$target_name" != "all" ]]; then
  focus_role "$target_name"
fi

for pane_role in "${targets[@]}"; do
  pane_id="$(pane_id_for_role "$pane_role")" || {
    echo "pane role not found in $session:$window: $pane_role" >&2
    exit 1
  }
  send_to_pane "$pane_id"
done
