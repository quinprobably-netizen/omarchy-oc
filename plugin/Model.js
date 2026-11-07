// Pure helpers for the Overclock panel. No QML types here so
// tests/model.test.js can load this file under node.
//
// Nerd Font glyphs are written as surrogate-pair escapes: raw private-use
// characters do not survive every editor and QML's JS engine reads \uXXXX
// pairs everywhere.

var RISKY_PREFIXES = ["smu."]
var RETRY_MS = 2000

var PROFILE_ICONS = {
  stock: "󰋜",        // 󰋜 (home: the baseline; not Automation's ↻)
  eco: "󰌪",          // 󰌪
  balanced: "󰾅",     // 󰾅
  performance: "󰓅",  // 󰓅
  max: "󱐋"           // 󱐋
}
var PROFILE_ICON_OTHER = "󰒓"  // 󰒓

var PROFILE_LABELS = { stock: "Stock", eco: "Eco", balanced: "Balanced", performance: "Perf", max: "Max" }

// ---- pages and navigation ---------------------------------------------------
//
// Every page by key. `rail` pages get a button on the rail, in this order,
// the `foot` one pinned to the rail's bottom (Safety). The others are
// sub-pages: a page opens one (Home's memory row, a "Test" action) and its
// header's back link ("‹ Home") returns to the page it came from (a back
// stack of depth 1, see navigate()); `home` is where back goes when a
// sub-page was opened by name (the IPC `page` command), and the rail button
// lit meanwhile. `label` is the English fallback: the panel shows en.json
// "rail.<key>" for rail pages and "page.<key>" for sub-pages.
var PAGES = [
  { key: "home",   icon: "󰕮", label: "Home",   file: "Overview.qml", rail: true },  // 󰕮
  { key: "cpu",    icon: "󰍛", label: "CPU",    file: "Cpu.qml", rail: true },       // 󰍛
  { key: "gpu",    icon: "󰢮", label: "GPU",    file: "Gpu.qml", rail: true },       // 󰢮
  { key: "fans",   icon: "󰈐", label: "Fans",   file: "Fans.qml", rail: true },      // 󰈐
  { key: "safety", icon: "󰕥", label: "Safety", file: "Auto.qml", rail: true, foot: true },  // 󰕥
  { key: "memory", icon: "󰘚", label: "Memory", file: "Memory.qml", home: "home" },  // 󰘚
  { key: "test",   icon: "󰙨", label: "Test",   file: "Test.qml", home: "home" }     // 󰙨
]

// Older names that still open a page (IPC `page overview`, `page auto`).
var PAGE_ALIASES = { overview: "home", auto: "safety" }

// The rail's pages, top to bottom (the foot last).
var RAIL = PAGES.filter(function (p) { return p.rail === true })

// A page name (any case, or an alias) as its key; "" for no such page.
function pageKeyOrEmpty(name) {
  var k = String(name === null || name === undefined ? "" : name).trim().toLowerCase()
  if (Object.prototype.hasOwnProperty.call(PAGE_ALIASES, k)) k = PAGE_ALIASES[k]
  for (var i = 0; i < PAGES.length; i++) if (PAGES[i].key === k) return k
  return ""
}

// A page name as its key; an unknown name opens Home.
function pageKey(name) {
  return pageKeyOrEmpty(name) || "home"
}

// The page's index in PAGES (0, Home, when unknown).
function pageIndex(key) {
  var k = pageKeyOrEmpty(key)
  for (var i = 0; i < PAGES.length; i++) if (PAGES[i].key === k) return i
  return 0
}

function pageEntry(key) { return PAGES[pageIndex(key)] }

function pageSource(key) {
  var p = pageEntry(key)
  return "pages/" + (p.file || "Placeholder.qml")
}

function isRailPage(key) {
  var k = pageKeyOrEmpty(key)
  return k !== "" && pageEntry(k).rail === true
}

function isSubPage(key) {
  var k = pageKeyOrEmpty(key)
  return k !== "" && pageEntry(k).rail !== true
}

// The page's index on the rail, −1 for a sub-page.
function railIndex(key) {
  var k = pageKeyOrEmpty(key)
  for (var i = 0; i < RAIL.length; i++) if (RAIL[i].key === k) return i
  return -1
}

// Where a sub-page's back link goes: the page it was opened from, else its
// `home`. "" on a rail page (it has no back link).
function backTarget(page, from) {
  var k = pageKey(page)
  if (!isSubPage(k)) return ""
  var f = pageKeyOrEmpty(from)
  if (f !== "" && f !== k) return f
  return pageEntry(k).home || "home"
}

// The rail button lit for `page` (opened from `from`): a rail page lights
// itself; a sub-page lights where its back link leads, or when that is
// another sub-page, that one's rail page.
function railKey(page, from) {
  var k = pageKey(page)
  if (isRailPage(k)) return k
  var b = backTarget(k, from)
  if (isRailPage(b)) return b
  var h = pageEntry(b).home || pageEntry(k).home || "home"
  return isRailPage(h) ? h : "home"
}

// ↑/↓: the rail page `delta` buttons on from the one lit, wrapping.
function railStep(page, from, delta) {
  var n = RAIL.length
  var i = railIndex(railKey(page, from))
  var d = delta < 0 ? -1 : 1
  return RAIL[((i + d) % n + n) % n].key
}

// The navigation state {page, from} after going to `name`. `how`:
//   "open"  from a page (a row, an action): a sub-page remembers the page it
//           was opened from, and its back link returns there
//   "jump"  the rail, the keyboard or IPC: a sub-page's back link goes to
//           its `home`
//   "back"  the back link (or Esc on a sub-page): `name` is ignored
// A rail page forgets any origin. Going to the page already shown keeps the
// state (a second "Test" click keeps "‹ CPU").
function navigate(state, name, how) {
  var cur = state && state.page ? pageKey(state.page) : "home"
  var curFrom = state && state.from ? pageKeyOrEmpty(state.from) : ""
  if (how === "back") {
    var b = backTarget(cur, curFrom)
    return b === "" ? { page: cur, from: "" } : { page: b, from: "" }
  }
  var k = pageKey(name)
  if (k === cur) return { page: cur, from: curFrom }
  if (!isSubPage(k)) return { page: k, from: "" }
  return { page: k, from: how === "open" ? cur : "" }
}

// ---- risk classification (mirrors tune::key_is_risky in the daemon) -------

// null, "", "stock" and "null" clear a key back to stock.
function clears(value) {
  if (value === null || value === undefined) return true
  if (typeof value === "string") {
    var s = value.trim()
    return s === "" || s === "stock" || s === "null"
  }
  return false
}

function num(value) {
  if (typeof value === "number") return isFinite(value) ? value : null
  if (typeof value === "string") {
    var s = value.trim()
    if (s === "") return null
    var n = Number(s)
    return isFinite(n) ? n : null
  }
  return null
}

// smu.* is risky except Curve Optimizer at 0 (that is stock); gpu.power_w
// is risky above stock (or when stock is unknown); clearing is never risky.
function isRisky(key, value, stockGpuW) {
  if (clears(value)) return false
  var parts = String(key).split(".")
  if (parts[0] === "smu") {
    if ((parts.length === 2 && parts[1] === "co_all") || (parts.length === 3 && parts[1] === "co_cores")) {
      return num(value) !== 0
    }
    return true
  }
  if (parts.length === 2 && parts[0] === "gpu" && parts[1] === "power_w") {
    var w = num(value), stock = num(stockGpuW)
    if (w === null || stock === null) return true
    return w > stock + 0.5
  }
  return false
}

// ---- staging --------------------------------------------------------------

function emptyStaged() {
  return { profile: "", changes: {} }
}

// Returns a new staged set with `key` added, aimed at `profile`. The staged
// set follows the active profile (R22): a live edit that forks a built-in
// into custom must not drop what was staged, so nothing here starts over.
function stage(staged, profile, key, value) {
  var out = retarget(staged, profile)
  out.changes[key] = value
  return out
}

// Returns a copy of the staged set aimed at `profile` (the newly active
// one, after a fork or a switch); an empty `profile` (offline) keeps the
// old target.
function retarget(staged, profile) {
  var out = emptyStaged()
  out.profile = staged && staged.profile ? String(staged.profile) : ""
  if (profile) out.profile = String(profile)
  if (staged && staged.changes) for (var k in staged.changes) out.changes[k] = staged.changes[k]
  return out
}

// The `edit` request Apply sends: the staged keys go to the active profile,
// the one now holding the edits, not the profile they were staged on.
function applyRequest(staged, active) {
  var s = retarget(staged, active)
  return { profile: s.profile, changes: s.changes, apply: true }
}

// The pages that carry the Apply bar themselves, in their bottom slot
// (components/StageBar.qml `inPage`): the bar above the page stands aside
// there.
var STAGE_IN_PAGE = ["cpu", "gpu"]
function stageInPage(page) {
  return STAGE_IN_PAGE.indexOf(String(page)) >= 0
}

function stagedCount(staged) {
  if (!staged || !staged.changes) return 0
  return Object.keys(staged.changes).length
}

// Readable names for the staged keys (tune::key_is_risky lists them): the
// stem and its unit, with a Curve Optimizer value as a signed count.
var STAGED_LABELS = {
  "smu.fast_w": ["PPT fast", " W"], "smu.slow_w": ["PPT slow", " W"], "smu.stapm_w": ["STAPM", " W"],
  "smu.tctl_c": ["Tctl", " °C"], "smu.tdc_a": ["TDC", " A"], "smu.edc_a": ["EDC", " A"],
  "smu.soc_tdc_a": ["SoC TDC", " A"], "smu.soc_edc_a": ["SoC EDC", " A"],
  "smu.co_all": ["CO all cores", null],
  "gpu.power_w": ["GPU power", " W"], "gpu.min_mhz": ["GPU min", " MHz"], "gpu.max_mhz": ["GPU max", " MHz"],
  "gpu.power_window_ms": ["GPU window", " ms"]
}

// One staged change as the stage bar lists it: "PPT fast 65 W", "Core 2
// −15", "GPU power 190 W", "Tctl stock" for a clear. Keys with no label
// print as themselves. The value is neutralised: it may be typed text.
function stagedLabel(key, value) {
  var k = String(key)
  var parts = k.split(".")
  var name, unit = null, co = false
  if (parts.length === 3 && parts[0] === "smu" && parts[1] === "co_cores") { name = "Core " + parts[2]; co = true }
  else if (STAGED_LABELS[k]) { name = STAGED_LABELS[k][0]; unit = STAGED_LABELS[k][1]; co = unit === null }
  else name = k
  if (clears(value)) return name + " stock"
  var n = num(value)
  if (n === null) return name + " " + plain(value)
  if (co) return name + " " + fmtCo(n)
  return name + " " + (Math.round(n * 10) / 10) + (unit || "")
}

// What is staged, in one line: "PPT fast 65 W · Core 2 −15 · GPU power
// 190 W", in the order the keys were staged. "" when nothing is.
function stagedSummary(staged) {
  if (!staged || !staged.changes) return ""
  var out = []
  for (var k in staged.changes) out.push(stagedLabel(k, staged.changes[k]))
  return out.join(" · ")
}

// Returns a new staged set without `key` (a key that went live instead,
// such as Curve Optimizer back to 0, must not be applied twice).
function unstage(staged, key) {
  var out = emptyStaged()
  if (!staged) return out
  out.profile = staged.profile || ""
  for (var k in staged.changes || {}) if (k !== key) out.changes[k] = staged.changes[k]
  return out
}

function splitEdit(changes, stockGpuW) {
  var out = { safe: {}, risky: {} }
  if (!changes) return out
  for (var k in changes) (isRisky(k, changes[k], stockGpuW) ? out.risky : out.safe)[k] = changes[k]
  return out
}

// ---- text -----------------------------------------------------------------

// For a sink whose text format the plugin cannot set (bar tooltips): the
// angle brackets that make Qt treat a string as rich text become their
// single-angle quotation marks.
function plain(s) {
  if (s === null || s === undefined) return ""
  return String(s).replace(/</g, "‹").replace(/>/g, "›")
}

function fmt(v, digits, unit) {
  var n = num(v)
  if (n === null) return "—"
  return n.toFixed(digits || 0) + (unit || "")
}

function ghz(mhz) {
  var n = num(mhz)
  return n === null ? "—" : (n / 1000).toFixed(1) + "G"
}

function gib(mib) {
  var n = num(mib)
  return n === null ? "—" : (n / 1024).toFixed(1)
}

// A core that fails under test gets a Curve Optimizer value 5 closer to 0.
function suggestCo(v) {
  var n = num(v)
  if (n === null) return 0
  return Math.min(0, n + 5)
}

function profileIcon(name) {
  return PROFILE_ICONS[name] || PROFILE_ICON_OTHER
}

function profileLabel(name) {
  return PROFILE_LABELS[name] || String(name || "")
}

// ---- status readers -------------------------------------------------------

function reading(st, block) {
  return st && st[block] && st[block].reading ? st[block].reading : null
}

function cpuTemp(st) { var r = reading(st, "cpu"); return r ? r.temp : null }
function gpuTemp(st) { var r = reading(st, "gpu"); return r ? r.temp : null }
function cpuMhz(st) { var r = reading(st, "cpu"); return r ? r.mhz_avg : null }
function gpuMhz(st) { var r = reading(st, "gpu"); return r ? r.act_mhz : null }

function pendingRemaining(st) {
  return st && st.pending ? Math.max(0, Math.round(Number(st.pending.remaining) || 0)) : -1
}

// What the Keep/Revert bar under every page shows, or null while nothing
// is pending. The label is neutralised: it names a user profile.
function pendingInfo(st) {
  if (!st || !st.pending) return null
  var name = String(st.pending.profile || "")
  return { profile: name, label: plain(profileLabel(name)), remaining: pendingRemaining(st) }
}

// The share of the Keep/Revert window left (0..1), for the countdown rule
// along the bar's bottom edge; null while nothing is pending or the
// window's length (status.confirm_seconds) is unknown.
function pendingFraction(st) {
  if (!st || !st.pending) return null
  var total = num(st.confirm_seconds)
  if (total === null || total <= 0) return null
  return Math.max(0, Math.min(1, pendingRemaining(st) / total))
}

function profileEntry(st, name) {
  if (!st || !st.profiles) return null
  for (var i = 0; i < st.profiles.length; i++) if (st.profiles[i].name === name) return st.profiles[i]
  return null
}

// ---- Home: the profile list -------------------------------------------------
//
// Home's dominant element: one row per profile, the built-ins then the
// owner's own ("Yours"), each saying what it does ("full speed · Cool
// curve") and where it stands ("active", "risky · untested"). A click
// applies (rowAction).

// A profile's recorded stability tests (its cpu_test / gpu_test, one per
// profile and kind): [{kind: "cpu"|"gpu", passed, errors, seconds, time,
// perCore}]; `perCore` a CPU run that was the per-core one (isPerCoreRun).
// The per-core run an all-core one came after (cpu_per_core_test, a newer
// daemon) follows the CPU entry.
function profileTests(p) {
  var out = []
  if (!p) return out
  var add = function(kind, r) {
    if (!r || typeof r !== "object") return
    out.push({ kind: kind, passed: !!r.passed, errors: num(r.errors) || 0, seconds: num(r.seconds), time: num(r.time),
      perCore: kind === "cpu" && isPerCoreRun(r) })
  }
  add("cpu", p.cpu_test)
  var pc = p.cpu_per_core_test
  var cpuTime = p.cpu_test && typeof p.cpu_test === "object" ? num(p.cpu_test.time) : null
  if (pc && typeof pc === "object" && num(pc.time) !== cpuTime) add("cpu", pc)
  add("gpu", p.gpu_test)
  return out
}

// Whether a profile's tune sets any Curve Optimizer value (lib/test.js
// hasCo, which this file cannot import).
function setsCo(p) {
  var smu = p && p.tune && p.tune.smu ? p.tune.smu : null
  if (!smu) return false
  if ((num(smu.co_all) || 0) !== 0) return true
  var cores = smu.co_cores && typeof smu.co_cores === "object" ? smu.co_cores : {}
  for (var k in cores) if ((num(cores[k]) || 0) !== 0) return true
  return false
}

// ---- Curve Optimizer needs the per-core test ---------------------------------
// An all-core pass says little about Curve Optimizer: under all-core load
// every core sits at a low clock, where an undervolt has margin to spare;
// the faults show on one core boosting alone. So a profile that sets CO is
// "tested" only once a per-core CPU run passed on its settings.
// (lib/test.js and lib/cpu.js carry the same rule; QML's `.import` would
// not load under node.)

// Whether a recorded CPU result was a per-core run: its `kind` (a newer
// daemon), else, from before results carried one, the per-core run's
// marks in its peaks (each core's clock, the busiest-core series).
function isPerCoreRun(r) {
  if (!r || typeof r !== "object") return false
  if (r.kind) return r.kind === "cpu-per-core"
  var pk = r.peaks && typeof r.peaks === "object" ? r.peaks : null
  return !!pk && ((Array.isArray(pk.cores) && pk.cores.length > 0) || pk.cpu_mhz_series === "cpu_mhz_max")
}

// The profile's per-core record: its cpu_per_core_test (kept when an
// all-core run follows), else a cpu_test that was a per-core run; null.
function perCoreResult(p) {
  if (!p) return null
  if (p.cpu_per_core_test && typeof p.cpu_per_core_test === "object") return p.cpu_per_core_test
  return isPerCoreRun(p.cpu_test) ? p.cpu_test : null
}

// Sets Curve Optimizer and no per-core run passed on these settings.
function perCoreUntested(p) {
  if (!setsCo(p)) return false
  var r = perCoreResult(p)
  return !(r && r.passed === true)
}

