require("./pragma.js")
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
  assert.equal(rows[1].speed, "6400", "above the part's rating: the tag names the rating, the cell stays the number")
  assert.equal(rows[1].oc, true)
  assert.equal(rows[0].oc, false)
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
})

test("speedText: configured first, then the rating it beats or the maximum it is under", () => {
  assert.equal(Mem.speedText(6400, 6400, 6000), "6400", "above the rating: the number alone, the row's tag says the rating")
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

test("memCaption: sentence case, from SMBIOS when present: size, type-speed, channels; no slot count, no voltage", () => {
  assert.equal(Mem.memCaption(userInfo), "15.2 GiB", "no SMBIOS without root: the size alone")
  assert.equal(Mem.memCaption(rootInfo), "32 GiB · DDR5-4800 · dual channel")
  // SMBIOS's configured voltage is the JEDEC nominal, not an EXPO kit's real VDD: left out.
  assert.equal(Mem.memCaption(boardInfo), "16 GiB · DDR5-6400 (above 6000 rating) · single channel", "this board: one DIMM on channel A")
  assert.equal(Mem.memCaption(null), "")
  assert.equal(Mem.memCaption({ mem: { meminfo_total_mib: 1024, slots_total: 0 } }), "1 GiB")
  // No channel named, no type: each part is simply left out, never guessed.
  const bare = { mem: { total_installed_mib: 8192, slots_total: 2, slots_populated: 1,
    dimms: [{ populated: true, locator: "DIMM 0", speed_mts: 3200 }] } }
  assert.equal(Mem.memCaption(bare), "8 GiB · 3200 MT/s")
  assert.equal(Mem.layoutText, undefined, "no subchannel wording: the channel fact only")
})

test("usageRows: RAM, swap and VRAM with fractions, the figure and the percent; no pressure flag", () => {
  const u = Mem.usageRows(status, userInfo)
  assert.equal(u.length, 3)
  assert.deepEqual(u[0], { key: "ram", frac: 0.767, value: "77 %", text: "11.7 / 15.2 GiB", used: "11.7", total: "15.2 GiB" })
  assert.deepEqual(u[1], { key: "swap", frac: 4204 / 31182, value: "13 %", text: "4.1 / 30.5 GiB", used: "4.1", total: "30.5 GiB" })
  assert.deepEqual(u[2], { key: "vram", frac: 7733 / 8192, value: "94 %", text: "7.6 / 8.0 GiB", used: "7.6", total: "8.0 GiB" })
  // Without the VRAM size, the bar has no fraction but the text keeps the used figure.
  const noInfo = Mem.usageRows(status, null)
  assert.deepEqual(noInfo[2], { key: "vram", frac: null, value: "—", text: "7.6 GiB", used: "7.6 GiB", total: "" })
  // No swap: the row is dropped. Nothing at all: RAM only, empty.
  const noSwap = Mem.usageRows({ mem: { reading: { used_pct: 10, used_mib: 1024, total_mib: 10240, swap_total_mib: 0 } } }, null)
  assert.deepEqual(noSwap.map(r => r.key), ["ram"])
  assert.deepEqual(Mem.usageRows(null, null).map(r => r.key), ["ram"])
  assert.deepEqual(Mem.usageRows(null, null)[0], { key: "ram", frac: null, value: "—", text: "—", used: "—", total: "" })
})

test("figureSides: a usage figure split at its slash, so the rows line up on it", () => {
  assert.deepEqual(Mem.figureSides("8.7 / 15.2 GiB"), { used: "8.7", total: "15.2 GiB" })
  assert.deepEqual(Mem.figureSides("0.9 GiB"), { used: "0.9 GiB", total: "" })
  assert.deepEqual(Mem.figureSides(null), { used: "", total: "" })
})

test("the timings note (the Modules heading's info) says the BIOS sets them and the panel does not read them, no more", () => {
  assert.equal(strings["memory.history"], undefined, "no History section: the Overview has the RAM history")
  assert.equal(strings["memory.history.hint"], undefined)
  assert.equal(strings["memory.history.ceiling"], undefined)
  assert.equal(strings["memory.timings"], "Timings and memory clock are set in BIOS (EXPO/XMP); they aren't read here.")
  assert.ok(!/can't read/.test(strings["memory.timings"]), "ZenTimings reads the UMC registers: 'the OS can't' would overstate it")
})

test("usage bars: no pressure colour, a full bar is the data tint like any other", () => {
  assert.equal(Mem.URGENT_FRAC, undefined)
  const at90 = Mem.usageRows({ mem: { reading: { used_pct: 90, used_mib: 9000, total_mib: 10000 } } }, null)[0]
  assert.equal(at90.urgent, undefined)
  const vram = Mem.usageRows({ gpu: { reading: { vram_used_mib: 7400 } } }, { gpu: { vram_bar_gib: 8 } })
  assert.equal(vram[1].key, "vram")
  assert.equal(vram[1].urgent, undefined, "VRAM above 90 % is llama-server working as intended, not a fault")
})

test("singleChannel: exactly one channel populated gets the half-bandwidth line", () => {
  assert.equal(Mem.singleChannel(boardInfo.mem.dimms), true, "this board: one DIMM on channel A")
  assert.equal(Mem.singleChannel(rootInfo.mem.dimms), false, "a pair on A and B")
  assert.equal(Mem.singleChannel([]), false)
  assert.equal(Mem.singleChannel([{ populated: true, locator: "DIMM 0" }]), false, "no channel named: nothing to say")
  assert.equal(Mem.singleChannel(Mem.dimmRows(boardInfo)), false, "rows, not SMBIOS entries: no locators to read")
  assert.equal(strings["memory.single"], "Single channel: one DIMM runs at half the bandwidth of two")
})

test("channelText: the channels the populated slots make, nothing when SMBIOS does not name them", () => {
  const ddr5 = (bank) => ({ populated: true, memory_type: "DDR5", bank_locator: "P0 CHANNEL " + bank, locator: "DIMM 1" })
  assert.equal(Mem.channelText([ddr5("A"), { populated: false }]), "single channel")
  assert.equal(Mem.channelText([ddr5("A"), ddr5("B")]), "dual channel")
  assert.equal(Mem.channelText([ddr5("A"), ddr5("A")]), "single channel", "two DIMMs sharing a channel")
  assert.equal(Mem.channelText([{ populated: true, memory_type: "DDR5", locator: "DIMM 0" }]), "", "no channel named: no guess")
  assert.equal(Mem.channelText([]), "")
  assert.equal(Mem.channelText(null), "")
})

test("usage rows: RAM, swap and VRAM alike; VRAM sized from the daemon without info.json", () => {
  const at = (ram, swap, vram) => Mem.usageRows({
    mem: { reading: { used_pct: ram * 100, used_mib: ram * 10000, total_mib: 10000, swap_total_mib: 1000, swap_used_mib: swap * 1000 } },
    gpu: { reading: { vram_used_mib: vram * 8192 } },
  }, { gpu: { vram_bar_gib: 8 } })
  assert.deepEqual(at(0.91, 0.91, 0.91).map(r => r.value), ["91 %", "91 %", "91 %"], "past 90 %: all three alike, none urgent")
  assert.ok(at(0.91, 0.91, 0.91).every(r => !("urgent" in r)))
  const daemonTotal = Mem.usageRows({ gpu: { reading: { vram_used_mib: 7733, vram_total_mib: 8192 } } }, null)
  assert.deepEqual(daemonTotal[1], { key: "vram", frac: 7733 / 8192, value: "94 %", text: "7.6 / 8.0 GiB", used: "7.6", total: "8.0 GiB" })
  const pctOnly = Mem.usageRows({ gpu: { reading: { vram_used_mib: 7733, vram_used_pct: 50 } } }, null)
  assert.deepEqual(pctOnly[1], { key: "vram", frac: 0.5, value: "50 %", text: "7.6 GiB", used: "7.6 GiB", total: "" })
})

test("without Resizable BAR its size is not the card's", () => {
  const vram = Mem.usageRows({ gpu: { reading: { vram_used_mib: 3300 } } }, { gpu: { resizable_bar: false, vram_bar_gib: 0.3 } })
    .find(r => r.key === "vram")
  assert.equal(vram.text, "3.2 GiB")
  assert.equal(vram.frac, null)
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

// status.mem.timings as the daemon sends it on this machine: MCLK and the
// primary timings from the memory controller, UCLK/FCLK unknown (only in
// the PM table, at a place the daemon does not know).
const timings = {
  source: "umc", error: null, channels: [0], consistent: true,
  mclk_mhz: 3200, mts: 6400, uclk_mhz: null, fclk_mhz: null, uclk_ratio: null, uclk_gt_fclk: true,
  cl: 32, trcd: 39, trcd_wr: 39, trp: 39, tras: 102, trc: 141, trfc: 944, trfc2: 512, trfc_ns: 295,
  cmd_rate: "1T", gdm: false,
  checks: { smbios_mts: 6400, speed_matches: true, trc_matches: true },
  unknown: { uclk_mhz: "needs the SMU power table", fclk_mhz: "needs the SMU power table", uclk_ratio: "needs the SMU power table" },
}

// Segments parts as the plain line they draw ("·" and parts one space apart).
const line = (parts) => parts.map(p => p[0]).join(" ")

test("timingSummary: the Timings section's closed line, CL · speed · command rate", () => {
  assert.equal(line(Mem.timingSummary({ mem: { timings } })), "CL 32 · 6400 MT/s · 1T")
  assert.deepEqual(Mem.timingSummary({ mem: { timings } }), [["CL", "w"], ["32", "n"], ["·", "w"], ["6400", "n"], ["MT/s", "w"], ["·", "w"], ["1T", "n"]])
  // A part that did not decode is left out; the speed falls back to SMBIOS.
  assert.equal(line(Mem.timingSummary({ mem: { mts: 6000, timings: { ...timings, cl: null, mts: null, cmd_rate: null } } })), "6000 MT/s")
  assert.deepEqual(Mem.timingSummary({ mem: {} }), [], "an older daemon")
})

test("timingRows: the clocks with unknown ones as a dash, the timings that decoded, tRFC in ns, 1T/2T and GDM", () => {
  const w = { gdmOn: strings["memory.timings.gdm.on"], gdmOff: strings["memory.timings.gdm.off"] }
  const r = Mem.timingRows({ mem: { timings } }, w)
  assert.equal(line(r.clocks), "MCLK 3200 · UCLK \u2014 · FCLK \u2014")
  assert.equal(line(r.primary), "CL 32 · tRCD 39 · tRP 39 · tRAS 102 · tRC 141")
  assert.equal(line(r.more), "tRFC 944 (295 ns) · 1T · GDM off")
  assert.equal(r.unknown, true)
  assert.doesNotMatch(strings["memory.timings.unknown"], /doesn't let/, "the table is read where ryzen_smu is loaded")
  // Figures in the mono, words and units in the sans.
  assert.deepEqual(r.more.slice(0, 4), [["tRFC", "w"], ["944", "n"], ["(295", "n"], ["ns)", "w"]])
  // Everything known: UCLK carries its ratio.
  const all = Mem.timingRows({ mem: { timings: { ...timings, uclk_mhz: 3200, uclk_ratio: "1:1", fclk_mhz: 2000, gdm: true, cmd_rate: "2T" } } }, w)
  assert.equal(line(all.clocks), "MCLK 3200 · UCLK 3200 (1:1) · FCLK 2000")
  assert.equal(line(all.more), "tRFC 944 (295 ns) · 2T · GDM on")
  assert.equal(all.unknown, false)
  // An unknown timing is left out, not shown as a guess.
  const some = Mem.timingRows({ mem: { timings: { ...timings, trc: null, trfc: null, trfc_ns: null, gdm: null, cmd_rate: "3T" } } }, w)
  assert.equal(line(some.primary), "CL 32 · tRCD 39 · tRP 39 · tRAS 102")
  assert.deepEqual(some.more, [])
})

test("timingRows: nothing when the daemon could not read the controller", () => {
  assert.equal(Mem.timingRows(null), null)
  assert.equal(Mem.timingRows({ mem: {} }), null, "an older daemon")
  assert.equal(Mem.timingRows({ mem: { timings: { source: null, error: "SMN access (needs root): denied" } } }), null)
  const none = { ...timings, mclk_mhz: null, cl: null, trcd: null, trcd_wr: null, trp: null, tras: null, trc: null, trfc: null, cmd_rate: null, gdm: null }
  assert.equal(Mem.timingRows({ mem: { timings: none } }), null, "decoded nothing")
})
