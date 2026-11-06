import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model
import "../lib/auto.js" as Auto
import "../lib/focus.js" as Focus
import "../components"

// Auto page: the auto-switch toggle, the rules list (first match wins) with
// a per-rule profile pick and an "add from running programs" picker, the
// "Otherwise use" base profile, apply-at-boot, the watchdog (trip points,
// errors, fallback) and the Keep/Revert window. Everything here is a plain
// daemon request that takes effect at once; nothing is staged. Every row
// is one line, so its label sits level with its control.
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
  readonly property real controlX: root.labelWidth + Style.space(8)

  readonly property bool autoOn: !!(st && st.auto_switch)
  readonly property var wd: st && st.watchdog ? st.watchdog : null
  readonly property bool wdOn: !!(wd && wd.enabled)
  readonly property int cpuThrottleC: Auto.cpuThrottleC(st)
  readonly property int wdCpuC: Auto.watchdogShown(wdEdits, wd, "cpu_max_c")
  // A CPU trip point above the throttle point can never fire: the CPU
  // holds its own temperature there. A broken safety state, drawn urgent.
  readonly property bool cpuTripAbove: Auto.cpuTripAbove(wdCpuC, cpuThrottleC)
  // Repeater models. Every status tick is a new object, so these are
  // replaced only when their content changes (Auto.listChanged); otherwise
  // the Repeaters would rebuild their delegates every second.
  property var rules: []
  property var profiles: []
  // The "Otherwise use" and "Fall back to" chips (the same Chip as the
  // Overview); the fallback row leaves out profiles with overclock settings.
  property var chips: []
  property var fallbackChips: []
  property var matchers: []
  readonly property string base: st ? String(st.base || "") : ""
  readonly property string fallback: wd ? String(wd.fallback || "") : ""
  // The rule whose profile picker is open (−1: none). Page state, not
  // delegate state, so it survives a rebuilt delegate.
  property int pickingIndex: -1
  readonly property string caption: {
    if (!st) return strings.t("overview.offline")
    if (st.auto_switch && st.auto_profile) return strings.t("auto.caption.on").arg(Model.plain(Model.profileLabel(st.auto_profile)))
    return strings.t(st.auto_switch ? "auto.caption.idle" : "auto.caption.off").arg(Model.plain(Model.profileLabel(st.base)))
  }

  // ---- add-rule picker ----
  property bool adding: false
  property string addProfile: ""
  property var procs: null
  property bool procsLoading: false
  property bool procsFailed: false
  onProcsChanged: refreshMatchers()

  // ---- watchdog steppers: edits overlay the status until it catches up ----
  property var wdEdits: ({})

  onStChanged: {
    wdEdits = Auto.watchdogSettled(wdEdits, wd)
    var nextRules = Auto.ruleRows(st)
    if (Auto.listChanged(rules, nextRules)) {
      rules = nextRules
      pickingIndex = -1
    }
    var nextProfiles = Auto.profileOptions(st, Model.profileLabel, Model.profileIcon)
    if (Auto.listChanged(profiles, nextProfiles)) profiles = nextProfiles
    var nextChips = Auto.chipRows(st, Model.profileLabel, Model.profileIcon)
    if (Auto.listChanged(chips, nextChips)) chips = nextChips
    var nextFallbacks = Auto.fallbackChipRows(st, Model.profileLabel, Model.profileIcon)
    if (Auto.listChanged(fallbackChips, nextFallbacks)) fallbackChips = nextFallbacks
    refreshMatchers()
  }
  Component.onCompleted: stChanged()

  function refreshMatchers() {
    var next = Auto.matcherOptions(procs, st ? st.rules : null)
    if (Auto.listChanged(matchers, next)) matchers = next
  }

  function togglePick(index) {
    pickingIndex = pickingIndex === index ? -1 : index
  }

  // Scripting hook (and how the live check drives the pickers):
  //   omarchy-shell qqq.oc.auto pick 0      open rule 0's profile picker
  //   omarchy-shell qqq.oc.auto add         open the add-rule picker
  IpcHandler {
    target: "qqq.oc.auto"
    function pick(index: int): void { page.pickingIndex = index }
    function add(): void { page.openAdd() }
  }

  function request(cmd, args, cb) {
    root.client.request(cmd, args, function(ok, r) {
      root.requestDone(ok, r)
      if (cb) cb(ok, r)
    })
  }

  function openAdd() {
    adding = true
    addProfile = root.active !== "" ? root.active : "performance"
    procs = null
    procsFailed = false
    procsLoading = true
    root.client.request("processes", null, function(ok, r) {
      page.procsLoading = false
      page.procsFailed = !ok
      page.procs = ok ? r : null
    })
  }

  function addRule(matcher) {
    request("rule-add", { matcher: String(matcher), profile: addProfile }, function(ok) { if (ok) page.adding = false })
  }

  function stepWatchdog(key, v) {
    var e = wdEdits
    e[key] = Auto.watchdogClamp(key, v)
    wdEdits = e
    wdTimer.restart()
  }

  Timer {
    id: wdTimer
    interval: 250
    onTriggered: {
      var args = {}
      var any = false
      for (var k in page.wdEdits) { args[k] = page.wdEdits[k]; any = true }
      if (!any) return
      page.request("watchdog", args, function(ok) { if (!ok) page.wdEdits = {} })
    }
  }

  spacing: Style.space(8)

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // The rules, the add-rule program pills and the two chip rows are one
  // stop each (←/→ move inside them). A control that hides itself when
  // activated (Add a rule, Cancel) hands the cursor to the next one.
  property int cursor: -1
  readonly property var focusables: [
    autoToggle, ruleRepeater, addButton, addProfileSeg, pickFlow, cancelButton, otherwiseChips,
    bootToggle, watchdogToggle, cpuTripStepper, gpuTripStepper, secondsStepper, setTripButton, errorsToggle,
    fallbackChipFlow, confirmSeg
  ]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() {
    Focus.activate(focused)
    if (cursor >= 0 && Focus.current(focusables, cursor) === null) cursor = Focus.next(focusables, cursor, 1)
  }

  // A settings row: the label at the left edge, the control at
  // root.labelWidth like every other row in the panel.
  component SettingRow: Row {
    property alias label: lbl.text
    width: parent.width
    spacing: Style.space(8)
    RowLabel { id: lbl; root: page.root; anchors.verticalCenter: parent.verticalCenter }
  }

  // A settings row whose control can outgrow the control column (a profile
  // strip with seven names and their glyphs): then the control drops under
  // the label and takes the row's full width instead of running past the
  // edge. Otherwise it is a SettingRow.
  component WrapRow: Item {
    id: wrap
    property alias label: wrapLabel.text
    default property alias content: slot.data
    readonly property real slotWidth: slot.childrenRect.width
    readonly property real slotHeight: slot.childrenRect.height
    readonly property bool wraps: slotWidth > width - page.controlX
    width: parent.width
    implicitHeight: wraps ? wrapLabel.implicitHeight + Style.space(6) + slotHeight : Math.max(wrapLabel.implicitHeight, slotHeight)
    RowLabel {
      id: wrapLabel
      root: page.root
      y: wrap.wraps ? 0 : Math.round((wrap.implicitHeight - implicitHeight) / 2)
    }
    Item {
      id: slot
      x: wrap.wraps ? 0 : page.controlX
      y: wrap.wraps ? wrap.implicitHeight - wrap.slotHeight : Math.round((wrap.implicitHeight - wrap.slotHeight) / 2)
      width: wrap.width - x
      height: wrap.slotHeight
    }
  }

  // A dim caption beside a control, vertically centred in its row.
  component Hint: Text {
    anchors.verticalCenter: parent.verticalCenter
    elide: Text.ElideRight
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

  // A dim note under a row, starting at the control column (a plain child
  // of the page Column: no vertical anchors).
  component Note: Text {
    x: page.controlX
    width: parent.width - x
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

  // A row of profile chips in the control column, the Overview's Chip and
  // Flow: a built-in filled with its glyph, a user profile outlined, the
  // chosen one in accent. It wraps inside the column when the names do
  // not fit one line. One keyboard stop: the cursor lands on the chosen
  // chip, ←/→ walk the chips, Enter picks the focused one.
  component ProfileChips: Flow {
    id: chipRow
    property var model: []
    property string chosen: ""
    property bool hasCursor: false
    signal picked(string name)
    width: parent.width - page.root.labelWidth - parent.spacing
    spacing: Style.space(5)
    opacity: enabled ? 1 : 0.45

    property int keyIndex: 0
    readonly property int keyCount: chipRepeater.count
    readonly property bool keyEnabled: keyCount > 0
    readonly property int keyAt: Focus.clamp(keyIndex, keyCount)
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, keyCount, dx) }
    function keyActivate() { Focus.activate(chipRepeater.itemAt(keyAt)) }
    function keyEnter() {
      for (var i = 0; i < model.length; i++) if (model[i].name === chosen) keyIndex = i
    }

    Repeater {
      id: chipRepeater
      model: chipRow.model
      Chip {
        required property var modelData
        required property int index
        hasCursor: chipRow.hasCursor && chipRow.keyAt === index
        icon: modelData.icon
        text: modelData.label
        on: modelData.name === chipRow.chosen
        warn: modelData.warn
        user: !modelData.builtin
        foreground: page.fg
        accent: page.accent
        urgent: page.urgent
        fontFamily: page.fontFamily
        tooltipText: modelData.warn ? page.strings.t("profiles.unconfirmed") : ""
        onClicked: if (!on) chipRow.picked(modelData.name)
      }
    }
  }

  // A pill in the add-rule picker.
  component Pick: Rectangle {
    id: pick
    property string label: ""
    property bool hasCursor: false
    signal clicked()
    implicitWidth: pickText.implicitWidth + Style.space(18)
    implicitHeight: pickText.implicitHeight + Style.space(8)
    radius: height / 2
    color: pickArea.containsMouse ? Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.14) : Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.06)
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    CursorRing { visible: pick.hasCursor; baseRadius: pick.radius; foreground: page.fg; accent: page.accent }
    Text {
      id: pickText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: pick.label
      color: page.fg
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
    MouseArea {
      id: pickArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: pick.clicked()
    }
  }

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.auto")
    caption: page.caption

    Toggle {
      id: autoToggle
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === autoToggle
      label: page.strings.t("auto.toggle")
      checked: page.autoOn
      enabled: page.alive
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onToggled: function(on) { page.request("auto", { enabled: on }) }
    }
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

  // ---- rules ----
  // With Auto off and rules on the list, the hint says they are not
  // running, in urgent: the rules exist but nothing applies them.
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("auto.rules")
    hint: page.strings.t(Auto.rulesHint(page.st) === "off" ? "auto.rules.hint.off" : "auto.rules.hint")
    hintColor: Auto.rulesHint(page.st) === "off" ? page.urgent : page.dim
  }

  Text {
    visible: page.alive && page.rules.length === 0
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.strings.t("auto.rules.none")
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

  Repeater {
    id: ruleRepeater
    model: page.alive ? page.rules : []

    // One keyboard stop: ←/→ walk the rules, Enter opens the focused rule's
    // profile picker; while it is open ←/→ change that rule's profile.
    property int keyIndex: 0
    readonly property int keyAt: Focus.clamp(keyIndex, count)
    readonly property bool keyEnabled: count > 0
    function keyStep(dx) {
      var r = page.rules[keyAt]
      if (r && page.pickingIndex === r.index) {
        var p = Focus.optionStep(Focus.optionValues(page.profiles), r.profile, dx)
        if (p !== null) page.request("rule-set", { index: r.index, profile: p })
        return
      }
      keyIndex = Focus.moveIndex(keyIndex, count, dx)
    }
    function keyActivate() {
      var r = page.rules[keyAt]
      if (r) page.togglePick(r.index)
    }

    RuleRow {
      required property var modelData
      required property int index
      width: parent.width
      hasCursor: page.focused === ruleRepeater && ruleRepeater.keyAt === index
      label: modelData.label
      profile: modelData.profile
      profileLabel: Auto.optionLabel(page.profiles, modelData.profile)
      profiles: page.profiles
      removeTooltip: page.strings.t("auto.rule.remove")
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      picking: page.pickingIndex === modelData.index
      onToggled: page.togglePick(modelData.index)
      onPicked: function(p) { page.pickingIndex = -1; page.request("rule-set", { index: modelData.index, profile: p }) }
      onRemoved: page.request("rule-del", { index: modelData.index })
    }
  }

  // "Add a rule" (a bordered button with its hint), or the picker in its
  // place.
  Row {
    visible: page.alive && !page.adding
    width: parent.width
    spacing: Style.space(8)

    Button {
      id: addButton
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === addButton
      text: page.strings.t("auto.add")
      fontSize: Style.font.bodySmall
      foreground: page.fg
      accent: page.accent
      fontFamily: page.fontFamily
      bordered: true
      onClicked: page.openAdd()
    }
    Hint { text: page.strings.t("auto.add.hint") }
  }

  Rectangle {
    visible: page.alive && page.adding
    width: parent.width
    implicitHeight: addBody.implicitHeight + Style.space(16)
    radius: Style.cornerRadius
    color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.06)
    border.width: 1
    border.color: Qt.rgba(page.accent.r, page.accent.g, page.accent.b, 0.5)

    Column {
      id: addBody
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.margins: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)

      WrapRow {
        label: page.strings.t("auto.add.profile")
        Segmented {
          id: addProfileSeg
          hasCursor: page.focused === addProfileSeg
          options: page.profiles
          value: page.addProfile
          foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
          onChanged: function(v) { page.addProfile = v }
        }
      }

      SettingRow {
        label: page.strings.t("auto.add.when")
        Flow {
          id: pickFlow
          width: parent.width - page.root.labelWidth - parent.spacing
          spacing: Style.space(6)

          // One keyboard stop: ←/→ walk the programs, Enter adds the rule.
          property int keyIndex: 0
          readonly property int keyAt: Focus.clamp(keyIndex, pickRepeater.count)
          readonly property bool keyEnabled: pickRepeater.count > 0
          function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, pickRepeater.count, dx) }
          function keyActivate() { Focus.activate(pickRepeater.itemAt(keyAt)) }

          Repeater {
            id: pickRepeater
            model: page.matchers
            Pick {
              required property var modelData
              required property int index
              hasCursor: page.focused === pickFlow && pickFlow.keyAt === index
              label: modelData.label
              onClicked: page.addRule(modelData.matcher)
            }
          }
        }
      }

      Text {
        visible: page.procsLoading || page.procsFailed
        width: parent.width
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: page.strings.t(page.procsLoading ? "auto.add.loading" : "auto.add.noprocs")
        color: page.dim
        font.family: page.fontFamily
        font.pixelSize: Style.font.caption
      }

      Button {
        id: cancelButton
        hasCursor: page.focused === cancelButton
        text: page.strings.t("auto.add.cancel")
        fontSize: Style.font.caption
        foreground: page.fg
        fontFamily: page.fontFamily
        bordered: true
        onClicked: page.adding = false
      }
    }
  }

  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.otherwise")
    ProfileChips {
      id: otherwiseChips
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === otherwiseChips
      model: page.chips
      chosen: page.base
      onPicked: function(name) { page.root.applyProfile(name) }
    }
  }

  // ---- safety ----
  // Every control here is a plain daemon request that takes effect at
  // once (boot, watchdog, confirm-seconds), hence "live".
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("auto.safety")
    hint: page.strings.t("auto.safety.hint")
  }

  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.boot")
    Toggle {
      id: bootToggle
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === bootToggle
      checked: !!(page.st && page.st.boot_apply)
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onToggled: function(on) { page.request("boot", { enabled: on }) }
    }
    Hint { text: page.strings.t("auto.boot.hint") }
  }

  // What "kept" is (and is not), under the row it qualifies.
  Note {
    visible: page.alive
    text: page.strings.t("auto.boot.note")
  }

  // The watchdog, written as the sentence it is: "Watchdog [on] · trips at
  // CPU 95 °C GPU 100 °C for 5 s · on errors [on] · fall back to Stock".
  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.watchdog")
    Toggle {
      id: watchdogToggle
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === watchdogToggle
      checked: page.wdOn
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onToggled: function(on) { page.request("watchdog", { enabled: on }) }
    }
  }

  // One line: three compact steppers fit the control column, so the label
  // sits on the same line as every value.
  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.watchdog.trips")
    // Widths add up to ~340 px at scale 1 (label, 18 px buttons, the
    // value column), inside the ~360 px control column.
    Row {
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)
      // Capped at the throttle point: above it the CPU holds its own
      // temperature and the trip can never fire. A stored value above the
      // cap still shows, in urgent (the stepper's highlight colour is its
      // accent, so the accent is the urgent colour while it is broken), and
      // the line under the row says why and offers the fix.
      Stepper {
        id: cpuTripStepper
        hasCursor: page.focused === cpuTripStepper
        compact: true
        valueWidth: Style.space(38)
        label: page.strings.t("auto.watchdog.cpu")
        value: page.wdCpuC
        valueText: Auto.fmtTempC(value)
        from: Auto.WATCHDOG_BOUNDS.cpu_max_c[0]
        to: Auto.cpuTripMax(page.st)
        enabled: page.wdOn
        highlight: page.cpuTripAbove
        foreground: page.fg; accent: page.cpuTripAbove ? page.urgent : page.accent; fontFamily: page.fontFamily
        onChanged: function(v) { page.stepWatchdog("cpu_max_c", v) }
      }
      Stepper {
        id: gpuTripStepper
        hasCursor: page.focused === gpuTripStepper
        compact: true
        label: page.strings.t("auto.watchdog.gpu")
        value: Auto.watchdogShown(page.wdEdits, page.wd, "gpu_max_c")
        valueText: Auto.fmtTempC(value)
        from: Auto.WATCHDOG_BOUNDS.gpu_max_c[0]
        to: Auto.WATCHDOG_BOUNDS.gpu_max_c[1]
        enabled: page.wdOn
        foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
        onChanged: function(v) { page.stepWatchdog("gpu_max_c", v) }
      }
      Stepper {
        id: secondsStepper
        hasCursor: page.focused === secondsStepper
        compact: true
        valueWidth: Style.space(36)
        label: page.strings.t("auto.watchdog.for")
        value: Auto.watchdogShown(page.wdEdits, page.wd, "seconds")
        valueText: value + " s"
        from: Auto.WATCHDOG_BOUNDS.seconds[0]
        to: Auto.WATCHDOG_BOUNDS.seconds[1]
        enabled: page.wdOn
        foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
        onChanged: function(v) { page.stepWatchdog("seconds", v) }
      }
    }
  }

  // A stored CPU trip point above the throttle point (the daemon's default
  // is 98 °C; the 8500G throttles at 95 °C): it can never fire. One urgent
  // line says so, with the one-click fix beside it; the dim line under it
  // says what the fix means.
  Row {
    visible: page.alive && page.cpuTripAbove
    x: page.controlX
    width: parent.width - x
    spacing: Style.space(8)
    opacity: page.wdOn ? 1 : 0.45

    Text {
      anchors.verticalCenter: parent.verticalCenter
      width: Math.min(implicitWidth, parent.width - setTripButton.width - parent.spacing)
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: page.strings.t("auto.watchdog.cpu.cant").arg(page.cpuThrottleC)
      color: page.urgent
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
    Button {
      id: setTripButton
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === setTripButton
      text: page.strings.t("auto.watchdog.cpu.set").arg(page.cpuThrottleC)
      fontSize: Style.font.caption
      foreground: page.fg
      accent: page.accent
      fontFamily: page.fontFamily
      bordered: true
      enabled: page.wdOn
      onClicked: page.stepWatchdog("cpu_max_c", page.cpuThrottleC)
    }
  }

  Note {
    visible: page.alive && page.cpuTripAbove
    text: page.strings.t("auto.watchdog.cpu.at").arg(page.cpuThrottleC)
    opacity: page.wdOn ? 1 : 0.45
  }

  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.watchdog.errors")
    Toggle {
      id: errorsToggle
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === errorsToggle
      checked: !!(page.wd && page.wd.on_errors)
      enabled: page.wdOn
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onToggled: function(on) { page.request("watchdog", { on_errors: on }) }
    }
    // What the daemon counts as an error (daemon.rs watchdog): a machine
    // check or a GPU hang/reset, and only while a risky profile is active.
    Hint { text: page.strings.t("auto.watchdog.errors.hint") }
  }

  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.watchdog.fallback")
    ProfileChips {
      id: fallbackChipFlow
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === fallbackChipFlow
      model: page.fallbackChips
      chosen: page.fallback
      enabled: page.wdOn
      onPicked: function(name) { page.request("watchdog", { fallback: name }) }
    }
  }

  // What a fallback cannot undo on this machine: with no PM table the
  // stock power limits were never read, so the daemon has nothing to put
  // back (smu.rs needs_reboot). Curve Optimizer goes to 0 and the GPU's
  // sysfs values to their originals regardless.
  Note {
    visible: page.alive && Auto.limitsStickOnFallback(page.st)
    text: page.strings.t("auto.watchdog.fallback.hint")
    opacity: page.wdOn ? 1 : 0.45
  }

  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.confirm")
    Segmented {
      id: confirmSeg
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === confirmSeg
      options: Auto.CONFIRM_OPTIONS
      value: Auto.confirmValue(page.st)
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) {
        var s = Auto.confirmSeconds(v)
        if (s !== null) page.request("confirm-seconds", { seconds: s })
      }
    }
    Hint { text: page.strings.t("auto.confirm.hint") }
  }
}
