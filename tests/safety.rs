//! Daemon safety logic against a fake sysfs tree: apply, keep/revert,
//! crash guard, boot-apply refusal, restore to stock.

mod common;

use common::{Fake, r, w};
use omarchy_oc::daemon::Core;
use serde_json::{Value, json};

fn call(c: &mut Core, v: Value) -> Result<Value, String> {
    c.handle(&v)
}

#[test]
fn safe_profile_applies_and_restores() {
    let f = Fake::new("safe");
    let mut c = f.core();
    let res = call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    assert_eq!(res["pending"], json!(false), "performance has no overclock settings");
    let cpu = "/sys/devices/system/cpu";
    assert_eq!(r(&f.root, &format!("{cpu}/cpu0/cpufreq/scaling_governor")), "performance");
    assert_eq!(r(&f.root, "/sys/module/pcie_aspm/parameters/policy"), "performance");
    assert_eq!(r(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/tile0/gt0/freq0/min_freq"), "600", "performance leaves the GPU floor alone (a raised floor only costs idle power)");
    // Back to stock restores the snapshot.
    call(&mut c, json!({"cmd": "apply", "profile": "stock"})).unwrap();
    assert_eq!(r(&f.root, &format!("{cpu}/cpu0/cpufreq/scaling_governor")), "powersave");
    assert_eq!(r(&f.root, "/sys/module/pcie_aspm/parameters/policy"), "default");
    assert_eq!(r(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/tile0/gt0/freq0/min_freq"), "600");
}

/// xe's firmware lifts the GPU's clock floor by itself (600 to 750 MHz on an
/// Arc A580). Writing the one the card started with pins it there.
#[test]
fn the_firmwares_own_gpu_floor_is_left_alone() {
    let f = Fake::new("gpu-floor");
    let mut c = f.core();
    let floor = format!("{GPU_DEV}/tile0/gt0/freq0/min_freq");
    w(&f.root, &floor, "700");
    let rep = apply(&mut c, "performance")["report"]["changed"].to_string();
    assert_eq!((r(&f.root, &floor).as_str(), rep.contains("min_freq")), ("700", false), "{rep}");
    // One a profile has raised goes back, and is the firmware's again.
    save(&mut c, "mine", json!({"gpu": {"min_mhz": 1500}}));
    apply(&mut c, "mine");
    apply(&mut c, "mine");
    assert_eq!(r(&f.root, &floor), "1500");
    apply(&mut c, "stock");
    assert_eq!(r(&f.root, &floor), "600");
    w(&f.root, &floor, "650");
    apply(&mut c, "performance");
    assert_eq!(r(&f.root, &floor), "650");
    // A daemon that comes up beside a floor at stock has none to put back.
    w(&f.root, &floor, "600");
    let mut c = f.core();
    apply(&mut c, "stock");
    w(&f.root, &floor, "650");
    apply(&mut c, "performance");
    assert_eq!(r(&f.root, &floor), "650");
}

/// power-profiles-daemon's power-saver turns boost off CPU by CPU. The switch
/// for all stays on: a profile with boost found nothing to do.
#[test]
fn a_profile_with_boost_turns_every_cpus_own_on() {
    let f = Fake::new("boost");
    let files = ["cpufreq", "cpu0/cpufreq", "cpu1/cpufreq"].map(|d| format!("/sys/devices/system/cpu/{d}/boost"));
    let other_program = |v: &str| files[1..].iter().for_each(|p| w(&f.root, p, v));
    other_program("1");
    let mut c = f.core();
    // The switches after an apply, and what the panel says.
    let mut then = |profile: &str| {
        apply(&mut c, profile);
        c.tick();
        format!("{} {}", files.each_ref().map(|p| r(&f.root, p)).join(" "), c.status(1)["cpu"]["knobs"]["boost"])
    };
    other_program("0");
    assert_eq!(then("performance"), "1 1 1 true");
    assert_eq!(then("eco"), "0 0 0 false");
    assert_eq!(then("stock"), "1 1 1 true");
    // A profile that says nothing about boost leaves it to that program.
    other_program("0");
    assert_eq!(then("stock"), "1 0 0 false");
    assert_eq!(then("performance"), "1 1 1 true");
    assert_eq!(then("stock"), "1 1 1 true");
    other_program("0");
    assert_eq!(then("stock"), "1 0 0 false");
}

// The switch for all reaches the CPUs that are online. A second thread that
// was off as boost came back on returned without it, and stayed so.
#[test]
fn a_cpu_that_was_offline_gets_its_boost_back() {
    let f = Fake::new("boost-offline");
    let cpu = f.root.join("sys/devices/system/cpu");
    let own = cpu.join("cpu1/cpufreq/boost");
    let put = |v: Option<&str>| {
        let _ = std::fs::remove_file(&own);
        match v {
            Some(v) => std::fs::write(&own, v).unwrap(),
            // As the kernel does it: a write to the one for all is one to it.
            None => std::os::unix::fs::symlink(cpu.join("cpufreq/boost"), &own).unwrap(),
        }
    };
    let now = || std::fs::read_to_string(&own).unwrap();
    put(None);
    let mut c = f.core();
    apply(&mut c, "eco");
    assert_eq!(now(), "0");
    let away = f.dir.join("offline");
    std::fs::rename(cpu.join("cpu1/cpufreq"), &away).unwrap();
    apply(&mut c, "stock");
    std::fs::rename(&away, cpu.join("cpu1/cpufreq")).unwrap();
    put(Some("0"));
    apply(&mut c, "stock");
    assert_eq!(now(), "1");
    // What another program turned off since is left to it.
    put(None);
    apply(&mut c, "eco");
    apply(&mut c, "performance");
    put(Some("0"));
    apply(&mut c, "stock");
    assert_eq!(now(), "0");
}

/// A resume puts the profile on again, for what the SMU and the card forget.
/// It also wrote the governor of the daemon's start over the one Omarchy's
/// power menu had set since.
#[test]
fn a_resume_leaves_what_another_program_set_alone() {
    let f = Fake::new("resume-menu");
    let mut c = f.core();
    let files = ["scaling_governor", "energy_performance_preference", "scaling_max_freq"].map(|n| format!("/sys/devices/system/cpu/cpu0/cpufreq/{n}"));
    let now = || files.each_ref().map(|p| r(&f.root, p)).join(" ");
    let menu = || files[..2].iter().for_each(|p| w(&f.root, p, "performance"));
    menu();
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!((now().as_str(), c.message.as_str()), ("performance performance 5000000", "Re-applied \"stock\" after resume"));
    // What the profile itself sets goes on again.
    save(&mut c, "mine", json!({"cpu": {"max_mhz": 4000}}));
    apply(&mut c, "mine");
    assert_eq!(now(), "powersave balance_performance 4000000", "by hand, all of it");
    menu();
    w(&f.root, &files[2], "5000000");
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(now(), "performance performance 4000000");
    apply(&mut c, "stock");
    assert_eq!(now(), "powersave balance_performance 5000000", "by hand, all of it");
    // Nor by a daemon started since, which found all of it at stock.
    c.shutdown();
    let mut c = f.core();
    menu();
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(now(), "performance performance 5000000");
    // Refused then, it is tried again.
    let governor = f.root.join(&files[0][1..]);
    std::fs::remove_file(&governor).unwrap();
    std::os::unix::fs::symlink("/proc/version", &governor).unwrap();
    apply(&mut c, "stock");
    assert!(c.message.contains(" with 1 error(s): scaling_governor: "), "{}", c.message);
    std::fs::remove_file(&governor).unwrap();
    menu();
    c.tick();
    assert_eq!((r(&f.root, &files[0]).as_str(), c.message.as_str()), ("powersave", "Applied \"stock\""));
}

#[test]
fn risky_profile_needs_confirm_and_reverts() {
    let f = Fake::new("risky");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    let res = call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    assert_eq!(res["pending"], json!(true));
    // No SMU in the fake tree: reported, not silently ignored.
    assert!(res["report"]["errors"].to_string().contains("SMU"), "{res}");
    assert!(f.dir.join("state/dirty").exists(), "dirty marker guards the unconfirmed state");
    c.tick();
    assert_eq!(c.active, "max", "it has the whole window");
    assert_eq!(r(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/power2_max"), "190000000");
    // Revert goes back to the last confirmed profile and clears the marker.
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.active, "balanced");
    assert!(!f.dir.join("state/dirty").exists());
    assert_eq!(r(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/power2_max"), "150000000");
    // Confirm path marks it kept.
    call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    assert!(!f.dir.join("state/dirty").exists());
    let st = c.status(1);
    let max = st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "max").unwrap().clone();
    assert_eq!(max["confirmed"], json!(true));
}

#[test]
fn crash_while_unconfirmed_boots_to_stock() {
    let f = Fake::new("crash");
    {
        let mut c = f.core();
        call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
        // Machine dies here: no shutdown(), dirty marker stays.
    }
    f.reboot();
    let c = f.core();
    assert_eq!(c.active, "stock");
    let st = c.status(1);
    assert!(st["alert"].as_str().unwrap_or("").contains("unconfirmed"), "{}", st["alert"]);
    let max = st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "max").unwrap().clone();
    assert_eq!(max["crashes"], json!(1));
    assert_eq!(max["confirmed"], json!(false));
}

#[test]
fn boot_apply_refuses_untested_overclock_but_applies_kept_one() {
    let f = Fake::new("boot");
    {
        let mut c = f.core();
        // User picks "custom" with an untested CO value, never confirms.
        call(&mut c, json!({"cmd": "set", "profile": "custom", "key": "gpu.power_w", "value": "180"})).unwrap();
        call(&mut c, json!({"cmd": "apply", "profile": "custom"})).unwrap();
        call(&mut c, json!({"cmd": "revert"})).unwrap();
        // ...then the safe performance profile as base, clean shutdown.
        call(&mut c, json!({"cmd": "apply", "profile": "custom"})).unwrap();
        call(&mut c, json!({"cmd": "confirm"})).unwrap();
        c.shutdown();
    }
    f.reboot();
    let c = f.core();
    assert_eq!(c.active, "custom", "a kept overclock applies at boot");
    assert_eq!(r(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/power2_max"), "180000000");
    drop(c);

    // Edit it (fingerprint changes → untested again), clean shutdown.
    let f2 = Fake::new("boot2");
    {
        let mut c = f2.core();
        call(&mut c, json!({"cmd": "set", "profile": "custom", "key": "gpu.power_w", "value": "185"})).unwrap();
        call(&mut c, json!({"cmd": "apply", "profile": "custom"})).unwrap();
        // Not confirmed; base is custom; daemon stops cleanly mid-window.
        c.shutdown();
    }
    f2.reboot();
    let c = f2.core();
    assert_eq!(c.active, "stock", "an unconfirmed overclock never applies at boot");
}

#[test]
fn set_rejects_builtin_and_out_of_range() {
    let f = Fake::new("set");
    let mut c = f.core();
    assert!(call(&mut c, json!({"cmd": "set", "profile": "max", "key": "smu.co_all", "value": "-5"})).is_err());
    assert!(call(&mut c, json!({"cmd": "set", "profile": "custom", "key": "smu.co_all", "value": "-90"})).is_err());
    assert!(call(&mut c, json!({"cmd": "fans", "req": {"cmd": "shutdown"}})).is_err());
    call(&mut c, json!({"cmd": "copy", "from": "max", "to": "my-max"})).unwrap();
    call(&mut c, json!({"cmd": "set", "profile": "my-max", "key": "smu.co_cores.2", "value": "-20"})).unwrap();
}

// ---- live-edit endpoint ---------------------------------------------------

#[test]
fn edit_builtin_forks_custom() {
    let f = Fake::new("edit-fork");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "balanced", "changes": {"cpu.epp": "power"}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    assert_eq!(res["pending"], json!(false), "{res}");
    assert_eq!(c.active, "custom");
    assert_eq!(r(&f.root, "/sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference"), "power");
    let custom = &c.cfg.profiles["custom"];
    assert_eq!(custom.cpu.epp.as_deref(), Some("power"));
    assert_eq!(custom.cpu.governor.as_deref(), Some("powersave"), "copied from balanced");
    // The panel classifies gpu.power_w against this.
    let st = c.status(1);
    assert_eq!(st["gpu"]["stock_power_w"], json!(150.0), "{}", st["gpu"]);
}

#[test]
fn edit_risky_needs_apply() {
    let f = Fake::new("edit-risky");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    let err = call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"smu.co_all": "-10"}})).unwrap_err();
    assert!(err.contains("risky changes need Apply"), "{err}");
    assert_eq!(c.cfg.profiles["custom"].smu.co_all, None, "nothing saved without Apply");
    assert_eq!(c.active, "balanced");
    let res = call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"smu.co_all": "-10"}, "apply": true})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    assert_eq!(res["pending"], json!(true), "{res}");
    assert_eq!(c.active, "custom");
    assert_eq!(c.cfg.profiles["custom"].smu.co_all, Some(-10));
    // The Keep/Revert previous is the profile that was active before the edit.
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.active, "balanced");
}

#[test]
fn edit_targets_named_profile() {
    let f = Fake::new("edit-named");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"gpu.max_mhz": 2000}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    assert_eq!(res["pending"], json!(false), "{res}");
    assert_eq!(c.active, "performance", "a safe edit of an inactive profile is saved, not applied");
    assert_eq!(c.cfg.profiles["custom"].gpu.max_mhz, Some(2000));
    assert_eq!(r(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/tile0/gt0/freq0/max_freq"), "2400");
    // All or nothing: one bad key in the batch saves none of it.
    let err = call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"gpu.max_mhz": 2100, "gpu.bogus": 1}})).unwrap_err();
    assert!(err.contains("gpu.bogus"), "{err}");
    assert_eq!(c.cfg.profiles["custom"].gpu.max_mhz, Some(2000));
}

#[test]
fn gpu_power_risk_is_relative_to_stock() {
    use omarchy_oc::tune::key_is_risky;
    assert!(!key_is_risky("gpu.power_w", &json!(140.0), Some(150.0)));
    assert!(key_is_risky("gpu.power_w", &json!(160.0), Some(150.0)));
    assert!(key_is_risky("gpu.power_w", &json!("160"), Some(150.0)), "string values count too");
    assert!(key_is_risky("gpu.power_w", &json!(100.0), None), "unknown stock is risky");
    assert!(!key_is_risky("gpu.power_w", &json!("stock"), None), "clearing is never risky");
    assert!(key_is_risky("smu.co_all", &json!("-10"), Some(150.0)));
    assert!(key_is_risky("smu.stapm_w", &json!(90), Some(150.0)));
    assert!(key_is_risky("smu.co_cores.3", &json!(-5), Some(150.0)));
    assert!(!key_is_risky("smu.co_all", &json!(null), Some(150.0)));
    assert!(!key_is_risky("cpu.epp", &json!("power"), Some(150.0)));
    assert!(!key_is_risky("gpu.max_mhz", &json!(2000), Some(150.0)));
}

// ---- stability fingerprint covers only the risky settings ---------------

/// A kept, tested overclock profile; edits then go against it.
fn kept_profile(c: &mut Core) {
    call(c, json!({"cmd": "copy", "from": "max", "to": "my-max"})).unwrap();
    call(c, json!({"cmd": "apply", "profile": "my-max"})).unwrap();
    call(c, json!({"cmd": "confirm"})).unwrap();
    call(c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    call(c, json!({"cmd": "stress-end", "kind": "cpu", "passed": true, "errors": 0, "seconds": 60.0})).unwrap();
    let st = c.status(1);
    let p = st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == "my-max").unwrap().clone();
    assert_eq!(p["confirmed"], json!(true), "{p}");
    assert_eq!(p["cpu_test"]["passed"], json!(true), "{p}");
}

fn profile_status(c: &Core, name: &str) -> Value {
    let st = c.status(1);
    st["profiles"].as_array().unwrap().iter().find(|p| p["name"] == name).unwrap().clone()
}

#[test]
fn edit_safe_key_keeps_confirmed_and_results() {
    let f = Fake::new("edit-safe-kept");
    let mut c = f.core();
    kept_profile(&mut c);
    // Clocks, EPP, ASPM and fans do not affect stability: no new Keep/Revert.
    let res = call(&mut c, json!({"cmd": "edit", "profile": "my-max", "changes": {"cpu.epp": "power", "gpu.max_mhz": 2000, "platform.aspm": "powersave", "fans.profile": "silent"}})).unwrap();
    assert_eq!(res["pending"], json!(false), "{res}");
    assert_eq!(c.active, "my-max");
    let p = profile_status(&c, "my-max");
    assert_eq!(p["confirmed"], json!(true), "{p}");
    assert_eq!(p["cpu_test"]["passed"], json!(true), "{p}");
    assert_eq!(p["tune"]["cpu"]["epp"], json!("power"));
    assert!(!f.dir.join("state/dirty").exists(), "no revert window reopened");
}

#[test]
fn edit_risky_key_resets_confirmed() {
    let f = Fake::new("edit-risky-reset");
    let mut c = f.core();
    kept_profile(&mut c);
    let res = call(&mut c, json!({"cmd": "edit", "profile": "my-max", "changes": {"smu.co_all": "-15"}, "apply": true})).unwrap();
    assert_eq!(res["pending"], json!(true), "{res}");
    let p = profile_status(&c, "my-max");
    assert_eq!(p["confirmed"], json!(false), "{p}");
    assert_eq!(p["cpu_test"], Value::Null, "old test result no longer applies: {p}");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    assert_eq!(profile_status(&c, "my-max")["confirmed"], json!(true));
    // Raising GPU power is risky as well.
    let res = call(&mut c, json!({"cmd": "edit", "profile": "my-max", "changes": {"gpu.power_w": 195}, "apply": true})).unwrap();
    assert_eq!(res["pending"], json!(true), "{res}");
    assert_eq!(profile_status(&c, "my-max")["confirmed"], json!(false));
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    // The fingerprint covers the whole gpu.power_w field: any change to it,
    // even down to a safe value, is a different overclock and so the kept
    // state no longer applies (the profile is still risky for its SMU limits).
    let res = call(&mut c, json!({"cmd": "edit", "profile": "my-max", "changes": {"gpu.power_w": 140}})).unwrap();
    assert_eq!(res["pending"], json!(true), "{res}");
    assert_eq!(profile_status(&c, "my-max")["confirmed"], json!(false));
}

#[test]
fn processes_lists_unique_names() {
    let f = Fake::new("procs");
    // Two bash, one blender, one kernel thread (empty cmdline); the fake's
    // non-numeric /proc entries (cpuinfo, stat, sys) are skipped too.
    for (pid, comm, cmd) in [("300", "bash", "/usr/bin/bash\0-l\0"), ("200", "blender", "/usr/bin/blender\0"), ("100", "bash", "bash\0")] {
        w(&f.root, &format!("/proc/{pid}/comm"), comm);
        w(&f.root, &format!("/proc/{pid}/cmdline"), cmd);
    }
    w(&f.root, "/proc/2/comm", "kthreadd");
    w(&f.root, "/proc/2/cmdline", "");
    let mut c = f.core();
    let res = call(&mut c, json!({"cmd": "processes"})).unwrap();
    assert_eq!(res, json!([{"name": "bash"}, {"name": "blender"}]), "{res}");
}

#[test]
fn rule_set_changes_profile_in_place() {
    let f = Fake::new("rule-set");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "rule-add", "matcher": "steam-game", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "balanced"})).unwrap();
    let res = call(&mut c, json!({"cmd": "rule-set", "index": 0, "profile": "performance"})).unwrap();
    assert_eq!(
        res["rules"],
        json!([{"matcher": "steam-game", "profile": "performance"}, {"matcher": "process:blender", "profile": "balanced"}]),
        "order kept, only the profile changes: {res}"
    );
    assert!(call(&mut c, json!({"cmd": "rule-set", "index": 2, "profile": "max"})).is_err(), "no such rule");
    assert!(call(&mut c, json!({"cmd": "rule-set", "index": 0, "profile": "nope"})).is_err(), "unknown profile");
    assert!(call(&mut c, json!({"cmd": "rule-set", "profile": "max"})).is_err(), "missing index");
    let st = c.status(1);
    assert_eq!(st["rules"][0]["profile"], json!("performance"));
}

// ---- same-boot daemon crash (C1) ---------------------------------------------

const GPU_PL: &str = "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/power2_max";

#[test]
fn same_boot_crash_while_unconfirmed_starts_at_stock() {
    let f = Fake::new("sameboot-crash");
    {
        let mut c = f.core();
        let res = call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
        assert_eq!(res["pending"], json!(true));
        // The daemon dies here (panic, SIGKILL): no shutdown(); systemd
        // restarts it on the same boot.
    }
    assert_eq!(r(&f.root, GPU_PL), "190000000");
    let c = f.core();
    assert_eq!(c.active, "stock", "an unconfirmed overclock is never resumed");
    assert_eq!(r(&f.root, GPU_PL), "150000000", "startup puts stock back itself");
    let st = c.status(1);
    let alert = st["alert"].as_str().unwrap_or("");
    assert!(alert.contains("\"max\""), "alert names the profile: {alert}");
    assert!(!f.dir.join("state/dirty").exists());
    assert_eq!(st["pending"], Value::Null);
}

#[test]
fn same_boot_crash_under_test_starts_at_stock() {
    let f = Fake::new("sameboot-test");
    {
        let mut c = f.core();
        call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
        call(&mut c, json!({"cmd": "confirm"})).unwrap();
        call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    }
    let mut c = f.core();
    assert_eq!(c.active, "stock", "a crash under test starts at stock");
    assert!(c.status(1)["alert"].as_str().unwrap_or("").contains("\"max\""));
    // And stays there, with a rule for it.
    program(&f, "blender");
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "auto", "enabled": true})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "stock", "{}", c.status(1)["message"]);
}

/// Stock is where the daemon starts then: never what it keeps off.
#[test]
fn a_crash_under_a_test_of_stock_does_not_keep_stock_off() {
    let f = Fake::new("sameboot-stock");
    {
        let mut c = f.core();
        call(&mut c, json!({"cmd": "watchdog", "fallback": "eco"})).unwrap();
        call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    }
    let mut c = f.core();
    on_a_rule(&f, &mut c, "balanced");
    program_ends(&f, &mut c);
    assert_eq!(c.active, "stock", "{}", c.status(1)["message"]);
}

#[test]
fn resume_refuses_unconfirmed_risky_profile() {
    let f = Fake::new("resume-refuse");
    {
        let mut c = f.core();
        call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    }
    // Even without the dirty marker, run/active alone must not bring back
    // an overclock that was never kept.
    std::fs::remove_file(f.dir.join("state/dirty")).unwrap();
    let c = f.core();
    assert_eq!(c.active, "stock");
    assert_eq!(r(&f.root, GPU_PL), "150000000");
    let st = c.status(1);
    assert!(st["alert"].as_str().unwrap_or("").contains("\"max\""), "{}", st["alert"]);
}

