import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash.Overview

// Usage card: the old Claude Code usage grid (one billing period per page), drawn on Dux's card
// surface. Its squares fit the card; its size steps come later.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null
    readonly property bool hasGrid: !!kota && kota.claudeGrid !== null

    tone: widgetOptions.tone ?? ""
    pad: 0

    Loader {
        id: body
        anchors.fill: parent
        active: card.hasGrid
        sourceComponent: card.kota ? card.kota.usageCardComponent : null
    }
    Binding {
        target: body.item
        property: "color"
        value: "transparent"
        when: body.item !== null
    }
    // The squares shrink to the card's height and may grow up to twice their usual size
    Binding {
        target: body.item
        property: "cellMax"
        value: Theme.iconSizeLarge * 2
        when: body.item !== null
    }
    Binding {
        target: body.item
        property: "maxGridHeight"
        value: body.height - Theme.spacingM * 2
        when: body.item !== null
    }

    StyledText {
        anchors.fill: parent
        anchors.margins: Theme.spacingM
        visible: !card.hasGrid
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.WordWrap
        text: I18n.trFor("kotaBar", "No Claude Code usage found yet")
        font.pixelSize: Theme.fontSizeSmall
        color: card.mutedColor
    }
}
