//! Curve Optimizer auto-optimizer: a CoreCycler-style search for the most
//! negative stable offset of each physical core, as a pure state machine.
//! The daemon drives it (`daemon/optimize` glue): it asks for the next
//! [`Step`], persists the job, applies [`Job::tune_for`] to the dedicated
//! [`PROFILE`] and runs the tester; the verdict comes back through
//! [`Job::record`]. Nothing here touches hardware or files except
//! [`Job::load`] / [`Job::save`].
//!
//! The search, one core at a time (the others stay at their start values
//! or the result found for them):
//!
//! * **search** from the core's start value (the profile's current one)
//!   down by `step` to `floor`, each step that core loaded alone for
//!   `seconds`;
//! * an error at an offset stops the descent: the last passing offset is
//!   the candidate (no pass yet: back off by `step` towards the ceiling, the
//!   start value or 0, whichever is higher, and test again);
//! * **confirm** the candidate with a longer run (`confirm_seconds`); an
//!   error there backs it off by `step` and confirms again;
//! * the core's result is then **backed off** from that deepest confirmed
//!   offset by a safety margin, `margin` steps towards 0 (default one
//!   step: −25 confirmed gives −20), never past 0 or the ceiling. A few
//!   minutes without an error at an offset is not proof it is stable, so
//!   the result is a *candidate* for the per-core test, not a verdict;
//!   the deepest confirmed value is kept beside it (`deepest`);
//! * once every core has a result, a **final** all-core run at all of them
//!   (`final_seconds`), at the backed-off values. Errors there back off the cores they were seen on
//!   (every core when nobody is blamed: a machine check, the watchdog, a
//!   crash) and the final run repeats, at most [`MAX_FINAL_ATTEMPTS`] times.
//!
//! A core that has errors even at its ceiling fails the whole job: the
//! settings under the Curve Optimizer are unstable, which no offset fixes.
//!
//! Crash safety: the daemon saves the job with the step under test
//! (`current`) *before* it applies the offset. A job found on disk with a
//! step in progress means the machine (or the daemon) went down under that
//! offset: [`Job::recover`] records it as a failure for that core, backs it
//! off and leaves the job paused until the user resumes it. The offset
//! that crashed is never applied again.

use crate::config::CorePeak;
use crate::tune::{Bounds, Tune};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::Path;

/// The profile the job writes its steps and its result into. A user
/// profile (never a built-in), created or overwritten by the job.
pub const PROFILE: &str = "auto-co";
/// The job's file in the daemon's state dir.
pub const FILE: &str = "optimize.json";
/// Final all-core runs before the job gives up.
pub const MAX_FINAL_ATTEMPTS: u32 = 3;
/// Time a step takes beyond its load, for the ETA: spawning the tester and
/// its light-load reference phase.
pub const STEP_OVERHEAD: u32 = 5;
/// Shortest step, as `testrun::MIN_CORE_SECONDS`.
pub const MIN_SECONDS: u32 = 10;
/// Largest safety margin, in steps.
pub const MAX_MARGIN: u32 = 3;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
#[serde(default, deny_unknown_fields)]
pub struct Options {
    /// The deepest offset tried.
    pub floor: i32,
    /// How far each search step goes down, and each back-off goes up.
    pub step: i32,
    /// Length of each search step (one core loaded alone), s.
    pub seconds: u32,
    /// Length of each core's confirmation run, s.
    pub confirm_seconds: u32,
    /// Length of the final all-core run, s.
    pub final_seconds: u32,
    /// Physical cores to tune; empty: every core.
    pub cores: Vec<u32>,
    /// Steps each result backs off from the deepest confirmed offset,
    /// towards 0 (see [`CoreJob::candidate`]); 0 keeps the deepest.
    pub margin: u32,
}

impl Default for Options {
    fn default() -> Self {
        Options { floor: -30, step: 5, seconds: 120, confirm_seconds: 300, final_seconds: 600, cores: Vec::new(), margin: 1 }
    }
}

impl Options {
    /// Out-of-range values are refused, never clamped (as [`Tune::validate`]).
    pub fn validate(&self, all: &[u32]) -> Result<(), String> {
        let (lo, _) = Bounds::CO;
        if self.floor < lo || self.floor > 0 {
            return Err(format!("floor {} is outside {lo}..0", self.floor));
        }
        if !(1..=15).contains(&self.step) {
            return Err(format!("step {} is outside 1..15", self.step));
        }
        if !(MIN_SECONDS..=3600).contains(&self.seconds) {
            return Err(format!("seconds {} is outside {MIN_SECONDS}..3600", self.seconds));
        }
        if !(MIN_SECONDS..=7200).contains(&self.confirm_seconds) {
            return Err(format!("confirm_seconds {} is outside {MIN_SECONDS}..7200", self.confirm_seconds));
        }
        if self.margin > MAX_MARGIN {
            return Err(format!("margin {} is outside 0..{MAX_MARGIN} steps", self.margin));
        }
        if !(30..=14_400).contains(&self.final_seconds) {
            return Err(format!("final_seconds {} is outside 30..14400", self.final_seconds));
        }
        if let Some(c) = self.cores.iter().find(|c| !all.contains(c)) {
            return Err(format!("core {c} does not exist"));
        }
        if all.is_empty() {
            return Err("no CPU cores found".into());
        }
        Ok(())
    }
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Running,
    /// Waiting for the user: after a crash, a watchdog trip, a tester that
    /// could not run, or a daemon restart.
    Paused,
    /// Every core has a result and the final run passed.
    Done,
    Failed,
    Stopped,
}

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Phase {
    Search,
    Confirm,
    Final,
}