// A profile's test-and-keep verdict ({kind, text, tip}; {kind: "", text:
// "", tip: ""} for none): `tip` is the line the row's tooltip carries,
// and crashed / failed mark the row (profileRows). Only a risky profile
// carries test words (one that sets SMU limits, Curve Optimizer or the
// GPU's power limit above stock: the daemon's `risky`); a safe one gets
// none beyond a real fault. By weight:
//   crashed   active during an unclean shutdown (`crashes`)
//   failed    a recorded stability test failed ("failed test")
//   notkept   risky (sets SMU values) and never kept through its Keep/Revert
//             window: "not kept" (one word per idea: "untested" is no test)
//   partial   sets Curve Optimizer and its tests passed, but no per-core
//             run did (perCoreUntested): "per-core untested"
//   tested    a recorded test passed: "tested 2 min" (the longest passed
//             run), or "kept and tested" when also kept
// `tip` is "" when the tooltip's other lines already say it (crashed, not
// kept): "Kept and tested · 30 min", "Per-core untested".
function tileVerdict(p) {
  var none = { kind: "", text: "", tip: "" }
  if (!p) return none
  var tests = profileTests(p)
  var failed = tests.some(function(t) { return !t.passed })
  if ((num(p.crashes) || 0) > 0) return { kind: "crashed", text: "crashed", tip: "" }
  if (failed) return { kind: "failed", text: "failed test", tip: "Failed a stability test" }
  if (!p.risky) return none
  if (!p.confirmed) return { kind: "notkept", text: "not kept", tip: "" }
  if (tests.length === 0) return none
  if (perCoreUntested(p)) return { kind: "partial", text: "per-core untested", tip: "Per-core untested" }
  var longest = null
  tests.forEach(function(t) { if (t.passed && t.seconds !== null && (longest === null || t.seconds > longest)) longest = t.seconds })
  var d = fmtDuration(longest)
  return { kind: "tested", text: "kept and tested", tip: "Kept and tested" + (d !== "" ? " · " + d : "") }
}

// A profile's test state, the one reading the rows, the state sentence
// and the Stability test line share: {state, seconds, failed}, or null
// for a profile that carries no test words (a safe one with no failure).
//   "fail"      a recorded run failed (`failed`: the first such
//               profileTests entry), on any profile: a real fault
//   "untested"  risky, no run on record
//   "partial"   risky, sets Curve Optimizer and no per-core run passed
//   "pass"      risky, a run passed; `seconds` the longest passed run
//               (null when unknown)
function profileTestState(p) {
  if (!p) return null
  var tests = profileTests(p)
  var failed = tests.filter(function(t) { return !t.passed })
  if (failed.length) return { state: "fail", seconds: null, failed: failed[0] }
  if (!p.risky) return null
  if (tests.length === 0) return { state: "untested", seconds: null, failed: null }
  if (perCoreUntested(p)) return { state: "partial", seconds: null, failed: null }
  var longest = null
  tests.forEach(function(t) { if (t.seconds !== null && (longest === null || t.seconds > longest)) longest = t.seconds })
  return { state: "pass", seconds: longest, failed: null }
}

// What a profile does, for its row on Home, in the owner's terms: what it
// does to the CPU, then the fan curve it picks, as facts the row joins
// with " · ":
//   ["factory defaults"]            Stock (and any built-in setting nothing)
//   ["low power", "Quiet curve"]    Eco; "boost on", "full speed" likewise
//   ["PPT 120 W", "Cool curve"]     Max: the overclock outranks the speed word
//   ["CO all −5"]                   an owner's profile leaving the fans alone
//   ["empty", "your edits save here"]  Custom (the panel's own fork profile)
//                                   before its first edit
//   ["no changes"]                  any other profile that sets nothing
// The CPU: the SMU's power limit ("PPT 120 W") and Curve Optimizer ("CO all
// −5", "CO 3 cores"); with neither, what the CPU is set to be ("low
// power": boost off or the power EPP; "full speed": the performance
// governor or EPP; "boost on"); a clock cap ("≤ 4000 MHz"). A profile that
// leaves the CPU alone shows its GPU power limit ("GPU 190 W") instead.
// The fans: fanEffect ("Cool curve"). [] without a tune in the status.
function profileEffect(p) {
  if (!p || !p.tune) return []
  var t = p.tune
  var smu = t.smu || {}, cpu = t.cpu || {}, gpu = t.gpu || {}, fans = t.fans || {}
  var out = []
  var fast = num(smu.fast_w), slow = num(smu.slow_w), stapm = num(smu.stapm_w)
  var ppt = fast !== null ? fast : slow !== null ? slow : stapm
  if (ppt !== null) out.push("PPT " + ppt + " W")
  var coCores = 0
  if (smu.co_cores && typeof smu.co_cores === "object")
    for (var k in smu.co_cores) if ((num(smu.co_cores[k]) || 0) !== 0) coCores++
  if ((num(smu.co_all) || 0) !== 0) out.push("CO all " + fmtCo(smu.co_all))
  else if (coCores) out.push("CO " + coCores + (coCores === 1 ? " core" : " cores"))
  if (out.length === 0) {
    if (cpu.boost === false || cpu.epp === "power") out.push("low power")
    else if (cpu.governor === "performance" || cpu.epp === "performance") out.push("full speed")
    else if (cpu.boost === true) out.push("boost on")
  }
  if (num(cpu.max_mhz) !== null) out.push("≤ " + num(cpu.max_mhz) + " MHz")
  if (out.length === 0 && num(gpu.power_w) !== null) out.push("GPU " + num(gpu.power_w) + " W")
  var curve = fanEffect(fans, homeLabel(p.name))
  if (curve !== "") out.push(curve)
  if (out.length) return out
  if (p.builtin || p.name === "stock") return ["factory defaults"]
  return p.name === "custom" ? ["empty", "your edits save here"] : ["no changes"]
}

// A profile's name as Home shows it: the built-ins' labels ("Perf"), the
// owner's own names exactly as typed ("co-test"), and the panel's own fork
// profile "custom" as "Custom" (lib/auto.js displayName's rule).
function homeLabel(name) {
  var s = plain(profileLabel(name))
  return s === "custom" ? "Custom" : s
}

// Home's profile list: {builtins: [row], mine: [row]}, each in the
// daemon's order; the owner's own ("Yours") under the built-ins. A row:
//   name, label, icon   the profile ("performance", "Perf", its glyph)
//   on                  the active profile
//   risky               sets risky values (the daemon's `risky`)
//   effect              what it does, one line: "full speed · Cool curve"
//                       (profileEffect)
//   state               the right-hand words, [{text, kind}] (kind
//                       "active" accent, "fault" urgent, "" dim):
//                         the active one          "active"
//                         a risky one             "risky · untested",
//                                                 "risky · ✓ 2 min short",
//                                                 "risky · ✓ 30 min",
//                                                 "risky · per-core untested"
//                         a real fault, any row   "✗ failed", "✗ crashed"
//                                                 (after "risky ·" on a
//                                                 risky one)
//                       a safe profile carries no test words
//   caveat              what applying a risky profile does: "20 s to keep
//                       or revert", and "· PPT stays until reboot" when it
//                       sets SMU limits whose stock values cannot be read
//                       back (stockUnreadable); "" on a safe one. Home
//                       shows it on hover and keyboard focus (the
//                       tooltip's first line): the rows keep one height
//   note                the ACTIVE risky row's second line, the one line
//                       a row adds: its Keep window counting down ("14 s
//                       to keep or revert · PPT stays until reboot",
//                       `noteHot`: in accent), else the limits it left
//                       until reboot ("PPT stays until reboot"); "" on
//                       every other row
//   noteHot             the note is the Keep window counting down
//   arms                applying it is a two-click apply (armBeforeApply)
//   summary, verdict, test, crashes, neverKept   for the tooltip
//                       (profileRowTip)
// `t` the panel's strings (home.row.*); the keys stand in without it.
function profileRows(st, t) {
  var out = { builtins: [], mine: [] }
  if (!st || !st.profiles) return out
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k) { return String(tt(k)) }
  var held = stockUnreadable(st)
  var secs = num(st.confirm_seconds) || 20
  st.profiles.forEach(function(p) {
    var on = p.name === st.active
    var test = profileTestState(p)
    var verdict = tileVerdict(p)
    var state = []
    var add = function(text, kind) {
      if (state.length) state.push({ text: "·", kind: "" })
      state.push({ text: text, kind: kind })
    }
    if (p.risky && !on) add(w("home.row.risky"), "")
    if (verdict.kind === "crashed") add(w("home.row.crashed"), "fault")
    else if (test && test.state === "fail") add(w("home.row.failed"), "fault")
    else if (p.risky && !on) {
      if (!test || test.state === "untested") add(w("home.row.untested"), "")
      else if (test.state === "partial") add(w("home.row.partial"), "")
      else {
        var d = fmtDuration(test.seconds)
        var short = test.seconds === null || test.seconds < SHORT_TEST_SECONDS
        add("✓" + (d !== "" ? " " + d : "") + (short ? " " + w("home.row.short") : ""), "")
      }
    }
    if (on) add(w("home.row.active"), "active")
    var holds = held && raisesSmuLimits(p)
    var keepText = function(s) { return w("home.row.keep").replace("%1", s) + (holds ? " · " + w("home.row.held") : "") }
    var caveat = p.risky ? keepText(secs) : ""
    var rem = pendingRemaining(st)
    var counting = on && rem >= 0 && String(st.pending.profile || "") === String(p.name)
    var note = !on || !p.risky ? "" : counting ? keepText(rem) : holds ? w("home.row.held") : ""
    var r = {
      name: p.name,
      label: homeLabel(p.name),
      icon: profileIcon(p.name),
      on: on,
      builtin: !!p.builtin,
      risky: !!p.risky,
      effect: profileEffect(p).join(" · "),
      state: state,
      caveat: caveat,
      note: note,
      noteHot: counting,
      arms: armBeforeApply(st, p.name),
      summary: profileSummary(p),
      verdict: verdict,
      test: test,
      crashes: num(p.crashes) || 0,
      neverKept: !!p.risky && !p.confirmed
    }
    if (r.builtin) out.builtins.push(r)
    else out.mine.push(r)
  })
  return out
}

// A row's tooltip, one fact a line: a risky row's caveat first (what
// applying it does, "20 s to keep or revert · PPT stays until reboot":
// only the active row shows its note on the row), "Active", all it sets
// (the row shows what it does in short), the verdict in full ("Kept and
// tested · 30 min", "Per-core untested"), "Crashed 2× at boot", never
// kept (and that it reverts unless kept; not after the caveat, which says
// as much), and why it needs a second click
// (`row.arms`). `words` {active, crashed (%1 = the count), neverkept,
// armed}.
function profileRowTip(row, words) {
  if (!row) return ""
  var w = words || {}
  var lines = []
  if (!row.on && row.caveat) lines.push(row.caveat)
  if (row.on && w.active) lines.push(w.active)
  if (row.summary) lines.push(row.summary)
  if (row.verdict && row.verdict.tip) lines.push(row.verdict.tip)
  if (row.crashes > 0 && w.crashed) lines.push(String(w.crashed).replace("%1", row.crashes))
  if (row.neverKept && !row.on && !row.caveat && w.neverkept) lines.push(w.neverkept)
  if (row.arms && !row.on && w.armed) lines.push(w.armed)
  return lines.join("\n")
}

// The active profile's test record, the line under the grid:
// {text, hint, state: "none" | "pass" | "fail"}.
//   "co-test passed CPU 2 min and GPU 1 min, 7 h ago"
//   "co-test failed CPU 2 min (3 errors) and passed GPU 1 min, 7 h ago"
//   "Max has no stability test yet"   (only a risky profile: one that
//                                      sets SMU values; else "")
// A safe profile carries no test words: "" unless a run on it failed.
// A per-core CPU run on a profile that sets Curve Optimizer is named so
// ("co-test passed per-core 30 min and GPU 1 min, 7 h ago").
// `hint` (dim, under it): such a profile with no per-core pass is
// "Per-core untested" (perCoreUntested); a passed CPU run shorter than
// SHORT_TEST_SECONDS on it says little about its margins.
var SHORT_TEST_SECONDS = 1800  // lib/test.js SHORT_SECONDS
var TEST_KIND_WORDS = { cpu: "CPU", gpu: "GPU" }
function activeTestLine(st) {
  var p = st ? profileEntry(st, st.active) : null
  if (!p) return { text: "", hint: "", state: "none" }
  var label = homeLabel(p.name)
  var tests = profileTests(p)
  if (!p.risky && !tests.some(function(t) { return !t.passed })) return { text: "", hint: "", state: "none" }
  if (tests.length === 0) return { text: label + " has no stability test yet", hint: "", state: "none" }
  var co = setsCo(p)
  var run = function(t) {
    var d = fmtDuration(t.seconds)
    var word = co && t.kind === "cpu" ? (t.perCore ? "per-core" : "CPU") : TEST_KIND_WORDS[t.kind]
    return word + (d !== "" ? " " + d : "") + (!t.passed && t.errors > 0 ? " (" + t.errors + (t.errors === 1 ? " error)" : " errors)") : "")
  }
  var failed = tests.filter(function(t) { return !t.passed })
  var passed = tests.filter(function(t) { return t.passed })
  var clauses = []
  if (failed.length) clauses.push("failed " + failed.map(run).join(" and "))
  if (passed.length) clauses.push("passed " + passed.map(run).join(" and "))
  var newest = null
  tests.forEach(function(t) { if (t.time !== null && (newest === null || t.time > newest)) newest = t.time })
  var when = newest !== null ? ago(newest, st.time) : ""
  // The run that proves a CO profile: its per-core pass.
  var cpu = tests.filter(function(t) { return t.kind === "cpu" && t.perCore })[0]
  var short = !!cpu && cpu.passed && cpu.seconds !== null && cpu.seconds < SHORT_TEST_SECONDS && co
  var untested = !failed.length && perCoreUntested(p)
  return {
    text: label + " " + clauses.join(" and ") + (when !== "" ? " · " + when : ""),
    hint: untested ? "Per-core untested"
      : short ? "Short runs say little about CO margins" : "",
    state: failed.length ? "fail" : "pass"
  }
}

// Home's subtitle under the "Profiles" title, as Segments parts (the
// profile's name in fg, the rest dim): where things stand in one line.
// One word for the profile in force, "active" (as its row says); a risky
// one says whether it is kept, or the Keep window's countdown; then the
// automation (homeAutomation):
//   "Stock active · Automation off"
//   "Max active · reverting in 14 s · Automation off"   (Keep window)
//   "co-test active · kept · Automation on · 2 rules"
// The test state is the Health well's. Only the automation without an
// active profile the status lists; [] without a status.
function homeSubtitle(st, t, tn) {
  if (!st) return []
  var tt = typeof t === "function" ? t : function(k) { return k }
  var parts = []
  var p = profileEntry(st, st.active)
  if (p) {
    parts.push([homeLabel(p.name), "f"], [String(tt("home.state.active")), "w"])
    var rem = pendingRemaining(st)
    if (rem >= 0 && String(st.pending.profile || "") === String(p.name))
      parts.push(["·", "w"], [String(tt("home.state.reverting")), "w"], [String(rem), "n"], ["s", "w"])
    else if (p.risky) parts.push(["·", "w"], [String(tt(p.confirmed ? "home.state.kept" : "home.state.notkept")), "w"])
    parts.push(["·", "w"])
  }
  return parts.concat(figureParts(homeAutomation(st, t, tn), "w"))
}

// The automation in a few words: "Automation off", "Automation on · 2
// rules", "Automation on · no rules", "Automation on · 2 rules → Max" (a
// rule's profile in force). `t`/`tn` are strings.t / strings.tn.
function homeAutomation(st, t, tn) {
  if (!st) return ""
  var tt = typeof t === "function" ? t : function(k) { return k }
  var ttn = typeof tn === "function" ? tn : function(k) { return tt(k) }
  var n = Array.isArray(st.rules) ? st.rules.length : 0
  var auto = !st.auto_switch ? String(tt("home.safety.auto.off"))
    : n === 0 ? String(tt("home.safety.auto.none"))
    : String(ttn("home.safety.auto.rules", n)).replace("%1", String(n))
  if (st.auto_switch && st.auto_profile) auto += " " + String(tt("home.safety.auto.to")).replace("%1", homeLabel(st.auto_profile))
  return auto
}

