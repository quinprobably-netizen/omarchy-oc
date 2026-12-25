//! AMD SMU (System Management Unit) mailbox: firmware power limits and
//! Curve Optimizer on Ryzen APUs, written in Rust from the protocol that
//! FlyGoat/RyzenAdj documents (LGPL; no code copied).
//!
//! Access goes through the SMN index/data pair in the host bridge's PCI
//! config space (0000:00:00.0, offsets 0xB8/0xBC), so it needs no kernel
//! module: just root and a kernel that is not locked down.
//!
//! Supported: Phoenix / Phoenix 2 / Hawk Point (family 19h models 0x74,
//! 0x75, 0x78), which covers Ryzen 7040/8040 mobile and 8000G desktop APUs.
//! Every value set here is volatile: the SMU forgets it on reboot.

use crate::tune::SmuTune;
use crate::util::{FlockGuard, Sys, flock_exclusive};
use serde::{Deserialize, Serialize};
use std::fs::{File, OpenOptions};
use std::os::unix::fs::FileExt;
use std::path::PathBuf;
use std::time::{Duration, Instant};

const NB_ADDR: u64 = 0xB8;
const NB_DATA: u64 = 0xBC;

#[derive(Clone, Copy, Debug)]
struct Mailbox {
    msg: u32,
    rsp: u32,
    arg: u32,
}

const MP1: Mailbox = Mailbox { msg: 0x3B10528, rsp: 0x3B10578, arg: 0x3B10998 };
const PSMU: Mailbox = Mailbox { msg: 0x3B10A20, rsp: 0x3B10A80, arg: 0x3B10A88 };

pub const RESP_OK: u32 = 0x1;
pub const RESP_BUSY: u32 = 0xFC;

pub fn resp_name(r: u32) -> &'static str {
    match r {
        0x1 => "ok",
        0xFF => "failed",
        0xFE => "unknown command",
        0xFD => "rejected (prerequisite)",
        0xFC => "rejected (busy)",
        0 => "timeout",
        _ => "unexpected response",
    }
}

/// MP1 commands on Phoenix-family firmware.
pub mod cmd {
    pub const STAPM_LIMIT: u32 = 0x14;
    pub const FAST_LIMIT: u32 = 0x15;
    pub const SLOW_LIMIT: u32 = 0x16;
    pub const TCTL_TEMP: u32 = 0x19;
    pub const VRM_CURRENT: u32 = 0x1A;
    pub const VRMSOC_CURRENT: u32 = 0x1B;
    pub const VRMMAX_CURRENT: u32 = 0x1C;
    pub const VRMSOCMAX_CURRENT: u32 = 0x1D;
    pub const CO_PER_CORE: u32 = 0x4B;
    pub const CO_ALL: u32 = 0x4C;
    // PSMU
    pub const TABLE_VERSION: u32 = 0x6;
    pub const TRANSFER_TABLE: u32 = 0x65;
    pub const TABLE_ADDRESS: u32 = 0x66;
}

/// Which CPUs this module knows the mailbox layout for.
pub fn supported(vendor: &str, family: u32, model: u32) -> Option<&'static str> {
    if vendor != "AuthenticAMD" || family != 0x19 {
        return None;
    }
    match model {
        0x74 | 0x78 => Some("Phoenix"),
        0x75 => Some("Hawk Point"),
        _ => None,
    }
}

/// Serialises SMN index/data access between root processes (the daemon
/// and a manual `omarchy-ocd restore`). The window is one per machine, so
/// the lock path is fixed rather than under `--run-dir` (two runs with
/// different run dirs must still exclude each other); /run/omarchy-oc is
/// the unit's RuntimeDirectory, writable under ProtectSystem=strict.
pub const SMN_LOCK: &str = "/run/omarchy-oc/smn.lock";

pub struct Smn {
    cfg: File,
    lock: File,
}

impl Smn {
    pub fn open(sys: &Sys) -> std::io::Result<Smn> {
        let p: PathBuf = sys.p("/sys/bus/pci/devices/0000:00:00.0/config");
        let cfg = OpenOptions::new().read(true).write(true).open(p)?;
        let lock = crate::util::open_lock(&sys.p(SMN_LOCK))?;
        Ok(Smn { cfg, lock })
    }

