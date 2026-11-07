// Pure helpers for the Test page: the live view of a daemon-run stability
// test from its `test-progress` / `test-done` events, and the results kept
// per profile. No QML types and no imports, so tests/test.test.js can load
// this file under node and pages/Test.qml under QML.
//
// A CPU line is stress::Progress: {t, phase, blocks, errors, blocks_per_s,
// cores:[{core, cpus, blocks, errors, seconds}], done, passed, isa,
// message}, phase "reference" | "all cores" | "core N" | "done". A GPU line:
// {t, mode, phase, iterations, errors, gflops, vram_gbps, adapter,
// message?}. A memory line is memtest::Progress: {t, phase "allocate" |
// "test" | "done", mib, threads, passes, pattern, gbps, gib, errors,
// first_errors?, interrupted, message, summary?}. The daemon adds `kind`
// and `event`.

var KINDS = ["cpu", "cpu-per-core", "gpu", "mem"]

// Segmented values are strings; the request takes the integer.
var LENGTHS = [
  { value: "120", label: "2 min" },
  { value: "600", label: "10 min" },
  { value: "1800", label: "30 min" },
  { value: "3600", label: "1 h" }
]

// Shortest per-core phase, as testrun::MIN_CORE_SECONDS.
var MIN_CORE_SECONDS = 10

// The per-core test is picked by its length PER CORE (the request's
// `core_seconds`); its whole length is the short all-core warm-up
// (testrun::PER_CORE_ALL_SECONDS) plus that for every core.
var CORE_LENGTHS = [
  { value: "300", label: "5 min" },
  { value: "600", label: "10 min" },
  { value: "1200", label: "20 min" }
]
var DEFAULT_CORE_SECONDS = 600
var PER_CORE_ALL_SECONDS = 120

// A run under this is tagged "short": it catches a gross fault, not the
// rare error a long run would.
var SHORT_SECONDS = 1800

// The length picked by default: the shortest run that is not "short".
var DEFAULT_SECONDS = SHORT_SECONDS

function num(v) {
  if (typeof v === "number") return isFinite(v) ? v : null
  if (typeof v === "string" && v.trim() !== "") { var n = Number(v); return isFinite(n) ? n : null }
  return null
}

function plain(s) {
  if (s === null || s === undefined) return ""
  return String(s).replace(/</g, "‹").replace(/>/g, "›")
}

function fmtCo(v) {
  var n = num(v)
  if (n === null) return "—"
  if (n < 0) return "−" + Math.abs(n)
  return n > 0 ? "+" + n : "0"
}

// "3:12", "1:00:00"; null when unknown.
function fmtClock(seconds) {
  var s = num(seconds)
  if (s === null) return "—"
  s = Math.max(0, Math.round(s))
  var h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), sec = s % 60
  var pad = function(n) { return (n < 10 ? "0" : "") + n }
  return h > 0 ? h + ":" + pad(m) + ":" + pad(sec) : m + ":" + pad(sec)
}

// A test length for a history line: "2 min", "1 h", "42 s".
function fmtLength(seconds) {
  var s = num(seconds)
  if (s === null) return ""
  if (s >= 3600 && s % 3600 === 0) return (s / 3600) + " h"
  if (s >= 60) return Math.round(s / 60) + " min"
  return Math.round(s) + " s"
}

// An exact span for the per-core note: "100 s", "10 min", "2 h". Only a
// whole number of minutes or hours changes unit, so nothing is rounded.
function fmtSpan(seconds) {
  var s = num(seconds)
  if (s === null) return ""
  s = Math.round(s)
  if (s >= 3600 && s % 3600 === 0) return (s / 3600) + " h"
  if (s >= 60 && s % 60 === 0) return (s / 60) + " min"
  return s + " s"
}

// The per-core phase length of a `cpu-per-core` run: seconds / cores,
// never under MIN_CORE_SECONDS.
function perCoreSeconds(seconds, cores) {
  var s = num(seconds)
  if (s === null) return null
  var n = Math.max(1, num(cores) || 0)
  return Math.max(MIN_CORE_SECONDS, Math.floor(s / n))
}

// A test's detail line as the panel spells it: the tester's ISA tag
// ("Avx512", "avx2") becomes the vendor spelling.
function fmtDetail(detail) {
  return plain(detail)
    .replace(/\bavx[-_ ]?512\b/gi, "AVX-512")
    .replace(/\bavx[-_ ]?2\b/gi, "AVX2")
    .replace(/\b(\d+) blocks\b(?!\/| total)/g, "$1 blocks total")
}

// "just now", "5 min ago", "2 h ago", "3 d ago"; "" when either time is
// unknown. Both are epoch seconds (status.time and a result's `time`).
function fmtAgo(now, then) {
  var a = num(now), b = num(then)
  if (a === null || b === null || b <= 0) return ""
  var d = Math.max(0, Math.round(a - b))
  if (d < 60) return "just now"
  if (d < 3600) return Math.floor(d / 60) + " min ago"
  if (d < 86400) return Math.floor(d / 3600) + " h ago"
  return Math.floor(d / 86400) + " d ago"
}

// The whole run in seconds, as the daemon plans it: `cpu-per-core` is one
// all-core phase of `seconds` and then each of `cores` alone for
// `coreSeconds` (status.stress.core_seconds), or, when that is unknown (an
// older daemon), seconds / cores, never under MIN_CORE_SECONDS. Null when
// the length is unknown (a CLI run that reported in with stress-begin).
function totalSeconds(kind, seconds, cores, coreSeconds) {
  var s = num(seconds)
  if (s === null) return null
  if (kind !== "cpu-per-core") return s
  var n = Math.max(1, num(cores) || 0)
  return s + n * phaseSeconds(s, n, coreSeconds)
}

// One core's phase of a per-core run: `coreSeconds` when known, else the
// old split of `seconds` (perCoreSeconds).
function phaseSeconds(seconds, cores, coreSeconds) {
  var c = num(coreSeconds)
  return c !== null && c > 0 ? Math.max(MIN_CORE_SECONDS, c) : perCoreSeconds(seconds, cores)
}

// A per-core run asked for by its per-core length: the warm-up plus every
// core, seconds.
function perCoreTotal(coreSeconds, cores) {
  return totalSeconds("cpu-per-core", PER_CORE_ALL_SECONDS, cores, coreSeconds)
}

// A long length, rounded as an estimate: "≈" is the caller's. "30 min"
// (to 5 min under an hour), "1 h", "1.5 h", "2 h" (to the half hour).
function fmtApprox(seconds) {
  var s = num(seconds)
  if (s === null || s <= 0) return ""
  if (s < 3300) return Math.max(5, Math.round(s / 300) * 5) + " min"
  return Math.round(s / 1800) / 2 + " h"
}

// The core a "core N" phase runs, or null.
function phaseCore(phase) {
  var m = /^core (\d+)$/.exec(String(phase || ""))
  return m ? Number(m[1]) : null
}

function isProgress(ev) { return !!ev && ev.event === "test-progress" }
function isDone(ev) { return !!ev && ev.event === "test-done" }

