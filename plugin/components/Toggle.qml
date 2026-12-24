import QtQuick
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// A compact labelled switch for a settings row ("Boost [on]"). The caller
// owns the value: bind `checked` and act on `toggled(checked)`, which
// carries the value the user asked for. Clicking the label counts too.
// `hasCursor` rings it as the page's keyboard cursor; Enter flips it
// (`keyActivate`), Right turns it on and Left off (`keyStep`).
// On is always the theme accent (DECISION LOG: never a quiet grey for
// "on"); pass the page's accent, not a toned-down colour.
Item {
  id: toggle

  property string label: ""
  property bool checked: false
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property string fontFamily: Commons.Style.font.family
  property real fontSize: Commons.Style.font.caption
  property bool hasCursor: false

  signal toggled(bool checked)

  // The state just asked for, shown at once until `checked` catches up
  // (a live edit is echoed up to ~1 s later) or 1.5 s pass.
  property var requested: null
  readonly property bool shownChecked: requested !== null ? requested : checked
  onCheckedChanged: if (checked === requested) requested = null
  Timer { id: requestTimer; interval: 1500; onTriggered: toggle.requested = null }
  function request(on) {
    requested = on
    requestTimer.restart()
    toggled(on)
  }

  readonly property color dim: Qt.darker(foreground, 1.4)

  implicitWidth: row.implicitWidth
  implicitHeight: row.implicitHeight
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  function keyActivate() { request(!shownChecked) }
  function keyStep(dx) { if ((dx > 0) !== shownChecked) request(dx > 0) }

  CursorRing { visible: toggle.hasCursor }

  Row {
    id: row
    spacing: Commons.Style.space(6)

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
      width: Commons.Style.space(30)
      height: Commons.Style.space(16)
      // Hover: the on track lightens like a primary button; the off
      // track takes the hover fill inside its outline.
      color: toggle.shownChecked ? (mouse.containsMouse ? Qt.lighter(toggle.accent, 1.12) : toggle.accent)
        : mouse.containsMouse ? Qt.rgba(toggle.foreground.r, toggle.foreground.g, toggle.foreground.b, Tokens.HOVER_FILL)
        : "transparent"
      border.width: toggle.shownChecked ? 0 : 1
      border.color: Qt.rgba(toggle.foreground.r, toggle.foreground.g, toggle.foreground.b, mouse.containsMouse ? 0.6 : 0.35)
      Behavior on color { ColorAnimation { duration: Commons.Style.duration(120) } }
      scale: mouse.pressed ? Tokens.PRESS_SCALE : 1
      Behavior on scale { NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic } }

      Rectangle {
        width: parent.height - Commons.Style.space(6)
        height: width
        anchors.verticalCenter: parent.verticalCenter
        x: toggle.shownChecked ? parent.width - width - Commons.Style.space(3) : Commons.Style.space(3)
        color: toggle.shownChecked ? Phos.ground : Qt.rgba(toggle.foreground.r, toggle.foreground.g, toggle.foreground.b, 0.55)
        Behavior on x { NumberAnimation { duration: Commons.Style.duration(140); easing.type: Easing.OutCubic } }
      }
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    enabled: toggle.enabled
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: toggle.request(!toggle.shownChecked)
    // The second half of a double click counts when the first was made here
    // too. It may have gone to a rule's ✕: the page is shorter then, and
    // this switch has come under the pointer.
    onDoubleClicked: if (requestTimer.running) toggle.request(!toggle.shownChecked)
  }
}
