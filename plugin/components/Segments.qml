pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// One line of mixed text on one baseline: words in the sans
// (root.sansFamily), figures in the bar's mono (root.fontFamily). The A+B
// type rule in one place, for a Section's summary, the page header's
// figure, a Home readout ("52 °C  19 W  5273 MHz").
//
//   parts      [[text, kind], …] or [{text, kind}, …]; kinds (lib/tokens.js):
//              w word, dim · f word, fg · n figure, fg mono · a accent (state)
//              · h hint, fainter dim · u urgent. Tokens.parts("max 5273 MHz")
//              splits a plain string: figures n, the words between w.
//   size       pixel size, root.typeBody by default
//   maxWidth   ≥ 0: past it the longest word part elides (figures never do)
//   wordColor / numberColor / hintColor   override a kind's colour (a
//              hovered row brightens its words to fg)
// Parts sit one space apart; for a wider gap between groups ("52 °C   19 W")
// lead a part with spaces (["  19", "n"]). The row's baselineOffset is the
// text baseline, so `anchors.baseline: label.baseline` aligns it.
Row {
  id: seg

  required property var root
  property var parts: []
  property real size: root.typeBody
  property real maxWidth: -1
  property color wordColor: root.dim
  property color numberColor: root.fg
  property color hintColor: root.dim2

  readonly property var items: Tokens.normalize(parts)

  spacing: Math.max(2, Math.round(size * 0.33))

  FontMetrics { id: sansM; font.family: seg.root.sansFamily; font.pixelSize: seg.size }
  FontMetrics { id: monoM; font.family: seg.root.fontFamily; font.pixelSize: seg.size; font.weight: Font.Medium }
  // Every part's top sits so the baselines meet; the row's own baseline is
  // theirs, so `anchors.baseline` lines it up with a label.
  readonly property real ascent: Math.max(sansM.ascent, monoM.ascent)
  baselineOffset: ascent

  // Natural widths, for the elision past maxWidth.
  readonly property var widths: {
    var w = []
    // advanceWidth() is a call: read the sizes so a font change re-measures.
    void (seg.size + sansM.height + monoM.height)
    for (var i = 0; i < items.length; i++)
      w.push(Tokens.partMono(items[i]) ? monoM.advanceWidth(items[i].text) : sansM.advanceWidth(items[i].text))
    return w
  }
  readonly property real naturalWidth: {
    var t = 0
    for (var i = 0; i < widths.length; i++) t += widths[i]
    return t + Math.max(0, widths.length - 1) * spacing
  }
  readonly property real overflow: maxWidth >= 0 ? Math.max(0, naturalWidth - maxWidth) : 0
  readonly property int shrinkIndex: {
    if (overflow <= 0) return -1
    var best = -1
    for (var i = 0; i < items.length; i++) {
      if (Tokens.partMono(items[i])) continue
      if (best < 0 || widths[i] > widths[best]) best = i
    }
    return best
  }

  function colorFor(kind) {
    if (kind === "n" || kind === "f") return numberColor
    if (kind === "a") return root.accent
    if (kind === "u") return root.urgent
    if (kind === "h") return hintColor
    return wordColor
  }

  Repeater {
    model: seg.items
    Text {
      id: partText
      required property var modelData
      required property int index
      readonly property bool mono: Tokens.partMono(modelData)
      y: seg.ascent - (partText.mono ? monoM.ascent : sansM.ascent)
      width: partText.index === seg.shrinkIndex ? Math.max(0, partText.implicitWidth - seg.overflow) : partText.implicitWidth
      elide: partText.index === seg.shrinkIndex ? Text.ElideRight : Text.ElideNone
      textFormat: Text.PlainText
      text: partText.modelData.text
      color: seg.colorFor(partText.modelData.kind)
      font.family: partText.mono ? seg.root.fontFamily : seg.root.sansFamily
      font.pixelSize: seg.size
      font.weight: partText.mono && (partText.modelData.kind === "n" || partText.modelData.kind === "a") ? Font.Medium : Font.Normal
    }
  }
}
