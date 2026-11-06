import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/focus.js" as Focus
import "../components"

// CPU page: amd-pstate mode, EPP, boost, SMT and C-state controls (live),
// SMU power limits with the stock tick (staged), and the Curve Optimizer
// core grid (staged, except back to 0 which is stock).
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
  readonly property var smu: st ? st.smu : null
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
  // The daemon keeps one all-core result per profile: it goes on one line
  // under the grid, not on every core.
  readonly property var tiles: Model.coreTiles(st, tune, null, stagedChanges)
  readonly property var testLine: Model.cpuTestSummary(profile ? profile.cpu_test : null)
  readonly property bool hasDense: !!(knobs && knobs.has_dense)
  readonly property var tdcRow: Model.limitRow(smu, "tdc")
  readonly property var edcRow: Model.limitRow(smu, "edc")
  readonly property var edcView: Model.limitView(st, "edc", "smu.edc_a", tune, stagedChanges)
  readonly property var tdcView: Model.limitView(st, "tdc", "smu.tdc_a", tune, stagedChanges)
  readonly property var readoutWords: ({
    held: strings.t("cpu.limit.held"), heldUnknown: strings.t("cpu.limit.held_unknown"),
    auto: strings.t("cpu.limit.auto"), spec: strings.t("cpu.limit.spec"), stock: strings.t("cpu.limit.stock")
  })
  // A built-in profile forks into "custom" on the first edit: say so up front.
  readonly property string editNote: Model.editNote(st)

  property int selectedCore: -1
  readonly property var selectedTile: {
    for (var i = 0; i < tiles.length; i++) if (tiles[i].core === selectedCore) return tiles[i]
    return null
  }

  // Every control goes through root.edit: safe values live, risky staged.
  function edit(key, value) { root.edit(key, value) }

  readonly property var limitRows: [
    { stem: "fast", key: "smu.fast_w", label: strings.t("cpu.ppt_fast"), unit: " W" },
    { stem: "slow", key: "smu.slow_w", label: strings.t("cpu.ppt_slow"), unit: " W" },
    { stem: "tctl", key: "smu.tctl_c", label: strings.t("cpu.tctl"), unit: " °C" },
    { stem: "tdc", key: "smu.tdc_a", label: strings.t("cpu.tdc_edc"), unit: " A", pair: true }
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
  readonly property var focusables: [modeSeg, eppSeg, boostToggle, smtToggle, cstateSeg]
    .concat(limitItems)
    .concat([coAllStepper, coreBox, coreStepper])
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

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.cpu")
    caption: page.st ? page.head.caption + (page.editNote !== "" ? " · " + page.editNote : "") : page.strings.t("overview.offline")
    value: page.head.value
    valueLabel: page.head.valueLabel
    valueUrgent: page.head.urgent
  }

  // ---- offline ----
  Caption {
    visible: !page.alive
    text: Model.offlineHint(page.root.socketPath)
    font.pixelSize: Style.font.bodySmall
  }

  // ---- live knobs ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("cpu.state")
    hint: page.strings.t("cpu.state.hint")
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
      options: page.knobs && page.knobs.pstate_modes ? page.knobs.pstate_modes : []
      value: page.knobs ? String(page.knobs.pstate_mode || "") : ""
      enabled: page.knobs !== null
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.edit("cpu.pstate_mode", v) }
    }
  }

  Row {
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)
    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.epp") }
    Segmented {
      id: eppSeg
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === eppSeg
      options: Model.EPP_OPTIONS
      value: page.knobs ? String(page.knobs.epp || "") : ""
      enabled: page.knobs !== null
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.edit("cpu.epp", v) }
    }
  }

  Row {
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)
    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("cpu.cores") }
    Row {
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(14)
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
      }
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

  // The SMU answers but the PM table does not read: the section hint already
  // says "no live readout", so this line carries only the consequence. A
  // note, not an alarm.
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
    onItemAdded: page.limitItems = Focus.items(limitRepeater)
    onItemRemoved: function(index, item) { page.limitItems = page.limitItems.filter(function(x) { return x !== item }) }

    LimitSlider {
      id: limit
      required property var modelData
      hasCursor: page.focused === limit
      readonly property var view: Model.limitView(page.st, modelData.stem, modelData.key, page.tune, page.stagedChanges)
      readonly property bool isStaged: view.staged || (modelData.pair === true && page.edcView.staged)

      width: parent.width
      labelWidth: page.root.labelWidth
      // "auto" over a dim "88 W spec" line; room for "60 / 90 A held".
      readoutWidth: Style.space(92)
      readonly property string fullReadout: Model.limitReadout(view, modelData.unit, modelData.pair ? page.edcView.value : null, page.readoutWords)
      readonly property int splitAt: view.value === null && !view.held ? fullReadout.indexOf(" · ") : -1
      label: modelData.label
      value: view.value
      stock: view.stock
      use: view.use
      from: view.min
      to: view.max
      unit: modelData.unit
      showRange: true
      readout: splitAt >= 0 ? fullReadout.substring(0, splitAt) : fullReadout
      note: splitAt >= 0 ? fullReadout.substring(splitAt + 3) : ""
      // Held until reboot: the readout and fill go urgent, with the reason
      // on the line under it (the slot a staged value uses).
      staged: isStaged || view.held
      stagedText: view.held && !isStaged ? page.strings.t("cpu.limit.until_reboot") : page.strings.t("cpu.limit.staged")
      accent: view.held && !isStaged ? page.urgent : page.accent
      stockColor: page.root.stockColor
      useColor: page.root.powerColor
      disabledReason: page.smuReason
      foreground: page.fg; fontFamily: page.fontFamily
      onMoved: function(v) {
        var n = Math.round(v)
        page.edit(modelData.key, n)
        if (modelData.pair) page.edit("smu.edc_a", Model.edcFor(n, page.tdcRow.stock, page.edcRow.stock))
      }
    }
  }

  // The TDC row moves EDC too. Without a stock table the ratio is a guess:
  // say so, under the row, only while a TDC value is set.
  Caption {
    visible: page.alive && Model.edcAssumed(page.tdcView, page.tdcRow.stock, page.edcRow.stock)
    leftPadding: page.root.labelWidth + Style.space(8)
    text: page.strings.t("cpu.limits.edc_assumed")
  }

  // ---- Curve Optimizer ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("cpu.co")
    hint: page.smuOk ? page.strings.t("cpu.co.hint") : page.strings.t("cpu.limits.unavailable")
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
      value: Model.coAll(page.tune, page.stagedChanges)
      from: -50
      to: 30
      clearText: page.strings.t("cpu.stock")
      highlight: Model.stagedHas(page.stagedChanges, "smu.co_all")
      enabled: page.smuOk
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.edit("smu.co_all", v) }
      onCleared: page.edit("smu.co_all", null)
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
      enabled: page.smuOk
      okColor: page.root.okColor
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      onTapped: function(core) { page.selectedCore = page.selectedCore === core ? -1 : core }
    }
  }

  // What a tile shows, once, under the grid. The test result (one all-core
  // run per profile) shares the line. The daemon drops a result when the
  // profile's tune changes, so a shown result is current; only staged
  // edits can run ahead of it.
  Caption {
    id: gridLine
    visible: page.alive && page.tiles.length > 0
    readonly property string test: page.testLine.state === ""
      ? ""
      : page.strings.t(page.testLine.state === "pass" ? "cpu.test.pass" : "cpu.test.fail")
          .arg(page.testLine.duration).replace(/ · $/, "")
        + (Model.stagedSmu(page.stagedChanges) ? " · " + page.strings.t("cpu.test.staged") : "")
    text: [page.strings.t("cpu.co.legend"), gridLine.test].filter(function(s) { return s !== "" }).join(" · ")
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
      clearText: page.strings.t("cpu.stock")
      highlight: !!(page.selectedTile && (page.selectedTile.override || page.selectedTile.staged))
      enabled: page.smuOk
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.edit("smu.co_cores." + page.selectedCore, v) }
      onCleared: page.edit("smu.co_cores." + page.selectedCore, null)
    }
    // Only a per-core run says anything about one core.
    Text {
      visible: text !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.selectedTile && page.selectedTile.test !== null
        ? page.strings.t(page.selectedTile.test === "pass" ? "core.pass" : "core.fail")
        : ""
      color: page.selectedTile && page.selectedTile.test === "fail" ? page.urgent : page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

}
