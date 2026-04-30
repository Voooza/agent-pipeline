# TDD tmux Agent Pipeline

This repository contains a small tmux harness for coordinating a micro-TDD
agent loop. It was inspired by Uncle Bob Martin's SwarmForge idea: use several
specialized coding agents as a disciplined swarm instead of asking one agent to
do a whole feature in one pass.

The harness creates tmux panes for five roles:

- `boss`: talks to the user, coordinates the loop, verifies completion, and
  commits the completed work.
- `red`: adds exactly one failing test or one small failing test case.
- `green`: makes that one test pass with the smallest correct change.
- `refactor`: cleans up the touched code while keeping tests green.
- `test`: shared test execution pane.

The important rule is that tests run in the shared `test` pane, not inside the
agent panes. That keeps test output observable and easy for all roles to inspect.

## Scripts

- `scripts/start-tdd-tmux.sh`: creates and seeds the tmux session.
- `scripts/send-tdd-pane.sh`: sends text or keys to a role pane.
- `scripts/capture-tdd-pane.sh`: captures output from a role pane.

## Quick Start

Default startup uses Codex for every agent role:

```bash
scripts/start-tdd-tmux.sh
```

Use different coding harnesses per role:

```bash
scripts/start-tdd-tmux.sh \
  --layout focus \
  --hide-test-pane \
  --boss-command claude \
  --red-command copilot \
  --green-command pi \
  --refactor-command opencode
```

Send work to the boss:

```bash
scripts/send-tdd-pane.sh boss "Implement request validation for the signup form."
```

Run a visible or hidden test command in the shared test pane:

```bash
scripts/send-tdd-pane.sh test "clear; npm test"
```

Capture test output:

```bash
scripts/capture-tdd-pane.sh test
```

## Layouts

`--layout full` is the default. It shows `boss`, `red`, `green`, and `refactor`
in the main window. The `test` pane is visible by default at the bottom unless
`--hide-test-pane` is used.

`--layout focus` shows `boss` plus one active TDD role in the main window. The
other TDD roles keep running in background tmux windows. When you send to
`red`, `green`, or `refactor`, `send-tdd-pane.sh` swaps that role into the main
window.

The test pane can be visible or hidden in either layout:

```bash
scripts/start-tdd-tmux.sh --show-test-pane
scripts/start-tdd-tmux.sh --hide-test-pane
```

When hidden, the `test` pane still exists in a background window and still works
with `send-tdd-pane.sh test ...` and `capture-tdd-pane.sh test`.

## Visuals

Full layout with visible test pane:

```text
tmux session: tdd-agents
window: agents

+-----------+-----------+-----------+-----------+
| boss      | red       | green     | refactor  |
|           |           |           |           |
| user      | failing   | smallest  | cleanup   |
| control   | test      | fix       | pass      |
+-----------+-----------+-----------+-----------+
| test pane: shared command execution and output |
+------------------------------------------------+
```

Full layout with hidden test pane:

```text
window: agents

+-----------+-----------+-----------+-----------+
| boss      | red       | green     | refactor  |
+-----------+-----------+-----------+-----------+

background window: agents-test

+------------------------------------------------+
| test pane: still addressable as "test"         |
+------------------------------------------------+
```

Focus layout with visible test pane:

```text
window: agents

+-----------------------+------------------------+
| boss                  | active role            |
|                       | red OR green OR        |
|                       | refactor               |
+-----------------------+------------------------+
| test pane: shared command execution and output |
+------------------------------------------------+

background windows:
  agents-green      inactive role pane
  agents-refactor   inactive role pane
```

In focus layout, sending to `red`, `green`, or `refactor` swaps that role into
the active role slot.

```text
send-tdd-pane green "..."

before:                         after:
+--------+-----------+          +--------+-----------+
| boss   | red       |          | boss   | green     |
+--------+-----------+          +--------+-----------+

background:
  green                          red
  refactor                       refactor
```

Focus layout with hidden test pane:

