require("./pragma.js")
// The Test page's Results cells, the run headline, the memory test's
// planned size and each test's one sentence (lib/test.js, en.json).
const test = require("node:test")
const assert = require("node:assert/strict")
const T = require("../lib/test.js")
const strings = require("../i18n/en.json")

const errorWords = { errors: n => (n === 1 ? strings["test.errors"].one : strings["test.errors"].other) }

test("resultCell: ✓ on every pass with its length; 'short' and 'per-core untested' as visible dim words; failures urgent; 'untested' for none", () => {
  const row = (r, tune) => T.resultsTable({ time: 10, profiles: [{ name: "p", risky: true, tune: tune || null, cpu_test: { time: 1, ...r } }] }, "p")[0].cpu
  const w = { ...errorWords, short: strings["test.results.short"], shortTip: strings["test.results.short.tip"],
    coUntested: strings["test.results.percore.untested"], percore: strings["test.results.percore"], untested: strings["test.results.untested"] }
  assert.equal(strings["test.results.short"], "short")
  assert.equal(strings["test.results.percore.untested"], "per-core untested")
  assert.equal(strings["test.results.allcore"], undefined, "'all-core only' went: 'per-core untested' says it")
  assert.deepEqual(T.resultCell(null, w), { glyph: "", text: "untested", note: "", notes: [], tone: "none", tip: "" }, "no result: untested")
  assert.equal(T.resultCell(null).text, "untested")
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 120 }), w),
    { glyph: "✓", text: "2 min", note: "short", notes: ["short"], tone: "ok", tip: strings["test.results.short.tip"] },
    "a short pass: ✓ and its length as any pass, then the dim word")
  assert.equal(T.resultCell(row({ passed: true, seconds: 1799 }), w).note, "short")
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 1800 }), w), { glyph: "✓", text: "30 min", note: "", notes: [], tone: "ok", tip: "" })
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 3600 }), w), { glyph: "✓", text: "1 h", note: "", notes: [], tone: "ok", tip: "" })
  assert.equal(T.resultCell(row({ passed: true }), w).note, "short", "a pass of unknown length is not a long one")
  // A Curve Optimizer profile's all-core pass, no per-core run passed: the words say so.
  const co = { smu: { co_all: -5 } }
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 120 }, co), w),
    { glyph: "✓", text: "2 min", note: "short · per-core untested", notes: ["short", "per-core untested"], tone: "ok",
      tip: strings["test.results.short.tip"] + "\n" + strings["test.results.percore"] })
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 2400 }, co), w),
    { glyph: "✓", text: "40 min", note: "per-core untested", notes: ["per-core untested"], tone: "ok", tip: strings["test.results.percore"] })
  assert.equal(T.resultCell(row({ passed: true, seconds: 2400, kind: "cpu-per-core" }, co), w).note, "", "the per-core pass itself: no words")
  assert.deepEqual(T.resultCell(row({ passed: false, errors: 3, seconds: 1800 }), w), { glyph: "✗", text: "3 errors", note: "", notes: [], tone: "urgent", tip: "" })
  assert.equal(T.resultCell(row({ passed: false, errors: 1, seconds: 1800 }), w).text, "1 error")
  assert.deepEqual(T.resultCell(row({ passed: false, errors: 0, seconds: 120 }), w), { glyph: "✗", text: "2 min", note: "", notes: [], tone: "urgent", tip: "" }, "the watchdog stepped in")
  // The live record: co-test's CPU and GPU cells read alike (both ✓, both "short").
  const live = { time: 1000, active: "performance", profiles: [{ name: "co-test", risky: true, tune: co,
    cpu_test: { passed: true, errors: 0, seconds: 120.3, time: 100 }, gpu_test: { passed: true, errors: 0, seconds: 60.06, time: 180 } }] }
  const line = T.resultsTable(live, "performance")[0]
  assert.deepEqual([line.cpu, line.gpu].map(r => { const c = T.resultCell(r, w); return [c.glyph, c.text, c.note].join(" ") }),
    ["✓ 2 min short · per-core untested", "✓ 1 min short"])
  // The page: the last words on a line of their own when the column is too narrow; real gutters between columns.
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.match(page, /readonly property bool wrapNote: notes\.length > 0 && fullWidth > width/)
  assert.match(page, /readonly property real gutter: Commons\.Style\.space\(20\)/)
  assert.match(page, /colWidth: gpuX - cpuX - gutter/)
})

test("doneHeadline: every pass its ✓ and length; a short one the dim word", () => {
  const words = { unrecorded: strings["test.unrecorded"], stopped: strings["test.done.stopped"], short: strings["test.results.short"] }
  assert.deepEqual(T.doneHeadline({ passed: true, errors: 0, interrupted: false, recorded: true }, 120, 121, words),
    { state: "pass", glyph: "✓", text: "2 min", short: "short", errors: "", note: "" })
  assert.deepEqual(T.doneHeadline({ passed: true, errors: 0, interrupted: false, recorded: true }, 1800, 1801, words),
    { state: "pass", glyph: "✓", text: "30 min", short: "", errors: "", note: "" })
  assert.equal(T.doneHeadline({ passed: false, errors: 2, interrupted: false, recorded: true }, 120, 50, words).short, "", "a failure is not 'short'")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.match(page, /short: strings\.t\("test\.results\.short"\)/)
  assert.equal(strings["test.clean"], undefined, "'no errors' went: the ✓ says it")
})

