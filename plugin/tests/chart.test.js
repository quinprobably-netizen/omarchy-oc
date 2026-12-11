require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const C = require("../lib/chart.js")

test("scaleOf: fixed bounds win, then the chart's, then the data's real min and max", () => {
  assert.deepEqual(C.scaleOf({ values: [5, 1, 9], min: 0, max: 100 }, null, null), { lo: 0, hi: 100 })
  assert.deepEqual(C.scaleOf({ values: [5, 1, 9] }, 0, 50), { lo: 0, hi: 50 })
  assert.deepEqual(C.scaleOf({ values: [5, 1, 9] }, null, null), { lo: 1, hi: 9 })
  // One bound given: the other comes from the data.
  assert.deepEqual(C.scaleOf({ values: [5, 1, 9], min: 0 }, null, null), { lo: 0, hi: 9 })
  assert.deepEqual(C.scaleOf({ values: [5, 1, 9] }, null, 20), { lo: 1, hi: 20 })
  // Gaps are skipped; a first finite sample does not freeze the bound.
  assert.deepEqual(C.scaleOf({ values: [NaN, 5, 1, 9, null, "7"] }, null, null), { lo: 1, hi: 9 })
})

test("scaleOf: flat data gets a band, nothing finite gives null", () => {
  assert.deepEqual(C.scaleOf({ values: [4, 4, 4] }, null, null), { lo: 3, hi: 5 })
  assert.equal(C.scaleOf({ values: [NaN, null] }, null, null), null)
  assert.equal(C.scaleOf({ values: [] }, null, null), null)
  assert.deepEqual(C.scaleOf({ values: [] }, 0, 100), { lo: 0, hi: 100 })
  assert.deepEqual(C.scaleOf({ values: [] }, "0", "100"), { lo: 0, hi: 100 })
})

test("segments: unbroken runs, short ones marked as dots", () => {
  // Two runs of two around a gap, with minRun 4: both are dots, never slats.
  assert.deepEqual(C.segments([1, 2, NaN, 3, 4], 4), [
    { start: 0, end: 1, dots: true }, { start: 3, end: 4, dots: true },
  ])
  // A run of four is a line; a lone sample stays a dot.
  assert.deepEqual(C.segments([NaN, 1, 2, 3, 4, null, 9, "", 5], 4), [
    { start: 1, end: 4, dots: false }, { start: 6, end: 6, dots: true }, { start: 8, end: 8, dots: true },
  ])
  // minRun 1 (or nothing) never dots; zeros count as samples.
  assert.deepEqual(C.segments([0, 0, NaN, 7], 1), [{ start: 0, end: 1, dots: false }, { start: 3, end: 3, dots: false }])
  assert.deepEqual(C.segments([5], undefined), [{ start: 0, end: 0, dots: false }])
  assert.deepEqual(C.segments([NaN, NaN], 4), [])
  assert.deepEqual(C.segments([], 4), [])
  assert.deepEqual(C.segments(null, 4), [])
})

test("sampleCount: the longest series sets the time axis", () => {
  assert.equal(C.sampleCount([{ values: [1, 2] }, { values: [1, 2, 3] }, {}]), 3)
  assert.equal(C.sampleCount([]), 0)
  assert.equal(C.sampleCount(null), 0)
})

test("bridge: gaps of at most maxGap between finite samples carry the previous value", () => {
  // One dropped reading in a run: filled with the value before it.
  assert.deepEqual(C.bridge([1, 2, NaN, 4, 5], 2), [1, 2, 2, 4, 5])
  assert.deepEqual(C.bridge([1, null, "", 4], 2), [1, 1, 1, 4])
  // Three missing is longer than maxGap 2: the gap stays.
  assert.deepEqual(C.bridge([1, NaN, NaN, NaN, 5], 2), [1, NaN, NaN, NaN, 5])
  // Leading and trailing gaps are never bridged (nothing to carry / to reach).
  assert.deepEqual(C.bridge([NaN, 1, 2, NaN], 2), [NaN, 1, 2, NaN])
  // maxGap 0 or nothing changes nothing; the input is not mutated.
  const src = [1, NaN, 3]
  assert.deepEqual(C.bridge(src, 0), [1, NaN, 3])
  assert.deepEqual(C.bridge(src, undefined), [1, NaN, 3])
  assert.deepEqual(C.bridge(src, 1), [1, 1, 3])
  assert.deepEqual(src, [1, NaN, 3])
  assert.deepEqual(C.bridge(null, 2), [])
})

