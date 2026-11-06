const test = require("node:test")
const assert = require("node:assert/strict")
const Mem = require("../lib/memory.js")
const strings = require("../i18n/en.json")

// info.json's mem block as this board reports it as a user: no SMBIOS, no
// SPD, no DIMM sensors.
const userInfo = {
  mem: {
    dimms: [], spd: [], temp_sensors: [],
    meminfo_total_mib: 15591, slots_populated: null, slots_total: 4,
    smbios_available: false, total_installed_mib: null,
    note: "Timings and frequency are set by the BIOS (EXPO/XMP); the OS can only monitor them.",
    summary: "15591 MiB total (per /proc/meminfo), 4 slots (population unknown without root)",
  },
  gpu: { vram_bar_gib: 8.0 },
}

// As root: two of four slots populated (SMBIOS type 17), one SPD module.
const rootInfo = {
  mem: {
    smbios_available: true, slots_total: 4, slots_populated: 2, total_installed_mib: 32768,
    note: userInfo.mem.note,
    summary: "2 x 16 GiB DDR5, rated 6000 MT/s, running 4800 MT/s, 2/4 slots populated",
    dimms: [
      { handle: 1, locator: "DIMM_A1", bank_locator: "BANK 0", populated: false, size_mib: null,
        memory_type: "Unknown", speed_mts: null, configured_speed_mts: null, manufacturer: "", part_number: "" },
      { handle: 2, locator: "DIMM_A2", bank_locator: "BANK 1", populated: true, size_mib: 16384,
        memory_type: "DDR5", speed_mts: 6000, configured_speed_mts: 4800, manufacturer: "Kingston",
        part_number: "KF560C36-16", ranks: 1, configured_voltage_mv: 1100 },
      { handle: 3, locator: "DIMM_B1", bank_locator: "BANK 2", populated: false, size_mib: null,
        memory_type: "Unknown", speed_mts: null, configured_speed_mts: null, manufacturer: "", part_number: "" },
      { handle: 4, locator: "DIMM_B2", bank_locator: "BANK 3", populated: true, size_mib: 16384,
        memory_type: "DDR5", speed_mts: 6000, configured_speed_mts: 4800, manufacturer: "<b>Kingston</b>",
        part_number: "KF560C36-16", ranks: 1, configured_voltage_mv: 1100 },
    ],
    spd: [
      { slot: 1, dram_type: "DDR5 SDRAM", part_number: "KF560C36BBEK2-16", jedec_speed_mts: 4800, size_mib: 16384,
        module_manufacturer: "Kingston", cas_latencies: [40, 36],
        expo: { profiles: [{ name: "EXPO 1", speed_mts: 6000 }, { name: "EXPO 2", speed_mts: 5600 }] },
        xmp: { profiles: [] } },
    ],
    temp_sensors: [],
  },
}

const status = {
  mem: { reading: { used_pct: 76.7, used_mib: 11963, total_mib: 15591, swap_used_mib: 4204, swap_total_mib: 31182 } },
  gpu: { reading: { vram_used_mib: 7733 } },
}

// This board (Gigabyte B650M, as root): SMBIOS reuses "DIMM 0" / "DIMM 1"
// per channel, and the one kit runs above the speed in its part name.
const boardInfo = {
  mem: {
    smbios_available: true, slots_total: 4, slots_populated: 1, total_installed_mib: 16384, meminfo_total_mib: 15591,
    dimms: [
      { bank_locator: "P0 CHANNEL A", handle: 20, locator: "DIMM 0", populated: false },
      { bank_locator: "P0 CHANNEL A", handle: 22, locator: "DIMM 1", populated: true, size_mib: 16384,
        memory_type: "DDR5", speed_mts: 6400, configured_speed_mts: 6400, configured_voltage_mv: 1100,
        manufacturer: "TeamGroup", part_number: "UD5-6000", ranks: 1 },
      { bank_locator: "P0 CHANNEL B", handle: 25, locator: "DIMM 0", populated: false },
      { bank_locator: "P0 CHANNEL B", handle: 27, locator: "DIMM 1", populated: false },
    ],
    spd: [], temp_sensors: [],
  },
}

