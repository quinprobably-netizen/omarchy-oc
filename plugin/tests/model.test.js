const test = require("node:test")
const assert = require("node:assert/strict")
const M = require("../Model.js")

// A trimmed copy of one daemon status event (see src/daemon.rs Core::status).
const status = {
  event: "status", time: 1000, active: "performance", base: "balanced",
  auto_profile: null, auto_switch: false, boot_apply: true,
  pending: null, message: "", alert: null,
  caps: { smu: true, gpu: true, fans: true },
  cpu: {
    model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics",
    reading: { mhz_avg: 4563.4, mhz_max: 5100, temp: 71.125, util: 12.5, package_w: 38.2 },
    knobs: { epp: "performance" },
    cores: [{ core: 0, tier: "fast", cpu: 0 }, { core: 1, tier: "dense", cpu: 2 }],
  },
  smu: { limits: { fast_limit: 120 }, stock: null, applied: {}, needs_reboot: [] },
  gpu: {
    name: "Arc A580",
    reading: { act_mhz: 2400, temp: 52.4, power_w: 141.2, vram_used_mib: 7000, busy: 90 },
    knobs: { power_w: 190, max_mhz: 2400, min_mhz: 600 },
    procs: [], stock_power_w: 150,
  },
  mem: { reading: { used_pct: 57.3, used_mib: 9011, total_mib: 15591 } },
  fans: {
    available: true, profile: "performance",
    fans: [
      { id: "pwm1", label: "CPU fan", role: "cpu", rpm: 1662, percent: 60 },
      { id: "pwm2", label: "System fan 1", role: "case", rpm: 1599, percent: 60 },
      { id: "gpu", label: "GPU fan", role: "gpu", rpm: 3059, percent: null },
    ],
  },
  profiles: [
    { name: "stock", builtin: true, risky: false, confirmed: false, crashes: 0 },
    { name: "balanced", builtin: true, risky: false, confirmed: false, crashes: 0 },
    { name: "performance", builtin: true, risky: false, confirmed: false, crashes: 0 },
    { name: "max", builtin: true, risky: true, confirmed: false, crashes: 1 },
    { name: "custom", builtin: false, risky: true, confirmed: true, crashes: 0 },
  ],
  rules: [{ match: "process:Cyberpunk2077.exe", profile: "max" }],
  watchdog: { enabled: true, fallback: "stock" },
  confirm_seconds: 20,
  history: { t: [1, 2, 3], series: { cpu_mhz: [4000, null, 4500], cpu_temp: [70, 71, 72] } },
}

test("isRisky mirrors the daemon's key_is_risky", () => {
  assert.equal(M.isRisky("smu.co_all", -10, 150), true)
  assert.equal(M.isRisky("smu.fast_w", 120, 150), true)
  assert.equal(M.isRisky("cpu.epp", "power", 150), false)
  assert.equal(M.isRisky("gpu.power_w", 160, 150), true)
  assert.equal(M.isRisky("gpu.power_w", 140, 150), false)
  assert.equal(M.isRisky("gpu.power_w", 150.4, 150), false, "within half a watt of stock")
  assert.equal(M.isRisky("gpu.power_w", 140, null), true, "stock unknown")
  assert.equal(M.isRisky("gpu.power_w", "160", 150), true, "numeric string")
  assert.equal(M.isRisky("gpu.max_mhz", 2400, 150), false)
  assert.equal(M.isRisky("fans.profile", "silent", 150), false)
})

test("isRisky: Curve Optimizer at 0 is stock, so it is safe", () => {
  assert.equal(M.isRisky("smu.co_all", 0, 150), false)
  assert.equal(M.isRisky("smu.co_all", "0", 150), false)
  assert.equal(M.isRisky("smu.co_cores.3", 0, 150), false)
  assert.equal(M.isRisky("smu.co_cores.3", -5, 150), true)
  assert.equal(M.isRisky("smu.co_all", -1, 150), true)
})

test("isRisky: clearing a key is never risky", () => {
  for (const v of [null, undefined, "", "stock", "null"]) {
    assert.equal(M.isRisky("smu.fast_w", v, 150), false, `clear with ${JSON.stringify(v)}`)
    assert.equal(M.isRisky("gpu.power_w", v, null), false, `clear with ${JSON.stringify(v)}`)
  }
})

test("stageKeepsProfile", () => {
  let s = M.stage({ profile: "", changes: {} }, "custom", "smu.co_all", -10)
  s = M.stage(s, "custom", "smu.fast_w", 120)
  assert.equal(s.profile, "custom")
  assert.equal(M.stagedCount(s), 2)
  assert.deepEqual(s.changes, { "smu.co_all": -10, "smu.fast_w": 120 })
  // The staged set follows the active profile (R22): staging against
  // another one keeps what is there and re-targets it.
  const other = M.stage(s, "other", "smu.tctl_c", 90)
  assert.equal(other.profile, "other")
  assert.equal(M.stagedCount(other), 3)
  assert.deepEqual(other.changes, { "smu.co_all": -10, "smu.fast_w": 120, "smu.tctl_c": 90 })
  assert.equal(M.stagedCount(s), 2, "input untouched")
  assert.equal(M.stagedCount(null), 0)
})

test("stage overwrites the same key", () => {
  let s = M.stage({ profile: "custom", changes: {} }, "custom", "smu.co_all", -10)
  s = M.stage(s, "custom", "smu.co_all", -15)
  assert.deepEqual(s.changes, { "smu.co_all": -15 })
})

test("splitEdit separates safe from risky changes", () => {
  const r = M.splitEdit({ "cpu.epp": "power", "smu.co_all": -10, "gpu.power_w": 140, "smu.fast_w": 120, "smu.co_cores.2": 0 }, 150)
  assert.deepEqual(r.safe, { "cpu.epp": "power", "gpu.power_w": 140, "smu.co_cores.2": 0 })
  assert.deepEqual(r.risky, { "smu.co_all": -10, "smu.fast_w": 120 })
  assert.deepEqual(M.splitEdit({}, 150), { safe: {}, risky: {} })
  assert.deepEqual(M.splitEdit(null, 150), { safe: {}, risky: {} })
})

test("plainNeutralisesMarkup", () => {
  const p = M.plain("<img src=x>")
  assert.equal(p.indexOf("<"), -1)
  assert.equal(p.indexOf(">"), -1)
  assert.equal(p, "‹img src=x›")
  assert.equal(M.plain(null), "")
  assert.equal(M.plain(42), "42")
})

test("fmt", () => {
  assert.equal(M.fmt(null), "—")
  assert.equal(M.fmt(undefined), "—")
  assert.equal(M.fmt(NaN), "—")
  assert.equal(M.fmt("x"), "—")
  assert.equal(M.fmt(71.125, 0, "°"), "71°")
  assert.equal(M.fmt(71.125, 1, " W"), "71.1 W")
  assert.equal(M.fmt(4563), "4563")
})

test("suggestCo moves 5 toward zero and never past it", () => {
  assert.equal(M.suggestCo(-20), -15)
  assert.equal(M.suggestCo(-3), 0)
  assert.equal(M.suggestCo(0), 0)
  assert.equal(M.suggestCo(null), 0)
})

test("profileIcon", () => {
  assert.equal(M.profileIcon("stock"), "\u{F02DC}")
  assert.equal(M.profileIcon("eco"), "\u{F032A}")
  assert.equal(M.profileIcon("balanced"), "\u{F0F85}")
  assert.equal(M.profileIcon("performance"), "\u{F04C5}")
  assert.equal(M.profileIcon("max"), "\u{F140B}")
  assert.equal(M.profileIcon("custom"), "\u{F0493}")
  assert.equal(M.profileIcon("anything"), "\u{F0493}")
})

test("reconnect schedules the retry 2 s out", () => {
  const r = M.reconnect({ retryAt: 0, attempts: 3 }, 10000)
  assert.equal(r.retryAt, 12000)
  assert.equal(M.reconnect(null, 500).retryAt, 2500)
})

test("pendingInfo: what the Keep/Revert bar shows, null when nothing is pending", () => {
  assert.equal(M.pendingInfo(status), null)
  assert.equal(M.pendingInfo(null), null)
  const p = M.pendingInfo({ ...status, pending: { profile: "custom", previous: "stock", remaining: 14.6 } })
  assert.deepEqual(p, { profile: "custom", label: "custom", remaining: 15 })
  assert.deepEqual(M.pendingInfo({ ...status, pending: { profile: "max", remaining: -2 } }), { profile: "max", label: "Max", remaining: 0 })
  assert.equal(M.pendingInfo({ ...status, pending: { profile: "<b>x</b>", remaining: 3 } }).label, "‹b›x‹/b›", "neutralised for the bar")
})

test("barLabel", () => {
  assert.equal(M.barLabel({ ...status, pending: { profile: "custom", previous: "stock", remaining: 14 } }, true, "Temps"), "KEEP 14s")
  assert.equal(M.barLabel(status, false, "Temps"), "OC offline")
  assert.equal(M.barLabel(null, false, "Temps"), "OC offline")
  assert.equal(M.barLabel(status, true, "Temps"), "\u{F04C5} 71° · 52°")
  assert.equal(M.barLabel(status, true, "Clocks"), "\u{F04C5} 4.6G · 2.4G")
  assert.equal(M.barLabel(status, true, "Icon"), "\u{F04C5}")
  const noGpu = { ...status, gpu: null }
  assert.equal(M.barLabel(noGpu, true, "Temps"), "\u{F04C5} 71° · —")
})

test("tooltip", () => {
  assert.equal(M.tooltip(status, false), "omarchy-ocd is not running")
  const t = M.tooltip(status, true)
  assert.match(t, /^Perf/)
  assert.ok(t.indexOf("4563 MHz") >= 0)
  assert.ok(t.indexOf("Arc A580") >= 0)
  const p = M.tooltip({ ...status, pending: { profile: "custom", previous: "stock", remaining: 14 } }, true)
  assert.ok(p.indexOf("14 s") >= 0)
  const a = M.tooltip({ ...status, alert: "CPU 99 °C <b>hot</b>" }, true)
  assert.ok(a.indexOf("<b>") < 0, "alert text is neutralised for the shared tooltip sink")
})

test("nextFavourite cycles and wraps", () => {
  assert.equal(M.nextFavourite("eco,balanced,max", "balanced"), "max")
  assert.equal(M.nextFavourite("eco,balanced,max", "max"), "eco")
  assert.equal(M.nextFavourite("eco, balanced ,max", "eco"), "balanced")
  assert.equal(M.nextFavourite("eco,balanced,max", "custom"), "eco", "not a favourite: start over")
  assert.equal(M.nextFavourite("", "custom"), "")
})

test("profile labels and rows", () => {
  assert.equal(M.profileLabel("performance"), "Perf")
  assert.equal(M.profileLabel("stock"), "Stock")
  assert.equal(M.profileLabel("custom"), "custom")
  assert.equal(M.profileLabel("my-oc"), "my-oc")
  const rows = M.profileRows(status)
  assert.deepEqual(rows.builtins.map(c => c.name), ["stock", "balanced", "performance", "max"])
  assert.deepEqual(rows.mine.map(c => c.name), ["custom"], "the user's own below the built-ins")
  assert.equal(rows.builtins[2].on, true)
  assert.equal(rows.builtins[3].neverKept, true, "risky and never kept")
  assert.equal(rows.mine[0].neverKept, false, "risky but kept through a Keep/Revert window")
  assert.deepEqual(M.profileRows(null), { builtins: [], mine: [] })
})

test("Home's Safety line: the watchdog, then 'Automation off' / 'Automation on · N rules', an urgent alert for errors or a recent trip", () => {
  const strings = require("../i18n/en.json")
  const t = k => strings[k]
  const tn = (k, n) => { const v = strings[k]; return typeof v === "object" ? (n === 1 ? v.one : v.other) : v }
  const wd = { enabled: true, cpu_max_c: 98, gpu_max_c: 100, last_trip: null }
  const rules = [{ matcher: "steam", profile: "max" }, { matcher: "blender", profile: "performance" }]
  assert.deepEqual(M.homeSafety({ ...status, watchdog: wd, rules }, t, tn), { summary: "Watchdog on · Automation off", alert: "" },
    "off, however many rules there are")
  assert.deepEqual(M.homeSafety({ ...status, watchdog: { ...wd, enabled: false }, auto_switch: true, rules }, t, tn),
    { summary: "Watchdog off · Automation on · 2 rules", alert: "" })
  assert.equal(M.homeSafety({ ...status, watchdog: wd, auto_switch: true, rules: rules.slice(1) }, t, tn).summary,
    "Watchdog on · Automation on · 1 rule")
  assert.equal(M.homeSafety({ ...status, watchdog: wd, auto_switch: true, rules: [] }, t, tn).summary,
    "Watchdog on · Automation on · no rules", "on with nothing to switch")
  assert.equal(M.homeSafety({ ...status, watchdog: wd, auto_switch: true, auto_profile: "max", rules }, t, tn).summary,
    "Watchdog on · Automation on · 2 rules → Max", "the profile a rule chose, by its label")
  assert.equal(M.homeSafety({ ...status, watchdog: wd, auto_switch: true, auto_profile: "<b>", rules }, t, tn).summary,
    "Watchdog on · Automation on · 2 rules → ‹b›", "neutralised")
  assert.equal(M.homeSafety({ ...status, watchdog: wd, auto_switch: true, auto_profile: "custom", rules }, t, tn).summary,
    "Watchdog on · Automation on · 2 rules → Custom")
  const trip = { ...status, watchdog: { ...wd, last_trip: { time: 1000 - 7200, reason: "cpu_temp", value: 99, to: "stock" } } }
  assert.deepEqual(M.homeSafety(trip, t, tn), { summary: "Watchdog on · Automation off", alert: "Tripped 2 h ago" })
  const old = { ...trip, time: 1000 + 2 * 86400 }
  assert.equal(M.homeSafety(old, t, tn).alert, "", "a trip more than a day ago is the tooltip's")
  assert.equal(M.homeSafety({ ...trip, health: { mce: 1, gpu_hangs: 0 } }, t, tn).alert, "1 MCE", "a real fault outranks the trip; zero counts left out")
  assert.equal(M.homeSafety({ ...trip, health: { mce: 2, gpu_hangs: 1 } }, t, tn).alert, "2 MCE · 1 GPU reset")
  assert.equal(M.homeSafety({ ...trip, health: { mce: 0, gpu_hangs: 3 } }, t, tn).alert, "3 GPU resets")
  assert.deepEqual(M.homeSafety({ ...status, watchdog: null }, t, tn), { summary: "Automation off", alert: "" }, "no watchdog block: no watchdog word")
  assert.deepEqual(M.homeSafety(null, t, tn), { summary: "", alert: "" })
})

test("daemon messages name profiles by their label", () => {
  const st = { ...status, profiles: [...status.profiles, { name: "co-test", builtin: false }] }
  assert.equal(M.daemonMessage(st, 'Applied "performance"'), "Applied Perf")
  assert.equal(M.daemonMessage(st, 'Reverted to "balanced" (timeout)'), "Reverted to Balanced (timeout)")
  assert.equal(M.daemonMessage(st, 'Kept "co-test"'), "Kept co-test")
  assert.equal(M.daemonMessage(st, 'Auto: back to "stock"'), "Auto: back to Stock")
  assert.equal(M.daemonMessage(st, 'Applied "max" with 1 error(s): smu "fast" refused'), 'Applied Max with 1 error(s): smu "fast" refused', "other quoted text stays")
  assert.equal(M.daemonMessage(null, 'Applied "eco"'), "Applied Eco", "built-ins without a status")
  assert.equal(M.daemonMessage(st, "<b>"), "‹b›")
  assert.equal(M.daemonMessage(st, ""), "")
  assert.equal(M.daemonMessage(st, null), "")
})

test("historySpan: the sparkline window from the samples carried (one per second)", () => {
  assert.equal(M.historySpan({ history: { t: new Array(120).fill(0), series: {} } }), "2 min")
  assert.equal(M.historySpan({ history: { t: new Array(90).fill(0), series: {} } }), "1.5 min")
  assert.equal(M.historySpan({ history: { t: new Array(45).fill(0), series: {} } }), "45 s", "a young daemon: fewer samples, a shorter window")
  assert.equal(M.historySpan({ history: { series: { cpu_mhz: [1, 2, 3] } } }), "3 s", "no t: the longest series")
  assert.equal(M.historySpan(status), "3 s")
  assert.equal(M.historySpan({}), "")
  assert.equal(M.historySpan(null), "")
})

test("series pulls a history series as numbers", () => {
  assert.deepEqual(M.series(status, "cpu_mhz"), [4000, NaN, 4500])
  assert.deepEqual(M.series(status, "nope"), [])
  assert.deepEqual(M.series(null, "cpu_mhz"), [])
})

// ---- CPU page (Task 5) -----------------------------------------------------

// The 6-core status fixture: 2 Zen 4 cores (fast) and 4 Zen 4c (dense).
const status6 = {
  ...status,
  active: "custom",
  caps: { smu: false, smu_error: "host bridge config space: Permission denied (os error 13)", pm_table: false, pm_error: null },
  cpu: {
    model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics",
    reading: { mhz_avg: 3506, mhz_max: 5249, temp: 71.125, package_w: 38.2 },
    knobs: {
      pstate_mode: "active", pstate_modes: ["active", "passive", "guided"],
      governor: "performance", governors: ["performance", "powersave"],
      epp: "performance", epps: ["performance"],
      boost: true, smt: "on", has_dense: true,
      idle_states: [{ name: "POLL", disabled: false }, { name: "C1", disabled: false }, { name: "C2", disabled: false }, { name: "C3", disabled: false }],
    },
    cores: [
      { core: 0, tier: "fast", cpu: 0 }, { core: 1, tier: "dense", cpu: 1 }, { core: 2, tier: "dense", cpu: 2 },
      { core: 3, tier: "dense", cpu: 3 }, { core: 4, tier: "fast", cpu: 4 }, { core: 5, tier: "dense", cpu: 5 },
    ],
  },
  smu: { limits: null, stock: null, applied: {}, needs_reboot: [] },
}

const smuLive = {
  limits: { table_version: 1, stapm_limit: 65, stapm_value: 30, fast_limit: 88, fast_value: 38, slow_limit: 75, slow_value: 36, tctl_limit: 95, tctl_value: 71, tdc_limit: 60, tdc_value: 20, edc_limit: 90, edc_value: 25 },
  stock: { table_version: 1, stapm_limit: 65, fast_limit: 88, slow_limit: 75, tctl_limit: 95, tdc_limit: 60, edc_limit: 90 },
  applied: {},
}

test("limitRow maps a PM-table row to value/stock/use with the daemon's bounds", () => {
  assert.deepEqual(M.limitRow(smuLive, "fast"), { value: 88, stock: 88, use: 38, min: 10, max: 200 })
  assert.deepEqual(M.limitRow(smuLive, "tctl"), { value: 95, stock: 95, use: 71, min: 60, max: 100 })
  assert.deepEqual(M.limitRow(smuLive, "tdc"), { value: 60, stock: 60, use: 20, min: 10, max: 250 })
  assert.deepEqual(M.limitRow(smuLive, "edc"), { value: 90, stock: 90, use: 25, min: 10, max: 250 })
})

test("limitRow returns nulls when the PM table is unavailable", () => {
  assert.deepEqual(M.limitRow({ limits: null, stock: null }, "fast"), { value: null, stock: null, use: null, min: 10, max: 200 })
  assert.deepEqual(M.limitRow(null, "slow"), { value: null, stock: null, use: null, min: 10, max: 200 })
  // Stock is read even when the live table is gone (lockdown after boot).
  const r = M.limitRow({ limits: null, stock: smuLive.stock }, "fast")
  assert.deepEqual(r, { value: null, stock: 88, use: null, min: 10, max: 200 })
})

