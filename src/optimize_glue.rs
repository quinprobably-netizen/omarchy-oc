//! The daemon side of the Curve Optimizer auto-optimizer: a child module of
//! `daemon` (it reaches [`Core`]'s private state), so daemon.rs only has a
//! few one-line hooks. The search itself is [`crate::optimize`].
//!
//! Each step goes through the daemon's own machinery:
//!
//! 1. the job is saved with the step under test (fsynced) — before anything
//!    is applied, so a crash under the step is found at the next start;
//! 2. the stress state and the dirty marker are set (the crash guard counts
//!    a crash against [`PROFILE`] and boots to stock);
//! 3. the step's settings are written into [`PROFILE`] and applied with
//!    `apply_profile` (no Keep/Revert window: the job itself is the
//!    supervisor; the profile never becomes the base, so it never applies
//!    at boot);
//! 4. the tester runs as the daemon's child (`TestRun`), and its verdict
//!    goes through `record_test` (machine checks during the step count as
//!    errors) and then here ([`Core::opt_verdict`]).
//!
//! The watchdog stays in force: a machine check fails the step's core and
//! the job goes on (backed off); a heat trip or a GPU hang pauses it, on
//! the watchdog's fallback profile.

use super::{Core, Origin, StressState};
use crate::optimize::{self, Job, Options, PROFILE, Phase, State, Step, Verdict};
use crate::testrun::{self, LoadWindow, TestRun};
use crate::util::now;
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};

impl Core {
    fn opt_save(&self) {
        if let Some(j) = &self.opt
            && let Err(e) = j.save(&self.paths.state(optimize::FILE))
        {
            eprintln!("omarchy-ocd: saving the optimizer job: {e}");
        }
    }

    /// The cores that can be tested, or set one by one.
    pub(super) fn physical_cores(&self) -> Vec<u32> {
        self.cpu.online().iter().map(|t| t.core).collect::<BTreeSet<_>>().into_iter().collect()
    }

    /// The job runs: nothing else may change the hardware.
    pub(super) fn opt_running(&self) -> bool {
        self.opt.as_ref().is_some_and(|j| j.state == State::Running)
    }

    /// At daemon start (after the crash guard): the saved job. One that was
    /// under a step went down with it: that offset failed, the core backs
    /// off, the job pauses and the profile keeps only safe values.
    pub(super) fn opt_load(&mut self) {
        let Some(mut job) = Job::load(&self.paths.state(optimize::FILE)) else { return };
        let was = job.state;
        let crashed = job.recover(now());
        if was == State::Running {
            // As in `opt_settle`, not under the profile that runs.
            if (job.active() || job.state == State::Failed) && self.active != PROFILE {
                self.cfg.profiles.insert(PROFILE.into(), job.tune_for(None));
                self.save_cfg();
            }
            // After what became of the boot profile.
            if !self.message.is_empty() {
                self.message.push_str("; ");
            }
            self.message.push_str(&job.message);
            if crashed {
                // After the crash guard's own alert, when it raised one.
                let ours = format!("Curve Optimizer search: {}", job.message);
                let text = match self.alert.take() {
                    Some(a) => format!("{a} {ours}"),
                    None => ours,
                };
                self.set_alert(text);
            }
        }
        self.opt = Some(job);
        self.opt_save();
    }

    /// Each tick: put the pre-job profile back when the job asks, else
    /// start the next step when none runs.
    pub(super) fn opt_tick(&mut self) {
        let Some(job) = &self.opt else { return };
        if self.test.is_some() || self.stress.is_some() {
            return;
        }
        if job.restore {
            self.opt_restore(None);
        }
        self.opt_settle();
        let Some(job) = &self.opt else { return };
        if job.state != State::Running || job.current.is_some() {
            return;
        }
        if self.pending.is_some() {
            self.opt_pause("Settings are waiting to be kept or confirmed; resume after", true);
            self.opt_restore(None);
            return;
        }
        let Some(step) = job.next_step(now()) else { return };
        if let Err(e) = self.opt_start_step(step) {
            // Off the step's settings at once.
            self.opt_pause(&e, true);
            self.opt_restore(None);
        }
    }

    /// Between steps the job's profile holds only values that passed (or
    /// the start values): never an offset that is untested or failed, so
    /// applying it from Home cannot bring one back. What else was set on it
    /// while the job waits stays. Not while it is the active profile (that
    /// would leave the hardware out of step with it).
    fn opt_settle(&mut self) {
        let Some(job) = &self.opt else { return };
        if !job.active() || job.current.is_some() || self.active == PROFILE {
            return;
        }
        let safe = job.tune_for(None);
        let held = self.cfg.profiles.get(PROFILE);
        let mut t = held.filter(|_| job.state == State::Paused).unwrap_or(&safe).clone();
        t.smu.co_all = safe.smu.co_all;
        t.smu.co_cores = safe.smu.co_cores;
        if held != Some(&t) {
            self.cfg.profiles.insert(PROFILE.into(), t);
            self.save_cfg();
        }
    }

