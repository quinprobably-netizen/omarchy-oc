// Pure helpers for the Memory page. No QML types here so
// tests/memory.test.js can load this file under node. Self-contained (no
// .import) so the same file works from QML and node.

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

function gib(mib) {
  var n = num(mib)
  return n === null ? "—" : (n / 1024).toFixed(1)
}

// "16 GiB" for a whole number of GiB, "7.5 GiB" otherwise, "512 MiB" below one.
function fmtSize(mib) {
  var n = num(mib)
  if (n === null) return "—"
  if (n < 1024) return Math.round(n) + " MiB"
  var g = n / 1024
  return (g % 1 === 0 ? g : g.toFixed(1)) + " GiB"
}

function mem(info) { return info && info.mem ? info.mem : null }

// ---- DIMM table (SMBIOS type 17, root only) --------------------------------

// The channel a slot is on: "A" from a bank locator like "P0 CHANNEL A",
// else the letter in a locator like "DIMM_A2"; "" when neither says.
function channelOf(d) {
  var m = String(d && d.bank_locator || "").match(/CHANNEL\s*([A-Z0-9]+)/i)
  if (m) return m[1].toUpperCase()
  m = String(d && d.locator || "").match(/(?:^|[^A-Z])([A-Z])\d+$/i)
  return m ? m[1].toUpperCase() : ""
}

// Slot names, one per entry. Boards reuse the locator per channel
// ("DIMM 0", "DIMM 1" on channel A and again on B), so when the locators
// repeat the channel (or the bank locator) goes in front:
// "Channel A · DIMM 1". Unique locators ("DIMM_A2") stand alone.
function slotNames(dimms) {
  var locs = dimms.map(function(d) { return plain(d.locator) })
  var seen = {}, dup = false
  for (var i = 0; i < locs.length; i++) {
    if (seen[locs[i]]) dup = true
    seen[locs[i]] = true
  }
  return dimms.map(function(d, i) {
    if (!dup) return locs[i]
    var ch = channelOf(d)
    var prefix = ch !== "" ? "Channel " + ch : plain(d.bank_locator)
    if (prefix === "" || prefix === locs[i]) return locs[i]
    return locs[i] === "" ? prefix : prefix + " · " + locs[i]
  })
}

// A slot's short name, channel letter and DIMM number: "A1" from channel A
// and locator "DIMM 1", or straight from a locator like "DIMM_A2". "" when
// the data has no channel to name.
function shortSlot(d) {
  var loc = String(d && d.locator || "")
  var ch = channelOf(d)
  if (ch === "") return ""
  var m = loc.match(/([A-Z])(\d+)$/i)
  if (m && m[1].toUpperCase() === ch) return ch + m[2]
  m = loc.match(/(\d+)$/)
  return m ? ch + m[1] : ""
}

// Short names for every slot, or the long ones (slotNames) when any slot
// has no short name or two would share one.
function shortSlotNames(dimms) {
  var shorts = dimms.map(shortSlot)
  var seen = {}
  for (var i = 0; i < shorts.length; i++) {
    if (shorts[i] === "" || seen[shorts[i]]) return slotNames(dimms)
    seen[shorts[i]] = true
  }
  return shorts
}

// The speed a part number advertises: the first plausible DDR data rate
// in it ("UD5-6000" -> 6000, "CMK32GX5M2B5600C36" -> 5600). null when the
// name carries none.
function ratedFromPart(part) {
  var m = String(part || "").match(/(?:^|[^0-9])([2-9][0-9]00)(?![0-9])/)
  if (!m) return null
  var n = Number(m[1])
  return n >= 2400 && n <= 9600 ? n : null
}

// The speed cell: the configured speed first, then what it is measured
// against in brackets. Above the part's rated speed: "6400 (rated 6000)"
// (and `oc`); below the SMBIOS maximum: "4800 (max 6000)"; alone otherwise.
function speedText(configured, max, rated) {
  if (configured === null) return max !== null ? String(max) : ""
  if (rated !== null && configured > rated) return configured + " (rated " + rated + ")"
  if (max !== null && max !== configured) return configured + " (max " + max + ")"
  return String(configured)
}

