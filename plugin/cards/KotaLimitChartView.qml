import QtQuick
import QtQuick.Shapes
import qs.Common
import qs.DCommon.Widgets

// The limit chart's plot: each line a measured window percentage over time (kotaBar's own log,
// history.py). Moved here from KotaWidget's LimitChart; drawn like Dux's own charts (Shape + PathSvg,
// theme colors). Honest about gaps: a line is only drawn between two measurements of the same window
// that are close in time, or that hold the same value (inside a window usage only grows, so an equal
// reading means it held). Anything else stays empty. The old pace diagonal is gone.
// `fullAxis` false hides the y labels in the compact view.
Item {
    id: chart

    // [{ id, name, color, points: [[t, percent, resets_at, source], ...] }], times in epoch seconds
    property var lines: []
    property var kota: null
    property string focusId: ""
    property real t0: 0
    property real t1: 1
    property real now: Date.now() / 1000
    property real gapSeconds: 900
    property string windowId: ""
    readonly property real windowSeconds: windowId === "session" ? 5 * 3600
        : windowId === "weekly" ? 7 * 86400 : 6 * 3600
    property bool fullAxis: true

    signal viewRequested(real start, real end)
    signal resetRequested
    signal lineClicked(string id)

    // The line under the pointer (the drawn line within Theme.spacingS of the pointer, nearest wins):
    // drawn on top and named in the tooltip; a click highlights it. Away from every line the highlighted
    // one (focusId) stays in front.
    readonly property string hoverId: area.containsMouse && !area.pressed ? lineNear(area.mouseX, area.mouseY) : ""
    // Nothing is measured past now: over the time to come the cursor stays at now
    readonly property real cursorX: Math.max(0, Math.min(area.mouseX, xOf(now)))
    readonly property string frontId: hoverId || focusId
    function lineNear(mx, my) {
        let best = "", bestD = Theme.spacingS;
        for (const l of lines || []) {
            const d = distToLine(l.points, mx, my);
            if (d <= bestD) {
                best = l.id;
                bestD = d;
            }
        }
        return best;
    }
    // Distance from (mx, my) to the line as pathFor draws it: a straight segment between two
    // measurements it joins, a dot for a lone one, nothing across a gap
    function distToLine(points, mx, my) {
        const r = Theme.spacingS;
        const n = points ? points.length : 0;
        let best = Infinity;
        for (let i = 0; i < n; i++) {
            const a = points[i];
            const ax = xOf(a[0]);
            if (ax > mx + r)
                break;
            const b = i + 1 < n && joined(a, points[i + 1]) ? points[i + 1] : null;
            const ay = yOf(a[1]);
            if (b) {
                const bx = xOf(b[0]), by = yOf(b[1]);
                if (bx < mx - r)
                    continue;
                const dx = bx - ax, dy = by - ay;
                const len2 = dx * dx + dy * dy;
                const u = len2 > 0 ? Math.max(0, Math.min(1, ((mx - ax) * dx + (my - ay) * dy) / len2)) : 0;
                best = Math.min(best, Math.hypot(mx - ax - u * dx, my - ay - u * dy));
            } else if (i === 0 || !joined(points[i - 1], a)) {
                best = Math.min(best, Math.hypot(mx - ax, my - ay));
            }
        }
        return best;
    }

    readonly property real axisWidth: fullAxis ? axisProbe.implicitWidth + Theme.spacingS : 0
    readonly property real axisHeight: Theme.fontSizeSmall + Theme.spacingS
    readonly property real span: Math.max(1, t1 - t0)

    function xOf(t) {
        return (t - t0) / span * plot.width;
    }
    function yOf(p) {
        return plot.height * (1 - Math.max(0, Math.min(100, p)) / 100);
    }
    function isToday(t) {
        return new Date(t * 1000).toDateString() === new Date(now * 1000).toDateString();
    }
    function timeAt(x) {
        return t0 + x / Math.max(1, plot.width) * span;
    }
    // Same window: reset times within a few minutes (sources round the reset differently)
    function sameWindow(a, b) {
        return a[2] === b[2] || (a[2] !== null && b[2] !== null && Math.abs(a[2] - b[2]) <= 300);
    }
    function joined(a, b) {
        const elapsed = b[0] - a[0];
        if (a[2] === null && b[2] === null && elapsed > windowSeconds)
            return false;
        return sameWindow(a, b) && (elapsed <= gapSeconds || a[1] === b[1]);
    }

    StyledText {
        id: axisProbe
        visible: false
        text: chart.kota?.pctText(100) ?? ""
        font.pixelSize: Theme.fontSizeSmall
    }

    // SVG path of one line: a subpath per continuous stretch; a lone measurement becomes a dot
    function pathFor(points) {
        let d = "";
        let lastX = -1e9, open = false;
        const n = points ? points.length : 0;
        for (let i = 0; i < n; i++) {
            const pt = points[i];
            const next = i + 1 < n ? points[i + 1] : null;
            const prev = i > 0 ? points[i - 1] : null;
            if (next && next[0] < t0 && joined(pt, next))
                continue;
            if (prev && prev[0] > t1 && !open)
                break;
            // A point that is not a number would put "NaN" in the path, which Qt rejects ("Invalid path data")
            if (!isFinite(pt[0]) || !isFinite(pt[1]))
                continue;
            const x = xOf(pt[0]), y = yOf(pt[1]);
            if (!isFinite(x) || !isFinite(y))
                continue;
            const starts = !prev || !joined(prev, pt) || !open;
            if (starts) {
                d += " M " + x.toFixed(1) + " " + y.toFixed(1);
                open = true;
                if (!next || !joined(pt, next))
                    d += " L " + (x + 0.01).toFixed(2) + " " + y.toFixed(1);
            } else if (x - lastX >= 0.75 || !next || !joined(pt, next) || pt[0] > t1) {
                d += " L " + x.toFixed(1) + " " + y.toFixed(1);
            } else {
                continue;
            }
            lastX = x;
            if (pt[0] > t1)
                open = false;
        }
        return d;
    }

    // The same path closed down to the bottom line, a piece per continuous stretch
    function areaFor(path) {
        return path.split(" M ").filter(Boolean).map(piece => {
            const xs = piece.split(" L ").map(point => point.split(" ")[0]);
            // A lone measurement stays a dot: a sliver under it would look like a bar
            if (xs[xs.length - 1] - xs[0] < Theme.spacingXS)
                return "";
            return "M " + xs[0] + " " + plot.height + " L " + piece + " L " + xs[xs.length - 1] + " " + plot.height + " Z";
        }).join(" ");
    }

    // The last measurement at or before t ([t, percent, resets_at, source]).
    function pointAt(points, t) {
        if (!points)
            return null;
        for (let i = points.length - 1; i >= 0; i--) {
            if (points[i][0] <= t)
                return points[i];
        }
        return null;
    }

    TextMetrics {
        id: timeLabelMetrics
        font: tickLabelFont.font
        text: new Date(chart.t0 * 1000).toLocaleTimeString(I18n.locale(), "HH:mm")
    }

    FontMetrics {
        id: tickLabelFont
        font: axisProbe.font
    }

    // Pick the finest local-time interval that leaves room for its labels.
    readonly property var ticks: {
        const steps = [900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 604800];
        const off = -new Date(t0 * 1000).getTimezoneOffset() * 60;
        const locale = I18n.locale();
        for (const step of steps) {
            const lastStep = step === steps[steps.length - 1];
            const spacing = plot.width * step / span;
            if (!lastStep && step < 86400 && spacing < timeLabelMetrics.advanceWidth + Theme.spacingL)
                continue;
            const out = [];
            let widest = 0;
            const first = Math.ceil((t0 + off) / step) * step - off;
            for (let t = first; t <= t1 && out.length < 40; t += step) {
                const date = new Date(t * 1000);
                const label = step < 86400 ? date.toLocaleTimeString(locale, "HH:mm")
                    : date.toLocaleDateString(locale, step >= 604800 ? "d MMM" : "ddd d");
                widest = Math.max(widest, tickLabelFont.advanceWidth(label));
                out.push({t, label});
            }
            if (out.length > 0 && (out.length === 1 || spacing >= widest + Theme.spacingL))
                return out;
            if (lastStep)
                return out.slice(0, 1);
        }
        return [];
    }

    // y axis: 100 / 50 / 0 % (labels only on the full axis)
    Repeater {
        model: [100, 50, 0]
        Item {
            required property int modelData
            x: 0
            y: chart.yOf(modelData)
            width: chart.width
            StyledText {
                visible: chart.fullAxis
                width: chart.axisWidth - Theme.spacingS
                y: -height / 2
                horizontalAlignment: Text.AlignRight
                text: chart.kota?.pctText(modelData) ?? ""
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.onSurfaceVariant
            }
            Rectangle {
                x: chart.axisWidth
                width: plot.width
                height: Theme.dividerWidth
                color: Theme.withAlpha(Theme.onSurface, Theme.stateLayerFocus)
            }
        }
    }

    // x axis labels
    Repeater {
        model: chart.ticks
        StyledText {
            required property var modelData
            x: chart.axisWidth + chart.xOf(modelData.t) - width / 2
            y: plot.height + Theme.spacingXS
            // A label is drawn whole: one that would pass the card's right edge is left out
            visible: x >= chart.axisWidth - width / 2 && x + width <= chart.width
            text: modelData.label
            font: tickLabelFont.font
            color: Theme.onSurfaceVariant
        }
    }

    Item {
        id: plot
        x: chart.axisWidth
        width: chart.width - chart.axisWidth
        height: chart.height - chart.axisHeight
        clip: true

        // now (when the view reaches into the future, e.g. up to a window's reset)
        Rectangle {
            visible: chart.now > chart.t0 && chart.now < chart.t1
            x: chart.xOf(chart.now)
            width: Theme.dividerWidth
            height: parent.height
            color: Theme.withAlpha(Theme.onSurface, Theme.stateLayerDrag)
        }

        Repeater {
            model: chart.lines
            Shape {
                required property var modelData
                readonly property string line: chart.pathFor(modelData.points)
                readonly property real peakY: chart.yOf(Math.max(1, ...modelData.points.filter(p => p[0] >= chart.t0 && p[0] <= chart.t1).map(p => p[1])))
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                opacity: chart.frontId === "" || chart.frontId === modelData.id ? 1 : 0.35
                z: chart.frontId === modelData.id ? 1 : 0
                // The color fades out under the line
                ShapePath {
                    strokeColor: "transparent"
                    fillGradient: LinearGradient {
                        x1: 0
                        x2: 0
                        y1: peakY
                        y2: plot.height
                        GradientStop {
                            position: 0
                            color: Theme.withAlpha(modelData.color, Theme.stateLayerDrag * 2)
                        }
                        GradientStop {
                            position: 1
                            color: Theme.withAlpha(modelData.color, 0)
                        }
                    }
                    PathSvg {
                        path: chart.areaFor(line)
                    }
                }
                ShapePath {
                    strokeColor: modelData.color
                    strokeWidth: chart.hoverId === modelData.id ? Theme.outlineWidthFocused + Theme.outlineWidth : Theme.outlineWidthFocused
                    fillColor: "transparent"
                    capStyle: ShapePath.RoundCap
                    joinStyle: ShapePath.RoundJoin
                    PathSvg {
                        path: line
                    }
                }
            }
        }

        // Where each line stands now: its last measurement
        Repeater {
            model: chart.lines
            Rectangle {
                required property var modelData
                readonly property var last: modelData.points?.length ? modelData.points[modelData.points.length - 1] : null
                visible: last !== null && last[0] >= chart.t0 && last[0] <= chart.t1
                // Whole at the plot's edges too
                x: last ? Math.max(0, Math.min(plot.width - width, chart.xOf(last[0]) - width / 2)) : 0
                y: last ? Math.max(0, Math.min(plot.height - height, chart.yOf(last[1]) - height / 2)) : 0
                z: 2
                width: Theme.spacingS
                height: width
                radius: width / 2
                color: modelData.color
                opacity: chart.frontId === "" || chart.frontId === modelData.id ? 1 : 0.35
            }
        }

        // hover: a vertical line and the values at that moment
        Rectangle {
            id: cursorLine
            visible: area.containsMouse && !area.pressed && chart.now >= chart.t0
            x: chart.cursorX
            width: Theme.dividerWidth
            height: parent.height
            color: Theme.outline
        }
    }

    // Each tooltip row shows its own measurement time.
    StyledRect {
        id: tip
        readonly property real at: Math.min(chart.now, chart.timeAt(chart.cursorX))
        readonly property var readings: cursorLine.visible ? chart.lines.map(line => ({
            line: line,
            point: chart.pointAt(line.points, at)
        })).filter(reading => reading.point !== null).sort((a, b) => Number(b.line.id === chart.hoverId) - Number(a.line.id === chart.hoverId)) : []
        readonly property real contentRoom: chart.height - y - Theme.spacingXS * 2
        readonly property real rowHeight: boldProbe.implicitHeight + moreReadings.implicitHeight
        readonly property real rowStep: rowHeight + tipCol.spacing
        readonly property bool allFit: readings.length <= 3 && readings.length * rowStep - tipCol.spacing <= contentRoom
        readonly property int shownCount: allFit ? readings.length
            : Math.min(3, Math.max(0, Math.floor((contentRoom - moreReadings.implicitHeight) / rowStep)))
        readonly property int hiddenCount: readings.length - shownCount
        visible: readings.length > 0 && (allFit || contentRoom >= moreReadings.implicitHeight)
        // Beside the cursor, on its left where the right has no room: never over the pointer
        readonly property real rightX: chart.axisWidth + Math.max(area.mouseX, chart.cursorX) + Theme.spacingM
        x: rightX + width <= chart.width ? rightX : Math.max(0, chart.axisWidth + chart.cursorX - Theme.spacingS - width)
        y: Theme.spacingXS
        // Dux's tooltip box (DTooltipV2): its surface, corner and padding. The line's color is a dot, as
        // the line's own color is not made to be read on the tooltip's surface.
        width: tipCol.implicitWidth + Theme.spacingM * 2
        height: tipCol.implicitHeight + Theme.spacingS * 2
        radius: Theme.cornerRadiusXS
        color: Theme.tooltipSurface
        z: 2

        StyledText {
            id: boldProbe
            visible: false
            text: "Ag"
            font.pixelSize: Theme.fontSizeSmall
            font.weight: Theme.fontWeightBold
        }

        Column {
            id: tipCol
            x: Theme.spacingM
            y: Theme.spacingS
            spacing: Theme.spacingXS
            Repeater {
                model: tip.readings.slice(0, tip.shownCount)
                Column {
                    required property var modelData
                    readonly property var pt: modelData.point
                    readonly property bool near: chart.hoverId === modelData.line.id
                    // At most half the chart, so the box always fits on one side of the pointer
                    readonly property real maxWidth: Math.max(0, chart.width / 2 - Theme.spacingM * 3)
                    id: reading
                    opacity: chart.hoverId === "" || near ? 1 : 0.6

                    Row {
                        spacing: Theme.spacingXS
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: Theme.spacingS
                            height: Theme.spacingS
                            radius: Theme.fullRadius(width, height)
                            color: reading.modelData.line.color
                        }
                        StyledText {
                            width: Math.min(implicitWidth, Math.max(0, reading.maxWidth - Theme.spacingS - parent.spacing))
                            height: boldProbe.implicitHeight
                            text: [chart.kota?.pctText(reading.pt[1]), reading.modelData.line.name].filter(Boolean).join(" · ")
                            font.pixelSize: Theme.fontSizeSmall
                            font.weight: reading.near ? Theme.fontWeightBold : Theme.fontWeight
                            color: Theme.tooltipText
                            wrapMode: Text.NoWrap
                        }
                    }
                    StyledText {
                        width: Math.min(implicitWidth, reading.maxWidth)
                        height: moreReadings.implicitHeight
                        text: new Date(reading.pt[0] * 1000).toLocaleString(I18n.locale(), chart.isToday(reading.pt[0]) ? "HH:mm" : "ddd d MMM HH:mm")
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: Theme.fontWeight
                        color: Theme.tooltipText
                        wrapMode: Text.NoWrap
                    }
                }
            }
            StyledText {
                id: moreReadings
                visible: tip.hiddenCount > 0
                width: Math.min(implicitWidth, Math.max(0, chart.width - Theme.spacingM * 2))
                text: I18n.trFor("kotaBar", "+%1").arg(tip.hiddenCount)
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Theme.fontWeight
                color: Theme.tooltipText
                wrapMode: Text.NoWrap
            }
        }
    }

    // wheel zooms around the pointer, dragging pans; a click on a line highlights it. A click is a press
    // and release with the pointer never past the drag distance and no wheel in between.
    MouseArea {
        id: area
        x: plot.x
        width: plot.width
        height: plot.height
        hoverEnabled: true
        preventStealing: true
        cursorShape: pressed ? Qt.ClosedHandCursor : chart.hoverId !== "" ? Qt.PointingHandCursor : Qt.CrossCursor
        property real pressX: 0
        property real pressY: 0
        property real pressT0: 0
        property string pressLine: ""
        property bool dragged: false
        onPressed: mouse => {
            pressX = mouse.x;
            pressY = mouse.y;
            pressT0 = chart.t0;
            pressLine = chart.lineNear(mouse.x, mouse.y);
            dragged = false;
        }
        onReleased: mouse => {
            if (pressLine !== "" && !dragged)
                chart.lineClicked(pressLine);
            pressLine = "";
            dragged = false;
        }
        onCanceled: {
            pressLine = "";
            dragged = false;
        }
        // The view only pans once the pointer is past the drag distance; from then on it pans from the
        // press point, so the time grabbed stays under the pointer
        onPositionChanged: mouse => {
            if (!pressed)
                return;
            if (!dragged && Math.hypot(mouse.x - pressX, mouse.y - pressY) <= Qt.styleHints.startDragDistance)
                return;
            dragged = true;
            const dt = -(mouse.x - pressX) / Math.max(1, plot.width) * chart.span;
            chart.viewRequested(pressT0 + dt, pressT0 + dt + chart.span);
        }
        onDoubleClicked: chart.resetRequested()
        onWheel: wheel => {
            const steps = (wheel.angleDelta.y || wheel.angleDelta.x) / 120;
            if (steps === 0)
                return;
            const anchor = chart.timeAt(wheel.x);
            const f = Math.pow(1.25, -steps);
            chart.viewRequested(anchor - (anchor - chart.t0) * f, anchor + (chart.t1 - anchor) * f);
            if (pressed) {
                dragged = true;
                pressX = wheel.x;
                pressT0 = chart.t0;
            }
        }
    }
}
