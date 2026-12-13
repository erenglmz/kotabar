# kotabar: notes for coding agents

kotabar is a bar plugin for Dux Shell (DMS, built on Quickshell/QML). It shows Claude and Codex usage limits, the agents running in the background, and a Claude Code usage grid. The README explains what it does for users; this file is the set of rules for changing it.

## Layout and commands
- `plugin/` is the plugin itself (plugin id `kotaBar`). `plugin/helper/` is a long-running Python helper the QML talks to; `kotabar.py` is its entry point and CLI (`python3 plugin/helper/kotabar.py status`).
- Tests run offline against fixtures taken from real responses and never touch real accounts: `python3 -m unittest discover -s tests`. Run them before every commit; add a test with every bug fix.
- Reload the plugin after a QML change: `dms ipc call plugins reload kotaBar`. Open the panel: `dms ipc call widget toggle kotaBar`.

## Design language (required)
- Dux Shell defaults to Material 3. The plugin must look like the rest of the shell; do not invent a design system.
- Every visual value comes from Dux: colors (`Theme.*`, `Theme.withAlpha()`), corner radii (`Theme.cornerRadius*`), spacing (`Theme.spacing*`), font sizes (`Theme.fontSize*`, on the bar `root.textSize`), icon sizes, animation durations and curves (`expressiveDurations`, `expressiveCurves`). No hex colors, hand-written pixel radii or custom fonts.
- Use the components from `qs.DCommon.Widgets` and `qs.Modules.Plugins` (`StyledRect`, `StyledText`, `NumericText`, `DIcon`, `DSVGIcon` with `colorOverride`, `PopoutComponent`, `PluginComponent`...). Dux draws the pill background; the plugin only provides its content.
- When something new is needed, look for its counterpart in Dux first: `PLUGINS/THEME_REFERENCE.md`, `DCommon/Widgets/`, `Common/Theme.qml` and the built-in bar widgets under `Modules/DBar/Widgets/` in the running shell's directory (`/run/user/<uid>/dms-shell/<id>/`).
- Logos are white source files tinted to the theme with `DSVGIcon colorOverride`.
- Animation is small and understated.

## Language
- The interface follows the Dux locale. Every user-facing string in QML is English source text wrapped in `I18n.trFor("kotaBar", "...")` (the plugin id written literally, not a variable). When you add a string, add its Turkish translation to `plugin/translations/tr.json`.
- Dates and day names come from `I18n.locale()`.
- Helper and CLI output is English. Errors carry a code (`error.code`); the panel translates them in QML.
- Code comments and docstrings are in English.

## Technical principles
- **Credentials are borrowed, never managed.** Claude Code's and Codex's own logins are read only. The plugin never writes to their credential files and has no login flow of its own. A provider without a login is simply not shown. Token renewal is done by Claude Code itself: when a token is about to expire the helper starts `claude -p` with empty input and `--no-session-persistence`, which renews it on startup and exits without calling a model (no tokens spent, no session log); kotabar never writes the credential file.
- **No made-up numbers.** Every value travels with its source and the time it was measured; a stale value never looks fresh. Any future estimate must be marked with `~`.
- **No impersonation.** Requests never pretend to be another program (no borrowed User-Agent). For this reason Claude's reset credits are not fetched.
- **No dependencies.** The helper uses only the Python standard library. Nothing may depend on paths specific to one machine.
- Dux Shell is the only target platform.

## Commits
- Never commit tokens, credentials, personal paths or e-mail addresses. Fixtures are anonymized.
- Keep commits focused; the message says what changed and why.
