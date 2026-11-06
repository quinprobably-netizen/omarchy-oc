// Pure helpers for the CPU page's A+B layout: the header line, the
// "Changes save to …" strip and each Section's one-line summary. No QML
// types and no .import, so tests/cpu.test.js loads it under node; the page
// hands in what Model.js already computed (limit and clock views, the
// policy view, the idle cap) and gets back strings or Segments parts
// ([text, kind]; kinds in lib/tokens.js: w word, n figure, a accent for a
// value the profile changes, h hint, u urgent).

function num(value) {
  if (typeof value === "number") return isFinite(value) ? value : null
  if (typeof value === "string") {
    var s = value.trim()
    if (s === "") return null
    var n = Number(s)
    return isFinite(n) ? n : null
  }
  return null
}

function plain(s) {
  return String(s === null || s === undefined ? "" : s).replace(/[<>]/g, function(c) { return c === "<" ? "‹" : "›" })
}

function fmt(v, digits) {
  var n = num(v)
  return n === null ? "" : n.toFixed(digits || 0)
}

// Curve Optimizer value with a real minus sign; 0 reads "0" here (the
// summary's "all cores 0" is stock; the stepper keeps its "±0").
function fmtCo(v) {
  var n = num(v)
  if (n === null) return ""
  if (n < 0) return "−" + Math.abs(n)
  return n > 0 ? "+" + n : "0"
}

function sentence(s) {
  var t = String(s === null || s === undefined ? "" : s)
  return t === "" ? t : t.charAt(0).toUpperCase() + t.slice(1)
}

// ---- header ----------------------------------------------------------------

// The model without the vendor and suffixes, then the core layout in words:
// "Ryzen 5 8500G, 2 Zen 4 and 4 Zen 4c cores"; "Ryzen 7 7700, 8 cores"
// without dense cores; the model alone without a core list; "" without a
// CPU block.
function identity(st) {
  var c = st ? st.cpu : null
  if (!c) return ""
  var model = plain(c.model || "").replace(/^AMD\s+/, "").replace(/\s+w\/.*$/, "").replace(/\s+\d+-Core Processor$/, "").trim()
  var cores = Array.isArray(c.cores) ? c.cores : []
  var fast = 0, dense = 0
  for (var i = 0; i < cores.length; i++) {
    if (cores[i] && cores[i].tier === "dense") dense++
    else fast++
  }
  var topo = ""
  if (c.knobs && c.knobs.has_dense && dense > 0) topo = fast + " Zen 4 and " + dense + " Zen 4c cores"
  else if (cores.length > 0) topo = cores.length + (cores.length === 1 ? " core" : " cores")
  return [model, topo].filter(function(s) { return s !== "" }).join(", ")
}

// The header's corner figure, temperature then package power:
// [["52","n"],["°C","w"],["  19","n"],["W","w"]]; either alone, [] with
// neither.
function figure(st) {
  var r = st && st.cpu ? st.cpu.reading : null
  var t = r ? num(r.temp) : null
  var w = r ? num(r.package_w) : null
  var out = []
  if (t !== null) out.push([fmt(t, 0), "n"], ["°C", "w"])
  if (w !== null) out.push([(out.length ? "  " : "") + fmt(w, 0), "n"], ["W", "w"])
  return out
}

// ---- the "Changes save to …" strip ----------------------------------------

function ago(t, now) {
  var a = num(t), b = num(now)
  if (a === null || b === null) return ""
  var s = Math.max(0, b - a)
  if (s < 10) return "just now"
  if (s < 60) return Math.floor(s) + " s ago"
  if (s < 3600) return Math.floor(s / 60) + " min ago"
  if (s < 86400) return Math.floor(s / 3600) + " h ago"
  return Math.floor(s / 86400) + " d ago"
}

function profileOf(st, name) {
  var list = st && Array.isArray(st.profiles) ? st.profiles : []
  for (var i = 0; i < list.length; i++) if (list[i] && String(list[i].name) === String(name)) return list[i]
  return null
}