test("dimmRows: empty without SMBIOS, one row per slot with SMBIOS", () => {
  assert.deepEqual(Mem.dimmRows(userInfo), [])
  assert.deepEqual(Mem.dimmRows(null), [])
  const rows = Mem.dimmRows(rootInfo)
  assert.equal(rows.length, 4)
  assert.deepEqual(rows[0], { slot: "DIMM_A1", short: "A1", populated: false, size: "", type: "", speed: "", part: "", vendor: "", oc: false })
  // The configured speed, and the SMBIOS maximum when it is higher; no unit (the header has it).
  assert.deepEqual(rows[1], {
    slot: "DIMM_A2", short: "A2", populated: true, size: "16 GiB", type: "DDR5",
    speed: "4800 (max 6000)", part: "KF560C36-16", vendor: "Kingston", oc: false,
  })
  assert.equal(rows[3].vendor, "‹b›Kingston‹/b›")
})

test("dimmRows: repeated locators get the channel in front; a configured speed above the part's is OC", () => {
  const rows = Mem.dimmRows(boardInfo)
  assert.deepEqual(rows.map(r => r.slot), ["Channel A · DIMM 0", "Channel A · DIMM 1", "Channel B · DIMM 0", "Channel B · DIMM 1"])
  assert.deepEqual(rows.map(r => r.short), ["A0", "A1", "B0", "B1"])
  assert.equal(rows[1].speed, "6400 (rated 6000)", "above the part's rating: that is what it is measured against")
  assert.equal(rows[1].oc, true)
  assert.equal(rows[0].oc, false)
  assert.equal(Mem.emptySlotsText(rows), "3 empty slots: A0, B0, B1")
  assert.equal(Mem.emptySlotsText(Mem.dimmRows(rootInfo)), "2 empty slots: A1, B1")
  assert.equal(Mem.emptySlotsText([rows[1]]), "")
  assert.equal(Mem.emptySlotsText([rows[0], rows[1]]), "1 empty slot: A0")
  assert.equal(Mem.widestSlot(rows, "Slot"), "Slot", "the header when the names are shorter")
  assert.equal(Mem.widestSlot([{ populated: true, short: "BANK 0 · DIMM 0" }], "Slot"), "BANK 0 · DIMM 0")
  // No channel anywhere but a bank locator: that goes in front instead.
  const banks = { mem: { dimms: [
    { bank_locator: "BANK 0", locator: "DIMM 0", populated: false },
    { bank_locator: "BANK 1", locator: "DIMM 0", populated: false },
  ] } }
  assert.deepEqual(Mem.dimmRows(banks).map(r => r.slot), ["BANK 0 · DIMM 0", "BANK 1 · DIMM 0"])
  assert.deepEqual(Mem.dimmRows(banks).map(r => r.short), ["BANK 0 · DIMM 0", "BANK 1 · DIMM 0"], "no channel: no short name, the long one stands in")
  // Nothing to tell them apart: the locator stays.
  const bare = { mem: { dimms: [{ locator: "DIMM 0", populated: false }, { locator: "DIMM 0", populated: false }] } }
  assert.deepEqual(Mem.dimmRows(bare).map(r => r.slot), ["DIMM 0", "DIMM 0"])
  assert.equal(Mem.emptySlotsText(Mem.dimmRows(bare)), "2 empty slots: DIMM 0, DIMM 0")
})

