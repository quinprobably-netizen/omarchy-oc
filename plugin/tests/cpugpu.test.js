require("./pragma.js")
// The redesigned CPU and GPU pages' logic (the owner's mockups,
// profmock/cpu*.png and gpu*.png): the subtitle line, the slider readouts,
// the live chart's strips, the bottom slot and its Apply bar.
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("fs")
const path = require("path")
const C = require("../lib/cpu.js")
const G = require("../lib/gpu.js")
const M = require("../Model.js")
const strings = require("../i18n/en.json")

// lib/live.js is a `.pragma library`: loaded with the pragma line out.
const liveSrc = fs.readFileSync(path.join(__dirname, "../lib/live.js"), "utf8")
assert.match(liveSrc, /^\.pragma library$/m)
const L = new Function(liveSrc.replace(/^\.pragma library$/m, "") +
  "\nreturn { record: record, tierHistory: tierHistory, setEdit: setEdit, edit: edit, reset: reset }")()

const perfTune = {
  cpu: { boost: true, epp: null, governor: "performance", idle_max: null, max_mhz: null, max_mhz_dense: null, min_mhz: null, pstate_mode: null, smt: null },
  fans: { profile: "performance" },
  gpu: { max_mhz: null, min_mhz: 1000, power_profile: "base", power_w: null, power_window_ms: null },
  platform: { aspm: "performance" },
  smu: { co_all: null, co_cores: {}, fast_w: null, slow_w: null, tctl_c: null }
}
const clone = (x) => JSON.parse(JSON.stringify(x))
function status(over) {
  const s = {
    time: 1000, active: "performance", message: "Applied \"performance\" at start", confirm_seconds: 20,
    caps: { smu: true, gpu: true, pm_table: false },
    cpu: {
      model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics",
      reading: { temp: 50, package_w: 23, mhz_avg: 3400,
        threads: [{ cpu: 0, mhz: 5000 }, { cpu: 1, mhz: 3000 }, { cpu: 2, mhz: 3200 }, { cpu: 3, mhz: 4800 }] },
      knobs: { has_dense: true, hw_max_mhz: 5273, hw_min_mhz: 404, max_mhz: 5273, min_mhz: 2394 },
      cores: [{ core: 0, cpu: 0, tier: "fast" }, { core: 1, cpu: 1, tier: "dense" }, { core: 2, cpu: 2, tier: "dense" }, { core: 3, cpu: 3, tier: "fast" }]
    },
    gpu: { name: "Arc A580", stock_power_w: 150,
      knobs: { max_mhz: 2400, min_mhz: 700, power_w: 150, rp0_mhz: 2400, rpn_mhz: 300, rpe_mhz: 700 },
      reading: { act_mhz: 700, cur_mhz: 700, temp: 41, vram_temp: 50, power_w: 42, voltage_mv: 650, busy: 39.4,
        vram_used_mib: 820, vram_total_mib: 8192, throttled: false, throttle_reasons: [] } },
    watchdog: { gpu_max_c: 100 },
    smu: { applied: {}, limits: null, stock: null, needs_reboot: [] },
    history: { t: [997.5, 998.5, 999.5], series: {
      cpu_temp: [49, 50, 50], cpu_w: [20, 22, 23], gpu_mhz: [0, 700, 700], gpu_temp: [40, 41, 41], gpu_vram_temp: [50, 50, 50], gpu_w: [40, 41, 42] } },
    profiles: [
      { name: "stock", builtin: true, risky: false, tune: {} },
      { name: "performance", builtin: true, risky: false, tune: clone(perfTune) },
      { name: "custom", builtin: false, risky: false, tune: {} },
      { name: "co-test", builtin: false, risky: true, confirmed: true, tune: { smu: { co_all: -5 } } }
    ]
  }
  return Object.assign(s, over || {})
}
const label = M.profileLabel
const note = (st, active, staged) => {
  const n = C.headerNote(st, active, staged || 0, {
    change: (n) => (n === 1 ? strings["cpu.note.change"].one : strings["cpu.note.change"].other).replace("%1", n),
    waiting: (n) => (n === 1 ? strings["cpu.note.waiting"].one : strings["cpu.note.waiting"].other).replace("%1", n),
    active: strings["cpu.note.active"], fork: strings["cpu.note.fork"], own: strings["cpu.note.own"],
    derived: strings["cpu.note.derived"], same: strings["cpu.note.same"] }, label, M.perCoreUntested)
  return n ? { text: n.parts.map((p) => p.text).join(""), kinds: n.parts.map((p) => p.kind).join(","), verdict: n.verdict } : null
}

