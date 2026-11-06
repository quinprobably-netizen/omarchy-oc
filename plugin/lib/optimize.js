// Pure helpers for the Curve Optimizer search (the daemon's status.optimize,
// src/optimize.rs): the Test page's optimizer view and the CPU page's entry
// line. No QML types and no imports, so tests/optimize.test.js loads it
// under node.
//
// status.optimize: {state: "idle" | "running" | "paused" | "done" |
// "failed" | "stopped", profile ("auto-co"), from, options, current:
// {phase: "search" | "confirm" | "final", core, offset, seconds, started,
// elapsed} | null, cores: [{core, start, state: "waiting" | "testing" |
// "search" | "confirm" | "done" | "failed", offset, best, deepest, trials:
// [{offset, phase, passed, errors, crashed?}]}], final: {attempts, trials},
// result: {core: offset} | null, eta, message, started, finished, loaded,
// estimate, available}. An older daemon sends no `optimize`.
//
// The result is a set of CANDIDATE offsets, not a verdict: each core's
// value is backed off from the deepest one that passed (`deepest`) by the
// job's margin (options.margin steps, one by default), and the daemon
// records only the all-core check on auto-co, so the profile reads
// "per-core untested" until a normal per-core test passes on it.

// The Test page's view key (the tab next to the test kinds).
var VIEW = "optimize"

function num(v) {
  if (typeof v === "number") return isFinite(v) ? v : null
  if (typeof v === "string" && v.trim() !== "") { var n = Number(v); return isFinite(n) ? n : null }
  return null
}

function fmtCo(v) {
  var n = num(v)
  if (n === null) return "—"
  if (n < 0) return "−" + Math.abs(n)
  return n > 0 ? "+" + n : "0"
}

function job(st) {
  return st && st.optimize && typeof st.optimize === "object" ? st.optimize : null
}

// "" when the daemon has no optimizer (older daemon or offline).
function state(st) {
  var j = job(st)
  return j ? String(j.state || "") : ""
}

function running(st) { return state(st) === "running" }

// Running or paused: the search still owns its profile.
function active(st) {
  var s = state(st)
  return s === "running" || s === "paused"
}

// The opener's ask (root.pageArgs.kind): "optimize" (or "auto",
// "auto-co") opens the optimizer view; "" otherwise.
function viewArg(args) {
  var k = args && typeof args === "object" && args.kind !== undefined && args.kind !== null ? String(args.kind).toLowerCase() : ""
  return k === "optimize" || k === "auto" || k === "auto-co" ? VIEW : ""
}

// A long span, rough: "~45 min", "~2 h", "~2.5 h" (half hours from 1 h);
// "" when unknown.
function fmtAbout(seconds) {
  var s = num(seconds)
  if (s === null || s <= 0) return ""
  if (s < 3600) return "~" + Math.max(5, Math.round(s / 300) * 5) + " min"
  var h = Math.round(s / 1800) / 2
  return "~" + h + " h"
}

// What is left: "1 h 40 min", "12 min", "under a minute".
function fmtLeft(seconds) {
  var s = num(seconds)
  if (s === null) return ""
  var m = Math.round(Math.max(0, s) / 60)
  if (m < 1) return "under a minute"
  if (m < 60) return m + " min"
  return Math.floor(m / 60) + " h" + (m % 60 ? " " + (m % 60) + " min" : "")
}

function coreEntry(j, core) {
  var list = j && j.cores ? j.cores : []
  for (var i = 0; i < list.length; i++) if (list[i] && Number(list[i].core) === Number(core)) return list[i]
  return null
}

function lastTrial(c) {
  var t = c && c.trials ? c.trials : []
  return t.length ? t[t.length - 1] : null
}

