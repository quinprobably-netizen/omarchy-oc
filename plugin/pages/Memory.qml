import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/memory.js" as Mem
import "../components"

// Memory page: one question, "am I running out?". The header figure is
// RAM used; under it a bar each for RAM, swap and VRAM; then the DIMM
// table (SMBIOS, root only) and SPD profiles when the daemon can read
// them. Nothing here is tunable; the page reads `info` once and the status
// stream after that. A full bar is not a fault (a full VRAM is llama-server
// working as intended), so nothing on this page is urgent.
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

  // info.json, fetched once per page load.
  property var info: null
  property bool infoFailed: false

  readonly property var usage: Mem.usageRows(st, info)
  readonly property var head: Mem.memHeadline(st, strings.t("memory.ram.used"))
  readonly property var dimms: Mem.dimmRows(info)
  readonly property var populated: dimms.filter(function(r) { return r.populated })
  readonly property string dimmHint: Mem.dimmHint(info)
  readonly property var spd: Mem.spdRows(info)
  readonly property string caption: Mem.memCaption(info)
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

  // Only populated slots are rows (the header caption counts the slots).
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
  }

  // ---- usage ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("memory.usage")
  }

  // One meter row on the panel's grid: the name in the label column, the
  // bar (used over total) to the value column, the figure ("8.9 / 15.2
  // GiB") right-aligned in it. The percent is the bar; hovering the row
  // says it in digits (and, for VRAM, who holds the most of it).
  Repeater {
    model: page.alive ? page.usage : []

    Item {
      id: usageRow
      required property var modelData
      width: parent.width
      implicitHeight: Style.space(18)

      HoverHandler { id: usageHover }
      Controls.ToolTip.visible: usageHover.hovered && usageTip !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: usageTip
      readonly property string usageTip: [String(modelData.value), modelData.key === "vram" ? page.vramTop : ""]
        .filter(function(s) { return s !== "" && s !== "—" }).join(" · ")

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
        anchors.right: usageValue.left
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
          color: page.root.dataColor
          Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
        }
      }

      Text {
        id: usageValue
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: page.root.meterValueWidth
        horizontalAlignment: Text.AlignRight
        elide: Text.ElideLeft
        textFormat: Text.PlainText
        text: String(usageRow.modelData.text)
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
  }

  // ---- DIMM table ----
  // The slot count is in the header caption ("1 DIMM in 4 slots"); the
  // table lists the fitted ones. Where the data comes from and why there
  // are no timings is the heading's "?".
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("memory.dimms")
    hint: page.dimms.length > 0 ? page.strings.t("memory.dimms.hint") : ""
    info: page.strings.t("memory.timings")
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
              // Module data is data: fg, never the state accent.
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
}
