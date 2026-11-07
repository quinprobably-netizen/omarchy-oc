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
  assert.equal(C.identity(status), "Ryzen 5 8500G · 2 Zen 4 + 4 Zen 4c")
  const plainPart = { cpu: { model: "AMD Ryzen 7 7700 8-Core Processor", knobs: {}, cores: [1, 2, 3, 4, 5, 6, 7, 8].map((c) => ({ core: c })) } }
  assert.equal(C.identity(plainPart), "Ryzen 7 7700 · 8 cores")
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

test("editStrip: the active profile, where an edit goes, and its verdict; built-ins by label, the owner's names as typed", () => {
  assert.deepEqual(C.editStrip(status, "co-test", words),
    { active: "co-test", target: "co-test", fork: false, verdict: "kept and tested 7 h ago", state: "pass" })
  // A built-in forks into custom (Model.editNote's rule): "Editing
  // Balanced saves as Custom"; nothing on the right then.
  assert.equal(M.editNote({ ...status, active: "balanced" }), "edits save to custom")
  assert.deepEqual(C.editStrip(status, "balanced", words),
    { active: "Balanced", target: "Custom", fork: true, verdict: "", state: "" })
  assert.deepEqual(C.editStrip({ ...status, profiles: [{ name: "performance", builtin: true }] }, "performance", words, M.profileLabel),
    { active: "Perf", target: "Custom", fork: true, verdict: "", state: "" })
  // Profiles by their display label, never the id.
  const perf = { ...status, profiles: [{ name: "performance", builtin: false, risky: false }] }
  assert.equal(C.editStrip(perf, "performance", words, M.profileLabel).target, "Perf")
  assert.equal(C.editStrip(status, "co-test", words, M.profileLabel).target, "co-test")
  assert.equal(C.editStrip({ ...status, profiles: [{ name: "<b>" }] }, "<b>", words, M.profileLabel).target, "‹b›")
  assert.deepEqual(C.editStrip(status, "untested", words), { active: "untested", target: "untested", fork: false, verdict: "", state: "" }, "a safe profile carries no test words")
  assert.deepEqual(C.editStrip(status, "bad", words), { active: "bad", target: "bad", fork: false, verdict: "test failed 2 min ago", state: "fail" })
  assert.deepEqual(C.editStrip(status, "fresh", words), { active: "fresh", target: "fresh", fork: false, verdict: "not kept yet", state: "" })
  // Passed but not risky: a safe profile carries no test words.
  const tested = { ...status, profiles: [{ name: "t", builtin: false, risky: false, cpu_test: { passed: true, time: now - 30 } }] }
  assert.equal(C.editStrip(tested, "t", words).verdict, "")
  const kept = { ...status, profiles: [{ name: "k", builtin: false, risky: true, confirmed: true }] }
  assert.equal(C.editStrip(kept, "k", words).verdict, "kept, not tested")
  assert.equal(C.editStrip(status, "nope", words), null)
  assert.equal(C.editStrip(null, "co-test", words), null)
  // The strip says the state plainly: "Perf is active · editing saves a
  // copy as Custom", "co-test is active · edits save to it".
  const strings = require("../i18n/en.json")
  const say = (key, a, t) => C.stripParts(strings[key], a, t).map((p) => p.text).join("")
  assert.equal(say("cpu.strip.fork", "Perf", "Custom"), "Perf is active · editing saves a copy as Custom")
  assert.equal(say("cpu.strip.own", "co-test", "co-test"), "co-test is active · edits save to it")
  assert.deepEqual(C.stripParts("%1 is active · editing saves a copy as %2", "Perf", "Custom"),
    [{ text: "Perf", name: true }, { text: " is active · editing saves a copy as ", name: false }, { text: "Custom", name: true }])
  assert.deepEqual(C.stripParts("%1 x", "", "T"), [{ text: " x", name: false }], "an empty name is dropped")
})

