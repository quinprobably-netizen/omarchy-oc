const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const Shared = require("../lib/shared.js")
const M = require("../Model.js")
const A = require("../lib/auto.js")
const F = require("../lib/fans.js")
const T = require("../lib/test.js")

const pluginDir = path.join(__dirname, "..")

// ---- F7: deduplicated safety rules & constants -----------------------------

test("SMU_LIMIT_KEYS is shared across Shared, Model, and Auto and includes soc_tdc_a/soc_edc_a", () => {
  assert.strictEqual(M.SMU_LIMIT_KEYS, Shared.SMU_LIMIT_KEYS)
  assert.strictEqual(A.SMU_LIMIT_KEYS, Shared.SMU_LIMIT_KEYS)
  assert.deepEqual(Shared.SMU_LIMIT_KEYS, [
    "fast_w", "slow_w", "stapm_w", "tctl_c", "tdc_a", "edc_a", "soc_tdc_a", "soc_edc_a",
  ])
  for (const key of ["soc_tdc_a", "soc_edc_a"]) {
    const profile = { name: "soc-tuned", tune: { smu: { [key]: 55 } } }
    assert.equal(M.raisesSmuLimits(profile), true, `Model.raisesSmuLimits detects ${key}`)
    assert.equal(A.setsSmuLimits(profile), true, `Auto.setsSmuLimits detects ${key}`)
  }
})

test("stockUnreadable and limitsStickOnFallback both honor caps.pm_table === false even if smu.stock is non-null", () => {
  const pmFalseWithStock = {
    caps: { smu: true, pm_table: false },
    smu: { stock: { fast_limit: 88 } },
    active: "stock",
    profiles: [
      { name: "stock", tune: {} },
      { name: "soc", tune: { smu: { soc_edc_a: 70 } } },
    ],
  }
  assert.equal(Shared.stockUnreadable(pmFalseWithStock), true)
  assert.equal(M.stockUnreadable(pmFalseWithStock), true)
  assert.equal(A.limitsStickOnFallback(pmFalseWithStock), true)
  assert.equal(A.limitsNoteShown(pmFalseWithStock), true, "fallback warning shown for soc_edc_a when pm_table is false")

  const words = {
    "safety.revert.hint": "unless you press Keep",
    "safety.revert.hint.limits": "power limits stay until reboot",
  }
  const revertText = A.revertHint(k => words[k], pmFalseWithStock).replace(/\u00a0/g, " ")
  assert.equal(revertText, "unless you press Keep\npower limits stay until reboot")

  const readable = {
    caps: { smu: true, pm_table: true },
    smu: { stock: { fast_limit: 88 } },
    active: "stock",
    profiles: pmFalseWithStock.profiles,
  }
  assert.equal(M.stockUnreadable(readable), false)
  assert.equal(A.limitsStickOnFallback(readable), false)
  assert.equal(A.limitsNoteShown(readable), false)

  const noSmu = { caps: { smu: false, pm_table: false }, smu: { stock: null } }
  assert.equal(M.stockUnreadable(noSmu), false)
  assert.equal(A.limitsStickOnFallback(noSmu), false)
})

test("shared constants and helpers stay identical across Model, Fans, and Test", () => {
  assert.equal(M.SHORT_TEST_SECONDS, 1800)
  assert.strictEqual(M.SHORT_TEST_SECONDS, T.SHORT_SECONDS)
  assert.strictEqual(M.SHORT_TEST_SECONDS, Shared.SHORT_TEST_SECONDS)

  assert.strictEqual(M.FAN_PROFILE_SHORT, Shared.FAN_PROFILE_SHORT)
  assert.strictEqual(F.PROFILE_NAMES, Shared.FAN_PROFILE_SHORT)
  assert.strictEqual(F.PROFILE_SHORT, Shared.FAN_PROFILE_SHORT)

  for (const fan of [
    { label: "System fan 1", role: "case" },
    { label: "CPU fan", role: "cpu" },
    { label: "<b>GPU fan</b>", role: "gpu" },
    { id: "", role: "gpu" },
  ]) {
    assert.equal(M.fanName(fan), Shared.fanName(fan))
    assert.equal(F.fanName(fan), Shared.fanName(fan))
  }

  const coProfile = {
    tune: { smu: { co_cores: { 2: -15 } } },
    cpu_test: { kind: "cpu", passed: true, seconds: 1800 },
  }
  assert.equal(M.setsCo(coProfile), true)
  assert.equal(T.hasCo(coProfile.tune), true)
  assert.equal(M.perCoreUntested(coProfile), true)
  assert.equal(T.perCoreUntested(coProfile), true)
})

