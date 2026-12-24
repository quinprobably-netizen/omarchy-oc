//! The Curve Optimizer search wired into the daemon, against the fake sysfs
//! tree, a fake SMU and a scripted tester: steps through the daemon's own
//! test machinery, the result profile and its record, stop, the guards
//! while it runs, the watchdog, and a crash mid-step.

mod common;

use common::{Fake, FakeSmu, stock_limits};
use omarchy_oc::daemon::Core;
use omarchy_oc::smu::{cmd, co_core_arg};
use serde_json::{Value, json};
use std::fs;
use std::time::{Duration, Instant};

/// A tester that takes its verdict from the first line of `$OUT/plan`
/// (and drops it): `pass`, `fail` (errors blamed on core 1), `wait` (runs
/// until SIGINT), `cut` (someone else stops it), `late` (passes once
/// `$OUT/go` is there), anything else exits 2 without a done line (could
/// not run). Each call's arguments are appended to `$OUT/calls`.
///
/// The trap comes first: bash drops a SIGINT that lands while it waits for
/// a foreground child (the `head`) which itself carries on.
const TESTER: &str = r#"trap 'kill $SLP 2>/dev/null; echo "{\"t\":1,\"done\":true,\"passed\":false,\"errors\":0,\"message\":\"stopped before the end\"}"; exit 0' INT TERM
echo "$@" >> "$OUT/calls"
V=$(head -n 1 "$OUT/plan" 2>/dev/null)
sed -i 1d "$OUT/plan" 2>/dev/null
[ "$V" = late ] && until [ -e "$OUT/go" ]; do sleep 0.02; done
case "$V" in
pass|late)
  echo '{"t":1,"phase":"core 0","blocks":5,"errors":0,"done":false}'
  echo '{"t":2,"phase":"done","blocks":10,"errors":0,"done":true,"passed":true,"isa":"Avx2"}' ;;
fail)
  echo '{"t":2,"phase":"done","blocks":10,"errors":3,"done":true,"passed":false,"message":"computation errors on core 1","cores":[{"core":0,"errors":0},{"core":1,"errors":3}]}'
  exit 1 ;;
wait)
  echo '{"t":0,"phase":"core 0","blocks":1,"errors":0}'
  sleep 30 >/dev/null 2>&1 & SLP=$!
  wait $SLP ;;
cut) kill -TERM $$ ;;
*) exit 2 ;;
esac
"#;

fn setup(name: &str) -> (Fake, Core, FakeSmu) {
    let f = Fake::new(name);
    f.tester("omarchy-oc", TESTER);
    let (c, smu) = core(&f);
    (f, c, smu)
}

/// The daemon (again, after a restart) with a fresh fake SMU.
fn core(f: &Fake) -> (Core, FakeSmu) {
    let mut c = f.core();
    let smu = FakeSmu::with_table(stock_limits());
    c.set_smu(Box::new(smu.clone()), Some(stock_limits()));
    (c, smu)
}

fn plan(f: &Fake, steps: &[&str]) {
    fs::write(f.dir.join("plan"), steps.iter().map(|s| format!("{s}\n")).collect::<String>()).unwrap();
}

fn call(c: &mut Core, v: Value) -> Result<Value, String> {
    c.handle(&v)
}

fn opt(c: &Core) -> Value {
    c.status(1)["optimize"].clone()
}

