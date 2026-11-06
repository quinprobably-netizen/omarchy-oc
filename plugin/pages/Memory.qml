import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/memory.js" as Mem
import "../lib/tokens.js" as Tokens
import "../components"

// Memory page (a sub-page: Home's memory readout). One question, "am I
// running out?": the RAM figure large with its bar, the page's dominant
// element; swap and VRAM as a bar each under it; then the fitted modules
// (SMBIOS, root only) and SPD profiles when the daemon can read them, with
// the one paragraph on what this page cannot show. Nothing here is
// tunable; the page reads `info` once and the status stream after that.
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
  readonly property var ram: usage.length > 0 ? usage[0] : null
  readonly property var others: usage.slice(1)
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
  // control, so Tab and Enter have nothing to land on (Esc goes back).
  property int cursor: -1
  readonly property var focusables: []
  function tabRequested(direction) {}
  function activate() {}

  // The slot column is as wide as its widest name ("A1", or a long
  // locator on a board without channels); the part column takes the rest
  // and is right-aligned, so the table ends on a straight edge.
  TextMetrics {
    id: slotMetrics
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
    text: Mem.widestSlot(page.dimms, page.strings.t("memory.dimm.slot"))
  }

  // The speed column holds its header or its longest figure ("4800 (max
  // 6000)"), whichever is wider; the part gets the rest.
  TextMetrics { id: speedHead; font.family: page.sans; font.pixelSize: page.root.typeSmall; text: page.strings.t("memory.dimm.speed") }
  TextMetrics {
    id: speedMetrics
    font.family: page.fontFamily
    font.pixelSize: page.root.typeSmall
    text: page.populated.reduce(function(a, r) { return String(r.speed).length > a.length ? String(r.speed) : a }, "")
  }

  readonly property var columns: [
    { key: "slot", label: strings.t("memory.dimm.slot"), width: Math.ceil(slotMetrics.width) + Style.space(10), right: false, mono: false },
    { key: "size", label: strings.t("memory.dimm.size"), width: Style.space(62), right: false, mono: true },
    { key: "type", label: strings.t("memory.dimm.type"), width: Style.space(50), right: false, mono: false },
    { key: "speed", label: strings.t("memory.dimm.speed"), width: Math.ceil(Math.max(speedHead.width, speedMetrics.width)) + Style.space(12), right: false, mono: true },
    { key: "part", label: strings.t("memory.dimm.part"), width: 0, right: true, mono: false }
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

  // A usage bar: used over total, in the data colour (a mark, not state).
  component Meter: Rectangle {
    property real frac: 0
    height: Style.space(6)
    radius: height / 2
    color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1)
    Rectangle {
      anchors.left: parent.left
      height: parent.height
      radius: parent.radius
      width: parent.width * Math.max(0, Math.min(1, parent.frac))
      color: page.root.dataColor
      Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
    }
  }

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.memory")
    caption: page.st ? page.caption : page.strings.t("overview.offline")
  }

  Item { width: 1; height: Style.space(18) }

  // ---- RAM: the page's figure ----
  // "RAM" over "8.7 / 15.2 GiB" (the used figure large) and the percent
  // on the right, then a full-width bar.
  Item {
    id: ramBlock
    visible: page.alive && page.ram !== null
    width: parent.width
    implicitHeight: ramFigure.y + ramFigure.height + Style.space(10) + ramBar.height

    HoverHandler { id: ramHover }
    Controls.ToolTip.visible: ramHover.hovered && page.ram !== null && page.usageTip(page.ram) !== ""
    Controls.ToolTip.delay: 400
    Controls.ToolTip.text: page.ram !== null ? page.usageTip(page.ram) : ""

    readonly property var figure: Mem.splitFigure(page.ram ? page.ram.text : "")

    Text {
      id: ramName
      textFormat: Text.PlainText
      text: page.strings.t("memory.ram")
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.root.typeBody
    }
    Row {
      id: ramFigure
      y: ramName.height + Style.space(2)
      spacing: Style.space(8)
      Text {
        id: ramUsed
        textFormat: Text.PlainText
        text: ramBlock.figure.used
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Math.round(page.root.typeTitle * 1.3)
        font.weight: Font.DemiBold
      }
      Segments {
        anchors.baseline: ramUsed.baseline
        root: page.root
        parts: Tokens.parts(ramBlock.figure.rest)
        wordColor: page.dim
        numberColor: page.dim
      }
    }
    Segments {
      anchors.right: parent.right
      anchors.baseline: ramFigure.bottom
      anchors.baselineOffset: -Style.space(4)
      root: page.root
      parts: page.ram ? Tokens.parts(String(page.ram.value)) : []
      wordColor: page.dim
    }
    Meter {
      id: ramBar
      anchors.bottom: parent.bottom
      width: parent.width
      height: Style.space(8)
      frac: page.ram && page.ram.frac !== null ? Number(page.ram.frac) : 0
    }
  }

  Item { width: 1; height: Style.space(14) }

  // Swap and VRAM: the name, the bar, the figure ("4.7 / 30.5 GiB").
  // Hovering a row says the percent (and, for VRAM, who holds the most).
  Repeater {
    model: page.alive ? page.others : []

    Item {
      id: usageRow
      required property var modelData
      width: parent.width
      implicitHeight: Style.space(34)

      HoverHandler { id: usageHover }
      Controls.ToolTip.visible: usageHover.hovered && page.usageTip(modelData) !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.usageTip(modelData)

      Text {
        id: usageLabel
        width: Style.space(64)
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: page.strings.t("memory." + usageRow.modelData.key)
        color: page.fg
        font.family: page.sans
        font.pixelSize: page.root.typeBody
      }
      Meter {
        anchors.left: usageLabel.right
        anchors.right: usageValue.left
        anchors.rightMargin: Style.space(14)
        anchors.verticalCenter: parent.verticalCenter
        frac: usageRow.modelData.frac === null ? 0 : Number(usageRow.modelData.frac)
      }
      // One value column, so the bars end on one edge.
      Item {
        id: usageValue
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(Style.space(116), usageFigure.implicitWidth)
        height: usageFigure.implicitHeight
        Segments {
          id: usageFigure
          anchors.right: parent.right
          root: page.root
          parts: Tokens.parts(String(usageRow.modelData.text))
        }
      }
    }
  }

  Item { width: 1; height: Style.space(16) }

  // ---- modules ----
  // A heading line (no fold: the table is the reason to come here), the
  // fitted modules, and what this page cannot read in one dim paragraph.
  Item {
    visible: page.alive
    width: parent.width
    implicitHeight: Style.space(44)
    Rectangle { width: parent.width; height: 1; color: page.root.lineColor }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.strings.t("memory.dimms")
      color: page.fg
      font.family: page.sans
      font.pixelSize: page.root.typeBody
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
    bottomPadding: Style.space(10)
    text: page.info === null && !page.infoFailed ? page.strings.t("memory.loading") : page.strings.t(page.dimmHint)
  }

  Column {
    visible: page.alive && page.dimms.length > 0
    width: parent.width
    spacing: Style.space(6)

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
        spacing: Style.space(6)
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
              width: Math.ceil(Math.min(implicitWidth, parent.width - (tagText.visible ? tagText.implicitWidth + Style.space(4) : 0)))
              x: cellItem.modelData.right
                ? Math.floor(parent.width - width - (tagText.visible ? tagText.implicitWidth + Style.space(4) : 0)) : 0
              horizontalAlignment: cellItem.modelData.right ? Text.AlignRight : Text.AlignLeft
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: page.cell(dimmRow.modelData, cellItem.modelData.key)
              // Module data is data: fg, never the state accent.
              color: cellItem.modelData.key === "slot" ? page.dim : page.fg
              font.family: cellItem.modelData.mono ? page.fontFamily : page.sans
              font.pixelSize: cellItem.modelData.mono ? page.root.typeSmall : page.root.typeBody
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
              font.pixelSize: page.root.typeSmall
            }
          }
        }
      }
    }

    Item { width: 1; height: Style.space(4) }

    // Where the data comes from, why there are no timings and what a
    // single channel costs.
    Note {
      text: page.strings.t("memory.timings") + (page.singleChannel ? " " + page.strings.t("memory.single") + "." : "")
    }
  }

  // ---- SPD: EXPO / XMP ----
  Item {
    visible: page.alive && page.spd.length > 0
    width: parent.width
    implicitHeight: Style.space(44)
    Rectangle { y: Style.space(10); width: parent.width; height: 1; color: page.root.lineColor }
    Text {
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(6)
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
