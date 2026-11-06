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

// The speed a part number advertises: the first plausible DDR data rate
// in it ("UD5-6000" -> 6000, "CMK32GX5M2B5600C36" -> 5600). null when the
// name carries none.
function ratedFromPart(part) {
  var m = String(part || "").match(/(?:^|[^0-9])([2-9][0-9]00)(?![0-9])/)
  if (!m) return null
  var n = Number(m[1])
  return n >= 2400 && n <= 9600 ? n : null
}

// One row per slot. Empty slots keep their name and nothing else;
// populated ones show size, type, "configured / max" (both are what the
// BIOS reports, not the kit's rating), part and vendor. `oc` marks a
// configured speed above the speed in the part name. Every string is
// firmware text and goes through plain().
function dimmRows(info) {
  var m = mem(info)
  var dimms = m && m.dimms ? m.dimms : []
  var names = slotNames(dimms)
  return dimms.map(function(d, i) {
    if (!d.populated) return { slot: names[i], populated: false, size: "", type: "", speed: "", part: "", vendor: "", oc: false }
    var max = num(d.speed_mts), configured = num(d.configured_speed_mts)
    var speed = ""
    if (configured !== null && max !== null) speed = configured + " / " + max
    else if (max !== null) speed = String(max)
    else if (configured !== null) speed = String(configured)
    var rated = ratedFromPart(d.part_number)
    return {
      slot: names[i],
      populated: true,
      size: fmtSize(d.size_mib),
      type: plain(d.memory_type),
      speed: speed,
      part: plain(d.part_number),
      vendor: plain(d.manufacturer),
      oc: configured !== null && rated !== null && configured > rated
    }
  })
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

// 1100 -> "1.1 V", 1350 -> "1.35 V".
function fmtVolts(mv) {
  var n = num(mv)
  if (n === null) return ""
  var s = (n / 1000).toFixed(2).replace(/0$/, "")
  return s + " V"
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

// "16 GiB · DDR5-6400 · 1 of 4 slots · single channel · 1.1 V": the header
// caption, from SMBIOS when present (the speed is the configured one; the
// voltage the configured one of the first populated slot). The daemon's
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
  var slots = num(m.slots_total), populated = num(m.slots_populated)
  if (slots !== null && slots > 0) parts.push((populated !== null ? populated + " of " : "") + slots + " slots")
  var channels = channelText(dimms)
  if (channels !== "") parts.push(channels)
  if (first) {
    var volts = fmtVolts(first.configured_voltage_mv)
    if (volts !== "") parts.push(volts)
  }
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
// block; without it the bar is empty and only the used figure shows).
// `urgent` is set above 90 %: the bar and the percent both change colour,
// so the colour is never the only cue.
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
    var vramFrac = barGib !== null && barGib > 0 ? vramUsed / (barGib * 1024) : null
    rows.push(usageRow("vram", vramFrac, gib(vramUsed) + (barGib !== null ? " / " + barGib.toFixed(1) : "") + " GiB"))
  }
  return rows
}

// The header figure: RAM used as a percent, labelled with the absolute
// figures ("RAM · 10.3 / 15.2 GiB"). `label` is the translated "RAM".
function memHeadline(st, label) {
  var ram = usageRows(st, null)[0]
  return { value: ram.value, valueLabel: ram.text === "—" ? label : label + " · " + ram.text, urgent: ram.urgent }
}

if (typeof module !== "undefined") {
  module.exports = {
    dimmRows: dimmRows, dimmHint: dimmHint, spdRows: spdRows, memNote: memNote, memSummary: memSummary, memCaption: memCaption,
    usageRows: usageRows, memHeadline: memHeadline, fmtSize: fmtSize, channelOf: channelOf, slotNames: slotNames,
    ratedFromPart: ratedFromPart, channelText: channelText, fmtVolts: fmtVolts
  }
}