#[test]
fn resume_reapplies_kept_risky_profile() {
    let f = Fake::new("resume-kept");
    {
        let mut c = f.core();
        call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
        call(&mut c, json!({"cmd": "confirm"})).unwrap();
    }
    // restore (ExecStopPost) keeps the resume marker: nothing was dirty.
    omarchy_oc::daemon::restore(omarchy_oc::util::Sys::new(&f.root), f.paths());
    assert!(f.dir.join("run/active").exists());
    let c = f.core();
    assert_eq!(c.active, "max", "a kept profile carries on after a restart");
    assert_eq!(r(&f.root, GPU_PL), "190000000");
    assert_eq!(c.status(1)["alert"], Value::Null);
}

#[test]
fn restore_drops_resume_marker_when_dirty() {
    let f = Fake::new("restore-dirty");
    {
        let mut c = f.core();
        call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    }
    assert!(f.dir.join("run/active").exists());
    let out = omarchy_oc::daemon::restore(omarchy_oc::util::Sys::new(&f.root), f.paths());
    assert!(!f.dir.join("run/active").exists(), "{out:?}");
    assert_eq!(r(&f.root, GPU_PL), "150000000");
}

// ---- watchdog fallback is never an overclock (C2) ------------------------------

#[test]
fn watchdog_rejects_risky_fallback() {
    let f = Fake::new("wd-risky");
    let mut c = f.core();
    let err = call(&mut c, json!({"cmd": "watchdog", "fallback": "max"})).unwrap_err();
    assert!(err.contains("overclock"), "{err}");
    assert_eq!(c.cfg.watchdog.fallback, "stock", "nothing saved");
    // Nothing else in a refused request is half-applied either.
    assert!(call(&mut c, json!({"cmd": "watchdog", "fallback": "max", "seconds": 9})).is_err());
    assert_eq!(c.cfg.watchdog.seconds, 5, "the default stands");
    let res = call(&mut c, json!({"cmd": "watchdog", "fallback": "eco"})).unwrap();
    assert_eq!(res["fallback"], json!("eco"));
}

#[test]
fn watchdog_falls_back_to_stock_when_fallback_became_risky() {
    let f = Fake::new("wd-became-risky");
    let mut c = f.core();
    // A safe fallback when chosen...
    call(&mut c, json!({"cmd": "watchdog", "fallback": "custom", "gpu_max_c": 60, "seconds": 1})).unwrap();
    // ...that later gained an overclock and is now the running profile.
    call(&mut c, json!({"cmd": "set", "profile": "custom", "key": "gpu.power_w", "value": "180"})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "custom"})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    assert_eq!(r(&f.root, GPU_PL), "180000000");
    w(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/temp2_input", "70000");
    c.tick();
    assert_eq!(c.active, "stock", "the watchdog never falls back to an overclock");
    assert_eq!(r(&f.root, GPU_PL), "150000000");
    assert!(c.status(1)["alert"].as_str().unwrap_or("").contains("\"stock\""));
}

// ---- SMU restores that fail are not forgotten (I1) ----------------------------

use common::{FakeSmu, stock_limits};
use omarchy_oc::smu::{self, PmLimits, SmuIo, cmd};
use omarchy_oc::tune::SmuTune;

#[test]
fn smu_busy_is_retried_once() {
    let fake = FakeSmu::default();
    fake.state().script.insert(cmd::FAST_LIMIT, [0xFC].into());
    let t = SmuTune { fast_w: Some(90), ..Default::default() };
    let rep = smu::apply(&fake, &t, &SmuTune::default(), Some(&stock_limits()));
    assert!(rep.errors.is_empty(), "{:?}", rep.errors);
    assert_eq!(fake.count(cmd::FAST_LIMIT), 2, "busy once, then accepted");
    // Busy twice: an error, and only one retry.
    let fake = FakeSmu::default();
    fake.state().script.insert(cmd::FAST_LIMIT, [0xFC, 0xFC, 0xFC].into());
    let rep = smu::apply(&fake, &t, &SmuTune::default(), Some(&stock_limits()));
    assert_eq!(rep.errors.len(), 1, "{:?}", rep.errors);
    assert_eq!(fake.count(cmd::FAST_LIMIT), 2);
    assert_eq!(rep.applied.fast_w, Some(90), "maybe set: a restore must still try it");
    // Other failures are not retried.
    let fake = FakeSmu::default();
    fake.state().script.insert(cmd::FAST_LIMIT, [0xFF].into());
    smu::apply(&fake, &t, &SmuTune::default(), Some(&stock_limits()));
    assert_eq!(fake.count(cmd::FAST_LIMIT), 1);
}

/// RyzenAdj's command numbers and table offsets for this family.
#[test]
fn every_limit_has_its_own_command_and_its_own_stock_value() {
    let table: Vec<u8> = (0..32).flat_map(|i| (20.0 + i as f32).to_le_bytes()).collect();
    let stock = PmLimits::parse(0x4C0008, &table);
    for (key, id, offset, scale) in [
        ("smu.stapm_w", 0x14, 0x00, 1000), ("smu.fast_w", 0x15, 0x08, 1000), ("smu.slow_w", 0x16, 0x10, 1000), ("smu.tctl_c", 0x19, 0x40, 1),
        ("smu.tdc_a", 0x1A, 0x20, 1000), ("smu.soc_tdc_a", 0x1B, 0x28, 1000), ("smu.edc_a", 0x1C, 0x30, 1000), ("smu.soc_edc_a", 0x1D, 0x38, 1000),
    ] {
        let mut t = omarchy_oc::tune::Tune::default();
        t.set_key(key, "80").unwrap();
        let fake = FakeSmu::default();
        let on = smu::apply(&fake, &t.smu, &SmuTune::default(), Some(&stock));
        let off = smu::apply(&fake, &SmuTune::default(), &on.applied, Some(&stock));
        let sent = fake.state().sent.clone();
        assert_eq!(sent, [(id, 80 * scale), (id, (20 + offset / 4) * scale)], "{key}");
        assert_eq!((on.applied, off.applied), (t.smu, SmuTune::default()), "{key}");
    }
}

#[test]
fn smu_failed_restore_stays_applied_and_needs_reboot() {
    let fake = FakeSmu::default();
    fake.state().always.insert(cmd::STAPM_LIMIT, 0xFF);
    fake.state().always.insert(cmd::CO_ALL, 0xFF);
    let prev = SmuTune { stapm_w: Some(50), fast_w: Some(60), co_all: Some(-10), ..Default::default() };
    let rep = smu::apply(&fake, &SmuTune::default(), &prev, Some(&stock_limits()));
    assert_eq!(rep.applied.stapm_w, Some(50), "kept for the next restore");
    assert_eq!(rep.applied.co_all, Some(-10), "kept for the next restore");
    assert_eq!(rep.applied.fast_w, None, "restored");
    assert!(rep.needs_reboot.contains(&"stapm".to_string()), "{:?}", rep.needs_reboot);
    assert!(rep.needs_reboot.contains(&"co_all".to_string()), "{:?}", rep.needs_reboot);
    assert!(rep.done.contains(&"fast".to_string()), "{:?}", rep.done);
    // Next time the SMU takes it: nothing left.
    fake.state().always.clear();
    let rep = smu::apply(&fake, &SmuTune::default(), &rep.applied, Some(&stock_limits()));
    assert!(rep.applied.is_empty(), "{:?}", rep.applied);
    assert!(rep.done.contains(&"stapm".to_string()) && rep.done.contains(&"co_all".to_string()), "{:?}", rep.done);
}

#[test]
fn smu_limit_without_a_stock_value_stays_applied_and_needs_reboot() {
    // No PM table: the stock value is unknown, so nothing can be sent. The
    // limit is still in the firmware, and the daemon must go on saying so.
    let fake = FakeSmu::default();
    let prev = SmuTune { fast_w: Some(120), tctl_c: Some(95), ..Default::default() };
    let rep = smu::apply(&fake, &SmuTune::default(), &prev, None);
    assert_eq!(rep.applied.fast_w, Some(120), "still in force: the panel shows the real figure");
    assert_eq!(rep.applied.tctl_c, Some(95));
    assert!(rep.needs_reboot.contains(&"fast".to_string()), "{:?}", rep.needs_reboot);
    assert_eq!(fake.count(cmd::FAST_LIMIT), 0, "nothing was sent");
    // The same again later: still held, still nothing to send.
    let rep = smu::apply(&fake, &SmuTune::default(), &rep.applied, None);
    assert_eq!(rep.applied.fast_w, Some(120));
    assert!(rep.needs_reboot.contains(&"fast".to_string()), "{:?}", rep.needs_reboot);
    // A profile that sets it takes over.
    let rep = smu::apply(&fake, &SmuTune { fast_w: Some(100), ..Default::default() }, &rep.applied, None);
    assert_eq!(rep.applied.fast_w, Some(100));
    assert!(!rep.needs_reboot.contains(&"fast".to_string()), "{:?}", rep.needs_reboot);
}

#[test]
fn daemon_keeps_failed_smu_restore_and_alerts() {
    let f = Fake::new("smu-restore-fail");
    let mut c = f.core();
    let fake = FakeSmu::with_table(stock_limits());
    c.set_smu(Box::new(fake.clone()), Some(stock_limits()));
    call(&mut c, json!({"cmd": "set", "profile": "custom", "key": "smu.stapm_w", "value": "50"})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "custom"})).unwrap();
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    fake.state().always.insert(cmd::STAPM_LIMIT, 0xFF);
    call(&mut c, json!({"cmd": "apply", "profile": "stock"})).unwrap();
    let st = c.status(1);
    assert_eq!(st["smu"]["applied"]["stapm_w"], json!(50), "{}", st["smu"]);
    assert_eq!(st["smu"]["needs_reboot"], json!(["stapm"]), "{}", st["smu"]);
    assert!(st["alert"].as_str().unwrap_or("").contains("stapm"), "{}", st["alert"]);
    let saved: Value = serde_json::from_slice(&std::fs::read(f.dir.join("run/smu-applied.json")).unwrap()).unwrap();
    assert_eq!(saved["stapm_w"], json!(50), "restore can retry it: {saved}");
    // The SMU recovers: the daemon's stop puts it back and forgets it.
    fake.state().always.clear();
    c.shutdown();
    let saved: Value = serde_json::from_slice(&std::fs::read(f.dir.join("run/smu-applied.json")).unwrap()).unwrap();
    assert_eq!(saved["stapm_w"], Value::Null, "{saved}");
    assert_eq!(fake.state().sent.last(), Some(&(cmd::STAPM_LIMIT, 65000)));
}

#[test]
fn restore_smu_deletes_record_only_when_all_restored() {
    let f = Fake::new("smu-restore-file");
    let p = f.paths();
    std::fs::create_dir_all(&p.run_dir).unwrap();
    let applied = SmuTune { stapm_w: Some(50), fast_w: Some(60), ..Default::default() };
    std::fs::write(p.run("smu-applied.json"), serde_json::to_vec(&applied).unwrap()).unwrap();
    std::fs::write(p.run("smu-stock.json"), serde_json::to_vec(&stock_limits()).unwrap()).unwrap();
    let fake = FakeSmu::default();
    fake.state().always.insert(cmd::STAPM_LIMIT, 0xFF);
    let out = omarchy_oc::daemon::restore_smu(&fake, &p);
    let left: SmuTune = serde_json::from_slice(&std::fs::read(p.run("smu-applied.json")).expect("kept")).unwrap();
    assert_eq!(left, SmuTune { stapm_w: Some(50), ..Default::default() }, "{out:?}");
    assert!(out.iter().any(|l| l.contains("stapm")), "{out:?}");
    fake.state().always.clear();
    let out = omarchy_oc::daemon::restore_smu(&fake, &p);
    assert!(!p.run("smu-applied.json").exists(), "{out:?}");
}

/// A mailbox that notes, as each command goes out, what the record on disk
/// would have a later `restore` put back.
struct Witness {
    smu: FakeSmu,
    record: std::path::PathBuf,
    seen: std::sync::Arc<std::sync::Mutex<Vec<SmuTune>>>,
}

impl SmuIo for Witness {
    fn mp1_raw(&self, id: u32, arg0: u32) -> u32 {
        let record = std::fs::read(&self.record).ok().and_then(|b| serde_json::from_slice(&b).ok());
        self.seen.lock().unwrap().push(record.unwrap_or_default());
        self.smu.mp1_raw(id, arg0)
    }

    fn read_table(&self, sys: &omarchy_oc::util::Sys) -> Result<PmLimits, String> {
        self.smu.read_table(sys)
    }
}

#[test]
fn a_limit_is_on_record_before_the_smu_gets_it() {
    // The daemon can be killed between the two; `restore` then reads this.
    let (f, mut c, smu) = core_8500g("record-first");
    let (record, seen) = (f.paths().run("smu-applied.json"), std::sync::Arc::default());
    c.set_smu(Box::new(Witness { smu, record, seen: std::sync::Arc::clone(&seen) }), Some(stock_8500g()));
    save(&mut c, "a", json!({"smu": {"fast_w": 70, "co_cores": {"1": -5}}}));
    save(&mut c, "b", json!({"smu": {"slow_w": 60, "co_cores": {"0": -5}}}));
    let a = SmuTune { fast_w: Some(70), co_cores: [(1, -5)].into(), ..Default::default() };
    apply(&mut c, "a");
    let at = std::mem::take(&mut *seen.lock().unwrap());
    assert!(!at.is_empty() && at.iter().all(|on| *on == a), "{at:?}");
    // From one to the other, both may be on until the last command.
    apply(&mut c, "b");
    let at = std::mem::take(&mut *seen.lock().unwrap());
    let both = SmuTune { slow_w: Some(60), co_cores: [(0, -5), (1, -5)].into(), ..a };
    assert!(!at.is_empty() && at.iter().all(|on| *on == both), "{at:?}");
    let left = json!(c.status(1)["smu"]["applied"]);
    assert_eq!((&left["fast_w"], &left["slow_w"], &left["co_cores"]), (&Value::Null, &json!(60), &json!({"0": -5})));
    // Of two offsets the deeper: with the milder one on record, `restore`
    // put the clocks back over the other.
    for (smu, deeper) in [(json!({"co_cores": {"0": 0, "1": -9}}), [-5, -9]), (json!({"co_all": -7}), [-7, -9]), (json!({"co_all": -2}), [-7, -7]), (json!({}), [-2, -2])] {
        save(&mut c, "c", json!({"smu": smu}));
        apply(&mut c, "c");
        let at = std::mem::take(&mut *seen.lock().unwrap());
        assert!(!at.is_empty() && at.iter().all(|on| [on.offset(0), on.offset(1)] == deeper), "{smu}: {at:?}");
    }
}

#[test]
fn a_refused_curve_optimizer_is_sent_again_with_the_next_apply() {
    // −5 on every core, −10 on core 1; the SMU refuses one or the other.
    for refused in [cmd::CO_ALL, cmd::CO_PER_CORE] {
        let (_f, mut c, fake) = core_8500g(&format!("co-refused-{refused}"));
        save(&mut c, "p", json!({"smu": {"co_all": -5, "co_cores": {"1": -10}}}));
        fake.state().script.insert(refused, [0xFF].into());
        let res = apply(&mut c, "p");
        assert_eq!(res["report"]["errors"].as_array().unwrap().len(), 1, "{res}");
        fake.state().sent.clear();
        // Applied again, it used to report success with nothing sent, and a
        // test would have passed at stock voltage.
        let res = apply(&mut c, "p");
        let off = |core| (cmd::CO_PER_CORE, smu::co_core_arg(core, 0));
        assert_eq!(fake.state().sent, [off(0), off(1), (cmd::CO_ALL, smu::co_arg(-5)), (cmd::CO_PER_CORE, smu::co_core_arg(1, -10))], "{res}");
        assert_eq!(res["report"]["errors"], json!([]), "{res}");
        // Once it is on, an apply that changes nothing sends nothing.
        fake.state().sent.clear();
        apply(&mut c, "p");
        assert!(fake.state().sent.is_empty(), "{:x?}", fake.state().sent);
    }
}

/// The panel marks the rows the last report names, so each report names
/// every setting that is not on, not only what changed with it.
#[test]
fn a_report_names_every_setting_that_is_not_on() {
    let (_f, mut c, fake) = core_8500g("full-report");
    save(&mut c, "p", json!({"smu": {"fast_w": 60, "co_all": -5, "co_cores": {"1": -10}}}));
    for id in [cmd::FAST_LIMIT, cmd::CO_ALL, cmd::CO_PER_CORE] {
        fake.state().always.insert(id, 0xFF);
    }
    let named = |answer: &Value| -> Vec<String> {
        let errors = answer["report"]["errors"].as_array().unwrap();
        errors.iter().map(|e| e.as_str().unwrap().split(':').next().unwrap().to_string()).collect()
    };
    assert_eq!(named(&apply(&mut c, "p")), ["fast", "co_all", "co[1]"]);
    let res = call(&mut c, json!({"cmd": "edit", "profile": "p", "changes": {"cpu.epp": "power"}})).unwrap();
    assert_eq!(named(&res), ["fast", "co_all", "co[1]"], "an edit of something else");
    // A resume from suspend puts everything on again.
    fake.state().always.clear();
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    fake.state().always = [(cmd::FAST_LIMIT, 0xFF), (cmd::CO_PER_CORE, 0xFF)].into();
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!((c.active.as_str(), named(&c.status(1)["last_report"])), ("p", vec!["fast".into(), "co[1]".into()]), "after a resume");
}

/// What core `core` was set to after each Curve Optimizer command.
fn offsets_of(fake: &FakeSmu, core: u32) -> Vec<i32> {
    let value = |arg: u32| ((arg << 12) as i32) >> 12;
    let sent = fake.state().sent.clone();
    sent.iter().filter(|(id, arg)| *id == cmd::CO_ALL || *id == cmd::CO_PER_CORE && arg >> 20 == core).map(|(_, arg)| value(*arg)).collect()
}

#[test]
fn a_core_with_a_milder_offset_never_gets_the_all_core_one() {
    // Core 1 is not stable at the −20 the others run at.
    let (_f, mut c, fake) = core_8500g("co-milder");
    save(&mut c, "p", json!({"smu": {"co_all": -20, "co_cores": {"1": -5}}}));
    apply(&mut c, "p");
    assert_eq!((offsets_of(&fake, 0), offsets_of(&fake, 1)), (vec![-20], vec![-5]), "straight there");
    assert_eq!(c.status(1)["smu"]["applied"]["co_all"], json!(-20));
    // Another core edited: core 1 stays where it is.
    fake.state().sent.clear();
    call(&mut c, json!({"cmd": "edit", "profile": "p", "changes": {"smu.co_cores.0": -25}, "apply": true})).unwrap();
    assert_eq!(offsets_of(&fake, 0).last(), Some(&-25));
    assert!(offsets_of(&fake, 1).iter().all(|v| *v == -5), "{:?}", offsets_of(&fake, 1));
    // The SMU refuses core 1's own command: it keeps what it had.
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    apply(&mut c, "balanced");
    fake.state().sent.clear();
    fake.state().script.insert(cmd::CO_PER_CORE, [1, 0xFF].into());
    let res = apply(&mut c, "p");
    assert_eq!(res["report"]["errors"].as_array().unwrap().len(), 1, "{res}");
    assert!(!offsets_of(&fake, 1).contains(&-20), "{:?}", offsets_of(&fake, 1));
    // Back to stock: one command for every core, as before.
    fake.state().sent.clear();
    apply(&mut c, "balanced");
    assert!(fake.state().sent.contains(&(cmd::CO_ALL, 0)));
    assert_eq!(c.status(1)["smu"]["applied"]["co_cores"], json!({}));
}

// "Could not put the SMU back to stock for co[1]. Reboot to restore it.", of
// a core that was at stock.
#[test]
fn a_core_that_had_no_offset_needs_no_reboot() {
    let (_f, mut c, fake) = core_8500g("co-at-stock");
    save(&mut c, "p", json!({"smu": {"co_cores": {"0": -10, "1": 0}}}));
    save(&mut c, "up", json!({"smu": {"co_cores": {"0": 5}}}));
    save(&mut c, "zero", json!({"smu": {"co_cores": {"0": 0}}}));
    save(&mut c, "passive", json!({"cpu": {"pstate_mode": "passive"}}));
    let mut held = |profile: &str, refused: u32| {
        fake.state().always = [(refused, 0xFF)].into();
        apply(&mut c, profile);
        c.status(1)["smu"]["needs_reboot"].clone()
    };
    // Each core set by itself.
    assert_eq!(held("up", cmd::CO_PER_CORE), json!([]));
    assert_eq!(held("up", cmd::CO_PER_CORE), json!([]));
    held("p", 0);
    assert_eq!(held("balanced", cmd::CO_PER_CORE), json!(["co[0]"]));
    held("p", 0);
    assert_eq!(held("passive", cmd::CO_PER_CORE), json!(["co[0]"]), "with the clocks set up anew");
    held("balanced", 0);
    assert_eq!(held("up", cmd::CO_PER_CORE), json!([]));
    held("p", 0);
    assert_eq!(held("balanced", cmd::CO_ALL), json!([]), "no offset for all cores was on");
    // Unless its 0 was refused too: it may have the offset from before.
    held("p", 0);
    held("zero", cmd::CO_PER_CORE);
    assert_eq!(held("balanced", cmd::CO_PER_CORE), json!(["co[0]", "co[1]"]));
}

#[test]
fn no_core_is_left_out_when_each_is_set_by_itself() {
    let (f, mut c, fake) = core_8500g("co-each");
    save(&mut c, "deep", json!({"smu": {"co_cores": {"1": -30}}}));
    save(&mut c, "each", json!({"smu": {"co_all": -20, "co_cores": {"0": -5}}}));
    apply(&mut c, "deep");
    // Core 1 is switched off: it would come back at −30.
    let topology = f.root.join("sys/devices/system/cpu/cpu1/topology");
    std::fs::rename(&topology, f.dir.join("topology")).unwrap();
    apply(&mut c, "each");
    assert_eq!(offsets_of(&fake, 1).last(), Some(&-20));
    std::fs::rename(f.dir.join("topology"), &topology).unwrap();
    // One the SMU refuses is on record with what it had.
    save(&mut c, "up", json!({"smu": {"co_cores": {"0": 5}}}));
    fake.state().always = [(cmd::CO_PER_CORE, 0xFF), (cmd::CO_ALL, 0xFF)].into();
    apply(&mut c, "up");
    assert_eq!(c.status(1)["smu"]["applied"]["co_cores"], json!({"0": -5, "1": -20}));
}

