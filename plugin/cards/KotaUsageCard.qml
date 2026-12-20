import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import "KotaUsageData.js" as UsageData

// Usage card: the Claude Code usage grid, one billing period per page. A page is always 7 columns ×
// 5 rows (35 days): the first row starts on the period's first day and the last squares are the next
// period's first days (dimmed). The squares grow with the card; a wide or tall card shows the
// period's figures in the room the grid leaves (UsageData.gridLayout). The arrows are Dux's calendar
// month buttons.
//
// Pages and squares are built from counts: new data does not recreate squares, an open tooltip stays
// open and color changes are animated.
Card {
    id: card

    property string widgetId: ""
    property var widgetOptions: ({})
    property bool live: false
    property var kota: null

    readonly property var grid: kota?.claudeGrid ?? null
    readonly property int pageCount: grid?.pages?.length ?? 0
    readonly property int currentPage: grid?.current_page ?? 0
    readonly property var shownPage: grid?.pages?.[pager.currentIndex] ?? null
    readonly property int dayCount: 35
    readonly property real gap: Theme.spacingXS
    readonly property var geometry: UsageData.gridLayout(body.width, body.height, gap, Theme.spacingL,
        DashMetrics.gridRowUnit, tokenFigure.implicitHeight)

    // The shown period's figures, up to today
    readonly property var shownDays: kota ? UsageData.periodWindow(kota.usageDays, shownPage, kota.usageToday) : []
    readonly property var total: UsageData.totals(shownDays)
    // A day without a record may have been an active one: the count of active days is then a minimum
    readonly property bool daysUnrecorded: shownDays.some(cell => !cell || cell.state === "norecord")
    readonly property var periodDays: UsageData.dayCount(shownPage)
    readonly property string unknown: "–"
    property bool ready: false

    // A used day's strength is proportional to its share of the period's busiest day: the accent
    // color's opacity runs from alphaMin (the least used day still differs from an empty one) to
    // alphaMax (not the full accent color, as GitHub's top level is not neon either).
    readonly property real alphaMin: 0.2
    readonly property real alphaMax: 0.9

    // Days without use are a quiet square; days to come (and days without a record) are fainter.
    function dayColor(cell) {
        if (!cell)
            return "transparent";
        if (cell.state === "used")
            return Theme.withAlpha(accentColor, alphaMin + (alphaMax - alphaMin) * Math.max(0, Math.min(1, cell.share || 0)));
        return Theme.withAlpha(contentColor, UsageData.isIdle(cell) ? Theme.stateLayerFocus : Theme.stateLayerHover / 2);
    }

    // On open (and when a new period starts) show the current period; the first move is not animated.
    function showCurrent() {
        pager.currentIndex = Math.max(0, Math.min(pageCount - 1, currentPage));
        pager.positionViewAtIndex(pager.currentIndex, ListView.Beginning);
    }
    Component.onCompleted: {
        showCurrent();
        Qt.callLater(() => card.ready = true);
    }
    // Deferred: the page count can change while the arrows' `enabled` binding is evaluated; changing
    // currentIndex at the same time created a binding loop (seen in the shell log).
    onCurrentPageChanged: Qt.callLater(card.showCurrent)
    onPageCountChanged: Qt.callLater(card.showCurrent)

    tone: widgetOptions.tone ?? ""

    component Figure: Column {
        id: figure

        property string value
        property string label

        spacing: Theme.spacingXXS

        StyledText {
            width: figure.width
            text: figure.value
            font.pixelSize: DashMetrics.tileValueSizeCompact
            font.weight: Theme.fontWeightMedium
            fontSizeMode: Text.HorizontalFit
            minimumPixelSize: Theme.fontSizeSmall
            wrapMode: Text.NoWrap
            color: card.contentColor
        }
        StyledText {
            width: figure.width
            text: figure.label
            font.pixelSize: Theme.fontSizeSmall
            wrapMode: Text.NoWrap
            color: card.mutedColor
        }
    }

    Item {
        id: header
        width: parent.width
        height: Math.max(headerText.implicitHeight, DashMetrics.monthNavSize)
        visible: card.grid !== null

        Column {
            id: headerText
            anchors.left: parent.left
            anchors.right: nav.left
            anchors.rightMargin: Theme.spacingS
            spacing: Theme.spacingXXS

            KotaCardHead {
                width: parent.width
                iconName: "calendar_view_month"
                title: I18n.trFor("kotaBar", "Usage")
                accentColor: card.accentColor
                contentColor: card.contentColor
            }
            StyledText {
                width: parent.width
                readonly property var dates: card.kota ? card.kota.periodDates(pager.currentIndex) : null
                readonly property bool estimated: card.grid?.renewal_source !== "resubscribed"
                text: dates ? (estimated ? "~" : "") + card.kota.longDate(dates.start, "d MMM") + " – " + card.kota.longDate(dates.end, "d MMM") : ""
                font.pixelSize: Theme.fontSizeSmall
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: Theme.fontSizeSmall
                wrapMode: Text.WordWrap
                color: card.mutedColor
            }
        }

        Row {
            id: nav
            anchors.right: parent.right
            // The arrows' glyphs, not their round touch areas, line up with the card's edge
            anchors.rightMargin: -(DashMetrics.monthNavSize - DashMetrics.monthNavIconSize) / 2

            DActionButton {
                buttonSize: DashMetrics.monthNavSize
                iconSize: DashMetrics.monthNavIconSize
                iconName: "chevron_left"
                iconColor: card.mutedColor
                enabled: pager.currentIndex > 0
                onClicked: pager.decrementCurrentIndex()
            }
            DActionButton {
                buttonSize: DashMetrics.monthNavSize
                iconSize: DashMetrics.monthNavIconSize
                iconName: "chevron_right"
                iconColor: card.mutedColor
                enabled: pager.currentIndex < card.pageCount - 1
                onClicked: pager.incrementCurrentIndex()
            }
        }
    }

    Item {
        id: body
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        visible: card.grid !== null

        DListView {
            id: pager
            // One gap larger than the grid on each side: a hovered square at the edge is not cut
            x: card.geometry.x - card.gap
            y: card.geometry.y - card.gap
            width: card.geometry.gridWidth + card.gap * 2
            height: card.geometry.gridHeight + card.gap * 2
            orientation: ListView.Horizontal
            snapMode: ListView.SnapOneItem
            highlightRangeMode: ListView.StrictlyEnforceRange
            preferredHighlightBegin: 0
            preferredHighlightEnd: width
            highlightMoveVelocity: -1
            highlightMoveDuration: card.ready ? Theme.expressiveDurations["expressiveDefaultSpatial"] : 0
            interactive: false       // only the arrows switch pages: no half-scrolled page
            wheelEnabled: false      // the wheel scrolls the panel, not the pages
            showScrollBar: false
            fadeEdges: false
            clip: true
            model: card.pageCount

            delegate: Item {
                id: pageItem
                required property int index
                readonly property var page: card.grid?.pages?.[index] ?? null
                width: pager.width
                height: pager.height

                Grid {
                    x: card.gap
                    y: card.gap
                    columns: 7
                    spacing: card.gap

                    Repeater {
                        model: card.dayCount

                        StyledRect {
                            id: square
                            required property int index
                            readonly property var cell: pageItem.page?.cells?.[index] ?? null
                            readonly property bool today: cell?.today === true

                            width: card.geometry.side
                            height: width
                            radius: Math.min(Theme.cornerRadiusS, width / 2)
                            color: card.dayColor(cell)
                            // Today is outlined as in Dux's month grid
                            border.width: today ? Theme.outlineWidthFocused : 0
                            border.color: card.accentColor
                            opacity: cell && !cell.in_period ? 0.5 : 1     // days of the next period
                            scale: hover.containsMouse ? 1.12 : 1

                            Behavior on color {
                                ColorAnimation {
                                    duration: Theme.expressiveDurations["expressiveEffects"]
                                    easing.type: Easing.BezierSpline
                                    easing.bezierCurve: Theme.expressiveCurves.expressiveEffects
                                }
                            }
                            Behavior on scale {
                                NumberAnimation {
                                    duration: Theme.expressiveDurations["expressiveFastSpatial"]
                                    easing.type: Easing.BezierSpline
                                    easing.bezierCurve: Theme.expressiveCurves.expressiveFastSpatial
                                }
                            }

                            StateLayer {
                                id: hover
                                stateColor: card.contentColor
                                tooltipText: card.kota ? card.kota.gridTip(square.cell) : ""
                                tooltipSide: "top"
                            }
                        }
                    }
                }
            }
        }

        // Beside the grid the two figures are stacked, below it they share the row
        Grid {
            id: figures
            readonly property bool beside: card.geometry.figures === "right"
            readonly property real figureWidth: beside ? width : (width - columnSpacing) / 2

            visible: card.geometry.figures !== ""
            x: beside ? card.geometry.gridWidth + Theme.spacingL : card.geometry.x
            y: beside ? Math.round((body.height - height) / 2)
                : Math.round((card.geometry.gridHeight + body.height - height) / 2)
            width: beside ? Math.max(0, body.width - x) : card.geometry.gridWidth
            columns: beside ? 1 : 2
            columnSpacing: Theme.spacingM
            rowSpacing: Theme.spacingM

            Figure {
                id: tokenFigure
                width: figures.figureWidth
                value: card.total.value === null ? card.unknown
                    : (lowerBound ? "≥" : "") + card.kota.compactTokens(card.total.value, 1, lowerBound)
                label: I18n.trFor("kotaBar", "Tokens")
                readonly property bool lowerBound: card.total.partial || card.grid?.complete === false
            }
            Figure {
                width: figures.figureWidth
                value: UsageData.isCount(card.shownPage?.active_days) && card.periodDays !== null
                    ? (card.grid?.complete === false || card.daysUnrecorded ? "≥" : "") + card.shownPage.active_days + " / " + card.periodDays : card.unknown
                label: I18n.trFor("kotaBar", "Active days")
            }
        }
    }

    KotaEmptyState {
        anchors.fill: parent
        visible: card.grid === null
        face: "(._.)"
        iconName: "calendar_view_month"
        title: I18n.trFor("kotaBar", "No Claude Code usage found yet")
        inkColor: card.mutedColor
        titleColor: card.contentColor
    }
}
