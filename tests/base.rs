//! The `base` request: choose the boot profile without applying anything.

mod common;

use common::{Fake, FakeSmu, r, stock_limits};
use omarchy_oc::daemon::Core;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

fn call(c: &mut Core, v: Value) -> Result<Value, String> {
    c.handle(&v)
}

/// Every regular file under `dir` with its contents (symlinks not followed).
fn tree(dir: &Path) -> BTreeMap<PathBuf, Vec<u8>> {
    let mut out = BTreeMap::new();
    let mut stack = vec![dir.to_path_buf()];
    while let Some(d) = stack.pop() {
        for e in std::fs::read_dir(&d).unwrap() {
            let p = e.unwrap().path();
            let m = std::fs::symlink_metadata(&p).unwrap();
            if m.is_dir() {
                stack.push(p);
            } else if m.is_file() {
                out.insert(p.clone(), std::fs::read(&p).unwrap());
            }
        }
    }
    out
}

#[test]
fn a_boot_profile_picked_during_a_keep_window_survives_the_revert() {
    let f = Fake::new("base-window");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    assert_eq!(call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap()["pending"], json!(true));
    call(&mut c, json!({"cmd": "base", "profile": "performance"})).unwrap();
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!((c.active.as_str(), c.cfg.base.as_str()), ("balanced", "performance"));
    // The profile on trial goes with the revert, picked or not.
    call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "base", "profile": "max"})).unwrap();
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!((c.active.as_str(), c.cfg.base.as_str()), ("balanced", "performance"));
}

#[test]
fn base_sets_boot_profile_without_applying() {
    let f = Fake::new("base-noapply");
    let mut c = f.core();
    let smu = FakeSmu::with_table(stock_limits());
    c.set_smu(Box::new(smu.clone()), Some(stock_limits()));
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    let sent = smu.state().sent.len();
    let before = tree(&f.root);
    let res = call(&mut c, json!({"cmd": "base", "profile": "max"})).unwrap();
    assert_eq!(res["base"], json!("max"));
    assert_eq!(res["boot_ready"], json!(false), "max is an unkept overclock");
    assert_eq!(c.active, "balanced", "the active profile stays");
    let st = c.status(1);
    assert!(st["pending"].is_null(), "no Keep/Revert window: {}", st["pending"]);
    assert_eq!(st["base"], json!("max"));
    assert!(tree(&f.root) == before, "no sysfs write");
    assert_eq!(smu.state().sent.len(), sent, "no SMU command");
    assert!(!f.dir.join("state/dirty").exists());
    // Saved to the config.
    let saved: Value = serde_json::from_slice(&std::fs::read(f.dir.join("state/config.json")).unwrap()).unwrap();
    assert_eq!(saved["base"], json!("max"));
    // A safe profile is ready for boot.
    let res = call(&mut c, json!({"cmd": "base", "profile": "performance"})).unwrap();
    assert_eq!(res["boot_ready"], json!(true));
    assert_eq!(c.active, "balanced");
}

#[test]
fn base_rejects_unknown_profile() {
    let f = Fake::new("base-unknown");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "base", "profile": "performance"})).unwrap();
    let e = call(&mut c, json!({"cmd": "base", "profile": "nope"})).unwrap_err();
    assert!(e.contains("no profile"), "{e}");
    assert!(call(&mut c, json!({"cmd": "base"})).unwrap_err().contains("missing"));
    assert_eq!(c.status(1)["base"], json!("performance"), "unchanged");
}

#[test]
fn boot_applies_the_base_set_without_applying() {
    let f = Fake::new("base-boot");
    {
        let mut c = f.core();
        call(&mut c, json!({"cmd": "base", "profile": "performance"})).unwrap();
        assert_eq!(c.active, "stock");
        c.shutdown();
    }
    f.reboot();
    let c = f.core();
    assert_eq!(c.active, "performance", "boot applies the chosen base");
    let cpu = "/sys/devices/system/cpu";
    assert_eq!(r(&f.root, &format!("{cpu}/cpu0/cpufreq/scaling_governor")), "performance");
    drop(c);

    // An unkept overclock chosen as base still never applies at boot.
    let f2 = Fake::new("base-boot-risky");
    {
        let mut c = f2.core();
        call(&mut c, json!({"cmd": "base", "profile": "max"})).unwrap();
        c.shutdown();
    }
    f2.reboot();
    let c = f2.core();
    assert_eq!(c.active, "stock", "the kept-only boot rule holds");
}

#[test]
fn revert_restores_the_chosen_base() {
    let f = Fake::new("base-revert");
    let mut c = f.core();
    call(&mut c, json!({"cmd": "apply", "profile": "balanced"})).unwrap();
    call(&mut c, json!({"cmd": "base", "profile": "performance"})).unwrap();
    call(&mut c, json!({"cmd": "apply", "profile": "max"})).unwrap();
    assert_eq!(c.status(1)["base"], json!("max"), "an apply by hand also sets base");
    call(&mut c, json!({"cmd": "revert"})).unwrap();
    assert_eq!(c.active, "balanced");
    assert_eq!(c.status(1)["base"], json!("performance"), "the base chosen before the window");
}
