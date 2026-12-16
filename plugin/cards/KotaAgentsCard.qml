import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview

Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    readonly property bool wide: width >= DashMetrics.gridRowUnit * 2
    readonly property bool tall: height >= DashMetrics.gridRowUnit * 2
    readonly property bool ready: !!kota?.ag
    readonly property var running: kota ? kota.runningNodes() : []
    readonly property var leads: kota ? kota.agentLeads(running) : []
    readonly property var logoNode: leads[0] ?? running[0] ?? null
    readonly property string summary: !ready ? "—" : kota.agentSummary(running)
    // Nothing running: from two columns up the card says so (a one-column card keeps its "0 agents" count)
    // Recently finished agents are still shown, so the card is idle only when that list is empty too
    readonly property bool idle: ready && running.length === 0 && (kota?.agFresh ?? []).length === 0

    tone: widgetOptions.tone ?? ""
    // The list that fills a large card has its own margins
    pad: 0

    // The icon and, where there is room, the title (the large card's list has its own title row)
    Item {
        id: plain
        anchors.fill: parent
        anchors.margins: Theme.spacingM
        visible: (!card.wide || !card.tall) && !(card.wide && card.idle)

        KotaCardHead {
            id: head
            width: parent.width
            iconName: "smart_toy"
            title: I18n.trFor("kotaBar", "Agents")
            showTitle: card.wide
            accentColor: card.accentColor
            contentColor: card.contentColor
        }

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            // One column wide: the list's rows do not fit, so the count stays and a tall card adds the summary.
            visible: !card.wide
            spacing: Theme.spacingXXS

            StyledText {
                width: parent.width
                text: !card.ready ? "—" : card.running.length <= 1 ? String(card.running.length) : card.kota.agentCountText(card.running)
                font.pixelSize: DashMetrics.tileValueSizeCompact
                font.weight: Theme.fontWeightMedium
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Theme.fontSizeSmall
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
                color: card.running.length ? card.contentColor : card.mutedColor
            }
            StyledText {
                width: parent.width
                // Counts the running agents above it: "1 agent", "0 agents", "1+4 agents"
                text: card.ready && card.running.length === 1 ? I18n.trFor("kotaBar", "agent") : I18n.trFor("kotaBar", "agents")
                font.pixelSize: Theme.fontSizeSmall
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
                color: card.mutedColor
            }
            StyledText {
                width: parent.width
                visible: card.tall && card.ready && card.running.length > 0
                text: card.summary
                wrapMode: Text.WordWrap
                maximumLineCount: 3
                elide: Text.ElideRight
                font.pixelSize: Theme.fontSizeSmall
                color: card.contentColor
            }
        }
    }

    Row {
        id: summaryRow
        anchors.left: parent.left
        anchors.leftMargin: Theme.spacingM
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Theme.spacingM
        width: Math.min(implicitWidth, Math.max(0, parent.width - Theme.spacingM * 2))
        visible: card.wide && !card.tall && !card.idle && card.summary !== ""
        spacing: Theme.spacingS

        Loader {
            id: providerLogo
            anchors.verticalCenter: parent.verticalCenter
            active: summaryRow.visible && card.logoNode !== null
            sourceComponent: card.kota?.logoComponent ?? null
            width: active ? Theme.iconSizeSmall : 0
            height: width
            visible: active
        }
        Binding {
            target: providerLogo.item
            property: "which"
            value: card.logoNode?.kind === "codex" ? "codex" : "claude"
            when: providerLogo.item !== null
        }
        Binding {
            target: providerLogo.item
            property: "tint"
            value: card.logoNode ? card.kota.agentTint(card.logoNode) : null
            when: providerLogo.item !== null
        }
        StyledText {
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, Math.max(0, card.width - Theme.spacingM * 2
                            - (providerLogo.visible ? providerLogo.width + summaryRow.spacing : 0)))
            text: card.summary
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
            color: card.running.length ? card.contentColor : card.mutedColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
    }

    Loader {
        id: body
        anchors.fill: parent
        active: card.tall && card.wide && card.kota !== null && !card.idle
        sourceComponent: card.kota ? card.kota.agentCardComponent : null
    }
    KotaEmptyState {
        anchors.fill: parent
        anchors.margins: Theme.spacingM
        visible: card.wide && card.idle
        face: "(-_-) zzz"
        iconName: "smart_toy"
        title: I18n.trFor("kotaBar", "No agents running")
        subtitle: I18n.trFor("kotaBar", "Running Claude and Codex agents show up here.")
        inkColor: card.mutedColor
        titleColor: card.contentColor
    }
    Binding {
        target: body.item
        property: "color"
        value: "transparent"
        when: body.item !== null
    }
}