// Longest the page's event list gets: a CPU run has 2 + cores phases, so
// this is only a backstop against a tester that keeps inventing phases.
var MAX_EVENTS = 64

// The page's event list: one line per phase (a later line of the same
// phase replaces the earlier one wherever it was, and goes last, so the
// list stays a few entries long and the latest line is the last), the done
// event after them. A GPU run keeps only its latest line: gpustress
// alternates compute and vram phases every few seconds and the page tracks
// no per-core state for it. A line after the done event, or of another
// kind, starts a new test. Returns a new array; other events leave the
// list as it is.
// Whether `ev` starts a new test on top of `events` (pushEvent's rule): no
// lines yet, the last one was the verdict, or another kind of test.
function startsRun(events, ev) {
  var list = events || []
  var last = list.length > 0 ? list[list.length - 1] : null
  return last === null || isDone(last) || String(last.kind) !== String(ev ? ev.kind : "")
}

function pushEvent(events, ev) {
  var list = events || []
  if (!isProgress(ev) && !isDone(ev)) return list
  var fresh = startsRun(list, ev)
  var out = []
  if (!fresh) {
    var phase = isProgress(ev) ? String(ev.phase) : null
    var gpu = String(ev.kind) === "gpu"
    for (var i = 0; i < list.length; i++) {
      var e = list[i]
      if (isProgress(e) && phase !== null && (gpu || String(e.phase) === phase)) continue
      out.push(e)
    }
  }
  out.push(ev)
  while (out.length > MAX_EVENTS) out.shift()
  return out
}

// The daemon's verdict event, trimmed to what the page shows.
function doneView(ev) {
  if (!isDone(ev)) return null
  return {
    passed: ev.passed === true,
    errors: num(ev.errors) || 0,
    interrupted: ev.interrupted === true,
    recorded: ev.recorded === true,
    detail: plain(ev.detail)
  }
}

// Curve Optimizer in force for `core` under `tune`: its override, else the
// all-core value, else 0 (stock).
function coFor(tune, core) {
  var smu = tune && tune.smu ? tune.smu : null
  if (!smu) return 0
  var own = smu.co_cores ? num(smu.co_cores[String(core)]) : null
  if (own !== null) return own
  var all = num(smu.co_all)
  return all === null ? 0 : all
}

// A failing core gets a value 5 closer to 0 (Model.suggestCo); at 0 there
// is nothing safer to set.
function suggestion(bad, tune) {
  if (bad.length === 0) return null
  var c = bad[0]
  var from = coFor(tune, c.core)
  var to = Math.min(0, from + 5)
  if (to === from) return null
  return { core: c.core, errors: c.errors, from: from, co: to }
}

// "9877 GFLOPS" / "412 GB/s" for the GPU, "40 blocks/s" for the CPU,
// "38 GB/s" for the memory.
function rateText(ev) {
  if (!ev) return ""
  var g = num(ev.gflops), v = num(ev.vram_gbps), m = num(ev.gbps)
  if (g !== null && g > 0) return Math.round(g) + " GFLOPS"
  if (v !== null && v > 0) return Math.round(v) + " GB/s"
  if (m !== null && m > 0) return Math.round(m) + " GB/s"
  var b = num(ev.blocks_per_s)
  if (b !== null && b > 0) return Math.round(b) + " blocks/s"
  return ""
}

// What the page draws, from the events of the current test (`pushEvent`
// order) and `ctx`: {kind, seconds, cores (status.cpu.cores), tune (the
// profile the test ran on), elapsed (seconds since status.stress.started,
// for a page that loads mid-test before its first line)}.
//
// Returns {running, phase, core, pct, left, elapsed (seconds into the run,
// null unknown), total (the planned length, null unknown), errors, rate, message,
// cores:[{core, state:"ok"|"bad"|"run"|"idle", errors}], suggestion:{core,
// errors, from, co}|null, done:{passed, errors, interrupted, recorded,
// detail}|null, gpu:{iterations, gflops, vram_gbps}|null, mem:{mib, passes,
// gbps, allocating}|null}.
//
// A core is "bad" once it made an error, "run" while its phase runs (every
// core in the all-core phase), "ok" once its last phase ended clean, else
// "idle". In a per-core run a core's own phase is over when it appeared in
// an earlier line, or (page reloaded mid-test, one line only) when its
// total seconds exceed the all-core phase.
function testView(events, ctx) {
  var c = ctx || {}
  var list = events || []
  var kind = String(c.kind || "")
  var last = null, done = null, seenPhases = {}
  for (var i = 0; i < list.length; i++) {
    var ev = list[i]
    if (isDone(ev)) { done = doneView(ev); if (kind === "") kind = String(ev.kind || "") }
    else if (isProgress(ev)) {
      if (last !== null) seenPhases[String(last.phase)] = true
      last = ev
      if (kind === "") kind = String(ev.kind || "")
    }
  }
  // The caller knows from status.stress whether a test runs; without that,
  // a line or an elapsed time means one does, until its done event.
  var running = done === null && (c.running !== undefined ? c.running === true : last !== null || c.elapsed !== undefined)
  var coreList = c.cores || []
  var total = totalSeconds(kind, c.seconds, coreList.length, c.coreSeconds)
  var t = last !== null ? num(last.t) : (c.elapsed !== undefined ? num(c.elapsed) : null)
  var pct = 0, left = null
  if (done !== null && !done.interrupted && done.passed) { pct = 100; left = 0 }
  else if (total !== null && t !== null) { pct = Math.max(0, Math.min(100, Math.round(100 * t / total))); left = Math.max(0, Math.round(total - t)) }
  if (done !== null) left = 0

  var phase = last !== null ? plain(last.phase) : ""
  var runningCore = running && last !== null ? phaseCore(last.phase) : null
  var allPhase = running && (last === null ? kind === "cpu" || kind === "cpu-per-core" : String(last.phase) === "all cores")
  var perCore = kind === "cpu-per-core"
  var allSeconds = num(c.seconds)

  var byCore = {}
  if (last !== null && last.cores) for (var j = 0; j < last.cores.length; j++) byCore[String(last.cores[j].core)] = last.cores[j]
  var cores = [], bad = []
  if (kind === "cpu" || kind === "cpu-per-core") {
    for (var k = 0; k < coreList.length; k++) {
      var id = coreList[k].core
      var r = byCore[String(id)] || null
      var errors = r ? num(r.errors) || 0 : 0
      var tested = r !== null && (num(r.blocks) || 0) > 0
      var ownDone = perCore && (seenPhases["core " + id] === true || (r !== null && allSeconds !== null && (num(r.seconds) || 0) > allSeconds + 1))
      var state
      if (errors > 0) state = "bad"
      else if (allPhase || runningCore === id) state = "run"
      else if (perCore ? ownDone : tested) state = "ok"
      else state = "idle"
      if (last === null && !running) state = "idle"
      cores.push({ core: id, state: state, errors: errors })
      if (errors > 0) bad.push({ core: id, errors: errors })
    }
    if (last === null && !running) cores = []
  }

  var gpu = null
  if (kind === "gpu" && last !== null) gpu = { iterations: num(last.iterations) || 0, gflops: num(last.gflops), vram_gbps: num(last.vram_gbps) }
  var mem = null
  if (kind === "mem" && last !== null)
    mem = { mib: num(last.mib), passes: num(last.passes) || 0, gbps: num(last.gbps), allocating: String(last.phase) === "allocate" }

  return {
    running: running,
    phase: phase,
    core: runningCore,
    pct: pct,
    elapsed: t,
    total: total,
    left: left,
    errors: done !== null ? done.errors : (last !== null ? num(last.errors) || 0 : 0),
    rate: rateText(last),
    message: last !== null ? plain(last.message) : "",
    cores: cores,
    suggestion: suggestion(bad, c.tune),
    done: done,
    gpu: gpu,
    mem: mem
  }
}

