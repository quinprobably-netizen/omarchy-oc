//! Watches the kernel log for the signs of an unstable overclock: machine
//! check exceptions (the Linux face of Windows' WHEA errors), and GPU hangs
//! or engine resets from the xe driver.

use std::io::{BufRead, BufReader};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

#[derive(Default)]
pub struct Health {
    /// Machine checks, and GPU hangs and resets: each counted once, however
    /// many lines the kernel gives it.
    pub mce: AtomicU64,
    pub gpu_hangs: AtomicU64,
    pub last: Mutex<Vec<String>>,
    /// The same lines as `last`, with when they were read and their kind.
    pub events: Mutex<Vec<HealthEvent>>,
    /// The machine check being decoded: the kernel prints one error over
    /// several lines (bank first, unit name later).
    mce_ctx: Mutex<Option<MceCtx>>,
    /// The GPU's lines read close together: when the last one was, and how
    /// many there are of each of [`GPU_SIGNS`].
    gpu_ctx: Mutex<(f64, [u64; GPU_SIGNS.len()])>,
}

#[derive(Clone, Copy, Debug)]
struct MceCtx {
    group: u64,
    /// When its last line was read.
    time: f64,
    bank: Option<u32>,
    class: Option<&'static str>,
}

/// Lines read this close together may be about the same error.
const GROUP_SECONDS: f64 = 2.0;

/// What a line about a GPU hang or reset says. "reset queued": xe resets the
/// whole GPU, which it also does when the firmware stops answering, without
/// a word about a job.
const GPU_SIGNS: [&str; 5] = ["gpu hang", "timedout job", "engine reset", "gt reset", "reset queued"];

#[derive(Clone, Debug, serde::Serialize, PartialEq)]
pub struct HealthEvent {
    /// Unix time the daemon read the line (it follows the log live).
    pub time: f64,
    /// "mce" | "gpu".
    pub kind: &'static str,
    pub text: String,
    /// Machine checks: the MCA bank the error was logged in, when the
    /// kernel's lines for it said ("MC17_STATUS", "Bank 17:").
    #[serde(skip_serializing_if = "Option::is_none")]
    pub bank: Option<u32>,
    /// Machine checks: which part of the chip the bank belongs to:
    /// "memory" (UMC, the DRAM controller: suspect the memory overclock),
    /// "core" (load-store, instruction fetch, decode, execution, FP, L2,
    /// L3: suspect Curve Optimizer / core clocks), "fabric" (coherent
    /// station, PIE, GMI, NBIO, PCIe, SMU, PSP: suspect FCLK / SoC
    /// voltage) or "unknown".
    #[serde(skip_serializing_if = "Option::is_none")]
    pub class: Option<&'static str>,
    /// Lines of the same machine check share a group.
    #[serde(skip)]
    group: u64,
}

/// The MCA bank a machine-check line names: the EDAC decode's
/// `MC17_STATUS[...]` or the raw record's `Bank 17: ...`.
pub fn mce_bank(text: &str) -> Option<u32> {
    let num = |rest: &str| rest.chars().take_while(char::is_ascii_digit).collect::<String>().parse().ok();
    if let Some(i) = text.find("_STATUS")
        && let Some(j) = text[..i].rfind("MC")
        && let Some(b) = num(&text[j + 2..i])
    {
        return Some(b);
    }
    text.find("Bank ").and_then(|i| num(&text[i + 5..]))
}

