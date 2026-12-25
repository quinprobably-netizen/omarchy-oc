//! omarchy-ocd: samples everything once a second, applies profiles, and
//! keeps them safe:
//!
//! * risky settings (SMU limits, Curve Optimizer, raised GPU power) revert
//!   by themselves unless confirmed within `confirm_seconds`;
//! * a crash while risky settings were unconfirmed or under test means the
//!   next boot (or the daemon's restart on the same boot) starts at stock;
//!   an unconfirmed overclock is never resumed; two crashes with a profile stop it from
//!   applying at boot or by a rule;
//! * the watchdog falls back to a safe profile on overheating, machine
//!   check errors or GPU hangs;
//! * settings are re-applied after suspend (the SMU forgets them).

use crate::apply::{Applier, Report};
use crate::config::{CONFIRM_SECONDS_MAX, CPU_TRIP_MAX_C, GPU_TRIP_MAX_C, TRIP_SECONDS_MAX};
use crate::config::{Config, CorePeak, MemTestRecord, Rule, Stability, TestPeaks, TestResult, TierPeak, Trip, Watchdog, glob, valid_name};
use crate::cpu::Cpu;
use crate::fans::Fans;
use crate::gpu::Gpu;
use crate::health::Health;
use crate::history::{History, SERIES, SessionPeaks};
use crate::mem::Mem;
use crate::platform::Platform;
use crate::smu::{PmLimits, Smu, SmuIo};
use crate::testrun::{self, LoadWindow, TestRun};
use crate::tune::{FanTune, SmuTune, Tune, key_is_risky, value_text};
use crate::util::{Sys, now, round1, write_atomic};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};

// The Curve Optimizer auto-optimizer's daemon side (`opt_*` methods).
#[path = "optimize_glue.rs"]
mod optimize_glue;

pub static SIGNAL_STOP: AtomicBool = AtomicBool::new(false);
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
/// Unclean shutdowns in a row with an overclock active after which it no
/// longer comes on by itself.
const CRASHES: u32 = 2;

#[derive(Clone, Debug)]
pub struct Paths {
    pub run_dir: PathBuf,
    pub state_dir: PathBuf,
    pub group: String,
    pub kmsg: PathBuf,
    /// Where the test children live (`omarchy-oc`, `omarchy-oc-gpustress`).
    pub bin_dir: PathBuf,
}

impl Paths {
    pub fn run(&self, f: &str) -> PathBuf {
        self.run_dir.join(f)
    }
    fn state(&self, f: &str) -> PathBuf {
        self.state_dir.join(f)
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Origin {
    User,
    /// An edit of the active profile that is not about the fans.
    Edit,
    Boot,
    Rule,
    Watchdog,
    Revert,
    Resume,
    /// The Curve Optimizer search's own steps and restore: no Keep/Revert
    /// window, never the base profile.
    Optimize,
}

/// What an open window does when its time is up.
#[derive(Clone, Copy, PartialEq, Debug)]
enum Window {
    /// Go back to the previous profile unless kept.
    Keep,
    /// Nothing risky in the batch can be put back (only a reboot undoes
    /// it): confirm the profile, as Keep would, if the machine is still up.
    Confirm,
}

struct Pending {
    window: Window,
    profile: String,
    previous: String,
    /// The settings `previous` was running with. A revert goes back to
    /// these: its saved profile may hold the edit being reverted.
    previous_tune: Tune,
    /// `cfg.base` before the apply that opened the window: a revert puts
    /// it back (the `base` request sets the boot profile apart from the
    /// active one, so it is not always `previous`).
    previous_base: String,
    /// The rule's profile, when a rule had put `previous` on: a revert goes
    /// back under that rule, so that it still ends with its program.
    previous_auto: Option<String>,
    /// `Core::left_off` then.
    previous_left_off: Vec<&'static str>,
    /// On the boot-time clock.
    deadline: f64,
    /// The profile's limits that Revert cannot put back (`needs_reboot`
    /// names).
    stays: Vec<&'static str>,
}

/// A stability test in progress: the daemon's own child ([`Core::test`])
/// or a CLI run that reported in with `stress-begin`.
struct StressState {
    kind: String,
    started: f64,
    profile: String,
    /// Requested length, when known (the daemon's own runs); for a
    /// per-core run, its all-core phase.
    seconds: Option<u32>,
    /// A per-core run's per-core phase, when known.
    core_seconds: Option<u32>,
    /// The CLI's process, when it said (`stress-begin` with `pid`): a run
    /// whose process is gone (killed with -9) is dropped on the next tick.
    pid: Option<u32>,
    /// When the daemon's own run loaded the machine (from its progress).
    load: LoadWindow,
    /// Each tick of a CPU test: (time, MHz of every thread in `Cpu::threads`
    /// order, NaN when unread), for the per-core clocks of a per-core run
    /// and the per-tier clocks of an all-core run.
    clocks: Vec<(f64, Vec<f32>)>,
}

pub struct Core {
    pub sys: Sys,
    pub paths: Paths,
    pub cfg: Config,
    pub cpu: Cpu,
    pub gpu: Option<Gpu>,
    pub mem: Mem,
    pub platform: Platform,
    pub fans: Fans,
    /// What `apply_fans` still has to put on, while omarchy-fand is not up:
    /// at boot the two start side by side.
    fans_due: Option<(FanTune, bool)>,
    applier: Applier,
    smu: Option<Box<dyn SmuIo>>,
    smu_family: Option<String>,
    smu_error: Option<String>,
    pm: Option<PmLimits>,
    pm_error: Option<String>,
    /// False once `read_table` failed for a reason no retry can fix.
    pm_retry: bool,
    smu_stock: Option<PmLimits>,
    smu_applied: SmuTune,
    /// The Curve Optimizer in `smu_applied` may not be on (the SMU refused
    /// part of it, or a daemon before this one sent it): send it again even
    /// if it has not changed.
    co_again: bool,
    /// What stays off of the running profile until the next apply: the SMU
    /// refused it, so that a Keep did not keep the profile, and it goes
    /// beyond stock (a limit by name, the Curve Optimizer as "co_all").
    left_off: Vec<&'static str>,
    /// The SMU fields the last apply's commands went through for.
    smu_done: Vec<String>,
    needs_reboot: Vec<String>,
    /// Tries left, one a tick, to put back what the last apply could not.
    again: u8,
    pub active: String,
    /// What was last applied as `active`; a live edit changes the saved
    /// profile before it is applied.
    running: Tune,
    auto_profile: Option<String>,
    auto_blocked: Option<String>,
    /// What the watchdog stepped in on, unless it was on for a rule alone,
    /// or what the daemon died under: no rule and no search brings them back
    /// before the next apply by hand.
    tripped: Vec<String>,
    /// The chosen profile, when this start left it out (apply at boot off,
    /// or a crash) and nobody has applied or picked it since: the end of a
    /// rule does not put such an overclock on.
    left_out: Option<String>,
    pending: Option<Pending>,
    pub message: String,
    alert: Option<String>,
    history: History,
    /// Highest readings since the daemon started.
    peaks: SessionPeaks,
    health: Arc<Health>,
    health_base: (u64, u64),
    stress: Option<StressState>,
    /// The tester child when the daemon runs the test itself.
    test: Option<TestRun>,
    hot_secs: u32,
    /// On the boot-time clock.
    last_auto: f64,
    last_gap: f64,
    /// On the monotonic clock: time asleep is not time survived.
    risky_since: Option<f64>,
    boot_id: String,
    /// The alert saying that the last save of the config failed.
    unsaved: Option<String>,
    /// A crash was counted at this start, and the count is not saved yet: the
    /// next boot knows of it by its marker alone, which stays until it is.
    uncounted: bool,
    /// `running` could not be written: `dirty` stands in for it until it is.
    unmarked: bool,
    pub metrics_latest: Arc<Mutex<String>>,
    /// The address the metrics listener came up on.
    metrics_serving: Option<String>,
    last_report: Value,
    /// Queued for the socket server to push to subscribers.
    events: Vec<Value>,
    /// False for `detect`: sample only, never write.
    manage: bool,
    /// The Curve Optimizer search (optimize_glue.rs), when there is one.
    opt: Option<crate::optimize::Job>,
}

fn read_json<T: serde::de::DeserializeOwned>(p: &PathBuf) -> Option<T> {
    std::fs::read(p).ok().and_then(|b| serde_json::from_slice(&b).ok())
}

fn report_json(r: &Report) -> Value {
    json!({"changed": r.changed, "errors": r.errors, "notes": r.notes})
}

impl Core {
    pub fn new(sys: Sys, paths: Paths) -> Core {
        Core::build(sys, paths, true)
    }

    /// Read-only: detect hardware and sample, never write a setting.
    pub fn passive(sys: Sys, paths: Paths) -> Core {
        Core::build(sys, paths, false)
    }

    fn build(sys: Sys, paths: Paths, manage: bool) -> Core {
        let _ = std::fs::create_dir_all(&paths.run_dir);
        let _ = std::fs::create_dir_all(&paths.state_dir);
        let cfg = Config::load(&paths.state("config.json"));
        let cpu = Cpu::detect(&sys);
        let gpu = Gpu::detect(&sys).into_iter().next();
        let mut mem = Mem::detect(&sys);
        // Memory clock and timings: SMN reads only (umc.rs), once; a
        // read-only snapshot leaves the SMN window alone (even the index).
        if manage {
            mem.read_timings(&cpu.ident.vendor, cpu.ident.family, cpu.ident.model_id);
        }
        let platform = Platform::detect(&sys);
        let fans = Fans::new(&sys);
        let mut applier = Applier::load(&sys, paths.run("original.json"));
        let mut knobs = cpu.knob_paths();
        if let Some(g) = &gpu {
            knobs.extend(g.knob_paths());
        }
        knobs.extend(platform.knob_paths());
        applier.snapshot(&knobs);

        let smu_family = crate::smu::supported(&cpu.ident.vendor, cpu.ident.family, cpu.ident.model_id).map(String::from);
        let (smu, smu_error) = match &smu_family {
            None => (None, Some(format!("no SMU support for {} (family {:#x} model {:#x})", cpu.ident.model, cpu.ident.family, cpu.ident.model_id))),
            // `detect`: no SMU commands at all (opening sends a test message).
            Some(_) if !manage => (None, Some("not opened in a read-only snapshot".into())),
            Some(_) => match Smu::open(&sys) {
                Ok(s) => (Some(Box::new(s) as Box<dyn SmuIo>), None),
                Err(e) => (None, Some(e)),
            },
        };
        let smu_applied: SmuTune = read_json(&paths.run("smu-applied.json")).unwrap_or_default();
        let smu_stock: Option<PmLimits> = read_json(&paths.run("smu-stock.json"));
        let (mut pm, mut pm_error) = (None, None);
        if let Some(s) = &smu {
            match s.read_table(&sys) {
                Ok(t) => pm = Some(t),
                Err(e) => pm_error = Some(e),
            }
        }
        let pm_retry = !pm_error.as_deref().is_some_and(crate::smu::table_error_is_permanent);
        let health = Health::start(paths.kmsg.clone());
        let boot_id = sys.read("/proc/sys/kernel/random/boot_id").unwrap_or_default();
        let (mono, boot) = crate::util::clocks();
        let mut core = Core {
            sys,
            paths,
            cfg,
            cpu,
            gpu,
            mem,
            platform,
            fans,
            fans_due: None,
            applier,
            smu,
            smu_family,
            smu_error,
            pm,
            pm_error,
            pm_retry,
            smu_stock,
            smu_applied,
            co_again: true,
            left_off: Vec::new(),
            smu_done: Vec::new(),
            needs_reboot: Vec::new(),
            again: 0,
            active: "stock".into(),
            running: Tune::default(),
            auto_profile: None,
            auto_blocked: None,
            tripped: Vec::new(),
            left_out: None,
            pending: None,
            message: String::new(),
            alert: None,
            history: History::new(3600),
            peaks: SessionPeaks::new(now()),
            health,
            health_base: (0, 0),
            stress: None,
            test: None,
            hot_secs: 0,
            last_auto: 0.0,
            last_gap: boot - mono,
            risky_since: None,
            boot_id,
            unsaved: None,
            uncounted: false,
            unmarked: false,
            metrics_latest: Arc::new(Mutex::new(String::new())),
            metrics_serving: None,
            last_report: Value::Null,
            events: Vec::new(),
            manage,
            opt: None,
        };
        core.note_stock();
        if manage {
            // Not from `detect`: the CLI reads the daemon's info.json.
            core.write_info();
            core.startup();
        }
        core
    }

    /// The limits in the first table read with none of ours on, held ones
    /// included, are the stock ones.
    fn note_stock(&mut self) {
        let ours = !self.smu_applied.is_empty() || !self.needs_reboot.is_empty();
        if self.smu_stock.is_none() && !ours && let Some(t) = &self.pm {
            if let Ok(b) = serde_json::to_vec_pretty(t) {
                let _ = write_atomic(&self.paths.run("smu-stock.json"), &b, 0o644);
            }
            self.smu_stock = Some(t.clone());
        }
    }

    fn read_table(&mut self) {
        if self.pm_retry && let Some(s) = &self.smu {
            match s.read_table(&self.sys) {
                Ok(p) => {
                    self.pm = Some(p);
                    self.pm_error = None;
                    self.note_stock();
                }
                Err(e) => {
                    self.pm_retry = !crate::smu::table_error_is_permanent(&e);
                    self.pm_error = Some(e);
                }
            }
        }
    }

    /// Tests: a kernel log line, as if read from /dev/kmsg.
    #[doc(hidden)]
    pub fn health_note(&self, msg: &str) {
        self.health.note(msg, now());
    }

    /// Tests: put in a fake SMU mailbox (and the stock limits it reports).
    #[doc(hidden)]
    pub fn set_smu(&mut self, dev: Box<dyn SmuIo>, stock: Option<PmLimits>) {
        // As at startup: the table is read once the mailbox is open.
        self.pm = dev.read_table(&self.sys).ok();
        self.smu = Some(dev);
        self.smu_error = None;
        self.smu_stock = stock;
    }

    /// Tests: as if the machine had been suspended for `secs` since the
    /// last tick.
    #[doc(hidden)]
    pub fn sleep_for(&mut self, secs: f64) {
        self.last_gap -= secs;
        self.last_auto -= secs;
        if let Some(p) = &mut self.pending {
            p.deadline -= secs;
        }
    }

    /// Tests: as if the active profile had been on for `secs` longer.
    #[doc(hidden)]
    pub fn run_for(&mut self, secs: f64) {
        self.risky_since = self.risky_since.map(|t| t - secs);
    }

    fn stock_gpu_w(&self) -> Option<f64> {
        self.gpu.as_ref().and_then(|g| g.stock_power_w(&self.applier.originals))
    }

    fn risky(&self, t: &Tune) -> bool {
        t.risky(self.stock_gpu_w())
    }

    /// Whether `t` may be sent to the hardware: every value within its
    /// bounds, and Curve Optimizer values only for cores this CPU has (the
    /// mailbox's core field wraps, so core 2048 would reach core 0). A
    /// profile edited in the config file gets here unchecked.
    fn check_tune(&self, t: &Tune) -> Result<(), String> {
        t.validate()?;
        match t.smu.co_cores.keys().find(|c| !self.cpu.threads.iter().any(|th| th.core == **c)) {
            Some(c) => Err(format!("smu.co_cores: this CPU has no core {c}")),
            None => Ok(()),
        }
    }

    /// The keys of a live-edit batch that need Apply (see `key_is_risky`),
    /// `before` and `after` being the SMU settings around it. Clearing a
    /// core's own offset is one when the core then takes an all-core one.
    fn risky_keys(&self, changes: &serde_json::Map<String, Value>, before: &SmuTune, after: &SmuTune) -> Vec<String> {
        let stock = self.stock_gpu_w();
        let all = after.co_all.unwrap_or(0);
        let takes_all = |k: &str| {
            let core = k.strip_prefix("smu.co_cores.").and_then(|c| c.parse().ok());
            core.is_some_and(|c: u32| all != 0 && !after.co_cores.contains_key(&c) && before.co_cores.get(&c).is_some_and(|own| *own != all))
        };
        changes.iter().filter(|(k, v)| key_is_risky(k, v, stock) || takes_all(k)).map(|(k, _)| k.clone()).collect()
    }

    /// The limits set in `t` that only a reboot can undo.
    fn unrestorable(&self, t: &SmuTune) -> Vec<&'static str> {
        let back = |name| crate::smu::restorable(name, self.smu.is_some(), self.pm.is_some(), self.smu_stock.as_ref(), &self.needs_reboot);
        t.limits().into_iter().filter(|(name, v)| v.is_some() && !back(name)).map(|(name, _)| name).collect()
    }

    /// Put those of `stays` still set in the firmware on `needs_reboot`;
    /// returns the words saying so, None when none is.
    fn hold(&mut self, stays: &[&str]) -> Option<String> {
        let mut held = Vec::new();
        for &name in stays.iter().filter(|n| self.smu_applied.limit(n).is_some()) {
            if !self.needs_reboot.iter().any(|n| n == name) {
                self.needs_reboot.push(name.to_string());
            }
            held.push(crate::smu::limit_label(name));
        }
        (!held.is_empty()).then(|| format!("{} held until reboot", held.join(", ")))
    }

    /// Whether the last apply's SMU commands went through for all of `names`.
    fn went_on(&self, names: &[&str]) -> bool {
        names.iter().all(|n| self.smu_done.iter().any(|d| d == n))
    }

    /// What the SMU refused of the running profile: its limits by name, the
    /// Curve Optimizer as "co_all".
    fn refused(&self) -> Vec<&'static str> {
        let t = &self.running.smu;
        let limits = t.limits().into_iter().filter(|(name, v)| v.is_some() && !self.went_on(&[name]));
        limits.map(|(name, _)| name).chain((t.sets_co() && self.co_again).then_some("co_all")).collect()
    }