// Model.coreTiles output with the live states on top: `test` "pass" |
// "fail" | "run" | null and the error count, for CoreGrid, plus
// `verdictText`, the word a results-only grid (CoreGrid showClock false)
// prints in place of the clock: "✓", "3 ✗", or `words.testing` for a core
// under load and `words.pending` for one not reached yet (the page passes
// its translations; the English words are the defaults). Test state is
// words and ✓/✗, never the hollow ring, which marks a never-kept profile.
// `verdictSub` is the clock of the core a per-core phase runs ("5100
// MHz", the grid prints it after "testing"), "" on every other tile.
function tileStates(tiles, view, words) {
  var w = words || {}
  var pending = w.pending !== undefined ? String(w.pending) : "pending"
  var testing = w.testing !== undefined ? String(w.testing) : "testing"
  var by = {}
  var list = view && view.cores ? view.cores : []
  for (var i = 0; i < list.length; i++) by[String(list[i].core)] = list[i]
  return (tiles || []).map(function(t) {
    var r = by[String(t.core)] || null
    var out = {}
    for (var k in t) out[k] = t[k]
    out.test = r === null ? null : r.state === "ok" ? "pass" : r.state === "bad" ? "fail" : r.state === "run" ? "run" : null
    out.errors = r === null ? 0 : r.errors
    out.verdictText = out.test === "pass" ? "✓"
      : out.test === "fail" ? (out.errors > 0 ? out.errors + " ✗" : "✗")
      : out.test === "run" ? testing
      : pending
    // The core a per-core phase loads alone: its clock under the load
    // ("testing · 5100 MHz"), the figure that says the offset is holding.
    var mhz = num(t.mhz)
    out.verdictSub = out.test === "run" && view && view.core !== null && view.core !== undefined && Number(view.core) === Number(t.core)
      && mhz !== null && mhz > 0 ? Math.round(mhz) + " MHz" : ""
    return out
  })
}

function isShort(seconds) {
  var s = num(seconds)
  return s !== null && s < SHORT_SECONDS
}

// Whether a profile's tune sets any Curve Optimizer value.
function hasCo(tune) {
  var smu = tune && tune.smu ? tune.smu : null
  if (!smu) return false
  var all = num(smu.co_all)
  if (all !== null && all !== 0) return true
  var cores = smu.co_cores && typeof smu.co_cores === "object" ? smu.co_cores : {}
  for (var k in cores) { var v = num(cores[k]); if (v !== null && v !== 0) return true }
  return false
}

// Model.js isPerCoreRun / perCoreUntested (this file cannot import it):
// a profile that sets Curve Optimizer is "tested" only once a per-core
// run passed on it. A recorded CPU result was a per-core run by its
// `kind`, else (recorded before results carried one) by its per-core
// peaks.
function isPerCoreRun(r) {
  if (!r || typeof r !== "object") return false
  if (r.kind) return r.kind === "cpu-per-core"
  var pk = r.peaks && typeof r.peaks === "object" ? r.peaks : null
  return !!pk && ((Array.isArray(pk.cores) && pk.cores.length > 0) || pk.cpu_mhz_series === "cpu_mhz_max")
}

function perCoreUntested(p) {
  if (!p || !hasCo(p.tune)) return false
  var r = p.cpu_per_core_test && typeof p.cpu_per_core_test === "object" ? p.cpu_per_core_test
    : isPerCoreRun(p.cpu_test) ? p.cpu_test : null
  return !(r && r.passed === true)
}

// The test picked by default for a profile: the per-core one when the
// profile sets any Curve Optimizer value (that is the test that checks
// each core at its own offset), else the all-core one.
function defaultKind(tune) {
  return hasCo(tune) ? "cpu-per-core" : "cpu"
}

// What the hardware did during a recorded run (its `peaks`, from a newer
// daemon) as one dim line: "peak 88 °C · 112 W · avg 4710 MHz (min 4380)"
// for a CPU run, "peak 82 °C · 150 W · avg 2200 MHz" for a GPU one. The
// average against the lowest clock is the tell of clock stretching. Any
// missing figure is left out; "" when there are none.
//
// The clock says which clock it is when the daemon says (peaks.
// cpu_mhz_series): a per-core run's "cpu_mhz_max" is the busiest core,
// "busiest core avg 5150 MHz (min 4980)". With peaks.tiers ({fast:
// {mhz_avg, mhz_min}, dense: {…}}, a newer daemon on a hybrid part) each
// tier gets its own: "Zen 4 avg 5040 (min 4980) · Zen 4c avg 3720 (min
// 3690) MHz".
var TIER_NAMES = { fast: "Zen 4", dense: "Zen 4c" }
function peaksLine(peaks, kind) {
  var p = peaksParts(peaks, kind)
  return [p.peak, p.clock].filter(function(s) { return s !== "" }).join(" · ")
}

// peaksLine in its two halves, so a row can break between them: `peak`
// "peak 88 °C · 112 W", `clock` "avg 4710 MHz (min 4380)" (or the busiest
// core's, or the tiers'). Either may be "".
function peaksParts(peaks, kind) {
  if (!peaks || typeof peaks !== "object") return { peak: "", clock: "" }
  var gpu = kind === "gpu"
  var temp = num(gpu ? peaks.gpu_temp : peaks.cpu_temp)
  var watts = num(gpu ? peaks.gpu_w : peaks.cpu_w)
  var avg = num(gpu ? peaks.gpu_mhz_avg : peaks.cpu_mhz_avg)
  var min = gpu ? null : num(peaks.cpu_mhz_min)
  var peak = []
  if (temp !== null) peak.push(Math.round(temp) + " °C")
  if (watts !== null) peak.push(Math.round(watts) + " W")
  var tiers = gpu ? "" : tierClocks(peaks.tiers)
  var who = !gpu && peaks.cpu_mhz_series === "cpu_mhz_max" ? "busiest core " : ""
  var clock = tiers !== "" ? tiers
    : avg !== null && avg > 0 ? who + "avg " + Math.round(avg) + " MHz" + (min !== null && min > 0 ? " (min " + Math.round(min) + ")" : "")
    : min !== null && min > 0 ? who + "min " + Math.round(min) + " MHz"
    : ""
  return { peak: peak.length ? "peak " + peak.join(" · ") : "", clock: clock }
}

