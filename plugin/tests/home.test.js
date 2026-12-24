require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const M = require("../Model.js")

// The built-ins and a few of the owner's profiles, as the daemon lists them.
const maxTune = {
  cpu: { governor: "performance", boost: true, idle_max: "C1" },
  smu: { stapm_w: 110, fast_w: 120, slow_w: 110, tctl_c: 95, co_all: null, co_cores: {} },
  gpu: { min_mhz: 1500, power_w: 190 }, platform: { aspm: "performance" }, fans: { profile: "performance" },
}
const clone = o => JSON.parse(JSON.stringify(o))
const withTune = (base, edit) => { const t = clone(base); edit(t); return t }
const profile = (name, tune, more) => Object.assign({ name, builtin: false, risky: false, confirmed: false, crashes: 0, tune }, more || {})
const builtins = [
  profile("stock", { cpu: {}, smu: {}, gpu: {}, platform: {}, fans: {} }, { builtin: true }),
  profile("eco", { cpu: { boost: false, epp: "power" }, smu: {}, gpu: {}, platform: {}, fans: { profile: "silent" } }, { builtin: true }),
  profile("balanced", { cpu: { boost: true }, smu: {}, gpu: {}, platform: {}, fans: { profile: "balanced" } }, { builtin: true }),
  profile("performance", { cpu: { governor: "performance" }, smu: {}, gpu: {}, platform: {}, fans: { profile: "performance" } }, { builtin: true }),
  profile("max", maxTune, { builtin: true, risky: true, confirmed: true }),
]
const coTest = profile("co-test", { cpu: {}, smu: { co_all: -5, co_cores: {} }, gpu: {}, platform: {}, fans: {} },
  { risky: true, confirmed: true, cpu_test: { kind: "cpu", passed: true, errors: 0, seconds: 30, time: 900 } })
const autoCo = profile("auto-co", withTune(maxTune, t => { t.smu.co_cores = { 0: -25, 1: -25, 2: -25 } }), { risky: true, confirmed: true })

function status(more) {
  return Object.assign({
    time: 1000, active: "co-test", base: "co-test", boot_apply: true, auto_switch: false, pending: null, confirm_seconds: 10,
    caps: { smu: true, pm_table: false }, smu: { stock: null, applied: {}, needs_reboot: [] },
    watchdog: { enabled: true, gpu_max_c: 90, last_trip: null }, health: { mce: 0, gpu_hangs: 0 },
    cpu: { model: "AMD Ryzen 5 8500G w/ Radeon 740M Graphics",
      reading: { temp: 54.2, package_w: 39.4, mhz_max: 4700, tier_mhz: { fast: 4601, dense: 3680 } } },
    gpu: { name: "Arc A580", reading: { temp: 42, power_w: 42.3, act_mhz: 0, vram_temp: 52 } },
    mem: { mts: 6400, reading: { used_mib: 6042, total_mib: 15565 } },
    fans: { available: true, profile: "performance", fans: [
      { label: "CPU fan", role: "cpu", rpm: 1030, percent: 58.2 }, { label: "System fan 1", role: "case", rpm: 900, percent: 40 },
      { label: "GPU fan", role: "gpu", rpm: 0, percent: null }] },
    profiles: builtins.concat([autoCo, coTest]),
  }, more || {})
}
const pass = { state: "pass", mts: 6400, record: null }

test("a profile is described by the built-in it is closest to", () => {
  const st = status()
  assert.equal(M.profileDescription(st, coTest).text, "Stock + CO all −5")
  assert.equal(M.profileDescription(st, autoCo).text, "Max + CO −25 on 3 cores", "per-core offsets are one difference, named once")
  const same = profile("custom-2", clone(maxTune), { risky: true })
  assert.deepEqual(M.profileDescription(st, same), { text: "same as Max", same: true, base: "max" })
  const less = profile("custom-5", withTune(maxTune, t => { delete t.cpu.idle_max }), { risky: true })
  assert.equal(M.profileDescription(st, less).text, "Max without idle ≤ C1", "a dropped setting is named too")
  const many = profile("custom-3", withTune(maxTune, t => { t.gpu = { min_mhz: 300, power_w: 120, power_profile: "power_saving" }; t.fans.profile = "balanced" }), { risky: true })
  assert.match(M.profileDescription(st, many).text, /^Max \+ .+, .+ \+2 more$/, "two differences, then a count")
  assert.equal(M.profileDescription(st, builtins[4]).text, "PPT 120 W · Cool curve", "a built-in says what it does")
  assert.equal(M.profileBase(st, coTest).name, "stock")
  assert.equal(M.profileBase({ profiles: [coTest] }, coTest), null, "no built-ins: nothing to compare with")
})