test("speedText: configured first, then the rating it beats or the maximum it is under", () => {
  assert.equal(Mem.speedText(6400, 6400, 6000), "6400 (rated 6000)")
  assert.equal(Mem.speedText(4800, 6000, null), "4800 (max 6000)")
  assert.equal(Mem.speedText(6000, 6000, 6000), "6000", "at its rating and maximum: the number alone")
  assert.equal(Mem.speedText(4800, 6000, 6000), "4800 (max 6000)", "below its rating is not OC; the max says it can go higher")
  assert.equal(Mem.speedText(null, 6000, null), "6000")
  assert.equal(Mem.speedText(4800, null, null), "4800")
  assert.equal(Mem.speedText(null, null, null), "")
})

test("channelOf, slotNames, shortSlot, ratedFromPart, channelText", () => {
  assert.equal(Mem.channelOf({ bank_locator: "P0 CHANNEL B", locator: "DIMM 1" }), "B")
  assert.equal(Mem.channelOf({ bank_locator: "BANK 1", locator: "DIMM_A2" }), "A")
  assert.equal(Mem.channelOf({ bank_locator: "BANK 1", locator: "DIMM 1" }), "")
  assert.equal(Mem.channelOf(null), "")
  assert.deepEqual(Mem.slotNames([]), [])
  assert.equal(Mem.shortSlot({ bank_locator: "P0 CHANNEL B", locator: "DIMM 1" }), "B1")
  assert.equal(Mem.shortSlot({ bank_locator: "BANK 1", locator: "DIMM_A2" }), "A2")
  assert.equal(Mem.shortSlot({ bank_locator: "BANK 1", locator: "DIMM 1" }), "", "no channel to name")
  assert.equal(Mem.shortSlot(null), "")
  assert.deepEqual(Mem.shortSlotNames(rootInfo.mem.dimms), ["A1", "A2", "B1", "B2"])
  assert.deepEqual(Mem.shortSlotNames([{ bank_locator: "P0 CHANNEL A", locator: "DIMM 0" }, { bank_locator: "P0 CHANNEL A", locator: "DIMM 0" }]),
    ["Channel A · DIMM 0", "Channel A · DIMM 0"], "two slots sharing a short name: the long ones")
  assert.equal(Mem.ratedFromPart("UD5-6000"), 6000)
  assert.equal(Mem.ratedFromPart("CMK32GX5M2B5600C36"), 5600)
  assert.equal(Mem.ratedFromPart("KF560C36-16"), null)
  assert.equal(Mem.ratedFromPart("F5-6400J3239G16G"), 6400)
  assert.equal(Mem.ratedFromPart(""), null)
  assert.equal(Mem.ratedFromPart(null), null)
  assert.equal(Mem.channelText(boardInfo.mem.dimms), "single channel")
  assert.equal(Mem.channelText(rootInfo.mem.dimms), "dual channel")
  assert.equal(Mem.channelText([]), "")
  assert.equal(Mem.channelText([{ populated: true, locator: "DIMM 0" }]), "")
})

test("dimmHint: the Run-as-root note only without SMBIOS", () => {
  assert.equal(Mem.dimmHint(userInfo), "memory.dimms.root")
  assert.equal(Mem.dimmHint(null), "memory.dimms.root")
  assert.equal(Mem.dimmHint(rootInfo), "")
  assert.equal(Mem.dimmHint({ mem: { smbios_available: true, dimms: [] } }), "memory.dimms.none")
  assert.match(strings["memory.dimms.root"], /Run as root/)
  assert.ok(strings["memory.dimms.none"])
})

test("spdRows: part, type, JEDEC and EXPO/XMP speeds", () => {
  assert.deepEqual(Mem.spdRows(userInfo), [])
  const rows = Mem.spdRows(rootInfo)
  assert.equal(rows.length, 1)
  assert.deepEqual(rows[0], {
    slot: "1", part: "KF560C36BBEK2-16", type: "DDR5 SDRAM", vendor: "Kingston",
    jedec: "JEDEC 4800 MT/s", profiles: "EXPO 6000 / 5600 MT/s",
  })
})