test("shownLimit: staged wins, then the profile, then the hardware", () => {
  assert.equal(M.shownLimit({ "smu.fast_w": 110 }, "smu.fast_w", 100, 88), 110)
  assert.equal(M.shownLimit({}, "smu.fast_w", 100, 88), 100)
  assert.equal(M.shownLimit({}, "smu.fast_w", null, 88), 88)
  assert.equal(M.shownLimit(null, "smu.fast_w", null, null), null)
  // A staged clear shows the hardware value again, not the profile's.
  assert.equal(M.shownLimit({ "smu.fast_w": null }, "smu.fast_w", 100, 88), 88)
})

test("coreTiles: 6 tiles, tiers, CO from co_cores falling back to co_all", () => {
  const tune = { cpu: {}, smu: { co_all: -10, co_cores: { "2": -20 } } }
  const tiles = M.coreTiles(status6, tune)
  assert.equal(tiles.length, 6)
  assert.deepEqual(tiles.map(t => t.core), [0, 1, 2, 3, 4, 5])
  assert.deepEqual(tiles.map(t => t.tier), ["fast", "dense", "dense", "dense", "fast", "dense"])
  assert.deepEqual(tiles.map(t => t.co), [-10, -10, -20, -10, -10, -10])
  assert.deepEqual(tiles.map(t => t.override), [false, false, true, false, false, false])
  assert.deepEqual(tiles.map(t => t.test), [null, null, null, null, null, null])
})

test("coreTiles: no CO at all is 0 (stock); status without cores gives []", () => {
  const tiles = M.coreTiles(status6, { smu: {} })
  assert.deepEqual(tiles.map(t => t.co), [0, 0, 0, 0, 0, 0])
  assert.deepEqual(M.coreTiles(status6, null).map(t => t.co), [0, 0, 0, 0, 0, 0])
  assert.deepEqual(M.coreTiles(null, null), [])
  assert.deepEqual(M.coreTiles({ cpu: {} }, null), [])
})

test("coreTiles: verdicts come only from per-core results, never the all-core one", () => {
  const tune = { smu: { co_all: -10 } }
  // No per-core runs: no core claims a verdict.
  assert.deepEqual(M.coreTiles(status6, tune, null).map(t => t.test), [null, null, null, null, null, null])
  const r = M.coreTiles(status6, tune, { "2": { passed: false, errors: 3 }, "4": { passed: true }, "5": true })
  assert.deepEqual(r.map(t => t.test), [null, null, "fail", null, "pass", "pass"])
  assert.deepEqual(r.map(t => t.errors), [0, 0, 3, 0, 0, 0])
})

test("coreTiles: each core's clock from the per-thread readings, null without them", () => {
  const st = { ...status6, cpu: { ...status6.cpu, reading: { threads: [
    { cpu: 0, mhz: 4957.046 }, { cpu: 1, mhz: 3343.5 }, { cpu: 2, mhz: null }, { cpu: 6, mhz: 5100 },
  ] } } }
  const t = M.coreTiles(st, null)
  assert.deepEqual(t.map(x => x.mhz), [4957.046, 3343.5, null, null, null, null])
  // SMT siblings listed: the fastest thread of the core.
  const sib = { ...st, cpu: { ...st.cpu, cores: [{ core: 0, tier: "fast", cpu: 0, cpus: [0, 6] }] } }
  assert.equal(M.coreTiles(sib, null)[0].mhz, 5100)
  assert.deepEqual(M.coreTiles(status6, null).map(x => x.mhz), [null, null, null, null, null, null])
})

test("coreTiles: a staged per-core change is marked staged", () => {
  const t = M.coreTiles(status6, { smu: { co_cores: { "1": -5 } } }, null, { "smu.co_cores.3": -12 })
  assert.deepEqual(t.map(x => x.staged), [false, false, false, true, false, false])
  assert.equal(t[1].staged, false, "a profile override is not staged")
})

test("fmtGhz and fmtDuration", () => {
  assert.equal(M.fmtGhz(4957.046), "4.96 GHz")
  assert.equal(M.fmtGhz(null), "")
  assert.equal(M.fmtDuration(41.9), "42 s")
  assert.equal(M.fmtDuration(600.4), "10 min")
  assert.equal(M.fmtDuration(5400), "1.5 h")
  assert.equal(M.fmtDuration(null), "")
})

test("cpuTestSummary: the profile's one all-core result", () => {
  assert.deepEqual(M.cpuTestSummary({ time: 1, seconds: 600.4, passed: true, errors: 0, detail: "" }),
    { state: "pass", duration: "10 min", errors: 0 })
  assert.deepEqual(M.cpuTestSummary({ seconds: 41.9, passed: false, errors: 3 }), { state: "fail", duration: "42 s", errors: 3 })
  assert.deepEqual(M.cpuTestSummary(null), { state: "", duration: "", errors: 0 })
})

test("coreTiles: staged changes overlay the profile", () => {
  const tune = { smu: { co_all: -10, co_cores: { "2": -20 } } }
  const t1 = M.coreTiles(status6, tune, null, { "smu.co_cores.2": -15, "smu.co_cores.4": -5 })
  assert.deepEqual(t1.map(t => t.co), [-10, -10, -15, -10, -5, -10])
  assert.deepEqual(t1.map(t => t.override), [false, false, true, false, true, false])
  const t2 = M.coreTiles(status6, tune, null, { "smu.co_all": -25 })
  assert.deepEqual(t2.map(t => t.co), [-25, -25, -20, -25, -25, -25])
  // A staged clear of the per-core value falls back to co_all.
  const t3 = M.coreTiles(status6, tune, null, { "smu.co_cores.2": null })
  assert.equal(t3[2].co, -10)
  assert.equal(t3[2].override, false)
})

// ---- limit sliders ----------------------------------------------------------

const noTable = (smu, extra) => ({ ...status6, caps: { smu: true, pm_table: false }, smu: { limits: null, stock: null, applied: {}, needs_reboot: [], ...smu }, ...extra })

test("cpuSpec matches the exact model name", () => {
  assert.equal(M.cpuSpec(status6).tjmax, 95)
  assert.equal(M.cpuSpec({ cpu: { model: "AMD Ryzen 5 8500GE w/ Radeon 740M Graphics" } }), null)
  assert.equal(M.cpuSpec({ cpu: { model: "AMD Ryzen 7 7800X3D 8-Core Processor" } }), null)
  assert.equal(M.cpuSpec(null), null)
})

test("limitView: no PM table draws the AMD spec tick and caps Tctl at Tjmax", () => {
  const st = noTable()
  const fast = M.limitView(st, "fast", "smu.fast_w", null, null)
  // The track runs ¼× to 2× the spec, and past the spec tints urgent.
  assert.deepEqual(fast, { value: null, stock: 88, stockSpec: true, use: null, min: 22, max: 176, warnFrom: 88, set: false, staged: false, held: false, heldOwn: false, now: 38.2 })
  // The live draw: the PM table's, else RAPL package power on the PPT rows only.
  assert.equal(M.limitView(st, "tdc", "smu.tdc_a", null, null).now, null)
  assert.equal(M.limitView(st, "slow", "smu.slow_w", null, null).now, 38.2)
  const tctl = M.limitView(st, "tctl", "smu.tctl_c", null, null)
  assert.equal(tctl.stock, 95)
  assert.equal(tctl.max, 95)
  // TDC and EDC: the AM5 65 W socket limits, each on its own row and
  // within the daemon's bounds.
  const tdc = M.limitView(st, "tdc", "smu.tdc_a", null, null)
  assert.equal(tdc.stock, 75)
  assert.equal(tdc.stockSpec, true)
  const edc = M.limitView(st, "edc", "smu.edc_a", null, null)
  assert.equal(edc.stock, 150)
  assert.ok(edc.stock >= edc.min && edc.stock <= edc.max, "the spec tick sits on the track")
  // No spec value for STAPM: no tick, the daemon's bounds.
  const stapm = M.limitView(st, "stapm", "smu.stapm_w", null, null)
  assert.equal(stapm.stock, null)
  assert.deepEqual([stapm.min, stapm.max], [10, 200])
  // An unknown part: no tick, the daemon's bound.
  const other = noTable({}, { cpu: { ...status6.cpu, model: "AMD Ryzen 9 7950X 16-Core Processor" } })
  const o = M.limitView(other, "tctl", "smu.tctl_c", null, null)
  assert.equal(o.stock, null)
  assert.equal(o.stockSpec, false)
  assert.equal(o.max, 100)
})

test("limitView: the PM table's stock wins over the spec", () => {
  const st = { ...status6, caps: { smu: true, pm_table: true }, smu: { ...smuLive, needs_reboot: [] } }
  const v = M.limitView(st, "slow", "smu.slow_w", null, null)
  assert.equal(v.stock, 75)
  assert.equal(v.stockSpec, false)
  assert.equal(v.value, 75)
  assert.equal(v.use, 36)
  assert.equal(v.held, false)
})

test("limitView: staged, profile and applied values", () => {
  const st = noTable({ applied: { fast_w: 120 } })
  const tune = { smu: { fast_w: 120 } }
  const set = M.limitView(st, "fast", "smu.fast_w", tune, null)
  assert.equal(set.value, 120)
  assert.equal(set.held, false, "the profile asks for it")
  assert.equal(set.set, true, "the reset link shows")
  assert.equal(set.staged, false)
  const staged = M.limitView(st, "fast", "smu.fast_w", tune, { "smu.fast_w": 100 })
  assert.equal(staged.value, 100)
  assert.equal(staged.staged, true)
  // The built-in Max profile sets STAPM: the row shows it as set.
  const stapm = M.limitView(noTable({ applied: { stapm_w: 110 } }), "stapm", "smu.stapm_w", { smu: { stapm_w: 110 } }, null)
  assert.equal(stapm.value, 110)
  assert.equal(stapm.set, true)
  assert.equal(stapm.held, false)
  // A staged value on an unset limit is not "set" (nothing to reset yet).
  assert.equal(M.limitView(st, "slow", "smu.slow_w", null, { "smu.slow_w": 100 }).set, false)
})

test("limitView: a value the SMU keeps until reboot is held", () => {
  // Switched away from a profile that set it, stock unknown: the daemon
  // lists the field and drops it from applied.
  const gone = M.limitView(noTable({ needs_reboot: ["fast"] }), "fast", "smu.fast_w", { smu: {} }, null)
  assert.equal(gone.held, true)
  assert.equal(gone.value, null)
  // Still recorded as applied (a failed restore): the held value shows.
  const kept = M.limitView(noTable({ applied: { tctl_c: 85 } }), "tctl", "smu.tctl_c", null, null)
  assert.equal(kept.held, true)
  assert.equal(kept.value, 85)
  // Staging a value over it is not "held" any more.
  assert.equal(M.limitView(noTable({ needs_reboot: ["fast"] }), "fast", "smu.fast_w", null, { "smu.fast_w": 90 }).held, false)
})

test("limitReadout: line 1 is always a number; stock, the live draw and provenance on line 2", () => {
  const w = { held: "held until reboot", heldUnknown: "unknown", stock: "stock", spec: "%1 spec", boot: "%1 stock", noSpec: "no spec", now: "%1 now", specTip: "%1 is AMD's published limit" }
  // Set: the number on line 1, provenance on line 2 (never state on line 1).
  assert.deepEqual(M.limitReadout({ value: 88, held: false, set: true }, " W", w), { readout: "88 W", note: "", tip: "" })
  assert.deepEqual(M.limitReadout({ value: 120, held: false, set: true, stock: 88, stockSpec: true }, " W", w), { readout: "120 W", note: "88 W spec", tip: "" })
  assert.deepEqual(M.limitReadout({ value: 60, held: false, set: true, stock: 75 }, " A", w), { readout: "60 A", note: "75 A stock", tip: "" })
  // Held: the number, then "held until reboot".
  assert.deepEqual(M.limitReadout({ value: 120, held: true, stock: 88, stockSpec: true }, " W", w), { readout: "120 W", note: "held until reboot", tip: "" })
  assert.deepEqual(M.limitReadout({ value: null, held: true }, " W", w), { readout: "unknown", note: "held until reboot", tip: "" })
  // Unset: the stock figure where the number goes, "stock" under it; the
  // word "stock" never takes the number's line. A spec figure says so in
  // the tooltip, not on screen.
  assert.deepEqual(M.limitReadout({ value: null, held: false }, " W", w), { readout: "—", note: "stock", tip: "" })
  assert.deepEqual(M.limitReadout({ value: null, held: false, stock: 88, stockSpec: true }, " W", w), { readout: "88 W", note: "stock", tip: "88 W is AMD's published limit" })
  assert.deepEqual(M.limitReadout({ value: null, held: false, stock: 75, stockSpec: false }, " W", w), { readout: "75 W", note: "stock", tip: "" })
  assert.deepEqual(M.limitReadout(null, " W", w), { readout: "—", note: "stock", tip: "" })
  // The live draw the limit caps, after "stock" (the PPT rows).
  assert.deepEqual(M.limitReadout({ value: null, held: false, stock: 88, stockSpec: true, now: 21.4 }, " W", w), { readout: "88 W", note: "stock · 21 W now", tip: "88 W is AMD's published limit" })
  assert.deepEqual(M.limitReadout({ value: 88, held: false, set: false, staged: false, stock: 88, now: 21.4 }, " W", w), { readout: "88 W", note: "stock · 21 W now", tip: "" })
  assert.deepEqual(M.limitReadout({ value: null, held: false, stock: 88, now: 21 }, " W", { ...w, now: undefined }), { readout: "88 W", note: "stock", tip: "" }, "no word for it: left out")
  assert.deepEqual(M.limitReadout({ value: 120, held: false, set: true, stock: 88, now: 21 }, " W", w), { readout: "120 W", note: "88 W stock", tip: "" }, "off stock: provenance, the draw stays in the chart")
  // No tick at all (STAPM): nothing to lean on.
  assert.deepEqual(M.limitReadout({ value: 110, held: false, set: true, stock: null }, " W", w), { readout: "110 W", note: "", tip: "" })
  // With a PM table the stock value is in force: the number, then "stock".
  assert.deepEqual(M.limitReadout({ value: 88, held: false, set: false, staged: false, stock: 88 }, " W", w), { readout: "88 W", note: "stock", tip: "" })
  assert.deepEqual(M.limitReadout({ value: 88, held: false, set: false, staged: true, stock: 88 }, " W", w), { readout: "88 W", note: "88 W stock", tip: "" }, "staged back to stock: the staged line takes the slot")
  assert.deepEqual(M.limitReadout({ value: 80, held: false, set: false, staged: false, stock: 88 }, " W", w), { readout: "80 W", note: "88 W stock", tip: "" }, "a value nobody asked for is not stock")
  // The real thing: the 8500G without a PM table (its RAPL package power
  // is the PPT rows' live draw).
  assert.deepEqual(M.limitReadout(M.limitView(noTable(), "fast", "smu.fast_w", null, null), " W", w), { readout: "88 W", note: "stock · 38 W now", tip: "88 W is AMD's published limit" })
  assert.deepEqual(M.limitReadout(M.limitView(noTable(), "tdc", "smu.tdc_a", null, null), " A", w), { readout: "75 A", note: "stock", tip: "75 A is AMD's published limit" })
  assert.deepEqual(M.limitReadout(M.limitView(noTable(), "edc", "smu.edc_a", null, null), " A", w), { readout: "150 A", note: "stock", tip: "150 A is AMD's published limit" })
  assert.deepEqual(M.limitReadout(M.limitView(noTable(), "stapm", "smu.stapm_w", null, null), " W", w), { readout: "—", note: "stock", tip: "" })
  assert.deepEqual(M.limitReadout(M.limitView(noTable(), "fast", "smu.fast_w", { smu: { fast_w: 120 } }, null), " W", w), { readout: "120 W", note: "88 W spec", tip: "" })
  // With the PM table, an untouched limit: its number over "stock" and
  // the table's own live figure.
  const live = { ...status6, caps: { smu: true, pm_table: true }, smu: { ...smuLive, needs_reboot: [] } }
  assert.deepEqual(M.limitReadout(M.limitView(live, "slow", "smu.slow_w", null, null), " W", w), { readout: "75 W", note: "stock · 36 W now", tip: "" })
  assert.deepEqual(M.limitReadout(M.limitView(live, "slow", "smu.slow_w", { smu: { slow_w: 75 } }, null), " W", w), { readout: "75 W", note: "75 W stock", tip: "" }, "set to the stock number is still set")
})

test("CPU_SPECS: the 8500G's TDC/EDC are the AM5 65 W socket limits, inside the slider bounds", () => {
  const spec = M.cpuSpec(status6)
  assert.equal(spec.limits.tdc, 75)
  assert.equal(spec.limits.edc, 150)
  assert.ok(spec.limits.edc <= M.LIMIT_BOUNDS.edc[1] && spec.limits.edc >= M.LIMIT_BOUNDS.edc[0])
  assert.ok(spec.limits.tdc <= M.LIMIT_BOUNDS.tdc[1] && spec.limits.tdc >= M.LIMIT_BOUNDS.tdc[0])
  assert.deepEqual(M.limitRow(smuLive, "stapm"), { value: 65, stock: 65, use: 30, min: 10, max: 200 })
})

test("stagedSmu: any staged smu.* key", () => {
  assert.equal(M.stagedSmu(null), false)
  assert.equal(M.stagedSmu({}), false)
  assert.equal(M.stagedSmu({ "cpu.epp": "power" }), false)
  assert.equal(M.stagedSmu({ "smu.co_cores.2": -15 }), true)
  assert.equal(M.stagedSmu({ "smu.fast_w": null }), true)
})

test("limitsHint is true to what the kernel gives", () => {
  assert.equal(M.limitsHint(noTable()), "nolive")
  assert.equal(M.limitsHint({ ...status6, caps: { smu: true, pm_table: true }, smu: smuLive }), "apply")
  assert.equal(M.limitsHint({ ...status6, caps: { smu: true, pm_table: true }, smu: { limits: null } }), "nolive")
  assert.equal(M.limitsHint(status6), "unavailable")
  assert.equal(M.limitsHint(null), "unavailable")
})

test("limitRange scales the track from the spec, clamped to the daemon's bounds", () => {
  assert.deepEqual(M.limitRange("fast", 88), [22, 176])
  assert.deepEqual(M.limitRange("tdc", 75), [19, 150])
  assert.deepEqual(M.limitRange("edc", 150), [38, 250], "2× EDC is past the 250 A bound")
  assert.deepEqual(M.limitRange("tctl", 95, 95), [60, 95])
  assert.deepEqual(M.limitRange("tctl", null, null), [60, 100])
  // No spec: the full bounds.
  assert.deepEqual(M.limitRange("stapm", null), [10, 200])
  assert.deepEqual(M.limitRange("fast", 0), [10, 200])
  assert.deepEqual(M.limitRange("fast", 30), [10, 60], "a small spec floors at the bound")
})

test("limitView: the 8500G's ranges and spec tints; a held value past the track still reads", () => {
  const st = noTable()
  const v = s => M.limitView(st, s, { fast: "smu.fast_w", slow: "smu.slow_w", stapm: "smu.stapm_w", tctl: "smu.tctl_c", tdc: "smu.tdc_a", edc: "smu.edc_a" }[s], null, null)
  assert.deepEqual([v("tdc").min, v("tdc").max, v("tdc").warnFrom], [19, 150, 75])
  assert.deepEqual([v("edc").min, v("edc").max, v("edc").warnFrom], [38, 250, 150])
  assert.deepEqual([v("tctl").min, v("tctl").max, v("tctl").warnFrom], [60, 95, null])
  assert.deepEqual([v("stapm").min, v("stapm").max, v("stapm").warnFrom], [10, 200, null])
  // 190 W held from an earlier profile: above the 176 W track end, the
  // value is still 190 (the slider pins the knob, the readout says 190 W).
  const held = M.limitView(noTable({ applied: { fast_w: 190 } }), "fast", "smu.fast_w", null, null)
  assert.equal(held.value, 190)
  assert.equal(held.max, 176)
  const w = { held: "held until reboot", heldUnknown: "unknown", stock: "stock", spec: "%1 spec", boot: "%1 stock" }
  assert.deepEqual(M.limitReadout(held, " W", w), { readout: "190 W", note: "held until reboot", tip: "" })
  const staged = M.limitView(st, "fast", "smu.fast_w", null, { "smu.fast_w": 200 })
  assert.equal(M.limitReadout(staged, " W", w).readout, "200 W")
})

