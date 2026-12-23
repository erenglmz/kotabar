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

    readonly property bool wide: width >= DashMetrics.gridRowUnit * 2
    readonly property bool tall: height >= DashMetrics.gridRowUnit * 2
    readonly property bool detailed: wide && tall
    readonly property var streak: kota?.claudeGrid?.streak
    readonly property var activeDays: kota?.currentUsagePage?.active_days
    readonly property var periodDays: UsageData.dayCount(kota?.currentUsagePage)
    readonly property var recentDays: tall && kota
        ? UsageData.windowCells(kota.usageDays, kota.usageToday - 13, kota.usageToday + 1) : []
    readonly property bool hasRecentDays: recentDays.some(cell => cell?.state === "used" || UsageData.isIdle(cell))
    readonly property string noData: I18n.trFor("kotaBar", "No data")
    // While the first scan of the logs runs, older days may still add to these: shown as at least.
    readonly property string atLeast: kota?.claudeGrid?.complete === false ? "≥" : ""
    // Days of the period with no log are unknown, so the active day count is a lower bound too
    readonly property var periodCells: kota ? UsageData.periodWindow(kota.usageDays, kota.currentUsagePage, kota.usageToday) : []
    readonly property bool daysUnrecorded: periodCells.some(cell => !cell || cell.state === "norecord")
    readonly property string daysAtLeast: atLeast || (daysUnrecorded ? "≥" : "")

    tone: widgetOptions.tone ?? ""
    pad: Theme.spacingM
    clipContent: true

    function days(count) {
        return (count === 1 && !atLeast ? I18n.trFor("kotaBar", "%1 day") : I18n.trFor("kotaBar", "%1 days")).arg(atLeast + count);
    }

    // The icon and, where there is room, the title; the figure sits at the bottom left as in Dux's MetricCard
    KotaCardHead {
        anchors.top: parent.top
        width: parent.width
        iconName: "local_fire_department"
        title: I18n.trFor("kotaBar", "Usage streak")
        showIcon: card.wide
        accentColor: card.accentColor
        contentColor: card.contentColor
    }

    Column {
        anchors.bottom: parent.bottom
        width: parent.width
        spacing: Theme.spacingXXS

        StyledText {
            width: parent.width
            text: !UsageData.isCount(card.streak?.current) ? card.noData
                : card.wide ? card.days(card.streak.current) : card.atLeast + card.streak.current
            font.pixelSize: !UsageData.isCount(card.streak?.current) ? Theme.fontSizeMedium
                : card.detailed ? Theme.fontSizeDisplay : card.wide ? Theme.fontSizeXXLarge : DashMetrics.tileValueSizeCompact
            font.weight: Theme.fontWeightMedium
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: Theme.fontSizeSmall
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
            color: UsageData.isCount(card.streak?.current) ? card.contentColor : card.mutedColor
        }
        // The unit of the streak is days.
        StyledText {
            width: parent.width
            text: I18n.trFor("kotaBar", "Days")
            visible: !card.wide && UsageData.isCount(card.streak?.current)
            font.pixelSize: Theme.fontSizeSmall
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
            color: card.mutedColor
        }
        StyledText {
            width: parent.width
            visible: card.wide || card.tall
            text: card.wide ? I18n.trFor("kotaBar", "Longest streak: %1").arg(UsageData.isCount(card.streak?.longest) ? card.days(card.streak.longest) : card.noData)
                : I18n.trFor("kotaBar", "Longest: %1").arg(UsageData.isCount(card.streak?.longest) ? card.atLeast + card.streak.longest : "—")
            font.pixelSize: Theme.fontSizeSmall
            elide: Text.ElideRight
            color: card.mutedColor
        }
        StyledText {
            width: parent.width
            visible: card.detailed
            text: UsageData.isCount(card.activeDays) && card.periodDays !== null
                ? I18n.trFor("kotaBar", "%1 / %2 active days").arg(card.daysAtLeast + card.activeDays).arg(card.periodDays)
                : I18n.trFor("kotaBar", "Active days: %1").arg(card.noData)
            font.pixelSize: Theme.fontSizeSmall
            elide: Text.ElideRight
            color: card.mutedColor
        }
        // Air between the figures and the dots
        Item {
            width: parent.width
            height: Theme.spacingXS
            visible: dots.visible
        }
        // The last two weeks: one row, or two of seven in a narrow card, from edge to edge. Days used one
        // after another run together into one pill: the streak itself.
        Grid {
            id: dots
            readonly property real side: Math.max(0, Math.min(Theme.spacingM, Math.floor((width - Theme.spacingXS * (columns - 1)) / columns)))
            width: parent.width
            columns: card.wide ? 14 : 7
            columnSpacing: (width - side * columns) / (columns - 1)
            rowSpacing: Theme.spacingXS
            visible: card.tall && card.hasRecentDays

            Repeater {
                model: card.recentDays

                Item {
                    id: dot
                    required property var modelData
                    required property int index
                    readonly property bool used: modelData?.state === "used"
                    readonly property bool idle: UsageData.isIdle(modelData)
                    readonly property bool first: index % dots.columns === 0
                    readonly property bool joinsNext: used && (index + 1) % dots.columns !== 0 && card.recentDays[index + 1]?.state === "used"
                    readonly property bool joinsPrevious: used && !first && card.recentDays[index - 1]?.state === "used"

                    width: dots.side
                    height: width
                    Accessible.name: modelData?.date ? card.kota.gridTip(modelData) : card.noData

                    Rectangle {
                        visible: dot.used
                        width: parent.width + (dot.joinsNext ? dots.columnSpacing + Theme.outlineWidth : 0)
                        height: parent.height
                        radius: height / 2
                        topLeftRadius: dot.joinsPrevious ? 0 : radius
                        bottomLeftRadius: topLeftRadius
                        topRightRadius: dot.joinsNext ? 0 : radius
                        bottomRightRadius: topRightRadius
                        color: card.accentColor
                    }
                    Rectangle {
                        visible: !dot.used
                        anchors.centerIn: parent
                        width: Math.round(parent.width / 2)
                        height: width
                        radius: width / 2
                        color: Theme.withAlpha(card.contentColor, dot.idle ? Theme.stateLayerDrag * 2 : Theme.stateLayerDrag)
                    }
                }
            }
        }
        StyledText {
            width: parent.width
            visible: card.detailed && !card.hasRecentDays
            text: I18n.trFor("kotaBar", "Last 14 days: %1").arg(card.noData)
            font.pixelSize: Theme.fontSizeSmall
            elide: Text.ElideRight
            color: card.mutedColor
        }
    }
}
