import QtQuick
import QtQuick.Window
import QtQuick.Shapes
import QtQuick.Effects
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.Plugins
import qs.Modules.ControlCenter.Widgets as CC
import qs.Services

// Kota bar widget: display only. Data comes from the daemon (KotaDaemon.qml) via a global var;
// no refresh button, values update on their own. All visual values come from the Dux theme.
PluginComponent {
    id: root

    PluginGlobalVar {
        id: shared
        varName: "state"
        defaultValue: null
    }

    readonly property var state: shared.value
    readonly property var providers: state && state.providers ? state.providers : []
    readonly property string iconDir: Qt.resolvedUrl("icons/")
    property double now: Date.now()

    readonly property int warnAt: 70
    readonly property int critAt: 90

    // Agent pool: running tree and recently finished (cleared once the panel is seen)
    readonly property var ag: state && state.agents ? state.agents : null
    readonly property var agTree: ag && ag.tree ? ag.tree : []
    readonly property var agFreshLive: ag && ag.fresh_done ? ag.fresh_done : []
    // Recently finished agents the panel lists. While the panel is on screen the list only grows:
    // opening the panel on another monitor closes this one's twin, which marks these agents seen, and
    // the helper drops them a moment later. Applied at once, the agent column collapsed in the panel
    // just opened and it blinked. The panel keeps them until it is off screen, then catches up.
    property var agFresh: []
    property bool panelShown: false
    onAgFreshLiveChanged: syncFresh()
    onPanelShownChanged: syncFresh()
    onAgTreeChanged: syncFresh()

    // An agent running again is in the live tree: its finished copy is not listed beside it (one node
    // per id, so a picked id opens one node's details)
    function syncFresh() {
        const running = new Set(flatten(agTree, 0).map(r => r.node.id));
        const fresh = agFreshLive.filter(n => !running.has(n.id));
        if (!panelShown) {
            agFresh = fresh;
            return;
        }
        const live = agFreshLive.map(n => n.id);
        const kept = agFresh.filter(n => live.indexOf(n.id) < 0 && !running.has(n.id));
        agFresh = kept.length ? fresh.concat(kept) : fresh;
    }
    readonly property int agRunning: ag ? (ag.running_count || 0) : 0
    readonly property string helperPath: Qt.resolvedUrl("helper/kotabar.py").toString().replace("file://", "")

    // Panel: two columns of cards (wide and short rather than one tall column; it must not cover
    // the screen). Sized in theme units, as in Dux's own plugin examples; the width stays fixed.
    readonly property bool hasAgents: agTree.length + agFresh.length > 0
    readonly property real columnWidth: Theme.listItemHeight * 7
    readonly property real cardWidth: columnWidth - PopoutMetrics.contentPadding * 2
    popoutWidth: columnWidth + cardWidth + Theme.spacingM
    // Every tab has the Pano's size: at least this tall, taller only if the Pano's left column needs it
    readonly property real minPageHeight: Theme.listItemHeight * 7
    // Each Pano limit card shows one account's limits: the one picked for it in edit mode (panoAccounts),
    // else the Claude account in the default folder (else the first one shown). A picked account that is
    // gone falls back to that rule.
    function panoProviderFor(cardId) {
        const a = (panoAccounts || {})[cardId] || "";
        return (a !== "" ? (providers || []).find(p => accountId(p) === a) : null) || panoDefaultProvider;
    }
    // The Pano's account as the other tabs see it: the first limit card's (the default rule without one)
    readonly property var panoProvider: panoProviderFor((panoLayout || []).find(id => isPanoLimit(id)) || "limit")
    // The default rule alone. The panel's height is measured with this account's card whichever account
    // the Pano shows, so picking another account never resizes the panel.
    readonly property var panoDefaultProvider: {
        const ps = providers || [];
        return ps.find(p => p.id === "claude" && p.account && p.account.default)
            || ps.find(p => p.id === "claude") || ps[0] || null;
    }
    popoutHeight: Theme.listItemHeight * 9      // until the content is built; then it follows the content

    // Tick every second while an agent runs (duration counts "9 s, 10 s…"); 15 s is enough otherwise
    Timer {
        interval: root.agRunning > 0 ? 1000 : 15000
        running: true
        repeat: true
        onTriggered: root.now = Date.now()
    }

    // ---------- helpers ----------

    function fmtTokens(n) {
        if (n === null || n === undefined)
            return "";
        let v = String(n);
        if (n >= 1000000)
            v = (n / 1000000).toFixed(n >= 10000000 ? 0 : 1) + "M";
        else if (n >= 1000)
            v = Math.round(n / 1000) + "k";
        return I18n.trFor("kotaBar", "%1 tokens").arg(v);
    }

    function fmtDur(sec) {
        if (sec === null || sec === undefined || sec < 0)
            return "";
        const m = Math.floor(sec / 60);
        if (m < 1)
            return I18n.trFor("kotaBar", "%1 s").arg(Math.max(1, Math.round(sec)));
        if (m < 60)
            return I18n.trFor("kotaBar", "%1 min").arg(m);
        return I18n.trFor("kotaBar", "%1 h %2 min").arg(Math.floor(m / 60)).arg(m % 60);
    }

    // A running agent's duration is counted live here from its start (now ticks every second; the
    // helper does not send durations for running agents); a finished agent's is fixed.
    function agentDur(n) {
        if (n.status === "done")
            return fmtDur(n.duration_seconds);
        const t = Date.parse(n.started_at);
        return isNaN(t) ? "" : fmtDur((now - t) / 1000);
    }

    function shortModel(n) {
        const l = n.model_label || n.model || "";
        if (l.indexOf("GPT-") === 0) {
            const parts = l.split(" ");
            return parts.length > 1 ? parts.slice(1).join(" ") : l;
        }
        return l.split(" ")[0] || (n.kind === "codex" ? "Codex" : "Claude");
    }

    // A node's caption in the agent space: which account and model it is ("main Sonnet 5.5"); a provider
    // with one followed account needs no account name ("GPT-6.2 Astra"). No effort. The task shows in the details card.
    function nodeCaption(n) {
        const codex = n.kind === "codex";
        const many = providers.filter(p => (p.id === "codex") === codex).length > 1;
        return (many ? nodeAccountName(n) + " " : "") + (n.model_label || shortModel(n));
    }

    function agentLogo(n) {
        return logoFor(n.kind === "codex" ? "codex" : "claude");
    }

    // Flatten the tree into rows: [{node, depth}]
    function flatten(nodes, depth) {
        let out = [];
        for (const n of nodes || []) {
            out.push({ "node": n, "depth": depth });
            out = out.concat(flatten(n.children, depth + 1));
        }
        return out;
    }

    function runningNodes() {
        return flatten(agTree, 0).map(r => r.node).filter(n => n.status === "running" || n.status === "waiting");
    }

    // Accounts: with more than one account of a provider, each account's logo, card and agents take
    // the account's color (one of Dux's accent slots, chosen in the settings). With one account the
    // look stays as it always was.
    function accent(slot) {
        const a = Theme.accents ? Theme.accents[slot] : null;
        return a ? a.container : Theme.primary;
    }
    function accountId(p) {
        return p && p.account ? p.account.id : (p ? p.id : "");
    }
    function multiAccount(providerId) {
        return providers.filter(p => p.id === providerId).length > 1;
    }
    function provTint(p) {
        return p && p.account && multiAccount(p.id) ? accent(p.account.color) : null;
    }
    function provTitle(p) {
        if (!p.account || !multiAccount(p.id) || p.account.name === p.name)
            return p.name;
        return p.account.name + "  ·  " + p.name;
    }
    // A Claude node always knows its account (the session file's folder); an older state without one
    // means the default. A Codex worker's account is its log's folder: until the log is found, or for a
    // folder no account follows, it is unknown ("") and is not put on any account.
    function nodeAccount(n) {
        return n.account || (n.kind === "codex" ? "" : "claude");
    }
    function nodeAccountKnown(n) {
        const id = n ? nodeAccount(n) : "";
        return id !== "" && providers.some(x => accountId(x) === id);
    }
    function agentTint(n) {
        const p = providers.find(x => accountId(x) === nodeAccount(n));
        return provTint(p);
    }
    // Does this account have a running agent: its bar logo pulses
    function accountBusy(p) {
        const id = accountId(p);
        return runningNodes().some(n => nodeAccount(n) === id);
    }

    // Does this provider (claude / codex) have a running agent
    function providerBusy(id) {
        return runningNodes().some(n => (n.kind === "codex") === (id === "codex"));
    }

    function providerShown(id) {
        return shownProviders().some(p => p.id === id);
    }

    // Bar counter: single agent → "Opus · 7 min"; orchestrator + workers → "1+4"; workers only → "4".
    // A Claude session under another session (an orchestration worker) is a worker, not a lead.
    function agentCountText(running) {
        if (running.length === 1)
            return shortModel(running[0]) + " · " + agentDur(running[0]);
        const leads = running.filter(n => n.kind === "claude" && !n.parent).length;
        const workers = running.length - leads;
        return leads > 0 && workers > 0 ? leads + "+" + workers : String(running.length);
    }

    // Column and Row place their children lazily, just before the next frame. Dux reads the popout's
    // height as it opens, so on a first open the panel started short and grew a moment later: Dux
    // then hides the shadow while resizing and the panel blinked. Laying out every positioner at once
    // when the content is built (innermost first) gives Dux the final height before it opens.
    function settleLayout(item) {
        for (let i = 0; i < item.children.length; i++)
            settleLayout(item.children[i]);
        if (typeof item.forceLayout === "function")
            item.forceLayout();
    }

    function markSeen() {
        if (agFreshLive.length > 0)
            Proc.runCommand("kotaBar.seen", ["python3", "-I", helperPath, "seen"], () => {}, 0, 10000, root);
    }

    // The bar shows only the 5-hour window; weekly lives in the panel. Exception: past the critical
    // threshold the weekly one shows on the bar too (5-hour can look empty while weekly is full).
    // Without any 5-hour window (weekly-only plans) the weekly one is shown.
    function barWindows(p) {
        if (!p || !p.windows)
            return [];
        const known = p.windows.filter(w => w.percent !== null && w.percent !== undefined);
        const session = known.filter(w => w.id === "session");
        const weekly = known.filter(w => w.id === "weekly");
        if (session.length === 0)
            return weekly;
        return session.concat(weekly.filter(w => w.percent >= critAt));
    }

    function shownProviders() {
        return providers.filter(p => barWindows(p).length > 0);
    }

    function levelColor(p, w, normal) {
        if (!w || w.percent === null || w.percent === undefined)
            return Theme.surfaceVariantText;
        // Staleness is per window: a provider can be fresh while one of its windows is old
        if (w.stale === undefined ? (p && p.stale) : w.stale)
            return Theme.surfaceVariantText;
        if ((p && p.limit_reached && w.percent >= 95) || w.percent >= critAt)
            return Theme.error;
        if (w.percent >= warnAt)
            return Theme.warning;
        return normal;
    }

    function untilText(iso) {
        const t = Date.parse(iso);
        if (isNaN(t))
            return "";
        let m = Math.max(0, Math.round((t - now) / 60000));
        const d = Math.floor(m / 1440);
        m -= d * 1440;
        const h = Math.floor(m / 60);
        m -= h * 60;
        if (d > 0)
            return I18n.trFor("kotaBar", "%1 d %2 h").arg(d).arg(h);
        if (h > 0)
            return I18n.trFor("kotaBar", "%1 h %2 min").arg(h).arg(m);
        return I18n.trFor("kotaBar", "%1 min").arg(m);
    }

    function clockText(iso) {
        const t = new Date(Date.parse(iso));
        if (isNaN(t.getTime()))
            return "";
        const hm = Qt.formatTime(t, "HH:mm");
        return t.toDateString() === new Date(now).toDateString() ? hm : I18n.locale().dayName(t.getDay(), Locale.ShortFormat) + " " + hm;
    }

    function ageText(p) {
        return p ? agoText(p.measured_at, p.stale) : "";
    }

    // The reading age is only shown after 10 min; no text for a fresh value
    readonly property int ageShowMinutes: 10

    function agoText(measuredAt, stale) {
        const t = Date.parse(measuredAt || "");
        if (isNaN(t))
            return "";
        const m = (now - t) / 60000;
        if (m < ageShowMinutes)
            return "";
        let s;
        if (m < 60)
            s = I18n.trFor("kotaBar", "%1 min ago").arg(Math.round(m));
        else if (m < 1440)
            s = I18n.trFor("kotaBar", "%1 h ago").arg(Math.round(m / 60));
        else
            s = I18n.trFor("kotaBar", "%1 d ago").arg(Math.round(m / 1440));
        return stale ? I18n.trFor("kotaBar", "last known · %1").arg(s) : s;
    }

    function windowLabel(w) {
        if (!w || !w.id)
            return "";
        if (w.id === "session")
            return I18n.trFor("kotaBar", "5-hour");
        if (w.id === "weekly")
            return I18n.trFor("kotaBar", "Weekly");
        if (w.id.indexOf("weekly:") === 0)
            return I18n.trFor("kotaBar", "Weekly · %1").arg(w.label);
        return spanText(w);
    }

    // Window length ("5 hours", "7 days"); the helper's short label is only a fallback
    function spanText(w) {
        const s = w.window_seconds;
        if (!s)
            return w.label || "";
        const h = Math.round(s / 3600);
        return h % 24 === 0 ? I18n.trFor("kotaBar", "%1 days").arg(h / 24) : I18n.trFor("kotaBar", "%1 hours").arg(h);
    }

    function windowDetail(w, p) {
        if (w.reset_passed)
            return I18n.trFor("kotaBar", "Reset · waiting for a new value");
        // If the provider is fresh but this window is old (e.g. a model-specific weekly that only the
        // API returns), the age is shown on the window itself
        const own = w.stale && !(p && p.stale) ? agoText(w.measured_at, true) : "";
        let s;
        if (w.not_started)
            s = I18n.trFor("kotaBar", "Not used · the %1 window starts on first use").arg(spanText(w));
        else if (w.resets_at)
            s = untilText(w.resets_at) + "  →  " + clockText(w.resets_at);  // time left → reset time
        else
            s = "";
        return own && s ? own + " · " + s : own + s;
    }

    // Error text is translated by its code; unknown codes fall back to the helper's (English) text
    function errorText(p) {
        const e = p ? p.error : null;
        if (!e)
            return "";
        const claude = p.id === "claude";
        switch (e.code) {
        case "needs_auth":
            return claude ? I18n.trFor("kotaBar", "Claude login is invalid. Run `claude` in a terminal and log in once.") : I18n.trFor("kotaBar", "Codex login is invalid. Run `codex` in a terminal and log in once.");
        case "token_expired":
            return I18n.trFor("kotaBar", "Claude login expired and could not be refreshed. Open `claude` in a terminal once.");
        case "no_cli":
            return I18n.trFor("kotaBar", "Claude login expired; the `claude` command needed to refresh it was not found.");
        case "rate_limited":
            return claude ? I18n.trFor("kotaBar", "The Claude usage server is rate limiting requests; waiting.") : I18n.trFor("kotaBar", "The Codex usage server is rate limiting requests; waiting.");
        case "forbidden":
            return I18n.trFor("kotaBar", "The Claude usage server denied access (403).");
        case "network":
            return claude ? I18n.trFor("kotaBar", "Could not reach the Claude usage server.") : I18n.trFor("kotaBar", "Could not reach the Codex usage server.");
        case "bad_response":
            return claude ? I18n.trFor("kotaBar", "Could not parse the Claude usage response.") : I18n.trFor("kotaBar", "Could not parse the Codex usage response.");
        case "auth_unreadable":
            return I18n.trFor("kotaBar", "Codex login file could not be read.");
        default:
            return e.message || "";
        }
    }

    function logoFor(id) {
        return iconDir + (id === "claude" ? "anthropic.svg" : "openai.png");
    }

    // ---------- small pieces ----------

    // Percentage: briefly glows green when it rises, then eases back to its normal color.
    component Pct: NumericText {
        id: pct
        property int value: -1
        property color baseColor: Theme.widgetTextColor
        property int _prev: -1

        text: value < 0 ? "" : value + "%"
        color: baseColor

        StyledText {
            id: glow
            anchors.fill: parent
            text: pct.text
            font: pct.font
            horizontalAlignment: pct.horizontalAlignment
            verticalAlignment: pct.verticalAlignment
            color: Theme.success
            opacity: 0
        }
        SequentialAnimation {
            id: flashAnim
            NumberAnimation {
                target: glow
                property: "opacity"
                to: 1
                duration: Theme.expressiveDurations["expressiveEffects"]
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveEffects
            }
            PauseAnimation {
                duration: Theme.mediumDuration
            }
            NumberAnimation {
                target: glow
                property: "opacity"
                to: 0
                duration: Theme.expressiveDurations["expressiveSlowSpatial"]
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveSlowEffects
            }
        }

        onValueChanged: {
            if (_prev >= 0 && value > _prev)
                flashAnim.restart();
            _prev = value;
        }
    }

    component Logo: DSVGIcon {
        id: logo
        property string which
        // While that provider's agent runs, the logo gently pulses in the theme's accent color
        property bool pulsing: false
        property var tint: null            // the account's color when a provider has several accounts
        source: root.logoFor(which)
        colorOverride: tint ? tint : (pulsing ? Theme.primary : Theme.widgetIconColor)
        asynchronous: false

        SequentialAnimation on opacity {
            running: logo.pulsing
            loops: Animation.Infinite
            onRunningChanged: if (!running) logo.opacity = 1
            NumberAnimation {
                to: 0.45
                duration: Theme.expressiveDurations["expressiveSlowSpatial"] * 2
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveSlowEffects
            }
            NumberAnimation {
                to: 1
                duration: Theme.expressiveDurations["expressiveSlowSpatial"] * 2
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveSlowEffects
            }
        }
    }

    component Dot: StyledText {
        text: "·"
        color: Theme.widgetInactiveIconColor
    }

    // Edit mode outline around a movable card, as Dux's DGridEditChrome draws it (tinted while dragged)
    component EditOutline: Rectangle {
        property bool dragging: false
        anchors.fill: parent
        radius: Theme.cornerRadius
        color: dragging ? Theme.withAlpha(Theme.primary, Theme.stateLayerDrag) : "transparent"
        border.color: Theme.primary
        border.width: Theme.outlineWidthFocused
        visible: root.editMode
    }

    // ---------- bar pill ----------

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingS

            // No data yet (first seconds after startup) or no provider is logged in
            DIcon {
                visible: root.shownProviders().length === 0
                name: "data_usage"
                size: root.iconSize
                color: Theme.widgetInactiveIconColor
                anchors.verticalCenter: parent.verticalCenter
            }

            // The model is a count and data is read by index: with an array model every new state (a
            // percentage change) would destroy and rebuild the delegates, resetting the glow and the logo
            // pulse (measured 2026-12-01: over 5 updates the array model created 6 times, the count model once).
            Repeater {
                model: root.shownProviders().length

                Row {
                    id: group
                    required property int index
                    readonly property var prov: root.shownProviders()[index] || null
                    readonly property var wins: root.barWindows(prov)
                    spacing: Theme.spacingXS
                    anchors.verticalCenter: parent.verticalCenter

                    Logo {
                        which: group.prov ? group.prov.id : ""
                        tint: root.provTint(group.prov)
                        pulsing: root.agRunning > 0 && !!group.prov && root.accountBusy(group.prov)
                        size: root.iconSize
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Repeater {
                        model: group.wins.length

                        Row {
                            id: cell
                            required property int index
                            readonly property var win: group.wins[index] || null
                            spacing: Theme.spacingXS
                            anchors.verticalCenter: parent.verticalCenter

                            Dot {
                                visible: cell.index > 0
                                font.pixelSize: root.textSize
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            Pct {
                                value: cell.win ? Math.round(cell.win.percent) : -1
                                baseColor: root.levelColor(group.prov, cell.win, Theme.widgetTextColor)
                                font.pixelSize: root.textSize
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }
                }
            }

            // Running agents: hidden when there are none. No separate icon; the provider's logo pulses.
            Row {
                id: agentChip
                visible: root.agRunning > 0
                readonly property var running: root.runningNodes()
                spacing: Theme.spacingXS
                anchors.verticalCenter: parent.verticalCenter

                // If the agent's provider is not on the bar (e.g. its quota is disabled), its logo pulses here
                Repeater {
                    model: ["claude", "codex"].filter(id => root.providerBusy(id) && !root.providerShown(id))
                    Logo {
                        required property string modelData
                        which: modelData
                        pulsing: true
                        size: root.iconSize
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
                StyledText {
                    text: root.agentCountText(agentChip.running)
                    font.pixelSize: root.textSize
                    color: Theme.widgetTextColor
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }

    verticalBarPill: Component {
        Column {
            spacing: Theme.spacingXS

            DIcon {
                visible: root.shownProviders().length === 0
                name: "data_usage"
                size: root.iconSize
                color: Theme.widgetInactiveIconColor
                anchors.horizontalCenter: parent.horizontalCenter
            }

            Repeater {
                model: root.shownProviders().length     // count: as in the horizontal bar, delegates update in place

                Column {
                    id: vgroup
                    required property int index
                    readonly property var prov: root.shownProviders()[index] || null
                    readonly property var wins: root.barWindows(prov)
                    spacing: 0
                    anchors.horizontalCenter: parent.horizontalCenter

                    Logo {
                        which: vgroup.prov ? vgroup.prov.id : ""
                        tint: root.provTint(vgroup.prov)
                        pulsing: root.agRunning > 0 && !!vgroup.prov && root.accountBusy(vgroup.prov)
                        size: root.iconSize
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    // As in the horizontal bar: 5-hour + weekly if critical, stacked
                    Repeater {
                        model: vgroup.wins.length
                        Pct {
                            required property int index
                            readonly property var win: vgroup.wins[index] || null
                            value: win ? Math.round(win.percent) : -1
                            baseColor: root.levelColor(vgroup.prov, win, Theme.widgetTextColor)
                            font.pixelSize: root.textSize
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                    }
                }
            }
        }
    }

    // ---------- detail panel ----------

    component WindowRow: Column {
        id: wr
        property var provider
        property var win
        property bool showPace: false       // the Limit tab: ⇡ when well ahead of a pace that lasts to the reset
        property bool compact: false        // no detail line (many accounts)
        property bool showLabel: true       // the Limit table names its columns once, above the rows
        property bool wrapDetail: false     // the Limit table's cells: a long detail wraps inside the cell
        readonly property bool known: win && win.percent !== null && win.percent !== undefined
        readonly property var pace: showPace && known && !(provider && provider.stale) && !win.stale ? root.paceDelta(win) : null

        width: parent ? parent.width : 0
        spacing: Theme.spacingXS

        Item {
            width: parent.width
            height: Math.max(label.implicitHeight, value.implicitHeight)
            StyledText {
                id: label
                visible: wr.showLabel
                text: root.windowLabel(wr.win)
                font.pixelSize: Theme.fontSizeMedium
                color: Theme.surfaceText
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
            }
            StyledText {
                visible: wr.pace !== null && wr.pace >= 10
                text: "⇡" + Math.round(wr.pace || 0)
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.warning
                anchors.right: value.left
                anchors.rightMargin: Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
            }
            Pct {
                id: value
                value: wr.known ? Math.round(wr.win.percent) : -1
                baseColor: root.levelColor(wr.provider, wr.win, Theme.primary)
                font.pixelSize: Theme.fontSizeLarge
                font.weight: Font.Medium
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        // Linear progress bar: round-capped track + fill.
        Item {
            width: parent.width
            height: Theme.spacingXS + Theme.spacingXXS

            StyledRect {
                anchors.fill: parent
                radius: height / 2
                color: Theme.withAlpha(Theme.surfaceVariantText, 0.18)
            }
            StyledRect {
                height: parent.height
                radius: height / 2
                width: wr.known && wr.win.percent > 0 ? Math.max(height, parent.width * Math.min(100, wr.win.percent) / 100) : 0
                color: root.levelColor(wr.provider, wr.win, Theme.primary)
                Behavior on width {
                    NumberAnimation {
                        duration: Theme.expressiveDurations["expressiveDefaultSpatial"]
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: Theme.expressiveCurves.expressiveEffects
                    }
                }
            }
        }

        StyledText {
            visible: text !== "" && !wr.compact
            width: wr.wrapDetail ? parent.width : implicitWidth
            wrapMode: wr.wrapDetail ? Text.WordWrap : Text.NoWrap
            text: root.windowDetail(wr.win, wr.provider)
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }
    }

    // ---------- Claude Code usage grid ----------
    // One page = one billing period, 5×7, no labels: the first row starts on the first day of the
    // period; the extra squares at the end are the first days of the next period (dimmed). Arrows on
    // both sides of the card (the same DActionButton as the Dux calendar's month switch) move to the
    // previous / next period; it opens on the current one. Color = that day's Claude Code activity,
    // in quartiles of your own days as on GitHub. Source: Claude Code session logs (activity.py);
    // the math lives in the helper (grid.py).
    //
    // State arrives every few seconds (agent durations). The grid only updates when its content
    // changes; pages and squares are built from counts: new data does not recreate squares, an open
    // tooltip stays open, color changes are animated.
    property var claudeGrid: null
    property string claudeGridKey: ""

    function syncGrid() {
        const g = state && state.usage_grid ? state.usage_grid : null;
        const key = g ? JSON.stringify(g) : "";
        if (key !== claudeGridKey) {
            claudeGridKey = key;
            claudeGrid = g;
        }
    }
    onStateChanged: syncGrid()
    Component.onCompleted: {
        syncGrid();
        syncFresh();
    }

    // A used day's brightness is proportional to its share of the period's busiest day (`share` 0–1):
    // the opacity of the primary color runs from gridAlphaMin (the least used day stays visible next
    // to an empty one) to gridAlphaMax (the busiest; not the full primary color, as GitHub's top level
    // is not neon either). Empty days use Dux's state layer opacity.
    readonly property real gridAlphaMin: 0.2
    readonly property real gridAlphaMax: 0.9

    // Not used (including days without a subscription) = empty square; no record and future are dimmer.
    function gridFill(c) {
        if (!c)
            return "transparent";
        switch (c.state) {
        case "used":
            return Theme.withAlpha(Theme.primary, gridAlphaMin + (gridAlphaMax - gridAlphaMin) * Math.max(0, Math.min(1, c.share || 0)));
        case "idle":
            return Theme.withAlpha(Theme.surfaceText, Theme.stateLayerHover);
        default:            // norecord, future
            return Theme.withAlpha(Theme.surfaceText, Theme.stateLayerHover / 2);
        }
    }

    function gridTip(c) {
        if (!c)
            return "";
        const p = c.date.split("-");
        const d = new Date(+p[0], +p[1] - 1, +p[2]);
        // The date format is translatable too (English "Tuesday, December 8", Turkish "8 Aralık Salı");
        // month and day names come from Dux's date locale
        const head = d.toLocaleDateString(I18n.locale(), I18n.trFor("kotaBar", "dddd, MMMM d"));
        switch (c.state) {
        case "used":
            return head + " · " + (c.partial ? I18n.trFor("kotaBar", "at least %1").arg(fmtTokens(c.tokens)) : fmtTokens(c.tokens));
        case "idle":
            return head + " · " + I18n.trFor("kotaBar", "not used");
        case "norecord":
            return head + " · " + I18n.trFor("kotaBar", "no record");
        default:
            return head;
        }
    }

    // The usage card's square size and natural height, shared by the card and by the Pano, which sizes
    // the panel from the default layout whatever the layout shown
    readonly property real usageGap: Theme.spacingXS
    readonly property real usagePad: Theme.spacingXS     // keep the square that grows on hover from being clipped
    readonly property real usageNav: Theme.buttonHeightXS
    function usageHead(navOnTop) {
        return navOnTop ? usageNav + Theme.spacingS : 0;
    }
    function usageCellSize(width, cellMax, maxGridHeight, navOnTop) {
        const sideNav = navOnTop ? 0 : (usageNav + Theme.spacingS) * 2;
        return Math.max(0, Math.min(cellMax, Math.floor((maxGridHeight - usageHead(navOnTop) - usagePad * 2 - usageGap * 4) / 5),
            Math.floor((width - Theme.spacingM * 2 - sideNav - usagePad * 2 - usageGap * 6) / 7)));
    }
    function usageHeight(cell, navOnTop) {
        return cell * 5 + usageGap * 4 + usagePad * 2 + usageHead(navOnTop) + Theme.spacingM * 2;
    }
    // The smallest square that still reads as a day (Dux's medium spacing), and the Pano card around it
    readonly property real usageMinCell: Theme.spacingM
    readonly property real usageMinHeight: usageHeight(usageMinCell, false)

    component UsageCard: StyledRect {
        id: uc
        readonly property real gap: root.usageGap
        readonly property real pad: root.usagePad
        readonly property real navSize: root.usageNav
        property real cellMax: Theme.iconSizeLarge
        property real maxGridHeight: 1e6
        // Usage tab: a day can be clicked; the chosen one gets a ring
        property bool selectable: false
        property string selectedDate: ""
        signal daySelected(var cell)
        // Pano: holding a day (as anywhere on the card) enters edit mode, and the same press then moves
        // the card: the day keeps the press, so it reports where the pointer goes (scene coordinates)
        property bool holdToEdit: false
        signal held(point scenePos)
        signal holdMoved(point scenePos)
        signal holdReleased
        signal holdCanceled
        readonly property int shownPage: pager.currentIndex
        // Usage tab: the arrows sit above the grid with the period's dates, so the squares get the width
        property bool navOnTop: false
        readonly property real headHeight: root.usageHead(navOnTop)
        readonly property real cell: root.usageCellSize(width, cellMax, maxGridHeight, navOnTop)
        readonly property int pageCount: root.claudeGrid && root.claudeGrid.pages ? root.claudeGrid.pages.length : 0
        readonly property int currentPage: root.claudeGrid ? root.claudeGrid.current_page : 0
        property bool ready: false

        width: parent ? parent.width : 0
        height: root.usageHeight(cell, navOnTop)
        radius: Theme.cornerRadius
        color: Theme.chipSurface

        StyledText {
            visible: uc.navOnTop
            x: pager.x + uc.pad
            y: Theme.spacingM + (uc.navSize - height) / 2
            readonly property var pg: root.claudeGrid && root.claudeGrid.pages ? root.claudeGrid.pages[pager.currentIndex] : null
            readonly property var st: root.periodStats(pager.currentIndex)
            text: st ? root.longDate(st.start, "d MMM") + " – " + root.longDate(st.end, "d MMM") : ""
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Font.Medium
            color: Theme.surfaceText
        }

        // On open (and when a new period starts) show the current period; the first move is not animated.
        function showCurrent() {
            pager.currentIndex = Math.max(0, Math.min(uc.pageCount - 1, uc.currentPage));
            pager.positionViewAtIndex(pager.currentIndex, ListView.Beginning);
        }
        Component.onCompleted: {
            showCurrent();
            Qt.callLater(() => uc.ready = true);
        }
        // Deferred: the page count can change while the arrows' `enabled` binding is evaluated; changing
        // currentIndex at the same time created a binding loop (seen in the shell log).
        onCurrentPageChanged: Qt.callLater(uc.showCurrent)
        onPageCountChanged: Qt.callLater(uc.showCurrent)

        DActionButton {
            x: uc.navOnTop ? pager.x + pager.width - uc.pad - uc.navSize * 2 - Theme.spacingXS : pager.x - Theme.spacingS - uc.navSize
            y: uc.navOnTop ? Theme.spacingM : pager.y + (pager.height - uc.navSize) / 2
            buttonSize: uc.navSize
            iconSize: Theme.iconSizeSmall
            iconName: "chevron_left"
            iconColor: Theme.onSurfaceVariant
            enabled: pager.currentIndex > 0
            onClicked: pager.decrementCurrentIndex()
        }

        DListView {
            id: pager
            x: (uc.width - width) / 2
            y: uc.headHeight + (uc.height - uc.headHeight - height) / 2
            width: uc.cell * 7 + uc.gap * 6 + uc.pad * 2
            height: uc.cell * 5 + uc.gap * 4 + uc.pad * 2
            orientation: ListView.Horizontal
            snapMode: ListView.SnapOneItem
            highlightRangeMode: ListView.StrictlyEnforceRange
            preferredHighlightBegin: 0
            preferredHighlightEnd: width
            highlightMoveVelocity: -1
            highlightMoveDuration: uc.ready ? Theme.expressiveDurations["expressiveDefaultSpatial"] : 0
            interactive: false       // only the arrows switch pages: no half-scrolled page
            wheelEnabled: false      // the wheel scrolls the panel, not the pages
            showScrollBar: false
            fadeEdges: false
            clip: true
            model: uc.pageCount

            delegate: Item {
                id: pageItem
                required property int index
                readonly property var page: root.claudeGrid && root.claudeGrid.pages ? root.claudeGrid.pages[index] : null
                width: pager.width
                height: pager.height

                Grid {
                    x: uc.pad
                    y: uc.pad
                    columns: 7
                    spacing: uc.gap

                    Repeater {
                        model: 35

                        StyledRect {
                            id: sq
                            required property int index
                            readonly property var c: pageItem.page && pageItem.page.cells ? pageItem.page.cells[index] || null : null

                            width: uc.cell
                            height: uc.cell
                            radius: Math.min(Theme.cornerRadiusS, uc.cell / 2)
                            color: root.gridFill(c)
                            opacity: c && !c.in_period ? 0.5 : 1     // days of the next period
                            scale: hover.containsMouse ? 1.12 : 1

                            Behavior on color {
                                ColorAnimation {
                                    duration: Theme.expressiveDurations["expressiveEffects"]
                                    easing.type: Easing.BezierSpline
                                    easing.bezierCurve: Theme.expressiveCurves.expressiveEffects
                                }
                            }
                            Behavior on scale {
                                NumberAnimation {
                                    duration: Theme.expressiveDurations["expressiveFastSpatial"]
                                    easing.type: Easing.BezierSpline
                                    easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
                                }
                            }

                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: -Theme.outlineWidthFocused * 2
                                visible: uc.selectable && sq.c !== null && sq.c.date === uc.selectedDate
                                radius: parent.radius + Theme.outlineWidthFocused * 2
                                color: "transparent"
                                border.width: Theme.outlineWidthFocused
                                border.color: Theme.primary
                            }

                            StateLayer {
                                id: hover
                                property bool holding: false    // held into edit mode: this press now moves the card
                                stateColor: Theme.surfaceText
                                cursorShape: uc.selectable && sq.c && sq.c.state !== "future" ? Qt.PointingHandCursor : Qt.ArrowCursor
                                tooltipText: uc.selectable ? null : root.gridTip(sq.c)
                                tooltipSide: "top"
                                preventStealing: holding
                                onClicked: if (uc.selectable && sq.c && sq.c.state !== "future") uc.daySelected(sq.c)
                                // Elsewhere a long press stays a click (accepted = false lets it through)
                                onPressAndHold: mouse => {
                                    if (uc.holdToEdit) {
                                        holding = true;
                                        uc.held(mapToItem(null, mouse.x, mouse.y));
                                    } else {
                                        mouse.accepted = false;
                                    }
                                }
                                onPositionChanged: mouse => {
                                    if (holding && pressed)
                                        uc.holdMoved(mapToItem(null, mouse.x, mouse.y));
                                }
                                onReleased: if (holding) {
                                    holding = false;
                                    uc.holdReleased();
                                }
                                onCanceled: if (holding) {
                                    holding = false;
                                    uc.holdCanceled();
                                }
                            }
                        }
                    }
                }
            }
        }

        DActionButton {
            x: uc.navOnTop ? pager.x + pager.width - uc.pad - uc.navSize : pager.x + pager.width + Theme.spacingS
            y: uc.navOnTop ? Theme.spacingM : pager.y + (pager.height - uc.navSize) / 2
            buttonSize: uc.navSize
            iconSize: Theme.iconSizeSmall
            iconName: "chevron_right"
            iconColor: Theme.onSurfaceVariant
            enabled: pager.currentIndex < uc.pageCount - 1
            onClicked: pager.incrementCurrentIndex()
        }
    }

    component ProviderCard: StyledRect {
        id: card
        property var p
        // Pano edit mode: the age gives way to the account picker, the title to the hide button
        property bool editing: false
        property real headInset: 0
        // A short Pano slot: the window rows drop their detail line so the card fits its box
        property bool compactRows: false
        readonly property real naturalHeight: col.implicitHeight + Theme.spacingM * 2
        readonly property real titleHeight: titleItem.height

        width: parent ? parent.width : 0
        height: naturalHeight
        radius: Theme.cornerRadius
        color: Theme.chipSurface

        Column {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingM
            spacing: Theme.spacingM

            Item {
                id: titleItem
                width: parent.width
                height: titleRow.implicitHeight

                Row {
                    id: titleRow
                    spacing: Theme.spacingS
                    anchors.left: parent.left
                    anchors.leftMargin: card.headInset
                    anchors.verticalCenter: parent.verticalCenter

                    DSVGIcon {
                        source: root.logoFor(card.p.id)
                        size: Theme.iconSizeSmall
                        colorOverride: root.provTint(card.p) || Theme.primary
                        asynchronous: false
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    StyledText {
                        text: root.provTitle(card.p) + (card.p.plan ? "  ·  " + card.p.plan : "")
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Medium
                        color: Theme.surfaceText
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
                StyledText {
                    visible: !card.editing
                    text: root.ageText(card.p)
                    font.pixelSize: Theme.fontSizeSmall
                    color: card.p.stale ? Theme.warning : Theme.surfaceVariantText
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Row {
                visible: !!card.p.limit_reached
                spacing: Theme.spacingS
                DIcon {
                    name: "block"
                    size: Theme.iconSizeSmall
                    color: Theme.error
                    anchors.verticalCenter: parent.verticalCenter
                }
                StyledText {
                    text: I18n.trFor("kotaBar", "Limit reached")
                    font.pixelSize: Theme.fontSizeMedium
                    color: Theme.error
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // Count model: rows (and their bars) update in place on new data; with an array model they
            // would be rebuilt on every update and the bar would replay its fill-from-empty animation.
            Repeater {
                model: card.p.windows ? card.p.windows.length : 0
                WindowRow {
                    required property int index
                    provider: card.p
                    win: (card.p.windows && card.p.windows[index]) || ({})
                    compact: card.compactRows
                }
            }

            StyledText {
                visible: !!card.p.error && (card.p.stale || !(card.p.windows && card.p.windows.length))
                width: parent.width
                wrapMode: Text.WordWrap
                text: root.errorText(card.p)
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }

            Row {
                visible: (card.p.reset_credits || 0) > 0
                spacing: Theme.spacingS
                DIcon {
                    name: "restart_alt"
                    size: Theme.iconSizeSmall
                    color: Theme.primary
                    anchors.verticalCenter: parent.verticalCenter
                }
                StyledText {
                    text: I18n.trFor("kotaBar", "%1 full reset credits").arg(card.p.reset_credits || 0)
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.surfaceText
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }

    // Single agent row: [└] logo  Model · effort ............ duration · tokens
    //                          name / description (dimmed)
    component AgentRow: Item {
        id: ar
        property var node
        property int depth: 0
        readonly property bool done: node.status === "done"
        readonly property bool waiting: node.status === "waiting"

        width: parent ? parent.width : 0
        height: arCol.implicitHeight

        Row {
            id: arRow
            x: ar.depth * Theme.spacingL
            width: ar.width - x
            spacing: Theme.spacingS

            StyledText {
                visible: ar.depth > 0
                text: "└"
                font.pixelSize: Theme.fontSizeMedium
                color: Theme.surfaceVariantText
            }

            Column {
                id: arCol
                width: arRow.width - (ar.depth > 0 ? Theme.spacingL : 0)
                spacing: 0

                Item {
                    width: parent.width
                    height: Math.max(head.implicitHeight, meta.implicitHeight)

                    Row {
                        id: head
                        spacing: Theme.spacingS
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter

                        DSVGIcon {
                            source: root.agentLogo(ar.node)
                            size: Theme.iconSizeSmall
                            colorOverride: ar.done || !root.nodeAccountKnown(ar.node) ? Theme.surfaceVariantText : (root.agentTint(ar.node) || Theme.primary)
                            asynchronous: false
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        StyledText {
                            text: (ar.node.model_label || ar.node.model || (ar.node.kind === "codex" ? "Codex" : "Claude"))
                                + (ar.node.effort ? " · " + ar.node.effort : "")
                            font.pixelSize: Theme.fontSizeMedium
                            font.weight: Font.Medium
                            color: ar.done ? Theme.surfaceVariantText : Theme.surfaceText
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        DIcon {
                            visible: ar.waiting
                            name: "pending"
                            size: Theme.iconSizeSmall
                            color: Theme.warning
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                    StyledText {
                        id: meta
                        text: [root.agentDur(ar.node), root.fmtTokens(ar.node.tokens)].filter(x => x).join(" · ")
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
                // name / description on the left, the account's name on the right in its color
                Item {
                    visible: arName.text !== "" || arAccount.text !== ""
                    width: parent.width
                    height: Math.max(arName.implicitHeight, arAccount.implicitHeight)
                    StyledText {
                        id: arName
                        width: parent.width - (arAccount.text !== "" ? arAccount.implicitWidth + Theme.spacingS : 0)
                        elide: Text.ElideRight
                        text: ar.waiting ? I18n.trFor("kotaBar", "Awaiting approval") : (ar.node.name || "")
                        font.pixelSize: Theme.fontSizeSmall
                        color: ar.waiting ? Theme.warning : Theme.surfaceVariantText
                    }
                    StyledText {
                        id: arAccount
                        anchors.right: parent.right
                        text: root.nodeAccountName(ar.node)
                        font.pixelSize: Theme.fontSizeSmall
                        color: root.nodeColor(ar.node)
                    }
                }
            }
        }
    }

    component SectionLabel: StyledText {
        font.pixelSize: Theme.fontSizeSmall
        font.weight: Font.Medium
        color: Theme.surfaceVariantText
    }

    // Agent tab's list: a soft highlight behind one row and a click target that opens its details.
    // Sits under the row's content (z: -1) and reaches a little past it, within the row spacing.
    component RowPick: Item {
        id: rp
        property string nodeId
        anchors.fill: parent
        anchors.margins: -Theme.spacingXS
        z: -1

        Rectangle {
            anchors.fill: parent
            radius: Theme.cornerRadiusSmall
            color: Theme.withAlpha(Theme.primary, 0.12)
            visible: root.agentSel === rp.nodeId
        }
        StateLayer {
            anchors.fill: parent
            cornerRadius: Theme.cornerRadiusSmall
            stateColor: Theme.surfaceText
            cursorShape: Qt.PointingHandCursor
            onClicked: root.agentSel = root.agentSel === rp.nodeId ? "" : rp.nodeId
        }
    }

    // Agent card: its height is set by its place (Pano or the Agent tab). It shows as many agents as fit
    // (running first, then recently finished) and counts the rest, so a row is never cut off and nothing
    // scrolls. In the Agent tab its rows can be picked to open their details (both off on the Pano).
    component AgentCard: StyledRect {
        id: agc
        property bool inAgentTab: false
        property bool selectable: false
        property real headInset: 0          // Pano edit mode: room for the hide button
        readonly property var runRows: root.flatten(root.agTree, 0)
        readonly property real rowStep: (probe.item ? probe.item.height : Theme.fontSizeMedium * 3) + Theme.spacingS
        readonly property real room: height - Theme.spacingM * 2 - head.height - more.height - Theme.spacingS * 2
        readonly property int capacity: Math.max(0, Math.floor(room / rowStep))
        readonly property int runShown: Math.min(runRows.length, capacity)
        // the "Recently finished" label takes a row's place
        readonly property int doneShown: Math.min(root.agFresh.length, Math.max(0, capacity - runShown - 1))
        readonly property int hidden: runRows.length - runShown + root.agFresh.length - doneShown
        // The least height that still shows the title and one row (room for exactly one rowStep)
        readonly property real minHeight: Theme.spacingM * 2 + head.height + more.height + Theme.spacingS * 2 + rowStep

        width: parent ? parent.width : 0
        radius: Theme.cornerRadius
        color: Theme.chipSurface
        clip: true

        // Measures the tallest kind of row (with a name: two lines), so no row is ever cut off
        Loader {
            id: probe
            active: agc.runRows.length + root.agFresh.length > 0
            visible: false
            width: parent.width - Theme.spacingM * 2
            sourceComponent: AgentRow {
                node: Object.assign({}, agc.runRows.length > 0 ? agc.runRows[0].node : root.agFresh[0], { "name": "M" })
            }
        }

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Theme.spacingM
            spacing: Theme.spacingS

            Row {
                id: head
                spacing: Theme.spacingS
                leftPadding: agc.headInset
                DIcon {
                    name: "smart_toy"
                    size: Theme.iconSizeSmall
                    color: Theme.primary
                    anchors.verticalCenter: parent.verticalCenter
                }
                StyledText {
                    text: I18n.trFor("kotaBar", "Agents") + (root.agRunning > 0 ? "  ·  " + I18n.trFor("kotaBar", "%1 running").arg(root.agRunning) : "")
                    font.pixelSize: Theme.fontSizeMedium
                    font.weight: Font.Medium
                    color: Theme.surfaceText
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            StyledText {
                visible: agc.runRows.length + root.agFresh.length === 0
                text: I18n.trFor("kotaBar", "No agents running")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }

            Repeater {
                model: agc.runRows.slice(0, agc.runShown)
                AgentRow {
                    id: runRow
                    required property var modelData
                    node: modelData.node
                    depth: modelData.depth
                    RowPick {
                        visible: agc.selectable
                        nodeId: runRow.modelData.node.id
                    }
                }
            }

            SectionLabel {
                visible: agc.doneShown > 0
                text: I18n.trFor("kotaBar", "Recently finished")
            }
            Repeater {
                model: root.agFresh.slice(0, agc.doneShown)
                AgentRow {
                    id: doneRow
                    required property var modelData
                    node: modelData
                    RowPick {
                        visible: agc.selectable
                        nodeId: doneRow.modelData.id
                    }
                }
            }
        }

        StyledText {
            id: more
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingM
            opacity: agc.hidden > 0 ? 1 : 0
            text: (agc.inAgentTab ? I18n.trFor("kotaBar", "+%1 more") : I18n.trFor("kotaBar", "+%1 more in the Agent tab")).arg(agc.hidden)
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }
    }

    // ---------- tabs ----------
    // Pano is always there and is where the panel opens; Support can be turned off in the settings.
    property bool showSupport: readSupport()
    function readSupport() {
        const svc = pluginService || PluginService;
        return svc.loadPluginData(pluginId, "supportTab", true) !== false;
    }
    Connections {
        target: root.pluginService || PluginService
        function onPluginDataChanged(changedId) {
            if (changedId !== root.pluginId)
                return;
            root.showSupport = root.readSupport();
            root.panoLayout = root.readPanoLayout();
            root.panoAccounts = root.readPanoAccounts();
        }
    }

    // ---------- edit mode ----------
    // Pano only. Entered from the tab bar's own pencil (on the Pano) or by holding a card; left with
    // Finish, by closing the panel or by switching tabs. The cards swap places, are added and removed,
    // and each limit card's account is picked. While editing, a card has only Dux's edit chrome (an outline
    // and a remove button, as DGridEditChrome draws them). The layout lives in the plugin's data
    // (PluginService save/loadPluginData).
    property bool editMode: false
    readonly property bool motion: !SettingsData.reduceMotion && Theme.currentAnimationSpeed !== SettingsData.AnimationSpeed.None
    // How far a dragged card is drawn toward the slot it would settle into (0: follows the pointer only)
    readonly property real panoPull: 0.45
    // The one edit-mode motion value with no Dux counterpart: Dux has no scale for a dragged item
    // (Theme only has enter/press scales, pressScale, popupEnterScale…, all below 1). A dragged Pano
    // card is lifted by this much, kept tiny.
    readonly property real editLiftScale: 1.02
    onEditModeChanged: if (!editMode) cancelPanoDrag()

    function saveData(key, value) {
        (pluginService || PluginService).savePluginData(pluginId, key, value);
    }
    function loadData(key, fallback) {
        return (pluginService || PluginService).loadPluginData(pluginId, key, fallback);
    }

    // Pano: the visible cards in order, at most panoMax. Limit cards can be many ("limit", "limit-2"…;
    // the first keeps the old id, so saved layouts still read), the usage ("grid") and agents cards are
    // one each; a usage or agents card not listed is hidden, a limit card not listed does not exist.
    readonly property var panoDefault: ["limit", "grid", "agents"]
    readonly property int panoMax: 4
    readonly property var panoLimitIds: ["limit", "limit-2", "limit-3", "limit-4"]
    readonly property var panoSingles: ["grid", "agents"]
    property var panoLayout: readPanoLayout()
    // Each limit card's account: { cardId: accountId }; a card not listed follows the default rule
    property var panoAccounts: readPanoAccounts()
    readonly property var panoHidden: panoSingles.filter(id => panoLayout.indexOf(id) < 0)
    readonly property bool panoCanAdd: (panoLayout || []).length < panoMax
    function isPanoLimit(id) {
        return typeof id === "string" && id.startsWith("limit");
    }
    function readPanoLayout() {
        const v = loadData("panoLayout", panoDefault);
        const known = panoLimitIds.concat(panoSingles);
        const ids = Array.isArray(v) ? v.filter((id, i) => known.indexOf(id) >= 0 && v.indexOf(id) === i).slice(0, panoMax) : [];
        return ids.length > 0 ? ids : panoDefault;
    }
    // Saved as "panoAccounts". Until that is first saved, the old single "panoAccount" is the "limit"
    // card's account (the first save writes it into the map and clears the old key).
    function readPanoAccounts() {
        const v = loadData("panoAccounts", null);
        const out = {};
        if (v !== null && typeof v === "object" && !Array.isArray(v)) {
            for (const id of panoLimitIds)
                if (typeof v[id] === "string" && v[id] !== "")
                    out[id] = v[id];
            return out;
        }
        const old = loadData("panoAccount", "");
        if (typeof old === "string" && old !== "")
            out["limit"] = old;
        return out;
    }
    function setPanoAccounts(map) {
        panoAccounts = map;
        saveData("panoAccounts", map);
        if (loadData("panoAccount", "") !== "")
            saveData("panoAccount", "");
    }
    function setPanoLayout(ids) {
        if (ids.length === 0 || ids.length > panoMax)
            return;                    // the last card cannot be removed; never more than panoMax
        panoLayout = ids;
        saveData("panoLayout", ids);
    }
    // The remove button: a limit card goes away with its account; the usage and agents cards are hidden
    // (the Add card menu brings them back)
    function removePanoCard(id) {
        if (panoLayout.length <= 1 || panoLayout.indexOf(id) < 0)
            return;
        if (isPanoLimit(id) && id in panoAccounts) {
            const map = Object.assign({}, panoAccounts);
            delete map[id];
            setPanoAccounts(map);
        }
        setPanoLayout(panoLayout.filter(x => x !== id));
    }
    function showPanoCard(id) {
        if (panoCanAdd && panoLayout.indexOf(id) < 0)
            setPanoLayout(panoLayout.concat([id]));
    }
    // A new limit card takes the first free id and the first account (Limit tab order) no other limit
    // card shows; when every account is shown, the default rule
    function addPanoLimit() {
        const id = panoLimitIds.find(x => panoLayout.indexOf(x) < 0);
        if (!panoCanAdd || !id)
            return;
        const shown = panoLayout.filter(x => isPanoLimit(x)).map(x => accountId(panoProviderFor(x)));
        const free = limitIds.find(a => shown.indexOf(a) < 0) || "";
        const map = Object.assign({}, panoAccounts);
        delete map[id];
        if (free !== "")
            map[id] = free;
        setPanoAccounts(map);
        setPanoLayout(panoLayout.concat([id]));
    }
    // The Add card menu's entries (Dux's CcMenu items): a limit card while there is room, and the hidden
    // usage and agents cards
    readonly property var panoAddItems: {
        if (!panoCanAdd)
            return [];
        const items = [{ "label": I18n.trFor("kotaBar", "Limits"), "iconName": "speed", "action": () => root.addPanoLimit() }];
        if (panoHidden.indexOf("grid") >= 0)
            items.push({ "label": I18n.trFor("kotaBar", "Usage"), "iconName": "calendar_view_month", "action": () => root.showPanoCard("grid") });
        if (panoHidden.indexOf("agents") >= 0)
            items.push({ "label": I18n.trFor("kotaBar", "Agents"), "iconName": "smart_toy", "action": () => root.showPanoCard("agents") });
        return items;
    }
    // A limit card's account steps through the accounts in the Limit tab's order (the helper's); the
    // other cards' accounts stay
    function stepPanoAccount(cardId, step) {
        const ids = limitIds;
        if (ids.length === 0)
            return;
        const at = ids.indexOf(accountId(panoProviderFor(cardId)));
        const map = Object.assign({}, panoAccounts);
        map[cardId] = ids[((at < 0 ? 0 : at + step) % ids.length + ids.length) % ids.length];
        setPanoAccounts(map);
    }
    function resetPano() {
        cancelPanoDrag();
        setPanoLayout(panoDefault);
        setPanoAccounts({});
    }

    // Pano drag, as Dux's DEditableGrid: the dragged card follows the pointer (the grab offset kept),
    // the slot under the pointer is the target and shows a placeholder, and the card there already
    // glides into the dragged card's old slot. Dropped, the two swap and the card settles into its new
    // slot, taking that slot's size; dropped outside any other slot (or canceled), it goes back.
    property string panoDragId: ""
    property string panoDropId: ""
    property real panoDragX: 0
    property real panoDragY: 0
    function swapped(ids, a, b) {
        const out = ids.slice();
        const i = out.indexOf(a), j = out.indexOf(b);
        if (i >= 0 && j >= 0) {
            out[i] = b;
            out[j] = a;
        }
        return out;
    }
    // A card has content: a limit card an account, the usage card grid data; the agents card always
    // (it says "No agents running").
    function panoHasContent(id) {
        return isPanoLimit(id) ? panoProviderFor(id) !== null : id === "grid" ? claudeGrid !== null : true;
    }
    // The cards laid out outside edit mode: an empty card is not counted (it would leave a blank half or
    // a blank page). In three cards the left column already gives an empty card no room, so the layout
    // stays as long as the right card and one left card have content. Otherwise the saved cards that
    // have content, in their saved order. A card the user hid never comes back this way: when none of
    // the saved cards has content, the fallback is the default layout without the hidden cards (the
    // saved cards in the default order, shown empty until their data arrives), not the full default
    // layout. The saved layout is never touched. Edit mode lays out the saved list, so every listed card
    // can be moved and removed. Four cards share the page in equal quarters, which an empty card would
    // leave blank: they stay only while all four have content, else the cards with content are laid
    // out as three or fewer.
    function panoEffective(ids) {
        if (ids.length >= 4 && ids.every(id => panoHasContent(id)))
            return ids;
        if (ids.length === 3 && panoHasContent(ids[2]) && (panoHasContent(ids[0]) || panoHasContent(ids[1])))
            return ids;
        const kept = ids.filter(id => panoHasContent(id));
        if (kept.length > 0)
            return kept;
        // the saved cards in the default order (limit cards first, in their saved order)
        const shown = panoDefault.reduce((acc, kind) => acc.concat(ids.filter(id => (isPanoLimit(id) ? "limit" : id) === kind)), []);
        return shown.length > 0 ? shown : panoDefault;
    }
    readonly property var panoBase: editMode ? panoLayout : panoEffective(panoLayout)
    readonly property var panoShown: panoDragId !== "" && panoDropId !== "" ? swapped(panoBase, panoDragId, panoDropId) : panoBase
    function finishPanoDrag() {
        if (panoDragId !== "" && panoDropId !== "")
            setPanoLayout(swapped(panoLayout, panoDragId, panoDropId));
        cancelPanoDrag();
    }
    function cancelPanoDrag() {
        panoDragId = "";
        panoDropId = "";
    }

    // Where each Pano card sits: { id: { x, y, w, h } }. 4 cards: equal quarters, column by column ([0]
    // top left, [1] below it, [2] top right, [3] below it), each half the page less the gap. 3 cards:
    // [0] top left, [1] below it, [2] right at full height (the default look); 2 cards: left and right
    // at full height; 1 card: the whole page.
    // In the left column a limit or usage card keeps its natural height (an absent one takes none, as a
    // Column skips a hidden child); the agents card takes what is left. Below two natural cards the
    // rest stays empty, as it always did. On a short page the top card gives way so the bottom one keeps
    // its least height (`minimum`: a usage grid of the smallest readable squares, the agents title and
    // one row): the top card takes at most page − that − the gap, and no card's height goes below zero.
    // A limit card (any of them) is the exception, so its rows never spill onto the card below: its
    // least height is its compact height (window rows without their detail line), which it keeps while
    // the page has it.
    // The order of giving way: the limit card's full height, then the other card down to its least
    // height, then the limit card down to its compact height, last the other card below its least
    // height (a usage grid's squares shrink to fit; the agents card shows fewer rows). So with the limit
    // card on top, a compact height above the bottom card's share can push that card below its least.
    function panoRects(ids, width, height, leftWidth, natural, minimum) {
        const s = Theme.spacingM;
        const out = {};
        const rightX = leftWidth + s;
        if (ids.length === 1) {
            out[ids[0]] = { "x": 0, "y": 0, "w": width, "h": height };
        } else if (ids.length === 2) {
            out[ids[0]] = { "x": 0, "y": 0, "w": leftWidth, "h": height };
            out[ids[1]] = { "x": rightX, "y": 0, "w": leftWidth, "h": height };
        } else if (ids.length >= 4) {
            const h = Math.max(0, (height - s) / 2);
            out[ids[0]] = { "x": 0, "y": 0, "w": leftWidth, "h": h };
            out[ids[1]] = { "x": 0, "y": h + s, "w": leftWidth, "h": h };
            out[ids[2]] = { "x": rightX, "y": 0, "w": leftWidth, "h": h };
            out[ids[3]] = { "x": rightX, "y": h + s, "w": leftWidth, "h": h };
        } else if (ids.length === 3) {
            const a = ids[0], b = ids[1];
            const na = a === "agents" ? 1 : natural(a), nb = b === "agents" ? 1 : natural(b);
            const gap = na > 0 && nb > 0 ? s : 0;
            const avail = height - gap;
            const ma = na > 0 ? minimum(a) : 0, mb = nb > 0 ? minimum(b) : 0;
            // A card's floor: only a limit card has one (its compact height, as far as the page goes)
            const floor = (id, m) => isPanoLimit(id) ? Math.min(m, Math.max(0, avail)) : 0;
            // A natural-height card beside another: its natural height, giving way down to its floor
            // so that the other keeps its least height
            const fit = (n, f, otherMin) => Math.max(0, Math.min(n, Math.max(avail - otherMin, f)));
            let ha, hb;
            if (a === "agents") {
                hb = fit(nb, floor(b, mb), ma);
                ha = Math.max(0, avail - hb);
            } else if (isPanoLimit(b) && !isPanoLimit(a)) {
                // A limit card below the usage grid is sized first, so the grid gives way first. Two
                // limit cards take the branch below: the top one gives way down to its compact height
                // so the bottom one keeps its own.
                hb = fit(nb, floor(b, mb), ma);
                ha = Math.max(0, Math.min(na, avail - hb));
            } else {
                ha = fit(na, floor(a, ma), mb);
                hb = Math.max(0, b === "agents" ? avail - ha : Math.min(nb, avail - ha));
            }
            out[a] = { "x": 0, "y": 0, "w": leftWidth, "h": ha };
            out[b] = { "x": 0, "y": ha + gap, "w": leftWidth, "h": hb };
            out[ids[2]] = { "x": rightX, "y": 0, "w": leftWidth, "h": height };
        }
        return out;
    }
    // The card under a point of the Pano (in the committed layout), other than the dragged one
    function panoCardAt(rects, x, y, except) {
        for (const id of panoLayout) {
            const r = rects[id];
            if (id !== except && r && x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h)
                return id;
        }
        return "";
    }

    // Limit tab: the accounts in the helper's order (the rows, the chart's lines and its tooltip)
    readonly property var limitProviders: providers
    readonly property var limitIds: limitProviders.map(p => accountId(p))

    // The Limit table's columns: every window id the accounts have, 5-hour first, then weekly, then any
    // other window in the order met. Each is named once, above the rows, from the first window with it.
    readonly property var limitColumns: {
        const seen = [];
        for (const p of limitProviders)
            for (const w of p.windows || [])
                if (w && w.id && !seen.some(c => c.id === w.id))
                    seen.push(w);
        const rank = id => id === "session" ? 0 : id === "weekly" ? 1 : 2;
        return seen.map((w, i) => ({ "w": w, "i": i }))
            .sort((a, b) => rank(a.w.id) - rank(b.w.id) || a.i - b.i)
            .map(x => ({ "id": x.w.id, "label": windowLabel(x.w) }));
    }
    // How long ago a reading was taken, to the minute ("just now" under a minute); "" without a time
    function measuredAgo(measuredAt) {
        const t = Date.parse(measuredAt || "");
        if (isNaN(t))
            return "";
        const m = Math.round((now - t) / 60000);
        if (m < 1)
            return I18n.trFor("kotaBar", "just now");
        if (m < 60)
            return I18n.trFor("kotaBar", "%1 min ago").arg(m);
        if (m < 1440)
            return I18n.trFor("kotaBar", "%1 h ago").arg(Math.round(m / 60));
        return I18n.trFor("kotaBar", "%1 d ago").arg(Math.round(m / 1440));
    }
    // A Limit row's second line: the plan (if any) and the age of its oldest window reading (provider time as fallback)
    function limitSubline(p) {
        let oldest = "";
        let oldestT = Infinity;
        for (const w of (p.windows || [])) {
            const t = Date.parse((w && w.measured_at) || "");
            if (!isNaN(t) && t < oldestT) {
                oldestT = t;
                oldest = w.measured_at;
            }
        }
        return [p.plan, ageText(p) || measuredAgo(oldest || p.measured_at)].filter(x => x).join(" · ");
    }
    // The Limit table's footnote: each account's measurement source and age, from its windows' own
    // source and measured_at (a Claude account can mix the statusline and the API). Nothing is written
    // for a window without a source.
    readonly property string limitSources: limitProviders.map(p => {
        const parts = [];
        for (const w of p.windows || []) {
            if (!w || !w.source)
                continue;
            const s = w.source + (w.measured_at ? ", " + measuredAgo(w.measured_at) : "");
            if (parts.indexOf(s) < 0)
                parts.push(s);
        }
        return parts.length ? (p.account ? p.account.name : p.name) + ": " + parts.join("; ") : "";
    }).filter(x => x).join("  ·  ")
    readonly property var tabIds: showSupport ? ["pano", "limit", "agent", "usage", "support"] : ["pano", "limit", "agent", "usage"]
    property string currentTab: "pano"
    onTabIdsChanged: if (tabIds.indexOf(currentTab) < 0) currentTab = "pano"
    function tabEntry(id) {
        switch (id) {
        case "limit":
            return { icon: "speed", text: I18n.trFor("kotaBar", "Limit") };
        case "agent":
            return { icon: "smart_toy", text: I18n.trFor("kotaBar", "Agent") };
        case "usage":
            return { icon: "calendar_view_month", text: I18n.trFor("kotaBar", "Usage") };
        case "support":
            return { icon: "favorite", text: I18n.trFor("kotaBar", "Support") };
        default:
            return { icon: "dashboard", text: I18n.trFor("kotaBar", "Dashboard") };
        }
    }
    readonly property var tabModel: tabIds.map(id => tabEntry(id))
    readonly property string pluginVersion: ((pluginService || PluginService).availablePlugins[pluginId] || {}).version || ""
    readonly property string repoUrl: "https://github.com/erenglmz/kotabar"

    // Limit chart: each account's measured window percentage over time (kotaBar's own log, history.py).
    // Drawn like Dux's own charts (Shape + PathSvg, theme colors). Honest about gaps: a line is only drawn
    // between two measurements of the same window that are close in time, or that hold the same value
    // (inside a window usage only grows, so an equal reading means it held). Anything else stays empty.
    component LimitChart: Item {
        id: chart

        // [{ id, name, color, points: [[t, percent, resets_at, source], ...] }], times in epoch seconds
        property var lines: []
        property string focusId: ""
        property real t0: 0
        property real t1: 1
        property real now: Date.now() / 1000
        property real gapSeconds: 900
        property var pace: null              // { start, end, color }: the sustainable-pace diagonal

        signal viewRequested(real start, real end)
        signal resetRequested
        signal lineClicked(string id)

        // The line under the pointer (the drawn line within Theme.spacingS of the pointer, nearest wins):
        // drawn on top and named in the tooltip; a click highlights its account. Away from every line
        // the highlighted account (focusId) stays in front.
        readonly property string hoverId: area.containsMouse && !area.pressed ? lineNear(area.mouseX, area.mouseY) : ""
        readonly property string frontId: hoverId || focusId
        function lineNear(mx, my) {
            let best = "", bestD = Theme.spacingS;
            for (const l of lines || []) {
                const d = distToLine(l.points, mx, my);
                if (d <= bestD) {
                    best = l.id;
                    bestD = d;
                }
            }
            return best;
        }
        // Distance from (mx, my) to the line as pathFor draws it: a straight segment between two
        // measurements it joins, a dot for a lone one, nothing across a gap
        function distToLine(points, mx, my) {
            const r = Theme.spacingS;
            const n = points ? points.length : 0;
            let best = Infinity;
            for (let i = 0; i < n; i++) {
                const a = points[i];
                const ax = xOf(a[0]);
                if (ax > mx + r)
                    break;                           // this and every later piece is right of the pointer
                const b = i + 1 < n && joined(a, points[i + 1]) ? points[i + 1] : null;
                const ay = yOf(a[1]);
                if (b) {
                    const bx = xOf(b[0]), by = yOf(b[1]);
                    if (bx < mx - r)
                        continue;
                    const dx = bx - ax, dy = by - ay;
                    const len2 = dx * dx + dy * dy;
                    const u = len2 > 0 ? Math.max(0, Math.min(1, ((mx - ax) * dx + (my - ay) * dy) / len2)) : 0;
                    best = Math.min(best, Math.hypot(mx - ax - u * dx, my - ay - u * dy));
                } else if (i === 0 || !joined(points[i - 1], a)) {
                    best = Math.min(best, Math.hypot(mx - ax, my - ay));   // a lone measurement: a dot
                }
            }
            return best;
        }

        readonly property real axisWidth: axisProbe.implicitWidth + Theme.spacingS
        readonly property real axisHeight: Theme.fontSizeSmall + Theme.spacingS
        readonly property real span: Math.max(1, t1 - t0)

        function xOf(t) {
            return (t - t0) / span * plot.width;
        }
        function yOf(p) {
            return plot.height * (1 - Math.max(0, Math.min(100, p)) / 100);
        }
        function timeAt(x) {
            return t0 + x / Math.max(1, plot.width) * span;
        }
        // Same window: reset times within a few minutes (sources round the reset differently)
        function sameWindow(a, b) {
            return a[2] === b[2] || (a[2] !== null && b[2] !== null && Math.abs(a[2] - b[2]) <= 300);
        }
        function joined(a, b) {
            return sameWindow(a, b) && (b[0] - a[0] <= gapSeconds || a[1] === b[1]);
        }

        StyledText {
            id: axisProbe
            visible: false
            text: "100%"
            font.pixelSize: Theme.fontSizeSmall
        }

        // SVG path of one account: a subpath per continuous stretch; a lone measurement becomes a dot
        function pathFor(points) {
            let d = "";
            let lastX = -1e9, open = false;
            const n = points ? points.length : 0;
            for (let i = 0; i < n; i++) {
                const pt = points[i];
                const next = i + 1 < n ? points[i + 1] : null;
                const prev = i > 0 ? points[i - 1] : null;
                if (next && next[0] < t0 && joined(pt, next))
                    continue;                        // entirely left of the view
                if (prev && prev[0] > t1 && !open)
                    break;
                const x = xOf(pt[0]), y = yOf(pt[1]);
                const starts = !prev || !joined(prev, pt) || !open;
                if (starts) {
                    d += " M " + x.toFixed(1) + " " + y.toFixed(1);
                    open = true;
                    if (!next || !joined(pt, next))
                        d += " L " + (x + 0.01).toFixed(2) + " " + y.toFixed(1);
                } else if (x - lastX >= 0.75 || !next || !joined(pt, next) || pt[0] > t1) {
                    d += " L " + x.toFixed(1) + " " + y.toFixed(1);
                } else {
                    continue;
                }
                lastX = x;
                if (pt[0] > t1)
                    open = false;
            }
            return d;
        }

        // The value an account had at time t, or null when it was not measured then
        function valueAt(points, t) {
            if (!points)
                return null;
            for (let i = points.length - 1; i >= 0; i--) {
                const pt = points[i];
                if (pt[0] > t)
                    continue;
                if (pt[0] === t)
                    return pt[1];
                const next = i + 1 < points.length ? points[i + 1] : null;
                return next && joined(pt, next) ? pt[1] : (t - pt[0] <= 60 ? pt[1] : null);
            }
            return null;
        }

        // Ticks on local-time boundaries, about one per 90 px
        readonly property var ticks: {
            const steps = [900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 604800];
            const want = Math.max(2, plot.width / 90);
            const step = steps.find(s => span / s <= want) || steps[steps.length - 1];
            const off = -new Date(t0 * 1000).getTimezoneOffset() * 60;
            const out = [];
            let t = Math.ceil((t0 + off) / step) * step - off;
            const day = step >= 86400;
            for (; t <= t1 && out.length < 40; t += step) {
                const date = new Date(t * 1000);
                out.push({
                    "t": t,
                    "label": day ? date.toLocaleDateString(I18n.locale(), step >= 604800 ? "d MMM" : "ddd d")
                                 : date.toLocaleTimeString(I18n.locale(), "HH:mm")
                });
            }
            return out;
        }

        // y axis: 100 / 50 / 0 %
        Repeater {
            model: [100, 50, 0]
            Item {
                required property int modelData
                x: 0
                y: chart.yOf(modelData)
                width: chart.width
                StyledText {
                    width: chart.axisWidth - Theme.spacingS
                    y: -height / 2
                    horizontalAlignment: Text.AlignRight
                    text: modelData + "%"
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.onSurfaceVariant
                }
                Rectangle {
                    x: chart.axisWidth
                    width: plot.width
                    height: Theme.dividerWidth
                    color: Theme.outlineVariant
                }
            }
        }

        // x axis labels
        Repeater {
            model: chart.ticks
            StyledText {
                required property var modelData
                x: chart.axisWidth + chart.xOf(modelData.t) - width / 2
                y: plot.height + Theme.spacingXS
                visible: x >= chart.axisWidth - width / 2 && x + width <= chart.width + width / 2
                text: modelData.label
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.onSurfaceVariant
            }
        }

        Item {
            id: plot
            x: chart.axisWidth
            width: chart.width - chart.axisWidth
            height: chart.height - chart.axisHeight
            clip: true

            // now (when the view reaches into the future, e.g. up to a window's reset)
            Rectangle {
                visible: chart.now > chart.t0 && chart.now < chart.t1
                x: chart.xOf(chart.now)
                width: Theme.dividerWidth
                height: parent.height
                color: Theme.outline
                opacity: 0.6
            }

            // sustainable pace: from the window's start at 0% to its reset at 100%
            Shape {
                anchors.fill: parent
                visible: chart.pace !== null
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    strokeColor: chart.pace ? Theme.withAlpha(chart.pace.color, 0.7) : "transparent"
                    strokeWidth: Theme.outlineWidth
                    strokeStyle: ShapePath.DashLine
                    dashPattern: [4, 3]
                    fillColor: "transparent"
                    capStyle: ShapePath.FlatCap
                    PathSvg {
                        path: chart.pace ? "M " + chart.xOf(chart.pace.start) + " " + chart.yOf(0)
                            + " L " + chart.xOf(chart.pace.end) + " " + chart.yOf(100) : ""
                    }
                }
            }

            Repeater {
                model: chart.lines
                Shape {
                    required property var modelData
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    opacity: chart.frontId === "" || chart.frontId === modelData.id ? 1 : 0.35
                    z: chart.frontId === modelData.id ? 1 : 0
                    ShapePath {
                        strokeColor: modelData.color
                        strokeWidth: chart.hoverId === modelData.id ? Theme.outlineWidthFocused + Theme.outlineWidth : Theme.outlineWidthFocused
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin
                        PathSvg {
                            path: chart.pathFor(modelData.points)
                        }
                    }
                }
            }

            // hover: a vertical line and the values at that moment
            Rectangle {
                id: cursorLine
                visible: area.containsMouse && !area.pressed
                x: area.mouseX
                width: Theme.dividerWidth
                height: parent.height
                color: Theme.outline
            }
        }

        StyledRect {
            id: tip
            readonly property real at: chart.timeAt(area.mouseX)
            visible: cursorLine.visible
            x: Math.min(chart.width - width, Math.max(chart.axisWidth, chart.axisWidth + area.mouseX + Theme.spacingS))
            y: Theme.spacingXS
            width: tipCol.implicitWidth + Theme.spacingS * 2
            height: tipCol.implicitHeight + Theme.spacingXS * 2
            radius: Theme.cornerRadiusSmall
            color: Theme.surfaceContainerHigh
            z: 2

            Column {
                id: tipCol
                x: Theme.spacingS
                y: Theme.spacingXS
                StyledText {
                    text: new Date(tip.at * 1000).toLocaleString(I18n.locale(), chart.span > 172800 ? "ddd d MMM HH:mm" : "HH:mm")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.onSurfaceVariant
                }
                Repeater {
                    model: tip.visible ? chart.lines : []
                    StyledText {
                        required property var modelData
                        readonly property var v: chart.valueAt(modelData.points, tip.at)
                        readonly property bool near: chart.hoverId === modelData.id
                        text: modelData.name + "  " + (v === null ? "—" : Math.round(v) + "%")
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: near ? Font.Bold : Font.Normal
                        color: modelData.color
                        opacity: chart.hoverId === "" || near ? 1 : 0.6
                    }
                }
            }
        }

        // wheel zooms around the pointer, dragging pans; a click on a line highlights its account. A click
        // is a press and release with the pointer never past the drag distance and no wheel in between.
        MouseArea {
            id: area
            x: plot.x
            width: plot.width
            height: plot.height
            hoverEnabled: true
            cursorShape: pressed ? Qt.ClosedHandCursor : chart.hoverId !== "" ? Qt.PointingHandCursor : Qt.CrossCursor
            property real pressX: 0
            property real pressY: 0
            property real pressT0: 0
            property string pressLine: ""
            property bool dragged: false        // moved past the drag distance or zoomed while pressed
            onPressed: mouse => {
                pressX = mouse.x;
                pressY = mouse.y;
                pressT0 = chart.t0;
                pressLine = chart.lineNear(mouse.x, mouse.y);
                dragged = false;
            }
            onReleased: mouse => {
                if (pressLine !== "" && !dragged)
                    chart.lineClicked(pressLine);
                pressLine = "";
                dragged = false;
            }
            onCanceled: {
                pressLine = "";
                dragged = false;
            }
            // The view only pans once the pointer is past the drag distance (a click that wobbles a little
            // is still a click and moves nothing); from then on it pans from the press point, so the time
            // grabbed stays under the pointer
            onPositionChanged: mouse => {
                if (!pressed)
                    return;
                if (!dragged && Math.hypot(mouse.x - pressX, mouse.y - pressY) <= Qt.styleHints.startDragDistance)
                    return;
                dragged = true;
                const dt = -(mouse.x - pressX) / Math.max(1, plot.width) * chart.span;
                chart.viewRequested(pressT0 + dt, pressT0 + dt + chart.span);
            }
            onDoubleClicked: chart.resetRequested()
            onWheel: wheel => {
                const steps = (wheel.angleDelta.y || wheel.angleDelta.x) / 120;
                if (steps === 0)
                    return;
                const anchor = chart.timeAt(wheel.x);
                const f = Math.pow(1.25, -steps);
                chart.viewRequested(anchor - (anchor - chart.t0) * f, anchor + (chart.t1 - anchor) * f);
                if (pressed) {
                    // zoomed while pressed: no click, and a following drag pans the new view from here
                    dragged = true;
                    pressX = wheel.x;
                    pressT0 = chart.t0;
                }
            }
        }
    }

    // One account on the Limit tab, a row of the table: on the left its logo in a disc of its color,
    // its name and under it the plan and the reading's age (the same line in every row); then one cell
    // per table column (percentage on the right with ⇡ before it, the bar, the reset below). The column
    // names sit once above the rows. A click opens the chart with this account highlighted.
    // `naturalHeight` does not depend on the row's height, so the table can size every row alike.
    component LimitAccountRow: StyledRect {
        id: lar
        property var p
        property var columns: []            // [{ id, label }]: the table's window columns
        property real headWidth: 0
        property real columnGap: 0
        property bool compact: false        // many accounts: one-line title, no detail lines
        readonly property real pad: compact ? Theme.spacingS : Theme.spacingM
        readonly property real disc: compact ? Theme.iconSize : Theme.iconSizeLarge
        readonly property bool hasWindows: !!(p.windows && p.windows.length)
        readonly property real cellsWidth: width - Theme.spacingM * 2 - headWidth - columnGap
        readonly property real columnWidth: (cellsWidth - columnGap * Math.max(0, columns.length - 1)) / Math.max(1, columns.length)
        readonly property real naturalHeight: Math.max(larHead.implicitHeight, hasWindows ? larWins.implicitHeight : larError.implicitHeight) + pad * 2
        radius: Theme.cornerRadius
        color: Theme.chipSurface

        Row {
            id: larHead
            x: Theme.spacingM
            width: lar.headWidth
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingS

            Rectangle {
                width: lar.disc
                height: lar.disc
                radius: width / 2
                color: Theme.withAlpha(root.accountColor(lar.p), 0.18)
                anchors.verticalCenter: parent.verticalCenter
                DSVGIcon {
                    anchors.centerIn: parent
                    source: root.logoFor(lar.p.id)
                    size: Theme.iconSizeSmall
                    colorOverride: root.accountColor(lar.p)
                    asynchronous: false
                }
            }
            Column {
                width: lar.headWidth - lar.disc - Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.spacingXXS
                StyledText {
                    width: parent.width
                    elide: Text.ElideRight
                    text: lar.p.account ? lar.p.account.name : lar.p.name
                    font.pixelSize: Theme.fontSizeMedium
                    font.weight: Font.Medium
                    color: Theme.surfaceText
                }
                // Compact (many accounts): the title is one line, the plan and age line is left out
                StyledText {
                    visible: !lar.compact
                    width: parent.width
                    elide: Text.ElideRight
                    text: root.limitSubline(lar.p)
                    font.pixelSize: Theme.fontSizeSmall
                    color: lar.p.stale ? Theme.warning : Theme.surfaceVariantText
                }
            }
        }

        // Each cell sits at its column's own x, as the column names above do: a window the account does
        // not have still takes its column (it shows a dash), so the next window never slides under the
        // wrong name (a Row would skip a zero-height cell and shift the rest left).
        Item {
            id: larWins
            x: Theme.spacingM + lar.headWidth + lar.columnGap
            width: lar.cellsWidth
            implicitHeight: childrenRect.height
            height: implicitHeight
            anchors.verticalCenter: parent.verticalCenter
            visible: lar.hasWindows
            Repeater {
                model: lar.columns.length
                Item {
                    id: cell
                    required property int index
                    readonly property var win: root.windowOf(lar.p, (lar.columns[index] || {}).id)
                    x: index * (lar.columnWidth + lar.columnGap)
                    width: lar.columnWidth
                    height: win ? cellRow.implicitHeight : cellDash.implicitHeight
                    StyledText {
                        id: cellDash
                        visible: cell.win === null
                        anchors.right: parent.right
                        text: "—"
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }
                    WindowRow {
                        id: cellRow
                        visible: cell.win !== null
                        width: cell.width
                        provider: lar.p
                        win: cell.win || ({})
                        showPace: true
                        showLabel: false
                        wrapDetail: true
                        compact: lar.compact
                    }
                }
            }
        }
        StyledText {
            id: larError
            visible: !lar.hasWindows
            x: larWins.x
            width: lar.cellsWidth
            anchors.verticalCenter: parent.verticalCenter
            wrapMode: Text.WordWrap
            maximumLineCount: lar.compact ? 1 : 2
            elide: Text.ElideRight
            text: root.errorText(lar.p) || "—"
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }

        // A click opens the chart with this account highlighted. A long press does nothing: a handled
        // pressAndHold keeps MouseArea from reporting the release as a click. An account with no window
        // the chart can show is not clickable (normal cursor, no hover layer).
        StateLayer {
            anchors.fill: parent
            z: 2
            enabled: root.limitChartable(lar.p)
            cornerRadius: lar.radius
            stateColor: Theme.surfaceText
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: root.openLimitChart(lar.p)
            onPressAndHold: {}
        }
    }

    // ---------- Limit tab ----------
    // kotaBar's measurement log (history.py), read while the Limit tab is open
    property var limitHistory: null
    property bool limitChart: false         // false: every account's bars; true: the chart
    property int limitViewIndex: 0          // 0: 5 hours, 1: 1 week, 2: 1 month
    property string limitFocus: ""          // highlighted account; "" = the Pano's account
    property real limitT0: 0                // zoomed/panned view; 0 = the view's default range
    property real limitT1: 0
    readonly property real maxHistorySpan: 35 * 86400
    function loadHistory() {
        Proc.runCommand("kotaBar.history", ["python3", "-I", helperPath, "history", "--since", String(maxHistorySpan)],
            (out, code) => {
                if (code !== 0)
                    return;
                try {
                    root.limitHistory = JSON.parse(out).accounts || {};
                } catch (e) {}
            }, 0, 20000, root);
    }
    Timer {
        interval: 60000
        repeat: true
        triggeredOnStart: true
        running: root.panelShown && root.currentTab === "limit"
        onTriggered: root.loadHistory()
    }
    // Switching tabs ends edit mode; every visit to the Usage tab starts on today, as its grid comes back
    // to the current period; leaving the Limit tab forgets the selection (view, zoom, highlight)
    onCurrentTabChanged: {
        editMode = false;
        usageDate = "";
        if (currentTab === "limit")
            return;
        limitChart = false;
        limitViewIndex = 0;
        limitT0 = 0;
        limitT1 = 0;
        limitFocus = "";
    }
    // The one place that maps the chart's views to window ids: 5 hours → the 5-hour window, 1 week and
    // 1 month → the weekly window (the history log keeps only these two)
    readonly property var limitViewWindows: ["session", "weekly", "weekly"]
    readonly property string limitWindowId: limitViewWindows[limitViewIndex] || "session"
    // The chart views that can show something of this account: those whose window it has
    function limitViewsOf(p) {
        return limitViewWindows.map((wid, i) => windowOf(p, wid) !== null ? i : -1).filter(i => i >= 0);
    }
    function limitChartable(p) {
        return limitViewsOf(p).length > 0;
    }
    // A Limit row's click: the chart with that account highlighted, on a window the account has. The
    // current view stays if the account has its window; otherwise the first view it has (an account
    // without a 5-hour window opens on "1 week", one with only a 5-hour window on "5 hours"). An account
    // with neither window (e.g. only a 24-hour one) has nothing to chart: the row does not open it.
    function openLimitChart(p) {
        const views = limitViewsOf(p);
        if (views.length === 0)
            return;
        limitFocus = accountId(p);
        const view = views.indexOf(limitViewIndex) >= 0 ? limitViewIndex : views[0];
        if (view !== limitViewIndex) {
            limitViewIndex = view;
            limitT0 = 0;
            limitT1 = 0;
        }
        limitChart = true;
    }
    readonly property string limitFocusId: limitFocus || accountId(panoProvider)
    function accountColor(p) {
        return accent(p.account ? p.account.color : (p.id === "codex" ? "teal" : "orange"));
    }
    function windowOf(p, wid) {
        return p && p.windows ? (p.windows.find(w => w.id === wid) || null) : null;
    }
    // A window's span in epoch seconds, or null when its reset time is not known
    function windowSpan(w) {
        if (!w || !w.resets_at || !w.window_seconds)
            return null;
        const end = Date.parse(w.resets_at) / 1000;
        return isNaN(end) ? null : { "start": end - w.window_seconds, "end": end };
    }
    // used % minus the elapsed share of the window: > 0 means faster than a pace that lasts to the reset
    function paceDelta(w) {
        const sp = windowSpan(w);
        if (!sp || w.percent === null || w.percent === undefined)
            return null;
        const elapsed = Math.max(0, Math.min(1, (now / 1000 - sp.start) / (sp.end - sp.start))) * 100;
        return w.percent - elapsed;
    }
    readonly property var limitDefault: {
        const t = now / 1000;
        const fp = providers.find(p => accountId(p) === limitFocusId) || panoProvider;
        const sp = limitViewIndex < 2 ? windowSpan(windowOf(fp, limitWindowId)) : null;
        if (sp)
            return [sp.start, sp.end];
        return [t - [5 * 3600, 7 * 86400, 30 * 86400][limitViewIndex], t];
    }
    // The wheel never changes the chosen view: each view zooms within its own bounds
    // (5 hours: 1 hour – 1 day, 1 week: 6 hours – 2 weeks, 1 month: 1 day – 35 days)
    readonly property var limitZoomBounds: [[3600, 86400], [6 * 3600, 14 * 86400], [86400, maxHistorySpan]]
    function requestLimitView(a, b) {
        const t = now / 1000;
        const zb = limitZoomBounds[limitViewIndex];
        const span = Math.max(zb[0], Math.min(zb[1], b - a));
        if (span !== b - a)         // at a bound: keep the asked range's middle so the view does not drift
            a = (a + b - span) / 2;
        const latest = Math.max(t, limitDefault[1]);
        let start = Math.max(t - maxHistorySpan, Math.min(a, latest - span));
        limitT0 = start;
        limitT1 = start + span;
    }
    readonly property var limitLines: limitProviders.map(p => {      // the rows' order, also in the tooltip
        const id = accountId(p);
        const h = limitHistory && limitHistory[id] ? limitHistory[id][limitWindowId] : null;
        return {
            "id": id,
            "name": p.account ? p.account.name : p.name,
            "color": accountColor(p),
            "points": h || []
        };
    })

    // ---------- Usage tab ----------
    property string usageDate: ""           // the day clicked in the grid; "" = today
    function gridCell(date) {
        const pages = claudeGrid && claudeGrid.pages ? claudeGrid.pages : [];
        for (const pg of pages)
            for (const c of pg.cells || [])
                if (date ? c.date === date : c.today)
                    return c;
        return null;
    }
    readonly property var usageCell: gridCell(usageDate)
    function longDate(iso, fmt) {
        if (!iso)
            return "";
        const p = iso.split("-");
        return new Date(+p[0], +p[1] - 1, +p[2]).toLocaleDateString(I18n.locale(), fmt);
    }
    function accountById(aid) {
        return providers.find(p => accountId(p) === aid) || null;
    }
    // One day's tokens per account, largest first: [{ id, name, color, tokens }]
    function dayAccounts(c) {
        if (!c || c.state !== "used")
            return [];
        const by = c.by_account || null;
        if (!by) {
            const p = providers.find(q => q.id === "claude" && q.account && q.account.default) || providers.find(q => q.id === "claude");
            return [{ "id": accountId(p), "name": p ? (p.account ? p.account.name : p.name) : "Claude",
                      "color": p ? accountColor(p) : accent("orange"), "tokens": c.tokens }];
        }
        const rows = Object.keys(by).map(aid => {
            const p = accountById(aid);
            return { "id": aid, "name": p ? (p.account ? p.account.name : p.name) : aid,
                     "color": p ? accountColor(p) : Theme.outline, "tokens": by[aid] };
        }).sort((a, b) => b.tokens - a.tokens);
        if (rows.length <= 3)
            return rows;
        // the card has room for three rows: the rest are summed so nothing runs off the page
        const rest = rows.slice(2);
        return rows.slice(0, 2).concat([{ "id": "", "name": I18n.trFor("kotaBar", "%1 more accounts").arg(rest.length),
            "color": Theme.outline, "tokens": rest.reduce((a, r) => a + r.tokens, 0) }]);
    }
    // Totals of one grid page's billing period (the days that belong to it)
    function periodStats(index) {
        const pg = claudeGrid && claudeGrid.pages ? claudeGrid.pages[index] : null;
        if (!pg)
            return null;
        const days = (pg.cells || []).filter(c => c.in_period);
        const used = days.filter(c => c.state === "used");
        let top = null, sum = 0;
        for (const c of used) {
            sum += c.tokens;
            if (!top || c.tokens > top.tokens)
                top = c;
        }
        const last = new Date(pg.end + "T12:00:00");      // pg.end is the next period's first day
        last.setDate(last.getDate() - 1);
        const lastIso = Qt.formatDate(last, "yyyy-MM-dd");
        return { "start": pg.start, "end": lastIso, "tokens": sum, "active": used.length,
                 "partial": used.some(c => c.partial), "top": top,
                 "average": used.length ? Math.round(sum / used.length) : 0 };
    }

    component StatLine: Item {
        property string label
        property string value
        width: parent ? parent.width : 0
        height: Math.max(statLabel.implicitHeight, statValue.implicitHeight)
        StyledText {
            id: statLabel
            text: parent.label
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }
        StyledText {
            id: statValue
            anchors.right: parent.right
            text: parent.value
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceText
        }
    }

    // ---------- Agent tab ----------
    property string agentSel: ""            // the node whose details are open
    property string agentHover: ""          // the node under the pointer: its details show while nothing is picked
    // Leaves take consecutive columns and parents sit over their children. A child of a hidden
    // agent starts a new tree. Units: columns and depth levels.
    readonly property var agentLayout: {
        const roots = [], nodes = [], branches = [];
        let next = 0, depth = 0;
        const active = n => n.status === "running" || n.status === "waiting";
        // An idle session whose workers run is still their orchestrator: it stays above them
        const runsBelow = n => (n.children || []).some(k => active(k) || runsBelow(k));
        function collect(children, siblings) {
            for (const n of children || []) {
                if (active(n) || (n.status === "idle" && runsBelow(n))) {
                    const entry = { "node": n, "children": [] };
                    siblings.push(entry);
                    collect(n.children, entry.children);
                } else {
                    collect(n.children, roots);
                }
            }
        }
        function place(entry, d) {
            const kids = entry.children.map(k => place(k, d + 1));
            const me = { "node": entry.node, "col": kids.length ? (kids[0].col + kids[kids.length - 1].col) / 2 : next++, "depth": d };
            depth = Math.max(depth, d + 1);
            nodes.push(me);
            if (kids.length)
                branches.push({ "parent": me, "children": kids });
            return me;
        }
        collect(agTree, roots);
        for (const r of roots)
            place(r, 0);
        return { "nodes": nodes, "branches": branches, "cols": Math.max(1, next), "levels": Math.max(1, depth) };
    }
    readonly property var agentSelNode: {
        const id = agentSel || agentHover;
        if (!id)
            return null;
        // The list can also select idle and recently finished agents.
        const hit = flatten(agTree, 0).find(r => r.node.id === id);
        return hit ? hit.node : agFresh.find(n => n.id === id) || null;
    }
    function nodeColor(n) {
        if (n.status === "done")
            return Theme.surfaceVariantText;
        const p = providers.find(x => accountId(x) === nodeAccount(n));
        return p ? accountColor(p) : Theme.surfaceVariantText;     // unknown account: neutral
    }
    // The name of the account a node runs on (main / alt / Codex), shown even with one account;
    // "unknown account" when no followed account holds it
    function nodeAccountName(n) {
        if (!n)
            return "";
        const p = providers.find(x => accountId(x) === nodeAccount(n));
        return p ? (p.account ? p.account.name : p.name) : I18n.trFor("kotaBar", "unknown account");
    }
    function kindLabel(n) {
        return n.kind === "claude-sub" || String(n.id || "").startsWith("codex-sub:") ? I18n.trFor("kotaBar", "Subagent")
             : n.kind === "codex" ? I18n.trFor("kotaBar", "Codex session")
             : n.parent ? I18n.trFor("kotaBar", "Claude Code worker") : I18n.trFor("kotaBar", "Claude Code session");
    }
    function modelTier(n) {
        const model = ((n.model || "") + " " + (n.model_label || "")).toLowerCase();
        // The Codex tier names (astra, terra, sol, luna) count only as whole words: a letter or a
        // digit next to one makes it part of another name ("gpt-sol2" is not Sol, "gpt-6.2-sol" is)
        const word = name => new RegExp("(^|[^a-z0-9])" + name + "([^a-z0-9]|$)").test(model);
        if (/fable/.test(model) || word("astra"))
            return 0;
        if (/opus/.test(model) || word("terra") || word("sol"))
            return 1;
        return 2;       // haiku, luna and any unknown model
    }
    // An idle Claude session is in the tree only as the parent of a running worker: it says so
    function statusLabel(n) {
        return n.status === "done" ? I18n.trFor("kotaBar", "finished")
             : n.status === "waiting" ? I18n.trFor("kotaBar", "waiting")
             : n.status === "idle" ? I18n.trFor("kotaBar", "idle") : I18n.trFor("kotaBar", "running");
    }

    // Shape shows the model tier and color shows the account.
    component AgentNode: Item {
        id: an
        required property var node
        required property real size
        readonly property int tier: root.modelTier(node)
        readonly property color tint: root.nodeColor(node)
        readonly property real stroke: root.agentSel === node.id ? Theme.outlineWidthFocused : Theme.outlineWidth
        readonly property real triangleInset: Theme.outlineWidthFocused
        readonly property real triangleWidth: size - triangleInset * 2
        readonly property real triangleHeight: triangleWidth * Math.sqrt(3) / 2
        width: size
        height: size

        Shape {
            anchors.fill: parent
            visible: an.tier === 0
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: an.tint
                strokeWidth: an.stroke
                fillColor: Theme.withAlpha(an.tint, 0.22)
                PathSvg {
                    path: {
                        const top = (an.size - an.triangleHeight) / 2;
                        const bottom = top + an.triangleHeight;
                        return "M " + an.size / 2 + " " + top + " L " + (an.size - an.triangleInset) + " " + bottom
                            + " L " + an.triangleInset + " " + bottom + " Z";
                    }
                }
            }
        }
        Rectangle {
            anchors.fill: parent
            visible: an.tier !== 0
            radius: an.tier === 1 ? Theme.cornerRadiusSmall : width / 2
            color: Theme.withAlpha(an.tint, 0.22)
            border.width: an.stroke
            border.color: an.tint
        }
        DSVGIcon {
            anchors.centerIn: parent
            anchors.verticalCenterOffset: an.tier === 0 ? an.triangleHeight / 6 : 0
            source: root.agentLogo(an.node)
            size: an.tier === 0 ? Math.min(Theme.iconSizeSmall, an.triangleHeight * 0.4) : Theme.iconSizeSmall
            colorOverride: an.tint
            asynchronous: false
        }
    }

    // A tab other than the Pano: exactly the Pano's size (no resize when switching). It never scrolls;
    // its content is laid out to fit the box.
    component TabPage: Item {
        property string tabId
        default property alias content: pageCol.data
        anchors.fill: parent
        visible: root.currentTab === tabId
        Column {
            id: pageCol
            anchors.fill: parent
            spacing: Theme.spacingM
        }
    }

    // One Pano card in its place (rects: where every card sits, as the layout is shown; baseRects: as
    // it is saved). Edit mode: Dux's edit chrome only (an outline and a remove button at the top left,
    // not on the last card); pressed anywhere else the card is dragged (DEditableGridSlot's feel: it
    // follows the pointer on top, lifted, and settles into the slot it is dropped on). Clicks inside do
    // nothing then. Outside edit mode a long press where nothing else takes the press enters it.
    component PanoSlot: Item {
        id: slot
        property string cardId
        property var rects: ({})
        property var baseRects: ({})
        readonly property var rect: rects[cardId] || null
        readonly property var baseRect: baseRects[cardId] || null
        readonly property bool dragging: root.panoDragId === cardId
        readonly property bool closable: root.editMode && root.panoLayout.length > 1
        // the card's title moves right of the hide button
        readonly property real headInset: closable ? hideButton.x + hideButton.width + Theme.spacingS - Theme.spacingM : 0
        // `held`: the card follows the pointer, so its place and size are not animated. Set before the
        // drag takes over its place and cleared before it lets go, so both switches happen with the
        // animations already in the right state (a binding's order of evaluation is not defined).
        property bool held: false
        // On top from the drag's start until it has settled into its slot after the drop
        property bool lifted: false
        readonly property bool animate: root.editMode && root.motion && !held

        visible: rect !== null
        x: dragging ? root.panoDragX : (rect ? rect.x : 0)
        y: dragging ? root.panoDragY : (rect ? rect.y : 0)
        // While dragged the card previews the size of the slot it would settle into (the target, else
        // its own), so it already fits where it is going; dropped, it keeps that slot's size
        readonly property var dragRect: dragging ? (baseRects[root.panoDropId] || baseRect) : null
        width: dragRect ? dragRect.w : (rect ? rect.w : 0)
        height: dragRect ? dragRect.h : (rect ? rect.h : 0)
        z: lifted ? 10 : 0
        scale: dragging ? root.editLiftScale : 1

        Timer {
            id: settle
            interval: Theme.expressiveDurations["expressiveDefaultSpatial"]
            onTriggered: slot.lifted = false
        }

        // Moves as Dux's grid slots do: place on the default spatial curve, size on the fast one
        Behavior on x {
            enabled: slot.animate
            NumberAnimation {
                duration: Theme.expressiveDurations["expressiveDefaultSpatial"]
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveDefaultSpatial
            }
        }
        Behavior on y {
            enabled: slot.animate
            NumberAnimation {
                duration: Theme.expressiveDurations["expressiveDefaultSpatial"]
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveDefaultSpatial
            }
        }
        // Size animates while held too: the preview grows and shrinks smoothly between slots
        Behavior on width {
            enabled: root.editMode && root.motion
            NumberAnimation {
                duration: Theme.expressiveDurations["expressiveFastSpatial"]
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
            }
        }
        Behavior on height {
            enabled: root.editMode && root.motion
            NumberAnimation {
                duration: Theme.expressiveDurations["expressiveFastSpatial"]
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
            }
        }
        Behavior on scale {
            enabled: root.motion
            NumberAnimation {
                duration: Theme.expressiveDurations["expressiveFastSpatial"]
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
            }
        }

        // The drag, in the page's coordinates. Fed by the grip below, or by a press the card itself took
        // and held to enter edit mode (a usage day): that press goes on to move the card, no second press.
        // As in DEditableGridSlot.moveDrag the card's place is its place at the press plus the pointer's
        // way since, so the point grabbed stays under the pointer.
        property point dragStart
        property point dragOrigin
        property bool moving: false
        function pressAt(p) {
            dragStart = p;
            dragOrigin = Qt.point(slot.x, slot.y);
            moving = false;
        }
        function moveTo(p) {
            if (!root.editMode)
                return;
            if (!moving) {
                if (Math.hypot(p.x - dragStart.x, p.y - dragStart.y) < Qt.styleHints.startDragDistance)
                    return;
                moving = true;
                settle.stop();
                held = true;
                lifted = true;
                root.panoDragId = slot.cardId;
            }
            // the slot under the pointer (in the saved layout) is the target; its own slot or none: back
            root.panoDropId = root.panoCardAt(slot.baseRects, p.x, p.y, slot.cardId);
            // Magnetic: the card stays inside the page and is drawn part of the way toward the slot it
            // would settle into (the target, else its own), so it never floats loose between slots
            const w = slot.width, h = slot.height, page = slot.parent;
            let x = Math.max(0, Math.min(page.width - w, dragOrigin.x + p.x - dragStart.x));
            let y = Math.max(0, Math.min(page.height - h, dragOrigin.y + p.y - dragStart.y));
            const t = slot.baseRects[root.panoDropId] || slot.baseRect;
            if (t) {
                x += (t.x + (t.w - w) / 2 - x) * root.panoPull;
                y += (t.y + (t.h - h) / 2 - y) * root.panoPull;
            }
            root.panoDragX = x;
            root.panoDragY = y;
        }
        // Dropped (swap) or canceled (back): either way the card glides from the pointer into its slot
        function letGo(drop) {
            if (!moving)
                return;
            moving = false;
            held = false;
            if (drop)
                root.finishPanoDrag();
            else
                root.cancelPanoDrag();
            settle.restart();
        }
        function release() {
            letGo(true);
        }
        function cancel() {
            letGo(false);
        }
        // A point given in scene coordinates, in the page's
        function fromScene(sp) {
            return slot.parent.mapFromItem(null, sp.x, sp.y);
        }

        // Under the card outside edit mode (a press the card takes, e.g. a usage day, stays the card's);
        // over it in edit mode, where it takes every press
        MouseArea {
            id: grip
            anchors.fill: parent
            z: root.editMode ? 3 : -1
            preventStealing: root.editMode
            cursorShape: root.editMode ? (slot.dragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor) : Qt.ArrowCursor
            onPressed: mouse => slot.pressAt(mapToItem(slot.parent, mouse.x, mouse.y))
            onPressAndHold: if (!root.editMode) root.editMode = true
            onPositionChanged: mouse => {
                if (pressed)
                    slot.moveTo(mapToItem(slot.parent, mouse.x, mouse.y));
            }
            onReleased: slot.release()
            onCanceled: slot.cancel()
        }

        EditOutline {
            z: 2
            dragging: slot.dragging
        }

        // Hide button: DGridEditChrome's remove button on its pill-shaped chip
        Rectangle {
            z: 4
            visible: slot.closable
            x: hideButton.x
            y: hideButton.y
            width: hideButton.width
            height: hideButton.height
            radius: Theme.fullRadius(width, height)
            color: Theme.chipSurface
            border.color: Theme.primary
            border.width: Theme.outlineWidth
        }
        DActionButton {
            id: hideButton
            z: 5
            visible: slot.closable
            enabled: !slot.dragging
            x: Theme.spacingXS
            y: Theme.spacingXS
            buttonSize: Theme.iconSizeLarge
            iconSize: Theme.iconSizeSmall
            iconName: "close"
            iconColor: Theme.error
            // A limit card is removed for good; the usage and agents cards are hidden (Add card brings them back)
            tooltipText: root.isPanoLimit(slot.cardId) ? I18n.trFor("kotaBar", "Remove") : I18n.trFor("kotaBar", "Hide")
            onClicked: root.removePanoCard(slot.cardId)
        }
    }

    // Edit mode bar (the Pano's), in the tab bar's place at its height (Dux's DashEditControls): the
    // title on the left; Add card, Reset to default and Finish on the right. Add card opens Dux's own
    // add menu (CcMenu, as DashWidgetGrid's Add widget does) and is off at panoMax cards. Too narrow for
    // every label, the buttons keep only their icons, as Dux's edit controls do.
    component EditBar: Item {
        id: eb
        // The panel's transient surface tracker (Dux's DPopout), so the menu's own window keeps the
        // panel open while it is up
        property var surfaceTracker: null
        readonly property string addText: I18n.trFor("kotaBar", "Add card")
        readonly property string resetText: I18n.trFor("kotaBar", "Reset to default")
        readonly property string finishText: I18n.trFor("kotaBar", "Finish")
        readonly property bool iconOnly: title.implicitWidth + Theme.spacingM + addProbe.implicitWidth + ends.spacing + resetProbe.implicitWidth + ends.spacing + finishProbe.implicitWidth > width
        onVisibleChanged: if (!visible) addMenu.close()

        StyledText {
            id: title
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: I18n.trFor("kotaBar", "Edit dashboard")
            font.pixelSize: Theme.fontSizeLarge
            font.weight: Font.Medium
            color: Theme.surfaceText
        }

        CC.CcMenu {
            id: addMenu
            transientSurfaceTracker: eb.surfaceTracker
            items: root.panoAddItems
        }

        // Label widths, measured on hidden copies (opacity, so their rows still lay out)
        DButton {
            id: addProbe
            z: -1
            opacity: 0
            enabled: false
            iconName: "add"
            text: eb.addText
        }
        DButton {
            id: resetProbe
            z: -1
            opacity: 0
            enabled: false
            variant: "outlined"
            iconName: "settings_backup_restore"
            text: eb.resetText
        }
        DButton {
            id: finishProbe
            z: -1
            opacity: 0
            enabled: false
            iconName: "check"
            text: eb.finishText
        }

        Row {
            id: ends
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingS

            DButton {
                id: addButton
                iconName: "add"
                text: eb.iconOnly ? "" : eb.addText
                tooltipText: eb.iconOnly ? eb.addText : null
                backgroundColor: Theme.secondaryContainer
                textColor: Theme.onSecondaryContainer
                enabled: root.panoCanAdd
                onClicked: addMenu.openAt(addButton)
            }
            DButton {
                variant: "outlined"
                iconName: "settings_backup_restore"
                text: eb.iconOnly ? "" : eb.resetText
                tooltipText: eb.iconOnly ? eb.resetText : null
                onClicked: root.resetPano()
            }
            DButton {
                iconName: "check"
                text: eb.iconOnly ? "" : eb.finishText
                tooltipText: eb.iconOnly ? eb.finishText : null
                backgroundColor: Theme.primary
                textColor: Theme.onPrimary
                onClicked: root.editMode = false
            }
        }
    }

    popoutContent: Component {
        PopoutComponent {
            detailsText: root.providers.length === 0
                ? (root.state ? I18n.trFor("kotaBar", "No Claude or Codex login found") : I18n.trFor("kotaBar", "Loading…"))
                : ""

            id: pop

            // When the panel closes, recently finished agents count as seen and are removed from the list,
            // and the next open starts on the Pano again.
            // Dux keeps this content alive while the panel is hidden, so closing is the moment the popout
            // stops being visible; destruction only happens on reload or a screen change.
            Connections {
                target: pop.parentPopout
                function onShouldBeVisibleChanged() {
                    if (!pop.parentPopout.shouldBeVisible) {
                        root.markSeen();
                        root.editMode = false;
                        root.currentTab = "pano";
                    }
                }
            }
            // On a reload `root` may already be gone (seen in the shell log as a TypeError)
            Component.onDestruction: if (root) root.markSeen()

            // On screen from opening until Dux hides the content after the close animation
            Binding {
                target: root
                property: "panelShown"
                value: pop.visible
            }
            Component.onCompleted: root.settleLayout(pop)

            // Every tab has the Pano's height (its default layout's, at least minPageHeight); capped at 80%
            // of the screen
            Binding {
                target: root
                property: "popoutHeight"
                value: Math.min(Screen.height * 0.8, panoPage.naturalHeight + nav.height + Theme.spacingM + pop.headerHeight + pop.detailsHeight + Theme.spacingXL * 2)
            }

            // The tab bar, or in edit mode the edit bar in its place at the same height. The bar is hidden
            // with opacity: a hidden child would leave the popout's Column and shift the page up.
            Item {
                width: parent.width
                height: nav.implicitHeight

                DNavigationBar {
                    id: nav
                    width: parent.width
                    opacity: root.editMode ? 0 : 1
                    enabled: !root.editMode
                    model: root.tabModel
                    currentIndex: root.tabIds.indexOf(root.currentTab)
                    onActivated: index => root.currentTab = root.tabIds[index] || "pano"
                    // Dux's own pencil on the selected tab (and F2); only on the Pano, where cards are arranged
                    editable: root.currentTab === "pano"
                    onEditRequested: root.editMode = true

                }

                EditBar {
                    anchors.fill: parent
                    visible: root.editMode
                    surfaceTracker: pop.parentPopout ? pop.parentPopout.transientSurfaceTracker || null : null
                }
            }

            Item {
                width: parent.width
                height: Theme.spacingM
            }

            Item {
                id: pageBox
                // The tallest this box gets: the panel's 80% cap less what sits above and below it (the
                // same terms as popoutHeight). Not read back from popoutHeight, which follows the Pano.
                readonly property real maxHeight: Screen.height * 0.8 - pop.headerHeight - pop.detailsHeight - nav.height - Theme.spacingM - Theme.spacingXL
                width: parent.width
                height: root.popoutHeight - pop.headerHeight - pop.detailsHeight - nav.height - Theme.spacingM - Theme.spacingXL
                clip: true      // last resort on a very short screen (the panel is capped at 80% of it)

                // Pano. Hidden with opacity, not `visible`: its height sizes the panel in every tab and
                // a hidden Row/Column would collapse to nothing. Nothing scrolls: every tab fits this box.
                Item {
                    id: panoPage
                    anchors.fill: parent
                    opacity: root.currentTab === "pano" ? 1 : 0
                    enabled: root.currentTab === "pano"

                    // The page's height comes from the default layout and the default account (that
                    // account's limits over the usage grid, at least minPageHeight) whatever layout and
                    // account are shown, so the panel never changes size with either. The cards never go
                    // past what the panel shows on a short screen.
                    readonly property real limitHeight: root.panoDefaultProvider !== null ? limitProbe.naturalHeight : 0
                    readonly property real gridHeight: root.claudeGrid !== null ? root.usageHeight(root.usageCellSize(root.cardWidth, Theme.iconSizeLarge, 1e6, false), false) : 0
                    readonly property real naturalHeight: Math.max(root.minPageHeight, limitHeight + gridHeight + (limitHeight > 0 && gridHeight > 0 ? Theme.spacingM : 0))
                    readonly property real pageHeight: Math.min(naturalHeight, pageBox.maxHeight)
                    // In the layout a limit card asks for its own account's height (another account can
                    // have more windows); the page around it keeps its size. Its heights are measured on
                    // probes, as the shown card itself turns compact in a short slot.
                    function cardLimitHeight(id, compact) {
                        const i = root.panoLimitIds.indexOf(id);
                        // count is read so the layout is worked out again once the probes exist
                        const probe = i >= 0 && i < limitProbes.count ? limitProbes.itemAt(i) : null;
                        const m = probe ? probe.item : null;
                        return m && root.panoProviderFor(id) !== null ? (compact ? m.compactHeight : m.fullHeight) : 0;
                    }
                    function natural(id) {
                        return root.isPanoLimit(id) ? panoPage.cardLimitHeight(id, false)
                             : id === "grid" ? panoPage.gridHeight : 0;
                    }
                    function minimum(id) {
                        return id === "grid" ? root.usageMinHeight : id === "agents" ? panoAgents.minHeight
                             : root.isPanoLimit(id) ? panoPage.cardLimitHeight(id, true)
                             : natural(id);
                    }
                    readonly property var rects: root.panoRects(root.panoShown, width, pageHeight, root.cardWidth, panoPage.natural, panoPage.minimum)
                    readonly property var baseRects: root.panoRects(root.panoBase, width, pageHeight, root.cardWidth, panoPage.natural, panoPage.minimum)

                    // The default account's limit card at its default width, measured for the panel's
                    // height (opacity: a hidden Column collapses)
                    ProviderCard {
                        id: limitProbe
                        opacity: 0
                        enabled: false
                        width: root.cardWidth
                        p: root.panoDefaultProvider || ({ id: "", name: "", windows: [] })
                    }
                    // Each limit card's account at the layout width: full and compact heights. One per
                    // possible limit card (a fixed list, so they are not rebuilt as the layout changes),
                    // built only while that card is in the layout.
                    Repeater {
                        id: limitProbes
                        model: root.panoLimitIds
                        Loader {
                            id: probe
                            required property string modelData
                            active: root.panoLayout.indexOf(modelData) >= 0
                            sourceComponent: Component {
                                Item {
                                    readonly property var p: root.panoProviderFor(probe.modelData) || ({ id: "", name: "", windows: [] })
                                    readonly property real fullHeight: fullProbe.naturalHeight
                                    readonly property real compactHeight: compactProbe.naturalHeight
                                    ProviderCard {
                                        id: fullProbe
                                        opacity: 0
                                        enabled: false
                                        width: root.cardWidth
                                        p: parent.p
                                    }
                                    ProviderCard {
                                        id: compactProbe
                                        opacity: 0
                                        enabled: false
                                        width: root.cardWidth
                                        compactRows: true
                                        p: parent.p
                                    }
                                }
                            }
                        }
                    }

                    // Where the dragged card will land (DEditableGrid's placeholder): the slot under the
                    // pointer, or its own slot when it would go back. Moves on Dux's fast spatial curve.
                    Rectangle {
                        id: dropMark
                        readonly property var r: root.panoDragId !== "" ? panoPage.rects[root.panoDragId] || null : null
                        // Armed once it is on screen: it appears in place, then moves (shown and placed
                        // in the same step, an always-on animation would fly in from the corner)
                        property bool armed: false
                        readonly property bool animate: root.motion && armed
                        onVisibleChanged: {
                            armed = false;
                            if (visible)
                                Qt.callLater(() => dropMark.armed = dropMark.visible);
                        }
                        visible: r !== null
                        x: r ? r.x : 0
                        y: r ? r.y : 0
                        width: r ? r.w : 0
                        height: r ? r.h : 0
                        radius: Theme.cornerRadius
                        color: Theme.withAlpha(Theme.primary, Theme.stateLayerDrag)
                        Behavior on x {
                            enabled: dropMark.animate
                            NumberAnimation {
                                duration: Theme.expressiveDurations["expressiveFastSpatial"]
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
                            }
                        }
                        Behavior on y {
                            enabled: dropMark.animate
                            NumberAnimation {
                                duration: Theme.expressiveDurations["expressiveFastSpatial"]
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
                            }
                        }
                        Behavior on width {
                            enabled: dropMark.animate
                            NumberAnimation {
                                duration: Theme.expressiveDurations["expressiveFastSpatial"]
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
                            }
                        }
                        Behavior on height {
                            enabled: dropMark.animate
                            NumberAnimation {
                                duration: Theme.expressiveDurations["expressiveFastSpatial"]
                                easing.type: Easing.BezierSpline
                                easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
                            }
                        }
                    }

                    // The limit cards: one slot per possible limit card id (a fixed list, so a layout
                    // change never rebuilds a slot and the drag's glide survives the drop); a slot whose
                    // card is not in the layout has no place and stays hidden, its card not built.
                    Repeater {
                        model: root.panoLimitIds
                        PanoSlot {
                            id: limitSlot
                            required property string modelData
                            cardId: modelData
                            rects: panoPage.rects
                            baseRects: panoPage.baseRects
                            readonly property var provider: root.panoProviderFor(cardId)

                            Loader {
                                id: limitCard
                                anchors.fill: parent
                                active: root.panoLayout.indexOf(limitSlot.cardId) >= 0
                                visible: limitSlot.provider !== null
                                sourceComponent: Component {
                                    ProviderCard {
                                        p: limitSlot.provider || ({ id: "", name: "", windows: [] })
                                        // Shorter than its full height: rows without detail lines (the layout
                                        // keeps at least that height); the clip only guards a page shorter
                                        // than even that
                                        compactRows: height < panoPage.cardLimitHeight(limitSlot.cardId, false) - 0.5
                                        clip: true
                                        editing: root.editMode
                                        headInset: limitSlot.headInset
                                    }
                                }
                            }
                            // Edit mode: this card's account, picked with arrows on the title line (in
                            // the Limit tab's order), as the usage grid switches periods
                            Row {
                                z: 5
                                visible: root.editMode && root.providers.length > 1
                                anchors.right: parent.right
                                anchors.rightMargin: Theme.spacingS
                                y: Theme.spacingM + ((limitCard.item ? limitCard.item.titleHeight : 0) - height) / 2
                                spacing: Theme.spacingXS
                                DActionButton {
                                    buttonSize: Theme.buttonHeightXS
                                    iconSize: Theme.iconSizeSmall
                                    iconName: "chevron_left"
                                    iconColor: Theme.onSurfaceVariant
                                    tooltipText: I18n.trFor("kotaBar", "Previous account")
                                    onClicked: root.stepPanoAccount(limitSlot.cardId, -1)
                                }
                                DActionButton {
                                    buttonSize: Theme.buttonHeightXS
                                    iconSize: Theme.iconSizeSmall
                                    iconName: "chevron_right"
                                    iconColor: Theme.onSurfaceVariant
                                    tooltipText: I18n.trFor("kotaBar", "Next account")
                                    onClicked: root.stepPanoAccount(limitSlot.cardId, 1)
                                }
                            }
                        }
                    }

                    PanoSlot {
                        id: gridSlot
                        cardId: "grid"
                        rects: panoPage.rects
                        baseRects: panoPage.baseRects

                        // Fits its box: squares shrink in a short box; in a taller one the grid keeps its
                        // size, centered. Alone on the page the squares may grow.
                        UsageCard {
                            readonly property bool wide: width > root.cardWidth + 1
                            width: parent.width
                            height: parent.height
                            visible: root.claudeGrid !== null
                            holdToEdit: true
                            // The held day keeps the press: it drives the card's drag like the grip does
                            onHeld: scenePos => {
                                if (!root.editMode)
                                    root.editMode = true;
                                gridSlot.pressAt(gridSlot.fromScene(scenePos));
                            }
                            onHoldMoved: scenePos => gridSlot.moveTo(gridSlot.fromScene(scenePos))
                            onHoldReleased: gridSlot.release()
                            onHoldCanceled: gridSlot.cancel()
                            cellMax: wide ? Theme.iconSizeLarge * 2 : Theme.iconSizeLarge
                            maxGridHeight: wide || height + 0.5 < root.usageHeight(root.usageCellSize(width, cellMax, 1e6, false), false) ? height - Theme.spacingM * 2 : 1e6
                        }
                    }

                    PanoSlot {
                        id: agentsSlot
                        cardId: "agents"
                        rects: panoPage.rects
                        baseRects: panoPage.baseRects

                        // Its capacity comes from its height, so no row and no "+N" is cut off
                        AgentCard {
                            id: panoAgents
                            width: parent.width
                            height: parent.height
                            headInset: agentsSlot.headInset
                        }
                    }
                }

                // Limit: every account's window percentage over time, from kotaBar's own measurements
                TabPage {
                    tabId: "limit"

                    Item {
                        id: limitTop
                        width: parent.width
                        height: Math.max(modePick.height, viewPick.height)

                        DButtonGroup {
                            id: modePick
                            size: "small"
                            model: [I18n.trFor("kotaBar", "Limits"), I18n.trFor("kotaBar", "Chart")]
                            currentIndex: root.limitChart ? 1 : 0
                            onSelectionChanged: (index, selected) => {
                                if (selected)
                                    root.limitChart = index === 1;
                            }
                        }

                        // The chart's views, at the right end
                        DButtonGroup {
                            id: viewPick
                            visible: root.limitChart
                            anchors.right: parent.right
                            size: "small"
                            model: [I18n.trFor("kotaBar", "5 hours"), I18n.trFor("kotaBar", "1 week"), I18n.trFor("kotaBar", "1 month")]
                            currentIndex: root.limitViewIndex
                            onSelectionChanged: (index, selected) => {
                                if (!selected)
                                    return;
                                root.limitViewIndex = index;
                                root.limitT0 = 0;
                                root.limitT1 = 0;
                            }
                        }
                    }

                    // Limits: a table. The window columns are named once at the top; every account is a
                    // row card below, all at one natural height (the tallest full row's, never stretched)
                    // with a small gap between them. With more accounts than fit, the rows go compact
                    // (one-line title, no detail lines) and if still too many, the last slot becomes
                    // "N more accounts" (opens the chart). Below the rows, only where there is room, a
                    // footnote names each account's measurement source and age.
                    Item {
                        id: limitRows
                        visible: !root.limitChart
                        width: parent.width
                        height: parent.height - limitTop.height - Theme.spacingM
                        readonly property real spacing: Theme.spacingS
                        readonly property real headWidth: Theme.listItemHeight * 2.4
                        readonly property real columnGap: Theme.spacingL
                        readonly property var columns: root.limitColumns
                        // Same geometry as the rows' cells (LimitAccountRow), so a name sits over its column
                        readonly property real cellsX: Theme.spacingM + headWidth + columnGap
                        readonly property real columnWidth: (width - cellsX - Theme.spacingM - columnGap * Math.max(0, columns.length - 1)) / Math.max(1, columns.length)
                        readonly property int count: root.limitProviders.length
                        readonly property real rowsTop: header.height + spacing
                        readonly property real room: height - rowsTop
                        // The tallest full row, measured on hidden full rows (so whether the rows go compact
                        // never feeds back into it). A compact row: its one-line title or its bars (the
                        // taller, measured) with a small margin above and below.
                        property real fullHeight: 0
                        readonly property real compactHeight: Math.max(Theme.iconSize, rowProbe.implicitHeight) + Theme.spacingS * 2
                        readonly property bool compact: fullHeight > 0 && count * (fullHeight + spacing) - spacing > room
                        readonly property real rowH: compact ? compactHeight : Math.max(compactHeight, fullHeight)
                        readonly property real step: rowH + spacing
                        readonly property int fit: Math.max(1, Math.floor((room + spacing) / step))
                        // More accounts than fit: the last slot becomes "N more accounts" (opens the chart)
                        readonly property bool overflow: count > fit
                        readonly property int slots: Math.max(1, Math.min(count, fit))
                        readonly property int shown: overflow ? slots - 1 : count
                        readonly property real rowsBottom: rowsTop + Math.min(count, slots) * step - spacing
                        function measure() {
                            let h = 0;
                            for (let i = 0; i < fullProbes.count; i++) {
                                const it = fullProbes.itemAt(i);
                                if (it)
                                    h = Math.max(h, it.naturalHeight);
                            }
                            fullHeight = h;
                        }

                        // A compact row's bars, measured (opacity: kept out of sight, still laid out)
                        WindowRow {
                            id: rowProbe
                            opacity: 0
                            enabled: false
                            compact: true
                            showLabel: false
                            provider: null
                            win: ({ "id": "session", "percent": 0 })
                        }
                        // Every account's full row, measured the same way
                        Repeater {
                            id: fullProbes
                            model: limitRows.count
                            onItemAdded: Qt.callLater(limitRows.measure)
                            onItemRemoved: Qt.callLater(limitRows.measure)
                            LimitAccountRow {
                                required property int index
                                opacity: 0
                                enabled: false
                                z: -1
                                width: limitRows.width
                                height: naturalHeight
                                p: root.limitProviders[index] || ({ id: "", name: "", windows: [] })
                                columns: limitRows.columns
                                headWidth: limitRows.headWidth
                                columnGap: limitRows.columnGap
                                onNaturalHeightChanged: Qt.callLater(limitRows.measure)
                            }
                        }

                        // The column names, once
                        Item {
                            id: header
                            width: parent.width
                            height: headerProbe.implicitHeight
                            SectionLabel {
                                id: headerProbe
                                visible: false
                                text: "M"
                            }
                            Repeater {
                                model: limitRows.columns
                                SectionLabel {
                                    required property var modelData
                                    required property int index
                                    x: limitRows.cellsX + index * (limitRows.columnWidth + limitRows.columnGap)
                                    width: limitRows.columnWidth
                                    elide: Text.ElideRight
                                    text: modelData.label
                                }
                            }
                        }

                        StyledRect {
                            visible: limitRows.overflow
                            y: limitRows.rowsTop + limitRows.shown * limitRows.step
                            width: parent.width
                            height: limitRows.rowH
                            radius: Theme.cornerRadius
                            color: Theme.chipSurface
                            StyledText {
                                x: Theme.spacingM
                                anchors.verticalCenter: parent.verticalCenter
                                text: I18n.trFor("kotaBar", "%1 more accounts").arg(limitRows.count - limitRows.shown)
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.surfaceVariantText
                            }
                            StateLayer {
                                anchors.fill: parent
                                cornerRadius: parent.radius
                                stateColor: Theme.surfaceText
                                onClicked: root.limitChart = true
                            }
                        }

                        // Count model: a row stays with its account, so new data updates it in place
                        Repeater {
                            model: limitRows.count
                            LimitAccountRow {
                                required property int index
                                p: root.limitProviders[index] || ({ id: "", name: "", windows: [] })
                                columns: limitRows.columns
                                headWidth: limitRows.headWidth
                                columnGap: limitRows.columnGap
                                compact: limitRows.compact
                                // past the shown rows (more accounts than fit): counted in the "more" row
                                visible: index < limitRows.shown
                                y: limitRows.rowsTop + index * limitRows.step
                                width: limitRows.width
                                height: limitRows.rowH
                            }
                        }

                        // Where each reading came from and how old it is, in the room left under the rows
                        StyledText {
                            anchors.bottom: parent.bottom
                            x: Theme.spacingM
                            width: parent.width - Theme.spacingM * 2
                            visible: text !== "" && limitRows.height - limitRows.rowsBottom >= implicitHeight + Theme.spacingM
                            wrapMode: Text.WordWrap
                            text: root.limitSources
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.surfaceVariantText
                        }
                    }

                    LimitChart {
                        visible: root.limitChart
                        width: parent.width
                        height: parent.height - limitTop.height - limitNote.height - Theme.spacingM * 2
                        lines: root.limitLines
                        focusId: root.limitFocusId
                        now: root.now / 1000
                        gapSeconds: 1800
                        t0: root.limitT1 > 0 ? root.limitT0 : root.limitDefault[0]
                        t1: root.limitT1 > 0 ? root.limitT1 : root.limitDefault[1]
                        pace: {
                            if (root.limitViewIndex === 2)
                                return null;
                            const fp = root.providers.find(p => root.accountId(p) === root.limitFocusId);
                            const sp = root.windowSpan(root.windowOf(fp, root.limitWindowId));
                            return sp ? { "start": sp.start, "end": sp.end, "color": root.accountColor(fp) } : null;
                        }
                        onViewRequested: (a, b) => root.requestLimitView(a, b)
                        onLineClicked: id => root.limitFocus = id
                        onResetRequested: {
                            root.limitT0 = 0;
                            root.limitT1 = 0;
                        }
                    }

                    StyledText {
                        id: limitNote
                        visible: root.limitChart
                        width: parent.width
                        elide: Text.ElideRight
                        text: I18n.trFor("kotaBar", "kotaBar's own measurements; empty stretches were not measured. Scroll to zoom, drag to move, double-click to reset.")
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }
                }

                // The agent list and the pannable tree of active agents both open the details card.
                TabPage {
                    tabId: "agent"

                    // One full-width space: the forest of running agents, scaled down to fit
                    Item {
                        width: parent.width
                        height: parent.height

                        StyledRect {
                            id: space
                            width: parent.width
                            height: parent.height
                            radius: Theme.cornerRadius
                            color: Theme.chipSurface
                            clip: true

                            readonly property real colW: Theme.listItemHeight * 2 + Theme.spacingM
                            readonly property real nodeSize: Theme.iconSizeLarge + Theme.spacingS
                            readonly property real labelLineH: labelMeasure.implicitHeight
                            // A node is labeled with its account and model; the task and the rest show on hover
                            readonly property real labelH: labelLineH
                            readonly property real rowH: nodeSize + Theme.spacingXS + labelH + Theme.spacingL * 2
                            readonly property real worldW: root.agentLayout.cols * colW
                            readonly property real worldH: root.agentLayout.levels * rowH
                            property real panX: 0
                            property real panY: 0
                            property bool moved: false
                            // No zoom by hand: a forest larger than the space is scaled down to fit, to at
                            // most half size; past that the rest is reached by dragging.
                            readonly property real fitScale: Math.max(0.5, Math.min(1, (width - Theme.spacingL * 2) / Math.max(1, worldW),
                                                                                    (height - Theme.spacingL * 2) / Math.max(1, worldH)))

                            // A forest that fits sits in the middle; a larger one starts at the top left with a margin
                            function fit() {
                                const m = Theme.spacingL;
                                const w = worldW * fitScale, h = worldH * fitScale;
                                panX = Math.round(w + m * 2 <= width ? (width - w) / 2 : m);
                                panY = Math.round(h + m * 2 <= height ? (height - h) / 2 : m);
                                moved = false;
                            }
                            onFitScaleChanged: if (!moved) Qt.callLater(fit)
                            onWorldWChanged: if (!moved) Qt.callLater(fit)
                            onWorldHChanged: if (!moved) Qt.callLater(fit)
                            onWidthChanged: if (!moved) Qt.callLater(fit)
                            onHeightChanged: if (!moved) Qt.callLater(fit)
                            onVisibleChanged: if (visible) {
                                root.agentSel = "";
                                Qt.callLater(fit);
                            }

                            StyledText {
                                id: labelMeasure
                                visible: false
                                text: "M"
                                font.pixelSize: Theme.fontSizeSmall
                            }

                            // The dot pattern follows the pan modulo one cell. The mask clips its rounded corners.
                            Rectangle {
                                id: gridMask
                                anchors.fill: parent
                                radius: space.radius
                                visible: false
                                layer.enabled: true
                            }
                            Item {
                                anchors.fill: parent
                                layer.enabled: true
                                layer.effect: MultiEffect {
                                    maskEnabled: true
                                    maskSource: gridMask
                                    maskThresholdMin: 0.5
                                    maskSpreadAtMin: 1
                                }

                                Shape {
                                    id: grid
                                    anchors.fill: parent
                                    readonly property real cell: Theme.spacingXL * 2
                                    ShapePath {
                                        strokeWidth: -1
                                        fillColor: Theme.withAlpha(Theme.outlineVariant, 0.125)
                                        PathSvg {
                                            path: {
                                                let d = "";
                                                const c = grid.cell;
                                                const r = Theme.outlineWidth;
                                                const x = ((Math.round(space.panX) + r) % c + c) % c - r;
                                                const y = ((Math.round(space.panY) + r) % c + c) % c - r;
                                                const arc = " a " + r + " " + r + " 0 1 0 ";
                                                for (let gy = y; gy <= grid.height + r; gy += c) {
                                                    for (let gx = x; gx <= grid.width + r; gx += c)
                                                        d += " M " + (gx - r) + " " + gy + arc + (2 * r) + " 0" + arc + (-2 * r) + " 0 Z";
                                                }
                                                return d;
                                            }
                                        }
                                    }
                                }
                            }

                            // background: drag to pan, click to close the details, double-click to center again
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                                property real lx: 0
                                property real ly: 0
                                onPressed: mouse => {
                                    lx = mouse.x;
                                    ly = mouse.y;
                                }
                                onPositionChanged: mouse => {
                                    space.panX += mouse.x - lx;
                                    space.panY += mouse.y - ly;
                                    lx = mouse.x;
                                    ly = mouse.y;
                                    space.moved = true;
                                }
                                onClicked: root.agentSel = ""
                                onDoubleClicked: space.fit()
                            }

                            Item {
                                id: world
                                x: space.panX
                                y: space.panY
                                scale: space.fitScale
                                transformOrigin: Item.TopLeft
                                width: space.worldW
                                height: space.worldH

                                Shape {
                                    anchors.fill: parent
                                    preferredRendererType: Shape.CurveRenderer
                                    ShapePath {
                                        strokeColor: Theme.outlineVariant
                                        strokeWidth: Theme.outlineWidth
                                        fillColor: "transparent"
                                        PathSvg {
                                            path: {
                                                let d = "";
                                                const cw = space.colW, rh = space.rowH;
                                                const centerX = n => (n.col + 0.5) * cw;
                                                for (const branch of root.agentLayout.branches) {
                                                    const p = branch.parent, kids = branch.children;
                                                    const ax = centerX(p);
                                                    const ay = p.depth * rh + space.nodeSize + space.labelH + Theme.spacingXS * 2;
                                                    const by = kids[0].depth * rh - Theme.spacingXS;
                                                    d += " M " + ax + " " + ay;
                                                    if (kids.length === 1) {
                                                        d += " V " + by;
                                                        continue;
                                                    }
                                                    const barY = by - Theme.spacingM;
                                                    d += " V " + barY + " M " + centerX(kids[0]) + " " + barY + " H " + centerX(kids[kids.length - 1]);
                                                    for (const k of kids)
                                                        d += " M " + centerX(k) + " " + barY + " V " + by;
                                                }
                                                return d;
                                            }
                                        }
                                    }
                                }

                                Repeater {
                                    model: root.agentLayout.nodes
                                    Item {
                                        id: slot
                                        required property var modelData
                                        readonly property var node: modelData.node
                                        x: modelData.col * space.colW
                                        y: modelData.depth * space.rowH
                                        width: space.colW
                                        height: space.rowH

                                        AgentNode {
                                            id: dot
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            node: slot.node
                                            size: space.nodeSize
                                        }
                                        Column {
                                            anchors.top: dot.bottom
                                            anchors.topMargin: Theme.spacingXS
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            width: parent.width - Theme.spacingM
                                            spacing: Theme.spacingXS
                                            StyledText {
                                                width: parent.width
                                                height: space.labelLineH
                                                horizontalAlignment: Text.AlignHCenter
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                                wrapMode: Text.NoWrap
                                                textFormat: Text.PlainText
                                                text: root.nodeCaption(slot.node)
                                                font.pixelSize: Theme.fontSizeSmall
                                                color: Theme.surfaceText
                                            }
                                        }
                                        MouseArea {
                                            anchors.fill: dot
                                            cursorShape: Qt.PointingHandCursor
                                            hoverEnabled: true
                                            onContainsMouseChanged: root.agentHover = containsMouse ? slot.node.id : (root.agentHover === slot.node.id ? "" : root.agentHover)
                                            onClicked: root.agentSel = root.agentSel === slot.node.id ? "" : slot.node.id
                                        }
                                    }
                                }
                            }

                            StyledText {
                                anchors.centerIn: parent
                                visible: root.agentLayout.nodes.length === 0
                                text: I18n.trFor("kotaBar", "No agents running")
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.surfaceVariantText
                            }


                            // details of the picked node: plain text at the top left, no card of its own
                            Item {
                                visible: root.agentSelNode !== null
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.margins: Theme.spacingS
                                width: Math.min(parent.width - Theme.spacingM * 2, Theme.listItemHeight * 5)
                                height: Math.min(parent.height - Theme.spacingM * 2, detCol.implicitHeight + Theme.spacingM * 2)
                                clip: true

                                Column {
                                    id: detCol
                                    readonly property var n: root.agentSelNode
                                    x: Theme.spacingM
                                    y: Theme.spacingM
                                    width: parent.width - Theme.spacingM * 2
                                    spacing: Theme.spacingS

                                    StyledText {
                                        width: parent.width
                                        elide: Text.ElideRight
                                        text: detCol.n ? (detCol.n.name || root.kindLabel(detCol.n)) : ""
                                        font.pixelSize: Theme.fontSizeMedium
                                        font.weight: Font.Medium
                                        color: Theme.surfaceText
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Kind")
                                        value: detCol.n ? root.kindLabel(detCol.n) + (detCol.n.agent_type ? " · " + detCol.n.agent_type : "") : ""
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Model")
                                        value: detCol.n ? [detCol.n.model_label || detCol.n.model || "—", detCol.n.effort].filter(x => x).join(" · ") : ""
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Account")
                                        value: root.nodeAccountName(detCol.n) || "—"
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Status")
                                        value: detCol.n ? [root.statusLabel(detCol.n), root.agentDur(detCol.n)].filter(x => x).join(" · ") : ""
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Tokens")
                                        value: detCol.n && detCol.n.tokens ? root.fmtTokens(detCol.n.tokens) : "—"
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Started")
                                        value: detCol.n && detCol.n.started_at ? new Date(detCol.n.started_at).toLocaleTimeString(I18n.locale(), "HH:mm") : "—"
                                    }
                                }
                            }
                        }
                    }
                }

                // Usage: a large grid on the left (click a day), that day and the period on the right
                TabPage {
                    tabId: "usage"

                    Row {
                        width: parent.width
                        height: parent.height
                        spacing: Theme.spacingM
                        visible: root.claudeGrid !== null

                        UsageCard {
                            id: usageBig
                            width: Math.round((parent.width - Theme.spacingM) * 0.6)
                            height: parent.height
                            cellMax: Theme.iconSizeLarge * 2
                            maxGridHeight: parent.height - Theme.spacingM * 2
                            selectable: true
                            navOnTop: true
                            // it stays alive between visits: come back to the current period
                            Connections {
                                target: root
                                function onCurrentTabChanged() {
                                    if (root.currentTab === "usage")
                                        usageBig.showCurrent();
                                }
                            }
                            selectedDate: root.usageCell ? root.usageCell.date : ""
                            onDaySelected: c => root.usageDate = c.date
                        }

                        Column {
                            id: usageSide
                            width: parent.width - usageBig.width - Theme.spacingM
                            spacing: Theme.spacingM

                            // The chosen day
                            StyledRect {
                                width: parent.width
                                height: dayCol.implicitHeight + Theme.spacingM * 2
                                radius: Theme.cornerRadius
                                color: Theme.chipSurface

                                Column {
                                    id: dayCol
                                    x: Theme.spacingM
                                    y: Theme.spacingM
                                    width: parent.width - Theme.spacingM * 2
                                    spacing: Theme.spacingS

                                    StyledText {
                                        text: root.longDate(root.usageCell ? root.usageCell.date : "", I18n.trFor("kotaBar", "dddd, MMMM d"))
                                        font.pixelSize: Theme.fontSizeMedium
                                        font.weight: Font.Medium
                                        color: Theme.surfaceText
                                    }
                                    StyledText {
                                        readonly property var c: root.usageCell
                                        text: !c ? "" : c.state === "used"
                                            ? (c.partial ? I18n.trFor("kotaBar", "at least %1").arg(root.fmtTokens(c.tokens)) : root.fmtTokens(c.tokens))
                                              + (c.responses ? "  ·  " + (c.partial ? I18n.trFor("kotaBar", "at least %1").arg(I18n.trFor("kotaBar", "%1 replies").arg(c.responses))
                                                                                   : I18n.trFor("kotaBar", "%1 replies").arg(c.responses)) : "")
                                            : c.state === "norecord" ? I18n.trFor("kotaBar", "no record") : I18n.trFor("kotaBar", "not used")
                                        font.pixelSize: Theme.fontSizeSmall
                                        color: Theme.surfaceVariantText
                                    }
                                    Repeater {
                                        model: root.dayAccounts(root.usageCell)
                                        Column {
                                            required property var modelData
                                            width: dayCol.width
                                            spacing: Theme.spacingXS
                                            StatLine {
                                                label: modelData.name
                                                value: root.fmtTokens(modelData.tokens)
                                            }
                                            Rectangle {
                                                width: parent.width
                                                height: Theme.spacingXS
                                                radius: height / 2
                                                color: Theme.withAlpha(modelData.color, 0.2)
                                                Rectangle {
                                                    width: root.usageCell && root.usageCell.tokens > 0 ? parent.width * modelData.tokens / root.usageCell.tokens : 0
                                                    height: parent.height
                                                    radius: parent.radius
                                                    color: modelData.color
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // The billing period shown in the grid
                            StyledRect {
                                readonly property var st: root.periodStats(usageBig.shownPage)
                                width: parent.width
                                height: periodCol.implicitHeight + Theme.spacingM * 2
                                radius: Theme.cornerRadius
                                color: Theme.chipSurface
                                visible: st !== null

                                Column {
                                    id: periodCol
                                    readonly property var st: parent.st
                                    x: Theme.spacingM
                                    y: Theme.spacingM
                                    width: parent.width - Theme.spacingM * 2
                                    spacing: Theme.spacingS

                                    StyledText {
                                        text: I18n.trFor("kotaBar", "Period summary")
                                        font.pixelSize: Theme.fontSizeMedium
                                        font.weight: Font.Medium
                                        color: Theme.surfaceText
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Total")
                                        value: periodCol.st ? (periodCol.st.partial ? I18n.trFor("kotaBar", "at least %1").arg(root.fmtTokens(periodCol.st.tokens)) : root.fmtTokens(periodCol.st.tokens)) : ""
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Active days")
                                        value: periodCol.st ? String(periodCol.st.active) : ""
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Daily average")
                                        value: periodCol.st && periodCol.st.active ? (periodCol.st.partial ? I18n.trFor("kotaBar", "at least %1").arg(root.fmtTokens(periodCol.st.average)) : root.fmtTokens(periodCol.st.average)) : "—"
                                    }
                                    StatLine {
                                        label: I18n.trFor("kotaBar", "Busiest day")
                                        value: periodCol.st && periodCol.st.top ? root.longDate(periodCol.st.top.date, "d MMM") + "  ·  "
                                            + (periodCol.st.partial ? I18n.trFor("kotaBar", "at least %1").arg(root.fmtTokens(periodCol.st.top.tokens)) : root.fmtTokens(periodCol.st.top.tokens)) : "—"
                                    }
                                }
                            }
                        }
                    }

                    StyledText {
                        visible: root.claudeGrid === null
                        width: parent ? parent.width : 0
                        text: I18n.trFor("kotaBar", "No Claude Code usage found yet")
                        wrapMode: Text.WordWrap
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceVariantText
                    }
                }

                TabPage {
                    tabId: "support"
                    Item {
                        width: parent ? parent.width : 0
                        height: parent ? parent.height : 0
                        StyledRect {
                            anchors.centerIn: parent
                            width: Math.min(parent.width, root.columnWidth)
                            height: supportCol.implicitHeight + Theme.spacingL * 2
                            radius: Theme.cornerRadius
                            color: Theme.chipSurface

                            Column {
                                id: supportCol
                                anchors.centerIn: parent
                                width: parent.width - Theme.spacingL * 2
                                spacing: Theme.spacingM

                                DSVGIcon {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    source: root.iconDir + "github.svg"
                                    size: Theme.iconSizeLarge * 2
                                    colorOverride: Theme.surfaceText
                                    asynchronous: false
                                }
                                StyledText {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: root.pluginVersion ? "kotabar " + root.pluginVersion : "kotabar"
                                    font.pixelSize: Theme.fontSizeLarge
                                    font.weight: Font.Medium
                                    color: Theme.surfaceText
                                }
                                StyledText {
                                    width: parent.width
                                    horizontalAlignment: Text.AlignHCenter
                                    text: I18n.trFor("kotaBar", "Free and open source. A star, a bug report or an idea on GitHub helps.")
                                    wrapMode: Text.WordWrap
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceVariantText
                                }
                                Row {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    spacing: Theme.spacingS
                                    DButton {
                                        text: I18n.trFor("kotaBar", "Open on GitHub")
                                        iconName: "open_in_new"
                                        onClicked: Qt.openUrlExternally(root.repoUrl)
                                    }
                                    DButton {
                                        text: I18n.trFor("kotaBar", "Report a problem")
                                        iconName: "bug_report"
                                        variant: "outlined"
                                        onClicked: Qt.openUrlExternally(root.repoUrl + "/issues")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
