//! A stability test run as a child of the daemon: `omarchy-oc stress cpu
//! --json`, `omarchy-oc stress mem --json` or `omarchy-oc-gpustress --json`. The child's stdout is read on
//! a thread and drained by the daemon tick with [`TestRun::poll`], so the
//! test belongs to the daemon: a panel that started it may close, the
//! daemon still streams its progress and records the verdict.
//!
//! The child runs with `OMARCHY_OC_CHILD=1`, which tells `omarchy-oc stress`
//! not to report to the daemon itself (the daemon already tracks the run).

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::io::{self, BufRead, BufReader};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver, TryRecvError};
use std::time::{Duration, Instant};

/// Shortest per-core phase of a `cpu-per-core` test, seconds.
pub const MIN_CORE_SECONDS: u32 = 10;
/// Longest per-core phase a request may ask for, seconds.
pub const MAX_CORE_SECONDS: u32 = 7200;
/// The all-core phase that opens a per-core test asked for by its
/// per-core length ([`per_core_command`]): a short warm-up that catches a
/// gross fault before the long single-core phases, seconds.
pub const PER_CORE_ALL_SECONDS: u32 = 120;
/// How long after the child's exit to wait for the end of its output
/// before giving up on it (something else may hold the pipe open).
const EOF_GRACE: Duration = Duration::from_secs(2);
/// How long a tester may take to end once it was asked to. On a core past
/// its limit it can hang, and then only a kill ends it.
const STOP_GRACE: Duration = Duration::from_secs(15);
/// The single-core phases' workload in every per-core run the daemon starts
/// (`--load`, see `stress::LoadMode`): light, bursty single-thread work at
/// the top of the boost curve, where Curve Optimizer faults show on Zen 4.
/// Said explicitly although it is the tester's default.
pub const CORE_LOAD: &str = "light";

pub struct TestRun {
    /// `cpu`, `cpu-per-core`, `gpu` or `mem`, as requested.
    pub kind: String,
    child: Child,
    lines: Receiver<String>,
    /// The reader thread saw EOF: every line is in `lines`.
    eof: bool,
    /// The `done:true` line, once seen.
    done: Option<Value>,
    /// The errors its last progress line counted.
    errors: u64,
    /// When the child was first seen to have exited.
    exited: Option<Instant>,
    /// When it was asked to stop.
    stopped: Option<Instant>,
}

/// The child command for `kind`: `cores` is the number of physical cores,
/// which sets the per-core phase length of `cpu-per-core`.
pub fn command(kind: &str, seconds: u32, cores: usize, bin_dir: &Path) -> io::Result<Command> {
    let cmd = match kind {
        "cpu" | "cpu-per-core" => {
            let mut c = Command::new(bin_dir.join("omarchy-oc"));
            c.args(["stress", "cpu", "--json", "--seconds"]).arg(seconds.to_string());
            if kind == "cpu-per-core" {
                c.arg("--per-core").arg("--core-seconds").arg(core_seconds_for(seconds, cores).to_string()).args(["--load", CORE_LOAD]);
            }
            c
        }
        "mem" => {
            let mut c = Command::new(bin_dir.join("omarchy-oc"));
            c.args(["stress", "mem", "--json", "--seconds"]).arg(seconds.to_string());
            c
        }
        "gpu" => {
            let mut c = Command::new(bin_dir.join("omarchy-oc-gpustress"));
            c.args(["--json", "--seconds"]).arg(seconds.to_string());
            c
        }
        other => return Err(io::Error::new(io::ErrorKind::InvalidInput, format!("test kind must be cpu, cpu-per-core, gpu or mem, not \"{other}\""))),
    };
    Ok(child_env(cmd))
}

/// The per-core phase of a `cpu-per-core` run asked for by its whole
/// length (`seconds`, the CLI's and older panels' request): the all-core
/// phase is `seconds` and each of `cores` gets `seconds / cores`, never
/// under [`MIN_CORE_SECONDS`].
pub fn core_seconds_for(seconds: u32, cores: usize) -> u32 {
    (seconds / cores.max(1) as u32).max(MIN_CORE_SECONDS)
}

