import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import "../Model.js" as Model
import "../lib/cpu.js" as CpuLib
import "../lib/tokens.js" as Tokens

// Where an edit on a tuning page goes, under the page header (the A+B
// mockup's strip):
//
//   󰒓  Editing Co-test                         ✓ kept and tested 7 h ago
//   󰒓  Editing Perf saves as Custom            (a built-in is active)
//
// Profiles by their display label (Model.profileLabel), capitalised: the
// active one, and while it is a built-in "saves as Custom" (Model.editNote's
// rule: the first edit forks it); on the right, for a profile of the user's own, what
// is known about it (lib/cpu.js editStrip): normal text with a ✓ when its
// tests passed, urgent when one failed, dim otherwise. Nothing on the right
// for a built-in. Hidden without a status or an active profile the status
// lists.
//
//   root   required: the panel (colours, type, status, active, strings)
Rectangle {
  id: strip

  required property var root
  readonly property var strings: root.strings
  readonly property var view: CpuLib.editStrip(root.status, root.active, {
    keptTested: strings.t("cpu.strip.kept_tested"),
    tested: strings.t("cpu.strip.tested"), failed: strings.t("cpu.strip.failed"),
    kept: strings.t("cpu.strip.kept"), unkept: strings.t("cpu.strip.unkept"), untested: strings.t("cpu.strip.untested"),
    allCore: strings.t("cpu.strip.allcore"), perCoreUntested: strings.t("cpu.strip.percore_untested")
  }, Model.profileLabel, Model.perCoreUntested)
  readonly property string verdictState: view ? view.state : ""
  readonly property color tone: verdictState === "pass" ? root.okColor : verdictState === "fail" ? root.urgent : root.dim
  readonly property int noteSize: Math.max(Style.font.caption, root.typeSmall - 1)
  readonly property bool forks: !!view && view.fork
  readonly property color leadColor: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.78)
  // What a profile name may take before it elides: the row's room after
  // the icon, the words and the verdict, split between the two names.
  readonly property real nameRoom: Math.max(Style.space(40), (width - leftRow.x - Style.space(120)
    - (rightRow.visible ? rightRow.width : 0)) / (forks ? 2 : 1))

  visible: root.alive && view !== null
  implicitHeight: Style.space(36)
  radius: Style.cornerRadius
  color: root.wellFill

  HoverHandler { id: hover }
  Controls.ToolTip.visible: hover.hovered
  Controls.ToolTip.delay: 600
  Controls.ToolTip.text: strings.t("cpu.strip.tip")

  Row {
    id: leftRow
    x: Style.space(12)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(6)
    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      // 󰒓 (Nerd Font), the profile tiles' "other" glyph; dim: the accent
      // is for state.
      text: "󰒓"
      color: strip.root.dim
      font.family: strip.root.fontFamily
      font.pixelSize: strip.root.typeBody
    }
    Text {
      id: lead
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: strip.strings.t("cpu.strip.editing")
      color: strip.leadColor
      font.family: strip.root.sansFamily
      font.pixelSize: strip.root.typeSmall
    }
    Text {
      anchors.baseline: lead.baseline
      width: Math.min(implicitWidth, strip.nameRoom)
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: strip.view ? strip.view.active : ""
      color: strip.root.fg
      font.family: strip.root.sansFamily
      font.pixelSize: strip.root.typeSmall
      font.weight: Font.DemiBold
    }
    Text {
      id: savesAs
      visible: strip.forks
      anchors.baseline: lead.baseline
      textFormat: Text.PlainText
      text: strip.strings.t("cpu.strip.saves_as")
      color: strip.leadColor
      font.family: strip.root.sansFamily
      font.pixelSize: strip.root.typeSmall
    }
    Text {
      visible: strip.forks
      anchors.baseline: lead.baseline
      width: Math.min(implicitWidth, strip.nameRoom)
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: strip.view ? strip.view.target : ""
      color: strip.root.fg
      font.family: strip.root.sansFamily
      font.pixelSize: strip.root.typeSmall
      font.weight: Font.DemiBold
    }
  }
  Row {
    id: rightRow
    visible: !!strip.view && strip.view.verdict !== ""
    anchors.right: parent.right
    anchors.rightMargin: Style.space(12)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(5)
    Text {
      visible: strip.verdictState !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      // 󰄬 passed, 󰅖 failed.
      text: strip.verdictState === "fail" ? "󰅖" : "󰄬"
      color: strip.tone
      font.family: strip.root.fontFamily
      font.pixelSize: strip.root.typeSmall
    }
    // "kept and tested 3 h ago": the figure mono, the words sans.
    Segments {
      anchors.verticalCenter: parent.verticalCenter
      root: strip.root
      size: strip.noteSize
      parts: Tokens.parts(strip.view ? strip.view.verdict : "")
      wordColor: strip.tone
      numberColor: strip.tone
    }
  }
}