// A trial under a tile: "−10 ✓" for a pass, "failed −15" for a failure
// (`failedAt` "failed %1": the tile's sub line is dim, and a ✗ on this
// page is always urgent, so a failure is a word here); "" for none.
function trialText(t, failedAt) {
  if (!t) return ""
  if (t.passed) return fmtCo(t.offset) + " ✓"
  return String(failedAt || "failed %1").replace("%1", fmtCo(t.offset))
}

// Model.coreTiles output with the search on top, for a results-only
// CoreGrid (showClock false, verdictLines 2): the big figure is the offset
// under test or found, `test` "run" (the core under test), "pass" (done),
// "fail" (failed) or null; `verdictText` the state word ("testing", "✓",
// "✗", `words.waiting`); `verdictSub` what bounds it: a done core's
// deepest pass when the result was backed off from it ("passed −25",
// `words.deepest`), else its failure; the last pass of the core under
// test; a failure as `words.failedAt` ("failed −15"). A core outside the
// search keeps its tile's value and `words.skipped`.
function tiles(coreTiles, j, words) {
  var w = words || {}
  var deepestTpl = w.deepest !== undefined ? String(w.deepest) : "passed %1"
  var failedAt = w.failedAt !== undefined ? String(w.failedAt) : "failed %1"
  var testing = w.testing !== undefined ? String(w.testing) : "testing"
  var waiting = w.waiting !== undefined ? String(w.waiting) : "waiting"
  var skipped = w.skipped !== undefined ? String(w.skipped) : "—"
  return (coreTiles || []).map(function(t) {
    var out = {}
    for (var k in t) out[k] = t[k]
    out.override = false
    out.staged = false
    out.errors = 0
    var c = coreEntry(j, t.core)
    if (c === null) {
      out.test = null
      out.verdictText = skipped
      out.verdictSub = ""
      return out
    }
    var s = String(c.state || "")
    var off = num(c.offset)
    if (off !== null) out.co = off
    var last = lastTrial(c)
    out.test = s === "testing" ? "run" : s === "done" ? "pass" : s === "failed" ? "fail" : null
    // A core the search will not reach any more (it failed or stopped): "—".
    var over = !!j && (j.state === "failed" || j.state === "stopped")
    out.verdictText = s === "testing" ? testing : s === "done" ? "✓" : s === "failed" ? "✗" : over ? skipped : waiting
    if (s === "done") {
      // Backed off from a deeper pass: that pass. Else the failure just
      // under the result, else the last run.
      var deepest = num(c.deepest)
      var trials = c.trials || []
      var bound = null
      for (var i = trials.length - 1; i >= 0; i--) if (!trials[i].passed) { bound = trials[i]; break }
      out.verdictSub = deepest !== null && off !== null && deepest !== off ? deepestTpl.replace("%1", fmtCo(deepest)) : trialText(bound || last, failedAt)
    } else if (s === "testing") {
      var best = num(c.best)
      out.verdictSub = best !== null ? fmtCo(best) + " ✓" : ""
    } else {
      out.verdictSub = trialText(last, failedAt)
    }
    if (last && last.crashed && s !== "done") out.verdictSub = failedAt.replace("%1", fmtCo(last.offset))
    return out
  })
}

// The card's headline while the search shows. `words`: {core: "Core %1
// at %2", confirm: "Confirming core %1 at %2", final: "All cores
// together", starting, done, failed, stopped, paused}. {text, state: "run" |
// "pass" | "fail" | "paused" | "stopped" | ""}.
function headline(j, words) {
  var w = words || {}
  if (!j) return { text: "", state: "" }
  var s = String(j.state || "")
  var cur = j.current
  if (s === "running") {
    if (!cur) return { text: w.starting || "Starting", state: "run" }
    if (cur.phase === "final") return { text: w.final || "All cores together", state: "run" }
    var tpl = cur.phase === "confirm" ? (w.confirm || "Confirming core %1 at %2") : (w.core || "Core %1 at %2")
    return { text: tpl.replace("%1", String(cur.core)).replace("%2", fmtCo(cur.offset)), state: "run" }
  }
  if (s === "done") return { text: w.done || String(j.message || ""), state: "pass" }
  if (s === "failed") return { text: w.failed || "Search failed", state: "fail" }
  if (s === "paused") return { text: w.paused || "Paused", state: "paused" }
  if (s === "stopped") return { text: w.stopped || "Stopped", state: "stopped" }
  return { text: "", state: "" }
}

