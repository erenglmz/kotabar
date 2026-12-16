import QtQuick
import qs.Common
import qs.DCommon.Widgets

// The title row the cards share, drawn as Dux's overview cards draw theirs (WellbeingOverviewCard):
// a medium icon in the accent color, then the title in the medium size and weight. Where the card is too
// narrow for a title the icon stays alone and the card says what it shows elsewhere (showTitle: false).
// The row's width comes from the card.
Row {
    id: head

    property string iconName: ""
    property string title: ""
    property bool showTitle: true
    property color accentColor: Theme.primary
    property color contentColor: Theme.surfaceText

    spacing: Theme.spacingS

    DIcon {
        id: glyph
        anchors.verticalCenter: parent.verticalCenter
        name: head.iconName
        size: Theme.iconSizeMedium
        color: head.accentColor
    }
    StyledText {
        visible: head.showTitle
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(0, head.width - glyph.width - head.spacing)
        text: head.title
        font.pixelSize: Theme.fontSizeMedium
        font.weight: Theme.fontWeightMedium
        color: head.contentColor
        wrapMode: Text.NoWrap
        elide: Text.ElideRight
    }
}
