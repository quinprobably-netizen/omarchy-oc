import QtQuick
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/cpu.js" as CpuLib
import "../lib/tokens.js" as Tokens

// The CPU and GPU pages' subtitle, one line under the title: the part,
// what is active and where an edit goes (lib/cpu.js headerNote):
//
//   Ryzen 5 8500G · Perf active · edits save a copy as Custom
//   Ryzen 5 8500G · Custom active · Perf + 1 change
//   Ryzen 5 8500G · Perf active · 1 change waiting for Apply
//   Ryzen 5 8500G · co-test active · edits save to it · 󰄬 kept and tested 7 h ago
//
// The words dim, profile names fg, the panel's Custom (off a built-in) and
// a staged count in the accent; for the owner's own profile the verdict
// after a "·" (fg with a ✓ when its tests passed, urgent with a ✗ when one
// failed, dim otherwise). One line always: past the width the part's name
// goes, then the verdict's time, then the verdict and the profile's name
// elide. `shown` is false without a status or an active profile the status
// lists.
//
//   root          required: the panel (colours, type, status, active, strings)
//   lead          the part ("Ryzen 5 8500G"), first, dim; "" for none
//   stagedCount   changes waiting for Apply (root.staged by default)
Item {
  id: strip

  required property var root
  property string lead: ""
  property int stagedCount: Model.stagedCount(root.staged)
  readonly property var strings: root.strings
  readonly property var view: CpuLib.headerNote(root.status, root.active, stagedCount, {
    active: strings.t("cpu.note.active"), fork: strings.t("cpu.note.fork"), own: strings.t("cpu.note.own"),
    derived: strings.t("cpu.note.derived"), same: strings.t("cpu.note.same"),
    change: function(n) { return strings.tn("cpu.note.change", n).arg(n) },
    waiting: function(n) { return strings.tn("cpu.note.waiting", n).arg(n) },
    verdicts: {
      keptTested: strings.t("cpu.strip.kept_tested"),
      tested: strings.t("cpu.strip.tested"), failed: strings.t("cpu.strip.failed"),
      kept: strings.t("cpu.strip.kept"), unkept: strings.t("cpu.strip.unkept"), untested: strings.t("cpu.strip.untested"),
      perCoreUntested: strings.t("cpu.strip.percore_untested")
    }
  }, Model.profileLabel, Model.perCoreUntested)
  readonly property bool shown: root.alive && view !== null
  readonly property string verdictState: view ? view.state : ""
  readonly property color tone: verdictState === "pass" ? root.okColor : verdictState === "fail" ? root.urgent : root.dim
  readonly property bool hasVerdict: verdictParts.length > 0 && excess === 0
  // The sentence: the lead, then the note's parts.
  readonly property var note: view ? view.parts : []
  readonly property var leadParts: [{ text: lead, kind: "lead" }, { text: " · ", kind: "w" }]
  readonly property var sentence: leadShown ? leadParts.concat(note) : note

  implicitHeight: wordMetrics.height
  FontMetrics { id: wordMetrics; font.family: strip.root.sansFamily; font.pixelSize: strip.root.typeSmall }
  FontMetrics { id: nameMetrics; font.family: strip.root.sansFamily; font.pixelSize: strip.root.typeSmall; font.weight: Font.Medium }
  // Everything but the lead, measured: the lead takes what is left.
  function widthOf(parts) {
    void (wordMetrics.height + nameMetrics.height)
    var w = 0
    for (var i = 0; i < parts.length; i++) {
      var p = parts[i]
      if (p.kind === "lead") continue
      w += (p.kind === "w" ? wordMetrics : nameMetrics).advanceWidth(p.text)
    }
    return w
  }
  readonly property real restWidth: widthOf(sentence)

  // The lead's least width, and how far the line is still too long with it.
  // Beside a verdict there is a lead only where both have the room.
  readonly property bool leadShown: lead !== "" && (verdictParts.length === 0
    || Commons.Style.space(40) + widthOf(leadParts.concat(note)) + verdictWidth <= width)
  readonly property real leadLeast: leadShown ? Commons.Style.space(40) : 0
  readonly property real excess: Math.max(0, leadLeast + restWidth - width)

  HoverHandler { id: hover }
  LazyTip {
    shown: hover.hovered && strip.visible
    delay: 600
    text: strings.t("cpu.strip.tip")
    maxWidth: Commons.Style.space(320)
  }

  Row {
    id: sentenceRow
    spacing: 0
    Repeater {
      model: strip.sentence
      Text {
        id: part
        required property var modelData
        required property int index
        // The lead gives way first when the line is too long.
        width: part.modelData.kind === "lead"
          ? Math.min(part.implicitWidth, Math.max(strip.leadLeast, strip.width - strip.restWidth - strip.verdictWidth))
          : part.modelData.kind === "name" ? Math.max(0, part.implicitWidth - strip.excess) : part.implicitWidth
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: part.modelData.text
        color: part.modelData.kind === "name" ? strip.root.fg : part.modelData.kind === "a" ? strip.root.accent : strip.root.dim
        font.family: strip.root.sansFamily
        font.pixelSize: strip.root.typeSmall
        font.weight: part.modelData.kind === "name" || (part.modelData.kind === "a" && part.index <= 2) ? Font.Medium : Font.Normal
      }
    }
  }
  // " · 󰄬 kept and tested 3 h ago": the figure mono, the words sans.
  readonly property var verdictParts: Tokens.parts(view ? view.verdict : "")
  readonly property real markWidth: verdictState !== "" ? markText.implicitWidth + verdictRow.spacing : 0
  readonly property real verdictWidth: verdictParts.length > 0 ? sepText.implicitWidth + Commons.Style.space(12) + markWidth + wholeVerdict.naturalWidth : 0
  Segments {
    id: wholeVerdict
    visible: false
    root: strip.root
    size: strip.root.typeSmall
    parts: strip.verdictParts
  }
  Text {
    id: sepText
    visible: strip.hasVerdict
    x: sentenceRow.width + Commons.Style.space(6)
    textFormat: Text.PlainText
    text: "·"
    color: strip.root.dim
    font.family: strip.root.sansFamily
    font.pixelSize: strip.root.typeSmall
  }
  Row {
    id: verdictRow
    visible: strip.hasVerdict
    x: sepText.x + sepText.implicitWidth + Commons.Style.space(6)
    spacing: Commons.Style.space(4)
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
      maxWidth: Math.max(0, strip.width - verdictRow.x - strip.markWidth)
      parts: strip.restWidth + strip.verdictWidth <= strip.width ? strip.verdictParts : strip.verdictParts.slice(0, 1)
      wordColor: strip.tone
      numberColor: strip.tone
    }
  }
}