// Home's Health well: one line a concern, each a door; {clear, rows}.
// A row: {key, mark, title, detail, state, door, test, tip}
//   key     "watchdog" | "profile" | "memory"
//   mark    the glyph's tone: "ok" (the watchdog on: accent), "off" (dim),
//           "open" (a test to run: a dim ring), "fail" (urgent)
//   title   Segments parts in fg (an urgent "✗ … failed" part on a
//           failure): "Watchdog on", "Max untested", "Memory untested"
//   detail  dim parts after the title: "needs a test", "at 6400 MT/s"
//   state   parts on the right: "never tripped · Automation off"; an
//           urgent alert ("Tripped 2 h ago", "1 MCE") leads instead
//   door    the page the row opens: "safety", "test" (the active
//           profile's own test), "memory"
//   test    its Test button: "" none, "profile" (the Test page on the
//           active profile's test), "mem" (the Test page's memory tab)
//   tip     the record in full for the row's tooltip ("" for the page's)
// The rows, by what needs doing:
//   watchdog  always: on or off, then never / last tripped and the
//             automation (homeAutomation)
//   profile   the active profile, when it needs a test or one failed
//             (profileTestState "untested" / "partial" / "fail": only a
//             risky profile carries test words; a failure on any)
//   memory    the machine's memory test (a BIOS setting; `mem` is lib/
//             test.js memVerdict: {state "" | "partial" | "pass" | "fail",
//             mts, record}) until it passed; under a profile row only
//             when it failed (one test to run at a time, a fault always)
// `clear`: the watchdog on with nothing to report, no profile row and the
// memory passed. The watchdog row then says so on its own: "never tripped
// · memory ✓ passed" (the automation is the subtitle's).
function homeHealth(st, t, tn, mem) {
  var out = { clear: false, rows: [] }
  if (!st) return out
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k) { return String(tt(k)) }
  var wd = st.watchdog && typeof st.watchdog === "object" ? st.watchdog : null
  var alert = homeSafety(st, tt, tn).alert
  var m = mem && typeof mem === "object" ? mem : { state: "", mts: null, record: null }
  var mstate = m.state === "pass" || m.state === "partial" || m.state === "fail" ? m.state : ""
  // The active profile's own test.
  var p = profileEntry(st, st.active)
  var s = profileTestState(p)
  var prof = null
  if (s && s.state !== "pass") {
    var label = homeLabel(p.name)
    var line = activeTestLine(st)
    var tip = [line.text, line.hint].filter(function(x) { return x !== "" }).join("\n")
    if (s.state === "fail") {
      var f = s.failed
      var kind = setsCo(p) && f.kind === "cpu" ? (f.perCore ? "per-core" : "all-core") : TEST_KIND_WORDS[f.kind]
      var fa = f.time !== null ? ago(f.time, st.time) : ""
      prof = { key: "profile", mark: "fail", title: [[label, "f"], [w("home.health.failed").replace("%1", kind), "u"]],
        detail: fa !== "" ? figureParts(fa, "w") : [], state: [], door: "test", test: "profile", tip: tip }
    } else {
      var partial = s.state === "partial"
      prof = { key: "profile", mark: "open",
        title: [[label, "f"], [w(partial ? "home.health.partial" : "home.health.untested"), "f"]],
        detail: [[w(partial ? "home.health.needs.percore" : "home.health.needs"), "w"]],
        state: [], door: "test", test: "profile", tip: tip }
    }
  }
  var clear = !!(wd && wd.enabled) && alert === "" && prof === null && mstate === "pass"
  // The watchdog: an alert, else when it last tripped; then the automation.
  var trip = wd && wd.last_trip && typeof wd.last_trip === "object" ? wd.last_trip : null
  var state = []
  if (alert !== "") state.push([alert, "u"])
  else if (wd && trip) {
    var ta = ago(trip.time, st.time)
    if (ta !== "") state = [[w("home.health.tripped"), "w"]].concat(figureParts(ta, "w"))
  } else if (wd) state.push([w("home.health.never"), "w"])
  var tail = clear ? [[w("home.health.mem.passed"), "w"]] : figureParts(homeAutomation(st, tt, tn), "w")
  state = state.concat(state.length ? [["·", "w"]] : [], tail)
  out.rows.push({ key: "watchdog", mark: alert !== "" ? "fail" : wd && wd.enabled ? "ok" : "off",
    title: [[wd ? w(wd.enabled ? "safety.watchdog.on" : "safety.watchdog.off") : w("home.health.safety"), "f"]],
    detail: [], state: state, door: "safety", test: "", tip: "" })
  if (prof) out.rows.push(prof)
  // The memory, until its test passed.
  if (mstate !== "pass" && (prof === null || mstate === "fail")) {
    var mts = num(m.mts)
    var at = mts !== null ? [[w("home.health.at"), "w"], [String(mts), "n"], ["MT/s", "w"]] : []
    var title = mstate === "fail" ? [[w("home.health.mem"), "f"], [w("home.health.mem.failed"), "u"]]
      : [[w(mstate === "partial" ? "home.health.mem.partial" : "home.health.mem.untested"), "f"]]
    var r = m.record && typeof m.record === "object" ? m.record : null
    var ma = mstate === "fail" && r ? ago(r.time, st.time) : ""
    out.rows.push({ key: "memory", mark: mstate === "fail" ? "fail" : "open", title: title,
      detail: at.concat(ma !== "" ? (at.length ? [["·", "w"]] : []).concat(figureParts(ma, "w")) : []),
      state: [], door: "memory", test: "mem", tip: "" })
  }
  out.clear = clear
  return out
}

// "30 min" as Segments parts, each figure its own mono part: [["30",
// "n"], ["min", "w"]]; the words between in `wordKind`. (lib/tokens.js
// parts, which this file cannot import.)
function figureParts(text, wordKind) {
  var out = [], words = []
  String(text).trim().split(/\s+/).forEach(function(tok) {
    if (/^[−+±-]?\d[\d.,:]*%?$/.test(tok)) {
      if (words.length) { out.push([words.join(" "), wordKind]); words = [] }
      out.push([tok, "n"])
    } else if (tok !== "") words.push(tok)
  })
  if (words.length) out.push([words.join(" "), wordKind])
  return out
}

// What a click on the row for `name` does: "none" for the active profile
// (applying it again changes nothing, and for a risky one would reopen
// Keep/Revert), "arm" for the first click of a two-click apply
// (armBeforeApply; `armed` is the row already waiting), else "apply".
function rowAction(st, name, armed) {
  if (!st || name === st.active) return "none"
  if (armBeforeApply(st, name) && armed !== name) return "arm"
  return "apply"
}

// The SMU power and current limits a profile may set (its tune.smu): the
// ones that live in the PM table and, without one, cannot be read back,
// so once applied they stay until reboot. Curve Optimizer is not one of
// them (the daemon puts it back to 0 on Revert).
var SMU_LIMIT_KEYS = ["fast_w", "slow_w", "stapm_w", "tctl_c", "tdc_a", "edc_a", "soc_tdc_a", "soc_edc_a"]

// Whether applying profile `p` sets any SMU limit (reads its tune.smu).
function raisesSmuLimits(p) {
  var smu = p && p.tune && p.tune.smu ? p.tune.smu : null
  if (!smu) return false
  for (var i = 0; i < SMU_LIMIT_KEYS.length; i++) if (num(smu[SMU_LIMIT_KEYS[i]]) !== null) return true
  return false
}

// Whether the SMU's stock limits are unknown to the daemon: the PM table
// is unreadable (caps.pm_table false) or no stock set was ever read
// (smu.stock null). Then Keep/Revert cannot undo a limit, only a reboot.
function stockUnreadable(st) {
  if (!st || !st.caps || !st.caps.smu) return false
  if (st.caps.pm_table === false) return true
  return !(st.smu && st.smu.stock)
}

// Whether applying `name` from the Overview needs a second click: the
// profile sets SMU limits that would stay until reboot (the stock values
// cannot be read back), and it is not the active one already (applying
// the active profile again changes nothing).
function armBeforeApply(st, name) {
  if (!stockUnreadable(st)) return false
  var p = profileEntry(st, name)
  if (!p || p.name === st.active) return false
  return raisesSmuLimits(p)
}

var EPP_SHORT = { power: "power", balance_power: "bal-pwr", balance_performance: "bal-perf", performance: "perf" }

// One line saying what a profile sets, from its tune: "PPT 120/110 W ·
// Tctl 95 °C · CO all −10 · GPU 190 W". A profile that sets nothing is stock.
function profileSummary(p) {
  var t = p && p.tune ? p.tune : null
  if (!t) return ""
  var parts = profileSummaryParts(p)
  if (parts.length === 0) return p.builtin ? "Everything at stock" : "Sets nothing yet: stock"
  return parts.join(" · ")
}

// profileSummary's items, [] when the profile sets nothing (or has no tune).
function profileSummaryParts(p) {
  var t = p && p.tune ? p.tune : null
  if (!t) return []
  var parts = []
  var smu = t.smu || {}, cpu = t.cpu || {}, gpu = t.gpu || {}, fans = t.fans || {}, plat = t.platform || {}
  var fast = num(smu.fast_w), slow = num(smu.slow_w)
  if (fast !== null && slow !== null) parts.push("PPT " + fast + "/" + slow + " W")
  else if (fast !== null) parts.push("PPT fast " + fast + " W")
  else if (slow !== null) parts.push("PPT slow " + slow + " W")
  if (num(smu.stapm_w) !== null) parts.push("STAPM " + num(smu.stapm_w) + " W")
  if (num(smu.tctl_c) !== null) parts.push("Tctl " + num(smu.tctl_c) + " °C")
  if (num(smu.tdc_a) !== null) parts.push("TDC " + num(smu.tdc_a) + " A")
  if (num(smu.edc_a) !== null) parts.push("EDC " + num(smu.edc_a) + " A")
  var coCores = smu.co_cores ? Object.keys(smu.co_cores).length : 0
  if (num(smu.co_all) !== null) parts.push("CO all " + fmtCo(smu.co_all) + (coCores ? " (" + coCores + " per core)" : ""))
  else if (coCores) parts.push("CO on " + coCores + (coCores === 1 ? " core" : " cores"))
  if (cpu.boost === false) parts.push("no boost")
  if (cpu.smt === false) parts.push("SMT off")
  if (cpu.epp) parts.push("EPP " + (EPP_SHORT[cpu.epp] || plain(cpu.epp)))
  else if (cpu.governor) parts.push("governor " + plain(cpu.governor))
  if (cpu.pstate_mode) parts.push("pstate " + plain(cpu.pstate_mode))
  if (num(cpu.max_mhz) !== null) parts.push("CPU ≤ " + num(cpu.max_mhz) + " MHz")
  if (num(cpu.min_mhz) !== null) parts.push("CPU ≥ " + num(cpu.min_mhz) + " MHz")
  if (cpu.idle_max) parts.push("≤" + plain(cpu.idle_max))
  if (num(gpu.power_w) !== null) parts.push("GPU " + num(gpu.power_w) + " W")
  if (num(gpu.max_mhz) !== null) parts.push("GPU ≤ " + num(gpu.max_mhz) + " MHz")
  if (num(gpu.min_mhz) !== null) parts.push("GPU ≥ " + num(gpu.min_mhz) + " MHz")
  if (gpu.power_profile === "power_saving") parts.push("GPU power saving")
  if (fans.profile) parts.push(runsOwnFanCurves(t) ? "own fan curve" : "fans " + fanProfileName(fans.profile))
  if (plat.aspm) parts.push("ASPM " + plain(plat.aspm))
  return parts
}

// Readable names for the SMU fields the daemon could not put back (its
// `needs_reboot` list: PM-table stems and co_all / co[N]).
var REBOOT_LABELS = {
  stapm: "STAPM", fast: "PPT fast", slow: "PPT slow", tctl: "Temp limit",
  tdc: "TDC", edc: "EDC", soc_tdc: "SoC TDC", soc_edc: "SoC EDC", co_all: "Curve Optimizer"
}

function rebootLabel(field) {
  var f = String(field)
  if (REBOOT_LABELS[f]) return REBOOT_LABELS[f]
  var m = f.match(/^co\[(\d+)\]$/)
  if (m) return "CO core " + m[1]
  return plain(f)
}

// "PPT fast, Temp limit": the limits still in force from an earlier
// profile because the stock values could not be read back, or "" when
// nothing is held. The panel says "Stock" otherwise, so this must show.
// What an edit on a tuning page does to the active profile: a built-in is
// forked into "custom" by the first edit, so pages say so up front.
// Returns "" when edits land in the active profile itself.
function editNote(st) {
  var p = st ? profileEntry(st, activeProfile(st)) : null
  return p && p.builtin ? "edits save to custom" : ""
}

function heldUntilReboot(st) {
  var list = st && st.smu && st.smu.needs_reboot ? st.smu.needs_reboot : []
  return list.map(rebootLabel).join(", ")
}

// The safety state in one line (`t`/`tn` are strings.t / strings.tn):
// {summary, alert}; Home's Health well takes the alert (homeHealth).
//   summary  the watchdog in the Safety page's words, then the automation
//            (homeAutomation): "Watchdog on · Automation off", "Watchdog
//            off · Automation on · 2 rules", "Watchdog on · Automation on ·
//            1 rule → Max"; the watchdog part only from a daemon that
//            reports one
//   alert    urgent, before the summary: the kernel's error counts above
//            0 ("1 MCE · 2 GPU resets"), else a trip in the last day
//            ("Tripped 2 h ago"); "" otherwise (an older trip is in the
//            line's tooltip)
var TRIP_RECENT_SECONDS = 86400
function homeSafety(st, t, tn) {
  if (!st) return { summary: "", alert: "" }
  var wd = st.watchdog && typeof st.watchdog === "object" ? st.watchdog : null
  var parts = []
  if (wd) parts.push(String(t(wd.enabled ? "safety.watchdog.on" : "safety.watchdog.off")))
  parts.push(homeAutomation(st, t, tn))
  var alert = ""
  var h = st.health ? st.health : null
  var mce = h ? num(h.mce) || 0 : 0, gpu = h ? num(h.gpu_hangs) || 0 : 0
  if (mce > 0 || gpu > 0) {
    alert = [mce > 0 ? String(t("auto.health.mce")).replace("%1", mce) : "",
      gpu > 0 ? String(tn("auto.health.gpu", gpu)).replace("%1", gpu) : ""].filter(function(x) { return x !== "" }).join(" · ")
  } else if (wd && wd.last_trip && typeof wd.last_trip === "object") {
    var tt = num(wd.last_trip.time), now = num(st.time)
    if (tt !== null && now !== null && now - tt < TRIP_RECENT_SECONDS) alert = "Tripped " + ago(tt, now)
  }
  return { summary: parts.join(" · "), alert: alert }
}

// A daemon message ('Applied "performance"', 'Kept "max"', 'Auto: back to
// "balanced"') with each quoted profile id as its display label, unquoted:
// "Applied Perf". Quoted text that names no profile in the status stays.
function daemonMessage(st, m) {
  var text = plain(m)
  if (text === "") return ""
  var known = {}
  if (st && Array.isArray(st.profiles)) st.profiles.forEach(function(p) { if (p && p.name) known[plain(p.name)] = true })
  for (var k in PROFILE_LABELS) known[k] = true
  return text.replace(/"([^"]*)"/g, function(all, id) { return known[id] ? plain(profileLabel(id)) : all })
}

function series(st, name) {
  var h = st && st.history && st.history.series ? st.history.series[name] : null
  if (!h) return []
  return h.map(function(v) { var n = num(v); return n === null ? NaN : n })
}

// How far back the sparklines reach: the pushed status carries one sample
// per second (server.rs PUSH_HISTORY at the daemon's 1 Hz tick), so the
// window is the sample count: "2 min" once the daemon has run that long,
// "45 s" before, "" without history.
function historySpan(st) {
  var h = st && st.history ? st.history : null
  var n = h && h.t ? h.t.length : 0
  if (n === 0 && h && h.series) for (var k in h.series) if (h.series[k] && h.series[k].length > n) n = h.series[k].length
  if (n === 0) return ""
  if (n < 60) return n + " s"
  var m = n / 60
  return (m % 1 === 0 ? m : m.toFixed(1)) + " min"
}

// The CPU chart's clock band runs 0 to the boost ceiling
// (cpuinfo_max_freq), or 5000 MHz when the knobs have not been read.
var CPU_MHZ_FALLBACK = 5000

// The last finite sample of a history series, null without one.
function lastSample(st, name) {
  var vals = series(st, name)
  for (var i = vals.length - 1; i >= 0; i--) if (isFinite(vals[i])) return vals[i]
  return null
}

// ---- Home: the live readouts ----------------------------------------------
//
// Four compact readouts under the profile grid, each a door to its page:
// {figure, unit, detail}. The figure is drawn large (mono), the unit and
// detail small on its baseline: `detail` is Segments parts ([text, kind]:
// figures "n" in mono, words "w" in the dim sans), each group led by two
// spaces so the groups read apart from the unit and each other ("°C  19 W  5273 MHz").
// A group is a word, or [figure, unit]; the unit may be [limit, unit]
// for a figure against its limit ("17 / 88 W").
function readout(figure, unit, groups) {
  var f = num(figure)
  var detail = []
  for (var i = 0; i < groups.length; i++) {
    var g = groups[i]
    var lead = "  "
    if (typeof g === "string") { if (g !== "") detail.push([lead + g, "w"]); continue }
    var n = num(g[0])
    if (n === null) continue
    detail.push([lead + fmt(n, 0), "n"])
    if (Array.isArray(g[1])) detail.push(["/", "w"], [fmt(g[1][0], 0), "n"], [g[1][1], "w"])
    else detail.push([g[1], "w"])
  }
  return { figure: f === null ? "—" : fmt(f, 0), unit: f === null ? "" : unit, detail: detail }
}

// Each core type's clock on a hybrid part (cpu.reading.tier_mhz, a newer
// daemon: each tier's average effective clock over the last ~5 s sample,
// the busy-weighted mean of its threads' APERF/MPERF clocks; the one
// source for Home's CPU readout and the CPU page header), Zen 4 first, in MHz (the
// panel's one clock unit) with the unit once: [["Zen 4","w"],["5087","n"],
// ["·","w"],["Zen 4c","w"],["3712","n"],["MHz","w"]] (Segments parts:
// words sans, figures mono). A
// tier without a reading is left out; [] on a uniform part, an older
// daemon or without a reading.
function cpuTierClocks(st) {
  var r = reading(st, "cpu")
  var m = r && r.tier_mhz && typeof r.tier_mhz === "object" ? r.tier_mhz : null
  if (!m) return []
  var out = []
  var tiers = ["fast", "dense"]
  for (var i = 0; i < tiers.length; i++) {
    var v = num(m[tiers[i]])
    if (v === null || v <= 0) continue
    if (out.length) out.push(["·", "w"])
    out.push([tierLabel(tiers[i], true), "w"], [fmt(v, 0), "n"])
  }
  if (out.length) out.push(["MHz", "w"])
  return out
}

// CPU: the package temperature, then its draw, bare ("17 W", as the GPU
// card's: the limit is the CPU page's). Then the clock. On a hybrid
// part each core type's clock is a line of its own under the figure
// (`sub`, cpuTierClocks: "52 °C  17 W" over "Zen 4 5087 · Zen 4c
// 3712 MHz"; on one line it would not fit the readout); else the busiest
// core's (the newest cpu_mhz_max sample, else the reading's mhz_max: the
// CPU page's "busiest core"), "52 °C  17 W  5273 MHz", `sub` [].
function homeCpu(st) {
  var r = reading(st, "cpu")
  var draw = [r ? r.package_w : null, "W"]
  var tiers = cpuTierClocks(st)
  if (tiers.length) {
    var out = readout(r ? r.temp : null, "°C", [draw])
    out.sub = tiers
    return out
  }
  var busiest = lastSample(st, "cpu_mhz_max")
  if (busiest === null && r) busiest = num(r.mhz_max)
  return readout(r ? r.temp : null, "°C", [draw, [busiest, "MHz"]])
}

