//! omarchy-oc: control the omarchy-ocd overclocking daemon, and run
//! stability tests.

use omarchy_oc::stress;
use omarchy_oc::util::live_file;
use serde_json::{Value, json};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const HELP: &str = "omarchy-oc: overclocking and tuning (CPU, SMU, GPU, memory, platform, fans)

  omarchy-oc                          one-line summary
  omarchy-oc status [--json]          live readings and current settings
  omarchy-oc info [--json]            hardware details (CPU, GPU, DIMMs, board, firmware)
  omarchy-oc timings [--json]         memory clock and primary timings (memory controller)
  omarchy-oc watch                    live monitor (Ctrl-C to quit)

profiles
  omarchy-oc profiles                 list profiles (stock eco balanced performance max + yours)
  omarchy-oc apply <profile> [--keep] apply; risky settings revert unless confirmed
  omarchy-oc confirm | revert         keep or drop pending settings
  omarchy-oc show <profile>           print a profile's settings
  omarchy-oc set <profile> <key> <value|stock>
                                      e.g. set custom smu.co_all -15
                                           set custom smu.co_cores.2 -20
                                           set custom gpu.power_w 190
                                           set custom cpu.max_mhz 4800
  omarchy-oc keys                     every settable key with its current range
  omarchy-oc copy <from> <to> | rename <from> <to> | delete <profile>
  omarchy-oc edit <profile>           edit as JSON in $EDITOR
  omarchy-oc export <profile> [file]  | import <file> [name]

automation
  omarchy-oc boot on|off              apply the chosen profile at boot (an overclock only once kept)
  omarchy-oc base <profile>           choose the boot profile without applying it
                                      (an apply by hand also chooses it)
  omarchy-oc auto on|off              switch profiles by running programs
  omarchy-oc rule add <matcher> <profile>   matcher: process:<glob> | steam-game | gamemode
  omarchy-oc rule del <n> | rules
  omarchy-oc watchdog [--on|--off] [--cpu-max C] [--gpu-max C] [--vram-max C]
                      [--seconds N] [--fallback P] [--errors on|off]
  omarchy-oc confirm-time <seconds>
  omarchy-oc metrics [--http on|off] [--listen 127.0.0.1:9877] | metrics print

stability
  omarchy-oc stress cpu [--seconds N] [--per-core] [--core-seconds N] [--load light|heavy] [--json]
                                      --load: each core alone runs light bursty
                                      scalar/SSE work with idle gaps (default)
                                      or the all-core AVX-512/AVX2 FMA blocks
  omarchy-oc stress gpu [--seconds N] [--mode compute|vram|mixed] [--json]
  omarchy-oc stress mem [--seconds N] [--mib M] [--json]
                                      M defaults to 70 % of free memory
  omarchy-oc stress all [--seconds N] [--json]
  omarchy-oc csv [file] [--seconds N]  export the metric history (1 h kept)

curve optimizer search (candidate per-core offsets; hours)
  omarchy-oc optimize [status] [--json]
  omarchy-oc optimize start [--floor -30] [--step 5] [--seconds 120]
                      [--confirm-seconds 300] [--final-seconds 600] [--cores 0,2]
                      [--margin 1]    steps back from the deepest pass (0-3)
                                      result in profile auto-co: a candidate,
                                      per-core untested (apply it, then test it)
  omarchy-oc optimize stop | resume   stop puts the profile from before back
  omarchy-oc probe                    SMU / PM table diagnostics";

fn run_dir() -> PathBuf {
    PathBuf::from(std::env::var("OMARCHY_OC_RUN").unwrap_or_else(|_| "/run/omarchy-oc".into()))
}

fn die(msg: &str) -> ! {
    eprintln!("omarchy-oc: {msg}");
    std::process::exit(1)
}

fn try_call(req: Value) -> Result<Value, String> {
    let sock = run_dir().join("control.sock");
    let mut s = UnixStream::connect(&sock).map_err(|e| match e.kind() {
        std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused => "daemon not running (systemctl status omarchy-ocd)".to_string(),
        std::io::ErrorKind::PermissionDenied => "permission denied on the control socket (are you in the wheel group?)".to_string(),
        _ => format!("cannot reach daemon: {e}"),
    })?;
    let _ = s.set_read_timeout(Some(Duration::from_secs(30)));
    s.write_all(format!("{req}\n").as_bytes()).map_err(|e| format!("send failed: {e}"))?;
    let mut line = String::new();
    BufReader::new(s).read_line(&mut line).map_err(|e| format!("no reply: {e}"))?;
    let reply: Value = serde_json::from_str(&line).map_err(|_| "garbled reply from daemon".to_string())?;
    if reply["ok"] != json!(true) {
        return Err(reply["error"].as_str().unwrap_or("request failed").to_string());
    }
    Ok(reply["result"].clone())
}

fn call(req: Value) -> Value {
    try_call(req).unwrap_or_else(|e| die(&e))
}

/// The daemon's status now. The file it writes once a second serves those
/// who may not use its socket.
fn read_status() -> Value {
    try_call(json!({"cmd": "status"})).unwrap_or_else(|e| {
        live_file(&run_dir().join("status.json")).and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_else(|| die(&e))
    })
}

/// What the daemon says of an apply: what did not go on, and its notes.
fn show_report(r: &Value) {
    let lines = |k: &str| r["report"][k].as_array().cloned().unwrap_or_default();
    for e in lines("errors") {
        eprintln!("  error: {}", e.as_str().unwrap_or(""));
    }
    for n in lines("notes") {
        println!("  note: {}", n.as_str().unwrap_or(""));
    }
}

/// The reply to a changed profile: the running one was applied with it.
fn show_reapplied(r: &Value, done: &str) {
    show_report(r);
    if r["kind"] == "confirm" {
        println!("{done}; it stays until reboot and confirms by itself if the machine stays up.");
    } else if r["pending"] == json!(true) {
        println!("{done}; confirm within the revert window: omarchy-oc confirm");
    }
}

/// Keep the settings on trial; an error when the daemon kept nothing.
fn keep() {
    let r = call(json!({"cmd": "confirm"}));
    if r["kept"] == json!(false) {
        die(&format!("\"{}\" stays on but is not kept: the SMU refused part of it", r["profile"].as_str().unwrap_or("")));
    }
}

/// status `mem.timings` as the CLI prints it (umc.rs); nothing from a
/// daemon too old to send it.
fn timing_lines(t: &Value) -> Vec<String> {
    if t.is_null() {
        return Vec::new();
    }
    serde_json::from_value::<omarchy_oc::umc::Timings>(t.clone()).map(|v| omarchy_oc::umc::lines(&v)).unwrap_or_default()
}

fn f(v: &Value, d: usize) -> String {
    v.as_f64().map(|x| format!("{x:.d$}")).unwrap_or_else(|| "—".into())
}

fn summary(st: &Value) -> String {
    let c = &st["cpu"]["reading"];
    let g = &st["gpu"]["reading"];
    let pend = if st["pending"].is_null() { String::new() } else { format!(" (unconfirmed, {}s)", st["pending"]["remaining"]) };
    format!(
        "{}{pend} | CPU {} MHz {}°C {} W | GPU {} MHz {}°C {} W",
        st["active"].as_str().unwrap_or("?"),
        f(&c["mhz_max"], 0),
        f(&c["temp"], 0),
        f(&c["package_w"], 0),
        f(&g["act_mhz"], 0),
        f(&g["temp"], 0),
        f(&g["power_w"], 0)
    )
}

