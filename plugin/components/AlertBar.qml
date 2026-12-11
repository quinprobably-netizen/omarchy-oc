import QtQuick
import qs.Commons as Commons
import "../lib/qathode"

// The daemon's alert (a watchdog fallback, a fault, a limit that needs a
// reboot) above every page, with Clear: a fault mark, the sentence in
// fault, and [ Clear ] under it. Nothing while there is no alert.
// Panel.qml wires clear() to root.clearAlert(); Clear joins the bars'
// keyboard ring as "clear".
Column {
  id: bar

  required property var root

  // Keyboard cursor from Panel.qml: "" or "clear".
  property string cursorOn: ""

  signal clear()

  readonly property string text: root.alert
  readonly property bool shown: text !== ""
  readonly property alias clearButton: clearAction

  visible: shown
  spacing: Commons.Style.spacing.xs

  Row {
    width: bar.width
    spacing: Commons.Style.spacing.md
    Mark { id: mark; tone: "fault" }
    Txt {
      width: parent.width - mark.width - parent.spacing
      wrapMode: Text.Wrap
      maximumLineCount: 3
      text: bar.text
      color: Phos.fault
    }
  }
  ActionButton {
    id: clearAction
    x: Commons.Style.spacing.md + mark.width
    text: bar.root.strings.t("alert.clear")
    key: ""
    focused: bar.cursorOn === "clear"
    onClicked: bar.clear()
  }
}
