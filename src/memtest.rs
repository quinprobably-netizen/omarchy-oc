//! Memory (DRAM) stability test with error detection.
//!
//! A DIMM run above its rated speed (EXPO / manual) can pass every CPU and
//! GPU test and still flip a bit now and then: memory errors are the
//! commonest source of silent corruption. This test fills a large buffer
//! with well-known patterns and reads every word back:
//!
//! * own address (and its inverse): every word holds its own address, so a
//!   fault in the address lines or a write landing in the wrong place shows;
//! * walking ones and walking zeros: one bit set (cleared) per word, moving
//!   one lane each word, for stuck and coupled data lines;
//! * random: a counter-based hash of the word index and a per-pass seed, so
//!   the verify sweep regenerates the value without storing it;
//! * moving inversions: fill with a pattern, then ascending read-check-write
//!   its inverse, descending read-check-write it back, and a final check.
//!
//! One thread per logical CPU, each pinned and owning its own part of the
//! buffer. Fills use non-temporal (streaming) stores, which go to DRAM
//! without allocating cache lines, and the buffer is far bigger than the
//! L3, so the verify reads come from DRAM too. A single wrong word fails
//! the test; the first few are kept with their address and pattern.
//!
//! # Not destabilising the desktop
//!
//! The buffer is sized from `MemAvailable` ([`size_mib`]): 70 % of it, and
//! never closer than [`margin_mib`] (2 GiB, or 1/8 of RAM if more) to what
//! is available, so the desktop and a running llama-server keep their
//! working set. It is not `mlock`ed: a locked buffer cannot be reclaimed,
//! so under pressure the kernel would kill someone else instead. Instead
//! the tester makes itself the OOM killer's first choice
//! ([`prefer_oom_kill`]), and stops early, with no verdict, when free
//! memory falls under [`RUN_FLOOR_MIB`] while it runs (another program
//! needed it).

use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Share of `MemAvailable` the test takes by default.
pub const SHARE: f64 = 0.70;
/// Headroom always left free at the start, MiB (at least; see [`margin_mib`]).
pub const MIN_MARGIN_MIB: u64 = 2048;
/// Smallest useful test buffer, MiB: below this the run says nothing about
/// the DIMM (most of it would be cache).
pub const MIN_TEST_MIB: u64 = 256;
/// While the test runs: stop (no verdict) when `MemAvailable` falls under this.
pub const RUN_FLOOR_MIB: u64 = 1024;
/// Error records kept (the count goes on).
pub const MAX_ERROR_RECORDS: usize = 8;
/// Words per block: the stop flag and the byte counters are updated per
/// block (1 MiB).
const BLOCK_WORDS: usize = 1 << 17;
/// Thread parts start on a 2 MiB boundary (huge-page aligned).
const PART_ALIGN_WORDS: usize = (2 << 20) / 8;

/// The test patterns, in the order each pass runs them.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Pattern {
    OwnAddress,
    OwnAddressInverse,
    WalkingOnes,
    WalkingZeros,
    Random,
    MovingInversions,
}

pub const PATTERNS: [Pattern; 6] =
    [Pattern::OwnAddress, Pattern::OwnAddressInverse, Pattern::WalkingOnes, Pattern::WalkingZeros, Pattern::Random, Pattern::MovingInversions];

impl Pattern {
    pub fn name(self) -> &'static str {
        match self {
            Pattern::OwnAddress => "own address",
            Pattern::OwnAddressInverse => "own address inverse",
            Pattern::WalkingOnes => "walking ones",
            Pattern::WalkingZeros => "walking zeros",
            Pattern::Random => "random",
            Pattern::MovingInversions => "moving inversions",
        }
    }
}

/// A fast, well-mixed hash of `x` (the splitmix64 finaliser).
#[inline(always)]
pub fn mix(mut x: u64) -> u64 {
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d049bb133111eb);
    x ^ (x >> 31)
}

/// The word `pattern` stores at byte address `addr` (word index `idx` in
/// its thread's part) in a pass seeded with `seed`. Moving inversions
/// starts from the constant `mix(seed)` (see [`moving_inversions`]).
#[inline(always)]
pub fn expected(pattern: Pattern, seed: u64, idx: u64, addr: u64) -> u64 {
    match pattern {
        Pattern::OwnAddress => addr,
        Pattern::OwnAddressInverse => !addr,
        Pattern::WalkingOnes => 1u64.rotate_left(((idx.wrapping_add(seed)) & 63) as u32),
        Pattern::WalkingZeros => !1u64.rotate_left(((idx.wrapping_add(seed)) & 63) as u32),
        Pattern::Random => mix(idx.wrapping_mul(0x9E3779B97F4A7C15) ^ seed),
        Pattern::MovingInversions => mix(seed),
    }
}

/// One wrong word: where, which pattern, what was read.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct MemError {
    /// Virtual address of the word, hex.
    pub addr: String,
    /// Offset into the test buffer, MiB.
    pub offset_mib: f64,
    pub pattern: &'static str,
    pub expected: String,
    pub actual: String,
    /// The bits that differ (expected XOR actual), hex.
    pub flipped: String,
    /// The pass it happened in (0 = first).
    pub pass: u64,
}

/// Where a thread reports to: its byte count and passes, and the run's
/// shared error count and records.
pub struct Shared {
    pub errors: AtomicU64,
    pub records: Mutex<Vec<MemError>>,
    /// The start of the whole test buffer, for `offset_mib`.
    pub base: u64,
}

impl Shared {
    pub fn new(base: u64) -> Shared {
        Shared { errors: AtomicU64::new(0), records: Mutex::new(Vec::new()), base }
    }