// GPU: temperature and board power, bare as the CPU's draw ("51 °C
// 43 W": the power limit is the GPU page's), and under them (`sub`, as the CPU's clocks) the clock and the memory's
// temperature: "700 MHz · mem 52 °C" ("VRAM" means VRAM usage only, the
// Memory readout's bar). xe reports act_mhz 0 while the GT sleeps in rc6,
// which reads `idleText` ("idle") instead of a clock; a reading without
// vram_temp leaves the mem part out. `label` names the card ("GPU · Arc
// A580").
function homeGpu(st, idleText) {
  var g = st ? st.gpu : null
  var r = g ? g.reading : null
  var mhz = r ? num(r.act_mhz) : null
  var vram = r ? num(r.vram_temp) : null
  var out = readout(r ? r.temp : null, "°C", [[r ? r.power_w : null, "W"]])
  var sub = []
  if (mhz === 0) sub.push([idleText || "idle", "w"])
  else if (mhz !== null) sub.push([fmt(mhz, 0), "n"], ["MHz", "w"])
  if (vram !== null) {
    if (sub.length) sub.push(["·", "w"])
    sub.push(["mem", "w"], [fmt(vram, 0), "n"], ["°C", "w"])
  }
  out.sub = sub
  out.label = "GPU" + (g && g.name ? " · " + plain(g.name) : "")
  return out
}

// Memory: the RAM's bar, [{label, frac (0..1, null when the total is
// unknown), parts ("9.4 / 15.2 GiB")}] ([] without a reading). The VRAM's
// use is the GPU page's; the memory test's state (a BIOS setting, not a
// profile's) is the Health well's (homeHealth).
function homeMemory(st) {
  var m = reading(st, "mem")
  var u = m ? num(m.used_mib) : null, t = m ? num(m.total_mib) : null
  if (u === null) return []
  var parts = [[gib(u), "n"]]
  if (t !== null && t > 0) parts.push(["/", "w"], [gib(t), "n"])
  parts.push(["GiB", "w"])
  return [{ label: "RAM", frac: t !== null && t > 0 ? Math.max(0, Math.min(1, u / t)) : null, parts: parts }]
}

// Home's four readout columns under the profile list, each a door to its
// page: [{key, label, door, figure, detail, trace, bar, tip}]
//   figure  the big line, Segments parts (figures "n" large and mono,
//           units and "·" "w" small; a word in a figure's place, a resting
//           fan's "off", "f" large): "33 °C · 17 W", "795 rpm", "7.4 / 15.2"
//   detail  the small dim line under it: "3361 · 2605 MHz" (each core
//           type's clock, cpuTierClocks without the tier names; else the
//           busiest core's), "mem 44 °C" (else the GPU's clock), "Cool
//           curve", "6400 MT/s"
//   trace   the mini trace over the pushed history, neutral: {values (a
//           history series), max (the scale's top), limit (a dashed line,
//           null for none)}: the CPU's temperature against the Tctl limit
//           in force (cpuChartRefs, the CPU chart's scale), the GPU's
//           against the watchdog's trip (lib/gpu.js tripC, its chart's
//           scale), the CPU fan's speed (to its peak); null for Memory
//   bar     Memory's used share (0..1) for a neutral bar, else null
//   tip     what the column leaves out: the clocks by core type, the GPU's
//           name and clock, the other fans, the RAM in GiB, the session
//           peaks (tilePeaks)
// `t` the panel's strings (home.cpu / home.gpu / home.fans / home.memory),
// `fanCurve` the Fans page's name for the preset in force (homeFans).
var HOME_TEMP_TOP_C = 100
function homeReadouts(st, t, fanCurve) {
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k) { return String(tt(k)) }
  var join = function(lines) { return lines.filter(function(s) { return s !== "" }).join("\n") }
  var bare = function(parts) {
    return parts.map(function(p) { return [String(p[0]).trim(), p[1]] })
  }
  // A readout's figure and unit, then its detail groups, as one line
  // with "·" between the groups.
  var figureOf = function(r) {
    if (r.figure === "—") return [["—", "n"]]
    if (/[A-Za-z]/.test(r.figure)) return [[r.figure, "f"]]
    var out = [[r.figure, "n"]]
    if (r.unit !== "") out.push([r.unit, "w"])
    var d = bare(r.detail)
    for (var i = 0; i < d.length; i++) {
      if (d[i][1] === "n") out.push(["·", "w"])
      out.push(d[i])
    }
    return out
  }
  var peakOf = function(vals, floor) {
    var m = 0
    for (var i = 0; i < vals.length; i++) if (isFinite(vals[i]) && vals[i] > m) m = vals[i]
    return Math.max(floor, Math.ceil(m * 1.25 / 100) * 100)
  }
  var cols = []
  // CPU: the temperature and the draw; the clocks under them.
  var cpu = homeCpu(st)
  var cpuFig = figureOf({ figure: cpu.figure, unit: cpu.unit, detail: cpu.detail.slice(0, 2) })
  var cpuSub = []
  var tierTip = ""
  if (cpu.sub && cpu.sub.length) {
    cpuSub = cpu.sub.filter(function(p) { return p[1] === "n" || p[0] === "·" || p[0] === "MHz" })
    tierTip = cpu.sub.map(function(p) { return p[0] }).join(" ")
  } else if (cpu.detail.length > 2) cpuSub = bare(cpu.detail.slice(2))
  var refs = st ? cpuChartRefs(st, null) : { tctl: null }
  cols.push({ key: "cpu", label: w("home.cpu"), door: "cpu", figure: cpuFig, detail: cpuSub,
    trace: { values: series(st, "cpu_temp"), max: refs.tctl !== null ? Math.round(refs.tctl * CPU_CHART_RATIO) : HOME_TEMP_TOP_C, limit: refs.tctl },
    bar: null, tip: join([tierTip, tilePeaks(st, "cpu").tip]) })
  // GPU: the temperature and the board power; the memory's temperature
  // under them (else the clock).
  var gpu = homeGpu(st, "idle")
  var mi = -1
  for (var i = 0; i < gpu.sub.length; i++) if (gpu.sub[i][0] === "mem") mi = i
  var gpuSub = mi >= 0 ? gpu.sub.slice(mi) : gpu.sub
  var clock = mi > 0 ? gpu.sub.slice(0, mi - 1).map(function(p) { return p[0] }).join(" ") : ""
  var g = st && st.gpu ? st.gpu : null
  var trip = st && st.watchdog && typeof st.watchdog === "object" ? num(st.watchdog.gpu_max_c) : null
  if (trip !== null && trip <= 0) trip = null
  cols.push({ key: "gpu", label: w("home.gpu"), door: "gpu", figure: figureOf(gpu), detail: gpuSub,
    trace: { values: series(st, "gpu_temp"), max: trip !== null ? Math.round(trip * CPU_CHART_RATIO) : HOME_TEMP_TOP_C, limit: trip },
    bar: null, tip: join([[g && g.name ? plain(g.name) : "", clock].filter(function(s) { return s !== "" }).join(" · "), tilePeaks(st, "gpu").tip]) })
  // CPU fan: its speed and the curve running.
  var fans = homeFans(st, fanCurve)
  var fanVals = series(st, "fan_cpu")
  cols.push({ key: "fans", label: w("home.fans"), door: "fans", figure: figureOf({ figure: fans.figure, unit: fans.unit, detail: [] }),
    detail: bare(fans.detail), trace: { values: fanVals, max: peakOf(fanVals, 2000), limit: null },
    bar: null, tip: join([fans.tip, tilePeaks(st, "fans").tip]) })
  // Memory: used of total (GiB), the speed under it, the used share a bar.
  var mem = homeMemory(st)
  var ram = mem.length ? mem[0] : null
  var mts = st && st.mem && typeof st.mem === "object" ? num(st.mem.mts) : null
  cols.push({ key: "memory", label: w("home.memory"), door: "memory",
    figure: ram ? ram.parts.filter(function(p) { return p[0] !== "GiB" }) : [["—", "n"]],
    detail: mts !== null ? [[String(mts), "n"], ["MT/s", "w"]] : ram ? [["GiB", "w"]] : [],
    trace: null, bar: ram ? ram.frac : null,
    tip: ram ? ram.parts.map(function(p) { return p[0] }).join(" ").replace(" / ", " of ") + " " + w("home.memory.used") : "" })
  return cols
}

// ---- CPU chart (pages/Cpu.qml "Live", the Test page's trace) ----------------
// The same three-band anatomy as the GPU chart (lib/gpu.js chartSeries):
// clock, temperature, power, each on a pinned scale with its ceiling as a
// dashed, labelled line.

// The lines the CPU bands are measured against:
//   ceiling   the driver's top clock (cpuinfo_max_freq, "max 5273 MHz")
//   tctl      the Tctl limit in force: the profile's or the PM table's,
//             else the stock or AMD's spec value, else the part's Tjmax
//   ppt       the PPT (fast) limit in force, else stock/spec; `pptSpec`
//             when it is AMD's spec figure, not one the SMU reported
function cpuChartRefs(st, tune) {
  var k = st && st.cpu && st.cpu.knobs ? st.cpu.knobs : null
  // The ceiling now: the max clock in force (scaling_max), else the
  // driver's maximum.
  var ceiling = k ? (num(k.max_mhz) || num(k.hw_max_mhz)) : null
  var spec = cpuSpec(st)
  var t = limitView(st, "tctl", "smu.tctl_c", tune, null)
  var tctl = t.value !== null ? t.value : t.stock !== null ? t.stock : spec && num(spec.tjmax) !== null ? num(spec.tjmax) : null
  var f = limitView(st, "fast", "smu.fast_w", tune, null)
  var ppt = f.value !== null ? f.value : f.stock
  return { ceiling: ceiling, tctl: tctl, ppt: ppt, pptSpec: f.value === null && f.stockSpec }
}

// Every band's scale top over its limit: lib/chart.js LIMIT_RATIO (no
// imports here; tests/chart.test.js keeps the two equal).
var CPU_CHART_RATIO = 1.2
var CPU_TEMP_MAX_C = 100

// The CPU chart's bands from status.history (cpu_mhz, cpu_temp, cpu_w):
// [{key, values, color, label, value, min, max, fill, limit, limitAt, hot,
// unit, digits}] for components/Chart.qml, each limit line inside its band
// (the scale tops are 1.2 × the line, so its tag clears the header row).
// `colors` {clock, tempHot; temp and power default to `clock`, one data
// colour for the three readings}; `labels` {clock, temp, power, max:
// "max", tctl: "Tctl limit", ppt: "PPT", spec: "%1 spec", cores:
// "cores"}. The temperature turns `tempHot` within 5 °C of the Tctl
// limit (the page header's rule).
// Without a PPT figure the power band scales to its data and says its top
// in the tag. The Power band's value is the package draw with the core
// share after it ("21 W · cores 1.3 W", live only: cpuCoreWatts).
function cpuChartSeries(st, tune, colors, labels) {
  var c = colors || {}
  var l = labels || {}
  var refs = cpuChartRefs(st, tune)
  var mhz = series(st, "cpu_mhz"), temp = series(st, "cpu_temp"), w = series(st, "cpu_w")
  var lastOf = function(vals) {
    for (var i = vals.length - 1; i >= 0; i--) if (isFinite(vals[i])) return vals[i]
    return null
  }
  var clockTop = refs.ceiling !== null ? refs.ceiling : CPU_MHZ_FALLBACK
  var lastT = lastOf(temp)
  var hot = lastT !== null && refs.tctl !== null && lastT >= refs.tctl - 5
  var powerTop
  if (refs.ppt !== null && refs.ppt > 0) powerTop = Math.round(refs.ppt * CPU_CHART_RATIO)
  else {
    var peak = 0
    for (var j = 0; j < w.length; j++) if (isFinite(w[j]) && w[j] > peak) peak = w[j]
    powerTop = Math.max(50, Math.ceil(peak * 1.25 / 10) * 10)
  }
  var pptText = refs.ppt === null ? "" : refs.pptSpec
    ? String(l.spec || "%1 spec").replace("%1", fmt(refs.ppt, 0, " W"))
    : (l.ppt || "PPT") + " " + fmt(refs.ppt, 0, " W")
  // The fastest core's clock (cpu_mhz_max) as the band's extra line under
  // the all-core average: "2954 MHz · peak 5147 MHz".
  var peakMhz = series(st, "cpu_mhz_max")
  var hasPeak = peakMhz.some(function(v) { return isFinite(v) })
  var lastPeak = lastOf(peakMhz)
  var peakWord = l.peakCore || "peak"
  var coreW = cpuCoreWatts(st)
  var lastW = lastOf(w)
  var powerValue = fmt(lastW, 0, " W") + (coreW !== "" && lastW !== null ? " · " + (l.cores || "cores") + " " + coreW : "")
  return [
    { key: "clock", values: mhz, color: c.clock || "#b57bff", label: l.clock || "Clock",
      value: lastPeak !== null && lastOf(mhz) !== null ? fmt(lastOf(mhz), 0, " MHz") + " · " + peakWord + " " + fmt(lastPeak, 0, " MHz") : fmt(lastOf(mhz), 0, " MHz"),
      min: 0, max: Math.round(clockTop * CPU_CHART_RATIO), fill: true,
      extra: hasPeak ? { values: peakMhz, color: c.clock || "#b57bff", label: peakWord } : null,
      limit: (l.max || "max") + " " + fmt(clockTop, 0, " MHz"), limitAt: clockTop, unit: " MHz", digits: 0 },
    { key: "temp", values: temp, color: hot ? (c.tempHot || "#ff6b8b") : (c.temp || c.clock || "#b57bff"), label: l.temp || "Temp",
      value: fmt(lastT, 0, " °C"), min: 0, max: refs.tctl !== null ? Math.round(refs.tctl * CPU_CHART_RATIO) : CPU_TEMP_MAX_C, fill: true,
      limit: refs.tctl !== null ? (l.tctl || "Tctl limit") + " " + fmt(refs.tctl, 0, " °C") : "",
      limitAt: refs.tctl, hot: hot, unit: " °C", digits: 0 },
    { key: "power", values: w, color: c.power || c.clock || "#b57bff",
      label: pptText !== "" ? (l.power || "Power") : (l.power || "Power") + " · " + fmt(powerTop, 0, " W"),
      value: powerValue, min: 0, max: powerTop, fill: true,
      limit: pptText, limitAt: refs.ppt, unit: " W", digits: 0 }
  ]
}

// A fan's short name, the same on every page: the daemon's label without
// the word "fan" ("CPU fan" → "CPU", "System fan 1" → "Case 1": omarchy-fand
// drives the board's "System fan" headers with its case curves, and the
// Fans page's curve tabs say "Case").
function fanName(f) {
  var s = plain(f && (f.label || f.id) || "")
  s = s.replace(/^System fan\s*/i, "Case ").replace(/\s*\bfan\b/i, "").trim()
  return s !== "" ? s : (f && f.role === "gpu" ? "GPU" : f && f.role === "cpu" ? "CPU" : "Fan")
}

// The other fans on one line, "Sys1 903 · Sys2 289 · GPU fan off": no
// unit (the headline above carries "rpm"), so three fans fit a tile
// without eliding the last state; a resting fan says "fan off" in full,
// so "GPU off" never reads as the GPU itself.
function fanList(fans) {
  return fans.map(function(f) {
    var rpm = num(f.rpm)
    return rpm === 0 ? fanName(f) + " fan off" : fanName(f) + " " + fmt(rpm, 0)
  }).join(" · ")
}

// Fans: the CPU fan's speed ("off" at rest) and the curve actually running
// (fanCurveState: "Cool curve", "Custom curve" for the Custom profile's own
// curve, "BIOS control"); `tip` lists the other fans ("Case 1 1112 · GPU
// 1875"). `curveLabel` is a preset's display name as the Fans page prints
// it (lib/fans.js profileOptions), else the token's (fanProfileName).
function homeFans(st, curveLabel) {
  var f = st ? st.fans : null
  var list = f && f.available && f.fans ? f.fans : []
  var cpu = null, rest = []
  for (var i = 0; i < list.length; i++) {
    var x = list[i]
    if (num(x.rpm) === null) continue
    if (x.role === "cpu" && cpu === null) cpu = x
    else rest.push(x)
  }
  var curve = ""
  if (f && f.available && f.profile) {
    var active = profileEntry(st, st.active)
    var cs = fanCurveState(f.profile, f.mode, active ? active.tune : null, st.active)
    curve = cs.kind === "bios" ? cs.name
      : (cs.kind === "preset" ? fanProfileName(f.profile, curveLabel) : cs.name) + " curve"
  }
  var out = readout(cpu ? cpu.rpm : null, "rpm", [curve])
  if (cpu && num(cpu.rpm) === 0) { out.figure = "off"; out.unit = "" }
  out.tip = fanList(rest)
  return out
}

// lib/fans.js PROFILE_NAMES: the daemon's ids, shown under these names.
// omarchy-fand's "custom" slot reads "Edited" only when it runs outside any
// profile; a profile's own curve is named after the profile (fanCurveState).
var FAN_PROFILE_SHORT = { silent: "Quiet", balanced: "Normal", performance: "Cool", full: "Full", custom: "Edited" }

// Whether a tune holds its own fan curves (tune.fans.curves, the curve
// hand-edited on the Fans page and saved in the profile).
function hasOwnFanCurves(tune) {
  var c = tune && tune.fans ? tune.fans.curves : null
  return !!c && typeof c === "object" && Object.keys(c).length > 0
}

// Whether a tune runs its own curves when applied: fans.profile "custom"
// with curves (the daemon's FanTune::runs_own_curves).
function runsOwnFanCurves(tune) {
  return hasOwnFanCurves(tune) && String(tune.fans.profile) === "custom"
}

