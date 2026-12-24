//! CPU stability test with error detection.
//!
//! Each worker runs a fixed set of deterministic work blocks (AVX-512 or
//! AVX2 FMA chains, integer hash chains, and a cache-busting memory walk)
//! and compares every result bit-for-bit against a golden value computed at
//! start. A wrong bit means the core computed something wrong: the classic
//! symptom of too much Curve Optimizer undervolt, which can pass for hours
//! without crashing. Errors are attributed to the core that made them, so
//! the per-core mode doubles as a Curve Optimizer tuner (like CoreCycler).
//!
//! The single-core phases have two workloads ([`LoadMode`]). On Zen 4, a
//! Curve Optimizer offset that is too deep shows up at the top of the
//! voltage/frequency curve: light, bursty single-thread work and idle↔load
//! transitions, where the core boosts highest on the least voltage
//! (CoreCycler's default is Prime95 SSE small FFTs with load/idle
//! cycling). Heavy AVX-512 FMA pulls the core off the top of the curve, so
//! it is the all-core phase's load and an option for the single-core ones;
//! the default there is [`LoadMode::Light`]: short scalar/SSE FFT, integer
//! and L1 blocks in bursts of 1 ms to 1 s with idle gaps of 0 to 400 ms
//! ([`Bursts`]), so the core keeps dropping into idle and re-boosting, and
//! every block is still checked bit for bit, the first after each gap too.

use serde::Serialize;
use std::str::FromStr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Duration, Instant};

const SEEDS: usize = 16;
const VEC_LEN: usize = 2048;
const MEM_WORDS: usize = 1 << 20; // 8 MiB per worker: spills L2, lives in L3
/// The light workload's buffer: 4 KiB, lives in L1.
const L1_WORDS: usize = 512;
/// Points of the light workload's complex FFT (1 KiB of f64: L1).
const FFT_N: usize = 64;

#[derive(Clone, Copy, Debug, Serialize, PartialEq)]
pub enum Isa {
    Avx512,
    Avx2,
    Scalar,
}

pub fn best_isa() -> Isa {
    #[cfg(target_arch = "x86_64")]
    {
        if is_x86_feature_detected!("avx512f") && is_x86_feature_detected!("fma") {
            return Isa::Avx512;
        }
        if is_x86_feature_detected!("avx2") && is_x86_feature_detected!("fma") {
            return Isa::Avx2;
        }
    }
    Isa::Scalar
}

#[inline(always)]
fn fma_body(seed: u64, rounds: usize) -> u64 {
    let mut a = [0f64; VEC_LEN];
    let mut x = seed | 1;
    for v in a.iter_mut() {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        *v = (x >> 11) as f64 / (1u64 << 53) as f64;
    }
    let (m, c) = (0.999_999_9_f64, 0.000_000_1_f64);
    for _ in 0..rounds {
        // Bounded: v -> v*m + c keeps v in [0, 1].
        for v in a.iter_mut() {
            *v = v.mul_add(m, c);
            *v = v.mul_add(m, c * 0.5);
        }
    }
    let mut h = 0xcbf29ce484222325u64;
    for v in a {
        h = (h ^ v.to_bits()).wrapping_mul(0x100000001b3);
    }
    h
}

#[cfg(target_arch = "x86_64")]
#[target_feature(enable = "avx512f,avx512dq,avx512vl,fma,avx2")]
unsafe fn fma_avx512(seed: u64, rounds: usize) -> u64 {
    fma_body(seed, rounds)
}

#[cfg(target_arch = "x86_64")]
#[target_feature(enable = "avx2,fma")]
unsafe fn fma_avx2(seed: u64, rounds: usize) -> u64 {
    fma_body(seed, rounds)
}

fn fma_block(isa: Isa, seed: u64, rounds: usize) -> u64 {
    #[cfg(target_arch = "x86_64")]
    unsafe {
        match isa {
            Isa::Avx512 => return fma_avx512(seed, rounds),
            Isa::Avx2 => return fma_avx2(seed, rounds),
            Isa::Scalar => {}
        }
    }
    fma_body(seed, rounds)
}

