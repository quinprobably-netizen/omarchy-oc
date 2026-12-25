# omarchy-oc

Overclocking and tuning for an [Omarchy](https://omarchy.org) desktop, from the bar. Built for this machine: Ryzen 5 8500G (Phoenix 2: 2 Zen 4 + 4 Zen 4c cores), Intel Arc A580 on the `xe` driver, DDR5, Gigabyte B650M D3HP, fans driven by [omarchy-fand](https://github.com/quinprobably-netizen/omarchy-fans). It does what LACT does for this hardware and what LACT cannot: CPU and firmware (SMU) limits, Curve Optimizer, Arc fans, a stability test that catches silent computation errors, and a safety net that puts the machine back to stock when an overclock goes wrong.

**Hardware-verified 2026-11-05** (see [Verified on this machine](#verified-on-this-machine)); the SMU PM table is not readable on this kernel, so power limits have no live readout or stock value.

- **`omarchy-ocd`**: Rust daemon (root, systemd). Samples everything once a second, applies profiles, serves a Unix control socket, and keeps the machine safe (Keep/Revert, crash guard, watchdog).
- **`omarchy-oc`**: CLI for scripting, and the CPU stability tester. The panel never uses it.
- **`omarchy-oc-gpustress`**: GPU stability tester (Vulkan via `wgpu`).
- **`qqq.oc`**: Omarchy shell plugin. Bar widget with live temperatures or clocks, and a drop-down panel: a rail on the left (Home, CPU, GPU, Fans, and Safety at its foot), one page on the right; Memory and Test are sub-pages opened from a page, with a back link. It replaces the `qqq.fans` widget; `omarchy-fand` stays as the fan backend.

Pages:

- **Overview**: profile chips, the automation line, CPU/GPU/Memory/Fans tiles with sparklines, alert and Keep/Revert banners.
- **CPU**: amd-pstate mode, governor, EPP, boost, SMT, C-state limit, SMU limit sliders (stock tick and live use where the PM table reads), Curve Optimizer core grid.
- **GPU**: live chart, PL1 and clock sliders, power profile, the processes using the GPU.
- **Memory**: usage, DIMM table from SMBIOS and SPD, EXPO/XMP profiles, and the note that timings are BIOS-only.
- **Fans**: what the `qqq.fans` widget did: fan profiles, RPM list, drag-to-edit curves, calibrate, re-test, hand to BIOS.
- **Auto**: automation on/off, rules (add from running programs), fallback profile, apply at boot, watchdog, Keep/Revert window length.
- **Test**: CPU all-core, CPU per-core, GPU; run length, live per-core grid, suggestions for a failing core, history.

Bar widget: left click opens the panel (pending settings are kept or reverted from the bar under every page, or with Enter; a click on the bar never keeps an overclock by itself); right click cycles the favourite profiles (`eco,balanced,performance` by default); a favourite that sets a CPU limit the daemon cannot put back (no stock value, so it stays until reboot) is not applied from the bar: the panel opens on Home with that profile armed for its second click. It turns urgent when the daemon is offline or has an alert. Settings in `~/.config/omarchy/shell.json` (`qqq.oc` entry): `barMode` is `Temps`, `Clocks` or `Icon`; `favourites`; `socketPath`. Shell IPC: `omarchy-shell qqq.oc toggle`, `open`, `page <name>` (`home` or `overview`, `cpu`, `gpu`, `fans`, `safety` or `auto`, `memory`, `test`), `keep`.

Keyboard in the panel: ↑/↓ move through the rail's pages; Tab and Shift+Tab move inside a page (a ring marks the control); ←/→ adjust it (pick an option, step a value, move a limit one step, move along the tiles, chips or rules); Enter keeps pending settings, otherwise activates it (flips a switch, presses a button, opens a tile, applies a profile chip; on a section line, opens or closes it); Esc goes back from a sub-page, otherwise closes.

## Install

```sh
./install.sh            # cargo build --release (daemon + gpustress), install daemon (sudo once), add bar widget
omarchy-oc probe        # SMU and PM table diagnostics
```

`./install.sh --plugin` reinstalls only the widget. `./install.sh --uninstall` stops the daemon (every setting goes back to stock), removes the system files and the widget, and leaves `/var/lib/omarchy-oc` (profiles, rules, test history) for you to delete by hand.

The root half (`system/install-system.sh`):

- installs `omarchy-ocd`, `omarchy-oc` and `omarchy-oc-gpustress` into `/usr/local/bin`
- installs `omarchy-ocd.service` (hardened: `ProtectSystem=strict`, `ProtectHome`, loopback only, capabilities limited to sysfs, PCI config, `/dev/mem`, `/dev/kmsg` and other users' `/proc/*/fdinfo`)
- loads `spd5118` (DDR5 SPD hub; gives DIMM temperatures on boards that expose the SMBus, harmless where they don't)
- enables and (re)starts the service

The full install then disables the `qqq.fans` widget and enables `qqq.oc` in the bar's right section. A plugin-only reinstall keeps `qqq.fans`. New QML needs `omarchy restart shell`; the plugin hot-reload serves stale files.

The control socket is `/run/omarchy-oc/control.sock`, mode 0660 `root:wheel`, so the CLI and the panel need a user in `wheel`.

## What you can control on this machine

Every setting lives in a profile. Built-ins (read-only): **stock** (empty: everything as the hardware booted), **eco**, **balanced**, **performance**, **max**. The first edit while a built-in is active copies it into **custom** and switches to it. `omarchy-oc keys` lists every key with its range; `omarchy-oc set <profile> <key> <value|stock>` sets one. Values outside the bounds are rejected, never clamped. A profile is checked again each time it is applied, so a value edited into `config.json` by hand is refused too.

### CPU (`cpu.*`, kernel side, safe to edit live)

- `pstate_mode`: amd-pstate `active`, `passive` or `guided`
- `governor`; `epp` (`performance`, `balance_performance`, `balance_power`, `power`; active mode only)
- `boost` on/off, each CPU's own switch included (power-profiles-daemon's power-saver turns those off; a profile without `boost` leaves that alone)
- `min_mhz`, `max_mhz`, and `max_mhz_dense`: a separate ceiling for the compact Zen 4c cores, which boost lower than the two full Zen 4 cores. The daemon tells the tiers apart from the CPPC preferred-core ranking.
- `smt` on/off
- `idle_max`: the deepest C-state allowed (`POLL`, `C1`, `C2`, `C3`); deeper ones are disabled on every thread

Readings: per-thread MHz and utilisation, Tctl, RAPL package and core watts.

### SMU firmware limits (`smu.*`, risky: staged behind Apply)

The CPU's power-management firmware, not the kernel. The daemon talks to the SMU mailbox through the SMN index/data pair in the host bridge's PCI config space (`0000:00:00.0`, offsets 0xB8/0xBC), so it needs no kernel module: just root and a kernel that is not locked down. The live limits and their current values come from the PM table. When the [`ryzen_smu`](https://github.com/amkillam/ryzen_smu) kernel module is loaded and knows the CPU, the daemon reads the table from `/sys/kernel/ryzen_smu_drv/pm_table` (holding its SMN lock, since the module's transfer command uses the same index/data pair); otherwise it reads `/dev/mem`, which fails on a kernel with `CONFIG_STRICT_DEVMEM`, leaving the sliders with no live use bar and no stock tick. On Phoenix 2 (model 0x78) the module needs `case 0x78:` added to its Phoenix case in `smu.c` (as of `ryzen_smu-dkms-git` 191.d298366). Supported: Phoenix, Phoenix 2 and Hawk Point (family 19h, models 0x74, 0x75, 0x78: Ryzen 7040/8040 mobile and 8000G desktop). The protocol is the one [FlyGoat/RyzenAdj](https://github.com/FlyGoat/RyzenAdj) documents, written in Rust from the documentation (no code copied).

- `stapm_w`, `fast_w`, `slow_w`: sustained (STAPM), PPT fast and PPT slow power limits, 10–200 W. Stock PPT on this 65 W part is 88 W.
- `tctl_c`: temperature target, 60–100 °C
- `tdc_a`, `edc_a`, `soc_tdc_a`, `soc_edc_a`: core and SoC VRM thermal and peak currents, 10–250 A
- `co_all`: Curve Optimizer for every core, −50…30 (negative is an undervolt)
- `co_cores.<n>`: Curve Optimizer per physical core, in place of `co_all`

Everything set here is volatile: the SMU forgets it on reboot and on suspend (the daemon re-applies after resume). If the SMU is unavailable (no root, lockdown, unsupported CPU) the panel disables these controls and shows why. A limit whose stock value the PM table could not supply can only be restored by a reboot; the daemon says so (`needs_reboot`), the CPU page warns before you move a slider, and clearing such a limit from the active profile is refused. The Curve Optimizer always goes back to 0. From one profile to the next a milder offset goes on before the new clocks and limits, a deeper one after them, and no undervolt is on while the amd-pstate mode or SMT changes. What the SMU, or the GPU's driver in the middle of a reset, refuses to take back is tried again once a second, three times.

### GPU (`gpu.*`)

Intel Arc on `xe`. Safe to edit live: `min_mhz` and `max_mhz` within the card's RPn–RP0 range (the firmware moves the lowest clock by itself; a profile without `min_mhz` leaves that alone), `power_window_ms` (PL1 averaging window), `power_profile` (`base` or `power_saving`). `power_w` is PL1, 30–300 W; it is safe at or below stock and risky above it.

Readings: actual and requested MHz, package and VRAM temperature, watts from the energy counter, millivolts, busy % from GT idle residency, fan RPM, throttle status and reasons. Identity: name, board vendor, GSC firmware, Resizable BAR, the real PCIe slot link. Per-process VRAM and engine use from DRM fdinfo (root sees every process), rescanned every 2 s.

The card's fans are driven by omarchy-fand (through the DG2 PCODE fan table), which is why profiles here carry a fan profile too.

### Memory (read-only)

Live usage from `/proc/meminfo`; SMBIOS type 17 (slots, part numbers, configured speed); the DDR5 SPD EEPROM through `spd5118` nvmem, with the XMP 3.0 and AMD EXPO profile blocks decoded; DIMM temperatures from `spd5118` or `jc42` hwmon, mapped to slots. On this board the BIOS reserves the SMBus, so there are no DIMM sensors. Timings and frequency are BIOS-only (EXPO/XMP); the OS can only watch them.

### Platform (`platform.*`)

`aspm`: PCIe ASPM policy (`default`, `performance`, `powersave`, `powersupersave`), safe to edit live. Readings: every hwmon temperature and voltage the kernel exposes outside the CPU and GPU (motherboard, NVMe, chipset, USB, Ethernet, Wi-Fi), board and BIOS identity, kernel lockdown state.

### Fans (`fans.profile`, `fans.curves`, `fans.tuning`)

Through omarchy-fand: a profile picks a fan curve preset (`silent`, `balanced`, `performance`, `full`), or runs its own curves: `fans.profile` `custom` with `fans.curves` (role → sensor → `[[°C, %], …]`) and optionally `fans.tuning` (`ramp_up`, `ramp_down`, `hysteresis`). Applying such a profile pushes its curves into omarchy-fand's custom slot, so each profile owns its curve; a preset picked later keeps the curves on file for the next time. `custom` without curves selects omarchy-fand's slot as it is. The Fans page edits these keys like any live edit (a built-in forks into `custom`); calibrate, re-test, the BIOS hand-over and status go straight through the daemon's proxy to omarchy-fand (status, profile, curve, tuning, fan, calibrate, retest, mode, rescan); a 2-minute calibration runs on a worker thread and never blocks the panel. Fans handed to the BIOS stay there through edits that are not about them, a resume and a daemon that was killed and carries on; picking a curve or applying a profile by hand takes them back, and so do the boot profile (also after a clean restart of the daemon) and an automatic switch to a profile with another curve. While omarchy-fand is not running (at boot the two start together) the fan part of a profile waits for it; a note says so.

## Safety model

Everything the daemon does to the hardware is reversible, and the risky part is time-boxed.

- **Edit model.** Safe keys apply live, about 250 ms after the last change: `cpu.*`, GPU clocks, window and profile, `gpu.power_w` at or below stock, `platform.aspm`, `fans.*`. Risky keys go to a stage bar ("N changes · Discard · Apply"): every `smu.*` limit, a non-zero Curve Optimizer value, `gpu.power_w` above stock. The daemon enforces the split: a live-edit batch with a risky key is refused unless it says `apply`.
- **Keep/Revert.** Applying a risky profile that has never been kept opens a window (`confirm_seconds`, default 20 s; `omarchy-oc confirm-time`). It counts down on the page and in the bar (`Keep "max"? 14 s`); a bar click, Enter in the panel or `omarchy-oc confirm` keeps it. Otherwise the daemon reverts to the previous profile, with the settings it was running before the window opened: an edit made to it since (including the live edit that opened the window) is undone in the saved profile too. Keeping marks the profile *confirmed* for its current risky settings; editing a safe key keeps that record, editing an SMU limit or the GPU power limit clears it. Where the SMU refused one of its settings, Keep ends the window and what went on stays, but the profile is not confirmed: apply it again first. A Curve Optimizer or a limit above stock that it refused stays off until then, also through a suspend and when a later window reverts to the profile. When everything risky in a profile is a limit only a reboot can undo (no stock value above 0, or already in `needs_reboot`), there is nothing to revert. The limits are listed in `needs_reboot` at once ("STAPM held until reboot") and the same window runs as a survival check (`status.pending.kind` is `confirm`, not `keep`): if the daemon is still running when it ends, the profile is confirmed as Keep would, and may then apply at boot, from rules and after resume. Keep confirms at once; Revert is refused. A crash or restart, a watchdog fallback or a limit the SMU refused leaves it unconfirmed, and a suspend starts the window over. If something else in the profile does come back, it is a normal Keep window and a revert names what stays (`status.pending.stays`).
- **Only kept overclocks apply by themselves.** A risky profile that was never kept is refused at boot and by automation rules ("apply it by hand and keep it once").
- **Crash guard.** While a risky profile is unconfirmed or under test the daemon holds a `dirty` marker (profile name + boot id) in `/var/lib/omarchy-oc`; a `running` marker always names the active profile. On start, a `dirty` marker from an earlier boot means the machine died in that state: the profile's crash count goes up, its confirmation is withdrawn, and the daemon starts at stock with an alert. A `running` marker from an earlier boot naming a risky profile counts an unclean shutdown; at two in a row apply-at-boot is switched off, and no rule puts that profile on. A risky profile that runs 30 minutes without a crash, nothing of it refused by the SMU, clears its count. A daemon restart within the same boot just carries on; with a `dirty` marker it starts at stock instead, and no rule puts that profile on until you next apply one by hand. While the marker cannot be written (a full disk) no risky profile and no test goes on, and while `config.json` cannot be saved none goes on at boot, nor by hand until the last crash is on record: a crash would not be known or counted.
- **Watchdog** (on by default). CPU at or above 98 °C (above the 95 °C firmware limit the CPU holds under load, so it fires only if that limit stops holding) GPU at or above 100 °C, or the GPU's memory (VRAM) at or above 95 °C for 5 s, or, while a risky profile is active, a machine-check error or a GPU hang/reset in the kernel log (`/dev/kmsg`), switches to the fallback profile (`stock` by default) and raises an alert. A test running at the time is cut short and recorded as failed. `omarchy-oc watchdog [--on|--off] [--cpu-max C] [--gpu-max C] [--vram-max C] [--seconds N] [--fallback P] [--errors on|off]`.
- **Stopping the daemon restores stock.** The first write to any sysfs knob snapshots its boot value in `/run/omarchy-oc/original.json`; the SMU's stock limits are saved from the PM table when it reads (not on this kernel: see below). `ExecStopPost=omarchy-ocd restore` puts everything back however the daemon exits, SIGKILL included.
- **Suspend.** The daemon notices a resume (boot-time clock jumping ahead of monotonic) and re-applies the active profile, since the SMU forgets its limits. What the profile does not set on the CPU stays as it is (Omarchy's power menu may have set it). A limit held until a reboot is no longer reported once the SMU's table shows it back at stock.
- **No changes under test.** While a stability test runs, applying, editing, saving or re-applying the active profile is refused ("stop the test first"), and a test cannot start while settings are pending.
- **Every failed write** is in the apply report and shown next to its control.

## Stability testing

Overclocks that crash are the easy case. The dangerous ones compute wrong answers for hours without crashing, which is what too much Curve Optimizer undervolt does. Both testers check results, not just survival.

**CPU** (`omarchy-oc stress cpu [--seconds N] [--per-core] [--core-seconds N] [--load light|heavy] [--json]`, default 120 s). Each worker runs fixed blocks of AVX-512 (or AVX2) FMA chains, integer hash chains and a cache-busting 8 MiB memory walk, and compares every result bit-for-bit with a golden value computed at start. Errors are attributed to the core that made them. A worker that dies over a wrong index or never comes back from a loop is an error of its core too. `--per-core` loads one physical core at a time (30 s each by default), so it doubles as a Curve Optimizer tuner in the manner of CoreCycler.

Each core alone runs a different load by default (`--load light`). On Zen 4 a Curve Optimizer offset that is too deep fails at the top of the voltage/frequency curve, under light, bursty single-thread work and on the step from idle to load, where the core boosts highest on the least voltage; heavy AVX-512 FMA pulls the core down off that point, which is why CoreCycler defaults to Prime95's SSE small FFTs with load/idle cycling. The light load is one thread of short scalar/SSE blocks (a 64-point complex FFT with divides and square roots, an integer multiply/divide chain and a 4 KiB L1 walk, about 0.1 ms each) run in bursts of 1 ms to 1 s with idle gaps of 0 to 400 ms, in a seeded order of lengths, so the core keeps dropping into idle and boosting again. Every block is still checked bit for bit against its golden value, the first one after each gap included. `--load heavy` gives each core the all-core blocks instead; the all-core phase always runs the heavy blocks. The daemon starts every per-core test and every Curve Optimizer search step with `--load light`, and progress lines carry the phase's workload (`load`: `heavy` or `light`). The panel picks the per-core test by its length per core (5, 10 or 20 min; `test-start` with `core_seconds`): a 2-minute all-core warm-up, then each core alone for that long, so 10 min on six cores is about 1 h. A `test-start` with only `seconds` (the older form) still runs `seconds` all-core and divides it over the cores, never under 10 s per core.

**GPU** (`omarchy-oc stress gpu [--seconds N] [--mode compute|vram|mixed] [--json]`, runs `omarchy-oc-gpustress`). *compute*: a 1M-invocation kernel of integer hash chains and 32 lanes of a chaotic FMA map, run twice with the same inputs and compared bit-for-bit on the GPU, plus 1024 sampled integer chains per seed checked against the CPU. *vram*: fills about 70 % of VRAM with address-dependent patterns (walking ones and zeros, address ^ seed and its inverse, hashes) and verifies every word on the GPU. *mixed* (default) alternates 5 s phases. Dispatches stay about 20 ms so the `xe` job timeout is never approached and the desktop stays usable.

**Memory** (`omarchy-oc stress mem [--seconds N] [--mib M] [--json]`). One pinned thread per logical CPU over one buffer, each thread on its own part: own address and its inverse, walking ones and zeros, a seeded counter-hash random pattern, and moving inversions (fill, ascending check-and-invert, descending check-and-restore, final check), written with streaming (non-temporal) stores so the reads come from DRAM, not cache. A single wrong word fails the test; the first eight are reported with address, pattern and flipped bits. The buffer is 70 % of `MemAvailable` and never within 2 GiB (or 1/8 of RAM) of it (`--mib` can ask for less, never more); it is not `mlock`ed, the tester sets its own `oom_score_adj` to 1000 so it is the one killed if memory runs out, and it stops without a verdict if free memory falls under 1 GiB while it runs. The daemon keeps the result per profile and, with the DIMM speed and the modules' part numbers it ran on and how much it covered (`mib` of `total_mib`), as the memory's own last verdict (`status.mem.test`; now: `status.mem.mts`, `status.mem.parts`). The Memory page shows it ("passed · 5.1 of 15.2 GiB") while both the speed and the modules match; another speed or another DIMM reads "untested". Timings are not tracked: a timing change alone keeps the verdict.

The panel starts tests through the daemon (`test-start` with `cpu`, `cpu-per-core`, `gpu` or `mem`), which runs the tester as its child and streams progress: a panel that started a test may close and the result is still recorded. Results are stored per profile, keyed to a fingerprint of its risky settings (SMU limits and GPU power limit), so a safe edit keeps the record and a risky one starts over. A machine-check error during any test, or a GPU hang during a GPU test, counts as a failure. A run stopped early with no errors is not recorded. A CPU test is refused while the SMU has refused one of the active profile's settings, since it would test the machine without it, and a pass is not recorded when it refused one after a suspend during the run. The profile list shows `cpu test passed` / `FAILED`, kept or untested, and crash counts. A per-core pass is kept apart (`cpu_per_core_test`) when an all-core run follows it; a profile that sets Curve Optimizer reads "tested" in the panel only once a per-core run passed on it, since an all-core pass says little about each core's margin (an all-core pass alone reads "per-core untested").

When a core fails, the Test page says which core, how many errors, and at what Curve Optimizer value, and offers **Set −N**: the core's value moved 5 closer to zero, staged as `smu.co_cores.<n>` behind Apply.

### Curve Optimizer search

`omarchy-oc optimize start [--floor -30] [--step 5] [--seconds 120] [--confirm-seconds 300] [--final-seconds 600] [--cores 0,2] [--margin 1]` (also the Test page's **CO search** tab, and **Optimize…** in the CPU page's Curve Optimizer section) searches for candidate per-core offsets, CoreCycler-style, as a job of the daemon (`src/optimize.rs`, driven by `src/optimize_glue.rs`). One core at a time, from its value in the active profile, it steps down by `step` to `floor`, each step that core loaded alone for `seconds` with the light, bursty load (see above); the first error stops the descent at the last passing value, which is then confirmed with a longer run (an error there backs it off by `step` and confirms again). The core's result is then backed off from that deepest confirmed value by a safety margin: `margin` steps towards 0 (default 1, so −25 confirmed gives −20 with the default step of 5; 0 keeps the deepest; at most 3; never past 0). A few minutes per offset without an error is not proof of stability, so the result is a **candidate**: the panel calls it that, and the deepest pass stays beside it in `status.optimize.cores[].deepest`. With every core found, all cores run together for `final_seconds`; errors there back off the cores they were seen on (every core if none is named) and the run repeats, at most 3 times. The defaults take up to about 2 h on the 8500G. Each step is written into the user profile **auto-co** (created or overwritten; the rest of its settings come from the profile active at the start) and applied without a Keep/Revert window, never as the boot profile; the result stays in auto-co with the job's all-core check as its CPU test, and the profile from before comes back. The search never counts as a per-core pass (its single-core steps are minutes long and one step deeper than the result; their records are dropped), so auto-co reads "per-core untested" until a normal per-core test passes on it. **Use auto-co** applies it the normal way (Keep/Revert); then run the per-core test.

Safety: the job is saved to `/var/lib/omarchy-oc/optimize.json` (fsynced) with the step under test *before* the offset is applied, and the crash guard's dirty marker is set. If the machine crashes or reboots (or the daemon restarts) under a step, the next start boots at stock, records that offset as failed for that core, backs it off, keeps only passing values in auto-co and leaves the job paused until `omarchy-oc optimize resume`; that offset is never applied again. A machine check during a step fails it (the watchdog still falls back, and the search goes on backed off); a heat trip or GPU hang pauses it on the watchdog's profile. While it runs, applies, edits of the active profile and other tests are refused; `optimize stop` (or the Test page's Stop) ends it and restores the profile from before. Stopping a paused search leaves the running profile alone. Status: `status.optimize` (`state`, `current`, per-core `cores[].trials`, `result`, `eta`, `estimate`).

## Automation

```
omarchy-oc auto on
omarchy-oc rule add process:cyberpunk* max
omarchy-oc rule add steam-game performance
omarchy-oc rule add gamemode performance
omarchy-oc rules | rule del <n>
omarchy-oc boot on|off
omarchy-oc base performance
```

Matchers: `process:<glob>` (process name or executable basename, case-insensitive, `*` and `?`), `steam-game` (any running Steam game), `gamemode` (any process run under gamemoderun / libgamemode). Rules are checked every 2 s; the first match wins; when nothing matches the daemon goes back to the profile you chose. Rules never fire while settings are pending or a test runs. A rule pointing at an unkept overclock is blocked until you keep it by hand (if it takes over from another rule, that one's profile still ends, unless that would put an overclock on), and after the watchdog steps in the rule's profile stays blocked until the match changes. One you had applied by hand stays off until you next apply a profile by hand: no rule puts it on, and when a rule ends the daemon goes back to the watchdog's fallback instead. An overclock that the start left out (apply at boot off, or a crash) does not come on that way either: until you apply or pick it again, a rule ends at stock. Apply at boot (on by default) applies your chosen profile when the daemon starts, subject to the crash guard above. The chosen profile is the one you last applied by hand, or the one `omarchy-oc base <profile>` (the panel's "At boot, apply" picker) sets without applying anything.

## Monitoring and metrics

The daemon samples at 1 Hz and keeps one hour of fourteen series (CPU MHz average and max, utilisation, Tctl, package W, PPT W, GPU MHz, temperature, VRAM temperature, W, busy, GPU fan, memory %, CPU fan). The panel's charts draw from it; `omarchy-oc csv [file] [--seconds N]` exports it.

`/run/omarchy-oc/metrics.prom` is rewritten every second in Prometheus text format (`omarchy_oc_*` gauges: CPU, SMU limits and values, GPU, DIMM and board temperatures, voltages, fans, machine checks, GPU hangs, active profile), ready for node_exporter's textfile collector. `omarchy-oc metrics --http on [--listen 127.0.0.1:9877]` also serves it over HTTP; the listener refuses anything but a loopback address. `omarchy-oc metrics print` shows the file.

On a hybrid part (Zen 4 + Zen 4c) `status.cpu.reading.tier_mhz` gives each core type's effective clock (`fast`, `dense`), which the CPU page header shows: the mean of the type's threads' APERF/MPERF clocks over the last 5 s (five 1 Hz samples), each thread-second weighted by how busy that thread was, so an idle thread's stale clock does not count and the figure does not jump from second to second under a light load (the plain mean when the whole type was idle).

`omarchy-oc status`, `info`, `watch` and `probe` read the same data; `/run/omarchy-oc/status.json` and `info.json` are world-readable.

## vs LACT

| | LACT (Intel) | omarchy-oc |
|---|---|---|
| GPU clocks within the card's limits | yes | yes (RPn–RP0) |
| GPU power limit | yes | yes (PL1, window, power profile) |
| GPU monitoring, per-process use | yes | yes |
| Profiles, auto-switch by process / GameMode | yes | yes, plus any Steam game |
| History charts, CSV export | yes | yes (1 h) |
| Hardware info page | yes | yes (CPU, GPU, DIMMs/SPD/EXPO, board, firmware) |
| Metrics exporter | OpenTelemetry | Prometheus textfile + loopback HTTP |
| CLI | yes | yes |
| Re-apply on resume | yes | yes |
| Arc fan control | no | yes (omarchy-fand) |
| CPU: pstate, governor, EPP, boost, clocks, SMT, C-states | no | yes |
| SMU: PPT, Tctl, TDC/EDC, Curve Optimizer | no | yes |
| Platform: ASPM, board sensors | no | yes |
| Stability test with error detection | no | yes (CPU and GPU) |
| Keep/Revert, crash guard, watchdog | no | yes |
| Remote TCP control | yes (no authentication) | no (loopback metrics only) |
| UI | separate GTK app | Omarchy bar panel |

## Not possible, out of scope

- **Memory timings and frequency**: BIOS only (EXPO/XMP). The Memory page is information only.
- **Arc clocks above RP0** (2400 MHz on the A580) **and a voltage offset**: `xe` has no interface for either. The PCODE overclocking mailbox is undocumented, so it is not attempted.
- **The Radeon 740M iGPU**: disabled in the BIOS.
- **Remote TCP control**: LACT's has no authentication. Only the Prometheus listener goes on the network, and only on loopback.

## Verified on this machine

2026-11-05, Ryzen 5 8500G + Arc A580, kernel 7.4.0-rc1-mainline.

- **Install**: `./install.sh` ran clean; `omarchy-ocd.service` active; `qqq.fans` retired, `qqq.oc` in the bar.
- **`omarchy-oc probe`**: the SMU mailbox answers (Phoenix). The PM table does **not** read: `/dev/mem at 0x45e300000: Bad address`, because `CONFIG_STRICT_DEVMEM` blocks reads of System RAM. So there are no live PPT/TDC/EDC readouts and no SMU stock values: a changed power limit needs a reboot to return to stock (the CPU page says so), while the Curve Optimizer resets to 0 normally. With the `ryzen_smu` module loaded (patched for model 0x78, see the SMU section) the table reads through it instead (2026-12-04).
- **Apply round trip**: `performance` set the governor, ASPM, the GPU min clock and the fan profile; `stock` restored ASPM and the GPU min clock. The fan profile is intentionally left where it is.
- The Arc's GPU min clock is moved by the card's firmware (600–800 MHz seen), so "stock" for that knob is its value when the daemon started, put back only where a profile had set another.
- **Curve Optimizer −5 (all cores)** through the daemon: the firmware accepted `co_all=-5`; unconfirmed, it reverted by itself after 20 s; kept, the CPU stability test (120 s) **passed**: 37 878 AVX-512 blocks, 0 errors; the GPU test (60 s) **passed**: 23 165 iterations, 0 errors, about 415 GB/s VRAM with llama-server idle holding 6.8 GiB; 0 machine checks, 0 GPU hangs; then back to stock.
- **Memory page** reads SMBIOS as root: 1 of 4 slots, 16 GiB DDR5 TeamGroup UD5-6000 running at 6400 MT/s; no DIMM temperature sensor (SMBus not exposed).
- **Not yet verified on hardware**: stop/uninstall restores stock (covered by tests; needs `sudo systemctl stop omarchy-ocd`).

## Files

| Path | What |
|---|---|
| `/var/lib/omarchy-oc/config.json` | chosen profile, user profiles, rules, watchdog, metrics, stability records |
| `/var/lib/omarchy-oc/dirty`, `running` | crash-guard markers (profile + boot id) |
| `/run/omarchy-oc/control.sock` | JSON-line control socket, 0660 root:wheel, 16 connections |
| `/run/omarchy-oc/status.json`, `info.json` | live status (every second) and hardware details |
| `/run/omarchy-oc/metrics.prom` | Prometheus text metrics |
| `/run/omarchy-oc/original.json`, `smu-stock.json`, `smu-applied.json` | boot-time stock values and what the SMU was told, for `restore` |

## Development

```sh
cargo test                                          # unit tests + protocol/safety integration tests against a fake sysfs
cargo build --release --manifest-path gpustress/Cargo.toml
node --test plugin/tests/*.test.js                  # panel model tests
omarchy-ocd detect                                  # one read-only status snapshot, any user
```

Socket protocol: one JSON object per line. `{"id":7,"cmd":"status"}` → `{"id":7,"ok":true,"result":{...}}`; a request without `id` is answered once and the connection closes (the CLI). `{"cmd":"subscribe"}` pushes a `status` event every tick and right after a request that switched the profile (with the last 120 history samples) and `pending`, `alert`, `test-progress` and `test-done` events as they happen. Fan commands (`{"cmd":"fans","req":{...}}`) run on their own thread.

## License

MIT
