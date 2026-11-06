import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/gpu.js" as Gpu
import "../lib/chart.js" as ChartLib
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
  // The PL1 the profile sets against the one the driver kept.
  readonly property string powerHeld: Gpu.heldNote(gpuTune ? gpuTune.power_w : null, powerRow.value, strings.t("gpu.power.held"))
  readonly property var maxRow: Gpu.clockRow(st, "max")
  readonly property var minRow: Gpu.clockRow(st, "min")
  // The clocks as the daemon will validate them: the unflushed live batch,
  // then the profile's tune, then the hardware knob. The sliders show
  // these and clamp against them, so the pair sent is never min > max.
  readonly property var liveChanges: root.liveChanges
  readonly property var inflight: root.inflightChanges
  readonly property var shownMax: Gpu.shownClock("max", liveChanges, gpuTune, knobs, inflight)
  readonly property var shownMin: Gpu.shownClock("min", liveChanges, gpuTune, knobs, inflight)
  // Each program's VRAM as a share of the card's (info.json's ReBAR size,
  // else what is in use), with its engine time.
  readonly property var clients: Gpu.clientRows(st, info)
  readonly property string throttle: Gpu.throttleText(st)
  // The last throttle the daemon latched ("PL1, 4 min ago") and the
  // per-reason counts behind it (tooltip); both "" from an older daemon.
  readonly property string throttleLast: Gpu.throttleLastWhen(st)
  readonly property string throttleTip: Gpu.throttleTip(st)
  readonly property string throttleLine: throttle !== "" ? page.strings.t("gpu.throttle").arg(throttle)
    : page.strings.t("gpu.throttle.none") + (throttleLast !== "" ? " · " + page.strings.t("gpu.throttle.last").arg(throttleLast) : "")
  // The chart in the panel's data colour, all three lines; the temperature
  // goes urgent only while the GPU is hot (throttling, or at 90 °C). Runs
  // of up to two 0 MHz rc6 blips are held at the clock before them.
  readonly property var chartSeries: Gpu.chartSeries(st,
    { clock: String(root.dataColor), tempHot: String(root.urgent) },
    { clock: strings.t("gpu.chart.clock"), temp: strings.t("gpu.chart.temp"), power: strings.t("gpu.chart.power"),
      idle: strings.t("gpu.idle"), limit: strings.t("gpu.chart.limit"), clockMax: strings.t("gpu.chart.max"),
      trip: strings.t("gpu.chart.trip"), req: strings.t("gpu.chart.req"), vram: strings.t("gpu.vram") },
    ChartLib.holdBlips)
  // Three sliders share one readout width so their tracks line up; the
  // widest line is a note with its reset link, "650 MHz stock reset".
  readonly property real readoutWidth: Style.space(108)
  // The readout grammar's second-line words (lib/gpu.js powerNote and
  // clockNote).
  readonly property var noteTexts: ({
    stock: strings.t("gpu.stock"), stockValue: strings.t("gpu.stock.value"), now: strings.t("gpu.power.now"),
    floor: strings.t("gpu.clock.floor"), ceiling: strings.t("gpu.clock.ceiling"),
    driverMax: strings.t("cpu.clock.driver_max"), driverDefault: strings.t("cpu.clock.driver_default")
  })

  // One knob rule on every page: at stock with no value of its own the
  // knob is hollow (value null, the figure still printed as `readout`).
  function ownValue(set, shown, stock) {
    var v = Model.num(shown), st0 = Model.num(stock)
    return set || v === null || st0 === null || Math.abs(v - st0) >= 1 ? v : null
  }
  function shownText(v, unit) { return Model.num(v) === null ? "" : Model.fmt(v, 0) + unit }
  readonly property var powerShown: Model.shownLimit(stagedChanges, "gpu.power_w", gpuTune ? gpuTune.power_w : null, powerRow.value)
  readonly property bool powerSet: Model.stagedHas(stagedChanges, "gpu.power_w") || !!(gpuTune && Model.num(gpuTune.power_w) !== null)
  readonly property bool maxSet: Gpu.clockSet("max", liveChanges, gpuTune, inflight)
  readonly property bool minSet: Gpu.clockSet("min", liveChanges, gpuTune, inflight)

  // Every control goes through root.edit: safe values live, risky staged.
  function edit(key, value) { root.edit(key, value) }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  property int cursor: -1
  // Controls first, the reading (the chart) last.
  readonly property var focusables: [powerSlider, maxSlider, minSlider, profileSeg, chart]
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
  // The caption is hardware identity only; hovering the title and caption
  // shows the core voltage and what the PCIe link means (head.captionTip).
  Item {
    width: parent.width
    implicitHeight: header.implicitHeight

    PageHeader {
      id: header
      root: page.root
      width: parent.width
      title: page.strings.t("page.gpu")
      caption: page.st ? page.head.caption : page.strings.t("overview.offline")
      value: page.shown ? page.head.value : ""
      valueLabel: page.head.valueLabel
      valueUrgent: page.throttle !== ""
    }
    // Over the left (title and caption) part only; it takes no clicks.
    Item {
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: parent.width * 0.6
      HoverHandler { id: captionHover }
      Controls.ToolTip.visible: captionHover.hovered && page.shown && page.head.captionTip !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.head.captionTip
    }
  }

  // ---- no GPU ----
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
  // Three equal strips (clock, temperature, power); the window note
  // comes from the pushed history's sample count and tick, not a
  // constant. Hover (or the cursor, ←/→) reads a past sample.
  Chart {
    id: chart
    visible: page.shown
    hasCursor: page.focused === chart
    dim2: page.root.dim2
    tick: ChartLib.historyTick(page.st ? page.st.history : null)
    accent: page.accent
    width: parent.width
    height: Style.space(184)
    series: page.chartSeries
    weights: Gpu.CHART_WEIGHTS
    note: Gpu.windowText(page.st, page.strings.t("gpu.chart.last"))
    nowText: page.strings.t("gpu.chart.now")
    foreground: page.fg
    fontFamily: page.fontFamily
  }

  // ---- limits ----
  SectionLabel {
    visible: page.shown
    root: page.root
    width: parent.width
    text: page.strings.t("gpu.limits")
    // Instant (no hint) but for a PL1 above stock: the "?" says so, and the
    // PL1 row's readout says "staged" while one is raised or staged.
    info: page.strings.t("gpu.limits.info")
  }

  LimitSlider {
    id: powerSlider
    visible: page.shown
    width: parent.width
    hasCursor: page.focused === powerSlider
    wheelScrolls: page.root.scrollable
    wheelHint: page.strings.t("slider.wheel")
    onWheelPassed: page.root.wheelPassed()
    label: page.strings.t("gpu.power")
    value: page.ownValue(page.powerSet, page.powerShown, page.powerRow.stock)
    readout: page.shownText(page.powerShown, " W")
    staged: Model.stagedHas(page.stagedChanges, "gpu.power_w")
    // The section is instant; only a PL1 above stock waits, and the row
    // says so in the readout's second line while one is being raised or
    // is staged.
    stagedText: page.strings.t("gpu.staged")
    stock: page.powerRow.stock
    from: page.powerRow.min
    to: page.powerRow.max
    unit: " W"
    showRange: true
    // Past stock the track's tail is tinted: the card states no rated
    // maximum, so stock is the line.
    warnFrom: page.powerRow.stock
    emptyText: page.strings.t("gpu.stock")
    // Power above stock stages: the fill turns accent during a drag once
    // it passes stock, before the release stages it.
    stagedFrom: page.powerRow.stock
    // "150 W" over "stock · 43 W now" (the live draw, in words: the chart's
    // Power band has its history); off stock "150 W stock" and the reset
    // link, or "held at 150 W" when the driver clamped the profile's PL1.
    note: page.powerHeld !== "" ? page.powerHeld : Gpu.powerNote(page.powerRow.use, page.powerShown, stock, page.noteTexts)
    resetText: Gpu.offStock(page.powerShown, stock) || (page.gpuTune && Model.num(page.gpuTune.power_w) !== null) ? page.strings.t("gpu.reset") : ""
    readoutWidth: page.readoutWidth
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    labelWidth: page.root.labelWidth
    stockColor: page.root.stockColor
    onMoved: function(v) { page.edit("gpu.power_w", Math.round(v)) }
    // A cleared key: the daemon writes the stock value back.
    onReset: page.edit("gpu.power_w", null)
  }

  LimitSlider {
    id: maxSlider
    visible: page.shown
    width: parent.width
    hasCursor: page.focused === maxSlider
    wheelScrolls: page.root.scrollable
    wheelHint: page.strings.t("slider.wheel")
    onWheelPassed: page.root.wheelPassed()
    label: page.strings.t("gpu.max_clock")
    value: page.ownValue(page.maxSet, page.shownMax, page.maxRow.stock)
    readout: page.shownText(page.shownMax, " MHz")
    stock: page.maxRow.stock
    from: page.maxRow.min
    to: page.maxRow.max
    step: 50
    unit: " MHz"
    showRange: true
    // The firmware moves its own ceiling and floor: the note says whether
    // the value is stock, the profile's ("2400 MHz stock" after it) or the
    // firmware's, and "reset" is offered only while the profile sets it.
    note: Gpu.clockNote("max", page.shownMax, stock, page.maxSet, page.noteTexts)
    resetText: page.maxSet ? page.strings.t("gpu.reset") : ""
    readoutWidth: page.readoutWidth
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    labelWidth: page.root.labelWidth
    stockColor: page.root.stockColor
    onMoved: function(v) { page.edit("gpu.max_mhz", Gpu.clampClockEdit("max", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
    onReset: page.edit("gpu.max_mhz", null)
  }

  LimitSlider {
    id: minSlider
    visible: page.shown
    width: parent.width
    hasCursor: page.focused === minSlider
    wheelScrolls: page.root.scrollable
    wheelHint: page.strings.t("slider.wheel")
    onWheelPassed: page.root.wheelPassed()
    label: page.strings.t("gpu.min_clock")
    value: page.ownValue(page.minSet, page.shownMin, page.minRow.stock)
    readout: page.shownText(page.shownMin, " MHz")
    stock: page.minRow.stock
    from: page.minRow.min
    to: page.minRow.max
    step: 50
    unit: " MHz"
    showRange: true
    note: Gpu.clockNote("min", page.shownMin, stock, page.minSet, page.noteTexts)
    resetText: page.minSet ? page.strings.t("gpu.reset") : ""
    readoutWidth: page.readoutWidth
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    labelWidth: page.root.labelWidth
    stockColor: page.root.stockColor
    onMoved: function(v) { page.edit("gpu.min_mhz", Gpu.clampClockEdit("min", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
    onReset: page.edit("gpu.min_mhz", null)
  }

  // ---- power profile + throttle state ----
  Item {
    visible: page.shown
    width: parent.width
    implicitHeight: Math.max(profileRow.implicitHeight, throttleText.implicitHeight)

    Row {
      id: profileRow
      anchors.left: parent.left
      spacing: Style.space(8)
      // What the profiles do, on the label and the segments alike (a
      // HoverHandler sees the pointer over its children too).
      HoverHandler { id: profileHover }
      Controls.ToolTip.visible: profileHover.hovered
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.strings.t("gpu.profile.tip")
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

    // "no throttling · last PL1, 4 min ago" on one line when it fits,
    // else broken before "last" onto a second right-aligned line.
    TextMetrics {
      id: throttleMetrics
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
      text: page.throttleLine
    }
    Text {
      id: throttleText
      readonly property real room: Math.max(0, parent.width - profileRow.width - Style.space(10))
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: room
      horizontalAlignment: Text.AlignRight
      elide: Text.ElideLeft
      maximumLineCount: 2
      textFormat: Text.PlainText
      text: throttleMetrics.advanceWidth <= room ? page.throttleLine : page.throttleLine.replace(" · ", "\n")
      color: page.throttle === "" ? page.dim : page.urgent
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
      // Over the drawn text only, not the empty room left of it.
      MouseArea {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: parent.contentWidth
        hoverEnabled: true
        acceptedButtons: Qt.NoButton
        Controls.ToolTip.visible: containsMouse && page.throttleTip !== ""
        Controls.ToolTip.delay: 400
        Controls.ToolTip.text: page.throttleTip
      }
    }
  }

  // ---- clients ----
  // The bars are VRAM only (hint "VRAM"); the engine % stays text in the
  // value. What the bar measures is in the "?".
  SectionLabel {
    visible: page.shown
    root: page.root
    width: parent.width
    text: page.strings.t("gpu.clients")
    hint: page.clients.length > 0 ? page.strings.t("gpu.clients.hint") : ""
    info: page.strings.t("gpu.clients.info").arg(Gpu.shareOf(page.st, page.info, {
      share: page.strings.t("gpu.clients.col.share"),
      of: page.strings.t("gpu.clients.col.share_of"), ofUsed: page.strings.t("gpu.clients.col.share_of_used") }))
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

    // One row per program on the panel's meter grid: the name in the
    // label column (root.labelWidth), the share bar (the program's VRAM
    // as a share of the card's, Gpu.clientRows) from there to the value
    // column, and "6.7 GiB · 3 %" right-aligned in root.meterValueWidth.
    Item {
      id: client
      required property var modelData
      width: parent.width
      implicitHeight: Style.space(18)

      Text {
        id: clientName
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: page.root.labelWidth
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: String(client.modelData.name)
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Rectangle {
        id: clientBar
        anchors.left: clientName.right
        anchors.leftMargin: Style.space(8)
        anchors.right: clientValue.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        height: Style.space(6)
        radius: height / 2
        color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1)

        Rectangle {
          anchors.left: parent.left
          height: parent.height
          radius: parent.radius
          width: parent.width * client.modelData.share
          color: page.root.dataColor
          Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
        }
      }
      Text {
        id: clientValue
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: page.root.meterValueWidth
        horizontalAlignment: Text.AlignRight
        elide: Text.ElideLeft
        textFormat: Text.PlainText
        text: String(client.modelData.text)
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
  }
}
