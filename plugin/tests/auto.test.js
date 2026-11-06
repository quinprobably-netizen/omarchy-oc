const test = require("node:test")
const assert = require("node:assert/strict")
const A = require("../lib/auto.js")
const M = require("../Model.js")

const status = {
  active: "stock", base: "balanced", auto_switch: true, auto_profile: "performance", boot_apply: true,
  rules: [
    { matcher: "steam-game", profile: "max" },
    { matcher: "process:blender*", profile: "performance" },
    { matcher: "gamemode", profile: "performance" },
  ],
  watchdog: { enabled: true, cpu_max_c: 98, gpu_max_c: 100, seconds: 5, on_errors: true, fallback: "stock" },
  confirm_seconds: 20,
}

test("ruleLabel names the three matcher kinds", () => {
  assert.equal(A.ruleLabel("steam-game"), "Any Steam game")
  assert.equal(A.ruleLabel("gamemode"), "GameMode games")
  assert.equal(A.ruleLabel("process:blender*"), "blender*")
  assert.equal(A.ruleLabel("process:llama-server"), "llama-server")
  assert.equal(A.ruleLabel("weird"), "weird")
  assert.equal(A.ruleLabel(null), "")
})

test("ruleRows keeps the daemon's order and index", () => {
  const rows = A.ruleRows(status)
  assert.deepEqual(rows.map(r => r.index), [0, 1, 2])
  assert.deepEqual(rows.map(r => r.label), ["Any Steam game", "blender*", "GameMode games"])
  assert.deepEqual(rows.map(r => r.profile), ["max", "performance", "performance"])
  assert.equal(rows[1].matcher, "process:blender*")
  assert.deepEqual(A.ruleRows(null), [])
  assert.deepEqual(A.ruleRows({ rules: null }), [])
})

test("matcherOptions: the two built-ins, then running programs, minus existing rules", () => {
  const procs = [{ name: "zsh" }, { name: "blender" }, { name: "bash" }, { name: "steam" }]
  const opts = A.matcherOptions(procs, status.rules)
  assert.deepEqual(opts.map(o => o.matcher), ["process:bash", "process:blender", "process:steam", "process:zsh"],
    "steam-game and gamemode already have rules; programs sorted")
  assert.deepEqual(opts.map(o => o.label), ["bash", "blender", "steam", "zsh"])
  const fresh = A.matcherOptions(procs, [])
  assert.deepEqual(fresh.slice(0, 2).map(o => o.matcher), ["steam-game", "gamemode"])
  assert.deepEqual(fresh.slice(0, 2).map(o => o.label), ["Any Steam game", "GameMode games"])
  assert.equal(fresh.length, 6)
})

test("matcherOptions degrades to the built-ins when the daemon has no processes request", () => {
  assert.deepEqual(A.matcherOptions(null, []).map(o => o.matcher), ["steam-game", "gamemode"])
  assert.deepEqual(A.matcherOptions("not a list", []).map(o => o.matcher), ["steam-game", "gamemode"])
})

test("matcherOptions drops junk, duplicates and over-long names", () => {
  const procs = [{ name: "bash" }, { name: "bash" }, {}, { name: 42 }, { name: "" }, { name: "x".repeat(300) }, { name: "a b" }]
  const opts = A.matcherOptions(procs, [])
  assert.deepEqual(opts.slice(2).map(o => o.label), ["a b", "bash", "x".repeat(A.NAME_MAX)])
  assert.equal(opts[2].matcher, "process:a b")
})

test("confirm window: 10, 20 and 60 s; anything else selects nothing", () => {
  assert.deepEqual(A.CONFIRM_OPTIONS.map(o => o.value), ["10", "20", "60"])
  assert.deepEqual(A.CONFIRM_OPTIONS.map(o => o.label), ["10 s", "20 s", "60 s"])
  assert.equal(A.confirmValue(status), "20")
  assert.equal(A.confirmValue({ confirm_seconds: 30 }), "")
  assert.equal(A.confirmValue(null), "")
  assert.equal(A.confirmSeconds("60"), 60)
  assert.equal(A.confirmSeconds("nope"), null)
})

test("watchdogLine describes the trip conditions", () => {
  assert.equal(A.watchdogLine(status.watchdog, "Stock"), "→ Stock if CPU ≥ 98° / GPU ≥ 100° for 5 s, or hardware errors")
  assert.equal(A.watchdogLine({ ...status.watchdog, on_errors: false }, "Stock"), "→ Stock if CPU ≥ 98° / GPU ≥ 100° for 5 s")
  assert.equal(A.watchdogLine({ ...status.watchdog, cpu_max_c: 97.5 }, "Stock"), "→ Stock if CPU ≥ 98° / GPU ≥ 100° for 5 s, or hardware errors")
  assert.equal(A.watchdogLine(null, "Stock"), "")
  assert.equal(A.watchdogLine({ ...status.watchdog, fallback: "<b>x</b>" }, M.plain("<b>x</b>")), "→ ‹b›x‹/b› if CPU ≥ 98° / GPU ≥ 100° for 5 s, or hardware errors")
})