/// Integer multiply/rotate chains: hits the integer multipliers and the
/// branch-free ALU paths.
fn int_block(seed: u64, n: usize) -> u64 {
    let mut s = [seed, seed ^ 0x9E3779B97F4A7C15, seed.rotate_left(17), !seed];
    for i in 0..n {
        for (k, v) in s.iter_mut().enumerate() {
            *v = v.wrapping_mul(0x2545F4914F6CDD1D).rotate_left((k as u32 * 7 + i as u32) & 63) ^ (i as u64);
        }
        s.rotate_left(1);
    }
    s.iter().fold(0, |a, b| a ^ b)
}

/// Pseudo-random read-modify-write walk over a buffer bigger than L2.
fn mem_block(buf: &mut [u64], seed: u64, steps: usize) -> u64 {
    let n = buf.len();
    for (i, w) in buf.iter_mut().enumerate() {
        *w = (i as u64).wrapping_mul(0x9E3779B97F4A7C15) ^ seed;
    }
    let mut idx = (seed as usize) % n;
    let mut acc = seed;
    for _ in 0..steps {
        let v = buf[idx];
        acc = acc.wrapping_add(v).rotate_left(5);
        buf[idx] = v ^ acc;
        idx = (v as usize ^ (acc as usize)) % n;
    }
    acc ^ buf.iter().step_by(4099).fold(0, |a, b| a ^ b)
}

#[derive(Clone, Copy)]
pub struct Work {
    pub isa: Isa,
    pub fma_rounds: usize,
    pub int_iters: usize,
    pub mem_steps: usize,
}

impl Default for Work {
    fn default() -> Self {
        // About 20–40 ms per block on a Zen 4 core.
        Work { isa: best_isa(), fma_rounds: 600, int_iters: 400_000, mem_steps: 300_000 }
    }
}

pub fn block(w: &Work, buf: &mut [u64], seed: u64) -> [u64; 3] {
    [fma_block(w.isa, seed, w.fma_rounds), int_block(seed, w.int_iters), mem_block(buf, seed, w.mem_steps)]
}

/// The golden results of `f` for every seed, computed twice: two runs that
/// differ mean the CPU is already unstable.
fn reference(mut f: impl FnMut(u64) -> [u64; 3]) -> Result<Vec<[u64; 3]>, String> {
    let a: Vec<[u64; 3]> = (0..SEEDS as u64).map(|s| f(s * 7919 + 1)).collect();
    let b: Vec<[u64; 3]> = (0..SEEDS as u64).map(|s| f(s * 7919 + 1)).collect();
    if a != b {
        return Err("reference results differ between two runs at light load: the CPU is already unstable".into());
    }
    Ok(a)
}

pub fn golden(w: &Work) -> Result<Vec<[u64; 3]>, String> {
    let mut buf = vec![0u64; MEM_WORDS];
    reference(|seed| block(w, &mut buf, seed))
}

/// The workload of the single-core phases (`--load heavy|light`). The
/// all-core phase always runs [`Work`] (heavy).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum LoadMode {
    /// The all-core blocks (AVX-512/AVX2 FMA, integer, 8 MiB walk), back
    /// to back.
    Heavy,
    /// [`LightWork`] blocks in [`Bursts`]: bursty single-thread scalar/SSE
    /// work with idle gaps, at the top of the boost curve.
    #[default]
    Light,
}

impl FromStr for LoadMode {
    type Err = String;
    fn from_str(s: &str) -> Result<Self, String> {
        match s {
            "heavy" => Ok(LoadMode::Heavy),
            "light" => Ok(LoadMode::Light),
            other => Err(format!("--load must be heavy or light, not \"{other}\"")),
        }
    }
}

/// The light workload's block sizes.
#[derive(Clone, Copy)]
pub struct LightWork {
    pub fft_rounds: usize,
    pub int_iters: usize,
    pub l1_steps: usize,
}

impl Default for LightWork {
    fn default() -> Self {
        // About 0.1 ms per block on a Zen 4 core (8500G, release): even a
        // 1 ms burst checks a few blocks.
        LightWork { fft_rounds: 200, int_iters: 12_000, l1_steps: 12_000 }
    }
}