/// Where one core's search stands.
#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(tag = "state", rename_all = "lowercase")]
pub enum CoreState {
    /// The next offset to search.
    Search { offset: i32 },
    /// The candidate to confirm.
    Confirm { offset: i32 },
    Done { offset: i32 },
    /// Errors even at its ceiling.
    Failed,
}

/// One tested offset.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Trial {
    pub offset: i32,
    pub phase: Phase,
    pub passed: bool,
    pub errors: u64,
    /// The machine or the daemon went down under it.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub crashed: bool,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct CoreJob {
    pub core: u32,
    /// Its offset when the job started (clamped to the floor).
    pub start: i32,
    /// The highest offset a back-off goes to: the start or 0.
    pub ceiling: i32,
    pub state: CoreState,
    /// The lowest offset that passed a search step.
    pub best: Option<i32>,
    /// The highest offset that failed.
    pub failed_at: Option<i32>,
    pub trials: Vec<Trial>,
    /// The deepest offset that passed its confirmation run; the result
    /// (`Done`) is this backed off by the margin.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub deepest: Option<i32>,
    /// Its clock during its confirmation run.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peak: Option<CorePeak>,
}

impl CoreJob {
    fn new(core: u32, value: i32, floor: i32) -> CoreJob {
        let start = value.max(floor);
        CoreJob { core, start, ceiling: start.max(0), state: CoreState::Search { offset: start }, best: None, failed_at: None, trials: Vec::new(), deepest: None, peak: None }
    }

    /// One step up from `o`, never past the ceiling; None at the ceiling.
    fn back_off(&self, o: i32, step: i32) -> Option<i32> {
        (o < self.ceiling).then(|| (o + step).min(self.ceiling))
    }

    fn note_fail(&mut self, o: i32) {
        self.failed_at = Some(self.failed_at.map_or(o, |f| f.max(o)));
    }

    fn on_search(&mut self, o: i32, passed: bool, step: i32, floor: i32) {
        if passed {
            self.best = Some(self.best.map_or(o, |b| b.min(o)));
            let next = (o - step).max(floor);
            let open = next < o && self.failed_at.is_none_or(|f| next > f);
            self.state = if open { CoreState::Search { offset: next } } else { CoreState::Confirm { offset: o } };
        } else {
            self.note_fail(o);
            self.state = match self.best.filter(|b| *b > o) {
                Some(b) => CoreState::Confirm { offset: b },
                None => match self.back_off(o, step) {
                    Some(up) => CoreState::Search { offset: up },
                    None => CoreState::Failed,
                },
            };
        }
    }

    /// The result for a deepest confirmed offset `o`: `margin` steps of
    /// `step` back towards 0, never past 0 (a negative offset never turns
    /// positive) nor the ceiling. An offset at or above 0 stays.
    pub fn candidate(&self, o: i32, step: i32, margin: u32) -> i32 {
        if o >= 0 {
            return o;
        }
        let back = step.saturating_mul(margin.min(MAX_MARGIN) as i32);
        o.saturating_add(back).min(0).min(self.ceiling)
    }

    fn on_confirm(&mut self, o: i32, passed: bool, step: i32, margin: u32) {
        if passed {
            self.deepest = Some(o);
            self.state = CoreState::Done { offset: self.candidate(o, step, margin) };
            return;
        }
        self.note_fail(o);
        self.best = None;
        self.state = match self.back_off(o, step) {
            Some(up) => CoreState::Confirm { offset: up },
            None => CoreState::Failed,
        };
    }

    /// The value it holds while another core is tested: its result, its
    /// candidate, the last offset that passed, else the next to try (its
    /// start, or a back-off from a failure).
    pub fn settled(&self) -> i32 {
        match self.state {
            CoreState::Done { offset } | CoreState::Confirm { offset } => offset,
            CoreState::Search { offset } => self.best.unwrap_or(offset),
            CoreState::Failed => self.ceiling,
        }
    }

    /// Seconds its remaining steps take at most: every search step to the
    /// floor (or just above the failure), then the confirmation.
    fn remaining(&self, o: &Options) -> u64 {
        let per = |s: u32| (s + STEP_OVERHEAD) as u64;
        match self.state {
            CoreState::Search { offset } => {
                let lo = self.failed_at.map_or(o.floor, |f| (f + 1).max(o.floor));
                let n = if offset >= lo { ((offset - lo) / o.step.max(1) + 1) as u64 } else { 1 };
                n * per(o.seconds) + per(o.confirm_seconds)
            }
            CoreState::Confirm { .. } => per(o.confirm_seconds),
            CoreState::Done { .. } | CoreState::Failed => 0,
        }
    }
}

/// The step under test: saved before its offset is applied.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Step {
    pub phase: Phase,
    /// The core loaded alone; None for the final all-core run.
    pub core: Option<u32>,
    pub offset: Option<i32>,
    pub seconds: u32,
    pub started: f64,
}

/// A step's outcome, from the daemon's test verdict.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Verdict {
    pub passed: bool,
    /// Computation errors plus kernel-reported hardware errors.
    pub errors: u64,
    /// Errors per core, when the tester says (the final all-core run).
    pub core_errors: BTreeMap<u32, u64>,
    /// Seconds the step loaded the machine.
    pub seconds: f64,
    pub crashed: bool,
    /// The loaded core's clock (a per-core step).
    pub peak: Option<CorePeak>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Job {
    pub state: State,
    pub options: Options,
    /// The profile written (always [`PROFILE`]).
    pub profile: String,
    /// The profile active when the job started: restored when it ends.
    pub from: String,
    /// Its settings then: every step is these with other CO values.
    pub base: Tune,
    /// Every physical core's offset in `base`.
    pub base_values: BTreeMap<u32, i32>,
    /// The cores tuned, in test order.
    pub cores: Vec<CoreJob>,
    pub current: Option<Step>,
    pub final_attempts: u32,
    pub final_trials: Vec<Trial>,
    pub message: String,
    pub started: f64,
    pub finished: Option<f64>,
    /// Seconds of load completed.
    pub loaded: f64,
    /// The daemon still has to put `from` back (a terminal state or a
    /// pause it did not hand to the watchdog).
    #[serde(default)]
    pub restore: bool,
}

