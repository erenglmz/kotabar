import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import qs.Modules.Sysmon

// Limit card: one account's limit windows, the account picked in the card's options (else the default
// account). Its steps follow the size as Dux's MetricCard does (wide = two row units across, tall = two
// row units high), with a third step at three columns:
//   1×1          one ring and nothing else: its short top arc is the 5-hour window, its long bottom arc
//                the weekly one, the 5-hour % inside; the account and the values are in the tooltip
//   2×1 / 1×2    a second ring (weekly); 2×1 also lists compact reset times
//   2×2          each ring also shows its reset ("2 h 10 min → 14:30") under it
//   3+ wide      bars instead of rings: one row per window (name, %, bar, reset), extra windows
//                (weekly:<model>) included, as Dux's SystemMonitorCard draws its meters
// A stale value is grey (KotaWidget.levelColor); its measurement age is in the card's tooltip.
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
    readonly property string cardTitle: I18n.trFor("kotaBar", "Limits")
    Accessible.name: cardTitle

    readonly property string tipText: kota && provider && hasWindows ? kota.limitTip(provider, windows) : ""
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

    function detailFor(w) {
        return kota && w ? kota.windowDetail(w, provider) : "";
    }

    function meterRowHeight(w) {
        return mediumProbe.implicitHeight + Theme.spacingXS + DashMetrics.meterBarThickness
            + (detailFor(w) ? Theme.spacingXS + smallProbe.implicitHeight : 0);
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

    component AccountCaption: Row {
        id: caption
        spacing: Theme.spacingXS

        DIcon {
            id: reached
            visible: !!card.provider?.limit_reached
            name: "block"
            size: Theme.iconSizeSmall
            color: Theme.error
            anchors.verticalCenter: parent.verticalCenter
        }
        StyledText {
            width: Math.max(0, caption.width - (reached.visible ? reached.width + caption.spacing : 0))
            text: [card.accountName, card.barsShown && card.kota ? card.kota.planName(card.provider?.plan) : "",
                card.kota ? card.kota.ageText(card.provider) : ""].filter(Boolean).join(" · ")
            font.pixelSize: Theme.fontSizeSmall
            color: card.provider?.stale ? Theme.warning : card.mutedColor
            horizontalAlignment: Text.AlignRight
            wrapMode: Text.NoWrap
            elide: Text.ElideLeft
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    // Every size and the empty state start with the same title row.
    KotaCardHead {
        id: head
        visible: !single.visible
        anchors.left: parent.left
        anchors.top: parent.top
        width: pairWide.visible ? sideHead.width : caption.visible ? parent.width / 2 : parent.width
        iconName: "speed"
        iconSource: card.kota && card.provider ? card.kota.logoFor(card.provider.id) : ""
        title: card.cardTitle
        accentColor: (card.kota ? card.kota.provTint(card.provider) : null) || card.accentColor
        contentColor: card.contentColor
    }
    AccountCaption {
        id: caption
        visible: card.hasWindows && (card.resetsShown || card.barsShown)
        anchors.right: parent.right
        anchors.verticalCenter: head.verticalCenter
        width: Math.max(0, parent.width / 2 - Theme.spacingS)
    }

    // One ring (Dux's DRingGauge) with the percentage inside, its short name and, on the 2×2 step,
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

        DRingGauge {
            id: gauge
            anchors.horizontalCenter: parent.horizontalCenter
            width: cell.ringSize
            height: cell.ringSize
            // An unknown window keeps the empty track (a negative value would hide the whole ring).
            value: card.known(cell.win) ? Math.max(0, Math.min(100, cell.win.percent)) / 100 : 0
            // Scale with Dux's small ring proportions while keeping the existing minimum stroke.
            strokeWidth: Math.max(Theme.spacingXS + Theme.spacingXXS, cell.ringSize * MonitorMetrics.ringStrokeSmall / MonitorMetrics.ringSizeSmall)
            ringColor: card.levelOf(cell.win, card.accentColor)
            trackColor: Theme.withAlpha(card.contentColor, Theme.stateLayerFocus)

            StyledText {
                // The text box is the space inside the ring stroke, so "100%" shrinks to fit it
                anchors.centerIn: parent
                width: gauge.innerSize
                height: gauge.innerSize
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
            text: card.detailFor(cell.win)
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

    // 1×1: one ring split in two arcs, filling clockwise. With only one of the two windows (a
    // weekly-only plan) that window takes the whole ring.
    Item {
        id: single
        anchors.fill: parent
        visible: card.hasWindows && !card.twoRings && !card.barsShown
        readonly property real ringSize: Math.max(0, Math.min(width, height))
        readonly property var session: card.windows.find(w => w.id === "session") ?? null
        readonly property var weekly: card.windows.find(w => w.id === "weekly") ?? null
        readonly property var lead: session ?? weekly ?? card.ringWindows[0] ?? null
        readonly property bool split: session !== null && weekly !== null
        readonly property real stroke: Math.max(Theme.spacingXS + Theme.spacingXXS, ringSize * MonitorMetrics.ringStrokeSmall / MonitorMetrics.ringSizeSmall)
        // The gap between the arcs: a stroke's width plus Dux's track gap, as an angle on the ring
        readonly property real radius: Math.max(1, ringSize / 2 - stroke / 2)
        readonly property real gapAngle: (stroke + Theme.spacingXS) / radius * 180 / Math.PI
        // The 5-hour arc spans 140° over the top, the weekly one the other 220°
        readonly property real topSpan: 140

        component Arc: DRingGauge {
            property var win: null
            anchors.centerIn: parent
            width: single.ringSize
            height: single.ringSize
            value: card.known(win) ? Math.max(0, Math.min(100, win.percent)) / 100 : 0
            strokeWidth: single.stroke
            ringColor: card.levelOf(win, card.accentColor)
            trackColor: Theme.withAlpha(card.contentColor, Theme.stateLayerFocus)
        }

        Arc {
            id: topArc
            win: single.split ? single.session : single.lead
            startAngle: single.split ? -90 - single.topSpan / 2 + single.gapAngle / 2 : -90
            spanAngle: single.split ? single.topSpan - single.gapAngle : 360
        }
        Arc {
            visible: single.split
            win: single.weekly
            startAngle: -90 + single.topSpan / 2 + single.gapAngle / 2
            spanAngle: 360 - single.topSpan - single.gapAngle
        }
        StyledText {
            // The text box is the space inside the ring stroke, so "100%" shrinks to fit it
            anchors.centerIn: parent
            width: topArc.innerSize
            height: topArc.innerSize
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.NoWrap
            fontSizeMode: Text.Fit
            minimumPixelSize: Theme.fontSizeSmall
            text: card.known(single.lead) ? card.kota.pctText(single.lead.percent) : "—"
            font.pixelSize: Theme.fontSizeXLarge
            font.weight: Theme.fontWeightMedium
            color: card.levelOf(single.lead, card.contentColor)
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
            // The rings use the full height at the right; the text starts below the shared title.
            y: head.height + Theme.spacingXXS
            width: pairWide.ringSize > 0 ? pairWide.width - pairWide.ringsWidth - Theme.spacingM : pairWide.width
            spacing: Theme.spacingXXS

            StyledText {
                width: parent.width
                text: card.accountName
                font.pixelSize: Theme.fontSizeSmall
                color: card.mutedColor
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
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
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingXXS
        anchors.bottom: parent.bottom
        visible: card.hasWindows && card.tall && !card.wide && !card.barsShown
        readonly property int count: Math.max(1, card.ringWindows.length)
        readonly property real cellRoom: (height - tallName.height - Theme.spacingS - Theme.spacingS * (count - 1)) / count
        readonly property real ringSize: Math.max(0, Math.min(width, cellRoom - smallProbe.implicitHeight - Theme.spacingXXS))

        StyledText {
            id: tallName
            width: parent.width
            text: card.accountName
            font.pixelSize: Theme.fontSizeSmall
            color: card.contentColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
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
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: parent.bottom
        visible: card.hasWindows && card.resetsShown && !card.barsShown
        readonly property int count: Math.max(1, card.ringWindows.length)
        readonly property real cellWidth: (width - Theme.spacingM * (count - 1)) / count
        readonly property real detailHeight: card.ringWindows.some(w => card.detailFor(w) !== "") ? smallProbe.implicitHeight * 2 + Theme.spacingXXS : 0
        readonly property real ringSize: Math.max(0, Math.min(cellWidth, height - smallProbe.implicitHeight - detailHeight - Theme.spacingXXS))

        Row {
            anchors.top: parent.top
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
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: parent.bottom
        visible: card.hasWindows && card.barsShown
        readonly property int count: card.windows.length
        readonly property real room: height
        readonly property real twoLineTotalHeight: card.windows.reduce((sum, w) => sum + card.meterRowHeight(w), 0)
        readonly property real oneLineHeight: Math.max(mediumProbe.implicitHeight, DashMetrics.meterBarThickness)
        readonly property bool twoLines: card.tall && twoLineTotalHeight + (count - 1) * Theme.spacingS <= room
        readonly property int shown: twoLines ? count : Math.max(1, Math.min(count, Math.floor((room + Theme.spacingXS) / (oneLineHeight + Theme.spacingXS))))
        // Windows with no row are counted ("+2") after the last one; every row leaves the count's room,
        // so the bars still end at the same place
        readonly property int hiddenCount: Math.max(0, count - shown)
        readonly property real moreWidth: hiddenCount > 0 ? moreText.implicitWidth + Theme.spacingS : 0
        readonly property real rowHeight: (room - Theme.spacingXS * (shown - 1)) / shown
        readonly property real labelWidth: width / 3
        // One-line rows: every row's reset column is as wide as the widest a reset reads ("Tue 12:00"), so
        // the bars end at the same place whatever each row's text
        readonly property real resetWidth: Math.min(resetProbe.implicitWidth, labelWidth)
        // Two-line rows share the room left over: the gap grows (up to a step of the spacing scale) so
        // the rows do not leave the bottom of a tall card empty
        readonly property real twoLineGap: count > 1 && twoLines
            ? Math.max(Theme.spacingS, Math.min(Theme.spacingXL, (room - twoLineTotalHeight) / (count - 1)))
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

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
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
                    height: bars.twoLines ? card.meterRowHeight(win) : bars.rowHeight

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
                        // The widest a percentage reads ("%100"), never its own implicitWidth (a loop)
                        width: bars.pctWidth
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

                            MeterBehavior on width {}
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
                        // Two lines: the row's width through its anchors. Never the text's own
                        // implicitWidth: an eliding text then loops on its width.
                        width: bars.twoLines ? parent.width : bars.resetWidth
                        horizontalAlignment: bars.twoLines ? Text.AlignLeft : Text.AlignRight
                        text: {
                            if (!card.kota || !row.win)
                                return "";
                            if (bars.twoLines)
                                return card.detailFor(row.win);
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
            y: (bars.shown - 1) * (bars.rowHeight + Theme.spacingXS) + (bars.rowHeight - height) / 2
            text: I18n.trFor("kotaBar", "+%1").arg(bars.hiddenCount)
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
            wrapMode: Text.NoWrap
        }


    }

    // ---------- no values: no login, still loading, or the account's error ----------
    // The shared empty look: the reason as the title, the account's name under it where there is room.
    // A one-column card shows only the icon; whenever the reason is cut or not shown, it is in the
    // tooltip.
    KotaEmptyState {
        id: empty
        wrapTitle: true
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: parent.bottom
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
