<p align="center"><img src="assets/logo.svg" alt="" width="112"></p>

<h1 align="center">kotabar</h1>

<p align="center">
  <b>Will my limit last? What are my agents doing?</b><br>
  Both answers, on your <a href="https://github.com/duxlabs-dev/dux-shell">Dux Shell</a> bar.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Dux_Shell-2.2%2B-2d4c54" alt="Dux Shell 2.2 or newer">
  <img src="https://img.shields.io/badge/dependencies-only_python3-b59a68" alt="No dependencies besides python3">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-555" alt="MIT license"></a>
</p>

<p align="center"><img src="assets/demo.webp" alt="A click on the bar opens the panel. No agents are running. Then a Claude session starts, its subagents and a Codex worker appear under it, a Codex terminal and Hermes join, and one subagent moves to recently finished." width="100%"></p>

You start a big task, open a second terminal, hand something to Codex, and an hour later you are locked out until 18:40. kotabar puts what is left, how fast it is going and who is using it one glance away. It follows **Claude Code**, **Codex** and **Hermes**, and reads the logins you already have: nothing to sign in to, no API key.

**[Install](#installation)** · **[The bar](#one-glance-the-bar)** · **[Will it last?](#will-it-last)** · **[Agents](#every-agent-wherever-you-started-it)** · **[Privacy](#privacy)**

## One glance: the bar

<p align="center"><img src="assets/bar.png" alt="The bar shows Claude at 46% with a down arrow and Codex at 72% with an up arrow; the tooltip has both windows of Claude with their reset times" width="620"></p>

| You see | It means |
|---|---|
| **46%** | how much of the 5-hour window is used. The weekly one joins it once it passes 90%. |
| **↓** | you are using it slower than time passes. Relax. |
| **↑** | you are using it faster than time passes. |
| a logo in the theme color | one of its agents is running |

## Will it last?

A percentage does not tell you whether to slow down. This card does: **It lasts**, **Close call**, or **Full around ~18:40**.

It takes your real speed over the last hour (two days for the weekly window) and carries it to the reset. It is careful about crying wolf: it only names a time when at least half the limit is gone and the window's average agrees, and it says nothing about a week that has just begun. Estimates always carry a `~`.

On the Limits card the same idea is a small mark on each bar: the time passed in the window. Fill behind the mark, and you are fine.

## Every agent, wherever you started it

| | Shown |
|---|---|
| **Claude Code** | sessions, their subagents, and whoever is waiting for your approval |
| **Codex** | terminal and app conversations, `codex exec` workers and their subagents |
| **Hermes** | running turns |

Each one comes with its model, effort, time and tokens, under the agent that started it: as a list, or as a tree on the **Agent canvas**. Finished ones wait at the bottom of the list until you have seen them. An open session that is doing nothing is not listed.

If you want to be told, turn on notifications: an agent waits for you, a limit passes 90%, a full limit resets. All three are off until you ask for them.

## Put it together your way

<p align="center"><img src="assets/edit.webp" alt="In edit mode a card is stretched and shows both windows instead of one, then another card is dragged to the top and the rest make room" width="100%"></p>

Click the icon at the top of the panel, then drag, stretch and add cards, just as in Dux's own dashboard. A bigger card shows more, not the same thing larger. Add tabs for more room.

| Card | |
|---|---|
| **Limits** | one account's 5-hour and weekly use, as rings or bars |
| **Limit chart** | how the limits moved over time |
| **Will it last?** | the forecast above |
| **Agents**, **Agent canvas** | what is running, as a list or a tree |
| **Usage** | a square for each day of Claude Code use, like GitHub's contribution graph |
| **Token total** | Claude Code tokens today, in the last 7 days or in this billing period |

## It wears your wallpaper

<p align="center"><img src="assets/themes.png" alt="One panel cut into four slanted strips, each on another wallpaper: teal and sand, dusk, forest, and a light theme on blue" width="100%"></p>

One panel, four wallpapers. Every color, shape and motion comes from your Dux theme, dark or light. The interface speaks your Dux language: English or Turkish so far, and [adding one](#translations) is a single file.

## Installation

You need Dux Shell 2.2 or newer, `python3`, and Claude Code and/or Codex logged in at least once.

```sh
git clone https://github.com/erenglmz/kotabar ~/kotabar
ln -s ~/kotabar/plugin ~/.config/dms/plugins/kotaBar
dms restart
```

Then enable **kotabar** under Settings → Plugins and add it to your bar in the bar editor. If something is missing, it tells you what. A provider you are not logged in to simply does not appear.

To update: `git -C ~/kotabar pull && dms restart`.

## Privacy

- **Your logins are borrowed, never touched.** kotabar reads the files Claude Code and Codex already keep. It never writes to them and never stores or prints a token.
- **It asks two addresses only:** Anthropic's and OpenAI's own usage pages, under its own name. No telemetry, no server of ours.
- **Everything else stays on your disk**, in `~/.local/state/kotabar/`, readable by you alone.

<details>
<summary>Details</summary>

- Only the Claude CLI itself refreshes the Claude login.
- Error logs record the type of error, never a token.
- Claude Code, Codex and Hermes logs and databases are only read. Only two values are read from a process's environment: `CODEX_HOME` of a `codex exec` worker, to tell which account it uses when its session log is not open yet, and `CLAUDE_CODE_SESSION_ID` of a Codex or Claude worker, to find the session that started it when the process tree does not show it.
- The state files may contain session titles and agent descriptions. The folder is 700 and the files 600.

</details>

## Settings

Settings → Plugins → kotabar.

- **Accounts**: every Claude Code and Codex login it follows, each with its own name, color and switch. No request is ever sent for an account that is off. Several accounts of one provider work side by side.
- **Bar**: hide unused accounts, color the logo while an agent runs, tell accounts apart by a letter, show pace arrows, and pick which accounts are on the bar.
- **Notifications**: the three above.
- **Tabs**: names, order and position.

<details>
<summary><b>Optional: instant Claude updates through the status line</b></summary>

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

</details>

## How it works

The bar only displays. One helper process (`plugin/helper/kotabar.py watch`), started with the shell, collects everything, and the network has its own thread, so a slow connection never holds up the agents. With the panel closed it looks every 10 seconds; with it open every 6, and every 2 while an agent runs.

<details>
<summary>Limits</summary>

| Provider | Source | How fresh |
|---|---|---|
| Claude | `api.anthropic.com/api/oauth/usage`, with Claude Code's own login | Every 2 minutes; instantly on every reply with the status line hooked up |
| Codex | `chatgpt.com/backend-api/wham/usage`, falling back to `codex app-server`, with Codex's own login | Instantly from the session log while Codex runs; otherwise every 3 minutes |

- **At startup** the first round runs right away. Without internet it retries every 20 seconds, and it asks again right after waking from sleep.
- **If the Claude login has expired**, the helper runs `claude -p` with empty input. Claude Code refreshes its login on startup and exits without calling a model: no usage is spent and no transcript is written.
- **If the server says "slow down" (429)**, the helper backs off, longer each time, and the last known value stays.
- **The percentage never goes down within a window.** A lower reading for the same reset time is an old one, for example from an idle session's status line.
- **A stale value never looks fresh.** After 10 minutes the panel says how old it is, and a percentage from a window that has already reset is never shown.

</details>

<details>
<summary>Agents</summary>

- **Claude Code**: session logs (`~/.claude/sessions/`, `~/.claude/projects/`) and subagent metadata.
- **Codex**: `codex exec` processes with their session logs, and the turns Codex records in its own database for terminal and app conversations.
- **Hermes**: the running turns in `~/.hermes/state.db`.
- **Tree**: a worker hangs under the session that started it, found from the process tree, or from the session ID in its environment if it was orphaned.
- **Tokens** are new input + cache writes + output, without cache reads. They are never converted into a limit percentage.

</details>

<details>
<summary>Usage</summary>

- **Source**: Claude Code session logs; web and mobile use are not included. Daily totals are kept, so the history survives after Claude Code deletes old logs.
- **Color**: each day against the busiest day of its billing period. Days whose logs were already gone are "no record", not 0.
- **Billing period**: found from your subscription day, or from the day you last resubscribed. While it is an assumption, it carries a `~`.

</details>

## Troubleshooting

```sh
python3 ~/.config/dms/plugins/kotaBar/helper/kotabar.py status
```

prints each value with its source, age and any error, which separates "is the data wrong, or the display?". `kotabar.py json` prints everything the panel receives. For the shell log: `qs log -p /run/user/$UID/dms-shell/<id> | grep -i kota`.

kotabar relies on undocumented files of Claude Code, Codex and Hermes. If something looks off after one of them updates, please [open an issue](https://github.com/erenglmz/kotabar/issues).

## Development

```
plugin/               the installed plugin: bar widget, panel, settings
plugin/cards/         the panel's cards
plugin/helper/        the helper process (Python, standard library only)
plugin/translations/  interface translations; English is the source text in the QML
tests/                tests and fixtures taken from real responses
```

The tests run offline and never touch real accounts:

```sh
python3 -m unittest discover -s tests
```

[AGENTS.md](AGENTS.md) has the rules for changing the code.

### Translations

Copy `plugin/translations/tr.json` to `<locale>.json` (for example `de.json`), translate the values and run `dms restart`. Missing terms fall back to English.

## License

[MIT](LICENSE). The pictures show sample data on a real Dux Shell.