// The fan curve actually running, one answer for Home and the Fans page:
// omarchy-fand's profile and mode, read against the active profile's tune
// (`activeName` its name).
//   kind   "bios"    the board runs the fans: name "BIOS control"
//          "own"     omarchy-fand's custom slot holding the active
//                    profile's own curves: named after the profile
//                    ("Custom", "co-test")
//          "edited"  the custom slot with no profile behind it (edited
//                    outside the panel, or before fans joined profiles):
//                    "Edited"
//          "preset"  a preset by its name ("Cool")
//          ""        nothing known
//   setBy  the active profile's label when it chose what runs ("Perf" for
//          Cool under Perf, "Custom" for its own curve); "" otherwise
function fanCurveState(fandProfile, mode, tune, activeName) {
  var id = fandProfile === null || fandProfile === undefined ? "" : String(fandProfile)
  if (mode === "auto") return { kind: "bios", id: id, name: "BIOS control", setBy: "" }
  if (id === "") return { kind: "", id: "", name: "", setBy: "" }
  var label = activeName ? homeLabel(activeName) : ""
  if (id === "custom") {
    if (runsOwnFanCurves(tune) && label !== "") return { kind: "own", id: id, name: label, setBy: label }
    return { kind: "edited", id: id, name: FAN_PROFILE_SHORT.custom, setBy: "" }
  }
  var chose = tune && tune.fans && String(tune.fans.profile) === id && label !== ""
  return { kind: "preset", id: id, name: fanProfileName(id), setBy: chose ? label : "" }
}

// A tune's fan part in a few words, for its row on Home: the curve it
// picks, "<Name> curve" as everywhere ("Cool curve"); its own hand-edited
// curve is named after the profile (`label`: "Custom curve", "co-test
// curve"; "Own curve" without one), as fanCurveState names it; "" when it
// leaves the fans alone.
function fanEffect(fans, label) {
  if (!fans || !fans.profile) return ""
  if (runsOwnFanCurves({ fans: fans })) return (label ? String(label) : "Own") + " curve"
  return fanProfileName(fans.profile) + " curve"
}

function fanProfileName(token, label) {
  var l = plain(label || "")
  if (l !== "") return l
  var t = plain(token)
  return FAN_PROFILE_SHORT[t] || t.charAt(0).toUpperCase() + t.substring(1)
}

// ---- Overview: health and session peaks -----------------------------------

// How long before `now` (the status's own clock) unix time `t` was:
// "just now", "45 s ago", "4 min ago", "2 h ago", "3 d ago"; "" unknown.
function ago(t, now) {
  var a = num(t), b = num(now)
  if (a === null || b === null) return ""
  var s = Math.max(0, b - a)
  if (s < 10) return "just now"
  if (s < 60) return Math.floor(s) + " s ago"
  if (s < 3600) return Math.floor(s / 60) + " min ago"
  if (s < 86400) return Math.floor(s / 3600) + " h ago"
  return Math.floor(s / 86400) + " d ago"
}

// The automation line's health segment, from the kernel log the daemon
// follows: "1 MCE · 0 GPU resets", only once either count is above 0 (then
// urgent). All clear ("0 MCE · 0 GPU resets", healthCounts) is left to the
// tooltip, so the line keeps its room. "" when the daemon reports no health.
function healthParts(st) {
  var text = healthCounts(st)
  var h = st && st.health ? st.health : null
  var bad = text !== "" && ((num(h.mce) || 0) > 0 || (num(h.gpu_hangs) || 0) > 0)
  return bad ? { text: text, urgent: true } : { text: "", urgent: false }
}

// "0 MCE · 1 GPU reset", or "" when the daemon reports no health.
function healthCounts(st) {
  var h = st && st.health ? st.health : null
  var mce = h ? num(h.mce) : null, gpu = h ? num(h.gpu_hangs) : null
  if (mce === null && gpu === null) return ""
  mce = mce || 0
  gpu = gpu || 0
  return mce + " MCE · " + gpu + (gpu === 1 ? " GPU reset" : " GPU resets")
}

var HEALTH_TIP_LINES = 5
var HEALTH_TIP_CHARS = 90

// What part of the machine an event's `class` (a newer daemon) names;
// "unknown" and anything else name nothing.
var HEALTH_CLASSES = { memory: "memory controller", core: "core", fabric: "fabric" }

// The line's tooltip: the latest kernel reports, newest first, with when
// they were read ("GPU · 4 min ago: xe 0000:03:00.0: …") and, when the
// daemon classed it, the part it came from ("MCE · memory controller ·
// 5 min ago: …"); the daemon's older `recent` strings (no time) when it
// has no `recent_events`.
function healthTip(st) {
  var h = st && st.health ? st.health : null
  if (!h) return ""
  var lines = []
  var clip = function(s) {
    var t = plain(s)
    return t.length > HEALTH_TIP_CHARS ? t.substring(0, HEALTH_TIP_CHARS - 1) + "…" : t
  }
  var ev = Array.isArray(h.recent_events) ? h.recent_events : null
  if (ev) {
    for (var i = ev.length - 1; i >= 0 && lines.length < HEALTH_TIP_LINES; i--) {
      var e = ev[i] || {}
      var when = ago(e.time, st.time)
      var cls = HEALTH_CLASSES[String(e.class || "")] || ""
      lines.push((e.kind === "mce" ? "MCE" : "GPU") + (cls !== "" ? " · " + cls : "") + (when !== "" ? " · " + when : "") + ": " + clip(e.text))
    }
  } else if (Array.isArray(h.recent)) {
    for (var j = h.recent.length - 1; j >= 0 && lines.length < HEALTH_TIP_LINES; j--) lines.push(clip(h.recent[j]))
  }
  if (lines.length === 0) return healthCounts(st) + " since the daemon started"
  return "Kernel log, newest first:\n" + lines.join("\n")
}

// Session peaks (status.peaks, since the daemon started) per tile: the
// tile's tooltip lists them with when each was reached. Nothing on the
// tile itself: a session peak under a "last 2 min" heading reads as a
// window figure. "" without peaks.
var PEAK_ROWS = {
  cpu: [["cpu_temp", "Temp", " °C"], ["cpu_mhz_max", "Clock", " MHz"], ["cpu_w", "Power", " W"]],
  gpu: [["gpu_mhz", "Clock", " MHz"], ["gpu_temp", "Temp", " °C"], ["gpu_w", "Power", " W"]],
  fans: [["fan_cpu_rpm", "CPU fan", " rpm"]]
}

function tilePeaks(st, which) {
  var p = st && st.peaks && typeof st.peaks === "object" ? st.peaks : null
  var rows = PEAK_ROWS[which]
  if (!p || !rows) return { tip: "" }
  var lines = []
  for (var i = 0; i < rows.length; i++) {
    var e = p[rows[i][0]]
    var v = e && typeof e === "object" ? num(e.value) : num(e)
    if (v === null) continue
    var when = e && typeof e === "object" ? ago(e.time, st.time) : ""
    lines.push(rows[i][1] + " " + fmt(v, 0, rows[i][2]) + (when !== "" ? " · " + when : ""))
  }
  if (lines.length === 0) return { tip: "" }
  var since = ago(p.since, st.time)
  return { tip: "Peaks since the daemon started" + (since !== "" ? " " + since : "") + "\n" + lines.join("\n") }
}

function offlineHint(socketPath) {
  return "omarchy-ocd is not running (no daemon at " + socketPath + ").\n" +
    "Start it with:  " + OCD_START
}

// The commands the offline cards offer to copy.
var OCD_START = "sudo systemctl enable --now omarchy-ocd"
var FAND_START = "sudo systemctl enable --now omarchy-fand"

// ---- CPU page -------------------------------------------------------------

// Slider ranges, mirroring tune::Bounds in the daemon.
var LIMIT_BOUNDS = {
  stapm: [10, 200], fast: [10, 200], slow: [10, 200],
  tctl: [60, 100],
  tdc: [10, 250], edc: [10, 250], soc_tdc: [10, 250], soc_edc: [10, 250]
}

// One SMU limit as the PM table reports it: `value` is the limit in force,
// `use` the live draw against it, `stock` the limit read at first start.
// `key` is the PM-table stem: fast, slow, stapm, tctl, tdc, edc.
function limitRow(smu, key) {
  var b = LIMIT_BOUNDS[key] || [0, 100]
  var lim = smu && smu.limits ? smu.limits : null
  var stock = smu && smu.stock ? smu.stock : null
  return {
    value: lim ? num(lim[key + "_limit"]) : null,
    stock: stock ? num(stock[key + "_limit"]) : null,
    use: lim ? num(lim[key + "_value"]) : null,
    min: b[0],
    max: b[1]
  }
}

// The limit a slider shows: a staged value first (a staged clear shows the
// hardware value), then the profile's, then what the PM table reports.
function shownLimit(stagedChanges, key, tuneValue, liveValue) {
  if (stagedChanges && Object.prototype.hasOwnProperty.call(stagedChanges, key)) {
    var s = num(stagedChanges[key])
    return s !== null ? s : num(liveValue)
  }
  var t = num(tuneValue)
  return t !== null ? t : num(liveValue)
}

function stagedHas(stagedChanges, key) {
  return !!stagedChanges && Object.prototype.hasOwnProperty.call(stagedChanges, key)
}

// Curve Optimizer for all cores, with a staged change on top. Unset is 0.
function coAll(tune, stagedChanges) {
  if (stagedHas(stagedChanges, "smu.co_all")) return num(stagedChanges["smu.co_all"]) || 0
  var v = tune && tune.smu ? num(tune.smu.co_all) : null
  return v === null ? 0 : v
}

// One tile per physical core: its Curve Optimizer value (per-core override
// over the all-core value, staged changes over the profile), tier, current
// clock and a test verdict. The daemon keeps one all-core CPU result per
// profile, which says nothing about a single core, so a verdict comes only
// from `coreResults`: per-core runs as {core: {passed, errors}} (or a bare
// boolean). `mhz` is the core's clock (null when the status carries no
// per-thread clocks); `staged` marks a staged per-core change.
function coreTiles(st, tune, coreResults, stagedChanges) {
  var cores = st && st.cpu && st.cpu.cores ? st.cpu.cores : []
  var all = coAll(tune, stagedChanges)
  var perCore = tune && tune.smu && tune.smu.co_cores ? tune.smu.co_cores : {}
  var clocks = threadMhz(st)
  return cores.map(function(c) {
    var key = "smu.co_cores." + c.core
    var staged = stagedHas(stagedChanges, key)
    var own = staged ? num(stagedChanges[key]) : num(perCore[String(c.core)])
    var r = coreResults ? coreResults[String(c.core)] : undefined
    var passed = r === undefined || r === null ? null : typeof r === "object" ? r.passed : r
    return {
      core: c.core,
      tier: String(c.tier || ""),
      co: own !== null ? own : all,
      override: own !== null,
      staged: staged,
      mhz: coreMhz(c, clocks),
      test: passed === null || passed === undefined ? null : passed ? "pass" : "fail",
      errors: r && typeof r === "object" ? (num(r.errors) || 0) : 0
    }
  })
}

// {cpu: MHz} from the status' per-thread readings.
function threadMhz(st) {
  var out = {}
  var list = st && st.cpu && st.cpu.reading && st.cpu.reading.threads ? st.cpu.reading.threads : []
  for (var i = 0; i < list.length; i++) {
    var m = num(list[i].mhz)
    if (m !== null && m > 0) out[String(list[i].cpu)] = m
  }
  return out
}

// A core's clock: its first thread, or the fastest of `cpus` when the
// status lists the SMT siblings.
function coreMhz(core, clocks) {
  var ids = core && core.cpus && core.cpus.length ? core.cpus : [core ? core.cpu : null]
  var best = null
  for (var i = 0; i < ids.length; i++) {
    var m = clocks[String(ids[i])]
    if (m !== undefined && (best === null || m > best)) best = m
  }
  return best
}

// "4.98 GHz" from MHz, "" when unknown.
function fmtGhz(mhz) {
  var n = num(mhz)
  return n === null ? "" : (n / 1000).toFixed(2) + " GHz"
}

// "2394 MHz" (a core tile's clock: the CPU page reads MHz throughout), ""
// when unknown.
function fmtMhz(mhz) {
  var n = num(mhz)
  return n === null ? "" : Math.round(n) + " MHz"
}

// A core tile's clock bar along its bottom edge: the clock as a share of
// the driver ceiling (0..1), or null when either is unknown.
function coreClockShare(mhz, ceilingMhz) {
  var m = num(mhz), c = num(ceilingMhz)
  if (m === null || c === null || c <= 0) return null
  return Math.max(0, Math.min(1, m / c))
}

// The profile's last CPU test as one line under the core grid:
// {state: "pass"|"fail"|"", duration: "10 min", errors}. "" when untested.
function cpuTestSummary(cpuTest) {
  if (!cpuTest || typeof cpuTest !== "object") return { state: "", duration: "", errors: 0 }
  return { state: cpuTest.passed ? "pass" : "fail", duration: fmtDuration(cpuTest.seconds), errors: num(cpuTest.errors) || 0 }
}

// "42 s", "10 min", "1.5 h"; "" when unknown.
function fmtDuration(seconds) {
  var s = num(seconds)
  if (s === null || s < 0) return ""
  if (s < 60) return Math.round(s) + " s"
  if (s < 3600) return Math.round(s / 60) + " min"
  return (Math.round(s / 360) / 10) + " h"
}

// Zen 4 / Zen 4c tiers; a part without dense cores has no tier to show.
function tierLabel(tier, hasDense) {
  if (!hasDense) return ""
  if (tier === "fast") return "Zen 4"
  if (tier === "dense") return "Zen 4c"
  return String(tier || "")
}

// The core grid's tiers: [{tier, label, tiles}], Zen 4 first, then Zen
// 4c, each in core order, so the grid draws them apart with their names
// ("Zen 4", "Zen 4c"). One group with no label on a part without dense
// cores (or with only one tier among the tiles). `tiles` are coreTiles'.
function coreGroups(tiles, hasDense) {
  var list = tiles || []
  var fast = [], dense = [], other = []
  for (var i = 0; i < list.length; i++) {
    var t = list[i]
    if (!t) continue
    if (t.tier === "dense") dense.push(t)
    else if (t.tier === "fast") fast.push(t)
    else other.push(t)
  }
  if (!hasDense || dense.length === 0 || fast.length + other.length === 0)
    return list.length ? [{ tier: "", label: "", tiles: list.filter(function(t) { return !!t }) }] : []
  var out = [{ tier: "fast", label: tierLabel("fast", true), tiles: fast.concat(other) },
    { tier: "dense", label: tierLabel("dense", true), tiles: dense }]
  return out
}

// The deepest C-state still enabled, or null when none is disabled.
function idleMax(knobs) {
  var states = knobs && knobs.idle_states ? knobs.idle_states : []
  if (states.length === 0) return null
  var deepest = null
  for (var i = 0; i < states.length; i++) if (!states[i].disabled) deepest = states[i].name
  var last = states[states.length - 1]
  return deepest === null || deepest === last.name ? null : String(deepest)
}

// The model name without the vendor and the iGPU / core-count suffixes.
function cpuModel(st) {
  var c = st ? st.cpu : null
  if (!c) return ""
  return plain(c.model || "").replace(/^AMD\s+/, "").replace(/\s+w\/.*$/, "").replace(/\s+\d+-Core Processor$/, "").trim()
}

// The page header: caption "Ryzen 5 8500G · 2 Zen 4 + 4 Zen 4c", the
// temperature as the corner figure ("51 °C") over the panel's one word
// for it ("CPU", every page's); that it is the Tctl sensor is a tooltip's
// business (the page's cpu.temp.tip). The package and core power live in
// the History chart's Power band, not here. `urgent` within 5 °C of Tjmax (95 °C when the
// part is not in CPU_SPECS). `peak`: the session's peak temperature and
// clock (cpuPeakLine), "" when the daemon reports none.
function cpuHeadline(st) {
  var c = st ? st.cpu : null
  if (!c) return { caption: "", value: "", valueLabel: "", urgent: false, peak: "" }
  var model = cpuModel(st)
  var cores = c.cores || []
  var fast = 0, dense = 0
  for (var i = 0; i < cores.length; i++) {
    if (cores[i].tier === "dense") dense++
    else fast++
  }
  var topo = ""
  if (c.knobs && c.knobs.has_dense && dense > 0) topo = fast + " " + tierLabel("fast", true) + " + " + dense + " " + tierLabel("dense", true)
  else if (cores.length > 0) topo = cores.length + " cores"
  var caption = [model, topo].filter(function(s) { return s !== "" }).join(" · ")
  var r = c.reading
  var temp = r ? num(r.temp) : null
  var spec = cpuSpec(st)
  var tjmax = spec && spec.tjmax ? spec.tjmax : 95
  return { caption: caption, value: temp !== null ? fmt(temp, 0, " °C") : "", valueLabel: "CPU", urgent: temp !== null && temp >= tjmax - 5,
    peak: cpuPeakLine(st) }
}

// The CPU's core power as the Live chart's Power band prints it after
// the package figure ("cores 1.3 W"): one decimal under 10 W, since core
// power idles below 1 W on this chip and must never read "cores 0 W".
// "" without the reading.
function cpuCoreWatts(st) {
  var r = st && st.cpu ? st.cpu.reading : null
  var w = r ? num(r.core_w) : null
  return w === null ? "" : fmt(w, w < 10 ? 1 : 0, " W")
}

// The session's CPU peaks since the daemon started (status.peaks, a newer
// daemon only): "peak 88 °C · 5249 MHz", either half alone, "" when the
// status has neither. A peak is {value, time} (a bare number is taken too).
function cpuPeakLine(st) {
  var pk = st && st.peaks && typeof st.peaks === "object" ? st.peaks : null
  if (!pk) return ""
  var val = function(x) { return x !== null && typeof x === "object" ? num(x.value) : num(x) }
  var t = val(pk.cpu_temp), m = val(pk.cpu_mhz_max)
  var parts = []
  if (t !== null) parts.push(fmt(t, 0, " °C"))
  if (m !== null && m > 0) parts.push(fmt(m, 0, " MHz"))
  return parts.length ? "peak " + parts.join(" · ") : ""
}

