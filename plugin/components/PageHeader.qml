import QtQuick
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// The one page header: a caption and an optional figure on the right (the
// lit tab above names the page). Every page uses it so captions and the
// corner figure sit at the same size and place.
//
//   caption      sans, root.typeSmall, dim; wraps to 2 lines at most
//   value        the corner figure ("52 °C"): figures mono in fg, units sans
//                in dim (Tokens.parts); urgent while `valueUrgent`
//   valueParts   instead of `value`, rich segments (Segments.qml kinds),
//                e.g. [["52","n"],["°C","w"],["19","n"],["W","w"]]
//   valueLabel   a small dim word under the figure ("CPU")
//   backText     a back link ("‹ Home") at the start of the row, the
//                caption after it on the same line, on a page another one
//                opened. It follows root.backText (Panel.qml), so a page
//                needs no wiring; set it to override.
//   back()       the link was clicked: this calls root.back(), as Esc
//                does (Panel.escapeKey)
//   (default)    extra items on the right, before the figure (a switch, a
//                verdict line), top-aligned with it
Item {
  id: head

  required property var root
  property string caption: ""
  property string value: ""
  property var valueParts: []
  property string valueLabel: ""
  property bool valueUrgent: false
  property string backText: root && root.backText !== undefined ? String(root.backText) : ""
  default property alias extra: rightRow.data

  signal back()
  onBack: if (root && typeof root.back === "function") root.back()

  readonly property var figureParts: {
    var p = Tokens.normalize(valueParts)
    if (!p.length) p = Tokens.parts(value)
    if (!valueUrgent) return p
    return p.map(function (x) { return { text: x.text, kind: "u" } })
  }

  implicitHeight: Math.max(labels.height, rightRow.y + rightRow.implicitHeight)

  Item {
    id: labels
    anchors.left: parent.left
    anchors.right: rightRow.left
    anchors.rightMargin: Commons.Style.space(10)
    height: Math.max(backLink.visible ? backLink.height : 0, captionText.text !== "" ? captionText.implicitHeight : 0)

    Item {
      id: backLink
      visible: head.backText !== ""
      width: visible ? backLabel.implicitWidth : 0
      height: backLabel.implicitHeight
      Text {
        id: backLabel
        textFormat: Text.PlainText
        text: head.backText
        // In fg: a link, not a caption (the caption after it is dim);
        // underlined under the pointer.
        color: head.root.fg
        font.underline: backMouse.containsMouse
        font.family: head.root.sansFamily
        font.pixelSize: head.root.typeSmall
      }
      MouseArea {
        id: backMouse
        anchors.fill: parent
        anchors.margins: -Commons.Style.space(4)
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: head.back()
      }
    }
    Text {
      id: captionText
      visible: text !== ""
      x: backLink.visible ? backLink.width + Commons.Style.space(16) : 0
      width: parent.width - x
      wrapMode: Text.Wrap
      maximumLineCount: 2
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: head.caption
      color: head.root.dim
      font.family: head.root.sansFamily
      font.pixelSize: head.root.typeSmall
    }
  }

  Row {
    id: rightRow
    anchors.right: parent.right
    y: Math.max(0, (labels.height - implicitHeight) / 2)
    spacing: Commons.Style.space(10)

    Column {
      visible: head.figureParts.length > 0
      spacing: Commons.Style.space(1)
      Segments {
        anchors.right: parent.right
        root: head.root
        parts: head.figureParts
        size: head.root.typeBody
      }
      Text {
        visible: head.valueLabel !== ""
        anchors.right: parent.right
        textFormat: Text.PlainText
        text: head.valueLabel
        color: head.root.dim
        font.family: head.root.sansFamily
        font.pixelSize: head.root.typeSmall
      }
    }
  }
}
