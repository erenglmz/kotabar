import QtQuick
import qs.Common
import qs.DCommon.Widgets

// One "nothing to show" look for every kotaBar card and canvas: a small face over a short line,
// in Dux's muted ink (the mood of Dux's media tab, whose own cat is drawn and not reusable).
// The caller passes translated text; this item only lays it out for the room it is given:
//   roomy   face, title and (when there is height) subtitle, centred
//   short   face and title only
//   line    a small icon and the title side by side (a one-row card)
//   tiny    one small icon (a 1×1 card has no room for words; the card's tooltip or head says more)
// With `wrapTitle` a short item gives the title a second line where its height holds one. `cut` says
// the title is not all on screen, so the card's tooltip has to give it.
Item {
    id: root

    property string face: "₍^. .^₎⟆"
    property string iconName: "inbox"
    property string title: ""
    property string subtitle: ""
    property color inkColor: Theme.surfaceVariantText
    property color titleColor: Theme.surfaceText

    // A one-column card's inside is 104 px wide: words do not fit there
    readonly property bool tiny: width < Theme.iconSizeLarge * 4
    readonly property bool line: !tiny && height < Theme.iconSizeLarge * 1.5
    readonly property bool roomy: !tiny && height >= Theme.iconSizeLarge * 4 && width >= Theme.iconSizeLarge * 5
    property bool wrapTitle: false
    readonly property bool twoLineTitle: roomy || (wrapTitle && !tiny && !line
        && height >= faceText.implicitHeight + Theme.spacingXS + titleProbe.implicitHeight * 2)
    readonly property bool cut: tiny || (line ? lineText.truncated : titleText.truncated)

    StyledText {
        id: titleProbe
        visible: false
        text: "Ag"
        font: titleText.font
    }

    Row {
        anchors.centerIn: parent
        visible: root.line
        spacing: Theme.spacingS
        DIcon {
            id: lineIcon
            anchors.verticalCenter: parent.verticalCenter
            name: root.iconName
            size: Theme.iconSizeSmall
            color: root.inkColor
        }
        StyledText {
            id: lineText
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, root.width - lineIcon.width - parent.spacing)
            text: root.title
            font.pixelSize: Theme.fontSizeSmall
            font.weight: Theme.fontWeightMedium
            color: root.titleColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
    }

    Column {
        anchors.centerIn: parent
        visible: !root.line
        width: parent.width
        spacing: Theme.spacingXS

        DIcon {
            anchors.horizontalCenter: parent.horizontalCenter
            visible: root.tiny
            name: root.iconName
            size: Theme.iconSizeMedium
            color: root.inkColor
        }
        StyledText {
            id: faceText
            width: parent.width
            visible: !root.tiny
            text: root.face
            font.pixelSize: root.roomy ? Theme.fontSizeXXLarge : Theme.fontSizeLarge
            color: root.inkColor
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
        StyledText {
            id: titleText
            width: parent.width
            visible: !root.tiny && root.title !== ""
            text: root.title
            font.pixelSize: root.roomy ? Theme.fontSizeMedium : Theme.fontSizeSmall
            font.weight: Theme.fontWeightMedium
            color: root.titleColor
            horizontalAlignment: Text.AlignHCenter
            wrapMode: root.twoLineTitle ? Text.WordWrap : Text.NoWrap
            maximumLineCount: root.twoLineTitle ? 2 : 1
            elide: Text.ElideRight
        }
        StyledText {
            width: parent.width
            visible: root.roomy && root.subtitle !== ""
            text: root.subtitle
            font.pixelSize: Theme.fontSizeSmall
            color: root.inkColor
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            maximumLineCount: 2
            elide: Text.ElideRight
        }
    }
}
