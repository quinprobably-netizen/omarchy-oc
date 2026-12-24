//! Socket protocol v2 against a fake sysfs tree: id-tagged replies on a
//! persistent connection, one-shot compatibility, status push, slow fan
//! requests off the critical path, request size cap.

mod common;

use common::Fake;
use omarchy_oc::daemon::Core;
use omarchy_oc::server::{self, Hub};
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

struct Daemon {
    fake: Fake,
    core: Arc<Mutex<Core>>,
    hub: Arc<Hub>,
    sock: PathBuf,
}

impl Daemon {
    fn start(name: &str) -> Daemon {
        let fake = Fake::new(name);
        let core = Arc::new(Mutex::new(fake.core()));
        let hub = Hub::new();
        let sock = fake.dir.join("run/control.sock");
        server::serve(core.clone(), hub.clone(), &sock, "nonexistent-group").unwrap();
        Daemon { fake, core, hub, sock }
    }

    fn connect(&self) -> Conn {
        let s = UnixStream::connect(&self.sock).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
        Conn { r: BufReader::new(s.try_clone().unwrap()), w: s }
    }
}

struct Conn {
    r: BufReader<UnixStream>,
    w: UnixStream,
}

impl Conn {
    fn send(&mut self, v: Value) {
        self.w.write_all(format!("{v}\n").as_bytes()).unwrap();
    }

    /// Next line as JSON; None at EOF.
    fn recv(&mut self) -> Option<Value> {
        let mut line = String::new();
        let n = self.r.read_line(&mut line).unwrap();
        if n == 0 { None } else { Some(serde_json::from_str(&line).unwrap()) }
    }

    fn recv_ok(&mut self) -> Value {
        let v = self.recv().expect("reply before EOF");
        assert_eq!(v["ok"], json!(true), "{v}");
        v
    }
}

#[test]
fn ids_round_trip() {
    let d = Daemon::start("ids");
    let mut c = d.connect();
    c.send(json!({"id": 1, "cmd": "status"}));
    c.send(json!({"id": 2, "cmd": "apply", "profile": "performance"}));
    let a = c.recv_ok();
    let b = c.recv_ok();
    assert_eq!(a["id"], json!(1));
    assert_eq!(a["result"]["active"], json!("stock"));
    assert_eq!(b["id"], json!(2));
    assert_eq!(b["result"]["profile"], json!("performance"));
}

#[test]
fn oneshot_without_id_closes() {
    let d = Daemon::start("oneshot");
    let mut c = d.connect();
    c.send(json!({"cmd": "status"}));
    let v = c.recv_ok();
    assert!(v.get("id").is_none(), "{v}");
    assert_eq!(v["result"]["active"], json!("stock"));
    assert!(c.recv().is_none(), "connection closes after a one-shot request");
}

#[test]
fn subscribe_pushes_status() {
    let d = Daemon::start("subscribe");
    let mut c = d.connect();
    c.send(json!({"id": 7, "cmd": "subscribe"}));
    let v = c.recv_ok();
    assert_eq!(v["id"], json!(7));
    let first = c.recv().unwrap();
    assert_eq!(first["event"], json!("status"), "immediate status after subscribe: {first}");
    server::tick_and_publish(&d.core, &d.hub);
    server::tick_and_publish(&d.core, &d.hub);
    for _ in 0..2 {
        let ev = c.recv().unwrap();
        assert_eq!(ev["event"], json!("status"), "{ev}");
        assert_eq!(ev["active"], json!("stock"));
        assert!(ev["history"]["t"].as_array().unwrap().len() <= 120);
        // The panel reads these from the pushed status, not a one-shot request.
        assert!(ev["health"]["recent"].is_array() && ev["health"]["recent_events"].is_array(), "{}", ev["health"]);
        assert!(ev["peaks"]["since"].is_number(), "{}", ev["peaks"]);
        assert!(ev["watchdog"].get("last_trip").is_some());
        // DIMM sensors (none in the fake) and C-state residency (null until
        // two cpuidle reads IDLE_EVERY apart) ride along too.
        assert!(ev["mem"]["reading"]["dimm_temps"].is_array(), "{}", ev["mem"]);
        assert!(ev["cpu"].get("idle").is_some(), "{}", ev["cpu"]);
    }
}

