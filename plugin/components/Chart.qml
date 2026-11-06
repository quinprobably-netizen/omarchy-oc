import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/chart.js" as ChartLib

// Stacked strips: one band per series, each on its own pinned scale, so
// a clock in MHz, a temperature and a power draw stack in one box without
// their heights pretending to be comparable. Each band starts with one
// header row: its tag (the name, plus the scale top when no limit line
// states a scale: "Clock · 2400 MHz", "Temp") on the left in dim text and
// its live value on the right in the series colour, both on one baseline,
// so the three readouts line up. The plot fills the rest of the band. A
// series with a real ceiling inside its scale (`limitAt`) gets a faint
// dashed line there; its label ("90 °C", "PL1 150 W") sits in a gap at
// the line's LEFT end, on the line, so it reads as the line's name and
// the right-hand column holds only the live value. Thin separators divide the bands. Under
// them one thin axis row reads `note` (the time window, "last 2 min") on
// the left and `nowText` ("now") on the right: the direction of time.
//
//   series   [{values, color, label, value, min, max, fill, limit, limitAt}]
//            `min`/`max` pin the band's scale (a missing one comes from
//            the data, lib/chart.js scaleOf). `fill` shades under the
//            line. `limitAt` is a value on the scale to mark with a
//            dashed line labelled `limit` ("PL1 150 W"); `limit` alone
//            marks the top of the scale. Gaps (NaN) of at most `maxGap`
//            samples are bridged; longer ones break the line, and a run
//            shorter than `minRun` samples is drawn as dots and never
//            filled. An optional `extra` {values, color, label} is a
//            second, dimmer line in the same band on the same scale (a
//            peak under an average, a memory temperature under the
//            core's), never filled; the readout names it after the main
//            figure ("2954 · peak core 5147 MHz", lib/chart.js sampleText).
//   note     the axis row's left end ("last 2 min"); the row shows while
//            either end has text
//   nowText  the axis row's right end ("now")
//   weights  a share per band ([2, 1, 1]: the first band twice as tall as
//            the others); empty for equal bands
//   tick     seconds per sample: the time ticks (a faint 1 px mark at each
//            band's floor every 30 s, and one "−1 min" caption mid-axis)
//            and the hover offset are read from it
//
// Reading a past sample: with the pointer over the plot (or the keyboard
// cursor on the chart, ←/→ to move), a 1 px rule runs through every band
// at that sample, each header value becomes that sample's value in the
// same slot ("2280 MHz", the series' `unit`/`digits`/`idle`), and the axis
// row's `nowText` becomes the offset ("−47 s"). Nothing moves: only text
// changes. Leaving the plot, or the cursor leaving the chart, goes back to
// the live values.
Rectangle {
  id: chart

  property var series: []
  property string note: ""
  property string nowText: ""
  property var weights: []
  property int minRun: 4
  property int maxGap: 2
  property real tick: 1
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family

  // ---- the sample under the pointer or the keyboard cursor ----
  property bool hasCursor: false
  property int mouseIndex: -1
  property int keyIndex: -1
  readonly property int sampleCount: ChartLib.sampleCount(list)
  readonly property int hoverIndex: {
    var i = mouseIndex >= 0 ? mouseIndex : keyIndex
    return i >= 0 && sampleCount > 0 ? Math.min(i, sampleCount - 1) : -1
  }
  // lib/focus.js: a chart with nothing to read takes no cursor.
  readonly property bool keyEnabled: sampleCount >= 2
  // One ←/→ press moves this many seconds (a 2-minute window in 24 steps).
  property real keySeconds: 5
  function keyEnter() { keyIndex = sampleCount - 1 }
  // Enter jumps the scrub back to "now" (the newest sample).
  function keyActivate() { keyIndex = sampleCount - 1 }
  function keyStep(dx) {
    var n = sampleCount
    if (n < 1) return
    var per = Math.max(1, Math.round(keySeconds / (tick > 0 ? tick : 1)))
    var base = keyIndex >= 0 ? Math.min(keyIndex, n - 1) : n - 1
    keyIndex = Math.max(0, Math.min(n - 1, base + (dx < 0 ? -per : per)))
  }
  onHasCursorChanged: if (!hasCursor) keyIndex = -1

  readonly property color dim: Qt.darker(foreground, 1.4)
  // The fainter print (limit labels, the axis row): root.dim2 in Panel.qml.
  property color dim2: Qt.rgba(dim.r, dim.g, dim.b, 0.78)
  readonly property var list: series || []
  readonly property bool showAxis: note !== "" || nowText !== ""
  readonly property real axisHeight: showAxis ? axisMetrics.height + Style.space(2) : 0
  readonly property var bandList: ChartLib.bands(list.length, height - axisHeight, 1, weights || [])
  // The plot area of a band: under its header row, a small inset at both
  // sides, a hair of room at the top so a line on its ceiling still
  // shows, and at the bottom so the floor is not the separator.
  readonly property real padX: Style.space(6)
  readonly property real padTop: Style.space(2)
  readonly property real padBottom: Style.space(3)
  readonly property real headerHeight: headerMetrics.height + Style.space(2)
  readonly property real plotRight: Math.max(padX, width - padX)
  // The faint backing behind the limit label, so a line pinned at its
  // limit does not run through the text.
  readonly property color tagColor: Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0.7)

  implicitHeight: Style.space(184)
  radius: Style.cornerRadius
  color: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.06)

  CursorRing { visible: chart.hasCursor; baseRadius: chart.radius; foreground: chart.foreground; accent: chart.accent }

  TextMetrics {
    id: headerMetrics
    font.family: chart.fontFamily
    font.pixelSize: Style.font.bodySmall
    text: "0"
  }

  TextMetrics {
    id: axisMetrics
    font.family: chart.fontFamily
    font.pixelSize: Style.font.caption
    text: "0"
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
      function onHeaderHeightChanged() { canvas.requestPaint() }
      function onTickChanged() { canvas.requestPaint() }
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
      // Every 30 s back from now: a faint 1 px tick standing on each
      // band's floor, under the data.
      var ticks = ChartLib.timeTicks(n, chart.tick, 30)
      if (ticks.length > 0) {
        ctx.strokeStyle = rgba(fg, 0.22)
        ctx.lineWidth = 1
        var tickLen = Style.space(4)
        for (var tb = 0; tb < list.length && tb < bandList.length; tb++) {
          var fy = bandList[tb].top + bandList[tb].height - chart.padBottom
          ctx.beginPath()
          for (var ti = 0; ti < ticks.length; ti++) {
            var tx = Math.round(ChartLib.xAt(ticks[ti].index, x0, x1, n)) + 0.5
            ctx.moveTo(tx, fy)
            ctx.lineTo(tx, fy - tickLen)
          }
          ctx.stroke()
        }
      }

      for (var si = 0; si < list.length && si < bandList.length; si++) {
        var s = list[si]
        var band = bandList[si]
        var vals = s.values || []
        var sc = ChartLib.scaleOf(s, null, null)
        var c = typeof s.color === "string" && s.color !== "" ? Qt.color(s.color) : (s.color || fg)
        var top = band.top + chart.headerHeight, h = Math.max(0, band.height - chart.headerHeight)
        var yOf = function(v) { return ChartLib.bandY(v, sc, top, h, chart.padTop, chart.padBottom) }

        // The limit line: at `limitAt` on the scale, else (a label with
        // no value) at the top of the scale. The dashes start after the
        // label at the left end.
        var limitY = ChartLib.limitY(s, sc, top, h, chart.padTop, chart.padBottom)
        if (limitY !== null) {
          var label = String(s.limit || "")
          ctx.font = Style.font.caption + "px '" + chart.fontFamily + "'"
          var gap = label !== "" ? ctx.measureText(label).width + Style.space(8) : 0
          ctx.strokeStyle = rgba(fg, 0.3)
          ctx.lineWidth = 1
          dashed(ctx, Math.min(x1, x0 + gap), x1, Math.round(limitY) + 0.5)
        }

        if (sc === null || n < 2) continue
        var xOf = function(i) { return x0 + i / (n - 1) * (x1 - x0) }
        var floor = top + h - chart.padBottom
        var lineWidth = s.fill ? 2 : 1.5
        var snap = function(y) { return Math.round(y) + 0.5 }

        // The `extra` line under the main one: same band, same scale, a
        // thinner and dimmer stroke, never filled.
        var ex = s.extra && typeof s.extra === "object" ? s.extra : null
        if (ex && ex.values && ex.values.length > 1) {
          var ec = typeof ex.color === "string" && ex.color !== "" ? Qt.color(ex.color) : (ex.color || c)
          var exVals = ChartLib.bridge(ex.values, chart.maxGap)
          var exSegs = ChartLib.segments(ex.values, chart.minRun, chart.maxGap)
          ctx.strokeStyle = rgba(ec, 0.5)
          ctx.fillStyle = rgba(ec, 0.5)
          ctx.lineWidth = 1
          ctx.lineJoin = "miter"
          for (var er = 0; er < exSegs.length; er++) {
            var es = exSegs[er]
            if (es.dots) {
              for (var ed = es.start; ed <= es.end; ed++) {
                ctx.beginPath()
                ctx.arc(xOf(ed), yOf(Number(exVals[ed])), 1, 0, Math.PI * 2)
                ctx.fill()
              }
              continue
            }
            ctx.beginPath()
            ctx.moveTo(xOf(es.start), snap(yOf(Number(exVals[es.start]))))
            for (var em = es.start + 1; em <= es.end; em++) ctx.lineTo(xOf(em), snap(yOf(Number(exVals[em]))))
            ctx.stroke()
          }
        }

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
          // Sub-pixel jitter on a flat line (1 W on a 180 W band) stroked
          // with round joins beads into dots: snap the stroke to half pixels
          // and use miter joins so a flat series draws as a clean hairline.
          ctx.lineJoin = "miter"
          ctx.beginPath()
          ctx.moveTo(xOf(seg.start), snap(yOf(Number(bridged[seg.start]))))
          for (var m = seg.start + 1; m <= seg.end; m++) ctx.lineTo(xOf(m), snap(yOf(Number(bridged[m]))))
          ctx.stroke()
        }
      }
    }
  }

  // Per band: the header row (tag left, value right, one baseline) and
  // the limit's label at the left end of its dashed line.
  Repeater {
    model: chart.list

    Item {
      id: band
      required property var modelData
      required property int index
      readonly property var geom: index < chart.bandList.length ? chart.bandList[index] : ({ top: 0, height: 0 })
      readonly property var scale: ChartLib.scaleOf(modelData, null, null)
      readonly property color tone: modelData.color ? modelData.color : chart.foreground
      readonly property real plotHeight: Math.max(0, geom.height - chart.headerHeight)
      readonly property var limitY: ChartLib.limitY(modelData, scale, chart.headerHeight, plotHeight, chart.padTop, chart.padBottom)

      y: geom.top
      width: chart.width
      height: geom.height

      Text {
        id: valueText
        anchors.right: parent.right
        anchors.rightMargin: chart.padX
        y: Style.space(1)
        textFormat: Text.PlainText
        // The hovered sample's value in the live value's slot.
        text: chart.hoverIndex >= 0 ? ChartLib.sampleText(band.modelData, chart.hoverIndex) : String(band.modelData.value || "")
        // Live values in one colour; a hot series keeps its alert tone.
        color: band.modelData.hot ? band.tone : chart.foreground
        font.family: chart.fontFamily
        font.pixelSize: Style.font.bodySmall
      }

      Text {
        id: labelText
        anchors.left: parent.left
        anchors.leftMargin: chart.padX
        anchors.right: valueText.left
        anchors.rightMargin: Style.space(8)
        anchors.baseline: valueText.baseline
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: String(band.modelData.label || "")
        color: chart.dim
        font.family: chart.fontFamily
        font.pixelSize: Style.font.caption
      }

      // The hover rule through this band's plot (the header row stays
      // clear, so the values read cleanly).
      Rectangle {
        visible: chart.hoverIndex >= 0
        x: Math.round(ChartLib.xAt(chart.hoverIndex, chart.padX, chart.plotRight, chart.sampleCount))
        y: chart.headerHeight
        width: 1
        height: Math.max(0, band.height - chart.headerHeight)
        color: Qt.rgba(chart.foreground.r, chart.foreground.g, chart.foreground.b, 0.5)
      }

      Rectangle {
        visible: limitText.text !== "" && band.limitY !== null
        anchors.left: parent.left
        anchors.leftMargin: chart.padX - Style.space(2)
        y: band.limitY === null ? 0 : Math.max(0, Math.min(band.geom.height - height, Math.round(band.limitY - height / 2)))
        width: limitText.width + Style.space(4)
        height: limitText.height
        radius: Style.cornerRadius
        color: chart.tagColor
        Text {
          id: limitText
          x: Style.space(2)
          textFormat: Text.PlainText
          text: String(band.modelData.limit || "")
          color: chart.dim2
          font.family: chart.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }

  // The time axis: the window on the left, "now" on the right.
  Item {
    visible: chart.showAxis
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.leftMargin: chart.padX
    anchors.rightMargin: chart.padX
    height: chart.axisHeight

    Text {
      id: noteText
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: chart.note
      color: chart.dim2
      font.family: chart.fontFamily
      font.pixelSize: Style.font.caption
    }
    // "−1 min" under its tick at the middle of the window; it steps aside
    // when it would touch either end's text.
    Text {
      id: midText
      readonly property var mark: ChartLib.midMark(chart.sampleCount, chart.tick)
      readonly property real centre: mark ? ChartLib.xAt(mark.index, chart.padX, chart.plotRight, chart.sampleCount) - chart.padX : 0
      x: Math.round(centre - width / 2)
      visible: mark !== null && x > noteText.width + Style.space(8) && x + width < parent.width - nowLabel.width - Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: mark ? mark.text : ""
      color: chart.dim2
      font.family: chart.fontFamily
      font.pixelSize: Style.font.caption
    }
    // "now", or how long ago the hovered sample was ("−47 s").
    Text {
      id: nowLabel
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: chart.hoverIndex >= 0 ? ChartLib.agoText(ChartLib.secondsAgo(chart.hoverIndex, chart.sampleCount, chart.tick), chart.nowText) : chart.nowText
      color: chart.hoverIndex >= 0 ? chart.foreground : chart.dim2
      font.family: chart.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // Hover only: no buttons, so nothing under the chart loses a click.
  MouseArea {
    anchors.fill: parent
    anchors.bottomMargin: chart.axisHeight
    hoverEnabled: true
    acceptedButtons: Qt.NoButton
    onPositionChanged: function(mouse) { chart.mouseIndex = ChartLib.indexAt(mouse.x, chart.padX, chart.plotRight, chart.sampleCount) }
    onExited: chart.mouseIndex = -1
  }
}
