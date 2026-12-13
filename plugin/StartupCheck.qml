import QtQuick
import qs.Common

// Before the plugin starts: is python3 there, and is there a Claude or Codex login (or CLI)?
// A login is also found in a second folder beside the default one (~/.claude-work, ~/.codex-2)
// and through accounts already added in kotabar's settings, even when neither CLI is on Dux's PATH.
// With none of these, the plugin has nothing to show; it says why and stops loading.
QtObject {
    function check(done) {
        const script = 'command -v python3 >/dev/null || { echo python; exit 1; }; '
            + 'c="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"; x="${CODEX_HOME:-$HOME/.codex}/auth.json"; '
            + 'k="${XDG_STATE_HOME:-$HOME/.local/state}/kotabar/config.json"; '
            + 'for f in "$HOME"/.claude*/.credentials.json "$HOME"/.codex*/auth.json; do [ -f "$f" ] && exit 0; done; '
            + '[ -f "$c" ] || [ -f "$x" ] || [ -f "$k" ] || command -v claude >/dev/null || command -v codex >/dev/null || { echo login; exit 1; }';
        Proc.runCommand("kotaBar.startupCheck", ["sh", "-c", script], (stdout, exitCode) => {
            if (exitCode === 0) {
                done(null);
                return;
            }
            if (stdout.trim() === "python") {
                done({
                    "title": I18n.trFor("kotaBar", "python3 is required"),
                    "details": I18n.trFor("kotaBar", "The kotabar plugin's helper process runs on standard Python. Install python3 and re-enable the plugin.")
                });
                return;
            }
            done({
                "title": I18n.trFor("kotaBar", "Claude Code or Codex not found"),
                "details": I18n.trFor("kotaBar", "The plugin reads your quota from Claude Code's and Codex's own logins. Install either one, log in once, then re-enable the plugin.")
            });
        });
    }
}