/// One command, what boost, the amd-pstate mode and SMT were then, and the
/// two cores' offsets before and after it.
#[derive(Clone)]
struct Sent {
    id: u32,
    cpu: [String; 3],
    before: [i32; 2],
    after: [i32; 2],
}

/// A mailbox that notes them.
#[derive(Clone)]
struct Watched {
    smu: FakeSmu,
    root: std::path::PathBuf,
    log: std::sync::Arc<std::sync::Mutex<Vec<Sent>>>,
}

impl SmuIo for Watched {
    fn mp1_raw(&self, id: u32, arg0: u32) -> u32 {
        let mut log = self.log.lock().unwrap();
        let before = log.last().map_or([0, 0], |s| s.after);
        let mut after = before;
        let v = ((arg0 << 12) as i32) >> 12;
        let answer = self.smu.mp1_raw(id, arg0);
        match id {
            _ if answer != 1 => {}
            cmd::CO_ALL => after = [v, v],
            cmd::CO_PER_CORE => after[(arg0 >> 20) as usize] = v,
            _ => {}
        }
        let cpu = ["cpufreq/boost", "amd_pstate/status", "smt/control"].map(|p| r(&self.root, &format!("/sys/devices/system/cpu/{p}")));
        log.push(Sent { id, cpu, before, after });
        answer
    }

    fn read_table(&self, sys: &omarchy_oc::util::Sys) -> Result<PmLimits, String> {
        self.smu.read_table(sys)
    }
}

impl Watched {
    fn log(&self) -> Vec<Sent> {
        self.log.lock().unwrap().clone()
    }
}

/// On a kept profile that is stable at −40 and −30 only without boost.
fn undervolted(name: &str) -> (Fake, Core, Watched) {
    let (f, mut c, smu) = core_8500g(name);
    let watch = Watched { smu, root: f.root.clone(), log: Default::default() };
    c.set_smu(Box::new(watch.clone()), Some(stock_8500g()));
    save(&mut c, "quiet", json!({"cpu": {"boost": false}, "smu": {"fast_w": 30, "co_all": -40, "co_cores": {"1": -30}}}));
    apply(&mut c, "quiet");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    assert_eq!(watch.log().last().unwrap().after, [-40, -30]);
    (f, c, watch)
}

// An undervolt that is stable at low clocks was still on when the clocks and
// limits of the next profile were: a load at that moment could hang the
// machine, on Revert and on the watchdog's way out too.
#[test]
fn an_undervolt_goes_before_the_clocks_and_limits_it_went_with() {
    let (f, mut c, watch) = undervolted("ease");
    save(&mut c, "loud", json!({"smu": {"fast_w": 120, "co_all": -20, "co_cores": {"1": -5}}}));
    save(&mut c, "sick", json!({"smu": {"fast_w": 120, "co_cores": {"0": 10, "1": -20}}}));
    // From the first command under the new clocks or a new power limit on.
    let check = |from: usize, next: [i32; 2]| {
        let log = watch.log().split_off(from);
        let new = log.iter().position(|s| s.cpu[0] == "1" || s.id == cmd::FAST_LIMIT).unwrap();
        for on in log[new..].iter().flat_map(|s| [s.before, s.after]) {
            assert!(on[0] >= next[0] && on[1] >= next[1], "{on:?} on the way to {next:?}");
        }
        assert_eq!(log.last().unwrap().after, next);
    };
    for (next, offsets) in [("loud", [-20, -5]), ("sick", [10, -20]), ("stock", [0, 0])] {
        let from = watch.log().len();
        apply(&mut c, next);
        check(from, offsets);
        apply(&mut c, "quiet");
    }
    // The daemon died: `restore` runs without it.
    let from = watch.log().len();
    drop(c);
    omarchy_oc::daemon::restore_with(omarchy_oc::util::Sys::new(&f.root), f.paths(), |_| Ok(Box::new(watch.clone())));
    check(from, [0, 0]);
}

// With one core milder than the rest each is set by itself. Refused that,
// they kept the deeper undervolt of the profile before, under the new clocks:
// the command for all cores, which the SMU took, was never sent.
#[test]
fn a_core_refused_its_own_offset_does_not_keep_a_deeper_one() {
    let (_f, mut c, watch) = undervolted("co-own-refused");
    save(&mut c, "loud", json!({"smu": {"fast_w": 120, "co_all": -20, "co_cores": {"1": -5}}}));
    save(&mut c, "sick", json!({"smu": {"fast_w": 120, "co_cores": {"0": 10}}}));
    save(&mut c, "even", json!({"cpu": {"boost": false}, "smu": {"fast_w": 30, "co_all": -40}}));
    for (from, next) in [("quiet", "loud"), ("even", "sick"), ("quiet", "stock")] {
        watch.smu.state().always.clear();
        apply(&mut c, from);
        let sent = watch.log().len();
        watch.smu.state().always.insert(cmd::CO_PER_CORE, 0xFF);
        apply(&mut c, next);
        let log = watch.log().split_off(sent);
        let new = log.iter().position(|s| s.cpu[0] == "1" || s.id == cmd::FAST_LIMIT).unwrap();
        for on in log[new..].iter().flat_map(|s| [s.before, s.after]) {
            assert_eq!(on, [0, 0], "on the way to {next}");
        }
        let st = c.status(1);
        match next {
            "loud" => assert_eq!(st["smu"]["applied"]["co_cores"], json!({"1": -30})),
            "sick" => assert_eq!((&st["smu"]["needs_reboot"], &st["alert"]), (&json!([]), &Value::Null)),
            _ => {}
        }
        // Milder than asked for: nothing to take back a second later.
        if next != "stock" {
            c.tick();
            assert_eq!(watch.log().len(), sent + log.len(), "{next}");
        }
    }
}

// A new amd-pstate driver starts with boost on and without clock limits, and
// threads that come online have none either.
#[test]
fn no_undervolt_is_on_while_the_clocks_are_set_up_anew() {
    for (name, key, value, i, now) in [("ease-mode", "cpu.pstate_mode", "passive", 1, "passive"), ("ease-smt", "cpu.smt", "false", 2, "off")] {
        let (_f, mut c, watch) = undervolted(name);
        call(&mut c, json!({"cmd": "edit", "profile": "quiet", "changes": {key: value}})).unwrap();
        let log = watch.log();
        let new = log.iter().find(|s| s.cpu[i] == now).unwrap();
        assert_eq!(new.before, [0, 0], "{key}");
        assert_eq!(log.last().unwrap().after, [-40, -30], "{key}");
    }
}

#[test]
fn a_core_that_would_take_the_all_core_offset_needs_apply() {
    // Core 1 is held at 0: it is not stable at the −20 the others run at.
    let (_f, mut c, fake) = core_8500g("co-clear");
    save(&mut c, "p", json!({"smu": {"co_all": -20, "co_cores": {"1": 0}}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    fake.state().sent.clear();
    // Without its own value it takes the −20.
    let clear = json!({"smu.co_cores.1": null});
    let err = call(&mut c, json!({"cmd": "edit", "profile": "p", "changes": clear})).unwrap_err();
    assert_eq!(err, "risky changes need Apply: smu.co_cores.1");
    assert!(fake.state().sent.is_empty(), "{:x?}", fake.state().sent);
    let res = call(&mut c, json!({"cmd": "edit", "profile": "p", "changes": clear, "apply": true})).unwrap();
    assert_eq!((&res["pending"], &res["kind"]), (&json!(true), &json!("keep")), "{res}");
    // Under an all-core value at stock a clear goes to stock: safe, live.
    save(&mut c, "q", json!({"smu": {"co_cores": {"1": -5}}}));
    apply(&mut c, "q");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "q", "changes": clear})).unwrap();
    assert_eq!(res["pending"], json!(false), "{res}");
}

// ---- detect is passive: no SMU access at all (I2) ------------------------------

#[test]
fn passive_never_touches_the_smn_window() {
    let f = Fake::new("passive-smn");
    // The fake CPU is a Phoenix-family APU, so a managing daemon would open
    // the mailbox; give it a config space to scribble on.
    let cfgp = f.root.join("sys/bus/pci/devices/0000:00:00.0/config");
    std::fs::create_dir_all(cfgp.parent().unwrap()).unwrap();
    std::fs::write(&cfgp, vec![0u8; 256]).unwrap();
    let mut c = Core::passive(omarchy_oc::util::Sys::new(&f.root), f.paths());
    c.tick();
    assert_eq!(std::fs::read(&cfgp).unwrap(), vec![0u8; 256], "no SMN index/data access");
    assert!(!f.root.join("run/omarchy-oc/smn.lock").exists(), "the mailbox was never opened");
    let st = c.status(1);
    assert_eq!(st["caps"]["smu"], json!(false));
    assert!(st["caps"]["smu_error"].as_str().unwrap_or("").contains("read-only"), "{}", st["caps"]);
    assert!(!f.paths().run("info.json").exists(), "detect leaves the daemon's info.json alone");
}

#[test]
fn passive_without_config_space_reports_smu_unavailable() {
    let f = Fake::new("passive-nocfg");
    let c = Core::passive(omarchy_oc::util::Sys::new(&f.root), f.paths());
    let st = c.status(1);
    assert_eq!(st["caps"]["smu"], json!(false));
    let e = st["caps"]["smu_error"].as_str().unwrap_or("");
    assert!(!e.contains("host bridge"), "the config space was not even opened: {e}");
}

// ---- forking a built-in never overwrites a user profile (I3, R21) -------------

#[test]
fn fork_never_overwrites_an_edited_custom() {
    let f = Fake::new("fork-free-name");
    let mut c = f.core();
    // "custom" exists but is still the empty default: the fork takes it.
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "balanced", "changes": {"cpu.epp": "power"}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    // Now "custom" holds the user's edits: the next fork goes elsewhere.
    call(&mut c, json!({"cmd": "apply", "profile": "eco"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "eco", "changes": {"cpu.epp": "performance"}})).unwrap();
    assert_eq!(res["profile"], json!("custom-2"), "{res}");
    assert_eq!(c.active, "custom-2");
    assert_eq!(c.cfg.profiles["custom"].cpu.epp.as_deref(), Some("power"), "untouched");
    assert_eq!(c.cfg.profiles["custom-2"].cpu.epp.as_deref(), Some("performance"));
    // And the next free number after that.
    call(&mut c, json!({"cmd": "apply", "profile": "stock"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "stock", "changes": {"gpu.max_mhz": 2000}})).unwrap();
    assert_eq!(res["profile"], json!("custom-3"), "{res}");
    // A deleted "custom" is free again.
    call(&mut c, json!({"cmd": "delete", "profile": "custom"})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "eco"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "eco", "changes": {"cpu.epp": "power"}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
}

// ---- a CLI test killed with -9 does not leave `stress` set (F1) ----------------

#[test]
fn cli_stress_whose_process_is_gone_is_cleared() {
    let f = Fake::new("stress-dead-pid");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    // No /proc/999999 in the fake tree: that CLI is gone (killed with -9).
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu", "pid": 999999})).unwrap();
    assert!(f.dir.join("state/dirty").exists());
    c.tick();
    let st = c.status(1);
    assert_eq!(st["stress"], Value::Null, "{}", st["stress"]);
    assert!(!f.dir.join("state/dirty").exists(), "dirty cleared with it");
    assert_eq!(profile_status(&c, "performance")["cpu_test"], Value::Null, "no verdict recorded");
    // A new test can start.
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu", "pid": 999999})).unwrap();
}

#[test]
fn cli_stress_whose_process_runs_stays() {
    let f = Fake::new("stress-live-pid");
    w(&f.root, "/proc/4242/comm", "omarchy-oc");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu", "pid": 4242})).unwrap();
    c.tick();
    assert_eq!(c.status(1)["stress"]["kind"], json!("cpu"));
    call(&mut c, json!({"cmd": "stress-end", "kind": "cpu", "passed": true, "errors": 0, "seconds": 60.0})).unwrap();
    // Without a pid (an older CLI) nothing is cleared behind its back.
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    c.tick();
    assert_eq!(c.status(1)["stress"]["kind"], json!("cpu"));
}

#[test]
fn a_cli_test_stopped_early_keeps_the_last_verdict() {
    let f = Fake::new("stress-stopped");
    let mut c = f.core();
    let mut run = |kind: &str, passed: bool, errors: u32, completed: bool| {
        call(&mut c, json!({"cmd": "stress-begin", "kind": kind})).unwrap();
        let end = json!({"cmd": "stress-end", "kind": kind, "passed": passed, "errors": errors, "seconds": 9.0, "completed": completed});
        let recorded = call(&mut c, end).unwrap()["recorded"].clone();
        (recorded, profile_status(&c, "stock")[format!("{kind}_test")]["passed"].clone())
    };
    for kind in ["cpu", "mem", "gpu"] {
        assert_eq!(run(kind, true, 0, true), (json!(true), json!(true)), "{kind}");
        // Stopped with Ctrl-C: the CPU and memory testers say "not passed".
        assert_eq!(run(kind, false, 0, false), (json!(false), json!(true)), "{kind}: neither a pass nor a failure");
        // Errors before the stop are a verdict, and so is a tester that died.
        assert_eq!(run(kind, false, 3, false), (json!(true), json!(false)), "{kind}");
        assert_eq!(run(kind, true, 0, true), (json!(true), json!(true)), "{kind}");
        assert_eq!(run(kind, false, 0, true), (json!(true), json!(false)), "{kind}");
    }
}

/// A CLI run outlives a restart of the daemon, which knows nothing of it
/// then, and ends while the daemon runs a test of its own.
#[test]
fn a_cli_run_from_before_a_restart_does_not_end_the_daemons_test() {
    let f = Fake::new("stress-outlives");
    f.tester("omarchy-oc", "exec sleep 30");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    drop(c);
    let mut c = f.core();
    call(&mut c, json!({"cmd": "test-start", "kind": "cpu", "seconds": 60})).unwrap();
    let end = call(&mut c, json!({"cmd": "stress-end", "kind": "cpu", "passed": true, "errors": 0, "seconds": 60.0}));
    assert_eq!(profile_status(&c, "stock")["cpu_test"], Value::Null, "no verdict yet: {end:?}");
    assert!(end.is_err(), "{end:?}");
    let apply = call(&mut c, json!({"cmd": "apply", "profile": "performance"}));
    assert!(apply.unwrap_err().contains("stop the test first"), "nothing changes under the test");
    call(&mut c, json!({"cmd": "test-stop"})).unwrap();
}

// ---- read-only status additions: trip log, test peaks, throttle latch, session peaks ----

const GPU_DEV: &str = "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0";

#[test]
fn watchdog_trip_is_logged_and_persisted() {
    let f = Fake::new("wd-trip-log");
    let mut c = f.core();
    assert_eq!(c.status(1)["watchdog"]["last_trip"], Value::Null, "no trip yet");
    call(&mut c, json!({"cmd": "watchdog", "gpu_max_c": 60, "seconds": 1})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), "71000");
    c.tick();
    assert_eq!(c.active, "stock");
    let trip = c.status(1)["watchdog"]["last_trip"].clone();
    assert_eq!(trip["reason"], json!("gpu_temp"), "{trip}");
    assert_eq!(trip["value"], json!(71.0));
    assert_eq!(trip["from"], json!("performance"));
    assert_eq!(trip["to"], json!("stock"));
    assert!(trip["time"].as_f64().unwrap() > 1.0e9);
    // On disk: a restarted daemon still knows.
    drop(c);
    let c = f.core();
    assert_eq!(c.status(1)["watchdog"]["last_trip"], trip);
}

#[test]
fn watchdog_trips_on_vram_temperature() {
    let f = Fake::new("wd-vram");
    let mut c = f.core();
    assert_eq!(c.status(1)["watchdog"]["vram_max_c"], json!(95.0), "the default trip");
    // The request clamps to a sane range.
    assert_eq!(call(&mut c, json!({"cmd": "watchdog", "vram_max_c": 200})).unwrap()["vram_max_c"], json!(110.0));
    assert_eq!(call(&mut c, json!({"cmd": "watchdog", "vram_max_c": 10})).unwrap()["vram_max_c"], json!(60.0));
    call(&mut c, json!({"cmd": "watchdog", "vram_max_c": 80, "seconds": 2})).unwrap();
    let h = format!("{GPU_DEV}/hwmon/hwmon2");
    w(&f.root, &format!("{h}/temp3_label"), "vram");
    w(&f.root, &format!("{h}/temp3_input"), "86000");
    // On stock there is nothing to fall back from.
    c.tick();
    c.tick();
    assert_eq!(c.active, "stock");
    assert_eq!(c.status(1)["watchdog"]["last_trip"], Value::Null, "no trip on stock");
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    // One hot second is not enough; a cool one resets the count.
    c.tick();
    w(&f.root, &format!("{h}/temp3_input"), "70000");
    c.tick();
    w(&f.root, &format!("{h}/temp3_input"), "86000");
    c.tick();
    assert_eq!(c.active, "performance", "the hold is the same seconds as the other trips");
    c.tick();
    assert_eq!(c.active, "stock");
    let trip = c.status(1)["watchdog"]["last_trip"].clone();
    assert_eq!(trip["reason"], json!("vram_temp"), "{trip}");
    assert_eq!(trip["value"], json!(86.0));
    assert_eq!((trip["from"].as_str(), trip["to"].as_str()), (Some("performance"), Some("stock")));
    assert!(c.status(1)["alert"].as_str().unwrap_or("").contains("GPU memory at 86 °C"), "{}", c.status(1)["alert"]);
}

#[test]
fn per_core_pass_is_kept_apart_from_the_newest_cpu_run() {
    let f = Fake::new("per-core-record");
    let mut c = f.core();
    c.tick();
    let t0 = omarchy_oc::util::now();
    // A CLI per-core run reports kind "cpu"; its per-core phases tell.
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    c.tick();
    let load = json!({"from": t0, "cores": [{"core": 0, "cpu": 0, "from": t0}, {"core": 1, "cpu": 1, "from": t0}]});
    call(&mut c, json!({"cmd": "stress-end", "kind": "cpu", "passed": true, "errors": 0, "seconds": 60.0, "load": load})).unwrap();
    let p = profile_status(&c, "stock");
    assert_eq!(p["cpu_test"]["kind"], json!("cpu-per-core"), "{p}");
    assert_eq!(p["cpu_per_core_test"]["kind"], json!("cpu-per-core"));
    assert_eq!(p["cpu_per_core_test"]["passed"], json!(true));
    // An all-core run after it is the newest CPU run; the per-core pass stays.
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    c.tick();
    call(&mut c, json!({"cmd": "stress-end", "kind": "cpu", "passed": true, "errors": 0, "seconds": 120.0})).unwrap();
    let p = profile_status(&c, "stock");
    assert_eq!(p["cpu_test"]["kind"], json!("cpu"), "{p}");
    assert_eq!(p["cpu_test"]["seconds"], json!(120.0));
    assert_eq!(p["cpu_per_core_test"]["seconds"], json!(60.0), "the per-core pass is kept");
    // A GPU run is a GPU run.
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    call(&mut c, json!({"cmd": "stress-end", "kind": "gpu", "passed": true, "errors": 0, "seconds": 5.0})).unwrap();
    assert_eq!(profile_status(&c, "stock")["gpu_test"]["kind"], json!("gpu"));
}

#[test]
fn stability_test_records_peaks_over_its_window() {
    let f = Fake::new("test-peaks");
    let mut c = f.core();
    let cur = |c: u32| format!("/sys/devices/system/cpu/cpu{c}/cpufreq/scaling_cur_freq");
    // Before the run: a high clock that must not count.
    w(&f.root, &cur(0), "5000000");
    w(&f.root, &cur(1), "5000000");
    c.tick();
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
    // The light-load reference phase: an idle clock that must not count.
    w(&f.root, &cur(0), "600000");
    w(&f.root, &cur(1), "600000");
    c.tick();
    std::thread::sleep(std::time::Duration::from_millis(2));
    // The CLI reports when the load began (its first loaded phase).
    let from = omarchy_oc::util::now();
    for khz in ["4000000", "3000000", "3500000"] {
        w(&f.root, &cur(0), khz);
        w(&f.root, &cur(1), khz);
        c.tick();
    }
    let res = call(&mut c, json!({"cmd": "stress-end", "kind": "cpu", "passed": true, "errors": 0, "seconds": 3.0, "load": {"from": from}})).unwrap();
    let peaks = &res["result"]["peaks"];
    assert_eq!(peaks["cpu_mhz_avg"], json!(3500.0), "{peaks}");
    assert_eq!(peaks["cpu_mhz_min"], json!(3000.0));
    assert_eq!(peaks["cpu_mhz_series"], json!("cpu_mhz"));
    assert_eq!(peaks["samples"], json!(3));
    assert!(peaks.get("cpu_temp").is_none(), "no CPU sensor in the fake: left out");
    assert!(peaks.get("gpu_temp").is_none(), "a CPU run carries no GPU figures");
    assert_eq!(profile_status(&c, "stock")["cpu_test"]["peaks"], *peaks, "in the profile's status entry");

    // A GPU run with no load window (an older CLI): the RC6 samples (0 MHz)
    // before the load are skipped.
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    for (mhz, temp) in [("0", "50000"), ("2000", "70000"), ("2400", "82000")] {
        w(&f.root, &format!("{GPU_DEV}/tile0/gt0/freq0/act_freq"), mhz);
        w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), temp);
        c.tick();
    }
    let res = call(&mut c, json!({"cmd": "stress-end", "kind": "gpu", "passed": true, "errors": 0, "seconds": 2.0})).unwrap();
    let peaks = &res["result"]["peaks"];
    assert_eq!(peaks["gpu_temp"], json!(82.0), "{peaks}");
    assert_eq!(peaks["gpu_mhz_avg"], json!(2200.0));
    assert!(peaks.get("cpu_mhz_avg").is_none());
    assert_eq!(profile_status(&c, "stock")["gpu_test"]["peaks"]["gpu_temp"], json!(82.0));
}

#[test]
fn status_carries_throttle_latch_session_peaks_and_vram() {
    let f = Fake::new("status-latch");
    let mut c = f.core();
    let reasons = format!("{GPU_DEV}/tile0/gt0/freq0/throttle/reasons");
    w(&f.root, &reasons, "reason_pl1 reason_thermal");
    w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), "77000");
    c.tick();
    w(&f.root, &reasons, "none");
    w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), "60000");
    c.tick();
    let st = c.status(5);
    let g = &st["gpu"];
    assert_eq!(g["throttle_last"]["reasons"], json!(["reason_pl1", "reason_thermal"]), "{g}");
    assert!(g["throttle_last"]["time"].is_number());
    assert_eq!(g["throttle_counts"], json!({"reason_pl1": 1, "reason_thermal": 1}));
    assert_eq!(g["throttle_seconds"], json!({"reason_pl1": 1, "reason_thermal": 1}));
    assert_eq!(st["peaks"]["gpu_temp"]["value"], json!(77.0), "{}", st["peaks"]);
    assert!(st["peaks"]["gpu_temp"]["time"].is_number());
    assert_eq!(st["peaks"]["cpu_mhz_max"]["value"], json!(3000.0));
    assert_eq!(st["peaks"]["cpu_temp"], Value::Null, "never read");
    assert!(st["peaks"]["since"].is_number());
    // 8 GiB Resizable BAR in the fake; no DRM clients, so nothing in use is known.
    assert_eq!(g["reading"]["vram_total_mib"], json!(8192.0));
    assert_eq!(g["reading"]["vram_used_pct"], Value::Null);
    assert!(st["history"]["series"]["vram_used_pct"].is_array());
    assert_eq!(st["health"]["recent_events"], json!([]));
}

