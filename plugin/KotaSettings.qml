import QtQuick
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

// Settings → Plugins → kotabar. A disabled provider disappears from the bar and the panel; no
// request is ever sent for it (including token refresh and app-server). Agent tracking is unaffected.
PluginSettings {
    id: root
    pluginId: "kotaBar"

    ToggleSetting {
        settingKey: "claudeEnabled"
        label: "Claude"
        description: I18n.trFor("kotaBar", "Show and query the Claude quota")
        defaultValue: true
    }

    ToggleSetting {
        settingKey: "codexEnabled"
        label: "Codex"
        description: I18n.trFor("kotaBar", "Show and query the Codex (ChatGPT) quota")
        defaultValue: true
    }
}
