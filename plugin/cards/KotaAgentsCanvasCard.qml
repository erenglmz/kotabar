import QtQuick
import qs.Modules.DDash.Overview

Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    tone: widgetOptions.tone ?? ""
    pad: 0
    clipContent: true

    QtObject {
        id: selection
        property string agentSel: ""
        property string agentHover: ""
    }

    Loader {
        id: canvas
        anchors.fill: parent
        sourceComponent: card.kota?.agentSpaceComponent ?? null
        onLoaded: item.selection = selection
    }
    Binding {
        target: canvas.item
        property: "color"
        value: "transparent"
        when: canvas.item !== null && card.tinted
    }
}
