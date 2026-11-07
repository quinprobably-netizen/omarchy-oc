// Pure helpers for the Fans page, ported from the qqq.fans widget's
// Model.js. No QML types here so tests/fans.test.js can load this file
// under node.
//
// Two statuses meet here: `st` is omarchy-fand's own status (the `fans`
// proxy's `status` reply, polled by the page), `oc` is omarchy-ocd's pushed
// status, whose `fans.fans` carries the live rpm/percent per fan.
//
// Nerd Font glyphs are surrogate-pair escapes (see Model.js).

// A role's fans by the name their rows carry (fanName): the CPU fan, the
// case fans (omarchy-fand's "System fan N" headers), the GPU fan.
var ROLE_SHORT = { cpu: "CPU", case: "Case", gpu: "GPU" }
var PROFILE_ICONS = { silent: "\uDB82\uDD04", balanced: "\uDB83\uDF85", performance: "\uDB81\uDCC5", full: "\uDB80\uDE10", custom: "\uDB81\uDC93" }
// The daemon's profile ids keep their names on the wire; the panel shows
// the presets as Quiet / Normal / Cool / Full, on the tabs, the page
// caption ("Cool curve") and Home alike. omarchy-fand's "custom" slot is
// where a profile's own curves run (Model.fanCurveState): then it is named
// after that profile ("Custom"); only when it runs outside any profile
// does it read "Edited".
var PROFILE_NAMES = { silent: "Quiet", balanced: "Normal", performance: "Cool", full: "Full", custom: "Edited" }
var PROFILE_SHORT = PROFILE_NAMES

function profileName(id, label) {
  var key = String(id)
  return PROFILE_NAMES[key] || plain(label || id)
}

// Chart range. Below 20°C nothing on a desktop is interesting; above 100°C
// everything is already at full speed.
var T_MIN = 20
var T_MAX = 100

// Same as Model.plain: angle brackets to single-angle quotation marks, for
// text that may reach a sink whose format the page cannot set.
function plain(s) {
  if (s === null || s === undefined) return ""
  return String(s).replace(/</g, "‹").replace(/>/g, "›")
}

function sensor(st, id) {
  if (!st || !st.sensors) return null
  for (var i = 0; i < st.sensors.length; i++) if (st.sensors[i].id === id) return st.sensors[i]
  return null
}

function sensorTemp(st, id) {
  var s = sensor(st, id)
  return s && s.temp !== null && s.temp !== undefined ? Number(s.temp) : NaN
}

function formatTemp(value) {
  return isFinite(value) ? Math.round(value) + " °C" : "—"
}

// The sensor row under the header: every sensor omarchy-fand watches but
// `skipId` (the one the header corner already shows), with its reading
// and whether it is lost or at its critical temperature.
function sensorRows(st, skipId) {
  if (!st || !st.sensors) return []
  return st.sensors.filter(function(s) { return s.id !== skipId }).map(function(s) {
    var lost = s.ok === false
    var temp = s.temp === null || s.temp === undefined ? NaN : Number(s.temp)
    return {
      id: String(s.id),
      label: plain(s.label || s.id),
      text: lost ? "lost" : formatTemp(temp),
      urgent: lost || (isFinite(temp) && temp >= Number(s.critical))
    }
  })
}

// A fan's short name, the same as Model.fanName on the Overview: the
// daemon's label without the word "fan". omarchy-fand calls the board's
// chassis headers "System fan N" and drives them with the "case" curves,
// so the rows say what the curve tabs say: "Case 1".
function fanName(f) {
  var s = plain(f && (f.label || f.id) || "")
  s = s.replace(/^System fan\s*/i, "Case ").replace(/\s*\bfan\b/i, "").trim()
  return s !== "" ? s : (f && f.role === "gpu" ? "GPU" : f && f.role === "cpu" ? "CPU" : "Fan")
}

// The largest calibrated maximum among the connected fans (the Overview
// sparkline's ceiling, shared with the Fans page bars), or null when none
// is calibrated. With a `role`, only that role's fans count.
function maxRpm(st, role) {
  var fans = connectedFans(st)
  var best = null
  for (var i = 0; i < fans.length; i++) {
    if (role && fans[i].role !== role) continue
    var m = Number(fans[i].max_rpm)
    if (isFinite(m) && m > 0 && (best === null || m > best)) best = m
  }
  return best
}

function connectedFans(st) {
  if (!st || !st.fans) return []
  // Uncalibrated headers that have never spun are almost always empty.
  // The GPU fan is always present; it rests at 0 rpm when the card is cool.
  return st.fans.filter(function(f) {
    return f.connected && (f.kind === "gpu" || f.calibrated || f.seen_spinning || f.rpm > 0)
  })
}

// One editor tab per (role, sensor) curve in the active profile, limited to
// roles that actually have a connected fan and sensors present on this box.
function curveTabs(st) {
  var tabs = []
  if (!st || !st.curves) return tabs
  var fans = connectedFans(st)
  var roles = ["cpu", "case", "gpu"]
  for (var r = 0; r < roles.length; r++) {
    var role = roles[r]
    if (!fans.some(function(f) { return f.role === role })) continue
    var curves = st.curves[role] || {}
    var sensorIds = Object.keys(curves).sort(function(a, b) { return a === "cpu" ? -1 : b === "cpu" ? 1 : a < b ? -1 : 1 })
    for (var s = 0; s < sensorIds.length; s++) {
      var sid = sensorIds[s]
      var sen = sensor(st, sid)
      if (!sen) continue
      tabs.push({
        key: role + ":" + sid,
        role: role,
        sensor: sid,
        // Every tab reads the same way, fan then sensor: "CPU  CPU temp",
        // "Case  GPU temp", "GPU  VRAM temp". The page draws `fan` in
        // normal text and `sensorText` dim; `label` is the two joined.
        fan: ROLE_SHORT[role],
        sensorText: plain(sen.label) + " temp",
        label: ROLE_SHORT[role] + "  " + plain(sen.label) + " temp",
        points: curves[sid]
      })
    }
  }
  return tabs
}

function findTab(tabs, key) {
  for (var i = 0; i < tabs.length; i++) if (tabs[i].key === key) return tabs[i]
  return tabs.length > 0 ? tabs[0] : null
}

function interp(points, x) {
  if (!points || points.length === 0) return 0
  if (x <= points[0][0]) return points[0][1]
  for (var i = 1; i < points.length; i++) {
    var a = points[i - 1], b = points[i]
    if (x <= b[0]) return b[0] === a[0] ? b[1] : a[1] + (b[1] - a[1]) * (x - a[0]) / (b[0] - a[0])
  }
  return points[points.length - 1][1]
}