    /// Whether that is nothing. A Keep and a CPU test say nothing about a
    /// setting that was refused.
    fn smu_on(&self) -> bool {
        self.smu.is_none() || self.refused().is_empty()
    }

    /// Refuse an edit of a profile about to be applied that would drop a
    /// limit the firmware holds and cannot give up before a reboot.
    fn check_clears(&self, before: &Tune, after: &Tune) -> Result<(), String> {
        let stuck: Vec<&str> = self
            .unrestorable(&self.smu_applied)
            .into_iter()
            .filter(|n| before.smu.limit(n).is_some() && after.smu.limit(n).is_none())
            .map(crate::smu::limit_label)
            .collect();
        if stuck.is_empty() { Ok(()) } else { Err(format!("{} cannot return to stock until reboot", stuck.join(", "))) }
    }

    /// Whether `after` may go on in the place of `before`, asked before the
    /// profile is stored: a refusal changes nothing.
    fn check_apply(&self, name: &str, before: &Tune, after: &Tune) -> Result<(), String> {
        self.check_tune(after)?;
        self.check_clears(before, after)?;
        self.no_test_running()?;
        if self.risky(after) { self.set_dirty(name) } else { Ok(()) }
    }

    fn save_cfg(&mut self) {
        self.try_save();
        if let Some(e) = self.unsaved.clone() {
            eprintln!("omarchy-ocd: {e}");
            if self.alert.is_none() {
                self.set_alert(e);
            }
        }
    }

    /// Also from `tick` while the last save failed (a full disk), so that
    /// what changed is not lost at the next start.
    fn try_save(&mut self) {
        let failed = self.cfg.save(&self.paths.state("config.json")).err().map(|e| format!("The settings could not be saved: {e}"));
        if self.unsaved.is_some() && self.alert == self.unsaved {
            self.alert = failed.clone();
        }
        self.unsaved = failed;
        if self.unsaved.is_none() && (std::mem::take(&mut self.uncounted) || self.unmarked) {
            self.write_running();
        }
        self.clear_dirty();
    }

    // ---- events for socket subscribers -------------------------------------

    pub fn push_event(&mut self, ev: Value) {
        self.events.push(ev);
    }

    pub fn take_events(&mut self) -> Vec<Value> {
        std::mem::take(&mut self.events)
    }

    fn pending_json(&self) -> Value {
        let (_, t) = crate::util::clocks();
        self.pending
            .as_ref()
            .map(|p| {
                let kind = match p.window {
                    Window::Keep => "keep",
                    Window::Confirm => "confirm",
                };
                json!({"profile": p.profile, "previous": p.previous, "remaining": (p.deadline - t).max(0.0).round(), "kind": kind, "stays": p.stays})
            })
            .unwrap_or(Value::Null)
    }

    /// `{"event":"pending","pending":{...}|null}` whenever the pending state
    /// is set or cleared.
    fn set_pending(&mut self, p: Option<Pending>) {
        let changed = match (&self.pending, &p) {
            (None, None) => false,
            (Some(a), Some(b)) => a.profile != b.profile || a.window != b.window,
            _ => true,
        };
        self.pending = p;
        if changed {
            let ev = json!({"event": "pending", "pending": self.pending_json()});
            self.push_event(ev);
        }
    }

    fn take_pending(&mut self) -> Option<Pending> {
        let p = self.pending.take();
        if p.is_some() {
            self.push_event(json!({"event": "pending", "pending": Value::Null}));
        }
        p
    }

    fn set_alert(&mut self, text: String) {
        self.push_event(json!({"event": "alert", "text": text}));
        self.alert = Some(text);
    }

    /// Crash guard and boot apply.
    fn startup(&mut self) {
        let marker = |p: PathBuf| -> Option<(String, String)> {
            let s = std::fs::read_to_string(&p).ok()?;
            let mut it = s.lines();
            Some((it.next()?.to_string(), it.next().unwrap_or("").to_string()))
        };
        let mut crashed = false;
        let mut counted = false;
        // Same boot: the daemon itself restarted; carry on where it was.
        let same_boot_active = marker(self.paths.run("active")).map(|(p, _)| p);
        let same_boot = same_boot_active.is_some();
        let by_rule = std::fs::read_to_string(self.paths.run("active")).is_ok_and(|s| s.lines().nth(2) == Some("rule"));
        if let Some((profile, boot)) = marker(self.paths.state("dirty")) {
            if boot == self.boot_id {
                // The daemon died (panic, SIGKILL) during a Keep/Revert
                // window or a test: nobody kept those settings, so start
                // at stock (`restore` should have done it; make sure).
                crashed = true;
                let _ = self.apply_tune(&Tune::default());
                self.set_alert(format!(
                    "omarchy-ocd stopped unexpectedly while \"{profile}\" was unconfirmed or under test. Started at stock settings."
                ));
                if profile != "stock" {
                    self.tripped.push(profile);
                }
            } else {
                crashed = true;
                counted = true;
                if let Some(t) = self.cfg.profile(&profile) {
                    let s = self.cfg.stability_mut(&profile, &t);
                    s.crashes += 1;
                    s.confirmed = false;
                }
                self.set_alert(format!(
                    "The last boot ended while \"{profile}\" was unconfirmed or under test. Started at stock settings."
                ));
            }
        }
        if let Some((profile, boot)) = marker(self.paths.state("running")) {
            if boot != self.boot_id && !crashed {
                if let Some(t) = self.cfg.profile(&profile).filter(|t| self.risky(t)) {
                    counted = true;
                    let s = self.cfg.stability_mut(&profile, &t);
                    s.crashes += 1;
                    let crashes = s.crashes;
                    if crashes >= CRASHES {
                        crashed = true;
                        self.cfg.boot_apply = false;
                        self.set_alert(format!(
                            "\"{profile}\" was active during {crashes} unclean shutdowns in a row. Apply-at-boot is now off, and no rule puts it on."
                        ));
                    }
                }
            }
        }
        self.save_cfg();
        self.uncounted = counted && self.unsaved.is_some();
        if self.unsaved.is_none() {
            // Counted, once; written again below.
            let _ = std::fs::remove_file(self.paths.state("running"));
        }
        let target = if let Some(p) = same_boot_active.filter(|p| !crashed && self.cfg.profile_exists(p)) {
            Some((p, Origin::Resume))
        } else if self.cfg.boot_apply && !crashed && self.cfg.base != "stock" {
            Some((self.cfg.base.clone(), Origin::Boot))
        } else {
            None
        };
        if let Some((p, origin)) = target {
            match self.apply_profile(&p, origin) {
                Ok(_) => {
                    self.message = start_message(&p, origin) + &self.with_errors();
                    if by_rule && origin == Origin::Resume {
                        self.auto_profile = Some(p);
                    }
                }
                Err(e) if origin == Origin::Resume => {
                    // Still on the hardware if `restore` did not run.
                    let _ = self.apply_tune(&Tune::default());
                    let why = match e.split_once(" is not applied: ") {
                        Some((_, e)) => format!("was active, but {e}"),
                        None => "was active but never kept".into(),
                    };
                    self.message = e;
                    self.set_alert(format!("omarchy-ocd restarted while \"{p}\" {why}. Started at stock settings."));
                }
                Err(e) => self.message = e,
            }
        }
        if self.active == "stock" && self.needs_reboot.is_empty() && (same_boot || !self.smu_applied.is_empty()) {
            // Nothing was applied, and what ran before may still be on (no
            // `restore`, or it could not put a limit back): once more, and
            // whatever stays on shows.
            let _ = self.apply_tune(&Tune::default());
        }
        self.left_out = Some(self.cfg.base.clone()).filter(|b| *b != self.active);
        self.write_running();
        self.opt_load();
    }

    /// The active profile when a rule put it on. `auto_profile` stays when
    /// the watchdog or a search leaves it, for the end of the rule.
    fn on_by_rule(&self) -> Option<&String> {
        self.auto_profile.as_ref().filter(|p| **p == self.active)
    }

    fn write_running(&mut self) {
        // With a third line when a rule put it on: it still ends with its
        // program if the daemon dies and comes back.
        let by_rule = if self.on_by_rule().is_some() { "rule\n" } else { "" };
        let body = format!("{}\n{}\n{by_rule}", self.active, self.boot_id);
        if !self.uncounted {
            self.unmarked = write_atomic(&self.paths.state("running"), body.as_bytes(), 0o644).is_err();
        }
        let _ = write_atomic(&self.paths.run("active"), body.as_bytes(), 0o644);
    }

    /// On disk (`write_atomic` syncs) before anything risky happens: a
    /// crash the next boot does not know of would bring the overclock back.
    fn set_dirty(&self, profile: &str) -> Result<(), String> {
        if let Some(e) = self.unsaved.as_ref().filter(|_| self.uncounted) {
            return Err(format!("the last crash is not saved yet: {e}"));
        }
        let body = format!("{profile}\n{}\n", self.boot_id);
        write_atomic(&self.paths.state("dirty"), body.as_bytes(), 0o644).map_err(|e| format!("the crash marker could not be written: {e}"))
    }

    /// Also after every save. Not while the config is unsaved: the next
    /// boot knows of a crash counted there by the marker alone.
    fn clear_dirty(&self) {
        if self.pending.is_none() && self.stress.is_none() && self.unsaved.is_none() && !self.unmarked {
            let _ = std::fs::remove_file(self.paths.state("dirty"));
        }
    }

    pub fn apply_tune(&mut self, t: &Tune) -> Report {
        self.apply_once(t, false)
    }