// One row per slot. Empty slots keep their names and nothing else;
// populated ones show size, type, the speed (what the BIOS reports, not
// the kit's rating), part and vendor. `slot` is the long name, `short` the
// channel-and-number one the page prints. `oc` marks a configured speed
// above the speed in the part name. Every string is firmware text and goes
// through plain().
function dimmRows(info) {
  var m = mem(info)
  var dimms = m && m.dimms ? m.dimms : []
  var names = slotNames(dimms), shorts = shortSlotNames(dimms)
  return dimms.map(function(d, i) {
    if (!d.populated) return { slot: names[i], short: shorts[i], populated: false, size: "", type: "", speed: "", part: "", vendor: "", oc: false }
    var max = num(d.speed_mts), configured = num(d.configured_speed_mts)
    var rated = ratedFromPart(d.part_number)
    return {
      slot: names[i],
      short: shorts[i],
      populated: true,
      size: fmtSize(d.size_mib),
      type: plain(d.memory_type),
      speed: speedText(configured, max, rated),
      part: plain(d.part_number),
      vendor: plain(d.manufacturer),
      oc: configured !== null && rated !== null && configured > rated
    }
  })
}

// The DIMM temperature sensors' readings (status mem.reading.dimm_temps:
// [{dimm, slot, temp}], from an SPD hub or jc42 sensor) for the populated
// rows, in their order: "43 °C" per row, "" where none can be matched.
// The sensors carry no SMBIOS locator, so they are paired in slot order
// only when there are as many readings as modules; otherwise nothing is
// claimed for any row.
function dimmTemps(st, populatedCount) {
  var list = st && st.mem && st.mem.reading && Array.isArray(st.mem.reading.dimm_temps) ? st.mem.reading.dimm_temps : []
  var n = Math.max(0, Math.floor(Number(populatedCount) || 0))
  var out = []
  for (var i = 0; i < n; i++) out.push("")
  if (list.length === 0 || list.length !== n) return out
  var sorted = list.slice().sort(function(a, b) { return (num(a && a.slot) || 0) - (num(b && b.slot) || 0) })
  for (var j = 0; j < n; j++) {
    var t = num(sorted[j] && sorted[j].temp)
    if (t !== null) out[j] = Math.round(t) + " °C"
  }
  return out
}

// The one dim line under the populated modules: "3 empty slots: A0, B0,
// B1" by short name; "" when every slot is filled.
function emptySlotsText(rows) {
  var empty = (rows || []).filter(function(r) { return !r.populated }).map(function(r) { return r.short || r.slot })
  if (empty.length === 0) return ""
  return empty.length + (empty.length === 1 ? " empty slot: " : " empty slots: ") + empty.join(", ")
}

// The widest text the slot column must hold: the header or a populated
// row's name, whichever is longest (the column is sized to it).
function widestSlot(rows, header) {
  var widest = String(header || "")
  for (var i = 0; i < (rows || []).length; i++) {
    if (rows[i].populated && rows[i].short.length > widest.length) widest = rows[i].short
  }
  return widest
}

// "single channel" / "dual channel" / "quad channel" from the channels the
// populated slots sit on; "" when the SMBIOS data does not say.
function channelText(dimms) {
  var seen = {}, n = 0
  for (var i = 0; i < (dimms || []).length; i++) {
    if (!dimms[i].populated) continue
    var ch = channelOf(dimms[i])
    if (ch === "") return ""
    if (!seen[ch]) { seen[ch] = true; n++ }
  }
  if (n === 0) return ""
  var words = { 1: "single", 2: "dual", 3: "triple", 4: "quad" }
  return words[n] ? words[n] + " channel" : n + " channels"
}

// Exactly one channel populated: one DIMM runs at half the bandwidth two
// would, which the page says under the table. False when SMBIOS does not
// name channels.
function singleChannel(dimms) {
  return channelText(dimms) === "single channel"
}

// The i18n key of the line under the (missing) DIMM table: the root hint
// without SMBIOS, "no modules" with SMBIOS but no entries, nothing otherwise.
function dimmHint(info) {
  var m = mem(info)
  if (!m || !m.smbios_available) return "memory.dimms.root"
  if (!m.dimms || m.dimms.length === 0) return "memory.dimms.none"
  return ""
}

