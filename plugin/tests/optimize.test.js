require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const O = require("../lib/optimize.js")

// Model.coreTiles-shaped tiles for the 8500G's six cores.
const coreTiles = [0, 1, 2, 3, 4, 5].map(c => ({ core: c, tier: c === 0 || c === 4 ? "fast" : "dense", co: 0, override: false, staged: false, mhz: 3000, test: null, errors: 0 }))

const trial = (offset, passed, extra) => Object.assign({ offset, phase: "search", passed, errors: passed ? 0 : 3 }, extra || {})

// A search part-way: core 0 done at −20 (−25 failed), core 1 under test at
// −10 (0 and −5 passed), the rest waiting; core 5 is not in the search.
const running = {
  state: "running", profile: "auto-co", from: "balanced",
  current: { phase: "search", core: 1, offset: -10, seconds: 120, started: 1000, elapsed: 30 },
  cores: [
    { core: 0, start: 0, state: "done", offset: -20, best: -20, trials: [trial(0, true), trial(-5, true), trial(-10, true), trial(-15, true), trial(-20, true), trial(-25, false), trial(-20, true, { phase: "confirm" })] },
    { core: 1, start: 0, state: "testing", offset: -10, best: -5, trials: [trial(0, true), trial(-5, true)] },
    { core: 2, start: 0, state: "waiting", offset: 0, best: null, trials: [] },
    { core: 3, start: 0, state: "waiting", offset: 0, best: null, trials: [] },
    { core: 4, start: 0, state: "waiting", offset: 0, best: null, trials: [] }
  ],
  final: { attempts: 0, trials: [] }, result: null, eta: 5400, message: "Core 1 at −10", loaded: 1800, estimate: 7685, available: true
}

test("state readers and the opener's view", () => {
  assert.equal(O.state(null), "")
  assert.equal(O.state({}), "", "an older daemon sends no optimize")
  assert.equal(O.state({ optimize: running }), "running")
  assert.equal(O.running({ optimize: running }), true)
  assert.equal(O.active({ optimize: Object.assign({}, running, { state: "paused" }) }), true)
  assert.equal(O.active({ optimize: { state: "done" } }), false)
  assert.equal(O.viewArg({ kind: "optimize" }), "optimize")
  assert.equal(O.viewArg({ kind: "Auto-CO" }), "optimize")
  assert.equal(O.viewArg({ kind: "percore" }), "")
  assert.equal(O.viewArg(null), "")
})

test("spans read rough for the estimate, exact enough for what is left", () => {
  assert.equal(O.fmtAbout(7685), "~2 h")
  assert.equal(O.fmtAbout(9500), "~2.5 h")
  assert.equal(O.fmtAbout(2965), "~50 min")
  assert.equal(O.fmtAbout(60), "~5 min")
  assert.equal(O.fmtAbout(null), "")
  assert.equal(O.fmtLeft(6000), "1 h 40 min")
  assert.equal(O.fmtLeft(3600), "1 h")
  assert.equal(O.fmtLeft(700), "12 min")
  assert.equal(O.fmtLeft(20), "under a minute")
})

test("tiles show the offset under test or found, and the trial that bounds it", () => {
  const t = O.tiles(coreTiles, running, { testing: "testing", waiting: "waiting", skipped: "—" })
  assert.equal(t.length, 6)
  // Done at its deepest pass (an older daemon, or margin 0): the failure
  // that bounds it, as a word (a ✗ on this page is always urgent, and the
  // tile's sub line is dim).
  assert.deepEqual([t[0].co, t[0].test, t[0].verdictText, t[0].verdictSub], [-20, "pass", "✓", "failed −25"])
  assert.deepEqual([t[1].co, t[1].test, t[1].verdictText, t[1].verdictSub], [-10, "run", "testing", "−5 ✓"])
  assert.deepEqual([t[2].co, t[2].test, t[2].verdictText, t[2].verdictSub], [0, null, "waiting", ""])
  assert.deepEqual([t[5].co, t[5].test, t[5].verdictText], [0, null, "—"], "outside the search")
  assert.ok(t.every(x => !x.override && !x.staged), "no accent: the strip carries the state")
  assert.equal(coreTiles[0].co, 0, "the input is not changed")
  assert.ok(t.every(x => String(x.verdictSub).indexOf("✗") < 0), "no dim ✗")
})

test("a core's figure stays dim until the search reaches it", () => {
  const t = O.tiles(coreTiles.map(x => ({ ...x, co: -5 })), running, {})
  assert.deepEqual(t.map(x => x.reached), [true, true, false, false, false, false], "done, testing; waiting; outside the search")
  // A waiting core that already ran a trial (a pause, a back-off) was reached.
  const back = { ...running, cores: [{ core: 2, state: "waiting", offset: -5, trials: [trial(-10, false, { crashed: true })] }] }
  assert.equal(O.tiles(coreTiles.slice(2, 3), back, {})[0].reached, true)
  assert.equal(O.tiles(coreTiles.slice(0, 1), { ...running, cores: [{ core: 0, state: "search", offset: -5, trials: [] }] }, {})[0].reached, true)
  const grid = require("fs").readFileSync(require("path").join(__dirname, "../components/CoreGrid.qml"), "utf8")
  assert.match(grid, /modelData\.reached === false/, "CoreGrid dims the figure")
})

