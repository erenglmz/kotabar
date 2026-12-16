import QtQuick
import QtQuick.Shapes
import QtQuick.Effects
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.Plugins
import qs.Modules.DDash
import qs.Services
import "KotaCards.js" as KotaCards
import "KotaBar.js" as KotaBar
import "cards/KotaUsageData.js" as UsageData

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

    // Panel: Dux Dash's editable panel (KotaPanel.qml). Until the content is built the popout has the
    // dash's default size (6 columns, 5 rows); then the panel binds its own width and Dux's plugin popout
    // follows the content's height.
    popoutWidth: DashMetrics.widthFor(false, undefined, DashMetrics.defaultGridColumns)
    popoutHeight: DashMetrics.tabDefaultHeight + Theme.navigationHeight + DashMetrics.contentGap + DashMetrics.contentPadding * 2
    // The default account: the Claude account in the default folder, else the first Claude account,
    // else the first one
    readonly property var defaultProvider: {
        const ps = providers || [];
        return ps.find(p => p.id === "claude" && p.account && p.account.default)
            || ps.find(p => p.id === "claude") || ps[0] || null;
    }
    // An empty account selection follows the default. A saved ID must match a provider.
    function limitProviderFor(aid) {
        return aid ? providers.find(p => accountId(p) === aid) ?? null : defaultProvider;
    }

    // Tick every second while an agent runs (duration counts "9 s, 10 s…"); 15 s is enough otherwise
    Timer {
        interval: root.agRunning > 0 ? 1000 : 15000
        running: true
        repeat: true
        onTriggered: root.now = Date.now()
    }

    // ---------- helpers ----------

    function compactTokens(n, millionDecimals, lowerBound = false) {
        if (n === null || n === undefined)
            return "";
        // A count that rounds up to a thousand thousands reads as millions ("1.0M", not "1000k")
        if (n >= 1000000 || (!lowerBound && Math.round(n / 1000) >= 1000)) {
            const tenthsOfMillion = n / 100000;
            const roundedTenths = lowerBound ? Math.floor(tenthsOfMillion) : Math.round(tenthsOfMillion);
            const decimals = millionDecimals ?? (roundedTenths >= 100 ? 0 : 1);
            const scale = 10 ** decimals;
            const millions = lowerBound ? Math.floor(n / (1000000 / scale)) / scale : n / 1000000;
            return millions.toFixed(decimals) + "M";
        }
        if (n >= 1000)
            return lowerBound ? (Math.floor(n / 100) / 10) + "k" : Math.round(n / 1000) + "k";
        return String(n);
    }

    function pctText(n) {
        return I18n.trFor("kotaBar", "%1%").arg(Math.round(n));
    }

    function fmtTokens(n) {
        const value = compactTokens(n);
        if (!value)
            return "";
        return n === 1 ? I18n.trFor("kotaBar", "%1 token").arg(value) : I18n.trFor("kotaBar", "%1 tokens").arg(value);
    }

    // Where a value was read, in the README's words; an unknown source keeps the helper's name
    function sourceName(src) {
        switch (src) {
        case "api":
            return I18n.trFor("kotaBar", "API");
        case "statusline":
            return I18n.trFor("kotaBar", "status line");
        case "rollout":
            return I18n.trFor("kotaBar", "session log");
        case "app-server":
            return I18n.trFor("kotaBar", "app server");
        default:
            return src || "";
        }
    }

    // A plan id as a name ("max" → "Max"); the plan itself is a product name and is not translated
    function planName(plan) {
        return KotaBar.planName(plan);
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
    function cardAccountName(p) {
        return p && multiAccount(p.id) && p.account?.name ? p.account.name : (p?.name ?? "");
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

    // Agent counter (agents card): single agent → "Opus · 7 min"; orchestrator + workers → "1+4"; workers only → "4".
    // A Claude session under another session (an orchestration worker) is a worker, not a lead.
    function agentLeads(running) {
        return running.filter(n => n.kind === "claude" && !n.parent);
    }

    function agentCountText(running) {
        if (running.length === 1)
            return shortModel(running[0]) + " · " + agentDur(running[0]);
        const leads = agentLeads(running).length;
        const workers = running.length - leads;
        return leads > 0 && workers > 0 ? leads + "+" + workers : String(running.length);
    }

    // Agents card summary: no leads → "3 agents"; one or two leads by model, their workers counted
    // ("Opus 5.5 + 2"); more leads by number ("3 sessions + 2", or "3 sessions" without workers).
    // "" when nothing runs.
    function agentSummary(running) {
        if (!running.length)
            return "";
        const leads = agentLeads(running);
        if (!leads.length)
            return (running.length === 1 ? I18n.trFor("kotaBar", "%1 agent") : I18n.trFor("kotaBar", "%1 agents")).arg(running.length);
        const workers = running.length - leads.length;
        if (leads.length > 2)
            return workers > 0 ? I18n.trFor("kotaBar", "%1 sessions + %2").arg(leads.length).arg(workers)
                : I18n.trFor("kotaBar", "%1 sessions").arg(leads.length);
        const models = leads.map(lead => lead.model_label || shortModel(lead));
        const label = models.length === 2 ? I18n.trFor("kotaBar", "%1 + %2").arg(models[0]).arg(models[1]) : models[0];
        return workers > 0 ? I18n.trFor("kotaBar", "%1 + %2").arg(label).arg(workers) : label;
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
    // Without any 5-hour window (weekly-only plans) the weekly one is shown. Without network the
    // helper withholds the old percentage: the window stays on the bar as a dash.
    function barWindows(p) {
        if (!p || !p.windows)
            return [];
        const known = p.windows.filter(w => (w.percent !== null && w.percent !== undefined) || w.offline);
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
        // Minutes round up as on the bar (KotaBar.leftParts): a reset still ahead never reads "0 min"
        let m = Math.max(0, Math.ceil((t - now) / 60000));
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

    // Bar: once a weekly window is past the critical threshold, the provider shows the time left
    // until it resets instead of its percentages (KotaBar.criticalWeekly decides when).
    function criticalLeft(p) {
        const c = KotaBar.criticalWeekly(p, now, critAt);
        return c ? KotaBar.leftParts(c.t, now).map(leftPartText) : [];
    }

    function leftPartText(part) {
        if (part.unit === "d")
            return I18n.trFor("kotaBar", "%1d").arg(part.value);
        if (part.unit === "h")
            return I18n.trFor("kotaBar", "%1h").arg(part.value);
        return I18n.trFor("kotaBar", "%1m").arg(part.value);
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
        return spanName(w);
    }

    // Window length as a modifier, like "5-hour" ("the 7-day window"); the helper's short label is
    // only a fallback
    function spanName(w) {
        const s = w.window_seconds;
        if (!s)
            return w.label || "";
        const h = Math.round(s / 3600);
        return h % 24 === 0 ? I18n.trFor("kotaBar", "%1-day").arg(h / 24) : I18n.trFor("kotaBar", "%1-hour").arg(h);
    }

    function windowDetail(w, p) {
        if (w.offline) {
            // No network: the old percentage is withheld; the reset time is still known
            const off = I18n.trFor("kotaBar", "Offline · no current value");
            return w.resets_at && !w.reset_passed ? off + " · " + untilText(w.resets_at) : off;
        }
        if (w.reset_passed)
            return I18n.trFor("kotaBar", "Reset · waiting for a new value");
        // If the provider is fresh but this window is old (e.g. a model-specific weekly that only the
        // API returns), the age is shown on the window itself
        const own = w.stale && !(p && p.stale) ? agoText(w.measured_at, true) : "";
        let s;
        if (w.not_started)
            s = I18n.trFor("kotaBar", "Not used · the %1 window starts on first use").arg(spanName(w));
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

    // The same errors in a few words, for small cards; the full text goes in their tooltip
    function shortErrorText(p) {
        const e = p ? p.error : null;
        if (!e)
            return "";
        switch (e.code) {
        case "needs_auth":
            return I18n.trFor("kotaBar", "Login invalid");
        case "token_expired":
        case "no_cli":
            return I18n.trFor("kotaBar", "Login expired");
        case "rate_limited":
            return I18n.trFor("kotaBar", "Rate limited");
        case "forbidden":
            return I18n.trFor("kotaBar", "Access denied");
        case "network":
            return I18n.trFor("kotaBar", "Server unreachable");
        case "bad_response":
            return I18n.trFor("kotaBar", "Unreadable response");
        case "auth_unreadable":
            return I18n.trFor("kotaBar", "Login unreadable");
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

        text: value < 0 ? "—" : root.pctText(value)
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
                    readonly property var timeLeft: root.criticalLeft(prov)
                    spacing: Theme.spacingXS
                    anchors.verticalCenter: parent.verticalCenter

                    Logo {
                        which: group.prov ? group.prov.id : ""
                        pulsing: root.agRunning > 0 && !!group.prov && root.accountBusy(group.prov)
                        size: root.iconSize
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    // Weekly limit critical: the time left until it resets, in place of the percentages
                    StyledText {
                        visible: group.timeLeft.length > 0
                        text: group.timeLeft.join(" ")
                        color: Theme.error
                        font.pixelSize: root.textSize
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Repeater {
                        model: group.timeLeft.length > 0 ? 0 : group.wins.length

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
                                value: cell.win && cell.win.percent !== null && cell.win.percent !== undefined ? Math.round(cell.win.percent) : -1
                                baseColor: root.levelColor(group.prov, cell.win, Theme.widgetTextColor)
                                font.pixelSize: root.textSize
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }
                }
            }

            // Running agents show only as a pulsing logo, without text. A provider on the bar pulses its
            // own logo; one that is not on the bar (e.g. its quota is disabled) gets a pulsing logo here.
            // The chip is hidden when it has nothing to show, so it leaves no spacing behind.
            Row {
                id: agentChip
                readonly property var offBar: root.agRunning > 0 ? ["claude", "codex"].filter(id => root.providerBusy(id) && !root.providerShown(id)) : []
                visible: offBar.length > 0
                spacing: Theme.spacingXS
                anchors.verticalCenter: parent.verticalCenter

                Repeater {
                    model: agentChip.offBar
                    Logo {
                        required property string modelData
                        which: modelData
                        pulsing: true
                        size: root.iconSize
                        anchors.verticalCenter: parent.verticalCenter
                    }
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
                    readonly property var timeLeft: root.criticalLeft(prov)
                    spacing: 0
                    anchors.horizontalCenter: parent.horizontalCenter

                    Logo {
                        which: vgroup.prov ? vgroup.prov.id : ""
                        pulsing: root.agRunning > 0 && !!vgroup.prov && root.accountBusy(vgroup.prov)
                        size: root.iconSize
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    // Weekly limit critical: the time left, one unit per line to stay narrow
                    Repeater {
                        model: vgroup.timeLeft
                        StyledText {
                            required property string modelData
                            text: modelData
                            color: Theme.error
                            font.pixelSize: root.textSize
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                    }
                    // Otherwise as in the horizontal bar: 5-hour + weekly if critical, stacked
                    Repeater {
                        model: vgroup.timeLeft.length > 0 ? 0 : vgroup.wins.length
                        Pct {
                            required property int index
                            readonly property var win: vgroup.wins[index] || null
                            value: win && win.percent !== null && win.percent !== undefined ? Math.round(win.percent) : -1
                            baseColor: root.levelColor(vgroup.prov, win, Theme.widgetTextColor)
                            font.pixelSize: root.textSize
                            anchors.horizontalCenter: parent.horizontalCenter
                        }
                    }
                }
            }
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

    component UsageCard: StyledRect {
        id: uc
        readonly property real gap: Theme.spacingXS
        readonly property real pad: Theme.spacingXS
        readonly property real navSize: Theme.buttonHeightXS
        // A billing period is 35 days: always 7 columns × 5 rows, as the panel showed them before the
        // dash grid. The squares keep their usual size (they shrink only when the card is too small) and
        // the grid is centered in the card, so a larger card gets margins, not giant squares.
        readonly property int dayCount: 35
        readonly property var geometry: {
            const availableW = Math.max(0, pager.width - pad * 2);
            const availableH = Math.max(0, pager.height - pad * 2);
            const side = Math.max(0, Math.min(Theme.iconSizeLarge, (availableW - gap * 6) / 7, (availableH - gap * 4) / 5));
            return {cols: 7, rows: 5, side: side};
        }
        readonly property int pageCount: root.claudeGrid && root.claudeGrid.pages ? root.claudeGrid.pages.length : 0
        readonly property int currentPage: root.claudeGrid ? root.claudeGrid.current_page : 0
        property bool ready: false

        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        radius: Theme.cornerRadius
        color: Theme.chipSurface

        StyledText {
            x: uc.pad
            y: uc.pad + (uc.navSize - height) / 2
            width: Math.max(0, uc.width - uc.pad * 2 - uc.navSize * 2 - Theme.spacingS)
            elide: Text.ElideRight
            readonly property var st: root.periodDates(pager.currentIndex)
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
            x: uc.width - uc.pad - uc.navSize * 2 - Theme.spacingXS
            y: uc.pad
            buttonSize: uc.navSize
            iconSize: Theme.iconSizeSmall
            iconName: "chevron_left"
            iconColor: Theme.onSurfaceVariant
            enabled: pager.currentIndex > 0
            onClicked: pager.decrementCurrentIndex()
        }

        DListView {
            id: pager
            y: uc.navSize + uc.pad * 2
            width: uc.width
            height: Math.max(0, uc.height - y)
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
                    x: Math.round((pager.width - width) / 2)
                    y: Math.round((pager.height - height) / 2)
                    columns: uc.geometry.cols
                    columnSpacing: uc.gap
                    rowSpacing: uc.gap

                    Repeater {
                        model: uc.dayCount

                        StyledRect {
                            id: sq
                            required property int index
                            readonly property var c: pageItem.page && pageItem.page.cells ? pageItem.page.cells[index] || null : null

                            width: uc.geometry.side
                            height: width
                            radius: Math.min(Theme.cornerRadiusS, width / 2)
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

                            StateLayer {
                                id: hover
                                stateColor: Theme.surfaceText
                                tooltipText: root.gridTip(sq.c)
                                tooltipSide: "top"
                            }
                        }
                    }
                }
            }
        }

        DActionButton {
            x: uc.width - uc.pad - uc.navSize
            y: uc.pad
            buttonSize: uc.navSize
            iconSize: Theme.iconSizeSmall
            iconName: "chevron_right"
            iconColor: Theme.onSurfaceVariant
            enabled: pager.currentIndex < uc.pageCount - 1
            onClicked: pager.incrementCurrentIndex()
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
                    id: arHeadLine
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
                            // The model elides before it reaches the time and tokens on the right
                            width: Math.min(implicitWidth, Math.max(0, arHeadLine.width - meta.implicitWidth - Theme.spacingS
                                - Theme.iconSizeSmall - head.spacing - (ar.waiting ? Theme.iconSizeSmall + head.spacing : 0)))
                            elide: Text.ElideRight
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
                        width: Math.max(0, parent.width - (arAccount.text !== "" ? arAccount.width + Theme.spacingS : 0))
                        elide: Text.ElideRight
                        text: ar.waiting ? I18n.trFor("kotaBar", "Awaiting approval") : (ar.node.name || "")
                        font.pixelSize: Theme.fontSizeSmall
                        color: ar.waiting ? Theme.warning : Theme.surfaceVariantText
                    }
                    StyledText {
                        id: arAccount
                        anchors.right: parent.right
                        width: Math.min(implicitWidth, parent.width / 2)
                        elide: Text.ElideRight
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
    // Show as many agents as fit (running first, then recently finished), and count the rest.
    component AgentCard: StyledRect {
        id: agc
        readonly property var runRows: root.flatten(root.agTree, 0)
        readonly property real rowStep: (probe.item ? probe.item.height : Theme.fontSizeMedium * 3) + Theme.spacingS
        readonly property real room: height - Theme.spacingM * 2 - head.height - more.height - Theme.spacingS * 2
        readonly property int capacity: Math.max(0, Math.floor(room / rowStep))
        readonly property int runShown: Math.min(runRows.length, capacity)
        // the "Recently finished" label takes a row's place
        readonly property int doneShown: Math.min(root.agFresh.length, Math.max(0, capacity - runShown - 1))
        readonly property int hidden: runRows.length - runShown + root.agFresh.length - doneShown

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

            // Not loaded yet: a dash; nothing running: the title alone
            StyledText {
                visible: root.ag === null
                text: "—"
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }

            Repeater {
                model: agc.runRows.slice(0, agc.runShown)
                AgentRow {
                    required property var modelData
                    node: modelData.node
                    depth: modelData.depth
                }
            }

            SectionLabel {
                visible: agc.doneShown > 0
                text: I18n.trFor("kotaBar", "Recently finished")
            }
            Repeater {
                model: root.agFresh.slice(0, agc.doneShown)
                AgentRow {
                    required property var modelData
                    node: modelData
                }
            }
        }

        StyledText {
            id: more
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingM
            opacity: agc.hidden > 0 ? 1 : 0
            text: I18n.trFor("kotaBar", "+%1 more in the Agent tab").arg(agc.hidden)
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }
    }

    // ---------- panel data ----------
    // Everything the panel keeps lives in the plugin's data (PluginService save/loadPluginData):
    //   "tabs"             [{ id, enabled }]: the tabs' order and which are shown (Dux's dashTabs)
    //   "tabPosition"      auto / left / right / bottom / center (Dux's dashTabPosition)
    //   "tabsEvenlySpaced" bool (Dux's dashTabsEvenlySpaced)
    //   "layout.<tab>"     the tab's cards [{ id: "<type>#<n>", w, h, col, row, <options> }];
    //                      null (or missing) = the tab's default layout, [] = empty
    //   "panel.<tab>"      { columns, rows }: the tab's panel size; a default value is left out, null = default
    // Older keys (panoLayout, panoAccounts, panoAccount) are no longer read; "supportTab" only seeds
    // "tabs" until that is first saved.
    function saveData(key, value) {
        (pluginService || PluginService).savePluginData(pluginId, key, value);
    }
    function loadData(key, fallback) {
        return (pluginService || PluginService).loadPluginData(pluginId, key, fallback);
    }

    property var tabsSetting: readTabs()
    property string tabPosition: readTabPosition()
    property bool tabsEvenlySpaced: loadData("tabsEvenlySpaced", true) !== false
    property var tabLayouts: readTabLayouts()
    property var panelSizes: readPanelSizes()
    Connections {
        target: root.pluginService || PluginService
        function onPluginDataChanged(changedId) {
            if (changedId !== root.pluginId)
                return;
            root.tabsSetting = root.readTabs();
            root.tabPosition = root.readTabPosition();
            root.tabsEvenlySpaced = root.loadData("tabsEvenlySpaced", true) !== false;
            root.tabLayouts = root.readTabLayouts();
            root.panelSizes = root.readPanelSizes();
        }
    }

    // As Dux's DashRegistry.tabEntries: the saved order first, then any tab it does not list (shown)
    function readTabs() {
        const v = loadData("tabs", null);
        const out = [];
        if (Array.isArray(v)) {
            for (const t of v)
                if (t && KotaCards.TAB_IDS.indexOf(t.id) >= 0 && !out.some(o => o.id === t.id))
                    out.push({ "id": t.id, "enabled": t.enabled !== false });
        } else if (loadData("supportTab", true) === false) {
            out.push({ "id": "support", "enabled": false });
        }
        for (const id of KotaCards.TAB_IDS)
            if (!out.some(o => o.id === id))
                out.push({ "id": id, "enabled": true });
        if (!Array.isArray(v))
            out.sort((a, b) => KotaCards.TAB_IDS.indexOf(a.id) - KotaCards.TAB_IDS.indexOf(b.id));
        return out;
    }
    function readTabPosition() {
        const v = loadData("tabPosition", "auto");
        return KotaCards.TAB_POSITIONS.indexOf(v) >= 0 ? v : "auto";
    }
    function readTabLayouts() {
        const out = {};
        for (const id of KotaCards.TAB_IDS) {
            const v = loadData("layout." + id, null);
            out[id] = Array.isArray(v) ? v : null;
        }
        return out;
    }
    function readPanelSizes() {
        const out = {};
        for (const id of KotaCards.TAB_IDS) {
            const v = loadData("panel." + id, null);
            out[id] = v !== null && typeof v === "object" && !Array.isArray(v) ? v : null;
        }
        return out;
    }
    function setTabLayout(tabId, items) {
        saveData("layout." + tabId, Array.isArray(items) ? items : null);
    }
    function setPanelSize(tabId, size) {
        saveData("panel." + tabId, size);
    }
    function tabText(id) {
        switch (id) {
        case "limit":
            return I18n.trFor("kotaBar", "Limit");
        case "agent":
            return I18n.trFor("kotaBar", "Agent");
        case "usage":
            return I18n.trFor("kotaBar", "Usage");
        case "support":
            return I18n.trFor("kotaBar", "Support");
        default:
            return I18n.trFor("kotaBar", "Dashboard");
        }
    }
    // The tab the panel shows
    property string currentTab: ""

    // Card bodies instantiated in this file's scope.
    readonly property Component agentCardComponent: Component {
        AgentCard {}
    }
    readonly property Component agentSpaceComponent: Component {
        AgentSpace {}
    }
    readonly property Component logoComponent: Component {
        Logo {}
    }
    readonly property Component usageCardComponent: Component {
        UsageCard {}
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
    readonly property string pluginVersion: ((pluginService || PluginService).availablePlugins[pluginId] || {}).version || ""
    readonly property string repoUrl: "https://github.com/erenglmz/kotabar"

    // ---------- limit history ----------
    // kotaBar's measurement log (history.py), shared by the limit chart cards (cards/KotaLimitChartCard):
    // read while the panel is on screen and a chart card is live, at once and then every 60 s.
    // { account id: { window id: [[t, percent, resets_at, source], ...] } }, null until first read.
    property var limitHistory: null
    property bool limitHistoryFailed: false
    readonly property real maxHistorySpan: 35 * 86400
    // Instance ids are local to a tab. During a tab transition both cards may be live.
    property var historyCards: []
    function wantHistory(card, wanted) {
        const next = historyCards.filter(other => other && other !== card);
        if (wanted)
            next.push(card);
        historyCards = next;
    }
    function loadHistory() {
        Proc.runCommand("kotaBar.history", ["python3", "-I", helperPath, "history", "--since", String(maxHistorySpan)],
            (out, code) => {
                if (code !== 0) {
                    root.limitHistoryFailed = true;
                    return;
                }
                try {
                    const accounts = JSON.parse(out).accounts;
                    if (!accounts || typeof accounts !== "object" || Array.isArray(accounts)) {
                        root.limitHistoryFailed = true;
                        return;
                    }
                    root.limitHistory = accounts;
                    root.limitHistoryFailed = false;
                } catch (e) {
                    root.limitHistoryFailed = true;
                }
            }, 0, 20000, root);
    }
    Timer {
        interval: 60000
        repeat: true
        triggeredOnStart: true
        running: root.panelShown && root.historyCards.length > 0
        onTriggered: root.loadHistory()
    }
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
    // ---------- Usage tab ----------
    readonly property var usageDays: UsageData.cellsByDay(claudeGrid)
    readonly property real usageToday: UsageData.dayNumber(gridCell("")?.date)
    readonly property var currentUsagePage: claudeGrid?.pages?.[claudeGrid.current_page] ?? null
    readonly property var currentUsageDays: UsageData.periodWindow(usageDays, currentUsagePage, usageToday)

    function gridCell(date) {
        const pages = claudeGrid && claudeGrid.pages ? claudeGrid.pages : [];
        for (const pg of pages)
            for (const c of pg.cells || [])
                if (date ? c.date === date : c.today)
                    return c;
        return null;
    }
    function longDate(iso, fmt) {
        if (!iso)
            return "";
        const p = iso.split("-");
        return new Date(+p[0], +p[1] - 1, +p[2]).toLocaleDateString(I18n.locale(), fmt);
    }
    // The inclusive dates shown in the usage grid header.
    function periodDates(index) {
        const pg = claudeGrid && claudeGrid.pages ? claudeGrid.pages[index] : null;
        if (!pg)
            return null;
        const last = new Date(pg.end + "T12:00:00");      // pg.end is the next period's first day
        last.setDate(last.getDate() - 1);
        const lastIso = Qt.formatDate(last, "yyyy-MM-dd");
        return { "start": pg.start, "end": lastIso };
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
            // A long value (an account name) elides instead of running over its label
            width: Math.min(implicitWidth, Math.max(0, parent.width - statLabel.implicitWidth - Theme.spacingS))
            elide: Text.ElideRight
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
    function agentNodeFor(id) {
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
        property bool selected: root.agentSel === node.id
        readonly property int tier: root.modelTier(node)
        readonly property color tint: root.nodeColor(node)
        readonly property real stroke: selected ? Theme.outlineWidthFocused : Theme.outlineWidth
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

    // The panel hosts each tab's grid or the fixed Support page.
    popoutContent: Component {
        KotaPanel {
            kota: root
        }
    }

    // The agent space: the forest of running agents, scaled down to fit, pannable; a node opens its
    // details. The card supplies its own selection state so multiple spaces can coexist.
    component AgentSpace: StyledRect {
                            id: space
                            radius: Theme.cornerRadius
                            color: Theme.chipSurface
                            clip: true

                            property var selection: root
                            readonly property var selectedNode: root.agentNodeFor(selection.agentSel || selection.agentHover)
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
                                selection.agentSel = "";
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
                                onClicked: space.selection.agentSel = ""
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
                                            selected: space.selection.agentSel === slot.node.id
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
                                            onContainsMouseChanged: {
                                                if (containsMouse)
                                                    space.selection.agentHover = slot.node.id;
                                                else if (space.selection.agentHover === slot.node.id)
                                                    space.selection.agentHover = "";
                                            }
                                            onClicked: space.selection.agentSel = dot.selected ? "" : slot.node.id
                                        }
                                    }
                                }
                            }

                            StyledText {
                                anchors.centerIn: parent
                                visible: root.agentLayout.nodes.length === 0
                                text: root.ag === null ? "—" : I18n.trFor("kotaBar", "No agents running")
                                font.pixelSize: Theme.fontSizeMedium
                                color: Theme.surfaceVariantText
                            }


                            // details of the picked node: plain text at the top left, no card of its own
                            Item {
                                visible: space.selectedNode !== null
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.margins: Theme.spacingS
                                width: Math.min(parent.width - Theme.spacingM * 2, Theme.listItemHeight * 5)
                                height: Math.min(parent.height - Theme.spacingM * 2, detCol.implicitHeight + Theme.spacingM * 2)
                                clip: true

                                Column {
                                    id: detCol
                                    readonly property var n: space.selectedNode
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