test("memNote and memSummary pass the daemon's text through plain()", () => {
  assert.equal(Mem.memNote(userInfo), userInfo.mem.note)
  assert.equal(Mem.memNote({ mem: { note: "<x>" } }), "‹x›")
  assert.equal(Mem.memNote(null), "")
  assert.equal(Mem.memSummary(userInfo), userInfo.mem.summary)
  assert.equal(Mem.memSummary(null), "")
})

test("memCaption: sentence case, from SMBIOS when present: size, type-speed, slots, channels; no voltage", () => {
  assert.equal(Mem.memCaption(userInfo), "15.2 GiB · 4 slots")
  assert.equal(Mem.memCaption(rootInfo), "32 GiB · DDR5-4800 · 2 DIMMs in 4 slots · dual channel")
  // SMBIOS's configured voltage is the JEDEC nominal, not an EXPO kit's real VDD: left out.
  assert.equal(Mem.memCaption(boardInfo), "16 GiB · DDR5-6400 · 1 DIMM in 4 slots · 2×32-bit", "one DDR5 DIMM is two 32-bit subchannels, counted once")
  assert.equal(Mem.memCaption(null), "")
  assert.equal(Mem.memCaption({ mem: { meminfo_total_mib: 1024, slots_total: 0 } }), "1 GiB")
  // No channel, no type: each part is simply left out.
  const bare = { mem: { total_installed_mib: 8192, slots_total: 2, slots_populated: 1,
    dimms: [{ populated: true, locator: "DIMM 0", speed_mts: 3200 }] } }
  assert.equal(Mem.memCaption(bare), "8 GiB · 3200 MT/s · 1 DIMM in 2 slots")
})

test("usageRows: RAM, swap and VRAM with fractions, text and the urgent flag above 90 %", () => {
  const u = Mem.usageRows(status, userInfo)
  assert.equal(u.length, 3)
  assert.deepEqual(u[0], { key: "ram", frac: 0.767, value: "77 %", text: "11.7 / 15.2 GiB", urgent: false })
  assert.deepEqual(u[1], { key: "swap", frac: 4204 / 31182, value: "13 %", text: "4.1 / 30.5 GiB", urgent: false })
  assert.deepEqual(u[2], { key: "vram", frac: 7733 / 8192, value: "94 %", text: "7.6 / 8.0 GiB", urgent: true })
  // Without the VRAM size, the bar has no fraction but the text keeps the used figure.
  const noInfo = Mem.usageRows(status, null)
  assert.deepEqual(noInfo[2], { key: "vram", frac: null, value: "—", text: "7.6 GiB", urgent: false })
  // No swap: the row is dropped. Nothing at all: RAM only, empty.
  const noSwap = Mem.usageRows({ mem: { reading: { used_pct: 10, used_mib: 1024, total_mib: 10240, swap_total_mib: 0 } } }, null)
  assert.deepEqual(noSwap.map(r => r.key), ["ram"])
  assert.deepEqual(Mem.usageRows(null, null).map(r => r.key), ["ram"])
  assert.deepEqual(Mem.usageRows(null, null)[0], { key: "ram", frac: null, value: "—", text: "—", urgent: false })
})

test("memHeadline: RAM percent as the figure, the absolute figures in its label", () => {
  assert.deepEqual(Mem.memHeadline(status, "RAM"), { value: "77 %", valueLabel: "RAM", urgent: false })
  assert.deepEqual(Mem.memHeadline(null, "RAM"), { value: "—", valueLabel: "RAM", urgent: false })
  const full = { mem: { reading: { used_pct: 95, used_mib: 14800, total_mib: 15591 } } }
  assert.deepEqual(Mem.memHeadline(full, "RAM"), { value: "95 %", valueLabel: "RAM", urgent: true })
})