#[test]
fn history_carries_tier_clocks_on_a_hybrid_cpu() {
    let cpu = "/sys/devices/system/cpu";
    // The fake's two threads share one core type: no tier series.
    let f = Fake::new("hist-uniform");
    let mut c = f.core();
    c.tick();
    c.tick();
    let st = c.status(5);
    assert!(st["history"]["series"]["cpu_mhz"].is_array());
    assert!(st["history"]["series"].get("cpu_mhz_fast").is_none(), "{}", st["history"]);
    assert!(st["history"]["series"].get("cpu_mhz_dense").is_none());

    // cpu1 a compact core (prefcore ranking well below cpu0's).
    let f = Fake::new("hist-hybrid");
    w(&f.root, &format!("{cpu}/cpu0/cpufreq/amd_pstate_prefcore_ranking"), "231");
    w(&f.root, &format!("{cpu}/cpu1/cpufreq/amd_pstate_prefcore_ranking"), "150");
    w(&f.root, &format!("{cpu}/cpu0/cpufreq/scaling_cur_freq"), "5000000");
    w(&f.root, &format!("{cpu}/cpu1/cpufreq/scaling_cur_freq"), "3600000");
    let mut c = f.core();
    c.tick();
    c.tick();
    let st = c.status(5);
    let n = st["history"]["t"].as_array().unwrap().len();
    let fast = st["history"]["series"]["cpu_mhz_fast"].as_array().unwrap();
    let dense = st["history"]["series"]["cpu_mhz_dense"].as_array().unwrap();
    assert_eq!((fast.len(), dense.len()), (n, n), "one value per tick, like the other series");
    // The newest sample is the status's own tier clock.
    let tier = &st["cpu"]["reading"]["tier_mhz"];
    assert_eq!(fast[n - 1], tier["fast"], "{}", st["history"]);
    assert_eq!(dense[n - 1], tier["dense"]);
    assert_eq!(fast[n - 1], json!(5000.0));
    assert_eq!(dense[n - 1], json!(3600.0));
}

// ---- fans join the profile system ------------------------------------------

/// A stand-in for omarchy-fand's control socket under the fake root: the
/// status / mode / profile / curve (fork on first edit) / curve-remove /
/// tuning commands, with the state the test reads back.
#[derive(Default)]
struct FakeFand {
    profile: String,
    /// "curve", or "auto" when the BIOS runs the fans.
    mode: String,
    custom: serde_json::Map<String, Value>,
    tuning: Value,
    log: Vec<Value>,
}

fn fake_fand(root: &std::path::Path) -> std::sync::Arc<std::sync::Mutex<FakeFand>> {
    use std::io::{BufRead, BufReader, Write};
    // Fans::call and Fans::sample map $OMARCHY_FANS_RUN through the fake root.
    unsafe { std::env::set_var("OMARCHY_FANS_RUN", "/fans") };
    let dir = root.join("fans");
    std::fs::create_dir_all(&dir).unwrap();
    let status = |f: &FakeFand| json!({"profile": f.profile, "mode": f.mode, "fans": []});
    let state = std::sync::Arc::new(std::sync::Mutex::new(FakeFand { profile: "balanced".into(), mode: "curve".into(), ..Default::default() }));
    std::fs::write(dir.join("status.json"), status(&state.lock().unwrap()).to_string()).unwrap();
    let preset = json!({"cpu": {"cpu": [[30, 20], [80, 100]]}, "case": {"cpu": [[30, 20], [80, 100]], "gpu": [[40, 20], [85, 100]]}, "gpu": {"gpu": [[50, 0], [90, 100]]}});
    let sock = std::os::unix::net::UnixListener::bind(dir.join("control.sock")).unwrap();
    let st = state.clone();
    std::thread::spawn(move || {
        for s in sock.incoming().flatten() {
            let mut line = String::new();
            let mut w = s.try_clone().unwrap();
            BufReader::new(s).read_line(&mut line).unwrap();
            let req: Value = serde_json::from_str(&line).unwrap();
            let mut f = st.lock().unwrap();
            f.log.push(req.clone());
            let (role, sensor) = (req["role"].as_str().unwrap_or("").to_string(), req["sensor"].as_str().unwrap_or("").to_string());
            let result = match req["cmd"].as_str().unwrap() {
                "status" => status(&f),
                "mode" => {
                    f.mode = req["mode"].as_str().unwrap().into();
                    json!({"mode": f.mode})
                }
                "profile" => {
                    f.profile = req["name"].as_str().unwrap().into();
                    f.mode = "curve".into();
                    json!({"profile": f.profile})
                }
                "curve" => {
                    if f.profile != "custom" {
                        f.custom = preset.as_object().unwrap().clone();
                    }
                    f.custom.entry(role).or_insert(json!({}))[&sensor] = req["points"].clone();
                    f.profile = "custom".into();
                    f.mode = "curve".into();
                    json!({"profile": "custom", "curves": f.custom})
                }
                "curve-remove" => {
                    if let Some(o) = f.custom.get_mut(&role).and_then(Value::as_object_mut).filter(|o| o.len() > 1) {
                        o.remove(&sensor);
                    }
                    json!({"curves": f.custom})
                }
                "tuning" => {
                    f.tuning = req.clone();
                    json!({})
                }
                other => panic!("unexpected fand command {other}"),
            };
            // Written every second there: never old while it runs.
            let _ = std::fs::write(dir.join("status.json"), status(&f).to_string());
            let _ = w.write_all(format!("{}\n", json!({"ok": true, "result": result})).as_bytes());
        }
    });
    state
}

#[test]
fn fan_edits_fork_into_custom_and_own_curves_run_from_the_profile() {
    let f = Fake::new("fan-fork");
    let fand = fake_fand(&f.root);
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    assert_eq!(fand.lock().unwrap().profile, "performance", "Perf sets the Cool curve");

    // A curve preset picked on the Fans page while Perf is active: a copy
    // of Perf, saved as custom and made active, runs it.
    let res = call(&mut c, json!({"cmd": "edit", "profile": "performance", "changes": {"fans.profile": "silent"}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    assert_eq!(c.active, "custom");
    assert_eq!(fand.lock().unwrap().profile, "silent");
    assert_eq!(c.cfg.profiles["custom"].cpu.governor.as_deref(), Some("performance"), "the rest is Perf's");

    // A dragged point on custom: the whole curve set, saved in the profile
    // and pushed into omarchy-fand's custom slot; the slot's case/gpu curve,
    // which the profile does not have, goes.
    let curves = json!({"cpu": {"cpu": [[40, 10], [80, 100]]}, "case": {"cpu": [[50, 20], [90, 100]]}, "gpu": {"gpu": [[55, 0], [90, 100]]}});
    let res = call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {
        "fans.profile": "custom", "fans.curves": curves, "fans.tuning": {"ramp_up": 12.0, "ramp_down": 2.0, "hysteresis": 4.0}}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    assert_eq!(res["report"]["errors"], json!([]), "{res}");
    {
        let fd = fand.lock().unwrap();
        assert_eq!(fd.profile, "custom");
        assert_eq!(Value::Object(fd.custom.clone()), json!({"cpu": {"cpu": [[40.0, 10.0], [80.0, 100.0]]}, "case": {"cpu": [[50.0, 20.0], [90.0, 100.0]]}, "gpu": {"gpu": [[55.0, 0.0], [90.0, 100.0]]}}));
        assert_eq!(fd.tuning["ramp_up"], json!(12.0));
    }
    assert!(c.cfg.profiles["custom"].fans.runs_own_curves());

    // Another profile's preset, then custom again: its own curves come back
    // from the profile, not from whatever the slot held.
    call(&mut c, json!({"cmd": "apply", "profile": "eco"})).unwrap();
    assert_eq!(fand.lock().unwrap().profile, "silent");
    fand.lock().unwrap().custom.clear();
    call(&mut c, json!({"cmd": "apply", "profile": "custom"})).unwrap();
    {
        let fd = fand.lock().unwrap();
        assert_eq!(fd.profile, "custom");
        assert_eq!(fd.custom["gpu"]["gpu"], json!([[55.0, 0.0], [90.0, 100.0]]));
        assert!(fd.custom["case"].get("gpu").is_none());
    }

    // A preset picked on custom keeps the own curves on file, unused.
    call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"fans.profile": "full"}})).unwrap();
    assert_eq!(fand.lock().unwrap().profile, "full");
    assert!(c.cfg.profiles["custom"].fans.curves.is_some());
    assert_eq!(c.active, "custom");
}

#[test]
fn fan_smoothing_edit_forks_into_custom_and_runs_with_the_curves() {
    let f = Fake::new("fan-smooth");
    let fand = fake_fand(&f.root);
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();

    // The panel's Smoothing step on Perf's Cool curve (Fans.tuningEdit):
    // the running set as the profile's own, with the new smoothing. Perf is
    // built in, so it forks into Custom, which becomes active and runs them.
    let cool = json!({"cpu": {"cpu": [[35, 30], [80, 100]]}, "case": {"cpu": [[40, 30], [85, 100]], "gpu": [[50, 30], [90, 100]]}, "gpu": {"gpu": [[45, 15], [88, 100]]}});
    let res = call(&mut c, json!({"cmd": "edit", "profile": "performance", "changes": {
        "fans.profile": "custom", "fans.curves": cool, "fans.tuning": {"ramp_up": 35.0, "ramp_down": 2.5, "hysteresis": 2.0}}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    assert_eq!(res["report"]["errors"], json!([]), "{res}");
    assert_eq!(c.active, "custom");
    assert!(c.cfg.profiles["custom"].fans.runs_own_curves());
    assert_eq!(c.cfg.profiles["custom"].cpu.governor.as_deref(), Some("performance"), "the rest is Perf's");
    {
        let fd = fand.lock().unwrap();
        assert_eq!(fd.profile, "custom");
        assert_eq!(fd.custom["cpu"]["cpu"], json!([[35.0, 30.0], [80.0, 100.0]]), "the curves stay what they were");
        assert_eq!(fd.tuning, json!({"cmd": "tuning", "ramp_up": 35.0, "ramp_down": 2.5, "hysteresis": 2.0}));
    }
    assert_eq!(c.cfg.profile("performance").unwrap().fans.tuning, None, "the built-in itself is untouched");

    // A later step on Custom's own curves: the tuning alone; omarchy-fand
    // gets it, the curves on file stay.
    let res = call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"fans.tuning": {"ramp_up": 35.0, "ramp_down": 2.0, "hysteresis": 3.0}}})).unwrap();
    assert_eq!(res["profile"], json!("custom"), "{res}");
    assert_eq!(fand.lock().unwrap().tuning["hysteresis"], json!(3.0));
    assert_eq!(fand.lock().unwrap().tuning["ramp_down"], json!(2.0));
    assert!(c.cfg.profiles["custom"].fans.runs_own_curves());

    // Outside omarchy-fand's ranges: refused whole, nothing saved or sent.
    let sent = fand.lock().unwrap().log.len();
    for bad in [json!({"ramp_up": 0.5}), json!({"ramp_down": 0.25}), json!({"hysteresis": 12.0})] {
        let before = c.cfg.profiles["custom"].clone();
        assert!(call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"fans.tuning": bad}})).is_err(), "{bad} must be refused");
        assert_eq!(c.cfg.profiles["custom"], before);
    }
    assert_eq!(fand.lock().unwrap().log.len(), sent, "omarchy-fand never saw them");
}

#[test]
fn a_boot_profile_gets_its_fans_when_omarchy_fand_comes_up_later() {
    let f = Fake::new("late-fand");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "base", "profile": "eco"})).unwrap();
    call(&mut c, json!({"cmd": "boot", "enabled": true})).unwrap();
    c.shutdown();
    drop(c);
    f.reboot();
    let mut c = f.core();
    assert_eq!(c.active, "eco");
    // systemd starts the two side by side: this one was faster.
    let fand = fake_fand(&f.root);
    c.tick();
    assert_eq!(fand.lock().unwrap().profile, "silent");
    // Once: what is picked there afterwards stays.
    fand.lock().unwrap().profile = "full".into();
    c.tick();
    assert_eq!(fand.lock().unwrap().profile, "full");
}

#[test]
fn fans_handed_to_the_bios_stay_there() {
    let f = Fake::new("bios-fans");
    let fand = fake_fand(&f.root);
    let mut c = f.core();
    let mode = || fand.lock().unwrap().mode.clone();
    let hand_over = |c: &mut Core| {
        call(c, json!({"cmd": "fans", "req": {"cmd": "mode", "mode": "auto"}})).unwrap();
    };
    call(&mut c, json!({"cmd": "apply", "profile": "performance"})).unwrap();
    hand_over(&mut c);

    // What is not about the fans leaves them: an edit (here it forks the
    // built-in), a resume, a restart of the daemon.
    call(&mut c, json!({"cmd": "edit", "profile": "performance", "changes": {"cpu.max_mhz": 4000}})).unwrap();
    assert_eq!((c.active.as_str(), mode().as_str()), ("custom", "auto"));
    call(&mut c, json!({"cmd": "set", "profile": "custom", "key": "cpu.max_mhz", "value": "4200"})).unwrap();
    assert_eq!(mode(), "auto");
    c.sleep_for(3600.0);
    c.tick();
    assert!(c.message.starts_with("Re-applied"), "{}", c.message);
    assert_eq!(mode(), "auto");
    drop(c);
    let mut c = f.core();
    assert_eq!((c.active.as_str(), mode().as_str()), ("custom", "auto"));

    // A curve picked, also the one the profile has, and a profile applied
    // by hand take them back.
    call(&mut c, json!({"cmd": "edit", "profile": "custom", "changes": {"fans.profile": "performance"}})).unwrap();
    assert_eq!(mode(), "curve");
    hand_over(&mut c);
    call(&mut c, json!({"cmd": "apply", "profile": "custom"})).unwrap();
    assert_eq!(mode(), "curve");
}

#[test]
fn what_omarchy_fand_left_behind_is_not_live() {
    let f = Fake::new("stopped-fand");
    let _fand = fake_fand(&f.root);
    let mut c = f.core();
    c.tick();
    assert_eq!(c.status(1)["fans"]["available"], json!(true));
    // It stopped a minute ago, and its last status is still there.
    let file = std::fs::File::options().write(true).open(f.root.join("fans/status.json")).unwrap();
    file.set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(60)).unwrap();
    c.tick();
    assert_eq!(c.status(1)["fans"], json!({"available": false}));
}

/// Whether `file` is opened while `act` runs.
fn opened(file: &std::path::Path, act: impl FnOnce()) -> bool {
    use std::os::{fd::AsRawFd, fd::FromRawFd, unix::ffi::OsStrExt};
    let path = std::ffi::CString::new(file.as_os_str().as_bytes()).unwrap();
    // SAFETY: a new descriptor, held by this File alone.
    let mut events = unsafe { std::fs::File::from_raw_fd(libc::inotify_init1(libc::IN_NONBLOCK | libc::IN_CLOEXEC)) };
    assert!(unsafe { libc::inotify_add_watch(events.as_raw_fd(), path.as_ptr(), libc::IN_OPEN) } > 0);
    act();
    std::io::Read::read(&mut events, &mut [0; 512]).is_ok()
}

/// xe counts a fan's turns since the last read, by whichever program: of two
/// readers a second, one gets 0 rpm when they come close together.
#[test]
fn omarchy_fands_gpu_fan_is_read_by_it_alone() {
    let f = Fake::new("one-fan-reader");
    let _fand = fake_fand(&f.root);
    let fan1 = f.root.join(GPU_DEV.trim_start_matches('/')).join("hwmon/hwmon2/fan1_input");
    let says = |rpm: Value| {
        let cpu = json!({"id": "it8689/pwm1", "kind": "hwmon", "role": "cpu", "label": "CPU fan", "rpm": 1192});
        let gpu = json!({"id": "xe/gpu", "kind": "gpu", "role": "gpu", "label": "GPU fan", "rpm": rpm});
        w(&f.root, "/fans/status.json", &json!({"profile": "balanced", "mode": "curve", "fans": [cpu, gpu]}).to_string());
    };
    let shown = |c: &Core| c.status(0)["gpu"]["reading"]["fans"].clone();
    std::fs::write(&fan1, "0").unwrap();
    says(json!(1930));
    let mut c = f.core();
    let read = opened(&fan1, || c.tick());
    assert_eq!((shown(&c), read), (json!([{"fan": 1, "rpm": 1930}]), false));

    // It has no speed for this fan, or is gone: nobody else reads it.
    std::fs::write(&fan1, "1200").unwrap();
    says(Value::Null);
    c.tick();
    assert_eq!(shown(&c), json!([{"fan": 1, "rpm": 1200}]));
    std::fs::remove_file(f.root.join("fans/status.json")).unwrap();
    c.tick();
    assert_eq!(shown(&c), json!([{"fan": 1, "rpm": 1200}]));
}

// ---- limits only a reboot can put back ----------------------------------------

/// The 8500G's stock set as plugin/tests/restorable.test.js has it: STAPM
/// reads 0 (no value to send back), PPT fast/slow about 1000 W.
fn stock_8500g() -> PmLimits {
    PmLimits {
        table_version: 4980745,
        stapm_limit: Some(0.0),
        fast_limit: Some(1000.00006),
        slow_limit: Some(1000.00006),
        tctl_limit: Some(95.0),
        tdc_limit: Some(180.00002),
        soc_tdc_limit: Some(35.0),
        edc_limit: Some(250.00002),
        soc_edc_limit: Some(50.000004),
        ..Default::default()
    }
}

fn core_8500g(name: &str) -> (Fake, Core, FakeSmu) {
    let f = Fake::new(name);
    let mut c = f.core();
    let fake = FakeSmu::with_table(stock_8500g());
    c.set_smu(Box::new(fake.clone()), Some(stock_8500g()));
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    (f, c, fake)
}

fn save(c: &mut Core, name: &str, tune: Value) {
    call(c, json!({"cmd": "save", "profile": name, "tune": tune})).unwrap();
}

fn apply(c: &mut Core, name: &str) -> Value {
    call(c, json!({"cmd": "apply", "profile": name})).unwrap()
}

/// A core whose confirm/Keep window is over at the next tick.
fn core_8500g_short(name: &str) -> (Fake, Core, FakeSmu) {
    let (f, mut c, fake) = core_8500g(name);
    c.cfg.confirm_seconds = 0;
    (f, c, fake)
}

/// The seconds left in the open window, taken out of `st`: on a busy machine
/// some of them are gone by the time the status is read.
fn take_remaining(st: &mut Value) -> f64 {
    let left = st["pending"].as_object_mut().expect("an open window").remove("remaining");
    left.and_then(|v| v.as_f64()).expect("its seconds left")
}

#[test]
fn reboot_only_batch_waits_to_see_the_machine_survive() {
    let (f, mut c, fake) = core_8500g("held-only");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    let res = apply(&mut c, "p");
    assert_eq!(res["pending"], json!(true), "{res}");
    assert_eq!(res["kind"], json!("confirm"), "{res}");
    assert_eq!(res["report"]["notes"], json!(["STAPM held until reboot", "confirms in 20 s if the machine stays up"]), "{res}");
    assert_eq!(fake.count(cmd::STAPM_LIMIT), 1);
    c.tick();
    let mut st = c.status(1);
    let left = take_remaining(&mut st);
    assert!((10.0..=20.0).contains(&left), "20 s from the apply, not {left}");
    assert_eq!(st["pending"], json!({"profile": "p", "previous": "balanced", "kind": "confirm", "stays": ["stapm"]}));
    assert_eq!(st["active"], json!("p"));
    assert_eq!(st["base"], json!("p"));
    assert_eq!(st["smu"]["needs_reboot"], json!(["stapm"]), "{}", st["smu"]);
    assert_eq!(st["smu"]["applied"]["stapm_w"], json!(100));
    assert!(st["message"].as_str().unwrap().contains("STAPM held until reboot"), "{}", st["message"]);
    assert_eq!(st["alert"], Value::Null, "nothing failed");
    assert!(f.dir.join("state/dirty").exists(), "guarded like any unconfirmed window");
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(false), "not yet");
}

#[test]
fn surviving_the_window_confirms_as_a_keep_would() {
    let (f, mut c, fake) = core_8500g_short("held-survives");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    let sent = fake.state().sent.len();
    c.tick();
    let st = c.status(1);
    assert_eq!(st["pending"], Value::Null);
    assert_eq!(st["active"], json!("p"), "nothing is reverted");
    assert_eq!(st["base"], json!("p"));
    assert_eq!(fake.state().sent.len(), sent, "nothing sent");
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(true));
    assert_eq!(st["message"], json!("Confirmed \"p\": the machine stayed up"));
    assert!(!f.dir.join("state/dirty").exists());
    // So it may apply by itself: here after a reboot.
    drop(c);
    f.reboot();
    let c = f.core();
    assert_eq!(c.active, "p");
}

#[test]
fn keep_confirms_a_reboot_only_window_at_once() {
    let (f, mut c, _fake) = core_8500g("held-keep");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let st = c.status(1);
    assert_eq!(st["pending"], Value::Null);
    assert_eq!(st["message"], json!("Kept \"p\""));
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(true));
    assert!(!f.dir.join("state/dirty").exists());
}

#[test]
fn a_confirm_window_cannot_be_reverted() {
    let (_f, mut c, fake) = core_8500g("held-no-revert");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100, "slow_w": 80}}));
    // Only STAPM has no stock value: PPT slow comes back, so that is a
    // normal window.
    assert_eq!(apply(&mut c, "p")["kind"], json!("keep"));
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    save(&mut c, "q", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "q");
    let sent = fake.state().sent.len();
    let err = call(&mut c, json!({"cmd": "revert"})).unwrap_err();
    assert_eq!(err, "only a reboot undoes STAPM");
    assert_eq!(c.active, "q");
    assert_eq!(c.status(1)["pending"]["profile"], json!("q"), "the window stays open");
    assert_eq!(fake.state().sent.len(), sent, "nothing sent");
}