    /// Hold the SMN lock for a whole transaction (use the `_raw` calls
    /// inside it).
    fn lock(&self) -> std::io::Result<FlockGuard<'_>> {
        flock_exclusive(&self.lock)
    }

    fn read_raw(&self, addr: u32) -> std::io::Result<u32> {
        self.cfg.write_all_at(&addr.to_le_bytes(), NB_ADDR)?;
        let mut b = [0u8; 4];
        self.cfg.read_exact_at(&mut b, NB_DATA)?;
        Ok(u32::from_le_bytes(b))
    }

    fn write_raw(&self, addr: u32, val: u32) -> std::io::Result<()> {
        self.cfg.write_all_at(&addr.to_le_bytes(), NB_ADDR)?;
        self.cfg.write_all_at(&val.to_le_bytes(), NB_DATA)
    }

    pub fn read(&self, addr: u32) -> std::io::Result<u32> {
        let _g = self.lock()?;
        self.read_raw(addr)
    }

    pub fn write(&self, addr: u32, val: u32) -> std::io::Result<()> {
        let _g = self.lock()?;
        self.write_raw(addr, val)
    }
}

pub struct Smu {
    smn: Smn,
}

/// Values read back from the SMU's power-metrics table. `None` where the
/// table version is unknown.
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
pub struct PmLimits {
    pub table_version: u32,
    pub stapm_limit: Option<f32>,
    pub stapm_value: Option<f32>,
    pub fast_limit: Option<f32>,
    pub fast_value: Option<f32>,
    pub slow_limit: Option<f32>,
    pub slow_value: Option<f32>,
    pub tdc_limit: Option<f32>,
    pub tdc_value: Option<f32>,
    pub soc_tdc_limit: Option<f32>,
    pub soc_tdc_value: Option<f32>,
    pub edc_limit: Option<f32>,
    pub edc_value: Option<f32>,
    pub soc_edc_limit: Option<f32>,
    pub soc_edc_value: Option<f32>,
    pub tctl_limit: Option<f32>,
    pub tctl_value: Option<f32>,
}

impl PmLimits {
    pub fn parse(version: u32, t: &[u8]) -> PmLimits {
        let f = |off: usize| -> Option<f32> {
            let b = t.get(off..off + 4)?;
            let v = f32::from_le_bytes(b.try_into().ok()?);
            v.is_finite().then_some(v)
        };
        let mut p = PmLimits { table_version: version, ..Default::default() };
        // Offsets for the Phoenix/Hawk Point table family (0x4C000x).
        if version >> 16 == 0x4C {
            p.stapm_limit = f(0x0);
            p.stapm_value = f(0x4);
            p.fast_limit = f(0x8);
            p.fast_value = f(0xC);
            p.slow_limit = f(0x10);
            p.slow_value = f(0x14);
            p.tdc_limit = f(0x20);
            p.tdc_value = f(0x24);
            p.soc_tdc_limit = f(0x28);
            p.soc_tdc_value = f(0x2C);
            p.edc_limit = f(0x30);
            p.edc_value = f(0x34);
            p.soc_edc_limit = f(0x38);
            p.soc_edc_value = f(0x3C);
            p.tctl_limit = f(0x40);
            p.tctl_value = f(0x44);
        }
        p
    }

    /// The limit `needs_reboot` calls `name`.
    pub fn limit(&self, name: &str) -> Option<f32> {
        match name {
            "stapm" => self.stapm_limit,
            "fast" => self.fast_limit,
            "slow" => self.slow_limit,
            "tctl" => self.tctl_limit,
            "tdc" => self.tdc_limit,
            "edc" => self.edc_limit,
            "soc_tdc" => self.soc_tdc_limit,
            "soc_edc" => self.soc_edc_limit,
            _ => None,
        }
    }
}

/// Each limit's name in `needs_reboot` (the PM table's), its profile field,
/// and what the panel calls it.
const LIMIT_NAMES: [(&str, &str, &str); 8] = [
    ("stapm", "stapm_w", "STAPM"),
    ("fast", "fast_w", "PPT fast"),
    ("slow", "slow_w", "PPT slow"),
    ("tctl", "tctl_c", "Temp limit"),
    ("tdc", "tdc_a", "TDC"),
    ("edc", "edc_a", "EDC"),
    ("soc_tdc", "soc_tdc_a", "SoC TDC"),
    ("soc_edc", "soc_edc_a", "SoC EDC"),
];

/// The panel's name for the limit `needs_reboot` calls `name`.
pub fn limit_label(name: &str) -> &str {
    LIMIT_NAMES.iter().find(|(n, _, _)| *n == name).map_or(name, |(_, _, label)| label)
}

