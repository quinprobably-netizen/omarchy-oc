//! Executes sysfs write plans. Before a knob is first written, its value is
//! snapshotted (once per boot, in /run) so "stock" always means the value
//! the hardware booted with, even across daemon restarts.

use crate::platform::bracketed;
use crate::tune::Write;
use crate::util::Sys;
use std::collections::{BTreeMap, BTreeSet};
use std::io::ErrorKind;
use std::path::PathBuf;

pub struct Applier {
    sys: Sys,
    file: PathBuf,
    pub originals: BTreeMap<String, String>,
    /// The knobs to put back: those that may hold a value of ours, written
    /// since they were last at stock or off it when this daemon started, and
    /// those that refused to go back.
    ours: BTreeSet<String>,
}

#[derive(Default, Debug)]
pub struct Report {
    pub changed: Vec<String>,
    pub errors: Vec<String>,
    pub notes: Vec<String>,
}

/// Current value in the same form we write it: bracketed choice files
/// ("[base] power_saving") reduce to the active word.
fn normalize(raw: &str) -> String {
    if raw.contains('[') { bracketed(raw).unwrap_or_else(|| raw.to_string()) } else { raw.trim().to_string() }
}

fn short(path: &str) -> String {
    // "/sys/devices/system/cpu/cpu3/cpufreq/scaling_max_freq" -> "scaling_max_freq"
    // grouped so twelve identical per-CPU errors read as one.
    let p = std::path::Path::new(path);
    let file = p.file_name().map(|f| f.to_string_lossy().to_string()).unwrap_or_default();
    if file == "disable" {
        return "cpuidle state".into();
    }
    file
}

const MODE: &str = "/sys/devices/system/cpu/amd_pstate/status";
/// The boost switch for all CPUs: a write sets each one's own.
const BOOST: &str = "/sys/devices/system/cpu/cpufreq/boost";

impl Applier {
    pub fn load(sys: &Sys, file: PathBuf) -> Applier {
        let originals = std::fs::read(&file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        let mut a = Applier { sys: sys.clone(), file, originals, ours: BTreeSet::new() };
        a.ours = a.originals.iter().filter(|(p, stock)| a.read(p).as_ref() != Some(stock)).map(|(p, _)| p.clone()).collect();
        a
    }

    pub fn read(&self, path: &str) -> Option<String> {
        self.sys.read(path).map(|s| normalize(&s))
    }

    /// A knob's stock value: the snapshot taken before its first write,
    /// else the value now (a file the daemon never wrote is still stock).
    pub fn stock(&self, path: &str) -> Option<String> {
        self.originals.get(&self.key(path)).cloned().or_else(|| self.read(path))
    }

    /// The name a knob is kept under in `originals`. amd-pstate has one
    /// driver for active mode and one for passive and guided, and
    /// "powersave" holds the lowest clock in the second: the governor each
    /// starts with is kept apart (no file has the longer name).
    fn key(&self, path: &str) -> String {
        let other = path.ends_with("/scaling_governor") && self.originals.get(MODE).is_some_and(|m| (m == "active") != (self.read(MODE).as_deref() == Some("active")));
        if other { format!("{path} (other driver)") } else { path.into() }
    }

    /// Record the current value of every path not yet snapshotted.
    pub fn snapshot(&mut self, paths: &[String]) {
        let mut added = false;
        for p in paths {
            let key = self.key(p);
            if self.originals.contains_key(&key) {
                continue;
            }
            if let Some(v) = self.read(p) {
                self.originals.insert(key, v);
                added = true;
            }
        }
        if added {
            self.save();
        }
    }

    fn save(&self) {
        if let Ok(b) = serde_json::to_vec_pretty(&self.originals) {
            let _ = crate::util::write_atomic(&self.file, &b, 0o644);
        }
    }

    /// The value `w` still has to write, if any.
    fn due(&self, w: &Write) -> Option<String> {
        if w.floats && w.value.is_none() && !self.ours.contains(&w.path) {
            return None;
        }
        let want = w.value.clone().or_else(|| self.originals.get(&self.key(&w.path)).cloned())?;
        match std::fs::read_to_string(self.sys.p(&w.path)) {
            Ok(cur) => (normalize(&cur) != want).then_some(want),
            // A missing knob, or an offline CPU's.
            Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::ResourceBusy) => None,
            // A GPU's in the middle of a reset: the write tells.
            Err(_) => Some(want),
        }
    }

