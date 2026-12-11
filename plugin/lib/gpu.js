.pragma library
// Pure helpers for the GPU page. No QML types here so tests/gpu.test.js
// can load this file under node. Self-contained (no .import) so the same
// file works from QML and node.

var CLIENTS_MAX = 6
var POWER_MIN_W = 30
// The slider's top with no stock figure to scale from.
var POWER_MAX_W = 250
var POWER_MAX_RATIO = 1.3
// The chart's power band runs to the PL1 itself: the limit's name is in
// the band's header row, so the line needs no room around it.
// Every band's scale top over its limit: lib/chart.js LIMIT_RATIO (this
// file takes no imports; tests/chart.test.js keeps the two equal).
var CHART_RATIO = 1.2
var CLOCK_BOUNDS = [100, 4000]  // tune::Bounds for gpu.min_mhz / gpu.max_mhz
var TEMP_MAX_C = 100
// Without a watchdog figure (an older daemon) the temperature line turns
// urgent above this; with one, within 5 °C of the watchdog's GPU trip.
var TEMP_HOT_C = 90
var TRIP_MARGIN_C = 5
// rc6 blips: a run of at most this many 0 MHz samples between busy ones
// is held at the clock before it (chart.js holdBlips).
var BLIP_RUN = 2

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

function plain(s) {
  if (s === null || s === undefined) return ""
  return String(s).replace(/</g, "‹").replace(/>/g, "›")
}

function fmt(v, digits, unit) {
  var n = num(v)
  if (n === null) return "—" + (unit || "")
  return n.toFixed(digits || 0) + (unit || "")
}

// A core voltage in volts, the CPU page's unit: 653 mV → "0.65 V"
// (`unit` false: the figure alone, "0.65"); "" when unknown or 0.
function fmtVolts(mv, unit) {
  var n = num(mv)
  if (n === null || n <= 0) return ""
  return (n / 1000).toFixed(2) + (unit === false ? "" : " V")
}

function gpu(st) { return st && st.gpu ? st.gpu : null }
function knobs(st) { var g = gpu(st); return g && g.knobs ? g.knobs : null }
function reading(st) { var g = gpu(st); return g && g.reading ? g.reading : null }

// ---- clients --------------------------------------------------------------

// The programs on the GPU: busiest first, then by VRAM; idle entries with
// nothing resident are dropped; at most CLIENTS_MAX. Names come from
// /proc and go through plain().
function gpuClients(st) {
  var g = gpu(st)
  var procs = g && g.procs ? g.procs : []
  var out = []
  for (var i = 0; i < procs.length; i++) {
    var p = procs[i]
    var busy = num(p.busy) || 0
    var vram = num(p.vram_mib) || 0
    if (busy <= 0 && vram <= 0) continue
    out.push({ name: plain(p.name), vram: vram, busy: busy })
  }
  out.sort(function(a, b) { return b.busy - a.busy || b.vram - a.vram })
  return out.slice(0, CLIENTS_MAX)
}

function fmtVram(mib) {
  var n = num(mib)
  if (n === null) return "—"
  return n >= 1024 ? (n / 1024).toFixed(1) + " GiB" : Math.round(n) + " MiB"
}

// The card's VRAM in MiB for the clients' share bars: the driver's own
// total (reading.vram_total_mib, a newer daemon), else info.json's BAR
// size when ReBAR maps all of it (the Memory page's VRAM total), else the
// VRAM in use (the bars are then shares of what is resident), else null.
// vramTotalInfo also says which: {mib, card} (`card` false for "in use").
function vramTotalInfo(st, info) {
  var ig = info && info.gpu ? info.gpu : null
  var bar = ig && ig.resizable_bar ? num(ig.vram_bar_gib) : null
  var r = reading(st)
  var used = r ? num(r.vram_used_mib) : null
  var total = r ? num(r.vram_total_mib) : null
  if (total !== null && total > 0 && (used === null || total >= used)) return { mib: total, card: true }
  if (bar !== null && bar > 0 && (used === null || bar * 1024 >= used)) return { mib: bar * 1024, card: true }
  return { mib: used !== null && used > 0 ? used : null, card: false }
}
function vramTotal(st, info) { return vramTotalInfo(st, info).mib }

// A VRAM size in whole GiB within 0.1 GiB of one ("8 GiB" for the 8128 MiB
// an 8 GB card reports after its reserved memory), else fmtVram's.
function fmtVramTotal(mib) {
  var n = num(mib)
  if (n === null) return ""
  return n >= 1024 && Math.abs(n / 1024 - Math.round(n / 1024)) <= 0.1 ? Math.round(n / 1024) + " GiB" : fmtVram(n)
}

// The clients' one column caption over the VRAM figures and their bars:
// "VRAM · share of 8 GiB" (the card's total), "VRAM · share of 7.6 GiB in
// use" (only the resident VRAM is known), "VRAM · share" (neither).
// `words`: {vram, share: "share", of: "share of %1", ofUsed: "share of %1 in use"}.
function clientsCaption(st, info, words) {
  var w = words || {}
  return (w.vram || "VRAM") + " · " + shareOf(st, info, w)
}

// The share phrase alone ("share of 8 GiB"), for the section's help text.
function shareOf(st, info, words) {
  var w = words || {}
  var t = vramTotalInfo(st, info)
  return t.mib === null ? (w.share || "share")
    : String(t.card ? (w.of || "share of %1") : (w.ofUsed || "share of %1 in use")).replace("%1", fmtVramTotal(t.mib))
}