/// The class of the unit an AMD machine-check line names: the long bank
/// names the kernel's SMCA decoder prints ("Unified Memory Controller Ext.
/// Error Code: 0, DRAM ECC error.", "L2 Cache Ext. Error Code: ..."), or
/// the hardware ID in an IPID value (raw records and the EDAC decode).
pub fn mce_class(text: &str) -> Option<&'static str> {
    let l = text.to_ascii_lowercase();
    const MEMORY: [&str; 4] = ["unified memory controller", "memory controller", "dram ecc", "memory attached last level cache"];
    const CORE: [&str; 9] = [
        "load store unit", "instruction fetch unit", "l2 cache", "decode unit", "execution unit", "floating point unit", "l3 cache",
        // Pre-SMCA decoder names.
        "data cache error", "instruction cache error",
    ];
    const FABRIC: [&str; 15] = [
        "coherent slave", "coherent station", "power, interrupts", "parameter block", "platform security processor",
        "system management unit", "microprocessor 5", "mpdma", "northbridge", "pci express unit", "memory interconnect",
        "nbif unit", "system hub", "wafl", "data fabric",
    ];
    // "Global Memory Interconnect" is fabric, not memory: check it first.
    if FABRIC.iter().any(|n| l.contains(n)) {
        return Some("fabric");
    }
    if MEMORY.iter().any(|n| l.contains(n)) || l.split(|c: char| !c.is_ascii_alphanumeric()).any(|w| w == "umc") {
        return Some("memory");
    }
    if CORE.iter().any(|n| l.contains(n)) {
        return Some("core");
    }
    ipid_class(&l)
}

/// Class from the HWID field (bits 43:32) of an `IPID` value, per the SMCA
/// bank types the kernel knows (arch/x86/kernel/cpu/mce/amd.c).
fn ipid_class(lower: &str) -> Option<&'static str> {
    let i = lower.find("ipid")?;
    let rest = lower[i + 4..].trim_start_matches([':', ' ']);
    let hex: String = rest.trim_start_matches("0x").chars().take_while(char::is_ascii_hexdigit).collect();
    let ipid = u64::from_str_radix(&hex, 16).ok()?;
    match (ipid >> 32) & 0xfff {
        0xb0 => Some("core"),
        0x96 => Some("memory"),
        0x2e | 0x05 | 0xff | 0x01 | 0x18 | 0x46 | 0x50 | 0x80 | 0x259 | 0x267 | 0x268 | 0x269 => Some("fabric"),
        _ => None,
    }
}

/// Lines kept in `last` / `events`.
const KEEP: usize = 10;

fn keep_last<T>(v: &mut Vec<T>, item: T) {
    v.push(item);
    let n = v.len();
    if n > KEEP {
        v.drain(..n - KEEP);
    }
}

pub fn classify(line: &str) -> Option<&'static str> {
    let l = line.to_ascii_lowercase();
    if l.contains("[hardware error]") || l.contains("machine check") || l.contains("mce: ") && l.contains("error") {
        return Some("mce");
    }
    if (l.contains("xe ") || l.contains("xe:") || l.contains("i915")) && GPU_SIGNS.iter().any(|s| l.contains(s)) {
        return Some("gpu");
    }
    None
}

impl Health {
    /// Follow /dev/kmsg from now on (old messages are skipped).
    pub fn start(path: std::path::PathBuf) -> Arc<Health> {
        let h = Arc::new(Health::default());
        let hh = h.clone();
        std::thread::spawn(move || {
            let Ok(mut f) = std::fs::File::open(&path) else { return };
            use std::io::{Seek, SeekFrom};
            let _ = f.seek(SeekFrom::End(0));
            let r = BufReader::new(f);
            for line in r.lines() {
                let Ok(line) = line else { continue };
                let msg = line.split_once(';').map(|(_, m)| m).unwrap_or(&line);
                hh.note(msg, crate::util::now());
            }
        });
        h
    }

    /// Count and remember one kernel log message read at `t`, if it is a
    /// sign of instability.
    pub fn note(&self, msg: &str, t: f64) {
        let Some(kind) = classify(msg) else { return };
        let text: String = msg.chars().take(200).collect();
        if let Ok(mut v) = self.last.lock() {
            keep_last(&mut v, text.clone());
        }
        let (mut bank, mut class, mut group) = (None, None, 0);
        if kind == "mce" {
            let ctx = self.mce_group(msg, t);
            (bank, class, group) = (ctx.bank, Some(ctx.class.unwrap_or("unknown")), ctx.group);
        } else {
            self.gpu_reset(msg, t);
        }
        if let Ok(mut v) = self.events.lock() {
            // A unit name read after the bank line: the earlier lines of
            // the same error learn their class too.
            if let Some(c) = class.filter(|c| *c != "unknown") {
                for e in v.iter_mut().filter(|e| e.kind == "mce" && e.group == group) {
                    e.class = Some(c);
                    e.bank = e.bank.or(bank);
                }
            }
            keep_last(&mut v, HealthEvent { time: crate::util::round1(t), kind, text, bank, class, group });
        }
    }

