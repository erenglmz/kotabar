import QtQuick
import QtQuick.Shapes
import qs.Common
import qs.DCommon.Widgets

// The limit chart's plot: each line a measured window percentage over time (kotaBar's own log,
// history.py). Moved here from KotaWidget's LimitChart; drawn like Dux's own charts (Shape + PathSvg,
// theme colors). Honest about gaps: a line is only drawn between two measurements of the same window
// that are close in time, or that hold the same value (inside a window usage only grows, so an equal
// reading means it held). Anything else stays empty. The old pace diagonal is gone.
// `fullAxis` false: no y labels and sparse time labels (the chart card's 2×2 step).
Item {
    id: chart

    // [{ id, name, color, points: [[t, percent, resets_at, source], ...] }], times in epoch seconds
    property var lines: []
    property string focusId: ""
    property real t0: 0
    property real t1: 1
    property real now: Date.now() / 1000
    property real gapSeconds: 900
    property bool fullAxis: true

    signal viewRequested(real start, real end)
    signal resetRequested
    signal lineClicked(string id)

    // The line under the pointer (the drawn line within Theme.spacingS of the pointer, nearest wins):
    // drawn on top and named in the tooltip; a click highlights it. Away from every line the highlighted
    // one (focusId) stays in front.
    readonly property string hoverId: area.containsMouse && !area.pressed ? lineNear(area.mouseX, area.mouseY) : ""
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
    function timeAt(x) {
        return t0 + x / Math.max(1, plot.width) * span;
    }
    // Same window: reset times within a few minutes (sources round the reset differently)
    function sameWindow(a, b) {
        return a[2] === b[2] || (a[2] !== null && b[2] !== null && Math.abs(a[2] - b[2]) <= 300);
    }
    function joined(a, b) {
        return sameWindow(a, b) && (b[0] - a[0] <= gapSeconds || a[1] === b[1]);
    }

    StyledText {
        id: axisProbe
        visible: false
        text: "100%"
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
            const x = xOf(pt[0]), y = yOf(pt[1]);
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

    // The measurement a line had at time t ([t, percent, resets_at, source]), or null when it was not
    // measured then
    function pointAt(points, t) {
        if (!points)
            return null;
        for (let i = points.length - 1; i >= 0; i--) {
            const pt = points[i];
            if (pt[0] > t)
                continue;
            if (pt[0] === t)
                return pt;
            const next = i + 1 < points.length ? points[i + 1] : null;
            return next && joined(pt, next) ? pt : (t - pt[0] <= 60 ? pt : null);
        }
        return null;
    }

    // Ticks on local-time boundaries, about one per 90 px (one per 140 px on the short axis)
    readonly property var ticks: {
        const steps = [900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 604800];
        const want = Math.max(2, plot.width / (fullAxis ? 90 : 140));
        const step = steps.find(s => span / s <= want) || steps[steps.length - 1];
        const off = -new Date(t0 * 1000).getTimezoneOffset() * 60;
        const out = [];
        let t = Math.ceil((t0 + off) / step) * step - off;
        const day = step >= 86400;
        for (; t <= t1 && out.length < 40; t += step) {
            const date = new Date(t * 1000);
            out.push({
                "t": t,
                "label": day ? date.toLocaleDateString(I18n.locale(), step >= 604800 ? "d MMM" : "ddd d") : date.toLocaleTimeString(I18n.locale(), "HH:mm")
            });
        }
        return out;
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
                text: modelData + "%"
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.onSurfaceVariant
            }
            Rectangle {
                x: chart.axisWidth
                width: plot.width
                height: Theme.dividerWidth
                color: Theme.outlineVariant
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
            visible: x >= chart.axisWidth - width / 2 && x + width <= chart.width + width / 2
            text: modelData.label
            font.pixelSize: Theme.fontSizeSmall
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
            color: Theme.outline
            opacity: 0.6
        }

        Repeater {
            model: chart.lines
            Shape {
                required property var modelData
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                opacity: chart.frontId === "" || chart.frontId === modelData.id ? 1 : 0.35
                z: chart.frontId === modelData.id ? 1 : 0
                ShapePath {
                    strokeColor: modelData.color
                    strokeWidth: chart.hoverId === modelData.id ? Theme.outlineWidthFocused + Theme.outlineWidth : Theme.outlineWidthFocused
                    fillColor: "transparent"
                    capStyle: ShapePath.RoundCap
                    joinStyle: ShapePath.RoundJoin
                    PathSvg {
                        path: chart.pathFor(modelData.points)
                    }
                }
            }
        }

        // hover: a vertical line and the values at that moment
        Rectangle {
            id: cursorLine
            visible: area.containsMouse && !area.pressed
            x: area.mouseX
            width: Theme.dividerWidth
            height: parent.height
            color: Theme.outline
        }
    }

    // The tooltip: the time under the pointer, then each line's measured value there and its source
    StyledRect {
        id: tip
        readonly property real at: chart.timeAt(area.mouseX)
        visible: cursorLine.visible
        x: Math.min(chart.width - width, Math.max(chart.axisWidth, chart.axisWidth + area.mouseX + Theme.spacingS))
        y: Theme.spacingXS
        width: tipCol.implicitWidth + Theme.spacingS * 2
        height: tipCol.implicitHeight + Theme.spacingXS * 2
        radius: Theme.cornerRadiusSmall
        color: Theme.surfaceContainerHigh
        z: 2

        Column {
            id: tipCol
            x: Theme.spacingS
            y: Theme.spacingXS
            StyledText {
                text: new Date(tip.at * 1000).toLocaleString(I18n.locale(), chart.span > 172800 ? "ddd d MMM HH:mm" : "HH:mm")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.onSurfaceVariant
            }
            Repeater {
                model: tip.visible ? chart.lines : []
                StyledText {
                    required property var modelData
                    readonly property var pt: chart.pointAt(modelData.points, tip.at)
                    readonly property bool near: chart.hoverId === modelData.id
                    text: modelData.name + "  " + (pt === null ? "—" : Math.round(pt[1]) + "%" + (pt[3] ? " · " + pt[3] : ""))
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: near ? Font.Bold : Font.Normal
                    color: modelData.color
                    opacity: chart.hoverId === "" || near ? 1 : 0.6
                }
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
