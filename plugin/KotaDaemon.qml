import QtQuick
import Quickshell.Io
import qs.Services

// One instance per shell. Keeps the helper watcher (`helper/kotabar.py watch`) running and
// shares each stdout line (the full state JSON) with every bar instance through a global var.
// Data collection, validation and polling decisions all live in the helper; no logic here.
Item {
    id: root

    property var pluginService: null
    property string pluginId: "kotaBar"

    readonly property string helperPath: Qt.resolvedUrl("helper/kotabar.py").toString().replace("file://", "")
    property int restarts: 0
    property bool reconfiguring: false

    // Settings → Plugins → kotabar: a disabled provider is passed to the helper with `--disable`
    // (neither queried nor shown). When the setting changes the helper restarts with it.
    property string disabled: readDisabled()

    function setting(key) {
        const svc = pluginService || PluginService;
        return svc.loadPluginData(pluginId, key, true) !== false;
    }

    function readDisabled() {
        const off = [];
        if (!setting("claudeEnabled"))
            off.push("claude");
        if (!setting("codexEnabled"))
            off.push("codex");
        return off.join(",");
    }

    Connections {
        target: root.pluginService || PluginService
        function onPluginDataChanged(changedId) {
            if (changedId !== root.pluginId)
                return;
            const next = root.readDisabled();
            if (next === root.disabled)
                return;
            root.disabled = next;
            if (watcher.running) {
                root.reconfiguring = true;
                watcher.running = false;   // onExited starts it again right away with the new command
            } else {
                restartTimer.stop();
                watcher.running = true;
            }
        }
    }

    property var lastState: null

    function publish(state) {
        lastState = state;
        (pluginService || PluginService).setGlobalVar(pluginId, "state", state);
    }

    // While the helper is down nothing is being measured: the last values turn stale (with their own
    // measurement times) and the running agents, which nobody watches now, are no longer shown.
    function publishHelperDown() {
        if (!lastState)
            return;
        const state = JSON.parse(JSON.stringify(lastState));
        for (const p of state.providers || []) {
            p.stale = true;
            for (const w of p.windows || [])
                w.stale = true;
        }
        state.agents = null;
        state.helper_down = true;
        publish(state);
    }

    Process {
        id: watcher
        command: ["python3", "-I", root.helperPath, "watch", "--disable", root.disabled]
        running: true

        stdout: SplitParser {
            onRead: line => {
                try {
                    root.publish(JSON.parse(line));
                    root.restarts = 0;
                } catch (e) {
                    console.warn("kotaBar: could not parse helper line:", e);
                }
            }
        }
        stderr: SplitParser {
            onRead: line => console.warn("kotaBar helper:", line)
        }

        // Restart the helper if it dies; back off when it keeps dying (at most 5 min).
        onExited: (code, status) => {
            if (root.reconfiguring) {
                root.reconfiguring = false;
                watcher.running = true;
                return;
            }
            console.warn("kotaBar: watcher exited, code", code);
            root.publishHelperDown();
            restartTimer.interval = Math.min(300000, 5000 * Math.pow(2, root.restarts));
            root.restarts += 1;
            restartTimer.start();
        }
    }

    Timer {
        id: restartTimer
        repeat: false
        onTriggered: watcher.running = true
    }
}