    /// xe tells of one reset in up to three lines ("Engine reset", "Timedout
    /// job", "reset queued"), and of several in any order: lines read close
    /// together are as many resets as there are lines of one sort.
    fn gpu_reset(&self, msg: &str, t: f64) {
        let l = msg.to_ascii_lowercase();
        let sign = GPU_SIGNS.iter().position(|s| l.contains(s)).unwrap_or(0);
        let mut ctx = self.gpu_ctx.lock().unwrap_or_else(PoisonError::into_inner);
        let (last, said) = &mut *ctx;
        if (t - *last).abs() > GROUP_SECONDS {
            *said = Default::default();
        }
        *last = t;
        let resets = said.iter().copied().max();
        said[sign] += 1;
        if Some(said[sign]) > resets {
            self.gpu_hangs.fetch_add(1, Ordering::Relaxed);
        }
    }

    /// The machine check a line read at `t` belongs to: a second bank named
    /// starts a new one; others join the current one if it is recent.
    fn mce_group(&self, msg: &str, t: f64) -> MceCtx {
        let (bank, class) = (mce_bank(msg), mce_class(msg));
        let mut cur = self.mce_ctx.lock().unwrap_or_else(PoisonError::into_inner);
        let next = cur.map_or(1, |c| c.group + 1);
        match cur.as_mut() {
            Some(c) if (bank.is_none() || c.bank.is_none()) && (t - c.time).abs() <= GROUP_SECONDS => {
                c.time = t;
                c.bank = c.bank.or(bank);
                c.class = c.class.or(class);
                *c
            }
            _ => {
                self.mce.fetch_add(1, Ordering::Relaxed);
                let c = MceCtx { group: next, time: t, bank, class };
                *cur = Some(c);
                c
            }
        }
    }

    pub fn recent_events(&self) -> Vec<HealthEvent> {
        self.events.lock().map(|v| v.clone()).unwrap_or_default()
    }

    /// The counts to hold later ones against. The next line counts by
    /// itself, whatever came before it.
    pub fn mark(&self) -> (u64, u64) {
        if let Some(c) = self.mce_ctx.lock().unwrap_or_else(PoisonError::into_inner).as_mut() {
            c.time = f64::NEG_INFINITY;
        }
        *self.gpu_ctx.lock().unwrap_or_else(PoisonError::into_inner) = Default::default();
        self.counts()
    }

    pub fn counts(&self) -> (u64, u64) {
        (self.mce.load(Ordering::Relaxed), self.gpu_hangs.load(Ordering::Relaxed))
    }
}

#[cfg(test)]
mod tests {
    use super::{Health, classify, mce_bank, mce_class};

    #[test]
    fn events_carry_time_and_kind() {
        let h = Health::default();
        h.note("usb 1-1: new device", 1.0);
        h.note("mce: [Hardware Error]: Machine check events logged", 2.0);
        for i in 0..12 {
            h.note("xe 0000:03:00.0: [drm] GT0: Engine reset: engine_class=rcs", 10.0 + i as f64);
        }
        assert_eq!(h.counts(), (1, 12));
        let ev = h.recent_events();
        assert_eq!(ev.len(), 10, "only the last 10 kept");
        assert_eq!(ev[0].time, 12.0);
        assert_eq!(ev[9].time, 21.0);
        assert_eq!(ev[9].kind, "gpu");
        assert_eq!(h.last.lock().unwrap().len(), 10, "the plain list stays in step");
        let v = serde_json::to_value(&ev[9]).unwrap();
        assert_eq!(v["kind"], "gpu");
        assert!(v["text"].as_str().unwrap().contains("Engine reset"));
    }