/// Tick until `done` holds for the status, panicking after 90 s (every step
/// waits for the disk, which can take seconds on a busy machine).
fn tick_until(c: &mut Core, what: &str, done: impl Fn(&Value) -> bool) -> Value {
    let deadline = Instant::now() + Duration::from_secs(90);
    loop {
        c.tick();
        let st = c.status(1);
        if done(&st) {
            return st;
        }
        assert!(Instant::now() < deadline, "no {what} within 90 s; stress = {}, message = {}, optimize = {}", st["stress"], st["message"], st["optimize"]);
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn trials(o: &Value, core: usize) -> Vec<(i64, bool)> {
    o["cores"][core]["trials"].as_array().unwrap().iter().map(|t| (t["offset"].as_i64().unwrap(), t["passed"].as_bool().unwrap())).collect()
}

fn calls(f: &Fake) -> Vec<String> {
    fs::read_to_string(f.dir.join("calls")).unwrap_or_default().lines().map(String::from).collect()
}

const SMALL: &str = r#"{"cmd": "optimize-start", "floor": -10, "step": 5, "seconds": 10, "confirm_seconds": 12, "final_seconds": 30}"#;

fn start(c: &mut Core) -> Value {
    call(c, serde_json::from_str(SMALL).unwrap()).unwrap()
}

#[test]
fn search_finds_candidate_offsets_one_step_back_and_leaves_them_per_core_untested() {
    let (f, mut c, smu) = setup("opt-search");
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    let idle = opt(&c);
    assert_eq!(idle["state"], json!("idle"), "{idle}");
    assert_eq!(idle["available"], json!(true));
    // Default options on 2 cores: 2 × (7 search steps + a confirmation) + the final run.
    assert_eq!(idle["estimate"], json!(2.0 * (7.0 * 125.0 + 305.0) + 605.0), "{idle}");
    // Core 0: 0 ✓ −5 ✓ −10 ✗ → confirm −5 ✓ → candidate 0 (one step back).
    // Core 1: down to the floor, confirm −10 ✓ → candidate −5. Then all
    // cores together at the candidates ✓.
    plan(&f, &["pass", "pass", "fail", "pass", "pass", "pass", "pass", "pass", "pass"]);
    let r = start(&mut c);
    assert_eq!(r["state"], json!("running"), "{r}");
    assert_eq!(r["from"], json!("balanced"));
    let st = tick_until(&mut c, "the end of the search", |st| st["optimize"]["state"] == json!("done") && st["stress"].is_null() && st["active"] == json!("balanced"));
    let o = &st["optimize"];
    assert_eq!(o["result"], json!({"0": 0, "1": -5}), "one step back from the deepest pass: {o}");
    assert_eq!((o["cores"][0]["deepest"].clone(), o["cores"][1]["deepest"].clone()), (json!(-5), json!(-10)));
    assert_eq!(o["options"]["margin"], json!(1));
    assert_eq!(trials(o, 0), [(0, true), (-5, true), (-10, false), (-5, true)]);
    assert_eq!(trials(o, 1), [(0, true), (-5, true), (-10, true), (-10, true)]);
    assert_eq!(o["final"]["attempts"], json!(0));
    assert_eq!(o["eta"], json!(0.0));
    // Each step loaded one core alone; the last one both, at the result.
    let calls = calls(&f);
    assert_eq!(calls.len(), 9, "{calls:?}");
    assert_eq!(calls[0], "stress cpu --json --seconds 0 --per-core --core-seconds 10 --cores 0 --load light");
    assert_eq!(calls[3], "stress cpu --json --seconds 0 --per-core --core-seconds 12 --cores 0 --load light", "the longer confirmation");
    assert_eq!(calls[4], "stress cpu --json --seconds 0 --per-core --core-seconds 10 --cores 1 --load light");
    assert_eq!(calls[8], "stress cpu --json --seconds 30");
    // The result profile: a per-core value for every core, its all-core
    // check recorded as passed by the search; never the base, never kept
    // by itself, and never a per-core pass (the steps were a few minutes,
    // one step deeper).
    let t = &c.cfg.profiles["auto-co"];
    assert_eq!(t.smu.co_all, None);
    assert_eq!(t.smu.co_cores.iter().map(|(k, v)| (*k, *v)).collect::<Vec<_>>(), [(0, 0), (1, -5)]);
    assert_eq!(t.cpu.governor.as_deref(), Some("powersave"), "the rest comes from the pre-job profile (balanced)");
    let p = st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "auto-co").unwrap().clone();
    assert_eq!(p["cpu_test"]["passed"], json!(true), "{p}");
    assert!(p["cpu_test"]["detail"].as_str().unwrap().contains("Curve Optimizer search"), "{p}");
    assert_eq!(p["cpu_test"]["seconds"], json!(18.0), "the load of every step (9 × 2 s), not just the final run's");
    assert_eq!(p["cpu_test"]["kind"], json!("cpu"), "an all-core result, not a per-core one: {p}");
    assert_eq!(p["cpu_per_core_test"], Value::Null, "per-core untested until a per-core test passes on it: {p}");
    assert_eq!(p["confirmed"], json!(false));
    assert_eq!(c.cfg.base, "balanced");
    assert!(!f.dir.join("state/dirty").exists());
    // "Use auto-co": the normal Keep/Revert flow.
    let sent_before = smu.state().sent.len();
    let r = call(&mut c, json!({"cmd": "apply", "profile": "auto-co"})).unwrap();
    assert_eq!(r["pending"], json!(true), "{r}");
    let sent: Vec<(u32, u32)> = smu.state().sent[sent_before..].to_vec();
    assert!(sent.contains(&(cmd::CO_PER_CORE, co_core_arg(0, 0))), "{sent:?}");
    assert!(sent.contains(&(cmd::CO_PER_CORE, co_core_arg(1, -5))), "{sent:?}");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let p = c.status(1)["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "auto-co").unwrap().clone();
    assert_eq!(p["confirmed"], json!(true));
    assert_eq!(p["cpu_test"]["passed"], json!(true), "Keep leaves the search's record: {p}");
}

#[test]
fn crash_mid_step_never_reapplies_that_offset() {
    let (f, mut c, _) = setup("opt-crash");
    plan(&f, &["pass", "wait"]);
    start(&mut c);
    let st = tick_until(&mut c, "the second step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    assert_eq!(st["optimize"]["current"]["core"], json!(0));
    // Saved before the offset went on, and the crash guard is armed.
    let saved: Value = serde_json::from_slice(&fs::read(f.dir.join("state/optimize.json")).unwrap()).unwrap();
    assert_eq!(saved["current"]["offset"], json!(-5), "{saved}");
    assert!(f.dir.join("state/dirty").exists());
    assert_eq!(c.cfg.profiles["auto-co"].smu.co_cores[&0], -5);
    // The machine dies under −5: no shutdown().
    drop(c);
    f.reboot();
    let (mut c, smu) = core(&f);
    assert_eq!(c.active, "stock", "the crash guard boots to stock");
    let o = opt(&c);
    assert_eq!(o["state"], json!("paused"), "{o}");
    assert_eq!(o["current"], Value::Null);
    assert_eq!(trials(&o, 0), [(0, true), (-5, false)]);
    assert_eq!(o["cores"][0]["trials"][1]["crashed"], json!(true));
    assert_eq!(o["cores"][0]["state"], json!("confirm"), "backed off to the last pass");
    assert_eq!(o["cores"][0]["offset"], json!(0));
    let alert = c.status(1)["alert"].as_str().unwrap_or("").to_string();
    assert!(alert.contains("Cut off while core 0 ran at −5"), "{alert}");
    assert_eq!(c.cfg.profiles["auto-co"].smu.co_cores[&0], 0, "the profile keeps only safe values");
    // Paused: nothing is applied until the user resumes.
    for _ in 0..3 {
        c.tick();
    }
    assert_eq!(smu.count(cmd::CO_PER_CORE), 0);
    assert_eq!(c.status(1)["stress"], Value::Null);
    // Resumed: the next step confirms 0; −5 is never applied again.
    plan(&f, &["wait"]);
    call(&mut c, json!({"cmd": "optimize-resume"})).unwrap();
    let st = tick_until(&mut c, "the confirmation", |st| !st["optimize"]["current"].is_null());
    assert_eq!(st["optimize"]["current"]["phase"], json!("confirm"));
    assert_eq!(st["optimize"]["current"]["offset"], json!(0));
    assert!(!smu.state().sent.contains(&(cmd::CO_PER_CORE, co_core_arg(0, -5))));
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    tick_until(&mut c, "the stop", |st| st["stress"].is_null());
}

#[test]
fn a_crash_while_stopping_does_not_bring_the_old_overclock_back() {
    let (f, mut c, _) = setup("opt-stop-crash");
    call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    call(&mut c, json!({"cmd": "boot", "enabled": false})).unwrap();
    plan(&f, &["pass", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    // The machine dies under −5 before the tester is gone, so before "max"
    // was put back: no shutdown().
    drop(c);
    f.reboot();
    let (mut c, smu) = core(&f);
    assert!(c.status(1)["alert"].as_str().unwrap_or("").contains("Started at stock settings"), "{}", c.status(1)["alert"]);
    for _ in 0..3 {
        c.tick();
    }
    assert_eq!(c.active, "stock", "the crash guard's stock stays");
    assert!(smu.state().sent.is_empty(), "nothing goes on by itself: {:x?}", smu.state().sent);
}

#[test]
fn clean_daemon_stop_mid_step_also_counts_against_the_offset() {
    let (f, mut c, _) = setup("opt-restart");
    plan(&f, &["wait"]);
    start(&mut c);
    tick_until(&mut c, "the first step", |st| !st["optimize"]["current"].is_null());
    c.shutdown();
    drop(c);
    let (c, _) = core(&f);
    let o = opt(&c);
    assert_eq!(o["state"], json!("failed"), "core 0 failed at its ceiling (0): {o}");
    assert_eq!(o["cores"][0]["trials"][0]["crashed"], json!(true));
    assert_eq!(c.active, "stock");
}

#[test]
fn a_restart_before_the_first_step_leaves_the_running_profile_alone() {
    let (f, mut c, _) = setup("opt-own");
    call(&mut c, json!({"cmd": "save", "profile": "auto-co", "tune": {"smu": {"co_all": -20}}})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "auto-co"})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    start(&mut c);
    drop(c);
    let (c, _) = core(&f);
    let st = c.status(1);
    let p = st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "auto-co").unwrap();
    assert_eq!((c.active.as_str(), &p["tune"]["smu"]["co_all"], &p["confirmed"]), ("auto-co", &json!(-20), &json!(true)), "{p}");
}

// A reboot in the middle of a search: that the boot profile was refused, or
// what it could not set, was told nowhere.
#[test]
fn the_search_does_not_hide_what_became_of_the_boot_profile() {
    let (f, mut c, _) = setup("opt-boot");
    call(&mut c, json!({"cmd": "save", "profile": "mine", "tune": {"smu": {"co_all": -20}}})).unwrap();
    call(&mut c, json!({"cmd": "base", "profile": "mine"})).unwrap();
    call(&mut c, json!({"cmd": "boot", "enabled": true})).unwrap();
    start(&mut c);
    c.shutdown();
    drop(c);
    f.reboot();
    let st = f.core().status(1);
    let m = st["message"].as_str().unwrap();
    assert!(m.starts_with("\"mine\" has unconfirmed overclock settings"), "{m}");
    assert!(m.ends_with(&format!("; {}", st["optimize"]["message"].as_str().unwrap())), "{m}");
}

#[test]
fn stop_restores_the_pre_job_profile_and_guards_hold_while_running() {
    let (f, mut c, _) = setup("opt-stop");
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    plan(&f, &["pass", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5) && st["active"] == json!("auto-co"));
    let refused = |c: &mut Core, v: Value, word: &str| {
        let e = call(c, v.clone()).unwrap_err();
        assert!(e.contains(word), "{v}: {e}");
    };
    refused(&mut c, json!({"cmd": "apply", "profile": "eco"}), "Curve Optimizer");
    refused(&mut c, json!({"cmd": "edit", "profile": "stock", "changes": {"cpu.epp": "power"}}), "Curve Optimizer");
    refused(&mut c, json!({"cmd": "test-start", "kind": "cpu"}), "Curve Optimizer");
    refused(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"}), "Curve Optimizer");
    refused(&mut c, json!({"cmd": "delete", "profile": "auto-co"}), "Curve Optimizer");
    refused(&mut c, json!({"cmd": "rename", "from": "auto-co", "to": "mine"}), "Curve Optimizer");
    refused(&mut c, serde_json::from_str(SMALL).unwrap(), "already under way");
    // The Test page's Stop stops the search.
    call(&mut c, json!({"cmd": "test-stop"})).unwrap();
    let st = tick_until(&mut c, "the restore", |st| st["stress"].is_null() && st["active"] == json!("performance"));
    assert_eq!(st["optimize"]["state"], json!("stopped"));
    assert_eq!(trials(&st["optimize"], 0), [(0, true)], "a stopped step is not a verdict");
    assert_eq!(c.cfg.profiles["auto-co"].smu.co_cores[&0], 0, "the untested −5 left the profile");
    // The passing 0 step had exactly these settings, but one core loaded
    // alone for a few seconds is no test of the profile.
    let p = st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "auto-co").unwrap().clone();
    assert_eq!((p["cpu_test"].clone(), p["cpu_per_core_test"].clone()), (Value::Null, Value::Null), "{p}");
    assert!(!f.dir.join("state/dirty").exists());
    // Over: everything is allowed again, and a new search can start.
    call(&mut c, json!({"cmd": "apply", "profile": "eco"})).unwrap();
    plan(&f, &["wait"]);
    start(&mut c);
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    tick_until(&mut c, "the second stop", |st| st["stress"].is_null() && st["active"] == json!("eco"));
}

#[test]
fn automation_cannot_be_switched_off_under_a_step() {
    let (f, mut c, smu) = setup("opt-auto-off");
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    common::w(&f.root, "/proc/700/comm", "blender");
    common::w(&f.root, "/proc/700/cmdline", "/usr/bin/blender\0");
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "performance"})).unwrap();
    call(&mut c, json!({"cmd": "auto", "enabled": true})).unwrap();
    c.tick();
    assert_eq!(c.active, "performance");
    plan(&f, &["pass", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    // Off means back to "balanced", at offset 0: a pass there would be
    // counted for −5.
    let sent = smu.state().sent.len();
    let res = call(&mut c, json!({"cmd": "auto", "enabled": false}));
    let now = smu.state().sent.clone();
    assert_eq!(now.len(), sent, "the step's offset stays on: {:x?}", &now[sent..]);
    assert_eq!(res.unwrap_err(), "stop the Curve Optimizer search first");
    assert_eq!(c.active, "auto-co");
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    tick_until(&mut c, "the stop", |st| st["stress"].is_null());
}

#[test]
fn stop_goes_to_stock_when_the_pre_job_profile_cannot_be_applied() {
    let (f, mut c, _) = setup("opt-stop-refused");
    call(&mut c, json!({"cmd": "save", "profile": "mine", "tune": {}})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "mine"})).unwrap();
    plan(&f, &["pass", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    // Saved meanwhile: an offset for a core this CPU does not have.
    call(&mut c, json!({"cmd": "set", "profile": "mine", "key": "smu.co_cores.7", "value": "0"})).unwrap();
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    let st = tick_until(&mut c, "the restore", |st| st["stress"].is_null() && st["active"] != json!("auto-co"));
    assert_eq!(st["active"], json!("stock"), "never left on the step's offset");
}

// The offset was still on under "back on …".
#[test]
fn a_search_that_cannot_take_its_offset_back_says_so() {
    let (f, mut c, smu) = setup("opt-stop-offset");
    plan(&f, &["pass", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    smu.state().always.extend([(0x4B, 0xFF), (0x4C, 0xFF)]);
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    let st = tick_until(&mut c, "the restore", |st| st["stress"].is_null() && st["active"] != json!("auto-co"));
    let m = st["message"].as_str().unwrap();
    assert!(m.contains("back on \"stock\" with 3 error(s): co_all: "), "{m}");
}

#[test]
fn machine_check_fails_the_step_and_the_search_goes_on() {
    let (f, mut c, _) = setup("opt-mce");
    plan(&f, &["pass", "wait", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    c.health_note("mce: [Hardware Error]: Machine check events logged");
    let st = tick_until(&mut c, "the confirmation", |st| st["optimize"]["current"]["phase"] == json!("confirm"));
    let o = &st["optimize"];
    assert_eq!(trials(o, 0), [(0, true), (-5, false)], "{o}");
    assert_eq!(o["cores"][0]["trials"][1]["errors"], json!(1), "the kernel's error counts");
    assert_eq!(o["state"], json!("running"));
    assert_eq!(o["current"]["offset"], json!(0));
    assert_eq!(st["watchdog"]["last_trip"]["reason"], json!("mce"), "the watchdog still stepped in");
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    tick_until(&mut c, "the stop", |st| st["stress"].is_null());
}

#[test]
fn heat_trip_pauses_without_a_verdict() {
    let (f, mut c, _) = setup("opt-heat");
    call(&mut c, json!({"cmd": "watchdog", "gpu_max_c": 60, "seconds": 1})).unwrap();
    plan(&f, &["pass", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    common::w(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/temp2_input", "70000");
    let st = tick_until(&mut c, "the pause", |st| st["optimize"]["state"] == json!("paused") && st["stress"].is_null());
    let o = &st["optimize"];
    assert_eq!(trials(o, 0), [(0, true)], "heat says nothing about the offset: {o}");
    assert!(o["message"].as_str().unwrap().contains("Watchdog"), "{o}");
    assert_eq!(c.cfg.profiles["auto-co"].smu.co_cores[&0], 0, "the profile is back on values that passed");
    assert_eq!(st["active"], json!("stock"), "the watchdog's fallback stays");
    // Resume tests −5 again.
    common::w(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/temp2_input", "50000");
    plan(&f, &["wait"]);
    call(&mut c, json!({"cmd": "optimize-resume"})).unwrap();
    let st = tick_until(&mut c, "the retry", |st| !st["optimize"]["current"].is_null());
    assert_eq!(st["optimize"]["current"]["offset"], json!(-5));
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    tick_until(&mut c, "the stop", |st| st["stress"].is_null());
}

#[test]
fn stopping_a_paused_search_leaves_the_profile_alone() {
    let (f, mut c, _) = setup("opt-stop-paused");
    call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    call(&mut c, json!({"cmd": "watchdog", "gpu_max_c": 60, "seconds": 1})).unwrap();
    plan(&f, &["wait"]);
    start(&mut c);
    tick_until(&mut c, "the first step", |st| !st["optimize"]["current"].is_null());
    let temp = "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/temp2_input";
    common::w(&f.root, temp, "70000");
    tick_until(&mut c, "the pause", |st| st["optimize"]["state"] == json!("paused") && st["stress"].is_null() && st["active"] == json!("stock"));
    common::w(&f.root, temp, "50000");
    // The overclock the watchdog took off does not come back with a Stop.
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    c.tick();
    assert_eq!(c.active, "stock");
    let o = opt(&c);
    assert_eq!((&o["state"], &o["message"]), (&json!("stopped"), &json!("Stopped")));
    assert_eq!(c.cfg.profiles["auto-co"].smu.co_cores.values().copied().collect::<Vec<_>>(), [0, 0], "and auto-co holds safe values only");
}

// Too hot, so Stop: the watchdog steps in before the search is off the
// hardware. Its way back then put the overclock from before on in the same
// second.
#[test]
fn the_way_back_from_a_search_does_not_undo_the_watchdog() {
    let temp = "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/temp2_input";
    for (name, tester) in [("opt-stop-heat", "wait"), ("opt-broken-heat", "broken")] {
        let (f, mut c, _) = setup(name);
        call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
        call(&mut c, json!({"cmd": "confirm"})).unwrap();
        call(&mut c, json!({"cmd": "watchdog", "gpu_max_c": 60, "seconds": 1})).unwrap();
        plan(&f, &["pass", tester]);
        start(&mut c);
        tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
        std::thread::sleep(Duration::from_millis(500));
        common::w(&f.root, temp, "70000");
        if tester == "wait" {
            call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
        }
        c.tick();
        common::w(&f.root, temp, "50000");
        c.tick();
        let st = c.status(1);
        assert_eq!(st["watchdog"]["last_trip"]["to"], json!("stock"));
        assert_eq!(st["active"], json!("stock"), "{tester}: {}", st["message"]);
        assert_eq!(c.cfg.profiles["auto-co"].smu.co_cores[&0], 0, "and the untested −5 left the profile");
    }
}

// The profile a search started on can fail by itself while the search is
// paused. It came back when the search was over, hours later.
#[test]
fn a_search_does_not_bring_back_what_the_watchdog_left() {
    let (f, mut c, _) = setup("opt-tripped");
    call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    plan(&f, &["broken", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the pause", |st| st["optimize"]["state"] == json!("paused") && st["active"] == json!("max"));
    let mce = "mce: [Hardware Error]: Machine check events logged";
    c.health_note(mce);
    c.tick();
    assert_eq!(c.active, "stock");
    call(&mut c, json!({"cmd": "optimize-resume"})).unwrap();
    tick_until(&mut c, "the step", |st| !st["optimize"]["current"].is_null());
    // The step's own failure does not make the other one forgotten.
    c.health_note(mce);
    let st = tick_until(&mut c, "the end", |st| st["optimize"]["state"] == json!("failed") && st["stress"].is_null());
    assert_eq!(st["active"], json!("stock"), "{}", st["message"]);
}

/// A paused search writes no step: what its profile is given meanwhile
/// stays, all but the offsets.
#[test]
fn what_is_set_on_a_paused_searchs_profile_stays() {
    let (f, mut c, _) = setup("opt-paused-edit");
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    plan(&f, &["broken"]);
    start(&mut c);
    tick_until(&mut c, "the pause", |st| st["optimize"]["state"] == json!("paused") && st["active"] == json!("balanced"));
    call(&mut c, json!({"cmd": "apply", "profile": "auto-co"})).unwrap();
    call(&mut c, json!({"cmd": "edit", "profile": "auto-co", "changes": {"cpu.max_mhz": 3000, "smu.co_all": -5, "smu.co_cores.1": -10}, "apply": true})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    c.tick();
    let t = &c.cfg.profiles["auto-co"];
    assert_eq!((t.smu.co_all, t.smu.co_cores.values().copied().collect::<Vec<_>>()), (None, vec![0, 0]), "no untested offset is left in it");
    assert_eq!(t.cpu.max_mhz, Some(3000), "and the clock limit set on it is");
}

#[test]
fn tester_that_cannot_run_pauses_and_restores() {
    let (f, mut c, _) = setup("opt-norun");
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    plan(&f, &["broken"]);
    start(&mut c);
    let st = tick_until(&mut c, "the pause", |st| st["optimize"]["state"] == json!("paused") && st["active"] == json!("balanced"));
    assert!(st["optimize"]["cores"][0]["trials"].as_array().unwrap().is_empty(), "{}", st["optimize"]);
    assert!(st["optimize"]["message"].as_str().unwrap().contains("could not run"), "{}", st["optimize"]);
    // Nor does it count as a failed CPU test of the result profile.
    let auto = st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "auto-co").unwrap().clone();
    assert_eq!(auto["cpu_test"], Value::Null, "{auto}");
}

#[test]
fn a_step_cut_short_from_outside_is_no_pass() {
    let (f, mut c, _) = setup("opt-cut");
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    // Something else (a kill, an out-of-memory guard) ends the −5 step.
    plan(&f, &["pass", "cut", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    let st = tick_until(&mut c, "its end", |st| st["optimize"]["current"]["offset"] != json!(-5) && st["active"] == json!("balanced") || st["optimize"]["current"]["offset"] == json!(-10));
    let o = &st["optimize"];
    assert_eq!(trials(o, 0), [(0, true)], "a few seconds at −5 prove nothing: {o}");
    assert_eq!(o["state"], json!("paused"), "{o}");
    assert_eq!(o["message"], json!("the tester was cut short (stopped before the end)"));
    // Resumed: −5 again, not −10.
    call(&mut c, json!({"cmd": "optimize-resume"})).unwrap();
    let st = tick_until(&mut c, "the retry", |st| !st["optimize"]["current"].is_null());
    assert_eq!(st["optimize"]["current"]["offset"], json!(-5));
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    tick_until(&mut c, "the stop", |st| st["stress"].is_null());
}

// The SMU forgets the offset over a suspend: a step whose offset it refused
// after it ran on at stock, passed, and the search went on from there.
#[test]
fn a_step_whose_offset_did_not_come_back_after_a_suspend_is_no_pass() {
    let (f, mut c, smu) = setup("opt-suspend");
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    plan(&f, &["pass", "late", "wait"]);
    start(&mut c);
    tick_until(&mut c, "the −5 step", |st| st["optimize"]["current"]["offset"] == json!(-5));
    smu.state().always.insert(cmd::CO_PER_CORE, 0xFF);
    c.sleep_for(3600.0);
    c.tick();
    fs::write(f.dir.join("go"), "").unwrap();
    let st = tick_until(&mut c, "its end", |st| st["optimize"]["current"]["offset"] != json!(-5));
    let o = &st["optimize"];
    assert_eq!((trials(o, 0), &o["state"]), (vec![(0, true)], &json!("paused")), "{o}");
    assert_eq!(o["message"], json!("the tester was cut short (the SMU refused part of \"auto-co\" after a suspend)"));
}

#[test]
fn an_offline_cpu_is_no_core_of_its_own() {
    let f = Fake::new("opt-offline");
    f.tester("omarchy-oc", TESTER);
    // Started with `nosmt`: the second threads have no topology in sysfs.
    common::w(&f.root, "/sys/devices/system/cpu/possible", "0-3");
    let (mut c, smu) = core(&f);
    plan(&f, &["wait"]);
    start(&mut c);
    tick_until(&mut c, "the first step", |st| !st["optimize"]["current"].is_null());
    let numbers = |v: &Value| v["cores"].as_array().unwrap().iter().map(|x| x["core"].as_u64().unwrap()).collect::<Vec<_>>();
    assert_eq!(numbers(&opt(&c)), [0, 1]);
    assert_eq!(numbers(&c.status(1)["cpu"]), [0, 1], "nor on the CPU page");
    assert!(smu.state().sent.iter().all(|(id, arg)| *id != cmd::CO_PER_CORE || arg >> 20 < 2), "{:x?}", smu.state().sent);
    call(&mut c, json!({"cmd": "optimize-stop"})).unwrap();
    tick_until(&mut c, "the stop", |st| st["stress"].is_null());
    // Nor once a profile has switched SMT on.
    for cpu in [2, 3] {
        common::w(&f.root, &format!("/sys/devices/system/cpu/cpu{cpu}/topology/core_id"), &format!("{}", cpu - 2));
    }
    assert_eq!(numbers(&c.status(1)["cpu"]), [0, 1]);
    start(&mut c);
    assert_eq!(numbers(&opt(&c)), [0, 1]);
}

#[test]
fn start_is_refused_without_the_smu_or_with_bad_options() {
    let f = Fake::new("opt-refuse");
    let mut c = f.core();
    let e = call(&mut c, json!({"cmd": "optimize-start"})).unwrap_err();
    assert!(e.contains("SMU"), "{e}");
    assert_eq!(opt(&c)["available"], json!(false));
    let (mut c, _) = core(&f);
    let e = call(&mut c, json!({"cmd": "optimize-start", "floor": -60})).unwrap_err();
    assert!(e.contains("floor"), "{e}");
    let e = call(&mut c, json!({"cmd": "optimize-start", "cores": [9]})).unwrap_err();
    assert!(e.contains("core 9"), "{e}");
    assert!(call(&mut c, json!({"cmd": "optimize-resume"})).is_err());
    assert!(call(&mut c, json!({"cmd": "optimize-stop"})).is_err());
    // Not while settings wait for Keep/Revert.
    call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    let e = call(&mut c, json!({"cmd": "optimize-start"})).unwrap_err();
    assert!(e.contains("confirm or revert"), "{e}");
}