// ---- safety confirmation (armBeforeApply) & Curve Optimizer revert-to-stock -

test("armBeforeApply protects two-click apply for all SMU limits including soc_tdc_a/soc_edc_a, but never CO-only", () => {
  const st = {
    active: "stock",
    caps: { smu: true, pm_table: false },
    smu: { stock: { fast_limit: 88 } },
    profiles: [
      { name: "stock", tune: {} },
      { name: "ppt", tune: { smu: { fast_w: 120 } } },
      { name: "soc-tdc", tune: { smu: { soc_tdc_a: 60 } } },
      { name: "soc-edc", tune: { smu: { soc_edc_a: 80 } } },
      { name: "co-only", tune: { smu: { co_all: -15, co_cores: { 0: -20 } } } },
    ],
  }

  for (const name of ["ppt", "soc-tdc", "soc-edc"]) {
    assert.equal(M.armBeforeApply(st, name), true, `${name} requires two-click arming`)
    assert.equal(M.rowAction(st, name, ""), "arm", `${name} first click arms`)
    assert.equal(M.rowAction(st, name, name), "apply", `${name} second click applies`)
  }

  // Curve Optimizer reverts to stock (0), so it must NOT trigger holds-until-reboot arming.
  assert.equal(M.armBeforeApply(st, "co-only"), false)
  assert.equal(M.rowAction(st, "co-only", ""), "apply")
  assert.equal(M.rowAction(st, "stock", ""), "none", "active profile never re-applies")

  // Readable PM table with stock snapshot needs no arming.
  const readable = { ...st, caps: { smu: true, pm_table: true } }
  assert.equal(M.armBeforeApply(readable, "soc-tdc"), false)
  assert.equal(M.rowAction(readable, "soc-tdc", ""), "apply")
})

// ---- staging logic & Curve Optimizer revert-to-stock -----------------------

test("staging logic separates safe/risky edits, preserves CO revert-to-stock, retargets across forks, and warns on unreadable stock", () => {
  // Curve Optimizer at 0 or cleared reverts to stock (safe, not risky); non-zero is risky.
  assert.equal(M.isRisky("smu.co_all", 0, 150), false)
  assert.equal(M.isRisky("smu.co_cores.1", 0, 150), false)
  assert.equal(M.isRisky("smu.co_all", null, 150), false)
  assert.equal(M.isRisky("smu.co_all", -15, 150), true)
  assert.equal(M.isRisky("smu.soc_tdc_a", 60, 150), true)
  assert.equal(M.isRisky("smu.soc_edc_a", 80, 150), true)
  assert.equal(M.isRisky("smu.soc_tdc_a", "stock", 150), false)

  let staged = M.emptyStaged()
  staged = M.stage(staged, "performance", "smu.soc_tdc_a", 60)
  staged = M.stage(staged, "performance", "smu.co_all", -10)
  assert.equal(M.stagedCount(staged), 2)

  // Forking built-in -> custom retargets staged edits without dropping them.
  const retargeted = M.retarget(staged, "custom")
  assert.equal(retargeted.profile, "custom")
  assert.deepEqual(retargeted.changes, { "smu.soc_tdc_a": 60, "smu.co_all": -10 })

  // Offline ("") retains previous target so staged set isn't corrupted.
  assert.equal(M.retarget(retargeted, "").profile, "custom")

  // Unstaging a reverted key leaves only remaining risky keys.
  const onlySoc = M.unstage(retargeted, "smu.co_all")
  assert.deepEqual(onlySoc.changes, { "smu.soc_tdc_a": 60 })

  // Apply request targets active profile with apply:true.
  assert.deepEqual(M.applyRequest(retargeted, "custom"), {
    profile: "custom",
    changes: { "smu.soc_tdc_a": 60, "smu.co_all": -10 },
    apply: true,
  })

  // Partial failure keeps only failed keys; clean report clears staged.
  const partial = M.keepFailedStaged(retargeted, { "smu.soc_tdc_a": "SMU refused" })
  assert.deepEqual(partial.changes, { "smu.soc_tdc_a": 60 })
  assert.deepEqual(M.keepFailedStaged(retargeted, {}).changes, {})

  // stageBarView warns "holds" vs "keep" vs "both" when pm_table === false.
  const st = {
    active: "custom",
    confirm_seconds: 20,
    caps: { smu: true, pm_table: false },
    smu: { stock: { fast_limit: 88 } },
    profiles: [{ name: "custom", tune: {} }],
  }
  const labels = { "smu.soc_tdc_a": "SoC TDC", co_all: "CO all" }
  const words = { holds: "holds until reboot", keep: "reverts in %1 s", both: "CO reverts in %1 s · limits hold", stock: "stock" }
  assert.equal(M.stageBarView(st, onlySoc, labels, words).does, "holds until reboot")
  assert.equal(M.stageBarView(st, M.stage(M.emptyStaged(), "custom", "smu.co_all", -10), labels, words).does, "reverts in 20 s")
  assert.equal(M.stageBarView(st, retargeted, labels, words).does, "CO reverts in 20 s · limits hold")
})