    /// `again`: what runs already. What it does not set on the CPU was put
    /// back when it went on; since then it is another program's to change.
    fn apply_once(&mut self, t: &Tune, again: bool) -> Report {
        let mut writes = self.cpu.plan(&t.cpu);
        writes.iter_mut().for_each(|w| w.floats |= again);
        if let Some(g) = &self.gpu {
            writes.extend(g.plan(&t.gpu));
        }
        writes.extend(self.platform.plan(&t.platform));
        let renewed = self.applier.renews_clocks(&writes);
        let set = t.smu.clone().without(&self.left_off);
        let mut eased = Default::default();
        if let Some(smu) = &self.smu {
            // On record before it is sent: if the daemon is killed in the
            // middle, `restore` has to know what may be on.
            let on = set.or(&self.smu_applied);
            if on != self.smu_applied {
                self.write_smu_applied(&on);
            }
            eased = crate::smu::ease(smu.as_ref(), &set, &self.smu_applied, &self.cpu.cores(), renewed || self.co_again);
        }
        let mut r = self.applier.execute(&writes);
        r.errors.extend(self.cpu.idle_error(&t.cpu));
        let mut left_on = 0;
        match &self.smu {
            Some(smu) => {
                let rep = crate::smu::apply_on(smu.as_ref(), &set, &self.smu_applied, self.smu_stock.as_ref(), &self.cpu.cores(), self.co_again, eased);
                // What was to be on before may not be, when that was refused
                // too: then less of it is still more than what is.
                let new = |n: &str| if n.starts_with("co") { self.co_again && set.sets_co() } else { set.limit(n).is_some() && !self.went_on(&[n]) };
                left_on = rep.left_on.iter().filter(|n| !new(n)).count();
                self.co_again = rep.co_failed || set.sets_co() != t.smu.sets_co();
                r.changed.extend(rep.sent.into_iter().map(|s| format!("smu {s}")));
                r.errors.extend(rep.errors);
                // A field whose command went through no longer waits for a reboot.
                self.needs_reboot.retain(|n| !rep.done.contains(n));
                let mut new = Vec::new();
                for x in rep.needs_reboot {
                    if !self.needs_reboot.contains(&x) {
                        self.needs_reboot.push(x.clone());
                        new.push(x);
                    }
                }
                if !new.is_empty() {
                    self.set_alert(format!("Could not put the SMU back to stock for {}. Reboot to restore it.", new.join(", ")));
                } else if self.needs_reboot.is_empty() {
                    self.alert.take_if(|a| a.ends_with("Reboot to restore it."));
                }
                self.smu_done = rep.done;
                self.smu_done.retain(|n| !self.left_off.contains(&n.as_str()));
                // Failed fields stay recorded so a later stop or restore retries them.
                self.smu_applied = rep.applied;
                self.write_smu_applied(&self.smu_applied);
            }
            None if !t.smu.is_empty() => {
                r.errors.push(format!("SMU settings skipped: {}", self.smu_error.clone().unwrap_or_default()));
            }
            None => {}
        }
        // The SMU busy, or the GPU in the reset that tripped the watchdog:
        // what should be gone does not stay until the next switch. (Nothing
        // of an overclock goes on that late.)
        let back = !self.risky(t) || r.errors.len() == left_on;
        self.again = if back && !r.errors.is_empty() { 3 } else { 0 };
        if set != t.smu {
            r.errors.extend(self.left_off.iter().map(|n| format!("{n}: left off, the SMU had refused it")));
        }
        // For the status that tells of the switch, before the next tick.
        self.read_table();
        r
    }

    /// What runs, once more. What could not be set, as
    /// [`Core::with_errors`].
    fn put_on(&mut self) -> String {
        let t = self.running.clone();
        let mut r = self.apply_once(&t, true);
        self.apply_fans(&t.fans, true, &mut r);
        self.last_report["report"] = report_json(&r);
        self.with_errors()
    }

    /// The last apply once more, for what it could not put back.
    fn try_again(&mut self) {
        let left = self.again - 1;
        let missing = self.with_errors();
        let still = self.put_on();
        self.again = if still.is_empty() { 0 } else { left };
        eprintln!("omarchy-ocd: apply \"{}\" again{still}", self.active);
        if !missing.is_empty() {
            self.message = self.message.replace(&missing, &still);
            self.alert = self.alert.take().map(|a| a.replace(&missing, &still));
        }
    }

    /// The fan part of a profile: its preset, or its own curves
    /// (`Fans::apply`). With `same` nothing about it changed, and fans
    /// handed to the BIOS since it went on stay there.
    fn apply_fans(&mut self, ft: &FanTune, same: bool, r: &mut Report) {
        let same = self.fans_due.take().is_none_or(|(_, same)| same) && same;
        if ft.profile.is_none() {
            return;
        }
        self.fans.sample();
        if !self.fans.available() {
            self.fans_due = Some((ft.clone(), same));
            r.notes.push("omarchy-fand is not running; the fan profile waits for it".into());
        } else if !(same && self.fans.with_bios()) {
            match self.fans.apply(ft) {
                Ok(c) => r.changed.extend(c),
                Err(e) => r.errors.push(e),
            }
        }
    }

    fn write_smu_applied(&self, on: &SmuTune) {
        if let Ok(b) = serde_json::to_vec_pretty(on) {
            let _ = write_atomic(&self.paths.run("smu-applied.json"), &b, 0o644);
        }
    }

    pub fn apply_profile(&mut self, name: &str, origin: Origin) -> Result<Value, String> {
        // To the journal: which path switched the profile (a stray right
        // click on the bar widget and a rule look the same otherwise).
        eprintln!("omarchy-ocd: apply \"{name}\" ({origin:?})");
        let t = self.cfg.profile(name).ok_or_else(|| format!("no profile named \"{name}\""))?;
        self.check_tune(&t).map_err(|e| format!("\"{name}\" is not applied: {e}"))?;
        let risky = self.risky(&t);
        let confirmed = self.cfg.stable(name, &t).is_some_and(|s| s.confirmed);
        if risky && !confirmed && matches!(origin, Origin::Boot | Origin::Rule | Origin::Resume) {
            return Err(format!(
                "\"{name}\" has unconfirmed overclock settings; apply it by hand and keep it once before it can apply {}",
                match origin {
                    Origin::Boot => "at boot",
                    Origin::Resume => "after a daemon restart",
                    _ => "automatically",
                }
            ));
        }
        // Apply-at-boot was switched off for it; its rule would put it back
        // on with its program after every hang.
        if risky && origin == Origin::Rule && let Some(s) = self.cfg.stable(name, &t).filter(|s| s.crashes >= CRASHES) {
            return Err(format!("\"{name}\" was active during {} unclean shutdowns in a row; it has to run 30 minutes by hand first", s.crashes));
        }
        if self.smu_stock.is_none() {
            // The SMU was busy at the start, a moment ago at boot: the last
            // chance to learn the stock limits.
            self.read_table();
        }
        // The safe profile to go back to is the last one that was not pending.
        let (previous, previous_base, previous_tune, previous_auto, previous_left_off) = match &self.pending {
            Some(p) => (p.previous.clone(), p.previous_base.clone(), p.previous_tune.clone(), p.previous_auto.clone(), p.previous_left_off.clone()),
            None => (self.active.clone(), self.cfg.base.clone(), self.running.clone(), self.auto_profile.clone(), self.left_off.clone()),
        };
        if risky {
            let guarded = match &self.unsaved {
                // Nor could a crash be counted then.
                Some(e) if origin == Origin::Boot => Err(e.clone()),
                _ => self.set_dirty(name),
            };
            // Going back to one is safer than staying.
            if !matches!(origin, Origin::Revert | Origin::Optimize) {
                guarded.map_err(|e| format!("\"{name}\" is not applied: {e}"))?;
            }
        }
        let by_hand = matches!(origin, Origin::User | Origin::Edit);
        if by_hand {
            // Before the apply, which may raise an alert of its own.
            self.alert = None;
        }
        let unkept = risky && !confirmed && by_hand;
        // What a Revert could not undo, judged before the apply changes
        // `needs_reboot`. A limit the previous settings set is sent again, a
        // real revert; unless this apply changes nothing about them.
        let stays = if unkept {
            let again = previous == name && previous_tune == t;
            let mut stays = self.unrestorable(&t.smu);
            stays.retain(|n| again || previous_tune.smu.limit(n).is_none());
            stays
        } else {
            Vec::new()
        };
        // Revert only when it can put back something risky.
        let window = unkept.then(|| {
            let rest = Tune { smu: SmuTune { co_all: t.smu.co_all, co_cores: t.smu.co_cores.clone(), ..Default::default() }, ..t.clone() };
            let back = self.risky(&rest) || t.smu.limits().iter().any(|(n, v)| v.is_some() && !stays.contains(n));
            if back { Window::Keep } else { Window::Confirm }
        });
        if origin != Origin::Revert {
            self.left_off.clear();
        }
        let mut r = self.apply_tune(&t);
        let same_fans = match origin {
            Origin::Resume => true,
            Origin::Edit | Origin::Rule | Origin::Revert | Origin::Optimize => t.fans == self.running.fans,
            Origin::User | Origin::Boot | Origin::Watchdog => false,
        };
        self.apply_fans(&t.fans, same_fans, &mut r);
        // Surviving says nothing about a limit that never went on.
        let window = window.filter(|w| *w == Window::Keep || self.went_on(&stays));
        // No Revert: what it set stays on until a reboot, and says so now.
        let held = if window == Some(Window::Keep) { None } else { self.hold(&stays) };
        r.notes.extend(held.clone());
        if window == Some(Window::Confirm) {
            r.notes.push(format!("confirms in {} s if the machine stays up", self.cfg.confirm_seconds));
        }
        self.active = name.to_string();
        self.running = t.clone();
        self.health_base = self.health.mark();
        self.hot_secs = 0;
        let (mono, boot) = crate::util::clocks();
        self.risky_since = risky.then_some(mono);
        if by_hand {
            // Deliberate: a profile applied by hand is the one the user
            // wants, so it also becomes the boot profile and what the rules
            // fall back to. The `base` request sets it without applying.
            self.cfg.base = name.to_string();
            self.auto_profile = None;
            self.auto_blocked = None;
            self.tripped.clear();
            self.left_out.take_if(|n| n == name);
        }
        let deadline = boot + self.cfg.confirm_seconds as f64;
        self.set_pending(window.map(|window| Pending { window, profile: name.to_string(), previous, previous_tune, previous_base, previous_auto, previous_left_off, deadline, stays }));
        // First: the save takes the dirty marker away.
        self.write_running();
        self.save_cfg();
        let pending = self.pending_json();
        let out = json!({"profile": name, "pending": self.pending.is_some(), "kind": pending["kind"], "report": report_json(&r)});
        self.last_report = out.clone();
        let held = held.map(|h| format!("; {h}")).unwrap_or_default();
        self.message = format!("Applied \"{name}\"{}{held}", self.with_errors());
        Ok(out)
    }