/// Whether the daemon can put the setting `key` ("smu.stapm_w", "stapm_w" or
/// "stapm") back by itself: Revert, the Keep timeout, a fallback, a reset to
/// stock. The same rule as `restorable` in plugin/lib/shared.js, after
/// [`apply`]: an SMU limit's stock value is sent only when it is above 0.
/// So a limit cannot come back when the PM table is unreadable, its stock
/// value is missing or 0, or it is already in `needs_reboot`. The Curve
/// Optimizer (restore sends 0 on purpose) and sysfs keys always can, and
/// with no SMU nothing is ever sent.
pub fn restorable(key: &str, smu: bool, pm_table: bool, stock: Option<&PmLimits>, needs_reboot: &[String]) -> bool {
    let key = key.strip_prefix("smu.").unwrap_or(key);
    let Some((name, _, _)) = LIMIT_NAMES.iter().find(|(name, field, _)| key == *name || key == *field) else {
        return true;
    };
    if !smu {
        return true;
    }
    pm_table && !needs_reboot.iter().any(|n| n == name) && stock.and_then(|s| s.limit(name)).is_some_and(|v| v > 0.0)
}

fn table_size(version: u32) -> usize {
    match version {
        0x4C0003 => 0xB18,
        0x4C0004 => 0xB1C,
        0x4C0005 => 0xAF8,
        0x4C0006 => 0xAFC,
        0x4C0008 => 0xAF0,
        0x4C0007 | 0x4C0009 => 0xB00,
        _ => 0x1000,
    }
}

/// What the daemon needs from the SMU: one MP1 command and the PM table.
/// [`Smu`] is the real mailbox; the tests put in a fake that fails on cue.
pub trait SmuIo: Send {
    /// Send MP1 command `id` with first argument `arg0`; returns the SMU's
    /// response code (0 on timeout or an SMN access error).
    fn mp1_raw(&self, id: u32, arg0: u32) -> u32;
    /// Read the power-metrics table.
    fn read_table(&self, sys: &Sys) -> Result<PmLimits, String>;
}

/// One MP1 command. A busy SMU gets one more try after a short pause.
pub fn mp1(dev: &dyn SmuIo, id: u32, arg0: u32) -> Result<(), String> {
    let mut r = dev.mp1_raw(id, arg0);
    if r == RESP_BUSY {
        std::thread::sleep(Duration::from_millis(20));
        r = dev.mp1_raw(id, arg0);
    }
    if r == RESP_OK { Ok(()) } else { Err(format!("SMU command 0x{id:X}: {}", resp_name(r))) }
}

/// What [`apply`] did.
#[derive(Debug, Default)]
pub struct SmuReport {
    pub sent: Vec<String>,
    pub errors: Vec<String>,
    /// Fields that could not be put back to stock (stock unknown, or the
    /// SMU kept refusing): only a reboot is sure to restore them.
    pub needs_reboot: Vec<String>,
    /// Fields whose command went through: set as asked or back at stock.
    pub done: Vec<String>,
    /// What the SMU may now hold away from stock: the fields set, any whose
    /// command failed, so a later stop or restore tries them again, and any
    /// whose stock value is unknown, which stay in the firmware until a
    /// reboot.
    pub applied: SmuTune,
    /// Part of the Curve Optimizer did not go on: `applied` has it, the SMU
    /// may not.
    pub co_failed: bool,
    /// The fields of the `errors` that leave more on than was asked for: a
    /// higher limit or a deeper undervolt from before.
    pub left_on: Vec<String>,
}

/// What [`ease`] did, for [`apply_on`].
#[derive(Clone, Copy, Default)]
pub struct Eased {
    /// Every undervolt was taken off.
    free: bool,
    /// The SMU refused that for one core and took it for them all.
    all: bool,
}

/// The first step from `prev` to `t`: a core whose offset gets milder loses
/// its undervolt before the clocks and limits of `t` go on, which it may be
/// too deep for. `free`: so does every core, for the clocks have no limit at
/// all in between, or `prev` may not be what is on. What `t` asks for is left
/// to [`apply_on`], which tells of a refusal: what it calls refused is not on.
/// Here the first one is the end, for a dead mailbox must not hold up the
/// rest, but for one command that does for all.
pub fn ease(dev: &dyn SmuIo, t: &SmuTune, prev: &SmuTune, cores: &[u32], free: bool) -> Eased {
    let to = |core: u32| t.offset(core).max(0);
    let mut milder = cores.iter().filter(|c| prev.offset(**c) < if free { to(**c) } else { t.offset(**c) });
    let refused = milder.any(|c| mp1(dev, cmd::CO_PER_CORE, co_core_arg(*c, to(*c))).is_err());
    Eased { free, all: refused && mp1(dev, cmd::CO_ALL, co_arg(0)).is_ok() }
}

/// Send every set field of `t`. For fields set before (in `prev`) but
/// unset now, send the stock value from `stock` (or 0 for the Curve
/// Optimizer).
pub fn apply(dev: &dyn SmuIo, t: &SmuTune, prev: &SmuTune, stock: Option<&PmLimits>) -> SmuReport {
    apply_on(dev, t, prev, stock, &[], true, Eased::default())
}

