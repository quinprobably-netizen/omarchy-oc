import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/chart.js" as ChartLib

// Stacked strips: one band per series, each on its own pinned scale, so
// a clock in MHz, a temperature and a power draw stack in one box without
// their heights pretending to be comparable. A band carries its label as
// a small dim tag laid over the plot's top-left corner (the line passes
// under it, so the whole band height is plot) and its live value, in the
// series colour, in a gutter on the right at the height where the line
// ends. Thin separators divide the bands; `note` (the time window) sits
// once in the top-right corner.
//
//   series   [{values, color, label, value, min, max, fill, limit}]
//            `min`/`max` pin the band's scale (a missing one comes from
//            the data, lib/chart.js scaleOf). `fill` shades under the
//            line. `limit` names a real ceiling at the top of the scale
//            ("PL1"): a faint dashed line is drawn there with that label.
//            Gaps (NaN) of at most `maxGap` samples are bridged; longer
//            ones break the line, and a run shorter than `minRun` samples
//            is drawn as dots and never filled.
//   note     dim text in the top-right corner ("last 2 min")
//   weights  a share per band ([2, 1, 1]: the first band twice as tall as
//            the others); empty for equal bands
Rectangle {
  id: chart

  property var series: []
  property string note: ""
  property var weights: []
  property int minRun: 4
  property int maxGap: 2
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family

  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property var list: series || []
  readonly property var bandList: ChartLib.bands(list.length, height, 1, weights || [])
  // The plot area: a small inset on the left, the value gutter on the
  // right, a hair of room at the top so a line on its ceiling still shows.
  readonly property real padX: Style.space(6)
  readonly property real padTop: Style.space(2)
  readonly property real padBottom: Style.space(3)
  // The faint backing behind a tag laid over the plot.
  readonly property color tagColor: Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0.7)
  readonly property real gutter: valueMetrics.advanceWidth + Style.space(14)
  readonly property real plotRight: Math.max(padX, width - gutter)

  function longestValue() {
    var best = ""
    for (var i = 0; i < list.length; i++) {
      var v = String(list[i].value || "")
      if (v.length > best.length) best = v
    }
    return best
  }

  implicitHeight: Style.space(150)
  radius: Style.cornerRadius
  color: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.06)
  clip: true

  TextMetrics {
    id: valueMetrics
    font.family: chart.fontFamily
    font.pixelSize: Style.font.bodySmall
    text: chart.longestValue()
  }

  Canvas {
    id: canvas
    anchors.fill: parent

    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    Connections {
      target: chart
      function onListChanged() { canvas.requestPaint() }
      function onForegroundChanged() { canvas.requestPaint() }
      function onMinRunChanged() { canvas.requestPaint() }
      function onMaxGapChanged() { canvas.requestPaint() }
      function onBandListChanged() { canvas.requestPaint() }
      function onGutterChanged() { canvas.requestPaint() }
    }

    // Canvas styles are CSS strings; a QML colour (possibly translucent)
    // becomes one here so the series colour can be any colour value.
    function rgba(c, alpha) {
      return "rgba(" + Math.round(c.r * 255) + "," + Math.round(c.g * 255) + "," + Math.round(c.b * 255) + "," + (c.a * alpha) + ")"
    }

    function dashed(ctx, x0, x1, y) {
      var on = 3, off = 3
      ctx.beginPath()
      for (var x = x0; x < x1; x += on + off) {
        ctx.moveTo(x, y)
        ctx.lineTo(Math.min(x1, x + on), y)
      }
      ctx.stroke()
    }

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      if (width <= 0 || height <= 0) return
      var fg = chart.foreground
      var list = chart.list
      var bandList = chart.bandList
      var x0 = chart.padX, x1 = chart.plotRight

      // Separators between bands.
      ctx.strokeStyle = rgba(fg, 0.06)
      ctx.lineWidth = 1
      for (var b = 1; b < bandList.length; b++) {
        var sy = bandList[b].top - 0.5
        ctx.beginPath()
        ctx.moveTo(0, sy)
        ctx.lineTo(width, sy)
        ctx.stroke()
      }

      var n = ChartLib.sampleCount(list)

      for (var si = 0; si < list.length && si < bandList.length; si++) {
        var s = list[si]
        var band = bandList[si]
        var vals = s.values || []
        var sc = ChartLib.scaleOf(s, null, null)
        var c = typeof s.color === "string" && s.color !== "" ? Qt.color(s.color) : (s.color || fg)
        var top = band.top, h = band.height

        // The limit at the top of the scale, where there is a real one.
        if (s.limit && String(s.limit) !== "") {
          ctx.strokeStyle = rgba(fg, 0.3)
          ctx.lineWidth = 1
          dashed(ctx, x0, x1, Math.round(top + chart.padTop) + 0.5)
        }

        if (sc === null || n < 2) continue
        var xOf = function(i) { return x0 + i / (n - 1) * (x1 - x0) }
        var yOf = function(v) { return ChartLib.bandY(v, sc, top, h, chart.padTop, chart.padBottom) }
        var floor = top + h - chart.padBottom
        var lineWidth = s.fill ? 2 : 1.5

        var segs = ChartLib.segments(vals, chart.minRun, chart.maxGap)
        var bridged = chart.maxGap > 0 ? ChartLib.bridge(vals, chart.maxGap) : vals
        for (var r = 0; r < segs.length; r++) {
          var seg = segs[r]
          if (seg.dots) {
            ctx.fillStyle = rgba(c, 1)
            for (var d = seg.start; d <= seg.end; d++) {
              ctx.beginPath()
              ctx.arc(xOf(d), yOf(Number(bridged[d])), lineWidth * 0.8, 0, Math.PI * 2)
              ctx.fill()
            }
            continue
          }
          if (s.fill) {
            ctx.fillStyle = rgba(c, 0.12)
            ctx.beginPath()
            ctx.moveTo(xOf(seg.start), floor)
            for (var k = seg.start; k <= seg.end; k++) ctx.lineTo(xOf(k), yOf(Number(bridged[k])))
            ctx.lineTo(xOf(seg.end), floor)
            ctx.closePath()
            ctx.fill()
          }
          ctx.strokeStyle = rgba(c, 1)
          ctx.lineWidth = lineWidth
          ctx.lineJoin = "round"
          ctx.beginPath()
          ctx.moveTo(xOf(seg.start), yOf(Number(bridged[seg.start])))
          for (var m = seg.start + 1; m <= seg.end; m++) ctx.lineTo(xOf(m), yOf(Number(bridged[m])))
          ctx.stroke()
        }
      }
    }
  }

  // Per band: the label tag (top left, over the plot), the limit's name
  // (top right of the plot, on its dashed line) and the live value in
  // the gutter, level with the line's end.
  Repeater {
    model: chart.list

    Item {
      id: band
      required property var modelData
      required property int index
      readonly property var geom: index < chart.bandList.length ? chart.bandList[index] : ({ top: 0, height: 0 })
      readonly property var scale: ChartLib.scaleOf(modelData, null, null)
      readonly property var lastValue: ChartLib.lastFinite(modelData.values)
      readonly property color tone: modelData.color ? modelData.color : chart.foreground
      // The value sits level with the line's end, kept inside the band
      // and, in the first band, under the note.
      readonly property real lineY: scale !== null && lastValue !== null
        ? ChartLib.bandY(lastValue, scale, 0, geom.height, chart.padTop, chart.padBottom)
        : geom.height / 2
      readonly property real valueTop: index === 0 && chart.note !== "" ? noteText.height : Style.space(1)
      readonly property real valueBottom: geom.height - valueText.height - Style.space(1)

      y: geom.top
      width: chart.width
      height: geom.height

      Rectangle {
        visible: labelText.text !== ""
        x: chart.padX - Style.space(2)
        y: Style.space(1)
        width: labelText.width + Style.space(4)
        height: labelText.height
        radius: Style.cornerRadius > 0 ? Style.space(2) : 0
        color: chart.tagColor
        Text {
          id: labelText
          x: Style.space(2)
          textFormat: Text.PlainText
          text: String(band.modelData.label || "")
          color: chart.dim
          font.family: chart.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      Rectangle {
        visible: limitText.text !== ""
        x: chart.plotRight - width - Style.space(4)
        y: Style.space(1)
        width: limitText.width + Style.space(4)
        height: limitText.height
        radius: Style.cornerRadius > 0 ? Style.space(2) : 0
        color: chart.tagColor
        Text {
          id: limitText
          x: Style.space(2)
          textFormat: Text.PlainText
          text: String(band.modelData.limit || "")
          color: chart.dim
          opacity: 0.8
          font.family: chart.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      Text {
        id: valueText
        anchors.right: parent.right
        anchors.rightMargin: Style.space(6)
        y: Math.max(band.valueTop, Math.min(band.valueBottom, band.lineY - height / 2))
        textFormat: Text.PlainText
        text: String(band.modelData.value || "")
        color: band.tone
        font.family: chart.fontFamily
        font.pixelSize: Style.font.bodySmall
        Behavior on y { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
      }
    }
  }

  Text {
    id: noteText
    visible: chart.note !== ""
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.rightMargin: Style.space(6)
    anchors.topMargin: Style.space(1)
    textFormat: Text.PlainText
    text: chart.note
    color: chart.dim
    opacity: 0.8
    font.family: chart.fontFamily
    font.pixelSize: Style.font.caption
  }
}