fn show_status(st: &Value) {
    let s = |v: &Value| v.as_str().unwrap_or("").to_string();
    println!("profile {}   base {}   daemon {}", s(&st["active"]), s(&st["base"]), s(&st["version"]));
    if !st["pending"].is_null() {
        let p = &st["pending"];
        if p["kind"] == "confirm" {
            let stays: Vec<&str> = p["stays"].as_array().into_iter().flatten().filter_map(Value::as_str).map(omarchy_oc::smu::limit_label).collect();
            println!("  ! {} stays until reboot; confirms in {} s if the machine stays up (omarchy-oc confirm)", stays.join(", "), p["remaining"]);
        } else {
            println!("  ! unconfirmed: reverts to \"{}\" in {} s (omarchy-oc confirm)", s(&p["previous"]), p["remaining"]);
        }
    }
    if let Some(a) = st["alert"].as_str() {
        println!("  ! {a}");
    }
    if !s(&st["message"]).is_empty() {
        println!("  {}", s(&st["message"]));
    }
    let c = &st["cpu"];
    let r = &c["reading"];
    let k = &c["knobs"];
    println!("\ncpu  {}", s(&c["model"]));
    println!(
        "  {} °C   {} W package   {} W cores   util {} %   avg {} / max {} MHz",
        f(&r["temp"], 1),
        f(&r["package_w"], 1),
        f(&r["core_w"], 1),
        f(&r["util"], 0),
        f(&r["mhz_avg"], 0),
        f(&r["mhz_max"], 0)
    );
    println!(
        "  pstate {}  governor {}  epp {}  boost {}  smt {}  freq {}–{} MHz (hw {}–{})",
        s(&k["pstate_mode"]),
        s(&k["governor"]),
        s(&k["epp"]),
        k["boost"],
        s(&k["smt"]),
        f(&k["min_mhz"], 0),
        f(&k["max_mhz"], 0),
        f(&k["hw_min_mhz"], 0),
        f(&k["hw_max_mhz"], 0)
    );
    let l = &st["smu"]["limits"];
    if !l.is_null() {
        println!(
            "  smu  STAPM {}/{} W  fast {}/{} W  slow {}/{} W  TDC {}/{} A  EDC {}/{} A  Tctl {}/{} °C",
            f(&l["stapm_value"], 1),
            f(&l["stapm_limit"], 0),
            f(&l["fast_value"], 1),
            f(&l["fast_limit"], 0),
            f(&l["slow_value"], 1),
            f(&l["slow_limit"], 0),
            f(&l["tdc_value"], 1),
            f(&l["tdc_limit"], 0),
            f(&l["edc_value"], 1),
            f(&l["edc_limit"], 0),
            f(&l["tctl_value"], 1),
            f(&l["tctl_limit"], 0)
        );
    } else if st["caps"]["smu"] == json!(true) {
        println!("  smu  available (PM table unreadable: {})", s(&st["caps"]["pm_error"]));
    } else {
        println!("  smu  unavailable: {}", s(&st["caps"]["smu_error"]));
    }
    if let Some(nr) = st["smu"]["needs_reboot"].as_array().filter(|a| !a.is_empty()) {
        println!("  smu  reboot to restore stock: {}", nr.iter().filter_map(|x| x.as_str()).collect::<Vec<_>>().join(", "));
    }
    let g = &st["gpu"];
    if !g.is_null() {
        let r = &g["reading"];
        let k = &g["knobs"];
        println!("\ngpu  {}", s(&g["name"]));
        println!(
            "  {} MHz (req {})  {} °C  vram {} °C  {} W  busy {} %  vram used {} MiB  {} mV",
            f(&r["act_mhz"], 0),
            f(&r["cur_mhz"], 0),
            f(&r["temp"], 0),
            f(&r["vram_temp"], 0),
            f(&r["power_w"], 1),
            f(&r["busy"], 0),
            f(&r["vram_used_mib"], 0),
            f(&r["voltage_mv"], 0)
        );
        println!(
            "  freq {}–{} MHz (hw {}–{})  PL1 {} W / {} ms  profile {}",
            f(&k["min_mhz"], 0),
            f(&k["max_mhz"], 0),
            f(&k["rpn_mhz"], 0),
            f(&k["rp0_mhz"], 0),
            f(&k["power_w"], 0),
            f(&k["power_window_ms"], 0),
            s(&k["power_profile"])
        );
        if r["throttled"] == json!(true) {
            println!("  throttled: {}", r["throttle_reasons"]);
        }
        if let Some(ps) = g["procs"].as_array().filter(|a| !a.is_empty()) {
            let top: Vec<String> = ps.iter().take(5).map(|p| format!("{} {}% {} MiB", s(&p["name"]), f(&p["busy"], 0), f(&p["vram_mib"], 0))).collect();
            println!("  clients: {}", top.join(" · "));
        }
    }
    let m = &st["mem"]["reading"];
    println!("\nmemory  {} %", f(&m["used_pct"], 0));
    for l in timing_lines(&st["mem"]["timings"]) {
        println!("  {l}");
    }
    if let Some(ds) = m["dimm_temps"].as_array() {
        for d in ds {
            println!("  {} {} °C", s(&d["dimm"]), f(&d["temp"], 1));
        }
    }
    let pk = &st["platform"]["knobs"];
    println!("\nplatform  aspm {}", s(&pk["aspm"]));
    if let Some(ts) = st["platform"]["reading"]["temps"].as_array() {
        let line: Vec<String> = ts.iter().map(|t| format!("{} {} {}°", s(&t["chip"]), s(&t["sensor"]), f(&t["temp"], 0))).collect();
        println!("  {}", line.join(" · "));
    }
    let fans = &st["fans"];
    if fans["available"] == json!(true) {
        let line: Vec<String> = fans["fans"].as_array().map(|a| a.iter().map(|x| format!("{} {}", s(&x["label"]), x["rpm"])).collect()).unwrap_or_default();
        println!("\nfans  profile {}  {}", s(&fans["profile"]), line.join(" · "));
    }
    println!("\nhealth  machine checks {}  gpu hangs {}", st["health"]["mce"], st["health"]["gpu_hangs"]);
}

fn profile_tags(p: &Value) -> Vec<String> {
    let mut tags = Vec::new();
    if p["builtin"] == json!(true) {
        tags.push("built-in".to_string());
    }
    if p["risky"] == json!(true) {
        tags.push(if p["confirmed"] == json!(true) { "overclock, kept".into() } else { "overclock, not kept".into() });
    }
    // The newest CPU run by its kind, and a per-core pass an all-core
    // run came after (it still counts for Curve Optimizer).
    let cpu_label = if p["cpu_test"]["kind"] == json!("cpu-per-core") { "per-core cpu test" } else { "cpu test" };
    let older_per_core = if p["cpu_test"]["kind"] == json!("cpu-per-core") { "-" } else { "cpu_per_core_test" };
    for (k, label) in [("cpu_test", cpu_label), (older_per_core, "per-core cpu test"), ("gpu_test", "gpu test")] {
        if !p[k].is_null() {
            tags.push(format!("{label} {}", if p[k]["passed"] == json!(true) { "passed" } else { "FAILED" }));
        }
    }
    if p["crashes"].as_u64().unwrap_or(0) > 0 {
        tags.push(format!("{} crash(es)", p["crashes"]));
    }
    tags
}

fn profiles(st: &Value) {
    for p in st["profiles"].as_array().cloned().unwrap_or_default() {
        let mark = if st["active"] == p["name"] { "*" } else { " " };
        println!("{mark} {:<14} {}", p["name"].as_str().unwrap_or(""), profile_tags(&p).join(", "));
    }
}

fn keys() {
    println!(
        "cpu.pstate_mode     active | passive | guided
cpu.governor        performance | powersave (passive: schedutil, ondemand, …)
cpu.epp             performance | balance_performance | balance_power | power
cpu.boost           true | false
cpu.min_mhz         MHz
cpu.max_mhz         MHz (all cores)
cpu.max_mhz_dense   MHz (compact Zen 4c cores only)
cpu.smt             true | false
cpu.idle_max        deepest C-state allowed: POLL | C1 | C2 | C3
smu.stapm_w         sustained power limit, W (10–200)
smu.fast_w          PPT fast limit, W
smu.slow_w          PPT slow limit, W
smu.tctl_c          temperature limit, °C (60–100)
smu.tdc_a / smu.edc_a           core current limits, A
smu.soc_tdc_a / smu.soc_edc_a   SoC current limits, A
smu.co_all          Curve Optimizer all cores (-50…30; negative = undervolt)
smu.co_cores.<n>    Curve Optimizer for physical core n
gpu.min_mhz / gpu.max_mhz   frequency range (within hardware RPn–RP0)
gpu.power_w         PL1 sustained power limit, W
gpu.power_window_ms PL1 averaging window
gpu.power_profile   base | power_saving
platform.aspm       default | performance | powersave | powersupersave
fans.profile        fan curve: silent | balanced | performance | full | custom (custom runs fans.curves)
fans.curves         own curves, role -> sensor -> [[°C, %], ...] as JSON
fans.tuning         own curves' smoothing as JSON: ramp_up (1-100 %/s), ramp_down (0.5-100 %/s), hysteresis (0-10 °C)
(value \"stock\" clears a key)"
    );
}

fn on_off(v: Option<&String>) -> bool {
    match v.map(String::as_str) {
        Some("on" | "true" | "yes" | "1") => true,
        Some("off" | "false" | "no" | "0") => false,
        _ => die("expected on or off"),
    }
}

/// The word after `name`; empty, which nothing takes, when there is none.
fn flag(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).map(|i| args.get(i + 1).cloned().unwrap_or_default())
}

