import QtQuick
import qs.Ui as Ui
import QtQuick.Controls as Controls
import qs.Commons

// A section's line on the CPU and GPU pages, over its always-open
// controls: the name (sans, body size, DemiBold, fg) on the left, what an
// edit in it does on the right, only where that is an exception ("needs
// Apply · holds until reboot", small, faint; accent while `hintHot`: a
// change in it waits for Apply; "" on a live section: nothing said), and
// optional items right after the name (a disclosure, the default
// children). `info` is the section's help, a tooltip on the name.
// `hairline` draws the line between sections above it.
Item {
  id: sec

  required property var root
  property string title: ""
  property string hint: ""
  property var hintParts: []
  property bool hintHot: false
  property string info: ""
  property bool hairline: true
  default property alias extra: extraRow.data

  width: parent ? parent.width : 0
  readonly property real lineGap: hairline ? Style.space(11) : 0
  implicitHeight: lineGap + Style.space(22)

  Rectangle {
    visible: sec.hairline
    y: Math.floor(sec.lineGap / 2)
    width: parent.width
    height: 1
    color: sec.root.lineColor
  }

  Item {
    y: sec.lineGap
    width: parent.width
    height: Style.space(22)

    Text {
      id: secTitle
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: sec.title
      color: sec.root.fg
      font.family: sec.root.sansFamily
      font.pixelSize: sec.root.typeBody
      font.weight: Font.DemiBold
      HoverHandler { id: secHover; enabled: sec.info !== "" }
      Ui.PanelToolTip {
        visible: secHover.hovered && sec.info !== ""
        delay: 500
        text: sec.info
        width: Math.min(implicitWidth, Style.space(320))
      }
    }
    Row {
      id: extraRow
      anchors.left: secTitle.right
      anchors.leftMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
    }
    Text {
      visible: sec.hintParts.length === 0
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: sec.hint
      color: sec.hintHot ? sec.root.accent : sec.root.dim2
      font.family: sec.root.sansFamily
      font.pixelSize: Math.max(Style.font.caption, sec.root.typeSmall - 1)
    }
    Segments {
      visible: sec.hintParts.length > 0
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      root: sec.root
      size: Math.max(Style.font.caption, sec.root.typeSmall - 1)
      parts: sec.hintParts
      wordColor: sec.root.dim2
      numberColor: sec.root.dim
    }
  }
}
