// Adapted from DankMaterialShell Common/GridLayout.js, Modules/DDash/utils/widgets.js and
// Modules/DDash/utils/options.js (MIT).
// DankMaterialShell: Copyright (c) 2025 Avenge Media LLC, MIT License.
//
// Copied rather than imported: Dux's own files import these by paths relative to their own folder,
// which do not resolve from a plugin. The packing and option functions are Dux's, unchanged. What is
// kotaBar's own: a card's id is an instance id ("limit#3"), so one type can be placed many times;
// the type part ("limit") finds the card's definition (component, sizes, options), the whole id
// keys its place in the layout, its selection and its option values.
.pragma library

// The panel's tabs, in their default order, and each tab's icon (Dux's DNavigationBar destinations)
// Dux's DashMetrics.maximumGridColumns and maximumCardRows: no saved card sits beyond these.
var MAX_COLUMNS = 8;
var MAX_ROWS = 64;

var TAB_IDS = ["pano", "limit", "agent", "usage", "support"];
var TAB_ICONS = {
    "pano": "dashboard",
    "limit": "speed",
    "agent": "smart_toy",
    "usage": "calendar_view_month",
    "support": "favorite"
};
var TAB_POSITIONS = ["auto", "left", "right", "bottom", "center"];

var LAYOUT_KEYS = ["id", "w", "h", "col", "row"];

// ---------- instance ids ----------

function typeOf(instanceId) {
    const s = String(instanceId || "");
    const i = s.indexOf("#");
    return i < 0 ? s : s.slice(0, i);
}

// The first free "type#n" among the items (n from 1)
function newInstanceId(type, items) {
    const used = {};
    for (const item of items || [])
        if (item && typeof item.id === "string")
            used[item.id] = true;
    let n = 1;
    while (used[type + "#" + n])
        n++;
    return type + "#" + n;
}

function specFor(definitions, instanceId) {
    const type = typeOf(instanceId);
    return (definitions || []).find(d => d.type === type) || null;
}

// ---------- options (Modules/DDash/utils/options.js) ----------

function optionValue(spec, stored) {
    switch (spec.type) {
    case "toggle":
        return typeof stored === "boolean" ? stored : spec.def;
    case "choice":
        // kotaBar: a choice whose list comes from live data (accounts) keeps a stored value it does
        // not list right now (data not loaded yet or account turned off).
        if (spec.dynamic === true && typeof stored === "string")
            return stored;
        return spec.choices.some(c => c.value === stored) ? stored : spec.def;
    case "number":
    case "slider":
        if (!Number.isFinite(stored))
            return spec.def;
        return Math.max(spec.min, Math.min(spec.max, stored));
    }
    return spec.def;
}

// ---------- widgets (Modules/DDash/utils/widgets.js) ----------

function optionSpecs(spec) {
    return (spec && Array.isArray(spec.options) ? spec.options : []).filter(option => option && typeof option.key === "string" && !LAYOUT_KEYS.includes(option.key));
}

// Saved items (null: the definitions' default layout, one instance of each) made whole: sizes clamped
// to the type's bounds, every option resolved. An item whose type the tab does not allow is kept as
// it is (and not drawn), as Dux keeps a widget whose definition is gone.
function resolve(definitions, saved) {
    const source = Array.isArray(saved) ? saved : (definitions || []).filter(d => d.enabled !== false).map(d => ({
                "id": d.type + "#1"
            }));
    const seen = Object.create(null);
    return source.filter(item => {
        if (!item || typeof item.id !== "string" || seen[item.id] || typeOf(item.id) === "support")
            return false;
        seen[item.id] = true;
        return true;
    }).map(item => {
        const spec = specFor(definitions, item.id);
        if (!spec)
            return item;
        const widget = {
            "id": item.id,
            "w": dimension(item.w, spec.minW, spec.maxW, spec.w),
            "h": dimension(item.h, spec.minH, spec.maxH, spec.h)
        };
        for (const option of optionSpecs(spec))
            widget[option.key] = optionValue(option, item[option.key]);
        // kotaBar's own: a stored place far outside any panel (a damaged save) is dropped and the card
        // placed anew, instead of opening a gap of thousands of rows above it.
        if (Number.isInteger(item.col) && Number.isInteger(item.row) && item.col >= 0 && item.row >= 0
                && item.col < MAX_COLUMNS && item.row < MAX_ROWS) {
            widget.col = item.col;
            widget.row = item.row;
        }
        return widget;
    });
}

