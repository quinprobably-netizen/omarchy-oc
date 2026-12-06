import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/fans.js" as Fans
import "../lib/focus.js" as Focus
import "../lib/cpu.js" as CpuLib
import "../components"

// Fans page (the A+B design): what the qqq.fans widget did, through
// omarchy-ocd's `fans` proxy to omarchy-fand.
//
//   Fans
//   Cool curve · Perf active · edits save a copy as Custom   (caption)
//   Quiet  Normal ┌Cool┐ Full  Custom        (the curves: tabs on the card)
//   ┌─────────────┘    └───────────────────────┐
//   │ CPU               Case 1   Case 2   GPU     (the fan picker: whose  │
//   │ 928 rpm · 43 %    1125 rpm …                curve the chart shows,  │
//   │ ‾‾‾                                         the picked one marked   │
//   │                                             like a tab, with its    │
//   │                                             commanded duty)         │
//   │ Speed % by CPU temperature ?                                │
//   │ (the curve editor; the live ◆ labelled "48 °C → 43 %")      │
//   └─────────────────────────────────────────────┘
//   Smoothing   speed up 3 s · slow down 20 s · ignore < 2 °C ⌄
//   Sensors                          hottest Chipset 55 °C ⌄
//   [Calibrate fans]                      Hand fans to BIOS [ ]
//
// Fans are part of the profile system, like the CPU and GPU pages: a tab
// or a curve drag is a live edit of the active profile (`edit`), so on a
// built-in it saves a copy as Custom, which becomes active, and on the
// owner's own profile it saves to it. A dragged curve is the profile's own
// (tune.fans.curves, run through omarchy-fand's custom slot); its tab is
// named after the profile ("Custom"), shown while the profile holds one.
// The caption and Home name the curve actually running
// (Model.fanCurveState). Calibrate, re-test and the BIOS hand-over stay
// omarchy-fand's own commands.
//
// The live dot's label is the page's one temperature for the picked fan
// (the smoothed one its curve reads); the header carries none. What a drag
// does is the "?"'s (and the ? / F1 key's), not a line. Smoothing (how
// fast the fans follow the curve: omarchy-fand's ramp rates and
// hysteresis) is saved like a curve edit (Fans.tuningEdit).
//
// Two statuses: `st` is omarchy-ocd's pushed status (live rpm/percent in
// st.fans.fans every tick, the board sensors, the profiles); `fst` is
// omarchy-fand's full status (curves, sensors, calibration), polled every
// 2 s while the panel is open.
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
  // The mockup's hint size (12 at the 13 px small size): the card's hint
  // line, the picker's "follows" line, the rpm unit.
  readonly property int typeHint: Math.round(root.typeSmall * 12 / 13)

  property var fst: null
  property bool polled: false
  property bool polling: false
  property bool refreshAgain: false
  // `statusError` belongs to the status poll, `fansError` to the last
  // command: a rejected command stays on screen until the next one succeeds.
  property string statusError: ""
  property string fansError: ""

  readonly property bool fansAlive: alive && fst !== null
  // The fan picker's columns: every listed fan with its live rpm (the
  // push) and what its curves follow.
  readonly property var columns: Fans.fanColumns(fst, st)
  readonly property var tabs: Fans.curveTabs(fst)
  readonly property bool calibrating: fansAlive && !!fst.calibration
  readonly property bool biosMode: fansAlive && fst.mode === "auto"
  readonly property var sensorList: fansAlive ? Fans.sensorList(fst, st) : []

  // ---- which curve the card edits ----
  // The picked fan (by id) decides the role; a role with several curves
  // (case fans following CPU and GPU, the GPU fan following GPU and VRAM)
  // remembers which of them was last opened (`sensorFor`, role → tab key).
  property string pickedId: ""
  property var sensorFor: ({})
  readonly property int pickedIndex: {
    var first = -1
    for (var i = 0; i < columns.length; i++) {
      if (!columns[i].hasCurve) continue
      if (String(columns[i].id) === pickedId) return i
      if (first < 0) first = i
    }
    return first
  }
  readonly property var picked: pickedIndex >= 0 ? columns[pickedIndex] : null
  readonly property string role: picked ? String(picked.role) : ""
  readonly property var tab: picked ? Fans.roleTab(tabs, role, sensorFor[role]) : null
  readonly property var sensorOptions: Fans.sensorOptions(fst, tabs, role)
  readonly property string stopText: Fans.stopText(fst, tab)
  readonly property string followsText: Fans.followsText(fst, tab)
  // ---- the curves in the profile system ----
  // Where an edit goes: the active profile, or the copy the daemon's reply
  // named after a fork (`forkedTo`) until the status catches up, so a
  // second edit in that second lands in the copy instead of forking again.
  property string forkedTo: ""
  // The fan edits sent and not yet in the status ({profile, changes}): the
  // tabs and caption show them at once (Fans.overlayFans).
  property var pendingFans: null
  readonly property string activeName: root.active
  readonly property string editProfile: forkedTo !== "" ? forkedTo : activeName
  readonly property var editEntry: Model.profileEntry(st, editProfile) || Model.profileEntry(st, activeName)
  readonly property var editTune: Fans.overlayFans(editEntry ? editEntry.tune : null,
    pendingFans && pendingFans.profile === editProfile ? pendingFans.changes : null)
  // The curve actually running (one answer with Home, Model.fanCurveState).
  readonly property var curveState: fansAlive
    ? Model.fanCurveState(fst.profile, fst.mode, editTune, editProfile)
    : ({ kind: "", id: "", name: "", setBy: "" })
  readonly property bool hasOwnCurve: Model.hasOwnFanCurves(editTune)
  readonly property var captionWords: ({ fork: strings.t("fans.caption.fork"), own: strings.t("fans.caption.own"),
    it: strings.t("fans.caption.it"), active: strings.t("fans.caption.active") })
  // {fork, active, target}: where an edit goes, for the caption's notice
  // and the curve's help.
  readonly property var editView: {
    var e = Model.profileEntry(st, editProfile)
    if (!e) return null
    return { fork: !!e.builtin, active: CpuLib.profileName(e.name, !!e.builtin, Model.profileLabel),
      target: CpuLib.editTarget(st, editProfile, Model.profileLabel) }
  }
  onActiveNameChanged: {
    forkedTo = ""
    if (pendingFans && pendingFans.profile !== activeName) pendingFans = null
  }
  onStChanged: {
    if (!pendingFans) return
    var e = Model.profileEntry(st, pendingFans.profile)
    if (e && Fans.fansSettled(e.tune, pendingFans.changes)) pendingFans = null
  }
  Timer { id: pendingTimer; interval: 4000; onTriggered: page.pendingFans = null }

  // The curve's help (the card heading's "?"): what a drag does here
  // first and where it is saved, then what 0 % does, what the curve follows.
  readonly property string curveHelp: Fans.curveHelp(strings.t, editView, calibrating, biosMode, stopText, followsText)

  function pickFan(i) {
    if (i < 0 || i >= columns.length || !columns[i].hasCurve) return
    pickedId = String(columns[i].id)
  }
  // A curve of the picked role, by tab key or sensor id.
  function pickSensor(v) {
    var mine = Fans.roleTabs(tabs, role)
    for (var i = 0; i < mine.length; i++) {
      if (mine[i].key !== v && mine[i].sensor !== v) continue
      var m = {}
      for (var k in sensorFor) m[k] = sensorFor[k]
      m[role] = mine[i].key
      sensorFor = m
      return
    }
  }
  function sensorsOpen(on) { sensorsSection.setExpanded(on) }
  readonly property alias editorItem: curveEditor

  property bool confirmCalibrate: false

  spacing: Style.space(10)

  // ---- omarchy-fand status, through the proxy ----

  Timer {
    interval: 2000
    repeat: true
    triggeredOnStart: true
    running: page.alive && page.root.opened
    onTriggered: page.refresh()
  }

  onAliveChanged: {
    if (alive) return
    fst = null
    polled = false
    polling = false
    refreshAgain = false
    queue = []
    busy = false
  }

  function refresh() {
    if (!alive) { polling = false; refreshAgain = false; return }
    if (polling) { refreshAgain = true; return }
    polling = true
    var seq = editSeq
    root.client.request("fans", { req: { cmd: "status" } }, function(ok, r) {
      if (!page) return
      page.polling = false
      page.polled = true
      if (ok && r && typeof r === "object" && Array.isArray(r.fans)) {
        page.fst = r
        page.statusError = ""
        // A status asked after the last edit landed shows its curves.
        if (seq === page.editSeq && !page.busy && page.queue.length === 0) { page.localCurves = null; page.localTuning = null }
      } else {
        page.fst = null
        page.statusError = Model.requestError(ok, r)
      }
      if (page.refreshAgain && page.alive) { page.refreshAgain = false; page.refresh() }
      else page.refreshAgain = false
    })
  }

  // Commands go out one at a time, in order, so a fast series of curve
  // edits lands in the order it was made. Each reply is followed by a
  // status refresh, which also resolves the editor's draft. Calibrate and
  // re-test reply at once too (omarchy-fand runs them on a thread and
  // reports progress in its status), so they take the same queue.
  //   {fand: req}            an omarchy-fand command, through the proxy
  //   {edit: fn}             a live edit of the profile: fn() builds its
  //                          changes when it goes out, from what was sent
  //                          before it (`localCurves`)
  property var queue: []
  property bool busy: false
  // The curve set the last curve edit sent, until a status asked after it
  // shows it: the next drag builds on it, not on an older status.
  property var localCurves: null
  property int editSeq: 0

  function send(req) {
    if (!alive) return
    queue = queue.concat([{ fand: req }])
    pump()
  }

  function sendEdit(build) {
    if (!alive) return
    queue = queue.concat([{ edit: build }])
    pump()
  }

  function pump() {
    if (busy || queue.length === 0) return
    var job = queue[0]
    queue = queue.slice(1)
    if (job.edit) {
      var changes = job.edit()
      if (!changes) { pump(); return }
      var target = editProfile
      if (target === "") return
      busy = true
      if (changes["fans.curves"]) localCurves = changes["fans.curves"]
      pendingFans = { profile: target, changes: changes }
      pendingTimer.restart()
      root.client.request("edit", { profile: target, changes: changes }, function(ok, r) {
        if (!page) return
        page.busy = false
        page.editSeq++
        // The copy a built-in forked into takes the next edits.
        if (ok && r && r.profile) {
          if (String(r.profile) !== page.activeName) page.forkedTo = String(r.profile)
          if (page.pendingFans) page.pendingFans = { profile: String(r.profile), changes: page.pendingFans.changes }
        } else {
          page.pendingFans = null
          page.localCurves = null
          page.localTuning = null
        }
        page.fansError = ""
        // The footer and per-key report, as for any live edit.
        page.root.requestDone(ok, r, Object.keys(changes))
        page.refresh()
        page.pump()
      })
      return
    }
    busy = true
    root.client.request("fans", { req: job.fand }, function(ok, r) {
      if (!page) return
      page.busy = false
      page.fansError = Model.requestError(ok, r)
      page.refresh()
      page.pump()
    })
  }

  // A curve tab: a live edit of the active profile (Fans.curveChoice), or
  // straight to omarchy-fand when the profile already sets that preset.
  function chooseCurve(value) {
    var c = Fans.curveChoice(value, curveState, editTune)
    if (!c) return
    if (c.fand) { send(c.fand); return }
    var changes = c.edit
    sendEdit(function() { return changes })
  }

  // A dragged curve: the whole running set with this curve in it, saved as
  // the profile's own (Fans.curveEdit), built when it goes out.
  function saveCurve(points) {
    var t = tab
    if (!t) return
    sendEdit(function() {
      if (!page.fst) return null
      return Fans.curveEdit(page.localCurves || page.fst.curves, t, points, page.localTuning || page.fst.tuning, page.curveState.kind === "own")
    })
  }

  // ---- smoothing ----
  // omarchy-fand's ramp rates and hysteresis for the running curve set
  // (its status `tuning`); a step shows at once (`localTuning`, until a
  // status asked after the last edit shows it) and goes out as a live edit
  // like a dragged point (Fans.tuningEdit): off a preset it saves the
  // running curves as the profile's own with the new smoothing, so on a
  // built-in it forks into Custom.
  property var localTuning: null
  readonly property var shownTuning: Fans.tuningOf(localTuning || (fansAlive ? fst.tuning : null))
  readonly property bool smoothEditable: fansAlive && !calibrating && !biosMode && shownTuning !== null
  // `key` one of Fans.TUNING_KEYS; `value` seconds for a rate, °C for the
  // hysteresis.
  // Steps made while an edit is out (a held stepper repeats) coalesce into
  // one queued edit, which sends the latest smoothing when it goes out.
  property bool smoothQueued: false
  function setSmoothing(key, value) {
    var t = Fans.withTuning(shownTuning, key, value)
    if (!t || !smoothEditable) return
    localTuning = t
    if (smoothQueued) return
    smoothQueued = true
    sendEdit(function() {
      page.smoothQueued = false
      if (!page.fst) return null
      return Fans.tuningEdit(page.localCurves || page.fst.curves, page.localTuning || t, page.curveState.kind === "own")
    })
  }
  // A rate's stepper moved one step (`dir` ±1) from the time it shows.
  function stepRate(key, dir) {
    if (!shownTuning) return
    var next = Fans.smoothStep(Fans.smoothSeconds(shownTuning[key]), dir, key)
    if (next !== null) setSmoothing(key, next)
  }

  function setBios(on) {
    send({ cmd: "mode", mode: on ? "auto" : "curve" })
  }

  function calibrate() {
    if (!confirmCalibrate) {
      confirmCalibrate = true
      confirmTimer.restart()
      return
    }
    confirmCalibrate = false
    send({ cmd: "calibrate" })
  }

  function retest(fanId) {
    send({ cmd: "retest", fans: [String(fanId)] })
  }

  Timer { id: confirmTimer; interval: 4000; onTriggered: page.confirmCalibrate = false }

  // Esc disarms Calibrate, then takes the curve editor's keyboard out of
  // a move or a selected point (CurveEditor.keyCancel), before it closes
  // the panel (Panel.qml).
  function cancel() {
    if (confirmCalibrate) {
      confirmCalibrate = false
      confirmTimer.stop()
      return true
    }
    return curveEditor.keyCancel()
  }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // Tab walks the page top to bottom: the curves (←/→ switch), the fan
  // picker over the chart (←/→ pick the fan whose curve the card shows),
  // the re-test buttons of PWM-deaf fans, the card's curve switch on a fan
  // with two curves, the curve's points, Sensors, Calibrate, the BIOS
  // switch.
  property int cursor: -1
  readonly property var focusables: [fandCard, presetTabs, fanPicker, retestStop, curveSwitch, curveEditor]
    .concat(smoothSection.keys([upStepper, downStepper, holdStepper]))
    .concat(sensorsSection.keys([]))
    .concat([calibrateButton, biosToggle])
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // The keyboard help ("?" on a focused control, Panel.toggleHelp): an
  // invisible mark at the top of a block carries the block's help prose;
  // lib/focus.js helpFor finds the nearest one above the control.
  component HelpMark: Item {
    id: mark
    property string text: ""
    property bool keyOpen: false
    readonly property bool isInfoTip: true
    readonly property bool helpStop: true
    width: parent ? parent.width : 1
    height: 1
    Controls.ToolTip {
      visible: mark.keyOpen && mark.text !== ""
      y: Style.space(6)
      delay: 0
      width: Math.min(implicitWidth, Style.space(340))
      contentItem: Text {
        textFormat: Text.PlainText
        text: mark.text
        wrapMode: Text.WordWrap
        color: Commons.Color.tooltip.text
        font.family: page.sans
        font.pixelSize: page.root.typeSmall
      }
      background: Rectangle {
        color: Commons.Color.tooltip.background
        border.width: 1
        border.color: Commons.Color.tooltip.border
      }
    }
  }

  // A hover tooltip in the page's style (sans, small).
  component Tip: Controls.ToolTip {
    id: tipRoot
    delay: 400
    width: Math.min(implicitWidth, Style.space(340))
    contentItem: Text {
      textFormat: Text.PlainText
      text: tipRoot.text
      wrapMode: Text.WordWrap
      color: Commons.Color.tooltip.text
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }

  // A visible "?" (dim, findable; fg on hover or while the keyboard holds
  // it open):
  // the curve's help on hover, and the tip the "?" / F1 key opens for the
  // card's controls (lib/focus.js helpFor finds it as the nearest above).
  component HelpGlyph: Item {
    id: glyph
    property string text: ""
    property bool keyOpen: false
    readonly property bool isInfoTip: true
    visible: text !== ""
    implicitWidth: glyphText.implicitWidth + Style.space(6)
    implicitHeight: glyphText.implicitHeight
    Text {
      id: glyphText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: "?"
      color: glyphHover.hovered || glyph.keyOpen ? page.fg : page.dim
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
      font.weight: Font.DemiBold
    }
    HoverHandler { id: glyphHover; margin: Style.space(4) }
    // Under the glyph, over the chart it explains (above, it would cover
    // the fan picker and the tabs).
    Tip {
      visible: (glyphHover.hovered || glyph.keyOpen) && glyph.text !== ""
      delay: glyph.keyOpen ? 0 : 250
      y: glyph.height + Style.space(8)
      x: Math.round((glyph.width - width) / 2)
      text: glyph.text
    }
  }

  // ---- header ----
  // No corner figure: the temperature that matters is the picked fan's,
  // labelled at its dot on the chart. A lost or critical sensor is the
  // Sensors summary's (urgent), a stalled fan its picker column's. The
  // caption is the curve actually running, the active profile and where
  // an edit goes, one line, in the CPU and GPU pages' words (Fans.caption):
  // "Cool curve · Perf active · edits save a copy as Custom", "Custom
  // curve · hand-edited · edits save to it", "BIOS control". The edit
  // notice sits in the subtitle as on the CPU and GPU pages: no box.
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.fans")
    caption: Fans.caption(page.fst, page.fansAlive, page.curveState, page.editView, page.captionWords)
  }

  // omarchy-fand away: the offline card's anatomy (the status poll is the
  // retry, every 2 s while the panel is open).
  OfflineCard {
    id: fandCard
    visible: page.alive && page.polled && !page.fansAlive
    copyCursor: page.focused === fandCard
    width: parent.width
    root: page.root
    reason: page.strings.t("offline.fand")
    command: Model.FAND_START
    retryText: (page.statusError !== "" ? page.statusError + " · " : "")
      + page.strings.t("offline.retry.plain").arg(2)
  }

  Text {
    visible: page.fansAlive && page.columns.length === 0
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.strings.t("fans.none")
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
  }

  // ---- the curves and the card ----
  // Everything here takes effect as it is touched, as a live edit of the
  // active profile. A tab picks the curve (Quiet … Full, then the
  // profile's own, named after it); in the card, the fan picker over the
  // chart picks the fan whose curve the chart shows.
  Column {
    id: curveBlock
    visible: page.fansAlive && (page.tab !== null || page.columns.length > 0)
    width: parent.width
    spacing: 0

    HelpMark {
      text: page.strings.t("fans.tabs.tip") + " " + page.curveHelp + " " + page.strings.t("fans.bios.info")
    }

    CurveTabs {
      id: presetTabs
      root: page.root
      hasCursor: page.focused === presetTabs
      options: Fans.curveOptions(page.fst, page.curveState, page.hasOwnCurve, Model.homeLabel(page.editProfile))
      // In BIOS mode no curve runs: no tab is selected.
      value: Fans.curveValue(page.curveState)
      enabled: page.fansAlive && !page.calibrating
      fill: page.root.wellFill
      tooltipText: page.strings.t("fans.tabs.tip")
      onChanged: function(v) { page.chooseCurve(v) }
    }

    Item {
      id: card
      width: parent.width
      height: cardColumn.implicitHeight + Style.space(14)

      Rectangle {
        anchors.fill: parent
        color: page.root.wellFill
        radius: presetTabs.radius
        topLeftRadius: presetTabs.firstSelected ? 0 : presetTabs.radius
      }

      Column {
        id: cardColumn
        y: Style.space(10)
        width: parent.width
        spacing: 0

        // ---- the fan picker: whose curve the chart shows ----
        // One plain readout per fan (name over rpm): the picked one's curve
        // is the chart's, its name in semibold fg with the tabs' selected
        // marker under it, and its readout adds the duty omarchy-fand
        // commands ("928 rpm · 43 %"); the rest are dim. Each column is as
        // wide as its readout, so the picked one's longer line has room.
        Item {
          id: pickerBlock
          visible: page.columns.length > 0
          x: Style.space(12)
          width: parent.width - Style.space(24)
          height: fanPicker.height

          HelpMark { text: page.strings.t("fans.fans.info") }

          Item {
            id: fanPicker
            width: parent.width
            height: pickerRow.height

            // One keyboard stop: ←/→ pick the fan (a fan without a curve
            // is skipped).
            readonly property bool keyEnabled: page.columns.some(function(c) { return c.hasCurve })
            function keyStep(dx) {
              var i = page.pickedIndex
              for (var j = i + (dx < 0 ? -1 : 1); j >= 0 && j < page.columns.length; j += (dx < 0 ? -1 : 1)) {
                if (page.columns[j].hasCurve) { page.pickFan(j); return }
              }
            }

            CursorRing {
              visible: page.focused === fanPicker
              baseRadius: Style.cornerRadius
              foreground: page.fg
              accent: page.accent
            }

            Row {
              id: pickerRow
              width: parent.width
              spacing: Style.space(18)

              Repeater {
                id: fanRepeater
                model: page.fansAlive ? page.columns : []

                Item {
                  id: fanCol
                  required property var modelData
                  required property int index
                  readonly property bool isPicked: index === page.pickedIndex
                  readonly property bool deaf: Fans.ignoresPwm(modelData)
                  readonly property bool retesting: Fans.retestRunning(page.fst, modelData.id)
                  readonly property bool hot: colMouse.containsMouse
                  readonly property bool lit: isPicked || hot

                  width: Math.max(fanName.implicitWidth, fanReadout.implicitWidth, deaf ? Style.space(84) : 0)
                  height: colStack.implicitHeight + Style.space(2)

                  MouseArea {
                    id: colMouse
                    x: -Style.space(4)
                    width: parent.width + Style.space(8)
                    height: parent.height
                    hoverEnabled: true
                    cursorShape: fanCol.modelData.hasCurve ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: page.pickFan(fanCol.index)
                  }
                  Tip {
                    visible: colMouse.containsMouse && text !== ""
                    text: Fans.fanTip(fanCol.modelData)
                  }

                  Column {
                    id: colStack
                    width: parent.width
                    spacing: Style.space(3)

                    Text {
                      id: fanName
                      textFormat: Text.PlainText
                      text: fanCol.modelData.name
                      color: fanCol.lit ? page.fg : page.dim
                      font.family: page.sans
                      font.pixelSize: page.root.typeSmall
                      font.weight: fanCol.isPicked ? Font.DemiBold : Font.Normal
                      // The selected marker, as under the selected curve tab
                      // (CurveTabs): the panel's one "this one" mark.
                      Rectangle {
                        visible: fanCol.isPicked
                        y: parent.height + Style.space(1)
                        width: parent.width
                        height: presetTabs.markHeight
                        radius: height / 2
                        color: page.accent
                      }
                    }
                    // "874 rpm", the picked fan "928 rpm · 43 %"; "off" at
                    // rest, "stalled" (urgent) when it should spin.
                    Segments {
                      id: fanReadout
                      root: page.root
                      size: page.root.typeBody
                      parts: Fans.pickerParts(fanCol.modelData, fanCol.isPicked && !page.biosMode)
                      numberColor: fanCol.lit ? page.fg : Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.78)
                    }
                    // What a fan's curves follow is its tooltip; only a
                    // fault takes a line.
                    Text {
                      visible: fanCol.deaf
                      width: parent.width
                      elide: Text.ElideRight
                      textFormat: Text.PlainText
                      text: "ignores PWM"
                      color: page.dim
                      font.family: page.sans
                      font.pixelSize: page.typeHint
                    }
                    // Fans that ignored PWM: check again on demand
                    // (omarchy-fand also does this at every start, e.g.
                    // after a BIOS change).
                    ActionButton {
                      visible: fanCol.deaf
                      primary: false
                      compact: true
                      // The panel's plain secondary button; the glyph only
                      // turns while the re-test runs.
                      iconText: fanCol.retesting ? "󰑓" : ""
                      iconSpinning: fanCol.retesting
                      text: fanCol.retesting ? Fans.calibrationText(page.fst) : page.strings.t("fans.retest")
                      tooltipText: page.strings.t("fans.retest.tip")
                      foreground: page.fg
                      accent: page.accent
                      fontFamily: page.sans
                      enabled: !page.calibrating
                      hasCursor: page.focused === retestStop && retestStop.deafIds[retestStop.keyAt] === String(fanCol.modelData.id)
                      onClicked: page.retest(fanCol.modelData.id)
                    }
                  }
                }
              }
            }
          }

          // The re-test buttons of the fans that ignored PWM, one keyboard
          // stop (←/→ between them, Enter re-tests). The columns are
          // rebuilt with every status, so the stop keeps fan ids, not
          // delegates.
          QtObject {
            id: retestStop
            readonly property bool visible: pickerBlock.visible && curveBlock.visible
            readonly property var deafIds: page.fansAlive
              ? page.columns.filter(function(r) { return Fans.ignoresPwm(r) }).map(function(r) { return String(r.id) })
              : []
            property int keyIndex: 0
            readonly property int keyAt: Focus.clamp(keyIndex, deafIds.length)
            readonly property bool keyEnabled: deafIds.length > 0 && !page.calibrating
            function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, deafIds.length, dx) }
            function keyActivate() { if (keyAt >= 0) page.retest(deafIds[keyAt]) }
          }
        }

        Item { visible: page.tab !== null; width: 1; height: Style.space(14) }

        // "Speed % by CPU temperature ?": what the chart plots (said once
        // here: the y axis is fan speed %) and the curve's help behind the
        // "?"; the live point is labelled at its dot on the chart. A role
        // with two curves names them in a small switch instead: "Speed %
        // by [CPU|GPU]".
        Item {
          visible: page.tab !== null
          x: Style.space(12)
          width: parent.width - Style.space(24)
          height: Math.max(Style.space(24), curveSwitch.visible ? curveSwitch.implicitHeight : 0)

          Row {
            id: ownerRow
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)
            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: Fans.headingAxis(page.fst, page.tab, curveSwitch.visible)
              color: page.fg
              font.family: page.sans
              font.pixelSize: page.root.typeSmall
            }
            Segmented {
              id: curveSwitch
              visible: page.sensorOptions.length > 1
              anchors.verticalCenter: parent.verticalCenter
              hasCursor: page.focused === curveSwitch
              options: page.sensorOptions
              value: page.tab ? page.tab.key : ""
              foreground: page.fg; accent: page.accent
              fontFamily: page.sans
              fontSize: Math.round(page.root.typeSmall * 0.92)
              onChanged: function(v) { page.pickSensor(v) }
              HoverHandler { id: switchHover }
              Tip {
                visible: switchHover.hovered && text !== ""
                text: page.followsText !== "" ? page.followsText + "." : ""
              }
            }
            // The curve's help: what a drag does here (it used to be a
            // line under the chart), what 0 % does, what the curve follows.
            HelpGlyph {
              anchors.verticalCenter: parent.verticalCenter
              text: page.curveHelp
            }
          }

        }

        Item { visible: page.tab !== null; width: 1; height: Style.space(8) }

        CurveEditor {
          id: curveEditor
          visible: page.tab !== null
          x: Style.space(4)
          width: parent.width - Style.space(22)
          height: Style.space(228)
          // The "Points" stop: ←/→ select, Enter moves (°C, then %), and
          // the readout over the point says which keys do what.
          hasCursor: page.focused === curveEditor
          keyWords: ({ select: page.strings.t("fans.curve.key.select"), temp: page.strings.t("fans.curve.key.temp"), duty: page.strings.t("fans.curve.key.duty") })
          points: page.tab ? page.tab.points : []
          currentTemp: page.tab ? Number((Fans.sensor(page.fst, page.tab.sensor) || {}).held) : NaN
          stopEnd: { var e = Fans.stopZoneEnd(page.tab ? page.tab.points : []); return e === null ? NaN : e }
          stopLabel: Fans.stopZoneLabel(page.fst, page.tab)
          // The live operating point's label at its dot, "48 °C → 43 %"
          // (none in BIOS mode: no curve is in force), its tooltip saying
          // it is the smoothed reading.
          liveParts: page.biosMode ? [] : Fans.liveParts(page.fst, page.tab, curveEditor.shown)
          liveTip: Fans.liveTip(page.fst, page.tab)
          // The curve is a data mark: neutral (the editor's default); the
          // handles are controls, in the accent.
          foreground: page.fg
          accent: page.accent
          labelColor: page.dim
          fontFamily: page.fontFamily
          sansFamily: page.sans
          handleFill: Qt.tint(Commons.Color.popups.background, page.root.wellFill)
          editable: page.fansAlive && !page.calibrating
          onEdited: function(points) { page.saveCurve(points) }
        }
      }
    }
  }

  // ---- smoothing ----
  // Closed: "up 3 s · down 20 s · hold 2 °C". Open: three steppers in the
  // Safety page's sentence style, plain words; "ramp" and "hysteresis"
  // only in the help (the "?" key, the steppers' tooltips). A step saves
  // like a dragged point (setSmoothing).
  component SmoothRow: Item {
    id: smoothRow
    property alias text: smoothWords.text
    default property alias control: smoothSlot.data
    width: parent ? parent.width : 0
    implicitHeight: Style.space(44)
    Text {
      id: smoothWords
      anchors.left: parent.left
      anchors.right: smoothSlot.left
      anchors.rightMargin: Style.space(12)
      anchors.verticalCenter: parent.verticalCenter
      elide: Text.ElideRight
      textFormat: Text.PlainText
      color: page.fg
      font.family: page.sans
      font.pixelSize: page.root.typeBody
    }
    Item {
      id: smoothSlot
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: childrenRect.width
      height: childrenRect.height
    }
  }

  Item {
    visible: page.fansAlive && page.shownTuning !== null
    width: parent.width
    height: smoothSection.height

    Section {
      id: smoothSection
      root: page.root
      width: parent.width
      name: page.strings.t("fans.smooth")
      summaryParts: Fans.smoothingParts(page.shownTuning)
      hasCursor: page.focused === smoothSection.header
      contentSpacing: 0

      HelpMark { text: page.strings.t("fans.smooth.info") }

      SmoothRow {
        text: page.strings.t("fans.smooth.up")
        Stepper {
          id: upStepper
          readonly property real seconds: page.shownTuning ? Fans.smoothSeconds(page.shownTuning.ramp_up) : NaN
          hasCursor: page.focused === upStepper
          enabled: page.smoothEditable
          valueWidth: Style.space(52)
          stripHeight: Style.space(28)
          value: Fans.smoothIndex(seconds, "ramp_up")
          valueText: Fans.secondsText(seconds)
          from: 0
          to: Fans.smoothSteps("ramp_up").length - 1
          tooltipText: page.shownTuning ? page.strings.t("fans.smooth.rate.tip").arg(Math.round(page.shownTuning.ramp_up * 10) / 10) : ""
          foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily; sansFamily: page.sans
          fontSize: page.root.typeSmall
          onChanged: function(v) { page.stepRate("ramp_up", v > value ? 1 : -1) }
        }
      }
      SmoothRow {
        text: page.strings.t("fans.smooth.down")
        Stepper {
          id: downStepper
          readonly property real seconds: page.shownTuning ? Fans.smoothSeconds(page.shownTuning.ramp_down) : NaN
          hasCursor: page.focused === downStepper
          enabled: page.smoothEditable
          valueWidth: Style.space(52)
          stripHeight: Style.space(28)
          value: Fans.smoothIndex(seconds, "ramp_down")
          valueText: Fans.secondsText(seconds)
          from: 0
          to: Fans.smoothSteps("ramp_down").length - 1
          tooltipText: page.shownTuning ? page.strings.t("fans.smooth.rate.tip").arg(Math.round(page.shownTuning.ramp_down * 10) / 10) : ""
          foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily; sansFamily: page.sans
          fontSize: page.root.typeSmall
          onChanged: function(v) { page.stepRate("ramp_down", v > value ? 1 : -1) }
        }
      }
      SmoothRow {
        text: page.strings.t("fans.smooth.hold")
        Stepper {
          id: holdStepper
          hasCursor: page.focused === holdStepper
          enabled: page.smoothEditable
          valueWidth: Style.space(52)
          stripHeight: Style.space(28)
          value: page.shownTuning ? Math.round(page.shownTuning.hysteresis) : 0
          valueText: value + " °C"
          from: Fans.TUNING_BOUNDS.hysteresis[0]
          to: Fans.TUNING_BOUNDS.hysteresis[1]
          tooltipText: page.strings.t("fans.smooth.hold.tip").arg(value)
          foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily; sansFamily: page.sans
          fontSize: page.root.typeSmall
          onChanged: function(v) { page.setSmoothing("hysteresis", v) }
        }
      }
    }
  }

  // ---- sensors ----
  // Closed: the hottest reading (or one in trouble). Open: every sensor,
  // omarchy-fand's (the curve inputs) and the board's, two to a row.
  Item {
    visible: page.fansAlive
    width: parent.width
    height: sensorsSection.height

    Section {
      id: sensorsSection
      root: page.root
      width: parent.width
      name: page.strings.t("fans.sensors")
      summaryParts: Fans.sensorSummary(page.sensorList)
      info: page.strings.t("fans.sensors.info")
      hasCursor: page.focused === sensorsSection.header

      Grid {
        id: sensorGrid
        width: parent.width
        columns: 2
        columnSpacing: Style.space(24)
        rowSpacing: Style.space(8)
        Repeater {
          model: page.sensorList
          Item {
            id: sensorCell
            required property var modelData
            width: (sensorGrid.width - sensorGrid.columnSpacing) / 2
            height: Math.max(sensorName.implicitHeight, sensorValue.implicitHeight)
            Text {
              id: sensorName
              anchors.left: parent.left
              anchors.baseline: sensorValue.baseline
              textFormat: Text.PlainText
              text: sensorCell.modelData.label
              color: page.fg
              font.family: page.sans
              font.pixelSize: page.root.typeSmall
            }
            Text {
              anchors.left: sensorName.right
              anchors.leftMargin: Style.space(6)
              anchors.baseline: sensorValue.baseline
              visible: sensorCell.modelData.board
              textFormat: Text.PlainText
              text: page.strings.t("fans.sensors.board").toLowerCase()
              color: page.root.dim2
              font.family: page.sans
              font.pixelSize: page.typeHint
            }
            Segments {
              id: sensorValue
              root: page.root
              anchors.right: parent.right
              size: page.root.typeSmall
              parts: sensorCell.modelData.lost ? [["lost", "u"]]
                : isFinite(sensorCell.modelData.temp) ? [[String(Math.round(sensorCell.modelData.temp)), sensorCell.modelData.urgent ? "u" : "n"], ["°C", sensorCell.modelData.urgent ? "u" : "w"]]
                : [["—", "w"]]
            }
            HoverHandler { id: sensorHover }
            Tip {
              visible: sensorHover.hovered && text !== ""
              text: sensorCell.modelData.tip || ""
            }
          }
        }
      }
    }
  }

  // ---- calibrate, and the BIOS hand-over ----
  Item {
    visible: page.fansAlive
    width: parent.width
    height: Style.space(48)
    // The hairline sits in the gap above (the Section draws none below it).

    Rectangle {
      visible: !sensorsSection.expanded
      y: -page.spacing
      width: parent.width
      height: 1
      color: page.root.lineColor
    }
    HelpMark {
      y: -page.spacing
      text: page.strings.t("fans.calibrate.tip") + ". " + page.strings.t("fans.bios.info")
    }

    ActionButton {
      id: calibrateButton
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      // The panel's one outlined neutral button (as Add a rule, Stop):
      // no idle glyph, no colour of its own; the confirm step is words,
      // the glyph only turns while omarchy-fand measures.
      primary: false
      hasCursor: page.focused === calibrateButton
      iconText: page.calibrating ? "󰑓" : ""
      iconSpinning: page.calibrating
      text: page.calibrating
        ? Fans.calibrationText(page.fst)
        : page.strings.t(page.confirmCalibrate ? "fans.calibrate.confirm" : "fans.calibrate")
      tooltipText: page.strings.t("fans.calibrate.tip")
      foreground: page.fg
      accent: page.accent
      fontFamily: page.sans
      fontSize: page.root.typeSmall
      enabled: !page.calibrating
      onClicked: page.calibrate()
    }

    // The alternative to every curve: the BIOS runs the fans on its
    // own curve (then no tab is selected and the caption says so).
    Toggle {
      id: biosToggle
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === biosToggle
      label: page.strings.t("fans.bios")
      checked: page.biosMode
      enabled: page.fansAlive && !page.calibrating
      foreground: page.fg; accent: page.accent
      fontFamily: page.sans
      fontSize: page.root.typeSmall
      onToggled: function(on) { page.setBios(on) }
    }
  }

  // omarchy-fand's own word: a rejected fan command, or its status message
  // (daemon errors and messages are the footer line in Panel.qml).
  Text {
    readonly property string msg: page.fansError !== "" ? page.fansError
      : (page.fansAlive ? Fans.plain(page.fst.message || "") : "")
    visible: msg !== ""
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: msg
    color: page.fansError !== "" || msg.indexOf("failed") >= 0 ? page.urgent : page.dim
    font.family: page.sans
    font.pixelSize: page.typeHint
  }
}