// A result's dim lines under its verdict, as few as fit `width`
// (`measure(text)` gives a line's width): the tester's figure, the peaks
// and the clock on one line when they fit, else broken before the clock,
// else before the peaks, so a long tier line never wraps mid-figure.
function resultLines(detail, peak, clock, measure, width) {
  var join = function(list) { return list.filter(function(s) { return s !== "" }).join(" · ") }
  var fits = function(s) { return s === "" || measure(s) <= width }
  var lines
  if (fits(join([detail, peak, clock]))) lines = [join([detail, peak, clock])]
  else if (fits(join([detail, peak]))) lines = [join([detail, peak]), clock]
  else if (fits(join([peak, clock]))) lines = [detail, join([peak, clock])]
  else lines = [detail, peak, clock]
  return lines.filter(function(s) { return s !== "" })
}

// Each tier's clock over the run, Zen 4 first, the unit once at the end:
// "Zen 4 avg 5040 (min 4980) · Zen 4c avg 3720 (min 3690) MHz". "" unless
// at least two tiers carry an average (one tier says no more than the
// plain average).
function tierClocks(tiers) {
  if (!tiers || typeof tiers !== "object") return ""
  var order = ["fast", "dense"].concat(Object.keys(tiers).filter(function(k) { return k !== "fast" && k !== "dense" }).sort())
  var out = []
  for (var i = 0; i < order.length; i++) {
    var t = tiers[order[i]]
    var a = t && typeof t === "object" ? num(t.mhz_avg) : null
    if (a === null || a <= 0) continue
    var m = num(t.mhz_min)
    var name = TIER_NAMES[order[i]] || plain(order[i])
    out.push(name + " avg " + Math.round(a) + (m !== null && m > 0 ? " (min " + Math.round(m) + ")" : ""))
  }
  return out.length >= 2 ? out.join(" · ") + " MHz" : ""
}

// A recorded per-core run's results on the Last-result card's core grid
// (CoreGrid, showClock false): `tiles` from Model.coreTiles, `cpuTest` the
// profile's cpu_test. Each tested core's own clock while it ran alone
// (peaks.cores[].mhz_avg, "5120 MHz") over its error count ("0 err"):
// from cpu_test.cores[] ({core, errors}) when the daemon keeps them, else
// 0 for every core of a clean pass; a failed run with no per-core counts
// shows the clock only. `test` "pass" | "fail" | null draws the tile's
// verdict strip. [] for a run without per-core clocks (an all-core run,
// an older daemon).
// A list from the status, also once a Repeater's modelData has turned it
// into a sequence object (Array.isArray is false for those); [] otherwise.
function listOf(x) {
  if (Array.isArray(x)) return x
  if (x && typeof x === "object" && typeof x.length === "number") return Array.prototype.slice.call(x)
  return []
}

function resultCoreTiles(tiles, cpuTest) {
  var peaks = cpuTest && cpuTest.peaks && typeof cpuTest.peaks === "object" ? cpuTest.peaks : null
  var list = peaks ? listOf(peaks.cores) : []
  if (list.length === 0) return []
  var clocks = {}
  for (var i = 0; i < list.length; i++) if (list[i] && list[i].core !== undefined) clocks[String(list[i].core)] = num(list[i].mhz_avg)
  var errs = {}
  var counted = listOf(cpuTest.cores)
  for (var j = 0; j < counted.length; j++) {
    var c = counted[j]
    if (c && c.core !== undefined) errs[String(c.core)] = num(c.errors) || 0
  }
  var clean = cpuTest.passed === true && !(num(cpuTest.errors) > 0)
  return (tiles || []).map(function(t) {
    var out = {}
    for (var k in t) out[k] = t[k]
    var key = String(t.core)
    var mhz = Object.prototype.hasOwnProperty.call(clocks, key) ? clocks[key] : null
    var e = Object.prototype.hasOwnProperty.call(errs, key) ? errs[key] : clean && mhz !== null ? 0 : null
    out.verdictText = mhz !== null && mhz > 0 ? Math.round(mhz) + " MHz" : "—"
    out.verdictSub = e !== null ? e + " err" : ""
    out.test = e === null ? null : e > 0 ? "fail" : "pass"
    out.errors = e || 0
    return out
  })
}

// How many times the profile's settings were live when the machine went
// down (profiles[i].crashes): 0 when unknown.
function profileCrashes(st, name) {
  var profiles = st && st.profiles ? st.profiles : []
  for (var i = 0; i < profiles.length; i++) {
    var p = profiles[i]
    if (p && String(p.name) === String(name)) { var n = num(p.crashes); return n !== null && n > 0 ? Math.round(n) : 0 }
  }
  return 0
}

// One recorded result as the page lists it. `coHint`: an all-core CPU
// pass on a profile with Curve Optimizer set and no per-core pass
// (perCoreUntested) says little about the per-core margins, so the page
// points at the per-core test; the Results cell then says "per-core
// untested" after its ✓ and length (`coUntested`, resultCell). `cell` is the
// length. `peaks`: peaksLine ("" for a result recorded without them).
function resultRow(p, kind, r, now, labelFn) {
  var short = isShort(r.seconds)
  var passed = r.passed === true
  // A memory run's peaks are the CPU's, which say nothing about the DIMM:
  // its line is the tester's figure alone.
  var pk = kind === "mem" ? null : r.peaks
  var co = kind === "cpu" && hasCo(p.tune)
  var untested = co && passed && perCoreUntested(p)
  return {
    // The profile's display name ("Max", "Perf") when the page passes
    // Model.profileLabel; the raw name otherwise.
    profile: plain(typeof labelFn === "function" ? labelFn(p.name) : p.name),
    kind: kind,
    time: num(r.time) || 0,
    seconds: num(r.seconds),
    passed: passed,
    errors: num(r.errors) || 0,
    detail: fmtDetail(r.detail),
    length: fmtLength(r.seconds),
    ago: fmtAgo(now, r.time),
    short: short,
    // (not when the per-core run kept apart failed: "untested" would be wrong)
    coHint: untested && !(p.cpu_per_core_test && p.cpu_per_core_test.passed === false),
    coUntested: untested,
    // The cell's figure, the length ("short" / "per-core untested" follow
    // it as words: resultCell).
    cell: fmtLength(r.seconds),
    peaks: peaksLine(pk, kind),
    peakPart: peaksParts(pk, kind).peak,
    clockPart: peaksParts(pk, kind).clock,
    // The recorded result itself (resultCoreTiles reads its per-core clocks).
    result: r
  }
}

