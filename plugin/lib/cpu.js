// Pure helpers for the CPU page's A+B layout: the header line, the
// "Changes save to …" strip and each Section's one-line summary. No QML
// types and no .import, so tests/cpu.test.js loads it under node; the page
// hands in what Model.js already computed (limit and clock views, the
// policy view, the idle cap) and gets back strings or Segments parts
// ([text, kind]; kinds in lib/tokens.js: w word, n figure, h hint, u
// urgent, a accent). A summary value that differs from stock is accent
// (kind a); the Section shows the stock setting in its tooltip.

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
// "Ryzen 5 8500G · 2 Zen 4 + 4 Zen 4c" (short: the clocks under the
// corner figure share the row); "Ryzen 7 7700 · 8 cores" without dense
// cores; the model alone without a core list; "" without a CPU block.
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
  if (c.knobs && c.knobs.has_dense && dense > 0) topo = fast + " Zen 4 + " + dense + " Zen 4c"
  else if (cores.length > 0) topo = cores.length + (cores.length === 1 ? " core" : " cores")
  return [model, topo].filter(function(s) { return s !== "" }).join(" · ")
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
// status or an active profile the status lists. `label` (Model.profileLabel)
// gives a profile's display name; without it, the name itself. The page
// header's edit note (components/EditStrip.qml) reads "Perf is active ·
// editing saves a copy as Custom" / "co-test is active · edits save to it
// · ✓ kept and tested 7 h ago", on one line.
//   active   the active profile, by its label ("Perf")
//   target   the profile the edit is saved to, by its label ("Co-test",
//            "Custom")
//   fork     the active profile is a built-in: the edit goes to custom
//            (no verdict then: custom is what the edit makes)
//   verdict  the target's state in words, `words` keys:
//              keptTested  "kept and tested %1" (when)
//              tested      "tested %1"
//              failed      "test failed %1"
//              kept        "kept, not tested"
//              unkept      "not kept yet" (risky, never confirmed)
//              untested    "not tested"
//              perCoreUntested  "per-core untested": the profile sets
//                          Curve Optimizer and no per-core run passed
//                          (`untested`, Model.perCoreUntested, says so);
//                          the words Home's state sentence uses (an
//                          all-core pass is the Test page's "all-core
//                          only"), so the note stays one line
//   state    "pass" (✓) | "fail" (urgent) | "" (dim)
// Built-ins by their label ("Perf"), the owner's profiles as typed
// ("co-test"), the panel's own fork profile as a name ("Custom").
function profileName(n, builtin, label) {
  var s = plain(typeof label === "function" ? label(n) : n)
  return s === "custom" ? "Custom" : builtin ? sentence(s) : s
}

function editStrip(st, active, words, label, untested) {
  var w = words || {}
  var p = profileOf(st, active)
  if (!p) return null
  var say = function(key, arg) { return String(w[key] || key).replace("%1", arg === undefined ? "" : arg).trim() }
  var named = function(n, builtin) { return profileName(n, builtin, label) }
  if (p.builtin) return { active: named(p.name, true), target: named("custom"), fork: true, verdict: "", state: "" }
  var newest = null
  var tests = [p.cpu_test, p.gpu_test, p.cpu_per_core_test]
  var failed = false
  for (var i = 0; i < tests.length; i++) {
    var r = tests[i]
    if (!r || typeof r !== "object") continue
    if (!r.passed) failed = true
    if (newest === null || (num(r.time) || 0) > (num(newest.time) || 0)) newest = r
  }
  var when = newest ? ago(newest.time, st.time) : ""
  var out = { active: named(p.name), target: named(p.name), fork: false, verdict: "", state: "" }
  if (failed) { out.verdict = say("failed", when); out.state = "fail" }
  else if (newest && typeof untested === "function" && untested(p)) out.verdict = say("perCoreUntested")
  else if (newest && p.risky && p.confirmed) { out.verdict = say("keptTested", when); out.state = "pass" }
  else if (newest && p.risky) { out.verdict = say("tested", when); out.state = "pass" }
  else if (p.risky && p.confirmed) out.verdict = say("kept")
  else if (p.risky) out.verdict = say("unkept")
  // A safe profile carries no test words (round 27: only risky profiles do);
  // a failure above is a fault and still shows.
  return out
}