/// A word that would be passed over, and the command run without it: an
/// option the help does not name, `--seconds=600` (the value is the next
/// word), or `on` after `watchdog`, which takes options only.
fn bad_word(args: &[String]) -> Option<String> {
    let known = |a: &str| a == "--inject-fault" || HELP.split(|c: char| c != '-' && !c.is_ascii_lowercase()).any(|w| w == a);
    if let Some(a) = args.iter().find(|a| a.starts_with('-') && a.parse::<f64>().is_err() && !known(a)) {
        return Some(match a.split_once('=') {
            Some((name, value)) => format!("write {name} {value}, not {a}"),
            None => format!("unknown option {a} (see omarchy-oc --help)"),
        });
    }
    let options = match (args.first()?.as_str(), args.get(1)?.as_str()) {
        ("watchdog", _) => &args[1..],
        ("stress", "cpu" | "gpu" | "mem" | "all") | ("optimize", "start") => &args[2..],
        _ => return None,
    };
    let mut words = options.iter();
    while let Some(a) = words.next() {
        if !a.starts_with("--") {
            return Some(format!("\"{a}\" is not an option (see omarchy-oc --help)"));
        }
        // The help has the value behind an option that takes one.
        if HELP.contains(&format!("{a} ")) {
            words.next();
        }
    }
    None
}

/// The number after `name`; one that cannot be read is no reason to go on
/// with another.
fn parse_number<T: std::str::FromStr>(args: &[String], name: &str) -> Result<Option<T>, String> {
    let Some(v) = flag(args, name) else { return Ok(None) };
    v.parse().map(Some).map_err(|_| format!("{name}: \"{v}\" is not a number"))
}

fn number<T: std::str::FromStr>(args: &[String], name: &str) -> Option<T> {
    parse_number(args, name).unwrap_or_else(|e| die(&e))
}

/// A finished run in a word. One stopped early without an error has not
/// passed, whatever its tester says (gpustress keeps "passed").
fn verdict(passed: bool, errors: u64, stopped: bool) -> &'static str {
    if stopped && errors == 0 { "STOPPED" } else if passed { "PASSED" } else { "FAILED" }
}

static STOP: AtomicBool = AtomicBool::new(false);
extern "C" fn on_sigint(_: libc::c_int) {
    STOP.store(true, Ordering::Relaxed);
}

/// Started by the daemon (`OMARCHY_OC_CHILD=1`): it tracks and records the
/// run itself, so the tester must not call stress-begin / stress-end.
fn daemon_child() -> bool {
    std::env::var("OMARCHY_OC_CHILD").is_ok_and(|v| v == "1")
}

/// Tell the daemon a test starts, unless the daemon started us.
fn begin_tracking(kind: &str, json_out: bool) -> Result<Value, String> {
    if daemon_child() {
        return Err("run by the daemon".into());
    }
    // The pid lets the daemon drop the run if this process dies unseen.
    let tracked = try_call(json!({"cmd": "stress-begin", "kind": kind, "pid": std::process::id()}));
    if let Err(e) = &tracked
        && !json_out
    {
        eprintln!("note: result not recorded ({e})");
    }
    tracked
}

/// What the daemon hears of a finished CPU run. An error counts on any core;
/// a pass is the profile's only when no core was left out (`--cores`).
fn cpu_end(res: &stress::Progress, every_core: bool, load: &omarchy_oc::testrun::LoadWindow) -> Value {
    let bad: Vec<String> = res.cores.iter().filter(|c| c.errors > 0).map(|c| c.core.to_string()).collect();
    let detail = if bad.is_empty() { format!("{:?}, {} blocks", res.isa, res.blocks) } else { format!("errors on core {}", bad.join(", ")) };
    json!({"cmd": "stress-end", "kind": "cpu", "passed": res.passed == Some(true), "errors": res.errors, "seconds": res.t,
           "detail": detail, "completed": every_core && res.message.as_deref() != Some("stopped before the end"), "load": load})
}

fn stress_cpu(args: &[String], json_out: bool) -> (bool, u64) {
    let seconds: f64 = number(args, "--seconds").unwrap_or(120.0);
    let per_core = args.iter().any(|a| a == "--per-core");
    let core_seconds: f64 = number(args, "--core-seconds").unwrap_or(30.0);
    let sys = omarchy_oc::util::Sys::from_env();
    let cpu = omarchy_oc::cpu::Cpu::detect(&sys);
    let mut cores: std::collections::BTreeMap<u32, Vec<u32>> = std::collections::BTreeMap::new();
    for t in &cpu.threads {
        if sys.exists(format!("/sys/devices/system/cpu/cpu{}/online", t.cpu)) && sys.read(format!("/sys/devices/system/cpu/cpu{}/online", t.cpu)).as_deref() == Some("0") {
            continue;
        }
        cores.entry(t.core).or_default().push(t.cpu);
    }
    // `--cores 2,3`: only those physical cores (the auto-optimizer's step).
    let all = cores.len();
    if let Some(list) = flag(args, "--cores") {
        let want: Vec<u32> = list.split(',').map(|s| s.trim().parse().unwrap_or_else(|_| die(&format!("--cores: \"{s}\" is not a core number")))).collect();
        cores.retain(|c, _| want.contains(c));
        if cores.is_empty() {
            die("--cores: none of those cores is online");
        }
    }
    let every_core = cores.len() == all;
    // `--load heavy|light`: the single-core phases' workload (light by
    // default: bursty scalar/SSE at top boost; the all-core phase is heavy).
    let core_load: stress::LoadMode = flag(args, "--load").map(|s| s.parse().unwrap_or_else(|e: String| die(&e))).unwrap_or_default();
    let plan = stress::Plan {
        cores: cores.into_iter().collect(),
        seconds,
        per_core,
        per_core_seconds: core_seconds,
        inject_fault: args.iter().any(|a| a == "--inject-fault"),
        core_load,
    };
    let tracked = begin_tracking("cpu", json_out);
    let stop = Arc::new(AtomicBool::new(false));
    let s2 = stop.clone();
    std::thread::spawn(move || {
        while !STOP.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(100));
        }
        s2.store(true, Ordering::Relaxed);
    });
    let mut load = omarchy_oc::testrun::LoadWindow::default();
    let res = stress::run(&plan, stop, |p| {
        let mut v = serde_json::to_value(p).unwrap_or_default();
        v["kind"] = json!("cpu");
        load.note(&v, omarchy_oc::util::now());
        if json_out {
            println!("{v}");
        } else if p.done {
            println!(
                "\ncpu: {} — {} blocks, {} errors in {:.0} s ({:?}{}){}",
                verdict(p.passed == Some(true), p.errors, p.message.as_deref() == Some("stopped before the end")),
                p.blocks,
                p.errors,
                p.t,
                p.isa,
                if per_core { format!(", {:?} load per core", core_load).to_lowercase() } else { String::new() },
                p.message.as_ref().map(|m| format!("\n  {m}")).unwrap_or_default()
            );
            for c in &p.cores {
                if per_core || c.errors > 0 {
                    println!("  core {:>2} (cpu {:?}): {} blocks, {} errors", c.core, c.cpus, c.blocks, c.errors);
                }
            }
        } else {
            print!("\r{:<10} {:>5.0} s  {:>8} blocks  {:>6.0}/s  errors {}   ", p.phase, p.t, p.blocks, p.blocks_per_s, p.errors);
            let _ = std::io::stdout().flush();
        }
    });
    let passed = res.passed == Some(true);
    if tracked.is_ok() {
        let _ = try_call(cpu_end(&res, every_core, &load));
        if passed && !every_core && !json_out {
            eprintln!("note: result not recorded (some cores were left out)");
        }
    }
    (passed, res.errors)
}

