import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// The panel's one button style.
//
//   primary    accent fill, bold label in the background colour; lighter on
//              hover, darker while pressed. One per decision: Keep, Apply,
//              Start test.
//   secondary  (primary: false) a bordered button on the rest fill, the
//              hover fill under the pointer: Revert, Discard, Clear, Stop.
//
// Both shrink to the press scale while pressed. `hasCursor` rings it as
// the keyboard cursor (a page's or the top bars'); Enter then sends
// `clicked` (lib/focus.js).
Rectangle {
  id: action

  property string text: ""
  property bool primary: true
  property bool hasCursor: false
  property string tooltipText: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color background: Commons.Color.background
  property string fontFamily: Style.font.family
  property real fontSize: Style.font.bodySmall
  property real horizontalPadding: Style.space(12)
  property real verticalPadding: Style.space(6)

  signal clicked()

  readonly property bool hot: actionArea.containsMouse

  implicitWidth: actionLabel.implicitWidth + horizontalPadding * 2
  implicitHeight: actionLabel.implicitHeight + verticalPadding * 2
  radius: Style.cornerRadius
  color: !primary ? Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.fillAlpha(hot))
    : actionArea.pressed ? Qt.darker(accent, 1.2)
    : hot ? Qt.lighter(accent, 1.12)
    : accent
  border.width: primary ? 0 : 1
  border.color: Qt.rgba(foreground.r, foreground.g, foreground.b, hot ? 0.5 : 0.35)
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY
  Behavior on color { ColorAnimation { duration: Style.duration(120) } }
  scale: actionArea.pressed ? Tokens.PRESS_SCALE : 1
  Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

  CursorRing { visible: action.hasCursor; baseRadius: action.radius; foreground: action.foreground; accent: action.accent }

  Text {
    id: actionLabel
    anchors.centerIn: parent
    textFormat: Text.PlainText
    text: action.text
    color: action.primary ? action.background : action.foreground
    font.family: action.fontFamily
    font.pixelSize: action.fontSize
    font.bold: action.primary
  }

  MouseArea {
    id: actionArea
    anchors.fill: parent
    enabled: action.enabled
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: action.clicked()
  }

  ToolTip {
    visible: action.tooltipText !== "" && actionArea.containsMouse
    delay: 400
    contentItem: Text {
      textFormat: Text.PlainText
      text: action.tooltipText
      color: Commons.Color.tooltip.text
      font.family: action.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }
}