/// [`apply`] on a CPU with these physical `cores` (empty: unknown). The
/// Curve Optimizer is sent only when it differs from `prev`, when what
/// `prev` says may never have gone on (`co_again`), or when [`ease`] took
/// every undervolt off.
pub fn apply_on(dev: &dyn SmuIo, t: &SmuTune, prev: &SmuTune, stock: Option<&PmLimits>, cores: &[u32], co_again: bool, eased: Eased) -> SmuReport {
    let mut rep = SmuReport::default();
    let st = |f: fn(&PmLimits) -> Option<f32>| stock.and_then(f);
    let lim = |rep: &mut SmuReport, name: &str, id: u32, want: Option<u32>, was: Option<u32>, stockv: Option<f32>, scale: f32| -> Option<u32> {
        let arg = match (want, was) {
            (Some(v), _) => (v as f32 * scale) as u32,
            (None, Some(_)) => match stockv {
                Some(s) if s > 0.0 => (s * scale).round() as u32,
                _ => {
                    // No stock value to send: the limit stays in the
                    // firmware, so it stays on record (the panel shows it).
                    rep.needs_reboot.push(name.to_string());
                    return was;
                }
            },
            (None, None) => return None,
        };
        match mp1(dev, id, arg) {
            Ok(()) => {
                rep.sent.push(format!("{name}={arg}"));
                rep.done.push(name.to_string());
                want
            }
            Err(e) => {
                rep.errors.push(format!("{name}: {e}"));
                // (None, stock, is less than any limit.)
                if want < was {
                    rep.left_on.push(name.to_string());
                }
                if want.is_none() {
                    rep.needs_reboot.push(name.to_string());
                }
                want.or(was)
            }
        }
    };
    rep.applied.stapm_w = lim(&mut rep, "stapm", cmd::STAPM_LIMIT, t.stapm_w, prev.stapm_w, st(|p| p.stapm_limit), 1000.0);
    rep.applied.fast_w = lim(&mut rep, "fast", cmd::FAST_LIMIT, t.fast_w, prev.fast_w, st(|p| p.fast_limit), 1000.0);
    rep.applied.slow_w = lim(&mut rep, "slow", cmd::SLOW_LIMIT, t.slow_w, prev.slow_w, st(|p| p.slow_limit), 1000.0);
    rep.applied.tctl_c = lim(&mut rep, "tctl", cmd::TCTL_TEMP, t.tctl_c, prev.tctl_c, st(|p| p.tctl_limit), 1.0);
    rep.applied.tdc_a = lim(&mut rep, "tdc", cmd::VRM_CURRENT, t.tdc_a, prev.tdc_a, st(|p| p.tdc_limit), 1000.0);
    rep.applied.soc_tdc_a = lim(&mut rep, "soc_tdc", cmd::VRMSOC_CURRENT, t.soc_tdc_a, prev.soc_tdc_a, st(|p| p.soc_tdc_limit), 1000.0);
    rep.applied.edc_a = lim(&mut rep, "edc", cmd::VRMMAX_CURRENT, t.edc_a, prev.edc_a, st(|p| p.edc_limit), 1000.0);
    rep.applied.soc_edc_a = lim(&mut rep, "soc_edc", cmd::VRMSOCMAX_CURRENT, t.soc_edc_a, prev.soc_edc_a, st(|p| p.soc_edc_limit), 1000.0);

    // Curve Optimizer: all-core first, then per-core overrides. Any core
    // that had a per-core value and no longer does falls back to co_all.
    // The all-core command reaches the cores with a value of their own too,
    // until theirs follows, or for good when that is refused. Where it is
    // deeper than such a core's value, each core is set by itself instead.
    rep.applied.co_all = t.co_all;
    rep.applied.co_cores = t.co_cores.clone();
    let co_changed = t.co_all != prev.co_all || t.co_cores != prev.co_cores;
    let limit_errors = rep.errors.len();
    if co_changed || ((co_again || eased.free) && t.sets_co()) {
        let mut all = t.co_all.unwrap_or(0);
        // An offset of 0 is stock, unless it may never have gone on.
        let held = |was: i32| was != 0 || co_again;
        // What the last command for all cores left them with.
        let mut now = prev.co_all.filter(|_| !eased.all);
        let one_by_one = !cores.is_empty() && t.co_cores.values().any(|v| all < *v);
        let mut cores = if one_by_one { cores.to_vec() } else { vec![] };
        if !one_by_one {
            match mp1(dev, cmd::CO_ALL, co_arg(all)) {
                Ok(()) => {
                    rep.sent.push(format!("co_all={all}"));
                    rep.done.push("co_all".into());
                    now = (all != 0).then_some(all);
                }
                Err(e) => {
                    rep.errors.push(format!("co_all: {e}"));
                    if all > now.unwrap_or(0) {
                        rep.left_on.push("co_all".into());
                    }
                    // The deeper of the two goes on record: it may be on.
                    rep.applied.co_all = t.co_all.map(|v| v.min(now.unwrap_or(0))).or(now);
                    if t.co_all.is_none() && now.is_some_and(held) {
                        rep.needs_reboot.push("co_all".into());
                    }
                    // A core that falls back to it gets no undervolt either.
                    all = all.max(0);
                }
            }
        }
        cores.extend(t.co_cores.keys().chain(prev.co_cores.keys()));
        cores.sort();
        cores.dedup();
        for core in cores {
            let v = t.co_cores.get(&core).copied().unwrap_or(all);
            let name = format!("co[{core}]");
            match mp1(dev, cmd::CO_PER_CORE, co_core_arg(core, v)) {
                Ok(()) => {
                    rep.sent.push(format!("{name}={v}"));
                    rep.done.push(name);
                }
                Err(e) => {
                    rep.errors.push(format!("{name}: {e}"));
                    let was = prev.co_cores.get(&core).copied().or(now);
                    if v > was.unwrap_or(0) {
                        rep.left_on.push(name.clone());
                    }
                    // So does the deepest it may be at here: as before, as
                    // the command for all cores left it, or as asked for.
                    let want = t.offset(core);
                    if want > 0 || was.is_some() {
                        rep.applied.co_cores.insert(core, want.min(was.unwrap_or(0)).min(0));
                    }
                    if !t.co_cores.contains_key(&core) && t.co_all.is_none() && was.is_some_and(held) {
                        rep.needs_reboot.push(name);
                    }
                }
            }
        }
        if one_by_one && rep.errors.len() == limit_errors {
            rep.done.push("co_all".into());
        }
    }
    rep.co_failed = rep.errors.len() > limit_errors;
    rep
}

