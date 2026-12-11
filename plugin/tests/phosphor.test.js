require("./pragma.js")
// The Phosphor panel's model: tabs, the glance (headline and attention
// levels), the bar strip, and the findings folded in with the move
// (OC-6 staged edits stay on their profile, OC-8 the limit in force,
// failed sysfs writes on their rows).
const test = require("node:test")
const assert = require("node:assert/strict")
const M = require("../Model.js")
const B = require("../lib/blockfont.js")
const G = require("../lib/qathode/glyphs.js")

const t = (k) => k

function status(extra) {
  return Object.assign({
    event: "status", time: 1000, active: "eco", base: "eco", pending: null, alert: null,
    auto_switch: false, boot_apply: false,
    caps: { smu: true, pm_table: true, gpu: true, fans: true },
    cpu: { reading: { mhz_avg: 3000, temp: 60, package_w: 30 }, knobs: {} },
    gpu: { name: "Arc A580", reading: { act_mhz: 1800, temp: 50, power_w: 40 }, stock_power_w: 150 },
    smu: {
      limits: { tctl_limit: 95, tctl_value: 60, fast_limit: 88, slow_limit: 88, stapm_limit: 0 },
      stock: { tctl_limit: 95, fast_limit: 88, slow_limit: 88, stapm_limit: 0 },
      applied: {}, needs_reboot: []
    },
    health: { mce: 0, gpu_hangs: 0 },
    watchdog: { enabled: true },
    profiles: [
      { name: "stock", builtin: true, tune: {} },
      { name: "eco", builtin: true, tune: {} },
      { name: "fast", builtin: false, risky: true, tune: { smu: { fast_w: 120, slow_w: 110 } } },
      { name: "custom", builtin: false, tune: {} }
    ]
  }, extra || {})
}

// ---- tabs ------------------------------------------------------------------

test("tabs: profiles, CPU, GPU, memory, fans, test, rules; Memory is a tab now", () => {
  assert.deepEqual(M.RAIL.map(p => p.key), ["home", "cpu", "gpu", "memory", "fans", "test", "safety"])
  assert.equal(M.isSubPage("memory"), false)
  assert.equal(M.pageKey("rules"), "safety", "the tab's own name opens it")
  const strings = require("../i18n/en.json")
  assert.deepEqual(M.RAIL.map(p => strings["tab." + p.key]), ["PROFILES", "CPU", "GPU", "MEMORY", "FANS", "TEST", "RULES"])
})

test("tabs: the labels fit the 406 px column at the caption size", () => {
  const strings = require("../i18n/en.json")
  // Caps: 10 px JetBrains Mono (6 px advance) plus 0.12 em spacing; the
  // kit's PageTabs puts 12 px between tabs. Numbers off: "1 PROFILES"
  // and the rest come to ~482 px; the digits still jump.
  const chars = M.RAIL.map(p => strings["tab." + p.key].length).reduce((a, b) => a + b, 0)
  const width = chars * 7.2 + (M.RAIL.length - 1) * 12
  assert.ok(width <= 406, `${width} px`)
})

test("tabs: a tab opened from a page goes back to it, one opened by its tab does not", () => {
  assert.deepEqual(M.navigate({ page: "home", from: "" }, "test", "open"), { page: "test", from: "home" })
  assert.deepEqual(M.navigate({ page: "home", from: "" }, "memory", "open"), { page: "memory", from: "home" })
  assert.equal(M.backTarget("memory", "home"), "home")
  assert.equal(M.backTarget("memory", ""), "")
  assert.equal(M.backTarget("memory", "memory"), "")
})

// ---- glance --------------------------------------------------------------

test("glance: faults, warnings and notes from Home's status items", () => {
  const st = status({
    active: "fast",
    health: { mce: 7, gpu_hangs: 0 },
    watchdog: { enabled: false },
    smu: Object.assign(status().smu, { applied: { stapm_w: 110 }, needs_reboot: ["stapm"] })
  })
  const g = M.glanceView(st, t, null, { state: "partial", mts: 6400, record: { mib: 4400, total_mib: 15600 } })
  const levels = {}
  g.alerts.forEach(a => { levels[a.key] = a.level })
  assert.equal(levels.errors, "fault")
  assert.equal(levels.held, "warn", "a limit only a reboot clears needs a look")
  assert.equal(levels.watchdog, "warn")
  assert.equal(levels.test, "note", "an untested profile needs nothing now")
  assert.equal(levels.memory, "note")
  assert.equal(g.alarm, true)
  assert.equal(g.alerts[0].level, "fault", "worst first")
  assert.match(g.alerts.find(a => a.key === "errors").text, /machine check.* · /)
})