// The client rows: name | share bar | "VRAM · engine %". The bar is the
// program's VRAM as a share of the card's (vramTotal; llama-server's
// 6.7 GiB of 8 GiB is the long bar), so the rows sort by VRAM, then by
// engine time; the top CLIENTS_MAX by VRAM are kept (a 6.7 GiB model
// server that is idle still shows). [{name, vram, busy, share, text}],
// `share` 0..1, `text` the value column ("6.7 GiB · 3 %").
function clientRows(st, info) {
  var g = gpu(st)
  var procs = g && g.procs ? g.procs : []
  var list = []
  for (var i = 0; i < procs.length; i++) {
    var busy = num(procs[i].busy) || 0
    var vram = num(procs[i].vram_mib) || 0
    if (busy <= 0 && vram <= 0) continue
    list.push({ name: plain(procs[i].name), vram: vram, busy: busy })
  }
  var total = vramTotal(st, info)
  if (total === null) for (var j = 0; j < list.length; j++) total = (total || 0) + list[j].vram
  list.sort(function(a, b) { return b.vram - a.vram || b.busy - a.busy })
  return list.slice(0, CLIENTS_MAX).map(function(c) {
    return { name: c.name, vram: c.vram, busy: c.busy, share: total > 0 ? Math.max(0, Math.min(1, c.vram / total)) : 0, text: fmtVram(c.vram) + " · " + fmt(c.busy, 0, " %") }
  })
}

// ---- sliders --------------------------------------------------------------

// PL1: the limit in force, stock as the tick, live draw as the use bar.
// Range 30 W to 1.3 × stock (the card states no rated maximum, so the
// slider stops a little past stock), or 250 W with no stock figure.
// `window` is the averaging window in ms (xe's power1_max_interval).
function powerRow(st) {
  var g = gpu(st), k = knobs(st), r = reading(st)
  var stock = g ? num(g.stock_power_w) : null
  return {
    value: k ? num(k.power_w) : null,
    stock: stock,
    use: r ? num(r.power_w) : null,
    min: POWER_MIN_W,
    max: stock !== null ? Math.round(stock * POWER_MAX_RATIO) : POWER_MAX_W,
    window: k ? num(k.power_window_ms) : null
  }
}

// The knobs before the daemon's first write (status gpu.stock, a newer
// daemon: {min_mhz, max_mhz, power_profile}); null without.
function stockKnobs(st) {
  var g = gpu(st)
  return g && g.stock && typeof g.stock === "object" ? g.stock : null
}

// Min or max clock over rpn..rp0. The stock tick is the clock the card
// booted with (gpu.stock), else rp0 for the max slider and rpe (the
// efficient frequency, the driver's default floor) for min.
function clockRow(st, which) {
  var k = knobs(st)
  var lo = k ? num(k.rpn_mhz) : null, hi = k ? num(k.rp0_mhz) : null
  var sk = stockKnobs(st)
  var booted = sk ? num(which === "max" ? sk.max_mhz : sk.min_mhz) : null
  return {
    value: k ? num(which === "max" ? k.max_mhz : k.min_mhz) : null,
    stock: booted !== null ? booted : k ? num(which === "max" ? k.rp0_mhz : k.rpe_mhz) : null,
    min: lo !== null ? lo : CLOCK_BOUNDS[0],
    max: hi !== null ? hi : CLOCK_BOUNDS[1]
  }
}

// The daemon refuses min above max, so the page never sends it: the min
// slider stops at the shown max and the max slider at the shown min.
function clampClock(which, v, minMhz, maxMhz) {
  var n = Math.round(num(v) || 0)
  var lo = num(minMhz), hi = num(maxMhz)
  if (which === "min" && hi !== null) return Math.min(n, hi)
  if (which === "max" && lo !== null) return Math.max(n, lo)
  return n
}

function pendingValue(map, key) {
  if (!map || !Object.prototype.hasOwnProperty.call(map, key)) return null
  return num(map[key])
}

// The clock the daemon will validate against, which is what the slider
// shows: a live edit still in the 250 ms batch, then one sent but not yet
// in a status (`inflight`, see Model.addInflight), then the profile's
// tune, then the hardware knob (the value the tune falls back to when
// unset).
function shownClock(which, liveChanges, tune, k, inflight) {
  var key = which === "max" ? "gpu.max_mhz" : "gpu.min_mhz"
  var field = which === "max" ? "max_mhz" : "min_mhz"
  var l = pendingValue(liveChanges, key)
  if (l !== null) return l
  var f = pendingValue(inflight, key)
  if (f !== null) return f
  var t = tune ? num(tune[field]) : null
  if (t !== null) return t
  return k ? num(k[field]) : null
}

// A clock edit clamped against the other clock as the daemon will see it,
// so two drags inside one batch (min up to 2000, then max down to 1800),
// or one right after the other batch went out, still send a valid pair.
function clampClockEdit(which, v, liveChanges, tune, k, inflight) {
  var other = shownClock(which === "max" ? "min" : "max", liveChanges, tune, k, inflight)
  return which === "max" ? clampClock("max", v, other, null) : clampClock("min", v, null, other)
}

// Whether a clock is set by the profile (or an edit on its way into it),
// as opposed to left to the firmware. The slider offers "reset" only
// then: the hardware's own floor (rpe) drifts, so "value differs from
// stock" would offer a reset of nothing on the Stock profile.
function clockSet(which, liveChanges, tune, inflight) {
  var key = which === "max" ? "gpu.max_mhz" : "gpu.min_mhz"
  var field = which === "max" ? "max_mhz" : "min_mhz"
  if (liveChanges && Object.prototype.hasOwnProperty.call(liveChanges, key)) return num(liveChanges[key]) !== null
  if (inflight && Object.prototype.hasOwnProperty.call(inflight, key)) return num(inflight[key]) !== null
  return !!tune && num(tune[field]) !== null
}