test("mode and governor segments: raw values, sentence-case labels", () => {
  const k = status6.cpu.knobs
  assert.deepEqual(M.modeOptions(k), [{ value: "active", label: "Active" }, { value: "passive", label: "Passive" }, { value: "guided", label: "Guided" }])
  assert.deepEqual(M.governorOptions(k), [{ value: "performance", label: "Performance" }, { value: "powersave", label: "Powersave" }])
  assert.deepEqual(M.governorOptions({ governors: ["schedutil", "ondemand", "conservative"] }).map(o => o.label), ["Schedutil", "On demand", "Conservative"])
  assert.deepEqual(M.modeOptions(null), [])
  assert.deepEqual(M.governorOptions({}), [])
})

test("cpuPolicyView: EPP in active mode, the governor in passive/guided", () => {
  const base = { pstate_modes: ["active", "passive", "guided"], governors: ["performance", "powersave"] }
  // Active, powersave governor: EPP is free.
  assert.deepEqual(M.cpuPolicyView({ ...base, pstate_mode: "active", governor: "powersave", epps: ["default", "performance", "balance_performance", "balance_power", "power"] }),
    { showGovernor: true, showEpp: true, eppEnabled: true, eppHint: "" })
  // Active, performance governor: the kernel offers one EPP value, pinned.
  assert.deepEqual(M.cpuPolicyView({ ...base, pstate_mode: "active", governor: "performance", epps: ["performance"] }),
    { showGovernor: true, showEpp: true, eppEnabled: false, eppHint: "fixed" })
  // Passive and guided: the governor instead of EPP.
  assert.deepEqual(M.cpuPolicyView({ ...base, pstate_mode: "passive", governors: ["schedutil", "performance"] }),
    { showGovernor: true, showEpp: false, eppEnabled: false, eppHint: "active" })
  assert.equal(M.cpuPolicyView({ ...base, pstate_mode: "guided" }).showEpp, false)
  // Passive without a governor list: EPP stays, off, "active mode only".
  assert.deepEqual(M.cpuPolicyView({ pstate_modes: base.pstate_modes, pstate_mode: "passive", governors: [] }),
    { showGovernor: false, showEpp: true, eppEnabled: false, eppHint: "active" })
  // No knobs at all: the EPP row as a disabled placeholder.
  assert.deepEqual(M.cpuPolicyView(null), { showGovernor: false, showEpp: true, eppEnabled: false, eppHint: "active" })
})

const clockSt = { ...status6, cpu: { ...status6.cpu, knobs: { ...status6.cpu.knobs, min_mhz: 2394, max_mhz: 5273, max_mhz_dense: 5273, hw_min_mhz: 404, hw_max_mhz: 5273, nonlinear_mhz: 2394 } } }

test("cpuClockView: the hardware range, the stock floor, and the value's sources", () => {
  const min = M.cpuClockView(clockSt, "min", null, {}, {}, null)
  assert.deepEqual(min, { key: "cpu.min_mhz", which: "min", value: 2394, stock: 2394, spec: null, tick: 2394, min: 404, max: 5273, set: false, staged: false })
  const max = M.cpuClockView(clockSt, "max", { cpu: { max_mhz: 4500 } }, {}, {}, null)
  assert.deepEqual([max.value, max.stock, max.set], [4500, 5273, true])
  // Unset, the dense max follows max_mhz, shown as far as the dense
  // cores' own ceiling (the 8500G's 3700 MHz rating), where the track ends.
  const dense = M.cpuClockView(clockSt, "max_dense", { cpu: { max_mhz: 4500 } }, {}, {}, null)
  assert.deepEqual([dense.key, dense.value, dense.set, dense.stock, dense.min, dense.max], ["cpu.max_mhz_dense", 3700, false, 3700, 404, 3700])
  assert.equal(M.cpuClockView(clockSt, "max_dense", { cpu: { max_mhz: 3500 } }, {}, {}, null).value, 3500, "a Max under it is followed as is")
  assert.equal(M.cpuClockView(clockSt, "max_dense", { cpu: { max_mhz: 4500, max_mhz_dense: 3600 } }, {}, {}, null).value, 3600)
  assert.equal(M.cpuClockView(clockSt, "max_dense", null, {}, {}, null).value, 3700, "sysfs reads the shared 5273: the cores reach 3700")
  // A part without a dense rating: the dense row's track is the Max row's.
  const plainDense = { ...clockSt, cpu: { ...clockSt.cpu, model: "AMD Ryzen 7 7800X3D 8-Core Processor" } }
  const pd = M.cpuClockView(plainDense, "max_dense", null, {}, {}, null)
  assert.deepEqual([pd.value, pd.stock, pd.max], [5273, 5273, 5273])
  // A live edit still in the batch, then one in flight, beat the tune.
  assert.equal(M.cpuClockView(clockSt, "max", { cpu: { max_mhz: 4500 } }, { "cpu.max_mhz": 4000 }, { "cpu.max_mhz": 4200 }, null).value, 4000)
  assert.equal(M.cpuClockView(clockSt, "max", { cpu: { max_mhz: 4500 } }, {}, { "cpu.max_mhz": 4200 }, null).value, 4200)
  // A pending reset shows the stock value.
  assert.equal(M.cpuClockView(clockSt, "max", { cpu: { max_mhz: 4500 } }, { "cpu.max_mhz": null }, {}, null).value, 5273)
  assert.equal(M.cpuClockView(clockSt, "min", null, {}, {}, { "cpu.min_mhz": 1000 }).staged, true)
  // No knobs: a fallback range, nothing shown.
  const none = M.cpuClockView(null, "max", null, {}, {}, null)
  assert.deepEqual([none.value, none.stock, none.min, none.max], [null, null, 400, 5000])
})

test("cpuClockView/clockReadout: amd-pstate's 5273 MHz against the 8500G's rated clocks", () => {
  const w = { stock: "stock", spec: "%1 spec", boot: "%1 stock", driverMaxTip: "%1 MHz is the driver's maximum; AMD rates %2" }
  const view = (which, tune, staged) => M.cpuClockView(clockSt, which, tune || null, {}, {}, staged || null)
  // The spec rides on the max rows and moves the tick there.
  assert.equal(M.cpuSpec(clockSt).fmax, 5000)
  assert.equal(M.cpuSpec(clockSt).fmax_dense, 3700)
  assert.deepEqual([view("max").spec, view("max").tick, view("max").stock], [5000, 5000, 5273])
  assert.deepEqual([view("max_dense").spec, view("max_dense").tick, view("max_dense").stock], [3700, 3700, 3700])
  assert.deepEqual([view("min").spec, view("min").tick], [null, 2394])
  // Untouched: the clock, then what it is.
  // The note keeps to the rating; "driver max" moves to its tooltip.
  assert.deepEqual(M.clockReadout(view("max"), w), { readout: "5273 MHz", note: "5000 MHz spec", tip: "5273 MHz is the driver's maximum; AMD rates 5000" })
  // Max Zen 4c sits on its own rating: "stock", the number not printed twice.
  assert.deepEqual(M.clockReadout(view("max_dense"), w), { readout: "3700 MHz", note: "stock", tip: "" })
  assert.deepEqual(M.clockReadout(view("min"), w), { readout: "2394 MHz", note: "stock", tip: "" })
  assert.equal(M.clockReadout(view("min"), { ...w, driverDefault: "driver default" }).note, "driver default")
  assert.equal(M.clockReadout(view("max"), { ...w, driverMaxTip: undefined }).tip, "", "no tip text: no tooltip")
  // Set: the clock, then the rating (or the stock clock) for reference.
  const tune = { cpu: { max_mhz: 4500, min_mhz: 1000 } }
  assert.deepEqual(M.clockReadout(view("max", tune), w), { readout: "4500 MHz", note: "5000 MHz spec", tip: "" })
  assert.deepEqual(M.clockReadout(view("max_dense", tune), w), { readout: "3700 MHz", note: "stock", tip: "" }, "following a Max above its ceiling: the ceiling")
  assert.deepEqual(M.clockReadout(view("max_dense", { cpu: { max_mhz: 3500 } }), w), { readout: "3500 MHz", note: "3700 MHz spec", tip: "" }, "following a Max under it")
  assert.deepEqual(M.clockReadout(view("max_dense", { cpu: { max_mhz_dense: 3200 } }), w), { readout: "3200 MHz", note: "3700 MHz spec", tip: "" }, "set")
  assert.deepEqual(M.clockReadout(view("min", tune), w), { readout: "1000 MHz", note: "2394 MHz stock", tip: "" })
  // A part not in CPU_SPECS: no rating, the tick stays on the stock clock.
  const other = { ...clockSt, cpu: { ...clockSt.cpu, model: "AMD Ryzen 7 7800X3D 8-Core Processor" } }
  const o = M.cpuClockView(other, "max", null, {}, {}, null)
  assert.deepEqual([o.spec, o.tick], [null, 5273])
  assert.deepEqual(M.clockReadout(o, w), { readout: "5273 MHz", note: "stock", tip: "" })
  // Nothing known at all: a dash where the number goes, never the word.
  assert.deepEqual(M.clockReadout(M.cpuClockView(null, "max", null, {}, {}, null), w), { readout: "—", note: "stock", tip: "" })
})

test("clampCpuClock keeps the floor under both ceilings", () => {
  const views = { min: { value: 2394 }, max: { value: 4500 }, max_dense: { value: 3600 } }
  assert.equal(M.clampCpuClock("min", 4000, views), 3600)
  assert.equal(M.clampCpuClock("min", 1000, views), 1000)
  assert.equal(M.clampCpuClock("max", 1500, views), 2394)
  assert.equal(M.clampCpuClock("max_dense", 3000.4, views), 3000)
  assert.equal(M.clampCpuClock("min", 4000, { min: null, max: { value: null }, max_dense: null }), 4000)
})

test("rowErrors maps a report's failed writes to the page's rows", () => {
  const r = { errors: ["fast: SMU refused (0xFE)", "co_all: timeout", "co[3]: SMU busy", "tdc_limit: no", "edc_a: x",
    "scaling_max_freq: Invalid argument (×12)", "energy_performance_preference: Device busy",
    "SMU settings skipped: no access", "fast: second one", "constructor: nope", "garbage"] }
  assert.deepEqual(M.rowErrors(r), {
    "smu.fast_w": "SMU refused (0xFE)", "smu.co_all": "timeout", "smu.co_cores.3": "SMU busy",
    "smu.tdc_a": "no", "smu.edc_a": "x",
    "cpu.max_mhz": "Invalid argument (×12)", "cpu.max_mhz_dense": "Invalid argument (×12)", "cpu.epp": "Device busy"
  })
  assert.deepEqual(M.rowErrors(null), {})
  assert.deepEqual(M.rowErrors({ changed: [] }), {})
  assert.equal(M.rowErrors({ errors: ["slow: <b>x</b>"] })["smu.slow_w"], "‹b›x‹/b›", "neutralised")
})

test("mergeKeyErrors keeps a row's failure until that key is applied again", () => {
  const failed = M.mergeKeyErrors({}, { errors: ["fast: SMU refused", "energy_performance_preference: busy"] }, ["smu.fast_w", "cpu.epp"])
  assert.deepEqual(failed, { "smu.fast_w": "SMU refused", "cpu.epp": "busy" })
  // A later live batch for another key with a clean report keeps both.
  const later = M.mergeKeyErrors(failed, { changed: ["boost"], errors: [] }, ["cpu.boost"])
  assert.deepEqual(later, failed)
  // EPP sent again and applied: its failure clears; PPT fast stays.
  assert.deepEqual(M.mergeKeyErrors(later, { errors: [] }, ["cpu.epp"]), { "smu.fast_w": "SMU refused" })
  // A reset is a send of the key too.
  assert.deepEqual(M.mergeKeyErrors(later, { errors: [] }, ["smu.fast_w", "cpu.epp"]), {})
  // Sent again and refused again: the newer message wins.
  assert.deepEqual(M.mergeKeyErrors(later, { errors: ["fast: timeout"] }, ["smu.fast_w"])["smu.fast_w"], "timeout")
  // One daemon field, two rows: sending either key clears both.
  const max = M.mergeKeyErrors({}, { errors: ["scaling_max_freq: EINVAL"] }, ["cpu.max_mhz"])
  assert.deepEqual(Object.keys(max).sort(), ["cpu.max_mhz", "cpu.max_mhz_dense"])
  assert.deepEqual(M.mergeKeyErrors(max, { errors: [] }, ["cpu.max_mhz_dense"]), {})
  // A whole-profile apply (sent null) replaces the map.
  assert.deepEqual(M.mergeKeyErrors(failed, { errors: ["co[2]: busy"] }, null), { "smu.co_cores.2": "busy" })
  assert.deepEqual(M.mergeKeyErrors(failed, { errors: [] }, null), {})
  // No report (a confirm, a refused request): nothing changes.
  assert.equal(M.mergeKeyErrors(failed, undefined, ["smu.fast_w"]), failed)
  assert.deepEqual(M.mergeKeyErrors(null, null, null), {})
})

test("keepFailedStaged leaves only the staged keys that failed", () => {
  const staged = { profile: "custom", changes: { "smu.fast_w": 90, "smu.slow_w": 80, "smu.co_cores.1": -10 } }
  const kept = M.keepFailedStaged(staged, { "smu.fast_w": "refused", "cpu.epp": "busy" })
  assert.deepEqual(kept, { profile: "custom", changes: { "smu.fast_w": 90 } })
  assert.equal(M.stagedCount(M.keepFailedStaged(staged, {})), 0)
  assert.deepEqual(M.keepFailedStaged(null, {}), M.emptyStaged())
  assert.equal(staged.changes["smu.slow_w"], 80, "the input is not modified")
})

test("pendingFraction: the share of the Keep/Revert window left", () => {
  assert.equal(M.pendingFraction(status), null)
  assert.equal(M.pendingFraction({ ...status, confirm_seconds: undefined, pending: { profile: "max", remaining: 10 } }), null, "no window length")
  assert.equal(M.pendingFraction({ ...status, confirm_seconds: 20, pending: { profile: "max", remaining: 10 } }), 0.5)
  assert.equal(M.pendingFraction({ ...status, confirm_seconds: 20, pending: { profile: "max", remaining: 30 } }), 1)
  assert.equal(M.pendingFraction({ ...status, confirm_seconds: 20, pending: { profile: "max", remaining: -1 } }), 0)
  assert.equal(M.pendingFraction({ ...status, confirm_seconds: 0, pending: { profile: "max", remaining: 5 } }), null)
})

test("coStageNoop: Curve Optimizer edits that only restate the profile", () => {
  const tune = { smu: { co_all: -10, co_cores: { "2": -15 } } }
  assert.equal(M.coStageNoop(tune, "smu.co_all", -10), true)
  assert.equal(M.coStageNoop(tune, "smu.co_all", -9), false)
  assert.equal(M.coStageNoop(tune, "smu.co_all", null), false, "a reset of a set value is staged")
  // Unset all-core is 0: a reset or a step to 0 restates it.
  assert.equal(M.coStageNoop({ smu: {} }, "smu.co_all", null), true)
  assert.equal(M.coStageNoop(null, "smu.co_all", 0), true)
  // Per core: unset is not 0 (it follows co_all).
  assert.equal(M.coStageNoop(tune, "smu.co_cores.2", -15), true)
  assert.equal(M.coStageNoop(tune, "smu.co_cores.2", null), false)
  assert.equal(M.coStageNoop(tune, "smu.co_cores.4", null), true)
  assert.equal(M.coStageNoop(tune, "smu.co_cores.4", 0), false)
  // A staged reset is a null in the stage; Apply sends it as a clear.
  const s = M.stage(M.emptyStaged(), "custom", "smu.co_all", null)
  assert.deepEqual(M.applyRequest(s, "custom"), { profile: "custom", changes: { "smu.co_all": null }, apply: true })
  assert.equal(M.coAll(tune, s.changes), 0)
})

test("bestCores marks the top preferred-core rankings, only when the status has them", () => {
  const withRank = r => ({ cpu: { cores: r.map((x, i) => ({ core: i, tier: "fast", cpu: i, ranking: x })) } })
  assert.deepEqual(M.bestCores(withRank([236, 166, 166, 166, 231, 166])), [0, 4])
  assert.deepEqual(M.bestCores(withRank([200, 236, 236, 180])), [1, 2], "ties at the top")
  assert.deepEqual(M.bestCores(withRank([200, 200, 200])), [], "all equal: nothing to tell apart")
  assert.deepEqual(M.bestCores(status6), [], "the status carries no rankings")
  assert.deepEqual(M.bestCores(null), [])
})

test("coAll reads the all-core value with staged overlay", () => {
  const tune = { smu: { co_all: -10 } }
  assert.equal(M.coAll(tune, null), -10)
  assert.equal(M.coAll(tune, { "smu.co_all": -25 }), -25)
  assert.equal(M.coAll(tune, { "smu.co_all": null }), 0)
  assert.equal(M.coAll(null, null), 0)
})

test("unstage drops one key and leaves the rest", () => {
  let s = M.stage(M.emptyStaged(), "custom", "smu.co_all", -10)
  s = M.stage(s, "custom", "smu.fast_w", 120)
  const u = M.unstage(s, "smu.co_all")
  assert.deepEqual(u.changes, { "smu.fast_w": 120 })
  assert.equal(u.profile, "custom")
  assert.equal(M.stagedCount(s), 2, "input untouched")
  assert.deepEqual(M.unstage(null, "x"), M.emptyStaged())
  assert.deepEqual(M.unstage(u, "nope").changes, { "smu.fast_w": 120 })
})

test("idleMax: the deepest enabled C-state, null when all are", () => {
  assert.equal(M.idleMax(status6.cpu.knobs), null)
  const c2 = { idle_states: [{ name: "POLL" }, { name: "C1" }, { name: "C2" }, { name: "C3", disabled: true }] }
  assert.equal(M.idleMax(c2), "C2")
  const c1 = { idle_states: [{ name: "POLL" }, { name: "C1" }, { name: "C2", disabled: true }, { name: "C3", disabled: true }] }
  assert.equal(M.idleMax(c1), "C1")
  assert.equal(M.idleMax({}), null)
  assert.equal(M.idleMax(null), null)
})

