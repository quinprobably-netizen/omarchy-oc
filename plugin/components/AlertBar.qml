import QtQuick
import qs.Commons
import qs.Commons as Commons

// The daemon's alert (a watchdog fallback, a fault, a limit that needs a
// reboot) with Clear, above every page: the anatomy of the pending and
// stage bars in the urgent tint. Collapses to nothing while there is no
// alert. Panel.qml wires clear() to root.clearAlert(); Clear joins the top
// bars' keyboard ring as "clear".
Item {
  id: bar

  required property var root

  // Keyboard cursor from Panel.qml: "" or "clear".
  property string cursorOn: ""

  signal clear()

  readonly property string text: root.alert
  readonly property bool shown: text !== ""
  readonly property color fg: root.fg
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily

  implicitHeight: shown ? card.implicitHeight : 0
  visible: shown || card.opacity > 0
  clip: true

  Behavior on implicitHeight { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

  Rectangle {
    id: card
    width: parent.width
    implicitHeight: row.implicitHeight + Style.space(14)
    radius: Style.cornerRadius
    color: Qt.rgba(bar.urgent.r, bar.urgent.g, bar.urgent.b, 0.14)
    border.width: 1
    border.color: Qt.rgba(bar.urgent.r, bar.urgent.g, bar.urgent.b, 0.5)
    opacity: bar.shown ? 1 : 0
    scale: bar.shown ? 1 : 0.97
    transformOrigin: Item.Top

    Behavior on opacity { NumberAnimation { duration: Style.duration(bar.shown ? 180 : 120); easing.type: Easing.OutCubic } }
    Behavior on scale {
      NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }

    Row {
      id: row
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.margins: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)

      Text {
        width: parent.width - clearButton.width - parent.spacing
        anchors.verticalCenter: parent.verticalCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: bar.text
        color: bar.urgent
        font.family: bar.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      ActionButton {
        id: clearButton
        anchors.verticalCenter: parent.verticalCenter
        primary: false
        hasCursor: bar.cursorOn === "clear"
        text: bar.root.strings.t("alert.clear")
        foreground: bar.fg
        accent: bar.root.accent
        fontFamily: bar.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(3)
        onClicked: bar.clear()
      }
    }
  }
}
