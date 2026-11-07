// Pure helpers for the Auto page (rules, boot apply, watchdog, the
// Revert-after window). No QML types and no Model.js import: QML's `.import` directive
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
var WATCHDOG_BOUNDS = { cpu_max_c: [60, 105], gpu_max_c: [60, 110], vram_max_c: [60, 110], seconds: [1, 120] }
// The hold the one-click watchdog fix sets with a trip at Tjmax: long
// enough that a stress test running at the throttle point doesn't trip it.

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

// ---- Revert-after window (the panel's Keep/Revert bar) --------------------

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

// "→ Stock if CPU ≥ 98° / GPU ≥ 100° / GPU memory ≥ 95° for 5 s or
// hardware errors" (the GPU memory trip only from a daemon that reports
// one; "VRAM" means its usage, never its temperature). The fallback label
// comes in already neutralised by the caller.
function watchdogLine(wd, fallbackLabel) {
  if (!wd) return ""
  var s = "→ " + String(fallbackLabel || "") + " if CPU ≥ " + degrees(wd.cpu_max_c) + " / GPU ≥ " + degrees(wd.gpu_max_c) +
    (hasVramTrip(wd) ? " / GPU memory ≥ " + degrees(wd.vram_max_c) : "") +
    " for " + (Number(wd.seconds) || 0) + " s"
  if (wd.on_errors) s += " or hardware errors"
  return s
}

