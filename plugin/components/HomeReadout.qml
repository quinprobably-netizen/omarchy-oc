import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/chart.js" as ChartLib
import "../lib/tokens.js" as Tokens

// One of Home's four readout columns (Model.homeReadouts), unboxed, a door
// to its page:
//
//   CPU 󰅂
//   33 °C · 17 W          the figure: figures large and mono, units small
//   3361 · 2605 MHz       the detail, small and dim
//   ▁▂▁▁▃▂▁▁ - - - -      the mini trace (neutral), or a bar (Memory)
//
//   root       required: the panel (colours, type)
//   label      the column's name ("CPU", "CPU fan")
//   figure     Segments-style parts [[text, kind]]: "n" a figure (large,
//              mono, fg), "f" a word in its place (large, fg), anything
//              else a unit (small, dim; "·" and "/" fainter)
//   detail     parts for the line under it (figures dim, words fainter)
//   values     the trace's samples (a history series), [] for none
//   max        the trace's scale top; `limit` a dashed line (null: none)
//   bar        Memory's used share (0..1): a neutral bar in the trace's
//              place; null for a trace
//   tip        the tooltip (what the column leaves out)
//   hasCursor  the page's keyboard cursor is on it
//   opened()   clicked, or Enter on it (keyActivate)
Item {
  id: col

  required property var root
  property string label: ""
  property var figure: []
  property var detail: []
  property var values: []
  property real max: 100
  property var limit: null
  property var bar: null
  property string tip: ""
  property bool hasCursor: false

  signal opened()
  function keyActivate() { opened() }

  readonly property bool hot: area.containsMouse || hasCursor
  readonly property real bleed: Style.space(5)
  readonly property var figureParts: Tokens.normalize(figure)

  implicitHeight: plot.y + plot.height

  // The hover fill and the keyboard ring, a little outside the column.
  Item {
    x: -col.bleed
    y: -col.bleed
    width: parent.width + 2 * col.bleed
    height: parent.height + 2 * col.bleed
    Rectangle {
      anchors.fill: parent
      radius: Style.cornerRadius
      color: area.containsMouse ? col.root.restFill : "transparent"
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }
    CursorRing { visible: col.hasCursor; baseRadius: Style.cornerRadius; foreground: col.root.fg; accent: col.root.accent }
  }

  // The name and the door's chevron.
  Row {
    id: head
    spacing: Style.space(6)
    Text {
      id: labelText
      textFormat: Text.PlainText
      text: col.label
      color: col.hot ? col.root.fg : col.root.dim
      font.family: col.root.sansFamily
      font.pixelSize: col.root.typeSmall
    }
    Text {
      anchors.baseline: labelText.baseline
      textFormat: Text.PlainText
      text: String.fromCodePoint(0xF0142)
      color: col.hot ? col.root.fg : col.root.dim2
      font.family: col.root.fontFamily
      font.pixelSize: col.root.typeSmall
    }
  }

  // The figure: large mono figures and small units on one baseline.
  FontMetrics { id: bigM; font.family: col.root.fontFamily; font.pixelSize: col.root.typeTitle; font.weight: Font.Medium }
  FontMetrics { id: smallM; font.family: col.root.sansFamily; font.pixelSize: col.root.typeSmall }
  Row {
    id: figureRow
    y: head.y + head.height + Style.space(4)
    width: Math.min(implicitWidth, col.width)
    height: bigM.height
    clip: implicitWidth > col.width
    spacing: Style.space(3)
    Repeater {
      model: col.figureParts
      Text {
        required property var modelData
        // A figure, or a word in its place ("off"), large; units small.
        readonly property bool big: modelData.kind === "n" || modelData.kind === "f"
        y: col.figureRow_ascent - (big ? bigM.ascent : smallM.ascent)
        textFormat: Text.PlainText
        text: modelData.text
        color: big ? col.root.fg : modelData.text === "·" || modelData.text === "/" ? col.root.dim2 : col.root.dim
        font.family: modelData.kind === "n" ? col.root.fontFamily : col.root.sansFamily
        font.pixelSize: big ? col.root.typeTitle : col.root.typeSmall
        font.weight: big ? Font.Medium : Font.Normal
      }
    }
  }
  readonly property real figureRow_ascent: Math.max(bigM.ascent, smallM.ascent)

  Segments {
    id: detailLine
    y: figureRow.y + figureRow.height + Style.space(2)
    root: col.root
    size: col.root.typeSmall
    maxWidth: col.width
    parts: col.detail
    wordColor: col.root.dim2
    numberColor: col.root.dim
  }

  // The trace (or Memory's bar) over its baseline.
  Item {
    id: plot
    y: detailLine.y + smallM.height + Style.space(8)
    width: parent.width
    height: Style.space(42)

    Canvas {
      id: canvas
      visible: col.bar === null
      anchors.fill: parent
      renderTarget: Canvas.Image
      readonly property color mark: Qt.rgba(col.root.fg.r, col.root.fg.g, col.root.fg.b, 0.82)
      readonly property var inputs: [col.values, col.max, col.limit, mark, width, height, visible]
      onInputsChanged: requestPaint()
      onPaint: {
        var g = getContext("2d")
        g.reset()
        if (!visible) return
        var w = width, h = height
        var top = Math.max(1e-6, Number(col.max) || 1)
        var raw = col.values || []
        var n = raw.length
        function yOf(v) { return h - 1 - Math.max(0, Math.min(1, v / top)) * (h - 3) }
        function xOf(i) { return n <= 1 ? w : i * w / (n - 1) }
        var lim = col.limit === null || col.limit === undefined ? NaN : Number(col.limit)
        if (isFinite(lim)) {
          var ly = Math.round(yOf(lim)) + 0.5
          g.strokeStyle = col.root.dim2
          g.lineWidth = 1
          g.setLineDash([3, 3])
          g.beginPath()
          g.moveTo(0, ly)
          g.lineTo(w, ly)
          g.stroke()
          g.setLineDash([])
        }
        if (n === 0) return
        var list = ChartLib.bridge(raw, 2)
        var runs = ChartLib.segments(list, 1)
        for (var r = 0; r < runs.length; r++) {
          var a = runs[r].start, b = runs[r].end
          if (a === b) {
            g.fillStyle = mark
            g.fillRect(xOf(a) - 1, yOf(Number(list[a])) - 1, 2, 2)
            continue
          }
          g.beginPath()
          g.moveTo(xOf(a), yOf(Number(list[a])))
          for (var i = a + 1; i <= b; i++) g.lineTo(xOf(i), yOf(Number(list[i])))
          g.lineTo(xOf(b), h)
          g.lineTo(xOf(a), h)
          g.closePath()
          g.fillStyle = Qt.rgba(col.root.fg.r, col.root.fg.g, col.root.fg.b, 0.07)
          g.fill()
          g.beginPath()
          g.moveTo(xOf(a), yOf(Number(list[a])))
          for (var j = a + 1; j <= b; j++) g.lineTo(xOf(j), yOf(Number(list[j])))
          g.strokeStyle = mark
          g.lineWidth = 1.3
          g.lineJoin = "round"
          g.stroke()
        }
      }
    }
    // The baseline under a trace.
    Rectangle {
      visible: col.bar === null
      anchors.bottom: parent.bottom
      width: parent.width
      height: 1
      color: col.root.lineColor
    }
    // Memory: the used share, a neutral bar on its track.
    Rectangle {
      visible: col.bar !== null
      anchors.bottom: parent.bottom
      width: parent.width
      height: Math.max(3, Style.space(4))
      radius: height / 2
      color: col.root.lineColor
      Rectangle {
        width: parent.width * Math.max(0, Math.min(1, Number(col.bar) || 0))
        height: parent.height
        radius: parent.radius
        color: col.root.dim
      }
    }
  }

  MouseArea {
    id: area
    anchors.fill: parent
    anchors.margins: -col.bleed
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: col.opened()
  }

  ToolTip {
    visible: col.tip !== "" && area.containsMouse
    delay: 400
    y: col.height + col.bleed + Style.space(2)
    contentItem: Text {
      textFormat: Text.PlainText
      text: col.tip
      color: Commons.Color.tooltip.text
      font.family: col.root.sansFamily
      font.pixelSize: col.root.typeSmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }
}
