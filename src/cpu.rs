//! CPU: topology, live readings and the kernel-side tuning knobs
//! (amd-pstate mode, governor, EPP, boost, frequency limits, SMT, C-states).
//! Firmware-side limits (PPT, Curve Optimizer) live in `smu.rs`.

use crate::tune::{CpuTune, Write};
use crate::util::{Sys, read_num, read_trim};
use serde::Serialize;
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;

const CPU: &str = "/sys/devices/system/cpu";

#[derive(Clone, Debug, Serialize)]
pub struct Thread {
    pub cpu: u32,
    pub core: u32,
    /// "fast" (full Zen core) or "dense" (compact core, lower boost), from
    /// the CPPC preferred-core ranking. Everything is "fast" on a uniform CPU.
    pub tier: String,
    pub ranking: u32,
    pub online: bool,
}

#[derive(Clone, Debug, Serialize, Default)]
pub struct CpuIdent {
    pub model: String,
    pub vendor: String,
    pub family: u32,
    pub model_id: u32,
    pub stepping: u32,
    pub microcode: String,
    pub cores: u32,
    pub threads: u32,
    pub caches: Vec<String>,
    pub driver: String,
    pub flags_of_note: Vec<String>,
}

pub struct Cpu {
    pub sys: Sys,
    pub ident: CpuIdent,
    pub threads: Vec<Thread>,
    rapl_pkg: Option<PathBuf>,
    rapl_core: Option<PathBuf>,
    tctl: Option<PathBuf>,
    last_stat: BTreeMap<u32, (u64, u64)>,
    last_energy: Option<(f64, u64, u64)>,
    pub reading: CpuReading,
    /// Share of time in each idle state (C-state), refreshed every
    /// [`IDLE_EVERY`] seconds.
    pub idle: IdleResidency,
    /// The samples behind [`CpuReading::tier_mhz`].
    tier_window: TierWindow,
}

/// Seconds between two reads of the cpuidle counters.
pub const IDLE_EVERY: f64 = 5.0;

/// C-state residency from the cpuidle `time` counters (microseconds spent
/// in each state, per CPU): read-only, one file per CPU and state every
/// [`IDLE_EVERY`] seconds.
#[derive(Default)]
pub struct IdleResidency {
    /// (directory, name): ("state1", "C1"), from the first CPU.
    states: Vec<(String, String)>,
    /// The previous read: when, and each CPU's counter per state.
    last: Option<(f64, Vec<Vec<Option<u64>>>)>,
    /// Over the last window; None until two reads.
    pub share: Option<IdleShare>,
}

/// `cpu.idle` in the status.
#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct IdleShare {
    /// Seconds between the two reads.
    pub window_s: f64,
    /// In the kernel's order (shallowest first).
    pub states: Vec<IdleState>,
}

#[derive(Clone, Debug, Serialize, PartialEq)]
pub struct IdleState {
    pub name: String,
    /// Percent of the window the CPUs spent in this state, averaged over
    /// the CPUs that report it.
    pub pct: f64,
}

impl IdleResidency {
    /// True when the next read is due at `t`.
    pub fn due(&self, t: f64) -> bool {
        self.last.as_ref().is_none_or(|(t0, _)| t - t0 >= IDLE_EVERY || t < *t0)
    }

    /// Read the counters of `cpus` at `t` and, with a previous read, work
    /// out the share of each state between the two. Call when [`Self::due`].
    pub fn sample(&mut self, sys: &Sys, cpus: &[u32], t: f64) {
        if self.states.is_empty() {
            let first = cpus.first().copied().unwrap_or(0);
            self.states = sys
                .list(format!("{CPU}/cpu{first}/cpuidle"))
                .iter()
                .filter_map(|p| Some((p.file_name()?.to_string_lossy().to_string(), read_trim(&p.join("name"))?)))
                .filter(|(d, _)| d.starts_with("state"))
                .collect();
            if self.states.is_empty() {
                return;
            }
        }
        let cur: Vec<Vec<Option<u64>>> = cpus
            .iter()
            .map(|c| self.states.iter().map(|(d, _)| sys.read_u64(format!("{CPU}/cpu{c}/cpuidle/{d}/time"))).collect())
            .collect();
        if let Some((t0, prev)) = &self.last
            && t > *t0
            && prev.len() == cur.len()
        {
            let dt_us = (t - t0) * 1e6;
            let states = self
                .states
                .iter()
                .enumerate()
                .filter_map(|(i, (_, name))| {
                    let deltas: Vec<f64> = prev
                        .iter()
                        .zip(&cur)
                        .filter_map(|(a, b)| Some(b.get(i).copied()??.saturating_sub(a.get(i).copied()??) as f64))
                        .collect();
                    (!deltas.is_empty()).then(|| {
                        let pct = deltas.iter().sum::<f64>() / deltas.len() as f64 / dt_us * 100.0;
                        IdleState { name: name.clone(), pct: crate::util::round1(pct.clamp(0.0, 100.0)) }
                    })
                })
                .collect();
            self.share = Some(IdleShare { window_s: crate::util::round1(t - t0), states });
        }
        self.last = Some((t, cur));
    }
}