    /// What the last apply could not set, for the message that tells of it.
    fn with_errors(&self) -> String {
        let errors: Vec<&str> = self.last_report["report"]["errors"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
        if errors.is_empty() { String::new() } else { format!(" with {} error(s): {}", errors.len(), errors.join("; ")) }
    }

    /// The `base` request: picks the boot profile (also what the rules fall
    /// back to) without applying anything. Boot still applies it only once
    /// it is safe or kept (`apply_profile` refuses Origin::Boot otherwise).
    fn set_base(&mut self, name: &str) -> Result<Value, String> {
        let t = self.cfg.profile(name).ok_or_else(|| format!("no profile named \"{name}\""))?;
        let boot_ready = !self.risky(&t) || self.cfg.stable(name, &t).is_some_and(|s| s.confirmed);
        self.cfg.base = name.to_string();
        self.left_out.take_if(|n| n == name);
        // Revert undoes the profile on trial, not this choice.
        if let Some(p) = self.pending.as_mut().filter(|p| p.profile != name) {
            p.previous_base = name.to_string();
        }
        self.save_cfg();
        self.message = if boot_ready {
            format!("Boot profile: \"{name}\"")
        } else {
            format!("Boot profile: \"{name}\" (not kept yet: it won't apply at boot until you apply it and it is kept)")
        };
        Ok(json!({"base": name, "boot_ready": boot_ready}))
    }

    /// `survived`: a confirm window ran out with the machine still up.
    fn confirm(&mut self, survived: bool) -> Result<Value, String> {
        let p = self.take_pending().ok_or("nothing to confirm")?;
        let kept = self.smu_on();
        // A limit below stock only takes something back: it is sent again.
        let beyond = |name: &str| match (self.running.smu.limit(name), self.smu_stock.as_ref().and_then(|s| s.limit(name))) {
            (Some(v), Some(stock)) => stock > 0.0 && v as f32 > stock,
            _ => name == "co_all",
        };
        self.left_off = if kept { Vec::new() } else { self.refused().into_iter().filter(|name| beyond(name)).collect() };
        if kept && let Some(t) = self.cfg.profile(&p.profile) {
            let s = self.cfg.stability_mut(&p.profile, &t);
            s.confirmed = true;
            s.crashes = 0;
        }
        self.save_cfg();
        self.message = if !kept {
            format!("\"{}\" stays on but is not kept: the SMU refused part of it", p.profile)
        } else if survived {
            format!("Confirmed \"{}\": the machine stayed up", p.profile)
        } else {
            format!("Kept \"{}\"", p.profile)
        };
        Ok(json!({"profile": p.profile, "kept": kept}))
    }

    fn revert(&mut self, why: &str) -> Result<Value, String> {
        if let Some(p) = self.pending.as_ref().filter(|p| p.window == Window::Confirm) {
            let stays: Vec<&str> = p.stays.iter().map(|n| crate::smu::limit_label(n)).collect();
            return Err(format!("only a reboot undoes {}", stays.join(", ")));
        }
        let p = self.take_pending().ok_or("nothing to revert")?;
        // The profile as it ran, not as edited (or deleted) since.
        if !Config::is_builtin(&p.previous) {
            self.cfg.profiles.insert(p.previous.clone(), p.previous_tune);
        }
        self.cfg.base = if self.cfg.profile_exists(&p.previous_base) { p.previous_base } else { p.previous.clone() };
        self.auto_profile = p.previous_auto.filter(|_| !self.ends_on_overclock());
        let mut to = p.previous;
        if !self.cfg.auto_switch && self.auto_profile.take().is_some() {
            // Automation was switched off meanwhile: that ends the rule.
            to = self.safe_or_stock(&self.cfg.base);
        }
        self.left_off = p.previous_left_off;
        let r = self.apply_profile(&to, Origin::Revert);
        self.message = format!("Reverted to \"{to}\" ({why}){}", self.with_errors());
        let held = self.hold(&p.stays);
        if let Some(held) = &held {
            self.message = format!("{}; {held}", self.message);
        }
        let mut r = r?;
        if let (Some(held), Some(notes)) = (held, r["report"]["notes"].as_array_mut()) {
            notes.push(json!(held));
        }
        Ok(r)
    }

    /// `name` while it exists, can be applied and is safe, else stock.
    fn safe_or_stock(&self, name: &str) -> String {
        match self.cfg.profile(name) {
            Some(t) if !self.risky(&t) && self.check_tune(&t).is_ok() => name.into(),
            _ => "stock".into(),
        }
    }

    /// Where the watchdog goes (a fallback edited into an overclock later is
    /// no refuge).
    fn fallback_profile(&self) -> String {
        self.safe_or_stock(&self.cfg.watchdog.fallback)
    }

    /// Switch to the fallback profile. `kind` ("cpu_temp", "gpu_temp",
    /// "vram_temp", "mce", "gpu_hang") and `value` (°C, or the error count) go in
    /// `watchdog.last_trip`.
    fn fallback(&mut self, reason: String, kind: &str, value: f64) {
        let fb = self.fallback_profile();
        self.set_pending(None);
        let prev = self.active.clone();
        if let Some(a) = self.auto_profile.clone() {
            self.auto_blocked = Some(a);
        }
        if self.auto_profile.is_none() || prev == self.cfg.base {
            self.tripped.push(prev.clone());
        }
        // Saved with the config by the apply below.
        self.cfg.watchdog.last_trip = Some(Trip { time: round1(now()), reason: kind.to_string(), value: round1(value), from: prev.clone(), to: fb.clone() });
        self.opt_watchdog(kind, &reason);
        // Safety beats the test: a run the watchdog had to cut short is a
        // failed verdict for the profile it ran on.
        if let Some(st) = &self.stress {
            let kind = st.kind.clone();
            if let Some(mut t) = self.test.take() {
                t.stop();
            }
            let r = json!({"passed": false, "errors": 0, "detail": format!("watchdog stepped in: {reason}"), "completed": true});
            self.finish_test(&kind, r, false);
        }
        let _ = self.apply_profile(&fb, Origin::Watchdog);
        // A search that is over but not off the hardware yet would go back
        // to the profile before it. After a machine check it may: that was
        // its offset.
        if kind != "mce" && self.opt.as_ref().is_some_and(|j| j.restore) {
            self.opt_restore(Some(&fb));
        }
        self.set_alert(format!("Watchdog: {reason}. Switched from \"{prev}\" to \"{fb}\"{}.", self.with_errors()));
        self.message = self.alert.clone().unwrap_or_default();
    }

    // ---- periodic work ---------------------------------------------------

    pub fn tick(&mut self) {
        let t = now();
        let (mono, boot) = crate::util::clocks();
        self.cpu.sample(t);
        self.fans.sample();
        if let Some(g) = &mut self.gpu {
            g.sample(t, true, self.fans.gpu_rpm());
        }
        self.mem.sample();
        self.platform.sample();
        self.read_table();
        self.push_history(t);
        if let Some(st) = self.stress.as_mut().filter(|s| s.kind.starts_with("cpu"))
            && st.clocks.len() < MAX_CLOCK_ROWS
        {
            st.clocks.push((t, self.cpu.reading.threads.iter().map(|r| r.mhz.map_or(f32::NAN, |m| m as f32)).collect()));
        }
        if !self.manage {
            return;
        }
        if self.fans.available() && let Some((due, same)) = self.fans_due.take() {
            let mut r = Report::default();
            self.apply_fans(&due, same, &mut r);
            for e in r.errors {
                eprintln!("omarchy-ocd: {e}");
            }
        }
        self.poll_test();
        self.reap_cli_test();

        // Resume from suspend: boot-time clock jumps ahead of monotonic.
        let gap = boot - mono;
        let resumed = gap - self.last_gap > 2.0;
        self.last_gap = gap;
        if resumed {
            self.smu_slept();
        }
        let ran_out = self.pending.as_ref().is_some_and(|p| p.window == Window::Keep && boot >= p.deadline);
        if self.again > 0 && self.stress.is_none() {
            self.try_again();
        }
        if ran_out {
            let _ = self.revert("not confirmed in time");
        }
        self.watchdog();
        self.opt_tick();
        if boot - self.last_auto >= 2.0 {
            self.last_auto = boot;
            self.auto_switch();
        }
        if resumed {
            let errors = self.put_on();
            // Else the news is that a change was taken back meanwhile.
            if !ran_out || !errors.is_empty() {
                self.message = format!("Re-applied \"{}\" after resume{errors}", self.active);
            }
            self.restart_confirm_window();
        }
        if self.unsaved.is_some() || self.unmarked {
            self.try_save();
        }
        // After the watchdog and the resume check, so neither is outrun.
        if self.pending.as_ref().is_some_and(|p| p.window == Window::Confirm && boot >= p.deadline) {
            let _ = self.confirm(true);
        }
        // A risky profile that ran 30 min without a crash clears its count,
        // all of it on.
        if let Some(since) = self.risky_since {
            if !self.smu_on() {
                self.risky_since = Some(mono);
            } else if mono - since > 1800.0 {
                self.risky_since = None;
                if let Some(tn) = self.cfg.profile(&self.active) {
                    let s = self.cfg.stability_mut(&self.active.clone(), &tn);
                    if s.crashes > 0 {
                        s.crashes = 0;
                        // A rule that was refused for them may again.
                        self.auto_blocked.take_if(|p| *p == self.active);
                        self.save_cfg();
                    }
                }
            }
        }
        self.write_status();
    }

    /// The SMU forgets its settings while the machine sleeps: the next apply
    /// sends them all again. Where the table shows every limit set here back
    /// at stock, none is held until a reboot any more either.
    fn smu_slept(&mut self) {
        self.co_again = true;
        let (Some(stock), Some(now), None) = (&self.smu_stock, &self.pm, &self.pm_error) else { return };
        let at_stock = |name| stock.limit(name).zip(now.limit(name)).is_some_and(|(s, n)| (s - n).abs() < 0.5);
        if self.smu_applied.limits().iter().all(|(name, v)| v.is_none() || at_stock(name)) {
            let SmuTune { co_all, co_cores, .. } = std::mem::take(&mut self.smu_applied);
            self.smu_applied = SmuTune { co_all, co_cores, ..Default::default() };
            self.needs_reboot.retain(|n| n.starts_with("co"));
        }
    }

    /// After a resume's re-apply: time asleep is not time survived, so a
    /// confirm window starts over, or ends unconfirmed when a limit was
    /// refused this time.
    fn restart_confirm_window(&mut self) {
        let deadline = crate::util::clocks().1 + self.cfg.confirm_seconds as f64;
        let Some(p) = self.pending.as_mut().filter(|p| p.window == Window::Confirm) else { return };
        p.deadline = deadline;
        let stays = p.stays.clone();
        let on = self.went_on(&stays);
        self.hold(&stays);
        if !on {
            self.set_pending(None);
            self.clear_dirty();
        }
    }

    fn push_history(&mut self, t: f64) {
        let c = &self.cpu.reading;
        let g = self.gpu.as_ref().map(|g| &g.reading);
        let gf = |k: &str| g.and_then(|r| r[k].as_f64());
        let ppt = self.pm.as_ref().and_then(|p| p.fast_value.or(p.stapm_value)).map(|v| v as f64);
        let gpu_fan = g.and_then(|r| r["fans"].as_array().and_then(|a| a.iter().filter_map(|f| f["rpm"].as_f64()).reduce(f64::max)));
        let fan_cpu = self.fans.status["fans"]
            .as_array()
            .and_then(|a| a.iter().find(|f| f["role"] == "cpu").and_then(|f| f["rpm"].as_f64()));
        let mem_pct = self.mem.reading()["used_pct"].as_f64();
        let vram_pct = self.gpu.as_ref().and_then(Gpu::vram_used_pct);
        let vals: [Option<f64>; SERIES.len()] = [
            Some(c.mhz_avg),
            Some(c.mhz_max),
            Some(c.util),
            c.temp,
            c.package_w,
            ppt,
            gf("act_mhz"),
            gf("temp"),
            gf("vram_temp"),
            gf("power_w"),
            gf("busy"),
            gpu_fan,
            mem_pct,
            fan_cpu,
            vram_pct,
            // Hybrid CPU only (empty map otherwise): the same smoothed tier
            // clocks as the status's cpu.reading.tier_mhz.
            c.tier_mhz.get("fast").copied(),
            c.tier_mhz.get("dense").copied(),
        ];
        self.peaks.update(t, &vals);
        self.history.push(t, vals);
    }

    fn watchdog(&mut self) {
        let wd = self.cfg.watchdog.clone();
        if !wd.enabled || self.active == self.fallback_profile() || self.active == "stock" {
            self.hot_secs = 0;
            return;
        }
        let ct = self.cpu.reading.temp.unwrap_or(0.0);
        let gt = self.gpu.as_ref().and_then(|g| g.reading["temp"].as_f64()).unwrap_or(0.0);
        let vt = self.gpu.as_ref().and_then(|g| g.reading["vram_temp"].as_f64()).unwrap_or(0.0);
        let hot = ct >= wd.cpu_max_c || gt >= wd.gpu_max_c || vt >= wd.vram_max_c;
        self.hot_secs = if hot { self.hot_secs + 1 } else { 0 };
        if self.hot_secs >= wd.seconds.max(1) {
            let (what, kind, value) = if ct >= wd.cpu_max_c {
                (format!("CPU at {ct:.0} °C"), "cpu_temp", ct)
            } else if gt >= wd.gpu_max_c {
                (format!("GPU at {gt:.0} °C"), "gpu_temp", gt)
            } else {
                (format!("GPU memory at {vt:.0} °C"), "vram_temp", vt)
            };
            self.fallback(format!("{what} for {} s", wd.seconds), kind, value);
            return;
        }
        if wd.on_errors {
            let tune = self.cfg.profile(&self.active).unwrap_or_default();
            if self.risky(&tune) {
                let (m, g) = self.health.counts();
                if m > self.health_base.0 {
                    let n = (m - self.health_base.0) as f64;
                    self.fallback("the kernel logged a machine check (hardware) error".into(), "mce", n);
                } else if g > self.health_base.1 {
                    let n = (g - self.health_base.1) as f64;
                    self.fallback("the GPU hung or reset".into(), "gpu_hang", n);
                }
            }
        }
    }

    fn auto_switch(&mut self) {
        if self.pending.is_some() || self.stress.is_some() {
            return;
        }
        // Off with a rule's profile on: the switch was never saved, and the
        // daemon died.
        let rules: &[Rule] = if self.cfg.auto_switch { &self.cfg.rules } else { &[] };
        // The last rule deleted with its profile on: back to the base, but
        // not to an overclock for that.
        if rules.is_empty() && (self.auto_profile.is_none() || self.ends_on_overclock()) {
            return;
        }
        let procs = processes(&self.sys, rules.iter().any(|r| r.matcher == "gamemode"));
        let want = rules.iter().find(|r| rule_matches(r, &procs)).map(|r| r.profile.clone());
        if want == self.auto_profile {
            return;
        }
        let mut refused = String::new();
        match &want {
            Some(p) if self.auto_blocked.as_ref() == Some(p) || self.tripped.contains(p) => {}
            Some(p) => match self.apply_profile(p, Origin::Rule) {
                Ok(_) => {
                    self.message = format!("Auto: switched to \"{p}\"{}", self.with_errors());
                    self.auto_profile = want;
                    return self.write_running();
                }
                Err(e) => {
                    // Nothing to tell while it is on by hand.
                    if *p != self.active {
                        self.message = format!("Auto: {e}");
                    }
                    self.auto_blocked = Some(p.clone());
                    refused = format!("; {e}");
                }
            },
            None => self.auto_blocked = None,
        }
        // A rule that is refused puts nothing on, but the one before it is
        // over all the same. Not to an overclock for that either.
        if want.is_some() && (self.auto_profile.is_none() || self.ends_on_overclock()) {
            return;
        }
        let back = self.leave_rule();
        self.message = format!("Auto: back to {back}{}{refused}", self.with_errors());
        self.auto_profile = None;
        self.write_running();
    }

    /// Whether the end of a rule would put an overclock on: `leave_rule`
    /// goes past one that may not come on by itself.
    fn ends_on_overclock(&self) -> bool {
        let base = &self.cfg.base;
        let held_off = self.tripped.contains(base) || self.left_out.as_ref() == Some(base);
        !held_off && self.cfg.profile(base).is_some_and(|t| self.risky(&t) && self.cfg.stable(base, &t).is_some_and(|s| s.confirmed && s.crashes < CRASHES))
    }

    /// Off a rule's profile: to the base, or to stock when the base may not
    /// apply by itself (deleted, never kept, left out at the start), or where
    /// the watchdog went from it. Returns where it went.
    fn leave_rule(&mut self) -> String {
        let base = self.cfg.base.clone();
        let fb = self.fallback_profile();
        if self.tripped.contains(&base) && fb != base {
            let _ = self.apply_profile(&fb, Origin::Rule);
            return format!("\"{fb}\" (\"{base}\" stays off until it is applied by hand)");
        }
        if self.left_out.as_ref() == Some(&base) && self.cfg.profile(&base).is_some_and(|t| self.risky(&t)) {
            let _ = self.apply_profile("stock", Origin::Rule);
            return format!("\"stock\" (\"{base}\" has not been applied since the daemon started)");
        }
        match self.apply_profile(&base, Origin::Rule) {
            Ok(_) => format!("\"{base}\""),
            Err(e) => {
                let _ = self.apply_profile("stock", Origin::Rule);
                format!("\"stock\" ({e})")
            }
        }
    }

    // ---- output ------------------------------------------------------------

    fn write_info(&self) {
        let info = json!({
            "version": VERSION,
            "cpu": self.cpu.ident,
            "cpu_tiers": self.cpu.tier_counts(),
            "threads": self.cpu.threads,
            "gpu": self.gpu.as_ref().map(|g| g.ident.clone()),
            "mem": self.mem.info(),
            "platform": self.platform.ident,
            "smu": {"family": self.smu_family, "available": self.smu.is_some(), "error": self.smu_error, "stock": self.smu_stock},
        });
        if let Ok(b) = serde_json::to_vec_pretty(&info) {
            let _ = write_atomic(&self.paths.run("info.json"), &b, 0o644);
        }
    }

    pub fn status(&self, history: usize) -> Value {
        let t = now();
        let profiles: Vec<Value> = self
            .cfg
            .names()
            .into_iter()
            .filter_map(|n| {
                let tune = self.cfg.profile(&n)?;
                let st = self.cfg.stable(&n, &tune).cloned().unwrap_or_default();
                Some(json!({
                    "name": n,
                    "builtin": Config::is_builtin(&n),
                    "risky": self.risky(&tune),
                    "confirmed": st.confirmed,
                    "crashes": st.crashes,
                    "cpu_test": st.cpu,
                    "gpu_test": st.gpu,
                    "mem_test": st.mem,
                    "cpu_per_core_test": st.cpu_per_core,
                    "tune": tune,
                }))
            })
            .collect();
        let (mce, hangs) = self.health.counts();
        let online = self.cpu.online();
        json!({
            "time": round1(t),
            "version": VERSION,
            "active": self.active,
            "base": self.cfg.base,
            "auto_profile": self.on_by_rule(),
            "boot_apply": self.cfg.boot_apply,
            "auto_switch": self.cfg.auto_switch,
            "pending": self.pending_json(),
            "message": self.message,
            "alert": self.alert,
            "caps": {
                "smu": self.smu.is_some(),
                "smu_family": self.smu_family,
                "smu_error": self.smu_error,
                "pm_table": self.pm.is_some(),
                "pm_error": self.pm_error,
                "gpu": self.gpu.is_some(),
                "fans": self.fans.available(),
            },
            // `stock`: the knobs as they were before the daemon's first
            // write (the panel marks a setting that differs from them).
            "cpu": {"model": self.cpu.ident.model, "reading": self.cpu.reading, "knobs": self.cpu.knobs(), "idle": self.cpu.idle.share,
                    "stock": self.cpu.stock_knobs(&|p| self.applier.stock(p)),
                    // Each with its first thread.
                    "cores": online.iter().filter(|t| !online.iter().any(|u| u.core == t.core && u.cpu < t.cpu)).map(|t| json!({"core": t.core, "tier": t.tier, "cpu": t.cpu})).collect::<Vec<_>>()},
            "smu": {"limits": self.pm, "stock": self.smu_stock, "applied": self.smu_applied, "needs_reboot": self.needs_reboot},
            "gpu": self.gpu.as_ref().map(|g| {
                let (throttle_last, throttle_counts, throttle_seconds) = g.throttle.json();
                json!({"name": g.ident["name"], "reading": g.reading, "knobs": g.knobs(), "procs": g.procs,
                       "stock_power_w": self.stock_gpu_w(), "stock": g.stock_knobs(&|p| self.applier.stock(p)),
                       "throttle_last": throttle_last, "throttle_counts": throttle_counts, "throttle_seconds": throttle_seconds})
            }),
            // `test`: the last memory test (any profile) with the speed and
            // modules it ran on; `mts` / `parts`: the speed and modules now.
            // Both equal: the verdict holds.
            // `verdict`: that record held against the memory now
            // (memtest::verdict: untested / passed / partial / failed).
            "mem": {"reading": self.mem.reading(), "test": self.cfg.mem_test, "mts": self.mem.configured_mts(), "parts": self.mem.part_numbers(),
                    "timings": self.mem.timings(), "verdict": crate::memtest::verdict(self.cfg.mem_test.as_ref(), &self.mem_now())},
            "platform": {"reading": self.platform.reading, "knobs": self.platform.knobs()},
            "fans": self.fans.summary(),
            "profiles": profiles,
            "rules": self.cfg.rules,
            // The fallback it takes: not one that is an overclock by now.
            "watchdog": Watchdog { fallback: self.fallback_profile(), ..self.cfg.watchdog.clone() },
            "metrics": {"http": self.cfg.metrics.http, "listen": self.cfg.metrics.listen, "serving": self.metrics_serving.is_some()},
            "confirm_seconds": self.cfg.confirm_seconds,
            "optimize": self.opt_status(),
            "stress": self.stress.as_ref().map(|s| json!({"kind": s.kind, "started": s.started, "profile": s.profile, "seconds": s.seconds, "core_seconds": s.core_seconds})),
            "health": {"mce": mce, "gpu_hangs": hangs, "recent": self.health.last.lock().map(|v| v.clone()).unwrap_or_default(),
                       "recent_events": self.health.recent_events()},
            "peaks": self.peaks.json(),
            "last_report": self.last_report,
            "history": self.history.tail(history),
        })
    }

    fn write_status(&mut self) {
        let st = self.status(180);
        if let Ok(b) = serde_json::to_vec(&st) {
            let _ = write_atomic(&self.paths.run("status.json"), &b, 0o644);
        }
        let prom = crate::metrics::render(&st);
        let _ = write_atomic(&self.paths.run("metrics.prom"), prom.as_bytes(), 0o644);
        if let Ok(mut l) = self.metrics_latest.lock() {
            *l = prom;
        }
    }

    pub fn start_metrics(&mut self) {
        if self.cfg.metrics.http && self.metrics_serving.is_none() {
            match crate::metrics::serve(&self.cfg.metrics.listen, self.metrics_latest.clone()) {
                Ok(()) => self.metrics_serving = Some(self.cfg.metrics.listen.clone()),
                Err(e) => self.message = format!("metrics listener {}: {e}", self.cfg.metrics.listen),
            }
        }
    }

    /// Hand everything back (daemon exit).
    pub fn shutdown(&mut self) {
        // A test of our own ends with the daemon: a clean stop is not a
        // crash, so it leaves no verdict and no dirty marker behind.
        if let Some(mut t) = self.test.take() {
            t.stop();
            self.stress = None;
        }
        let _ = self.apply_tune(&Tune::default());
        if !self.uncounted {
            let _ = std::fs::remove_file(self.paths.state("running"));
        }
        let _ = std::fs::remove_file(self.paths.run("active"));
        self.unmarked = false;
        self.clear_dirty();
    }

    // ---- stability tests -----------------------------------------------------

    /// A test starts on the active profile: refuse while settings are
    /// pending, a CPU setting is not on or another test runs; set the dirty
    /// marker so a crash under test counts against the profile.
    fn begin_test(&mut self, kind: &str, seconds: Option<u32>, pid: Option<u32>) -> Result<Value, String> {
        if self.stress.is_some() {
            return Err("a test is already running".into());
        }
        self.no_pending()?;
        if kind.starts_with("cpu") && !self.smu_on() {
            return Err(format!("the SMU refused part of \"{}\": apply it again before a CPU test", self.active));
        }
        self.set_dirty(&self.active)?;
        self.stress = Some(StressState {
            kind: kind.to_string(),
            started: now(),
            profile: self.active.clone(),
            seconds,
            core_seconds: None,
            pid,
            load: LoadWindow::default(),
            clocks: Vec::new(),
        });
        self.health_base = self.health.mark();
        Ok(json!({"profile": self.active}))
    }

    /// What a memory verdict is keyed on, as the memory is now.
    fn mem_now(&self) -> crate::memtest::MemNow {
        crate::memtest::MemNow {
            mts: self.mem.configured_mts(),
            parts: self.mem.part_numbers(),
            timings: crate::memtest::TimingKey::of(self.mem.timings()),
        }
    }

    /// The test that `begin_test` started is over: record its verdict
    /// against the profile it ran on. `r` carries `passed`, `errors`,
    /// `seconds`, `detail` and `completed` (false when the run was cut
    /// short). Kernel-reported hardware errors during the run (machine
    /// checks; GPU hangs for a GPU test) count as failures too. A run cut
    /// short without errors says nothing and is not recorded. Returns
    /// `{profile, result, recorded}`.
    pub fn record_test(&mut self, kind: &str, r: &Value) -> Result<Value, String> {
        let st = self.stress.take().ok_or("no stress test running")?;
        let (m, g) = self.health.counts();
        let hw_errors = (m - self.health_base.0) + if kind == "gpu" { g - self.health_base.1 } else { 0 };
        let errors = r.get("errors").and_then(Value::as_u64).unwrap_or(0) + hw_errors;
        let mut completed = r.get("completed").and_then(Value::as_bool).unwrap_or(true);
        let passed = r.get("passed").and_then(Value::as_bool).unwrap_or(false) && hw_errors == 0;
        let mut detail = r.get("detail").and_then(Value::as_str).unwrap_or("").to_string();
        if hw_errors > 0 {
            detail = format!("{detail} {hw_errors} kernel-reported hardware error(s)").trim().to_string();
        }
        if passed && kind.starts_with("cpu") && !self.smu_on() {
            // It was on at the start; the SMU forgets it over a suspend.
            completed = false;
            detail = format!("the SMU refused part of \"{}\" after a suspend", st.profile);
        }
        // A CLI per-core run says "cpu"; its per-core phases tell.
        let per_core = kind == "cpu-per-core" || (kind != "gpu" && !run_load(r, &st).cores.is_empty());
        let res = TestResult {
            kind: if per_core { "cpu-per-core".into() } else { kind.to_string() },
            time: now(),
            seconds: r.get("seconds").and_then(Value::as_f64).unwrap_or(now() - st.started),
            passed,
            errors,
            detail,
            peaks: self.test_peaks(kind, r, &st),
        };
        let recorded = completed || errors > 0;
        if recorded && let Some(t) = self.cfg.profile(&st.profile) {
            let rec: &mut Stability = self.cfg.stability_mut(&st.profile, &t);
            match kind {
                "gpu" => rec.gpu = Some(res.clone()),
                "mem" => rec.mem = Some(res.clone()),
                _ => {
                    rec.cpu = Some(res.clone());
                    if per_core {
                        rec.cpu_per_core = Some(res.clone());
                    }
                }
            }
        }
        if recorded && kind == "mem" {
            // Keyed on the speed, the modules and the timings; with what
            // it covered (memtest::verdict).
            let total = self.mem.reading()["total_mib"].as_u64().filter(|t| *t > 0);
            let now = self.mem_now();
            self.cfg.mem_test = Some(MemTestRecord {
                result: res.clone(),
                profile: st.profile.clone(),
                mts: now.mts,
                parts: now.parts,
                mib: r.get("mib").and_then(Value::as_u64).filter(|m| *m > 0),
                total_mib: total,
                timings: now.timings,
            });
        }
        self.save_cfg();
        Ok(json!({"profile": st.profile, "result": res, "recorded": recorded}))
    }

    /// Peaks over the loaded part of a test (see [`LoadWindow`]): the
    /// window the CLI sent in `r["load"]`, else the one the daemon read from
    /// its own run's progress, else from `started` past the reference phase
    /// (CPU) or the first non-idle GPU clock (GPU).
    fn test_peaks(&self, kind: &str, r: &Value, st: &StressState) -> Option<TestPeaks> {
        let load = r.get("load").and_then(|v| serde_json::from_value::<LoadWindow>(v.clone()).ok()).filter(|l| l.from.is_some());
        let load = load.as_ref().unwrap_or(&st.load);
        let (from, until) = test_window(&self.history, load, kind, st.started, now());
        let per_core = kind == "cpu-per-core" || !load.cores.is_empty();
        let cpus: Vec<u32> = self.cpu.threads.iter().map(|t| t.cpu).collect();
        let cores = if kind == "gpu" { Vec::new() } else { core_clocks(load, until, &st.clocks, &cpus) };
        let tiers = if kind == "gpu" || per_core {
            BTreeMap::new()
        } else {
            let tiers: Vec<&str> = self.cpu.threads.iter().map(|t| t.tier.as_str()).collect();
            tier_clocks(from, until, &st.clocks, &tiers)
        };
        test_peaks(&self.history, kind, from, until, per_core, cores, tiers)
    }

    /// Each tick: relay the daemon-run test's progress lines as
    /// `test-progress` events; when it ends, record the verdict and push
    /// `test-done`.
    fn poll_test(&mut self) {
        let Some(run) = self.test.as_mut() else { return };
        let progress = run.poll();
        let fin = run.finished();
        let seen = now();
        for mut ev in progress {
            if let Some(st) = self.stress.as_mut() {
                st.load.note(&ev, seen);
            }
            ev["event"] = json!("test-progress");
            self.push_event(ev);
        }
        let Some(fin) = fin else { return };
        if let Some(st) = self.stress.as_mut() {
            st.load.note(&fin, seen);
        }
        let run = self.test.take().expect("a run was polled");
        let kind = run.kind.clone();
        let exit = fin["exit"].as_i64().unwrap_or(2);
        let errors = fin["errors"].as_u64().unwrap_or(0);
        let message = fin["message"].as_str().map(str::to_string);
        // The CPU tester says "not passed" when stopped; gpustress keeps
        // "passed" and sets "interrupted". Treat both as cut short.
        let interrupted = fin["interrupted"] == json!(true) || run.stopped() || message.as_deref() == Some("stopped before the end");
        let could_not_run = exit == 2;
        // Cut short with no errors: no verdict (record_test then skips it).
        let passed = errors == 0 && !could_not_run && (fin["passed"] == json!(true) || interrupted);
        let detail = message.unwrap_or_else(|| {
            if kind == "gpu" {
                format!("{} GFLOPS, {} GB/s", round1(fin["gflops"].as_f64().unwrap_or(0.0)), round1(fin["vram_gbps"].as_f64().unwrap_or(0.0)))
            } else if kind == "mem" {
                fin["summary"].as_str().unwrap_or("").to_string()
            } else {
                format!("{}, {} blocks", fin["isa"].as_str().unwrap_or("?"), fin["blocks"].as_u64().unwrap_or(0))
            }
        });
        // `exit` and the per-core counts are for the Curve Optimizer search.
        // `mib`: the memory test's buffer, for its coverage.
        let r = json!({"passed": passed, "errors": errors, "seconds": fin["t"], "detail": detail, "completed": !interrupted,
                       "exit": exit, "cores": fin["cores"], "mib": fin["mib"]});
        self.finish_test(&kind, r, interrupted);
    }

    /// A CLI run whose process is gone without `stress-end` (killed with
    /// -9) says nothing about the profile: drop it, no verdict, and clear
    /// the dirty marker it set.
    fn reap_cli_test(&mut self) {
        let Some(st) = &self.stress else { return };
        let Some(pid) = st.pid else { return };
        if self.test.is_some() || self.sys.exists(format!("/proc/{pid}")) {
            return;
        }
        let (kind, profile) = (st.kind.clone(), st.profile.clone());
        self.stress = None;
        self.clear_dirty();
        self.message = format!("The {kind} test on \"{profile}\" ended without a result (its process is gone); not recorded");
    }

    /// Record a test's verdict `r` (the `record_test` shape) and push
    /// `test-done`.
    fn finish_test(&mut self, kind: &str, r: Value, interrupted: bool) {
        let errors = r["errors"].as_u64().unwrap_or(0);
        let rec = self.record_test(kind, &r);
        let ev = match &rec {
            Ok(v) => {
                let recorded = v["recorded"] == json!(true);
                let interrupted = interrupted || !recorded;
                let res = &v["result"];
                self.message = format!(
                    "{} test {} on \"{}\"",
                    kind,
                    if interrupted && recorded { "stopped with errors" } else if interrupted { "stopped" } else if res["passed"] == json!(true) { "passed" } else { "FAILED" },
                    v["profile"].as_str().unwrap_or("")
                );
                json!({
                    "event": "test-done", "kind": kind, "profile": v["profile"],
                    "passed": recorded && res["passed"] == json!(true), "errors": res["errors"],
                    "interrupted": interrupted, "recorded": recorded, "seconds": res["seconds"], "detail": res["detail"],
                    "cores": r["cores"],
                })
            }
            Err(e) => json!({"event": "test-done", "kind": kind, "passed": false, "errors": errors, "interrupted": interrupted, "recorded": false, "detail": e}),
        };
        self.opt_verdict(&r, rec.as_ref().ok());
        self.push_event(ev);
    }

    /// Refuse what may not start while a window is open.
    fn no_pending(&self) -> Result<(), String> {
        match self.pending.as_ref().map(|p| p.window) {
            None => Ok(()),
            Some(Window::Keep) => Err("confirm or revert the pending settings first".into()),
            Some(Window::Confirm) => Err("keep the pending settings first, or wait for them to confirm".into()),
        }
    }

    /// Nothing may change the hardware under a running test: its verdict
    /// belongs to the settings it started on.
    fn no_test_running(&self) -> Result<(), String> {
        if self.opt_running() {
            return Err("stop the Curve Optimizer search first".into());
        }
        match &self.stress {
            Some(st) => Err(format!("stop the test first (a {} stability test is running)", st.kind)),
            None => Ok(()),
        }
    }

    // ---- requests ------------------------------------------------------------

    pub fn handle(&mut self, req: &Value) -> Result<Value, String> {
        let s = |k: &str| req.get(k).and_then(Value::as_str);
        let b = |k: &str| req.get(k).and_then(Value::as_bool);
        let name_arg = |k: &str| -> Result<String, String> {
            let n = s(k).ok_or_else(|| format!("missing \"{k}\""))?;
            Ok(n.to_string())
        };
        if let Some(r) = self.opt_command(s("cmd").unwrap_or(""), req) {
            return r;
        }
        match s("cmd").unwrap_or("") {
            "status" => Ok(self.status(req.get("history").and_then(Value::as_u64).unwrap_or(180) as usize)),
            "info" => {
                self.write_info();
                read_json(&self.paths.run("info.json")).ok_or_else(|| "no info".into())
            }
            "apply" => {
                let p = name_arg("profile")?;
                self.no_test_running()?;
                self.apply_profile(&p, Origin::User)
            }
            "confirm" => self.confirm(false),
            "revert" => self.revert("by request"),
            "set" => {
                let p = name_arg("profile")?;
                let key = name_arg("key")?;
                let val = s("value").unwrap_or("").to_string();
                if Config::is_builtin(&p) {
                    return Err(format!("\"{p}\" is built in; copy it first (omarchy-oc copy {p} my-{p})"));
                }
                let mut t = self.cfg.profiles.get(&p).cloned().ok_or_else(|| format!("no profile named \"{p}\""))?;
                let before = t.clone();
                t.set_key(&key, &val)?;
                if self.active == p {
                    self.check_apply(&p, &before, &t)?;
                }
                self.cfg.profiles.insert(p.clone(), t);
                self.save_cfg();
                self.reapply_if_active(&p, edit_origin([&key]))
            }
            "edit" => {
                // The panel's live edit: a batch of dotted keys. Safe changes
                // apply at once when the profile is active; risky ones need
                // "apply": true and open the Keep/Revert window. Editing a
                // built-in forks it into "custom" (or the first free
                // "custom-N" when "custom" holds edits), which then becomes
                // active; the reply's "profile" names it.
                let p = name_arg("profile")?;
                let changes = req.get("changes").and_then(Value::as_object).ok_or("missing \"changes\"")?;
                let apply = b("apply").unwrap_or(false);
                let mut t = self.cfg.profile(&p).ok_or_else(|| format!("no profile named \"{p}\""))?;
                let before = t.clone();
                // All or nothing: the whole batch is validated on a copy first.
                for (k, v) in changes {
                    t.set_key(k, &value_text(v))?;
                }
                let risky = self.risky_keys(changes, &before.smu, &t.smu);
                if !risky.is_empty() && !apply {
                    return Err(format!("risky changes need Apply: {}", risky.join(", ")));
                }
                let forked = Config::is_builtin(&p);
                let target = if forked { self.fork_name() } else { p };
                let applies = forked || !risky.is_empty() || self.active == target;
                if applies {
                    self.check_apply(&target, &before, &t)?;
                } else if apply {
                    self.no_test_running()?;
                }
                self.cfg.profiles.insert(target.clone(), t);
                self.save_cfg();
                if applies {
                    self.apply_profile(&target, edit_origin(changes.keys()))
                } else {
                    Ok(json!({
                        "profile": target, "pending": false, "applied": false,
                        "report": {"changed": [], "errors": [], "notes": [format!("saved; \"{target}\" is not active")]},
                    }))
                }
            }
            "save" => {
                let p = name_arg("profile")?;
                if Config::is_builtin(&p) {
                    return Err(format!("\"{p}\" is built in"));
                }
                if !valid_name(&p) {
                    return Err("profile names are letters, digits, - and _ (max 32)".into());
                }
                let t: Tune = serde_json::from_value(req.get("tune").cloned().unwrap_or_default()).map_err(|e| format!("tune: {e}"))?;
                t.validate()?;
                if self.active == p {
                    self.check_apply(&p, &self.cfg.profile(&p).unwrap_or_default(), &t)?;
                }
                self.cfg.profiles.insert(p.clone(), t);
                self.save_cfg();
                self.reapply_if_active(&p, Origin::Edit)
            }
            "copy" => {
                let from = name_arg("from")?;
                let to = name_arg("to")?;
                if !valid_name(&to) || Config::is_builtin(&to) {
                    return Err(format!("\"{to}\" is not a usable profile name"));
                }
                let t = self.cfg.profile(&from).ok_or_else(|| format!("no profile named \"{from}\""))?;
                if self.active == to {
                    // Not applied, so Keep would vouch for settings that never ran.
                    return Err("switch to another profile first".into());
                }
                self.cfg.profiles.insert(to.clone(), t);
                self.save_cfg();
                Ok(json!({"profile": to}))
            }
            "rename" => {
                let from = name_arg("from")?;
                let to = name_arg("to")?;
                if !valid_name(&to) || Config::is_builtin(&to) || self.cfg.profile_exists(&to) {
                    return Err(format!("\"{to}\" is not a usable profile name"));
                }
                // An open window and a test know their profiles by name.
                self.no_pending()?;
                if self.active == from {
                    self.no_test_running()?;
                }
                let t = self.cfg.profiles.remove(&from).ok_or_else(|| format!("no user profile named \"{from}\""))?;
                self.cfg.profiles.insert(to.clone(), t);
                if let Some(st) = self.cfg.stability.remove(&from) {
                    self.cfg.stability.insert(to.clone(), st);
                }
                for r in &mut self.cfg.rules {
                    if r.profile == from {
                        r.profile = to.clone();
                    }
                }
                let named = [&mut self.cfg.base, &mut self.cfg.watchdog.fallback].into_iter();
                let named = named.chain(&mut self.auto_profile).chain(&mut self.auto_blocked).chain(&mut self.tripped).chain(&mut self.left_out).chain(self.opt.as_mut().map(|j| &mut j.from));
                for name in named.filter(|n| **n == from) {
                    *name = to.clone();
                }
                self.save_cfg();
                if self.active == from {
                    // The markers too: a crash is counted by that name.
                    self.active = to.clone();
                    self.write_running();
                }
                Ok(json!({"profile": to}))
            }
            "delete" => {
                let p = name_arg("profile")?;
                if self.active == p {
                    return Err("switch to another profile first".into());
                }
                self.cfg.profiles.remove(&p).ok_or_else(|| format!("no user profile named \"{p}\""))?;
                self.cfg.stability.remove(&p);
                self.cfg.rules.retain(|r| r.profile != p);
                // Not whatever gets this name next.
                for name in [&mut self.cfg.base, &mut self.cfg.watchdog.fallback] {
                    if *name == p {
                        *name = "stock".into();
                    }
                }
                self.tripped.retain(|n| *n != p);
                self.auto_blocked.take_if(|n| *n == p);
                self.save_cfg();
                Ok(json!({}))
            }
            "base" => {
                let p = name_arg("profile")?;
                self.set_base(&p)
            }
            "boot" => {
                self.cfg.boot_apply = b("enabled").ok_or("missing \"enabled\"")?;
                if self.cfg.boot_apply {
                    self.left_out = None;
                }
                self.save_cfg();
                Ok(json!({"boot_apply": self.cfg.boot_apply}))
            }
            "auto" => {
                let on = b("enabled").ok_or("missing \"enabled\"")?;
                if !on && self.auto_profile.is_some() {
                    // It switches the profile below.
                    self.no_test_running()?;
                }
                self.cfg.auto_switch = on;
                if !on && self.auto_profile.take().is_some() {
                    let back = self.leave_rule();
                    self.message = format!("Auto: back to {back}{}", self.with_errors());
                }
                self.auto_blocked = None;
                self.save_cfg();
                Ok(json!({"auto_switch": self.cfg.auto_switch}))
            }
            "rule-add" => {
                let matcher = name_arg("matcher")?;
                let profile = name_arg("profile")?;
                if !(matcher.starts_with("process:") && matcher.len() > 8 || matcher == "steam-game" || matcher == "gamemode") {
                    return Err("matcher must be process:<glob>, steam-game or gamemode".into());
                }
                if !self.cfg.profile_exists(&profile) {
                    return Err(format!("no profile named \"{profile}\""));
                }
                self.cfg.rules.push(Rule { matcher, profile });
                self.save_cfg();
                Ok(json!({"rules": self.cfg.rules}))
            }
            "rule-del" => {
                let i = req.get("index").and_then(Value::as_u64).ok_or("missing \"index\"")? as usize;
                if i >= self.cfg.rules.len() {
                    return Err("no such rule".into());
                }
                self.cfg.rules.remove(i);
                self.save_cfg();
                Ok(json!({"rules": self.cfg.rules}))
            }
            "rule-set" => {
                // Change a rule's profile where it is: first match wins, so
                // the panel must not have to delete and re-add (reorder) it.
                let i = req.get("index").and_then(Value::as_u64).ok_or("missing \"index\"")? as usize;
                let profile = name_arg("profile")?;
                if !self.cfg.profile_exists(&profile) {
                    return Err(format!("no profile named \"{profile}\""));
                }
                let r = self.cfg.rules.get_mut(i).ok_or("no such rule")?;
                r.profile = profile;
                self.save_cfg();
                Ok(json!({"rules": self.cfg.rules}))
            }
            "processes" => {
                // For the panel's "add a rule" picker: the names of the
                // running programs (kernel threads skipped), unique, sorted.
                let mut names: Vec<String> = processes(&self.sys, false).into_iter().map(|p| p.comm).collect();
                names.sort();
                names.dedup();
                names.truncate(200);
                Ok(Value::Array(names.into_iter().map(|n| json!({"name": n})).collect()))
            }
            "watchdog" => {
                // Checked first: a refused request changes nothing.
                if let Some(v) = s("fallback") {
                    let t = self.cfg.profile(v).ok_or_else(|| format!("no profile named \"{v}\""))?;
                    if self.risky(&t) {
                        return Err(format!("\"{v}\" has overclock settings; the watchdog fallback must be a safe profile"));
                    }
                }
                let w = &mut self.cfg.watchdog;
                if let Some(v) = b("enabled") {
                    w.enabled = v;
                }
                if let Some(v) = b("on_errors") {
                    w.on_errors = v;
                }
                if let Some(v) = req.get("cpu_max_c").and_then(Value::as_f64) {
                    w.cpu_max_c = v.clamp(60.0, CPU_TRIP_MAX_C);
                }
                if let Some(v) = req.get("gpu_max_c").and_then(Value::as_f64) {
                    w.gpu_max_c = v.clamp(60.0, GPU_TRIP_MAX_C);
                }
                if let Some(v) = req.get("vram_max_c").and_then(Value::as_f64) {
                    w.vram_max_c = v.clamp(60.0, GPU_TRIP_MAX_C);
                }
                if let Some(v) = req.get("seconds").and_then(Value::as_u64) {
                    w.seconds = (v as u32).clamp(1, TRIP_SECONDS_MAX);
                }
                if let Some(v) = s("fallback") {
                    self.cfg.watchdog.fallback = v.to_string();
                }
                self.save_cfg();
                Ok(serde_json::to_value(&self.cfg.watchdog).unwrap_or_default())
            }
            "metrics" => {
                // First, as in "watchdog".
                if let Some(v) = s("listen") {
                    let a: std::net::SocketAddr = v.parse().map_err(|_| format!("bad address {v}"))?;
                    if !a.ip().is_loopback() {
                        return Err("the metrics listener only binds loopback addresses".into());
                    }
                    self.cfg.metrics.listen = v.to_string();
                }
                if let Some(v) = b("http") {
                    self.cfg.metrics.http = v;
                }
                self.save_cfg();
                self.start_metrics();
                let note = match &self.metrics_serving {
                    Some(_) if !self.cfg.metrics.http => "listener stops at next daemon restart".into(),
                    Some(at) if *at != self.cfg.metrics.listen => format!("listener stays on {at} until the next daemon restart"),
                    _ => String::new(),
                };
                Ok(json!({"http": self.cfg.metrics.http, "listen": self.cfg.metrics.listen, "serving": self.metrics_serving.is_some(), "note": note}))
            }
            "confirm-seconds" => {
                let v = req.get("seconds").and_then(Value::as_u64).ok_or("missing \"seconds\"")?;
                self.cfg.confirm_seconds = (v as u32).clamp(5, CONFIRM_SECONDS_MAX);
                self.save_cfg();
                Ok(json!({"confirm_seconds": self.cfg.confirm_seconds}))
            }
            "stress-begin" => {
                let kind = s("kind").unwrap_or("cpu").to_string();
                let pid = req.get("pid").and_then(Value::as_u64).and_then(|p| u32::try_from(p).ok());
                self.begin_test(&kind, None, pid)
            }
            "stress-end" => {
                // A CLI run that began before the daemon restarted.
                if self.test.is_some() {
                    return Err("not the test that is running".into());
                }
                let kind = match s("kind") {
                    Some(k) => k.to_string(),
                    None => self.stress.as_ref().map(|st| st.kind.clone()).ok_or("no stress test running")?,
                };
                self.record_test(&kind, req)
            }
            "test-start" => {
                // The daemon runs the tester as its own child and streams
                // its progress as events; see `poll_test`.
                let kind = s("kind").unwrap_or("cpu").to_string();
                if !["cpu", "cpu-per-core", "gpu", "mem"].contains(&kind.as_str()) {
                    return Err(format!("test kind must be cpu, cpu-per-core, gpu or mem, not \"{kind}\""));
                }
                if kind == "mem" {
                    // Refuse up front rather than start a run that cannot size its buffer.
                    let r = self.mem.reading();
                    let mib = |k: &str| r[k].as_u64().unwrap_or(0);
                    crate::memtest::size_mib(mib("total_mib"), mib("available_mib"), None)?;
                }
                let seconds = req.get("seconds").and_then(Value::as_u64).unwrap_or(120).clamp(5, 86_400) as u32;
                // A per-core run asked for by its per-core length (the
                // panel): a short all-core warm-up, then each core alone
                // for `core_seconds`. Without it, `seconds` is the whole
                // all-core phase and each core gets seconds / cores.
                let core_seconds = req
                    .get("core_seconds")
                    .and_then(Value::as_u64)
                    .filter(|_| kind == "cpu-per-core")
                    .map(|v| v.clamp(testrun::MIN_CORE_SECONDS as u64, testrun::MAX_CORE_SECONDS as u64) as u32);
                if self.test.is_some() {
                    return Err("a test is already running".into());
                }
                let seconds = if core_seconds.is_some() { testrun::PER_CORE_ALL_SECONDS } else { seconds };
                // The marker is on disk before the load starts.
                let r = self.begin_test(&kind, Some(seconds), None)?;
                let cores = self.cpu.cores().len();
                let run = match core_seconds {
                    Some(cs) => TestRun::spawn(&kind, testrun::per_core_command(cs, &self.paths.bin_dir)),
                    None => TestRun::start(&kind, seconds, cores, &self.paths.bin_dir),
                };
                let run = run.map_err(|e| {
                    self.stress = None;
                    self.clear_dirty();
                    format!("cannot start the {kind} test: {e}")
                })?;
                let core_seconds = (kind == "cpu-per-core").then(|| core_seconds.unwrap_or_else(|| testrun::core_seconds_for(seconds, cores)));
                if let Some(st) = self.stress.as_mut() {
                    st.core_seconds = core_seconds;
                }
                self.test = Some(run);
                self.message = format!("Running the {kind} stability test on \"{}\"", self.active);
                Ok(json!({"kind": kind, "seconds": seconds, "core_seconds": core_seconds, "profile": r["profile"]}))
            }
            "test-stop" => {
                let t = self.test.as_mut().ok_or("no test running")?;
                t.stop();
                Ok(json!({"kind": t.kind}))
            }
            "history" => Ok(self.history.tail(req.get("seconds").and_then(Value::as_u64).unwrap_or(3600) as usize)),
            "csv" => Ok(Value::String(self.history.csv(req.get("seconds").and_then(Value::as_f64)))),
            "export" => {
                let p = name_arg("profile")?;
                let t = self.cfg.profile(&p).ok_or_else(|| format!("no profile named \"{p}\""))?;
                Ok(json!({"omarchy_oc_profile": 1, "name": p, "tune": t}))
            }
            "fans" => fans_proxy(&self.fans, req),
            "clear-alert" => {
                self.alert = None;
                Ok(json!({}))
            }
            "probe" => Ok(json!({
                "smu_family": self.smu_family, "smu": self.smu.is_some(), "smu_error": self.smu_error,
                "pm_table": self.pm, "pm_error": self.pm_error, "stock": self.smu_stock,
                "originals": self.applier.originals.len(),
            })),
            other => Err(format!("unknown command \"{other}\"")),
        }
    }

    /// Where an edit of a built-in goes: "custom" while it is missing or
    /// still the empty default, else the first free "custom-N" (N = 2..),
    /// so a fork never overwrites a profile the user made.
    fn fork_name(&self) -> String {
        match self.cfg.profiles.get("custom") {
            None => return "custom".into(),
            Some(t) if *t == Tune::default() => return "custom".into(),
            Some(_) => {}
        }
        (2..).map(|n| format!("custom-{n}")).find(|n| !self.cfg.profile_exists(n)).expect("a free name")
    }

    fn reapply_if_active(&mut self, p: &str, origin: Origin) -> Result<Value, String> {
        if self.active == p {
            self.no_test_running()?;
            self.apply_profile(p, origin)
        } else {
            Ok(json!({"profile": p, "applied": false}))
        }
    }
}

/// What an edit of `keys` applies as.
fn edit_origin<'a>(keys: impl IntoIterator<Item = &'a String>) -> Origin {
    if keys.into_iter().any(|k| k.starts_with("fans.")) { Origin::User } else { Origin::Edit }
}