test("a profile that sets something is never called empty, whatever it sets", () => {
  const st = status()
  const row = (name, tune) => {
    const h = M.homeProfiles({ ...st, profiles: builtins.concat([profile(name, tune)]) }, null)
    return h.mine.concat(h.copies)[0]
  }
  const dense = row("custom", { cpu: { max_mhz_dense: 3000 } })
  assert.equal(dense.effect, "Stock + Zen 4c ≤ 3000 MHz")
  assert.match(dense.tip, /Zen 4c ≤ 3000 MHz/)
  assert.equal(row("mine", { smu: { soc_tdc_a: 40, soc_edc_a: 60 } }).effect, "Stock + SoC TDC 40 A, SoC EDC 60 A")
  assert.equal(row("mine", { gpu: { power_window_ms: 28 } }).effect, "Stock + GPU window 28 ms")
  // More differences than the comparison lists, none of them one of the words a profile goes by.
  const many = { smu: { tctl_c: 85, tdc_a: 60, edc_a: 90, soc_tdc_a: 40 }, cpu: { min_mhz: 1200, smt: false, idle_max: "C1" } }
  assert.equal(row("custom", many).effect, "Tctl 85 °C · TDC 60 A")
  assert.equal(row("custom", {}).effect, "same as Stock")
  // SMT switched off and on again: a setting, and what stock is.
  const back = row("custom", { cpu: { smt: true } })
  assert.equal(back.effect, "no changes")
  assert.match(back.tip, /Everything at stock/)
  // The search writes an offset for every core, 0 where it found none.
  assert.equal(M.profileSummary(profile("auto-co", { smu: { co_cores: { 0: -10, 1: 0, 2: 0 } } })), "CO on 1 core")
  // A core held at 0 under an all-core offset is a setting of its own.
  assert.equal(row("mine", { smu: { co_all: -5, co_cores: { 3: 0 } } }).effect, "Stock + CO all −5 (1 per core)")
})

test("flatTune leaves out what is unset and treats Curve Optimizer 0 as unset", () => {
  assert.deepEqual(M.flatTune({ cpu: { boost: null, epp: "" }, smu: { co_all: 0, co_cores: { 0: 0, 1: -5 } }, fans: { curves: {} } }),
    { "smu.co_cores.1": -5 })
  assert.deepEqual(M.flatTune(null), {})
})

test("the built-ins' strip says what each does in a word or two", () => {
  assert.deepEqual(builtins.map(p => M.builtinSub(p)), ["untouched", "low power", "everyday", "full speed", "up to 120 W"])
})

test("row states use one vocabulary; a safe profile carries no test words", () => {
  const words = p => M.homeRowState(p, false, false).map(s => s.text + "/" + s.kind).join(" ")
  assert.equal(M.homeRowState(coTest, true, false)[0].text, "running")
  assert.equal(words(profile("a", maxTune, { risky: true })), "not tested/todo")
  assert.equal(words(coTest), "per-core test not run/todo", "Curve Optimizer needs a per-core pass")
  assert.equal(words(profile("b", maxTune, { risky: true, cpu_test: { passed: true, errors: 0, seconds: 120, time: 1 } })), "tested 2 min/")
  assert.equal(words(profile("c", maxTune, { risky: true, cpu_test: { passed: false, errors: 2, seconds: 60, time: 1 } })), "failed test/fault")
  assert.equal(words(profile("d", {}, { crashes: 1 })), "crashed once/fault")
  assert.equal(words(profile("e", {}, { crashes: 3 })), "crashed 3×/fault")
  assert.equal(words(builtins[2]), "", "a safe profile")
  assert.equal(M.homeRowState(profile("f", maxTune, { risky: true }), false, true)[0].text, "duplicate", "a copy of a built-in says so first")
})

