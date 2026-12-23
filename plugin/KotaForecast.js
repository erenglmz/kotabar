.pragma library

// "Will it last?": where a limit window is heading, from its own recent measurements.
//
// The speed is what was really used, never a guess about habits. The answer is an estimate and is always
// shown with "~"; without enough measurements there is none. Checked against a month of real windows: a
// burst usually calms down, so the last hour's speed alone cried wolf most of the time. "Runs out" therefore
// also needs half the window used and the window's whole average to agree; anything less certain is "close".

// Seconds of the window looked back on, by window length: an hour of a 5-hour window, two days of a week
// (days and nights both count).
function lookback(length) {
    return length <= 86400 ? length / 5 : length * 2 / 7;
}

// A long window's first days say little about the rest: a busy first day is not a busy week. Until the whole
// stretch has been measured there is no answer, unless half the window is already used.
function tooEarly(length, measured, percent) {
    return length > 86400 && percent < 50 && measured < lookback(length) * 0.99;
}

// → { state, at, percent }, and early: true when it is "unknown" only because a long window has just begun
//   "full"     the window is at its limit; at: when it resets
//   "runsOut"  it reaches 100% before the reset at this speed; at: when (epoch seconds)
//   "close"    it might, or would end nearly full; percent: what it would stand at when it resets
//   "lasts"    it does not; percent as above
//   "unknown"  no fresh reading, or too short a stretch measured to tell a speed
// `points` are the window's own measurements [[t, percent, resets_at, source], ...] in time order (only
// those of the current window, KotaCards.currentWindowPoints); the window's own reading is the last one.
function forecast(win, provider, points, now) {
    const unknown = {"state": "unknown", "at": NaN, "percent": NaN};
    if (!win || win.offline || win.reset_passed || win.not_started || typeof win.percent !== "number")
        return unknown;
    if (win.stale === undefined ? provider && provider.stale : win.stale)
        return unknown;
    const reset = Date.parse(win.resets_at) / 1000;
    const at = Date.parse(win.measured_at || (provider && provider.measured_at) || "") / 1000;
    const length = win.window_seconds;
    if (!(length > 0) || isNaN(reset) || isNaN(at) || reset <= now)
        return unknown;
    if (win.percent >= 100)
        return {"state": "full", "at": reset, "percent": 100};
    const from = at - lookback(length), start = reset - length;
    // The reading the stretch starts from: the last one before it, for its value held until the next;
    // the window's own start (0%) where the stretch reaches back past it; else the first one there is.
    let base = null;
    if (start >= from) {
        base = [start, 0];
    } else {
        for (const pt of points || []) {
            if (pt[0] <= from)
                base = [from, pt[1]];
            else if (base === null)
                base = pt;
            else
                break;
        }
    }
    if (base === null || at - base[0] < lookback(length) / 4)
        return Object.assign({"early": length > 86400 && start >= from}, unknown);
    if (tooEarly(length, at - base[0], win.percent))
        return Object.assign({"early": true}, unknown);
    const speed = Math.max(0, win.percent - base[1]) / (at - base[0]);
    const average = win.percent / Math.max(1, at - start);
    const sure = Math.min(speed, average);
    const full = sure > 0 ? at + (100 - win.percent) / sure : Infinity;
    if (win.percent >= 50 && full < reset)
        return {"state": "runsOut", "at": Math.max(now, full), "percent": 100};
    const percent = Math.min(100, win.percent + speed * (reset - at));
    return {"state": percent >= CLOSE ? "close" : "lasts", "at": reset, "percent": percent};
}

var CLOSE = 90;
var ORDER = ["full", "runsOut", "close", "lasts", "unknown"];

// The one to worry about first: the worst answer; of two alike the sooner to run out, or the fuller
function worst(forecasts) {
    return forecasts.reduce((a, b) => {
        if (!a)
            return b;
        const d = ORDER.indexOf(a.state) - ORDER.indexOf(b.state);
        if (d !== 0)
            return d < 0 ? a : b;
        return (a.state === "runsOut" ? b.at < a.at : b.percent > a.percent) ? b : a;
    }, null);
}

// The estimate is off by about ten points on average, so it is told in tens; never less than what is used
function rounded(percent, used) {
    return Math.max(Math.round(percent / 10) * 10, Math.floor(used));
}
