require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("fs")
const path = require("path")
const M = require("../Model.js")

// The live status (profile "performance", Auto off) at the moment the CPU
// page's slider notes were missing, trimmed to what the rows read: no
// PM table, nothing applied, the profile leaves every clock and limit to
// firmware.
const live = {
  active: "performance", base: "stock",
  caps: { smu: true, gpu: true, fans: true, pm_table: false, smu_error: null, smu_family: "Phoenix" },
  cpu: {
    model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics",
    reading: { mhz_avg: 3984, mhz_max: 5250, package_w: 24.253222115936847, temp: 45.25, util: 6.4 },
    knobs: {
      boost: true, epp: "performance", governor: "performance", has_dense: true,
      hw_max_mhz: 5273.0, hw_min_mhz: 404.0, max_mhz: 5273.0, max_mhz_dense: 5273.0,
      min_mhz: 2394.0, nonlinear_mhz: 2394.0, pstate_mode: "active", smt: "on"
    }
  },
  smu: {
    applied: { co_all: null, co_cores: {}, edc_a: null, fast_w: null, slow_w: null, soc_edc_a: null,
      soc_tdc_a: null, stapm_w: null, tctl_c: null, tdc_a: null },
    limits: null, needs_reboot: [], stock: null
  },
  profiles: [{
    name: "performance",
    tune: {
      cpu: { boost: true, epp: null, governor: "performance", idle_max: null, max_mhz: null,
        max_mhz_dense: null, min_mhz: null, pstate_mode: null, smt: null },
      smu: { co_all: null, co_cores: {}, edc_a: null, fast_w: null, slow_w: null, soc_edc_a: null,
        soc_tdc_a: null, stapm_w: null, tctl_c: null, tdc_a: null }
    }
  }]
}

const words = {
  held: "held until reboot", heldUnknown: "unknown", heldOwn: "until reboot", stock: "stock",
  spec: "%1 spec", boot: "%1 stock", driverMaxTip: "%1 MHz is the driver's maximum; AMD rates %2",
  driverDefault: "driver default", now: "%1 now", specTip: "%1 is AMD's published figure"
}

// The rows of the live CPU page, each as {readout, note} plus what the
// slider gets for its reset link.
function cpuRows(st, stagedChanges) {
  const tune = M.profileEntry(st, st.active).tune
  const rows = []
  for (const which of ["max", "max_dense", "min"]) {
    const view = M.cpuClockView(st, which, tune, null, null, stagedChanges)
    rows.push({ name: which, lines: M.clockReadout(view, words), view: view })
  }
  for (const [stem, key, unit] of [["fast", "smu.fast_w", " W"], ["slow", "smu.slow_w", " W"],
    ["tctl", "smu.tctl_c", " °C"], ["tdc", "smu.tdc_a", " A"], ["edc", "smu.edc_a", " A"]]) {
    const view = M.limitView(st, stem, key, tune, stagedChanges)
    rows.push({ name: stem, lines: M.limitReadout(view, unit, words), view: view })
  }
  return rows
}

test("live status (performance): every CPU row has a second line", () => {
  const notes = Object.fromEntries(cpuRows(live, null).map((r) => [r.name, r.lines.note]))
  assert.deepEqual(notes, {
    max: "5000 MHz spec", max_dense: "stock", min: "driver default",
    fast: "stock · 24 W now", slow: "stock · 24 W now", tctl: "stock", tdc: "stock", edc: "stock"
  })
})

test("sliderNote: the note row is shown from the slider's own state", () => {
  assert.deepEqual(M.sliderNote(false, "5000 MHz spec", "", null, true), { row: true, note: true, reset: false })
  assert.deepEqual(M.sliderNote(false, "", "reset", 120, true), { row: true, note: false, reset: true })
  assert.deepEqual(M.sliderNote(false, "88 W spec", "reset", 120, true), { row: true, note: true, reset: true })
  // No value set: no reset link; a disabled control offers none either.
  assert.deepEqual(M.sliderNote(false, "", "reset", null, true), { row: false, note: false, reset: false })
  assert.deepEqual(M.sliderNote(false, "", "reset", 120, false), { row: false, note: false, reset: false })
  // Staged: the staged word takes the slot.
  assert.deepEqual(M.sliderNote(true, "5000 MHz spec", "reset", 120, true), { row: false, note: true, reset: true })
})

// The bug: LimitSlider's note row was `visible: !stagedNow && (noteText.visible
// || resetLink.visible)`. An Item's `visible` reads its *effective*
// visibility, false while any ancestor is hidden, so once the row went
// hidden (a moment staged, a drag past `stagedFrom`, or the page built or
// sitting under a hidden ancestor: the panel closed when the status
// arrived) its children read invisible, the row's binding stayed false,
// and the note never came back, though `note` itself was right.
test("live status: the note row comes back after a stage is cleared", () => {
  const staged = { "smu.fast_w": 100, "smu.slow_w": 100, "smu.tctl_c": 90, "smu.tdc_a": 70,
    "smu.edc_a": 140, "cpu.max_mhz": 5000, "cpu.min_mhz": 2000 }
  const shown = (stagedChanges) => cpuRows(live, stagedChanges).map((r) => {
    const n = M.sliderNote(!!r.view.staged, r.lines.note, r.view.set ? "reset" : "", r.view.value, true)
    return [r.name, n.row]
  })
  assert.ok(shown(null).every(([, row]) => row), "at rest every row shows its note")
  assert.ok(shown({ changes: staged }.changes).filter(([n]) => n !== "max_dense").every(([, row]) => !row),
    "staged rows give the slot to the staged word")
  assert.ok(shown(null).every(([, row]) => row), "the notes are back once the stage is gone")
})

test("LimitSlider: no visibility binding reads a child's (effective) visible", () => {
  const src = fs.readFileSync(path.join(__dirname, "../components/LimitSlider.qml"), "utf8")
  assert.match(src, /Model\.sliderNote\(/)
  assert.doesNotMatch(src, /visible:[^\n]*\b(noteText|resetLink|stagedLabel)\.visible/)
})