/// The memory test (memtest.rs): one pinned thread per logical CPU over a
/// buffer sized from free memory, never past what the desktop needs.
fn stress_mem(args: &[String], json_out: bool) -> (bool, u64) {
    use omarchy_oc::memtest;
    let seconds: f64 = number(args, "--seconds").unwrap_or(120.0);
    let requested: Option<u64> = number(args, "--mib");
    let tracked = begin_tracking("mem", json_out);
    // `mib`: the buffer tested, for the verdict's coverage ("5.1 of 15.2 GiB").
    let end = |passed: bool, errors: u64, secs: Option<f64>, detail: &str, completed: bool, load: Value, mib: Option<u64>| {
        if tracked.is_ok() {
            let _ = try_call(json!({"cmd": "stress-end", "kind": "mem", "passed": passed, "errors": errors, "seconds": secs,
                                    "detail": detail, "completed": completed, "load": load, "mib": mib}));
        }
    };
    let (total, avail) = memtest::meminfo().unwrap_or((0, 0));
    let mib = match memtest::size_mib(total, avail, requested) {
        Ok(m) => m,
        Err(e) => {
            // Not a verdict on the memory: nothing was tested.
            end(false, 0, None, &e, false, Value::Null, None);
            if json_out {
                println!("{}", json!({"kind": "mem", "phase": "done", "done": true, "passed": false, "interrupted": true,
                                      "errors": 0, "message": e, "summary": e}));
                std::process::exit(3);
            }
            die(&e)
        }
    };
    memtest::prefer_oom_kill();
    let plan = memtest::Plan {
        cpus: memtest::allowed_cpus().into_iter().map(Some).collect(),
        mib,
        seconds,
        inject_fault: args.iter().any(|a| a == "--inject-fault"),
        floor_mib: memtest::RUN_FLOOR_MIB,
    };
    let stop = Arc::new(AtomicBool::new(false));
    let s2 = stop.clone();
    std::thread::spawn(move || {
        while !STOP.load(Ordering::Relaxed) {
            std::thread::sleep(Duration::from_millis(100));
        }
        s2.store(true, Ordering::Relaxed);
    });
    let mut load = omarchy_oc::testrun::LoadWindow::default();
    let res = memtest::run(&plan, stop, |p| {
        let mut v = serde_json::to_value(p).unwrap_or_default();
        v["kind"] = json!("mem");
        load.note(&v, omarchy_oc::util::now());
        if json_out {
            println!("{v}");
        } else if p.done {
            println!(
                "\nmem: {} — {}{}",
                verdict(p.passed == Some(true), p.errors, p.interrupted),
                memtest::detail(p),
                p.message.as_ref().filter(|_| p.errors > 0).map(|m| format!("\n  {m}")).unwrap_or_default()
            );
            for e in &p.first_errors {
                println!("  {} (+{} MiB) {}: expected {} read {} (bits {})", e.addr, e.offset_mib, e.pattern, e.expected, e.actual, e.flipped);
            }
        } else {
            print!("\r{:<8} {:>5.0} s  {} MiB  pass {}  {:>5.1} GB/s  {:<20} errors {}   ", p.phase, p.t, p.mib, p.passes, p.gbps, p.pattern, p.errors);
            let _ = std::io::stdout().flush();
        }
    });
    let passed = res.passed == Some(true);
    end(passed, res.errors, Some(res.t), &memtest::detail(&res), !res.interrupted, serde_json::to_value(&load).unwrap_or_default(), Some(res.mib));
    if res.interrupted && res.errors == 0 && !STOP.load(Ordering::Relaxed) {
        // Free memory ran low: no verdict, and not a failure of the DIMM.
        std::process::exit(3);
    }
    (passed, res.errors)
}

fn gpustress_bin() -> PathBuf {
    if let Ok(exe) = std::env::current_exe() {
        let side = exe.with_file_name("omarchy-oc-gpustress");
        if side.exists() {
            return side;
        }
    }
    PathBuf::from("omarchy-oc-gpustress")
}

/// After a stop, SIGINT for a gpustress that does not end by itself. Ctrl-C
/// in a terminal has reached it as well, and it exits on a second signal
/// without its verdict.
fn pass_on_stop(stop: &AtomicBool, ended: &AtomicBool, pid: i32) {
    while !stop.load(Ordering::Relaxed) {
        std::thread::sleep(Duration::from_millis(100));
    }
    std::thread::sleep(Duration::from_secs(1));
    if !ended.load(Ordering::Relaxed) {
        unsafe { libc::kill(pid, libc::SIGINT) };
    }
}

/// What the daemon hears of a finished gpustress run, from its last line.
/// Without an iteration (an option it does not know) or stopped by someone
/// else, it is no result either.
fn gpu_end(last: &Value, passed: bool, stopped: bool, load: &omarchy_oc::testrun::LoadWindow) -> Value {
    let completed = !stopped && last["interrupted"] != json!(true) && last["iterations"].as_u64().unwrap_or(0) > 0;
    let detail = last["message"].as_str().map(String::from).unwrap_or_else(|| {
        format!("{} GFLOPS, {} GB/s", f(&last["gflops"], 0), f(&last["vram_gbps"], 0))
    });
    json!({"cmd": "stress-end", "kind": "gpu", "passed": passed, "errors": last["errors"].as_u64().unwrap_or(0),
           "seconds": last["t"].as_f64(), "detail": detail, "completed": completed, "load": load})
}

fn stress_gpu(args: &[String], json_out: bool) -> (bool, u64) {
    let seconds: f64 = number(args, "--seconds").unwrap_or(120.0);
    let mut cmd = std::process::Command::new(gpustress_bin());
    cmd.arg("--seconds").arg(seconds.to_string()).arg("--json").stdout(std::process::Stdio::piped());
    if let Some(m) = flag(args, "--mode") {
        cmd.arg("--mode").arg(m);
    }
    if args.iter().any(|a| a == "--inject-fault") {
        cmd.arg("--inject-fault");
    }
    // gpustress does not mind losing its reader, so it is told when this
    // process is gone.
    unsafe {
        std::os::unix::process::CommandExt::pre_exec(&mut cmd, || {
            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGINT);
            Ok(())
        });
    }
    let tracked = begin_tracking("gpu", json_out);
    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            if tracked.is_ok() {
                let _ = try_call(json!({"cmd": "stress-end", "kind": "gpu", "passed": false, "errors": 0, "completed": false, "detail": format!("could not start: {e}")}));
            }
            die(&format!("omarchy-oc-gpustress: {e}"))
        }
    };
    let (pid, ended) = (child.id() as i32, Arc::new(AtomicBool::new(false)));
    let e2 = ended.clone();
    std::thread::spawn(move || pass_on_stop(&STOP, &e2, pid));
    let word = |v: &Value| verdict(v["passed"] == json!(true), v["errors"].as_u64().unwrap_or(0), v["interrupted"] == json!(true));
    let mut last = Value::Null;
    let mut load = omarchy_oc::testrun::LoadWindow::default();
    if let Some(out) = child.stdout.take() {
        for line in BufReader::new(out).lines().map_while(Result::ok) {
            let Ok(mut v) = serde_json::from_str::<Value>(&line) else { continue };
            v["kind"] = json!("gpu");
            load.note(&v, omarchy_oc::util::now());
            if json_out {
                println!("{v}");
            } else if v["done"] == json!(true) {
                println!(
                    "\ngpu: {} — {} iterations, {} errors{}",
                    word(&v),
                    v["iterations"],
                    v["errors"],
                    v["message"].as_str().map(|m| format!("\n  {m}")).unwrap_or_default()
                );
            } else {
                print!(
                    "\r{:<8} {:>5.0} s  {:>8} iter  {} GFLOPS  {} GB/s  errors {}   ",
                    v["mode"].as_str().unwrap_or(""),
                    v["t"].as_f64().unwrap_or(0.0),
                    v["iterations"],
                    f(&v["gflops"], 0),
                    f(&v["vram_gbps"], 0),
                    v["errors"]
                );
                let _ = std::io::stdout().flush();
            }
            last = v;
        }
    }
    let status = child.wait().ok().and_then(|s| s.code()).unwrap_or(2);
    ended.store(true, Ordering::Relaxed);
    let passed = status == 0 && word(&last) == "PASSED";
    if tracked.is_ok() {
        let _ = try_call(gpu_end(&last, passed, STOP.load(Ordering::Relaxed), &load));
    }
    (passed, last["errors"].as_u64().unwrap_or(0))
}

fn watch() {
    loop {
        let st = read_status();
        print!("\x1b[2J\x1b[H");
        show_status(&st);
        let _ = std::io::stdout().flush();
        std::thread::sleep(Duration::from_secs(1));
    }
}

fn co(v: &Value) -> String {
    match v.as_i64() {
        Some(0) => "0".into(),
        Some(n) if n < 0 => format!("−{}", -n),
        Some(n) => format!("+{n}"),
        None => "—".into(),
    }
}

