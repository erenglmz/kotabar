// Adapted from DankMaterialShell Modules/DDash/Weather/WeatherForecastWidget.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash.Overview
import "../KotaCards.js" as KotaCards

// Limit chart card: the measured window percentages over time, of one account or of every account
// (each in its own color), over the range picked in the options (5 hours, 1 week, 1 month). The history
// is kotaBar's own log (helper `history --since`), read while a chart card is on screen and every 60 s
// (KotaWidget.wantHistory). Hover names the values and their measurement times, dragging pans, the wheel zooms, a
// double click goes back to the range's own view, a click on a line brings it to the front.
// Steps: under three row units wide only the lines and a short time axis; wider, the % labels and
// a title with the selected range and account.
// The views: 5 hours shows each account's current 5-hour window only (no earlier window's line); 1 week
// the current weekly window; 1 month from the first measurement kept (at most 30 days back) to now.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property var accountChoices: []
    property bool live: false
    property var kota: null

    readonly property bool wide: (widgetOptions.w ?? 2) >= 3
    readonly property int rangeIndex: Math.max(0, ["5h", "1w", "1m"].indexOf(widgetOptions.range ?? "5h"))
    readonly property var rangeNames: [I18n.trFor("kotaBar", "5h"), I18n.trFor("kotaBar", "1 week"), I18n.trFor("kotaBar", "1 month")]
    readonly property string windowId: rangeIndex === 0 ? "session" : "weekly"
    readonly property bool allAccounts: (widgetOptions.account ?? "all") === "all"
    readonly property var accounts: !kota ? [] : allAccounts ? kota.providers : [kota.limitProviderFor(widgetOptions.account)].filter(p => !!p)
    readonly property string accountName: allAccounts ? I18n.trFor("kotaBar", "All accounts") : accounts.length > 0 ? accountLabel(accounts[0]) : ""
    readonly property string headerDetail: [rangeNames[rangeIndex], accountName].filter(Boolean).join(" · ")
    readonly property bool accountMissing: !!kota?.state && !allAccounts && (widgetOptions.account ?? "") !== "" && accounts.length === 0
    readonly property real nowS: (kota ? kota.now : Date.now()) / 1000
    readonly property real maxSpan: kota ? kota.maxHistorySpan : 35 * 86400

    property string focusId: ""
    property real viewT0: 0                 // zoomed/panned view; 0 = the range's own view
    property real viewT1: 0

    onRangeIndexChanged: resetView()
    onAllAccountsChanged: resetView()

    function resetView() {
        viewT0 = 0;
        viewT1 = 0;
    }

    // Use the option labels, which distinguish accounts with identical names.
    function accountLabel(p) {
        return accountChoices.find(a => a.value === kota.accountId(p))?.text ?? kota.cardAccountName(p);
    }

    // An account's current window reset in epoch seconds, or NaN
    function resetOf(p) {
        const w = kota ? kota.windowOf(p, windowId) : null;
        return w && w.resets_at ? Date.parse(w.resets_at) / 1000 : NaN;
    }

    readonly property var lines: accounts.map(p => {
        const id = kota.accountId(p);
        const h = kota.limitHistory && kota.limitHistory[id] ? (kota.limitHistory[id][windowId] || []) : [];
        let points = h;
        // 5 hours and 1 week: only each account's own current window (the accounts' weeks start on
        // different days, so the view can reach into another account's previous week)
        if (rangeIndex < 2)
            points = KotaCards.currentWindowPoints(h, resetOf(p), nowS, rangeIndex === 0 ? 5 * 3600 : 7 * 86400);
        return {
            "id": id,
            "name": accountLabel(p),
            "color": allAccounts ? kota.accountColor(p) : card.accentColor,
            "points": points
        };
    })
    readonly property bool hasPoints: lines.some(l => l.points.length > 0)

    // The range's own view
    readonly property var defaultView: {
        const t = nowS;
        if (rangeIndex === 0) {
            // every shown account's current 5-hour window
            let a = Infinity, b = -Infinity;
            for (const p of accounts) {
                const sp = kota ? kota.windowSpan(kota.windowOf(p, "session")) : null;
                if (sp) {
                    a = Math.min(a, sp.start);
                    b = Math.max(b, sp.end);
                }
            }
            return isFinite(a) ? [a, b] : [t - 5 * 3600, t];
        }
        if (rangeIndex === 1) {
            // every shown account's current weekly window (the accounts' weeks start on different days,
            // so the default account's week alone would cut the others' lines)
            let a = Infinity, b = -Infinity;
            for (const p of accounts) {
                const sp = kota ? kota.windowSpan(kota.windowOf(p, "weekly")) : null;
                if (sp) {
                    a = Math.min(a, sp.start);
                    b = Math.max(b, sp.end);
                }
            }
            return isFinite(a) ? [a, b] : [t - 7 * 86400, t];
        }
        // 1 month: from the first measurement in the last 30 days to now
        let first = Infinity;
        for (const l of lines)
            for (const pt of l.points)
                if (pt[0] >= t - 30 * 86400) {
                    first = Math.min(first, pt[0]);
                    break;
                }
        return [isFinite(first) ? first : t - 30 * 86400, t];
    }
    // The wheel never changes the range: each range zooms and pans within its own limits
    // (KotaCards.chartLimits). A zoomed view is clamped again whenever the limits move (a new
    // window, a new measurement), so it never drifts out of them.
    readonly property var viewLimits: KotaCards.chartLimits(rangeIndex, defaultView, nowS, maxSpan)
    readonly property var shownView: viewT0 > 0 ? KotaCards.clampChartView(viewT0, viewT1, viewLimits) : defaultView
    readonly property real t0: shownView[0]
    readonly property real t1: shownView[1]

    function requestView(a, b) {
        const v = KotaCards.clampChartView(a, b, viewLimits);
        viewT0 = v[0];
        viewT1 = v[1];
    }

    // The history is read while a chart card is on screen
    function syncHistory() {
        if (kota && widgetId !== "")
            kota.wantHistory(card, live);
    }
    onKotaChanged: syncHistory()
    onLiveChanged: syncHistory()
    onWidgetIdChanged: syncHistory()
    Component.onDestruction: {
        if (kota && widgetId !== "")
            kota.wantHistory(card, false);
    }

    tone: widgetOptions.tone ?? ""
    pad: Theme.spacingM
    clipContent: true

    KotaCardHead {
        id: header
        visible: card.wide
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: visible ? implicitHeight : 0
        iconName: "show_chart"
        title: I18n.trFor("kotaBar", "Limit chart")
        detail: card.headerDetail
        accentColor: card.accentColor
        contentColor: card.contentColor
    }

    KotaLimitChartView {
        id: view
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: header.bottom
        // The title's room: the 100% line must not touch it
        anchors.topMargin: header.visible ? Theme.spacingS : 0
        anchors.bottom: parent.bottom
        visible: card.hasPoints && !card.kota?.limitHistoryFailed
        kota: card.kota
        lines: card.lines
        windowId: card.windowId
        focusId: card.focusId
        t0: card.t0
        t1: card.t1
        now: card.nowS
        fullAxis: card.wide
        onViewRequested: (a, b) => card.requestView(a, b)
        onResetRequested: card.resetView()
        onLineClicked: id => card.focusId = card.focusId === id ? "" : id
    }

    // No line yet: the log is still being read, or holds nothing for this view
    StyledText {
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        visible: !view.visible
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.WordWrap
        text: {
            if (card.accountMissing)
                return I18n.trFor("kotaBar", "Account not found");
            if (card.kota?.limitHistoryFailed)
                return I18n.trFor("kotaBar", "History could not be read");
            return !card.kota || card.kota.limitHistory === null ? I18n.trFor("kotaBar", "Loading…") : I18n.trFor("kotaBar", "No measurements yet");
        }
        font.pixelSize: Theme.fontSizeSmall
        color: card.mutedColor
    }
}
