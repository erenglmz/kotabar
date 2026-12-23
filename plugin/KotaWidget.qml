import QtQuick
import QtQuick.Shapes
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.Plugins
import qs.Modules.DBar.Widgets
import qs.Modules.DDash
import qs.Services
import "KotaCards.js" as KotaCards
import "KotaBar.js" as KotaBar
import "KotaAgents.js" as KotaAgents
import "cards/KotaUsageData.js" as UsageData
import "cards"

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
    // Recently finished agents the panel lists. While the panel is on screen, seen rows may be retained:
    // opening the panel on another monitor closes this one's twin, which marks these agents seen, and
    // the helper drops them a moment later. Applied at once, the agent column collapsed in the panel
    // just opened and it blinked. The panel keeps them until it is off screen, then catches up.
    property var agFresh: []
    property bool panelShown: false
    onAgFreshLiveChanged: syncFresh()
    onPanelShownChanged: {
        reportPanel(panelShown);
        syncFresh();
        if (panelShown) {
            now = Date.now();     // the closed panel's clock may be 15 s behind
            loadAccountOrder();
        }
    }
    // One entry per bar instance: opening the panel on another monitor closes this one's just after
    readonly property string panelKey: String(root)
    function reportPanel(open) {
        const service = pluginService || PluginService;
        const all = Object.assign({}, service.getGlobalVar(pluginId, "openPanels", {}));
        if (open === (panelKey in all))
            return;
        if (open)
            all[panelKey] = true;
        else
            delete all[panelKey];
        service.setGlobalVar(pluginId, "openPanels", all);
    }
    Component.onDestruction: reportPanel(false)
    onAgTreeChanged: syncFresh()
    readonly property string freshDay: new Date(now).toDateString()
    onFreshDayChanged: syncFresh()

    // An agent running again is in the live tree: its finished copy is not listed beside it (one node
    // per id, so a picked id opens one node's details)
    function syncFresh() {
        const running = new Set();
        for (const row of flatten(agTree, 0)) {
            running.add(row.node.id);
            if (row.node.active_turn_id)
                running.add(row.node.active_turn_id);
        }
        const candidates = new Map();
        for (const n of (panelShown ? agFresh.concat(agFreshLive) : agFreshLive)) {
            if (!running.has(n.id) && new Date(n.finished_at).toDateString() === freshDay)
                candidates.set(n.id, n);
        }
        agFresh = Array.from(candidates.values())
            .sort((a, b) => Date.parse(b.finished_at) - Date.parse(a.finished_at))
            .slice(0, 3);
    }
    readonly property int agRunning: ag ? (ag.running_count || 0) : 0
    readonly property string helperPath: decodeURIComponent(Qt.resolvedUrl("helper/kotabar.py").toString().replace(/^file:\/\//, ""))

    // The followed accounts' ids in the Settings → Accounts order (the state lists them provider by
    // provider), for the panel's default layouts. Read when accounts come or go and when the panel
    // opens. The bar keeps the state's order.
    property var accountOrder: []
    readonly property string accountSet: providers.map(p => accountId(p)).join("\n")
    onAccountSetChanged: loadAccountOrder()
    function loadAccountOrder() {
        // No command id: Proc keeps one callback per id, and every monitor's widget needs its own
        Proc.runCommand("", ["python3", "-I", helperPath, "accounts", "--json"], (out, code) => {
            if (code !== 0)
                return;
            try {
                root.accountOrder = JSON.parse(out).accounts.map(a => a.id);
            } catch (e) {
                console.warn("kotaBar: could not read the account list:", e);
            }
        }, 0, 10000, root);
    }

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

    // Tick every second only while the open panel counts a running agent's duration ("9 s, 10 s…"); the
    // bar and its tooltip show minutes, for which 15 s is enough
    Timer {
        interval: root.panelShown && root.agRunning > 0 ? 1000 : 15000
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

    function fmtTokens(n, lowerBound = false) {
        const value = compactTokens(n, undefined, lowerBound);
        if (!value)
            return "";
        return n === 1 ? I18n.trFor("kotaBar", "%1 token").arg(value) : I18n.trFor("kotaBar", "%1 tokens").arg(value);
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
        return l.split(" ")[0] || agentProgram(n);
    }

    // A node's caption in the agent space: which account and model it is ("main Sonnet 5.5"); a provider
    // with one followed account needs no account name ("GPT-6.2 Astra"). No effort. The task shows in the details card.
    function nodeCaption(n) {
        if (n.kind === "hermes")
            return n.model_label || agentProgram(n);
        const codex = n.kind === "codex";
        const many = providers.filter(p => (p.id === "codex") === codex).length > 1;
        return (many ? nodeAccountName(n) + " " : "") + (n.model_label || shortModel(n));
    }

    // The program an agent runs in
    function agentProgram(n) {
        return n.kind === "codex" ? "Codex" : n.kind === "hermes" ? "Hermes" : "Claude";
    }

    function agentLogo(n) {
        return n.kind === "hermes" ? iconDir + "hermes.svg" : logoFor(n.kind === "codex" ? "codex" : "claude");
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
        // On a light surface the slot's own dark tone: its light one can hardly be seen there
        return a ? (Theme.isLightMode ? a.onContainer : a.container) : Theme.primary;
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
    // Hermes has its own logins, which kotabar does not read: it is on no account.
    function nodeAccount(n) {
        return n.account || (n.kind === "codex" || n.kind === "hermes" ? "" : "claude");
    }
    function nodeAccountKnown(n) {
        const id = n ? nodeAccount(n) : "";
        return id !== "" && providers.some(x => accountId(x) === id);
    }
    function agentTint(n) {
        const p = providers.find(x => accountId(x) === nodeAccount(n));
        return provTint(p);
    }
    // Does this account have a running agent: its bar logo is highlighted
    function accountBusy(p) {
        const id = accountId(p);
        return runningNodes().some(n => nodeAccount(n) === id);
    }

    // The providers (claude / codex) that need a logo of their own on the bar for a running agent.
    // Decided per account: the agent's account is not on the bar (no reading yet) and was not kept off
    // it on purpose (switched off in the settings, or unused), whatever the provider's other accounts
    // do. An agent of no followed account is decided by the provider's accounts together.
    function offBarProviders() {
        const shown = shownProviders();
        const running = runningNodes();
        return ["claude", "codex"].filter(id => running.some(n => {
            if (n.kind === "hermes" || (n.kind === "codex") !== (id === "codex"))
                return false;
            const own = providers.find(p => accountId(p) === nodeAccount(n));
            if (own)
                return !shown.some(p => accountId(p) === accountId(own)) && !barHidden(own);
            return !shown.some(p => p.id === id) && !providers.some(p => p.id === id && barHidden(p));
        }));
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
        // A reset is a new, unused window on the bar. Keep the helper's original reading
        // for the panel and measurement history, and never expose a percentage offline.
        const session = p.windows.filter(w => w.id === "session").map(w =>
            w.reset_passed && !w.offline ? Object.assign({}, w, {percent: 0}) : w);
        const weekly = p.windows.filter(w => w.id === "weekly"
            && (typeof w.percent === "number" || w.offline));
        if (session.length === 0)
            return weekly;
        return session.concat(weekly.filter(w => !w.offline && w.percent >= critAt));
    }

    // Settings → Bar (the plugin's data): accounts switched off, unused accounts hidden, the busy logo and percentage's
    // color, the account marks. All default to the bar as it always was.
    //   "barHidden"      [account id]: accounts not shown on the bar
    //   "barHideUnused"  bool: hide an account whose 5-hour and weekly use are 0% or unknown
    //   "barBusyColor"   bool: the logo and percentages of a busy account take the theme color
    //   "barAccountMark" bool: with several accounts of a provider, each shows its mark beside the logo
    //   "barPace"        bool: an arrow beside a percentage that runs ahead of or behind its window's time
    property var barHiddenIds: KotaBar.cleanHiddenIds(loadData("barHidden", []))
    property bool barHideUnused: loadData("barHideUnused", false) === true
    property bool barBusyColor: loadData("barBusyColor", true) !== false
    property bool barAccountMark: loadData("barAccountMark", false) === true
    property bool barPace: loadData("barPace", true) !== false
    // Points of use ahead of (or behind) the window's passed time that make a pace arrow
    readonly property int paceMargin: 10

    function readBarSettings() {
        barHiddenIds = KotaBar.cleanHiddenIds(loadData("barHidden", []));
        barHideUnused = loadData("barHideUnused", false) === true;
        barBusyColor = loadData("barBusyColor", true) !== false;
        barAccountMark = loadData("barAccountMark", false) === true;
        barPace = loadData("barPace", true) !== false;
    }

    function barHidden(p) {
        return KotaBar.hiddenFromBar(p, barHiddenIds, barHideUnused, agRunning > 0 && accountBusy(p));
    }

    // The mark beside an account's logo ("" when marks are off or the provider has one account)
    function barMark(p) {
        if (!barAccountMark || !p || !multiAccount(p.id))
            return "";
        const group = providers.filter(x => x.id === p.id);
        const marks = KotaBar.accountMarks(group.map(x => x.account && x.account.name ? x.account.name : x.name));
        return marks[group.findIndex(x => accountId(x) === accountId(p))] || "";
    }

    function shownProviders() {
        return providers.filter(p => barWindows(p).length > 0 && !barHidden(p));
    }

    function levelColor(p, w, normal) {
        if (!w || w.percent === null || w.percent === undefined)
            return Theme.surfaceVariantText;
        // Staleness is per window: a provider can be fresh while one of its windows is old
        if (windowStale(w, p))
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

    // Bar: a critical weekly window shows the time left until it resets in place of its
    // percentage (KotaBar.criticalWeekly decides when).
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

    function windowStale(w, p) {
        return w.stale === undefined ? !!p?.stale : w.stale;
    }

    function ageText(p) {
        return p ? agoText(p.measured_at, p.stale) : "";
    }

    // Fresh readings need no age on the card surface; stale readings always have a label.
    readonly property int ageShowMinutes: 10

    function agoText(measuredAt, stale) {
        const t = Date.parse(measuredAt || "");
        if (!stale && (isNaN(t) || (now - t) / 60000 < ageShowMinutes))
            return "";
        const age = measuredAgo(measuredAt);
        return stale ? (age ? I18n.trFor("kotaBar", "last known · %1").arg(age)
            : I18n.trFor("kotaBar", "stale")) : age;
    }

    // What is wrong with an account's reading as a whole, short; "" for a good, recent one. A card says
    // it once, in its caption, instead of under every window.
    function providerStatus(p) {
        if (!p)
            return "";
        if (p.limit_reached)
            return I18n.trFor("kotaBar", "Limit reached");
        if (p.offline || (p.windows || []).some(w => w.offline))
            return I18n.trFor("kotaBar", "Offline");
        if (p.stale)
            return measuredAgo(p.measured_at) || I18n.trFor("kotaBar", "stale");
        return ageText(p);
    }

    // One window in full: its percentage, when it resets, and (unless the caller says it for all the
    // windows at once) how old the measurement is.
    function windowTip(w, p, withAge = true) {
        let value;
        if (w.offline)
            value = [I18n.trFor("kotaBar", "Offline"), resetTip(w)].filter(Boolean).join(" · ");
        else if (w.reset_passed)
            value = I18n.trFor("kotaBar", "Reset · waiting for a new value");
        else {
            const pct = typeof w.percent === "number" ? pctText(w.percent) : "—";
            const start = w.not_started ? I18n.trFor("kotaBar", "The %1 window starts on first use").arg(spanName(w)) : "";
            value = [pct, start, resetTip(w), withAge ? windowAge(w, p) : ""].filter(Boolean).join(" · ");
        }
        return windowLabel(w) + ": " + value;
    }

    function resetTip(w) {
        return w.not_started || w.reset_passed || !w.resets_at ? "" : untilText(w.resets_at) + " → " + clockText(w.resets_at);
    }

    function windowAge(w, p) {
        return [windowStale(w, p) ? I18n.trFor("kotaBar", "stale") : "", measuredAgo(w.measured_at || p?.measured_at)].filter(Boolean).join(" · ");
    }

    // An account's windows, a line each under its name. The measurements' age is in the first line when
    // it is the same for every window, as it is almost always.
    function limitTip(p, windows) {
        const ages = windows.filter(w => !w.offline && !w.reset_passed).map(w => windowAge(w, p));
        const shared = ages.length > 0 && ages.every(a => a === ages[0]) ? ages[0] : "";
        const lines = windows.map(w => windowTip(w, p, shared === ""));
        const error = p.limit_reached ? I18n.trFor("kotaBar", "Limit reached") : shortErrorText(p);
        if (error && !windows.some(w => w.offline))
            lines.push(error);
        return [[cardAccountName(p), shared].filter(Boolean).join(" · ")].concat(lines).filter(Boolean).join("\n");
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
        // No network: the old percentage is withheld and the caption says so; the reset time is still known
        if (w.offline)
            return resetTip(w);
        if (w.reset_passed)
            return I18n.trFor("kotaBar", "Reset · waiting for a new value");
        // If the provider is fresh but this window is old (e.g. a model-specific weekly that only the
        // API returns), the age is shown on the window itself
        const own = windowStale(w, p) && !p?.stale ? agoText(w.measured_at, true) : "";
        let s;
        if (!w.not_started && w.resets_at)
            s = resetTip(w);  // time left → reset time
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

    // Short errors for small cards and tooltips.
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
    // A window's pace arrow on the bar (Settings → Bar): up when its use runs ahead of its time
    component PaceArrow: DIcon {
        property var prov: null
        property var win: null
        readonly property string pace: root.barPace ? KotaBar.pace(win, prov, root.paceMargin) : ""
        visible: pace !== ""
        opacity: 0.8
        name: pace === "up" ? "arrow_upward" : "arrow_downward"
        size: root.textSize
    }

    component Pct: NumericText {
        id: pct
        property int value: -1
        property bool estimated: false
        property color baseColor: Theme.widgetTextColor
        property bool steady: false
        property int _prev: -1

        text: value < 0 ? "—" : (estimated ? "~" : "") + root.pctText(value)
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

        onSteadyChanged: {
            if (steady) {
                flashAnim.stop();
                glow.opacity = 0;
            }
        }

        onValueChanged: {
            if (!steady && _prev >= 0 && value > _prev)
                flashAnim.restart();
            _prev = value;
        }
    }

    component Logo: DSVGIcon {
        property string which
        // A running agent keeps the logo steadily lit in the selected color.
        property bool busy: false
        property bool accentWhenBusy: root.barBusyColor
        property var tint: null            // the account's color when a provider has several accounts
        source: root.logoFor(which)
        colorOverride: tint ? tint : (busy && accentWhenBusy ? Theme.primary : Theme.widgetIconColor)
        asynchronous: false
    }

    component Dot: StyledText {
        text: "·"
        color: Theme.widgetInactiveIconColor
    }

    // ---------- bar pill ----------

    // What Dux's PillTooltip reads from a bar widget; a plugin's own pill is not reachable from here
    Item {
        id: tipPill
        readonly property var parentScreen: root.parentScreen
        readonly property var axis: root.axis
        readonly property bool isVerticalOrientation: root.axis?.isVertical ?? false
        readonly property real barThickness: root.barThickness
        readonly property real barSpacing: root.barSpacing
        // As Dux's BarPill has it: a side bar on a lower screen
        readonly property real minTooltipY: isVerticalOrientation && (parentScreen?.y ?? 0) > 0 ? barThickness + barSpacing : 0
        readonly property var popoutTarget: QtObject {
            readonly property bool shouldBeVisible: root.interactionActive
        }
        signal pressedAt
        signal clicked
    }

    // Dux's own box holds one line; this content has one per window
    // Dux breaks a tooltip's long line inside a word: broken here at the spaces first
    FontMetrics {
        id: tipMetrics
        font.family: Theme.fontFamily
        font.pixelSize: Theme.fontSizeSmall
    }
    function wrapTip(text) {
        return wrapWords(text, Theme.tooltipMaxWidth - Theme.spacingXS, s => tipMetrics.advanceWidth(s));
    }
    function wrapWords(text, width, measure) {
        return text.split("\n").map(line => {
            const out = [];
            for (const word of line.split(" ")) {
                const joined = out.length ? out[out.length - 1] + " " + word : word;
                if (out.length && measure(joined) <= width)
                    out[out.length - 1] = joined;
                else
                    out.push(word);
            }
            return out.join("\n");
        }).join("\n");
    }
    component BarTip: PillTooltip {
        id: barTip
        pill: tipPill
        customContent: Component {
            StyledText {
                text: barTip.text
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.tooltipText
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap     // the box has a widest size
                // The box takes its width from this text: elided to a box still empty it would stay empty
                elide: Text.ElideNone
            }
        }
    }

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
            // percentage change) would destroy and rebuild the delegates, resetting the glow (measured 2026-12-01: over 5 updates the array model created 6 times, the count model once).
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

                    // Logo, and with several accounts of one provider (Settings → Bar) the account's mark
                    Row {
                        spacing: Theme.spacingXXS
                        anchors.verticalCenter: parent.verticalCenter

                        Logo {
                            id: groupLogo
                            which: group.prov ? group.prov.id : ""
                            busy: root.agRunning > 0 && !!group.prov && root.accountBusy(group.prov)
                            size: root.iconSize
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        StyledText {
                            visible: text !== ""
                            text: root.barMark(group.prov)
                            color: Theme.widgetTextColor
                            font.pixelSize: root.textSize
                            font.weight: Theme.fontWeightMedium
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                    Repeater {
                        model: group.wins.length

                        Row {
                            id: cell
                            required property int index
                            readonly property var win: group.wins[index] || null
                            readonly property bool countdown: win?.id === "weekly" && group.timeLeft.length > 0
                            spacing: Theme.spacingXS
                            anchors.verticalCenter: parent.verticalCenter

                            Dot {
                                visible: cell.index > 0
                                font.pixelSize: root.textSize
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            // No gap: the arrow's own box has air around it
                            Row {
                                visible: !cell.countdown
                                anchors.verticalCenter: parent.verticalCenter
                                Pct {
                                    id: barPct
                                    value: cell.win && cell.win.percent !== null && cell.win.percent !== undefined ? Math.round(cell.win.percent) : -1
                                    estimated: !!cell.win?.reset_passed && !cell.win?.offline
                                    steady: groupLogo.busy
                                    // The busy color replaces only the normal color: warning, critical and stale still show.
                                    baseColor: root.levelColor(group.prov, cell.win, steady ? groupLogo.colorOverride : Theme.widgetTextColor)
                                    font.pixelSize: root.textSize
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                PaceArrow {
                                    visible: pace !== ""
                                    prov: group.prov
                                    win: cell.win
                                    color: barPct.color
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                            StyledText {
                                visible: cell.countdown
                                text: group.timeLeft.join(" ")
                                color: Theme.error
                                font.pixelSize: root.textSize
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }
                    HoverHandler {
                        id: groupHover
                    }
                    BarTip {
                        anchorItem: group
                        hovered: groupHover.hovered
                        text: group.prov ? root.limitTip(group.prov, group.prov.windows) : ""
                    }
                }
            }

            // Running agents without readings show only as a steady logo, without text. An account
            // already on the bar highlights its own logo.
            // The chip is hidden when it has nothing to show, so it leaves no spacing behind.
            Row {
                id: agentChip
                readonly property var offBar: root.agRunning > 0 ? root.offBarProviders() : []
                visible: offBar.length > 0
                spacing: Theme.spacingXS
                anchors.verticalCenter: parent.verticalCenter

                Repeater {
                    model: agentChip.offBar
                    Logo {
                        required property string modelData
                        which: modelData
                        busy: true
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
                        id: verticalLogo
                        which: vgroup.prov ? vgroup.prov.id : ""
                        busy: root.agRunning > 0 && !!vgroup.prov && root.accountBusy(vgroup.prov)
                        size: root.iconSize
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    // The account's mark under its logo (Settings → Bar)
                    StyledText {
                        visible: text !== ""
                        text: root.barMark(vgroup.prov)
                        color: Theme.widgetTextColor
                        font.pixelSize: root.textSize
                        font.weight: Theme.fontWeightMedium
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    // As in the horizontal bar: 5-hour + weekly if critical, stacked
                    Repeater {
                        model: vgroup.wins.length
                        Column {
                            id: vcell
                            required property int index
                            readonly property var win: vgroup.wins[index] || null
                            readonly property bool countdown: win?.id === "weekly" && vgroup.timeLeft.length > 0
                            anchors.horizontalCenter: parent.horizontalCenter
                            Pct {
                                id: vbarPct
                                visible: !vcell.countdown
                                value: vcell.win && vcell.win.percent !== null && vcell.win.percent !== undefined ? Math.round(vcell.win.percent) : -1
                                estimated: !!vcell.win?.reset_passed && !vcell.win?.offline
                                steady: verticalLogo.busy
                                // The busy color replaces only the normal color: warning, critical and stale still show.
                                baseColor: root.levelColor(vgroup.prov, vcell.win, steady ? verticalLogo.colorOverride : Theme.widgetTextColor)
                                font.pixelSize: root.textSize
                                anchors.horizontalCenter: parent.horizontalCenter
                            }
                            PaceArrow {
                                visible: pace !== "" && !vcell.countdown
                                prov: vgroup.prov
                                win: vcell.win
                                color: vbarPct.color
                                anchors.horizontalCenter: parent.horizontalCenter
                            }
                            // Weekly reset, one unit per line to stay narrow.
                            Repeater {
                                model: vcell.countdown ? vgroup.timeLeft : []
                                StyledText {
                                    required property string modelData
                                    text: modelData
                                    color: Theme.error
                                    font.pixelSize: root.textSize
                                    anchors.horizontalCenter: parent.horizontalCenter
                                }
                            }
                        }
                    }
                    HoverHandler {
                        id: vgroupHover
                    }
                    BarTip {
                        anchorItem: vgroup
                        hovered: vgroupHover.hovered
                        text: vgroup.prov ? root.limitTip(vgroup.prov, vgroup.prov.windows) : ""
                    }
                }
            }
        }
    }

    // ---------- Claude Code usage grid ----------
    // Drawn by cards/KotaUsageCard.qml. Source: Claude Code session logs (activity.py); the math lives
    // in the helper (grid.py). State arrives every few seconds (agent durations): the grid only
    // updates when its content changes.
    property var claudeGrid: null
    property string claudeGridKey: ""

    function syncGrid() {
        const g = state && state.usage_grid ? state.usage_grid : null;
        if (g === claudeGrid)
            return;     // the daemon keeps the object while the grid is the same
        const key = g ? JSON.stringify(g) : "";
        if (key !== claudeGridKey) {
            claudeGridKey = key;
            claudeGrid = g;
        }
    }
    onStateChanged: syncGrid()
    Component.onCompleted: {
        reloadPanelData();
        syncGrid();
        syncFresh();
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
            return head + " · " + (c.partial ? I18n.trFor("kotaBar", "at least %1").arg(fmtTokens(c.tokens, true)) : fmtTokens(c.tokens));
        case "idle":
            return head + " · " + I18n.trFor("kotaBar", "not used");
        case "norecord":
            return head + " · " + I18n.trFor("kotaBar", "no record");
        default:
            return head;
        }
    }

    // One agent: logo  Model · effort ............ duration · tokens
    //                 name / description (dimmed)      account
    // The second line starts under the model. A child hangs from its parent's logo by a line. The account
    // is named only where the logo does not tell it: a provider with several accounts, or an unknown one.
    component AgentRow: Item {
        id: ar
        property var node
        property int depth: 0
        property bool last: true
        property var rails: []
        // The gap above the row, which the line from the parent crosses
        property real gap: Theme.spacingS
        readonly property bool done: node?.status === "done"
        readonly property bool waiting: node?.status === "waiting"
        // As a Material list row: the mark stands beside both lines
        readonly property real mark: Theme.iconSize + Theme.spacingXS
        readonly property real step: mark + Theme.spacingS
        readonly property real inset: depth * step
        readonly property string accountText: node && (!root.nodeAccountKnown(node)
            || root.multiAccount(node.kind === "codex" ? "codex" : "claude")) ? root.nodeAccountName(node) : ""

        width: parent ? parent.width : 0
        // Not arNote.visible: that is false in the hidden row that measures for the card
        readonly property bool noted: arName.text !== "" || arAccount.text !== ""
        readonly property real textHeight: arHeadLine.height + (noted ? arNote.height : 0)
        height: Math.max(mark, textHeight)

        Shape {
            visible: ar.depth > 0
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: Theme.outlineVariant
                strokeWidth: Theme.outlineWidth
                fillColor: "transparent"
                capStyle: ShapePath.FlatCap
                PathSvg {
                    path: {
                        const half = ar.mark / 2, mid = ar.height / 2, r = Theme.spacingS;
                        const x = (ar.depth - 1) * ar.step + half;
                        let d = "M " + x + " " + (-ar.gap) + " V " + (mid - r) + " Q " + x + " " + mid + " " + (x + r) + " " + mid
                            + " H " + (ar.inset - Theme.spacingXXS);
                        if (!ar.last)
                            d += " M " + x + " " + (mid - r) + " V " + ar.height;
                        ar.rails.forEach((on, i) => {
                            if (on)
                                d += " M " + (i * ar.step + half) + " " + (-ar.gap) + " V " + ar.height;
                        });
                        return d;
                    }
                }
            }
        }

        // The same shape the agent has on the canvas
        AgentNode {
            x: ar.inset
            anchors.verticalCenter: parent.verticalCenter
            node: ar.node ?? ({})
            size: ar.mark
            tint: ar.done || !ar.node || !root.nodeAccountKnown(ar.node) ? Theme.surfaceVariantText : (root.agentTint(ar.node) || Theme.primary)
        }
        Item {
            id: arHeadLine
            x: ar.inset
            y: (ar.height - ar.textHeight) / 2
            width: ar.width - x
            height: Math.max(arModel.implicitHeight, meta.implicitHeight)

            StyledText {
                id: arModel
                // Where the full text does not fit beside the time and tokens, the effort goes first, then
                // the model's family ("GPT-6.3 Astra" → "Astra"); only then is it cut
                readonly property string model: ar.node ? ar.node.model_label || ar.node.model || root.agentProgram(ar.node) : ""
                readonly property string full: model + (ar.node?.effort ? " · " + ar.node.effort : "")
                anchors.left: parent.left
                anchors.leftMargin: ar.step
                anchors.right: meta.left
                anchors.rightMargin: Theme.spacingS
                anchors.verticalCenter: parent.verticalCenter
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
                text: width >= arMetrics.advanceWidth(full) ? full
                    : width >= arMetrics.advanceWidth(model) || !ar.node ? model : root.shortModel(ar.node)
                font.pixelSize: Theme.fontSizeMedium
                font.weight: Theme.fontWeightMedium
                color: ar.done ? Theme.surfaceVariantText : Theme.surfaceText
            }
            FontMetrics {
                id: arMetrics
                font: arModel.font
            }
            StyledText {
                id: meta
                wrapMode: Text.NoWrap
                text: ar.node ? [root.agentDur(ar.node), root.fmtTokens(ar.node.tokens)].filter(x => x).join(" · ") : ""
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        // name / description on the left, the account's name on the right in its color
        Item {
            id: arNote
            visible: ar.noted
            anchors.top: arHeadLine.bottom
            x: ar.inset + ar.step
            width: ar.width - x
            height: Math.max(arName.implicitHeight, arAccount.implicitHeight)
            StyledText {
                id: arName
                width: Math.max(0, parent.width - (arAccount.text !== "" ? arAccount.width + Theme.spacingS : 0))
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
                text: ar.waiting ? I18n.trFor("kotaBar", "Awaiting approval") : (ar.node?.name || "")
                font.pixelSize: Theme.fontSizeSmall
                color: ar.waiting ? Theme.warning : Theme.surfaceVariantText
            }
            StyledText {
                id: arAccount
                anchors.right: parent.right
                width: Math.min(implicitWidth, parent.width / 2)
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
                text: ar.accountText
                font.pixelSize: Theme.fontSizeSmall
                color: ar.node ? root.nodeColor(ar.node) : Theme.surfaceVariantText
            }
        }
    }

    component SectionLabel: StyledText {
        font.pixelSize: Theme.fontSizeSmall
        font.weight: Theme.fontWeightMedium
        color: Theme.surfaceVariantText
    }

    // Show as many agents as fit (running first, then recently finished), and count the rest.
    component AgentCard: StyledRect {
        id: agc
        // The agents card passes its tone, so the header keeps one color when agents start or stop.
        property color headAccent: Theme.primary
        property color headContent: Theme.surfaceText
        readonly property var runRows: KotaAgents.rows(root.agTree, 0, [])
        readonly property real rowStep: (probe.item ? probe.item.height : Theme.fontSizeMedium * 3) + Theme.spacingS
        // What is under the title, less the "+2 more" line when something has to be left out
        readonly property var fit: KotaAgents.fitRows(height - Theme.spacingM * 2 - head.height, rowStep, finishedLabel.height + Theme.spacingS,
            more.height + Theme.spacingS, runRows.length, root.agFresh.length)
        readonly property int runShown: fit.running
        readonly property int doneShown: fit.done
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

            KotaCardHead {
                id: head
                width: parent.width
                iconName: "smart_toy"
                title: I18n.trFor("kotaBar", "Agents")
                accentColor: agc.headAccent
                contentColor: agc.headContent
            }

            // Not loaded yet: a dash; nothing running: the title alone
            StyledText {
                visible: root.ag === null
                text: "—"
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }

            Repeater {
                // Counts, not arrays: a new state every few seconds updates the rows in place
                model: agc.runShown
                AgentRow {
                    required property int index
                    readonly property var row: agc.runRows[index] ?? null
                    node: row?.node ?? null
                    depth: row?.depth ?? 0
                    // The last row on the card ends its line even when more siblings are left out
                    last: (row?.last ?? true) || index === agc.runShown - 1
                    rails: row?.rails ?? []
                }
            }
        }

        // Nothing runs, but some have just finished: say so in the room above them
        KotaEmptyState {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: Theme.spacingM + head.height + Theme.spacingS
            anchors.bottom: finishedRows.top
            visible: root.ag !== null && agc.runRows.length === 0 && height >= Theme.iconSizeLarge * 2
            face: "(-_-) zzz"
            iconName: "smart_toy"
            title: I18n.trFor("kotaBar", "No agents running")
            inkColor: Theme.surfaceVariantText
            titleColor: agc.headContent
        }

        Column {
            id: finishedRows
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: agc.hidden > 0 ? more.top : parent.bottom
            anchors.margins: Theme.spacingM
            anchors.bottomMargin: agc.hidden > 0 ? Theme.spacingS : Theme.spacingM
            spacing: Theme.spacingS
            visible: agc.doneShown > 0

            SectionLabel {
                id: finishedLabel
                visible: agc.doneShown > 0
                text: I18n.trFor("kotaBar", "Recently finished")
            }
            Repeater {
                model: agc.doneShown
                AgentRow {
                    required property int index
                    node: root.agFresh[index] ?? null
                }
            }
        }

        StyledText {
            id: more
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.margins: Theme.spacingM
            opacity: agc.hidden > 0 ? 1 : 0
            text: I18n.trFor("kotaBar", "+%1 more").arg(agc.hidden)
            font.pixelSize: Theme.fontSizeSmall
            color: Theme.surfaceVariantText
        }
    }

    // ---------- panel data ----------
    // Everything the panel keeps lives in the plugin's data (PluginService save/loadPluginData):
    //   "tabs"             [{ id: "t<n>", name, icon }]: the user's own tabs after the Pano, in order
    //                      (KotaCards.normalizeTabs); the Pano itself is always there and not listed
    //   "tabPosition"      auto / left / right / bottom / center (Dux's dashTabPosition)
    //   "tabsEvenlySpaced" bool (Dux's dashTabsEvenlySpaced)
    //   "layout.<tab>"     the tab's cards [{ id: "<type>#<n>", w, h, col, row, <options> }];
    //                      null (or missing) = the tab's default layout, [] = empty
    //   "panel.<tab>"      { columns, rows }: the tab's panel size; a default value is left out, null = default
    // The old fixed tabs (limit, agent, usage, support) and their layouts are no longer read.
    function saveData(key, value) {
        (pluginService || PluginService).savePluginData(pluginId, key, value);
    }
    function loadData(key, fallback) {
        return (pluginService || PluginService).loadPluginData(pluginId, key, fallback);
    }

    // Read once at start and again on every change of the plugin's data (not bindings: a save
    // re-entering the read would loop)
    property var userTabs: []
    readonly property var tabIds: [KotaCards.PANO].concat(userTabs.map(t => t.id))
    property string tabPosition: "auto"
    property bool tabsEvenlySpaced: true
    property var tabLayouts: ({})
    property var panelSizes: ({})
    Connections {
        target: root.pluginService || PluginService
        function onPluginDataChanged(changedId) {
            if (changedId !== root.pluginId)
                return;
            root.reloadPanelData();
            root.readBarSettings();
        }
    }
    // Dux gives the widget its id only after creating it: read before that, every setting is its
    // default and the panel opened with the default layout until something was saved.
    onPluginIdChanged: readSaved()
    // Dux also replaces its settings without that signal (the file read late at start, a profile
    // switched): kept, the old copy made "+" give a new tab an id already in use and empty that tab.
    property string savedKey: ""
    Connections {
        target: SettingsData
        function onPluginSettingsChanged() {
            root.readSaved();
        }
    }
    function readSaved() {
        const key = JSON.stringify(SettingsData.pluginSettings?.[pluginId] ?? null);
        if (key === savedKey)
            return;
        savedKey = key;
        reloadPanelData();
        readBarSettings();
    }
    function reloadPanelData() {
        userTabs = KotaCards.normalizeTabs(loadData("tabs", null));
        tabPosition = readTabPosition();
        tabsEvenlySpaced = loadData("tabsEvenlySpaced", true) !== false;
        // Sizes first: the panel answers new layouts at once and would save a default size over these
        panelSizes = readPanelSizes();
        tabLayouts = readTabLayouts();
    }

    function readTabPosition() {
        const v = loadData("tabPosition", "auto");
        return KotaCards.TAB_POSITIONS.indexOf(v) >= 0 ? v : "auto";
    }
    function readTabLayouts() {
        const out = {};
        for (const id of KotaCards.tabIds(loadData("tabs", null))) {
            const v = loadData("layout." + id, null);
            out[id] = Array.isArray(v) ? v : null;
        }
        return out;
    }
    function readPanelSizes() {
        const out = {};
        for (const id of KotaCards.tabIds(loadData("tabs", null))) {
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

    // The user's tabs: "+" adds one (named "Tab <n>" until renamed), the edit panel renames it, picks
    // its icon or removes it; Settings reorders them.
    readonly property bool canAddTab: tabIds.length < KotaCards.MAX_TABS
    function addTab() {
        reloadPanelData();
        if (!canAddTab)
            return "";
        const id = KotaCards.newTabId(userTabs);
        const icon = KotaCards.TAB_ICON_CHOICES.find(i => !userTabs.some(t => t.icon === i)) ?? "star";
        saveData("layout." + id, []);
        saveData("tabs", userTabs.concat([{"id": id, "name": "", "icon": icon}]));
        return id;
    }
    function updateTab(id, changes) {
        reloadPanelData();
        saveData("tabs", userTabs.map(t => t.id === id ? Object.assign({}, t, changes) : t));
    }
    function removeTab(id) {
        reloadPanelData();
        if (!userTabs.some(t => t.id === id))
            return;
        saveData("layout." + id, null);
        saveData("panel." + id, null);
        saveData("tabs", userTabs.filter(t => t.id !== id));
    }
    function tabEntry(id) {
        return userTabs.find(t => t.id === id) ?? null;
    }
    function tabText(id) {
        if (id === KotaCards.PANO)
            return I18n.trFor("kotaBar", "Dashboard");
        const t = tabEntry(id);
        if (t && t.name !== "")
            return t.name;
        return I18n.trFor("kotaBar", "Tab %1").arg(Math.max(1, userTabs.indexOf(t) + 1));
    }
    function tabIcon(id) {
        return id === KotaCards.PANO ? KotaCards.PANO_ICON : (tabEntry(id)?.icon ?? "star");
    }

    // Edit history: the whole panel arrangement as one value (Dux's EditHistory.snapshot over its
    // dashCards/dashOptions), for the edit panel's undo and discard.
    function panelSnapshot() {
        const saved = loadData("tabs", null);
        const tabs = saved === null ? null : KotaCards.normalizeTabs(saved);
        const out = {"tabs": tabs, "layouts": {}, "panels": {}};
        for (const id of KotaCards.tabIds(tabs)) {
            out.layouts[id] = loadData("layout." + id, null);
            out.panels[id] = loadData("panel." + id, null);
        }
        return JSON.stringify(out);
    }
    function restorePanelSnapshot(text) {
        let snap;
        try {
            snap = JSON.parse(text);
        } catch (e) {
            return;
        }
        if (!snap || typeof snap !== "object")
            return;
        // Tabs added since the snapshot lose their data too
        for (const id of tabIds)
            if (!(id in snap.layouts)) {
                saveData("layout." + id, null);
                saveData("panel." + id, null);
            }
        for (const id in snap.layouts) {
            saveData("layout." + id, snap.layouts[id]);
            saveData("panel." + id, snap.panels[id] ?? null);
        }
        saveData("tabs", snap.tabs);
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

    // ---------- agent canvas ----------
    // An agent's hover box: model · duration · tokens, its status, its account
    function agentDetail(n) {
        if (!n)
            return "";
        const status = statusLabel(n);
        return [
            [n.model_label || shortModel(n), agentDur(n), n.tokens ? fmtTokens(n.tokens) : ""].filter(x => x).join(" · "),
            status.charAt(0).toLocaleUpperCase() + status.slice(1),
            nodeAccountName(n)
        ].join("\n");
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
        if (n.kind === "hermes")
            return agentProgram(n);
        const p = providers.find(x => accountId(x) === nodeAccount(n));
        return p ? (p.account ? p.account.name : p.name) : I18n.trFor("kotaBar", "unknown account");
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
        property bool selected: false
        property color tint: root.nodeColor(node)
        readonly property int tier: root.modelTier(node)
        readonly property real stroke: selected ? Theme.outlineWidthFocused : Theme.outlineWidth
        // Material 3 shapes from Dux's catalog, their corners soft: triangle, square, cookie
        readonly property string shapeName: tier === 0 ? "triangle" : tier === 1 ? "square" : "cookie4"
        width: size
        height: size

        // Only its outline path is used, drawn inside the stroke so the edge is not cut
        DMaterialShape {
            id: outline
            width: an.size - an.stroke
            height: width
            shape: an.shapeName
            visible: false
        }
        Shape {
            x: an.stroke / 2
            y: an.stroke / 2
            width: outline.width
            height: outline.height
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: an.selected ? Theme.surfaceText : an.tint
                strokeWidth: an.stroke
                fillColor: an.tint
                joinStyle: ShapePath.RoundJoin
                PathSvg {
                    path: outline.pathData
                }
            }
        }
        DSVGIcon {
            anchors.centerIn: parent
            // A triangle's middle sits low
            anchors.verticalCenterOffset: an.tier === 0 ? an.size / 8 : 0
            source: root.agentLogo(an.node)
            size: an.size * (an.tier === 0 ? 0.4 : 0.5)
            colorOverride: Theme.surface     // the shape is filled with the account's color
            asynchronous: false
        }
    }

    popoutContent: Component {
        KotaPanel {
            kota: root
        }
    }

    // The agent space: the forest of running agents, arranged for the room there is (KotaAgents.js) and
    // scaled down when it still does not fit; draggable. A node opens its hover box.
    component AgentSpace: Item {
        id: space
        clip: true

        readonly property real colW: Theme.listItemHeight * 2 + Theme.spacingM
        readonly property real nodeSize: Theme.iconSizeLarge + Theme.spacingS
        // A node is labeled with its account and model; the task and the rest show on hover
        readonly property real labelH: Math.ceil(labelMeasure.height)
        readonly property real rowH: nodeSize + Theme.spacingXS + labelH + Theme.spacingL * 2
        readonly property real margin: Theme.spacingM
        readonly property var arrangement: KotaAgents.layout(root.agTree, Math.max(1, width - margin * 2), Math.max(1, height - margin * 2), colW, rowH)
        readonly property int count: arrangement.nodes.length
        readonly property real worldW: arrangement.cols * colW
        // The last row needs no gap under it
        readonly property real worldH: arrangement.rows * rowH - Theme.spacingL * 2
        property real panX: 0
        property real panY: 0
        property bool moved: false
        // No zoom by hand. Below this scale the labels cannot be read: the rest is reached by dragging.
        readonly property real fitScale: Math.max(0.75, Math.min(1, (width - margin * 2) / Math.max(1, worldW),
                                                                 (height - margin * 2) / Math.max(1, worldH)))

        // A forest that fits sits in the middle; a larger one starts at the top left with a margin
        function fit() {
            const w = worldW * fitScale, h = worldH * fitScale;
            panX = Math.round(w + margin * 2 <= width + 1 ? (width - w) / 2 : margin);
            panY = Math.round(h + margin * 2 <= height + 1 ? (height - h) / 2 : margin);
            moved = false;
        }
        // Dragging never loses the forest: a part of it stays in view
        function pan(dx, dy) {
            const keep = Theme.spacingXL * 2;
            panX = Math.max(keep - worldW * fitScale, Math.min(width - keep, panX + dx));
            panY = Math.max(keep - worldH * fitScale, Math.min(height - keep, panY + dy));
            moved = true;
        }
        onFitScaleChanged: if (!moved) Qt.callLater(fit)
        // Agents came or went: a dragged view could be left looking at nothing
        onWorldWChanged: Qt.callLater(fit)
        onWorldHChanged: Qt.callLater(fit)
        onWidthChanged: if (!moved) Qt.callLater(fit)
        onHeightChanged: if (!moved) Qt.callLater(fit)
        onVisibleChanged: if (visible)
            Qt.callLater(fit)

        FontMetrics {
            id: labelMeasure
            font: labelProbe.font
        }
        StyledText {
            id: labelProbe
            visible: false
            font.pixelSize: Theme.fontSizeSmall
        }

        // The dot pattern follows the drag modulo one cell
        Shape {
            id: grid
            anchors.fill: parent
            visible: space.count > 0
            preferredRendererType: Shape.CurveRenderer
            readonly property real cell: Theme.spacingXL
            ShapePath {
                strokeWidth: -1
                fillColor: Theme.withAlpha(Theme.outlineVariant, 0.4)
                PathSvg {
                    path: {
                        let d = "";
                        const c = grid.cell, r = Theme.outlineWidth;
                        const x = (Math.round(space.panX) % c + c) % c, y = (Math.round(space.panY) % c + c) % c;
                        const arc = " a " + r + " " + r + " 0 1 0 ";
                        for (let gy = y; gy <= grid.height; gy += c) {
                            for (let gx = x; gx <= grid.width; gx += c)
                                d += " M " + (gx - r) + " " + gy + arc + (2 * r) + " 0" + arc + (-2 * r) + " 0 Z";
                        }
                        return d;
                    }
                }
            }
        }

        // Drag to pan, double-click to center again
        MouseArea {
            anchors.fill: parent
            enabled: space.count > 0
            cursorShape: !enabled ? Qt.ArrowCursor : pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
            property real lx: 0
            property real ly: 0
            onPressed: mouse => {
                lx = mouse.x;
                ly = mouse.y;
            }
            onPositionChanged: mouse => {
                space.pan(mouse.x - lx, mouse.y - ly);
                lx = mouse.x;
                ly = mouse.y;
            }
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
                            for (const branch of space.arrangement.branches) {
                                const ax = centerX(branch.parent);
                                let from = branch.parent.row * rh + space.nodeSize + space.labelH + Theme.spacingXS * 2;
                                // One line down from the parent, a bar over each row of its children
                                for (const kids of branch.rows) {
                                    const by = kids[0].row * rh - Theme.spacingXS, barY = by - Theme.spacingM;
                                    d += " M " + ax + " " + from + " V " + barY;
                                    from = barY;
                                    if (kids.length > 1)
                                        d += " M " + centerX(kids[0]) + " " + barY + " H " + centerX(kids[kids.length - 1]);
                                    for (const k of kids)
                                        d += " M " + centerX(k) + " " + barY + " V " + by;
                                }
                            }
                            return d;
                        }
                    }
                }
            }

            Repeater {
                // A count, not the array: a new state updates the nodes in place, so an open hover box stays
                model: space.count
                Item {
                    id: slot
                    required property int index
                    readonly property var place: space.arrangement.nodes[index] ?? null
                    readonly property var node: place?.node ?? ({})
                    x: (place?.col ?? 0) * space.colW
                    y: (place?.row ?? 0) * space.rowH
                    width: space.colW
                    height: space.rowH

                    AgentNode {
                        id: dot
                        anchors.horizontalCenter: parent.horizontalCenter
                        node: slot.node
                        size: space.nodeSize
                    }
                    StyledText {
                        anchors.top: dot.bottom
                        anchors.topMargin: Theme.spacingXS
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: parent.width - Theme.spacingM
                        height: space.labelH
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        wrapMode: Text.NoWrap
                        text: root.nodeCaption(slot.node)
                        font.pixelSize: Theme.fontSizeSmall
                        color: Theme.surfaceText
                    }
                    MouseArea {
                        id: dotHover
                        anchors.fill: dot
                        hoverEnabled: true
                        acceptedButtons: Qt.NoButton
                    }
                    DTooltipHost {
                        target: dot
                        hoverArea: dotHover
                        multiline: true
                        text: root.wrapTip(root.agentDetail(slot.node))
                    }
                }
            }
        }
    }
}