test("subtitle: the active profile and where an edit goes, as the mockup words it", () => {
  const st = status()
  assert.equal(C.modelName(st), "Ryzen 5 8500G")
  assert.deepEqual(note(st, "performance"), { text: "Perf active · edits save a copy as Custom", kinds: "name,w,w,name", verdict: "" })
  assert.deepEqual(note(st, "performance", 1), { text: "Perf active · 1 change waiting for Apply", kinds: "name,w,a", verdict: "" })
  assert.equal(note(st, "performance", 2).text, "Perf active · 2 changes waiting for Apply")
  // Custom forked off Perf with one change: Custom in accent, "Perf + 1 change".
  const forked = status()
  forked.profiles[2].tune = clone(perfTune)
  forked.profiles[2].tune.cpu.max_mhz = 4800
  assert.deepEqual(note(forked, "custom"), { text: "Custom active · Perf + 1 change", kinds: "a,w,w", verdict: "" })
  forked.profiles[2].tune.gpu.max_mhz = 2200
  assert.equal(note(forked, "custom").text, "Custom active · Perf + 2 changes")
  // The owner's own profile: edits save to it, and its verdict.
  assert.equal(note(st, "co-test").text, "co-test active · edits save to it")
  assert.equal(note(st, "nope"), null)
})

test("tuneDiff and closestBuiltin: null, missing and empty are all 'not set'", () => {
  assert.equal(C.tuneDiff({ cpu: { a: null } }, {}), 0)
  assert.equal(C.tuneDiff({ smu: { co_cores: {} } }, { smu: {} }), 0)
  assert.equal(C.tuneDiff({ cpu: { a: 1 } }, { cpu: { a: 1.0 } }), 0)
  assert.equal(C.tuneDiff({ cpu: { a: 1, b: "x" } }, { cpu: { a: 2 } }), 2)
  assert.equal(C.tuneDiff({ smu: { co_cores: { 3: -5 } } }, {}), 1)
  const st = status()
  st.profiles[2].tune = clone(perfTune)
  assert.deepEqual(C.closestBuiltin(st, "custom"), { name: "performance", count: 0 })
})

test("tierClocks: the daemon's tier_mhz, else each tier's threads", () => {
  assert.deepEqual(C.tierClocks(status()), { fast: 4900, dense: 3100 })
  const st = status()
  st.cpu.reading.tier_mhz = { fast: 5087, dense: 3712 }
  assert.deepEqual(C.tierClocks(st), { fast: 5087, dense: 3712 })
  assert.deepEqual(C.tierClocks(null), { fast: null, dense: null })
})

test("the tier recorder: one sample per tick, read back at the history's times", () => {
  L.reset()
  L.record(997.5, 5000, 3000)
  L.record(997.5, 1, 1)
  L.record(999.5, 5100, null)
  assert.deepEqual(L.tierHistory([996.5, 997.5, 998.5, 999.5]), { fast: [NaN, 5000, NaN, 5100], dense: [NaN, 3000, NaN, NaN] })
  L.reset()
  assert.deepEqual(L.tierHistory([1, 2]), { fast: [NaN, NaN], dense: [NaN, NaN] })
  // The clock set back by an hour: what comes after it is recorded and found.
  L.record(5000, 4100, null)
  L.record(5001, 4200, null)
  L.record(1401, 4300, null)
  L.record(1402, 4400, null)
  assert.deepEqual(L.tierHistory([5000, 5001, 1401, 1402]).fast, [NaN, NaN, 4300, 4400])
  // Set forward: both sides of the step are there.
  L.record(9000, 4500, null)
  assert.deepEqual(L.tierHistory([1401, 1402, 9000]).fast, [4300, 4400, 4500])
})

test("the bottom slot at rest: the page's last edit until something else happens", () => {
  const words = { saved: strings["stage.event.saved"], stock: strings["stage.event.stock"] }
  assert.equal(C.editEvent("Max Zen 4", 4800, " MHz", "Custom", words), "Max Zen 4 → 4800 MHz · saved to Custom")
  assert.equal(C.editEvent("Max Zen 4", null, " MHz", "Custom", words), "Max Zen 4 → stock · saved to Custom")
  assert.equal(C.editEvent("Boost", "off", "", "", words), "Boost → off")
  L.reset()
  L.setEdit("Max Zen 4 → 4800 MHz · saved to Custom", "Applied \"performance\" at start", "Applied \"custom\"")
  const e = L.edit()
  assert.equal(C.slotText(e, "Applied \"performance\" at start"), e.text, "before the daemon answers")
  assert.equal(C.slotText(e, "Applied \"custom\""), e.text, "the edit's own echo")
  // No "Applied Perf at start" box: anything else that happened is the
  // panel's toast, and the slot is empty.
  assert.equal(C.slotText(e, "Applied \"max\""), "", "anything else that happened")
  assert.equal(C.slotText(null, "Applied \"max\""), "")
  assert.equal(C.slotText(null, ""), "")
})