test("Home's list: the built-ins as cells, named profiles as rows, three or more forks folded", () => {
  const two = status({ profiles: builtins.concat([coTest, profile("custom", { cpu: { governor: "performance" } }), profile("custom-2", clone(maxTune), { risky: true })]) })
  let h = M.homeProfiles(two)
  assert.deepEqual(h.builtins.map(c => c.label), ["Stock", "Eco", "Balanced", "Perf", "Max"])
  assert.equal(h.builtins[4].risky, true)
  assert.equal(M.armBeforeApply(two, "max"), true, "Max sets limits that stay until reboot: a two-click apply")
  assert.deepEqual(h.mine.map(r => r.name), ["co-test", "custom", "custom-2"], "two forks stay in the list")
  assert.deepEqual(h.copies, [])

  const many = status({ profiles: two.profiles.concat([profile("custom-3", { cpu: { boost: true, epp: "performance" }, fans: { profile: "balanced" } }, { crashes: 1 })]) })
  h = M.homeProfiles(many)
  assert.deepEqual(h.mine.map(r => r.name), ["co-test"])
  assert.deepEqual(h.copies.map(r => r.name), ["custom", "custom-2", "custom-3"])
  assert.deepEqual(h.duplicates, ["custom-2"], "only an exact copy of a built-in is a duplicate")
  assert.equal(h.copiesNote, "1 same as a built-in · 1 crashed")
  assert.equal(h.mine[0].on, true)

  // Clean up leaves one that something goes by: with it would go a rule, or
  // what the boot, a rule that ends or the watchdog goes to.
  for (const use of [{ base: "custom-2" }, { watchdog: { fallback: "custom-2" } }, { rules: [{ matcher: "steam-game", profile: "custom-2" }] }]) {
    h = M.homeProfiles(Object.assign({}, many, use))
    assert.deepEqual(h.duplicates, [], JSON.stringify(use))
    assert.equal(h.copies.length, 3)
  }

  // The running profile is never folded away.
  h = M.homeProfiles(Object.assign({}, many, { active: "custom-2" }))
  assert.deepEqual(h.mine.map(r => r.name), ["co-test", "custom-2", "custom", "custom-3"], "two left to fold: they stay rows")
  assert.deepEqual(h.copies, [])
  assert.deepEqual(h.duplicates, [], "nor offered for deletion")
  assert.equal(M.isCopy("custom-12"), true)
  assert.equal(M.isCopy("customised"), false)
  assert.deepEqual(M.homeProfiles(null), { builtins: [], mine: [], copies: [], copiesNote: "", duplicates: [] })
})

test("Home's status: what is running, then what needs the owner, failures first", () => {
  let s = M.homeStatus(status(), null, null, pass)
  assert.equal(s.name, "co-test")
  assert.deepEqual(s.items.map(i => i.key), ["test"])
  assert.equal(s.items[0].title, "Per-core test not run")
  assert.equal(s.items[0].detail, "The 30 s all-core pass does not prove the offset")
  assert.deepEqual(s.items[0].action, { kind: "test", door: "test" })
  assert.equal(s.ok, "Watchdog on, never tripped · no hardware errors · memory passed")

  // Nothing to do on a safe profile with the memory tested.
  s = M.homeStatus(status({ active: "balanced", base: "balanced" }), null, null, pass)
  assert.deepEqual(s.items, [])
  assert.equal(M.homeStatus(null), null)
})

test("Home's status: limits an earlier profile left say their value when the daemon knows it", () => {
  const held = { stock: null, applied: {}, needs_reboot: ["stapm", "fast", "slow", "tctl"] }
  let s = M.homeStatus(status({ active: "balanced", smu: held }), null, null, pass)
  assert.deepEqual(s.items.map(i => [i.key, i.title]), [["held", "CPU limits left by an earlier profile"]])
  assert.equal(s.items[0].detail, "Back to stock when you reboot")
  assert.equal(s.items[0].action.door, "cpu")
  s = M.homeStatus(status({ active: "balanced", smu: Object.assign({}, held, { applied: { fast_w: 120 } }) }), null, null, pass)
  assert.equal(s.items[0].title, "CPU power limit still 120 W")
})

