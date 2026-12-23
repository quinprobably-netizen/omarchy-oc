.pragma library
.import "lib/shared.js" as SharedJs
// Pure helpers for the Overclock panel. No QML types here so
// tests/model.test.js can load this file under node.
//
// Nerd Font glyphs are written as surrogate-pair escapes: raw private-use
// characters do not survive every editor and QML's JS engine reads \uXXXX
// pairs everywhere.

var Shared = typeof require === "function" ? require("./lib/shared.js") : SharedJs.OC_SHARED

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
//
// Phosphor: every page is a tab under the glance (en.json "tab.<key>":
// PROFILES CPU GPU MEMORY FANS TEST RULES), in this order; RAIL keeps its
// name for the tab list. A tab that `returns` (Memory, Test) remembers the
// page that opened it (a profile's "Run test", Home's memory line), and Esc
// goes back there.
var PAGES = [
  { key: "home",   icon: "󰕮", label: "Home",   file: "Overview.qml", rail: true },  // 󰕮
  { key: "cpu",    icon: "󰍛", label: "CPU",    file: "Cpu.qml", rail: true },       // 󰍛
  { key: "gpu",    icon: "󰢮", label: "GPU",    file: "Gpu.qml", rail: true },       // 󰢮
  { key: "memory", icon: "󰘚", label: "Memory", file: "Memory.qml", rail: true, returns: true },  // 󰘚
  { key: "fans",   icon: "󰈐", label: "Fans",   file: "Fans.qml", rail: true },      // 󰈐
  { key: "test",   icon: "󰙨", label: "Test",   file: "Test.qml", rail: true, returns: true },  // 󰙨
  { key: "safety", icon: "󰕥", label: "Rules",  file: "Auto.qml", rail: true }       // 󰕥
]

// Older names that still open a page (IPC `page overview`, `page auto`),
// and the tabs' own words (`page profiles`, `page rules`).
var PAGE_ALIASES = { overview: "home", profiles: "home", auto: "safety", rules: "safety" }

// The tabs, left to right.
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
  var f = pageKeyOrEmpty(from)
  // A rail page that `returns` (Test) goes back to the page that opened
  // it, and has no back link when the rail did.
  if (!isSubPage(k)) return pageEntry(k).returns === true && f !== "" && f !== k ? f : ""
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
  if (!isSubPage(k) && pageEntry(k).returns !== true) return { page: k, from: "" }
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

function num(value) { return Shared.num(value) }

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

// Returns a new staged set with `key` added. An empty set is aimed at
// `profile` (the active one); one that already holds edits keeps its
// target, so edits stay bound to the profile they were made on (OC-6):
// only a fork moves them (followFork).
function stage(staged, profile, key, value) {
  var keep = stagedCount(staged) > 0 && staged.profile
  var out = retarget(staged, keep ? "" : profile)
  out.changes[key] = value
  return out
}

// The staged set after the active profile changed from `previous` to
// `next` (OC-6). A live edit that forks a built-in into a copy ("custom",
// "custom-N") carries the stage to the fork, where the edits now live (the
// R22 case). A rule, a favourite or any other switch leaves it aimed where
// the edits were made; Apply sends them there. Offline ("") keeps it.
function followFork(staged, previous, next, st) {
  var out = retarget(staged, "")
  var prev = String(previous || ""), to = String(next || "")
  if (to === "" || stagedCount(out) === 0 || out.profile !== prev) return out
  var entry = profileEntry(st, prev)
  var builtin = Object.prototype.hasOwnProperty.call(PROFILE_LABELS, prev) || !!(entry && entry.builtin)
  if (builtin && isCopy(to)) out.profile = to
  return out
}

