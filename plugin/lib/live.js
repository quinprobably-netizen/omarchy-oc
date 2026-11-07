.pragma library
// Session memory the CPU and GPU pages share and that outlives a page
// (Panel.qml's Loader rebuilds a page on every visit): `.pragma library`
// keeps one copy per QML engine. Nothing is persisted. (tests/live.test.js
// loads this file under node with the pragma line stripped.)
//
//   tiers   each core tier's clock, one sample per status (st.time), for
//           the CPU chart's Clock strip when the daemon's history has no
//           cpu_mhz_fast / cpu_mhz_dense series (a daemon older than
//           those series; also a CPU with one core type, where it omits
//           them). The page records while it is open; the strip reads the
//           last `n` seconds, a gap (NaN) where nothing was recorded.
//   edit    the last edit made on a tuning page ("Max Zen 4 → 4800 MHz ·
//           saved to Custom") with the daemon message it was made under,
//           for the page's bottom slot (lib/cpu.js slotText).

var KEEP = 600
var samples = []
var lastEdit = null

// One sample per daemon tick: a repeated or older `time` is ignored.
function record(time, fast, dense) {
  var t = Number(time)
  if (!isFinite(t)) return
  if (samples.length && t <= samples[samples.length - 1].t) return
  samples.push({ t: t, fast: finite(fast), dense: finite(dense) })
  if (samples.length > KEEP) samples.splice(0, samples.length - KEEP)
}

function finite(v) {
  if (v === null || v === undefined || v === "") return NaN
  var n = Number(v)
  return isFinite(n) && n > 0 ? n : NaN
}

// The recorded clocks at the history's sample times (`times`, oldest
// first: status.history.t): {fast: [...], dense: [...]}, NaN where no
// sample lies within half a second of a time.
function tierHistory(times) {
  var ts = times || []
  var fast = [], dense = []
  var j = 0
  for (var i = 0; i < ts.length; i++) {
    var t = Number(ts[i])
    while (j < samples.length && samples[j].t < t - 0.5) j++
    var hit = j < samples.length && Math.abs(samples[j].t - t) <= 0.5 ? samples[j] : null
    fast.push(hit ? hit.fast : NaN)
    dense.push(hit ? hit.dense : NaN)
  }
  return { fast: fast, dense: dense }
}

// `message` the daemon's message when the edit was made, `echo` the one
// the edit's own apply will leave ('Applied "custom"').
function setEdit(text, message, echo) {
  var s = function(v) { return String(v === null || v === undefined ? "" : v) }
  lastEdit = text ? { text: s(text), message: s(message), echo: s(echo) } : null
}

function edit() { return lastEdit }

// For tests: forget everything.
function reset() {
  samples = []
  lastEdit = null
}
