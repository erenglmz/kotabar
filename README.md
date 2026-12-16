# kotabar

Claude and Codex usage limits, running agents and a Claude Code usage grid, right on your Dux Shell bar.

kotabar is a plugin for [Dux Shell](https://github.com/duxlabs-dev/dux-shell), a Material 3 desktop shell for Wayland compositors on Linux (Hyprland, niri, Sway and others).

<p align="center"><img src="assets/demo.webp" alt="Clicking the kotabar pill opens the panel with the Claude quota and the usage grid; a Claude session starts, the panel widens, and its subagents appear under it and then move to recently finished" width="780"></p>

## What it shows

### Quota
Your Claude and Codex subscription limits (5-hour and weekly windows), updating on their own. The bar shows the 5-hour percentage, and the weekly one too once it passes 90%.

### Agents
Claude sessions, subagents and `codex exec` workers running in the background, as a tree with model, effort, duration and tokens. The panel widens when the first agent starts; finished ones stay until you have seen them.

### Usage grid
Daily Claude Code usage per billing period, like GitHub's contribution squares. Hover a day for its token count; the arrows move between periods.

<p align="center"><img src="assets/grid.webp" alt="Hovering days on the usage grid shows the date and token count; the left arrow goes back to the previous billing period" width="780"></p>

## Follows your theme

Colors, shapes and motion all come from the Dux theme, so kotabar changes with your wallpaper like the rest of your shell. The interface follows your Dux Shell language (Settings → Locale): English by default, Turkish included.

<p align="center"><img src="assets/themes.png" alt="The same panel on a photo wallpaper with orange tones, and on a green and a purple wallpaper" width="100%"></p>

## Requirements

- Dux Shell
- `python3` (standard library only; no extra packages)
- Claude Code and/or the Codex CLI, logged in at least once. A provider you are not logged in to simply does not appear.

## Installation

```sh
git clone https://github.com/erenglmz/kotabar ~/kotabar
ln -s ~/kotabar/plugin ~/.config/dms/plugins/kotaBar
dms restart
```

Then enable **kotabar** under Settings → Plugins and add the widget to your bar from the bar editor. On startup the plugin checks for `python3` and at least one login, and tells you why if something is missing.

## Settings

Settings → Plugins → kotabar, in cards:

- **Accounts**: the Claude Code and Codex logins kotabar follows. Each account has its own switch; an account that is off disappears from the bar and the panel, and no request is ever sent for it (including token refresh and `codex app-server`). Agent tracking is not affected. (Older versions had one Claude and one Codex switch; a provider switched off there stays off, with each of its accounts turned off.)
- **Bar**: hide accounts whose 5-hour and weekly use are both 0% or unknown (off by default; an account with a running agent stays), color the logo of an account with a running agent in the theme color (on by default), and with several accounts of one provider show the first letter of each account's name beside its logo (off by default). **Accounts on the bar** switches single accounts on or off for the bar only.
- **Tabs**: the panel's tabs, their order and position.

## Optional: instant updates for Claude (status line)

Claude Code passes the current quota to the status line command on every reply. If the plugin can read it, the Claude value updates instantly on every reply without asking the server.

Prepend the wrapper to the status line command in `~/.claude/settings.json`. Your existing status line keeps working exactly as before:

```json
{
  "statusLine": {
    "type": "command",
    "command": "python3 -I \"$HOME/.config/dms/plugins/kotaBar/helper/kotabar.py\" statusline -- YOUR OLD COMMAND"
  }
}
```

If you have no status line, leave out `--` and everything after it. If your status line already writes `{"epoch", "five", "seven", "five_reset", "seven_reset"}` to `$XDG_RUNTIME_DIR/claude-usage.json`, you don't need to do anything. For a different path, use the `KOTABAR_CLAUDE_OBSERVATION` environment variable.

## Privacy

Credentials are borrowed read-only (`~/.claude/.credentials.json`, `~/.codex/auth.json`): the plugin never writes to them, has no login flow of its own, and never stores or prints a token. Requests go only to the two usage endpoints.

<details>
<summary>Details</summary>

- Only the Claude CLI itself refreshes the Claude login.
- Tokens are never written to any file or printed anywhere; error logs only record the type of error.
- The plugin identifies itself as `kotabar` in its requests.
- Claude Code and Codex logs are only read. A process's environment is inspected only to find the session of an orphaned `codex exec` worker; only `CLAUDE_CODE_SESSION_ID` is taken, nothing else is kept.
- State files live in `~/.local/state/kotabar/` (no tokens; they may contain session titles and agent descriptions). The folder is 700 and the files 600: readable by your user only.

</details>

## How it works

When the shell starts, the plugin launches a single helper process in the background (`plugin/helper/kotabar.py watch`). The bar only displays; the helper collects the data. Network work (quota queries) runs on a separate thread, so a slow network never holds up agent tracking.

<details>
<summary>Quota</summary>

| Provider | Source | How fresh |
|---|---|---|
| Claude | `api.anthropic.com/api/oauth/usage`, using Claude Code's own login | Once a minute; instantly on every reply if the status line is hooked up |
| Codex | `chatgpt.com/backend-api/wham/usage`, falling back to `codex app-server`, using Codex's own login | Instantly from the session log while Codex runs; otherwise every 3 minutes |

- **At startup:** the first round runs right away. If there is no internet yet, it retries every 20 seconds. It also asks again immediately after waking from sleep.
- **If the Claude login has expired** (happens after ~8 hours with the computer off), the helper runs `claude -p` with empty input. Claude Code refreshes its old login on startup, and since there is no input it exits without calling a model. No usage is spent, no transcript is written, and no hooks or MCP servers run. An expired login is never sent to the server.
- **If the server says "slow down" (429):** the helper backs off exponentially, starting at 1 minute (at most 15 minutes, or longer if the server asks for it). Meanwhile the bar keeps showing the last known value.
- **The percentage never goes down within the same window:** a reading lower than the known value for a window with the same reset time is treated as stale. Idle Claude Code sessions keep running the status line with their own old quota; without this rule the value would jump back and forth between sessions.
- **When a value is stale,** the panel shows how old the reading is (after 10 minutes; after 15 minutes it reads "last known · N ago"). An old percentage from a window whose reset time has passed is never shown.

</details>

<details>
<summary>Agents</summary>

- **Sources** (read-only): Claude Code session logs (`~/.claude/sessions/`, `~/.claude/projects/`), subagent metadata files, `codex exec` processes in `/proc` and their Codex session logs.
- **Tree:** a `codex exec` worker appears under the Claude session that started it (from the process tree; if it has been orphaned, from the session ID in its environment).
- **A main session** only appears while it is working or has agents running under it. Its name is `folder-xx · session title`; duration and tokens are for the current turn (since its last message).
- **Finished** agents and turns move to "recently finished" with their duration and tokens, and are cleared once the panel has been opened and closed. Turns that never call a model (commands like `/effort`) are not listed.
- **Tokens** = new input + cache writes + output (cache reads excluded). They are not converted into a quota percentage.
- While an agent runs, its provider logo pulses on the bar; a single agent reads "Opus · 2 min", an orchestration reads "1+4" (one main session and four agents under it).

</details>

<details>
<summary>Usage grid</summary>

- **Source:** Claude Code session logs (`~/.claude/projects/**/*.jsonl`); web and mobile usage are not included. Daily totals persist in `activity.json`, so history survives even after Claude Code deletes old logs.
- **One page = one billing period** (5×7 squares; the first row starts on the first day of the period). Use the arrows to move between periods. The period is detected automatically: the most recent resubscription day (a "payment is past due" error in the logs followed by the first successful reply), otherwise the original subscription day.
- **Color:** four levels relative to your own days, as on GitHub. Hover for the date and token count. Days whose logs were deleted are drawn as "no record", not as "0".

</details>

## Troubleshooting

```sh
python3 ~/.config/dms/plugins/kotaBar/helper/kotabar.py status
```

Prints each provider's value, source, reading age and any error in the terminal. This separates "is the data wrong, or the display?". `kotabar.py json` prints the full state the panel receives. For the shell log: `qs log -p /run/user/$UID/dms-shell/<id> | grep -i kota`. After a Dux or Claude Code update it is worth glancing at the panel: the plugin relies on their undocumented file formats and components.

## Development

```
plugin/               the installed plugin (plugin.json, KotaDaemon.qml, KotaWidget.qml, KotaSettings.qml, StartupCheck.qml, icons/)
plugin/helper/        helper process: kotabar.py (entry point), claude.py, codex.py (quota), agents.py (agents),
                      activity.py + grid.py (usage grid), common.py
plugin/translations/  interface translations (tr.json); English is the source text in the QML
tests/                tests and fixtures taken from real responses
```

Tests run offline and never touch real accounts:

```sh
python3 -m unittest discover -s tests
```

### Translations

Every user-facing string in the QML is wrapped in `I18n.trFor("kotaBar", "...")` with English as the source text. To add a language, copy `plugin/translations/tr.json` to `<locale>.json` (for example `de.json`) and translate the values. Reload with `dms ipc call plugins reload kotaBar` and switch languages under Settings → Locale; missing terms fall back to English.

## License

[MIT](LICENSE)