test("Home's status: the memory's test, the watchdog and the kernel's errors", () => {
  const safe = { active: "balanced" }
  let s = M.homeStatus(status(safe), null, null, { state: "", mts: 6400, record: null })
  assert.deepEqual(s.items.map(i => [i.key, i.tone, i.title, i.detail]), [["memory", "todo", "Memory not tested", "at 6400 MT/s"]])
  assert.equal(s.items[0].action.kind, "memtest")
  s = M.homeStatus(status(safe), null, null, { state: "partial", mts: 6400, record: { mib: 7633, total_mib: 15591 } })
  assert.equal(s.items[0].title + " · " + s.items[0].detail, "Memory only partly tested · 7.5 of 15.2 GiB covered")
  s = M.homeStatus(status(safe), null, null, { state: "fail", mts: 6400, record: { time: 880 } })
  assert.deepEqual([s.items[0].tone, s.items[0].title, s.items[0].detail], ["fail", "Memory test failed", "at 6400 MT/s · 2 min ago"])

  s = M.homeStatus(status(Object.assign({ watchdog: { enabled: false, last_trip: null } }, safe)), null, null, pass)
  assert.deepEqual(s.items.map(i => i.key), ["watchdog"])
  assert.equal(s.ok, "no hardware errors · memory passed")

  // A trip in the last day and a machine check come before any to-do.
  const trip = { time: 760, reason: "mce", value: 1, from: "auto-co", to: "stock" }
  s = M.homeStatus(status({ active: "stock", health: { mce: 1, gpu_hangs: 2 }, watchdog: { enabled: true, last_trip: trip },
    smu: { applied: {}, needs_reboot: ["fast"] } }), null, null, { state: "", mts: null, record: null })
  assert.deepEqual(s.items.map(i => i.key), ["errors", "trip", "held", "memory"])
  assert.equal(s.items[0].title, "1 machine check · 2 GPU resets")
  assert.equal(s.items[0].detail, "Hardware errors since the daemon started")
  assert.equal(s.items[1].title, "Watchdog stepped in 4 min ago")
  assert.equal(s.items[1].detail, "Switched from auto-co to Stock")
  assert.equal(s.ok, "Watchdog on, last tripped 4 min ago")
  // An older trip is history: the ok line still says when.
  s = M.homeStatus(status(Object.assign({ watchdog: { enabled: true, last_trip: Object.assign({}, trip, { time: 1000 - 3 * 86400 }) } }, safe)), null, null, pass)
  assert.deepEqual(s.items, [])
  assert.equal(s.ok, "Watchdog on, last tripped 3 d ago · no hardware errors · memory passed")
})

test("Home's status: a failed test, a crash, and a profile never tested", () => {
  const failed = Object.assign({}, coTest, { cpu_test: { kind: "cpu-per-core", passed: false, errors: 2, seconds: 600, time: 400 }, crashes: 2 })
  let s = M.homeStatus(status({ profiles: builtins.concat([failed]) }), null, null, pass)
  assert.deepEqual(s.items.map(i => [i.key, i.tone]), [["crashed", "fail"], ["test", "fail"]])
  assert.equal(s.items[0].title, "co-test crashed 2×")
  assert.equal(s.items[1].title, "co-test failed its per-core test")
  assert.equal(s.items[1].detail, "10 min ago")

  assert.equal(M.homeStatus(status({ active: "auto-co" }), null, null, pass).items[0].title, "auto-co has no stability test")
})

test("every word Home's new blocks say is in en.json", () => {
  const strings = require("../i18n/en.json")
  const keys = []
  const t = k => { keys.push(k); return k }
  const st = status({ health: { mce: 1, gpu_hangs: 1 }, smu: { applied: {}, needs_reboot: ["fast"] },
    watchdog: { enabled: false, last_trip: { time: 900, from: "max", to: "stock" } } })
  M.homeStatus(st, t, (k, n) => { keys.push(k); return k }, { state: "partial", mts: 6400, record: { mib: 1, total_mib: 2 } })
  M.homeProfiles(st, t)
  assert.ok(keys.length > 20)
  keys.forEach(k => assert.ok(strings[k] !== undefined, "missing " + k))
})