impl SmuIo for Smu {
    fn mp1_raw(&self, id: u32, arg0: u32) -> u32 {
        self.send(MP1, id, [arg0, 0, 0, 0, 0, 0]).0
    }

    fn read_table(&self, sys: &Sys) -> Result<PmLimits, String> {
        Smu::read_table(self, sys)
    }
}

impl Smu {
    /// Open the mailbox and check it answers the test message.
    pub fn open(sys: &Sys) -> Result<Smu, String> {
        let smn = Smn::open(sys).map_err(|e| format!("host bridge config space: {e}"))?;
        let smu = Smu { smn };
        let echo = || -> std::io::Result<u32> {
            let _g = smu.smn.lock()?;
            smu.smn.write_raw(MP1.arg, 0x47)?;
            smu.smn.read_raw(MP1.arg)
        };
        if echo().map_err(|e| e.to_string())? != 0x47 {
            return Err("SMN is not writable (kernel lockdown?)".into());
        }
        let (r, _) = smu.send(MP1, 0x1, [0; 6]);
        if r != RESP_OK {
            return Err(format!("SMU test message: {}", resp_name(r)));
        }
        Ok(smu)
    }

    fn send(&self, mb: Mailbox, id: u32, args: [u32; 6]) -> (u32, [u32; 6]) {
        let go = || -> std::io::Result<(u32, [u32; 6])> {
            // One transaction, no other process in between.
            let _g = self.smn.lock()?;
            // Wait for any earlier message to finish.
            let t0 = Instant::now();
            while self.smn.read_raw(mb.rsp)? == 0 && t0.elapsed() < Duration::from_millis(100) {
                std::thread::sleep(Duration::from_micros(200));
            }
            self.smn.write_raw(mb.rsp, 0)?;
            for (i, a) in args.iter().enumerate() {
                self.smn.write_raw(mb.arg + 4 * i as u32, *a)?;
            }
            self.smn.write_raw(mb.msg, id)?;
            let t0 = Instant::now();
            let mut r = 0;
            while r == 0 && t0.elapsed() < Duration::from_millis(500) {
                r = self.smn.read_raw(mb.rsp)?;
                if r == 0 {
                    std::thread::sleep(Duration::from_micros(100));
                }
            }
            let mut out = [0u32; 6];
            for (i, o) in out.iter_mut().enumerate() {
                *o = self.smn.read_raw(mb.arg + 4 * i as u32)?;
            }
            Ok((r, out))
        };
        go().unwrap_or((0, [0; 6]))
    }

