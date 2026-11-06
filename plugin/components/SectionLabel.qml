import QtQuick
import qs.Commons
import qs.Commons as Commons

// A section heading: a short bold noun on the left and, when there is one,
// a plain dim hint on the right ("Power limits ............ set with Apply").
// The gap above is larger than a row gap so groups read as groups.
// The pre-A+B heading over an always-open group; a page moved to the A+B
// design uses Section.qml (a collapsible summary line) instead.
Item {
  id: sec

  required property var root
  property string text: ""
  property string hint: ""
  // Help prose for the section, shown on hover of a "?" after the label
  // (InfoTip), never on screen.
  property string info: ""
  property color hintColor: root.dim
  // An optional legend after the hint: a small ring in `legendColor` and
  // its text ("○ risky, never kept"), so the key matches the mark it explains.
  property string legend: ""
  property color legendColor: root.urgent

  implicitHeight: Math.max(label.implicitHeight, hintText.implicitHeight) + Style.space(12)

  Text {
    id: label
    anchors.left: parent.left
    anchors.bottom: parent.bottom
    textFormat: Text.PlainText
    text: sec.text
    color: sec.root.fg
    font.family: sec.root.fontFamily
    font.pixelSize: Style.font.bodySmall
    font.bold: true
  }

  InfoTip {
    id: infoTip
    root: sec.root
    text: sec.info
    anchors.left: label.right
    anchors.leftMargin: Style.space(4)
    anchors.verticalCenter: label.verticalCenter
  }

  Text {
    id: hintText
    anchors.left: infoTip.right
    anchors.leftMargin: Style.space(10)
    anchors.right: legendRow.visible ? legendRow.left : parent.right
    anchors.rightMargin: legendRow.visible ? Style.space(6) : 0
    anchors.baseline: label.baseline
    horizontalAlignment: Text.AlignRight
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: sec.hint
    color: sec.hintColor
    font.family: sec.root.fontFamily
    font.pixelSize: Style.font.caption
  }

  Row {
    id: legendRow
    visible: sec.legend !== ""
    anchors.right: parent.right
    anchors.verticalCenter: hintText.verticalCenter
    spacing: Style.space(4)
    Rectangle {
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(8)
      height: width
      radius: width / 2
      color: "transparent"
      border.width: Math.max(1, Style.space(1.5))
      border.color: sec.legendColor
    }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: sec.legend
      color: sec.hintColor
      font.family: sec.root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }
}