function clonePoints(points) {
  return (points || []).map(function(p) { return [Number(p[0]), Number(p[1])] })
}

// Move point `index` to (t, p), clamped so temps stay strictly increasing
// (1°C apart) and percent never decreases — the same rules the daemon
// enforces, so a drag can never produce a curve it would reject.
function movePoint(points, index, t, p) {
  var pts = clonePoints(points)
  if (index < 0 || index >= pts.length) return pts
  var tLo = index > 0 ? pts[index - 1][0] + 1 : 0
  var tHi = index < pts.length - 1 ? pts[index + 1][0] - 1 : 110
  var pLo = index > 0 ? pts[index - 1][1] : 0
  var pHi = index < pts.length - 1 ? pts[index + 1][1] : 100
  pts[index] = [
    Math.round(Math.max(tLo, Math.min(tHi, t))),
    Math.round(Math.max(pLo, Math.min(pHi, p)))
  ]
  return pts
}

function addPoint(points, t, p) {
  var pts = clonePoints(points)
  if (pts.length >= 8) return pts
  t = Math.round(t)
  for (var i = 0; i < pts.length; i++) if (pts[i][0] === t) return pts
  var idx = 0
  while (idx < pts.length && pts[idx][0] < t) idx++
  var lo = idx > 0 ? pts[idx - 1][1] : 0
  var hi = idx < pts.length ? pts[idx][1] : 100
  pts.splice(idx, 0, [t, Math.round(Math.max(lo, Math.min(hi, p)))])
  return pts
}

function removePoint(points, index) {
  var pts = clonePoints(points)
  if (pts.length <= 2 || index < 0 || index >= pts.length) return pts
  pts.splice(index, 1)
  return pts
}

// "40:10,60:30", the omarchy-fans CLI's spelling of a curve.
function pointsArg(points) {
  return points.map(function(p) { return p[0] + ":" + p[1] }).join(",")
}

// The inner request the `fans` proxy forwards: omarchy-fand takes the
// points as JSON pairs, and integers are what the editor produces.
function curveRequest(tab, points) {
  if (!tab) return null
  return {
    cmd: "curve",
    role: tab.role,
    sensor: tab.sensor,
    points: clonePoints(points).map(function(p) { return [Math.round(p[0]), Math.round(p[1])] })
  }
}

// A connected fan whose speed ignored PWM at calibration: the BIOS drives it.
function ignoresPwm(f) {
  return !!f && f.connected === true && f.responsive === false
}

// Whether the fan has a calibrated maximum to measure its rpm against.
function hasMax(f) {
  var max = f ? Number(f.max_rpm) : NaN
  return isFinite(max) && max > 0
}

// Why a fan's meter has no scale, for its tooltip: the BIOS drives a
// PWM-deaf fan; an uncalibrated one has no maximum to measure against. A
// GPU fan reports no ceiling by design, which fanTip says in its own words.
function fanTag(f) {
  if (ignoresPwm(f)) return "ignores PWM"
  if (f && f.kind === "gpu") return ""
  return f && f.connected && !f.calibrated ? "uncalibrated" : ""
}

// How to make a PWM-deaf fan controllable. A 3-pin fan has no PWM wire, so
// only the header's Voltage (DC) mode, a BIOS setting, can slow it down.
function fanHint(f) {
  if (!ignoresPwm(f)) return ""
  return "3-pin fan: set this header to Voltage mode in the BIOS (Smart Fan → Fan Control Mode), then reboot. " +
    "It is re-tested at every start and goes onto its curve once it responds."
}

function retestRunning(st, fanId) {
  var c = st && st.calibration
  return !!c && c.kind === "retest" && (!fanId || (c.fans || []).indexOf(fanId) >= 0)
}

// Lower case: it sits mid-sentence in the caption.
function modeLabel(st, alive) {
  if (!st || !alive) return "offline"
  if (st.calibration) return (st.calibration.kind === "retest" ? "re-testing " : "calibrating ") + Math.round(Number(st.calibration.progress || 0) * 100) + " %"
  if (st.mode === "auto") return "BIOS"
  return "curve"
}

function profileLabel(st) {
  if (!st || !st.profiles) return ""
  for (var i = 0; i < st.profiles.length; i++) if (st.profiles[i].id === st.profile) return profileName(st.profile, st.profiles[i].label)
  return st.profile ? profileName(st.profile) : ""
}

// The profile's name as its chip spells it ("Cool" for Performance).
function profileShort(st) {
  if (!st) return ""
  return PROFILE_NAMES[st.profile] || profileLabel(st)
}

// {value, label} per omarchy-fand profile, for the Segmented control.
function profileOptions(st) {
  if (!st || !st.profiles) return []
  return st.profiles.map(function(p) {
    return { value: String(p.id), label: profileName(p.id, p.label) }
  })
}

// "Four fans", "One fan": the caption's count, a word up to twelve.
var COUNT_WORDS = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine", "Ten", "Eleven", "Twelve"]
function fanCount(n) {
  var k = Math.max(0, Math.round(Number(n) || 0))
  return (k < COUNT_WORDS.length ? COUNT_WORDS[k] : String(k)) + (k === 1 ? " fan" : " fans")
}

// Under the title, one line in the CPU and GPU pages' words: the curve
// actually running (`cs`, Model.fanCurveState), the same name Home shows,
// the active profile ("Perf active"), then where an edit goes (their edit
// notice, here in the subtitle):
//   "Cool curve · Perf active · edits save a copy as Custom"   a built-in
//                                    is active (whether or not it set the
//                                    curve)
//   "Cool curve · co-test active · edits save to it"   the owner's profile
//   "Custom curve · hand-edited · edits save to it"   the profile's own curve
//   "Edited curve · not in a profile · edits save a copy as Custom"
//                                    omarchy-fand's custom slot with no
//                                    profile behind it
//   "BIOS control"                   the board runs the fans (no notice)
// While omarchy-fand works, "· calibrating" or "· re-testing" last (the
// progress is the button's). `edit` is the page's {fork, active, target}
// (lib/cpu.js's view: a built-in `active` forks into `target`); null
// leaves the notice out. `words` {fork, own, it, active} are en.json's
// fans.caption.* templates; English when absent.
var CAPTION_WORDS = { fork: "edits save a copy as %1", own: "edits save to %1", it: "edits save to it", active: "%1 active" }
function caption(st, alive, cs, edit, words) {
  if (!st || !alive) return "Offline"
  var c = cs || {}
  var busy = st.calibration ? " · " + calibrationWord(st) : ""
  if (st.mode === "auto" || c.kind === "bios") return "BIOS control" + busy
  var name = c.name ? plain(c.name) : profileShort(st)
  var active = captionActive(c, edit)
  var from = c.kind === "own" ? " · hand-edited"
    : c.kind === "edited" ? " · not in a profile"
    : active !== "" ? " · " + captionWord(words, "active").replace("%1", active) : ""
  return name + " curve" + from + editNotice(c, edit, words) + busy
}

