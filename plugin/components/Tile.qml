import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/chart.js" as ChartLib
import "../lib/tokens.js" as Tokens

// One Overview tile: caption, big value, detail line, sparkline. Click it
// to open its page (`clicked`); it tints on hover and ends its title row
// with a dim "›" so it reads as a door, not a static card.
//
// `min`/`max` pin the sparkline's scale so the line's height means
// magnitude (Sparkline falls back to the data's range without them), and
// `ceiling` prints that scale's top ("5.0 GHz") in the sparkline's corner
// so the reader knows what full height means, on a faint rule at the top.
// The sparkline is a data mark, drawn in `dataColor` (the panel's tinted
// accent); `accent` is only the cursor ring. `hasCursor` rings it as the
// page's keyboard cursor.
Rectangle {
  id: tile

  property string title: ""
  property string value: ""
  property string sub: ""
  // Appended to `sub` after " · " only while the whole line fits the tile
  // ("peak 71 °C"); the tooltip carries it either way.
  property string subExtra: ""
  // Shown while the pointer is on the tile but not reading the sparkline.
  property string tooltip: ""
  property var values: []
  property real sparkHeight: Style.space(30)
  property var min: null
  property var max: null
  property string ceiling: ""
  property bool clickable: true
  property bool hasCursor: false
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color dataColor: accent
  property string fontFamily: Style.font.family
  // Hovering the sparkline reads a past sample: a 1 px hairline at it and
  // "−32 s · 3.1 GHz" at the left end of the ceiling rule (`formatSample`
  // turns a value into its text, `tick` is seconds per sample). The big
  // value stays live, and the click still opens the page.
  property var formatSample: null
  property real tick: 1
  // The sample under the pointer while it is over the sparkline row, else
  // −1 (set by the tile's MouseArea).
  property int hoverIndex: -1
  function pointAt(mx, my) {
    var n = values ? values.length : 0
    if (n < 2 || sparkRow.width <= 0) return -1
    var p = sparkRow.mapFromItem(mouseArea, mx, my)
    if (p.y < 0 || p.y > sparkRow.height) return -1
    return ChartLib.indexAt(p.x, 0, sparkRow.width, n)
  }
  // A second, dimmer line on the sparkline's scale (the CPU's fastest
  // core): its values, same length as `values`, or [] for none. Its
  // sample is handed to `formatSample` as a second argument.
  property var extraValues: []
  readonly property string hoverCaption: hoverIndex >= 0 && values && hoverIndex < values.length
    ? ChartLib.sampleCaption(values, hoverIndex, tick, formatSample === null ? null : function(v) {
        return tile.formatSample(v, tile.extraValues && tile.hoverIndex < tile.extraValues.length ? tile.extraValues[tile.hoverIndex] : undefined)
      }) : ""
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property bool hot: clickable && mouseArea.containsMouse

  signal clicked()

  radius: Style.cornerRadius
  color: Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.fillAlpha(hot))
  scale: clickable && mouseArea.pressed ? Tokens.PRESS_SCALE : 1
  Behavior on color { ColorAnimation { duration: Style.duration(120) } }
  implicitHeight: column.implicitHeight + Style.space(16)

  CursorRing { visible: tile.hasCursor; baseRadius: tile.radius; foreground: tile.foreground; accent: tile.accent }

  Column {
    id: column
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.margins: Style.space(8)
    spacing: Style.space(2)

    Item {
      width: parent.width
      implicitHeight: titleText.implicitHeight

      Text {
        id: titleText
        anchors.left: parent.left
        anchors.right: chevron.visible ? chevron.left : parent.right
        anchors.rightMargin: chevron.visible ? Style.space(4) : 0
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: tile.title
        color: tile.dim
        font.family: tile.fontFamily
        font.pixelSize: Style.font.caption
      }
      Text {
        id: chevron
        visible: tile.clickable
        anchors.right: parent.right
        anchors.baseline: titleText.baseline
        textFormat: Text.PlainText
        text: "›"
        color: tile.hot ? tile.foreground : tile.dim
        font.family: tile.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
    Text {
      width: parent.width
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: tile.value
      color: tile.foreground
      font.family: tile.fontFamily
      font.pixelSize: Style.font.heading
      font.bold: true
    }
    TextMetrics {
      id: subFull
      font.family: tile.fontFamily
      font.pixelSize: Style.font.caption
      text: tile.subExtra === "" ? "" : tile.sub !== "" ? tile.sub + " · " + tile.subExtra : tile.subExtra
    }
    Text {
      width: parent.width
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: tile.subExtra !== "" && subFull.advanceWidth <= width ? subFull.text : tile.sub
      color: tile.dim
      font.family: tile.fontFamily
      font.pixelSize: Style.font.caption
    }
    // The ceiling sits in its own row above the plot, at the right end of
    // a faint rule marking the scale top, so data never crosses the label.
    Item {
      id: sparkRow
      width: parent.width
      height: tile.sparkHeight

      // The hovered sample, in the ceiling row's left end.
      Text {
        id: hoverText
        visible: tile.hoverCaption !== ""
        anchors.left: parent.left
        anchors.verticalCenter: ceilingText.verticalCenter
        textFormat: Text.PlainText
        text: tile.hoverCaption
        color: tile.dim
        font.family: tile.fontFamily
        font.pixelSize: Style.font.caption
      }
      // A backing like the chart's limit tags, so a line at the scale top
      // (a boosting core on the peak-core line) passes behind the label.
      Rectangle {
        visible: ceilingText.visible
        z: 1
        x: ceilingText.x - Style.space(2)
        y: ceilingText.y
        width: ceilingText.implicitWidth + Style.space(2)
        height: ceilingText.implicitHeight
        radius: Style.cornerRadius
        color: Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0.8)
      }
      Text {
        id: ceilingText
        z: 2
        visible: tile.ceiling !== ""
        anchors.right: parent.right
        anchors.top: parent.top
        textFormat: Text.PlainText
        text: tile.ceiling
        color: tile.dim
        font.family: tile.fontFamily
        font.pixelSize: Style.font.caption
      }
      Rectangle {
        visible: tile.ceiling !== ""
        anchors.left: hoverText.visible ? hoverText.right : parent.left
        anchors.leftMargin: hoverText.visible ? Style.space(4) : 0
        anchors.right: ceilingText.left
        anchors.rightMargin: Style.space(4)
        anchors.verticalCenter: ceilingText.verticalCenter
        height: 1
        color: Qt.rgba(tile.foreground.r, tile.foreground.g, tile.foreground.b, 0.1)
      }
      Sparkline {
        id: spark
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.top: tile.ceiling !== "" ? ceilingText.verticalCenter : parent.top
        values: tile.values
        min: tile.min
        max: tile.max
        color: tile.dataColor
        extra: tile.extraValues && tile.extraValues.length === (tile.values ? tile.values.length : 0) && tile.extraValues.length > 0
          ? { values: tile.extraValues, color: String(tile.dataColor) } : null
      }
      // The hairline at the hovered sample, over the plot (starting under
      // the ceiling row's text, so it never cuts a label).
      Rectangle {
        readonly property real lineTop: tile.ceiling !== "" ? ceilingText.y + ceilingText.height : spark.y
        visible: tile.hoverIndex >= 0
        x: Math.round(ChartLib.xAt(tile.hoverIndex, 0, sparkRow.width, tile.values ? tile.values.length : 0))
        y: lineTop
        width: 1
        height: Math.max(0, sparkRow.height - lineTop)
        color: Qt.rgba(tile.foreground.r, tile.foreground.g, tile.foreground.b, 0.5)
      }
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    enabled: tile.clickable
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: tile.clicked()
    onPositionChanged: function(mouse) { tile.hoverIndex = tile.pointAt(mouse.x, mouse.y) }
    onExited: tile.hoverIndex = -1
    Controls.ToolTip.visible: tile.tooltip !== "" && containsMouse && tile.hoverIndex < 0
    Controls.ToolTip.delay: 400
    Controls.ToolTip.text: tile.tooltip
  }
}
