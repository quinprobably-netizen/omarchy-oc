import QtQuick
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// A door to another page, one line between hairlines (Home's door line):
// the name (sans, body size, fg) left; on the right an optional dim state
// (`summary`, figures mono via Tokens.parts) and the chevron. The CPU
// page's test lines and the GPU page's "GPU test" line.
//
//   root       required: the panel (colours, type, wellBleed)
//   name       the line's name ("Per-core test")
//   summary    the state on the right ("Searching · core 3 at −20"), or ""
//   hasCursor  the page's keyboard cursor is on it (a focusable:
//              keyActivate opens it)
//   opened()   clicked, or Enter on it
Item {
  id: door

  required property var root
  property string name: ""
  property string summary: ""
  property bool hasCursor: false
  // The CPU and GPU pages' link lines: 28 px, no hairline above.
  property bool compact: false
  property bool divider: !compact
  readonly property bool hot: doorMouse.containsMouse || hasCursor
  signal opened()
  function keyActivate() { opened() }

  width: parent ? parent.width : 0
  implicitHeight: Commons.Style.space(compact ? 28 : 44)

  Rectangle {
    visible: doorMouse.containsMouse
    x: -door.root.wellBleed
    y: 1
    width: parent.width + 2 * door.root.wellBleed
    height: parent.height - 1
    color: door.root.restFill
  }
  Rectangle { visible: door.divider; width: parent.width; height: 1; color: door.root.lineColor }
  Item {
    x: -door.root.wellBleed + Commons.Style.space(3)
    y: Commons.Style.space(4)
    width: parent.width + 2 * door.root.wellBleed - 2 * Commons.Style.space(3)
    height: parent.height - Commons.Style.space(8)
    CursorRing { visible: door.hasCursor; foreground: door.root.fg; accent: door.root.accent }
  }
  Text {
    id: doorName
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: Math.min(implicitWidth, parent.width - doorChevron.width - Commons.Style.space(16))
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: door.name
    color: door.root.fg
    font.family: door.root.sansFamily
    font.pixelSize: door.root.typeBody
  }
  Segments {
    anchors.right: doorChevron.left
    anchors.rightMargin: Commons.Style.space(10)
    anchors.baseline: doorName.baseline
    root: door.root
    size: door.root.typeSmall
    maxWidth: Math.max(0, door.width - doorName.width - doorChevron.width - Commons.Style.space(36))
    parts: Tokens.parts(door.summary)
    wordColor: door.hot ? door.root.fg : door.root.dim
  }
  // 󰅂, Home's door mark (Nerd Font, the bar's mono).
  Text {
    id: doorChevron
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    textFormat: Text.PlainText
    text: String.fromCodePoint(0xF0142)
    color: door.hot ? door.root.fg : door.root.dim
    font.family: door.root.fontFamily
    font.pixelSize: door.root.typeSmall
  }
  MouseArea {
    id: doorMouse
    x: -door.root.wellBleed
    width: parent.width + 2 * door.root.wellBleed
    height: parent.height
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: door.opened()
  }
}
