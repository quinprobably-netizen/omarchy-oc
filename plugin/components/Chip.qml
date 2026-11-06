import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// A profile pill. `on` is the active profile; `warn` marks a profile that
// is unproven: risky and never kept through its Keep/Revert window, or one
// that crashed at boot. It is drawn as a small ring after the name (not as
// error colour: unproven is not broken).
//
// Built-ins carry an icon and a filled pill; a user profile (`user`) has
// no icon and an outlined pill, so the two kinds never look alike. The
// padding is compact so all chips fit one row at the panel's width.
// `armed` is a chip waiting for its second click: it keeps its kind's
// fill and its label (so the row never reflows) and gets an urgent
// outline, never the active chip's accent, which stays for state; the
// page's section hint says what the second click does. `hasCursor` rings
// it as the page's keyboard cursor.
Rectangle {
  id: chip

  property string icon: ""
  property string text: ""
  property bool on: false
  property bool warn: false
  property bool user: false
  property bool armed: false
  property string tooltipText: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property string fontFamily: Style.font.family
  property bool hasCursor: false

  signal clicked()

  readonly property bool hot: mouseArea.containsMouse
  readonly property color warnColor: urgent

  implicitWidth: label.implicitWidth + Style.space(12) + (warn ? warnDot.width + Style.space(4) : 0)
  implicitHeight: label.implicitHeight + Style.space(6)
  radius: Style.cornerRadius > 0 ? height / 2 : 0
  color: on ? accent
    : user ? (hot ? Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.HOVER_FILL) : "transparent")
    : hot ? Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.HOVER_FILL)
    : Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.REST_FILL)
  border.width: (user || armed) && !on ? 1 : 0
  border.color: armed ? Qt.rgba(urgent.r, urgent.g, urgent.b, 0.8)
    : Qt.rgba(foreground.r, foreground.g, foreground.b, hot ? 0.45 : 0.3)

  Behavior on color { ColorAnimation { duration: Style.duration(120) } }
  scale: mouseArea.pressed ? Tokens.PRESS_SCALE : 1
  Behavior on scale {
    NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
  }

  CursorRing { visible: chip.hasCursor; baseRadius: chip.radius; foreground: chip.foreground; accent: chip.accent }

  Text {
    id: label
    anchors.verticalCenter: parent.verticalCenter
    x: Style.space(6)
    textFormat: Text.PlainText
    text: (chip.icon !== "" ? chip.icon + " " : "") + chip.text
    color: chip.on ? Commons.Color.background : chip.armed ? chip.urgent : chip.foreground
    font.family: chip.fontFamily
    font.pixelSize: Style.font.bodySmall
    font.bold: chip.on
  }

  Rectangle {
    id: warnDot
    visible: chip.warn
    width: Style.space(8)
    height: width
    radius: width / 2
    anchors.verticalCenter: parent.verticalCenter
    anchors.left: label.right
    anchors.leftMargin: Style.space(4)
    // Risky and never kept: a ring in the urgent colour (a mark, not a fill).
    color: "transparent"
    border.width: Math.max(1, Style.space(1.5))
    border.color: chip.on ? Commons.Color.background : chip.warnColor
  }

  ToolTip {
    visible: chip.tooltipText !== "" && mouseArea.containsMouse
    text: chip.tooltipText
    delay: 400
    contentItem: Text {
      textFormat: Text.PlainText
      text: chip.tooltipText
      color: Commons.Color.tooltip.text
      font.family: chip.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    // The active chip does nothing on a click (the page ignores it), so
    // it does not offer one.
    cursorShape: chip.on ? Qt.ArrowCursor : Qt.PointingHandCursor
    onClicked: chip.clicked()
  }
}