    fn report(&self, addr: u64, pattern: Pattern, expected: u64, actual: u64, pass: u64) {
        self.errors.fetch_add(1, Ordering::Relaxed);
        if let Ok(mut r) = self.records.lock()
            && r.len() < MAX_ERROR_RECORDS
        {
            r.push(MemError {
                addr: format!("{addr:#x}"),
                offset_mib: crate::util::round1(addr.saturating_sub(self.base) as f64 / (1u64 << 20) as f64),
                pattern: pattern.name(),
                expected: format!("{expected:#018x}"),
                actual: format!("{actual:#018x}"),
                flipped: format!("{:#018x}", expected ^ actual),
                pass,
            });
        }
    }
}

#[derive(Default)]
pub struct ThreadCounters {
    /// Bytes written plus bytes read.
    pub bytes: AtomicU64,
    /// Whole passes (every pattern once over the part).
    pub passes: AtomicU64,
    /// The pattern in hand (index into [`PATTERNS`]).
    pub pattern: AtomicU64,
    /// The part is mapped in (touched once): the test proper runs.
    pub ready: AtomicBool,
}

/// A streaming store: to DRAM without allocating a cache line.
#[inline(always)]
fn nt_store(p: *mut u64, v: u64) {
    #[cfg(target_arch = "x86_64")]
    unsafe {
        // SAFETY: `p` points into the caller's slice (an aligned u64).
        core::arch::x86_64::_mm_stream_si64(p as *mut i64, v as i64)
    }
    #[cfg(not(target_arch = "x86_64"))]
    unsafe {
        p.write_volatile(v)
    }
}

#[inline(always)]
fn store_fence() {
    #[cfg(target_arch = "x86_64")]
    unsafe {
        // SAFETY: sfence has no preconditions.
        core::arch::x86_64::_mm_sfence()
    }
}

/// What one sweep needs: the part, the pass's seed, where to count, and
/// when to give up.
pub struct Sweep<'a> {
    pub buf: &'a mut [u64],
    pub seed: u64,
    pub pass: u64,
    pub shared: &'a Shared,
    pub bytes: &'a AtomicU64,
    pub stop: &'a AtomicBool,
}

impl Sweep<'_> {
    fn stopped(&self) -> bool {
        self.stop.load(Ordering::Relaxed)
    }

    /// Fill the part with `pattern`. False when stopped part-way.
    pub fn fill(&mut self, pattern: Pattern) -> bool {
        let base = self.buf.as_ptr() as u64;
        let n = self.buf.len();
        let p = self.buf.as_mut_ptr();
        let mut i = 0;
        while i < n {
            if self.stopped() {
                store_fence();
                return false;
            }
            let end = (i + BLOCK_WORDS).min(n);
            for j in i..end {
                let v = expected(pattern, self.seed, j as u64, base + (j as u64) * 8);
                // SAFETY: j < n, inside the part.
                nt_store(unsafe { p.add(j) }, v);
            }
            self.bytes.fetch_add(((end - i) * 8) as u64, Ordering::Relaxed);
            i = end;
        }
        store_fence();
        true
    }

    /// Check every word against `pattern`; mismatches are reported.
    /// Returns the mismatch count, None when stopped part-way.
    pub fn verify(&mut self, pattern: Pattern) -> Option<u64> {
        // The compiler must read memory back, not reuse what it computed
        // for the fill.
        let (stop, shared, bytes, seed, pass) = (self.stop, self.shared, self.bytes, self.seed, self.pass);
        let buf: &mut [u64] = std::hint::black_box(&mut *self.buf);
        let base = buf.as_ptr() as u64;
        let mut bad = 0;
        let mut i = 0;
        while i < buf.len() {
            if stop.load(Ordering::Relaxed) {
                return None;
            }
            let end = (i + BLOCK_WORDS).min(buf.len());
            for (j, &got) in buf[i..end].iter().enumerate().map(|(k, w)| (i + k, w)) {
                let want = expected(pattern, seed, j as u64, base + (j as u64) * 8);
                if got != want {
                    bad += 1;
                    shared.report(base + (j as u64) * 8, pattern, want, got, pass);
                }
            }
            bytes.fetch_add(((end - i) * 8) as u64, Ordering::Relaxed);
            i = end;
        }
        Some(bad)
    }

    /// Moving inversions with the constant `p = mix(seed)`: fill p;
    /// ascending, check p and write !p; descending, check !p and write p;
    /// ascending, check p. Returns the mismatch count, None when stopped.
    pub fn moving_inversions(&mut self) -> Option<u64> {
        let pat = Pattern::MovingInversions;
        let p = expected(pat, self.seed, 0, 0);
        if !self.fill(pat) {
            return None;
        }
        std::hint::black_box(&mut *self.buf);
        let n = self.buf.len();
        let base = self.buf.as_ptr() as u64;
        let mut bad = 0;
        let mut check = |shared: &Shared, pass: u64, j: usize, got: u64, want: u64| {
            if got != want {
                bad += 1;
                shared.report(base + (j as u64) * 8, pat, want, got, pass);
            }
        };
        // Ascending: p -> !p.
        let mut i = 0;
        while i < n {
            if self.stopped() {
                return None;
            }
            let end = (i + BLOCK_WORDS).min(n);
            for j in i..end {
                let got = self.buf[j];
                check(self.shared, self.pass, j, got, p);
                self.buf[j] = !p;
            }
            self.bytes.fetch_add(((end - i) * 16) as u64, Ordering::Relaxed);
            i = end;
        }
        std::hint::black_box(&mut *self.buf);
        // Descending: !p -> p.
        let mut hi = n;
        while hi > 0 {
            if self.stopped() {
                return None;
            }
            let lo = hi.saturating_sub(BLOCK_WORDS);
            for j in (lo..hi).rev() {
                let got = self.buf[j];
                check(self.shared, self.pass, j, got, !p);
                self.buf[j] = p;
            }
            self.bytes.fetch_add(((hi - lo) * 16) as u64, Ordering::Relaxed);
            hi = lo;
        }
        std::hint::black_box(&mut *self.buf);
        let last = self.verify(pat)?;
        Some(bad + last)
    }
}