test("segments with maxGap: a sparse-by-one line is one run, genuinely sparse data stays dots", () => {
  // gpu_w with 1-sample holes every few samples: without bridging every
  // run is shorter than minRun and the line is stipple.
  const holey = [40, 41, NaN, 42, 43, NaN, 44, 45, NaN, 46]
  assert.deepEqual(C.segments(holey, 4), [
    { start: 0, end: 1, dots: true }, { start: 3, end: 4, dots: true },
    { start: 6, end: 7, dots: true }, { start: 9, end: 9, dots: true },
  ])
  assert.deepEqual(C.segments(holey, 4, 2), [{ start: 0, end: 9, dots: false }])
  // Lone samples five apart are still dots: the gaps are too long to bridge.
  assert.deepEqual(C.segments([1, NaN, NaN, NaN, NaN, 2, NaN, NaN, NaN, NaN, 3], 4, 2), [
    { start: 0, end: 0, dots: true }, { start: 5, end: 5, dots: true }, { start: 10, end: 10, dots: true },
  ])
})

test("bandY: the scale's low end at the band's bottom pad, the high end at its top pad, clamped", () => {
  const sc = { lo: 0, hi: 100 }
  assert.equal(C.bandY(0, sc, 40, 30, 12, 3), 67)
  assert.equal(C.bandY(100, sc, 40, 30, 12, 3), 52)
  assert.equal(C.bandY(50, sc, 40, 30, 12, 3), 59.5)
  assert.equal(C.bandY(250, sc, 40, 30, 12, 3), 52)
  assert.equal(C.bandY(-5, sc, 40, 30, 12, 3), 67)
  // A degenerate scale sits on the floor rather than dividing by zero.
  assert.equal(C.bandY(5, { lo: 5, hi: 5 }, 0, 30, 0, 0), 30)
})

test("limitY: the limit line at limitAt on the band's scale, at the top for a bare label, nowhere otherwise", () => {
  const sc = { lo: 0, hi: 100 }
  // The same frame as bandY: 90 of 0..100 in a 30 px band under a 40 px top.
  assert.equal(C.limitY({ limitAt: 90, limit: "90 °C" }, sc, 40, 30, 2, 3), C.bandY(90, sc, 40, 30, 2, 3))
  assert.equal(C.limitY({ limitAt: "90" }, sc, 40, 30, 2, 3), C.bandY(90, sc, 40, 30, 2, 3))
  // A label with no value marks the scale top (the old "PL1 at the edge").
  assert.equal(C.limitY({ limit: "PL1" }, sc, 40, 30, 2, 3), 42)
  assert.equal(C.limitY({ limit: "PL1", limitAt: null }, sc, 40, 30, 2, 3), 42)
  // Nothing claimed, or no scale to draw on.
  assert.equal(C.limitY({ limit: "" }, sc, 40, 30, 2, 3), null)
  assert.equal(C.limitY({}, sc, 40, 30, 2, 3), null)
  assert.equal(C.limitY({ limitAt: 90 }, null, 40, 30, 2, 3), null)
  assert.equal(C.limitY(null, sc, 40, 30, 2, 3), null)
})

test("lastFinite: the latest real sample, skipping trailing gaps", () => {
  assert.equal(C.lastFinite([1, 2, NaN, "7", null]), 7)
  assert.equal(C.lastFinite([0]), 0)
  assert.equal(C.lastFinite([NaN, null]), null)
  assert.equal(C.lastFinite([]), null)
  assert.equal(C.lastFinite(null), null)
})

test("bands: n equal strips with a separator gap between them, filling the height", () => {
  assert.deepEqual(C.bands(3, 110, 1), [{ top: 0, height: 36 }, { top: 37, height: 36 }, { top: 74, height: 36 }])
  assert.deepEqual(C.bands(3, 112, 1), [{ top: 0, height: 37 }, { top: 38, height: 36 }, { top: 75, height: 37 }])
  assert.deepEqual(C.bands(1, 50, 1), [{ top: 0, height: 50 }])
  assert.deepEqual(C.bands(0, 50, 1), [])
  assert.deepEqual(C.bands(2, 21, 1), [{ top: 0, height: 10 }, { top: 11, height: 10 }])
  // An empty weight list is the equal split.
  assert.deepEqual(C.bands(3, 110, 1, []), C.bands(3, 110, 1))
})

