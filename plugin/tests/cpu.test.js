const test = require("node:test")
const assert = require("node:assert/strict")
const C = require("../lib/cpu.js")
const M = require("../Model.js")

// The live status the A+B mockups were drawn from: an 8500G (2 Zen 4 + 4
// Zen 4c), no PM table, profile "co-test" (custom, CO −5, kept, both tests
// passed 7 h before status.time).
const now = 1793966138
const status = {
  time: now, active: "co-test",
  caps: { smu: true, gpu: true, pm_table: false },
  cpu: {
    model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics",
    reading: { temp: 52.4, package_w: 19.2, mhz_avg: 3984 },
    knobs: {
      pstate_mode: "active", pstate_modes: ["active", "passive", "guided"],
      governor: "performance", governors: ["performance", "powersave"],
      epp: "performance", epps: ["performance"], boost: true, smt: "on", smt_active: true, has_dense: true,
      hw_max_mhz: 5273, hw_min_mhz: 404, max_mhz: 5273, max_mhz_dense: 5273, min_mhz: 2394, nonlinear_mhz: 2394
    },
    cores: [0, 1, 2, 3, 4, 5].map((i) => ({ core: i, cpu: i * 2, tier: i === 0 || i === 4 ? "fast" : "dense" }))
  },
  smu: { applied: {}, limits: null, stock: null, needs_reboot: [] },
  profiles: [
    { name: "stock", builtin: true, risky: false, confirmed: false },
    { name: "balanced", builtin: true, risky: false, confirmed: false },
    { name: "max", builtin: true, risky: true, confirmed: false },
    { name: "co-test", builtin: false, risky: true, confirmed: true,
      cpu_test: { passed: true, seconds: 120.3, errors: 0, time: now - 7 * 3600 - 60 },
      gpu_test: { passed: true, seconds: 60, errors: 0, time: now - 7 * 3600 },
      tune: { smu: { co_all: -5, co_cores: {} }, cpu: {} } },
    { name: "untested", builtin: false, risky: false, confirmed: false },
    { name: "bad", builtin: false, risky: true, confirmed: true,
      cpu_test: { passed: false, seconds: 42, errors: 3, time: now - 120 } },
    { name: "fresh", builtin: false, risky: true, confirmed: false }
  ]
}

const words = {
  fork: "%1 stays as it is", keptTested: "kept and tested %1", tested: "tested %1", failed: "test failed %1",
  kept: "kept, not tested", unkept: "not kept yet", untested: "not tested"
}

test("identity: the part and its cores in words", () => {
  assert.equal(C.identity(status), "Ryzen 5 8500G, 2 Zen 4 and 4 Zen 4c cores")
  const plainPart = { cpu: { model: "AMD Ryzen 7 7700 8-Core Processor", knobs: {}, cores: [1, 2, 3, 4, 5, 6, 7, 8].map((c) => ({ core: c })) } }
  assert.equal(C.identity(plainPart), "Ryzen 7 7700, 8 cores")
  assert.equal(C.identity({ cpu: { model: "AMD Ryzen 5 8500G" } }), "Ryzen 5 8500G")
  assert.equal(C.identity({ cpu: { model: "<b>x</b>" } }), "‹b›x‹/b›")
  assert.equal(C.identity(null), "")
})

test("figure: temperature then package power, figures mono", () => {
  assert.deepEqual(C.figure(status), [["52", "n"], ["°C", "w"], ["  19", "n"], ["W", "w"]])
  assert.deepEqual(C.figure({ cpu: { reading: { package_w: 7.6 } } }), [["8", "n"], ["W", "w"]])
  assert.deepEqual(C.figure({ cpu: { reading: { temp: 40 } } }), [["40", "n"], ["°C", "w"]])
  assert.deepEqual(C.figure(null), [])
})