test("cpuHeadline", () => {
  const h = M.cpuHeadline(status6)
  assert.equal(h.caption, "Ryzen 5 8500G · 2 Zen 4 + 4 Zen 4c")
  assert.equal(h.value, "71 °C")
  assert.equal(h.valueLabel, "CPU", "every page's word for the figure; the Tctl sensor is a tooltip, the power lives in the History chart")
  assert.equal(h.urgent, false)
  const noPower = { ...status6, cpu: { ...status6.cpu, reading: { temp: 40.2, package_w: null } } }
  assert.equal(M.cpuHeadline(noPower).value, "40 °C")
  assert.equal(M.cpuHeadline(noPower).valueLabel, "CPU")
  const hot = { ...status6, cpu: { ...status6.cpu, reading: { temp: 91, package_w: 80 } } }
  assert.equal(M.cpuHeadline(hot).urgent, true, "within 5 °C of the 8500G's Tjmax")
  const noTemp = { ...status6, cpu: { ...status6.cpu, reading: { temp: null, package_w: 20 } } }
  assert.equal(M.cpuHeadline(noTemp).value, "")
  assert.equal(M.cpuHeadline(noTemp).valueLabel, "CPU")
  const plain = { ...status6, cpu: { ...status6.cpu, model: "AMD Ryzen 7 7800X3D 8-Core Processor", knobs: { has_dense: false },
    cores: [{ core: 0, tier: "fast" }, { core: 1, tier: "fast" }] } }
  assert.equal(M.cpuHeadline(plain).caption, "Ryzen 7 7800X3D · 2 cores")
  assert.deepEqual(M.cpuHeadline(null), { caption: "", value: "", valueLabel: "", urgent: false, peak: "" })
  assert.equal(M.cpuHeadline({ cpu: { model: "<b>x</b>" } }).caption.indexOf("<"), -1, "model is neutralised")
})

test("tierLabel", () => {
  assert.equal(M.tierLabel("fast", true), "Zen 4")
  assert.equal(M.tierLabel("dense", true), "Zen 4c")
  assert.equal(M.tierLabel("fast", false), "")
  assert.equal(M.tierLabel("weird", true), "weird")
})

test("smuDisabledReason", () => {
  assert.equal(M.smuDisabledReason(status6), "host bridge config space: Permission denied (os error 13)")
  assert.equal(M.smuDisabledReason({ ...status6, caps: { smu: true } }), "")
  assert.equal(M.smuDisabledReason({ caps: { smu: false, smu_error: null } }), "SMU unavailable")
  assert.equal(M.smuDisabledReason(null), "SMU unavailable")
  assert.equal(M.smuDisabledReason({ caps: { smu: false, smu_error: "<img src=x>" } }).indexOf("<"), -1)
})

test("fmtCo writes a real minus and a plus", () => {
  assert.equal(M.fmtCo(-15), "−15")
  assert.equal(M.fmtCo(0), "±0")
  assert.equal(M.fmtCo(5), "+5")
  assert.equal(M.fmtCo(null), "—")
})

test("coBeyondBios: past −30 is outside what PBO's BIOS page offers", () => {
  assert.equal(M.CO_BIOS_MIN, -30)
  assert.equal(M.coBeyondBios(-31), true)
  assert.equal(M.coBeyondBios(-50), true)
  assert.equal(M.coBeyondBios("-35"), true)
  assert.equal(M.coBeyondBios(-30), false)
  assert.equal(M.coBeyondBios(0), false)
  assert.equal(M.coBeyondBios(30), false)
  assert.equal(M.coBeyondBios(null), false)
  assert.equal(M.coBeyondBios(undefined), false)
})

test("coreTier: Zen 4 ids bold, Zen 4c plain, each named in a tooltip; no tiers on a uniform part", () => {
  assert.deepEqual(M.coreTier("fast", true), { strong: true, tip: "Zen 4 core" })
  assert.deepEqual(M.coreTier("dense", true), { strong: false, tip: "Zen 4c core" })
  assert.deepEqual(M.coreTier("fast", false), { strong: false, tip: "" })
  assert.deepEqual(M.coreTier("weird", true), { strong: false, tip: "weird core" })
  assert.deepEqual(M.coreTier(undefined, true), { strong: false, tip: "" })
  const strong = M.coreTiles(status6, null).map(t => M.coreTier(t.tier, true).strong)
  assert.deepEqual(strong, [true, false, false, false, true, false])
})

test("isRisky: every SMU power limit is staged, STAPM included; a clear goes live", () => {
  assert.equal(M.isRisky("smu.stapm_w", 110, 150), true)
  assert.equal(M.isRisky("smu.tdc_a", 75, 150), true)
  assert.equal(M.isRisky("smu.edc_a", 150, 150), true)
  assert.equal(M.isRisky("smu.stapm_w", null, 150), false)
  assert.equal(M.isRisky("smu.edc_a", null, 150), false)
})

test("EPP options are the four the daemon accepts", () => {
  assert.deepEqual(M.EPP_OPTIONS.map(o => o.value), ["power", "balance_power", "balance_performance", "performance"])
  assert.deepEqual(M.EPP_OPTIONS.map(o => o.label), ["Power", "Bal power", "Bal perf", "Perf"])
})

test("ipcValue turns a shell argument into the JSON the daemon expects", () => {
  assert.equal(M.ipcValue("-5"), -5)
  assert.equal(M.ipcValue("120"), 120)
  assert.equal(M.ipcValue("true"), true)
  assert.equal(M.ipcValue("false"), false)
  assert.equal(M.ipcValue("null"), null)
  assert.equal(M.ipcValue(""), null)
  assert.equal(M.ipcValue("stock"), null)
  assert.equal(M.ipcValue("balance_power"), "balance_power")
  assert.equal(M.ipcValue("C2"), "C2")
})

test("the CPU page is wired into the rail", () => {
  assert.equal(M.pageSource("cpu"), "pages/Cpu.qml")
})

