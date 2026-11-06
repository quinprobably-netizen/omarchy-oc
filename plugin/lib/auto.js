// Pure helpers for the Auto page (rules, boot apply, watchdog, Keep/Revert
// window). No QML types and no Model.js import: QML's `.import` directive
// would not parse under node, so what needs a profile label takes it as an
// argument. tests/auto.test.js loads this file under node.

// Longest process name the picker shows (a comm is 15 bytes; argv0 can be
// anything, so cap what reaches the layout).
var NAME_MAX = 64

var CONFIRM_OPTIONS = [
  { value: "10", label: "10 s" },
  { value: "20", label: "20 s" },
  { value: "60", label: "60 s" }
]

// Mirrors the clamps in the daemon's "watchdog" request.
var WATCHDOG_BOUNDS = { cpu_max_c: [60, 105], gpu_max_c: [60, 110], seconds: [1, 120] }

var BUILTIN_MATCHERS = [
  { matcher: "steam-game", label: "Any Steam game" },
  { matcher: "gamemode", label: "GameMode games" }
]

function ruleLabel(matcher) {
  if (matcher === null || matcher === undefined) return ""
  var m = String(matcher)
  for (var i = 0; i < BUILTIN_MATCHERS.length; i++) if (BUILTIN_MATCHERS[i].matcher === m) return BUILTIN_MATCHERS[i].label
  if (m.indexOf("process:") === 0) return m.substring(8)
  return m
}

// The rules as the daemon lists them (first match wins), with their index
// for rule-del / rule-set.
function ruleRows(st) {
  var rules = st && st.rules && st.rules.length !== undefined ? st.rules : []
  var out = []
  for (var i = 0; i < rules.length; i++) {
    var r = rules[i] || {}
    out.push({ index: i, matcher: String(r.matcher || ""), label: ruleLabel(r.matcher), profile: String(r.profile || "") })
  }
  return out
}

// What "Add rule" offers: the two built-in matchers, then one entry per
// running program (the daemon's `processes` reply, or null when the daemon
// does not have that request), minus what already has a rule.
function matcherOptions(procs, rules) {
  var taken = {}
  var list = rules && rules.length !== undefined ? rules : []
  for (var i = 0; i < list.length; i++) if (list[i] && list[i].matcher) taken[String(list[i].matcher)] = true
  var out = []
  for (var b = 0; b < BUILTIN_MATCHERS.length; b++) {
    if (!taken[BUILTIN_MATCHERS[b].matcher]) out.push({ matcher: BUILTIN_MATCHERS[b].matcher, label: BUILTIN_MATCHERS[b].label })
  }
  var names = []
  var seen = {}
  var src = procs && typeof procs === "object" && procs.length !== undefined ? procs : []
  for (var p = 0; p < src.length; p++) {
    var n = src[p] && typeof src[p].name === "string" ? src[p].name.trim().substring(0, NAME_MAX) : ""
    if (n === "" || seen[n]) continue
    seen[n] = true
    names.push(n)
  }
  names.sort()
  for (var k = 0; k < names.length; k++) {
    var m = "process:" + names[k]
    if (!taken[m]) out.push({ matcher: m, label: names[k] })
  }
  return out
}

// A Repeater's model must keep its identity across status ticks (every
// tick is a new status object, so the derived arrays are new too), or it
// rebuilds its delegates each second and loses whatever they hold. The
// page replaces a list only when this says the content changed.
function listChanged(prev, next) {
  if (prev === next) return false
  if (!prev || !next) return true
  return JSON.stringify(prev) !== JSON.stringify(next)
}

// ---- Keep/Revert window ---------------------------------------------------

function confirmValue(st) {
  var s = st && st.confirm_seconds !== undefined && st.confirm_seconds !== null ? String(Math.round(Number(st.confirm_seconds))) : ""
  for (var i = 0; i < CONFIRM_OPTIONS.length; i++) if (CONFIRM_OPTIONS[i].value === s) return s
  return ""
}

function confirmSeconds(value) {
  for (var i = 0; i < CONFIRM_OPTIONS.length; i++) if (CONFIRM_OPTIONS[i].value === String(value)) return Number(value)
  return null
}

// ---- watchdog -------------------------------------------------------------

function degrees(v) {
  var n = Number(v)
  return isFinite(n) ? Math.round(n) + "°" : "—"
}