test("slider readouts: value, unit and where it stands", () => {
  const w = { stock: "stock", spec: "spec", was: strings["cpu.readout.was"], held: "held until reboot", heldOwn: "until reboot" }
  const st = status()
  const tune = st.profiles[1].tune
  const max = M.cpuClockView(st, "max", tune, null, null, null)
  assert.deepEqual(M.rowReadout(max, "MHz", w), { figure: "5273", unit: "MHz", tail: "stock", kind: "rest", changed: false })
  // Max at stock above AMD's rating is the firmware's own ceiling.
  const fw = { ...w, firmwareMax: strings["cpu.readout.firmware_max"] }
  assert.equal(max.spec, 5000)
  assert.deepEqual(M.rowReadout(max, "MHz", fw), { figure: "5273", unit: "MHz", tail: "firmware max", kind: "rest", changed: false })
  assert.equal(M.rowReadout(M.cpuClockView(st, "max_dense", tune, null, null, null), "MHz", fw).tail, "stock", "Zen 4c sits on its rating")
  assert.notEqual(M.rowReadout(M.cpuClockView(st, "min", tune, null, null, null), "MHz", fw).tail, "firmware max", "Min has no rating")
  assert.equal(strings["cpu.readout.firmware_max_tip"].replace("%1", "5000"), "The firmware's own ceiling · AMD spec 5000 MHz")
  const set = M.cpuClockView(st, "max", { cpu: { max_mhz: 4800 } }, null, null, null)
  assert.deepEqual(M.rowReadout(set, "MHz", w), { figure: "4800", unit: "MHz", tail: "(stock 5273)", kind: "was", changed: true })
  // A power limit's stock is AMD's spec figure when nothing read it.
  const fast = M.limitView(st, "fast", "smu.fast_w", tune, null)
  assert.equal(M.rowReadout(fast, "W", w).tail, "spec")
  const staged = M.limitView(st, "fast", "smu.fast_w", tune, { "smu.fast_w": 100 })
  assert.deepEqual(M.rowReadout(staged, "W", w), { figure: "100", unit: "W", tail: "(spec 88)", kind: "was", changed: true })
  assert.equal(M.rowReadout({ value: 120, stock: 88, held: true }, "W", w).kind, "held")
  // The GPU's: set off stock says stock; a firmware move keeps its own note.
  const gw = { stock: "stock", was: strings["cpu.readout.was"] }
  assert.deepEqual(G.readout(150, 150, false, false, "W", gw, ""), { figure: "150", unit: "W", tail: "stock", kind: "rest", changed: false })
  assert.deepEqual(G.readout(170, 150, true, true, "W", gw, ""), { figure: "170", unit: "W", tail: "(stock 150)", kind: "was", changed: true })
  assert.deepEqual(G.readout(2200, 2400, false, false, "MHz", gw, "firmware ceiling"),
    { figure: "2200", unit: "MHz", tail: "firmware ceiling", kind: "rest", changed: false })
})