/// One thread's loop: touch its part once, then run passes of every
/// pattern until `stop`. `inject` flips one bit after the first random fill
/// (the self-test of the verifier: the run must fail).
pub fn worker(cpu: Option<u32>, buf: &mut [u64], id: u64, shared: &Shared, c: &ThreadCounters, stop: &AtomicBool, inject: bool) {
    if let Some(cpu) = cpu {
        crate::stress::pin(cpu);
    }
    // Map the part in (first touch), off the clock.
    let mut i = 0;
    while i < buf.len() && !stop.load(Ordering::Relaxed) {
        let end = (i + BLOCK_WORDS).min(buf.len());
        buf[i..end].fill(0);
        i = end;
    }
    c.ready.store(true, Ordering::Relaxed);
    let mut pass = 0u64;
    let mut injected = false;
    while !stop.load(Ordering::Relaxed) {
        for (k, &pat) in PATTERNS.iter().enumerate() {
            c.pattern.store(k as u64, Ordering::Relaxed);
            let seed = mix(pass.wrapping_mul(0x100000001b3) ^ (id << 32) ^ k as u64);
            let mut s = Sweep { buf: &mut *buf, seed, pass, shared, bytes: &c.bytes, stop };
            let ok = if pat == Pattern::MovingInversions {
                s.moving_inversions().is_some()
            } else {
                if !s.fill(pat) {
                    return;
                }
                if inject && !injected && pat == Pattern::Random {
                    injected = true;
                    let mid = s.buf.len() / 2;
                    // SAFETY: mid < len; volatile so the flip really lands.
                    unsafe {
                        let w = s.buf.as_mut_ptr().add(mid);
                        w.write_volatile(w.read_volatile() ^ (1 << 7));
                    }
                }
                s.verify(pat).is_some()
            };
            if !ok {
                return;
            }
        }
        pass += 1;
        c.passes.store(pass, Ordering::Relaxed);
    }
}

/// `MemTotal` and `MemAvailable` from `/proc/meminfo` text, MiB.
pub fn parse_meminfo(s: &str) -> Option<(u64, u64)> {
    let field = |name: &str| {
        s.lines()
            .find_map(|l| l.strip_prefix(name)?.strip_prefix(':')?.split_whitespace().next()?.parse::<u64>().ok())
            .map(|kib| kib / 1024)
    };
    Some((field("MemTotal")?, field("MemAvailable")?))
}

/// `(total, available)` MiB now.
pub fn meminfo() -> Option<(u64, u64)> {
    parse_meminfo(&std::fs::read_to_string("/proc/meminfo").ok()?)
}

/// Headroom left free at the start: [`MIN_MARGIN_MIB`], or 1/8 of RAM on a
/// bigger machine.
pub fn margin_mib(total_mib: u64) -> u64 {
    MIN_MARGIN_MIB.max(total_mib / 8)
}

/// The buffer to test, MiB, given RAM `total` and `available` now: the
/// request (`--mib`), else [`SHARE`] of what is available; never more than
/// that share nor closer than [`margin_mib`] to what is available. Err when
/// that leaves under [`MIN_TEST_MIB`].
pub fn size_mib(total_mib: u64, available_mib: u64, requested: Option<u64>) -> Result<u64, String> {
    let share = (available_mib as f64 * SHARE) as u64;
    let limit = share.min(available_mib.saturating_sub(margin_mib(total_mib)));
    if limit < MIN_TEST_MIB {
        return Err(format!(
            "not enough free memory to test: {available_mib} MiB available, the test needs {} MiB more than {MIN_TEST_MIB} MiB; close some programs",
            margin_mib(total_mib)
        ));
    }
    Ok(requested.map_or(limit, |r| r.clamp(MIN_TEST_MIB, limit)))
}

/// Make this process the OOM killer's first choice: if the system runs out
/// of memory while the test holds its buffer, the test goes, not the
/// desktop. Raising one's own score needs no privilege.
pub fn prefer_oom_kill() {
    let _ = std::fs::write("/proc/self/oom_score_adj", "1000");
}

/// The logical CPUs this process may run on.
pub fn allowed_cpus() -> Vec<u32> {
    unsafe {
        let mut set: libc::cpu_set_t = std::mem::zeroed();
        if libc::sched_getaffinity(0, std::mem::size_of::<libc::cpu_set_t>(), &mut set) != 0 {
            return Vec::new();
        }
        (0..libc::CPU_SETSIZE as usize).filter(|&c| libc::CPU_ISSET(c, &set)).map(|c| c as u32).collect()
    }
}

/// An anonymous mapping, unmapped on drop.
struct Region {
    ptr: *mut u64,
    words: usize,
}

impl Region {
    fn new(bytes: usize) -> Result<Region, String> {
        // SAFETY: a fresh private anonymous mapping; checked below.
        let p = unsafe {
            libc::mmap(std::ptr::null_mut(), bytes, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_PRIVATE | libc::MAP_ANONYMOUS, -1, 0)
        };
        if p == libc::MAP_FAILED {
            return Err(format!("cannot map {} MiB: {}", bytes >> 20, std::io::Error::last_os_error()));
        }
        // Huge pages: fewer TLB misses, so the sweeps run at DRAM speed.
        unsafe { libc::madvise(p, bytes, libc::MADV_HUGEPAGE) };
        Ok(Region { ptr: p as *mut u64, words: bytes / 8 })
    }
}

impl Drop for Region {
    fn drop(&mut self) {
        // SAFETY: the mapping made in `new`, no slice of it outlives the run.
        unsafe { libc::munmap(self.ptr as *mut libc::c_void, self.words * 8) };
    }
}

