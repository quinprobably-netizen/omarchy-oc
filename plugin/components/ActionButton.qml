import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// The panel's buttons: exactly two styles, nothing else.
//
//   primary    (primary: true) accent fill, bold label in the background
//              colour; lighter on hover, darker while pressed. A page's ONE
//              main action (Start test, Apply, Keep): at most one per page.
//   neutral    (primary: false) the outlined button for every other action
//              (Stop, Revert, Discard, Set, Add a rule, Cancel): no fill at
//              rest, a thin foreground outline and a foreground label, the
//              hover fill under the pointer. Never accent: give it the
//              page's fg as `foreground`.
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
  // One size rule: a standalone page button (Add a rule, Calibrate fans,
  // Start test) is bodySmall with 6 px vertical padding; a button inside
  // a card or bar (Keep, Revert, Apply, Discard, Clear, Copy, the pinned
  // strips) sets `compact`: caption size, 3 px.
  property bool compact: false
  property real fontSize: compact ? Style.font.caption : Style.font.bodySmall
  property real horizontalPadding: compact ? Style.space(10) : Style.space(12)
  property real verticalPadding: compact ? Style.space(3) : Style.space(6)
  // An optional glyph before the label ("󰑓"), turning while `iconSpinning`
  // (a calibration in progress).
  property string iconText: ""
  property bool iconSpinning: false

  signal clicked()

  readonly property bool hot: actionArea.containsMouse

  implicitWidth: content.implicitWidth + horizontalPadding * 2
  implicitHeight: content.implicitHeight + verticalPadding * 2
  radius: Style.cornerRadius
  color: !primary ? (hot ? Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.HOVER_FILL) : Qt.rgba(foreground.r, foreground.g, foreground.b, 0))
    : actionArea.pressed ? Qt.darker(accent, 1.2)
    : hot ? Qt.lighter(accent, 1.12)
    : accent
  border.width: primary ? 0 : 1
  border.color: Qt.rgba(foreground.r, foreground.g, foreground.b, hot ? 0.6 : 0.4)
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY
  Behavior on color { ColorAnimation { duration: Style.duration(120) } }
  scale: actionArea.pressed ? Tokens.PRESS_SCALE : 1
  Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

  CursorRing { visible: action.hasCursor; baseRadius: action.radius; foreground: action.foreground; accent: action.accent }

  Row {
    id: content
    anchors.centerIn: parent
    spacing: Style.space(5)

    Text {
      id: actionIcon
      visible: action.iconText !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: action.iconText
      color: actionLabel.color
      font.family: action.fontFamily
      font.pixelSize: action.fontSize
      transformOrigin: Item.Center
      RotationAnimation on rotation {
        from: 0
        to: 360
        duration: Style.duration(900)
        loops: Animation.Infinite
        running: action.iconSpinning && !Style.reduceMotion
        onRunningChanged: if (!running) actionIcon.rotation = 0
      }
    }
    Text {
      id: actionLabel
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: action.text
      color: action.primary ? action.background : action.foreground
      font.family: action.fontFamily
      font.pixelSize: action.fontSize
      font.bold: action.primary
    }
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
