import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash.Overview

// Limit card: one account's limits, the account picked in the card's options (else the default
// account). For now the old ProviderCard drawn on Dux's card surface; its size steps come later.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null
    readonly property var provider: kota ? kota.limitProviderFor(widgetOptions.account ?? "") : null

    tone: widgetOptions.tone ?? ""
    pad: 0

    Loader {
        id: body
        anchors.fill: parent
        active: card.kota !== null && card.provider !== null
        sourceComponent: card.kota ? card.kota.providerCardComponent : null
    }
    Binding {
        target: body.item
        property: "p"
        value: card.provider
        when: body.item !== null && card.provider !== null
    }
    Binding {
        target: body.item
        property: "color"
        value: "transparent"
        when: body.item !== null
    }

    // No account to show: still loading, or no login found
    StyledText {
        anchors.fill: parent
        anchors.margins: Theme.spacingM
        visible: card.provider === null
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.WordWrap
        text: card.kota && card.kota.state ? I18n.trFor("kotaBar", "No Claude or Codex login found") : I18n.trFor("kotaBar", "Loading…")
        font.pixelSize: Theme.fontSizeSmall
        color: card.mutedColor
    }
}
