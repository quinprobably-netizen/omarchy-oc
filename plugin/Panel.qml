pragma ComponentBehavior: Bound
import QtQuick
import qs.Ui as Ui
import Quickshell
import Quickshell.Hyprland
import qs.Commons as Commons
import "Model.js" as Model
import "lib/focus.js" as Focus
import "lib/test.js" as T
import "lib/blockfont.js" as BlockFont
import "lib/qathode"
import "components"

// Overclock in Phosphor: a dyno for the omarchy-ocd tuning daemon.
//
// Talks to the daemon over its control socket (Client.qml, one connection
// for every monitor's copy), never through a CLI.
//
// The panel (380 px, lib/qathode) opens on the glance: the running profile
// in block letters with the CPU and GPU temperatures and a still strip
// (the CPU against its temperature limit), the dyno trace (package power,
// the last two minutes), then at most three attention rows, worst first
// (Model.glanceView). Under it, while they apply, the daemon's alert with
// Clear, the Keep/Revert window and the staged edits with Apply: they sit
// above the page, so they are never scrolled away. Then the tabs
// (PROFILES CPU GPU MEMORY FANS TEST RULES) and the page, which scrolls.
// The key line is always at the foot. With no daemon, NO CARRIER replaces
// all of it, with the command that starts it.
//
// The body is built only while the card is on screen (a Loader on
// panel.visible): closed, the panel holds no page, no timer and no
// animation; the bar widget alone follows the status.
//
//   left click    open the panel (Keep/Revert for pending settings is in it)
//   right click   the next favourite profile; one that needs a second
//                 click (Model.rowAction "arm") opens Profiles with that
//                 row armed instead
//
// Keys (the Phosphor vocabulary): Tab and Shift+Tab move between bar
// panels. ↑/↓ move the cursor through the bars' buttons and the page's
// controls (a list under the cursor walks its rows first). ←/→ adjust the
// control under the cursor when it takes them, else change the tab; 1–7
// jump to a tab. Enter acts on the cursor, or keeps a pending profile when
// there is none. ? (or F1) opens the help of the cursor's section. Esc
// lets go of the help, then of what a page has open, then of the cursor,
// then goes back to the page that opened this one, then closes.
//
// What pages read here (besides status and the edit plumbing):
//   type     sansFamily, fontFamily (both the bar's mono), typeBody /
//            typeSmall (the shell's sizes)
//   colour   the Phosphor roles (lib/qathode Phos) under the names pages
//            already use: fg (ink), dim (inkDim), accent (phosphor),
//            urgent (fault), attention (warn), dataColor, lineColor
//            (track), wellFill / restFill (none: one layer), hoverFill
//   pages    page, openPage(name, args), showPage(name), back(),
//            backText, pageArgs, ensureVisible(item)
Ui.Panel {
  id: root

  moduleName: "qqq.oc"
  ipcTarget: "qqq.oc"
  manageIpc: false

  readonly property string socketPath: String(setting("socketPath", "/run/omarchy-oc/control.sock"))
  readonly property string barMode: String(setting("barMode", "Temps"))
  readonly property string favourites: String(setting("favourites", "eco,balanced,performance"))

  Commons.Translations { id: catalog; directory: Qt.resolvedUrl("i18n") }
  readonly property var strings: catalog
  function t(key) { return catalog.t(key) }

  readonly property var client: Client
  Component.onCompleted: Client.setPath(root.socketPath)
  onSocketPathChanged: Client.setPath(root.socketPath)

  // A non-null status is always from the live connection (the singleton client
  // drops it on disconnect). Derived values guard on `status` itself, never on
  // `alive`: two bindings on the same change are not updated in a fixed
  // order, so `alive` can still read true while `status` is already null.
  readonly property var status: Client.status
  readonly property bool alive: Client.alive
  readonly property var pending: status && status.pending ? status.pending : null
  readonly property string alert: status && status.alert ? String(status.alert) : ""
  readonly property string active: Client.active
  // The status with the profile that runs now, or is being opened: until a
  // second after a switch it names the one before (Client.target). What a
  // click on a profile does goes by this.
  function statusNow() { return status ? Object.assign({}, status, { active: Client.opening || Client.target }) : null }
  readonly property var stockGpuW: Client.stockGpuW

  // ---- the glance and the bar (Model.glanceView, Model.barStrip) -----------

  readonly property var glance: status ? Model.glanceView(status, catalog.t, catalog.tn, T.memVerdict(status)) : null
  readonly property string barLevel: glance ? Model.glanceLevel(glance.alerts) : ""
  readonly property var strip: Model.barStrip(status, alive, barLevel)

  // ---- pages (Model.js: PAGES, navigate) -------------------------------------
  //
  // `page` is the shown page's key (home, cpu, gpu, memory, fans, test,
  // safety); `pageFrom` the page that opened it ("" otherwise), the
  // one-deep back stack. Write them through openPage / showPage / back.
  property string page: "home"
  property string pageFrom: ""
  // What the opener passed to openPage (a test kind, a row to arm); null
  // after any other navigation. A page reads it when it loads.
  property var pageArgs: null
  readonly property string backPage: Model.backTarget(page, pageFrom)
  readonly property string backText: backPage !== "" ? catalog.t("nav.back").arg(pageLabel(backPage)) : ""

  // A page's name as shown: "Memory", "Rules".
  function pageLabel(key) {
    var k = Model.pageKey(key)
    return catalog.t("rail." + k, Model.pageEntry(k).label)
  }

  // ---- edit plumbing (singleton Client: shared across all monitors) ---------

  readonly property var staged: Client.staged
  readonly property var liveChanges: Client.liveChanges
  readonly property var inflightChanges: Client.inflightChanges
  readonly property var appliedChanges: Client.appliedChanges
  readonly property string error: Client.error
  readonly property var keyErrors: Client.keyErrors

  // A page's text field has the keyboard (the Rules page's Find field):
  // the key catcher stands aside so every key reaches the field. Cleared
  // whenever the page changes or the panel opens.
  property bool textEditing: false
  onPageChanged: { textEditing = false; hideHelp() }
  function restoreKeys() { keyCatcher.forceActiveFocus() }

  // ---- Phosphor roles under the names the pages use ---------------------
  readonly property color fg: Phos.ink
  readonly property color accent: Phos.phosphor
  readonly property color urgent: Phos.fault
  readonly property color attention: Phos.warn
  readonly property color dim: Phos.inkDim
  readonly property color dim2: Phos.mix(Phos.inkDim, Phos.ground, 0.25)
  readonly property string fontFamily: Commons.Style.font.family
  readonly property string sansFamily: fontFamily
  readonly property int typeBody: Commons.Style.font.body
  readonly property int typeSmall: Commons.Style.font.bodySmall

  readonly property color restFill: "transparent"
  readonly property color hoverFill: Phos.mix(Phos.surface, Phos.ink, 0.07)
  readonly property real pressScale: 1
  readonly property color wellFill: "transparent"
  readonly property color lineColor: Phos.track

  // The one grid for label · bar · value rows, at the 406 px column.
  readonly property real labelWidth: Commons.Style.space(96)
  readonly property real wellBleed: 0

  // Data marks: ink mixed toward the ground, opaque.
  readonly property color dataColor: Phos.mix(Phos.ground, Phos.ink, 0.55)
  readonly property color okColor: Phos.ok

  // An error stays in the result line under the bars until the next
  // request. A daemon message ("Applied Perf", Model.daemonMessage) shows
  // in the same line for `toastMs`, only while the panel is open; a page
  // change or closing drops it.
  readonly property int toastMs: 4000
  property string recentMessage: ""
  property string _lastMessage: ""
  readonly property string footerText: error
  readonly property string toastText: error !== "" ? "" : Model.daemonMessage(status, recentMessage)
  function dropToast() { recentMessage = "" }

  function liveEdit(key, value) { return Client.liveEdit(key, value) }

  onStatusChanged: {
    if (!status) return
    var m = String(status.message || "")
    if (m === _lastMessage) return
    _lastMessage = m
    if (opened) recentMessage = m
  }

  function stageEdit(key, value) { Client.stageEdit(key, value) }
  function unstageEdit(key) { Client.unstageEdit(key) }
  function edit(key, value) { return Client.edit(key, value) }
  function applyStaged() { Client.applyStaged() }
  function discardStaged() { Client.discardStaged() }
  function keep() { Client.keep() }
  function revert() { Client.revert() }
  function clearAlert() { Client.clearAlert() }
  function applyProfile(name) { Client.applyProfile(name) }
  function deleteProfile(name) { Client.deleteProfile(name) }

  // Every page change goes through here: `how` is Model.navigate's
  // ("open", "jump", "back"). The page scrolls back to the top and the
  // cursor drops.
  function navigateTo(name, how, args) {
    var s = Model.navigate({ page: page, from: pageFrom }, name, how)
    if (s.page !== page) dropToast()
    barFocus = ""
    if (scroller) scroller.contentY = 0
    pageArgs = args === undefined ? null : args
    pageFrom = s.from
    page = s.page
  }
  function openPage(name, args) { navigateTo(name, "open", args) }
  function showPage(name) { navigateTo(name, "jump") }
  function back() { navigateTo("", "back") }

  // ---- the body's parts, while it is built ---------------------------------
  readonly property var bodyItem: bodyLoader.item
  // The shell's card (tests/realshell-check.sh reads its state).
  readonly property alias card: panel
  readonly property var scroller: bodyItem ? bodyItem.scroller : null
  readonly property var pageLoader: bodyItem ? bodyItem.pageLoader : null
  readonly property var currentPage: pageLoader ? pageLoader.item : null
  readonly property var tabs: bodyItem ? bodyItem.tabs : null

  // ---- multi-monitor IPC -------------------------------------------------

  // The output this copy's bar is on. Every bar builds its own copy of the
  // widget, one per monitor. `testScreenName` places copies in tests.
  property string testScreenName: ""
  readonly property string screenName: testScreenName !== "" ? testScreenName
    : (QsWindow.window && QsWindow.window.screen ? String(QsWindow.window.screen.name || "") : "")

  // The copy IPC should act on: the open one, else the one on the monitor
  // Hyprland has focused, else this one.
  function ipcCopy() {
    var copies = bar && typeof bar.moduleWidgets === "function" ? bar.moduleWidgets(moduleName) : []
    var focused = Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name || "") : ""
    return Model.pickIpcCopy(copies, focused) || root
  }

  // A page for the page IPC targets (qqq.oc.test, qqq.oc.auto): the IPC
  // copy opened on that page, which builds it. null if it did not load.
  function ipcPage(pageKey) {
    var c = ipcCopy()
    if (Model.pageKey(c.page) !== Model.pageKey(pageKey)) c.showPage(pageKey)
    if (!c.opened) c.open()
    var p = c.currentPage
    return p && Model.pageKey(c.page) === Model.pageKey(pageKey) ? p : null
  }

  readonly property alias ipc: ipcHandler

  Commons.ShellIpc {
    id: ipcHandler
    target: "qqq.oc"
    function open(): void { root.ipcCopy().open() }
    function close(): void { root.ipcCopy().close() }
    function toggle(): void { root.ipcCopy().toggle() }
    // omarchy-shell qqq.oc page <name>: home|overview|profiles, cpu, gpu,
    // memory, fans, test, safety|auto|rules.
    function page(name: string): void { var c = root.ipcCopy(); c.showPage(name); c.open() }
    function keep(): void { root.ipcCopy().keep() }
    function revert(): void { root.ipcCopy().revert() }
    // A safe live edit from a script: omarchy-shell qqq.oc live cpu.epp power
    function live(key: string, value: string): void { root.ipcCopy().liveEdit(key, value) }
    // The route a page control takes: omarchy-shell qqq.oc edit smu.co_all -5
    function edit(key: string, value: string): void { root.ipcCopy().edit(key, Model.ipcValue(value)) }
  }

  // The Test page's scripting hook; it opens the panel on Test:
  //   omarchy-shell qqq.oc.test start cpu 2     a 2-minute all-core CPU test
  //   omarchy-shell qqq.oc.test start cpu-per-core 10   10 minutes per core
  //   omarchy-shell qqq.oc.test stop
  //   omarchy-shell qqq.oc.test set             stage the suggested CO value
  Commons.ShellIpc {
    target: "qqq.oc.test"
    function start(kind: string, minutes: string): string {
      var seconds = Math.round(Number(minutes) * 60)
      if (T.KINDS.indexOf(kind) < 0) return "error: the test must be cpu, cpu-per-core, gpu or mem"
      if (minutes !== "" && !(seconds > 0 && isFinite(seconds))) return "error: the minutes must be a number above 0"
      var p = root.ipcPage("test")
      if (!p) return "error: test page not open"
      if (kind === "cpu-per-core") p.coreSeconds = String(seconds || T.DEFAULT_CORE_SECONDS)
      else p.seconds = String(seconds || T.DEFAULT_SECONDS)
      var err = p.start(kind)
      return err !== "" ? "error: " + err : "ok"
    }
    function stop(): string {
      var p = root.ipcPage("test")
      if (!p) return "error: test page not open"
      var err = p.stop()
      return err !== "" ? "error: " + err : "ok"
    }
    function set(): void {
      var p = root.ipcPage("test")
      if (p) p.applySuggestion()
    }
  }

  // The Rules page's: omarchy-shell qqq.oc.auto pick 0 | add
  Commons.ShellIpc {
    target: "qqq.oc.auto"
    function pick(index: int): void {
      var p = root.ipcPage("safety")
      if (!p) return
      p.openSection("automation")
      p.pickingIndex = index
    }
    function add(): void {
      var p = root.ipcPage("safety")
      if (p) p.openAdd()
    }
  }

  // Glance first: every opening starts on the headline and Profiles with
  // no cursor (a page asked for by IPC or the bar's right click is set
  // after the open, so it stands).
  onOpenedChanged: {
    hideHelp()
    textEditing = false
    barFocus = ""
    staleEnter = false
    if (!opened) {
      dropToast()
      page = "home"
      pageFrom = ""
      pageArgs = null
    }
  }

  // ---- keyboard ----------------------------------------------------------
  //
  // The page's own cursor (lib/focus.js): each page keeps `cursor` (−1:
  // none) over its `focusables`. The bars' buttons above the page (alert
  // Clear, Keep/Revert, Discard/Apply) come first in the ring. The cursor
  // there names its button (barFocus, one of barKeys()), never a position:
  // the list is rebuilt whenever a bar comes or goes, and an index would
  // slide onto another button (Revert became Apply when the Keep window
  // ran out). When the button under the cursor goes away the cursor drops
  // and the next Enter does nothing (staleEnter), so a press meant for it
  // never falls through to Keep.
  property string barFocus: ""
  property bool staleEnter: false
  readonly property var barKeyList: barKeys()
  readonly property int barCursor: barKeyList.indexOf(barFocus)
  onBarKeyListChanged: {
    if (barFocus === "" || Model.barFocusAfter(barFocus, barKeyList) !== "") return
    barFocus = ""
    staleEnter = true
  }
  function barKeys() {
    var b = bodyItem
    if (!b) return []
    var k = []
    if (b.alertBar.shown) k.push("clear")
    if (b.pendingBar.shown) k.push("keep")
    if (b.pendingBar.shown && !b.pendingBar.confirming) k.push("revert")
    if (b.stageBar.shown) k.push("discard", "apply")
    return k
  }
  readonly property string barCursorKey: Model.barFocusAfter(barFocus, barKeyList)
  function pressBar(key) {
    if (key === "clear") clearAlert()
    else if (key === "keep") keepFromPanel()
    else if (key === "revert") revert()
    else if (key === "discard") discardStaged()
    else if (key === "apply") applyStaged()
  }

  // ↑/↓ (and a text field's Tab): the bars' buttons, then the page's
  // controls, wrapping round to the bars.
  function moveCursor(direction) {
    var p = currentPage
    var keys = barKeys()
    var pageItems = p && p.focusables ? p.focusables : []
    var d = direction < 0 ? -1 : 1
    var cur = p && typeof p.cursor === "number" ? p.cursor : -1
    if (barCursorKey !== "") {
      barFocus = Model.barFocusStep(barFocus, keys, d)
      if (barFocus !== "") return
      if (p && typeof p.tabRequested === "function") { p.cursor = -1; p.tabRequested(d) }
      return
    }
    if (cur < 0 && d > 0 && keys.length > 0) { barFocus = keys[0]; return }
    var nxt = Focus.next(pageItems, cur, d)
    var wrapped = nxt < 0 || (cur >= 0 && (d > 0 ? nxt <= cur : nxt >= cur))
    if (keys.length > 0 && wrapped) {
      clearPageCursor()
      barFocus = keys[d > 0 ? 0 : keys.length - 1]
      return
    }
    if (p && typeof p.tabRequested === "function") p.tabRequested(d)
  }
  function tabKey(direction) {
    moveCursor(direction)
    Qt.callLater(revealCursor)
  }

  function pageHasCursor() {
    var p = currentPage
    return !!p && typeof p.cursor === "number" && p.cursor >= 0
  }
  readonly property bool cursorActive: barCursor >= 0 || pageHasCursor()
  function clearPageCursor() {
    barFocus = ""
    var p = currentPage
    if (p && typeof p.cursor === "number") p.cursor = -1
  }
  // Whether the control under the cursor takes ←/→ itself (a slider, a
  // segment row, a list): then the arrows adjust it, else they change tab.
  function focusedTakesArrows() {
    var p = currentPage
    var f = p && pageHasCursor() ? p.focused : null
    return !!f && typeof f.keyStep === "function"
  }

  // The page scrolls; wheel notches over a slider go to the page.
  readonly property bool scrollable: scroller ? scroller.interactive : false

  // The first plain notch a slider passes on to the page says, once a
  // session, that Shift+wheel adjusts a slider (in the result line).
  property bool wheelHintShown: false
  property bool wheelHintOn: false
  function wheelPassed() {
    if (wheelHintShown) return
    wheelHintShown = true
    wheelHintOn = true
  }

  // Scroll so `item` (a focused control, an opened Section) is in view.
  function ensureVisible(item) {
    if (!item || !scroller || !scroller.interactive) return
    var pt = item.mapToItem(scroller.contentItem, 0, 0)
    var pad = Commons.Style.space(12)
    var top = pt.y - pad
    var bottom = pt.y + item.height + pad
    if (top < scroller.contentY) scroller.contentY = Math.max(0, top)
    else if (bottom > scroller.contentY + scroller.height)
      scroller.contentY = Math.max(0, Math.min(scroller.contentHeight - scroller.height, top, bottom - scroller.height))
  }
  // The control under the cursor, of a list the row the cursor is on.
  function revealCursor() {
    var f = barCursor < 0 && currentPage ? currentPage.focused : null
    if (f) ensureVisible(typeof f.keyItem === "function" ? f.keyItem() : f)
  }

  // "?" (or F1) holds open the InfoTip nearest above the focused control
  // (lib/focus.js helpFor); again, Esc, or a cursor move lets go.
  property var helpTip: null
  function toggleHelp() {
    if (helpTip) { hideHelp(); return }
    var p = currentPage
    var f = p ? p.focused : null
    if (!f) return
    var tip = Focus.helpFor(p, f, function(it) {
      if (!it || typeof it.mapToItem !== "function") return null
      var pt = it.mapToItem(p, 0, 0)
      return { y: pt.y, height: Number(it.height) || 0 }
    })
    if (!tip) return
    tip.keyOpen = true
    helpTip = tip
    ensureVisible(tip)
  }
  function hideHelp() {
    if (helpTip) helpTip.keyOpen = false
    helpTip = null
  }
  readonly property var focusedControl: currentPage && currentPage.focused !== undefined ? currentPage.focused : null
  onFocusedControlChanged: hideHelp()
  onBarCursorChanged: hideHelp()

  // Keep from the panel (Enter, a click on Keep) waits until the Keep
  // window has been on screen for Model.KEEP_GUARD_MS: the press that
  // applied a change must not also keep it before anyone saw the machine
  // survive it. The IPC `keep` is a command of its own and does not wait.
  // Any change of the profile on trial starts the window over, and the
  // wait with it, from when the change goes out.
  // `clock` (ms) is for tests; pendingSince is when this window appeared.
  property var clock: null
  function nowMs() { return typeof clock === "function" ? clock() : Date.now() }
  readonly property string pendingId: pending ? Model.pendingKey(status) + "\n" + Client.windowsOpened : ""
  property real pendingSince: 0
  onPendingIdChanged: pendingSince = pendingId !== "" ? nowMs() : 0
  function keepFromPanel() {
    if (!pending || Client.switchesOut > 0 || !Model.keepAllowed(pendingSince, nowMs())) return false
    keep()
    return true
  }

  // Enter acts on the cursor; with no cursor it keeps a pending profile
  // (never behind a focused control's back, and not right after the
  // button under the cursor went away). NO CARRIER: copy the start command.
  function enterKey() {
    if (!alive) { if (bodyItem && bodyItem.noCarrier) bodyItem.noCarrier.fix(); return }
    if (staleEnter) { staleEnter = false; return }
    if (barCursorKey !== "") pressBar(barCursorKey)
    else if (pageHasCursor() && typeof currentPage.activate === "function") currentPage.activate()
    else if (pending) keepFromPanel()
  }

  // Esc steps back one level: the help, what the page has open (an armed
  // row, a picker: a page's cancel()), the cursor, the page that opened
  // this one, then the panel.
  function escapeKey() {
    staleEnter = false
    if (helpTip) { hideHelp(); return }
    var p = currentPage
    if (p && typeof p.cancel === "function" && p.cancel()) return
    if (cursorActive) { clearPageCursor(); return }
    if (backPage !== "") { back(); return }
    close()
  }

  // The key line (lib/qathode KeyLine), five pairs at most.
  readonly property var keyLineKeys: {
    var tt = catalog.t
    if (!alive) return [["tab", tt("keys.panels")], ["⏎", tt("keys.copy")], ["esc", tt("keys.close")]]
    if (textEditing) return [["tab", tt("keys.next")], ["⏎", tt("keys.add")], ["esc", tt("keys.cancel")]]
    var escWord = cursorActive || backPage !== "" ? tt("keys.back") : tt("keys.close")
    if (cursorActive) {
      return focusedTakesArrows()
        ? [["tab", tt("keys.panels")], ["↑↓", tt("keys.move")], ["←→", tt("keys.adjust")], ["⏎", tt("keys.act")], ["esc", escWord]]
        : [["tab", tt("keys.panels")], ["↑↓", tt("keys.move")], ["←→", tt("keys.page")], ["⏎", tt("keys.act")], ["esc", escWord]]
    }
    return [["tab", tt("keys.panels")], ["←→", tt("keys.page")], ["↑↓", tt("keys.move")],
      ["⏎", pending ? tt("keys.keep") : tt("keys.act")], ["esc", escWord]]
  }

  // ---- bar ---------------------------------------------------------------

  readonly property string barText: Model.barLabel(status, alive, barMode)
  implicitWidth: barButton.implicitWidth
  implicitHeight: barButton.implicitHeight

  function barPressed(b) {
    // A left click never commits a pending overclock: it opens the panel,
    // where Keep and Revert sit above the page (Enter keeps).
    // A right click cycles the favourites, but one that needs a second
    // click (Model.rowAction "arm": a limit only a reboot undoes) is not
    // applied from the bar: the panel opens on Profiles with that row
    // armed, beside its warning.
    if (b === Qt.RightButton) {
      var next = Model.barRightClick(root.statusNow(), root.favourites)
      if (next.action === "apply") root.applyProfile(next.name)
      else if (next.action === "arm") {
        if (!root.opened) root.open()
        root.navigateTo("home", "jump", { arm: next.name })
      }
    }
    else if (root.pending && !root.opened) root.open()
    else root.toggle()
  }

  BarStrip {
    id: barButton
    anchors.fill: parent
    bar: root.bar
    text: root.barText
    strip: root.strip
    tooltipText: Model.tooltip(root.status, root.alive, root.favourites)
    onPressed: function(b) { root.barPressed(b) }
  }

  // ---- panel -------------------------------------------------------------

  Ui.KeyboardPanel {
    id: panel
    anchorItem: barButton
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    // 460, not the kit's 380: the CPU and GPU limit rows (label, slider,
    // figure, unit, stock note), the fan curve editor and the per-core
    // grid were laid out for a ~440 px page and do not fit 326 px without
    // losing a column. 460 gives the content 406 px.
    contentWidth: panel.fittedContentWidth(Commons.Style.space(460))
    // Height follows the glance and the page, up to the page's cap; a
    // longer page scrolls inside.
    contentHeight: panel.fittedContentHeight(bodyLoader.item ? bodyLoader.item.implicitHeight : Commons.Style.space(120))

    Ui.PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.textEditing
      onTabRequested: function(direction) { root.switchPanel(direction < 0 ? -1 : 1) }
      onMoveRequested: function(dx, dy) {
        if (!root.alive) return
        root.staleEnter = false
        var p = root.currentPage
        if (dy !== 0) {
          // A list under the cursor (Profiles) walks its rows first.
          if (root.pageHasCursor() && typeof p.stepFocusedVertical === "function" && p.stepFocusedVertical(dy)) {
            Qt.callLater(root.revealCursor)
            return
          }
          root.moveCursor(dy)
          Qt.callLater(root.revealCursor)
          return
        }
        if (root.barCursorKey !== "") {
          root.barFocus = Model.barFocusClamp(root.barFocus, root.barKeyList, dx)
          return
        }
        if (root.focusedTakesArrows()) {
          p.stepFocused(dx)
          Qt.callLater(root.revealCursor)
          return
        }
        root.clearPageCursor()
        if (root.tabs) root.tabs.handleMove(dx)
      }
      onActivateRequested: root.enterKey()
      // A key held down repeats (in Omarchy after 250 ms). Enter and Space
      // count once a press: a repeat would answer the question the press
      // has just asked ("click again to delete") and flip a switch back.
      Keys.onReturnPressed: function(event) { event.accepted = event.isAutoRepeat }
      Keys.onEnterPressed: function(event) { event.accepted = event.isAutoRepeat }
      Keys.onSpacePressed: function(event) { event.accepted = event.isAutoRepeat }
      onCloseRequested: root.escapeKey()
      onTextKey: function(t, modifiers) {
        root.staleEnter = false
        if (t === "?") { root.toggleHelp(); return }
        if (root.alive && root.tabs) root.tabs.handleText(t)
      }
      Keys.onPressed: function(event) {
        if (event.accepted || root.textEditing || event.key !== Qt.Key_F1) return
        root.toggleHelp()
        event.accepted = true
      }

      Loader {
        id: bodyLoader
        width: parent.width
        height: parent.height
        active: panel.visible
        sourceComponent: bodyComponent
      }
    }
  }

  Component {
    id: bodyComponent

    PowerOn {
      id: power
      active: root.opened

      readonly property alias scroller: view
      readonly property alias pageLoader: loader
      readonly property alias tabs: tabRow
      readonly property alias alertBar: alertRow
      readonly property alias pendingBar: pendingRow
      readonly property alias stageBar: stageRow
      readonly property var noCarrier: carrier.item
      // The tallest the card gets before the page scrolls inside it.
      readonly property real maxHeight: Commons.Style.space(820)
      implicitHeight: Math.min(maxHeight, frame.implicitHeight)

      Frame {
        id: frame
        width: parent.width
        height: parent.height
        title: root.t("frame.title")
        padding: Commons.Style.spacing.lg

        Item {
          id: body
          width: parent.width
          height: parent.height
          implicitWidth: Commons.Style.space(200)
          implicitHeight: (root.alive
            ? head.implicitHeight + Commons.Style.spacing.lg + view.contentHeight
            : carrier.implicitHeight)
            + Commons.Style.spacing.lg + keys.implicitHeight

          Column {
            id: head
            visible: root.alive
            width: parent.width
            spacing: Commons.Style.spacing.sm

            Glance {
              id: glanceItem
              objectName: "ocGlance"
              width: head.width
              // As many block letters as fit left of the temperatures.
              readonly property int letters: Math.max(4, Math.floor((head.width - checkedWidth - Commons.Style.space(12)) / (cell * 4)))
              readonly property real cell: Commons.Style.font.body * 0.6
              readonly property real checkedWidth: Commons.Style.font.caption * 0.72 * checked.length
              headline: root.glance ? Model.headline(root.glance.name, letters) : ""
              alarm: root.glance ? root.glance.alarm || root.alert !== "" : false
              checked: Model.glanceTemps(root.status)
              alerts: root.glance ? root.glance.alerts : []
              calmText: root.glance && root.glance.calm !== "" ? root.glance.calm : root.t("glance.calm")
              moreText: root.t("glance.more")
              stripValue: root.strip.value
              stripState: root.strip.state
              working: root.strip.working
              live: root.opened
              onAlertClicked: function(a) { root.actOn(a) }
            }

            // The dyno: package power over the last two minutes.
            DynoTrace {
              width: head.width
              root: root
            }

            AlertBar {
              id: alertRow
              width: head.width
              cursorOn: root.barCursorKey === "clear" ? "clear" : ""
              root: root
              onClear: root.clearAlert()
            }
            PendingBar {
              id: pendingRow
              width: head.width
              cursorOn: root.barCursorKey === "keep" || root.barCursorKey === "revert" ? root.barCursorKey : ""
              root: root
              onKeep: root.keepFromPanel()
              onRevert: root.revert()
            }
            StageBar {
              id: stageRow
              width: head.width
              cursorOn: root.barCursorKey === "discard" || root.barCursorKey === "apply" ? root.barCursorKey : ""
              root: root
              onApply: root.applyStaged()
              onDiscard: root.discardStaged()
            }
            // What the last request did: an apply error in fault, else the
            // daemon's message for a while, else the once-a-session wheel
            // hint.
            Txt {
              id: resultLine
              objectName: "ocResult"
              visible: text !== ""
              width: head.width
              wrapMode: Text.Wrap
              maximumLineCount: 3
              font.pixelSize: Commons.Style.font.bodySmall
              text: root.footerText !== "" ? root.footerText
                : root.toastText !== "" ? root.toastText
                : root.wheelHintOn ? root.strings.t("slider.wheel.once") : ""
              color: root.error !== "" ? Phos.fault : root.toastText !== "" ? Phos.ink : Phos.inkDim
            }
            Timer {
              // The whole time for each message, also for one that comes
              // while another shows.
              readonly property string message: root.recentMessage
              onMessageChanged: if (running) restart()
              interval: root.toastMs
              running: root.opened && root.recentMessage !== ""
              onTriggered: root.recentMessage = ""
            }
            Timer {
              interval: 4000
              running: root.opened && root.wheelHintOn
              onTriggered: root.wheelHintOn = false
            }

            Item { width: 1; height: Commons.Style.spacing.xs }
            Rule { width: head.width }

            PageTabs {
              id: tabRow
              pages: Model.PAGES.map(function(p) { return p.key })
              labels: Model.PAGES.map(function(p) { return root.t("tab." + p.key) })
              numbered: false
              current: root.page
              onPicked: function(p) { root.showPage(p) }
            }
          }

          // The page scrolls inside; the view reaches `ringRoom` past the
          // column on either side so a cursor ring (3 px outside its
          // control) is not clipped.
          Flickable {
            id: view
            readonly property real ringRoom: Commons.Style.spacing.sm
            visible: root.alive
            x: -ringRoom
            y: head.height + Commons.Style.spacing.lg
            width: parent.width + 2 * ringRoom
            height: Math.max(0, parent.height - y - Commons.Style.spacing.lg - keys.height)
            contentWidth: width
            contentHeight: loader.item ? loader.item.implicitHeight : 0
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height + 1
            onContentHeightChanged: returnToBounds()

            Loader {
              id: loader
              // No page behind NO CARRIER.
              active: root.alive
              x: view.ringRoom
              width: view.width - 2 * view.ringRoom
              readonly property string src: Model.pageSource(root.page)
              // Also the first load: `src` changes from "" as this is built.
              onSrcChanged: setSource(Qt.resolvedUrl(src), { root: root })
            }
          }

          // A thin track-coloured scroll mark at the page's right edge.
          Rectangle {
            visible: view.visible && view.interactive
            x: parent.width + view.ringRoom
            y: view.y + view.visibleArea.yPosition * view.height
            width: 1
            height: Math.max(Commons.Style.space(16), view.visibleArea.heightRatio * view.height)
            color: Phos.inkDim
          }

          // Built only while the daemon is down: its static and canvas
          // cost nothing the rest of the time.
          Loader {
            id: carrier
            active: !root.alive
            width: parent.width
            sourceComponent: NoCarrier {
              objectName: "ocNoCarrier"
              width: carrier.width
              message: root.t("nocarrier.message").arg(root.socketPath) + " "
                + (Client.attempts > 0
                  ? root.strings.tn("offline.retry", Client.attempts).arg(Math.round(Model.RETRY_MS / 1000)).arg(Client.attempts)
                  : root.t("offline.retry.plain").arg(Math.round(Model.RETRY_MS / 1000)))
                + "\n$ " + Model.OCD_START
              actionText: copied ? root.t("offline.copied") : root.t("nocarrier.action")
              live: root.opened
              property bool copied: false
              onFix: {
                Quickshell.execDetached(["wl-copy", "--", Model.OCD_START])
                copied = true
              }
            }
          }

          KeyLine {
            id: keys
            objectName: "ocKeys"
            anchors.bottom: parent.bottom
            width: parent.width
            keys: root.keyLineKeys
          }
        }
      }
    }
  }

  // A glance row's action: the Test page on the test it names, else the
  // page it points at.
  function actOn(alert) {
    var a = alert && alert.action ? alert.action : null
    if (!a) return
    if (a.kind === "test") {
      var p = status ? Model.profileEntry(status, status.active) : null
      openPage("test", { kind: T.defaultKind(p ? p.tune : null) })
    }
    else if (a.kind === "memtest") openPage("test", { kind: "mem" })
    else if (a.door) openPage(a.door)
  }
}