    fn opt_pause(&mut self, why: &str, restore: bool) {
        if let Some(j) = self.opt.as_mut() {
            j.pause(why, restore);
            self.message = format!("Curve Optimizer search paused: {why}");
        }
        self.opt_save();
    }

    fn opt_start_step(&mut self, step: Step) -> Result<(), String> {
        if self.smu.is_none() {
            return Err(format!("the SMU is not available ({})", self.smu_error.clone().unwrap_or_default()));
        }
        let job = self.opt.as_mut().ok_or("no job")?;
        let tune = job.tune_for(Some(&step));
        tune.validate()?;
        job.begin(step.clone());
        let message = job.message.clone();
        // On disk before the offset goes on: a crash under it is found.
        job.save(&self.paths.state(optimize::FILE)).map_err(|e| format!("cannot save the job ({e}); not applying"))?;
        self.cfg.profiles.insert(PROFILE.into(), tune);
        let kind = if step.phase == Phase::Final { "cpu" } else { "cpu-per-core" };
        // The test state first, so the apply below leaves the marker set.
        self.set_dirty(PROFILE)?;
        self.stress = Some(StressState {
            kind: kind.into(),
            started: now(),
            profile: PROFILE.into(),
            seconds: Some(step.seconds),
            core_seconds: None,
            pid: None,
            load: LoadWindow::default(),
            clocks: Vec::new(),
        });
        let applied = self.apply_profile(PROFILE, Origin::Optimize);
        let errors: Vec<String> = match &applied {
            Ok(v) => v["report"]["errors"].as_array().map(|a| a.iter().filter_map(|e| e.as_str().map(String::from)).collect()).unwrap_or_default(),
            Err(e) => vec![e.clone()],
        };
        let cmd = match step.core {
            Some(c) => Ok(testrun::core_command(c, step.seconds, &self.paths.bin_dir)),
            None => testrun::command("cpu", step.seconds, self.physical_cores().len(), &self.paths.bin_dir),
        };
        let run = if errors.is_empty() { cmd.and_then(|c| TestRun::spawn(kind, c)).map_err(|e| format!("cannot start the tester: {e}")) } else { Err(format!("could not apply \"{PROFILE}\": {}", errors.join("; "))) };
        match run {
            Ok(run) => {
                self.test = Some(run);
                self.message = format!("Curve Optimizer search: {message}");
                Ok(())
            }
            Err(e) => {
                self.stress = None;
                self.clear_dirty();
                Err(e)
            }
        }
    }

    /// Back to the profile that was active when the job started: never an
    /// unkept overclock (that needs Keep/Revert), one that would be refused
    /// or that the watchdog stepped in on, or the job's own profile; stock
    /// then. Or to `stay`, where the watchdog has just gone.
    pub(super) fn opt_restore(&mut self, stay: Option<&str>) {
        let Some(job) = self.opt.as_mut() else { return };
        job.restore = false;
        let from = job.from.clone();
        let target = match (stay, self.cfg.profile(&from)) {
            (Some(stay), _) => stay.to_string(),
            (_, Some(t)) if from != PROFILE && !self.tripped.contains(&from) && self.check_tune(&t).is_ok() && (!self.risky(&t) || self.cfg.stable(&from, &t).is_some_and(|s| s.confirmed)) => from,
            _ => "stock".to_string(),
        };
        if self.active != target {
            let _ = self.apply_profile(&target, Origin::Optimize);
        }
        if let Some(j) = &self.opt {
            self.message = format!("Curve Optimizer search: {} · back on \"{target}\"{}", j.message, self.with_errors());
            // A stop mid-step leaves that step's offset in the profile:
            // back to the values that passed (once done, the result).
            if self.active != PROFILE {
                let safe = j.tune_for(None);
                self.cfg.profiles.insert(PROFILE.into(), safe);
                self.save_cfg();
            }
        }
        self.opt_save();
    }

