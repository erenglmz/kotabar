import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.DDash
import qs.Modules.DDash.Overview
import "KotaUsageData.js" as UsageData

// Usage card: the Claude Code usage grid. Its squares keep one size (at most Dux's large icon size): a
// bigger card shows more days, never bigger squares.
//   pages     (up to 3 columns, up to 2 rows) one billing period per page, 7 columns × 5 rows (35
//             days): the first row starts on the period's first day and the last squares are the
//             next period's first days (dimmed). The arrows are Dux's calendar month buttons.
//   calendar  (up to 3 columns, 3 rows) a calendar of whole weeks, weekdays across, the weeks down
//             to today's week: as many weeks as fit
//   strip     (4+ columns) as GitHub's contribution graph: weekdays down, the weeks across to
//             today's week, periods running into each other: as many weeks as fit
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
    readonly property int dayCount: 35
    readonly property real gap: Theme.spacingXS
    readonly property real cellCap: Theme.iconSizeLarge
    readonly property var geometry: UsageData.gridLayout(body.width, body.height, gap, cellCap)
    readonly property string view: (widgetOptions.w ?? 2) >= 4 ? "strip" : (widgetOptions.h ?? 2) >= 3 ? "calendar" : "pages"
    readonly property bool paged: view === "pages"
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
    pad: Theme.spacingM

    KotaCardHead {
        id: header
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.right: nav.visible ? nav.left : parent.right
        anchors.rightMargin: nav.visible ? Theme.spacingS : 0
        iconName: "calendar_view_month"
        title: I18n.trFor("kotaBar", "Usage")
        accentColor: card.accentColor
        contentColor: card.contentColor
    }

    StyledText {
        id: dateLabel
        anchors.left: parent.left
        anchors.top: header.bottom
        anchors.topMargin: Theme.spacingXXS
        width: header.width
        visible: card.grid !== null
        readonly property var dates: card.kota ? card.kota.periodDates(pager.currentIndex) : null
        readonly property bool estimated: card.grid?.renewal_source !== "resubscribed"
        text: {
            if (!card.paged)
                return calendar.firstDate ? card.kota.longDate(calendar.firstDate, "d MMM") + " – " + card.kota.longDate(calendar.lastDate, "d MMM") : "";
            return dates ? (estimated ? "~" : "") + card.kota.longDate(dates.start, "d MMM") + " – " + card.kota.longDate(dates.end, "d MMM") : "";
        }
        font.pixelSize: Theme.fontSizeSmall
        fontSizeMode: Text.HorizontalFit
        minimumPixelSize: Theme.fontSizeSmall
        wrapMode: Text.WordWrap
        color: card.mutedColor
    }

    Row {
        id: nav
        visible: card.grid !== null && card.paged
        anchors.top: parent.top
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

    Item {
        id: body
        anchors.top: dateLabel.bottom
        // Reserve room for the navigation touch areas independently of the title row.
        anchors.topMargin: Math.max(0, nav.y + nav.height - dateLabel.y - dateLabel.height)
        anchors.bottom: parent.bottom
        width: parent.width
        visible: card.grid !== null

        DListView {
            id: pager
            visible: card.paged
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
                            radius: Math.min(Theme.cornerRadiusS, width / 4)     // small squares stay squares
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
    }

    // ---------- calendar and strip ----------
    Item {
        id: calendar
        anchors.fill: body
        visible: card.grid !== null && !card.paged
        readonly property bool strip: card.view === "strip"
        // The side follows the short way (seven weekdays), the long way takes as many weeks as fit
        readonly property real side: UsageData.fitSide(strip ? height : width, 7, card.gap, card.cellCap)
        readonly property int weeks: side > 0 ? Math.max(1, Math.floor(((strip ? width : height) + card.gap) / (side + card.gap))) : 0
        readonly property var span: card.kota && visible ? UsageData.calendarDays(card.kota.usageToday, weeks, I18n.locale().firstDayOfWeek % 7) : {"start": null, "days": []}
        readonly property string firstDate: span.start === null ? "" : isoOf(span.start)
        readonly property string lastDate: card.kota && Number.isFinite(card.kota.usageToday) ? isoOf(card.kota.usageToday) : ""
        readonly property real gridWidth: strip ? weeks * (side + card.gap) - card.gap : side * 7 + card.gap * 6
        readonly property real gridHeight: strip ? side * 7 + card.gap * 6 : weeks * (side + card.gap) - card.gap

        function isoOf(day) {
            return new Date(day * 86400000).toISOString().slice(0, 10);
        }

        Grid {
            x: Math.max(0, Math.round((calendar.width - calendar.gridWidth) / 2))
            y: Math.max(0, Math.round((calendar.height - calendar.gridHeight) / 2))
            flow: calendar.strip ? Grid.TopToBottom : Grid.LeftToRight
            rows: calendar.strip ? 7 : 0
            columns: calendar.strip ? 0 : 7
            spacing: card.gap

            Repeater {
                model: calendar.span.days.length

                StyledRect {
                    id: day
                    required property int index
                    readonly property var number: calendar.span.days[index]
                    readonly property var cell: number === null || !card.kota ? null : card.kota.usageDays.get(number) ?? null
                    readonly property bool today: number !== null && number === card.kota?.usageToday

                    width: calendar.side
                    height: width
                    radius: Math.min(Theme.cornerRadiusS, width / 4)     // small squares stay squares
                    // A day without a record is a faint square, a day still to come is not drawn
                    color: number === null ? "transparent" : cell ? card.dayColor(cell) : Theme.withAlpha(card.contentColor, Theme.stateLayerHover / 2)
                    border.width: today ? Theme.outlineWidthFocused : 0
                    border.color: card.accentColor

                    StateLayer {
                        visible: day.number !== null
                        stateColor: card.contentColor
                        tooltipText: card.kota && day.cell ? card.kota.gridTip(day.cell) : ""
                        tooltipSide: "top"
                    }
                }
            }
        }
    }

    KotaEmptyState {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: header.bottom
        anchors.topMargin: Theme.spacingS
        anchors.bottom: parent.bottom
        visible: card.grid === null
        face: "(._.)"
        iconName: "calendar_view_month"
        title: I18n.trFor("kotaBar", "No Claude Code usage found yet")
        inkColor: card.mutedColor
        titleColor: card.contentColor
    }
}