// The CPU page's collapsed "Live" row: the newest sample of each chart
// band, "3386 MHz avg · 57 °C · 20 W" (a missing one is left out; "" with
// none). Short enough for a section hint.
function cpuLiveSummary(st) {
  var last = function(name) {
    var vals = series(st, name)
    for (var i = vals.length - 1; i >= 0; i--) if (isFinite(vals[i])) return vals[i]
    return null
  }
  var mhz = last("cpu_mhz"), t = last("cpu_temp"), w = last("cpu_w")
  var parts = []
  if (mhz !== null) parts.push(fmt(mhz, 0, " MHz") + " avg")
  if (t !== null) parts.push(fmt(t, 0, " °C"))
  if (w !== null) parts.push(fmt(w, 0, " W"))
  return parts.join(" · ")
}

// The core voltage from the board's Super I/O (status.platform.reading.
// volts): only the it8689's in0, which Gigabyte wires to Vcore (the
// lm-sensors mapping); any other chip or input says nothing about it.
// {text: "Vcore 1.06 V", tip: its provenance}; both "" without one.
function cpuVcore(st) {
  var volts = st && st.platform && st.platform.reading && Array.isArray(st.platform.reading.volts) ? st.platform.reading.volts : []
  for (var i = 0; i < volts.length; i++) {
    var id = String(volts[i] && volts[i].id || "")
    var v = num(volts[i] && volts[i].volts)
    if (!/^it8689[^\/]*\/in0$/.test(id) || v === null || v <= 0) continue
    return { text: "Vcore " + v.toFixed(2) + " V", tip: "Vcore: board sensor (it8689 in0, Gigabyte's usual wiring), not the SMU's own reading" }
  }
  return { text: "", tip: "" }
}

// The header caption's second line: the core voltage and the session's
// peaks ("Vcore 1.06 V · peak 88 °C · 5249 MHz"), "" with neither.
function cpuHeaderLine(st) {
  return [cpuVcore(st).text, cpuPeakLine(st)].filter(function(s) { return s !== "" }).join(" · ")
}

// The CPU page's "History" heading. Open, its hint is the one figure the
// chart's bands do not carry, the session's peak clock (status.peaks, a
// newer daemon): `text` "session peak 5147 MHz" ("" without it), `tip`
// where it comes from. Collapsed, the hint is the board's Vcore, the one
// reading shown nowhere else on the page: `vcore` "Vcore 0.86 V" ("" when
// the board has no such sensor; the bar then reads "History" alone),
// `vcoreTip` its provenance. The clock, temperature and package power are
// the bands' own values, never repeated here.
function cpuLiveHeading(st) {
  var pk = st && st.peaks && typeof st.peaks === "object" ? st.peaks : null
  var peakX = pk ? pk.cpu_mhz_max : null
  var peak = peakX !== null && typeof peakX === "object" ? num(peakX.value) : num(peakX)
  var has = peak !== null && peak > 0
  var vc = cpuVcore(st)
  return {
    text: has ? "session peak " + fmt(peak, 0, " MHz") : "",
    tip: has ? "Peak: the fastest core clock since the daemon started" : "",
    vcore: vc.text,
    vcoreTip: vc.tip
  }
}

// The CPU "Live" section opens by itself while a CPU stress test runs or
// a profile waits for Keep/Revert (the chart is what to watch then); after
// that the user's own choice holds again.
function cpuLiveAuto(st) {
  if (!st) return false
  if (st.pending) return true
  var s = st.stress
  return !!(s && typeof s === "object" && String(s.kind || "") !== "gpu")
}

// C-state residency over the daemon's last window (status.cpu.idle, a
// newer daemon: {window_s, states: [{name, pct}]}), for the dim hint by the
// C-states control: `text` the deepest state still enabled and its share
// ("C3 82 %"), `tip` every state's share. Both "" without the field.
function cpuIdleView(st) {
  var idle = st && st.cpu && st.cpu.idle && typeof st.cpu.idle === "object" ? st.cpu.idle : null
  var states = idle && Array.isArray(idle.states) ? idle.states : []
  var off = {}
  var knobStates = idle && st.cpu.knobs && Array.isArray(st.cpu.knobs.idle_states) ? st.cpu.knobs.idle_states : []
  for (var k = 0; k < knobStates.length; k++) if (knobStates[k] && knobStates[k].disabled) off[String(knobStates[k].name)] = true
  var deepest = null, lines = []
  for (var i = 0; i < states.length; i++) {
    var s = states[i] || {}
    var name = plain(s.name), pct = num(s.pct)
    if (name === "" || pct === null) continue
    lines.push(name + " " + Math.round(pct) + " %")
    if (name !== "POLL" && !off[name]) deepest = { name: name, pct: pct }
  }
  if (deepest === null) return { text: "", tip: "" }
  var w = num(idle.window_s)
  var span = w === null ? "" : w < 60 ? " " + Math.round(w) + " s" : " " + fmtDuration(w)
  return { text: deepest.name + " " + Math.round(deepest.pct) + " %",
    tip: "Time in each C-state" + (span !== "" ? ", last" + span : "") + ":\n" + lines.join("\n") }
}

// AMD's published limits for parts whose stock table can't be read, so a
// slider still has a stock tick. Matched on the exact model name
// (cpuModel). Only values AMD states for the part; a missing one draws no
// tick. The 8500G's PPT/TDC/EDC are the AM5 65 W socket limits (88 W /
// 75 A / 150 A). `fmax` / `fmax_dense`: AMD's rated boost clock of the
// Zen 4 and Zen 4c cores in MHz (amd-pstate reports 5273 MHz as
// cpuinfo_max_freq on every core of an 8500G, Zen 4c included).
var CPU_SPECS = [
  { model: "Ryzen 5 8500G", limits: { fast: 88, slow: 88, tctl: 95, tdc: 75, edc: 150 }, tjmax: 95, fmax: 5000, fmax_dense: 3700 }
]

function cpuSpec(st) {
  var m = cpuModel(st)
  for (var i = 0; i < CPU_SPECS.length; i++) if (CPU_SPECS[i].model === m) return CPU_SPECS[i]
  return null
}

// A limit slider's range: with a known stock or spec value, about a
// quarter of it to twice it inside the daemon's bounds, so the stock tick
// sits near a third of the track (PPT 88 W: 22-176 W) and the track is
// not half wasted; Temp limit runs 60 °C to Tjmax. Without either, the
// full bounds. A value outside (a held 190 W) still reads as itself: the
// knob pins to the end and the readout prints the number.
var LIMIT_SPAN = [0.25, 2]
function limitRange(stem, stock, tjmax) {
  var b = LIMIT_BOUNDS[stem] || [0, 100]
  if (stem === "tctl") {
    var tj = num(tjmax)
    return [b[0], tj !== null && tj > b[0] ? Math.min(b[1], tj) : b[1]]
  }
  var s = num(stock)
  if (s === null || s <= 0) return [b[0], b[1]]
  return [Math.max(b[0], Math.round(s * LIMIT_SPAN[0])), Math.min(b[1], Math.round(s * LIMIT_SPAN[1]))]
}

// One limit slider's state. `stem` is the PM-table stem (fast, slow, tctl,
// tdc), `key` the tune key (smu.fast_w ...).
//   value      what the slider shows: staged, then the profile, then the
//              PM table or what the daemon applied; null when nothing is set
//   stock      the stock tick: the PM table's, else AMD spec (stockSpec)
//   min, max   the track (limitRange): scaled from the stock value, Tctl
//              capped at the part's Tjmax
//   warnFrom   past this the track tints urgent: the stock/spec value
//   set        the active profile asks for a value (the reset link shows)
//   staged     the shown value waits for Apply
//   held       the SMU keeps a value no profile asks for (stock unknown or
//              refused); only a reboot restores it: a fault (urgent)
//   heldOwn    the active profile's own value, in force, with no stock to
//              go back to (no PM table): deliberate, so not a fault, but
//              it outlasts a profile switch until reboot
//   now        the live draw the limit caps, for the readout's second
//              line: the PM table's figure, else for the PPT rows the
//              RAPL package power (status.cpu.reading.package_w); null
//              without either
function limitView(st, stem, key, tune, stagedChanges) {
  var smu = st ? st.smu : null
  var row = limitRow(smu, stem)
  var spec = cpuSpec(st)
  var field = key.substring(4)
  var stock = row.stock
  var stockSpec = false
  if (stock === null && spec && num(spec.limits[stem]) !== null) {
    stock = spec.limits[stem]
    stockSpec = true
  }
  var range = limitRange(stem, stock, spec ? spec.tjmax : null)
  var applied = smu && smu.applied ? num(smu.applied[field]) : null
  var live = row.value !== null ? row.value : applied
  var tuneV = tune && tune.smu ? num(tune.smu[field]) : null
  var staged = stagedHas(stagedChanges, key)
  var reboot = smu && smu.needs_reboot ? smu.needs_reboot : []
  var listed = reboot.indexOf(stem) >= 0 || reboot.indexOf(field) >= 0
  var held = !staged && tuneV === null && (listed || applied !== null)
  var heldOwn = !staged && tuneV !== null && row.stock === null && (applied !== null || listed)
  var pkg = (stem === "fast" || stem === "slow") && st && st.cpu && st.cpu.reading ? num(st.cpu.reading.package_w) : null
  return {
    value: shownLimit(stagedChanges, key, tuneV, live),
    stock: stock,
    stockSpec: stockSpec,
    use: row.use,
    min: range[0],
    max: range[1],
    warnFrom: stem === "tctl" ? null : stock,
    set: tuneV !== null,
    staged: staged,
    held: held,
    heldOwn: heldOwn,
    now: row.use !== null ? row.use : pkg
  }
}

// The two readout lines right of a limit slider: {readout, note, tip}.
// Line 1 is always a number: the value in force with its unit, or the
// stock figure when nothing is set ("—" when that is unknown too); line 2
// is state or provenance (state never goes on line 1), with the live draw
// after it where the row has one ("stock · 21 W now"). `tip` is a tooltip
// for line 2: that a stock figure is AMD's published one (words.specTip)
// when the firmware's own could not be read. `words`: {held: "held until
// reboot", heldUnknown: "unknown", stock: "stock", spec: "%1 spec", boot:
// "%1 stock", now: "%1 now", specTip}.
//   unset               "88 W"  / "stock · 21 W now"
//   untouched at stock  "88 W"  / "stock · 21 W now"
//   unset, no figure    "—"     / "stock"
//   set, or moved       "120 W" / "88 W spec" (the reset link follows)
//   held                "120 W" / "held until reboot" (the page draws it
//                       urgent in the staged slot)
//   heldOwn             "120 W" / "until reboot" (the active profile's own
//                       value: neutral, the note dim; words.heldOwn)
function limitReadout(view, unit, words) {
  var v = view ? num(view.value) : null
  var stock = view ? num(view.stock) : null
  var origin = stock === null ? "" : (view.stockSpec ? words.spec : words.boot).replace("%1", fmt(stock, 0) + unit)
  if (view && view.held) return { readout: v !== null ? fmt(v, 0) + unit : words.heldUnknown, note: words.held, tip: "" }
  if (view && view.heldOwn && v !== null && words.heldOwn) return { readout: fmt(v, 0) + unit, note: words.heldOwn, tip: "" }
  var now = view ? num(view.now) : null
  var nowText = now !== null && words.now ? String(words.now).replace("%1", fmt(now, 0) + unit) : ""
  var atStock = function(figure) {
    return { readout: figure, note: [words.stock, nowText].filter(function(s) { return s !== "" }).join(" · "),
      tip: stock !== null && view.stockSpec && words.specTip ? String(words.specTip).replace("%1", fmt(stock, 0) + unit) : "" }
  }
  if (v === null) return atStock(stock !== null ? fmt(stock, 0) + unit : "—")
  var untouched = !view.set && !view.staged && stock !== null && v === stock
  if (untouched) return atStock(fmt(v, 0) + unit)
  return { readout: fmt(v, 0) + unit, note: origin, tip: "" }
}

// A CPU clock slider's two readout lines, in limitReadout's shape. Line 1
// is the clock in force ("5273 MHz"; with none known, the stock clock, or
// "—"). Line 2 is AMD's rated clock ("5000 MHz spec"), Min untouched
// "driver default", a part without a spec or a clock sitting on its own
// rating (Max Zen 4c at 3700 MHz) "stock". At the driver's ceiling `tip`
// (for a tooltip on line 2) says
// whose 5273 MHz is ("5273 MHz is the driver's maximum; AMD rates 5000").
// A set or moved clock keeps the rating, else the stock clock ("2394 MHz
// stock"), for reference. `view` from cpuClockView; `words`: {stock,
// spec: "%1 spec", boot: "%1 stock", driverDefault, driverMaxTip: "%1 … %2"}.
function clockReadout(view, words) {
  var v = view ? num(view.value) : null
  var stock = view ? num(view.stock) : null
  var spec = view ? num(view.spec) : null
  // One unit per cell: the spec in MHz like the value above it.
  var specText = spec !== null ? words.spec.replace("%1", fmt(spec, 0) + " MHz") : ""
  if (v === null) return { readout: stock !== null ? fmt(stock, 0) + " MHz" : "—", note: specText !== "" ? specText : words.stock, tip: "" }
  var readout = fmt(v, 0) + " MHz"
  var untouched = !view.set && !view.staged && stock !== null && v === stock
  if (untouched) {
    // Min has no rating: the driver's own default floor, named as such
    // ("driver default", the GPU page's word too). A clock that is the
    // rating itself (Max Zen 4c at 3700 MHz) is "stock": the number is
    // not printed twice.
    if (specText === "" || v === spec) return { readout: readout, note: view.which === "min" && words.driverDefault ? words.driverDefault : words.stock, tip: "" }
    // Max sits at the driver's ceiling: the note keeps to the rating,
    // and a tooltip on it says whose the readout is ("5273 MHz is the
    // driver's maximum; AMD rates 5000").
    var tip = view.which !== "min" && words.driverMaxTip
      ? words.driverMaxTip.replace("%1", fmt(v, 0)).replace("%2", fmt(spec, 0)) : ""
    return { readout: readout, note: specText, tip: tip }
  }
  if (specText !== "") return { readout: readout, note: specText, tip: "" }
  return { readout: readout, note: stock !== null ? words.boot.replace("%1", fmt(stock, 0) + " MHz") : "", tip: "" }
}

// What a LimitSlider shows under its readout, from the slider's own state:
// {note: the dim note, reset: the reset link, row: the row holding both}.
// The row gives way to the staged word while `stagedNow`. Every flag comes
// from inputs, never from a child Item's `visible`: that reads effective
// visibility (false while any ancestor is hidden), so a row bound to its
// children's `visible` stays hidden for good once it has been hidden once
// (a moment staged, or the page built while the panel was closed).
function sliderNote(stagedNow, note, resetText, value, active) {
  var hasNote = note !== undefined && note !== null && String(note) !== ""
  var hasReset = !!resetText && num(value) !== null && !!active
  return { row: !stagedNow && (hasNote || hasReset), note: hasNote, reset: hasReset }
}

// One slider row's readout on the CPU and GPU pages, on one line right of
// the track: the figure (mono), its unit, then a dim tail that says where
// the value stands:
//   at stock         "5273 MHz stock" / "88 W spec" (AMD's published
//                    figure: nothing read the firmware's own)
//   changed          "4800 MHz (stock 5273)": the figure in accent; the
//                    tail is the way back (a click resets the row)
//   held             "120 W held until reboot": another profile's limit
//                    the firmware keeps (urgent)
//   heldOwn          "120 W until reboot": the active profile's own
//                    limit that only a reboot undoes (dim)
// `view` a limitView / cpuClockView / GPU row ({value, stock, stockSpec,
// set, staged, held, heldOwn}); `unit` "MHz"; `words` {stock: "stock",
// spec: "spec", was: "(%1 %2)", held, heldOwn, firmwareMax}. A CPU Max
// clock at stock above AMD's rating (5273 MHz on an 8500G rated 5000) is
// the firmware's own ceiling: "5273 MHz firmware max" (`words.firmwareMax`;
// the page puts AMD's figure in its tooltip). {figure, unit, tail, kind:
// "rest" | "was" | "held" | "heldOwn" | "none", changed}.
function rowReadout(view, unit, words) {
  var w = words || {}
  var v = view ? num(view.value) : null
  var stock = view ? num(view.stock) : null
  var word = view && view.stockSpec ? String(w.spec || "spec") : String(w.stock || "stock")
  var shown = v !== null ? v : stock
  var out = { figure: shown !== null ? fmt(shown, 0) : "—", unit: String(unit || "").trim(), tail: "", kind: "none", changed: false }
  if (view && view.held) {
    out.tail = String(w.held || "held until reboot")
    out.kind = "held"
    out.changed = true
    return out
  }
  var off = v !== null && (stock === null ? !!(view && (view.set || view.staged)) : Math.abs(v - stock) >= 0.5)
  out.changed = off
  if (view && view.heldOwn && w.heldOwn) {
    out.tail = String(w.heldOwn)
    out.kind = "heldOwn"
    return out
  }
  if (stock === null) return out
  if (off) {
    out.tail = String(w.was || "(%1 %2)").replace("%1", word).replace("%2", fmt(stock, 0))
    out.kind = "was"
  } else {
    var spec = view ? num(view.spec) : null
    out.tail = w.firmwareMax && view.which === "max" && spec !== null && Math.abs(stock - spec) >= 0.5 ? String(w.firmwareMax) : word
    out.kind = "rest"
  }
  return out
}