// A request that comes in while the daemon goes back to stock waits for it,
// and must not be carried out after it.
#[test]
fn nothing_is_applied_once_the_daemon_went_back_to_stock() {
    let f = Fake::new("stop-race");
    let (sys, paths) = (omarchy_oc::util::Sys::new(&f.root), f.paths());
    let run = std::thread::spawn(move || server::run(sys, paths));
    let sock = f.dir.join("run/control.sock");
    let stream = loop {
        match UnixStream::connect(&sock) {
            Ok(s) => break s,
            Err(_) => std::thread::sleep(Duration::from_millis(20)),
        }
    };
    let limit = || common::r(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/power2_max");
    // One apply after the other, for as long as they are answered.
    std::thread::spawn(move || {
        let (mut r, mut w, mut line) = (BufReader::new(stream.try_clone().unwrap()), stream, String::new());
        while w.write_all(b"{\"id\":1,\"cmd\":\"apply\",\"profile\":\"max\"}\n").is_ok() && r.read_line(&mut line).is_ok_and(|n| n > 0) {}
    });
    while limit() != "190000000" {
        std::thread::sleep(Duration::from_millis(20));
    }
    omarchy_oc::daemon::SIGNAL_STOP.store(true, std::sync::atomic::Ordering::Relaxed);
    run.join().unwrap().unwrap();
    std::thread::sleep(Duration::from_millis(500));
    assert_eq!(limit(), "150000000");
    assert!(!f.dir.join("state/running").exists());
}

#[test]
fn pending_events_are_pushed() {
    let d = Daemon::start("events");
    let mut c = d.connect();
    c.send(json!({"id": 1, "cmd": "subscribe"}));
    c.recv_ok();
    c.recv().unwrap(); // immediate status
    c.send(json!({"id": 2, "cmd": "apply", "profile": "max"}));
    assert_eq!(c.recv_ok()["result"]["pending"], json!(true));
    let ev = c.recv().unwrap();
    assert_eq!(ev["event"], json!("pending"), "{ev}");
    assert_eq!(ev["pending"]["profile"], json!("max"));
    assert_eq!(c.recv().unwrap()["event"], json!("status"));
    c.send(json!({"id": 3, "cmd": "revert"}));
    c.recv_ok();
    let ev = c.recv().unwrap();
    assert_eq!(ev["event"], json!("pending"), "{ev}");
    assert_eq!(ev["pending"], Value::Null);
    assert_eq!(c.recv().unwrap()["event"], json!("status"));
}

// A client goes by the last status: until it hears of a switch, what is
// changed there goes into the profile before.
#[test]
fn a_switch_is_pushed_at_once() {
    let d = Daemon::start("switch");
    let (mut panel, mut other) = (d.connect(), d.connect());
    panel.send(json!({"id": 1, "cmd": "subscribe"}));
    panel.recv_ok();
    panel.recv().unwrap(); // immediate status
    other.send(json!({"id": 1, "cmd": "apply", "profile": "eco"}));
    other.recv_ok();
    // No tick has passed.
    let ev = panel.recv().unwrap();
    assert_eq!((&ev["event"], &ev["active"]), (&json!("status"), &json!("eco")));
    // Nothing else is in a hurry.
    other.send(json!({"id": 2, "cmd": "boot", "enabled": true}));
    other.recv_ok();
    d.hub.publish("{\"event\":\"end\"}".into());
    assert_eq!(panel.recv().unwrap()["event"], json!("end"));
}

// A panel that connects while a tick or a switch has the core: what that one
// pushes is of before.
#[test]
fn nothing_older_comes_after_the_first_status() {
    let d = Daemon::start("first-status");
    let mut c = d.connect();
    let core = d.core.lock().unwrap();
    c.send(json!({"id": 1, "cmd": "subscribe"}));
    std::thread::sleep(Duration::from_millis(200));
    d.hub.publish("{\"event\":\"before\"}".into());
    drop(core);
    c.recv_ok();
    assert_eq!(c.recv().unwrap()["event"], json!("status"));
    d.hub.publish("{\"event\":\"after\"}".into());
    assert_eq!(c.recv().unwrap()["event"], json!("after"));
}

#[test]
fn stalled_subscriber_is_bounded_and_dropped() {
    // Hub level: a receiver that is never drained holds at most SUB_QUEUE
    // lines and is then dropped.
    let hub = Hub::new();
    let rx = hub.subscribe();
    for i in 0..1000 {
        hub.publish(format!("{{\"n\":{i}}}"));
    }
    let queued = rx.try_iter().count();
    assert!(queued <= server::SUB_QUEUE, "queued {queued} lines");
    assert!(rx.recv().is_err(), "the overflowing subscriber is unsubscribed");

    // Socket level: a client that stops reading is cut off instead of
    // growing a queue; it gets EOF once it reads what was buffered.
    let d = Daemon::start("stalled");
    let mut c = d.connect();
    c.send(json!({"id": 1, "cmd": "subscribe"}));
    c.recv_ok();
    for _ in 0..200 {
        server::tick_and_publish(&d.core, &d.hub);
    }
    let mut got = 0;
    while c.recv().is_some() {
        got += 1;
    }
    assert!(got < 200, "received {got} of 200 pushed statuses");
}

#[test]
fn resubscribe_after_reconnect() {
    let d = Daemon::start("resub");
    {
        let mut c = d.connect();
        c.send(json!({"id": 1, "cmd": "subscribe"}));
        c.recv_ok();
        assert_eq!(c.recv().unwrap()["event"], json!("status"));
    }
    server::tick_and_publish(&d.core, &d.hub);
    let mut c = d.connect();
    c.send(json!({"id": 1, "cmd": "subscribe"}));
    c.recv_ok();
    assert_eq!(c.recv().unwrap()["event"], json!("status"));
    server::tick_and_publish(&d.core, &d.hub);
    assert_eq!(c.recv().unwrap()["event"], json!("status"));
}

#[test]
fn slow_fan_request_does_not_block() {
    // Fans::call maps $OMARCHY_FANS_RUN through the fake root.
    unsafe { std::env::set_var("OMARCHY_FANS_RUN", "/fans") };
    let d = Daemon::start("slowfan");
    let fan_dir = d.fake.root.join("fans");
    std::fs::create_dir_all(&fan_dir).unwrap();
    let fan_sock = UnixListener::bind(fan_dir.join("control.sock")).unwrap();
    std::thread::spawn(move || {
        for s in fan_sock.incoming().flatten() {
            std::thread::spawn(move || {
                let mut line = String::new();
                let mut w = s.try_clone().unwrap();
                BufReader::new(s).read_line(&mut line).unwrap();
                std::thread::sleep(Duration::from_secs(3));
                let _ = w.write_all(b"{\"ok\":true,\"result\":{\"calibrated\":true}}\n");
            });
        }
    });

    let mut c = d.connect();
    let t0 = Instant::now();
    c.send(json!({"id": 1, "cmd": "fans", "req": {"cmd": "calibrate"}}));
    c.send(json!({"id": 2, "cmd": "status"}));
    let first = c.recv_ok();
    assert_eq!(first["id"], json!(2), "status must not wait for the fan request: {first}");
    assert!(t0.elapsed() < Duration::from_secs(1), "status took {:?}", t0.elapsed());
    let second = c.recv_ok();
    assert_eq!(second["id"], json!(1));
    assert_eq!(second["result"]["calibrated"], json!(true));
}

#[test]
fn oversize_line_rejected() {
    let d = Daemon::start("oversize");
    let mut c = d.connect();
    let pad = "x".repeat(300 * 1024);
    c.send(json!({"id": 1, "cmd": "status", "pad": pad}));
    let v = c.recv().expect("a reply to the oversize request");
    assert_eq!(v["ok"], json!(false), "{v}");
    // The daemon keeps serving others.
    let mut c2 = d.connect();
    c2.send(json!({"id": 3, "cmd": "status"}));
    let v = c2.recv_ok();
    assert_eq!(v["id"], json!(3));
}

// ---- stability tests run by the daemon -------------------------------------

/// A tester that prints `lines` (one JSON object each) and exits with `code`.
/// Its arguments and `$OMARCHY_OC_CHILD` land in files the test can read.
fn script_lines(lines: &[&str], code: i32) -> String {
    let mut s = String::from("echo \"$@\" > \"$OUT/args\"\necho \"${OMARCHY_OC_CHILD:-unset}\" > \"$OUT/child\"\n");
    for l in lines {
        s.push_str(&format!("echo '{l}'\n"));
    }
    s.push_str(&format!("exit {code}\n"));
    s
}

/// A tester that waits for SIGINT, then prints its done line and exits 0.
const SCRIPT_WAITS: &str = "trap 'kill $SLP 2>/dev/null; echo \"{\\\"t\\\":1,\\\"done\\\":true,\\\"passed\\\":true,\\\"errors\\\":0,\\\"interrupted\\\":true,\\\"message\\\":\\\"stopped before the end\\\"}\"; exit 0' INT TERM
echo '{\"t\":0,\"phase\":\"all cores\",\"blocks\":1,\"errors\":0}'
sleep 30 >/dev/null 2>&1 & SLP=$!
wait $SLP
";

impl Daemon {
    /// Tick until an event named `name` is pushed to `c`, collecting every
    /// non-status event seen on the way (in order, `name` last).
    fn events_until(&self, c: &mut Conn, name: &str, timeout: Duration) -> Vec<Value> {
        let deadline = Instant::now() + timeout;
        let mut seen = Vec::new();
        while Instant::now() < deadline {
            // Each tick pushes its events, then exactly one status: read
            // through the status so no push is left for the next reply.
            server::tick_and_publish(&self.core, &self.hub);
            let mut hit = false;
            loop {
                let ev = c.recv().expect("push before EOF");
                if ev["event"] == json!("status") {
                    break;
                }
                hit |= ev["event"] == json!(name);
                seen.push(ev);
            }
            if hit {
                return seen;
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        panic!("no {name} event within {timeout:?}; saw {seen:?}");
    }

    fn profile(&self, name: &str) -> Value {
        let st = self.core.lock().unwrap().status(1);
        st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == name).unwrap().clone()
    }

    fn dirty(&self) -> bool {
        self.fake.dir.join("state/dirty").exists()
    }
}

fn subscribe(c: &mut Conn) {
    c.send(json!({"id": 1, "cmd": "subscribe"}));
    c.recv_ok();
    assert_eq!(c.recv().unwrap()["event"], json!("status"));
}

#[test]
fn test_runs_and_records() {
    let d = Daemon::start("test-run");
    d.fake.tester(
        "omarchy-oc",
        &script_lines(
            &[
                r#"{"t":1,"phase":"all cores","blocks":10,"errors":0,"done":false}"#,
                r#"{"t":2,"phase":"all cores","blocks":20,"errors":0,"done":false}"#,
                r#"{"t":2.5,"phase":"all cores","blocks":25,"errors":0,"done":true,"passed":true,"isa":"Avx2"}"#,
            ],
            0,
        ),
    );
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "cpu", "seconds": 5}));
    let r = c.recv_ok();
    assert_eq!(r["result"]["profile"], json!("stock"), "{r}");
    assert!(d.dirty(), "the crash-guard marker is set while a test runs");
    let st = d.core.lock().unwrap().status(1);
    assert_eq!(st["stress"]["kind"], json!("cpu"), "{}", st["stress"]);
    assert_eq!(st["stress"]["profile"], json!("stock"));

    let evs = d.events_until(&mut c, "test-done", Duration::from_secs(10));
    assert_eq!(evs.len(), 3, "{evs:?}");
    assert_eq!(evs[0]["event"], json!("test-progress"));
    assert_eq!(evs[0]["kind"], json!("cpu"));
    assert_eq!(evs[0]["blocks"], json!(10));
    assert_eq!(evs[1]["event"], json!("test-progress"));
    assert_eq!(evs[1]["blocks"], json!(20));
    let done = &evs[2];
    assert_eq!(done["kind"], json!("cpu"));
    assert_eq!(done["passed"], json!(true));
    assert_eq!(done["errors"], json!(0));
    assert_eq!(done["profile"], json!("stock"));

    let p = d.profile("stock");
    assert_eq!(p["cpu_test"]["passed"], json!(true), "{p}");
    assert_eq!(p["cpu_test"]["errors"], json!(0));
    let st = d.core.lock().unwrap().status(1);
    assert_eq!(st["stress"], Value::Null);
    assert!(!d.dirty(), "the marker is gone after test-done");
    // The child command and environment.
    assert_eq!(std::fs::read_to_string(d.fake.dir.join("args")).unwrap().trim(), "stress cpu --json --seconds 5");
    assert_eq!(std::fs::read_to_string(d.fake.dir.join("child")).unwrap().trim(), "1");
}