test("glance: a failed test is a fault; calm says what is fine", () => {
  const ok = M.glanceView(status(), t, null, { state: "pass" })
  assert.deepEqual(ok.alerts, [])
  assert.equal(ok.alarm, false)
  assert.notEqual(ok.calm, "")
  assert.equal(ok.headline, "ECO")
  const failed = status({ active: "fast", profiles: status().profiles.map(p => p.name !== "fast" ? p
    : Object.assign({}, p, { cpu_test: { passed: false, errors: 3, seconds: 120, time: 900 } })) })
  const f = M.glanceView(failed, t, null, { state: "pass" })
  assert.equal(f.alerts.find(a => a.key === "test").level, "fault")
})

test("glance: notes never colour the bar", () => {
  assert.equal(M.glanceLevel([{ level: "note" }]), "")
  assert.equal(M.glanceLevel([{ level: "note" }, { level: "warn" }]), "warn")
  assert.equal(M.glanceLevel([{ level: "warn" }, { level: "fault" }]), "fault")
  assert.equal(M.glanceLevel([]), "")
})

test("headline: the profile in block letters, cut to fit", () => {
  assert.equal(M.headline("Balanced", 8), "BALANCED")
  assert.equal(M.headline("auto-co", 8), "AUTO-CO")
  assert.equal(M.headline("my-very-long-profile", 8), "MY-VERY.")
  assert.equal(M.headline("Perf", 0), "")
  assert.equal(M.headline("Perf ⚡", 8), "PERF", "what the font cannot draw is dropped")
  assert.equal(M.headline("", 8), "")
})

test("block font: the plugin's extra letters are three equal rows of █ ▀ ▄", () => {
  for (const [ch, rows] of Object.entries(B.EXTRA)) {
    assert.equal(rows.length, 3, ch)
    const w = Array.from(rows[0]).length
    rows.forEach(r => {
      assert.equal(Array.from(r).length, w, ch)
      assert.match(r, /^[█▀▄ ]+$/, ch)
    })
    assert.ok(!Object.prototype.hasOwnProperty.call(G.GLYPHS, ch) || G.GLYPHS[ch] === rows, ch + " is not the kit's")
  }
  B.install(G)
  for (const ch of "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-") assert.ok(G.has(ch), ch)
  assert.deepEqual(G.render("ECO-Z").missing, [])
})

// ---- bar -----------------------------------------------------------------

test("bar strip: CPU temperature against its limit, coloured by state", () => {
  const calm = M.barStrip(status(), true, "")
  assert.ok(Math.abs(calm.value - 60 / 95) < 0.01)
  assert.equal(calm.state, "")
  assert.equal(calm.working, false)
  assert.equal(calm.alarm, false)
  assert.deepEqual(M.barStrip(null, false, ""), { value: 0, state: "fault", working: false, alarm: true })
  assert.equal(M.barStrip(status({ alert: "Watchdog: too hot" }), true, "").state, "fault")
  assert.equal(M.barStrip(status({ alert: "Watchdog: too hot" }), true, "").alarm, true)
  assert.equal(M.barStrip(status({ pending: { profile: "fast", remaining: 9 } }), true, "").state, "warn")
  assert.equal(M.barStrip(status(), true, "warn").state, "warn")
  assert.equal(M.barStrip(status(), true, "note").state, "", "notes never colour the bar")
  assert.equal(M.barStrip(status({ stress: { kind: "cpu" } }), true, "").working, true)
  assert.equal(M.barStrip(status({ optimize: { state: "running" } }), true, "").working, true)
  const hot = status({ cpu: { reading: { temp: 92 } } })
  assert.equal(M.barStrip(hot, true, "").state, "warn", "hot is a warning")
})

