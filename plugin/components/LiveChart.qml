import QtQuick
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/chart.js" as ChartLib

// The CPU and GPU pages' live chart: a LiveStrip per reading over one time
// axis, and under them the window they cover and a few figures more. Hover
// or ←/→ reads a past sample off every strip at once; Enter, or → past the
// newest, goes back to now.
//
//   host         required: the page (root, st, focused, noteSize)
//   strips       the readings (Model.cpuStrips, lib/gpu.js strips)
//   stripHeight  each one's height
//   tempTip      which sensor the temperature is, a tooltip on its name
//   extra        the figures at the right under the plots (Segments parts),
//                `extraTip` a tooltip on them
Item {
  id: chart

  required property var host
  property var strips: []
  property real stripHeight: Commons.Style.space(34)
  property string tempTip: ""
  property var extra: []
  property string extraTip: ""

  readonly property var root: host.root
  readonly property var history: host.st ? host.st.history : null
  readonly property int count: history && history.t ? history.t.length : 0
  // The sample being read, −1 for now.
  property int cursor: -1
  readonly property string ageText: cursor >= 0
    ? ChartLib.agoText(ChartLib.secondsAgo(cursor, count, ChartLib.historyTick(history)), "") : ""
  // Every strip's readout as wide as the widest one's: the plots share one
  // width and one time axis.
  readonly property real readoutWidth: {
    void repeater.count
    var w = 0
    for (var i = 0; i < repeater.count; i++) {
      var s = repeater.itemAt(i)
      if (s) w = Math.max(w, s.readoutNeed)
    }
    return Math.max(Commons.Style.space(120), Math.ceil(w) + Commons.Style.space(12))
  }

  function keyStep(dx) {
    if (count < 2) return
    var i = cursor < 0 ? count - 1 : cursor
    i = Math.max(0, Math.min(count - 1, i + dx * 5))
    cursor = i >= count - 1 && dx > 0 ? -1 : i
  }
  function keyActivate() { cursor = -1 }

  implicitHeight: column.implicitHeight

  CursorRing { visible: chart.host.focused === chart; foreground: chart.root.fg; accent: chart.root.accent }
  Column {
    id: column
    width: parent.width
    // A count: the strip under the pointer, and its tooltip, outlive the
    // status.
    Repeater {
      id: repeater
      model: chart.strips.length
      LiveStrip {
        required property int index
        readonly property var modelData: chart.strips[index]
        width: column.width
        height: chart.stripHeight
        root: chart.root
        label: modelData.label
        tip: modelData.key === "temp" ? chart.tempTip : ""
        values: modelData.values
        values2: modelData.values2
        line2: modelData.line2 !== false
        dash2: !!modelData.dash2
        names: modelData.names || []
        unitEach: !!modelData.unitEach
        suffix: modelData.suffix || ""
        max: modelData.max
        limitAt: modelData.limitAt
        now: modelData.now
        lim: modelData.lim
        hot: modelData.hot
        unit: modelData.unit
        readoutWidth: chart.readoutWidth
        cursorIndex: chart.cursor
        ageText: chart.ageText
        onHovered: function(i) { chart.cursor = i >= chart.count - 1 ? -1 : i }
      }
    }
    // (The readouts name each line: no swatch legend.)
    Item {
      width: parent.width
      implicitHeight: Commons.Style.space(16)
      Text {
        readonly property string span: Model.historySpan(chart.host.st)
        x: Commons.Style.space(56)
        anchors.verticalCenter: parent.verticalCenter
        visible: text !== ""
        textFormat: Text.PlainText
        text: span !== "" ? chart.root.strings.t("cpu.chart.window").arg(span) : ""
        color: chart.root.dim2
        font.family: chart.root.sansFamily
        font.pixelSize: chart.host.noteSize
      }
      Segments {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        root: chart.root
        size: chart.host.noteSize
        parts: chart.extra
        wordColor: chart.root.dim2
        HoverHandler { id: extraHover }
        LazyTip {
          shown: extraHover.hovered && chart.extraTip !== ""
          delay: 400
          text: chart.extraTip
          maxWidth: Commons.Style.space(320)
        }
      }
    }
  }
}
