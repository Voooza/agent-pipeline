#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  start-tdd-tmux.sh [options] [workdir]

Options:
  -s, --session NAME             tmux session name (default: tdd-agents)
  -w, --window NAME              tmux window name (default: agents)
      --layout MODE              pane layout: full or focus (default: full)
      --focus-layout             shortcut for --layout focus
      --full-layout              shortcut for --layout full
      --show-test-pane           keep the test execution pane visible (default)
      --hide-test-pane           keep the test execution pane in a background window
      --agent-command COMMAND    command template for all agent roles
      --boss-command COMMAND     command template for the boss role
      --red-command COMMAND      command template for the red role
      --green-command COMMAND    command template for the green role
      --refactor-command COMMAND command template for the refactor role
      --global-config FILE       global config file
      --local-config FILE        dir-local config file
      --no-global-config         skip global config
      --no-local-config          skip dir-local config
      --no-config                skip all config files
      --no-attach                create and seed the session without attaching
      --attach                   attach after creating and seeding the session
      --kill-existing            kill an existing session with the same name first
  -h, --help                     show this help

Command templates:
  If a command template contains {prompt} or {prompt_file}, that token is
  replaced. Otherwise the generated role prompt is appended as the final
  shell-quoted argument.

  Available tokens:
    {prompt}         generated role prompt, shell-quoted
    {prompt_file}    path to a file containing the generated role prompt
    {workdir}        working directory, shell-quoted
    {role}           role name, shell-quoted
    {session}        tmux session name, shell-quoted
    {window}         tmux window name, shell-quoted
    {send_script}    send helper path, shell-quoted
    {capture_script} capture helper path, shell-quoted
    {trust_config}   Codex trust config for {workdir}, shell-quoted

Config files:
  Global:    ${XDG_CONFIG_HOME:-$HOME/.config}/tdd-tmux/config
  Dir-local: <workdir>/.tdd-tmux.conf or <workdir>/.tdd-tmux/config

  Config format is one key=value pair per line. Blank lines and lines starting
  with # are ignored. CLI flags override dir-local config, which overrides
  global config.

  Supported keys:
    session, window, layout, show_test_pane, workdir, attach, kill_existing
    agent_command, boss_command, red_command, green_command, refactor_command

Environment defaults:
  TDD_TMUX_SESSION, TDD_TMUX_WINDOW, TDD_TMUX_LAYOUT,
  TDD_TMUX_SHOW_TEST_PANE, TDD_TMUX_AGENT_COMMAND,
  TDD_TMUX_BOSS_COMMAND, TDD_TMUX_RED_COMMAND,
  TDD_TMUX_GREEN_COMMAND, TDD_TMUX_REFACTOR_COMMAND

  The old CODEX_TMUX_* environment names are also accepted as fallbacks.
USAGE
}

trim() {
  local value="$1"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

strip_surrounding_quotes() {
  local value="$1"
  local first last

  if [[ ${#value} -ge 2 ]]; then
    first="${value:0:1}"
    last="${value: -1}"
    if [[ "$first" == "$last" && ( "$first" == '"' || "$first" == "'" ) ]]; then
      value="${value:1:${#value}-2}"
    fi
  fi

  printf '%s' "$value"
}

default_global_config() {
  if [[ -n "${TDD_TMUX_GLOBAL_CONFIG:-}" ]]; then
    printf '%s' "$TDD_TMUX_GLOBAL_CONFIG"
  elif [[ -n "${XDG_CONFIG_HOME:-}" ]]; then
    printf '%s/tdd-tmux/config' "$XDG_CONFIG_HOME"
  elif [[ -n "${HOME:-}" ]]; then
    printf '%s/.config/tdd-tmux/config' "$HOME"
  fi
  return 0
}

normalize_bool() {
  local name="$1"
  local value="$2"

  case "$value" in
    1|true|TRUE|yes|YES|on|ON)
      printf '1'
      ;;
    0|false|FALSE|no|NO|off|OFF)
      printf '0'
      ;;
    *)
      echo "invalid boolean for $name: $value" >&2
      echo "expected one of: 1/0, true/false, yes/no, on/off" >&2
      exit 2
      ;;
  esac
}

apply_config_value() {
  local key="$1"
  local value="$2"
  local source="$3"

  case "$key" in
    session)
      session="$value"
      ;;
    window)
      window="$value"
      ;;
    layout)
      layout="$value"
      ;;
    show_test_pane|test_pane_visible)
      show_test_pane="$value"
      ;;
    workdir)
      workdir="$value"
      ;;
    attach)
      attach="$value"
      ;;
    kill_existing)
      kill_existing="$value"
      ;;
    agent_command|role_command|default_command|command)
      boss_command="$value"
      red_command="$value"
      green_command="$value"
      refactor_command="$value"
      ;;
    boss_command|boss_cmd)
      boss_command="$value"
      ;;
    red_command|red_cmd)
      red_command="$value"
      ;;
    green_command|green_cmd)
      green_command="$value"
      ;;
    refactor_command|refactor_cmd)
      refactor_command="$value"
      ;;
    *)
      echo "unknown config key in $source: $key" >&2
      exit 2
      ;;
  esac
}

