import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview

// Support card: the panel's old support block (version, a line about the project, the GitHub and
// issue links) on Dux's card surface. Smaller cards drop the logo and the line, and a narrow card
// keeps only the links' icons.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null
    // Two rows tall: room for the logo and the line; two columns wide: room for the links' labels
    readonly property bool tall: height >= DashMetrics.heightForRows(2) - 0.5
    readonly property bool wide: width >= DashMetrics.preferredColumnWidth * 2

    tone: widgetOptions.tone ?? ""

    Column {
        anchors.centerIn: parent
        width: parent.width
        spacing: card.tall ? Theme.spacingM : Theme.spacingS

        DSVGIcon {
            visible: card.tall
            anchors.horizontalCenter: parent.horizontalCenter
            source: card.kota ? card.kota.iconDir + "github.svg" : ""
            size: Theme.iconSizeLarge * (card.wide ? 2 : 1)
            colorOverride: card.contentColor
            asynchronous: false
        }
        StyledText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: card.kota && card.kota.pluginVersion ? "kotabar " + card.kota.pluginVersion : "kotabar"
            font.pixelSize: card.wide ? Theme.fontSizeLarge : Theme.fontSizeMedium
            font.weight: Font.Medium
            color: card.contentColor
        }
        StyledText {
            visible: card.tall && card.wide
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: I18n.trFor("kotaBar", "Free and open source. A star, a bug report or an idea on GitHub helps.")
            wrapMode: Text.WordWrap
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
        }
        Row {
            visible: card.wide
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Theme.spacingS
            DButton {
                text: I18n.trFor("kotaBar", "Open on GitHub")
                iconName: "open_in_new"
                onClicked: Qt.openUrlExternally(card.kota.repoUrl)
            }
            DButton {
                text: I18n.trFor("kotaBar", "Report a problem")
                iconName: "bug_report"
                variant: "outlined"
                onClicked: Qt.openUrlExternally(card.kota.repoUrl + "/issues")
            }
        }
        Row {
            visible: !card.wide
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Theme.spacingXS
            DActionButton {
                buttonSize: Theme.buttonHeightXS
                iconSize: Theme.iconSizeSmall
                iconName: "open_in_new"
                iconColor: card.accentColor
                tooltipText: I18n.trFor("kotaBar", "Open on GitHub")
                onClicked: Qt.openUrlExternally(card.kota.repoUrl)
            }
            DActionButton {
                buttonSize: Theme.buttonHeightXS
                iconSize: Theme.iconSizeSmall
                iconName: "bug_report"
                iconColor: card.accentColor
                tooltipText: I18n.trFor("kotaBar", "Report a problem")
                onClicked: Qt.openUrlExternally(card.kota.repoUrl + "/issues")
            }
        }
    }
}
