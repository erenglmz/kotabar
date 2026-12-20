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

// Where the usage card's 7×5 grid and its period figures go inside a width × height area. The squares
// are as large as the area allows. A wide area leaves room beside the grid and a tall one below it:
// the figures go there ("right" / "bottom"), or nowhere ("") when the room is smaller than
// figuresWidth / figuresHeight, and the grid is then centered.
function gridLayout(width, height, gap, figuresGap, figuresWidth, figuresHeight) {
    const side = Math.max(0, Math.floor(Math.min((width - gap * 6) / 7, (height - gap * 4) / 5)));
    const gridWidth = side * 7 + gap * 6;
    const gridHeight = side * 5 + gap * 4;
    const figures = side === 0 ? ""
        : width - gridWidth - figuresGap >= figuresWidth ? "right"
        : height - gridHeight - figuresGap >= figuresHeight ? "bottom" : "";
    return {
        side: side,
        gridWidth: gridWidth,
        gridHeight: gridHeight,
        figures: figures,
        x: figures === "right" ? 0 : Math.max(0, Math.round((width - gridWidth) / 2)),
        y: figures === "bottom" ? 0 : Math.max(0, Math.round((height - gridHeight) / 2))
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