// The profile's recorded results (CPU, then GPU): [] when it has none or
// is unknown. The same rows as testHistory, for the "Last result" card.
function profileResults(st, name, labelFn) {
  var profiles = st && st.profiles ? st.profiles : []
  for (var i = 0; i < profiles.length; i++) {
    var p = profiles[i]
    if (!p || String(p.name) !== String(name)) continue
    var out = []
    if (p.cpu_test && typeof p.cpu_test === "object") out.push(resultRow(p, "cpu", p.cpu_test, st.time, labelFn))
    if (p.gpu_test && typeof p.gpu_test === "object") out.push(resultRow(p, "gpu", p.gpu_test, st.time, labelFn))
    if (p.mem_test && typeof p.mem_test === "object") out.push(resultRow(p, "mem", p.mem_test, st.time, labelFn))
    return out
  }
  return []
}

// The profile's verdict for the header figure: "fail" when any recorded
// result failed, "pass" when one passed and none failed, "" when untested.
function profileVerdict(st, name) {
  var rows = profileResults(st, name)
  var pass = false
  for (var i = 0; i < rows.length; i++) {
    if (!rows[i].passed) return "fail"
    pass = true
  }
  return pass ? "pass" : ""
}

// The header's verdict chip: the verdict (profileVerdict) and, for the
// "✓ passed · 1 h ago" form, when its newest result was recorded ("" when
// unknown).
function verdictChip(st, name) {
  var rows = profileResults(st, name)
  var newest = null
  for (var i = 0; i < rows.length; i++) if (newest === null || rows[i].time > newest.time) newest = rows[i]
  return { state: profileVerdict(st, name), ago: newest !== null ? newest.ago : "" }
}

// The header's verdict line, labelled with the profile it is about like
// the other pages' corner figures name their sensor: "Stock · untested",
// "Stock · ✓ passed 1 h ago", "Max · ✗ failed". `label` is the profile's
// shown name; `words`: {pass: "✓ passed", fail: "✗ failed", none:
// "untested"}. `state` is profileVerdict's ("" | "pass" | "fail"): the
// page draws "" dim, "pass" in okColor, "fail" urgent.
function verdictLine(st, name, label, words) {
  var v = verdictChip(st, name)
  var text = v.state === "pass" ? words.pass + (v.ago !== "" ? " " + v.ago : "")
    : v.state === "fail" ? words.fail
    : words.none
  var l = plain(label)
  return { text: l !== "" ? l + " · " + text : text, state: v.state }
}

// Every profile's recorded CPU and GPU result, newest first:
// [{profile, kind, time, seconds, passed, errors, detail, label, ago,
// short}]. `ago` is relative to status.time ("2 h ago"; "" when unknown);
// `short` tags a run under SHORT_SECONDS.
function testHistory(st, labelFn) {
  var out = []
  var profiles = st && st.profiles ? st.profiles : []
  var now = st ? st.time : null
  for (var i = 0; i < profiles.length; i++) {
    var p = profiles[i]
    var pair = [["cpu", p.cpu_test], ["gpu", p.gpu_test], ["mem", p.mem_test]]
    for (var j = 0; j < pair.length; j++) {
      var r = pair[j][1]
      if (!r || typeof r !== "object") continue
      var row = resultRow(p, pair[j][0], r, now, labelFn)
      row.label = row.profile + " · " + row.kind.toUpperCase() + " " + row.length
      out.push(row)
    }
  }
  out.sort(function(a, b) { return b.time - a.time })
  return out
}

// The Results table: one line per risky profile, tested or not, each with
// both results (resultRow, or null: the cell reads "untested"), the
// active profile first, the rest newest result first, the untested ones
// last. [{name, label, active, cpu, gpu, ago, crashes}]; `ago` is the
// newest result's ("" untested). Only a risky profile carries test words
// (the daemon's `risky`: SMU limits, Curve Optimizer, the GPU's power
// limit above stock), so a safe one is not listed, unless a run on it
// failed (a real fault). The memory test's verdict is the machine's (a
// BIOS setting), not a profile's: the Memory page and Home's memory
// readout carry it.
function resultsTable(st, active, labelFn) {
  var profiles = st && st.profiles ? st.profiles : []
  var now = st ? st.time : null
  var out = []
  for (var i = 0; i < profiles.length; i++) {
    var p = profiles[i]
    if (!p) continue
    var cpu = p.cpu_test && typeof p.cpu_test === "object" ? resultRow(p, "cpu", p.cpu_test, now, labelFn) : null
    var gpu = p.gpu_test && typeof p.gpu_test === "object" ? resultRow(p, "gpu", p.gpu_test, now, labelFn) : null
    var isActive = String(p.name) === String(active)
    var risky = p.risky === true
    var failed = (cpu !== null && !cpu.passed) || (gpu !== null && !gpu.passed)
    if (!risky && !failed) continue
    var newest = [cpu, gpu].reduce(function(a, r) { return r !== null && (a === null || r.time > a.time) ? r : a }, null)
    out.push({
      name: String(p.name),
      label: plain(typeof labelFn === "function" ? labelFn(p.name) : p.name),
      active: isActive,
      cpu: cpu,
      gpu: gpu,
      time: newest ? newest.time : 0,
      ago: newest ? newest.ago : "",
      crashes: profileCrashes(st, p.name)
    })
  }
  // (a stable sort: untested ones keep the daemon's order)
  out.sort(function(a, b) { return a.active !== b.active ? (a.active ? -1 : 1) : b.time - a.time })
  return out
}

// The headline of a run that just ended, in the Results' verdict form:
// "✓ 30 min", "✓ 2 min short", "✗ 2 min · 3 errors", "Stopped at 1:10",
// plus "· not recorded" when the daemon kept no result. `done` is
// testView's done; `seconds` the planned length (a pass ran all of it),
// `elapsed` how far the run got (testView's elapsed; null unknown).
// `words`: {errors: n => "%1 errors" form, unrecorded: "not recorded",
// stopped: "Stopped at %1", short: "short"}. {state: "pass" | "fail" |
// "stopped" | "", glyph: "✓" | "✗" | "", text, short (the dim word after
// a pass under SHORT_SECONDS, else ""), errors ("3 errors" or ""), note
// ("not recorded" or "")}: the page draws the glyph in okColor / urgent,
// the text in fg, `short` dim, the errors urgent.
//
// As in Results (resultCell), every pass reads its ✓ and its length; a
// shorter one adds the visible dim word.
function doneHeadline(done, seconds, elapsed, words) {
  var w = words || {}
  if (!done) return { state: "", glyph: "", text: "", short: "", errors: "", note: "" }
  var errs = num(done.errors) || 0
  var t = num(elapsed), planned = num(seconds)
  var ran = done.passed && planned !== null ? planned : t !== null ? t : planned
  var passed = !done.interrupted && !!done.passed
  var out = {
    state: done.interrupted ? "stopped" : done.passed ? "pass" : "fail",
    glyph: done.interrupted ? "" : done.passed ? "✓" : "✗",
    text: "",
    short: passed && (ran === null || isShort(ran)) ? String(w.short || "short") : "",
    errors: errs > 0 && typeof w.errors === "function" ? String(w.errors(errs)).replace("%1", String(errs)) : "",
    note: done.recorded ? "" : String(w.unrecorded || "")
  }
  if (done.interrupted) out.text = String(w.stopped || "Stopped at %1").replace("%1", t !== null ? fmtClock(t) : "").replace(/\s+$/, "").replace(/ at$/, "")
  else out.text = fmtLength(ran)
  return out
}