function captionWord(words, k) {
  var w = words || {}
  return String(w[k] || CAPTION_WORDS[k])
}

// The profile a preset line names as active: the one that chose the curve
// (fanCurveState's `setBy`, the active profile), else the edit view's
// active profile; "" for none.
function captionActive(cs, edit) {
  var c = cs || {}
  if (c.kind !== "preset") return ""
  if (c.setBy) return plain(c.setBy)
  return edit && edit.active ? plain(edit.active) : ""
}

// The caption's edit notice, " · edits save a copy as Custom"; "" without
// an edit target. When the line already names the profile edits save to,
// "edits save to it".
function editNotice(cs, edit, words) {
  if (!edit || !edit.target) return ""
  var c = cs || {}
  var target = plain(edit.target)
  if (edit.fork) return " · " + captionWord(words, "fork").replace("%1", target)
  var named = c.kind === "own" ? plain(c.setBy || "") : captionActive(c, edit)
  return " · " + (named === target ? captionWord(words, "it") : captionWord(words, "own").replace("%1", target))
}

function calibrationWord(st) {
  return st.calibration.kind === "retest" ? "re-testing" : "calibrating"
}

// ---- curves in the profile system ------------------------------------------
// A curve picked or edited here is a live edit of the active profile, like a
// CPU or GPU setting: on a built-in it saves a copy as Custom, which becomes
// active (the daemon's fork); on the owner's own profile it saves to it.

// The curve tabs: the four presets, then the active profile's own curve
// (value "own", named after the profile: `ownLabel`, "Custom") while its
// tune holds one, then "Edited" (omarchy-fand's custom slot) only while that
// slot runs with no profile behind it, so the tab in force always shows.
// `cs` is Model.fanCurveState; `hasOwn` whether the active tune holds own
// curves (Model.hasOwnFanCurves).
function curveOptions(st, cs, hasOwn, ownLabel) {
  if (!st || !st.profiles) return []
  var out = st.profiles.filter(function(p) { return String(p.id) !== "custom" }).map(function(p) {
    return { value: String(p.id), label: profileName(p.id, p.label) }
  })
  if (hasOwn && ownLabel) out.push({ value: "own", label: plain(ownLabel) })
  if (cs && cs.kind === "edited") out.push({ value: "custom", label: PROFILE_NAMES.custom })
  return out
}

// The selected tab for curveOptions: "" in BIOS mode (no curve runs),
// "own" for the profile's own curve, "custom" for the orphan slot, else
// the preset's id.
function curveValue(cs) {
  if (!cs || cs.kind === "bios" || cs.kind === "") return ""
  return cs.kind === "own" ? "own" : String(cs.id)
}

// What picking tab `value` sends, {cmd, ...}:
//   {edit: {"fans.profile": id}}   a live edit of the active profile (it
//                                  forks a built-in into Custom)
//   {fand: {cmd: "profile", ...}}  straight to omarchy-fand when the active
//                                  profile already sets that preset (the
//                                  fans only strayed from it: no copy)
//   null                           nothing to do (the tab in force, or the
//                                  orphan slot's tab)
// `tune` is the active profile's.
function curveChoice(value, cs, tune) {
  var v = String(value || "")
  if (v === "" || v === curveValue(cs) || v === "custom") return null
  if (v === "own") return { edit: { "fans.profile": "custom" } }
  var tuneCurve = tune && tune.fans && tune.fans.profile ? String(tune.fans.profile) : ""
  if (tuneCurve === v) return { fand: { cmd: "profile", name: v } }
  return { edit: { "fans.profile": v } }
}

// The live edit a curve drag sends: the whole running curve set (`curves`,
// role → sensor → points: omarchy-fand's, or what the page last sent) with
// the edited curve in it, run as the profile's own ("fans.profile":
// "custom"). The first edit off a preset also carries the preset's ramp
// rates (`tuning`, omarchy-fand's) so the own curve feels the same; later
// edits of the own curve keep the profile's. null without a tab.
function curveEdit(curves, tab, points, tuning, ownRunning) {
  if (!tab) return null
  var set = {}
  var src = curves && typeof curves === "object" ? curves : {}
  for (var role in src) {
    set[role] = {}
    for (var sid in src[role]) set[role][sid] = clonePoints(src[role][sid])
  }
  if (!set[tab.role]) set[tab.role] = {}
  set[tab.role][tab.sensor] = clonePoints(points).map(function(p) { return [Math.round(p[0]), Math.round(p[1])] })
  var out = { "fans.profile": "custom", "fans.curves": set }
  if (!ownRunning && tuning && typeof tuning === "object") {
    var t = {}
    var keys = ["ramp_up", "ramp_down", "hysteresis"]
    for (var i = 0; i < keys.length; i++) if (isFinite(Number(tuning[keys[i]])) && tuning[keys[i]] !== null) t[keys[i]] = Number(tuning[keys[i]])
    if (Object.keys(t).length > 0) out["fans.tuning"] = t
  }
  return out
}

// `tune` with fan edits (`changes`, dotted "fans.*" keys) on top: what the
// profile holds once a sent edit lands, so the tabs and caption do not
// flash back for the second before the daemon's next status shows it.
function overlayFans(tune, changes) {
  if (!changes) return tune
  var out = {}
  for (var k in (tune || {})) out[k] = tune[k]
  var fans = {}
  var src = tune && tune.fans ? tune.fans : {}
  for (var f in src) fans[f] = src[f]
  for (var key in changes) {
    var parts = String(key).split(".")
    if (parts.length === 2 && parts[0] === "fans") fans[parts[1]] = changes[key]
  }
  out.fans = fans
  return out
}

// Whether `tune` already shows every fan edit in `changes` (the status has
// caught up with it): the preset by id, curves and tuning by their
// presence.
function fansSettled(tune, changes) {
  if (!changes) return true
  var fans = tune && tune.fans ? tune.fans : {}
  for (var key in changes) {
    var parts = String(key).split(".")
    if (parts.length !== 2 || parts[0] !== "fans") continue
    var want = changes[key], have = fans[parts[1]]
    if (want === null || want === undefined) { if (have !== null && have !== undefined) return false; continue }
    if (typeof want === "object") { if (!have || typeof have !== "object") return false; continue }
    if (String(have) !== String(want)) return false
  }
  return true
}

function capitalise(s) {
  return s.length > 0 ? s.charAt(0).toUpperCase() + s.substring(1) : s
}

