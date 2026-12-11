import QtQuick
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/qathode"

// The Keep/Revert window, read from root.status.pending, above every page
// (the spec wants the countdown in the panel and on the bar):
//
//   ▲ Keep "Fast"? Reverts in 14 s · Enter keeps
//     [ Keep ]  enter   [ Revert ]                ▮▮▮▮▯▯
//
// A window with nothing to revert (`confirming`: status.pending.kind
// "confirm") says what stays and when it confirms, and offers Keep alone:
//
//   ▲ STAPM stays until reboot · confirms in 9 s
//     [ Keep ]  enter                              ▮▮▯▯▯▯
//
// The strip at the right is the time left (Model.pendingFraction), still:
// it steps down with each status. Nothing while nothing is pending.
// Panel.qml wires keep() and revert(); both join the bars' keyboard ring.
Column {
  id: bar

  required property var root

  // Keyboard cursor from Panel.qml: "" or one of the button keys.
  property string cursorOn: ""

  signal keep()
  signal revert()

  readonly property var info: Model.pendingInfo(root.status)
  readonly property bool shown: info !== null
  readonly property var fraction: Model.pendingFraction(root.status)
  readonly property bool confirming: !!(info && info.confirm)
  readonly property string sentence: Model.pendingLine(info, false, root.strings.t)
  readonly property alias keepButton: keepAction
  readonly property alias revertButton: revertAction

  visible: shown
  spacing: Commons.Style.spacing.xs

  Row {
    width: bar.width
    spacing: Commons.Style.spacing.md
    Mark { id: mark; tone: "warn" }
    Txt {
      objectName: "ocPendingText"
      width: parent.width - mark.width - parent.spacing
      wrapMode: Text.Wrap
      maximumLineCount: 3
      text: bar.sentence
      color: Phos.warn
    }
  }

  Item {
    width: bar.width
    height: buttons.implicitHeight

    Row {
      id: buttons
      x: Commons.Style.spacing.md + mark.width
      spacing: Commons.Style.spacing.xl
      ActionButton {
        id: keepAction
        objectName: "ocKeep"
        text: bar.root.strings.t("pending.keep")
        focused: bar.cursorOn === "keep"
        onClicked: bar.keep()
      }
      ActionButton {
        id: revertAction
        objectName: "ocRevert"
        visible: !bar.confirming
        text: bar.root.strings.t("pending.revert")
        key: ""
        focused: bar.cursorOn === "revert"
        onClicked: bar.revert()
      }
    }
    SegmentStrip {
      visible: bar.fraction !== null
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Commons.Style.space(40)
      segments: 6
      value: bar.fraction === null ? 0 : bar.fraction
      state: "warn"
      live: false
    }
  }
}
