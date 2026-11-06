import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens

// One profile on Home's grid (the A+B design's dominant element): the
// profile's icon, its name in the sans, and under it a verdict the profile
// earned, if any; a tile of the user's own also says what it changes ("CO
// all −5", as many of its changes as fit) on that line, right of the
// verdict or in its place. The one
// box on Home besides an open section's well.
//
//   active   the profile in force: an accent fill and outline, a ✓ top
//            right; a click on it does nothing (the page ignores it), so
//            it offers none
//   armed    waiting for the second click of a two-click apply: an urgent
//            outline (the page's line under the grid says why)
//   verdictKind  Model.tileVerdict's kind. crashed (a ring) and failed (✗)
//            are real faults: urgent. unproven: its ring in fg carries the
//            warning (risky and never kept is not broken), the word dim
//            like every other subtitle. tested (✓) dim; "" draws nothing.
//   hasCursor    the page's keyboard cursor is on this tile
Rectangle {
  id: tile

  required property var root
  property string icon: ""
  property string label: ""
  property string verdictKind: ""
  property string verdictText: ""
  // What a profile of the user's changes (Model.profileChangeItems).
  property var changeItems: []
  property bool active: false
  property bool armed: false
  property bool hasCursor: false
  property string tooltipText: ""

  signal clicked()

  readonly property bool hot: mouse.containsMouse && !active
  // A built-in on the five-across row: a little tighter, so "○ unproven"
  // fits whole.
  readonly property bool narrow: width < Style.space(100)
  readonly property real pad: narrow ? Style.space(10) : Style.space(12)
  readonly property bool fault: verdictKind === "crashed" || verdictKind === "failed"
  readonly property color verdictColor: fault ? root.urgent : root.dim
  readonly property color markColor: fault ? root.urgent : verdictKind === "unproven" ? root.fg : root.dim
  // 󰝦 ring (unproven, crashed) · 󰅖 cross (failed) · 󰄬 check (tested)
  readonly property string verdictMark: verdictKind === "crashed" || verdictKind === "unproven" ? String.fromCodePoint(0xF0766)
    : verdictKind === "failed" ? String.fromCodePoint(0xF0156)
    : verdictKind === "tested" ? String.fromCodePoint(0xF012C) : ""

  implicitHeight: Style.space(84)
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
    y: Style.space(12)
    visible: tile.icon !== ""
    textFormat: Text.PlainText
    text: tile.icon
    color: tile.active ? tile.root.accent : Qt.rgba(tile.root.fg.r, tile.root.fg.g, tile.root.fg.b, 0.72)
    font.family: tile.root.fontFamily
    font.pixelSize: Math.round(tile.root.typeBody * 1.13)
  }

  Text {
    visible: tile.active
    anchors.right: parent.right
    anchors.rightMargin: Style.space(10)
    y: Style.space(12)
    textFormat: Text.PlainText
    text: String.fromCodePoint(0xF012C)
    color: tile.root.accent
    font.family: tile.root.fontFamily
    font.pixelSize: tile.root.typeBody
  }

  Text {
    id: nameText
    x: tile.pad
    y: Style.space(38)
    width: tile.width - tile.pad - Style.space(6)
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: tile.label
    color: tile.root.fg
    font.family: tile.root.sansFamily
    font.pixelSize: tile.narrow ? tile.root.typeBody - 1 : tile.root.typeBody
    font.weight: Font.DemiBold
  }

  // The verdict on the left, what a user profile changes on the right,
  // one baseline; the change gives way (elides) before the verdict.
  Row {
    id: verdictRow
    x: tile.pad
    y: Style.space(59)
    spacing: Style.space(4)
    visible: tile.verdictText !== ""
    Text {
      visible: tile.verdictMark !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: tile.verdictMark
      color: tile.markColor
      font.family: tile.root.fontFamily
      font.pixelSize: Math.round(tile.root.typeSmall * 0.85)
    }
    Text {
      id: verdictLabel
      width: Math.min(implicitWidth, tile.width - tile.pad - Style.space(6) - (verdictRow.children[0].visible ? verdictRow.children[0].width + verdictRow.spacing : 0))
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: tile.verdictText
      color: tile.verdictColor
      font.family: tile.root.sansFamily
      font.pixelSize: tile.narrow ? tile.root.typeSmall - 1 : tile.root.typeSmall
      font.weight: tile.fault ? Font.Medium : Font.Normal
    }
  }

  // As many of the changes as fit, then "· …", measured as Segments draws
  // them: figures in the mono (medium), words in the sans, a gap between.
  FontMetrics { id: monoMetrics; font.family: tile.root.fontFamily; font.pixelSize: tile.root.typeSmall; font.weight: Font.Medium }
  FontMetrics { id: sansMetrics; font.family: tile.root.sansFamily; font.pixelSize: tile.root.typeSmall }
  readonly property real changeRoom: Math.max(0, tile.width - 2 * tile.pad - (verdictRow.visible ? verdictRow.width + Style.space(12) : 0))
  function measureChange(s) {
    var parts = Tokens.parts(s)
    var w = Math.max(0, parts.length - 1) * Math.max(2, Math.round(tile.root.typeSmall * 0.33))
    for (var i = 0; i < parts.length; i++)
      w += Tokens.partMono(parts[i]) ? monoMetrics.advanceWidth(parts[i].text) : sansMetrics.advanceWidth(parts[i].text)
    return w
  }
  readonly property string changeShown: {
    void (monoMetrics.height + sansMetrics.height + changeRoom)
    return Model.fitItems(changeItems, changeRoom, measureChange)
  }
  Segments {
    id: changeText
    visible: tile.changeShown !== ""
    root: tile.root
    // Right of the verdict; in its place when there is none.
    x: verdictRow.visible ? tile.width - tile.pad - width : tile.pad
    y: verdictRow.y + verdictLabel.y + verdictLabel.baselineOffset - changeText.baselineOffset
    size: tile.root.typeSmall
    parts: Tokens.parts(tile.changeShown)
    maxWidth: tile.changeRoom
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
