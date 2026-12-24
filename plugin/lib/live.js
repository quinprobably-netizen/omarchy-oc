.pragma library
// Session memory the CPU and GPU pages share and that outlives a page
// (Panel.qml's Loader rebuilds a page on every visit): `.pragma library`
// keeps one copy per QML engine. Nothing is persisted. (tests/cpugpu.test.js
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

// One sample per daemon tick: a repeated `time` is ignored, one before the
// last sample's means the clock was set back and starts over.
function record(time, fast, dense) {
  var t = Number(time)
  if (!isFinite(t)) return
  var last = samples.length ? samples[samples.length - 1].t : -Infinity
  if (t === last) return
  if (t < last) samples = []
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
// sample lies within half a second of a time. Read from the newest back:
// the times before a clock step belong to no sample after it.
function tierHistory(times) {
  var ts = times || []
  var fast = [], dense = []
  var j = samples.length - 1
  for (var i = ts.length - 1; i >= 0; i--) {
    var t = Number(ts[i])
    while (j >= 0 && samples[j].t > t + 0.5) j--
    var hit = j >= 0 && Math.abs(samples[j].t - t) <= 0.5 ? samples[j] : null
    fast[i] = hit ? hit.fast : NaN
    dense[i] = hit ? hit.dense : NaN
  }
  return { fast: fast, dense: dense }
}

// `message` the daemon's message when the edit was made, `echo` the one
// the edit's own apply will leave ('Applied "custom"'), `dropped` the
// client's count then: one more, and the edit did not go into the profile.
function setEdit(text, message, echo, dropped) {
  var s = function(v) { return String(v === null || v === undefined ? "" : v) }
  lastEdit = text ? { text: s(text), message: s(message), echo: s(echo), dropped: dropped } : null
}

function edit() { return lastEdit }

// For tests: forget everything.
function reset() {
  samples = []
  lastEdit = null
}