// One Results cell (a resultRow, or null): {glyph, text, note, notes,
// tone, tip}. Every pass reads the same way, its ✓ and its length; what
// limits it follows as dim words (`notes`, joined with " ·" as `note`),
// visible, never tooltip-only:
//   "✓ 30 min"                           a pass of SHORT_SECONDS or more
//   "✓ 2 min short"                      a shorter one (words.short)
//   "✓ 40 min per-core untested"         an all-core pass on a Curve
//                                        Optimizer profile no per-core run
//                                        passed on (`coUntested`,
//                                        words.coUntested)
//   "✓ 2 min short · per-core untested"  both (the page may set the last
//                                        on a line of its own)
//   "✗ 3 errors" / "✗ 2 min"             a failure (the watchdog stepped in)
//   "untested"                           no result for that part
//                                        (words.untested)
// `tone`: "ok" a pass, "urgent" a failure, "none" no result. `tip` says
// what the words mean (words.shortTip, words.percore; one a line).
// `words` {errors(n): the "%1 errors" form, short, shortTip, coUntested,
// percore, untested}.
function resultCell(r, words) {
  var w = words || {}
  if (!r) return { glyph: "", text: String(w.untested || "untested"), note: "", notes: [], tone: "none", tip: "" }
  var len = r.cell || r.length || ""
  if (!r.passed) {
    var n = num(r.errors) || 0
    var errs = n > 0 && typeof w.errors === "function" ? String(w.errors(n)).replace("%1", String(n)) : ""
    return { glyph: "✗", text: errs || len, note: "", notes: [], tone: "urgent", tip: "" }
  }
  var notes = [], tips = []
  if (!(num(r.seconds) !== null && !isShort(r.seconds))) {
    notes.push(String(w.short || "short"))
    if (w.shortTip) tips.push(String(w.shortTip))
  }
  if (r.coUntested) {
    notes.push(String(w.coUntested || "per-core untested"))
    if (w.percore) tips.push(String(w.percore))
  }
  return { glyph: "✓", text: len, note: notes.join(" · "), notes: notes, tone: "ok", tip: tips.join("\n") }
}

// The Test page's caption for a profile that needs no test: it says so,
// then the machine's memory test (memVerdict, a BIOS setting) unless that
// passed, so a safe profile never reads as an all-clear it is not:
//   "Perf needs no test · memory untested at 6400 MT/s"
//   "Perf needs no test · memory partly tested at 6400 MT/s"
//   "Perf needs no test · memory ✗ failed at 6400 MT/s"
//   "Perf needs no test"                     the memory test passed
// (the speed left out when unknown). `words` {safe: "%1 needs no test",
// untested, partial, failed, at: "at %1 MT/s"}.
function safeCaption(st, label, words) {
  var w = words || {}
  var head = String(w.safe || "%1 needs no test").replace("%1", plain(label))
  var v = memVerdict(st)
  if (v.state === "pass") return head
  var word = v.state === "fail" ? String(w.failed || "memory ✗ failed")
    : v.state === "partial" ? String(w.partial || "memory partly tested") : String(w.untested || "memory untested")
  if (v.mts !== null) word += " " + String(w.at || "at %1 MT/s").replace("%1", String(v.mts))
  return head + " · " + word
}

// What the memory test will cover if started now, as the daemon sizes it
// (memtest::size_mib: SHARE of status.mem.reading.available_mib, never
// closer than margin_mib to it): {mib, totalMib}, or null when the reading
// is missing or that leaves under MEM_MIN_TEST_MIB (the daemon refuses).
var MEM_SHARE = 0.70
var MEM_MIN_MARGIN_MIB = 2048
var MEM_MIN_TEST_MIB = 256
function memTestPlan(st) {
  var r = st && st.mem && st.mem.reading && typeof st.mem.reading === "object" ? st.mem.reading : null
  var total = r ? num(r.total_mib) : null, avail = r ? num(r.available_mib) : null
  if (total === null || avail === null || total <= 0 || avail < 0) return null
  var margin = Math.max(MEM_MIN_MARGIN_MIB, Math.floor(total / 8))
  var limit = Math.min(Math.floor(avail * MEM_SHARE), Math.max(0, avail - margin))
  if (limit < MEM_MIN_TEST_MIB) return null
  return { mib: limit, totalMib: total }
}

// The test kind an opener asked for (root.pageArgs.kind): "percore",
// "per-core" or "cpu-per-core" is the per-core CPU test, "cpu"/"all" the
// all-core one, "gpu" the GPU one; anything else "" (the profile's default).
function kindArg(args) {
  var k = args && typeof args === "object" && args.kind !== undefined && args.kind !== null ? String(args.kind).toLowerCase() : ""
  if (k === "percore" || k === "per-core" || k === "cpu-per-core") return "cpu-per-core"
  if (k === "cpu" || k === "all" || k === "allcore" || k === "all-core") return "cpu"
  if (k === "gpu") return "gpu"
  if (k === "mem" || k === "memory" || k === "ram") return "mem"
  return ""
}

// The Memory page's one line on the memory's own last verdict (memVerdict:
// the daemon's status.mem.verdict, keyed on the speed, the modules and the
// timings, "partial" for a clean run over less than 80 % of the memory):
// {state: "pass" | "partial" | "fail" | "", text, tip}. "·" between facts,
// ending on what voids it: "passed · 13.1 of 15.2 GiB · re-test after BIOS
// changes", "partial · 5.1 of 15.2 GiB · re-test after BIOS changes"
// (what it covered, when the daemon kept that; the speed is the page's
// caption and Timings line), "untested at 6400 MT/s · re-test after BIOS
// changes"; a record that no longer counts says why in place of the
// advice: "untested at 6400 MT/s · the timings changed since the last
// run". `tip`: why a partial run is not a pass ("a pass covers 80 % of
// RAM") and the run's length and age ("30 min · 2 h ago").
// `words`: {pass: "passed", partial: "partial", fail: "failed", coverage:
// "%1 of %2 GiB", retest: "re-test after BIOS changes", when: "%1 · %2"
// (the length, how long ago), none: "untested at %1 MT/s", noneBare:
// "untested", partialTip, changed: {speed, modules, timings}}.
function memTestLine(st, words) {
  var w = words || {}
  var v = memVerdict(st)
  var now = v.mts
  var retest = String(w.retest === undefined ? "re-test after BIOS changes" : w.retest)
  var line = function(facts) { return facts.concat([retest]).filter(function(s) { return s !== "" }).join(" · ") }
  if (v.state === "") {
    // A record that no longer counts: why, in place of the re-test advice.
    var why = v.changed && w.changed && w.changed[v.changed] ? String(w.changed[v.changed]) : ""
    var none = now !== null ? String(w.none || "untested at %1 MT/s").replace("%1", String(now)) : String(w.noneBare || "untested")
    return { state: "", tip: "", text: why !== "" ? none + " · " + why : line([none]) }
  }
  var r = v.record
  var word = v.state === "pass" ? w.pass || "passed" : v.state === "partial" ? w.partial || "partial" : w.fail || "failed"
  var out = [String(word), coverage(r.mib, r.total_mib, w.coverage)]
  var when = String(w.when || "%1 · %2").replace("%1", fmtLength(r.seconds)).replace("%2", fmtAgo(st.time, r.time))
    .replace(/^\s*·\s*|\s*·\s*$/g, "").trim()
  var tip = [v.state === "partial" ? String(w.partialTip || "") : "", when].filter(function(x) { return x !== "" }).join(" · ")
  return { state: v.state, text: line(out), tip: tip }
}

