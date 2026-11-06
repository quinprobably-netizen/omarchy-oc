import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens

// One tile per physical core:
//
//   C0 ★    Zen 4       core number (★: a firmware-preferred core, from
//                       `best`), and a tier tag on the Zen 4 cores of a
//                       hybrid part (the Zen 4c cores carry none)
//        −20            Curve Optimizer offset (accent: per-core override
//                       or staged; "±0" dimmed at stock; urgent past −30,
//                       outside the BIOS range)
//     4957 MHz ✓        the core's clock now, and a verdict when there is one
//    [=====-----]       the clock as a meter over the driver ceiling
//
// `tiles` is Model.coreTiles() output ({core, tier, co, override, staged,
// mhz, test, errors}); `mhz` may be null (the clock line is then empty). A
// verdict comes only from a per-core result: a strip along the bottom
// (okColor passed, urgent failed). A live test (the Test page) sets `test`
// "run" for a core under load (accent strip, "…") and `errors` for the
// count on a failed one ("3✗"). Tapping a tile emits `tapped(core)`;
// `selected` outlines that core in the accent, as a staged or overridden
// core is; every other tile has a faint foreground outline.
//
// A results-only grid (the Test page while a run shows): `showClock:
// false` puts the tile's `verdictText` (the page's word for its state) on
// the third line instead of the clock, and `interactive: false` drops the
// hover fill, the pointer and the tap.
Grid {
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
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property color okColor: accent
  // Data marks: the clock meter at each tile's foot (the core's
  // clock over `ceilingMhz`, the driver ceiling; none without one or with
  // `showClock` off) and the small centred Curve Optimizer bar under a
  // non-zero offset (0 at the centre, −30 at the left end, +30 at the
  // right; Model.coBar).
  property color dataColor: accent
  property var ceilingMhz: null
  // Lines the results-only grid keeps for each tile's verdict: 2 puts a
  // tile's `verdictSub` (the loaded core's clock) under its word, and
  // every tile reserves the line.
  property int verdictLines: 1
  property string fontFamily: Style.font.family

  FontMetrics { id: lineMetrics; font.family: grid.fontFamily; font.pixelSize: Style.font.caption }

  signal tapped(int core)

  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property int perRow: Math.max(1, Math.min(8, tiles.length))

  columns: perRow
  columnSpacing: Style.space(5)
  rowSpacing: Style.space(5)
  // Disabled (no SMU): dimmed like the other controls, not just deaf.
  opacity: enabled ? 1 : 0.45
  readonly property real cell: (width - columnSpacing * (columns - 1)) / columns

  Repeater {
    model: grid.tiles

    Rectangle {
      id: tile
      required property var modelData
      readonly property bool on: modelData.core === grid.selected
      readonly property bool marked: !!modelData.override || !!modelData.staged
      readonly property bool beyond: Model.coBeyondBios(modelData.co)
      readonly property color verdict: modelData.test === "pass" ? grid.okColor : modelData.test === "run" ? grid.accent : grid.urgent
      readonly property string tier: Model.tierTag(modelData.tier, grid.hasDense)
      readonly property bool best: !!grid.best && grid.best.indexOf(modelData.core) >= 0
      readonly property bool refused: !!grid.failed && grid.failed.indexOf(modelData.core) >= 0

      width: grid.cell
      implicitHeight: col.implicitHeight + Style.space(10)
      radius: Style.cornerRadius
      color: tile.on ? Style.selectedFillFor(grid.foreground, grid.accent)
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

      Behavior on color { ColorAnimation { duration: Style.duration(120) } }

      Column {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: Style.space(4)
        anchors.leftMargin: Style.space(5)
        anchors.rightMargin: Style.space(4)
        spacing: Style.space(1)

        Item {
          width: parent.width
          height: Math.max(coreText.implicitHeight, tag.height)

          Text {
            id: coreText
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "C" + tile.modelData.core + (tile.best ? " ★" : "")
            color: grid.dim
            font.family: grid.fontFamily
            font.pixelSize: Style.font.caption
          }

          // The tier as a small tag, not a headline.
          Rectangle {
            id: tag
            visible: tile.tier !== ""
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(tagText.implicitWidth + Style.space(6), parent.width - coreText.implicitWidth - Style.space(3))
            height: tagText.implicitHeight + Style.space(1)
            radius: Style.space(3)
            color: Qt.rgba(grid.foreground.r, grid.foreground.g, grid.foreground.b, 0.08)

            Text {
              id: tagText
              anchors.centerIn: parent
              width: Math.min(implicitWidth, parent.width - Style.space(4))
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: tile.tier
              color: grid.dim
              font.family: grid.fontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }

        Text {
          id: coText
          width: parent.width
          horizontalAlignment: Text.AlignHCenter
          textFormat: Text.PlainText
          text: Model.fmtCo(tile.modelData.co)
          // Stock ("±0") sits back; a set value stands out, a marked one in
          // accent; past the BIOS range is urgent whatever else it is.
          color: tile.beyond ? grid.urgent : tile.marked ? grid.accent : Model.num(tile.modelData.co) === 0 ? grid.dim : grid.foreground
          font.family: grid.fontFamily
          font.pixelSize: Style.font.subtitle
          font.bold: true

          // The offset's size against the ±30 range, in the line's
          // descent (no extra row): a faint track with a tick at its
          // centre (0, so "±0" still shows a mark) and, from the centre,
          // the value's share, in the value's own colour.
          Item {
            id: coTrack
            readonly property var span: Model.coBar(tile.modelData.co)
            visible: Model.num(tile.modelData.co) !== null
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            width: Math.round(parent.width * 0.6)
            height: Math.max(2, Style.space(2))

            Rectangle {
              anchors.fill: parent
              color: Qt.rgba(grid.foreground.r, grid.foreground.g, grid.foreground.b, 0.1)
            }
            Rectangle {
              visible: coTrack.span !== null
              x: coTrack.span ? Math.round(coTrack.span.from * coTrack.width) : 0
              width: coTrack.span ? Math.max(1, Math.round((coTrack.span.to - coTrack.span.from) * coTrack.width)) : 0
              height: parent.height
              color: tile.beyond ? grid.urgent : tile.marked ? grid.accent : grid.dataColor
            }
            // The centre tick, a hair taller than the track.
            Rectangle {
              x: Math.round(coTrack.width / 2) - Math.floor(width / 2)
              anchors.verticalCenter: parent.verticalCenter
              width: 1
              height: parent.height + Style.space(2)
              color: Qt.rgba(grid.foreground.r, grid.foreground.g, grid.foreground.b, 0.45)
            }
          }
        }

        Text {
          width: parent.width
          // A results-only grid may keep a second line for the loaded
          // core's clock (`verdictLines`); every tile reserves it, so the
          // rows do not jump as the phases move on.
          height: grid.verdictLines > 1 && !grid.showClock ? Math.ceil(lineMetrics.lineSpacing * grid.verdictLines) : implicitHeight
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideRight
          maximumLineCount: grid.showClock ? 1 : Math.max(1, grid.verdictLines)
          textFormat: Text.PlainText
          text: {
            var n = tile.modelData.errors > 0 ? String(tile.modelData.errors) : ""
            var v = tile.modelData.test === "pass" ? "✓" : tile.modelData.test === "fail" ? n + "✗" : tile.modelData.test === "run" ? "…" : ""
            // "testing · 5100 MHz": on two lines when the grid keeps two.
            var word = tile.modelData.verdictText !== undefined ? String(tile.modelData.verdictText) : v
            var sub = tile.modelData.verdictSub ? String(tile.modelData.verdictSub) : ""
            if (!grid.showClock) return sub === "" ? word : word + (grid.verdictLines > 1 ? "\n" : " · ") + sub
            var clock = Model.fmtMhz(tile.modelData.mhz)
            return [clock, v].filter(function(s) { return s !== "" }).join(" ")
          }
          color: tile.modelData.test === "fail" ? grid.urgent : grid.dim
          font.family: grid.fontFamily
          font.pixelSize: Style.font.caption
        }

        // Room for the clock meter under the clock line.
        Item {
          visible: clockMeter.visible
          width: 1
          height: clockMeter.height + Style.space(1)
        }
      }

      Rectangle {
        id: verdictStrip
        visible: tile.modelData.test !== null && tile.modelData.test !== undefined
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: Math.max(2, Style.space(2))
        color: tile.verdict
      }

      // The clock meter: the core's clock over the ceiling, a 3 px fill on
      // a dim track inset 4 px from the tile's sides and bottom (the
      // Memory usage row's anatomy), so it reads as a meter, not an
      // underline; the verdict strip keeps the edge itself.
      Rectangle {
        id: clockMeter
        readonly property var share: grid.showClock ? Model.coreClockShare(tile.modelData.mhz, grid.ceilingMhz) : null
        visible: share !== null
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Style.space(4)
        height: Math.max(2, Style.space(3))
        radius: height / 2
        color: Qt.rgba(grid.foreground.r, grid.foreground.g, grid.foreground.b, 0.1)

        Rectangle {
          anchors.left: parent.left
          height: parent.height
          radius: parent.radius
          width: clockMeter.share !== null ? Math.max(height, Math.round(parent.width * clockMeter.share)) : 0
          color: grid.dataColor
        }
      }

      MouseArea {
        id: area
        anchors.fill: parent
        enabled: grid.enabled && grid.interactive
        hoverEnabled: grid.interactive
        cursorShape: grid.interactive ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: grid.tapped(tile.modelData.core)
      }
    }
  }
}
