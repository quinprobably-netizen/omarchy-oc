import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/gpu.js" as Gpu
import "../lib/cpu.js" as CpuLib
import "../lib/chart.js" as ChartLib
import "../lib/focus.js" as Focus
import "../lib/live.js" as Live
import "../lib/tokens.js" as Tokens
import "../components"

// GPU page (the owner's approved mockup, profmock/gpu*.png), everything
// open on one screen:
//
//   GPU
//   Arc A580 · Perf active · edits save a copy as Custom
//   Clock   ~~~~ - - -                           700 MHz / 2400 max
//   Temp    ~~~~ - - -                 41 °C · mem 50 °C / 100 trip
//   Power   ~~~~ - - -                              42 W / 150 PL1
//   last 2 min                                0.65 V · awake 39 %
//   Limits
//   Power (PL1) / Max clock / Min clock sliders ("above 150 W needs Apply";
//   "capped by PL4 · a higher PL1 adds nothing" once another limit throttled it)
//   Power profile
//   [Default | Power saving]          Power saving: slower ramp, lower floor
//   Using the GPU                          VRAM 0.8 / 8.0 GiB · 3 apps
//   Hyprland                                       343 MiB  0.8 % busy
//   GPU test                                    compute + VRAM · 1 min ›
//   the bottom slot: the page's last live edit (dim text), or the Apply bar
//
// The temperature and power are the chart's readouts, not repeated in the
// header; while the GPU throttles the header says so on the title's line
// in urgent ("throttling: PL1"), nothing while it does not. The memory
// temperature is in the Temp readout only (no second line). The bottom
// slot is the CPU page's (StageBar inPage).
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, never on `alive` (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  // A GPU write the daemon reported failed (sysfs, Client.keyErrors):
  // the row says "not applied" instead of its usual tail.
  readonly property var rowErrors: root.keyErrors
  function rowError(key) { return rowErrors && Object.prototype.hasOwnProperty.call(rowErrors, key) ? rowErrors[key] : "" }
  readonly property string failedWord: strings.t("cpu.limit.failed")
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property color accent: root.accent
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily
  readonly property string sans: root.sansFamily
  readonly property int small: root.typeSmall
  readonly property int noteSize: Math.max(Commons.Style.font.caption, root.typeSmall - 1)

  // info.json, fetched once per page load: vendor, PCIe link and ReBAR for
  // the name's tooltip. The page works without it.
  property var info: null

  readonly property var knobs: st && st.gpu && st.gpu.knobs ? st.gpu.knobs : null
  readonly property bool hasGpu: !!(st && st.caps && st.caps.gpu && knobs)
  readonly property bool shown: alive && hasGpu
  readonly property var profile: Model.profileEntry(st, root.active)
  readonly property var gpuTune: profile && profile.tune && profile.tune.gpu ? profile.tune.gpu : null
  // What waits for Apply, and what it just applied (Client.appliedChanges).
  readonly property var stagedChanges: Object.assign({}, root.appliedChanges, root.staged ? root.staged.changes : null)
  readonly property var head: Gpu.gpuHeadline(st, info)
  readonly property var powerRow: Gpu.powerRow(st)
  // The PL1 the profile sets against the one the driver kept.
  readonly property string powerCap: Gpu.powerCap(st)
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
  readonly property var clients: Gpu.clientRows(st, info)
  readonly property int clientsShown: 4
  // Every program, not only the rows clientRows keeps.
  readonly property int clientCount: Gpu.clientList(st).length
  readonly property string throttle: Gpu.throttleText(st)
  readonly property string throttleTip: Gpu.throttleTip(st)
  readonly property var strips: Gpu.strips(st, ChartLib.holdBlips, {
    clock: strings.t("gpu.chart.clock"), temp: strings.t("gpu.chart.temp"), power: strings.t("gpu.chart.power"),
    max: strings.t("gpu.chart.max"), trip: strings.t("gpu.chart.trip"), pl1: strings.t("gpu.chart.pl1"), idle: strings.t("gpu.idle"),
    mem: strings.t("gpu.vram") })
  // Every strip's readout as wide as the widest one's: the plots share one
  // width and one time axis.
  readonly property real chartReadout: {
    void stripRepeater.count
    var w = 0
    for (var i = 0; i < stripRepeater.count; i++) {
      var s = stripRepeater.itemAt(i)
      if (s) w = Math.max(w, s.readoutNeed)
    }
    return Math.max(Commons.Style.space(120), Math.ceil(w) + Commons.Style.space(12))
  }
  property int chartCursor: -1
  readonly property int sampleCount: st && st.history && st.history.t ? st.history.t.length : 0
  readonly property real chartTick: ChartLib.historyTick(st ? st.history : null)
  // The sliders' value column (components/LimitSlider.qml): figures
  // right-aligned in the widest, the column as wide as the widest row
  // needs, so the tracks run up to it and end together.
  readonly property var sliderItems: [powerSlider, maxSlider, minSlider]
  readonly property real figureColumn: Math.ceil(Math.max(powerSlider.figureNeed, maxSlider.figureNeed, minSlider.figureNeed))
  readonly property real readoutWidth: Math.max(Commons.Style.space(90),
    Math.ceil(figureColumn + Math.max(powerSlider.restNeed, maxSlider.restNeed, minSlider.restNeed)))
  function wasTail(value) { return Model.num(value) !== null ? readoutWords.was.arg(readoutWords.stock).arg(Model.fmt(value, 0)) : "" }
  readonly property var noteTexts: ({
    stock: strings.t("gpu.stock"), stockValue: strings.t("gpu.stock.value"), now: strings.t("gpu.power.now"),
    floor: strings.t("gpu.clock.floor"), ceiling: strings.t("gpu.clock.ceiling"),
    driverMax: strings.t("cpu.clock.driver_max"), driverDefault: strings.t("cpu.clock.driver_default")
  })
  readonly property var readoutWords: ({ stock: strings.t("cpu.readout.stock"), was: strings.t("cpu.readout.was") })
  // The edits no status shows yet: a power limit up to stock on its way to
  // the daemon, or one above it that waits for Apply.
  readonly property var powerEdits: Object.assign({}, inflight, liveChanges, stagedChanges)
  readonly property var powerShown: Model.shownLimit(powerEdits, "gpu.power_w", gpuTune ? gpuTune.power_w : null, powerRow.value)
  readonly property bool powerStaged: Model.stagedHas(stagedChanges, "gpu.power_w")
  readonly property bool powerSet: Model.num(Model.stagedHas(powerEdits, "gpu.power_w") ? powerEdits["gpu.power_w"]
    : gpuTune ? gpuTune.power_w : null) !== null
  readonly property bool maxSet: Gpu.clockSet("max", liveChanges, gpuTune, inflight)
  readonly property bool minSet: Gpu.clockSet("min", liveChanges, gpuTune, inflight)
  readonly property var profileOptions: Gpu.profileOptions(knobs, { base: strings.t("gpu.profile.base") })
  readonly property string profileValue: knobs ? String(knobs.power_profile || "") : ""
  // A live section says nothing on its line (an edit just applies); a PL1
  // above stock waits for Apply and opens the Keep window, said under it
  // (lib/cpu.js editHint).
  readonly property var hintWords: ({
    staged: strings.t("cpu.hint.staged"), stagedBare: strings.t("cpu.hint.staged_bare") })
  readonly property string editTarget: CpuLib.editTarget(st, root.active, Model.profileLabel)
  readonly property string stagedHint: CpuLib.editHint(true, "", st ? st.confirm_seconds : null, hintWords)

  // ---- the bottom slot ----
  property var lastEdit: Live.edit()
  readonly property string restText: CpuLib.slotText(lastEdit, st ? st.message : "")
  readonly property var editLabels: ({
    "gpu.power_w": strings.t("gpu.power"), "gpu.max_mhz": strings.t("gpu.max_clock"), "gpu.min_mhz": strings.t("gpu.min_clock"),
    "gpu.power_profile": strings.t("gpu.profile") })
  readonly property var stageLabels: ({
    "smu.fast_w": strings.t("cpu.ppt_fast"), "smu.slow_w": strings.t("cpu.ppt_slow"), "smu.stapm_w": strings.t("cpu.stapm"),
    "smu.tctl_c": strings.t("cpu.tctl"), "smu.tdc_a": strings.t("cpu.tdc"), "smu.edc_a": strings.t("cpu.edc"),
    "smu.soc_tdc_a": strings.t("cpu.soc_tdc"), "smu.soc_edc_a": strings.t("cpu.soc_edc"),
    "gpu.power_w": strings.t("gpu.power"),
    co_core: strings.t("stage.label.co_core"), co_all: strings.t("stage.label.co_all") })
  readonly property var stageWords: ({
    holds: strings.t("stage.does.holds"), keep: strings.t("stage.does.keep"), both: strings.t("stage.does.both"),
    stock: strings.t("stage.event.stock") })

  // Every control goes through root.edit: safe values live, risky staged.
  // A live one is the slot's last event ("Max clock → 2200 MHz · saved to
  // Custom").
  function edit(key, value, shown) {
    if (!Model.isRisky(key, value, root.stockGpuW)) {
      var unit = key.indexOf("_mhz") > 0 ? " MHz" : key === "gpu.power_w" ? " W" : ""
      var echo = "Applied \"" + (profile && profile.builtin ? CpuLib.forkName(st) : root.active) + "\""
      Live.setEdit(CpuLib.editEvent(editLabels[key] || key, shown !== undefined ? shown : value, unit, editTarget,
        { saved: strings.t("stage.event.saved"), stock: strings.t("stage.event.stock") }), st ? st.message : "", echo)
      lastEdit = Live.edit()
    }
    root.edit(key, value)
  }
  function applyStaged() {
    Live.setEdit(null)
    lastEdit = null
    applying = true
    root.applyStaged()
  }

  // ---- filling the panel: the bottom slot sits at its foot ----
  readonly property Item flick: {
    var p = page.parent
    while (p && !("contentY" in p)) p = p.parent
    return p
  }
  readonly property real viewHeight: flick ? flick.height : 0
  readonly property real topInView: page.parent ? page.parent.y : 0
  // The key legend Panel.qml pins over the foot while a keyboard cursor
  // is in use: the slot moves up out of its way.
  readonly property real legendRoom: root.textEditing || cursor >= 0 || root.barCursor >= 0 || root.cursorActive ? Commons.Style.space(18) : 0

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  property int cursor: -1
  readonly property var focusables: [chartBox, powerSlider, maxSlider, minSlider, profileSeg, testRow, slot.discardItem, slot.applyItem]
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
  // The page is built only while the daemon is there (Panel.qml).
  Component.onCompleted: fetchInfo()

  spacing: 0

  // The panel's toast at the foot would cover the bottom slot while it
  // speaks (the page's own edit, or the Apply bar); otherwise the daemon's
  // message toasts as on every page, an Apply's own result included.
  property bool applying: false
  Connections {
    target: page.root
    function onToastTextChanged() {
      if (page.root.toastText !== "" && (page.restText !== "" || (Model.stagedCount(page.root.staged) > 0 && !page.applying)))
        Qt.callLater(page.root.dropToast)
    }
    function onStagedChanged() { page.applying = false }
  }

  component SegCaption: Text {
    textFormat: Text.PlainText
    color: page.root.dim2
    font.family: page.sans
    font.pixelSize: page.noteSize
  }

  Column {
    id: body
    width: parent.width
    spacing: 0

    // ---- header: the title and the subtitle; "throttling: PL1" on the
    // title's line in urgent while the GPU throttles (the temperature and
    // power are the chart's readouts, not repeated here) ----
    Item {
      width: parent.width
      implicitHeight: header.implicitHeight
      PageHeader {
        id: header
        root: page.root
        width: parent.width
        title: page.strings.t("page.gpu")
        caption: !page.st ? page.strings.t("overview.offline") : ""
        valueParts: page.shown ? Gpu.throttleHeader(page.throttle, page.strings.t("gpu.throttle")) : []
        valueUrgent: page.throttle !== ""
      }
      // The throttle counts since the daemon started, over the words.
      Item {
        anchors.right: parent.right
        width: parent.width * 0.4
        height: header.implicitHeight
        HoverHandler { id: figureHover }
        LazyTip {
          shown: figureHover.hovered && page.throttleTip !== ""
          delay: 400
          text: page.throttleTip
          maxWidth: Commons.Style.space(320)
        }
      }
    }
    Item { visible: noteStrip.visible; width: 1; height: Commons.Style.space(4) }
    // "Arc A580 · Perf active · …"; the board, PCIe link and ReBAR, the
    // core voltage and what the link means on hover.
    EditStrip {
      id: noteStrip
      root: page.root
      visible: shown
      width: parent.width
      lead: page.st && page.st.gpu && page.st.gpu.name ? Model.plain(page.st.gpu.name) : ""
      HoverHandler { id: nameHover }
      LazyTip {
        shown: nameHover.hovered && page.shown
        delay: 500
        text: [page.head.caption, page.head.captionTip, page.strings.t("cpu.strip.tip")].filter(function(s) { return s !== "" }).join("\n")
        maxWidth: Commons.Style.space(320)
      }
    }

    Item { visible: page.alive; width: 1; height: Commons.Style.space(8) }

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

    // ---- the live chart ----
    Item {
      id: chartBox
      visible: page.shown
      width: parent.width
      implicitHeight: chartColumn.implicitHeight
      function keyStep(dx) {
        var n = page.sampleCount
        if (n < 2) return
        var i = page.chartCursor < 0 ? n - 1 : page.chartCursor
        i = Math.max(0, Math.min(n - 1, i + dx * 5))
        page.chartCursor = i >= n - 1 && dx > 0 ? -1 : i
      }
      function keyActivate() { page.chartCursor = -1 }
      CursorRing { visible: page.focused === chartBox; foreground: page.fg; accent: page.accent }
      Column {
        id: chartColumn
        width: parent.width
        // A count again: the strip under the pointer outlives the status.
        Repeater {
          id: stripRepeater
          model: page.strips.length
          LiveStrip {
            required property int index
            readonly property var modelData: page.strips[index]
            width: chartColumn.width
            height: Commons.Style.space(44)
            root: page.root
            label: modelData.label
            values: modelData.values
            values2: modelData.values2
            line2: modelData.line2 !== false
            names: modelData.names || []
            unitEach: !!modelData.unitEach
            max: modelData.max
            limitAt: modelData.limitAt
            now: modelData.now
            lim: modelData.lim
            hot: modelData.hot
            unit: modelData.unit
            readoutWidth: page.chartReadout
            cursorIndex: page.chartCursor
            ageText: page.chartCursor >= 0 ? ChartLib.agoText(ChartLib.secondsAgo(page.chartCursor, page.sampleCount, page.chartTick), "") : ""
            onHovered: function(i) { page.chartCursor = i >= page.sampleCount - 1 ? -1 : i }
          }
        }
        Item {
          width: parent.width
          implicitHeight: Commons.Style.space(16)
          // The window the plots cover; the core voltage and how much of
          // the time the GPU is awake on the right.
          SegCaption {
            readonly property string span: Model.historySpan(page.st)
            x: Commons.Style.space(56)
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: span !== "" ? page.strings.t("cpu.chart.window").arg(span) : ""
          }
          Segments {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            root: page.root
            size: page.noteSize
            parts: Gpu.stripExtra(page.st, page.strings.t("gpu.chart.awake"))
            wordColor: page.root.dim2
          }
        }
      }
    }

    // ---- Limits: live, but for a PL1 above stock ----
    SectionLine {
      visible: page.shown
      root: page.root
      title: page.strings.t("gpu.limits")
      info: page.strings.t("gpu.limits.info")
    }
    LimitSlider {
      id: powerSlider
      readonly property var ro: Gpu.readout(page.powerShown, page.powerRow.stock, page.powerSet, page.powerStaged, "W", page.readoutWords, "")
      visible: page.shown
      width: parent.width
      hasCursor: page.focused === powerSlider
      wheelScrolls: page.root.scrollable
      wheelHint: page.strings.t("slider.wheel")
      onWheelPassed: page.root.wheelPassed()
      label: page.strings.t("gpu.power")
      labelWidth: page.root.labelWidth
      readoutWidth: page.readoutWidth
      figureWidth: page.figureColumn
      reserveTail: page.wasTail(page.powerRow.stock)
      value: page.powerShown
      stock: page.powerRow.stock
      from: page.powerRow.min
      to: page.powerRow.max
      unit: " W"
      showRange: true
      figure: ro.figure
      unitText: ro.unit
      // The driver kept another PL1 than the profile's: "held at 150 W".
      tail: page.rowError("gpu.power_w") !== "" ? page.failedWord : page.powerHeld !== "" ? page.powerHeld : ro.tail
      tailKind: page.rowError("gpu.power_w") !== "" ? "fail" : page.powerHeld !== "" ? "heldOwn" : ro.kind
      changed: ro.changed
      resetText: page.powerSet ? page.strings.t("cpu.readout.reset") : ""
      onReset: page.edit("gpu.power_w", null)
      // Above stock waits for Apply: accent from there during a drag.
      stagedFrom: page.powerRow.stock
      staged: page.powerStaged
      stagedText: page.stagedHint
      // Another power limit holds the card (PL2, PL4): say that a higher
      // PL1 adds nothing, in place of the Apply note.
      note: page.powerCap !== "" ? page.strings.t("gpu.power.capped").arg(page.powerCap)
        : Model.num(page.powerRow.stock) !== null ? page.strings.t("gpu.power.note").arg(Model.fmt(page.powerRow.stock, 0)) : ""
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      sansFamily: page.sans; labelSize: page.small; valueSize: page.root.typeBody; noteSize: page.noteSize
      lineColor: page.root.lineColor; stockColor: page.dim
      onMoved: function(v) { page.edit("gpu.power_w", Math.round(v)) }
    }
    LimitSlider {
      id: maxSlider
      readonly property var ro: Gpu.readout(page.shownMax, page.maxRow.stock, page.maxSet, false, "MHz", page.readoutWords,
        Gpu.clockNote("max", page.shownMax, page.maxRow.stock, page.maxSet, page.noteTexts))
      visible: page.shown
      width: parent.width
      hasCursor: page.focused === maxSlider
      wheelScrolls: page.root.scrollable
      wheelHint: page.strings.t("slider.wheel")
      onWheelPassed: page.root.wheelPassed()
      label: page.strings.t("gpu.max_clock")
      labelWidth: page.root.labelWidth
      readoutWidth: page.readoutWidth
      figureWidth: page.figureColumn
      reserveTail: page.wasTail(page.maxRow.stock)
      value: page.shownMax
      stock: page.maxRow.stock
      from: page.maxRow.min
      to: page.maxRow.max
      step: 50
      unit: " MHz"
      showRange: true
      figure: ro.figure
      unitText: ro.unit
      tail: page.rowError("gpu.max_mhz") !== "" ? page.failedWord : ro.tail
      tailKind: page.rowError("gpu.max_mhz") !== "" ? "fail" : ro.kind
      changed: ro.changed
      resetText: page.maxSet ? page.strings.t("cpu.readout.reset") : ""
      onReset: page.edit("gpu.max_mhz", null)
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      sansFamily: page.sans; labelSize: page.small; valueSize: page.root.typeBody; noteSize: page.noteSize
      lineColor: page.root.lineColor; stockColor: page.dim
      onMoved: function(v) { page.edit("gpu.max_mhz", Gpu.clampClockEdit("max", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
    }
    LimitSlider {
      id: minSlider
      readonly property var ro: Gpu.readout(page.shownMin, page.minRow.stock, page.minSet, false, "MHz", page.readoutWords,
        Gpu.clockNote("min", page.shownMin, page.minRow.stock, page.minSet, page.noteTexts))
      visible: page.shown
      width: parent.width
      hasCursor: page.focused === minSlider
      wheelScrolls: page.root.scrollable
      wheelHint: page.strings.t("slider.wheel")
      onWheelPassed: page.root.wheelPassed()
      label: page.strings.t("gpu.min_clock")
      labelWidth: page.root.labelWidth
      readoutWidth: page.readoutWidth
      figureWidth: page.figureColumn
      reserveTail: page.wasTail(page.minRow.stock)
      value: page.shownMin
      stock: page.minRow.stock
      from: page.minRow.min
      to: page.minRow.max
      step: 50
      unit: " MHz"
      showRange: true
      figure: ro.figure
      unitText: ro.unit
      tail: page.rowError("gpu.min_mhz") !== "" ? page.failedWord : ro.tail
      tailKind: page.rowError("gpu.min_mhz") !== "" ? "fail" : ro.kind
      changed: ro.changed
      resetText: page.minSet ? page.strings.t("cpu.readout.reset") : ""
      onReset: page.edit("gpu.min_mhz", null)
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      sansFamily: page.sans; labelSize: page.small; valueSize: page.root.typeBody; noteSize: page.noteSize
      lineColor: page.root.lineColor; stockColor: page.dim
      onMoved: function(v) { page.edit("gpu.min_mhz", Gpu.clampClockEdit("min", v, page.root.liveChanges, page.gpuTune, page.knobs, page.root.inflightChanges)) }
    }

    // ---- Power profile (live) ----
    SectionLine {
      visible: page.shown
      root: page.root
      title: page.strings.t("gpu.profile")
      info: page.strings.t("gpu.profile.tip")
    }
    Item {
      visible: page.shown
      width: parent.width
      implicitHeight: profileSeg.implicitHeight + Commons.Style.space(4)
      Segmented {
        id: profileSeg
        anchors.verticalCenter: parent.verticalCenter
        stripHeight: Commons.Style.space(24)
        hasCursor: page.focused === profileSeg
        options: page.profileOptions
        value: page.profileValue
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small; figureFamily: ""
        onChanged: function(v) { page.edit("gpu.power_profile", v, Gpu.profileLabel(page.profileOptions, v)) }
      }
      SegCaption {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(0, parent.width - profileSeg.width - Commons.Style.space(16))
        horizontalAlignment: Text.AlignRight
        elide: Text.ElideRight
        color: page.rowError("gpu.power_profile") !== "" ? page.urgent : page.root.dim2
        text: page.rowError("gpu.power_profile") !== "" ? page.failedWord : page.strings.t("gpu.profile.line")
      }
    }

    // ---- Using the GPU ----
    SectionLine {
      visible: page.shown
      root: page.root
      title: page.strings.t("gpu.clients")
      hintParts: Gpu.clientsHint(page.st, page.info, page.clientCount, {
        vram: page.strings.t("gpu.clients.hint"),
        apps: function(n) { return page.strings.tn("gpu.clients.apps", n).arg(n) } })
      info: page.strings.t("gpu.clients.info")
    }
    Text {
      visible: page.shown && page.clients.length === 0
      width: parent.width
      textFormat: Text.PlainText
      text: page.strings.t("gpu.clients.none")
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.small
    }
    // name | "343 MiB  0.8 % busy" (the figures only: no share bar)
    Repeater {
      model: page.shown ? page.clients.slice(0, page.clientsShown) : []
      Item {
        id: client
        required property var modelData
        width: parent.width
        implicitHeight: Commons.Style.space(26)
        Text {
          anchors.verticalCenter: parent.verticalCenter
          width: Commons.Style.space(140)
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: String(client.modelData.name)
          color: page.fg
          font.family: page.sans
          font.pixelSize: page.small
        }
        Segments {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          root: page.root
          size: page.small
          parts: Tokens.parts(Gpu.fmtVram(client.modelData.vram) + "  " + Model.fmt(client.modelData.busy, 1) + " % " + page.strings.t("gpu.chart.busy"))
          wordColor: page.root.dim2
        }
      }
    }
    Text {
      visible: page.shown && page.clientCount > page.clientsShown
      textFormat: Text.PlainText
      text: page.strings.t("gpu.clients.more").arg(page.clientCount - page.clientsShown)
      color: page.root.dim2
      font.family: page.sans
      font.pixelSize: page.noteSize
    }

    // ---- the Test page's door (a sub-page: "‹ GPU" comes back here) ----
    Item { visible: page.shown; width: 1; height: Commons.Style.space(6) }
    DoorRow {
      id: testRow
      root: page.root
      visible: page.shown
      divider: true
      hasCursor: page.focused === testRow
      name: page.strings.t("gpu.test.title")
      summary: page.strings.t("gpu.test.summary")
      onOpened: page.root.openPage("test", { kind: "gpu" })
    }
  }

  // ---- the bottom slot: the last event, or the Apply bar ----
  Item {
    width: 1
    height: Math.max(Commons.Style.space(12), page.viewHeight - page.topInView - body.height - slot.height - Commons.Style.space(2) - page.legendRoom)
  }
  StageBar {
    id: slot
    visible: page.alive
    root: page.root
    width: parent.width
    inPage: true
    restText: page.restText
    labels: page.stageLabels
    words: page.stageWords
    cursorOn: page.focused === slot.discardItem ? "discard" : page.focused === slot.applyItem ? "apply" : ""
    onApply: page.applyStaged()
    onDiscard: page.root.discardStaged()
  }
}