/// A core's offset in a tune: its own value, else the all-core one, else 0.
pub fn co_of(t: &Tune, core: u32) -> i32 {
    t.smu.co_cores.get(&core).copied().or(t.smu.co_all).unwrap_or(0)
}

fn fmt_co(v: i32) -> String {
    match v {
        0 => "0".into(),
        v if v < 0 => format!("−{}", -v),
        v => format!("+{v}"),
    }
}

impl Job {
    /// A new running job on `base` (the settings of profile `from`) over
    /// the physical cores `all`.
    pub fn new(options: Options, from: &str, base: &Tune, all: &[u32], now: f64) -> Result<Job, String> {
        options.validate(all)?;
        let base_values: BTreeMap<u32, i32> = all.iter().map(|c| (*c, co_of(base, *c))).collect();
        let tuned: Vec<u32> = if options.cores.is_empty() { all.to_vec() } else { all.iter().copied().filter(|c| options.cores.contains(c)).collect() };
        let cores = tuned.iter().map(|c| CoreJob::new(*c, base_values[c], options.floor)).collect();
        Ok(Job {
            state: State::Running,
            options,
            profile: PROFILE.into(),
            from: from.into(),
            base: base.clone(),
            base_values,
            cores,
            current: None,
            final_attempts: 0,
            final_trials: Vec::new(),
            message: String::new(),
            started: now,
            finished: None,
            loaded: 0.0,
            restore: false,
        })
    }

    pub fn load(path: &Path) -> Option<Job> {
        std::fs::read(path).ok().and_then(|b| serde_json::from_slice(&b).ok())
    }

