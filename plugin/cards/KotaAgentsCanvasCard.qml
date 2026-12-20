import QtQuick
import qs.Common
import qs.Modules.DDash.Overview

Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null
    property var tabTypes: []
    // With the agents list on the same tab the list says there are none; the empty space stays quiet
    readonly property bool listBeside: tabTypes.indexOf("agents") >= 0

    tone: widgetOptions.tone ?? ""
    pad: 0
    clipContent: true

    KotaCardHead {
        id: head
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Theme.spacingM
        iconName: "account_tree"
        title: I18n.trFor("kotaBar", "Agent canvas")
        accentColor: card.accentColor
        contentColor: card.contentColor
    }

    Loader {
        id: canvas
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: parent.bottom
        sourceComponent: card.kota?.agentSpaceComponent ?? null
    }
    KotaEmptyState {
        anchors.fill: canvas
        anchors.margins: Theme.spacingM
        visible: !!card.kota && (card.kota.agentLayout?.nodes?.length ?? 0) === 0 && !card.listBeside
        face: "(-_-) zzz"
        iconName: "smart_toy"
        title: !card.kota?.ag ? I18n.trFor("kotaBar", "Loading…") : I18n.trFor("kotaBar", "No agents running")
    }
    Binding {
        target: canvas.item
        property: "color"
        value: "transparent"
        when: canvas.item !== null && card.tinted
    }
}
