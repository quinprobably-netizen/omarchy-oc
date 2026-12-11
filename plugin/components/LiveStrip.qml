import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../lib/chart.js" as ChartLib

// One strip of the CPU and GPU pages' live chart:
//
//   Clock  ‾‾\_/‾‾‾‾‾\__/‾‾‾ - - - -   Zen 4 3626 · Zen 4c 2904 MHz
//                                                         / 5273 max
//
// the reading's name (sans, dim; `tip` a tooltip on it), its trace over
// the pushed history (a neutral line on a faint fill; `values2` a second,
// dimmer line, dashed while `dash2`: the Zen 4c tier; `line2: false` keeps
// values2 for the readout only, the GPU's memory), the limit in force as
// a dashed line, and on the right the reading now (`now`, Segments parts:
// figures mono in fg, urgent while `hot`) with the limit under it (`lim`,
// "/ 95 limit", smaller and fainter), both right-aligned. The scale runs
// from 0 to `max`.
//
// Hover (or the page's keyboard cursor on the chart, `cursorIndex`) reads
// a past sample: a hairline at that sample and its value in the readout,
// labelled as `now` is (`names` the two values' words, "Zen 4"/"Zen 4c" or
// ""/"mem"; `unitEach` the unit after each value; `suffix` a word after
// the unit, "pkg"), with how long ago (`ageText`) in the limit's place.
// `hovered(index)` reports the sample under the pointer (−1 on leaving) so
// every strip of a chart follows the same one. `readoutNeed` is the
// natural width of the wider of `now` and `lim`: the page sizes every
// strip's `readoutWidth` to the widest, so the plots share one width.
Item {
  id: strip

  required property var root
  property string label: ""
  property var values: []
  property var values2: []
  property real max: 100
  property var limitAt: null
  property var now: []
  property var lim: []
  property bool hot: false
  property string unit: ""
  property var names: []
  property bool unitEach: false
  property string suffix: ""
  property bool line2: true
  property bool dash2: false
  property string tip: ""
  // The sample to read (−1: the newest, the readout shows `now`).
  property int cursorIndex: -1
  property string ageText: ""
  property real labelWidth: Commons.Style.space(56)
  property real readoutWidth: Commons.Style.space(160)

  signal hovered(int index)

  readonly property int count: Math.max(values ? values.length : 0, values2 ? values2.length : 0)
  readonly property color mark: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.82)
  readonly property color mark2: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.5)

  // Parts that came through a model ([text, kind] pairs lose their
  // array-ness on the way) as {text, kind}.
  function partsOf(list) {
    var out = []
    var n = list && typeof list.length === "number" ? list.length : 0
    for (var i = 0; i < n; i++) {
      var p = list[i]
      if (!p) continue
      out.push(p.text !== undefined ? { text: String(p.text), kind: String(p.kind) } : { text: String(p[0]), kind: String(p[1]) })
    }
    return out
  }
  function valueAt(list, i) {
    var v = list && i >= 0 && i < list.length ? Number(list[i]) : NaN
    return isFinite(v) ? v : null
  }
  // The readout for a past sample, labelled as `now` ("Zen 4 3412 · Zen
  // 4c 2903 MHz", "41 °C · mem 50 °C", "12 W pkg"), "45 s ago" after it.
  function sampleParts(a, b, figure) {
    var nm = names || []
    var out = []
    var push = function(name, v) {
      if (out.length) out.push(["·", "w"])
      if (name) out.push([String(name), "w"])
      out.push([figure !== undefined ? figure : String(Math.round(v)), "n"])
      if (unitEach && unit !== "") out.push([unit, "w"])
    }
    if (a !== null) push(nm.length > 0 ? nm[0] : "", a)
    if (b !== null) push(nm.length > 1 ? nm[1] : "", b)
    if (out.length && !unitEach && unit !== "") out.push([unit, "w"])
    if (out.length && suffix !== "") out.push([suffix, "w"])
    if (!out.length) out.push(["—", "w"])
    return out
  }
  readonly property var cursorParts: {
    if (cursorIndex < 0) return []
    var b = values2 && values2.length ? valueAt(values2, cursorIndex) : null
    return sampleParts(valueAt(values, cursorIndex), b)
  }
  // The widest a sample's readout gets: every figure as wide as the
  // scale's top ("8888"), so neither a reading growing a digit nor a
  // hovered sample outgrows the room the page gave it.
  readonly property var widestParts: sampleParts(values && values.length ? 0 : null, values2 && values2.length ? 0 : null,
    String(Math.round(Math.max(1, Number(max) || 1))).replace(/\d/g, "8"))
  // The readout's natural width (`now` over `lim`, and the widest sample),
  // for the page.
  readonly property real readoutNeed: Math.max(nowMeasure.naturalWidth, limMeasure.naturalWidth, widestMeasure.naturalWidth)

  implicitHeight: Commons.Style.space(34)

  Text {
    anchors.verticalCenter: parent.verticalCenter
    width: strip.labelWidth
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: strip.label
    color: strip.root.dim
    font.family: strip.root.sansFamily
    font.pixelSize: strip.root.typeSmall
    HoverHandler { id: labelHover; enabled: strip.tip !== "" }
    LazyTip {
      shown: labelHover.hovered && strip.tip !== ""
      delay: 400
      text: strip.tip
      maxWidth: Commons.Style.space(320)
    }
  }

  Item {
    id: plot
    x: strip.labelWidth
    y: Commons.Style.space(2)
    width: Math.max(0, strip.width - strip.labelWidth - strip.readoutWidth)
    height: strip.height - Commons.Style.space(4)

    Canvas {
      id: canvas
      anchors.fill: parent
      renderTarget: Canvas.Image
      // Repaint on any input change.
      readonly property var inputs: [strip.values, strip.values2, strip.line2, strip.dash2, strip.max, strip.limitAt, strip.mark, strip.mark2, width, height]
      onInputsChanged: requestPaint()
      onPaint: {
        var g = getContext("2d")
        g.reset()
        var w = width, h = height
        var top = Math.max(1e-6, Number(strip.max) || 1)
        var n = strip.count
        function yOf(v) { return h - 1 - Math.max(0, Math.min(1, v / top)) * (h - 3) }
        function xOf(i) { return n <= 1 ? w : i * w / (n - 1) }
        // Unbroken runs of finite samples; a lone sample is a dot.
        function trace(raw, color, fill, dash) {
          if (!raw || raw.length === 0) return
          // Gaps of a sample or two are bridged (a missed sensor read).
          var list = ChartLib.bridge(raw, 2)
          var runs = ChartLib.segments(list, 1)
          for (var r = 0; r < runs.length; r++) {
            var a = runs[r].start, b = runs[r].end
            if (a === b) {
              g.fillStyle = color
              g.fillRect(xOf(a) - 1, yOf(Number(list[a])) - 1, 2, 2)
              continue
            }
            g.beginPath()
            g.moveTo(xOf(a), yOf(Number(list[a])))
            for (var i = a + 1; i <= b; i++) g.lineTo(xOf(i), yOf(Number(list[i])))
            if (fill) {
              g.lineTo(xOf(b), h)
              g.lineTo(xOf(a), h)
              g.closePath()
              g.fillStyle = Qt.rgba(strip.root.fg.r, strip.root.fg.g, strip.root.fg.b, 0.07)
              g.fill()
            } else {
              g.strokeStyle = color
              g.lineWidth = 1.3
              g.lineJoin = "round"
              g.setLineDash(dash ? [4, 3] : [])
              g.stroke()
              g.setLineDash([])
            }
          }
        }
        trace(strip.values, strip.mark, true)
        if (strip.line2) trace(strip.values2, strip.mark2, false, strip.dash2)
        trace(strip.values, strip.mark, false)
        var lim = strip.limitAt === null || strip.limitAt === undefined ? NaN : Number(strip.limitAt)
        if (isFinite(lim)) {
          var y = Math.round(yOf(lim)) + 0.5
          g.strokeStyle = strip.root.dim2
          g.lineWidth = 1
          g.setLineDash([3, 3])
          g.beginPath()
          g.moveTo(0, y)
          g.lineTo(w, y)
          g.stroke()
        }
      }
    }

    // The baseline.
    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: strip.root.lineColor }

    // The sample being read.
    Rectangle {
      visible: strip.cursorIndex >= 0 && strip.count > 1
      x: Math.round(strip.cursorIndex * (plot.width / Math.max(1, strip.count - 1)))
      width: 1
      height: parent.height
      color: strip.root.dim
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.NoButton
      onPositionChanged: function(m) {
        if (strip.count < 2) return
        strip.hovered(Math.max(0, Math.min(strip.count - 1, Math.round(m.x / Math.max(1, width) * (strip.count - 1)))))
      }
      onExited: strip.hovered(-1)
    }
  }

  // Measures only: `now` and `lim` as they read at rest.
  Segments { id: nowMeasure; visible: false; root: strip.root; size: strip.root.typeBody; parts: strip.partsOf(strip.now) }
  Segments { id: limMeasure; visible: false; root: strip.root; size: strip.root.typeSmall; parts: strip.partsOf(strip.lim) }
  Segments { id: widestMeasure; visible: false; root: strip.root; size: strip.root.typeBody; parts: strip.widestParts }

  // The reading over its limit, right-aligned: two short lines instead of
  // one long one, so the labelled readouts leave the plot its width.
  Column {
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    spacing: 0
    Segments {
      id: nowText
      anchors.right: parent.right
      root: strip.root
      size: strip.root.typeBody
      parts: strip.cursorIndex >= 0 ? strip.cursorParts : strip.partsOf(strip.now)
      numberColor: strip.hot && strip.cursorIndex < 0 ? strip.root.urgent : strip.root.fg
    }
    Segments {
      anchors.right: parent.right
      root: strip.root
      size: strip.root.typeSmall
      parts: strip.cursorIndex >= 0 ? (strip.ageText !== "" ? [[strip.ageText, "h"]] : []) : strip.partsOf(strip.lim)
      wordColor: strip.root.dim2
      numberColor: strip.root.dim2
    }
  }
}
