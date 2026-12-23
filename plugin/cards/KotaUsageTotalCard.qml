// Adapted from DankMaterialShell Modules/DDash/Overview/MetricCard.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import "KotaUsageData.js" as UsageData

Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    readonly property bool wide: (widgetOptions.w ?? 1) >= 2
    readonly property bool tall: (widgetOptions.h ?? 1) >= 2
    readonly property bool showTrend: tall && total.value !== null
    readonly property string period: widgetOptions.period ?? "current"
    readonly property real start: period === "today" ? kota?.usageToday ?? NaN
        : period === "week" ? (kota?.usageToday ?? NaN) - 6 : UsageData.dayNumber(kota?.currentUsagePage?.start)
    readonly property var days: {
        if (!kota)
            return [];
        if (period === "current")
            return kota.currentUsageDays;
        return UsageData.windowCells(kota.usageDays, start, kota.usageToday + 1);
    }
    readonly property var total: UsageData.totals(days)
    readonly property bool lowerBound: total.partial || kota?.claudeGrid?.complete === false
    readonly property var difference: {
        if (!wide || !tall || total.value === null || lowerBound)
            return null;
        const previous = UsageData.totals(UsageData.windowCells(kota.usageDays, start - days.length, start));
        return previous.value === null || previous.partial ? null : total.value - previous.value;
    }
    readonly property string periodLabel: {
        switch (period) {
        case "today":
            return I18n.trFor("kotaBar", "Today");
        case "week":
            return I18n.trFor("kotaBar", "Last 7 days");
        default:
            return (kota?.claudeGrid && kota.claudeGrid.renewal_source !== "resubscribed" ? "~" : "") + I18n.trFor("kotaBar", "This period");
        }
    }

    tone: widgetOptions.tone ?? ""
    pad: Theme.spacingM
    clipContent: true

    // Give the title the full width on single-column cards.
    KotaCardHead {
        id: head
        anchors.top: parent.top
        width: parent.width
        iconName: "functions"
        title: I18n.trFor("kotaBar", "Token total")
        showIcon: card.wide
        accentColor: card.accentColor
        contentColor: card.contentColor
    }

    // One row: the summary fills the room under the title; taller cards keep it at the bottom,
    // under the columns.
    Column {
        id: summary
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: card.tall ? implicitHeight : Math.max(0, parent.height - head.height - Theme.spacingXXS)
        spacing: Theme.spacingXXS

        StyledText {
            id: valueText
            width: parent.width
            // Tall: one line of the set font (a fitted text's own implicit height follows its height)
            height: card.tall ? Math.ceil(valueMetrics.height) : Math.max(0, summary.height - periodText.implicitHeight - summary.spacing)
            text: card.total.value === null ? I18n.trFor("kotaBar", "No data")
                : (card.lowerBound ? "≥" : "") + card.kota.compactTokens(card.total.value, 1, card.lowerBound)
            font.pixelSize: card.total.value === null ? Theme.fontSizeMedium
                : card.tall && card.wide ? Theme.fontSizeXXLarge : DashMetrics.tileValueSizeCompact
            font.weight: Theme.fontWeightMedium
            fontSizeMode: card.tall ? Text.HorizontalFit : Text.Fit
            minimumPixelSize: Theme.fontSizeSmall
            wrapMode: Text.NoWrap
            elide: Text.ElideNone
            color: card.total.value === null ? card.mutedColor : card.contentColor
        }
        FontMetrics {
            id: valueMetrics
            font: valueText.font
        }
        // Period information is separate from the card name at every size.
        StyledText {
            id: periodText
            width: parent.width
            text: card.periodLabel
            font.pixelSize: Theme.fontSizeSmall
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
            color: card.mutedColor
        }
        StyledText {
            width: parent.width
            visible: card.difference !== null
            text: {
                if (card.difference === null)
                    return "";
                const sign = card.difference < 0 ? "−" : card.difference > 0 ? "+" : "";
                return I18n.trFor("kotaBar", "%1 vs previous").arg(sign + card.kota.compactTokens(Math.abs(card.difference), 1));
            }
            font.pixelSize: Theme.fontSizeSmall
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
            color: card.mutedColor
        }
    }

    // One column per day, its height the day's tokens against the period's busiest day; a day with
    // no reading is an empty slot. Today's stands out, the days before it are a quieter tone. Hovering a
    // column names its day and its tokens.
    Item {
        id: columns
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: summary.top
        anchors.bottomMargin: Theme.spacingS
        visible: card.showTrend && height > 0
        readonly property var values: card.total.values
        readonly property real peak: Math.max(1, ...values.map(v => v ?? 0))
        readonly property int count: Math.max(1, values.length)
        readonly property real gap: count > 14 ? Theme.spacingXXS : Theme.spacingXS
        readonly property real barWidth: Math.max(1, (width - gap * (count - 1)) / count)
        // A few days stay slim columns, from the card's left edge to its right one
        readonly property real slim: Math.min(barWidth, Theme.spacingM)
        readonly property real step: values.length > 1 ? (width - slim) / (values.length - 1) : 0
        readonly property color quietColor: card.tinted ? Theme.withAlpha(card.contentColor, Theme.stateLayerDrag * 2)
            : Theme.blend(Theme.primaryContainer, card.accentColor, Theme.stateLayerDrag)
        property int hovered: -1

        function dayText(index) {
            if (!Number.isFinite(card.start))
                return "";
            const iso = new Date((card.start + index) * 86400000).toISOString().slice(0, 10);
            return card.kota ? card.kota.longDate(iso, "d MMM") : iso;
        }

        Repeater {
            model: columns.visible ? columns.values.length : 0

            Rectangle {
                required property int index
                readonly property var value: columns.values[index]
                x: Math.round(index * columns.step)
                width: columns.slim
                // A known day of zero still shows a hairline, so it reads as measured
                height: value === null ? 0 : Math.max(Theme.outlineWidthFocused, columns.height * value / columns.peak)
                anchors.bottom: parent.bottom
                radius: Math.min(width, height) / 2
                color: columns.hovered === index ? card.contentColor
                    : index === columns.values.length - 1 ? card.accentColor : columns.quietColor
            }
        }

        MouseArea {
            id: columnHover
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
            onPositionChanged: mouse => {
                const i = columns.step > 0 ? Math.round((mouse.x - columns.slim / 2) / columns.step) : 0;
                columns.hovered = i >= 0 && i < columns.values.length ? i : -1;
            }
            onExited: columns.hovered = -1
        }

        DTooltipHost {
            target: columns
            hoverArea: columnHover
            text: {
                const i = columns.hovered;
                if (i < 0)
                    return "";
                const v = columns.values[i];
                return columns.dayText(i) + " · " + (v === null ? I18n.trFor("kotaBar", "No data") : card.kota.compactTokens(v, 1));
            }
        }
    }
}