    /// The step's verdict, from `finish_test`: `r` is the test's own
    /// outcome, `rec` what `record_test` made of it (with kernel-reported
    /// hardware errors). A tester that could not run, or that something
    /// else stopped before its time, pauses the job; it says nothing about
    /// the offset.
    pub(super) fn opt_verdict(&mut self, r: &Value, rec: Option<&Value>) {
        let Some(phase) = self.opt.as_ref().and_then(|j| j.current.as_ref()).map(|s| s.phase) else { return };
        if phase != Phase::Final {
            self.opt_drop_step_record();
        }
        let res = rec.map(|v| &v["result"]);
        let detail = res.unwrap_or(r)["detail"].as_str().unwrap_or("");
        if r["exit"].as_i64() == Some(2) {
            self.opt_pause(&format!("the tester could not run ({detail})"), true);
            return;
        }
        if rec.is_some_and(|v| v["recorded"] == json!(false)) {
            self.opt_pause(&format!("the tester was cut short ({detail})"), true);
            return;
        }
        let pick = |k: &str| res.map(|x| &x[k]).filter(|v| !v.is_null()).unwrap_or(&r[k]);
        let core_errors: BTreeMap<u32, u64> = r["cores"]
            .as_array()
            .map(|a| a.iter().filter_map(|c| Some((c["core"].as_u64()? as u32, c["errors"].as_u64().unwrap_or(0)))).collect())
            .unwrap_or_default();
        let peak = res.and_then(|x| x["peaks"]["cores"].get(0)).and_then(|p| serde_json::from_value(p.clone()).ok());
        let v = Verdict {
            passed: pick("passed").as_bool().unwrap_or(false),
            errors: pick("errors").as_u64().unwrap_or(0),
            core_errors,
            seconds: pick("seconds").as_f64().unwrap_or(0.0),
            crashed: false,
            peak,
        };
        let Some(job) = self.opt.as_mut() else { return };
        job.record(&v, now());
        let (state, safe) = (job.state, job.tune_for(None));
        if state != State::Running {
            // Between runs the profile holds safe values only (the result,
            // once done: the settings the final run just passed).
            self.cfg.profiles.insert(PROFILE.into(), safe);
            if state == State::Done {
                self.opt_record_result();
            }
            self.save_cfg();
        }
        if let Some(j) = &self.opt {
            self.message = format!("Curve Optimizer search: {}", j.message);
        }
        self.opt_save();
    }

    /// A search or confirmation step loads one core alone for a few
    /// minutes: `record_test` filed it on [`PROFILE`] as a per-core run,
    /// but it says nothing about the profile as a whole (the other cores
    /// were not loaded), so it must not read as the profile's CPU test, and
    /// never as its per-core pass. Dropped right after it is recorded.
    fn opt_drop_step_record(&mut self) {
        if let Some(rec) = self.cfg.stability.get_mut(PROFILE) {
            rec.cpu = None;
            rec.cpu_per_core = None;
        }
    }

    /// The final run passed: its record on [`PROFILE`] becomes the whole
    /// job's (every core's own clock from its confirmation run, the load
    /// time of every step). It stays an all-core result (kind "cpu"): the
    /// search's short single-core steps at offsets one step deeper are not
    /// the per-core test, so the profile reads "per-core untested" until a
    /// normal per-core test passes on it.
    fn opt_record_result(&mut self) {
        let Some(job) = &self.opt else { return };
        let t = job.tune_for(None);
        let peaks: Vec<_> = job.cores.iter().filter_map(|c| c.peak.clone()).collect();
        let (n, loaded) = (job.cores.len(), job.loaded);
        let rec = self.cfg.stability_mut(PROFILE, &t);
        if let Some(res) = rec.cpu.as_mut().filter(|r| r.passed) {
            res.seconds = loaded;
            res.detail = format!("Curve Optimizer search: {n} core{} one at a time, then all together", if n == 1 { "" } else { "s" });
            res.peaks.get_or_insert_with(Default::default).cores = peaks;
            res.kind = "cpu".into();
        }
        rec.cpu_per_core = None;
    }

    /// From `fallback`, before it fails the running test: a machine check
    /// is the step's failure (the verdict that follows records it); any
    /// other trip pauses the job on the watchdog's profile.
    pub(super) fn opt_watchdog(&mut self, kind: &str, reason: &str) {
        let Some(job) = &self.opt else { return };
        if job.current.is_none() || kind == "mce" {
            return;
        }
        self.opt_pause(&format!("Watchdog: {reason}"), false);
    }

