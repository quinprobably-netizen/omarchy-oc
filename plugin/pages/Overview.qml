import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model
import "../lib/fans.js" as Fans
import "../components"

// Overview page: header with the CPU temperature, the alert banner, the
// limits-held-until-reboot line, the automation line, live tiles with
// pinned sparklines (each a door to its page) and the profile chips.
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, not on `alive`: the two are
  // not re-evaluated in a fixed order on disconnect (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property color accent: root.accent
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily

  // The CPU fan's calibrated maximum, the fans sparkline's ceiling. Only
  // omarchy-fand knows it (the pushed status carries rpm, not max_rpm), so
  // it is asked once per panel open, and again now and then while open.
  property var fanMax: null

  readonly property var cpu: Model.cpuTile(st)
  readonly property var gpu: Model.gpuTile(st, strings.t("gpu.idle"))
  readonly property var mem: Model.memTile(st)
  readonly property var fans: Model.fansTile(st, fanMax)
  readonly property string held: Model.heldUntilReboot(st)
  readonly property var cpuTemp: st ? Model.cpuTemp(st) : null
  readonly property var cpuMax: st && st.watchdog ? Model.num(st.watchdog.cpu_max_c) : null

  spacing: Style.space(10)

  Timer {
    interval: 30000
    repeat: true
    triggeredOnStart: true
    running: page.alive && page.root.opened
    onTriggered: page.fetchFanMax()
  }

  onAliveChanged: if (!alive) fanMax = null

  function fetchFanMax() {
    root.client.request("fans", { req: { cmd: "status" } }, function(ok, r) {
      if (!page) return
      page.fanMax = ok && r && typeof r === "object" ? Fans.maxRpm(r, "cpu") : null
    })
  }

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.overview")
    caption: page.st
      ? Model.plain(Model.profileLabel(page.st.active)) + (page.st.auto_switch && page.st.auto_profile ? " · " + page.strings.t("overview.auto") : "")
      : page.strings.t("overview.offline")
    value: page.st ? Model.fmt(page.cpuTemp, 0, " °C") : ""
    valueLabel: page.strings.t("page.cpu")
    valueUrgent: page.cpuMax !== null && Model.num(page.cpuTemp) !== null && page.cpuTemp >= page.cpuMax
  }

  // ---- offline ----
  Text {
    visible: !page.alive
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: Model.offlineHint(page.root.socketPath)
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  // The Keep/Revert window is the PendingBar under every page (Panel.qml).

  // ---- alert ----
  Rectangle {
    visible: page.root.alert !== ""
    width: parent.width
    implicitHeight: alertRow.implicitHeight + Style.space(16)
    radius: Style.cornerRadius
    color: Qt.rgba(page.urgent.r, page.urgent.g, page.urgent.b, 0.14)
    border.width: 1
    border.color: Qt.rgba(page.urgent.r, page.urgent.g, page.urgent.b, 0.5)

    Row {
      id: alertRow
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.margins: Style.space(8)
      spacing: Style.space(8)

      Text {
        width: parent.width - clearButton.width - parent.spacing
        anchors.verticalCenter: parent.verticalCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: page.root.alert
        color: page.urgent
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Button {
        id: clearButton
        anchors.verticalCenter: parent.verticalCenter
        text: page.strings.t("alert.clear")
        fontSize: Style.font.caption
        foreground: page.fg
        fontFamily: page.fontFamily
        bordered: true
        onClicked: page.root.clearAlert()
      }
    }
  }

  // ---- limits held until reboot ----
  // The SMU keeps an earlier profile's limits when their stock values
  // could not be read back (no PM table): "Stock" above would be a lie.
  Text {
    visible: page.alive && page.held !== ""
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: Model.HELD_MARK + " " + page.strings.t("overview.reboot").arg(page.held)
    color: page.urgent
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: page.root.showPage("cpu")
      Controls.ToolTip.visible: containsMouse
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.strings.t("overview.reboot.tip")
    }
  }

  // ---- automation line (a door to the Auto page) ----
  Rectangle {
    id: autoLine
    visible: page.alive
    width: parent.width
    implicitHeight: autoText.implicitHeight + Style.space(14)
    radius: Style.cornerRadius
    color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, autoMouse.containsMouse ? 0.11 : 0.06)
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }

    Rectangle {
      id: autoDot
      width: Style.space(8)
      height: width
      radius: width / 2
      anchors.left: parent.left
      anchors.leftMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      color: page.st && page.st.auto_switch ? page.accent : page.dim
    }
    Text {
      id: autoText
      anchors.left: autoDot.right
      anchors.leftMargin: Style.space(8)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: Model.automationLine(page.st)
      color: page.fg
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    MouseArea {
      id: autoMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: page.root.showPage("auto")
    }
  }

  // ---- tiles ----
  Grid {
    id: grid
    visible: page.alive
    width: parent.width
    columns: 2
    columnSpacing: Style.space(8)
    rowSpacing: Style.space(8)
    readonly property real cell: (width - columnSpacing) / 2

    Tile {
      width: grid.cell
      sparkHeight: Style.space(52)
      title: page.cpu.title; value: page.cpu.value; sub: page.cpu.sub
      values: Model.tileSeries(page.st, page.cpu)
      min: page.cpu.min; max: page.cpu.max
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onClicked: page.root.showPage("cpu")
    }
    Tile {
      width: grid.cell
      sparkHeight: Style.space(52)
      title: page.gpu.title; value: page.gpu.value; sub: page.gpu.sub
      values: Model.tileSeries(page.st, page.gpu)
      min: page.gpu.min; max: page.gpu.max
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onClicked: page.root.showPage("gpu")
    }
    Tile {
      width: grid.cell
      sparkHeight: Style.space(52)
      title: page.mem.title; value: page.mem.value; sub: page.mem.sub
      values: Model.tileSeries(page.st, page.mem)
      min: page.mem.min; max: page.mem.max
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onClicked: page.root.showPage("memory")
    }
    Tile {
      width: grid.cell
      sparkHeight: Style.space(52)
      title: page.fans.title; value: page.fans.value; sub: page.fans.sub
      values: Model.tileSeries(page.st, page.fans)
      min: page.fans.min; max: page.fans.max
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onClicked: page.root.showPage("fans")
    }
  }

  // ---- profiles ----
  Flow {
    visible: page.alive
    width: parent.width
    spacing: Style.space(5)

    Repeater {
      model: Model.profileChips(page.st)
      Chip {
        required property var modelData
        icon: modelData.icon
        text: modelData.label
        on: modelData.on
        warn: modelData.warn
        user: !modelData.builtin
        foreground: page.fg
        accent: page.accent
        urgent: page.urgent
        fontFamily: page.fontFamily
        tooltipText: modelData.summary + (modelData.warn ? (modelData.summary !== "" ? "\n" : "") + page.strings.t("profiles.untested") : "")
        onClicked: page.root.applyProfile(modelData.name)
      }
    }
  }

}
