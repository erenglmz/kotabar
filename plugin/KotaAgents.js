// The agent canvas's layout: where each agent of the forest stands. No shell needed, so it can be
// tested with Node. Units are grid cells: a column holds one agent, a row one level.
.pragma library

function active(n) {
    return n.status === "running" || n.status === "waiting";
}

// An idle session whose workers run is still their orchestrator: it stays above them
function runsBelow(n) {
    return (n.children || []).some(k => active(k) || runsBelow(k));
}

// The agents shown, as trees of { node, children }. A child of a hidden agent starts a tree of its own.
function forest(tree) {
    const roots = [];
    function collect(children, siblings) {
        for (const n of children || []) {
            if (active(n) || (n.status === "idle" && runsBelow(n))) {
                const entry = { "node": n, "children": [] };
                siblings.push(entry);
                collect(n.children, entry.children);
            } else {
                collect(n.children, roots);
            }
        }
    }
    collect(tree, roots);
    return roots;
}

// One tree on its own cells: { nodes: [{node, col, row}], branches: [{parent, rows: [[child...]...]}],
// cols, rows }. Leaves take consecutive columns and a parent sits over the middle of its children. More
// than `wrap` children without children of their own stand in several rows of `wrap` (an even count, so
// the line down to the lower rows passes between two agents).
function placeTree(entry, wrap) {
    const nodes = [], branches = [];
    let next = 0, rows = 0;
    function put(e, col, row) {
        const me = { "node": e.node, "col": col, "row": row };
        nodes.push(me);
        rows = Math.max(rows, row + 1);
        return me;
    }
    function place(e, row) {
        const kids = e.children;
        if (kids.length === 0)
            return put(e, next++, row);
        const lines = [];
        let middle;
        if (kids.length > wrap && kids.every(k => k.children.length === 0)) {
            const start = next;
            next += wrap;
            middle = start + (wrap - 1) / 2;
            for (let i = 0; i < kids.length; i += wrap) {
                const line = kids.slice(i, i + wrap);
                const first = start + (wrap - line.length) / 2;
                lines.push(line.map((k, j) => put(k, first + j, row + 1 + lines.length)));
            }
        } else {
            const line = kids.map(k => place(k, row + 1));
            lines.push(line);
            middle = (line[0].col + line[line.length - 1].col) / 2;
        }
        const me = put(e, middle, row);
        branches.push({ "parent": me, "rows": lines });
        return me;
    }
    place(entry, 0);
    return { "nodes": nodes, "branches": branches, "cols": next, "rows": rows };
}

// Trees side by side, on a new line when the next one would pass `limit` columns; each line is
// centred under the widest one.
function packTrees(trees, limit) {
    const lines = [];
    let line = null;
    for (const t of trees) {
        if (!line || line.cols + t.cols > limit) {
            line = { "trees": [], "cols": 0, "rows": 0 };
            lines.push(line);
        }
        line.trees.push(t);
        line.cols += t.cols;
        line.rows = Math.max(line.rows, t.rows);
    }
    const cols = Math.max(1, ...lines.map(l => l.cols));
    const nodes = [], branches = [];
    let top = 0;
    for (const l of lines) {
        let left = (cols - l.cols) / 2;
        for (const t of l.trees) {
            for (const n of t.nodes) {
                n.col += left;
                n.row += top;
                nodes.push(n);
            }
            branches.push(...t.branches);
            left += t.cols;
        }
        top += l.rows;
    }
    return { "nodes": nodes, "branches": branches, "cols": cols, "rows": Math.max(1, top) };
}

// The arrangement that shows the agents largest in width × height with cells of cellW × cellH: every
// useful line width is tried, with wide groups whole and wrapped; of equally large ones the first (the
// widest) stays.
function layout(tree, width, height, cellW, cellH) {
    const roots = forest(tree);
    if (roots.length === 0)
        return { "nodes": [], "branches": [], "cols": 1, "rows": 1 };
    // Each tree's widths, from its groups in one row to rows of two
    const wraps = [Infinity, 8, 6, 4, 2];
    const widths = roots.map(r => wraps.map(w => placeTree(r, w).cols));
    let best = null, bestScale = -1;
    // Every tree as wide as it likes up to `most` columns, so only the groups that need it wrap
    for (const most of Array.from(new Set([].concat(...widths))).sort((a, b) => b - a)) {
        const chosen = widths.map(list => {
            const i = list.findIndex(c => c <= most);
            return i < 0 ? list.length - 1 : i;
        });
        const sizes = widths.map((list, i) => list[chosen[i]]);
        const total = sizes.reduce((sum, c) => sum + c, 0);
        for (let limit = total; limit >= Math.max(...sizes); limit--) {
            const packed = packTrees(roots.map((r, i) => placeTree(r, wraps[chosen[i]])), limit);
            const scale = Math.min(1, width / (packed.cols * cellW), height / (packed.rows * cellH));
            if (scale > bestScale + 0.001) {
                best = packed;
                bestScale = scale;
            }
        }
    }
    return best;
}

// The tree as the list's rows: [{ node, depth, last, rails }]. `last` marks the last child of its
// parent; `rails` says for each level above whether that level's line goes on past this row.
function rows(nodes, depth, rails) {
    const out = [];
    const list = nodes || [];
    list.forEach((n, i) => {
        const last = i === list.length - 1;
        out.push({ "node": n, "depth": depth, "last": last, "rails": rails });
        out.push(...rows(n.children, depth + 1, depth > 0 ? rails.concat([!last]) : rails));
    });
    return out;
}

// How many running and recently finished agents a card's list holds in `room` px: a row takes `step`,
// the finished ones a label of `label`. When not all fit, `more` is kept for the line that counts the rest.
function fitRows(room, step, label, more, running, finished) {
    if (!(step > 0))
        return {"running": 0, "done": 0};
    if (running * step + (finished > 0 ? label + finished * step : 0) <= room)
        return {"running": running, "done": finished};
    const left = room - more;
    const shown = Math.min(running, Math.max(0, Math.floor(left / step)));
    return {
        "running": shown,
        "done": Math.min(finished, Math.max(0, Math.floor((left - shown * step - label) / step)))
    };
}