test("bands: weights share the height out, the clock band taking half", () => {
  // 150 px, [2, 1, 1]: 148 px of plot split 74 / 37 / 37.
  assert.deepEqual(C.bands(3, 150, 1, [2, 1, 1]), [{ top: 0, height: 74 }, { top: 75, height: 37 }, { top: 113, height: 37 }])
  // Rounding never loses a pixel: the bands plus the gaps fill the height.
  const b = C.bands(3, 151, 1, [2, 1, 1])
  assert.equal(b[2].top + b[2].height, 151)
  assert.equal(b[0].height + b[1].height + b[2].height, 149)
  // A missing or unusable weight is 1.
  assert.deepEqual(C.bands(3, 150, 1, [2]), C.bands(3, 150, 1, [2, 1, 1]))
  assert.deepEqual(C.bands(3, 150, 1, [2, "x", -3]), C.bands(3, 150, 1, [2, 1, 1]))
  assert.deepEqual(C.bands(3, 150, 1, [0, 0, 0]), C.bands(3, 150, 1))
})

test("holdBlips: short runs of zeros after a busy sample hold its clock, long runs are idle", () => {
  // One or two rc6 blips inside a busy stretch: held at the clock before.
  assert.deepEqual(C.holdBlips([700, 0, 700, 0, 0, 2400], 2), [700, 700, 700, 700, 700, 2400])
  // Three zeros is real idle: left at 0.
  assert.deepEqual(C.holdBlips([700, 0, 0, 0, 700], 2), [700, 0, 0, 0, 700])
  // A trailing run of at most maxRun is held too (the line's end and the
  // readout agree); once it is longer the whole run drops to 0.
  assert.deepEqual(C.holdBlips([700, 0], 2), [700, 700])
  assert.deepEqual(C.holdBlips([700, 0, 0], 2), [700, 700, 700])
  assert.deepEqual(C.holdBlips([700, 0, 0, 0], 2), [700, 0, 0, 0])
  // A blip at the start of the window takes the first clock after it, so
  // the line does not ramp up from 0; a longer leading run is real idle.
  assert.deepEqual(C.holdBlips([0, 700, 0, 700], 2), [700, 700, 700, 700])
  assert.deepEqual(C.holdBlips([0, 0, 700], 2), [700, 700, 700])
  assert.deepEqual(C.holdBlips([0, 0, 0, 700], 2), [0, 0, 0, 700])
  assert.deepEqual(C.holdBlips([0, 0], 2), [0, 0], "all zeros: idle, nothing to hold")
  assert.deepEqual(C.holdBlips([0, NaN, 700], 2), [0, NaN, 700], "a gap ends the leading run")
  assert.deepEqual(C.holdBlips([0, 700], 0), [0, 700], "maxRun 0 holds nothing at the start either")
  // Zeros after a gap have no clock to hold.
  assert.deepEqual(C.holdBlips([700, NaN, 0, 700], 2), [700, NaN, 0, 700])
  // Gaps inside the run break it (a gap is not a zero).
  assert.deepEqual(C.holdBlips([700, 0, NaN, 0, 700], 2), [700, 700, NaN, 0, 700])
  // maxRun 0 (or nothing) holds nothing; the input is not mutated.
  const src = [700, 0, 700]
  assert.deepEqual(C.holdBlips(src, 0), [700, 0, 700])
  assert.deepEqual(C.holdBlips(src, undefined), [700, 0, 700])
  assert.deepEqual(C.holdBlips(src, 1), [700, 700, 700])
  assert.deepEqual(src, [700, 0, 700])
  assert.deepEqual(C.holdBlips(null, 2), [])
  assert.deepEqual(C.holdBlips([], 2), [])
})

test("indexAt / xAt: the sample under the pointer, held to the plot, and back", () => {
  assert.equal(C.indexAt(0, 10, 110, 101), 0)
  assert.equal(C.indexAt(60, 10, 110, 101), 50)
  assert.equal(C.indexAt(60.4, 10, 110, 101), 50)
  assert.equal(C.indexAt(-50, 10, 110, 101), 0)
  assert.equal(C.indexAt(500, 10, 110, 101), 100)
  assert.equal(C.indexAt(50, 10, 110, 0), -1)
  assert.equal(C.indexAt(50, 10, 110, 1), 0)
  assert.equal(C.xAt(50, 10, 110, 101), 60)
  assert.equal(C.xAt(0, 10, 110, 1), 110)
  for (const i of [0, 7, 99, 100]) assert.equal(C.indexAt(C.xAt(i, 10, 110, 101), 10, 110, 101), i)
})

