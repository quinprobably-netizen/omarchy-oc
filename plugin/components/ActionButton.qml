import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// The panel's buttons: exactly two styles and one size, nothing else.
//
//   primary    (primary: true) accent fill, bold label in the background
//              colour; lighter on hover, darker while pressed. A page's ONE
//              main action (Start test, Apply, Keep): at most one per page.
//   secondary  (primary: false) the outlined button for every other action
//              (Stop, Revert, Discard, Test, Add a rule, Cancel): no fill at
//              rest, a thin foreground outline and a foreground label, the
//              hover fill under the pointer. Never accent: give it the
//              page's fg as `foreground`.
//
// One size for both, wherever the button sits (a page, a card, a bar):
// Tokens.BUTTON_HEIGHT (28 px at the default spacing) tall, the label in
// the sans at the panel's small size (13 px; Tokens.typeSizes), 12 px
// either side. A glyph before the label (`iconText`) is drawn in the
// shell's font, which carries the icon glyphs.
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
  // An optional glyph before the label ("󰑓"), turning while `iconSpinning`
  // (a calibration in progress).
  property string iconText: ""
  property bool iconSpinning: false

  // The one size, for call sites that lay out around it (read only).
  readonly property real labelSize: Tokens.typeSizes(Style.font.body).small
  readonly property real buttonHeight: Style.space(Tokens.BUTTON_HEIGHT)
  readonly property real pad: Style.space(Tokens.BUTTON_PAD)

  // Accepted and ignored, so older call sites still compile: the size,
  // padding and face are fixed above (labels are words: always the sans).
  // `horizontalPadding` reads back the one padding.
  property bool compact: false
  property real fontSize: labelSize
  property string fontFamily: Tokens.SANS_FAMILY
  property real horizontalPadding: pad
  property real verticalPadding: 0

  signal clicked()

  readonly property bool hot: actionArea.containsMouse

  implicitWidth: Math.ceil(content.implicitWidth) + pad * 2
  implicitHeight: buttonHeight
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
    spacing: Style.space(Tokens.BUTTON_GAP)

    Text {
      id: actionIcon
      visible: action.iconText !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: action.iconText
      color: actionLabel.color
      font.family: Style.font.family
      font.pixelSize: action.labelSize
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
      font.family: Tokens.SANS_FAMILY
      font.pixelSize: action.labelSize
      font.weight: action.primary ? Font.DemiBold : Font.Normal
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
      font.family: Tokens.SANS_FAMILY
      font.pixelSize: action.labelSize
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }
}
