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
// "Default profile" base, apply-at-boot, the watchdog (trip points, errors,
// fallback) and the Keep/Revert window. Everything here is a plain daemon
// request that takes effect at once; nothing is staged. Every row is one
// line, so its label sits level with its control. Explanations live in
// each section's one "?" (after its heading), never on screen or beside a
// row.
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
  // holds its own temperature there. Config advice (one dim line with the
  // fix), not a fault. At or under the limit there is nothing to say.
  readonly property bool cpuTripAbove: Auto.cpuTripAbove(wdCpuC, cpuThrottleC)
  // The watchdog's last intervention ({state: "" | "never" | "trip"}) and
  // the kernel's error counts ({mce, gpu} or null): newer daemons only.
  readonly property var lastTrip: Auto.lastTrip(wd, st ? st.time : null, Model.profileLabel)
  readonly property var health: Auto.healthCounts(st)
  // Repeater models. Every status tick is a new object, so these are
  // replaced only when their content changes (Auto.listChanged); otherwise
  // the Repeaters would rebuild their delegates every second.
  property var rules: []
  // A never-kept risky profile carries `warn`: the pick-one strips draw it
  // with the Overview chips' urgent ring (Segmented `warnMarks`), the rule
  // pills draw their own.
  property var profiles: []
  readonly property bool anyNeverKept: profiles.some(function(o) { return o.warn === true })
  // The fallback picker leaves out profiles with overclock settings.
  property var fallbackProfiles: []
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
    var nextFallbacks = Auto.fallbackOptions(st, Model.profileLabel, Model.profileIcon)
    if (Auto.listChanged(fallbackProfiles, nextFallbacks)) fallbackProfiles = nextFallbacks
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

  // Esc closes an open profile picker (a rule's, or the fallback's), then
  // the add-rule card, before it closes the panel (Panel.qml).
  function cancel() {
    if (pickingIndex >= 0) { pickingIndex = -1; return true }
    if (fallbackPick.picking) { fallbackPick.picking = false; return true }
    if (adding) { closeAdd(); return true }
    return false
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
    filterField.text = ""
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
    // The filter takes the keyboard at once: the page cursor goes to it
    // (onFocusedChanged gives it the active focus).
    cursor = focusables.indexOf(filterField)
  }

  // The keyboard goes back to the panel before the card hides (a hidden
  // field would take the active focus with it and leave no key handler).
  function closeAdd() {
    releaseFilter()
    adding = false
  }

  property bool ruleBusy: false
  function addRule(matcher) {
    if (ruleBusy) return
    ruleBusy = true
    request("rule-add", { matcher: String(matcher), profile: addProfile }, function(ok) {
      page.ruleBusy = false
      if (ok) page.closeAdd()
    })
  }

  // ---- the picker's filter field ----
  // While the field has the keyboard, root.textEditing stands the panel's
  // key catcher aside (h/j/k/l, x, Space and the arrows are text or caret
  // keys here, not cursor keys), and the field itself sends Tab/Shift+Tab
  // on round the panel's ring, Enter to addSingle() and Esc to cancel().
  // The field holds the active focus only while the page cursor is on it;
  // letting go hands the keyboard back to the key catcher.
  property string filterText: ""
  readonly property var pickView: Auto.filterMatchers(matchers, filterText, Auto.PICK_LIMIT)
  function focusFilter() { filterField.forceActiveFocus() }
  function releaseFilter() {
    if (filterField.activeFocus) root.restoreKeys()
    root.textEditing = false
  }
  // Enter in the field adds the one program left, if one is.
  function addSingle() {
    if (pickView.single !== null) addRule(pickView.single.matcher)
  }
  // Tab out of the field: let go of the keyboard first, then move on
  // round the panel's ring (the bars, then the page's controls).
  function tabFromFilter(direction) {
    releaseFilter()
    root.tabKey(direction)
  }
  onFocusedChanged: {
    if (focused === filterField) { if (!filterField.activeFocus) focusFilter() }
    else releaseFilter()
  }
  Component.onDestruction: releaseFilter()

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
  // The rules and the add-rule program pills are one stop each (←/→ move
  // inside them). A control that hides itself when activated (Add a rule,
  // Cancel) hands the cursor to the next one.
  property int cursor: -1
  readonly property var focusables: [
    autoToggle, ruleRepeater, addButton, filterField, addProfileSeg, pickFlow, cancelButton, otherwiseSeg,
    bootToggle, watchdogToggle, cpuTripStepper, gpuTripStepper, secondsStepper, setTripButton, errorsToggle,
    fallbackPick, confirmSeg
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
  // edge. Otherwise it is a SettingRow. A `hint` sits after the control,
  // or on the label's line in the control column once the row wraps.
  component WrapRow: Item {
    id: wrap
    property alias label: wrapLabel.text
    property alias hint: wrapHint.text
    default property alias content: slot.data
    readonly property real slotWidth: slot.childrenRect.width
    readonly property real slotHeight: slot.childrenRect.height
    readonly property real hintSpace: wrapHint.text !== "" ? wrapHint.implicitWidth + Style.space(8) : 0
    // Always label-above-control (the Default profile strip, so it sits
    // at the same x whether or not it would fit inline).
    property bool forceWrap: false
    readonly property bool wraps: forceWrap || slotWidth + hintSpace > width - page.controlX
    width: parent.width
    implicitHeight: wraps ? wrapLabel.implicitHeight + Style.space(6) + slotHeight : Math.max(wrapLabel.implicitHeight, slotHeight)
    RowLabel {
      id: wrapLabel
      root: page.root
      // On its own line the label has the row's width, not the column's.
      width: wrap.wraps ? wrap.width : page.root.labelWidth
      y: wrap.wraps ? 0 : Math.round((wrap.implicitHeight - implicitHeight) / 2)
    }
    Text {
      id: wrapHint
      visible: text !== ""
      x: wrap.wraps ? page.controlX : page.controlX + wrap.slotWidth + Style.space(8)
      y: wrap.wraps ? wrapLabel.y + Math.round((wrapLabel.implicitHeight - implicitHeight) / 2)
        : Math.round((wrap.implicitHeight - implicitHeight) / 2)
      textFormat: Text.PlainText
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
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

  // A pill in the add-rule picker.
  component Pick: Rectangle {
    id: pick
    property string label: ""
    property bool hasCursor: false
    signal clicked()
    implicitWidth: pickText.implicitWidth + Style.space(18)
    implicitHeight: pickText.implicitHeight + Style.space(8)
    radius: height / 2
    color: pickArea.containsMouse ? page.root.hoverFill : page.root.restFill
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    scale: pickArea.pressed ? page.root.pressScale : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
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


  // ---- rules ----
  // The one hint: "instant" (a rule takes effect as soon as it is added),
  // or "not running" while Auto is off with rules on the list (the rules
  // exist but nothing applies them; a state, so dim, not urgent).
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("auto.rules")
    hint: page.strings.t(Auto.rulesHint(page.st) === "off" ? "auto.rules.hint.off" : "auto.instant")
    info: page.strings.t("auto.rules.info")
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
      // A never-kept risky profile: the daemon skips the rule until the
      // profile is kept once (daemon.rs apply, Origin::Rule).
      warn: Auto.optionWarn(page.profiles, modelData.profile)
      warnTooltip: page.strings.t("auto.rule.neverkept")
      removeTooltip: page.strings.t("auto.rule.remove")
      foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
      picking: page.pickingIndex === modelData.index
      onToggled: page.togglePick(modelData.index)
      onPicked: function(p) { page.pickingIndex = -1; page.request("rule-set", { index: modelData.index, profile: p }) }
      onRemoved: page.request("rule-del", { index: modelData.index })
    }
  }

  // "Add a rule" (a bordered button), or the picker in its place.
  ActionButton {
    id: addButton
    visible: page.alive && !page.adding
    primary: false
    hasCursor: page.focused === addButton
    text: page.strings.t("auto.add")
    foreground: page.fg
    accent: page.accent
    fontFamily: page.fontFamily
    onClicked: page.openAdd()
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

      // Type to narrow the programs below; Enter adds the one left.
      SettingRow {
        label: page.strings.t("auto.add.filter")
        TextField {
          id: filterField
          width: parent.width - page.root.labelWidth - parent.spacing
          anchors.verticalCenter: parent.verticalCenter
          // Tab belongs to the panel's cursor, not Qt's focus chain.
          activeFocusOnTab: false
          hasCursor: page.focused === filterField && !filterField.activeFocus
          placeholderText: page.strings.t("auto.add.filter.placeholder")
          foreground: page.fg
          accent: page.accent
          font.family: page.fontFamily
          font.pixelSize: Style.font.bodySmall
          verticalPadding: Style.space(3)
          onTextChanged: page.filterText = text
          // A click into the field puts the page cursor on it. Holding the
          // keyboard, it stands the panel's key catcher aside.
          onActiveFocusChanged: {
            page.root.textEditing = filterField.activeFocus
            if (filterField.activeFocus && page.focused !== filterField) page.cursor = page.focusables.indexOf(filterField)
          }
          // The keys the catcher would have taken: Tab/Shift+Tab move on
          // (and let go of the field), Enter adds the one program left, Esc
          // closes the card. Up/Down do nothing here.
          Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
              page.tabFromFilter(event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier) ? -1 : 1)
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
              page.addSingle()
            } else if (event.key === Qt.Key_Escape) {
              if (!page.cancel()) page.root.escapeKey()
            } else if (event.key !== Qt.Key_Up && event.key !== Qt.Key_Down) {
              return
            }
            event.accepted = true
          }
          // Enter with the page cursor on the field but the keyboard back
          // with the panel (after a click elsewhere): the same as in it.
          function keyActivate() { page.addSingle() }
        }
      }

      WrapRow {
        label: page.strings.t("auto.add.profile")
        hint: page.anyNeverKept ? page.strings.t("auto.add.neverkept") : ""
        Segmented {
          id: addProfileSeg
          hasCursor: page.focused === addProfileSeg
          options: page.profiles
          // The never-kept ring is a mark, not a fault: dim, as on a Chip.
          warnMarks: true
          urgent: page.dim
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

          // The built-ins and the first Auto.PICK_LIMIT programs that
          // match the filter; the rest are counted after them.
          Repeater {
            id: pickRepeater
            model: page.pickView.shown
            Pick {
              required property var modelData
              required property int index
              hasCursor: page.focused === pickFlow && pickFlow.keyAt === index
              label: modelData.label
              onClicked: page.addRule(modelData.matcher)
            }
          }
          Text {
            visible: text !== ""
            // A pill's height, so the count sits level with the pills.
            height: implicitHeight + Style.space(8)
            verticalAlignment: Text.AlignVCenter
            textFormat: Text.PlainText
            text: page.pickView.more > 0 ? page.strings.t("auto.add.more").arg(page.pickView.more)
              : page.filterText.trim() !== "" && pickRepeater.count === 0 ? page.strings.t("auto.add.nomatch")
              : ""
            color: page.dim
            font.family: page.fontFamily
            font.pixelSize: Style.font.caption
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

      ActionButton {
        id: cancelButton
        primary: false
        hasCursor: page.focused === cancelButton
        text: page.strings.t("auto.add.cancel")
        foreground: page.fg
        accent: page.accent
        fontFamily: page.fontFamily
        onClicked: page.closeAdd()
      }
    }
  }

  // The base profile: a setting, so a pick-one strip (the Overview's chips
  // mean "apply"); picking one applies it at once, like everything here.
  WrapRow {
    visible: page.alive
    forceWrap: true
    label: page.strings.t("auto.otherwise")
    Segmented {
      id: otherwiseSeg
      hasCursor: page.focused === otherwiseSeg
      options: page.profiles
      warnMarks: true
      urgent: page.dim
      value: page.base
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.root.applyProfile(v) }
    }
  }

  // ---- safety ----
  // Every control here is a plain daemon request that takes effect at
  // once (boot, watchdog, confirm-seconds), hence "instant". The section's
  // one "?" explains its rows (what "kept" is, what an error is, where a
  // fallback lands and what it cannot undo, the Keep/Revert window).
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("auto.safety")
    hint: page.strings.t("auto.instant")
    info: Auto.safetyInfo(page.strings.t, page.st, page.cpuTripAbove, page.cpuThrottleC)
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
    // Its record, beside the switch (nothing from a daemon that does not
    // keep one): "Last trip: never" / "Last trip: 3 d ago · CPU 96 °C → Stock".
    Hint {
      visible: text !== ""
      text: page.lastTrip.state === "never" ? page.strings.t("auto.watchdog.last.never")
        : page.lastTrip.state === "trip" ? page.strings.t("auto.watchdog.last").arg(page.lastTrip.text)
        : ""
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
      // cap (an older daemon's 98 °C default) still shows, in the normal
      // colour: the dim line under the row says why and offers the fix.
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
        foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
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
        // The trip works, but xe reports no throttle point to check it
        // against: said on hover, so the block keeps one caption.
        tooltipText: page.strings.t("auto.watchdog.gpu.note")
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

  // A stored CPU trip point above the throttle point (a user's own value:
  // the daemon migrates its old 98 °C default away, and the stepper stops
  // at the limit): it can never fire. Config advice, not a fault, so one
  // quiet dim line with the one-click fix at its end; what the fix means
  // is in the section's "?" while the line shows (the GPU trip's note is
  // its stepper's tooltip). At or under the limit the line does not exist.
  Row {
    visible: page.alive && page.cpuTripAbove
    x: page.controlX
    width: parent.width - x
    spacing: Style.space(8)
    opacity: page.wdOn ? 1 : page.root.disabledOpacity

    Hint {
      width: Math.min(implicitWidth, parent.width - setTripButton.width - parent.spacing)
      text: page.strings.t("auto.watchdog.cpu.cant").arg(page.cpuThrottleC)
    }
    ActionButton {
      id: setTripButton
      primary: false
      compact: true
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === setTripButton
      text: page.strings.t("auto.watchdog.cpu.set").arg(page.cpuThrottleC)
      foreground: page.fg
      accent: page.accent
      fontFamily: page.fontFamily
      enabled: page.wdOn
      // One click sets the whole fix: the trip at the throttle point and a
      // hold long enough that a stress test at Tjmax doesn't trip it.
      onClicked: {
        page.stepWatchdog("cpu_max_c", page.cpuThrottleC)
        if (Number(Auto.watchdogShown(page.wdEdits, page.wd, "seconds")) < Auto.SAFE_HOLD_S)
          page.stepWatchdog("seconds", Auto.SAFE_HOLD_S)
      }
    }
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
    // check or a GPU hang/reset, and only while a risky profile is active:
    // in the section's "?". A kernel count above 0 (status.health) is a
    // real fault and names its kind, in urgent: "2 MCE · 1 GPU reset"; at
    // 0 nothing is said (Auto.errorCountsShown).
    Hint {
      readonly property var counts: Auto.errorCountsShown(page.health)
      visible: text !== ""
      text: counts === null ? "" : [
        counts.mce > 0 ? page.strings.t("auto.health.mce").arg(counts.mce) : "",
        counts.gpu > 0 ? page.strings.tn("auto.health.gpu", counts.gpu).arg(counts.gpu) : ""
      ].filter(function(s) { return s !== "" }).join(" · ")
      color: page.urgent
    }
  }

  // Where a trip or an error lands: the choice as one pill (the rules'
  // profile pill, so a pill means "click to pick" everywhere on the page).
  // A click swaps the pick-one strip into its place; a pick, Esc, Enter or
  // the pointer leaving puts the pill back. Keyboard: Enter opens and
  // closes the strip, ←/→ step the choice whether it is open or not. What
  // a fallback cannot undo on this machine is in the section's "?".
  SettingRow {
    visible: page.alive
    label: page.strings.t("auto.watchdog.fallback")
    Item {
      id: fallbackPick
      property bool picking: false
      // The choice just made, shown at once until the status agrees (the
      // daemon echoes it up to ~1 s later) or 1.5 s pass.
      property string requested: ""
      readonly property string shown: requested !== "" ? requested : page.fallback
      readonly property bool keyEnabled: page.fallbackProfiles.length > 0
      anchors.verticalCenter: parent.verticalCenter
      width: picking ? fallbackSeg.implicitWidth : fallbackPill.implicitWidth
      height: Math.max(fallbackPill.implicitHeight, fallbackSeg.implicitHeight)
      enabled: page.wdOn
      opacity: enabled ? 1 : page.root.disabledOpacity

      readonly property string live: page.fallback
      onLiveChanged: if (live === requested) requested = ""
      Timer { id: fallbackTimer; interval: 1500; onTriggered: fallbackPick.requested = "" }
      function pick(v) {
        picking = false
        requested = v
        fallbackTimer.restart()
        page.request("watchdog", { fallback: v })
      }
      function keyActivate() { picking = !picking }
      function keyStep(dx) {
        var v = Focus.optionStep(Focus.optionValues(page.fallbackProfiles), shown, dx)
        if (v !== null) pick(v)
      }
      HoverHandler { onHoveredChanged: if (!hovered) fallbackPick.picking = false }

      Rectangle {
        id: fallbackPill
        visible: !fallbackPick.picking
        anchors.verticalCenter: parent.verticalCenter
        implicitWidth: fallbackText.implicitWidth + Style.space(18)
        implicitHeight: fallbackText.implicitHeight + Style.space(6)
        radius: height / 2
        color: fallbackArea.containsMouse ? Qt.rgba(page.accent.r, page.accent.g, page.accent.b, 0.4)
          : Qt.rgba(page.accent.r, page.accent.g, page.accent.b, 0.25)
        Behavior on color { ColorAnimation { duration: Style.duration(120) } }
        scale: fallbackArea.pressed ? page.root.pressScale : 1
        Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
        CursorRing { visible: page.focused === fallbackPick; baseRadius: fallbackPill.radius; foreground: page.fg; accent: page.accent }
        Text {
          id: fallbackText
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: Auto.optionLabel(page.fallbackProfiles, fallbackPick.shown)
          color: page.fg
          font.family: page.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
        MouseArea {
          id: fallbackArea
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: fallbackPick.picking = true
        }
      }
      Segmented {
        id: fallbackSeg
        visible: fallbackPick.picking
        anchors.verticalCenter: parent.verticalCenter
        hasCursor: page.focused === fallbackPick
        options: page.fallbackProfiles
        value: fallbackPick.shown
        foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
        onChanged: function(v) { fallbackPick.pick(v) }
      }
    }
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
  }
}
