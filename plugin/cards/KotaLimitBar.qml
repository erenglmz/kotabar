import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Sysmon

// One limit window as a filled pill with its text inside, as Android's battery widget and the "card" gauge
// of Dux's battery screen draw theirs: the name and what is left of the window at the left, the percentage
// at the right. The fill is a middle tone of the level's color, so one ink reads on it and on the track.
Item {
    id: bar

    property string name: ""
    property string detail: ""
    property string percentText: ""
    property real value: 0
    property color fillColor: Theme.primary
    property color textColor: Theme.surfaceText
    // On a tinted card the fill and the text are the same ink: a lighter fill keeps the text readable
    property bool tinted: false
    readonly property real fillStrength: tinted ? Theme.stateLayerDrag * 2 : 0.45     // Dux's battery bars (barFillMix)
    // Two lines (the name over the detail) where the height holds them, else all on one
    readonly property bool twoLines: height >= nameProbe.implicitHeight + detailProbe.implicitHeight + Theme.spacingS * 2
    readonly property real radius: Math.min(height / 2, Theme.cornerRadiusL)
    readonly property real margin: twoLines ? Theme.spacingM : Theme.spacingS + Theme.spacingXXS

    Rectangle {
        anchors.fill: parent
        radius: bar.radius
        color: Theme.withAlpha(bar.fillColor, bar.tinted ? Theme.stateLayerHover : Theme.stateLayerDrag)
    }
    Item {
        width: bar.width * Math.max(0, Math.min(1, bar.value))
        height: bar.height
        clip: true

        MeterBehavior on width {}

        Rectangle {
            width: bar.width
            height: bar.height
            radius: bar.radius
            color: Theme.withAlpha(bar.fillColor, bar.fillStrength)
        }
    }

    Column {
        anchors.left: parent.left
        anchors.leftMargin: bar.margin
        anchors.right: percent.left
        anchors.rightMargin: Theme.spacingS
        anchors.verticalCenter: parent.verticalCenter
        StyledText {
            width: parent.width
            text: bar.name
            font.pixelSize: bar.twoLines ? Theme.fontSizeMedium : Theme.fontSizeSmall
            font.weight: Theme.fontWeightMedium
            color: bar.textColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
        StyledText {
            width: parent.width
            visible: bar.twoLines && text !== ""
            text: bar.detail
            font.pixelSize: Theme.fontSizeSmall
            color: bar.textColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
    }
    // One line: what is left stands before the percentage, each in a column of its own
    StyledText {
        visible: !bar.twoLines
        anchors.right: parent.right
        anchors.rightMargin: bar.margin + percentProbe.implicitWidth + Theme.spacingS
        anchors.verticalCenter: parent.verticalCenter
        text: bar.detail
        font.pixelSize: Theme.fontSizeSmall
        color: bar.textColor
        wrapMode: Text.NoWrap
    }
    StyledText {
        id: percent
        anchors.right: parent.right
        anchors.rightMargin: bar.margin
        anchors.verticalCenter: parent.verticalCenter
        text: bar.percentText
        font.pixelSize: bar.twoLines ? Theme.fontSizeXLarge : Theme.fontSizeSmall
        font.weight: Theme.fontWeightMedium
        color: bar.textColor
        wrapMode: Text.NoWrap
    }
    // The widest a percentage reads
    StyledText {
        id: percentProbe
        visible: false
        text: "%100"
        font: percent.font
    }

    StyledText {
        id: nameProbe
        visible: false
        text: "Ag"
        font.pixelSize: Theme.fontSizeMedium
    }
    StyledText {
        id: detailProbe
        visible: false
        text: "Ag"
        font.pixelSize: Theme.fontSizeSmall
    }
}