```text
window: agents

+-----------------------+------------------------+
| boss                  | active role            |
+-----------------------+------------------------+

background windows:
  agents-test       shared test pane
  agents-green      inactive role pane
  agents-refactor   inactive role pane
```

The baton cycle is intentionally narrow:

```text
boss -> red -> green -> refactor -> red -> ...
  ^                                      |
  |                                      |
  +---------- final NO_MORE_TESTS -------+

test pane is used by every role for command execution.
```

## Startup Options

`scripts/start-tdd-tmux.sh [options] [workdir]`

| Option | Config key | Environment | Default | Description |
| --- | --- | --- | --- | --- |
| `-s, --session NAME` | `session` | `TDD_TMUX_SESSION` | `tdd-agents` | tmux session name. |
| `-w, --window NAME` | `window` | `TDD_TMUX_WINDOW` | `agents` | Main tmux window name. |
| `--layout full\|focus` | `layout` | `TDD_TMUX_LAYOUT` | `full` | Pane layout mode. |
| `--focus-layout` | `layout=focus` | | | Shortcut for `--layout focus`. |
| `--full-layout` | `layout=full` | | | Shortcut for `--layout full`. |
| `--show-test-pane` | `show_test_pane=true` | `TDD_TMUX_SHOW_TEST_PANE` | `true` | Keep the test pane in the main layout. |
| `--hide-test-pane` | `show_test_pane=false` | `TDD_TMUX_SHOW_TEST_PANE` | | Put the test pane in a background window. |
| `--agent-command COMMAND` | `agent_command` | `TDD_TMUX_AGENT_COMMAND` | Codex command | Command template for all agent roles. |
| `--boss-command COMMAND` | `boss_command` | `TDD_TMUX_BOSS_COMMAND` | agent command | Command template for `boss`. |
| `--red-command COMMAND` | `red_command` | `TDD_TMUX_RED_COMMAND` | agent command | Command template for `red`. |
| `--green-command COMMAND` | `green_command` | `TDD_TMUX_GREEN_COMMAND` | agent command | Command template for `green`. |
| `--refactor-command COMMAND` | `refactor_command` | `TDD_TMUX_REFACTOR_COMMAND` | agent command | Command template for `refactor`. |
| `--global-config FILE` | | `TDD_TMUX_GLOBAL_CONFIG` | See below | Global config path. |
| `--config FILE` | | | | Alias for `--global-config`. |
| `--local-config FILE` | | | Auto-discovered | Dir-local config path. |
| `--no-global-config` | | | | Skip global config. |
| `--no-local-config` | | | | Skip dir-local config. |
| `--no-config` | | | | Skip all config files. |
| `--no-attach` | `attach=false` | | | Create and seed the session without attaching. |
| `--attach` | `attach=true` | | `true` | Attach after creating and seeding the session. |
| `--kill-existing` | `kill_existing=true` | | `false` | Kill an existing session with the same name first. |
| `-h, --help` | | | | Show help. |

The default agent command is:

```bash
codex --cd {workdir} -c {trust_config} {prompt}
```

## Command Templates

Each role command is a shell command line that is typed into that role's tmux
pane and submitted. If the template contains `{prompt}` or `{prompt_file}`, the
token is replaced. If it contains neither token, the generated role prompt is
appended as the final shell-quoted argument.

That means these are both valid:

```bash
--boss-command claude
--boss-command "claude --system-prompt-file {prompt_file}"
```

Available tokens:

| Token | Meaning |
| --- | --- |
| `{prompt}` | Generated role prompt, shell-quoted. |
| `{prompt_file}` | Path to a file containing the generated role prompt, shell-quoted. |
| `{workdir}` | Working directory, shell-quoted. |
| `{role}` | Role name, shell-quoted. |
| `{session}` | tmux session name, shell-quoted. |
| `{window}` | tmux window name, shell-quoted. |
| `{send_script}` | Path to `send-tdd-pane.sh`, shell-quoted. |
| `{capture_script}` | Path to `capture-tdd-pane.sh`, shell-quoted. |
| `{trust_config}` | Codex trust config for `{workdir}`, shell-quoted. |