// The bottom Apply bar's two lines for the staged set: `what` each change
// from → to ("PPT fast 88 → 100 W · C3 0 → −5"), `does` what Apply leads
// to, exactly:
//   only SMU power limits, stock unreadable (stockUnreadable: no Keep or
//   fallback can put them back)    "after Apply: holds until reboot"
//   the rest (Curve Optimizer, GPU PL1, limits with a readable stock)
//                                  "after Apply: 20 s to keep"
//   both                           "after Apply: 20 s to keep C3 · PPT
//                                  fast holds until reboot"
// `labels` names the keys as the pages do ({"smu.fast_w": "PPT fast",
// co_core: "C%1", co_all: "CO all cores", "gpu.power_w": "Power
// (PL1)"}); `words` {holds, keep, both, stock}. {what, does, items}.
var STAGE_UNITS = {
  "smu.fast_w": " W", "smu.slow_w": " W", "smu.stapm_w": " W", "smu.tctl_c": " °C", "smu.tdc_a": " A",
  "smu.edc_a": " A", "smu.soc_tdc_a": " A", "smu.soc_edc_a": " A", "gpu.power_w": " W", "gpu.min_mhz": " MHz",
  "gpu.max_mhz": " MHz", "gpu.power_window_ms": " ms", "cpu.max_mhz": " MHz", "cpu.max_mhz_dense": " MHz", "cpu.min_mhz": " MHz"
}
function stageBarView(st, staged, labels, words) {
  var l = labels || {}
  var w = words || {}
  var changes = staged && staged.changes ? staged.changes : {}
  var p = st ? profileEntry(st, st.active) : null
  var tune = p ? p.tune : null
  var held = stockUnreadable(st)
  var items = [], keep = [], hold = []
  for (var key in changes) {
    if (!Object.prototype.hasOwnProperty.call(changes, key)) continue
    var parts = key.split(".")
    var co = parts[0] === "smu" && (parts[1] === "co_all" || parts[1] === "co_cores")
    var name = parts[1] === "co_cores" ? String(l.co_core || "C%1").replace("%1", parts[2])
      : parts[1] === "co_all" ? String(l.co_all || "CO all cores")
      : l[key] ? String(l[key]) : STAGED_LABELS[key] ? STAGED_LABELS[key][0] : plain(key)
    var from = null
    if (co) {
      var all = coAll(tune, null)
      var own = parts[1] === "co_cores" && tune && tune.smu && tune.smu.co_cores ? num(tune.smu.co_cores[parts[2]]) : null
      from = parts[1] === "co_all" ? all : own !== null ? own : all
    } else if (parts[0] === "smu") {
      var stem = parts[1].replace(/_(w|a|c)$/, "")
      var lv = limitView(st, stem, key, tune, null)
      from = lv.value !== null ? lv.value : lv.stock
    } else if (key === "gpu.power_w") {
      var gt = tune && tune.gpu ? num(tune.gpu.power_w) : null
      var gk = st && st.gpu && st.gpu.knobs ? num(st.gpu.knobs.power_w) : null
      from = gt !== null ? gt : gk
    } else if (parts[0] === "gpu" || parts[0] === "cpu") {
      var t0 = tune && tune[parts[0]] ? num(tune[parts[0]][parts[1]]) : null
      var k0 = st && st[parts[0]] && st[parts[0]].knobs ? num(st[parts[0]].knobs[parts[1]]) : null
      from = t0 !== null ? t0 : k0
    }
    var to = changes[key]
    var unit = STAGE_UNITS[key] || ""
    var f = function(x) { return co ? (num(x) === null ? "0" : fmtCo(num(x)).replace("±", "")) : num(x) === null ? "" : fmt(x, 0) }
    var toText = clears(to) ? String(w.stock || "stock") : f(to) + unit
    var fromText = from === null ? "" : f(from) + (clears(to) ? unit : "")
    items.push(name + " " + (fromText !== "" ? fromText + " → " : "→ ") + toText)
    var limitKey = parts[0] === "smu" && !co
    if (limitKey && held) hold.push(name)
    else keep.push(name)
  }
  var secs = st ? num(st.confirm_seconds) : null
  var s = secs !== null && secs > 0 ? fmt(secs, 0) : "20"
  var does = ""
  if (items.length) {
    if (keep.length && hold.length) does = String(w.both || "after Apply: %1 s to keep %2 · %3 holds until reboot")
      .replace("%1", s).replace("%2", keep.join(", ")).replace("%3", hold.join(", "))
    else if (hold.length) does = String(w.holds || "after Apply: holds until reboot")
    else does = String(w.keep || "after Apply: %1 s to keep").replace("%1", s)
  }
  return { what: items.join(" · "), does: does, items: items }
}

// The CPU chart's three strips (components/LiveStrip.qml): {key, label,
// values, values2, max, limitAt, now, lim, hot, names, dash2}, `now` and
// `lim` as Segments parts, each readout labelled as Home's CPU card is.
// Clock: each core tier's clock (`tiers` {fast, dense}, lib/live.js's
// record at the history's times), Zen 4c dashed, against the max clock in
// force, "Zen 4 3074 · Zen 4c 2565 MHz / 5273 max" (a part without dense
// cores: one line, "3074 MHz / 5273 max"); Temp: Tctl against its limit,
// "45 °C / 95 limit"; Power: the package against PPT, "12 W pkg / 88 PPT
// spec" ("spec" while the PPT is AMD's published figure). Each strip's
// scale tops out at CPU_CHART_RATIO × its limit, the limit a dashed line.
// `words` {clock, temp, power, limit "limit", ppt "PPT", max "max", fast
// "Zen 4", dense "Zen 4c", pkg "pkg", spec "spec"}.
function cpuStrips(st, tune, tiers, words) {
  var w = words || {}
  var refs = cpuChartRefs(st, tune)
  var tf = tiers && tiers.fast ? tiers.fast : [], td = tiers && tiers.dense ? tiers.dense : []
  var hasDense = !!(st && st.cpu && st.cpu.knobs && st.cpu.knobs.has_dense)
  var temp = series(st, "cpu_temp"), watts = series(st, "cpu_w")
  var lastOf = function(vals) {
    for (var i = vals.length - 1; i >= 0; i--) if (isFinite(vals[i])) return vals[i]
    return null
  }
  var r = reading(st, "cpu")
  var tc = { fast: null, dense: null }
  if (r && r.tier_mhz && typeof r.tier_mhz === "object") { tc.fast = num(r.tier_mhz.fast); tc.dense = num(r.tier_mhz.dense) }
  if (tc.fast === null) tc.fast = lastOf(tf)
  if (tc.dense === null) tc.dense = lastOf(td)
  if (tc.fast === null && r) tc.fast = num(r.mhz_avg)
  var fastName = hasDense ? String(w.fast || "Zen 4") : "", denseName = String(w.dense || "Zen 4c")
  var clockNow = []
  if (tc.fast !== null) { if (fastName) clockNow.push([fastName, "w"]); clockNow.push([fmt(tc.fast, 0), "n"]) }
  if (hasDense && tc.dense !== null) {
    if (clockNow.length) clockNow.push(["·", "w"])
    clockNow.push([denseName, "w"], [fmt(tc.dense, 0), "n"])
  }
  if (clockNow.length) clockNow.push(["MHz", "w"])
  var ceiling = refs.ceiling !== null ? refs.ceiling : CPU_MHZ_FALLBACK
  var lastT = lastOf(temp)
  var hot = lastT !== null && refs.tctl !== null && lastT >= refs.tctl - 5
  var lastW = lastOf(watts)
  var pptTop = refs.ppt !== null && refs.ppt > 0 ? refs.ppt * CPU_CHART_RATIO : null
  if (pptTop === null) {
    var peak = 0
    for (var j = 0; j < watts.length; j++) if (isFinite(watts[j]) && watts[j] > peak) peak = watts[j]
    pptTop = Math.max(50, Math.ceil(peak * 1.25 / 10) * 10)
  }
  return [
    { key: "clock", label: w.clock || "Clock", values: tf, values2: hasDense ? td : [], max: ceiling * CPU_CHART_RATIO,
      limitAt: ceiling, now: clockNow, lim: [["/", "w"], [fmt(ceiling, 0), "n"], [w.max || "max", "w"]], hot: false, unit: "MHz",
      names: hasDense ? [fastName, denseName] : [], dash2: true },
    { key: "temp", label: w.temp || "Temp", values: temp, values2: [], max: (refs.tctl !== null ? refs.tctl : CPU_TEMP_MAX_C / CPU_CHART_RATIO) * CPU_CHART_RATIO,
      limitAt: refs.tctl, hot: hot, unit: "°C",
      now: lastT !== null ? [[fmt(lastT, 0), "n"], ["°C", "w"]] : [],
      lim: refs.tctl !== null ? [["/", "w"], [fmt(refs.tctl, 0), "n"], [w.limit || "limit", "w"]] : [] },
    { key: "power", label: w.power || "Power", values: watts, values2: [], max: pptTop,
      limitAt: refs.ppt, hot: false, unit: "W",
      now: lastW !== null ? [[fmt(lastW, 0), "n"], ["W", "w"], [w.pkg || "pkg", "w"]] : [], suffix: w.pkg || "pkg",
      lim: refs.ppt === null ? [] : [["/", "w"], [fmt(refs.ppt, 0), "n"], [w.ppt || "PPT", "w"]]
        .concat(refs.pptSpec ? [[w.spec || "spec", "w"]] : []) }
  ]
}

// Any staged SMU change: the profile's test result predates what the
// tiles and sliders show.
function stagedSmu(stagedChanges) {
  if (!stagedChanges) return false
  for (var k in stagedChanges) if (Object.prototype.hasOwnProperty.call(stagedChanges, k) && k.indexOf("smu.") === 0) return true
  return false
}

// The power-limits section hint: "unavailable" (no SMU), "nolive" (the SMU
// answers but there is no PM table: no live use, no stock values) or
// "apply" (set with Apply).
function limitsHint(st) {
  var caps = st && st.caps ? st.caps : null
  if (!caps || !caps.smu) return "unavailable"
  return caps.pm_table && st.smu && st.smu.limits ? "apply" : "nolive"
}

// Curve Optimizer value with a real minus sign. Stock is "±0": a bare 0
// reads as a missing value.
function fmtCo(v) {
  var n = num(v)
  if (n === null) return "—"
  if (n < 0) return "−" + Math.abs(n)
  return n > 0 ? "+" + n : "±0"
}

// PBO on this platform exposes ±30 in the BIOS; the daemon takes down to
// −50. A value past −30 is outside what the firmware's own UI offers, so
// the tiles and steppers draw it urgent and say so.
var CO_BIOS_MIN = -30
function coBeyondBios(v) {
  var n = num(v)
  return n !== null && n < CO_BIOS_MIN
}

// How a core tile names its tier on a hybrid part, in the header
// caption's words ("2 Zen 4 + 4 Zen 4c"): the Zen 4 cores' ids in bold
// foreground (`strong`), the Zen 4c ids plain dim, and a tooltip ("Zen 4
// core" / "Zen 4c core"). A part without dense cores: plain, no tooltip.
function coreTier(tier, hasDense) {
  if (!hasDense) return { strong: false, tip: "" }
  var label = tierLabel(tier, true)
  return { strong: tier === "fast", tip: label !== "" ? label + " core" : "" }
}

// A value typed on the omarchy-shell command line: numbers and booleans as
// themselves, a clear as null, anything else as the string.
function ipcValue(s) {
  if (clears(s)) return null
  var t = String(s).trim()
  if (t === "true") return true
  if (t === "false") return false
  var n = num(t)
  return n !== null ? n : t
}

var EPP_OPTIONS = [
  { value: "power", label: "Power" },
  { value: "balance_power", label: "Bal power" },
  { value: "balance_performance", label: "Bal perf" },
  { value: "performance", label: "Perf" }
]

// Empty when the SMU can be driven; otherwise why not (shown next to the
// disabled limit sliders).
function smuDisabledReason(st) {
  var caps = st ? st.caps : null
  if (caps && caps.smu) return ""
  var e = caps ? caps.smu_error : null
  return e ? plain(e) : "SMU unavailable"
}

// The warning above the limit sliders. `noStock`: the SMU answers but the
// PM table does not read (CONFIG_STRICT_DEVMEM blocks /dev/mem), so the
// daemon has no stock STAPM/PPT/Tctl/TDC/EDC values and a changed limit
// stays until a reboot (the Curve Optimizer is unaffected: stock is 0).
// `reboot`: the fields the daemon could not put back, comma-joined, or "";
// named with the page's labels when `labels` is given (smuFieldLabel).
function smuStockNotice(st, labels) {
  var caps = st && st.caps ? st.caps : null
  var noStock = !!(caps && caps.smu && !caps.pm_table)
  var list = st && st.smu && st.smu.needs_reboot ? st.smu.needs_reboot : []
  var names = []
  for (var i = 0; i < list.length; i++) {
    var n = plain(labels ? smuFieldLabel(list[i], labels) : list[i])
    if (names.indexOf(n) < 0) names.push(n)
  }
  return { noStock: noStock, reboot: names.join(", ") }
}

// A daemon SMU field name ("fast", "fast_w", "co_all", "co[3]") as the page
// labels it. `labels`: {stapm, fast, slow, tctl, tdc, edc, soc_tdc,
// soc_edc, co_all, co_core ("... %1")}. Unknown names pass through.
function smuFieldLabel(name, labels) {
  var s = String(name)
  var m = /^co\[(\d+)\]$/.exec(s)
  if (m) return labels.co_core ? labels.co_core.replace("%1", m[1]) : s
  if (s === "co_all") return labels.co_all || s
  var stem = s.replace(/_(w|a|c)$/, "")
  return Object.prototype.hasOwnProperty.call(labels, stem) ? labels[stem] : s
}

// A kernel token as a segment label: "passive" -> "Passive". Known
// governors get their spoken form.
var GOVERNOR_LABELS = { ondemand: "On demand", schedutil: "Schedutil", powersave: "Powersave", performance: "Performance" }
function sentenceLabel(token) {
  var s = plain(token)
  if (Object.prototype.hasOwnProperty.call(GOVERNOR_LABELS, s)) return GOVERNOR_LABELS[s]
  return s.charAt(0).toUpperCase() + s.slice(1)
}

// The amd-pstate modes as segments: raw values, sentence-case labels.
function modeOptions(knobs) {
  var list = knobs && knobs.pstate_modes ? knobs.pstate_modes : []
  return list.map(function(m) { return { value: String(m), label: sentenceLabel(m) } })
}

function governorOptions(knobs) {
  var list = knobs && knobs.governors ? knobs.governors : []
  return list.map(function(g) { return { value: String(g), label: sentenceLabel(g) } })
}

// Which of Governor and EPP the page shows, and why EPP is off when it is.
// EPP only means something to amd-pstate in "active" mode (or a driver
// without modes that reports an EPP); passive and guided take a governor
// instead. Active mode has governors too (performance pins EPP to
// "performance", the kernel then offers that one value), so the governor
// row shows whenever the kernel lists governors, and EPP whenever it
// applies or there is no governor row to replace it.
//   eppHint    "" | "active" (needs active mode) | "fixed" (the governor
//              pins it)
function cpuPolicyView(knobs) {
  var k = knobs || {}
  var modes = k.pstate_modes || []
  var govs = k.governors || []
  var eppApplies = modes.length > 0 ? String(k.pstate_mode || "") === "active" : (k.epp !== null && k.epp !== undefined)
  var epps = k.epps || []
  var fixed = eppApplies && epps.length === 1
  return {
    showGovernor: govs.length > 0,
    showEpp: eppApplies || govs.length === 0,
    eppEnabled: eppApplies && !fixed,
    eppHint: !eppApplies ? "active" : fixed ? "fixed" : ""
  }
}

// The CPU clock limits: cpu.max_mhz, cpu.max_mhz_dense (the Zen 4c cores
// of a hybrid part; unset, they follow max_mhz) and cpu.min_mhz.
var CPU_CLOCKS = {
  max: { key: "cpu.max_mhz", field: "max_mhz" },
  max_dense: { key: "cpu.max_mhz_dense", field: "max_mhz_dense" },
  min: { key: "cpu.min_mhz", field: "min_mhz" }
}

// A pending edit's value: undefined when `map` has no `key`, null for a
// clear (back to stock), else the number.
function pendingEdit(map, key) {
  if (!map || !Object.prototype.hasOwnProperty.call(map, key)) return undefined
  return clears(map[key]) ? null : num(map[key])
}

// One clock slider. The track is the hardware range (cpuinfo_min to
// cpuinfo_max: 404-5273 MHz on an 8500G), not the floor the kernel starts
// at; the stock tick is the hardware default: cpuinfo_max for the max
// rows, the lowest non-linear clock amd-pstate starts its floor at (else
// cpuinfo_min) for Min. The value is the edit still in the live batch,
// then one in flight, a staged one, the profile's, then what sysfs reads.
// Max Zen 4c: amd-pstate reports the Zen 4 ceiling (5273 MHz) as every
// core's cpuinfo_max_freq, but the dense cores top out at AMD's rating
// for them (fmax_dense, 3700 MHz), so that row's track ends there, its
// stock sits there, and a limit above it (an unset dense max follows
// max_mhz) shows as the ceiling those cores can actually reach. With no
// rating under the hardware top the row's track is the Max row's, and
// the page shows one Max row (`max` equal on both views).
//   {key, value, stock, min, max, set, staged}
function cpuClockView(st, which, tune, liveChanges, inflight, stagedChanges) {
  var c = CPU_CLOCKS[which] || CPU_CLOCKS.max
  var k = st && st.cpu && st.cpu.knobs ? st.cpu.knobs : {}
  var hwMin = num(k.hw_min_mhz), hwMax = num(k.hw_max_mhz)
  var stock = which === "min" ? (num(k.nonlinear_mhz) !== null ? num(k.nonlinear_mhz) : hwMin) : hwMax
  var cpu = tune && tune.cpu ? tune.cpu : {}
  var tuneV = num(cpu[c.field])
  // An unset dense max follows max_mhz.
  var follow = which === "max_dense" ? num(cpu.max_mhz) : null
  var value
  var pend = pendingEdit(liveChanges, c.key)
  if (pend === undefined) pend = pendingEdit(inflight, c.key)
  if (pend === undefined) pend = pendingEdit(stagedChanges, c.key)
  if (pend !== undefined) value = pend !== null ? pend : (follow !== null ? follow : stock)
  else if (tuneV !== null) value = tuneV
  else if (follow !== null) value = follow
  else value = num(k[c.field])
  var lo = hwMin !== null ? hwMin : 400
  var hi = hwMax !== null ? hwMax : CPU_MHZ_FALLBACK
  var cs = cpuSpec(st)
  var spec = !cs || which === "min" ? null : num(which === "max_dense" ? cs.fmax_dense : cs.fmax)
  if (which === "max_dense" && spec !== null && spec < hi) {
    hi = spec
    stock = spec
    if (value !== null) value = Math.min(value, spec)
  }
  return {
    key: c.key,
    which: CPU_CLOCKS[which] ? which : "max",
    value: value,
    stock: stock,
    // AMD's rated clock for the row (null for Min or an unknown part).
    spec: spec,
    // The slider's tick: the rated clock where AMD states one, else stock.
    tick: spec !== null ? spec : stock,
    min: Math.min(lo, hi),
    max: hi,
    set: tuneV !== null,
    staged: stagedHas(stagedChanges, c.key)
  }
}