test("bar label: the held mark sits apart from the icon", () => {
  const st = status({ active: "eco", smu: Object.assign(status().smu, { applied: { stapm_w: 110 }, needs_reboot: ["stapm"] }) })
  assert.equal(M.barLabel(st, true, "Icon"), M.profileIcon("eco") + " ↻")
  assert.equal(M.barLabel(st, true, "Temps"), M.profileIcon("eco") + " C 60°C · G 50°C ↻")
  assert.equal(M.barLabel(status(), true, "Temps"), M.profileIcon("eco") + " C 60°C · G 50°C")
})

// ---- OC-6: staged edits stay on the profile they were made on --------------

test("OC-6: a rule or favourite switch leaves the stage aimed where the edits were made", () => {
  let s = M.stage(M.emptyStaged(), "fast", "smu.fast_w", 130)
  s = M.followFork(s, "fast", "full", status())
  assert.equal(s.profile, "fast")
  // Staging again while another profile runs adds to the same target.
  s = M.stage(s, "full", "smu.slow_w", 120)
  assert.equal(s.profile, "fast")
  assert.deepEqual(s.changes, { "smu.fast_w": 130, "smu.slow_w": 120 })
  assert.deepEqual(M.applyRequest(s, "full"), { profile: "fast", changes: s.changes, apply: true })
})

test("OC-6: a built-in forked by a live edit carries the stage to the fork", () => {
  let s = M.stage(M.emptyStaged(), "eco", "smu.fast_w", 90)
  s = M.followFork(s, "eco", "custom", status())
  assert.equal(s.profile, "custom")
  assert.deepEqual(s.changes, { "smu.fast_w": 90 })
  // A built-in switched to another built-in is no fork.
  const b = M.followFork(M.stage(M.emptyStaged(), "eco", "smu.fast_w", 90), "eco", "stock", status())
  assert.equal(b.profile, "eco")
  // Offline keeps the target; an empty stage takes whatever runs.
  assert.equal(M.followFork(s, "custom", "", status()).profile, "custom")
  assert.equal(M.followFork(M.emptyStaged(), "eco", "fast", status()).profile, "")
  assert.equal(M.stage(M.emptyStaged(), "fast", "smu.tctl_c", 90).profile, "fast")
  assert.equal(M.applyRequest(M.emptyStaged(), "fast").profile, "fast", "nothing staged: the active one")
})

test("OC-6: the stage bar names a target that is not running", () => {
  const st = status({ active: "full", profiles: status().profiles.concat([{ name: "full", tune: {} }]) })
  const s = M.stage(M.emptyStaged(), "fast", "smu.fast_w", 130)
  assert.equal(M.stageTarget(st, s), "fast")
  assert.equal(M.stageTarget(status({ active: "fast" }), s), "")
})

// ---- OC-8: the limit the table holds beside the one asked for -------------

test("OC-8: a set limit the table disagrees with says what the table reads", () => {
  const st = status({ active: "fast" })
  const v = M.limitView(st, "fast", "smu.fast_w", { smu: { fast_w: 120 } }, {})
  assert.equal(v.value, 120, "the request stays the figure")
  assert.equal(v.inForce, 88)
  const ro = M.rowReadout(v, "W", { stock: "stock", spec: "spec", was: "(%1 %2)", table: "table reads %1" })
  assert.equal(ro.figure, "120")
  assert.equal(ro.tail, "table reads 88")
  assert.equal(ro.kind, "table")
  assert.equal(ro.changed, true)
  const agree = M.limitView(status({ smu: Object.assign(status().smu, { limits: { fast_limit: 120 } }) }), "fast", "smu.fast_w", { smu: { fast_w: 120 } }, {})
  assert.equal(agree.inForce, null)
  const staged = M.limitView(st, "fast", "smu.fast_w", { smu: { fast_w: 120 } }, { "smu.fast_w": 130 })
  assert.equal(staged.inForce, null, "a staged value is not compared yet")
})

// ---- failed writes on their rows ----------------------------------------