// Where an edit on a tuning page lands, and what is known about that
// profile (Model.editNote's rule: a built-in forks into "custom" on the
// first edit; any other profile takes the edit itself). null without a
// status or an active profile the status lists.
//   target   the profile the edit is saved to ("co-test", "custom")
//   fork     the active profile is a built-in: the edit goes to custom
//   verdict  the target's state in words, `words` keys:
//              fork        "%1 stays as it is" (the built-in's name)
//              keptTested  "kept and tested %1" (when)
//              tested      "tested %1"
//              failed      "test failed %1"
//              kept        "kept, not tested"
//              unkept      "not kept yet" (risky, never confirmed)
//              untested    "not tested"
//   state    "pass" (accent, ✓) | "fail" (urgent) | "" (dim)
function editStrip(st, active, words) {
  var w = words || {}
  var p = profileOf(st, active)
  if (!p) return null
  var say = function(key, arg) { return String(w[key] || key).replace("%1", arg === undefined ? "" : arg).trim() }
  if (p.builtin) return { target: "custom", fork: true, verdict: say("fork", sentence(plain(p.name))), state: "" }
  var newest = null
  var tests = [p.cpu_test, p.gpu_test]
  var failed = false
  for (var i = 0; i < tests.length; i++) {
    var r = tests[i]
    if (!r || typeof r !== "object") continue
    if (!r.passed) failed = true
    if (newest === null || (num(r.time) || 0) > (num(newest.time) || 0)) newest = r
  }
  var when = newest ? ago(newest.time, st.time) : ""
  var out = { target: plain(p.name), fork: false, verdict: "", state: "" }
  if (failed) { out.verdict = say("failed", when); out.state = "fail" }
  else if (newest && p.risky && p.confirmed) { out.verdict = say("keptTested", when); out.state = "pass" }
  else if (newest) { out.verdict = say("tested", when); out.state = "pass" }
  else if (p.risky && p.confirmed) out.verdict = say("kept")
  else if (p.risky) out.verdict = say("unkept")
  else out.verdict = say("untested")
  return out
}

// ---- section summaries -----------------------------------------------------

// Power state: "Active, performance, boost on", then "SMT off" and the
// C-state cap ("≤C2") when not at their defaults. The middle word is what
// decides the clock policy: the EPP while it is free (active mode, not
// pinned by the performance governor), else the governor, else the EPP.
// `policy` is Model.cpuPolicyView(knobs); `idleMax` Model.idleMax(knobs).
// "" without knobs.
function stateSummary(knobs, policy, idleMax) {
  var k = knobs
  if (!k) return ""
  var p = policy || {}
  var parts = []
  if (k.pstate_mode) parts.push(sentence(plain(k.pstate_mode)))
  var epp = k.epp ? plain(k.epp).replace(/_/g, " ") : ""
  var gov = k.governor ? plain(k.governor) : ""
  var word = p.eppEnabled && epp !== "" ? epp : gov !== "" ? gov : epp
  if (word !== "") parts.push(parts.length ? word : sentence(word))
  if (k.boost !== undefined && k.boost !== null) parts.push(parts.length ? (k.boost ? "boost on" : "boost off") : (k.boost ? "Boost on" : "Boost off"))
  var smtOn = k.smt_active === true || k.smt === "on"
  var smtKnown = k.smt_active !== undefined || k.smt !== undefined
  if (smtKnown && !smtOn) parts.push("SMT off")
  if (idleMax) parts.push("≤" + plain(idleMax))
  return parts.join(", ")
}

// The profile sets one of the Power state knobs (the changed bar).
var STATE_FIELDS = ["pstate_mode", "governor", "epp", "boost", "smt", "idle_max"]
function stateChanged(tune) {
  var c = tune && tune.cpu ? tune.cpu : null
  if (!c) return false
  for (var i = 0; i < STATE_FIELDS.length; i++) {
    var v = c[STATE_FIELDS[i]]
    if (v !== null && v !== undefined) return true
  }
  return false
}

// A view's figure as a part: accent when the profile sets it or it is
// staged, else plain.
function figurePart(view, digits) {
  var v = view ? num(view.value) : null
  if (v === null && view) v = num(view.stock)
  if (v === null) return null
  return [fmt(v, digits || 0), view && (view.set || view.staged) ? "a" : "n"]
}

