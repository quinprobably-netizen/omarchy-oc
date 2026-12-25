pragma Singleton
import QtQuick
import Quickshell.Io
import "Model.js" as Model

// The plugin's single persistent connection to omarchy-ocd's control socket
// and shared edit/staging state, shared across every monitor's Panel.qml.
//
// Newline-delimited JSON both ways. Every request carries an id and gets
// its reply through the callback given to request(); the daemon pushes
// {"event": ...} lines once we have subscribed, which it does again after
// every reconnect. Disconnected requests (including mutations such as
// test-start, edit, apply, confirm, revert) fail immediately through their
// callback rather than queueing across reconnects, and disconnect clears
// any unsent queued or debounced mutations so nothing can flush unexpectedly
// after a page closes or the daemon restarts.
QtObject {
  id: client

  property string path: "/run/omarchy-oc/control.sock"
  readonly property bool connected: socket.connected
  // Latest {"event":"status",...} line of the current connection; null
  // while disconnected, so a non-null status is always fresh.
  property var status: null
  property var lastEvent: null
  property string lastError: ""
  property int attempts: 0

  readonly property bool alive: connected && status !== null
  readonly property string active: Model.activeProfile(status)
  // Where an edit goes: the running profile. After a switch (a profile
  // opened, a revert, an edit of a built-in, which makes a copy and runs
  // that) the reply names it, `switched` {from, to}, up to a second before
  // the next status does. An edit in that second goes there too: sent to
  // the profile before, it would be lost there, or make a copy of it that
  // takes over.
  readonly property string target: runsNow(active)
  property var switched: null
  function runsNow(name) { return switched && switched.from === name ? switched.to : name }
  // The profile asked for last, until the daemon has answered (`opens`,
  // `opened`).
  property string opening: ""
  // How many were opened, here or elsewhere: what a page has read of the
  // running one before that is not about the one that runs now.
  property int openings: 0
  function opens(name) {
    opening = name
    return ++openings
  }
  function opened(nth) { if (nth === openings) opening = "" }
  readonly property var stockGpuW: status && status.gpu ? status.gpu.stock_power_w : null

  // ---- shared edit plumbing (safe keys live, risky keys staged) ------------
  property var staged: Model.emptyStaged()
  property var liveChanges: ({})
  // Live batches sent but not yet reflected in a status (Model.addInflight):
  // a page that must not contradict a value the daemon is about to hold
  // (the GPU clock pair) reads these between liveChanges and the tune.
  property var inflightChanges: ({})
  // Those the daemon has answered. The next status has the last word on
  // them: a Revert or a rule may have taken them back since.
  property var landedChanges: ({})
  // The staged values an Apply put in the profile, until a status shows
  // them: the pages keep showing these, not the ones from before it.
  property var appliedChanges: ({})
  property string error: ""
  // Per-row failures ("not applied" on a CPU or GPU row), keyed like edit
  // keys: what the last apply could not put on, whoever asked for it. Each
  // one writes the whole profile, so its report names every such row.
  readonly property var keyErrors: Model.rowErrors(status && status.last_report ? status.last_report.report : null)

  signal event(var ev)

  readonly property var router: Model.createRequestRouter({
    isConnected: function() { return client.socket.connected },
    sendLine: function(line) { client.send(line) },
    onEvent: function(msg) {
      client.lastEvent = msg
      if (msg.event === "status") {
        // The daemon gives a deleted profile's name to the next copy it
        // makes, which what was staged is not meant for.
        if (Model.profileGone(client.staged.profile, client.status, msg)) client.discardStaged()
        // A rule or the watchdog opened another profile: what was changed
        // before that goes into the one it was changed on, and shows there.
        if (Model.activeProfile(msg) !== client.target && client.opening === "") {
          client.sendMade()
          client.inflightChanges = {}
          client.openings++
        }
        // What the last apply could not take back the daemon tries again.
        var was = client.status ? client.status.last_report : null, now = msg.last_report
        if (client.error !== "" && was && now && now.profile === was.profile && client.error === Model.requestError(true, was)) client.error = Model.requestError(true, now)
        client.status = msg
        client.switched = null
        client.appliedChanges = {}
        client.inflightChanges = Model.settleInflight(client.inflightChanges, msg, client.landedChanges)
        client.landedChanges = {}
      }
      client.event(msg)
    },
    onError: function(err) { client.lastError = String(err) }
  })

  function setPath(next) {
    var p = String(next || "")
    if (p === "" || p === path) return
    path = p
  }

  // cb(ok, resultOrError). When disconnected, fails immediately through cb
  // with Model.DISCONNECTED instead of queueing across reconnects.
  function request(cmd, args, cb) {
    if (["edit", "apply", "revert"].indexOf(cmd) < 0) return router.request(cmd, args, cb)
    switchesOut++
    return router.request(cmd, args, function(ok, r) {
      client.switchesOut--
      if (ok && r && r.pending) client.windowsOpened++
      if (ok && r && r.profile && r.applied !== false) {
        client.switched = { from: client.active, to: String(r.profile) }
        // The staged set moves with the profile it was made on (OC-6): only
        // our own edit making a copy moves it (R22), never the owner or a
        // rule opening another profile.
        if (cmd === "edit" && r.profile !== args.profile) client.staged = Model.followFork(client.staged, args.profile, r.profile, client.status)
      }
      if (cb) cb(ok, r)
      client.nextTurn()
    })
  }

  // Requests without a reply yet that may switch the profile. The reply
  // names the profile the next change belongs in, so what comes after one
  // waits for it, in the order it was asked for (`turns`).
  property int switchesOut: 0
  // Replies that left a Keep window open: each starts it over.
  property int windowsOpened: 0
  property var turns: []
  function inTurn(send) {
    turns.push(send)
    nextTurn()
  }
  function nextTurn() {
    while (switchesOut === 0 && turns.length > 0) turns.shift()()
    if (switchesOut === 0 && !liveTimer.running) flushLive()
  }

  function send(line) {
    if (!socket.connected) return
    socket.write(line)
    socket.flush()
  }

  function handleLine(data) {
    router.handleLine(data)
  }

  function onConnected() {
    lastError = ""
    attempts = 0
    router.onConnected()
  }

  // Drop live state, cancel any unsent debounced live edits, and fail every
  // in-flight callback immediately so no mutation can flush after reconnect.
  function onDisconnected() {
    liveTimer.stop()
    liveChanges = {}
    inflightChanges = {}
    appliedChanges = {}
    status = null
    switched = null
    opening = ""
    turns = []
    pressed = null
    router.onDisconnected()
  }

  function connect() {
    if (socket.connected || path === "") return
    attempts += 1
    socket.connected = true
  }

  function disconnect() {
    socket.connected = false
  }

  // ---- edit / profile / safety actions ------------------------------------

  // A dropped connection fails in-flight requests with Model.DISCONNECTED;
  // the offline card covers that, so it never becomes a footer error line.
  function requestDone(ok, r) {
    error = Model.requestError(ok, r)
    if (!ok || !r || typeof r !== "object" || !status) return
    // The last status is up to a second old, and the next click goes by it:
    // a rule by its place in the list, the boot picker by what differs. So
    // what a reply says of these goes in at once, as does an apply's report.
    var told = {}
    for (var key of ["rules", "base", "boot_apply"]) if (r[key] !== undefined) told[key] = r[key]
    if (r.report !== undefined && r.applied !== false) told.last_report = r
    if (Object.keys(told).length > 0) status = Object.assign({}, status, told)
  }

  // Safe keys: coalesce everything changed within 250 ms into one edit.
  // Refused immediately when disconnected so live mutations never queue across
  // a daemon outage. An Apply or a switch in that time sends them first
  // (liveFirst): they were made before it.
  function liveEdit(key, value) {
    if (!socket.connected) return false
    var c = {}
    for (let k in liveChanges) c[k] = liveChanges[k]
    c[key] = value
    liveChanges = c
    liveTimer.restart()
    return true
  }

  property Timer liveTimer: Timer {
    interval: 250
    onTriggered: client.flushLive()
  }

  function flushLive() {
    if (!socket.connected) {
      liveChanges = {}
      return
    }
    if (switchesOut > 0) return
    var t = Model.takeLive(liveChanges, target)
    liveChanges = t.keep
    if (t.send !== null) sendLive(t.send)
  }

  // The changes made so far, before another profile takes the place of
  // theirs. Only a built-in's have to wait for the answer to the one before
  // them: it names the copy they go into.
  function sendMade() {
    var p = Model.profileEntry(status, target)
    if (switchesOut === 0 || p && p.builtin) return flushLive()
    while (turns.length > 0) turns.shift()()
    var made = liveChanges
    liveChanges = {}
    if (Object.keys(made).length > 0) sendLive(made)
  }

  // The changes made so far, ahead of what comes next. A page sends those
  // that still wait there (`flushing`).
  signal flushing()
  function liveFirst() {
    flushing()
    var made = liveChanges
    if (switchesOut === 0 || Object.keys(made).length === 0) return flushLive()
    liveChanges = {}
    inflightChanges = Model.addInflight(inflightChanges, made)
    inTurn(function() { client.sendLive(made) })
  }

  function sendLive(sent) {
    inflightChanges = Model.addInflight(inflightChanges, sent)
    request("edit", { profile: target, changes: sent }, function(ok, r) {
      // A refused batch never reaches the tune: forget it now.
      if (ok) client.landedChanges = Model.addInflight(client.landedChanges, sent)
      else client.inflightChanges = Model.clearInflight(client.inflightChanges, Object.keys(sent))
      client.requestDone(ok, r)
    })
  }

  onAliveChanged: {
    if (!alive) {
      liveTimer.stop()
      liveChanges = {}
      inflightChanges = {}
      return
    }
    error = ""
    flushLive()
  }

  // Risky keys wait in `staged` until applyStaged() sends them with apply:true.
  // What the same control set on its way there no longer goes live.
  function stageEdit(key, value) {
    if (Model.stagedHas(liveChanges, key)) liveChanges = Model.clearInflight(liveChanges, [key])
    staged = Model.stage(staged, target, key, value)
  }

  // A key that goes live instead (Curve Optimizer back to 0, a clear) must
  // not also be applied from the stage.
  function unstageEdit(key) {
    appliedChanges = Model.clearInflight(appliedChanges, [key])
    if (Model.stagedHas(staged.changes, key)) staged = Model.unstage(staged, key)
  }

  // What a page control calls: safe values go live, risky ones to the
  // stage. The risk is decided per value (Model.isRisky), so the same key
  // can take either route.
  function edit(key, value) {
    if (Model.isRisky(key, value, stockGpuW)) {
      stageEdit(key, value)
      return true
    }
    unstageEdit(key)
    return liveEdit(key, value)
  }

  // A refused Apply keeps the whole staged set (retry or Discard); one
  // whose report succeeds clears ONLY submitted, successful keys whose current
  // staged value still strictly matches the submitted snapshot so concurrent
  // edits made while Apply was in flight are never silently dropped.
  function applyStaged() {
    if (Model.stagedCount(staged) === 0) return
    var submitted = staged.changes
    var keys = Object.keys(submitted)
    liveFirst()
    // Staged on another profile than the running one: this opens that one.
    var nth = staged.profile !== target ? opens(staged.profile) : -1
    inTurn(function() {
      // Changed again or discarded while it waited: that takes it back.
      if (keys.some(function(k) { return client.staged.changes[k] !== submitted[k] })) return client.opened(nth)
      // To the profile the edits were staged on (a fork's, after one).
      var req = Model.applyRequest({ profile: client.staged.profile, changes: submitted }, client.target)
      client.request("edit", req, function(ok, r) {
        client.opened(nth)
        client.requestDone(ok, r)
        if (!ok) return
        var failed = Model.rowErrors(r ? r.report : null)
        if (r && r.applied !== false) client.appliedChanges = Model.addInflight(client.appliedChanges, Model.clearInflight(submitted, Object.keys(failed)))
        client.staged = Model.keepFailedStaged(client.staged, failed, submitted)
      })
    })
  }

  function discardStaged() { staged = Model.emptyStaged() }

  // The daemon ends the window with its answer; the status shows it open
  // for up to a second more. A second press of the same button in that time
  // (a double click) would only bring back "nothing to confirm". Any other
  // press counts: a Revert after a Keep, or one for the next window.
  property var pressed: null
  function endWindow(cmd) {
    var open = status ? status.pending : null, key = Model.pendingKey(status), last = pressed
    if (last && last.cmd === cmd && (last.waits ? key === last.key : open && open === last.ended)) return
    var press = { cmd: cmd, key: key, waits: true, ended: null }
    pressed = press
    var done = function(ok, r) {
      press.waits = false
      press.ended = ok && client.status ? client.status.pending : null
      client.requestDone(ok, r)
    }
    if (cmd === "revert") switchTo(cmd, null, String(open && open.previous || target), done)
    else request(cmd, null, done)
  }
  function keep() { endWindow("confirm") }
  function revert() { endWindow("revert") }
  function clearAlert() { request("clear-alert", null, requestDone) }

  function applyProfile(name) {
    if (name) switchTo("apply", { profile: String(name) }, String(name), requestDone)
  }

  // Opens the profile `name`, or goes back to it. What is staged from here
  // on is meant for that one; what was staged before stays with its own.
  function switchTo(cmd, args, name, cb) {
    var before = staged.changes
    liveFirst()
    var nth = opens(name)
    inTurn(function() {
      client.request(cmd, args, function(ok, r) {
        client.opened(nth)
        var now = client.staged.changes, keys = Object.keys(now)
        if (ok && r && r.profile && keys.length > 0 && !keys.some(function(k) { return k in before })) client.staged = { profile: String(r.profile), changes: now }
        cb(ok, r)
      })
    })
  }

  // One of the owner's profiles, gone for good (the daemon refuses the
  // active one). The next status drops its row.
  function deleteProfile(name) {
    if (!name) return
    request("delete", { profile: String(name) }, function(ok, r) { client.error = Model.requestError(ok, r) })
  }

  property Socket socket: Socket {
    path: client.path
    parser: SplitParser {
      splitMarker: "\n"
      onRead: function(data) { client.handleLine(data) }
    }
    onConnectionStateChanged: {
      if (connected) client.onConnected()
      else client.onDisconnected()
    }
    onError: function(err) { client.lastError = "socket error " + err }
  }

  // A failed attempt frees the underlying socket, so setting `connected`
  // again starts a fresh one; a lost connection never reconnects by itself.
  property Timer retry: Timer {
    interval: Model.RETRY_MS
    repeat: true
    triggeredOnStart: true
    running: client.path !== "" && !client.socket.connected
    onTriggered: client.connect()
  }

  onPathChanged: {
    if (socket.connected) socket.connected = false
  }
}