test("what a change does: one hint grammar for live and staged sections; where an edit is saved", () => {
  const strings = require("../i18n/en.json")
  const w = { live: strings["cpu.hint.live"], liveBare: strings["cpu.hint.live_bare"],
    staged: strings["cpu.hint.staged"], stagedBare: strings["cpu.hint.staged_bare"] }
  assert.equal(C.editHint(false, "Custom", null, w), "applies now · saves to Custom")
  assert.equal(C.editHint(false, "", null, w), "applies now")
  assert.equal(C.editHint(true, "", 20, w), "needs Apply · reverts in 20 s unless kept")
  assert.equal(C.editHint(true, "", null, w), "needs Apply")
  assert.equal(C.editHint(true, "x"), "needs Apply", "the defaults say the same")
  assert.equal(C.editTarget({ ...status, active: "balanced" }, "balanced", M.profileLabel), "Custom", "a built-in forks")
  assert.equal(C.editTarget(status, "co-test", M.profileLabel), "co-test", "the owner's own as typed")
  assert.equal(C.editTarget(status, "nope", M.profileLabel), "")
  // Every CPU/GPU section that edits says it; no "changes need Apply" left.
  const fs = require("fs"), path = require("path")
  for (const f of ["Cpu.qml", "Gpu.qml"]) {
    const src = fs.readFileSync(path.join(__dirname, "../pages", f), "utf8")
    assert.match(src, /liveHint/, f)
    assert.match(src, /stagedHint/, f)
  }
  assert.equal(Object.values(strings).filter((s) => s === "changes need Apply").length, 0)
})

test("editStrip: a Curve Optimizer profile is not tested until a per-core run passed", () => {
  const w = { ...words, perCoreUntested: "per-core untested" }
  const u = M.perCoreUntested
  // co-test: CO −5, an all-core 2 min pass and a GPU pass, kept: Home's
  // words, no all-core figure (the note is one line).
  assert.deepEqual(C.editStrip(status, "co-test", w, M.profileLabel, u),
    { active: "co-test", target: "co-test", fork: false, verdict: "per-core untested", state: "" })
  const co = status.profiles.find((p) => p.name === "co-test")
  const with_ = (p) => ({ ...status, profiles: [{ ...co, ...p }] })
  // Only the GPU test: no all-core figure to name.
  assert.equal(C.editStrip(with_({ cpu_test: null }), "co-test", w, M.profileLabel, u).verdict, "per-core untested")
  // A per-core pass (newest CPU run, or kept apart when an all-core run followed).
  const pc = { kind: "cpu-per-core", passed: true, seconds: 1800, errors: 0, time: now - 3600 }
  assert.deepEqual(C.editStrip(with_({ cpu_test: pc }), "co-test", w, M.profileLabel, u),
    { active: "co-test", target: "co-test", fork: false, verdict: "kept and tested 1 h ago", state: "pass" })
  assert.equal(C.editStrip(with_({ cpu_per_core_test: pc }), "co-test", w, M.profileLabel, u).verdict, "kept and tested 1 h ago")
  // A per-core run that failed, under a later all-core pass: failed.
  const pcFail = { ...pc, passed: false, errors: 2 }
  assert.equal(C.editStrip(with_({ cpu_per_core_test: pcFail }), "co-test", w, M.profileLabel, u).state, "fail")
  // A profile without CO keeps the plain words; so does a caller without the rule.
  assert.equal(C.editStrip(with_({ tune: { smu: {} } }), "co-test", w, M.profileLabel, u).verdict, "kept and tested 7 h ago")
  assert.equal(C.editStrip(status, "co-test", w).verdict, "kept and tested 7 h ago")
})

// The 8500G's knobs before the daemon's first write (status cpu.stock).
const cpuStock = { pstate_mode: "active", boost: true, governor: "performance", epp: "performance", smt: "on", min_mhz: 2394, max_mhz: 5273 }
const words2 = (parts) => parts.map((p) => p[0]).join(" ")