// Progress of the whole search, 0..1: load done against load done plus
// the most that is left (the ETA is an upper bound, so this runs behind
// rather than ahead).
function progress(j) {
  if (!j) return 0
  if (j.state === "done") return 1
  var done = loadedSeconds(j)
  var left = num(j.eta) || 0
  return done + left > 0 ? Math.max(0, Math.min(1, done / (done + left))) : 0
}

// Seconds of load the search has done: the finished steps and the one
// under way (a pause adds nothing).
function loadedSeconds(j) {
  if (!j) return 0
  var cur = j.current
  return (num(j.loaded) || 0) + (cur ? (num(cur.elapsed) || 0) : 0)
}

// Seconds left in the step under way, or null.
function stepLeft(j) {
  var cur = j ? j.current : null
  if (!cur) return null
  var s = num(cur.seconds), e = num(cur.elapsed)
  return s === null ? null : Math.max(0, s - (e || 0))
}

// The CPU page's line under the Curve Optimizer grid: {text, button,
// active}. Idle or over: "Search for candidate offsets · ~2 h" (the
// daemon's estimate for the defaults on this profile); running: "Searching
// · core 3 at −20"; paused: the word; done: "Candidate offsets in auto-co".
// `words`: {find, searching, searchingAt ("Searching · core %1 at %2"),
// paused, done}. null when the daemon has no optimizer.
function cpuLine(st, words) {
  var w = words || {}
  var j = job(st)
  if (!j) return null
  var s = String(j.state || "")
  if (s === "running") {
    var cur = j.current
    if (cur && cur.core !== null && cur.core !== undefined)
      return { text: (w.searchingAt || "Searching · core %1 at %2").replace("%1", String(cur.core)).replace("%2", fmtCo(cur.offset)), active: true }
    return { text: w.searching || "Searching", active: true }
  }
  if (s === "paused") return { text: w.paused || "Search paused", active: true }
  var about = fmtAbout(j.estimate)
  var base = s === "done" ? (w.done || "Candidate offsets in auto-co") : (w.find || "Search for candidate offsets")
  return { text: s === "done" ? base : base + (about !== "" ? " · " + about : ""), active: false }
}

// The result as "C0 −25 · C1 −15 …", or "".
function resultText(j) {
  var r = j && j.result && typeof j.result === "object" ? j.result : null
  if (!r) return ""
  return Object.keys(r).sort(function(a, b) { return Number(a) - Number(b) }).map(function(k) { return "C" + k + " " + fmtCo(r[k]) }).join(" · ")
}

// Whether "Use auto-co" is offered: the search is done and its profile
// still exists and is not already the active, kept one.
function canUse(st) {
  var j = job(st)
  if (!j || j.state !== "done") return false
  var name = String(j.profile || "auto-co")
  var list = st.profiles || []
  for (var i = 0; i < list.length; i++) {
    if (!list[i] || list[i].name !== name) continue
    return String(st.active) !== name || !list[i].confirmed
  }
  // Deleted since: nothing to apply.
  return false
}

if (typeof module !== "undefined") {
  module.exports = {
    VIEW: VIEW, job: job, state: state, running: running, active: active, viewArg: viewArg,
    fmtCo: fmtCo, fmtAbout: fmtAbout, fmtLeft: fmtLeft, tiles: tiles, headline: headline, progress: progress,
    stepLeft: stepLeft, loadedSeconds: loadedSeconds, cpuLine: cpuLine, resultText: resultText, canUse: canUse, trialText: trialText
  }
}
