//! Bridge to omarchy-fand (the fan-curve daemon from omarchy-fans): read
//! its status file, select its profile. LACT cannot drive Intel Arc fans;
//! omarchy-fand can, so profiles here carry a fan profile too.

use crate::tune::{FanCurves, FanTune, FanTuning};
use crate::util::Sys;
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::time::Duration;

pub struct Fans {
    sys: Sys,
    pub status: Value,
}

impl Fans {
    pub fn new(sys: &Sys) -> Fans {
        Fans { sys: sys.clone(), status: Value::Null }
    }

    fn run_dir(&self) -> String {
        std::env::var("OMARCHY_FANS_RUN").unwrap_or_else(|_| "/run/omarchy-fans".into())
    }

    pub fn sample(&mut self) {
        let p = self.sys.p(format!("{}/status.json", self.run_dir()));
        self.status = crate::util::live_file(&p).and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or(Value::Null);
    }

    pub fn available(&self) -> bool {
        !self.status.is_null()
    }

    /// The speed of the graphics card's own fan, if omarchy-fand reads it.
    pub fn gpu_rpm(&self) -> Option<u64> {
        self.status["fans"].as_array()?.iter().find(|f| f["kind"] == "gpu")?["rpm"].as_u64()
    }

    /// Compact summary for our own status file.
    pub fn summary(&self) -> Value {
        if self.status.is_null() {
            return json!({"available": false});
        }
        let st = &self.status;
        let fans: Vec<Value> = st["fans"]
            .as_array()
            .map(|a| {
                a.iter()
                    .filter(|f| f["connected"] != json!(false))
                    .map(|f| json!({"id": f["id"], "label": f["label"], "rpm": f["rpm"], "percent": f["percent"], "role": f["role"]}))
                    .collect()
            })
            .unwrap_or_default();
        let profiles: Vec<Value> = st["profiles"].as_array().map(|a| a.iter().map(|p| p["id"].clone()).collect()).unwrap_or_default();
        json!({"available": true, "profile": st["profile"], "mode": st["mode"], "fans": fans, "profiles": profiles, "time": st["time"]})
    }

    /// One request to omarchy-fand's control socket.
    pub fn call(&self, req: &Value) -> Result<Value, String> {
        let sock = self.sys.p(format!("{}/control.sock", self.run_dir()));
        let mut s = UnixStream::connect(&sock).map_err(|e| format!("omarchy-fand: {e}"))?;
        // Calibration replies only when it finishes (~2 min).
        let long = matches!(req["cmd"].as_str(), Some("calibrate" | "retest"));
        let _ = s.set_read_timeout(Some(Duration::from_secs(if long { 300 } else { 10 })));
        s.write_all(format!("{req}\n").as_bytes()).map_err(|e| e.to_string())?;
        let mut line = String::new();
        BufReader::new(s).read_line(&mut line).map_err(|e| e.to_string())?;
        let v: Value = serde_json::from_str(&line).map_err(|_| "omarchy-fand: garbled reply".to_string())?;
        if v["ok"] == json!(true) { Ok(v["result"].clone()) } else { Err(format!("omarchy-fand: {}", v["error"].as_str().unwrap_or("failed"))) }
    }

    /// Whether the fans were handed to the BIOS. Asked for: the status file
    /// can be a second old.
    pub fn with_bios(&self) -> bool {
        self.call(&json!({"cmd": "status"})).is_ok_and(|st| st["mode"] == "auto")
    }

    pub fn set_profile(&self, name: &str) -> Result<(), String> {
        self.call(&json!({"cmd": "profile", "name": name})).map(|_| ())
    }

    /// Puts a profile's fan part on omarchy-fand: its preset, or its own
    /// curves (see [`own_curve_requests`]). Returns what changed, for the
    /// apply report; `None` when the profile leaves the fans alone.
    pub fn apply(&self, ft: &FanTune) -> Result<Option<String>, String> {
        let Some(p) = &ft.profile else { return Ok(None) };
        let Some(curves) = ft.curves.as_ref().filter(|_| ft.runs_own_curves()) else {
            self.set_profile(p)?;
            return Ok(Some(format!("fans={p}")));
        };
        let mut last = Value::Null;
        for req in own_curve_requests(curves) {
            last = self.call(&req)?;
        }
        for req in stale_curve_requests(&last["curves"], curves) {
            self.call(&req)?;
        }
        if let Some(req) = ft.tuning.as_ref().and_then(tuning_request) {
            self.call(&req)?;
        }
        Ok(Some("fans=own curves".into()))
    }
}

