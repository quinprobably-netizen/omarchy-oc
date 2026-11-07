// The Test page's Results cells, the run headline, the memory test's
// planned size and each test's one sentence (lib/test.js, en.json).
const test = require("node:test")
const assert = require("node:assert/strict")
const T = require("../lib/test.js")
const strings = require("../i18n/en.json")

const errorWords = { errors: n => (n === 1 ? strings["test.errors"].one : strings["test.errors"].other) }

test("resultCell: ✓ on every pass, bright at 30 min or more, a short one dimmed with a tooltip; failures urgent", () => {
  const row = (r) => T.profileResults({ time: 10, profiles: [{ name: "p", tune: null, cpu_test: { time: 1, ...r } }] }, "p")[0]
  const w = { ...errorWords, short: strings["test.results.short"], percore: strings["test.results.percore"] }
  assert.equal(strings["test.results.short"], "short (< 30 min)")
  assert.deepEqual(T.resultCell(null, w), { glyph: "", text: "—", tone: "short", tip: "" })
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 120 }), w), { glyph: "✓", text: "2 min", tone: "short", tip: "short (< 30 min)" },
    "a short pass: ✓ and its length, dimmed")
  assert.equal(T.resultCell(row({ passed: true, seconds: 1799 }), w).tone, "short")
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 1800 }), w), { glyph: "✓", text: "30 min", tone: "ok", tip: "" })
  assert.deepEqual(T.resultCell(row({ passed: true, seconds: 3600 }), w), { glyph: "✓", text: "1 h", tone: "ok", tip: "" })
  assert.equal(T.resultCell(row({ passed: true }), w).tone, "short", "a pass of unknown length is not a long one")
  assert.deepEqual(T.resultCell(row({ passed: false, errors: 3, seconds: 1800 }), w), { glyph: "✗", text: "3 errors", tone: "urgent", tip: "" })
  assert.equal(T.resultCell(row({ passed: false, errors: 1, seconds: 1800 }), w).text, "1 error")
  assert.deepEqual(T.resultCell(row({ passed: false, errors: 0, seconds: 120 }), w), { glyph: "✗", text: "2 min", tone: "urgent", tip: "" }, "the watchdog stepped in")
})

test("doneHeadline: a short pass reads its length and 'no errors', no ✓", () => {
  const words = { unrecorded: strings["test.unrecorded"], stopped: strings["test.done.stopped"], clean: strings["test.clean"] }
  assert.deepEqual(T.doneHeadline({ passed: true, errors: 0, interrupted: false, recorded: true }, 120, 121, words),
    { state: "pass", glyph: "", text: "2 min · no errors", errors: "", note: "" })
  assert.deepEqual(T.doneHeadline({ passed: true, errors: 0, interrupted: false, recorded: true }, 1800, 1801, words),
    { state: "pass", glyph: "✓", text: "30 min", errors: "", note: "" })
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.match(page, /clean: strings\.t\("test\.clean"\)/)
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