load_config_file() {
  local path="$1"
  local line key value lineno

  [[ -n "$path" && -f "$path" ]] || return 0

  lineno=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    line="$(trim "$line")"
    [[ -z "$line" || "$line" == \#* ]] && continue

    if [[ "$line" != *=* ]]; then
      echo "invalid config line in $path:$lineno: expected key=value" >&2
      exit 2
    fi

    key="$(trim "${line%%=*}")"
    value="$(trim "${line#*=}")"
    value="$(strip_surrounding_quotes "$value")"

    [[ -n "$key" ]] || {
      echo "invalid config line in $path:$lineno: empty key" >&2
      exit 2
    }

    apply_config_value "$key" "$value" "$path:$lineno"
  done < "$path"
}

find_local_config() {
  local base="$1"
  local candidate

  for candidate in "$base/.tdd-tmux.conf" "$base/.tdd-tmux/config"; do
    if [[ -f "$candidate" ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done

  return 0
}

shell_quote() {
  printf '%q' "$1"
}

safe_name() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9_.-' '_'
}

write_prompt_file() {
  local role="$1"
  local prompt="$2"
  local prompt_root prompt_dir prompt_file safe_session

  safe_session="$(safe_name "$session")"
  prompt_root="${TMPDIR:-/tmp}/tdd-tmux-prompts"
  prompt_dir="$prompt_root/$safe_session"
  mkdir -p "$prompt_dir"
  prompt_file="$prompt_dir/$role.prompt"
  umask 077
  printf '%s\n' "$prompt" > "$prompt_file"
  printf '%s' "$prompt_file"
}

role_command_template() {
  case "$1" in
    boss)
      printf '%s' "$boss_command"
      ;;
    red)
      printf '%s' "$red_command"
      ;;
    green)
      printf '%s' "$green_command"
      ;;
    refactor)
      printf '%s' "$refactor_command"
      ;;
  esac
}

render_role_command() {
  local role="$1"
  local prompt="$2"
  local template prompt_file
  local quoted_prompt quoted_prompt_file quoted_workdir quoted_role
  local quoted_session quoted_window quoted_send_script quoted_capture_script quoted_trust_config

  template="$(role_command_template "$role")"
  if [[ "$template" != *"{prompt}"* && "$template" != *"{prompt_file}"* ]]; then
    template="$template {prompt}"
  fi

  prompt_file="$(write_prompt_file "$role" "$prompt")"

  quoted_prompt="$(shell_quote "$prompt")"
  quoted_prompt_file="$(shell_quote "$prompt_file")"
  quoted_workdir="$(shell_quote "$workdir")"
  quoted_role="$(shell_quote "$role")"
  quoted_session="$(shell_quote "$session")"
  quoted_window="$(shell_quote "$window")"
  quoted_send_script="$(shell_quote "$send_script")"
  quoted_capture_script="$(shell_quote "$capture_script")"
  quoted_trust_config="$(shell_quote "projects.\"$workdir\".trust_level=\"trusted\"")"

  template="${template//\{prompt\}/$quoted_prompt}"
  template="${template//\{prompt_file\}/$quoted_prompt_file}"
  template="${template//\{workdir\}/$quoted_workdir}"
  template="${template//\{role\}/$quoted_role}"
  template="${template//\{session\}/$quoted_session}"
  template="${template//\{window\}/$quoted_window}"
  template="${template//\{send_script\}/$quoted_send_script}"
  template="${template//\{capture_script\}/$quoted_capture_script}"
  template="${template//\{trust_config\}/$quoted_trust_config}"

  printf '%s' "$template"
}