test("editStrip: the target profile and its verdict", () => {
  assert.deepEqual(C.editStrip(status, "co-test", words),
    { target: "co-test", fork: false, verdict: "kept and tested 7 h ago", state: "pass" })
  // A built-in forks into custom (Model.editNote's rule).
  assert.equal(M.editNote({ ...status, active: "balanced" }), "edits save to custom")
  assert.deepEqual(C.editStrip(status, "balanced", words),
    { target: "custom", fork: true, verdict: "Balanced stays as it is", state: "" })
  assert.deepEqual(C.editStrip(status, "untested", words), { target: "untested", fork: false, verdict: "not tested", state: "" })
  assert.deepEqual(C.editStrip(status, "bad", words), { target: "bad", fork: false, verdict: "test failed 2 min ago", state: "fail" })
  assert.deepEqual(C.editStrip(status, "fresh", words), { target: "fresh", fork: false, verdict: "not kept yet", state: "" })
  // Passed but not risky: no Keep window, so not "kept".
  const tested = { ...status, profiles: [{ name: "t", builtin: false, risky: false, cpu_test: { passed: true, time: now - 30 } }] }
  assert.equal(C.editStrip(tested, "t", words).verdict, "tested 30 s ago")
  const kept = { ...status, profiles: [{ name: "k", builtin: false, risky: true, confirmed: true }] }
  assert.equal(C.editStrip(kept, "k", words).verdict, "kept, not tested")
  assert.equal(C.editStrip(status, "nope", words), null)
  assert.equal(C.editStrip(null, "co-test", words), null)
})

test("stateSummary: mode, the policy word, boost; SMT and the C-state cap when off default", () => {
  const k = status.cpu.knobs
  assert.equal(C.stateSummary(k, M.cpuPolicyView(k), M.idleMax(k)), "Active, performance, boost on")
  const free = { ...k, governor: "powersave", epp: "balance_performance", epps: ["performance", "balance_performance", "power"] }
  assert.equal(C.stateSummary(free, M.cpuPolicyView(free), null), "Active, balance performance, boost on")
  const passive = { ...k, pstate_mode: "passive", governor: "schedutil", boost: false, smt: "off", smt_active: false }
  assert.equal(C.stateSummary(passive, M.cpuPolicyView(passive), "C1"), "Passive, schedutil, boost off, SMT off, ≤C1")
  assert.equal(C.stateSummary({ epp: "power" }, M.cpuPolicyView({ epp: "power" }), null), "Power")
  assert.equal(C.stateSummary(null, null, null), "")
})

test("stateChanged: the profile sets a Power state knob", () => {
  assert.equal(C.stateChanged({ cpu: { epp: null, boost: null } }), false)
  assert.equal(C.stateChanged({ cpu: { boost: false } }), true)
  assert.equal(C.stateChanged({ cpu: { governor: "performance" } }), true)
  assert.equal(C.stateChanged(null), false)
})

test("clocksSummary: max and min, a set clock in accent", () => {
  const tune = status.profiles[3].tune
  const v = (w, t) => M.cpuClockView(status, w, t || tune, null, null, null)
  assert.deepEqual(C.clocksSummary(v("max"), v("min")), [["max", "w"], ["5273", "n"], ["min", "w"], ["2394", "n"], ["MHz", "w"]])
  const capped = { cpu: { max_mhz: 4500 } }
  assert.deepEqual(C.clocksSummary(v("max", capped), v("min", capped)), [["max", "w"], ["4500", "a"], ["min", "w"], ["2394", "n"], ["MHz", "w"]])
  assert.equal(C.clocksChanged([v("max"), v("min")]), false)
  assert.equal(C.clocksChanged([v("max", capped), v("min", capped)]), true)
  assert.deepEqual(C.clocksSummary(null, null), [])
})

const stems = { fast: "smu.fast_w", slow: "smu.slow_w", stapm: "smu.stapm_w", tctl: "smu.tctl_c", tdc: "smu.tdc_a", edc: "smu.edc_a" }
function views(st, tune, staged) {
  const out = {}
  for (const s of Object.keys(stems)) out[s] = M.limitView(st, s, stems[s], tune, staged)
  return out
}
const lw = { stock: "stock", unavailable: "unavailable", held: "held until reboot" }

