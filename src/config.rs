//! Persistent configuration: /var/lib/omarchy-oc/config.json.

use crate::tune::{Tune, builtins};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Rule {
    /// "process:<glob>" matches a process name or executable basename
    /// (case-insensitive, `*` and `?` wildcards); "steam-game" matches any
    /// running Steam game; "gamemode" matches any process run with
    /// gamemoderun / libgamemode.
    pub matcher: String,
    pub profile: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(default)]
pub struct Watchdog {
    pub enabled: bool,
    pub cpu_max_c: f64,
    pub gpu_max_c: f64,
    /// The GPU's VRAM (GDDR6) temperature trip. A config stored before
    /// this existed gets the default (serde's struct default), unrewritten.
    pub vram_max_c: f64,
    pub seconds: u32,
    /// Revert to `fallback` when the kernel reports a machine check or GPU
    /// hang while a risky profile is active.
    pub on_errors: bool,
    pub fallback: String,
    /// The last time the watchdog stepped in (kept across restarts).
    pub last_trip: Option<Trip>,
}

impl Default for Watchdog {
    /// The CPU trip sits ABOVE the firmware temp limit (95 °C on the
    /// 8500G): Zen 4 holds itself at that limit under any sustained
    /// all-core load, so a trip at the limit would revert every overclock
    /// mid-load. Above it, the trip fires only when the limit stops
    /// holding (a raised limit, a failing cooler), which is the case the
    /// watchdog exists for. A stored config keeps its own values.
    ///
    /// The VRAM trip sits at 95 °C, at the top of the range GDDR6 is rated
    /// to run in for long: the Arc's memory reads 60-90 °C under load, so
    /// it fires only for a cooling fault or a memory overclock that cooks.
    fn default() -> Self {
        Watchdog { enabled: true, cpu_max_c: 98.0, gpu_max_c: 100.0, vram_max_c: 95.0, seconds: 5, on_errors: true, fallback: "stock".into(), last_trip: None }
    }
}

/// The upper ends of the Keep/Revert window and of the watchdog's limits:
/// what the socket accepts, and what [`Config::load`] holds a hand-edited
/// file to, so that a typo there cannot switch either off.
pub const CONFIRM_SECONDS_MAX: u32 = 300;
pub const CPU_TRIP_MAX_C: f64 = 105.0;
/// The GPU's core and its VRAM.
pub const GPU_TRIP_MAX_C: f64 = 110.0;
pub const TRIP_SECONDS_MAX: u32 = 120;

/// One watchdog intervention.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(default)]
pub struct Trip {
    pub time: f64,
    /// "cpu_temp" | "gpu_temp" | "vram_temp" | "mce" | "gpu_hang".
    pub reason: String,
    /// The temperature (°C) for a heat trip; the number of new kernel
    /// errors since the profile was applied for an error trip.
    pub value: f64,
    /// Profile it switched from, and to.
    pub from: String,
    pub to: String,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(default)]
pub struct MetricsCfg {
    pub http: bool,
    pub listen: String,
}

impl Default for MetricsCfg {
    fn default() -> Self {
        MetricsCfg { http: false, listen: "127.0.0.1:9877".into() }
    }
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct TestResult {
    /// "cpu" (all cores), "cpu-per-core" (all cores, then each core
    /// alone), "gpu" or "mem". Absent in results recorded before this
    /// existed.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub kind: String,
    pub time: f64,
    pub seconds: f64,
    pub passed: bool,
    pub errors: u64,
    pub detail: String,
    /// Sensor peaks over the run, from the 1 Hz history. Absent in results
    /// recorded before this existed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peaks: Option<TestPeaks>,
}

/// What the hardware did during a stability test. A CPU run fills the
/// `cpu_*` fields, a GPU run the `gpu_*` ones; a series with no samples in
/// the window is left out.
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default)]
pub struct TestPeaks {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_temp: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_mhz_avg: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_mhz_min: Option<f64>,
    /// The history series `cpu_mhz_avg` / `cpu_mhz_min` come from:
    /// "cpu_mhz" (mean over all threads) for an all-core run, "cpu_mhz_max"
    /// (fastest thread) for a per-core run, where one core works and the
    /// rest idle. Absent in results recorded before this existed.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu_mhz_series: Option<String>,
    /// Per-core run: each tested core's own clock while it ran alone.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub cores: Vec<CorePeak>,
    /// All-core run on a hybrid CPU: each core tier's ("fast" / "dense")
    /// own clock over the load, so the all-thread mean above is not the only
    /// figure for a part whose tiers boost differently. Absent on a uniform
    /// CPU, a per-core run, and results recorded before this existed.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub tiers: BTreeMap<String, TierPeak>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_temp: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_w: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpu_mhz_avg: Option<f64>,
    /// Samples the figures come from.
    pub samples: usize,
}

