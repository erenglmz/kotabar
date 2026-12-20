import QtQuick
import qs.Common
import qs.Modules.DDash.Overview

Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    readonly property bool ready: !!kota?.ag
    readonly property var running: kota ? kota.runningNodes() : []
    // Recently finished agents are still shown, so the card is idle only when that list is empty too
    readonly property bool idle: ready && running.length === 0 && (kota?.agFresh ?? []).length === 0

    tone: widgetOptions.tone ?? ""
    // The list has its own margins
    pad: 0

    // The list has its own title row; show this header for the empty state.
    Item {
        anchors.fill: parent
        anchors.margins: Theme.spacingM
        visible: card.idle

        KotaCardHead {
            id: head
            anchors.top: parent.top
            width: parent.width
            iconName: "smart_toy"
            title: I18n.trFor("kotaBar", "Agents")
            accentColor: card.accentColor
            contentColor: card.contentColor
        }
    }

    Loader {
        id: body
        anchors.fill: parent
        active: card.kota !== null && !card.idle
        sourceComponent: card.kota ? card.kota.agentCardComponent : null
    }
    KotaEmptyState {
        anchors.fill: parent
        anchors.margins: Theme.spacingM
        anchors.topMargin: head.height + Theme.spacingM + Theme.spacingS
        visible: card.idle
        face: "(-_-) zzz"
        iconName: "smart_toy"
        title: I18n.trFor("kotaBar", "No agents running")
        inkColor: card.mutedColor
        titleColor: card.contentColor
    }
    Binding {
        target: body.item
        property: "headAccent"
        value: card.accentColor
        when: body.item !== null
    }
    Binding {
        target: body.item
        property: "headContent"
        value: card.contentColor
        when: body.item !== null
    }
    Binding {
        target: body.item
        property: "color"
        value: "transparent"
        when: body.item !== null
    }
}