test("limitsSummary: stock with the PPT figure, or the set limits in accent", () => {
  const atStock = views(status, status.profiles[3].tune, null)
  assert.deepEqual(C.limitsSummary(atStock, "", lw), [["stock,", "w"], ["PPT", "h"], ["88", "n"], ["W", "w"]])
  assert.equal(C.limitsChanged(atStock), false)
  // Max: PPT 120/110, STAPM 110, Tctl 95: PPT (fast, for the pair) and
  // Temp shown, a count of the rest.
  const max = { smu: { fast_w: 120, slow_w: 110, stapm_w: 110, tctl_c: 95 } }
  const set = views(status, max, null)
  assert.deepEqual(C.limitsSummary(set, "", lw),
    [["PPT", "w"], ["120", "a"], ["W,", "w"], ["Temp", "w"], ["95", "a"], ["°C", "w"], ["+1", "h"]])
  assert.equal(C.limitsChanged(set), true)
  // Slow alone names itself.
  const slow = views(status, { smu: { slow_w: 70 } }, null)
  assert.deepEqual(C.limitsSummary(slow, "", lw), [["PPT slow", "w"], ["70", "a"], ["W", "w"]])
  // A staged value counts as a change.
  const staged = views(status, status.profiles[3].tune, { "smu.tdc_a": 60 })
  assert.deepEqual(C.limitsSummary(staged, "", lw), [["TDC", "w"], ["60", "a"], ["A", "w"]])
  // Held from another profile: urgent.
  const heldSt = { ...status, smu: { ...status.smu, applied: { fast_w: 120 }, needs_reboot: ["fast"] } }
  assert.deepEqual(C.limitsSummary(views(heldSt, null, null), "", lw), [["held until reboot", "u"]])
  assert.deepEqual(C.limitsSummary(atStock, "SMU unavailable", lw), [["unavailable", "h"]])
  // No figure at all: just "stock".
  assert.deepEqual(C.limitsSummary({}, "", lw), [["stock", "w"]])
})

test("coSummary: all cores with the offset in accent, per-core overrides counted", () => {
  const cw = { all: "all cores", perCore: "%1 per core", stock: "stock", unavailable: "unavailable" }
  const tiles = M.coreTiles(status, status.profiles[3].tune, null, null)
  assert.deepEqual(C.coSummary(-5, tiles, "", cw), [["all cores", "w"], ["−5", "a"]])
  assert.equal(C.coChanged(-5, tiles), true)
  assert.deepEqual(C.coSummary(0, [], "", cw), [["stock", "w"]])
  assert.equal(C.coChanged(0, []), false)
  const own = M.coreTiles(status, { smu: { co_all: -5, co_cores: { 0: -10, 4: -8 } } }, null, null)
  assert.deepEqual(C.coSummary(-5, own, "", cw), [["all cores", "w"], ["−5,", "a"], ["2", "a"], ["per core", "w"]])
  assert.deepEqual(C.coSummary(0, own, "", cw), [["all cores", "w"], ["0,", "n"], ["2", "a"], ["per core", "w"]])
  assert.deepEqual(C.coSummary(-5, tiles, "SMU unavailable", cw), [["unavailable", "h"]])
})

test("historySummary: Vcore, else the newest samples", () => {
  assert.deepEqual(C.historySummary("Vcore 1.16 V", "3386 MHz avg · 57 °C"), [["Vcore", "w"], ["1.16", "n"], ["V", "w"]])
  assert.deepEqual(C.historySummary("", "3386 MHz avg · 57 °C"),
    [["3386", "n"], ["MHz avg ·", "w"], ["57", "n"], ["°C", "w"]])
  assert.deepEqual(C.historySummary("", ""), [])
})

test("testLine: the last CPU run and what the per-core test checks", () => {
  const tw = {
    last: "%1’s last CPU run was %2 on all cores.", lastFail: "%1’s last CPU run failed after %2 on all cores.",
    none: "%1 has no CPU run yet.", at: "The per-core test checks each core at %1.", each: "The per-core test checks each core in turn."
  }
  assert.equal(C.testLine(status.profiles[3], -5, tw),
    "co-test’s last CPU run was 2 min on all cores. The per-core test checks each core at −5.")
  assert.equal(C.testLine(status.profiles[5], 0, tw),
    "bad’s last CPU run failed after 42 s on all cores. The per-core test checks each core in turn.")
  assert.equal(C.testLine(status.profiles[1], 0, tw), "Balanced has no CPU run yet. The per-core test checks each core in turn.")
  assert.equal(C.testLine(null, 0, tw), "The per-core test checks each core in turn.")
})