fn span(secs: f64) -> String {
    let m = (secs / 60.0).round() as i64;
    if m >= 60 { format!("{} h {} min", m / 60, m % 60) } else { format!("{m} min") }
}

/// `omarchy-oc optimize ...`: the daemon runs the search (status.optimize).
fn optimize(rest: &[String], json_out: bool) {
    let sub = rest.first().map(String::as_str).filter(|s| !s.starts_with("--")).unwrap_or("status");
    let o = match sub {
        "start" => {
            let mut req = json!({"cmd": "optimize-start"});
            for (fl, key) in [("--floor", "floor"), ("--step", "step"), ("--seconds", "seconds"), ("--confirm-seconds", "confirm_seconds"), ("--final-seconds", "final_seconds"), ("--margin", "margin")] {
                if let Some(v) = number::<i64>(rest, fl) {
                    req[key] = json!(v);
                }
            }
            if let Some(list) = flag(rest, "--cores") {
                let cores: Vec<u32> = list.split(',').map(|c| c.trim().parse().unwrap_or_else(|_| die(&format!("--cores: \"{c}\" is not a core number")))).collect();
                req["cores"] = json!(cores);
            }
            call(req)
        }
        "stop" => call(json!({"cmd": "optimize-stop"})),
        "resume" => call(json!({"cmd": "optimize-resume"})),
        "status" => call(json!({"cmd": "optimize-status"})),
        _ => die("optimize [status] | start | stop | resume"),
    };
    if json_out {
        println!("{}", serde_json::to_string_pretty(&o).unwrap_or_default());
        return;
    }
    let state = o["state"].as_str().unwrap_or("?");
    if state == "idle" {
        println!("No Curve Optimizer search yet. With the defaults it takes up to {} (omarchy-oc optimize start).", span(o["estimate"].as_f64().unwrap_or(0.0)));
        return;
    }
    let mut head = format!("Curve Optimizer search: {state} (from \"{}\")", o["from"].as_str().unwrap_or(""));
    let cur = &o["current"];
    if !cur.is_null() {
        let what = if cur["core"].is_null() { "all cores together".to_string() } else { format!("core {} at {}", cur["core"], co(&cur["offset"])) };
        head.push_str(&format!(" · {what} ({}, {} of {} s)", cur["phase"].as_str().unwrap_or(""), cur["elapsed"], cur["seconds"]));
    }
    if o["eta"].as_f64().unwrap_or(0.0) > 0.0 {
        head.push_str(&format!(" · up to {} left", span(o["eta"].as_f64().unwrap_or(0.0))));
    }
    println!("{head}");
    let found = search_result(&o, &read_status()["profiles"]);
    let holds = found.as_ref().is_none_or(|(holds, _)| *holds);
    if let Some(m) = o["message"].as_str().filter(|m| holds && !m.is_empty()) {
        println!("  {m}");
    }
    for c in o["cores"].as_array().cloned().unwrap_or_default() {
        let tried: Vec<String> = c["trials"]
            .as_array()
            .cloned()
            .unwrap_or_default()
            .iter()
            .map(|t| format!("{}{}{}", co(&t["offset"]), if t["passed"] == json!(true) { "✓" } else { "✗" }, if t["crashed"] == json!(true) { "(crash)" } else { "" }))
            .collect();
        println!("  core {:>2}  {:<8} {:>4}   {}", c["core"], c["state"].as_str().unwrap_or(""), co(&c["offset"]), tried.join(" "));
    }
    if let Some((_, line)) = found {
        println!("{line}");
    }
}

/// What a finished search left, and whether its own message ("… per-core
/// untested") still holds. `profiles` is the status' list.
fn search_result(o: &Value, profiles: &Value) -> Option<(bool, String)> {
    let list: Vec<String> = o["result"].as_object()?.iter().map(|(k, v)| format!("{k}:{}", co(v))).collect();
    let (list, p) = (list.join(" "), o["profile"].as_str().unwrap_or(""));
    let Some(saved) = profiles.as_array().and_then(|l| l.iter().find(|x| x["name"] == p)) else {
        return Some((false, format!("Candidate offsets: {list}. \"{p}\" no longer exists.")));
    };
    let tested = saved["cpu_per_core_test"]["passed"].as_bool();
    let next = match tested {
        Some(true) => String::new(),
        Some(false) => " The per-core test FAILED on them.".into(),
        None => format!(" Per-core untested: apply it (omarchy-oc apply {p}), keep it, then run the per-core test."),
    };
    Some((tested.is_none(), format!("Candidate offsets in \"{p}\": {list}.{next}")))
}

/// `set <profile> <key> <value>`: all three, as the daemon reads an empty
/// value as "stock".
fn set_request(rest: &[String]) -> Option<Value> {
    Some(json!({"cmd": "set", "profile": rest.first()?, "key": rest.get(1)?, "value": rest.get(2)?}))
}

/// $EDITOR may carry options (Omarchy sets `omarchy-launch-editor
/// --inline`), so it goes through a shell, as with git.
fn run_editor(editor: &str, file: &Path) -> bool {
    std::process::Command::new("sh").args(["-c", &format!("{editor} \"$1\""), "sh"]).arg(file).status().is_ok_and(|s| s.success())
}

/// Save what the editor left in `tmp`; the file goes only once the daemon
/// has taken it.
fn save_edit(tmp: &Path, save: impl FnOnce(Value) -> Result<Value, String>) -> Result<Value, String> {
    let r = serde_json::from_slice(&std::fs::read(tmp).unwrap_or_default())
        .map_err(|_| "not valid JSON; nothing saved".to_string())
        .and_then(save)
        .map_err(|e| format!("{e} (your text is still in {})", tmp.display()))?;
    let _ = std::fs::remove_file(tmp);
    Ok(r)
}

/// `omarchy-oc csv | head`: end with the reader, as other commands do. Rust
/// ignores SIGPIPE, and then the next print is a panic. (Writes to the
/// daemon's socket raise no signal.)
fn end_with_the_reader() {
    unsafe { libc::signal(libc::SIGPIPE, libc::SIG_DFL) };
}

fn main() {
    end_with_the_reader();
    command(&std::env::args().skip(1).collect::<Vec<_>>());
}

