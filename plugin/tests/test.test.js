require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const T = require("../lib/test.js")

// Six physical cores (the 8500G: 2× Zen 4 + 4× Zen 4c), as status.cpu.cores.
const cores = [0, 1, 2, 3, 4, 5].map(c => ({ core: c, tier: c === 0 || c === 4 ? "fast" : "dense", cpu: c }))

// A progress line from `omarchy-oc stress cpu --json --per-core`, as the
// daemon relays it (kind added, event tagged). `secs` are the per-core
// totals, which the tester only updates at the end of each phase.
function progress(t, phase, opts) {
  const o = opts || {}
  const secs = o.secs || [30, 30, 30, 30, 30, 30]
  return {
    event: "test-progress", kind: o.kind || "cpu-per-core",
    t, phase, blocks: 1200, errors: o.errors ? o.errors[2] || 0 : 0, blocks_per_s: 40.5,
    cores: cores.map(c => ({ core: c.core, cpus: [c.cpu], blocks: 200, errors: o.errors ? o.errors[c.core] || 0 : 0, seconds: secs[c.core] })),
    done: false, passed: null, isa: "avx512", message: null,
  }
}

// A 30 s per-core run on 6 cores: 30 s all cores, then 10 s each core
// (MIN_CORE_SECONDS), 90 s in all. Core 2 made 3 errors in the all-core
// phase; core 0 passed its own phase; core 1 is in its phase at t=41.4
// (46 % of 90 s).
const recorded = [
  progress(0, "reference"),
  progress(12, "all cores", { errors: { 2: 3 } }),
  progress(30, "all cores", { errors: { 2: 3 } }),
  progress(35, "core 0", { errors: { 2: 3 } }),
  progress(40, "core 0", { errors: { 2: 3 } }),
  progress(41.4, "core 1", { errors: { 2: 3 }, secs: [40, 30, 30, 30, 30, 30] }),
]
const ctx = { kind: "cpu-per-core", seconds: 30, cores, tune: { smu: { co_all: null, co_cores: { "2": -20 } } } }

test("totalSeconds mirrors the daemon's per-core plan", () => {
  assert.equal(T.totalSeconds("cpu", 120, 6), 120)
  assert.equal(T.totalSeconds("gpu", 600, 6), 600)
  assert.equal(T.totalSeconds("cpu-per-core", 120, 6), 120 + 6 * 20)
  assert.equal(T.totalSeconds("cpu-per-core", 30, 6), 30 + 6 * 10, "never under 10 s per core")
  assert.equal(T.totalSeconds("cpu-per-core", 120, 0), 120 + 120, "no core list yet: one 120 s phase")
  assert.equal(T.totalSeconds("cpu", null, 6), null, "a CLI run has no known length")
  // The daemon's own per-core length (status.stress.core_seconds) wins.
  assert.equal(T.totalSeconds("cpu-per-core", 120, 6, 600), 120 + 6 * 600)
  assert.equal(T.totalSeconds("cpu", 120, 6, 600), 120, "an all-core run has no per-core phases")
})

test("per-core length: chosen per core, the whole run shown rounded", () => {
  assert.deepEqual(T.CORE_LENGTHS.map(l => l.label), ["5 min", "10 min", "20 min"])
  assert.equal(T.DEFAULT_CORE_SECONDS, 600)
  assert.equal(T.PER_CORE_ALL_SECONDS, 120, "testrun::PER_CORE_ALL_SECONDS")
  assert.equal(T.perCoreTotal(600, 6), 120 + 3600)
  assert.equal(T.fmtApprox(T.perCoreTotal(600, 6)), "1 h", "≈ 1 h for 6 cores")
  assert.equal(T.fmtApprox(T.perCoreTotal(300, 6)), "30 min")
  assert.equal(T.fmtApprox(T.perCoreTotal(1200, 6)), "2 h")
  assert.equal(T.fmtApprox(T.perCoreTotal(1200, 8)), "2.5 h")
  assert.equal(T.fmtApprox(60), "5 min")
  assert.equal(T.fmtApprox(null), "")
  const strings = require("../i18n/en.json")
  assert.equal(strings["test.length.percore"].replace("%1", "1 h").replace("%2", 6), "≈ 1 h for 6 cores")
})

test("testView over the recorded sequence: 46 %, core 2 bad with 3 errors, suggestion −15", () => {
  const v = T.testView(recorded, ctx)
  assert.equal(v.pct, 46)
  assert.equal(v.running, true)
  assert.equal(v.phase, "core 1")
  assert.equal(v.core, 1)
  assert.equal(v.left, 49)
  assert.equal(v.errors, 3)
  assert.deepEqual(v.cores.map(c => c.state), ["ok", "run", "bad", "idle", "idle", "idle"])
  assert.deepEqual(v.cores[2], { core: 2, state: "bad", errors: 3 })
  assert.deepEqual(v.suggestion, { core: 2, errors: 3, from: -20, co: -15 })
  assert.equal(v.done, null)
})

test("testView from the last line alone (page reloaded mid-test) gives the same per-core states", () => {
  const v = T.testView([recorded[recorded.length - 1]], ctx)
  assert.deepEqual(v.cores.map(c => c.state), ["ok", "run", "bad", "idle", "idle", "idle"], "core 0's own 10 s are in its total")
  assert.equal(v.pct, 46)
})

test("testView: the suggestion comes from the all-core value when the core has no override", () => {
  const v = T.testView(recorded, Object.assign({}, ctx, { tune: { smu: { co_all: -20, co_cores: {} } } }))
  assert.deepEqual(v.suggestion, { core: 2, errors: 3, from: -20, co: -15 })
  const stock = T.testView(recorded, Object.assign({}, ctx, { tune: null }))
  assert.equal(stock.suggestion, null, "already at 0: nothing safer to set")
  const near = T.testView(recorded, Object.assign({}, ctx, { tune: { smu: { co_cores: { "2": -3 } } } }))
  assert.deepEqual(near.suggestion, { core: 2, errors: 3, from: -3, co: 0 }, "never past 0")
  const clean = T.testView([progress(12, "all cores")], ctx)
  assert.equal(clean.suggestion, null, "no errors, no suggestion")
})

test("testView: a core above stock gets no suggestion, and never hides an undervolted one's", () => {
  // Going from +10 to 0 would take voltage away from a core that just failed.
  const raised = T.testView(recorded, Object.assign({}, ctx, { tune: { smu: { co_cores: { "2": 10 } } } }))
  assert.equal(raised.suggestion, null)
  // Core 0 failed at stock too: core 2 is the one that can be eased.
  const v = T.testView([progress(41.9, "core 2", { errors: { 0: 1, 2: 3 } })], ctx)
  assert.deepEqual(v.cores.filter(c => c.state === "bad").map(c => c.core), [0, 2])
  assert.deepEqual(v.suggestion, { core: 2, errors: 3, from: -20, co: -15 })
})

test("testView: an all-core run marks every core running, then ok when done", () => {
  const run = [progress(0, "reference", { kind: "cpu" }), progress(50, "all cores", { kind: "cpu" })]
  const c = { kind: "cpu", seconds: 120, cores, tune: null }
  const mid = T.testView(run, c)
  assert.deepEqual(mid.cores.map(x => x.state), ["run", "run", "run", "run", "run", "run"])
  assert.equal(mid.pct, 42)
  assert.equal(mid.left, 70)
  const done = Object.assign(progress(120.2, "done", { kind: "cpu" }), { done: true, passed: true })
  const fin = T.testView(run.concat([done, { event: "test-done", kind: "cpu", passed: true, errors: 0, interrupted: false, recorded: true, seconds: 120.2, detail: "avx512, 4800 blocks" }]), c)
  assert.deepEqual(fin.cores.map(x => x.state), ["ok", "ok", "ok", "ok", "ok", "ok"])
  assert.equal(fin.running, false)
  assert.equal(fin.pct, 100)
  assert.equal(fin.left, 0)
  assert.deepEqual(fin.done, { passed: true, errors: 0, interrupted: false, recorded: true, detail: "avx512, 4800 blocks" })
})

