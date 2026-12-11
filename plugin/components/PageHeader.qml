import QtQuick
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// The one page header: the title, the subtitle lines under it, and an
// optional figure on the right. Every page uses it so titles, captions and
// the corner figure sit at the same size and place: the title is at the
// same x and y on every page, sub-pages included.
//
//   title        sans, root.typeTitle, medium weight, fg; only with
//                showTitle (the tabs name the page)
//   caption      the first subtitle line: sans, root.typeSmall, dim; wraps
//                to `captionLines` lines at most (2; 1 under an edit note)
//   editNote     true on a page whose edits save to a profile (CPU, GPU,
//                Fans): a second subtitle line says where an edit goes,
//                "Perf is active · editing saves a copy as Custom" (the
//                profile names fg), or for the owner's own profile "co-test
//                is active · edits save to it · ✓ kept and tested 7 h ago"
//                (EditStrip). One line, under the caption and the figure,
//                the header's full width; nothing while offline.
//   value        the corner figure ("52 °C"): figures mono in fg, units sans
//                in dim (Tokens.parts); urgent while `valueUrgent`
//   valueParts   instead of `value`, rich segments (Segments.qml kinds),
//                e.g. [["52","n"],["°C","w"],["19","n"],["W","w"]]
//   valueLabel   a small dim word under the figure ("CPU")
//   valueLabelParts  instead of `valueLabel`, rich segments in the small
//                size (the CPU page's "Zen 4 5087 · Zen 4c 3712 MHz")
//   backText     on a sub-page, a back link ("‹ Home") at the start of the
//                subtitle row, the caption after it on the same line; the
//                title never moves. It follows root.backText (Panel.qml sets
//                it while a sub-page is shown), so a page needs no wiring;
//                set it to override.
//   back()       the link was clicked (or activated from the keyboard); by
//                default this calls root.back(). Set `backToRoot: false` to
//                handle it yourself.
//   backItem     the link as a focusable (keyActivate), for a page that
//                lists it in its `focusables`; Esc on a sub-page also goes
//                back (Panel.escapeKey), so listing it is optional
//   backCursor   the page's keyboard cursor is on the link
//   (default)    extra items on the right, before the figure (a switch, a
//                verdict line), top-aligned with it
// The figure's first line sits on the title's baseline on every page; the
// caption and the line under the figure follow below.
Item {
  id: head

  required property var root
  property string title: ""
  // The page's own title; off in the tabbed panel, where the lit tab is
  // the title.
  property bool showTitle: false
  property string caption: ""
  property bool editNote: false
  property int captionLines: editNote ? 1 : 2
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

  // The top block (title and caption beside the figure); the edit note
  // runs under all of it.
  readonly property real topHeight: Math.max(labels.implicitHeight, rightRow.y + rightRow.implicitHeight)
  implicitHeight: noteStrip.visible ? noteStrip.y + noteStrip.implicitHeight : topHeight

  Column {
    id: labels
    anchors.left: parent.left
    anchors.right: rightRow.left
    anchors.rightMargin: Commons.Style.space(10)
    anchors.top: parent.top
    spacing: Commons.Style.space(2)

    // Hidden on a tab page: the tab above already names it (showTitle).
    Text {
      id: titleText
      visible: head.showTitle && head.title !== ""
      width: parent.width
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: head.title
      color: head.root.fg
      font.family: head.root.sansFamily
      font.pixelSize: head.root.typeTitle
      font.weight: Font.Medium
    }

    // The subtitle row: "‹ Home" on a sub-page, then the caption.
    Item {
      id: subRow
      visible: backLink.visible || captionText.text !== ""
      width: parent.width
      height: Math.max(backLink.visible ? backLink.height : 0, captionText.text !== "" ? captionText.implicitHeight : 0)

      // "‹ Home": back to the page this sub-page was opened from.
      Item {
        id: backLink
        visible: head.backText !== ""
        width: visible ? backLabel.implicitWidth : 0
        height: backLabel.implicitHeight
        function keyActivate() { head.back() }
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
        CursorRing {
          visible: head.backCursor
          foreground: head.root.fg
          accent: head.root.accent
        }
      }
      Text {
        id: captionText
        x: backLink.visible ? backLink.width + Commons.Style.space(16) : 0
        width: parent.width - x
        wrapMode: Text.Wrap
        maximumLineCount: head.captionLines
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: head.caption
        color: head.root.dim
        font.family: head.root.sansFamily
        font.pixelSize: head.root.typeSmall
      }
    }
  }

  // The figure's baseline on the title's: the row drops by the title's
  // ascent less the figure's.
  Row {
    id: rightRow
    anchors.right: parent.right
    y: figureColumn.visible && titleText.visible
      ? Math.max(0, labels.y + titleText.y + titleText.baselineOffset - figureLine.baselineOffset)
      : Math.max(0, (labels.implicitHeight - implicitHeight) / 2)
    spacing: Commons.Style.space(10)

    Column {
      id: figureColumn
      visible: head.figureParts.length > 0
      spacing: Commons.Style.space(1)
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

  // The second subtitle line: where an edit goes. Under the caption (and
  // the figure's second line), the caption's spacing below it.
  EditStrip {
    id: noteStrip
    root: head.root
    visible: head.editNote && shown
    y: head.topHeight + labels.spacing
    width: parent.width
  }
}