test("ramSeries: the RAM sparkline as percentages, NaN gaps for missing samples, clamped to the 0 to 100 band", () => {
  const hist = { history: { series: { mem_used_pct: [50, null, 52.5, "57.4", "junk", 120, -3] } } }
  assert.deepEqual(Mem.ramSeries(hist), [50, NaN, 52.5, 57.4, NaN, 100, 0])
  assert.deepEqual(Mem.ramSeries(status), [])
  assert.deepEqual(Mem.ramSeries(null), [])
  assert.deepEqual(Mem.ramSeries({ history: { series: { mem_used_pct: null } } }), [])
  // The daemon's shape: one sample a second, every value a percent.
  const live = Mem.ramSeries({ history: { series: { mem_used_pct: new Array(180).fill(57.4) } } })
  assert.equal(live.length, 180)
  assert.ok(live.every(v => v >= 0 && v <= 100))
})

test("the History hint is the window alone; the scale is on the chart", () => {
  const M = require("../Model.js")
  // The pushed status carries 120 samples at one a second (server.rs PUSH_HISTORY).
  const pushed = { history: { t: new Array(120).fill(0), series: { mem_used_pct: new Array(120).fill(1) } } }
  assert.equal(M.historySpan(pushed), "2 min")
  assert.equal(Mem.ramHistoryHint(pushed, M.historySpan(pushed)), "last 2 min")
  const young = { history: { t: new Array(45).fill(0), series: { mem_used_pct: new Array(45).fill(1) } } }
  assert.equal(Mem.ramHistoryHint(young, M.historySpan(young)), "last 45 s")
  assert.equal(Mem.ramHistoryHint({ history: { series: { mem_used_pct: [1] } } }, "1 s"), "", "one sample draws nothing")
  assert.equal(Mem.ramHistoryHint(null, ""), "")
  assert.equal(strings["memory.history"], "History")
  assert.equal(strings["memory.history.hint"].replace("%1", "2 min"), "last 2 min")
  assert.ok(strings["memory.history.hint"].length <= 30, "a section hint is one short fact")
  assert.equal(strings["memory.history.ceiling"], "100 %")
  assert.equal(strings["memory.history.mid"], undefined, "no unlabelled mid rule, no label for it")
})

test("ramEnd: the line's end label is the newest sample it ends on", () => {
  assert.deepEqual(Mem.ramEnd([50, 52.5, 59.3]), { value: 59.3, text: "59 %" })
  assert.deepEqual(Mem.ramEnd([50, 61.6, NaN]), { value: 61.6, text: "62 %" }, "a missing newest sample: the line ends on the last one drawn")
  assert.deepEqual(Mem.ramEnd(Mem.ramSeries({ history: { series: { mem_used_pct: [10, 120] } } })), { value: 100, text: "100 %" })
  assert.equal(Mem.ramEnd([NaN, NaN]), null)
  assert.equal(Mem.ramEnd([]), null)
  assert.equal(Mem.ramEnd(null), null)
})

test("peakIn: the line's highest point under a corner label", () => {
  const s = [10, 80, 20, 30, NaN, 40, 50, 60, 70, 90, 55]
  assert.equal(Mem.peakIn(s, 0, 0.1), 80, "the oldest tenth: samples 0 and 1")
  assert.equal(Mem.peakIn(s, 0, 0), 10)
  assert.equal(Mem.peakIn(s, 0.3, 0.5), 40, "a NaN gap is skipped")
  assert.equal(Mem.peakIn(s, 0, 1), 90)
  assert.equal(Mem.peakIn([], 0, 1), -Infinity)
  assert.equal(Mem.peakIn(null, 0, 1), -Infinity)
  assert.equal(Mem.peakIn([NaN], 0, 1), -Infinity)
})