#[test]
fn test_failure_recorded() {
    let d = Daemon::start("test-fail");
    d.fake.tester(
        "omarchy-oc",
        &script_lines(&[r#"{"t":3,"phase":"all cores","blocks":9,"errors":3,"cores":[{"core":0,"errors":0},{"core":1,"errors":3}],"done":true,"passed":false,"message":"computation errors on core 1"}"#], 1),
    );
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "cpu", "seconds": 5}));
    c.recv_ok();
    let evs = d.events_until(&mut c, "test-done", Duration::from_secs(10));
    let done = evs.last().unwrap();
    assert_eq!(done["passed"], json!(false), "{done}");
    assert_eq!(done["errors"], json!(3));
    // No line before it may have had them.
    assert_eq!(done["cores"], json!([{"core": 0, "errors": 0}, {"core": 1, "errors": 3}]));
    let p = d.profile("stock");
    assert_eq!(p["cpu_test"]["passed"], json!(false), "{p}");
    assert_eq!(p["cpu_test"]["errors"], json!(3));
    assert!(p["cpu_test"]["detail"].as_str().unwrap().contains("core 1"), "{p}");
    assert!(!d.dirty());
}

#[test]
fn test_exit_without_done_is_failure() {
    let d = Daemon::start("test-nodone");
    d.fake.tester("omarchy-oc", &script_lines(&[r#"{"t":1,"phase":"reference","blocks":0,"errors":0,"done":false}"#], 2));
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "cpu", "seconds": 5}));
    c.recv_ok();
    let evs = d.events_until(&mut c, "test-done", Duration::from_secs(10));
    let done = evs.last().unwrap();
    assert_eq!(done["passed"], json!(false), "{done}");
    let p = d.profile("stock");
    assert_eq!(p["cpu_test"]["passed"], json!(false), "{p}");
    assert_eq!(p["cpu_test"]["detail"], json!("tester exited with code 2"), "{p}");
    assert!(!d.dirty());
}

