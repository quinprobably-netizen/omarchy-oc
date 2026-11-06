// Pure helpers for components/Chart.qml. No QML types here so
// tests/chart.test.js can load this file under node.

function finite(v) {
  if (v === null || v === undefined || v === "") return null
  var n = Number(v)
  return isFinite(n) ? n : null
}

// The y range a series is drawn on: its own `min`/`max`, else the chart's
// `minY`/`maxY`, else the real minimum and maximum of its finite samples.
// Flat data gets a one-unit band each way; nothing to scale by gives null.
function scaleOf(s, minY, maxY) {
  var lo = finite(s ? s.min : null)
  if (lo === null) lo = finite(minY)
  var hi = finite(s ? s.max : null)
  if (hi === null) hi = finite(maxY)
  if (lo === null || hi === null) {
    var vals = s && s.values ? s.values : []
    var dataLo = Infinity, dataHi = -Infinity
    for (var i = 0; i < vals.length; i++) {
      var v = finite(vals[i])
      if (v === null) continue
      if (v < dataLo) dataLo = v
      if (v > dataHi) dataHi = v
    }
    if (lo === null) lo = dataLo
    if (hi === null) hi = dataHi
  }
  if (!isFinite(lo) || !isFinite(hi)) return null
  if (hi - lo < 1e-9) { lo -= 1; hi += 1 }
  return { lo: lo, hi: hi }
}

// Every series spans the same time axis: index i of n samples.
function sampleCount(list) {
  var n = 0
  for (var i = 0; i < (list || []).length; i++) {
    var vals = list[i] && list[i].values ? list[i].values : []
    if (vals.length > n) n = vals.length
  }
  return n
}

// A copy of `vals` with every gap of at most `maxGap` samples that sits
// between two finite samples filled with the value before it. A sensor
// that misses one reading in a hundred (gpu_w does) would otherwise
// break the line into short runs the dot rule turns into stipple; only
// gaps longer than `maxGap`, and leading/trailing ones, stay gaps.
function bridge(vals, maxGap) {
  var list = vals || []
  var span = Math.max(0, Number(maxGap) || 0)
  var out = list.slice()
  var lastFinite = -1
  for (var i = 0; i < list.length; i++) {
    if (finite(list[i]) === null) continue
    var gap = i - lastFinite - 1
    if (lastFinite >= 0 && gap > 0 && gap <= span) {
      for (var j = lastFinite + 1; j < i; j++) out[j] = list[lastFinite]
    }
    lastFinite = i
  }
  return out
}

// The unbroken runs of finite samples: [{start, end, dots}] with both ends
// inclusive. A run shorter than `minRun` samples is marked `dots`: the
// chart draws it as a dot per sample and never fills it, so a line that is
// mostly gaps shows where it sits without turning into a row of slats.
// Gaps of at most `maxGap` samples are bridged first (see bridge), so one
// dropped reading does not cut a line.
function segments(vals, minRun, maxGap) {
  var list = maxGap ? bridge(vals, maxGap) : (vals || [])
  var need = Math.max(1, Number(minRun) || 1)
  var out = []
  var start = -1
  for (var j = 0; j <= list.length; j++) {
    var ok = j < list.length && finite(list[j]) !== null
    if (ok && start < 0) start = j
    if (!ok && start >= 0) {
      var end = j - 1
      out.push({ start: start, end: end, dots: end - start + 1 < need })
      start = -1
    }
  }
  return out
}

// The y of a value inside one band: `top`..`top + height` with `padTop`
// and `padBottom` kept clear, the scale's low end at the bottom. Values
// outside the scale sit on its edge.
function bandY(v, sc, top, height, padTop, padBottom) {
  var span = sc.hi - sc.lo
  var f = span > 0 ? Math.max(0, Math.min(1, (Number(v) - sc.lo) / span)) : 0
  var inner = Math.max(0, height - padTop - padBottom)
  return top + height - padBottom - f * inner
}

// Where a series' limit line sits inside its band (the same frame as
// bandY), or null for none: at `limitAt` when that is a value on the
// scale, else at the top of the scale when the series names a `limit`
// with no value (a ceiling that is the scale top). An unscaled band has
// nowhere to draw it.
function limitY(s, sc, top, height, padTop, padBottom) {
  if (!s || !sc) return null
  var at = finite(s.limitAt)
  if (at !== null) return bandY(at, sc, top, height, padTop, padBottom)
  if (s.limit && String(s.limit) !== "") return bandY(sc.hi, sc, top, height, padTop, padBottom)
  return null
}

// The latest finite sample, or null: where a band's value text sits.
function lastFinite(vals) {
  var list = vals || []
  for (var i = list.length - 1; i >= 0; i--) {
    var v = finite(list[i])
    if (v !== null) return v
  }
  return null
}

// A copy of `vals` with short runs of zeros held at the clock before them.
// A GPU in rc6 reads 0 MHz for a sample or two between frames even under
// load; plotted as they come, those blips turn a busy clock into a
// sawtooth. A run of at most `maxRun` zeros after a positive sample
// carries that sample instead; a longer run is real idle and stays at 0.
// Unlike Model.tileSeries the trailing run is held too, so the line's end
// and the value read from it (lastFinite) agree: the readout says idle
// only once the current run of zeros is longer than `maxRun`. A blip at
// the very start of the window (its busy sample before it has scrolled
// off) has nothing to hold, so a leading run of at most `maxRun` zeros
// takes the first non-zero sample after it instead: the line starts
// level, not with a ramp up from 0.
function holdBlips(vals, maxRun) {
  var list = vals || []
  var span = Math.max(0, Number(maxRun) || 0)
  var out = list.slice()
  var lead = 0
  while (lead < out.length && finite(out[lead]) === 0) lead++
  if (lead > 0 && lead <= span && finite(out[lead]) > 0) for (var h = 0; h < lead; h++) out[h] = out[lead]
  for (var i = 1; i < out.length; i++) {
    if (finite(out[i]) !== 0 || !(finite(out[i - 1]) > 0)) continue
    var j = i
    while (j < out.length && finite(out[j]) === 0) j++
    if (j - i <= span) for (var k = i; k < j; k++) out[k] = out[i - 1]
    i = j - 1
  }
  return out
}

// Where the n bands of a stacked chart sit: [{top, height}], `gap` pixels
// apart (the separator), the last one taking the rounding remainder. The
// bands are equal unless `weights` gives a share per band ([2, 1, 1]: the
// first twice the others); a missing or unusable weight counts as 1.
function bands(n, height, gap, weights) {
  var count = Math.max(0, Math.floor(Number(n) || 0))
  var out = []
  if (count === 0) return out
  var w = [], total = 0
  for (var i = 0; i < count; i++) {
    var wi = weights && i < weights.length ? Number(weights[i]) : NaN
    w.push(isFinite(wi) && wi > 0 ? wi : 1)
    total += w[i]
  }
  var inner = height - gap * (count - 1)
  var y = 0
  for (var b = 0; b < count; b++) {
    var top = Math.round(y)
    y += inner * w[b] / total
    var bottom = b === count - 1 ? height : Math.round(y)
    out.push({ top: top, height: Math.max(0, bottom - top) })
    y += gap
  }
  return out
}

if (typeof module !== "undefined") {
  module.exports = {
    scaleOf: scaleOf, sampleCount: sampleCount, segments: segments, bridge: bridge, bandY: bandY, bands: bands,
    lastFinite: lastFinite, holdBlips: holdBlips, limitY: limitY
  }
}