/// Ticks of per-thread clocks kept for one CPU test (2 h at 1 Hz).
const MAX_CLOCK_ROWS: usize = 7200;
/// Without a load window: how long the CPU tester's light-load reference
/// phase may take from `stress-begin`.
const REFERENCE_SECONDS: f64 = 3.0;
/// Samples this close to either end of a per-core phase are left out: the
/// phase boundary is known to the millisecond, the sample time to the tick.
const PHASE_MARGIN: f64 = 1.0;

/// The history window `(from, until)` of a test that started at `started`
/// and is recorded at `ended`, trimmed to its load.
fn test_window(h: &History, load: &LoadWindow, kind: &str, started: f64, ended: f64) -> (f64, f64) {
    let from = load.from.unwrap_or_else(|| {
        if kind == "gpu" {
            // The GPU sits in RC6 (0 MHz) until the load starts.
            h.first_where("gpu_mhz", started, |v| v > 0.0).unwrap_or(started)
        } else {
            started + REFERENCE_SECONDS
        }
    });
    (from.max(started), load.until.unwrap_or(ended).min(ended))
}

/// The load window of a run that ends: the one the CLI sent in
/// `r["load"]`, else the one the daemon read from its own run's progress.
fn run_load(r: &Value, st: &StressState) -> LoadWindow {
    r.get("load").and_then(|v| serde_json::from_value::<LoadWindow>(v.clone()).ok()).filter(|l| l.from.is_some()).unwrap_or_else(|| st.load.clone())
}