// The clock slider's dim second line (the readout grammar: line 1 is the
// number, line 2 its provenance): "stock" while the clock in force is the
// stock one; "650 MHz stock" while the profile sets it to something else
// (or the value is unknown); "firmware floor" / "firmware ceiling" while
// the firmware has moved it off stock on its own (xe lifts the floor off
// rpe as it likes). `set` is clockSet; `texts` = {stock: "stock",
// stockValue: "%1 stock", floor: "firmware floor", ceiling: "firmware
// ceiling"}. "" with no stock figure.
function clockNote(which, value, stock, set, texts) {
  var t = texts || {}
  var s = num(stock), v = num(value)
  if (s === null) return ""
  var stockValue = String(t.stockValue || "%1 stock").replace("%1", fmt(s, 0, " MHz"))
  // Untouched, in the CPU page's words: the driver's own top or floor.
  if (v === s) return which === "min" ? (t.driverDefault || "driver default") : (t.driverMax || "driver max")
  if (v === null || set) return stockValue
  return which === "min" ? (t.floor || "firmware floor") : (t.ceiling || "firmware ceiling")
}

// ---- header ---------------------------------------------------------------

// "16.0 GT/s PCIe" -> "4.0"; unknown rates are shown as the rate itself.
function pcieGen(speed) {
  var s = String(speed || "")
  var m = s.match(/([\d.]+)\s*GT\/s/)
  if (!m) return ""
  var gts = Number(m[1])
  var gens = { 2.5: "1.0", 5: "2.0", 8: "3.0", 16: "4.0", 32: "5.0", 64: "6.0" }
  return gens[gts] || (m[1] + " GT/s")
}

// CPUs whose GPU slot is wired narrower than a desktop's ×16: the lanes
// the part gives the graphics slot (Phoenix 2 parts give ×4).
var CPU_GPU_LANES = { "8500G": 4, "8500GE": 4, "8300G": 4, "8300GE": 4 }

function cpuGpuLanes(model) {
  var m = String(model || "").match(/\b(\d{4}GE?)\b/)
  return m && CPU_GPU_LANES[m[1]] ? { part: m[1], lanes: CPU_GPU_LANES[m[1]] } : null
}

// What the PCIe link in the caption means, for its tooltip: a link as
// narrow as the CPU's GPU lanes is "the 8500G's lane limit, not a fault";
// one narrower than the card's own is "the card can do ×16"; else "".
function pcieNote(link, cpuModelName) {
  if (!link) return ""
  var gen = pcieGen(link.speed)
  var width = num(link.width), maxWidth = num(link.max_width)
  if (gen === "" || width === null) return ""
  var name = "PCIe " + gen + " ×" + width
  var cpu = cpuGpuLanes(cpuModelName)
  if (cpu && width <= cpu.lanes) return name + ": the " + cpu.part + "'s lane limit, not a fault"
  if (maxWidth !== null && width < maxWidth) return name + ": the card can do ×" + maxWidth
  return ""
}

// The page header: caption "ASRock Arc A580 · PCIe 4.0 ×4 · ReBAR 8 GiB"
// (hardware identity only, so it never wraps), the headline figure
// "38 °C" and one word under it, "GPU". `captionTip` carries the core
// voltage ("Core 0.63 V") and what the PCIe link means (pcieNote). The
// caption needs info.json (vendor, link, ReBAR); the status alone gives
// the name.
function gpuHeadline(st, info) {
  var g = gpu(st)
  var ig = info && info.gpu ? info.gpu : null
  var parts = []
  var name = plain(ig && ig.name ? ig.name : g && g.name ? g.name : "")
  var vendor = plain(ig ? ig.vendor : "")
  if (vendor !== "" && name.indexOf(vendor) !== 0) name = (vendor + " " + name).trim()
  if (name !== "") parts.push(name)
  if (ig && ig.pcie_link) {
    var gen = pcieGen(ig.pcie_link.speed)
    var width = num(ig.pcie_link.width)
    if (gen !== "") parts.push("PCIe " + gen + (width !== null ? " ×" + width : ""))
  }
  if (ig && ig.resizable_bar) {
    var bar = num(ig.vram_bar_gib)
    parts.push("ReBAR" + (bar !== null ? " " + (bar % 1 === 0 ? bar : bar.toFixed(1)) + " GiB" : ""))
  }
  var r = reading(st)
  var value = r && num(r.temp) !== null ? fmt(r.temp, 0, " °C") : "—"
  // One word under the figure: the draw and the memory temperature are
  // the chart's Power and Temp bands' own values, not repeated here.
  var label = "GPU"
  var tip = []
  if (r && fmtVolts(r.voltage_mv) !== "") tip.push("Core " + fmtVolts(r.voltage_mv))
  var note = pcieNote(ig ? ig.pcie_link : null, st && st.cpu ? st.cpu.model : info && info.cpu ? info.cpu.model : "")
  if (note !== "") tip.push(note)
  return { caption: parts.join(" · "), value: value, valueLabel: label, captionTip: tip.join("\n") }
}

// ---- chart ----------------------------------------------------------------

function series(st, name) {
  var h = st && st.history && st.history.series ? st.history.series[name] : null
  if (!h) return []
  return h.map(function(v) { var n = num(v); return n === null ? NaN : n })
}

function last(vals) {
  for (var i = vals.length - 1; i >= 0; i--) if (isFinite(vals[i])) return vals[i]
  return null
}

// Whether the GPU is hot: the driver says it is throttling, or the latest
// temperature is at TEMP_HOT_C or above. The temperature line and its
// value turn urgent only then.
function isHot(st, temp) {
  var r = reading(st)
  if (r && r.throttled) return true
  var t = last(temp || [])
  var trip = tripC(st)
  return t !== null && t >= (trip !== null ? trip - TRIP_MARGIN_C : TEMP_HOT_C)
}

// The watchdog's GPU trip (status watchdog.gpu_max_c), the one real
// temperature limit xe offers; null from an older daemon.
function tripC(st) {
  var wd = st && st.watchdog && typeof st.watchdog === "object" ? st.watchdog : null
  var v = wd ? num(wd.gpu_max_c) : null
  return v !== null && v > 0 ? v : null
}

