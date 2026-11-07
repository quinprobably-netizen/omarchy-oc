import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One profile on Home's grid (the A+B design's dominant element), one cell
// of the same five-across grid for the built-ins and the user's own, so
// every tile edge lines up. What the profile does, in plain words:
//
//   ┌──────────────┐
//   │ 󰓅      active │   icon; "active" (accent) on the profile in force
//   │ Perf         │   name
//   │ full speed   │   what it does (Model.profileEffect: the first two
//   │ Cool fans    │   facts from its real tune, one a line)
//   │ 20 s to keep │   `mark`: what a click does when it is more than a
//   └──────────────┘   switch (a risky profile's Keep/Revert window), or a
//                      real fault ("✗ failed", in urgent)
//
// The test-and-keep verdicts are the state sentence's above the grid (for
// the active profile) and the tooltip's; the tiles carry no jargon. The
// one box on Home besides an open section's well.
//
//   active   the profile in force: an accent fill and outline, the icon and
//            the word "active" in accent; a click on it does nothing (the
//            page ignores it), so it offers none
//   armed    waiting for the second click of a two-click apply: an urgent
//            outline (the state sentence says why)
//   effect   [fact] (Model.profileEffect); the first two are shown
//   markText / markKind  Model.tileMark: kind "fault" in urgent, "risk" dim
//   hasCursor    the page's keyboard cursor is on this tile
Rectangle {
  id: tile

  required property var root
  property string icon: ""
  property string label: ""
  property var effect: []
  property string markText: ""
  property string markKind: ""
  property bool active: false
  property bool armed: false
  property bool hasCursor: false
  property string tooltipText: ""
  property string activeText: "active"

  signal clicked()

  readonly property bool hot: mouse.containsMouse && !active
  readonly property real pad: Style.space(8)
  // The smallest of the type sizes (Style.font.caption), for the mark.
  readonly property int typeCaption: Style.font.caption
  // Room for the text: from the pad to a hair short of the right edge.
  readonly property real room: Math.max(0, width - pad - Style.space(3))
  readonly property var lines: {
    var out = []
    var list = effect || []
    for (var i = 0; i < list.length && out.length < 2; i++) out.push(String(list[i]))
    return out
  }

  implicitHeight: Style.space(98)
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

  // The profile in force says so in words, not only by its colour.
  Text {
    visible: tile.active
    anchors.right: parent.right
    anchors.rightMargin: Style.space(6)
    anchors.verticalCenter: glyph.verticalCenter
    textFormat: Text.PlainText
    text: tile.activeText
    color: tile.root.accent
    font.family: tile.root.sansFamily
    font.pixelSize: tile.root.typeSmall
    font.weight: Font.DemiBold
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

  // What it does: a fact a line, dim (fg on the active tile); a lone fact
  // may take both lines ("same as" / "Stock").
  Column {
    x: tile.pad
    y: Style.space(49)
    spacing: 0
    Repeater {
      model: tile.lines
      Text {
        required property var modelData
        width: tile.room
        wrapMode: tile.lines.length === 1 ? Text.WordWrap : Text.NoWrap
        maximumLineCount: tile.lines.length === 1 ? 2 : 1
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: String(modelData)
        color: tile.active ? tile.root.fg : tile.root.dim
        font.family: tile.root.sansFamily
        font.pixelSize: tile.root.typeSmall
      }
    }
  }

  Text {
    visible: tile.markText !== ""
    x: tile.pad
    y: Style.space(81)
    width: tile.room
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: tile.markText
    color: tile.markKind === "fault" ? tile.root.urgent : tile.root.fg
    opacity: tile.markKind === "fault" ? 1 : 0.8
    font.family: tile.root.sansFamily
    // The one caption-size text on a tile: a small mark, not a line.
    font.pixelSize: tile.typeCaption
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
