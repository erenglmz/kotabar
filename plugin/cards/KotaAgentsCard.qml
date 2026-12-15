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
    readonly property string summary: {
        if (!ready)
            return "—";
        // Nothing running: the card stays empty rather than saying so
        if (!running.length)
            return "";
        if (!leads.length)
            return (running.length === 1 ? I18n.trFor("kotaBar", "%1 agent") : I18n.trFor("kotaBar", "%1 agents")).arg(running.length);
        const workers = running.length - leads.length;
        if (leads.length > 2)
            return I18n.trFor("kotaBar", "%1 sessions + %2").arg(leads.length).arg(workers);
        const models = leads.map(lead => lead.model_label || kota.shortModel(lead));
        const label = models.length === 2 ? I18n.trFor("kotaBar", "%1 + %2").arg(models[0]).arg(models[1]) : models[0];
        return workers > 0 ? I18n.trFor("kotaBar", "%1 + %2").arg(label).arg(workers) : label;
    }

    tone: widgetOptions.tone ?? ""
    pad: 0

    Column {
        anchors.centerIn: parent
        width: Math.max(0, parent.width - Theme.spacingM * 2)
        // One column wide: the list's rows do not fit, so the count stays and a tall card adds the summary.
        visible: !card.wide
        spacing: Theme.spacingXS

        StyledText {
            width: parent.width
            text: !card.ready ? "—" : card.running.length <= 1 ? String(card.running.length) : card.kota.agentCountText(card.running)
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: DashMetrics.tileValueSizeCompact
            font.weight: Theme.fontWeightMedium
            color: card.running.length ? card.contentColor : card.mutedColor
        }
        StyledText {
            width: parent.width
            // Counts the running agents above it: "1 agent", "0 agents", "1+4 agents"
            text: card.ready && card.running.length === 1 ? I18n.trFor("kotaBar", "agent") : I18n.trFor("kotaBar", "agents")
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
        }
        StyledText {
            width: parent.width
            visible: card.tall && card.ready && card.running.length > 0
            text: card.summary
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            maximumLineCount: 3
            elide: Text.ElideRight
            font.pixelSize: Theme.fontSizeSmall
            color: card.contentColor
        }
    }

    Row {
        id: summaryRow
        anchors.centerIn: parent
        width: Math.min(implicitWidth, Math.max(0, parent.width - Theme.spacingM * 2))
        visible: card.wide && !card.tall && card.summary !== ""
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
        active: card.tall && card.wide && card.kota !== null
        sourceComponent: card.kota ? card.kota.agentCardComponent : null
    }
    Binding {
        target: body.item
        property: "color"
        value: "transparent"
        when: body.item !== null
    }
}
