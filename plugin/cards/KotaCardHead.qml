import QtQuick
import qs.Common
import qs.DCommon.Widgets

// The title row the cards share, drawn as Dux's overview cards draw theirs (WellbeingOverviewCard):
// a medium icon in the accent color, then the title in the medium size and weight. Where the card is too
// narrow for both elements, the card can give the title the full width (showIcon: false).
// An optional detail follows the title on the same row. The row's width comes from the card.
Row {
    id: head

    property string iconName: ""
    property string title: ""
    property string detail: ""
    property bool showTitle: true
    property bool showIcon: true
    property color accentColor: Theme.primary
    property color contentColor: Theme.surfaceText
    readonly property real textWidth: Math.max(0, width - (showIcon ? glyph.width + spacing : 0))

    spacing: Theme.spacingS

    TextMetrics {
        id: titleMetrics
        font: titleLabel.font
        text: head.title
    }
    DIcon {
        id: glyph
        visible: head.showIcon
        anchors.verticalCenter: parent.verticalCenter
        name: head.iconName
        size: Theme.iconSizeMedium
        color: head.accentColor
    }
    StyledText {
        id: titleLabel
        visible: head.showTitle
        anchors.verticalCenter: parent.verticalCenter
        width: detailLabel.visible ? Math.min(Math.ceil(titleMetrics.advanceWidth), Math.max(0, head.textWidth - head.spacing)) : head.textWidth
        text: head.title
        font.pixelSize: Theme.fontSizeMedium
        font.weight: Theme.fontWeightMedium
        color: head.contentColor
        wrapMode: Text.NoWrap
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: Theme.fontSizeSmall
        elide: head.showIcon ? Text.ElideRight : Text.ElideNone
    }
    StyledText {
        id: detailLabel
        visible: head.showTitle && head.detail !== ""
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(0, head.textWidth - titleLabel.width - head.spacing)
        text: "· " + head.detail
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
        wrapMode: Text.NoWrap
        elide: Text.ElideRight
    }
}
