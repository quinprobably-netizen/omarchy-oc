import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../lib/memory.js" as Mem
import "../lib/test.js" as T
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens
import "../components"

// Memory page (a sub-page: Home's memory readout). One question, "am I
// running out?": RAM, swap and VRAM as one bar each, all three on one
// geometry (the same track x and width; the figures end on the page's
// right edge, where the table's Part column and the section lines end);
// the percent is each row's tooltip, never on a bar. The bars are data
// marks: neutral, never the accent (DECISION LOG). Then the timings as one
// closed Section ("Timings   CL 40 · 6400 MT/s · 1T"; open: the clocks,
// the primaries, tRFC in ns, 1T/2T and GDM, with why UCLK/FCLK are "—"
// as its info), the fitted modules (SMBIOS, root only) and SPD profiles
// when the daemon can read them (Slot and Part only: size, type and speed
// are the header's caption), the memory's last stability verdict (the
// daemon's: keyed on the speed, the modules and the timings, "partial"
// under 80 % of RAM; its Test opens the Test page's Memory tab), and one
// dim sentence on what this page cannot read; what the verdict is keyed on
// is the Modules "?". Nothing here is tunable; the page reads `info` once
// and the status stream after that.
// A full bar is not a fault (a full VRAM is llama-server working as
// intended), so nothing on this page is urgent.
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, never on `alive` (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property string fontFamily: root.fontFamily
  readonly property string sans: root.sansFamily

  // info.json, fetched once per page load.
  property var info: null
  property bool infoFailed: false

  readonly property var usage: Mem.usageRows(st, info)
  readonly property var dimms: Mem.dimmRows(info)
  readonly property var populated: dimms.filter(function(r) { return r.populated })
  readonly property string dimmHint: Mem.dimmHint(info)
  readonly property var spd: Mem.spdRows(info)
  readonly property string caption: Mem.memCaption(info)
  // The VRAM row's tooltip: who holds the most of it.
  readonly property string vramTop: Mem.vramTopText(st, strings.t("memory.vram.top"))
  // From SMBIOS's own entries: the rows do not carry the channel.
  readonly property bool singleChannel: Mem.singleChannel(info && info.mem ? info.mem.dimms : null)
  // Each populated module's sensor reading ("43 °C"), "" without one.
  readonly property var dimmTemps: Mem.dimmTemps(st, populated.length)

  // The memory test's verdict (status.mem.verdict), with what it covered
  // and what voids it: "passed · 13.1 of 15.2 GiB · re-test after BIOS
  // changes", "partial · 5.1 of 15.2 GiB · …", "untested at 6400 MT/s ·
  // …"; `tip` why ("a pass covers 80 % of RAM", "the timings changed since
  // the last run") and the run's length and age ("30 min · 2 h ago").
  readonly property var memTest: T.memTestLine(st, {
    pass: strings.t("memory.test.pass"), partial: strings.t("memory.test.partial"), fail: strings.t("memory.test.fail"),
    coverage: strings.t("memory.test.coverage"),
    retest: strings.t("memory.test.retest"), when: strings.t("memory.test.when"),
    none: strings.t("memory.test.none"), noneBare: strings.t("memory.test.none.bare"),
    partialTip: strings.t("memory.test.partial.tip"),
    changed: { speed: strings.t("memory.test.changed.speed"), modules: strings.t("memory.test.changed.modules"),
      timings: strings.t("memory.test.changed.timings") }
  })

  // status.mem.timings as the Timings section's closed line and its three
  // open lines (Mem.timingSummary / timingRows; null rows: nothing read).
  readonly property var timingSummary: Mem.timingSummary(st)
  readonly property var timingRows: Mem.timingRows(st, { gdmOn: strings.t("memory.timings.gdm.on"), gdmOff: strings.t("memory.timings.gdm.off") })

  // Keyboard (lib/focus.js, routed by Panel.qml): the Timings header, then
  // the memory test's Test; Esc goes back.
  property int cursor: -1
  readonly property var focusables: timingSection.keys([]).concat([memTestButton])
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // The slot column is as wide as its widest name ("A1", or a long
  // locator on a board without channels); the part column takes the rest
  // and is right-aligned, so the table ends on a straight edge.
  TextMetrics {
    id: slotMetrics
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
    text: Mem.widestSlot(page.dimms, page.strings.t("memory.dimm.slot"))
  }

  // Two columns: the slot, as wide as its widest name, then the part
  // (vendor and part number) in the rest, left aligned beside it.
  readonly property var columns: [
    { key: "slot", label: strings.t("memory.dimm.slot"), width: Math.ceil(slotMetrics.width) + Commons.Style.space(16), right: false, mono: false },
    { key: "part", label: strings.t("memory.dimm.part"), width: 0, right: false, mono: false }
  ]
  // The fixed column and the gap: the Part column takes exactly the rest.
  readonly property real fixedColumns: columns.reduce(function(a, c) { return a + c.width }, 0) + (columns.length - 1) * Commons.Style.space(6)

  // The usage rows' one geometry: a name column, the track, a figure
  // column aligned on its slash — the used figures end at one x, the "/"
  // sits in one place, the totals end on the page's right edge — as wide
  // as the widest
  // used part plus the slash plus the widest total (measured in the mono,
  // a little wider than Segments draws the units), so every track ends on
  // one edge too.
  readonly property real usageNameWidth: Commons.Style.space(64)
  function longest(key) {
    return page.usage.reduce(function(a, r) { return String(r[key] || "").length > a.length ? String(r[key]) : a }, "")
  }
  TextMetrics {
    id: usedMetrics
    font.family: page.fontFamily
    font.pixelSize: page.root.typeBody
    text: page.longest("used")
  }
  TextMetrics {
    id: totalMetrics
    font.family: page.fontFamily
    font.pixelSize: page.root.typeBody
    text: page.longest("total")
  }
  TextMetrics {
    id: slashMetrics
    font.family: page.sans
    font.pixelSize: page.root.typeBody
    text: "/"
  }
  readonly property real slashGap: Commons.Style.space(5)
  readonly property real usedColumn: Math.ceil(usedMetrics.width)
  readonly property real slashColumn: Math.ceil(slashMetrics.width) + 2 * slashGap
  readonly property real usageFigureWidth: usedColumn + slashColumn + Math.ceil(totalMetrics.width)

  function fetchInfo() {
    root.client.request("info", null, function(ok, r) {
      if (!page) return
      if (ok && r && typeof r === "object") { page.info = r; page.infoFailed = false }
      else page.infoFailed = true
    })
  }

  // The page is built only while the daemon is there (Panel.qml).
  Component.onCompleted: fetchInfo()

  // Only populated slots are rows (the header caption names the layout).
  function cell(row, key) {
    if (key === "slot") return String(row.short || row.slot)
    if (key === "part") return (String(row.vendor || "") + " " + String(row.part || "")).trim()
    return String(row[key] || "")
  }

  // The dim tag after a cell: "· 43 °C" after the part when the module's
  // temperature sensor reads (Mem.dimmTemps; the `i`th populated row).
  function cellTag(row, key, i) {
    if (key === "part") return i < dimmTemps.length && dimmTemps[i] !== "" ? "· " + dimmTemps[i] : ""
    return ""
  }

  function usageTip(row) {
    return [String(row.value), row.key === "vram" ? page.vramTop : ""]
      .filter(function(s) { return s !== "" && s !== "—" }).join(" · ")
  }

  spacing: 0

  component Note: Text {
    width: parent ? parent.width : 0
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
    lineHeight: 1.1
  }

  // A usage bar: used over total, a neutral data mark (dim, never the
  // accent: the bar is how full, not a state).
  component Meter: Rectangle {
    property real frac: 0
    height: Commons.Style.space(6)
    color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1)
    Rectangle {
      anchors.left: parent.left
      height: parent.height
      width: parent.width * Math.max(0, Math.min(1, parent.frac))
      color: page.dim
      Behavior on width { NumberAnimation { duration: Commons.Style.duration(200); easing.type: Easing.OutCubic } }
    }
  }

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.memory")
    caption: page.st ? page.caption : page.strings.t("overview.offline")
  }

  Item { width: 1; height: Commons.Style.space(18) }

  // ---- usage: RAM, swap, VRAM ----
  // The name, the bar, the figure ("8.4 / 15.2 GiB"). Hovering a row says
  // the percent (and, for VRAM, who holds the most). The model is a count:
  // a list of live figures would rebuild the rows with every status, and
  // the tooltip under the pointer with them.
  Repeater {
    model: page.alive ? page.usage.length : 0

    Item {
      id: usageRow
      required property int index
      readonly property var modelData: page.usage[index] || { key: "", value: "", used: "", total: "", frac: null }
      width: parent.width
      implicitHeight: Commons.Style.space(36)

      HoverHandler { id: usageHover }
      LazyTip {
        shown: usageHover.hovered && page.usageTip(modelData) !== ""
        delay: 400
        text: page.usageTip(modelData)
        maxWidth: Commons.Style.space(320)
      }

      Text {
        id: usageLabel
        width: page.usageNameWidth
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: page.strings.t("memory." + usageRow.modelData.key)
        color: page.fg
        font.family: page.sans
        font.pixelSize: page.root.typeBody
      }
      Meter {
        x: page.usageNameWidth
        width: Math.max(0, parent.width - page.usageNameWidth - page.usageFigureWidth - Commons.Style.space(14))
        anchors.verticalCenter: parent.verticalCenter
        frac: usageRow.modelData.frac === null ? 0 : Number(usageRow.modelData.frac)
      }
      // "8.7 / 15.2 GiB" on the column's slash: the used figure right-
      // aligned to it, the total right-aligned to the page's right edge
      // (every row's figure ends there, VRAM's shorter "8.0 GiB" too; one
      // decimal each, so the totals still line up digit for digit). A
      // figure with no slash ("—") ends on that edge as well.
      Item {
        id: figure
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: page.usageFigureWidth
        height: usedPart.height
        Segments {
          id: usedPart
          x: String(usageRow.modelData.total) !== "" ? page.usedColumn - width : figure.width - width
          root: page.root
          parts: Tokens.parts(String(usageRow.modelData.used))
        }
        Text {
          visible: String(usageRow.modelData.total) !== ""
          x: page.usedColumn + page.slashGap
          anchors.baseline: usedPart.baseline
          textFormat: Text.PlainText
          text: "/"
          color: page.dim
          font.family: page.sans
          font.pixelSize: page.root.typeBody
        }
        Segments {
          visible: String(usageRow.modelData.total) !== ""
          x: figure.width - width
          anchors.baseline: usedPart.baseline
          root: page.root
          parts: Tokens.parts(String(usageRow.modelData.total))
        }
      }
    }
  }

  Item { width: 1; height: Commons.Style.space(8) }

  // ---- clocks and timings ----
  // status.mem.timings: the memory controller's registers, read once at
  // boot by the daemon (umc.rs; a value it could not decode is null, never
  // a guess). Closed: "CL 40 · 6400 MT/s · 1T". Open: three lines, words
  // dim and figures in the bar's mono — "MCLK 3200 · UCLK — · FCLK —",
  // "CL 40 · tRCD 52 · tRP 52 · tRAS 103 · tRC 154", "tRFC 512 (160 ns) ·
  // 1T · GDM on" — under the info paragraph (where they come from, what
  // 1T/2T and GDM are, and why a clock is "—"). Hidden when nothing was
  // read; the dim note at the end then says so.
  Section {
    id: timingSection
    visible: page.alive && page.timingRows !== null
    root: page.root
    width: parent.width
    hasCursor: page.focused === timingSection.header
    name: page.strings.t("memory.timings.section")
    summaryParts: page.timingSummary
    info: page.strings.t("memory.timings.info")
      + (page.timingRows && page.timingRows.unknown ? " " + page.strings.t("memory.timings.unknown") + "." : "")
    contentSpacing: Commons.Style.space(6)

    Repeater {
      model: page.timingRows ? ["clocks", "primary", "more"] : []
      Segments {
        required property var modelData
        visible: parts.length > 0
        root: page.root
        size: page.root.typeBody
        // From the page's object, not a model role: a Repeater hands
        // nested arrays over as sequences, which Segments does not read.
        parts: page.timingRows ? page.timingRows[modelData] : []
      }
    }
  }

  // ---- modules ----
  // A heading line (no fold: the table is the reason to come here), the
  // fitted modules, and what this page cannot read in one dim paragraph.
  Item {
    visible: page.alive
    width: parent.width
    implicitHeight: Commons.Style.space(44)
    Rectangle { width: parent.width; height: 1; color: page.root.lineColor }
    Text {
      id: dimmsLabel
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.strings.t("memory.dimms")
      color: page.fg
      font.family: page.sans
      font.pixelSize: page.root.typeBody
    }
    // What the verdict below is keyed on (the speed, the modules, the
    // timings) and what a pass needs (80 % of RAM).
    InfoTip {
      root: page.root
      text: page.strings.t("memory.test.timings")
      anchors.left: dimmsLabel.right
      anchors.leftMargin: Commons.Style.space(4)
      anchors.verticalCenter: dimmsLabel.verticalCenter
    }
    Text {
      visible: page.dimms.length > 0
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.strings.t("memory.dimms.hint")
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
    }
  }

  Note {
    visible: page.alive && (page.info === null || page.dimms.length === 0)
    bottomPadding: Commons.Style.space(10)
    text: page.info === null && !page.infoFailed ? page.strings.t("memory.loading") : page.strings.t(page.dimmHint)
  }

  Column {
    visible: page.alive && page.dimms.length > 0
    width: parent.width
    spacing: Commons.Style.space(6)

    Row {
      width: parent.width
      spacing: Commons.Style.space(6)
      Repeater {
        model: page.columns
        Text {
          required property var modelData
          width: modelData.width > 0 ? modelData.width : Math.max(0, parent.width - page.fixedColumns)
          horizontalAlignment: modelData.right ? Text.AlignRight : Text.AlignLeft
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: String(modelData.label)
          color: page.dim
          font.family: page.sans
          font.pixelSize: page.root.typeSmall
        }
      }
    }

    Repeater {
      model: page.populated
      Row {
        id: dimmRow
        required property var modelData
        required property int index
        width: parent.width
        spacing: Commons.Style.space(6)
        Repeater {
          model: page.columns
          // A cell: its text in fg (the slot name dim; figures in the
          // mono) and, after it, a dim tag when the row carries one (the
          // part's temperature).
          Item {
            id: cellItem
            required property var modelData
            readonly property string tag: page.cellTag(dimmRow.modelData, modelData.key, dimmRow.index)
            width: modelData.width > 0 ? modelData.width : Math.max(0, parent.width - page.fixedColumns)
            implicitHeight: cellText.implicitHeight

            // The right-aligned Part sits on a whole pixel: at a fractional
            // x its glyphs blur lighter than the cells beside it.
            Text {
              id: cellText
              width: Math.ceil(Math.min(implicitWidth, parent.width - (tagText.visible ? tagText.implicitWidth + Commons.Style.space(4) : 0)))
              x: cellItem.modelData.right
                ? Math.floor(parent.width - width - (tagText.visible ? tagText.implicitWidth + Commons.Style.space(4) : 0)) : 0
              horizontalAlignment: cellItem.modelData.right ? Text.AlignRight : Text.AlignLeft
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: page.cell(dimmRow.modelData, cellItem.modelData.key)
              // Module data is data: fg, never the state accent.
              color: cellItem.modelData.key === "slot" ? page.dim : page.fg
              font.family: cellItem.modelData.mono ? page.fontFamily : page.sans
              font.pixelSize: page.root.typeSmall
            }
            Text {
              id: tagText
              visible: cellItem.tag !== ""
              anchors.left: cellText.right
              anchors.leftMargin: Commons.Style.space(4)
              anchors.baseline: cellText.baseline
              textFormat: Text.PlainText
              text: cellItem.tag
              color: page.dim
              font.family: page.fontFamily
              font.pixelSize: page.root.typeSmall
            }
          }
        }
      }
    }

    // The memory's last stability verdict, one line beside the modules it
    // is about: ✓ / ✗ in okColor / urgent, the words in fg; untested and
    // partial dim with no glyph (no fault: DECISION LOG); and Test, which
    // opens the Test page's Memory tab. Why (partial, a changed BIOS) and
    // the run's length and age are the line's tooltip.
    Item {
      width: parent.width
      HoverHandler { id: memTestHover }
      LazyTip {
        shown: memTestHover.hovered && page.memTest.tip !== ""
        delay: 400
        text: page.memTest.tip || ""
        maxWidth: Commons.Style.space(320)
      }
      implicitHeight: Math.max(memTestText.implicitHeight, memTestButton.implicitHeight) + Commons.Style.space(8)
      // The facts flow: when the line is too long for the room beside Test
      // it breaks between facts ("· re-test after BIOS changes" goes under),
      // never inside one.
      Flow {
        id: memTestText
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - memTestButton.width - Commons.Style.space(16)
        spacing: Math.max(2, Math.round(page.root.typeSmall * 0.33))
        readonly property var facts: String(page.memTest.text).split(" · ")
        Text {
          visible: page.memTest.state === "pass" || page.memTest.state === "fail"
          textFormat: Text.PlainText
          text: page.memTest.state === "pass" ? "✓" : "✗"
          color: page.memTest.state === "pass" ? page.root.okColor : page.root.urgent
          font.family: page.sans
          font.pixelSize: page.root.typeSmall
          font.weight: Font.DemiBold
        }
        Repeater {
          model: memTestText.facts
          Segments {
            required property var modelData
            required property int index
            root: page.root
            size: page.root.typeSmall
            parts: Tokens.parts(String(modelData) + (index < memTestText.facts.length - 1 ? " ·" : ""))
            wordColor: page.memTest.state === "pass" || page.memTest.state === "fail" ? page.fg : page.dim
          }
        }
      }
      TuneButton {
        id: memTestButton
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        primary: false
        hasCursor: page.focused === memTestButton
        text: page.strings.t("memory.test.run")
        foreground: page.fg
        accent: page.root.accent
        onClicked: page.root.openPage("test", { kind: "mem" })
      }
    }

    // Why there are no timings here (only when the block under the header
    // is hidden), and what a single channel costs.
    Note {
      visible: text !== ""
      text: [timingSection.visible ? "" : page.strings.t("memory.timings"),
        page.singleChannel ? page.strings.t("memory.single") + "." : ""]
        .filter(function(s) { return s !== "" }).join(" ")
    }
  }

  // ---- SPD: EXPO / XMP ----
  Item {
    visible: page.alive && page.spd.length > 0
    width: parent.width
    implicitHeight: Commons.Style.space(44)
    Rectangle { y: Commons.Style.space(10); width: parent.width; height: 1; color: page.root.lineColor }
    Text {
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Commons.Style.space(6)
      textFormat: Text.PlainText
      text: page.strings.t("memory.spd")
      color: page.fg
      font.family: page.sans
      font.pixelSize: page.root.typeBody
    }
  }

  Repeater {
    model: page.alive ? page.spd : []
    Note {
      required property var modelData
      color: page.fg
      text: [
        modelData.slot !== "" ? page.strings.t("memory.spd.slot").arg(modelData.slot) : "",
        (String(modelData.vendor) + " " + String(modelData.part)).trim(),
        String(modelData.type),
        String(modelData.jedec),
        String(modelData.profiles)
      ].filter(function(s) { return s !== "" }).join(" · ")
    }
  }
}
