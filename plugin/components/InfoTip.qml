import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// The one place help prose lives: a small dim "?" that shows `text` on
// hover. Pages put explanations here instead of on screen, so what is on
// screen is data and controls. Renders nothing when `text` is empty.
Item {
  id: tip

  required property var root
  property string text: ""

  visible: text !== ""
  implicitWidth: visible ? glyph.implicitWidth + Style.space(4) : 0
  implicitHeight: glyph.implicitHeight

  Text {
    id: glyph
    anchors.centerIn: parent
    textFormat: Text.PlainText
    text: "?"
    color: area.containsMouse ? tip.root.fg : tip.root.dim2
    font.family: tip.root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
  }

  MouseArea {
    id: area
    anchors.fill: parent
    anchors.margins: -Style.space(4)
    hoverEnabled: true
    acceptedButtons: Qt.NoButton
  }

  ToolTip {
    visible: tip.visible && area.containsMouse
    delay: 250
    contentItem: Text {
      textFormat: Text.PlainText
      text: tip.text
      wrapMode: Text.WordWrap
      width: Math.min(implicitWidth, Style.space(300))
      color: Commons.Color.tooltip.text
      font.family: tip.root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }
}