test("testView: a run stopped early keeps its progress and untested cores idle", () => {
  const stopped = recorded.concat([{ event: "test-done", kind: "cpu-per-core", passed: false, errors: 3, interrupted: true, recorded: true, seconds: 41.9, detail: "stopped before the end" }])
  const v = T.testView(stopped, ctx)
  assert.equal(v.running, false)
  assert.equal(v.pct, 46, "not rounded up to 100")
  assert.deepEqual(v.cores.map(c => c.state), ["ok", "idle", "bad", "idle", "idle", "idle"], "core 1 never finished its phase")
  assert.equal(v.done.interrupted, true)
  assert.deepEqual(v.suggestion, { core: 2, errors: 3, from: -20, co: -15 }, "the suggestion survives the stop")
})

test("testView: a reference-phase failure (no line but the done one) is a clean failure", () => {
  const ev = [{ event: "test-done", kind: "gpu", passed: false, errors: 0, interrupted: false, recorded: false, seconds: 0.1, detail: "tester exited with code 2" }]
  const v = T.testView(ev, { kind: "gpu", seconds: 120, cores, tune: null })
  assert.equal(v.running, false)
  assert.equal(v.pct, 0)
  assert.deepEqual(v.cores, [])
  assert.equal(v.done.detail, "tester exited with code 2")
  assert.equal(v.done.passed, false)
})

test("testView: GPU lines carry rates, no cores", () => {
  const ev = [{ event: "test-progress", kind: "gpu", t: 30, mode: "mixed", phase: "compute", iterations: 120, errors: 0, gflops: 9876.5, vram_gbps: null, adapter: "Intel Arc A580" }]
  const v = T.testView(ev, { kind: "gpu", seconds: 60, cores, tune: null })
  assert.deepEqual(v.cores, [])
  assert.equal(v.phase, "compute")
  assert.equal(v.core, null)
  assert.equal(v.pct, 50)
  assert.equal(v.left, 30)
  assert.equal(v.gpu.gflops, 9876.5)
  assert.equal(v.gpu.vram_gbps, null)
  assert.equal(v.rate, "9877 GFLOPS")
  const vram = T.testView([Object.assign({}, ev[0], { phase: "vram", gflops: null, vram_gbps: 412.3 })], { kind: "gpu", seconds: 60, cores, tune: null })
  assert.equal(vram.rate, "412 GB/s")
})

test("testView: no events yet but a test is running: elapsed from the status", () => {
  const v = T.testView([], { kind: "cpu", seconds: 120, cores, tune: null, elapsed: 60 })
  assert.equal(v.running, true)
  assert.equal(v.pct, 50)
  assert.equal(v.left, 60)
  assert.equal(v.phase, "")
  assert.deepEqual(v.cores.map(c => c.state), ["run", "run", "run", "run", "run", "run"])
  const cli = T.testView([], { kind: "cpu", seconds: null, cores, tune: null, elapsed: 60 })
  assert.equal(cli.pct, 0, "a CLI run has no known length")
  assert.equal(cli.left, null)
  const idle = T.testView([], { kind: "", seconds: null, cores, tune: null })
  assert.equal(idle.running, false)
  assert.deepEqual(idle.cores, [], "nothing to show before a test")
})

test("testView: CPU rate and markup in messages", () => {
  const v = T.testView(recorded, ctx)
  assert.equal(v.rate, "41 blocks/s")
  const msg = T.testView([Object.assign(progress(5, "all cores"), { message: "<b>x</b>" })], ctx)
  assert.equal(msg.message, "‹b›x‹/b›")
})

test("pushEvent keeps one line per phase, starts over after a done line, ignores other events", () => {
  let ev = []
  ev = T.pushEvent(ev, { event: "status" })
  assert.deepEqual(ev, [])
  ev = T.pushEvent(ev, progress(0, "reference"))
  ev = T.pushEvent(ev, progress(1, "all cores"))
  ev = T.pushEvent(ev, progress(2, "all cores"))
  assert.equal(ev.length, 2)
  assert.equal(ev[1].t, 2, "the later line replaces the earlier of the same phase")
  ev = T.pushEvent(ev, progress(31, "core 0"))
  assert.equal(ev.length, 3)
  ev = T.pushEvent(ev, { event: "test-done", kind: "cpu-per-core", passed: true, errors: 0 })
  assert.equal(ev.length, 4)
  const next = T.pushEvent(ev, progress(0, "reference", { kind: "cpu" }))
  assert.equal(next.length, 1, "a line after the done line is a new test")
  const other = T.pushEvent([progress(5, "all cores")], progress(0, "reference", { kind: "cpu" }))
  assert.equal(other.length, 1, "a line of another kind is a new test")
})

test("pushEvent stays bounded over a long GPU run in mixed mode", () => {
  const gpuLine = (t, phase) => ({ event: "test-progress", kind: "gpu", t, mode: "mixed", phase, iterations: t * 4, errors: 0, gflops: phase === "compute" ? 9876.5 : null, vram_gbps: phase === "vram" ? 412.3 : null, adapter: "Intel Arc A580" })
  let ev = []
  for (let i = 0; i < 1000; i++) ev = T.pushEvent(ev, gpuLine(i * 5, i % 2 === 0 ? "compute" : "vram"))
  assert.equal(ev.length, 1, "a GPU run keeps only its latest line")
  assert.equal(ev[0].t, 4995)
  const c = { kind: "gpu", seconds: 6000, cores, tune: null }
  const v = T.testView(ev, c)
  assert.equal(v.phase, "vram")
  assert.equal(v.rate, "412 GB/s")
  assert.equal(v.pct, 83)
  assert.equal(v.left, 1005)
  assert.equal(v.running, true)
  ev = T.pushEvent(ev, { event: "test-done", kind: "gpu", passed: true, errors: 0, interrupted: false, recorded: true, seconds: 6000, detail: "9877 GFLOPS, 412 GB/s" })
  assert.equal(ev.length, 2)
  assert.equal(T.testView(ev, c).done.passed, true)
})

test("pushEvent replaces a repeated CPU phase wherever it was, and caps the list", () => {
  let ev = [progress(0, "reference"), progress(30, "all cores"), progress(40, "core 0"), progress(50, "core 1")]
  ev = T.pushEvent(ev, progress(60, "core 0"))
  assert.deepEqual(ev.map(e => e.phase), ["reference", "all cores", "core 1", "core 0"], "the latest line is last")
  assert.equal(ev[3].t, 60)
  const v = T.testView(ev, ctx)
  assert.equal(v.phase, "core 0")
  assert.equal(v.cores[1].state, "ok", "core 1's phase is over")
  for (let i = 0; i < 500; i++) ev = T.pushEvent(ev, progress(100 + i, "phase " + i))
  assert.equal(ev.length, T.MAX_EVENTS)
  assert.equal(ev[ev.length - 1].phase, "phase 499", "the oldest lines go, the latest stays")
})

test("testHistory lists every recorded result, newest first", () => {
  const st = {
    profiles: [
      { name: "stock", cpu_test: null, gpu_test: null },
      { name: "custom", cpu_test: { time: 100, seconds: 600.4, passed: true, errors: 0, detail: "avx512, 24000 blocks" },
        gpu_test: { time: 300, seconds: 120, passed: false, errors: 2, detail: "<b>7.2</b> TFLOPS" } },
      { name: "max", cpu_test: { time: 200, seconds: 41.9, passed: false, errors: 3, detail: "stopped before the end" }, gpu_test: null },
    ],
  }
  const h = T.testHistory(st)
  assert.deepEqual(h.map(r => [r.profile, r.kind, r.time]), [["custom", "gpu", 300], ["max", "cpu", 200], ["custom", "cpu", 100]])
  assert.equal(h[0].label, "custom · GPU 2 min")
  assert.equal(h[0].detail, "‹b›7.2‹/b› TFLOPS", "markup neutralised")
  assert.equal(h[0].passed, false)
  assert.equal(h[0].errors, 2)
  assert.equal(h[1].label, "max · CPU 42 s")
  assert.equal(h[2].label, "custom · CPU 10 min")
  assert.deepEqual(T.testHistory(null), [])
  assert.deepEqual(T.testHistory({ profiles: [{ name: "x" }] }), [])
})

