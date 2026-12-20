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

    Column {
        id: summary
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        spacing: Theme.spacingXXS

        StyledText {
            width: parent.width
            height: card.tall ? implicitHeight : Math.max(0, parent.parent.height - head.height - periodText.implicitHeight - Theme.spacingXXS * 2)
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