// ---- F2: disconnected mutation requests fail immediately -------------------

test("isMutationRequest classifies read-only vs mutation RPC commands fail-closed", () => {
  for (const [cmd, args] of [
    ["subscribe", null],
    ["status", null],
    ["info", null],
    ["processes", null],
    ["history", { seconds: 60 }],
    ["csv", null],
    ["export", null],
    ["metrics", null],
    ["probe", null],
    ["optimize-status", null],
    ["fans", { req: { cmd: "status" } }],
  ]) {
    assert.equal(M.isMutationRequest(cmd, args), false, `${cmd} is read-only`)
  }

  for (const [cmd, args] of [
    ["test-start", { kind: "cpu", seconds: 120 }],
    ["test-stop", null],
    ["edit", { profile: "custom", changes: { "cpu.epp": "power" } }],
    ["apply", { profile: "max" }],
    ["confirm", null],
    ["revert", null],
    ["clear-alert", null],
    ["delete", { profile: "old" }],
    ["watchdog", { enabled: false }],
    ["confirm-seconds", { seconds: 60 }],
    ["base", { profile: "stock" }],
    ["boot", { enabled: true }],
    ["auto", { enabled: true }],
    ["rule-add", { matcher: "gamemode", profile: "max" }],
    ["rule-del", { index: 0 }],
    ["rule-set", { index: 0, profile: "stock" }],
    ["optimize-start", null],
    ["optimize-stop", null],
    ["optimize-resume", null],
    ["fans", { req: { cmd: "calibrate" } }],
    ["fans", { req: { cmd: "set_mode", mode: "auto" } }],
    ["fans", null],
    ["unknown-future-cmd", null],
    ["", null],
  ]) {
    assert.equal(M.isMutationRequest(cmd, args), true, `${cmd} is a mutation`)
  }
})

test("createRequestRouter fails disconnected mutations immediately and never flushes them on reconnect", () => {
  let connected = false
  const sent = []
  const events = []
  const errors = []

  const router = M.createRequestRouter({
    isConnected: () => connected,
    sendLine: line => sent.push(JSON.parse(line)),
    onEvent: ev => events.push(ev),
    onError: err => errors.push(err),
  })

  // While offline, every mutation must fail immediately through its callback
  // and must NOT be queued or sent.
  const calls = [
    ["test-start", { kind: "cpu", seconds: 120 }],
    ["test-stop", null],
    ["apply", { profile: "max" }],
    ["edit", { profile: "custom", changes: { "smu.co_all": -10 }, apply: true }],
    ["confirm", null],
    ["revert", null],
    ["delete", { profile: "old" }],
    ["watchdog", { enabled: false }],
    ["fans", { req: { cmd: "calibrate" } }],
  ]
  for (const [cmd, args] of calls) {
    let called = false
    const id = router.request(cmd, args, (ok, err) => {
      called = true
      assert.equal(ok, false, `${cmd} fails while disconnected`)
      assert.equal(err, M.DISCONNECTED, `${cmd} reports DISCONNECTED`)
    })
    assert.equal(called, true, `${cmd} callback fires synchronously`)
    assert.equal(id, 0, `${cmd} does not allocate an in-flight wire id`)
  }
  assert.equal(sent.length, 0)
  assert.equal(router.pendingCount(), 0)
  assert.equal(router.queueLength(), 0)

  // Reconnecting sends ONLY subscribe — none of the earlier mutations flush.
  connected = true
  router.onConnected()
  assert.deepEqual(sent.map(m => m.cmd), ["subscribe"])
  assert.equal(router.queueLength(), 0)

  // Fresh test-start while connected goes out; disconnecting mid-flight fails
  // its callback immediately and clears all pending callbacks.
  let inflightResult = null
  const testId = router.request("test-start", { kind: "cpu", seconds: 120 }, (ok, res) => {
    inflightResult = { ok, res }
  })
  assert.ok(testId > 0)
  assert.equal(sent[sent.length - 1].cmd, "test-start")
  assert.equal(router.pendingCount(), 2, "subscribe + test-start in flight")

  connected = false
  router.onDisconnected()
  assert.deepEqual(inflightResult, { ok: false, res: M.DISCONNECTED })
  assert.equal(router.pendingCount(), 0)
  assert.equal(router.queueLength(), 0)

  // Reconnecting again sends ONLY subscribe (never replays test-start).
  sent.length = 0
  connected = true
  router.onConnected()
  assert.deepEqual(sent.map(m => m.cmd), ["subscribe"])

  // A normal reply and pushed event work once connected.
  let reply = null
  const okId = router.request("apply", { profile: "balanced" }, (ok, res) => { reply = { ok, res } })
  router.handleLine(JSON.stringify({ id: okId, ok: true, result: { profile: "balanced" } }))
  assert.deepEqual(reply, { ok: true, res: { profile: "balanced" } })
  router.handleLine(JSON.stringify({ event: "status", active: "balanced" }))
  assert.equal(events.length, 1)
  assert.equal(events[0].active, "balanced")
})