#[test]
fn a_restart_during_a_confirm_window_does_not_confirm() {
    for reboot in [false, true] {
        let (f, mut c, _fake) = core_8500g(&format!("held-crash-{reboot}"));
        save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
        apply(&mut c, "p");
        // The daemon (or the machine) dies: no shutdown().
        drop(c);
        if reboot {
            f.reboot();
        }
        let mut c = f.core();
        c.cfg.confirm_seconds = 0;
        c.tick();
        assert_eq!(c.active, "stock", "reboot={reboot}");
        assert_eq!(c.status(1)["pending"], Value::Null);
        assert_eq!(profile_status(&c, "p")["confirmed"], json!(false), "reboot={reboot}");
    }
}

#[test]
fn a_watchdog_trip_as_the_window_ends_does_not_confirm() {
    let (f, mut c, _fake) = core_8500g_short("held-trip");
    call(&mut c, json!({"cmd": "watchdog", "gpu_max_c": 60, "seconds": 1})).unwrap();
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    w(&f.root, "/sys/devices/pci0000:00/0000:00:01.1/0000:03:00.0/hwmon/hwmon2/temp2_input", "70000");
    c.tick();
    assert_eq!(c.active, "stock");
    assert_eq!(c.status(1)["pending"], Value::Null);
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(false));
}

#[test]
fn sleeping_through_a_confirm_window_starts_it_again() {
    let (_f, mut c, fake) = core_8500g("held-sleep");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    c.sleep_for(3600.0);
    c.tick();
    let mut st = c.status(1);
    let left = take_remaining(&mut st);
    assert!((10.0..=20.0).contains(&left), "20 s from the resume, not {left}");
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(false), "asleep is not survived");
    assert_eq!(fake.count(cmd::STAPM_LIMIT), 2, "re-applied after resume");
    assert_eq!(st["smu"]["needs_reboot"], json!(["stapm"]), "still held: {}", st["smu"]);
}

/// "STAPM held until reboot" stayed on the panel after a suspend had cleared
/// the limit, which the SMU's own table said beside it.
#[test]
fn a_suspend_ends_the_hold_on_a_limit_it_cleared() {
    let (_f, mut c, fake) = core_8500g("held-cleared");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    apply(&mut c, "p");
    fake.state().table.stapm_limit = Some(100.0);
    apply(&mut c, "stock");
    let held = |c: &Core| (c.status(1)["smu"]["needs_reboot"].clone(), c.status(1)["alert"].is_null());
    // A light sleep: the SMU still has it.
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(held(&c), (json!(["stapm"]), false));
    // A deep one.
    fake.state().table.stapm_limit = Some(0.0);
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(held(&c), (json!([]), true));
    // The last table read is from before the limit went on.
    fake.state().table_error = Some("ryzen_smu: busy".into());
    c.tick();
    apply(&mut c, "p");
    apply(&mut c, "stock");
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(held(&c), (json!(["stapm"]), false));
    fake.state().table_error = None;
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(held(&c), (json!([]), true));
}

/// A refused way back to stock was given up for good after a suspend.
#[test]
fn a_limit_the_smu_kept_through_a_suspend_goes_back_to_stock() {
    let (_f, mut c, fake) = core_8500g("held-retried");
    save(&mut c, "p", json!({"smu": {"fast_w": 90}}));
    apply(&mut c, "p");
    fake.state().table.fast_limit = Some(90.0);
    fake.state().script.insert(cmd::FAST_LIMIT, [0xFF].into());
    apply(&mut c, "stock");
    assert_eq!(c.status(1)["smu"]["needs_reboot"], json!(["fast"]));
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(fake.count(cmd::FAST_LIMIT), 3, "sent again");
    assert_eq!(c.status(1)["smu"]["needs_reboot"], json!([]));
    // As does an offset whose window ran out meanwhile.
    save(&mut c, "q", json!({"smu": {"co_all": -10}}));
    apply(&mut c, "q");
    c.sleep_for(3600.0);
    c.tick();
    let last = fake.state().sent.last().copied();
    assert_eq!((c.active.as_str(), last), ("stock", Some((cmd::CO_ALL, 0))));
}

/// Awake again, a window has run out and the rule under it has ended: two
/// switches in one tick, the first of them back to a limit nothing but a
/// reboot undoes. It was on without a record.
#[test]
fn a_limit_sent_after_a_suspend_is_on_record() {
    let (f, mut c, fake) = core_8500g("held-two-switches");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    save(&mut c, "q", json!({"smu": {"stapm_w": 90}}));
    apply(&mut c, "balanced");
    on_a_rule(&f, &mut c, "p");
    assert_eq!(apply(&mut c, "q")["kind"], json!("keep"));
    std::fs::remove_dir_all(f.root.join("proc/700")).unwrap();
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(fake.state().sent.last(), Some(&(cmd::STAPM_LIMIT, 100_000)));
    let st = c.status(1);
    assert_eq!((c.active.as_str(), &st["smu"]["needs_reboot"]), ("balanced", &json!(["stapm"])));
    assert_eq!(st["smu"]["applied"]["stapm_w"], json!(100));
}

/// The change was gone after the night, and all that was said of it was
/// "Re-applied "mine" after resume".
#[test]
fn a_keep_window_that_ran_out_asleep_is_said_to_be_reverted() {
    let f = Fake::new("keep-sleep");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    assert_eq!(edit_gpu(&mut c, 190)["kind"], json!("keep"));
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(c.message, "Reverted to \"mine\" (not confirmed in time)");
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(c.message, "Re-applied \"mine\" after resume");
}

#[test]
fn time_asleep_does_not_clear_the_crash_count() {
    let f = Fake::new("crash-count-sleep");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    // The machine dies with it on, and the next boot applies it again.
    drop(c);
    f.reboot();
    let mut c = f.core();
    assert_eq!(c.active, "mine");
    assert_eq!(profile_status(&c, "mine")["crashes"], json!(1));
    // Half an hour of running clears the count; a night asleep does not.
    c.sleep_for(8.0 * 3600.0);
    c.tick();
    assert_eq!(profile_status(&c, "mine")["crashes"], json!(1));
    // It dies again: the second in a row turns apply-at-boot off.
    drop(c);
    f.reboot();
    w(&f.root, "/proc/sys/kernel/random/boot_id", "boot-3");
    let c = f.core();
    assert_eq!(c.active, "stock");
    assert!(!c.cfg.boot_apply);
}

// The clock can be set by hours, at boot (NTP after a dead battery or a
// dual boot) or by hand: nothing the daemon waits for may go by it.

#[test]
fn a_clock_set_back_keeps_no_window_open() {
    let f = Fake::new("clock-keep");
    let mut c = f.core();
    c.cfg.confirm_seconds = 0;
    save(&mut c, "mine", json!({"gpu": {"power_w": 180.0}}));
    apply(&mut c, "mine");
    omarchy_oc::util::set_clock(-3600.0);
    c.tick();
    assert_eq!(c.status(1)["pending"], Value::Null);
    assert_eq!(r(&f.root, GPU_PL), "150000000", "reverted");
}

#[test]
fn a_clock_set_forward_confirms_nothing() {
    let (_f, mut c, _fake) = core_8500g("clock-confirm");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    omarchy_oc::util::set_clock(3600.0);
    c.tick();
    assert_eq!(c.status(1)["pending"]["kind"], json!("confirm"));
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(false));
}

#[test]
fn a_clock_set_forward_does_not_clear_the_crash_count() {
    let f = Fake::new("clock-crashes");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    drop(c);
    f.reboot();
    let mut c = f.core();
    assert_eq!((c.active.as_str(), &profile_status(&c, "mine")["crashes"]), ("mine", &json!(1)));
    omarchy_oc::util::set_clock(8.0 * 3600.0);
    c.tick();
    assert_eq!(profile_status(&c, "mine")["crashes"], json!(1), "it ran for a moment, not for half an hour");
}

#[test]
fn a_limit_the_smu_refused_gets_no_confirm_window() {
    // Surviving says nothing about a value that never went on.
    let (f, mut c, fake) = core_8500g_short("held-failed");
    fake.state().always.insert(cmd::STAPM_LIMIT, 0xFF);
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    let res = apply(&mut c, "p");
    assert_eq!(res["pending"], json!(false), "{res}");
    c.tick();
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(false));
    assert!(!f.dir.join("state/dirty").exists());
}

#[test]
fn a_re_apply_the_smu_refuses_after_sleep_ends_the_window_unconfirmed() {
    let (f, mut c, fake) = core_8500g("held-sleep-fail");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    fake.state().always.insert(cmd::STAPM_LIMIT, 0xFF);
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(c.status(1)["pending"], Value::Null);
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(false));
    assert!(!f.dir.join("state/dirty").exists());
}

/// The status that tells of a switch had the limits read in the tick before:
/// for a second the CPU page said the SMU held the old ones.
#[test]
fn a_status_after_a_switch_has_the_limits_of_now() {
    let (_f, mut c, fake) = core_8500g("limits-now");
    save(&mut c, "p", json!({"smu": {"fast_w": 100}}));
    c.tick();
    fake.state().table.fast_limit = Some(100.0);
    apply(&mut c, "p");
    assert_eq!(c.status(1)["smu"]["limits"]["fast_limit"], json!(100.0));
}

/// The SMU was busy when the daemon read its table at start. The table read
/// a second later, but for the rest of the boot no limit could be put back.
#[test]
fn the_stock_limits_are_known_once_the_table_reads() {
    struct Busy(FakeSmu, std::cell::Cell<u32>);
    impl SmuIo for Busy {
        fn mp1_raw(&self, id: u32, arg0: u32) -> u32 {
            self.0.mp1_raw(id, arg0)
        }
        fn read_table(&self, sys: &omarchy_oc::util::Sys) -> Result<PmLimits, String> {
            if self.1.get() == 0 {
                return self.0.read_table(sys);
            }
            self.1.set(self.1.get() - 1);
            Err("ryzen_smu: busy".into())
        }
    }
    // `busy`: how many reads fail, the one at start included.
    let start = |name: &str, busy: u32| {
        let f = Fake::new(name);
        let mut c = f.core();
        let fake = FakeSmu::with_table(stock_8500g());
        c.set_smu(Box::new(Busy(fake.clone(), busy.into())), None);
        save(&mut c, "p", json!({"smu": {"fast_w": 100}}));
        (f, c, fake)
    };
    for ticks in [1, 0] {
        // 0: a profile applied at once, as at boot.
        let (_f, mut c, fake) = start(&format!("late-table-{ticks}"), 1);
        (0..ticks).for_each(|_| c.tick());
        assert_eq!(apply(&mut c, "p")["kind"], json!("keep"), "it can be reverted ({ticks})");
        call(&mut c, json!({"cmd": "revert"})).unwrap();
        assert_eq!(fake.state().sent.last(), Some(&(cmd::FAST_LIMIT, 1_000_000)), "stock");
    }
    // A table read with a limit on says nothing about stock.
    let (_f, mut c, _fake) = start("late-table-applied", 2);
    assert_eq!(apply(&mut c, "p")["kind"], json!("confirm"));
    c.tick();
    assert_eq!(c.status(1)["smu"]["stock"], Value::Null);
    // Nor one read after a suspend, which may have left that limit on.
    apply(&mut c, "stock");
    c.sleep_for(3600.0);
    c.tick();
    c.tick();
    assert_eq!((&c.status(1)["smu"]["stock"], &c.status(1)["smu"]["needs_reboot"]), (&Value::Null, &json!(["fast"])));
}

/// The SMU refuses a command now and then (another program in its mailbox).
/// A Keep then covered an undervolt that had never been on, and the next
/// boot put it on with nobody there.
#[test]
fn a_keep_does_not_cover_what_the_smu_refused() {
    let (f, mut c, fake) = core_8500g("keep-refused");
    save(&mut c, "p", json!({"smu": {"fast_w": 100, "co_all": -20}}));
    fake.state().script.insert(cmd::CO_ALL, [0xFF].into());
    let res = apply(&mut c, "p");
    assert_eq!((&res["pending"], res["report"]["errors"].as_array().unwrap().len()), (&json!(true), 1), "{res}");
    let r = call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let st = c.status(1);
    assert_eq!((&st["active"], &st["pending"], &st["smu"]["applied"]["fast_w"]), (&json!("p"), &Value::Null, &json!(100)), "what went on stays");
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(false));
    assert_eq!((&r["kept"], &st["message"]), (&json!(false), &json!("\"p\" stays on but is not kept: the SMU refused part of it")));
    drop(c);
    f.reboot();
    let mut c = f.core();
    assert_eq!(c.active, "stock");
    // Applied again, all of it is on and can be kept.
    c.set_smu(Box::new(fake.clone()), Some(stock_8500g()));
    assert_eq!(apply(&mut c, "p")["report"]["errors"], json!([]));
    assert_eq!(call(&mut c, json!({"cmd": "confirm"})).unwrap()["kept"], json!(true));
    assert_eq!(profile_status(&c, "p")["confirmed"], json!(true));
}

