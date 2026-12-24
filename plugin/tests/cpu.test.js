require("./pragma.js")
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

test("no header figure: the temperature and power are the chart's readouts", () => {
  assert.equal(C.figure, undefined)
  const src = require("fs").readFileSync(require("path").join(__dirname, "../pages/Cpu.qml"), "utf8")
  assert.doesNotMatch(src, /valueParts:/, "the CPU header has no corner figure")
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
})

test("a built-in's copy goes by the name the daemon will give it", () => {
  // src/daemon.rs fork_name: "custom" while it is missing or still empty,
  // else the first free "custom-N".
  const eco = { name: "eco", builtin: true, tune: { cpu: { boost: false } } }
  const on = (...mine) => ({ ...status, active: "eco", profiles: [eco, ...mine] })
  const empty = { cpu: { boost: null }, smu: { fast_w: null, co_cores: {} }, fans: { profile: null, curves: {} } }
  const full = { cpu: { boost: true } }
  const goes = (st) => C.editTarget(st, "eco", M.profileLabel)
  assert.equal(goes(on()), "Custom")
  assert.equal(goes(on({ name: "custom", tune: empty })), "Custom", "still empty")
  assert.equal(goes(on({ name: "custom", tune: full })), "custom-2")
  assert.equal(goes(on({ name: "custom", tune: full }, { name: "custom-2", tune: empty }, { name: "custom-4", tune: full })), "custom-3",
    "only an empty custom is taken over")
  assert.equal(C.editStrip(on({ name: "custom", tune: full }), "eco", words).target, "custom-2")
})

test("what a change does: only the exceptions are said (needs Apply); where an edit is saved", () => {
  const strings = require("../i18n/en.json")
  const w = { staged: strings["cpu.hint.staged"], stagedBare: strings["cpu.hint.staged_bare"] }
  assert.equal(strings["cpu.hint.live"], undefined, "a live section says nothing: no 'applies now · saves to Custom'")
  assert.equal(strings["cpu.hint.staged_held"], "needs Apply · holds until reboot")
  assert.equal(C.editHint(20, w), "needs Apply · reverts in 20 s unless kept")
  assert.equal(C.editHint(null, w), "needs Apply")
  assert.equal(C.editHint(null), "needs Apply", "the defaults say the same")
  assert.equal(C.editTarget({ ...status, active: "balanced" }, "balanced", M.profileLabel), "Custom", "a built-in forks")
  assert.equal(C.editTarget(status, "co-test", M.profileLabel), "co-test", "the owner's own as typed")
  assert.equal(C.editTarget(status, "nope", M.profileLabel), "")
  // Only a staged section says what it does; no "changes need Apply" left.
  const fs = require("fs"), path = require("path")
  for (const f of ["Cpu.qml", "Gpu.qml"]) {
    const src = fs.readFileSync(path.join(__dirname, "../pages", f), "utf8")
    assert.doesNotMatch(src, /liveHint|applies now/, f)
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
  // The time is the failed run's, not a later pass'.
  const later = { cpu_test: { passed: true, seconds: 120, errors: 0, time: now - 60 }, cpu_per_core_test: { ...pcFail, time: now - 3 * 86400 } }
  assert.equal(C.editStrip(with_(later), "co-test", w, M.profileLabel, u).verdict, "test failed 3 d ago")
  // A profile without CO keeps the plain words; so does a caller without the rule.
  assert.equal(C.editStrip(with_({ tune: { smu: {} } }), "co-test", w, M.profileLabel, u).verdict, "kept and tested 7 h ago")
  assert.equal(C.editStrip(status, "co-test", w).verdict, "kept and tested 7 h ago")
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

// The daemon names the copy: "custom", or the first free "custom-N" once
// that holds edits (forkName). The lines on the page name it; a help text
// reads the same whichever it is.
test("no help text names the copy an edit on a built-in makes", () => {
  const strings = require("../i18n/en.json")
  for (const k of ["cpu.strip.tip", "fans.tabs.tip", "fans.smooth.info"]) assert.doesNotMatch(strings[k], /Custom/, k)
})
