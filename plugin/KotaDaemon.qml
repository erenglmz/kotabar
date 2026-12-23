import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import "KotaNotify.js" as KotaNotify

// One instance per shell. Keeps the helper watcher (`helper/kotabar.py watch`) running and
// shares each stdout line (the full state JSON) with every bar instance through a global var.
// Data collection, validation and polling decisions all live in the helper. The optional desktop
// notifications are sent from here (one instance, so each is sent once); KotaNotify.js decides them.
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
        notifyAbout(state);
    }

    // ---------- desktop notifications (Settings → Notifications, all off by default) ----------
    property var notifyMemory: null

    function notifyAbout(state) {
        const step = KotaNotify.step(notifyMemory, state, Date.now() / 1000);
        notifyMemory = step.memory;
        for (const e of step.events)
            send(e, state);
        if (step.pending)
            waitTimer.restart();
    }

    function wanted(key) {
        return (pluginService || PluginService).loadPluginData(pluginId, key, false) === true;
    }

    function accountText(p, state) {
        const several = (state.providers || []).filter(o => o.id === p.id).length > 1;
        return several && p.account?.name ? p.account.name : p.name;
    }

    function windowText(w) {
        if (w.id === "session")
            return I18n.trFor("kotaBar", "5-hour");
        return w.id === "weekly" ? I18n.trFor("kotaBar", "Weekly") : I18n.trFor("kotaBar", "Weekly · %1").arg(w.label);
    }

    function send(e, state) {
        let title = "", body = "", urgency = "normal";
        if (e.kind === "waiting") {
            if (!wanted("notifyWaiting"))
                return;
            title = I18n.trFor("kotaBar", "An agent is waiting for you");
            body = e.node.name || e.node.model_label || "";
        } else if (e.kind === "high") {
            if (!wanted("notifyHigh"))
                return;
            title = I18n.trFor("kotaBar", "%1 limit is almost full").arg(accountText(e.provider, state));
            body = windowText(e.win) + " · " + I18n.trFor("kotaBar", "%1%").arg(Math.floor(e.win.percent));
        } else {
            if (!wanted("notifyReset"))
                return;
            title = I18n.trFor("kotaBar", "%1 limit has reset").arg(accountText(e.provider, state));
            body = windowText(e.win);
            urgency = "low";
        }
        Quickshell.execDetached(["dms", "notify", "-a", "kotabar", "-u", urgency, "-i", "material:data_usage", "--", title, KotaNotify.plain(body)]);
    }

    Timer {
        id: waitTimer
        interval: 2000
        onTriggered: root.notifyAbout(root.lastState)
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