test("secondsAgo / agoText: the hover offset on the axis row", () => {
  assert.equal(C.secondsAgo(119, 120, 1), 0)
  assert.equal(C.secondsAgo(72, 120, 1), 47)
  assert.equal(C.secondsAgo(0, 120, 2), 238)
  assert.equal(C.agoText(0, "now"), "now")
  assert.equal(C.agoText(0), "now")
  assert.equal(C.agoText(47), "−47 s")
  assert.equal(C.agoText(60), "−1 min")
  assert.equal(C.agoText(130), "−130 s")
  assert.equal(C.agoText(450), "−7.5 min")
})

test("timeTicks / midMark: a tick every 30 s back from now; one caption mid-window", () => {
  assert.deepEqual(C.timeTicks(120, 1, 30), [{ index: 89, seconds: 30 }, { index: 59, seconds: 60 }, { index: 29, seconds: 90 }])
  assert.deepEqual(C.timeTicks(61, 2, 30).map(t => t.index), [45, 30, 15, 0])
  assert.deepEqual(C.timeTicks(1, 1, 30), [])
  // "−1 min" sits at the midpoint of a 2-minute chart.
  const m = C.midMark(121, 1)
  assert.deepEqual(m, { index: 60, seconds: 60, text: "−1 min" })
  assert.equal(C.midMark(181, 1).text, "−90 s")
  assert.equal(C.midMark(10, 1), null)
  assert.equal(C.midMark(1, 1), null)
})

test("sampleText / sampleCaption: a past sample in the live value's shape", () => {
  const s = { values: [0, 700.4, NaN, 2280], unit: " MHz", digits: 0, idle: "idle" }
  assert.equal(C.sampleText(s, 0), "idle")
  assert.equal(C.sampleText(s, 1), "700 MHz")
  assert.equal(C.sampleText(s, 2), "—")
  assert.equal(C.sampleText(s, 9), "—")
  assert.equal(C.sampleText({ values: [56.25], unit: " °C", digits: 1 }, 0), "56.3 °C")
  const ghz = v => (v / 1000).toFixed(1) + " GHz"
  assert.equal(C.sampleCaption([3100, 3120, 2954], 0, 16, ghz), "−32 s · 3.1 GHz")
  assert.equal(C.sampleCaption([3100, 3120, 2954], 2, 1, ghz), "now · 3.0 GHz")
  assert.equal(C.sampleCaption([3100, NaN, 2954], 1, 1, ghz), "−1 s · —")
  assert.equal(C.sampleCaption([1, 2], 5, 1, ghz), "")
  assert.equal(C.sampleCaption([1, 2], -1, 1, ghz), "")
})

test("sampleText: a band's extra line reads after the main figure", () => {
  const s = { values: [2954, NaN, 3000], unit: " MHz", digits: 0, extra: { values: [5147, 5100, NaN], label: "peak core" } }
  assert.equal(C.sampleText(s, 0), "2954 · peak core 5147 MHz")
  assert.equal(C.sampleText(s, 1), "— · peak core 5100 MHz")
  assert.equal(C.sampleText(s, 2), "3000 MHz", "no extra sample: the plain figure")
  assert.equal(C.extraAt(s, 0), "peak core 5147 MHz")
  assert.equal(C.extraAt(s, 2), null)
  assert.equal(C.extraAt({ values: [1] }, 0), null)
  const g = { values: [0, 56], unit: " °C", digits: 0, idle: "idle", extra: { values: [64, 66], label: "VRAM" } }
  assert.equal(C.sampleText(g, 1), "56 · VRAM 66 °C")
  assert.equal(C.sampleText(g, 0), "idle · VRAM 64 °C")
})

test("historyTick: seconds per sample from the pushed sample times", () => {
  assert.equal(C.historyTick({ t: [100, 101, 102, 103] }), 1)
  assert.equal(C.historyTick({ t: [100, 102, 104] }), 2)
  assert.equal(C.historyTick({ t: [100] }), 1)
  assert.equal(C.historyTick(null), 1)
  assert.equal(C.historyTick({ t: [5, 5] }), 1)
})