test("watchdog edits overlay the status until it catches up", () => {
  const wd = status.watchdog
  assert.equal(A.watchdogShown({}, wd, "cpu_max_c"), 98)
  assert.equal(A.watchdogShown({ cpu_max_c: 95 }, wd, "cpu_max_c"), 95)
  assert.equal(A.watchdogShown({ cpu_max_c: 95 }, wd, "gpu_max_c"), 100)
  assert.equal(A.watchdogShown({}, null, "cpu_max_c"), A.WATCHDOG_BOUNDS.cpu_max_c[0])
  assert.equal(A.watchdogShown(null, null, "seconds"), A.WATCHDOG_BOUNDS.seconds[0])
  // Pruning: a key the daemon now reports at the edited value is dropped.
  assert.deepEqual(A.watchdogSettled({ cpu_max_c: 95, seconds: 5 }, wd), { cpu_max_c: 95 })
  assert.deepEqual(A.watchdogSettled({ cpu_max_c: 95 }, null), { cpu_max_c: 95 })
  assert.deepEqual(A.watchdogSettled(null, wd), {})
})

test("watchdog steps are clamped to the daemon's bounds", () => {
  assert.deepEqual(A.WATCHDOG_BOUNDS, { cpu_max_c: [60, 105], gpu_max_c: [60, 110], seconds: [1, 120] })
  assert.equal(A.watchdogClamp("cpu_max_c", 200), 105)
  assert.equal(A.watchdogClamp("gpu_max_c", 10), 60)
  assert.equal(A.watchdogClamp("seconds", 7.6), 8)
  assert.equal(A.watchdogClamp("nope", 7), 7)
})

test("profileOptions lists the daemon's profiles with their short labels", () => {
  const st = { profiles: [{ name: "stock" }, { name: "performance" }, { name: "custom" }] }
  assert.deepEqual(A.profileOptions(st, M.profileLabel), [
    { value: "stock", label: "Stock" }, { value: "performance", label: "Perf" }, { value: "custom", label: "custom" },
  ])
  assert.deepEqual(A.profileOptions(null, M.profileLabel), [])
  assert.deepEqual(A.profileOptions({ profiles: [{ name: "<i>" }] }, M.profileLabel), [{ value: "<i>", label: "‹i›" }])
})

test("profileOptions with icons: a built-in gets the Overview chip's glyph in front, a user profile none", () => {
  const st = { profiles: [{ name: "stock", builtin: true }, { name: "max", builtin: true }, { name: "co-test", builtin: false }, { name: "custom" }] }
  const opts = A.profileOptions(st, M.profileLabel, M.profileIcon)
  assert.deepEqual(opts.map(o => o.value), ["stock", "max", "co-test", "custom"])
  assert.equal(opts[0].label, M.profileIcon("stock") + " Stock")
  assert.equal(opts[1].label, M.profileIcon("max") + " Max")
  assert.equal(opts[2].label, "co-test", "no glyph on a user profile, as on the Overview chips")
  assert.equal(opts[3].label, "custom")
  assert.deepEqual(A.profileOptions(st, M.profileLabel).map(o => o.label), ["Stock", "Max", "co-test", "custom"], "no icon function: plain labels")
  // The rule pill shows the same text as the pickers.
  assert.equal(A.optionLabel(opts, "max"), M.profileIcon("max") + " Max")
  assert.equal(A.optionLabel(opts, "co-test"), "co-test")
  assert.equal(A.optionLabel(opts, "gone"), "gone", "an unknown value stands for itself")
  assert.equal(A.optionLabel(null, "x"), "x")
  assert.equal(A.optionLabel(opts, null), "")
  const fb = A.fallbackOptions({ profiles: [{ name: "stock", builtin: true, risky: false }, { name: "max", builtin: true, risky: true }] }, M.profileLabel, M.profileIcon)
  assert.deepEqual(fb, [{ value: "stock", label: M.profileIcon("stock") + " Stock" }], "the fallback picker carries the glyphs too")
})

