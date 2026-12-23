.pragma library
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

// The profile the daemon copies a built-in into on its first edit (fork_name
// in src/daemon.rs): "custom" while it is missing or still empty, else the
// first free "custom-N".
function forkName(st) {
  var custom = profileOf(st, "custom")
  if (!custom || tuneDiff(custom.tune) === 0) return "custom"
  var n = 2
  while (profileOf(st, "custom-" + n)) n++
  return "custom-" + n
}

// Where an edit on a tuning page lands, and what is known about that
// profile (a built-in forks into forkName's on the first edit; any other
// profile takes the edit itself). null without a status or an active
// profile the status lists. `label` (Model.profileLabel) gives a
// profile's display name; without it, the name itself. The page
// header's edit note (components/EditStrip.qml) reads "Perf active · edits
// save a copy as Custom" / "co-test active · edits save to it
// · ✓ kept and tested 7 h ago", on one line.
//   active   the active profile, by its label ("Perf")
//   target   the profile the edit is saved to, by its label ("Co-test",
//            "Custom")
//   fork     the active profile is a built-in: the edit goes to a copy
//            (no verdict then: the copy is what the edit makes)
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
  if (p.builtin) return { active: named(p.name, true), target: named(forkName(st)), fork: true, verdict: "", state: "" }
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

// Where an edit on a tuning page is saved, by label: the active profile
// itself ("co-test"), its copy ("Custom") while a built-in is active; ""
// without the profile in the status.
function editTarget(st, active, label) {
  var p = profileOf(st, active)
  if (!p) return ""
  return profileName(p.builtin ? forkName(st) : p.name, false, label)
}

// What a change in an open Section does, its hint, in one grammar on the
// CPU, GPU and Fans pages:
//   live     "applies now · saves to Custom" (`target` editTarget's; just
//            "applies now" without one). The CPU and GPU pages no longer
//            say this on a live section (only the exceptions are said).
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
//   a built-in      Perf active · edits save a copy as Custom
//   Custom          Custom active · Perf + 1 change    (Custom accent: the
//                   panel's fork, that many settings off a built-in)
//   the owner's     co-test active · edits save to it  (and the verdict)
// null without the active profile in the status. `words`: {active
// " active", fork "edits save a copy as %1", own "edits save to it",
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
    var t = String(w.fork || "edits save a copy as %1"), at = t.indexOf("%1")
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

// The bottom slot at rest: the page's own last live edit, as plain dim
// text, while the daemon's message is still the one it was made under or
// the edit's own echo ('Applied "custom"'); "" after anything else (an
// apply from Home, a rule: the panel's toast says those) and with no edit.
function slotText(edit, message) {
  var m = String(message === null || message === undefined ? "" : message)
  if (edit && edit.text && (m === edit.message || (edit.echo && m === edit.echo))) return String(edit.text)
  return ""
}

if (typeof module !== "undefined") {
  module.exports = {
    identity: identity, forkName: forkName, editStrip: editStrip, ago: ago, profileName: profileName,
    editTarget: editTarget, editHint: editHint,
    modelName: modelName, tuneDiff: tuneDiff, closestBuiltin: closestBuiltin, headerNote: headerNote,
    tierClocks: tierClocks, editEvent: editEvent, slotText: slotText
  }
}