/// Each phase's tested core clock from the per-tick thread clocks
/// (`clocks`, columns in `cpus` order), skipping [`PHASE_MARGIN`] at both
/// ends. A phase with no sample is left out.
fn core_clocks(load: &LoadWindow, until: f64, clocks: &[(f64, Vec<f32>)], cpus: &[u32]) -> Vec<CorePeak> {
    load.cores
        .iter()
        .filter_map(|ph| {
            let col = cpus.iter().position(|c| Some(*c) == ph.cpu)?;
            let (lo, hi) = (ph.from + PHASE_MARGIN, ph.until.unwrap_or(until).min(until) - PHASE_MARGIN);
            let v: Vec<f64> = clocks
                .iter()
                .filter(|(t, _)| *t >= lo && *t <= hi)
                .filter_map(|(_, row)| row.get(col).map(|m| *m as f64))
                .filter(|m| m.is_finite() && *m > 0.0)
                .collect();
            (!v.is_empty()).then(|| CorePeak {
                core: ph.core,
                cpu: ph.cpu,
                mhz_avg: round1(v.iter().sum::<f64>() / v.len() as f64),
                mhz_min: round1(v.iter().copied().fold(f64::MAX, f64::min)),
                samples: v.len(),
            })
        })
        .collect()
}

/// Each core tier's clock over the load window `from..=until` of an
/// all-core run, from the per-tick thread clocks (`clocks`, columns in
/// `tiers` order: each thread's tier): the mean and lowest of every sample
/// of every thread in the tier. Empty on a uniform CPU (one tier), where
/// the all-thread mean already says it, and when no tier has a sample.
fn tier_clocks(from: f64, until: f64, clocks: &[(f64, Vec<f32>)], tiers: &[&str]) -> BTreeMap<String, TierPeak> {
    let mut samples: BTreeMap<&str, Vec<f64>> = tiers.iter().map(|t| (*t, Vec::new())).collect();
    if samples.len() < 2 {
        return BTreeMap::new();
    }
    for (_, row) in clocks.iter().filter(|(t, _)| *t >= from && *t <= until) {
        for (tier, m) in tiers.iter().zip(row) {
            let m = *m as f64;
            if m.is_finite() && m > 0.0 {
                samples.get_mut(tier).expect("every tier has a bucket").push(m);
            }
        }
    }
    samples
        .into_iter()
        .filter(|(_, v)| !v.is_empty())
        .map(|(tier, v)| {
            let p = TierPeak {
                mhz_avg: round1(v.iter().sum::<f64>() / v.len() as f64),
                mhz_min: round1(v.iter().copied().fold(f64::MAX, f64::min)),
            };
            (tier.to_string(), p)
        })
        .collect()
}

