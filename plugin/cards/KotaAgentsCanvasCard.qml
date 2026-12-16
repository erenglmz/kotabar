import QtQuick
import qs.Common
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
    KotaEmptyState {
        anchors.fill: parent
        anchors.margins: Theme.spacingM
        visible: !!card.kota && (card.kota.agentLayout?.nodes?.length ?? 0) === 0
        face: "(-_-) zzz"
        iconName: "smart_toy"
        title: !card.kota?.ag ? I18n.trFor("kotaBar", "Loading…") : I18n.trFor("kotaBar", "No agents running")
        subtitle: I18n.trFor("kotaBar", "Running Claude and Codex agents show up here.")
    }
    Binding {
        target: canvas.item
        property: "color"
        value: "transparent"
        when: canvas.item !== null && card.tinted
    }
}
