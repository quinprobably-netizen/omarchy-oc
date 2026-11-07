import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import "../Model.js" as Model
import "../lib/cpu.js" as CpuLib
import "../lib/tokens.js" as Tokens

// The state, said plainly, under the page header (the A+B mockup's
// strip): which profile is active and where an edit goes.
//
//   󰒓  co-test is active · edits save to it      ✓ kept and tested 7 h ago
//   󰒓  Perf is active · editing saves a copy as Custom    (a built-in)
//
// Profiles by their display label (Model.profileLabel, the owner's own as
// typed), in semibold: the active one, and while it is a built-in the copy
// an edit makes (Model.editNote's rule: the first edit forks it into
// Custom); on the right, for a profile of the user's own, what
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
  // The sentence in parts, the names apart (lib/cpu.js stripParts).
  readonly property var sentence: view ? CpuLib.stripParts(strings.t(forks ? "cpu.strip.fork" : "cpu.strip.own"),
    view.active, view.target) : []
  // The sentence's natural width (names unelided), to decide whether the
  // verdict fits beside it; when it does not, the verdict goes under the
  // sentence (`stacked`) rather than either being cut.
  FontMetrics { id: wordMetrics; font.family: strip.root.sansFamily; font.pixelSize: strip.root.typeSmall }
  FontMetrics { id: nameMetrics; font.family: strip.root.sansFamily; font.pixelSize: strip.root.typeSmall; font.weight: Font.DemiBold }
  readonly property real wordsWidth: {
    void wordMetrics.height
    var w = 0
    for (var i = 0; i < sentence.length; i++) if (!sentence[i].name) w += wordMetrics.advanceWidth(sentence[i].text)
    return w
  }
  readonly property real namesWidth: {
    void nameMetrics.height
    var w = 0
    for (var i = 0; i < sentence.length; i++) if (sentence[i].name) w += nameMetrics.advanceWidth(sentence[i].text)
    return w
  }
  readonly property real sentenceX: leftRow.x + gear.width + leftRow.spacing
  readonly property bool stacked: rightRow.visible
    && strip.sentenceX + strip.wordsWidth + strip.namesWidth + Style.space(24) + rightRow.implicitWidth > strip.width
  // What a profile name may take before it elides: the row's room after
  // the icon and the words (and the verdict beside it), split between the
  // two names.
  readonly property real nameRoom: Math.max(Style.space(40), (strip.width - strip.sentenceX - Style.space(12) - strip.wordsWidth
    - (rightRow.visible && !strip.stacked ? rightRow.implicitWidth + Style.space(12) : 0)) / (strip.forks ? 2 : 1))

  visible: root.alive && view !== null
  implicitHeight: strip.stacked ? leftRow.height + rightRow.height + Style.space(19) : Style.space(36)
  radius: Style.cornerRadius
  color: root.wellFill

  HoverHandler { id: hover }
  Controls.ToolTip.visible: hover.hovered
  Controls.ToolTip.delay: 600
  Controls.ToolTip.text: strings.t("cpu.strip.tip")

  Row {
    id: leftRow
    x: Style.space(12)
    y: strip.stacked ? Style.space(8) : Math.round((strip.height - leftRow.height) / 2)
    spacing: Style.space(6)
    Text {
      id: gear
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      // 󰒓 (Nerd Font), the profile tiles' "other" glyph; dim: the accent
      // is for state.
      text: "󰒓"
      color: strip.root.dim
      font.family: strip.root.fontFamily
      font.pixelSize: strip.root.typeBody
    }
    // "Perf is active · editing saves a copy as Custom": the names fg and
    // semibold (eliding past their share of the row), the words between
    // them as they are (their spaces included, so the row has no gap).
    Row {
      anchors.verticalCenter: parent.verticalCenter
      spacing: 0
      Repeater {
        model: strip.sentence
        Text {
          id: part
          required property var modelData
          width: part.modelData.name ? Math.min(part.implicitWidth, strip.nameRoom) : part.implicitWidth
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: part.modelData.text
          color: part.modelData.name ? strip.root.fg : strip.leadColor
          font.family: strip.root.sansFamily
          font.pixelSize: strip.root.typeSmall
          font.weight: part.modelData.name ? Font.DemiBold : Font.Normal
        }
      }
    }
  }
  Row {
    id: rightRow
    visible: !!strip.view && strip.view.verdict !== ""
    // Beside the sentence at the right, or under it, aligned with its
    // first word.
    x: strip.stacked ? strip.sentenceX : strip.width - Style.space(12) - rightRow.width
    y: strip.stacked ? leftRow.y + leftRow.height + Style.space(3) : Math.round((strip.height - rightRow.height) / 2)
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
