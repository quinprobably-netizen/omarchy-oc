import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens

// The fan curve tabs: a Segmented strip whose cells carry two words, the
// fan in normal text and the sensor that drives it dim ("CPU  CPU temp").
// `options` is [{value, fan, sensorText}]. Same contract as Segmented:
// bind `value`, act on `changed(value)`; `hasCursor` rings it and
// Left/Right (`keyStep`) pick the neighbouring tab.
Rectangle {
  id: seg

  property var options: []
  property string value: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  property real fontSize: Style.font.caption
  property bool hasCursor: false

  signal changed(string value)

  // The tab just clicked shows at once until `value` catches up.
  property string requested: ""
  readonly property string shownValue: requested !== "" ? requested : value
  onValueChanged: if (value === requested) requested = ""
  Timer { id: requestTimer; interval: 1500; onTriggered: seg.requested = "" }
  function request(v) {
    requested = v
    requestTimer.restart()
    changed(v)
  }

  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property int pad: Style.space(2)

  function keyStep(dx) {
    var v = Focus.optionStep(Focus.optionValues(options), shownValue, dx)
    if (v !== null) request(v)
  }

  implicitWidth: row.implicitWidth + pad * 2
  implicitHeight: row.implicitHeight + pad * 2
  radius: Style.cornerRadius
  color: Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.REST_FILL)
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  CursorRing { visible: seg.hasCursor; baseRadius: seg.radius; foreground: seg.foreground; accent: seg.accent }

  Row {
    id: row
    x: seg.pad
    y: seg.pad
    spacing: seg.pad

    Repeater {
      model: seg.options

      Rectangle {
        id: cell
        required property var modelData
        readonly property bool on: String(modelData.value) === seg.shownValue

        implicitWidth: labelRow.implicitWidth + Style.space(16)
        implicitHeight: fanText.implicitHeight + Style.space(6)
        radius: seg.radius > 0 ? Math.max(2, seg.radius - seg.pad) : 0
        color: on ? Style.selectedFillFor(seg.foreground, seg.accent)
          : mouse.containsMouse ? Qt.rgba(seg.foreground.r, seg.foreground.g, seg.foreground.b, Tokens.HOVER_FILL - Tokens.REST_FILL)
          : "transparent"

        Behavior on color { ColorAnimation { duration: Style.duration(120) } }
        scale: mouse.pressed ? Tokens.PRESS_SCALE : 1
        Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

        Row {
          id: labelRow
          anchors.centerIn: parent
          spacing: Style.space(5)

          Text {
            id: fanText
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: String(cell.modelData.fan)
            color: seg.foreground
            font.family: seg.fontFamily
            font.pixelSize: seg.fontSize
            font.bold: cell.on
          }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: String(cell.modelData.sensorText)
            color: seg.dim
            font.family: seg.fontFamily
            font.pixelSize: seg.fontSize
          }
        }

        MouseArea {
          id: mouse
          anchors.fill: parent
          enabled: seg.enabled
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (!cell.on) seg.request(String(cell.modelData.value))
        }
      }
    }
  }
}
