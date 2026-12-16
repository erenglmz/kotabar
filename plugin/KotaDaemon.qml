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

    // A URL percent-encodes spaces and non-ASCII letters; the process needs the path itself
    readonly property string helperPath: decodeURIComponent(Qt.resolvedUrl("helper/kotabar.py").toString().replace(/^file:\/\//, ""))
    property int restarts: 0

    // Which accounts are followed or turned off is the helper's account list (Settings → Accounts).
    // The old per-provider switches ("claudeEnabled", "codexEnabled") are gone and their saved values
    // are never read. The empty `--disable` clears the provider list an earlier start wrote into the
    // helper's config; the helper carries a provider on that list over as its accounts turned off.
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
        command: ["python3", "-I", root.helperPath, "watch", "--disable", ""]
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