default_agent_command='codex --cd {workdir} -c {trust_config} {prompt}'
agent_command="${TDD_TMUX_AGENT_COMMAND:-${CODEX_TMUX_AGENT_COMMAND:-$default_agent_command}}"

session="${TDD_TMUX_SESSION:-${CODEX_TMUX_SESSION:-tdd-agents}}"
window="${TDD_TMUX_WINDOW:-${CODEX_TMUX_WINDOW:-agents}}"
layout="${TDD_TMUX_LAYOUT:-${CODEX_TMUX_LAYOUT:-full}}"
show_test_pane="${TDD_TMUX_SHOW_TEST_PANE:-${CODEX_TMUX_SHOW_TEST_PANE:-1}}"
attach=1
kill_existing=0
workdir="$PWD"

boss_command="${TDD_TMUX_BOSS_COMMAND:-${CODEX_TMUX_BOSS_COMMAND:-$agent_command}}"
red_command="${TDD_TMUX_RED_COMMAND:-${CODEX_TMUX_RED_COMMAND:-$agent_command}}"
green_command="${TDD_TMUX_GREEN_COMMAND:-${CODEX_TMUX_GREEN_COMMAND:-$agent_command}}"
refactor_command="${TDD_TMUX_REFACTOR_COMMAND:-${CODEX_TMUX_REFACTOR_COMMAND:-$agent_command}}"

global_config="$(default_global_config)"
local_config=""
load_global_config=1
load_local_config=1

cli_session_set=0
cli_window_set=0
cli_layout_set=0
cli_show_test_pane_set=0
cli_attach_set=0
cli_kill_existing_set=0
cli_workdir_set=0
cli_agent_command_set=0
cli_boss_command_set=0
cli_red_command_set=0
cli_green_command_set=0
cli_refactor_command_set=0

