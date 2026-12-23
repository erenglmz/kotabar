import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash.Overview
import "../KotaCards.js" as KotaCards
import "../KotaForecast.js" as Forecast

// Will the limit last until it resets? The answer for one account at the speed it is being used now
// (KotaForecast.js), always an estimate ("~"):
//   2×1   the answer for the window to worry about first
//   2×2   every main window: what is used, where it is heading, and its own answer
// The tooltip says each window's answer in a full sentence.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    readonly property bool tall: (widgetOptions.h ?? 1) >= 2
    readonly property var provider: kota ? kota.limitProviderFor(widgetOptions.account ?? "") : null
    readonly property real nowS: (kota?.now ?? Date.now()) / 1000
    readonly property var windows: (provider?.windows ?? []).filter(w => w && (w.id === "session" || w.id === "weekly"))
    readonly property var forecasts: windows.map(w => {
        const log = kota.limitHistory?.[kota.accountId(provider)]?.[w.id] ?? [];
        const points = KotaCards.currentWindowPoints(log, Date.parse(w.resets_at) / 1000, nowS, w.window_seconds);
        return Object.assign({"win": w}, Forecast.forecast(w, provider, points, nowS));
    })
    readonly property var first: Forecast.worst(forecasts)
    readonly property bool loading: !kota || !kota.state || (provider !== null && kota.limitHistory === null && !kota.limitHistoryFailed)
    Accessible.name: head.title + " " + answer(first)

    function clock(seconds) {
        return kota.clockText(new Date(seconds * 1000).toISOString());
    }
    function answer(f) {
        switch (f?.state) {
        case "full":
            return I18n.trFor("kotaBar", "Full");
        case "runsOut":
            return I18n.trFor("kotaBar", "Full around ~%1").arg(clock(f.at));
        case "close":
            return I18n.trFor("kotaBar", "Close call");
        case "lasts":
            return I18n.trFor("kotaBar", "It lasts");
        }
        return I18n.trFor("kotaBar", "Not clear yet");
    }
    function answerColor(f, normal) {
        return f?.state === "full" ? Theme.error : f?.state === "runsOut" || f?.state === "close" ? Theme.warning : f?.state === "lasts" ? normal : mutedColor;
    }
    function heading(f) {
        return "~" + kota.pctText(Forecast.rounded(f.percent, f.win.percent));
    }
    // What the answer rests on: when the window resets, what it is heading for, or why there is none
    function note(f) {
        switch (f.state) {
        case "full":
            return I18n.trFor("kotaBar", "resets in %1").arg(kota.untilText(f.win.resets_at));
        case "runsOut":
            return I18n.trFor("kotaBar", "resets at %1").arg(kota.clockText(f.win.resets_at));
        case "close":
        case "lasts":
            return I18n.trFor("kotaBar", "%1 at reset").arg(heading(f));
        }
        if (f.win.offline || kota.windowStale(f.win, provider))
            return I18n.trFor("kotaBar", "No fresh reading");
        return f.early ? I18n.trFor("kotaBar", "the week has just begun") : I18n.trFor("kotaBar", "Too few measurements");
    }
    // The line under the one answer, with the window it is about
    function reason(f) {
        if (!f)
            return "";
        const name = kota.windowLabel(f.win);
        if (f.state === "close")
            return I18n.trFor("kotaBar", "At this speed the %1 limit may fill up").arg(name.toLowerCase());
        return f.state === "unknown" && !f.early ? note(f) : name + " · " + note(f);
    }
    readonly property string tip: forecasts.length === 0 || loading ? "" : forecasts.map(f =>
        kota.windowLabel(f.win) + ": " + answer(f) + " · " + note(f)
    ).concat([I18n.trFor("kotaBar", "An estimate from the current speed")]).join("\n")

    // The history is read while the card is on screen
    function syncHistory() {
        if (kota && widgetId !== "")
            kota.wantHistory(card, live);
    }
    onKotaChanged: syncHistory()
    onLiveChanged: syncHistory()
    onWidgetIdChanged: syncHistory()
    Component.onDestruction: {
        if (kota && widgetId !== "")
            kota.wantHistory(card, false);
    }

    tone: widgetOptions.tone ?? ""
    pad: Theme.spacingM
    clipContent: true

    KotaCardHead {
        id: head
        anchors.top: parent.top
        width: parent.width
        iconName: "speed"
        iconSource: card.kota && card.provider ? card.kota.logoFor(card.provider.id) : ""
        title: I18n.trFor("kotaBar", "Will it last?")
        detail: card.provider && card.kota.multiAccount(card.provider.id) ? card.kota.cardAccountName(card.provider) : ""
        accentColor: (card.kota ? card.kota.provTint(card.provider) : null) || card.accentColor
        contentColor: card.contentColor
        detailColor: card.mutedColor
    }

    // ---------- 2×1: one answer ----------
    Column {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: !card.tall && card.first !== null && !card.loading

        StyledText {
            width: parent.width
            text: card.visible && card.first ? card.answer(card.first) : ""
            font.pixelSize: Theme.fontSizeXLarge
            font.weight: Theme.fontWeightMedium
            color: card.answerColor(card.first, card.accentColor)
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
        StyledText {
            width: parent.width
            text: card.first ? card.reason(card.first) : ""
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
    }

    // ---------- 2×2: every main window ----------
    Column {
        id: rows
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: parent.bottom
        visible: card.tall && card.first !== null && !card.loading
        spacing: Theme.spacingS

        Repeater {
            model: rows.visible ? card.forecasts.length : 0
            KotaLimitBar {
                required property int index
                readonly property var item: card.forecasts[index] ?? null
                readonly property bool heads: item?.state === "lasts" || item?.state === "close"
                width: rows.width
                height: (rows.height - rows.spacing * (card.forecasts.length - 1)) / card.forecasts.length
                name: item ? card.kota.windowLabel(item.win) : ""
                detail: card.answer(item)
                percentText: heads ? card.heading(item) : typeof item?.win.percent === "number" ? card.kota.pctText(item.win.percent) : "—"
                value: (item?.win.percent ?? 0) / 100
                projected: item && item.state !== "unknown" ? item.percent / 100 : 0
                fillColor: card.answerColor(item, card.accentColor)
                textColor: card.contentColor
                detailColor: item?.state === "lasts" || item?.state === "unknown" ? card.mutedColor : card.answerColor(item, card.accentColor)
                tinted: card.tinted
            }
        }
    }

    KotaEmptyState {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: head.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: parent.bottom
        visible: card.loading || card.first === null
        face: "(._.)"
        iconName: "hourglass_empty"
        title: card.loading ? I18n.trFor("kotaBar", "Loading…") : I18n.trFor("kotaBar", "No measurements yet")
        inkColor: card.mutedColor
        titleColor: card.contentColor
    }

    MouseArea {
        id: hover
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
    }
    DTooltipHost {
        target: card
        hoverArea: hover
        multiline: true
        text: card.kota?.wrapTip(card.tip) ?? card.tip
    }
}