#[test]
fn test_start_refused_when_pending_or_running() {
    let d = Daemon::start("test-refuse");
    d.fake.tester("omarchy-oc", SCRIPT_WAITS);
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "cpu", "seconds": 5}));
    c.recv_ok();
    c.send(json!({"id": 3, "cmd": "test-start", "kind": "cpu", "seconds": 5}));
    let r = c.recv().unwrap();
    assert_eq!(r["ok"], json!(false), "{r}");
    assert!(r["error"].as_str().unwrap().contains("already running"), "{r}");
    c.send(json!({"id": 4, "cmd": "test-stop"}));
    c.recv_ok();
    d.events_until(&mut c, "test-done", Duration::from_secs(10));
    c.send(json!({"id": 5, "cmd": "test-stop"}));
    let r = c.recv().unwrap();
    assert_eq!(r["ok"], json!(false), "{r}");
    assert_eq!(r["error"], json!("no test running"));

    c.send(json!({"id": 6, "cmd": "apply", "profile": "max"}));
    assert_eq!(c.recv_ok()["result"]["pending"], json!(true));
    for ev in ["pending", "status"] {
        assert_eq!(c.recv().unwrap()["event"], json!(ev));
    }
    c.send(json!({"id": 7, "cmd": "test-start", "kind": "cpu", "seconds": 5}));
    let r = c.recv().unwrap();
    assert_eq!(r["ok"], json!(false), "{r}");
    assert!(r["error"].as_str().unwrap().contains("confirm or revert"), "{r}");
    c.send(json!({"id": 8, "cmd": "revert"}));
    c.recv_ok();
}