/// A `cpu-per-core` run asked for by its per-core length: the
/// [`PER_CORE_ALL_SECONDS`] all-core warm-up, then each physical core
/// alone for `core_seconds` (clamped to [`MIN_CORE_SECONDS`]..
/// [`MAX_CORE_SECONDS`]). The whole run takes `PER_CORE_ALL_SECONDS +
/// cores × core_seconds`.
pub fn per_core_command(core_seconds: u32, bin_dir: &Path) -> Command {
    let mut c = Command::new(bin_dir.join("omarchy-oc"));
    c.args(["stress", "cpu", "--json", "--seconds"])
        .arg(PER_CORE_ALL_SECONDS.to_string())
        .args(["--per-core", "--core-seconds"])
        .arg(core_seconds.clamp(MIN_CORE_SECONDS, MAX_CORE_SECONDS).to_string())
        .args(["--load", CORE_LOAD]);
    child_env(c)
}

fn child_env(mut cmd: Command) -> Command {
    cmd.env("OMARCHY_OC_CHILD", "1").stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::inherit());
    cmd
}

/// The auto-optimizer's per-core step (`optimize`): physical core `core`
/// loaded alone (its first thread) for `seconds`, no all-core phase.
pub fn core_command(core: u32, seconds: u32, bin_dir: &Path) -> Command {
    let mut c = Command::new(bin_dir.join("omarchy-oc"));
    c.args(["stress", "cpu", "--json", "--seconds", "0", "--per-core", "--core-seconds"])
        .arg(seconds.max(MIN_CORE_SECONDS).to_string())
        .arg("--cores")
        .arg(core.to_string())
        .args(["--load", CORE_LOAD]);
    child_env(c)
}

impl TestRun {
    /// Spawn the tester for `kind` from `bin_dir`.
    pub fn start(kind: &str, seconds: u32, cores: usize, bin_dir: &Path) -> io::Result<TestRun> {
        TestRun::spawn(kind, command(kind, seconds, cores, bin_dir)?)
    }

    /// Spawn `cmd` (from [`command`] or [`core_command`]) as a run of `kind`.
    pub fn spawn(kind: &str, mut cmd: Command) -> io::Result<TestRun> {
        let mut child = cmd.spawn()?;
        let out = child.stdout.take().ok_or_else(|| io::Error::other("no stdout pipe"))?;
        let (tx, lines) = mpsc::channel();
        std::thread::spawn(move || {
            for l in BufReader::new(out).lines().map_while(Result::ok) {
                if tx.send(l).is_err() {
                    break;
                }
            }
        });
        Ok(TestRun { kind: kind.to_string(), child, lines, eof: false, done: None, errors: 0, exited: None, stopped: None })
    }

    /// Every progress line received since the last call, each tagged with
    /// `kind`. The `done:true` line is kept back for [`TestRun::finished`].
    /// Never blocks.
    pub fn poll(&mut self) -> Vec<Value> {
        let mut out = Vec::new();
        loop {
            match self.lines.try_recv() {
                Ok(l) => {
                    let Ok(mut v) = serde_json::from_str::<Value>(&l) else { continue };
                    if !v.is_object() {
                        continue;
                    }
                    v["kind"] = json!(self.kind);
                    if v["done"] == json!(true) {
                        self.done = Some(v);
                    } else {
                        self.errors = v["errors"].as_u64().unwrap_or(self.errors);
                        out.push(v);
                    }
                }
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => {
                    self.eof = true;
                    break;
                }
            }
        }
        out
    }

    /// Ask the tester to stop (SIGINT): it finishes the block in hand and
    /// prints its done line. [`TestRun::finished`] kills one that does not.
    pub fn stop(&mut self) {
        self.stopped.get_or_insert_with(Instant::now);
        unsafe { libc::kill(self.child.id() as libc::pid_t, libc::SIGINT) };
    }

    /// True once [`TestRun::stop`] was called.
    pub fn stopped(&self) -> bool {
        self.stopped.is_some()
    }