// Three stacked strips for components/Chart.qml: clock, temperature and
// power, each on its own pinned scale. Each band's tag states the limit in
// force now ("Clock · max 2400 MHz": the max clock set now, else rp0;
// "Temp · trip 100 °C": the watchdog's trip; "Power · PL1 150 W"), and its
// scale runs to CHART_RATIO × that limit, the dashed line at the limit
// (the CPU chart's geometry, lib/chart.js). A band with no limit states
// its scale top instead ("Power · 250 W"). The value is the live reading
// only. xe reports act_mhz 0
// while the GT sleeps in rc6, for a sample or two even under load:
// `hold` (chart.js holdBlips, passed in so this file stays free of
// imports) carries the previous clock over runs of at most BLIP_RUN
// zeros, and the value reads `labels.idle` only once the current run is
// longer than that. `colors` are the panel's roles: `clock` is the data
// colour of all three lines (`temp` and `power` override it when given),
// `tempHot` the temperature line's colour only while the GPU is hot;
// `labels` the band names and the limit's name.
function chartSeries(st, colors, labels, hold) {
  var k = knobs(st)
  var c = colors || {}
  var l = labels || {}
  var raw = series(st, "gpu_mhz"), temp = series(st, "gpu_temp"), w = series(st, "gpu_w")
  var mhz = typeof hold === "function" ? hold(raw, BLIP_RUN) : raw
  var lastMhz = last(mhz)
  var idle = lastMhz === 0
  // The clock SLPC asks for (cur_freq) when the GT runs at another one:
  // "700 MHz · req 2400" (a throttle or a ramp); only the actual otherwise.
  var r = reading(st)
  // Both from the same reading, so a history sample a tick behind does
  // not make a difference of its own.
  var req = r ? num(r.cur_mhz) : null, act = r ? num(r.act_mhz) : null
  var reqText = !idle && act !== null && act > 0 && req !== null && req > 0 && Math.round(req) !== Math.round(act)
    ? " · " + (l.req || "req") + " " + fmt(req, 0, " MHz") : ""
  var rp0 = k ? num(k.rp0_mhz) : null
  var maxNow = k ? num(k.max_mhz) : null
  // The ceiling now: the max clock in force, else rp0.
  var clockLimit = maxNow !== null && maxNow > 0 ? maxNow : rp0 !== null ? rp0 : CLOCK_BOUNDS[1]
  var pl1 = k ? num(k.power_w) : null
  var hasPl1 = pl1 !== null && pl1 > 0
  var powerTop = hasPl1 ? Math.round(pl1 * CHART_RATIO) : powerRow(st).max
  var hot = isHot(st, temp)
  var tag = function(name, top) { return name + " · " + top }
  var trip = tripC(st)
  // The core voltage the clock runs at, live only (no history): "700 MHz
  // · 0.63 V".
  var volts = fmtVolts(r ? r.voltage_mv : null)
  var mvText = volts !== "" ? " · " + volts : ""
  // The memory temperature in the Temp band's value only, "56 °C · mem
  // 64 °C" (every number carries its unit): one line in the band, the
  // core's, so the plot stays one thing.
  var vramWord = l.vram || "mem"
  var lastTemp = last(temp), lastVram = last(series(st, "gpu_vram_temp"))
  return [
    // Like Temp and Power, the ceiling is a tagged line inside the band.
    { key: "clock", values: mhz, color: c.clock || "#b57bff", label: l.clock || "Clock",
      // Like values share one unit at the end: "2150 · req 2400 MHz · 0.63 V".
      value: (idle ? (l.idle || "idle") : (reqText !== "" ? fmt(lastMhz, 0) : fmt(lastMhz, 0, " MHz")) + reqText) + mvText, min: 0, max: Math.round(clockLimit * CHART_RATIO), fill: true,
      limit: (l.clockMax || "max") + " " + fmt(clockLimit, 0, " MHz"), limitAt: clockLimit,
      unit: " MHz", digits: 0, idle: l.idle || "idle" },
    // The reference is the watchdog's real GPU trip, "trip 100 °C".
    { key: "temp", values: temp, color: hot ? (c.tempHot || c.temp || "#ff6b8b") : (c.temp || c.clock || "#b57bff"), label: l.temp || "Temp",
      value: lastVram !== null && lastTemp !== null ? fmt(lastTemp, 0, " °C") + " · " + vramWord + " " + fmt(lastVram, 0, " °C") : fmt(lastTemp, 0, " °C"),
      min: 0, max: trip !== null ? Math.round(trip * CHART_RATIO) : TEMP_MAX_C, fill: true,
      limit: trip !== null ? (l.trip || "trip") + " " + fmt(trip, 0, " °C") : "", limitAt: trip, hot: hot, unit: " °C", digits: 0 },
    { key: "power", values: w, color: c.power || c.clock || "#b57bff", label: hasPl1 ? (l.power || "Power") : tag(l.power || "Power", fmt(powerTop, 0, " W")),
      value: fmt(last(w), 0, " W"), min: 0, max: powerTop, fill: true,
      limit: hasPl1 ? (l.limit || "PL1") + " " + fmt(pl1, 0, " W") : "", limitAt: hasPl1 ? pl1 : null, unit: " W", digits: 0 }
  ]
}

// The share of the chart each band gets: equal, so no strip claims more
// importance than the others (lib/chart.js BAND_WEIGHTS, as on the CPU
// page).
var CHART_WEIGHTS = [1, 1, 1]

// The chart's time window from the pushed history itself: n samples at
// the daemon's tick (from the sample times when there are two or more,
// else 1 s). "last 2 min" / "last 45 s"; "" with nothing to show.
function windowSeconds(st) {
  var h = st && st.history ? st.history : null
  if (!h) return 0
  var t = h.t && h.t.length ? h.t : null
  var n = t ? t.length : 0
  if (!t && h.series) for (var name in h.series) if (h.series[name] && h.series[name].length > n) n = h.series[name].length
  if (n === 0) return 0
  var tick = 1
  if (t && n >= 2) {
    var first = num(t[0]), lastT = num(t[n - 1])
    if (first !== null && lastT !== null && lastT > first) tick = (lastT - first) / (n - 1)
  }
  return n * tick
}

