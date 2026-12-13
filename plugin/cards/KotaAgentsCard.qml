import QtQuick
import qs.Common
import qs.Modules.DDash.Overview

// Agents card: the old agent list (running first, then recently finished; as many as fit), drawn on
// Dux's card surface. Its size steps come later.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    tone: widgetOptions.tone ?? ""
    pad: 0

    Loader {
        id: body
        anchors.fill: parent
        active: card.kota !== null
        sourceComponent: card.kota ? card.kota.agentCardComponent : null
    }
    Binding {
        target: body.item
        property: "color"
        value: "transparent"
        when: body.item !== null
    }
}
