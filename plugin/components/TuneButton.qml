import QtQuick
import qs.Commons as Commons
import qs.Ui as Ui
import "../lib/qathode"

// The panel's one button: the kit's plain-word action, [ Start test ].
//
//   primary    (primary: true) the label in phosphor: a page's ONE main
//              action (Start test, Apply, Keep).
//   secondary  (primary: false) the label in ink: every other action
//              (Stop, Revert, Discard, Cancel).
//
// `hasCursor` marks it as the keyboard cursor (lib/focus.js): the label
// glows and a square 1 px outline (CursorRing) sits around it, so the
// width never changes as the cursor moves; Enter then sends `clicked`.
// `key` shows the key that fires it beside the label, as the kit does.
// A glyph before the label (`iconText`, "󰑓") turns while `iconSpinning`.
Item {
  id: action

  property string text: ""
  property bool primary: true
  property bool hasCursor: false
  property string tooltipText: ""
  property string key: ""
  property string iconText: ""
  property bool iconSpinning: false

  // Accepted and ignored, so older call sites still compile: the colours
  // are Phos roles and the size is the kit's.
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property color background: Phos.ground
  property bool compact: false
  property real fontSize: Commons.Style.font.body
  property string fontFamily: Commons.Style.font.family
  property real horizontalPadding: 0
  property real verticalPadding: 0

  readonly property real labelSize: Commons.Style.font.body
  readonly property real buttonHeight: implicitHeight
  readonly property bool hot: hover.hovered

  signal clicked()

  implicitWidth: row.implicitWidth
  implicitHeight: row.implicitHeight

  HoverHandler { id: hover }

  CursorRing { visible: action.hasCursor }

  Row {
    id: row
    spacing: Commons.Style.spacing.xs

    Text {
      id: icon
      visible: action.iconText !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: action.iconText
      color: button.labelItem.color
      font.family: Commons.Style.font.family
      font.pixelSize: action.labelSize
      RotationAnimation on rotation {
        from: 0
        to: 360
        duration: Commons.Style.duration(900)
        loops: Animation.Infinite
        running: action.iconSpinning && action.visible && !Commons.Style.reduceMotion
        onRunningChanged: if (!running) icon.rotation = 0
      }
    }

    ActionButton {
      id: button
      text: action.text
      key: action.key
      focused: action.hasCursor
      actionEnabled: action.enabled
      onClicked: action.clicked()
    }
  }

  Binding {
    target: button.labelItem
    property: "color"
    value: action.primary ? Phos.phosphor : Phos.ink
  }

  LazyTip {
    shown: action.tooltipText !== "" && hover.hovered
    text: action.tooltipText
  }
}
