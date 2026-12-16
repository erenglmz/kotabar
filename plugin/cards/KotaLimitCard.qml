import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview

// Limit card: one account's limit windows, the account picked in the card's options (else the default
// account). Its steps follow the size as Dux's MetricCard does (wide = two row units across, tall = two
// row units high), with a third step at three columns:
//   1×1          one ring: the 5-hour % (the weekly one on a weekly-only plan), the account's name below
//   2×1 / 1×2    a second ring (weekly); 2×1 also lists compact reset times
//   2×2          each ring also shows its reset ("2 h 10 min → 14:30") under it
//   3+ wide      bars instead of rings: one row per window (name, %, bar, reset), extra windows
//                (weekly:<model>) included, as Dux's SystemMonitorCard draws its meters
// A stale value is grey (KotaWidget.levelColor); every value's source and measurement time are in the
// card's tooltip, and on the bars step in its footer.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null
    readonly property var provider: kota ? kota.limitProviderFor(widgetOptions.account ?? "") : null

    readonly property bool wide: (widgetOptions.w ?? 1) >= 2
    readonly property bool tall: (widgetOptions.h ?? 1) >= 2
    readonly property bool barsShown: (widgetOptions.w ?? 1) >= 3
    readonly property bool twoRings: wide || tall
    readonly property bool resetsShown: wide && tall

    // The provider's windows: 5-hour first, then weekly, then any other in the helper's order
    readonly property var windows: {
        const ws = provider && provider.windows ? provider.windows.filter(w => w && w.id) : [];
        const rank = id => id === "session" ? 0 : id === "weekly" ? 1 : 2;
        return ws.map((w, i) => ({
                    "w": w,
                    "i": i
                })).sort((a, b) => rank(a.w.id) - rank(b.w.id) || a.i - b.i).map(x => x.w);
    }
    readonly property bool hasWindows: windows.length > 0
    // The rings: 5-hour and weekly; without a 5-hour window (weekly-only plans) the weekly one alone.
    // An account with neither shows its first windows.
    readonly property var ringWindows: {
        const main = windows.filter(w => w.id === "session" || w.id === "weekly");
        const list = main.length > 0 ? main : windows.slice(0, 2);
        return list.slice(0, twoRings ? 2 : 1);
    }
    readonly property string accountName: kota ? kota.cardAccountName(provider) : ""

    // Every window's value with its source and measurement time; the error, when there is one
    readonly property string tipText: {
        if (!kota || !provider)
            return "";
        const lines = windows.map(w => {
            const pct = w.percent === null || w.percent === undefined ? "—" : kota.pctText(w.percent);
            const src = [kota.sourceName(w.source), kota.measuredAgo(w.measured_at || provider.measured_at)].filter(x => x).join(", ");
            return kota.windowLabel(w) + ": " + pct + (src ? " · " + src : "") + (w.stale ? " · " + I18n.trFor("kotaBar", "stale") : "");
        });
        const err = kota.errorText(provider);
        return [accountName].concat(lines).concat(err ? [err] : []).join("\n");
    }
    // Why there are no values, in full: the empty state's title may be shortened or cut
    readonly property string emptyReason: {
        if (!kota || !kota.state)
            return I18n.trFor("kotaBar", "Loading…");
        if (!provider && (widgetOptions.account ?? "") !== "")
            return I18n.trFor("kotaBar", "Account not found");
        if (!provider)
            return I18n.trFor("kotaBar", "No Claude or Codex login found");
        return kota.errorText(provider) || "—";
    }
    // The footer of the bars step: each source once with its age
    readonly property string sourceText: {
        if (!kota || !provider)
            return "";
        const parts = [];
        for (const w of windows) {
            if (!w.source)
                continue;
            const s = kota.sourceName(w.source) + (w.measured_at ? ", " + kota.measuredAgo(w.measured_at) : "");
            if (parts.indexOf(s) < 0)
                parts.push(s);
        }
        return parts.join("; ");
    }

    function shortLabel(w) {
        if (!w)
            return "";
        if (w.id === "session")
            return I18n.trFor("kotaBar", "5h");
        if (w.id === "weekly")
            return I18n.trFor("kotaBar", "Weekly");
        return kota ? kota.windowLabel(w) : "";
    }

    function known(w) {
        return !!w && w.percent !== null && w.percent !== undefined;
    }

    function levelOf(w, normal) {
        return kota ? kota.levelColor(provider, w, normal) : mutedColor;
    }

    // A window's line beside the 2×1 rings: the time left, "Offline" or "Reset". Without rings (no
    // room for them) the line carries the percentage too.
    function sideText(win, ringsShown) {
        let left = "";
        if (win.offline)
            left = I18n.trFor("kotaBar", "Offline");
        else if (win.resets_at && !win.not_started)
            left = win.reset_passed ? I18n.trFor("kotaBar", "Reset") : kota.untilText(win.resets_at);
        if (ringsShown)
            return left ? shortLabel(win) + " · " + left : "";
        const pct = known(win) ? kota.pctText(win.percent) : win.offline ? "" : "—";
        return [shortLabel(win), pct, left].filter(x => x).join(" · ");
    }

    tone: widgetOptions.tone ?? ""
    pad: Theme.spacingM
    clipContent: true

    // ---------- pieces ----------

    // The account's logo (in the account's color with several accounts) and its name
    // As the other cards' title row (KotaCardHead): the logo is the icon. The header form is the
    // medium icon and text with Dux's gap; the small form sits under or beside a ring.
    component AccountLine: Row {
        id: line
        property real maxWidth: 0
        property bool header: false
        readonly property real fontSize: header ? Theme.fontSizeMedium : Theme.fontSizeSmall
        spacing: header ? Theme.spacingS : Theme.spacingXS

        DSVGIcon {
            id: lineLogo
            anchors.verticalCenter: parent.verticalCenter
            source: card.kota && card.provider ? card.kota.logoFor(card.provider.id) : ""
            size: line.header ? Theme.iconSizeMedium : Theme.iconSizeSmall
            colorOverride: (card.kota ? card.kota.provTint(card.provider) : null) || card.accentColor
            asynchronous: false
        }
        StyledText {
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, Math.max(0, line.maxWidth - lineLogo.width - line.spacing))
            text: card.accountName
            font.pixelSize: line.fontSize
            font.weight: Theme.fontWeightMedium
            color: card.contentColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
    }

    // One ring (Dux's MetricGauge) with the percentage inside, its short name and, on the 2×2 step,
    // its reset under it
    component RingCell: Column {
        id: cell
        property var win: null
        property real ringSize: 0
        property real labelWidth: Math.max(ringSize, label.implicitWidth)
        property bool showLabel: true
        property bool showDetail: false
        property bool hero: false
        spacing: Theme.spacingXXS

        MetricGauge {
            id: gauge
            anchors.horizontalCenter: parent.horizontalCenter
            width: cell.ringSize
            height: cell.ringSize
            usage: card.known(cell.win) ? Math.max(0, Math.min(100, cell.win.percent)) / 100 : 0
            // Match the thicker gauge in Dux's BatteryPopoutContent.
            strokeWidth: Theme.spacingXS + Theme.spacingXXS
            ringColor: card.levelOf(cell.win, card.accentColor)
            trackColor: Theme.withAlpha(card.contentColor, Theme.stateLayerFocus)
            discColor: card.chipColor

            StyledText {
                // The text box is the inner disc (inside the ring stroke), so "100%" shrinks to fit it
                anchors.centerIn: parent
                width: gauge.discSize
                height: gauge.discSize
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.NoWrap
                fontSizeMode: Text.Fit
                minimumPixelSize: Theme.fontSizeSmall
                text: card.known(cell.win) ? card.kota.pctText(cell.win.percent) : "—"
                font.pixelSize: cell.hero ? Theme.fontSizeXLarge : Theme.fontSizeLarge
                font.weight: Theme.fontWeightMedium
                color: card.levelOf(cell.win, card.contentColor)
            }
        }
        StyledText {
            id: label
            visible: cell.showLabel
            width: cell.labelWidth
            anchors.horizontalCenter: parent.horizontalCenter
            horizontalAlignment: Text.AlignHCenter
            text: card.shortLabel(cell.win)
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
        StyledText {
            visible: cell.showDetail && text !== ""
            width: cell.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            text: card.kota && cell.win ? card.kota.windowDetail(cell.win, card.provider) : ""
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
        }
    }

    // Text heights, for the steps' sums
    StyledText {
        id: smallProbe
        visible: false
        text: "Ag"
        font.pixelSize: Theme.fontSizeSmall
    }
    StyledText {
        id: mediumProbe
        visible: false
        text: "Ag"
        font.pixelSize: Theme.fontSizeMedium
    }

    // ---------- rings: 1×1, 2×1 / 1×2, 2×2 ----------

    // 1×1: the ring, the account under it
    Item {
        id: single
        anchors.fill: parent
        visible: card.hasWindows && !card.twoRings && !card.barsShown
        readonly property real ringSize: Math.max(0, Math.min(width, height - nameLine.height - Theme.spacingXS))

        RingCell {
            anchors.horizontalCenter: parent.horizontalCenter
            win: card.ringWindows[0] ?? null
            ringSize: single.ringSize
            showLabel: false
        }
        AccountLine {
            id: nameLine
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            maxWidth: single.width
        }
    }

    // 2×1: the account at the side, the rings in a row with their names
    Item {
        id: pairWide
        anchors.fill: parent
        visible: card.hasWindows && card.wide && !card.tall && !card.barsShown
        readonly property int count: Math.max(1, card.ringWindows.length)
        readonly property real sideMinWidth: Theme.iconSizeSmall + Theme.spacingXS + Theme.spacingXL * 3
        readonly property real ringSpacing: Theme.spacingM * (count - 1)
        readonly property real ringRoom: width - sideMinWidth - Theme.spacingM - ringSpacing
        readonly property real ringSize: {
            const diameter = Math.min(ringRoom / count, height - smallProbe.implicitHeight - Theme.spacingXXS);
            return diameter >= Theme.iconSize ? diameter : 0;
        }
        readonly property real ringsWidth: ringSize > 0 ? count * ringSize + ringSpacing : 0

        Column {
            id: sideHead
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: pairWide.ringSize > 0 ? pairWide.width - pairWide.ringsWidth - Theme.spacingM : pairWide.width
            spacing: Theme.spacingXS

            AccountLine {
                maxWidth: sideHead.width
            }
            Repeater {
                model: pairWide.visible ? card.ringWindows : []
                StyledText {
                    required property var modelData
                    width: sideHead.width
                    text: card.sideText(modelData, pairWide.ringSize > 0)
                    visible: text !== ""
                    font.pixelSize: Theme.fontSizeSmall
                    color: pairWide.ringSize > 0 ? card.mutedColor : card.levelOf(modelData, card.mutedColor)
                    wrapMode: Text.NoWrap
                    elide: Text.ElideRight
                }
            }
        }
        Row {
            visible: pairWide.ringSize > 0
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spacingM
            Repeater {
                model: pairWide.visible ? card.ringWindows.length : 0
                RingCell {
                    required property int index
                    width: pairWide.ringSize
                    win: card.ringWindows[index] ?? null
                    ringSize: pairWide.ringSize
                    labelWidth: width
                }
            }
        }
    }

    // 1×2: the account on top, the rings stacked with their names
    Item {
        id: pairTall
        anchors.fill: parent
        visible: card.hasWindows && card.tall && !card.wide && !card.barsShown
        readonly property int count: Math.max(1, card.ringWindows.length)
        readonly property real cellRoom: (height - tallName.height - Theme.spacingS - Theme.spacingS * (count - 1)) / count
        readonly property real ringSize: Math.max(0, Math.min(width, cellRoom - smallProbe.implicitHeight - Theme.spacingXXS))

        AccountLine {
            id: tallName
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            maxWidth: pairTall.width
        }
        Column {
            anchors.top: tallName.bottom
            anchors.topMargin: Theme.spacingS
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Theme.spacingS
            Repeater {
                model: pairTall.visible ? card.ringWindows.length : 0
                RingCell {
                    required property int index
                    width: pairTall.width
                    win: card.ringWindows[index] ?? null
                    ringSize: pairTall.ringSize
                }
            }
        }
    }

    // 2×2: the account and the reading's age on top, the rings side by side, each with its reset
    Item {
        id: pairBig
        anchors.fill: parent
        visible: card.hasWindows && card.resetsShown && !card.barsShown
        readonly property int count: Math.max(1, card.ringWindows.length)
        readonly property real cellWidth: (width - Theme.spacingM * (count - 1)) / count
        readonly property real detailHeight: smallProbe.implicitHeight * 2 + Theme.spacingXXS
        readonly property real ringSize: Math.max(0, Math.min(cellWidth, height - bigHead.height - Theme.spacingS - smallProbe.implicitHeight - detailHeight - Theme.spacingXXS * 2))

        Item {
            id: bigHead
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: Math.max(mediumProbe.implicitHeight, Theme.iconSizeMedium)

            AccountLine {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                maxWidth: parent.width - (bigAge.visible ? bigAge.width + Theme.spacingS
                    : bigAgeText.visible ? bigAgeText.width + Theme.spacingS : 0)
                header: true
            }
            DIcon {
                id: bigAge
                readonly property bool reached: !!(card.provider && card.provider.limit_reached)
                visible: reached
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                name: "block"
                size: Theme.iconSizeSmall
                color: Theme.error
            }
            StyledText {
                id: bigAgeText
                visible: !bigAge.reached && text !== ""
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: card.kota ? card.kota.ageText(card.provider) : ""
                font.pixelSize: Theme.fontSizeSmall
                color: card.provider && card.provider.stale ? Theme.warning : card.mutedColor
            }
        }
        Row {
            anchors.top: bigHead.bottom
            anchors.topMargin: Theme.spacingS
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Theme.spacingM
            Repeater {
                model: pairBig.visible ? card.ringWindows.length : 0
                RingCell {
                    required property int index
                    width: pairBig.cellWidth
                    win: card.ringWindows[index] ?? null
                    ringSize: pairBig.ringSize
                    showDetail: true
                    hero: true
                }
            }
        }
    }

    // ---------- bars: 3+ wide ----------
    // Rows of two lines (name and %, the bar, the reset) when they fit; otherwise SystemMonitorCard's
    // one-line meters (name, bar, %) sharing the height, as many windows as fit.
    Item {
        id: bars
        anchors.fill: parent
        visible: card.hasWindows && card.barsShown
        readonly property int count: card.windows.length
        readonly property real rowsTop: barsHead.height + Theme.spacingS
        readonly property real room: height - rowsTop
        readonly property real twoLineHeight: mediumProbe.implicitHeight + Theme.spacingXS + DashMetrics.meterBarThickness + Theme.spacingXS + smallProbe.implicitHeight
        readonly property real oneLineHeight: Math.max(mediumProbe.implicitHeight, DashMetrics.meterBarThickness)
        readonly property bool twoLines: card.tall && count * twoLineHeight + (count - 1) * Theme.spacingS <= room
        readonly property real footerHeight: smallProbe.implicitHeight * 2
        readonly property bool footerShown: twoLines && card.sourceText !== "" && count * twoLineHeight + (count - 1) * Theme.spacingS + Theme.spacingS + footerHeight <= room
        readonly property int shown: twoLines ? count : Math.max(1, Math.min(count, Math.floor((room + Theme.spacingXS) / (oneLineHeight + Theme.spacingXS))))
        // Windows with no row are counted ("+2") after the last one; every row leaves the count's room,
        // so the bars still end at the same place
        readonly property int hiddenCount: Math.max(0, count - shown)
        readonly property real moreWidth: hiddenCount > 0 ? moreText.implicitWidth + Theme.spacingS : 0
        readonly property real rowHeight: twoLines ? twoLineHeight : (room - Theme.spacingXS * (shown - 1)) / shown
        readonly property real labelWidth: width / 3
        // One-line rows: every row's reset column is as wide as the widest a reset reads ("Tue 12:00"), so
        // the bars end at the same place whatever each row's text
        readonly property real resetWidth: Math.min(resetProbe.implicitWidth, labelWidth)
        // Two-line rows share the room left over: the gap grows (up to a step of the spacing scale) so
        // the rows do not leave the bottom of a tall card empty
        readonly property real twoLineGap: count > 1 && twoLines
            ? Math.max(Theme.spacingS, Math.min(Theme.spacingXL, (room - count * twoLineHeight - (footerShown ? footerHeight + Theme.spacingS : 0)) / (count - 1)))
            : Theme.spacingS

        // The percentage column likewise: "9%" and "67%" must not move the bar's end
        readonly property real pctWidth: pctProbe.implicitWidth
        StyledText {
            id: pctProbe
            visible: false
            text: "%100"
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
        }
        StyledText {
            id: resetProbe
            visible: false
            // A three-letter day and a time are about as wide as four digits and a time
            text: "0000 00:00"
            font.pixelSize: Theme.fontSizeSmall
        }

        Item {
            id: barsHead
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: Math.max(mediumProbe.implicitHeight, Theme.iconSizeMedium)

            AccountLine {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                maxWidth: parent.width - (barsState.visible ? barsState.width + Theme.spacingS : 0)
                header: true
            }
            Row {
                id: barsState
                readonly property bool reached: !!(card.provider && card.provider.limit_reached)
                readonly property string age: card.kota ? card.kota.ageText(card.provider) : ""
                visible: reached || age !== "" || !!(card.provider && card.provider.plan)
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Theme.spacingXS
                DIcon {
                    visible: barsState.reached
                    anchors.verticalCenter: parent.verticalCenter
                    name: "block"
                    size: Theme.iconSizeSmall
                    color: Theme.error
                }
                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: barsState.reached ? I18n.trFor("kotaBar", "Limit reached") : [card.provider && card.kota ? card.kota.planName(card.provider.plan) : "", barsState.age].filter(x => x).join(" · ")
                    font.pixelSize: Theme.fontSizeSmall
                    color: barsState.reached ? Theme.error : card.provider && card.provider.stale ? Theme.warning : card.mutedColor
                }
            }
        }

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            y: bars.rowsTop
            spacing: bars.twoLines ? bars.twoLineGap : Theme.spacingXS

            // Count model: rows and their bars update in place on new data
            Repeater {
                model: bars.visible ? bars.shown : 0

                Item {
                    id: row
                    required property int index
                    readonly property var win: card.windows[index] ?? null
                    readonly property bool known: card.known(win)
                    readonly property color level: card.levelOf(win, card.accentColor)
                    width: parent.width
                    height: bars.rowHeight

                    StyledText {
                        id: rowLabel
                        anchors.left: parent.left
                        y: bars.twoLines ? 0 : (parent.height - height) / 2
                        // One line: the label column (the bar starts after it). Never the text's own
                        // implicitWidth: an eliding text then loops on its width.
                        width: bars.twoLines ? parent.width - rowPct.width - Theme.spacingS : bars.labelWidth
                        text: row.win?.id.startsWith("weekly:") ? row.win.label : (card.kota ? card.kota.windowLabel(row.win) : "")
                        font.pixelSize: Theme.fontSizeMedium
                        color: card.contentColor
                        // No wrapping: a wrapping text's implicitWidth follows its width (binding loop)
                        wrapMode: Text.NoWrap
                        elide: Text.ElideRight
                    }
                    StyledText {
                        id: rowPct
                        anchors.right: parent.right
                        anchors.rightMargin: bars.moreWidth
                        y: bars.twoLines ? 0 : (parent.height - height) / 2
                        width: bars.twoLines ? implicitWidth : bars.pctWidth
                        horizontalAlignment: Text.AlignRight
                        wrapMode: Text.NoWrap
                        text: row.known ? card.kota.pctText(row.win.percent) : "—"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Theme.fontWeightMedium
                        color: card.levelOf(row.win, card.contentColor)
                    }
                    // Dux's meter bar (SystemMonitorCard)
                    Rectangle {
                        x: bars.twoLines ? 0 : bars.labelWidth + Theme.spacingM
                        y: bars.twoLines ? rowLabel.height + Theme.spacingXS : (parent.height - height) / 2
                        width: bars.twoLines ? parent.width : Math.max(0, rowReset.x - x - Theme.spacingS)
                        height: DashMetrics.meterBarThickness
                        radius: Theme.fullRadius(width, height)
                        color: Theme.withAlpha(card.contentColor, Theme.stateLayerFocus)

                        Rectangle {
                            anchors.left: parent.left
                            width: row.known ? parent.width * Math.min(Math.max(row.win.percent / 100, 0), 1) : 0
                            height: parent.height
                            radius: parent.radius
                            color: row.level

                            Behavior on width {
                                enabled: DashMetrics.animationsEnabled
                                NumberAnimation {
                                    duration: DashMetrics.meterDuration
                                    easing.type: Easing.BezierSpline
                                    easing.bezierCurve: Theme.expressiveCurves.standard
                                }
                            }
                        }
                    }
                    StyledText {
                        id: rowReset
                        visible: text !== ""
                        anchors.left: bars.twoLines ? parent.left : undefined
                        anchors.right: bars.twoLines ? parent.right : rowPct.left
                        anchors.rightMargin: bars.twoLines ? 0 : Theme.spacingS
                        anchors.bottom: bars.twoLines ? parent.bottom : undefined
                        anchors.verticalCenter: bars.twoLines ? undefined : parent.verticalCenter
                        width: bars.twoLines ? implicitWidth : bars.resetWidth
                        horizontalAlignment: bars.twoLines ? Text.AlignLeft : Text.AlignRight
                        text: {
                            if (!card.kota || !row.win)
                                return "";
                            if (bars.twoLines)
                                return card.kota.windowDetail(row.win, card.provider);
                            if (row.win.offline)
                                return I18n.trFor("kotaBar", "Offline");
                            if (row.win.reset_passed)
                                return I18n.trFor("kotaBar", "Reset");
                            return row.win.resets_at && !row.win.not_started ? card.kota.clockText(row.win.resets_at) : "";
                        }
                        font.pixelSize: Theme.fontSizeSmall
                        color: card.mutedColor
                        wrapMode: Text.NoWrap
                        elide: Text.ElideRight
                    }
                }
            }
        }

        StyledText {
            id: moreText
            visible: bars.hiddenCount > 0
            anchors.right: parent.right
            // Beside the last row
            y: bars.rowsTop + (bars.shown - 1) * (bars.rowHeight + Theme.spacingXS) + (bars.rowHeight - height) / 2
            text: I18n.trFor("kotaBar", "+%1").arg(bars.hiddenCount)
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
            wrapMode: Text.NoWrap
        }

        // Where the values come from and when they were measured; a stale account's error
        StyledText {
            visible: bars.footerShown
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
            text: card.provider && (card.provider.stale || card.provider.offline) && card.provider.error ? card.kota.shortErrorText(card.provider) + " · " + card.sourceText : card.sourceText
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
        }
    }

    // ---------- no values: no login, still loading, or the account's error ----------
    // The shared empty look: the reason as the title, the account's name under it where there is room.
    // A one-column card shows only the icon; whenever the reason is cut or not shown, it is in the
    // tooltip.
    KotaEmptyState {
        id: empty
        wrapTitle: true
        anchors.fill: parent
        visible: !card.hasWindows
        face: card.provider ? "(;_;)" : "(-_-)"
        iconName: card.provider ? "cloud_off" : "person_off"
        subtitle: card.provider ? card.accountName : ""
        inkColor: card.mutedColor
        titleColor: card.contentColor
        title: {
            if (!card.kota || !card.kota.state)
                return I18n.trFor("kotaBar", "Loading…");
            if (!card.provider && (card.widgetOptions.account ?? "") !== "")
                return I18n.trFor("kotaBar", "Account not found");
            if (!card.provider)
                return card.wide ? I18n.trFor("kotaBar", "No Claude or Codex login found") : I18n.trFor("kotaBar", "No login");
            return (card.barsShown || card.resetsShown ? card.kota.errorText(card.provider) : card.kota.shortErrorText(card.provider)) || "—";
        }
    }

    MouseArea {
        id: hover
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
    }
    DTooltipHost {
        target: card
        hoverArea: hover
        multiline: true
        text: card.tipText || (!card.hasWindows && empty.cut ? card.emptyReason : "")
    }
}
