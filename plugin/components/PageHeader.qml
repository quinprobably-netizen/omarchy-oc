import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// The one page header: the title, a caption under it, and an optional
// figure on the right. Every page uses it so titles, captions and the
// corner figure sit at the same size and place.
//
//   title        sans, root.typeTitle, medium weight, fg
//   caption      sans, root.typeSmall, dim; wraps to two lines at most
//   value        the corner figure ("52 °C"): figures mono in fg, units sans
//                in dim (Tokens.parts); urgent while `valueUrgent`
//   valueParts   instead of `value`, rich segments (Segments.qml kinds),
//                e.g. [["52","n"],["°C","w"],["19","n"],["W","w"]]
//   valueLabel   a small dim word under the figure ("CPU")
//   valueLabelParts  instead of `valueLabel`, rich segments in the small
//                size (the CPU page's "Zen 4 5087 · Zen 4c 3712 MHz")
//   backText     a back link left of the title, on its baseline, on a
//                sub-page ("‹ Home  Memory"), so a title never moves
//                down between pages. It
//                follows root.backText (Panel.qml sets it while a sub-page
//                is shown), so a page needs no wiring; set it to override.
//   back()       the link was clicked (or activated from the keyboard); by
//                default this calls root.back(). Set `backToRoot: false` to
//                handle it yourself.
//   backItem     the link as a focusable (keyActivate), for a page that
//                lists it in its `focusables`; Esc on a sub-page also goes
//                back (Panel.escapeKey), so listing it is optional
//   backCursor   the page's keyboard cursor is on the link
//   (default)    extra items on the right, before the figure (a switch, a
//                verdict line), top-aligned with it
// The figure's first line sits on the title's baseline on every page (with
// or without a back link or a line under it); the caption and the line
// under the figure follow below.
Item {
  id: head

  required property var root
  property string title: ""
  property string caption: ""
  property string value: ""
  property var valueParts: []
  property string valueLabel: ""
  property var valueLabelParts: []
  property bool valueUrgent: false
  property string backText: root && root.backText !== undefined ? String(root.backText) : ""
  property bool backToRoot: true
  property bool backCursor: false
  readonly property alias backItem: backLink
  default property alias extra: rightRow.data

  signal back()
  onBack: if (backToRoot && root && typeof root.back === "function") root.back()

  readonly property var figureParts: {
    var p = Tokens.normalize(valueParts)
    if (!p.length) p = Tokens.parts(value)
    if (!valueUrgent) return p
    return p.map(function (x) { return { text: x.text, kind: "u" } })
  }

  implicitHeight: Math.max(labels.implicitHeight, rightRow.y + rightRow.implicitHeight)

  Column {
    id: labels
    anchors.left: parent.left
    anchors.right: rightRow.left
    anchors.rightMargin: Style.space(10)
    anchors.top: parent.top
    spacing: Style.space(2)

    // The title row: on a sub-page "‹ Home" sits left of the title on the
    // title's baseline, so the title keeps its height on every page (a
    // link above it would push it down).
    Item {
      id: titleRow
      width: parent.width
      height: titleText.implicitHeight

      // "‹ Home": back to the page this sub-page was opened from.
      Item {
        id: backLink
        visible: head.backText !== ""
        width: visible ? backLabel.implicitWidth : 0
        height: backLabel.implicitHeight
        y: titleText.baselineOffset - backLabel.baselineOffset
        function keyActivate() { head.back() }
        Text {
          id: backLabel
          textFormat: Text.PlainText
          text: head.backText
          color: backMouse.containsMouse || head.backCursor ? head.root.fg : Qt.rgba(head.root.fg.r, head.root.fg.g, head.root.fg.b, 0.78)
          font.family: head.root.sansFamily
          font.pixelSize: head.root.typeSmall
        }
        MouseArea {
          id: backMouse
          anchors.fill: parent
          anchors.margins: -Style.space(4)
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: head.back()
        }
        CursorRing {
          visible: head.backCursor
          baseRadius: Style.cornerRadius
          foreground: head.root.fg
          accent: head.root.accent
        }
      }
      Text {
        id: titleText
        x: backLink.visible ? backLink.width + Style.space(12) : 0
        width: parent.width - x
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: head.title
        color: head.root.fg
        font.family: head.root.sansFamily
        font.pixelSize: head.root.typeTitle
        font.weight: Font.Medium
      }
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
      font.family: head.root.sansFamily
      font.pixelSize: head.root.typeSmall
    }
  }

  // The figure's baseline on the title's: the row drops by the title's
  // ascent less the figure's.
  Row {
    id: rightRow
    anchors.right: parent.right
    y: figureColumn.visible
      ? Math.max(0, labels.y + titleRow.y + titleText.baselineOffset - figureLine.baselineOffset)
      : Math.max(0, (labels.implicitHeight - implicitHeight) / 2)
    spacing: Style.space(10)

    Column {
      id: figureColumn
      visible: head.figureParts.length > 0
      spacing: Style.space(1)
      Segments {
        id: figureLine
        anchors.right: parent.right
        root: head.root
        parts: head.figureParts
        size: head.root.typeBody
      }
      Segments {
        visible: head.valueLabelParts.length > 0
        anchors.right: parent.right
        root: head.root
        parts: head.valueLabelParts
        size: head.root.typeSmall
      }
      Text {
        visible: head.valueLabel !== "" && head.valueLabelParts.length === 0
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
