// The memory test (kind "mem") on the Test page and the Memory page.
const test = require("node:test")
const assert = require("node:assert/strict")
const T = require("../lib/test.js")
const strings = require("../i18n/en.json")

// A line from `omarchy-oc stress mem --json`, as the daemon relays it.
function memLine(t, phase, o) {
  const x = o || {}
  return { event: "test-progress", kind: "mem", t: t, phase: phase, mib: 5131, threads: 12, passes: x.passes || 0,
    pattern: "random", gbps: x.gbps === undefined ? 38.4 : x.gbps, gib: 10, errors: x.errors || 0, done: false, interrupted: false }
}

test("mem is a test kind with its tab and sentence", () => {
  assert.ok(T.KINDS.includes("mem"))
  assert.equal(strings["test.kind.mem"], "Memory")
  assert.ok(strings["test.about.mem"])
  // The full description (the line's tooltip) names the tester's patterns.
  assert.match(strings["test.about.mem.tip"], /own-address.*walking.*random.*moving-inversion/)
  assert.equal(strings["test.last.mem"], "Memory test")
  assert.equal(T.kindArg({ kind: "mem" }), "mem")
  assert.equal(T.kindArg({ kind: "memory" }), "mem")
})

test("testView: a memory run's size, passes and bandwidth; allocate then test", () => {
  let ev = T.pushEvent([], memLine(0.2, "allocate", { gbps: 0 }))
  let v = T.testView(ev, { kind: "mem", seconds: 600, cores: [], running: true })
  assert.equal(v.mem.allocating, true)
  assert.equal(v.mem.mib, 5131)
  assert.equal(v.rate, "", "no bandwidth while mapping the buffer in")
  ev = T.pushEvent(ev, memLine(30, "test", { passes: 4 }))
  v = T.testView(ev, { kind: "mem", seconds: 600, cores: [], running: true })
  assert.deepEqual(v.mem, { mib: 5131, passes: 4, gbps: 38.4, allocating: false })
  assert.equal(v.rate, "38 GB/s")
  assert.equal(v.pct, 5)
  assert.deepEqual(v.cores, [], "no core grid for a memory run")
  assert.equal(v.gpu, null)
  ev = T.pushEvent(ev, memLine(31, "test", { passes: 4, errors: 2 }))
  v = T.testView(ev, { kind: "mem", seconds: 600, cores: [], running: true })
  assert.equal(v.errors, 2)
  // A CPU view has no mem part.
  assert.equal(T.testView([], { kind: "cpu" }).mem, null)
})

test("resultsTable: no memory column; the memory's verdict is the machine's, not a profile's", () => {
  const st = {
    time: 10000,
    profiles: [
      { name: "stock", risky: false, tune: {}, cpu_test: { passed: true, errors: 0, seconds: 1800, time: 1000, detail: "" },
        mem_test: { passed: false, errors: 3, seconds: 120, time: 9000, detail: "3 memory errors" } },
      { name: "eco", risky: false, tune: {}, mem_test: { passed: true, errors: 0, seconds: 3600, time: 5000, detail: "5131 MiB · 900 passes · 38 GB/s" } },
      { name: "max", risky: true, tune: {} }
    ]
  }
  const rows = T.resultsTable(st, "max")
  assert.deepEqual(rows.map(r => r.name), ["max"], "a memory run lists no profile; safe ones are not listed")
  assert.ok(rows.every(r => !("mem" in r)), "no memory cell")
  assert.equal(strings["test.results.mem"], undefined, "no Memory column")
  // The active profile's card still lists it after CPU and GPU (profileResults).
  assert.deepEqual(T.profileResults(st, "stock").map(r => r.kind), ["cpu", "mem"])
  assert.ok(T.testHistory(st).some(r => r.label === "eco · MEM 1 h"))
})