/// Never tried and never kept, it went on all the same after a suspend, or
/// with the way back from the next trial: when nobody kept a second try of
/// the same profile, that is what the machine was left with.
#[test]
fn an_undervolt_the_smu_refused_stays_off_until_the_next_try() {
    let (_f, mut c, fake) = core_8500g("stays-off");
    save(&mut c, "p", json!({"smu": {"fast_w": 100, "co_all": -20}}));
    save(&mut c, "other", json!({"smu": {"fast_w": 120, "co_all": -5}}));
    fake.state().always.insert(cmd::CO_ALL, 0xFF);
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    fake.state().always.clear();
    let off = |c: &mut Core, says: &str| {
        assert_eq!(offsets_of(&fake, 0).last(), Some(&0), "{says}");
        let st = c.status(1);
        assert_eq!((&st["active"], &st["smu"]["applied"]["fast_w"], &st["smu"]["applied"]["co_all"]), (&json!("p"), &json!(100), &Value::Null), "{says}");
        assert_eq!(st["message"], json!(format!("{says} with 1 error(s): co_all: left off, the SMU had refused it")));
        call(c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap_err();
    };
    c.sleep_for(3600.0);
    c.tick();
    off(&mut c, "Re-applied \"p\" after resume");
    for trial in ["other", "p"] {
        assert_eq!((&apply(&mut c, trial)["report"]["errors"], offsets_of(&fake, 0).last()), (&json!([]), Some(&if trial == "p" { -20 } else { -5 })));
        call(&mut c, json!({"cmd": "revert"})).unwrap();
        off(&mut c, "Reverted to \"p\" (by request)");
    }
    // Kept, it is what a revert goes back to.
    apply(&mut c, "p");
    assert_eq!(call(&mut c, json!({"cmd": "confirm"})).unwrap()["kept"], json!(true));
    apply(&mut c, "other");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!((offsets_of(&fake, 0).last(), c.message.as_str()), (Some(&-20), "Reverted to \"p\" (by request)"));
}

/// Nor a limit above stock, which came back in the same way. One below it
/// only takes something back, and is sent as before.
#[test]
fn a_raised_limit_the_smu_refused_stays_off_until_the_next_try() {
    let (_f, mut c, fake) = core_8500g("limit-stays-off");
    save(&mut c, "p", json!({"smu": {"fast_w": 100, "tdc_a": 200, "tctl_c": 90}}));
    save(&mut c, "other", json!({"smu": {"tdc_a": 210}}));
    let ids = [cmd::FAST_LIMIT, cmd::VRM_CURRENT, cmd::TCTL_TEMP];
    fake.state().always.extend(ids.map(|id| (id, 0xFF)));
    apply(&mut c, "p");
    assert_eq!(call(&mut c, json!({"cmd": "confirm"})).unwrap()["kept"], json!(false));
    fake.state().always.clear();
    fake.state().sent.clear();
    let last = || ids.map(|id| fake.state().sent.iter().rev().find(|(i, _)| *i == id).map(|(_, v)| *v));
    c.sleep_for(3600.0);
    c.tick();
    assert_eq!(last(), [Some(100_000), None, Some(90)], "after a suspend");
    for trials in [&["other"][..], &["p"], &["other", "p"]] {
        for trial in trials {
            assert_eq!(apply(&mut c, trial)["report"]["errors"], json!([]));
        }
        call(&mut c, json!({"cmd": "revert"})).unwrap();
        assert_eq!(last(), [Some(100_000), Some(180_000), Some(90)], "{trials:?}");
        assert_eq!(c.message, "Reverted to \"p\" (by request) with 1 error(s): tdc: left off, the SMU had refused it");
        call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap_err();
    }
    apply(&mut c, "p");
    assert_eq!((last()[1], call(&mut c, json!({"cmd": "confirm"})).unwrap()["kept"].clone()), (Some(200_000), json!(true)));
}

/// Nor does a CPU test: it ran at the voltage from before, and the profile
/// read as tested.
#[test]
fn an_undervolt_the_smu_refused_is_not_tested() {
    let (_f, mut c, fake) = core_8500g("test-refused");
    save(&mut c, "p", json!({"smu": {"co_all": -20}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    apply(&mut c, "balanced");
    fake.state().script.insert(cmd::CO_ALL, [0xFF].into());
    let res = apply(&mut c, "p");
    assert_eq!((&res["pending"], res["report"]["errors"].as_array().unwrap().len()), (&json!(false), 1), "{res}");
    for kind in ["cpu", "cpu-per-core"] {
        let e = call(&mut c, json!({"cmd": "stress-begin", "kind": kind})).unwrap_err();
        assert!(e.contains("the SMU refused part of \"p\""), "{e}");
    }
    // The GPU's test says nothing about it either way.
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    call(&mut c, json!({"cmd": "stress-end", "kind": "gpu", "passed": true, "errors": 0})).unwrap();
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
}

// The SMU forgets its settings over a suspend. What it refused after it was
// off for the rest of the run, and the run passed.
#[test]
fn a_cpu_test_does_not_cover_what_the_smu_refused_after_a_suspend() {
    let (_f, mut c, fake) = core_8500g("test-suspend");
    save(&mut c, "p", json!({"smu": {"co_all": -20}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let mut run = |refuses: bool, errors: u64| {
        fake.state().always.clear();
        apply(&mut c, "p");
        call(&mut c, json!({"cmd": "stress-begin", "kind": "cpu"})).unwrap();
        if refuses {
            fake.state().always.insert(cmd::CO_ALL, 0xFF);
        }
        c.sleep_for(60.0);
        c.tick();
        let end = json!({"cmd": "stress-end", "kind": "cpu", "passed": errors == 0, "errors": errors, "seconds": 60.0});
        (call(&mut c, end).unwrap()["recorded"].clone(), profile_status(&c, "p")["cpu_test"]["passed"].clone())
    };
    assert_eq!(run(true, 0), (json!(false), Value::Null));
    assert_eq!(run(true, 2), (json!(true), json!(false)), "an error counts all the same");
    assert_eq!(run(false, 0), (json!(true), json!(true)));
}

/// Nor do 30 minutes without a crash.
#[test]
fn a_crash_count_stays_while_part_of_the_overclock_is_off() {
    let (f, mut c, fake) = core_8500g("count-refused");
    save(&mut c, "p", json!({"smu": {"co_all": -20}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    drop(c);
    f.reboot();
    let mut c = f.core();
    c.set_smu(Box::new(fake.clone()), Some(stock_8500g()));
    for (refuses, crashes) in [(true, 1), (false, 0)] {
        fake.state().always = if refuses { [(cmd::CO_ALL, 0xFF)].into() } else { Default::default() };
        apply(&mut c, "p");
        c.run_for(1801.0);
        c.tick();
        assert_eq!(profile_status(&c, "p")["crashes"], json!(crashes));
    }
}

#[test]
fn a_test_is_refused_during_a_confirm_window_without_offering_revert() {
    let (_f, mut c, _fake) = core_8500g("held-no-test");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    for cmd in ["stress-begin", "test-start"] {
        let err = call(&mut c, json!({"cmd": cmd, "kind": "cpu"})).unwrap_err();
        assert_eq!(err, "keep the pending settings first, or wait for them to confirm", "{cmd}");
    }
}

#[test]
fn a_held_limit_still_shows_after_a_restart_on_stock() {
    let (f, mut c, _fake) = core_8500g("held-restart");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    apply(&mut c, "stock");
    assert_eq!(c.status(1)["smu"]["needs_reboot"], json!(["stapm"]));
    c.shutdown();
    drop(c);
    // The daemon opens the real mailbox as it starts. A plain file takes its
    // test message, and is no use for more.
    w(&f.root, "/sys/bus/pci/devices/0000:00:00.0/config", &"\0".repeat(256));
    let c = f.core();
    let st = c.status(1);
    assert_eq!((c.active.as_str(), &st["caps"]["smu"]), ("stock", &json!(true)), "{}", st["caps"]);
    assert_eq!(st["smu"]["applied"]["stapm_w"], json!(100));
    assert_eq!(st["smu"]["needs_reboot"], json!(["stapm"]), "still at 100 W");
    assert!(st["alert"].as_str().unwrap_or("").contains("Reboot to restore it"), "{}", st["alert"]);
}

#[test]
fn a_limit_already_held_gets_a_confirm_window() {
    // PPT fast has a stock value, but the SMU refused to take it back.
    let (_f, mut c, fake) = core_8500g("held-refused");
    save(&mut c, "p", json!({"smu": {"fast_w": 90}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    fake.state().script.insert(cmd::FAST_LIMIT, [0xFF].into());
    apply(&mut c, "balanced");
    assert_eq!(c.status(1)["smu"]["needs_reboot"], json!(["fast"]));
    save(&mut c, "q", json!({"smu": {"fast_w": 95}}));
    assert_eq!(apply(&mut c, "q")["kind"], json!("confirm"));
    assert_eq!(c.status(1)["smu"]["needs_reboot"], json!(["fast"]), "still held");
}

#[test]
fn ppt_stock_of_1000_w_counts_as_restorable() {
    let (_f, mut c, fake) = core_8500g("held-ppt");
    save(&mut c, "p", json!({"smu": {"fast_w": 90, "slow_w": 80}}));
    assert_eq!(apply(&mut c, "p")["pending"], json!(true));
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    let st = c.status(1);
    assert_eq!(st["smu"]["needs_reboot"], json!([]), "{}", st["smu"]);
    assert_eq!(st["message"], json!("Reverted to \"balanced\" (by request)"));
    assert!(fake.state().sent.contains(&(cmd::FAST_LIMIT, 1_000_000)));
}

#[test]
fn mixed_batch_reverts_but_reports_what_stays() {
    for (tag, other) in [("co", json!({"smu": {"stapm_w": 100, "co_all": -10}})), ("gpu", json!({"smu": {"stapm_w": 100}, "gpu": {"power_w": 190.0}})), ("ppt", json!({"smu": {"stapm_w": 100, "fast_w": 90}}))] {
        let (_f, mut c, _fake) = core_8500g(&format!("held-mixed-{tag}"));
        save(&mut c, "p", other);
        assert_eq!(apply(&mut c, "p")["kind"], json!("keep"), "{tag}");
        assert_eq!(c.status(1)["pending"]["stays"], json!(["stapm"]), "{tag}");
        let res = call(&mut c, json!({"cmd": "revert"})).unwrap();
        assert!(res["report"]["notes"].as_array().unwrap().contains(&json!("STAPM held until reboot")), "{tag}: {res}");
        let st = c.status(1);
        assert_eq!(st["active"], json!("balanced"), "{tag}");
        assert_eq!(st["message"], json!("Reverted to \"balanced\" (by request); STAPM held until reboot"), "{tag}");
        assert_eq!(st["smu"]["needs_reboot"], json!(["stapm"]), "{tag}: {}", st["smu"]);
        assert_eq!(st["smu"]["applied"]["stapm_w"], json!(100), "{tag}");
    }
}

#[test]
fn a_limit_the_previous_profile_sets_is_really_reverted() {
    let (_f, mut c, fake) = core_8500g("held-prev");
    save(&mut c, "a", json!({"smu": {"stapm_w": 90, "co_all": -10}}));
    apply(&mut c, "a");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    save(&mut c, "b", json!({"smu": {"stapm_w": 100}}));
    assert_eq!(apply(&mut c, "b")["pending"], json!(true), "Revert sends a's 90 W again");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    let st = c.status(1);
    assert_eq!(st["message"], json!("Reverted to \"a\" (by request)"));
    assert_eq!(st["smu"]["needs_reboot"], json!([]), "{}", st["smu"]);
    assert_eq!(fake.state().sent.iter().rev().find(|s| s.0 == cmd::STAPM_LIMIT), Some(&(cmd::STAPM_LIMIT, 90_000)));
}

#[test]
fn reverting_an_edited_limit_sends_its_old_value() {
    let (_f, mut c, fake) = core_8500g("held-inplace");
    save(&mut c, "p", json!({"smu": {"stapm_w": 90}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let res = call(&mut c, json!({"cmd": "edit", "profile": "p", "changes": {"smu.stapm_w": 100}, "apply": true})).unwrap();
    assert_eq!(res["kind"], json!("keep"), "Revert sends 90 W again: {res}");
    assert_eq!(c.status(1)["pending"]["stays"], json!([]));
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    let st = c.status(1);
    assert_eq!(st["message"], json!("Reverted to \"p\" (by request)"));
    assert_eq!(st["smu"]["applied"]["stapm_w"], json!(90));
    assert_eq!(st["smu"]["needs_reboot"], json!([]), "{}", st["smu"]);
    assert_eq!(fake.state().sent.iter().rev().find(|s| s.0 == cmd::STAPM_LIMIT), Some(&(cmd::STAPM_LIMIT, 90_000)));
}

#[test]
fn reapplying_an_unkept_reboot_only_profile_has_nothing_to_revert() {
    let (_f, mut c, fake) = core_8500g("held-again");
    fake.state().always.insert(cmd::STAPM_LIMIT, 0xFF);
    save(&mut c, "p", json!({"smu": {"stapm_w": 90}}));
    assert_eq!(apply(&mut c, "p")["pending"], json!(false));
    fake.state().always.clear();
    assert_eq!(apply(&mut c, "p")["kind"], json!("confirm"));
}

// ---- Revert after a live edit puts back the settings from before ----------

/// "mine" running with the GPU at 180 W and kept.
fn kept_gpu_profile(c: &mut Core) {
    save(c, "mine", json!({"gpu": {"power_w": 180.0}}));
    apply(c, "mine");
    call(c, json!({"cmd": "confirm"})).unwrap();
}

fn edit_gpu(c: &mut Core, watts: u32) -> Value {
    call(c, json!({"cmd": "edit", "profile": "mine", "changes": {"gpu.power_w": watts}, "apply": true})).unwrap()
}

#[test]
fn revert_after_a_live_edit_puts_the_old_settings_back() {
    let f = Fake::new("revert-edit");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    assert_eq!(edit_gpu(&mut c, 190)["pending"], json!(true));
    assert_eq!(r(&f.root, GPU_PL), "190000000");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.active, "mine");
    assert_eq!(r(&f.root, GPU_PL), "180000000", "not the edited profile by name");
    assert_eq!(c.cfg.profiles["mine"].gpu.power_w, Some(180.0), "the profile too");
    assert_eq!(profile_status(&c, "mine")["confirmed"], json!(true), "still the kept settings");
    // And on disk.
    c.shutdown();
    assert_eq!(f.core().cfg.profiles["mine"].gpu.power_w, Some(180.0));
}

#[test]
fn revert_after_a_curve_optimizer_set_sends_the_old_offset() {
    let (_f, mut c, fake) = core_8500g("revert-co");
    save(&mut c, "p", json!({"smu": {"co_all": -10}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    call(&mut c, json!({"cmd": "set", "profile": "p", "key": "smu.co_all", "value": "-20"})).unwrap();
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.status(1)["smu"]["applied"]["co_all"], json!(-10));
    assert_eq!(fake.state().sent.iter().rev().find(|s| s.0 == cmd::CO_ALL), Some(&(cmd::CO_ALL, smu::co_arg(-10))));
    assert_eq!(c.cfg.profiles["p"].smu.co_all, Some(-10));
}

#[test]
fn the_keep_timeout_goes_back_past_every_edit_of_the_window() {
    let f = Fake::new("revert-edits");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    edit_gpu(&mut c, 190);
    c.cfg.confirm_seconds = 0;
    edit_gpu(&mut c, 195);
    c.tick();
    assert_eq!(r(&f.root, GPU_PL), "180000000");
    assert_eq!(c.cfg.profiles["mine"].gpu.power_w, Some(180.0));
}

#[test]
fn revert_restores_an_edited_profile_after_switching_away_from_it() {
    let f = Fake::new("revert-switch");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    edit_gpu(&mut c, 190);
    apply(&mut c, "max");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.active, "mine");
    assert_eq!(r(&f.root, GPU_PL), "180000000");
    assert_eq!(c.cfg.profiles["mine"].gpu.power_w, Some(180.0));
}

#[test]
fn revert_works_after_the_previous_profile_was_deleted() {
    let f = Fake::new("revert-deleted");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    apply(&mut c, "max");
    call(&mut c, json!({"cmd": "delete", "profile": "mine"})).unwrap();
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.active, "mine");
    assert_eq!(r(&f.root, GPU_PL), "180000000");
}

#[test]
fn clearing_a_held_limit_is_refused() {
    let (f, mut c, fake) = core_8500g("held-clear");
    save(&mut c, "p", json!({"smu": {"stapm_w": 100, "fast_w": 90}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let tune = c.cfg.profiles["p"].clone();
    let config = std::fs::read(f.dir.join("state/config.json")).unwrap();
    let sent = fake.state().sent.len();
    for req in [
        json!({"cmd": "set", "profile": "p", "key": "smu.stapm_w", "value": "stock"}),
        json!({"cmd": "set", "profile": "p", "key": "smu.stapm_w", "value": ""}),
        json!({"cmd": "edit", "profile": "p", "changes": {"smu.stapm_w": null}}),
        json!({"cmd": "edit", "profile": "p", "changes": {"smu.fast_w": 95, "smu.stapm_w": "stock"}, "apply": true}),
        json!({"cmd": "save", "profile": "p", "tune": {"smu": {"fast_w": 90}}}),
    ] {
        let err = call(&mut c, req.clone()).unwrap_err();
        assert_eq!(err, "STAPM cannot return to stock until reboot", "{req}");
        assert_eq!(c.cfg.profiles["p"], tune, "{req}");
    }
    assert_eq!(std::fs::read(f.dir.join("state/config.json")).unwrap(), config, "nothing saved");
    assert_eq!(fake.state().sent.len(), sent, "nothing sent");
    assert_eq!(c.active, "p");
    assert_eq!(c.status(1)["pending"], Value::Null);
}

#[test]
fn clearing_a_held_limit_of_a_builtin_forks_nothing() {
    let (_f, mut c, _fake) = core_8500g("held-clear-fork");
    apply(&mut c, "max");
    let err = call(&mut c, json!({"cmd": "edit", "profile": "max", "changes": {"smu.stapm_w": null}})).unwrap_err();
    assert_eq!(err, "STAPM cannot return to stock until reboot");
    assert_eq!(c.active, "max");
    assert!(!c.cfg.profiles.contains_key("custom-2"));
    assert_eq!(c.cfg.profiles["custom"], omarchy_oc::tune::Tune::default());
}

#[test]
fn clearing_what_can_come_back_or_is_not_in_the_firmware_is_allowed() {
    let (_f, mut c, _fake) = core_8500g("held-clear-ok");
    // Never applied: the firmware holds nothing of it.
    save(&mut c, "q", json!({"smu": {"stapm_w": 100}}));
    call(&mut c, json!({"cmd": "set", "profile": "q", "key": "smu.stapm_w", "value": "stock"})).unwrap();
    assert_eq!(c.cfg.profiles["q"].smu.stapm_w, None);
    // On the active profile: a limit with a stock value, and Curve Optimizer.
    save(&mut c, "p", json!({"smu": {"fast_w": 90, "co_all": -10}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    call(&mut c, json!({"cmd": "set", "profile": "p", "key": "smu.fast_w", "value": "stock"})).unwrap();
    call(&mut c, json!({"cmd": "set", "profile": "p", "key": "smu.co_all", "value": "stock"})).unwrap();
    assert_eq!(c.cfg.profiles["p"].smu, SmuTune::default());
}

// ---- every apply checks the values, wherever the profile came from -----------

/// The daemon started on a config file edited by hand.
fn core_with_config(f: &Fake, config: &Value) -> Core {
    let state = f.paths().state_dir;
    std::fs::create_dir_all(&state).unwrap();
    std::fs::write(state.join("config.json"), config.to_string()).unwrap();
    f.core()
}

#[test]
fn a_value_out_of_bounds_in_the_config_file_never_reaches_the_hardware() {
    let f = Fake::new("file-bounds");
    // 1 W is no overclock, so nothing else would stop it at boot.
    let mut c = core_with_config(&f, &json!({"base": "low", "profiles": {
        "wild": {"smu": {"fast_w": 5000}, "gpu": {"power_w": 5000.0}}, "low": {"gpu": {"power_w": 1.0}}}}));
    assert_eq!(r(&f.root, GPU_PL), "150000000", "not at boot");
    assert_eq!(c.active, "stock");
    let fake = FakeSmu::with_table(stock_limits());
    c.set_smu(Box::new(fake.clone()), Some(stock_limits()));
    let res = call(&mut c, json!({"cmd": "apply", "profile": "wild"}));
    assert!(fake.state().sent.is_empty(), "not to the SMU: {:?}", fake.state().sent);
    assert_eq!(r(&f.root, GPU_PL), "150000000", "not to the GPU");
    assert_eq!(res.unwrap_err(), "\"wild\" is not applied: smu.fast_w 5000 is outside 10..200");
    assert_eq!(c.active, "stock");
    assert!(!f.dir.join("state/dirty").exists());
}

#[test]
fn a_restart_does_not_resume_a_profile_edited_out_of_bounds() {
    let f = Fake::new("file-resume");
    {
        let mut c = f.core();
        save(&mut c, "mine", json!({"gpu": {"power_w": 100.0}}));
        apply(&mut c, "mine");
        // The daemon dies here and starts again on the same boot.
    }
    let mut config: Value = serde_json::from_slice(&std::fs::read(f.dir.join("state/config.json")).unwrap()).unwrap();
    config["profiles"]["mine"]["gpu"]["power_w"] = json!(1.0);
    let c = core_with_config(&f, &config);
    assert_eq!(c.active, "stock");
    assert_eq!(r(&f.root, GPU_PL), "150000000", "back to stock, not left at the old value");
    let alert = c.status(1)["alert"].as_str().unwrap_or("").to_string();
    assert!(alert.contains("\"mine\" was active, but gpu.power_w 1 is outside 30..300"), "{alert}");
}

#[test]
fn an_offset_for_a_core_this_cpu_does_not_have_is_never_sent() {
    // The fake CPU has cores 0 and 1.
    let (_f, mut c, fake) = core_8500g("no-such-core");
    save(&mut c, "p", json!({"smu": {"co_all": -10}}));
    apply(&mut c, "p");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let (tune, sent) = (c.cfg.profiles["p"].clone(), fake.state().sent.len());
    for req in [
        json!({"cmd": "set", "profile": "p", "key": "smu.co_cores.5", "value": "-20"}),
        json!({"cmd": "edit", "profile": "p", "changes": {"smu.co_cores.5": -20}, "apply": true}),
        json!({"cmd": "save", "profile": "p", "tune": {"smu": {"co_all": -10, "co_cores": {"5": -20}}}}),
    ] {
        assert_eq!(call(&mut c, req.clone()).unwrap_err(), "smu.co_cores: this CPU has no core 5", "{req}");
        assert_eq!(c.cfg.profiles["p"], tune, "nothing saved: {req}");
    }
    // Saved while another profile runs (it may be another PC's): refused
    // when it would be applied.
    save(&mut c, "q", json!({"smu": {"co_cores": {"5": -20}}}));
    assert!(call(&mut c, json!({"cmd": "apply", "profile": "q"})).is_err());
    assert_eq!(fake.state().sent.len(), sent, "nothing sent");
    assert_eq!(c.active, "p");
}

#[test]
fn an_offset_for_core_2048_in_the_config_file_never_reaches_core_0() {
    // The mailbox's core field wraps there.
    let f = Fake::new("core-wrap");
    let mut c = core_with_config(&f, &json!({"profiles": {"q": {"smu": {"co_cores": {"2048": -30}}}}}));
    let fake = FakeSmu::with_table(stock_limits());
    c.set_smu(Box::new(fake.clone()), Some(stock_limits()));
    let res = call(&mut c, json!({"cmd": "apply", "profile": "q"}));
    let sent = fake.state().sent.clone();
    assert!(!sent.contains(&(cmd::CO_PER_CORE, smu::co_core_arg(0, -30))), "{sent:x?}");
    assert!(res.is_err() && sent.is_empty(), "{res:?} {sent:x?}");
}

#[test]
fn a_restart_does_not_leave_a_vanished_profile_on() {
    let f = Fake::new("file-gone");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    // The daemon dies here, and starts again without its config.
    drop(c);
    let c = core_with_config(&f, &json!({}));
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"));
}

#[test]
fn the_watchdog_goes_to_stock_when_its_fallback_cannot_be_applied() {
    let f = Fake::new("wd-bad-fallback");
    let mut c = core_with_config(&f, &json!({"watchdog": {"fallback": "low", "gpu_max_c": 60.0, "seconds": 1}, "profiles": {"low": {"gpu": {"power_w": 1.0}}}}));
    apply(&mut c, "max");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), "70000");
    c.tick();
    assert_eq!(c.active, "stock");
    assert_eq!(r(&f.root, GPU_PL), "150000000", "off the overclock, and not at 1 W");
}

#[test]
fn the_watchdog_sees_a_cpu_sensor_that_came_up_after_the_daemon() {
    let f = Fake::new("late-sensor");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "watchdog", "seconds": 1})).unwrap();
    apply(&mut c, "performance");
    let sensor = |n: u32, temp: &str| {
        w(&f.root, &format!("/sys/class/hwmon/hwmon{n}/name"), "k10temp");
        w(&f.root, &format!("/sys/class/hwmon/hwmon{n}/temp1_input"), temp);
    };
    sensor(5, "60000");
    c.tick();
    assert_eq!(c.status(1)["cpu"]["reading"]["temp"], json!(60.0));
    // Its driver loaded again: another number.
    std::fs::remove_dir_all(f.root.join("sys/class/hwmon/hwmon5")).unwrap();
    sensor(6, "99000");
    c.tick();
    assert_eq!(c.active, "stock", "{}", c.status(1)["cpu"]["reading"]);
}

#[test]
fn a_typo_in_the_config_file_does_not_switch_off_the_watchdog_or_the_keep_window() {
    let f = Fake::new("file-limits");
    let mut c = core_with_config(&f, &json!({"confirm_seconds": 200000, "watchdog": {"cpu_max_c": 980.0, "gpu_max_c": 1000.0, "vram_max_c": 950.0, "seconds": 5000}}));
    apply(&mut c, "max");
    let mut st = c.status(1);
    let left = take_remaining(&mut st);
    assert!((290.0..=300.0).contains(&left), "the longest window the panel offers, not {left}");
    let wd = &st["watchdog"];
    assert_eq!((&wd["cpu_max_c"], &wd["gpu_max_c"], &wd["vram_max_c"], &wd["seconds"]), (&json!(105.0), &json!(110.0), &json!(110.0), &json!(120)));
    c.cfg.watchdog.seconds = 1;
    w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), "111000");
    c.tick();
    assert_eq!(c.active, "stock", "111 °C trips");
    // A stricter limit than the panel offers is the owner's choice.
    let c = core_with_config(&f, &json!({"confirm_seconds": 3, "watchdog": {"gpu_max_c": 50.0}}));
    assert_eq!((c.cfg.confirm_seconds, c.cfg.watchdog.gpu_max_c), (3, 50.0));
}

// ---- a full or read-only disk ------------------------------------------------

/// `file` in the state folder cannot be written until the returned path is
/// removed: a folder is in the way of its temp file.
fn unwritable(f: &Fake, file: &str) -> std::path::PathBuf {
    let tmp = f.paths().state_dir.join(file).with_extension("tmp");
    std::fs::create_dir(&tmp).unwrap();
    tmp
}

#[test]
fn no_overclock_goes_on_without_its_crash_marker() {
    let f = Fake::new("no-marker");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    drop(c);
    f.reboot();
    let blocked = unwritable(&f, "dirty");
    let mut c = f.core();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"), "at boot");
    let refused = |c: &mut Core, cmd: Value| {
        let e = call(c, cmd).unwrap_err();
        assert!(e.contains("crash marker"), "{e}");
    };
    refused(&mut c, json!({"cmd": "apply", "profile": "mine"}));
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"), "by hand");
    apply(&mut c, "performance");
    std::fs::remove_dir(&blocked).unwrap();
    apply(&mut c, "mine");
    assert_eq!(r(&f.root, GPU_PL), "180000000");

    // An edit or a test that is refused changes nothing.
    std::fs::create_dir(&blocked).unwrap();
    refused(&mut c, json!({"cmd": "edit", "profile": "mine", "changes": {"gpu.power_w": 200}, "apply": true}));
    refused(&mut c, json!({"cmd": "set", "profile": "mine", "key": "gpu.power_w", "value": "200"}));
    refused(&mut c, json!({"cmd": "save", "profile": "mine", "tune": {"gpu": {"power_w": 200}}}));
    assert_eq!((profile_status(&c, "mine")["tune"]["gpu"]["power_w"].clone(), r(&f.root, GPU_PL)), (json!(180.0), "180000000".to_string()));
    f.tester("omarchy-oc", "touch $OUT/started");
    refused(&mut c, json!({"cmd": "test-start", "kind": "cpu"}));
    std::thread::sleep(std::time::Duration::from_millis(300));
    assert!(!f.dir.join("started").exists() && c.status(1)["stress"].is_null());
}

/// A kept one needs the marker for the apply only: it goes once `running`
/// names the profile. For a moment there was neither, and a crash then left
/// no trace.
#[test]
fn an_overclock_is_never_on_without_a_marker() {
    let (f, mut c) = with_max_kept("marker-gap", "mine");
    let (dirty, running) = (f.dir.join("state/dirty"), f.dir.join("state/running"));
    let done = std::sync::atomic::AtomicBool::new(false);
    let (f, done) = (&f, &done);
    std::thread::scope(|s| {
        let watch = s.spawn(move || {
            let mut unmarked = 0;
            while !done.load(std::sync::atomic::Ordering::Relaxed) {
                let named = || std::fs::read_to_string(&running).is_ok_and(|s| s.starts_with("max\n"));
                if r(&f.root, GPU_PL) == "190000000" && !dirty.exists() && !named() {
                    unmarked += 1;
                }
            }
            unmarked
        });
        apply(&mut c, "max");
        done.store(true, std::sync::atomic::Ordering::Relaxed);
        assert_eq!(watch.join().unwrap(), 0, "times seen without one");
    });
}

#[test]
fn the_crash_marker_is_there_before_a_test_loads_the_machine() {
    let f = Fake::new("marker-first");
    f.tester("omarchy-oc", "[ -e $OUT/state/dirty ] && touch $OUT/marked; touch $OUT/started; sleep 5");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "test-start", "kind": "cpu"})).unwrap();
    while !f.dir.join("started").exists() {
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert!(f.dir.join("marked").exists());
    call(&mut c, json!({"cmd": "test-stop"})).unwrap();
}

#[test]
fn a_test_that_cannot_start_leaves_no_crash_marker() {
    let f = Fake::new("no-tester");
    let mut c = f.core();
    let e = call(&mut c, json!({"cmd": "test-start", "kind": "cpu"})).unwrap_err();
    assert!(e.contains("cannot start the cpu test"), "{e}");
    assert!(!f.dir.join("state/dirty").exists() && c.status(1)["stress"].is_null());
    apply(&mut c, "performance");
}

#[test]
fn no_overclock_at_boot_while_its_crashes_cannot_be_counted() {
    let f = Fake::new("no-count");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    drop(c);
    f.reboot();
    unwritable(&f, "config.json");
    let c = f.core();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"));
}

#[test]
fn a_crash_that_could_not_be_saved_is_counted_by_the_next_boot() {
    let f = Fake::new("late-count");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    drop(c);
    f.reboot();
    let blocked = unwritable(&f, "config.json");
    let mut c = f.core();
    apply(&mut c, "stock");
    c.shutdown();
    drop(c);
    std::fs::remove_dir(blocked).unwrap();
    std::fs::remove_dir_all(f.dir.join("run")).unwrap();
    let c = f.core();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"));
    let mine = profile_status(&c, "mine");
    assert_eq!((&mine["crashes"], &mine["confirmed"]), (&json!(1), &json!(false)));
    assert!(!f.dir.join("state/dirty").exists());
}

#[test]
fn another_overclock_does_not_take_the_place_of_a_crash_not_saved_yet() {
    for under_test in [true, false] {
        let f = Fake::new("crash-stays");
        let mut c = f.core();
        save(&mut c, "other", json!({"gpu": {"power_w": 170.0}}));
        apply(&mut c, "other");
        call(&mut c, json!({"cmd": "confirm"})).unwrap();
        kept_gpu_profile(&mut c);
        if under_test {
            call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
        }
        drop(c);
        f.reboot();
        let blocked = unwritable(&f, "config.json");
        let mut c = f.core();
        let refused = call(&mut c, json!({"cmd": "apply", "profile": "other"})).is_err_and(|e| e.contains("the last crash is not saved yet"));
        c.shutdown();
        drop(c);
        std::fs::remove_dir(blocked).unwrap();
        std::fs::remove_dir_all(f.dir.join("run")).unwrap();
        w(&f.root, "/proc/sys/kernel/random/boot_id", "boot-3");
        let mut c = f.core();
        let crashes = ["mine", "other"].map(|p| profile_status(&c, p)["crashes"].clone());
        assert_eq!((crashes, refused), ([json!(1), json!(0)], true), "under a test: {under_test}");
        // Saved now: another one goes on, under its own marker.
        apply(&mut c, "other");
        assert_eq!(r(&f.root, GPU_PL), "170000000");
        assert!(std::fs::read_to_string(f.dir.join("state/running")).unwrap().starts_with("other\nboot-3\n"));
        assert!(!f.dir.join("state/dirty").exists());
    }
}

#[test]
fn a_crash_saved_late_leaves_the_marker_to_what_runs_then() {
    let f = Fake::new("crash-saved-late");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    drop(c);
    f.reboot();
    let blocked = unwritable(&f, "config.json");
    let mut c = f.core();
    let running = || std::fs::read_to_string(f.dir.join("state/running")).unwrap();
    c.tick();
    assert!(running().starts_with("mine\n"), "the crash is on no other record yet: {}", running());
    std::fs::remove_dir(blocked).unwrap();
    c.tick();
    assert!(running().starts_with("stock\nboot-2\n"), "{}", running());
}

// A full disk as an overclock goes on. With room again the settings were
// saved, the marker was not: a crash then went down to the profile before,
// or to none, and the overclock was back at every boot.
#[test]
fn a_crash_is_counted_where_the_marker_could_not_be_written_at_first() {
    for (full, room_again, clean_stop, crashes) in [(&["config.json", "running"][..], true, false, 1), (&["running"], false, false, 1), (&["running"], false, true, 0)] {
        let f = Fake::new("late-marker");
        let mut c = f.core();
        kept_gpu_profile(&mut c);
        apply(&mut c, "balanced");
        let blocked: Vec<_> = full.iter().map(|file| unwritable(&f, file)).collect();
        apply(&mut c, "mine");
        if room_again {
            blocked.iter().for_each(|b| std::fs::remove_dir(b).unwrap());
        }
        c.tick();
        assert_eq!(f.dir.join("state/dirty").exists(), !room_again, "it stands in for the other marker");
        if clean_stop {
            c.shutdown();
        }
        drop(c);
        f.reboot();
        let c = f.core();
        assert_eq!(profile_status(&c, "mine")["crashes"], json!(crashes), "{full:?}, clean stop: {clean_stop}");
    }
}

#[test]
fn a_crash_is_counted_once_also_when_the_marker_cannot_be_written_again() {
    let f = Fake::new("count-once");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    drop(c);
    f.reboot();
    unwritable(&f, "dirty");
    unwritable(&f, "running");
    for start in 1..=2 {
        let c = f.core();
        assert_eq!((&profile_status(&c, "mine")["crashes"], c.cfg.boot_apply), (&json!(1), true), "start {start}");
    }
}

#[test]
fn settings_that_could_not_be_saved_are_saved_as_soon_as_they_can_be() {
    let f = Fake::new("unsaved");
    let mut c = f.core();
    let blocked = unwritable(&f, "config.json");
    let saved = || omarchy_oc::config::Config::load(&f.paths().state_dir.join("config.json")).profile_exists("mine");
    save(&mut c, "mine", json!({"cpu": {"governor": "performance"}}));
    c.tick();
    let alert = c.status(1)["alert"].clone();
    assert!(alert.as_str().unwrap_or("").contains("could not be saved") && !saved(), "{alert}");
    // Another reason before it works again.
    std::fs::remove_dir(&blocked).unwrap();
    std::os::unix::fs::symlink(&blocked, &blocked).unwrap();
    c.tick();
    std::fs::remove_file(blocked).unwrap();
    c.tick();
    assert!(saved());
    assert_eq!(c.status(1)["alert"], Value::Null);
}

// The daemon can be killed at any time: what it has answered is on disk.
#[test]
fn every_setting_is_saved_with_its_answer() {
    let f = Fake::new("saved");
    let mut c = f.core();
    let config = || std::fs::read(f.dir.join("state/config.json")).ok();
    for req in [
        json!({"cmd": "save", "profile": "a", "tune": {"gpu": {"power_w": 100}}}),
        json!({"cmd": "set", "profile": "a", "key": "gpu.power_w", "value": "110"}),
        json!({"cmd": "edit", "profile": "a", "changes": {"gpu.power_w": 120}}),
        json!({"cmd": "copy", "from": "a", "to": "b"}),
        json!({"cmd": "rename", "from": "b", "to": "c"}),
        json!({"cmd": "base", "profile": "c"}),
        json!({"cmd": "boot", "enabled": false}),
        json!({"cmd": "auto", "enabled": true}),
        json!({"cmd": "rule-add", "matcher": "steam-game", "profile": "a"}),
        json!({"cmd": "rule-set", "index": 0, "profile": "c"}),
        json!({"cmd": "rule-del", "index": 0}),
        json!({"cmd": "delete", "profile": "a"}),
        json!({"cmd": "watchdog", "cpu_max_c": 80}),
        json!({"cmd": "metrics", "listen": "127.0.0.1:9878"}),
        json!({"cmd": "confirm-seconds", "seconds": 30}),
    ] {
        let before = config();
        call(&mut c, req.clone()).unwrap();
        assert_ne!(config(), before, "{req}");
    }
}

// It was on from the next start, although the answer was a refusal.
#[test]
fn a_refused_metrics_address_does_not_switch_the_listener_on() {
    let f = Fake::new("metrics-refused");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "metrics", "http": true, "listen": "0.0.0.0:9878"})).unwrap_err();
    assert!(!c.cfg.metrics.http);
}

// ---- automation: what a rule puts on, and what comes after it ----------------

/// A running program for the rules to match.
fn program(f: &Fake, name: &str) {
    w(&f.root, "/proc/700/comm", name);
    w(&f.root, "/proc/700/cmdline", &format!("/usr/bin/{name}\0"));
}

/// A rule's profile on: `blender` runs, and the rules put `profile` on for it.
fn on_a_rule(f: &Fake, c: &mut Core, profile: &str) {
    program(f, "blender");
    call(c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": profile})).unwrap();
    call(c, json!({"cmd": "auto", "enabled": true})).unwrap();
    for _ in 0..30 {
        c.tick();
        if c.active == profile {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    panic!("the rule never put \"{profile}\" on: {}", c.status(1)["message"]);
}

/// The program ends, and the rules look again (every 2 s).
fn program_ends(f: &Fake, c: &mut Core) {
    std::fs::remove_dir_all(f.root.join("proc/700")).unwrap();
    next_rule_check(c);
}

// Only an apply by hand named what it could not set: a limit the SMU would
// not take back stayed on under "Reverted" or "Auto: back to".
#[test]
fn every_switch_names_what_it_could_not_set() {
    let (f, mut c, smu) = core_8500g("switch-errors");
    save(&mut c, "mine", json!({"smu": {"fast_w": 100}}));
    apply(&mut c, "mine");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    smu.state().always.insert(0x15, 0xFF);
    let says = |c: &Core, start: &str, error: &str| {
        let m = c.status(1)["message"].as_str().unwrap().to_string();
        assert!(m.starts_with(start) && m.contains(&format!(" with 1 error(s): {error}: ")), "{m}");
    };
    call(&mut c, json!({"cmd": "edit", "profile": "mine", "changes": {"smu.fast_w": 110}, "apply": true})).unwrap();
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    says(&c, "Reverted to \"mine\" (by request)", "fast");
    apply(&mut c, "balanced");
    on_a_rule(&f, &mut c, "mine");
    says(&c, "Auto: switched to \"mine\"", "fast");
    c.sleep_for(60.0);
    c.tick();
    says(&c, "Re-applied \"mine\" after resume", "fast");
    program_ends(&f, &mut c);
    says(&c, "Auto: back to \"balanced\"", "fast");
    apply(&mut c, "mine");
    c.health_note("mce: [Hardware Error]: Machine check events logged");
    c.tick();
    says(&c, "Watchdog: ", "fast");
    call(&mut c, json!({"cmd": "base", "profile": "mine"})).unwrap();
    call(&mut c, json!({"cmd": "boot", "enabled": true})).unwrap();
    drop(c);
    f.reboot();
    says(&f.core(), "Applied \"mine\" at boot", "SMU settings skipped");
}

// The kernel refuses a wrong governor. A C-state goes by its number there,
// so nobody refused a wrong name: it limited nothing, without a word.
#[test]
fn a_c_state_this_cpu_does_not_have_is_named() {
    let f = Fake::new("c-state");
    let mut c = f.core();
    let off = || [0, 1].map(|cpu| [0, 1, 2].map(|i| r(&f.root, &format!("/sys/devices/system/cpu/cpu{cpu}/cpuidle/state{i}/disable"))).concat());
    save(&mut c, "mine", json!({"cpu": {"idle_max": "c1"}}));
    assert_eq!(apply(&mut c, "mine")["report"]["errors"], json!([]));
    assert_eq!(off(), ["001"; 2], "all deeper than C1, on every thread");
    let res = call(&mut c, json!({"cmd": "set", "profile": "mine", "key": "cpu.idle_max", "value": "C1E"})).unwrap();
    assert_eq!(res["report"]["errors"], json!(["cpuidle state: C1E is not one of POLL, C1, C2"]));
    assert_eq!(off(), ["000"; 2]);
}

// The SMU busy for a moment, or the GPU in the reset that tripped the
// watchdog: what was not put back then stayed on, under "stock", until
// something else was applied.
#[test]
fn what_a_way_back_could_not_put_back_is_tried_again() {
    let (f, mut c, smu) = core_8500g("back-again");
    save(&mut c, "p", json!({"gpu": {"max_mhz": 2000}, "smu": {"co_all": -20}}));
    let clock = f.root.join(&GPU_DEV[1..]).join("tile0/gt0/freq0/max_freq");
    let on = |c: &Core| {
        let st = c.status(1);
        (st["smu"]["applied"]["co_all"].clone(), std::fs::read_to_string(&clock).unwrap(), st["smu"]["needs_reboot"].clone())
    };
    for (kept, to) in [(false, "balanced"), (true, "stock")] {
        apply(&mut c, "p");
        if kept {
            call(&mut c, json!({"cmd": "confirm"})).unwrap();
        }
        smu.state().script.insert(cmd::CO_ALL, [0xFF].into());
        // It cannot be written, or not even read.
        std::fs::remove_file(&clock).unwrap();
        if kept {
            std::fs::create_dir(&clock).unwrap();
        } else {
            std::os::unix::fs::symlink("/proc/version", &clock).unwrap();
        }
        if kept {
            c.health_note("mce: [Hardware Error]: Machine check events logged");
            c.tick();
        } else {
            call(&mut c, json!({"cmd": "revert"})).unwrap();
        }
        assert_eq!(c.active, to);
        assert!(c.message.contains(" with 2 error(s): max_freq: "), "{}", c.message);
        let _ = std::fs::remove_file(&clock).or_else(|_| std::fs::remove_dir(&clock));
        std::fs::write(&clock, "2000").unwrap();
        c.tick();
        assert_eq!(on(&c), (Value::Null, "2400".into(), json!([])), "on {to}");
        let says = if kept { "Watchdog: the kernel logged a machine check (hardware) error. Switched from \"p\" to \"stock\"." } else { "Reverted to \"balanced\" (by request)" };
        assert_eq!((c.message.as_str(), &c.status(1)["alert"]), (says, &if kept { json!(says) } else { Value::Null }));
        assert_eq!(c.status(1)["last_report"]["report"]["errors"], json!([]));
    }
}

/// A few times; and only what takes something back, never what would go on
/// only then.
#[test]
fn a_refused_overclock_does_not_go_on_later() {
    let (_f, mut c, smu) = core_8500g("not-later");
    save(&mut c, "mine", json!({"gpu": {"power_w": 180}, "smu": {"co_all": -10}}));
    apply(&mut c, "mine");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let mut sent = |id: u32, edit: Value, revert: bool, ticks: usize| {
        smu.state().always.clear();
        apply(&mut c, "mine");
        if revert {
            call(&mut c, json!({"cmd": "edit", "profile": "mine", "changes": edit, "apply": true})).unwrap();
        }
        smu.state().always.insert(id, 0xFF);
        if revert {
            call(&mut c, json!({"cmd": "revert"})).unwrap();
        } else {
            call(&mut c, json!({"cmd": "edit", "profile": "mine", "changes": edit, "apply": true})).unwrap();
        }
        let mut tries = 0;
        for _ in 0..ticks {
            let before = smu.count(id);
            c.tick();
            tries += usize::from(smu.count(id) > before);
        }
        if !revert {
            assert_eq!(c.status(1)["smu"]["needs_reboot"], json!([]));
            call(&mut c, json!({"cmd": "revert"})).unwrap();
        }
        tries
    };
    for (id, more) in [(cmd::CO_ALL, json!({"smu.co_all": -20})), (cmd::CO_PER_CORE, json!({"smu.co_cores.0": -20})), (cmd::FAST_LIMIT, json!({"smu.fast_w": 100}))] {
        // More than what is on: refused, that is all.
        assert_eq!(sent(id, more.clone(), false, 5), 0, "{more}");
        // The way back from it.
        assert_eq!(sent(id, more.clone(), true, 1), 1, "{more}");
        assert_eq!(sent(id, more.clone(), true, 9), 3, "{more}");
    }
    // Back to the deeper one, kept as it is.
    assert_eq!(sent(cmd::CO_ALL, json!({"smu.co_all": -5}), true, 5), 0);
    // One core's own, refused after all of them went to a milder one.
    assert_eq!(sent(cmd::CO_PER_CORE, json!({"smu.co_all": -5, "smu.co_cores.1": -8}), false, 5), 0);
}

// Less than the last apply asked for, but that was refused as well: it is
// more than what is on.
#[test]
fn nor_does_less_of_one_that_was_refused_too() {
    let (_f, mut c, smu) = core_8500g("not-later-less");
    for (id, key, more, less) in [(cmd::FAST_LIMIT, "fast_w", 150, 120), (cmd::CO_ALL, "co_all", -30, -20)] {
        save(&mut c, "more", json!({"smu": {key: more}}));
        save(&mut c, "less", json!({"smu": {key: less}}));
        smu.state().always.insert(id, 0xFF);
        apply(&mut c, "more");
        apply(&mut c, "less");
        smu.state().always.clear();
        let sent = smu.count(id);
        for _ in 0..4 {
            c.tick();
        }
        assert_eq!(smu.count(id), sent, "{key}");
        apply(&mut c, "stock");
    }
}

// The SMU takes offsets core by core and refuses the command for all: the
// first step to a milder undervolt had put it on, and the daemon called it
// refused for as long as the profile ran.
#[test]
fn an_undervolt_it_calls_refused_is_not_on() {
    let (_f, mut c, watch) = undervolted("refused-is-off");
    save(&mut c, "even", json!({"smu": {"co_all": -40}}));
    save(&mut c, "deep", json!({"smu": {"co_all": -20}}));
    save(&mut c, "less", json!({"smu": {"fast_w": 120, "co_all": -10}}));
    save(&mut c, "own", json!({"smu": {"co_cores": {"1": -5}}}));
    for (from, on, refused) in [
        ("even", [-40, -40], vec![cmd::CO_ALL]),
        ("even", [-40, -40], vec![cmd::CO_ALL, cmd::FAST_LIMIT]),
        // The core with an offset of its own falls back to the one refused.
        ("quiet", [-40, -30], vec![cmd::CO_ALL]),
        ("own", [0, -5], vec![cmd::CO_ALL]),
    ] {
        watch.smu.state().always.clear();
        apply(&mut c, from);
        assert_eq!(watch.log().last().unwrap().after, on);
        watch.smu.state().always = refused.iter().map(|id| (*id, 0xFF)).collect();
        for next in ["less", "deep", "less"] {
            let report = apply(&mut c, next)["report"].take();
            assert!(report["errors"].to_string().contains("co_all: SMU command 0x4C: failed"), "{report}");
            assert_eq!(watch.log().last().unwrap().after, [0, 0], "{next} after {from}");
        }
    }
}

// The SMU took nothing for a moment, or not all, so a deeper undervolt was
// still on than the one the daemon knew of: the next clocks and limits went on
// over it.
#[test]
fn an_undervolt_left_on_goes_before_the_next_clocks_too() {
    let (_f, mut c, watch) = undervolted("left-on-ease");
    save(&mut c, "none", json!({"cpu": {"boost": false}}));
    save(&mut c, "own", json!({"cpu": {"boost": false}, "smu": {"co_all": -40, "co_cores": {"1": 0}}}));
    save(&mut c, "mixed", json!({"cpu": {"boost": false}, "smu": {"co_cores": {"0": 10, "1": -20}}}));
    save(&mut c, "loud", json!({"cpu": {"boost": true}, "smu": {"fast_w": 120, "co_all": -20}}));
    save(&mut c, "sick", json!({"cpu": {"boost": true}, "smu": {"fast_w": 120, "co_cores": {"0": 5, "1": 5}}}));
    let both = [cmd::CO_ALL, cmd::CO_PER_CORE];
    for (from, refused, by, on, next, to) in [
        ("quiet", json!({"co_all": -10}), &both[..], [-40, -30], "loud", -20),
        ("quiet", json!({"co_all": 0}), &both, [-40, -30], "loud", -20),
        ("quiet", json!({"co_all": -40, "co_cores": {"1": 0}}), &both, [-40, -30], "loud", -20),
        ("none", json!({"co_cores": {"0": 10, "1": 10}}), &both, [0, 0], "sick", 5),
        // Core 1 got the offset for all cores, and no more.
        ("own", json!({"co_all": -20}), &both[1..], [-20, -20], "stock", 0),
        // Core 0 lost its own with the undervolt of core 1.
        ("mixed", json!({"co_cores": {"0": 10, "1": 0}}), &both[1..], [0, 0], "sick", 5),
    ] {
        apply(&mut c, from);
        save(&mut c, "less", json!({"cpu": {"boost": false}, "smu": refused}));
        watch.smu.state().always = by.iter().map(|id| (*id, 0xFF)).collect();
        apply(&mut c, "less");
        assert_eq!(watch.log().last().unwrap().after, on);
        watch.smu.state().always.clear();
        let sent = watch.log().len();
        apply(&mut c, next);
        let log = watch.log().split_off(sent);
        let new = log.iter().position(|s| s.cpu[0] == "1" || s.id == cmd::FAST_LIMIT).unwrap();
        for on in log[new..].iter().flat_map(|s| [s.before, s.after]) {
            assert!(on[0] >= to && on[1] >= to, "{on:?} under the new ones, {refused} refused");
        }
        assert_eq!(log.last().unwrap().after, [to, to]);
    }
}

#[test]
fn a_clock_set_back_does_not_hold_up_the_rules() {
    let (f, mut c) = with_max_kept("clock-rules", "mine");
    on_a_rule(&f, &mut c, "max");
    omarchy_oc::util::set_clock(-3600.0);
    program_ends(&f, &mut c);
    assert_eq!(c.active, "mine", "the overclock ends with its program");
}

#[test]
fn nothing_goes_on_by_itself_once_that_is_switched_off() {
    let (f, mut c) = with_max_kept("off", "max");
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "auto", "enabled": false})).unwrap();
    call(&mut c, json!({"cmd": "boot", "enabled": false})).unwrap();
    c.shutdown();
    f.reboot();
    let mut c = f.core();
    assert_eq!(c.active, "stock", "not at boot");
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "stock", "not for its program");
}

// A switch then would end the trial without an answer, or change what a
// test loads.
#[test]
fn no_rule_takes_its_turn_during_a_window_or_a_test() {
    let (f, mut c) = with_max_kept("rule-waits", "mine");
    apply(&mut c, "wild");
    program(&f, "blender");
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "auto", "enabled": true})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "wild");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "mine");
    call(&mut c, json!({"cmd": "stress-end", "kind": "gpu", "passed": true})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "max");
}

fn next_rule_check(c: &mut Core) {
    std::thread::sleep(std::time::Duration::from_millis(2050));
    c.tick();
}

/// "max" kept, then `base` applied by hand.
fn with_max_kept(name: &str, base: &str) -> (Fake, Core) {
    let f = Fake::new(name);
    let mut c = f.core();
    apply(&mut c, "max");
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    save(&mut c, "mine", json!({"gpu": {"power_w": 100.0}}));
    save(&mut c, "wild", json!({"gpu": {"power_w": 250.0}}));
    apply(&mut c, base);
    (f, c)
}

// A refused rule puts nothing on, but the overclock of the rule before it
// stayed on for as long as the refused one's program ran.
#[test]
fn a_refused_rule_does_not_keep_the_one_before_it_on() {
    let (f, mut c) = with_max_kept("refused-rule", "mine");
    w(&f.root, "/proc/701/comm", "steam");
    w(&f.root, "/proc/701/cmdline", "/usr/bin/steam\0");
    on_a_rule(&f, &mut c, "max");
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:steam", "profile": "wild"})).unwrap();
    program_ends(&f, &mut c);
    let st = c.status(1);
    assert_eq!((c.active.as_str(), &st["auto_profile"]), ("mine", &Value::Null));
    let m = st["message"].as_str().unwrap();
    assert!(m.starts_with("Auto: back to \"mine\"; \"wild\" has unconfirmed overclock settings"), "{m}");
    // Once more, with "wild" blocked from before.
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "max");
    program_ends(&f, &mut c);
    assert_eq!((c.active.as_str(), &c.status(1)["message"]), ("mine", &json!("Auto: back to \"mine\"")));
    // An overclock as the base does not come on for it.
    call(&mut c, json!({"cmd": "base", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "rule-del", "index": 0})).unwrap();
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "eco"})).unwrap();
    std::fs::remove_dir_all(f.root.join("proc/701")).unwrap();
    next_rule_check(&mut c);
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "eco");
    w(&f.root, "/proc/701/comm", "steam");
    w(&f.root, "/proc/701/cmdline", "/usr/bin/steam\0");
    program_ends(&f, &mut c);
    assert_eq!(c.active, "eco");
}

