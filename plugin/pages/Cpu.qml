import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/focus.js" as Focus
import "../lib/chart.js" as ChartLib
import "../lib/cpu.js" as CpuLib
import "../lib/live.js" as Live
import "../lib/optimize.js" as OptLib
import "../lib/tokens.js" as Tokens
import "../components"

// CPU page (the owner's approved mockup, profmock/cpu*.png): everything
// open on one screen, top to bottom:
//
//   CPU
//   Ryzen 5 8500G · Perf active · edits save a copy as Custom
//   Clock   ~~~~ - - -        Zen 4 3626 · Zen 4c 2904 MHz / 5273 max
//   Temp    ~~~~ - - -                             50 °C / 95 limit
//   Power   ~~~~ - - -                         23 W pkg / 88 PPT spec
//   last 2 min                                           Vcore 1.22 V
//   Power state  SMT · C-states ⌄
//   [driver mode] [governor] [boost]
//   Clocks
//   Max Zen 4 / Max Zen 4c / Min sliders
//   Power limits  TDC · EDC ⌄          needs Apply · holds until reboot
//   PPT fast / PPT slow / Temp limit sliders
//   Curve Optimizer           needs Apply · reverts in 20 s unless kept
//   [All] Zen 4 [C0][C4] Zen 4c [C1][C2][C3][C5]
//   Per-core test ›                     CO search ›
//   the bottom slot: the page's last live edit (dim text), or the Apply bar
//
// The live chart is always open (LiveStrip; the tier clocks are recorded
// here per status, lib/live.js); hover or the keyboard cursor on it reads
// a past sample. A live section says nothing on its line (an edit just
// applies); a staged one says exactly what Apply leads to. A slider off
// stock is accent with "(stock N)" after its value (a click on that
// resets it). Rarely touched settings (SMT, C-states, EPP; TDC, EDC,
// STAPM) sit behind a disclosure on their section's line, open by
// themselves while any of them is off stock. The bottom slot (StageBar
// inPage) sits at the foot of the panel: no box at rest, the Apply bar
// while changes wait.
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
  readonly property int noteSize: Math.max(Commons.Style.font.caption, root.typeSmall - 1)

  readonly property var knobs: st && st.cpu && st.cpu.knobs ? st.cpu.knobs : null
  readonly property var profile: Model.profileEntry(st, root.active)
  readonly property var tune: profile && profile.tune ? profile.tune : null
  // What waits for Apply, and what it just applied (Client.appliedChanges).
  readonly property var stagedChanges: Object.assign({}, root.appliedChanges, root.staged ? root.staged.changes : null)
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
  readonly property var idleView: Model.cpuIdleView(st)
  readonly property var tiles: Model.coreTiles(st, tune, null, stagedChanges)
  readonly property var testLine: Model.cpuTestSummary(profile ? profile.cpu_test : null)
  readonly property var optLine: OptLib.cpuLine(st, {
    find: strings.t("cpu.opt.find"), searching: strings.t("cpu.opt.searching"),
    searchingAt: strings.t("cpu.opt.searching_at"), paused: strings.t("cpu.opt.paused"),
    done: strings.t("cpu.opt.done") })
  readonly property bool hasDense: !!(knobs && knobs.has_dense)
  readonly property var readoutWords: ({
    stock: strings.t("cpu.readout.stock"), spec: strings.t("cpu.readout.spec"), was: strings.t("cpu.readout.was"),
    held: strings.t("cpu.readout.held"), heldOwn: strings.t("cpu.readout.held_own"),
    firmwareMax: strings.t("cpu.readout.firmware_max"), table: strings.t("cpu.readout.table") })
  // The sliders' value column: every row's figure right-aligned in the
  // widest figure, the column as wide as the widest row needs (each row's
  // own tail or the "(stock N)" an edit would bring), so the tracks run up
  // to it and end together (components/LimitSlider.qml).
  readonly property var sliderItems: clockItems.concat(limitItems)
  readonly property real figureColumn: {
    var w = 0
    for (var i = 0; i < sliderItems.length; i++) if (sliderItems[i]) w = Math.max(w, sliderItems[i].figureNeed)
    return Math.ceil(w)
  }
  readonly property real readoutWidth: {
    var w = 0
    for (var i = 0; i < sliderItems.length; i++) if (sliderItems[i]) w = Math.max(w, sliderItems[i].restNeed)
    return Math.max(Commons.Style.space(90), Math.ceil(figureColumn + w))
  }
  function wasTail(word, value) { return readoutWords.was.arg(word).arg(Model.fmt(value, 0)) }
  // What a staged change does, said on its section's line (lib/cpu.js
  // editHint); a live section says nothing: an edit there just applies.
  readonly property string editTarget: CpuLib.editTarget(st, root.active, Model.profileLabel)
  readonly property var hintWords: ({
    staged: strings.t("cpu.hint.staged"), stagedBare: strings.t("cpu.hint.staged_bare") })
  readonly property string stagedHint: CpuLib.editHint(true, "", st ? st.confirm_seconds : null, hintWords)
  // A power limit the firmware can't report back holds until reboot,
  // whatever Keep or Revert does (the owner's correction): every limit
  // with no PM table, else a staged one with no stock value above 0 or
  // already held (Model.restorable; the 8500G's STAPM reads 0).
  readonly property bool limitsHold: Model.stockUnreadable(st)
    || limitRows.some(function(r) { return Model.stagedHas(stagedChanges, r.key) && !Model.restorable(st, r.key) })
  readonly property var resetWords: ({ reset: strings.t("cpu.readout.reset"), afterReboot: strings.t("cpu.readout.reset_reboot") })
  readonly property string limitHint: limitsHint === "unavailable" ? strings.t("cpu.limits.unavailable")
    : limitsHold ? strings.t("cpu.hint.staged_held") : stagedHint
  readonly property int coAllValue: Model.coAll(tune, stagedChanges)
  readonly property var policy: Model.cpuPolicyView(knobs)
  readonly property var rowErrors: root.keyErrors
  function rowError(key) { return Object.prototype.hasOwnProperty.call(rowErrors, key) ? rowErrors[key] : "" }
  readonly property var clockViews: ({
    max: Model.cpuClockView(st, "max", tune, root.liveChanges, root.inflightChanges, stagedChanges),
    max_dense: Model.cpuClockView(st, "max_dense", tune, root.liveChanges, root.inflightChanges, stagedChanges),
    min: Model.cpuClockView(st, "min", tune, root.liveChanges, root.inflightChanges, stagedChanges)
  })
  readonly property var bestCores: Model.bestCores(st)

  // ---- the chart's tier clocks: the daemon's cpu_mhz_fast / cpu_mhz_dense
  // history, else (an older daemon) recorded per status (lib/live.js) ----
  readonly property var historyTimes: st && st.history && st.history.t ? st.history.t : []
  function recordTiers() {
    if (!st) return
    var c = CpuLib.tierClocks(st)
    var t = historyTimes.length ? historyTimes[historyTimes.length - 1] : st.time
    Live.record(t, c.fast, c.dense)
  }
  onStChanged: recordTiers()
  Component.onCompleted: recordTiers()
  readonly property var tierSeries: {
    void st
    return st && st.history && st.history.series && st.history.series.cpu_mhz_fast
      ? { fast: Model.series(st, "cpu_mhz_fast"), dense: Model.series(st, "cpu_mhz_dense") }
      : Live.tierHistory(historyTimes)
  }
  readonly property var strips: Model.cpuStrips(st, tune, tierSeries, {
    clock: strings.t("gpu.chart.clock"), temp: strings.t("gpu.chart.temp"), power: strings.t("gpu.chart.power"),
    limit: strings.t("cpu.chart.limit"), ppt: strings.t("cpu.chart.ppt"), max: strings.t("gpu.chart.max"),
    fast: strings.t("cpu.chart.fast"), dense: strings.t("cpu.chart.dense"), pkg: strings.t("cpu.chart.pkg"),
    spec: strings.t("cpu.readout.spec") })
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
  // The sample being read (hover or the keyboard), −1 for now.
  property int chartCursor: -1
  readonly property real chartTick: ChartLib.historyTick(st ? st.history : null)

  // ---- the bottom slot ----
  property var lastEdit: Live.edit()
  readonly property string restText: CpuLib.slotText(lastEdit, st ? st.message : "")
  readonly property var editLabels: ({
    "cpu.max_mhz": hasDense ? strings.t("cpu.clock.max_fast") : strings.t("cpu.clock.max"),
    "cpu.max_mhz_dense": strings.t("cpu.clock.max_dense"), "cpu.min_mhz": strings.t("cpu.clock.min"),
    "cpu.pstate_mode": strings.t("cpu.mode"), "cpu.governor": strings.t("cpu.governor"), "cpu.epp": strings.t("cpu.epp"),
    "cpu.boost": strings.t("cpu.boost"), "cpu.smt": strings.t("cpu.smt"), "cpu.idle_max": strings.t("cpu.cstates") })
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
  // A live one is the slot's last event ("Max Zen 4 → 4800 MHz · saved to
  // Custom").
  function edit(key, value, shown) {
    if (!Model.isRisky(key, value, root.stockGpuW)) {
      var label = editLabels[key] || key
      var unit = key.indexOf("_mhz") > 0 ? " MHz" : ""
      var target = editTarget
      var echo = profile && profile.builtin ? "Applied \"custom\"" : "Applied \"" + root.active + "\""
      Live.setEdit(CpuLib.editEvent(label, shown !== undefined ? shown : value, unit, target,
        { saved: strings.t("stage.event.saved"), stock: strings.t("stage.event.stock") }), st ? st.message : "", echo)
      lastEdit = Live.edit()
    }
    root.edit(key, value)
  }
  // Curve Optimizer goes through the stage both ways, a reset and a step
  // back to 0 included; an edit that lands on what the profile already
  // has drops the staged key. A key just applied is not in `tune` yet.
  function coEdit(key, value) {
    if (!Model.stagedHas(root.appliedChanges, key) && Model.coStageNoop(tune, key, value)) root.unstageEdit(key)
    else root.stageEdit(key, value)
  }
  function applyStaged() {
    Live.setEdit(null)
    lastEdit = null
    applying = true
    root.applyStaged()
  }

  // ---- Curve Optimizer selection: "" none, "all", or a core id ----
  property string coPick: ""
  readonly property var coOrder: {
    var out = ["all"]
    var groups = Model.coreGroups(tiles, hasDense)
    for (var g = 0; g < groups.length; g++)
      for (var i = 0; i < groups[g].tiles.length; i++) out.push(String(groups[g].tiles[i].core))
    return out
  }
  readonly property var pickedTile: {
    for (var i = 0; i < tiles.length; i++) if (String(tiles[i].core) === coPick) return tiles[i]
    return null
  }
  readonly property string pickedKey: coPick === "all" ? "smu.co_all" : coPick !== "" ? "smu.co_cores." + coPick : ""
  readonly property int pickedValue: coPick === "all" ? coAllValue : pickedTile ? pickedTile.co : 0

  // ---- disclosures: a rarer setting shows while it is off stock, all of
  // them once the user opens the line; the link stays while any is hidden ----
  readonly property bool eppRow: policy.showEpp && policy.eppHint !== "fixed"
  readonly property bool smtOff: !!knobs && !(knobs.smt_active === true || knobs.smt === "on")
  readonly property bool idleOff: !!knobs && Model.idleMax(knobs) !== null
  property bool stateExtraOpen: false
  readonly property bool eppShown: eppRow && stateExtraOpen
  readonly property bool smtShown: stateExtraOpen || smtOff
  readonly property bool idleShown: stateExtraOpen || idleOff
  readonly property bool stateExtraShown: eppShown || smtShown || idleShown
  readonly property bool stateExtraAll: (eppShown || !eppRow) && smtShown && idleShown

  readonly property var limitRows: [
    { stem: "fast", key: "smu.fast_w", label: strings.t("cpu.ppt_fast"), unit: " W", extra: false },
    { stem: "slow", key: "smu.slow_w", label: strings.t("cpu.ppt_slow"), unit: " W", extra: false },
    { stem: "tctl", key: "smu.tctl_c", label: strings.t("cpu.tctl"), unit: " °C", extra: false },
    { stem: "stapm", key: "smu.stapm_w", label: strings.t("cpu.stapm"), unit: " W", extra: true },
    { stem: "tdc", key: "smu.tdc_a", label: strings.t("cpu.tdc"), unit: " A", extra: true },
    { stem: "edc", key: "smu.edc_a", label: strings.t("cpu.edc"), unit: " A", extra: true }
  ]
  readonly property var limitViews: {
    var out = {}
    for (var i = 0; i < limitRows.length; i++)
      out[limitRows[i].stem] = Model.limitView(st, limitRows[i].stem, limitRows[i].key, tune, stagedChanges)
    return out
  }
  function limitSet(v) { return !!v && (v.set || v.staged || v.held || v.heldOwn) }
  property bool limitExtraOpen: false
  function limitShown(stem) {
    return stem === "stapm" ? stapmShown && (limitExtraOpen || limitSet(limitViews.stapm)) : limitExtraOpen || limitSet(limitViews[stem])
  }
  readonly property bool limitExtraAll: limitShown("tdc") && limitShown("edc")
  // STAPM is a mobile limit the desktop firmware may ignore, with no spec:
  // its row only once a value is set, held or staged.
  readonly property bool stapmShown: {
    var v = limitViews.stapm
    return !!v && (Model.num(v.stock) !== null || Model.num(v.value) !== null || v.staged)
  }

  readonly property var clockRows: [
    { which: "max", label: hasDense ? strings.t("cpu.clock.max_fast") : strings.t("cpu.clock.max") },
    { which: "max_dense", label: strings.t("cpu.clock.max_dense") },
    { which: "min", label: strings.t("cpu.clock.min") }
  ]

  // Kernel tokens as the mockup writes them, lower case.
  function tokenOptions(list) { return (list || []).map(function(v) { return { value: String(v), label: String(v) } }) }
  readonly property var onOff: [{ value: "on", label: strings.t("cpu.state.on") }, { value: "off", label: strings.t("cpu.state.off") }]
  readonly property var cstateOptions: [
    { value: "all", label: strings.t("cpu.cstates.all") }, { value: "C2", label: "≤C2" }, { value: "C1", label: "≤C1" }
  ]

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

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // Top to bottom as drawn: the chart, the power state, the clocks, the
  // limits, the Curve Optimizer grid and its stepper, the two links, then
  // the bottom bar's Discard and Apply while changes wait.
  property int cursor: -1
  property var limitItems: []
  property var clockItems: []
  readonly property var focusables: [].concat(
    [chartBox, stateMore, modeSeg, governorSeg, boostSeg, eppSeg, smtSeg, cstateSeg],
    clockItems, [limitMore], limitItems,
    [coreBox, coStepper, testRow, searchRow, slot.discardItem, slot.applyItem])
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }
  // Esc: a picked core lets go first.
  function cancel() {
    if (coPick !== "") { coPick = ""; return true }
    return false
  }

  // ---- small parts ----
  // "SMT · C-states ⌄": a control (fg, with its chevron) that opens a
  // section's rarer settings; underlined under the pointer.
  component Disclosure: Item {
    id: dis
    property string text: ""
    property bool open: false
    property bool hasCursor: false
    property string tip: ""
    signal toggled()
    function keyActivate() { toggled() }
    function keyStep(dx) { if ((dx > 0) !== open) toggled() }
    implicitWidth: disRow.implicitWidth
    implicitHeight: disRow.implicitHeight
    Row {
      id: disRow
      spacing: Commons.Style.space(4)
      Text {
        textFormat: Text.PlainText
        text: dis.text
        color: page.fg
        font.family: page.sans
        font.pixelSize: page.noteSize
        font.underline: disMouse.containsMouse
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        // 󰅀 / 󰅃
        text: dis.open ? String.fromCodePoint(0xF0143) : String.fromCodePoint(0xF0140)
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: page.noteSize
      }
    }
    CursorRing { visible: dis.hasCursor; foreground: page.fg; accent: page.accent }
    MouseArea {
      id: disMouse
      anchors.fill: parent
      anchors.margins: -Commons.Style.space(4)
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: dis.toggled()
    }
    LazyTip {
      shown: disMouse.containsMouse && dis.tip !== ""
      delay: 500
      text: dis.tip
      maxWidth: Commons.Style.space(320)
    }
  }

  // A small caption over a segmented control.
  component SegCaption: Text {
    textFormat: Text.PlainText
    color: page.root.dim2
    font.family: page.sans
    font.pixelSize: page.noteSize
  }

  // A dim line in a section: a reason, a result, an alarm.
  component Caption: Text {
    width: parent ? parent.width : 0
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.noteSize
  }

  // One Curve Optimizer cell: "C3   −5" (the value accent off 0 or staged,
  // "±0" dim at stock; the border accent while changed, staged or picked).
  component CoCell: Rectangle {
    id: cell
    property string key: ""
    property string name: ""
    property int value: 0
    property bool changed: value !== 0
    property bool staged: false
    property bool failed: false
    property string mark: ""
    property string tip: ""
    readonly property bool picked: page.coPick === key
    implicitHeight: Commons.Style.space(30)
    color: picked ? Qt.rgba(page.accent.r, page.accent.g, page.accent.b, 0.14)
      : cellMouse.containsMouse ? page.root.restFill : "transparent"
    border.width: 1
    border.color: failed ? page.urgent : picked || changed || staged ? page.accent : Qt.rgba(page.fg.r, page.fg.g, page.fg.b, Tokens.LINE_ALPHA * 1.6)
    Row {
      x: Commons.Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Commons.Style.space(2)
      Text {
        textFormat: Text.PlainText
        text: cell.name
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: page.noteSize
      }
      Text {
        visible: cell.mark !== ""
        textFormat: Text.PlainText
        text: cell.mark
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: page.noteSize
      }
    }
    Text {
      anchors.right: parent.right
      anchors.rightMargin: Commons.Style.space(7)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      // "±0" at stock, sitting back as the stepper's does; any other
      // offset (or a staged one) in the accent.
      text: Model.fmtCo(cell.value)
      color: cell.value !== 0 || cell.staged ? page.accent : page.dim
      font.family: page.fontFamily
      font.pixelSize: page.root.typeBody
      font.weight: Font.Medium
    }
    MouseArea {
      id: cellMouse
      anchors.fill: parent
      enabled: page.smuOk
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: page.coPick = cell.picked ? "" : cell.key
    }
    LazyTip {
      shown: cellMouse.containsMouse && cell.tip !== ""
      delay: 500
      text: cell.tip
      maxWidth: Commons.Style.space(320)
    }
  }

  // ======== the page ========
  Column {
    id: body
    width: parent.width
    spacing: 0

    // ---- header: the title and the subtitle (the temperature and power
    // are the chart's readouts, not repeated here) ----
    PageHeader {
      id: header
      root: page.root
      width: parent.width
      title: page.strings.t("page.cpu")
      caption: !page.st ? page.strings.t("overview.offline") : ""
    }
    Item { visible: noteStrip.visible; width: 1; height: Commons.Style.space(4) }
    EditStrip {
      id: noteStrip
      root: page.root
      visible: shown
      width: parent.width
      lead: CpuLib.modelName(page.st)
    }

    Item { visible: page.alive; width: 1; height: Commons.Style.space(8) }

    // ---- the live chart ----
    Item {
      id: chartBox
      visible: page.alive
      width: parent.width
      implicitHeight: chartColumn.implicitHeight
      readonly property int count: page.historyTimes.length
      function keyStep(dx) {
        if (count < 2) return
        var i = page.chartCursor < 0 ? count - 1 : page.chartCursor
        i = Math.max(0, Math.min(count - 1, i + dx * 5))
        page.chartCursor = i >= count - 1 && dx > 0 ? -1 : i
      }
      function keyActivate() { page.chartCursor = -1 }
      CursorRing { visible: page.focused === chartBox; foreground: page.fg; accent: page.accent }
      Column {
        id: chartColumn
        width: parent.width
        // A count again: the strip's tooltip outlives the status.
        Repeater {
          id: stripRepeater
          model: page.strips.length
          LiveStrip {
            required property int index
            readonly property var modelData: page.strips[index]
            width: chartColumn.width
            root: page.root
            label: modelData.label
            // Which sensor the temperature is (Tctl).
            tip: modelData.key === "temp" ? page.strings.t("cpu.temp.tip") : ""
            values: modelData.values
            values2: modelData.values2
            names: modelData.names || []
            suffix: modelData.suffix || ""
            dash2: !!modelData.dash2
            max: modelData.max
            limitAt: modelData.limitAt
            now: modelData.now
            lim: modelData.lim
            hot: modelData.hot
            unit: modelData.unit
            readoutWidth: page.chartReadout
            cursorIndex: page.chartCursor
            ageText: page.chartCursor >= 0 ? ChartLib.agoText(ChartLib.secondsAgo(page.chartCursor, chartBox.count, page.chartTick), "") : ""
            onHovered: function(i) { page.chartCursor = i >= chartBox.count - 1 ? -1 : i }
          }
        }
        // Under the plots: the window they cover; the board's Vcore on the
        // right. (The readouts name each line: no swatch legend.)
        Item {
          width: parent.width
          implicitHeight: Commons.Style.space(16)
          SegCaption {
            x: Commons.Style.space(56)
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: Model.historySpan(page.st) !== "" ? page.strings.t("cpu.chart.window").arg(Model.historySpan(page.st)) : ""
          }
          Segments {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            root: page.root
            size: page.noteSize
            parts: Tokens.parts(Model.cpuLiveHeading(page.st).vcore)
            wordColor: page.root.dim2
            HoverHandler { id: vcoreHover }
            LazyTip {
              shown: vcoreHover.hovered && Model.cpuLiveHeading(page.st).vcoreTip !== ""
              delay: 400
              text: Model.cpuLiveHeading(page.st).vcoreTip
              maxWidth: Commons.Style.space(320)
            }
          }
        }
      }
    }


    // ---- Power state (live) ----
    SectionLine {
      root: page.root
      visible: page.alive
      title: page.strings.t("cpu.state")
      Disclosure {
        id: stateMore
        text: page.eppRow ? page.strings.t("cpu.state.more_epp") : page.strings.t("cpu.state.more")
        open: page.stateExtraOpen
        // While some of them are hidden.
        visible: !page.stateExtraAll
        hasCursor: page.focused === stateMore
        tip: page.strings.t("cpu.state.more.tip")
        onToggled: page.stateExtraOpen = !page.stateExtraOpen
      }
    }
    // A Flow: at the panel's width boost (or the rarer ones) can wrap to
    // a line of their own rather than run past the edge.
    Flow {
      visible: page.alive
      width: parent.width
      spacing: Commons.Style.space(14)
      Column {
        spacing: Commons.Style.space(3)
        Row {
          spacing: Commons.Style.space(6)
          SegCaption { text: page.strings.t("cpu.state.mode") }
          SegCaption { visible: text !== ""; color: page.urgent; text: page.rowError("cpu.pstate_mode") !== "" ? page.strings.t("cpu.limit.failed") : "" }
        }
        Segmented {
          id: modeSeg
          outlined: true
          stripHeight: Commons.Style.space(24)
          hasCursor: page.focused === modeSeg
          options: page.tokenOptions(page.knobs ? page.knobs.pstate_modes : [])
          value: page.knobs ? String(page.knobs.pstate_mode || "") : ""
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small; figureFamily: ""
          onChanged: function(v) { page.edit("cpu.pstate_mode", v) }
        }
      }
      Column {
        visible: page.policy.showGovernor
        spacing: Commons.Style.space(3)
        Row {
          spacing: Commons.Style.space(6)
          SegCaption { text: page.strings.t("cpu.state.governor") }
          SegCaption { visible: text !== ""; color: page.urgent; text: page.rowError("cpu.governor") !== "" ? page.strings.t("cpu.limit.failed") : "" }
        }
        Segmented {
          id: governorSeg
          outlined: true
          stripHeight: Commons.Style.space(24)
          hasCursor: page.focused === governorSeg
          options: page.tokenOptions(page.knobs ? page.knobs.governors : [])
          value: page.knobs ? String(page.knobs.governor || "") : ""
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small; figureFamily: ""
          onChanged: function(v) { page.edit("cpu.governor", v) }
        }
      }
      Column {
        spacing: Commons.Style.space(3)
        Row {
          spacing: Commons.Style.space(6)
          SegCaption { text: page.strings.t("cpu.state.boost") }
          SegCaption { visible: text !== ""; color: page.urgent; text: page.rowError("cpu.boost") !== "" ? page.strings.t("cpu.limit.failed") : "" }
        }
        Segmented {
          id: boostSeg
          outlined: true
          stripHeight: Commons.Style.space(24)
          hasCursor: page.focused === boostSeg
          options: page.onOff
          value: page.knobs ? (page.knobs.boost ? "on" : "off") : ""
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small; figureFamily: ""
          onChanged: function(v) { page.edit("cpu.boost", v === "on", v) }
        }
      }
    }
    // The rarer ones: EPP (while the governor leaves it free), SMT and the
    // deepest C-state with its share of the last window ("C3 82 %").
    Item { visible: page.alive && page.stateExtraShown; width: 1; height: Commons.Style.space(6) }
    Flow {
      visible: page.alive && page.stateExtraShown
      width: parent.width
      spacing: Commons.Style.space(14)
      Column {
        visible: page.eppShown
        spacing: Commons.Style.space(3)
        Row {
          spacing: Commons.Style.space(6)
          SegCaption { text: page.strings.t("cpu.state.epp") }
          SegCaption {
            readonly property bool failed: page.rowError("cpu.epp") !== ""
            visible: text !== ""
            color: failed ? page.urgent : page.root.dim2
            text: failed ? page.strings.t("cpu.limit.failed") : page.policy.eppHint !== "" ? page.strings.t("cpu.epp." + page.policy.eppHint) : ""
          }
        }
        Segmented {
          id: eppSeg
          outlined: true
          stripHeight: Commons.Style.space(24)
          hasCursor: page.focused === eppSeg
          options: Model.EPP_OPTIONS
          value: page.knobs ? String(page.knobs.epp || "") : ""
          enabled: page.knobs !== null && page.policy.eppEnabled
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small; figureFamily: ""
          onChanged: function(v) { page.edit("cpu.epp", v) }
        }
      }
      Column {
        visible: page.smtShown
        spacing: Commons.Style.space(3)
        Row {
          spacing: Commons.Style.space(6)
          SegCaption { text: page.strings.t("cpu.state.smt") }
          SegCaption { visible: text !== ""; color: page.urgent; text: page.rowError("cpu.smt") !== "" ? page.strings.t("cpu.limit.failed") : "" }
        }
        Segmented {
          id: smtSeg
          outlined: true
          stripHeight: Commons.Style.space(24)
          hasCursor: page.focused === smtSeg
          options: page.onOff
          value: page.knobs ? (page.knobs.smt_active === true || page.knobs.smt === "on" ? "on" : "off") : ""
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small; figureFamily: ""
          onChanged: function(v) { page.edit("cpu.smt", v === "on", v) }
        }
      }
      Column {
        visible: page.idleShown
        spacing: Commons.Style.space(3)
        Row {
          spacing: Commons.Style.space(6)
          SegCaption { text: page.strings.t("cpu.state.cstates") }
          SegCaption { visible: text !== ""; color: page.urgent; text: page.rowError("cpu.idle_max") !== "" ? page.strings.t("cpu.limit.failed") : "" }
          SegCaption {
            text: page.idleView.text
            HoverHandler { id: idleHover }
            LazyTip {
              shown: idleHover.hovered && page.idleView.tip !== ""
              delay: 400
              text: page.idleView.tip
              maxWidth: Commons.Style.space(320)
            }
          }
        }
        Segmented {
          id: cstateSeg
          outlined: true
          stripHeight: Commons.Style.space(24)
          hasCursor: page.focused === cstateSeg
          options: page.cstateOptions
          value: Model.idleMax(page.knobs) || "all"
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small; figureFamily: ""
          onChanged: function(v) { page.edit("cpu.idle_max", v === "all" ? null : v, v === "all" ? page.strings.t("cpu.cstates.all") : "≤" + v) }
        }
      }
    }


    // ---- Clocks (live) ----
    SectionLine {
      root: page.root
      visible: page.alive
      title: page.strings.t("cpu.clocks")
      info: page.strings.t("cpu.clocks.info")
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
        readonly property var ro: Model.rowReadout(view, "MHz", page.readoutWords)
        readonly property bool failed: page.rowError(view.key) !== ""
        // At the firmware's own ceiling, above AMD's rating.
        readonly property bool firmwareMax: ro.kind === "rest" && ro.tail === page.readoutWords.firmwareMax
        // Max Zen 4c only on a hybrid part whose dense cores have a
        // ceiling of their own.
        visible: modelData.which !== "max_dense" || (page.hasDense && view.max < page.clockViews.max.max)
        width: parent.width
        hasCursor: page.focused === clock
        wheelScrolls: page.root.scrollable
        wheelHint: page.strings.t("slider.wheel")
        onWheelPassed: page.root.wheelPassed()
        label: modelData.label
        labelWidth: page.root.labelWidth
        readoutWidth: page.readoutWidth
        figureWidth: page.figureColumn
        reserveTail: Model.num(view.stock) !== null ? page.wasTail(page.readoutWords.stock, view.stock) : ""
        value: view.value
        stock: view.stock
        from: view.min
        to: view.max
        step: 100
        unit: " MHz"
        showRange: true
        figure: ro.figure
        unitText: ro.unit
        tail: failed ? page.strings.t("cpu.limit.failed") : ro.tail
        tailKind: failed ? "fail" : ro.kind
        tailTip: firmwareMax && !failed ? page.strings.t("cpu.readout.firmware_max_tip").arg(Model.fmt(view.spec, 0)) : ""
        changed: ro.changed
        resetText: view.set ? page.strings.t("cpu.readout.reset") : ""
        onReset: page.edit(view.key, null)
        staged: view.staged
        stagedText: page.stagedHint
        enabled: page.knobs !== null && Model.num(page.knobs.hw_max_mhz) !== null
        foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
        sansFamily: page.sans; labelSize: page.small; valueSize: page.root.typeBody; noteSize: page.noteSize
        lineColor: page.root.lineColor; stockColor: page.dim
        onMoved: function(v) { page.edit(view.key, Model.clampCpuClock(modelData.which, v, page.clockViews)) }
      }
    }


    // ---- Power limits (SMU, staged) ----
    SectionLine {
      root: page.root
      visible: page.alive
      title: page.strings.t("cpu.limits")
      hint: page.limitHint
      hintHot: page.limitRows.some(function(r) { return Model.stagedHas(page.stagedChanges, r.key) })
      info: [page.strings.t("cpu.limits.info"),
        page.smuOk && page.stockNotice.noStock ? page.strings.t("cpu.limits.nostock") : "",
        page.stapmShown ? page.strings.t("cpu.stapm.caption") : ""].filter(function(s) { return s !== "" }).join(" ")
      Disclosure {
        id: limitMore
        text: page.strings.t("cpu.limits.more")
        open: page.limitExtraOpen
        visible: !page.limitExtraAll && page.smuOk
        hasCursor: page.focused === limitMore
        tip: page.strings.t("cpu.limits.more.tip")
        onToggled: page.limitExtraOpen = !page.limitExtraOpen
      }
    }
    Caption {
      visible: page.alive && !page.smuOk
      text: page.smuReason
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
      onItemAdded: page.limitItems = Focus.items(limitRepeater)
      onItemRemoved: function(index, item) { page.limitItems = page.limitItems.filter(function(x) { return x !== item }) }
      LimitSlider {
        id: limit
        required property var modelData
        readonly property var view: page.limitViews[modelData.stem]
        readonly property var ro: Model.rowReadout(view, modelData.unit, page.readoutWords)
        readonly property bool failed: page.rowError(modelData.key) !== ""
        visible: !modelData.extra || page.limitShown(modelData.stem)
        width: parent.width
        hasCursor: page.focused === limit
        wheelScrolls: page.root.scrollable
        wheelHint: page.strings.t("slider.wheel")
        onWheelPassed: page.root.wheelPassed()
        label: modelData.label
        labelWidth: page.root.labelWidth
        readoutWidth: page.readoutWidth
        figureWidth: page.figureColumn
        reserveTail: Model.num(view.stock) !== null
          ? page.wasTail(view.stockSpec ? page.readoutWords.spec : page.readoutWords.stock, view.stock) : ""
        value: view.value
        stock: view.stock
        from: view.min
        to: view.max
        unit: modelData.unit
        showRange: true
        figure: ro.figure
        unitText: ro.unit
        tail: failed ? page.strings.t("cpu.limit.failed") : ro.tail
        tailKind: failed ? "fail" : ro.kind
        tailTip: reset.tip !== "" ? reset.tip
          : view.stockSpec && Model.num(view.stock) !== null ? page.strings.t("cpu.readout.spec_tip").arg(Model.fmt(view.stock, 0) + modelData.unit) : ""
        changed: ro.changed
        // A set limit has a way back to the firmware default: a cleared
        // key is never risky, so it goes live at once. Not for a limit the
        // daemon has no stock value to send back for (Model.limitReset):
        // the clear would leave it in the firmware, so the tail's tooltip
        // says it comes back after a reboot instead.
        readonly property var reset: Model.limitReset(page.st, modelData.key, view.set, page.resetWords)
        resetText: reset.text
        onReset: page.edit(modelData.key, null)
        // Every SMU limit stages: a drag is accent from the start.
        stagedFrom: from
        staged: view.staged
        // Per limit: one with no stock to go back to holds until reboot.
        stagedText: Model.restorable(page.st, modelData.key) ? page.limitHint : page.strings.t("cpu.hint.staged_held")
        disabledReason: page.smuReason
        foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
        sansFamily: page.sans; labelSize: page.small; valueSize: page.root.typeBody; noteSize: page.noteSize
        lineColor: page.root.lineColor; stockColor: page.dim
        onMoved: function(v) { page.edit(modelData.key, Math.round(v)) }
      }
    }


    // ---- Curve Optimizer (staged) ----
    SectionLine {
      root: page.root
      visible: page.alive
      title: page.strings.t("cpu.co")
      hint: !page.smuOk ? page.strings.t("cpu.limits.unavailable") : page.stagedHint
      hintHot: Model.stagedHas(page.stagedChanges, "smu.co_all") || page.tiles.some(function(t) { return t.staged })
      info: [page.strings.t("cpu.co.info"), page.bestCores.length > 0 ? page.strings.t("cpu.co.best") : ""].filter(function(s) { return s !== "" }).join(" ")
    }
    Item { visible: page.alive; width: 1; height: Commons.Style.space(2) }
    // The cells as one keyboard stop: ←/→ pick the previous/next (All,
    // then Zen 4, then Zen 4c; the stepper under the grid sets it), Enter
    // picks the first or lets go.
    Item {
      id: coreBox
      visible: page.alive && page.tiles.length > 0
      enabled: page.smuOk
      width: parent.width
      implicitHeight: coRow.implicitHeight
      opacity: enabled ? 1 : Tokens.DISABLED_OPACITY
      function keyStep(dx) {
        var order = page.coOrder
        var i = order.indexOf(page.coPick)
        i = i < 0 ? (dx < 0 ? order.length - 1 : 0) : Focus.moveIndex(i, order.length, dx)
        if (i >= 0) page.coPick = order[i]
      }
      function keyActivate() { page.coPick = page.coPick !== "" ? "" : "all" }
      CursorRing { visible: page.focused === coreBox; foreground: page.fg; accent: page.accent }

      readonly property var groups: Model.coreGroups(page.tiles, page.hasDense)
      readonly property real gap: Commons.Style.space(12)
      readonly property real cellGap: Commons.Style.space(6)
      readonly property int cells: page.tiles.length + 1
      readonly property real cellWidth: Math.floor((width - gap * groups.length - cellGap * Math.max(0, cells - 1 - groups.length)) / Math.max(1, cells))

      Row {
        id: coRow
        spacing: coreBox.gap
        Column {
          spacing: Commons.Style.space(3)
          SegCaption { text: page.strings.t("cpu.co.tier.all") }
          CoCell {
            width: coreBox.cellWidth
            key: "all"
            name: page.strings.t("cpu.co.cell.all")
            value: page.coAllValue
            staged: Model.stagedHas(page.stagedChanges, "smu.co_all")
            failed: page.rowError("smu.co_all") !== "" && !staged
            tip: page.strings.t("cpu.co.cell.tip").arg(page.strings.t("cpu.co.all"))
          }
        }
        // The models are counts: the tiles carry live clocks, and a list
        // would rebuild the cells with every status, in the middle of a
        // click too.
        Repeater {
          model: coreBox.groups.length
          Column {
            id: tier
            required property int index
            readonly property var group: coreBox.groups[index] || { tier: "", tiles: [] }
            spacing: Commons.Style.space(3)
            SegCaption {
              text: tier.group.tier === "fast" ? page.strings.t("cpu.co.tier.fast")
                : tier.group.tier === "dense" ? page.strings.t("cpu.co.tier.dense") : page.strings.t("cpu.co.per_core").arg("").trim()
            }
            Row {
              spacing: coreBox.cellGap
              Repeater {
                model: tier.group.tiles.length
                CoCell {
                  required property int index
                  readonly property var modelData: tier.group.tiles[index] || { core: "", tier: "", co: 0, override: false, staged: false, mhz: null }
                  width: coreBox.cellWidth
                  key: String(modelData.core)
                  name: "C" + modelData.core
                  value: modelData.co
                  changed: modelData.override || modelData.co !== 0
                  staged: modelData.staged
                  failed: page.rowError("smu.co_cores." + modelData.core) !== "" && !modelData.staged
                  mark: page.bestCores.indexOf(modelData.core) >= 0 ? "★" : ""
                  tip: ["C" + modelData.core, Model.tierLabel(modelData.tier, page.hasDense), Model.fmtMhz(modelData.mhz),
                    page.strings.t("cpu.co.cell.tip").arg("C" + modelData.core)].filter(function(s) { return s !== "" }).join(" · ")
                }
              }
            }
          }
        }
      }
    }
    // The picked cell's offset: "C3 offset [− −5 +] reset", and what is
    // known about it (a refused write, a per-core result, past the BIOS).
    Item { visible: page.alive && page.coPick !== ""; width: 1; height: Commons.Style.space(6) }
    Row {
      visible: page.alive && page.coPick !== ""
      spacing: Commons.Style.space(8)
      Text {
        anchors.verticalCenter: parent.verticalCenter
        width: page.root.labelWidth
        textFormat: Text.PlainText
        text: page.strings.t("cpu.co.edit").arg(page.coPick === "all" ? page.strings.t("cpu.co.all") : "C" + page.coPick)
        color: page.dim
        font.family: page.sans
        font.pixelSize: page.small
      }
      Stepper {
        id: coStepper
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === coStepper
        value: page.pickedValue
        from: -50
        to: 30
        clearText: page.strings.t("cpu.co.reset")
        // Any offset off 0 (or a staged one) in the accent; "±0" stays dim.
        highlight: page.pickedValue !== 0 || Model.stagedHas(page.stagedChanges, page.pickedKey)
        warn: Model.coBeyondBios(page.pickedValue)
        hint: coStepper.warn ? page.strings.t("cpu.co.beyond") : ""
        enabled: page.smuOk && page.coPick !== ""
        foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
        sansFamily: page.sans; wordSize: page.noteSize
        onChanged: function(v) { page.coEdit(page.pickedKey, v) }
        onCleared: page.coEdit(page.pickedKey, null)
      }
      Text {
        readonly property bool failed: page.rowError(page.pickedKey) !== "" && !Model.stagedHas(page.stagedChanges, page.pickedKey)
        anchors.verticalCenter: parent.verticalCenter
        visible: text !== ""
        textFormat: Text.PlainText
        text: failed ? page.strings.t("cpu.limit.failed")
          : page.pickedTile && page.pickedTile.test !== null ? page.strings.t(page.pickedTile.test === "pass" ? "core.pass" : "core.fail") : ""
        color: failed || (page.pickedTile && page.pickedTile.test === "fail") ? page.urgent : page.dim
        font.family: page.sans
        font.pixelSize: page.noteSize
      }
    }
    // The profile's all-core result (one per profile), only when there is
    // one; staged edits run ahead of it.
    Item { visible: gridLine.visible; width: 1; height: Commons.Style.space(4) }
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
    Item { visible: page.alive; width: 1; height: Commons.Style.space(4) }
    // The Test page's doors (a sub-page: "‹ CPU" comes back here): the
    // per-core test, and the Curve Optimizer search with its state while
    // one runs ("Searching · core 3 at −20").
    Row {
      visible: page.alive
      width: parent.width
      spacing: Commons.Style.space(16)
      DoorRow {
        id: testRow
        root: page.root
        width: (parent.width - parent.spacing) / 2
        hasCursor: page.focused === testRow
        name: page.strings.t("cpu.test.title")
        onOpened: page.root.openPage("test", { kind: "percore" })
      }
      DoorRow {
        id: searchRow
        root: page.root
        width: (parent.width - parent.spacing) / 2
        visible: page.optLine !== null && page.smuOk
        hasCursor: page.focused === searchRow
        name: page.strings.t("cpu.test.search")
        summary: page.optLine && (page.optLine.active || OptLib.job(page.st) && OptLib.job(page.st).state === "done") ? page.optLine.text : ""
        onOpened: page.root.openPage("test", { kind: "optimize" })
      }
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