Use `{prompt_file}` for tools that prefer reading long prompts from a file.
Use `{prompt}` for tools that accept the initial prompt as an argument.

## Config Files

Configuration is loaded in this order:

1. Built-in defaults.
2. Environment defaults.
3. Global config.
4. Dir-local config.
5. CLI flags.

So global config can be overridden by dir-local config, and both can be
overridden by CLI flags.

Default global config path:

```text
${XDG_CONFIG_HOME:-$HOME/.config}/tdd-tmux/config
```

Set `TDD_TMUX_GLOBAL_CONFIG` or pass `--global-config FILE` to use a different
global config path.

Default dir-local config paths:

```text
<workdir>/.tdd-tmux.conf
<workdir>/.tdd-tmux/config
```

Config format is one `key=value` pair per line. Blank lines and lines starting
with `#` are ignored. If the whole value is wrapped in single or double quotes,
those surrounding quotes are stripped.

Supported config keys:

```ini
session=tdd-agents
window=agents
layout=full
show_test_pane=true
workdir=/path/to/project
attach=true
kill_existing=false
agent_command=codex --cd {workdir} -c {trust_config} {prompt}
boss_command=claude
red_command=copilot
green_command=pi
refactor_command=opencode
```

Accepted boolean values are:

```text
1, 0, true, false, yes, no, on, off
```

Aliases:

- `test_pane_visible` is accepted for `show_test_pane`.
- `role_command`, `default_command`, and `command` are accepted for
  `agent_command`.
- `boss_cmd`, `red_cmd`, `green_cmd`, and `refactor_cmd` are accepted for the
  matching role command keys.

Example global config:

```ini
layout=focus
show_test_pane=false
agent_command=codex --cd {workdir} -c {trust_config} {prompt}
boss_command=claude
```

Example project-local config:

```ini
red_command=copilot
green_command=pi
refactor_command=opencode
```

Example CLI override:

```bash
scripts/start-tdd-tmux.sh --red-command "codex --cd {workdir} {prompt}"
```

## Sending To Panes

`scripts/send-tdd-pane.sh [options] <boss|red|green|refactor|test|all> [message...]`

Options:

| Option | Description |
| --- | --- |
| `-s, --session NAME` | tmux session name. Default: `tdd-agents`. |
| `-w, --window NAME` | tmux window name or index. Default: `agents`. |
| `--enter` | Press the submit key after sending text or keys. |
| `--no-enter` | Do not press the submit key after sending text or keys. |
| `--key KEY` | Send a tmux key name, such as `Enter`, `C-c`, or `Up`. |
| `--submit-key KEY` | Final submit key used by `--enter` or automatic submit. Default: `Enter`. |
| `--no-focus` | In focus layout, do not swap or select the target role pane. |
| `-h, --help` | Show help. |

The `all` target sends to agent panes only: `boss`, `red`, `green`, and
`refactor`.

By default, `send-tdd-pane.sh` presses `Enter` after text messages, but not
after key-only sends. If no message is provided and `--key` is not used, the
message is read from standard input.

Environment:

```text
TDD_TMUX_SUBMIT_DELAY
```

Default submit delay is `0.05` seconds.

## Capturing Panes

`scripts/capture-tdd-pane.sh [options] [boss|red|green|refactor|test]`

Options:

| Option | Description |
| --- | --- |
| `-s, --session NAME` | tmux session name. Default: `tdd-agents`. |
| `-w, --window NAME` | tmux window name or index. Default: `agents`. |
| `-S, --start LINE` | Start line passed to `tmux capture-pane`. Default: `-200`. |
| `-h, --help` | Show help. |

If no pane is provided, the `test` pane is captured.

## Requirements

- Bash
- tmux
- One or more coding CLI tools available in the pane environment, such as
  `codex`, `claude`, `copilot`, `pi`, or `opencode`
