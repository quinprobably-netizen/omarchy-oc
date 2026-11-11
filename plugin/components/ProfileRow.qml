import QtQuick
import qs.Ui as Ui
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One profile on Home's list (the owner's daily task: switch profile). A
// click applies it. What it does, in plain words, on one fixed-height line:
//
//   󰓅  Perf      full speed · Cool curve                      active
//   󱐋  Max       PPT 120 W · Cool curve              risky · untested
//
//   icon · name · effect (Model.profileRows' `effect`) ····· state words
//   (`stateParts`, the row's `state`, [{text, kind}]: "active" accent and
//   bold, "fault" urgent, the rest dim). Every row is one height
//   (`lineHeight`); only the active row may add a second, fainter line,
//   `note` (its Keep window counting down, in accent while `noteHot`:
//   "14 s to keep or revert · PPT stays until reboot"). What applying
//   another risky row does is its tooltip's first line, shown on hover and
//   while the keyboard cursor is on it, so the list never moves.
//
//   active     the profile in force: an accent fill and outline, the icon
//              in accent, the effect in fg; a click on it does nothing
//              (the page ignores it), so it offers none
//   armed      waiting for the second click of a two-click apply: an
//              urgent outline, and in place of the effect and the state
//              what the second click does (`armedNote`, urgent)
//   hasCursor  the page's keyboard cursor is on this row (its tooltip
//              shows, as under the pointer)
//   divider    the hairline under the row (not under the active one,
//              whose box is its own edge)
// All the profile sets and the verdict in full are the tooltip's.
Item {
  id: row

  required property var root
  property string icon: ""
  property string label: ""
  property string effect: ""
  property var stateParts: []
  property string note: ""
  property bool noteHot: false
  property string armedNote: ""
  property bool active: false
  property bool armed: false
  property bool hasCursor: false
  property bool divider: true
  property string tooltipText: ""
  // The icon in accent whatever the row's state (the overclock mark).
  property bool iconAccent: false
  // A trash button at the row's end (one of the panel's own copies). The
  // first click arms it (`deleteArmed`: the state words give way to
  // `deleteNote`, urgent), the second sends deleteClicked again and the
  // page deletes.
  property bool canDelete: false
  property bool deleteArmed: false
  property string deleteNote: ""
  property string deleteTip: ""
  property bool deleteCursor: false
  readonly property alias deleteItem: trash

  signal clicked()
  signal deleteClicked()

  // The fourth type size, for the active row's note.
  readonly property int typeCaption: Style.font.caption
  readonly property bool hot: mouse.containsMouse && !active
  readonly property bool showArmed: armed && armedNote !== ""
  // Columns: the icon, the name, what it does.
  readonly property real pad: Style.space(10)
  readonly property real nameX: Style.space(34)
  readonly property real effectX: Style.space(124)
  readonly property real lineHeight: Style.space(30)

  implicitHeight: note !== "" ? lineHeight + Style.space(14) : lineHeight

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
    color: row.active || row.iconAccent ? row.root.accent : row.root.dim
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
    width: Math.max(0, (row.showArmed ? row.width - row.pad : stateRow.x - Style.space(12)) - x)
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: row.showArmed ? row.armedNote : row.effect
    color: row.showArmed ? row.root.urgent : row.active ? row.root.fg : row.root.dim
    font.family: row.root.sansFamily
    font.pixelSize: row.root.typeSmall
  }

  // The state words, right-aligned: "active", "risky · ✓ 2 min short".
  Row {
    id: stateRow
    visible: !row.showArmed
    x: row.width - row.pad - width - (row.canDelete ? trash.width + Style.space(6) : 0)
    // The effect's font and size: on its line, on the name's baseline.
    y: effectText.y
    spacing: Style.space(5)
    Repeater {
      model: row.deleteArmed ? 1 : row.stateParts ? row.stateParts.length : 0
      Text {
        required property int index
        readonly property var part: row.deleteArmed ? { text: row.deleteNote, kind: "fault" }
          : row.stateParts[index] || { text: "", kind: "" }
        textFormat: Text.PlainText
        text: String(part.text)
        color: part.kind === "active" ? row.root.accent : part.kind === "fault" ? row.root.urgent
          : part.kind === "todo" ? row.root.attention
          : part.text === "·" ? row.root.dim2 : row.root.dim
        font.family: row.root.sansFamily
        font.pixelSize: row.root.typeSmall
        font.weight: part.kind === "active" ? Font.DemiBold : Font.Normal
      }
    }
  }

  // The active row's second line: its Keep window, or the limits it
  // leaves until reboot.
  Text {
    visible: row.note !== ""
    x: effectText.x
    y: row.lineHeight - Style.space(6)
    width: row.width - x - row.pad
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: row.note
    color: row.noteHot ? row.root.accent : row.root.dim2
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
    id: tip
    visible: row.tipShown !== "" && (mouse.containsMouse || row.hasCursor)
    delay: 400
    // Under the row, from the effect's column (the caveat sits where the
    // active row's note would), inside the row's width.
    x: Math.max(0, Math.min(row.effectX - Style.space(8), row.width - implicitWidth))
    y: row.height + Style.space(2)
    contentItem: Text {
      width: Math.min(implicitWidth, row.width - tip.leftPadding - tip.rightPadding)
      wrapMode: Text.Wrap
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

  // The trash button, over the row's own click area.
  Item {
    id: trash
    visible: row.canDelete
    function keyActivate() { row.deleteClicked() }
    anchors.right: parent.right
    anchors.rightMargin: Style.space(4)
    y: Math.round((row.lineHeight - height) / 2)
    width: Style.space(24)
    height: Style.space(24)
    Rectangle {
      anchors.fill: parent
      radius: Style.cornerRadius * 0.6
      color: trashMouse.containsMouse ? row.root.hoverFill : "transparent"
    }
    CursorRing { visible: row.deleteCursor; baseRadius: Style.cornerRadius * 0.6; foreground: row.root.fg; accent: row.root.accent }
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: String.fromCodePoint(0xF0A7A)
      color: row.deleteArmed ? row.root.urgent : trashMouse.containsMouse ? row.root.fg : row.root.dim
      font.family: row.root.fontFamily
      font.pixelSize: row.root.typeBody
    }
    MouseArea {
      id: trashMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: row.deleteClicked()
      Ui.PanelToolTip {
        visible: row.deleteTip !== "" && trashMouse.containsMouse
        delay: 400
        text: row.deleteTip
        width: Math.min(implicitWidth, Style.space(320))
      }
    }
  }
}