/// One core tier's clock over an all-core test: the mean and lowest MHz
/// over every sample of every thread in the tier.
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default)]
pub struct TierPeak {
    pub mhz_avg: f64,
    pub mhz_min: f64,
}

/// One core's clock during its phase of a per-core test.
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq)]
#[serde(default)]
pub struct CorePeak {
    pub core: u32,
    /// The logical CPU that ran the load.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cpu: Option<u32>,
    pub mhz_avg: f64,
    pub mhz_min: f64,
    pub samples: usize,
}

#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(default)]
pub struct Stability {
    /// Tune fingerprint these results belong to.
    pub fingerprint: String,
    /// User kept the settings through the confirm window.
    pub confirmed: bool,
    pub cpu: Option<TestResult>,
    pub gpu: Option<TestResult>,
    /// Memory test (memtest.rs) on this profile.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mem: Option<TestResult>,
    /// The newest per-core CPU run on these settings. `cpu` holds the
    /// newest CPU run of either kind; this one stays when an all-core run
    /// follows, so a profile that sets Curve Optimizer keeps the proof
    /// that each core held its offset alone.
    pub cpu_per_core: Option<TestResult>,
    /// Boots that ended in a crash with this profile applied.
    pub crashes: u32,
}

/// The last memory test on any profile, with the speed the DIMMs ran at,
/// the modules and the timings it ran on: the memory's own verdict
/// (BIOS-set speed and timings, not a profile's), valid while all three
/// are unchanged, and a pass only when it covered most of the memory
/// ([`crate::memtest::verdict`], status `mem.verdict`).
#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(default)]
pub struct MemTestRecord {
    #[serde(flatten)]
    pub result: TestResult,
    pub profile: String,
    /// Configured DIMM speed at the time (SMBIOS), MT/s; None when unread.
    pub mts: Option<u32>,
    /// The fitted modules' part numbers then ([`crate::mem::Mem::part_numbers`]);
    /// empty when unread (and in records made before they were kept).
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub parts: Vec<String>,
    /// The buffer the test covered, MiB, when known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mib: Option<u64>,
    /// The memory the OS saw then (MemTotal), MiB, when known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total_mib: Option<u64>,
    /// The decoded timings then ([`crate::memtest::TimingKey`]); None when
    /// unread (and in records made before they were kept).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub timings: Option<crate::memtest::TimingKey>,
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(default)]
pub struct Config {
    pub version: u32,
    /// Profile the user picked.
    pub base: String,
    pub boot_apply: bool,
    pub auto_switch: bool,
    pub rules: Vec<Rule>,
    /// User profiles. Built-in names cannot be stored here.
    pub profiles: BTreeMap<String, Tune>,
    pub confirm_seconds: u32,
    pub watchdog: Watchdog,
    pub metrics: MetricsCfg,
    pub stability: BTreeMap<String, Stability>,
    /// The last recorded memory test.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mem_test: Option<MemTestRecord>,
}

impl Default for Config {
    fn default() -> Self {
        let mut profiles = BTreeMap::new();
        profiles.insert("custom".to_string(), Tune::default());
        Config {
            version: 1,
            base: "stock".into(),
            boot_apply: true,
            auto_switch: false,
            rules: Vec::new(),
            profiles,
            confirm_seconds: 20,
            watchdog: Watchdog::default(),
            metrics: MetricsCfg::default(),
            stability: BTreeMap::new(),
            mem_test: None,
        }
    }
}