test("failed sysfs writes land on their controls", () => {
  const r = M.rowErrors({ errors: [
    "boost: Permission denied", "control: busy", "status: invalid", "cpuidle state: busy (×12)",
    "policy: invalid", "power1_max: out of range", "power1_max_interval: invalid",
    "min_freq: invalid", "max_freq: invalid", "power_profile: busy"
  ] })
  assert.equal(r["cpu.boost"], "Permission denied")
  assert.equal(r["cpu.smt"], "busy")
  assert.equal(r["cpu.pstate_mode"], "invalid")
  assert.equal(r["cpu.idle_max"], "busy (×12)")
  assert.equal(r["platform.aspm"], "invalid")
  assert.equal(r["gpu.power_w"], "out of range")
  assert.equal(r["gpu.power_window_ms"], "invalid")
  assert.equal(r["gpu.min_mhz"], "invalid")
  assert.equal(r["gpu.max_mhz"], "invalid")
  assert.equal(r["gpu.power_profile"], "busy")
})

// ---- the glance's side caption and the dyno trace ---------------------------

test("glance temps: CPU and GPU, short", () => {
  assert.equal(M.glanceTemps(status()), "C 60° · G 50°")
  assert.equal(M.glanceTemps(status({ gpu: null })), "C 60°")
  assert.equal(M.glanceTemps(null), "")
})

test("dyno trace: package power as eighth blocks, scaled to the window's peak", () => {
  const st = status({ cpu: { reading: { package_w: 40 } }, history: { t: [1, 2, 3, 4], series: { cpu_w: [10, 20, 40, null] } },
    smu: { applied: {}, limits: { slow_limit: 1000, fast_limit: 1000, stapm_limit: 0 } } })
  const d = M.dynoTrace(st, 8)
  assert.equal(Array.from(d.trace).length, 2, "the history before the newest, nulls dropped")
  assert.equal(d.head, "█", "the newest sample is the head, at the peak")
  assert.equal(Array.from(d.trace)[0], "▂")
  assert.equal(d.watts, "40 W")
  assert.equal(d.peak, 40)
  // Wider than the history: just the samples there are.
  assert.equal(Array.from(d.trace).length + Array.from(d.head).length, 3)
  // Narrower: only the newest samples.
  const n = M.dynoTrace(st, 2)
  assert.equal(Array.from(n.trace).length + Array.from(n.head).length, 2)
  assert.deepEqual(M.dynoTrace(null, 8), { trace: "", head: "", watts: "", peak: 0, limit: null })
})

test("dyno trace: scaled to the package power limit in force", () => {
  const hist = { t: [1, 2, 3], series: { cpu_w: [25, 50, 25] } }
  // The panel's own STAPM/PPT (smu.applied) is the ceiling: the lowest set.
  const set = status({ cpu: { reading: { package_w: 25 } }, history: hist,
    smu: { applied: { stapm_w: 100, slow_w: 120, fast_w: null }, limits: { slow_limit: 1000, fast_limit: 1000, stapm_limit: 0 } } })
  const d = M.dynoTrace(set, 8)
  assert.equal(d.peak, 100)
  assert.equal(d.limit, 100)
  assert.equal(d.head, "▂", "25 of 100 W is two eighths")
  assert.equal(Array.from(d.trace)[1], "▄")
  // Nothing set: the firmware's own limit when it reports a real one.
  const fw = status({ cpu: { reading: { package_w: 25 } }, history: hist,
    smu: { applied: {}, limits: { slow_limit: 80, fast_limit: 1000, stapm_limit: 0 } } })
  assert.equal(M.dynoTrace(fw, 8).limit, 80)
  // A firmware "1000 W" (no limit): the window's own peak, no limit.
  const none = status({ cpu: { reading: { package_w: 25 } }, history: hist,
    smu: { applied: {}, limits: { slow_limit: 1000, fast_limit: 1000, stapm_limit: 0 } } })
  assert.equal(M.dynoTrace(none, 8).limit, null)
  assert.equal(M.dynoTrace(none, 8).peak, 50)
  // A spike over the limit reads full and lifts the scale.
  const over = status({ cpu: { reading: { package_w: 130 } }, history: { t: [1, 2], series: { cpu_w: [25, 130] } },
    smu: { applied: { stapm_w: 100 }, limits: {} } })
  assert.equal(M.dynoTrace(over, 8).head, "█")
  assert.equal(M.dynoTrace(over, 8).peak, 130)
})
