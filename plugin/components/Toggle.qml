import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A compact labelled switch for a settings row ("Boost [on]"). The caller
// owns the value: bind `checked` and act on `toggled(checked)`, which
// carries the value the user asked for. Clicking the label counts too.
// `hasCursor` rings it as the page's keyboard cursor; Enter flips it
// (`keyActivate`), Right turns it on and Left off (`keyStep`).
Item {
  id: toggle

  property string label: ""
  property bool checked: false
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  property real fontSize: Style.font.caption
  property bool hasCursor: false

  signal toggled(bool checked)

  readonly property color dim: Qt.darker(foreground, 1.4)

  implicitWidth: row.implicitWidth
  implicitHeight: row.implicitHeight
  opacity: enabled ? 1 : 0.45

  function keyActivate() { toggled(!checked) }
  function keyStep(dx) { if ((dx > 0) !== checked) toggled(dx > 0) }

  CursorRing { visible: toggle.hasCursor; foreground: toggle.foreground; accent: toggle.accent }

  Row {
    id: row
    spacing: Style.space(6)

    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: toggle.label
      color: mouse.containsMouse ? toggle.foreground : toggle.dim
      font.family: toggle.fontFamily
      font.pixelSize: toggle.fontSize
      visible: toggle.label !== ""
    }

    // On: accent-filled track, knob right. Off: outlined dim track, knob
    // left. Readable at a glance without the label.
    Rectangle {
      id: track
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(30)
      height: Style.space(16)
      radius: Style.cornerRadius > 0 ? height / 2 : 0
      color: toggle.checked ? toggle.accent : "transparent"
      border.width: toggle.checked ? 0 : 1
      border.color: Qt.rgba(toggle.foreground.r, toggle.foreground.g, toggle.foreground.b, mouse.containsMouse ? 0.6 : 0.35)
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }

      Rectangle {
        width: parent.height - Style.space(6)
        height: width
        radius: Style.cornerRadius > 0 ? width / 2 : 0
        anchors.verticalCenter: parent.verticalCenter
        x: toggle.checked ? parent.width - width - Style.space(3) : Style.space(3)
        color: toggle.checked ? Commons.Color.background : Qt.rgba(toggle.foreground.r, toggle.foreground.g, toggle.foreground.b, 0.55)
        Behavior on x { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
      }
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    enabled: toggle.enabled
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: toggle.toggled(!toggle.checked)
  }
}