#[derive(Clone, Debug, Serialize, Default)]
pub struct CpuReading {
    pub temp: Option<f64>,
    pub package_w: Option<f64>,
    pub core_w: Option<f64>,
    pub util: f64,
    pub mhz_avg: f64,
    pub mhz_max: f64,
    /// Hybrid CPU only: each core tier's ("fast" / "dense") average
    /// effective clock over the last [`TIER_WINDOW`] seconds (the last five
    /// 1 Hz samples), in MHz: the panel's one source for "Zen 4 … · Zen 4c
    /// … MHz" (Home and the CPU page header, which therefore agree). The
    /// mean of the tier's threads' effective clocks (`threads[].mhz`:
    /// cpuinfo_avg_freq, the kernel's APERF/MPERF clock while not halted;
    /// else scaling_cur_freq) over every sample in the window, each
    /// thread-sample weighted by that thread's busy share of its second
    /// (`threads[].util`, /proc/stat deltas), so an idle thread's stale
    /// reading does not count and a figure does not jump from one second to
    /// the next with a light, bursty load; the plain mean when the whole
    /// tier was idle for the window (or on the first sample). Never an
    /// instantaneous maximum. Empty on a uniform CPU, where `mhz_avg` /
    /// `mhz_max` say it.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub tier_mhz: BTreeMap<String, f64>,
    pub threads: Vec<ThreadReading>,
}

/// Seconds of samples [`CpuReading::tier_mhz`] is averaged over.
pub const TIER_WINDOW: f64 = 5.0;

/// One sample's sums for a tier: Σ util·mhz, Σ util, Σ mhz, n.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct TierSums {
    wm: f64,
    w: f64,
    m: f64,
    n: u32,
}

impl TierSums {
    fn add(&mut self, o: &TierSums) {
        self.wm += o.wm;
        self.w += o.w;
        self.m += o.m;
        self.n += o.n;
    }

    /// The busy-weighted mean, or the plain mean when nothing was busy,
    /// rounded to the MHz.
    fn mhz(&self) -> f64 {
        if self.w > 0.0 { self.wm / self.w } else { self.m / self.n.max(1) as f64 }.round()
    }
}

/// Each tier's [`TierSums`] in one sample. Threads without a positive
/// reading are left out, and so is a tier with none; empty with fewer than
/// two tiers among `threads`.
fn tier_sums(threads: &[Thread], readings: &[ThreadReading]) -> BTreeMap<String, TierSums> {
    let tiers: std::collections::BTreeSet<&str> = threads.iter().map(|t| t.tier.as_str()).collect();
    if tiers.len() < 2 {
        return BTreeMap::new();
    }
    let mut acc: BTreeMap<String, TierSums> = BTreeMap::new();
    for (t, r) in threads.iter().zip(readings) {
        if let Some(m) = r.mhz.filter(|m| m.is_finite() && *m > 0.0) {
            let w = if r.util.is_finite() { r.util.clamp(0.0, 100.0) } else { 0.0 };
            acc.entry(t.tier.clone()).or_default().add(&TierSums { wm: w * m, w, m, n: 1 });
        }
    }
    acc
}

/// One sample's busy-weighted tier clocks, unsmoothed.
#[cfg(test)]
fn tier_mhz(threads: &[Thread], readings: &[ThreadReading]) -> BTreeMap<String, f64> {
    tier_sums(threads, readings).into_iter().map(|(k, s)| (k, s.mhz())).collect()
}

/// The last [`TIER_WINDOW`] seconds of [`tier_sums`], for
/// [`CpuReading::tier_mhz`].
#[derive(Debug, Default)]
struct TierWindow {
    samples: std::collections::VecDeque<(f64, BTreeMap<String, TierSums>)>,
}