test("a done core backed off from its deepest pass says that pass under the candidate", () => {
  const j = { state: "done", cores: [
    { core: 0, state: "done", offset: -20, deepest: -25, trials: [trial(-25, true), trial(-30, false), trial(-25, true, { phase: "confirm" })] },
    { core: 1, state: "done", offset: 0, deepest: 0, trials: [trial(0, true), trial(-5, false), trial(0, true, { phase: "confirm" })] }
  ] }
  const t = O.tiles(coreTiles.slice(0, 2), j, { deepest: "passed %1", failedAt: "failed %1" })
  assert.deepEqual([t[0].co, t[0].verdictText, t[0].verdictSub], [-20, "✓", "passed −25"], "the candidate big, the deepest pass under it")
  assert.deepEqual([t[1].co, t[1].verdictSub], [0, "failed −5"], "nothing to back off at 0: the failure bounds it")
})

test("a crashed trial reads as a failure on a paused core", () => {
  const j = { state: "paused", current: null, cores: [{ core: 0, state: "confirm", offset: -5, best: null, trials: [trial(0, true), trial(-5, true), trial(-10, false, { crashed: true })] }] }
  const t = O.tiles(coreTiles.slice(0, 1), j, {})
  assert.deepEqual([t[0].co, t[0].test, t[0].verdictText, t[0].verdictSub], [-5, null, "waiting", "failed −10"])
  const f = O.tiles(coreTiles.slice(0, 1), { cores: [{ core: 0, state: "failed", offset: 0, trials: [trial(0, false)] }] }, {})
  assert.deepEqual([f[0].test, f[0].verdictText, f[0].verdictSub], ["fail", "✗", "failed 0"], "the ✗ is the verdict word (urgent on a fail tile)")
  // A search that failed or stopped will not reach the rest: no "waiting".
  const over = O.tiles(coreTiles.slice(0, 2), { state: "failed", cores: [{ core: 0, state: "failed", offset: 0, trials: [trial(0, false)] }, { core: 1, state: "waiting", offset: 0, trials: [] }] }, { skipped: "—" })
  assert.equal(over[1].verdictText, "—")
})

test("headline per state", () => {
  const words = { core: "Core %1 at %2", confirm: "Confirming core %1 at %2", final: "All cores together", starting: "Starting", done: "Done", paused: "Paused", stopped: "Stopped" }
  assert.deepEqual(O.headline(running, words), { text: "Core 1 at −10", state: "run" })
  assert.deepEqual(O.headline(Object.assign({}, running, { current: { phase: "confirm", core: 0, offset: -20 } }), words), { text: "Confirming core 0 at −20", state: "run" })
  assert.deepEqual(O.headline(Object.assign({}, running, { current: { phase: "final", core: null, offset: null } }), words), { text: "All cores together", state: "run" })
  assert.deepEqual(O.headline(Object.assign({}, running, { current: null }), words), { text: "Starting", state: "run" })
  assert.deepEqual(O.headline({ state: "failed", message: "Core 2 has errors even at 0" }, Object.assign({ failed: "Search failed" }, words)), { text: "Search failed", state: "fail" }, "the reason is the note under it")
  assert.deepEqual(O.headline({ state: "paused" }, words).state, "paused")
  assert.deepEqual(O.headline(null, words), { text: "", state: "" })
})

test("progress by cores finished, never backwards; the step's time left", () => {
  // Five cores and the final run: core 0 is done.
  assert.equal(O.progress(running), 1 / 6)
  assert.equal(O.progress({ state: "done" }), 1)
  assert.equal(O.progress(null), 0)
  assert.equal(O.progress({ state: "running", cores: [] }), 0)
  // A failure that adds steps (a longer ETA, a back-off) does not move it
  // back: only finished cores count, and a core stays done.
  const later = Object.assign({}, running, { eta: 90000, loaded: 10 })
  assert.equal(O.progress(later), O.progress(running))
  const states = [["done", "done", "testing", "waiting", "waiting"], ["done", "done", "done", "done", "done"]]
  let last = O.progress(running)
  for (const s of states) {
    const p = O.progress(Object.assign({}, running, { cores: running.cores.map((c, i) => Object.assign({}, c, { state: s[i] })) }))
    assert.ok(p >= last, "never backwards")
    last = p
  }
  assert.equal(last, 5 / 6, "every core done: the final run is the last share")
  assert.equal(O.loadedSeconds(running), 1830, "the steps done and the one under way")
  assert.equal(O.loadedSeconds(Object.assign({}, running, { state: "paused", current: null })), 1800, "a pause adds nothing")
  assert.equal(O.stepLeft(running), 90)
  assert.equal(O.stepLeft({ current: null }), null)
})