// ---- F23 & F12: multi-monitor IPC routing, singleton wiring, dead components

test("pickIpcCopy and pickIpcPageCopy route IPC to the open or focused monitor copy", () => {
  const page1 = { id: "page1" }
  const page2 = { id: "page2" }
  const m1 = { screenName: "DP-1", opened: false, page: "test", currentPage: page1 }
  const m2 = { screenName: "DP-2", opened: true, page: "test", currentPage: page2 }
  const m2Home = { screenName: "DP-2", opened: true, page: "home", currentPage: page2 }

  // Open copy beats focused monitor.
  assert.strictEqual(M.pickIpcCopy([m1, m2], "DP-1"), m2)
  assert.strictEqual(M.pickIpcPageCopy([m1, m2], "DP-1", "test"), m2)

  // With nothing open, focused monitor wins.
  const m2Closed = { ...m2, opened: false }
  assert.strictEqual(M.pickIpcCopy([m1, m2Closed], "DP-2"), m2Closed)
  assert.strictEqual(M.pickIpcPageCopy([m1, m2Closed], "DP-2", "test"), m2Closed)

  // If the open copy is on a different page, pickIpcPageCopy does not return
  // the wrong page; it falls through to a focused match or null (caller fallback).
  assert.strictEqual(M.pickIpcPageCopy([m1, m2Home], "DP-2", "test"), null)
  assert.strictEqual(M.pickIpcPageCopy([m1, m2Home], "DP-1", "test"), m1)

  // Missing focused monitor or empty copies cleanly returns null.
  assert.strictEqual(M.pickIpcCopy([m1, m2Closed], ""), null)
  assert.strictEqual(M.pickIpcCopy([], "DP-1"), null)
})

test("singleton Client, multi-monitor IPC routing, and removed unused components are wired cleanly", () => {
  const qmldir = fs.readFileSync(path.join(pluginDir, "qmldir"), "utf8")
  assert.match(qmldir, /^singleton Client 1\.0 Client\.qml$/m)

  const clientQml = fs.readFileSync(path.join(pluginDir, "Client.qml"), "utf8")
  assert.match(clientQml, /^pragma Singleton/m)
  assert.match(clientQml, /Model\.createRequestRouter/)
  assert.match(clientQml, /property var staged:/)
  assert.match(clientQml, /property var liveChanges:/)

  const panelQml = fs.readFileSync(path.join(pluginDir, "Panel.qml"), "utf8")
  assert.doesNotMatch(panelQml, /\bClient\s*\{/, "Panel.qml must use singleton Client, never per-monitor Client {}")
  assert.match(panelQml, /readonly property var client: Client/)
  for (const fn of ["open", "close", "toggle", "page", "keep", "revert", "live", "edit"]) {
    assert.match(panelQml, new RegExp(`function ${fn}\\([^)]*\\):\\s*void\\s*\\{[^}]*root\\.ipcCopy\\(\\)`),
      `Panel.qml ShellIpc.${fn} routes through root.ipcCopy()`)
  }

  const autoQml = fs.readFileSync(path.join(pluginDir, "pages/Auto.qml"), "utf8")
  assert.match(autoQml, /ipcPage\("safety", page\)/)

  const testQml = fs.readFileSync(path.join(pluginDir, "pages/Test.qml"), "utf8")
  assert.match(testQml, /ipcPage\("test", page\)/)
  assert.match(testQml, /function start\(kind: string, minutes: string\): string/)
  assert.match(testQml, /function stop\(\): string/)

  // F12: unused RowLabel.qml and SectionLabel.qml are deleted.
  assert.equal(fs.existsSync(path.join(pluginDir, "components/RowLabel.qml")), false)
  assert.equal(fs.existsSync(path.join(pluginDir, "components/SectionLabel.qml")), false)
})