// Whether the daemon has the GPU memory trip (watchdog.vram_max_c, a newer
// daemon): the Safety page shows its stepper only then.
function hasVramTrip(wd) {
  return !!wd && typeof wd === "object" && wd.vram_max_c !== undefined && wd.vram_max_c !== null && isFinite(Number(wd.vram_max_c))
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

// The CPU stepper's top: the daemon's bound. The trip belongs ABOVE the
// throttle point: Zen 4 holds itself at its limit under any sustained
// all-core load, so a trip at the limit would revert an overclock mid-load;
// above it, the trip fires only when the limit stops holding.
function cpuTripMax(st) {
  return WATCHDOG_BOUNDS.cpu_max_c[1]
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

// The CPU SMU power limits a tune can set (PPT, STAPM, Tctl, TDC, EDC): not
// the Curve Optimizer, which a fallback takes back.
var SMU_LIMIT_KEYS = ["fast_w", "slow_w", "stapm_w", "tctl_c", "tdc_a", "edc_a"]
function setsSmuLimits(p) {
  var smu = p && p.tune && p.tune.smu ? p.tune.smu : null
  if (!smu) return false
  for (var j = 0; j < SMU_LIMIT_KEYS.length; j++) if (smu[SMU_LIMIT_KEYS[j]] !== null && smu[SMU_LIMIT_KEYS[j]] !== undefined) return true
  return false
}

// Whether the active profile sets any CPU SMU power limit (not just the
// Curve Optimizer): the only thing a fallback cannot take back.
function activeSetsSmuLimits(st) {
  if (!st || !st.profiles || st.profiles.length === undefined) return false
  for (var i = 0; i < st.profiles.length; i++) {
    var p = st.profiles[i]
    if (p && p.name === st.active) return setsSmuLimits(p)
  }
  return false
}

// Whether any profile sets a CPU SMU power limit (Max's PPT): the watchdog
// may fall back from any of them, so the caption is not the active one's.
function anySetsSmuLimits(st) {
  if (!st || !st.profiles || st.profiles.length === undefined) return false
  for (var i = 0; i < st.profiles.length; i++) if (setsSmuLimits(st.profiles[i])) return true
  return false
}

// The one conditional caption under "fall back to", "power limits stay
// until reboot": some profile sets them and the chip cannot read its stock
// limits back, so a fallback leaves them in force.
function limitsNoteShown(st) {
  return limitsStickOnFallback(st) && anySetsSmuLimits(st)
}

// ---- the Safety page -------------------------------------------------------
//
// The page reads as sentences: the watchdog card ("If the CPU stays above
// [98 °C] … fall back to [Stock]"), the revert window and boot apply as one
// sentence each, and the Automation section (its rules) under them.

// The one sentence under the watchdog's settings: why the CPU trip sits
// above the throttle point. (What counts as an error is the errors line's
// tooltip, "safety.watchdog.errors.tip".) `t` is strings.t.
function watchdogNote(t, throttleC) {
  return String(t("safety.watchdog.note")).replace("%1", String(throttleC))
}

// Prose with its figures in the mono, for a wrapping Text in StyledText:
// the text HTML-escaped, each figure ("95", "−30", "1.5") wrapped in
// <font face="`mono`">. The words and units stay in the Text's own font
// (the sans). "The CPU throttles at 95 °C" → "The CPU throttles at <font
// face="mono">95</font> °C". No-break spaces become &nbsp;.
var FIGURE_RE = /(^|[\s(])([−\-+±]?\d[\d.,:]*)(?=$|[\s),;·%])/g
function monoFigures(text, mono) {
  var s = String(text === null || text === undefined ? "" : text)
    .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
  var face = String(mono || "monospace").replace(/["&<>]/g, "")
  // A no-break space stays one as an entity (StyledText would break at
  // the raw character).
  return s.replace(FIGURE_RE, function(m, lead, fig) { return lead + "<font face=\"" + face + "\">" + fig + "</font>" })
    .replace(/\u00a0/g, "&nbsp;").replace(/\n/g, "<br>")
}

// The line under "Watchdog on": "Never tripped", "Last tripped 3 d ago ·
// CPU 96 °C → Stock", or "" (a daemon that keeps no record). `last` is
// lastTrip(); `t` is strings.t.
function tripLine(t, last) {
  if (!last || last.state === "") return ""
  if (last.state === "never") return String(t("safety.watchdog.never"))
  return String(t("safety.watchdog.tripped")).replace("%1", String(last.text))
}

// The Automation section's summary: "No rules" (nothing to switch, so no
// Auto state), "2 rules · Auto on", "2 rules · Auto off", "1 rule · Auto →
// Max" (a rule's profile is in force). `t`/`tn` are strings.t /
// strings.tn; `autoLabel` is the auto profile's shown name.
function automationSummary(t, tn, st, autoLabel) {
  var n = st && st.rules && st.rules.length !== undefined ? st.rules.length : 0
  if (n === 0) return String(t("safety.rules.none"))
  var on = !!(st && st.auto_switch)
  var count = String(tn("safety.rules", n)).replace("%1", String(n))
  var state = !on ? t("safety.auto.off")
    : st.auto_profile && autoLabel ? String(t("safety.auto.to")).replace("%1", displayName(autoLabel))
    : t("safety.auto.on")
  return count + " · " + state
}

// The boot row's hint: the real state of the boot profile (`base`, which
// the row's picker shows), only when there is something to say. The daemon
// applies a risky profile at boot only once it was kept (daemon.rs
// apply_profile, Origin::Boot); a profile without overclock settings
// always applies, so it has nothing to say, nor has Stock (nothing to
// apply; bootProfile: also a switched-off boot apply). {kind, text}:
//   ""         nothing                       (text "")
//   "notkept"  "not kept — it won't be applied at boot"
//   "untested" "kept · untested"             (no stability test)
//   "partial"  "kept · per-core untested"    (CO without a per-core pass)
//   "failed"   "kept · ✗ failed test"        (the ✗ part a real fault)
// `verdict` is Model.tileVerdict (this file cannot import Model.js);
// `t` is strings.t.
function bootHint(t, st, verdict) {
  var none = { kind: "", text: "" }
  var base = bootProfile(st)
  if (base === "" || base === "stock") return none
  var p = profileNamed(st, base)
  if (!p || p.risky !== true) return none
  if (p.confirmed !== true) return { kind: "notkept", text: String(t("safety.boot.notkept")) }
  var v = verdict ? verdict(p) : null
  var kind = v && v.kind ? String(v.kind) : ""
  var kept = String(t("safety.boot.kept"))
  if (kind === "failed" || kind === "crashed") return { kind: "failed", text: kept + " · " + String(t("safety.boot.failed")) }
  if (kind === "partial") return { kind: "partial", text: kept + " · " + String(t("safety.boot.percore")) }
  if (kind === "") return { kind: "untested", text: kept + " · " + String(t("safety.boot.untested")) }
  return none
}

// What boot applies, as the boot row's one picker shows it: the daemon's
// `base` while boot apply is on, else "stock". The daemon applies nothing
// at boot both with boot apply off and with base "stock" (daemon.rs
// startup: `boot_apply && base != "stock"`), so the two read as one
// choice, Stock. "" offline.
function bootProfile(st) {
  if (!st) return ""
  if (!st.boot_apply) return "stock"
  var b = String(st.base || "")
  return b === "" ? "stock" : b
}

// The requests a pick in the boot row sends, in order: [[cmd, args], …].
//   Stock      `base stock` (the rules fall back to it, as to any boot
//              profile), then `boot off`: nothing applies at boot, and it
//              stays so when a profile is applied by hand later (a hand
//              apply moves `base`, never `boot_apply`)
//   a profile  `base <name>` (sets it without applying it), then `boot on`
//              when boot apply was off (an old config, the daemon's
//              two-unclean-shutdowns guard, or Stock picked here)
// [] offline or for a pick that changes nothing.
function bootRequests(st, pick) {
  var v = String(pick === null || pick === undefined ? "" : pick)
  if (v === "" || !st) return []
  var on = !!st.boot_apply
  var base = String(st.base || "")
  var out = []
  if (v === "stock") {
    if (base !== "stock") out.push(["base", { profile: "stock" }])
    if (on) out.push(["boot", { enabled: false }])
    return out
  }
  if (base !== v) out.push(["base", { profile: v }])
  if (!on) out.push(["boot", { enabled: true }])
  return out
}

// bootHint as StyledText: the ✗ and what failed in `urgent` (the panel's
// colour for real faults), the rest in the Text's own colour.
function bootHintStyled(hint, t, urgent) {
  var h = hint || { kind: "", text: "" }
  var esc = function(s) { return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;") }
  if (h.kind !== "failed") return esc(h.text)
  var fault = String(t("safety.boot.failed"))
  var at = h.text.lastIndexOf(fault)
  if (at < 0) return esc(h.text)
  return esc(h.text.substring(0, at)) + "<font color=\"" + String(urgent).replace(/["&<>]/g, "") + "\">" + esc(fault) + "</font>"
}

// The daemon's profile entry by name; null when it has none.
function profileNamed(st, name) {
  var list = st && st.profiles && st.profiles.length !== undefined ? st.profiles : []
  for (var i = 0; i < list.length; i++) if (list[i] && String(list[i].name) === String(name)) return list[i]
  return null
}

// A profile's shown name (after Model.profileLabel).
function displayName(label) {
  // The owner's own profile names stay as typed ("co-test"); only the
  // panel's own fork profile reads as a name: "custom" -> "Custom".
  var s = String(label === null || label === undefined ? "" : label)
  return s === "custom" ? "Custom" : s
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
//
// `warn` marks a risky profile never kept through its revert window
// (neverKept): the daemon will not apply it from a rule or at boot until
// it is. With `mark` (" ○", the Overview's never-kept ring) such a
// profile's label carries it, for a pick-one strip that has no marker of
// its own.
function profileOptions(st, label, icon, mark) {
  if (!st || !st.profiles || st.profiles.length === undefined) return []
  var out = []
  for (var i = 0; i < st.profiles.length; i++) {
    var p = st.profiles[i] || {}
    var name = String(p.name || "")
    if (name === "") continue
    var l = displayName(String(label ? label(name) : name).replace(/</g, "‹").replace(/>/g, "›"))
    if (icon && p.builtin === true) l = String(icon(name)) + " " + l
    var warn = neverKept(p)
    if (warn && mark) l += String(mark)
    out.push({ value: name, label: l, warn: warn })
  }
  return out
}

// A risky profile that has never been kept through its revert window (as
// Model.profileChips marks it).
function neverKept(p) {
  return !!p && p.risky === true && p.confirmed !== true
}

// Whether `value` is a never-kept profile in an option list (profileOptions).
function optionWarn(options, value) {
  var list = options && options.length !== undefined ? options : []
  for (var i = 0; i < list.length; i++) if (list[i] && String(list[i].value) === String(value)) return list[i].warn === true
  return false
}

// The label an option list gives `value` (a rule's pill shows the same
// text as the pickers); the value itself when the list has no such entry.
function optionLabel(options, value) {
  var list = options && options.length !== undefined ? options : []
  for (var i = 0; i < list.length; i++) if (list[i] && String(list[i].value) === String(value)) return String(list[i].label)
  return value === null || value === undefined ? "" : displayName(value)
}

// The watchdog's fallback picker: only profiles without overclock settings
// (the daemon refuses a risky fallback and would use stock instead).
function fallbackOptions(st, label, icon) {
  if (!st || !st.profiles || st.profiles.length === undefined) return []
  var safe = {}
  for (var i = 0; i < st.profiles.length; i++) if (st.profiles[i].risky !== true) safe[String(st.profiles[i].name || "")] = true
  return profileOptions(st, label, icon).filter(function(o) { return safe[o.value] === true })
}

// ---- add-rule picker filter ------------------------------------------------

// How many program pills the picker shows before "+N more".
var PICK_LIMIT = 24

function isBuiltin(option) {
  var m = option ? String(option.matcher || "") : ""
  for (var i = 0; i < BUILTIN_MATCHERS.length; i++) if (BUILTIN_MATCHERS[i].matcher === m) return true
  return false
}

// What the picker shows for `query` (typed in its filter field): the
// built-in matchers and the first `limit` programs whose label contains
// the query, case-insensitive (an empty query matches everything).
// {shown: [option], more: programs matched but not shown, single: the one
// option left when exactly one matches (Enter adds it), else null}.
function filterMatchers(options, query, limit) {
  var list = options && options.length !== undefined ? options : []
  var q = String(query === null || query === undefined ? "" : query).trim().toLowerCase()
  var cap = limit === undefined || limit === null ? PICK_LIMIT : Math.max(0, Math.round(Number(limit) || 0))
  var builtins = [], progs = []
  for (var i = 0; i < list.length; i++) {
    var o = list[i]
    if (!o) continue
    if (q !== "" && String(o.label || "").toLowerCase().indexOf(q) < 0) continue
    if (isBuiltin(o)) builtins.push(o)
    else progs.push(o)
  }
  var total = builtins.length + progs.length
  var single = total === 1 ? (builtins.length ? builtins[0] : progs[0]) : null
  return { shown: builtins.concat(progs.slice(0, cap)), more: Math.max(0, progs.length - cap), single: single }
}

// ---- watchdog record ------------------------------------------------------

// "just now", "5 min ago", "2 h ago", "3 d ago"; "" when either time is
// unknown (epoch seconds; lib/test.js fmtAgo, which this file cannot import).
function fmtAgo(now, then) {
  var a = Number(now), b = Number(then)
  if (now === null || then === null || !isFinite(a) || !isFinite(b) || b <= 0) return ""
  var d = Math.max(0, Math.round(a - b))
  if (d < 60) return "just now"
  if (d < 3600) return Math.floor(d / 60) + " min ago"
  if (d < 86400) return Math.floor(d / 3600) + " h ago"
  return Math.floor(d / 86400) + " d ago"
}

// What tripped: "CPU 96 °C", "GPU 101 °C", "GPU memory 96 °C", "2 MCE", "GPU reset" / "3 GPU
// resets" (watchdog.last_trip: `value` is °C for a heat trip, the error
// count for an error trip).
function tripCause(trip) {
  var reason = String(trip && trip.reason ? trip.reason : "")
  var v = Number(trip ? trip.value : NaN)
  var n = isFinite(v) ? Math.round(v) : null
  if (reason === "cpu_temp") return n !== null ? "CPU " + n + " °C" : "CPU heat"
  if (reason === "gpu_temp") return n !== null ? "GPU " + n + " °C" : "GPU heat"
  if (reason === "vram_temp") return n !== null ? "GPU memory " + n + " °C" : "GPU memory heat"
  if (reason === "mce") return (n !== null && n > 0 ? n : 1) + " MCE"
  if (reason === "gpu_hang") return n !== null && n > 1 ? n + " GPU resets" : "GPU reset"
  return reason.replace(/</g, "‹").replace(/>/g, "›")
}

// The watchdog's last intervention as the line under its switch:
// {state: "" (a daemon that does not report it: show nothing) | "never" |
// "trip", text: "3 d ago · CPU 96 °C → Stock" for "trip"}. `label` is
// Model.profileLabel for the profile it fell back to.
function lastTrip(wd, now, label) {
  if (!wd || typeof wd !== "object" || !Object.prototype.hasOwnProperty.call(wd, "last_trip")) return { state: "", text: "" }
  var t = wd.last_trip
  if (t === null || typeof t !== "object") return { state: "never", text: "" }
  var to = String(t.to || "")
  var toLabel = to === "" ? "" : displayName(label ? label(to) : to).replace(/</g, "‹").replace(/>/g, "›")
  var parts = [fmtAgo(now, t.time), tripCause(t) + (toLabel !== "" ? " → " + toLabel : "")]
  return { state: "trip", text: parts.filter(function(s) { return s !== "" }).join(" · ") }
}

// The kernel's error counts since the daemon started (status.health):
// {mce, gpu} or null when the status has no health block.
function healthCounts(st) {
  var h = st && st.health && typeof st.health === "object" ? st.health : null
  if (!h) return null
  var n = function(v) { var x = Number(v); return isFinite(x) && x > 0 ? Math.round(x) : 0 }
  return { mce: n(h.mce), gpu: n(h.gpu_hangs) }
}

// The "On errors" row's counts: only a count above 0 is shown (urgent);
// with none (or no health block) null, and the row keeps its plain hint
// ("MCE or GPU reset under an overclock"). {mce, gpu}, either may be 0.
// The hardware-error row's line under its words, the kernel's counts since
// boot (status.health): "0 machine checks since boot", "2 machine checks ·
// 1 GPU reset since boot" (GPU resets only once there is one). {text,
// urgent: any count above 0 — a real fault}, or null from a daemon that
// sends no counts. `t`/`tn` are strings.t / strings.tn.
function errorsLine(t, tn, health) {
  if (!health) return null
  var mce = health.mce > 0 ? health.mce : 0, gpu = health.gpu > 0 ? health.gpu : 0
  var facts = [String(tn("safety.watchdog.errors.mce", mce)).replace("%1", String(mce))]
  if (gpu > 0) facts.push(String(tn("auto.health.gpu", gpu)).replace("%1", String(gpu)))
  return { text: String(t("safety.watchdog.errors.since")).replace("%1", facts.join(" · ")), urgent: mce > 0 || gpu > 0 }
}

// The revert row's hint: "unless you press Keep", and under it "power
// limits stay until reboot" when the chip cannot read its stock power
// limits back (limitsStickOnFallback: a revert, like a fallback, cannot put
// them back). One fact per line (no-break spaces inside each): beside the
// strip the two never fit on one line, and a joining "·" would dangle at
// the end of the first.
function revertHint(t, st) {
  var out = [String(t("safety.revert.hint"))]
  if (limitsStickOnFallback(st)) out.push(String(t("safety.revert.hint.limits")))
  return out.map(function(f) { return f.replace(/ /g, "\u00a0") }).join("\n")
}

function errorCountsShown(health) {
  if (!health || (!(health.mce > 0) && !(health.gpu > 0))) return null
  return { mce: health.mce > 0 ? health.mce : 0, gpu: health.gpu > 0 ? health.gpu : 0 }
}

if (typeof module !== "undefined") {
  module.exports = {
    NAME_MAX: NAME_MAX, CONFIRM_OPTIONS: CONFIRM_OPTIONS, WATCHDOG_BOUNDS: WATCHDOG_BOUNDS, BUILTIN_MATCHERS: BUILTIN_MATCHERS,
    ruleLabel: ruleLabel, ruleRows: ruleRows, matcherOptions: matcherOptions, listChanged: listChanged,
    confirmValue: confirmValue, confirmSeconds: confirmSeconds,
    watchdogLine: watchdogLine, hasVramTrip: hasVramTrip, watchdogClamp: watchdogClamp, watchdogShown: watchdogShown, watchdogSettled: watchdogSettled,
    CPU_TJMAX_C: CPU_TJMAX_C, cpuThrottleC: cpuThrottleC, cpuTripMoot: cpuTripMoot, cpuTripMax: cpuTripMax,
    fmtTempC: fmtTempC, limitsStickOnFallback: limitsStickOnFallback, activeSetsSmuLimits: activeSetsSmuLimits, limitsNoteShown: limitsNoteShown,
    SMU_LIMIT_KEYS: SMU_LIMIT_KEYS, setsSmuLimits: setsSmuLimits, anySetsSmuLimits: anySetsSmuLimits,
    watchdogNote: watchdogNote, monoFigures: monoFigures, tripLine: tripLine, automationSummary: automationSummary, bootHint: bootHint, bootProfile: bootProfile, bootRequests: bootRequests, bootHintStyled: bootHintStyled, profileNamed: profileNamed, displayName: displayName,
    profileOptions: profileOptions, optionLabel: optionLabel, fallbackOptions: fallbackOptions,
    neverKept: neverKept, optionWarn: optionWarn,
    PICK_LIMIT: PICK_LIMIT, isBuiltin: isBuiltin, filterMatchers: filterMatchers,
    fmtAgo: fmtAgo, tripCause: tripCause, lastTrip: lastTrip, healthCounts: healthCounts, errorCountsShown: errorCountsShown,
    errorsLine: errorsLine, revertHint: revertHint
  }
}