// ---------- grid layout (Common/GridLayout.js) ----------

function packCells(cards, order, columns, isAvailable, step = 1, gravity = false) {
    const steps = Math.round(columns / step);
    const cells = [];
    const taken = [];
    let rows = 0;

    for (let p = 0; p < order.length; p++) {
        const sourceIndex = order[p];
        const card = cards[sourceIndex];
        if (!card)
            continue;
        if (isAvailable && !isAvailable(card.id)) {
            cells[sourceIndex] = null;
            continue;
        }

        const w = Math.max(1, Math.min(steps, Math.round((card.w || 1) / step)));
        const h = Math.max(1, Math.round((card.h || 1) / step));
        const cell = positioned(card) ? settle(taken, Math.max(0, Math.min(steps - w, Math.round(card.col / step))), Math.max(0, Math.round(card.row / step)), w, h) : firstFit(taken, steps, w, h);
        taken.push(cell);
        cells[sourceIndex] = cell;
    }

    if (gravity)
        compact(taken);
    for (let i = 0; i < cells.length; i++) {
        const cell = cells[i];
        if (!cell)
            continue;
        rows = Math.max(rows, cell.y + cell.h);
        cells[i] = {
            "col": cell.x * step,
            "row": cell.y * step,
            "cols": cell.w * step,
            "rows": cell.h * step
        };
    }

    return {
        "cells": cells,
        "rows": rows * step
    };
}

function compact(taken) {
    const ordered = taken.slice().sort((a, b) => a.y - b.y || a.x - b.x);
    for (const cell of ordered) {
        const others = taken.filter(other => other !== cell);
        while (cell.y > 0 && !overlaps(others, cell.x, cell.y - 1, cell.w, cell.h))
            cell.y--;
    }
}

function positioned(card) {
    return Number.isFinite(card.col) && Number.isFinite(card.row);
}

function overlaps(taken, x, y, w, h) {
    return taken.some(cell => x < cell.x + cell.w && cell.x < x + w && y < cell.y + cell.h && cell.y < y + h);
}

function settle(taken, x, y, w, h) {
    while (overlaps(taken, x, y, w, h))
        y++;
    return {
        "x": x,
        "y": y,
        "w": w,
        "h": h
    };
}

function firstFit(taken, steps, w, h) {
    const ceiling = taken.reduce((top, cell) => Math.max(top, cell.y + cell.h), 0);
    for (let y = 0; y < ceiling; y++) {
        for (let x = 0; x + w <= steps; x++) {
            if (!overlaps(taken, x, y, w, h))
                return {
                    "x": x,
                    "y": y,
                    "w": w,
                    "h": h
                };
        }
    }
    return {
        "x": 0,
        "y": ceiling,
        "w": w,
        "h": h
    };
}

function packCards(cards, order, columns, width, gap, rowUnit, mirror, isAvailable, step = 1, gravity = false) {
    const packed = packCells(cards, order, columns, isAvailable, step, gravity);
    const layout = {
        "slots": [],
        "rows": packed.rows,
        "totalHeight": packed.rows > 0 ? packed.rows * rowUnit + (packed.rows - 1) * gap : 0,
        "columns": columns,
        "width": width,
        "colW": (width - gap * (columns - 1)) / columns,
        "rowUnit": rowUnit,
        "gap": gap,
        "step": step,
        "mirror": mirror
    };
    layout.slots = packed.cells.map(cell => cell ? Object.assign(slotRect(layout, cell.col, cell.row, cell.cols, cell.rows), cell) : null);
    return layout;
}