impl Config {
    /// The saved config, or the defaults. A config that cannot be read or
    /// does not parse is moved aside to `<name>.bad-<unix time>` first, so
    /// the next save cannot overwrite the user's profiles for good.
    pub fn load(path: &Path) -> Config {
        let read = std::fs::read(path).and_then(|b| Ok(serde_json::from_slice(&b)?));
        let mut c: Config = read.unwrap_or_else(|e| {
            if e.kind() != std::io::ErrorKind::NotFound {
                let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
                let name = path.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
                let bad = path.with_file_name(format!("{name}.bad-{secs}"));
                match std::fs::rename(path, &bad) {
                    Ok(()) => eprintln!("omarchy-ocd: {}: {e}; moved it to {} and started from defaults", path.display(), bad.display()),
                    Err(re) => eprintln!("omarchy-ocd: {}: {e}; could not move it aside ({re}); using defaults", path.display()),
                }
            }
            Config::default()
        });
        let b = builtins();
        c.profiles.retain(|k, _| !b.contains_key(k));
        if !c.profile_exists(&c.base) {
            c.base = "stock".into();
        }
        c.confirm_seconds = c.confirm_seconds.min(CONFIRM_SECONDS_MAX);
        let w = &mut c.watchdog;
        w.cpu_max_c = w.cpu_max_c.min(CPU_TRIP_MAX_C);
        w.gpu_max_c = w.gpu_max_c.min(GPU_TRIP_MAX_C);
        w.vram_max_c = w.vram_max_c.min(GPU_TRIP_MAX_C);
        w.seconds = w.seconds.min(TRIP_SECONDS_MAX);
        c
    }

    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        let data = serde_json::to_vec_pretty(self).map_err(std::io::Error::other)?;
        crate::util::write_atomic(path, &data, 0o644)
    }

    pub fn profile(&self, name: &str) -> Option<Tune> {
        builtins().remove(name).or_else(|| self.profiles.get(name).cloned())
    }

    pub fn profile_exists(&self, name: &str) -> bool {
        self.profile(name).is_some()
    }

    pub fn is_builtin(name: &str) -> bool {
        builtins().contains_key(name)
    }

    /// All profile names: built-ins in their order, then user ones.
    pub fn names(&self) -> Vec<String> {
        let mut v: Vec<String> = crate::tune::BUILTIN_ORDER.iter().map(|s| s.to_string()).collect();
        v.extend(self.profiles.keys().cloned());
        v
    }

    /// Stability record that still matches the profile's current settings.
    pub fn stable(&self, name: &str, t: &Tune) -> Option<&Stability> {
        self.stability.get(name).filter(|s| s.fingerprint == t.fingerprint())
    }

    pub fn stability_mut(&mut self, name: &str, t: &Tune) -> &mut Stability {
        let fp = t.fingerprint();
        let e = self.stability.entry(name.to_string()).or_default();
        if e.fingerprint != fp {
            *e = Stability { fingerprint: fp, ..Default::default() };
        }
        e
    }
}