// What the calibrate button says while omarchy-fand works: its step, with
// the progress, or the mode label's generic text.
function calibrationText(st) {
  var c = st && st.calibration
  if (!c) return ""
  var pct = Math.round(Number(c.progress || 0) * 100) + " %"
  return c.step ? plain(c.step) + " · " + pct : capitalise(modeLabel(st, true))
}

// The chart's x axis title: the sensor driving the selected curve (the
// editor adds the arrow; the tick labels carry the unit, "40 °C").
function axisLabel(st, tab) {
  if (!tab) return ""
  var s = sensor(st, tab.sensor)
  return plain(s && s.label ? s.label : tab.sensor) + " temperature"
}

// A point on the curve, as the editor's readout prints it: "57 °C → 12 %".
function readoutText(t, p) {
  return Math.round(Number(t)) + " °C → " + Math.round(Number(p)) + " %"
}

// The live readout: omarchy-fand feeds its curves a smoothed temperature
// (with hysteresis), which trails the sensor, so the readout says which
// one it reads and what the curve commands there: "smoothed 65 °C → 20 %
// PWM". The sensor's own reading is not repeated (the chart marks only
// the smoothed one).
function liveReadoutText(held, p) {
  return "smoothed " + readoutText(held, p) + " PWM"
}

// ---- keyboard on the curve (CurveEditor's "Points" stop) ------------------
// ←/→ select a point; Enter steps the mode select → temperature (←/→ move
// it 1 °C) → duty (←/→ move it 5 %) → select. Every nudge goes through
// movePoint, so the curve keeps the daemon's rules.
var KEY_MODES = ["select", "temp", "duty"]
var KEY_STEP_C = 1
var KEY_STEP_PCT = 5

function nextKeyMode(mode) {
  var i = KEY_MODES.indexOf(String(mode))
  return KEY_MODES[(i + 1) % KEY_MODES.length]
}

// The point nearest temperature `t` (the cursor starts on the one the
// curve is read at now), 0 without a temperature; −1 with no points.
function nearestPoint(points, t) {
  var pts = points || []
  if (pts.length === 0) return -1
  var x = Number(t)
  if (!isFinite(x)) return 0
  var best = 0
  for (var i = 1; i < pts.length; i++) if (Math.abs(pts[i][0] - x) < Math.abs(pts[best][0] - x)) best = i
  return best
}

// Point `index` moved by `dt` °C and `dp` %, clamped like a drag; null
// when the clamp leaves it where it was (nothing to send).
function nudgePoint(points, index, dt, dp) {
  var pts = points || []
  if (index < 0 || index >= pts.length) return null
  var out = movePoint(pts, index, Number(pts[index][0]) + (dt || 0), Number(pts[index][1]) + (dp || 0))
  return out[index][0] === Number(pts[index][0]) && out[index][1] === Number(pts[index][1]) ? null : out
}

// The readout while the keyboard holds a point: its value and what the
// keys do in this mode. `words` {select: "Enter: move", temp: "←/→ 1 °C ·
// Enter: duty", duty: "←/→ 5 % · Enter: done"}.
function keyReadoutText(t, p, mode, words) {
  var w = words || {}
  var hint = w[mode] !== undefined ? w[mode] : ""
  return readoutText(t, p) + (hint !== "" ? " · " + hint : "")
}

// The temperature up to which the curve commands 0 % (its stop zone), or
// null when it never does. The curve is flat left of its first point.
function stopZoneEnd(points) {
  if (!points || points.length === 0 || Number(points[0][1]) !== 0) return null
  var end = T_MAX
  for (var i = 0; i < points.length; i++) {
    if (Number(points[i][1]) !== 0) break
    // Flat at 0 past the last point too: the zone runs to the chart's edge.
    end = i === points.length - 1 ? T_MAX : Number(points[i][0])
  }
  return Math.min(T_MAX, end)
}

function roleFans(st, role) {
  return connectedFans(st).filter(function(f) { return f.role === role })
}

function roleNoun(role) {
  return role === "gpu" ? "the GPU fan" : role === "cpu" ? "the CPU fan" : "case fans"
}

// Whether 0 % stops the fans of this role ("stop"), holds them at their
// calibrated floor ("floor"), does either depending on the fan ("mixed"),
// or there is no fan to say ("").
function stopMeaning(st, role) {
  var fans = roleFans(st, role)
  if (fans.length === 0) return ""
  var stops = fans.filter(function(f) { return f.allow_stop === true }).length
  return stops === fans.length ? "stop" : stops === 0 ? "floor" : "mixed"
}

// The short label drawn inside the chart's stop zone.
function stopZoneLabel(st, tab) {
  if (!tab) return ""
  var m = stopMeaning(st, tab.role)
  return m === "stop" ? "off" : m === "floor" ? "slowest" : m === "mixed" ? "off or slowest" : ""
}

// The sentence under the chart saying what 0 % does to this role's fans.
function stopText(st, tab) {
  if (!tab) return ""
  var m = stopMeaning(st, tab.role)
  var noun = roleNoun(tab.role)
  var plural = tab.role === "case"
  if (m === "stop") return "At 0 % " + noun + (plural ? " stop." : " stops.")
  if (m === "floor") return "At 0 % " + noun + (plural ? " run at their" : " runs at its") + " slowest calibrated speed."
  if (m === "mixed") return "At 0 % some case fans stop, the others run at their slowest speed."
  return ""
}

// omarchy-fand drives a fan at the highest demand of its role's curves
// (profiles.rs: "A fan's demand is the max over its role's curves") and
// reports the winning sensor as the fan's `reason`. For a role with more
// than one curve: "Case fans and the GPU fan follow whichever of their
// curves asks for more"; "" when every role has one curve.
function followsText(st, tab) {
  // Shown under the tabs whatever tab is open: the two "Case ·" tabs read
  // as competing curves unless the page says how they combine.
  if (!st || !st.curves) return ""
  var nouns = []
  for (var role in st.curves) {
    var ids = Object.keys(st.curves[role]).filter(function(sid) { return sensor(st, sid) !== null })
    if (ids.length >= 2) nouns.push({ role: role, noun: roleNoun(role) })
  }
  if (nouns.length === 0) return ""
  nouns.sort(function(a, b) { return (a.role === "case" ? 0 : 1) - (b.role === "case" ? 0 : 1) })
  var head = nouns.map(function(n) { return n.noun }).join(" and ")
  head = head.charAt(0).toUpperCase() + head.substring(1)
  var plural = nouns.length > 1 || nouns[0].role === "case"
  return head + (plural ? " follow" : " follows") + " whichever of " + (plural ? "their" : "its") + " curves asks for more"
}

