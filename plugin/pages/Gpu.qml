import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/gpu.js" as Gpu
import "../lib/cpu.js" as CpuLib
import "../lib/chart.js" as ChartLib
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens
import "../lib/sections.js" as Sections
import "../components"

// GPU page (the A+B layout): a header with the temperature and board
// power, then four collapsed Sections that each read as one line and open
// in place:
//   Limits          the PL1 slider (live at or below stock, staged above)
//                   and the min/max clock sliders (live)
//   Power profile   xe's profile (live), "Default"; open, the throttle
//                   line beside the segments
// While the GPU throttles the header says why under its figure
// ("throttling: PL1", urgent); nothing is said while it does not.
//   Live charts     the live chart (clock, temperature, power)
//   Using the GPU   the programs on the GPU, by VRAM
// Every section starts closed; what the user opens stays open for the
// session (lib/sections.js). Under them "GPU test", a door to the Test
// page's GPU tab (as the CPU page's test lines).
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
  readonly property string sans: root.sansFamily
  readonly property int small: root.typeSmall
  readonly property int noteSize: Math.max(Style.font.caption, root.typeSmall - 1)
  readonly property color labelColor: Qt.rgba(fg.r, fg.g, fg.b, 0.78)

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
  // The clock in the panel's data tint, temperature and power neutral
  // (tempColor / powerColor, as on the CPU and Test pages); the temperature
  // goes urgent only while the GPU is hot (throttling, or at 90 °C). Runs
  // of up to two 0 MHz rc6 blips are held at the clock before them.
  readonly property var chartSeries: Gpu.chartSeries(st,
    { clock: String(root.dataColor), temp: String(root.tempColor), tempHot: String(root.urgent), power: String(root.powerColor) },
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
  readonly property var profileOptions: Gpu.profileOptions(knobs, { base: strings.t("gpu.profile.base") })
  readonly property string profileValue: knobs ? String(knobs.power_profile || "") : ""
  // Off stock (the setting the card booted with, Gpu.stockProfile /
  // clockRow / powerRow): the Sections' values in accent, the stock in
  // their tooltip. A limit counts only while the profile sets it.
  readonly property string profileStock: Gpu.stockProfile(st)
  readonly property bool profileOff: Gpu.profileChanged(profileValue, profileStock)
  readonly property var limitsOff: ({
    power: page.powerShown, powerOff: Gpu.limitOff(page.powerSet, page.powerShown, page.powerRow.stock), powerStock: page.powerRow.stock,
    max: page.shownMax, maxOff: Gpu.limitOff(page.maxSet, page.shownMax, page.maxRow.stock), maxStock: page.maxRow.stock,
    min: page.shownMin, minOff: Gpu.limitOff(page.minSet, page.shownMin, page.minRow.stock), minStock: page.minRow.stock
  })
  // What a change does, the CPU page's grammar (lib/cpu.js editHint):
  // "applies now · saves to Custom"; a PL1 above stock waits for Apply,
  // and the Limits hint says so while one is staged.
  readonly property var hintWords: ({
    live: strings.t("cpu.hint.live"), liveBare: strings.t("cpu.hint.live_bare"),
    staged: strings.t("cpu.hint.staged"), stagedBare: strings.t("cpu.hint.staged_bare") })
  readonly property string liveHint: CpuLib.editHint(false, CpuLib.editTarget(st, root.active, Model.profileLabel), null, hintWords)
  readonly property string stagedHint: CpuLib.editHint(true, "", st ? st.confirm_seconds : null, hintWords)
  readonly property string wasWord: strings.t("cpu.summary.was")

  // Every control goes through root.edit: safe values live, risky staged.
  function edit(key, value) { root.edit(key, value) }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // Top to bottom: each Section's header, then (while it is open) its
  // controls; a closed section's controls are not visible, so Tab goes
  // from header to header.
  property int cursor: -1
  readonly property var focusables: [].concat(
    limitSection.keys([powerSlider, maxSlider, minSlider]),
    profileSection.keys([profileSeg]),
    historySection.keys([chart]),
    clientSection.keys([]),
    [testRow])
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

  spacing: 0

  // ---- header ----
  // The caption is hardware identity only; hovering the title and caption
  // shows the core voltage and what the PCIe link means (head.captionTip).
  // The figure: temperature and board power ("40 °C  42 W"), urgent while
  // the GPU throttles, with the reason under it then ("throttling: PL1").
  // The second subtitle line says where an edit goes ("Perf is active ·
  // editing saves a copy as Custom", PageHeader editNote).
  Item {
    width: parent.width
    implicitHeight: header.implicitHeight

    PageHeader {
      id: header
      root: page.root
      width: parent.width
      title: page.strings.t("page.gpu")
      caption: page.st ? page.head.caption : page.strings.t("overview.offline")
      editNote: true
      valueParts: page.shown ? Gpu.figure(page.st) : []
      valueLabelParts: page.shown ? Gpu.throttleHeader(page.throttle, page.strings.t("gpu.throttle")) : []
      valueUrgent: page.throttle !== ""
    }
    // Over the left (title and caption) part only, above the edit note; it
    // takes no clicks.
    Item {
      anchors.left: parent.left
      anchors.top: parent.top
      height: header.topHeight
      width: parent.width * 0.6
      HoverHandler { id: captionHover }
      Controls.ToolTip.visible: captionHover.hovered && page.shown && page.head.captionTip !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.head.captionTip
    }
  }

  Item { width: 1; height: Style.space(12) }

  // ---- no GPU ----
  Text {
    visible: page.alive && !page.hasGpu
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.strings.t("gpu.unavailable")
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.small
  }

  // ---- Limits ----
  // Instant but for a PL1 above stock: the info says so, and the PL1 row's
  // readout says "staged" while one is raised or staged.
  Section {
    id: limitSection
    visible: page.shown
    root: page.root
    width: parent.width
    divider: false
    hasCursor: page.focused === limitSection.header
    name: page.strings.t("gpu.limits")
    // "PL1 150 W · 1000–2400 MHz" ("· stock" while none is off stock).
    summaryParts: Gpu.limitsSummary(page.limitsOff, { stock: page.strings.t("gpu.stock"), was: page.wasWord, budget: Gpu.SUMMARY_CHARS + 4 })
    changed: Gpu.limitsChanged(page.limitsOff)
    stock: Gpu.limitsStockText(page.powerRow.stock, page.maxRow.stock, page.minRow.stock)
    hint: Model.stagedHas(page.stagedChanges, "gpu.power_w") ? page.stagedHint : page.liveHint
    info: page.strings.t("gpu.limits.info")
    expanded: Sections.isOpen("gpu.limits")
    onToggled: function(open) { Sections.setOpen("gpu.limits", open) }
    contentSpacing: Style.space(6)

    LimitSlider {
      id: powerSlider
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
      sansFamily: page.sans; labelSize: page.small; noteSize: page.noteSize; labelColor: page.labelColor
      labelWidth: page.root.labelWidth
      fillColor: page.root.dataColor
      stockColor: page.root.stockColor
      onMoved: function(v) { page.edit("gpu.power_w", Math.round(v)) }
      // A cleared key: the daemon writes the stock value back.
      onReset: page.edit("gpu.power_w", null)
    }

    LimitSlider {
      id: maxSlider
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
      sansFamily: page.sans; labelSize: page.small; noteSize: page.noteSize; labelColor: page.labelColor
      labelWidth: page.root.labelWidth
      fillColor: page.root.dataColor
      stockColor: page.root.stockColor
      onMoved: function(v) { page.edit("gpu.max_mhz", Gpu.clampClockEdit("max", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
      onReset: page.edit("gpu.max_mhz", null)
    }

    LimitSlider {
      id: minSlider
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
      sansFamily: page.sans; labelSize: page.small; noteSize: page.noteSize; labelColor: page.labelColor
      labelWidth: page.root.labelWidth
      fillColor: page.root.dataColor
      stockColor: page.root.stockColor
      onMoved: function(v) { page.edit("gpu.min_mhz", Gpu.clampClockEdit("min", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
      onReset: page.edit("gpu.min_mhz", null)
    }
  }

  // ---- Power profile + throttle state ----
  // The summary: the profile alone ("Default"; a throttle is the header's).
  // Open: the profile's segments and the throttle line with the last
  // latched throttle and, on hover, every reason's count since the daemon
  // started.
  Section {
    id: profileSection
    visible: page.shown
    root: page.root
    width: parent.width
    hasCursor: page.focused === profileSection.header
    name: page.strings.t("gpu.profile")
    summaryParts: Gpu.profileSummary(page.profileOptions, page.profileValue, page.profileOff,
      Gpu.profileLabel(page.profileOptions, page.profileStock), { was: page.wasWord })
    hint: page.liveHint
    changed: page.profileOff
    stock: Gpu.profileLabel(page.profileOptions, page.profileStock)
    info: page.strings.t("gpu.profile.tip")
    expanded: Sections.isOpen("gpu.profile")
    onToggled: function(open) { Sections.setOpen("gpu.profile", open) }

    // The section's name is the row's: the segments stand alone, the
    // throttle line right of them ("no throttling · last 4 min ago",
    // wrapping when long; every reason's count and time on hover).
    Item {
      width: parent.width
      implicitHeight: Math.max(profileSeg.implicitHeight, throttleText.implicitHeight)
      Segmented {
        id: profileSeg
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === profileSeg
        // The driver's "base" profile is its default, so the segment says so.
        options: page.profileOptions
        value: page.profileValue
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small
        onChanged: function(v) { page.edit("gpu.power_profile", v) }
      }
      Text {
        id: throttleText
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(0, parent.width - profileSeg.width - Style.space(16))
        horizontalAlignment: Text.AlignRight
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: page.throttleLine
        color: page.throttle === "" ? page.dim : page.urgent
        font.family: page.sans
        font.pixelSize: page.noteSize
        HoverHandler { id: throttleHover }
        Controls.ToolTip.visible: throttleHover.hovered && page.throttleTip !== ""
        Controls.ToolTip.delay: 400
        Controls.ToolTip.text: page.throttleTip
      }
    }
  }

  // ---- Live charts (Section "History" in the code) ----
  // Three equal strips (clock, temperature, power); the window note
  // comes from the pushed history's sample count and tick, not a
  // constant. Hover (or the cursor, ←/→) reads a past sample. Closed, the
  // clock and core voltage now ("700 MHz · 0.64 V", volts as on the CPU
  // page).
  Section {
    id: historySection
    visible: page.shown
    root: page.root
    width: parent.width
    hasCursor: page.focused === historySection.header
    name: page.strings.t("gpu.history")
    summaryParts: Gpu.historySummary(page.st, page.strings.t("gpu.idle"))
    expanded: Sections.isOpen("gpu.history")
    onToggled: function(open) { Sections.setOpen("gpu.history", open) }

    Chart {
      id: chart
      hasCursor: page.focused === chart
      dim2: page.root.dim2
      tick: ChartLib.historyTick(page.st ? page.st.history : null)
      accent: page.accent
      width: parent.width
      // The CPU chart's height and equal bands (lib/chart.js).
      height: Style.space(ChartLib.LIVE_HEIGHT)
      series: page.chartSeries
      weights: ChartLib.BAND_WEIGHTS
      note: Gpu.windowText(page.st, page.strings.t("gpu.chart.last"))
      nowText: page.strings.t("gpu.chart.now")
      foreground: page.fg
      fontFamily: page.fontFamily
      sansFamily: page.sans
      labelSize: page.noteSize
      fillColor: "transparent"
    }
  }

  // ---- Using the GPU ----
  // Closed, the program holding the most VRAM ("llama-server 6.7 GiB +2
  // more").
  // Open, every program: the bars are VRAM only (hint "VRAM"); the engine
  // % stays text in the value. What the bar measures is in the info.
  Section {
    id: clientSection
    visible: page.shown
    root: page.root
    width: parent.width
    hasCursor: page.focused === clientSection.header
    name: page.strings.t("gpu.clients")
    summaryParts: Gpu.clientsSummary(page.clients, { none: page.strings.t("gpu.clients.nothing"), more: page.strings.t("gpu.clients.more") })
    hint: page.clients.length > 0 ? page.strings.t("gpu.clients.hint") : ""
    info: page.strings.t("gpu.clients.info").arg(Gpu.shareOf(page.st, page.info, {
      share: page.strings.t("gpu.clients.col.share"),
      of: page.strings.t("gpu.clients.col.share_of"), ofUsed: page.strings.t("gpu.clients.col.share_of_used") }))
    expanded: Sections.isOpen("gpu.clients")
    onToggled: function(open) { Sections.setOpen("gpu.clients", open) }
    contentSpacing: Style.space(8)

    Text {
      visible: page.clients.length === 0
      width: parent.width
      textFormat: Text.PlainText
      text: page.strings.t("gpu.clients.none")
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.small
    }

    Repeater {
      model: page.shown ? page.clients : []

      // One row per program on the panel's meter grid: the name in the
      // label column (root.labelWidth), the share bar (the program's VRAM
      // as a share of the card's, Gpu.clientRows) from there to the value
      // column, and "6.7 GiB · 3 %" right-aligned (figures mono).
      Item {
        id: client
        required property var modelData
        width: parent.width
        implicitHeight: Math.max(clientName.implicitHeight, clientValue.implicitHeight)

        Text {
          id: clientName
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          width: page.root.labelWidth
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: String(client.modelData.name)
          color: page.labelColor
          font.family: page.sans
          font.pixelSize: page.small
        }
        Rectangle {
          id: clientBar
          anchors.left: clientName.right
          anchors.leftMargin: Style.space(8)
          anchors.right: valueSlot.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          height: Math.max(3, Style.space(4))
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
        Item {
          id: valueSlot
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          width: Math.max(page.root.meterValueWidth, clientValue.implicitWidth)
          height: clientValue.implicitHeight
          Segments {
            id: clientValue
            anchors.right: parent.right
            root: page.root
            size: page.small
            parts: Tokens.parts(String(client.modelData.text))
          }
        }
      }
    }
  }

  // ---- the Test page's door ----
  // As the CPU page's test lines: a door to the Test page (a sub-page:
  // "‹ GPU" comes back here) on its GPU tab.
  Item { visible: page.shown; width: 1; height: Style.space(20) }
  DoorRow {
    id: testRow
    root: page.root
    visible: page.shown
    hasCursor: page.focused === testRow
    name: page.strings.t("gpu.test.title")
    onOpened: page.root.openPage("test", { kind: "gpu" })
  }
}