/// Split `words` into `n` parts on [`PART_ALIGN_WORDS`] boundaries: the
/// last part takes the remainder. Parts of zero words are left out.
pub fn split(words: usize, n: usize) -> Vec<(usize, usize)> {
    let n = n.max(1);
    let per = (words / n) / PART_ALIGN_WORDS * PART_ALIGN_WORDS;
    let per = if per == 0 { words.div_ceil(n) } else { per };
    let mut out = Vec::new();
    let mut at = 0;
    for k in 0..n {
        let len = if k + 1 == n { words - at } else { per.min(words - at) };
        if len > 0 {
            out.push((at, len));
        }
        at += len;
    }
    out
}

#[derive(Clone, Debug, Serialize)]
pub struct Progress {
    pub t: f64,
    /// "allocate" (mapping the buffer in), "test", "done".
    pub phase: String,
    /// Unix time this phase began (the done line: when the load ended).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub phase_started: Option<f64>,
    /// Size of the buffer under test.
    pub mib: u64,
    pub threads: usize,
    /// Whole passes over the buffer (every pattern once): the slowest
    /// thread's count.
    pub passes: u64,
    /// The pattern the first thread is on.
    pub pattern: &'static str,
    /// Bandwidth (written + read) over the last second, GB/s; on the done
    /// line, over the whole test phase.
    pub gbps: f64,
    /// Data moved so far (written + read), GiB.
    pub gib: f64,
    pub errors: u64,
    /// The first few wrong words.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub first_errors: Vec<MemError>,
    pub done: bool,
    pub passed: Option<bool>,
    /// Cut short (stopped, or free memory ran low): no verdict unless it
    /// had errors.
    pub interrupted: bool,
    pub message: Option<String>,
    /// The done line: the verdict's one-line detail ([`detail`]).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
}

pub struct Plan {
    /// One thread per entry, pinned to it (None: not pinned).
    pub cpus: Vec<Option<u32>>,
    pub mib: u64,
    pub seconds: f64,
    pub inject_fault: bool,
    /// Stop early (no verdict) when `MemAvailable` falls under this, MiB;
    /// 0 turns the check off.
    pub floor_mib: u64,
}

pub const STOPPED: &str = "stopped before the end";

/// The verdict's one-line detail: "5120 MiB · 14 passes · 38 GB/s", or what
/// went wrong.
pub fn detail(p: &Progress) -> String {
    if p.errors > 0 {
        let first = p.first_errors.first().map(|e| format!(": first at {} ({}, {})", e.addr, e.pattern, bits_text(&e.flipped))).unwrap_or_default();
        return format!("{} memory error{}{first}", p.errors, if p.errors == 1 { "" } else { "s" });
    }
    if let Some(m) = &p.message {
        return m.clone();
    }
    format!("{} MiB · {} pass{} · {:.0} GB/s", p.mib, p.passes, if p.passes == 1 { "" } else { "es" }, p.gbps)
}

/// The flipped bits of a [`MemError`] (its hex XOR) for a person: "bit 7",
/// "bits 3, 9", or "bits 0x…" past four.
pub fn bits_text(flipped: &str) -> String {
    let Ok(x) = u64::from_str_radix(flipped.trim_start_matches("0x"), 16) else { return format!("bits {flipped}") };
    let set: Vec<String> = (0..64).filter(|b| x >> b & 1 == 1).map(|b: u32| b.to_string()).collect();
    match set.len() {
        1 => format!("bit {}", set[0]),
        2..=4 => format!("bits {}", set.join(", ")),
        _ => format!("bits {x:#x}"),
    }
}

