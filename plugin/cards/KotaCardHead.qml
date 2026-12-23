import QtQuick
import qs.Common
import qs.DCommon.Widgets

// The title row the cards share, drawn as Dux's overview cards draw theirs (WellbeingOverviewCard):
// a medium icon in the accent color, then the title in the medium size and weight. Where the card is too
// narrow for both elements, the card can give the title the full width (showIcon: false).
// The height and baseline depend only on the theme's icon and title font metrics.
// An optional detail ends the same row at the card's right edge, so side-by-side cards read alike; the
// title keeps its full width first. The row's width comes from the card.
Row {
    id: head

    property string iconName: ""
    property string iconSource: ""
    property string title: ""
    property string detail: ""
    property color detailColor: Theme.surfaceVariantText
    property bool showTitle: true
    property bool showIcon: true
    property color accentColor: Theme.primary
    property color contentColor: Theme.surfaceText
    readonly property real textWidth: Math.max(0, width - (showIcon ? Theme.iconSizeMedium + spacing : 0))

    spacing: Theme.spacingS
    height: Math.max(Theme.iconSizeMedium, Math.ceil(titleFont.height))

    FontMetrics {
        id: titleFont
        font: titleLabel.font
    }
    TextMetrics {
        id: titleMetrics
        font: titleLabel.font
        text: head.title
    }
    DIcon {
        visible: head.showIcon && head.iconSource === ""
        anchors.verticalCenter: parent.verticalCenter
        name: head.iconName
        size: Theme.iconSizeMedium
        color: head.accentColor
    }
    DSVGIcon {
        visible: head.showIcon && head.iconSource !== ""
        anchors.verticalCenter: parent.verticalCenter
        source: head.iconSource
        size: Theme.iconSizeMedium
        colorOverride: head.accentColor
        asynchronous: false
    }
    StyledText {
        id: titleLabel
        visible: head.showTitle
        y: (head.height - titleFont.height) / 2 + titleFont.ascent - baselineOffset
        width: detailLabel.visible ? Math.min(Math.ceil(titleMetrics.advanceWidth), Math.max(0, head.textWidth - head.spacing)) : head.textWidth
        text: head.title
        font.pixelSize: Theme.fontSizeMedium
        font.weight: Theme.fontWeightMedium
        color: head.contentColor
        wrapMode: Text.NoWrap
        elide: Text.ElideRight
    }
    StyledText {
        id: detailLabel
        visible: head.showTitle && head.detail !== ""
        anchors.baseline: titleLabel.baseline
        width: Math.max(0, head.textWidth - titleLabel.width - head.spacing)
        horizontalAlignment: Text.AlignRight
        text: head.detail
        font.pixelSize: Theme.fontSizeSmall
        color: head.detailColor
        wrapMode: Text.NoWrap
        elide: Text.ElideRight
    }
}
