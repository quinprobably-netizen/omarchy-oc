import QtQuick
import qs.Ui as Ui
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One built-in profile on Home's strip (Model.homeProfiles' `builtins`):
// its name, with the overclock mark on one that changes voltage or power
// limits. A click applies it; what it does is its tooltip.
//
//   ┌──────────┐
//   │  Max 󱐋   │
//   └──────────┘
//
//   active   the running profile: accent fill and outline; a click does
//            nothing
//   armed    waiting for the second click of a two-click apply (it sets
//            limits that stay until reboot): an urgent outline, and
//            `armedNote` in place of the name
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

  implicitHeight: Style.space(34)
  radius: Style.cornerRadius * 0.7
  color: active ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.13)
    : hot ? root.hoverFill : root.restFill
  border.width: active || armed ? 1 : 0
  border.color: armed ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.85)
    : Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.55)
  scale: mouse.pressed && !active ? root.pressScale : 1
  Behavior on color { ColorAnimation { duration: Style.duration(120) } }

  CursorRing { visible: cell.hasCursor; baseRadius: cell.radius; foreground: cell.root.fg; accent: cell.root.accent }

  Row {
    visible: !cell.showArmed
    anchors.centerIn: parent
    spacing: Style.space(4)
    Text {
      id: nameText
      width: Math.min(implicitWidth, cell.width - Style.space(8) - (mark.visible ? mark.width + Style.space(4) : 0))
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: cell.label
      color: cell.root.fg
      font.family: cell.root.sansFamily
      font.pixelSize: cell.root.typeBody
      font.weight: Font.DemiBold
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
    width: Math.min(implicitWidth, cell.width - Style.space(8))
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
    Ui.PanelToolTip {
      visible: cell.tooltipText !== "" && (mouse.containsMouse || cell.hasCursor)
      delay: 400
      text: cell.tooltipText
      width: Math.min(implicitWidth, Style.space(320))
    }
  }
}