/// Run the test, calling `report` about once a second.
pub fn run(plan: &Plan, stop: Arc<AtomicBool>, mut report: impl FnMut(&Progress)) -> Progress {
    let t0 = Instant::now();
    let threads = plan.cpus.len().max(1);
    let base = |phase: &str| Progress {
        t: t0.elapsed().as_secs_f64(),
        phase: phase.into(),
        phase_started: None,
        mib: plan.mib,
        threads,
        passes: 0,
        pattern: PATTERNS[0].name(),
        gbps: 0.0,
        gib: 0.0,
        errors: 0,
        first_errors: vec![],
        done: false,
        passed: None,
        interrupted: false,
        message: None,
        summary: None,
    };
    let fail = |mut p: Progress, msg: String, interrupted: bool| {
        p.phase = "done".into();
        p.phase_started = Some(crate::util::now());
        p.done = true;
        p.passed = Some(false);
        p.interrupted = interrupted;
        p.summary = Some(msg.clone());
        p.message = Some(msg);
        p
    };
    let alloc_started = crate::util::now();
    report(&Progress { phase_started: Some(alloc_started), ..base("allocate") });
    let region = match Region::new((plan.mib as usize) << 20) {
        Ok(r) => r,
        Err(e) => {
            // Not a verdict on the memory: the test could not run.
            let p = fail(base("allocate"), e, true);
            report(&p);
            return p;
        }
    };
    let shared = Arc::new(Shared::new(region.ptr as u64));
    let counters: Vec<Arc<ThreadCounters>> = (0..threads).map(|_| Arc::new(ThreadCounters::default())).collect();
    let tstop = Arc::new(AtomicBool::new(false));
    let parts = split(region.words, threads);
    let region_addr = region.ptr as usize;
    let mut handles = Vec::new();
    for (k, &(at, len)) in parts.iter().enumerate() {
        let (sh, c, s) = (shared.clone(), counters[k].clone(), tstop.clone());
        let cpu = plan.cpus.get(k).copied().flatten();
        let inject = plan.inject_fault && k == 0;
        handles.push(std::thread::spawn(move || {
            // SAFETY: each thread gets a disjoint part of the mapping, which
            // outlives every thread (joined before `region` drops).
            let buf = unsafe { std::slice::from_raw_parts_mut((region_addr as *mut u64).add(at), len) };
            worker(cpu, buf, k as u64, &sh, &c, &s, inject);
        }));
    }
    let counters = &counters[..parts.len()];
    let snapshot = |phase: &str, started: f64, gbps: f64| {
        let mut p = base(phase);
        p.phase_started = Some(started);
        p.passes = counters.iter().map(|c| c.passes.load(Ordering::Relaxed)).min().unwrap_or(0);
        p.pattern = PATTERNS[counters[0].pattern.load(Ordering::Relaxed) as usize % PATTERNS.len()].name();
        p.gib = crate::util::round1(counters.iter().map(|c| c.bytes.load(Ordering::Relaxed)).sum::<u64>() as f64 / (1u64 << 30) as f64);
        p.gbps = crate::util::round1(gbps);
        p.errors = shared.errors.load(Ordering::Relaxed);
        p.first_errors = shared.records.lock().map(|r| r.clone()).unwrap_or_default();
        p
    };
    let bytes = || counters.iter().map(|c| c.bytes.load(Ordering::Relaxed)).sum::<u64>();
    let mut test_started: Option<(Instant, f64, u64)> = None;
    let (mut prev_b, mut prev_t) = (0u64, Instant::now());
    let mut last_report = Instant::now();
    let mut low_memory: Option<u64> = None;
    let deadline = |ts: &Option<(Instant, f64, u64)>| ts.is_some_and(|(i, _, _)| i.elapsed().as_secs_f64() >= plan.seconds);
    // A thread ends before it is told to only when it panicked: its own
    // numbers came out of the memory wrong.
    while !stop.load(Ordering::Relaxed) && !deadline(&test_started) && !handles.iter().any(|h| h.is_finished()) {
        std::thread::sleep(Duration::from_millis(250));
        if test_started.is_none() && counters.iter().all(|c| c.ready.load(Ordering::Relaxed)) {
            let b = bytes();
            test_started = Some((Instant::now(), crate::util::now(), b));
            (prev_b, prev_t) = (b, Instant::now());
        }
        if plan.floor_mib > 0
            && let Some((_, avail)) = meminfo()
            && avail < plan.floor_mib
        {
            low_memory = Some(avail);
            break;
        }
        if last_report.elapsed().as_secs_f64() < 1.0 {
            continue;
        }
        last_report = Instant::now();
        let p = match test_started {
            None => snapshot("allocate", alloc_started, 0.0),
            Some((_, started, _)) => {
                let b = bytes();
                let rate = (b - prev_b) as f64 / prev_t.elapsed().as_secs_f64().max(0.001) / 1e9;
                (prev_b, prev_t) = (b, Instant::now());
                snapshot("test", started, rate)
            }
        };
        report(&p);
    }
    tstop.store(true, Ordering::Relaxed);
    for h in handles {
        if h.join().is_err() {
            shared.errors.fetch_add(1, Ordering::Relaxed);
        }
    }
    let avg = test_started.map_or(0.0, |(i, _, b0)| (bytes() - b0) as f64 / i.elapsed().as_secs_f64().max(0.001) / 1e9);
    let mut p = snapshot("done", crate::util::now(), avg);
    drop(region);
    p.done = true;
    // Under one whole pass, not every pattern has been over all of it.
    let stopped = stop.load(Ordering::Relaxed) || (p.passes == 0 && p.errors == 0);
    p.interrupted = stopped || low_memory.is_some();
    p.passed = Some(p.errors == 0 && !p.interrupted);
    if p.errors > 0 {
        p.message = Some(format!("{}: the memory is unstable at this speed (lower it, or raise its voltage, in the BIOS)", detail(&p)));
    } else if let Some(avail) = low_memory {
        p.message = Some(format!("stopped early: free memory fell to {avail} MiB (another program needed it)"));
    } else if stopped {
        p.message = Some(STOPPED.into());
    }
    p.summary = Some(detail(&p));
    report(&p);
    p
}

// ---- the memory's verdict ---------------------------------------------------
//
// The last recorded run ([`MemTestRecord`]) is the memory's own verdict,
// not a profile's: it belongs to the BIOS settings it ran under. It
// counts only while those are unchanged — the speed (SMBIOS), the
// modules (part numbers) and the decoded primary timings (umc.rs) — and a
// run says "passed" only when it covered most of the memory: a clean run
// over a third of the RAM proves that third, so it is "partial".

/// Share of the memory the OS sees (MemTotal) a clean run must cover to
/// count as passed; under it the run is "partial".
pub const FULL_COVERAGE: f64 = 0.80;

/// The timings a verdict is keyed on: the primaries, tRFC and the command
/// rate, as the memory controller decoded them (umc.rs). A field the
/// decoder could not read is None and is not compared.
#[derive(Serialize, Deserialize, Clone, Debug, Default, PartialEq, Eq)]
#[serde(default)]
pub struct TimingKey {
    pub cl: Option<u32>,
    pub trcd: Option<u32>,
    pub trp: Option<u32>,
    pub tras: Option<u32>,
    pub trfc: Option<u32>,
    /// "1T" or "2T".
    pub cmd_rate: Option<String>,
}

impl TimingKey {
    /// The key of what the memory controller holds now; None when nothing
    /// was decoded (no root, another CPU, a failed read).
    pub fn of(t: &crate::umc::Timings) -> Option<TimingKey> {
        t.source.as_ref()?;
        let k = TimingKey { cl: t.cl, trcd: t.trcd, trp: t.trp, tras: t.tras, trfc: t.trfc, cmd_rate: t.cmd_rate.clone() };
        (k != TimingKey::default()).then_some(k)
    }

    /// Whether `self` (a record's) and `now` disagree on a field both know.
    fn differs(&self, now: &TimingKey) -> bool {
        fn d<T: PartialEq>(a: &Option<T>, b: &Option<T>) -> bool {
            matches!((a, b), (Some(x), Some(y)) if x != y)
        }
        d(&self.cl, &now.cl)
            || d(&self.trcd, &now.trcd)
            || d(&self.trp, &now.trp)
            || d(&self.tras, &now.tras)
            || d(&self.trfc, &now.trfc)
            || d(&self.cmd_rate, &now.cmd_rate)
    }
}