/// A test's figures over the history window `from..=until`: a GPU run gets
/// peak temperature and power and mean clock; a CPU run peak temperature
/// and package power, mean and lowest clock (of the fastest thread on a
/// per-core run, the all-thread mean otherwise), `cores` and `tiers`. None
/// when the window holds no sample.
fn test_peaks(h: &History, kind: &str, from: f64, until: f64, per_core: bool, cores: Vec<CorePeak>, tiers: BTreeMap<String, TierPeak>) -> Option<TestPeaks> {
    let st = |s: &str| h.stats_between(s, from, until);
    let max = |s: &str| st(s).map(|x| round1(x.max));
    let n = |s: &str| st(s).map_or(0, |x| x.n);
    let p = if kind == "gpu" {
        TestPeaks {
            gpu_temp: max("gpu_temp"),
            gpu_w: max("gpu_w"),
            gpu_mhz_avg: st("gpu_mhz").map(|x| round1(x.avg)),
            samples: n("gpu_mhz").max(n("gpu_temp")),
            ..Default::default()
        }
    } else {
        let series = if per_core { "cpu_mhz_max" } else { "cpu_mhz" };
        let mhz = st(series);
        TestPeaks {
            cpu_temp: max("cpu_temp"),
            cpu_w: max("cpu_w"),
            cpu_mhz_avg: mhz.map(|x| round1(x.avg)),
            cpu_mhz_min: mhz.map(|x| round1(x.min)),
            cpu_mhz_series: mhz.map(|_| series.to_string()),
            cores,
            tiers,
            samples: mhz.map_or(0, |x| x.n),
            ..Default::default()
        }
    };
    (p.samples > 0).then_some(p)
}

/// Forward a fan request to omarchy-fand (the fan backend); only its
/// control commands pass.
pub fn fans_proxy(fans: &Fans, req: &Value) -> Result<Value, String> {
    let inner = req.get("req").cloned().ok_or("missing \"req\"")?;
    let c = inner.get("cmd").and_then(Value::as_str).unwrap_or("");
    const ALLOWED: [&str; 9] = ["status", "profile", "curve", "tuning", "fan", "calibrate", "retest", "mode", "rescan"];
    if !ALLOWED.contains(&c) {
        return Err(format!("fans: command \"{c}\" is not allowed"));
    }
    fans.call(&inner)
}

pub struct Proc {
    pub comm: String,
    pub argv0: String,
    pub cmdline: String,
    pub gamemode: bool,
}

pub fn processes(sys: &Sys, want_env: bool) -> Vec<Proc> {
    let mut v = Vec::new();
    for p in sys.list("/proc") {
        if !p.file_name().is_some_and(|n| n.to_string_lossy().bytes().all(|b| b.is_ascii_digit())) {
            continue;
        }
        let Some(comm) = crate::util::read_trim(&p.join("comm")) else { continue };
        let raw = std::fs::read(p.join("cmdline")).unwrap_or_default();
        if raw.is_empty() {
            continue; // kernel thread
        }
        let cmdline = String::from_utf8_lossy(&raw).replace('\0', " ");
        let first = raw.split(|b| *b == 0).next().unwrap_or_default();
        let argv0 = String::from_utf8_lossy(first).rsplit(['/', '\\']).next().unwrap_or("").to_string();
        let gamemode = want_env
            && (comm == "gamemoderun"
                || std::fs::read(p.join("environ")).is_ok_and(|e| e.windows(15).any(|w| w == b"libgamemodeauto")));
        v.push(Proc { comm, argv0, cmdline, gamemode });
    }
    v
}

pub fn rule_matches(r: &Rule, procs: &[Proc]) -> bool {
    if let Some(pat) = r.matcher.strip_prefix("process:") {
        return procs.iter().any(|p| glob(pat, &p.comm) || glob(pat, &p.argv0));
    }
    match r.matcher.as_str() {
        // Steam starts every game under `reaper SteamLaunch AppId=N`.
        "steam-game" => procs.iter().any(|p| p.comm == "reaper" && p.cmdline.contains("SteamLaunch") && !p.cmdline.contains("AppId=0 ")),
        "gamemode" => procs.iter().any(|p| p.gamemode),
        _ => false,
    }
}

/// `omarchy-ocd restore`: put back every snapshotted knob and the SMU stock
/// limits, without a running daemon (systemd ExecStopPost).
pub fn restore(sys: Sys, paths: Paths) -> Vec<String> {
    restore_with(sys, paths, |sys| Ok(Box::new(Smu::open(sys)?)))
}

