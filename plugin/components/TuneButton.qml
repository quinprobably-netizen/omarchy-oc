import QtQuick
import qs.Commons as Commons
import "../lib/qathode"

// The panel's one button: the kit's plain-word action, Start test.
//
//   primary    (primary: true) the label in phosphor: a page's ONE main
//              action (Start test, Apply, Keep).
//   secondary  (primary: false) the label in ink: every other action
//              (Stop, Revert, Discard, Cancel).
//
// `hasCursor` marks it as the keyboard cursor (lib/focus.js): the label
// reverses and a square 1 px outline (CursorRing) sits around it, so the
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

  readonly property real labelSize: Commons.Style.font.body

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
      color: button.labelInk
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
      labelInk: action.primary ? Phos.accentText : Phos.ink
      focused: action.hasCursor
      actionEnabled: action.enabled
      // The second half of a double click is no click of its own: it would
      // answer the question the first one asked ("Delete 2?").
      onClicked: if (!doubleClick.running) { doubleClick.start(); action.clicked() }
    }
  }
  Timer { id: doubleClick; interval: Qt.styleHints.mouseDoubleClickInterval }

  LazyTip {
    shown: action.tooltipText !== "" && hover.hovered
    text: action.tooltipText
  }
}
