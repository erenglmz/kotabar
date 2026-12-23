// Bar and label rules that need no shell, kept here so they can be tested with Node.
.pragma library

// The weekly window past the critical threshold whose reset is still ahead: { window, t } with t the
// reset time in ms, or null. An unknown or withheld (offline) percentage, a stale measurement, a
// missing reset time or a reset that has already passed all return null: the bar then shows the
// percentages as before. With several such windows the one that resets last wins, since it keeps
// the limit closed longest.
function criticalWeekly(p, now, critAt) {
    if (!p || !p.windows)
        return null;
    let best = null;
    for (const w of p.windows) {
        if (!w || w.id !== "weekly" || w.offline || w.reset_passed || w.not_started)
            continue;
        if (typeof w.percent !== "number" || !(w.percent >= critAt))
            continue;
        if (w.stale === undefined ? p.stale : w.stale)
            continue;
        const t = Date.parse(w.resets_at);
        if (!(t > now))
            continue;
        if (!best || t > best.t)
            best = { "window": w, "t": t };
    }
    return best;
}

// Time left until resetMs in at most two units: past a day [days, hours], past an hour
// [hours, minutes], else [minutes]. Minutes round up, so a reset still ahead never reads 0.
function leftParts(resetMs, now) {
    let m = Math.max(0, Math.ceil((resetMs - now) / 60000));
    const d = Math.floor(m / 1440);
    m -= d * 1440;
    const h = Math.floor(m / 60);
    m -= h * 60;
    if (d > 0)
        return [{ "unit": "d", "value": d }, { "unit": "h", "value": h }];
    if (h > 0)
        return [{ "unit": "h", "value": h }, { "unit": "m", "value": m }];
    return [{ "unit": "m", "value": m }];
}

// The account an entry of the state's provider list belongs to (older states carry no account).
function accountKey(p) {
    return p && p.account ? p.account.id : (p ? p.id : "");
}

// An account nobody has used: its 5-hour and weekly windows are each at 0% (as the bar rounds it) or
// have no value. An offline window is not unused: its value exists, it is only withheld, and the bar
// shows it as a dash.
function isUnused(p) {
    if (!p || !p.windows)
        return true;
    for (const w of p.windows) {
        if (!w || (w.id !== "session" && w.id !== "weekly"))
            continue;
        if (w.offline)
            return false;
        if (typeof w.percent === "number" && Math.round(w.percent) > 0)
            return false;
    }
    return true;
}

// Does the user's bar choice keep this account off the bar? `hiddenIds` are the accounts switched
// off in the settings (anything but a list of strings counts as none); `hideUnused` hides an unused
// account unless one of its agents is running (`busy`).
function hiddenFromBar(p, hiddenIds, hideUnused, busy) {
    if (!p)
        return true;
    if (Array.isArray(hiddenIds) && hiddenIds.indexOf(accountKey(p)) >= 0)
        return true;
    return hideUnused === true && !busy && isUnused(p);
}

// The saved list of accounts switched off on the bar, cleaned: strings only, each once.
function cleanHiddenIds(value) {
    if (!Array.isArray(value))
        return [];
    return value.filter((id, i) => typeof id === "string" && id !== "" && value.indexOf(id) === i);
}

// Short marks that tell the accounts of one provider apart on the bar: each name's first letter;
// where two names start alike, the shortest start (up to three letters) that tells them all apart;
// names that still match get their first letter and their place in the list ("C1", "C2").
function accountMarks(names) {
    const letters = names.map(n => Array.from(String(n === null || n === undefined ? "" : n).trim()));
    const upper = s => s.charAt(0).toUpperCase() + s.slice(1);
    for (let len = 1; len <= 3; len++) {
        const marks = letters.map(l => upper(l.slice(0, len).join("")));
        if (new Set(marks).size === marks.length)
            return marks;
    }
    return letters.map((l, i) => upper(l.slice(0, 1).join("")) + (i + 1));
}

// A subscription plan as its name: the logins give a lowercase id ("max", "plus"), the interface
// shows it capitalized ("Max", "Plus"). Anything that is not a non-empty string gives "".
function planName(plan) {
    if (typeof plan !== "string" || plan.trim() === "")
        return "";
    const p = plan.trim();
    return p.charAt(0).toUpperCase() + p.slice(1);
}

// The share of a window's time that has passed at `nowMs` (0…1), or -1 when its span is not known
function passedShare(w, nowMs) {
    if (!w || w.reset_passed || w.not_started)
        return -1;
    const end = Date.parse(w.resets_at), span = w.window_seconds * 1000;
    if (!(span > 0) || isNaN(end))
        return -1;
    return Math.max(0, Math.min(1, 1 - (end - nowMs) / span));
}

// A window's pace: "up" when its use runs at least `margin` points ahead of the share of the window
// that had passed when it was measured, "down" when it runs that far behind, else "". The time is
// the measurement's own (the window's measured_at, else the provider's), never now: an old reading
// is not compared with the clock. A withheld, estimated, stale or not yet started window, or one
// without a known span, has no pace.
function pace(w, p, margin) {
    if (!w || w.offline || w.reset_passed || w.not_started || typeof w.percent !== "number")
        return "";
    if (w.stale === undefined ? p && p.stale : w.stale)
        return "";
    const end = Date.parse(w.resets_at), at = Date.parse(w.measured_at || (p && p.measured_at) || "");
    const span = w.window_seconds * 1000;
    if (!(span > 0) || isNaN(end) || isNaN(at))
        return "";
    const passed = Math.max(0, Math.min(100, (at - (end - span)) / span * 100));
    const ahead = w.percent - passed;
    return ahead >= margin ? "up" : ahead <= -margin ? "down" : "";
}