// "→ Stock if CPU ≥ 98° / GPU ≥ 100° for 5 s, or hardware errors". The
// fallback label comes in already neutralised by the caller.
function watchdogLine(wd, fallbackLabel) {
  if (!wd) return ""
  var s = "→ " + String(fallbackLabel || "") + " if CPU ≥ " + degrees(wd.cpu_max_c) + " / GPU ≥ " + degrees(wd.gpu_max_c) +
    " for " + (Number(wd.seconds) || 0) + " s"
  if (wd.on_errors) s += ", or hardware errors"
  return s
}

function watchdogClamp(key, v) {
  var b = WATCHDOG_BOUNDS[key]
  var n = Math.round(Number(v) || 0)
  return b ? Math.max(b[0], Math.min(b[1], n)) : n
}

// A stepper shows what the user asked for until the daemon's status agrees:
// the status arrives once a second, and a held button steps from the shown
// value.
function watchdogShown(edits, wd, key) {
  if (edits && Object.prototype.hasOwnProperty.call(edits, key)) return watchdogClamp(key, edits[key])
  var v = wd ? Number(wd[key]) : NaN
  if (isFinite(v)) return watchdogClamp(key, v)
  var b = WATCHDOG_BOUNDS[key]
  return b ? b[0] : 0
}

// Where the CPU throttles itself: the Tctl limit the SMU reports (or the
// one applied, when the PM table is not readable), else the 8500G's Tjmax.
var CPU_TJMAX_C = 95

function cpuThrottleC(st) {
  var smu = st && st.smu ? st.smu : null
  var lim = smu && smu.limits ? Number(smu.limits.tctl_limit) : NaN
  if (isFinite(lim) && lim > 0) return Math.round(lim)
  var applied = smu && smu.applied ? Number(smu.applied.tctl_c) : NaN
  if (isFinite(applied) && applied > 0) return Math.round(applied)
  return CPU_TJMAX_C
}

// A CPU trip point at or above the throttle point is one the CPU itself
// keeps the temperature under, so the watchdog rarely sees it.
function cpuTripMoot(cpuMaxC, throttleC) {
  var trip = Number(cpuMaxC), t = Number(throttleC)
  return isFinite(trip) && isFinite(t) && t > 0 && trip >= t
}

// The CPU stepper's top: the throttle point, within the daemon's bounds. A
// trip point above it can never fire (the CPU holds its temperature
// there); one at it fires on sustained throttling.
function cpuTripMax(st) {
  var b = WATCHDOG_BOUNDS.cpu_max_c
  return Math.max(b[0], Math.min(b[1], cpuThrottleC(st)))
}

// A stored trip point strictly above the throttle point: the stepper shows
// it as it is, with a note saying it cannot trip.
function cpuTripAbove(cpuMaxC, throttleC) {
  var trip = Number(cpuMaxC), t = Number(throttleC)
  return isFinite(trip) && isFinite(t) && t > 0 && trip > t
}

// "98 °C"; "—" when unknown.
function fmtTempC(v) {
  if (v === null || v === undefined || v === "") return "—"
  var n = Number(v)
  return isFinite(n) ? Math.round(n) + " °C" : "—"
}

// Whether a fallback leaves the CPU power limits in force: the SMU can set
// them but their stock values were never read (no PM table), so the daemon
// has nothing to put back and only a reboot restores them (smu.rs
// needs_reboot). The Curve Optimizer goes back to 0 and the GPU's sysfs
// values to their originals either way.
function limitsStickOnFallback(st) {
  if (!st || !st.caps || !st.caps.smu) return false
  return !(st.smu && st.smu.stock)
}

// The edits the daemon has not caught up with yet.
function watchdogSettled(edits, wd) {
  var out = {}
  if (!edits) return out
  for (var k in edits) {
    if (wd && isFinite(Number(wd[k])) && watchdogClamp(k, wd[k]) === watchdogClamp(k, edits[k])) continue
    out[k] = edits[k]
  }
  return out
}

// ---- profiles -------------------------------------------------------------