// ---- SPD (EXPO / XMP) -----------------------------------------------------

function profileSpeeds(block) {
  var list = block && block.profiles ? block.profiles : []
  return list.map(function(p) { return num(p.speed_mts) }).filter(function(n) { return n !== null })
}

function spdRows(info) {
  var m = mem(info)
  var spd = m && m.spd ? m.spd : []
  return spd.map(function(s) {
    var expo = profileSpeeds(s.expo), xmp = profileSpeeds(s.xmp)
    var profiles = []
    if (expo.length > 0) profiles.push("EXPO " + expo.join(" / ") + " MT/s")
    if (xmp.length > 0) profiles.push("XMP " + xmp.join(" / ") + " MT/s")
    var jedec = num(s.jedec_speed_mts)
    return {
      slot: s.slot === null || s.slot === undefined ? "" : String(s.slot),
      part: plain(s.part_number),
      type: plain(s.dram_type),
      vendor: plain(s.module_manufacturer),
      jedec: jedec !== null ? "JEDEC " + jedec + " MT/s" : "",
      profiles: profiles.join(" · ")
    }
  })
}

// ---- text -----------------------------------------------------------------

// What the populated slots make: one DDR5 DIMM is "1 DIMM (2×32-bit)"
// (a DDR5 module carries two 32-bit subchannels, so "single channel"
// undersells it); otherwise channelText ("dual channel", or "single
// channel" for one DDR4 DIMM or two DIMMs sharing a channel).
function layoutText(dimms) {
  var fitted = (dimms || []).filter(function(d) { return d && d.populated })
  if (fitted.length === 1 && /^DDR5/i.test(String(fitted[0].memory_type || ""))) return "1 DIMM (2×32-bit)"
  return channelText(dimms)
}

// The caption's form of the same fact, after "1 DIMM in 4 slots" has
// counted the modules: "2×32-bit" for one DDR5 DIMM, else channelText.
function busText(dimms) {
  var fitted = (dimms || []).filter(function(d) { return d && d.populated })
  if (fitted.length === 1 && /^DDR5/i.test(String(fitted[0].memory_type || ""))) return "2×32-bit"
  return channelText(dimms)
}

// "16 GiB · DDR5-6400 · 1 DIMM in 4 slots · 2×32-bit": the header
// caption, from SMBIOS when present (the speed is the configured one). No
// voltage: SMBIOS's configured voltage is the JEDEC nominal, not the VDD an
// EXPO/XMP kit really runs at, so printing it would mislead. The daemon's
// `summary` says the same at a length the header cannot hold.
function memCaption(info) {
  var m = mem(info)
  if (!m) return ""
  var parts = []
  var total = num(m.total_installed_mib)
  if (total === null) total = num(m.meminfo_total_mib)
  if (total !== null) parts.push(fmtSize(total))
  var dimms = m.dimms || []
  var first = null
  for (var i = 0; i < dimms.length; i++) if (dimms[i].populated) { first = dimms[i]; break }
  if (first) {
    var kind = plain(first.memory_type)
    var speed = num(first.configured_speed_mts)
    if (speed === null) speed = num(first.speed_mts)
    if (speed !== null) kind = kind !== "" ? kind + "-" + speed : speed + " MT/s"
    if (kind !== "") parts.push(kind)
  }
  // The modules counted once: "1 DIMM in 4 slots", then how they are
  // wired ("2×32-bit", "dual channel").
  var slots = num(m.slots_total), populated = num(m.slots_populated)
  if (slots !== null && slots > 0) {
    parts.push(populated !== null ? populated + (populated === 1 ? " DIMM" : " DIMMs") + " in " + slots + " slots" : slots + " slots")
  }
  var layout = busText(dimms)
  if (layout !== "") parts.push(layout)
  return parts.join(" · ")
}

function memNote(info) { var m = mem(info); return m ? plain(m.note) : "" }
function memSummary(info) { var m = mem(info); return m ? plain(m.summary) : "" }

// ---- usage ----------------------------------------------------------------

var URGENT_FRAC = 0.9

function pct(frac) { return frac === null ? "—" : Math.round(frac * 100) + " %" }

