// Shared safety rules, constants, and client/IPC helpers used by Model.js
// and lib/*.js. Wrapped in an IIFE so Qt.include() introduces only OC_SHARED
// into a QML script's scope while Node loads it with require().

var OC_SHARED = (function () {
  function num(value) {
    if (typeof value === "number") return isFinite(value) ? value : null
    if (typeof value === "string") {
      var s = value.trim()
      if (s === "") return null
      var n = Number(s)
      return isFinite(n) ? n : null
    }
    return null
  }

  // Neutralise angle brackets before handing a daemon-supplied string to a
  // sink whose textFormat the page cannot set (shared bar tooltip, StyledText).
  function plain(s) {
    if (s === null || s === undefined) return ""
    return String(s).replace(/</g, "‹").replace(/>/g, "›")
  }

  // The SMU power and current limits a profile may set (its tune.smu): the
  // ones that live in the PM table and, without one, cannot be read back,
  // so once applied they stay until reboot. Curve Optimizer is not one of
  // them (the daemon puts it back to 0 on Revert).
  var SMU_LIMIT_KEYS = ["fast_w", "slow_w", "stapm_w", "tctl_c", "tdc_a", "edc_a", "soc_tdc_a", "soc_edc_a"]

  // Whether applying profile `p` sets any SMU power/current/thermal limit
  // (reads its tune.smu). Curve Optimizer is excluded: it reverts to stock.
  function raisesSmuLimits(p) {
    var smu = p && p.tune && p.tune.smu ? p.tune.smu : null
    if (!smu) return false
    for (var i = 0; i < SMU_LIMIT_KEYS.length; i++) if (num(smu[SMU_LIMIT_KEYS[i]]) !== null) return true
    return false
  }

  // Whether the SMU's stock limits are unknown to the daemon: the PM table
  // is unreadable (caps.pm_table false) or no stock set was ever read
  // (smu.stock null). Then Keep/Revert and watchdog fallbacks cannot undo a
  // limit — only a reboot restores it.
  function stockUnreadable(st) {
    if (!st || !st.caps || !st.caps.smu) return false
    if (st.caps.pm_table === false) return true
    return !(st.smu && st.smu.stock)
  }

  // Whether a tune sets any non-zero Curve Optimizer value (all-core or per-core).
  function hasCo(tune) {
    var smu = tune && tune.smu ? tune.smu : null
    if (!smu) return false
    var all = num(smu.co_all)
    if (all !== null && all !== 0) return true
    var cores = smu.co_cores && typeof smu.co_cores === "object" ? smu.co_cores : {}
    for (var k in cores) {
      var v = num(cores[k])
      if (v !== null && v !== 0) return true
    }
    return false
  }

  function setsCo(p) {
    return hasCo(p ? p.tune : null)
  }

  // Whether a recorded CPU result was a per-core run: its `kind` (a newer
  // daemon), else, from before results carried one, the per-core run's
  // marks in its peaks (each core's clock, the busiest-core series).
  function isPerCoreRun(r) {
    if (!r || typeof r !== "object") return false
    if (r.kind) return r.kind === "cpu-per-core"
    var pk = r.peaks && typeof r.peaks === "object" ? r.peaks : null
    return !!pk && ((Array.isArray(pk.cores) && pk.cores.length > 0) || pk.cpu_mhz_series === "cpu_mhz_max")
  }

  // The profile's per-core record: its cpu_per_core_test (kept when an
  // all-core run follows), else a cpu_test that was a per-core run; null.
  function perCoreResult(p) {
    if (!p) return null
    if (p.cpu_per_core_test && typeof p.cpu_per_core_test === "object") return p.cpu_per_core_test
    return isPerCoreRun(p.cpu_test) ? p.cpu_test : null
  }

  // Sets Curve Optimizer and no per-core run passed on these settings.
  function perCoreUntested(p) {
    if (!setsCo(p)) return false
    var r = perCoreResult(p)
    return !(r && r.passed === true)
  }

  // A passed stability run shorter than this is tagged "short": it catches
  // gross faults, not the rare error a longer run would.
  var SHORT_TEST_SECONDS = 1800

  // omarchy-fand's profile ids as shown in the panel. "custom" reads "Edited"
  // only when running outside any profile; a profile's own curve is named
  // after that profile (Model.fanCurveState).
  var FAN_PROFILE_SHORT = { silent: "Quiet", balanced: "Normal", performance: "Cool", full: "Full", custom: "Edited" }

  // A fan's short name: the daemon's label without the word "fan"; board
  // "System fan N" headers map to "Case N" to match the case curve tabs.
  function fanName(f) {
    var s = plain(f && (f.label || f.id) || "")
    s = s.replace(/^System fan\s*/i, "Case ").replace(/\s*\bfan\b/i, "").trim()
    return s !== "" ? s : (f && f.role === "gpu" ? "GPU" : f && f.role === "cpu" ? "CPU" : "Fan")
  }

  // ---- client RPC classification & request router --------------------------

  var DISCONNECTED = "disconnected"

  // Read-only daemon commands. Any command not listed here (including unknown
  // future commands) is treated as a mutation (fail-closed) and must never
  // queue across reconnects.
  var READ_ONLY_COMMANDS = {
    subscribe: true,
    status: true,
    info: true,
    processes: true,
    history: true,
    csv: true,
    "export": true,
    metrics: true,
    probe: true,
    "optimize-status": true
  }

  function isMutationRequest(cmd, args) {
    var c = String(cmd === null || cmd === undefined ? "" : cmd).trim()
    if (c === "") return true
    if (Object.prototype.hasOwnProperty.call(READ_ONLY_COMMANDS, c)) return false
    if (c === "fans") {
      var inner = args && args.req && typeof args.req === "object" ? String(args.req.cmd || "") : ""
      return inner !== "status"
    }
    return true
  }

  // Pure request/reply state machine used by Client.qml and tested under node.
  // Disconnected requests fail immediately through their callback rather than
  // queueing across reconnects; disconnect fails all in-flight callbacks and
  // clears any unsent queue so a stress test or mutation can never flush
  // unexpectedly after a page closes or the daemon restarts.
  function createRequestRouter(hooks) {
    var h = hooks || {}
    var isConnected = typeof h.isConnected === "function" ? h.isConnected : function () { return false }
    var sendLine = typeof h.sendLine === "function" ? h.sendLine : function () {}
    var onEvent = typeof h.onEvent === "function" ? h.onEvent : function () {}
    var onError = typeof h.onError === "function" ? h.onError : function () {}
    var nextId = 1
    var callbacks = {}
    var queue = []

    function request(cmd, args, cb) {
      if (!isConnected()) {
        if (typeof cb === "function") cb(false, DISCONNECTED)
        return 0
      }
      var msg = { id: nextId, cmd: cmd }
      nextId += 1
      if (args) for (var k in args) if (k !== "id" && k !== "cmd") msg[k] = args[k]
      if (typeof cb === "function") callbacks[msg.id] = cb
      sendLine(JSON.stringify(msg) + "\n")
      return msg.id
    }

    function handleLine(data) {
      var text = String(data === null || data === undefined ? "" : data).trim()
      if (text === "") return
      var msg
      try { msg = JSON.parse(text) } catch (e) { onError("bad line from daemon"); return }
      if (!msg || typeof msg !== "object") return
      if (msg.event !== undefined) {
        onEvent(msg)
        return
      }
      if (msg.id !== undefined) {
        var cb = callbacks[msg.id]
        if (cb) {
          delete callbacks[msg.id]
          cb(msg.ok === true, msg.ok === true ? msg.result : String(msg.error || "request failed"))
        }
      }
    }

    function onConnected() {
      queue = []
      request("subscribe", null, function (ok, r) {
        if (!ok) onError("subscribe: " + r)
      })
    }

    function onDisconnected() {
      var waiting = queue
      queue = []
      for (var i = 0; i < waiting.length; i++) {
        if (waiting[i] && typeof waiting[i].cb === "function") waiting[i].cb(false, DISCONNECTED)
      }
      var cbs = callbacks
      callbacks = {}
      for (var id in cbs) cbs[id](false, DISCONNECTED)
    }

    return {
      request: request,
      handleLine: handleLine,
      onConnected: onConnected,
      onDisconnected: onDisconnected,
      pendingCount: function () { return Object.keys(callbacks).length },
      queueLength: function () { return queue.length }
    }
  }

  // ---- multi-monitor IPC routing helpers -----------------------------------

  // Pick the panel copy IPC should act on: the open one, else the one on
  // Hyprland's focused monitor, else null (caller falls back to itself).
  function pickIpcCopy(copies, focused) {
    var list = copies && copies.length !== undefined ? copies : []
    var f = String(focused || "")
    for (var i = 0; i < list.length; i++) {
      if (list[i] && list[i].opened === true) return list[i]
    }
    if (f !== "") {
      for (var j = 0; j < list.length; j++) {
        if (list[j] && String(list[j].screenName || "") === f) return list[j]
      }
    }
    return null
  }

  // Pick the panel copy for a page-specific IPC target (`pageKey`): prefers
  // the open copy showing `pageKey`, else the focused monitor's copy showing
  // `pageKey`, else null (caller falls back to its own page instance).
  function pickIpcPageCopy(copies, focused, pageKey) {
    var list = copies && copies.length !== undefined ? copies : []
    var f = String(focused || "")
    var key = String(pageKey || "")
    for (var i = 0; i < list.length; i++) {
      if (list[i] && list[i].opened === true && String(list[i].page || "") === key && list[i].currentPage)
        return list[i]
    }
    if (f !== "") {
      for (var j = 0; j < list.length; j++) {
        if (list[j] && String(list[j].screenName || "") === f && String(list[j].page || "") === key && list[j].currentPage)
          return list[j]
      }
    }
    return null
  }

  return {
    num: num,
    plain: plain,
    SMU_LIMIT_KEYS: SMU_LIMIT_KEYS,
    raisesSmuLimits: raisesSmuLimits,
    stockUnreadable: stockUnreadable,
    hasCo: hasCo,
    setsCo: setsCo,
    isPerCoreRun: isPerCoreRun,
    perCoreResult: perCoreResult,
    perCoreUntested: perCoreUntested,
    SHORT_TEST_SECONDS: SHORT_TEST_SECONDS,
    FAN_PROFILE_SHORT: FAN_PROFILE_SHORT,
    fanName: fanName,
    DISCONNECTED: DISCONNECTED,
    READ_ONLY_COMMANDS: READ_ONLY_COMMANDS,
    isMutationRequest: isMutationRequest,
    createRequestRouter: createRequestRouter,
    pickIpcCopy: pickIpcCopy,
    pickIpcPageCopy: pickIpcPageCopy
  }
})()

if (typeof module !== "undefined") {
  module.exports = OC_SHARED
}