test("the Apply bar says exactly what Apply leads to (a power limit holds until reboot; CO and GPU PL1 revert)", () => {
  const words = { holds: strings["stage.does.holds"], keep: strings["stage.does.keep"], both: strings["stage.does.both"], stock: "stock" }
  const labels = { "smu.fast_w": "PPT fast", "gpu.power_w": "Power (PL1)", co_core: "C%1", co_all: "CO all cores" }
  const st = status()
  const view = (changes) => M.stageBarView(st, { profile: "performance", changes: changes }, labels, words)
  assert.deepEqual(view({ "smu.fast_w": 100 }), { what: "PPT fast 88 → 100 W", does: "after Apply: holds until reboot", items: ["PPT fast 88 → 100 W"] })
  assert.equal(view({ "gpu.power_w": 170 }).what, "Power (PL1) 150 → 170 W")
  assert.equal(view({ "gpu.power_w": 170 }).does, "after Apply: 20 s to keep")
  assert.equal(view({ "smu.co_cores.3": -5 }).what, "C3 0 → −5")
  assert.equal(view({ "smu.co_cores.3": -5, "smu.fast_w": 100 }).does, "after Apply: 20 s to keep C3 · PPT fast holds until reboot")
  assert.doesNotMatch(view({ "smu.fast_w": 100 }).does, /20 s|revert/, "never a revert window for a limit stock can't restore")
  // With the PM table (stock readable) a limit reverts like the rest.
  const readable = status({ caps: { smu: true, gpu: true, pm_table: true }, smu: { applied: {}, limits: null, stock: { fast_limit: 88 }, needs_reboot: [] } })
  assert.equal(M.stageBarView(readable, { changes: { "smu.fast_w": 100 } }, labels, words).does, "after Apply: 20 s to keep")
  assert.deepEqual(view({}), { what: "", does: "", items: [] })
  // Staged on another profile than the one that runs: from its own values,
  // not from those that are on now.
  const other = status({ smu: { applied: { slow_w: 150 }, limits: null, stock: null, needs_reboot: [] } })
  other.profiles.push({ name: "mine", tune: { smu: { fast_w: 120, co_cores: { 3: -10 } }, gpu: { power_w: 160 } } })
  const mine = (changes) => M.stageBarView(other, { profile: "mine", changes: changes }, labels, words).what
  assert.equal(mine({ "smu.fast_w": 100, "smu.co_cores.3": -15, "gpu.power_w": 170 }), "PPT fast 120 → 100 W · C3 −10 → −15 · Power (PL1) 160 → 170 W")
  assert.equal(mine({ "smu.slow_w": 90, "gpu.min_mhz": 900 }), "PPT slow 88 → 90 W · GPU min → 900 MHz")
  assert.equal(M.stageBarView(other, { profile: "performance", changes: { "smu.slow_w": 90 } }, labels, words).what, "PPT slow 150 → 90 W", "the running one's: what is in force")
  other.profiles.push({ name: "plain", tune: {} })
  assert.equal(M.stageBarView(other, { profile: "plain", changes: { "gpu.power_w": 170 } }, labels, words).what, "Power (PL1) → 170 W")
})

test("the live chart's strips: CPU tiers against the max clock, Tctl, PPT; GPU clock, two temps, PL1", () => {
  const st = status()
  const cpu = M.cpuStrips(st, st.profiles[1].tune, { fast: [5000, 5100, NaN], dense: [3000, 3100, NaN] }, {})
  assert.deepEqual(cpu.map((s) => s.key), ["clock", "temp", "power"])
  assert.equal(cpu[0].limitAt, 5273)
  // Labelled as Home's CPU card: "Zen 4 5100 · Zen 4c 3100 MHz / 5273 max", Zen 4c dashed.
  assert.deepEqual(cpu[0].now, [["Zen 4", "w"], ["5100", "n"], ["·", "w"], ["Zen 4c", "w"], ["3100", "n"], ["MHz", "w"]], "the newest recorded tier clocks")
  assert.deepEqual(cpu[0].lim, [["/", "w"], ["5273", "n"], ["max", "w"]])
  assert.deepEqual(cpu[0].names, ["Zen 4", "Zen 4c"])
  assert.equal(cpu[0].dash2, true)
  assert.deepEqual(cpu[1].lim, [["/", "w"], ["95", "n"], ["limit", "w"]])
  // "12 W pkg / 88 PPT spec": the PPT is AMD's figure while nothing read the firmware's.
  assert.deepEqual(cpu[2].now.slice(-2), [["W", "w"], ["pkg", "w"]])
  assert.deepEqual(cpu[2].lim, [["/", "w"], ["88", "n"], ["PPT", "w"], ["spec", "w"]])
  const pptSet = M.cpuStrips(st, { smu: { fast_w: 100 } }, { fast: [], dense: [] }, {})
  assert.deepEqual(pptSet[2].lim, [["/", "w"], ["100", "n"], ["PPT", "w"]], "a set PPT is no spec figure")
  // A part with one core type: no tier names.
  const mono = status(); mono.cpu.knobs.has_dense = false
  const one = M.cpuStrips(mono, null, { fast: [4000], dense: [] }, {})
  assert.equal(one[0].now[0][1], "n", "no 'Zen 4' without a Zen 4c to tell it from")
  assert.deepEqual(one[0].names, [])
  const gpu = G.strips(st, null, {})
  assert.deepEqual(gpu[0].now, [["700", "n"], ["MHz", "w"]])
  assert.deepEqual(gpu[0].lim, [["/", "w"], ["2400", "n"], ["max", "w"]])
  // "41 °C · mem 50 °C / 100 trip": the memory in the readout, not drawn.
  assert.deepEqual(gpu[1].now, [["41", "n"], ["°C", "w"], ["·", "w"], ["mem", "w"], ["50", "n"], ["°C", "w"]])
  assert.equal(gpu[1].line2, false)
  assert.ok(gpu[1].values2.length > 0, "the memory series stays for a past sample's readout")
  assert.deepEqual(gpu[1].lim, [["/", "w"], ["100", "n"], ["trip", "w"]])
  assert.deepEqual(gpu[2].lim, [["/", "w"], ["150", "n"], ["PL1", "w"]])
  assert.deepEqual(G.stripExtra(st, strings["gpu.chart.awake"]), [["0.65", "n"], ["V", "w"], ["·", "w"], ["awake", "w"], ["39", "n"], ["%", "w"]])
  assert.deepEqual(G.clientsHint(st, null, 3, {}), [["VRAM", "w"], ["0.8", "n"], ["/", "w"], ["8.0", "n"], ["GiB", "w"], ["·", "w"], ["3", "n"], ["apps", "w"]])
  // Without Resizable BAR the card's size is unknown: the figure alone, not
  // "3.2 / 3.2 GiB", which reads as a full card.
  const noBar = { gpu: { reading: { vram_used_mib: 3277, vram_total_mib: null } } }
  assert.deepEqual(G.clientsHint(noBar, { gpu: { resizable_bar: false, vram_bar_gib: 0.25 } }, 0, {}), [["VRAM", "w"], ["3.2", "n"], ["GiB", "w"]])
  assert.deepEqual(G.clientsHint(noBar, null, 0, {}), [["VRAM", "w"], ["3.2", "n"], ["GiB", "w"]], "before info.json is read")
})

