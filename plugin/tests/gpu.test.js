require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const G = require("../lib/gpu.js")
const C = require("../lib/chart.js")
const M = require("../Model.js")

// The gpu block of one daemon status event (see src/gpu.rs), plus the
// gpu block of info.json for the caption.
const status = {
  active: "custom",
  watchdog: { enabled: true, cpu_max_c: 98, gpu_max_c: 100, seconds: 5 },
  gpu: {
    name: "Arc A580",
    stock_power_w: 150,
    knobs: {
      max_mhz: 2400, min_mhz: 600, power_w: 150, power_window_ms: 28000,
      power_profile: "base", power_profiles: ["base", "power_saving"],
      rp0_mhz: 2400, rpe_mhz: 600, rpn_mhz: 300,
    },
    reading: {
      act_mhz: 600, busy: 52, cur_mhz: 600, power_w: 41.9, temp: 38, vram_temp: 46, voltage_mv: 630,
      vram_used_mib: 7733, throttled: false, throttle_reasons: [],
    },
    procs: [
      { name: "Hyprland", pid: 1257, busy: 2.5, vram_mib: 351 },
      { name: "claude-desktop", pid: 619869, busy: 1.6, vram_mib: 126 },
      { name: "llama-server", pid: 600729, busy: 0, vram_mib: 6855 },
      { name: "quickshell", pid: 670768, busy: 0, vram_mib: 308 },
      { name: "idle-thing", pid: 1, busy: 0, vram_mib: 0 },
      { name: "chromium", pid: 601835, busy: 0, vram_mib: 91 },
      { name: "a", pid: 2, busy: 0.1, vram_mib: 1 },
      { name: "b", pid: 3, busy: 0.2, vram_mib: 2 },
      { name: "c", pid: 4, busy: 0.3, vram_mib: 3 },
      { name: "<img src=x>", pid: 5, busy: 9, vram_mib: 10 },
    ],
  },
  history: {
    series: {
      gpu_mhz: [600, 600, null, 2400],
      gpu_temp: [38, 39, 38, 40],
      gpu_w: [42, 42.1, 41.9, 120],
    },
  },
}

const info = {
  gpu: {
    name: "Arc A580", vendor: "ASRock", resizable_bar: true, vram_bar_gib: 8.0,
    pcie_link: { speed: "16.0 GT/s PCIe", width: 4, max_speed: "16.0 GT/s PCIe", max_width: 4 },
  },
}

test("gpuClients: top 6 by busy then VRAM, zero/zero dropped, names neutralised", () => {
  const c = G.gpuClients(status)
  assert.equal(c.length, 6)
  assert.deepEqual(c.map(x => x.name), ["‹img src=x›", "Hyprland", "claude-desktop", "c", "b", "a"])
  assert.deepEqual(c[1], { name: "Hyprland", vram: 351, busy: 2.5 })
  assert.ok(!c.some(x => x.name === "idle-thing"))
})

test("gpuClients: VRAM breaks ties at zero busy; empty without procs", () => {
  const st = { gpu: { procs: status.gpu.procs.slice(2, 6) } }
  assert.deepEqual(G.gpuClients(st).map(x => x.name), ["llama-server", "quickshell", "chromium"])
  assert.deepEqual(G.gpuClients(null), [])
  assert.deepEqual(G.gpuClients({ gpu: {} }), [])
})

test("fmtVram", () => {
  assert.equal(G.fmtVram(6855), "6.7 GiB")
  assert.equal(G.fmtVram(351), "351 MiB")
  assert.equal(G.fmtVram(null), "—")
})

test("powerRow: stock tick, live use, averaging window, 30..1.3×stock (no 250 floor)", () => {
  assert.deepEqual(G.powerRow(status), { value: 150, stock: 150, use: 41.9, min: 30, max: 195, window: 28000 })
  const big = { gpu: { stock_power_w: 300, knobs: { power_w: 300 }, reading: { power_w: 10 } } }
  assert.equal(G.powerRow(big).max, 390)
  assert.equal(G.powerRow(big).window, null)
  // No stock figure: nothing to scale from, so the old 250 W top.
  assert.deepEqual(G.powerRow(null), { value: null, stock: null, use: null, min: 30, max: 250, window: null })
  assert.equal(G.powerRow({ gpu: { knobs: { power_w: 100 } } }).max, 250)
})

test("clockRow: rpn..rp0 range, stock ticks at rp0 (max) and rpe (min)", () => {
  assert.deepEqual(G.clockRow(status, "max"), { value: 2400, stock: 2400, min: 300, max: 2400 })
  assert.deepEqual(G.clockRow(status, "min"), { value: 600, stock: 600, min: 300, max: 2400 })
  assert.deepEqual(G.clockRow(null, "min"), { value: null, stock: null, min: 100, max: 4000 })
})

test("clampClock: min never above max, max never below min", () => {
  assert.equal(G.clampClock("min", 2600, 600, 2400), 2400)
  assert.equal(G.clampClock("min", 900, 600, 2400), 900)
  assert.equal(G.clampClock("max", 500, 600, 2400), 600)
  assert.equal(G.clampClock("max", 2000, 600, 2400), 2000)
  assert.equal(G.clampClock("max", 2000, null, null), 2000)
})

test("shownClock: unflushed live batch, then the profile's tune, then the hardware knob", () => {
  const knobs = status.gpu.knobs
  assert.equal(G.shownClock("min", null, null, knobs), 600)
  assert.equal(G.shownClock("min", {}, { min_mhz: 1500, max_mhz: null }, knobs), 1500)
  assert.equal(G.shownClock("max", {}, { min_mhz: 1500, max_mhz: null }, knobs), 2400)
  assert.equal(G.shownClock("max", { "gpu.max_mhz": 1800 }, { max_mhz: 2000 }, knobs), 1800)
  assert.equal(G.shownClock("max", null, null, null), null)
})