test("hasExtraSeries: the chart stays RAM-only until the daemon records swap or VRAM", () => {
  assert.equal(Mem.hasExtraSeries({ history: { series: { mem_used_pct: [1, 2] } } }), false)
  assert.equal(Mem.hasExtraSeries({ history: { series: { mem_used_pct: [1, 2], swap_used_pct: [1, 2] } } }), true)
  assert.equal(Mem.hasExtraSeries({ history: { series: { vram_used_pct: [1] } } }), false, "one sample draws nothing")
  assert.equal(Mem.hasExtraSeries(null), false)
})

test("the timings line says the BIOS sets them and the panel does not read them, no more", () => {
  assert.equal(strings["memory.timings"], "Timings and memory clock are set in BIOS (EXPO/XMP); they aren't read here.")
  assert.ok(!/can't read/.test(strings["memory.timings"]), "ZenTimings reads the UMC registers: 'the OS can't' would overstate it")
})

test("usage bars: urgent only above 90 %, so the fill is the data tint until then", () => {
  assert.equal(Mem.URGENT_FRAC, 0.9)
  const at90 = Mem.usageRows({ mem: { reading: { used_pct: 90, used_mib: 9000, total_mib: 10000 } } }, null)[0]
  assert.equal(at90.urgent, false, "exactly 90 % is not yet urgent")
  const vram = Mem.usageRows({ gpu: { reading: { vram_used_mib: 7400 } } }, { gpu: { vram_bar_gib: 8 } })
  assert.equal(vram[1].key, "vram")
  assert.equal(vram[1].urgent, true, "VRAM above 90 % is urgent")
})

test("singleChannel: exactly one channel populated gets the half-bandwidth line", () => {
  assert.equal(Mem.singleChannel(boardInfo.mem.dimms), true, "this board: one DIMM on channel A")
  assert.equal(Mem.singleChannel(rootInfo.mem.dimms), false, "a pair on A and B")
  assert.equal(Mem.singleChannel([]), false)
  assert.equal(Mem.singleChannel([{ populated: true, locator: "DIMM 0" }]), false, "no channel named: nothing to say")
  assert.equal(Mem.singleChannel(Mem.dimmRows(boardInfo)), false, "rows, not SMBIOS entries: no locators to read")
  assert.equal(strings["memory.single"], "Single channel: one DIMM runs at half the bandwidth of two")
})

test("layoutText: one DDR5 DIMM by its subchannels, else the channel count", () => {
  const ddr5 = (bank) => ({ populated: true, memory_type: "DDR5", bank_locator: "P0 CHANNEL " + bank, locator: "DIMM 1" })
  assert.equal(Mem.layoutText([ddr5("A"), { populated: false }]), "1 DIMM (2×32-bit)")
  assert.equal(Mem.layoutText([ddr5("A"), ddr5("B")]), "dual channel", "the dual case is unchanged")
  assert.equal(Mem.layoutText([ddr5("A"), ddr5("A")]), "single channel", "two DIMMs sharing a channel")
  assert.equal(Mem.layoutText([{ ...ddr5("A"), memory_type: "DDR4" }]), "single channel", "one DDR4 DIMM is one 64-bit channel")
  assert.equal(Mem.layoutText([{ populated: true, memory_type: "DDR5", locator: "DIMM 0" }]), "1 DIMM (2×32-bit)", "no channel named: still one DDR5 DIMM")
  assert.equal(Mem.layoutText([]), "")
  assert.equal(Mem.layoutText(null), "")
})

test("usage rows: one pressure rule (above 90 %) for RAM, swap and VRAM; VRAM sized from the daemon without info.json", () => {
  const at = (ram, swap, vram) => Mem.usageRows({
    mem: { reading: { used_pct: ram * 100, used_mib: ram * 10000, total_mib: 10000, swap_total_mib: 1000, swap_used_mib: swap * 1000 } },
    gpu: { reading: { vram_used_mib: vram * 8192 } },
  }, { gpu: { vram_bar_gib: 8 } })
  assert.deepEqual(at(0.9, 0.9, 0.9).map(r => r.urgent), [false, false, false], "90 % exactly is not yet urgent")
  assert.deepEqual(at(0.91, 0.91, 0.91).map(r => r.urgent), [true, true, true], "past 90 %: all three alike")
  const daemonTotal = Mem.usageRows({ gpu: { reading: { vram_used_mib: 7733, vram_total_mib: 8192 } } }, null)
  assert.deepEqual(daemonTotal[1], { key: "vram", frac: 7733 / 8192, value: "94 %", text: "7.6 / 8.0 GiB", urgent: true })
  const pctOnly = Mem.usageRows({ gpu: { reading: { vram_used_mib: 7733, vram_used_pct: 50 } } }, null)
  assert.deepEqual(pctOnly[1], { key: "vram", frac: 0.5, value: "50 %", text: "7.6 GiB", urgent: false })
})

test("history rows: the VRAM series when the daemon records it, labels with the value urgent above 90 %", () => {
  const st = { history: { series: { mem_used_pct: [55, 57.2], vram_used_pct: [90, null, 96.4] } } }
  assert.deepEqual(Mem.vramSeries(st), [90, NaN, 96.4])
  assert.deepEqual(Mem.vramSeries({ history: { series: { mem_used_pct: [1, 2] } } }), [], "an older daemon: no VRAM row")
  assert.deepEqual(Mem.historyLabel("RAM", Mem.ramSeries(st)), { name: "RAM", value: "57 %", range: "55–57 %", urgent: false })
  assert.deepEqual(Mem.historyLabel("VRAM", Mem.vramSeries(st)), { name: "VRAM", value: "96 %", range: "90–96 %", urgent: true })
  assert.deepEqual(Mem.historyLabel("VRAM", []), { name: "VRAM", value: "", range: "", urgent: false })
  assert.equal(Mem.historyLabel("RAM", [57.2, 56.9, 57.4]).range, "57 %", "a flat window reads as one figure")
})

test("dimmTemps: a module's sensor reading, paired only when every module has one", () => {
  const st = (temps) => ({ mem: { reading: { dimm_temps: temps } } })
  assert.deepEqual(Mem.dimmTemps(st([{ dimm: "DIMM 1", slot: 1, temp: 43.4 }]), 1), ["43 °C"])
  assert.deepEqual(Mem.dimmTemps(st([{ dimm: "DIMM 3", slot: 3, temp: 45 }, { dimm: "DIMM 1", slot: 1, temp: 41 }]), 2), ["41 °C", "45 °C"], "slot order")
  assert.deepEqual(Mem.dimmTemps(st([{ dimm: "DIMM 1", slot: 1, temp: 43 }]), 2), ["", ""], "one reading for two modules: claim nothing")
  assert.deepEqual(Mem.dimmTemps(st([{ dimm: "DIMM 1", slot: 1, temp: null }]), 1), [""], "a sensor that has not read yet")
  assert.deepEqual(Mem.dimmTemps(st([]), 1), [""], "the live board: no sensors")
  assert.deepEqual(Mem.dimmTemps(null, 1), [""])
})

test("vramTopText: the program holding the most VRAM", () => {
  const st = { gpu: { procs: [
    { name: "Hyprland", vram_mib: 351 }, { name: "llama-server", vram_mib: 6856 }, { name: "<x>", vram_mib: 0 },
  ] } }
  assert.equal(Mem.vramTopText(st, "%1 holds %2 (GPU page)"), "llama-server holds 6.7 GiB (GPU page)")
  assert.equal(Mem.vramTopText({ gpu: { procs: [{ name: "<b>", vram_mib: 300.4 }] } }), "‹b› holds 300 MiB (GPU page)")
  assert.equal(Mem.vramTopText({ gpu: { procs: [{ name: "a", vram_mib: 0 }] } }), "")
  assert.equal(Mem.vramTopText({ gpu: {} }), "")
  assert.equal(Mem.vramTopText(null), "")
})
