//! DDR5 memory clock and primary timings, read from the memory
//! controllers (UMCs) the way ZenTimings does on Windows, written in Rust
//! from the register layout that irusanov/ZenStates-Core documents
//! (GPL-3.0; no code copied) and the Linux amd64_edac driver.
//!
//! **Read-only.** Every access is an SMN *read* through the host bridge's
//! index/data pair ([`crate::smu::Smn`], the SMN lock held per read): the
//! index register is set to the address and the data register is read. No
//! SMN address is ever written and no SMU command is sent. The values are
//! set by the BIOS at boot and do not change while the system runs, so the
//! daemon reads them once.
//!
//! Layout (Zen 4 client: Raphael, Phoenix, Phoenix 2, Hawk Point — family
//! 19h models 60h–7Fh), per UMC at SMN `0x50000 + (n << 20)`, n = 0..3:
//!
//! | offset | register             | fields used                                   |
//! |--------|----------------------|-----------------------------------------------|
//! | 0x000–0x00C | CS base address | bit 0: chip select enabled (amd64_edac)       |
//! | 0x100  | UmcCfg               | [2:0] DRAM type, 1 = DDR5 (amd64_edac)        |
//! | 0x104  | SdpCtrl              | bit 31: UMC initialised (amd64_edac)          |
//! | 0x200  | DramConfiguration    | [15:0] MEMCLK ratio ×100 (× BCLK = MHz), 17 Cmd2T, 18 GDM, [27:26] WCK ratio (LPDDR5), 31 UclkGtFclk |
//! | 0x204  | DramTiming1          | [5:0] tCL, [14:8] tRAS, [21:16] tRCD-RD, [29:24] tRCD-WR |
//! | 0x208  | DramTiming2          | [7:0] tRC, [21:16] tRP                        |
//! | 0x260–0x26C | tRFC, one per rank slot | [15:0] tRFC1, [31:16] tRFC2         |
//!
//! UCLK and FCLK are not in the UMC: every public tool takes them from the
//! SMU power-metrics table. The daemon knows only the limits' places in it
//! (smu.rs), so they are reported as unknown rather than inferred. Every
//! field is range-checked, the clock is cross-checked against the speed
//! SMBIOS reports, and anything that fails a check is unknown, never a
//! guess.

use crate::smu::Smn;
use crate::util::Sys;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;

/// What `Timings::source` says when the values came from the UMC registers.
pub const SOURCE: &str = "umc";

const UMC_BASE: u32 = 0x5_0000;
const UMC_STRIDE: u32 = 1 << 20;
/// amd64_edac: four UMCs on family 19h models 70h–7Fh.
const MAX_UMC: u8 = 4;
/// The MEMCLK ratio counts in reference clocks. BCLK is 100 MHz unless the
/// board overclocks it; the SMBIOS cross-check catches it if it does.
const BCLK_MHZ: f64 = 100.0;

pub mod reg {
    pub const CS_BASE: [u32; 4] = [0x000, 0x004, 0x008, 0x00C];
    pub const UMC_CFG: u32 = 0x100;
    pub const SDP_CTRL: u32 = 0x104;
    pub const DRAM_CFG: u32 = 0x200;
    pub const TIMING1: u32 = 0x204;
    pub const TIMING2: u32 = 0x208;
    pub const TRFC: [u32; 4] = [0x260, 0x264, 0x268, 0x26C];
}

/// Every offset read per UMC (after SDP_CTRL, which decides whether the
/// UMC exists at all).
const OFFSETS: [u32; 13] = [
    reg::CS_BASE[0],
    reg::CS_BASE[1],
    reg::CS_BASE[2],
    reg::CS_BASE[3],
    reg::UMC_CFG,
    reg::DRAM_CFG,
    reg::TIMING1,
    reg::TIMING2,
    reg::TRFC[0],
    reg::TRFC[1],
    reg::TRFC[2],
    reg::TRFC[3],
    reg::SDP_CTRL,
];