// Rules wait while a test runs. The one for the profile under test took its
// turn as soon as the watchdog had ended the test, and put it back on.
#[test]
fn a_rule_does_not_bring_back_what_the_watchdog_left() {
    let (f, mut c) = with_max_kept("trip-then-rule", "max");
    // Whichever is picked for the boot.
    call(&mut c, json!({"cmd": "base", "profile": "mine"})).unwrap();
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    program(&f, "blender");
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "auto", "enabled": true})).unwrap();
    next_rule_check(&mut c);
    c.health_note("mce: [Hardware Error]: Machine check events logged");
    next_rule_check(&mut c);
    assert_eq!(c.active, "stock", "{}", c.status(1)["message"]);
    // An apply by hand gives the rule its say again.
    apply(&mut c, "max");
    apply(&mut c, "mine");
    next_rule_check(&mut c);
    assert_eq!(c.active, "max");
}

// The overclock chosen by hand came back with nobody there as soon as some
// rule's program had started and ended.
#[test]
fn the_end_of_a_rule_does_not_bring_back_what_the_watchdog_left() {
    let trip = |c: &mut Core| {
        c.health_note("mce: [Hardware Error]: Machine check events logged");
        c.tick();
        assert_eq!(c.active, "stock");
    };
    let (f, mut c) = with_max_kept("trip-then-base", "max");
    trip(&mut c);
    on_a_rule(&f, &mut c, "eco");
    program_ends(&f, &mut c);
    assert_eq!(c.active, "stock", "{}", c.status(1)["message"]);
    // Nor when it was on for a rule itself.
    let (f, mut c) = with_max_kept("trip-under-rule", "max");
    on_a_rule(&f, &mut c, "max");
    next_rule_check(&mut c);
    assert_eq!(c.status(1)["auto_profile"], json!("max"));
    trip(&mut c);
    program_ends(&f, &mut c);
    assert_eq!(c.active, "stock", "{}", c.status(1)["message"]);
    // Applied by hand it is the chosen one again.
    apply(&mut c, "max");
    call(&mut c, json!({"cmd": "rule-set", "index": 0, "profile": "eco"})).unwrap();
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "eco");
    program_ends(&f, &mut c);
    assert_eq!(c.active, "max");
    // One picked as the watchdog's fallback since the trip is not held off.
    let (f, mut c) = with_max_kept("trip-then-fallback", "mine");
    call(&mut c, json!({"cmd": "watchdog", "seconds": 1})).unwrap();
    let temp = format!("{GPU_DEV}/hwmon/hwmon2/temp2_input");
    let cool = r(&f.root, &temp);
    w(&f.root, &temp, "120000");
    c.tick();
    assert_eq!(c.active, "stock", "{}", c.status(1)["message"]);
    w(&f.root, &temp, &cool);
    call(&mut c, json!({"cmd": "watchdog", "fallback": "mine"})).unwrap();
    on_a_rule(&f, &mut c, "eco");
    program_ends(&f, &mut c);
    assert_eq!((c.active.as_str(), &c.status(1)["message"]), ("mine", &json!("Auto: back to \"mine\"")));
}