function windowText(st, lastText) {
  var s = windowSeconds(st)
  if (s <= 0) return ""
  var word = lastText || "last"
  if (s < 60) return word + " " + Math.round(s) + " s"
  return word + " " + Math.round(s / 60) + " min"
}

// ---- limits ---------------------------------------------------------------

// A limit is off stock when it has a value and that value is not the
// stock one (or stock is unknown): the slider then offers "reset".
function offStock(value, stock) {
  var v = num(value), s = num(stock)
  return v !== null && (s === null || v !== s)
}

// The PL1 readout's second line (line 1 is the plain number, "150 W"):
// "stock · 43 W now" while the limit in force is the stock one; "150 W
// stock" while it is off stock (the reset link follows it; the live draw
// stays in the chart's band); just "43 W now" with no stock figure or no
// value to compare. `texts` = {stock: "stock", stockValue: "%1 stock",
// now: "%1 now"}.
function powerNote(use, value, stock, texts) {
  var t = texts || {}
  var u = num(use), v = num(value), s = num(stock)
  if (s !== null && v !== null && v !== s) return String(t.stockValue || "%1 stock").replace("%1", fmt(s, 0, " W"))
  var parts = []
  if (s !== null && v !== null) parts.push(t.stock || "stock")
  if (u !== null) parts.push(String(t.now || "%1 now").replace("%1", fmt(u, 0, " W")))
  return parts.join(" · ")
}

// "held at 150 W" when the profile sets a PL1 the driver did not take
// (xe clamps a write past what the card allows and reports what it kept):
// the tune's value against the knob in force. Empty while they agree, or
// while nothing is set.
function heldNote(tuneValue, knobValue, heldText) {
  var t = num(tuneValue), k = num(knobValue)
  if (t === null || k === null || Math.abs(t - k) < 0.5) return ""
  return String(heldText || "held at %1").replace("%1", fmt(k, 0, " W"))
}

// ---- profile and throttling ----------------------------------------------

// The daemon's profile names as segments. `names` maps a raw value to its
// label ("base" is the driver's default, so it says so); the rest get
// their underscores spaced and a capital ("Power saving"). Values stay
// the raw tokens.
function profileOptions(k, names) {
  var list = k && k.power_profiles ? k.power_profiles : []
  var map = names || {}
  return list.map(function(p) {
    var v = String(p)
    var label = Object.prototype.hasOwnProperty.call(map, v) && map[v] ? String(map[v]) : sentence(v.replace(/_/g, " "))
    return { value: v, label: plain(label) }
  })
}

function sentence(s) {
  var t = String(s)
  return t === "" ? t : t.charAt(0).toUpperCase() + t.slice(1)
}

// xe's throttle reason files ("reason_pl1") in the panel's words.
var THROTTLE_LABELS = {
  pl1: "PL1", pl2: "PL2", pl4: "PL4", thermal: "thermal", prochot: "PROCHOT", ratl: "RATL",
  vr_tdc: "VR TDC", vr_thermalert: "VR thermal"
}

function reasonLabel(reason) {
  var r = String(reason === null || reason === undefined ? "" : reason).replace(/^reason_/, "")
  return Object.prototype.hasOwnProperty.call(THROTTLE_LABELS, r) ? THROTTLE_LABELS[r] : plain(r.replace(/_/g, " "))
}

function reasonList(list) {
  return (list || []).map(reasonLabel).filter(function(x) { return x !== "" })
}

// Empty when the GPU is not throttling; otherwise the reasons the driver
// gives ("PL1 · thermal"), or "throttled" when it gives none.
function throttleText(st) {
  var r = reading(st)
  if (!r || !r.throttled) return ""
  var reasons = reasonList(r.throttle_reasons)
  return reasons.length > 0 ? reasons.join(" · ") : "throttled"
}

// How long before `now` (the status's own clock) unix time `t` was:
// "just now", "45 s ago", "4 min ago", "2 h ago", "3 d ago"; "" unknown.
// The same words as Model.ago (this file stays free of imports).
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

// The PL1 slider's note when another power limit is what holds the card:
// with the PL1 in force above stock, the other power limits the card was
// throttled by since the daemon started, longest first ("PL2 · PL4"); ""
// otherwise. A higher PL1 buys nothing while one of these is the cap.
var POWER_CAPS = ["pl2", "pl4"]
function powerCap(st) {
  var g = gpu(st), row = powerRow(st)
  if (row.value === null || row.stock === null || row.value <= row.stock) return ""
  var counts = g && g.throttle_counts && typeof g.throttle_counts === "object" ? g.throttle_counts : {}
  var secs = g && g.throttle_seconds && typeof g.throttle_seconds === "object" ? g.throttle_seconds : {}
  var held = {}
  Object.keys(counts).concat(Object.keys(secs)).forEach(function(k) {
    var r = String(k).replace(/^reason_/, "")
    if (POWER_CAPS.indexOf(r) < 0) return
    var t = Math.max(num(secs[k]) || 0, (num(counts[k]) || 0) > 0 ? 1 : 0)
    if (t > 0) held[r] = Math.max(held[r] || 0, t)
  })
  return Object.keys(held).sort(function(a, b) { return held[b] - held[a] || (a < b ? -1 : 1) }).map(reasonLabel).join(" · ")
}

// The last throttle the daemon latched (gpu.throttle_last), for the
// "Throttle: none" line: "PL1 · 4 min ago"; "" when none or unknown.
function throttleLast(st) {
  var g = gpu(st)
  var tl = g && g.throttle_last && typeof g.throttle_last === "object" ? g.throttle_last : null
  if (!tl) return ""
  var reasons = reasonList(tl.reasons)
  var when = ago(tl.time, st.time)
  if (reasons.length === 0 && when === "") return ""
  return (reasons.length > 0 ? reasons.join(" · ") : "throttled") + (when !== "" ? " · " + when : "")
}