/// What the memory is now, to hold a record against.
#[derive(Clone, Debug, Default)]
pub struct MemNow {
    /// Configured speed (SMBIOS), MT/s.
    pub mts: Option<u32>,
    /// The fitted modules' part numbers; empty when unread.
    pub parts: Vec<String>,
    pub timings: Option<TimingKey>,
}

/// The memory's verdict now (status `mem.verdict`).
#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Verdict {
    /// "untested", "passed", "partial" (a clean run under
    /// [`FULL_COVERAGE`] of the memory, or of unknown coverage) or "failed".
    pub state: &'static str,
    /// Why a record exists but no longer counts: "speed", "modules" or
    /// "timings" (the BIOS changed since); None otherwise.
    pub changed: Option<&'static str>,
    /// The share of the memory the counted run covered (0–1), when known.
    pub coverage: Option<f64>,
}

/// The share of the memory a run covered: its buffer over MemTotal.
pub fn coverage(mib: Option<u64>, total_mib: Option<u64>) -> Option<f64> {
    match (mib, total_mib) {
        (Some(m), Some(t)) if m > 0 && t > 0 => Some((m as f64 / t as f64).min(1.0)),
        _ => None,
    }
}

/// The last record held against the memory now. A key side that is
/// unknown on either side does not count (no SMBIOS, a read that failed
/// this boot), except that a record with no timings at all cannot vouch
/// for timings that are known now (it predates the key).
pub fn verdict(rec: Option<&crate::config::MemTestRecord>, now: &MemNow) -> Verdict {
    let untested = |changed| Verdict { state: "untested", changed, coverage: None };
    let Some(r) = rec else { return untested(None) };
    if matches!((r.mts, now.mts), (Some(a), Some(b)) if a != b) {
        return untested(Some("speed"));
    }
    if !r.parts.is_empty() && !now.parts.is_empty() && r.parts != now.parts {
        return untested(Some("modules"));
    }
    if let Some(t) = &now.timings {
        match &r.timings {
            None => return untested(Some("timings")),
            Some(rt) if rt.differs(t) => return untested(Some("timings")),
            _ => {}
        }
    }
    let cov = coverage(r.mib, r.total_mib);
    let state = if !r.result.passed {
        "failed"
    } else if cov.is_some_and(|c| c >= FULL_COVERAGE) {
        "passed"
    } else {
        "partial"
    };
    Verdict { state, changed: None, coverage: cov }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sweep<'a>(buf: &'a mut [u64], shared: &'a Shared, bytes: &'a AtomicU64, stop: &'a AtomicBool) -> Sweep<'a> {
        Sweep { buf, seed: 42, pass: 0, shared, bytes, stop }
    }

    #[test]
    fn patterns_are_what_they_say() {
        // Walking ones: exactly one bit, moving one lane per word.
        for i in 0..130u64 {
            let w = expected(Pattern::WalkingOnes, 0, i, 0);
            assert_eq!(w.count_ones(), 1);
            assert_eq!(w, 1 << (i % 64));
            assert_eq!(expected(Pattern::WalkingZeros, 0, i, 0), !w);
        }
        assert_eq!(expected(Pattern::OwnAddress, 9, 3, 0x1000), 0x1000);
        assert_eq!(expected(Pattern::OwnAddressInverse, 9, 3, 0x1000), !0x1000);
        // Random: depends on index and seed, and not trivially.
        let r: Vec<u64> = (0..64).map(|i| expected(Pattern::Random, 7, i, 0)).collect();
        assert!(r.windows(2).all(|w| w[0] != w[1]));
        assert_ne!(expected(Pattern::Random, 7, 0, 0), expected(Pattern::Random, 8, 0, 0));
        let ones: u32 = r.iter().map(|w| w.count_ones()).sum();
        assert!((1600..2500).contains(&ones), "about half the bits set: {ones}");
        // Moving inversions: one constant per pass.
        assert_eq!(expected(Pattern::MovingInversions, 5, 0, 0), expected(Pattern::MovingInversions, 5, 99, 8));
    }

    #[test]
    fn verify_counts_and_records_flips() {
        let (shared, bytes, stop) = (Shared::new(0), AtomicU64::new(0), AtomicBool::new(false));
        let mut buf = vec![0u64; 3 * BLOCK_WORDS + 5];
        for pat in PATTERNS.iter().copied().filter(|p| *p != Pattern::MovingInversions) {
            let mut s = sweep(&mut buf, &shared, &bytes, &stop);
            assert!(s.fill(pat));
            assert_eq!(s.verify(pat), Some(0), "{pat:?} clean");
        }
        let mut s = sweep(&mut buf, &shared, &bytes, &stop);
        assert!(s.fill(Pattern::Random));
        let base = buf.as_ptr() as u64;
        buf[10] ^= 1 << 3;
        buf[BLOCK_WORDS + 1] ^= 0xff00;
        let mut s = sweep(&mut buf, &shared, &bytes, &stop);
        assert_eq!(s.verify(Pattern::Random), Some(2));
        assert_eq!(shared.errors.load(Ordering::Relaxed), 2);
        let r = shared.records.lock().unwrap();
        assert_eq!(r[0].pattern, "random");
        assert_eq!(r[0].addr, format!("{:#x}", base + 80));
        assert_eq!(r[0].flipped, "0x0000000000000008");
        assert_eq!(r[1].flipped, "0x000000000000ff00");
        // Bytes: 5 fills and 5 verifies, then a fill and a verify.
        assert_eq!(bytes.load(Ordering::Relaxed), 12 * buf.len() as u64 * 8);
    }

    #[test]
    fn moving_inversions_clean_and_stoppable() {
        let (shared, bytes, stop) = (Shared::new(0), AtomicU64::new(0), AtomicBool::new(false));
        let mut buf = vec![0u64; 2 * BLOCK_WORDS + 17];
        assert_eq!(sweep(&mut buf, &shared, &bytes, &stop).moving_inversions(), Some(0));
        assert!(buf.iter().all(|w| *w == mix(42)), "ends holding the pattern");
        stop.store(true, Ordering::Relaxed);
        assert_eq!(sweep(&mut buf, &shared, &bytes, &stop).moving_inversions(), None);
        assert!(!sweep(&mut buf, &shared, &bytes, &stop).fill(Pattern::OwnAddress));
    }

    #[test]
    fn records_are_capped_but_the_count_is_not() {
        let shared = Shared::new(0);
        for i in 0..20 {
            shared.report(i * 8, Pattern::WalkingOnes, 1, 3, 0);
        }
        assert_eq!(shared.errors.load(Ordering::Relaxed), 20);
        assert_eq!(shared.records.lock().unwrap().len(), MAX_ERROR_RECORDS);
    }

    #[test]
    fn sizing_leaves_headroom() {
        // This machine: 15.2 GiB RAM, 7.3 GiB available: 70 % of it.
        assert_eq!(size_mib(15591, 7330, None), Ok(5131));
        // Little available: the 2 GiB margin binds, not the share.
        assert_eq!(size_mib(15591, 3000, None), Ok(952));
        // A request is honoured within the limit, never past it.
        assert_eq!(size_mib(15591, 7330, Some(1024)), Ok(1024));
        assert_eq!(size_mib(15591, 7330, Some(64 * 1024)), Ok(5131));
        assert_eq!(size_mib(15591, 7330, Some(1)), Ok(MIN_TEST_MIB));
        // Too little to say anything: refused.
        assert!(size_mib(15591, 2200, None).is_err());
        // A big machine keeps 1/8 of its RAM free.
        assert_eq!(margin_mib(128 * 1024), 16 * 1024);
        assert_eq!(size_mib(128 * 1024, 20 * 1024, None), Ok(4096));
        // Never more than available minus the margin, whatever comes in.
        for avail in (0..40_000).step_by(997) {
            if let Ok(m) = size_mib(15591, avail, Some(u64::MAX)) {
                assert!(m + margin_mib(15591) <= avail && m as f64 <= avail as f64 * SHARE);
            }
        }
    }

    #[test]
    fn meminfo_parse_and_split() {
        let s = "MemTotal:       15965184 kB\nMemFree:  100 kB\nMemAvailable:    7505660 kB\n";
        assert_eq!(parse_meminfo(s), Some((15591, 7329)));
        assert_eq!(parse_meminfo("MemTotal: 1 kB\n"), None);
        // Parts cover everything, disjoint, 2 MiB aligned but the last.
        let words = (5131usize << 20) / 8;
        let p = split(words, 12);
        assert_eq!(p.len(), 12);
        assert_eq!(p.iter().map(|x| x.1).sum::<usize>(), words);
        assert!(p.windows(2).all(|w| w[0].0 + w[0].1 == w[1].0));
        assert!(p.iter().all(|x| x.0 % PART_ALIGN_WORDS == 0));
        // Tiny buffers still split without empty parts.
        assert_eq!(split(10, 4).iter().map(|x| x.1).sum::<usize>(), 10);
        assert!(split(10, 4).iter().all(|x| x.1 > 0));
    }

    #[test]
    fn short_clean_run_passes() {
        let plan = Plan { cpus: vec![None, None], mib: 16, seconds: 1.2, inject_fault: false, floor_mib: 0 };
        let mut seen: Vec<(String, Option<f64>)> = Vec::new();
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |p| seen.push((p.phase.clone(), p.phase_started)));
        assert_eq!(r.passed, Some(true), "{r:?}");
        assert_eq!(r.errors, 0);
        assert!(r.passes >= 1 && r.gbps > 0.0 && !r.interrupted, "{r:?}");
        assert!(detail(&r).starts_with("16 MiB · "), "{}", detail(&r));
        // Every line says when its phase began.
        assert!(seen.iter().all(|(_, s)| s.is_some()), "{seen:?}");
        let at = |name: &str| seen.iter().find(|(n, _)| n == name).and_then(|(_, s)| *s).unwrap();
        assert!(at("allocate") <= at("test") && at("test") + 1.0 <= at("done"));
    }

    // The other thread went on, and the run passed.
    #[test]
    fn a_thread_that_panics_is_an_error() {
        // stress.rs `tests::PANICS`
        let plan = Plan { cpus: vec![None, Some(9990)], mib: 16, seconds: 1.0, inject_fault: false, floor_mib: 0 };
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |_| {});
        assert_eq!((r.passed, r.errors), (Some(false), 1), "{:?}", r.message);
    }

    #[test]
    fn short_run_with_injected_fault_fails() {
        let plan = Plan { cpus: vec![Some(0), None], mib: 16, seconds: 1.0, inject_fault: true, floor_mib: 0 };
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |_| {});
        assert_eq!(r.passed, Some(false));
        assert!(r.errors >= 1);
        assert_eq!(r.first_errors[0].pattern, "random");
        assert_eq!(r.first_errors[0].flipped, "0x0000000000000080");
        assert!(r.message.as_deref().unwrap().contains("memory error"), "{:?}", r.message);
        assert!(detail(&r).contains("(random, bit 7)"), "{}", detail(&r));
        assert_eq!(bits_text("0x0000000000000208"), "bits 3, 9");
        assert_eq!(bits_text("0x00000000000000ff"), "bits 0xff");
        assert!(!r.interrupted);
    }

    fn record(passed: bool, mib: Option<u64>, timings: Option<TimingKey>) -> crate::config::MemTestRecord {
        crate::config::MemTestRecord {
            result: crate::config::TestResult { passed, errors: if passed { 0 } else { 2 }, ..Default::default() },
            profile: "stock".into(),
            mts: Some(6400),
            parts: vec!["UD5-6000".into()],
            mib,
            total_mib: Some(15591),
            timings,
        }
    }

    fn key(cl: u32, cmd: &str) -> TimingKey {
        TimingKey { cl: Some(cl), trcd: Some(52), trp: Some(52), tras: Some(103), trfc: Some(512), cmd_rate: Some(cmd.into()) }
    }

    fn now(mts: u32, timings: Option<TimingKey>) -> MemNow {
        MemNow { mts: Some(mts), parts: vec!["UD5-6000".into()], timings }
    }

    #[test]
    fn verdict_counts_only_a_run_over_most_of_the_memory() {
        let t = Some(key(40, "1T"));
        let v = |r: &crate::config::MemTestRecord| verdict(Some(r), &now(6400, t.clone()));
        assert_eq!(verdict(None, &now(6400, t.clone())), Verdict { state: "untested", changed: None, coverage: None });
        // 13 of 15.2 GiB: passed.
        let full = v(&record(true, Some(13_000), t.clone()));
        assert_eq!(full.state, "passed");
        assert!((full.coverage.unwrap() - 13_000.0 / 15_591.0).abs() < 1e-9);
        // 80 % exactly counts; just under does not.
        assert_eq!(v(&record(true, Some(12_473), t.clone())).state, "passed");
        assert_eq!(v(&record(true, Some(12_472), t.clone())).state, "partial");
        // The default run (70 % of what is free): 5.1 of 15.2 GiB is partial.
        let part = v(&record(true, Some(5131), t.clone()));
        assert_eq!((part.state, part.changed), ("partial", None));
        assert!((part.coverage.unwrap() - 0.329).abs() < 0.001);
        // Coverage unknown: not a pass either.
        assert_eq!(v(&record(true, None, t.clone())), Verdict { state: "partial", changed: None, coverage: None });
        // Errors fail it whatever it covered.
        assert_eq!(v(&record(false, Some(5131), t.clone())).state, "failed");
        assert_eq!(v(&record(false, Some(15_000), t.clone())).state, "failed");
    }

    #[test]
    fn verdict_is_keyed_on_speed_modules_and_timings() {
        let t = Some(key(40, "1T"));
        let rec = record(true, Some(13_000), t.clone());
        assert_eq!(verdict(Some(&rec), &now(6000, t.clone())).changed, Some("speed"));
        let other = MemNow { parts: vec!["KF560C36-32".into()], ..now(6400, t.clone()) };
        assert_eq!(verdict(Some(&rec), &other).changed, Some("modules"));
        // A timing (or the command rate) changed in the BIOS: untested.
        for changed in [key(38, "1T"), key(40, "2T"), TimingKey { trfc: Some(480), ..key(40, "1T") }] {
            let v = verdict(Some(&rec), &now(6400, Some(changed.clone())));
            assert_eq!((v.state, v.changed), ("untested", Some("timings")), "{changed:?}");
        }
        // A failed run at other timings says nothing about these either.
        let failed = record(false, Some(5131), t.clone());
        assert_eq!(verdict(Some(&failed), &now(6400, Some(key(38, "1T")))).state, "untested");
        // A field one side could not decode is not compared.
        let partial_read = TimingKey { trfc: None, ..key(40, "1T") };
        assert_eq!(verdict(Some(&rec), &now(6400, Some(partial_read))).state, "passed");
        // Timings unread now (no root this boot): the speed and modules decide.
        assert_eq!(verdict(Some(&rec), &now(6400, None)).state, "passed");
        // A record from before timings were kept cannot vouch for them.
        let old = record(true, Some(13_000), None);
        assert_eq!(verdict(Some(&old), &now(6400, t.clone())).changed, Some("timings"));
        assert_eq!(verdict(Some(&old), &now(6400, None)).state, "passed");
        // Unknown speed or modules on either side do not count.
        let bare = MemNow { mts: None, parts: Vec::new(), timings: t.clone() };
        assert_eq!(verdict(Some(&rec), &bare).state, "passed");
    }

    #[test]
    fn timing_key_from_the_decoder() {
        let mut t = crate::umc::Timings { source: Some("umc".into()), cl: Some(40), trcd: Some(52), trp: Some(52), tras: Some(103), trfc: Some(512), cmd_rate: Some("1T".into()), ..Default::default() };
        t.trc = Some(154);
        assert_eq!(TimingKey::of(&t), Some(key(40, "1T")));
        // Nothing decoded, or no source: no key.
        assert_eq!(TimingKey::of(&crate::umc::Timings::failed("no root")), None);
        assert_eq!(TimingKey::of(&crate::umc::Timings { source: Some("umc".into()), ..Default::default() }), None);
        let s = serde_json::to_value(key(40, "2T")).unwrap();
        assert_eq!(s["cmd_rate"], "2T");
        assert_eq!(serde_json::from_value::<TimingKey>(s).unwrap(), key(40, "2T"));
    }

    #[test]
    fn a_run_without_a_whole_pass_is_no_pass() {
        let plan = Plan { cpus: vec![None], mib: 64, seconds: 0.0, inject_fault: false, floor_mib: 0 };
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |_| {});
        // (On a machine fast enough for one within the first report, a pass.)
        assert_eq!((r.passed, r.interrupted), (Some(r.passes > 0), r.passes == 0), "{r:?}");
    }

    #[test]
    fn stopped_run_has_no_verdict() {
        let stop = Arc::new(AtomicBool::new(true));
        let plan = Plan { cpus: vec![None], mib: 16, seconds: 30.0, inject_fault: false, floor_mib: 0 };
        let r = run(&plan, stop, |_| {});
        assert!(r.interrupted && r.passed == Some(false));
        assert_eq!(r.message.as_deref(), Some(STOPPED));
        // Free memory under the floor: stopped early, no verdict either.
        let plan = Plan { floor_mib: u64::MAX, ..plan };
        let r = run(&plan, Arc::new(AtomicBool::new(false)), |_| {});
        assert!(r.interrupted && r.errors == 0, "{r:?}");
        assert!(r.message.unwrap().starts_with("stopped early"));
    }
}