    /// Read the power-metrics table: through the ryzen_smu module when it is
    /// loaded and knows this CPU, else from the table's physical address in
    /// /dev/mem (which `CONFIG_STRICT_DEVMEM` blocks).
    pub fn read_table(&self, sys: &Sys) -> Result<PmLimits, String> {
        let drv = sys.p(RYZEN_SMU_DRV);
        if drv.join("pm_table").exists() {
            // The module sends the transfer command over the same SMN
            // index/data pair, so hold the SMN lock for the whole read.
            let _g = self.smn.lock().map_err(|e| format!("ryzen_smu: SMN lock: {e}"))?;
            return read_driver_table(&drv);
        }
        let (r, a) = self.send(PSMU, cmd::TABLE_VERSION, [0; 6]);
        if r != RESP_OK {
            return Err(format!("table version: {}", resp_name(r)));
        }
        let version = a[0];
        let (r, a) = self.send(PSMU, cmd::TABLE_ADDRESS, [0; 6]);
        if r != RESP_OK {
            return Err(format!("table address: {}", resp_name(r)));
        }
        let addr = (a[1] as u64) << 32 | a[0] as u64;
        if addr == 0 {
            return Err("SMU returned no table address".into());
        }
        let mut r = self.send(PSMU, cmd::TRANSFER_TABLE, [0; 6]).0;
        for _ in 0..2 {
            if r != 0xFD {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
            r = self.send(PSMU, cmd::TRANSFER_TABLE, [0; 6]).0;
        }
        if r != RESP_OK {
            return Err(format!("table transfer: {}", resp_name(r)));
        }
        let size = table_size(version);
        let mut buf = vec![0u8; size];
        let mem = File::open(sys.p("/dev/mem")).map_err(|e| format!("/dev/mem: {e}"))?;
        mem.read_exact_at(&mut buf, addr).map_err(|e| format!("/dev/mem at 0x{addr:x}: {e}"))?;
        Ok(PmLimits::parse(version, &buf))
    }
}

/// The ryzen_smu kernel module's sysfs directory. It has `pm_table` only
/// when the module recognised the CPU and its table version.
pub const RYZEN_SMU_DRV: &str = "/sys/kernel/ryzen_smu_drv";

/// Read the PM table from ryzen_smu's sysfs files (the module transfers it
/// and maps the firmware's memory itself, so no /dev/mem is needed).
fn read_driver_table(drv: &std::path::Path) -> Result<PmLimits, String> {
    let v = std::fs::read(drv.join("pm_table_version")).map_err(|e| format!("ryzen_smu pm_table_version: {e}"))?;
    let version = v
        .get(..4)
        .and_then(|b| b.try_into().ok())
        .map(u32::from_le_bytes)
        .ok_or_else(|| format!("ryzen_smu pm_table_version: {} bytes", v.len()))?;
    let t = std::fs::read(drv.join("pm_table")).map_err(|e| format!("ryzen_smu pm_table: {e}"))?;
    // The limits and values parsed below end at 0x48.
    if t.len() < 0x48 {
        return Err(format!("ryzen_smu pm_table: {} bytes", t.len()));
    }
    Ok(PmLimits::parse(version, &t))
}

/// A `read_table` error that no later attempt can fix: the host cannot
/// read the table's memory, or the firmware has no table. Callers stop
/// retrying on these (each attempt is three mailbox transactions).
pub fn table_error_is_permanent(e: &str) -> bool {
    e.starts_with("/dev/mem") || e.contains("no table address")
}

/// Curve Optimizer argument: a 20-bit two's-complement count.
pub fn co_arg(v: i32) -> u32 {
    (v as u32) & 0xFFFFF
}

/// Per-core: core index in bits 20+ (CCD in the high nibble on multi-CCD
/// parts; APUs have one), value in the low 20 bits.
pub fn co_core_arg(core: u32, v: i32) -> u32 {
    let ccd = core / 8;
    let idx = core % 8;
    (((ccd << 4) | idx) << 20) | co_arg(v)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_table_that_cannot_be_read_is_not_retried() {
        // The transfer is three mailbox commands per attempt; once the
        // host side has shown it cannot read the result, stop asking.
        assert!(table_error_is_permanent("/dev/mem at 0x45e300000: Bad address (os error 14)"));
        assert!(table_error_is_permanent("/dev/mem: Permission denied (os error 13)"));
        assert!(table_error_is_permanent("SMU returned no table address"));
        assert!(!table_error_is_permanent("table transfer: busy"));
        assert!(!table_error_is_permanent("table version: timeout"));
    }

    /// The 8500G's stock set as plugin/tests/restorable.test.js has it:
    /// STAPM reads 0, PPT fast/slow about 1000 W.
    fn stock_8500g() -> PmLimits {
        PmLimits {
            table_version: 4980745,
            stapm_limit: Some(0.0),
            fast_limit: Some(1000.00006),
            slow_limit: Some(1000.00006),
            tctl_limit: Some(95.0),
            tdc_limit: Some(180.00002),
            soc_tdc_limit: Some(35.0),
            edc_limit: Some(250.00002),
            soc_edc_limit: Some(50.000004),
            ..Default::default()
        }
    }

    #[test]
    fn a_limit_with_a_stock_value_that_is_not_held_can_be_put_back() {
        let stock = stock_8500g();
        let held = ["stapm".to_string()];
        for key in ["smu.fast_w", "smu.slow_w", "smu.tctl_c", "smu.tdc_a", "smu.edc_a", "smu.soc_tdc_a", "smu.soc_edc_a"] {
            assert!(restorable(key, true, true, Some(&stock), &held), "{key}");
        }
    }

    #[test]
    fn a_stock_of_0_or_a_held_field_cannot_be_put_back() {
        let stock = stock_8500g();
        // Stock 0 alone (nothing held yet) is already enough.
        assert!(!restorable("smu.stapm_w", true, true, Some(&stock), &[]));
        // Held alone (the SMU refused the restore) too.
        assert!(!restorable("smu.fast_w", true, true, Some(&stock), &["fast".to_string()]));
        // The stem and the bare tune field are the same limit.
        assert!(!restorable("stapm", true, true, Some(&stock), &[]));
        assert!(!restorable("stapm_w", true, true, Some(&stock), &[]));
    }

    #[test]
    fn no_pm_table_or_no_stock_means_no_limit_comes_back() {
        let stock = stock_8500g();
        assert!(!restorable("smu.fast_w", true, false, Some(&stock), &[]));
        assert!(!restorable("smu.fast_w", true, true, None, &[]));
        let missing = PmLimits { tdc_limit: None, ..stock_8500g() };
        assert!(!restorable("smu.tdc_a", true, true, Some(&missing), &[]));
    }

    #[test]
    fn curve_optimizer_and_sysfs_keys_always_come_back() {
        for key in ["smu.co_all", "smu.co_cores.3", "gpu.power_w", "cpu.epp"] {
            assert!(restorable(key, true, false, None, &["co_all".to_string()]), "{key}");
        }
        // No SMU: nothing is ever sent, so nothing is held.
        assert!(restorable("smu.stapm_w", false, false, None, &[]));
    }

    #[test]
    fn co_encoding() {
        assert_eq!(co_arg(-20), 0xFFFEC);
        assert_eq!(co_arg(0), 0);
        assert_eq!(co_arg(5), 5);
        assert_eq!(co_core_arg(3, -10), (3 << 20) | 0xFFFF6);
        assert_eq!(co_core_arg(9, -1), ((1 << 4 | 1) << 20) | 0xFFFFF);
    }

    #[test]
    fn table_parse() {
        let mut t = vec![0u8; 0x100];
        let put = |t: &mut Vec<u8>, off: usize, v: f32| t[off..off + 4].copy_from_slice(&v.to_le_bytes());
        put(&mut t, 0x0, 65.0);
        put(&mut t, 0x8, 88.0);
        put(&mut t, 0x40, 95.0);
        let p = PmLimits::parse(0x4C0006, &t);
        assert_eq!(p.stapm_limit, Some(65.0));
        assert_eq!(p.fast_limit, Some(88.0));
        assert_eq!(p.tctl_limit, Some(95.0));
        let q = PmLimits::parse(0x370000, &t);
        assert_eq!(q.stapm_limit, None);
    }

    #[test]
    fn smn_access_waits_for_the_lock() {
        use std::os::fd::AsRawFd;
        let root = std::env::temp_dir().join(format!("oc-smn-{}", std::process::id()));
        let cfg = root.join("sys/bus/pci/devices/0000:00:00.0/config");
        std::fs::create_dir_all(cfg.parent().unwrap()).unwrap();
        std::fs::write(&cfg, vec![0u8; 256]).unwrap();
        let sys = Sys::new(&root);
        let smn = Smn::open(&sys).unwrap();
        // Another process holds the lock: an SMN access must wait for it.
        let other = crate::util::open_lock(&sys.p(SMN_LOCK)).unwrap();
        assert_eq!(unsafe { libc::flock(other.as_raw_fd(), libc::LOCK_EX) }, 0);
        let (tx, rx) = std::sync::mpsc::channel();
        let t = std::thread::spawn(move || {
            smn.write(0x1234, 7).unwrap();
            tx.send(()).unwrap();
        });
        assert!(rx.recv_timeout(Duration::from_millis(200)).is_err(), "wrote while the lock was held");
        unsafe { libc::flock(other.as_raw_fd(), libc::LOCK_UN) };
        rx.recv_timeout(Duration::from_secs(5)).expect("goes ahead once the lock is free");
        t.join().unwrap();
        let _ = std::fs::remove_dir_all(&root);
    }

    /// A fake root with the host bridge's config space, and optionally the
    /// ryzen_smu module's sysfs files holding `version` and `table`.
    fn fake_root(tag: &str, driver: Option<(u32, &[u8])>) -> (PathBuf, Sys) {
        let root = std::env::temp_dir().join(format!("oc-smu-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let cfg = root.join("sys/bus/pci/devices/0000:00:00.0/config");
        std::fs::create_dir_all(cfg.parent().unwrap()).unwrap();
        std::fs::write(&cfg, vec![0u8; 256]).unwrap();
        std::fs::create_dir_all(root.join("run/omarchy-oc")).unwrap();
        if let Some((version, table)) = driver {
            let drv = root.join(RYZEN_SMU_DRV.trim_start_matches('/'));
            std::fs::create_dir_all(&drv).unwrap();
            std::fs::write(drv.join("pm_table_version"), version.to_le_bytes()).unwrap();
            std::fs::write(drv.join("pm_table"), table).unwrap();
        }
        let sys = Sys::new(&root);
        (root, sys)
    }

    fn table_with(vals: &[(usize, f32)]) -> Vec<u8> {
        let mut t = vec![0u8; 0xB00];
        for (off, v) in vals {
            t[*off..*off + 4].copy_from_slice(&v.to_le_bytes());
        }
        t
    }

    #[test]
    fn the_table_reads_through_ryzen_smu_when_it_is_loaded() {
        // STRICT_DEVMEM blocks /dev/mem; the module reads it in the kernel.
        let t = table_with(&[(0x8, 1000.0), (0xC, 40.5), (0x40, 95.0), (0x44, 51.0)]);
        let (root, sys) = fake_root("drv", Some((0x4C0009, &t)));
        let smu = Smu { smn: Smn::open(&sys).unwrap() };
        let p = smu.read_table(&sys).expect("reads through the module");
        assert_eq!(p.table_version, 0x4C0009);
        assert_eq!(p.fast_limit, Some(1000.0));
        assert_eq!(p.fast_value, Some(40.5));
        assert_eq!(p.tctl_limit, Some(95.0));
        assert_eq!(p.tctl_value, Some(51.0));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn a_short_module_table_is_an_error_not_zero_limits() {
        let (root, sys) = fake_root("short", Some((0x4C0009, &[0u8; 16])));
        let smu = Smu { smn: Smn::open(&sys).unwrap() };
        let e = smu.read_table(&sys).unwrap_err();
        assert!(e.starts_with("ryzen_smu pm_table"), "{e}");
        assert!(!table_error_is_permanent(&e));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn the_module_read_waits_for_the_smn_lock() {
        // The module's transfer command uses the same SMN index/data pair,
        // so it must not run in the middle of another holder's transaction.
        use std::os::fd::AsRawFd;
        let t = table_with(&[(0x40, 95.0)]);
        let (root, sys) = fake_root("lock", Some((0x4C0009, &t)));
        let smu = Smu { smn: Smn::open(&sys).unwrap() };
        let other = crate::util::open_lock(&sys.p(SMN_LOCK)).unwrap();
        assert_eq!(unsafe { libc::flock(other.as_raw_fd(), libc::LOCK_EX) }, 0);
        let (tx, rx) = std::sync::mpsc::channel();
        let sys2 = sys.clone();
        let th = std::thread::spawn(move || {
            tx.send(smu.read_table(&sys2).map(|p| p.tctl_limit)).unwrap();
        });
        assert!(rx.recv_timeout(Duration::from_millis(200)).is_err(), "read the table while the lock was held");
        unsafe { libc::flock(other.as_raw_fd(), libc::LOCK_UN) };
        let got = rx.recv_timeout(Duration::from_secs(5)).expect("goes ahead once the lock is free");
        assert_eq!(got, Ok(Some(95.0)));
        th.join().unwrap();
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn without_the_module_the_table_still_comes_from_the_mailbox() {
        // No ryzen_smu: the old path runs (here the fake mailbox never
        // answers, so it stops at the first PSMU command).
        let (root, sys) = fake_root("nodrv", None);
        let smu = Smu { smn: Smn::open(&sys).unwrap() };
        let e = smu.read_table(&sys).unwrap_err();
        assert!(e.starts_with("table version"), "{e}");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn support() {
        assert_eq!(supported("AuthenticAMD", 0x19, 0x78), Some("Phoenix"));
        assert_eq!(supported("AuthenticAMD", 0x19, 0x61), None);
        assert_eq!(supported("GenuineIntel", 6, 0x78), None);
    }
}