test("stateSummary: the policy word, boost (the pstate mode only off stock); SMT and the C-state cap when off default; off stock in accent", () => {
  const k = status.cpu.knobs
  const sum = (kn, idle, stock, tune) => C.stateSummary(kn, M.cpuPolicyView(kn), idle, stock, tune)
  assert.deepEqual(sum(k, M.idleMax(k), cpuStock, null), [["performance", "w"], ["·", "w"], ["boost on", "w"]], "no 'Active': the mode at stock is not a state the owner picks")
  const free = { ...k, governor: "powersave", epp: "balance_performance", epps: ["performance", "balance_performance", "power"] }
  assert.deepEqual(sum(free, null, cpuStock, null), [["balance performance", "a"], ["·", "w"], ["boost on", "w"]], "the dot never takes the accent")
  const passive = { ...k, pstate_mode: "passive", governor: "schedutil", boost: false, smt: "off", smt_active: false }
  assert.deepEqual(sum(passive, "C1", cpuStock, null),
    [["passive", "a"], ["·", "w"], ["schedutil", "a"], ["·", "w"], ["boost off", "a"], ["·", "w"], ["SMT off", "a"], ["·", "w"], ["≤C1", "a"]])
  assert.equal(words2(sum(passive, "C1", null, null)), "schedutil · boost off · SMT off · ≤C1", "no stock known: the mode is not named")
  assert.deepEqual(sum({ epp: "power" }, null, null, null), [["power", "w"]])
  assert.deepEqual(sum(null, null, null, null), [])
  // One changed item says what it was while the line has room; else the
  // tooltip's stock line does.
  const one = (budget) => words2(C.stateSummary(free, M.cpuPolicyView(free), null, cpuStock, null, { budget }))
  assert.equal(one(60), "balance performance (stock performance) · boost on")
  assert.equal(one(undefined), "balance performance · boost on", "past the default room")
  // SMT turned on where the machine booted with it off: said, in accent.
  assert.deepEqual(sum(k, null, { ...cpuStock, smt: "off" }, null).pop(), ["SMT on", "a"])
})

test("stateChanged: a Power state knob off stock; without stock, one the profile sets", () => {
  const k = status.cpu.knobs
  const ch = (kn, stock, tune, idle) => C.stateChanged(kn, M.cpuPolicyView(kn), idle || null, stock, tune)
  // Perf sets governor performance and boost on: the machine's stock, so
  // nothing is marked.
  const perfTune = { cpu: { governor: "performance", boost: true, epp: null } }
  assert.equal(ch(k, cpuStock, perfTune), false)
  assert.equal(ch({ ...k, boost: false }, cpuStock, perfTune), true)
  assert.equal(ch(k, cpuStock, null, "C2"), true, "a C-state cap is never stock")
  // An older daemon (no cpu.stock): what the profile sets counts.
  assert.equal(ch(k, null, { cpu: { epp: null, boost: null } }), false)
  assert.equal(ch(k, null, { cpu: { boost: false } }), true)
  assert.equal(ch(k, null, perfTune), true)
  assert.equal(ch(null, cpuStock, perfTune), false)
  assert.equal(C.stateStockText(cpuStock), "performance · boost on")
  assert.equal(C.stateStockText(cpuStock, { pstate_mode: "passive" }), "active · performance · boost on", "the mode when the summary names it")
  assert.equal(C.stateStockText(cpuStock, { pstate_mode: "active" }), "performance · boost on")
  assert.equal(C.stateStockText({ pstate_mode: "active", governor: "powersave", epp: "balance_performance", boost: true, smt: "off" }),
    "balance performance · boost on · SMT off")
  assert.equal(C.stateStockText(null), "")
})

