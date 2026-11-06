import QtQuick
import qs.Commons
import qs.Commons as Commons

// A section heading: a short bold noun on the left and, when there is one,
// a plain dim hint on the right ("Power limits ............ set with Apply").
// The gap above is larger than a row gap so groups read as groups.
Item {
  id: sec

  required property var root
  property string text: ""
  property string hint: ""
  property color hintColor: root.dim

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

  Text {
    id: hintText
    anchors.left: label.right
    anchors.leftMargin: Style.space(10)
    anchors.right: parent.right
    anchors.baseline: label.baseline
    horizontalAlignment: Text.AlignRight
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: sec.hint
    color: sec.hintColor
    font.family: sec.root.fontFamily
    font.pixelSize: Style.font.caption
  }
}
