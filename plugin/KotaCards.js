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

// Dux's DashMetrics.maximumGridColumns and maximumCardRows: no saved card sits beyond these.
var MAX_COLUMNS = 8;
var MAX_ROWS = 64;

// ---------- tabs ----------
// The panel always has the Pano (its icon fixed, never removed). Any other tab is the user's own: added
// with "+", named by the user, its icon chosen from TAB_ICON_CHOICES; it takes every card type.
var PANO = "pano";
var PANO_ICON = "dashboard";
var TAB_ICON_CHOICES = ["speed", "smart_toy", "calendar_view_month", "show_chart", "account_tree",
                        "favorite", "star", "bolt", "local_fire_department", "rocket_launch", "code", "pets"];
var TAB_NAME_MAX = 24;
var MAX_TABS = 6;

// Saved "tabs" → [{ id: "t<n>", name, icon }]: anything else (the old fixed tabs, damaged entries,
// duplicates) is dropped; a name is trimmed and cut to TAB_NAME_MAX; an unknown icon becomes a star.
function normalizeTabs(saved) {
    const out = [];
    for (const t of Array.isArray(saved) ? saved : []) {
        if (!t || typeof t.id !== "string" || !/^t[0-9]+$/.test(t.id) || out.some(o => o.id === t.id))
            continue;
        if (out.length >= MAX_TABS - 1)
            break;
        out.push({
            "id": t.id,
            "name": typeof t.name === "string" ? t.name.trim().slice(0, TAB_NAME_MAX) : "",
            "icon": TAB_ICON_CHOICES.indexOf(t.icon) >= 0 ? t.icon : "star"
        });
    }
    return out;
}

// The first free "t<n>" (n from 1)
function newTabId(tabs) {
    let n = 1;
    while ((tabs || []).some(t => t.id === "t" + n))
        n++;
    return "t" + n;
}