// The profile a staged set will be applied to when that is not the one
// running (its label), else "": the stage bar names it.
function stageTarget(st, staged) {
  if (!st || stagedCount(staged) === 0 || !staged.profile || staged.profile === st.active) return ""
  return plain(profileLabel(staged.profile))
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

// The `edit` request Apply sends: the staged keys go to the profile they
// were staged on (followFork moved them to a fork), else the active one.
function applyRequest(staged, active) {
  var s = retarget(staged, "")
  if (!s.profile) s.profile = String(active || "")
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
function plain(s) { return Shared.plain(s) }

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
// is pending. The label is neutralised: it names a user profile. `confirm`:
// nothing risky can be put back, so the window only waits to see the
// machine survive, then confirms (no Revert). `stays` names the limits that
// stay until reboot ("STAPM"), "" for none.
// One Keep window by name: its {profile, previous, kind}. The countdown
// ticking down is the same window; "" with nothing pending.
function pendingKey(st) {
  if (!st || !st.pending) return ""
  var p = st.pending
  return [String(p.profile || ""), String(p.previous || ""), String(p.kind || "keep")].join("\n")
}

// Keep from the panel (Enter, or a click on Keep) waits until the window
// has been on screen this long: the press that applied a change must not
// also keep it before anyone saw the machine survive it. `since` is when
// the window appeared (0: none on record), `now` the clock, both in ms.
var KEEP_GUARD_MS = 1000
function keepAllowed(since, now) {
  var a = Number(since), b = Number(now)
  return a > 0 && b - a >= KEEP_GUARD_MS
}

// ---- the bars' keyboard cursor ----------------------------------------------
//
// The cursor over the bars' buttons names one (`focus`: "clear", "keep",
// "revert", "discard", "apply"; "" for none), never a position: `keys`,
// the buttons shown, is rebuilt whenever a bar comes or goes, and an index
// into it would slide onto another button.

// The cursor after the buttons changed: where it was, or nowhere when its
// button went.
function barFocusAfter(focus, keys) {
  var f = String(focus || "")
  return f !== "" && keys && keys.indexOf(f) >= 0 ? f : ""
}

// ↑/↓: the next button that way; "" past either end (the cursor leaves
// the bars) or when `focus` is not shown.
function barFocusStep(focus, keys, d) {
  var i = keys ? keys.indexOf(String(focus || "")) : -1
  if (i < 0) return ""
  var n = i + (d < 0 ? -1 : 1)
  return n >= 0 && n < keys.length ? keys[n] : ""
}

// ←/→: the neighbour that way, staying on the end button.
function barFocusClamp(focus, keys, d) {
  var i = keys ? keys.indexOf(String(focus || "")) : -1
  if (i < 0) return ""
  return keys[Math.max(0, Math.min(keys.length - 1, i + (d < 0 ? -1 : 1)))]
}

function pendingInfo(st) {
  if (!st || !st.pending) return null
  var name = String(st.pending.profile || "")
  var ps = pendingStays(st)
  return { profile: name, label: plain(profileLabel(name)), remaining: pendingRemaining(st),
    confirm: ps.confirm, stays: limitNames(ps.stays) }
}

// The open window's {stays, confirm}. The daemon says both: pending.stays
// (needs_reboot names) and pending.kind ("keep" or "confirm"). An older
// daemon sends neither; its window always reverts, and what stays is worked
// out here.
function pendingStays(st) {
  if (!st || !st.pending) return { stays: [], confirm: false }
  if (Array.isArray(st.pending.stays)) return { stays: st.pending.stays.slice(), confirm: st.pending.kind === "confirm" }
  var p = profileEntry(st, String(st.pending.profile || ""))
  return { stays: p ? applyOutcome(st, p, String(st.pending.previous || "")).stays : [], confirm: false }
}

// What applying risky profile `p` over profile `previous` would leave:
// `stays`, the SMU limit keys Revert could not put back (not restorable, and
// not set by `previous`, whose own value Revert would send again);
// `confirm`, true when nothing risky would come back (the daemon's rule,
// src/daemon.rs apply_profile).
function applyOutcome(st, p, previous) {
  var prev = profileEntry(st, previous)
  var prevSmu = prev && prev.tune && prev.tune.smu ? prev.tune.smu : {}
  var stays = unrestorableLimits(st, p.tune).filter(function(k) { return num(prevSmu[k.substring(4)]) === null })
  if (stays.length === 0) return { stays: stays, confirm: false }
  var smu = p.tune.smu || {}
  var gpuW = p.tune.gpu ? p.tune.gpu.power_w : null
  var back = Shared.hasCo(p.tune)
    || (num(gpuW) !== null && isRisky("gpu.power_w", gpuW, st.gpu ? st.gpu.stock_power_w : null))
    || SMU_LIMIT_KEYS.some(function(f) { return num(smu[f]) !== null && stays.indexOf("smu." + f) < 0 })
  return { stays: stays, confirm: !back }
}

// "stays" for one limit named in `names`, "stay" for several.
function staysVerb(names) { return String(names).indexOf(", ") >= 0 ? "stay" : "stays" }

// The Keep/Revert bar's sentence for pendingInfo `info`; `compact` the
// short form. `t` is strings.t. Keys: pending.bar / pending.short (the
// countdown to a revert), .mixed (the same, and a limit that stays),
// .confirm / .confirm.many (nothing to revert: a countdown to the
// confirmation). %1 the profile, %2 seconds, %3 the limits that stay.
function pendingLine(info, compact, t) {
  if (!info) return ""
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k, fallback) { var s = String(tt(k)); return s === k ? fallback : s }
  var base = compact ? "pending.short" : "pending.bar"
  var verb = staysVerb(info.stays)
  var text = info.confirm
    ? w(base + ".confirm" + (verb === "stay" ? ".many" : ""), "%3 " + verb + (compact ? "" : " until reboot") + " · confirms in %2 s")
    : info.stays !== ""
    ? w(base + ".mixed", compact ? "Keep \"%1\"? %2 s · %3 stays" : "Keep \"%1\"? Reverts in %2 s; %3 stays until reboot · Enter keeps")
    : w(base, compact ? "Keep \"%1\"? %2 s" : "Keep \"%1\"? Reverts in %2 s · Enter keeps")
  return text.replace("%1", info.label).replace("%2", String(info.remaining)).replace("%3", info.stays)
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

// ---- Home: what a profile's tests say -------------------------------------
//
// The readers Home's list and status block share (homeProfiles, homeStatus,
// further down): a profile's recorded tests, whether it sets Curve
// Optimizer, and what its tests add up to.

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

// Shared Curve Optimizer & per-core test rules (lib/shared.js).
function setsCo(p) { return Shared.setsCo(p) }
function isPerCoreRun(r) { return Shared.isPerCoreRun(r) }
function perCoreResult(p) { return Shared.perCoreResult(p) }
function perCoreUntested(p) { return Shared.perCoreUntested(p) }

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

// A passed run shorter than this says little about a profile's margins
// (shared with lib/test.js SHORT_SECONDS via lib/shared.js).
var SHORT_TEST_SECONDS = Shared.SHORT_TEST_SECONDS
var TEST_KIND_WORDS = { cpu: "CPU", gpu: "GPU" }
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

// What a click on the row for `name` does: "none" for the active profile
// (applying it again changes nothing, and for a risky one would reopen
// Keep/Revert), "arm" for the first click of a two-click apply
// (armBeforeApply; `armed` is the row already waiting), else "apply".
function rowAction(st, name, armed) {
  if (!st || name === st.active) return "none"
  if (armBeforeApply(st, name) && armed !== name) return "arm"
  return "apply"
}

// Shared SMU power/current limit safety rules (lib/shared.js).
var SMU_LIMIT_KEYS = Shared.SMU_LIMIT_KEYS
function raisesSmuLimits(p) { return Shared.raisesSmuLimits(p) }
function stockUnreadable(st) { return Shared.stockUnreadable(st) }
function restorable(st, key) { return Shared.restorable(st, key) }
function unrestorableLimits(st, tune) { return Shared.unrestorableLimits(st, tune) }

// "STAPM, PPT fast": the names of SMU limit keys ("smu.stapm_w"), as the
// daemon's needs_reboot list is named (rebootLabel).
function limitNames(keys) {
  return (keys || []).map(function(k) { return rebootLabel(Shared.limitStem(k) || k) }).join(", ")
}

// Whether applying `name` from the Overview (or the bar's right click,
// barRightClick) needs a second click: the profile sets an SMU limit that
// only a reboot undoes (restorable is false for it: no stock value above
// 0, or already on needs_reboot), and it is not the active one already
// (applying the active profile again changes nothing).
function armBeforeApply(st, name) {
  var p = profileEntry(st, name)
  if (!p || p.name === st.active) return false
  return unrestorableLimits(st, p.tune).length > 0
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

// What an edit on a tuning page does to the active profile: a built-in is
// forked into "custom" by the first edit, so pages say so up front.
// Returns "" when edits land in the active profile itself.
function editNote(st) {
  var p = st ? profileEntry(st, activeProfile(st)) : null
  return p && p.builtin ? "edits save to custom" : ""
}

// The needs_reboot entries an earlier profile left behind: not the limits
// the active profile sets itself, which are in force because it asks.
function heldFromEarlier(st) {
  var list = st && st.smu && Array.isArray(st.smu.needs_reboot) ? st.smu.needs_reboot : []
  var p = st ? profileEntry(st, st.active) : null
  var smu = p && p.tune && p.tune.smu ? p.tune.smu : {}
  return list.filter(function(field) {
    return !SMU_LIMIT_KEYS.some(function(k) { return Shared.limitStem(k) === field && num(smu[k]) !== null })
  })
}

// "PPT fast, Temp limit": the limits still in force from an earlier
// profile because the stock values could not be read back, or "" when
// nothing is held. The panel says "Stock" otherwise, so this must show.
function heldUntilReboot(st) {
  return heldFromEarlier(st).map(rebootLabel).join(", ")
}

// A watchdog trip counts as news for a day; an older one is history.
var TRIP_RECENT_SECONDS = 86400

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

// ---- CPU chart (pages/Cpu.qml "Live", the Test page's trace) ----------------
// The same three-band anatomy as the GPU chart (lib/gpu.js chartSeries):
// clock, temperature, power, each on a pinned scale with its ceiling as a
// dashed, labelled line.

// The lines the CPU bands are measured against:
//   ceiling   the driver's top clock (cpuinfo_max_freq, "max 5273 MHz")
//   tctl      the Tctl limit in force: the profile's or the PM table's,
//             else the stock or AMD's spec value, else the part's Tjmax
//   ppt       the PPT (fast) limit in force, else stock/spec; null for
//             firmware without one (DYNO_NO_LIMIT_W); `pptSpec` when it is
//             AMD's spec figure, not one the SMU reported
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
  if (ppt !== null && ppt >= DYNO_NO_LIMIT_W) ppt = null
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
// Shared fan name formatter (lib/shared.js).
function fanName(f) { return Shared.fanName(f) }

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

// Shared with lib/fans.js PROFILE_NAMES via lib/shared.js.
var FAN_PROFILE_SHORT = Shared.FAN_PROFILE_SHORT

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
// `key` is the PM-table stem: fast, slow, stapm, tctl, tdc, edc. A limit
// that reads 0 is unknown (null), as the daemon treats it (src/smu.rs
// sends a stock value only when it is > 0): the 8500G's table reports
// STAPM as 0.
function positive(v) { var n = num(v); return n !== null && n > 0 ? n : null }
function limitRow(smu, key) {
  var b = LIMIT_BOUNDS[key] || [0, 100]
  var lim = smu && smu.limits ? smu.limits : null
  var stock = smu && smu.stock ? smu.stock : null
  return {
    value: lim ? positive(lim[key + "_limit"]) : null,
    stock: stock ? positive(stock[key + "_limit"]) : null,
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
  var lo = Math.max(b[0], Math.round(s * LIMIT_SPAN[0])), hi = Math.min(b[1], Math.round(s * LIMIT_SPAN[1]))
  // Firmware without a limit says ~1000 W: a quarter of that is past the
  // daemon's top, so it gives no scale either.
  return lo < hi ? [lo, hi] : [b[0], b[1]]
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
  var heldOwn = !staged && tuneV !== null && !restorable(st, key) && (applied !== null || listed)
  var pkg = (stem === "fast" || stem === "slow") && st && st.cpu && st.cpu.reading ? num(st.cpu.reading.package_w) : null
  // OC-8: a set limit the table (or the daemon's record, when the table
  // reads 0 or nothing) disagrees with: the request stays the figure and
  // the row says what is in force.
  var force = row.value !== null ? row.value : applied
  var inForce = tuneV !== null && !staged && !held && !heldOwn && force !== null && Math.abs(force - tuneV) >= 0.5 ? force : null
  return {
    value: shownLimit(stagedChanges, key, tuneV, live),
    inForce: inForce,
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

// A limit slider's reset link: {text, tip}. `set` is whether the profile
// sets the limit (limitView.set). A reset clears the key, which goes live
// at once; for a limit the daemon cannot put back (restorable is false)
// that would only drop it from the profile and leave it in the firmware,
// so there is no link, and the tail's tooltip says when it does come
// back. `words`: {reset: "Back to stock", afterReboot: "Back to stock
// after reboot"}.
function limitReset(st, key, set, words) {
  var w = words || {}
  if (!set) return { text: "", tip: "" }
  if (!restorable(st, key)) return { text: "", tip: String(w.afterReboot || "Back to stock after reboot") }
  return { text: String(w.reset || "Back to stock"), tip: "" }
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
  if (view && num(view.inForce) !== null && w.table) {
    out.tail = String(w.table).replace("%1", fmt(view.inForce, 0))
    out.kind = "table"
    out.changed = true
    return out
  }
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
//   only SMU power limits the daemon cannot put back (restorable is
//   false: no stock value above 0, or already held; no Keep or fallback
//   can put them back)             "after Apply: holds until reboot"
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
    if (limitKey && !restorable(st, key)) hold.push(name)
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
  scaling_min_freq: ["cpu.min_mhz"], scaling_max_freq: ["cpu.max_mhz", "cpu.max_mhz_dense"],
  // src/apply.rs names a failed sysfs write by its file (cpuidle's
  // "disable" as "cpuidle state"): CPU boost, SMT, the pstate mode, the
  // C-state cap, PCIe ASPM, and the GPU's clocks, power profile and limit.
  boost: ["cpu.boost"], control: ["cpu.smt"], status: ["cpu.pstate_mode"], "cpuidle state": ["cpu.idle_max"],
  policy: ["platform.aspm"], min_freq: ["gpu.min_mhz"], max_freq: ["gpu.max_mhz"], power_profile: ["gpu.power_profile"]
}

function errorRows(name) {
  var s = String(name).trim()
  var m = /^co\[(\d+)\]$/.exec(s)
  if (m) return ["smu.co_cores." + m[1]]
  if (/^power\d+_max$/.test(s)) return ["gpu.power_w"]
  if (/^power\d+_max_interval$/.test(s)) return ["gpu.power_window_ms"]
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

// After an Apply whose report lists failed writes: clear ONLY submitted,
// successful keys whose current staged value still strictly equals the
// submitted value. Concurrent edits (keys added while Apply was in flight or
// newer values for a submitted key) and failed keys remain staged for retry.
function keepFailedStaged(staged, errors, submitted) {
  var out = emptyStaged()
  if (!staged) return out
  out.profile = staged.profile || ""
  var errs = errors || {}
  var hasSubmitted = submitted !== undefined && submitted !== null
  for (var k in staged.changes || {}) {
    if (!hasSubmitted) {
      if (Object.prototype.hasOwnProperty.call(errs, k)) out.changes[k] = staged.changes[k]
      continue
    }
    var wasSubmitted = Object.prototype.hasOwnProperty.call(submitted, k)
    if (!wasSubmitted || Object.prototype.hasOwnProperty.call(errs, k) || staged.changes[k] !== submitted[k]) {
      out.changes[k] = staged.changes[k]
    }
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
  if (remaining >= 0) {
    var pi = pendingInfo(st)
    var head = (pi.confirm ? "CONFIRMS " : "KEEP ") + remaining + "s"
    return pi.stays !== "" ? head + " · " + pi.stays + " " + staysVerb(pi.stays) : head
  }
  // The held mark goes last, apart from the icon (it read as a second,
  // clipped icon when it touched it).
  var icon = profileIcon(st.active)
  var held = heldUntilReboot(st) !== "" ? " " + HELD_MARK : ""
  if (mode === "Icon") return icon + held
  if (mode === "Clocks") return icon + " " + ghz(cpuMhz(st)) + " · " + ghz(gpuMhz(st)) + held
  return icon + " C " + fmt(cpuTemp(st), 0, "°C") + " · G " + fmt(gpuTemp(st), 0, "°C") + held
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
  var pi = remaining >= 0 ? pendingInfo(st) : null
  if (pi) head += (pi.confirm ? " · confirms in " : " · keep within ") + remaining + " s"
  lines.push(plain(head))
  if (pi && pi.stays !== "") lines.push(pi.confirm ? pi.stays + " " + staysVerb(pi.stays) + " until reboot"
    : HELD_MARK + " " + pi.stays + " stays until reboot: Revert cannot put it back")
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

// What the bar's right click does with the next favourite: {action, name}.
// `action` is rowAction's ("none" for the active profile, "arm" when the
// profile needs a second click: the panel opens on Home with that row
// armed, "apply"), or "none" with no favourites.
function barRightClick(st, favourites) {
  var name = nextFavourite(favourites, st ? st.active : "")
  if (name === "") return { action: "none", name: "" }
  return { action: rowAction(st, name, ""), name: name }
}

function nextFavourite(csv, active) {
  var names = String(csv || "").split(",").map(function(s) { return s.trim() }).filter(function(s) { return s !== "" })
  if (names.length === 0) return ""
  var i = names.indexOf(active)
  return names[(i + 1) % names.length]
}

// The profile a fresh status names as running, "" without one (where an
// edit goes is Client.target).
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
// in-flight request or a request is attempted while disconnected. The
// offline hint already says it, so it is not an error to show in the footer.
var DISCONNECTED = Shared.DISCONNECTED
function createRequestRouter(hooks) { return Shared.createRequestRouter(hooks) }
function pickIpcCopy(copies, focused) { return Shared.pickIpcCopy(copies, focused) }
function pickIpcPageCopy(copies, focused, pageKey) { return Shared.pickIpcPageCopy(copies, focused, pageKey) }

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

// ---- Home: status first ------------------------------------------------------
//
// Home answers three questions in this order: what is running, does
// anything need me, and what the machine is doing; the profile list comes
// after them. homeStatus is the block at the top, homeMeters the four
// readings under it, homeProfiles the list.

// A tune as flat keys ("smu.fast_w": 120, "smu.co_cores.0": -25); unset
// values (null, "", an empty object) are left out, deeper objects (a fan
// curve set) compare as their JSON.
function flatTune(tune) {
  var out = {}
  if (!tune || typeof tune !== "object") return out
  var unset = function(v) { return v === null || v === undefined || v === "" }
  for (var g in tune) {
    var block = tune[g]
    if (!block || typeof block !== "object") continue
    for (var k in block) {
      var v = block[k]
      if (unset(v)) continue
      if (typeof v === "object") {
        if (Object.keys(v).length === 0) continue
        if (k === "co_cores") {
          for (var c in v) if (!unset(v[c]) && (num(v[c]) || 0) !== 0) out[g + "." + k + "." + c] = num(v[c])
        } else out[g + "." + k] = JSON.stringify(v)
      } else out[g + "." + k] = typeof v === "number" || typeof v === "boolean" ? v : String(v)
    }
  }
  // Curve Optimizer 0 is the same as unset.
  if (out["smu.co_all"] === 0) delete out["smu.co_all"]
  return out
}

// A flat key set back as a tune ({smu: {fast_w: 120, co_cores: {0: -25}}}).
function unflatTune(flat) {
  var t = {}
  for (var key in flat) {
    var parts = key.split(".")
    var g = parts[0], k = parts[1]
    if (!t[g]) t[g] = {}
    if (parts.length === 3) {
      if (!t[g][k]) t[g][k] = {}
      t[g][k][parts[2]] = flat[key]
    } else {
      var v = flat[key]
      t[g][k] = typeof v === "string" && (v.charAt(0) === "{" || v.charAt(0) === "[") ? JSON.parse(v) : v
    }
  }
  return t
}

// The built-in a profile is closest to, and how it differs:
// {name, count, added (a tune of what the profile sets that the built-in
// does not, or sets differently), removed (a tune of the built-in's
// settings it drops)}; null without built-ins.
function profileBase(st, p) {
  if (!p || !st || !Array.isArray(st.profiles)) return null
  var mine = flatTune(p.tune)
  var best = null
  st.profiles.forEach(function(b) {
    if (!b || !b.builtin || b.name === p.name) return
    var theirs = flatTune(b.tune)
    var added = {}, removed = {}
    for (var k in mine) if (theirs[k] !== mine[k]) added[k] = mine[k]
    for (var j in theirs) if (!(j in mine)) removed[j] = theirs[j]
    // Per-core Curve Optimizer offsets are one difference, however many cores.
    var groups = {}
    Object.keys(added).concat(Object.keys(removed)).forEach(function(key) {
      groups[key.indexOf("smu.co_cores.") === 0 ? "smu.co_cores" : key] = true
    })
    var count = Object.keys(groups).length
    if (best === null || count < best.count)
      best = { name: String(b.name), count: count, added: unflatTune(added), removed: unflatTune(removed) }
  })
  return best
}

// What a tune's settings are, in the list's words: profileSummaryParts
// with the two it words tersely spelled out ("CO −25 on 6 cores" when
// every core has the same offset, "idle ≤ C1").
function diffParts(tune) {
  var smu = tune && tune.smu ? tune.smu : {}
  var cores = smu.co_cores && typeof smu.co_cores === "object" ? Object.keys(smu.co_cores) : []
  var same = cores.length > 0 && cores.every(function(c) { return num(smu.co_cores[c]) === num(smu.co_cores[cores[0]]) })
  return profileSummaryParts({ tune: tune }).map(function(part) {
    if (same && /^CO on \d+ cores?$/.test(part))
      return "CO " + fmtCo(smu.co_cores[cores[0]]) + " on " + cores.length + (cores.length === 1 ? " core" : " cores")
    var idle = part.match(/^≤(C\d+\w*)$/)
    return idle ? "idle ≤ " + idle[1] : part
  })
}

// One of the owner's profiles in terms of the built-in it is closest to:
// {text, same, base}: "Max + C1 idle limit", "same as Max", "Stock + CO all
// −5", "Max without idle ≤ C1". Past PROFILE_BASE_MAX differences the
// comparison says nothing, and the text is what the profile does
// (profileEffect). `words` {same: "same as %1", more: "+%1 more", without:
// "%1 without %2", fewer: "%1 fewer"}.
var PROFILE_BASE_MAX = 6
function profileDescription(st, p, words) {
  var w = words || {}
  if (!p) return { text: "", same: false, base: "" }
  var plainEffect = { text: profileEffect(p).join(" · "), same: false, base: "" }
  if (p.builtin) return plainEffect
  var b = profileBase(st, p)
  if (!b || b.count > PROFILE_BASE_MAX) return plainEffect
  var label = homeLabel(b.name)
  if (b.count === 0) return { text: String(w.same || "same as %1").replace("%1", label), same: true, base: b.name }
  var parts = diffParts(b.added)
  var gone = diffParts(b.removed)
  if (parts.length === 0 && gone.length === 0) return plainEffect
  var more = function(list) {
    var shown = list.slice(0, 2).join(", ")
    return list.length > 2 ? shown + " " + String(w.more || "+%1 more").replace("%1", list.length - 2) : shown
  }
  if (parts.length === 0)
    return { text: String(w.without || "%1 without %2").replace("%1", label).replace("%2", more(gone)), same: false, base: b.name }
  return { text: label + " + " + more(parts.concat(gone.length ? [String(w.fewer || "%1 fewer").replace("%1", gone.length)] : [])), same: false, base: b.name }
}

// profileDescription's words from the panel's strings (`w(key, fallback)`).
function descWords(w) {
  return { same: w("home.desc.same", "same as %1"), more: w("home.desc.more", "+%1 more"),
    without: w("home.desc.without", "%1 without %2"), fewer: w("home.desc.fewer", "%1 fewer") }
}

// Whether a profile is one of the panel's own forks ("custom", "custom-2"):
// made by editing a built-in, never named by the owner.
function isCopy(name) {
  return /^custom(-\d+)?$/.test(String(name || ""))
}

// A profile's state words on Home's list, [{text, kind}] (kind "active"
// accent, "fault" urgent, "todo" the attention tone, "" dim), one
// vocabulary for every row:
//   running                 the active profile
//   crashed once / 3×       the machine went down while it ran
//   failed test             a recorded stability test failed
//   not tested              it changes voltage or power limits and has no
//                           passed test
//   per-core test not run   it sets Curve Optimizer and only an all-core
//                           run passed
//   tested 2 min            its longest passed run
//   duplicate               the same settings as a built-in
// A safe profile carries none of the test words.
function homeRowState(p, on, same, t) {
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k, fallback) { var s = String(tt(k)); return s === k ? fallback : s }
  if (on) return [{ text: w("home.state.running", "running"), kind: "active" }]
  var out = []
  var crashes = num(p.crashes) || 0
  var test = profileTestState(p)
  if (crashes > 0)
    out.push({ text: crashes === 1 ? w("home.state.crashed.once", "crashed once")
      : w("home.state.crashed.many", "crashed %1×").replace("%1", crashes), kind: "fault" })
  else if (test && test.state === "fail") out.push({ text: w("home.state.failed", "failed test"), kind: "fault" })
  else if (same) out.push({ text: w("home.state.duplicate", "duplicate"), kind: "" })
  else if (p.risky) {
    if (!test || test.state === "untested") out.push({ text: w("home.state.untested", "not tested"), kind: "todo" })
    else if (test.state === "partial") out.push({ text: w("home.state.percore", "per-core test not run"), kind: "todo" })
    else {
      var d = fmtDuration(test.seconds)
      out.push({ text: w("home.state.tested", "tested") + (d !== "" ? " " + d : ""), kind: "" })
    }
  }
  return out
}

// What a built-in does, in a word or two under its name on the strip:
// "untouched", "low power", "everyday", "full speed", "up to 120 W".
function builtinSub(p, t) {
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k, fallback) { var s = String(tt(k)); return s === k ? fallback : s }
  if (!p) return ""
  if (p.name === "stock") return w("home.cell.stock", "untouched")
  if (p.name === "balanced") return w("home.cell.balanced", "everyday")
  var first = profileEffect(p)[0] || ""
  var ppt = first.match(/^PPT (\d+(?:\.\d+)?) W$/)
  if (ppt) return w("home.cell.ppt", "up to %1 W").replace("%1", ppt[1])
  return first === "factory defaults" ? w("home.cell.stock", "untouched") : first
}

// Home's profile list: {builtins, mine, copies, copiesNote, duplicates}.
//   builtins    the strip's cells, the daemon's order: {name, label, on,
//               risky, arms, tip}; what it does in a word or two
//               (builtinSub) heads its tooltip
//   mine        the owner's named profiles as rows, and any fork that is
//               active (the running profile is never folded away)
//   copies      the panel's forks ("custom", "custom-N") when there are
//               COPIES_GROUP_MIN or more of them not running: one folded
//               line on Home; fewer stay in `mine`
//   copiesNote  the folded line's words when there is something to say:
//               "2 same as a built-in · 1 crashed" (else "")
//   duplicates  the names of copies that set exactly what a built-in does
//               and are not running: safe to delete in one go
// A row: {name, label, on, risky, effect (profileDescription), same, state
// (homeRowState), arms (a two-click apply), stays (the limits only a
// reboot undoes: "STAPM", for the armed note), tip, copy}.
// What applying risky profile `p` (not the active one) brings, for its
// tooltip: the Keep window, the wait of a batch with nothing to revert, or,
// once kept, no window at all. `stays` names its unrestorable limits.
function rowCaveat(st, p, stays, secs, t) {
  var w = function(k, fallback) { var s = String(t(k)); return s === k ? fallback : s }
  var held = stays !== "" ? w("home.row.held", "%1 stays until reboot").replace("%1", stays) : ""
  if (p.confirmed) return held
  var out = applyOutcome(st, p, st.active)
  if (out.confirm) return pendingLine({ confirm: true, stays: limitNames(out.stays), remaining: secs }, false, t)
  return [w("home.row.keep", "%1 s to keep or revert").replace("%1", secs), held]
    .filter(function(s) { return s !== "" }).join(" · ")
}

var COPIES_GROUP_MIN = 3
function homeProfiles(st, t) {
  var out = { builtins: [], mine: [], copies: [], copiesNote: "", duplicates: [] }
  if (!st || !Array.isArray(st.profiles)) return out
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k, fallback) { var s = String(tt(k)); return s === k ? fallback : s }
  var words = descWords(w)
  var secs = num(st.confirm_seconds) || 20
  var folded = []
  st.profiles.forEach(function(p) {
    if (!p) return
    var on = p.name === st.active
    var arms = armBeforeApply(st, p.name)
    var stays = limitNames(unrestorableLimits(st, p.tune))
    var caveat = !p.risky || on ? "" : rowCaveat(st, p, stays, secs, tt)
    var tipLines = function(lead) {
      return [lead || "", caveat, profileSummary(p), arms ? w("profiles.armed.tip", "") : ""]
        .filter(function(s) { return s !== "" }).join("\n")
    }
    if (p.builtin) {
      var sub = builtinSub(p, tt)
      out.builtins.push({ name: p.name, label: homeLabel(p.name), on: on, risky: !!p.risky,
        arms: arms, stays: stays, tip: tipLines(sub.charAt(0).toUpperCase() + sub.slice(1)) })
      return
    }
    var desc = profileDescription(st, p, words)
    var row = { name: p.name, label: homeLabel(p.name), on: on, risky: !!p.risky, effect: desc.text, same: desc.same,
      state: homeRowState(p, on, desc.same, tt), arms: arms, stays: stays, tip: tipLines(), copy: isCopy(p.name),
      crashes: num(p.crashes) || 0 }
    if (row.copy && !on) folded.push(row)
    else out.mine.push(row)
  })
  if (folded.length >= COPIES_GROUP_MIN) {
    out.copies = folded
    var dup = folded.filter(function(r) { return r.same })
    var crashed = folded.filter(function(r) { return r.crashes > 0 })
    out.duplicates = dup.map(function(r) { return r.name })
    var note = []
    if (dup.length) note.push(w("home.copies.same", "%1 same as a built-in").replace("%1", dup.length))
    if (crashed.length) note.push(w("home.copies.crashed", "%1 crashed").replace("%1", crashed.length))
    out.copiesNote = note.join(" · ")
  } else out.mine = out.mine.concat(folded)
  return out
}

// Home's status block: what is running and what needs the owner.
//   eyebrow   "Trying out" during a Keep/Revert window, else ""
//   name      the active profile's label; `risky` puts the overclock mark
//             by it
//   sub       what it does (profileDescription), "· applies at boot" when
//             it is the boot profile; during the Keep window "Reverts in
//             7 s unless you keep it"
//   pending   null, or {remaining, frac (0..1 of the window left)}
//   items     what needs attention, failures first:
//             {key, tone: "fail" | "todo", icon: "cross" | "ring" | "reboot",
//              title, detail, action: {label, kind: "test" | "memtest" |
//              "door", door}}
//               errors    the kernel reported machine checks or GPU resets
//               trip      the watchdog stepped in during the last day
//               crashed   the machine went down under the active profile
//               test      the active profile's test failed, or is missing
//               held      CPU limits from an earlier profile stay until
//                         reboot (with the value when the daemon knows it)
//               memory    the memory test failed, is partial or missing
//               watchdog  the watchdog is off
//   ok        what is fine, one dim line: "Watchdog on, never tripped · no
//             hardware errors · memory passed" (and the automation while it
//             is on). The block shows it only when `items` is empty.
// `mem` is lib/test.js memVerdict(st). null without a status.
function homeStatus(st, t, tn, mem) {
  if (!st) return null
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k, fallback) { var s = String(tt(k)); return s === k ? fallback : s }
  var count = function(k, n, one, other) {
    var s = typeof tn === "function" ? String(tn(k, n)) : k
    return (s === k || s === "" ? (n === 1 ? one : other) : s).replace("%1", n)
  }
  var p = profileEntry(st, st.active)
  var label = p ? homeLabel(p.name) : plain(st.active || "")
  var out = { eyebrow: "", name: label, risky: !!(p && p.risky), sub: "", pending: null, items: [], ok: "" }

  var rem = pendingRemaining(st)
  var trying = rem >= 0 && String(st.pending.profile || "") === String(st.active)
  if (trying) {
    out.eyebrow = w("home.status.trying", "Trying out")
    var pi = pendingInfo(st)
    out.pending = { remaining: rem, frac: pendingFraction(st) }
    out.sub = pi.confirm ? pendingLine(pi, false, tt)
      : w("home.status.reverts", "Reverts in %1 s unless you keep it").replace("%1", rem)
        + (pi.stays !== "" ? " · " + w("home.status.reverts.stays", "%1 stays until reboot").replace("%1", pi.stays) : "")
  } else if (p) {
    // A built-in in the strip's words ("everyday"), then its fan curve.
    var curve = fanEffect(p.tune ? p.tune.fans : null, label)
    var sub = p.builtin ? [builtinSub(p, tt), curve] : [profileDescription(st, p, descWords(w)).text]
    if (st.boot_apply && String(st.base || "") === String(p.name)) sub.push(w("home.status.boot", "applies at boot"))
    out.sub = sub.filter(function(s) { return s !== "" }).join(" · ")
  }

  var item = function(key, tone, icon, title, detail, action) {
    out.items.push({ key: key, tone: tone, icon: icon, title: title, detail: detail, action: action })
  }
  var door = function(page, text) { return { label: text, kind: "door", door: page } }
  var safetyDoor = door("safety", w("home.status.go.safety", "Safety"))

  // The kernel's error counts since the daemon started.
  var h = st.health && typeof st.health === "object" ? st.health : null
  var mce = h ? num(h.mce) || 0 : 0, hangs = h ? num(h.gpu_hangs) || 0 : 0
  if (mce > 0 || hangs > 0) {
    var errs = []
    if (mce > 0) errs.push(count("home.status.mce", mce, "%1 machine check", "%1 machine checks"))
    if (hangs > 0) errs.push(count("home.status.hangs", hangs, "%1 GPU reset", "%1 GPU resets"))
    item("errors", "fail", "cross", errs.join(" · "), w("home.status.errors.detail", "Hardware errors since boot"), safetyDoor)
  }

  // The watchdog: a trip in the last day, or switched off.
  var wd = st.watchdog && typeof st.watchdog === "object" ? st.watchdog : null
  var trip = wd && wd.last_trip && typeof wd.last_trip === "object" ? wd.last_trip : null
  var tripAge = trip && num(trip.time) !== null && num(st.time) !== null ? num(st.time) - num(trip.time) : null
  var tripAgo = trip ? ago(trip.time, st.time) : ""
  if (trip && tripAge !== null && tripAge < TRIP_RECENT_SECONDS) {
    var from = trip.from ? homeLabel(trip.from) : "", to = trip.to ? homeLabel(trip.to) : ""
    item("trip", "fail", "cross", w("home.status.trip", "Watchdog stepped in %1").replace("%1", tripAgo),
      from !== "" && to !== "" ? w("home.status.trip.detail", "Switched from %1 to %2").replace("%1", from).replace("%2", to) : "",
      safetyDoor)
  }

  // The active profile: a crash, then its test.
  var testAction = { label: w("home.status.go.test", "Run test"), kind: "test", door: "test" }
  if (p) {
    var crashes = num(p.crashes) || 0
    if (crashes > 0)
      item("crashed", "fail", "cross",
        (crashes === 1 ? w("home.status.crashed.once", "%1 crashed once") : w("home.status.crashed.many", "%1 crashed %2×").replace("%2", crashes)).replace("%1", label),
        w("home.status.crashed.detail", "The machine went down while it was running"), testAction)
    var s = profileTestState(p)
    if (s && s.state === "fail") {
      var f = s.failed
      var kind = setsCo(p) && f.kind === "cpu" ? (f.perCore ? "per-core" : "all-core") : TEST_KIND_WORDS[f.kind]
      item("test", "fail", "cross", w("home.status.test.failed", "%1 failed its %2 test").replace("%1", label).replace("%2", kind),
        f.time !== null ? ago(f.time, st.time) : "", testAction)
    } else if (s && s.state === "partial") {
      var passed = profileTests(p).filter(function(x) { return x.kind === "cpu" && x.passed && !x.perCore })[0]
      var d = passed ? fmtDuration(passed.seconds) : ""
      item("test", "todo", "ring", w("home.status.test.percore", "Per-core test not run"),
        (d !== "" ? w("home.status.test.percore.detail", "The %1 all-core pass does not prove the offset").replace("%1", d)
          : w("home.status.test.percore.bare", "An all-core pass does not prove the offset")), testAction)
    } else if (s && s.state === "untested") {
      item("test", "todo", "ring", w("home.status.test.none", "%1 has no stability test").replace("%1", label),
        w("home.status.test.none.detail", "It changes voltage or power limits"), testAction)
    }
  }

  // Limits an earlier profile left in the firmware.
  var heldList = heldFromEarlier(st)
  if (heldList.length > 0) {
    var applied = st.smu && st.smu.applied && typeof st.smu.applied === "object" ? st.smu.applied : {}
    var watts = null
    var heldStems = ["fast", "slow", "stapm"]
    for (var hs = 0; hs < heldStems.length && watts === null; hs++)
      if (heldList.indexOf(heldStems[hs]) >= 0) watts = num(applied[heldStems[hs] + "_w"])
    item("held", "todo", "reboot",
      watts !== null ? w("home.status.held.watts", "CPU power limit still %1 W").replace("%1", watts)
        : w("home.status.held", "CPU limits left by an earlier profile"),
      w("home.status.held.detail", "Back to stock when you reboot"),
      door("cpu", w("home.status.go.cpu", "CPU")))
  }

  // The memory's own test.
  var m = mem && typeof mem === "object" ? mem : { state: "", mts: null, record: null }
  var mts = num(m.mts)
  var at = mts !== null ? w("home.status.mem.at", "at %1 MT/s").replace("%1", mts) : ""
  var memAction = { label: w("home.status.go.memtest", "Test"), kind: "memtest", door: "test" }
  if (m.state === "fail") {
    var r = m.record && typeof m.record === "object" ? m.record : null
    item("memory", "fail", "cross", w("home.status.mem.failed", "Memory test failed"),
      [at, r ? ago(r.time, st.time) : ""].filter(function(x) { return x !== "" }).join(" · "), memAction)
  } else if (m.state === "partial") {
    var rec = m.record && typeof m.record === "object" ? m.record : null
    var cov = rec && num(rec.mib) !== null && num(rec.total_mib) !== null
      ? w("home.status.mem.coverage", "%1 of %2 GiB covered").replace("%1", gib(rec.mib)).replace("%2", gib(rec.total_mib)) : at
    item("memory", "todo", "ring", w("home.status.mem.partial", "Memory only partly tested"), cov, memAction)
  } else if (m.state !== "pass") {
    item("memory", "todo", "ring", w("home.status.mem.none", "Memory not tested"), at, memAction)
  }

  if (wd && !wd.enabled)
    item("watchdog", "todo", "ring", w("home.status.wd.off", "Watchdog is off"),
      w("home.status.wd.off.detail", "Nothing steps in if a profile runs too hot"), safetyDoor)

  // Failures before to-dos, each in the order found.
  var fails = out.items.filter(function(i) { return i.tone === "fail" })
  var todos = out.items.filter(function(i) { return i.tone !== "fail" })
  out.items = fails.concat(todos)

  // What is fine.
  var ok = []
  if (wd && wd.enabled)
    ok.push(trip && tripAgo !== "" ? w("home.status.ok.wd.tripped", "Watchdog on, last tripped %1").replace("%1", tripAgo)
      : w("home.status.ok.wd", "Watchdog on, never tripped"))
  if (h && mce === 0 && hangs === 0) ok.push(w("home.status.ok.errors", "no hardware errors"))
  if (m.state === "pass") ok.push(w("home.status.ok.mem", "memory passed"))
  if (st.auto_switch) ok.push(homeAutomation(st, t, tn))
  out.ok = ok.join(" · ")
  return out
}

// Home's four meters, each a reading against its own limit:
// [{key, label, door, figure, unit, frac (0..1 of the limit; null without
// one), cap (what the bar's end is: "limit 95", "trip 90", "43 % of
// full", "39 % of 15.2 GiB used"), detail (the rest of the reading), hot
// (at 90 % of the limit or past it), tip}]. The page draws the label, the
// figure and the bar; cap, detail and tip are the meter's hover text.
//   cpu     temperature against the Tctl limit in force; under it the
//           package power and each core type's clock, named
//   gpu     temperature against the watchdog's trip; the board power, the
//           memory's temperature (VRAM) and the clock
//   fans    the CPU fan's speed against full speed; the curve running and
//           how many other fans turn
//   memory  RAM used of the total; the DIMM speed
// `fanCurve` is the Fans page's name for the preset in force (homeFans).
function homeMeters(st, t, fanCurve) {
  var tt = typeof t === "function" ? t : function(k) { return k }
  var w = function(k, fallback) { var s = String(tt(k)); return s === k ? fallback : s }
  var join = function(list) { return list.filter(function(s) { return s !== "" && s !== null }).join(" · ") }
  var share = function(v, top) {
    var a = num(v), b = num(top)
    return a === null || b === null || b <= 0 ? null : Math.max(0, Math.min(1, a / b))
  }
  var out = []

  var c = reading(st, "cpu")
  var tctl = st ? cpuChartRefs(st, null).tctl : null
  var temp = c ? num(c.temp) : null
  var tiers = cpuTierClocks(st).map(function(part) { return part[0] })
  var clocks = ""
  if (tiers.length) {
    // "Zen 4", "4601", "·", "Zen 4c", "3680", "MHz" → "Zen 4 4601 · Zen 4c 3680 MHz"
    clocks = tiers.join(" ")
  } else if (c && num(c.mhz_max) !== null) clocks = fmt(c.mhz_max, 0) + " MHz"
  out.push({ key: "cpu", label: w("home.cpu", "CPU"), door: "cpu",
    figure: temp === null ? "—" : fmt(temp, 0), unit: temp === null ? "" : "°C",
    frac: share(temp, tctl), cap: tctl !== null ? w("home.meter.limit", "limit %1").replace("%1", fmt(tctl, 0)) : "",
    detail: join([c && num(c.package_w) !== null ? fmt(c.package_w, 0) + " W" : "", clocks]),
    hot: temp !== null && tctl !== null && temp >= tctl * 0.9, tip: tilePeaks(st, "cpu").tip })

  var g = st && st.gpu ? st.gpu : null
  var gr = g ? g.reading : null
  var gtemp = gr ? num(gr.temp) : null
  var trip = st && st.watchdog && typeof st.watchdog === "object" ? num(st.watchdog.gpu_max_c) : null
  if (trip !== null && trip <= 0) trip = null
  var mhz = gr ? num(gr.act_mhz) : null
  var vram = gr ? num(gr.vram_temp) : null
  out.push({ key: "gpu", label: w("home.gpu", "GPU"), door: "gpu",
    figure: gtemp === null ? "—" : fmt(gtemp, 0), unit: gtemp === null ? "" : "°C",
    frac: share(gtemp, trip), cap: trip !== null ? w("home.meter.trip", "trip %1").replace("%1", fmt(trip, 0)) : "",
    detail: join([gr && num(gr.power_w) !== null ? fmt(gr.power_w, 0) + " W" : "",
      vram !== null ? w("home.meter.vram", "VRAM %1 °C").replace("%1", fmt(vram, 0)) : "",
      mhz === 0 ? w("home.meter.idle", "clock idle") : mhz !== null ? fmt(mhz, 0) + " MHz" : ""]),
    hot: gtemp !== null && trip !== null && gtemp >= trip * 0.9,
    tip: join([g && g.name ? plain(g.name) : ""]) + (tilePeaks(st, "gpu").tip ? "\n" + tilePeaks(st, "gpu").tip : "") })

  var fans = homeFans(st, fanCurve)
  var f = st ? st.fans : null
  var list = f && f.available && Array.isArray(f.fans) ? f.fans.filter(function(x) { return num(x.rpm) !== null }) : []
  var cpuFan = list.filter(function(x) { return x.role === "cpu" })[0] || null
  var others = list.filter(function(x) { return x !== cpuFan && num(x.rpm) > 0 }).length
  var pct = cpuFan ? num(cpuFan.percent) : null
  out.push({ key: "fans", label: w("home.fans", "CPU fan"), door: "fans",
    figure: fans.figure, unit: fans.unit,
    frac: pct !== null ? Math.max(0, Math.min(1, pct / 100)) : null,
    cap: pct !== null ? w("home.meter.full", "%1 % of full").replace("%1", fmt(pct, 0)) : "",
    detail: join([fans.detail.map(function(d) { return Array.isArray(d) ? String(d[0]) : String(d) }).join(" ").trim(),
      others > 0 ? (others === 1 ? w("home.meter.fans.one", "1 other fan") : w("home.meter.fans.many", "%1 other fans").replace("%1", others)) : ""]),
    hot: false, tip: fans.tip })

  var mr = reading(st, "mem")
  var used = mr ? num(mr.used_mib) : null, total = mr ? num(mr.total_mib) : null
  var mfrac = share(used, total)
  var mts = st && st.mem && typeof st.mem === "object" ? num(st.mem.mts) : null
  out.push({ key: "memory", label: w("home.memory", "Memory"), door: "memory",
    figure: used === null ? "—" : gib(used), unit: used === null ? "" : "GiB",
    frac: mfrac, cap: mfrac !== null ? w("home.meter.used", "%1 % of %2 GiB used").replace("%1", Math.round(mfrac * 100)).replace("%2", gib(total)) : "",
    detail: mts !== null ? mts + " MT/s" : "", hot: false, tip: "" })
  return out
}

// ---- Phosphor: the glance and the bar strip ---------------------------------
//
// The panel opens on a glance (lib/qathode Glance): the running profile in
// block letters, then at most three attention rows, worst first. Home's
// status items (homeStatus) are its rows, each with a level:
//   fault   something broke: hardware errors, a watchdog trip, a crash, a
//           failed test (homeStatus tone "fail")
//   warn    needs a look soon: limits an earlier profile left until reboot,
//           the watchdog switched off
//   note    worth knowing, nothing to do now: a test not run, memory only
//           partly tested. Notes never colour the bar.
var GLANCE_WARN = { held: true, watchdog: true }

function glanceLevelOf(item) {
  if (!item) return "note"
  if (item.tone === "fail") return "fault"
  return GLANCE_WARN[item.key] ? "warn" : "note"
}

// {headline, name, sub, alerts: [{key, level, text, action}], alarm, calm}:
// `alarm` when any row is a fault, `calm` the "what is fine" line for when
// there are no rows. The headline here assumes 12 letters; the panel cuts
// `name` to its own width with headline().
function glanceView(st, t, tn, mem) {
  var hs = homeStatus(st, t, tn, mem)
  if (!hs) return { headline: "", name: "", sub: "", alerts: [], alarm: false, calm: "" }
  var rank = { fault: 0, warn: 1, note: 2 }
  var alerts = hs.items.map(function(it, i) {
    return { key: it.key, level: glanceLevelOf(it), text: it.detail ? it.title + " · " + it.detail : it.title,
      action: it.action || null, order: i }
  })
  alerts.sort(function(a, b) { return rank[a.level] - rank[b.level] || a.order - b.order })
  return {
    headline: headline(hs.name, 12), name: hs.name, sub: hs.sub, alerts: alerts,
    alarm: alerts.some(function(a) { return a.level === "fault" }), calm: hs.ok
  }
}

// The bar's level for glance rows: "fault", "warn" or "" (notes never
// colour the bar), as qathode nav.js barLevel.
function glanceLevel(alerts) {
  var list = alerts || []
  if (list.some(function(a) { return a && a.level === "fault" })) return "fault"
  if (list.some(function(a) { return a && a.level === "warn" })) return "warn"
  return ""
}

// What the block font can draw (the kit's letters plus lib/blockfont.js).
var HEADLINE_CHARS = /[A-Z0-9 \/.\-]/

// A profile name as a block headline of at most `maxChars` letters: upper
// case, characters the font has no glyph for dropped, and a name too long
// cut with a "." in its last cell.
function headline(name, maxChars) {
  var n = Math.floor(num(maxChars) || 0)
  if (n <= 0) return ""
  var s = Array.from(String(name || "").toUpperCase()).filter(function(c) { return HEADLINE_CHARS.test(c) }).join("")
  s = s.replace(/\s+/g, " ").trim()
  if (s.length <= n) return s
  return s.substring(0, n - 1).replace(/[ .\-]+$/, "") + "."
}

// The bar widget's strip (lib/qathode BarStrip): {value, state, working,
// alarm}. The lit share is the CPU temperature against the limit in force
// (Home's CPU meter); the state is the worst of the daemon's alert and
// the glance's rows (`level`, from glanceLevel), a Keep window, and a hot
// CPU; it sweeps while a stress test or the Curve Optimizer search runs.
// The label turns fault (alarm) with no daemon or a daemon alert.
function barStrip(st, alive, level) {
  if (!st || !alive) return { value: 0, state: "fault", working: false, alarm: true }
  var m = homeMeters(st, null, "").filter(function(x) { return x.key === "cpu" })[0]
  var value = m && num(m.frac) !== null ? m.frac : 0
  var alert = !!st.alert
  var state = alert || level === "fault" ? "fault"
    : level === "warn" || !!st.pending || (m && m.hot) ? "warn" : ""
  var working = !!(st.stress && typeof st.stress === "object")
    || !!(st.optimize && typeof st.optimize === "object" && st.optimize.state === "running")
  return { value: value, state: state, working: working, alarm: alert }
}

// The glance's side caption: "C 49° · G 60°" (no GPU reading: "C 49°").
function glanceTemps(st) {
  if (!st) return ""
  var c = num(cpuTemp(st)), g = num(gpuTemp(st))
  var parts = []
  if (c !== null) parts.push("C " + Math.round(c) + "°")
  if (g !== null) parts.push("G " + Math.round(g) + "°")
  return parts.join(" · ")
}

var DYNO_BLOCKS = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]
// The package power limit the trace is read against: the lowest STAPM/PPT
// the panel set (smu.applied), else the lowest the firmware reports, but
// only a real one (firmware without a limit reads 0 or ~1000 W). null for
// none.
var DYNO_NO_LIMIT_W = 500
function dynoLimit(st) {
  var smu = st && st.smu ? st.smu : null
  if (!smu) return null
  var low = function(list) {
    var out = null
    list.forEach(function(v) {
      var n = num(v)
      if (n !== null && n > 0 && n < DYNO_NO_LIMIT_W && (out === null || n < out)) out = n
    })
    return out
  }
  var a = smu.applied || {}
  var set = low([a.stapm_w, a.slow_w, a.fast_w])
  if (set !== null) return set
  var l = smu.limits || {}
  return low([l.stapm_limit, l.slow_limit, l.fast_limit])
}

// The dyno trace under the headline: CPU package power over the pushed
// history (status.history cpu_w, one sample a second), at most `columns`
// samples, each an eighth block (▁ … █); nulls are dropped. `head` is the
// newest sample (drawn lit), `trace` the ones before it, `watts` the
// newest reading, `limit` the ceiling (dynoLimit) or null. Scaled to the power limit in
// force (dynoLimit), so the trace shows the headroom; a sample over it,
// or no limit at all, scales to the window's peak instead.
function dynoTrace(st, columns) {
  var n = Math.floor(num(columns) || 0)
  var none = { trace: "", head: "", watts: "", peak: 0, limit: null }
  if (!st || n <= 0) return none
  var all = series(st, "cpu_w").filter(function(v) { return isFinite(v) })
  var r = reading(st, "cpu")
  var now = r ? num(r.package_w) : null
  if (all.length === 0 && now === null) return none
  var list = all.slice(-n)
  var limit = dynoLimit(st)
  var peak = Math.max(limit !== null ? limit : 10, Math.max.apply(null, list.length ? list : [0]), now !== null ? now : 0)
  var glyph = function(v) { return DYNO_BLOCKS[Math.max(0, Math.min(7, Math.round(v / peak * 8) - 1))] }
  var marks = list.map(glyph)
  var head = marks.length ? marks.pop() : ""
  return { trace: marks.join(""), head: head, watts: now !== null ? fmt(now, 0, " W") : "", peak: peak, limit: limit }
}

if (typeof module !== "undefined") {
  module.exports = {
    pendingKey: pendingKey, KEEP_GUARD_MS: KEEP_GUARD_MS, keepAllowed: keepAllowed,
    barFocusAfter: barFocusAfter, barFocusStep: barFocusStep, barFocusClamp: barFocusClamp,
    pendingFraction: pendingFraction, OCD_START: OCD_START, FAND_START: FAND_START, mergeKeyErrors: mergeKeyErrors, keepFailedStaged: keepFailedStaged,
    RISKY_PREFIXES: RISKY_PREFIXES, RETRY_MS: RETRY_MS, PAGES: PAGES, pageIndex: pageIndex, pageSource: pageSource,
    PAGE_ALIASES: PAGE_ALIASES, RAIL: RAIL, pageKey: pageKey, pageKeyOrEmpty: pageKeyOrEmpty, pageEntry: pageEntry,
    isRailPage: isRailPage, isSubPage: isSubPage, railIndex: railIndex, backTarget: backTarget, railKey: railKey,
    railStep: railStep, navigate: navigate,
    clears: clears, num: num, sliderNote: sliderNote, rowReadout: rowReadout, stageBarView: stageBarView, stageInPage: stageInPage, STAGE_IN_PAGE: STAGE_IN_PAGE, cpuStrips: cpuStrips, isRisky: isRisky, emptyStaged: emptyStaged, stage: stage, stagedCount: stagedCount,
    stagedLabel: stagedLabel, stagedSummary: stagedSummary,
    splitEdit: splitEdit, plain: plain, fmt: fmt, ghz: ghz, gib: gib, suggestCo: suggestCo,
    profileIcon: profileIcon, profileLabel: profileLabel, profileEntry: profileEntry, 
    homeLabel: homeLabel, homeAutomation: homeAutomation, profileEffect: profileEffect,
    TRIP_RECENT_SECONDS: TRIP_RECENT_SECONDS, daemonMessage: daemonMessage, series: series, 
    homeFans: homeFans, fanList: fanList, fanCurveState: fanCurveState, fanEffect: fanEffect, hasOwnFanCurves: hasOwnFanCurves, runsOwnFanCurves: runsOwnFanCurves, historySpan: historySpan, offlineHint: offlineHint, pendingRemaining: pendingRemaining, pendingInfo: pendingInfo,
    rowAction: rowAction, ago: ago, tilePeaks: tilePeaks,
    barLabel: barLabel, tooltip: tooltip, nextFavourite: nextFavourite, reconnect: reconnect,
    takeLive: takeLive, activeProfile: activeProfile, DISCONNECTED: DISCONNECTED, requestError: requestError,
    addInflight: addInflight, clearInflight: clearInflight, settleInflight: settleInflight, tuneValue: tuneValue,
    unstage: unstage, retarget: retarget, followFork: followFork, stageTarget: stageTarget, applyRequest: applyRequest,
    glanceView: glanceView, glanceTemps: glanceTemps, dynoTrace: dynoTrace, dynoLimit: dynoLimit, glanceLevel: glanceLevel, glanceLevelOf: glanceLevelOf, headline: headline, barStrip: barStrip, LIMIT_BOUNDS: LIMIT_BOUNDS, limitRow: limitRow, shownLimit: shownLimit, stagedHas: stagedHas,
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
    restorable: restorable, unrestorableLimits: unrestorableLimits, limitNames: limitNames, limitReset: limitReset,
    pendingStays: pendingStays, pendingLine: pendingLine, barRightClick: barRightClick,
    cpuChartRefs: cpuChartRefs, cpuChartSeries: cpuChartSeries, CPU_CHART_RATIO: CPU_CHART_RATIO,
    coreClockShare: coreClockShare, coreGroups: coreGroups,
    profileTests: profileTests, tileVerdict: tileVerdict, profileTestState: profileTestState, 
    flatTune: flatTune, profileBase: profileBase, profileDescription: profileDescription, isCopy: isCopy, homeRowState: homeRowState,
    builtinSub: builtinSub, homeProfiles: homeProfiles, homeStatus: homeStatus, homeMeters: homeMeters, COPIES_GROUP_MIN: COPIES_GROUP_MIN,
    readout: readout, cpuTierClocks: cpuTierClocks, setsCo: setsCo, isPerCoreRun: isPerCoreRun, perCoreResult: perCoreResult, perCoreUntested: perCoreUntested, profileSummaryParts: profileSummaryParts, lastSample: lastSample,
    SHORT_TEST_SECONDS: SHORT_TEST_SECONDS, FAN_PROFILE_SHORT: FAN_PROFILE_SHORT,
    createRequestRouter: createRequestRouter,
    pickIpcCopy: pickIpcCopy, pickIpcPageCopy: pickIpcPageCopy
  }
}