impl TierWindow {
    /// Add the sample taken at `t` and return each tier's clock over the
    /// window: the sums of every sample less than `TIER_WINDOW - 0.5` s
    /// older than `t` (so a 1 Hz tick with some jitter always keeps five).
    /// A clock that went backwards starts the window over.
    fn push(&mut self, t: f64, sums: BTreeMap<String, TierSums>) -> BTreeMap<String, f64> {
        if self.samples.back().is_some_and(|(t0, _)| *t0 > t) {
            self.samples.clear();
        }
        self.samples.push_back((t, sums));
        while self.samples.front().is_some_and(|(t0, _)| t - t0 >= TIER_WINDOW - 0.5) {
            self.samples.pop_front();
        }
        let mut acc: BTreeMap<&str, TierSums> = BTreeMap::new();
        for (_, s) in &self.samples {
            for (tier, v) in s {
                acc.entry(tier.as_str()).or_default().add(v);
            }
        }
        acc.into_iter().map(|(k, s)| (k.to_string(), s.mhz())).collect()
    }
}

#[derive(Clone, Debug, Serialize, Default)]
pub struct ThreadReading {
    pub cpu: u32,
    pub mhz: Option<f64>,
    pub util: f64,
}

impl Cpu {
    pub fn detect(sys: &Sys) -> Cpu {
        let ident = ident(sys);
        let threads = threads(sys);
        let rapl = |name: &str| {
            sys.list("/sys/class/powercap")
                .into_iter()
                .filter(|p| p.join("energy_uj").exists())
                .find(|p| read_trim(&p.join("name")).as_deref() == Some(name))
        };
        Cpu {
            sys: sys.clone(),
            ident,
            threads,
            rapl_pkg: rapl("package-0"),
            rapl_core: rapl("core"),
            tctl: None,
            last_stat: BTreeMap::new(),
            last_energy: None,
            reading: CpuReading::default(),
            idle: IdleResidency::default(),
            tier_window: TierWindow::default(),
        }
    }

    /// The threads that are online now. One that was offline when the
    /// daemon started told no core number then (the `core` in `threads` is
    /// made up), so it is read again.
    pub fn online(&self) -> Vec<Thread> {
        let core = |t: &Thread| self.sys.read_u64(format!("{CPU}/cpu{}/topology/core_id", t.cpu));
        self.threads.iter().filter_map(|t| Some(Thread { core: core(t)? as u32, ..t.clone() })).collect()
    }

    /// The cores that can be tested, or set one by one.
    pub fn cores(&self) -> Vec<u32> {
        self.online().iter().map(|t| t.core).collect::<BTreeSet<_>>().into_iter().collect()
    }

    pub fn sample(&mut self, t: f64) {
        let sys = &self.sys;
        // The watchdog goes by it: looked for again while it does not read
        // (its driver may load after the daemon starts, or a second time).
        let temp = self.tctl.as_ref().and_then(|p| read_num::<f64>(p)).or_else(|| {
            let h = ["k10temp", "zenpower", "coretemp"].iter().find_map(|n| crate::util::hwmon_by_name(sys, n))?;
            read_num(self.tctl.insert(h.join("temp1_input")))
        });
        let mut r = CpuReading { temp: temp.map(|m| m / 1000.0), ..Default::default() };
        // Utilisation from /proc/stat deltas.
        let stat = proc_stat(sys);
        let mut utils: BTreeMap<u32, f64> = BTreeMap::new();
        for (cpu, (b1, i1)) in &stat {
            if let Some((b0, i0)) = self.last_stat.get(cpu) {
                let (db, di) = (b1.saturating_sub(*b0) as f64, i1.saturating_sub(*i0) as f64);
                if db + di > 0.0 {
                    utils.insert(*cpu, 100.0 * db / (db + di));
                }
            }
        }
        self.last_stat = stat;
        // Energy counters (root only on current kernels).
        let pkg = self.rapl_pkg.as_ref().and_then(|p| read_num::<u64>(&p.join("energy_uj")));
        let core = self.rapl_core.as_ref().and_then(|p| read_num::<u64>(&p.join("energy_uj")));
        if let (Some(pkg), Some((t0, p0, c0))) = (pkg, self.last_energy) {
            let dt = t - t0;
            if dt > 0.05 && pkg >= p0 {
                r.package_w = Some((pkg - p0) as f64 / 1e6 / dt);
                if let Some(c) = core.filter(|c| *c >= c0) {
                    r.core_w = Some((c - c0) as f64 / 1e6 / dt);
                }
            }
        }
        self.last_energy = pkg.map(|p| (t, p, core.unwrap_or(0)));

        let (mut sum, mut n, mut max) = (0.0, 0, 0.0f64);
        for th in self.threads.iter_mut() {
            th.online = sys.exists(format!("{CPU}/cpu{}/cpufreq", th.cpu)) || th.cpu == 0;
            let base = format!("{CPU}/cpu{}/cpufreq", th.cpu);
            let khz = sys
                .read_u64(format!("{base}/cpuinfo_avg_freq"))
                .or_else(|| sys.read_u64(format!("{base}/scaling_cur_freq")));
            let mhz = khz.map(|k| k as f64 / 1000.0).filter(|m| *m > 0.0);
            if let Some(m) = mhz {
                sum += m;
                n += 1;
                max = max.max(m);
            }
            r.threads.push(ThreadReading { cpu: th.cpu, mhz, util: crate::util::round1(utils.get(&th.cpu).copied().unwrap_or(0.0)) });
        }
        r.util = crate::util::round1(utils.values().sum::<f64>() / utils.len().max(1) as f64);
        r.mhz_avg = if n > 0 { (sum / n as f64).round() } else { 0.0 };
        r.mhz_max = max.round();
        r.tier_mhz = self.tier_window.push(t, tier_sums(&self.threads, &r.threads));
        self.reading = r;
        if self.idle.due(t) {
            let cpus: Vec<u32> = self.threads.iter().map(|t| t.cpu).collect();
            self.idle.sample(&self.sys, &cpus, t);
        }
    }