#[test]
fn test_stop_interrupts() {
    let d = Daemon::start("test-stop");
    d.fake.tester("omarchy-oc", SCRIPT_WAITS);
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "cpu", "seconds": 60}));
    c.recv_ok();
    assert!(d.dirty());
    // Let the child reach its wait before interrupting it.
    let evs = d.events_until(&mut c, "test-progress", Duration::from_secs(10));
    assert_eq!(evs.len(), 1, "{evs:?}");
    c.send(json!({"id": 3, "cmd": "test-stop"}));
    c.recv_ok();
    let t0 = Instant::now();
    let evs = d.events_until(&mut c, "test-done", Duration::from_secs(10));
    assert!(t0.elapsed() < Duration::from_secs(2), "test-done took {:?}", t0.elapsed());
    let done = evs.last().unwrap();
    assert_eq!(done["kind"], json!("cpu"), "{done}");
    assert_eq!(done["interrupted"], json!(true), "{done}");
    // An interrupted run is not a verdict: nothing recorded, marker gone.
    let p = d.profile("stock");
    assert_eq!(p["cpu_test"], Value::Null, "{p}");
    assert!(!d.dirty());
    assert_eq!(d.core.lock().unwrap().status(1)["stress"], Value::Null);
}

// gpustress leaves without its last line on a second signal, as after a
// double click on Stop: the errors it had already shown must still count.
#[test]
fn errors_shown_before_a_tester_leaves_count() {
    let d = Daemon::start("test-leaves");
    d.fake.tester(
        "omarchy-oc-gpustress",
        "trap 'kill $SLP 2>/dev/null; exit 130' INT
echo '{\"t\":4,\"mode\":\"mixed\",\"iterations\":50,\"errors\":3}'
sleep 30 >/dev/null 2>&1 & SLP=$!
wait $SLP
",
    );
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "gpu", "seconds": 60}));
    c.recv_ok();
    d.events_until(&mut c, "test-progress", Duration::from_secs(10));
    c.send(json!({"id": 3, "cmd": "test-stop"}));
    c.recv_ok();
    let done = d.events_until(&mut c, "test-done", Duration::from_secs(10)).pop().unwrap();
    assert_eq!((&done["errors"], &done["recorded"]), (&json!(3), &json!(true)), "{done}");
    let p = d.profile("stock");
    assert_eq!((&p["gpu_test"]["passed"], &p["gpu_test"]["errors"]), (&json!(false), &json!(3)), "{p}");
}