// The strip's sentence as parts, the profile names bold: `template` with
// %1 the active profile and %2 the target ("%1 is active · editing saves a
// copy as %2" → [{text: "Perf", name: true}, {text: " is active · editing
// saves a copy as "}, {text: "Custom", name: true}]). Empty texts dropped.
function stripParts(template, active, target) {
  var t = String(template || "")
  var out = []
  var re = /%([12])/g
  var at = 0, m
  while ((m = re.exec(t)) !== null) {
    if (m.index > at) out.push({ text: t.substring(at, m.index), name: false })
    var n = m[1] === "1" ? active : target
    if (n) out.push({ text: String(n), name: true })
    at = m.index + 2
  }
  if (at < t.length) out.push({ text: t.substring(at), name: false })
  return out
}

// Where an edit on a tuning page is saved, by label: the active profile
// itself ("co-test"), "Custom" while a built-in is active (the first edit
// forks it); "" without the profile in the status.
function editTarget(st, active, label) {
  var p = profileOf(st, active)
  if (!p) return ""
  return p.builtin ? "Custom" : profileName(p.name, false, label)
}

// What a change in an open Section does, its hint, in one grammar on the
// CPU, GPU and Fans pages:
//   live     "applies now · saves to Custom" (`target` editTarget's; just
//            "applies now" without one)
//   staged   "needs Apply · reverts in 20 s unless kept" (`seconds` the
//            daemon's confirm_seconds; "needs Apply" without it)
// `words`: {live, liveBare, staged, stagedBare} with %1.
function editHint(staged, target, seconds, words) {
  var w = words || {}
  if (staged) {
    var s = num(seconds)
    return s !== null && s > 0 ? String(w.staged || "needs Apply · reverts in %1 s unless kept").replace("%1", fmt(s, 0))
      : String(w.stagedBare || "needs Apply")
  }
  return target ? String(w.live || "applies now · saves to %1").replace("%1", target) : String(w.liveBare || "applies now")
}

// A changed value says what it was, right after it while the summary
// stays short ("max 4500 MHz (stock 5273)"); past `budget` characters
// the Section's tooltip says it instead. `words.was` "(stock %1)",
// `words.budget` the summary's room in characters (SUMMARY_CHARS).
var SUMMARY_CHARS = 40
function wasPart(text, words) {
  return [String((words && words.was) || "(stock %1)").replace("%1", text), "h"]
}
function partsChars(parts) {
  var n = 0
  for (var i = 0; i < parts.length; i++) n += String(parts[i][0]).length + (i > 0 ? 1 : 0)
  return n
}
// `build(note)` makes the summary with the stock note (note true) or
// without; the note one when it fits.
function fitWas(build, words) {
  var withNote = build(true)
  var budget = num(words && words.budget)
  return partsChars(withNote) <= (budget !== null ? budget : SUMMARY_CHARS) ? withNote : build(false)
}

// ---- section summaries -----------------------------------------------------

// Every summary is Segments parts. A value that differs from stock is kind
// a (accent): the Section draws it so, and its tooltip names the stock
// setting (the *StockText functions, "stock: …"). "Stock" is the knob as
// it was before the daemon first wrote it: the status' cpu.stock (an
// older daemon has none: then a field the profile's tune sets counts as
// changed, the stock being unknown).

function hasStock(stock, field) {
  return !!stock && typeof stock === "object" && stock[field] !== null && stock[field] !== undefined
}

// Whether the Power state field `field` (pstate_mode, governor, epp,
// boost, smt) differs from stock: the knob now against cpu.stock, else
// (no stock known) whether the tune sets it.
function stateDiffers(knobs, stock, tune, field) {
  var k = knobs || {}
  if (hasStock(stock, field)) {
    var now = k[field]
    if (now === null || now === undefined) return false
    return String(now) !== String(stock[field])
  }
  var c = tune && tune.cpu ? tune.cpu : null
  return !!c && c[field] !== null && c[field] !== undefined
}

// The policy word: the EPP while it is free (active mode, not pinned by
// the performance governor), else the governor, else the EPP.
function policyWord(k, eppFree) {
  var epp = k.epp ? plain(k.epp).replace(/_/g, " ") : ""
  var gov = k.governor ? plain(k.governor) : ""
  return eppFree && epp !== "" ? epp : gov !== "" ? gov : epp
}