test("homeMemTest: Home's memory line, the speed and the machine's memory verdict", () => {
  const w = { untested: strings["home.memory.untested"], pass: strings["home.memory.passed"], fail: strings["home.memory.failed"] }
  const at = (test, mts, parts) => ({ time: 20000, mem: { reading: {}, test: test, mts: mts, parts: parts } })
  const pass = { passed: true, errors: 0, seconds: 1800, time: 12800, mts: 6400 }
  assert.deepEqual(T.homeMemTest(at(null, 6400), w), { parts: [["6400", "n"], ["MT/s", "w"], ["·", "w"]], word: "untested", state: "" })
  assert.deepEqual(T.homeMemTest(at(pass, 6400), w), { parts: [["6400", "n"], ["MT/s", "w"], ["·", "w"]], word: "✓ passed", state: "pass" })
  assert.equal(T.homeMemTest(at({ ...pass, passed: false, errors: 2 }, 6400), w).word, "✗ failed")
  assert.equal(T.homeMemTest(at({ ...pass, passed: false }, 6400), w).state, "fail")
  assert.equal(T.homeMemTest(at({ ...pass, mts: 6000 }, 6400), w).state, "", "tested at another speed: untested")
  assert.deepEqual(T.homeMemTest(at(pass, null), w).parts, [["6400", "n"], ["MT/s", "w"], ["·", "w"]], "the speed it ran at, when today's is unknown")
  assert.deepEqual(T.homeMemTest(null, w), { parts: [], word: "untested", state: "" }, "no speed known: the word alone")
  assert.deepEqual(T.memVerdict(at(pass, 6400)).state, "pass")
})

test("memTestLine: the memory's own verdict at the speed it runs now", () => {
  const w = { pass: strings["memory.test.pass"], fail: strings["memory.test.fail"], coverage: strings["memory.test.coverage"],
    retest: strings["memory.test.retest"], when: strings["memory.test.when"], none: strings["memory.test.none"], noneBare: strings["memory.test.none.bare"] }
  const at = (test, mts, parts) => ({ time: 20000, mem: { reading: {}, test: test, mts: mts, parts: parts } })
  const pass = { passed: true, errors: 0, seconds: 1800, time: 20000 - 7200, mts: 6400, profile: "stock" }
  const untested = { state: "", text: "untested at 6400 MT/s · re-test after BIOS changes", tip: "" }
  // "·" between facts; the run's length and age are the tooltip.
  // The speed is the page's caption and Timings line: a counted verdict
  // holds at today's speed by definition, so the line does not repeat it.
  assert.deepEqual(T.memTestLine(at(pass, 6400), w), { state: "pass", text: "passed · re-test after BIOS changes", tip: "30 min · 2 h ago" })
  assert.deepEqual(T.memTestLine(at({ ...pass, passed: false, errors: 4, seconds: 120 }, 6400), w),
    { state: "fail", text: "failed · re-test after BIOS changes", tip: "2 min · 2 h ago" })
  // What it covered, when the daemon kept it: the buffer of the memory the OS sees.
  assert.deepEqual(T.memTestLine(at({ ...pass, mib: 5222, total_mib: 15591 }, 6400), w),
    { state: "pass", text: "passed · 5.1 of 15.2 GiB · re-test after BIOS changes", tip: "30 min · 2 h ago" })
  assert.equal(T.coverage(5222, 15591), "5.1 of 15.2 GiB")
  assert.equal(T.coverage(5131, null), "", "both figures or none")
  // Keyed on the modules too: another DIMM (or another set) is untested.
  const kf = ["KF560C36-32", "KF560C36-32"]
  assert.equal(T.memTestLine(at({ ...pass, parts: kf }, 6400, kf), w).state, "pass")
  assert.deepEqual(T.memTestLine(at({ ...pass, parts: kf }, 6400, ["KF560C36-32", "CMK32GX5M2B5600C36"]), w), untested)
  assert.equal(T.memTestLine(at({ ...pass, parts: kf }, 6400, ["KF560C36-32"]), w).state, "", "a module taken out")
  // Unknown on either side (no SMBIOS, a record from before): the speed alone keys it.
  assert.equal(T.memTestLine(at(pass, 6400, kf), w).state, "pass")
  assert.equal(T.memTestLine(at({ ...pass, parts: kf }, 6400, []), w).state, "pass")
  // R29: the timings are part of the key (the daemon's verdict); the Modules "?" says so.
  assert.match(strings["memory.test.timings"], /timings/)
  assert.ok(!/not tracked/.test(strings["memory.test.timings"]))
  // Tested at another speed: says nothing about this one.
  assert.deepEqual(T.memTestLine(at({ ...pass, mts: 6000 }, 6400), w), untested)
  assert.deepEqual(T.memTestLine(at(null, 6400), w), untested)
  // A speed unknown on either side: the result stands; no speed and no result.
  assert.equal(T.memTestLine(at({ ...pass, mts: null }, 6400), w).state, "pass")
  assert.equal(T.memTestLine(at(pass, null), w).state, "pass")
  assert.deepEqual(T.memTestLine(at(null, null), w), { state: "", text: "untested · re-test after BIOS changes", tip: "" })
  assert.deepEqual(T.memTestLine(null, w), { state: "", text: "untested · re-test after BIOS changes", tip: "" })
  assert.equal(T.memTestLine(at({ ...pass, mts: null }, null), w).text, "passed · re-test after BIOS changes")
  // An older daemon (no mem.test): untested.
  assert.equal(T.memTestLine({ time: 1, mem: { reading: {} } }, w).state, "")
})

