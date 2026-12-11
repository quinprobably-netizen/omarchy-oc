.pragma library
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

// The speed cell: the configured speed first, then the maximum it is under
// in brackets, "4800 (max 6000)"; alone otherwise. Above the part's rated
// speed it is the number alone too: the page caption names the rating
// ("DDR5-6400 (above 6000 rating)").
function speedText(configured, max, rated) {
  if (configured === null) return max !== null ? String(max) : ""
  if (rated !== null && configured > rated) return String(configured)
  if (max !== null && max !== configured) return configured + " (max " + max + ")"
  return String(configured)
}

// One row per slot. Empty slots keep their names and nothing else;
// populated ones show size, type, the speed (what the BIOS reports, not
// the kit's rating), part and vendor. `slot` is the long name, `short` the
// channel-and-number one the page prints. `oc` marks a configured speed
// above the speed in the part name (`rated`, null when the name carries
// none). Every string is firmware text and goes through plain().
function dimmRows(info) {
  var m = mem(info)
  var dimms = m && m.dimms ? m.dimms : []
  var names = slotNames(dimms), shorts = shortSlotNames(dimms)
  return dimms.map(function(d, i) {
    if (!d.populated) return { slot: names[i], short: shorts[i], populated: false, size: "", type: "", speed: "", part: "", vendor: "", oc: false, rated: null }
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
      oc: configured !== null && rated !== null && configured > rated,
      rated: rated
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

// "16 GiB · DDR5-6400 · single channel": the header caption, from SMBIOS
// when present (the speed is the configured one; the channels from the
// populated slots, channelText, left out when SMBIOS does not name them).
// No slot count (the table lists the fitted modules) and no voltage:
// SMBIOS's configured voltage is the JEDEC nominal, not the VDD an EXPO/XMP
// kit really runs at, so printing it would mislead. The daemon's `summary`
// says the same at a length the header cannot hold.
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
    var rated = ratedFromPart(first.part_number)
    if (speed !== null) kind = kind !== "" ? kind + "-" + speed : speed + " MT/s"
    if (kind !== "" && speed !== null && rated !== null && speed > rated) kind += " (above " + rated + " rating)"
    if (kind !== "") parts.push(kind)
  }
  var layout = channelText(dimms)
  if (layout !== "") parts.push(layout)
  return parts.join(" · ")
}

function memNote(info) { var m = mem(info); return m ? plain(m.note) : "" }
function memSummary(info) { var m = mem(info); return m ? plain(m.summary) : "" }

// ---- usage ----------------------------------------------------------------

function pct(frac) { return frac === null ? "\u2014" : Math.round(frac * 100) + " %" }

function usageRow(key, frac, text) {
  var sides = figureSides(text)
  return { key: key, frac: frac, value: pct(frac), text: text, used: sides.used, total: sides.total }
}

// A usage figure split at its slash, so the rows line up on it: "8.7 /
// 15.2 GiB" -> {used: "8.7", total: "15.2 GiB"}. Without a slash ("—",
// "0.9 GiB") the whole text is `used` (it ends where the slash would be)
// and `total` is "".
function figureSides(text) {
  var s = String(text === null || text === undefined ? "" : text)
  var at = s.indexOf(" / ")
  if (at < 0) return { used: s, total: "" }
  return { used: s.substring(0, at), total: s.substring(at + 3) }
}

// RAM, swap (when there is any) and VRAM (its size from info.json's GPU
// block, else the daemon's vram_total_mib / vram_used_pct; without any the
// bar is empty and only the used figure shows). `text` is the row's
// figure ("8.9 / 15.2 GiB"), `frac` its bar, `value` the percent for the
// row's tooltip. No pressure colour: a full VRAM is llama-server working as
// intended, and a full RAM is a full bar, not a fault.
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

// ---- clocks and timings (status.mem.timings) -------------------------------

// The daemon reads the memory controllers once at boot (umc.rs) and sends
// what it could decode; a field it could not is null, never a guess.
// Everything here is Segments parts ([text, kind]: figures "n" in the mono,
// words and units "w" in the sans), or null when nothing was read (no
// root, another CPU, an older daemon).

function timingsOf(st) {
  var t = st && st.mem && st.mem.timings ? st.mem.timings : null
  return t && t.source === "umc" ? t : null
}
function fig(v) { var n = num(v); return n === null ? null : String(Math.round(n)) }

// Facts as parts with "·" between them: each fact is a list of parts.
function joinFacts(facts) {
  var out = []
  facts.filter(function(f) { return f && f.length > 0 }).forEach(function(f, i) {
    if (i > 0) out.push(["·", "w"])
    out = out.concat(f)
  })
  return out
}

// The command rate as the controller holds it: "1T" / "2T" (a figure),
// null when unread.
function cmdRate(t) {
  return typeof t.cmd_rate === "string" && /^[12]T$/.test(t.cmd_rate) ? t.cmd_rate : null
}

// The Timings section's closed line: "CL 40 · 6400 MT/s · 1T" (CAS latency,
// the data rate, the command rate); a part that did not decode is left
// out. [] when nothing was read.
function timingSummary(st) {
  var t = timingsOf(st)
  if (!t) return []
  var cl = fig(t.cl), mts = fig(t.mts)
  if (mts === null) mts = fig(st.mem.mts)
  var cmd = cmdRate(t)
  return joinFacts([
    cl !== null ? [["CL", "w"], [cl, "n"]] : [],
    mts !== null ? [[mts, "n"], ["MT/s", "w"]] : [],
    cmd !== null ? [[cmd, "n"]] : []
  ])
}

// The open Timings section, three lines:
//   clocks   "MCLK 3200 · UCLK — · FCLK —" ("UCLK 3200 (1:1)" with its
//            ratio when known); an unknown clock is "—" (the section's
//            info says why: UCLK and FCLK need the SMU power table)
//   primary  "CL 40 · tRCD 52 · tRP 52 · tRAS 103 · tRC 154"
//   more     "tRFC 512 (160 ns) · 1T · GDM on": tRFC in clocks with its
//            time, the command rate and gear-down mode
// An unknown timing is left out. `unknown`: a clock is "—". `words`:
// {gdmOn: "GDM on", gdmOff: "GDM off"}. null when nothing was read.
function timingRows(st, words) {
  var t = timingsOf(st)
  if (!t) return null
  var w = words || {}
  var mclk = fig(t.mclk_mhz), uclk = fig(t.uclk_mhz), fclk = fig(t.fclk_mhz)
  var ratio = typeof t.uclk_ratio === "string" && /^1:[12]$/.test(t.uclk_ratio) ? t.uclk_ratio : ""
  var clock = function(name, v, after) {
    return v === null ? [[name + " \u2014", "w"]] : [[name, "w"], [v, "n"]].concat(after ? [[after, "w"]] : [])
  }
  var clocks = joinFacts([clock("MCLK", mclk), clock("UCLK", uclk, ratio ? "(" + ratio + ")" : ""), clock("FCLK", fclk)])
  var names = [["cl", "CL"], ["trcd", "tRCD"], ["trp", "tRP"], ["tras", "tRAS"], ["trc", "tRC"]]
  var primary = joinFacts(names.map(function(n) { var v = fig(t[n[0]]); return v === null ? [] : [[n[1], "w"], [v, "n"]] }))
  var trfc = fig(t.trfc), ns = fig(t.trfc_ns), cmd = cmdRate(t)
  var more = joinFacts([
    trfc === null ? [] : [["tRFC", "w"], [trfc, "n"]].concat(ns !== null ? [["(" + ns, "n"], ["ns)", "w"]] : []),
    cmd !== null ? [[cmd, "n"]] : [],
    typeof t.gdm === "boolean" ? [[String(t.gdm ? w.gdmOn || "GDM on" : w.gdmOff || "GDM off"), "w"]] : []
  ])
  if (mclk === null && primary.length === 0 && more.length === 0) return null
  return { clocks: clocks, primary: primary, more: more, unknown: mclk === null || uclk === null || fclk === null }
}

if (typeof module !== "undefined") {
  module.exports = {
    dimmRows: dimmRows, dimmHint: dimmHint, spdRows: spdRows, memNote: memNote, memSummary: memSummary, memCaption: memCaption,
    usageRows: usageRows, figureSides: figureSides, fmtSize: fmtSize, channelOf: channelOf, slotNames: slotNames, singleChannel: singleChannel,
    ratedFromPart: ratedFromPart, channelText: channelText, shortSlot: shortSlot, shortSlotNames: shortSlotNames,
    speedText: speedText, widestSlot: widestSlot,
    dimmTemps: dimmTemps, vramTopText: vramTopText, timingSummary: timingSummary, timingRows: timingRows
  }
}