function usageRow(key, frac, text) {
  return { key: key, frac: frac, value: pct(frac), text: text, urgent: frac !== null && frac > URGENT_FRAC }
}

// RAM, swap (when there is any) and VRAM (its size from info.json's GPU
// block, else the daemon's vram_total_mib / vram_used_pct; without any the
// bar is empty and only the used figure shows). One pressure rule for all
// three: `urgent` above 90 % (URGENT_FRAC); the bar and the percent both
// change colour, so the colour is never the only cue.
function usageRows(st, info) {
  var r = st && st.mem && st.mem.reading ? st.mem.reading : null
  var g = st && st.gpu && st.gpu.reading ? st.gpu.reading : null
  var rows = []

  var used = r ? num(r.used_mib) : null, total = r ? num(r.total_mib) : null
  var ramFrac = r && num(r.used_pct) !== null ? num(r.used_pct) / 100 : null
  rows.push(usageRow("ram", ramFrac, used !== null && total !== null ? gib(used) + " / " + gib(total) + " GiB" : "—"))

  var swapTotal = r ? num(r.swap_total_mib) : null, swapUsed = r ? num(r.swap_used_mib) : null
  if (swapTotal !== null && swapTotal > 0) {
    var swapFrac = swapUsed !== null ? swapUsed / swapTotal : null
    rows.push(usageRow("swap", swapFrac, gib(swapUsed) + " / " + gib(swapTotal) + " GiB"))
  }

  var vramUsed = g ? num(g.vram_used_mib) : null
  if (vramUsed !== null) {
    var barGib = info && info.gpu ? num(info.gpu.vram_bar_gib) : null
    var totalMib = barGib !== null && barGib > 0 ? barGib * 1024 : num(g.vram_total_mib)
    var vramFrac = totalMib !== null && totalMib > 0 ? vramUsed / totalMib
      : num(g.vram_used_pct) !== null ? num(g.vram_used_pct) / 100 : null
    rows.push(usageRow("vram", vramFrac, gib(vramUsed) + (totalMib !== null && totalMib > 0 ? " / " + gib(totalMib) : "") + " GiB"))
  }
  return rows
}

// The header figure: RAM used as a percent, labelled "RAM used" (the
// absolute figures are on the RAM row right under it). `label` is the
// translated "RAM used".
function memHeadline(st, label) {
  var ram = usageRows(st, null)[0]
  return { value: ram.value, valueLabel: label, urgent: ram.urgent }
}

// ---- history --------------------------------------------------------------

// RAM used (%) over the samples the pushed status carries, for the History
// sparkline pinned 0 to 100. A missing sample (null) is a NaN gap, which
// Sparkline breaks the line at; anything outside 0..100 is clamped so a
// stray sample cannot run off the band.
function ramSeries(st) {
  return pctSeries(st, "mem_used_pct")
}

// VRAM used (%), the same way (history's vram_used_pct; [] from a daemon
// that does not record it, and the row is then not drawn).
function vramSeries(st) {
  return pctSeries(st, "vram_used_pct")
}

function pctSeries(st, name) {
  var h = st && st.history && st.history.series ? st.history.series[name] : null
  if (!h || h.length === undefined) return []
  var out = []
  for (var i = 0; i < h.length; i++) {
    var n = num(h[i])
    out.push(n === null ? NaN : Math.max(0, Math.min(100, n)))
  }
  return out
}

// The label at the right end of the RAM line: the newest sample the line
// ends on, {value: 59.3 (0..100, where the label sits), text: "59 %"};
// null when the series has no sample to end on.
function ramEnd(series) {
  var list = series && series.length !== undefined ? series : []
  for (var i = list.length - 1; i >= 0; i--) {
    var v = Number(list[i])
    if (isFinite(v)) return { value: v, text: pct(v / 100) }
  }
  return null
}

// The highest sample over a stretch of the series given as fractions of
// its length (0 = oldest, 1 = newest): whether the line climbs into a
// label in that stretch. -Infinity when there is none.
function peakIn(series, from, to) {
  var list = series && series.length !== undefined ? series : []
  var n = list.length
  if (n === 0) return -Infinity
  var a = Math.max(0, Math.floor(Math.min(from, to) * (n - 1)))
  var b = Math.min(n - 1, Math.ceil(Math.max(from, to) * (n - 1)))
  var peak = -Infinity
  for (var i = a; i <= b; i++) {
    var v = Number(list[i])
    if (isFinite(v) && v > peak) peak = v
  }
  return peak
}

