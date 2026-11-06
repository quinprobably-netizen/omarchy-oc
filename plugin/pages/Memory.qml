import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/memory.js" as Mem
import "../lib/chart.js" as ChartLib
import "../components"

// Memory page: RAM, swap and VRAM usage, the DIMM table (SMBIOS, root
// only) and SPD profiles when the daemon can read them, and one line
// saying timings are the BIOS's. Nothing here is tunable; the page reads
// `info` once and the status stream after that.
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, never on `alive` (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property color accent: root.accent
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily

  // info.json, fetched once per page load.
  property var info: null
  property bool infoFailed: false

  readonly property var usage: Mem.usageRows(st, info)
  readonly property var head: Mem.memHeadline(st, strings.t("memory.ram.used"))
  readonly property var dimms: Mem.dimmRows(info)
  readonly property var populated: dimms.filter(function(r) { return r.populated })
  readonly property string emptySlots: Mem.emptySlotsText(dimms)
  readonly property string dimmHint: Mem.dimmHint(info)
  readonly property var spd: Mem.spdRows(info)
  readonly property string caption: Mem.memCaption(info)
  // RAM used (%) over the window the pushed status carries, one sample a
  // second (NaN where a sample is missing).
  readonly property var ramSeries: Mem.ramSeries(st)
  // VRAM used (%), when the daemon records it.
  readonly property var vramSeries: Mem.vramSeries(st)
  // The VRAM row's tooltip: who holds the most of it.
  readonly property string vramTop: Mem.vramTopText(st, strings.t("memory.vram.top"))
  readonly property bool singleChannel: Mem.singleChannel(dimms)
  // Each populated module's sensor reading ("43 °C"), "" without one.
  readonly property var dimmTemps: Mem.dimmTemps(st, populated.length)

  // Keyboard (lib/focus.js, routed by Panel.qml): nothing here is a
  // control, so Tab and Enter have nothing to land on.
  property int cursor: -1
  readonly property var focusables: []
  function tabRequested(direction) {}
  function activate() {}

  // The slot column is as wide as its widest name ("A1", or a long
  // locator on a board without channels); the part column takes the rest
  // and is right-aligned, so the table ends on a straight edge.
  TextMetrics {
    id: slotMetrics
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
    text: Mem.widestSlot(page.dimms, page.strings.t("memory.dimm.slot"))
  }

  readonly property var columns: [
    { key: "slot", label: strings.t("memory.dimm.slot"), width: Math.ceil(slotMetrics.width) + Style.space(2), right: false },
    { key: "size", label: strings.t("memory.dimm.size"), width: Style.space(46), right: false },
    { key: "type", label: strings.t("memory.dimm.type"), width: Style.space(36), right: false },
    { key: "speed", label: strings.t("memory.dimm.speed"), width: Style.space(158), right: false },
    { key: "part", label: strings.t("memory.dimm.part"), width: 0, right: true }
  ]
  readonly property real fixedColumns: columns.reduce(function(a, c) { return a + c.width + Style.space(6) }, 0)

  function fetchInfo() {
    root.client.request("info", null, function(ok, r) {
      if (!page) return
      if (ok && r && typeof r === "object") page.info = r
      else page.infoFailed = true
    })
  }

  Component.onCompleted: if (alive) fetchInfo()
  onAliveChanged: if (alive && info === null) fetchInfo()

  // Only populated slots are rows (the empty ones are one line under them).
  function cell(row, key) {
    if (key === "slot") return String(row.short || row.slot)
    if (key === "part") return (String(row.vendor || "") + " " + String(row.part || "")).trim()
    return String(row[key] || "")
  }

  // The dim tag after a cell: "OC" after a speed above the part's rating;
  // "· 43 °C" after the part when the module's temperature sensor reads
  // (Mem.dimmTemps; the `i`th populated row).
  function cellTag(row, key, i) {
    if (key === "speed") return row.oc ? page.strings.t("memory.dimm.oc") : ""
    if (key === "part") return i < dimmTemps.length && dimmTemps[i] !== "" ? "· " + dimmTemps[i] : ""
    return ""
  }

  spacing: Style.space(8)

  component Body: Text {
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.memory")
    caption: page.st ? page.caption : page.strings.t("overview.offline")
    value: page.alive ? page.head.value : ""
    valueLabel: page.head.valueLabel
    valueUrgent: page.head.urgent
  }

  // ---- usage ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("memory.usage")
  }

  Repeater {
    model: page.alive ? page.usage : []

    Item {
      id: usageRow
      required property var modelData
      width: parent.width
      implicitHeight: Style.space(18)

      // The VRAM row names who holds the most of it (the GPU page lists
      // them all).
      HoverHandler { id: usageHover }
      Controls.ToolTip.visible: usageHover.hovered && usageRow.modelData.key === "vram" && page.vramTop !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.vramTop

      RowLabel {
        id: usageLabel
        root: page.root
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: page.strings.t("memory." + usageRow.modelData.key)
      }

      Rectangle {
        id: bar
        anchors.left: usageLabel.right
        anchors.leftMargin: Style.space(8)
        anchors.right: usageText.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        height: Style.space(6)
        radius: height / 2
        color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1)

        Rectangle {
          readonly property real frac: usageRow.modelData.frac === null ? 0 : Math.max(0, Math.min(1, Number(usageRow.modelData.frac)))
          anchors.left: parent.left
          height: parent.height
          radius: parent.radius
          width: parent.width * frac
          // A data mark: the data tint, not the state accent.
          color: usageRow.modelData.urgent ? page.urgent : page.root.dataColor
          Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
        }
      }

      Text {
        id: usageText
        anchors.right: usageValue.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(96)
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: String(usageRow.modelData.text)
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      // The percent carries the meaning: above 90 % it turns urgent with
      // the bar, so the number and the colour say the same thing.
      Text {
        id: usageValue
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(40)
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: String(usageRow.modelData.value)
        color: usageRow.modelData.urgent ? page.urgent : page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }
    }
  }

  // ---- history ----
  // RAM used over the window the pushed status carries (Model.historySpan:
  // 120 samples at one a second, "last 2 min"), pinned 0 to 100 % like
  // the Overview tile, so a creeping leak shows as a slope and a flat
  // hour as a flat line. The window's range sits under the name ("RAM",
  // "54–60 %") and the 100 % ceiling is named in the corner, so the height
  // means magnitude. A daemon that records VRAM (vram_used_pct) adds a
  // second row with the same anatomy.
  SectionLabel {
    visible: page.alive && page.ramSeries.length > 1
    root: page.root
    width: parent.width
    text: page.strings.t("memory.history")
    hint: Mem.ramHistoryHint(page.st, Model.historySpan(page.st))
  }

  // One History row: the name and, under it, the window's range ("54–60
  // %", bold like the Usage percent, urgent while the value now is above
  // 90 %) in the label column, then the band. Hovering the band swaps the
  // sample under the pointer ("−32 s · 57 %") into the range's slot; the
  // name stays.
  component HistoryRow: Item {
    id: hrow
    property string name: ""
    property var series: []
    readonly property var label: Mem.historyLabel(name, series)
    width: parent.width
    implicitHeight: Style.space(44)

    // The name on top, always; under it the window's range at rest
    // ("54–60 %": the Usage row already says the value now) or, while
    // the band is hovered, the sample under the pointer ("−39 s · 57 %")
    // in the same slot.
    Column {
      id: historyLabel
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: page.root.labelWidth
      spacing: Style.space(1)

      Text {
        width: parent.width
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: hrow.label.name
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Text {
        readonly property bool hovering: historyBand.hoverIndex >= 0
        width: parent.width
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: hovering
          ? ChartLib.sampleCaption(hrow.series, historyBand.hoverIndex, ChartLib.historyTick(page.st ? page.st.history : null),
              function(v) { return Model.fmt(v, 0, " %") })
          : hrow.label.range
        color: hovering ? page.fg : hrow.label.urgent ? page.urgent : page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: !hovering
      }
    }

    Rectangle {
      id: historyBand
      anchors.left: historyLabel.right
      anchors.leftMargin: Style.space(8)
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      radius: Style.cornerRadius
      color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.04)

      // The sample under the pointer, −1 with none.
      property int hoverIndex: -1

      Sparkline {
        id: line
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.margins: Style.space(2)
        anchors.rightMargin: ceilingText.implicitWidth + Style.space(8)
        values: hrow.series
        min: 0
        max: 100
        color: page.root.dataColor
      }

      // The scale top like the Overview tiles: a faint rule at 100 % with
      // "100 %" at its right end, in the value column.
      Rectangle {
        anchors.left: line.left
        anchors.right: line.right
        y: Math.round(line.y + 1.5)
        height: 1
        color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1)
      }
      Text {
        id: ceilingText
        anchors.right: parent.right
        anchors.rightMargin: Style.space(3)
        y: Math.round(Math.max(0, line.y + 1.5 - height / 2))
        textFormat: Text.PlainText
        text: page.strings.t("memory.history.ceiling")
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: Style.font.caption - 1
      }

      // The hairline at the hovered sample.
      Rectangle {
        visible: historyBand.hoverIndex >= 0
        x: line.x + Math.round(ChartLib.xAt(historyBand.hoverIndex, 0, line.width, hrow.series.length))
        y: line.y
        width: 1
        height: line.height
        color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.5)
      }

      MouseArea {
        anchors.fill: line
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        onPositionChanged: function(mouse) { historyBand.hoverIndex = ChartLib.indexAt(mouse.x, 0, line.width, hrow.series.length) }
        onExited: historyBand.hoverIndex = -1
      }
    }
  }

  HistoryRow {
    visible: page.alive && page.ramSeries.length > 1
    name: page.strings.t("memory.ram")
    series: page.ramSeries
  }

  // VRAM over the same window, from a daemon that records it (history's
  // vram_used_pct); an older one has no series and no row.
  HistoryRow {
    visible: page.alive && page.ramSeries.length > 1 && page.vramSeries.length > 1
    name: page.strings.t("memory.vram")
    series: page.vramSeries
  }

  // ---- DIMM table ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("memory.dimms")
    hint: page.dimms.length > 0 ? page.strings.t("memory.dimms.hint") : ""
  }

  Body {
    visible: page.alive && page.info === null
    text: page.infoFailed ? page.strings.t(page.dimmHint) : page.strings.t("memory.loading")
  }

  Body {
    visible: page.alive && page.info !== null && page.dimms.length === 0
    text: page.strings.t(page.dimmHint)
  }

  Column {
    visible: page.alive && page.dimms.length > 0
    width: parent.width
    spacing: Style.space(3)

    // Header.
    Row {
      width: parent.width
      spacing: Style.space(6)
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
          font.family: page.fontFamily
          font.pixelSize: Style.font.caption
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
        spacing: Style.space(6)
        Repeater {
          model: page.columns
          // A cell: its text in fg (the slot name dim) and, after it, a
          // dim tag when the row carries one ("OC" after the speed).
          Item {
            id: cellItem
            required property var modelData
            readonly property string tag: page.cellTag(dimmRow.modelData, modelData.key, dimmRow.index)
            width: modelData.width > 0 ? modelData.width : Math.max(0, parent.width - page.fixedColumns)
            implicitHeight: cellText.implicitHeight

            // One weight and size across the row. The right-aligned Part
            // sits on a whole pixel: at a fractional x its glyphs blur
            // lighter than the cells beside it.
            Text {
              id: cellText
              width: Math.ceil(Math.min(implicitWidth, parent.width - (tagText.visible ? tagText.implicitWidth + Style.space(4) : 0)))
              // Right-aligned with a tag: the tag ends on the edge instead.
              x: cellItem.modelData.right
                ? Math.floor(parent.width - width - (tagText.visible ? tagText.implicitWidth + Style.space(4) : 0)) : 0
              horizontalAlignment: cellItem.modelData.right ? Text.AlignRight : Text.AlignLeft
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: page.cell(dimmRow.modelData, cellItem.modelData.key)
              color: cellItem.modelData.key === "slot" ? page.dim : page.fg
              font.family: page.fontFamily
              font.pixelSize: Style.font.bodySmall
              font.bold: false
            }
            Text {
              id: tagText
              visible: cellItem.tag !== ""
              anchors.left: cellText.right
              anchors.leftMargin: Style.space(4)
              anchors.baseline: cellText.baseline
              textFormat: Text.PlainText
              text: cellItem.tag
              color: page.dim
              font.family: page.fontFamily
              font.pixelSize: Style.font.caption
            }
          }
        }
      }
    }

    // The empty slots, by short name, on one dim line.
    Text {
      visible: page.emptySlots !== ""
      width: parent.width
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: page.emptySlots
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    // One DIMM on one channel: half the bandwidth of a pair.
    Text {
      visible: page.singleChannel
      width: parent.width
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: page.strings.t("memory.single")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // ---- SPD: EXPO / XMP ----
  SectionLabel {
    visible: page.alive && page.spd.length > 0
    root: page.root
    width: parent.width
    text: page.strings.t("memory.spd")
  }

  Repeater {
    model: page.alive ? page.spd : []
    Body {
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

  // ---- timings: one line, nothing to set here ----
  Body {
    visible: page.alive
    topPadding: Style.space(4)
    text: page.strings.t("memory.timings")
    font.pixelSize: Style.font.caption
  }
}
