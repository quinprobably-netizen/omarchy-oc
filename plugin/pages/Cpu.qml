import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/focus.js" as Focus
import "../lib/chart.js" as ChartLib
import "../components"

// CPU page: amd-pstate mode, governor, EPP, boost, SMT and C-state
// controls and the clock limits (live), SMU power limits with the stock
// tick (staged), and the Curve Optimizer core grid (staged, a reset too).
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

  readonly property var knobs: st && st.cpu && st.cpu.knobs ? st.cpu.knobs : null
  readonly property var profile: Model.profileEntry(st, root.active)
  readonly property var tune: profile && profile.tune ? profile.tune : null
  readonly property var stagedChanges: root.staged ? root.staged.changes : null
  readonly property string smuReason: Model.smuDisabledReason(st)
  readonly property bool smuOk: smuReason === ""
  readonly property string limitsHint: Model.limitsHint(st)
  // Daemon field names ("fast", "co[3]") as this page labels them.
  readonly property var fieldLabels: ({
    stapm: strings.t("cpu.stapm"), fast: strings.t("cpu.ppt_fast"), slow: strings.t("cpu.ppt_slow"),
    tctl: strings.t("cpu.tctl"), tdc: strings.t("cpu.tdc"), edc: strings.t("cpu.edc"),
    soc_tdc: strings.t("cpu.soc_tdc"), soc_edc: strings.t("cpu.soc_edc"),
    co_all: strings.t("cpu.co"), co_core: strings.t("cpu.co.core_field")
  })
  readonly property var stockNotice: Model.smuStockNotice(st, fieldLabels)
  readonly property var head: Model.cpuHeadline(st)
  // "C3 82 %" by the C-states control (a newer daemon only).
  readonly property var idleView: Model.cpuIdleView(st)
  // The daemon keeps one all-core result per profile: it goes on one line
  // under the grid, not on every core.
  readonly property var tiles: Model.coreTiles(st, tune, null, stagedChanges)
  readonly property var testLine: Model.cpuTestSummary(profile ? profile.cpu_test : null)
  readonly property bool hasDense: !!(knobs && knobs.has_dense)
  readonly property var readoutWords: ({
    held: strings.t("cpu.limit.held"), heldUnknown: strings.t("cpu.limit.held_unknown"),
    heldOwn: strings.t("cpu.limit.held_own"),
    stock: strings.t("cpu.stock"), spec: strings.t("cpu.limit.spec"), boot: strings.t("cpu.limit.stock"),
    noSpec: strings.t("cpu.limit.no_spec"), driverMaxTip: strings.t("cpu.clock.driver_max_tip"),
    driverDefault: strings.t("cpu.clock.driver_default")
  })
  // One readout column for every slider on the page, the GPU page's width,
  // so the tracks of both pages end at the same x; the notes are kept short
  // to fit it ("5000 MHz spec", "driver default").
  readonly property real readoutWidth: Style.space(108)
  // A built-in profile forks into "custom" on the first live edit: the
  // live section's hint says so.
  readonly property string editNote: Model.editNote(st)
  readonly property int coAllValue: Model.coAll(tune, stagedChanges)
  // Governor and/or EPP, by amd-pstate mode.
  readonly property var policy: Model.cpuPolicyView(knobs)
  // The last apply's failed writes, by page key ("smu.fast_w": "SMU
  // refused"): the row says "not applied" in urgent, the footer the reason.
  readonly property var rowErrors: root.keyErrors
  function rowError(key) { return Object.prototype.hasOwnProperty.call(rowErrors, key) ? rowErrors[key] : "" }
  // Clock limits: live or staged per the daemon's risk rule.
  readonly property var clockViews: ({
    max: Model.cpuClockView(st, "max", tune, root.liveChanges, root.inflightChanges, stagedChanges),
    max_dense: Model.cpuClockView(st, "max_dense", tune, root.liveChanges, root.inflightChanges, stagedChanges),
    min: Model.cpuClockView(st, "min", tune, root.liveChanges, root.inflightChanges, stagedChanges)
  })
  readonly property bool clocksRisky: Model.isRisky("cpu.max_mhz", 4000)
  readonly property var bestCores: Model.bestCores(st)

  // Curve Optimizer goes through the stage both ways, a reset and a step
  // back to 0 included, so the section's "set with Apply" holds; an edit
  // that lands on what the profile already has drops the staged key.
  function coEdit(key, value) {
    if (Model.coStageNoop(tune, key, value)) root.unstageEdit(key)
    else root.stageEdit(key, value)
  }

  property int selectedCore: -1
  readonly property var selectedTile: {
    for (var i = 0; i < tiles.length; i++) if (tiles[i].core === selectedCore) return tiles[i]
    return null
  }

  // Every control goes through root.edit: safe values live, risky staged.
  function edit(key, value) { root.edit(key, value) }

  // Each limit on its own row, set on its own: the three power limits by
  // time constant (fast, slow, STAPM), then the thermal and current ones.
  readonly property var limitRows: [
    { stem: "fast", key: "smu.fast_w", label: strings.t("cpu.ppt_fast"), unit: " W" },
    { stem: "slow", key: "smu.slow_w", label: strings.t("cpu.ppt_slow"), unit: " W" },
    { stem: "stapm", key: "smu.stapm_w", label: strings.t("cpu.stapm"), unit: " W" },
    { stem: "tctl", key: "smu.tctl_c", label: strings.t("cpu.tctl"), unit: " °C" },
    { stem: "tdc", key: "smu.tdc_a", label: strings.t("cpu.tdc"), unit: " A" },
    { stem: "edc", key: "smu.edc_a", label: strings.t("cpu.edc"), unit: " A" }
  ]

  readonly property var clockRows: [
    { which: "max", label: strings.t("cpu.clock.max") },
    { which: "max_dense", label: strings.t("cpu.clock.max_dense") },
    { which: "min", label: strings.t("cpu.clock.min") }
  ]

  readonly property var cstateOptions: [
    { value: "all", label: strings.t("cpu.cstates.all") },
    { value: "C2", label: "≤C2" },
    { value: "C1", label: "≤C1" }
  ]

  spacing: Style.space(8)

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // The limit rows come from a Repeater whose model only changes with the
  // connection, so they are listed one by one (`limitItems`, kept by the
  // Repeater as its rows come and go).
  property int cursor: -1
  property var limitItems: []
  property var clockItems: []
  // Controls first, the reading last: the Live toggle and its chart end
  // the ring.
  readonly property var focusables: [modeSeg, governorSeg, eppSeg, boostToggle, smtToggle, cstateSeg]
    .concat(clockItems)
    .concat(limitItems)
    .concat([coAllStepper, coreBox, coreStepper, liveToggle, cpuChart])
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  component Caption: Text {
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

  // A short note after a control: dim ("active mode only") or urgent
  // ("not applied").
  component RowNote: Text {
    visible: text !== ""
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

  // ---- header ----
  // One identity line, like every page; Vcore and the session peak sit in
  // the Live heading below.
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.cpu")
    caption: !page.st ? page.strings.t("overview.offline") : page.head.caption
    value: page.head.value
    valueLabel: page.head.valueLabel
    valueUrgent: page.head.urgent
  }

  // ---- live chart ----
  // The GPU chart's anatomy for the CPU: clock (to the driver ceiling),
  // temperature (to the Tctl limit) and package power (to PPT), three
  // bands over the pushed history (Model.cpuChartSeries); the Clock band is
  // the average with the fastest core as a dimmer line under it.
  // A disclosure, collapsed by default (root.cpuLiveOpen, kept for the
  // session): the heading row carries the readings in its hint slot
  // ("2675 MHz avg · peak 5147 · 54 °C · 13 W · 0.86 V") and "▸"; a click,
  // or Enter on it, opens the chart ("▾"). It opens by itself while a CPU
  // test runs or a profile waits for Keep/Revert (Model.cpuLiveAuto), and
  // goes back to the user's choice after; a click meanwhile closes it for
  // that stretch.
  Rectangle {
    id: liveToggle
    readonly property bool auto: Model.cpuLiveAuto(page.st)
    property bool autoDismissed: false
    onAutoChanged: autoDismissed = false
    readonly property bool open: auto ? !autoDismissed : page.root.cpuLiveOpen
    readonly property var heading: Model.cpuLiveHeading(page.st)
    visible: page.alive && cpuChart.sampleCount > 1
    width: parent.width
    implicitHeight: liveLabel.implicitHeight + Style.space(4)
    radius: Style.cornerRadius
    color: liveMouse.containsMouse ? page.root.hoverFill : page.root.restFill
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    function keyActivate() {
      if (auto) autoDismissed = !autoDismissed
      else page.root.cpuLiveOpen = !page.root.cpuLiveOpen
    }

    CursorRing { visible: page.focused === liveToggle; baseRadius: liveToggle.radius; foreground: page.fg; accent: page.accent }

    SectionLabel {
      id: liveLabel
      anchors.left: parent.left
      anchors.leftMargin: Style.space(6)
      anchors.right: liveChevron.left
      anchors.rightMargin: Style.space(6)
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(4)
      root: page.root
      text: page.strings.t("cpu.live")
      hint: !liveToggle.open ? liveToggle.heading.text
        : Model.historySpan(page.st) !== "" ? page.strings.t("cpu.live.hint").arg(Model.historySpan(page.st)) : ""
      hintColor: liveMouse.containsMouse ? page.fg : page.dim
    }
    Text {
      id: liveChevron
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.bottom: liveLabel.bottom
      textFormat: Text.PlainText
      text: liveToggle.open ? "▾" : "▸"
      color: liveMouse.containsMouse ? page.fg : page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      id: liveMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: liveToggle.keyActivate()
      // Where the Vcore figure comes from (the board sensor).
      Controls.ToolTip.visible: containsMouse && !liveToggle.open && liveToggle.heading.tip !== ""
      Controls.ToolTip.delay: 600
      Controls.ToolTip.text: liveToggle.heading.tip
    }
  }

  Chart {
    id: cpuChart
    visible: page.alive && sampleCount > 1 && liveToggle.open
    width: parent.width
    height: Style.space(150)
    hasCursor: page.focused === cpuChart
    dim2: page.root.dim2
    series: Model.cpuChartSeries(page.st, page.tune,
      { clock: String(page.root.dataColor), temp: String(page.root.tempColor), tempHot: String(page.urgent), power: String(page.root.powerColor) },
      { clock: page.strings.t("cpu.chart.clock"), temp: page.strings.t("gpu.chart.temp"), power: page.strings.t("gpu.chart.power"),
        max: page.strings.t("gpu.chart.max"), tctl: page.strings.t("cpu.chart.tctl"), ppt: page.strings.t("cpu.chart.ppt"),
        spec: page.strings.t("cpu.chart.spec"), peakCore: page.strings.t("cpu.chart.peak_core") })
    weights: [1.3, 1, 1]
    tick: ChartLib.historyTick(page.st ? page.st.history : null)
    nowText: page.strings.t("gpu.chart.now")
    // The section hint names the window, so the axis row's left end stays
    // empty; "−1 min" and "now" still read the direction of time.
    note: ""
    foreground: page.fg
    accent: page.accent
    fontFamily: page.fontFamily
  }

  // ---- live knobs ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("cpu.state")
    hint: page.strings.t(page.editNote !== "" ? "cpu.state.hint.custom" : "cpu.state.hint")
  }

  Row {
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)
    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.mode") }
    Segmented {
      id: modeSeg
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === modeSeg
      options: Model.modeOptions(page.knobs)
      value: page.knobs ? String(page.knobs.pstate_mode || "") : ""
      enabled: page.knobs !== null
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.edit("cpu.pstate_mode", v) }
    }
  }

  // The governor: what passive and guided modes obey, and in active mode
  // what decides whether EPP is free (performance pins it).
  Row {
    visible: page.alive && page.policy.showGovernor
    width: parent.width
    spacing: Style.space(8)
    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.governor") }
    Segmented {
      id: governorSeg
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === governorSeg
      options: Model.governorOptions(page.knobs)
      value: page.knobs ? String(page.knobs.governor || "") : ""
      enabled: page.knobs !== null
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.edit("cpu.governor", v) }
    }
    RowNote {
      anchors.verticalCenter: parent.verticalCenter
      text: page.rowError("cpu.governor") !== "" ? page.strings.t("cpu.limit.failed") : ""
      color: page.urgent
    }
  }

  // EPP only acts in amd-pstate's active mode, and not while the
  // performance governor pins it: off, with the reason after it.
  Row {
    visible: page.alive && page.policy.showEpp
    width: parent.width
    spacing: Style.space(8)
    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.epp") }
    Segmented {
      id: eppSeg
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === eppSeg
      options: Model.EPP_OPTIONS
      value: page.knobs ? String(page.knobs.epp || "") : ""
      enabled: page.knobs !== null && page.policy.eppEnabled
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.edit("cpu.epp", v) }
    }
    RowNote {
      anchors.verticalCenter: parent.verticalCenter
      readonly property bool failed: page.rowError("cpu.epp") !== ""
      text: failed ? page.strings.t("cpu.limit.failed")
        : page.policy.eppHint !== "" ? page.strings.t("cpu.epp." + page.policy.eppHint) : ""
      color: failed ? page.urgent : page.dim
    }
  }

  Row {
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)
    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.cores") }
    Row {
      anchors.verticalCenter: parent.verticalCenter
      // 12, not 14: leaves the C-state residency hint room at the end.
      spacing: Style.space(12)
      Toggle {
        id: boostToggle
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === boostToggle
        label: page.strings.t("cpu.boost")
        checked: !!(page.knobs && page.knobs.boost)
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
        onToggled: function(on) { page.edit("cpu.boost", on) }
      }
      Toggle {
        id: smtToggle
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === smtToggle
        label: page.strings.t("cpu.smt")
        checked: !!(page.knobs && (page.knobs.smt_active === true || page.knobs.smt === "on"))
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
        onToggled: function(on) { page.edit("cpu.smt", on) }
      }
      Row {
        spacing: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: page.strings.t("cpu.cstates")
          color: page.dim
          font.family: page.fontFamily
          font.pixelSize: Style.font.caption
        }
        Segmented {
          id: cstateSeg
          anchors.verticalCenter: parent.verticalCenter
          hasCursor: page.focused === cstateSeg
          options: page.cstateOptions
          value: Model.idleMax(page.knobs) || "all"
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
          onChanged: function(v) { page.edit("cpu.idle_max", v === "all" ? null : v) }
        }
        // The deepest state's share of the daemon's last window ("C3
        // 82 %"); every state's share on hover. Only while it fits.
        Text {
          id: idleHint
          readonly property real room: page.width - (parent.parent.x + parent.x + cstateSeg.x + cstateSeg.width + parent.spacing)
          visible: text !== "" && implicitWidth <= room
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: page.idleView.text
          color: page.dim
          font.family: page.fontFamily
          font.pixelSize: Style.font.caption
          HoverHandler { id: idleHover }
          Controls.ToolTip.visible: idleHover.hovered && page.idleView.tip !== ""
          Controls.ToolTip.delay: 400
          Controls.ToolTip.text: page.idleView.tip
        }
      }
    }
  }

  // ---- clock limits (sysfs scaling_min/max_freq) ----
  // The three tracks share the hardware range; every row prints it, so the
  // rows are the same height. The max rows' tick is AMD's rated clock.
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("cpu.clocks")
    hint: page.strings.t(page.clocksRisky ? "cpu.clocks.apply"
      : page.editNote !== "" ? "cpu.clocks.live.custom" : "cpu.clocks.live")
  }

  Repeater {
    id: clockRepeater
    model: page.alive ? page.clockRows : []
    onItemAdded: page.clockItems = Focus.items(clockRepeater)
    onItemRemoved: function(index, item) { page.clockItems = page.clockItems.filter(function(x) { return x !== item }) }

    LimitSlider {
      id: clock
      required property var modelData
      readonly property var view: page.clockViews[modelData.which]
      // "5273 MHz" over "5000 MHz spec" / "3700 MHz spec" / "driver default";
      // the note's tooltip says the 5273 MHz is the driver's maximum.
      readonly property var lines: Model.clockReadout(view, page.readoutWords)
      readonly property bool failed: page.rowError(view.key) !== ""
      // Max Zen 4c only on a hybrid part.
      visible: modelData.which !== "max_dense" || page.hasDense
      readonly property bool dense: modelData.which === "max_dense"
      width: parent.width
      hasCursor: page.focused === clock
      wheelScrolls: page.root.scrollable
      wheelHint: page.strings.t("slider.wheel")
      label: modelData.label
      labelWidth: page.root.labelWidth
      readoutWidth: page.readoutWidth
      value: view.value
      // The rated clock where AMD states one (5.0 / 3.7 GHz), else stock.
      stock: view.tick
      from: view.min
      to: view.max
      step: 100
      unit: " MHz"
      showRange: true
      readout: lines.readout
      note: lines.note
      noteTip: lines.tip
      onWheelPassed: page.root.wheelPassed()
      resetText: view.set ? page.strings.t("cpu.limit.reset") : ""
      onReset: page.edit(view.key, null)
      staged: view.staged || failed
      stagedText: view.staged ? page.strings.t("cpu.limit.staged") : page.strings.t("cpu.limit.failed")
      accent: view.staged ? page.accent : page.urgent
      fillColor: page.root.dataColor
      stockColor: page.root.stockColor
      // Zen 4c cores top out near their rated clock whatever the limit
      // says: the track past the 3700 MHz tick is tinted "no effect" in
      // the neutral dim (not a fault, so never urgent), and so is the fill
      // above it on this row.
      warnFrom: dense ? view.spec : null
      warnColor: page.dim
      enabled: page.knobs !== null && Model.num(page.knobs.hw_max_mhz) !== null
      foreground: page.fg; fontFamily: page.fontFamily
      onMoved: function(v) { page.edit(view.key, Model.clampCpuClock(modelData.which, v, page.clockViews)) }

      HoverHandler { id: clockHover }
      Controls.ToolTip.visible: dense && clockHover.hovered && !noteHovered && Model.num(view.spec) !== null
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.strings.t("cpu.clock.dense_tip")
    }
  }

  // ---- SMU limits ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("cpu.limits")
    hint: page.strings.t("cpu.limits." + page.limitsHint)
  }

  Caption {
    visible: page.alive && !page.smuOk
    text: page.smuReason
  }

  // The SMU answers but the PM table does not read: no live readout and no
  // stock values, so a changed limit stays until reboot. A note, not an
  // alarm (the section hint stays one fact: "set with Apply").
  Row {
    visible: page.alive && page.smuOk && page.stockNotice.noStock
    width: parent.width
    spacing: Style.space(5)
    Text {
      id: infoGlyph
      textFormat: Text.PlainText
      text: "󰋽"   // nf-md-information_outline
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      width: parent.width - infoGlyph.width - parent.spacing
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: page.strings.t("cpu.limits.nostock")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // The one alarm: values the SMU keeps until a reboot.
  Caption {
    visible: page.alive && page.stockNotice.reboot !== ""
    text: page.strings.t("cpu.limits.reboot").arg(page.stockNotice.reboot)
    color: page.urgent
  }

  Repeater {
    id: limitRepeater
    model: page.alive ? page.limitRows : []
    // The keyboard stop is the slider (`slider`), not the row around it.
    onItemAdded: page.limitItems = Focus.items(limitRepeater, "slider")
    onItemRemoved: function(index, item) { page.limitItems = page.limitItems.filter(function(x) { return x !== item.slider }) }

    Column {
      id: limitRow
      required property var modelData
      readonly property Item slider: limit
      readonly property var view: Model.limitView(page.st, modelData.stem, modelData.key, page.tune, page.stagedChanges)
      width: parent.width
      spacing: 0

      LimitSlider {
        id: limit
        readonly property var modelData: limitRow.modelData
        readonly property var view: limitRow.view
        hasCursor: page.focused === limit
        wheelScrolls: page.root.scrollable
        wheelHint: page.strings.t("slider.wheel")
        onWheelPassed: page.root.wheelPassed()
        // "stock" over a dim "150 A spec"; "120 W" over "held until reboot".
        readonly property var lines: Model.limitReadout(view, modelData.unit, page.readoutWords)
        // The last apply failed for this limit: "not applied" in urgent.
        readonly property bool failed: page.rowError(modelData.key) !== ""

        width: parent.width
        labelWidth: page.root.labelWidth
        readoutWidth: page.readoutWidth
        label: modelData.label
        value: view.value
        stock: view.stock
        use: view.use
        // Scaled from the spec (about ¼× to 2×); past the spec tints urgent.
        // A value outside the track pins the knob, the readout says the number.
        from: view.min
        to: view.max
        // Every SMU limit stages: a drag fills in accent from the start.
        stagedFrom: from
        applyText: page.strings.t("cpu.limit.via_apply")
        warnFrom: view.warnFrom
        warnColor: page.urgent
        unit: modelData.unit
        showRange: true
        readout: lines.readout
        note: lines.note
        // A set limit has a way back to the firmware default: the link
        // clears the key, which is never risky, so it goes live at once.
        resetText: view.set ? page.strings.t("cpu.limit.reset") : ""
        onReset: page.edit(modelData.key, null)
        // Held until reboot (left over from another profile) or refused:
        // the readout and fill go urgent, with the reason on the line under
        // it (the slot a staged value uses). A new staged value takes the
        // slot back. The active profile's own value that only a reboot
        // undoes (view.heldOwn) is not a fault: a neutral readout over a
        // dim "until reboot".
        staged: view.staged || view.held || failed
        stagedText: view.staged ? page.strings.t("cpu.limit.staged")
          : failed ? page.strings.t("cpu.limit.failed")
          : lines.note
        accent: view.staged ? page.accent : page.urgent
        fillColor: page.root.dataColor
        stockColor: page.root.stockColor
        useColor: page.root.powerColor
        disabledReason: page.smuReason
        foreground: page.fg; fontFamily: page.fontFamily
        onMoved: function(v) { page.edit(modelData.key, Math.round(v)) }
      }

      // STAPM is a mobile limit with no desktop spec: no tick, and the
      // firmware may not honour it, so it never reads as a safe cap.
      Text {
        visible: limitRow.modelData.stem === "stapm" && Model.num(limitRow.view.stock) === null
        x: page.root.labelWidth + Style.space(8)
        width: parent.width - x
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: page.strings.t("cpu.stapm.caption")
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  // ---- Curve Optimizer ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("cpu.co")
    hint: !page.smuOk ? page.strings.t("cpu.limits.unavailable") : page.strings.t("cpu.co.hint")
  }

  Row {
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)
    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.co.all") }
    Stepper {
      id: coAllStepper
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === coAllStepper
      value: page.coAllValue
      from: -50
      to: 30
      clearText: page.strings.t("cpu.co.reset")
      highlight: Model.stagedHas(page.stagedChanges, "smu.co_all")
      warn: Model.coBeyondBios(page.coAllValue)
      hint: coAllStepper.warn ? page.strings.t("cpu.co.beyond") : ""
      enabled: page.smuOk
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      onChanged: function(v) { page.coEdit("smu.co_all", v) }
      onCleared: page.coEdit("smu.co_all", null)
    }
    // The last apply was refused for it (the footer has the reason).
    RowNote {
      anchors.verticalCenter: parent.verticalCenter
      text: page.rowError("smu.co_all") !== "" && !Model.stagedHas(page.stagedChanges, "smu.co_all")
        ? page.strings.t("cpu.limit.failed") : ""
      color: page.urgent
    }
  }

  // The grid as one keyboard stop: ←/→ select the previous/next core (its
  // stepper opens under the grid), Enter selects the first or deselects.
  Item {
    id: coreBox
    visible: page.alive && page.tiles.length > 0
    enabled: page.smuOk
    width: parent.width
    implicitHeight: coreGrid.implicitHeight

    function keyStep(dx) {
      var cores = page.tiles.map(function(t) { return t.core })
      var i = cores.indexOf(page.selectedCore)
      i = i < 0 ? (dx < 0 ? cores.length - 1 : 0) : Focus.moveIndex(i, cores.length, dx)
      if (i >= 0) page.selectedCore = cores[i]
    }
    function keyActivate() {
      page.selectedCore = page.selectedCore >= 0 || page.tiles.length === 0 ? -1 : page.tiles[0].core
    }

    CursorRing { visible: page.focused === coreBox; foreground: page.fg; accent: page.accent }

    CoreGrid {
      id: coreGrid
      width: parent.width
      tiles: page.tiles
      selected: page.selectedCore
      hasDense: page.hasDense
      best: page.bestCores
      failed: page.tiles.filter(function(t) { return page.rowError("smu.co_cores." + t.core) !== "" && !t.staged }).map(function(t) { return t.core })
      enabled: page.smuOk
      okColor: page.root.okColor
      dataColor: page.root.dataColor
      ceilingMhz: Model.cpuChartRefs(page.st, page.tune).ceiling
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      onTapped: function(core) { page.selectedCore = page.selectedCore === core ? -1 : core }
    }
  }

  // How to reach a core's own offset, what a bold id means on a hybrid
  // part (the header's "2 Zen 4 + 4 Zen 4c"), and what the ★ on a tile
  // means (only when the status carries preferred-core rankings).
  Caption {
    visible: page.alive && page.tiles.length > 0
    text: page.strings.t("cpu.co.tap")
      + (page.hasDense ? " · " + page.strings.t("cpu.co.bold") : "")
      + (page.bestCores.length > 0 ? " · " + page.strings.t("cpu.co.best") : "")
  }

  // The profile's test result (one all-core run per profile) under the
  // grid, only when there is one. The daemon drops a result when the
  // profile's tune changes, so a shown result is current; only staged
  // edits can run ahead of it.
  Caption {
    id: gridLine
    visible: page.alive && page.tiles.length > 0 && page.testLine.state !== ""
    text: page.testLine.state === ""
      ? ""
      : page.strings.t(page.testLine.state === "pass" ? "cpu.test.pass" : "cpu.test.fail")
          .arg(page.testLine.duration).replace(/ · $/, "")
        + (Model.stagedSmu(page.stagedChanges) ? " · " + page.strings.t("cpu.test.staged") : "")
    color: page.testLine.state === "fail" ? page.urgent : page.dim
  }

  Row {
    visible: page.alive && page.selectedTile !== null
    width: parent.width
    spacing: Style.space(8)
    RowLabel {
      root: page.root
      anchors.verticalCenter: parent.verticalCenter
      text: page.strings.t("cpu.co.core").arg(page.selectedCore)
    }
    Stepper {
      id: coreStepper
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === coreStepper
      value: page.selectedTile ? page.selectedTile.co : 0
      from: -50
      to: 30
      clearText: page.strings.t("cpu.co.reset")
      highlight: !!(page.selectedTile && (page.selectedTile.override || page.selectedTile.staged))
      warn: !!page.selectedTile && Model.coBeyondBios(page.selectedTile.co)
      hint: coreStepper.warn ? page.strings.t("cpu.co.beyond") : ""
      enabled: page.smuOk
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      onChanged: function(v) { page.coEdit("smu.co_cores." + page.selectedCore, v) }
      onCleared: page.coEdit("smu.co_cores." + page.selectedCore, null)
    }
    // A refused write first; else only a per-core run says anything about
    // one core.
    Text {
      readonly property bool failed: !!page.selectedTile && !page.selectedTile.staged
        && page.rowError("smu.co_cores." + page.selectedCore) !== ""
      visible: text !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: failed ? page.strings.t("cpu.limit.failed")
        : page.selectedTile && page.selectedTile.test !== null
        ? page.strings.t(page.selectedTile.test === "pass" ? "core.pass" : "core.fail")
        : ""
      color: failed || (page.selectedTile && page.selectedTile.test === "fail") ? page.urgent : page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

}