/// A UMC with this layout: AMD family 19h, models 60h–7Fh (Zen 4 client,
/// DDR5). Other CPUs are not read at all.
pub fn supported(vendor: &str, family: u32, model: u32) -> bool {
    vendor == "AuthenticAMD" && family == 0x19 && (0x60..=0x7F).contains(&model)
}

/// SMN reads only; [`Smn`] is the real thing, the tests use a map.
pub trait SmnRead {
    fn read(&self, addr: u32) -> std::io::Result<u32>;
}

impl SmnRead for Smn {
    fn read(&self, addr: u32) -> std::io::Result<u32> {
        Smn::read(self, addr)
    }
}

/// One UMC's registers by offset; a read that failed is absent.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct UmcRegs {
    pub umc: u8,
    pub regs: BTreeMap<u32, u32>,
}

impl UmcRegs {
    fn get(&self, off: u32) -> Option<u32> {
        self.regs.get(&off).copied()
    }

    fn bits(&self, off: u32, hi: u32, lo: u32) -> Option<u32> {
        self.get(off).map(|v| (v >> lo) & ((1u32 << (hi - lo + 1)) - 1))
    }

    /// Initialised (SdpCtrl bit 31) with at least one chip select enabled.
    pub fn populated(&self) -> bool {
        let init = self.get(reg::SDP_CTRL).is_some_and(|v| v != u32::MAX && v & (1 << 31) != 0);
        let cs = reg::CS_BASE.iter().any(|o| self.get(*o).is_some_and(|v| v != u32::MAX && v & 1 != 0));
        init && cs
    }

    /// The registers the decoded values come from, to tell channels apart.
    fn timing_key(&self) -> [Option<u32>; 7] {
        [
            self.get(reg::DRAM_CFG),
            self.get(reg::TIMING1),
            self.get(reg::TIMING2),
            self.get(reg::TRFC[0]),
            self.get(reg::TRFC[1]),
            self.get(reg::TRFC[2]),
            self.get(reg::TRFC[3]),
        ]
    }
}

/// Read every UMC's registers. A UMC whose SdpCtrl cannot be read or reads
/// all ones (no such UMC) is skipped without reading the rest.
pub fn read_regs(smn: &dyn SmnRead) -> Vec<UmcRegs> {
    let mut out = Vec::new();
    for umc in 0..MAX_UMC {
        let base = UMC_BASE + u32::from(umc) * UMC_STRIDE;
        match smn.read(base + reg::SDP_CTRL) {
            Ok(v) if v != u32::MAX => {}
            _ => continue,
        }
        let mut r = UmcRegs { umc, regs: BTreeMap::new() };
        for off in OFFSETS {
            if let Ok(v) = smn.read(base + off) {
                r.regs.insert(off, v);
            }
        }
        out.push(r);
    }
    out
}

/// The raw values for the info page, keyed by absolute SMN address, so a
/// decode can be checked by hand ("umc0" → {"0x50200": "0x00000c80"}).
pub fn raw_json(umcs: &[UmcRegs]) -> Value {
    let mut m = serde_json::Map::new();
    for u in umcs {
        let base = UMC_BASE + u32::from(u.umc) * UMC_STRIDE;
        let regs: serde_json::Map<String, Value> =
            u.regs.iter().map(|(o, v)| (format!("{:#07x}", base + o), json!(format!("{v:#010x}")))).collect();
        m.insert(format!("umc{}", u.umc), Value::Object(regs));
    }
    Value::Object(m)
}

/// What the checks found.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct Checks {
    /// The configured speed SMBIOS reports, MT/s.
    pub smbios_mts: Option<u32>,
    /// The UMC's MEMCLK × 2 agrees with SMBIOS (within 1 %).
    pub speed_matches: Option<bool>,
    /// tRC = tRAS + tRP (± 2), as the BIOS normally sets it: a sign the
    /// three fields are decoded from the right bits.
    pub trc_matches: Option<bool>,
}

