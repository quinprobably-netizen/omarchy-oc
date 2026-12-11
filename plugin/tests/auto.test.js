require("./pragma.js")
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
  assert.equal(A.watchdogLine(status.watchdog, "Stock"), "→ Stock if CPU ≥ 98° / GPU ≥ 100° for 5 s or hardware errors")
  assert.equal(A.watchdogLine({ ...status.watchdog, on_errors: false }, "Stock"), "→ Stock if CPU ≥ 98° / GPU ≥ 100° for 5 s")
  assert.equal(A.watchdogLine({ ...status.watchdog, cpu_max_c: 97.5 }, "Stock"), "→ Stock if CPU ≥ 98° / GPU ≥ 100° for 5 s or hardware errors")
  assert.equal(A.watchdogLine(null, "Stock"), "")
  assert.equal(A.watchdogLine({ ...status.watchdog, fallback: "<b>x</b>" }, M.plain("<b>x</b>")), "→ ‹b›x‹/b› if CPU ≥ 98° / GPU ≥ 100° for 5 s or hardware errors")
})

test("the VRAM trip: shown only from a daemon that has it, in the line and the stepper", () => {
  assert.equal(A.hasVramTrip(status.watchdog), false, "an older daemon: no stepper")
  assert.equal(A.hasVramTrip(null), false)
  assert.equal(A.hasVramTrip({ ...status.watchdog, vram_max_c: null }), false)
  const wd = { ...status.watchdog, vram_max_c: 95 }
  assert.equal(A.hasVramTrip(wd), true)
  assert.equal(A.watchdogLine(wd, "Stock"), "→ Stock if CPU ≥ 98° / GPU ≥ 100° / GPU memory ≥ 95° for 5 s or hardware errors")
  assert.equal(A.watchdogShown({}, wd, "vram_max_c"), 95)
  assert.equal(A.watchdogShown({ vram_max_c: 90 }, wd, "vram_max_c"), 90)
  assert.deepEqual(A.watchdogSettled({ vram_max_c: 95 }, wd), {}, "the daemon caught up")
  // "VRAM" means its usage; its temperature is "GPU memory" on this page.
  assert.equal(A.tripCause({ reason: "vram_temp", value: 96.4 }), "GPU memory 96 °C")
  assert.equal(A.tripCause({ reason: "vram_temp" }), "GPU memory heat")
  const now = 1762430000
  assert.equal(A.lastTrip({ last_trip: { time: now - 120, reason: "vram_temp", value: 97, from: "max", to: "stock" } }, now, M.profileLabel).text,
    "2 min ago · GPU memory 97 °C → Stock")
  const strings = require("../i18n/en.json")
  assert.equal(strings["safety.watchdog.vram"], "or the GPU memory stays above")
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
  assert.deepEqual(A.WATCHDOG_BOUNDS, { cpu_max_c: [60, 105], gpu_max_c: [60, 110], vram_max_c: [60, 110], seconds: [1, 120] })
  assert.equal(A.watchdogClamp("vram_max_c", 140), 110)
  assert.equal(A.watchdogClamp("vram_max_c", 94.6), 95)
  assert.equal(A.watchdogClamp("cpu_max_c", 200), 105)
  assert.equal(A.watchdogClamp("gpu_max_c", 10), 60)
  assert.equal(A.watchdogClamp("seconds", 7.6), 8)
  assert.equal(A.watchdogClamp("nope", 7), 7)
})

test("profileOptions lists the daemon's profiles with their short labels", () => {
  const st = { profiles: [{ name: "stock" }, { name: "performance" }, { name: "custom" }] }
  assert.deepEqual(A.profileOptions(st, M.profileLabel), [
    { value: "stock", label: "Stock", warn: false }, { value: "performance", label: "Perf", warn: false }, { value: "custom", label: "Custom", warn: false },
  ])
  assert.deepEqual(A.profileOptions(null, M.profileLabel), [])
  assert.deepEqual(A.profileOptions({ profiles: [{ name: "<i>" }] }, M.profileLabel), [{ value: "<i>", label: "‹i›", warn: false }])
})