test("the pages: every control kept, the keyboard follows the drawn order", () => {
  const read = (f) => fs.readFileSync(path.join(__dirname, "..", f), "utf8")
  const cpu = read("pages/Cpu.qml")
  for (const id of ["chartBox", "stateMore", "modeSeg", "governorSeg", "boostSeg", "eppSeg", "smtSeg", "cstateSeg",
    "clockItems", "limitMore", "limitItems", "coreBox", "coStepper", "testRow", "searchRow", "slot.discardItem", "slot.applyItem"])
    assert.match(cpu, new RegExp(id.replace(".", "\\.")), "CPU keeps " + id)
  for (const key of ["cpu.pstate_mode", "cpu.governor", "cpu.epp", "cpu.boost", "cpu.smt", "cpu.idle_max"])
    assert.ok(cpu.includes("\"" + key + "\""), "CPU edits " + key)
  const order = cpu.match(/^  focusables: [^]*?\]\)$/m)[0]
  assert.ok(order.indexOf("chartBox") < order.indexOf("modeSeg") && order.indexOf("limitItems") < order.indexOf("coreBox")
    && order.indexOf("searchRow") < order.indexOf("slot.applyItem"), "top to bottom")
  const gpu = read("pages/Gpu.qml")
  for (const id of ["chartBox", "powerSlider", "maxSlider", "minSlider", "profileSeg", "testRow", "slot.discardItem", "slot.applyItem"])
    assert.match(gpu, new RegExp(id.replace(".", "\\.")), "GPU keeps " + id)
  for (const key of ["gpu.power_w", "gpu.max_mhz", "gpu.min_mhz", "gpu.power_profile"]) assert.ok(gpu.includes("\"" + key + "\""), "GPU edits " + key)
  // No "Live charts" section left; the slider-note rule stays in LimitSlider.
  assert.doesNotMatch(cpu + gpu, /cpu\.history"|gpu\.history"/)
  assert.match(read("components/LimitSlider.qml"), /Model\.sliderNote\(/)
})

// The CPU and GPU pages have no collapsible Sections: everything is open
// (SectionLine), as the owner's mockup draws them.
test("the CPU and GPU pages are always open: no collapsed sections", () => {
  for (const page of ["Cpu.qml", "Gpu.qml"]) {
    const qml = fs.readFileSync(path.join(__dirname, "../pages", page), "utf8")
    assert.equal((qml.match(/^\s+Section \{$/gm) || []).length, 0, page + " has no collapsed sections")
    assert.ok((qml.match(/^\s+SectionLine \{$/gm) || []).length >= 3, page + " names its sections")
  }
})