/// A 64-point complex FFT (radix-2, decimation in frequency, scaled by
/// 1/√2 a stage so it is orthonormal and the values stay bounded) applied
/// `rounds` times, with a short divide/square-root step between rounds:
/// scalar/SSE2 multiply, add, divide and square root, all correctly
/// rounded, so the result is exact and repeatable, like Prime95's small
/// FFTs. No FMA and no wide vectors: the light load stays off the units
/// that pull the clock down.
fn light_fft(seed: u64, rounds: usize) -> u64 {
    let (mut re, mut im) = ([0f64; FFT_N], [0f64; FFT_N]);
    let mut x = seed | 1;
    for v in re.iter_mut().chain(im.iter_mut()) {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        *v = (x >> 11) as f64 / (1u64 << 52) as f64 - 1.0;
    }
    // Twiddles e^(-2πik/N) from a rotation recurrence: deterministic, no libm.
    let (mut tw_re, mut tw_im) = ([0f64; FFT_N / 2], [0f64; FFT_N / 2]);
    let (c, s) = (0.995_184_726_672_196_9_f64, -0.098_017_140_329_560_6_f64); // cos, -sin of 2π/64
    let (mut wr, mut wi) = (1.0f64, 0.0f64);
    for k in 0..FFT_N / 2 {
        tw_re[k] = wr;
        tw_im[k] = wi;
        (wr, wi) = (wr * c - wi * s, wr * s + wi * c);
    }
    let scale = std::f64::consts::FRAC_1_SQRT_2;
    let mut acc = 1.0f64;
    for r in 0..rounds {
        let mut len = FFT_N;
        while len >= 2 {
            let (half, step) = (len / 2, FFT_N / len);
            for start in (0..FFT_N).step_by(len) {
                for k in 0..half {
                    let (a, b) = (start + k, start + k + half);
                    let (wr, wi) = (tw_re[k * step], tw_im[k * step]);
                    let (dr, di) = (re[a] - re[b], im[a] - im[b]);
                    re[a] = (re[a] + re[b]) * scale;
                    im[a] = (im[a] + im[b]) * scale;
                    re[b] = (dr * wr - di * wi) * scale;
                    im[b] = (dr * wi + di * wr) * scale;
                }
            }
            len /= 2;
        }
        // Bounded: sqrt(|·|) + 0.5 settles near 1.4 whatever comes in.
        acc = (acc / (1.0 + re[r % FFT_N].abs()) + im[(r * 7) % FFT_N]).abs().sqrt() + 0.5;
    }
    let mut h = 0xcbf29ce484222325u64 ^ acc.to_bits();
    for v in re.iter().chain(im.iter()) {
        h = (h ^ v.to_bits()).wrapping_mul(0x100000001b3);
    }
    h
}

/// Integer multiply, rotate, divide and remainder: the divider too, which
/// the heavy integer block does not touch.
fn light_int(seed: u64, n: usize) -> u64 {
    let (mut a, mut b) = (seed | 1, seed ^ 0x9E3779B97F4A7C15);
    for i in 0..n {
        a = a.wrapping_mul(0x2545F4914F6CDD1D).rotate_left(23) ^ b;
        let d = (b >> 32) | 1;
        b = b.wrapping_add(a / d).wrapping_add(i as u64) ^ (a % d).rotate_left(11);
    }
    a ^ b.rotate_left(7)
}

/// One light block: the FFT's, the integer chain's and an L1
/// read-modify-write walk's results.
pub fn light_block(w: &LightWork, buf: &mut [u64], seed: u64) -> [u64; 3] {
    [light_fft(seed, w.fft_rounds), light_int(seed, w.int_iters), mem_block(buf, seed, w.l1_steps)]
}

pub fn light_golden(w: &LightWork) -> Result<Vec<[u64; 3]>, String> {
    let mut buf = [0u64; L1_WORDS];
    reference(|seed| light_block(w, &mut buf, seed))
}

/// Burst lengths of the light workload, ms: from a few blocks to a second
/// of steady load.
const BURST_MS: [u64; 7] = [1, 3, 10, 30, 100, 300, 1000];
/// Idle gaps between bursts, ms: none (back to back), short ones the core
/// sleeps through in a shallow C-state, and long ones that let it reach
/// its deepest state and drop its clock before the next burst wakes it.
const GAP_MS: [u64; 8] = [0, 1, 2, 5, 15, 50, 150, 400];

