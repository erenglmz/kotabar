import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview

// The live countdown uses the measured reset time. A second row adds the account,
// reset time and elapsed share. The tooltip carries the source and measurement age.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null
    readonly property var provider: kota ? kota.limitProviderFor(widgetOptions.account ?? "") : null
    readonly property string windowId: widgetOptions.window === "weekly" ? "weekly" : "session"
    readonly property var win: kota ? kota.windowOf(provider, windowId) : null

    readonly property bool tall: (widgetOptions.h ?? 1) === 2
    readonly property bool stale: !!win && (win.stale === undefined ? !!(provider && provider.stale) : !!win.stale)
    readonly property real resetAt: win && win.resets_at ? Date.parse(win.resets_at) : NaN
    property real nowMs: Date.now()
    // Passed by the clock as well: the helper marks it on its next turn, the countdown should not wait at zero.
    readonly property bool passed: !!win && (!!win.reset_passed || (Number.isFinite(resetAt) && resetAt <= nowMs))
    Timer {
        interval: 1000
        running: card.live && Number.isFinite(card.resetAt)
        triggeredOnStart: true
        repeat: true
        onTriggered: card.nowMs = Date.now()
    }
    // The share of the window already gone, or -1 (no bar) when its length or reset time is unknown,
    // and when no window is running: the reset has passed or the window has not started
    readonly property real elapsed: {
        if (!win || !win.window_seconds || isNaN(resetAt) || passed || win.not_started)
            return -1;
        const start = resetAt - win.window_seconds * 1000;
        return Math.max(0, Math.min(1, (nowMs - start) / (win.window_seconds * 1000)));
    }
    readonly property string windowName: windowId === "weekly" ? I18n.trFor("kotaBar", "Weekly") : I18n.trFor("kotaBar", "5-hour")
    readonly property string accountName: kota ? kota.cardAccountName(provider) : ""
    readonly property bool accountMissing: !!kota?.state && !provider && (widgetOptions.account ?? "") !== ""
    readonly property string leftText: {
        if (!kota || !kota.state)
            return I18n.trFor("kotaBar", "Loading…");
        if (accountMissing)
            return I18n.trFor("kotaBar", "Account not found");
        if (!provider)
            return I18n.trFor("kotaBar", "No login");
        if (!win)
            return "—";
        if (passed)
            return I18n.trFor("kotaBar", "Reset");
        if (win.not_started)
            return I18n.trFor("kotaBar", "Not started");
        if (!Number.isFinite(resetAt))
            return "—";
        const seconds = Math.max(0, Math.ceil((resetAt - nowMs) / 1000));
        const two = value => String(value).padStart(2, "0");
        const clock = s => two(Math.floor(s / 3600)) + ":" + two(Math.floor(s / 60) % 60) + ":" + two(s % 60);
        // Past a day the hours read as days and hours
        if (seconds <= 86400)
            return clock(seconds);
        return I18n.trFor("kotaBar", "%1 d %2").arg(Math.floor(seconds / 86400)).arg(clock(seconds % 86400));
    }
    readonly property string subText: {
        if (provider && !win)
            return provider.error ? kota.shortErrorText(provider)
                : windowId === "weekly" ? I18n.trFor("kotaBar", "No weekly window") : I18n.trFor("kotaBar", "No 5-hour window");
        // One row tall there is no account line: with several accounts the window's name carries the account's
        return !tall && accountName !== "" && (kota?.providers?.length ?? 0) > 1 ? accountName + " · " + windowName : windowName;
    }
    readonly property string tipText: {
        if (!kota || !provider)
            return "";
        const lines = [accountName + " · " + windowName];
        if (win) {
            const detail = kota.windowDetail(win, provider);
            if (detail)
                lines.push(detail);
            const src = [kota.sourceName(win.source), kota.measuredAgo(win.measured_at || provider.measured_at)].filter(x => x).join(", ");
            if (src)
                lines.push(src + (stale ? " · " + I18n.trFor("kotaBar", "stale") : ""));
        }
        const err = kota.errorText(provider);
        if (err)
            lines.push(err);
        return lines.join("\n");
    }

    tone: widgetOptions.tone ?? ""
    pad: Theme.spacingM
    clipContent: true

    // The title row, as the other cards': the account's logo, and its name where the card is two rows
    // tall (one row tall, the account's name is in the line under the countdown)
    Row {
        id: head
        visible: card.provider !== null
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Theme.spacingS

        DSVGIcon {
            id: headLogo
            anchors.verticalCenter: parent.verticalCenter
            source: card.kota && card.provider ? card.kota.logoFor(card.provider.id) : ""
            size: Theme.iconSizeMedium
            colorOverride: (card.kota ? card.kota.provTint(card.provider) : null) || card.accentColor
            asynchronous: false
        }
        StyledText {
            visible: card.tall
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, head.width - headLogo.width - head.spacing)
            text: card.accountName
            font.pixelSize: Theme.fontSizeMedium
            font.weight: Theme.fontWeightMedium
            color: card.contentColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
    }

    // As MetricCard's value: large, at the bottom left, shrinking to fit the width
    Column {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        spacing: Theme.spacingXS

        StyledText {
            width: parent.width
            wrapMode: card.accountMissing ? Text.WordWrap : Text.NoWrap
            maximumLineCount: card.accountMissing ? 2 : 1
            fontSizeMode: card.accountMissing ? Text.FixedSize : Text.HorizontalFit
            minimumPixelSize: card.accountMissing ? Theme.fontSizeSmall : Theme.fontSizeMedium
            text: card.leftText
            font.pixelSize: card.accountMissing ? Theme.fontSizeSmall : DashMetrics.tileValueSizeCompact
            font.weight: Theme.fontWeightMedium
            color: card.accountMissing ? card.mutedColor : card.stale ? Theme.surfaceVariantText : card.contentColor
            elide: Text.ElideRight
        }
        StyledText {
            width: parent.width
            visible: !card.accountMissing
            text: card.subText
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
            wrapMode: Text.NoWrap
            elide: Text.ElideRight
        }
        StyledText {
            visible: card.tall && text !== ""
            text: card.kota && card.win?.resets_at && !card.passed ? "→ " + card.kota.clockText(card.win.resets_at) : ""
            font.pixelSize: Theme.fontSizeSmall
            color: card.mutedColor
        }
        // The window's elapsed share: Dux's meter bar, as the limit bars
        Rectangle {
            visible: card.tall && card.elapsed >= 0
            width: parent.width
            height: DashMetrics.meterBarThickness
            radius: Theme.fullRadius(width, height)
            color: Theme.withAlpha(card.contentColor, Theme.stateLayerFocus)

            Rectangle {
                anchors.left: parent.left
                width: parent.width * Math.max(0, card.elapsed)
                height: parent.height
                radius: parent.radius
                color: card.stale ? Theme.surfaceVariantText : card.accentColor

                Behavior on width {
                    enabled: DashMetrics.animationsEnabled
                    NumberAnimation {
                        duration: DashMetrics.meterDuration
                        easing.type: Easing.BezierSpline
                        easing.bezierCurve: Theme.expressiveCurves.standard
                    }
                }
            }
        }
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
        text: card.tipText
    }
}
