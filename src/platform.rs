//! Platform: PCIe ASPM policy, board voltages and every temperature the
//! kernel exposes (motherboard, NVMe, chipset, NIC, Wi-Fi).

use crate::tune::{PlatformTune, Write};
use crate::util::{Sys, read_num, read_trim};
use serde_json::{Value, json};

const ASPM: &str = "/sys/module/pcie_aspm/parameters/policy";

pub struct Platform {
    sys: Sys,
    pub reading: Value,
    pub ident: Value,
}

/// Friendly names for hwmon chips.
fn chip_label(name: &str) -> String {
    match name {
        n if n.starts_with("it86") || n.starts_with("it87") || n.starts_with("nct") => "Motherboard".into(),
        "gigabyte_wmi" => "Motherboard (WMI)".into(),
        "nvme" => "NVMe".into(),
        "acpitz" => "ACPI zone".into(),
        n if n.contains("xhci") => "USB controller".into(),
        n if n.starts_with("r8169") || n.starts_with("igc") || n.starts_with("atlantic") => "Ethernet".into(),
        n if n.starts_with("iwlwifi") || n.starts_with("mt7") => "Wi-Fi".into(),
        n => n.into(),
    }
}

/// Chips whose temperature read is not a plain register read but drives
/// hardware the daemon cannot synchronize with. Polling them every tick
/// is more risk than a number is worth (2026-11-06: the AX210 behind the
/// B650 chipset reset itself three times while this sweep ran).
pub fn skip_chip(name: &str) -> Option<&'static str> {
    match name {
        // Index/data window into the Promontory chipset (the PCIe switch the
        // Wi-Fi, NIC and USB hang off); its driver documents the race.
        "prom21_xhci" => Some("chipset index/data window"),
        // Each read sends a firmware command to the card.
        n if n.starts_with("iwlwifi") => Some("Wi-Fi firmware command"),
        // ACPI WMI code doing raw SMBus and Super I/O port traffic.
        "gigabyte_wmi" => Some("ACPI WMI port traffic"),
        _ => None,
    }
}

impl Platform {
    pub fn detect(sys: &Sys) -> Platform {
        let dmi = |f: &str| sys.read(format!("/sys/class/dmi/id/{f}"));
        let ident = json!({
            "board_vendor": dmi("board_vendor"),
            "board": dmi("board_name"),
            "bios_vendor": dmi("bios_vendor"),
            "bios_version": dmi("bios_version"),
            "bios_date": dmi("bios_date"),
            "kernel": sys.read("/proc/sys/kernel/osrelease"),
            "cmdline": sys.read("/proc/cmdline"),
            "lockdown": sys.read("/sys/kernel/security/lockdown"),
        });
        Platform { sys: sys.clone(), reading: Value::Null, ident }
    }

    pub fn sample(&mut self) {
        let mut temps = Vec::new();
        let mut volts = Vec::new();
        let mut kinds = std::collections::BTreeMap::new();
        for h in self.sys.list("/sys/class/hwmon") {
            let Some(name) = read_trim(&h.join("name")) else { continue };
            // CPU and GPU temps are shown in their own sections.
            if matches!(name.as_str(), "k10temp" | "zenpower" | "coretemp" | "xe" | "amdgpu" | "spd5118" | "jc42") {
                continue;
            }
            if skip_chip(&name).is_some() {
                continue;
            }
            let mut chip = chip_label(&name);
            // The second NVMe drive is "NVMe 2".
            let n = kinds.entry(chip.clone()).or_insert(0);
            *n += 1;
            if *n > 1 {
                chip = format!("{chip} {n}");
            }
            for i in 1..=16 {
                let Some(v) = read_num::<f64>(&h.join(format!("temp{i}_input"))) else { continue };
                let label = read_trim(&h.join(format!("temp{i}_label"))).unwrap_or_else(|| format!("temp{i}"));
                // it87 reports -128 / 127 for unconnected thermistors.
                if !(-40_000.0..=125_000.0).contains(&v) {
                    continue;
                }
                temps.push(json!({"chip": chip, "sensor": label, "temp": v / 1000.0, "id": format!("{name}/temp{i}")}));
            }
            for i in 0..=16 {
                let Some(v) = read_num::<f64>(&h.join(format!("in{i}_input"))) else { continue };
                let label = read_trim(&h.join(format!("in{i}_label"))).unwrap_or_else(|| format!("in{i}"));
                volts.push(json!({"chip": chip, "sensor": label, "volts": v / 1000.0, "id": format!("{name}/in{i}")}));
            }
        }
        self.reading = json!({"temps": temps, "volts": volts});
    }