test("the CPU page's entry line: an honest claim", () => {
  const strings = require("../i18n/en.json")
  const words = { find: strings["cpu.opt.find"], searching: "Searching", searchingAt: "Searching · core %1 at %2", paused: "Search paused", done: strings["cpu.opt.done"] }
  assert.equal(O.cpuLine({}, words), null, "no line from an older daemon")
  assert.deepEqual(O.cpuLine({ optimize: { state: "idle", estimate: 7685 } }, words), { text: "Search for candidate offsets · ~2 h", active: false })
  assert.deepEqual(O.cpuLine({ optimize: running }, words), { text: "Searching · core 1 at −10", active: true })
  assert.deepEqual(O.cpuLine({ optimize: { state: "paused" } }, words), { text: "Search paused", active: true })
  const found = { state: "done", estimate: 7685 }
  assert.deepEqual(O.cpuLine({ optimize: found, profiles: [{ name: "auto-co" }] }, words), { text: "Candidate offsets in auto-co", active: false })
  assert.equal(O.cpuLine({ optimize: found, profiles: [] }, words).text, "Search for candidate offsets · ~2 h", "deleted since")
  assert.deepEqual(O.cpuLine({ optimize: { state: "stopped", estimate: 7685 } }, words).text, "Search for candidate offsets · ~2 h")
  assert.equal(O.cpuLine({ optimize: { state: "idle" } }, {}).text, "Search for candidate offsets", "the defaults say the same")
  // No string claims the search finds the best or a stable offset; the
  // result is called a candidate.
  for (const k of ["cpu.opt.find", "cpu.opt.done", "opt.about", "opt.done", "opt.saves", "opt.saved"])
    assert.ok(!/\bbest\b|automatically|stable offset/i.test(strings[k]), k + ": " + strings[k])
  assert.match(strings["opt.done"], /^Candidate offsets/)
  // The paragraph states the step, its length and the margin, from the
  // daemon's defaults (status.optimize.defaults) or the job's options.
  const about = (j, next) => O.aboutText(O.options(j, next), "~2 h", strings["opt.about"],
    { marginOne: strings["opt.margin.one"], marginMany: strings["opt.margin.many"] })
  assert.equal(about({ state: "idle" }, true),
    "Loads each core alone at deeper and deeper Curve Optimizer offsets, 5 deeper per step of 2 min (down to −30), keeps a margin of one step (5) back from the deepest offset that passed, then runs all cores together. Takes ~2 h. A crash fails that offset and pauses the search. The result is a candidate, not a verdict: run the per-core test on it.")
  const custom = { state: "running", options: { step: 3, seconds: 90, floor: -21, margin: 2 }, defaults: { step: 5, seconds: 120, floor: -30, margin: 1 } }
  assert.match(about(custom, false), /3 deeper per step of 90 s \(down to −21\), keeps a margin of 2 steps \(6\)/)
  assert.match(about(custom, true), /5 deeper per step of 2 min \(down to −30\), keeps a margin of one step \(5\)/, "Start uses the defaults")
  assert.deepEqual(O.options(null, true), O.DEFAULTS)
  assert.equal(O.fmtStep(3600), "1 h")
  assert.match(strings["opt.saved"], /per-core untested/)
})

test("every string the search's QML asks for is in en.json", () => {
  const fs = require("node:fs")
  const path = require("node:path")
  const strings = require("../i18n/en.json")
  for (const f of ["../components/OptimizeCard.qml", "../pages/Cpu.qml", "../pages/Test.qml"]) {
    const src = fs.readFileSync(path.join(__dirname, f), "utf8")
    for (const m of src.matchAll(/strings\.t\("([a-z0-9_.-]+)"\)/g)) assert.ok(m[1] in strings, f + ": en.json has " + m[1])
  }
  assert.ok("test.kind." + O.VIEW in strings, "the tab label")
})

test("result and Use auto-co", () => {
  const done = { state: "done", profile: "auto-co", result: { "0": -20, "1": -15, "10": -5 } }
  assert.equal(O.resultText(done), "C0 −20 · C1 −15 · C10 −5")
  assert.equal(O.resultText(running), "")
  const mine = [{ name: "auto-co", confirmed: false }]
  assert.equal(O.canUse({ optimize: done, active: "balanced", profiles: mine }), true)
  assert.equal(O.canUse({ optimize: done, active: "balanced", profiles: [] }), false, "deleted since")
  assert.equal(O.canUse({ optimize: done, active: "auto-co", profiles: [{ name: "auto-co", confirmed: false }] }), true, "still in Keep/Revert")
  assert.equal(O.canUse({ optimize: done, active: "auto-co", profiles: [{ name: "auto-co", confirmed: true }] }), false, "in use and kept")
  assert.equal(O.canUse({ optimize: running, active: "balanced", profiles: mine }), false)
  assert.equal(O.savedProfile({ optimize: done, profiles: mine }), mine[0])
  assert.equal(O.savedProfile({ optimize: done, profiles: [] }), null, "deleted since")
  assert.equal(O.savedProfile({ optimize: running, profiles: mine }), null, "an earlier search's")
})