// The memory's own test verdict: {state: "pass" | "partial" | "fail" | "",
// mts (the speed now, else null), record (status.mem.test when it counts,
// else null), changed ("speed" | "modules" | "timings" when a record no
// longer counts, else "")}; "" untested. The daemon decides
// (status.mem.verdict, memtest.rs verdict); from an older daemon without
// one the record counts while the speed and the modules match (unknown on
// either side does not count) and a clean run reads as passed.
var MEM_STATES = { passed: "pass", partial: "partial", failed: "fail", untested: "" }
function memVerdict(st) {
  var m = st && st.mem && typeof st.mem === "object" ? st.mem : null
  var r = m && m.test && typeof m.test === "object" ? m.test : null
  var now = num(m ? m.mts : null)
  var then = r ? num(r.mts) : null
  var d = m && m.verdict && typeof m.verdict === "object" && MEM_STATES.hasOwnProperty(m.verdict.state) ? m.verdict : null
  if (d) {
    var state = MEM_STATES[d.state]
    if (state === "" || r === null) return { state: "", mts: now !== null ? now : null, record: null, changed: d.changed ? String(d.changed) : "" }
    return { state: state, mts: now !== null ? now : then, record: r, changed: "" }
  }
  var untested = { state: "", mts: now, record: null, changed: "" }
  if (r === null || (now !== null && then !== null && now !== then)) return untested
  var partsNow = listOf(m.parts).map(String), partsThen = listOf(r.parts).map(String)
  if (partsNow.length > 0 && partsThen.length > 0 && partsNow.join("\n") !== partsThen.join("\n")) return untested
  return { state: r.passed === true ? "pass" : "fail", mts: now !== null ? now : then, record: r, changed: "" }
}

// Home's memory readout, the line under the RAM bar: the speed and the
// memory test's verdict, "6400 MT/s · untested" and "6400 MT/s · partial"
// (dim: no fault), "6400 MT/s · ✓ passed", "6400 MT/s · ✗ failed"
// (urgent: the one warning). {parts (the speed and "·" as Segments parts),
// word, state: "" | "pass" | "partial" | "fail"}; the speed is left out
// when unknown. `words` {untested, partial, pass, fail}.
function homeMemTest(st, words) {
  var w = words || {}
  var v = memVerdict(st)
  var parts = v.mts !== null ? [[String(v.mts), "n"], ["MT/s", "w"], ["·", "w"]] : []
  var word = v.state === "pass" ? String(w.pass || "✓ passed") : v.state === "fail" ? String(w.fail || "✗ failed")
    : v.state === "partial" ? String(w.partial || "partial") : String(w.untested || "untested")
  return { parts: parts, word: word, state: v.state }
}

// "5.1 of 15.2 GiB": the share of the memory a test covered, one decimal;
// "" unless both figures are known. `tpl` "%1 of %2 GiB".
function coverage(mib, totalMib, tpl) {
  var a = num(mib), b = num(totalMib)
  if (a === null || b === null || a <= 0 || b <= 0) return ""
  var gib = function(x) { return (Math.round(x / 1024 * 10) / 10).toFixed(1) }
  return String(tpl || "%1 of %2 GiB").replace("%1", gib(a)).replace("%2", gib(b))
}

// ---- the live trace (components/RunBar.qml and the chart over it) ----------

// The phases of a `cpu-per-core` run on its progress bar, as shares of
// the whole run: one all-core phase of `seconds`, then each core for
// `coreSeconds` (phaseSeconds). {ticks: [share at each phase boundary],
// current: {from, to}|null}: the phase holding `t` (seconds into the
// run), or the one `phase` names ("all cores", "core 3"; `coreIds` gives
// the core order) when the page knows it. Other kinds have one phase: no
// ticks.
function phaseMarks(kind, seconds, coreIds, t, phase, coreSeconds) {
  var none = { ticks: [], current: null }
  var s = num(seconds)
  if (kind !== "cpu-per-core" || s === null || s <= 0) return none
  var ids = coreIds || []
  var n = Math.max(1, ids.length)
  var per = phaseSeconds(s, n, coreSeconds)
  var total = s + n * per
  var bounds = [0, s]
  for (var k = 1; k <= n; k++) bounds.push(s + k * per)
  var ticks = []
  for (var b = 1; b < bounds.length - 1; b++) ticks.push(bounds[b] / total)
  var at = -1
  var core = phaseCore(phase)
  if (String(phase || "") === "all cores") at = 0
  else if (core !== null && ids.indexOf(core) >= 0) at = 1 + ids.indexOf(core)
  else {
    var x = num(t)
    if (x !== null) for (var i = 0; i < bounds.length - 1; i++) if (x >= bounds[i] && x < bounds[i + 1]) at = i
  }
  return { ticks: ticks, current: at >= 0 ? { from: bounds[at] / total, to: bounds[at + 1] / total } : null }
}

// The times errors appeared in the current run: the progress events carry
// only a running count, so a line whose count is higher than the last
// one marks its `t`. `log` {errors, times, marks, cores}; a count that
// drops (a new run) starts over. A null `log` is the first line the page
// sees: errors it already counts came at times unknown, so they get no
// mark. Returns a new log; other events leave it as it is.
//
// `marks` runs beside `times` (one per entry) with what else is known of
// each error, for its tick's tooltip (errorTips): {t, core, temp}. `core`
// is the core whose own count rose in that line (the line's `cores`), else
// the core a "core N" phase runs, else null; `temp` is the reading the
// page passes in (the loaded part's temperature as the line arrived), null
// without one. `cores` keeps each core's count for the next comparison.
function logErrors(log, ev, temp) {
  if (!log) return { errors: isProgress(ev) ? num(ev.errors) || 0 : 0, times: [], marks: [], cores: coreCounts(ev) }
  var l = log
  if (!isProgress(ev)) return l
  var e = num(ev.errors) || 0
  var t = num(ev.t)
  var counts = coreCounts(ev)
  var mark = function(prev) {
    var risen = []
    for (var k in counts) if (counts[k] > (prev[k] || 0)) risen.push(Number(k))
    var c = num(temp)
    return { t: t, core: risen.length > 0 ? risen[0] : phaseCore(ev.phase), temp: c !== null ? Math.round(c) : null }
  }
  if (e < l.errors) return { errors: e, times: e > 0 && t !== null ? [t] : [], marks: e > 0 && t !== null ? [mark({})] : [], cores: counts }
  if (e > l.errors) {
    var marks = l.marks || []
    return { errors: e, times: t !== null ? l.times.concat([t]) : l.times, marks: t !== null ? marks.concat([mark(l.cores || {})]) : marks, cores: counts }
  }
  return l
}