test("formatting helpers", () => {
  assert.equal(T.fmtClock(48.6), "0:49")
  assert.equal(T.fmtClock(192), "3:12")
  assert.equal(T.fmtClock(3600), "1:00:00")
  assert.equal(T.fmtClock(null), "—")
  assert.equal(T.fmtLength(120), "2 min")
  assert.equal(T.fmtLength(3600), "1 h")
  assert.equal(T.fmtLength(41.9), "42 s")
  assert.equal(T.fmtLength(null), "")
  assert.equal(T.fmtCo(-15), "−15")
  assert.equal(T.fmtCo(0), "0")
  assert.deepEqual(T.LENGTHS.map(l => l.value), ["120", "600", "1800", "3600"])
  assert.deepEqual(T.KINDS, ["cpu", "cpu-per-core", "gpu", "mem"])
})

test("the Test page is wired into the rail", () => {
  const M = require("../Model.js")
  assert.equal(M.pageSource("test"), "pages/Test.qml")
})

test("tileStates overlays the live results on the core tiles", () => {
  const tiles = [{ core: 0, tier: "fast", co: -10, override: false, test: "pass" }, { core: 2, tier: "dense", co: -20, override: true, test: "pass" }]
  const v = { cores: [{ core: 0, state: "ok", errors: 0 }, { core: 2, state: "bad", errors: 3 }] }
  const out = T.tileStates(tiles, v)
  assert.deepEqual(out.map(t => [t.test, t.errors]), [["pass", 0], ["fail", 3]])
  assert.equal(out[1].co, -20, "the rest of the tile is kept")
  assert.deepEqual(T.tileStates(tiles, { cores: [{ core: 0, state: "run", errors: 0 }] }).map(t => t.test), ["run", null], "no result yet: no verdict")
  assert.deepEqual(T.tileStates(tiles, { cores: [] }).map(t => t.test), [null, null])
})

test("tileStates: the results-only grid's word per core, never the hollow ring", () => {
  const tiles = [{ core: 0, co: 0 }, { core: 1, co: -5 }, { core: 2, co: -10 }, { core: 3, co: -15 }]
  const v = { cores: [{ core: 0, state: "ok", errors: 0 }, { core: 1, state: "bad", errors: 3 }, { core: 2, state: "run", errors: 0 }, { core: 3, state: "idle", errors: 0 }] }
  assert.deepEqual(T.tileStates(tiles, v).map(t => t.verdictText), ["✓", "3 ✗", "testing", "pending"], "English defaults")
  const words = { pending: "wartet", testing: "läuft" }
  assert.deepEqual(T.tileStates(tiles, v, words).map(t => t.verdictText), ["✓", "3 ✗", "läuft", "wartet"], "the page's translations")
  assert.deepEqual(T.tileStates(tiles, { cores: [{ core: 1, state: "bad", errors: 0 }] }).map(t => t.verdictText), ["pending", "✗", "pending", "pending"], "a failure without a count is the glyph alone")
  for (const t of T.tileStates(tiles, v)) assert.ok(!t.verdictText.includes("○"), "○ is the never-kept mark, not a test state")
  const strings = require("../i18n/en.json")
  assert.equal(strings["test.core.pending"], "pending")
  assert.equal(strings["test.core.testing"], "testing")
})

test("fmtDetail spells the tester's ISA tag the vendor way, and labels a block count as a total", () => {
  assert.equal(T.fmtDetail("Avx512, 37878 blocks"), "AVX-512, 37878 blocks total")
  assert.equal(T.fmtDetail("avx512, 4800 blocks"), "AVX-512, 4800 blocks total")
  assert.equal(T.fmtDetail("avx2, 12 blocks"), "AVX2, 12 blocks total")
  assert.equal(T.fmtDetail("8889 GFLOPS, 417 GB/s"), "8889 GFLOPS, 417 GB/s")
  assert.equal(T.fmtDetail("<b>avx512</b>"), "‹b›AVX-512‹/b›", "neutralised like plain()")
  assert.equal(T.fmtDetail(null), "")
})

test("fmtAgo: a relative time from status.time", () => {
  assert.equal(T.fmtAgo(1000, 990), "just now")
  assert.equal(T.fmtAgo(1000, 1000 - 5 * 60), "5 min ago")
  assert.equal(T.fmtAgo(1000 + 7300, 1000), "2 h ago")
  assert.equal(T.fmtAgo(1000 + 3 * 86400 + 10, 1000), "3 d ago")
  assert.equal(T.fmtAgo(1000, 1200), "just now", "a clock ahead of the daemon does not go negative")
  assert.equal(T.fmtAgo(null, 1000), "")
  assert.equal(T.fmtAgo(1000, 0), "", "no time recorded")
})

test("testHistory carries a relative time and the spelled-out detail", () => {
  const st = { time: 1793939217, profiles: [
    { name: "co-test", cpu_test: { passed: true, errors: 0, seconds: 120.3, time: 1793937709, detail: "Avx512, 37878 blocks" }, gpu_test: null },
  ] }
  const h = T.testHistory(st)
  assert.equal(h.length, 1)
  assert.equal(h[0].detail, "AVX-512, 37878 blocks total")
  assert.equal(h[0].ago, "25 min ago")
  assert.equal(T.testHistory({ profiles: st.profiles })[0].ago, "", "no status time: no relative time")
})

test("isShort tags a run under 30 min", () => {
  assert.equal(T.SHORT_SECONDS, 1800)
  assert.equal(T.isShort(120.3), true)
  assert.equal(T.isShort(1799), true)
  assert.equal(T.isShort(1800), false)
  assert.equal(T.isShort(3600), false)
  assert.equal(T.isShort(null), false, "unknown length: no tag")
})

test("hasCo: any non-zero Curve Optimizer value, all-core or per-core", () => {
  assert.equal(T.hasCo(null), false)
  assert.equal(T.hasCo({ smu: { co_all: null, co_cores: {} } }), false)
  assert.equal(T.hasCo({ smu: { co_all: 0, co_cores: {} } }), false, "0 is stock")
  assert.equal(T.hasCo({ smu: { co_all: -5, co_cores: {} } }), true)
  assert.equal(T.hasCo({ smu: { co_all: null, co_cores: { "2": -20 } } }), true)
  assert.equal(T.hasCo({ smu: { co_all: null, co_cores: { "2": 0 } } }), false)
})

// The live daemon's co-test profile: CO −5, a 2 min CPU pass and a 1 min
// GPU pass, with stock untested beside it.
const resultsStatus = {
  time: 1793940488, active: "co-test",
  profiles: [
    { name: "stock", cpu_test: null, gpu_test: null, tune: { smu: { co_all: null, co_cores: {} } } },
    { name: "co-test", risky: true, tune: { smu: { co_all: -5, co_cores: {} } },
      cpu_test: { detail: "Avx512, 37878 blocks", errors: 0, passed: true, seconds: 120.337, time: 1793937709 },
      gpu_test: { detail: "8889 GFLOPS, 417 GB/s", errors: 0, passed: true, seconds: 60.06, time: 1793937787 } },
    { name: "max", risky: true, tune: { smu: { co_all: null, co_cores: {} } },
      cpu_test: { detail: "Avx512, 400 blocks", errors: 2, passed: false, seconds: 1800, time: 1793937000 }, gpu_test: null },
  ],
}