/// The light workload's burst/idle schedule: a seeded (splitmix64), so
/// repeatable, sequence of (burst, gap) lengths drawn from [`BURST_MS`]
/// and [`GAP_MS`].
pub struct Bursts {
    state: u64,
}

impl Bursts {
    pub fn new(seed: u64) -> Bursts {
        Bursts { state: seed ^ 0x6A09E667F3BCC909 }
    }

    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9E3779B97F4A7C15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58476D1CE4E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D049BB133111EB);
        z ^ (z >> 31)
    }

    /// The next (burst, idle gap).
    pub fn next_pair(&mut self) -> (Duration, Duration) {
        let r = self.next_u64();
        let burst = BURST_MS[(r % BURST_MS.len() as u64) as usize];
        let gap = GAP_MS[((r >> 32) % GAP_MS.len() as u64) as usize];
        (Duration::from_millis(burst), Duration::from_millis(gap))
    }
}

pub fn pin(cpu: u32) {
    #[cfg(test)]
    tests::break_down(cpu);
    unsafe {
        let mut set: libc::cpu_set_t = std::mem::zeroed();
        libc::CPU_SET(cpu as usize, &mut set);
        libc::sched_setaffinity(0, std::mem::size_of::<libc::cpu_set_t>(), &set);
    }
}

/// A worker looks for its stop between blocks, a few ms apart at most (the
/// light load idles for 0.4 s): one that takes this long hangs.
const HANG: Duration = Duration::from_secs(if cfg!(test) { 3 } else { 10 });

#[derive(Default)]
pub struct Counters {
    pub blocks: AtomicU64,
    pub errors: AtomicU64,
}

/// Run blocks pinned to `cpu` until `stop`, counting into `c`.
pub fn worker(cpu: u32, w: Work, gold: Arc<Vec<[u64; 3]>>, c: Arc<Counters>, stop: Arc<AtomicBool>, inject: bool) {
    pin(cpu);
    let mut buf = vec![0u64; MEM_WORDS];
    let mut i = (cpu as usize * 5) % SEEDS;
    while !stop.load(Ordering::Relaxed) {
        let seed = i as u64 * 7919 + 1;
        let mut r = block(&w, &mut buf, seed);
        if inject && i % 7 == 3 {
            r[0] ^= 1;
        }
        c.blocks.fetch_add(1, Ordering::Relaxed);
        if r != gold[i] {
            c.errors.fetch_add(1, Ordering::Relaxed);
        }
        i = (i + 1) % SEEDS;
    }
}

/// The light workload pinned to `cpu` until `stop`: bursts of
/// [`light_block`]s, each checked against `gold`, with idle gaps between
/// them ([`Bursts`], seeded by the CPU number).
pub fn light_worker(cpu: u32, w: LightWork, gold: Arc<Vec<[u64; 3]>>, c: Arc<Counters>, stop: Arc<AtomicBool>, inject: bool) {
    pin(cpu);
    let mut buf = [0u64; L1_WORDS];
    let mut bursts = Bursts::new(cpu as u64);
    let mut i = (cpu as usize * 5) % SEEDS;
    while !stop.load(Ordering::Relaxed) {
        let (burst, gap) = bursts.next_pair();
        let t = Instant::now();
        loop {
            let seed = i as u64 * 7919 + 1;
            let mut r = light_block(&w, &mut buf, seed);
            if inject && i % 7 == 3 {
                r[0] ^= 1;
            }
            c.blocks.fetch_add(1, Ordering::Relaxed);
            if r != gold[i] {
                c.errors.fetch_add(1, Ordering::Relaxed);
            }
            i = (i + 1) % SEEDS;
            if stop.load(Ordering::Relaxed) || t.elapsed() >= burst {
                break;
            }
        }
        if !gap.is_zero() && !stop.load(Ordering::Relaxed) {
            std::thread::sleep(gap);
        }
    }
}

#[derive(Clone, Debug, Serialize)]
pub struct CoreResult {
    pub core: u32,
    pub cpus: Vec<u32>,
    pub blocks: u64,
    pub errors: u64,
    pub seconds: f64,
}

