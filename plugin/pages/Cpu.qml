import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/focus.js" as Focus
import "../lib/chart.js" as ChartLib
import "../lib/cpu.js" as CpuLib
import "../lib/optimize.js" as OptLib
import "../lib/sections.js" as Sections
import "../lib/tokens.js" as Tokens
import "../components"

// CPU page (the A+B layout): a header, the "Editing …" strip, and five
// collapsed Sections that each read as one line ("Clocks  min 2394 MHz ·
// max stock"; a value off stock in accent, the stock one in its tooltip)
// and open in place into today's controls:
//   Power state      amd-pstate mode, governor, EPP, boost, SMT, C-states (live)
//   Clocks           the clock limits (live, or staged per the risk rule)
//   Power limits     SMU limits with the stock tick (staged)
//   Curve Optimizer  the core grid (staged, a reset too)
//   Live charts      the live chart (Section "History" in the code)
// then two lines that open the Test page: "Per-core test ›"
// (the per-core kind) and "CO search ›" (the CO search
// tab, with the search's state on the line while one runs). Every section
// starts closed; what the user opens stays open for the session
// (lib/sections.js; the charts keep root.cpuLiveOpen, and open by
// themselves while a CPU test runs or a profile waits for Keep/Revert).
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
  // Control words and row names (13 px at base 12), notes a size under.
  readonly property int small: root.typeSmall
  readonly property int noteSize: Math.max(Style.font.caption, root.typeSmall - 1)
  readonly property color labelColor: Qt.rgba(fg.r, fg.g, fg.b, 0.78)

  readonly property var knobs: st && st.cpu && st.cpu.knobs ? st.cpu.knobs : null
  // The knobs before the daemon's first write (a newer daemon only): what
  // "changed" is measured against.
  readonly property var cpuStock: st && st.cpu && st.cpu.stock ? st.cpu.stock : null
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
  // The Curve Optimizer search (lib/optimize.js cpuLine), null when the
  // daemon has none: its state goes on the search line while it runs.
  readonly property var optLine: OptLib.cpuLine(st, {
    find: strings.t("cpu.opt.find"), searching: strings.t("cpu.opt.searching"),
    searchingAt: strings.t("cpu.opt.searching_at"), paused: strings.t("cpu.opt.paused"),
    done: strings.t("cpu.opt.done") })
  readonly property bool hasDense: !!(knobs && knobs.has_dense)
  readonly property var readoutWords: ({
    held: strings.t("cpu.limit.held"), heldUnknown: strings.t("cpu.limit.held_unknown"),
    heldOwn: strings.t("cpu.limit.held_own"),
    stock: strings.t("cpu.stock"), spec: strings.t("cpu.limit.spec"), boot: strings.t("cpu.limit.stock"),
    driverMaxTip: strings.t("cpu.clock.driver_max_tip"),
    driverDefault: strings.t("cpu.clock.driver_default"),
    now: strings.t("cpu.limit.now"), specTip: strings.t("cpu.limit.spec_tip")
  })
  // One readout column for every slider on the page, the GPU page's width,
  // so the tracks of both pages end at the same x; the notes are kept short
  // to fit it ("5000 MHz spec", "driver default").
  readonly property real readoutWidth: Style.space(108)
  // What a change does, said where it is made: each open Section's hint
  // in one grammar (lib/cpu.js editHint), "applies now · saves to Custom"
  // for a live section (a built-in forks into Custom on the first edit,
  // the strip under the header says so too), "needs Apply · reverts in
  // 20 s unless kept" for a staged one.
  readonly property string editTarget: CpuLib.editTarget(st, root.active, Model.profileLabel)
  readonly property var hintWords: ({
    live: strings.t("cpu.hint.live"), liveBare: strings.t("cpu.hint.live_bare"),
    staged: strings.t("cpu.hint.staged"), stagedBare: strings.t("cpu.hint.staged_bare") })
  readonly property string liveHint: CpuLib.editHint(false, editTarget, null, hintWords)
  readonly property string stagedHint: CpuLib.editHint(true, "", st ? st.confirm_seconds : null, hintWords)
  // A changed value's stock after it in the summary while it fits
  // (lib/cpu.js fitWas); the Section's tooltip otherwise.
  readonly property string wasWord: strings.t("cpu.summary.was")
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
  // Every limit's view, for its row and for the section's summary.
  readonly property var limitViews: {
    var out = {}
    for (var i = 0; i < limitRows.length; i++)
      out[limitRows[i].stem] = Model.limitView(st, limitRows[i].stem, limitRows[i].key, tune, stagedChanges)
    return out
  }

  // STAPM is a mobile limit the desktop firmware may ignore, with no spec
  // to show: its row (and the caption about it) only once a value is set,
  // held or staged.
  readonly property bool stapmShown: {
    var v = limitViews.stapm
    return !!v && (Model.num(v.stock) !== null || Model.num(v.value) !== null || v.staged)
  }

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

  spacing: 0

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // Top to bottom: each Section's header, then (while it is open) its
  // controls; a closed section's controls are not visible, so Tab goes
  // from header to header. The limit and clock rows come from Repeaters
  // whose model only changes with the connection, so they are listed one
  // by one (`limitItems`, `clockItems`, kept by the Repeaters).
  property int cursor: -1
  property var limitItems: []
  property var clockItems: []
  readonly property var focusables: [].concat(
    stateSection.keys([modeSeg, governorSeg, eppSeg, boostToggle, smtToggle, cstateSeg]),
    clockSection.keys(clockItems),
    limitSection.keys(limitItems),
    coSection.keys([coAllStepper, coreBox, coreStepper]),
    historySection.keys([cpuChart]),
    [testRow, searchRow])
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // A dim line in a section's well: a reason, a result, an alarm.
  component Caption: Text {
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.noteSize
  }

  // A short note after a control: dim ("active mode only") or urgent
  // ("not applied").
  component RowNote: Text {
    visible: text !== ""
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.noteSize
  }

  // A door to another page, one line between hairlines (Home's door
  // line): the name (sans, body size, fg) left; on the right an optional
  // dim state and the chevron.
  component DoorRow: Item {
    id: door
    property string name: ""
    property string summary: ""
    property bool hasCursor: false
    readonly property bool hot: doorMouse.containsMouse || hasCursor
    signal opened()
    function keyActivate() { opened() }

    width: parent.width
    implicitHeight: Style.space(44)

    Rectangle {
      visible: doorMouse.containsMouse
      x: -page.root.wellBleed
      y: 1
      width: parent.width + 2 * page.root.wellBleed
      height: parent.height - 1
      radius: Style.cornerRadius
      color: page.root.restFill
    }
    Rectangle { width: parent.width; height: 1; color: page.root.lineColor }
    Item {
      x: -page.root.wellBleed + Style.space(3)
      y: Style.space(4)
      width: parent.width + 2 * page.root.wellBleed - 2 * Style.space(3)
      height: parent.height - Style.space(8)
      CursorRing { visible: door.hasCursor; baseRadius: Style.cornerRadius; foreground: page.fg; accent: page.accent }
    }
    Text {
      id: doorName
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      width: Math.min(implicitWidth, parent.width - doorChevron.width - Style.space(16))
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: door.name
      color: page.fg
      font.family: page.sans
      font.pixelSize: page.root.typeBody
    }
    Segments {
      anchors.right: doorChevron.left
      anchors.rightMargin: Style.space(10)
      anchors.baseline: doorName.baseline
      root: page.root
      size: page.small
      maxWidth: Math.max(0, door.width - doorName.width - doorChevron.width - Style.space(36))
      parts: Tokens.parts(door.summary)
      wordColor: door.hot ? page.fg : page.dim
    }
    // 󰅂, Home's door mark (Nerd Font, the bar's mono).
    Text {
      id: doorChevron
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: String.fromCodePoint(0xF0142)
      color: door.hot ? page.fg : page.dim
      font.family: page.fontFamily
      font.pixelSize: page.root.typeSmall
    }
    MouseArea {
      id: doorMouse
      x: -page.root.wellBleed
      width: parent.width + 2 * page.root.wellBleed
      height: parent.height
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: door.opened()
    }
  }

  // The name of a control row, in the slider labels' column.
  component RowName: Text {
    width: page.root.labelWidth
    elide: Text.ElideRight
    textFormat: Text.PlainText
    color: page.labelColor
    font.family: page.sans
    font.pixelSize: page.small
  }

  // ---- header ----
  // The title, the part in words ("Ryzen 5 8500G, 2 Zen 4 + 4 Zen 4c"),
  // and the temperature and package power on the right ("52 °C 19 W")
  // over each core type's clock ("Zen 4 5.1 · Zen 4c 3.7 GHz",
  // Model.cpuTierClocks); which sensor the temperature is (Tctl) is a
  // tooltip on it.
  Item {
    width: parent.width
    implicitHeight: header.implicitHeight

    PageHeader {
      id: header
      root: page.root
      width: parent.width
      title: page.strings.t("page.cpu")
      caption: !page.st ? page.strings.t("overview.offline") : CpuLib.identity(page.st)
      valueParts: CpuLib.figure(page.st)
      // Under it, each core type's clock now ("Zen 4 5.1 · Zen 4c 3.7 GHz").
      valueLabelParts: Model.cpuTierClocks(page.st)
      valueUrgent: page.head.urgent
    }
    // Over the right (figure) part only; it takes no clicks.
    Item {
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      width: parent.width * 0.3
      HoverHandler { id: tempHover }
      Controls.ToolTip.visible: tempHover.hovered && page.head.value !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.strings.t("cpu.temp.tip")
    }
  }

  Item { width: 1; height: Style.space(12) }

  // ---- where edits go ----
  // "Changes save to co-test" and what is known about that profile ("✓
  // kept and tested 7 h ago"); on a built-in "Changes save to custom" and
  // that the built-in stays as it is (Model.editNote's rule).
  EditStrip {
    id: stripBox
    root: page.root
    width: parent.width
  }

  Item { visible: stripBox.visible; width: 1; height: Style.space(14) }

  // ---- Power state (live) ----
  Section {
    id: stateSection
    visible: page.alive
    root: page.root
    width: parent.width
    divider: false
    hasCursor: page.focused === stateSection.header
    name: page.strings.t("cpu.state")
    summaryParts: CpuLib.stateSummary(page.knobs, page.policy, Model.idleMax(page.knobs), page.cpuStock, page.tune, { was: page.wasWord })
    changed: CpuLib.stateChanged(page.knobs, page.policy, Model.idleMax(page.knobs), page.cpuStock, page.tune)
    stock: CpuLib.stateStockText(page.cpuStock, page.knobs)
    hint: page.liveHint
    expanded: Sections.isOpen("cpu.state")
    onToggled: function(open) { Sections.setOpen("cpu.state", open) }
    contentSpacing: Style.space(8)

    Row {
      width: parent.width
      spacing: Style.space(8)
      RowName { anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.mode") }
      Segmented {
        id: modeSeg
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === modeSeg
        options: Model.modeOptions(page.knobs)
        value: page.knobs ? String(page.knobs.pstate_mode || "") : ""
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small
        onChanged: function(v) { page.edit("cpu.pstate_mode", v) }
      }
    }

    // The governor: what passive and guided modes obey, and in active mode
    // what decides whether EPP is free (performance pins it).
    Row {
      visible: page.policy.showGovernor
      width: parent.width
      spacing: Style.space(8)
      RowName { anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.governor") }
      Segmented {
        id: governorSeg
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === governorSeg
        options: Model.governorOptions(page.knobs)
        value: page.knobs ? String(page.knobs.governor || "") : ""
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small
        onChanged: function(v) { page.edit("cpu.governor", v) }
      }
      RowNote {
        anchors.verticalCenter: parent.verticalCenter
        text: page.rowError("cpu.governor") !== "" ? page.strings.t("cpu.limit.failed") : ""
        color: page.urgent
      }
    }

    // EPP only acts in amd-pstate's active mode; while the performance
    // governor pins it the row is not shown at all (the governor row is
    // the control then). Off, with the reason, only when no governor row
    // can take its place.
    Row {
      visible: page.policy.showEpp && page.policy.eppHint !== "fixed"
      width: parent.width
      spacing: Style.space(8)
      RowName { anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.epp") }
      Segmented {
        id: eppSeg
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === eppSeg
        options: Model.EPP_OPTIONS
        value: page.knobs ? String(page.knobs.epp || "") : ""
        enabled: page.knobs !== null && page.policy.eppEnabled
        foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small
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
      width: parent.width
      spacing: Style.space(8)
      RowName { anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.cores") }
      Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(16)
        Toggle {
          id: boostToggle
          anchors.verticalCenter: parent.verticalCenter
          hasCursor: page.focused === boostToggle
          label: page.strings.t("cpu.boost")
          checked: !!(page.knobs && page.knobs.boost)
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small
          onToggled: function(on) { page.edit("cpu.boost", on) }
        }
        Toggle {
          id: smtToggle
          anchors.verticalCenter: parent.verticalCenter
          hasCursor: page.focused === smtToggle
          label: page.strings.t("cpu.smt")
          checked: !!(page.knobs && (page.knobs.smt_active === true || page.knobs.smt === "on"))
          enabled: page.knobs !== null
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small
          onToggled: function(on) { page.edit("cpu.smt", on) }
        }
      }
    }

    Row {
      width: parent.width
      spacing: Style.space(8)
      RowName { anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.cstates") }
      Segmented {
        id: cstateSeg
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === cstateSeg
        options: page.cstateOptions
        value: Model.idleMax(page.knobs) || "all"
        enabled: page.knobs !== null
        foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.small
        onChanged: function(v) { page.edit("cpu.idle_max", v === "all" ? null : v) }
      }
      // The deepest state's share of the daemon's last window ("C3
      // 82 %"); every state's share on hover.
      RowNote {
        anchors.verticalCenter: parent.verticalCenter
        text: page.idleView.text
        HoverHandler { id: idleHover }
        Controls.ToolTip.visible: idleHover.hovered && page.idleView.tip !== ""
        Controls.ToolTip.delay: 400
        Controls.ToolTip.text: page.idleView.tip
      }
    }
  }

  // ---- Clocks (sysfs scaling_min/max_freq) ----
  // Max and Min share the hardware range; Max Zen 4c's track ends at the
  // dense cores' own rated maximum (Model.cpuClockView), and the row only
  // appears while that differs from the Max row's end. The max rows' tick
  // is AMD's rated clock.
  Section {
    id: clockSection
    visible: page.alive
    root: page.root
    width: parent.width
    hasCursor: page.focused === clockSection.header
    name: page.strings.t("cpu.clocks")
    // "min 2394 MHz · max stock": the limits set, "stock" at the driver's
    // maximum; Max Zen 4c only on a part that has one.
    readonly property var views: page.hasDense ? page.clockViews : { min: page.clockViews.min, max: page.clockViews.max }
    readonly property var words: ({ min: page.strings.t("cpu.summary.min"), max: page.strings.t("cpu.summary.max"),
      maxDense: page.strings.t("cpu.summary.max_dense"), stock: page.strings.t("cpu.summary.stock"),
      was: page.wasWord, budget: CpuLib.SUMMARY_CHARS + 4 })
    summaryParts: CpuLib.clocksSummary(views, words)
    changed: CpuLib.clocksChanged(views)
    stock: CpuLib.clocksStockText(views, words)
    hint: page.clocksRisky ? page.stagedHint : page.liveHint
    info: page.strings.t("cpu.clocks.info")
    expanded: Sections.isOpen("cpu.clocks")
    onToggled: function(open) { Sections.setOpen("cpu.clocks", open) }
    contentSpacing: Style.space(6)

    Repeater {
      id: clockRepeater
      model: page.alive ? page.clockRows : []
      onItemAdded: page.clockItems = Focus.items(clockRepeater)
      onItemRemoved: function(index, item) { page.clockItems = page.clockItems.filter(function(x) { return x !== item }) }

      LimitSlider {
        id: clock
        required property var modelData
        readonly property var view: page.clockViews[modelData.which]
        // "5273 MHz" over "5000 MHz spec" / "stock" / "driver default"; the
        // note's tooltip says the 5273 MHz is the driver's maximum.
        readonly property var lines: Model.clockReadout(view, page.readoutWords)
        readonly property bool failed: page.rowError(view.key) !== ""
        // Max Zen 4c only on a hybrid part whose dense cores have a ceiling
        // of their own; at the same maximum there is one Max row.
        visible: modelData.which !== "max_dense" || (page.hasDense && view.max < page.clockViews.max.max)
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
        enabled: page.knobs !== null && Model.num(page.knobs.hw_max_mhz) !== null
        foreground: page.fg; fontFamily: page.fontFamily
        sansFamily: page.sans; labelSize: page.small; noteSize: page.noteSize; labelColor: page.labelColor
        onMoved: function(v) { page.edit(view.key, Model.clampCpuClock(modelData.which, v, page.clockViews)) }
      }
    }
  }

  // ---- Power limits (SMU) ----
  Section {
    id: limitSection
    visible: page.alive
    root: page.root
    width: parent.width
    hasCursor: page.focused === limitSection.header
    name: page.strings.t("cpu.limits")
    // "15 / 88 W PPT": the package power now against the PPT limit.
    summaryParts: CpuLib.limitsSummary(page.limitViews, page.smuReason, {
      stock: page.strings.t("cpu.summary.stock"), unavailable: page.strings.t("cpu.summary.unavailable"),
      held: page.strings.t("cpu.summary.held"), more: page.strings.t("cpu.summary.more"), was: page.wasWord,
      spec: page.strings.t("cpu.summary.spec") },
      page.st && page.st.cpu && page.st.cpu.reading ? page.st.cpu.reading.package_w : null)
    changed: CpuLib.limitsChanged(page.limitViews)
    stock: CpuLib.limitsStockText(page.limitViews)
    // Firmware that cannot report stock back keeps a change until reboot,
    // a revert included: the hint says that instead of the revert window.
    hint: page.limitsHint === "unavailable" ? page.strings.t("cpu.limits.unavailable")
      : page.smuOk && page.stockNotice.noStock ? page.strings.t("cpu.hint.staged_held") : page.stagedHint
    // What the caps are; that without a PM table there is no live readout
    // and a changed limit stays until reboot; that STAPM is a mobile
    // limit: the well's top paragraph.
    info: [page.strings.t(changed ? "cpu.limits.info" : "cpu.limits.info.stock"),
      page.smuOk && page.stockNotice.noStock ? page.strings.t("cpu.limits.nostock") : "",
      page.stapmShown ? page.strings.t("cpu.stapm.caption") : ""].filter(function(s) { return s !== "" }).join(" ")
    expanded: Sections.isOpen("cpu.limits")
    onToggled: function(open) { Sections.setOpen("cpu.limits", open) }
    contentSpacing: Style.space(6)

    Caption {
      visible: !page.smuOk
      text: page.smuReason
    }

    // The one alarm: values the SMU keeps until a reboot.
    Caption {
      visible: page.stockNotice.reboot !== ""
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
        // "88 W" over a dim "stock · 21 W now"; "120 W" over "held until reboot".
        readonly property var lines: Model.limitReadout(view, modelData.unit, page.readoutWords)
        // The last apply failed for this limit: "not applied" in urgent.
        readonly property bool failed: page.rowError(modelData.key) !== ""

        // STAPM is a mobile limit the desktop firmware may ignore, with no
        // spec to show: the row only appears once a value is set (or held).
        visible: modelData.stem !== "stapm" || page.stapmShown
        hasCursor: page.focused === limit
        wheelScrolls: page.root.scrollable
        wheelHint: page.strings.t("slider.wheel")
        onWheelPassed: page.root.wheelPassed()

        width: parent.width
        labelWidth: page.root.labelWidth
        readoutWidth: page.readoutWidth
        label: modelData.label
        value: view.value
        stock: view.stock
        // Scaled from the spec (about ¼× to 2×); past the spec tints urgent.
        // A value outside the track pins the knob, the readout says the number.
        from: view.min
        to: view.max
        // Every SMU limit stages: a drag fills in accent from the start
        // (the section hint says "changes need Apply").
        stagedFrom: from
        warnFrom: view.warnFrom
        warnColor: page.urgent
        unit: modelData.unit
        showRange: true
        readout: lines.readout
        note: lines.note
        noteTip: lines.tip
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
        disabledReason: page.smuReason
        foreground: page.fg; fontFamily: page.fontFamily
        sansFamily: page.sans; labelSize: page.small; noteSize: page.noteSize; labelColor: page.labelColor
        onMoved: function(v) { page.edit(modelData.key, Math.round(v)) }
      }
    }
  }

  // ---- Curve Optimizer (staged) ----
  Section {
    id: coSection
    visible: page.alive
    root: page.root
    width: parent.width
    hasCursor: page.focused === coSection.header
    name: page.strings.t("cpu.co")
    summaryParts: CpuLib.coSummary(page.coAllValue, page.tiles, page.smuReason, {
      all: page.strings.t("cpu.co.all_cores"), perCore: page.strings.t("cpu.co.per_core"),
      stock: page.strings.t("cpu.summary.stock"), unavailable: page.strings.t("cpu.summary.unavailable"), was: page.wasWord })
    changed: CpuLib.coChanged(page.coAllValue, page.tiles)
    stock: page.strings.t("cpu.summary.co_stock")
    hint: !page.smuOk ? page.strings.t("cpu.limits.unavailable") : page.stagedHint
    // How to reach a core's own offset and what the ★ on a tile means
    // (only when the status carries preferred-core rankings); the grid
    // names its tiers itself.
    info: [page.strings.t("cpu.co.info"),
      page.bestCores.length > 0 ? page.strings.t("cpu.co.best") : ""].filter(function(s) { return s !== "" }).join(" ")
    expanded: Sections.isOpen("cpu.co")
    onToggled: function(open) { Sections.setOpen("cpu.co", open) }
    contentSpacing: Style.space(8)

    Row {
      width: parent.width
      spacing: Style.space(8)
      RowName { anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.co.all") }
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
        sansFamily: page.sans; wordSize: page.noteSize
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

    // The grid as one keyboard stop: ←/→ select the previous/next core in
    // the grid's order (Zen 4 first, then Zen 4c; its stepper opens under
    // the grid), Enter selects the first or deselects.
    Item {
      id: coreBox
      visible: page.tiles.length > 0
      enabled: page.smuOk
      width: parent.width
      implicitHeight: coreGrid.implicitHeight

      function keyStep(dx) {
        var cores = coreGrid.order
        var i = cores.indexOf(page.selectedCore)
        i = i < 0 ? (dx < 0 ? cores.length - 1 : 0) : Focus.moveIndex(i, cores.length, dx)
        if (i >= 0) page.selectedCore = cores[i]
      }
      function keyActivate() {
        page.selectedCore = page.selectedCore >= 0 || coreGrid.order.length === 0 ? -1 : coreGrid.order[0]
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
        foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
        sansFamily: page.sans
        onTapped: function(core) { page.selectedCore = page.selectedCore === core ? -1 : core }
      }
    }

    // The profile's test result (one all-core run per profile) under the
    // grid, only when there is one. The daemon drops a result when the
    // profile's tune changes, so a shown result is current; only staged
    // edits can run ahead of it.
    Caption {
      id: gridLine
      visible: page.tiles.length > 0 && page.testLine.state !== ""
      text: page.testLine.state === ""
        ? ""
        : page.strings.t(page.testLine.state === "pass" ? "cpu.test.pass" : "cpu.test.fail")
            .arg(page.testLine.duration).replace(/ · $/, "")
          + (Model.stagedSmu(page.stagedChanges) ? " · " + page.strings.t("cpu.test.staged") : "")
      color: page.testLine.state === "fail" ? page.urgent : page.dim
    }

    Row {
      visible: page.selectedTile !== null
      width: parent.width
      spacing: Style.space(8)
      RowName {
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
        sansFamily: page.sans; wordSize: page.noteSize
        onChanged: function(v) { page.coEdit("smu.co_cores." + page.selectedCore, v) }
        onCleared: page.coEdit("smu.co_cores." + page.selectedCore, null)
      }
      // A refused write first; else only a per-core run says anything about
      // one core.
      RowNote {
        readonly property bool failed: !!page.selectedTile && !page.selectedTile.staged
          && page.rowError("smu.co_cores." + page.selectedCore) !== ""
        anchors.verticalCenter: parent.verticalCenter
        text: failed ? page.strings.t("cpu.limit.failed")
          : page.selectedTile && page.selectedTile.test !== null
          ? page.strings.t(page.selectedTile.test === "pass" ? "core.pass" : "core.fail")
          : ""
        color: failed || (page.selectedTile && page.selectedTile.test === "fail") ? page.urgent : page.dim
      }
    }
  }

  // ---- History (the live chart) ----
  // The GPU chart's anatomy for the CPU: clock (to the driver ceiling),
  // temperature (to the Tctl limit) and package power (to PPT), three
  // bands over the pushed history (Model.cpuChartSeries); the Clock band is
  // the average with the fastest core as a dimmer line under it. Closed,
  // the summary is the one reading shown nowhere else on the page, the
  // board's Vcore ("Vcore 1.16 V"; the newest samples without the sensor);
  // open, the hint is the session's peak clock, which the bands do not
  // carry ("session peak 5147 MHz"). It opens by itself while a CPU test
  // runs or a profile waits for Keep/Revert (Model.cpuLiveAuto), and goes
  // back to the user's choice (root.cpuLiveOpen) after; a click meanwhile
  // closes it for that stretch.
  Section {
    id: historySection
    readonly property bool auto: Model.cpuLiveAuto(page.st)
    readonly property var heading: Model.cpuLiveHeading(page.st)
    onAutoChanged: expanded = auto || page.root.cpuLiveOpen
    visible: page.alive
    root: page.root
    width: parent.width
    hasCursor: page.focused === historySection.header
    name: page.strings.t("cpu.history")
    summaryParts: CpuLib.historySummary(heading.vcore, Model.cpuLiveSummary(page.st))
    hint: heading.text
    expanded: auto || page.root.cpuLiveOpen
    onToggled: function(open) { if (!historySection.auto) page.root.cpuLiveOpen = open }

    Chart {
      id: cpuChart
      visible: sampleCount > 1
      width: parent.width
      // The GPU chart's height and equal bands, so both pages draw their
      // readings at one scale (lib/chart.js).
      height: Style.space(ChartLib.LIVE_HEIGHT)
      hasCursor: page.focused === cpuChart
      dim2: page.root.dim2
      // The clock in the data tint, temperature and power neutral (the
      // panel's tempColor / powerColor, as on the Test page); the
      // temperature goes urgent only when actually hot.
      series: Model.cpuChartSeries(page.st, page.tune,
        { clock: String(page.root.dataColor), temp: String(page.root.tempColor), tempHot: String(page.urgent),
          power: String(page.root.powerColor) },
        { clock: page.strings.t("cpu.chart.clock"), temp: page.strings.t("gpu.chart.temp"), power: page.strings.t("gpu.chart.power"),
          max: page.strings.t("gpu.chart.max"), tctl: page.strings.t("cpu.chart.tctl"), ppt: page.strings.t("cpu.chart.ppt"),
          spec: page.strings.t("cpu.chart.spec"), peakCore: page.strings.t("cpu.chart.peak_core"), cores: page.strings.t("cpu.chart.cores") })
      weights: ChartLib.BAND_WEIGHTS
      tick: ChartLib.historyTick(page.st ? page.st.history : null)
      nowText: page.strings.t("gpu.chart.now")
      // The axis row reads the window once: "last 2 min … now".
      note: Model.historySpan(page.st) !== "" ? page.strings.t("cpu.live.hint").arg(Model.historySpan(page.st)) : ""
      foreground: page.fg
      accent: page.accent
      fontFamily: page.fontFamily
      sansFamily: page.sans
      labelSize: page.noteSize
      fillColor: "transparent"
    }
  }

  // ---- the Test page's doors ----
  // Two lines under the sections, each a door to the Test page (a
  // sub-page: "‹ CPU" comes back here): the per-core test, and the Curve
  // Optimizer search (its state on the right while one runs or is done:
  // "Searching · core 3 at −20"; the search's own wording, lib/optimize.js).
  Item { visible: page.alive; width: 1; height: Style.space(20) }
  DoorRow {
    id: testRow
    visible: page.alive
    hasCursor: page.focused === testRow
    name: page.strings.t("cpu.test.title")
    onOpened: page.root.openPage("test", { kind: "percore" })
  }
  DoorRow {
    id: searchRow
    visible: page.alive && page.optLine !== null && page.smuOk
    hasCursor: page.focused === searchRow
    name: page.strings.t("cpu.test.search")
    summary: page.optLine && (page.optLine.active || OptLib.job(page.st) && OptLib.job(page.st).state === "done") ? page.optLine.text : ""
    onOpened: page.root.openPage("test", { kind: "optimize" })
  }
}