    /// Once the child has exited and its output is fully read: the final
    /// `done:true` line with `"exit"` added (the exit code, or 128 + signal).
    /// A child that exits without a done line yields a failed verdict with
    /// the errors it had counted and the message `tester exited with code N`;
    /// one that was killed (SIGKILL only comes from outside, as from the
    /// kernel when memory runs out) was cut short like one that was stopped.
    pub fn finished(&mut self) -> Option<Value> {
        let Some(status) = self.child.try_wait().ok().flatten() else {
            if self.stopped.is_some_and(|at| at.elapsed() > STOP_GRACE) {
                let _ = self.child.kill();
            }
            return None;
        };
        let exited = *self.exited.get_or_insert_with(Instant::now);
        if !self.eof && exited.elapsed() < EOF_GRACE {
            return None; // the last lines may still be on their way
        }
        let code = status.code().unwrap_or_else(|| {
            use std::os::unix::process::ExitStatusExt;
            128 + status.signal().unwrap_or(0)
        });
        let killed = code == 128 + libc::SIGKILL;
        let mut v = self.done.take().unwrap_or_else(|| {
            json!({
                "kind": self.kind, "done": true, "passed": false, "errors": self.errors, "interrupted": self.stopped() || killed,
                "message": if killed && !self.stopped() { "the tester was killed (out of memory?)".into() } else { format!("tester exited with code {code}") },
            })
        });
        v["exit"] = json!(code);
        Some(v)
    }
}

/// When a test actually loaded the machine, read from its progress lines.
/// The CPU tester first runs a light-load reference phase and a per-core
/// run then loads one core at a time; the GPU tester sets up before its
/// clock starts. Figures taken from the whole run would mix idle samples
/// in. Sent by the CLI in `stress-end` as `load`; kept by the daemon for
/// its own runs.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct LoadWindow {
    /// Unix time the load began: the first loaded phase.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<f64>,
    /// Unix time it ended (from the done line), when known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub until: Option<f64>,
    /// The per-core phases of a per-core run, in order.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub cores: Vec<CorePhase>,
    /// When the last loaded progress line was read.
    #[serde(skip)]
    pub last_seen: Option<f64>,
}

/// One `core N` phase: that core's first thread ran alone.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct CorePhase {
    pub core: u32,
    /// The logical CPU that ran the load (the core's first thread).
    #[serde(default)]
    pub cpu: Option<u32>,
    pub from: f64,
    #[serde(default)]
    pub until: Option<f64>,
}

impl LoadWindow {
    /// One progress line `ev` of a tester (its JSON object) read at unix
    /// time `seen`. The CPU tester stamps each phase (`phase_started`); the
    /// GPU tester's `t` counts from the start of the load, so the load began
    /// at `seen - t` or a little before. Without either, `seen` itself: late,
    /// never early, so no idle sample gets in.
    pub fn note(&mut self, ev: &Value, seen: f64) {
        let started = ev["phase_started"].as_f64();
        if ev["done"] == json!(true) {
            // The CPU tester stamps the end of the load; otherwise the last
            // progress line was printed less than a tick before it was read.
            if let Some(from) = self.from {
                self.until = started.or(self.last_seen.map(|s| s - 1.0)).map(|u| u.max(from));
            }
            if let Some(c) = self.cores.last_mut().filter(|c| c.until.is_none()) {
                c.until = self.until;
            }
            return;
        }
        let phase = ev["phase"].as_str().unwrap_or("");
        if phase == "reference" {
            return;
        }
        let gpu_start = || if ev["kind"] == json!("gpu") { ev["t"].as_f64().map(|t| seen - t.max(0.0)) } else { None };
        let start = started.or_else(gpu_start).unwrap_or(seen);
        self.last_seen = Some(seen);
        self.from = Some(self.from.map_or(start, |f| f.min(start)));
        let Some(core) = phase.strip_prefix("core ").and_then(|n| n.trim().parse::<u32>().ok()) else { return };
        if self.cores.last().is_some_and(|c| c.core == core && c.until.is_none()) {
            return;
        }
        if let Some(prev) = self.cores.last_mut().filter(|c| c.until.is_none()) {
            prev.until = Some(start);
        }
        let cpu = ev["cores"]
            .as_array()
            .and_then(|a| a.iter().find(|c| c["core"].as_u64() == Some(core as u64)))
            .and_then(|c| c["cpus"][0].as_u64())
            .map(|c| c as u32);
        self.cores.push(CorePhase { core, cpu, from: start, until: None });
    }
}