test("clocksSummary: the configured limits, min's figure and max stock at the driver's maximum", () => {
  const tune = status.profiles[3].tune
  const w = { min: "min", max: "max", maxDense: "max Zen 4c", stock: "stock" }
  const views = (t, staged) => ({
    min: M.cpuClockView(status, "min", t || tune, null, null, staged || null),
    max: M.cpuClockView(status, "max", t || tune, null, null, staged || null),
    max_dense: M.cpuClockView(status, "max_dense", t || tune, null, null, staged || null)
  })
  assert.deepEqual(C.clocksSummary(views(), w), [["min", "w"], ["2394", "n"], ["MHz", "w"], ["·", "w"], ["max stock", "w"]])
  assert.equal(words2(C.clocksSummary(views(), w)), "min 2394 MHz · max stock")
  assert.equal(C.clocksChanged(views()), false)
  // A cap prints its figure, in accent, and what it was right after it.
  const capped = { cpu: { max_mhz: 4500 } }
  assert.deepEqual(C.clocksSummary(views(capped), w),
    [["min", "w"], ["2394", "n"], ["MHz", "w"], ["·", "w"], ["max", "w"], ["4500", "a"], ["MHz", "w"], ["(stock 5273)", "h"]])
  assert.equal(words2(C.clocksSummary(views(capped), w)), "min 2394 MHz · max 4500 MHz (stock 5273)")
  // Past the summary's room the stock is the tooltip's alone.
  assert.equal(words2(C.clocksSummary(views(capped), { ...w, budget: 30 })), "min 2394 MHz · max 4500 MHz")
  // Two values off stock: the tooltip says both.
  assert.equal(words2(C.clocksSummary(views({ cpu: { max_mhz: 4500, min_mhz: 3000 } }), w)), "min 3000 MHz · max 4500 MHz")
  assert.equal(C.clocksChanged(views(capped)), true)
  // A raised floor, staged: accent.
  assert.deepEqual(C.clocksSummary(views(null, { "cpu.min_mhz": 3000 }), w).slice(0, 2), [["min", "w"], ["3000", "a"]])
  // A profile that sets the max to the driver's maximum changes nothing.
  assert.equal(C.clocksChanged(views({ cpu: { max_mhz: 5273 } })), false)
  // The Zen 4c ceiling only while off its own stock.
  const dense = { cpu: { max_mhz_dense: 3000 } }
  const spec = { ...status, cpu: { ...status.cpu, model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics" } }
  const dv = { min: M.cpuClockView(spec, "min", dense), max: M.cpuClockView(spec, "max", dense), max_dense: M.cpuClockView(spec, "max_dense", dense) }
  assert.equal(words2(C.clocksSummary(dv, w)), "min 2394 MHz · max stock · max Zen 4c 3000 MHz", "no Zen 4c stock to say")
  assert.equal(C.clocksChanged(dv), true)
  assert.equal(C.clocksStockText(views(capped), w), "min 2394 MHz · max 5273 MHz")
  assert.deepEqual(C.clocksSummary(null, w), [])
  assert.deepEqual(C.clocksSummary({ max: views().max }, w), [["max stock", "w"]])
})

const stems = { fast: "smu.fast_w", slow: "smu.slow_w", stapm: "smu.stapm_w", tctl: "smu.tctl_c", tdc: "smu.tdc_a", edc: "smu.edc_a" }
function views(st, tune, staged) {
  const out = {}
  for (const s of Object.keys(stems)) out[s] = M.limitView(st, s, stems[s], tune, staged)
  return out
}
const lw = { stock: "stock", unavailable: "unavailable", held: "held until reboot", more: "+%1 more" }

test("limitsSummary: the package power now against the PPT limit, values off stock in accent", () => {
  const atStock = views(status, status.profiles[3].tune, null)
  // No limit read back (no PM table): the figure is AMD's spec value and
  // says so, "88 W (AMD spec)"; the spec is the stock figure, so no "stock".
  assert.deepEqual(C.limitsSummary(atStock, "", lw, 15.4), [["15", "n"], ["/", "w"], ["88", "n"], ["W (AMD spec)", "w"]])
  // No live reading: the limit alone.
  assert.deepEqual(C.limitsSummary(atStock, "", lw, null), [["88", "n"], ["W (AMD spec)", "w"]])
  assert.equal(C.limitsChanged(atStock), false)
  assert.equal(C.limitsStockText(atStock), "")
  // Max: PPT 120/110, STAPM 110, Tctl 95: the PPT figure (fast, for the
  // pair) and a count of the other limits it sets.
  const max = { smu: { fast_w: 120, slow_w: 110, stapm_w: 110, tctl_c: 95 } }
  const set = views(status, max, null)
  // Tctl 95 °C is the part's own (spec) figure: no change; STAPM has no stock.
  assert.deepEqual(C.limitsSummary(set, "", lw, 15), [["15", "n"], ["/", "w"], ["120", "a"], ["W PPT", "w"], ["+1 more", "a"]])
  assert.equal(C.limitsChanged(set), true)
  assert.equal(C.limitsStockText(set), "PPT 88 W · PPT slow 88 W · STAPM —")
  // Slow alone counts as one more.
  const slow = views(status, { smu: { slow_w: 70 } }, null)
  assert.deepEqual(C.limitsSummary(slow, "", lw, 15), [["15", "n"], ["/", "w"], ["88", "n"], ["W (AMD spec)", "w"], ["+1 more", "a"]])
  // A staged value counts as a change.
  const staged = views(status, status.profiles[3].tune, { "smu.fast_w": 60 })
  assert.deepEqual(C.limitsSummary(staged, "", lw, 15), [["15", "n"], ["/", "w"], ["60", "a"], ["W PPT", "w"], ["(stock 88)", "h"]])
  // A limit set to its own stock figure is no change.
  const same = views(status, { smu: { fast_w: 88 } }, null)
  assert.equal(C.limitsChanged(same), false)
  assert.deepEqual(C.limitsSummary(same, "", lw, null), [["88", "n"], ["W PPT", "w"], ["·", "w"], ["stock", "w"]])
  // Held from another profile: urgent.
  const heldSt = { ...status, smu: { ...status.smu, applied: { fast_w: 120 }, needs_reboot: ["fast"] } }
  assert.deepEqual(C.limitsSummary(views(heldSt, null, null), "", lw, 15), [["held until reboot", "u"]])
  assert.equal(C.limitsChanged(views(heldSt, null, null)), true)
  assert.deepEqual(C.limitsSummary(atStock, "SMU unavailable", lw, 15), [["unavailable", "h"]])
  // No figure at all: just "stock".
  assert.deepEqual(C.limitsSummary({}, "", lw), [["stock", "w"]])
})

test("coSummary: all cores and the offset, per-core overrides counted; offsets in accent", () => {
  const cw = { all: "all cores", perCore: "%1 per core", stock: "stock", unavailable: "unavailable" }
  const tiles = M.coreTiles(status, status.profiles[3].tune, null, null)
  assert.deepEqual(C.coSummary(-5, tiles, "", cw), [["all cores", "w"], ["−5", "a"], ["(stock 0)", "h"]])
  assert.equal(C.coChanged(-5, tiles), true)
  assert.deepEqual(C.coSummary(0, [], "", cw), [["stock", "w"]])
  assert.equal(C.coChanged(0, []), false)
  const own = M.coreTiles(status, { smu: { co_all: -5, co_cores: { 0: -10, 4: -8 } } }, null, null)
  assert.deepEqual(C.coSummary(-5, own, "", cw), [["all cores", "w"], ["−5", "a"], ["·", "w"], ["2", "a"], ["per core", "w"]])
  assert.deepEqual(C.coSummary(0, own, "", cw), [["all cores", "w"], ["0", "n"], ["·", "w"], ["2", "a"], ["per core", "w"]])
  assert.deepEqual(C.coSummary(-5, tiles, "SMU unavailable", cw), [["unavailable", "h"]])
})

test("historySummary: Vcore, else the newest samples", () => {
  assert.deepEqual(C.historySummary("Vcore 1.16 V", "3386 MHz avg · 57 °C"), [["Vcore", "w"], ["1.16", "n"], ["V", "w"]])
  assert.deepEqual(C.historySummary("", "3386 MHz avg · 57 °C"),
    [["3386", "n"], ["MHz avg ·", "w"], ["57", "n"], ["°C", "w"]])
  assert.deepEqual(C.historySummary("", ""), [])
})

test("the Test page's doors: per-core test and the CO search, plain rows ending in a chevron", () => {
  const strings = require("../i18n/en.json")
  assert.equal(strings["cpu.test.title"], "Per-core test", "the Test page's tab words")
  assert.equal(strings["cpu.test.search"], "CO search")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Cpu.qml"), "utf8")
  assert.match(page, /openPage\("test", \{ kind: "percore" \}\)/)
  assert.match(page, /openPage\("test", \{ kind: "optimize" \}\)/)
  assert.doesNotMatch(page, /ActionButton/, "no buttons on the CPU page")
  // Section draws no changed bar: a changed value is accent.
  const sec = require("fs").readFileSync(require("path").join(__dirname, "../components/Section.qml"), "utf8")
  assert.doesNotMatch(sec, /changedBar/)
  assert.equal(strings["section.stock"], "stock: %1")
})