    /// Write the job (fsynced: [`crate::util::write_atomic`]).
    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        let b = serde_json::to_vec_pretty(self).map_err(std::io::Error::other)?;
        crate::util::write_atomic(path, &b, 0o644)
    }

    /// Running or paused: the job still owns the profile.
    pub fn active(&self) -> bool {
        matches!(self.state, State::Running | State::Paused)
    }

    fn core(&self, id: u32) -> Option<&CoreJob> {
        self.cores.iter().find(|c| c.core == id)
    }

    fn core_mut(&mut self, id: u32) -> Option<&mut CoreJob> {
        self.cores.iter_mut().find(|c| c.core == id)
    }

    /// The step to run next, when the job runs and none is under way:
    /// the first core still searching or confirming, else the final run.
    pub fn next_step(&self, now: f64) -> Option<Step> {
        if self.state != State::Running || self.current.is_some() {
            return None;
        }
        let o = &self.options;
        for c in &self.cores {
            match c.state {
                CoreState::Search { offset } => {
                    return Some(Step { phase: Phase::Search, core: Some(c.core), offset: Some(offset), seconds: o.seconds, started: now });
                }
                CoreState::Confirm { offset } => {
                    return Some(Step { phase: Phase::Confirm, core: Some(c.core), offset: Some(offset), seconds: o.confirm_seconds, started: now });
                }
                CoreState::Failed => return None,
                CoreState::Done { .. } => {}
            }
        }
        Some(Step { phase: Phase::Final, core: None, offset: None, seconds: o.final_seconds, started: now })
    }

    /// `step` is under way (save the job right after, before applying).
    pub fn begin(&mut self, step: Step) {
        self.message = match (step.phase, step.core, step.offset) {
            (Phase::Final, ..) => "All cores together at the candidate offsets".into(),
            (Phase::Confirm, Some(c), Some(o)) => format!("Confirming core {c} at {}", fmt_co(o)),
            (_, Some(c), Some(o)) => format!("Core {c} at {}", fmt_co(o)),
            _ => String::new(),
        };
        self.current = Some(step);
    }

    /// Every physical core's offset: the job's cores at their settled
    /// values, the others at their base ones.
    pub fn values(&self) -> BTreeMap<u32, i32> {
        let mut v = self.base_values.clone();
        for c in &self.cores {
            v.insert(c.core, c.settled());
        }
        v
    }

    /// The settings for `step` (None: the safe values between steps): the
    /// base tune with a per-core Curve Optimizer value for every core.
    pub fn tune_for(&self, step: Option<&Step>) -> Tune {
        let mut v = self.values();
        if let Some(Step { core: Some(c), offset: Some(o), .. }) = step {
            v.insert(*c, *o);
        }
        let mut t = self.base.clone();
        t.smu.co_all = None;
        t.smu.co_cores = v;
        t
    }

    /// The result once done: every physical core's offset.
    pub fn result(&self) -> Option<BTreeMap<u32, i32>> {
        (self.state == State::Done).then(|| self.values())
    }

    /// The verdict of the step under way. Ignored when there is none (a
    /// stopped or paused job hearing from its last tester).
    pub fn record(&mut self, v: &Verdict, now: f64) {
        let Some(step) = self.current.take() else { return };
        self.loaded += v.seconds.max(0.0);
        let (step_size, floor, margin) = (self.options.step, self.options.floor, self.options.margin);
        let trial = |offset: i32| Trial { offset, phase: step.phase, passed: v.passed, errors: v.errors, crashed: v.crashed };
        match (step.phase, step.core, step.offset) {
            (Phase::Search | Phase::Confirm, Some(core), Some(o)) => {
                let Some(c) = self.core_mut(core) else { return };
                c.trials.push(trial(o));
                if step.phase == Phase::Search {
                    c.on_search(o, v.passed, step_size, floor);
                } else {
                    c.on_confirm(o, v.passed, step_size, margin);
                    if v.passed {
                        c.peak = v.peak.clone();
                    }
                }
                if c.state == CoreState::Failed {
                    let msg = format!("Core {core} has errors even at {}: the settings under the Curve Optimizer are unstable", fmt_co(c.ceiling));
                    self.end(State::Failed, msg, now);
                } else if !v.passed {
                    self.message = format!("Core {core} failed at {}; backing off", fmt_co(o));
                }
            }
            (Phase::Final, ..) => {
                self.final_trials.push(trial(0));
                if v.passed {
                    let n = self.cores.len();
                    let back = match self.options.margin {
                        0 => "at the deepest that passed".to_string(),
                        1 => "one step back from the deepest that passed".to_string(),
                        m => format!("{m} steps back from the deepest that passed"),
                    };
                    let msg = format!("Candidate offsets for {n} core{} ({back}) passed the all-core check; per-core untested", if n == 1 { "" } else { "s" });
                    self.end(State::Done, msg, now);
                    return;
                }
                self.final_attempts += 1;
                self.final_failed(v, now);
            }
            _ => {}
        }
    }

    /// The final run failed: back off the cores it blamed (all of them
    /// when it blamed none of the job's) and run it again.
    fn final_failed(&mut self, v: &Verdict, now: f64) {
        let blamed: Vec<u32> = v.core_errors.iter().filter(|(_, e)| **e > 0).map(|(c, _)| *c).collect();
        if let Some(c) = blamed.iter().find(|c| self.core(**c).is_none()) {
            let msg = format!("The all-core check had errors on core {c}, which this run does not tune");
            self.end(State::Failed, msg, now);
            return;
        }
        let targets: Vec<u32> = if blamed.is_empty() { self.cores.iter().map(|c| c.core).collect() } else { blamed };
        let step = self.options.step;
        for id in &targets {
            let Some(c) = self.core_mut(*id) else { continue };
            let CoreState::Done { offset } = c.state else { continue };
            c.note_fail(offset);
            match c.back_off(offset, step) {
                Some(up) => c.state = CoreState::Done { offset: up },
                None => {
                    c.state = CoreState::Failed;
                    let msg = format!("The all-core check fails even with core {id} at {}", fmt_co(c.ceiling));
                    self.end(State::Failed, msg, now);
                    return;
                }
            }
        }
        if self.final_attempts >= MAX_FINAL_ATTEMPTS {
            self.end(State::Failed, format!("The all-core check failed {} times; giving up", self.final_attempts), now);
            return;
        }
        let who = targets.iter().map(|c| c.to_string()).collect::<Vec<_>>().join(", ");
        self.message = format!("The all-core check failed; backed off core{} {who}", if targets.len() == 1 { "" } else { "s" });
    }

    fn end(&mut self, state: State, message: String, now: f64) {
        self.state = state;
        self.message = message;
        self.current = None;
        self.finished = Some(now);
        self.restore = true;
    }

    /// The step under way ended without a verdict (a heat trip, a tester
    /// that could not run, a clean daemon stop): not counted, the job
    /// waits for the user. `restore`: the daemon must put `from` back (not
    /// when the watchdog already switched to its fallback).
    pub fn pause(&mut self, why: &str, restore: bool) {
        if !self.active() {
            return;
        }
        self.current = None;
        self.state = State::Paused;
        self.message = why.to_string();
        self.restore |= restore;
    }

    /// The job as found on disk at daemon start. A step in progress means
    /// the machine or the daemon went down under it: that offset failed
    /// (with a crash mark) and the core backs off; the job pauses. A job
    /// that was running between steps pauses too. Returns whether a step
    /// was failed.
    pub fn recover(&mut self, now: f64) -> bool {
        // A restore the last daemon still owed is off: after a crash it
        // would put an overclock back by itself, and what runs now is the
        // crash guard's and boot apply's choice.
        self.restore = false;
        if self.state != State::Running {
            return false;
        }
        match self.current.clone() {
            Some(step) => {
                self.record(&Verdict { passed: false, errors: 0, crashed: true, ..Default::default() }, now);
                let at = match (step.core, step.offset) {
                    (Some(c), Some(o)) => format!("core {c} ran at {}", fmt_co(o)),
                    _ => "all cores ran together".into(),
                };
                if self.state == State::Running {
                    self.state = State::Paused;
                    self.message = format!("Cut off while {at} (a crash, reboot or daemon restart). Marked as failed and backed off; resume to go on.");
                } else {
                    self.message = format!("Cut off while {at} (a crash, reboot or daemon restart). {}", self.message);
                }
                // The crash guard started the daemon at stock: it stays
                // there, nothing is put back by itself.
                self.restore = false;
                true
            }
            None => {
                self.state = State::Paused;
                self.message = "omarchy-ocd restarted during the run; resume to go on.".into();
                false
            }
        }
    }

    pub fn resume(&mut self) -> Result<(), String> {
        match self.state {
            State::Paused => {
                self.state = State::Running;
                self.message = String::new();
                Ok(())
            }
            State::Running => Err("the optimizer is already running".into()),
            _ => Err("nothing to resume".into()),
        }
    }

    /// A paused job owes nothing more: `from` is back already, or the
    /// watchdog's profile is on, or one picked since.
    pub fn stop(&mut self, now: f64) -> Result<(), String> {
        if !self.active() {
            return Err("the optimizer is not running".into());
        }
        let restore = self.restore || self.state == State::Running;
        self.end(State::Stopped, "Stopped".into(), now);
        self.restore = restore;
        Ok(())
    }

    /// Seconds the rest of the job takes at most (every core searched to
    /// the floor), less what the step under way has done.
    pub fn eta(&self, now: f64) -> f64 {
        if !self.active() {
            return 0.0;
        }
        let o = &self.options;
        let mut s: u64 = self.cores.iter().map(|c| c.remaining(o)).sum();
        if !self.cores.iter().any(|c| c.state == CoreState::Failed) {
            s += (o.final_seconds + STEP_OVERHEAD) as u64;
        }
        let done = self.current.as_ref().map_or(0.0, |st| (now - st.started).clamp(0.0, st.seconds as f64));
        (s as f64 - done).max(0.0)
    }

    /// How long a fresh job with `options` on `base` takes at most.
    pub fn estimate(options: &Options, base: &Tune, all: &[u32]) -> Option<f64> {
        Job::new(options.clone(), "", base, all, 0.0).ok().map(|j| j.eta(0.0))
    }

    /// The job for the status JSON.
    pub fn json(&self, now: f64) -> Value {
        let current = self.current.as_ref().map(|s| {
            json!({"phase": s.phase, "core": s.core, "offset": s.offset, "seconds": s.seconds, "started": s.started,
                   "elapsed": (now - s.started).max(0.0).round()})
        });
        let cores: Vec<Value> = self
            .cores
            .iter()
            .map(|c| {
                let testing = self.current.as_ref().is_some_and(|s| s.core == Some(c.core));
                let (state, offset) = match c.state {
                    _ if testing => ("testing", self.current.as_ref().and_then(|s| s.offset).unwrap_or(c.settled())),
                    CoreState::Done { offset } => ("done", offset),
                    CoreState::Failed => ("failed", c.ceiling),
                    _ if c.trials.is_empty() => ("waiting", c.settled()),
                    CoreState::Confirm { offset } => ("confirm", offset),
                    CoreState::Search { .. } => ("search", c.settled()),
                };
                json!({"core": c.core, "start": c.start, "state": state, "offset": offset, "best": c.best, "deepest": c.deepest, "trials": c.trials})
            })
            .collect();
        json!({
            "state": self.state,
            "profile": self.profile,
            "from": self.from,
            "options": self.options,
            "current": current,
            "cores": cores,
            "final": {"attempts": self.final_attempts, "trials": self.final_trials},
            "result": self.result(),
            "eta": self.eta(now).round(),
            "message": self.message,
            "started": self.started,
            "finished": self.finished,
            "loaded": self.loaded.round(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ALL: [u32; 3] = [0, 1, 2];

    /// No safety margin: the search's own steps (the margin has its own
    /// tests below).
    fn opts() -> Options {
        Options { floor: -15, step: 5, seconds: 60, confirm_seconds: 120, final_seconds: 300, cores: vec![], margin: 0 }
    }

    fn job() -> Job {
        Job::new(opts(), "balanced", &Tune::default(), &ALL, 1000.0).unwrap()
    }

    fn pass() -> Verdict {
        Verdict { passed: true, seconds: 60.0, ..Default::default() }
    }

    fn fail(errors: u64) -> Verdict {
        Verdict { passed: false, errors, seconds: 10.0, ..Default::default() }
    }

    /// Run the next step with `v`; returns the step it ran.
    fn run(j: &mut Job, v: Verdict) -> Step {
        let s = j.next_step(2000.0).expect("a next step");
        j.begin(s.clone());
        j.record(&v, 2060.0);
        s
    }

    fn at(s: &Step) -> (Phase, Option<u32>, Option<i32>) {
        (s.phase, s.core, s.offset)
    }

    #[test]
    fn options_are_refused_out_of_range() {
        assert!(Options::default().validate(&ALL).is_ok());
        assert!(Options { floor: -51, ..opts() }.validate(&ALL).is_err(), "past Bounds::CO");
        assert!(Options { floor: 5, ..opts() }.validate(&ALL).is_err());
        assert!(Options { step: 0, ..opts() }.validate(&ALL).is_err());
        assert!(Options { seconds: 5, ..opts() }.validate(&ALL).is_err());
        assert!(Options { cores: vec![7], ..opts() }.validate(&ALL).is_err());
        assert!(Options { margin: MAX_MARGIN, ..opts() }.validate(&ALL).is_ok());
        assert!(Options { margin: MAX_MARGIN + 1, ..opts() }.validate(&ALL).is_err());
        assert_eq!(Options::default().margin, 1, "one step back by default");
        assert!(Job::new(Options { step: 0, ..opts() }, "x", &Tune::default(), &ALL, 0.0).is_err());
    }

    #[test]
    fn steps_down_to_the_floor_then_confirms_and_runs_the_final() {
        let mut j = Job::new(Options { cores: vec![1], ..opts() }, "balanced", &Tune::default(), &ALL, 0.0).unwrap();
        let mut seen = Vec::new();
        while j.state == State::Running {
            seen.push(at(&run(&mut j, pass())));
        }
        use Phase::*;
        assert_eq!(
            seen,
            [(Search, Some(1), Some(0)), (Search, Some(1), Some(-5)), (Search, Some(1), Some(-10)), (Search, Some(1), Some(-15)),
             (Confirm, Some(1), Some(-15)), (Final, None, None)]
        );
        assert_eq!(j.state, State::Done);
        assert!(j.restore, "the daemon puts the pre-job profile back");
        let r = j.result().unwrap();
        assert_eq!(r, BTreeMap::from([(0, 0), (1, -15), (2, 0)]), "untuned cores keep their base value");
        assert_eq!(j.next_step(0.0), None);
    }

    #[test]
    fn error_backs_off_to_the_last_pass_and_confirms_it() {
        let mut j = job();
        run(&mut j, pass()); // core 0 at 0
        run(&mut j, pass()); // -5
        let s = run(&mut j, fail(3)); // -10 fails
        assert_eq!(at(&s), (Phase::Search, Some(0), Some(-10)));
        assert_eq!(j.cores[0].failed_at, Some(-10));
        assert_eq!(j.state, State::Running);
        let s = j.next_step(0.0).unwrap();
        assert_eq!(at(&s), (Phase::Confirm, Some(0), Some(-5)), "the last passing value, confirmed");
        assert_eq!(s.seconds, 120, "for the longer confirm length");
        run(&mut j, pass());
        assert_eq!(j.cores[0].state, CoreState::Done { offset: -5 });
        // On to core 1 at its start.
        assert_eq!(at(&j.next_step(0.0).unwrap()), (Phase::Search, Some(1), Some(0)));
        let trials: Vec<(i32, bool)> = j.cores[0].trials.iter().map(|t| (t.offset, t.passed)).collect();
        assert_eq!(trials, [(0, true), (-5, true), (-10, false), (-5, true)]);
    }

    #[test]
    fn failing_confirm_backs_off_again() {
        let mut j = job();
        run(&mut j, pass()); // 0
        run(&mut j, pass()); // -5
        run(&mut j, fail(1)); // -10
        run(&mut j, fail(1)); // confirm -5 fails
        assert_eq!(j.cores[0].state, CoreState::Confirm { offset: 0 });
        run(&mut j, pass());
        assert_eq!(j.cores[0].state, CoreState::Done { offset: 0 });
    }

    #[test]
    fn fail_at_the_start_backs_off_upwards_without_retrying_the_failure() {
        let base = Tune { smu: crate::tune::SmuTune { co_all: Some(-10), ..Default::default() }, ..Default::default() };
        let mut j = Job::new(Options { cores: vec![2], ..opts() }, "mine", &base, &ALL, 0.0).unwrap();
        assert_eq!(j.cores[0].start, -10, "starts from the profile's value");
        assert_eq!(j.cores[0].ceiling, 0);
        let s = run(&mut j, fail(2));
        assert_eq!(s.offset, Some(-10));
        // No pass yet: back off and search again from there.
        let s = run(&mut j, pass());
        assert_eq!(at(&s), (Phase::Search, Some(2), Some(-5)));
        // -10 failed, so the descent stops at -5: confirm it.
        assert_eq!(at(&j.next_step(0.0).unwrap()), (Phase::Confirm, Some(2), Some(-5)));
        // The other cores keep their base value (-10 from co_all) in every step.
        let t = j.tune_for(j.next_step(0.0).as_ref());
        assert_eq!(t.smu.co_all, None);
        assert_eq!(t.smu.co_cores, BTreeMap::from([(0, -10), (1, -10), (2, -5)]));
    }

    #[test]
    fn error_at_the_ceiling_fails_the_job() {
        let mut j = job();
        run(&mut j, fail(5)); // core 0 at 0 = its ceiling
        assert_eq!(j.cores[0].state, CoreState::Failed);
        assert_eq!(j.state, State::Failed);
        assert!(j.message.contains("even at 0"), "{}", j.message);
        assert!(j.restore);
        assert_eq!(j.next_step(0.0), None, "never goes on to another core");
    }

    #[test]
    fn start_below_the_floor_is_clamped() {
        let base = Tune { smu: crate::tune::SmuTune { co_cores: BTreeMap::from([(0, -40)]), ..Default::default() }, ..Default::default() };
        let j = Job::new(opts(), "x", &base, &ALL, 0.0).unwrap();
        assert_eq!(j.cores[0].start, -15);
        assert_eq!(j.tune_for(None).smu.co_cores[&0], -15);
    }

    #[test]
    fn step_tune_puts_the_offset_on_its_core_only() {
        let mut j = job();
        run(&mut j, pass()); // core 0 at 0 passes → next -5
        let s = j.next_step(0.0).unwrap();
        assert_eq!(j.tune_for(Some(&s)).smu.co_cores, BTreeMap::from([(0, -5), (1, 0), (2, 0)]));
        // Between steps: the last pass, not the untested next value.
        assert_eq!(j.tune_for(None).smu.co_cores[&0], 0);
    }

    #[test]
    fn final_failure_backs_off_the_blamed_cores_and_retries() {
        let mut j = Job::new(Options { floor: -5, ..opts() }, "x", &Tune::default(), &ALL, 0.0).unwrap();
        while j.next_step(0.0).is_some_and(|s| s.phase != Phase::Final) {
            run(&mut j, pass());
        }
        assert_eq!(j.values(), BTreeMap::from([(0, -5), (1, -5), (2, -5)]));
        let v = Verdict { passed: false, errors: 4, core_errors: BTreeMap::from([(0, 0), (1, 4), (2, 0)]), ..Default::default() };
        let s = run(&mut j, v);
        assert_eq!(s.phase, Phase::Final);
        assert_eq!(j.state, State::Running);
        assert_eq!(j.values(), BTreeMap::from([(0, -5), (1, 0), (2, -5)]), "only core 1 backs off");
        assert_eq!(j.final_attempts, 1);
        // Unattributed (a machine check): everyone backs off.
        run(&mut j, fail(1));
        assert_eq!(j.state, State::Failed, "core 1 was already at its ceiling");
    }

    #[test]
    fn final_gives_up_after_max_attempts() {
        let mut j = Job::new(Options { floor: -15, step: 5, ..opts() }, "x", &Tune::default(), &ALL, 0.0).unwrap();
        while j.next_step(0.0).is_some_and(|s| s.phase != Phase::Final) {
            run(&mut j, pass());
        }
        for _ in 0..MAX_FINAL_ATTEMPTS {
            assert_eq!(j.state, State::Running);
            run(&mut j, fail(1));
        }
        assert_eq!(j.state, State::Failed);
        assert_eq!(j.values(), BTreeMap::from([(0, 0), (1, 0), (2, 0)]));
    }

    #[test]
    fn final_blaming_an_untuned_core_fails() {
        let mut j = Job::new(Options { floor: -5, cores: vec![0], ..opts() }, "x", &Tune::default(), &ALL, 0.0).unwrap();
        while j.next_step(0.0).is_some_and(|s| s.phase != Phase::Final) {
            run(&mut j, pass());
        }
        run(&mut j, Verdict { passed: false, errors: 1, core_errors: BTreeMap::from([(2, 1)]), ..Default::default() });
        assert_eq!(j.state, State::Failed);
        assert!(j.message.contains("core 2"), "{}", j.message);
    }

    #[test]
    fn crash_mid_step_fails_that_offset_backs_off_and_pauses() {
        let path = std::env::temp_dir().join(format!("oc-optimize-crash-{}.json", std::process::id()));
        let mut j = job();
        run(&mut j, pass()); // core 0 at 0
        run(&mut j, pass()); // -5
        let s = j.next_step(3000.0).unwrap();
        assert_eq!(s.offset, Some(-10));
        j.begin(s);
        // Saved before the offset goes on; then the machine dies.
        j.save(&path).unwrap();
        let mut back = Job::load(&path).unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(back, j, "the file round-trips");
        assert!(back.recover(4000.0));
        assert_eq!(back.state, State::Paused);
        assert_eq!(back.current, None);
        let c = &back.cores[0];
        let last = c.trials.last().unwrap();
        assert_eq!((last.offset, last.passed, last.crashed), (-10, false, true));
        assert_eq!(c.state, CoreState::Confirm { offset: -5 }, "backed off to the last pass");
        assert!(back.message.contains("core 0 ran at −10"), "{}", back.message);
        // Paused: nothing runs, and −10 is never offered again.
        assert_eq!(back.next_step(0.0), None);
        back.resume().unwrap();
        let s = back.next_step(0.0).unwrap();
        assert_eq!(at(&s), (Phase::Confirm, Some(0), Some(-5)));
        assert!(back.tune_for(Some(&s)).smu.co_cores.values().all(|v| *v > -10));
        // A second resume is refused.
        assert!(back.resume().is_err());
    }

    #[test]
    fn crash_between_steps_only_pauses() {
        let mut j = job();
        run(&mut j, pass());
        assert!(!j.recover(0.0));
        assert_eq!(j.state, State::Paused);
        assert_eq!(j.cores[0].trials.len(), 1);
        assert!(j.cores[0].trials.iter().all(|t| !t.crashed));
        // A paused job found on disk stays as it was.
        let before = j.clone();
        assert!(!j.recover(0.0));
        assert_eq!(j, before);
    }

    #[test]
    fn crash_in_the_final_run_backs_off_every_core() {
        let mut j = Job::new(Options { floor: -5, ..opts() }, "x", &Tune::default(), &ALL, 0.0).unwrap();
        while j.next_step(0.0).is_some_and(|s| s.phase != Phase::Final) {
            run(&mut j, pass());
        }
        let s = j.next_step(0.0).unwrap();
        j.begin(s);
        assert!(j.recover(0.0));
        assert_eq!(j.state, State::Paused);
        assert_eq!(j.values(), BTreeMap::from([(0, 0), (1, 0), (2, 0)]));
        assert!(j.final_trials[0].crashed);
    }

    #[test]
    fn crash_at_the_ceiling_ends_failed_not_paused() {
        let mut j = job();
        let s = j.next_step(0.0).unwrap();
        j.begin(s);
        assert!(j.recover(0.0));
        assert_eq!(j.state, State::Failed);
        assert!(j.message.starts_with("Cut off while core 0 ran at 0 ("), "{}", j.message);
        assert!(!j.restore, "after a crash the daemon stays at stock");
    }

    #[test]
    fn pause_drops_the_step_without_a_verdict() {
        let mut j = job();
        let s = j.next_step(0.0).unwrap();
        j.begin(s);
        j.pause("Watchdog: CPU at 99 °C for 5 s", false);
        assert_eq!(j.state, State::Paused);
        assert!(j.cores[0].trials.is_empty(), "a heat trip says nothing about the offset");
        assert!(!j.restore, "the watchdog already switched profiles");
        // A late verdict from the stopped tester is ignored.
        j.record(&fail(9), 0.0);
        assert!(j.cores[0].trials.is_empty());
        j.resume().unwrap();
        assert_eq!(at(&j.next_step(0.0).unwrap()), (Phase::Search, Some(0), Some(0)), "the same step again");
    }

    #[test]
    fn stop_ends_the_job_and_asks_for_the_restore() {
        let mut j = job();
        let s = j.next_step(0.0).unwrap();
        j.begin(s);
        j.stop(50.0).unwrap();
        assert_eq!(j.state, State::Stopped);
        assert_eq!(j.current, None);
        assert!(j.restore);
        assert_eq!(j.finished, Some(50.0));
        assert!(j.stop(60.0).is_err());
        assert!(j.resume().is_err());
        assert_eq!(j.next_step(0.0), None);
    }

    #[test]
    fn eta_counts_down_and_estimate_matches_a_fresh_job() {
        let o = opts();
        let per = |s: u32| (s + STEP_OVERHEAD) as f64;
        // 3 cores × (0, −5, −10, −15 + confirm) + final.
        let full = 3.0 * (4.0 * per(o.seconds) + per(o.confirm_seconds)) + per(o.final_seconds);
        assert_eq!(Job::estimate(&o, &Tune::default(), &ALL), Some(full));
        let mut j = job();
        assert_eq!(j.eta(0.0), full);
        let s = j.next_step(100.0).unwrap();
        j.begin(s);
        assert_eq!(j.eta(130.0), full - 30.0, "less the step's elapsed time");
        assert_eq!(j.eta(1e9), full - o.seconds as f64, "never more than the step's length");
        j.record(&fail(1), 200.0); // core 0 fails at 0 → job failed
        assert_eq!(j.eta(0.0), 0.0);
        assert_eq!(Job::estimate(&Options { step: 0, ..o }, &Tune::default(), &ALL), None);
    }

    #[test]
    fn status_json_names_each_core_state() {
        let mut j = job();
        run(&mut j, pass()); // core 0 searched at 0
        let s = j.next_step(10.0).unwrap();
        j.begin(s);
        let v = j.json(40.0);
        assert_eq!(v["state"], json!("running"));
        assert_eq!(v["profile"], json!(PROFILE));
        assert_eq!(v["from"], json!("balanced"));
        assert_eq!(v["current"]["core"], json!(0));
        assert_eq!(v["current"]["offset"], json!(-5));
        assert_eq!(v["current"]["phase"], json!("search"));
        assert_eq!(v["current"]["elapsed"], json!(30.0));
        assert_eq!(v["cores"][0]["state"], json!("testing"));
        assert_eq!(v["cores"][0]["offset"], json!(-5));
        assert_eq!(v["cores"][0]["best"], json!(0));
        assert_eq!(v["cores"][0]["trials"][0], json!({"offset": 0, "phase": "search", "passed": true, "errors": 0}));
        assert_eq!(v["cores"][1]["state"], json!("waiting"));
        assert_eq!(v["result"], Value::Null);
        assert!(v["eta"].as_f64().unwrap() > 0.0);
        assert_eq!(v["options"]["floor"], json!(-15));
    }
    #[test]
    fn result_backs_off_one_step_from_the_deepest_pass_by_default() {
        let mut j = Job::new(Options { margin: 1, ..opts() }, "balanced", &Tune::default(), &ALL, 0.0).unwrap();
        // Core 0: 0 ✓ −5 ✓ −10 ✓ −15 ✓ (the floor) → confirm −15 ✓.
        for _ in 0..5 {
            run(&mut j, pass());
        }
        let c = &j.cores[0];
        assert_eq!(c.deepest, Some(-15), "the deepest confirmed value is kept");
        assert_eq!(c.state, CoreState::Done { offset: -10 }, "one step (5) back towards 0");
        // Core 1 holds core 0's candidate, not its deepest pass.
        let s = j.next_step(0.0).unwrap();
        assert_eq!(j.tune_for(Some(&s)).smu.co_cores[&0], -10);
        // The rest pass: the final run tests the candidates, and they are the result.
        while j.next_step(0.0).is_some_and(|s| s.phase != Phase::Final) {
            run(&mut j, pass());
        }
        assert_eq!(j.tune_for(j.next_step(0.0).as_ref()).smu.co_cores, BTreeMap::from([(0, -10), (1, -10), (2, -10)]));
        run(&mut j, pass());
        assert_eq!(j.state, State::Done);
        assert_eq!(j.result().unwrap(), BTreeMap::from([(0, -10), (1, -10), (2, -10)]));
        assert!(j.message.contains("Candidate offsets") && j.message.contains("one step back"), "{}", j.message);
        let v = j.json(0.0);
        assert_eq!(v["cores"][0]["deepest"], json!(-15));
        assert_eq!(v["cores"][0]["offset"], json!(-10));
        assert_eq!(v["options"]["margin"], json!(1));
    }

    #[test]
    fn margin_is_configurable_and_never_crosses_zero() {
        let c = CoreJob::new(0, 0, -30);
        assert_eq!(c.candidate(-25, 5, 0), -25, "no margin: the deepest pass");
        assert_eq!(c.candidate(-25, 5, 1), -20);
        assert_eq!(c.candidate(-25, 5, 2), -15);
        assert_eq!(c.candidate(-25, 3, 3), -16, "margin × step");
        assert_eq!(c.candidate(-5, 5, 2), 0, "never past 0");
        assert_eq!(c.candidate(-3, 5, 1), 0);
        assert_eq!(c.candidate(0, 5, 1), 0, "nothing to back off at 0");
        assert_eq!(c.candidate(-10, 5, 99), 0, "the margin is capped at MAX_MARGIN steps");
        // A positive start: the ceiling is the start; a result at or above 0 stays.
        let pos = CoreJob::new(1, 5, -30);
        assert_eq!(pos.ceiling, 5);
        assert_eq!(pos.candidate(5, 5, 1), 5);
        assert_eq!(pos.candidate(-5, 5, 1), 0);
        // Margin 2 through a whole job: −15 confirmed → −5.
        let mut j = Job::new(Options { margin: 2, cores: vec![2], ..opts() }, "x", &Tune::default(), &ALL, 0.0).unwrap();
        while j.state == State::Running {
            run(&mut j, pass());
        }
        assert_eq!(j.result().unwrap()[&2], -5);
        assert_eq!(j.cores[0].deepest, Some(-15));
        assert!(j.message.contains("2 steps back"), "{}", j.message);
    }

    #[test]
    fn a_job_saved_before_the_margin_loads_with_the_default() {
        let mut v = serde_json::to_value(job()).unwrap();
        v["options"].as_object_mut().unwrap().remove("margin");
        let back: Job = serde_json::from_value(v).unwrap();
        assert_eq!(back.options.margin, 1);
        assert_eq!(back.cores[0].deepest, None);
    }
}