    /// Whether `writes` set the CPU's clocks up anew: a new amd-pstate
    /// driver, or threads that come online, start without limits.
    pub fn renews_clocks(&self, writes: &[Write]) -> bool {
        writes.iter().any(|w| w.global && self.due(w).is_some())
    }

    /// Ok(Some(value)) written, Ok(None) nothing to do, Err(reason).
    fn try_write(&self, w: &Write) -> Result<Option<String>, String> {
        let Some(want) = self.due(w) else { return Ok(None) };
        match self.sys.write(&w.path, &want) {
            Ok(()) => {
                if w.global {
                    // amd-pstate mode and SMT changes re-initialise policies.
                    std::thread::sleep(std::time::Duration::from_millis(300));
                }
                Ok(Some(want))
            }
            Err(e) => {
                let msg = e.to_string();
                Err(format!("{want}: {}", msg.rsplit(": ").next().unwrap_or(&msg)))
            }
        }
    }

    pub fn execute(&mut self, writes: &[Write]) -> Report {
        let mut r = Report::default();
        let paths: Vec<String> = writes.iter().map(|w| w.path.clone()).collect();
        self.snapshot(&paths);
        let mut changed: BTreeMap<String, usize> = BTreeMap::new();
        let mut errs: BTreeMap<String, (String, usize)> = BTreeMap::new();
        let mut notes = BTreeSet::new();
        let mut deferred = Vec::new();
        for pass in 0..2 {
            let list: Vec<&Write> = if pass == 0 { writes.iter().collect() } else { std::mem::take(&mut deferred) };
            for w in list {
                let done = self.try_write(w);
                // At stock now, unless it cannot be read (an offline CPU's).
                if w.value.is_none() && done.is_ok() && self.ours.contains(&w.path) && self.read(&w.path).is_some() {
                    self.ours.remove(&w.path);
                }
                match done {
                    Ok(Some(v)) => {
                        if w.value.is_some() {
                            self.ours.insert(w.path.clone());
                        }
                        // Each CPU's own followed, but on the way back not an
                        // offline one's: it returns with what it had.
                        if w.path == BOOST {
                            for own in paths.iter().filter(|p| p.ends_with("/cpufreq/boost")) {
                                if self.originals.get(BOOST) != Some(&v) {
                                    self.ours.insert(own.clone());
                                } else if self.read(own).as_ref() == Some(&v) {
                                    self.ours.remove(own);
                                }
                            }
                        }
                        // Another driver, or threads that came online.
                        if w.global {
                            self.snapshot(&paths);
                        }
                        *changed.entry(format!("{}={v}", short(&w.path))).or_insert(0) += 1;
                    }
                    Ok(None) => {}
                    // min above current max (or the reverse): retry after the pair.
                    Err(_) if pass == 0 && w.pair.is_some() => deferred.push(w),
                    Err(e) if short(&w.path) == "energy_performance_preference" && e.to_lowercase().contains("busy") => {
                        notes.insert("EPP is fixed while the performance governor is active".to_string());
                    }
                    Err(e) => {
                        if w.value.is_none() {
                            self.ours.insert(w.path.clone());
                        }
                        let ent = errs.entry(short(&w.path)).or_insert((e, 0));
                        ent.1 += 1;
                    }
                }
            }
        }
        for (k, n) in changed {
            r.changed.push(if n > 1 { format!("{k} ×{n}") } else { k });
        }
        for (k, (msg, n)) in errs {
            r.errors.push(if n > 1 { format!("{k}: {msg} (×{n})") } else { format!("{k}: {msg}") });
        }
        r.notes = notes.into_iter().collect();
        r
    }