// A clock edit held on its side of the other clocks, so the daemon never
// sees a floor above a ceiling: Min stays at or under both maxima, a max
// at or over Min. `views`: {min, max, max_dense} from cpuClockView.
function clampCpuClock(which, v, views) {
  var n = Math.round(num(v) || 0)
  var val = function(x) { return x ? num(x.value) : null }
  if (which === "min") {
    var hi = [val(views.max), val(views.max_dense)].filter(function(x) { return x !== null })
    return hi.length ? Math.min(n, Math.min.apply(null, hi)) : n
  }
  var lo = val(views.min)
  return lo !== null ? Math.max(n, lo) : n
}

// The page rows a failed write belongs to: an apply report's errors read
// "<name>: <message>", where the name is an SMU field ("fast", "co_all",
// "co[3]"; src/smu.rs; a "_limit" or unit suffix is tolerated) or a sysfs
// file (src/apply.rs). Returns {pageKey: message}; the first error per row
// wins. Errors that name no row ("SMU settings skipped: ...") are left to
// the footer, which shows them all.
var ERROR_ROWS = {
  stapm: ["smu.stapm_w"], fast: ["smu.fast_w"], slow: ["smu.slow_w"], tctl: ["smu.tctl_c"],
  tdc: ["smu.tdc_a"], edc: ["smu.edc_a"], soc_tdc: ["smu.soc_tdc_a"], soc_edc: ["smu.soc_edc_a"],
  co_all: ["smu.co_all"],
  scaling_governor: ["cpu.governor"], energy_performance_preference: ["cpu.epp"],
  scaling_min_freq: ["cpu.min_mhz"], scaling_max_freq: ["cpu.max_mhz", "cpu.max_mhz_dense"]
}

function errorRows(name) {
  var s = String(name).trim()
  var m = /^co\[(\d+)\]$/.exec(s)
  if (m) return ["smu.co_cores." + m[1]]
  var own = function(n) { return Object.prototype.hasOwnProperty.call(ERROR_ROWS, n) ? ERROR_ROWS[n] : null }
  return own(s) || own(s.replace(/_limit$/, "").replace(/_(w|a|c)$/, "")) || []
}

function rowErrors(report) {
  var out = {}
  var errs = report && report.errors ? report.errors : []
  for (var i = 0; i < errs.length; i++) {
    var e = String(errs[i])
    var at = e.indexOf(": ")
    if (at <= 0) continue
    var rows = errorRows(e.substring(0, at))
    for (var j = 0; j < rows.length; j++) if (!Object.prototype.hasOwnProperty.call(out, rows[j])) out[rows[j]] = plain(e.substring(at + 2))
  }
  return out
}

// The rows one sent key speaks for: itself and every row its daemon field
// maps to (cpu.max_mhz also covers cpu.max_mhz_dense).
function errorKeyGroup(key) {
  var k = String(key)
  var out = [k]
  for (var f in ERROR_ROWS) {
    var rows = ERROR_ROWS[f]
    if (rows.indexOf(k) < 0) continue
    for (var i = 0; i < rows.length; i++) if (out.indexOf(rows[i]) < 0) out.push(rows[i])
  }
  return out
}

// The per-row failures the CPU page shows ("not applied"), kept across
// replies so a later, unrelated edit does not wipe them. `sent` is the
// keys the request carried: those rows clear unless the report names them
// again (an applied or reset key is no longer failed); the rest stay. A
// request that applies a whole profile (sent null) replaces the map.
// A reply without a report changes nothing.
function mergeKeyErrors(prev, report, sent) {
  if (!report || typeof report !== "object") return prev || {}
  var fresh = rowErrors(report)
  var out = {}
  var k
  if (Array.isArray(sent)) {
    var cleared = {}
    for (var i = 0; i < sent.length; i++) {
      var g = errorKeyGroup(sent[i])
      for (var j = 0; j < g.length; j++) cleared[g[j]] = true
    }
    for (k in prev || {}) if (!cleared[k]) out[k] = prev[k]
  }
  for (k in fresh) out[k] = fresh[k]
  return out
}

// After an Apply whose report lists failed writes: the staged set keeps
// just the keys that failed, so they can be retried or discarded.
function keepFailedStaged(staged, errors) {
  var out = emptyStaged()
  if (!staged) return out
  out.profile = staged.profile || ""
  for (var k in staged.changes || {}) {
    if (Object.prototype.hasOwnProperty.call(errors || {}, k)) out.changes[k] = staged.changes[k]
  }
  return out
}

// Whether a Curve Optimizer edit would only stage what the profile already
// holds (stepping back to it, or resetting a value that is not set): the
// page then drops the staged key instead. An unset all-core value is 0; an
// unset per-core value is not (the core follows the all-core one).
function coStageNoop(tune, key, value) {
  var have = tuneValue(tune, key)
  if (String(key) === "smu.co_all") return (num(have) || 0) === (clears(value) ? 0 : num(value))
  if (clears(value)) return have === undefined || clears(have)
  return num(have) !== null && num(have) === num(value)
}

// The cores the firmware prefers: the top preferred-core rankings
// (amd_pstate_prefcore_ranking, cores[].ranking in the status), the best
// two with ties. [] when the status has no rankings or they are all equal
// (nothing to tell apart).
function bestCores(st) {
  var cores = st && st.cpu && st.cpu.cores ? st.cpu.cores : []
  var ranked = cores.filter(function(c) { return num(c.ranking) !== null && num(c.ranking) > 0 })
  if (ranked.length < 2) return []
  var values = ranked.map(function(c) { return num(c.ranking) }).sort(function(a, b) { return b - a })
  if (values[0] === values[values.length - 1]) return []
  var cut = values[Math.min(1, values.length - 1)]
  return ranked.filter(function(c) { return num(c.ranking) >= cut }).map(function(c) { return c.core })
}

// ---- bar ------------------------------------------------------------------

// The mark after the profile icon while SMU limits from an earlier profile
// are still in force (heldUntilReboot): "Stock" alone would be a lie.
var HELD_MARK = "↻"

function barLabel(st, alive, mode) {
  if (!st || !alive) return "OC offline"
  var remaining = pendingRemaining(st)
  if (remaining >= 0) return "KEEP " + remaining + "s"
  var icon = profileIcon(st.active) + (heldUntilReboot(st) !== "" ? HELD_MARK : "")
  if (mode === "Icon") return icon
  if (mode === "Clocks") return icon + " " + ghz(cpuMhz(st)) + " · " + ghz(gpuMhz(st))
  return icon + " " + fmt(cpuTemp(st), 0, "°") + " · " + fmt(gpuTemp(st), 0, "°")
}

// Shown by the bar's shared tooltip, whose text format the plugin cannot
// set, so every daemon-supplied string goes through plain().
// `favourites` (optional, the csv setting) adds the right-click hint so
// the gesture that changes the profile is never invisible.
function tooltip(st, alive, favourites) {
  if (!st || !alive) return "omarchy-ocd is not running"
  var lines = []
  var head = profileLabel(st.active)
  if (st.auto_switch && st.auto_profile) head += " · auto"
  var remaining = pendingRemaining(st)
  if (remaining >= 0) head += " · keep within " + remaining + " s"
  lines.push(plain(head))
  var held = heldUntilReboot(st)
  if (held !== "") lines.push(HELD_MARK + " CPU limits held until reboot: " + held)
  var c = reading(st, "cpu")
  if (c) lines.push("CPU " + fmt(c.mhz_avg, 0, " MHz") + " · " + fmt(c.temp, 0, " °C") + (num(c.package_w) !== null ? " · " + fmt(c.package_w, 0, " W") : ""))
  var g = st.gpu
  if (g && g.reading) lines.push(plain(g.name || "GPU") + " " + fmt(g.reading.act_mhz, 0, " MHz") + " · " + fmt(g.reading.temp, 0, " °C") + " · " + fmt(g.reading.power_w, 0, " W"))
  if (st.alert) lines.push("Alert: " + plain(st.alert))
  var favs = String(favourites || "").split(",").map(function(x) { return x.trim() }).filter(function(x) { return x !== "" })
  if (favs.length > 1) lines.push("Right-click: next of " + favs.map(function(n) { return plain(profileLabel(n)) }).join(" → "))
  return lines.join("\n")
}

function nextFavourite(csv, active) {
  var names = String(csv || "").split(",").map(function(s) { return s.trim() }).filter(function(s) { return s !== "" })
  if (names.length === 0) return ""
  var i = names.indexOf(active)
  return names[(i + 1) % names.length]
}

// The profile a live edit goes to: the active one in a fresh status.
function activeProfile(st) {
  return st && st.active ? String(st.active) : ""
}

// A live batch goes out only once there is a profile to send it to (a
// fresh status from a live daemon); otherwise it is held, so a slider move
// during a daemon restart lands once the daemon is back.
function takeLive(changes, profile) {
  var p = profile ? String(profile) : ""
  var has = !!changes && Object.keys(changes).length > 0
  if (has && p !== "") return { send: changes, keep: {}, profile: p }
  return { send: null, keep: has ? changes : {}, profile: p }
}

// ---- in-flight live edits -------------------------------------------------
//
// A live batch leaves `liveChanges` the moment it is sent, but the daemon
// only shows it in a status ~5 s later. Until then the sent values are the
// daemon's view (a clock clamp must see them), so Panel keeps them here.

// A new map: `inflight` with `sent` on top.
function addInflight(inflight, sent) {
  var out = {}
  for (var k in inflight || {}) out[k] = inflight[k]
  for (var s in sent || {}) out[s] = sent[s]
  return out
}

// A new map without `keys`; no keys means everything (an error reply, a
// disconnect: nothing in flight can be trusted any more).
function clearInflight(inflight, keys) {
  if (!keys) return {}
  var out = {}
  for (var k in inflight || {}) if (keys.indexOf(k) < 0) out[k] = inflight[k]
  return out
}

// The tune value a dotted key names ("gpu.min_mhz", "smu.co_cores.2").
function tuneValue(tune, key) {
  var node = tune
  var parts = String(key).split(".")
  for (var i = 0; i < parts.length; i++) {
    if (node === null || node === undefined || typeof node !== "object") return undefined
    node = node[parts[i]]
  }
  return node
}

function sameValue(a, b) {
  if (clears(a) && clears(b)) return true
  var na = num(a), nb = num(b)
  if (na !== null && nb !== null) return na === nb
  return String(a) === String(b)
}

// A new map without the keys the active profile's tune now reflects.
function settleInflight(inflight, st) {
  var p = profileEntry(st, st ? st.active : null)
  var tune = p && p.tune ? p.tune : null
  var out = {}
  for (var k in inflight || {}) {
    var have = tune ? tuneValue(tune, k) : undefined
    if (have === undefined || !sameValue(have, inflight[k])) out[k] = inflight[k]
  }
  return out
}

// ---- connection -----------------------------------------------------------

// What a callback gets as its error when the connection drops under an
// in-flight request. The offline hint already says it, so it is not an error
// to show.
var DISCONNECTED = "disconnected"

// A request can succeed while some writes in it fail: the apply report
// lists them under `errors` ("fast_limit: SMU refused"). Those are shown
// as the footer error so a partial apply is never silent.
function requestError(ok, r) {
  if (ok) {
    var errs = r && typeof r === "object" && r.report && r.report.errors ? r.report.errors : []
    return errs.length > 0 ? "Not applied: " + errs.map(plain).join(" · ") : ""
  }
  if (r === DISCONNECTED) return ""
  return r === null || r === undefined || r === "" ? "request failed" : String(r)
}

function reconnect(state, nowMs) {
  return { retryAt: nowMs + RETRY_MS, attempts: (state && state.attempts ? state.attempts : 0) + 1 }
}

if (typeof module !== "undefined") {
  module.exports = {
    pendingFraction: pendingFraction, OCD_START: OCD_START, FAND_START: FAND_START, mergeKeyErrors: mergeKeyErrors, keepFailedStaged: keepFailedStaged,
    RISKY_PREFIXES: RISKY_PREFIXES, RETRY_MS: RETRY_MS, PAGES: PAGES, pageIndex: pageIndex, pageSource: pageSource,
    PAGE_ALIASES: PAGE_ALIASES, RAIL: RAIL, pageKey: pageKey, pageKeyOrEmpty: pageKeyOrEmpty, pageEntry: pageEntry,
    isRailPage: isRailPage, isSubPage: isSubPage, railIndex: railIndex, backTarget: backTarget, railKey: railKey,
    railStep: railStep, navigate: navigate,
    clears: clears, num: num, sliderNote: sliderNote, rowReadout: rowReadout, stageBarView: stageBarView, stageInPage: stageInPage, STAGE_IN_PAGE: STAGE_IN_PAGE, cpuStrips: cpuStrips, isRisky: isRisky, emptyStaged: emptyStaged, stage: stage, stagedCount: stagedCount,
    stagedLabel: stagedLabel, stagedSummary: stagedSummary,
    splitEdit: splitEdit, plain: plain, fmt: fmt, ghz: ghz, gib: gib, suggestCo: suggestCo,
    profileIcon: profileIcon, profileLabel: profileLabel, profileEntry: profileEntry, profileRows: profileRows,
    homeLabel: homeLabel, homeSubtitle: homeSubtitle, homeAutomation: homeAutomation, homeHealth: homeHealth, homeReadouts: homeReadouts, figureParts: figureParts, profileEffect: profileEffect,
    homeSafety: homeSafety, TRIP_RECENT_SECONDS: TRIP_RECENT_SECONDS, daemonMessage: daemonMessage, series: series, homeCpu: homeCpu, homeGpu: homeGpu, homeMemory: homeMemory,
    homeFans: homeFans, fanList: fanList, fanCurveState: fanCurveState, fanEffect: fanEffect, hasOwnFanCurves: hasOwnFanCurves, runsOwnFanCurves: runsOwnFanCurves, historySpan: historySpan, offlineHint: offlineHint, pendingRemaining: pendingRemaining, pendingInfo: pendingInfo,
    profileRowTip: profileRowTip, rowAction: rowAction, ago: ago, healthParts: healthParts, healthCounts: healthCounts, healthTip: healthTip, tilePeaks: tilePeaks,
    barLabel: barLabel, tooltip: tooltip, nextFavourite: nextFavourite, reconnect: reconnect,
    takeLive: takeLive, activeProfile: activeProfile, DISCONNECTED: DISCONNECTED, requestError: requestError,
    addInflight: addInflight, clearInflight: clearInflight, settleInflight: settleInflight, tuneValue: tuneValue,
    unstage: unstage, retarget: retarget, applyRequest: applyRequest, LIMIT_BOUNDS: LIMIT_BOUNDS, limitRow: limitRow, shownLimit: shownLimit, stagedHas: stagedHas,
    coAll: coAll, coreTiles: coreTiles, tierLabel: tierLabel, idleMax: idleMax, cpuHeadline: cpuHeadline, cpuCoreWatts: cpuCoreWatts,
    smuDisabledReason: smuDisabledReason, fmtCo: fmtCo, CO_BIOS_MIN: CO_BIOS_MIN, coBeyondBios: coBeyondBios, coreTier: coreTier, EPP_OPTIONS: EPP_OPTIONS,
    ipcValue: ipcValue, smuStockNotice: smuStockNotice,
    fmtGhz: fmtGhz, fmtMhz: fmtMhz, cpuPeakLine: cpuPeakLine, cpuLiveSummary: cpuLiveSummary, cpuVcore: cpuVcore, cpuHeaderLine: cpuHeaderLine, cpuLiveHeading: cpuLiveHeading, cpuLiveAuto: cpuLiveAuto, cpuIdleView: cpuIdleView, cpuTestSummary: cpuTestSummary, fmtDuration: fmtDuration, cpuModel: cpuModel, CPU_SPECS: CPU_SPECS,
    cpuSpec: cpuSpec, limitView: limitView, limitReadout: limitReadout, clockReadout: clockReadout, limitsHint: limitsHint, stagedSmu: stagedSmu, smuFieldLabel: smuFieldLabel,
    profileSummary: profileSummary, heldUntilReboot: heldUntilReboot, rebootLabel: rebootLabel, fanName: fanName,
    HELD_MARK: HELD_MARK, editNote: editNote,
    limitRange: limitRange, modeOptions: modeOptions, governorOptions: governorOptions, cpuPolicyView: cpuPolicyView,
    cpuClockView: cpuClockView, clampCpuClock: clampCpuClock, rowErrors: rowErrors, coStageNoop: coStageNoop, bestCores: bestCores,
    SMU_LIMIT_KEYS: SMU_LIMIT_KEYS, raisesSmuLimits: raisesSmuLimits, stockUnreadable: stockUnreadable, armBeforeApply: armBeforeApply,
    cpuChartRefs: cpuChartRefs, cpuChartSeries: cpuChartSeries, CPU_CHART_RATIO: CPU_CHART_RATIO,
    coreClockShare: coreClockShare, coreGroups: coreGroups,
    profileTests: profileTests, tileVerdict: tileVerdict, profileTestState: profileTestState, activeTestLine: activeTestLine,
    readout: readout, cpuTierClocks: cpuTierClocks, setsCo: setsCo, isPerCoreRun: isPerCoreRun, perCoreResult: perCoreResult, perCoreUntested: perCoreUntested, profileSummaryParts: profileSummaryParts, lastSample: lastSample
  }
}
