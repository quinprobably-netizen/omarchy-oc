import QtQuick
import QtQuick.Controls
import qs.Commons as Commons

// The shell's Ui/PanelToolTip.qml, offscreen: its colours, font and
// padding (square corners, a 1 px border), no BorderSurface.
ToolTip {
  id: root
  property color panelForeground: Commons.Color.tooltip.text
  property color panelBackground: Commons.Color.tooltip.background
  property color panelBorder: Commons.Color.tooltip.border
  property string fontFamily: Commons.Style.font.family
  property real fontSize: Commons.Style.font.bodySmall
  delay: 400
  padding: 0
  background: Rectangle { color: root.panelBackground; border.width: 1; border.color: root.panelBorder }
  contentItem: Text {
    textFormat: Text.PlainText
    text: root.text
    color: root.panelForeground
    font.family: root.fontFamily
    font.pixelSize: root.fontSize
    wrapMode: Text.WordWrap
    leftPadding: 9; rightPadding: 9; topPadding: 5; bottomPadding: 5
  }
}