    #[test]
    fn an_error_told_in_several_lines_counts_once() {
        let h = Health::default();
        // What xe wrote on an Arc A580 when three compute jobs hung.
        let lines = |id: u32| {
            [
                format!("xe 0000:03:00.0: [drm] Tile0: GT0: Engine reset: engine_class=ccs, logical_mask: 0x1, guc_id={id}, state=0x3"),
                format!("xe 0000:03:00.0: [drm] Tile0: GT0: Timedout job: seqno=4294967176, lrc_seqno=4294967176, guc_id={id}, flags=0x8 in blender [1595939]"),
            ]
        };
        for (t, id) in [(100.0, 114), (293.0, 110), (1133.0, 123)] {
            lines(id).iter().for_each(|l| h.note(l, t));
        }
        assert_eq!(h.counts(), (0, 3));
        // Two at once, their lines mixed.
        let (a, b) = (lines(7), lines(8));
        [&a[0], &b[0], &a[1], &b[1]].iter().for_each(|l| h.note(l, 2000.0));
        assert_eq!(h.counts(), (0, 5));
        // A reset of the whole GPU, after a hang.
        for l in [&a[1], "xe 0000:03:00.0: [drm] Tile0: GT0: reset queued from guc_exec_queue_timedout_job [xe]", "xe 0000:03:00.0: [drm] SIGID=7 Tile0: GT0: GT: reset started", "xe 0000:03:00.0: [drm] SIGID=7 Tile0: GT0: GT: reset done"] {
            h.note(l, 2500.0);
        }
        assert_eq!(h.counts(), (0, 6));
        // Two machine checks, as the kernel's decoder prints them.
        h.note("mce: [Hardware Error]: Machine check events logged", 3000.0);
        for _ in 0..2 {
            h.note("[Hardware Error]: Corrected error, no action required.", 3000.0);
            h.note("[Hardware Error]: CPU:2 (19:78:0) MC1_STATUS[-|CE|MiscV|AddrV|-|-|SyndV|-|-|-]: 0x9c20000000010150", 3000.0);
            h.note("[Hardware Error]: Error Addr: 0x00000001a2b3c4c0", 3000.0);
            h.note("[Hardware Error]: IPID: 0x000100b000000000, Syndrome: 0x000000001a030e07", 3000.1);
            h.note("[Hardware Error]: Instruction Fetch Unit Ext. Error Code: 1", 3000.1);
            h.note("[Hardware Error]: cache level: L1, tx: INSN, mem-tx: IRD", 3000.1);
        }
        assert_eq!(h.counts(), (2, 6));
        // What comes after a profile or a test started is its own error,
        // even the rest of one from before.
        assert_eq!(h.mark(), (2, 6));
        h.note(&b[1], 2000.1);
        h.note("[Hardware Error]: cache level: L1, tx: INSN, mem-tx: IRD", 3000.2);
        assert_eq!(h.counts(), (3, 7));
    }

    #[test]
    fn mce_bank_and_class() {
        // EDAC (mce_amd) decode of a corrected DRAM ECC error.
        assert_eq!(mce_bank("[Hardware Error]: CPU:0 (19:61:2) MC17_STATUS[Over|CE|MiscV|AddrV|-|-|SyndV|CECC|-|-|-]: 0xdc2040000000011b"), Some(17));
        assert_eq!(mce_class("[Hardware Error]: Unified Memory Controller Ext. Error Code: 0, DRAM ECC error."), Some("memory"));
        assert_eq!(mce_class("[Hardware Error]: IPID: 0x0000009600350f00, Syndrome: 0x000000004d000000"), Some("memory"));
        // Raw records (no EDAC decoder).
        assert_eq!(mce_bank("mce: [Hardware Error]: CPU 3: Machine Check: 0 Bank 5: bea0000000000108"), Some(5));
        assert_eq!(mce_class("mce: [Hardware Error]: TSC 0 ADDR 1ffffffff MISC d012000100000000 SYND 4d000000 IPID 500b000000000"), Some("core"));
        assert_eq!(mce_class("mce: [Hardware Error]: TSC 0 IPID 1002e00000000"), Some("fabric"));
        // Core units and fabric units by name.
        assert_eq!(mce_class("[Hardware Error]: L2 Cache Ext. Error Code: 10, L2M Data Array ECC Error."), Some("core"));
        assert_eq!(mce_class("[Hardware Error]: Load Store Unit Ext. Error Code: 3"), Some("core"));
        assert_eq!(mce_class("[Hardware Error]: Instruction Fetch Unit Ext. Error Code: 1"), Some("core"));
        assert_eq!(mce_class("[Hardware Error]: Coherent Slave Ext. Error Code: 0"), Some("fabric"));
        assert_eq!(mce_class("[Hardware Error]: Global Memory Interconnect PHY Unit Ext. Error Code: 0"), Some("fabric"));
        assert_eq!(mce_class("[Hardware Error]: Power, Interrupts, etc. Ext. Error Code: 1"), Some("fabric"));
        assert_eq!(mce_class("mce: [Hardware Error]: Machine check events logged"), None);
        assert_eq!(mce_bank("mce: [Hardware Error]: Machine check events logged"), None);
    }

