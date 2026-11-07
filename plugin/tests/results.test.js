// The Test page's Results cells, the run headline, the memory test's
// planned size and each test's one sentence (lib/test.js, en.json).
const test = require("node:test")
const assert = require("node:assert/strict")
const T = require("../lib/test.js")
const strings = require("../i18n/en.json")

const errorWords = { errors: n => (n === 1 ? strings["test.errors"].one : strings["test.errors"].other) }

test("resultCell: ✓ on every pass with its length; 'short' and 'all-core only' as visible dim words; failures urgent", () => {
  const row = (r, tune) => T.profileResults({ time: 10, profiles: [{ name: "p", tune: tune || null, cpu_test: { time: 1, ...r } }] }, "p")[0]
  const w = { ...errorWords, short: strings["test.results.short"], shortTip: strings["test.results.short.tip"],
    allcore: strings["test.results.allcore"], percore: strings["test.results.percore"] }
  assert.equal(strings["test.results.short"], "short")
  assert.equal(strings["test.results.allcore"], "all-core only")
  assert.deepEqual(T.resultCell(null, w), { glyph: "", text: "—", note: "", tone: "none", tip: "" })
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 120 }), w),
    { glyph: "✓", text: "2 min", note: "short", tone: "ok", tip: strings["test.results.short.tip"] },
    "a short pass: ✓ and its length as any pass, then the dim word")
  assert.equal(T.resultCell(row({ passed: true, seconds: 1799 }), w).note, "short")
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 1800 }), w), { glyph: "✓", text: "30 min", note: "", tone: "ok", tip: "" })
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 3600 }), w), { glyph: "✓", text: "1 h", note: "", tone: "ok", tip: "" })
  assert.equal(T.resultCell(row({ passed: true }), w).note, "short", "a pass of unknown length is not a long one")
  // A Curve Optimizer profile's all-core pass, no per-core run passed: the words say so.
  const co = { smu: { co_all: -5 } }
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 120 }, co), w),
    { glyph: "✓", text: "2 min", note: "short · all-core only", tone: "ok", tip: strings["test.results.short.tip"] + "\n" + strings["test.results.percore"] })
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 2400 }, co), w),
    { glyph: "✓", text: "40 min", note: "all-core only", tone: "ok", tip: strings["test.results.percore"] })
  assert.equal(T.resultCell(row({ passed: true, seconds: 2400, kind: "cpu-per-core" }, co), w).note, "", "the per-core pass itself: no words")
  assert.deepEqual(T.resultCell(row({ passed: false, errors: 3, seconds: 1800 }), w), { glyph: "✗", text: "3 errors", note: "", tone: "urgent", tip: "" })
  assert.equal(T.resultCell(row({ passed: false, errors: 1, seconds: 1800 }), w).text, "1 error")
  assert.deepEqual(T.resultCell(row({ passed: false, errors: 0, seconds: 120 }), w), { glyph: "✗", text: "2 min", note: "", tone: "urgent", tip: "" }, "the watchdog stepped in")
  // The live record: co-test's CPU and GPU cells read alike (both ✓, both "short").
  const live = { time: 1000, active: "performance", profiles: [{ name: "co-test", risky: true, tune: co,
    cpu_test: { passed: true, errors: 0, seconds: 120.3, time: 100 }, gpu_test: { passed: true, errors: 0, seconds: 60.06, time: 180 } }] }
  const line = T.resultsTable(live, "performance")[0]
  assert.deepEqual([line.cpu, line.gpu].map(r => { const c = T.resultCell(r, w); return [c.glyph, c.text, c.note].join(" ") }),
    ["✓ 2 min short · all-core only", "✓ 1 min short"])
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

test("Results heads its table: 'Results · risky profiles', Profile | CPU | GPU | last run; a safe active profile says so", () => {
  assert.equal(strings["test.results"], "Results · risky profiles")
  assert.equal(strings["test.results.profile"], "Profile")
  assert.equal(strings["test.results.last"], "last run")
  assert.equal(strings["test.safe"].replace("%1", "Perf"), "Perf is safe — no test needed")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  for (const k of ["test.results.profile", "test.results.cpu", "test.results.gpu", "test.results.last", "test.safe", "test.results.allcore", "test.results.short.tip"])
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

test("each test's one sentence names its workload", () => {
  assert.match(strings["test.about.cpu"], /AVX-512.*AVX2.*FMA.*integer.*memory blocks/)
  assert.match(strings["test.about.cpu"], /checked/)
  assert.match(strings["test.about.cpu-per-core"], /light SSE FFT and integer bursts with idle gaps/)
  assert.match(strings["test.about.gpu"], /compute kernel/)
  assert.match(strings["test.about.mem"], /own-address, walking-bit, random and moving-inversion patterns/)
  for (const k of T.KINDS) assert.equal((strings["test.about." + k].match(/\. [A-Z]/g) || []).length, 0, k + ": one sentence")
})