// Options for a profile picker, in the daemon's order; `label` is
// Model.profileLabel and the result is neutralised for any sink that is not
// PlainText. With `icon` (Model.profileIcon) a built-in's label gets its
// glyph in front, as the Overview chips draw it; a user profile has none
// there either, so the two kinds look the same everywhere.
function profileOptions(st, label, icon) {
  if (!st || !st.profiles || st.profiles.length === undefined) return []
  var out = []
  for (var i = 0; i < st.profiles.length; i++) {
    var p = st.profiles[i] || {}
    var name = String(p.name || "")
    if (name === "") continue
    var l = String(label ? label(name) : name).replace(/</g, "‹").replace(/>/g, "›")
    if (icon && p.builtin === true) l = String(icon(name)) + " " + l
    out.push({ value: name, label: l })
  }
  return out
}

// The label an option list gives `value` (a rule's pill shows the same
// text as the pickers); the value itself when the list has no such entry.
function optionLabel(options, value) {
  var list = options && options.length !== undefined ? options : []
  for (var i = 0; i < list.length; i++) if (list[i] && String(list[i].value) === String(value)) return String(list[i].label)
  return value === null || value === undefined ? "" : String(value)
}

// The watchdog's fallback picker: only profiles without overclock settings
// (the daemon refuses a risky fallback and would use stock instead).
function fallbackOptions(st, label, icon) {
  if (!st || !st.profiles || st.profiles.length === undefined) return []
  var safe = {}
  for (var i = 0; i < st.profiles.length; i++) if (st.profiles[i].risky !== true) safe[String(st.profiles[i].name || "")] = true
  return profileOptions(st, label, icon).filter(function(o) { return safe[o.value] === true })
}

// One chip per profile for the "Otherwise use" row, drawn like the
// Overview chips (components/Chip): a built-in carries its glyph and a
// filled pill, a user profile an outlined one; `warn` is the never-kept
// ring on a risky profile. Which chip is on is the caller's (the base
// profile here, the fallback below), so the list only changes with the
// profiles themselves and the Repeater keeps its delegates.
function chipRows(st, label, icon) {
  if (!st || !st.profiles || st.profiles.length === undefined) return []
  var out = []
  for (var i = 0; i < st.profiles.length; i++) {
    var p = st.profiles[i] || {}
    var name = String(p.name || "")
    if (name === "") continue
    out.push({
      name: name,
      label: String(label ? label(name) : name).replace(/</g, "‹").replace(/>/g, "›"),
      icon: p.builtin === true && icon ? String(icon(name)) : "",
      builtin: p.builtin === true,
      warn: p.risky === true && p.confirmed !== true
    })
  }
  return out
}

// The fallback row's chips: the safe profiles only (fallbackOptions).
function fallbackChipRows(st, label, icon) {
  return chipRows(st, label, icon).filter(function(c) {
    for (var i = 0; i < st.profiles.length; i++) if (String(st.profiles[i].name || "") === c.name) return st.profiles[i].risky !== true
    return false
  })
}

// The Rules section hint: "off" when rules exist but Auto is off (they
// will not run: the page draws that urgent), "" otherwise (the plain
// "first match wins" hint).
function rulesHint(st) {
  var rules = st && st.rules && st.rules.length !== undefined ? st.rules : []
  return rules.length > 0 && !(st && st.auto_switch) ? "off" : ""
}

if (typeof module !== "undefined") {
  module.exports = {
    NAME_MAX: NAME_MAX, CONFIRM_OPTIONS: CONFIRM_OPTIONS, WATCHDOG_BOUNDS: WATCHDOG_BOUNDS, BUILTIN_MATCHERS: BUILTIN_MATCHERS,
    ruleLabel: ruleLabel, ruleRows: ruleRows, matcherOptions: matcherOptions, listChanged: listChanged,
    confirmValue: confirmValue, confirmSeconds: confirmSeconds,
    watchdogLine: watchdogLine, watchdogClamp: watchdogClamp, watchdogShown: watchdogShown, watchdogSettled: watchdogSettled,
    CPU_TJMAX_C: CPU_TJMAX_C, cpuThrottleC: cpuThrottleC, cpuTripMoot: cpuTripMoot, cpuTripMax: cpuTripMax, cpuTripAbove: cpuTripAbove,
    fmtTempC: fmtTempC, limitsStickOnFallback: limitsStickOnFallback,
    profileOptions: profileOptions, optionLabel: optionLabel, fallbackOptions: fallbackOptions,
    chipRows: chipRows, fallbackChipRows: fallbackChipRows, rulesHint: rulesHint
  }
}
