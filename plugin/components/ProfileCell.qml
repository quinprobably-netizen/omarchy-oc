import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../lib/qathode"

// One built-in profile on Home's strip (Model.homeProfiles' `builtins`):
// its name, with the overclock mark on one that changes voltage or power
// limits. A click applies it; what it does is its tooltip.
//
//    Stock    ┌─────┐   Perf    Max 󱐋
//             │ Eco │
//             └─────┘
//
//   rest     the name in ink, no box; hover draws the box in track
//   active   the running profile: the name in phosphor in a phosphor box;
//            a click does nothing
//   armed    waiting for the second click of a two-click apply (it sets
//            limits that stay until reboot): a fault box, and `armedNote`
//            in place of the name
Rectangle {
  id: cell

  required property var root
  property string label: ""
  property bool risky: false
  property bool active: false
  property bool armed: false
  property string armedNote: ""
  property bool hasCursor: false
  property string tooltipText: ""

  signal clicked()

  readonly property bool hot: mouse.containsMouse && !active
  readonly property bool showArmed: armed && armedNote !== ""

  implicitHeight: Commons.Style.space(34)
  color: "transparent"
  border.width: active || armed || hot ? 1 : 0
  border.color: armed ? Phos.fault : active ? Phos.phosphor : Phos.track

  CursorRing { visible: cell.hasCursor; foreground: cell.root.fg; accent: cell.root.accent }

  Row {
    visible: !cell.showArmed
    anchors.centerIn: parent
    spacing: Commons.Style.space(4)
    Text {
      id: nameText
      width: Math.min(implicitWidth, cell.width - Commons.Style.space(8) - (mark.visible ? mark.width + Commons.Style.space(4) : 0))
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: cell.label
      color: cell.active ? Phos.phosphor : Phos.ink
      font.family: cell.root.sansFamily
      font.pixelSize: cell.root.typeBody
    }
    Text {
      id: mark
      visible: cell.risky
      anchors.verticalCenter: nameText.verticalCenter
      textFormat: Text.PlainText
      text: String.fromCodePoint(0xF140B)
      color: cell.root.accent
      font.family: cell.root.fontFamily
      font.pixelSize: cell.root.typeSmall
    }
  }

  Text {
    visible: cell.showArmed
    anchors.centerIn: parent
    width: Math.min(implicitWidth, cell.width - Commons.Style.space(8))
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: cell.armedNote
    color: cell.root.urgent
    font.family: cell.root.sansFamily
    font.pixelSize: cell.root.typeSmall
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: cell.active ? Qt.ArrowCursor : Qt.PointingHandCursor
    onClicked: cell.clicked()
    LazyTip {
      shown: cell.tooltipText !== "" && (mouse.containsMouse || cell.hasCursor)
      delay: 400
      text: cell.tooltipText
      maxWidth: Commons.Style.space(320)
    }
  }
}
