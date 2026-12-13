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
    readonly property var running: kota ? kota.runningNodes() : []
    readonly property var leads: kota ? kota.agentLeads(running) : []
    readonly property var logoNode: leads[0] ?? running[0] ?? null
    readonly property string summary: {
        if (!running.length)
            return I18n.trFor("kotaBar", "No agents running");
        if (!leads.length)
            return I18n.trFor("kotaBar", "%1 agent").arg(running.length);
        const lead = leads[0];
        const model = lead.model_label || kota.shortModel(lead);
        const workers = running.length - leads.length;
        return workers > 0 ? I18n.trFor("kotaBar", "%1 + %2").arg(model).arg(workers) : model;
    }

    tone: widgetOptions.tone ?? ""
    pad: 0

    Column {
        anchors.centerIn: parent
        width: Math.max(0, parent.width - Theme.spacingM * 2)
        visible: !card.wide && !card.tall
        spacing: Theme.spacingXS

        StyledText {
            width: parent.width
            text: card.running.length <= 1 ? String(card.running.length) : card.kota.agentCountText(card.running)
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: DashMetrics.tileValueSizeCompact
            font.weight: Theme.fontWeightMedium
            color: card.running.length ? card.contentColor : card.mutedColor
        }
        StyledText {
            width: parent.width
            text: I18n.trFor("kotaBar", "agent")
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
        }
    }

    Row {
        id: summaryRow
        anchors.centerIn: parent
        width: Math.min(implicitWidth, Math.max(0, parent.width - Theme.spacingM * 2))
        visible: card.wide && !card.tall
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
            elide: Text.ElideRight
        }
    }

    Loader {
        id: body
        anchors.fill: parent
        active: card.tall && card.kota !== null
        sourceComponent: card.kota ? card.kota.agentCardComponent : null
    }
    Binding {
        target: body.item
        property: "color"
        value: "transparent"
        when: body.item !== null
    }
}
