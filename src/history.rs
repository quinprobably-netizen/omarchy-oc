//! In-memory history of the key metrics (1 h at 1 Hz) for the charts and
//! CSV export.

use serde_json::{Value, json};
use std::collections::VecDeque;

pub const SERIES: [&str; 17] = [
    "cpu_mhz", "cpu_mhz_max", "cpu_util", "cpu_temp", "cpu_w", "ppt_w", "gpu_mhz", "gpu_temp", "gpu_vram_temp", "gpu_w", "gpu_busy",
    "gpu_fan", "mem_used_pct", "fan_cpu", "vram_used_pct", "cpu_mhz_fast", "cpu_mhz_dense",
];

/// Series [`History::tail`] leaves out when the window holds no value, so
/// the panel can tell "this daemon has no such series here" (the per-tier
/// clocks on a CPU with a single core type) from a gap. The CSV keeps
/// every column.
pub const SPARSE: [&str; 2] = ["cpu_mhz_fast", "cpu_mhz_dense"];

/// Max, min and mean of one series over a window.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Stats {
    pub max: f64,
    pub min: f64,
    pub avg: f64,
    /// Samples with a value.
    pub n: usize,
}

pub struct History {
    cap: usize,
    rows: VecDeque<(f64, [Option<f32>; SERIES.len()])>,
}

impl History {
    pub fn new(cap: usize) -> History {
        History { cap, rows: VecDeque::with_capacity(cap) }
    }

    pub fn push(&mut self, t: f64, vals: [Option<f64>; SERIES.len()]) {
        if self.rows.len() == self.cap {
            self.rows.pop_front();
        }
        self.rows.push_back((t, vals.map(|v| v.map(|x| x as f32))));
    }

    pub fn len(&self) -> usize {
        self.rows.len()
    }

    pub fn is_empty(&self) -> bool {
        self.rows.is_empty()
    }

    /// Stats of series `name` over the samples taken at or after `from`
    /// (gaps skipped); None when the window holds no value.
    pub fn stats(&self, name: &str, from: f64) -> Option<Stats> {
        self.stats_between(name, from, f64::INFINITY)
    }

    /// Stats of series `name` over the samples taken in `from..=until`.
    pub fn stats_between(&self, name: &str, from: f64, until: f64) -> Option<Stats> {
        let i = SERIES.iter().position(|s| *s == name)?;
        let (mut max, mut min, mut sum, mut n) = (f64::MIN, f64::MAX, 0.0, 0usize);
        // Newest first: stop at the window's start.
        for (t, vals) in self.rows.iter().rev() {
            if *t > until {
                continue;
            }
            if *t < from {
                break;
            }
            if let Some(v) = vals[i] {
                let v = v as f64;
                max = max.max(v);
                min = min.min(v);
                sum += v;
                n += 1;
            }
        }
        (n > 0).then(|| Stats { max, min, avg: sum / n as f64, n })
    }

    /// Time of the first sample at or after `from` whose `name` value passes
    /// `pred`.
    pub fn first_where(&self, name: &str, from: f64, pred: impl Fn(f64) -> bool) -> Option<f64> {
        let i = SERIES.iter().position(|s| *s == name)?;
        self.rows.iter().filter(|(t, _)| *t >= from).find(|(_, v)| v[i].is_some_and(|x| pred(x as f64))).map(|(t, _)| *t)
    }

    /// The last `n` samples as {"t": [...], "series": {name: [...]}}; a
    /// [`SPARSE`] series without a value in them is left out.
    pub fn tail(&self, n: usize) -> Value {
        let start = self.rows.len().saturating_sub(n);
        let rows: Vec<_> = self.rows.iter().skip(start).collect();
        let t: Vec<f64> = rows.iter().map(|r| (r.0 * 10.0).round() / 10.0).collect();
        let mut series = serde_json::Map::new();
        for (i, name) in SERIES.iter().enumerate() {
            if SPARSE.contains(name) && rows.iter().all(|r| r.1[i].is_none()) {
                continue;
            }
            let v: Vec<Value> = rows.iter().map(|r| r.1[i].map(|x| json!((x as f64 * 10.0).round() / 10.0)).unwrap_or(Value::Null)).collect();
            series.insert(name.to_string(), Value::Array(v));
        }
        json!({"t": t, "series": series})
    }

