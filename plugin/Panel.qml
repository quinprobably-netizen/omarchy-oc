import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "components"

// Overclock: bar widget + panel for the omarchy-ocd tuning daemon.
//
// Talks to the daemon over its control socket (Client.qml), never through
// a CLI. The panel is an icon rail on the left and one page on the right;
// pages live in pages/ and get this item as `root`.
//
//   left click    open the panel (Keep/Revert for pending settings is inside)
//   right click   cycle the favourite profiles
//
// In the panel: ↑/↓ walk the rail, Tab/Shift+Tab move inside a page,
// ←/→ adjust the control under the cursor, Enter keeps pending settings or
// activates that control, Esc closes.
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

  // ---- edit plumbing (safe keys live, risky keys staged) --------------------

  property string page: "overview"
  property int railCursor: 0
  property bool cursorActive: false
  property var staged: Model.emptyStaged()
  property var liveChanges: ({})
  // Live batches sent but not yet reflected in a status (Model.addInflight):
  // a page that must not contradict a value the daemon is about to hold
  // (the GPU clock pair) reads these between liveChanges and the tune.
  property var inflightChanges: ({})
  property string error: ""
  property var lastReport: null

  readonly property color fg: bar ? bar.barForeground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(fg, 1.4)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Layout and colour roles shared by every page. Colours derive from the
  // theme so the panel follows it; each role means one thing everywhere.
  readonly property real labelWidth: Style.space(96)
  readonly property color clockColor: accent                         // clocks, the main series
  readonly property color tempColor: urgent                          // temperatures
  readonly property color powerColor: Qt.tint(fg, Qt.rgba(accent.r, accent.g, accent.b, 0.35)) // live draw / use
  readonly property color stockColor: fg                             // the stock tick on a track
  readonly property color okColor: accent                            // passed, healthy

  // The footer line under every page: an error stays until the next request;
  // a daemon message ("Applied "stock"") shows for a few seconds after it
  // changes, then clears, so it never reads as a stale status.
  property string recentMessage: ""
  property string _lastMessage: ""
  readonly property string footerText: error !== "" ? error : recentMessage
  Timer { id: messageTimer; interval: 6000; onTriggered: root.recentMessage = "" }

  // A dropped connection fails in-flight requests with Model.DISCONNECTED;
  // the offline hint covers that, so it never becomes an error line.
  function requestDone(ok, r) {
    root.error = Model.requestError(ok, r)
    if (ok && r && typeof r === "object" && r.report !== undefined) root.lastReport = r.report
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
      root.requestDone(ok, r)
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

  function applyStaged() {
    if (Model.stagedCount(staged) === 0) return
    // To the active profile, which holds the edits after a fork.
    oc.request("edit", Model.applyRequest(staged, root.active), function(ok, r) {
      if (ok) root.discardStaged()
      root.requestDone(ok, r)
    })
  }

  function discardStaged() { staged = Model.emptyStaged() }

  function keep() { oc.request("confirm", null, requestDone) }
  function revert() { oc.request("revert", null, requestDone) }
  function clearAlert() { oc.request("clear-alert", null, requestDone) }

  function applyProfile(name) {
    if (!name) return
    oc.request("apply", { profile: String(name) }, requestDone)
  }

  function showPage(name) {
    page = String(name)
    railCursor = Model.pageIndex(page)
  }

  function moveRail(delta) {
    var n = Model.PAGES.length
    railCursor = (railCursor + delta + n) % n
    page = Model.PAGES[railCursor].key
  }

  IpcHandler {
    target: "qqq.oc"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function page(name: string): void { root.showPage(name); root.open() }
    function keep(): void { root.keep() }
    function revert(): void { root.revert() }
    // A safe live edit from a script: omarchy-shell qqq.oc live cpu.epp power
    function live(key: string, value: string): void { root.liveEdit(key, value) }
    // The route a page control takes: omarchy-shell qqq.oc edit smu.co_all -5
    function edit(key: string, value: string): void { root.edit(key, Model.ipcValue(value)) }
  }

  onOpenedChanged: {
    if (!opened) return
    cursorActive = false
    railCursor = Model.pageIndex(page)
    clearPageCursor()
  }

  // The page's own keyboard cursor (lib/focus.js): each page keeps
  // `cursor` (−1: none) over its `focusables`; a new page starts at −1.
  function pageHasCursor() {
    var p = pageLoader.item
    return !!p && typeof p.cursor === "number" && p.cursor >= 0
  }

  function clearPageCursor() {
    var p = pageLoader.item
    if (p && typeof p.cursor === "number") p.cursor = -1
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
    tooltipText: Model.tooltip(root.status, root.alive)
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
    tooltipText: Model.tooltip(root.status, root.alive)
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
    contentWidth: panel.fittedContentWidth(Style.space(540))
    // One frame for every page: short pages don't shrink the popover.
    contentHeight: panel.fittedContentHeight(Math.max(body.implicitHeight, Style.space(560)))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      // Up/Down walk the rail (and drop the page cursor). Tab and Shift+Tab
      // move the page's cursor; while it is on a control, Left/Right adjust
      // that control, otherwise they walk the rail too. Enter keeps pending
      // settings, else activates the focused control. Esc closes.
      onMoveRequested: function(dx, dy) {
        var p = pageLoader.item
        if (dy === 0 && root.pageHasCursor() && typeof p.stepFocused === "function") {
          p.stepFocused(dx)
          return
        }
        root.clearPageCursor()
        root.cursorActive = true
        root.moveRail(dy !== 0 ? dy : dx)
      }
      onActivateRequested: {
        if (root.pending) root.keep()
        else if (pageLoader.item && typeof pageLoader.item.activate === "function") pageLoader.item.activate()
      }
      onCloseRequested: root.close()
      onTabRequested: function(direction) {
        if (pageLoader.item && typeof pageLoader.item.tabRequested === "function") {
          root.cursorActive = false
          pageLoader.item.tabRequested(direction)
        }
      }

      Row {
        id: body
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        Rail {
          id: rail
          pages: Model.PAGES
          current: root.page
          cursor: root.cursorActive ? root.railCursor : -1
          foreground: root.fg
          accent: root.accent
          fontFamily: root.fontFamily
          onSelected: function(name) { root.cursorActive = false; root.showPage(name) }
        }

        // The page, with the Keep/Revert bar and the stage bar under it on
        // every page.
        Column {
          width: body.width - rail.width - body.spacing
          spacing: Style.space(10)

          Loader {
            id: pageLoader
            width: parent.width
            readonly property string src: Model.pageSource(root.page)
            onSrcChanged: load()
            Component.onCompleted: load()
            function load() { setSource(Qt.resolvedUrl(src), { root: root }) }
          }

          PendingBar {
            width: parent.width
            root: root
            onKeep: root.keep()
            onRevert: root.revert()
          }

          StageBar {
            width: parent.width
            root: root
            onApply: root.applyStaged()
            onDiscard: root.discardStaged()
          }

          Text {
            visible: root.footerText !== ""
            width: parent.width
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            text: root.footerText
            color: root.error !== "" ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }
    }
  }
}