/// Clocks (MHz) and timings (memory clocks). `None` = unknown, with the
/// reason in `unknown`.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct Timings {
    /// [`SOURCE`] when decoded from the UMC registers; null when nothing
    /// could be read (`error` says why).
    pub source: Option<String>,
    pub error: Option<String>,
    /// The populated UMCs the values come from.
    pub channels: Vec<u8>,
    /// Every populated UMC holds the same values (false: the first is shown).
    pub consistent: Option<bool>,
    pub mclk_mhz: Option<u32>,
    pub mts: Option<u32>,
    pub uclk_mhz: Option<u32>,
    pub fclk_mhz: Option<u32>,
    /// UCLK:MCLK, "1:1" or "1:2".
    pub uclk_ratio: Option<String>,
    /// DramConfiguration bit 31 as read ("UCLK above FCLK"); not used to
    /// infer the UCLK ratio.
    pub uclk_gt_fclk: Option<bool>,
    pub cl: Option<u32>,
    pub trcd: Option<u32>,
    pub trcd_wr: Option<u32>,
    pub trp: Option<u32>,
    pub tras: Option<u32>,
    pub trc: Option<u32>,
    pub trfc: Option<u32>,
    pub trfc2: Option<u32>,
    pub trfc_ns: Option<u32>,
    /// "1T" or "2T".
    pub cmd_rate: Option<String>,
    pub gdm: Option<bool>,
    pub checks: Checks,
    /// Field → why it is unknown.
    pub unknown: BTreeMap<String, String>,
}

impl Timings {
    pub fn failed(error: impl Into<String>) -> Timings {
        Timings { error: Some(error.into()), ..Default::default() }
    }
}

const IN_PM_TABLE: &str = "only in the SMU power table, at a place the daemon does not know";

/// A field in range, else unknown with the reason.
fn ranged(
    unknown: &mut BTreeMap<String, String>,
    name: &'static str,
    v: Option<u32>,
    clocks: (u32, u32),
    ns: Option<(f64, f64, f64)>,
) -> Option<u32> {
    let Some(v) = v else {
        unknown.insert(name.into(), "register not readable".into());
        return None;
    };
    if v < clocks.0 || v > clocks.1 {
        unknown.insert(name.into(), format!("{v} clocks is outside {}–{}", clocks.0, clocks.1));
        return None;
    }
    // (MCLK MHz, min ns, max ns)
    if let Some((mclk, lo, hi)) = ns {
        let t = f64::from(v) * 1000.0 / mclk;
        if t < lo || t > hi {
            unknown.insert(name.into(), format!("{v} clocks is {t:.1} ns, outside {lo}–{hi} ns"));
            return None;
        }
    }
    Some(v)
}