// The History section's hint, "last 2 min": the window is the sample count
// at the daemon's one sample per second (server.rs PUSH_HISTORY, 120), so
// `span` is Model.historySpan(st); a young daemon has fewer samples and
// says "last 45 s". "" without a series to draw (the section is hidden).
function ramHistoryHint(st, span) {
  if (ramSeries(st).length < 2 || !span) return ""
  return "last " + String(span)
}

// The other memory series the history may carry (a newer daemon records
// vram_used_pct; none records swap yet).
var EXTRA_SERIES = ["swap_used_pct", "vram_used_pct"]

function hasExtraSeries(st) {
  var s = st && st.history && st.history.series ? st.history.series : null
  if (!s) return false
  for (var i = 0; i < EXTRA_SERIES.length; i++) if (s[EXTRA_SERIES[i]] && s[EXTRA_SERIES[i]].length > 1) return true
  return false
}

// A History row's label: the name and the newest value, {name: "RAM",
// value: "57 %", urgent} (the page draws "RAM · " dim and the value bold,
// urgent above 90 % like the usage bars); value "" with no sample.
//
// `range` is what the row says at rest: the window's lowest and highest
// sample ("54–60 %"; "57 %" when they round alike), so the History row
// adds what the Usage row (the value now) does not say. "" with no sample.
function historyLabel(name, series) {
  var end = ramEnd(series)
  var list = series && series.length !== undefined ? series : []
  var lo = Infinity, hi = -Infinity
  for (var i = 0; i < list.length; i++) {
    var v = Number(list[i])
    if (!isFinite(v)) continue
    if (v < lo) lo = v
    if (v > hi) hi = v
  }
  var range = ""
  if (isFinite(lo)) range = Math.round(lo) === Math.round(hi) ? pct(hi / 100) : Math.round(lo) + "–" + pct(hi / 100)
  return { name: String(name), value: end ? end.text : "", range: range, urgent: end !== null && end.value / 100 > URGENT_FRAC }
}

// The VRAM row's tooltip: the program holding the most VRAM, from the
// GPU's client list ("llama-server holds 6.7 GiB (GPU page)"); "" when
// none holds any. `words` = "%1 holds %2 (GPU page)".
function vramTopText(st, words) {
  var procs = st && st.gpu && Array.isArray(st.gpu.procs) ? st.gpu.procs : []
  var top = null
  for (var i = 0; i < procs.length; i++) {
    var v = num(procs[i] && procs[i].vram_mib)
    if (v !== null && v > 0 && (top === null || v > top.vram)) top = { name: plain(procs[i].name), vram: v }
  }
  if (!top) return ""
  var size = top.vram >= 1024 ? gib(top.vram) + " GiB" : Math.round(top.vram) + " MiB"
  return String(words || "%1 holds %2 (GPU page)").replace("%1", top.name).replace("%2", size)
}

if (typeof module !== "undefined") {
  module.exports = {
    dimmRows: dimmRows, dimmHint: dimmHint, spdRows: spdRows, memNote: memNote, memSummary: memSummary, memCaption: memCaption,
    usageRows: usageRows, memHeadline: memHeadline, fmtSize: fmtSize, channelOf: channelOf, slotNames: slotNames, singleChannel: singleChannel,
    ratedFromPart: ratedFromPart, channelText: channelText, shortSlot: shortSlot, shortSlotNames: shortSlotNames,
    speedText: speedText, emptySlotsText: emptySlotsText, widestSlot: widestSlot, ramSeries: ramSeries, ramEnd: ramEnd, peakIn: peakIn, ramHistoryHint: ramHistoryHint,
    hasExtraSeries: hasExtraSeries, URGENT_FRAC: URGENT_FRAC,
    layoutText: layoutText, busText: busText, dimmTemps: dimmTemps, vramSeries: vramSeries, pctSeries: pctSeries, historyLabel: historyLabel, vramTopText: vramTopText
  }
}