/// [`restore`], with `open` for the SMU's mailbox.
pub fn restore_with(sys: Sys, paths: Paths, open: impl Fn(&Sys) -> Result<Box<dyn SmuIo>, String>) -> Vec<String> {
    let mut out = Vec::new();
    // Settings that were unconfirmed or under test must not come back when
    // systemd restarts the daemon: drop its resume marker.
    if paths.state("dirty").exists() && std::fs::remove_file(paths.run("active")).is_ok() {
        out.push("dropped the resume marker (settings were unconfirmed or under test)".into());
    }
    let applied: SmuTune = read_json(&paths.run("smu-applied.json")).unwrap_or_default();
    let cpu = Cpu::detect(&sys);
    let supported = crate::smu::supported(&cpu.ident.vendor, cpu.ident.family, cpu.ident.model_id).is_some();
    let smu = (supported && !applied.is_empty()).then(|| open(&sys));
    if let Some(Ok(smu)) = &smu {
        crate::smu::ease(smu.as_ref(), &SmuTune::default(), &applied, &cpu.cores(), false);
    }
    let mut a = Applier::load(&sys, paths.run("original.json"));
    let r = a.restore_all();
    out.extend(r.changed.iter().map(|c| format!("restored {c}")));
    out.extend(r.errors.iter().map(|e| format!("error: {e}")));
    match smu {
        Some(Ok(smu)) => out.extend(restore_smu(smu.as_ref(), &paths)),
        Some(Err(e)) => out.push(format!("error: SMU: {e}")),
        None => {}
    }
    out
}

/// Put the SMU limits in run/smu-applied.json back to stock. The record
/// goes only when every field was restored; otherwise it keeps the ones
/// still set, for the next start or restore to retry.
pub fn restore_smu(dev: &dyn SmuIo, paths: &Paths) -> Vec<String> {
    let mut out = Vec::new();
    let applied: SmuTune = read_json(&paths.run("smu-applied.json")).unwrap_or_default();
    if applied.is_empty() {
        return out;
    }
    let stock: Option<PmLimits> = read_json(&paths.run("smu-stock.json"));
    let rep = crate::smu::apply(dev, &SmuTune::default(), &applied, stock.as_ref());
    out.extend(rep.sent.into_iter().map(|x| format!("smu {x}")));
    out.extend(rep.errors.into_iter().map(|e| format!("error: {e}")));
    if !rep.needs_reboot.is_empty() {
        out.push(format!("reboot to restore: {}", rep.needs_reboot.join(", ")));
    }
    if rep.applied.is_empty() {
        let _ = std::fs::remove_file(paths.run("smu-applied.json"));
    } else if let Ok(b) = serde_json::to_vec_pretty(&rep.applied) {
        let _ = write_atomic(&paths.run("smu-applied.json"), &b, 0o644);
    }
    out
}

/// The message after the daemon applied a profile as it started: "at boot"
/// for the boot profile; for the profile that was active before the daemon
/// restarted within the same boot, "again after a restart" (it was not a
/// boot). The panel shows the quoted name as its label ("Applied Perf at
/// boot").
fn start_message(profile: &str, origin: Origin) -> String {
    if origin == Origin::Resume {
        format!("Applied \"{profile}\" again after a restart")
    } else {
        format!("Applied \"{profile}\" at boot")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn start_message_says_boot() {
        assert_eq!(start_message("performance", Origin::Boot), "Applied \"performance\" at boot");
        assert_eq!(start_message("max", Origin::Resume), "Applied \"max\" again after a restart");
        assert!(!start_message("performance", Origin::Boot).contains("at start"));
    }

    fn p(comm: &str, cmd: &str) -> Proc {
        Proc { comm: comm.into(), argv0: cmd.split(' ').next().unwrap_or("").rsplit('/').next().unwrap_or("").into(), cmdline: cmd.into(), gamemode: false }
    }

    #[test]
    fn rules() {
        let procs = vec![p("reaper", "/home/u/.steam/reaper SteamLaunch AppId=1091500 -- foo"), p("blender", "/usr/bin/blender")];
        assert!(rule_matches(&Rule { matcher: "steam-game".into(), profile: "max".into() }, &procs));
        assert!(rule_matches(&Rule { matcher: "process:blend*".into(), profile: "max".into() }, &procs));
        assert!(!rule_matches(&Rule { matcher: "process:gimp".into(), profile: "max".into() }, &procs));
        assert!(!rule_matches(&Rule { matcher: "gamemode".into(), profile: "max".into() }, &procs));
    }

    fn col(n: &str) -> usize {
        SERIES.iter().position(|s| *s == n).unwrap()
    }

    /// History at 1 Hz over t = 100..=112: a light-load reference sample
    /// (t 100-101), load from 101.5 to 110.5, idle again after.
    fn run_history() -> History {
        let mut h = History::new(100);
        for t in 100..=112 {
            let loaded = (102..=110).contains(&t);
            let mut v = [None; SERIES.len()];
            v[col("cpu_mhz")] = Some(if loaded { 4800.0 } else { 1200.0 });
            v[col("cpu_mhz_max")] = Some(if loaded { 5500.0 } else { 3000.0 });
            v[col("cpu_temp")] = Some(if loaded { 80.0 } else { 45.0 });
            v[col("gpu_mhz")] = Some(if loaded { 2400.0 } else { 0.0 });
            v[col("gpu_temp")] = Some(50.0);
            h.push(t as f64, v);
        }
        h
    }

    #[test]
    fn test_peaks_skip_the_reference_phase() {
        let h = run_history();
        let load = LoadWindow { from: Some(101.5), until: Some(110.5), ..Default::default() };
        let (from, until) = test_window(&h, &load, "cpu", 100.0, 112.4);
        assert_eq!((from, until), (101.5, 110.5));
        let p = test_peaks(&h, "cpu", from, until, false, vec![], BTreeMap::new()).unwrap();
        assert_eq!(p.cpu_mhz_min, Some(4800.0), "no idle sample from the reference phase or after the end");
        assert_eq!(p.cpu_mhz_avg, Some(4800.0));
        assert_eq!(p.cpu_mhz_series.as_deref(), Some("cpu_mhz"));
        assert_eq!(p.samples, 9);
        // No window known (an older CLI): skip REFERENCE_SECONDS.
        let (from, until) = test_window(&h, &LoadWindow::default(), "cpu", 100.0, 110.0);
        assert_eq!((from, until), (103.0, 110.0));
        assert_eq!(test_peaks(&h, "cpu", from, until, false, vec![], BTreeMap::new()).unwrap().cpu_mhz_min, Some(4800.0));
        // The untrimmed window is what the bug looked like.
        assert_eq!(h.stats_between("cpu_mhz", 100.0, 112.4).unwrap().min, 1200.0);
    }

    #[test]
    fn gpu_peaks_skip_rc6_before_the_load() {
        let h = run_history();
        // From the progress lines.
        let load = LoadWindow { from: Some(101.5), until: Some(110.5), ..Default::default() };
        let (from, until) = test_window(&h, &load, "gpu", 100.0, 112.4);
        assert_eq!(test_peaks(&h, "gpu", from, until, false, vec![], BTreeMap::new()).unwrap().gpu_mhz_avg, Some(2400.0));
        // Without: from the first non-zero clock.
        let (from, until) = test_window(&h, &LoadWindow::default(), "gpu", 100.0, 110.0);
        assert_eq!(from, 102.0);
        let p = test_peaks(&h, "gpu", from, until, false, vec![], BTreeMap::new()).unwrap();
        assert_eq!(p.gpu_mhz_avg, Some(2400.0));
        assert_eq!(p.samples, 9);
        assert!(p.cpu_mhz_series.is_none());
    }

    #[test]
    fn per_core_run_uses_the_fastest_thread_and_each_core_clock() {
        let h = run_history();
        let p = test_peaks(&h, "cpu-per-core", 101.5, 110.5, true, vec![], BTreeMap::new()).unwrap();
        // One core works, the rest idle: the all-thread mean (4800) is not
        // the tested clock.
        assert_eq!(p.cpu_mhz_avg, Some(5500.0));
        assert_eq!(p.cpu_mhz_series.as_deref(), Some("cpu_mhz_max"));

        // Two cores (CPUs 0 and 2; CPU 1 is core 0's sibling), 10 s each.
        let load = LoadWindow {
            from: Some(100.0),
            until: Some(120.0),
            cores: vec![
                crate::testrun::CorePhase { core: 0, cpu: Some(0), from: 100.0, until: Some(110.0) },
                crate::testrun::CorePhase { core: 1, cpu: Some(2), from: 110.0, until: None },
            ],
            ..Default::default()
        };
        let cpus = [0, 1, 2];
        let clocks: Vec<(f64, Vec<f32>)> = (100..=121)
            .map(|t| {
                let t = t as f64;
                let c0 = if (100.5..110.0).contains(&t) { 5600.0 } else { 600.0 };
                let c2 = if (110.5..120.0).contains(&t) { 5400.0 } else { 600.0 };
                // Ramp at core 0's first loaded tick; core 1 one unread tick.
                let c0 = if t == 101.0 { 4000.0 } else { c0 };
                let c2 = if t == 115.0 { f32::NAN } else { c2 };
                (t, vec![c0, 3000.0, c2])
            })
            .collect();
        let cores = core_clocks(&load, 120.0, &clocks, &cpus);
        assert_eq!(cores.len(), 2);
        // Core 0: ticks 101..=109; the boundary ticks (100, 110) are out.
        assert_eq!(cores[0].core, 0);
        assert_eq!(cores[0].cpu, Some(0));
        assert_eq!(cores[0].samples, 9);
        assert_eq!(cores[0].mhz_min, 4000.0);
        assert_eq!(cores[0].mhz_avg, round1((4000.0 + 8.0 * 5600.0) / 9.0));
        // Core 1 (open phase, closed by the run's end): 111..=119 less NaN.
        assert_eq!((cores[1].core, cores[1].samples, cores[1].mhz_min, cores[1].mhz_avg), (1, 8, 5400.0, 5400.0));
        // A phase whose CPU is unknown is left out.
        let mut l2 = load.clone();
        l2.cores[0].cpu = Some(7);
        assert_eq!(core_clocks(&l2, 120.0, &clocks, &cpus).len(), 1);
        let p = test_peaks(&h, "cpu-per-core", 101.5, 110.5, true, cores, BTreeMap::new()).unwrap();
        let v = serde_json::to_value(&p).unwrap();
        assert_eq!(v["cores"][1], json!({"core": 1, "cpu": 2, "mhz_avg": 5400.0, "mhz_min": 5400.0, "samples": 8}));
        assert!(v.get("tiers").is_none(), "a per-core run has no tier clocks");
    }

    #[test]
    fn all_core_run_on_a_hybrid_part_keeps_each_tier_clock() {
        // Four threads: CPUs 0, 1 fast (Zen 4), CPUs 2, 3 dense (Zen 4c).
        let tiers = ["fast", "fast", "dense", "dense"];
        let clocks: Vec<(f64, Vec<f32>)> = (100..=112)
            .map(|t| {
                let t = t as f64;
                let loaded = (101.0..=110.0).contains(&t);
                let (f, d) = if loaded { (5040.0, 3720.0) } else { (600.0, 600.0) };
                // One dense dip and one fast dip inside the load; an unread
                // dense thread (NaN) and a 0 MHz offline-style reading are
                // skipped, not counted as minima.
                let f0 = if t == 105.0 { 4980.0 } else { f };
                let d2 = if t == 107.0 { 3690.0 } else { d };
                let d3 = if t == 103.0 { f32::NAN } else if t == 104.0 { 0.0 } else { d };
                (t, vec![f0, f, d2, d3])
            })
            .collect();
        let tiers_p = tier_clocks(101.0, 110.0, &clocks, &tiers);
        assert_eq!(tiers_p.len(), 2);
        let fast = &tiers_p["fast"];
        assert_eq!(fast.mhz_min, 4980.0);
        assert_eq!(fast.mhz_avg, round1((19.0 * 5040.0 + 4980.0) / 20.0));
        let dense = &tiers_p["dense"];
        assert_eq!(dense.mhz_min, 3690.0, "NaN and 0 MHz samples are not minima");
        // 10 ticks x 2 threads less one NaN and one zero = 18 samples.
        assert_eq!(dense.mhz_avg, round1((17.0 * 3720.0 + 3690.0) / 18.0));
        // The idle ticks before and after the load are outside the window.
        assert!(dense.mhz_min > 600.0 && fast.mhz_min > 600.0);

        // A uniform CPU (one tier): nothing, the all-thread mean says it.
        assert!(tier_clocks(101.0, 110.0, &clocks, &["fast"; 4]).is_empty());
        // No sample in the window: nothing.
        assert!(tier_clocks(200.0, 210.0, &clocks, &tiers).is_empty());
        // A window where only one tier read anything keeps just that tier.
        let partial = vec![(105.0, vec![5000.0, 5000.0, f32::NAN, f32::NAN])];
        let one = tier_clocks(101.0, 110.0, &partial, &tiers);
        assert_eq!(one.len(), 1);
        assert_eq!(one["fast"], TierPeak { mhz_avg: 5000.0, mhz_min: 5000.0 });

        // Serialised shape on the test's peaks; absent when empty.
        let h = run_history();
        let p = test_peaks(&h, "cpu", 101.5, 110.5, false, vec![], tiers_p).unwrap();
        let v = serde_json::to_value(&p).unwrap();
        assert_eq!(v["cpu_mhz_series"], json!("cpu_mhz"));
        assert_eq!(v["tiers"]["fast"], json!({"mhz_avg": 5037.0, "mhz_min": 4980.0}));
        assert_eq!(v["tiers"]["dense"]["mhz_min"], json!(3690.0));
        let back: TestPeaks = serde_json::from_value(v).unwrap();
        assert_eq!(back, p);
        let p = test_peaks(&h, "cpu", 101.5, 110.5, false, vec![], BTreeMap::new()).unwrap();
        assert!(serde_json::to_value(&p).unwrap().get("tiers").is_none());
        // An older result without the field still reads.
        let old: TestPeaks = serde_json::from_value(json!({"cpu_mhz_avg": 4800.0, "samples": 3})).unwrap();
        assert!(old.tiers.is_empty());
    }
}