/// Decode the registers into clocks and timings (pure). `smbios_mts` is
/// the configured speed SMBIOS reports, the cross-check for the clock.
pub fn decode(umcs: &[UmcRegs], smbios_mts: Option<u32>) -> Timings {
    let populated: Vec<&UmcRegs> = umcs.iter().filter(|u| u.populated()).collect();
    let Some(first) = populated.first().copied() else {
        return Timings::failed(if umcs.is_empty() {
            "no memory controller answered".to_string()
        } else {
            "no populated memory channel in the controller registers".to_string()
        });
    };
    match first.bits(reg::UMC_CFG, 2, 0) {
        Some(1) => {}
        Some(t) => return Timings::failed(format!("memory type {t} is not DDR5; only DDR5 is decoded")),
        None => return Timings::failed("memory type register not readable"),
    }

    let mut t = Timings {
        source: Some(SOURCE.into()),
        channels: populated.iter().map(|u| u.umc).collect(),
        consistent: Some(populated.iter().all(|u| u.timing_key() == first.timing_key())),
        ..Default::default()
    };
    let unk = &mut t.unknown;
    t.checks.smbios_mts = smbios_mts;

    // ---- clocks ----
    let ratio = first.bits(reg::DRAM_CFG, 15, 0);
    let wck = first.bits(reg::DRAM_CFG, 27, 26);
    match (ratio, wck) {
        (Some(r), Some(0)) if r > 0 => {
            let mclk = (f64::from(r) / 100.0 * BCLK_MHZ).round() as u32;
            let mts = mclk * 2;
            let matches = smbios_mts.map(|s| mts.abs_diff(s) * 100 <= s.max(1));
            t.checks.speed_matches = matches;
            if !(1600..=5000).contains(&mclk) {
                unk.insert("mclk_mhz".into(), format!("{mclk} MHz is outside the DDR5 range"));
            } else if matches == Some(false) {
                unk.insert("mclk_mhz".into(), format!("the controller says {mts} MT/s, SMBIOS {} MT/s", smbios_mts.unwrap_or(0)));
            } else {
                t.mclk_mhz = Some(mclk);
                t.mts = Some(mts);
            }
        }
        (Some(_), Some(w)) if w != 0 => {
            unk.insert("mclk_mhz".into(), "LPDDR5 WCK mode; only DDR5 is decoded".into());
        }
        _ => {
            unk.insert("mclk_mhz".into(), "ratio register not readable or zero".into());
        }
    }
    if t.mts.is_none() {
        unk.insert("mts".into(), "follows MCLK".into());
    }
    t.uclk_gt_fclk = first.bits(reg::DRAM_CFG, 31, 31).map(|b| b == 1);
    for f in ["uclk_mhz", "fclk_mhz", "uclk_ratio"] {
        unk.insert(f.into(), IN_PM_TABLE.into());
    }
    t.cmd_rate = first.bits(reg::DRAM_CFG, 17, 17).map(|b| if b == 1 { "2T" } else { "1T" }.to_string());
    t.gdm = first.bits(reg::DRAM_CFG, 18, 18).map(|b| b == 1);

    // ---- primary timings ----
    // Bounds hold for any DDR5 from 3200 to 10000 MT/s, loose or tight;
    // the ns window applies when the clock is known.
    let ns = |lo: f64, hi: f64| t.mclk_mhz.map(|m| (f64::from(m), lo, hi));
    let (ns_cas, ns_ras, ns_rc, ns_rfc) = (ns(6.0, 30.0), ns(20.0, 80.0), ns(30.0, 120.0), ns(90.0, 1000.0));
    t.cl = ranged(unk, "cl", first.bits(reg::TIMING1, 5, 0), (12, 63), ns_cas);
    t.tras = ranged(unk, "tras", first.bits(reg::TIMING1, 14, 8), (16, 127), ns_ras);
    t.trcd = ranged(unk, "trcd", first.bits(reg::TIMING1, 21, 16), (12, 63), ns_cas);
    t.trcd_wr = ranged(unk, "trcd_wr", first.bits(reg::TIMING1, 29, 24), (12, 63), ns_cas);
    t.trp = ranged(unk, "trp", first.bits(reg::TIMING2, 21, 16), (12, 63), ns_cas);
    t.trc = ranged(unk, "trc", first.bits(reg::TIMING2, 7, 0), (28, 255), ns_rc);
    if let (Some(rc), Some(ras)) = (t.trc, t.tras)
        && rc < ras
    {
        unk.insert("trc".into(), format!("{rc} is below tRAS {ras}"));
        t.trc = None;
    }
    if let (Some(rc), Some(ras), Some(rp)) = (t.trc, t.tras, t.trp) {
        t.checks.trc_matches = Some(rc.abs_diff(ras + rp) <= 2);
    }

    // ---- refresh ----
    // One tRFC register per rank slot; the unused ones read 0 or the reset
    // value 0x00C00138 (ZenTimings skips the same two).
    let trfc = reg::TRFC.iter().filter_map(|o| first.get(*o)).find(|v| *v != 0 && *v != 0x00C0_0138);
    match trfc {
        Some(v) => {
            t.trfc = ranged(unk, "trfc", Some(v & 0xFFFF), (100, 4000), ns_rfc);
            t.trfc2 = ranged(unk, "trfc2", Some(v >> 16), (60, 4000), None);
            t.trfc_ns = match (t.trfc, t.mclk_mhz) {
                (Some(c), Some(m)) => Some((f64::from(c) * 1000.0 / f64::from(m)).round() as u32),
                _ => None,
            };
        }
        None => {
            unk.insert("trfc".into(), "no programmed tRFC register".into());
        }
    }
    if t.trfc_ns.is_none() {
        unk.insert("trfc_ns".into(), "needs tRFC and MCLK".into());
    }
    t
}