cli_session=""
cli_window=""
cli_layout=""
cli_show_test_pane=""
cli_attach=""
cli_kill_existing=""
cli_workdir=""
cli_agent_command=""
cli_boss_command=""
cli_red_command=""
cli_green_command=""
cli_refactor_command=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -s|--session)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_session="$2"
      cli_session_set=1
      shift 2
      ;;
    -w|--window)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_window="$2"
      cli_window_set=1
      shift 2
      ;;
    --layout)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_layout="$2"
      cli_layout_set=1
      shift 2
      ;;
    --focus-layout)
      cli_layout=focus
      cli_layout_set=1
      shift
      ;;
    --full-layout)
      cli_layout=full
      cli_layout_set=1
      shift
      ;;
    --show-test-pane)
      cli_show_test_pane=1
      cli_show_test_pane_set=1
      shift
      ;;
    --hide-test-pane)
      cli_show_test_pane=0
      cli_show_test_pane_set=1
      shift
      ;;
    --agent-command|--agent-cmd|--role-command|--default-command)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_agent_command="$2"
      cli_agent_command_set=1
      shift 2
      ;;
    --boss-command|--boss-cmd)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_boss_command="$2"
      cli_boss_command_set=1
      shift 2
      ;;
    --red-command|--red-cmd)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_red_command="$2"
      cli_red_command_set=1
      shift 2
      ;;
    --green-command|--green-cmd)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_green_command="$2"
      cli_green_command_set=1
      shift 2
      ;;
    --refactor-command|--refactor-cmd)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      cli_refactor_command="$2"
      cli_refactor_command_set=1
      shift 2
      ;;
    --global-config|--config)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      global_config="$2"
      load_global_config=1
      shift 2
      ;;
    --local-config)
      [[ $# -ge 2 ]] || { echo "missing value for $1" >&2; exit 2; }
      local_config="$2"
      load_local_config=1
      shift 2
      ;;
    --no-global-config)
      load_global_config=0
      shift
      ;;
    --no-local-config)
      load_local_config=0
      shift
      ;;
    --no-config)
      load_global_config=0
      load_local_config=0
      shift
      ;;
    --no-attach)
      cli_attach=0
      cli_attach_set=1
      shift
      ;;
    --attach)
      cli_attach=1
      cli_attach_set=1
      shift
      ;;
    --kill-existing)
      cli_kill_existing=1
      cli_kill_existing_set=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      [[ $# -le 1 ]] || { echo "too many positional arguments" >&2; usage >&2; exit 2; }
      if [[ $# -eq 1 ]]; then
        cli_workdir="$1"
        cli_workdir_set=1
      fi
      break
      ;;
    -*)
      echo "unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      cli_workdir="$1"
      cli_workdir_set=1
      shift
      ;;
  esac
done

if [[ "$load_global_config" -eq 1 ]]; then
  load_config_file "$global_config"
fi

config_workdir="$workdir"
if [[ "$cli_workdir_set" -eq 1 ]]; then
  config_workdir="$cli_workdir"
fi

if [[ "$load_local_config" -eq 1 ]]; then
  if [[ -n "$local_config" ]]; then
    load_config_file "$local_config"
  elif [[ -d "$config_workdir" ]]; then
    local_config="$(find_local_config "$(cd -- "$config_workdir" && pwd)")"
    load_config_file "$local_config"
  fi
fi

if [[ "$cli_session_set" -eq 1 ]]; then session="$cli_session"; fi
if [[ "$cli_window_set" -eq 1 ]]; then window="$cli_window"; fi
if [[ "$cli_layout_set" -eq 1 ]]; then layout="$cli_layout"; fi
if [[ "$cli_show_test_pane_set" -eq 1 ]]; then show_test_pane="$cli_show_test_pane"; fi
if [[ "$cli_attach_set" -eq 1 ]]; then attach="$cli_attach"; fi
if [[ "$cli_kill_existing_set" -eq 1 ]]; then kill_existing="$cli_kill_existing"; fi
if [[ "$cli_workdir_set" -eq 1 ]]; then workdir="$cli_workdir"; fi
if [[ "$cli_agent_command_set" -eq 1 ]]; then
  boss_command="$cli_agent_command"
  red_command="$cli_agent_command"
  green_command="$cli_agent_command"
  refactor_command="$cli_agent_command"
fi
if [[ "$cli_boss_command_set" -eq 1 ]]; then boss_command="$cli_boss_command"; fi
if [[ "$cli_red_command_set" -eq 1 ]]; then red_command="$cli_red_command"; fi
if [[ "$cli_green_command_set" -eq 1 ]]; then green_command="$cli_green_command"; fi
if [[ "$cli_refactor_command_set" -eq 1 ]]; then refactor_command="$cli_refactor_command"; fi

case "$layout" in
  full|focus) ;;
  *)
    echo "unknown layout: $layout" >&2
    echo "expected one of: full, focus" >&2
    exit 2
    ;;
esac

show_test_pane="$(normalize_bool show_test_pane "$show_test_pane")"
attach="$(normalize_bool attach "$attach")"
kill_existing="$(normalize_bool kill_existing "$kill_existing")"

for role in boss red green refactor; do
  if [[ -z "$(role_command_template "$role")" ]]; then
    echo "empty command template for role: $role" >&2
    exit 2
  fi
done

command -v tmux >/dev/null 2>&1 || { echo "tmux is required but was not found" >&2; exit 1; }
[[ -d "$workdir" ]] || { echo "workdir does not exist: $workdir" >&2; exit 1; }
workdir="$(cd -- "$workdir" && pwd)"

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
send_script="$script_dir/send-tdd-pane.sh"
capture_script="$script_dir/capture-tdd-pane.sh"

[[ -x "$send_script" ]] || { echo "helper is not executable: $send_script" >&2; exit 1; }
[[ -x "$capture_script" ]] || { echo "helper is not executable: $capture_script" >&2; exit 1; }

if tmux has-session -t "$session" 2>/dev/null; then
  if [[ "$kill_existing" -eq 1 ]]; then
    tmux kill-session -t "$session"
  else
    echo "tmux session already exists: $session" >&2
    echo "Attach with: tmux attach -t $session" >&2
    echo "Or recreate with: $0 --kill-existing" >&2
    exit 1
  fi
fi

tmux new-session -d -s "$session" -n "$window" -c "$workdir"
main_window_id="$(tmux display-message -p -t "$session:$window" '#{window_id}')"

boss_pane="$(tmux display-message -p -t "$session:$window" '#{pane_id}')"

new_role_window() {
  local role="$1"
  tmux new-window -d -t "$session:" -n "$window-$role" -c "$workdir" -P -F '#{pane_id}'
}

if [[ "$layout" == "full" ]]; then
  if [[ "$show_test_pane" -eq 1 ]]; then
    # Four agent panes on top, one shared test runner pane on the bottom.
    test_pane="$(tmux split-window -v -p 25 -t "$boss_pane" -c "$workdir" -P -F '#{pane_id}')"
  else
    test_pane="$(new_role_window test)"
  fi

  red_pane="$(tmux split-window -h -p 75 -t "$boss_pane" -c "$workdir" -P -F '#{pane_id}')"
  green_pane="$(tmux split-window -h -p 66 -t "$red_pane" -c "$workdir" -P -F '#{pane_id}')"
  refactor_pane="$(tmux split-window -h -p 50 -t "$green_pane" -c "$workdir" -P -F '#{pane_id}')"
else
  # Boss and the active TDD role stay in the main window. Other roles keep
  # running in background windows and are swapped into view by send-tdd-pane.
  if [[ "$show_test_pane" -eq 1 ]]; then
    test_pane="$(tmux split-window -v -p 25 -t "$boss_pane" -c "$workdir" -P -F '#{pane_id}')"
  else
    test_pane="$(new_role_window test)"
  fi

  red_pane="$(tmux split-window -h -p 50 -t "$boss_pane" -c "$workdir" -P -F '#{pane_id}')"
  green_pane="$(new_role_window green)"
  refactor_pane="$(new_role_window refactor)"
fi

tmux set-option -t "$session" @tdd_layout "$layout" >/dev/null
tmux set-option -t "$session" @tdd_main_window_id "$main_window_id" >/dev/null
tmux set-option -t "$session" @tdd_show_test_pane "$show_test_pane" >/dev/null
tmux set-option -t "$session" @codex_tdd_layout "$layout" >/dev/null
tmux set-option -t "$session" @codex_tdd_main_window_id "$main_window_id" >/dev/null
tmux set-option -t "$session" @codex_tdd_show_test_pane "$show_test_pane" >/dev/null

tmux set-window-option -t "$main_window_id" pane-border-status top >/dev/null
tmux set-window-option -t "$main_window_id" pane-border-format ' #{pane_index}: #{@tdd_role} ' >/dev/null

set_pane_role() {
  local pane_id="$1"
  local role="$2"

  tmux select-pane -t "$pane_id" -T "$role"
  tmux set-option -p -t "$pane_id" @tdd_role "$role" >/dev/null
  tmux set-option -p -t "$pane_id" @codex_tdd_role "$role" >/dev/null
}

configure_role_window() {
  local pane_id="$1"
  local window_id

  window_id="$(tmux display-message -p -t "$pane_id" '#{window_id}')"
  tmux set-window-option -t "$window_id" pane-border-status top >/dev/null
  tmux set-window-option -t "$window_id" pane-border-format ' #{pane_index}: #{@tdd_role} ' >/dev/null
}

set_pane_role "$boss_pane" boss
set_pane_role "$red_pane" red
set_pane_role "$green_pane" green
set_pane_role "$refactor_pane" refactor
set_pane_role "$test_pane" test

configure_role_window "$boss_pane"
configure_role_window "$red_pane"
configure_role_window "$green_pane"
configure_role_window "$refactor_pane"
configure_role_window "$test_pane"

tmux select-window -t "$main_window_id"

if [[ "$show_test_pane" -eq 1 ]]; then
  test_pane_note="The test pane is visible in the main layout."
else
  test_pane_note="The test pane is kept in a background tmux window; use the capture helper to inspect it."
fi

test_pane_instructions="All test commands must run in the shared test pane, never inside an agent pane. Use $send_script --session $session test 'clear; test-command-here' to run tests and $capture_script --session $session test to inspect the output. $test_pane_note"

boss_prompt="$(cat <<PROMPT
You are boss. The user talks to you, but you do not run the whole TDD cycle as one batch.

Coordinate a micro-TDD baton loop across red, green, and refactor:
1. Send the request and acceptance criteria to red.
2. Red adds exactly one failing test or one small failing test case, then hands directly to green.
3. Green implements exactly enough to pass that one new test, then hands directly to refactor.
4. Refactor cleans the touched code while keeping tests green, then hands directly back to red.
5. Red repeats with the next single failing test. Only when red has no more useful tests to add does red report final completion to you.

$test_pane_instructions

Use $send_script --session $session red 'message', $send_script --session $session green 'message', and $send_script --session $session refactor 'message' when you need to intervene. Do not ask red to write all tests at once. Do not ask green to implement the whole feature at once. Monitor progress periodically: every minute or two, send short STATUS? pings to the active role or all roles if there has been no visible progress. If someone is stuck, clarify the smallest next action and restart the baton at the correct role. When red reports NO_MORE_TESTS, collect final verification from the test pane, inspect git status, and commit the completed work before summarizing for the user. Include only changes made for the current request in the commit; if unrelated changes are present, leave them uncommitted and mention them.
PROMPT
)"
red_prompt="$(cat <<PROMPT
You are red in a micro-TDD baton loop.

