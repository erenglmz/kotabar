import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash

// The Support tab has a fixed page: the project's logo, version and two links, on one card.
Item {
    id: page

    property var kota: null
    readonly property Item focusTarget: projectButton
    readonly property Item previousFocusTarget: issuesButton
    implicitHeight: Math.max(DashMetrics.tabMinHeight, card.height + DashMetrics.contentPadding * 2)

    StyledRect {
        id: card

        anchors.centerIn: parent
        width: Math.min(parent.width - DashMetrics.contentPadding * 2, Math.max(buttons.implicitRowWidth, DashMetrics.preferredColumnWidth * 3) + Theme.spacingL * 2)
        height: details.implicitHeight + Theme.spacingL * 2
        radius: Theme.cornerRadius
        color: Theme.chipSurface

        Column {
            id: details

            anchors.centerIn: parent
            width: parent.width - Theme.spacingL * 2
            spacing: Theme.spacingM

            DSVGIcon {
                anchors.horizontalCenter: parent.horizontalCenter
                source: page.kota ? page.kota.iconDir + "github.svg" : ""
                size: Theme.iconSizeLarge * 2
                colorOverride: Theme.surfaceText
                asynchronous: false
            }
            StyledText {
                anchors.horizontalCenter: parent.horizontalCenter
                text: page.kota?.pluginVersion ? I18n.trFor("kotaBar", "kotabar %1").arg(page.kota.pluginVersion) : I18n.trFor("kotaBar", "kotabar")
                font.pixelSize: Theme.fontSizeLarge
                font.weight: Theme.fontWeightMedium
                color: Theme.surfaceText
            }
            StyledText {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: I18n.trFor("kotaBar", "Free and open source. A star, a bug report or an idea on GitHub helps.")
                wrapMode: Text.WordWrap
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.surfaceVariantText
            }
            Flow {
                id: buttons

                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, implicitRowWidth)
                spacing: Theme.spacingS
                // Side by side when they fit, stacked on a narrow panel.
                readonly property real implicitRowWidth: projectButton.implicitWidth + issuesButton.implicitWidth + spacing

                DButton {
                    id: projectButton
                    text: I18n.trFor("kotaBar", "Open on GitHub")
                    iconName: "open_in_new"
                    enabled: !!page.kota?.repoUrl
                    onClicked: Qt.openUrlExternally(page.kota.repoUrl)
                }
                DButton {
                    id: issuesButton
                    text: I18n.trFor("kotaBar", "Report a problem")
                    iconName: "bug_report"
                    variant: "outlined"
                    enabled: !!page.kota?.repoUrl
                    onClicked: Qt.openUrlExternally(page.kota.repoUrl + "/issues")
                }
            }
        }
    }
}
