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
  // Where an edit goes: the running profile. An edit of a built-in makes a
  // copy of it, which runs from then on; the reply names the copy (`fork`,
  // {from, to}) up to a second before the next status shows it running. In
  // that second an edit goes to the copy too: sent to the built-in again it
  // would make another copy, without the first change.
  readonly property string target: fork && fork.from === active ? fork.to : active
  property var fork: null
  readonly property var stockGpuW: status && status.gpu ? status.gpu.stock_power_w : null

  // ---- shared edit plumbing (safe keys live, risky keys staged) ------------
  property var staged: Model.emptyStaged()
  property var liveChanges: ({})
  // Live batches sent but not yet reflected in a status (Model.addInflight):
  // a page that must not contradict a value the daemon is about to hold
  // (the GPU clock pair) reads these between liveChanges and the tune.
  property var inflightChanges: ({})
  property string error: ""
  property var lastReport: null
  // Per-row failures ("not applied" on a CPU row), keyed like edit keys
  // (Model.rowErrors / Model.mergeKeyErrors).
  property var keyErrors: ({})

  signal event(var ev)

  readonly property var router: Model.createRequestRouter({
    isConnected: function() { return client.socket.connected },
    sendLine: function(line) { client.send(line) },
    onEvent: function(msg) {
      client.lastEvent = msg
      if (msg.event === "status") {
        client.status = msg
        client.fork = null
        client.inflightChanges = Model.settleInflight(client.inflightChanges, msg)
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
    if (cmd !== "edit") return router.request(cmd, args, cb)
    editsOut++
    return router.request(cmd, args, function(ok, r) {
      client.editsOut--
      var held = client.applyHeld
      if (ok && r && r.profile && r.profile !== args.profile) client.forked(args.profile, r.profile)
      if (cb) cb(ok, r)
      if (client.editsOut > 0) return
      if (held) client.applyStaged()
      if (!client.liveTimer.running) client.flushLive()
    })
  }

  // Edits without a reply yet. The next live edit and Apply wait for it: it
  // may name the copy they belong in.
  property int editsOut: 0
  // Apply was pressed while one was out. Any change of the staged set since
  // takes the press back: it was for what was staged then.
  property bool applyHeld: false
  onStagedChanged: applyHeld = false

  // The staged set moves with the profile it was made on (OC-6): only our
  // own edit making a copy moves it (R22, Model.followFork), never the
  // owner or a rule opening another profile.
  function forked(from, to) {
    fork = { from: from, to: to }
    staged = Model.followFork(staged, from, to, status)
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
    status = null
    fork = null
    applyHeld = false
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
  // `sent`: the keys the request carried (null: a whole profile).
  function requestDone(ok, r, sent) {
    error = Model.requestError(ok, r)
    if (!ok || !r || typeof r !== "object") return
    if (r.report !== undefined) {
      lastReport = r.report
      keyErrors = Model.mergeKeyErrors(keyErrors, r.report, sent === undefined ? null : sent)
    }
    // The rules go by their place in the list. The one in the last status
    // is up to a second old: the next click would hit another rule.
    if (status && Array.isArray(r.rules)) status = Object.assign({}, status, { rules: r.rules })
  }

  // Whole-profile requests: their report replaces the per-row failures.
  function wholeDone(ok, r) { requestDone(ok, r, null) }

  // Safe keys: coalesce everything changed within 250 ms into one edit.
  // Refused immediately when disconnected so live mutations never queue across
  // a daemon outage.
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
    if (editsOut > 0) return
    var t = Model.takeLive(liveChanges, target)
    liveChanges = t.keep
    if (t.send === null) return
    var sent = t.send
    inflightChanges = Model.addInflight(inflightChanges, sent)
    request("edit", { profile: t.profile, changes: sent }, function(ok, r) {
      // A refused batch never reaches the tune: forget it now.
      if (!ok) client.inflightChanges = Model.clearInflight(client.inflightChanges, Object.keys(sent))
      client.requestDone(ok, r, Object.keys(sent))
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
  function stageEdit(key, value) {
    staged = Model.stage(staged, target, key, value)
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
    if (editsOut > 0) { applyHeld = true; return }
    var req = Model.applyRequest(staged, target)
    var submitted = {}
    for (var k in req.changes) submitted[k] = req.changes[k]
    var keys = Object.keys(submitted)
    // To the profile the edits were staged on (a fork's, after one).
    request("edit", req, function(ok, r) {
      client.requestDone(ok, r, keys)
      if (ok) client.staged = Model.keepFailedStaged(client.staged, Model.rowErrors(r ? r.report : null), submitted)
    })
  }

  function discardStaged() { staged = Model.emptyStaged() }

  // The daemon ends the window with its answer; the status shows it open
  // for up to a second more. A second press in that time (a double click, a
  // held Enter) would only bring back "nothing to confirm".
  property var answeredWindow: null
  function endWindow(cmd) {
    var open = status ? status.pending : null
    if (open && open === answeredWindow) return
    answeredWindow = open
    request(cmd, null, function(ok, r) {
      if (!ok) client.answeredWindow = null
      client.wholeDone(ok, r)
    })
  }
  function keep() { endWindow("confirm") }
  function revert() { endWindow("revert") }
  function clearAlert() { request("clear-alert", null, wholeDone) }

  function applyProfile(name) {
    if (!name) return
    request("apply", { profile: String(name) }, wholeDone)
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