    pub fn csv(&self, seconds: Option<f64>) -> String {
        let cutoff = seconds.and_then(|s| self.rows.back().map(|r| r.0 - s)).unwrap_or(f64::MIN);
        let mut out = String::from("time");
        for s in SERIES {
            out.push(',');
            out.push_str(s);
        }
        out.push('\n');
        for (t, vals) in self.rows.iter().filter(|r| r.0 >= cutoff) {
            out.push_str(&format!("{t:.1}"));
            for v in vals {
                out.push(',');
                if let Some(x) = v {
                    out.push_str(&format!("{x}"));
                }
            }
            out.push('\n');
        }
        out
    }
}

/// Status `peaks` keys and the history series each one follows.
pub const PEAKS: [(&str, &str); 7] = [
    ("cpu_temp", "cpu_temp"),
    ("cpu_mhz_max", "cpu_mhz_max"),
    ("cpu_w", "cpu_w"),
    ("gpu_temp", "gpu_temp"),
    ("gpu_w", "gpu_w"),
    ("gpu_mhz", "gpu_mhz"),
    ("fan_cpu_rpm", "fan_cpu"),
];

/// Highest value of each [`PEAKS`] series since the daemon started, with
/// the time it was seen.
pub struct SessionPeaks {
    pub since: f64,
    best: [Option<(f64, f64)>; PEAKS.len()],
    idx: [usize; PEAKS.len()],
}

impl SessionPeaks {
    pub fn new(since: f64) -> SessionPeaks {
        let idx = PEAKS.map(|(_, s)| SERIES.iter().position(|x| *x == s).expect("a peak follows a history series"));
        SessionPeaks { since, best: [None; PEAKS.len()], idx }
    }

    /// One sample row (the [`SERIES`] order) taken at `t`. Only a strictly
    /// higher value moves a peak, so its time is when it was first reached.
    pub fn update(&mut self, t: f64, vals: &[Option<f64>; SERIES.len()]) {
        for (k, i) in self.idx.iter().enumerate() {
            if let Some(v) = vals[*i].filter(|v| v.is_finite())
                && self.best[k].is_none_or(|(b, _)| v > b)
            {
                self.best[k] = Some((v, t));
            }
        }
    }