    #[test]
    fn mce_events_carry_bank_and_class() {
        let h = Health::default();
        // One decoded error over three lines: bank first, unit name last.
        h.note("[Hardware Error]: CPU:0 (19:61:2) MC17_STATUS[Over|CE|MiscV|AddrV|-|-|SyndV|CECC|-|-|-]: 0xdc2040000000011b", 10.0);
        h.note("[Hardware Error]: Error Addr: 0x00000001a2b3c4c0", 10.0);
        h.note("[Hardware Error]: Unified Memory Controller Ext. Error Code: 0, DRAM ECC error.", 10.1);
        // A core error later on.
        h.note("mce: [Hardware Error]: CPU 3: Machine Check: 0 Bank 2: bea0000000000108", 30.0);
        h.note("[Hardware Error]: L2 Cache Ext. Error Code: 10", 30.0);
        // A bank line with no unit name: unknown.
        h.note("mce: [Hardware Error]: CPU 1: Machine Check: 0 Bank 9: 9c20000000000000", 50.0);
        // A summary long after: no bank, unknown.
        h.note("mce: [Hardware Error]: Machine check events logged", 90.0);
        h.note("xe 0000:03:00.0: [drm] GT0: Engine reset: engine_class=rcs", 91.0);
        let ev = h.recent_events();
        let bc: Vec<(Option<u32>, Option<&str>)> = ev.iter().map(|e| (e.bank, e.class)).collect();
        assert_eq!(
            bc,
            vec![
                (Some(17), Some("memory")),
                (Some(17), Some("memory")),
                (Some(17), Some("memory")),
                (Some(2), Some("core")),
                (Some(2), Some("core")),
                (Some(9), Some("unknown")),
                (None, Some("unknown")),
                (None, None),
            ]
        );
        let v = serde_json::to_value(&ev[0]).unwrap();
        assert_eq!(v["bank"], 17);
        assert_eq!(v["class"], "memory");
        assert!(v.get("group").is_none());
        let g = serde_json::to_value(&ev[7]).unwrap();
        assert!(g.get("bank").is_none() && g.get("class").is_none(), "{g}");
        assert_eq!(h.counts(), (4, 1));
    }

    #[test]
    fn kinds() {
        assert_eq!(classify("mce: [Hardware Error]: Machine check events logged"), Some("mce"));
        assert_eq!(classify("xe 0000:03:00.0: [drm] GT0: Timedout job: seqno=1"), Some("gpu"));
        assert_eq!(classify("xe 0000:03:00.0: [drm] GT0: Engine reset: engine_class=rcs"), Some("gpu"));
        assert_eq!(classify("usb 1-1: new device"), None);
        // A GPU whose firmware stopped answering is reset without a word
        // about a job. Linux 7.4, and 6.18.
        assert_eq!(classify("xe 0000:03:00.0: [drm] Tile0: GT0: reset queued from guc_ct_send_recv [xe]"), Some("gpu"));
        assert_eq!(classify("xe 0000:03:00.0: [drm] Tile0: GT0: reset queued"), Some("gpu"));
        // What a suspend writes.
        for l in ["suspending", "suspended", "resuming", "resumed"] {
            assert_eq!(classify(&format!("xe 0000:03:00.0: [drm] Tile0: GT0: {l}")), None);
        }
    }
}