// Just when, for the one-line "Throttle: none · last 4 min ago" (the
// reasons are in the tooltip); "" when none.
function throttleLastWhen(st) {
  var g = gpu(st)
  var tl = g && g.throttle_last && typeof g.throttle_last === "object" ? g.throttle_last : null
  return tl ? ago(tl.time, st.time) : ""
}

function fmtSeconds(sec) {
  var n = Math.round(num(sec) || 0)
  if (n < 120) return n + " s"
  if (n < 7200) return Math.round(n / 60) + " min"
  return (n / 3600).toFixed(1) + " h"
}

// The throttle line's tooltip: each reason since the daemon started, how
// often it began and how long it held ("PL1 · 2× · 37 s"), most time
// first. "" without counts (an older daemon).
function throttleTip(st) {
  var g = gpu(st)
  var counts = g && g.throttle_counts && typeof g.throttle_counts === "object" ? g.throttle_counts : null
  var secs = g && g.throttle_seconds && typeof g.throttle_seconds === "object" ? g.throttle_seconds : {}
  if (!counts) return ""
  var keys = Object.keys(counts).concat(Object.keys(secs).filter(function(k) { return !(k in counts) }))
  if (keys.length === 0) return "No throttling since the daemon started"
  keys.sort(function(a, b) { return (num(secs[b]) || 0) - (num(secs[a]) || 0) || (a < b ? -1 : a > b ? 1 : 0) })
  return "Since the daemon started:\n" + keys.map(function(k) {
    return reasonLabel(k) + " · " + (num(counts[k]) || 0) + "× · " + fmtSeconds(secs[k])
  }).join("\n")
}

// ---- the A+B page: header figure and Section summaries ----------------------
// Parts for components/Segments.qml: [text, kind], kinds w word, f word
// in fg, n figure, h hint, u urgent, a accent: a value off stock (the
// Section shows the stock one in its tooltip).

// A changed value says what it was, right after it while the summary
// stays short (lib/cpu.js fitWas, the same rule: this file has no
// imports): "PL1 190 W (stock 150)"; past `budget` characters the
// Section's tooltip says it instead.
var SUMMARY_CHARS = 40
function wasPart(text, words) {
  return [String((words && words.was) || "(stock %1)").replace("%1", text), "h"]
}
function fitWas(build, words) {
  var withNote = build(true)
  var n = 0
  for (var i = 0; i < withNote.length; i++) n += String(withNote[i][0]).length + (i > 0 ? 1 : 0)
  var budget = num(words && words.budget)
  return n <= (budget !== null ? budget : SUMMARY_CHARS) ? withNote : build(false)
}

// Limits: the PL1 and the clock range, "PL1 150 W · 1000–2400 MHz"; a
// figure off stock in accent (the range as one figure when either end
// is) with its stock after it when only one is off and it fits ("PL1 190
// W (stock 150)", "1000–2400 MHz (stock 700–2400)"), "· stock" after it
// while none is. `v`: {power, powerOff, powerStock, max, maxOff,
// maxStock, min, minOff, minStock} (limitsOff's); `words`: {stock, was,
// budget}. [] with no figure at all.
function limitsSummary(v, words) {
  var x = v || {}
  var w = words || {}
  var p = num(x.power)
  var hi = num(x.max), lo = num(x.min)
  var rangeOff = !!(x.maxOff || x.minOff)
  var onlyPower = !!x.powerOff && !rangeOff, onlyRange = rangeOff && !x.powerOff
  var range = function(a, b) { return b === null ? fmt(a, 0) : a === null ? fmt(b, 0) : fmt(a, 0) + "–" + fmt(b, 0) }
  return fitWas(function(note) {
    var out = []
    if (p !== null) {
      out.push(["PL1", "w"], [fmt(p, 0), x.powerOff ? "a" : "n"], ["W", "w"])
      if (note && onlyPower && num(x.powerStock) !== null) out.push(wasPart(fmt(x.powerStock, 0), w))
    }
    if (hi !== null || lo !== null) {
      if (out.length) out.push(["·", "w"])
      out.push([range(lo, hi), rangeOff ? "a" : "n"], ["MHz", "w"])
      var slo = num(x.minStock), shi = num(x.maxStock)
      if (note && onlyRange && (slo !== null || shi !== null))
        out.push(wasPart(range(lo !== null ? slo : null, hi !== null ? shi : null), w))
    }
    if (out.length && !limitsChanged(x))
      out.push(["·", "w"], [w.stock || "stock", "w"])
    return out
  }, w)
}

// A limit off stock: the profile sets it (or an edit is on its way into
// it: `set`) to something other than its stock figure (offStock). A
// clock the profile leaves to the firmware is not a change, wherever xe
// moved it.
function limitOff(set, value, stock) {
  return !!set && offStock(value, stock)
}

function limitsChanged(v) {
  var x = v || {}
  return !!(x.powerOff || x.maxOff || x.minOff)
}

// The limits at stock, "PL1 150 W · 700–2400 MHz" (powerRow / clockRow
// stock figures); "" with none.
function limitsStockText(power, max, min) {
  var out = []
  var p = num(power), hi = num(max), lo = num(min)
  if (p !== null) out.push("PL1 " + fmt(p, 0, " W"))
  if (hi !== null && lo !== null) out.push(fmt(lo, 0) + "–" + fmt(hi, 0, " MHz"))
  else if (hi !== null || lo !== null) out.push(fmt(hi !== null ? hi : lo, 0, " MHz"))
  return out.join(" · ")
}

