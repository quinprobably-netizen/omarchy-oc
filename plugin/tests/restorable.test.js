require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const M = require("../Model.js")
const Shared = require("../lib/shared.js")
const Auto = require("../lib/auto.js")

// The SMU part of /run/omarchy-oc/status.json on the 8500G (2026-12-11):
// the PM table is readable, but STAPM reads 0 both now and at first start,
// so the daemon (src/smu.rs `lim`) has no stock value to send for it. An
// earlier profile left 110 W in the firmware; it stays in smu.applied and
// in needs_reboot. The other limits have a real stock value.
function smu() {
  return {
    applied: {
      co_all: null, co_cores: { 0: -45, 1: -45, 2: -45, 3: -45, 4: -35, 5: -40 },
      edc_a: null, fast_w: null, slow_w: null, soc_edc_a: null, soc_tdc_a: null,
      stapm_w: 110, tctl_c: null, tdc_a: null
    },
    limits: {
      edc_limit: 250.00001525878906, edc_value: 84.2, fast_limit: 1000.0000610351562, fast_value: 43.1,
      slow_limit: 1000.0000610351562, slow_value: 41.9, soc_edc_limit: 50.000003814697266, soc_edc_value: 11.2,
      soc_tdc_limit: 35.0, soc_tdc_value: 7.8, stapm_limit: 0.0, stapm_value: 0.0, table_version: 4980745,
      tctl_limit: 95.0, tctl_value: 55.7, tdc_limit: 180.00001525878906, tdc_value: 21.6
    },
    needs_reboot: ["stapm"],
    stock: {
      edc_limit: 250.00001525878906, edc_value: 84.4, fast_limit: 1000.0000610351562, fast_value: 40.8,
      slow_limit: 1000.0000610351562, slow_value: 18.4, soc_edc_limit: 50.000003814697266, soc_edc_value: 10.9,
      soc_tdc_limit: 35.0, soc_tdc_value: 6.5, stapm_limit: 0.0, stapm_value: 0.0, table_version: 4980745,
      tctl_limit: 95.0, tctl_value: 49.8, tdc_limit: 180.00001525878906, tdc_value: 20.6
    }
  }
}

function smuTune(over) {
  var t = { co_all: null, co_cores: {}, edc_a: null, fast_w: null, slow_w: null, soc_edc_a: null,
    soc_tdc_a: null, stapm_w: null, tctl_c: null, tdc_a: null }
  for (var k in over) t[k] = over[k]
  return t
}

function profile(name, builtin, risky, smuOver, gpu) {
  return { name: name, builtin: builtin, risky: risky,
    tune: { smu: smuTune(smuOver || {}), cpu: {}, gpu: gpu || {}, fans: {}, platform: {} } }
}