// Power state: "performance · boost on" (the pstate mode first only while
// it is off stock: "Passive · schedutil · boost on"), then "SMT off" and the
// C-state cap ("≤C2") when not at their defaults, as items {text,
// changed}: an item off stock (`stock` cpu.stock, `tune` the active
// profile's; see stateDiffers) is changed, a C-state cap always (no cap
// is stock). `policy` is Model.cpuPolicyView(knobs); `idleMax`
// Model.idleMax(knobs). A changed item carries `was`, its stock word
// ("performance"), when cpu.stock has it. [] without knobs.
function stateItems(knobs, policy, idleMax, stock, tune) {
  var k = knobs
  if (!k) return []
  var p = policy || {}
  var s = stock && typeof stock === "object" ? stock : null
  var d = function(f) { return stateDiffers(k, stock, tune, f) }
  var items = []
  // The amd-pstate mode is named only off stock ("Passive"): at stock it
  // is the driver's plumbing, not a state the owner picks.
  if (k.pstate_mode && d("pstate_mode")) items.push({ text: plain(k.pstate_mode), changed: true, was: s && s.pstate_mode ? plain(s.pstate_mode) : "" })
  var word = policyWord(k, p.eppEnabled)
  var stockWord = s ? policyWord(s, String(s.pstate_mode || "") === "active" && String(s.governor || "") !== "performance") : ""
  if (word !== "") items.push({ text: word, changed: d("governor") || d("epp"), was: stockWord })
  var boostWas = s && s.boost !== null && s.boost !== undefined ? (s.boost ? "boost on" : "boost off") : ""
  if (k.boost !== undefined && k.boost !== null) items.push({ text: k.boost ? "boost on" : "boost off", changed: d("boost"), was: boostWas })
  var smtOn = k.smt_active === true || k.smt === "on"
  var smtKnown = k.smt_active !== undefined || k.smt !== undefined
  if (smtKnown && (!smtOn || d("smt"))) items.push({ text: smtOn ? "SMT on" : "SMT off", changed: d("smt"), was: s && s.smt ? "SMT " + plain(s.smt) : "" })
  if (idleMax) items.push({ text: "≤" + plain(idleMax), changed: true, was: "" })
  return items
}

// The items as parts with "·" between: changed ones accent, the rest
// words (the dot itself never takes the accent). With `note`, the one
// changed item's stock word after it ("(stock performance)").
function itemParts(items, note, words) {
  var out = []
  var changed = items.filter(function(it) { return it.changed })
  for (var i = 0; i < items.length; i++) {
    if (i > 0) out.push(["·", "w"])
    out.push([items[i].text, items[i].changed ? "a" : "w"])
    if (note && changed.length === 1 && items[i].changed && items[i].was) out.push(wasPart(items[i].was, words))
  }
  return out
}

// `words`: {was, budget} (fitWas): one changed item says what it was
// while the line stays short; the tooltip has the stock line otherwise.
function stateSummary(knobs, policy, idleMax, stock, tune, words) {
  var items = stateItems(knobs, policy, idleMax, stock, tune)
  return fitWas(function(note) { return itemParts(items, note, words) }, words)
}

function stateChanged(knobs, policy, idleMax, stock, tune) {
  return stateItems(knobs, policy, idleMax, stock, tune).some(function(it) { return it.changed })
}

// The Power state at stock in the summary's words ("performance · boost
// on"); the pstate mode ("Active · …") only when `knobs` has it off stock,
// so the stock line answers the summary word for word. "" without
// cpu.stock.
function stateStockText(stock, knobs) {
  var s = stock && typeof stock === "object" ? stock : null
  if (!s) return ""
  var parts = []
  var k = knobs && typeof knobs === "object" ? knobs : null
  if (s.pstate_mode && k && k.pstate_mode && String(k.pstate_mode) !== String(s.pstate_mode)) parts.push(plain(s.pstate_mode))
  var word = policyWord(s, String(s.pstate_mode || "") === "active" && String(s.governor || "") !== "performance")
  if (word !== "") parts.push(word)
  if (s.boost !== null && s.boost !== undefined) parts.push(s.boost ? "boost on" : "boost off")
  if (s.smt && s.smt !== "on") parts.push("SMT " + plain(s.smt))
  return parts.join(" · ")
}

