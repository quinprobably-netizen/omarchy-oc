import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One profile on Home's grid (the A+B design's dominant element), one cell
// of the same five-across grid for the built-ins and the user's own, so
// every tile edge lines up. What the profile does, in plain words:
//
//   ┌──────────────┐
//   │ 󰓅       risky │   icon; the corner tag: "active" (accent) on the
//   │ Max          │   profile in force, else "risky" (Model.tileCorner)
//   │ PPT 120 W    │   name
//   │ untested     │   a fixed two-line body (Model.tileLines): what it
//   └──────────────┘   does; on a risky profile the second line is its
//                      test state ("✓ 30 min", "untested"), a real fault
//                      ("✗ failed") on any tile, else a second fact
//
// What "risky" means (a Keep/Revert window on apply) and the verdict in
// full are the tooltip's. The one box on Home besides an open section's
// well. Equal padding left and right; every line is one line (elided).
//
//   active   the profile in force: an accent fill and outline, the icon and
//            the tag in accent; a click on it does nothing (the page
//            ignores it), so it offers none
//   armed    waiting for the second click of a two-click apply: an urgent
//            outline (the state sentence says why)
//   lines    [{text, kind}, {text, kind}] (Model.tileLines): kind "fault"
//            urgent, "ok" fg (a pass of 30 min or more), the rest the
//            body's colour (dim; fg on the active tile)
//   cornerText / cornerKind   Model.tileCorner: "active" accent, "risky"
//   hasCursor    the page's keyboard cursor is on this tile
Rectangle {
  id: tile

  required property var root
  property string icon: ""
  property string label: ""
  property var lines: []
  property string cornerText: ""
  property string cornerKind: ""
  property bool active: false
  property bool armed: false
  property bool hasCursor: false
  property string tooltipText: ""

  signal clicked()

  readonly property bool hot: mouse.containsMouse && !active
  // One padding on every side.
  readonly property real pad: Style.space(6)
  readonly property real room: Math.max(0, width - 2 * pad)
  readonly property color bodyColor: active ? root.fg : root.dim

  FontMetrics { id: bodyMetrics; font.family: tile.root.sansFamily; font.pixelSize: tile.root.typeSmall }

  implicitHeight: body.y + 2 * Math.ceil(bodyMetrics.height) + Style.space(9)
  radius: Style.cornerRadius * 1.5
  color: active ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.26)
    : hot ? root.hoverFill : root.restFill
  border.width: active || armed ? Math.max(1, Style.space(1.5)) : 0
  border.color: active ? root.accent : Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.85)
  Behavior on color { ColorAnimation { duration: Style.duration(120) } }
  scale: mouse.pressed && !active ? root.pressScale : 1
  Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

  CursorRing { visible: tile.hasCursor; baseRadius: tile.radius; foreground: tile.root.fg; accent: tile.root.accent }

  Text {
    id: glyph
    x: tile.pad
    y: Style.space(9)
    visible: tile.icon !== ""
    textFormat: Text.PlainText
    text: tile.icon
    color: tile.active ? tile.root.accent : Qt.rgba(tile.root.fg.r, tile.root.fg.g, tile.root.fg.b, 0.72)
    font.family: tile.root.fontFamily
    font.pixelSize: tile.root.typeBody
  }

  // The corner tag, in words, not only a colour: "active" on the profile
  // in force, "risky" on one that opens a Keep/Revert window.
  Text {
    visible: tile.cornerText !== ""
    anchors.right: parent.right
    anchors.rightMargin: tile.pad
    anchors.verticalCenter: glyph.verticalCenter
    textFormat: Text.PlainText
    text: tile.cornerText
    color: tile.cornerKind === "active" ? tile.root.accent : Qt.rgba(tile.root.fg.r, tile.root.fg.g, tile.root.fg.b, 0.8)
    font.family: tile.root.sansFamily
    font.pixelSize: tile.root.typeSmall
    font.weight: tile.cornerKind === "active" ? Font.DemiBold : Font.Normal
  }

  Text {
    id: nameText
    x: tile.pad
    y: Style.space(30)
    width: tile.room
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: tile.label
    color: tile.root.fg
    font.family: tile.root.sansFamily
    font.pixelSize: tile.root.typeBody
    font.weight: Font.DemiBold
  }

  // The body: two fixed lines, each one line.
  Column {
    id: body
    x: tile.pad
    y: Style.space(49)
    spacing: 0
    Repeater {
      model: 2
      Text {
        required property int index
        readonly property var line: tile.lines && tile.lines[index] ? tile.lines[index] : { text: "", kind: "" }
        width: tile.room
        height: Math.ceil(bodyMetrics.height)
        wrapMode: Text.NoWrap
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: String(line.text || "")
        color: line.kind === "fault" ? tile.root.urgent : line.kind === "ok" ? tile.root.fg : tile.bodyColor
        font.family: tile.root.sansFamily
        font.pixelSize: tile.root.typeSmall
      }
    }
  }

  ToolTip {
    visible: tile.tooltipText !== "" && mouse.containsMouse
    delay: 400
    contentItem: Text {
      textFormat: Text.PlainText
      text: tile.tooltipText
      color: Commons.Color.tooltip.text
      font.family: tile.root.sansFamily
      font.pixelSize: tile.root.typeSmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: tile.active ? Qt.ArrowCursor : Qt.PointingHandCursor
    onClicked: tile.clicked()
  }
}
