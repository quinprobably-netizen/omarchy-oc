import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/memory.js" as Mem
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
  readonly property string dimmHint: Mem.dimmHint(info)
  readonly property var spd: Mem.spdRows(info)
  readonly property string caption: Mem.memCaption(info)

  readonly property var columns: [
    { key: "slot", label: strings.t("memory.dimm.slot"), width: Style.space(124) },
    { key: "size", label: strings.t("memory.dimm.size"), width: Style.space(46) },
    { key: "type", label: strings.t("memory.dimm.type"), width: Style.space(36) },
    { key: "speed", label: strings.t("memory.dimm.speed"), width: Style.space(100) },
    { key: "part", label: strings.t("memory.dimm.part"), width: 0 }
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

  // An empty slot is one dim line: its name and "empty".
  function cell(row, key) {
    if (!row.populated) return key === "slot" ? String(row.slot) : key === "size" ? page.strings.t("memory.dimm.empty") : ""
    if (key === "part") return (String(row.vendor || "") + " " + String(row.part || "")).trim()
    if (key === "speed") return String(row.speed) + (row.oc ? " " + page.strings.t("memory.dimm.oc") : "")
    return String(row[key] || "")
  }

  function cellColor(row, key) {
    if (!row.populated || key === "slot") return page.dim
    if (key === "speed" && row.oc) return page.accent
    return page.fg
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

  // ---- offline ----
  Body {
    visible: !page.alive
    text: Model.offlineHint(page.root.socketPath)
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
          color: usageRow.modelData.urgent ? page.urgent : page.accent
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
        font.bold: usageRow.modelData.urgent
      }
    }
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
      model: page.dimms
      Row {
        id: dimmRow
        required property var modelData
        width: parent.width
        spacing: Style.space(6)
        opacity: modelData.populated ? 1 : 0.6
        Repeater {
          model: page.columns
          Text {
            required property var modelData
            width: modelData.width > 0 ? modelData.width : Math.max(0, parent.width - page.fixedColumns)
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: page.cell(dimmRow.modelData, modelData.key)
            color: page.cellColor(dimmRow.modelData, modelData.key)
            font.family: page.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }
      }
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
