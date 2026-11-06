import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/chart.js" as ChartLib

// Several series in one box, each line on its own scale so a clock in MHz,
// a temperature and a power draw can share the chart. A legend swatch per
// series sits in the top-left corner, with `note` (the time window) after
// the last one.
//
//   series   [{values, color, label, min, max}]: `min`/`max` fix the
//            series' scale; a missing one falls back to minY/maxY, then to
//            the data (lib/chart.js scaleOf). Gaps (NaN) break the line.
//            A run shorter than `minRun` samples is drawn as dots and never
//            filled, so a line that is mostly gaps is not a row of slats.
//   minY     the chart's default scale (null: from the data)
//   maxY
//   note     dim text at the end of the legend ("last 3 min")
Rectangle {
  id: chart

  property var series: []
  property var minY: null
  property var maxY: null
  property string note: ""
  property int minRun: 4
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family
  property int gridLines: 3

  readonly property color dim: Qt.darker(foreground, 1.4)

  implicitHeight: Style.space(96)
  radius: Style.cornerRadius
  color: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.06)
  clip: true

  Canvas {
    id: canvas
    anchors.fill: parent
    anchors.margins: Style.space(1)

    readonly property var list: chart.series || []
    readonly property real padY: Style.space(4)

    onListChanged: requestPaint()
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    Connections {
      target: chart
      function onForegroundChanged() { canvas.requestPaint() }
      function onMinYChanged() { canvas.requestPaint() }
      function onMaxYChanged() { canvas.requestPaint() }
      function onMinRunChanged() { canvas.requestPaint() }
    }

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      if (width <= 0 || height <= 0) return
      var fg = chart.foreground

      // Grid.
      ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.08)
      ctx.lineWidth = 1
      for (var g = 1; g <= chart.gridLines; g++) {
        var gy = Math.round(height * g / (chart.gridLines + 1)) + 0.5
        ctx.beginPath()
        ctx.moveTo(0, gy)
        ctx.lineTo(width, gy)
        ctx.stroke()
      }

      var list = canvas.list
      var n = ChartLib.sampleCount(list)
      if (n < 2) return

      for (var si = 0; si < list.length; si++) {
        var s = list[si]
        var vals = s.values || []
        var sc = ChartLib.scaleOf(s, chart.minY, chart.maxY)
        if (sc === null) continue
        var span = sc.hi - sc.lo
        var color = s.color || fg
        // Every series spans the same time axis: index i is sample i of n.
        var xOf = function(i) { return i / (n - 1) * width }
        var yOf = function(v) {
          var f = Math.max(0, Math.min(1, (v - sc.lo) / span))
          return height - padY - f * (height - padY * 2)
        }

        var c = Qt.color(color)
        var lineWidth = si === 0 ? 2 : 1.5
        var fillStyle = Qt.rgba(c.r, c.g, c.b, 0.12)
        var segs = ChartLib.segments(vals, chart.minRun)
        for (var r = 0; r < segs.length; r++) {
          var seg = segs[r]
          if (seg.dots) {
            ctx.fillStyle = color
            for (var d = seg.start; d <= seg.end; d++) {
              ctx.beginPath()
              ctx.arc(xOf(d), yOf(Number(vals[d])), lineWidth * 0.8, 0, Math.PI * 2)
              ctx.fill()
            }
            continue
          }
          if (si === 0) {
            ctx.fillStyle = fillStyle
            ctx.beginPath()
            ctx.moveTo(xOf(seg.start), height)
            for (var k = seg.start; k <= seg.end; k++) ctx.lineTo(xOf(k), yOf(Number(vals[k])))
            ctx.lineTo(xOf(seg.end), height)
            ctx.closePath()
            ctx.fill()
          }
          ctx.strokeStyle = color
          ctx.lineWidth = lineWidth
          ctx.lineJoin = "round"
          ctx.beginPath()
          ctx.moveTo(xOf(seg.start), yOf(Number(vals[seg.start])))
          for (var m = seg.start + 1; m <= seg.end; m++) ctx.lineTo(xOf(m), yOf(Number(vals[m])))
          ctx.stroke()
        }
      }
    }
  }

  // Legend: one swatch and label per series, then the note, on a pill so
  // it stays readable where a line runs under it.
  Rectangle {
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.margins: Style.space(4)
    width: legend.implicitWidth + Style.space(8)
    height: legend.implicitHeight + Style.space(4)
    radius: height / 2
    color: Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0.75)
  }

  Row {
    id: legend
    anchors.left: parent.left
    anchors.top: parent.top
    anchors.leftMargin: Style.space(8)
    anchors.topMargin: Style.space(6)
    spacing: Style.space(8)

    Repeater {
      model: chart.series || []

      Row {
        required property var modelData
        spacing: Style.space(4)

        Rectangle {
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(7)
          height: width
          radius: Math.max(1, Style.space(1))
          color: parent.modelData.color || chart.foreground
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: String(parent.modelData.label || "")
          color: chart.foreground
          font.family: chart.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }

    Text {
      visible: chart.note !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: chart.note
      color: chart.dim
      font.family: chart.fontFamily
      font.pixelSize: Style.font.caption
    }
  }
}