    fn policy_of(&self, cpu: u32) -> String {
        format!("{CPU}/cpu{cpu}/cpufreq")
    }

    fn first_online(&self, tier: &str) -> Option<u32> {
        self.threads
            .iter()
            .filter(|t| t.tier == tier && self.sys.exists(self.policy_of(t.cpu)))
            .map(|t| t.cpu)
            .next()
    }

    /// The current knob values and their allowed ranges, for the UI.
    pub fn knobs(&self) -> Value {
        let sys = &self.sys;
        let p0 = self.first_online("fast").map(|c| self.policy_of(c)).unwrap_or_else(|| self.policy_of(0));
        let dense = self.first_online("dense").map(|c| self.policy_of(c));
        let words = |p: String| -> Vec<String> {
            sys.read(p).map(|s| s.split_whitespace().map(|w| w.trim_matches(['[', ']']).to_string()).collect()).unwrap_or_default()
        };
        let mhz = |p: String| sys.read_u64(p).map(|k| (k as f64 / 1000.0).round());
        let idle: Vec<Value> = sys
            .list(format!("{CPU}/cpu0/cpuidle"))
            .iter()
            .filter(|p| p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("state")))
            .map(|p| {
                json!({
                    "name": read_trim(&p.join("name")),
                    "latency_us": read_num::<u64>(&p.join("latency")),
                    "disabled": read_trim(&p.join("disable")).as_deref() == Some("1"),
                    "usage": read_num::<u64>(&p.join("usage")),
                    "time_us": read_num::<u64>(&p.join("time")),
                })
            })
            .collect();
        json!({
            "pstate_mode": sys.read(format!("{CPU}/amd_pstate/status")),
            "pstate_modes": if sys.exists(format!("{CPU}/amd_pstate/status")) { json!(["active", "passive", "guided"]) } else { json!([]) },
            "prefcore": sys.read(format!("{CPU}/amd_pstate/prefcore")),
            "boost": sys.read(format!("{p0}/boost")).or_else(|| sys.read(format!("{CPU}/cpufreq/boost"))).map(|b| b == "1"),
            "governor": sys.read(format!("{p0}/scaling_governor")),
            "governors": words(format!("{p0}/scaling_available_governors")),
            "epp": sys.read(format!("{p0}/energy_performance_preference")),
            "epps": words(format!("{p0}/energy_performance_available_preferences")),
            "min_mhz": mhz(format!("{p0}/scaling_min_freq")),
            "max_mhz": mhz(format!("{p0}/scaling_max_freq")),
            "max_mhz_dense": dense.as_ref().and_then(|d| mhz(format!("{d}/scaling_max_freq"))),
            "hw_min_mhz": mhz(format!("{p0}/cpuinfo_min_freq")),
            "hw_max_mhz": mhz(format!("{p0}/cpuinfo_max_freq")),
            "nonlinear_mhz": mhz(format!("{p0}/amd_pstate_lowest_nonlinear_freq")),
            "has_dense": dense.is_some() || self.threads.iter().any(|t| t.tier == "dense"),
            "smt": sys.read(format!("{CPU}/smt/control")),
            "smt_active": sys.read(format!("{CPU}/smt/active")).map(|s| s == "1"),
            "idle_states": idle,
        })
    }

    /// The Power state knobs and clock limits at stock, for the panel's
    /// "changed from stock" mark: `stock(path)` is what a knob file held
    /// before the daemon first wrote it (Applier::stock).
    pub fn stock_knobs(&self, stock: &dyn Fn(&str) -> Option<String>) -> Value {
        let p0 = self.first_online("fast").map(|c| self.policy_of(c)).unwrap_or_else(|| self.policy_of(0));
        stock_json(&p0, stock)
    }

    /// Sysfs writes for a CPU tune. `None` values mean "back to stock".
    pub fn plan(&self, t: &CpuTune) -> Vec<Write> {
        let mut w = Vec::new();
        let sys = &self.sys;
        if sys.exists(format!("{CPU}/amd_pstate/status")) {
            w.push(Write::new(format!("{CPU}/amd_pstate/status"), t.pstate_mode.clone()).global(true));
        }
        if sys.exists(format!("{CPU}/smt/control")) {
            w.push(Write::new(format!("{CPU}/smt/control"), t.smt.map(|s| if s { "on" } else { "off" }.to_string())).global(true));
        }
        let boost = t.boost.map(|b| if b { "1" } else { "0" }.to_string());
        if sys.exists(format!("{CPU}/cpufreq/boost")) {
            w.push(Write::new(format!("{CPU}/cpufreq/boost"), boost.clone()));
        }
        for th in &self.threads {
            let p = self.policy_of(th.cpu);
            // Each CPU has a boost switch of its own as well, and the one for
            // all stays on when power-profiles-daemon turns these off.
            w.push(Write::new(format!("{p}/boost"), boost.clone()).floats());
            w.push(Write::new(format!("{p}/scaling_governor"), t.governor.clone()));
            w.push(Write::new(format!("{p}/energy_performance_preference"), t.epp.clone()));
            let max = if th.tier == "dense" { t.max_mhz_dense.or(t.max_mhz) } else { t.max_mhz };
            w.push(Write::new(format!("{p}/scaling_min_freq"), t.min_mhz.map(|m| (m * 1000).to_string())).pair(format!("{p}/scaling_max_freq")));
            w.push(Write::new(format!("{p}/scaling_max_freq"), max.map(|m| (m * 1000).to_string())).pair(format!("{p}/scaling_min_freq")));
        }
        // C-states: disable every state deeper than the named one.
        let names = self.idle_states();
        let limit = t.idle_max.as_ref().and_then(|n| names.iter().position(|(_, name)| name.eq_ignore_ascii_case(n)));
        for th in &self.threads {
            for (i, (dir, _)) in names.iter().enumerate() {
                let path = format!("{CPU}/cpu{}/cpuidle/{dir}/disable", th.cpu);
                let v = limit.map(|l| if i > l { "1" } else { "0" }.to_string());
                w.push(Write::new(path, v));
            }
        }
        w
    }

    /// Each C-state's folder and name, the deepest last.
    fn idle_states(&self) -> Vec<(String, String)> {
        let dirs = self.sys.list(format!("{CPU}/cpu0/cpuidle"));
        let named = dirs.iter().filter_map(|p| Some((p.file_name()?.to_string_lossy().to_string(), read_trim(&p.join("name"))?)));
        named.filter(|(d, _)| d.starts_with("state")).collect()
    }

    /// The error for an `idle_max` that names none of the C-states here. It
    /// limits nothing, and the kernel, which never sees the name, cannot say so.
    pub fn idle_error(&self, t: &CpuTune) -> Option<String> {
        let names: Vec<String> = self.idle_states().into_iter().map(|(_, n)| n).collect();
        let max = t.idle_max.as_ref().filter(|m| !names.is_empty() && !names.iter().any(|n| n.eq_ignore_ascii_case(m)))?;
        Some(format!("cpuidle state: {max} is not one of {}", names.join(", ")))
    }

    /// Knob paths to snapshot before the first write.
    pub fn knob_paths(&self) -> Vec<String> {
        self.plan(&CpuTune::default()).into_iter().map(|w| w.path).collect()
    }

    pub fn tier_counts(&self) -> BTreeMap<String, u32> {
        let mut m = BTreeMap::new();
        for t in &self.threads {
            *m.entry(t.tier.clone()).or_insert(0) += 1;
        }
        m
    }
}

