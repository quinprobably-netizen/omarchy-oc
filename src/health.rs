//! Watches the kernel log for the signs of an unstable overclock: machine
//! check exceptions (the Linux face of Windows' WHEA errors), and GPU hangs
//! or engine resets from the xe driver.

use std::io::{BufRead, BufReader};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

#[derive(Default)]
pub struct Health {
    pub mce: AtomicU64,
    pub gpu_hangs: AtomicU64,
    pub last: Mutex<Vec<String>>,
    /// The same lines as `last`, with when they were read and their kind.
    pub events: Mutex<Vec<HealthEvent>>,
}

#[derive(Clone, Debug, serde::Serialize, PartialEq)]
pub struct HealthEvent {
    /// Unix time the daemon read the line (it follows the log live).
    pub time: f64,
    /// "mce" | "gpu".
    pub kind: &'static str,
    pub text: String,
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
    if (l.contains("xe ") || l.contains("xe:") || l.contains("i915")) && (l.contains("gpu hang") || l.contains("timedout job") || l.contains("engine reset") || l.contains("gt reset")) {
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
        match kind {
            "mce" => self.mce.fetch_add(1, Ordering::Relaxed),
            _ => self.gpu_hangs.fetch_add(1, Ordering::Relaxed),
        };
        let text: String = msg.chars().take(200).collect();
        if let Ok(mut v) = self.last.lock() {
            keep_last(&mut v, text.clone());
        }
        if let Ok(mut v) = self.events.lock() {
            keep_last(&mut v, HealthEvent { time: crate::util::round1(t), kind, text });
        }
    }

    pub fn recent_events(&self) -> Vec<HealthEvent> {
        self.events.lock().map(|v| v.clone()).unwrap_or_default()
    }

    pub fn counts(&self) -> (u64, u64) {
        (self.mce.load(Ordering::Relaxed), self.gpu_hangs.load(Ordering::Relaxed))
    }
}

#[cfg(test)]
mod tests {
    use super::{Health, classify};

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
    fn kinds() {
        assert_eq!(classify("mce: [Hardware Error]: Machine check events logged"), Some("mce"));
        assert_eq!(classify("xe 0000:03:00.0: [drm] GT0: Timedout job: seqno=1"), Some("gpu"));
        assert_eq!(classify("xe 0000:03:00.0: [drm] GT0: Engine reset: engine_class=rcs"), Some("gpu"));
        assert_eq!(classify("usb 1-1: new device"), None);
    }
}
