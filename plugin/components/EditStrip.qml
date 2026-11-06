import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import "../lib/cpu.js" as CpuLib

// Where an edit on a tuning page goes, under the page header (the A+B
// mockup's strip):
//
//   󰒓  Changes save to co-test                 󰄬 kept and tested 7 h ago
//
// The target is the active profile, or "custom" when the active one is a
// built-in (Model.editNote's rule: the first edit forks it); on the right
// what is known about that profile (lib/cpu.js editStrip): accent with a
// check when its tests passed, urgent when one failed, dim otherwise.
// Hidden without a status or an active profile the status lists.
//
//   root   required: the panel (colours, type, status, active, strings)
Rectangle {
  id: strip

  required property var root
  readonly property var strings: root.strings
  readonly property var view: CpuLib.editStrip(root.status, root.active, {
    fork: strings.t("cpu.strip.fork"), keptTested: strings.t("cpu.strip.kept_tested"),
    tested: strings.t("cpu.strip.tested"), failed: strings.t("cpu.strip.failed"),
    kept: strings.t("cpu.strip.kept"), unkept: strings.t("cpu.strip.unkept"), untested: strings.t("cpu.strip.untested")
  })
  readonly property string verdictState: view ? view.state : ""
  readonly property color tone: verdictState === "pass" ? root.accent : verdictState === "fail" ? root.urgent : root.dim
  readonly property int noteSize: Math.max(Style.font.caption, root.typeSmall - 1)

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
      // 󰒓 (Nerd Font), the profile tiles' "other" glyph.
      text: "󰒓"
      color: strip.root.accent
      font.family: strip.root.fontFamily
      font.pixelSize: strip.root.typeBody
    }
    Text {
      id: lead
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: strip.strings.t("cpu.strip.saves")
      color: Qt.rgba(strip.root.fg.r, strip.root.fg.g, strip.root.fg.b, 0.78)
      font.family: strip.root.sansFamily
      font.pixelSize: strip.root.typeSmall
    }
    Text {
      anchors.baseline: lead.baseline
      width: Math.max(0, Math.min(implicitWidth, strip.width - leftRow.x - lead.width - Style.space(40) - rightRow.width))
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
    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: strip.view ? strip.view.verdict : ""
      color: strip.tone
      font.family: strip.root.sansFamily
      font.pixelSize: strip.noteSize
    }
  }
}
