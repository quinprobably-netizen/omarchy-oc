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
  keptTested: "kept and tested %1", tested: "tested %1", failed: "test failed %1",
  kept: "kept, not tested", unkept: "not kept yet", untested: "not tested"
}

test("identity: the part and its cores in words", () => {
  assert.equal(C.identity(status), "Ryzen 5 8500G, 2 Zen 4 + 4 Zen 4c")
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
  // A built-in forks into custom (Model.editNote's rule); nothing on the
  // right then (no "Balanced stays as it is").
  assert.equal(M.editNote({ ...status, active: "balanced" }), "edits save to custom")
  assert.deepEqual(C.editStrip(status, "balanced", words),
    { target: "custom", fork: true, verdict: "", state: "" })
  assert.deepEqual(C.editStrip(status, "balanced", words, M.profileLabel),
    { target: "custom", fork: true, verdict: "", state: "" })
  // The target by its display label, never the id.
  const perf = { ...status, profiles: [{ name: "performance", builtin: false, risky: false }] }
  assert.equal(C.editStrip(perf, "performance", words, M.profileLabel).target, "Perf")
  assert.equal(C.editStrip(status, "co-test", words, M.profileLabel).target, "co-test")
  assert.equal(C.editStrip({ ...status, profiles: [{ name: "<b>" }] }, "<b>", words, M.profileLabel).target, "‹b›")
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

test("editStrip: a Curve Optimizer profile is not tested until a per-core run passed", () => {
  const w = { ...words, allCore: "all-core %1", perCoreUntested: "per-core untested" }
  const u = M.perCoreUntested
  // co-test: CO −5, an all-core 2 min pass and a GPU pass, kept.
  assert.deepEqual(C.editStrip(status, "co-test", w, M.profileLabel, u),
    { target: "co-test", fork: false, verdict: "all-core 2 min · per-core untested", state: "" })
  const co = status.profiles.find((p) => p.name === "co-test")
  const with_ = (p) => ({ ...status, profiles: [{ ...co, ...p }] })
  // Only the GPU test: no all-core figure to name.
  assert.equal(C.editStrip(with_({ cpu_test: null }), "co-test", w, M.profileLabel, u).verdict, "per-core untested")
  // A per-core pass (newest CPU run, or kept apart when an all-core run followed).
  const pc = { kind: "cpu-per-core", passed: true, seconds: 1800, errors: 0, time: now - 3600 }
  assert.deepEqual(C.editStrip(with_({ cpu_test: pc }), "co-test", w, M.profileLabel, u),
    { target: "co-test", fork: false, verdict: "kept and tested 1 h ago", state: "pass" })
  assert.equal(C.editStrip(with_({ cpu_per_core_test: pc }), "co-test", w, M.profileLabel, u).verdict, "kept and tested 1 h ago")
  // A per-core run that failed, under a later all-core pass: failed.
  const pcFail = { ...pc, passed: false, errors: 2 }
  assert.equal(C.editStrip(with_({ cpu_per_core_test: pcFail }), "co-test", w, M.profileLabel, u).state, "fail")
  // A profile without CO keeps the plain words; so does a caller without the rule.
  assert.equal(C.editStrip(with_({ tune: { smu: {} } }), "co-test", w, M.profileLabel, u).verdict, "kept and tested 7 h ago")
  assert.equal(C.editStrip(status, "co-test", w).verdict, "kept and tested 7 h ago")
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

test("clocksSummary: the min–max range, figures plain even when set", () => {
  const tune = status.profiles[3].tune
  const v = (w, t) => M.cpuClockView(status, w, t || tune, null, null, null)
  assert.deepEqual(C.clocksSummary(v("max"), v("min")), [["2394–5273", "n"], ["MHz", "w"]])
  const capped = { cpu: { max_mhz: 4500 } }
  assert.deepEqual(C.clocksSummary(v("max", capped), v("min", capped)), [["2394–4500", "n"], ["MHz", "w"]])
  assert.deepEqual(C.clocksSummary(v("max"), null), [["5273", "n"], ["MHz", "w"]])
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
const lw = { stock: "stock", unavailable: "unavailable", held: "held until reboot", more: "+%1 more" }

test("limitsSummary: the package power now against the PPT limit, plain figures", () => {
  const atStock = views(status, status.profiles[3].tune, null)
  assert.deepEqual(C.limitsSummary(atStock, "", lw, 15.4), [["15", "n"], ["/", "w"], ["88", "n"], ["W PPT,", "w"], ["stock", "w"]])
  // No live reading: the limit alone.
  assert.deepEqual(C.limitsSummary(atStock, "", lw, null), [["88", "n"], ["W PPT,", "w"], ["stock", "w"]])
  assert.equal(C.limitsChanged(atStock), false)
  // Max: PPT 120/110, STAPM 110, Tctl 95: the PPT figure (fast, for the
  // pair) and a count of the other limits it sets.
  const max = { smu: { fast_w: 120, slow_w: 110, stapm_w: 110, tctl_c: 95 } }
  const set = views(status, max, null)
  assert.deepEqual(C.limitsSummary(set, "", lw, 15), [["15", "n"], ["/", "w"], ["120", "n"], ["W PPT", "w"], ["+2 more", "h"]])
  assert.equal(C.limitsChanged(set), true)
  // Slow alone counts as one more.
  const slow = views(status, { smu: { slow_w: 70 } }, null)
  assert.deepEqual(C.limitsSummary(slow, "", lw, 15), [["15", "n"], ["/", "w"], ["88", "n"], ["W PPT", "w"], ["+1 more", "h"]])
  // A staged value counts as a change.
  const staged = views(status, status.profiles[3].tune, { "smu.fast_w": 60 })
  assert.deepEqual(C.limitsSummary(staged, "", lw, 15), [["15", "n"], ["/", "w"], ["60", "n"], ["W PPT", "w"]])
  // Held from another profile: urgent.
  const heldSt = { ...status, smu: { ...status.smu, applied: { fast_w: 120 }, needs_reboot: ["fast"] } }
  assert.deepEqual(C.limitsSummary(views(heldSt, null, null), "", lw, 15), [["held until reboot", "u"]])
  assert.deepEqual(C.limitsSummary(atStock, "SMU unavailable", lw, 15), [["unavailable", "h"]])
  // No figure at all: just "stock".
  assert.deepEqual(C.limitsSummary({}, "", lw), [["stock", "w"]])
})

test("coSummary: all cores and the offset, per-core overrides counted, plain figures", () => {
  const cw = { all: "all cores", perCore: "%1 per core", stock: "stock", unavailable: "unavailable" }
  const tiles = M.coreTiles(status, status.profiles[3].tune, null, null)
  assert.deepEqual(C.coSummary(-5, tiles, "", cw), [["all cores", "w"], ["−5", "n"]])
  assert.equal(C.coChanged(-5, tiles), true)
  assert.deepEqual(C.coSummary(0, [], "", cw), [["stock", "w"]])
  assert.equal(C.coChanged(0, []), false)
  const own = M.coreTiles(status, { smu: { co_all: -5, co_cores: { 0: -10, 4: -8 } } }, null, null)
  assert.deepEqual(C.coSummary(-5, own, "", cw), [["all cores", "w"], ["−5,", "n"], ["2", "n"], ["per core", "w"]])
  assert.deepEqual(C.coSummary(0, own, "", cw), [["all cores", "w"], ["0,", "n"], ["2", "n"], ["per core", "w"]])
  // No summary part is ever accent: the Section's left bar marks a change.
  for (const p of [...C.coSummary(-5, own, "", cw), ...C.clocksSummary({ value: 4500, set: true }, { value: 2394 })])
    assert.notEqual(p[1], "a")
  assert.deepEqual(C.coSummary(-5, tiles, "SMU unavailable", cw), [["unavailable", "h"]])
})

test("historySummary: Vcore, else the newest samples", () => {
  assert.deepEqual(C.historySummary("Vcore 1.16 V", "3386 MHz avg · 57 °C"), [["Vcore", "w"], ["1.16", "n"], ["V", "w"]])
  assert.deepEqual(C.historySummary("", "3386 MHz avg · 57 °C"),
    [["3386", "n"], ["MHz avg ·", "w"], ["57", "n"], ["°C", "w"]])
  assert.deepEqual(C.historySummary("", ""), [])
})

test("testLine: one line on what the per-core test checks", () => {
  const strings = require("../i18n/en.json")
  const tw = { at: strings["cpu.test.at"], each: strings["cpu.test.each"] }
  assert.equal(C.testLine(-5, tw), "Checks each core in turn at −5")
  assert.equal(C.testLine(0, tw), "Checks each core in turn")
  assert.equal(C.testLine(null, tw), "Checks each core in turn")
  assert.equal(strings["cpu.test.start"], "Open test")
})
