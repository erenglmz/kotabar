// Adapted from DankMaterialShell Modules/DDash/Overview/MetricCard.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import qs.Modules.Sysmon
import "KotaUsageData.js" as UsageData

Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    readonly property bool wide: width >= DashMetrics.gridRowUnit * 2
    readonly property bool tall: height >= DashMetrics.gridRowUnit * 2
    readonly property bool showTrend: wide && tall && total.value !== null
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
        if (!wide || total.value === null || lowerBound)
            return null;
        const previous = UsageData.totals(UsageData.windowCells(kota.usageDays, start - days.length, start));
        return previous.value === null || previous.partial ? null : total.value - previous.value;
    }
    readonly property string periodLabel: {
        switch (period) {
        case "today":
            return I18n.trFor("kotaBar", "Tokens today");
        case "week":
            return I18n.trFor("kotaBar", "Tokens in the last 7 days");
        default:
            return I18n.trFor("kotaBar", "Tokens this period");
        }
    }

    tone: widgetOptions.tone ?? ""
    clipContent: true

    // The icon and, where there is room, the title; the figure sits at the bottom left as in Dux's MetricCard
    KotaCardHead {
        id: head
        width: parent.width
        iconName: "functions"
        title: card.periodLabel
        showTitle: card.wide
        accentColor: card.accentColor
        contentColor: card.contentColor
    }

    Column {
        id: summary
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        spacing: Theme.spacingXXS

        StyledText {
            width: parent.width
            text: card.total.value === null ? I18n.trFor("kotaBar", "No data")
                : (card.lowerBound ? "≥" : "") + card.kota.compactTokens(card.total.value, 1, card.lowerBound)
            font.pixelSize: card.total.value === null ? Theme.fontSizeMedium
                : card.showTrend ? Theme.fontSizeDisplay : card.wide ? Theme.fontSizeXXLarge : DashMetrics.tileValueSizeCompact
            font.weight: Theme.fontWeightMedium
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: Theme.fontSizeSmall
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
            color: card.total.value === null ? card.mutedColor : card.contentColor
        }
        // Where the title is only the icon, the period is said under the figure
        StyledText {
            width: parent.width
            visible: !card.wide
            text: card.periodLabel
            font.pixelSize: Theme.fontSizeSmall
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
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
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
            color: card.mutedColor
        }
    }

    DSparkline {
        anchors.left: parent.left
        anchors.leftMargin: Theme.outlineWidthFocused
        anchors.right: parent.right
        anchors.rightMargin: Theme.outlineWidthFocused
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: summary.top
        anchors.bottomMargin: Theme.spacingS
        visible: card.showTrend && height > 0
        values: visible ? card.total.values : []
        curved: false
        showDots: values.filter(value => value !== null).length === 1
        dotRadius: Theme.outlineWidthFocused
        lineColor: card.accentColor
        lineWidth: Theme.outlineWidthFocused
        fillOpacity: MonitorMetrics.tileTrendFillAlpha
    }
}
