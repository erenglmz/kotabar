// Adapted from DankMaterialShell Modules/DDash/Overview/WellbeingOverviewCard.qml (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
import QtQuick
import QtQuick.Layouts
import Quickshell.Widgets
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
    readonly property var models: UsageData.modelTotals(kota?.currentUsageDays ?? [])
    readonly property var coverage: UsageData.modelCoverage(kota?.currentUsageDays ?? [])
    readonly property real total: models.reduce((sum, row) => sum + row.tokens, 0)
    readonly property int maxRows: 5
    readonly property var rows: {
        if (models.length <= maxRows)
            return models;
        const named = models.slice(0, maxRows - 1);
        const other = models.slice(maxRows - 1).reduce((sum, row) => sum + row.tokens, 0);
        return named.concat([{id: "", tokens: other}]);
    }
    // The two models used most are the farthest apart (primary, tertiary): secondary is close to primary
    // in many themes, so it comes third. The tonal tints are too faint to read on the card, so they
    // are last (a fourth and fifth model are rare).
    readonly property var palette: [Theme.primary, Theme.tertiary, Theme.secondary,
        Theme.withAlpha(Theme.primary, Theme.tonalTintAlpha),
        Theme.withAlpha(Theme.tertiary, Theme.tonalTintAlpha)]

    tone: widgetOptions.tone ?? ""
    clipContent: true

    function label(row) {
        return row.id ? UsageData.modelLabel(row.id) : I18n.trFor("kotaBar", "Other models");
    }

    function percent(tokens) {
        return kota?.pctText(tokens / total * 100) ?? "";
    }

    // The icon and the title: the detailed step names the card, a one-row card says its leading model
    KotaCardHead {
        id: head
        width: parent.width
        iconName: "stacked_bar_chart"
        title: card.detailed || !card.models.length
            ? (card.models.length ? I18n.trFor("kotaBar", "Model usage") : I18n.trFor("kotaBar", "Model usage: %1").arg(I18n.trFor("kotaBar", "No data")))
            : I18n.trFor("kotaBar", "%1 · %2").arg(card.label(card.models[0])).arg(card.percent(card.models[0].tokens))
        accentColor: card.accentColor
        contentColor: card.models.length ? card.contentColor : card.mutedColor
    }

    Column {
        width: parent.width
        // One row: the bar sits at the bottom, under the title; taller, the rows follow the title
        y: card.detailed ? head.height + Theme.spacingS : parent.height - height
        spacing: Theme.spacingS

        ClippingRectangle {
            id: bar
            width: parent.width
            height: DashMetrics.meterBarThickness
            radius: Theme.fullRadius(width, height)
            color: Theme.withAlpha(card.contentColor, Theme.stateLayerFocus)
            visible: card.models.length > 0

            Row {
                anchors.fill: parent

                Repeater {
                    model: card.rows

                    Rectangle {
                        required property int index
                        required property var modelData
                        width: bar.width * (modelData.tokens / card.total)
                        height: bar.height
                        color: card.palette[index]
                    }
                }
            }
        }

        Column {
            width: parent.width
            spacing: Theme.spacingXS
            visible: card.detailed && card.models.length > 0

            Repeater {
                model: card.detailed ? card.rows : []

                RowLayout {
                    required property int index
                    required property var modelData
                    width: parent.width
                    spacing: Theme.spacingS

                    Rectangle {
                        Layout.preferredWidth: Theme.spacingS
                        Layout.preferredHeight: Theme.spacingS
                        radius: Math.min(Theme.cornerRadiusS, width / 2)
                        color: card.palette[index]
                    }
                    StyledText {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        text: card.label(modelData)
                        font.pixelSize: Theme.fontSizeSmall
                        color: card.contentColor
                        elide: Text.ElideRight
                    }
                    StyledText {
                        text: card.kota.fmtTokens(modelData.tokens)
                        font.pixelSize: Theme.fontSizeSmall
                        color: card.mutedColor
                    }
                    StyledText {
                        text: card.percent(modelData.tokens)
                        font.pixelSize: Theme.fontSizeSmall
                        color: card.mutedColor
                    }
                }
            }
        }

        // Some days of the period have no model split (stored before it was recorded): the shares
        // are of the days that do, and the card says how many those are
        StyledText {
            width: parent.width
            visible: card.models.length > 0 && card.coverage.known < card.coverage.used
            text: I18n.trFor("kotaBar", "from %1 of %2 days").arg(card.coverage.known).arg(card.coverage.used)
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
            elide: Text.ElideRight
        }
    }
}
