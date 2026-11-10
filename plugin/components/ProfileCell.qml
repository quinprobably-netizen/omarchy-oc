import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One built-in profile on Home's strip (Model.homeProfiles' `builtins`):
// its name over a word or two on what it does. A click applies it.
//
//   ┌──────────┐
//   │  Max 󱐋   │   the overclock mark on one that changes voltage or
//   │up to 120 W│   power limits
//   └──────────┘
//
//   active   the running profile: accent fill and outline; a click does
//            nothing
//   armed    waiting for the second click of a two-click apply (it sets
//            limits that stay until reboot): an urgent outline, and
//            `armedNote` in place of the sub line
Rectangle {
  id: cell

  required property var root
  property string label: ""
  property string sub: ""
  property bool risky: false
  property bool active: false
  property bool armed: false
  property string armedNote: ""
  property bool hasCursor: false
  property string tooltipText: ""

  signal clicked()

  readonly property int typeCaption: Style.font.caption
  readonly property bool hot: mouse.containsMouse && !active

  implicitHeight: Style.space(46)
  radius: Style.cornerRadius * 0.7
  color: active ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.13)
    : hot ? root.hoverFill : root.restFill
  border.width: active || armed ? 1 : 0
  border.color: armed ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.85)
    : Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.55)
  scale: mouse.pressed && !active ? root.pressScale : 1
  Behavior on color { ColorAnimation { duration: Style.duration(120) } }

  CursorRing { visible: cell.hasCursor; baseRadius: cell.radius; foreground: cell.root.fg; accent: cell.root.accent }

  Column {
    anchors.centerIn: parent
    width: parent.width - Style.space(8)
    spacing: Style.space(2)
    Row {
      anchors.horizontalCenter: parent.horizontalCenter
      spacing: Style.space(4)
      Text {
        id: nameText
        textFormat: Text.PlainText
        text: cell.label
        color: cell.root.fg
        font.family: cell.root.sansFamily
        font.pixelSize: cell.root.typeBody
        font.weight: Font.DemiBold
      }
      Text {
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
      width: parent.width
      horizontalAlignment: Text.AlignHCenter
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: cell.armed && cell.armedNote !== "" ? cell.armedNote : cell.sub
      color: cell.armed ? cell.root.urgent : cell.active ? cell.root.fg : cell.root.dim
      font.family: cell.root.sansFamily
      font.pixelSize: cell.typeCaption
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: cell.active ? Qt.ArrowCursor : Qt.PointingHandCursor
    onClicked: cell.clicked()
    ToolTip.visible: cell.tooltipText !== "" && (containsMouse || cell.hasCursor)
    ToolTip.delay: 400
    ToolTip.text: cell.tooltipText
  }
}