#[test]
fn test_gpu_and_per_core_commands() {
    let d = Daemon::start("test-cmds");
    d.fake.tester(
        "omarchy-oc-gpustress",
        &script_lines(&[r#"{"t":7,"mode":"mixed","iterations":100,"errors":0,"gflops":1000,"vram_gbps":300,"adapter":"fake","done":true,"passed":true,"interrupted":false}"#], 0),
    );
    d.fake.tester("omarchy-oc", &script_lines(&[r#"{"t":30,"phase":"core 1","blocks":5,"errors":0,"done":true,"passed":true}"#], 0));
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "gpu", "seconds": 7}));
    c.recv_ok();
    let done = d.events_until(&mut c, "test-done", Duration::from_secs(10)).pop().unwrap();
    assert_eq!(done["kind"], json!("gpu"), "{done}");
    assert_eq!(done["passed"], json!(true));
    assert_eq!(std::fs::read_to_string(d.fake.dir.join("args")).unwrap().trim(), "--json --seconds 7");
    let p = d.profile("stock");
    assert_eq!(p["gpu_test"]["passed"], json!(true), "{p}");
    assert_eq!(p["cpu_test"], Value::Null);

    // The old request, by the whole all-core length: two cores in the fake
    // tree, 30 s / 2 = 15 s per core; never below 10.
    c.send(json!({"id": 3, "cmd": "test-start", "kind": "cpu-per-core", "seconds": 30}));
    let r = c.recv_ok();
    assert_eq!(r["result"]["core_seconds"], json!(15), "{r}");
    let done = d.events_until(&mut c, "test-done", Duration::from_secs(10)).pop().unwrap();
    assert_eq!(done["kind"], json!("cpu-per-core"), "{done}");
    assert_eq!(std::fs::read_to_string(d.fake.dir.join("args")).unwrap().trim(), "stress cpu --json --seconds 30 --per-core --core-seconds 15 --load light");
    let p = d.profile("stock");
    assert_eq!(p["cpu_test"]["passed"], json!(true), "{p}");

    // The panel's request, by the per-core length: the short all-core
    // warm-up, then each core alone for that long; the status says both.
    c.send(json!({"id": 5, "cmd": "test-start", "kind": "cpu-per-core", "core_seconds": 600}));
    let r = c.recv_ok();
    assert_eq!((r["result"]["seconds"].clone(), r["result"]["core_seconds"].clone()), (json!(120), json!(600)), "{r}");
    let st = d.core.lock().unwrap().status(1)["stress"].clone();
    if !st.is_null() {
        assert_eq!((st["seconds"].clone(), st["core_seconds"].clone()), (json!(120), json!(600)), "{st}");
    }
    d.events_until(&mut c, "test-done", Duration::from_secs(10));
    assert_eq!(std::fs::read_to_string(d.fake.dir.join("args")).unwrap().trim(), "stress cpu --json --seconds 120 --per-core --core-seconds 600 --load light");
    // `core_seconds` means nothing to an all-core run.
    c.send(json!({"id": 6, "cmd": "test-start", "kind": "cpu", "seconds": 30, "core_seconds": 600}));
    let r = c.recv_ok();
    assert_eq!((r["result"]["seconds"].clone(), r["result"]["core_seconds"].clone()), (json!(30), Value::Null), "{r}");
    d.events_until(&mut c, "test-done", Duration::from_secs(10));
    assert_eq!(std::fs::read_to_string(d.fake.dir.join("args")).unwrap().trim(), "stress cpu --json --seconds 30");

    c.send(json!({"id": 4, "cmd": "test-start", "kind": "disk", "seconds": 30}));
    let r = c.recv().unwrap();
    assert_eq!(r["ok"], json!(false), "{r}");
}

#[test]
fn test_blocks_apply_and_applying_edits() {
    let d = Daemon::start("test-blocks");
    d.fake.tester("omarchy-oc", SCRIPT_WAITS);
    let mut c = d.connect();
    // Test on the user profile "custom"; "other" stays inactive.
    c.send(json!({"id": 1, "cmd": "copy", "from": "performance", "to": "other"}));
    c.recv_ok();
    c.send(json!({"id": 1, "cmd": "apply", "profile": "custom"}));
    c.recv_ok();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "cpu", "seconds": 60}));
    c.recv_ok();
    let refused = |c: &mut Conn, id: u64, mut req: Value| {
        req["id"] = json!(id);
        c.send(req);
        let r = c.recv().unwrap();
        assert_eq!(r["ok"], json!(false), "{r}");
        assert!(r["error"].as_str().unwrap().contains("stop the test first"), "{r}");
    };
    // The verdict is recorded against the profile the test started on, so
    // nothing may change the hardware under it.
    refused(&mut c, 3, json!({"cmd": "apply", "profile": "performance"}));
    refused(&mut c, 4, json!({"cmd": "edit", "profile": "other", "changes": {"cpu.epp": "power"}, "apply": true}));
    refused(&mut c, 5, json!({"cmd": "edit", "profile": "custom", "changes": {"cpu.epp": "power"}})); // active
    refused(&mut c, 6, json!({"cmd": "edit", "profile": "stock", "changes": {"cpu.epp": "power"}})); // forks into the active custom
    refused(&mut c, 7, json!({"cmd": "set", "profile": "custom", "key": "cpu.epp", "value": "power"}));
    assert_eq!(d.core.lock().unwrap().cfg.profiles["custom"].cpu.epp, None, "nothing saved either");
    // A safe edit of an inactive profile changes nothing on the hardware.
    c.send(json!({"id": 8, "cmd": "edit", "profile": "other", "changes": {"gpu.max_mhz": 2000}}));
    let r = c.recv_ok();
    assert_eq!(r["result"]["applied"], json!(false), "{r}");
    assert_eq!(d.core.lock().unwrap().active, "custom");
    c.send(json!({"id": 9, "cmd": "test-stop"}));
    c.recv_ok();
    d.events_until(&mut c, "test-done", Duration::from_secs(10));
    c.send(json!({"id": 10, "cmd": "apply", "profile": "performance"}));
    assert_eq!(c.recv_ok()["result"]["profile"], json!("performance"));
}

