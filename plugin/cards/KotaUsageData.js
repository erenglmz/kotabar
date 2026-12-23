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

// Whole-pixel columns that end exactly (or nearly) at the right edge of `room`, so the squares line up
// with the card's title on the left and its edge on the right: a gap up to 2 px wider or squares up to
// 4 px narrower than asked. `count` 0: as many columns as fit. `rows` of them must fit in `height`.
// → { side, gap, rowGap, count }
function fillColumns(room, side, gap, count, rows = 0, height = 0) {
    let best = null, bestScore = Infinity;
    for (let g = gap; g <= gap + 2; g++) {
        for (let s = side; s > 0 && s >= side - 4; s--) {
            const n = count || Math.floor((room + g) / (s + g));
            const left = room - (n * s + (n - 1) * g);
            if (n < 1 || left < 0 || (rows && rows * s + (rows - 1) * gap > height))
                continue;
            const score = left * 2 + (side - s) + (g - gap) / 2;
            if (score < bestScore) {
                // The rows keep the same gap where the height has room for it
                const rowGap = rows > 1 ? Math.max(gap, Math.min(g, Math.floor((height - rows * s) / (rows - 1)))) : g;
                best = {side: s, gap: g, rowGap: rowGap, count: n};
                bestScore = score;
            }
        }
    }
    return best ?? {side: 0, gap: gap, rowGap: gap, count: 0};
}

// The whole-pixel left edge of a column when `count` of them go from edge to edge: the few pixels
// fillColumns leaves over are spread between the columns
function columnX(column, count, side, room) {
    return count > 1 ? Math.round(column * (room - side) / (count - 1)) : 0;
}

// Where the months begin in a strip of weeks starting on day number `start`: [{ week, day }], the week
// that holds the month's first day and that day's number. The strip's own first month is named at its
// first week when the next one leaves room for the word (`space` weeks).
function monthStarts(start, weeks, space) {
    if (!Number.isInteger(start))
        return [];
    const out = [];
    for (let i = 0; i < weeks * 7; i++) {
        if (new Date((start + i) * millisecondsPerDay).getUTCDate() === 1)
            out.push({week: Math.floor(i / 7), day: start + i});
    }
    if (!out.length || out[0].week >= space)
        out.unshift({week: 0, day: start});
    return out.filter(m => m.week + space <= weeks);
}

// The square side for a view: what fits `count` squares across `room`, never above `cap`
function fitSide(room, count, gap, cap) {
    return Math.max(0, Math.floor(Math.min(cap, (room - gap * (count - 1)) / count)));
}