/// `knobs`' Power state and clock fields, read through `stock` from the
/// policy directory `p0` (the paths `plan` writes).
fn stock_json(p0: &str, stock: &dyn Fn(&str) -> Option<String>) -> Value {
    let mhz = |p: String| stock(&p).and_then(|s| s.parse::<u64>().ok()).map(|k| (k as f64 / 1000.0).round());
    json!({
        "pstate_mode": stock(&format!("{CPU}/amd_pstate/status")),
        "boost": stock(&format!("{p0}/boost")).or_else(|| stock(&format!("{CPU}/cpufreq/boost"))).map(|b| b == "1"),
        "governor": stock(&format!("{p0}/scaling_governor")),
        "epp": stock(&format!("{p0}/energy_performance_preference")),
        "smt": stock(&format!("{CPU}/smt/control")),
        "min_mhz": mhz(format!("{p0}/scaling_min_freq")),
        "max_mhz": mhz(format!("{p0}/scaling_max_freq")),
    })
}

fn ident(sys: &Sys) -> CpuIdent {
    let mut id = CpuIdent::default();
    let info = sys.read("/proc/cpuinfo").unwrap_or_default();
    let mut threads = 0;
    let mut cores = std::collections::BTreeSet::new();
    let mut phys = String::new();
    for line in info.lines() {
        let Some((k, v)) = line.split_once(':') else { continue };
        let (k, v) = (k.trim(), v.trim());
        match k {
            "processor" => threads += 1,
            "model name" if id.model.is_empty() => id.model = v.into(),
            "vendor_id" if id.vendor.is_empty() => id.vendor = v.into(),
            "cpu family" if id.family == 0 => id.family = v.parse().unwrap_or(0),
            "model" if id.model_id == 0 => id.model_id = v.parse().unwrap_or(0),
            "stepping" if id.stepping == 0 => id.stepping = v.parse().unwrap_or(0),
            "microcode" if id.microcode.is_empty() => id.microcode = v.into(),
            "physical id" => phys = v.into(),
            "core id" => {
                cores.insert(format!("{phys}:{v}"));
            }
            "flags" if id.flags_of_note.is_empty() => {
                let want = ["avx2", "avx512f", "avx512_bf16", "fma", "sha_ni", "vaes", "cppc", "svm"];
                id.flags_of_note = v.split_whitespace().filter(|f| want.contains(f)).map(String::from).collect();
            }
            _ => {}
        }
    }
    id.threads = threads;
    id.cores = cores.len().max(1) as u32;
    for idx in sys.list(format!("{CPU}/cpu0/cache")) {
        let (Some(level), Some(kind), Some(size)) =
            (read_trim(&idx.join("level")), read_trim(&idx.join("type")), read_trim(&idx.join("size")))
        else {
            continue;
        };
        let shared = read_trim(&idx.join("shared_cpu_list")).map(|s| crate::util::parse_cpulist(&s).len()).unwrap_or(1);
        let instances = (threads as usize / shared.max(1)).max(1);
        let k = match kind.as_str() {
            "Data" => "d",
            "Instruction" => "i",
            _ => "",
        };
        id.caches.push(format!("L{level}{k} {size} ×{instances}"));
    }
    id.driver = sys.read(format!("{CPU}/cpu0/cpufreq/scaling_driver")).unwrap_or_default();
    id
}

