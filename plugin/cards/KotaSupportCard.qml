import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash

// The Support tab has a fixed page with two links.
Item {
    id: page

    property var kota: null
    readonly property Item focusTarget: projectLink
    readonly property Item previousFocusTarget: issuesLink
    implicitHeight: Math.max(DashMetrics.tabMinHeight, details.implicitHeight + Theme.spacingM * 2)

    Column {
        id: details
        anchors.centerIn: parent
        width: parent.width - Theme.spacingM * 2
        spacing: Theme.spacingM

        StyledText {
            text: page.kota?.pluginVersion ? I18n.trFor("kotaBar", "kotabar %1").arg(page.kota.pluginVersion) : I18n.trFor("kotaBar", "kotabar")
            font.pixelSize: Theme.fontSizeLarge
            font.weight: Theme.fontWeightMedium
            color: Theme.surfaceText
        }
        StyledText {
            width: parent.width
            text: I18n.trFor("kotaBar", "Free and open source. A star, a bug report or an idea on GitHub helps.")
            wrapMode: Text.WordWrap
            font.pixelSize: Theme.fontSizeMedium
            color: Theme.surfaceVariantText
        }
        SupportLink {
            id: projectLink
            label: I18n.trFor("kotaBar", "Open on GitHub")
            url: page.kota?.repoUrl ?? ""
        }
        SupportLink {
            id: issuesLink
            label: I18n.trFor("kotaBar", "Report a problem")
            url: page.kota ? page.kota.repoUrl + "/issues" : ""
        }
    }

    component SupportLink: StyledButton {
        id: link
        required property string label
        required property string url
        implicitWidth: linkText.implicitWidth
        implicitHeight: linkText.implicitHeight
        color: "transparent"
        Accessible.role: Accessible.Link
        Accessible.name: label
        onClicked: Qt.openUrlExternally(url)
        StyledText {
            id: linkText
            text: link.label
            font.pixelSize: Theme.fontSizeMedium
            font.underline: true
            color: Theme.primary
        }
        FocusRing {
            visible: link.visualFocus
        }
    }
}