// A view's figure: the value in force, else the stock one; null with
// neither.
function figureOf(view) {
  var v = view ? num(view.value) : null
  if (v === null && view) v = num(view.stock)
  return v
}

// A view (Model.cpuClockView / limitView) whose value in force differs
// from its stock one; with no stock figure, one the profile sets or
// stages.
function viewDiffers(view) {
  if (!view) return false
  var v = num(view.value), s = num(view.stock)
  if (v === null) return false
  if (s === null) return !!(view.set || view.staged)
  return Math.round(v) !== Math.round(s)
}

// Clocks: the configured limits, "min 2394 MHz · max stock" ("stock" at
// the driver's maximum, else the cap's figure: "max 4500 MHz"); a Zen 4c
// ceiling of its own after it ("max Zen 4c 3000 MHz") only while off its
// stock. A figure off stock is accent, its stock figure after it when it
// is the only one and fits ("max 4500 MHz (stock 5273)", fitWas).
// `views`: {min, max, max_dense} from Model.cpuClockView; `words`: {min,
// max, maxDense, stock, was, budget}. [] with no figure.
function clocksSummary(views, words) {
  var v = views || {}
  var w = words || {}
  var lo = figureOf(v.min), hi = figureOf(v.max), dense = figureOf(v.max_dense)
  var off = { min: lo !== null && viewDiffers(v.min), max: hi !== null && viewDiffers(v.max),
    max_dense: dense !== null && viewDiffers(v.max_dense) }
  var offCount = (off.min ? 1 : 0) + (off.max ? 1 : 0) + (off.max_dense ? 1 : 0)
  return fitWas(function(note) {
    var out = []
    var was = function(stem) {
      var s = v[stem] ? num(v[stem].stock) : null
      if (note && offCount === 1 && off[stem] && s !== null) out.push(wasPart(fmt(s, 0), w))
    }
    if (lo !== null) { out.push([w.min || "min", "w"], [fmt(lo, 0), off.min ? "a" : "n"], ["MHz", "w"]); was("min") }
    if (hi !== null) {
      if (out.length) out.push(["·", "w"])
      if (off.max) { out.push([w.max || "max", "w"], [fmt(hi, 0), "a"], ["MHz", "w"]); was("max") }
      else out.push([(w.max || "max") + " " + (w.stock || "stock"), "w"])
    }
    if (off.max_dense) {
      if (out.length) out.push(["·", "w"])
      out.push([w.maxDense || "max Zen 4c", "w"], [fmt(dense, 0), "a"], ["MHz", "w"])
      was("max_dense")
    }
    return out
  }, w)
}

function clocksChanged(views) {
  var v = views || {}
  return viewDiffers(v.min) || viewDiffers(v.max) || viewDiffers(v.max_dense)
}

// The clocks at stock: "min 2394 MHz · max 5273 MHz" (the views' stock
// figures); "" with none.
function clocksStockText(views, words) {
  var v = views || {}
  var w = words || {}
  var out = []
  var lo = v.min ? num(v.min.stock) : null, hi = v.max ? num(v.max.stock) : null
  if (lo !== null) out.push((w.min || "min") + " " + fmt(lo, 0) + " MHz")
  if (hi !== null) out.push((w.max || "max") + " " + fmt(hi, 0) + " MHz")
  return out.join(" · ")
}

// The limits a profile can set, in the order the summary counts them;
// PPT (fast) is the one it shows.
var LIMIT_ORDER = [
  { stem: "fast", label: "PPT", unit: "W" },
  { stem: "slow", label: "PPT slow", unit: "W" },
  { stem: "tctl", label: "Temp", unit: "°C" },
  { stem: "tdc", label: "TDC", unit: "A" },
  { stem: "edc", label: "EDC", unit: "A" },
  { stem: "stapm", label: "STAPM", unit: "W" }
]

// The limits whose value in force differs from stock (set or staged; one
// set to its own stock figure is no change), by stem.
function changedLimits(views) {
  var v = views || {}
  var out = []
  for (var i = 0; i < LIMIT_ORDER.length; i++) {
    var lv = v[LIMIT_ORDER[i].stem]
    if (lv && (lv.set || lv.staged) && viewDiffers(lv)) out.push(LIMIT_ORDER[i].stem)
  }
  return out
}