fn threads(sys: &Sys) -> Vec<Thread> {
    let possible = sys.read(format!("{CPU}/possible")).map(|s| crate::util::parse_cpulist(&s)).unwrap_or_default();
    let mut v: Vec<Thread> = possible
        .into_iter()
        .map(|cpu| {
            let core = sys.read_u64(format!("{CPU}/cpu{cpu}/topology/core_id")).unwrap_or(cpu as u64) as u32;
            let ranking = sys.read_u64(format!("{CPU}/cpu{cpu}/cpufreq/amd_pstate_prefcore_ranking")).unwrap_or(0) as u32;
            Thread { cpu, core, tier: "fast".into(), ranking, online: true }
        })
        .collect();
    // Ranking tiers: the top ranking is "fast"; a second, clearly lower tier
    // (Zen 4c / Zen 5c compact cores) is "dense". Prefcore rankings move a
    // little within a tier at runtime, so use a 15 % gap, not equality.
    let top = v.iter().map(|t| t.ranking).max().unwrap_or(0);
    if top > 0 {
        for t in &mut v {
            if (t.ranking as f64) < top as f64 * 0.85 && t.ranking > 0 {
                t.tier = "dense".into();
            }
        }
    }
    v
}

/// (busy, idle) jiffies per online CPU from /proc/stat.
fn proc_stat(sys: &Sys) -> BTreeMap<u32, (u64, u64)> {
    sys.read("/proc/stat")
        .unwrap_or_default()
        .lines()
        .filter(|l| l.starts_with("cpu") && l.as_bytes().get(3).is_some_and(u8::is_ascii_digit))
        .filter_map(|l| {
            let mut it = l.split_whitespace();
            let cpu: u32 = it.next()?.strip_prefix("cpu")?.parse().ok()?;
            let n: Vec<u64> = it.filter_map(|x| x.parse().ok()).collect();
            let idle = n.get(3).unwrap_or(&0) + n.get(4).unwrap_or(&0);
            let total: u64 = n.iter().take(8).sum();
            Some((cpu, (total.saturating_sub(idle), idle)))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn stock_knobs_read_the_written_paths() {
        let p0 = format!("{CPU}/cpu0/cpufreq");
        let map: BTreeMap<String, String> = [
            (format!("{CPU}/amd_pstate/status"), "active"),
            (format!("{CPU}/cpufreq/boost"), "1"),
            (format!("{p0}/scaling_governor"), "performance"),
            (format!("{p0}/energy_performance_preference"), "performance"),
            (format!("{p0}/scaling_min_freq"), "2394235"),
            (format!("{p0}/scaling_max_freq"), "5272697"),
        ]
        .into_iter()
        .map(|(k, v)| (k, v.to_string()))
        .collect();
        let v = stock_json(&p0, &|p| map.get(p).cloned());
        assert_eq!(
            v,
            json!({"pstate_mode": "active", "boost": true, "governor": "performance", "epp": "performance",
                   "smt": null, "min_mhz": 2394.0, "max_mhz": 5273.0})
        );
    }

    #[test]
    fn tier_clock_is_each_tiers_busy_weighted_mean() {
        let th = |cpu: u32, tier: &str| Thread { cpu, core: cpu % 6, tier: tier.into(), ranking: 0, online: true };
        let rd = |cpu: u32, mhz: Option<f64>, util: f64| ThreadReading { cpu, mhz, util };
        // 8500G-like: cpu 0 and 6 are one Zen 4 core's threads.
        let threads = [th(0, "fast"), th(1, "dense"), th(2, "dense"), th(6, "fast"), th(7, "dense")];
        // Zen 4: (5100·75 + 4700·25) / 100 = 5000, not the 5100 maximum.
        // Zen 4c: cpu 2 has no reading; (3600·50 + 3700·50) / 100 = 3650.
        let reads = [
            rd(0, Some(5100.0), 75.0),
            rd(1, Some(3600.0), 50.0),
            rd(2, None, 100.0),
            rd(6, Some(4700.0), 25.0),
            rd(7, Some(3700.0), 50.0),
        ];
        let m = tier_mhz(&threads, &reads);
        assert_eq!(serde_json::to_value(&m).unwrap(), json!({"dense": 3650.0, "fast": 5000.0}));
        // An idle thread's stale reading does not count while another of its tier is busy.
        let reads = [
            rd(0, Some(3500.0), 0.0),
            rd(1, Some(3500.0), 0.0),
            rd(2, Some(3712.4), 100.0),
            rd(6, Some(5087.0), 40.0),
            rd(7, Some(3000.0), 0.0),
        ];
        let m = tier_mhz(&threads, &reads);
        assert_eq!((m["fast"], m["dense"]), (5087.0, 3712.0));
        // A whole tier idle (or the first sample, no utilisation yet): the plain mean.
        let reads = [
            rd(0, Some(3000.0), 0.0),
            rd(1, Some(3500.0), 0.0),
            rd(2, None, 0.0),
            rd(6, Some(4001.0), 0.0),
            rd(7, Some(3600.0), 0.0),
        ];
        let m = tier_mhz(&threads, &reads);
        assert_eq!((m["fast"], m["dense"]), (3501.0, 3550.0));
        // A tier with no reading is left out; a uniform CPU has none.
        let reads = [rd(0, Some(5000.0), 9.0), rd(1, None, 9.0), rd(2, None, 0.0), rd(6, None, 0.0), rd(7, Some(0.0), 50.0)];
        let m = tier_mhz(&threads, &reads);
        assert_eq!(m.keys().collect::<Vec<_>>(), ["fast"]);
        assert!(tier_mhz(&[th(0, "fast"), th(1, "fast")], &[rd(0, Some(5000.0), 1.0), rd(1, Some(4000.0), 1.0)]).is_empty());
        // Not serialized when empty.
        let r = CpuReading::default();
        assert!(serde_json::to_value(&r).unwrap().get("tier_mhz").is_none());
    }

    #[test]
    fn tier_clock_is_smoothed_over_five_seconds() {
        let th = |cpu: u32, tier: &str| Thread { cpu, core: cpu, tier: tier.into(), ranking: 0, online: true };
        let threads = [th(0, "fast"), th(1, "dense")];
        // One sample: the Zen 4 thread at `fast` MHz `util` % busy, the
        // Zen 4c one steady at 3600 MHz, 50 % busy.
        let sample = |fast: f64, util: f64| {
            tier_sums(&threads, &[ThreadReading { cpu: 0, mhz: Some(fast), util }, ThreadReading { cpu: 1, mhz: Some(3600.0), util: 50.0 }])
        };
        let mut w = TierWindow::default();
        // A bursty light load: busy seconds at 5000 MHz, nearly idle ones
        // whose stale 3000 MHz readings barely count.
        assert_eq!(w.push(100.0, sample(5000.0, 90.0))["fast"], 5000.0);
        // (5000·90 + 3000·10) / 100 = 4800, not a drop to 3000.
        assert_eq!(w.push(101.0, sample(3000.0, 10.0))["fast"], 4800.0);
        // (5000·180 + 3000·10) / 190 = 4895.
        assert_eq!(w.push(102.0, sample(5000.0, 90.0))["fast"], 4895.0);
        assert_eq!(w.push(103.0, sample(3000.0, 10.0))["dense"], 3600.0);
        // Five samples in the window, jitter or not: at 104.02 the one
        // from 100 is still in; at 105.01 it is out.
        let m = w.push(104.02, sample(5000.0, 90.0))["fast"];
        assert_eq!(m, ((5000.0 * 270.0 + 3000.0 * 20.0) / 290.0_f64).round());
        assert_eq!(w.samples.len(), 5);
        w.push(105.01, sample(5000.0, 90.0));
        assert_eq!(w.samples.len(), 5);
        assert_eq!(w.samples.front().unwrap().0, 101.0);
        // A whole tier idle for the window: the plain mean of its readings.
        let mut idle = TierWindow::default();
        idle.push(10.0, sample(3000.0, 0.0));
        assert_eq!(idle.push(11.0, sample(4000.0, 0.0))["fast"], 3500.0);
        // A long gap (suspend, a stalled tick) leaves only the new sample;
        // a clock that went backwards starts over.
        assert_eq!(w.push(200.0, sample(4200.0, 50.0))["fast"], 4200.0);
        assert_eq!(w.samples.len(), 1);
        w.push(201.0, sample(4400.0, 50.0));
        assert_eq!(w.push(150.0, sample(4100.0, 50.0))["fast"], 4100.0);
        assert_eq!(w.samples.len(), 1);
        // A uniform CPU: nothing, sample after sample.
        let one = [th(0, "fast"), th(1, "fast")];
        let s = tier_sums(&one, &[ThreadReading { cpu: 0, mhz: Some(5000.0), util: 9.0 }, ThreadReading { cpu: 1, mhz: Some(5000.0), util: 9.0 }]);
        let mut u = TierWindow::default();
        assert!(u.push(1.0, s.clone()).is_empty() && u.push(2.0, s).is_empty());
    }

    #[test]
    fn idle_residency_from_counter_deltas() {
        let root = std::env::temp_dir().join(format!("oc-cpuidle-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let set = |cpu: u32, times: [u64; 3]| {
            for (i, (name, us)) in ["POLL", "C1", "C2"].iter().zip(times).enumerate() {
                let d = root.join(format!("sys/devices/system/cpu/cpu{cpu}/cpuidle/state{i}"));
                fs::create_dir_all(&d).unwrap();
                fs::write(d.join("name"), format!("{name}\n")).unwrap();
                fs::write(d.join("time"), format!("{us}\n")).unwrap();
            }
        };
        let sys = Sys::new(&root);
        // CPU 2 is offline: no cpuidle directory, left out of the average.
        let cpus = [0, 1, 2];
        set(0, [10, 1_000, 2_000]);
        set(1, [20, 3_000, 4_000]);
        let mut idle = IdleResidency::default();
        assert!(idle.due(100.0));
        idle.sample(&sys, &cpus, 100.0);
        assert_eq!(idle.share, None, "one read is not a window");
        assert!(!idle.due(102.0));
        assert!(idle.due(105.0));
        // Over 5 s (5e6 us): CPU 0 0 / 0.5 / 4 s, CPU 1 0.05 / 1.5 / 2.5 s.
        set(0, [10, 501_000, 4_002_000]);
        set(1, [50_020, 1_503_000, 2_504_000]);
        idle.sample(&sys, &cpus, 105.0);
        let sh = idle.share.clone().unwrap();
        assert_eq!(sh.window_s, 5.0);
        let got: Vec<(&str, f64)> = sh.states.iter().map(|s| (s.name.as_str(), s.pct)).collect();
        assert_eq!(got, [("POLL", 0.5), ("C1", 20.0), ("C2", 65.0)]);
        // JSON shape.
        assert_eq!(serde_json::to_value(&sh).unwrap()["states"][1], json!({"name": "C1", "pct": 20.0}));
        // A counter that went backwards (CPU hotplug) counts as 0, never
        // negative; one over the window is capped at 100.
        set(0, [0, 0, 20_000_000]);
        set(1, [50_020, 1_503_000, 2_504_000]);
        idle.sample(&sys, &cpus, 110.0);
        let got: Vec<f64> = idle.share.as_ref().unwrap().states.iter().map(|s| s.pct).collect();
        assert_eq!(got, [0.0, 0.0, 100.0]);
        let _ = fs::remove_dir_all(&root);
    }
}