// History while closed: the clock now and the core voltage, "700 MHz ·
// 0.64 V"; `idleText` ("idle") for a 0 MHz (rc6) clock. [] with neither.
function historySummary(st, idleText) {
  var r = reading(st)
  if (!r) return []
  var out = []
  var mhz = num(r.act_mhz)
  var volts = fmtVolts(r.voltage_mv, false)
  if (mhz !== null) {
    if (mhz <= 0) out.push([idleText || "idle", "w"])
    else out.push([fmt(mhz, 0), "n"], ["MHz", "w"])
  }
  if (volts !== "") {
    if (out.length) out.push(["·", "w"])
    out.push([volts, "n"], ["V", "w"])
  }
  return out
}

// Using the GPU: the program holding the most VRAM and how much,
// "llama-server 6.7 GiB", then "+2 more" for the rest. `rows` from
// clientRows (sorted by VRAM); `words`: {none, more ("+%1 more")}.
function clientsSummary(rows, words) {
  var w = words || {}
  var list = rows || []
  if (list.length === 0) return [[w.none || "none", "w"]]
  var top = list[0]
  var out = [[plain(top.name), "w"]]
  var vram = fmtVram(top.vram).split(" ")
  if (vram.length === 2) out.push([vram[0], "n"], [vram[1], "w"])
  if (list.length > 1) out.push([String(w.more || "+%1 more").replace("%1", list.length - 1), "h"])
  return out
}

// The profile xe boots with: the status' gpu.stock.power_profile, else
// "base" (the driver's default).
var STOCK_PROFILE = "base"
function stockProfile(st) {
  var sk = stockKnobs(st)
  return sk && sk.power_profile ? String(sk.power_profile) : STOCK_PROFILE
}

// Whether the profile in force (`value`, the knob) differs from `stock`
// (stockProfile). Nothing to compare: no change.
function profileChanged(value, stock) {
  return !!value && !!stock && String(value) !== String(stock)
}

// A profile value's label among `options` (profileOptions), else the
// value in words ("Power saving").
function profileLabel(options, value) {
  var list = options || []
  for (var i = 0; i < list.length; i++) if (String(list[i].value) === String(value)) return String(list[i].label)
  return value ? sentence(String(value).replace(/_/g, " ")) : ""
}

// Power profile: the profile in force, "Default"; in accent while
// `changed` (profileChanged), what it was after it ("Power saving (stock
// Default)", `stockLabel`; `words` {was, budget}). `options` from
// profileOptions, `value` the knob. A throttle is not here: the page
// header says it while it lasts (throttleHeader).
function profileSummary(options, value, changed, stockLabel, words) {
  var label = profileLabel(options, value)
  if (label === "") return []
  return fitWas(function(note) {
    var out = [[label, changed ? "a" : "w"]]
    if (note && changed && stockLabel) out.push(wasPart(String(stockLabel), words))
    return out
  }, words)
}

// The page header's line under the figure while the GPU throttles,
// "throttling: PL1" in urgent; [] while it does not (nothing to say then).
// `throttle` is throttleText(st), `onText` "throttling: %1".
function throttleHeader(throttle, onText) {
  if (!throttle) return []
  return [[String(onText || "throttling: %1").replace("%1", throttle), "u"]]
}

// The GPU chart's three strips (components/LiveStrip.qml), in
// Model.cpuStrips' shape: Clock against the max clock in force (rp0
// without one), "700 MHz / 2400 max" ("idle" while the GT sleeps, rc6
// blips held as chartSeries does); Temp, the GPU's line against the
// watchdog's trip with its memory in the readout only, as Home's card
// names it: "41 °C · mem 50 °C / 100 trip" (values2 carries the memory
// for a past sample's readout, `line2` false: not drawn); Power against
// PL1, "42 W / 150 PL1". `hold` chart.js holdBlips; `words` {clock, temp,
// power, max "max", trip "trip", pl1 "PL1", idle "idle", mem "mem"}.
function strips(st, hold, words) {
  var w = words || {}
  var k = knobs(st)
  var raw = series(st, "gpu_mhz"), temp = series(st, "gpu_temp"), vram = series(st, "gpu_vram_temp"), watts = series(st, "gpu_w")
  var mhz = typeof hold === "function" ? hold(raw, BLIP_RUN) : raw
  var lastMhz = last(mhz)
  var rp0 = k ? num(k.rp0_mhz) : null
  var maxNow = k ? num(k.max_mhz) : null
  var clockLimit = maxNow !== null && maxNow > 0 ? maxNow : rp0 !== null ? rp0 : CLOCK_BOUNDS[1]
  var pl1 = k ? num(k.power_w) : null
  var hasPl1 = pl1 !== null && pl1 > 0
  var trip = tripC(st)
  var lt = last(temp), lv = last(vram), lw = last(watts)
  var tempNow = []
  if (lt !== null) tempNow.push([fmt(lt, 0), "n"], ["°C", "w"])
  if (lv !== null) {
    if (tempNow.length) tempNow.push(["·", "w"])
    tempNow.push([w.mem || "mem", "w"], [fmt(lv, 0), "n"], ["°C", "w"])
  }
  return [
    { key: "clock", label: w.clock || "Clock", values: mhz, values2: [], max: clockLimit * CHART_RATIO, limitAt: clockLimit,
      hot: false, unit: "MHz",
      now: lastMhz === null ? [] : lastMhz === 0 ? [[w.idle || "idle", "w"]] : [[fmt(lastMhz, 0), "n"], ["MHz", "w"]],
      lim: [["/", "w"], [fmt(clockLimit, 0), "n"], [w.max || "max", "w"]] },
    { key: "temp", label: w.temp || "Temp", values: temp, values2: vram, line2: false, names: ["", w.mem || "mem"], unitEach: true,
      max: (trip !== null ? trip : TEMP_MAX_C / CHART_RATIO) * CHART_RATIO, limitAt: trip, hot: isHot(st, temp), unit: "°C",
      now: tempNow, lim: trip !== null ? [["/", "w"], [fmt(trip, 0), "n"], [w.trip || "trip", "w"]] : [] },
    { key: "power", label: w.power || "Power", values: watts, values2: [],
      max: hasPl1 ? pl1 * CHART_RATIO : powerRow(st).max, limitAt: hasPl1 ? pl1 : null, hot: false, unit: "W",
      now: lw !== null ? [[fmt(lw, 0), "n"], ["W", "w"]] : [],
      lim: hasPl1 ? [["/", "w"], [fmt(pl1, 0), "n"], [w.pl1 || "PL1", "w"]] : [] }
  ]
}