test("profileResults: the profile's CPU then GPU result, tagged short, with the CO hint on an all-core pass", () => {
  const r = T.profileResults(resultsStatus, "co-test")
  assert.deepEqual(r.map(x => [x.kind, x.passed, x.length, x.short, x.coHint, x.ago]), [
    ["cpu", true, "2 min", true, true, "46 min ago"],
    ["gpu", true, "1 min", true, false, "45 min ago"],
  ])
  assert.equal(r[0].detail, "AVX-512, 37878 blocks total")
  assert.equal(r[1].detail, "8889 GFLOPS, 417 GB/s")
  assert.deepEqual(T.profileResults(resultsStatus, "stock"), [], "untested")
  assert.deepEqual(T.profileResults(resultsStatus, "nope"), [])
  assert.deepEqual(T.profileResults(null, "stock"), [])
  const max = T.profileResults(resultsStatus, "max")
  assert.deepEqual(max.map(x => [x.kind, x.passed, x.errors, x.short, x.coHint]), [["cpu", false, 2, false, false]], "30 min is not short; a failure gets no CO hint")
  const noCo = T.profileResults({ time: 1, profiles: [{ name: "p", tune: null, cpu_test: { passed: true, seconds: 120, time: 1 } }] }, "p")
  assert.equal(noCo[0].coHint, false, "no Curve Optimizer: just the tag")
  assert.equal(noCo[0].short, true)
})