/// Read and decode on this machine: only on a supported CPU, only reads.
pub fn read(sys: &Sys, vendor: &str, family: u32, model: u32, smbios_mts: Option<u32>) -> (Timings, Vec<UmcRegs>) {
    if !supported(vendor, family, model) {
        return (Timings::failed(format!("no UMC layout for {vendor} family {family:#x} model {model:#x}")), Vec::new());
    }
    let smn = match Smn::open(sys) {
        Ok(s) => s,
        Err(e) => return (Timings::failed(format!("SMN access (needs root): {e}")), Vec::new()),
    };
    let regs = read_regs(&smn);
    (decode(&regs, smbios_mts), regs)
}

/// Two lines for the CLI: clocks, then timings; "?" where unknown.
pub fn lines(t: &Timings) -> Vec<String> {
    if t.source.is_none() {
        return vec![format!("timings unavailable: {}", t.error.as_deref().unwrap_or("not read"))];
    }
    let q = |v: Option<u32>| v.map(|x| x.to_string()).unwrap_or_else(|| "?".into());
    let mut clocks = format!("MCLK {}", q(t.mclk_mhz));
    if let Some(m) = t.mts {
        clocks.push_str(&format!(" ({m} MT/s)"));
    }
    clocks.push_str(&format!(" · UCLK {}", q(t.uclk_mhz)));
    if let Some(r) = &t.uclk_ratio {
        clocks.push_str(&format!(" ({r})"));
    }
    clocks.push_str(&format!(" · FCLK {}", q(t.fclk_mhz)));
    let mut tim = format!("CL {} · tRCD {} · tRP {} · tRAS {} · tRC {} · tRFC {}", q(t.cl), q(t.trcd), q(t.trp), q(t.tras), q(t.trc), q(t.trfc));
    if let Some(ns) = t.trfc_ns {
        tim.push_str(&format!(" ({ns} ns)"));
    }
    if let Some(c) = &t.cmd_rate {
        tim.push_str(&format!(" · {c}"));
    }
    let mut out = vec![clocks, tim];
    if t.uclk_mhz.is_none() || t.fclk_mhz.is_none() {
        out.push(format!("UCLK, FCLK: {IN_PM_TABLE}"));
    }
    if t.consistent == Some(false) {
        out.push("channels differ; the first populated one is shown".into());
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::io;

    /// DDR5-6000 30-38-38-96, tRC 134, tRFC 884 / 480, 1T, GDM off: a
    /// typical EXPO setting, encoded per the layout in the module doc.
    fn expo6000(umc: u8) -> UmcRegs {
        let mut r = BTreeMap::new();
        r.insert(0x000, 0x0000_0001); // CS0 enabled
        r.insert(0x004, 0x0000_0000);
        r.insert(0x008, 0x0000_0000);
        r.insert(0x00C, 0x0000_0000);
        r.insert(0x100, 0x0000_0201); // DDR5, BL16
        r.insert(0x104, 0x8000_0000); // SDP init
        r.insert(0x200, 0x8001_0BB8); // UclkGtFclk, BankGroupEn, ratio 3000
        r.insert(0x204, (38 << 24) | (38 << 16) | (96 << 8) | 30);
        r.insert(0x208, (38 << 24) | (38 << 16) | (0x5C << 8) | 134);
        r.insert(0x260, 0x00C0_0138); // reset value: skipped
        r.insert(0x264, (480 << 16) | 884);
        r.insert(0x268, 0);
        r.insert(0x26C, 0);
        UmcRegs { umc, regs: r }
    }

    fn set(mut u: UmcRegs, off: u32, v: u32) -> UmcRegs {
        u.regs.insert(off, v);
        u
    }

    #[test]
    fn decodes_a_ddr5_6000_expo_channel() {
        let t = decode(&[expo6000(0)], Some(6000));
        assert_eq!(t.source.as_deref(), Some(SOURCE));
        assert_eq!(t.error, None);
        assert_eq!(t.channels, vec![0]);
        assert_eq!((t.mclk_mhz, t.mts), (Some(3000), Some(6000)));
        assert_eq!((t.cl, t.trcd, t.trcd_wr, t.trp, t.tras, t.trc), (Some(30), Some(38), Some(38), Some(38), Some(96), Some(134)));
        assert_eq!((t.trfc, t.trfc2, t.trfc_ns), (Some(884), Some(480), Some(295)));
        assert_eq!((t.cmd_rate.as_deref(), t.gdm, t.uclk_gt_fclk), (Some("1T"), Some(false), Some(true)));
        assert_eq!(t.checks, Checks { smbios_mts: Some(6000), speed_matches: Some(true), trc_matches: Some(true) });
        // UCLK and FCLK are never guessed.
        assert_eq!((t.uclk_mhz, t.fclk_mhz, t.uclk_ratio.as_deref()), (None, None, None));
        assert!(t.unknown.contains_key("uclk_mhz") && t.unknown.contains_key("fclk_mhz") && t.unknown.contains_key("uclk_ratio"));
        assert!(!t.unknown.contains_key("cl") && !t.unknown.contains_key("trfc"));
    }

    #[test]
    fn jedec_6400_loose_timings_stay_in_range() {
        // DDR5-6400 JEDEC-like 52-52-52-103, tRC 155, tRFC 944 (295 ns at 3200).
        let u = expo6000(1);
        let u = set(u, 0x200, 0x0001_0C80);
        let u = set(u, 0x204, (52 << 24) | (52 << 16) | (103 << 8) | 52);
        let u = set(u, 0x208, (52 << 16) | 155);
        let u = set(u, 0x264, (512 << 16) | 944);
        let t = decode(&[u], Some(6400));
        assert_eq!((t.mclk_mhz, t.mts), (Some(3200), Some(6400)));
        assert_eq!((t.cl, t.trcd, t.trp, t.tras, t.trc), (Some(52), Some(52), Some(52), Some(103), Some(155)));
        assert_eq!(t.trfc_ns, Some(295));
        assert_eq!(t.checks.trc_matches, Some(true));
        assert_eq!(t.uclk_gt_fclk, Some(false));
    }

    #[test]
    fn a_clock_that_disagrees_with_smbios_is_unknown() {
        let t = decode(&[expo6000(0)], Some(6400));
        assert_eq!((t.mclk_mhz, t.mts), (None, None));
        assert_eq!(t.checks.speed_matches, Some(false));
        assert!(t.unknown["mclk_mhz"].contains("SMBIOS"));
        // Timings still decode; their ns window is skipped without a clock.
        assert_eq!(t.cl, Some(30));
        assert_eq!(t.trfc_ns, None);
        // Without SMBIOS the clock stands on its range check alone.
        let t = decode(&[expo6000(0)], None);
        assert_eq!((t.mclk_mhz, t.checks.speed_matches), (Some(3000), None));
    }

    #[test]
    fn out_of_range_fields_are_unknown_not_wrong() {
        // CL 0, tRAS 5, tRC below tRAS: garbage reads.
        let u = set(expo6000(0), 0x204, (38 << 24) | (38 << 16) | (5 << 8));
        let t = decode(&[u], Some(6000));
        assert_eq!((t.cl, t.tras), (None, None));
        assert_eq!(t.trcd, Some(38));
        assert!(t.unknown["cl"].contains("outside"));
        assert_eq!(t.checks.trc_matches, None);
        let u = set(expo6000(0), 0x208, (38 << 16) | 92);
        let t = decode(&[u], Some(6000));
        assert_eq!(t.trc, None);
        assert!(t.unknown["trc"].contains("below tRAS"));
        // A clock far outside DDR5 is unknown even without SMBIOS.
        let t = decode(&[set(expo6000(0), 0x200, 0x0000_0064)], None);
        assert_eq!(t.mclk_mhz, None);
        // A tRFC of 50 ns at 3000 MHz is not DDR5.
        let t = decode(&[set(expo6000(0), 0x264, (480 << 16) | 150)], Some(6000));
        assert_eq!((t.trfc, t.trfc_ns), (None, None));
    }

    #[test]
    fn empty_lpddr_and_unpopulated_controllers() {
        assert!(decode(&[], None).error.unwrap().contains("answered"));
        let u = set(expo6000(0), 0x104, 0); // not initialised
        let t = decode(&[u], None);
        assert_eq!(t.source, None);
        assert!(t.error.unwrap().contains("no populated"));
        let u = set(expo6000(0), 0x000, 0); // no chip select
        assert_eq!(decode(&[u], None).source, None);
        let u = set(expo6000(0), 0x100, 0x0000_0000); // DDR4
        assert!(decode(&[u], None).error.unwrap().contains("not DDR5"));
        let u = set(expo6000(0), 0x200, 0x0401_0320); // LPDDR5 WCK 2:1
        let t = decode(&[u], None);
        assert_eq!(t.mclk_mhz, None);
        assert!(t.unknown["mclk_mhz"].contains("LPDDR5"));
    }

    #[test]
    fn channels_and_consistency() {
        let empty = UmcRegs { umc: 1, regs: BTreeMap::from([(0x104, 0)]) };
        let t = decode(&[expo6000(0), empty, expo6000(2)], Some(6000));
        assert_eq!(t.channels, vec![0, 2]);
        assert_eq!(t.consistent, Some(true));
        let other = set(expo6000(2), 0x204, (38 << 24) | (38 << 16) | (96 << 8) | 32);
        let t = decode(&[expo6000(0), other], Some(6000));
        assert_eq!(t.consistent, Some(false));
        assert_eq!(t.cl, Some(30), "the first populated channel is shown");
        assert!(lines(&t).iter().any(|l| l.contains("channels differ")));
    }

    #[test]
    fn trfc_takes_the_first_programmed_register() {
        let u = set(set(expo6000(0), 0x260, 0), 0x264, 0);
        let u = set(u, 0x268, (400 << 16) | 700);
        assert_eq!(decode(&[u], Some(6000)).trfc, Some(700));
        let u = set(set(expo6000(0), 0x264, 0), 0x260, 0x00C0_0138);
        let t = decode(&[u], Some(6000));
        assert_eq!(t.trfc, None);
        assert!(t.unknown["trfc"].contains("no programmed"));
    }

    struct MapSmn(HashMap<u32, u32>, std::cell::RefCell<Vec<u32>>);
    impl SmnRead for MapSmn {
        fn read(&self, addr: u32) -> io::Result<u32> {
            self.1.borrow_mut().push(addr);
            self.0.get(&addr).copied().ok_or_else(|| io::Error::other("no such register"))
        }
    }

    #[test]
    fn reads_each_umc_at_its_base_and_skips_absent_ones() {
        let mut m = HashMap::new();
        for (off, v) in expo6000(0).regs {
            m.insert(0x5_0000 + off, v);
        }
        m.insert(0x15_0104, u32::MAX); // UMC1: absent
        // UMC2/3: SdpCtrl read fails.
        let smn = MapSmn(m, Default::default());
        let regs = read_regs(&smn);
        assert_eq!(regs.len(), 1);
        assert_eq!(regs[0], expo6000(0));
        let reads = smn.1.borrow();
        // Only SdpCtrl was touched on the absent UMCs.
        assert!(reads.contains(&0x15_0104) && !reads.contains(&0x15_0200));
        assert!(reads.contains(&0x25_0104) && reads.contains(&0x35_0104));
        assert!(!reads.iter().any(|a| *a >= 0x45_0000));
        let t = decode(&regs, Some(6000));
        assert_eq!(t.cl, Some(30));
        let raw = raw_json(&regs);
        assert_eq!(raw["umc0"]["0x50200"], json!("0x80010bb8"));
    }

    #[test]
    fn support_and_cli_lines() {
        assert!(supported("AuthenticAMD", 0x19, 0x78));
        assert!(supported("AuthenticAMD", 0x19, 0x61));
        assert!(!supported("AuthenticAMD", 0x19, 0x21)); // Zen 3, DDR4
        assert!(!supported("AuthenticAMD", 0x1A, 0x44));
        assert!(!supported("GenuineIntel", 0x19, 0x78));
        let l = lines(&decode(&[expo6000(0)], Some(6000)));
        assert_eq!(l[0], "MCLK 3000 (6000 MT/s) · UCLK ? · FCLK ?");
        assert_eq!(l[1], "CL 30 · tRCD 38 · tRP 38 · tRAS 96 · tRC 134 · tRFC 884 (295 ns) · 1T");
        // It said this firmware does not let the daemon read the table;
        // through ryzen_smu it does.
        assert_eq!(l[2], "UCLK, FCLK: only in the SMU power table, at a place the daemon does not know");
        assert_eq!(lines(&Timings::failed("x")), vec!["timings unavailable: x".to_string()]);
    }

    /// The real path through the host bridge's config space only ever
    /// sets the index (0xB8) and reads the data (0xBC): every other byte,
    /// the data register included, is left as it was.
    #[test]
    fn reading_never_writes_the_data_register() {
        let root = std::env::temp_dir().join(format!("oc-umc-{}", std::process::id()));
        let cfg = root.join("sys/bus/pci/devices/0000:00:00.0/config");
        std::fs::create_dir_all(cfg.parent().unwrap()).unwrap();
        std::fs::write(&cfg, vec![0xAAu8; 256]).unwrap();
        let (t, regs) = read(&Sys::new(&root), "AuthenticAMD", 0x19, 0x78, Some(6400));
        let after = std::fs::read(&cfg).unwrap();
        for (i, b) in after.iter().enumerate() {
            if !(0xB8..0xBC).contains(&i) {
                assert_eq!(*b, 0xAA, "byte {i:#x} changed");
            }
        }
        // The last index written is the last register read (UMC3 SdpCtrl).
        assert_eq!(u32::from_le_bytes(after[0xB8..0xBC].try_into().unwrap()), 0x35_0104);
        // A file reads 0xAAAAAAAA everywhere: initialised, no chip select.
        assert_eq!(regs.len(), 4);
        assert!(t.error.unwrap().contains("no populated"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn unsupported_cpu_is_not_read() {
        let sys = Sys::new("/nonexistent-root-for-umc-test");
        let (t, regs) = read(&sys, "GenuineIntel", 6, 0x97, Some(6400));
        assert!(regs.is_empty());
        assert!(t.error.unwrap().contains("no UMC layout"));
        let (t, _) = read(&sys, "AuthenticAMD", 0x19, 0x78, Some(6400));
        assert!(t.error.unwrap().contains("SMN access"));
    }
}