fn command(args: &[String]) {
    let cmd = args.first().cloned().unwrap_or_default();
    let rest = &args[args.len().min(1)..];
    let json_out = args.iter().any(|a| a == "--json");
    // Also after a command: whoever asks for help does not want it run.
    if cmd == "help" || args.iter().any(|a| a == "-h" || a == "--help") {
        return println!("{HELP}");
    }
    if let Some(e) = bad_word(args) {
        die(&e);
    }
    match cmd.as_str() {
        "" => println!("{}", summary(&read_status())),
        "status" => {
            let st = read_status();
            if json_out { println!("{}", serde_json::to_string_pretty(&st).unwrap_or_default()) } else { show_status(&st) }
        }
        "info" => {
            let info: Value = std::fs::read(run_dir().join("info.json"))
                .ok()
                .and_then(|b| serde_json::from_slice(&b).ok())
                .unwrap_or_else(|| call(json!({"cmd": "info"})));
            println!("{}", serde_json::to_string_pretty(&info).unwrap_or_default());
        }
        "timings" => {
            let t = read_status()["mem"]["timings"].clone();
            if json_out { println!("{}", serde_json::to_string_pretty(&t).unwrap_or_default()) } else { timing_lines(&t).iter().for_each(|l| println!("{l}")) }
        }
        "watch" => watch(),
        "profiles" => profiles(&read_status()),
        "keys" => keys(),
        "apply" => {
            let p = rest.first().unwrap_or_else(|| die("apply <profile>"));
            let r = call(json!({"cmd": "apply", "profile": p}));
            for c in r["report"]["changed"].as_array().cloned().unwrap_or_default() {
                println!("  {}", c.as_str().unwrap_or(""));
            }
            show_report(&r);
            if r["pending"] == json!(true) {
                if rest.iter().any(|a| a == "--keep") {
                    keep();
                    println!("Applied and kept \"{p}\".");
                } else if r["kind"] == "confirm" {
                    // The notes above say what stays and when it confirms.
                    println!("Applied \"{p}\".");
                } else {
                    let st = read_status();
                    println!("Applied \"{p}\". These are overclock settings: run `omarchy-oc confirm` within {} s to keep them, or they revert.", st["confirm_seconds"]);
                }
            } else {
                println!("Applied \"{p}\".");
            }
        }
        "confirm" => {
            keep();
            println!("Kept.");
        }
        "revert" => {
            let r = call(json!({"cmd": "revert"}));
            println!("Reverted.");
            show_report(&r);
        }
        "show" => {
            let p = rest.first().unwrap_or_else(|| die("show <profile>"));
            let r = call(json!({"cmd": "export", "profile": p}));
            println!("{}", serde_json::to_string_pretty(&r["tune"]).unwrap_or_default());
        }
        "set" => {
            let r = call(set_request(rest).unwrap_or_else(|| die("set <profile> <key> <value|stock>")));
            show_reapplied(&r, "Set and re-applied");
        }
        "copy" | "rename" => {
            let (Some(a), Some(b)) = (rest.first(), rest.get(1)) else { die(&format!("{cmd} <from> <to>")) };
            call(json!({"cmd": cmd, "from": a, "to": b}));
        }
        "delete" => {
            let p = rest.first().unwrap_or_else(|| die("delete <profile>"));
            call(json!({"cmd": "delete", "profile": p}));
        }
        "export" => {
            let p = rest.first().unwrap_or_else(|| die("export <profile> [file]"));
            let r = serde_json::to_string_pretty(&call(json!({"cmd": "export", "profile": p}))).unwrap_or_default();
            match rest.get(1).filter(|a| !a.starts_with("--")) {
                Some(file) => std::fs::write(file, r + "\n").unwrap_or_else(|e| die(&e.to_string())),
                None => println!("{r}"),
            }
        }
        "import" => {
            let file = rest.first().unwrap_or_else(|| die("import <file> [name]"));
            let v: Value = serde_json::from_slice(&std::fs::read(file).unwrap_or_else(|e| die(&e.to_string()))).unwrap_or_else(|_| die("not JSON"));
            let name = rest.get(1).cloned().or_else(|| v["name"].as_str().map(String::from)).unwrap_or_else(|| die("name it: import <file> <name>"));
            let tune = if v.get("tune").is_some() { v["tune"].clone() } else { v };
            let r = call(json!({"cmd": "save", "profile": name, "tune": tune}));
            println!("Imported \"{name}\".");
            show_reapplied(&r, "Re-applied");
        }
        "edit" => {
            let p = rest.first().unwrap_or_else(|| die("edit <profile>"));
            let r = call(json!({"cmd": "export", "profile": p}));
            let tmp = std::env::temp_dir().join(format!("omarchy-oc-{p}-{}.json", std::process::id()));
            std::fs::write(&tmp, serde_json::to_string_pretty(&r["tune"]).unwrap_or_default()).unwrap_or_else(|e| die(&e.to_string()));
            if !run_editor(&std::env::var("EDITOR").unwrap_or_else(|_| "nvim".into()), &tmp) {
                die("editor failed");
            }
            let r = save_edit(&tmp, |tune| try_call(json!({"cmd": "save", "profile": p, "tune": tune}))).unwrap_or_else(|e| die(&e));
            println!("Saved \"{p}\".");
            show_reapplied(&r, "Re-applied");
        }
        "boot" => {
            call(json!({"cmd": "boot", "enabled": on_off(rest.first())}));
        }
        "base" => {
            let p = rest.first().unwrap_or_else(|| die("base <profile>"));
            let r = call(json!({"cmd": "base", "profile": p}));
            println!("Boot profile: \"{p}\" (nothing applied now).");
            if r["boot_ready"] == json!(false) {
                println!("Not kept yet: it applies at boot only after `omarchy-oc apply {p}` and confirm.");
            }
        }
        "auto" => {
            call(json!({"cmd": "auto", "enabled": on_off(rest.first())}));
        }
        "rules" => {
            for (i, r) in read_status()["rules"].as_array().cloned().unwrap_or_default().iter().enumerate() {
                println!("{i}: {} -> {}", r["matcher"].as_str().unwrap_or(""), r["profile"].as_str().unwrap_or(""));
            }
        }
        "rule" => match rest.first().map(String::as_str) {
            Some("add") => {
                let (Some(m), Some(p)) = (rest.get(1), rest.get(2)) else { die("rule add <matcher> <profile>") };
                call(json!({"cmd": "rule-add", "matcher": m, "profile": p}));
            }
            Some("del") => {
                let i: u64 = rest.get(1).and_then(|s| s.parse().ok()).unwrap_or_else(|| die("rule del <n>"));
                call(json!({"cmd": "rule-del", "index": i}));
            }
            _ => die("rule add|del"),
        },
        "watchdog" => {
            let mut req = json!({"cmd": "watchdog"});
            if rest.iter().any(|a| a == "--on") {
                req["enabled"] = json!(true);
            }
            if rest.iter().any(|a| a == "--off") {
                req["enabled"] = json!(false);
            }
            for (fl, key) in [("--cpu-max", "cpu_max_c"), ("--gpu-max", "gpu_max_c"), ("--vram-max", "vram_max_c"), ("--seconds", "seconds")] {
                if let Some(v) = number::<f64>(rest, fl) {
                    req[key] = if key == "seconds" { json!(v as u64) } else { json!(v) };
                }
            }
            if let Some(v) = flag(rest, "--fallback") {
                req["fallback"] = json!(v);
            }
            if let Some(v) = flag(rest, "--errors") {
                req["on_errors"] = json!(on_off(Some(&v)));
            }
            println!("{}", serde_json::to_string_pretty(&call(req)).unwrap_or_default());
        }
        "confirm-time" => {
            let s: u64 = rest.first().and_then(|s| s.parse().ok()).unwrap_or_else(|| die("confirm-time <seconds>"));
            call(json!({"cmd": "confirm-seconds", "seconds": s}));
        }
        "metrics" => {
            if rest.first().map(String::as_str) == Some("print") {
                let live = live_file(&run_dir().join("metrics.prom")).unwrap_or_else(|| die("no live metrics (systemctl status omarchy-ocd)"));
                print!("{}", String::from_utf8_lossy(&live));
            } else {
                let mut req = json!({"cmd": "metrics"});
                if let Some(v) = flag(rest, "--http") {
                    req["http"] = json!(on_off(Some(&v)));
                }
                if let Some(v) = flag(rest, "--listen") {
                    req["listen"] = json!(v);
                }
                println!("{}", serde_json::to_string_pretty(&call(req)).unwrap_or_default());
            }
        }
        "csv" => {
            let mut req = json!({"cmd": "csv"});
            if let Some(s) = number::<f64>(rest, "--seconds") {
                req["seconds"] = json!(s);
            }
            let csv = call(req).as_str().unwrap_or("").to_string();
            match rest.first().filter(|a| !a.starts_with("--")) {
                Some(file) => {
                    std::fs::write(file, &csv).unwrap_or_else(|e| die(&e.to_string()));
                    println!("Wrote {} rows to {file}", csv.lines().count().saturating_sub(1));
                }
                None => print!("{csv}"),
            }
        }
        "optimize" => optimize(rest, json_out),
        "probe" => println!("{}", serde_json::to_string_pretty(&call(json!({"cmd": "probe"}))).unwrap_or_default()),
        "stress" => {
            unsafe {
                libc::signal(libc::SIGINT, on_sigint as *const () as libc::sighandler_t);
                libc::signal(libc::SIGTERM, on_sigint as *const () as libc::sighandler_t);
            }
            let kind = rest.first().map(String::as_str).unwrap_or("cpu");
            let (ok, _) = match kind {
                "cpu" => stress_cpu(rest, json_out),
                "gpu" => stress_gpu(rest, json_out),
                "mem" => stress_mem(rest, json_out),
                "all" => {
                    let (a, e1) = stress_cpu(rest, json_out);
                    if STOP.load(Ordering::Relaxed) {
                        (false, e1)
                    } else {
                        let (b, e2) = stress_gpu(rest, json_out);
                        (a && b, e1 + e2)
                    }
                }
                _ => die("stress cpu|gpu|mem|all"),
            };
            std::process::exit(if ok { 0 } else { 1 });
        }
        other => die(&format!("unknown command \"{other}\" (see omarchy-oc --help)")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(line: &str) -> Vec<String> {
        line.split_whitespace().map(String::from).collect()
    }

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("omarchy-oc-cli-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    /// `args` as a command in a process of its own (this binary once more,
    /// at the test `name`), with `answer` for the daemon (null: refused):
    /// what it prints and its exit code. The test itself starts with
    /// `if is_command() { return }`.
    fn says(name: &str, args: &[&str], answer: fn(&str) -> Value) -> String {
        static CALLS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let d = dir(&format!("says-{}", CALLS.fetch_add(1, Ordering::Relaxed)));
        std::fs::write(d.join("status.json"), r#"{"active": "a second ago"}"#).unwrap();
        let socket = std::os::unix::net::UnixListener::bind(d.join("control.sock")).unwrap();
        std::thread::spawn(move || {
            for mut s in socket.incoming().map_while(Result::ok) {
                let mut req = String::new();
                let _ = BufReader::new(&s).read_line(&mut req);
                let req: Value = serde_json::from_str(&req).unwrap();
                let r = answer(req["cmd"].as_str().unwrap());
                let _ = writeln!(s, "{}", json!({"ok": !r.is_null(), "result": r}));
            }
        });
        let out = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", &format!("tests::{name}"), "--nocapture"])
            .envs([("OC_TEST_COMMAND", args.join("\n")), ("OMARCHY_OC_RUN", d.display().to_string()), ("EDITOR", "true".into())])
            .output()
            .unwrap();
        std::fs::remove_dir_all(&d).unwrap();
        format!("{}exit {}", String::from_utf8([out.stdout, out.stderr].concat()).unwrap(), out.status.code().unwrap())
    }

    fn is_command() -> bool {
        let Ok(args) = std::env::var("OC_TEST_COMMAND") else { return false };
        assert!(std::env::var_os("OMARCHY_OC_RUN").is_some(), "never the real daemon");
        command(&args.lines().map(String::from).collect::<Vec<_>>());
        true
    }

    // Only `apply` named what the daemon could not put on, and only `apply`
    // and `set` said that it all goes back unless it is kept.
    #[test]
    fn every_apply_says_what_failed_and_what_is_on_trial() {
        if is_command() {
            return;
        }
        let file = dir("import").join("mine.json");
        std::fs::write(&file, "{}").unwrap();
        for args in [vec!["apply", "mine"], vec!["set", "mine", "smu.fast_w", "100"], vec!["edit", "mine"], vec!["import", file.to_str().unwrap(), "mine"], vec!["revert"]] {
            let out = says("every_apply_says_what_failed_and_what_is_on_trial", &args, |cmd| match cmd {
                "export" => json!({"name": "mine", "tune": {}}),
                "status" => json!({"confirm_seconds": 20}),
                _ => json!({"profile": "mine", "pending": cmd != "revert", "kind": if cmd == "revert" { Value::Null } else { json!("keep") },
                            "report": {"changed": [], "errors": ["fast: refused"], "notes": ["the fans wait"]}}),
            });
            assert!(out.contains("error: fast: refused") && out.contains("note: the fans wait"), "{args:?}: {out}");
            assert_eq!(out.contains("omarchy-oc confirm"), args != ["revert"], "{args:?}: {out}");
            assert!(out.ends_with("exit 0"), "{args:?}: {out}");
        }
        std::fs::remove_dir_all(file.parent().unwrap()).unwrap();
    }

    #[test]
    fn a_keep_that_kept_nothing_is_no_success() {
        if is_command() {
            return;
        }
        for (args, done) in [(vec!["confirm"], "Kept."), (vec!["apply", "p", "--keep"], "Applied and kept \"p\".")] {
            let says = |answer| says("a_keep_that_kept_nothing_is_no_success", &args, answer);
            let yes = says(|_| json!({"profile": "p", "pending": true, "kept": true}));
            let no = says(|_| json!({"profile": "p", "pending": true, "kept": false}));
            assert!(yes.contains(done) && yes.ends_with("exit 0"), "{yes}");
            assert!(no.contains("\"p\" stays on but is not kept") && !no.contains(done) && no.ends_with("exit 1"), "{no}");
        }
    }

    // `--json` as with `status`: it went into a file of that name.
    #[test]
    fn export_takes_no_flag_for_a_file() {
        if is_command() {
            return;
        }
        let out = says("export_takes_no_flag_for_a_file", &["export", "mine", "--json"], |_| json!({"name": "mine", "tune": {}}));
        let _ = std::fs::remove_file("--json");
        assert!(out.contains("\"name\": \"mine\""), "{out}");
    }

    // `rule del 0; rules` listed the rules from before, `apply eco; status`
    // the profile.
    #[test]
    fn a_status_is_not_a_second_old() {
        if is_command() {
            return;
        }
        let status = |answer| says("a_status_is_not_a_second_old", &["status"], answer);
        let (now, refused) = (status(|_| json!({"active": "eco"})), status(|_| Value::Null));
        assert!(now.contains("profile eco") && refused.contains("profile a second ago") && refused.ends_with("exit 0"), "{now}{refused}");
    }

    // The file outlives the daemon: `status` and `watch` showed the last
    // readings, and the last profile, as if they were live.
    #[test]
    fn a_status_left_by_a_stopped_daemon_is_not_shown() {
        let d = dir("status");
        let f = std::fs::File::create(d.join("status.json")).unwrap();
        assert!(live_file(&d.join("status.json")).is_some());
        f.set_modified(std::time::SystemTime::now() - Duration::from_secs(60)).unwrap();
        assert_eq!(live_file(&d.join("status.json")), None);
        std::fs::remove_dir_all(&d).unwrap();
    }

    // `optimize start --help` started the search, `confirm --help` kept what
    // was on trial, and `stress cpu --help` was two minutes of load.
    #[test]
    fn help_after_a_command_runs_nothing() {
        if is_command() {
            return;
        }
        for args in [["optimize", "start", "--help"], ["confirm", "--help", ""], ["confirm", "-h", ""]] {
            let out = says("help_after_a_command_runs_nothing", &args, |_| json!({"state": "running", "kept": true}));
            assert!(out.contains("overclocking and tuning (CPU, SMU") && out.ends_with("exit 0"), "{args:?}: {out}");
            assert!(!out.contains("search: running") && !out.contains("Kept."), "{args:?}: {out}");
        }
    }

    // `optimize start --flor -20` searched down to -30, and `stress cpu
    // --percore` passed a test of all cores together.
    #[test]
    fn a_word_that_would_be_passed_over_is_refused() {
        if is_command() {
            return;
        }
        for (args, why) in [("--flor -20", "unknown option --flor"), ("--floor=-20", "write --floor -20, not --floor=-20"), ("--step 5 --cores", "--cores: \"\" is not a core number")] {
            let args = words(&format!("optimize start {args}"));
            let args: Vec<&str> = args.iter().map(String::as_str).collect();
            let out = says("a_word_that_would_be_passed_over_is_refused", &args, |_| json!({"state": "running"}));
            assert!(out.contains(why) && !out.contains("search: running") && out.ends_with("exit 1"), "{args:?}: {out}");
        }
        for (args, word) in [("watchdog on", "on"), ("optimize start --step 5 -20", "-20"), ("optimize start 0,2 --json", "0,2")] {
            let args: Vec<&str> = args.split(' ').collect();
            let out = says("a_word_that_would_be_passed_over_is_refused", &args, |_| json!({"state": "running", "enabled": false}));
            assert!(out.contains(&format!("\"{word}\" is not an option")) && !out.contains("running (") && out.ends_with("exit 1"), "{args:?}: {out}");
        }
        // What the help names, and what the daemon runs.
        use omarchy_oc::testrun;
        let (own, bin) = (|c: std::process::Command| c.get_args().map(|a| a.to_string_lossy().into_owned()).collect::<Vec<_>>(), Path::new(""));
        let kinds = ["cpu", "cpu-per-core", "mem"].map(|k| own(testrun::command(k, 60, 6, bin).unwrap()));
        let steps = [own(testrun::per_core_command(30, bin)), own(testrun::core_command(2, 120, bin))];
        let own_words = ["set mine smu.co_all -15", "optimize start --floor -20 --cores 0,2 --json", "watchdog --on --errors off --seconds 5", "stress all --mode vram --inject-fault"].map(words);
        for args in own_words.iter().chain(&kinds).chain(&steps) {
            assert_eq!(bad_word(args), None, "{args:?}");
        }
    }

    #[test]
    fn a_number_that_is_none_is_refused() {
        assert_eq!(parse_number(&words("cpu --seconds 600"), "--seconds"), Ok(Some(600.0)));
        assert_eq!(parse_number::<f64>(&words("cpu --per-core"), "--seconds"), Ok(None));
        assert!(parse_number::<f64>(&words("cpu --seconds 10m"), "--seconds").is_err());
        assert!(parse_number::<f64>(&words("cpu --seconds"), "--seconds").is_err());
    }

    // gpustress calls a stopped run without errors passed: Ctrl-C in the
    // first seconds printed PASSED and the command succeeded.
    #[test]
    fn a_test_stopped_early_has_not_passed() {
        assert_eq!(verdict(true, 0, false), "PASSED");
        assert_eq!(verdict(true, 0, true), "STOPPED");
        assert_eq!(verdict(false, 0, true), "STOPPED");
        assert_eq!(verdict(false, 3, true), "FAILED");
        assert_eq!(verdict(false, 0, false), "FAILED");
    }

    // `stress cpu --per-core --cores 2`: one core held its offset, and the
    // profile read "per-core cpu test passed".
    #[test]
    fn a_pass_on_some_cores_is_no_pass_of_the_profile() {
        let nothing = stress::Plan { cores: vec![(2, vec![2])], seconds: 0.0, per_core: false, per_core_seconds: 0.0, inject_fault: false, core_load: Default::default() };
        let mut run = stress::run(&nothing, Default::default(), |_| {});
        (run.passed, run.message) = (Some(true), None);
        let counts = |run: &stress::Progress, every_core| {
            let r = cpu_end(run, every_core, &Default::default());
            r["completed"] == json!(true) || r["errors"] != json!(0)
        };
        assert!(counts(&run, true) && !counts(&run, false));
        (run.passed, run.errors, run.cores[0].errors) = (Some(false), 1, 1);
        assert!(counts(&run, false), "an error is one on any core");
        assert_eq!(cpu_end(&run, false, &Default::default())["detail"], "errors on core 2");
    }

    // `pkill omarchy-oc-gpustress`, or a mistyped --mode: "gpu test FAILED"
    // went on the profile's record, over an earlier pass.
    #[test]
    fn a_gpu_run_that_tested_nothing_is_no_result() {
        let counts = |last: Value| gpu_end(&last, false, false, &Default::default())["completed"] == json!(true);
        assert!(counts(json!({"t": 60.0, "iterations": 40, "errors": 0, "interrupted": false})));
        assert!(!counts(json!({"t": 9.0, "iterations": 6, "errors": 0, "interrupted": true})));
        assert!(!counts(Value::Null));
    }

    // Ctrl-C in a terminal reaches gpustress too; the signal passed on at
    // once was its second, on which it exits without its last line.
    #[test]
    fn a_tester_that_is_stopping_gets_no_second_signal() {
        use std::os::unix::process::ExitStatusExt;
        let stopped = |seconds: &str| {
            let mut c = std::process::Command::new("env").args(["--default-signal=INT", "sleep", seconds]).spawn().unwrap();
            let (pid, ended) = (c.id() as i32, Arc::new(AtomicBool::new(false)));
            let e2 = ended.clone();
            let t = std::thread::spawn(move || pass_on_stop(&AtomicBool::new(true), &e2, pid));
            let status = c.wait().unwrap();
            ended.store(true, Ordering::Relaxed);
            t.join().unwrap();
            status
        };
        assert!(stopped("0.3").success());
        assert_eq!(stopped("30").signal(), Some(libc::SIGINT));
    }

    // gpustress goes on when nobody reads it any more: a command that was
    // killed left the card under load for the rest of --seconds.
    #[test]
    fn a_gpu_test_ends_with_its_command() {
        use std::os::unix::fs::PermissionsExt;
        if is_command() {
            return;
        }
        assert_eq!(gpustress_bin(), Path::new("omarchy-oc-gpustress"), "never the real one");
        let d = dir("orphan");
        let tester = d.join("omarchy-oc-gpustress");
        std::fs::write(&tester, "#!/bin/sh\necho $$ >\"${0%/*}/pid\"\nexec sleep 20\n").unwrap();
        std::fs::set_permissions(&tester, PermissionsExt::from_mode(0o755)).unwrap();
        let mut c = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "tests::a_gpu_test_ends_with_its_command"])
            .envs([("OC_TEST_COMMAND", "stress\ngpu".into()), ("OMARCHY_OC_RUN", d.display().to_string()), ("PATH", format!("{}:/usr/bin:/bin", d.display()))])
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .unwrap();
        let soon = |done: &dyn Fn() -> bool| (0..50).any(|_| done() || { std::thread::sleep(Duration::from_millis(100)); false });
        let pid = || std::fs::read_to_string(d.join("pid")).unwrap_or_default().trim().to_string();
        assert!(soon(&|| !pid().is_empty()), "the tester did not start");
        c.kill().unwrap();
        c.wait().unwrap();
        let cmdline = format!("/proc/{}/cmdline", pid());
        assert!(soon(&|| std::fs::read(&cmdline).unwrap_or_default().is_empty()), "the tester runs on");
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_reader_that_has_enough_ends_the_command() {
        use std::os::unix::process::ExitStatusExt;
        if std::env::var_os("OC_TEST_PRINTS").is_some() {
            end_with_the_reader();
            loop {
                println!("a row");
            }
        }
        // This test once more, as the command that prints.
        let mut c = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "tests::a_reader_that_has_enough_ends_the_command", "--nocapture"])
            .env("OC_TEST_PRINTS", "1")
            .stdout(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        assert!(BufReader::new(c.stdout.take().unwrap()).lines().any(|l| l.unwrap().contains("a row")));
        assert_eq!(c.wait().unwrap().signal(), Some(libc::SIGPIPE));
    }

    #[test]
    fn a_forgotten_value_clears_nothing() {
        assert_eq!(set_request(&words("mine gpu.power_w 190")).unwrap()["value"], "190");
        assert_eq!(set_request(&words("mine gpu.power_w")), None);
    }

    #[test]
    fn an_editor_with_options_is_run() {
        let d = dir("editor with options");
        let f = d.join("mine.json");
        std::fs::write(&f, "190").unwrap();
        assert!(run_editor("sed -i s/190/180/", &f));
        assert_eq!(std::fs::read_to_string(&f).unwrap(), "180");
        assert!(!run_editor("false", &f));
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_refused_edit_is_not_lost() {
        let d = dir("edit");
        let f = d.join("mine.json");
        std::fs::write(&f, r#"{"smu": {"co_all": -90}}"#).unwrap();
        let e = save_edit(&f, |_| Err("co_all: -90 is out of range".into())).unwrap_err();
        assert!(f.exists() && e.contains("out of range") && e.contains(f.to_str().unwrap()), "{e}");
        assert_eq!(save_edit(&f, |t| Ok(t["smu"]["co_all"].clone())), Ok(json!(-90)));
        assert!(!f.exists());
        std::fs::write(&f, "{").unwrap();
        assert!(save_edit(&f, |_| unreachable!()).unwrap_err().contains(f.to_str().unwrap()));
        std::fs::remove_dir_all(&d).unwrap();
    }

    // It asked for the per-core test for good, also after that had passed
    // and with the profile deleted.
    #[test]
    fn a_finished_search_goes_by_its_profile() {
        let o = json!({"state": "done", "profile": "auto-co", "result": {"0": -20, "1": -15}});
        let says = |profile: Value| search_result(&o, &json!([{"name": "mine"}, profile])).unwrap();
        let (holds, line) = says(json!({"name": "auto-co", "cpu_per_core_test": null}));
        assert!(holds && line.contains("in \"auto-co\": 0:−20 1:−15. Per-core untested"), "{line}");
        let (holds, line) = says(json!({"name": "auto-co", "cpu_per_core_test": {"passed": false}}));
        assert!(!holds && line.ends_with("0:−20 1:−15. The per-core test FAILED on them."), "{line}");
        assert_eq!(says(json!({"name": "auto-co", "cpu_per_core_test": {"passed": true}})), (false, "Candidate offsets in \"auto-co\": 0:−20 1:−15.".into()));
        assert_eq!(says(json!({"name": "other"})), (false, "Candidate offsets: 0:−20 1:−15. \"auto-co\" no longer exists.".into()));
        assert_eq!(search_result(&json!({"state": "running", "result": null}), &json!([])), None);
    }

    #[test]
    fn a_tested_profile_is_not_called_untested() {
        let p = json!({"name": "mine", "risky": true, "confirmed": false, "cpu_test": {"kind": "cpu", "passed": true}});
        assert_eq!(profile_tags(&p), ["overclock, not kept", "cpu test passed"]);
    }
}