pub fn valid_name(n: &str) -> bool {
    !n.is_empty() && n.len() <= 32 && n.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// Glob with `*` and `?`, case-insensitive.
pub fn glob(pat: &str, s: &str) -> bool {
    let p: Vec<char> = pat.to_lowercase().chars().collect();
    let s: Vec<char> = s.to_lowercase().chars().collect();
    let (mut pi, mut si, mut star, mut mark) = (0, 0, None, 0);
    while si < s.len() {
        if pi < p.len() && (p[pi] == '?' || p[pi] == s[si]) {
            pi += 1;
            si += 1;
        } else if pi < p.len() && p[pi] == '*' {
            star = Some(pi);
            mark = si;
            pi += 1;
        } else if let Some(st) = star {
            pi = st + 1;
            mark += 1;
            si = mark;
        } else {
            return false;
        }
    }
    while pi < p.len() && p[pi] == '*' {
        pi += 1;
    }
    pi == p.len()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn globbing() {
        assert!(glob("cyberpunk*", "Cyberpunk2077.exe"));
        assert!(glob("*.exe", "witcher3.exe"));
        assert!(glob("blender", "blender"));
        assert!(!glob("blender", "blender-bin"));
        assert!(glob("b?ender", "blender"));
    }

    #[test]
    fn builtins_not_stored() {
        let mut c = Config::default();
        c.profiles.insert("max".into(), Tune::default());
        let dir = std::env::temp_dir().join(format!("oc-cfg-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("c.json");
        c.save(&p).unwrap();
        let d = Config::load(&p);
        assert!(!d.profiles.contains_key("max"));
        assert_eq!(d.profile("max").unwrap().smu.fast_w, Some(120), "the built-in, not the stored copy");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn corrupt_config_is_moved_aside() {
        let dir = std::env::temp_dir().join(format!("oc-cfg-bad-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("config.json");
        let junk = b"{\"version\": 1, \"base\": \"my-oc\", \"profiles\": {\"my-oc\": {\"smu\": {\"co_all\": -1";
        std::fs::write(&p, junk).unwrap();
        let c = Config::load(&p);
        assert_eq!(c.base, "stock", "defaults");
        assert!(c.profiles.contains_key("custom"), "defaults");
        assert!(!p.exists(), "the bad file is not left where the next save would overwrite it");
        let bad: Vec<_> = std::fs::read_dir(&dir)
            .unwrap()
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().starts_with("config.json.bad-"))
            .collect();
        assert_eq!(bad.len(), 1, "{bad:?}");
        let stamp = bad[0].file_name().to_string_lossy()["config.json.bad-".len()..].to_string();
        assert!(!stamp.is_empty() && stamp.bytes().all(|b| b.is_ascii_digit()), "{stamp}");
        assert_eq!(std::fs::read(bad[0].path()).unwrap(), junk, "original bytes kept");
        // Nor one that cannot be read (here: a link to itself).
        let u = dir.join("unread.json");
        std::os::unix::fs::symlink(&u, &u).unwrap();
        assert_eq!(Config::load(&u).base, "stock");
        assert!(u.symlink_metadata().is_err(), "moved aside too");
        // A missing config is simply the defaults, nothing moved.
        let q = dir.join("none.json");
        assert_eq!(Config::load(&q).base, "stock");
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 2);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn watchdog_default_trips_above_the_firmware_limit() {
        let w = Watchdog::default();
        assert_eq!((w.cpu_max_c, w.seconds), (98.0, 5), "above the 95 °C limit the CPU holds under load");
    }

    /// A config file with the given watchdog trip, loaded; returns what
    /// `load` gave and what the file holds afterwards.
    fn load_watchdog(tag: &str, cpu_max_c: &str, seconds: u32) -> ((f64, u32), (f64, u32), bool) {
        let dir = std::env::temp_dir().join(format!("oc-cfg-wd-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("config.json");
        let before = format!(r#"{{"version":1,"base":"stock","watchdog":{{"enabled":true,"cpu_max_c":{cpu_max_c},"gpu_max_c":100,"seconds":{seconds},"on_errors":true,"fallback":"stock"}}}}"#);
        std::fs::write(&p, &before).unwrap();
        let c = Config::load(&p);
        let after = std::fs::read_to_string(&p).unwrap();
        let stored: Config = serde_json::from_str(&after).unwrap();
        let _ = std::fs::remove_dir_all(&dir);
        ((c.watchdog.cpu_max_c, c.watchdog.seconds), (stored.watchdog.cpu_max_c, stored.watchdog.seconds), after != before)
    }

    #[test]
    fn stored_watchdog_without_vram_trip_is_not_rewritten() {
        // Stored before the VRAM trip existed: loading fills in the default
        // in memory and leaves the file as it was.
        let dir = std::env::temp_dir().join(format!("oc-cfg-wd-vram-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("config.json");
        let before = r#"{"version":1,"base":"stock","watchdog":{"enabled":true,"cpu_max_c":98,"gpu_max_c":100,"seconds":5,"on_errors":true,"fallback":"stock"}}"#;
        std::fs::write(&p, before).unwrap();
        let c = Config::load(&p);
        assert_eq!(c.watchdog.vram_max_c, 95.0);
        assert_eq!(std::fs::read_to_string(&p).unwrap(), before);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn custom_watchdog_trip_is_left_alone() {
        let (loaded, stored, rewritten) = load_watchdog("custom", "97", 10);
        assert_eq!(loaded, (97.0, 10));
        assert_eq!(stored, (97.0, 10));
        assert!(!rewritten, "the file is not touched");
        // One of the pair matching the old default is not the old default.
        assert_eq!(load_watchdog("half", "98", 10).0, (98.0, 10));
        assert_eq!(load_watchdog("other", "90", 5).0, (90.0, 5));
    }

    #[test]
    fn stored_watchdog_trips_are_never_rewritten() {
        for (tag, c, secs) in [("old", "98.0", 5), ("tjmax", "95.0", 30)] {
            let (loaded, stored, rewritten) = load_watchdog(tag, c, secs);
            let want = (c.parse::<f64>().unwrap(), secs);
            assert_eq!((loaded, stored, rewritten), (want, want, false), "{tag}");
        }
    }

    #[test]
    fn mem_test_record_round_trips() {
        let mut c = Config::default();
        assert!(serde_json::to_value(&c).unwrap().get("mem_test").is_none());
        let r = TestResult { time: 5.0, seconds: 1800.0, passed: true, errors: 0, detail: "5131 MiB".into(), peaks: None, kind: "mem".into() };
        c.mem_test = Some(MemTestRecord {
            result: r.clone(),
            profile: "custom".into(),
            mts: Some(6400),
            parts: vec!["KF560C36-32".into(), "KF560C36-32".into()],
            mib: Some(5131),
            total_mib: Some(15591),
            timings: Some(crate::memtest::TimingKey { cl: Some(40), cmd_rate: Some("1T".into()), ..Default::default() }),
        });
        c.stability_mut("custom", &Tune::default()).mem = Some(r);
        let v = serde_json::to_value(&c).unwrap();
        // Flat: the result's fields beside the profile, speed, modules and coverage.
        assert_eq!(v["mem_test"]["passed"], true);
        assert_eq!(v["mem_test"]["mts"], 6400);
        assert_eq!(v["mem_test"]["parts"][1], "KF560C36-32");
        assert_eq!(v["mem_test"]["mib"], 5131);
        assert_eq!(v["mem_test"]["total_mib"], 15591);
        assert_eq!(v["mem_test"]["timings"]["cl"], 40);
        assert_eq!(v["mem_test"]["timings"]["cmd_rate"], "1T");
        let d: Config = serde_json::from_value(v).unwrap();
        let m = d.mem_test.unwrap();
        assert_eq!(m.result.seconds, 1800.0);
        assert_eq!(m.parts.len(), 2);
        assert!(d.stability["custom"].mem.as_ref().unwrap().passed);
        // A record from before the modules and coverage were kept still loads.
        let old: MemTestRecord = serde_json::from_value(serde_json::json!({"passed": true, "seconds": 60.0, "time": 1.0, "errors": 0, "detail": "", "profile": "x", "mts": 6000})).unwrap();
        assert!(old.parts.is_empty());
        assert_eq!((old.mib, old.total_mib), (None, None));
        assert_eq!(old.timings, None);
    }

    #[test]
    fn old_config_without_new_fields_loads() {
        let old = br#"{"version":1,"base":"stock","watchdog":{"enabled":true,"cpu_max_c":95,"gpu_max_c":100,"seconds":30,"on_errors":true,"fallback":"stock"},
            "stability":{"custom":{"fingerprint":"x","confirmed":true,"cpu":{"time":1.0,"seconds":120.0,"passed":true,"errors":0,"detail":"avx2"},"crashes":1}}}"#;
        let c: Config = serde_json::from_slice(old).unwrap();
        assert_eq!(c.watchdog.last_trip, None);
        assert_eq!(c.watchdog.cpu_max_c, 95.0);
        let r = c.stability["custom"].cpu.as_ref().unwrap();
        assert!(r.passed && r.peaks.is_none());
        assert!(r.kind.is_empty() && c.stability["custom"].cpu_per_core.is_none(), "no kind, no per-core record");
        assert_eq!(c.watchdog.vram_max_c, 95.0, "a watchdog stored without the VRAM trip gets the default");
        // A result without peaks (or kind) writes no such key.
        let v = serde_json::to_value(r).unwrap();
        assert!(v.get("peaks").is_none() && v.get("kind").is_none(), "{v}");
    }

    #[test]
    fn last_trip_round_trips() {
        let dir = std::env::temp_dir().join(format!("oc-cfg-trip-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join("c.json");
        let mut c = Config::default();
        let trip = Trip { time: 1700000000.5, reason: "cpu_temp".into(), value: 99.0, from: "max".into(), to: "stock".into() };
        c.watchdog.last_trip = Some(trip.clone());
        let peaks = TestPeaks {
            cpu_temp: Some(91.5),
            cpu_mhz_avg: Some(4800.0),
            cpu_mhz_series: Some("cpu_mhz_max".into()),
            cores: vec![CorePeak { core: 3, cpu: Some(3), mhz_avg: 5600.0, mhz_min: 5550.0, samples: 8 }],
            samples: 3,
            ..Default::default()
        };
        c.stability_mut("custom", &Tune::default()).cpu =
            Some(TestResult { kind: "cpu-per-core".into(), time: 1.0, seconds: 3.0, passed: true, errors: 0, detail: String::new(), peaks: Some(peaks.clone()) });
        c.save(&p).unwrap();
        let d = Config::load(&p);
        assert_eq!(d.watchdog.last_trip, Some(trip));
        assert_eq!(d.stability["custom"].cpu.as_ref().unwrap().peaks, Some(peaks));
        let v = serde_json::to_value(&d.watchdog).unwrap();
        assert_eq!(v["last_trip"]["reason"], "cpu_temp");
        assert!(v["last_trip"]["value"].is_number());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn stability_resets_on_change() {
        let mut c = Config::default();
        let mut t = Tune::default();
        c.stability_mut("custom", &t).confirmed = true;
        assert!(c.stable("custom", &t).is_some_and(|s| s.confirmed));
        t.smu.co_all = Some(-5);
        assert!(c.stable("custom", &t).is_none());
        assert!(!c.stability_mut("custom", &t).confirmed);
    }
}