test("the daemon's memory verdict: partial under 80 % of RAM, untested once the timings change", () => {
  const w = { pass: strings["memory.test.pass"], partial: strings["memory.test.partial"], fail: strings["memory.test.fail"], coverage: strings["memory.test.coverage"],
    retest: strings["memory.test.retest"], when: strings["memory.test.when"], none: strings["memory.test.none"], noneBare: strings["memory.test.none.bare"],
    partialTip: strings["memory.test.partial.tip"],
    changed: { speed: strings["memory.test.changed.speed"], modules: strings["memory.test.changed.modules"], timings: strings["memory.test.changed.timings"] } }
  const rec = { passed: true, errors: 0, seconds: 1800, time: 20000 - 7200, mts: 6400, mib: 5222, total_mib: 15591, profile: "stock" }
  const at = (verdict, test) => ({ time: 20000, mem: { reading: {}, test: test === undefined ? rec : test, mts: 6400, parts: [], verdict: verdict } })
  // A clean run over a third of the memory: partial, dim, and why on hover.
  const partial = T.memTestLine(at({ state: "partial", changed: null, coverage: 0.33 }), w)
  assert.deepEqual(partial, { state: "partial", text: "partial · 5.1 of 15.2 GiB · re-test after BIOS changes", tip: "a pass covers 80 % of RAM · 30 min · 2 h ago" })
  assert.equal(T.memTestLine(at({ state: "passed", coverage: 0.85 }, { ...rec, mib: 13300 }), w).text, "passed · 13.0 of 15.2 GiB · re-test after BIOS changes")
  assert.equal(T.memTestLine(at({ state: "failed" }, { ...rec, passed: false, errors: 3 }), w).state, "fail")
  // The daemon's verdict wins over the panel's own keying: the record's
  // speed matches, but the timings changed in the BIOS.
  assert.deepEqual(T.memTestLine(at({ state: "untested", changed: "timings", coverage: null }), w),
    { state: "", text: "untested at 6400 MT/s · the timings changed since the last run", tip: "" })
  assert.equal(T.memVerdict(at({ state: "untested", changed: "speed" })).changed, "speed")
  assert.equal(T.memVerdict(at({ state: "passed" }, null)).state, "", "no record: untested whatever the verdict says")
  assert.equal(T.memVerdict(at({ state: "bogus" })).state, "pass", "an unknown verdict: the panel's own keying")
  // Home: the speed, then the word; partial and untested are dim (no fault), failed is urgent.
  const hw = { untested: strings["home.memory.untested"], partial: strings["home.memory.partial"], pass: strings["home.memory.passed"], fail: strings["home.memory.failed"] }
  assert.deepEqual(T.homeMemTest(at({ state: "partial" }), hw), { parts: [["6400", "n"], ["MT/s", "w"], ["·", "w"]], word: "partial", state: "partial" })
  assert.equal(T.homeMemTest(at({ state: "untested", changed: "timings" }), hw).word, "untested")
  const home = require("fs").readFileSync(require("path").join(__dirname, "../pages/Overview.qml"), "utf8")
  assert.match(home, /color: page\.memTest\.state === "fail" \? page\.urgent : page\.memTest\.state === "pass" \? page\.fg : page\.dim/)
})