impl Drop for TestRun {
    /// The daemon is going away (or dropped the run): stop the tester rather
    /// than leave it loading the machine with nobody to record the result.
    fn drop(&mut self) {
        if !self.stopped() && matches!(self.child.try_wait(), Ok(None)) {
            self.stop();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn argv(c: &Command) -> Vec<String> {
        std::iter::once(c.get_program().to_string_lossy().into_owned())
            .chain(c.get_args().map(|a| a.to_string_lossy().into_owned()))
            .collect()
    }

    #[test]
    fn child_commands() {
        let bin = Path::new("/opt/bin");
        assert_eq!(argv(&command("cpu", 120, 8, bin).unwrap()), ["/opt/bin/omarchy-oc", "stress", "cpu", "--json", "--seconds", "120"]);
        assert_eq!(
            argv(&command("cpu-per-core", 240, 8, bin).unwrap()),
            ["/opt/bin/omarchy-oc", "stress", "cpu", "--json", "--seconds", "240", "--per-core", "--core-seconds", "30", "--load", "light"]
        );
        // Never under MIN_CORE_SECONDS per core.
        assert_eq!(argv(&command("cpu-per-core", 30, 8, bin).unwrap())[8], "10");
        assert_eq!(argv(&command("gpu", 60, 8, bin).unwrap()), ["/opt/bin/omarchy-oc-gpustress", "--json", "--seconds", "60"]);
        assert_eq!(argv(&command("mem", 600, 8, bin).unwrap()), ["/opt/bin/omarchy-oc", "stress", "mem", "--json", "--seconds", "600"]);
        assert!(command("disk", 60, 8, bin).is_err());
        let c = command("cpu", 1, 1, bin).unwrap();
        assert!(c.get_envs().any(|(k, v)| k == "OMARCHY_OC_CHILD" && v.is_some_and(|v| v == "1")));
        // The optimizer's step: one core, no all-core phase.
        let c = core_command(3, 120, bin);
        assert_eq!(argv(&c), ["/opt/bin/omarchy-oc", "stress", "cpu", "--json", "--seconds", "0", "--per-core", "--core-seconds", "120", "--cores", "3", "--load", "light"]);
        assert!(c.get_envs().any(|(k, v)| k == "OMARCHY_OC_CHILD" && v.is_some_and(|v| v == "1")));
        assert_eq!(argv(&core_command(0, 1, bin))[8], "10");
        // A per-core run asked for by its per-core length: the short
        // all-core warm-up, then each core alone for that long.
        let c = per_core_command(600, bin);
        assert_eq!(argv(&c), ["/opt/bin/omarchy-oc", "stress", "cpu", "--json", "--seconds", "120", "--per-core", "--core-seconds", "600", "--load", "light"]);
        assert!(c.get_envs().any(|(k, v)| k == "OMARCHY_OC_CHILD" && v.is_some_and(|v| v == "1")));
        assert_eq!(argv(&per_core_command(1, bin))[8], "10", "never under MIN_CORE_SECONDS");
        assert_eq!(argv(&per_core_command(99_999, bin))[8], "7200");
        assert_eq!(core_seconds_for(240, 8), 30);
        assert_eq!(core_seconds_for(30, 8), 10);
        assert_eq!(core_seconds_for(60, 0), 60);
    }

    // A core past its limit can hang the tester, and a stopped search then
    // kept its offset on: nothing else is applied while a test runs.
    #[test]
    fn a_tester_that_hangs_is_killed_after_a_stop() {
        let mut c = Command::new("sh");
        c.args(["-c", "trap '' INT; echo '{}'; exec sleep 20"]).stdout(Stdio::piped());
        let mut t = TestRun::spawn("cpu", c).unwrap();
        while t.poll().is_empty() {
            std::thread::sleep(Duration::from_millis(20));
        }
        t.stop();
        std::thread::sleep(Duration::from_millis(100));
        assert_eq!(t.finished(), None, "it has some time to end by itself");
        t.stopped = t.stopped.and_then(|at| at.checked_sub(STOP_GRACE));
        let end = (0..100).find_map(|_| t.finished().or_else(|| { std::thread::sleep(Duration::from_millis(50)); None })).unwrap();
        assert_eq!((&end["exit"], &end["interrupted"], &end["errors"]), (&json!(128 + libc::SIGKILL), &json!(true), &json!(0)));
    }

    // Its load would go on with nobody to record the result.
    #[test]
    fn a_dropped_run_stops_its_tester() {
        let mut c = Command::new("sleep");
        c.arg("20").stdout(Stdio::piped());
        let t = TestRun::spawn("cpu", c).unwrap();
        let cmdline = format!("/proc/{}/cmdline", t.child.id());
        let soon = |runs: bool| (0..100).any(|_| {
            std::thread::sleep(Duration::from_millis(20));
            std::fs::read(&cmdline).is_ok_and(|c| !c.is_empty()) == runs
        });
        assert!(soon(true));
        drop(t);
        assert!(soon(false));
    }

    #[test]
    fn load_window_skips_reference_and_splits_cores() {
        let line = |phase: &str, started: f64| {
            json!({"phase": phase, "phase_started": started, "t": 0.0,
                   "cores": [{"core": 0, "cpus": [0, 8]}, {"core": 1, "cpus": [1, 9]}]})
        };
        let mut w = LoadWindow::default();
        w.note(&json!({"phase": "reference", "phase_started": 100.0, "t": 0.0}), 100.1);
        assert_eq!(w.from, None, "the reference phase is not load");
        w.note(&line("all cores", 101.5), 102.6);
        w.note(&line("all cores", 101.5), 103.6);
        w.note(&line("core 0", 111.5), 112.6);
        w.note(&line("core 0", 111.5), 113.6);
        w.note(&line("core 1", 121.5), 122.6);
        w.note(&json!({"phase": "done", "done": true, "phase_started": 131.5}), 132.0);
        assert_eq!(w.from, Some(101.5));
        assert_eq!(w.until, Some(131.5));
        assert_eq!(
            w.cores,
            vec![
                CorePhase { core: 0, cpu: Some(0), from: 111.5, until: Some(121.5) },
                CorePhase { core: 1, cpu: Some(1), from: 121.5, until: Some(131.5) },
            ]
        );
        // It travels in stress-end as `load`.
        let v = serde_json::to_value(&w).unwrap();
        assert_eq!(v["from"], json!(101.5));
        assert!(v.get("last_seen").is_none());
        assert_eq!(serde_json::from_value::<LoadWindow>(v).unwrap(), LoadWindow { last_seen: None, ..w });
    }

    #[test]
    fn load_window_gpu_and_unstamped() {
        // The GPU clock starts with the load: from = seen - t (the earliest).
        let mut g = LoadWindow::default();
        g.note(&json!({"kind": "gpu", "phase": "compute", "t": 1.0}), 50.8);
        g.note(&json!({"kind": "gpu", "phase": "vram", "t": 2.0}), 51.5);
        g.note(&json!({"kind": "gpu", "done": true, "t": 2.4}), 52.0);
        assert_eq!(g.from, Some(49.5));
        // No end stamp: a tick before the last progress line was read.
        assert_eq!(g.until, Some(50.5));
        assert!(g.cores.is_empty());
        // An unstamped CPU line: when it was read. Killed: no end.
        let mut c = LoadWindow::default();
        c.note(&json!({"phase": "all cores", "t": 3.0}), 70.0);
        assert_eq!(c.from, Some(70.0));
        assert_eq!(c.until, None);
    }
}