test("Zen 4 / Zen 4c clocks: each core type's, in MHz, on the CPU page header and the Home readout", () => {
  const hybrid = { ...status, cpu: { ...status.cpu, reading: { ...status.cpu.reading, tier_mhz: { fast: 5087, dense: 3712.4 } } } }
  const parts = [["Zen 4", "w"], ["5087", "n"], ["·", "w"], ["Zen 4c", "w"], ["3712", "n"], ["MHz", "w"]]
  assert.deepEqual(M.cpuTierClocks(hybrid), parts)
  // A tier with no reading is left out; an older daemon or no reading: none.
  const one = { ...hybrid, cpu: { ...hybrid.cpu, reading: { ...hybrid.cpu.reading, tier_mhz: { fast: 4960, dense: null } } } }
  assert.deepEqual(M.cpuTierClocks(one), [["Zen 4", "w"], ["4960", "n"], ["MHz", "w"]])
  assert.deepEqual(M.cpuTierClocks(status), [], "no tier_mhz")
  assert.deepEqual(M.cpuTierClocks({ ...status, cpu: { ...status.cpu, reading: null } }), [])
  assert.deepEqual(M.cpuTierClocks(null), [])
  // Home: temperature and the bare draw, the clocks on a line under them.
  assert.deepEqual(M.homeCpu(hybrid), { figure: "71", unit: "°C", detail: [["  38", "n"], ["W", "w"]], sub: parts })
  // The CPU page draws them as its chart's Clock strip (Model.cpuStrips), not under the corner figure.
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Cpu.qml"), "utf8")
  assert.match(page, /Model\.cpuStrips\(/)
  assert.doesNotMatch(page, /valueLabelParts: Model\.cpuTierClocks/)
})

test("Home readouts: a large figure, then mono figures and dim units", () => {
  const cpu = M.homeCpu(status)
  assert.deepEqual(cpu, { figure: "71", unit: "°C", detail: [["  38", "n"], ["W", "w"], ["  5100", "n"], ["MHz", "w"]] },
    "the bare draw (the limit is the CPU page's); the busiest core from the reading without a cpu_mhz_max series")
  const withMax = { ...status, history: { t: [1, 2, 3], series: { cpu_mhz: [4000, 4100, 4200], cpu_mhz_max: [5000, 5147, null] } } }
  assert.equal(M.homeCpu(withMax).detail[2][0], "  5147", "the newest finite busiest-core sample")
  assert.deepEqual(M.homeCpu({ ...status, cpu: { ...status.cpu, reading: null } }), { figure: "—", unit: "", detail: [] })
  // Bare whatever limit is in force: the profile's own, the SMU's, none.
  const own = { ...status, profiles: status.profiles.map(p => p.name === "performance" ? { ...p, tune: { smu: { fast_w: 95 } } } : p) }
  assert.deepEqual(M.homeCpu(own).detail.slice(0, 2), [["  38", "n"], ["W", "w"]], "never '38 / 95 W'")
  const noSmu = { ...status, smu: { limits: null, stock: null, applied: {}, needs_reboot: [] } }
  assert.deepEqual(M.homeCpu(noSmu).detail, [["  38", "n"], ["W", "w"], ["  5100", "n"], ["MHz", "w"]])
  const gpu = M.homeGpu(status, "idle")
  assert.equal(gpu.label, "GPU · Arc A580")
  assert.deepEqual([gpu.figure, gpu.unit, gpu.detail, gpu.sub], ["52", "°C", [["  141", "n"], ["W", "w"]], [["2400", "n"], ["MHz", "w"]]],
    "the clock on the line under; no vram_temp, no VRAM part")
  const hot = { ...status, gpu: { ...status.gpu, reading: { ...status.gpu.reading, vram_temp: 52.4 } } }
  assert.deepEqual(M.homeGpu(hot).sub, [["2400", "n"], ["MHz", "w"], ["·", "w"], ["mem", "w"], ["52", "n"], ["°C", "w"]])
  const rc6 = { ...hot, gpu: { ...hot.gpu, reading: { ...hot.gpu.reading, act_mhz: 0 } } }
  assert.deepEqual(M.homeGpu(rc6, "idle").sub, [["idle", "w"], ["·", "w"], ["mem", "w"], ["52", "n"], ["°C", "w"]], "rc6: idle, not 0 MHz")
  assert.equal(M.homeGpu(rc6).sub[0][0], "idle", "the default word")
  assert.deepEqual(M.homeGpu({ ...status, gpu: null }), { figure: "—", unit: "", detail: [], sub: [], label: "GPU" })
  assert.equal(M.homeGpu({ ...status, gpu: { ...status.gpu, name: "<b>" } }).label, "GPU · ‹b›", "neutralised")
  // The bare draw, as the CPU's ("141 W", never "141 / 150 W": the limit is the GPU page's).
  assert.deepEqual(M.homeGpu({ ...status, gpu: { ...status.gpu, knobs: { ...status.gpu.knobs, power_w: 150 } } }).detail, [["  141", "n"], ["W", "w"]])
  assert.deepEqual(M.homeGpu({ ...status, gpu: { ...status.gpu, knobs: null } }).detail, [["  141", "n"], ["W", "w"]])
  const mem = M.homeMemory(status)
  assert.deepEqual(mem.map(r => r.label), ["RAM"], "the VRAM's use is the GPU page's; the memory test's state is under the bar")
  assert.deepEqual(mem[0].parts, [["8.8", "n"], ["/", "w"], ["15.2", "n"], ["GiB", "w"]])
  assert.ok(Math.abs(mem[0].frac - 9011 / 15591) < 1e-9)
  assert.deepEqual(M.homeMemory({ ...status, gpu: null }).map(r => r.label), ["RAM"])
  assert.deepEqual(M.homeMemory({ ...status, mem: null }), [])
  assert.deepEqual(M.homeMemory(null), [])
  const fans = M.homeFans(status)
  assert.deepEqual([fans.figure, fans.unit, fans.detail], ["1662", "rpm", [["  Cool curve", "w"]]], "the curve as the Fans page names it")
  assert.equal(fans.tip, "Case 1 1599 · GPU 3059", "the other fans, in the tooltip")
  assert.equal(M.homeFans({ ...status, fans: { available: false, fans: [] } }).figure, "—")
})

test("fan names: the daemon label without 'fan', no two fans called 'case'", () => {
  assert.equal(M.fanName({ label: "CPU fan", role: "cpu" }), "CPU")
  assert.equal(M.fanName({ label: "System fan 1", role: "case" }), "Case 1", "the board's System fan headers are the case fans, as the curve tabs say")
  assert.equal(M.fanName({ label: "System fan 2", role: "case" }), "Case 2")
  assert.equal(M.fanName({ label: "GPU fan", role: "gpu" }), "GPU")
  assert.equal(M.fanName({ label: "Rear fan", role: "case" }), "Rear")
  assert.equal(M.fanName({ label: "", id: "", role: "gpu" }), "GPU")
  assert.equal(M.fanName({ label: "<b>x</b> fan" }), "‹b›x‹/b›", "neutralised")
})

test("Home fans readout: a resting fan reads off, the curve by its display name", () => {
  const st = { ...status, fans: { available: true, profile: "silent", fans: [
    { id: "p1", label: "CPU fan", role: "cpu", rpm: 507, percent: 6.8 },
    { id: "p2", label: "System fan 1", role: "case", rpm: 864, percent: 2.6 },
    { id: "p3", label: "System fan 2", role: "case", rpm: 224, percent: 2.6 },
    { id: "g", label: "GPU fan", role: "gpu", rpm: 0, percent: 0 },
  ] } }
  const t = M.homeFans(st)
  assert.deepEqual([t.figure, t.unit], ["507", "rpm"])
  assert.equal(t.tip, "Case 1 864 · Case 2 224 · GPU fan off", "no unit; a resting fan reads 'fan off'")
  assert.deepEqual(t.detail, [["  Quiet curve", "w"]], "the token's display name without omarchy-fand's label")
  assert.deepEqual(M.homeFans(st, "Normal").detail, [["  Normal curve", "w"]], "the label when known")
  assert.deepEqual(M.homeFans(st, "<b>").detail, [["  ‹b› curve", "w"]], "neutralised")
  assert.equal(M.fanList([st.fans.fans[1]]), "Case 1 864")
  assert.equal(M.fanList([st.fans.fans[3]]), "GPU fan off", "no reading, no unit; 'fan' in full so it is not the GPU that is off")
  assert.equal(M.fanList([]), "")
  const rest = M.homeFans({ ...st, fans: { ...st.fans, fans: [{ ...st.fans.fans[0], rpm: 0 }] } })
  assert.deepEqual([rest.figure, rest.unit], ["off", ""])
  assert.equal(M.homeFans({ ...st, fans: { ...st.fans, fans: [st.fans.fans[1]] } }).figure, "—", "no CPU fan: no figure")
})

test("profile summary from the tune", () => {
  const max = { name: "max", builtin: true, tune: {
    cpu: { boost: true, epp: null, governor: "performance", idle_max: "C1" },
    fans: { profile: "performance" }, gpu: { min_mhz: 1500, power_profile: "base", power_w: 190 },
    platform: { aspm: "performance" }, smu: { co_cores: {}, fast_w: 120, slow_w: 110, stapm_w: 110, tctl_c: 95 },
  } }
  assert.equal(M.profileSummary(max),
    "PPT 120/110 W · STAPM 110 W · Tctl 95 °C · governor performance · ≤C1 · GPU 190 W · GPU ≥ 1500 MHz · fans Cool · ASPM performance",
    "Max carries no Curve Optimizer (the owner's call): its limits only")
  const eco = { name: "eco", builtin: true, tune: { cpu: { boost: false, epp: "power", governor: "powersave" }, fans: { profile: "silent" },
    gpu: { max_mhz: 1800, power_profile: "power_saving", power_w: 100 }, platform: { aspm: "powersupersave" }, smu: {} } }
  assert.equal(M.profileSummary(eco), "no boost · EPP power · GPU 100 W · GPU ≤ 1800 MHz · GPU power saving · fans Quiet · ASPM powersupersave")
  assert.equal(M.profileSummary({ name: "stock", builtin: true, tune: { cpu: {}, smu: {} } }), "Everything at stock")
  assert.equal(M.profileSummary({ name: "custom", builtin: false, tune: { cpu: {}, smu: {} } }), "Sets nothing yet: stock")
  assert.equal(M.profileSummary({ name: "co", tune: { smu: { co_all: -5, co_cores: { 2: -8 } } } }), "CO all −5 (1 per core)")
  assert.equal(M.profileSummary({ name: "co", tune: { smu: { co_cores: { 2: -8, 3: -4 } } } }), "CO on 2 cores")
  assert.equal(M.profileSummary({ name: "x", tune: { smu: { fast_w: 120 } } }), "PPT fast 120 W")
  assert.equal(M.profileSummary({ name: "x" }), "", "no tune in the status")
  assert.equal(M.profileSummary({ name: "x", builtin: true, tune: { gpu: { power_profile: "base" } } }), "Everything at stock", "the base GPU profile says nothing")
  assert.equal(M.profileSummary({ name: "x", tune: { fans: { profile: "<b>" } } }), "fans ‹b›", "neutralised")
  assert.deepEqual(M.profileSummaryParts({ name: "x", tune: { smu: { co_all: -5 }, cpu: { smt: false } } }), ["CO all −5", "SMT off"])
  assert.deepEqual(M.profileSummaryParts({ name: "x", builtin: true, tune: { smu: {} } }), [])
})

test("profile rows carry an icon, a verdict, what the profile does and the tooltip's summary", () => {
  const st = { ...status, profiles: [
    { name: "stock", builtin: true, risky: false, confirmed: false, tune: { smu: {} } },
    { name: "co-test", builtin: false, risky: true, confirmed: true, tune: { smu: { co_all: -5 } } },
    { name: "custom", builtin: false, risky: false, confirmed: false, tune: { smu: {}, cpu: {} } },
  ] }
  const t = M.profileRows(st)
  assert.equal(t.builtins[0].icon, M.profileIcon("stock"))
  assert.equal(t.builtins[0].summary, "Everything at stock")
  assert.equal(t.builtins[0].effect, "factory defaults")
  assert.deepEqual(t.builtins[0].verdict, { kind: "", text: "", tip: "" }, "nothing earned, nothing said")
  assert.equal(t.mine[0].icon, M.profileIcon("co-test"), "the user's own get the generic icon")
  assert.equal(t.mine[0].effect, "CO all −5")
  assert.equal(t.mine[0].label, "co-test")
  assert.equal(t.mine[1].label, "Custom", "the panel's own fork profile reads Custom")
  assert.equal(t.mine[1].effect, "empty · your edits save here")
})

test("tile verdicts: only earned ones, only risky profiles carry test words; crashed, failed, not kept outrank tested", () => {
  const pass = { passed: true, errors: 0, seconds: 120, time: 900 }
  const fail = { passed: false, errors: 3, seconds: 120, time: 900 }
  const v = p => M.tileVerdict(p).text
  assert.equal(v({ builtin: true, risky: true, confirmed: false, crashes: 2 }), "crashed")
  assert.equal(v({ builtin: false, risky: true, confirmed: true, cpu_test: fail }), "failed test")
  assert.equal(v({ builtin: true, risky: true, confirmed: false }), "not kept", "risky and never kept")
  assert.equal(M.tileVerdict({ builtin: true, risky: true, confirmed: false }).kind, "notkept")
  assert.equal(v({ builtin: false, risky: true, confirmed: true, cpu_test: pass, gpu_test: pass }), "kept and tested")
  assert.equal(M.tileVerdict({ builtin: false, risky: true, confirmed: true, cpu_test: { ...pass, seconds: 1800 }, gpu_test: pass }).tip,
    "Kept and tested · 30 min", "the longest passed run")
  // A safe profile carries no test words, a pass or not; a failure is a fault.
  assert.equal(v({ builtin: true, risky: false, gpu_test: pass, tune: { gpu: { power_w: 100 } } }), "", "a safe profile's pass: nothing")
  assert.equal(v({ builtin: true, risky: false, cpu_test: { ...pass, seconds: 1800 } }), "")
  assert.equal(v({ builtin: true, risky: false, cpu_test: fail }), "failed test", "a failure on a safe profile is still a fault")
  // Only earned verdicts: nothing for kept alone, a safe built-in, Stock or an untested profile of the user's.
  assert.equal(v({ builtin: false, risky: true, confirmed: true }), "")
  assert.equal(v({ builtin: true, risky: false, tune: { cpu: { boost: false } } }), "")
  assert.equal(v({ builtin: true, risky: false, tune: { cpu: {} } }), "")
  assert.equal(v({ builtin: false, risky: false, tune: { cpu: { boost: false } } }), "")
  assert.deepEqual(M.tileVerdict({ builtin: true, risky: false }), { kind: "", text: "", tip: "" })
  assert.deepEqual(M.tileVerdict(null), { kind: "", text: "", tip: "" })
  assert.deepEqual(M.profileTests({ cpu_test: fail, gpu_test: null }), [{ kind: "cpu", passed: false, errors: 3, seconds: 120, time: 900, perCore: false }])
})

test("Curve Optimizer: tested only once a per-core run passed", () => {
  const pass = { passed: true, errors: 0, seconds: 120, time: 900 }
  const co = { builtin: false, risky: true, confirmed: true, tune: { smu: { co_all: -5, co_cores: {} } } }
  const v = p => M.tileVerdict(p)
  // An all-core pass (and a GPU one) alone: per-core untested, no ✓.
  assert.deepEqual(v({ ...co, cpu_test: pass, gpu_test: pass }), { kind: "partial", text: "per-core untested", tip: "Per-core untested" })
  assert.deepEqual(v({ ...co, gpu_test: pass }), { kind: "partial", text: "per-core untested", tip: "Per-core untested" }, "a GPU pass says nothing of the cores")
  assert.equal(v({ ...co, tune: { smu: { co_cores: { "3": -10 } } }, cpu_test: pass }).text, "per-core untested", "a per-core offset counts too")
  assert.equal(v({ ...co, tune: { smu: { co_all: 0, co_cores: { "3": 0 } } }, cpu_test: pass }).text, "kept and tested", "0 is stock")
  // A per-core pass: its kind, the per-core record kept apart, or (an
  // older daemon) the per-core marks in its peaks.
  const pc = { ...pass, kind: "cpu-per-core" }
  assert.equal(v({ ...co, cpu_test: pc }).text, "kept and tested")
  assert.equal(v({ ...co, cpu_test: pass, cpu_per_core_test: { ...pc, time: 800 } }).text, "kept and tested")
  assert.equal(v({ ...co, cpu_test: { ...pass, peaks: { cpu_mhz_series: "cpu_mhz_max", samples: 9 } } }).text, "kept and tested")
  assert.equal(v({ ...co, cpu_test: { ...pass, peaks: { cores: [{ core: 0, mhz_avg: 5100 }] } } }).text, "kept and tested")
  assert.equal(v({ ...co, cpu_test: { ...pass, kind: "cpu", peaks: { cpu_mhz_series: "cpu_mhz_max" } } }).text, "per-core untested", "the kind wins")
  // A failed per-core run kept apart under a later all-core pass: failed.
  assert.equal(v({ ...co, cpu_test: pass, cpu_per_core_test: { ...pc, passed: false, errors: 2, time: 800 } }).text, "failed test")
  // The stronger verdicts still outrank it.
  assert.equal(v({ ...co, confirmed: false, cpu_test: pass }).text, "not kept")
  assert.equal(v({ ...co, crashes: 1, cpu_test: pass }).text, "crashed")
  // A safe profile tested all-core: no test words.
  assert.equal(v({ builtin: true, risky: false, tune: { cpu: {} }, cpu_test: pass }).text, "")
  assert.equal(M.perCoreUntested(null), false)
  assert.equal(M.isPerCoreRun(null), false)
  // The tile's tooltip carries the verdict in full.
  assert.equal(v({ ...co, cpu_test: pc }).tip, "Kept and tested · 2 min")
  assert.equal(v({ builtin: true, risky: false, tune: { cpu: {} }, cpu_test: pass }).tip, "")
})

test("the active profile's test line: what ran, how long, when; a CO profile names a per-core run and wants one", () => {
  const co = { name: "co-test", builtin: false, risky: true, confirmed: true, tune: { smu: { co_all: -5 } },
    cpu_test: { passed: true, errors: 0, seconds: 120.3, time: 1000 - 7 * 3600 - 60 },
    gpu_test: { passed: true, errors: 0, seconds: 60.06, time: 1000 - 7 * 3600 } }
  const st = { ...status, active: "co-test", profiles: [...status.profiles, co] }
  assert.deepEqual(M.activeTestLine(st), {
    text: "co-test passed CPU 2 min and GPU 1 min · 7 h ago", hint: "Per-core untested", state: "pass" })
  const long = { ...co, cpu_test: { ...co.cpu_test, seconds: 1800 } }
  assert.equal(M.activeTestLine({ ...st, profiles: [long] }).hint, "Per-core untested", "a long all-core run is still not per-core")
  // A per-core pass: named so; a short one gets the short hint, 30 min none.
  const pc = { ...co, cpu_test: { ...co.cpu_test, kind: "cpu-per-core" } }
  assert.deepEqual(M.activeTestLine({ ...st, profiles: [pc] }), {
    text: "co-test passed per-core 2 min and GPU 1 min · 7 h ago", hint: "Short runs say little about CO margins", state: "pass" })
  const pcLong = { ...co, cpu_test: { ...co.cpu_test, kind: "cpu-per-core", seconds: 1800 } }
  assert.equal(M.activeTestLine({ ...st, profiles: [pcLong] }).hint, "", "30 min or more: no hint")
  // The per-core pass kept apart, an all-core run after it: both listed.
  const both = { ...co, cpu_per_core_test: { ...pcLong.cpu_test, time: 1000 - 9 * 3600 } }
  assert.deepEqual(M.activeTestLine({ ...st, profiles: [both] }), {
    text: "co-test passed CPU 2 min and per-core 30 min and GPU 1 min · 7 h ago", hint: "", state: "pass" })
  const failed = { ...co, cpu_test: { ...co.cpu_test, passed: false, errors: 3 } }
  assert.deepEqual(M.activeTestLine({ ...st, profiles: [failed] }), {
    text: "co-test failed CPU 2 min (3 errors) and passed GPU 1 min · 7 h ago", hint: "", state: "fail" })
  const one = { ...co, cpu_test: { ...co.cpu_test, passed: false, errors: 1 }, gpu_test: null }
  assert.equal(M.activeTestLine({ ...st, profiles: [one] }).text, "co-test failed CPU 2 min (1 error) · 7 h ago")
  // No Curve Optimizer: the plain words.
  const plainP = { ...co, tune: { smu: { fast_w: 90 } } }
  assert.deepEqual(M.activeTestLine({ ...st, profiles: [plainP] }), {
    text: "co-test passed CPU 2 min and GPU 1 min · 7 h ago", hint: "", state: "pass" })
  assert.deepEqual(M.activeTestLine(status), { text: "", hint: "", state: "none" }, "a profile that sets nothing risky: no line")
  const safePass = { ...status, profiles: status.profiles.map(p => p.name === "performance" ? { ...p, cpu_test: { passed: true, errors: 0, seconds: 1800, time: 900 } } : p) }
  assert.deepEqual(M.activeTestLine(safePass), { text: "", hint: "", state: "none" }, "a safe profile's pass: no test words")
  const safeFail = { ...status, profiles: status.profiles.map(p => p.name === "performance" ? { ...p, cpu_test: { passed: false, errors: 2, seconds: 120, time: 900 } } : p) }
  assert.equal(M.activeTestLine(safeFail).state, "fail", "a failure is a fault, on any profile")
  assert.deepEqual(M.activeTestLine({ ...status, active: "max" }), { text: "Max has no stability test yet", hint: "", state: "none" }, "risky: the line asks for a test")
  assert.deepEqual(M.activeTestLine({ ...status, active: "gone" }), { text: "", hint: "", state: "none" })
  assert.deepEqual(M.activeTestLine(null), { text: "", hint: "", state: "none" })
})

test("a profile that sets SMU limits needs a second click while the stock table is unreadable", () => {
  const max = { name: "max", builtin: true, tune: { smu: { fast_w: 120, slow_w: 110, stapm_w: 110 }, gpu: { power_w: 190 } } }
  const co = { name: "co", builtin: false, tune: { smu: { co_all: -10, co_cores: { 2: -5 } } } }
  const eco = { name: "eco", builtin: true, tune: { smu: {}, cpu: { boost: false }, gpu: { power_w: 100 } } }
  assert.equal(M.raisesSmuLimits(max), true)
  assert.equal(M.raisesSmuLimits({ name: "t", tune: { smu: { tctl_c: 85 } } }), true, "Tctl lives in the PM table too")
  assert.equal(M.raisesSmuLimits({ name: "t", tune: { smu: { soc_edc_a: 30 } } }), true)
  assert.equal(M.raisesSmuLimits(co), false, "Curve Optimizer reverts; it is not a limit")
  assert.equal(M.raisesSmuLimits(eco), false, "GPU power reverts too")
  assert.equal(M.raisesSmuLimits({ name: "x" }), false)
  assert.equal(M.raisesSmuLimits(null), false)

  const noTable = { ...status, active: "stock", caps: { smu: true, pm_table: false }, smu: { limits: null, stock: null, applied: {}, needs_reboot: [] },
    profiles: [{ name: "stock", builtin: true, tune: { smu: {} } }, max, co, eco] }
  assert.equal(M.stockUnreadable(noTable), true)
  assert.equal(M.stockUnreadable({ ...noTable, caps: { smu: true }, smu: { stock: null } }), true, "no stock set read: the same")
  assert.equal(M.stockUnreadable({ ...noTable, caps: { smu: true, pm_table: true }, smu: { stock: { fast_limit: 65 } } }), false)
  assert.equal(M.stockUnreadable({ ...noTable, caps: { smu: false, pm_table: false } }), false, "no SMU at all: nothing can be raised")
  assert.equal(M.stockUnreadable(null), false)

  assert.equal(M.armBeforeApply(noTable, "max"), true, "PPT/STAPM stick until reboot: arm first")
  assert.equal(M.armBeforeApply(noTable, "co"), false)
  assert.equal(M.armBeforeApply(noTable, "eco"), false)
  assert.equal(M.armBeforeApply(noTable, "stock"), false)
  assert.equal(M.armBeforeApply(noTable, "nope"), false)
  assert.equal(M.armBeforeApply({ ...noTable, active: "max" }, "max"), false, "already active: applying it again changes nothing")
  assert.equal(M.armBeforeApply({ ...noTable, caps: { smu: true, pm_table: true }, smu: { stock: { fast_limit: 65 } } }, "max"), false, "stock readable: Revert can put the limits back")
  assert.equal(M.armBeforeApply(null, "max"), false)
})

test("limits held until reboot: readable names, the bar mark and the tooltip line", () => {
  const held = { ...status, smu: { ...status.smu, needs_reboot: ["fast", "tctl", "co_all", "co[3]", "soc_edc"] } }
  assert.equal(M.heldUntilReboot(held), "PPT fast, Temp limit, Curve Optimizer, CO core 3, SoC EDC")
  assert.equal(M.heldUntilReboot(status), "")
  assert.equal(M.heldUntilReboot(null), "")
  assert.equal(M.rebootLabel("<x>"), "‹x›")
  assert.equal(M.barLabel(held, true, "Temps"), "\u{F04C5}↻ 71° · 52°")
  assert.equal(M.barLabel(held, true, "Icon"), "\u{F04C5}↻")
  assert.equal(M.barLabel(status, true, "Icon"), "\u{F04C5}", "no mark when nothing is held")
  const t = M.tooltip(held, true)
  assert.ok(t.indexOf("↻ CPU limits held until reboot: PPT fast, Temp limit") >= 0, t)
  assert.ok(M.tooltip(status, true).indexOf("held") < 0)
})

test("offline hint names the socket", () => {
  const h = M.offlineHint("/run/omarchy-oc/control.sock")
  assert.ok(h.indexOf("systemctl") >= 0)
  assert.ok(h.indexOf("/run/omarchy-oc/control.sock") >= 0)
})

test("pages", () => {
  assert.deepEqual(M.PAGES.map(p => p.key), ["home", "cpu", "gpu", "fans", "safety", "memory", "test"])
  assert.equal(M.pageIndex("gpu"), 2)
  assert.equal(M.pageIndex("nope"), 0)
  assert.equal(M.pageSource("overview"), "pages/Overview.qml")
  assert.equal(M.pageSource("home"), "pages/Overview.qml")
  assert.equal(M.pageSource("safety"), "pages/Auto.qml")
  assert.equal(M.pageSource("auto"), "pages/Auto.qml")
  assert.equal(M.pageSource("test"), "pages/Test.qml")
  M.PAGES.forEach(function (p) {
    assert.ok(p.file, p.key + " has its page")
    assert.ok(p.icon && p.label, p.key + " has an icon and a label")
    assert.ok(p.rail || p.home, p.key + " is on the rail or has a home")
  })
})

test("the rail: Home, CPU, GPU, Fans, then Safety at the foot", () => {
  assert.deepEqual(M.RAIL.map(p => p.key), ["home", "cpu", "gpu", "fans", "safety"])
  assert.deepEqual(M.RAIL.filter(p => p.foot).map(p => p.key), ["safety"])
  assert.equal(M.railIndex("home"), 0)
  assert.equal(M.railIndex("safety"), 4)
  assert.equal(M.railIndex("auto"), 4, "an alias")
  assert.equal(M.railIndex("memory"), -1, "a sub-page is not on the rail")
  assert.equal(M.isRailPage("fans"), true)
  assert.equal(M.isRailPage("test"), false)
  assert.equal(M.isSubPage("test"), true)
  assert.equal(M.isSubPage("memory"), true)
  assert.equal(M.isSubPage("cpu"), false)
  assert.equal(M.isSubPage("nope"), false)
})

test("the rail's words, the sub-page titles and the back link are in en.json", () => {
  const strings = require("../i18n/en.json")
  M.RAIL.forEach(p => {
    assert.ok(strings["rail." + p.key], "rail." + p.key)
    assert.ok(strings["rail." + p.key + ".tip"], "rail." + p.key + ".tip")
  })
  M.PAGES.filter(p => !p.rail).forEach(p => assert.ok(strings["page." + p.key], "page." + p.key))
  assert.ok(strings["nav.back"].indexOf("%1") >= 0)
  for (const k of ["keys.legend", "keys.legend.short"]) assert.ok(/Esc back/.test(strings[k + ".sub"]), k + ".sub")
})

test("page names: every IPC name, aliases, any case; unknown opens Home", () => {
  const names = { overview: "home", home: "home", cpu: "cpu", gpu: "gpu", memory: "memory", fans: "fans",
    auto: "safety", safety: "safety", test: "test" }
  Object.keys(names).forEach(n => assert.equal(M.pageKey(n), names[n], n))
  assert.equal(M.pageKey(" CPU "), "cpu")
  assert.equal(M.pageKey("Auto"), "safety")
  assert.equal(M.pageKey("nope"), "home")
  assert.equal(M.pageKey(""), "home")
  assert.equal(M.pageKey(null), "home")
  assert.equal(M.pageKeyOrEmpty("nope"), "")
  assert.equal(M.pageEntry("auto").key, "safety")
})

test("back target and lit rail button of a sub-page", () => {
  assert.equal(M.backTarget("cpu", ""), "", "a rail page has no back link")
  assert.equal(M.backTarget("memory", ""), "home", "opened by name: its home")
  assert.equal(M.backTarget("test", "cpu"), "cpu", "opened from CPU: back to CPU")
  assert.equal(M.backTarget("test", "test"), "home")
  assert.equal(M.backTarget("test", "nope"), "home")
  assert.equal(M.railKey("gpu", ""), "gpu")
  assert.equal(M.railKey("gpu", "home"), "gpu", "a rail page ignores an origin")
  assert.equal(M.railKey("test", "cpu"), "cpu")
  assert.equal(M.railKey("test", ""), "home")
  assert.equal(M.railKey("test", "memory"), "home", "from a sub-page: that one's rail page")
  assert.equal(M.railKey("overview", ""), "home")
  assert.equal(M.railKey("auto", ""), "safety")
})

test("↑/↓ step along the rail order and wrap", () => {
  assert.equal(M.railStep("home", "", 1), "cpu")
  assert.equal(M.railStep("fans", "", 1), "safety")
  assert.equal(M.railStep("safety", "", 1), "home")
  assert.equal(M.railStep("home", "", -1), "safety")
  assert.equal(M.railStep("memory", "", 1), "cpu", "a sub-page steps from its lit button")
  assert.equal(M.railStep("test", "cpu", 1), "gpu")
  assert.equal(M.railStep("test", "cpu", -1), "home")
})

test("navigate: a back stack of depth 1", () => {
  let s = { page: "home", from: "" }
  s = M.navigate(s, "memory", "open")
  assert.deepEqual(s, { page: "memory", from: "home" })
  assert.deepEqual(M.navigate(s, null, "back"), { page: "home", from: "" })

  s = M.navigate({ page: "cpu", from: "" }, "test", "open")
  assert.deepEqual(s, { page: "test", from: "cpu" })
  assert.deepEqual(M.navigate(s, "test", "open"), s, "the page already shown keeps its origin")
  assert.deepEqual(M.navigate(s, null, "back"), { page: "cpu", from: "" })

  // Sub-page to sub-page: back returns one step, then to that one's home.
  s = M.navigate({ page: "memory", from: "home" }, "test", "open")
  assert.deepEqual(s, { page: "test", from: "memory" })
  s = M.navigate(s, null, "back")
  assert.deepEqual(s, { page: "memory", from: "" })
  assert.deepEqual(M.navigate(s, null, "back"), { page: "home", from: "" })

  // The rail, the keyboard and IPC jump: no origin kept.
  assert.deepEqual(M.navigate({ page: "cpu", from: "" }, "memory", "jump"), { page: "memory", from: "" })
  assert.deepEqual(M.navigate({ page: "test", from: "cpu" }, "gpu", "open"), { page: "gpu", from: "" })
  assert.deepEqual(M.navigate({ page: "cpu", from: "" }, "auto", "jump"), { page: "safety", from: "" })
  assert.deepEqual(M.navigate({ page: "cpu", from: "" }, "nope", "jump"), { page: "home", from: "" })
  // Back on a rail page stays.
  assert.deepEqual(M.navigate({ page: "gpu", from: "" }, null, "back"), { page: "gpu", from: "" })
  // No state yet: from Home.
  assert.deepEqual(M.navigate(null, "test", "open"), { page: "test", from: "home" })
})

test("takeLive holds a live batch until there is a profile to send it to", () => {
  const changes = { "cpu.epp": "power", "gpu.max_mhz": 2000 }
  assert.deepEqual(M.takeLive(changes, "stock"), { send: changes, keep: {}, profile: "stock" })
  assert.deepEqual(M.takeLive(changes, ""), { send: null, keep: changes, profile: "" }, "offline: hold")
  assert.deepEqual(M.takeLive(changes, null), { send: null, keep: changes, profile: "" }, "no status yet: hold")
  assert.deepEqual(M.takeLive({}, "stock"), { send: null, keep: {}, profile: "stock" }, "nothing to send")
  assert.deepEqual(M.takeLive(null, "stock"), { send: null, keep: {}, profile: "stock" })
})

test("activeProfile reads the live status, empty when there is none", () => {
  assert.equal(M.activeProfile(status), "performance")
  assert.equal(M.activeProfile(null), "")
  assert.equal(M.activeProfile({ ...status, active: null }), "")
})

test("requestError ignores success and the disconnect sentinel", () => {
  assert.equal(M.DISCONNECTED, "disconnected")
  assert.equal(M.requestError(true, { profile: "custom" }), "")
  assert.equal(M.requestError(false, M.DISCONNECTED), "")
  assert.equal(M.requestError(false, "risky changes need Apply: smu.co_all"), "risky changes need Apply: smu.co_all")
  assert.equal(M.requestError(false, null), "request failed")
})

// ---- in-flight live edits ---------------------------------------------------

test("addInflight / clearInflight keep a sent batch until it is accounted for", () => {
  const a = M.addInflight({}, { "gpu.min_mhz": 2000 })
  assert.deepEqual(a, { "gpu.min_mhz": 2000 })
  const b = M.addInflight(a, { "cpu.epp": "power", "gpu.min_mhz": 2100 })
  assert.deepEqual(b, { "gpu.min_mhz": 2100, "cpu.epp": "power" })
  assert.deepEqual(a, { "gpu.min_mhz": 2000 }, "input not mutated")
  assert.deepEqual(M.addInflight(null, null), {})
  assert.deepEqual(M.clearInflight(b, ["gpu.min_mhz"]), { "cpu.epp": "power" })
  assert.deepEqual(M.clearInflight(b, null), {}, "no keys: everything (error reply, disconnect)")
  assert.deepEqual(M.clearInflight(null, ["x"]), {})
})

test("settleInflight drops the keys the active profile's tune now reflects", () => {
  const inflight = { "gpu.min_mhz": 2000, "gpu.max_mhz": 2200, "cpu.epp": "power", "smu.co_cores.2": -20, "cpu.boost": null }
  const st = {
    active: "custom",
    profiles: [
      { name: "stock", tune: { gpu: { min_mhz: 2000, max_mhz: 2200 }, cpu: { epp: "power" } } },
      { name: "custom", tune: { gpu: { min_mhz: 2000, max_mhz: null }, cpu: { epp: "balance_power", boost: null }, smu: { co_cores: { "2": -20 } } } },
    ],
  }
  assert.deepEqual(M.settleInflight(inflight, st), { "gpu.max_mhz": 2200, "cpu.epp": "power" })
  assert.deepEqual(M.settleInflight(inflight, null), inflight, "no status: nothing settles")
  assert.deepEqual(M.settleInflight(inflight, { active: "nope", profiles: [] }), inflight)
  assert.deepEqual(M.settleInflight({}, st), {})
  // A numeric value sent as a string settles against the number the daemon stores.
  assert.deepEqual(M.settleInflight({ "gpu.min_mhz": "2000" }, st), {})
})

test("staged changes survive a live fork and apply to the new active profile (R22)", () => {
  // PPT staged while stock is active.
  let s = M.stage(M.emptyStaged(), "stock", "smu.fast_w", 90)
  // A live EPP edit forks stock into custom: status.active becomes custom.
  s = M.retarget(s, "custom")
  assert.equal(s.profile, "custom")
  assert.deepEqual(s.changes, { "smu.fast_w": 90 }, "not dropped")
  // Staging again keeps both, aimed at custom.
  s = M.stage(s, "custom", "smu.co_all", -10)
  assert.equal(s.profile, "custom")
  assert.deepEqual(s.changes, { "smu.fast_w": 90, "smu.co_all": -10 })
  // Apply goes to the profile that now holds the edits.
  assert.deepEqual(M.applyRequest(s, "custom"), { profile: "custom", changes: { "smu.fast_w": 90, "smu.co_all": -10 }, apply: true })
  // ...even when the staged set still names the profile it was staged on.
  const stale = M.stage(M.emptyStaged(), "stock", "smu.fast_w", 90)
  assert.equal(M.applyRequest(stale, "custom").profile, "custom")
  // Offline (no active profile): the staged set keeps its target.
  assert.equal(M.retarget(s, "").profile, "custom")
  assert.equal(M.applyRequest(s, "").profile, "custom")
  assert.equal(M.retarget(null, "custom").profile, "custom")
  assert.equal(M.stagedCount(M.retarget(null, "custom")), 0)
})

test("default favourites leave out the overclock profile (R23)", () => {
  const fs = require("node:fs")
  const path = require("node:path")
  const man = JSON.parse(fs.readFileSync(path.join(__dirname, "..", "manifest.json"), "utf8"))
  assert.equal(man.barWidget.defaults.favourites, "eco,balanced,performance")
  const field = man.barWidget.schema.find(f => f.key === "favourites")
  assert.equal(field.defaultValue, "eco,balanced,performance")
  const panel = fs.readFileSync(path.join(__dirname, "..", "Panel.qml"), "utf8")
  assert.match(panel, /setting\("favourites", "eco,balanced,performance"\)/)
})

// ---- SMU stock warning (post-install) ---------------------------------------

test("smuStockNotice: SMU up but no PM table means no stock values", () => {
  const noTable = { ...status, caps: { smu: true, pm_table: false, pm_error: "/dev/mem at 0x45e300000: Bad address (os error 14)" } }
  assert.deepEqual(M.smuStockNotice(noTable), { noStock: true, reboot: "" })
  // The PM table reads: nothing to warn about.
  assert.deepEqual(M.smuStockNotice({ ...status, caps: { smu: true, pm_table: true } }), { noStock: false, reboot: "" })
  // No SMU at all: the sliders are disabled with their own reason, not this one.
  assert.deepEqual(M.smuStockNotice(status6), { noStock: false, reboot: "" })
  assert.deepEqual(M.smuStockNotice(null), { noStock: false, reboot: "" })
  assert.deepEqual(M.smuStockNotice({}), { noStock: false, reboot: "" })
})

test("smuStockNotice lists the fields only a reboot restores", () => {
  const st = { ...status, caps: { smu: true, pm_table: false }, smu: { ...status.smu, needs_reboot: ["fast", "tctl"] } }
  assert.deepEqual(M.smuStockNotice(st), { noStock: true, reboot: "fast, tctl" })
  // Shown even when the table reads (the SMU may have refused a stock write).
  const st2 = { ...status, caps: { smu: true, pm_table: true }, smu: { ...status.smu, needs_reboot: ["co[2]"] } }
  assert.deepEqual(M.smuStockNotice(st2), { noStock: false, reboot: "co[2]" })
  // Daemon strings are neutralised for a plain-text sink.
  const st3 = { ...status, caps: { smu: true, pm_table: true }, smu: { ...status.smu, needs_reboot: ["<b>x"] } }
  assert.equal(M.smuStockNotice(st3).reboot.indexOf("<"), -1)
  assert.deepEqual(M.smuStockNotice({ ...status, caps: { smu: true, pm_table: true }, smu: null }), { noStock: false, reboot: "" })
})

test("smuStockNotice names reboot fields with the page's labels", () => {
  const labels = { stapm: "STAPM", fast: "PPT fast", slow: "PPT slow", tctl: "Temp limit", tdc: "TDC", edc: "EDC",
    co_all: "Curve Optimizer", co_core: "Curve Optimizer core %1" }
  const st = { ...status, caps: { smu: true, pm_table: false }, smu: { ...status.smu, needs_reboot: ["fast", "tctl", "co_all", "co[3]", "edc_a", "weird"] } }
  assert.equal(M.smuStockNotice(st, labels).reboot, "PPT fast, Temp limit, Curve Optimizer, Curve Optimizer core 3, EDC, weird")
  // fast and fast_w name the same field once.
  const dup = { ...st, smu: { ...st.smu, needs_reboot: ["fast", "fast_w"] } }
  assert.equal(M.smuStockNotice(dup, labels).reboot, "PPT fast")
  assert.equal(M.smuFieldLabel("slow_w", labels), "PPT slow")
  assert.equal(M.smuFieldLabel("co[0]", {}), "co[0]")
})

// ---- Overview GPU tile at idle ---------------------------------------------

test("stagedLabel names every risky key with its unit", () => {
  assert.equal(M.stagedLabel("smu.fast_w", 65), "PPT fast 65 W")
  assert.equal(M.stagedLabel("smu.slow_w", "60"), "PPT slow 60 W")
  assert.equal(M.stagedLabel("smu.stapm_w", 55), "STAPM 55 W")
  assert.equal(M.stagedLabel("smu.tctl_c", 90), "Tctl 90 °C")
  assert.equal(M.stagedLabel("smu.tdc_a", 60), "TDC 60 A")
  assert.equal(M.stagedLabel("smu.edc_a", 90), "EDC 90 A")
  assert.equal(M.stagedLabel("smu.soc_tdc_a", 20), "SoC TDC 20 A")
  assert.equal(M.stagedLabel("smu.soc_edc_a", 30), "SoC EDC 30 A")
  assert.equal(M.stagedLabel("smu.co_all", -15), "CO all cores −15")
  assert.equal(M.stagedLabel("smu.co_cores.2", -15), "Core 2 −15")
  assert.equal(M.stagedLabel("smu.co_cores.0", 0), "Core 0 ±0")
  assert.equal(M.stagedLabel("gpu.power_w", 190), "GPU power 190 W")
  assert.equal(M.stagedLabel("gpu.power_w", 190.25), "GPU power 190.3 W")
  assert.equal(M.stagedLabel("gpu.min_mhz", 1000), "GPU min 1000 MHz")
  assert.equal(M.stagedLabel("gpu.max_mhz", 2400), "GPU max 2400 MHz")
  assert.equal(M.stagedLabel("gpu.power_window_ms", 2000), "GPU window 2000 ms")
  assert.equal(M.stagedLabel("smu.tctl_c", null), "Tctl stock", "a clear")
  assert.equal(M.stagedLabel("smu.fast_w", "stock"), "PPT fast stock")
  assert.equal(M.stagedLabel("cpu.epp", "power"), "cpu.epp power", "an unknown key prints as itself")
  assert.equal(M.stagedLabel("cpu.epp", "<b>x</b>"), "cpu.epp ‹b›x‹/b›", "typed text is neutralised")
})

test("stagedSummary lists what is staged in staging order", () => {
  const s = M.stage(M.stage(M.stage(M.emptyStaged(), "max", "smu.fast_w", 65), "max", "smu.co_cores.2", -15), "max", "gpu.power_w", 190)
  assert.equal(M.stagedSummary(s), "PPT fast 65 W · Core 2 −15 · GPU power 190 W")
  assert.equal(M.stagedSummary(M.stage(M.emptyStaged(), "max", "smu.tctl_c", 90)), "Tctl 90 °C")
  assert.equal(M.stagedSummary(M.emptyStaged()), "")
  assert.equal(M.stagedSummary(null), "")
  assert.equal(M.stagedSummary(M.unstage(s, "smu.co_cores.2")), "PPT fast 65 W · GPU power 190 W")
})

test("editNote: built-ins fork into custom, user profiles take edits", () => {
  const st = { active: "stock", profiles: [{ name: "stock", builtin: true }, { name: "mine", builtin: false }] }
  assert.equal(M.editNote(st), "edits save to custom")
  assert.equal(M.editNote({ ...st, active: "mine" }), "")
  assert.equal(M.editNote(null), "")
})

test("requestError: a successful apply with failed writes is reported", () => {
  assert.equal(M.requestError(true, { report: { changed: ["epp"], errors: [], notes: [] } }), "")
  assert.equal(M.requestError(true, { report: { errors: ["fast_limit: SMU refused", "co_all: busy"] } }), "Not applied: fast_limit: SMU refused · co_all: busy")
  assert.equal(M.requestError(true, null), "")
})

test("tooltip: names the right-click favourites", () => {
  const st = { active: "stock", profiles: [], cpu: {}, gpu: null }
  assert.match(M.tooltip(st, true, "eco,balanced,performance"), /Right-click: next of Eco → Balanced → Perf/)
  assert.doesNotMatch(M.tooltip(st, true, ""), /Right-click/)
})

// ---- CPU chart, core tile bars, tile hover ---------------------------------

const cpuChartStatus = {
  cpu: {
    model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics",
    cores: [{ core: 0, cpu: 0, tier: "fast" }],
    knobs: { hw_max_mhz: 5273, max_mhz: 5273 },
    reading: { temp: 52, package_w: 19 },
  },
  smu: { applied: {}, limits: null, stock: null, needs_reboot: [] },
  history: {
    t: [1, 2, 3, 4],
    series: { cpu_mhz: [3244, 3248, null, 2954], cpu_temp: [51.8, 51.8, 52, 52], cpu_w: [19.6, 18.8, 19.1, 19.1] },
  },
}

test("cpuChartSeries: the GPU chart's three bands for the CPU, each against its named ceiling", () => {
  const s = M.cpuChartSeries(cpuChartStatus, null, { clock: "c", temp: "t", tempHot: "h", power: "p" },
    { clock: "Clock", temp: "Temp", power: "Power", max: "max", tctl: "Tctl limit", ppt: "PPT", spec: "%1 spec" })
  assert.deepEqual(s.map(x => x.key), ["clock", "temp", "power"])
  assert.deepEqual(s.map(x => x.label), ["Clock", "Temp", "Power"])
  // Clock: the max clock in force now as the line, the scale 1.2 × it
  // (every band, as on the GPU chart: lib/chart.js LIMIT_RATIO).
  assert.equal(M.CPU_CHART_RATIO, require("../lib/chart.js").LIMIT_RATIO)
  assert.deepEqual([s[0].limit, s[0].limitAt, s[0].min, s[0].max], ["max 5273 MHz", 5273, 0, 6328])
  const capped = JSON.parse(JSON.stringify(cpuChartStatus))
  capped.cpu.knobs.max_mhz = 4500
  assert.deepEqual(M.cpuChartSeries(capped, null, {}, {})[0].limit, "max 4500 MHz", "the limit as it is now")
  assert.equal(s[0].value, "2954 MHz")
  assert.deepEqual(s[0].values.slice(0, 3).map(String), ["3244", "3248", "NaN"])
  // Temp: the Tctl limit (the 8500G's 95 °C spec), inside its band.
  assert.deepEqual([s[1].limit, s[1].limitAt, s[1].max], ["Tctl limit 95 °C", 95, 114])
  assert.equal(s[1].hot, false)
  assert.equal(s[1].color, "t")
  // Power: the PPT spec when the PM table is unreadable.
  assert.deepEqual([s[2].limit, s[2].limitAt, s[2].max], ["88 W spec", 88, 106])
  assert.equal(s[2].value, "19 W", "no core_w reading: the package figure alone")
  const withCores = JSON.parse(JSON.stringify(cpuChartStatus))
  withCores.cpu.reading.core_w = 1.26
  assert.equal(M.cpuChartSeries(withCores, null, {}, { cores: "cores" })[2].value, "19 W · cores 1.3 W", "the core share after the package draw")
  assert.ok(s.every(x => x.fill === true && x.digits === 0))
  assert.deepEqual(s.map(x => x.unit), [" MHz", " °C", " W"])
})

test("cpuChartSeries: the fastest core's clock is the Clock band's extra line", () => {
  const st = JSON.parse(JSON.stringify(cpuChartStatus))
  st.history.series.cpu_mhz_max = [5100, 5147, null, 5147]
  const s = M.cpuChartSeries(st, null, { clock: "c" }, { clock: "Clock · avg", peakCore: "peak core" })
  assert.equal(s[0].label, "Clock · avg")
  assert.deepEqual(s[0].extra.values.map(String), ["5100", "5147", "NaN", "5147"])
  assert.equal(s[0].extra.label, "peak core")
  assert.equal(s[0].extra.color, "c")
  assert.equal(s[0].value, "2954 MHz · peak core 5147 MHz", "every number carries its unit")
  // An older history without the series: no extra, the plain value.
  assert.equal(M.cpuChartSeries(cpuChartStatus, null, {}, {})[0].extra, null)
})

test("cpuVcore / cpuHeaderLine: Vcore from the it8689's in0 only, beside the session peaks", () => {
  const volts = [
    { chip: "Motherboard", id: "it8689_90030506/in0", sensor: "in0", volts: 1.0634 },
    { chip: "Motherboard", id: "it8689_90030506/in1", sensor: "in1", volts: 2.052 },
  ]
  const st = { platform: { reading: { volts } } }
  assert.equal(M.cpuVcore(st).text, "Vcore 1.06 V")
  assert.ok(M.cpuVcore(st).tip.includes("board sensor (it8689 in0"))
  // Another chip's in0, or none: nothing.
  assert.deepEqual(M.cpuVcore({ platform: { reading: { volts: [{ id: "nct6798/in0", volts: 1.1 }] } } }), { text: "", tip: "" })
  assert.deepEqual(M.cpuVcore(null), { text: "", tip: "" })
  assert.equal(M.cpuHeaderLine(st), "Vcore 1.06 V")
  assert.equal(M.cpuHeaderLine({ ...st, peaks: { cpu_temp: { value: 88, time: 1 } } }), "Vcore 1.06 V · peak 88 °C")
  assert.equal(M.cpuHeaderLine({}), "")
})

test("cpuLiveHeading: the open History heading carries the session peak, the collapsed bar the Vcore", () => {
  const volts = [{ id: "it8689_90030506/in0", volts: 0.8634 }]
  const st = {
    history: { t: [1, 2], series: { cpu_mhz: [2600, 2675.2], cpu_temp: [53, 54.3], cpu_w: [12, 13.4] } },
    peaks: { cpu_mhz_max: { value: 5147, time: 1 } },
    platform: { reading: { volts } },
  }
  const h = M.cpuLiveHeading(st)
  // The clock, temperature and power are the chart bands' own values:
  // never repeated here. Open: the peak alone; collapsed: the Vcore
  // alone, the one reading nowhere else on the page.
  assert.equal(h.text, "session peak 5147 MHz")
  assert.ok(h.tip.includes("fastest core"))
  assert.equal(h.vcore, "Vcore 0.86 V")
  assert.ok(h.vcoreTip.includes("board sensor"))
  // An older daemon: no peaks, no board sensor: nothing in the heading.
  assert.deepEqual(M.cpuLiveHeading({ history: st.history }), { text: "", tip: "", vcore: "", vcoreTip: "" })
  assert.equal(M.cpuLiveHeading({ ...st, peaks: { cpu_mhz_max: 5000 } }).text, "session peak 5000 MHz", "a bare number")
  assert.deepEqual(M.cpuLiveHeading(null), { text: "", tip: "", vcore: "", vcoreTip: "" })
})

test("cpuLiveAuto: the Live chart opens itself during a CPU test or a Keep/Revert window", () => {
  assert.equal(M.cpuLiveAuto(null), false)
  assert.equal(M.cpuLiveAuto({ stress: null, pending: null }), false)
  assert.equal(M.cpuLiveAuto({ stress: { kind: "cpu" } }), true)
  assert.equal(M.cpuLiveAuto({ stress: { kind: "cpu-per-core" } }), true)
  assert.equal(M.cpuLiveAuto({ stress: { kind: "gpu" } }), false, "a GPU test is watched on the GPU page")
  assert.equal(M.cpuLiveAuto({ pending: { profile: "max" } }), true)
})

test("cpuIdleView: the deepest enabled C-state's share, every state in the tooltip", () => {
  const idle = { window_s: 10, states: [{ name: "POLL", pct: 0.2 }, { name: "C1", pct: 2 }, { name: "C2", pct: 15.6 }, { name: "C3", pct: 82.2 }] }
  const st = { cpu: { idle, knobs: { idle_states: [{ name: "POLL" }, { name: "C1" }, { name: "C2" }, { name: "C3" }] } } }
  const v = M.cpuIdleView(st)
  assert.equal(v.text, "C3 82 %")
  assert.equal(v.tip, "Time in each C-state, last 10 s:\nPOLL 0 %\nC1 2 %\nC2 16 %\nC3 82 %")
  // C3 disabled (≤C2): the deepest state the cores may still enter.
  const capped = { cpu: { idle, knobs: { idle_states: [{ name: "C1" }, { name: "C2" }, { name: "C3", disabled: true }] } } }
  assert.equal(M.cpuIdleView(capped).text, "C2 16 %")
  // The live daemon has no cpu.idle.
  assert.deepEqual(M.cpuIdleView({ cpu: { knobs: {} } }), { text: "", tip: "" })
  assert.deepEqual(M.cpuIdleView(null), { text: "", tip: "" })
})

test("cpuChartRefs: limits in force win over stock and spec; hot within 5 °C of Tctl", () => {
  const tune = { smu: { tctl_c: 85, fast_w: 120 } }
  const r = M.cpuChartRefs(cpuChartStatus, tune)
  assert.deepEqual(r, { ceiling: 5273, tctl: 85, ppt: 120, pptSpec: false })
  const s = M.cpuChartSeries(cpuChartStatus, tune, { temp: "t", tempHot: "h" }, {})
  assert.equal(s[2].limit, "PPT 120 W")
  // An unknown part: no Tctl line, the power band scales to its data.
  const plain = JSON.parse(JSON.stringify(cpuChartStatus))
  plain.cpu.model = "Some CPU"
  const p = M.cpuChartSeries(plain, null, {}, { power: "Power" })
  assert.equal(p[1].limit, "")
  assert.equal(p[1].limitAt, null)
  assert.equal(p[2].limit, "")
  assert.equal(p[2].max, 50)
  assert.equal(p[2].label, "Power · 50 W")
  // Hot: 92 °C against a 95 °C limit.
  const hot = JSON.parse(JSON.stringify(cpuChartStatus))
  hot.history.series.cpu_temp = [90, 92]
  const h = M.cpuChartSeries(hot, null, { temp: "t", tempHot: "h" }, {})
  assert.equal(h[1].hot, true)
  assert.equal(h[1].color, "h")
})

test("coreClockShare: a core's clock as a share of the ceiling", () => {
  assert.equal(M.coreClockShare(2636.5, 5273), 0.5)
  assert.equal(M.coreClockShare(6000, 5273), 1)
  assert.equal(M.coreClockShare(null, 5273), null)
  assert.equal(M.coreClockShare(3000, null), null)
  assert.equal(M.coreClockShare(3000, 0), null)
  assert.equal(M.coBar, undefined, "the core tile prints its offset: no bar under it")
})

test("coreGroups: the core grid's tiers, Zen 4 first, each in core order", () => {
  const tiles = [0, 1, 2, 3, 4, 5].map((c) => ({ core: c, tier: c === 0 || c === 4 ? "fast" : "dense" }))
  const g = M.coreGroups(tiles, true)
  assert.deepEqual(g.map((x) => [x.tier, x.label, x.tiles.map((t) => t.core)]),
    [["fast", "Zen 4", [0, 4]], ["dense", "Zen 4c", [1, 2, 3, 5]]])
  // No dense cores, or the part says it has none: one run, no caption.
  assert.deepEqual(M.coreGroups(tiles, false).map((x) => [x.label, x.tiles.length]), [["", 6]])
  const allFast = tiles.map((t) => ({ ...t, tier: "fast" }))
  assert.deepEqual(M.coreGroups(allFast, true).map((x) => [x.label, x.tiles.length]), [["", 6]])
  // A tile without a known tier stays with the fast ones.
  const odd = [{ core: 0, tier: "fast" }, { core: 1 }, { core: 2, tier: "dense" }]
  assert.deepEqual(M.coreGroups(odd, true).map((x) => x.tiles.map((t) => t.core)), [[0, 1], [2]])
  assert.deepEqual(M.coreGroups([], true), [])
  assert.deepEqual(M.coreGroups(null, true), [])
})

test("profile rows: a crashed profile says so, the active row does nothing", () => {
  const b = M.profileRows(status).builtins
  assert.equal(b[3].crashes, 1)
  assert.deepEqual(b[3].verdict, { kind: "crashed", text: "crashed", tip: "" })
  assert.deepEqual(b[3].state.map(x => x.text), ["home.row.risky", "·", "home.row.crashed"], "a fault in place of the test words (no strings: the keys)")
  assert.equal(b[3].state[2].kind, "fault")
  const crashedKept = { ...status, profiles: [{ name: "x", builtin: false, risky: true, confirmed: true, crashes: 2 }] }
  const c = M.profileRows(crashedKept).mine[0]
  assert.equal(c.verdict.kind, "crashed", "kept but crashed at boot: crashed")
  assert.equal(c.neverKept, false)
  const words = { active: "Active", crashed: "Crashed %1× at boot", neverkept: "never kept", armed: "armed" }
  assert.equal(M.profileRowTip({ ...c, summary: "CO all −5" }, words), "home.row.keep\nCO all −5\nCrashed 2× at boot")
  assert.equal(M.profileRowTip(b[2], words), "Active", "the active row says so (no summary in this fixture)")
  assert.equal(M.profileRowTip({ ...b[2], summary: "PPT 120/110 W", arms: true }, words), "Active\nPPT 120/110 W", "the active row never arms")
  assert.equal(M.profileRowTip({ ...b[3], arms: true }, words), "home.row.keep\nCrashed 1× at boot\narmed",
    "a risky row's caveat first (it says it reverts: no 'never kept' line)")
  assert.equal(M.profileRowTip({ ...b[3], caveat: "" }, words), "Crashed 1× at boot\nnever kept")
  assert.equal(M.profileRowTip(b[0], words), "")
  assert.equal(M.profileRowTip(null, words), "")
  assert.equal(M.rowAction(status, "performance", ""), "none", "the active profile: no re-apply, no Keep/Revert")
  assert.equal(M.rowAction(status, "balanced", ""), "apply")
  assert.equal(M.rowAction(null, "balanced", ""), "none")
  const unreadable = { ...status, caps: { smu: true, pm_table: false },
    profiles: [...status.profiles, { name: "hot", builtin: false, tune: { smu: { fast_w: 120 } } }] }
  assert.equal(M.rowAction(unreadable, "hot", ""), "arm", "first click arms")
  assert.equal(M.rowAction(unreadable, "hot", "hot"), "apply", "second click applies")
  assert.equal(M.rowAction({ ...unreadable, active: "hot" }, "hot", ""), "none", "active and risky: still nothing")
  assert.equal(M.profileRows(unreadable).mine[1].arms, true)
  assert.equal(M.profileRows(status).builtins[3].arms, false, "the stock table readable: one click")
})

test("ago: relative times from the status clock", () => {
  assert.equal(M.ago(995, 1000), "just now")
  assert.equal(M.ago(955, 1000), "45 s ago")
  assert.equal(M.ago(1000 - 4 * 60 - 5, 1000), "4 min ago")
  assert.equal(M.ago(1000 - 3599, 1000), "59 min ago")
  assert.equal(M.ago(1000 - 2 * 3600, 1000), "2 h ago")
  assert.equal(M.ago(1000 - 3 * 86400, 1000), "3 d ago")
  assert.equal(M.ago(1010, 1000), "just now", "a clock skew is not the future")
  assert.equal(M.ago(null, 1000), "")
  assert.equal(M.ago(900, undefined), "")
})

test("health segment of the automation line", () => {
  assert.deepEqual(M.healthParts({ ...status, health: { mce: 0, gpu_hangs: 0, recent: [] } }), { text: "", urgent: false }, "all clear: no segment, the counts go to the tooltip")
  assert.deepEqual(M.healthParts({ ...status, health: { mce: 0, gpu_hangs: 1 } }), { text: "0 MCE · 1 GPU reset", urgent: true })
  assert.deepEqual(M.healthParts({ ...status, health: { mce: 3 } }), { text: "3 MCE · 0 GPU resets", urgent: true })
  assert.deepEqual(M.healthParts(status), { text: "", urgent: false }, "no health block: no segment")
  assert.deepEqual(M.healthParts(null), { text: "", urgent: false })
  assert.equal(M.healthCounts({ ...status, health: { mce: 0, gpu_hangs: 0 } }), "0 MCE · 0 GPU resets")
  assert.equal(M.healthCounts(status), "")
  assert.equal(M.healthTip(status), "")
  assert.equal(M.healthTip({ ...status, health: { mce: 0, gpu_hangs: 0, recent: [] } }), "0 MCE · 0 GPU resets since the daemon started")
  const ev = { ...status, time: 1000, health: { mce: 1, gpu_hangs: 1, recent: ["old"], recent_events: [
    { time: 700, kind: "mce", text: "mce: [Hardware Error]: Machine check events logged" },
    { time: 995, kind: "gpu", text: "xe 0000:03:00.0: [drm] GT0: Engine reset <rcs>" },
  ] } }
  assert.equal(M.healthTip(ev), "Kernel log, newest first:\nGPU · just now: xe 0000:03:00.0: [drm] GT0: Engine reset ‹rcs›\nMCE · 5 min ago: mce: [Hardware Error]: Machine check events logged",
    "newest first, with times, neutralised")
  assert.equal(M.healthTip({ ...status, health: { mce: 1, gpu_hangs: 0, recent: ["a", "b"] } }), "Kernel log, newest first:\nb\na", "older daemon: the strings without times")
  const many = { ...status, health: { mce: 9, gpu_hangs: 0, recent_events: Array.from({ length: 9 }, (_, i) => ({ time: 1000, kind: "mce", text: "x".repeat(200) + i })) } }
  const lines = M.healthTip(many).split("\n")
  assert.equal(lines.length, 6, "a heading and the last five")
  assert.ok(lines[1].length < 110 && lines[1].endsWith("…"), "long kernel lines are clipped")
  // A newer daemon classes each event: the tooltip names the part.
  const classed = { ...status, time: 1000, health: { mce: 2, gpu_hangs: 0, recent_events: [
    { time: 700, kind: "mce", class: "unknown", text: "a" },
    { time: 700, kind: "mce", class: "memory", text: "b" },
    { time: 990, kind: "mce", class: "fabric", text: "c" },
  ] } }
  assert.equal(M.healthTip(classed), "Kernel log, newest first:\nMCE · fabric · 10 s ago: c\nMCE · memory controller · 5 min ago: b\nMCE · 5 min ago: a")
})

test("session peaks: a tile's tooltip only, nothing on the tile", () => {
  const st = { ...status, time: 1000, peaks: {
    since: 1000 - 3 * 3600,
    cpu_temp: { value: 71.4, time: 1000 - 240 }, cpu_mhz_max: { value: 5249, time: 1000 - 7200 }, cpu_w: null,
    gpu_temp: null, gpu_w: { value: 150.3, time: 995 }, gpu_mhz: { value: 2400, time: 400 },
    fan_cpu_rpm: { value: 1203, time: 1000 - 60 },
  } }
  assert.deepEqual(M.tilePeaks(st, "cpu"),
    { tip: "Peaks since the daemon started 3 h ago\nTemp 71 °C · 4 min ago\nClock 5249 MHz · 2 h ago" })
  assert.deepEqual(M.tilePeaks(st, "gpu"),
    { tip: "Peaks since the daemon started 3 h ago\nClock 2400 MHz · 10 min ago\nPower 150 W · just now" })
  assert.equal(M.tilePeaks(st, "fans").tip, "Peaks since the daemon started 3 h ago\nCPU fan 1203 rpm · 1 min ago")
  assert.equal(M.tilePeaks(st, "cpu").sub, undefined, "a session peak never sits under the 'last 2 min' heading")
  assert.deepEqual(M.tilePeaks(st, "memory"), { tip: "" }, "no memory peak")
  assert.deepEqual(M.tilePeaks(status, "cpu"), { tip: "" }, "an older daemon: nothing")
  assert.deepEqual(M.tilePeaks({ ...st, peaks: { since: 1, cpu_temp: null } }, "cpu"), { tip: "" }, "no peak yet: nothing")
  assert.deepEqual(M.tilePeaks(null, "cpu"), { tip: "" })
})

// ---- round 11: CPU page ------------------------------------------------------

test("limitView: the active profile's own value that only a reboot undoes is heldOwn, not held", () => {
  const smuNo = (smu) => ({ ...status6, caps: { smu: true, pm_table: false }, smu: { limits: null, stock: null, applied: {}, needs_reboot: [], ...smu } })
  // Max is active and sets PPT fast 120 W; no PM table, so no stock to go back to.
  const own = M.limitView(smuNo({ applied: { fast_w: 120 } }), "fast", "smu.fast_w", { smu: { fast_w: 120 } }, null)
  assert.equal(own.held, false, "not left over from another profile")
  assert.equal(own.heldOwn, true)
  assert.equal(own.value, 120)
  // Listed by the daemon while the profile asks for it: still its own.
  assert.equal(M.limitView(smuNo({ needs_reboot: ["fast"] }), "fast", "smu.fast_w", { smu: { fast_w: 120 } }, null).heldOwn, true)
  // Left over from another profile: held (the fault), never heldOwn.
  const left = M.limitView(smuNo({ applied: { fast_w: 120 } }), "fast", "smu.fast_w", { smu: {} }, null)
  assert.equal(left.held, true)
  assert.equal(left.heldOwn, false)
  // A readable stock table: the daemon can put it back, nothing is held.
  const live = { ...status6, caps: { smu: true, pm_table: true }, smu: { limits: { fast_limit: 120 }, stock: { fast_limit: 88 }, applied: { fast_w: 120 }, needs_reboot: [] } }
  assert.equal(M.limitView(live, "fast", "smu.fast_w", { smu: { fast_w: 120 } }, null).heldOwn, false)
  // Not applied yet (nothing in force), or a staged edit over it: not held.
  assert.equal(M.limitView(smuNo({}), "fast", "smu.fast_w", { smu: { fast_w: 120 } }, null).heldOwn, false)
  assert.equal(M.limitView(smuNo({ applied: { fast_w: 120 } }), "fast", "smu.fast_w", { smu: { fast_w: 120 } }, { "smu.fast_w": 100 }).heldOwn, false)
})

test("limitReadout: heldOwn reads as the number over a plain \"until reboot\"", () => {
  const w = { held: "held until reboot", heldOwn: "until reboot", heldUnknown: "unknown", stock: "stock", spec: "%1 spec", boot: "%1 stock", noSpec: "no spec" }
  assert.deepEqual(M.limitReadout({ value: 120, held: false, heldOwn: true, set: true, stock: 88, stockSpec: true }, " W", w), { readout: "120 W", note: "until reboot", tip: "" })
  // The fault keeps its own words.
  assert.deepEqual(M.limitReadout({ value: 120, held: true, heldOwn: false, stock: 88, stockSpec: true }, " W", w), { readout: "120 W", note: "held until reboot", tip: "" })
  // Without the word (an old caller), the set row's usual provenance.
  const old = { ...w }
  delete old.heldOwn
  assert.deepEqual(M.limitReadout({ value: 120, held: false, heldOwn: true, set: true, stock: 88, stockSpec: true }, " W", old), { readout: "120 W", note: "88 W spec", tip: "" })
})

test("cpuHeadline / cpuCoreWatts: the session peak when the daemon has one; core power for the chart", () => {
  const r = { ...status6.cpu.reading, temp: 52.9, package_w: 20.2, core_w: 9.4 }
  const st = { ...status6, cpu: { ...status6.cpu, reading: r } }
  assert.equal(M.cpuHeadline(st).valueLabel, "CPU")
  assert.equal(M.cpuCoreWatts(st), "9.4 W", "one decimal under 10 W")
  assert.equal(M.cpuCoreWatts({ cpu: { reading: { core_w: 0.72 } } }), "0.7 W")
  assert.equal(M.cpuCoreWatts({ cpu: { reading: { core_w: 24.6 } } }), "25 W")
  assert.equal(M.cpuCoreWatts(status6), "", "no reading")
  assert.equal(M.cpuCoreWatts(null), "")
  assert.equal(M.cpuHeadline(st).peak, "", "an older daemon: no peaks")
  const pk = { ...st, peaks: { since: 1, cpu_temp: { value: 88.4, time: 5 }, cpu_mhz_max: { value: 5249.0, time: 6 }, gpu_temp: null } }
  assert.equal(M.cpuHeadline(pk).peak, "peak 88 °C · 5249 MHz")
  assert.equal(M.cpuPeakLine({ peaks: { cpu_temp: null, cpu_mhz_max: { value: 4800, time: 1 } } }), "peak 4800 MHz")
  assert.equal(M.cpuPeakLine({ peaks: { cpu_temp: { value: 61, time: 1 }, cpu_mhz_max: null } }), "peak 61 °C")
  assert.equal(M.cpuPeakLine({ peaks: { since: 1 } }), "")
  assert.equal(M.cpuPeakLine(null), "")
})

test("cpuLiveSummary: the collapsed Live row reads the newest sample of each band", () => {
  const h = (s) => ({ history: { series: s } })
  assert.equal(M.cpuLiveSummary(h({ cpu_mhz: [3000, 3386.4], cpu_temp: [55, 57.2], cpu_w: [18, 20.4] })), "3386 MHz avg · 57 °C · 20 W")
  assert.equal(M.cpuLiveSummary(h({ cpu_mhz: [3386, null], cpu_temp: [57] })), "3386 MHz avg · 57 °C", "a gap at the end: the last real sample; no power series: left out")
  assert.ok(M.cpuLiveSummary(h({ cpu_mhz: [3386], cpu_temp: [57], cpu_w: [20] })).length <= 30, "short enough for a section hint")
  assert.equal(M.cpuLiveSummary(h({})), "")
  assert.equal(M.cpuLiveSummary(null), "")
})

test("fmtMhz: a core tile's clock in MHz like the rest of the CPU page", () => {
  assert.equal(M.fmtMhz(2394.235), "2394 MHz")
  assert.equal(M.fmtMhz(null), "")
})

test("CPU page copy: the held-own note, the History heading, and every key the page asks for", () => {
  const strings = require("../i18n/en.json")
  assert.equal(strings["cpu.limit.held_own"], "until reboot")
  assert.equal(strings["cpu.history"], "Live charts", "the section is named for what it holds")
  assert.equal(strings["gpu.history"], "Live charts")
  assert.equal(strings["cpu.clock.dense_tip"], undefined, "the Zen 4c track ends at its rating: nothing to explain")
  assert.equal(strings["gpu.staged"], "staged", "a staged row says staged, never needs Apply")
  assert.equal(strings["gpu.power.apply"], undefined)
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Cpu.qml"), "utf8")
  for (const m of page.matchAll(/strings\.t\("([a-z0-9_.-]+)"\)/g)) assert.ok(m[1] in strings, "en.json has " + m[1])
})

test("Home's subtitle: '<profile> active', kept or reverting, then the automation", () => {
  const strings = require("../i18n/en.json")
  const t = k => strings[k]
  const tn = (k, n) => { const v = strings[k]; return typeof v === "object" ? (n === 1 ? v.one : v.other) : v }
  const text = st => M.homeSubtitle(st, t, tn).map(p => p[0]).join(" ")
  const off = { ...status, rules: [] }
  assert.equal(text(off), "Perf active · Automation off", "a safe profile: no kept word, no test word")
  assert.deepEqual(M.homeSubtitle(off, t, tn).slice(0, 2), [["Perf", "f"], ["active", "w"]], "the name in fg, 'active' as its row says")
  assert.equal(text({ ...off, active: "max" }), "Max active · not kept · Automation off", "a risky profile: kept or not; its test is the Health well's")
  const co = { name: "co-test", builtin: false, risky: true, confirmed: true, tune: { smu: { co_all: -5 } } }
  const st = { ...off, active: "co-test", profiles: [...status.profiles, co] }
  assert.equal(text(st), "co-test active · kept · Automation off")
  assert.equal(text({ ...st, pending: { profile: "co-test", remaining: 14 } }), "co-test active · reverting in 14 s · Automation off")
  assert.deepEqual(M.homeSubtitle({ ...st, pending: { profile: "co-test", remaining: 14 } }, t, tn).slice(3, 6), [["reverting in", "w"], ["14", "n"], ["s", "w"]], "the countdown mono")
  assert.equal(text({ ...st, auto_switch: true, auto_profile: "max", rules: status.rules }), "co-test active · kept · Automation on · 1 rule → Max")
  assert.equal(text({ ...off, active: "gone" }), "Automation off", "no active profile it knows: the automation alone")
  assert.deepEqual(M.homeSubtitle(null, t, tn), [])
  assert.equal(M.homeAutomation({ ...off, auto_switch: true }, t, tn), "Automation on · no rules")
  assert.equal(M.homeAutomation(null, t, tn), "")
})

test("Home's Health well: the watchdog, then the active profile's test or the memory's; failures urgent; all fine in one line", () => {
  const strings = require("../i18n/en.json")
  const t = k => strings[k]
  const tn = (k, n) => { const v = strings[k]; return typeof v === "object" ? (n === 1 ? v.one : v.other) : v }
  const now = status.time
  const words = parts => parts.map(p => p[0]).join(" ")
  const lines = h => h.rows.map(r => [words(r.title), words(r.detail), words(r.state)].filter(s => s !== "").join(" | "))
  const base = { ...status, rules: [], watchdog: { enabled: true, fallback: "stock", last_trip: null } }
  const untested = { state: "", mts: 6400, record: null }
  const passed = { state: "pass", mts: 6400, record: { passed: true, time: now - 7200 } }
  // A safe profile, the memory untested: the watchdog and the memory.
  let h = M.homeHealth(base, t, tn, untested)
  assert.deepEqual(lines(h), ["Watchdog on | never tripped · Automation off", "Memory untested | at 6400 MT/s"])
  assert.equal(h.clear, false)
  assert.deepEqual(h.rows.map(r => [r.key, r.mark, r.door, r.test]), [["watchdog", "ok", "safety", ""], ["memory", "open", "memory", "mem"]])
  assert.deepEqual(h.rows[1].detail, [["at", "w"], ["6400", "n"], ["MT/s", "w"]], "the speed mono")
  assert.deepEqual(lines(M.homeHealth(base, t, tn, { ...untested, state: "partial" })).slice(1), ["Memory partly tested | at 6400 MT/s"])
  // All fine: one line says so.
  h = M.homeHealth(base, t, tn, passed)
  assert.deepEqual(lines(h), ["Watchdog on | never tripped · memory ✓ passed"])
  assert.equal(h.clear, true)
  // The memory failed: urgent, with its age.
  const failed = { state: "fail", mts: 6400, record: { passed: false, time: now - 3600 } }
  h = M.homeHealth(base, t, tn, failed)
  assert.deepEqual(lines(h).slice(1), ["Memory ✗ failed | at 6400 MT/s · 1 h ago"])
  assert.deepEqual(h.rows[1].title[1], ["✗ failed", "u"])
  assert.equal(h.rows[1].mark, "fail")
  // A risky active profile with no test: its row, in place of the memory's.
  h = M.homeHealth({ ...base, active: "max" }, t, tn, untested)
  assert.deepEqual(lines(h), ["Watchdog on | never tripped · Automation off", "Max untested | needs a test"])
  assert.deepEqual([h.rows[1].door, h.rows[1].test, h.rows[1].mark], ["test", "profile", "open"])
  assert.deepEqual(lines(M.homeHealth({ ...base, active: "max" }, t, tn, failed)).slice(1), ["Max untested | needs a test", "Memory ✗ failed | at 6400 MT/s · 1 h ago"],
    "a memory failure is never hidden")
  const co = { name: "co-test", builtin: false, risky: true, confirmed: true, tune: { smu: { co_all: -5 } },
    cpu_test: { passed: true, errors: 0, seconds: 120, time: now - 7200 } }
  const coOn = { ...base, active: "co-test", profiles: [...status.profiles, co] }
  h = M.homeHealth(coOn, t, tn, passed)
  assert.deepEqual(lines(h).slice(1), ["co-test per-core untested | needs a per-core test"])
  assert.equal(h.rows[1].tip, "co-test passed CPU 2 min · 2 h ago\nPer-core untested", "the record in full")
  assert.equal(h.clear, false)
  const coFail = { ...coOn, profiles: [...status.profiles, { ...co, cpu_test: { ...co.cpu_test, passed: false, errors: 3, kind: "cpu-per-core" } }] }
  h = M.homeHealth(coFail, t, tn, passed)
  assert.deepEqual(lines(h).slice(1), ["co-test ✗ per-core failed | 2 h ago"])
  assert.equal(h.rows[1].title[1][1], "u", "a failure in urgent")
  assert.equal(h.rows[1].mark, "fail")
  const coPass = { ...coOn, profiles: [...status.profiles, { ...co, cpu_test: { ...co.cpu_test, kind: "cpu-per-core", seconds: 1800 } }] }
  assert.equal(M.homeHealth(coPass, t, tn, passed).clear, true, "its per-core pass: nothing to do")
  // The watchdog: a recent trip or a hardware error urgent, an older trip dim, off dim.
  const trip = { ...base, watchdog: { ...base.watchdog, last_trip: { time: now - 7200, reason: "cpu_temp", to: "stock" } } }
  h = M.homeHealth(trip, t, tn, passed)
  assert.deepEqual(lines(h), ["Watchdog on | Tripped 2 h ago · Automation off"])
  assert.deepEqual([h.rows[0].mark, h.rows[0].state[0][1], h.clear], ["fail", "u", false])
  const old = { ...trip, time: now + 3 * 86400 }
  assert.deepEqual(lines(M.homeHealth(old, t, tn, passed)), ["Watchdog on | last tripped 3 d ago · memory ✓ passed"])
  assert.equal(lines(M.homeHealth({ ...base, health: { mce: 1, gpu_hangs: 0 } }, t, tn, passed))[0], "Watchdog on | 1 MCE · Automation off")
  h = M.homeHealth({ ...base, watchdog: { enabled: false } }, t, tn, passed)
  assert.deepEqual(lines(h), ["Watchdog off | never tripped · Automation off"])
  assert.deepEqual([h.rows[0].mark, h.clear], ["off", false])
  assert.deepEqual(lines(M.homeHealth({ ...base, watchdog: null }, t, tn, passed)), ["Safety | Automation off"], "an older daemon: no watchdog words")
  assert.deepEqual(M.homeHealth(null, t, tn, passed), { clear: false, rows: [] })
  assert.deepEqual(lines(M.homeHealth(base, t, tn, null)).slice(1), ["Memory untested"], "no verdict, no speed: untested")
  // Home wires it: the memory verdict from lib/test.js, the Test button by kind.
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Overview.qml"), "utf8")
  assert.match(page, /Model\.homeHealth\(st, strings\.t, strings\.tn, memVerdict\)/)
  assert.match(page, /page\.openTest\(modelData\.test === "mem" \? "mem" : page\.testKind\)/, "the memory tab, or the active profile's own test")
  for (const m of page.matchAll(/strings\.tn?\("([a-z0-9_.-]*[a-z0-9_-])"/g)) assert.ok(m[1] in strings, "en.json has " + m[1])
})

test("Home's readout columns: a big figure, a detail line, a neutral trace over the history; Memory a bar", () => {
  const strings = require("../i18n/en.json")
  const t = k => strings[k]
  const hybrid = { ...status, cpu: { ...status.cpu, reading: { ...status.cpu.reading, tier_mhz: { fast: 3361, dense: 2605 } } },
    gpu: { ...status.gpu, reading: { ...status.gpu.reading, vram_temp: 44 } }, mem: { ...status.mem, mts: 6400 },
    watchdog: { enabled: true, gpu_max_c: 100 }, history: { t: [1, 2, 3], series: { cpu_temp: [70, 71, 72], gpu_temp: [50, 51, 52], fan_cpu: [1600, 1650, 1662] } } }
  const cols = M.homeReadouts(hybrid, t, "Cool")
  const words = parts => parts.map(p => p[0]).join(" ")
  assert.deepEqual(cols.map(c => [c.key, c.label, c.door]), [["cpu", "CPU", "cpu"], ["gpu", "GPU", "gpu"], ["fans", "CPU fan", "fans"], ["memory", "Memory", "memory"]])
  assert.deepEqual(cols.map(c => words(c.figure)), ["71 °C · 38 W", "52 °C · 141 W", "1662 rpm", "8.8 / 15.2"])
  assert.deepEqual(cols[0].figure, [["71", "n"], ["°C", "w"], ["·", "w"], ["38", "n"], ["W", "w"]], "figures large and mono, units small")
  assert.deepEqual(cols.map(c => words(c.detail)), ["3361 · 2605 MHz", "mem 44 °C", "Cool curve", "6400 MT/s"])
  assert.match(cols[0].tip, /^Zen 4 3361 · Zen 4c 2605 MHz/, "the tier names in the tooltip")
  assert.match(cols[1].tip, /^Arc A580 · 2400 MHz/, "the card and its clock in the tooltip")
  assert.equal(cols[3].tip, "8.8 of 15.2 GiB used")
  // The traces: the history series, each on its page chart's scale; the limit dashed.
  assert.deepEqual(cols[0].trace.values, [70, 71, 72])
  assert.equal(cols[1].trace.limit, 100, "the GPU against the watchdog's trip")
  assert.equal(cols[1].trace.max, 120)
  assert.equal(cols[2].trace.limit, null)
  assert.equal(cols[2].trace.max, 2100, "the fan to its peak, 2000 rpm at least")
  assert.equal(cols[3].trace, null)
  assert.ok(Math.abs(cols[3].bar - 9011 / 15591) < 1e-9, "Memory: the used share as a bar")
  // Without tiers: the busiest core's clock; no VRAM temperature: the GPU's clock.
  const plain = M.homeReadouts(status, t, "Cool")
  assert.deepEqual(plain.map(c => words(c.detail)), ["5100 MHz", "2400 MHz", "Cool curve", "GiB"])
  assert.deepEqual([plain[0].trace.limit, plain[0].trace.max], [95, 114], "the Tctl in force, here the part's spec, on the CPU chart's scale")
  // Offline: dashes, never a crash.
  const none = M.homeReadouts(null, t, "")
  assert.deepEqual(none.map(c => words(c.figure)), ["—", "—", "—", "—"])
  assert.equal(none[3].bar, null)
})

test("a row says what a profile does, in the owner's terms: the CPU, then the fan curve", () => {
  const e = tune => M.profileEffect({ name: "x", builtin: false, tune: tune })
  assert.deepEqual(M.profileEffect({ name: "stock", builtin: true, tune: { smu: {}, cpu: {} } }), ["factory defaults"])
  assert.deepEqual(e({ smu: {}, cpu: {}, gpu: {}, fans: {} }), ["no changes"], "an owner's profile that sets nothing")
  assert.deepEqual(M.profileEffect({ name: "custom", builtin: false, tune: { smu: {}, cpu: {} } }), ["empty", "your edits save here"],
    "Custom before its first edit: where edits go")
  assert.deepEqual(e({ cpu: { boost: false, epp: "power" }, fans: { profile: "silent" }, gpu: { power_w: 100 } }), ["low power", "Quiet curve"],
    "the CPU and the curve; the GPU only when the CPU is left alone")
  assert.deepEqual(e({ cpu: { boost: true, epp: "balance_performance" }, fans: { profile: "balanced" } }), ["boost on", "Normal curve"])
  assert.deepEqual(e({ cpu: { boost: true, governor: "performance" }, fans: { profile: "performance" } }), ["full speed", "Cool curve"])
  assert.deepEqual(e({ smu: { fast_w: 120, slow_w: 110, stapm_w: 110 }, cpu: { governor: "performance" }, fans: { profile: "performance" }, gpu: { power_w: 190 } }),
    ["PPT 120 W", "Cool curve"], "Max: the power limit outranks the speed word")
  assert.deepEqual(e({ smu: { fast_w: 95, co_all: -10 } }), ["PPT 95 W", "CO all −10"])
  assert.deepEqual(e({ smu: { co_all: -5, co_cores: {} } }), ["CO all −5"])
  assert.deepEqual(e({ smu: { co_all: 0, co_cores: { "2": -10, "3": 0 } } }), ["CO 1 core"], "an offset of 0 is stock")
  assert.deepEqual(e({ cpu: { max_mhz: 4000 } }), ["≤ 4000 MHz"])
  assert.deepEqual(e({ gpu: { power_w: 190 } }), ["GPU 190 W"], "a GPU-only profile")
  assert.deepEqual(M.profileEffect(null), [])
  assert.deepEqual(M.profileEffect({ name: "x" }), [], "no tune in the status")
  // Home shows the panel's own fork profile as "Custom", the owner's names as typed.
  const rows = M.profileRows({ ...status, profiles: [{ name: "custom", builtin: false, tune: {} }, { name: "co-test", builtin: false, risky: true, tune: { smu: { co_all: -5 } } }] }).mine
  assert.deepEqual(rows.map(x => x.label), ["Custom", "co-test"])
  assert.equal(rows[1].effect, "CO all −5")
  assert.equal(rows[1].risky, true)
})

test("a row's state: 'active' (no ✓), else on a risky one 'risky ·' and its test; a fault on any; a note on what applying does", () => {
  const strings = require("../i18n/en.json")
  const t = k => strings[k]
  const st = { ...status, caps: { smu: true, pm_table: false }, profiles: [
    { name: "performance", builtin: true, risky: false, confirmed: false, tune: { cpu: { governor: "performance" }, fans: { profile: "performance" } } },
    { name: "max", builtin: true, risky: true, confirmed: false, tune: { smu: { fast_w: 120, slow_w: 110 }, cpu: { governor: "performance" } } },
    { name: "custom", builtin: false, risky: false, tune: { smu: {}, cpu: {} } },
  ] }
  const words = r => r.state.map(x => x.text).join(" ")
  const rows = M.profileRows(st, t)
  assert.equal(words(rows.builtins[0]), "active")
  assert.equal(rows.builtins[0].state[0].kind, "active")
  assert.equal(rows.builtins[0].note, "", "a safe active row: no second line")
  assert.equal(words(rows.builtins[1]), "risky · untested", "Max untested")
  assert.ok(rows.builtins[1].state.every(x => x.kind === ""), "untested is dim")
  assert.equal(rows.builtins[1].caveat, "20 s to keep or revert · PPT stays until reboot", "it sets power limits the stock of which cannot be read back")
  assert.equal(rows.builtins[1].note, "", "only the active row has a second line: the caveat is the tooltip's")
  assert.equal(M.profileRows({ ...st, caps: { smu: true }, smu: { stock: { fast_limit: 88 } } }, t).builtins[1].caveat, "20 s to keep or revert",
    "the stock table readable: the limits revert too")
  assert.equal(M.profileRows({ ...st, confirm_seconds: 30 }, t).builtins[1].caveat.split(" · ")[0], "30 s to keep or revert")
  assert.equal(M.profileRowTip(rows.builtins[1], {}).split("\n")[0], "20 s to keep or revert · PPT stays until reboot", "the tooltip leads with it")
  assert.equal(words(rows.mine[0]), "", "a safe profile: no test words")
  assert.deepEqual([rows.mine[0].note, rows.mine[0].caveat], ["", ""])
  const withTest = (name, extra) => M.profileRows({ ...st, profiles: st.profiles.map(p => p.name === name ? { ...p, ...extra } : p) }, t)
  const long = { passed: true, errors: 0, seconds: 1800, time: 900 }
  const max = n => withTest("max", n).builtins[1]
  assert.equal(words(max({ confirmed: true, cpu_test: long })), "risky · ✓ 30 min")
  assert.equal(words(max({ confirmed: true, cpu_test: { ...long, seconds: 120 } })), "risky · ✓ 2 min short", "under 30 min: short, visibly")
  assert.equal(words(max({ cpu_test: { ...long, passed: false, errors: 2 } })), "risky · ✗ failed")
  assert.equal(max({ cpu_test: { ...long, passed: false, errors: 2 } }).state[2].kind, "fault")
  assert.equal(words(max({ crashes: 1 })), "risky · ✗ crashed")
  assert.equal(words(withTest("max", {}).builtins[1]), "risky · untested")
  const maxOn = M.profileRows({ ...st, active: "max" }, t).builtins[1]
  assert.equal(words(maxOn), "active", "the active risky one: its test is the Health well's")
  assert.deepEqual([maxOn.note, maxOn.noteHot], ["PPT stays until reboot", false], "kept or not, what it left until reboot")
  const maxPending = M.profileRows({ ...st, active: "max", pending: { profile: "max", remaining: 14 } }, t).builtins[1]
  assert.deepEqual([maxPending.note, maxPending.noteHot], ["14 s to keep or revert · PPT stays until reboot", true], "its Keep window counting down")
  assert.equal(M.profileRows({ ...st, active: "max", caps: { smu: true }, smu: { stock: { fast_limit: 88 } } }, t).builtins[1].note, "",
    "kept, the stock table readable: nothing to add")
  // A CO profile with only an all-core pass: per-core untested.
  const co = M.profileRows({ ...st, profiles: [{ name: "co-test", builtin: false, risky: true, confirmed: true, tune: { smu: { co_all: -5 } },
    cpu_test: { ...long, seconds: 120 }, gpu_test: { ...long, seconds: 60 } }] }, t).mine[0]
  assert.equal(words(co), "risky · per-core untested")
  assert.equal(co.caveat, "20 s to keep or revert", "Curve Optimizer reverts: no reboot words")
  assert.equal(co.note, "")
  assert.equal(co.verdict.tip, "Per-core untested")
  // A safe row: a pass says nothing, a failure is a fault (also on the active one).
  const perf = n => withTest("performance", n).builtins[0]
  assert.equal(words(perf({ cpu_test: long })), "active")
  assert.equal(words(perf({ cpu_test: { ...long, passed: false } })), "✗ failed · active")
  assert.equal(words(M.profileRows({ ...st, active: "max", profiles: st.profiles.map(p => p.name === "performance" ? { ...p, cpu_test: { ...long, passed: false } } : p) }, t).builtins[0]),
    "✗ failed", "a safe profile's failure, not active")
})

test("page headers: CPU and GPU say the part, the active profile and where an edit goes on one subtitle line; GPU has a test door; the toast never lingers", () => {
  const fs = require("fs"), path = require("path")
  const read = (f) => fs.readFileSync(path.join(__dirname, "..", f), "utf8")
  const strings = require("../i18n/en.json")
  for (const f of ["pages/Cpu.qml", "pages/Gpu.qml"]) {
    const page = read(f)
    assert.match(page, /EditStrip \{\n\s+id: noteStrip\n\s+root: page\.root\n\s+visible: shown\n\s+width: parent\.width\n\s+lead: /, f + ": the subtitle line leads with the part")
    assert.doesNotMatch(page, /editNote: true/, f + ": one subtitle line, not a caption and a note")
    // The page carries its own Apply bar at its foot; the toast stands aside.
    assert.match(page, /StageBar \{\n\s+id: slot\n[^}]*inPage: true/, f)
    assert.match(page, /onToastTextChanged/, f + " drops the toast: the bottom slot says the same")
    for (const m of page.matchAll(/strings\.tn?\("([a-z0-9_.-]*[a-z0-9_-])"/g)) assert.ok(m[1] in strings, "en.json has " + m[1])
  }
  assert.ok(M.stageInPage("cpu") && M.stageInPage("gpu") && !M.stageInPage("home"), "the bar above the page stands aside on CPU and GPU only")
  const gpu = read("pages/Gpu.qml")
  assert.match(gpu, /openPage\("test", \{ kind: "gpu" \}\)/, "the GPU test line opens the Test page on its GPU tab")
  for (const m of gpu.matchAll(/strings\.t\("([a-z0-9_.-]+)"\)/g)) assert.ok(m[1] in strings, "en.json has " + m[1])
  const head = read("components/PageHeader.qml")
  assert.match(head, /id: titleText\n\s+width: parent\.width/, "the title is at x 0 on every page (the back link is in the subtitle row)")
  const panel = read("Panel.qml")
  assert.match(panel, /if \(s\.page !== page\) dropToast\(\)/, "a page change drops the toast at once")
  assert.match(panel, /if \(!opened\) \{ dropToast\(\); return \}/, "closing the panel drops it too")
  assert.doesNotMatch(panel.slice(panel.indexOf("id: messageToast"), panel.indexOf("id: keyLegend")), /border\./, "no bordered box")
})