/// The `curve` requests that put a profile's own curves into omarchy-fand's
/// custom slot. The first one forks the running preset into the slot (when
/// it is not already on it) and makes it active; each sets one curve.
pub fn own_curve_requests(curves: &FanCurves) -> Vec<Value> {
    let mut out = Vec::new();
    for (role, by_sensor) in curves {
        for (sensor, points) in by_sensor {
            out.push(json!({"cmd": "curve", "role": role, "sensor": sensor, "points": points}));
        }
    }
    out
}

/// The `curve-remove` requests for curves the custom slot still holds (from
/// the preset it was forked from, or an earlier set) in a role the profile
/// defines but that the profile does not have. `slot` is the custom slot's
/// curves as omarchy-fand's last `curve` reply gives them. A role the
/// profile leaves out keeps its curves.
pub fn stale_curve_requests(slot: &Value, curves: &FanCurves) -> Vec<Value> {
    let mut out = Vec::new();
    let Some(roles) = slot.as_object() else { return out };
    for (role, sensors) in roles {
        let Some(mine) = curves.get(role) else { continue };
        for sensor in sensors.as_object().map(|o| o.keys().cloned().collect::<Vec<_>>()).unwrap_or_default() {
            if !mine.contains_key(&sensor) {
                out.push(json!({"cmd": "curve-remove", "role": role, "sensor": sensor}));
            }
        }
    }
    out
}

/// The `tuning` request for the custom slot; `None` when nothing is set.
pub fn tuning_request(t: &FanTuning) -> Option<Value> {
    let mut req = json!({"cmd": "tuning"});
    for (k, v) in [("ramp_up", t.ramp_up), ("ramp_down", t.ramp_down), ("hysteresis", t.hysteresis)] {
        if let Some(v) = v {
            req[k] = json!(v);
        }
    }
    (req.as_object().is_some_and(|o| o.len() > 1)).then_some(req)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn curves(v: Value) -> FanCurves {
        serde_json::from_value(v).unwrap()
    }

    #[test]
    fn own_curves_become_one_curve_request_each() {
        let c = curves(json!({"case": {"cpu": [[50, 20], [90, 100]], "gpu": [[60, 0], [85, 100]]}, "cpu": {"cpu": [[40, 10], [80, 100]]}}));
        let reqs = own_curve_requests(&c);
        assert_eq!(reqs.len(), 3);
        assert_eq!(reqs[0], json!({"cmd": "curve", "role": "case", "sensor": "cpu", "points": [[50.0, 20.0], [90.0, 100.0]]}));
        assert!(reqs.iter().all(|r| r["cmd"] == "curve" && r.get("fork").is_none()), "the first one forks the running preset");
    }

    #[test]
    fn stale_curves_in_the_slot_are_removed_only_in_roles_the_profile_defines() {
        let c = curves(json!({"case": {"cpu": [[50, 20], [90, 100]]}, "cpu": {"cpu": [[40, 10], [80, 100]]}}));
        let slot = json!({"case": {"cpu": [], "gpu": []}, "cpu": {"cpu": []}, "gpu": {"gpu": [], "vram": []}});
        assert_eq!(stale_curve_requests(&slot, &c), vec![json!({"cmd": "curve-remove", "role": "case", "sensor": "gpu"})]);
        assert!(stale_curve_requests(&Value::Null, &c).is_empty(), "no reply: nothing to remove");
    }

    #[test]
    fn tuning_request_carries_only_what_is_set() {
        assert_eq!(tuning_request(&FanTuning::default()), None);
        let t = FanTuning { ramp_up: Some(35.0), ramp_down: None, hysteresis: Some(2.0) };
        assert_eq!(tuning_request(&t), Some(json!({"cmd": "tuning", "ramp_up": 35.0, "hysteresis": 2.0})));
    }
}
