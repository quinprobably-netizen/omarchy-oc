import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// One tile per physical core, the tiers apart:
//
//   Zen 4            Zen 4c              a tiny dim caption per tier on a
//   ┌────┐┌────┐    ┌────┐┌────┐ …       hybrid part (Model.coreGroups:
//   │C0 ★││C4  │    │C1  ││C2  │         Zen 4 first, then Zen 4c, a small
//   │ −20││ −5 │    │ −5 ││ −5 │         gap between); one plain run of
//   │4957 MHz ✓│    │ …  ││ …  │         tiles otherwise
//
//   C0 ★                core number (★: a firmware-preferred core, from
//                       `best`); on a hybrid part the Zen 4 ids are also
//                       bold foreground, the Zen 4c ids plain dim, and the
//                       tile's tooltip names the tier
//        −20            Curve Optimizer offset, printed (accent: per-core
//                       override or staged; "±0" dimmed at stock; urgent
//                       past −30, outside the BIOS range)
//     4957 MHz ✓        the core's clock now, and a verdict when there is one
//                       (never elided: a tile too narrow drops the unit,
//                       "3708 3✗")
//
// `tiles` is Model.coreTiles() output ({core, tier, co, override, staged,
// mhz, test, errors}); `mhz` may be null (the clock line is then empty). A
// verdict comes only from a per-core result: ✓ after the clock for a pass,
// "3✗" and an urgent strip along the bottom for a failure. A live test
// (the Test page) sets `test`
// "run" for a core under load (accent strip, "…") and `errors` for the
// count on a failed one ("3✗"). Tapping a tile emits `tapped(core)`;
// `selected` outlines that core in the accent, as a staged or overridden
// core is; every other tile has a faint foreground outline. `order` is the
// core ids in the grid's reading order, for a page's ←/→.
//
// Up to 8 tiles sit on one line, the tiers side by side; more, and each
// tier takes its own rows of up to 8.
//
// A results-only grid (the Test page while a run shows): `showClock:
// false` puts the tile's `verdictText` (the page's word for its state) on
// the third line instead of the clock, and `interactive: false` drops the
// hover fill, the pointer and the tap. A tile with `reached: false` (the
// Curve Optimizer search has not got to that core) keeps its figure dim.
Item {
  id: grid

  property var tiles: []
  property int selected: -1
  property bool hasDense: true
  property bool showClock: true
  property bool interactive: true
  // Core ids the firmware prefers (Model.bestCores): a small ★ after the
  // core number. Empty: no marks.
  property var best: []
  // Core ids whose last write was refused: an urgent outline.
  property var failed: []
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property color urgent: Phos.fault
  property color okColor: accent
  // Lines the results-only grid keeps for each tile's verdict: 2 puts a
  // tile's `verdictSub` (the loaded core's clock) under its word, and
  // every tile reserves the line.
  property int verdictLines: 1
  property string fontFamily: Commons.Style.font.family
  // The tier captions' face (root.sansFamily on an A+B page).
  property string sansFamily: Tokens.SANS_FAMILY

  FontMetrics { id: lineMetrics; font.family: grid.fontFamily; font.pixelSize: Commons.Style.font.caption }

  signal tapped(int core)

  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property var groups: Model.coreGroups(tiles, hasDense)
  readonly property bool labelled: groups.length > 1
  readonly property var order: {
    var out = []
    for (var g = 0; g < groups.length; g++)
      for (var i = 0; i < groups[g].tiles.length; i++) out.push(groups[g].tiles[i].core)
    return out
  }
  readonly property int count: order.length
  readonly property bool oneLine: count <= 8
  readonly property int perRow: oneLine ? Math.max(1, count) : 8
  readonly property real columnSpacing: Commons.Style.space(5)
  readonly property real rowSpacing: Commons.Style.space(5)
  // The space between the tiers: a little more than between two tiles.
  readonly property real tierGap: Commons.Style.space(14)
  readonly property real cell: oneLine
    ? Math.max(0, width - columnSpacing * Math.max(0, count - groups.length) - tierGap * Math.max(0, groups.length - 1)) / Math.max(1, count)
    : Math.max(0, width - columnSpacing * (perRow - 1)) / perRow

  implicitHeight: layout.implicitHeight
  // Disabled (no SMU): dimmed like the other controls, not just deaf.
  opacity: enabled ? 1 : 0.45

  Grid {
    id: layout
    width: parent.width
    columns: grid.oneLine ? Math.max(1, grid.groups.length) : 1
    columnSpacing: grid.tierGap
    rowSpacing: Commons.Style.space(8)

    Repeater {
      model: grid.groups

      Column {
        id: group
        required property var modelData
        spacing: Commons.Style.space(3)

        // "Zen 4" / "Zen 4c": tiny and dim, over its tiles.
        Text {
          visible: grid.labelled
          textFormat: Text.PlainText
          text: String(group.modelData.label)
          color: Qt.rgba(grid.dim.r, grid.dim.g, grid.dim.b, 0.85)
          font.family: grid.sansFamily
          font.pixelSize: Commons.Style.font.caption
        }

        Grid {
          columns: Math.max(1, Math.min(grid.perRow, group.modelData.tiles.length))
          columnSpacing: grid.columnSpacing
          rowSpacing: grid.rowSpacing

          Repeater {
            model: group.modelData.tiles

            Rectangle {
              id: tile
              required property var modelData
              readonly property bool on: modelData.core === grid.selected
              readonly property bool marked: !!modelData.override || !!modelData.staged
              readonly property bool beyond: Model.coBeyondBios(modelData.co)
              readonly property color verdict: modelData.test === "pass" ? grid.okColor : modelData.test === "run" ? grid.accent : grid.urgent
              readonly property var tier: Model.coreTier(modelData.tier, grid.hasDense)
              readonly property bool best: !!grid.best && grid.best.indexOf(modelData.core) >= 0
              readonly property bool refused: !!grid.failed && grid.failed.indexOf(modelData.core) >= 0

              width: grid.cell
              implicitHeight: col.implicitHeight + Commons.Style.space(10)
              color: tile.on ? Commons.Style.selectedFillFor(grid.foreground, grid.accent)
                : area.containsMouse && grid.interactive ? Qt.rgba(grid.foreground.r, grid.foreground.g, grid.foreground.b, Tokens.HOVER_FILL)
                : Qt.rgba(grid.foreground.r, grid.foreground.g, grid.foreground.b, Tokens.REST_FILL)
              scale: area.pressed ? Tokens.PRESS_SCALE : 1
              // Every tile has a faint outline. The accent is state: the selected
              // core in full, a staged or overridden one fainter, so the change
              // shows at the core before Apply.
              border.width: 1
              border.color: tile.refused ? grid.urgent
                : tile.on ? grid.accent
                : tile.marked ? Qt.rgba(grid.accent.r, grid.accent.g, grid.accent.b, 0.5)
                : Qt.rgba(grid.foreground.r, grid.foreground.g, grid.foreground.b, 0.12)
              clip: true

              Behavior on color { ColorAnimation { duration: Commons.Style.duration(120) } }

              Column {
                id: col
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: Commons.Style.space(4)
                anchors.leftMargin: Commons.Style.space(5)
                anchors.rightMargin: Commons.Style.space(4)
                spacing: Commons.Style.space(1)

                // The core id; bold on a hybrid part's Zen 4 cores.
                Text {
                  width: parent.width
                  elide: Text.ElideRight
                  textFormat: Text.PlainText
                  text: "C" + tile.modelData.core + (tile.best ? " ★" : "")
                  color: tile.tier.strong ? grid.foreground : grid.dim
                  font.family: grid.fontFamily
                  font.pixelSize: Commons.Style.font.caption
                  font.bold: tile.tier.strong
                }

                // The offset, printed: no meter under it.
                Text {
                  width: parent.width
                  horizontalAlignment: Text.AlignHCenter
                  textFormat: Text.PlainText
                  text: Model.fmtCo(tile.modelData.co)
                  // Stock ("±0") sits back; a set value stands out, a marked one in
                  // accent; past the BIOS range is urgent whatever else it is. A
                  // core the Curve Optimizer search has not reached yet
                  // (`reached: false`, lib/optimize.js tiles) stays dim: its
                  // figure is not a finding yet.
                  color: tile.beyond ? grid.urgent : tile.marked ? grid.accent
                    : tile.modelData.reached === false || Model.num(tile.modelData.co) === 0 ? grid.dim : grid.foreground
                  font.family: grid.fontFamily
                  font.pixelSize: Commons.Style.font.subtitle
                  font.bold: true
                }

                // The clock (or the verdict word). A results-only grid may
                // keep a second line for the loaded core's clock
                // (`verdictLines`): every tile reserves it, so the rows do not
                // jump as the phases move on. The slot is the reserved
                // height; the text inside sizes itself (a height bound on a
                // wrapping Text loops through its own layout). Centred, it
                // takes the tile's width less 2 px a side (the core id keeps
                // the column's inset): a ~70 px tile then holds "4957 MHz ✓"
                // and "failed −15" whole.
                Item {
                  x: -Commons.Style.space(3)
                  width: parent.width + Commons.Style.space(3) + Commons.Style.space(2)
                  height: grid.verdictLines > 1 && !grid.showClock
                    ? Math.ceil(lineMetrics.lineSpacing * grid.verdictLines) + 2
                    : lineText.implicitHeight

                  Text {
                    id: lineText
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    maximumLineCount: grid.showClock ? 1 : Math.max(1, grid.verdictLines)
                    // Two kept lines wrap at their "\n": eliding a one-line layout would
                    // cut the text at the break ("testing…").
                    wrapMode: !grid.showClock && grid.verdictLines > 1 ? Text.Wrap : Text.NoWrap
                    textFormat: Text.PlainText
                    text: {
                      var n = tile.modelData.errors > 0 ? String(tile.modelData.errors) : ""
                      var v = tile.modelData.test === "pass" ? "✓" : tile.modelData.test === "fail" ? n + "✗" : tile.modelData.test === "run" ? "…" : ""
                      // "testing · 5100 MHz": on two lines when the grid keeps two.
                      var word = tile.modelData.verdictText !== undefined ? String(tile.modelData.verdictText) : v
                      var sub = tile.modelData.verdictSub ? String(tile.modelData.verdictSub) : ""
                      if (!grid.showClock) return sub === "" ? word : word + (grid.verdictLines > 1 ? "\n" : " · ") + sub
                      var clock = Model.fmtMhz(tile.modelData.mhz)
                      var full = [clock, v].filter(function(s) { return s !== "" }).join(" ")
                      // The verdict is never elided: on a tile too narrow
                      // for "3708 MHz 3✗" the unit goes first ("3708 3✗").
                      void (lineMetrics.height + width)
                      if (v === "" || lineMetrics.advanceWidth(full) <= width) return full
                      return [clock.replace(/\s*MHz$/, ""), v].filter(function(s) { return s !== "" }).join(" ")
                    }
                    color: tile.modelData.test === "fail" ? grid.urgent : grid.dim
                    font.family: grid.fontFamily
                    font.pixelSize: Commons.Style.font.caption
                  }
                }
              }

              Rectangle {
                // A run (accent) or a failure (urgent) along the bottom; a pass
                // is the ✓ alone (an accent strip would read as a selection).
                visible: tile.modelData.test === "run" || tile.modelData.test === "fail"
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Math.max(2, Commons.Style.space(2))
                color: tile.verdict
              }

              MouseArea {
                id: area
                anchors.fill: parent
                enabled: grid.enabled && grid.interactive
                hoverEnabled: grid.interactive
                cursorShape: grid.interactive ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: grid.tapped(tile.modelData.core)
              }
              // The tier in words ("Zen 4c core"), whatever the grid's mode.
              HoverHandler { id: tierHover }
              LazyTip {
                shown: tierHover.hovered && tile.tier.tip !== ""
                delay: 600
                text: tile.tier.tip
                maxWidth: Commons.Style.space(320)
              }
            }
          }
        }
      }
    }
  }
}
