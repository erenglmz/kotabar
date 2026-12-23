.pragma library

// What is worth a desktop notification, decided from one helper state to the next (KotaDaemon.qml).
// Every kind is off until it is turned on in the settings. Nothing is told twice, and what was already
// so when the shell started is not news.

var HIGH = 90;              // percent, the same line the panel draws in the error color
// An approval given at once is not worth interrupting for
var WAIT_SECONDS = 8;
var SAME_RESET = 300;       // reset times this close (s) belong to the same window

function collect(nodes, out) {
    for (const n of nodes || []) {
        out.push(n);
        collect(n.children, out);
    }
    return out;
}

// → { memory, events, pending }. `memory` is what step() returned last time (null at first); `pending`
// says an agent began to wait but not yet for WAIT_SECONDS: call again soon. Events:
//   { kind: "waiting", node }   an agent has been waiting for the user
//   { kind: "high", provider, win }    a window passed HIGH percent
//   { kind: "reset", provider, win }   a window that had passed it started over
// Turned-off kinds are filtered by the caller; the memory follows them all, so turning one on later
// brings no old news.
function step(memory, state, now) {
    const first = !memory;
    const old = memory || {"waiting": {}, "windows": {}};
    const next = {"waiting": {}, "windows": Object.assign({}, old.windows)};
    const events = [];
    let pending = false;

    // While the helper is down nobody knows the agents: what was known is kept
    if (!state || !state.agents) {
        next.waiting = old.waiting;
    } else {
        for (const n of collect(state.agents.tree, [])) {
            if (n.status !== "waiting" || !n.id)
                continue;
            const was = old.waiting[n.id] || {"since": now, "told": first};
            const due = !was.told && now - was.since >= WAIT_SECONDS;
            if (due)
                events.push({"kind": "waiting", "node": n});
            next.waiting[n.id] = {"since": was.since, "told": was.told || due};
            pending = pending || !(was.told || due);
        }
    }

    for (const p of (state && state.providers) || []) {
        for (const w of p.windows || []) {
            const key = (p.account ? p.account.id : p.id) + "/" + w.id;
            const was = old.windows[key];
            const reset = Date.parse(w.resets_at) / 1000;
            const passed = !!w.reset_passed || reset <= now;
            const fresh = !w.offline && !w.stale && typeof w.percent === "number";
            if (was && was.high && (passed || (fresh && w.percent < HIGH
                    && (isNaN(reset) || Math.abs(reset - was.reset) > SAME_RESET || w.percent < HIGH / 2)))) {
                events.push({"kind": "reset", "provider": p, "win": w});
                next.windows[key] = {"high": false, "reset": reset};
            } else if (fresh && !passed && w.percent >= HIGH) {
                if (was && !was.high)
                    events.push({"kind": "high", "provider": p, "win": w});
                next.windows[key] = {"high": true, "reset": reset};
            } else if (!was && fresh) {
                next.windows[key] = {"high": false, "reset": reset};
            }
        }
    }
    return {"memory": next, "events": events, "pending": pending};
}

// Notification bodies may be read as markup; an agent's name is only text
function plain(text) {
    return String(text === null || text === undefined ? "" : text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}
