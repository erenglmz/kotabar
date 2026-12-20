import QtQuick
import qs.Common
import qs.DCommon.Widgets

// The title row the cards share, drawn as Dux's overview cards draw theirs (WellbeingOverviewCard):
// a medium icon in the accent color, then the title in the medium size and weight. Where the card is too
// narrow for both elements, the card can give the title the full width (showIcon: false).
// The row's width comes from the card.
Row {
    id: head

    property string iconName: ""
    property string title: ""
    property bool showTitle: true
    property bool showIcon: true
    property color accentColor: Theme.primary
    property color contentColor: Theme.surfaceText

    spacing: Theme.spacingS

    DIcon {
        id: glyph
        visible: head.showIcon
        anchors.verticalCenter: parent.verticalCenter
        name: head.iconName
        size: Theme.iconSizeMedium
        color: head.accentColor
    }
    StyledText {
        visible: head.showTitle
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(0, head.width - (head.showIcon ? glyph.width + head.spacing : 0))
        text: head.title
        font.pixelSize: Theme.fontSizeMedium
        font.weight: Theme.fontWeightMedium
        color: head.contentColor
        wrapMode: Text.NoWrap
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: Theme.fontSizeSmall
        elide: head.showIcon ? Text.ElideRight : Text.ElideNone
    }
}