// Every tab id the panel shows, the Pano first
function tabIds(tabs) {
    return [PANO].concat(normalizeTabs(tabs).map(t => t.id));
}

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
// to the type's bounds, every option resolved. Items whose types are unavailable are skipped.
function resolve(definitions, saved) {
    const source = Array.isArray(saved) ? saved : (definitions || []).filter(d => d.enabled !== false).map(d => ({
                "id": d.type + "#1"
            }));
    const seen = Object.create(null);
    return source.filter(item => {
        if (!item || typeof item.id !== "string" || seen[item.id] || !specFor(definitions, item.id))
            return false;
        seen[item.id] = true;
        return true;
    }).map(item => {
        const spec = specFor(definitions, item.id);
        const widget = Object.assign({
            "id": item.id
        }, nearestSize(spec, dimension(item.w, spec.minW, spec.maxW, spec.w), dimension(item.h, spec.minH, spec.maxH, spec.h)));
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

// ---------- the add catalog (kotaBar's own) ----------
// A tab holds each card once. A card that shows one account (spec.perAccount) can be placed once per
// account: `accounts` are the values a new card can take, `keyOf` maps a placed card to the value it
// shows. → the new card's first option values, or null when the type cannot be added again.
function newCardOptions(spec, widgets, accounts, keyOf) {
    const placed = (widgets || []).filter(w => typeOf(w.id) === spec.type);
    if (!spec.perAccount)
        return placed.length === 0 ? {} : null;
    const used = placed.map(w => keyOf ? keyOf(w) : w.account);
    const free = (accounts || []).find(value => used.indexOf(value) < 0);
    return free === undefined ? null : {"account": free};
}

// ---------- default layouts (kotaBar's own) ----------
// What a tab shows while it has no saved layout, and the panel size that goes with it. Pure data, so
// it can be tested without QML. Accounts are account ids in the Accounts settings' order.

// The ids in the order of `order` (the helper's account list, as Settings → Accounts shows it); an id
// the list does not hold (not read yet) keeps its place after the listed ones
function inAccountOrder(ids, order) {
    const list = order || [];
    const rank = id => {
        const i = list.indexOf(id);
        return i < 0 ? list.length : i;
    };
    return ids.slice().sort((a, b) => rank(a) - rank(b));
}

// Pano: what is left and who is using it. The first account's limits as bars, the second's as rings (with a
// single account the usage grid takes that place), the agents as a tree and as a list, and the forecast
// and the token total under the list
function panoDefaultLayout(accounts) {
    const first = accounts && accounts.length ? accounts[0] : "";
    return [
        {"id": "limit#1", "w": 3, "h": 2, "col": 0, "row": 0, "account": first},
        accounts && accounts.length > 1 ? {"id": "limit#2", "w": 2, "h": 2, "col": 3, "row": 0, "account": accounts[1]} : {"id": "usage#1", "w": 2, "h": 2, "col": 3, "row": 0},
        {"id": "agents-canvas#1", "w": 5, "h": 3, "col": 0, "row": 2},
        {"id": "agents#1", "w": 3, "h": 4, "col": 5, "row": 0},
        {"id": "forecast#1", "w": 2, "h": 1, "col": 5, "row": 4, "account": first},
        {"id": "usage-total#1", "w": 1, "h": 1, "col": 7, "row": 4}
    ];
}

// The tab's default layout: the Pano's own, a new tab empty
function defaultLayout(tabId, accounts) {
    return tabId === PANO ? panoDefaultLayout(accounts) : [];
}

// The panel size { columns, rows } that goes with the default layout, or null (Dux's own default)
function defaultPanelSize(tabId, accounts) {
    return tabId === PANO ? {"columns": 8, "rows": 5} : null;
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

// kotaBar's own: a type may list the only sizes it looks right in ("sizes": [[w, h], ...]) where the
// bounds alone would also allow, say, a one-column card two rows tall
function sizeAllowed(spec, w, h) {
    return !Array.isArray(spec.sizes) || spec.sizes.some(s => s[0] === w && s[1] === h);
}

// The allowed size nearest to the asked one; of two as near, the smaller
function nearestSize(spec, w, h) {
    if (sizeAllowed(spec, w, h))
        return {"w": w, "h": h};
    const far = s => Math.abs(s[0] - w) + Math.abs(s[1] - h);
    const best = spec.sizes.reduce((a, b) => far(b) < far(a) || (far(b) === far(a) && b[0] * b[1] < a[0] * a[1]) ? b : a);
    return {"w": best[0], "h": best[1]};
}

function fitWithin(cards, order, columns, limit, index, want, min, isAvailable) {
    let best = null;
    for (let w = Math.min(columns, want.w); w >= min.w; w--) {
        for (let h = want.h; h >= min.h; h--) {
            if (!sizeAllowed(min, w, h))
                continue;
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

// ---------- Limit chart view (kotaBar's own) ----------
// Times are epoch seconds. Range indexes follow the chart card: 0 = 5 hours, 1 = 1 week, 2 = 1 month.

// The history points [t, percent, resets_at, source] of the window running now (`length` seconds
// long): each carries its window's reset time, within the few minutes sources round it by. `reset` is
// the latest reading's reset time, NaN when it lacks one: a logged reset still ahead then identifies
// the window.
function currentWindowPoints(points, reset, now, length) {
    return points.filter(pt => {
        if (pt[2] === null || pt[0] < now - length)
            return false;
        return Number.isFinite(reset) ? reset > now && Math.abs(pt[2] - reset) <= 300 : pt[2] > now;
    });
}

// The tightest and widest zoom of each range: 5 hours zooms in to 30 minutes and out to the 5-hour
// window; 1 week to a day and out to the weekly window; 1 month to 3 days and out to 30 days.
var CHART_ZOOM = [[1800, 5 * 3600], [86400, 7 * 86400], [3 * 86400, 30 * 86400]];

// Where a range's view may go: { lo, hi, minSpan, maxSpan }. The view pans only inside [lo, hi]:
// 5 hours and 1 week stay in their current window (defaultView, the card's own view of the range),
// 1 month in the last 30 days (up to the end of the default view, if it reaches past now). The
// default view itself is always allowed, so zooming out and a double click both reach it, also
// when it is wider (several accounts' 5-hour windows) or narrower (a short month log) than the
// range's usual bounds. maxHistory caps the span to the history kotaBar reads.
function chartLimits(rangeIndex, defaultView, now, maxHistory) {
    const zoom = CHART_ZOOM[rangeIndex] || CHART_ZOOM[0];
    const d0 = defaultView && isFinite(defaultView[0]) ? defaultView[0] : now - zoom[1];
    const d1 = defaultView && isFinite(defaultView[1]) && defaultView[1] > d0 ? defaultView[1] : Math.max(now, d0 + zoom[1]);
    let lo = d0, hi = d1;
    if (rangeIndex === 2) {
        lo = Math.min(d0, now - zoom[1]);
        hi = Math.max(d1, now);
    }
    const defaultSpan = d1 - d0;
    const cap = isFinite(maxHistory) && maxHistory > 0 ? maxHistory : Infinity;
    const maxSpan = Math.max(defaultSpan, Math.min(zoom[1], cap, hi - lo));
    return {
        "lo": lo,
        "hi": hi,
        "minSpan": Math.min(zoom[0], defaultSpan),
        "maxSpan": maxSpan
    };
}

// The view [start, end] closest to the asked one that fits the limits: the span is clamped between
// minSpan and maxSpan (around the asked view's middle), then the view is slid back inside [lo, hi].
// A view that is not a pair of finite times falls back to the widest view.
function clampChartView(a, b, limits) {
    const room = limits.hi - limits.lo;
    if (!isFinite(a) || !isFinite(b) || !(b > a))
        return [limits.hi - Math.min(limits.maxSpan, room), limits.hi];
    const span = Math.min(room, Math.max(limits.minSpan, Math.min(limits.maxSpan, b - a)));
    let start = span === b - a ? a : (a + b - span) / 2;
    start = Math.max(limits.lo, Math.min(limits.hi - span, start));
    return [start, start + span];
}