test("profileOptions with icons: a built-in gets the Overview chip's glyph in front, a user profile none", () => {
  const st = { profiles: [{ name: "stock", builtin: true }, { name: "max", builtin: true }, { name: "co-test", builtin: false }, { name: "custom" }] }
  const opts = A.profileOptions(st, M.profileLabel, M.profileIcon)
  assert.deepEqual(opts.map(o => o.value), ["stock", "max", "co-test", "custom"])
  assert.equal(opts[0].label, M.profileIcon("stock") + " Stock")
  assert.equal(opts[1].label, M.profileIcon("max") + " Max")
  assert.equal(opts[2].label, "co-test", "no glyph on a user profile, as on the Overview chips; its name as typed")
  assert.equal(opts[3].label, "Custom")
  assert.deepEqual(A.profileOptions(st, M.profileLabel).map(o => o.label), ["Stock", "Max", "co-test", "Custom"], "no icon function: plain labels")
  // The rule pill shows the same text as the pickers.
  assert.equal(A.optionLabel(opts, "max"), M.profileIcon("max") + " Max")
  assert.equal(A.optionLabel(opts, "co-test"), "co-test")
  assert.equal(A.optionLabel(opts, "gone"), "gone", "an unknown value stands for itself")
  assert.equal(A.optionLabel(null, "x"), "x")
  assert.equal(A.optionLabel(opts, null), "")
  const fb = A.fallbackOptions({ profiles: [{ name: "stock", builtin: true, risky: false }, { name: "max", builtin: true, risky: true }] }, M.profileLabel, M.profileIcon)
  assert.deepEqual(fb, [{ value: "stock", label: M.profileIcon("stock") + " Stock", warn: false }], "the fallback picker carries the glyphs too")
})

test("the watchdog's strings: why the CPU trip sits above the limit, and what an error is", () => {
  const strings = require("../i18n/en.json")
  // Zen 4 holds its limit under any sustained load: a trip at the limit would
  // revert every overclock mid-load, so there is no "can't fire" advice or Set fix.
  assert.equal(strings["auto.watchdog.cpu.cant"], undefined)
  assert.equal(strings["auto.watchdog.cpu.set"], undefined)
  assert.match(strings["safety.watchdog.note"], /holds itself at %1 °C under load, so a trip above that fires only if that limit fails\.$/)
  assert.equal(strings["safety.watchdog.note"].split(/[.!?](\s|$)/).filter(s => s && s.trim()).length, 1, "the note is one sentence")
  // daemon.rs watchdog: on_errors counts machine checks and GPU hangs, and only on a risky profile.
  // Said once, as the errors line's tooltip.
  assert.match(strings["safety.watchdog.errors.tip"], /machine check or a GPU reset while an overclock is on/)
  // R29: the subtitle says what the page's settings are (global, live).
  assert.equal(strings["safety.caption"], "Same for every profile · applies now")
  assert.equal(strings["auto.watchdog.errors.hint"], undefined, "no on-screen hint")
  assert.equal(strings["auto.watchdog.errors.hint.short"], undefined)
  assert.equal(strings["auto.watchdog.cpuhint"], undefined, "the old footnote is gone")
})

test("no can't-fire line: a trip above the throttle point is the intended setting", () => {
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Auto.qml"), "utf8")
  assert.ok(!/cpuTripAbove|setTripButton|auto\.watchdog\.cpu\.cant/.test(page))
  assert.ok(!/highlight: page\.cpuTrip/.test(page), "the stepper value keeps its normal colour")
})