test("Results heads its table: 'Results · risky profiles', Profile | CPU | GPU | last run; a safe active profile needs no test, the memory after it", () => {
  assert.equal(strings["test.results"], "Results · risky profiles")
  assert.equal(strings["test.results.profile"], "Profile")
  assert.equal(strings["test.results.last"], "last run")
  const w = { safe: strings["test.safe"], untested: strings["test.safe.mem.untested"], partial: strings["test.safe.mem.partial"],
    failed: strings["test.safe.mem.failed"], at: strings["test.safe.mem.at"] }
  const mem = (state, extra) => ({ mem: { mts: 6400, verdict: { state }, ...extra } })
  const rec = { test: { passed: true, mts: 6400, seconds: 1800, time: 1 } }
  // Never a false all-clear, never the word "safe".
  assert.equal(T.safeCaption(mem("untested"), "Perf", w), "Perf needs no test · memory untested at 6400 MT/s")
  assert.equal(T.safeCaption(mem("partial", rec), "Perf", w), "Perf needs no test · memory partly tested at 6400 MT/s")
  assert.equal(T.safeCaption(mem("failed", rec), "Perf", w), "Perf needs no test · memory ✗ failed at 6400 MT/s")
  assert.equal(T.safeCaption(mem("passed", rec), "Perf", w), "Perf needs no test", "the memory passed: nothing more")
  assert.equal(T.safeCaption({}, "Perf", w), "Perf needs no test · memory untested", "the speed unknown: left out")
  assert.equal(T.safeCaption(null, "Eco"), "Eco needs no test · memory untested")
  assert.ok(!/safe/.test(T.safeCaption(mem("untested"), "Perf", w)))
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.match(page, /T\.safeCaption\(page\.st, page\.shownProfileLabel,/)
  for (const k of ["test.results.profile", "test.results.cpu", "test.results.gpu", "test.results.last", "test.safe", "test.safe.mem.untested",
    "test.safe.mem.partial", "test.safe.mem.failed", "test.safe.mem.at", "test.results.percore.untested", "test.results.untested", "test.results.short.tip"])
    assert.ok(page.includes('t("' + k + '")'), k)
  assert.match(page, /readonly property bool activeListed: results\.some/)
})

test("memTestPlan: the daemon's sizing (70 % of available, a 2 GiB or 1/8 margin)", () => {
  const st = (total, avail) => ({ mem: { reading: { total_mib: total, available_mib: avail } } })
  // memtest.rs sizing_leaves_headroom: 15591 total, 7330 available → 5131.
  assert.deepEqual(T.memTestPlan(st(15591, 7330)), { mib: 5131, totalMib: 15591 })
  assert.equal(T.memTestPlan(st(15591, 3000)).mib, 952, "the margin binds")
  assert.equal(T.memTestPlan(st(15591, 2200)), null, "too little: the daemon refuses")
  assert.equal(T.memTestPlan(st(128 * 1024, 20 * 1024)).mib, 4096, "a big machine keeps 1/8 free")
  assert.equal(T.memTestPlan({}), null)
  assert.equal(T.memTestPlan(null), null)
  const p = T.memTestPlan(st(15565, 7168))
  assert.equal(T.coverage(p.mib, p.totalMib, strings["test.mem.plan"]), "Will test ≈ 4.9 of 15.2 GiB")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.match(page, /T\.memTestPlan\(st\)/)
  assert.match(page, /t\("test\.mem\.plan"\)/)
})

test("each test's one dim line says what it does; its tooltip names the workload", () => {
  assert.match(strings["test.about.cpu"], /checked bit for bit/)
  assert.match(strings["test.about.cpu.tip"], /AVX-512.*AVX2.*FMA.*integer.*memory blocks/)
  assert.match(strings["test.about.cpu-per-core.tip"], /light SSE FFT and integer bursts with idle gaps/)
  assert.match(strings["test.about.gpu.tip"], /compute kernel/)
  assert.match(strings["test.about.mem.tip"], /own-address, walking-bit, random and moving-inversion patterns/)
  for (const k of T.KINDS) {
    const line = strings["test.about." + k]
    assert.ok(line.length <= 56, k + ": one short line (" + line.length + ")")
    assert.ok(!/[,;.]/.test(line), k + ": '·' between facts, no commas")
    assert.equal((strings["test.about." + k + ".tip"].match(/\. [A-Z]/g) || []).length, 0, k + ": the tooltip one sentence")
  }
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.match(page, /id: aboutText[\s\S]{0,200}maximumLineCount: 1[\s\S]{0,200}color: page\.dim/, "one dim line")
  assert.match(page, /t\("test\.about\." \+ page\.kind \+ "\.tip"\)/, "the full description is its tooltip")
})