// Clocks: "max 5273 min 2394 MHz" from Model.cpuClockView's max and min;
// a set or staged clock in accent. [] with neither figure.
function clocksSummary(maxView, minView) {
  var out = []
  var hi = figurePart(maxView), lo = figurePart(minView)
  if (hi) out.push(["max", "w"], hi)
  if (lo) out.push(["min", "w"], lo)
  if (out.length) out.push(["MHz", "w"])
  return out
}

function clocksChanged(views) {
  var list = views || []
  for (var i = 0; i < list.length; i++) if (list[i] && (list[i].set || list[i].staged)) return true
  return false
}

// The limits as the summary names them, most telling first: the package
// power, the temperature, then the current and mobile limits.
var LIMIT_ORDER = [
  { stem: "fast", label: "PPT", unit: "W" },
  { stem: "slow", label: "PPT slow", unit: "W" },
  { stem: "tctl", label: "Temp", unit: "°C" },
  { stem: "tdc", label: "TDC", unit: "A" },
  { stem: "edc", label: "EDC", unit: "A" },
  { stem: "stapm", label: "STAPM", unit: "W" }
]
var LIMITS_SHOWN = 2

// Power limits. `views`: {fast, slow, stapm, tctl, tdc, edc} from
// Model.limitView; `reason` Model.smuDisabledReason ("" when usable).
//   unusable            [unavailable h]
//   a value held        [held until reboot u] (only a reboot restores it)
//   nothing set         "stock, PPT 88 W" (the PPT figure plain)
//   set or staged       "PPT 120 W, Temp 95 °C +1": the first two in
//                       accent, a count of the rest; a set PPT fast
//                       stands for the PPT pair (slow is not repeated)
// `words`: {stock, unavailable, held}.
function limitsSummary(views, reason, words) {
  var w = words || {}
  var v = views || {}
  if (reason) return [[w.unavailable || "unavailable", "h"]]
  for (var h = 0; h < LIMIT_ORDER.length; h++) {
    var hv = v[LIMIT_ORDER[h].stem]
    if (hv && hv.held) return [[w.held || "held until reboot", "u"]]
  }
  var changed = []
  for (var i = 0; i < LIMIT_ORDER.length; i++) {
    var lv = v[LIMIT_ORDER[i].stem]
    if (lv && (lv.set || lv.staged) && num(lv.value) !== null) changed.push({ row: LIMIT_ORDER[i], view: lv })
  }
  // "PPT" (fast) stands for the pair: slow shows only on its own.
  if (changed.length > 1 && changed[0].row.stem === "fast" && changed[1].row.stem === "slow") changed.splice(1, 1)
  if (changed.length === 0) {
    var ppt = figurePart(v.fast)
    var out = [[(w.stock || "stock") + (ppt ? "," : ""), "w"]]
    if (ppt) out.push(["PPT", "h"], ppt, ["W", "w"])
    return out
  }
  var parts = []
  var n = Math.min(LIMITS_SHOWN, changed.length)
  for (var j = 0; j < n; j++) {
    var c = changed[j]
    parts.push([c.row.label, "w"], [fmt(c.view.value, 0), "a"], [c.row.unit + (j < n - 1 ? "," : ""), "w"])
  }
  if (changed.length > n) parts.push(["+" + (changed.length - n), "h"])
  return parts
}

function limitsChanged(views) {
  var v = views || {}
  for (var k in v) if (Object.prototype.hasOwnProperty.call(v, k) && v[k] && (v[k].set || v[k].staged || v[k].held || v[k].heldOwn)) return true
  return false
}