#[derive(Clone, Debug, Serialize)]
pub struct Progress {
    pub t: f64,
    pub phase: String,
    pub blocks: u64,
    pub errors: u64,
    pub blocks_per_s: f64,
    pub cores: Vec<CoreResult>,
    pub done: bool,
    pub passed: Option<bool>,
    pub isa: Isa,
    pub message: Option<String>,
    /// Unix time this phase began (for the done line: when the load
    /// ended), so a reader can tell the light-load reference phase and
    /// each per-core phase apart from the samples it took meanwhile.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub phase_started: Option<f64>,
    /// The workload of this phase: `heavy` for the all-core phase, the
    /// plan's [`Plan::core_load`] for a single-core one. Not on the
    /// reference and done lines.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub load: Option<LoadMode>,
}

pub struct Plan {
    /// (core id, its logical CPUs)
    pub cores: Vec<(u32, Vec<u32>)>,
    pub seconds: f64,
    pub per_core: bool,
    pub per_core_seconds: f64,
    pub inject_fault: bool,
    /// The single-core phases' workload ([`LoadMode::Light`] by default).
    pub core_load: LoadMode,
}

/// Run the test, calling `report` about once a second.
pub fn run(plan: &Plan, stop: Arc<AtomicBool>, mut report: impl FnMut(&Progress)) -> Progress {
    let w = Work::default();
    let lw = LightWork::default();
    let t0 = Instant::now();
    let base = |phase: &str| Progress {
        t: 0.0,
        phase: phase.into(),
        blocks: 0,
        errors: 0,
        blocks_per_s: 0.0,
        cores: vec![],
        done: false,
        passed: None,
        isa: w.isa,
        message: None,
        phase_started: None,
        load: None,
    };
    let reference_started = crate::util::now();
    report(&Progress { phase_started: Some(reference_started), ..base("reference") });
    // Golden values for the workloads this plan runs.
    let single = plan.per_core && plan.per_core_seconds > 0.0;
    let need_heavy = plan.seconds > 0.0 || (single && plan.core_load == LoadMode::Heavy);
    let need_light = single && plan.core_load == LoadMode::Light;
    let golds = (if need_heavy { golden(&w) } else { Ok(vec![]) }).and_then(|h| Ok((h, if need_light { light_golden(&lw)? } else { vec![] })));
    let (gold, light_gold) = match golds {
        Ok((h, l)) => (Arc::new(h), Arc::new(l)),
        Err(e) => {
            let mut p = base("reference");
            p.phase_started = Some(reference_started);
            p.done = true;
            p.passed = Some(false);
            p.errors = 1;
            p.message = Some(e);
            report(&p);
            return p;
        }
    };
    // Phases: all threads at once, then (optionally) each core alone, where
    // single-core boost runs the highest clocks and lowest voltage margin.
    let mut phases: Vec<(String, Vec<(u32, Vec<u32>)>, f64)> = vec![("all cores".into(), plan.cores.clone(), plan.seconds)];
    if plan.per_core {
        for c in &plan.cores {
            phases.push((format!("core {}", c.0), vec![c.clone()], plan.per_core_seconds));
        }
    }
    let mut totals: Vec<CoreResult> =
        plan.cores.iter().map(|(core, cpus)| CoreResult { core: *core, cpus: cpus.clone(), blocks: 0, errors: 0, seconds: 0.0 }).collect();
    let mut last = base("all cores");
    for (name, cores, secs) in phases {
        if stop.load(Ordering::Relaxed) || secs <= 0.0 {
            continue;
        }
        let all = name == "all cores";
        let load = if all { LoadMode::Heavy } else { plan.core_load };
        let pstop = Arc::new(AtomicBool::new(false));
        let mut handles = Vec::new();
        let mut per: Vec<(u32, Arc<Counters>)> = Vec::new();
        for (core, cpus) in &cores {
            // In the per-core phase only the first thread runs, so the core
            // gets its full single-thread boost.
            let use_cpus: Vec<u32> = if all { cpus.clone() } else { cpus.iter().take(1).copied().collect() };
            let c = Arc::new(Counters::default());
            per.push((*core, c.clone()));
            for cpu in use_cpus {
                let counters = c.clone();
                let (c, s) = (c.clone(), pstop.clone());
                let inject = plan.inject_fault;
                let worker = match load {
                    LoadMode::Heavy => {
                        let g = gold.clone();
                        std::thread::spawn(move || worker(cpu, w, g, c, s, inject))
                    }
                    LoadMode::Light => {
                        let g = light_gold.clone();
                        std::thread::spawn(move || light_worker(cpu, lw, g, c, s, inject))
                    }
                };
                handles.push((counters, worker));
            }
        }
        let ps = Instant::now();
        let phase_started = crate::util::now();
        let mut prev_blocks = 0;
        let mut prev_t = 0.0;
        while ps.elapsed().as_secs_f64() < secs && !stop.load(Ordering::Relaxed) && !handles.iter().all(|(_, h)| h.is_finished()) {
            std::thread::sleep(Duration::from_millis(250));
            let el = ps.elapsed().as_secs_f64();
            if el - prev_t < 1.0 && el < secs {
                continue;
            }
            let blocks: u64 = per.iter().map(|(_, c)| c.blocks.load(Ordering::Relaxed)).sum();
            let mut p = base(&name);
            p.phase_started = Some(phase_started);
            p.load = Some(load);
            p.t = t0.elapsed().as_secs_f64();
            p.blocks_per_s = (blocks - prev_blocks) as f64 / (el - prev_t).max(0.001);
            prev_blocks = blocks;
            prev_t = el;
            p.cores = totals
                .iter()
                .map(|tot| {
                    let mut r = tot.clone();
                    if let Some((_, c)) = per.iter().find(|(id, _)| *id == tot.core) {
                        r.blocks += c.blocks.load(Ordering::Relaxed);
                        r.errors += c.errors.load(Ordering::Relaxed);
                    }
                    r
                })
                .collect();
            p.blocks = p.cores.iter().map(|c| c.blocks).sum();
            p.errors = p.cores.iter().map(|c| c.errors).sum();
            report(&p);
            last = p;
        }
        pstop.store(true, Ordering::Relaxed);
        // One that died of a panic or does not come back got an index or a
        // loop count wrong: an error of its core like any other.
        let late = Instant::now() + HANG;
        for (c, h) in handles {
            while !h.is_finished() && Instant::now() < late {
                std::thread::sleep(Duration::from_millis(5));
            }
            if !h.is_finished() || h.join().is_err() {
                c.errors.fetch_add(1, Ordering::Relaxed);
            }
        }
        let el = ps.elapsed().as_secs_f64();
        for (core, c) in &per {
            if let Some(t) = totals.iter_mut().find(|t| t.core == *core) {
                t.blocks += c.blocks.load(Ordering::Relaxed);
                t.errors += c.errors.load(Ordering::Relaxed);
                t.seconds += el;
            }
        }
    }
    let mut p = base("done");
    p.phase_started = Some(crate::util::now());
    p.t = t0.elapsed().as_secs_f64();
    p.cores = totals;
    p.blocks = p.cores.iter().map(|c| c.blocks).sum();
    p.errors = p.cores.iter().map(|c| c.errors).sum();
    p.blocks_per_s = last.blocks_per_s;
    p.done = true;
    // Too short a run tests nothing, which is no pass either.
    let cut = stop.load(Ordering::Relaxed) || (p.blocks == 0 && p.errors == 0);
    p.passed = Some(p.errors == 0 && !cut);
    if cut {
        p.message = Some("stopped before the end".into());
    } else if p.errors > 0 {
        let bad: Vec<String> = p.cores.iter().filter(|c| c.errors > 0).map(|c| format!("core {}", c.core)).collect();
        p.message = Some(format!("computation errors on {}: reduce the undervolt (Curve Optimizer) there", bad.join(", ")));
    }
    report(&p);
    p
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deterministic_and_detects_faults() {
        let w = Work { isa: best_isa(), fma_rounds: 4, int_iters: 1000, mem_steps: 1000 };
        let mut buf = vec![0u64; 4096];
        assert_eq!(block(&w, &mut buf, 5), block(&w, &mut buf, 5));
        assert_ne!(block(&w, &mut buf, 5), block(&w, &mut buf, 6));
        // Scalar and SIMD builds of the same chain must agree bit-for-bit
        // (FMA is fused in both).
        let s = Work { isa: Isa::Scalar, ..w };
        if w.isa != Isa::Scalar {
            assert_eq!(fma_block(w.isa, 9, 3), fma_block(s.isa, 9, 3));
        }
    }

    #[test]
    fn short_run_with_injected_fault_fails() {
        let plan = Plan {
            cores: vec![(0, vec![0])],
            seconds: 1.5,
            per_core: false,
            per_core_seconds: 0.0,
            inject_fault: true,
            core_load: LoadMode::Light,
        };
        let mut seen: Vec<(String, Option<f64>)> = Vec::new();
        let mut loads = Vec::new();
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |p| {
            seen.push((p.phase.clone(), p.phase_started));
            loads.push((p.phase.clone(), p.load));
        });
        assert_eq!(r.passed, Some(false));
        assert!(r.errors > 0);
        // The all-core phase is always the heavy load, whatever core_load says.
        assert!(loads.iter().any(|(n, _)| n == "all cores"));
        assert!(loads.iter().all(|(n, l)| (n == "all cores") == (*l == Some(LoadMode::Heavy))), "{loads:?}");
        // Every line says when its phase began: the reference phase first,
        // then the load, then its end on the done line.
        let at = |name: &str| seen.iter().find(|(n, _)| n == name).and_then(|(_, s)| *s).unwrap();
        assert!(seen.iter().all(|(_, s)| s.is_some()), "{seen:?}");
        assert!(at("reference") <= at("all cores"));
        assert!(at("all cores") + 1.0 <= at("done"));
    }

    #[test]
    fn light_blocks_are_deterministic_and_seed_dependent() {
        let w = LightWork { fft_rounds: 3, int_iters: 500, l1_steps: 500 };
        let mut buf = [0u64; L1_WORDS];
        let a = light_block(&w, &mut buf, 5);
        assert_eq!(a, light_block(&w, &mut buf, 5));
        let b = light_block(&w, &mut buf, 6);
        // Every part depends on the seed, so a flipped bit in any of them
        // shows.
        assert!(a.iter().zip(&b).all(|(x, y)| x != y), "{a:x?} {b:x?}");
        // The golden table: one entry per seed, all different.
        let g = light_golden(&w).unwrap();
        assert_eq!(g.len(), SEEDS);
        assert!(g.windows(2).all(|p| p[0] != p[1]));
        // The FFT keeps its values bounded (orthonormal): hundreds of
        // rounds stay finite and still repeat exactly.
        assert_eq!(light_fft(9, 400), light_fft(9, 400));
        assert_ne!(light_fft(9, 400), light_fft(9, 401));
        // Changing the size changes the answer: the counts are honoured.
        assert_ne!(light_block(&w, &mut buf, 5), light_block(&LightWork { int_iters: 501, ..w }, &mut buf, 5));
    }

    #[test]
    fn bursts_repeat_and_vary() {
        let take = |seed: u64| {
            let mut b = Bursts::new(seed);
            (0..200).map(|_| b.next_pair()).collect::<Vec<_>>()
        };
        let s = take(3);
        assert_eq!(s, take(3), "same seed, same schedule");
        assert_ne!(s, take(4), "each core its own schedule");
        let bursts: std::collections::BTreeSet<_> = s.iter().map(|p| p.0).collect();
        let gaps: std::collections::BTreeSet<_> = s.iter().map(|p| p.1).collect();
        // Every burst and gap length turns up: short and long bursts,
        // back-to-back blocks and gaps long enough for a deep idle state.
        assert_eq!(bursts.len(), BURST_MS.len());
        assert_eq!(gaps.len(), GAP_MS.len());
        assert!(gaps.contains(&Duration::ZERO) && gaps.contains(&Duration::from_millis(400)));
        assert!(s.iter().all(|(b, g)| *b >= Duration::from_millis(1) && *b <= Duration::from_secs(1) && *g <= Duration::from_millis(400)));
    }

    #[test]
    fn load_mode_parses_and_serializes() {
        assert_eq!("light".parse::<LoadMode>(), Ok(LoadMode::Light));
        assert_eq!("heavy".parse::<LoadMode>(), Ok(LoadMode::Heavy));
        assert!("medium".parse::<LoadMode>().unwrap_err().contains("heavy or light"));
        assert_eq!(LoadMode::default(), LoadMode::Light);
        assert_eq!(serde_json::to_value(LoadMode::Heavy).unwrap(), serde_json::json!("heavy"));
    }

    /// CPU numbers on which a worker breaks down ([`pin`]).
    const PANICS: u32 = 9990;
    const HANGS: u32 = 9991;

    pub(super) fn break_down(cpu: u32) {
        match cpu {
            PANICS => panic!("as over an index that came out wrong"),
            HANGS => loop {
                std::thread::sleep(Duration::from_secs(1));
            },
            _ => {}
        }
    }

    // An index or a loop count that comes out wrong is a fault of the core
    // like any other. A worker that panicked over one was passed over, and
    // the run called the core stable; one that hung kept it from ending.
    #[test]
    fn a_worker_that_breaks_down_is_an_error_of_its_core() {
        for (broken, core_load) in [(PANICS, LoadMode::Light), (PANICS, LoadMode::Heavy), (HANGS, LoadMode::Light)] {
            let plan = Plan { cores: vec![(0, vec![0]), (1, vec![broken])], seconds: 0.0, per_core: true, per_core_seconds: 0.5, inject_fault: false, core_load };
            let r = run(&plan, Arc::new(AtomicBool::new(false)), |_| {});
            assert_eq!((r.passed, r.cores[0].errors, r.cores[1].errors), (Some(false), 0, 1), "{:?}", r.message);
            assert!(r.message.unwrap().contains("core 1"));
        }
    }

    #[test]
    fn a_run_that_tested_nothing_is_no_pass() {
        // No phase has any length, so nothing is loaded.
        let plan = Plan { cores: vec![(0, vec![0])], seconds: 0.0, per_core: false, per_core_seconds: 0.0, inject_fault: false, core_load: LoadMode::Light };
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |_| {});
        assert_eq!((r.blocks, r.passed), (0, Some(false)));
        // What the CLI and the daemon take for "no verdict".
        assert_eq!(r.message.as_deref(), Some("stopped before the end"));
    }

    fn single_core(core_load: LoadMode, inject_fault: bool) -> (Progress, Vec<Progress>) {
        // The optimizer's step: one core alone, no all-core phase.
        let plan = Plan { cores: vec![(0, vec![0])], seconds: 0.0, per_core: true, per_core_seconds: 1.5, inject_fault, core_load };
        let mut seen = Vec::new();
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |p| seen.push(p.clone()));
        (r, seen)
    }

    #[test]
    fn light_single_core_run_passes_through_idle_gaps() {
        let (r, seen) = single_core(LoadMode::Light, false);
        assert_eq!(r.passed, Some(true), "{:?}", r.message);
        assert_eq!(r.errors, 0);
        assert!(r.blocks > 0);
        let loaded: Vec<&Progress> = seen.iter().filter(|p| p.phase == "core 0").collect();
        assert!(!loaded.is_empty());
        assert!(loaded.iter().all(|p| p.load == Some(LoadMode::Light)));
        // The reference and done lines carry no workload; no all-core phase ran.
        assert!(seen.iter().filter(|p| p.phase != "core 0").all(|p| p.load.is_none()));
        assert!(!seen.iter().any(|p| p.phase == "all cores"));
    }

    #[test]
    fn light_single_core_run_with_injected_fault_fails() {
        let (r, _) = single_core(LoadMode::Light, true);
        assert_eq!(r.passed, Some(false));
        assert!(r.errors > 0);
        assert_eq!(r.cores[0].errors, r.errors);
        assert!(r.message.as_deref().unwrap_or("").contains("core 0"), "{:?}", r.message);
    }

    #[test]
    fn heavy_single_core_run_stays_selectable() {
        let (r, seen) = single_core(LoadMode::Heavy, true);
        assert_eq!(r.passed, Some(false));
        assert!(r.errors > 0);
        assert!(seen.iter().filter(|p| p.phase == "core 0").all(|p| p.load == Some(LoadMode::Heavy)));
    }
}