    /// {"since": t, name: {"value", "time"} | null, ...}
    pub fn json(&self) -> Value {
        let mut m = serde_json::Map::new();
        m.insert("since".into(), json!((self.since * 10.0).round() / 10.0));
        for (k, (name, _)) in PEAKS.iter().enumerate() {
            let v = self.best[k]
                .map(|(v, t)| json!({"value": (v * 10.0).round() / 10.0, "time": (t * 10.0).round() / 10.0}))
                .unwrap_or(Value::Null);
            m.insert(name.to_string(), v);
        }
        Value::Object(m)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ring() {
        let mut h = History::new(3);
        for i in 0..5 {
            let mut v = [None; SERIES.len()];
            v[0] = Some(i as f64);
            h.push(i as f64, v);
        }
        assert_eq!(h.len(), 3);
        let t = h.tail(2);
        assert_eq!(t["t"], json!([3.0, 4.0]));
        assert_eq!(t["series"]["cpu_mhz"], json!([3.0, 4.0]));
        let csv = h.csv(None);
        assert!(csv.starts_with("time,cpu_mhz,"));
        assert_eq!(csv.lines().count(), 4);
    }

    #[test]
    fn tail_rounds_to_one_decimal() {
        let mut h = History::new(2);
        let mut v = [None; SERIES.len()];
        v[0] = Some(4512.3);
        v[3] = Some(45.26);
        h.push(7.0, v);
        let t = h.tail(1).to_string();
        assert!(t.contains("\"cpu_mhz\":[4512.3]") && t.contains("\"cpu_temp\":[45.3]"), "{t}");
    }

    #[test]
    fn tier_clock_series() {
        let col = |n: &str| SERIES.iter().position(|s| *s == n).unwrap();
        let mut h = History::new(10);
        // A CPU with one core type: no tier clocks, so no tier series (the
        // panel falls back to its own recording); the CSV keeps the columns.
        for i in 0..3 {
            let mut v = [None; SERIES.len()];
            v[col("cpu_mhz")] = Some(3000.0);
            h.push(i as f64, v);
        }
        let t = h.tail(3);
        assert!(t["series"].get("cpu_mhz_fast").is_none() && t["series"].get("cpu_mhz_dense").is_none(), "{t}");
        assert_eq!(t["series"]["gpu_temp"], json!([null, null, null]), "only the sparse series are left out");
        assert!(h.csv(None).lines().next().unwrap().ends_with(",cpu_mhz_fast,cpu_mhz_dense"));
        // A hybrid CPU: both series, a gap where a tick had no clock.
        for (i, f) in [(3, Some(5087.0)), (4, None), (5, Some(5101.0))] {
            let mut v = [None; SERIES.len()];
            v[col("cpu_mhz_fast")] = f;
            v[col("cpu_mhz_dense")] = f.map(|x| x - 1400.0);
            h.push(i as f64, v);
        }
        let t = h.tail(4);
        assert_eq!(t["series"]["cpu_mhz_fast"], json!([null, 5087.0, null, 5101.0]));
        assert_eq!(t["series"]["cpu_mhz_dense"], json!([null, 3687.0, null, 3701.0]));
        assert!(h.tail(3).to_string().contains("cpu_mhz_fast") && h.tail(1).to_string().contains("cpu_mhz_fast"));
        assert!(!h.tail(0).to_string().contains("cpu_mhz_fast"));
    }

    #[test]
    fn window_stats() {
        let mut h = History::new(100);
        let temp = SERIES.iter().position(|s| *s == "cpu_temp").unwrap();
        // t=0..9; temp = 50 + t, with a gap at t=7.
        for i in 0..10 {
            let mut v = [None; SERIES.len()];
            if i != 7 {
                v[temp] = Some(50.0 + i as f64);
            }
            h.push(i as f64, v);
        }
        let s = h.stats("cpu_temp", 5.0).unwrap();
        // Window 5, 6, 8, 9 (7 is a gap).
        assert_eq!(s.n, 4);
        assert_eq!(s.max, 59.0);
        assert_eq!(s.min, 55.0);
        assert!((s.avg - (55.0 + 56.0 + 58.0 + 59.0) / 4.0).abs() < 1e-9);
        assert_eq!(h.stats("cpu_temp", f64::MIN).unwrap().n, 9);
        // A window after the last sample, an empty series, an unknown name.
        assert_eq!(h.stats("cpu_temp", 10.0), None);
        assert_eq!(h.stats("gpu_temp", 0.0), None);
        assert_eq!(h.stats("nope", 0.0), None);
        // A bounded window: 3..=5.
        let s = h.stats_between("cpu_temp", 3.0, 5.0).unwrap();
        assert_eq!((s.n, s.min, s.max), (3, 53.0, 55.0));
        assert_eq!(h.first_where("cpu_temp", 2.5, |v| v >= 57.0), Some(8.0));
        assert_eq!(h.first_where("cpu_temp", 0.0, |v| v > 100.0), None);
    }

    #[test]
    fn session_peaks() {
        let col = |n: &str| SERIES.iter().position(|s| *s == n).unwrap();
        let mut p = SessionPeaks::new(100.0);
        let j = p.json();
        assert_eq!(j["since"], json!(100.0));
        assert_eq!(j["cpu_temp"], Value::Null);
        assert_eq!(j["fan_cpu_rpm"], Value::Null);
        let row = |temp: f64, fan: Option<f64>| {
            let mut v = [None; SERIES.len()];
            v[col("cpu_temp")] = Some(temp);
            v[col("fan_cpu")] = fan;
            v
        };
        p.update(101.0, &row(60.0, Some(900.0)));
        p.update(102.0, &row(75.0, None));
        p.update(103.0, &row(75.0, Some(800.0))); // a tie keeps the first time
        p.update(104.0, &row(70.0, Some(f64::NAN)));
        let j = p.json();
        assert_eq!(j["cpu_temp"], json!({"value": 75.0, "time": 102.0}));
        assert_eq!(j["fan_cpu_rpm"], json!({"value": 900.0, "time": 101.0}));
        assert_eq!(j["gpu_w"], Value::Null);
    }
}
