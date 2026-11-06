import QtQuick
import qs.Commons
import qs.Commons as Commons

// The one page header: title, a sentence-case caption under it, and an
// optional headline figure on the right with a small label naming what it
// measures ("51 °C" over "CPU"). Every page uses this so titles, captions
// and the corner figure sit at the same size and place.
Item {
  id: head

  required property var root
  property string title: ""
  property string caption: ""
  property string value: ""
  property string valueLabel: ""
  property bool valueUrgent: false
  // An extra item on the right instead of (or before) the figure, e.g. a
  // switch. Parented into the right-hand row.
  default property alias extra: rightRow.data

  implicitHeight: Math.max(labels.implicitHeight, rightRow.implicitHeight)

  Column {
    id: labels
    anchors.left: parent.left
    anchors.right: rightRow.left
    anchors.rightMargin: Style.space(10)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(2)

    Text {
      textFormat: Text.PlainText
      text: head.title
      color: head.root.fg
      font.family: head.root.fontFamily
      font.pixelSize: Style.font.heading
      font.bold: true
    }
    Text {
      visible: text !== ""
      width: parent.width
      // Two lines at most: a long hardware caption plus "edits save to
      // custom" wraps instead of losing the note.
      wrapMode: Text.Wrap
      maximumLineCount: 2
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: head.caption
      color: head.root.dim
      font.family: head.root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  Row {
    id: rightRow
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(10)

    Column {
      visible: head.value !== ""
      anchors.verticalCenter: parent.verticalCenter
      spacing: 0
      Text {
        anchors.right: parent.right
        textFormat: Text.PlainText
        text: head.value
        color: head.valueUrgent ? head.root.urgent : head.root.fg
        font.family: head.root.fontFamily
        font.pixelSize: Style.font.display
        font.bold: true
      }
      Text {
        visible: head.valueLabel !== ""
        anchors.right: parent.right
        textFormat: Text.PlainText
        text: head.valueLabel
        color: head.root.dim
        font.family: head.root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }
}
