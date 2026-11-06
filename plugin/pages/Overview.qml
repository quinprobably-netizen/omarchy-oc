import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model
import "../lib/auto.js" as Auto
import "../lib/fans.js" as Fans
import "../lib/focus.js" as Focus
import "../lib/chart.js" as ChartLib
import "../components"

// Overview page: header with the CPU temperature, the
// limits-held-until-reboot line, the automation line, live tiles with
// pinned sparklines and the profile chips. The held line, the automation
// line and every tile open a page, and each ends with a "›" to say so.
//
// A profile that sets SMU power limits is a two-click apply while the
// stock table is unreadable (Model.armBeforeApply): those limits stay
// until reboot and Keep/Revert cannot undo them. The first click arms the
// chip (an urgent outline; a full-width urgent caption under the chip row
// says why and asks for the second click, in a line kept for it so the
// chips never move and their labels never change) for 6 s or until
// another chip is clicked; the second applies.
// Same pattern as Calibrate fans on the Fans page, so Enter needs two
// presses too.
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
  // omarchy-fand's profiles ({id, label}), asked with the maximum: the
  // fans tile names the curve in force by its own label ("Silent").
  property var fanProfiles: null

  readonly property var cpu: Model.cpuTile(st)
  readonly property var gpu: Model.gpuTile(st, strings.t("gpu.idle"))
  readonly property var mem: Model.memTile(st)
  readonly property var fans: Model.fansTile(st, fanMax,
    st && st.fans && fanProfiles ? Fans.profileLabel({ profiles: fanProfiles, profile: st.fans.profile }) : "")
  // Session peaks per tile (status.peaks; absent from older daemons).
  readonly property var cpuPeaks: Model.tilePeaks(st, "cpu")
  readonly property var gpuPeaks: Model.tilePeaks(st, "gpu")
  readonly property var fansPeaks: Model.tilePeaks(st, "fans")
  // Seconds per history sample: the tiles' hover captions ("−32 s · 3.1 GHz").
  readonly property real tick: ChartLib.historyTick(st ? st.history : null)
  readonly property string held: Model.heldUntilReboot(st)
  readonly property var cpuTemp: st ? Model.cpuTemp(st) : null
  readonly property var cpuMax: st && st.watchdog ? Model.num(st.watchdog.cpu_max_c) : null
  readonly property string span: Model.historySpan(st)
  // The automation line, with a watchdog that cannot fire split off so it
  // can be drawn in urgent.
  readonly property var autoParts: Model.automationParts(st, Auto.cpuThrottleC(st))
  // Its health segment ("1 MCE · 0 GPU resets", urgent), only once either
  // count is above 0; the tooltip has the counts at 0 and the kernel
  // reports behind them.
  readonly property var health: Model.healthParts(st)
  readonly property string healthTip: Model.healthTip(st)

  // The profile waiting for its second click ("" for none).
  property string armed: ""

  spacing: Style.space(10)

  // The active chip does nothing: applying it again changes nothing, and
  // for a risky profile it would reopen Keep/Revert.
  function applyChip(name) {
    var action = Model.chipAction(st, name, armed)
    if (action === "arm") {
      armed = name
      armTimer.restart()
      return
    }
    armed = ""
    armTimer.stop()
    if (action === "apply") root.applyProfile(name)
  }

  Timer { id: armTimer; interval: 6000; onTriggered: page.armed = "" }

  // Esc disarms an armed chip before it closes the panel (Panel.qml).
  function cancel() {
    if (armed === "") return false
    armed = ""
    armTimer.stop()
    return true
  }

  onAliveChanged: if (!alive) { fanMax = null; fanProfiles = null; armed = "" }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // The tiles and the chips are one stop each; ←/→ move inside them.
  property int cursor: -1
  readonly property var focusables: [heldLine, autoLine, grid, chipFlow]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // The trailing "›" every clickable line ends with (tiles draw their own).
  component Chevron: Text {
    property bool hot: false
    textFormat: Text.PlainText
    text: "›"
    color: hot ? page.fg : page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  Timer {
    interval: 30000
    repeat: true
    triggeredOnStart: true
    running: page.alive && page.root.opened
    onTriggered: page.fetchFanMax()
  }

  function fetchFanMax() {
    root.client.request("fans", { req: { cmd: "status" } }, function(ok, r) {
      if (!page) return
      var good = ok && r && typeof r === "object"
      page.fanMax = good ? Fans.maxRpm(r, "cpu") : null
      page.fanProfiles = good && Array.isArray(r.profiles) ? r.profiles : null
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

  // The Keep/Revert window and the alert are cards above every page
  // (Panel.qml).

  // ---- limits held until reboot (a door to the CPU page) ----
  // The SMU keeps an earlier profile's limits when their stock values
  // could not be read back (no PM table): "Stock" above would be a lie.
  Item {
    id: heldLine
    visible: page.alive && page.held !== ""
    width: parent.width
    implicitHeight: heldText.implicitHeight
    scale: heldMouse.pressed ? page.root.pressScale : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

    function keyActivate() { page.root.showPage("cpu") }

    // A line, not a pill: no fill at rest, the hover fill just outside it
    // (where the cursor ring sits) under the pointer.
    Rectangle {
      anchors.fill: parent
      anchors.margins: -Style.space(3)
      radius: Style.cornerRadius
      color: heldMouse.containsMouse ? page.root.hoverFill : "transparent"
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }

    CursorRing { visible: page.focused === heldLine; foreground: page.fg; accent: page.accent }

    Text {
      id: heldText
      anchors.left: parent.left
      anchors.right: heldChevron.left
      anchors.rightMargin: Style.space(6)
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: Model.HELD_MARK + " " + page.strings.t("overview.reboot").arg(page.held)
      color: page.urgent
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    Chevron {
      id: heldChevron
      anchors.right: parent.right
      anchors.top: heldText.top
      hot: heldMouse.containsMouse
    }
    MouseArea {
      id: heldMouse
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
  // Three Texts: the line, a fault segment in urgent ("watchdog can't
  // fire"), then the health counts in urgent (only while one is above 0;
  // at 0 they stay in the tooltip); the last two keep their width while
  // the line elides.
  Rectangle {
    id: autoLine
    visible: page.alive
    width: parent.width
    implicitHeight: autoText.implicitHeight + Style.space(14)
    radius: Style.cornerRadius
    color: autoMouse.containsMouse ? page.root.hoverFill : page.root.restFill
    scale: autoMouse.pressed ? page.root.pressScale : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }

    function keyActivate() { page.root.showPage("auto") }

    CursorRing { visible: page.focused === autoLine; baseRadius: autoLine.radius; foreground: page.fg; accent: page.accent }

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
    // The line and, when the watchdog is broken, its fault in urgent,
    // laid out as one run of text that elides the neutral part first.
    Row {
      id: autoRow
      anchors.left: autoDot.right
      anchors.leftMargin: Style.space(8)
      anchors.right: autoChevron.left
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: 0
      Text {
        id: autoText
        width: Math.min(implicitWidth, autoRow.width - autoFault.implicitWidth - (autoHealth.visible ? autoHealth.implicitWidth : 0))
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: page.autoParts.text
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Text {
        id: autoFault
        visible: text !== ""
        textFormat: Text.PlainText
        text: page.autoParts.fault
        color: page.urgent
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Text {
        id: autoHealth
        visible: page.health.text !== ""
        textFormat: Text.PlainText
        text: " · " + page.health.text
        color: page.health.urgent ? page.urgent : page.dim
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
    Chevron {
      id: autoChevron
      anchors.right: parent.right
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      hot: autoMouse.containsMouse
    }
    MouseArea {
      id: autoMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: page.root.showPage("auto")
      Controls.ToolTip.visible: containsMouse && page.healthTip !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.healthTip
    }
  }

  // ---- tiles ----
  // One label for all four: the window (the samples the pushed status
  // carries, one per second). Each tile prints its own ceiling.
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("overview.live")
    hint: page.span !== "" ? page.strings.t("overview.live.hint").arg(page.span) : ""
  }

  Grid {
    id: grid
    visible: page.alive
    width: parent.width
    columns: 2
    columnSpacing: Style.space(8)
    rowSpacing: Style.space(8)
    readonly property real cell: (width - columnSpacing) / 2

    // One keyboard stop: ←/→ walk the tiles in reading order, Enter opens
    // the focused tile's page.
    readonly property var doors: ["cpu", "gpu", "memory", "fans"]
    property int keyIndex: 0
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, doors.length, dx) }
    function keyActivate() { page.root.showPage(doors[keyIndex]) }

    Tile {
      width: grid.cell
      sparkHeight: Style.space(40)
      title: page.cpu.title; value: page.cpu.value; sub: page.cpu.sub
      subExtra: page.cpuPeaks.sub; tooltip: page.cpuPeaks.tip
      values: Model.tileSeries(page.st, page.cpu)
      // The fastest core, a dimmer line under the average: "−32 s · 2.9 ·
      // peak 5.1 GHz" on hover.
      extraValues: Model.tileExtraSeries(page.st, page.cpu)
      min: page.cpu.min; max: page.cpu.max; ceiling: page.cpu.ceiling
      tick: page.tick; formatSample: function(v, x) { return Model.tileSampleText(page.cpu, v, page.strings.t("gpu.idle"), x) }
      foreground: page.fg; accent: page.accent; dataColor: page.root.dataColor; fontFamily: page.fontFamily
      hasCursor: page.focused === grid && grid.keyIndex === 0
      onClicked: page.root.showPage("cpu")
    }
    Tile {
      width: grid.cell
      sparkHeight: Style.space(40)
      title: page.gpu.title; value: page.gpu.value; sub: page.gpu.sub
      subExtra: page.gpuPeaks.sub; tooltip: page.gpuPeaks.tip
      values: Model.tileSeries(page.st, page.gpu)
      min: page.gpu.min; max: page.gpu.max; ceiling: page.gpu.ceiling
      tick: page.tick; formatSample: function(v) { return Model.tileSampleText(page.gpu, v, page.strings.t("gpu.idle")) }
      foreground: page.fg; accent: page.accent; dataColor: page.root.dataColor; fontFamily: page.fontFamily
      hasCursor: page.focused === grid && grid.keyIndex === 1
      onClicked: page.root.showPage("gpu")
    }
    Tile {
      width: grid.cell
      sparkHeight: Style.space(40)
      title: page.mem.title; value: page.mem.value; sub: page.mem.sub
      values: Model.tileSeries(page.st, page.mem)
      min: page.mem.min; max: page.mem.max; ceiling: page.mem.ceiling
      tick: page.tick; formatSample: function(v) { return Model.tileSampleText(page.mem, v, page.strings.t("gpu.idle")) }
      foreground: page.fg; accent: page.accent; dataColor: page.root.dataColor; fontFamily: page.fontFamily
      hasCursor: page.focused === grid && grid.keyIndex === 2
      onClicked: page.root.showPage("memory")
    }
    Tile {
      width: grid.cell
      sparkHeight: Style.space(40)
      title: page.fans.title; value: page.fans.value; sub: page.fans.sub
      subExtra: page.fansPeaks.sub; tooltip: page.fansPeaks.tip
      values: Model.tileSeries(page.st, page.fans)
      min: page.fans.min; max: page.fans.max; ceiling: page.fans.ceiling
      tick: page.tick; formatSample: function(v) { return Model.tileSampleText(page.fans, v, page.strings.t("gpu.idle")) }
      foreground: page.fg; accent: page.accent; dataColor: page.root.dataColor; fontFamily: page.fontFamily
      hasCursor: page.focused === grid && grid.keyIndex === 3
      onClicked: page.root.showPage("fans")
    }
  }

  // ---- profiles ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("overview.profiles")
    hint: page.strings.t("overview.profiles.hint")
    legend: page.strings.t("overview.profiles.legend")
  }

  Flow {
    id: chipFlow
    visible: page.alive
    width: parent.width
    spacing: Style.space(5)

    // One keyboard stop: it starts on the active profile, ←/→ walk the
    // chips, Enter applies the focused one. The chips are rebuilt with
    // every status, so they are looked up when a key arrives.
    property int keyIndex: 0
    readonly property int keyCount: chipRepeater.count
    readonly property bool keyEnabled: keyCount > 0
    readonly property int keyAt: Focus.clamp(keyIndex, keyCount)
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, keyCount, dx) }
    function keyActivate() { Focus.activate(chipRepeater.itemAt(keyAt)) }
    function keyEnter() {
      var chips = Model.profileChips(page.st)
      for (var i = 0; i < chips.length; i++) if (chips[i].on) keyIndex = i
    }

    Repeater {
      id: chipRepeater
      model: Model.profileChips(page.st)
      Chip {
        required property var modelData
        required property int index
        readonly property bool isArmed: page.armed !== "" && page.armed === modelData.name
        readonly property bool arms: Model.armBeforeApply(page.st, modelData.name)
        hasCursor: page.focused === chipFlow && chipFlow.keyAt === index
        icon: modelData.icon
        text: modelData.label
        on: modelData.on
        warn: modelData.warn
        user: !modelData.builtin
        armed: isArmed
        foreground: page.fg
        accent: page.accent
        urgent: page.urgent
        fontFamily: page.fontFamily
        tooltipText: Model.profileChipTip(modelData, arms, {
          active: page.strings.t("profiles.active"),
          crashed: page.strings.t("profiles.crashed"),
          neverkept: page.strings.t("profiles.neverkept"),
          armed: page.strings.t("profiles.armed.tip")
        })
        onClicked: page.applyChip(modelData.name)
      }
    }
  }

  // The armed chip's warning: a full-width urgent caption directly under
  // the chips. Its line is always kept, so it appears and disappears
  // without moving anything.
  Item {
    visible: page.alive
    width: parent.width
    // Pulled up into the page spacing so it sits close under the chips.
    implicitHeight: Math.max(0, armedMetrics.height - Style.space(4))

    TextMetrics {
      id: armedMetrics
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
      text: "0"
    }
    Text {
      y: -Style.space(4)
      width: parent.width
      visible: page.armed !== ""
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: page.armed !== "" ? page.strings.t("overview.profiles.armed").arg(Model.plain(Model.profileLabel(page.armed))) : ""
      color: page.urgent
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }
}
