import QtQuick
import QtQuick.Controls as Controls
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "lib/focus.js" as Focus
import "lib/tokens.js" as Tokens
import "components"

// Overclock: bar widget + panel for the omarchy-ocd tuning daemon.
//
// Talks to the daemon over its control socket (Client.qml), never through
// a CLI. The panel is a rail on the left (Home, CPU, GPU, Fans; Safety at
// its foot) and one page on the right; pages live in pages/ and get this
// item as `root`. Memory and Test are sub-pages: a page opens one
// (root.openPage) and its header's back link returns (root.back).
//
//   left click    open the panel (Keep/Revert for pending settings is inside)
//   right click   cycle the favourite profiles
//
// In the panel: ↑/↓ walk the rail, Tab/Shift+Tab move inside a page,
// ←/→ adjust the control under the cursor, Enter keeps pending settings or
// activates that control, ? (or F1) opens the help of the section that
// control is in, Esc cancels what a page has open, else goes back from a
// sub-page, else closes.
//
// What pages read here (besides status and the edit plumbing):
//   type     sansFamily (titles, names, labels, prose), fontFamily (the
//            bar's mono: figures and values only), typeTitle / typeBody /
//            typeSmall (pixel sizes, scaled by the theme's [font] base-size)
//   colour   fg, dim, dim2, accent (state only), urgent (faults only),
//            dataColor (marks), wellFill (an open Section), lineColor
//            (hairlines), restFill / hoverFill (clickable surfaces)
//   pages    page (the shown page's key), openPage(name, args), showPage(name),
//            back(), backText ("‹ Home" on a sub-page, else ""), pageArgs
//            (what the opener passed), ensureVisible(item)
Panel {
  id: root

  moduleName: "qqq.oc"
  ipcTarget: "qqq.oc"
  manageIpc: false

  readonly property string socketPath: String(setting("socketPath", "/run/omarchy-oc/control.sock"))
  readonly property string barMode: String(setting("barMode", "Temps"))
  readonly property string favourites: String(setting("favourites", "eco,balanced,performance"))

  Commons.Translations { id: catalog; directory: Qt.resolvedUrl("i18n") }
  readonly property var strings: catalog

  Client { id: oc; path: root.socketPath }
  property alias client: oc

  // A non-null status is always from the live connection (the client drops
  // it on disconnect). Derived values guard on `status` itself, never on
  // `alive`: two bindings on the same change are not updated in a fixed
  // order, so `alive` can still read true while `status` is already null.
  readonly property var status: oc.status
  readonly property bool alive: oc.connected && oc.status !== null
  readonly property var pending: status && status.pending ? status.pending : null
  readonly property string alert: status && status.alert ? String(status.alert) : ""
  readonly property string active: Model.activeProfile(status)
  readonly property var stockGpuW: status && status.gpu ? status.gpu.stock_power_w : null

  // ---- pages (Model.js: PAGES, RAIL, navigate) -------------------------------
  //
  // `page` is the shown page's key (home, cpu, gpu, fans, safety, memory,
  // test); `pageFrom` the page a sub-page was opened from ("" otherwise),
  // the one-deep back stack. Write them through openPage / showPage /
  // back, never directly.
  property string page: "home"
  property string pageFrom: ""
  // What the opener passed to openPage (a test kind, a section to open);
  // null after any other navigation. A page reads it when it loads.
  property var pageArgs: null
  // The rail button lit: a sub-page lights the page it belongs to.
  readonly property string railPage: Model.railKey(page, pageFrom)
  // The sub-page's back link ("‹ Home"); "" on a rail page. PageHeader
  // shows it by default.
  readonly property string backPage: Model.backTarget(page, pageFrom)
  readonly property string backText: backPage !== "" ? strings.t("nav.back").arg(pageLabel(backPage)) : ""

  // A page's name as shown: the rail label for a rail page ("Home"), the
  // page title for a sub-page ("Memory").
  function pageLabel(key) {
    var k = Model.pageKey(key)
    return strings.t((Model.isRailPage(k) ? "rail." : "page.") + k, Model.pageEntry(k).label)
  }

  // The rail's keyboard cursor (an index into Model.RAIL), shown while
  // ↑/↓ drive it.
  property int railCursor: 0
  property bool cursorActive: false

  // ---- edit plumbing (safe keys live, risky keys staged) --------------------

  property var staged: Model.emptyStaged()
  property var liveChanges: ({})
  // Live batches sent but not yet reflected in a status (Model.addInflight):
  // a page that must not contradict a value the daemon is about to hold
  // (the GPU clock pair) reads these between liveChanges and the tune.
  property var inflightChanges: ({})
  property string error: ""
  property var lastReport: null

  // A page's text field has the keyboard (the Auto page's Find field):
  // the key catcher stands aside so every key reaches the field (the
  // arrows, Enter and Esc would otherwise walk the rail, activate or
  // close), and the field handles Tab, Enter and Esc itself. Cleared
  // whenever the page changes or the panel opens.
  property bool textEditing: false
  onPageChanged: { textEditing = false; hideHelp() }
  // The keyboard back to the panel's key catcher (a field letting go).
  function restoreKeys() { keyCatcher.forceActiveFocus() }

  // Session state of the CPU page's "Live" section: collapsed by default,
  // so the page's controls start near the top.
  property bool cpuLiveOpen: false

  readonly property color fg: bar ? bar.barForeground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  // Something to do, not a fault (a test to run, a limit left until
  // reboot): amber, apart from urgent in lightness as well as hue.
  readonly property color attention: Tokens.ATTENTION
  readonly property color dim: Qt.darker(fg, 1.4)
  // A second, fainter dim for the smallest print under a control (range
  // ends, "via Apply"): a colour, never an extra opacity on top of dim.
  readonly property color dim2: Qt.rgba(dim.r, dim.g, dim.b, 0.78)
  // The bar's mono: figures, units next to them and values only.
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Type (lib/tokens.js): a proportional sans for titles, section and row
  // names, labels and prose; three sizes, all from the shell's Style.font
  // so the theme's [font] base-size scales them (18 / 13 / 11 at 12).
  //   typeTitle  the page title (medium weight)
  //   typeBody   section and row names (fg), their summaries and figures
  //   typeSmall  secondary text: captions, hints, info prose (dim)
  // One family everywhere, the bar's, as in Omarchy's own panels.
  readonly property string sansFamily: fontFamily
  readonly property int typeTitle: Style.font.heading
  readonly property int typeBody: Style.font.subtitle
  readonly property int typeSmall: Style.font.bodySmall
  // The one larger size: the running profile's name on Home's status block.
  readonly property int typeHero: Math.round(Style.font.baseSize * Tokens.HERO_SCALE)

  // Interaction tokens (lib/tokens.js; the components read the same
  // values): a clickable surface rests at restFill, takes hoverFill under
  // the pointer and shrinks to pressScale while pressed. A disabled
  // control is drawn at disabledOpacity, the only one.
  readonly property color restFill: Qt.rgba(fg.r, fg.g, fg.b, Tokens.REST_FILL)
  readonly property color hoverFill: Qt.rgba(fg.r, fg.g, fg.b, Tokens.HOVER_FILL)
  readonly property real pressScale: Tokens.PRESS_SCALE
  readonly property real disabledOpacity: Tokens.DISABLED_OPACITY
  // Surfaces: an open Section's well (the one box besides the profile
  // tiles) and the hairline between sections.
  readonly property color wellFill: Qt.rgba(fg.r, fg.g, fg.b, Tokens.WELL_FILL)
  readonly property color lineColor: Qt.rgba(fg.r, fg.g, fg.b, Tokens.LINE_ALPHA)

  // Layout and colour roles shared by every page. Colours derive from the
  // theme so the panel follows it; each role means one thing everywhere.
  readonly property real labelWidth: Style.space(96)
  // The one grid for every label · bar · value row (Memory usage, fan
  // rows, GPU clients): label column labelWidth, then the bar, then a
  // right-aligned value column this wide.
  readonly property real meterValueWidth: Style.space(120)
  // The page column's inset from the rail's hairline (a Section's changed
  // bar sits in it) and how far an open Section's well reaches past the
  // column on each side (the scroll thumb runs in the right one, so the
  // column keeps no margin for it).
  readonly property real pageInset: Style.space(16)
  readonly property real wellBleed: Style.space(8)

  // The rail's words (en.json rail.*): a label under each icon and a
  // tooltip naming what the page holds.
  readonly property var railLabels: {
    var o = {}
    for (var i = 0; i < Model.RAIL.length; i++) o[Model.RAIL[i].key] = pageLabel(Model.RAIL[i].key)
    return o
  }
  readonly property var railTips: {
    var o = {}
    for (var i = 0; i < Model.RAIL.length; i++) {
      var k = Model.RAIL[i].key
      o[k] = strings.t("rail." + k + ".tip", "")
    }
    return o
  }
  // Data marks (sparklines, bars, slider fills) are a tinted accent so the
  // full accent stays for state: a toggle that is on, the active chip, the
  // primary button. Temperature is neutral and only urgent when hot.
  // Data marks (bars, chart lines) are neutral: the accent is for state only (DECISION LOG).
  readonly property color dataColor: Qt.rgba(fg.r, fg.g, fg.b, 0.55)
  readonly property color clockColor: dataColor                      // clocks, the main series
  readonly property color tempColor: Qt.rgba(fg.r, fg.g, fg.b, 0.8)  // temperatures
  readonly property color powerColor: Qt.rgba(fg.r, fg.g, fg.b, 0.68) // live draw / use
  readonly property color stockColor: Qt.rgba(fg.r, fg.g, fg.b, 0.7) // the stock tick on a track
  readonly property color okColor: fg                                // passed (with a ✓ glyph)

  // An error stays in the result line under the Apply bar, next to the
  // action that caused it, until the next request. A daemon message
  // ("Applied "performance"", shown as "Applied Perf": Model.daemonMessage)
  // is a toast: one line of text at the panel's foot (no box), shown when
  // the message changes and faded out after `toastMs`, so it never reads
  // as a stale status and never pushes the page down. A page change or
  // closing the panel drops it at once (no ghost on the next page). An
  // error outranks it (an apply with failed writes says so in both).
  readonly property int toastMs: 4000
  property string recentMessage: ""
  property string _lastMessage: ""
  readonly property string footerText: error
  readonly property string toastText: error !== "" ? "" : Model.daemonMessage(status, recentMessage)
  Timer { id: messageTimer; interval: root.toastMs; onTriggered: root.recentMessage = "" }
  function dropToast() {
    messageTimer.stop()
    recentMessage = ""
    messageToast.hide()
  }

  // Per-row failures ("not applied" on a CPU row), keyed like the edit
  // keys (Model.rowErrors). Each report merges in (Model.mergeKeyErrors):
  // a key clears when it is next sent and not refused, so an unrelated
  // live edit never wipes another row's failure.
  property var keyErrors: ({})

  // A dropped connection fails in-flight requests with Model.DISCONNECTED;
  // the offline card covers that, so it never becomes an error line.
  // `sent`: the keys the request carried (null: a whole profile).
  function requestDone(ok, r, sent) {
    root.error = Model.requestError(ok, r)
    if (ok && r && typeof r === "object" && r.report !== undefined) {
      root.lastReport = r.report
      root.keyErrors = Model.mergeKeyErrors(root.keyErrors, r.report, sent === undefined ? null : sent)
    }
  }

  // Safe keys: coalesce everything changed within 250 ms into one edit.
  function liveEdit(key, value) {
    var c = liveChanges
    c[key] = value
    liveChanges = c
    liveTimer.restart()
  }

  Timer { id: liveTimer; interval: 250; onTriggered: root.flushLive() }

  // Sends the batch against the profile in the client's current status, or
  // holds it while the daemon is away; onAliveChanged releases it once the
  // first status of the new connection is in. The profile is read from
  // oc.status directly: the derived `active` binding may not have been
  // re-evaluated yet when onAliveChanged runs.
  function flushLive() {
    var t = Model.takeLive(liveChanges, Model.activeProfile(oc.status))
    liveChanges = t.keep
    if (t.send === null) return
    var sent = t.send
    inflightChanges = Model.addInflight(inflightChanges, sent)
    oc.request("edit", { profile: t.profile, changes: sent }, function(ok, r) {
      // A refused batch never reaches the tune: forget it now.
      if (!ok) root.inflightChanges = Model.clearInflight(root.inflightChanges, Object.keys(sent))
      root.requestDone(ok, r, Object.keys(sent))
    })
  }

  // Each status settles the in-flight keys the active profile's tune now
  // carries; a drop forgets them all (nothing sent can be trusted after it).
  onStatusChanged: {
    if (!status) return
    inflightChanges = Model.settleInflight(inflightChanges, status)
    var m = String(status.message || "")
    if (m !== _lastMessage) {
      _lastMessage = m
      recentMessage = m
      if (m !== "") messageTimer.restart()
    }
  }

  onAliveChanged: {
    if (!alive) { inflightChanges = {}; return }
    root.error = ""
    flushLive()
  }

  // The staged set follows the active profile (R22): a live edit that forks
  // a built-in into custom keeps it, aimed at the fork. Offline ("") keeps
  // the old target.
  onActiveChanged: staged = Model.retarget(staged, active)

  // Risky keys wait in `staged` until applyStaged() sends them with apply:true.
  function stageEdit(key, value) {
    staged = Model.stage(staged, active, key, value)
  }

  // A key that goes live instead (Curve Optimizer back to 0, a clear) must
  // not also be applied from the stage.
  function unstageEdit(key) {
    if (Model.stagedHas(staged.changes, key)) staged = Model.unstage(staged, key)
  }

  // What a page control calls: safe values go live, risky ones to the
  // stage. The risk is decided per value (Model.isRisky), so the same key
  // can take either route.
  function edit(key, value) {
    if (Model.isRisky(key, value, stockGpuW)) {
      stageEdit(key, value)
    } else {
      unstageEdit(key)
      liveEdit(key, value)
    }
  }

  // A refused Apply keeps the whole staged set (retry or Discard); one
  // whose report names failed writes keeps just those keys, and the
  // error line under the Apply bar says why.
  function applyStaged() {
    if (Model.stagedCount(staged) === 0) return
    var keys = Object.keys(staged.changes)
    // To the active profile, which holds the edits after a fork.
    oc.request("edit", Model.applyRequest(staged, root.active), function(ok, r) {
      root.requestDone(ok, r, keys)
      if (ok) root.staged = Model.keepFailedStaged(root.staged, Model.rowErrors(r ? r.report : null))
    })
  }

  function discardStaged() { staged = Model.emptyStaged() }

  // Whole-profile requests: their report replaces the per-row failures.
  function wholeDone(ok, r) { requestDone(ok, r, null) }
  function keep() { oc.request("confirm", null, wholeDone) }
  function revert() { oc.request("revert", null, wholeDone) }
  function clearAlert() { oc.request("clear-alert", null, wholeDone) }

  function applyProfile(name) {
    if (!name) return
    oc.request("apply", { profile: String(name) }, wholeDone)
  }

  // One of the owner's profiles, gone for good (the daemon refuses the
  // active one). The next status drops its row.
  function deleteProfile(name) {
    if (!name) return
    oc.request("delete", { profile: String(name) }, function(ok, r) { root.error = Model.requestError(ok, r) })
  }

  // Every page change goes through here: `how` is Model.navigate's
  // ("open", "jump", "back"). The body scrolls back to the top and the bar
  // cursor drops; the page's own cursor starts fresh with the new page.
  function navigateTo(name, how, args) {
    var s = Model.navigate({ page: page, from: pageFrom }, name, how)
    if (s.page !== page) dropToast()
    barCursor = -1
    scroller.contentY = 0
    pageArgs = args === undefined ? null : args
    pageFrom = s.from
    page = s.page
    railCursor = Model.railIndex(Model.railKey(s.page, s.from))
  }

  // From a page: a Home row, a "Test" action. A sub-page opened this way
  // goes back to the page that opened it. `args` (optional) reaches the
  // new page as root.pageArgs, e.g. openPage("test", { kind: "percore" }).
  function openPage(name, args) { navigateTo(name, "open", args) }

  // The rail, the keyboard and IPC: a sub-page opened this way goes back to
  // its home. Every name works, old ones too (overview, auto).
  function showPage(name) { navigateTo(name, "jump") }

  // The sub-page's back link (and Esc on a sub-page).
  function back() { navigateTo("", "back") }

  // ↑/↓: the next rail page in rail order, wrapping.
  function moveRail(delta) { navigateTo(Model.railStep(page, pageFrom, delta), "jump") }

  // The output this copy's bar is on. Every bar builds its own copy of the
  // widget, one per monitor.
  readonly property string screenName: QsWindow.window && QsWindow.window.screen
    ? String(QsWindow.window.screen.name || "") : ""

  // The copy IPC should act on: the open one, else the one on the monitor
  // Hyprland has focused, else this one. Only one copy answers IPC (the
  // first live ShellIpc), so without this a hotkey opens the panel on
  // whichever monitor's bar was built first.
  function ipcCopy() {
    var copies = bar && typeof bar.moduleWidgets === "function" ? bar.moduleWidgets(moduleName) : []
    for (var i = 0; i < copies.length; i++) {
      if (copies[i] && copies[i].opened === true) return copies[i]
    }
    var focused = Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name || "") : ""
    for (var j = 0; j < copies.length; j++) {
      if (copies[j] && focused !== "" && copies[j].screenName === focused) return copies[j]
    }
    return root
  }

  ShellIpc {
    target: "qqq.oc"
    function open(): void { root.ipcCopy().open() }
    function close(): void { root.ipcCopy().close() }
    function toggle(): void { root.ipcCopy().toggle() }
    // omarchy-shell qqq.oc page <name>: home|overview, cpu, gpu, fans,
    // safety|auto, memory, test.
    function page(name: string): void { var c = root.ipcCopy(); c.showPage(name); c.open() }
    function keep(): void { root.keep() }
    function revert(): void { root.revert() }
    // A safe live edit from a script: omarchy-shell qqq.oc live cpu.epp power
    function live(key: string, value: string): void { root.liveEdit(key, value) }
    // The route a page control takes: omarchy-shell qqq.oc edit smu.co_all -5
    function edit(key: string, value: string): void { root.edit(key, Model.ipcValue(value)) }
  }

  onOpenedChanged: {
    hideHelp()
    if (!opened) { dropToast(); return }
    textEditing = false
    cursorActive = false
    railCursor = Model.railIndex(railPage)
    clearPageCursor()
  }

  // The page's own keyboard cursor (lib/focus.js): each page keeps
  // `cursor` (−1: none) over its `focusables`; a new page starts at −1.
  // The buttons of the cards above every page (offline Copy, alert Clear,
  // Keep/Revert, Discard/Apply) join the Tab ring before the page's own
  // controls: barCursor indexes barKeys().
  property int barCursor: -1
  function barKeys() {
    var k = []
    if (offlineCard.visible) k.push("copy")
    if (alertBar.shown) k.push("clear")
    if (pendingBar.shown) k.push("keep", "revert")
    if (stageBar.shown) k.push("discard", "apply")
    return k
  }
  readonly property string barCursorKey: {
    var k = barKeys()
    return barCursor >= 0 && barCursor < k.length ? k[barCursor] : ""
  }
  function pressBar(key) {
    if (key === "copy") offlineCard.copy()
    else if (key === "clear") clearAlert()
    else if (key === "keep") keep()
    else if (key === "revert") revert()
    else if (key === "discard") discardStaged()
    else if (key === "apply") applyStaged()
  }
  // Tab through the bars (they sit above the page), then the page, then
  // back round to the bars.
  function tabAll(direction) {
    var p = pageLoader.item
    var keys = barKeys()
    var pageItems = p && p.focusables ? p.focusables : []
    var d = direction < 0 ? -1 : 1
    var cur = p && typeof p.cursor === "number" ? p.cursor : -1
    if (barCursor >= 0) {
      var nb = barCursor + d
      if (nb >= 0 && nb < keys.length) { barCursor = nb; return }
      barCursor = -1
      // Leaving the bars forwards enters the page at its first control;
      // backwards wraps to the page's last control.
      if (p && typeof p.tabRequested === "function") { p.cursor = -1; p.tabRequested(d) }
      return
    }
    if (cur < 0 && d > 0 && keys.length > 0) { barCursor = 0; return }
    var nxt = Focus.next(pageItems, cur, d)
    var wrapped = nxt < 0 || (cur >= 0 && (d > 0 ? nxt <= cur : nxt >= cur))
    if (keys.length > 0 && wrapped) {
      clearPageCursor()
      barCursor = d > 0 ? 0 : keys.length - 1
      return
    }
    if (p && typeof p.tabRequested === "function") p.tabRequested(d)
  }

  // Tab from the key catcher or from a page's text field: the bars, then
  // the page's controls, and the cursor scrolled into view.
  function tabKey(direction) {
    cursorActive = false
    tabAll(direction)
    Qt.callLater(revealCursor)
  }

  // The body is taller than the card, so the wheel scrolls it: a slider
  // under the pointer leaves plain notches to the page (Shift or
  // Ctrl+wheel still steps it).
  readonly property bool scrollable: scroller.interactive

  // The first plain notch that a slider passes on to the page (in a
  // session) says, in the open, that Shift+wheel adjusts a slider: a dim
  // line in the result-line slot for 4 s (pinned over the viewport's top
  // while that slot is scrolled away). The slider's tooltip still says it.
  property bool wheelHintShown: false
  property bool wheelHintOn: false
  Timer { id: wheelHintTimer; interval: 4000; onTriggered: root.wheelHintOn = false }
  function wheelPassed() {
    if (wheelHintShown) return
    wheelHintShown = true
    wheelHintOn = true
    wheelHintTimer.restart()
  }

  // A Keep/Revert window or an alert is urgent: bring the top into view
  // when one appears (not for the stage bar, which appears mid-drag; the
  // slider's own readout says "staged").
  readonly property bool urgentCard: pending !== null || alert !== ""
  onUrgentCardChanged: if (urgentCard) scroller.contentY = 0

  // Scroll so `item` (a focused control, an opened Section) is inside the
  // visible body. An item taller than the view shows from its top, so an
  // opened section never scrolls its own header away.
  function ensureVisible(item) {
    if (!item || !scroller.interactive) return
    var pt = item.mapToItem(pageColumn, 0, 0)
    var pad = Style.space(12)
    var top = pt.y - pad
    var bottom = pt.y + item.height + pad
    if (top < scroller.contentY) scroller.contentY = Math.max(0, top)
    else if (bottom > scroller.contentY + scroller.height)
      scroller.contentY = Math.max(0, Math.min(scroller.contentHeight - scroller.height, top, bottom - scroller.height))
  }
  function revealCursor() {
    var p = pageLoader.item
    if (barCursor >= 0 || !p) { scroller.contentY = 0; return }
    if (p.focused) ensureVisible(p.focused)
  }

  function pageHasCursor() {
    var p = pageLoader.item
    return !!p && typeof p.cursor === "number" && p.cursor >= 0
  }

  function clearPageCursor() {
    barCursor = -1
    var p = pageLoader.item
    if (p && typeof p.cursor === "number") p.cursor = -1
  }

  // The "?" help of the focused control's section, for the keyboard: "?"
  // (or F1) holds open the InfoTip nearest above the control (lib/focus.js
  // helpFor walks the page, so pages need no wiring); pressing it again,
  // Esc, or moving the cursor lets go. Nothing is drawn at rest.
  property var helpTip: null
  function toggleHelp() {
    if (helpTip) { hideHelp(); return }
    var p = pageLoader.item
    var f = p ? p.focused : null
    if (!f) return
    var t = Focus.helpFor(p, f, function(it) {
      if (!it || typeof it.mapToItem !== "function") return null
      var pt = it.mapToItem(p, 0, 0)
      return { y: pt.y, height: Number(it.height) || 0 }
    })
    if (!t) return
    t.keyOpen = true
    helpTip = t
    ensureVisible(t)
  }
  function hideHelp() {
    // A tip of a page that has since unloaded reads as null.
    if (helpTip) helpTip.keyOpen = false
    helpTip = null
  }
  // The cursor moved (Tab, the bars, a page change, a control that went
  // away): the help follows the cursor, so it closes.
  readonly property var focusedControl: pageLoader.item && pageLoader.item.focused !== undefined
    ? pageLoader.item.focused : null
  onFocusedControlChanged: hideHelp()
  onBarCursorChanged: hideHelp()

  // Esc first lets go of the keyboard help, then closes what the page has
  // open (an armed chip, the add-rule card, a profile picker, an armed
  // calibrate): a page may offer `cancel()`, true when it closed
  // something. Then a sub-page goes back to where it was opened from. Only
  // then does Esc close the panel.
  function escapeKey() {
    if (helpTip) { hideHelp(); return }
    var p = pageLoader.item
    if (p && typeof p.cancel === "function" && p.cancel()) return
    if (backPage !== "") { back(); return }
    close()
  }

  // Whether Tab has anywhere to go (the page's controls or the cards'
  // buttons); without, the key legend is the short form.
  function hasFocusables() {
    if (barKeys().length > 0) return true
    var p = pageLoader.item
    return !!p && !!p.focusables && Focus.next(p.focusables, -1, 1) >= 0
  }

  // ---- bar ---------------------------------------------------------------

  readonly property bool iconOnly: barMode === "Icon" && pending === null && alive && Model.heldUntilReboot(status) === ""
  readonly property bool urgentState: !alive || alert !== ""

  implicitWidth: iconOnly ? iconButton.implicitWidth : textButton.implicitWidth
  implicitHeight: iconOnly ? iconButton.implicitHeight : textButton.implicitHeight

  function barPressed(b) {
    // A left click never commits a pending overclock: it opens the panel,
    // where Keep and Revert sit under the page (Enter keeps).
    if (b === Qt.RightButton) root.applyProfile(Model.nextFavourite(root.favourites, root.active))
    else if (root.pending && !root.opened) root.open()
    else root.toggle()
  }

  WidgetButton {
    id: textButton
    anchors.fill: parent
    visible: !root.iconOnly
    bar: root.bar
    text: Model.barLabel(root.status, root.alive, root.barMode)
    fontSize: Style.font.caption
    horizontalMargin: 6
    active: root.urgentState
    activeColor: root.urgent
    tooltipText: Model.tooltip(root.status, root.alive, root.favourites)
    onPressed: function(b) { root.barPressed(b) }
  }

  BarIconButton {
    id: iconButton
    anchors.fill: parent
    visible: root.iconOnly
    bar: root.bar
    text: Model.profileIcon(root.active)
    active: root.urgentState
    activeColor: root.urgent
    tooltipText: Model.tooltip(root.status, root.alive, root.favourites)
    onPressed: function(b) { root.barPressed(b) }
  }

  // ---- panel -------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: root.iconOnly ? iconButton : textButton
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    // The rail (with its labels) plus a ~460 px page column, as the A+B
    // mockups.
    contentWidth: panel.fittedContentWidth(Style.space(560))
    // One height for every page, so a rail click never reflows the card:
    // a taller page scrolls inside (the Flickable), a shorter one leaves
    // room at the bottom. The shell still caps it at the screen.
    contentHeight: panel.fittedContentHeight(Style.space(650))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.textEditing
      // Up/Down walk the rail (and drop the page cursor), except on a page
      // control that takes them (stepFocusedVertical). Tab and Shift+Tab
      // move the page's cursor; while it is on a control, Left/Right adjust
      // that control, otherwise they walk the rail too. Enter keeps pending
      // settings, else activates the focused control. Esc closes.
      onMoveRequested: function(dx, dy) {
        var p = pageLoader.item
        if (dy === 0 && root.barCursor >= 0) {
          var n = root.barKeys().length
          root.barCursor = Math.max(0, Math.min(n - 1, root.barCursor + dx))
          return
        }
        if (dy === 0 && root.pageHasCursor() && typeof p.stepFocused === "function") {
          p.stepFocused(dx)
          return
        }
        // A vertical group under the cursor (Home's profile list) takes
        // Up/Down itself when the page says so.
        if (dy !== 0 && root.pageHasCursor() && typeof p.stepFocusedVertical === "function" && p.stepFocusedVertical(dy)) {
          Qt.callLater(root.revealCursor)
          return
        }
        root.clearPageCursor()
        root.cursorActive = true
        root.moveRail(dy !== 0 ? dy : dx)
      }
      // Enter acts on whatever has the cursor; with no cursor anywhere it
      // keeps pending settings (never behind a focused control's back).
      onActivateRequested: {
        if (root.barCursorKey !== "") root.pressBar(root.barCursorKey)
        else if (root.pageHasCursor() && typeof pageLoader.item.activate === "function") pageLoader.item.activate()
        else if (root.pending) root.keep()
      }
      onCloseRequested: root.escapeKey()
      onTabRequested: function(direction) { root.tabKey(direction) }
      // "?" (and F1, which the catcher leaves unaccepted) open the help of
      // the focused control's section; see toggleHelp.
      onTextKey: function(t, modifiers) { if (t === "?") root.toggleHelp() }
      Keys.onPressed: function(event) {
        if (event.accepted || root.textEditing || event.key !== Qt.Key_F1) return
        root.toggleHelp()
        event.accepted = true
      }

      // The rail stands still on the left, full height, Safety at its foot;
      // only the page column scrolls.
      Rail {
        id: rail
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        pages: Model.RAIL
        labels: root.railLabels
        tips: root.railTips
        current: root.railPage
        cursor: root.cursorActive ? root.railCursor : -1
        // Level with the page title's caps; with a card or the result
        // line above the page, level with that instead.
        topPadding: offlineCard.visible || alertBar.shown || pendingBar.shown || stageBar.shown || resultLine.visible
          ? 0 : Style.space(2)
        // The hairline runs to the card's border, through its padding.
        lineBleed: panel.padding
        foreground: root.fg
        accent: root.accent
        fontFamily: root.fontFamily
        sansFamily: root.sansFamily
        labelSize: root.typeSmall
        onSelected: function(name) { root.cursorActive = false; root.showPage(name) }
      }

      // The body scrolls when a page is taller than the screen allows (the
      // shell caps the card at the available height). Keyboard focus and
      // the cards that appear above the page scroll into view. The view
      // starts at the rail's hairline and reaches `wellBleed` into the
      // card's right padding: the page column sits `pageInset` in, so an
      // open Section's well and a changed bar (left of the column) are
      // inside it; the scroll thumb runs in that right strip.
      Flickable {
        id: scroller
        anchors.left: rail.right
        anchors.right: parent.right
        anchors.rightMargin: -root.wellBleed
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        contentWidth: width
        contentHeight: pageColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height + 1
        Behavior on contentY { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

        // A thin themed thumb on no track, at the view's right edge: in
        // the well's bleed, right of the page column, so it never sits on a
        // right-aligned readout.
        Controls.ScrollBar.vertical: Controls.ScrollBar {
          id: scrollBar
          policy: scroller.interactive ? Controls.ScrollBar.AsNeeded : Controls.ScrollBar.AlwaysOff
          padding: Style.space(1)
          contentItem: Rectangle {
            implicitWidth: Math.max(2, Style.space(3))
            implicitHeight: Style.space(24)
            radius: width / 2
            color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, scrollBar.pressed || scrollBar.hovered ? 0.45 : 0.25)
            Behavior on color { ColorAnimation { duration: Style.duration(120) } }
          }
          background: Item {}
        }

        // The cards (offline, alert, Keep/Revert, Apply) and the result
        // line, then the page.
        Column {
          id: pageColumn
          x: root.pageInset
          width: scroller.width - root.pageInset - root.wellBleed
          spacing: Style.space(10)

          // No daemon: one card above whichever page is open, with the
          // command that starts it and the client's retry state.
          OfflineCard {
            id: offlineCard
            visible: !root.alive
            width: parent.width
            root: root
            reason: root.strings.t("offline.reason").arg(root.socketPath)
            command: Model.OCD_START
            retryText: oc.attempts > 0
              ? root.strings.tn("offline.retry", oc.attempts).arg(Math.round(Model.RETRY_MS / 1000)).arg(oc.attempts)
              : root.strings.t("offline.retry.plain").arg(Math.round(Model.RETRY_MS / 1000))
            copyCursor: root.barCursorKey === "copy"
          }

          // The daemon's alert, on every page (a watchdog fallback can
          // happen while any page is open).
          AlertBar {
            id: alertBar
            width: parent.width
            cursorOn: root.barCursorKey === "clear" ? "clear" : ""
            root: root
            onClear: root.clearAlert()
          }

          // Pending (Keep/Revert) and staged (Apply) changes sit at the top
          // of every page, where the eye is, not under a long page.
          PendingBar {
            id: pendingBar
            width: parent.width
            cursorOn: root.barCursorKey === "keep" || root.barCursorKey === "revert" ? root.barCursorKey : ""
            root: root
            onKeep: root.keep()
            onRevert: root.revert()
          }

          StageBar {
            id: stageBar
            width: parent.width
            cursorOn: root.barCursorKey === "discard" || root.barCursorKey === "apply" ? root.barCursorKey : ""
            root: root
            onApply: root.applyStaged()
            onDiscard: root.discardStaged()
          }

          // What the last request did, next to the bars that sent it: an
          // apply error in urgent (the daemon's message is the toast at
          // the foot). Else, once per session, how the wheel works over a
          // slider.
          Text {
            id: resultLine
            visible: text !== ""
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: root.footerText !== "" ? root.footerText : root.wheelHintOn ? root.strings.t("slider.wheel.once") : ""
            color: root.error !== "" ? root.urgent : root.dim
            font.family: root.sansFamily
            font.pixelSize: root.typeSmall
          }

          Loader {
            id: pageLoader
            width: parent.width
            readonly property string src: Model.pageSource(root.page)
            onSrcChanged: load()
            Component.onCompleted: load()
            function load() { setSource(Qt.resolvedUrl(src), { root: root }) }
          }
        }
      }

      // The Keep/Revert and Apply bars scrolled out of view: a slim copy
      // of each pinned to the top of the viewport, over the page column,
      // with the same actions. Only while the real bar is out of sight, so
      // it never covers the page for good.
      Rectangle {
        id: pinnedBars
        x: scroller.x + pageColumn.x
        width: pageColumn.width
        height: pinnedColumn.implicitHeight > 0 ? pinnedColumn.implicitHeight + Style.space(4) : 0
        visible: height > 0
        color: Commons.Color.popups.background
        z: 2

        Column {
          id: pinnedColumn
          width: parent.width
          spacing: Style.space(4)

          PendingBar {
            width: parent.width
            compact: true
            allowed: pendingBar.shown && scroller.contentY > pageColumn.y + pendingBar.y + pendingBar.height
            cursorOn: pendingBar.cursorOn
            root: root
            onKeep: root.keep()
            onRevert: root.revert()
            onReveal: scroller.contentY = 0
          }
          StageBar {
            width: parent.width
            compact: true
            allowed: stageBar.shown && scroller.contentY > pageColumn.y + stageBar.y + stageBar.height
            cursorOn: stageBar.cursorOn
            root: root
            onApply: root.applyStaged()
            onDiscard: root.discardStaged()
          }
          // The once-a-session wheel line while its slot is scrolled away.
          Text {
            visible: root.wheelHintOn && root.footerText === ""
              && scroller.contentY > pageColumn.y + resultLine.y + resultLine.height
            width: parent.width
            topPadding: Style.space(2)
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: root.strings.t("slider.wheel.once")
            color: root.dim
            font.family: root.sansFamily
            font.pixelSize: root.typeSmall
          }
        }
      }

      // The daemon's message ("Applied Perf"): a toast pinned to the
      // panel's foot over the page, above the key legend while that shows.
      // One line of fg text on the card's own background: no border and
      // no fill of its own (the background only covers what scrolls under
      // it). It shows when the message changes, holds `root.toastMs`, then
      // fades. hide() (a page change, the panel closing, an error) drops
      // it at once, with no fade, so it never lingers onto another page.
      Rectangle {
        id: messageToast
        property string shown: ""
        // Only while the card is open: a closed card's animations do not
        // run, and a fade left half done would surface on the next open.
        function show(text) {
          if (!root.opened) return
          fadeOut.stop()
          shown = text
          opacity = 1
          holdTimer.restart()
        }
        function hide() {
          fadeOut.stop()
          holdTimer.stop()
          opacity = 0
          shown = ""
        }
        Connections {
          target: root
          function onToastTextChanged() {
            if (root.toastText !== "") messageToast.show(root.toastText)
            else if (root.error !== "") messageToast.hide()
          }
        }
        Timer { id: holdTimer; interval: root.toastMs; onTriggered: if (root.opened) fadeOut.start(); else messageToast.hide() }
        NumberAnimation {
          id: fadeOut
          target: messageToast
          property: "opacity"
          to: 0
          duration: Style.duration(400)
          easing.type: Easing.InCubic
          onFinished: messageToast.shown = ""
        }
        x: scroller.x + pageColumn.x
        width: pageColumn.width
        anchors.bottom: keyLegend.visible ? keyLegend.top : parent.bottom
        height: toastLabel.implicitHeight + Style.space(12)
        color: Commons.Color.popups.background
        opacity: 0
        visible: opacity > 0 && shown !== ""
        z: 3
        Text {
          id: toastLabel
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: messageToast.shown
          color: root.fg
          font.family: root.sansFamily
          font.pixelSize: root.typeSmall
        }
      }

      // The key legend: only while a keyboard cursor is in use, pinned to
      // the panel's foot (never inline with a page). A page with nothing
      // to Tab to (Memory) gets the short form; while a text field has the
      // keys (the Auto page's Find field), the field's own keys; on a
      // sub-page Esc goes back rather than closing.
      Rectangle {
        id: keyLegend
        x: scroller.x + pageColumn.x
        width: pageColumn.width
        anchors.bottom: parent.bottom
        height: legendText.implicitHeight + Style.space(4)
        visible: root.textEditing || root.pageHasCursor() || root.barCursor >= 0 || root.cursorActive
        color: Commons.Color.popups.background
        z: 3
        Text {
          id: legendText
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: root.strings.t(root.textEditing ? "keys.legend.edit"
            : (root.hasFocusables() ? "keys.legend" : "keys.legend.short") + (root.backPage !== "" ? ".sub" : ""))
          color: root.dim
          font.family: root.sansFamily
          font.pixelSize: root.typeSmall
        }
      }
    }
  }
}
