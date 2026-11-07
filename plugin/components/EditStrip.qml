import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import "../Model.js" as Model
import "../lib/cpu.js" as CpuLib
import "../lib/tokens.js" as Tokens

// Where an edit on this page goes, said plainly in one subtitle line (the
// page header's second line: PageHeader `editNote: true` shows it; no box):
//
//   Perf is active · editing saves a copy as Custom          (a built-in)
//   co-test is active · edits save to it · 󰄬 kept and tested 7 h ago
//
// Profiles by their display label (Model.profileLabel, the owner's own as
// typed) in fg: the active one, and while it is a built-in the copy an
// edit makes (Model.editNote's rule: the first edit forks it into Custom);
// the words between them in the caption's dim. For a profile of the
// user's own, after a "·", what is known about it (lib/cpu.js editStrip):
// fg with a ✓ when its tests passed, urgent with a ✗ when one failed, dim
// otherwise. Nothing more for a built-in. One line always: past the width
// the names elide first (to their share of the room), then the verdict.
// `shown` is false without a status or an active profile the status lists.
//
//   root   required: the panel (colours, type, status, active, strings)
Item {
  id: strip

  required property var root
  readonly property var strings: root.strings
  readonly property var view: CpuLib.editStrip(root.status, root.active, {
    keptTested: strings.t("cpu.strip.kept_tested"),
    tested: strings.t("cpu.strip.tested"), failed: strings.t("cpu.strip.failed"),
    kept: strings.t("cpu.strip.kept"), unkept: strings.t("cpu.strip.unkept"), untested: strings.t("cpu.strip.untested"),
    perCoreUntested: strings.t("cpu.strip.percore_untested")
  }, Model.profileLabel, Model.perCoreUntested)
  readonly property bool shown: root.alive && view !== null
  readonly property string verdictState: view ? view.state : ""
  readonly property color tone: verdictState === "pass" ? root.okColor : verdictState === "fail" ? root.urgent : root.dim
  readonly property bool forks: !!view && view.fork
  readonly property bool hasVerdict: !!view && view.verdict !== ""
  // The sentence in parts, the names apart (lib/cpu.js stripParts).
  readonly property var sentence: view ? CpuLib.stripParts(strings.t(forks ? "cpu.strip.fork" : "cpu.strip.own"),
    view.active, view.target) : []

  FontMetrics { id: wordMetrics; font.family: strip.root.sansFamily; font.pixelSize: strip.root.typeSmall }
  FontMetrics { id: nameMetrics; font.family: strip.root.sansFamily; font.pixelSize: strip.root.typeSmall; font.weight: Font.Medium }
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
  readonly property int nameCount: {
    var n = 0
    for (var i = 0; i < sentence.length; i++) if (sentence[i].name) n++
    return n
  }
  // The verdict's natural width with its "·" and mark.
  readonly property real verdictNatural: hasVerdict
    ? Style.space(6) * 2 + sepText.implicitWidth + (verdictState !== "" ? markText.implicitWidth + verdictRow.spacing : 0)
      + verdictLine.naturalWidth : 0
  // What a profile name may take before it elides: the room after the
  // words and the verdict, split between the names. The names come first:
  // the verdict gives way (elides) down to `verdictMin` before they do.
  readonly property real verdictMin: hasVerdict ? Math.min(verdictNatural, Style.space(90)) : 0
  readonly property real nameRoom: nameCount === 0 ? 0
    : Math.max(Style.space(40), (strip.width - strip.wordsWidth - strip.verdictMin) / nameCount)

  implicitHeight: wordMetrics.height

  HoverHandler { id: hover }
  Controls.ToolTip.visible: hover.hovered && strip.visible
  Controls.ToolTip.delay: 600
  Controls.ToolTip.text: strings.t("cpu.strip.tip")

  // "Perf is active · editing saves a copy as Custom": the names fg
  // (eliding past their share of the row), the words between them as they
  // are (their spaces included, so the row has no gap).
  Row {
    id: sentenceRow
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
        color: part.modelData.name ? strip.root.fg : strip.root.dim
        font.family: strip.root.sansFamily
        font.pixelSize: strip.root.typeSmall
        font.weight: part.modelData.name ? Font.Medium : Font.Normal
      }
    }
  }
  // " · 󰄬 kept and tested 3 h ago": the figure mono, the words sans; it
  // elides once the names are as short as they go.
  Text {
    id: sepText
    visible: strip.hasVerdict
    x: sentenceRow.width + Style.space(6)
    textFormat: Text.PlainText
    text: "·"
    color: strip.root.dim
    font.family: strip.root.sansFamily
    font.pixelSize: strip.root.typeSmall
  }
  Row {
    id: verdictRow
    visible: strip.hasVerdict
    x: sepText.x + sepText.implicitWidth + Style.space(6)
    spacing: Style.space(4)
    Text {
      id: markText
      visible: strip.verdictState !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      // 󰄬 passed, 󰅖 failed.
      text: strip.verdictState === "fail" ? "󰅖" : "󰄬"
      color: strip.tone
      font.family: strip.root.fontFamily
      font.pixelSize: strip.root.typeSmall
    }
    Segments {
      id: verdictLine
      anchors.verticalCenter: parent.verticalCenter
      root: strip.root
      size: strip.root.typeSmall
      maxWidth: Math.max(0, strip.width - verdictRow.x - (markText.visible ? markText.implicitWidth + verdictRow.spacing : 0))
      parts: Tokens.parts(strip.view ? strip.view.verdict : "")
      wordColor: strip.tone
      numberColor: strip.tone
    }
  }
}