#[test]
fn watchdog_fallback_during_test_fails_it() {
    let d = Daemon::start("test-watchdog");
    d.fake.tester("omarchy-oc", SCRIPT_WAITS);
    let mut c = d.connect();
    c.send(json!({"id": 1, "cmd": "apply", "profile": "performance"}));
    c.recv_ok();
    c.send(json!({"id": 2, "cmd": "watchdog", "gpu_max_c": 60, "seconds": 1}));
    c.recv_ok();
    subscribe(&mut c);
    c.send(json!({"id": 3, "cmd": "test-start", "kind": "cpu", "seconds": 60}));
    c.recv_ok();
    d.events_until(&mut c, "test-progress", Duration::from_secs(10));
    // The GPU overheats under test: safety beats the test bookkeeping.
    common::w(&d.fake.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/temp2_input", "70000");
    // The same tick also pushes the watchdog alert.
    let evs = d.events_until(&mut c, "test-done", Duration::from_secs(10));
    assert!(evs.iter().any(|e| e["event"] == json!("alert")), "{evs:?}");
    let done = evs.iter().find(|e| e["event"] == json!("test-done")).unwrap();
    assert_eq!(done["passed"], json!(false), "{done}");
    assert_eq!(done["recorded"], json!(true), "{done}");
    assert_eq!(done["profile"], json!("performance"), "{done}");
    assert!(done["detail"].as_str().unwrap().to_lowercase().contains("watchdog"), "{done}");
    let core = d.core.lock().unwrap();
    assert_eq!(core.active, "stock", "the watchdog still switched");
    drop(core);
    let p = d.profile("performance");
    assert_eq!(p["cpu_test"]["passed"], json!(false), "{p}");
    assert!(p["cpu_test"]["detail"].as_str().unwrap().to_lowercase().contains("watchdog"), "{p}");
    assert_eq!(d.core.lock().unwrap().status(1)["stress"], Value::Null);
    assert!(!d.dirty());
}

// ---- the memory test (memtest.rs) ------------------------------------------------

/// Free memory in the fake tree, then a fresh sample of it.
fn set_meminfo(d: &Daemon, total_mib: u64, avail_mib: u64) {
    common::w(&d.fake.root, "/proc/meminfo", &format!("MemTotal: {} kB\nMemAvailable: {} kB\n", total_mib * 1024, avail_mib * 1024));
    d.core.lock().unwrap().mem.sample();
}

#[test]
fn test_mem_runs_and_records() {
    let d = Daemon::start("test-mem");
    set_meminfo(&d, 15591, 7330);
    d.fake.tester(
        "omarchy-oc",
        &script_lines(
            &[
                r#"{"t":0.1,"phase":"allocate","mib":5131,"passes":0,"gbps":0,"errors":0,"done":false}"#,
                r#"{"t":2,"phase":"test","mib":5131,"passes":1,"gbps":38.5,"errors":0,"done":false}"#,
                r#"{"t":60,"phase":"done","mib":5131,"passes":30,"gbps":38.1,"errors":0,"done":true,"passed":true,"interrupted":false,"summary":"5131 MiB · 30 passes · 38 GB/s"}"#,
            ],
            0,
        ),
    );
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "mem", "seconds": 60}));
    c.recv_ok();
    assert_eq!(d.core.lock().unwrap().status(1)["stress"]["kind"], json!("mem"));
    let evs = d.events_until(&mut c, "test-done", Duration::from_secs(10));
    assert_eq!(evs[1]["kind"], json!("mem"), "{evs:?}");
    assert_eq!(evs[1]["gbps"], json!(38.5));
    let done = evs.last().unwrap();
    assert_eq!(done["passed"], json!(true), "{done}");
    assert_eq!(std::fs::read_to_string(d.fake.dir.join("args")).unwrap().trim(), "stress mem --json --seconds 60");
    let p = d.profile("stock");
    assert_eq!(p["mem_test"]["passed"], json!(true), "{p}");
    assert_eq!(p["mem_test"]["detail"], json!("5131 MiB · 30 passes · 38 GB/s"));
    assert_eq!(p["cpu_test"], Value::Null, "a memory run is not a CPU verdict");
    // The memory's own last verdict, with the speed it ran at (no SMBIOS
    // in the fake: unknown).
    let st = d.core.lock().unwrap().status(1);
    assert_eq!(st["mem"]["test"]["passed"], json!(true), "{}", st["mem"]);
    assert_eq!(st["mem"]["test"]["profile"], json!("stock"));
    assert_eq!(st["mem"]["test"]["mts"], Value::Null);
    // What it covered: the buffer against the memory the OS sees; no
    // module part numbers in the fake tree (none kept, none now).
    assert_eq!(st["mem"]["test"]["mib"], json!(5131), "{}", st["mem"]);
    assert_eq!(st["mem"]["test"]["total_mib"], json!(15591));
    assert_eq!(st["mem"]["test"].get("parts"), None);
    assert_eq!(st["mem"]["parts"], json!([]));
    // A clean run over a third of the memory proves that third: partial.
    assert_eq!(st["mem"]["verdict"]["state"], json!("partial"), "{}", st["mem"]);
    assert_eq!(st["mem"]["verdict"]["changed"], Value::Null);
    let cov = st["mem"]["verdict"]["coverage"].as_f64().unwrap();
    assert!((cov - 5131.0 / 15591.0).abs() < 1e-9, "{cov}");
    assert!(!d.dirty());
}