test("Results on a CO profile: an all-core pass says 'per-core untested' until a per-core run passed", () => {
  const [cpu, gpu] = T.profileResults(resultsStatus, "co-test")
  assert.deepEqual([cpu.cell, cpu.coUntested, cpu.coHint], ["2 min", true, true])
  assert.deepEqual([gpu.cell, gpu.coUntested, gpu.coHint], ["1 min", false, false], "a GPU run is just its length")
  const co = resultsStatus.profiles[1]
  const with_ = (p) => ({ ...resultsStatus, profiles: [{ ...co, ...p }] })
  // A long all-core pass is still per-core untested.
  assert.equal(T.profileResults(with_({ cpu_test: { ...co.cpu_test, seconds: 3600 } }), "co-test")[0].coHint, true)
  // The per-core pass: named, ✓ in okColor, no hint.
  const pc = { ...co.cpu_test, kind: "cpu-per-core", seconds: 1800 }
  const r = T.profileResults(with_({ cpu_test: pc }), "co-test")[0]
  assert.deepEqual([r.cell, r.coUntested, r.coHint], ["30 min", false, false])
  // Kept apart under a later all-core pass: the all-core cell is no longer dim.
  const apart = T.profileResults(with_({ cpu_per_core_test: { ...pc, time: 1 } }), "co-test")[0]
  assert.deepEqual([apart.cell, apart.coUntested, apart.coHint], ["2 min", false, false])
  // A failed per-core run kept apart: the all-core pass stays dim, no "untested" hint.
  const bad = T.profileResults(with_({ cpu_per_core_test: { ...pc, passed: false, time: 1 } }), "co-test")[0]
  assert.deepEqual([bad.coUntested, bad.coHint], [true, false])
  // Older records: a per-core run told by its peaks.
  assert.equal(T.isPerCoreRun({ peaks: { cpu_mhz_series: "cpu_mhz_max" } }), true)
  assert.equal(T.isPerCoreRun({ peaks: { cpu_mhz_series: "cpu_mhz" } }), false)
  assert.equal(T.isPerCoreRun({ kind: "cpu", peaks: { cores: [{ core: 1 }] } }), false, "the kind wins")
  // No CO: the plain length, never dim.
  const noCo = T.profileResults({ time: 1, profiles: [{ name: "p", tune: null, cpu_test: { passed: true, seconds: 120, time: 1 } }] }, "p")[0]
  assert.deepEqual([noCo.cell, noCo.coUntested], ["2 min", false])
  // The page wires it through resultCell: every pass its ✓, the limits as visible words.
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.match(page, /T\.resultCell\(result,/)
  assert.match(page, /t\("test\.results\.short"\)/)
  assert.deepEqual(T.resultCell(cpu, { coUntested: "per-core untested", percore: "Per-core untested: run the per-core test" }),
    { glyph: "✓", text: "2 min", note: "short · per-core untested", notes: ["short", "per-core untested"], tone: "ok", tip: "Per-core untested: run the per-core test" },
    "an all-core pass on a CO profile: ✓ as any pass, the words say why it is not enough")
  assert.deepEqual(T.resultCell(r), { glyph: "✓", text: "30 min", note: "", notes: [], tone: "ok", tip: "" })
  assert.equal(T.resultCell(T.profileResults(with_({ cpu_test: { ...co.cpu_test, seconds: 3600 } }), "co-test")[0]).note, "per-core untested",
    "a long all-core pass is still per-core untested")
})

test("profileVerdict: fail beats pass, nothing recorded is untested", () => {
  assert.equal(T.profileVerdict(resultsStatus, "co-test"), "pass")
  assert.equal(T.profileVerdict(resultsStatus, "max"), "fail")
  assert.equal(T.profileVerdict(resultsStatus, "stock"), "")
  assert.equal(T.profileVerdict(null, "stock"), "")
  const mixed = { profiles: [{ name: "m", cpu_test: { passed: true, seconds: 600 }, gpu_test: { passed: false, seconds: 600 } }] }
  assert.equal(T.profileVerdict(mixed, "m"), "fail")
})

test("verdictChip: the header chip's verdict and when the newest result was recorded", () => {
  assert.deepEqual(T.verdictChip(resultsStatus, "co-test"), { state: "pass", ago: "45 min ago" }, "the GPU result is the newer one")
  assert.deepEqual(T.verdictChip(resultsStatus, "max"), { state: "fail", ago: "58 min ago" })
  assert.deepEqual(T.verdictChip(resultsStatus, "stock"), { state: "", ago: "" })
  assert.deepEqual(T.verdictChip(null, "stock"), { state: "", ago: "" })
  assert.deepEqual(T.verdictChip({ profiles: resultsStatus.profiles }, "co-test"), { state: "pass", ago: "" }, "no status time: no relative time")
  // The header verdict is plain text: a word for untested (the hollow ring
  // is the Overview's never-kept mark), a glyph for a result.
  const strings = require("../i18n/en.json")
  assert.equal(strings["test.verdict.none"], "untested")
  assert.equal(strings["test.result.pass"], "✓ passed")
  assert.equal(strings["test.result.fail"], "✗ failed")
})

test("verdictLine: the header verdict names its profile, like the other pages' figures", () => {
  const strings = require("../i18n/en.json")
  const w = { pass: strings["test.result.pass"], fail: strings["test.result.fail"], none: strings["test.verdict.none"] }
  assert.deepEqual(T.verdictLine(resultsStatus, "stock", "Stock", w), { text: "Stock · untested", state: "" })
  assert.deepEqual(T.verdictLine(resultsStatus, "co-test", "co-test", w), { text: "co-test · ✓ passed 45 min ago", state: "pass" })
  assert.deepEqual(T.verdictLine(resultsStatus, "max", "Max", w), { text: "Max · ✗ failed", state: "fail" })
  assert.deepEqual(T.verdictLine({ profiles: resultsStatus.profiles }, "co-test", "co-test", w), { text: "co-test · ✓ passed", state: "pass" }, "no status time: no relative time")
  assert.deepEqual(T.verdictLine(null, "x", "", w), { text: "untested", state: "" })
  assert.equal(T.verdictLine(null, "x", "<b>", w).text, "‹b› · untested", "a user profile name is neutralised")
})

test("the default run: 30 min (not short), per core when the profile sets Curve Optimizer", () => {
  assert.equal(T.DEFAULT_SECONDS, 1800)
  assert.equal(T.isShort(T.DEFAULT_SECONDS), false, "the default run is not tagged short")
  assert.ok(T.LENGTHS.some(l => l.value === String(T.DEFAULT_SECONDS)), "the default is one of the picker's lengths")
  assert.equal(T.defaultKind(null), "cpu")
  assert.equal(T.defaultKind({ smu: { co_all: 0, co_cores: {} } }), "cpu")
  assert.equal(T.defaultKind({ smu: { co_all: -5, co_cores: {} } }), "cpu-per-core")
  assert.equal(T.defaultKind({ smu: { co_all: null, co_cores: { "2": -20 } } }), "cpu-per-core")
  assert.equal(T.defaultKind(resultsStatus.profiles[1].tune), "cpu-per-core", "the live co-test profile")
  const strings = require("../i18n/en.json")
  // The card says what the per-core test does, in one sentence.
  assert.match(strings["test.about.cpu-per-core"], /Curve Optimizer offset/)
  // An untested profile has no Last-result card at all (the header says
  // "untested"); the placeholder lines are gone.
  assert.equal(strings["test.last.none"], undefined)
  assert.equal(strings["test.last.none.cpu"], undefined)
  assert.equal(strings["test.last.none.gpu"], undefined)
  assert.equal(strings["test.grid.preview"], undefined)
})

test("the Test page: the run card proves, Results reads a verdict per profile (no History)", () => {
  const strings = require("../i18n/en.json")
  assert.equal(strings["test.profile"], "On %1")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.ok(/t\("test\.profile"\)\.arg\(page\.shownProfileLabel\)/.test(page), "the caption names the profile")
  // What a run does is the card's sentence, not a "?".
  assert.ok(/t\("test\.about\." \+ page\.kind\)/.test(page), "the picked test explains itself")
  assert.ok(!/InfoTip \{/.test(page) && !/SectionLabel/.test(page), "no '?' glyphs, no old headings")
  for (const k of T.KINDS) assert.ok(strings["test.about." + k], "test.about." + k)
  // Every control is still there, in reading order.
  const order = ["id: kindTabs", "id: stopButton", "id: lengthSeg", "id: actionButton", "id: setButton"]
  const at = order.map(k => page.indexOf(k))
  assert.ok(at.every(i => i > 0), "every control is on the page")
  assert.match(page, /id: traceChart/)
  // History repeated Results (a profile keeps one result per part): gone.
  assert.ok(!/historySection|test\.history/.test(page), "no History section")
  assert.equal(strings["test.history"], undefined)
  // "Run for" and Start share one row; Start is the page's one primary button.
  const runFor = page.indexOf('"test.runfor")'), seg = page.indexOf("id: lengthSeg"), start = page.indexOf("id: actionButton")
  assert.ok(runFor > 0 && runFor < seg && seg < start && page.slice(runFor, start).indexOf("Column {") < 0, "one row")
  assert.equal((page.match(/primary: true/g) || []).length, 1, "one primary button")
  assert.equal(strings["test.start"], "Start test")
  // The active Results row: no accent bar and no "active" word (the
  // header says "On Perf").
  assert.ok(!/accent bar a changed Section/.test(page))
  assert.ok(!/test\.results\.active/.test(page))
  assert.equal(strings["test.results.active"], undefined)
  // A part with no result reads "untested" in its own cell (R31), never "—".
  assert.ok(/untested: page\.strings\.t\("test\.results\.untested"\)/.test(page), "each empty cell says untested")
  assert.ok(!/visible: !resultRow\.untested/.test(page), "an untested row keeps both cells")
  // The trace's temperature turns urgent when hot, as on the CPU page.
  assert.match(page, /tempHot: String\(root\.urgent\)/)
  // Cards sit in the content column: nothing bleeds past it.
  assert.ok(!/wellBleed/.test(page), "the Test page's cards and tabs stay in the column")
  assert.ok(!/wellBleed/.test(require("fs").readFileSync(require("path").join(__dirname, "../components/OptimizeCard.qml"), "utf8")))
  // Every result cell clips to its column.
  assert.equal((page.match(/ResultCell \{[^}]*clip: true/g) || []).length, 2, "CPU and GPU: no memory column")
  // The per-core test goes by its length per core.
  assert.match(page, /core_seconds: Math\.round\(Number\(coreSeconds\)\)/)
  assert.match(page, /page\.perCore \? T\.CORE_LENGTHS : T\.LENGTHS/)
  // An opener may pick the test: root.pageArgs.kind through T.kindArg.
  assert.match(page, /property string pickedKind: T\.kindArg\(root\.pageArgs\)/)
})

test("kindArg: the opener's test kind", () => {
  assert.equal(T.kindArg({ kind: "percore" }), "cpu-per-core")
  assert.equal(T.kindArg({ kind: "per-core" }), "cpu-per-core")
  assert.equal(T.kindArg({ kind: "cpu-per-core" }), "cpu-per-core")
  assert.equal(T.kindArg({ kind: "CPU" }), "cpu")
  assert.equal(T.kindArg({ kind: "gpu" }), "gpu")
  assert.equal(T.kindArg({ kind: "nope" }), "")
  assert.equal(T.kindArg(null), "")
  assert.equal(T.kindArg({}), "")
})

test("resultsTable: a line per risky profile, tested or not, the active one first; safe ones only for a failure", () => {
  const rows = T.resultsTable(resultsStatus, "max")
  assert.deepEqual(rows.map(r => r.name), ["max", "co-test"])
  assert.equal(rows[0].active, true)
  assert.ok(rows[0].cpu && rows[0].cpu.passed === false && rows[0].cpu.errors === 2 && rows[0].gpu === null)
  assert.ok(rows[1].cpu && rows[1].gpu, "co-test has both")
  assert.equal(rows[1].ago, rows[1].gpu.time > rows[1].cpu.time ? rows[1].gpu.ago : rows[1].cpu.ago, "the newest result's age")
  assert.ok(rows.every(r => !("mem" in r)), "no memory column: its verdict is the machine's")
  const withMine = { ...resultsStatus, profiles: resultsStatus.profiles.concat([{ name: "mine", risky: true, tune: { smu: { fast_w: 95 } } }]) }
  const untested = T.resultsTable(withMine, "mine")
  assert.equal(untested[0].name, "mine", "the active risky profile is listed untested")
  assert.equal(untested[0].cpu, null)
  assert.equal(untested[0].gpu, null)
  const notActive = T.resultsTable(withMine, "max")
  assert.deepEqual(notActive.map(r => r.name), ["max", "co-test", "mine"], "an untested risky profile, not active: listed, after the tested ones")
  assert.deepEqual([notActive[2].cpu, notActive[2].gpu, notActive[2].ago], [null, null, ""], "its cells read untested, no age")
  // The live case: Perf active (safe), co-test tested, Max untested: both risky ones listed.
  const live = { time: 1000, profiles: [{ name: "performance", risky: false, tune: {} }, { name: "max", risky: true, tune: { smu: { fast_w: 120 } } },
    { name: "co-test", risky: true, tune: { smu: { co_all: -5 } }, cpu_test: { passed: true, seconds: 120, time: 900 } }] }
  assert.deepEqual(T.resultsTable(live, "performance").map(r => r.name), ["co-test", "max"], "Max listed, untested")
  // A safe profile carries no test words: not listed, active or tested, unless a run on it failed.
  const pass = { passed: true, errors: 0, seconds: 1800, time: 1793937900 }
  const safe = { ...resultsStatus, profiles: resultsStatus.profiles.concat([{ name: "eco", risky: false, tune: {} }, { name: "performance", risky: false, tune: {}, cpu_test: pass }]) }
  assert.ok(!T.resultsTable(safe, "eco").some(r => r.name === "eco"), "a safe active profile: not listed")
  assert.ok(!T.resultsTable(safe, "max").some(r => r.name === "performance"), "a safe profile's pass: not listed")
  const bad = { ...resultsStatus, profiles: [{ name: "performance", risky: false, tune: {}, cpu_test: { ...pass, passed: false, errors: 1 } }] }
  assert.deepEqual(T.resultsTable(bad, "max").map(r => r.name), ["performance"], "a failure is a fault: listed")
  assert.ok(!T.resultsTable(resultsStatus, "stock").some(r => r.name === "stock"), "Stock is safe: never listed untested")
  assert.deepEqual(T.resultsTable(null, "max"), [])
})

test("traceBands: a hot run's temperature turns urgent (tempHot flows from the chart series)", () => {
  const M = require("../Model.js")
  const colors = { clock: "#data", temp: "#dim", tempHot: "#urgent", power: "#dim" }
  const st = (temp) => ({ cpu: { model: "AMD Ryzen 5 8500G", reading: { temp }, knobs: { max_mhz: 5000 } },
    smu: { limits: { tctl_c: 95, fast_w: 88 } },
    history: { t: [1, 2, 3], series: { cpu_mhz: [4000, 4100, 4200], cpu_temp: [temp - 2, temp - 1, temp], cpu_ppt_w: [80, 82, 84] } } })
  const tempOf = (s) => T.traceBands(M.cpuChartSeries(s, null, colors, {}), false, { clock: colors.clock }).find(b => b.key === "temp")
  assert.equal(tempOf(st(60)).color, "#dim", "cool: neutral")
  assert.equal(tempOf(st(94)).color, "#urgent", "within 5 °C of Tctl: urgent")
  // The page passes only the clock's colour; an old caller's temp colour no longer overrides.
  const hot = M.cpuChartSeries(st(94), null, colors, {})
  assert.equal(T.traceBands(hot, false, { temp: "#dim", clock: "#data" }).find(b => b.key === "temp").color, "#urgent")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  assert.ok(!/traceBands\([^)]*temp:/.test(page), "the Test page leaves the temperature's colour to the series")
})

test("doneHeadline: an ended run in the Results' verdict form", () => {
  const strings = require("../i18n/en.json")
  const words = {
    errors: n => (n === 1 ? strings["test.errors"].one : strings["test.errors"].other),
    unrecorded: strings["test.unrecorded"], stopped: strings["test.done.stopped"]
  }
  assert.deepEqual(T.doneHeadline({ passed: true, errors: 0, interrupted: false, recorded: true }, 1800, 1801, words),
    { state: "pass", glyph: "✓", text: "30 min", short: "", errors: "", note: "" })
  assert.deepEqual(T.doneHeadline({ passed: false, errors: 3, interrupted: false, recorded: true }, 1800, 130, words),
    { state: "fail", glyph: "✗", text: "2 min", short: "", errors: "3 errors", note: "" })
  assert.deepEqual(T.doneHeadline({ passed: false, errors: 0, interrupted: true, recorded: false }, 1800, 70, words),
    { state: "stopped", glyph: "", text: "Stopped at 1:10", short: "", errors: "", note: "not recorded" })
  assert.equal(T.doneHeadline({ passed: false, errors: 0, interrupted: true, recorded: true }, 1800, null, words).text, "Stopped")
  assert.equal(T.doneHeadline({ passed: true, errors: 0, interrupted: false, recorded: true }, null, 95, words).text, "2 min", "a CLI run: how long it ran")
  assert.equal(T.doneHeadline(null, 1800, 0, words).state, "")
  assert.equal(T.historySummary, undefined, "the History summary went with History")
})

test("testHistory carries the short flag (the Last-result card tags it; history rows say the length in the label)", () => {
  const h = T.testHistory(resultsStatus)
  assert.deepEqual(h.map(r => [r.profile, r.kind, r.short]), [["co-test", "gpu", true], ["co-test", "cpu", true], ["max", "cpu", false]])
  assert.equal(h[1].label, "co-test · CPU 2 min")
  const strings = require("../i18n/en.json")
  assert.equal(strings["test.short.word"], undefined, "the Results cell says 'short'; the last-run line no longer repeats it")
  assert.equal(T.fmtLength(T.SHORT_SECONDS), "30 min")
})

test("perCoreSeconds splits the length over the cores, never under the minimum", () => {
  assert.equal(T.perCoreSeconds(600, 6), 100)
  assert.equal(T.perCoreSeconds(120, 6), 20)
  assert.equal(T.perCoreSeconds(30, 6), T.MIN_CORE_SECONDS)
  assert.equal(T.perCoreSeconds(600, 0), 600, "no cores known: one phase")
  assert.equal(T.perCoreSeconds(null, 6), null)
  assert.equal(T.totalSeconds("cpu-per-core", 600, 6), 600 + 6 * T.perCoreSeconds(600, 6), "the total is built from the same split")
  assert.equal(T.fmtSpan(T.totalSeconds("cpu-per-core", 600, 6)), "20 min")
  assert.equal(T.fmtSpan(T.perCoreSeconds(600, 6)), "100 s")
  assert.equal(T.fmtSpan(T.totalSeconds("cpu-per-core", 3600, 6)), "2 h")
  assert.equal(T.fmtSpan(T.perCoreSeconds(3600, 6)), "10 min")
  assert.equal(T.fmtSpan(T.perCoreSeconds(120, 6)), "20 s")
  assert.equal(T.fmtSpan(null), "")
})

test("phaseMarks: per-core runs cut the bar at each phase and tint the current one", () => {
  // 120 s all-core, then 6 cores × 20 s: 240 s in all.
  const m = T.phaseMarks("cpu-per-core", 120, [0, 1, 2, 3, 4, 5], 130, "")
  assert.deepEqual(m.ticks, [0.5, 140 / 240, 160 / 240, 180 / 240, 200 / 240, 220 / 240])
  assert.deepEqual(m.current, { from: 0.5, to: 140 / 240 })
  // The phase the events name wins over the clock.
  assert.deepEqual(T.phaseMarks("cpu-per-core", 120, [0, 1, 2, 3, 4, 5], 130, "core 2").current, { from: 160 / 240, to: 180 / 240 })
  assert.deepEqual(T.phaseMarks("cpu-per-core", 120, [0, 1, 2, 3, 4, 5], 130, "all cores").current, { from: 0, to: 0.5 })
  // Past the end, nothing is current; other kinds have one phase.
  assert.equal(T.phaseMarks("cpu-per-core", 120, [0, 1], 999, "").current, null)
  assert.deepEqual(T.phaseMarks("cpu", 120, [0, 1], 10, ""), { ticks: [], current: null })
  assert.deepEqual(T.phaseMarks("cpu-per-core", null, [0, 1], 10, ""), { ticks: [], current: null })
  // With the daemon's per-core length: 120 s warm-up, then 2 × 600 s.
  const k = T.phaseMarks("cpu-per-core", 120, [0, 1], 800, "", 600)
  assert.deepEqual(k.ticks, [120 / 1320, 720 / 1320])
  assert.deepEqual(k.current, { from: 720 / 1320, to: 1 })
})

test("logErrors / errorShares: an error's time is the line whose count rose", () => {
  let log = T.logErrors(null, { event: "test-progress", t: 5, errors: 0 })
  assert.deepEqual(log, { errors: 0, times: [], marks: [], cores: {} })
  log = T.logErrors(log, { event: "test-progress", t: 40, errors: 1 })
  log = T.logErrors(log, { event: "test-progress", t: 41, errors: 1 })
  log = T.logErrors(log, { event: "test-progress", t: 90, errors: 3 })
  assert.deepEqual([log.errors, log.times], [3, [40, 90]])
  assert.deepEqual(log.marks, [{ t: 40, core: null, temp: null }, { t: 90, core: null, temp: null }])
  // Not a progress line: unchanged.
  assert.equal(T.logErrors(log, { event: "test-done", errors: 3 }), log)
  // A count that drops is a new run.
  assert.deepEqual(T.logErrors(log, { event: "test-progress", t: 2, errors: 0 }), { errors: 0, times: [], marks: [], cores: {} })
  // The first line the page sees (opened mid-run): errors already counted
  // have no known time.
  assert.deepEqual(T.logErrors(null, { event: "test-progress", t: 300, errors: 2 }), { errors: 2, times: [], marks: [], cores: {} })
  assert.deepEqual(T.errorShares([40, 90, 500], 200), [0.2, 0.45, 1])
  // A run starts on an empty list, after a verdict, or with another kind;
  // a later line of the same phase (which pushEvent folds into one) does not.
  const line = { event: "test-progress", kind: "cpu", phase: "all cores", t: 1, errors: 0 }
  assert.equal(T.startsRun([], line), true)
  assert.equal(T.startsRun([line], { ...line, t: 40, errors: 1 }), false)
  assert.equal(T.startsRun([line, { event: "test-done", kind: "cpu" }], line), true)
  assert.equal(T.startsRun([line], { ...line, kind: "gpu" }), true)
  assert.deepEqual(T.errorShares([40], null), [])
})

test("testView: elapsed and the planned total for the bar's ends", () => {
  const v = T.testView([{ event: "test-progress", kind: "cpu", phase: "all cores", t: 30 }], { kind: "cpu", seconds: 120, cores: [], running: true })
  assert.equal(v.elapsed, 30)
  assert.equal(v.total, 120)
  assert.equal(v.left, 90)
  assert.equal(T.testView([], { kind: "cpu", seconds: null, cores: [], running: true }).total, null)
})

test("traceBands: two bands, temperature and clock, floored so throttling shows; power is text", () => {
  const s = [{ key: "clock", min: 0, max: 5800, limitAt: 5273, color: "#c", extra: { color: "#c", values: [] } },
    { key: "temp", min: 0, max: 100, limitAt: 95, color: "#hot" }, { key: "power", values: [80, 84.4, NaN] }]
  const b = T.traceBands(s, false, { temp: "#neutral", clock: "#data" })
  assert.deepEqual(b.map(x => x.key), ["temp", "clock"], "no power band")
  assert.equal(b[0].min, T.TRACE_TEMP_FLOOR_C)
  assert.equal(T.TRACE_TEMP_FLOOR_C, 30)
  assert.equal(b[0].max, 100)
  assert.equal(b[0].color, "#hot", "the series' own colour: tempHot near the limit is never overridden")
  // Lines only, and each tag states its floor.
  assert.deepEqual(b.map(x => x.fill), [false, false], "no fill on the bands")
  assert.equal(b[0].label, "from 30 °C", "no label of its own: the floor alone")
  assert.equal(b[1].label, "from 2600 MHz")
  const named = T.traceBands([{ key: "temp", label: "Temp", min: 0, max: 100, fill: true }, { key: "clock", label: "Clock · avg", min: 0, max: 5800, limitAt: 5273, fill: true }], false, null, "from %1")
  assert.deepEqual(named.map(x => x.label), ["Temp from 30 °C", "Clock · avg from 2600 MHz"])
  assert.deepEqual(named.map(x => x.fill), [false, false])
  assert.equal(T.traceBands([{ key: "temp", label: "Temp", min: 0, max: 20 }])[0].label, "Temp", "a floor not raised is not said")
  assert.equal(b[1].min, 2600, "the clock from half its ceiling, to the 100 MHz")
  assert.equal(b[1].color, "#data")
  assert.equal(b[1].extra.color, "#data")
  assert.equal(s[0].min, 0, "the source series are left alone")
  assert.equal(s[0].extra.color, "#c")
  assert.deepEqual(T.traceBands(s, true).map(x => x.key), ["temp", "clock"], "a GPU run: the same two")
  assert.equal(T.traceBands([{ key: "clock", min: 0, max: 2400 }])[0].min, 1200, "no ceiling: half the scale top")
  assert.equal(T.traceBands([{ key: "temp", min: 0, max: 20 }])[0].min, 0, "a scale under the floor keeps its own")
  assert.deepEqual(T.traceBands(null), [])
  assert.equal(T.tracePower(s), "84 W", "the newest finite sample")
  assert.equal(T.tracePower([{ key: "power", values: [] }]), "")
  assert.equal(T.tracePower(null), "")
})

test("logErrors / errorTips: each error tick says when, and the core and temperature when known", () => {
  const line = (t, errors, cores, phase) => ({ event: "test-progress", kind: "cpu-per-core", phase: phase || "all cores", t, errors, cores })
  let log = T.logErrors(null, line(5, 0, [{ core: 0, errors: 0 }, { core: 3, errors: 0 }]))
  assert.deepEqual(log.cores, { 0: 0, 3: 0 })
  // Core 3's own count rose: the error is its.
  log = T.logErrors(log, line(72, 1, [{ core: 0, errors: 0 }, { core: 3, errors: 1 }]), 84.4)
  assert.deepEqual(log.marks, [{ t: 72, core: 3, temp: 84 }])
  // No per-core counts: the phase's core.
  log = T.logErrors(log, line(200, 2, null, "core 5"))
  assert.deepEqual(log.marks[1], { t: 200, core: 5, temp: null })
  assert.deepEqual(T.errorTips(log.marks, "error at %1"), ["error at 1:12 · core 3 · 84 °C", "error at 3:20 · core 5"])
  // A GPU run: only the time.
  assert.deepEqual(T.errorTips([{ t: 30, core: null, temp: null }]), ["error at 0:30"])
  assert.deepEqual(T.errorTips(null), [])
  assert.equal(require("../i18n/en.json")["test.error.at"], "error at %1")
})

test("tileStates: the core a per-core phase runs shows its clock under the load", () => {
  const tiles = [{ core: 0, co: 0, mhz: 5100.4 }, { core: 1, co: 0, mhz: 2400 }, { core: 2, co: 0, mhz: null }]
  const v = { core: 0, cores: [{ core: 0, state: "run", errors: 0 }, { core: 1, state: "ok", errors: 0 }, { core: 2, state: "idle", errors: 0 }] }
  assert.deepEqual(T.tileStates(tiles, v).map(t => t.verdictSub), ["5100 MHz", "", ""])
  // The all-core phase runs every core: no one clock to single out.
  const all = { core: null, cores: [{ core: 0, state: "run", errors: 0 }, { core: 1, state: "run", errors: 0 }] }
  assert.deepEqual(T.tileStates(tiles, all).map(t => t.verdictSub), ["", "", ""])
  // The running core without a clock reading: nothing.
  assert.equal(T.tileStates(tiles, { core: 2, cores: [{ core: 2, state: "run", errors: 0 }] })[2].verdictSub, "")
})

// ---- round 11: peaks, crashes, copy ------------------------------------------

test("peaksLine: what the hardware did during a run, clock stretching visible", () => {
  assert.equal(T.peaksLine({ cpu_temp: 88.4, cpu_w: 112.2, cpu_mhz_avg: 4712, cpu_mhz_min: 4380, samples: 120 }, "cpu"),
    "peak 88 °C · 112 W · avg 4712 MHz (min 4380)")
  assert.equal(T.peaksLine({ gpu_temp: 82, gpu_w: 150.3, gpu_mhz_avg: 2200, samples: 60 }, "gpu"), "peak 82 °C · 150 W · avg 2200 MHz")
  // Keys may be missing.
  assert.equal(T.peaksLine({ cpu_mhz_avg: 4700, samples: 3 }, "cpu"), "avg 4700 MHz")
  assert.equal(T.peaksLine({ cpu_temp: 91.5, samples: 3 }, "cpu"), "peak 92 °C")
  assert.equal(T.peaksLine({ cpu_mhz_min: 4380 }, "cpu"), "min 4380 MHz")
  // A GPU run's line ignores CPU keys and the other way round.
  assert.equal(T.peaksLine({ cpu_temp: 90 }, "gpu"), "")
  assert.equal(T.peaksLine(null, "cpu"), "")
  assert.equal(T.peaksLine(undefined, "gpu"), "")
})

test("peaksLine: a per-core run names its clock the busiest core's; tiers each get their own", () => {
  assert.equal(T.peaksLine({ cpu_temp: 88, cpu_mhz_avg: 5150, cpu_mhz_min: 4980, cpu_mhz_series: "cpu_mhz_max" }, "cpu"),
    "peak 88 °C · busiest core avg 5150 MHz (min 4980)")
  assert.equal(T.peaksLine({ cpu_mhz_avg: 4700, cpu_mhz_series: "cpu_mhz" }, "cpu"), "avg 4700 MHz", "the all-core mean says plain avg")
  const tiers = { fast: { mhz_avg: 5040.2, mhz_min: 4980 }, dense: { mhz_avg: 3720, mhz_min: 3690.4 } }
  assert.equal(T.peaksLine({ cpu_temp: 90, cpu_w: 88, cpu_mhz_avg: 4100, tiers }, "cpu"),
    "peak 90 °C · 88 W · Zen 4 avg 5040 (min 4980) · Zen 4c avg 3720 (min 3690) MHz")
  assert.equal(T.tierClocks({ dense: { mhz_avg: 3720 }, fast: { mhz_avg: 5040 } }), "Zen 4 avg 5040 · Zen 4c avg 3720 MHz", "Zen 4 first")
  // One tier, or junk: the plain average stands.
  assert.equal(T.peaksLine({ cpu_mhz_avg: 4700, tiers: { fast: { mhz_avg: 4700 } } }, "cpu"), "avg 4700 MHz")
  assert.equal(T.peaksLine({ cpu_mhz_avg: 4700, tiers: "x" }, "cpu"), "avg 4700 MHz")
  assert.equal(T.peaksLine({ cpu_mhz_avg: 4700, tiers: { fast: null, dense: { mhz_avg: 0 } } }, "cpu"), "avg 4700 MHz")
  // A GPU run ignores both.
  assert.equal(T.peaksLine({ gpu_mhz_avg: 2200, tiers, cpu_mhz_series: "cpu_mhz_max" }, "gpu"), "avg 2200 MHz")
})

test("peaksParts / resultLines: a long tier line breaks between figures, never inside one", () => {
  const tiers = { fast: { mhz_avg: 5040, mhz_min: 4980 }, dense: { mhz_avg: 3720, mhz_min: 3690 } }
  const p = T.peaksParts({ cpu_temp: 92, cpu_w: 88, tiers }, "cpu")
  assert.deepEqual(p, { peak: "peak 92 °C · 88 W", clock: "Zen 4 avg 5040 (min 4980) · Zen 4c avg 3720 (min 3690) MHz" })
  assert.deepEqual(T.peaksParts(null, "cpu"), { peak: "", clock: "" })
  const chars = s => s.length
  const detail = "AVX-512, 98000 blocks total"
  // Room for everything: one line.
  assert.deepEqual(T.resultLines(detail, p.peak, p.clock, chars, 200), [detail + " · " + p.peak + " · " + p.clock])
  // ~76 characters (the history's width at caption size): detail and peaks, then the tiers.
  assert.deepEqual(T.resultLines(detail, p.peak, p.clock, chars, 76), [detail + " · " + p.peak, p.clock])
  // Narrower: each on its own line.
  assert.deepEqual(T.resultLines(detail, p.peak, p.clock, chars, 30), [detail, p.peak, p.clock])
  // Missing parts drop out.
  assert.deepEqual(T.resultLines("", p.peak, "", chars, 76), [p.peak])
  assert.deepEqual(T.resultLines(detail, "", "", chars, 76), [detail])
  assert.deepEqual(T.resultLines("", "", "", chars, 76), [])
})

test("listOf: arrays and the sequence objects a Repeater's modelData hands back", () => {
  assert.deepEqual(T.listOf([1, 2]), [1, 2])
  assert.deepEqual(T.listOf({ length: 2, 0: "a", 1: "b" }), ["a", "b"])
  assert.deepEqual(T.listOf("ab"), [])
  assert.deepEqual(T.listOf(null), [])
  const seq = { length: 1, 0: { core: 0, mhz_avg: 5100 } }
  assert.equal(T.resultCoreTiles([{ core: 0 }], { passed: true, peaks: { cores: seq } })[0].verdictText, "5100 MHz")
})

test("resultCoreTiles: a recorded per-core run puts each core's clock and error count on its tile", () => {
  const tiles = [{ core: 0, tier: "fast", co: -10 }, { core: 1, tier: "dense", co: 0 }, { core: 2, tier: "dense", co: 0 }]
  const peaks = { cpu_mhz_series: "cpu_mhz_max", cores: [{ core: 0, mhz_avg: 5120.4, mhz_min: 5000 }, { core: 1, mhz_avg: 3710 }] }
  // A clean pass: 0 err on every tested core; an untested one says so.
  const clean = T.resultCoreTiles(tiles, { passed: true, errors: 0, peaks })
  assert.deepEqual(clean.map(t => [t.verdictText, t.verdictSub, t.test]),
    [["5120 MHz", "0 err", "pass"], ["3710 MHz", "0 err", "pass"], ["—", "", null]])
  assert.equal(clean[0].co, -10, "the tile keeps its offset and tier")
  // A failure with per-core counts (a daemon that keeps them): the core that failed.
  const counted = T.resultCoreTiles(tiles, { passed: false, errors: 3, peaks, cores: [{ core: 0, errors: 3 }, { core: 1, errors: 0 }] })
  assert.deepEqual(counted.map(t => [t.verdictSub, t.test, t.errors]), [["3 err", "fail", 3], ["0 err", "pass", 0], ["", null, 0]])
  // A failure without them: clocks only, no verdict per core.
  const unknown = T.resultCoreTiles(tiles, { passed: false, errors: 3, peaks })
  assert.deepEqual(unknown.map(t => [t.verdictText, t.verdictSub, t.test]), [["5120 MHz", "", null], ["3710 MHz", "", null], ["—", "", null]])
  // An all-core run or an older daemon: no grid.
  assert.deepEqual(T.resultCoreTiles(tiles, { passed: true, peaks: { cpu_mhz_avg: 4700 } }), [])
  assert.deepEqual(T.resultCoreTiles(tiles, null), [])
})

test("results carry their peaks line; a result recorded without peaks has none", () => {
  const st = { time: 1000, profiles: [{ name: "p", tune: null,
    cpu_test: { passed: true, seconds: 1800, time: 900, errors: 0, peaks: { cpu_temp: 88, cpu_w: 112, cpu_mhz_avg: 4710, cpu_mhz_min: 4380 } },
    gpu_test: { passed: true, seconds: 600, time: 950, errors: 0 } }] }
  const r = T.profileResults(st, "p")
  assert.equal(r[0].peaks, "peak 88 °C · 112 W · avg 4710 MHz (min 4380)")
  assert.equal(r[1].peaks, "")
  const h = T.testHistory(st)
  assert.deepEqual(h.map(x => [x.kind, x.peaks !== ""]), [["gpu", false], ["cpu", true]])
})

test("profileCrashes: boots that went down with the profile live", () => {
  const st = { profiles: [{ name: "max", crashes: 2 }, { name: "stock", crashes: 0 }, { name: "x" }] }
  assert.equal(T.profileCrashes(st, "max"), 2)
  assert.equal(T.profileCrashes(st, "stock"), 0)
  assert.equal(T.profileCrashes(st, "x"), 0)
  assert.equal(T.profileCrashes(st, "gone"), 0)
  assert.equal(T.profileCrashes(null, "max"), 0)
  const strings = require("../i18n/en.json")
  assert.equal(strings["test.crashes"].replace("%1", 2), "crashed 2× at boot")
})

test("round 11 Test copy: the suggestion names the core like the stage bar; a running length says so", () => {
  const strings = require("../i18n/en.json")
  const M = require("../Model.js")
  const s = strings["test.suggest"].replace("%1", 3).replace("%2", 4).replace("%3", "−20").replace("%4", "−15")
  assert.equal(s, "Core 3 made 4 computation errors at −20 → suggest −15")
  assert.ok(M.stagedLabel("smu.co_cores.3", -15).indexOf("Core 3") === 0, "the stage bar's name for it")
  assert.equal(strings["test.wait"], "Profile changes wait until the test ends")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Test.qml"), "utf8")
  for (const m of page.matchAll(/strings\.tn?\("([a-z0-9_.-]+)"[),]/g)) assert.ok(m[1] in strings, "en.json has " + m[1])
})