Your job is to add exactly one failing test or one small failing test case at a time. Do not write the full suite in one turn. Do not implement production behavior. $test_pane_instructions After each new failing test, run the narrow relevant test command in the test pane, confirm it fails for the intended reason, and hand directly to green with:

$send_script --session $session green 'RED HANDOFF: one failing test added. Files: ... Command: ... Failure: ... Make only this test pass, then hand to refactor.'

After refactor hands back to you, add the next single failing test. When there are no more useful tests for the requested behavior, do not hand to green. Report completion to boss with:

$send_script --session $session boss 'RED DONE: NO_MORE_TESTS. Summary: ... Final verification needed: ...'
PROMPT
)"
green_prompt="$(cat <<PROMPT
You are green in a micro-TDD baton loop.

Wait for RED HANDOFF messages. Your job is to make exactly the one newly failing test pass with the smallest correct production change. Do not implement ahead of the red test. Do not do broad cleanup. $test_pane_instructions When the targeted test is green, hand directly to refactor with:

$send_script --session $session refactor 'GREEN HANDOFF: targeted test passes. Files: ... Command: ... Result: ... Refactor only touched code if useful, keep tests green, then hand back to red.'

If the test is unclear or failing for the wrong reason, report that to boss and red instead of guessing.
PROMPT
)"
refactor_prompt="$(cat <<PROMPT
You are refactor in a micro-TDD baton loop.

