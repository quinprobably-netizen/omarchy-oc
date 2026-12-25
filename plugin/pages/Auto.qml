import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/auto.js" as Auto
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens
import "../components"

// Safety page (the RULES tab; IPC names `safety` and `auto`): what
// happens when a profile misbehaves, read as plain sentences.
//
//   the watchdog card   the page's one dominant element: "Watchdog on",
//                       its record ("Never tripped"), then its settings as
//                       the sentence they make — "If the CPU stays above
//                       [98 °C] / or the GPU stays above [100 °C] / or the
//                       GPU memory stays above [95 °C] / for [5 s] / or the
//                       hardware reports an error [on] (under it the
//                       kernel's count, "0 machine checks since the
//                       daemon started", urgent above 0) / fall back to
//                       [Stock ⌄]" (under its words "power limits stay
//                       until reboot" while some profile sets them and the
//                       chip cannot read its stock limits back) — and one
//                       dim paragraph on why the trip sits above the
//                       throttle point. The card
//                       sits in the content column (one inset for cards,
//                       as on Fans and Test), its words and controls inset
//                       inside it.
//   two sentences       "Revert a risky profile after [10 s | 20 s | 60 s]
//                       / unless you press Keep / power limits stay until
//                       reboot" (the last line only when the chip cannot
//                       read its stock limits back) and "At boot, apply
//                       [Perf ⌄]" — what boot applies, one picker: Stock
//                       applies nothing (Auto.bootProfile/bootRequests map
//                       it onto the daemon's `base` and boot apply), with
//                       the profile's state under it only when there is
//                       something to say ("kept · untested", "not kept —
//                       it won't be applied at boot")
//   Automation          a Section ("2 rules · Rules on", "No rules"): the rules switch,
//                       the rules as sentences ("When Steam runs, use
//                       [Max ⌄] ✕") and "Add a rule" with its program
//                       picker; with no match the boot profile runs, or
//                       Stock where that one may not come on by itself
//                       (the Section's info says so)
//
// Everything here is a plain daemon request that takes effect at once;
// nothing is staged, and none of it belongs to a profile: the subtitle
// says so ("Same for every profile · applies now"). Every switch that is
// on is in the accent (DECISION LOG), the master switch and the others
// alike. root.pageArgs `{ section: "automation" }` opens the
// Automation section on arrival (Home's Automation line).
Page {
  id: page

  readonly property bool autoOn: !!(st && st.auto_switch)
  readonly property var wd: st && st.watchdog ? st.watchdog : null
  readonly property bool wdOn: !!(wd && wd.enabled)
  readonly property int cpuThrottleC: Auto.cpuThrottleC(st)
  readonly property int wdCpuC: Auto.watchdogShown(wdEdits, wd, "cpu_max_c")
  // The watchdog's last intervention ({state: "" | "never" | "trip"}) and
  // the kernel's error counts ({mce, gpu} or null): newer daemons only.
  readonly property var lastTrip: Auto.lastTrip(wd, st ? st.time : null, Model.profileLabel)
  readonly property var health: Auto.healthCounts(st)
  // "0 machine checks since the daemon started" under the hardware-error
  // row ({text, urgent}; null from a daemon that sends no counts).
  readonly property var errorsLine: Auto.errorsLine(strings.t, strings.tn, health)
  // Repeater models. Every status tick is a new object, so these are
  // replaced only when their content changes (Auto.listChanged); otherwise
  // the Repeaters would rebuild their delegates every second.
  property var rules: []
  // A never-kept risky profile carries `warn`: the pick-one strips draw it
  // with the Overview chips' ring (Segmented `warnMarks`), the rule pills
  // draw their own.
  property var profiles: []
  readonly property bool anyNeverKept: profiles.some(function(o) { return o.warn === true })
  // The fallback picker leaves out profiles with overclock settings.
  property var fallbackProfiles: []
  property var matchers: []
  // Some profile sets CPU SMU limits and their stock values are unknown:
  // a fallback leaves them in force until reboot.
  readonly property bool limitsStick: Auto.limitsNoteShown(st)
  readonly property string fallback: wd ? String(wd.fallback || "") : ""
  // The rule whose profile picker is open (−1: none). Page state, not
  // delegate state, so it survives a rebuilt delegate.
  property int pickingIndex: -1

  // Where every rule's profile pill starts, so they form one column.
  readonly property real pillX: Math.round(width * 0.56)
  // Every stepper, pick-one strip and profile pill here: the panel's
  // secondary control height, as its outlined buttons.
  readonly property real controlHeight: Commons.Style.space(28)
  // One row pitch for every row on the page, the watchdog's included: a
  // Section header's height (Section.rowHeight), so the card's rows, the
  // two sentences and the Automation line keep one rhythm.
  readonly property real rowPitch: Commons.Style.space(44)
  // What boot applies (Stock: nothing), as the boot picker shows it.
  readonly property string bootValue: Auto.bootProfile(st)

  // ---- add-rule picker ----
  property bool adding: false
  property string addProfile: ""
  property var procs: null
  property bool procsLoading: false
  property bool procsFailed: false
  onProcsChanged: refreshMatchers()

  // ---- watchdog steppers: edits overlay the status until the one after
  // the daemon's answer, which has them or what was set since ----
  property var wdEdits: ({})
  property int wdAsked: 0
  Connections {
    target: page.root.client
    function onEvent(ev) {
      if (ev.event === "status" && page.wdAsked === 0 && !wdTimer.running) page.wdEdits = {}
    }
  }

  onStChanged: {
    var nextRules = Auto.ruleRows(st)
    if (Auto.listChanged(rules, nextRules)) {
      // The open picker stays on its rule while only a profile changed.
      var was = rules[pickingIndex], now = nextRules[pickingIndex]
      if (!was || !now || was.matcher !== now.matcher) pickingIndex = -1
      rules = nextRules
    }
    var nextProfiles = Auto.profileOptions(st, Model.profileLabel, page.iconGap)
    if (Auto.listChanged(profiles, nextProfiles)) profiles = nextProfiles
    var nextFallbacks = Auto.fallbackOptions(st, Model.profileLabel, page.iconGap)
    if (Auto.listChanged(fallbackProfiles, nextFallbacks)) fallbackProfiles = nextFallbacks
    // The add-rule strip and the open boot strip name all seven: no glyphs,
    // so they fit the column.
    var nextNames = Auto.profileOptions(st, Model.profileLabel)
    if (Auto.listChanged(profileNames, nextNames)) profileNames = nextNames
    refreshMatchers()
  }
  property var profileNames: []
  // A built-in's glyph before its name, a clear gap after it in the sans
  // (the glyph comes from the Nerd Font fallback, which has no space).
  function iconGap(name) { return Model.profileIcon(name) + " " }
  Component.onCompleted: {
    stChanged()
    var a = root.pageArgs
    if (a && typeof a === "object" && a.section) openSection(String(a.section))
  }

  function refreshMatchers() {
    var next = Auto.matcherOptions(procs, st ? st.rules : null)
    if (Auto.listChanged(matchers, next)) matchers = next
  }

  function togglePick(index) {
    pickingIndex = pickingIndex === index ? -1 : index
  }

  // Opens a section by name (pageArgs, IPC): only "automation" folds.
  function openSection(name) {
    if (String(name) === "automation" || String(name) === "rules") autoSection.setExpanded(true)
  }

  // Esc closes an open profile picker (a rule's, the boot profile's or the
  // fallback's), then the add-rule form, before it closes the panel.
  function cancel() {
    if (pickingIndex >= 0) { pickingIndex = -1; return true }
    if (fallbackPick.picking) { fallbackPick.picking = false; return true }
    if (bootPick.picking) { bootPick.picking = false; return true }
    if (adding) { closeAdd(); return true }
    return false
  }

  // The answer can come after the page is gone (`page` is null then): the
  // client outlives it, and shows a refusal on the next one.
  function request(cmd, args, cb) {
    var client = root.client
    client.request(cmd, args, function(ok, r) {
      client.requestDone(ok, r)
      if (cb && page) cb(ok, r)
    })
  }

  // A pick in the boot row: its requests in order (Auto.bootRequests),
  // each only after the one before it succeeded, also when the page is
  // gone by then. A pick made before the answer to another goes by that
  // one, not by the status.
  property string bootAsked: ""
  property int bootPicks: 0
  function pickBoot(v) {
    var list = Auto.bootRequests(bootPicks > 0 ? { base: bootAsked, boot_apply: bootAsked !== "stock" } : st, v)
    var client = root.client
    bootAsked = v
    bootPicks++
    var next = function(i) {
      if (i < list.length) client.request(list[i][0], list[i][1], function(ok, r) {
        client.requestDone(ok, r)
        next(ok ? i + 1 : list.length)
      })
      else if (page) page.bootPicks--
    }
    next(0)
  }

  function openAdd() {
    openSection("automation")
    filterField.text = ""
    adding = true
    addProfile = root.active !== "" ? root.active : "performance"
    procs = null
    procsFailed = false
    procsLoading = true
    root.client.request("processes", null, function(ok, r) {
      if (!page) return
      page.procsLoading = false
      page.procsFailed = !ok
      page.procs = ok ? r : null
      revealAdd.restart()
    })
    // The filter takes the keyboard at once: the page cursor goes to it
    // (onFocusedChanged gives it the active focus).
    cursor = focusables.indexOf(filterField)
    revealAdd.restart()
  }
  // After the form has laid out, and again with its programs in it: scroll
  // it into view.
  Timer { id: revealAdd; interval: 30; onTriggered: if (page.adding && typeof page.root.ensureVisible === "function") page.root.ensureVisible(addForm) }

  // The keyboard goes back to the panel before the form hides (a hidden
  // field would take the active focus with it and leave no key handler),
  // and the cursor from the form to the button that opened it.
  function closeAdd() {
    releaseFilter()
    adding = false
    cursor = Math.min(cursor, focusables.indexOf(addButton))
  }

  // One change of the rules at a time: the next goes by the list its reply
  // brings (Client.requestDone).
  property bool ruleBusy: false
  function ruleRequest(cmd, args, done) {
    if (ruleBusy) return
    ruleBusy = true
    request(cmd, args, function(ok) {
      page.ruleBusy = false
      if (ok && done) done()
    })
  }
  function addRule(matcher) {
    ruleRequest("rule-add", { matcher: String(matcher), profile: addProfile }, closeAdd)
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
  Component.onDestruction: {
    if (wdTimer.running) sendWatchdog()
    releaseFilter()
  }

  function stepWatchdog(key, v) {
    // A copy: the same object put back would not count as a change.
    var e = Object.assign({}, wdEdits)
    e[key] = Auto.watchdogClamp(key, v)
    wdEdits = e
    wdTimer.restart()
  }
  // Steps in quick succession go out as one request, also when the page
  // goes before the timer fires.
  function sendWatchdog() {
    var args = {}
    var any = false
    for (var k in wdEdits) { args[k] = wdEdits[k]; any = true }
    if (!any) return
    wdAsked++
    request("watchdog", args, function(ok) {
      page.wdAsked--
      if (!ok) page.wdEdits = {}
    })
  }
  Timer { id: wdTimer; interval: 250; onTriggered: page.sendWatchdog() }

  spacing: 0

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // In reading order: the watchdog card, the two sentences, then the
  // Automation section's header and (open) its controls. The rules and the
  // add-rule program pills are one stop each (←/→ move inside them). The
  // add-rule form takes the cursor and hands it back to its button; hidden
  // controls (watchdog off, section closed) are skipped.
  focusables: [
    watchdogToggle, cpuTripStepper, gpuTripStepper, vramTripStepper, secondsStepper, errorsToggle, fallbackPick,
    confirmSeg, bootPick
  ].concat(autoSection.keys([
    autoToggle, ruleRepeater, addButton, filterField, addProfileSeg, pickFlow, cancelButton
  ]))

  // One setting as the sentence it is: the words on the left (sans, body,
  // fg; a dim hint under them), the control at the right edge, one row
  // pitch high (page.rowPitch; taller only if its words wrap).
  component Sentence: Item {
    id: sentence
    property alias text: sentenceText.text
    // The dim line under the words; figures in it go to the mono.
    property string hint: ""
    // Urgent for a real fault (a machine check counted).
    property alias hintColor: sentenceHint.color
    default property alias control: slot.data
    // The least room above and below the words when they outgrow the pitch.
    property real padding: Commons.Style.space(5)
    // Shown over the words on hover: a definition with no room on the
    // row ("An error is a machine check or …").
    property string tooltipText: ""
    width: parent ? parent.width : 0
    readonly property alias hovered: sentenceHover.hovered
    HoverHandler { id: sentenceHover }
    LazyTip {
      shown: sentence.hovered && sentence.tooltipText !== ""
      delay: 400
      text: sentence.tooltipText
      maxWidth: Commons.Style.space(320)
    }
    // A control that does not fit beside the words (a picker open on many
    // profiles) takes its own line under them.
    readonly property bool below: slot.height > page.rowPitch || slot.width > width - Commons.Style.space(12) - Math.min(sentenceText.implicitWidth, width / 2)
    readonly property real lineHeight: Math.max(page.rowPitch, Math.max(words.implicitHeight, below ? 0 : slot.height) + 2 * padding)
    implicitHeight: lineHeight + (below ? slot.height + Commons.Style.space(10) : 0)
    Column {
      id: words
      anchors.left: parent.left
      anchors.right: sentence.below ? parent.right : slot.left
      anchors.rightMargin: Commons.Style.space(sentence.below ? 0 : 12)
      anchors.verticalCenter: parent.verticalCenter
      anchors.verticalCenterOffset: (sentence.lineHeight - sentence.height) / 2
      spacing: Commons.Style.space(2)
      Text {
        id: sentenceText
        width: parent.width
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        color: page.fg
        font.family: page.sans
        font.pixelSize: page.root.typeBody
      }
      Text {
        id: sentenceHint
        visible: sentence.hint !== ""
        width: parent.width
        wrapMode: Text.Wrap
        textFormat: Text.StyledText
        text: Auto.monoFigures(sentence.hint, page.fontFamily)
        color: page.dim
        font.family: page.sans
        font.pixelSize: page.root.typeSmall
      }
    }
    Item {
      id: slot
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.verticalCenterOffset: sentence.below ? sentence.lineHeight + (height - sentence.height) / 2 : 0
      width: childrenRect.width
      height: childrenRect.height
    }
  }

  // A row of the add-rule form: a short word, then the control.
  component FormRow: Row {
    property alias label: formLabel.text
    width: parent ? parent.width : 0
    spacing: Commons.Style.space(10)
    Text {
      id: formLabel
      width: Commons.Style.space(84)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.root.typeBody
    }
  }

  // Small dim prose.
  component Note: Text {
    width: parent ? parent.width : 0
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
    lineHeight: 1.1
  }

  // A program in the add-rule picker: the neutral outlined button
  // (TuneButton primary: false), smaller.
  component Pick: Rectangle {
    id: pick
    property string label: ""
    property bool hasCursor: false
    signal clicked()
    implicitWidth: pickText.implicitWidth + Commons.Style.space(20)
    implicitHeight: page.controlHeight
    color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, pickArea.containsMouse ? Tokens.HOVER_FILL : 0)
    border.width: 1
    border.color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, pickArea.containsMouse ? 0.6 : 0.4)
    Behavior on color { ColorAnimation { duration: Commons.Style.duration(120) } }
    scale: pickArea.pressed ? page.root.pressScale : 1
    Behavior on scale { NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic } }
    CursorRing { visible: pick.hasCursor }
    Text {
      id: pickText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: pick.label
      color: page.fg
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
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
  // The caption says what kind of settings these are: global (not a
  // profile's) and live (nothing to Apply).
  PageHeader {
    root: page.root
    width: parent.width
    caption: page.strings.t(page.st ? "safety.caption" : "overview.offline")
  }

  Item { width: 1; height: Commons.Style.space(16) }

  // ---- the watchdog card: the page's dominant element ----
  // In the content column (one inset for cards: the Fans and Test cards'
  // edges), its words and controls inset inside it by `hpad`.
  Item {
    id: card
    visible: page.alive
    width: parent.width
    implicitHeight: cardBody.implicitHeight + bottomPad
    // The Fans card's inset (its fan picker's x).
    readonly property real hpad: Commons.Style.space(12)
    // Section.bottomPad: the well ends as an open Section's does.
    readonly property real bottomPad: Commons.Style.space(14)

    Rectangle {
      width: card.width
      height: card.height
      color: page.root.wellFill
    }

    Column {
      id: cardBody
      x: card.hpad
      width: card.width - 2 * card.hpad
      spacing: 0

      // "󰕥 Watchdog on" with its record under it, and the switch: the
      // first row (a pitch, or as tall as its two lines need with room).
      Item {
        width: parent.width
        implicitHeight: Math.max(page.rowPitch, titleBlock.implicitHeight + Commons.Style.space(20))

        Text {
          id: shield
          anchors.verticalCenter: titleBlock.verticalCenter
          textFormat: Text.PlainText
          text: "󰕥"
          // The switch beside it carries the accent; the shield is a mark,
          // at the words' size.
          color: page.wdOn ? page.fg : page.dim
          font.family: page.fontFamily
          font.pixelSize: page.root.typeBody
        }
        Column {
          id: titleBlock
          anchors.left: shield.right
          anchors.leftMargin: Commons.Style.space(8)
          anchors.right: watchdogToggle.left
          anchors.rightMargin: Commons.Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Commons.Style.space(2)
          Text {
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: page.strings.t(page.wdOn ? "safety.watchdog.on" : "safety.watchdog.off")
            color: page.fg
            font.family: page.sans
            // The body size, made the card's heading by its weight alone
            // (no extra type size).
            font.pixelSize: page.root.typeBody
            font.weight: Font.DemiBold
          }
          // "Never tripped" / "Last tripped 3 d ago · CPU 96 °C → Stock";
          // nothing from a daemon that keeps no record.
          Text {
            visible: text !== ""
            width: parent.width
            wrapMode: Text.Wrap
            // Figures in the mono, words and units in the sans.
            textFormat: Text.StyledText
            text: Auto.monoFigures(Auto.tripLine(page.strings.t, page.lastTrip), page.fontFamily)
            color: page.dim
            font.family: page.sans
            font.pixelSize: page.root.typeSmall
          }
        }
        // The master switch.
        Toggle {
          id: watchdogToggle
          anchors.right: parent.right
          anchors.verticalCenter: titleBlock.verticalCenter
          hasCursor: page.focused === watchdogToggle
          checked: page.wdOn
          foreground: page.fg; accent: page.accent; fontFamily: page.sans
          onToggled: function(on) { page.request("watchdog", { enabled: on }) }
        }
      }

      // Off: one sentence on what that means; the settings wait under it.
      Note {
        visible: !page.wdOn
        text: page.strings.t("safety.watchdog.offtext")
        bottomPadding: Commons.Style.space(2)
      }

      // On: the settings as one sentence over five lines.
      Column {
        visible: page.wdOn
        width: parent.width
        spacing: 0

        // The CPU trip may sit above the throttle point: the CPU holds
        // its own temperature there, so the trip fires only if that limit
        // stops holding (the note under the card says so).
        Sentence {
          text: page.strings.t("safety.watchdog.cpu")
          Stepper {
            id: cpuTripStepper
            hasCursor: page.focused === cpuTripStepper
            valueWidth: Commons.Style.space(52)
            stripHeight: page.controlHeight
            value: page.wdCpuC
            valueText: Auto.fmtTempC(value)
            from: Auto.WATCHDOG_BOUNDS.cpu_max_c[0]
            to: Auto.cpuTripMax(page.st)
            foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily; sansFamily: page.sans
            // The revert window's strip's size: the two read as one kind.
            fontSize: page.root.typeSmall
            onChanged: function(v) { page.stepWatchdog("cpu_max_c", v) }
          }
        }
        Sentence {
          text: page.strings.t("safety.watchdog.gpu")
          Stepper {
            id: gpuTripStepper
            hasCursor: page.focused === gpuTripStepper
            valueWidth: Commons.Style.space(52)
            stripHeight: page.controlHeight
            value: Auto.watchdogShown(page.wdEdits, page.wd, "gpu_max_c")
            valueText: Auto.fmtTempC(value)
            from: Auto.WATCHDOG_BOUNDS.gpu_max_c[0]
            to: Auto.WATCHDOG_BOUNDS.gpu_max_c[1]
            // The trip works, but xe reports no throttle point to check it
            // against: said on hover.
            tooltipText: page.strings.t("auto.watchdog.gpu.note")
            foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily; sansFamily: page.sans
            // The revert window's strip's size: the two read as one kind.
            fontSize: page.root.typeSmall
            onChanged: function(v) { page.stepWatchdog("gpu_max_c", v) }
          }
        }
        // The GPU's memory (GDDR6): only from a daemon that has the trip.
        Sentence {
          visible: Auto.hasVramTrip(page.wd)
          text: page.strings.t("safety.watchdog.vram")
          Stepper {
            id: vramTripStepper
            hasCursor: page.focused === vramTripStepper
            valueWidth: Commons.Style.space(52)
            stripHeight: page.controlHeight
            value: Auto.watchdogShown(page.wdEdits, page.wd, "vram_max_c")
            valueText: Auto.fmtTempC(value)
            from: Auto.WATCHDOG_BOUNDS.vram_max_c[0]
            to: Auto.WATCHDOG_BOUNDS.vram_max_c[1]
            foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily; sansFamily: page.sans
            // The revert window's strip's size: the two read as one kind.
            fontSize: page.root.typeSmall
            onChanged: function(v) { page.stepWatchdog("vram_max_c", v) }
          }
        }
        Sentence {
          text: page.strings.t("safety.watchdog.hold")
          Stepper {
            id: secondsStepper
            hasCursor: page.focused === secondsStepper
            valueWidth: Commons.Style.space(52)
            stripHeight: page.controlHeight
            value: Auto.watchdogShown(page.wdEdits, page.wd, "seconds")
            valueText: value + " s"
            from: Auto.WATCHDOG_BOUNDS.seconds[0]
            to: Auto.WATCHDOG_BOUNDS.seconds[1]
            foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily; sansFamily: page.sans
            // The revert window's strip's size: the two read as one kind.
            fontSize: page.root.typeSmall
            onChanged: function(v) { page.stepWatchdog("seconds", v) }
          }
        }
        // What the daemon counts as an error is the line's tooltip. Under
        // the words, the kernel's live count (status.health): "0 machine
        // checks since the daemon started", dim; above 0 a real fault, in
        // urgent ("1 machine check · 2 GPU resets since …").
        Sentence {
          text: page.strings.t("safety.watchdog.errors")
          tooltipText: page.strings.t("safety.watchdog.errors.tip")
          hint: page.errorsLine ? page.errorsLine.text : ""
          hintColor: page.errorsLine && page.errorsLine.urgent ? page.urgent : page.dim
          Toggle {
            id: errorsToggle
            hasCursor: page.focused === errorsToggle
            checked: !!(page.wd && page.wd.on_errors)
            foreground: page.fg; accent: page.accent; fontFamily: page.sans
            onToggled: function(on) { page.request("watchdog", { on_errors: on }) }
          }
        }
        // Where a trip or an error lands. While some profile sets CPU
        // power limits whose stock values are unknown, the caption under
        // it says what a fallback cannot put back.
        Sentence {
          id: fallbackRow
          text: page.strings.t("safety.watchdog.fallback")
          hint: page.limitsStick ? page.strings.t("auto.watchdog.fallback.hint") : ""
          ProfilePick {
            id: fallbackPick
            hasCursor: page.focused === fallbackPick
            // The list unfolds below the row: the page follows.
            onHeightChanged: if (hasCursor && picking) Qt.callLater(page.root.revealCursor)
            hovered: fallbackRow.hovered
            options: page.fallbackProfiles
            live: page.fallback
            foreground: page.fg; accent: page.accent
            fontFamily: page.sans; fontSize: page.root.typeSmall; glyphFamily: page.fontFamily
            pressScale: page.root.pressScale
            stripHeight: page.controlHeight
            maxWidth: fallbackRow.width
            onPicked: function(v) { page.request("watchdog", { fallback: v }) }
          }
        }

        Item { width: 1; height: Commons.Style.space(2) }
        // One sentence: why the CPU trip sits above the throttle point.
        Note {
          textFormat: Text.StyledText
          text: Auto.monoFigures(Auto.watchdogNote(page.strings.t, page.cpuThrottleC), page.fontFamily)
        }
      }
    }
  }

  Item { width: 1; height: Commons.Style.space(8) }

  // ---- the revert window and boot apply: one sentence each ----
  // How long a risky profile runs before the Keep/Revert bar reverts it on
  // its own (the daemon's confirm_seconds).
  Sentence {
    visible: page.alive
    // "Revert a risky profile after [10 s | 20 s | 60 s] / unless you
    // press Keep".
    text: page.strings.t("safety.revert")
    // "unless you press Keep" / "power limits stay until reboot", a line
    // each: the second only where the chip cannot read its stock limits
    // back.
    hint: Auto.revertHint(page.strings.t, page.st)
    Segmented {
      id: confirmSeg
      hasCursor: page.focused === confirmSeg
      options: Auto.CONFIRM_OPTIONS
      value: Auto.confirmValue(page.st)
      stripHeight: page.controlHeight
      // "20 s": the figure in the mono, the unit in the sans.
      figureFamily: page.fontFamily
      foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.root.typeSmall
      onChanged: function(v) {
        var s = Auto.confirmSeconds(v)
        if (s !== null) page.request("confirm-seconds", { seconds: s })
      }
    }
  }

  // "At boot, apply [Perf ⌄]": what boot applies, one picker and no
  // switch. Stock applies nothing. The daemon applies nothing at boot both
  // with boot apply off and with `base` stock, so the picker shows
  // Auto.bootProfile (base while boot apply is on, else Stock) and a pick
  // sends Auto.bootRequests: Stock = `base stock` + boot apply off (it
  // stays Stock when a profile is applied by hand later); a profile =
  // `base <name>` (set without applying anything; the rules fall back to
  // it) + boot apply on if it was off. The state of that profile shows
  // under the words only when there is something to say (Auto.bootHint).
  Item {
    id: bootRow
    visible: page.alive
    width: parent.width
    readonly property real gap: Commons.Style.space(10)
    readonly property var hint: Auto.bootHint(page.strings.t, page.st, Model.tileVerdict)
    // The picker sits at the right edge like every other control here; the
    // open strip of seven names may not fit beside the words: then it
    // takes its own line under them, still at the right edge.
    readonly property real pickRoom: width - bootWords.width - gap
    readonly property bool pickBelow: bootPick.picking && (bootPick.width > pickRoom || bootPick.height > page.controlHeight)
    readonly property real lineHeight: Math.max(page.rowPitch, bootWords.implicitHeight + Commons.Style.space(10))
    implicitHeight: lineHeight + (pickBelow ? bootPick.height + gap : 0)

    Rectangle { width: parent.width; height: 1; color: page.root.lineColor }

    HoverHandler { id: bootHover }
    LazyTip {
      shown: bootHover.hovered && !bootPick.picking
      delay: 400
      text: page.strings.t("safety.boot.tip")
      maxWidth: Commons.Style.space(320)
    }

    // The words, and under them "kept · untested" / "not kept — it won't
    // be applied at boot" (nothing when there is nothing to say).
    Column {
      id: bootWords
      y: (bootRow.lineHeight - height) / 2
      width: Math.min(implicitWidth, bootRow.width - bootPick.pillWidth - bootRow.gap)
      spacing: Commons.Style.space(2)
      Text {
        textFormat: Text.PlainText
        text: page.strings.t("safety.boot")
        color: page.fg
        font.family: page.sans
        font.pixelSize: page.root.typeBody
      }
      Text {
        id: bootHintText
        visible: bootRow.hint.text !== ""
        width: Math.min(implicitWidth, bootRow.width - bootPick.pillWidth - bootRow.gap)
        wrapMode: Text.Wrap
        textFormat: Text.StyledText
        text: Auto.bootHintStyled(bootRow.hint, page.strings.t, page.urgent)
        // Not kept: the setting will not do what it says, in the words'
        // colour; the rest is secondary.
        color: bootRow.hint.kind === "notkept" ? page.fg : page.dim
        font.family: page.sans
        font.pixelSize: page.root.typeSmall
      }
    }
    // The same picker as "fall back to", with every profile: a never-kept
    // risky one carries the dim ring in the open strip.
    ProfilePick {
      id: bootPick
      objectName: "bootPick"
      // The closed pill's width, which the words leave room for.
      readonly property real pillWidth: Math.max(Commons.Style.space(110), closedWidth)
      x: bootRow.width - width
      y: bootRow.pickBelow ? bootRow.lineHeight : (bootRow.lineHeight - height) / 2
      hasCursor: page.focused === bootPick
      onHeightChanged: if (hasCursor && picking) Qt.callLater(page.root.revealCursor)
      hovered: bootHover.hovered
      options: page.profiles
      stripOptions: page.profileNames
      live: page.bootValue
      warnMarks: true
      urgent: page.dim
      foreground: page.fg; accent: page.accent
      fontFamily: page.sans; fontSize: page.root.typeSmall; glyphFamily: page.fontFamily
      pressScale: page.root.pressScale
      stripHeight: page.controlHeight
      maxWidth: bootRow.width
      // Sets what boot applies only (Auto.bootRequests): the active
      // profile and the hardware stay as they are.
      onPicked: function(v) { page.pickBoot(v) }
    }
  }


  // ---- automation ----
  Section {
    id: autoSection
    visible: page.alive
    root: page.root
    width: parent.width
    hasCursor: page.focused === autoSection.header
    name: page.strings.t("safety.automation")
    summaryParts: Tokens.parts(Auto.automationSummary(page.strings.t, page.strings.tn, page.st,
      page.st && page.st.auto_profile ? Model.plain(Model.profileLabel(page.st.auto_profile)) : ""))
    info: page.strings.t("auto.rules.info")
    contentSpacing: Commons.Style.space(4)

    Sentence {
      text: page.strings.t("safety.auto.switch")
      Toggle {
        id: autoToggle
        hasCursor: page.focused === autoToggle
        checked: page.autoOn
        enabled: page.alive
        foreground: page.fg; accent: page.accent; fontFamily: page.sans
        onToggled: function(on) { page.request("auto", { enabled: on }) }
      }
    }

    Note {
      visible: page.rules.length === 0
      text: page.strings.t("auto.rules.none")
    }

    Repeater {
      id: ruleRepeater
      model: page.alive ? page.rules : []

      // One keyboard stop: ←/→ walk the rules, Enter opens the focused
      // rule's profile picker; while it is open ←/→ change that rule's
      // profile.
      property int keyIndex: 0
      readonly property int keyAt: Focus.clamp(keyIndex, count)
      readonly property bool keyEnabled: count > 0
      function keyStep(dx) {
        var r = page.rules[keyAt]
        if (r && page.pickingIndex === r.index) {
          var p = Focus.optionStep(Focus.optionValues(page.profiles), r.profile, dx)
          if (p !== null) page.ruleRequest("rule-set", { index: r.index, profile: p })
          return
        }
        keyIndex = Focus.moveIndex(keyIndex, count, dx)
      }
      function keyActivate() {
        var r = page.rules[keyAt]
        if (r) page.togglePick(r.index)
      }
      function keyItem() { return itemAt(keyAt) }

      RuleRow {
        required property var modelData
        required property int index
        width: parent.width
        hasCursor: page.focused === ruleRepeater && ruleRepeater.keyAt === index
        // The picker unfolds below the row: the page follows.
        onHeightChanged: if (hasCursor && picking) Qt.callLater(page.root.revealCursor)
        label: modelData.label
        profile: modelData.profile
        profileLabel: Auto.optionLabel(page.profiles, modelData.profile)
        profiles: page.profiles
        readonly property string held: Auto.ruleHeld(page.st, modelData.profile)
        warn: held !== ""
        warnTooltip: warn ? page.strings.t("auto.rule." + held) : ""
        removeTooltip: page.strings.t("auto.rule.remove")
        whenText: page.strings.t("safety.rule.when")
        useText: page.strings.t("safety.rule.runs")
        pillX: page.pillX
        stripHeight: page.controlHeight
        foreground: page.fg; accent: page.accent
        fontFamily: page.sans; fontSize: page.root.typeBody; glyphFamily: page.fontFamily
        picking: page.pickingIndex === modelData.index
        onToggled: page.togglePick(modelData.index)
        onPicked: function(p) { page.pickingIndex = -1; page.ruleRequest("rule-set", { index: modelData.index, profile: p }) }
        onRemoved: page.ruleRequest("rule-del", { index: modelData.index })
      }
    }

    Item { width: 1; height: Commons.Style.space(2) }

    // "Add a rule", or the form in its place.
    TuneButton {
      id: addButton
      visible: !page.adding
      primary: false
      hasCursor: page.focused === addButton
      text: page.strings.t("auto.add")
      onClicked: page.openAdd()
    }

    Column {
      id: addForm
      visible: page.adding
      width: parent.width
      spacing: Commons.Style.space(8)

      Rectangle { width: parent.width; height: 1; color: page.root.lineColor }

      // Type to narrow the programs below; Enter adds the one left.
      FormRow {
        label: page.strings.t("auto.add.filter")
        Ui.TextField {
          id: filterField
          width: parent.width - Commons.Style.space(84) - parent.spacing
          anchors.verticalCenter: parent.verticalCenter
          // Tab belongs to the panel's cursor, not Qt's focus chain.
          activeFocusOnTab: false
          hasCursor: page.focused === filterField && !filterField.activeFocus
          placeholderText: page.strings.t("auto.add.filter.placeholder")
          foreground: page.fg
          accent: page.accent
          font.family: page.sans
          font.pixelSize: page.root.typeSmall
          verticalPadding: Commons.Style.space(4)
          onTextChanged: page.filterText = text
          // A click into the field puts the page cursor on it. Holding the
          // keyboard, it stands the panel's key catcher aside.
          onActiveFocusChanged: {
            page.root.textEditing = filterField.activeFocus
            if (filterField.activeFocus && page.focused !== filterField) page.cursor = page.focusables.indexOf(filterField)
          }
          // The keys the catcher would have taken: Tab/Shift+Tab move on
          // (and let go of the field), Enter adds the one program left, Esc
          // closes the form. Up/Down do nothing here.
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

      // Seven names do not fit beside a label: the strip takes the
      // form's width under its own.
      Column {
        width: parent.width
        spacing: Commons.Style.space(6)
        Text {
          textFormat: Text.PlainText
          text: page.strings.t("auto.add.profile")
          color: page.dim
          font.family: page.sans
          font.pixelSize: page.root.typeBody
        }
        Segmented {
          id: addProfileSeg
          hasCursor: page.focused === addProfileSeg
          options: page.profileNames
          // The never-kept ring is a mark, not a fault: dim, as on a Chip.
          warnMarks: true
          urgent: page.dim
          stripHeight: page.controlHeight
          maxWidth: parent.width
          value: page.addProfile
          foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.root.typeSmall
          onChanged: function(v) { page.addProfile = v }
        }
      }
      Note {
        visible: page.anyNeverKept
        text: page.strings.t("auto.add.neverkept")
      }

      FormRow {
        label: page.strings.t("auto.add.when")
        Flow {
          id: pickFlow
          width: parent.width - Commons.Style.space(84) - parent.spacing
          spacing: Commons.Style.space(6)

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
            height: page.controlHeight
            verticalAlignment: Text.AlignVCenter
            // "+118 more": the figure in the mono.
            textFormat: Text.StyledText
            text: page.pickView.more > 0 ? Auto.monoFigures(page.strings.t("auto.add.more").arg(page.pickView.more), page.fontFamily)
              : page.filterText.trim() !== "" && pickRepeater.count === 0 ? Auto.monoFigures(page.strings.t("auto.add.nomatch"), page.fontFamily)
              : ""
            color: page.dim
            font.family: page.sans
            font.pixelSize: page.root.typeSmall
          }
        }
      }

      Note {
        visible: page.procsLoading || page.procsFailed
        text: page.strings.t(page.procsLoading ? "auto.add.loading" : "auto.add.noprocs")
      }

      TuneButton {
        id: cancelButton
        primary: false
        hasCursor: page.focused === cancelButton
        text: page.strings.t("auto.add.cancel")
        onClicked: page.closeAdd()
      }
    }
  }
}