test("the watchdog's strings: the broken CPU trip line, its fix, and what an error is", () => {
  const strings = require("../i18n/en.json")
  assert.equal(strings["auto.watchdog.cpu.cant"].replace("%1", A.CPU_TJMAX_C), "CPU trip can't fire: the CPU holds 95 °C")
  assert.equal(strings["auto.watchdog.cpu.set"].replace("%1", A.CPU_TJMAX_C), "Set 95 °C")
  assert.match(strings["auto.watchdog.cpu.at"], /^At %1 °C it trips on sustained full load/)
  // daemon.rs watchdog: on_errors counts machine checks and GPU hangs, and only on a risky profile.
  assert.equal(strings["auto.watchdog.errors.hint"], "MCE or GPU reset while risky")
  assert.equal(strings["auto.watchdog.cpuhint"], undefined, "the old footnote is gone")
})

test("hints are one short fact each (≤ 30 characters)", () => {
  const strings = require("../i18n/en.json")
  for (const k of ["auto.rules.hint", "auto.rules.hint.off", "auto.add.hint", "auto.boot.hint", "auto.safety.hint", "auto.confirm.hint", "auto.watchdog.errors.hint"]) {
    assert.ok(strings[k].length <= 30, k + " is " + strings[k].length + " characters: " + strings[k])
  }
})

test("chipRows: the Otherwise/Fall back chips as the Overview draws them", () => {
  const st = { profiles: [
    { name: "stock", builtin: true, risky: false }, { name: "max", builtin: true, risky: true, confirmed: false },
    { name: "co-test", builtin: false, risky: true, confirmed: true }, { name: "custom", builtin: false, risky: false }, { name: "" },
  ] }
  const rows = A.chipRows(st, M.profileLabel, M.profileIcon)
  assert.deepEqual(rows.map(r => r.name), ["stock", "max", "co-test", "custom"], "a nameless entry is dropped")
  assert.deepEqual(rows.map(r => r.label), ["Stock", "Max", "co-test", "custom"], "the label carries no glyph: Chip draws the icon itself")
  assert.deepEqual(rows.map(r => r.icon), [M.profileIcon("stock"), M.profileIcon("max"), "", ""], "only a built-in has an icon")
  assert.deepEqual(rows.map(r => r.builtin), [true, true, false, false])
  assert.deepEqual(rows.map(r => r.warn), [false, true, false, false], "never-kept risky profiles get the ring; a kept one does not")
  assert.ok(!("on" in rows[0]), "which chip is on is the page's: the list must not change with the base profile")
  assert.deepEqual(A.chipRows(null, M.profileLabel, M.profileIcon), [])
  assert.deepEqual(A.chipRows({ profiles: [{ name: "<b>" }] }, M.profileLabel).map(r => r.label), ["‹b›"], "a user profile name is neutralised")
  assert.equal(A.listChanged(rows, A.chipRows(st, M.profileLabel, M.profileIcon)), false, "a fresh status with the same profiles keeps the delegates")
})

test("fallbackChipRows: only profiles without overclock settings", () => {
  const st = { profiles: [
    { name: "stock", builtin: true, risky: false }, { name: "eco", builtin: true, risky: false }, { name: "max", builtin: true, risky: true },
    { name: "custom", risky: true }, { name: "quiet", risky: false },
  ] }
  assert.deepEqual(A.fallbackChipRows(st, M.profileLabel, M.profileIcon).map(r => r.name), ["stock", "eco", "quiet"])
  assert.deepEqual(A.fallbackChipRows(null, M.profileLabel), [])
})

test("rulesHint: 'off' only when rules exist but Auto is off", () => {
  const strings = require("../i18n/en.json")
  assert.equal(A.rulesHint(status), "", "auto on: the plain hint")
  assert.equal(A.rulesHint({ ...status, auto_switch: false }), "off", "rules that will not run")
  assert.equal(A.rulesHint({ ...status, auto_switch: false, rules: [] }), "", "no rules: nothing is not running")
  assert.equal(A.rulesHint({ rules: null }), "")
  assert.equal(A.rulesHint(null), "")
  assert.equal(strings["auto.rules.hint.off"], "off · rules not running")
  assert.equal(strings["auto.rules.hint"], "first match wins")
})

test("boot vocabulary: kept, never confirmed, with the caption saying what kept means", () => {
  const strings = require("../i18n/en.json")
  assert.equal(strings["auto.boot.hint"], "kept profiles only")
  assert.equal(strings["auto.boot.note"], "Kept means it survived a Keep/Revert window, not a stress test.")
  for (const k of Object.keys(strings)) {
    if (k.indexOf("auto.") === 0) assert.ok(!/confirmed/i.test(strings[k]), k + " must not say confirmed")
  }
})