test("Safety page: no '?' glyphs; the help is prose on the page (the watchdog note, the Automation well)", () => {
  const fs = require("fs"), path = require("path")
  for (const f of ["../pages/Auto.qml", "../pages/Fans.qml"]) {
    const page = fs.readFileSync(path.join(__dirname, f), "utf8")
    assert.equal((page.match(/InfoTip\s*\{/g) || []).length, 0, f + " has no loose InfoTip")
  }
  const page = fs.readFileSync(path.join(__dirname, "../pages/Auto.qml"), "utf8")
  assert.ok(!/SectionLabel/.test(page), "no old section headings")
  assert.equal((page.match(/^\s+info: /gm) || []).length, 1, "the Automation Section's info only")
  assert.match(page, /Auto\.watchdogNote\(/, "the watchdog's explanation is on the card")
  assert.match(page, /tooltipText: page\.strings\.t\("safety\.watchdog\.errors\.tip"\)/, "what an error is: on hover")
})

test("Safety page: words and units in the sans, figures in the mono; accent only for what is on", () => {
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Auto.qml"), "utf8")
  // Every stepper (CPU, GPU, VRAM, hold) gets the sans for its unit and glyphs, at the revert strip's size.
  assert.equal((page.match(/Stepper \{/g) || []).length, 4)
  assert.equal((page.match(/sansFamily: page\.sans\n\s+\/\/ The revert window's strip's size[^\n]*\n\s+fontSize: page\.root\.typeSmall/g) || []).length, 4)
  // The shield is a mark: the switch beside it carries the accent.
  assert.ok(!/color: page\.wdOn \? page\.accent/.test(page))
  // Prose with figures goes through monoFigures.
  assert.match(page, /Auto\.monoFigures\(Auto\.watchdogNote\(/)
  assert.match(page, /Auto\.monoFigures\(Auto\.tripLine\(/)
  // Every switch that is on draws in the accent (DECISION LOG): no quiet grey track.
  assert.ok(!/quietOn/.test(page), "no quiet grey 'on'")
  assert.equal((page.match(/Toggle \{/g) || []).length, (page.match(/accent: page\.accent; fontFamily: page\.sans\n/g) || []).length)
})

test("monoFigures: figures in the mono face, the rest escaped", () => {
  assert.equal(A.monoFigures("The CPU holds itself at 95 °C under load.", "Mono"),
    "The CPU holds itself at <font face=\"Mono\">95</font> °C under load.")
  assert.equal(A.monoFigures("Last tripped 3 d ago · CPU 96 °C → ‹x›", "M"),
    "Last tripped <font face=\"M\">3</font> d ago · CPU <font face=\"M\">96</font> °C → ‹x›")
  assert.equal(A.monoFigures("2 MCE · 1 GPU reset", "M"), "<font face=\"M\">2</font> MCE · <font face=\"M\">1</font> GPU reset")
  assert.equal(A.monoFigures("<b>&", "M"), "&lt;b&gt;&amp;", "markup in daemon text is escaped")
  assert.equal(A.monoFigures("Zen4 x86", "M"), "Zen4 x86", "a figure inside a word stays")
  assert.equal(A.monoFigures("", "M"), "")
  assert.equal(A.monoFigures(null, "M"), "")
})

test("watchdogNote / tripLine / automationSummary / bootHint: the Safety page's sentences", () => {
  const strings = require("../i18n/en.json")
  const t = k => strings[k]
  const tn = (k, n) => { const v = strings[k]; return typeof v === "object" ? (n === 1 ? v.one : v.other) : v }
  assert.match(A.watchdogNote(t, 95), /^The CPU holds itself at 95 °C under load/)
  assert.ok(!/machine check/.test(A.watchdogNote(t, 95)), "one sentence: the error definition is the tooltip")
  assert.equal(A.tripLine(t, { state: "", text: "" }), "", "a daemon without a record: nothing")
  assert.equal(A.tripLine(t, { state: "never", text: "" }), "Never tripped")
  assert.equal(A.tripLine(t, { state: "trip", text: "3 d ago · CPU 96 °C → Stock" }), "Last tripped 3 d ago · CPU 96 °C → Stock")
  assert.equal(A.automationSummary(t, tn, { rules: [], auto_switch: false }, ""), "No rules", "no rules: nothing to switch, so no Auto state")
  assert.equal(A.automationSummary(t, tn, { rules: [], auto_switch: true }, ""), "No rules")
  assert.equal(A.automationSummary(t, tn, { rules: [{}, {}], auto_switch: true }, ""), "2 rules · Rules on")
  assert.equal(A.automationSummary(t, tn, { rules: [{}, {}], auto_switch: false }, ""), "2 rules · Rules off")
  assert.equal(A.automationSummary(t, tn, { rules: [{}], auto_switch: true, auto_profile: "max" }, "Max"), "1 rule · Rules → Max")
  assert.equal(A.automationSummary(t, tn, null, ""), "No rules")
  // The boot hint: the boot profile's real state, only when there is something to say.
  const none = { kind: "", text: "" }
  const prof = (name, extra) => ({ name, builtin: false, risky: true, confirmed: true, cpu_test: null, gpu_test: null, crashes: 0, ...extra })
  const boot = (base, p, extra) => ({ base, boot_apply: true, profiles: [{ name: "stock", risky: false }, { name: "performance", risky: false }, p], ...extra })
  assert.deepEqual(A.bootHint(t, null, M.tileVerdict), none)
  assert.deepEqual(A.bootHint(t, { base: "stock", boot_apply: true, profiles: [] }, M.tileVerdict), none, "Stock: nothing to apply, nothing to say")
  assert.deepEqual(A.bootHint(t, boot("performance", prof("x")), M.tileVerdict), none, "no overclock settings: it always applies")
  assert.deepEqual(A.bootHint(t, boot("max", prof("max", { confirmed: false })), M.tileVerdict),
    { kind: "notkept", text: "not kept — it won't be applied at boot" })
  assert.deepEqual(A.bootHint(t, boot("max", prof("max", { confirmed: false }), { boot_apply: false }), M.tileVerdict), none,
    "boot apply off: the picker shows Stock, nothing to say")
  assert.deepEqual(A.bootHint(t, boot("co-test", prof("co-test")), M.tileVerdict), { kind: "untested", text: "kept · untested" })
  const passed = { passed: true, errors: 0, seconds: 600, time: 1 }
  assert.deepEqual(A.bootHint(t, boot("co-test", prof("co-test", { gpu_test: passed })), M.tileVerdict), none, "kept and tested: nothing to say")
  const failed = prof("co-test", { gpu_test: { ...passed, passed: false, errors: 3 } })
  const h = A.bootHint(t, boot("co-test", failed), M.tileVerdict)
  assert.deepEqual(h, { kind: "failed", text: "kept · ✗ failed test" })
  assert.equal(A.bootHintStyled(h, t, "#f00"), "kept · <font color=\"#f00\">✗ failed test</font>", "the ✗ in urgent")
  assert.equal(A.bootHintStyled({ kind: "untested", text: "kept · untested" }, t, "#f00"), "kept · untested")
  const co = prof("co", { tune: { smu: { co_all: -10 } }, cpu_test: { ...passed, kind: "cpu" } })
  assert.deepEqual(A.bootHint(t, boot("co", co), M.tileVerdict), { kind: "partial", text: "kept · per-core untested" })
  // The fallback hint is the sentence's, only where limits stick.
  assert.match(strings["auto.watchdog.fallback.hint"], /power limits stay until reboot/)
  assert.equal(A.safetyInfo, undefined, "the one '?' paragraph is gone")
})

test("bootProfile / bootRequests: one picker, Stock = nothing applied at boot", () => {
  // What boot does: base while boot apply is on; Stock with it off or base stock.
  assert.equal(A.bootProfile(null), "")
  assert.equal(A.bootProfile({ base: "performance", boot_apply: true }), "performance")
  assert.equal(A.bootProfile({ base: "performance", boot_apply: false }), "stock", "boot apply off: nothing applies, shown as Stock")
  assert.equal(A.bootProfile({ base: "stock", boot_apply: true }), "stock")
  assert.equal(A.bootProfile({ boot_apply: true }), "stock")
  // Stock: base stock (the rules' fallback) and boot apply off (sticks across hand applies).
  assert.deepEqual(A.bootRequests({ base: "performance", boot_apply: true }, "stock"),
    [["base", { profile: "stock" }], ["boot", { enabled: false }]])
  assert.deepEqual(A.bootRequests({ base: "stock", boot_apply: true }, "stock"), [["boot", { enabled: false }]])
  assert.deepEqual(A.bootRequests({ base: "stock", boot_apply: false }, "stock"), [], "already Stock")
  // A profile: base, and boot apply back on when it was off.
  assert.deepEqual(A.bootRequests({ base: "stock", boot_apply: false }, "max"),
    [["base", { profile: "max" }], ["boot", { enabled: true }]])
  assert.deepEqual(A.bootRequests({ base: "max", boot_apply: false }, "max"), [["boot", { enabled: true }]],
    "boot apply off after the crash guard: picking the same profile turns it back on")
  assert.deepEqual(A.bootRequests({ base: "eco", boot_apply: true }, "max"), [["base", { profile: "max" }]])
  assert.deepEqual(A.bootRequests({ base: "max", boot_apply: true }, "max"), [])
  assert.deepEqual(A.bootRequests(null, "max"), [])
  assert.deepEqual(A.bootRequests({ base: "max", boot_apply: true }, ""), [])
})

test("hints are one short fact each (≤ 20 characters); explanations moved behind the '?'", () => {
  const strings = require("../i18n/en.json")
  // "instant" is the default: no heading carries it.
  assert.equal(strings["auto.instant"], undefined)
  // Gone from the screen: on-screen explanations and the "applies now" variant.
  for (const k of ["auto.rules.hint", "auto.add.hint", "auto.boot.hint", "auto.boot.note", "auto.safety.hint", "auto.confirm.hint",
    "auto.otherwise.hint", "auto.watchdog.fallback.when"]) {
    assert.equal(strings[k], undefined, k + " is no longer on screen")
  }
  // Their content lives in the info texts.
  assert.match(strings["auto.rules.info"], /first match wins/)
  assert.match(strings["auto.rules.info"], /running/)
  // The rest is said by the sentences themselves (and their hints).
  assert.match(strings["safety.boot.notkept"], /not kept/)
  assert.match(strings["safety.revert"], /risky profile/)
  assert.equal(strings["safety.watchdog.fallback"], "fall back to")
  assert.equal(strings["auto.rules.none"], "No rules yet")
})

test("the profile pickers are pick-one strips, not the Overview's apply chips", () => {
  assert.equal(A.chipRows, undefined)
  assert.equal(A.fallbackChipRows, undefined)
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Auto.qml"), "utf8")
  assert.ok(!/ProfileChips|profiles\.unconfirmed/.test(page), "no chip row and no missing i18n key left on the page")
  const strings = require("../i18n/en.json")
  for (const m of page.matchAll(/strings\.t\("([a-z0-9_.-]+)"\)/g)) assert.ok(m[1] in strings, "en.json has " + m[1])
})

test("Safety page layout: the watchdog card, two sentences, then Automation; the header's right slot is empty", () => {
  const strings = require("../i18n/en.json")
  assert.equal(A.rulesHint, undefined, "the switch itself says whether the rules run")
  assert.equal(strings["auto.rules.hint.off"], undefined)
  assert.equal(strings["auto.rules.hint"], undefined, "'first match wins' lives in auto.rules.info")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Auto.qml"), "utf8")
  const header = page.slice(page.indexOf("PageHeader {"), page.indexOf("// ---- the watchdog card"))
  assert.ok(!/Toggle/.test(header), "nothing in the header's right slot")
  const order = ["id: watchdogToggle", "id: cpuTripStepper", "id: gpuTripStepper", "id: secondsStepper", "id: errorsToggle",
    "id: fallbackPick", "id: confirmSeg", "id: bootPick", "id: autoSection", "id: autoToggle", "id: ruleRepeater", "id: addButton"]
  const at = order.map(k => page.indexOf(k))
  assert.ok(at.every(i => i > 0), "every control is still on the page")
  assert.deepEqual(at.slice().sort((a, b) => a - b), at, "reading order: safety net first, rules second")
  // The labels are sentences now, not terse (and elided) labels.
  assert.equal(strings["safety.watchdog.cpu"], "If the CPU stays above")
  assert.equal(strings["safety.revert"], "Revert a risky profile after")
  assert.equal(strings["safety.revert.hint"], "unless you press Keep", "the sentence goes on under it")
  // One boot profile picker: on the boot row; the rules fall back to it (the Section's info).
  assert.equal(strings["safety.otherwise"], undefined, "no second 'Otherwise use' picker of the same setting")
  assert.ok(!/otherwisePick/.test(page))
  assert.equal(strings["safety.boot"], "At boot, apply")
  assert.match(strings["auto.rules.info"], /no match the profile you last applied or picked for boot runs/)
  // One picker, no switch: it shows what boot applies (Stock: nothing) and a pick sends
  // Auto.bootRequests (`base`, and boot apply on/off); it never applies a profile.
  assert.ok(!/bootToggle/.test(page), "no separate boot switch: Stock is off")
  assert.match(page, /id: bootPick[\s\S]*live: page\.bootValue[\s\S]*onPicked: function\(v\) \{ page\.pickBoot\(v\) \}/)
  assert.match(page, /readonly property string bootValue: Auto\.bootProfile\(st\)/)
  assert.match(page, /function pickBoot\(v\) \{\s*var list = Auto\.bootRequests\(st, v\)/)
  const bootPickBody = page.slice(page.indexOf("id: bootPick"), page.indexOf("// ---- automation"))
  assert.ok(!/applyProfile/.test(bootPickBody), "the boot picker never applies a profile")
  for (const k of ["auto.otherwise", "auto.confirm", "auto.watchdog.errors", "auto.safety", "auto.watchdog.trips"]) {
    assert.equal(strings[k], undefined, k + " (a terse label) is gone")
  }
})

test("boot vocabulary: kept, never confirmed, with the info saying what kept means", () => {
  const strings = require("../i18n/en.json")
  assert.equal(strings["safety.boot.hint"], undefined, "no '(once kept)' line: the hint states the real state")
  assert.match(strings["safety.boot.tip"], /a passed test doesn't count/, "the rest is the row's tooltip")
  assert.match(strings["safety.boot.tip"], /^The profile applied at boot; Stock applies nothing. Picking one doesn't change the current profile/, "what a pick does: said on hover")
  assert.ok(!/applies it now/.test(strings["safety.boot.tip"]), "a pick no longer applies the profile")
  for (const k of Object.keys(strings)) {
    if (k.indexOf("auto.") === 0 || k.indexOf("safety.") === 0) {
      assert.ok(!/confirmed/i.test(strings[k]), k + " must not say confirmed")
      assert.ok(!/never kept|unproven/i.test(JSON.stringify(strings[k])), k + ": one word per idea, 'not kept'")
    }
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

test("cpuTripMax: the CPU stepper reaches the daemon's bound, above the throttle point", () => {
  assert.equal(A.cpuTripMax(null), 105)
  assert.equal(A.cpuTripMax({ smu: { limits: { tctl_limit: 90 } } }), 105)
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

// ---- round 11: never-kept marks, picker filter, watchdog record, health ----

test("profileOptions marks never-kept risky profiles: `warn`, and the ring after the label with `mark`", () => {
  const st = { profiles: [
    { name: "stock", builtin: true, risky: false, confirmed: false },
    { name: "max", builtin: true, risky: true, confirmed: false },
    { name: "co-test", risky: true, confirmed: true },
  ] }
  const plain = A.profileOptions(st, M.profileLabel)
  assert.deepEqual(plain.map(o => o.warn), [false, true, false], "only risky and never kept")
  assert.deepEqual(plain.map(o => o.label), ["Stock", "Max", "co-test"], "no mark without `mark`; a user profile as typed")
  const marked = A.profileOptions(st, M.profileLabel, null, " ○")
  assert.deepEqual(marked.map(o => o.label), ["Stock", "Max ○", "co-test"])
  assert.equal(A.displayName("co-test"), "co-test", "the owner's name as typed")
  assert.equal(A.displayName("custom"), "Custom", "the panel's own fork profile")
  assert.equal(A.displayName("Perf"), "Perf")
  assert.equal(A.displayName(""), "")
  assert.equal(A.optionWarn(plain, "max"), true)
  assert.equal(A.optionWarn(plain, "co-test"), false)
  assert.equal(A.optionWarn(plain, "gone"), false)
  assert.equal(A.optionWarn(null, "max"), false)
  assert.equal(A.neverKept({ risky: true }), true)
  assert.equal(A.neverKept({ risky: true, confirmed: true }), false)
  assert.equal(A.neverKept(null), false)
  // The fallback picker only lists safe profiles: nothing to mark there.
  assert.ok(A.fallbackOptions(st, M.profileLabel).every(o => o.warn === false))
})

test("filterMatchers: built-ins plus the first matches, case-insensitive, the rest counted", () => {
  const procs = Array.from({ length: 40 }, (_, i) => ({ name: "proc" + String(i).padStart(2, "0") })).concat([{ name: "Steam" }, { name: "firefox" }])
  const opts = A.matcherOptions(procs, [])
  const all = A.filterMatchers(opts, "", 24)
  assert.equal(all.shown.length, 2 + 24, "both built-ins and 24 programs")
  assert.deepEqual(all.shown.slice(0, 2).map(o => o.matcher), ["steam-game", "gamemode"])
  assert.equal(all.more, 42 - 24)
  assert.equal(all.single, null)
  // Case-insensitive, on labels (built-ins too).
  const steam = A.filterMatchers(opts, "STEAM", 24)
  assert.deepEqual(steam.shown.map(o => o.label), ["Any Steam game", "Steam"])
  assert.equal(steam.more, 0)
  assert.equal(steam.single, null, "two matches: Enter adds nothing")
  const fox = A.filterMatchers(opts, " fire ", 24)
  assert.deepEqual(fox.shown.map(o => o.matcher), ["process:firefox"])
  assert.equal(fox.single.matcher, "process:firefox", "one left: Enter adds it")
  const none = A.filterMatchers(opts, "zzz", 24)
  assert.deepEqual(none, { shown: [], more: 0, single: null })
  assert.equal(A.filterMatchers(opts, "proc", 5).more, 35)
  assert.equal(A.filterMatchers(opts, "", undefined).shown.length, 2 + A.PICK_LIMIT, "the default cap")
  assert.deepEqual(A.filterMatchers(null, "x"), { shown: [], more: 0, single: null })
})

test("lastTrip: nothing from an older daemon, never, or when, what and where it went", () => {
  assert.deepEqual(A.lastTrip({ enabled: true }, 1000, M.profileLabel), { state: "", text: "" }, "no last_trip key: show nothing")
  assert.deepEqual(A.lastTrip(null, 1000, M.profileLabel), { state: "", text: "" })
  assert.deepEqual(A.lastTrip({ last_trip: null }, 1000, M.profileLabel), { state: "never", text: "" })
  const now = 1762430000 + 3 * 86400 + 50
  const heat = { last_trip: { time: 1762430000.4, reason: "cpu_temp", value: 96.2, from: "max", to: "stock" } }
  assert.deepEqual(A.lastTrip(heat, now, M.profileLabel), { state: "trip", text: "3 d ago · CPU 96 °C → Stock" })
  const gpu = { last_trip: { time: now - 120, reason: "gpu_temp", value: 101, from: "max", to: "balanced" } }
  assert.equal(A.lastTrip(gpu, now, M.profileLabel).text, "2 min ago · GPU 101 °C → Balanced")
  assert.equal(A.lastTrip(gpu, null, M.profileLabel).text, "GPU 101 °C → Balanced", "no status time: no age")
  assert.equal(A.tripCause({ reason: "mce", value: 2 }), "2 MCE")
  assert.equal(A.tripCause({ reason: "gpu_hang", value: 1 }), "GPU reset")
  assert.equal(A.tripCause({ reason: "gpu_hang", value: 3 }), "3 GPU resets")
  assert.equal(A.tripCause({ reason: "<b>" }), "‹b›")
  const noTo = { last_trip: { time: now - 10, reason: "mce", value: 1, from: "max", to: "" } }
  assert.equal(A.lastTrip(noTo, now, M.profileLabel).text, "just now · 1 MCE")
})

test("healthCounts: the kernel's MCE and GPU reset counts, null without a health block", () => {
  assert.deepEqual(A.healthCounts({ health: { gpu_hangs: 0, mce: 0, recent: [] } }), { mce: 0, gpu: 0 })
  assert.deepEqual(A.healthCounts({ health: { gpu_hangs: 2, mce: 1 } }), { mce: 1, gpu: 2 })
  assert.deepEqual(A.healthCounts({ health: {} }), { mce: 0, gpu: 0 })
  assert.equal(A.healthCounts({}), null)
  assert.equal(A.healthCounts(null), null)
})

test("errorCountsShown: zero counts stay out of the On errors row; a count above 0 shows", () => {
  assert.equal(A.errorCountsShown(null), null)
  assert.equal(A.errorCountsShown({ mce: 0, gpu: 0 }), null)
  assert.deepEqual(A.errorCountsShown({ mce: 2, gpu: 0 }), { mce: 2, gpu: 0 })
  assert.deepEqual(A.errorCountsShown({ mce: 0, gpu: 1 }), { mce: 0, gpu: 1 })
  assert.deepEqual(A.errorCountsShown(A.healthCounts({ health: { mce: 1, gpu_hangs: 3 } })), { mce: 1, gpu: 3 })
})

test("round 11 copy: the split trip captions stay one line, the counts pluralise", () => {
  const strings = require("../i18n/en.json")
  // One line in the ~59-character control column (the CPU note is hover
  // text in the section's "?", so it has no such limit).
  for (const k of ["auto.watchdog.gpu.note"]) {
    const s = strings[k].replace("%1", "95")
    assert.ok(s.length <= 56, k + " is " + s.length + " characters: " + s)
  }
  // Kernel counts above 0 are the only on-screen text of the On errors row.
  assert.equal(strings["auto.health.mce"].replace("%1", 2) + " · " + strings["auto.health.gpu"].other.replace("%1", 3),
    "2 MCE · 3 GPU resets")
  // The fallback note runs as one wide line from the label column: no
  // hard break in it.
  assert.ok(!strings["auto.watchdog.fallback.hint"].includes("\n"))
  assert.ok(strings["auto.watchdog.fallback.hint"].length <= 80)
  assert.equal(strings["auto.health.gpu"].one.replace("%1", 1), "1 GPU reset")
  assert.equal(strings["auto.rule.neverkept"], "Not kept: rules won't apply it until it is")
  assert.equal(strings["auto.add.more"].replace("%1", 118), "+118 more · type to filter")
  assert.ok(strings["auto.add.neverkept"].length <= 30)
})

test("limitsNoteShown: whenever any profile sets SMU power limits and stock is unknown", () => {
  const mk = (smu, stock) => ({ caps: { smu: true }, smu: { stock }, active: "max", profiles: [{ name: "max", tune: { smu } }] })
  assert.equal(A.limitsNoteShown(mk({ fast_w: 90 }, null)), true)
  assert.equal(A.limitsNoteShown(mk({ co_all: -10 }, null)), false, "Curve Optimizer reverts")
  assert.equal(A.limitsNoteShown(mk({ fast_w: 90 }, { fast_limit: 80 })), false)
  assert.equal(A.limitsNoteShown(mk({ stapm_w: 90 }, { fast_limit: 80, stapm_limit: 0 })), true, "a stock of 0 is no stock")
  assert.equal(A.limitsNoteShown(null), false)
  // This machine: Perf active (no SMU limits), Max sets PPT: the caption
  // shows, since the watchdog may fall back from Max.
  const here = { caps: { smu: true, pm_table: false }, smu: { stock: null }, active: "performance",
    profiles: [{ name: "performance", tune: { cpu: {} } }, { name: "max", tune: { smu: { fast_w: 120, slow_w: 120 } } }] }
  assert.equal(A.limitsNoteShown(here), true, "any profile, not only the active one")
  assert.equal(A.activeSetsSmuLimits(here), false)
  assert.equal(A.anySetsSmuLimits(here), true)
  assert.equal(A.limitsNoteShown({ ...here, profiles: [here.profiles[0]] }), false, "no profile sets them")
  assert.equal(A.setsSmuLimits({ tune: { smu: { tdc_a: 80 } } }), true, "TDC/EDC/Tctl stick too")
  const strings = require("../i18n/en.json")
  assert.equal(strings["auto.watchdog.fallback.hint"], "power limits stay until reboot")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Auto.qml"), "utf8")
  assert.match(page, /text: page\.strings\.t\("safety\.watchdog\.fallback"\)\s*hint: page\.limitsStick \? page\.strings\.t\("auto\.watchdog\.fallback\.hint"\)/)
})

test("the watchdog card sits in the content column, its rows inset inside it", () => {
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Auto.qml"), "utf8")
  const card = page.slice(page.indexOf("id: card"), page.indexOf("id: cardBody") + 200)
  assert.ok(!/wellBleed|-card\.bleed/.test(card), "no bleed past the column")
  assert.match(card, /Rectangle \{\s*width: card\.width/)
  assert.match(card, /id: cardBody\s*x: card\.hpad\s*width: card\.width - 2 \* card\.hpad/)
})

test("errorsLine: the kernel's counts since boot under the hardware-error row, urgent above 0", () => {
  const words = {
    "safety.watchdog.errors.since": "%1 since boot"
  }
  const plural = {
    "safety.watchdog.errors.mce": ["%1 machine check", "%1 machine checks"],
    "auto.health.gpu": ["%1 GPU reset", "%1 GPU resets"]
  }
  const t = (k) => words[k]
  const tn = (k, n) => plural[k][n === 1 ? 0 : 1]
  assert.deepEqual(A.errorsLine(t, tn, A.healthCounts({ health: { gpu_hangs: 0, mce: 0 } })), { text: "0 machine checks since boot", urgent: false })
  assert.deepEqual(A.errorsLine(t, tn, A.healthCounts({ health: { gpu_hangs: 0, mce: 1 } })), { text: "1 machine check since boot", urgent: true })
  assert.deepEqual(A.errorsLine(t, tn, A.healthCounts({ health: { gpu_hangs: 2, mce: 0 } })), { text: "0 machine checks · 2 GPU resets since boot", urgent: true })
  assert.equal(A.errorsLine(t, tn, A.healthCounts({})), null, "an older daemon sends no counts: no line")
})

test("revertHint: power limits stay until reboot only when the chip cannot read its stock limits", () => {
  const words = { "safety.revert.hint": "unless you press Keep", "safety.revert.hint.limits": "power limits stay until reboot" }
  const t = (k) => words[k]
  // One fact per line, each held together (no-break spaces): no "·" left
  // dangling at the end of the first line.
  const h = (st) => A.revertHint(t, st).replace(/\u00a0/g, " ")
  assert.equal(h({ caps: { smu: true, pm_table: false }, smu: { stock: null } }), "unless you press Keep\npower limits stay until reboot")
  assert.equal(A.revertHint(t, { caps: { smu: true }, smu: { stock: null } }).split(" ").length, 1, "no breakable space inside a fact")
  assert.ok(!/·/.test(A.revertHint(t, { caps: { smu: true }, smu: { stock: null } })), "no joining dot")
  assert.equal(A.monoFigures("a\nb", "M"), "a<br>b", "the line break survives StyledText")
  assert.equal(h({ caps: { smu: true, pm_table: true }, smu: { stock: { fast_w: 88 } } }), "unless you press Keep")
  assert.equal(h({ caps: { smu: false } }), "unless you press Keep")
  assert.equal(h(null), "unless you press Keep")
})
