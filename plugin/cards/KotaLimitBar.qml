import QtQuick
import qs.Common
import qs.DCommon.Widgets

// One limit window as a line of text over Dux's thin progress bar: the name at the left, the percentage at
// the right and, where the height holds it, what is left of the window below. A mark on the bar shows how much of the
// window has passed: use short of the mark is slower than the clock, use past it is faster.
Item {
    id: bar

    property string name: ""
    property string detail: ""
    property string percentText: ""
    property real value: 0
    // The share of the window that has passed (0…1), a mark across the bar; negative: not known
    property real passed: -1
    // Where the window is heading (0…1), a paler stretch past the value; 0: not shown
    property real projected: 0
    property color fillColor: Theme.primary
    property color textColor: Theme.surfaceText
    property color detailColor: Theme.surfaceVariantText
    // On a tinted card the track is drawn in the card's own ink: a fainter one keeps the bar readable
    property bool tinted: false

    readonly property real tightHeight: detailProbe.implicitHeight + Theme.spacingXS + meter.thickness
    readonly property bool roomy: height >= nameProbe.implicitHeight + detailProbe.implicitHeight + Theme.spacingS * 3

    Column {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: bar.roomy ? Theme.spacingXS + Theme.spacingXXS : Theme.spacingXS

        Row {
            width: parent.width
            height: percent.implicitHeight
            spacing: Theme.spacingS

            Item {
                width: parent.width - percent.width - parent.spacing - (inlineDetail.visible ? inlineDetail.width + parent.spacing : 0)
                height: parent.height
                StyledText {
                    width: parent.width
                    anchors.bottom: parent.bottom
                    text: bar.name
                    font.pixelSize: bar.roomy ? Theme.fontSizeMedium : Theme.fontSizeSmall
                    font.weight: Theme.fontWeightMedium
                    color: bar.textColor
                    wrapMode: Text.NoWrap
                    elide: Text.ElideRight
                }
            }
            StyledText {
                id: inlineDetail
                visible: !bar.roomy && text !== ""
                anchors.verticalCenter: parent.verticalCenter
                text: bar.detail
                font.pixelSize: Theme.fontSizeSmall
                color: bar.detailColor
                wrapMode: Text.NoWrap
            }
            StyledText {
                id: percent
                // As wide as the widest percentage where a detail stands before it: the details line up
                width: bar.roomy ? implicitWidth : Math.max(implicitWidth, percentProbe.implicitWidth)
                horizontalAlignment: Text.AlignRight
                text: bar.percentText
                font.pixelSize: bar.roomy ? Theme.fontSizeLarge : Theme.fontSizeSmall
                font.weight: Theme.fontWeightMedium
                color: bar.textColor
                wrapMode: Text.NoWrap
            }
        }

        DLinearProgress {
            id: meter
            width: parent.width
            thickness: Theme.spacingXS + Theme.spacingXXS
            value: bar.value
            color: bar.fillColor
            trackColor: Theme.withAlpha(bar.fillColor, bar.tinted ? Theme.stateLayerHover : Theme.stateLayerDrag)
            showStopIndicator: false

            Rectangle {
                readonly property real from: meter.shownValue * meter.width + meter.gapSize
                visible: bar.projected > bar.value && width > height
                x: from
                width: Math.min(1, bar.projected) * meter.width - from
                height: meter.thickness
                radius: Theme.fullRadius(width, height)
                color: Theme.withAlpha(bar.fillColor, 0.4)
            }
            Rectangle {
                visible: bar.passed >= 0
                x: Math.round(Math.max(0, Math.min(1, bar.passed)) * (meter.width - width))
                anchors.verticalCenter: parent.verticalCenter
                width: Theme.spacingXXS
                height: meter.thickness + Theme.spacingXS * 2
                radius: width / 2
                color: bar.textColor
            }
        }

        StyledText {
            width: parent.width
            visible: bar.roomy && text !== ""
            text: bar.detail
            font.pixelSize: Theme.fontSizeSmall
            color: bar.detailColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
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
        font.pixelSize: Theme.fontSizeLarge
    }
    StyledText {
        id: detailProbe
        visible: false
        text: "Ag"
        font.pixelSize: Theme.fontSizeSmall
    }
}
