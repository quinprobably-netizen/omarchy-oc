import QtQuick
import qs.Commons as Commons

// One collapsible settings section (the A+B design): a summary line, the
// section's name on the left and what it is set to now on the right, with
// a chevron; it opens into a subtle well holding the section's controls.
// A list of these replaces the always-open forms: a page reads as a few
// lines, and the one being tuned opens in place.
//
//   Timings                        CL 40 · 6000 MT/s · 1T  ⌄
//   ────────────────────────────────────────────────────────
//
// API (pages build on these names; keep them):
//   root          required: the panel (Panel.qml), for colours and type
//   name          the section's name: sans, root.typeBody, fg
//   summaryParts  its state in rich segments: [[text, kind], …] with
//                 kinds w, f, n, a (accent: a changed value), h, u — see
//                 Segments.qml; Tokens.parts("max 5273 min 2394 MHz") builds
//                 them from a plain string
//   expanded      open. A click on the header, or Enter on it, toggles it;
//                 Right opens and Left closes. The section sets it itself
//                 (a page binding is replaced on the first click).
//   info          help prose: one dim paragraph at the top of the open well
//                 (it replaces a section's "?"). The "?" key still finds it:
//                 on the closed header it shows as a tooltip, while open it
//                 brightens the paragraph.
//   hasCursor     the page's keyboard cursor is on the header; bind
//                 `hasCursor: page.focused === mySection.header`
//   header        the focusable (keyActivate toggles, keyStep opens or
//                 closes). List it in the page's `focusables` followed by
//                 the section's own controls: `mySection.keys([a, b])` does
//                 both. While closed the content is not visible, so
//                 lib/focus.js skips those controls and Tab goes from this
//                 header to the next one; indices never shift.
//   contentSpacing  the gap between the content's children
//   (default)     the content: children laid out in a Column of the
//                 section's width (`width: parent.width` fills it)
//   toggle(), setExpanded(on)  open or close it from code
//
// Opening scrolls the panel so the open section shows (root.ensureVisible,
// which keeps its header in view).
Item {
  id: sec

  required property var root
  property string name: ""
  property var summaryParts: []
  property bool expanded: false
  property string info: ""
  property bool hasCursor: false
  property real contentSpacing: Commons.Style.space(10)

  default property alias content: body.data
  readonly property alias header: head
  // Marks a Section for the one below it (its hairline hides under an
  // open well) and for code that walks a page.
  readonly property bool isSection: true

  function setExpanded(on) {
    var v = !!on
    if (v === expanded) return
    expanded = v
    if (v) revealTimer.restart()
  }
  // After the page column has laid out the taller section.
  Timer { id: revealTimer; interval: 30; onTriggered: sec.reveal() }
  function toggle() { setExpanded(!expanded) }
  function reveal() {
    if (root && typeof root.ensureVisible === "function") root.ensureVisible(sec)
  }
  // The header, then `inner` (this section's controls in visual order).
  function keys(inner) { return [head].concat(inner || []) }

  // How far the well reaches past the column on each side.
  readonly property real bleed: root && root.wellBleed !== undefined ? root.wellBleed : Commons.Style.space(8)
  readonly property real rowHeight: Commons.Style.space(44)
  readonly property real bottomPad: Commons.Style.space(14)
  readonly property bool hot: mouse.containsMouse || hasCursor

  // The visible sibling just above is an open Section: its well ends
  // where this hairline would be.
  readonly property bool afterOpen: {
    var p = sec.parent
    if (!p) return false
    var kids = p.children
    var prev = null
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i]
      if (k === sec) break
      if (k.visible && k.height > 0) prev = k
    }
    return !!prev && prev.isSection === true && prev.expanded === true
  }

  implicitWidth: Commons.Style.space(300)
  implicitHeight: expanded ? column.y + column.implicitHeight + bottomPad : head.height

  // The open well behind header and content.
  Rectangle {
    visible: sec.expanded
    x: -sec.bleed
    width: sec.width + 2 * sec.bleed
    height: sec.height
    color: sec.root.wellFill
  }

  // The hairline above the header: not while this section is open (the
  // well replaces it), nor under an open one.
  Rectangle {
    visible: !sec.expanded && !sec.afterOpen
    width: sec.width
    height: 1
    color: sec.root.lineColor
  }

  Item {
    id: head

    width: sec.width
    height: sec.rowHeight

    // lib/focus.js: Enter toggles; Right opens, Left closes.
    function keyActivate() { sec.toggle() }
    function keyStep(dx) { sec.setExpanded(dx > 0) }

    // A hovered closed row lifts a little; an open one is already a well.
    Rectangle {
      visible: mouse.containsMouse && !sec.expanded
      x: -sec.bleed
      width: sec.width + 2 * sec.bleed
      y: 1
      height: parent.height - 1
      color: sec.root.restFill
    }

    Text {
      id: nameText
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: Math.min(implicitWidth, parent.width - chevron.width - Commons.Style.space(16))
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: sec.name
      color: sec.root.fg
      font.family: sec.root.sansFamily
      font.pixelSize: sec.root.typeBody
    }

    Segments {
      root: sec.root
      anchors.right: chevron.left
      anchors.rightMargin: Commons.Style.space(10)
      anchors.baseline: nameText.baseline
      parts: sec.summaryParts
      maxWidth: Math.max(0, parent.width - nameText.width - chevron.width - Commons.Style.space(10) - Commons.Style.space(16))
      wordColor: sec.hot ? sec.root.fg : sec.root.dim
      hintColor: sec.root.dim
    }

    Text {
      id: chevron
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      // 󰅃 open, 󰅀 closed (Nerd Font, the bar's mono).
      text: sec.expanded ? "󰅃" : "󰅀"
      color: sec.hot ? sec.root.fg : sec.root.dim
      font.family: sec.root.fontFamily
      font.pixelSize: Math.round(sec.root.typeBody * 1.2)
    }

    MouseArea {
      id: mouse
      x: -sec.bleed
      width: sec.width + 2 * sec.bleed
      height: parent.height
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: sec.toggle()
    }

    // The keyboard cursor rings the whole row, out to the well's edges,
    // clear of the hairline above and the info paragraph below.
    Item {
      x: -sec.bleed + Commons.Style.space(3)
      y: Commons.Style.space(4)
      width: sec.width + 2 * sec.bleed - 2 * Commons.Style.space(3)
      height: parent.height - Commons.Style.space(10)
      CursorRing {
        visible: sec.hasCursor
      }
    }

    // The keyboard help of this section (Panel.toggleHelp finds it as the
    // InfoTip nearest above a focused control, lib/focus.js helpFor): no
    // "?" on screen. Closed, it shows `info` as a tooltip under the header;
    // open, the paragraph in the well brightens instead. A help stop: a
    // section without info shows no help rather than the one above's.
    Item {
      id: helpMark
      readonly property bool isInfoTip: true
      readonly property bool helpStop: true
      readonly property string text: sec.info
      property bool keyOpen: false
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: 1
      height: nameText.height

      LazyTip {
        shown: helpMark.keyOpen && !sec.expanded && sec.info !== ""
        tipY: helpMark.height + Commons.Style.space(10)
        maxWidth: Commons.Style.space(320)
        delay: 0
        text: sec.info
      }
    }
  }

  Column {
    id: column
    visible: sec.expanded
    y: head.height - Commons.Style.space(2)
    width: sec.width
    spacing: sec.contentSpacing

    Text {
      visible: sec.info !== ""
      width: parent.width
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: sec.info
      color: helpMark.keyOpen ? sec.root.fg : sec.root.dim
      font.family: sec.root.sansFamily
      font.pixelSize: sec.root.typeSmall
      lineHeight: 1.1
    }

    Column {
      id: body
      width: parent.width
      spacing: sec.contentSpacing
    }
  }
}
