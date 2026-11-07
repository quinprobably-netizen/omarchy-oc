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

test("mem is a test kind with its tab, sentence, and column", () => {
  assert.ok(T.KINDS.includes("mem"))
  assert.equal(strings["test.kind.mem"], "Memory")
  assert.ok(strings["test.about.mem"])
  assert.equal(strings["test.results.mem"], "Memory")
  // The sentence names the tester's patterns.
  assert.match(strings["test.about.mem"], /own-address.*walking.*random.*moving-inversion/)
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

test("resultsTable: the memory result in its own column, counted for the newest", () => {
  const st = {
    time: 10000,
    profiles: [
      { name: "stock", tune: {}, cpu_test: { passed: true, errors: 0, seconds: 1800, time: 1000, detail: "" },
        mem_test: { passed: false, errors: 3, seconds: 120, time: 9000, detail: "3 memory errors" } },
      { name: "eco", tune: {}, mem_test: { passed: true, errors: 0, seconds: 3600, time: 5000, detail: "5131 MiB · 900 passes · 38 GB/s" } },
      { name: "max", tune: {} }
    ]
  }
  const rows = T.resultsTable(st, "max")
  assert.deepEqual(rows.map(r => r.name), ["max", "stock", "eco"], "active first, then newest")
  const stock = rows[1]
  assert.equal(stock.mem.kind, "mem")
  assert.equal(stock.mem.passed, false)
  assert.equal(stock.mem.errors, 3)
  assert.equal(stock.gpu, null)
  assert.equal(stock.time, 9000, "the memory run is the newest")
  assert.equal(rows[2].mem.length, "1 h")
  assert.equal(rows[2].cpu, null)
  assert.equal(rows[0].mem, null)
  // The active profile's card lists it after CPU and GPU.
  assert.deepEqual(T.profileResults(st, "stock").map(r => r.kind), ["cpu", "mem"])
  assert.ok(T.testHistory(st).some(r => r.label === "eco · MEM 1 h"))
})

test("memTestLine: the memory's own verdict at the speed it runs now", () => {
  const w = { pass: strings["memory.test.pass"], fail: strings["memory.test.fail"], speed: strings["memory.test.speed"], coverage: strings["memory.test.coverage"],
    retest: strings["memory.test.retest"], when: strings["memory.test.when"], none: strings["memory.test.none"], noneBare: strings["memory.test.none.bare"] }
  const at = (test, mts, parts) => ({ time: 20000, mem: { reading: {}, test: test, mts: mts, parts: parts } })
  const pass = { passed: true, errors: 0, seconds: 1800, time: 20000 - 7200, mts: 6400, profile: "stock" }
  const untested = { state: "", text: "untested at 6400 MT/s · re-test after BIOS changes", tip: "" }
  // "·" between facts; the run's length and age are the tooltip.
  assert.deepEqual(T.memTestLine(at(pass, 6400), w), { state: "pass", text: "passed · 6400 MT/s · re-test after BIOS changes", tip: "30 min · 2 h ago" })
  assert.deepEqual(T.memTestLine(at({ ...pass, passed: false, errors: 4, seconds: 120 }, 6400), w),
    { state: "fail", text: "failed · 6400 MT/s · re-test after BIOS changes", tip: "2 min · 2 h ago" })
  // What it covered, when the daemon kept it: the buffer of the memory the OS sees.
  assert.deepEqual(T.memTestLine(at({ ...pass, mib: 5222, total_mib: 15591 }, 6400), w),
    { state: "pass", text: "passed · 6400 MT/s · 5.1 of 15.2 GiB · re-test after BIOS changes", tip: "30 min · 2 h ago" })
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
  // Timings are not tracked: the page says so behind the Modules "?".
  assert.match(strings["memory.test.timings"], /timings are not tracked/)
  // Tested at another speed: says nothing about this one.
  assert.deepEqual(T.memTestLine(at({ ...pass, mts: 6000 }, 6400), w), untested)
  assert.deepEqual(T.memTestLine(at(null, 6400), w), untested)
  // A speed unknown on either side: the result stands; no speed and no result.
  assert.equal(T.memTestLine(at({ ...pass, mts: null }, 6400), w).state, "pass")
  assert.equal(T.memTestLine(at(pass, null), w).state, "pass")
  assert.deepEqual(T.memTestLine(at(null, null), w), { state: "", text: "untested · re-test after BIOS changes", tip: "" })
  assert.deepEqual(T.memTestLine(null, w), { state: "", text: "untested · re-test after BIOS changes", tip: "" })
  assert.equal(T.memTestLine(at({ ...pass, mts: null }, null), w).text, "passed · re-test after BIOS changes", "no speed known: none said")
  // An older daemon (no mem.test): untested.
  assert.equal(T.memTestLine({ time: 1, mem: { reading: {} } }, w).state, "")
})
