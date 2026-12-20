.pragma library

// ISO dates are calendar days. UTC arithmetic keeps the windows intact across DST changes.
const millisecondsPerDay = 24 * 60 * 60 * 1000;

function dayNumber(date) {
    return Date.parse(date) / millisecondsPerDay;
}

function dayCount(page) {
    const count = dayNumber(page?.end) - dayNumber(page?.start);
    return Number.isInteger(count) && count > 0 ? count : null;
}

function cellsByDay(grid) {
    const cells = new Map();
    for (const page of grid?.pages ?? []) {
        for (const cell of page.cells ?? []) {
            // The grid also draws a dimmed preview of the next period. Use each date once.
            if (cell.date >= page.start && cell.date < page.end)
                cells.set(dayNumber(cell.date), cell);
        }
    }
    return cells;
}

function windowCells(cells, start, end) {
    if (!Number.isInteger(start) || !Number.isInteger(end) || end <= start)
        return [];
    return Array.from({length: end - start}, (_, i) => cells.get(start + i) ?? null);
}

function periodWindow(cells, page, today) {
    return windowCells(cells, dayNumber(page?.start), Math.min(dayNumber(page?.end), today + 1));
}

// Center the usage card's 7×5 grid in the available area; its squares never grow past `cap`.
function gridLayout(width, height, gap, cap = Infinity) {
    const side = Math.max(0, Math.floor(Math.min(cap, (width - gap * 6) / 7, (height - gap * 4) / 5)));
    const gridWidth = side * 7 + gap * 6;
    const gridHeight = side * 5 + gap * 4;
    return {
        side: side,
        gridWidth: gridWidth,
        gridHeight: gridHeight,
        x: Math.max(0, Math.round((width - gridWidth) / 2)),
        y: Math.max(0, Math.round((height - gridHeight) / 2))
    };
}

function isIdle(cell) {
    return cell?.state === "idle" || cell?.state === "empty";
}

function tokenCount(cell) {
    if (isIdle(cell))
        return 0;
    return cell?.state === "used" && isCount(cell.tokens) ? cell.tokens : null;
}

function isCount(value) {
    return Number.isFinite(value) && value >= 0;
}

function totals(cells) {
    const values = cells.map(tokenCount);
    const known = values.filter(value => value !== null);
    return {
        value: known.length ? known.reduce((sum, value) => sum + value, 0) : null,
        partial: known.length < cells.length || cells.some(cell => cell?.partial),
        values: values
    };
}

// The continuous calendar views (wide strip, tall calendar): `weeks` whole weeks ending with the week
// that holds `today`, each week starting on the locale's first day (0 = Sunday, as getUTCDay). →
// { start, days }: day numbers in order, a week of seven at a time; days after today are null.
function calendarDays(today, weeks, firstDay) {
    if (!Number.isInteger(today) || !(weeks > 0))
        return {start: null, days: []};
    const weekday = new Date(today * millisecondsPerDay).getUTCDay();
    const weekStart = today - ((weekday - firstDay + 7) % 7);
    const start = weekStart - 7 * (weeks - 1);
    return {
        start: start,
        days: Array.from({length: weeks * 7}, (_, i) => start + i <= today ? start + i : null)
    };
}

// The square side for a view: what fits `count` squares across `room`, never above `cap`
function fitSide(room, count, gap, cap) {
    return Math.max(0, Math.floor(Math.min(cap, (room - gap * (count - 1)) / count)));
}
