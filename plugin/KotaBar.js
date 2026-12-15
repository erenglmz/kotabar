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

// A subscription plan as its name: the logins give a lowercase id ("max", "plus"), the interface
// shows it capitalized ("Max", "Plus"). Anything that is not a non-empty string gives "".
function planName(plan) {
    if (typeof plan !== "string" || plan.trim() === "")
        return "";
    const p = plan.trim();
    return p.charAt(0).toUpperCase() + p.slice(1);
}