    /// Restore every snapshotted knob (daemon exit, `omarchy-ocd restore`).
    /// Global knobs first, since they reset the rest, and the boost switch
    /// for all next; EPP last, since the kernel refuses it while the
    /// performance governor is on.
    pub fn restore_all(&mut self) -> Report {
        let mut keys: Vec<String> = self.originals.keys().cloned().collect();
        let global = |k: &str| k.ends_with("amd_pstate/status") || k.ends_with("smt/control");
        keys.sort_by_key(|k| (!global(k), k != BOOST, k.ends_with("/energy_performance_preference")));
        let writes: Vec<Write> = keys
            .iter()
            .map(|k| {
                let mut w = Write::new(k.clone(), None).global(global(k));
                if k.ends_with("min_freq") {
                    w.pair = Some(k.replace("min_freq", "max_freq"));
                } else if k.ends_with("max_freq") {
                    w.pair = Some(k.replace("max_freq", "min_freq"));
                }
                w
            })
            .collect();
        self.execute(&writes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshot_and_restore() {
        let dir = std::env::temp_dir().join(format!("oc-apply-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("k")).unwrap();
        std::fs::write(dir.join("k/gov"), "powersave\n").unwrap();
        std::fs::write(dir.join("k/prof"), "[base] power_saving\n").unwrap();
        let sys = Sys::new(&dir);
        let mut a = Applier::load(&sys, dir.join("orig.json"));
        let r = a.execute(&[
            Write::new("/k/gov".into(), Some("performance".into())),
            Write::new("/k/prof".into(), Some("power_saving".into())),
        ]);
        assert!(r.errors.is_empty(), "{:?}", r.errors);
        assert_eq!(std::fs::read_to_string(dir.join("k/gov")).unwrap(), "performance");
        assert_eq!(a.originals["/k/gov"], "powersave");
        assert_eq!(a.originals["/k/prof"], "base");
        // Stock is the snapshot while a knob is changed, the value now for
        // one never written.
        std::fs::write(dir.join("k/epp"), "[balance_power] power\n").unwrap();
        assert_eq!(a.stock("/k/gov").as_deref(), Some("powersave"));
        assert_eq!(a.stock("/k/prof").as_deref(), Some("base"));
        assert_eq!(a.stock("/k/epp").as_deref(), Some("balance_power"));
        assert_eq!(a.stock("/k/missing"), None);
        let r = a.execute(&[Write::new("/k/missing".into(), Some("1".into()))]);
        assert!(r.errors.is_empty() && r.changed.is_empty() && !dir.join("k/missing").exists(), "this machine lacks it: {r:?}");
        // None restores the snapshot.
        a.execute(&[Write::new("/k/gov".into(), None)]);
        assert_eq!(std::fs::read_to_string(dir.join("k/gov")).unwrap(), "powersave");
        // Snapshot survives a reload and is not overwritten.
        std::fs::write(dir.join("k/gov"), "performance").unwrap();
        let mut b = Applier::load(&sys, dir.join("orig.json"));
        b.snapshot(&["/k/gov".into()]);
        assert_eq!(b.originals["/k/gov"], "powersave");
        b.restore_all();
        assert_eq!(std::fs::read_to_string(dir.join("k/gov")).unwrap(), "powersave");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The kernel refuses an EPP write under the performance governor, and
    /// the boost switch for all CPUs sets each one's own. Plain files do
    /// neither, so this watches the order of the writes.
    #[test]
    fn restore_writes_in_the_order_the_kernel_wants() {
        let dir = std::env::temp_dir().join(format!("oc-restore-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let cpu = dir.join("sys/devices/system/cpu");
        std::fs::create_dir_all(cpu.join("cpufreq")).unwrap();
        std::fs::create_dir_all(cpu.join("cpu0/cpufreq")).unwrap();
        let knobs = [
            ("cpufreq/boost", "1", "0"),
            ("cpu0/cpufreq/boost", "1", "0"),
            ("cpu0/cpufreq/scaling_governor", "powersave", "performance"),
            ("cpu0/cpufreq/energy_performance_preference", "balance_performance", "performance"),
        ];
        for (f, stock, _) in knobs {
            std::fs::write(cpu.join(f), stock).unwrap();
        }
        let mut a = Applier::load(&Sys::new(&dir), dir.join("orig.json"));
        a.execute(&knobs.map(|(f, _, v)| Write::new(format!("/sys/devices/system/cpu/{f}"), Some(v.into()))));
        let fd = unsafe { libc::inotify_init1(libc::IN_NONBLOCK) };
        let wanted = knobs.map(|(f, ..)| {
            let p = std::ffi::CString::new(cpu.join(f).to_str().unwrap()).unwrap();
            unsafe { libc::inotify_add_watch(fd, p.as_ptr(), libc::IN_CLOSE_WRITE) }
        });
        a.restore_all();
        let mut buf = [0u8; 256];
        let n = unsafe { libc::read(fd, buf.as_mut_ptr().cast(), buf.len()) };
        unsafe { libc::close(fd) };
        // An event for a file has no name: 16 bytes, the watch first.
        let order: Vec<i32> = buf[..usize::try_from(n).unwrap()].chunks(16).map(|e| i32::from_ne_bytes(e[..4].try_into().unwrap())).collect();
        assert_eq!(order, wanted);
        for (f, stock, _) in knobs {
            assert_eq!(std::fs::read_to_string(cpu.join(f)).unwrap(), stock);
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// amd-pstate is two drivers, one for active mode and one for passive
    /// and guided, and each starts with a governor of its own. "powersave"
    /// holds the lowest clock in the second: with no governor picked, the
    /// one the first had started with was written there.
    #[test]
    fn an_unset_governor_is_the_one_of_the_mode_in_use() {
        use std::sync::atomic::{AtomicBool, Ordering};
        let dir = std::env::temp_dir().join(format!("oc-mode-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let cpu = dir.join("sys/devices/system/cpu");
        let (mode, gov, epp) = (cpu.join("amd_pstate/status"), cpu.join("cpu0/cpufreq/scaling_governor"), cpu.join("cpu0/cpufreq/energy_performance_preference"));
        std::fs::create_dir_all(cpu.join("amd_pstate")).unwrap();
        std::fs::create_dir_all(cpu.join("cpu0/cpufreq")).unwrap();
        for (p, v) in [(&cpu.join("possible"), "0"), (&mode, "active"), (&gov, "powersave"), (&epp, "balance_performance")] {
            std::fs::write(p, v).unwrap();
        }
        // The kernel sets every policy up anew with the driver.
        let over = AtomicBool::new(false);
        std::thread::scope(|s| {
            s.spawn(|| {
                let mut was = "active".to_string();
                while !over.load(Ordering::Relaxed) {
                    let now = std::fs::read_to_string(&mode).unwrap();
                    if now != was && ["active", "guided"].contains(&now.as_str()) {
                        if now == "active" {
                            std::fs::write(&gov, "powersave").unwrap();
                            std::fs::write(&epp, "balance_performance").unwrap();
                        } else {
                            std::fs::write(&gov, "schedutil").unwrap();
                            std::fs::remove_file(&epp).unwrap();
                        }
                        was = now;
                    }
                    std::thread::sleep(std::time::Duration::from_micros(500));
                }
            });
            let sys = Sys::new(&dir);
            let c = crate::cpu::Cpu::detect(&sys);
            let mut a = Applier::load(&sys, dir.join("orig.json"));
            let mut run = |mode: Option<&str>, governor: Option<&str>| {
                let t = crate::tune::CpuTune { pstate_mode: mode.map(Into::into), governor: governor.map(Into::into), ..Default::default() };
                a.execute(&c.plan(&t));
                std::fs::read_to_string(&gov).unwrap()
            };
            let got = [run(None, None), run(Some("guided"), None), run(Some("guided"), Some("performance")), run(Some("guided"), None), run(None, None)];
            over.store(true, Ordering::Relaxed);
            assert_eq!(got, ["powersave", "schedutil", "performance", "schedutil", "powersave"]);
        });
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Only the governor is each driver's own: a preference that outlives the
    /// switch is the last profile's, not what the machine started with.
    #[test]
    fn an_epp_left_by_a_profile_is_no_stock_value() {
        let dir = std::env::temp_dir().join(format!("oc-epp-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let cpu = dir.join("sys/devices/system/cpu");
        let epp = cpu.join("cpu0/cpufreq/energy_performance_preference");
        std::fs::create_dir_all(cpu.join("amd_pstate")).unwrap();
        std::fs::create_dir_all(epp.parent().unwrap()).unwrap();
        for (p, v) in [(&cpu.join("possible"), "0"), (&cpu.join("amd_pstate/status"), "active"), (&epp, "balance_performance")] {
            std::fs::write(p, v).unwrap();
        }
        let sys = Sys::new(&dir);
        let c = crate::cpu::Cpu::detect(&sys);
        let mut a = Applier::load(&sys, dir.join("orig.json"));
        a.execute(&c.plan(&crate::tune::CpuTune { epp: Some("power".into()), ..Default::default() }));
        a.execute(&c.plan(&crate::tune::CpuTune { pstate_mode: Some("guided".into()), ..Default::default() }));
        assert_eq!(std::fs::read_to_string(&epp).unwrap(), "balance_performance");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// On a machine started with `nosmt` the second threads come online when
    /// a profile turns SMT on: what they start with is their stock, which
    /// the next profile without a clock limit puts back.
    #[test]
    fn a_thread_that_came_online_gets_its_stock_clock_back() {
        use std::sync::atomic::{AtomicBool, Ordering};
        let dir = std::env::temp_dir().join(format!("oc-smt-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let cpu = dir.join("sys/devices/system/cpu");
        let smt = cpu.join("smt/control");
        let max = |n: u32| cpu.join(format!("cpu{n}/cpufreq/scaling_max_freq"));
        std::fs::create_dir_all(cpu.join("smt")).unwrap();
        std::fs::create_dir_all(max(0).parent().unwrap()).unwrap();
        for (p, v) in [(&cpu.join("possible"), "0-1"), (&smt, "off"), (&max(0), "5000000")] {
            std::fs::write(p, v).unwrap();
        }
        let over = AtomicBool::new(false);
        std::thread::scope(|s| {
            s.spawn(|| {
                while !over.load(Ordering::Relaxed) {
                    if !max(1).exists() && std::fs::read_to_string(&smt).unwrap() == "on" {
                        std::fs::create_dir_all(max(1).parent().unwrap()).unwrap();
                        std::fs::write(max(1), "5000000").unwrap();
                    }
                    std::thread::sleep(std::time::Duration::from_micros(500));
                }
            });
            let sys = Sys::new(&dir);
            let c = crate::cpu::Cpu::detect(&sys);
            let mut a = Applier::load(&sys, dir.join("orig.json"));
            let mut run = |max_mhz| {
                a.execute(&c.plan(&crate::tune::CpuTune { smt: Some(true), max_mhz, ..Default::default() }));
                [0, 1].map(|n| std::fs::read_to_string(max(n)).unwrap_or_default())
            };
            let got = [run(Some(3000)), run(None)];
            over.store(true, Ordering::Relaxed);
            assert_eq!(got, [["3000000"; 2], ["5000000"; 2]]);
        });
        let _ = std::fs::remove_dir_all(&dir);
    }
}