/// What was on for a rule alone waits for the next match only.
#[test]
fn after_the_watchdog_a_rules_profile_waits_for_the_next_match() {
    let (f, mut c) = with_max_kept("trip-rule-only", "mine");
    on_a_rule(&f, &mut c, "max");
    assert_eq!(c.status(1)["auto_profile"], json!("max"));
    c.health_note("mce: [Hardware Error]: Machine check events logged");
    c.tick();
    next_rule_check(&mut c);
    assert_eq!(c.active, "stock", "while its program runs");
    assert_eq!(c.status(1)["auto_profile"], Value::Null, "the rule's profile is off");
    program_ends(&f, &mut c);
    assert_eq!(c.active, "mine");
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "max");
}

// What was held against a deleted profile stayed with its name.
#[test]
fn a_new_profile_is_not_held_off_for_the_one_before_it() {
    // Left by the watchdog.
    let temp = &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input");
    let (f, mut c) = with_max_kept("name-again", "mine");
    call(&mut c, json!({"cmd": "watchdog", "gpu_max_c": 60, "seconds": 1})).unwrap();
    w(&f.root, temp, "90000");
    c.tick();
    assert_eq!(c.active, "stock");
    w(&f.root, temp, "40000");
    call(&mut c, json!({"cmd": "delete", "profile": "mine"})).unwrap();
    save(&mut c, "mine", json!({"gpu": {"power_w": 120.0}}));
    on_a_rule(&f, &mut c, "mine");
    // Refused to a rule.
    let (f, mut c) = with_max_kept("name-again-rule", "mine");
    program(&f, "blender");
    w(&f.root, "/proc/701/comm", "game");
    w(&f.root, "/proc/701/cmdline", "/usr/bin/game\0");
    for (matcher, profile) in [("process:blender", "wild"), ("process:game", "eco")] {
        call(&mut c, json!({"cmd": "rule-add", "matcher": matcher, "profile": profile})).unwrap();
    }
    call(&mut c, json!({"cmd": "auto", "enabled": true})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "mine", "\"wild\" was never kept");
    call(&mut c, json!({"cmd": "delete", "profile": "wild"})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "eco");
    save(&mut c, "wild", json!({"gpu": {"power_w": 120.0}}));
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:blender", "profile": "wild"})).unwrap();
    std::fs::remove_dir_all(f.root.join("proc/701")).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "wild");
}

// Switching apply-at-boot off does nothing for an overclock a rule puts on:
// it came back with its program after every hang.
#[test]
fn an_overclock_that_keeps_crashing_is_no_longer_put_on_by_a_rule() {
    let (f, mut c) = with_max_kept("rule-crash", "mine");
    on_a_rule(&f, &mut c, "max");
    for crashes in 1..=2 {
        // The machine hangs: no shutdown().
        drop(c);
        f.reboot();
        w(&f.root, "/proc/sys/kernel/random/boot_id", &format!("boot-{}", crashes + 1));
        c = f.core();
        assert_eq!(profile_status(&c, "max")["crashes"], json!(crashes));
        next_rule_check(&mut c);
        let on = if crashes == 1 { "max" } else { "stock" };
        assert_eq!(c.active, on, "after {crashes}: {}", c.status(1)["message"]);
    }
    let m = c.status(1)["message"].as_str().unwrap().to_string();
    assert!(m.contains("2 unclean shutdowns"), "{m}");
    // By hand it goes on, and does not become what a rule goes back to.
    apply(&mut c, "max");
    next_rule_check(&mut c);
    assert_eq!(c.active, "max");
    assert!(c.message.starts_with("Applied \"max\""), "nothing to tell, it is on: {}", c.message);
    call(&mut c, json!({"cmd": "rule-set", "index": 0, "profile": "eco"})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "eco");
    program_ends(&f, &mut c);
    assert_eq!(c.active, "stock", "{}", c.status(1)["message"]);
    // 30 minutes of it, and the rule may again, as the refusal says: also
    // when it had its turn meanwhile.
    apply(&mut c, "max");
    let rule = |c: &mut Core, profile: &str| {
        call(c, json!({"cmd": "rule-set", "index": 0, "profile": profile})).unwrap();
        next_rule_check(c);
    };
    program(&f, "blender");
    rule(&mut c, "max");
    c.run_for(1801.0);
    c.tick();
    assert_eq!(profile_status(&c, "max")["crashes"], json!(0));
    rule(&mut c, "eco");
    rule(&mut c, "max");
    assert_eq!(c.active, "max", "{}", c.status(1)["message"]);
}

// Started at stock (apply at boot off, or a crash). The first rule that
// ended put the overclock on that was chosen before that, and one that a
// rule itself had put on stayed on.
#[test]
fn the_end_of_a_rule_puts_no_overclock_on_that_the_start_left_out() {
    let (f, mut c) = with_max_kept("rule-left-out", "max");
    let start = |mut c: Core| {
        call(&mut c, json!({"cmd": "boot", "enabled": false})).unwrap();
        c.shutdown();
        drop(c);
        f.reboot();
        let c = f.core();
        assert_eq!((c.active.as_str(), c.status(1)["base"].as_str()), ("stock", Some("max")));
        c
    };
    c = start(c);
    // Off once more is no pick.
    call(&mut c, json!({"cmd": "boot", "enabled": false})).unwrap();
    on_a_rule(&f, &mut c, "performance");
    program_ends(&f, &mut c);
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"));
    let why = "Auto: back to \"stock\" (\"max\" has not been applied since the daemon started)";
    assert_eq!(c.message, why);
    // Automation switched off ends the rule too, and says why it is stock.
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "performance");
    call(&mut c, json!({"cmd": "auto", "enabled": false})).unwrap();
    assert_eq!((c.active.as_str(), c.message.as_str()), ("stock", why));
    call(&mut c, json!({"cmd": "auto", "enabled": true})).unwrap();
    // Another one tried and taken back is no choice of this one.
    apply(&mut c, "wild");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    call(&mut c, json!({"cmd": "rule-set", "index": 0, "profile": "max"})).unwrap();
    let after_the_rule = |c: &mut Core| {
        program(&f, "blender");
        next_rule_check(c);
        assert_eq!(r(&f.root, GPU_PL), "190000000", "the rule may put it on");
        program_ends(&f, c);
        c.active.clone()
    };
    assert_eq!(after_the_rule(&mut c), "stock");
    // Picked for boot, or for the rules, it is the one to go back to.
    for pick in [json!({"cmd": "boot", "enabled": true}), json!({"cmd": "base", "profile": "max"})] {
        c = start(c);
        call(&mut c, pick).unwrap();
        assert_eq!(after_the_rule(&mut c), "max");
    }
    // So is one applied by hand.
    c = start(c);
    apply(&mut c, "max");
    call(&mut c, json!({"cmd": "rule-set", "index": 0, "profile": "eco"})).unwrap();
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "eco");
    program_ends(&f, &mut c);
    assert_eq!(c.active, "max");
}

// Where the chosen overclock may not come on by itself, a rule ends at
// stock. But for fear of that overclock it did not end at all when the rule
// was deleted, when the next one was refused, or after the daemon had died.
#[test]
fn a_rule_ends_in_every_way_when_no_overclock_follows() {
    let (f, mut c) = with_max_kept("rule-ends-every-way", "max");
    let ended = |c: &Core| assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"), "{}", c.status(1)["message"]);
    let deleted = |c: &mut Core| {
        on_a_rule(&f, c, "mine");
        call(c, json!({"cmd": "rule-del", "index": 0})).unwrap();
        next_rule_check(c);
        ended(c);
    };
    // The watchdog stepped in on it.
    c.health_note("mce: [Hardware Error]: Machine check events logged");
    c.tick();
    deleted(&mut c);
    // Never kept.
    call(&mut c, json!({"cmd": "base", "profile": "wild"})).unwrap();
    deleted(&mut c);
    // Left out at the start.
    call(&mut c, json!({"cmd": "base", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "boot", "enabled": false})).unwrap();
    c.shutdown();
    drop(c);
    f.reboot();
    let mut c = f.core();
    deleted(&mut c);
    // A second rule matches, and is refused.
    w(&f.root, "/proc/701/comm", "steam");
    w(&f.root, "/proc/701/cmdline", "/usr/bin/steam\0");
    on_a_rule(&f, &mut c, "mine");
    call(&mut c, json!({"cmd": "rule-add", "matcher": "process:steam", "profile": "wild"})).unwrap();
    program_ends(&f, &mut c);
    ended(&c);
    // The daemon dies, and the program ends before it is back.
    program(&f, "blender");
    next_rule_check(&mut c);
    assert_eq!(c.active, "mine");
    drop(c);
    std::fs::remove_dir_all(f.root.join("proc/700")).unwrap();
    std::fs::remove_dir_all(f.root.join("proc/701")).unwrap();
    let mut c = f.core();
    c.tick();
    ended(&c);
}

#[test]
fn a_rule_that_ends_goes_to_stock_when_the_base_was_deleted() {
    let (f, mut c) = with_max_kept("rule-base-gone", "mine");
    on_a_rule(&f, &mut c, "max");
    assert_eq!(r(&f.root, GPU_PL), "190000000");
    call(&mut c, json!({"cmd": "delete", "profile": "mine"})).unwrap();
    program_ends(&f, &mut c);
    assert_eq!(r(&f.root, GPU_PL), "150000000", "the overclock was on for the program only");
    assert_eq!(c.active, "stock");
    let st = c.status(1);
    assert_eq!((&st["base"], &st["message"]), (&json!("stock"), &json!("Auto: back to \"stock\"")));
}

#[test]
fn a_rule_that_ends_goes_to_stock_when_the_base_was_never_kept() {
    let (f, mut c) = with_max_kept("rule-base-unkept", "balanced");
    call(&mut c, json!({"cmd": "base", "profile": "wild"})).unwrap();
    on_a_rule(&f, &mut c, "max");
    program_ends(&f, &mut c);
    assert_eq!(r(&f.root, GPU_PL), "150000000", "neither the rule's 190 W nor the unkept 250 W");
    assert_eq!(c.active, "stock");
    let message = c.status(1)["message"].as_str().unwrap().to_string();
    assert!(message.starts_with("Auto: back to \"stock\" (\"wild\" has unconfirmed overclock settings"), "{message}");
    // Switching automation off ends a rule the same way.
    on_a_rule(&f, &mut c, "max");
    call(&mut c, json!({"cmd": "auto", "enabled": false})).unwrap();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("stock", "150000000"));
}

#[test]
fn deleting_the_last_rule_ends_it() {
    let (f, mut c) = with_max_kept("rule-last", "balanced");
    on_a_rule(&f, &mut c, "max");
    call(&mut c, json!({"cmd": "rule-del", "index": 0})).unwrap();
    next_rule_check(&mut c);
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("balanced", "150000000"));
    assert_eq!(c.status(1)["auto_profile"], Value::Null);
    // It puts no overclock on, not even a kept one.
    apply(&mut c, "max");
    on_a_rule(&f, &mut c, "balanced");
    call(&mut c, json!({"cmd": "rule-del", "index": 0})).unwrap();
    next_rule_check(&mut c);
    assert_eq!(c.active, "balanced");
}

#[test]
fn a_revert_goes_back_under_the_rule() {
    let (f, mut c) = with_max_kept("rule-revert", "mine");
    on_a_rule(&f, &mut c, "performance");
    // An overclock tried by hand while the program runs; it ends meanwhile.
    apply(&mut c, "wild");
    std::fs::remove_dir_all(f.root.join("proc/700")).unwrap();
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.active, "performance");
    next_rule_check(&mut c);
    assert_eq!(c.active, "mine", "the program is gone, and so is its rule's profile");
}

#[test]
fn a_revert_does_not_go_back_to_a_rule_switched_off_meanwhile() {
    let (f, mut c) = with_max_kept("rule-revert-off", "balanced");
    on_a_rule(&f, &mut c, "max");
    apply(&mut c, "wild");
    // Without the window this went back to "balanced" at once.
    call(&mut c, json!({"cmd": "auto", "enabled": false})).unwrap();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("wild", "250000000"), "still on trial");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("balanced", "150000000"), "no rule would end \"max\" now");
    let st = c.status(1);
    assert_eq!((&st["auto_profile"], &st["base"]), (&Value::Null, &json!("balanced")));
}

#[test]
fn a_rule_that_ended_while_the_daemon_was_down_ends() {
    let (f, mut c) = with_max_kept("rule-daemon-died", "balanced");
    on_a_rule(&f, &mut c, "max");
    // The daemon dies without a clean stop; the program outlives that once,
    // and ends before the next restart.
    drop(c);
    let mut c = f.core();
    c.tick();
    assert_eq!((c.active.as_str(), c.status(1)["auto_profile"].as_str()), ("max", Some("max")));
    drop(c);
    std::fs::remove_dir_all(f.root.join("proc/700")).unwrap();
    let mut c = f.core();
    c.tick();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("balanced", "150000000"), "the overclock was on for the program only");
    // One applied by hand comes back and stays, rule or not.
    apply(&mut c, "max");
    drop(c);
    let mut c = f.core();
    assert_eq!(c.status(1)["auto_profile"], Value::Null);
    c.tick();
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("max", "190000000"));
}

// Automation was switched on while config.json could not be saved, and the
// daemon died: back with automation off, the rule's profile was on for good.
#[test]
fn a_rules_profile_ends_when_automation_comes_back_off() {
    let (f, mut c) = with_max_kept("rule-unsaved", "balanced");
    let blocked = unwritable(&f, "config.json");
    on_a_rule(&f, &mut c, "mine");
    drop(c);
    std::fs::remove_dir(blocked).unwrap();
    let mut c = f.core();
    assert_eq!((c.active.as_str(), c.cfg.auto_switch), ("mine", false));
    next_rule_check(&mut c);
    assert_eq!((c.active.as_str(), r(&f.root, GPU_PL).as_str()), ("balanced", "150000000"));
}

#[test]
fn automation_cannot_be_switched_off_under_a_running_test() {
    let f = Fake::new("auto-off-test");
    let mut c = f.core();
    apply(&mut c, "balanced");
    save(&mut c, "mine", json!({"gpu": {"power_w": 100.0}}));
    on_a_rule(&f, &mut c, "mine");
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    // Off means back to "balanced": the test would go on at 150 W and its
    // pass be filed under "mine".
    let res = call(&mut c, json!({"cmd": "auto", "enabled": false}));
    assert_eq!(r(&f.root, GPU_PL), "100000000", "the settings under test stay on");
    assert_eq!(res.unwrap_err(), "stop the test first (a gpu stability test is running)");
    assert_eq!(c.status(1)["auto_switch"], json!(true));
    call(&mut c, json!({"cmd": "stress-end", "kind": "gpu", "passed": true, "errors": 0, "seconds": 5.0})).unwrap();
    call(&mut c, json!({"cmd": "auto", "enabled": false})).unwrap();
    assert_eq!(c.active, "balanced");
    assert_eq!(c.status(1)["auto_profile"], Value::Null);
}

// ---- changing the running profile behind the hardware's back ------------------

#[test]
fn copying_over_the_running_profile_is_refused() {
    let f = Fake::new("copy-active");
    let mut c = f.core();
    save(&mut c, "wild", json!({"gpu": {"power_w": 250.0}}));
    save(&mut c, "mine", json!({"gpu": {"power_w": 180.0}}));
    assert_eq!(apply(&mut c, "mine")["pending"], json!(true));
    let res = call(&mut c, json!({"cmd": "copy", "from": "wild", "to": "mine"}));
    // Keep is for the 180 W that ran; the resume then applies what was kept.
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    c.sleep_for(60.0);
    c.tick();
    assert_eq!(r(&f.root, GPU_PL), "180000000", "250 W were never applied by hand, nor kept");
    assert_eq!(res.unwrap_err(), "switch to another profile first");
    assert_eq!(c.cfg.profiles["mine"].gpu.power_w, Some(180.0));
    // Over a profile that is not running, as before.
    apply(&mut c, "balanced");
    call(&mut c, json!({"cmd": "copy", "from": "wild", "to": "mine"})).unwrap();
    assert_eq!(profile_status(&c, "mine")["confirmed"], json!(false));
}

#[test]
fn renaming_the_running_profile_keeps_the_crash_guard_on_it() {
    let f = Fake::new("rename-active");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    call(&mut c, json!({"cmd": "boot", "enabled": false})).unwrap();
    call(&mut c, json!({"cmd": "rename", "from": "mine", "to": "daily"})).unwrap();
    assert_eq!(c.active, "daily");
    // The machine dies with it on: an unclean shutdown of "daily".
    drop(c);
    let marker = r(&f.dir, "state/running");
    f.reboot();
    let mut c = f.core();
    assert_eq!(profile_status(&c, "daily")["crashes"], json!(1), "running: {marker}");
    // And a restart of the daemon alone carries on with a renamed profile.
    apply(&mut c, "daily");
    call(&mut c, json!({"cmd": "rename", "from": "daily", "to": "mine"})).unwrap();
    drop(c);
    assert_eq!(f.core().active, "mine");
}

#[test]
fn renaming_is_refused_while_a_window_or_a_test_goes_by_the_name() {
    let f = Fake::new("rename-window");
    let mut c = f.core();
    kept_gpu_profile(&mut c);
    edit_gpu(&mut c, 190);
    let res = call(&mut c, json!({"cmd": "rename", "from": "mine", "to": "daily"}));
    call(&mut c, json!({"cmd": "confirm"})).unwrap();
    let running = c.active.clone();
    assert_eq!(profile_status(&c, &running)["confirmed"], json!(true), "Keep keeps the profile that runs");
    assert_eq!(res.unwrap_err(), "confirm or revert the pending settings first");
    call(&mut c, json!({"cmd": "stress-begin", "kind": "gpu"})).unwrap();
    let e = call(&mut c, json!({"cmd": "rename", "from": "mine", "to": "daily"})).unwrap_err();
    assert_eq!(e, "stop the test first (a gpu stability test is running)");
}

#[test]
fn the_watchdog_still_finds_its_fallback_after_a_rename() {
    let f = Fake::new("rename-fallback");
    let mut c = f.core();
    save(&mut c, "calm", json!({"gpu": {"power_w": 100.0}}));
    call(&mut c, json!({"cmd": "watchdog", "fallback": "calm", "gpu_max_c": 60, "seconds": 1})).unwrap();
    call(&mut c, json!({"cmd": "rename", "from": "calm", "to": "quiet"})).unwrap();
    apply(&mut c, "performance");
    w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), "70000");
    c.tick();
    assert_eq!(c.active, "quiet");
}

#[test]
fn a_deleted_fallback_is_not_taken_up_by_the_next_profile_of_that_name() {
    let f = Fake::new("deleted-fallback");
    let mut c = f.core();
    save(&mut c, "calm", json!({"gpu": {"power_w": 100.0}}));
    call(&mut c, json!({"cmd": "watchdog", "fallback": "calm", "gpu_max_c": 60, "seconds": 1})).unwrap();
    call(&mut c, json!({"cmd": "delete", "profile": "calm"})).unwrap();
    // Another one, at full power, which nobody picked for this.
    save(&mut c, "calm", json!({"cpu": {"governor": "performance"}}));
    apply(&mut c, "performance");
    w(&f.root, &format!("{GPU_DEV}/hwmon/hwmon2/temp2_input"), "70000");
    c.tick();
    assert_eq!(c.active, "stock");
}

/// The Safety page and the launcher show it.
#[test]
fn the_status_names_the_fallback_the_watchdog_takes() {
    let f = Fake::new("shown-fallback");
    let mut c = f.core();
    let shown = |c: &Core| c.status(1)["watchdog"]["fallback"].clone();
    save(&mut c, "calm", json!({"gpu": {"power_w": 100.0}}));
    call(&mut c, json!({"cmd": "watchdog", "fallback": "calm"})).unwrap();
    assert_eq!(shown(&c), json!("calm"));
    // Edited into an overclock it is no refuge.
    save(&mut c, "calm", json!({"gpu": {"power_w": 190.0}}));
    assert_eq!(shown(&c), json!("stock"));
    save(&mut c, "calm", json!({"gpu": {"power_w": 90.0}}));
    assert_eq!(shown(&c), json!("calm"));
}
