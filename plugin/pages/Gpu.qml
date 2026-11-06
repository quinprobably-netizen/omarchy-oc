import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/gpu.js" as Gpu
import "../lib/focus.js" as Focus
import "../components"

// GPU page: the live chart (clock, temperature, power), the PL1 slider
// (live at or below stock, staged above), min/max clock sliders and the
// power profile (live), and the programs using the GPU.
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

  // info.json, fetched once per page load: vendor, PCIe link and ReBAR for
  // the caption. The page works without it.
  property var info: null

  readonly property var knobs: st && st.gpu && st.gpu.knobs ? st.gpu.knobs : null
  readonly property bool hasGpu: !!(st && st.caps && st.caps.gpu && knobs)
  readonly property bool shown: alive && hasGpu
  readonly property var profile: Model.profileEntry(st, root.active)
  readonly property var gpuTune: profile && profile.tune && profile.tune.gpu ? profile.tune.gpu : null
  readonly property var stagedChanges: root.staged ? root.staged.changes : null
  readonly property var head: Gpu.gpuHeadline(st, info)
  readonly property var powerRow: Gpu.powerRow(st)
  readonly property var maxRow: Gpu.clockRow(st, "max")
  readonly property var minRow: Gpu.clockRow(st, "min")
  // The clocks as the daemon will validate them: the unflushed live batch,
  // then the profile's tune, then the hardware knob. The sliders show
  // these and clamp against them, so the pair sent is never min > max.
  readonly property var liveChanges: root.liveChanges
  readonly property var inflight: root.inflightChanges
  readonly property var shownMax: Gpu.shownClock("max", liveChanges, gpuTune, knobs, inflight)
  readonly property var shownMin: Gpu.shownClock("min", liveChanges, gpuTune, knobs, inflight)
  readonly property var clients: Gpu.gpuClients(st)
  readonly property string throttle: Gpu.throttleText(st)
  // The power line: the foreground at 0.7, apart from the accent clock
  // line (root.powerColor is an accent tint and reads as the same colour
  // in a 1.5 px line). The PL1 slider's use strip matches it.
  readonly property color powerLine: Qt.rgba(fg.r, fg.g, fg.b, 0.7)
  readonly property var chartSeries: Gpu.chartSeries(st,
    { clock: String(root.clockColor), temp: String(root.tempColor), power: String(powerLine) },
    { clock: strings.t("gpu.chart.clock"), temp: strings.t("gpu.chart.temp"), power: strings.t("gpu.chart.power"),
      idle: strings.t("gpu.idle"), limit: strings.t("gpu.chart.limit") })
  // Three sliders share one readout width so their tracks line up; the
  // widest readout is "150 W · stock".
  readonly property real readoutWidth: Style.space(88)

  // Every control goes through root.edit: safe values live, risky staged.
  function edit(key, value) { root.edit(key, value) }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  property int cursor: -1
  readonly property var focusables: [powerSlider, maxSlider, minSlider, profileSeg]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  function fetchInfo() {
    root.client.request("info", null, function(ok, r) {
      if (page && ok && r && typeof r === "object") page.info = r
    })
  }

  Component.onCompleted: if (alive) fetchInfo()
  onAliveChanged: if (alive && info === null) fetchInfo()

  spacing: Style.space(8)

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.gpu")
    caption: page.st ? Gpu.captionWith(page.head.caption, Model.editNote(page.st)) : page.strings.t("overview.offline")
    value: page.shown ? page.head.value : ""
    valueLabel: page.head.valueLabel
    valueUrgent: page.throttle !== ""
  }

  // ---- offline / no GPU ----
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

  Text {
    visible: page.alive && !page.hasGpu
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.strings.t("gpu.unavailable")
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  // ---- chart ----
  // Three strips (clock, temperature, power); the window note comes from
  // the pushed history's sample count and tick, not a constant.
  Chart {
    visible: page.shown
    width: parent.width
    height: Style.space(114)
    series: page.chartSeries
    note: Gpu.windowText(page.st, page.strings.t("gpu.chart.last"))
    foreground: page.fg
    fontFamily: page.fontFamily
  }

  // ---- limits ----
  SectionLabel {
    visible: page.shown
    root: page.root
    width: parent.width
    text: page.strings.t("gpu.limits")
    // Above stock the PL1 is staged; with no stock figure every change is.
    hint: page.powerRow.stock !== null ? page.strings.t("gpu.limits.hint") : page.strings.t("gpu.limits.hint.nostock")
  }

  LimitSlider {
    id: powerSlider
    visible: page.shown
    width: parent.width
    hasCursor: page.focused === powerSlider
    label: page.strings.t("gpu.power")
    value: Model.shownLimit(page.stagedChanges, "gpu.power_w", page.gpuTune ? page.gpuTune.power_w : null, page.powerRow.value)
    staged: Model.stagedHas(page.stagedChanges, "gpu.power_w")
    stagedText: page.strings.t("gpu.staged")
    stock: page.powerRow.stock
    use: page.powerRow.use
    from: page.powerRow.min
    to: page.powerRow.max
    unit: " W"
    showRange: true
    emptyText: page.strings.t("gpu.stock")
    // "150 W · stock" while the limit in force is the stock one.
    readout: Gpu.powerReadout(value, stock, staged, page.strings.t("gpu.stock"))
    readoutWidth: page.readoutWidth
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    labelWidth: page.root.labelWidth
    // The use strip is the same colour as the chart's power line.
    useColor: page.powerLine
    stockColor: page.root.stockColor
    onMoved: function(v) { page.edit("gpu.power_w", Math.round(v)) }
  }

  LimitSlider {
    id: maxSlider
    visible: page.shown
    width: parent.width
    hasCursor: page.focused === maxSlider
    label: page.strings.t("gpu.max_clock")
    value: page.shownMax
    stock: page.maxRow.stock
    from: page.maxRow.min
    to: page.maxRow.max
    step: 50
    unit: " MHz"
    showRange: true
    readoutWidth: page.readoutWidth
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    labelWidth: page.root.labelWidth
    stockColor: page.root.stockColor
    onMoved: function(v) { page.edit("gpu.max_mhz", Gpu.clampClockEdit("max", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
  }

  LimitSlider {
    id: minSlider
    visible: page.shown
    width: parent.width
    hasCursor: page.focused === minSlider
    label: page.strings.t("gpu.min_clock")
    value: page.shownMin
    stock: page.minRow.stock
    from: page.minRow.min
    to: page.minRow.max
    step: 50
    unit: " MHz"
    showRange: true
    readoutWidth: page.readoutWidth
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    labelWidth: page.root.labelWidth
    stockColor: page.root.stockColor
    onMoved: function(v) { page.edit("gpu.min_mhz", Gpu.clampClockEdit("min", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
  }

  // ---- power profile + throttle state ----
  Item {
    visible: page.shown
    width: parent.width
    implicitHeight: profileRow.implicitHeight

    Row {
      id: profileRow
      anchors.left: parent.left
      spacing: Style.space(8)
      RowLabel {
        root: page.root
        anchors.verticalCenter: parent.verticalCenter
        text: page.strings.t("gpu.profile")
      }
      Segmented {
        id: profileSeg
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === profileSeg
        // The driver's "base" profile is its default, so the segment says so.
        options: Gpu.profileOptions(page.knobs, { base: page.strings.t("gpu.profile.base") })
        value: page.knobs ? String(page.knobs.power_profile || "") : ""
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
        onChanged: function(v) { page.edit("gpu.power_profile", v) }
      }
    }

    Text {
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Math.max(0, parent.width - profileRow.width - Style.space(10))
      horizontalAlignment: Text.AlignRight
      elide: Text.ElideLeft
      textFormat: Text.PlainText
      text: page.throttle === "" ? page.strings.t("gpu.throttle.none") : page.strings.t("gpu.throttle").arg(page.throttle)
      color: page.throttle === "" ? page.dim : page.urgent
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // ---- clients ----
  SectionLabel {
    visible: page.shown
    root: page.root
    width: parent.width
    text: page.strings.t("gpu.clients")
    hint: page.clients.length > 0 ? page.strings.t("gpu.clients.hint") : ""
  }

  Text {
    visible: page.shown && page.clients.length === 0
    width: parent.width
    textFormat: Text.PlainText
    text: page.strings.t("gpu.clients.none")
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  Repeater {
    model: page.shown ? page.clients : []

    // One row per program: name | engine-time bar | VRAM | %. The bar is
    // the same 6 px track as the Memory page's usage rows, so a share of
    // the GPU reads the same way a share of RAM does.
    Item {
      id: client
      required property var modelData
      width: parent.width
      implicitHeight: Style.space(18)

      Text {
        id: clientName
        anchors.left: parent.left
        anchors.right: clientBar.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: String(client.modelData.name)
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Rectangle {
        id: clientBar
        anchors.right: clientVram.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(96)
        height: Style.space(6)
        radius: height / 2
        color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1)

        Rectangle {
          anchors.left: parent.left
          height: parent.height
          radius: parent.radius
          width: parent.width * Math.max(0, Math.min(1, Number(client.modelData.busy) / 100))
          color: page.accent
          Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
        }
      }
      Text {
        id: clientVram
        anchors.right: clientBusy.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(64)
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: Gpu.fmtVram(client.modelData.vram)
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Text {
        id: clientBusy
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(40)
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: Model.fmt(client.modelData.busy, 0, " %")
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
  }
}