// Power limits: the package power now against the PPT limit, "15 / 88 W
// PPT". `views`: {fast, slow, stapm, tctl, tdc, edc} from Model.limitView;
// `reason` Model.smuDisabledReason ("" when usable); `live` the package
// power now (status cpu.reading.package_w; without it no "15 /").
//   unusable            [unavailable h]
//   a value held        [held until reboot u] (only a reboot restores it)
//   all at stock        "15 / 88 W PPT · stock"; "15 / 88 W (AMD spec)"
//                       while the figure is AMD's spec value (no limit
//                       read back; `words.spec`): the spec is the stock
//                       figure, so no "stock" after it
//   off stock           "15 / 120 W PPT" (120 accent while PPT is off
//                       stock; "(stock 88)" after it when PPT is the only
//                       change, fitWas), then "+2 more" (accent) for the other
//                       limits off stock (PPT slow counts only while PPT
//                       itself is not: the pair reads as one)
// `words`: {stock, unavailable, held, more ("+%1 more"), was, budget}.
function limitsSummary(views, reason, words, live) {
  var w = words || {}
  var v = views || {}
  if (reason) return [[w.unavailable || "unavailable", "h"]]
  for (var h = 0; h < LIMIT_ORDER.length; h++) {
    var hv = v[LIMIT_ORDER[h].stem]
    if (hv && hv.held) return [[w.held || "held until reboot", "u"]]
  }
  var changed = changedLimits(v)
  var pptSet = changed.indexOf("fast") >= 0
  var others = changed.filter(function(stem) { return stem !== "fast" && !(pptSet && stem === "slow") })
  var ppt = figureOf(v.fast), now = num(live)
  var pptStock = v.fast ? num(v.fast.stock) : null
  // The figure is AMD's spec value, not a limit read back from the SMU
  // (no value in force, the stock one from the spec table): "88 W (AMD
  // spec)".
  var pptSpec = !!v.fast && num(v.fast.value) === null && v.fast.stockSpec === true
  return fitWas(function(note) {
    var out = []
    if (ppt !== null) {
      if (now !== null) out.push([fmt(now, 0), "n"], ["/", "w"])
      out.push([fmt(ppt, 0), pptSet ? "a" : "n"], [pptSpec ? (w.spec || "W (AMD spec)") : "W PPT", "w"])
      if (note && pptSet && others.length === 0 && pptStock !== null) out.push(wasPart(fmt(pptStock, 0), w))
    }
    if (others.length > 0) out.push([String(w.more || "+%1 more").replace("%1", others.length), "a"])
    if (changed.length === 0 && !(pptSpec && ppt !== null)) {
      if (out.length) out.push(["·", "w"])
      out.push([w.stock || "stock", "w"])
    }
    return out
  }, w)
}

// Off stock: a limit set or staged to something other than its stock
// figure, or one the SMU holds (another profile's until reboot, or the
// active profile's own with no stock to go back to).
function limitsChanged(views) {
  var v = views || {}
  for (var k in v) if (Object.prototype.hasOwnProperty.call(v, k) && v[k] && (v[k].held || v[k].heldOwn)) return true
  return changedLimits(v).length > 0
}

// The stock figures of the limits off stock, "PPT 88 W · Temp 95 °C"
// ("—" for one with no stock figure); "" while none is.
function limitsStockText(views) {
  var v = views || {}
  var changed = changedLimits(v)
  return LIMIT_ORDER.filter(function(o) { return changed.indexOf(o.stem) >= 0 }).map(function(o) {
    var s = num(v[o.stem].stock)
    return o.label + " " + (s === null ? "—" : fmt(s, 0) + " " + o.unit)
  }).join(" · ")
}

