import QtQuick
import qs.Commons
import qs.Commons as Commons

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
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property bool hot: clickable && mouseArea.containsMouse

  signal clicked()

  radius: Style.cornerRadius
  color: Qt.rgba(foreground.r, foreground.g, foreground.b, hot ? 0.12 : 0.06) // root.hoverFill / restFill
  scale: clickable && mouseArea.pressed ? 0.97 : 1 // root.pressScale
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
    Text {
      width: parent.width
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: tile.sub
      color: tile.dim
      font.family: tile.fontFamily
      font.pixelSize: Style.font.caption
    }
    // The ceiling sits in its own row above the plot, at the right end of
    // a faint rule marking the scale top, so data never crosses the label.
    Item {
      width: parent.width
      height: tile.sparkHeight

      Text {
        id: ceilingText
        visible: tile.ceiling !== ""
        anchors.right: parent.right
        anchors.top: parent.top
        textFormat: Text.PlainText
        text: tile.ceiling
        color: tile.dim
        font.family: tile.fontFamily
        font.pixelSize: Style.font.caption - 1
      }
      Rectangle {
        visible: tile.ceiling !== ""
        anchors.left: parent.left
        anchors.right: ceilingText.left
        anchors.rightMargin: Style.space(4)
        anchors.verticalCenter: ceilingText.verticalCenter
        height: 1
        color: Qt.rgba(tile.foreground.r, tile.foreground.g, tile.foreground.b, 0.1)
      }
      Sparkline {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.top: tile.ceiling !== "" ? ceilingText.verticalCenter : parent.top
        values: tile.values
        min: tile.min
        max: tile.max
        color: tile.dataColor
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
  }
}