// A GPU slider's one-line readout, in Model.rowReadout's shape {figure,
// unit, tail, kind, changed}: "150 W stock"; set off stock "170 W (stock
// 150)" (changed: accent, the tail resets); a value the firmware moved by
// itself (not set) keeps its own note ("firmware ceiling", clockNote) and
// is not a change of the profile's. `words` {stock, was: "(%1 %2)"}.
function readout(value, stock, set, staged, unit, words, ownNote) {
  var w = words || {}
  var v = num(value), s = num(stock)
  var shown = v !== null ? v : s
  var out = { figure: shown !== null ? fmt(shown, 0) : "—", unit: String(unit || "").trim(), tail: "", kind: "none", changed: false }
  var off = v !== null && s !== null && Math.abs(v - s) >= 1
  if ((set || staged) && (off || s === null)) {
    out.changed = v !== null
    if (s !== null) { out.tail = String(w.was || "(%1 %2)").replace("%1", w.stock || "stock").replace("%2", fmt(s, 0)); out.kind = "was" }
    return out
  }
  if (off && ownNote) { out.tail = String(ownNote); out.kind = "rest"; return out }
  if (s !== null) { out.tail = String(w.stock || "stock"); out.kind = "rest" }
  return out
}

// The "Using the GPU" line's right side: "VRAM 0.8 / 8.0 GiB · 3 apps" as
// parts (the total only when known: vramTotal); [] without a reading.
// `words` {vram "VRAM", apps(n) "3 apps"}.
function clientsHint(st, info, count, words) {
  var w = words || {}
  var r = reading(st)
  var used = r ? num(r.vram_used_mib) : null
  var out = []
  if (used !== null) {
    out.push([w.vram || "VRAM", "w"], [(used / 1024).toFixed(1), "n"])
    var total = vramTotal(st, info)
    if (total !== null && total >= used) out.push(["/", "w"], [(total / 1024).toFixed(1), "n"])
    out.push(["GiB", "w"])
  }
  var n = num(count) || 0
  if (n > 0) {
    if (out.length) out.push(["·", "w"])
    var apps = typeof w.apps === "function" ? String(w.apps(n)) : n + (n === 1 ? " app" : " apps")
    var m = /^(\d+)\s+(.*)$/.exec(apps)
    if (m) out.push([m[1], "n"], [m[2], "w"])
    else out.push([apps, "w"])
  }
  return out
}

// The legend row's right end: the core voltage and how much of the time
// the GPU is awake (out of RC6), "0.65 V · awake 39 %" as parts; [] with
// neither.
function stripExtra(st, awakeWord) {
  var r = reading(st)
  var out = []
  var mv = r ? num(r.voltage_mv) : null
  if (mv !== null && mv > 0) out.push([(mv / 1000).toFixed(2), "n"], ["V", "w"])
  var busy = r ? num(r.busy) : null
  if (busy !== null) {
    if (out.length) out.push(["·", "w"])
    out.push([awakeWord || "awake", "w"], [fmt(busy, 0), "n"], ["%", "w"])
  }
  return out
}

if (typeof module !== "undefined") {
  module.exports = {
    strips: strips, stripExtra: stripExtra, readout: readout, clientsHint: clientsHint,
    SUMMARY_CHARS: SUMMARY_CHARS, wasPart: wasPart, fitWas: fitWas,
    limitsSummary: limitsSummary, historySummary: historySummary, clientsSummary: clientsSummary, profileSummary: profileSummary, throttleHeader: throttleHeader,
    limitOff: limitOff, limitsChanged: limitsChanged, limitsStockText: limitsStockText, stockKnobs: stockKnobs,
    STOCK_PROFILE: STOCK_PROFILE, stockProfile: stockProfile, profileChanged: profileChanged, profileLabel: profileLabel,
    CLIENTS_MAX: CLIENTS_MAX, gpuClients: gpuClients, clientRows: clientRows, vramTotal: vramTotal, vramTotalInfo: vramTotalInfo, fmtVramTotal: fmtVramTotal, clientsCaption: clientsCaption, shareOf: shareOf, fmtVram: fmtVram, powerRow: powerRow, clockRow: clockRow,
    clampClock: clampClock, shownClock: shownClock, clampClockEdit: clampClockEdit, clockSet: clockSet, clockNote: clockNote,
    pcieGen: pcieGen, gpuHeadline: gpuHeadline,
    isHot: isHot, tripC: tripC, chartSeries: chartSeries, CHART_WEIGHTS: CHART_WEIGHTS, TEMP_HOT_C: TEMP_HOT_C, TEMP_MAX_C: TEMP_MAX_C,
    BLIP_RUN: BLIP_RUN, CHART_RATIO: CHART_RATIO,
    windowSeconds: windowSeconds, windowText: windowText,
    offStock: offStock, powerNote: powerNote, heldNote: heldNote, profileOptions: profileOptions, throttleText: throttleText,
    cpuGpuLanes: cpuGpuLanes, pcieNote: pcieNote, reasonLabel: reasonLabel, ago: ago, throttleLast: throttleLast, throttleLastWhen: throttleLastWhen,
    fmtSeconds: fmtSeconds, throttleTip: throttleTip, fmtVolts: fmtVolts, powerCap: powerCap
  }
}