test("listChanged: a Repeater model is replaced only when its content differs", () => {
  const a = A.ruleRows(status)
  const b = A.ruleRows({ ...status, rules: status.rules.map(r => ({ ...r })) })
  assert.notEqual(a, b, "fresh arrays from a fresh status object")
  assert.equal(A.listChanged(a, b), false, "same content: keep the old array (and its delegates)")
  assert.equal(A.listChanged(a, A.ruleRows({ rules: status.rules.slice(0, 2) })), true)
  assert.equal(A.listChanged(a, A.ruleRows({ ...status, rules: [status.rules[0], { matcher: "gamemode", profile: "max" }, status.rules[2]] })), true)
  assert.equal(A.listChanged([], []), false)
  assert.equal(A.listChanged(null, []), true)
  assert.equal(A.listChanged(undefined, undefined), false)
  assert.equal(A.listChanged([{ a: 1 }], [{ a: "1" }]), true)
})

test("the Auto page is wired into the rail", () => {
  assert.equal(M.pageSource("auto"), "pages/Auto.qml")
})

test("fallbackOptions offers only profiles without overclock settings", () => {
  const st = { profiles: [
    { name: "stock", risky: false }, { name: "eco", risky: false }, { name: "max", risky: true },
    { name: "custom", risky: true }, { name: "quiet", risky: false },
  ] }
  assert.deepEqual(A.fallbackOptions(st, M.profileLabel).map(o => o.value), ["stock", "eco", "quiet"])
  assert.deepEqual(A.fallbackOptions(null, M.profileLabel), [])
})

test("cpuThrottleC reads the Tctl limit, else the applied one, else Tjmax", () => {
  assert.equal(A.cpuThrottleC({ smu: { limits: { tctl_limit: 90 }, applied: { tctl_c: 85 } } }), 90)
  assert.equal(A.cpuThrottleC({ smu: { limits: null, applied: { tctl_c: 85 } } }), 85)
  assert.equal(A.cpuThrottleC({ smu: { limits: null, applied: { tctl_c: null } } }), A.CPU_TJMAX_C)
  assert.equal(A.cpuThrottleC(null), 95)
  assert.equal(A.cpuThrottleC({ smu: { limits: { tctl_limit: 0 } } }), 95, "a zero limit is unknown")
})

test("cpuTripMax caps the CPU stepper at the throttle point, within the daemon's bounds", () => {
  assert.equal(A.cpuTripMax(null), 95, "the 8500G's Tjmax by default")
  assert.equal(A.cpuTripMax({ smu: { limits: { tctl_limit: 90 } } }), 90)
  assert.equal(A.cpuTripMax({ smu: { limits: { tctl_limit: 120 } } }), 105, "never past the daemon's clamp")
  assert.equal(A.cpuTripMax({ smu: { limits: { tctl_limit: 40 } } }), 60, "never under it")
})

test("cpuTripAbove: only a trip point strictly above the throttle point gets the note", () => {
  assert.equal(A.cpuTripAbove(98, 95), true, "the daemon's default can never fire")
  assert.equal(A.cpuTripAbove(95, 95), false, "at the throttle point it trips on sustained throttling")
  assert.equal(A.cpuTripAbove(90, 95), false)
  assert.equal(A.cpuTripAbove(NaN, 95), false)
  assert.equal(A.cpuTripAbove(98, null), false)
})

test("fmtTempC spells a trip point with its unit", () => {
  assert.equal(A.fmtTempC(98), "98 °C")
  assert.equal(A.fmtTempC(97.6), "98 °C")
  assert.equal(A.fmtTempC("100"), "100 °C")
  assert.equal(A.fmtTempC(null), "—")
})

test("limitsStickOnFallback: true only when the SMU is there but its stock limits were never read", () => {
  const stock = { stapm_limit: 65, fast_limit: 70 }
  assert.equal(A.limitsStickOnFallback({ caps: { smu: true, pm_table: false }, smu: { stock: null, limits: null } }), true, "this machine: /dev/mem blocked")
  assert.equal(A.limitsStickOnFallback({ caps: { smu: true, pm_table: true }, smu: { stock: stock, limits: stock } }), false, "stock known: a fallback restores the limits")
  assert.equal(A.limitsStickOnFallback({ caps: { smu: false }, smu: { stock: null } }), false, "no SMU: nothing was ever set")
  assert.equal(A.limitsStickOnFallback(null), false)
})

test("cpuTripMoot: a trip point at or above the throttle point rarely trips", () => {
  assert.equal(A.cpuTripMoot(98, 95), true)
  assert.equal(A.cpuTripMoot(95, 95), true)
  assert.equal(A.cpuTripMoot(90, 95), false)
  assert.equal(A.cpuTripMoot(NaN, 95), false)
  assert.equal(A.cpuTripMoot(98, null), false)
})