// {core id: errors} from a progress line's per-core results ({} for a GPU
// line or one without them).
function coreCounts(ev) {
  var out = {}
  var list = ev && Array.isArray(ev.cores) ? ev.cores : []
  for (var i = 0; i < list.length; i++) {
    var id = num(list[i] && list[i].core)
    if (id !== null) out[String(id)] = num(list[i].errors) || 0
  }
  return out
}

// The tooltip of each error tick (logErrors' marks, in order): "error at
// 1:12 · core 3 · 84 °C", the core and the temperature only when known.
// `words` = "error at %1".
function errorTips(marks, words) {
  var w = words || "error at %1"
  return (marks || []).map(function(m) {
    var parts = [String(w).replace("%1", fmtClock(m ? m.t : null))]
    if (m && num(m.core) !== null) parts.push("core " + num(m.core))
    if (m && num(m.temp) !== null) parts.push(Math.round(num(m.temp)) + " °C")
    return parts.join(" · ")
  })
}

// Error times as shares of the run's length, for urgent ticks on the bar.
function errorShares(times, total) {
  var T = num(total)
  if (T === null || T <= 0) return []
  return (times || []).map(function(t) { return Math.max(0, Math.min(1, Number(t) / T)) })
}

// The trace chart's two bands, temperature then clock, from the CPU's or
// the GPU's chart series (Model.cpuChartSeries / Gpu.chartSeries): the
// questions a stress run asks are "how hot" and "does it hold its clock".
// Power is the headline's text (tracePower), not a band. Each band is a
// copy with its floor raised so the throttling shows instead of a flat
// line near the top: the temperature from TRACE_TEMP_FLOOR_C, the clock
// from half its ceiling (`limitAt`, else half the scale top). A raised
// floor is said in the band's tag ("Temp from 30 °C", "Clock · avg from
// 2600 MHz"; `from` "from %1"), so the plot is never read as starting at
// 0, and no band is filled (a fill would read as an amount from 0).
// `colors` {clock} (optional) recolours the clock (the data tint); the
// temperature keeps the series' own colour, which the chart series turn
// `tempHot` (urgent) near the limit, so a hot run shows in the trace.
var TRACE_TEMP_FLOOR_C = 30
function traceBands(series, gpu, colors, from) {
  var list = series || []
  var c = colors || {}
  var fromTpl = from !== undefined && from !== null ? String(from) : "from %1"
  var tag = function(band, floor, unit) {
    if (floor === null || floor === undefined) return
    var said = fromTpl.replace("%1", Math.round(floor) + " " + unit)
    band.label = band.label ? String(band.label) + " " + said : said
  }
  var pick = function(key) { for (var i = 0; i < list.length; i++) if (list[i] && list[i].key === key) return list[i]; return null }
  var out = []
  var temp = pick("temp"), clock = pick("clock")
  var copy = function(s) { var o = {}; for (var k in s) o[k] = s[k]; return o }
  if (temp !== null) {
    var t = copy(temp)
    var tTop = num(t.max)
    var raised = !(tTop !== null && tTop <= TRACE_TEMP_FLOOR_C)
    t.min = raised ? TRACE_TEMP_FLOOR_C : num(temp.min)
    t.fill = false
    if (raised) tag(t, TRACE_TEMP_FLOOR_C, "°C")
    out.push(t)
  }
  if (clock !== null) {
    var k = copy(clock)
    var ceiling = num(k.limitAt), cTop = num(k.max)
    var floor = ceiling !== null && ceiling > 0 ? ceiling / 2 : cTop !== null && cTop > 0 ? cTop / 2 : null
    if (floor !== null) {
      k.min = Math.round(floor / 100) * 100
      tag(k, k.min, "MHz")
    }
    k.fill = false
    if (c.clock) {
      k.color = c.clock
      if (k.extra) { k.extra = copy(k.extra); k.extra.color = c.clock }
    }
    out.push(k)
  }
  return out
}

// The loaded part's power now, for the running headline: "84 W" from the
// power series' newest sample, "" when there is none.
function tracePower(series) {
  var list = series || []
  for (var i = 0; i < list.length; i++) {
    var s = list[i]
    if (!s || s.key !== "power") continue
    var vals = s.values || []
    for (var j = vals.length - 1; j >= 0; j--) {
      var v = num(vals[j])
      if (v !== null && isFinite(v)) return Math.round(v) + " W"
    }
  }
  return ""
}

if (typeof module !== "undefined") {
  module.exports = {
    KINDS: KINDS, LENGTHS: LENGTHS, MIN_CORE_SECONDS: MIN_CORE_SECONDS, CORE_LENGTHS: CORE_LENGTHS, DEFAULT_CORE_SECONDS: DEFAULT_CORE_SECONDS,
    PER_CORE_ALL_SECONDS: PER_CORE_ALL_SECONDS, perCoreTotal: perCoreTotal, phaseSeconds: phaseSeconds, fmtApprox: fmtApprox, coverage: coverage, MAX_EVENTS: MAX_EVENTS, SHORT_SECONDS: SHORT_SECONDS,
    DEFAULT_SECONDS: DEFAULT_SECONDS, defaultKind: defaultKind, verdictChip: verdictChip, verdictLine: verdictLine,
    isShort: isShort, hasCo: hasCo, isPerCoreRun: isPerCoreRun, perCoreUntested: perCoreUntested, profileResults: profileResults, profileVerdict: profileVerdict,
    fmtClock: fmtClock, fmtLength: fmtLength, fmtCo: fmtCo, totalSeconds: totalSeconds, phaseCore: phaseCore,
    perCoreSeconds: perCoreSeconds, fmtDetail: fmtDetail, fmtAgo: fmtAgo, fmtSpan: fmtSpan,
    pushEvent: pushEvent, testView: testView, tileStates: tileStates, testHistory: testHistory, coFor: coFor,
    phaseMarks: phaseMarks, logErrors: logErrors, errorShares: errorShares, errorTips: errorTips, traceBands: traceBands, startsRun: startsRun,
    TRACE_TEMP_FLOOR_C: TRACE_TEMP_FLOOR_C, tracePower: tracePower, doneHeadline: doneHeadline, resultCell: resultCell, memTestPlan: memTestPlan,
    resultsTable: resultsTable, safeCaption: safeCaption, kindArg: kindArg, memTestLine: memTestLine, memVerdict: memVerdict, homeMemTest: homeMemTest,
    peaksLine: peaksLine, profileCrashes: profileCrashes, tierClocks: tierClocks, resultCoreTiles: resultCoreTiles, peaksParts: peaksParts, resultLines: resultLines, listOf: listOf
  }
}