// The listed fans (omarchy-fand's connected ones) with the live reading
// from omarchy-ocd's pushed status on top: the page polls omarchy-fand
// only every 2 s, the push comes every tick.
function fanRows(st, oc) {
  var live = {}
  var pushed = oc && oc.fans && oc.fans.fans ? oc.fans.fans : []
  for (var i = 0; i < pushed.length; i++) live[pushed[i].id] = pushed[i]
  return connectedFans(st).map(function(f) {
    var l = live[f.id]
    var out = {}
    for (var k in f) out[k] = f[k]
    out.label = plain(f.label || f.id)
    out.name = fanName(f)
    if (l) {
      // The push carries the newest reading, but a null there (not read
      // yet this tick) must not hide fand's own value.
      if (l.rpm !== undefined && l.rpm !== null) out.rpm = l.rpm
      if (l.percent !== undefined && l.percent !== null) out.percent = l.percent
    }
    return out
  })
}

// "812 rpm"; a resting fan reads "off", a fan that should spin but does
// not "stalled".
function rpmText(f) {
  if (f && f.stalled) return "stalled"
  if (!f || f.rpm === null || f.rpm === undefined) return "—"
  var rpm = Math.round(Number(f.rpm))
  return rpm === 0 ? "off" : rpm + " rpm"
}

// The meter's tooltip head: the rpm against the fan's calibrated maximum,
// "903 of 1580 rpm"; "" without both.
function meterText(f) {
  if (!hasMax(f) || f.rpm === null || f.rpm === undefined || !isFinite(Number(f.rpm))) return ""
  return Math.round(Number(f.rpm)) + " of " + Math.round(Number(f.max_rpm)) + " rpm"
}

// Motherboard sensors from omarchy-ocd's platform readings (`oc` is its
// pushed status), named by Gigabyte's conventional it8689 wiring (the
// lm-sensors mapping): temp2 the chipset, temp5 the VRM MOSFETs. Only these
// mapped names are shown; the it8689 reading first, gigabyte_wmi's copy of
// it otherwise. [{id, label, text, tip}] for the Board row.
var BOARD_SENSORS = [{ sensor: "temp2", label: "Chipset" }, { sensor: "temp5", label: "VRM" }]