// Curve Optimizer: "all cores −5 (stock 0)", then "· 2 per core" when
// cores have their own (no stock note then: the tooltip has it); "stock"
// with neither. The offsets are accent (stock is 0 on every core).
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
  if (a !== 0 && own === 0) out.push(wasPart("0", w))
  if (own > 0) {
    out.push(["·", "w"], [String(own), "a"], [String(w.perCore || "%1 per core").replace("%1", "").trim(), "w"])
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

// ---- the redesigned page (header line, chart, bottom slot) ------------------

// The model alone, "Ryzen 5 8500G": the subtitle's lead (the core layout
// is the Curve Optimizer grid's tiers).
function modelName(st) {
  var c = st ? st.cpu : null
  if (!c) return ""
  return plain(c.model || "").replace(/^AMD\s+/, "").replace(/\s+w\/.*$/, "").replace(/\s+\d+-Core Processor$/, "").trim()
}

// How many settings two tunes set differently: every leaf of the tune
// objects ({cpu: {...}, smu: {co_cores: {...}}, ...}); null, a missing key
// and an empty object all mean "not set".
function tuneDiff(a, b) {
  var isObj = function(v) { return v !== null && typeof v === "object" && !Array.isArray(v) }
  var unset = function(v) { return v === null || v === undefined || (isObj(v) && Object.keys(v).length === 0) }
  var walk = function(x, y) {
    if (isObj(x) || isObj(y)) {
      var keys = {}, k, n = 0
      if (isObj(x)) for (k in x) keys[k] = true
      if (isObj(y)) for (k in y) keys[k] = true
      for (k in keys) n += walk(isObj(x) ? x[k] : undefined, isObj(y) ? y[k] : undefined)
      return n
    }
    if (unset(x) && unset(y)) return 0
    if (unset(x) !== unset(y)) return 1
    var nx = num(x), ny = num(y)
    if (nx !== null && ny !== null) return Math.abs(nx - ny) < 1e-6 ? 0 : 1
    return String(x) === String(y) ? 0 : 1
  }
  return walk(a, b)
}

// The built-in a profile is closest to (the one a fork most likely came
// from: the daemon copies the built-in, then the edit lands), as {name,
// count}; null without built-ins or past `maxCount` (default 8) changes,
// where "Perf + 12 changes" would say nothing.
function closestBuiltin(st, name, maxCount) {
  var p = profileOf(st, name)
  if (!p) return null
  var list = st && Array.isArray(st.profiles) ? st.profiles : []
  var best = null
  for (var i = 0; i < list.length; i++) {
    var b = list[i]
    if (!b || !b.builtin || b.name === p.name) continue
    var n = tuneDiff(p.tune, b.tune)
    if (best === null || n < best.count) best = { name: String(b.name), count: n }
  }
  var cap = num(maxCount) !== null ? num(maxCount) : 8
  return best && best.count <= cap ? best : null
}

// The page subtitle after the part's name: what is active and where an
// edit goes, as {parts: [{text, kind}], verdict, state} (kind "w" dim
// words, "name" a profile in fg, "a" accent; verdict and state are
// editStrip's, for the owner's own profile only):
//   staged          Perf active · 1 change waiting for Apply   (accent)
//   a built-in      Perf active · an edit saves a copy as Custom
//   Custom          Custom active · Perf + 1 change    (Custom accent: the
//                   panel's fork, that many settings off a built-in)
//   the owner's     co-test active · edits save to it  (and the verdict)
// null without the active profile in the status. `words`: {active
// " active", fork "an edit saves a copy as %1", own "edits save to it",
// derived "%1 + %2", same "same as %1", change(n) "1 change", waiting(n)
// "1 change waiting for Apply", verdicts (editStrip's words)}.
function headerNote(st, active, stagedCount, words, label, untested) {
  var w = words || {}
  var strip = editStrip(st, active, w.verdicts || {}, label, untested)
  if (!strip) return null
  var call = function(f, n, fallback) { return typeof f === "function" ? String(f(n)) : fallback }
  var out = { parts: [{ text: strip.active, kind: "name" }, { text: String(w.active || " active") + " · ", kind: "w" }],
    verdict: "", state: "" }
  var n = num(stagedCount) || 0
  if (n > 0) {
    out.parts.push({ text: call(w.waiting, n, n + (n === 1 ? " change" : " changes") + " waiting for Apply"), kind: "a" })
    return out
  }
  if (strip.fork) {
    var t = String(w.fork || "an edit saves a copy as %1"), at = t.indexOf("%1")
    out.parts.push({ text: at < 0 ? t : t.substring(0, at), kind: "w" })
    if (at >= 0) {
      out.parts.push({ text: strip.target, kind: "name" })
      if (at + 2 < t.length) out.parts.push({ text: t.substring(at + 2), kind: "w" })
    }
    return out
  }
  var base = String(active) === "custom" ? closestBuiltin(st, active) : null
  if (base) {
    var bl = profileName(base.name, true, label)
    if (base.count > 0) out.parts[0].kind = "a"
    out.parts.push({ kind: "w", text: base.count === 0 ? String(w.same || "same as %1").replace("%1", bl)
      : String(w.derived || "%1 + %2").replace("%1", bl)
        .replace("%2", call(w.change, base.count, base.count + (base.count === 1 ? " change" : " changes"))) })
    return out
  }
  out.parts.push({ text: String(w.own || "edits save to it"), kind: "w" })
  out.verdict = strip.verdict
  out.state = strip.state
  return out
}

// Each core tier's clock now, {fast, dense} in MHz (null when unknown):
// the daemon's averaged tier_mhz, else the mean of each tier's threads.
function tierClocks(st) {
  var c = st ? st.cpu : null
  var r = c ? c.reading : null
  var out = { fast: null, dense: null }
  if (!r) return out
  if (r.tier_mhz && typeof r.tier_mhz === "object") {
    out.fast = num(r.tier_mhz.fast)
    out.dense = num(r.tier_mhz.dense)
    if (out.fast !== null || out.dense !== null) return out
  }
  var tierOf = {}
  var cores = Array.isArray(c.cores) ? c.cores : []
  for (var i = 0; i < cores.length; i++) {
    var ids = cores[i] && Array.isArray(cores[i].cpus) ? cores[i].cpus : [cores[i] ? cores[i].cpu : null]
    for (var j = 0; j < ids.length; j++) tierOf[String(ids[j])] = cores[i].tier === "dense" ? "dense" : "fast"
  }
  var sum = { fast: 0, dense: 0 }, n = { fast: 0, dense: 0 }
  var threads = Array.isArray(r.threads) ? r.threads : []
  for (var k = 0; k < threads.length; k++) {
    var t = tierOf[String(threads[k].cpu)], m = num(threads[k].mhz)
    if (!t || m === null || m <= 0) continue
    sum[t] += m
    n[t]++
  }
  if (n.fast) out.fast = sum.fast / n.fast
  if (n.dense) out.dense = sum.dense / n.dense
  return out
}

// The bottom slot's line for a live edit: "Max Zen 4 → 4800 MHz · saved
// to Custom", "→ stock" for a reset. `words`: {saved "saved to %1",
// stock "stock"}.
function editEvent(label, value, unit, target, words) {
  var w = words || {}
  var v = num(value)
  var shown = value === null || value === undefined ? String(w.stock || "stock")
    : v !== null ? fmt(v, 0) + (unit || "") : plain(value)
  var s = plain(label) + " → " + shown
  return target ? s + " · " + String(w.saved || "saved to %1").replace("%1", target) : s
}

// The bottom slot at rest: the last thing that happened. The page's last
// edit (lib/live.js) while the daemon's message is still the one it was
// made under or the edit's own echo ('Applied "custom"'); after anything
// else (an apply from Home, a rule) the daemon's message as the panel
// words it (`shown`, Model.daemonMessage).
function slotText(edit, message, shown) {
  var m = String(message === null || message === undefined ? "" : message)
  if (edit && edit.text && (m === edit.message || (edit.echo && m === edit.echo))) return String(edit.text)
  return String(shown || "")
}

if (typeof module !== "undefined") {
  module.exports = {
    identity: identity, figure: figure, editStrip: editStrip, ago: ago, profileName: profileName,
    stripParts: stripParts, editTarget: editTarget, editHint: editHint, SUMMARY_CHARS: SUMMARY_CHARS, wasPart: wasPart,
    partsChars: partsChars, fitWas: fitWas,
    stateSummary: stateSummary, stateChanged: stateChanged, stateStockText: stateStockText, stateDiffers: stateDiffers,
    clocksSummary: clocksSummary, clocksChanged: clocksChanged, clocksStockText: clocksStockText, viewDiffers: viewDiffers,
    limitsSummary: limitsSummary, limitsChanged: limitsChanged, limitsStockText: limitsStockText, LIMIT_ORDER: LIMIT_ORDER,
    coSummary: coSummary, coChanged: coChanged, fmtCo: fmtCo,
    historySummary: historySummary, partsOf: partsOf,
    modelName: modelName, tuneDiff: tuneDiff, closestBuiltin: closestBuiltin, headerNote: headerNote,
    tierClocks: tierClocks, editEvent: editEvent, slotText: slotText
  }
}
