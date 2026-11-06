import QtQuick

// A filled line over the last N samples. Gaps (NaN) break the line.
//
// Pin the scale with `min`/`max` (both set) so the height means magnitude:
// a 68 % line sits at 68 % of the height, not wherever the last two
// minutes' range puts it. Unset, it falls back to the data's own range.
// Runs shorter than `minRun` samples draw as a dot, not a filled slat.
// `midRule` draws a faint rule at half the scale, so a reader can place
// the line against the ceiling the tile prints.
Canvas {
  id: canvas

  property var values: []
  property color color: "white"
  property var min: null
  property var max: null
  property int minRun: 4
  property bool midRule: false
  // An optional second line, {values, color}: drawn dimmer and without a
  // fill, on the same scale (the CPU tile's fastest core under the average).
  property var extra: null
  onExtraChanged: requestPaint()

  onMinChanged: requestPaint()
  onMaxChanged: requestPaint()
  onMidRuleChanged: requestPaint()

  onValuesChanged: requestPaint()
  onColorChanged: requestPaint()
  onWidthChanged: requestPaint()
  onHeightChanged: requestPaint()

  onPaint: {
    var ctx = getContext("2d")
    ctx.reset()
    var vals = values || []
    var n = vals.length
    if (n < 2 || width <= 0 || height <= 0) return
    var lo = Infinity, hi = -Infinity, finite = 0
    for (var i = 0; i < n; i++) {
      var v = Number(vals[i])
      if (!isFinite(v)) continue
      finite++
      if (v < lo) lo = v
      if (v > hi) hi = v
    }
    // The extra line shares the scale: an unpinned one stretches to it.
    var xv = extra && extra.values ? extra.values : []
    for (var e = 0; e < xv.length; e++) {
      var ev = Number(xv[e])
      if (!isFinite(ev)) continue
      if (ev < lo) lo = ev
      if (ev > hi) hi = ev
    }
    if (finite < 1) return
    var pinned = min !== null && max !== null && isFinite(Number(min)) && isFinite(Number(max)) && Number(max) > Number(min)
    if (pinned) { lo = Number(min); hi = Number(max) }
    else if (hi - lo < 1e-9) { lo -= 1; hi += 1 }
    var pad = 1.5
    var span = hi - lo
    var xOf = function(i) { return i / (n - 1) * width }
    var yOf = function(v) {
      var f = Math.max(0, Math.min(1, (v - lo) / span))
      return height - pad - f * (height - pad * 2)
    }
    var baseline = height - pad

    if (canvas.midRule) {
      var my = Math.round(yOf(lo + span / 2)) + 0.5
      ctx.strokeStyle = Qt.rgba(color.r, color.g, color.b, 0.22)
      ctx.lineWidth = 1
      ctx.beginPath()
      ctx.moveTo(0, my)
      ctx.lineTo(width, my)
      ctx.stroke()
    }

    // The extra line first, under the main one: a thinner stroke at
    // half strength, no fill; gaps break it.
    if (xv.length === n) {
      var xc = extra.color !== undefined ? Qt.lighter(extra.color, 1) : color
      ctx.strokeStyle = Qt.rgba(xc.r, xc.g, xc.b, 0.5)
      ctx.lineWidth = 1
      ctx.lineJoin = "round"
      var open = false
      ctx.beginPath()
      for (var q = 0; q < n; q++) {
        var qv = Number(xv[q])
        if (!isFinite(qv)) { open = false; continue }
        if (!open) { ctx.moveTo(xOf(q), yOf(qv)); open = true }
        else ctx.lineTo(xOf(q), yOf(qv))
      }
      ctx.stroke()
    }

    // Fill each unbroken run down to the 0 baseline, then stroke the line.
    ctx.fillStyle = Qt.rgba(color.r, color.g, color.b, 0.10)
    ctx.strokeStyle = color
    ctx.lineWidth = 1.5
    ctx.lineJoin = "round"
    var runStart = -1
    for (var j = 0; j <= n; j++) {
      var ok = j < n && isFinite(Number(vals[j]))
      if (ok && runStart < 0) runStart = j
      if (!ok && runStart >= 0) {
        var end = j - 1
        if (end - runStart + 1 < canvas.minRun) {
          // A blip: a dot per sample, no fill.
          ctx.fillStyle = color
          for (var d = runStart; d <= end; d++) {
            ctx.beginPath()
            ctx.arc(xOf(d), yOf(Number(vals[d])), 1.2, 0, Math.PI * 2)
            ctx.fill()
          }
          ctx.fillStyle = Qt.rgba(color.r, color.g, color.b, 0.10)
        } else {
          ctx.beginPath()
          ctx.moveTo(xOf(runStart), baseline)
          for (var k = runStart; k <= end; k++) ctx.lineTo(xOf(k), yOf(Number(vals[k])))
          ctx.lineTo(xOf(end), baseline)
          ctx.closePath()
          ctx.fill()
          ctx.beginPath()
          ctx.moveTo(xOf(runStart), yOf(Number(vals[runStart])))
          for (var m = runStart + 1; m <= end; m++) ctx.lineTo(xOf(m), yOf(Number(vals[m])))
          ctx.stroke()
        }
        runStart = -1
      }
    }
  }
}