function boardSensors(oc) {
  var temps = oc && oc.platform && oc.platform.reading && Array.isArray(oc.platform.reading.temps) ? oc.platform.reading.temps : []
  var out = []
  for (var i = 0; i < BOARD_SENSORS.length; i++) {
    var b = BOARD_SENSORS[i], hit = null
    var chips = [/^it8689[^\/]*\//, /^gigabyte_wmi\//]
    for (var c = 0; c < chips.length && !hit; c++) {
      for (var j = 0; j < temps.length; j++) {
        var id = String(temps[j].id || "")
        var t = Number(temps[j].temp)
        if (chips[c].test(id) && id.split("/")[1] === b.sensor && temps[j].temp !== null && isFinite(t)) { hit = temps[j]; break }
      }
    }
    if (!hit) continue
    var chip = String(hit.id).split("/")[0].replace(/_[0-9a-f]+$/i, "")
    out.push({ id: String(hit.id), label: b.label, temp: Number(hit.temp), text: formatTemp(Number(hit.temp)), tip: "Board sensor (" + plain(chip) + " " + b.sensor + ", Gigabyte's usual wiring)" })
  }
  // The memory modules' own sensors (omarchy-ocd's mem.reading.dimm_temps,
  // an SPD hub or jc42 on each DIMM): "DIMM 43 °C" for one module, "DIMM 1
  // 43 °C" by the daemon's name when there are more. None read: nothing.
  var dimms = oc && oc.mem && oc.mem.reading && Array.isArray(oc.mem.reading.dimm_temps) ? oc.mem.reading.dimm_temps : []
  for (var d = 0; d < dimms.length; d++) {
    var dt = dimms[d] || {}
    if (dt.temp === null || dt.temp === undefined || !isFinite(Number(dt.temp))) continue
    var name = dimms.length === 1 ? "DIMM" : plain(dt.dimm || "DIMM " + (d + 1))
    out.push({ id: "dimm/" + d, label: name, temp: Number(dt.temp), text: formatTemp(Number(dt.temp)),
      tip: "Module sensor (" + plain(dt.driver || "SPD hub") + (dt.dimm ? ", " + plain(dt.dimm) : "") + ")" })
  }
  return out
}

function percentText(f) {
  return f && f.percent !== null && f.percent !== undefined ? Math.round(Number(f.percent)) + " %" : ""
}

// What omarchy-fand asks of the fan, "PWM 35 %", for the row's tooltip;
// "" when it commands nothing (BIOS mode). Text only: the status carries
// no floor rpm or response table, so the rpm a duty should give cannot be
// placed on the bar, and a duty mark on an rpm track would read as a fault.
function commandText(f) {
  var p = percentText(f)
  return p === "" ? "" : "PWM " + p
}

// The fan row's tooltip, one line per fact: what its curves follow
// ("Follows CPU, GPU temp", fanColumns; for the picked fan the card's
// heading says it), the rpm against the fan's calibrated maximum ("903 of
// 1580 rpm"), the commanded PWM, and for a PWM-deaf fan how to make it
// controllable.
function fanTip(f) {
  var lines = []
  if (f && f.follows) lines.push("Follows " + f.follows)
  if (hasMax(f)) lines.push(meterText(f))
  if (ignoresPwm(f)) lines.push("Ignores PWM. " + fanHint(f))
  else if (commandText(f) !== "") lines.push(commandText(f) + " commanded")
  return lines.filter(function(l) { return l !== "" }).join("\n")
}

function clamp01(s) {
  return Math.max(0, Math.min(1, isFinite(s) ? s : 0))
}

// The one rpm scale all the fan bars (and the Overview sparkline) share, so
// lengths compare across fans: 0 to the largest calibrated maximum or rpm
// seen among `fans`, rounded up to 500 (at least 500).
function rpmScale(fans) {
  var top = 0
  var list = fans || []
  for (var i = 0; i < list.length; i++) {
    var m = Number(list[i].max_rpm), r = Number(list[i].rpm)
    if (isFinite(m) && m > top) top = m
    if (list[i].rpm !== null && list[i].rpm !== undefined && isFinite(r) && r > top) top = r
  }
  return Math.max(500, Math.ceil(top / 500) * 500)
}

// Fill of the speed bar: the fan's rpm as a share of the shared `scale`
// (rpmScale), so the GPU fan, which reports no maximum, gets a bar too.
function speedShare(f, scale) {
  var sc = Number(scale)
  if (!f || f.rpm === null || f.rpm === undefined || !isFinite(sc) || sc <= 0) return 0
  return clamp01(Number(f.rpm) / sc)
}

// The commanded duty as a share; 0 when omarchy-fand is not commanding
// (BIOS mode: percent is null).
function commandShare(f) {
  if (!f || f.percent === null || f.percent === undefined) return 0
  return clamp01(Number(f.percent) / 100)
}

function hasStall(st) {
  return connectedFans(st).some(function(f) { return f.stalled })
}

function hasCritical(st) {
  if (!st || !st.sensors) return false
  return st.sensors.some(function(s) { return s.temp !== null && s.temp >= s.critical })
}

function cpuFanRpm(st) {
  var fans = connectedFans(st)
  for (var i = 0; i < fans.length; i++) if (fans[i].role === "cpu" && fans[i].rpm !== null) return fans[i].rpm
  return fans.length > 0 && fans[0].rpm !== null ? fans[0].rpm : NaN
}

// ---- the A+B page: fan picker, curve card, Sensors section ---------------

// The curves of one role, in curveTabs order (CPU first).
function roleTabs(tabs, role) {
  return (tabs || []).filter(function(t) { return t.role === role })
}

// The fan picker's columns: every listed fan (fanRows) with what its
// curves follow, "CPU temp" or "CPU, GPU temp" (one role's curves drive
// all of its fans), and its curve key when it has a curve to edit.
function fanColumns(st, oc) {
  var tabs = curveTabs(st)
  return fanRows(st, oc).map(function(f) {
    var mine = roleTabs(tabs, f.role)
    f.follows = mine.length > 0 ? mine.map(function(t) { return plain((sensor(st, t.sensor) || {}).label || t.sensor) }).join(", ") + " temp" : ""
    f.hasCurve = mine.length > 0
    return f
  })
}

// The tab the picker opens for `role`: the one last edited there
// (`remembered`, a key), else the role's first curve; null without one.
function roleTab(tabs, role, remembered) {
  var mine = roleTabs(tabs, role)
  for (var i = 0; i < mine.length; i++) if (mine[i].key === remembered) return mine[i]
  return mine.length > 0 ? mine[0] : null
}

// The curve card's heading for a role: "CPU fan", "GPU fan"; the case
// curves drive every case fan, so "Case fans" with more than one.
function curveOwner(st, role) {
  var n = roleFans(st, role).length
  if (role === "case") return n > 1 ? "Case fans" : "Case fan"
  return (ROLE_SHORT[role] || plain(role)) + " fan"
}

// The curve's live operating point, labelled beside its dot on the chart
// (CurveEditor's live label, placed by liveLabelPos), as Segments parts:
// [["51","n"],["°C","w"],["→","h"],["46","n"],["%","w"]]. It is the
// temperature the curve is actually read at now, omarchy-fand's smoothed
// (held) one, so a change to the smoothing shows in it, and the speed the
// curve sets there: the page's one temperature for the picked fan. The
// tooltip (liveTip) says it is the smoothed reading, with the sensor's
// instantaneous one. [] without a reading.
function liveParts(st, tab, points) {
  if (!tab) return []
  var s = sensor(st, tab.sensor)
  if (!s || s.ok === false) return []
  var held = Number(s.held !== undefined && s.held !== null ? s.held : s.temp)
  if (!isFinite(held)) return []
  var p = interp(points || tab.points, held)
  return [[String(Math.round(held)), "n"], ["°C", "w"], ["→", "h"], [String(Math.round(p)), "n"], ["%", "w"]]
}

// Where the live label goes beside the live dot at (`dx`, `dy`): `w` × `h`
// is the label, `plot` {left, top, right, bottom} the chart's plot area,
// `gap` the room between dot and label. A curve never falls as the
// temperature rises, so below-right of the dot is free of it (the curve
// there is at or above the dot) and so is above-left: below-right first,
// above-left when that leaves the plot, clamped inside it as a last
// resort. {x, y, side: "below-right" | "above-left"} (the label's
// top-left corner).
function liveLabelPos(dx, dy, w, h, plot, gap) {
  var g = Number(gap) || 0
  var p = plot || { left: 0, top: 0, right: 0, bottom: 0 }
  var clampX = function(x) { return Math.max(p.left, Math.min(p.right - w, x)) }
  var clampY = function(y) { return Math.max(p.top, Math.min(p.bottom - h, y)) }
  var x = dx + g, y = dy + g
  if (x + w <= p.right && y + h <= p.bottom) return { x: x, y: y, side: "below-right" }
  return { x: clampX(dx - g - w), y: clampY(dy - g - h), side: "above-left" }
}

// The fan picker's readout for a fan: its rpm (rpmParts), and for the
// picked fan the duty omarchy-fand commands, "928 rpm · 43 %" (none in
// BIOS mode, where it commands nothing). Segments parts; a fan that should
// spin but does not reads "stalled" in urgent.
function pickerParts(f, picked) {
  var rpm = rpmParts(f)
  var out = rpm[1] !== "" ? [[rpm[0], "n"], [rpm[1], "w"]] : [[rpm[0], f && f.stalled ? "u" : "w"]]
  var pct = f && f.percent !== null && f.percent !== undefined && isFinite(Number(f.percent)) ? Math.round(Number(f.percent)) : null
  if (picked && pct !== null && !(f && f.stalled)) out = out.concat([["·", "h"], [String(pct), "n"], ["%", "w"]])
  return out
}

// ---- smoothing: how fast the fans follow the curve ---------------------------
// omarchy-fand runs every curve set with a ramp up and a ramp down rate
// (%/s) and a hysteresis (°C a sensor must fall before the fans slow).
// The panel says the rates as the time a full sweep (0 → 100 %) takes,
// "Speed up over 3 s", so bigger reads slower; the hysteresis as
// "Ignore drops under 2 °C". omarchy-fand's ranges (its `tuning` command
// clamps to them; omarchy-ocd's FanTune::validate refuses outside them):
// ramp up 1–100 %/s, ramp down 0.5–100 %/s, hysteresis 0–10 °C. The
// steppers walk SMOOTH_SECONDS, capped per rate by its range (100 s for
// the ramp up, 200 s for the ramp down); the hysteresis in 1 °C steps.
var TUNING_BOUNDS = { ramp_up: [1, 100], ramp_down: [0.5, 100], hysteresis: [0, 10] }
var TUNING_KEYS = ["ramp_up", "ramp_down", "hysteresis"]
var SMOOTH_SECONDS = [1, 2, 3, 4, 5, 6, 8, 10, 12, 15, 20, 25, 30, 40, 50, 60, 80, 100, 120, 150, 200]

// The sweep time a rate gives, in seconds (100 % at `rate` %/s); NaN for
// no rate.
function smoothSeconds(rate) {
  var r = Number(rate)
  return rate === null || rate === undefined || !isFinite(r) || r <= 0 ? NaN : 100 / r
}

// The rate for a sweep time, %/s, rounded to 0.001 and inside the key's
// range.
function smoothRate(seconds, key) {
  var b = TUNING_BOUNDS[key] || TUNING_BOUNDS.ramp_up
  var r = 100 / Math.max(0.001, Number(seconds))
  return Math.round(Math.max(b[0], Math.min(b[1], r)) * 1000) / 1000
}

// The steps a rate's stepper walks: SMOOTH_SECONDS up to its range's end.
function smoothSteps(key) {
  var b = TUNING_BOUNDS[key] || TUNING_BOUNDS.ramp_up
  var most = 100 / b[0]
  return SMOOTH_SECONDS.filter(function(s) { return s <= most + 1e-9 })
}

// The step nearest `seconds` (the stepper's position); 0 for none.
function smoothIndex(seconds, key) {
  var steps = smoothSteps(key)
  var s = Number(seconds)
  if (!isFinite(s)) return 0
  var best = 0
  for (var i = 1; i < steps.length; i++) if (Math.abs(steps[i] - s) < Math.abs(steps[best] - s)) best = i
  return best
}

// One step from `seconds` in direction `dir` (±1): the next step strictly
// past it, so a time between two steps (a preset's 33 s) goes to the
// neighbour on that side; null at the end of the range.
function smoothStep(seconds, dir, key) {
  var steps = smoothSteps(key)
  var s = Number(seconds)
  if (!isFinite(s)) return steps[0]
  if (dir > 0) { for (var i = 0; i < steps.length; i++) if (steps[i] > s + 0.05) return steps[i] }
  else { for (var j = steps.length - 1; j >= 0; j--) if (steps[j] < s - 0.05) return steps[j] }
  return null
}

// A sweep time as the stepper and the summary print it: "3 s", "33 s".
function secondsText(seconds) {
  var s = Number(seconds)
  return isFinite(s) ? Math.max(1, Math.round(s)) + " s" : "—"
}

// omarchy-fand's tuning as numbers {ramp_up, ramp_down, hysteresis}; null
// without a complete one.
function tuningOf(t) {
  if (!t || typeof t !== "object") return null
  var out = {}
  for (var i = 0; i < TUNING_KEYS.length; i++) {
    var v = t[TUNING_KEYS[i]]
    if (v === null || v === undefined || !isFinite(Number(v))) return null
    out[TUNING_KEYS[i]] = Number(v)
  }
  return out
}

// The Smoothing section's summary in its controls' words ("Speed up over",
// "Slow down over", "Ignore drops under"): "speed up 3 s · slow down 20 s ·
// ignore < 2 °C", as Segments parts; [] without a tuning.
function smoothingParts(tuning) {
  var t = tuningOf(tuning)
  if (!t) return []
  var up = secondsText(smoothSeconds(t.ramp_up)).split(" "), down = secondsText(smoothSeconds(t.ramp_down)).split(" ")
  return [["speed up", "w"], [up[0], "n"], [up[1], "w"], ["·", "h"], ["slow down", "w"], [down[0], "n"], [down[1], "w"], ["·", "h"],
    ["ignore <", "w"], [String(Math.round(t.hysteresis)), "n"], ["°C", "w"]]
}

// `tuning` with one setting changed: a rate given as a sweep time
// (`value` seconds, smoothRate), the hysteresis in °C (rounded, clamped).
// null without a complete tuning or for an unknown key.
function withTuning(tuning, key, value) {
  var t = tuningOf(tuning)
  if (!t || TUNING_KEYS.indexOf(key) < 0 || !isFinite(Number(value))) return null
  if (key === "hysteresis") {
    var b = TUNING_BOUNDS.hysteresis
    t.hysteresis = Math.max(b[0], Math.min(b[1], Math.round(Number(value))))
  } else {
    t[key] = smoothRate(value, key)
  }
  return t
}

// The live edit a smoothing step sends, through the same path as a curve
// drag (a built-in forks into Custom): while the profile's own curves run
// only the tuning ({"fans.tuning": t}); off a preset (or omarchy-fand's
// orphan slot) the running curve set too, as the profile's own, so the
// curves stay what they were and run with the new smoothing. null without
// a complete tuning.
function tuningEdit(curves, tuning, ownRunning) {
  var t = tuningOf(tuning)
  if (!t) return null
  if (ownRunning) return { "fans.tuning": t }
  var set = {}
  var src = curves && typeof curves === "object" ? curves : {}
  for (var role in src) {
    set[role] = {}
    for (var sid in src[role]) set[role][sid] = clonePoints(src[role][sid]).map(function(p) { return [Math.round(p[0]), Math.round(p[1])] })
  }
  if (Object.keys(set).length === 0) return null
  return { "fans.profile": "custom", "fans.curves": set, "fans.tuning": t }
}

// The live label's tooltip: what it reads (the smoothed temperature
// the curve reads, not the sensor's instantaneous one), why, the speed it
// sets, and what the sensor itself reads.
function liveTip(st, tab) {
  if (!tab) return ""
  var s = sensor(st, tab.sensor)
  if (!s) return ""
  var name = plain(s.label || tab.sensor)
  var now = Number(s.temp)
  var head = "Where the curve is now: the smoothed " + name + " temperature it reads, and the speed it sets there. "
    + "omarchy-fand smooths the sensor so short spikes do not make the fans hunt, so it can differ from the instantaneous reading"
  if (isFinite(now)) return head + " (the sensor reads " + Math.round(now) + " °C)."
  return head + "."
}

// The card heading: what the chart plots, said once, "Speed % by CPU
// temperature" (the fan picker above names whose curve it is); with the
// curve switch (a role with two curves) the sensor names are the switch,
// so just "Speed % by".
function headingAxis(st, tab, switched) {
  if (!tab) return ""
  return switched ? "Speed % by" : "Speed % by " + axisLabel(st, tab)
}

// The curve's help (the card's "?", and the "?" / F1 key): what a drag
// does here first (the line that used to sit under the chart) and where it
// is saved, then the rest. `t` is strings.t; `edit` {fork, active,
// target} where an edit goes (lib/cpu.js editStrip's view: a built-in
// `active` forks into `target`, "Custom"; null when unknown);
// `stopText` / `followsText` the page's.
function curveHelp(t, edit, calibrating, bios, stopText, followsText) {
  var first = calibrating ? t("fans.curve.hint.busy")
    : bios ? t("fans.curve.hint.bios")
    : edit && edit.fork ? String(t("fans.curve.hint.fork")).replace("%1", plain(edit.active)).split("%2").join(plain(edit.target))
    : edit && edit.target ? String(t("fans.curve.hint")).replace("%1", plain(edit.target))
    : String(t("fans.curve.hint.bare"))
  return [first, t("fans.curve.help"), stopText || "", followsText ? followsText + "." : ""]
    .filter(function(s) { return s !== "" }).join(" ")
}

// The curve switch inside the card for a role with several curves:
// [{value: key, label: "CPU"}] by sensor name; [] for a single curve.
function sensorOptions(st, tabs, role) {
  var mine = roleTabs(tabs, role)
  if (mine.length < 2) return []
  return mine.map(function(t) { return { value: t.key, label: plain((sensor(st, t.sensor) || {}).label || t.sensor) } })
}

// Every sensor for the Sensors section: omarchy-fand's (the curve inputs,
// the CPU included) then the board's (read-only, Fans.boardSensors), each
// {id, label, temp, text, urgent, tip, board}.
function sensorList(st, oc) {
  var out = []
  var fand = st && st.sensors ? st.sensors : []
  for (var i = 0; i < fand.length; i++) {
    var s = fand[i]
    var lost = s.ok === false
    var temp = s.temp === null || s.temp === undefined ? NaN : Number(s.temp)
    var held = Number(s.held)
    var tip = "Fan curves can follow it" + (isFinite(held) && isFinite(temp) && Math.round(held) !== Math.round(temp) ? "; smoothed " + Math.round(held) + " °C" : "")
      + (isFinite(Number(s.critical)) ? "; critical at " + Math.round(Number(s.critical)) + " °C" : "")
    out.push({ id: String(s.id), label: plain(s.label || s.id), temp: temp, text: lost ? "lost" : formatTemp(temp),
      urgent: lost || (isFinite(temp) && temp >= Number(s.critical)), lost: lost, tip: tip, board: false })
  }
  var board = boardSensors(oc)
  for (var j = 0; j < board.length; j++) {
    var b = board[j]
    out.push({ id: b.id, label: b.label, temp: b.temp, text: b.text, urgent: false, lost: false, tip: b.tip, board: true })
  }
  return out
}

// The Sensors section's summary: a sensor in trouble (lost or at its
// critical temperature) first, in urgent; else the hottest reading,
// "hottest Chipset 55 °C". Segments parts; [] with no reading.
function sensorSummary(list) {
  var l = list || []
  for (var i = 0; i < l.length; i++) {
    if (!l[i].urgent) continue
    return l[i].lost ? [[l[i].label, "f"], ["lost", "u"]] : [[l[i].label, "f"], [String(Math.round(l[i].temp)), "u"], ["°C", "u"]]
  }
  var best = null
  for (var j = 0; j < l.length; j++) if (isFinite(l[j].temp) && (best === null || l[j].temp > best.temp)) best = l[j]
  if (!best) return []
  return [["hottest", "w"], [best.label, "h"], [String(Math.round(best.temp)), "n"], ["°C", "w"]]
}

// The fan picker's rpm figure and its unit: ["874", "rpm"]; ["off", ""]
// at rest; ["stalled", ""] when it should spin; ["—", ""] unread.
function rpmParts(f) {
  var t = rpmText(f)
  var m = /^(\d+) rpm$/.exec(t)
  return m ? [m[1], "rpm"] : [t, ""]
}

if (typeof module !== "undefined") {
  module.exports = {
    ROLE_SHORT: ROLE_SHORT, PROFILE_ICONS: PROFILE_ICONS, PROFILE_SHORT: PROFILE_SHORT, PROFILE_NAMES: PROFILE_NAMES, profileName: profileName, rpmScale: rpmScale, T_MIN: T_MIN, T_MAX: T_MAX,
    plain: plain, sensor: sensor, sensorTemp: sensorTemp, formatTemp: formatTemp, connectedFans: connectedFans,
    curveTabs: curveTabs, findTab: findTab, interp: interp, clonePoints: clonePoints, movePoint: movePoint,
    addPoint: addPoint, removePoint: removePoint, pointsArg: pointsArg, curveRequest: curveRequest,
    ignoresPwm: ignoresPwm, hasMax: hasMax, fanTag: fanTag, fanHint: fanHint, retestRunning: retestRunning, modeLabel: modeLabel,
    profileLabel: profileLabel, profileShort: profileShort, profileOptions: profileOptions, caption: caption, calibrationText: calibrationText,
    curveOptions: curveOptions, curveValue: curveValue, curveChoice: curveChoice, curveEdit: curveEdit, overlayFans: overlayFans, fansSettled: fansSettled,
    fanRows: fanRows, rpmText: rpmText, percentText: percentText, speedShare: speedShare, hasStall: hasStall,
    hasCritical: hasCritical, cpuFanRpm: cpuFanRpm,
    sensorRows: sensorRows, fanName: fanName, maxRpm: maxRpm, axisLabel: axisLabel,
    stopZoneEnd: stopZoneEnd, stopMeaning: stopMeaning, stopZoneLabel: stopZoneLabel, stopText: stopText,
    followsText: followsText, commandShare: commandShare, commandText: commandText,
    readoutText: readoutText, liveReadoutText: liveReadoutText, meterText: meterText, fanTip: fanTip, boardSensors: boardSensors,
    KEY_MODES: KEY_MODES, KEY_STEP_C: KEY_STEP_C, KEY_STEP_PCT: KEY_STEP_PCT, nextKeyMode: nextKeyMode, nearestPoint: nearestPoint,
    nudgePoint: nudgePoint, keyReadoutText: keyReadoutText,
    fanCount: fanCount, roleTabs: roleTabs, fanColumns: fanColumns, roleTab: roleTab, curveOwner: curveOwner, headingAxis: headingAxis, curveHelp: curveHelp,
    liveParts: liveParts, liveTip: liveTip, sensorOptions: sensorOptions, sensorList: sensorList, sensorSummary: sensorSummary, rpmParts: rpmParts,
    CAPTION_WORDS: CAPTION_WORDS, editNotice: editNotice, liveLabelPos: liveLabelPos, pickerParts: pickerParts,
    TUNING_BOUNDS: TUNING_BOUNDS, TUNING_KEYS: TUNING_KEYS, SMOOTH_SECONDS: SMOOTH_SECONDS, smoothSeconds: smoothSeconds, smoothRate: smoothRate,
    smoothSteps: smoothSteps, smoothIndex: smoothIndex, smoothStep: smoothStep, secondsText: secondsText, tuningOf: tuningOf,
    smoothingParts: smoothingParts, withTuning: withTuning, tuningEdit: tuningEdit
  }
}