    pub fn knobs(&self) -> Value {
        let raw = self.sys.read(ASPM).unwrap_or_default();
        let active = raw.split_whitespace().find(|w| w.starts_with('[')).map(|w| w.trim_matches(['[', ']']).to_string());
        let choices: Vec<String> = raw.split_whitespace().map(|w| w.trim_matches(['[', ']']).to_string()).collect();
        json!({"aspm": active, "aspm_policies": choices})
    }

    pub fn plan(&self, t: &PlatformTune) -> Vec<Write> {
        if self.sys.exists(ASPM) { vec![Write::new(ASPM.into(), t.aspm.clone())] } else { vec![] }
    }

    pub fn knob_paths(&self) -> Vec<String> {
        self.plan(&PlatformTune::default()).into_iter().map(|w| w.path).collect()
    }
}

/// For "[default] performance" style files: the bracketed word.
pub fn bracketed(raw: &str) -> Option<String> {
    raw.split_whitespace().find(|w| w.starts_with('[')).map(|w| w.trim_matches(['[', ']']).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn chips_whose_read_drives_hardware_are_left_alone() {
        // Each of these turns a sysfs read into bus traffic the daemon
        // cannot synchronize: a chipset index/data window, a Wi-Fi
        // firmware command, ACPI code poking SMBus and Super I/O ports.
        assert!(skip_chip("prom21_xhci").is_some());
        assert!(skip_chip("iwlwifi_1").is_some());
        assert!(skip_chip("iwlwifi").is_some());
        assert!(skip_chip("gigabyte_wmi").is_some());
        // Plain register reads stay.
        for n in ["it8689_90030506", "nvme", "acpitz", "r8169_0_800:00", "nct6775"] {
            assert!(skip_chip(n).is_none(), "{n}");
        }
    }

    #[test]
    fn sample_skips_hardware_driving_chips() {
        let root = std::env::temp_dir().join(format!("oc-platform-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let chip = |dir: &str, name: &str, temp: &str| {
            let d = root.join("sys/class/hwmon").join(dir);
            fs::create_dir_all(&d).unwrap();
            fs::write(d.join("name"), format!("{name}\n")).unwrap();
            fs::write(d.join("temp1_input"), format!("{temp}\n")).unwrap();
        };
        chip("hwmon1", "it8689_90030506", "34000");
        chip("hwmon5", "prom21_xhci", "60000");
        chip("hwmon7", "gigabyte_wmi", "40000");
        chip("hwmon8", "iwlwifi_1", "43000");
        let sys = Sys::new(&root);
        let mut p = Platform::detect(&sys);
        p.sample();
        let ids: Vec<String> =
            p.reading["temps"].as_array().unwrap().iter().map(|t| t["id"].as_str().unwrap().to_string()).collect();
        assert_eq!(ids, vec!["it8689_90030506/temp1".to_string()]);
        let _ = fs::remove_dir_all(&root);
    }

    /// The metrics tell sensors apart by chip and label: two drives came out
    /// as one series with two values.
    #[test]
    fn two_chips_of_a_kind_have_names_of_their_own() {
        let root = std::env::temp_dir().join(format!("oc-platform-two-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        for (dir, name, temp) in [("hwmon1", "nvme", "41000"), ("hwmon2", "nct6799", "30000"), ("hwmon3", "nvme", "52000")] {
            let d = root.join("sys/class/hwmon").join(dir);
            fs::create_dir_all(&d).unwrap();
            for (f, v) in [("name", name), ("temp1_input", temp), ("temp1_label", "Composite"), ("in0_input", "1200")] {
                fs::write(d.join(f), v).unwrap();
            }
        }
        let mut p = Platform::detect(&Sys::new(&root));
        p.sample();
        for kind in ["temps", "volts"] {
            let chips: Vec<&str> = p.reading[kind].as_array().unwrap().iter().map(|t| t["chip"].as_str().unwrap()).collect();
            assert_eq!(chips, ["NVMe", "Motherboard", "NVMe 2"], "{kind}");
        }
        let _ = fs::remove_dir_all(&root);
    }
}