// Curve Optimizer: "all cores −5" (the offset in accent while not 0),
// then ", 2 per core" when cores have their own; "stock" with neither.
// `all` is Model.coAll, `tiles` Model.coreTiles. `words`: {all, perCore
// ("%1 per core"), stock, unavailable}; `reason` as limitsSummary.
function coSummary(all, tiles, reason, words) {
  var w = words || {}
  if (reason) return [[w.unavailable || "unavailable", "h"]]
  var own = 0
  var list = tiles || []
  for (var i = 0; i < list.length; i++) if (list[i] && (list[i].override || list[i].staged)) own++
  var a = num(all) || 0
  if (a === 0 && own === 0) return [[w.stock || "stock", "w"]]
  var out = [[w.all || "all cores", "w"], [fmtCo(a), a !== 0 ? "a" : "n"]]
  if (own > 0) {
    out[1] = [out[1][0] + ",", out[1][1]]
    out.push([String(own), "a"], [String(w.perCore || "%1 per core").replace("%1", "").trim(), "w"])
  }
  return out
}

function coChanged(all, tiles) {
  if ((num(all) || 0) !== 0) return true
  var list = tiles || []
  for (var i = 0; i < list.length; i++) if (list[i] && (list[i].override || list[i].staged)) return true
  return false
}

// History while closed: the board's Vcore ("Vcore 1.16 V", Model.cpuVcore's
// text) when the board has the sensor, else the newest chart sample
// (Model.cpuLiveSummary, "3386 MHz avg · 57 °C · 20 W"). Parts.
function historySummary(vcoreText, liveText) {
  var s = String(vcoreText || "")
  if (s === "") s = String(liveText || "")
  return partsOf(s)
}

// A plain string as parts: figures n, words w (lib/tokens.js parts(), kept
// here so this file needs no import).
var NUMBER_RE = /^[−+±-]?\d[\d.,:]*%?$/
function partsOf(text) {
  var s = String(text === null || text === undefined ? "" : text).trim()
  if (s === "") return []
  var out = [], words = []
  var toks = s.split(/\s+/)
  for (var i = 0; i < toks.length; i++) {
    if (NUMBER_RE.test(toks[i])) {
      if (words.length) { out.push([words.join(" "), "w"]); words = [] }
      out.push([toks[i], "n"])
    } else words.push(toks[i])
  }
  if (words.length) out.push([words.join(" "), "w"])
  return out
}

// ---- the per-core test line ------------------------------------------------

// The prose under "Test Curve Optimizer per core": what the profile's last
// CPU run was, and what the per-core test would check. `profile` is the
// status' profile entry (its cpu_test), `co` the all-core offset shown.
// `words`: {last: "%1’s last CPU run was %2 on all cores.", lastFail:
// "%1’s last CPU run failed after %2 on all cores.", none: "%1 has no CPU
// run yet.", at: "The per-core test checks each core at %1.", each: "The
// per-core test checks each core in turn."}.
function testLine(profile, co, words) {
  var w = words || {}
  var name = profile ? plain(profile.name) : ""
  if (profile && profile.builtin) name = sentence(name)
  var r = profile && profile.cpu_test && typeof profile.cpu_test === "object" ? profile.cpu_test : null
  var s = r ? num(r.seconds) : null
  var dur = s === null ? "" : s < 60 ? Math.round(s) + " s" : s < 3600 ? Math.round(s / 60) + " min" : (Math.round(s / 360) / 10) + " h"
  var first = ""
  if (name !== "") {
    if (r && dur !== "") first = String(r.passed ? w.last : w.lastFail || w.last || "").replace("%1", name).replace("%2", dur)
    else if (!r) first = String(w.none || "").replace("%1", name)
  }
  var n = num(co) || 0
  var second = n !== 0 ? String(w.at || "").replace("%1", fmtCo(n)) : String(w.each || "")
  return [first, second].filter(function(x) { return x !== "" }).join(" ")
}

if (typeof module !== "undefined") {
  module.exports = {
    identity: identity, figure: figure, editStrip: editStrip, ago: ago,
    stateSummary: stateSummary, stateChanged: stateChanged, STATE_FIELDS: STATE_FIELDS,
    clocksSummary: clocksSummary, clocksChanged: clocksChanged,
    limitsSummary: limitsSummary, limitsChanged: limitsChanged, LIMIT_ORDER: LIMIT_ORDER,
    coSummary: coSummary, coChanged: coChanged, fmtCo: fmtCo,
    historySummary: historySummary, partsOf: partsOf, testLine: testLine
  }
}