test("clampClockEdit: the pair the daemon sees stays valid", () => {
  const knobs = status.gpu.knobs
  // Drag min to 2000, then max to 1800 inside one debounce window: the
  // min is still in the unflushed batch, so max goes out as 2000.
  const live = { "gpu.min_mhz": 2000 }
  assert.equal(G.clampClockEdit("max", 1800, live, null, knobs), 2000)
  assert.equal(G.clampClockEdit("max", 2200, live, null, knobs), 2200)
  // The profile says min 1500 while the hardware (failed write) still
  // reports 600: the max cannot go below the profile's 1500.
  const tune = { min_mhz: 1500, max_mhz: null }
  assert.equal(G.clampClockEdit("max", 1000, {}, tune, knobs), 1500)
  // And the min cannot pass the profile's max of 2000 even though the
  // hardware reports 2400.
  assert.equal(G.clampClockEdit("min", 2300, {}, { min_mhz: null, max_mhz: 2000 }, knobs), 2000)
  // Nothing known about the other side: the value goes through rounded.
  assert.equal(G.clampClockEdit("min", 700.4, null, null, null), 700)
})

test("gpuHeadline: the caption is hardware identity; one word under the figure; voltage and PCIe note in the tooltip", () => {
  const h = G.gpuHeadline(status, info)
  assert.equal(h.caption, "ASRock Arc A580 · PCIe 4.0 ×4 · ReBAR 8 GiB", "no live reading in the caption: it never wraps")
  assert.equal(h.value, "38 °C")
  assert.equal(h.valueLabel, "GPU", "the draw and the VRAM temperature are the chart bands' values")
  assert.equal(h.captionTip, "Core 0.63 V", "an unknown CPU: no lane note")
  const apu = { ...status, cpu: { model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics" } }
  assert.equal(G.gpuHeadline(apu, info).captionTip, "Core 0.63 V\nPCIe 4.0 ×4: the 8500G's lane limit, not a fault")
  assert.equal(G.gpuHeadline({ gpu: status.gpu }, { ...info, cpu: { model: "AMD Ryzen 5 8500G" } }).captionTip,
    "Core 0.63 V\nPCIe 4.0 ×4: the 8500G's lane limit, not a fault", "the CPU model from info.json when the status has none")
  assert.equal(G.gpuHeadline({ gpu: { reading: { temp: 38, power_w: 41.9 } } }, null).valueLabel, "GPU")
  assert.equal(G.gpuHeadline({ gpu: { reading: { temp: 38, power_w: 41.9 } } }, null).captionTip, "")
  assert.equal(G.gpuHeadline(status, null).caption, "Arc A580")
  const noVram = { gpu: { name: "Arc A580", reading: { temp: 38 } } }
  assert.equal(G.gpuHeadline(noVram, info).caption, "ASRock Arc A580 · PCIe 4.0 ×4 · ReBAR 8 GiB")
  assert.equal(G.gpuHeadline(noVram, null).caption, "Arc A580")
  assert.equal(G.gpuHeadline(null, null).caption, "")
  assert.equal(G.gpuHeadline(null, null).value, "—")
  assert.equal(G.gpuHeadline(null, null).valueLabel, "GPU")
  assert.equal(G.gpuHeadline({ gpu: { reading: { temp: 51 } } }, null).valueLabel, "GPU")
  const evil = { gpu: { name: "<b>x</b>", pcie_link: { speed: "8.0 GT/s PCIe", width: 16 }, resizable_bar: false } }
  assert.equal(G.gpuHeadline(status, evil).caption, "‹b›x‹/b› · PCIe 3.0 ×16")
})

test("pcieNote: the CPU's lane limit, a link narrower than the card, else nothing", () => {
  const x4 = { speed: "16.0 GT/s PCIe", width: 4, max_width: 4 }
  assert.equal(G.pcieNote(x4, "AMD Ryzen 5 8500G w/ Radeon 740M Graphics"), "PCIe 4.0 ×4: the 8500G's lane limit, not a fault")
  assert.equal(G.pcieNote({ ...x4, max_width: 16 }, "AMD Ryzen 7 7700X"), "PCIe 4.0 ×4: the card can do ×16")
  assert.equal(G.pcieNote({ ...x4, width: 16, max_width: 16 }, "AMD Ryzen 5 8500G"), "", "a full link: nothing to explain")
  assert.equal(G.pcieNote(x4, "AMD Ryzen 7 7700X"), "")
  assert.equal(G.pcieNote(null, "8500G"), "")
  assert.equal(G.pcieNote({ speed: "?", width: 4 }, "8500G"), "")
  assert.deepEqual(G.cpuGpuLanes("AMD Ryzen 3 8300G"), { part: "8300G", lanes: 4 })
  assert.equal(G.cpuGpuLanes("AMD Ryzen 7 8700G"), null)
  assert.equal(G.cpuGpuLanes(null), null)
})

test("clock band: the requested clock beside the actual when they differ", () => {
  const labels = { idle: "idle", req: "req" }
  const at = (act, cur) => ({ ...status, gpu: { ...status.gpu, reading: { ...status.gpu.reading, act_mhz: act, cur_mhz: cur } },
    history: { series: { gpu_mhz: [act], gpu_temp: [40], gpu_w: [40] } } })
  assert.equal(G.chartSeries(at(700, 2400), {}, labels)[0].value, "700 · req 2400 MHz · 0.63 V")
  assert.equal(G.chartSeries(at(700, 700), {}, labels)[0].value, "700 MHz · 0.63 V", "the same: only the actual")
  assert.equal(G.chartSeries(at(0, 700), {}, labels)[0].value, "idle · 0.63 V", "asleep in rc6: the request means nothing")
  assert.equal(G.chartSeries({ ...at(700, 2400), gpu: { ...at(700, 2400).gpu, reading: { act_mhz: 700 } } }, {}, labels)[0].value, "700 MHz", "an older daemon: no request")
  assert.equal(G.chartSeries(at(700, 2400), {}, {})[0].value, "700 · req 2400 MHz · 0.63 V", "default word")
})

test("throttle: reasons in the panel's words, the last one latched, counts in the tooltip", () => {
  assert.equal(G.reasonLabel("reason_pl1"), "PL1")
  assert.equal(G.reasonLabel("reason_thermal"), "thermal")
  assert.equal(G.reasonLabel("reason_vr_thermalert"), "VR thermal")
  assert.equal(G.reasonLabel("reason_new_thing"), "new thing")
  assert.equal(G.reasonLabel("<x>"), "‹x›")
  assert.equal(G.throttleText({ gpu: { reading: { throttled: true, throttle_reasons: ["reason_pl1", "reason_thermal"] } } }), "PL1 · thermal")
  const st = { time: 1000, gpu: { ...status.gpu, throttle_last: { time: 1000 - 250, reasons: ["reason_pl1"] },
    throttle_counts: { reason_pl1: 2, reason_thermal: 1 }, throttle_seconds: { reason_pl1: 37, reason_thermal: 300 } } }
  assert.equal(G.throttleLast(st), "PL1 · 4 min ago")
  assert.equal(G.throttleLast({ ...st, gpu: { ...st.gpu, throttle_last: null } }), "", "never throttled")
  assert.equal(G.throttleLast(status), "", "an older daemon")
  assert.equal(G.throttleLast({ time: 1000, gpu: { throttle_last: { time: 999, reasons: [] } } }), "throttled · just now")
  assert.equal(G.throttleTip(st), "Since the daemon started:\nthermal · 1× · 5 min\nPL1 · 2× · 37 s", "most time first")
  assert.equal(G.throttleTip({ gpu: { throttle_counts: {}, throttle_seconds: {} } }), "No throttling since the daemon started")
  assert.equal(G.throttleTip(status), "", "an older daemon: no tooltip")
  assert.equal(G.fmtSeconds(37), "37 s")
  assert.equal(G.fmtSeconds(600), "10 min")
  assert.equal(G.fmtSeconds(9000), "2.5 h")
  assert.equal(G.ago(1000 - 3 * 3600, 1000), "3 h ago")
  assert.equal(G.ago(null, 1000), "")
})

test("chartSeries: the VRAM temperature is in the Temp band's value only, never a second line; no voltage, no suffix", () => {
  const st = { gpu: { reading: { act_mhz: 700 } }, history: { series: { gpu_mhz: [700], gpu_temp: [55, 56], gpu_vram_temp: [64, 66] } } }
  const s = G.chartSeries(st, { temp: "t" }, { vram: "VRAM" })
  assert.equal(s[1].extra, undefined, "one plotted line per band")
  assert.equal(s[1].value, "56 °C · VRAM 66 °C", "every number carries its unit")
  assert.equal(s[0].value, "700 MHz", "an older daemon without voltage_mv")
  const old = G.chartSeries({ history: { series: { gpu_temp: [55] } } }, {}, {})
  assert.equal(old[1].value, "55 °C")
})

test("chartSeries: three strips on pinned scales, a limit line names the scale, live values only, limits inside the bands", () => {
  const labels = { clock: "Clock", temp: "Temp", power: "Power", idle: "idle", limit: "PL1" }
  const colors = { clock: "#b57bff", temp: "#e8c26a", tempHot: "#ff0000", power: "#ff6b8b" }
  const s = G.chartSeries(status, colors, labels)
  assert.equal(s.length, 3)
  assert.deepEqual(s.map(x => x.key), ["clock", "temp", "power"])
  // Each tag names its band and states the limit in force now (Chart.qml
  // joins label and limit: "Clock · max 2400 MHz").
  assert.deepEqual(s.map(x => x.label), ["Clock", "Temp", "Power"])
  // A null sample is a gap; every scale runs to 1.2 × its limit (the CPU
  // chart's ratio), the dashed line at the limit.
  assert.deepEqual(s[0].values, [600, 600, NaN, 2400])
  assert.equal(s[0].color, "#b57bff")
  assert.equal(s[0].value, "2400 MHz · 0.63 V", "the core voltage beside the clock")
  assert.deepEqual([s[0].min, s[0].max, s[0].fill, s[0].limit, s[0].limitAt], [0, 2880, true, "max 2400 MHz", 2400])
  // The temperature scale runs past the watchdog's trip, its limit line;
  // at 40 °C and not throttling the line is the neutral colour.
  assert.equal(s[1].value, "40 °C")
  assert.equal(s[1].color, "#e8c26a")
  assert.equal(s[1].hot, false)
  assert.deepEqual([s[1].min, s[1].max, s[1].fill, s[1].limit, s[1].limitAt], [0, 120, true, "trip 100 °C", 100])
  // Power: 0..the PL1 in force, the limit line at the PL1 and
  // labelled with it, so it sits inside the band, not on its edge.
  assert.equal(s[2].value, "120 W")
  assert.equal(s[2].color, "#ff6b8b")
  assert.deepEqual([s[2].min, s[2].max, s[2].fill, s[2].limit, s[2].limitAt], [0, 180, true, "PL1 150 W", 150])
  assert.equal(G.CHART_RATIO, C.LIMIT_RATIO, "one scale ratio on the CPU and GPU charts")
  // All three lines share the fill treatment.
  assert.ok(s.every(x => x.fill === true))
  // No value ever carries the scale top ("44 / 250 W" read as a 250 W limit).
  for (const x of s) assert.ok(!x.value.includes("/"), x.value)
  // xe reports act_mhz 0 while the GT sleeps in rc6: without a hold it is
  // plotted as 0 (the floor), not a gap, and the value says "idle" while
  // the latest sample is one.
  const idle = { history: { series: { gpu_mhz: [600, 0, 600, 0] } } }
  const si = G.chartSeries(idle, {}, labels)
  assert.deepEqual(si[0].values, [600, 0, 600, 0])
  assert.equal(si[0].value, "idle")
  assert.equal(si[0].max, 4800)
  assert.equal(si[0].label, "Clock")
  assert.equal(si[0].limit, "max 4000 MHz")
  assert.equal(G.chartSeries(idle, {})[0].value, "idle")
  assert.equal(G.chartSeries({ history: { series: { gpu_mhz: [0, 600] } } }, {})[0].value, "600 MHz")
  // A capped max clock is the clock band's limit now.
  const capped = { gpu: { knobs: { rp0_mhz: 2400, max_mhz: 1800 } }, history: { series: { gpu_mhz: [1800] } } }
  const cs = G.chartSeries(capped, {})[0]
  assert.deepEqual([cs.max, cs.limit, cs.limitAt], [2160, "max 1800 MHz", 1800])
  // A raised PL1 raises the power scale with it; an unknown PL1 falls
  // back to the slider's top with no limit line.
  const raised = { gpu: { stock_power_w: 150, knobs: { power_w: 200 } }, history: { series: { gpu_w: [10] } } }
  const rs = G.chartSeries(raised, {})[2]
  assert.deepEqual([rs.max, rs.limit, rs.limitAt, rs.label], [240, "PL1 200 W", 200, "Power"])
  const nopl = { gpu: { stock_power_w: 300, knobs: { rp0_mhz: 2000 } }, history: { series: { gpu_w: [10] } } }
  const ns = G.chartSeries(nopl, {})[2]
  // No limit line to name the scale: the tag states it.
  assert.deepEqual([ns.max, ns.limit, ns.limitAt, ns.label], [390, "", null, "Power · 390 W"])
  const empty = G.chartSeries(null, {})
  assert.equal(empty.length, 3)
  assert.deepEqual(empty[0].values, [])
  assert.deepEqual(empty.map(x => x.value), ["— MHz", "— °C", "— W"])
  assert.deepEqual(empty.map(x => x.label), ["Clock", "Temp", "Power · 250 W"])
})

test("chartSeries with holdBlips: rc6 blips hold the clock, idle only once the run is longer than two", () => {
  const mk = mhz => G.chartSeries({ history: { series: { gpu_mhz: mhz } } }, {}, {}, C.holdBlips)[0]
  // One or two zeros inside a busy stretch (the sawtooth): held.
  assert.deepEqual(mk([700, 0, 700, 0, 0, 2400]).values, [700, 700, 700, 700, 700, 2400])
  // The current run of zeros is two long: still the previous clock.
  assert.equal(mk([700, 0, 0]).value, "700 MHz")
  assert.deepEqual(mk([700, 0, 0]).values, [700, 700, 700])
  // Three: real idle, plotted at 0.
  assert.equal(mk([700, 0, 0, 0]).value, "idle")
  assert.deepEqual(mk([700, 0, 0, 0]).values, [700, 0, 0, 0])
  // A long idle stretch stays at the floor, and the first busy sample
  // after it reads as a clock again.
  assert.equal(mk([0, 0, 0, 0, 0]).value, "idle")
  assert.equal(mk([0, 0, 0, 0, 600]).value, "600 MHz")
  // A leading rc6 blip (its busy sample scrolled off) takes the first
  // clock after it: the line does not ramp up from 0.
  assert.deepEqual(mk([0, 700, 700]).values, [700, 700, 700])
  assert.equal(G.BLIP_RUN, 2)
})

test("isHot / the temperature colour: urgent only when throttling or at 90 °C", () => {
  const colors = { temp: "#aaa", tempHot: "#f00" }
  const at = (t, throttled) => G.chartSeries(
    { gpu: { reading: { throttled: !!throttled } }, history: { series: { gpu_temp: [40, t] } } }, colors)[1]
  assert.equal(at(89).color, "#aaa")
  assert.equal(at(90).color, "#f00")
  assert.equal(at(90).hot, true)
  assert.equal(at(50, true).color, "#f00")
  assert.ok(G.isHot(status, [40]) === false)
  assert.ok(G.isHot({ gpu: { reading: { throttled: true } } }, []))
  assert.ok(!G.isHot(null, []))
  assert.ok(!G.isHot(null, [NaN]))
  assert.ok(G.isHot(null, [95, NaN]))
  // No tempHot given: the hot line falls back to the temp colour, then the default.
  assert.equal(G.chartSeries({ history: { series: { gpu_temp: [95] } } }, { temp: "#aaa" })[1].color, "#aaa")
  // The page passes one data colour: the temperature (until hot) and the
  // power lines share the clock's.
  const one = G.chartSeries({ history: { series: { gpu_temp: [40] } } }, { clock: "#c", tempHot: "#f00" })
  assert.deepEqual(one.map(x => x.color), ["#c", "#c", "#c"])
  assert.equal(G.chartSeries({ history: { series: { gpu_temp: [95] } } }, { clock: "#c", tempHot: "#f00" })[1].color, "#f00")
  assert.equal(G.TEMP_HOT_C, 90)
  assert.equal(G.TEMP_MAX_C, 100)
  // The chart's band shares: equal, each no smaller than 40 px of a
  // 184 px chart.
  assert.deepEqual(G.CHART_WEIGHTS, [1, 1, 1])
  const b = C.bands(3, 184 - 13, 1, G.CHART_WEIGHTS)
  assert.ok(Math.max(...b.map(x => x.height)) - Math.min(...b.map(x => x.height)) <= 1, JSON.stringify(b))
  assert.ok(b.every(x => x.height >= 40), JSON.stringify(b))
})

test("windowText: the note comes from the pushed sample count and tick, not a constant", () => {
  const t = []
  for (let i = 0; i < 120; i++) t.push(1000 + i)
  assert.equal(G.windowSeconds({ history: { t, series: {} } }), 120)
  assert.equal(G.windowText({ history: { t, series: {} } }), "last 2 min")
  assert.equal(G.windowText({ history: { t, series: {} } }, "past"), "past 2 min")
  // 180 samples at 1 Hz is 3 min; 45 samples is said in seconds.
  assert.equal(G.windowText({ history: { t: t.concat(t.slice(0, 60).map(x => x + 120)) } }), "last 3 min")
  assert.equal(G.windowText({ history: { t: t.slice(0, 45) } }), "last 45 s")
  // A 2 s tick doubles the window; no times falls back to 1 s per sample.
  assert.equal(G.windowText({ history: { t: t.map(x => x * 2) } }), "last 4 min")
  assert.equal(G.windowText({ history: { series: { gpu_w: t.slice(0, 60) } } }), "last 1 min")
  // Nothing pushed yet: no note.
  assert.equal(G.windowText({ history: { t: [], series: {} } }), "")
  assert.equal(G.windowText(null), "")
})

test("powerNote / offStock / heldNote: one readout grammar, the number on line 1 and its provenance under it", () => {
  const texts = { stock: "stock", stockValue: "%1 stock", now: "%1 now" }
  // On stock: "stock · 42 W now" (the live draw is the use strip's legend).
  assert.equal(G.powerNote(41.9, 150, 150, texts), "stock · 42 W now")
  assert.equal(G.powerNote(41.9, 150, 150), "stock · 42 W now", "English defaults")
  assert.equal(G.powerNote(null, 150, 150, texts), "stock")
  // Off stock: the stock value, the reset link follows it.
  assert.equal(G.powerNote(41.9, 120, 150, texts), "150 W stock")
  assert.equal(G.powerNote(null, 180, 150), "150 W stock")
  // Nothing to compare with: the live draw alone.
  assert.equal(G.powerNote(41.9, null, 150, texts), "42 W now")
  assert.equal(G.powerNote(41.9, 150, null, texts), "42 W now")
  assert.equal(G.powerNote(null, null, null, texts), "")
  // State is never on line 1: the old "150 W · stock" readout is gone.
  assert.equal(G.powerReadout, undefined)
  assert.equal(G.offStock(120, 150), true)
  assert.equal(G.offStock(150, 150), false)
  assert.equal(G.offStock(null, 150), false)
  // Stock unknown: any value is something to reset.
  assert.equal(G.offStock(150, null), true)
  // The profile asked for 190 W and xe kept 150: "held at 150 W". Agreeing
  // (to the watt), or nothing set, says nothing.
  assert.equal(G.heldNote(190, 150, "held at %1"), "held at 150 W")
  assert.equal(G.heldNote(190, 150), "held at 150 W")
  assert.equal(G.heldNote(150, 150.2, "held at %1"), "")
  assert.equal(G.heldNote(null, 150, "held at %1"), "")
  assert.equal(G.heldNote(190, null, "held at %1"), "")
})

test("clockSet / clockNote: reset only while the profile (or an edit) sets the clock; the note says whose value it is", () => {
  // The Stock profile leaves both clocks to the firmware, whose floor
  // drifts (rpe 650, min_freq 700): no reset to offer.
  assert.equal(G.clockSet("min", {}, { min_mhz: null, max_mhz: null }, {}), false)
  assert.equal(G.clockSet("min", null, null, null), false)
  // Performance sets min 1000: reset.
  assert.equal(G.clockSet("min", {}, { min_mhz: 1000, max_mhz: null }, {}), true)
  assert.equal(G.clockSet("max", {}, { min_mhz: 1000, max_mhz: null }, {}), false)
  // A live edit on its way in sets it; a live reset (null) unsets it even
  // while the tune still carries the old value.
  assert.equal(G.clockSet("max", { "gpu.max_mhz": 1800 }, null, {}), true)
  assert.equal(G.clockSet("max", { "gpu.max_mhz": null }, { max_mhz: 1800 }, {}), false)
  assert.equal(G.clockSet("max", {}, { max_mhz: 1800 }, { "gpu.max_mhz": null }), false)
  assert.equal(G.clockSet("max", {}, null, { "gpu.max_mhz": 2000 }), true)
  const texts = { stock: "stock", stockValue: "%1 stock", floor: "firmware floor", ceiling: "firmware ceiling" }
  // At stock: "stock".
  assert.equal(G.clockNote("max", 2400, 2400, false, texts), "driver max")
  assert.equal(G.clockNote("max", 2400, 2400, true, texts), "driver max", "set to the stock value reads like untouched")
  // The firmware lifted the floor off rpe on its own: "firmware floor".
  assert.equal(G.clockNote("min", 650, 650, false, texts), "driver default", "the floor in the CPU page's words")
  assert.equal(G.clockNote("min", 700, 650, false, texts), "firmware floor")
  assert.equal(G.clockNote("max", 2200, 2400, false, texts), "firmware ceiling")
  // The profile sets it off stock: the stock value it moved from.
  assert.equal(G.clockNote("min", 1000, 650, true, texts), "650 MHz stock")
  assert.equal(G.clockNote("max", 1800, 2400, true), "2400 MHz stock", "English defaults")
  // Unknown value: the stock value; no stock: nothing.
  assert.equal(G.clockNote("min", null, 650, false, texts), "650 MHz stock")
  assert.equal(G.clockNote("min", 700, null, false, texts), "")
})

test("profileOptions and throttleText", () => {
  // "base" is the driver's default and is labelled so; the value stays
  // raw and the labels are sentence case.
  assert.deepEqual(G.profileOptions(status.gpu.knobs, { base: "Default" }), [
    { value: "base", label: "Default" }, { value: "power_saving", label: "Power saving" },
  ])
  assert.deepEqual(G.profileOptions(status.gpu.knobs), [
    { value: "base", label: "Base" }, { value: "power_saving", label: "Power saving" },
  ])
  assert.deepEqual(G.profileOptions({ power_profiles: ["<x>"] }, { base: "Default" }), [{ value: "<x>", label: "‹x›" }])
  assert.deepEqual(G.profileOptions(null), [])
  assert.equal(G.throttleText(status), "")
  const hot = { gpu: { reading: { throttled: true, throttle_reasons: ["thermal", "<x>"] } } }
  assert.equal(G.throttleText(hot), "thermal · ‹x›")
  assert.equal(G.throttleText({ gpu: { reading: { throttled: true, throttle_reasons: [] } } }), "throttled")
})

test("rail: gpu and memory are wired", () => {
  assert.equal(M.pageSource("gpu"), "pages/Gpu.qml")
  assert.equal(M.pageSource("memory"), "pages/Memory.qml")
})

test("shownClock / clampClockEdit consult the in-flight batch between the live batch and the tune", () => {
  const knobs = status.gpu.knobs
  // Min 2000 flushed (in flight, no new status yet): max 1800 goes out as 2000.
  const inflight = { "gpu.min_mhz": 2000 }
  assert.equal(G.shownClock("min", {}, null, knobs, inflight), 2000)
  assert.equal(G.clampClockEdit("max", 1800, {}, null, knobs, inflight), 2000)
  // A newer live edit wins over the in-flight one; the tune loses to both.
  assert.equal(G.shownClock("min", { "gpu.min_mhz": 1200 }, { min_mhz: 900 }, knobs, inflight), 1200)
  assert.equal(G.shownClock("min", {}, { min_mhz: 900 }, knobs, inflight), 2000)
  assert.equal(G.clampClockEdit("max", 1000, {}, { min_mhz: 900 }, knobs, inflight), 2000)
  // Once settled (status shows tune min 2000) the tune carries it.
  assert.equal(G.clampClockEdit("max", 1800, {}, { min_mhz: 2000 }, knobs, {}), 2000)
})

test("clientRows: the bar is each program's share of the card's VRAM, rows by VRAM, an idle model server included", () => {
  const rows = G.clientRows(status, info)
  assert.equal(rows.length, G.CLIENTS_MAX)
  // llama-server's 6.7 GiB is the long bar even at 0 % engine time.
  assert.deepEqual(rows.map(r => r.name), ["llama-server", "Hyprland", "quickshell", "claude-desktop", "chromium", "‹img src=x›"])
  assert.equal(rows[0].share, 6855 / 8192)
  assert.equal(rows[0].busy, 0)
  assert.equal(rows[0].text, "6.7 GiB · 0 %", "the value column: VRAM, then engine time")
  assert.ok(rows.every(r => r.share >= 0 && r.share <= 1))
  // Without info.json (no ReBAR size) the shares are of the VRAM in use.
  assert.equal(G.vramTotal(status, null), 7733)
  assert.equal(G.clientRows(status, null)[0].share, 6855 / 7733)
  // A BAR smaller than what is in use is not the card's size.
  assert.equal(G.vramTotal(status, { gpu: { resizable_bar: true, vram_bar_gib: 0.25 } }), 7733)
  // Nothing to measure against: shares of the listed programs' sum.
  const bare = { gpu: { procs: [{ name: "x", busy: 1, vram_mib: 30 }, { name: "y", busy: 0, vram_mib: 10 }] } }
  assert.deepEqual(G.clientRows(bare, null).map(r => r.share), [0.75, 0.25])
  assert.deepEqual(G.clientRows(null, null), [])
})

test("vramTotal / clientsCaption: the card's total names the share; in use or nothing, said so", () => {
  const w = { vram: "VRAM", share: "share", of: "share of %1", ofUsed: "share of %1 in use" }
  // A newer daemon's own total wins over the BAR size.
  const fresh = { gpu: { reading: { vram_used_mib: 7733, vram_total_mib: 8128 } } }
  assert.deepEqual(G.vramTotalInfo(fresh, info), { mib: 8128, card: true })
  assert.equal(G.clientsCaption(fresh, null, w), "VRAM · share of 8 GiB", "an 8 GB card less its reserved memory")
  assert.equal(G.fmtVramTotal(7900), "7.7 GiB")
  assert.equal(G.clientsCaption(status, info, w), "VRAM · share of 8 GiB")
  assert.equal(G.clientsCaption(status, null, w), "VRAM · share of 7.6 GiB in use")
  assert.equal(G.clientsCaption(null, null, w), "VRAM · share")
  assert.equal(G.shareOf(status, info, w), "share of 8 GiB")
  assert.equal(G.shareOf(null, null, w), "share")
  assert.equal(G.fmtVramTotal(8192), "8 GiB")
  assert.equal(G.fmtVramTotal(512), "512 MiB")
  assert.equal(G.fmtVramTotal(null), "")
})

test("chartSeries: every band says how to print one of its samples (the hover readout)", () => {
  const s = G.chartSeries(status, {}, { idle: "idle", hot: "hot" })
  assert.deepEqual(s.map(x => [x.unit, x.digits]), [[" MHz", 0], [" °C", 0], [" W", 0]])
  assert.equal(s[0].idle, "idle")
  assert.equal(C.sampleText(s[0], 3), "2400 MHz")
  assert.equal(C.sampleText(s[0], 2), "—")
  assert.equal(C.sampleText(s[2], 1), "42 W")
  // The temperature line is named like "max 2400 MHz" and "PL1 150 W".
  assert.equal(s[1].limit, "trip 100 °C")
})

// ---- the A+B page: Section summaries ----

test("no header figure: the temperature and power are the chart's readouts; throttling says so there", () => {
  assert.equal(G.figure, undefined)
  const src = require("fs").readFileSync(require("path").join(__dirname, "../pages/Gpu.qml"), "utf8")
  assert.match(src, /valueParts: page\.shown \? Gpu\.throttleHeader\(/, "only the throttle words on the title's line")
  assert.deepEqual(G.throttleHeader("PL1", "throttling: %1"), [["throttling: PL1", "u"]])
  assert.deepEqual(G.throttleHeader("", "throttling: %1"), [])
})

test("limitsSummary: PL1 and the clock range; values off stock in accent, stock while none is", () => {
  const w = { stock: "stock" }
  assert.deepEqual(G.limitsSummary({ power: 150, max: 2400, min: 600 }, w),
    [["PL1", "w"], ["150", "n"], ["W", "w"], ["·", "w"], ["600–2400", "n"], ["MHz", "w"], ["·", "w"], ["stock", "w"]])
  assert.deepEqual(G.limitsSummary({ power: 150, max: 2400, min: 1000, minOff: true }, w),
    [["PL1", "w"], ["150", "n"], ["W", "w"], ["·", "w"], ["1000–2400", "a"], ["MHz", "w"]])
  assert.deepEqual(G.limitsSummary({ power: 120, powerOff: true, max: 2000, maxOff: true, min: 1000, minOff: true }, w),
    [["PL1", "w"], ["120", "a"], ["W", "w"], ["·", "w"], ["1000–2000", "a"], ["MHz", "w"]])
  assert.deepEqual(G.limitsSummary({ power: 190, powerOff: true, max: 2400 }, w),
    [["PL1", "w"], ["190", "a"], ["W", "w"], ["·", "w"], ["2400", "n"], ["MHz", "w"]])
  assert.deepEqual(G.limitsSummary({ power: 150 }, w), [["PL1", "w"], ["150", "n"], ["W", "w"], ["·", "w"], ["stock", "w"]])
  assert.deepEqual(G.limitsSummary({ max: 2400, maxOff: true }, w), [["2400", "a"], ["MHz", "w"]])
  assert.deepEqual(G.limitsSummary({}, w), [])
  // One value off stock: what it was right after it, while it fits.
  const s = { powerStock: 150, maxStock: 2400, minStock: 700 }
  const words = (x) => x.map((q) => q[0]).join(" ")
  assert.equal(words(G.limitsSummary({ ...s, power: 190, powerOff: true, max: 2400, min: 700 }, w)), "PL1 190 W (stock 150) · 700–2400 MHz")
  assert.equal(words(G.limitsSummary({ ...s, power: 150, max: 2400, min: 1000, minOff: true }, { ...w, budget: 44 })), "PL1 150 W · 1000–2400 MHz (stock 700–2400)",
    "the short name leaves the page more room")
  assert.equal(words(G.limitsSummary({ ...s, power: 190, powerOff: true, max: 2400, min: 1000, minOff: true }, w)), "PL1 190 W · 1000–2400 MHz",
    "two off: the tooltip says both")
  assert.equal(words(G.limitsSummary({ ...s, power: 150, max: 2400, min: 1000, minOff: true }, { ...w, budget: 30 })), "PL1 150 W · 1000–2400 MHz",
    "past the room: the tooltip alone")
  // Off stock: set by the profile and not at the stock figure. Perf's min
  // 1000 against a 700 stock is; a min left to the firmware is not.
  assert.equal(G.limitOff(true, 1000, 700), true)
  assert.equal(G.limitOff(true, 700, 700), false)
  assert.equal(G.limitOff(false, 1000, 700), false)
  assert.equal(G.limitOff(true, 150, null), true, "no stock figure: a set value counts")
  assert.equal(G.limitsChanged({ powerOff: false, maxOff: false, minOff: true }), true)
  assert.equal(G.limitsChanged({}), false)
  assert.equal(G.limitsStockText(150, 2400, 700), "PL1 150 W · 700–2400 MHz")
  assert.equal(G.limitsStockText(null, null, null), "")
})

test("stock knobs: the clocks and profile the card booted with (gpu.stock), else rp0 / rpe / base", () => {
  const booted = { ...status, gpu: { ...status.gpu, stock: { min_mhz: 700, max_mhz: 2400, power_profile: "base" } } }
  assert.equal(G.clockRow(booted, "min").stock, 700)
  assert.equal(G.clockRow(booted, "max").stock, 2400)
  assert.equal(G.clockRow(status, "min").stock, 600, "an older daemon: rpe")
  assert.equal(G.stockProfile(booted), "base")
  assert.equal(G.stockProfile({ gpu: { stock: { power_profile: "power_saving" } } }), "power_saving")
  assert.equal(G.stockProfile(null), "base", "xe's default")
  // "Default" is stock on this card: the Perf profile setting it marks nothing.
  assert.equal(G.profileChanged("base", G.stockProfile(booted)), false)
  assert.equal(G.profileChanged("power_saving", "base"), true)
  assert.equal(G.profileChanged("", "base"), false)
})

test("historySummary: the clock and core voltage (in volts) now; idle at 0 MHz", () => {
  assert.deepEqual(G.historySummary(status, "idle"), [["600", "n"], ["MHz", "w"], ["·", "w"], ["0.63", "n"], ["V", "w"]])
  assert.deepEqual(G.historySummary({ gpu: { reading: { act_mhz: 0, voltage_mv: 0 } } }, "idle"), [["idle", "w"]])
  assert.deepEqual(G.historySummary({ gpu: { reading: { act_mhz: 1000, voltage_mv: 653 } } }, "idle"), [["1000", "n"], ["MHz", "w"], ["·", "w"], ["0.65", "n"], ["V", "w"]])
  assert.deepEqual(G.historySummary({ gpu: { reading: { act_mhz: 0, voltage_mv: 640 } } }, "idle"), [["idle", "w"], ["·", "w"], ["0.64", "n"], ["V", "w"]])
  assert.deepEqual(G.historySummary(null, "idle"), [])
  assert.equal(G.fmtVolts(653), "0.65 V")
  assert.equal(G.fmtVolts(653, false), "0.65")
  assert.equal(G.fmtVolts(0), "")
  assert.equal(G.fmtVolts(null), "")
})

test("clientsSummary: the program holding the most VRAM, then a count", () => {
  const rows = G.clientRows(status, info)
  assert.deepEqual(G.clientsSummary(rows, { none: "nothing", more: "+%1 more" }), [["llama-server", "w"], ["6.7", "n"], ["GiB", "w"], ["+5 more", "h"]])
  assert.deepEqual(G.clientsSummary(rows, { none: "nothing" })[3], ["+5 more", "h"], "default word")
  assert.deepEqual(G.clientsSummary(rows.slice(0, 1), {}), [["llama-server", "w"], ["6.7", "n"], ["GiB", "w"]])
  assert.deepEqual(G.clientsSummary([], { none: "nothing" }), [["nothing", "w"]])
})

test("profileSummary: the profile alone; a throttle is the header's, only while it lasts", () => {
  const opts = G.profileOptions(status.gpu.knobs, { base: "Default" })
  assert.deepEqual(G.profileSummary(opts, "base"), [["Default", "w"]], "no 'no throttling'")
  assert.deepEqual(G.profileSummary(opts, "power_saving", true), [["Power saving", "a"]])
  assert.deepEqual(G.profileSummary(opts, "power_saving", true, "Default"), [["Power saving", "a"], ["(stock Default)", "h"]])
  assert.deepEqual(G.profileSummary(opts, "base", false, "Default"), [["Default", "w"]])
  assert.equal(G.profileLabel(opts, "base"), "Default")
  assert.deepEqual(G.profileSummary([], ""), [])
  assert.deepEqual(G.throttleHeader("", "throttling: %1"), [], "nothing said while the GPU does not throttle")
  assert.deepEqual(G.throttleHeader("PL1 · thermal", "throttling: %1"), [["throttling: PL1 · thermal", "u"]])
  assert.deepEqual(G.throttleHeader("PL1"), [["throttling: PL1", "u"]])
})

test("powerCap: names the other power limits that held a card with a raised PL1", () => {
  const raised = { ...status.gpu, knobs: { ...status.gpu.knobs, power_w: 190 } }
  assert.equal(G.powerCap({ gpu: raised }), "", "raised, never throttled")
  assert.equal(G.powerCap({ gpu: { ...raised, throttle_counts: { pl1: 3 }, throttle_seconds: { pl1: 40 } } }), "", "PL1 itself is not another cap")
  assert.equal(G.powerCap({ gpu: { ...raised, throttle_counts: { pl4: 159 }, throttle_seconds: { pl4: 195 } } }), "PL4")
  assert.equal(G.powerCap({ gpu: { ...raised, throttle_counts: { reason_pl4: 2, reason_pl2: 9, reason_thermal: 1 },
    throttle_seconds: { reason_pl4: 5, reason_pl2: 60, reason_thermal: 300 } } }), "PL2 · PL4", "longest first, power limits only")
  assert.equal(G.powerCap({ gpu: { ...raised, throttle_counts: { pl2: 1 } } }), "PL2", "counted, no seconds yet")
  assert.equal(G.powerCap({ gpu: { ...status.gpu, throttle_counts: { pl4: 159 }, throttle_seconds: { pl4: 195 } } }), "", "PL1 at stock")
  assert.equal(G.powerCap({ gpu: { ...raised, stock_power_w: null, throttle_counts: { pl4: 1 } } }), "", "no stock figure")
  assert.equal(G.powerCap(null), "")
})