function slotRect(layout, col, row, cols, rows) {
    const px = col * (layout.colW + layout.gap);
    const pw = cols * layout.colW + (cols - 1) * layout.gap;
    return {
        "x": layout.mirror ? layout.width - px - pw : px,
        "y": row * (layout.rowUnit + layout.gap),
        "w": pw,
        "h": rows * layout.rowUnit + (rows - 1) * layout.gap
    };
}

function rowLimit(cards, order, columns, rows, isAvailable) {
    return Math.max(rows, packCells(cards, order, columns, isAvailable).rows);
}

function fitWithin(cards, order, columns, limit, index, want, min, isAvailable) {
    let best = null;
    for (let w = Math.min(columns, want.w); w >= min.w; w--) {
        for (let h = want.h; h >= min.h; h--) {
            const trial = cards.slice();
            trial[index] = Object.assign({}, cards[index], {
                "w": w,
                "h": h
            });
            if (packCells(trial, order, columns, isAvailable).rows > limit)
                continue;
            const distance = want.w - w + want.h - h;
            const better = !best || distance < best.distance || (distance === best.distance && w * h > best.w * best.h);
            if (better)
                best = {
                    "w": w,
                    "h": h,
                    "distance": distance
                };
            break;
        }
    }
    return best ? {
        "w": best.w,
        "h": best.h
    } : null;
}

function fitResize(cards, order, columns, rows, index, want, min, isAvailable) {
    const limit = rowLimit(cards, order, columns, rows, isAvailable);
    return fitWithin(cards, order, columns, limit, index, want, min, isAvailable);
}

// kotaBar's own: Dux's preview places the resized card first, so the fit is checked in that order too.
function fitResizeFirst(cards, order, columns, rows, index, want, min, isAvailable) {
    const first = [index].concat(order.filter(i => i !== index));
    return fitResize(cards, first, columns, rows, index, want, min, isAvailable);
}

function fitNewCard(cards, columns, rows, id, want, min, isAvailable) {
    const order = cards.map((card, i) => i);
    const limit = rowLimit(cards, order, columns, rows, isAvailable);
    const trial = cards.concat([
        {
            "id": id,
            "w": want.w,
            "h": want.h
        }
    ]);
    return fitWithin(trial, order.concat([cards.length]), columns, limit, cards.length, want, min, isAvailable);
}

function neighborInDirection(rects, index, direction) {
    const from = rects[index];
    let best = -1;
    let bestScore = Infinity;
    rects.forEach((rect, i) => {
        if (i === index)
            return;
        const score = directionalScore(from, rect, direction);
        if (score >= bestScore)
            return;
        bestScore = score;
        best = i;
    });
    return best;
}

function directionalScore(from, to, direction) {
    switch (direction) {
    case "left":
        return axisScore(from.x - (to.x + to.w), crossGap(from.y, from.h, to.y, to.h));
    case "right":
        return axisScore(to.x - (from.x + from.w), crossGap(from.y, from.h, to.y, to.h));
    case "up":
        return axisScore(from.y - (to.y + to.h), crossGap(from.x, from.w, to.x, to.w));
    case "down":
        return axisScore(to.y - (from.y + from.h), crossGap(from.x, from.w, to.x, to.w));
    }
    return Infinity;
}

function axisScore(gap, cross) {
    return gap < 0 ? Infinity : gap + cross * 2;
}

function crossGap(a, aSize, b, bSize) {
    return Math.max(0, b - (a + aSize), a - (b + bSize));
}

function dimension(value, minimum, maximum, fallback, step = 1) {
    const min = minimum ?? 1;
    const max = Math.max(min, maximum ?? fallback ?? min);
    return Math.max(min, Math.min(max, typeof value === "number" && Number.isInteger(value / step) ? value : (fallback ?? min)));
}