// The live status's shape, trimmed: profiles as on this box ("max" sets
// PPT, STAPM, Tctl and a GPU raise; "auto-co" Curve Optimizer only), plus
// "stapm-only" for a batch made only of a limit with no stock.
function status(over) {
  var st = {
    event: "status", time: 1000, active: "auto-co", base: "auto-co",
    auto_profile: null, auto_switch: false, boot_apply: false,
    pending: null, message: "", alert: null, confirm_seconds: 10,
    caps: { smu: true, gpu: true, fans: true, pm_table: true, pm_error: null, smu_error: null, smu_family: "Phoenix" },
    cpu: { model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics", reading: { mhz_avg: 4500, temp: 60, package_w: 40 }, knobs: {}, cores: [] },
    gpu: { name: "Arc A580", stock_power_w: 150, reading: { act_mhz: 2400, temp: 50, power_w: 100 }, knobs: {} },
    smu: smu(),
    profiles: [
      profile("stock", true, false),
      profile("balanced", true, false),
      profile("max", true, true, { fast_w: 120, slow_w: 110, stapm_w: 110, tctl_c: 95 }, { power_w: 190, min_mhz: 1500 }),
      profile("auto-co", false, true, { co_cores: { 0: -45, 1: -45, 2: -45, 3: -45, 4: -35, 5: -40 } }),
      profile("stapm-only", false, true, { stapm_w: 100 }),
      profile("ppt-only", false, true, { fast_w: 120 })
    ],
    rules: []
  }
  for (var k in over) st[k] = over[k]
  return st
}

// ---- the predicate --------------------------------------------------------

// This box's firmware reports a PPT of 1000 W: no limit. A quarter of that
// is above the 200 W the daemon takes, so the track ran from 250 to 200 and
// every drag staged 250 W, which the daemon refuses.
test("a stock limit past the daemon's bounds leaves the slider its full range", () => {
  for (const stem of ["fast", "slow"]) {
    const v = M.limitView(status(), stem, "smu." + stem + "_w", null, null)
    assert.deepEqual([v.min, v.max], [10, 200], stem)
    assert.equal(Math.round(v.stock), 1000)
  }
  // EDC's 250 A is the bound itself, whatever the float says: scaled as ever.
  const edc = M.limitView(status(), "edc", "smu.edc_a", null, null)
  assert.deepEqual([edc.min, edc.max], [63, 250])
})

test("restorable: a limit with a stock value > 0 that is not held can be put back", () => {
  const st = status()
  assert.equal(Shared.restorable(st, "smu.fast_w"), true)
  assert.equal(Shared.restorable(st, "smu.tctl_c"), true)
  assert.equal(M.restorable(st, "smu.soc_tdc_a"), true)
})

test("restorable: a stock of 0 or a field in needs_reboot cannot be put back", () => {
  const st = status()
  assert.equal(Shared.restorable(st, "smu.stapm_w"), false, "stock 0 and in needs_reboot")
  // Stock 0 alone (nothing held yet) is already enough.
  const fresh = status({ smu: Object.assign(smu(), { needs_reboot: [], applied: {} }) })
  assert.equal(Shared.restorable(fresh, "smu.stapm_w"), false)
  // In needs_reboot alone (the SMU refused the restore) too.
  const refused = status({ smu: Object.assign(smu(), { needs_reboot: ["fast"] }) })
  assert.equal(Shared.restorable(refused, "smu.fast_w"), false)
  // Accepts the stem and the bare tune field as well.
  assert.equal(Shared.restorable(st, "stapm"), false)
  assert.equal(Shared.restorable(st, "stapm_w"), false)
})

test("restorable: no PM table or no stock set means no SMU limit comes back", () => {
  assert.equal(Shared.restorable(status({ caps: { smu: true, pm_table: false } }), "smu.fast_w"), false)
  assert.equal(Shared.restorable(status({ smu: Object.assign(smu(), { stock: null }) }), "smu.fast_w"), false)
  const missing = smu(); delete missing.stock.tdc_limit
  assert.equal(Shared.restorable(status({ smu: missing }), "smu.tdc_a"), false, "field missing from the stock set")
})

test("restorable: Curve Optimizer and non-SMU keys always come back", () => {
  const st = status({ caps: { smu: true, pm_table: false } })
  assert.equal(Shared.restorable(st, "smu.co_all"), true)
  assert.equal(Shared.restorable(st, "smu.co_cores.3"), true)
  assert.equal(Shared.restorable(st, "gpu.power_w"), true)
})

test("unrestorableLimits: the limits a tune sets that only a reboot undoes", () => {
  const st = status()
  assert.deepEqual(Shared.unrestorableLimits(st, M.profileEntry(st, "max").tune), ["smu.stapm_w"])
  assert.deepEqual(Shared.unrestorableLimits(st, M.profileEntry(st, "auto-co").tune), [])
  assert.deepEqual(Shared.unrestorableLimits(st, M.profileEntry(st, "ppt-only").tune), [])
})

// ---- OC-1: Keep/Revert ----------------------------------------------------

// The daemon's window for a batch only a reboot undoes: kind "confirm".
function confirming(over) {
  return status(Object.assign({ active: "stapm-only",
    pending: { profile: "stapm-only", previous: "auto-co", remaining: 9, kind: "confirm", stays: ["stapm"] } }, over || {}))
}

test("OC-1: a confirm window counts down to a confirmation, with nothing to revert", () => {
  const st = confirming()
  const info = M.pendingInfo(st)
  assert.equal(info.confirm, true)
  assert.equal(info.stays, "STAPM")
  assert.equal(M.barLabel(st, true, "Temps"), "CONFIRMS 9s · STAPM stays")
  assert.notEqual(M.pendingFraction(st), null, "the countdown is real")
  const tip = M.tooltip(st, true, "")
  assert.match(tip, /confirms in 9 s/)
  assert.match(tip, /STAPM stays until reboot/)
  assert.doesNotMatch(tip, /keep within|Revert|held until reboot/)
  const t = (k) => k
  assert.equal(M.pendingLine(info, false, t), "STAPM stays until reboot · confirms in 9 s")
  assert.equal(M.pendingLine(info, true, t), "STAPM stays · confirms in 9 s")
  const home = M.homeStatus(st, t, null, null)
  assert.equal(home.eyebrow, "Trying out")
  assert.equal(home.sub, "STAPM stays until reboot · confirms in 9 s")
  assert.notEqual(home.pending.frac, null)
})

test("OC-1: several limits that stay take the plural", () => {
  const info = M.pendingInfo(confirming({ pending: { profile: "stapm-only", previous: "auto-co", remaining: 9, kind: "confirm", stays: ["stapm", "fast"] } }))
  const t = (k) => k
  assert.equal(M.pendingLine(info, false, t), "STAPM, PPT fast stay until reboot · confirms in 9 s")
  assert.equal(M.pendingLine(info, true, t), "STAPM, PPT fast stay · confirms in 9 s")
})

test("OC-1: the daemon says what stays in a Keep window", () => {
  // An in-place edit: previous is the same profile, whose saved tune already
  // holds the new values, so only the daemon knows what Revert puts back.
  const back = status({ active: "stapm-only", pending: { profile: "stapm-only", previous: "stapm-only", remaining: 9, kind: "keep", stays: [] } })
  assert.equal(M.pendingInfo(back).stays, "")
  assert.equal(M.pendingLine(M.pendingInfo(back), false, (k) => k), "Keep \"stapm-only\"? Reverts in 9 s · Enter keeps")
  const mixed = status({ active: "max", pending: { profile: "max", previous: "max", remaining: 9, kind: "keep", stays: ["stapm"] } })
  assert.equal(M.pendingInfo(mixed).stays, "STAPM")
})

test("OC-1: an older daemon's window (no kind) still reverts, so it reads as a Keep window", () => {
  const st = status({ active: "stapm-only", pending: { profile: "stapm-only", previous: "auto-co", remaining: 9 } })
  const info = M.pendingInfo(st)
  assert.equal(info.confirm, false)
  assert.equal(M.pendingLine(info, false, (k) => k), "Keep \"stapm-only\"? Reverts in 9 s; STAPM stays until reboot · Enter keeps")
})

// ---- the active profile's own held limits ---------------------------------

test("held: the active profile's own limit is no to-do and gets no ↻", () => {
  const st = status({ active: "stapm-only" })
  assert.equal(M.heldUntilReboot(st), "")
  assert.equal(M.barLabel(st, true, "Icon"), M.profileIcon("stapm-only"))
  assert.doesNotMatch(M.tooltip(st, true, ""), /held until reboot|↻/)
  assert.equal(M.homeStatus(st, (k) => k, null, null).items.find((i) => i.key === "held"), undefined)
})

test("held: a limit left by a profile no longer active keeps both", () => {
  const st = status({ active: "auto-co" })
  assert.equal(M.heldUntilReboot(st), "STAPM")
  assert.equal(M.barLabel(st, true, "Icon"), M.profileIcon("auto-co") + " ↻")
  assert.match(M.tooltip(st, true, ""), /CPU limits held until reboot: STAPM/)
})

test("held: beside its own, only the earlier profile's limits are listed", () => {
  const st = status({ active: "stapm-only", smu: Object.assign(smu(), { applied: { stapm_w: 100, fast_w: 120 }, needs_reboot: ["stapm", "fast"] }) })
  assert.equal(M.heldUntilReboot(st), "PPT fast")
  const held = M.homeStatus(st, (k) => k, null, null).items.find((i) => i.key === "held")
  assert.equal(held.title, "CPU power limit still 120 W")
})

// ---- what a profile row says applying it does -----------------------------

test("rows: a batch only a reboot undoes offers no revert", () => {
  const row = M.homeProfiles(status(), (k) => k).mine.find((r) => r.name === "stapm-only")
  assert.match(row.tip, /STAPM stays until reboot · confirms in 10 s/)
  assert.doesNotMatch(row.tip, /keep or revert/)
  const mixed = M.homeProfiles(status(), (k) => k).builtins.find((r) => r.name === "max")
  assert.match(mixed.tip, /10 s to keep or revert · STAPM stays until reboot/)
})

test("rows: a confirmed profile opens no window, so nothing to keep", () => {
  const st = status()
  for (const p of st.profiles) p.confirmed = true
  const rows = M.homeProfiles(st, (k) => k)
  for (const r of rows.mine.concat(rows.builtins)) assert.doesNotMatch(r.tip, /to keep|confirms in/, r.name)
  assert.match(rows.mine.find((r) => r.name === "stapm-only").tip, /STAPM stays until reboot/)
})

test("safety: the boot tip does not require pressing Keep for a reboot-only profile", () => {
  assert.match(require("../i18n/en.json")["safety.boot.tip"], /only a reboot undoes/)
})

test("OC-1: a mixed pending batch keeps the countdown and names what stays", () => {
  const st = status({ active: "max", pending: { profile: "max", previous: "auto-co", remaining: 7 } })
  const info = M.pendingInfo(st)
  assert.equal(info.confirm, false)
  assert.equal(info.stays, "STAPM")
  assert.equal(M.barLabel(st, true, "Temps"), "KEEP 7s · STAPM stays")
  assert.notEqual(M.pendingFraction(st), null)
  const t = (k) => k
  assert.equal(M.pendingLine(info, false, t), "Keep \"Max\"? Reverts in 7 s; STAPM stays until reboot · Enter keeps")
  assert.match(M.tooltip(st, true, ""), /keep within 7 s/)
  assert.match(M.tooltip(st, true, ""), /STAPM stays until reboot/)
})

test("OC-1: a limit the previous profile also sets is reverted to its value", () => {
  // "max" → "stapm-only": revert sends max's 110 W STAPM again, a real revert.
  const st = status({ active: "stapm-only", pending: { profile: "stapm-only", previous: "max", remaining: 5 } })
  const info = M.pendingInfo(st)
  assert.equal(info.confirm, false)
  assert.equal(info.stays, "")
  assert.equal(M.barLabel(st, true, "Temps"), "KEEP 5s")
})

test("OC-1: a restorable batch (Curve Optimizer, readable PPT) keeps the plain countdown", () => {
  for (const name of ["auto-co", "ppt-only"]) {
    const st = status({ active: name, pending: { profile: name, previous: "balanced", remaining: 4 } })
    const info = M.pendingInfo(st)
    assert.equal(info.confirm, false, name)
    assert.equal(info.stays, "", name)
    assert.equal(M.barLabel(st, true, "Temps"), "KEEP 4s", name)
    assert.equal(M.pendingLine(info, false, (k) => k), "Keep \"" + M.profileLabel(name) + "\"? Reverts in 4 s · Enter keeps")
  }
})

test("OC-1: the stage bar says a staged STAPM holds until reboot (stock 0, held)", () => {
  const st = status()
  const v = M.stageBarView(st, { profile: "auto-co", changes: { "smu.stapm_w": 100 } }, {}, {})
  assert.equal(v.does, "after Apply: holds until reboot")
  const mixed = M.stageBarView(st, { profile: "auto-co", changes: { "smu.stapm_w": 100, "smu.fast_w": 120 } }, {}, {})
  assert.equal(mixed.does, "after Apply: 10 s to keep PPT fast · STAPM holds until reboot")
  const ppt = M.stageBarView(st, { profile: "auto-co", changes: { "smu.fast_w": 120 } }, {}, {})
  assert.equal(ppt.does, "after Apply: 10 s to keep")
})

test("OC-1/OC-9: arming follows the per-field rule, not the table's presence", () => {
  const st = status()
  assert.equal(M.armBeforeApply(st, "max"), true, "max sets STAPM, which cannot come back")
  assert.equal(M.armBeforeApply(st, "stapm-only"), true)
  assert.equal(M.armBeforeApply(st, "ppt-only"), false, "PPT fast has a stock value")
  assert.equal(M.armBeforeApply(st, "auto-co"), false, "active, and CO only")
  assert.equal(M.rowAction(st, "max", ""), "arm")
  assert.equal(M.rowAction(st, "max", "max"), "apply")
  const row = M.homeProfiles(st, (k) => k).builtins.find((r) => r.name === "max")
  assert.equal(row.arms, true)
  assert.match(row.tip, /STAPM stays until reboot/)
})

test("auto: a fallback/revert hint follows the per-field rule", () => {
  const st = status({ active: "max" })
  assert.equal(Auto.limitsStickOnFallback(st), true, "max's STAPM sticks")
  const st2 = status({ active: "ppt-only", smu: Object.assign(smu(), { needs_reboot: [], applied: { fast_w: 120 } }) })
  st2.profiles = st2.profiles.filter((p) => p.name !== "max" && p.name !== "stapm-only")
  assert.equal(Auto.limitsStickOnFallback(st2), false, "no profile sets a limit without a stock value")
})

// ---- OC-2: limit readout --------------------------------------------------

test("OC-2: a table limit of 0 is unknown; the held row shows the applied 110 W", () => {
  const st = status()
  const v = M.limitView(st, "stapm", "smu.stapm_w", M.profileEntry(st, "auto-co").tune, null)
  assert.equal(v.value, 110)
  assert.equal(v.stock, null, "a stock reading of 0 is no stock")
  assert.equal(v.held, true)
  const ro = M.limitReadout(v, " W", { held: "held until reboot", heldUnknown: "unknown", stock: "stock", spec: "%1 spec", boot: "%1 stock", now: "%1 now" })
  assert.equal(ro.readout, "110 W")
  assert.equal(ro.note, "held until reboot")
  assert.equal(M.limitRow(st.smu, "stapm").value, null)
  assert.equal(M.limitRow(st.smu, "stapm").stock, null)
})

test("OC-2: Home's held line uses the applied STAPM watts", () => {
  const st = status()
  const home = M.homeStatus(st, (k) => k, null, null)
  const held = home.items.find((i) => i.key === "held")
  assert.ok(held)
  assert.equal(held.title, "CPU power limit still 110 W")
})

// ---- OC-5: reset link ------------------------------------------------------

test("OC-5: an unrestorable SMU limit offers no one-click reset", () => {
  const st = status()
  const words = { reset: "Back to stock", afterReboot: "Back to stock after reboot" }
  assert.deepEqual(M.limitReset(st, "smu.stapm_w", true, words), { text: "", tip: "Back to stock after reboot" })
  assert.deepEqual(M.limitReset(st, "smu.fast_w", true, words), { text: "Back to stock", tip: "" })
  assert.deepEqual(M.limitReset(st, "smu.fast_w", false, words), { text: "", tip: "" })
})

// ---- OC-9: bar right-click -------------------------------------------------

test("OC-9: right-click arms a favourite that needs two clicks instead of applying it", () => {
  const st = status()
  assert.deepEqual(M.barRightClick(st, "auto-co,max,balanced"), { action: "arm", name: "max" })
  assert.deepEqual(M.barRightClick(status({ active: "max" }), "auto-co,max,balanced"), { action: "apply", name: "balanced" })
  assert.deepEqual(M.barRightClick(st, ""), { action: "none", name: "" })
  assert.deepEqual(M.barRightClick(st, "auto-co"), { action: "none", name: "auto-co" }, "the active one again")
})

test("en.json carries every new sentence, worded as Model's fallbacks", () => {
  const strings = require("../i18n/en.json")
  const t = (k) => (strings[k] !== undefined ? strings[k] : k)
  const only = confirming()
  const many = confirming({ pending: { profile: "stapm-only", previous: "auto-co", remaining: 9, kind: "confirm", stays: ["stapm", "fast"] } })
  const mixed = status({ active: "max", pending: { profile: "max", previous: "auto-co", remaining: 7 } })
  const plain = status({ active: "auto-co", pending: { profile: "auto-co", previous: "balanced", remaining: 4 } })
  for (const st of [only, many, mixed, plain]) {
    const info = M.pendingInfo(st)
    for (const compact of [false, true]) assert.equal(M.pendingLine(info, compact, t), M.pendingLine(info, compact, (k) => k))
    assert.equal(M.homeStatus(st, t, null, null).sub, M.homeStatus(st, (k) => k, null, null).sub)
  }
  assert.equal(strings["home.row.held"].replace("%1", "STAPM"), "STAPM stays until reboot")
  assert.equal(strings["home.row.armed"].replace("%1", "STAPM"), "click again to apply · STAPM stays until reboot")
  assert.equal(strings["cpu.readout.reset_reboot"], "Back to stock after reboot")
})