#[test]
fn test_mem_errors_fail_and_low_memory_is_no_verdict() {
    let d = Daemon::start("test-mem-fail");
    set_meminfo(&d, 15591, 7330);
    d.fake.tester(
        "omarchy-oc",
        &script_lines(
            &[r#"{"t":9,"phase":"done","errors":2,"done":true,"passed":false,"interrupted":false,"message":"2 memory errors: first at 0x7f0000001000 (random, bits 0x80)","summary":"2 memory errors"}"#],
            1,
        ),
    );
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "mem", "seconds": 60}));
    c.recv_ok();
    let done = d.events_until(&mut c, "test-done", Duration::from_secs(10)).pop().unwrap();
    assert_eq!(done["passed"], json!(false), "{done}");
    assert_eq!(done["errors"], json!(2));
    let p = d.profile("stock");
    assert_eq!(p["mem_test"]["passed"], json!(false), "{p}");
    assert!(p["mem_test"]["detail"].as_str().unwrap().contains("0x7f0000001000"), "{p}");

    // Free memory ran low mid-run (exit 3, interrupted): no verdict, the
    // failed one stays.
    d.fake.tester(
        "omarchy-oc",
        &script_lines(
            &[r#"{"t":5,"phase":"done","errors":0,"done":true,"passed":false,"interrupted":true,"message":"stopped early: free memory fell to 900 MiB (another program needed it)"}"#],
            3,
        ),
    );
    c.send(json!({"id": 3, "cmd": "test-start", "kind": "mem", "seconds": 60}));
    c.recv_ok();
    let done = d.events_until(&mut c, "test-done", Duration::from_secs(10)).pop().unwrap();
    assert_eq!(done["recorded"], json!(false), "{done}");
    assert_eq!(done["interrupted"], json!(true));
    assert_eq!(d.profile("stock")["mem_test"]["passed"], json!(false));
    assert!(!d.dirty());

    // Too little free memory to size a buffer: refused before it starts.
    set_meminfo(&d, 15591, 2000);
    c.send(json!({"id": 4, "cmd": "test-start", "kind": "mem", "seconds": 60}));
    let r = c.recv().unwrap();
    assert_eq!(r["ok"], json!(false), "{r}");
    assert!(r["error"].as_str().unwrap().contains("not enough free memory"), "{r}");
    assert_eq!(d.core.lock().unwrap().status(1)["stress"], Value::Null);
}

// The memory test offers itself to the kernel's OOM killer, and then read
// as memory that fails.
#[test]
fn a_tester_killed_from_outside_is_no_verdict() {
    let d = Daemon::start("test-killed");
    set_meminfo(&d, 15591, 7330);
    d.fake.tester("omarchy-oc", "echo '{\"t\":4,\"phase\":\"test\",\"errors\":0,\"done\":false}'\nkill -9 $$\n");
    let mut c = d.connect();
    subscribe(&mut c);
    c.send(json!({"id": 2, "cmd": "test-start", "kind": "mem", "seconds": 60}));
    c.recv_ok();
    let done = d.events_until(&mut c, "test-done", Duration::from_secs(10)).pop().unwrap();
    assert_eq!((&done["interrupted"], &done["recorded"]), (&json!(true), &json!(false)), "{done}");
    assert!(done["detail"].as_str().unwrap().contains("killed"), "{done}");
    let st = d.core.lock().unwrap().status(1);
    assert_eq!((&st["mem"]["test"], &st["mem"]["verdict"]["state"]), (&Value::Null, &json!("untested")));
    assert_eq!(d.profile("stock")["mem_test"], Value::Null);
}

/// The metrics listener stays where it came up until a restart: an address
/// asked for later is not served yet, and the reply says so.
#[test]
fn a_second_metrics_address_is_not_said_to_be_served() {
    let d = Daemon::start("metrics-listen");
    let mut c = d.connect();
    let free = [(); 2].map(|_| std::net::TcpListener::bind("127.0.0.1:0").unwrap());
    let [first, second] = free.map(|l| l.local_addr().unwrap().to_string());
    c.send(json!({"id": 1, "cmd": "metrics", "http": true, "listen": first}));
    let on = c.recv_ok()["result"].clone();
    assert_eq!((&on["serving"], &on["note"]), (&json!(true), &json!("")), "{on}");
    std::net::TcpStream::connect(&first).unwrap();
    c.send(json!({"id": 2, "cmd": "metrics", "listen": second}));
    let moved = c.recv_ok()["result"].clone();
    assert!(std::net::TcpStream::connect(&second).is_err() && std::net::TcpStream::connect(&first).is_ok());
    assert!(moved["note"].as_str().unwrap().contains(&first), "nothing listens on {second}: {moved}");
}