    /// `optimize-*` requests, and the guards other requests need while a
    /// job owns [`PROFILE`]; None: not ours, `handle` goes on.
    pub(super) fn opt_command(&mut self, cmd: &str, req: &Value) -> Option<Result<Value, String>> {
        let active = self.opt.as_ref().is_some_and(Job::active);
        match cmd {
            "optimize-start" => Some(self.opt_start(req)),
            "optimize-stop" => Some(self.opt_stop()),
            "optimize-resume" => Some(self.opt_resume()),
            "optimize-status" => Some(Ok(self.opt_status())),
            // Stop on the Test page means the job's run.
            "test-stop" if self.opt.as_ref().is_some_and(|j| j.current.is_some()) => Some(self.opt_stop()),
            "test-start" | "stress-begin" if self.opt_running() => Some(Err("stop the Curve Optimizer search first".into())),
            "rename" | "delete" if active && [req["from"].as_str(), req["profile"].as_str()].contains(&Some(PROFILE)) => {
                Some(Err(format!("\"{PROFILE}\" belongs to the Curve Optimizer search; stop it first")))
            }
            _ => None,
        }
    }

    fn opt_start(&mut self, req: &Value) -> Result<Value, String> {
        if self.opt.as_ref().is_some_and(Job::active) {
            return Err("a Curve Optimizer search is already under way (resume or stop it)".into());
        }
        if self.smu.is_none() {
            return Err(format!("the Curve Optimizer needs the SMU ({})", self.smu_error.clone().unwrap_or_default()));
        }
        if self.stress.is_some() || self.test.is_some() {
            return Err("a test is already running".into());
        }
        self.no_pending()?;
        let d = Options::default();
        let int = |k: &str, def: i64| req.get(k).and_then(Value::as_i64).unwrap_or(def);
        let uint = |k: &str, def: u32| req.get(k).and_then(Value::as_u64).map(|v| v.min(u32::MAX as u64) as u32).unwrap_or(def);
        let cores = match req.get("cores") {
            None | Some(Value::Null) => Vec::new(),
            Some(Value::Array(a)) => a.iter().map(|c| c.as_u64().map(|c| c as u32).ok_or("cores: a list of core numbers")).collect::<Result<_, _>>()?,
            Some(_) => return Err("cores: a list of core numbers".into()),
        };
        let options = Options {
            floor: int("floor", d.floor as i64).clamp(i32::MIN as i64, i32::MAX as i64) as i32,
            step: int("step", d.step as i64).clamp(i32::MIN as i64, i32::MAX as i64) as i32,
            seconds: uint("seconds", d.seconds),
            confirm_seconds: uint("confirm_seconds", d.confirm_seconds),
            final_seconds: uint("final_seconds", d.final_seconds),
            cores,
            margin: uint("margin", d.margin),
        };
        let from = self.active.clone();
        let base = self.cfg.profile(&from).unwrap_or_default();
        let job = Job::new(options, &from, &base, &self.physical_cores(), now())?;
        self.message = format!("Curve Optimizer search started on \"{from}\"");
        self.opt = Some(job);
        self.opt_save();
        // The first step starts with the next tick.
        Ok(self.opt_status())
    }

    fn opt_stop(&mut self) -> Result<Value, String> {
        let job = self.opt.as_mut().ok_or("the optimizer is not running")?;
        let running_step = job.current.is_some();
        job.stop(now())?;
        if running_step && let Some(t) = self.test.as_mut() {
            // Its verdict is ignored; the pre-job profile comes back once
            // the tester is gone (`opt_tick`).
            t.stop();
        }
        self.message = "Curve Optimizer search stopped".into();
        self.opt_save();
        self.opt_tick();
        Ok(self.opt_status())
    }

    fn opt_resume(&mut self) -> Result<Value, String> {
        if self.smu.is_none() {
            return Err("the Curve Optimizer needs the SMU".into());
        }
        if self.stress.is_some() || self.test.is_some() {
            return Err("a test is already running".into());
        }
        self.no_pending()?;
        self.opt.as_mut().ok_or("nothing to resume")?.resume()?;
        self.message = "Curve Optimizer search resumed".into();
        self.opt_save();
        Ok(self.opt_status())
    }

    /// `status.optimize`: the job, or `{"state": "idle"}`; with `estimate`,
    /// how long a fresh search with the default options takes at most on
    /// the active profile (for the CPU page's "~N h"), and `defaults`,
    /// those options (what Start uses: the step, its length, the margin
    /// the Test page's text states).
    pub(super) fn opt_status(&self) -> Value {
        let t = now();
        let mut v = match &self.opt {
            Some(j) => j.json(t),
            None => json!({"state": "idle", "profile": PROFILE}),
        };
        let base = self.cfg.profile(&self.active).unwrap_or_default();
        v["estimate"] = json!(Job::estimate(&Options::default(), &base, &self.physical_cores()).map(f64::round));
        v["defaults"] = json!(Options::default());
        v["available"] = json!(self.smu.is_some());
        v
    }
}