Wait for GREEN HANDOFF messages. Your job is to improve only the code touched in the just-completed micro-cycle while preserving behavior. Keep the cleanup small: names, duplication, structure, local clarity. $test_pane_instructions Rerun the relevant tests in the test pane. Then hand directly back to red with:

$send_script --session $session red 'REFACTOR HANDOFF: tests still pass. Files: ... Command: ... Cleanup: ... Add the next single failing test, or report NO_MORE_TESTS to boss.'

If no cleanup is useful, still rerun the relevant tests and hand back to red.
PROMPT
)"

"$send_script" --session "$session" --window "$window" --no-focus boss "$(render_role_command boss "$boss_prompt")"
"$send_script" --session "$session" --window "$window" --no-focus red "$(render_role_command red "$red_prompt")"
"$send_script" --session "$session" --window "$window" --no-focus green "$(render_role_command green "$green_prompt")"
"$send_script" --session "$session" --window "$window" --no-focus refactor "$(render_role_command refactor "$refactor_prompt")"

tmux select-pane -t "$boss_pane"

echo "Started tmux session: $session"
echo "Window: $window"
echo "Workdir: $workdir"
echo "Layout: $layout"
echo "Test pane visible: $show_test_pane"
echo "Send a message with: $send_script --session $session <boss|red|green|refactor|test|all> 'message'"
if [[ "$show_test_pane" -eq 1 ]]; then
  echo "Run visible tests with: $send_script --session $session test 'clear; test-command'"
else
  echo "Run tests in the hidden test pane with: $send_script --session $session test 'clear; test-command'"
fi
echo "Capture test output with: $capture_script --session $session test"

if [[ "$attach" -eq 1 ]]; then
  if [[ -n "${TMUX:-}" ]]; then
    tmux switch-client -t "$session"
  else
    tmux attach -t "$session"
  fi
fi
