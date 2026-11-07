import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One profile on Home's list (the owner's daily task: switch profile). A
// click applies it. What it does, in plain words, on one line:
//
//   󰓅  Perf      full speed · Cool curve                    ✓ active
//   󱐋  Max       PPT 120 W · Cool curve              risky · untested
//                20 s to keep or revert · PPT stays until reboot
//
//   icon · name · effect (Model.profileRows' `effect`) ····· state words
//   (`stateParts`, the row's `state`, [{text, kind}]: "active" accent and
//   bold, "fault" urgent, the rest dim). A risky row adds a second,
//   fainter line, `note`: what
//   applying it does (the Keep/Revert window, a power limit that holds
//   until reboot).
//
//   active     the profile in force: an accent fill and outline, the icon
//              in accent, the effect in fg; a click on it does nothing
//              (the page ignores it), so it offers none
//   armed      waiting for the second click of a two-click apply: an
//              urgent outline, and the note says what the second click
//              does (`armedNote`, urgent)
//   hasCursor  the page's keyboard cursor is on this row
//   divider    the hairline under the row (not under the active one,
//              whose box is its own edge)
// The full verdict and all the profile sets are the tooltip's.
Item {
  id: row

  required property var root
  property string icon: ""
  property string label: ""
  property string effect: ""
  property var stateParts: []
  property string note: ""
  property string armedNote: ""
  property bool active: false
  property bool armed: false
  property bool hasCursor: false
  property bool divider: true
  property string tooltipText: ""

  signal clicked()

  // The fourth type size, for the note under a risky row.
  readonly property int typeCaption: Style.font.caption
  readonly property bool hot: mouse.containsMouse && !active
  readonly property string shownNote: armed && armedNote !== "" ? armedNote : note
  // Columns: the icon, the name, what it does.
  readonly property real pad: Style.space(10)
  readonly property real nameX: Style.space(34)
  readonly property real effectX: Style.space(124)
  readonly property real lineHeight: Style.space(34)

  implicitHeight: shownNote !== "" ? Style.space(50) : lineHeight

  // The box: the active row's accent fill and outline, the armed row's
  // urgent outline, a hover fill on the others.
  Rectangle {
    anchors.fill: parent
    radius: Style.cornerRadius * 0.7
    color: row.active ? Qt.rgba(row.root.accent.r, row.root.accent.g, row.root.accent.b, 0.13)
      : row.hot ? row.root.restFill : "transparent"
    border.width: row.active || row.armed ? 1 : 0
    border.color: row.armed ? Qt.rgba(row.root.urgent.r, row.root.urgent.g, row.root.urgent.b, 0.85)
      : Qt.rgba(row.root.accent.r, row.root.accent.g, row.root.accent.b, 0.55)
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
  }

  CursorRing { visible: row.hasCursor; baseRadius: Style.cornerRadius * 0.7; foreground: row.root.fg; accent: row.root.accent }

  Text {
    id: glyph
    x: row.pad
    anchors.verticalCenter: nameText.verticalCenter
    visible: row.icon !== ""
    textFormat: Text.PlainText
    text: row.icon
    color: row.active ? row.root.accent : row.root.dim
    font.family: row.root.fontFamily
    font.pixelSize: row.root.typeBody
  }

  Text {
    id: nameText
    x: row.nameX
    y: Math.round((row.lineHeight - height) / 2)
    // The owner's names as typed: a long one pushes its own row's effect
    // along rather than lose its end (up to 40 % of the row).
    width: Math.min(implicitWidth, row.width * 0.4)
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: row.label
    color: row.root.fg
    font.family: row.root.sansFamily
    font.pixelSize: row.root.typeBody
    font.weight: Font.DemiBold
  }

  Text {
    id: effectText
    x: Math.max(row.effectX, nameText.x + nameText.width + Style.space(12))
    anchors.baseline: nameText.baseline
    width: Math.max(0, stateRow.x - x - Style.space(12))
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: row.effect
    color: row.active ? row.root.fg : row.root.dim
    font.family: row.root.sansFamily
    font.pixelSize: row.root.typeSmall
  }

  // The state words, right-aligned: "✓ active", "risky · ✓ 2 min short".
  Row {
    id: stateRow
    x: row.width - row.pad - width
    // The effect's font and size: on its line, on the name's baseline.
    y: effectText.y
    spacing: Style.space(5)
    Repeater {
      model: row.stateParts ? row.stateParts.length : 0
      Text {
        required property int index
        readonly property var part: row.stateParts[index] || { text: "", kind: "" }
        textFormat: Text.PlainText
        text: String(part.text)
        color: part.kind === "active" ? row.root.accent : part.kind === "fault" ? row.root.urgent
          : part.text === "·" ? row.root.dim2 : row.root.dim
        font.family: row.root.sansFamily
        font.pixelSize: row.root.typeSmall
        font.weight: part.kind === "active" ? Font.DemiBold : Font.Normal
      }
    }
  }

  // What applying it does (risky rows), or, armed, what the second click
  // does.
  Text {
    visible: row.shownNote !== ""
    x: effectText.x
    y: effectText.y + effectText.height + Style.space(2)
    width: row.width - x - row.pad
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: row.shownNote
    color: row.armed ? row.root.urgent : row.root.dim2
    font.family: row.root.sansFamily
    font.pixelSize: row.typeCaption
  }

  Rectangle {
    visible: row.divider && !row.active && !row.armed
    x: row.nameX
    anchors.bottom: parent.bottom
    width: parent.width - x
    height: 1
    color: row.root.lineColor
  }

  // An elided name heads the tooltip in full.
  readonly property string tipShown: [nameText.truncated ? label : "", tooltipText]
    .filter(function(x) { return x !== "" }).join("\n")

  ToolTip {
    visible: row.tipShown !== "" && mouse.containsMouse
    delay: 400
    contentItem: Text {
      textFormat: Text.PlainText
      text: row.tipShown
      color: Commons.Color.tooltip.text
      font.family: row.root.sansFamily
      font.pixelSize: row.root.typeSmall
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
    cursorShape: row.active ? Qt.ArrowCursor : Qt.PointingHandCursor
    onClicked: row.clicked()
  }
}
