// Adapted from DankMaterialShell Modules/DDash/Weather/WeatherForecastWidget.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
import QtQuick
import QtQuick.Layouts
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import "../KotaCards.js" as KotaCards

// Limit chart card: the measured window percentages over time, of one account or of every account
// (each in its own color), over the range picked in the options (5 hours, 1 week, 1 month). The history
// is kotaBar's own log (helper `history --since`), read while a chart card is on screen and every 60 s
// (KotaWidget.wantHistory). Hover names the values and their source, dragging pans, the wheel zooms, a
// double click goes back to the range's own view, a click on a line brings it to the front.
// Steps: under three row units wide only the lines and a short time axis; wider, the % labels and a
// legend (the accounts' names, the range).
// The views: 5 hours shows each account's current 5-hour window only (no earlier window's line); 1 week
// the current weekly window; 1 month from the first measurement kept (at most 30 days back) to now.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    readonly property bool wide: (widgetOptions.w ?? 2) >= 3
    readonly property int defaultRangeIndex: Math.max(0, ["5h", "1w", "1m"].indexOf(widgetOptions.range ?? "5h"))
    property int selectedRange: -1
    readonly property int rangeIndex: wide && selectedRange >= 0 ? selectedRange : defaultRangeIndex
    onDefaultRangeIndexChanged: selectedRange = -1
    readonly property var rangeNames: [I18n.trFor("kotaBar", "5 hours"), I18n.trFor("kotaBar", "1 week"), I18n.trFor("kotaBar", "1 month")]
    readonly property string windowId: rangeIndex === 0 ? "session" : "weekly"
    readonly property bool allAccounts: (widgetOptions.account ?? "all") === "all"
    readonly property var accounts: !kota ? [] : allAccounts ? kota.providers : [kota.limitProviderFor(widgetOptions.account)].filter(p => !!p)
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

    // An account's current window reset in epoch seconds, or NaN
    function resetOf(p) {
        const w = kota ? kota.windowOf(p, windowId) : null;
        return w && w.resets_at ? Date.parse(w.resets_at) / 1000 : NaN;
    }

    readonly property var lines: accounts.map(p => {
        const id = kota.accountId(p);
        const h = kota.limitHistory && kota.limitHistory[id] ? (kota.limitHistory[id][windowId] || []) : [];
        let points = h;
        if (rangeIndex === 0) {
            // Only the current 5-hour window: its measurements carry its reset time (within the few
            // minutes sources round it by). A logged reset can identify an active window
            // even when the latest provider reading lacks a reset time.
            const reset = resetOf(p);
            points = h.filter(pt => {
                if (pt[2] === null || pt[0] < nowS - 5 * 3600)
                    return false;
                return Number.isFinite(reset) ? reset > nowS && Math.abs(pt[2] - reset) <= 300 : pt[2] > nowS;
            });
        }
        return {
            "id": id,
            "name": kota.cardAccountName(p),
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

    Item {
        id: header
        visible: card.wide
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: visible ? Theme.buttonHeightS : 0

        StyledText {
            anchors.left: parent.left
            anchors.right: ranges.left
            anchors.rightMargin: Theme.spacingS
            anchors.verticalCenter: parent.verticalCenter
            // One account: its name says whose lines these are (every account's lines are named in the legend)
            text: card.rangeNames[card.rangeIndex] + (!card.allAccounts && card.accounts.length === 1 ? " · " + card.lines[0].name : "")
            font.pixelSize: Theme.fontSizeLarge
            font.weight: Theme.fontWeightMedium
            color: card.contentColor
            elide: Text.ElideRight
        }
        // Short range names; the tooltip gives the full one. A month is "1mo": "m" is a minute on the bar.
        DButtonGroup {
            id: ranges
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            size: "small"
            checkEnabled: false
            model: [I18n.trFor("kotaBar", "5h"), I18n.trFor("kotaBar", "1w"), I18n.trFor("kotaBar", "1mo")].map((text, i) => ({
                        "text": text,
                        "tooltip": card.rangeNames[i]
                    }))
            currentIndex: card.rangeIndex
            onSelectionChanged: (index, selected) => {
                if (selected)
                    card.selectedRange = index;
            }
        }
    }

    KotaLimitChartView {
        id: view
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: header.bottom
        // The title's room: the 100% line must not touch it
        anchors.topMargin: header.visible ? Theme.spacingS : 0
        anchors.bottom: legend.visible ? legend.top : parent.bottom
        anchors.bottomMargin: legend.visible ? Theme.spacingXS : 0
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
        anchors.bottom: legend.top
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

    // Wide cards identify each line by its account color.
    Item {
        id: legend
        visible: card.wide && view.visible
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: visible ? legendRow.implicitHeight : 0

        RowLayout {
            id: legendRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Math.min(Theme.spacingM, width / Math.max(1, card.lines.length * 2))
            Repeater {
                model: card.lines
                RowLayout {
                    required property var modelData
                    readonly property real share: legendRow.width / Math.max(1, card.lines.length)
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.maximumWidth: implicitWidth
                    spacing: Theme.spacingXS
                    Rectangle {
                        visible: parent.share >= Theme.spacingS + Theme.spacingXS + Theme.fontSizeSmall + legendRow.spacing
                        Layout.preferredWidth: Theme.spacingS
                        Layout.preferredHeight: Theme.spacingS
                        radius: width / 2
                        color: modelData.color
                    }
                    StyledText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: modelData.name
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: card.focusId === modelData.id ? Theme.fontWeightBold : Theme.fontWeightMedium
                        color: card.contentColor
                        wrapMode: Text.NoWrap
                        elide: Text.ElideRight
                    }
                }
            }
            // Takes the leftover width, so the entries sit next to each other at the left, evenly spaced
            Item {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.preferredWidth: 0
            }
        }
    }
}
