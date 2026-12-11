require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const F = require("../lib/fans.js")
const M = require("../Model.js")

// A trimmed omarchy-fand status (what the `fans` proxy's `status` returns).
const status = {
  time: 1000, mode: "curve", profile: "balanced",
  profiles: [{ id: "silent", label: "Silent" }, { id: "balanced", label: "Balanced" }, { id: "performance", label: "Performance" }],
  curves: {
    cpu: { cpu: [[40, 10], [85, 100]] },
    case: { cpu: [[45, 10], [88, 100]], gpu: [[60, 10], [95, 100]], vram: [[70, 0], [100, 100]] },
  },
  sensors: [
    { id: "cpu", label: "CPU", temp: 45.2, held: 45, critical: 90, ok: true },
    { id: "gpu", label: "GPU", temp: 72, held: 72, critical: 97, ok: true },
  ],
  fans: [
    { id: "it8689/pwm1", label: "CPU fan", role: "cpu", connected: true, calibrated: true, rpm: 812, percent: 35, stalled: false },
    { id: "it8689/pwm2", label: "System fan 1", role: "case", connected: true, seen_spinning: true, rpm: 640, percent: 30, stalled: false },
    { id: "it8689/pwm4", label: "System fan 3", role: "case", connected: false, rpm: 0, stalled: false },
  ],
  calibration: null,
  message: "",
}

test("the fans page is wired into the rail", () => {
  assert.equal(M.pageSource("fans"), "pages/Fans.qml")
})

test("curve tabs skip sensors this machine lacks and roles without fans", () => {
  const tabs = F.curveTabs(status)
  assert.deepEqual(tabs.map(t => t.key), ["cpu:cpu", "case:cpu", "case:gpu"])
  assert.deepEqual(tabs.map(t => t.label), ["CPU  CPU temp", "Case  CPU temp", "Case  GPU temp"], "every tab fan, then sensor; five of them must fit the strip")
  assert.deepEqual(tabs.map(t => [t.fan, t.sensorText]), [["CPU", "CPU temp"], ["Case", "CPU temp"], ["Case", "GPU temp"]], "the page draws the fan in normal text, the sensor dim")
  const noCase = { ...status, fans: [status.fans[0]] }
  assert.deepEqual(F.curveTabs(noCase).map(t => t.key), ["cpu:cpu"])
  assert.equal(F.findTab(tabs, "missing").key, "cpu:cpu")
  assert.equal(F.findTab(tabs, "case:gpu").key, "case:gpu")
  assert.equal(F.findTab([], "x"), null)
  assert.deepEqual(F.curveTabs(null), [])
})

test("movePoint keeps curves monotonic", () => {
  const pts = [[40, 10], [60, 30], [80, 100]]
  assert.deepEqual(F.movePoint(pts, 1, 90, 5), [[40, 10], [79, 10], [80, 100]])
  assert.deepEqual(F.movePoint(pts, 1, 20, 200), [[40, 10], [41, 100], [80, 100]])
  assert.deepEqual(F.movePoint(pts, 0, -10, -10), [[0, 0], [60, 30], [80, 100]])
  assert.deepEqual(pts, [[40, 10], [60, 30], [80, 100]], "input untouched")
})

test("add/remove points", () => {
  const pts = [[40, 10], [80, 100]]
  assert.deepEqual(F.addPoint(pts, 60.4, 5), [[40, 10], [60, 10], [80, 100]])
  assert.deepEqual(F.addPoint(pts, 40, 50), pts, "no duplicate temps")
  assert.deepEqual(F.removePoint(pts, 0), pts, "keeps two points")
  assert.deepEqual(F.removePoint([[1, 1], [2, 2], [3, 3]], 1), [[1, 1], [3, 3]])
  assert.equal(F.pointsArg(pts), "40:10,80:100")
})

test("curve request carries integer points for omarchy-fand", () => {
  const tab = F.findTab(F.curveTabs(status), "case:gpu")
  const req = F.curveRequest(tab, [[60.4, 10.2], [95, 100]])
  assert.deepEqual(req, { cmd: "curve", role: "case", sensor: "gpu", points: [[60, 10], [95, 100]] })
  assert.equal(F.curveRequest(null, [[1, 1]]), null)
})

test("fans copy: no y axis title (the ticks end in %), the BIOS switch in words, no on-screen 'profile' (a CPU/GPU word)", () => {
  const strings = require("../i18n/en.json")
  assert.equal(strings["fans.curve.yaxis"], undefined)
  const editor = require("fs").readFileSync(require("path").join(__dirname, "../components/CurveEditor.qml"), "utf8")
  assert.ok(!/yAxisLabel/.test(editor), "the editor draws no y axis title")
  assert.equal(strings["fans.bios"], "Hand fans to BIOS", "the bottom row's switch says what it does")
  assert.match(strings["fans.bios.info"], /motherboard's own curve/)
  assert.equal(strings["fans.bios.tip"], undefined, "folded into the curve card's help")
  assert.match(strings["fans.curve.hint.fork"], /^Drag a point to edit\. %1 is built in, so the first change saves a copy as %2/, "the curve help's first sentence says where a drag goes")
  assert.ok(!/right-click/i.test(strings["fans.curve.help"]), "said once, in the first sentence")
  for (const k of Object.keys(strings)) {
    // "profile" is the overclock profile a curve belongs to; a curve itself
    // is never a "fan profile" on screen.
    if (k.indexOf("fans.") === 0 && typeof strings[k] === "string") assert.ok(!/fan profile|curve profile/i.test(strings[k]), k + " must say curve, not fan profile")
  }
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  const order = page.match(/readonly property var focusables: \[(.*)\]/)[1].split(",").map(s => s.trim())
  assert.deepEqual(order, ["fandCard", "presetTabs", "fanPicker", "retestStop", "curveSwitch", "curveEditor"], "Tab walks the page top to bottom: the curve sets, the fan picker (over the chart) and its re-test, the card's curve switch and points")
  assert.match(page, /\.concat\(smoothSection\.keys\(\[upStepper, downStepper, holdStepper\]\)\)\s*\.concat\(sensorsSection\.keys\(\[\]\)\)\s*\.concat\(\[calibrateButton, biosToggle\]\)/,
    "then Smoothing and its steppers, Sensors, Calibrate and the BIOS switch")
})

test("profile options are short enough for one segmented row", () => {
  assert.deepEqual(F.profileOptions(status), [
    { value: "silent", label: "Quiet" },
    { value: "balanced", label: "Normal" },
    { value: "performance", label: "Cool" },
  ])
  assert.deepEqual(F.profileOptions(null), [])
})

test("fan rows take live rpm and percent from the pushed oc status", () => {
  const oc = { fans: { available: true, fans: [{ id: "it8689/pwm1", label: "CPU fan", role: "cpu", rpm: 900, percent: 42 }] } }
  const rows = F.fanRows(status, oc)
  assert.deepEqual(rows.map(r => r.id), ["it8689/pwm1", "it8689/pwm2"])
  assert.equal(rows[0].rpm, 900)
  assert.equal(rows[0].percent, 42)
  assert.equal(rows[1].rpm, 640, "a fan the oc status lacks keeps omarchy-fand's reading")
  assert.equal(rows[1].percent, 30)
  assert.deepEqual(F.fanRows(status, null).map(r => r.rpm), [812, 640])
  assert.deepEqual(F.fanRows(null, oc), [])
})

test("rpm and percent text", () => {
  assert.equal(F.rpmText({ rpm: 812 }), "812 rpm")
  assert.equal(F.rpmText({ rpm: null }), "—")
  assert.equal(F.rpmText({ rpm: 0 }), "off", "a resting fan")
  assert.equal(F.rpmText({ rpm: 0, stalled: true }), "stalled")
  assert.equal(F.percentText({ percent: 35.3 }), "35 %")
  assert.equal(F.percentText({ percent: null }), "")
  assert.equal(F.commandText({ percent: 35.3 }), "PWM 35 %", "the commanded duty: tooltip text only, no mark on the rpm bar")
  assert.equal(F.commandText({ percent: null }), "", "BIOS mode: nothing commanded")
  assert.equal(F.readoutText(57.4, 12.2), "57 °C → 12 %")
  assert.equal(F.liveReadoutText(65.4, 20.2), "smoothed 65 °C → 20 % PWM", "the live readout names the smoothed temperature and the PWM it commands")
  assert.equal(F.liveReadoutText(65.4, 20.2, 61), "smoothed 65 °C → 20 % PWM", "no 'now' reading: the sensor figure is not repeated")
})

test("the meter is rpm over one scale shared by every fan", () => {
  assert.equal(F.speedShare({ percent: 35, rpm: 500, max_rpm: 1000 }, 1000), 0.5, "rpm share, not the command")
  assert.equal(F.speedShare({ percent: null, rpm: 500, max_rpm: 1000 }, 1000), 0.5, "BIOS mode: still the rpm share")
  assert.equal(F.speedShare({ percent: 35, rpm: 500 }, 2000), 0.25, "no calibrated max (GPU fan): same scale, it gets a bar")
  assert.equal(F.speedShare({ percent: 35, rpm: 500 }, 0), 0, "no scale: no bar")
  assert.equal(F.speedShare({ percent: null, rpm: null }, 1000), 0)
  assert.equal(F.speedShare(null, 1000), 0)
  const fans = [{ rpm: 900, max_rpm: 1580 }, { rpm: 300, max_rpm: 1650 }, { rpm: 3059 }, { rpm: 0 }]
  assert.equal(F.rpmScale(fans), 3500, "the largest of the calibrated maxima and the rpm seen, rounded up to 500")
  assert.equal(F.rpmScale(fans.slice(0, 2)), 2000)
  assert.equal(F.rpmScale([]), 500)
  assert.equal(F.rpmScale([{ rpm: null }]), 500)
  assert.equal(F.hasMax({ max_rpm: 1650 }), true)
  assert.equal(F.hasMax({ max_rpm: 0 }), false)
  assert.equal(F.hasMax({}), false)
  assert.equal(F.hasMax(null), false)
  assert.equal(F.speedShare({ percent: 35, rpm: 1500, max_rpm: 1000 }, 1000), 1, "clamped")
  assert.equal(F.commandShare({ percent: 35 }), 0.35)
  assert.equal(F.commandShare({ percent: null }), 0)
  assert.equal(F.hasCommand, undefined, "no duty mark on the rpm track: the status has no floor rpm to place it with")
})

test("labels", () => {
  assert.equal(F.modeLabel(status, true), "curve")
  assert.equal(F.modeLabel({ ...status, mode: "auto" }, true), "BIOS")
  assert.equal(F.modeLabel({ ...status, calibration: { progress: 0.42 } }, true), "calibrating 42 %")
  assert.equal(F.modeLabel(null, true), "offline")
  assert.equal(F.profileLabel(status), "Normal", "the display name, the daemon id stays on the wire")
  assert.equal(F.profileLabel({ ...status, profile: "custom" }), "Edited", "the daemon's custom curve, not to be taken for the custom overclock profile")
  assert.equal(F.profileName("mine", "<b>"), "‹b›", "an unknown id keeps the daemon's label")
  assert.equal(F.formatTemp(45.2), "45 °C")
  assert.equal(F.formatTemp(NaN), "—")
  assert.equal(F.sensorTemp(status, "cpu"), 45.2)
  assert.ok(Number.isNaN(F.sensorTemp(status, "nvme")))
  assert.equal(F.hasCritical(status), false)
  assert.equal(F.hasCritical({ ...status, sensors: [{ ...status.sensors[0], temp: 91 }] }), true)
  assert.equal(F.hasStall(status), false)
  assert.equal(F.cpuFanRpm(status), 812)
})

// The Fans page in the profile system: what runs, by one name on Home and
// the Fans page alike (Model.fanCurveState).
const own = { cpu: { cpu: [[40, 10], [85, 100]] } }
const cs = (fand, mode, tune, active) => M.fanCurveState(fand, mode, tune, active)

test("fanCurveState: the curve actually running, read against the active profile", () => {
  const perf = { fans: { profile: "performance" } }
  assert.deepEqual(cs("performance", "curve", perf, "performance"), { kind: "preset", id: "performance", name: "Cool", setBy: "Perf" })
  assert.deepEqual(cs("silent", "curve", perf, "performance"), { kind: "preset", id: "silent", name: "Quiet", setBy: "" }, "the fans strayed from Perf's: no 'from'")
  assert.equal(cs("balanced", "curve", {}, "stock").setBy, "", "Stock leaves the fans alone")
  const custom = { fans: { profile: "custom", curves: own } }
  assert.deepEqual(cs("custom", "curve", custom, "custom"), { kind: "own", id: "custom", name: "Custom", setBy: "Custom" }, "the Custom profile's own curve")
  assert.equal(cs("custom", "curve", custom, "co-test").name, "co-test", "the owner's profile as typed")
  assert.deepEqual(cs("custom", "curve", perf, "performance"), { kind: "edited", id: "custom", name: "Edited", setBy: "" }, "omarchy-fand's slot with no profile behind it")
  assert.deepEqual(cs("custom", "curve", { fans: { profile: "silent", curves: own } }, "custom").kind, "edited", "own curves on file but a preset picked")
  assert.equal(cs("custom", "curve", { fans: { profile: "custom" } }, "custom").kind, "edited", "custom without curves: the old shared slot")
  assert.deepEqual(cs("performance", "auto", perf, "performance"), { kind: "bios", id: "performance", name: "BIOS control", setBy: "" })
  assert.equal(cs(null, "curve", perf, "performance").kind, "")
})

test("header caption: the curve actually running and where it comes from, BIOS control, and calibration text", () => {
  assert.equal(F.forkNote, undefined, "no separate fork note line: the strip says where edits go")
  const perf = { fans: { profile: "performance" } }
  assert.equal(F.caption({ ...status, profile: "performance" }, true, cs("performance", "curve", perf, "performance")), "Cool curve · Perf active")
  assert.equal(F.caption(status, true, cs("balanced", "curve", perf, "performance")), "Normal curve", "no profile chose it")
  assert.equal(F.caption({ ...status, profile: "custom" }, true, cs("custom", "curve", { fans: { profile: "custom", curves: own } }, "custom")), "Custom curve · hand-edited")
  assert.equal(F.caption({ ...status, profile: "custom" }, true, cs("custom", "curve", perf, "performance")), "Edited curve · not in a profile")
  assert.equal(F.caption({ ...status, profile: "custom" }, true, cs("custom", "curve", { fans: { profile: "custom", curves: own } }, "<b>")), "‹b› curve · hand-edited", "neutralised")
  assert.equal(F.profileShort({ ...status, profile: "performance" }), "Cool")
  assert.equal(F.caption({ ...status, mode: "auto" }, true, cs("balanced", "auto", perf, "performance")), "BIOS control", "the BIOS switch is the alternative to a curve")
  assert.equal(F.caption({ ...status, calibration: { kind: "calibrate", progress: 0.4 } }, true, cs("balanced", "curve", {}, "stock")), "Normal curve · calibrating", "the progress is the button's")
  assert.equal(F.caption({ ...status, calibration: { kind: "retest", progress: 0.4 } }, true), "Normal curve · re-testing", "no state: omarchy-fand's own name")
  assert.equal(F.caption({ ...status, mode: "auto", calibration: { kind: "calibrate" } }, true), "BIOS control · calibrating")
  assert.equal(F.caption(null, true), "Offline")
  assert.equal(F.fanCount(0), "No fans")
})

test("curve tabs: the presets, the profile's own curve named after it, Edited only while the orphan slot runs", () => {
  const st = { ...status, profiles: status.profiles.concat([{ id: "full", label: "Full" }, { id: "custom", label: "Custom" }]) }
  const perf = { fans: { profile: "performance" } }
  const presets = ["Quiet", "Normal", "Cool", "Full"]
  assert.deepEqual(F.curveOptions(st, cs("performance", "curve", perf, "performance"), false, "Perf").map(o => o.label), presets, "a built-in has no own curve: no fifth tab")
  const mine = { fans: { profile: "custom", curves: own } }
  const opts = F.curveOptions(st, cs("custom", "curve", mine, "custom"), true, "Custom")
  assert.deepEqual(opts[4], { value: "own", label: "Custom" }, "the tab reads Custom only while the Custom profile holds a hand-edited curve")
  assert.equal(F.curveValue(cs("custom", "curve", mine, "custom")), "own")
  assert.deepEqual(F.curveOptions(st, cs("custom", "curve", perf, "performance"), false, "Perf").map(o => o.label), presets.concat(["Edited"]), "the running curve always has a tab")
  assert.equal(F.curveValue(cs("custom", "curve", perf, "performance")), "custom")
  assert.equal(F.curveValue(cs("silent", "curve", mine, "custom")), "silent")
  assert.equal(F.curveValue(cs("silent", "auto", mine, "custom")), "", "BIOS: no tab")
  assert.deepEqual(F.curveOptions(null, null, false, ""), [])
})

test("curveChoice: a tab is a live edit of the active profile, or omarchy-fand's own switch back to what the profile sets", () => {
  const perf = { fans: { profile: "performance" } }
  const running = cs("silent", "curve", perf, "performance")
  assert.deepEqual(F.curveChoice("full", running, perf), { edit: { "fans.profile": "full" } }, "forks Perf into Custom")
  assert.deepEqual(F.curveChoice("performance", running, perf), { fand: { cmd: "profile", name: "performance" } }, "back to Perf's own curve: no copy")
  assert.equal(F.curveChoice("silent", running, perf), null, "the tab in force")
  const mine = { fans: { profile: "silent", curves: own } }
  assert.deepEqual(F.curveChoice("own", cs("silent", "curve", mine, "custom"), mine), { edit: { "fans.profile": "custom" } }, "the own curve back")
  assert.equal(F.curveChoice("custom", cs("custom", "curve", perf, "performance"), perf), null, "the orphan slot's tab only shows")
  assert.equal(F.curveChoice("", running, perf), null)
})

test("curveEdit: a drag saves the whole running set with the edited curve as the profile's own", () => {
  const tab = F.findTab(F.curveTabs(status), "case:gpu")
  const tuning = { ramp_up: 35, ramp_down: 5, hysteresis: 2 }
  const e = F.curveEdit(status.curves, tab, [[60.4, 10.2], [95, 100]], tuning, false)
  assert.equal(e["fans.profile"], "custom")
  assert.deepEqual(e["fans.curves"].case.gpu, [[60, 10], [95, 100]], "integer points")
  assert.deepEqual(e["fans.curves"].cpu.cpu, [[40, 10], [85, 100]], "the other curves as they run")
  assert.deepEqual(e["fans.tuning"], tuning, "the preset's ramp rates go with the first edit")
  assert.notEqual(e["fans.curves"].cpu.cpu, status.curves.cpu.cpu, "a copy")
  assert.equal(F.curveEdit(status.curves, tab, [[60, 10]], tuning, true)["fans.tuning"], undefined, "the own curve keeps the profile's")
  assert.equal(F.curveEdit(status.curves, null, [[60, 10]], tuning, false), null)
})

test("overlayFans / fansSettled: a sent fan edit shows at once, until the status carries it", () => {
  const perf = { cpu: { governor: "performance" }, fans: { profile: "performance" } }
  const ch = { "fans.profile": "custom", "fans.curves": own }
  const o = F.overlayFans(perf, ch)
  assert.equal(o.fans.profile, "custom")
  assert.equal(o.cpu.governor, "performance")
  assert.equal(perf.fans.profile, "performance", "the status' tune is left alone")
  assert.equal(F.overlayFans(perf, null), perf)
  assert.equal(F.fansSettled(perf, ch), false)
  assert.equal(F.fansSettled(o, ch), true)
  assert.equal(F.fansSettled({ fans: { profile: "custom" } }, ch), false, "curves not there yet")
  assert.equal(F.fansSettled(perf, null), true)
})

test("Home's rows say the profile's own curve as such: '<Name> curve'", () => {
  assert.equal(M.fanEffect({ profile: "performance" }), "Cool curve")
  assert.equal(M.fanEffect({ profile: "custom", curves: own }, "co-test"), "co-test curve", "named after the profile, as fanCurveState")
  assert.equal(M.fanEffect({ profile: "custom", curves: own }), "Own curve")
  assert.equal(M.fanEffect({ profile: "silent", curves: own }), "Quiet curve", "own curves on file, a preset picked")
  assert.equal(M.fanEffect(null), "")
  assert.deepEqual(M.profileEffect({ name: "custom", tune: { cpu: { governor: "performance" }, fans: { profile: "custom", curves: own } } }), ["full speed", "Custom curve"])
  assert.equal(M.profileSummary({ name: "custom", tune: { fans: { profile: "custom", curves: own } } }), "own fan curve")
  const st = {
    active: "custom",
    profiles: [{ name: "custom", tune: { fans: { profile: "custom", curves: own } } }, { name: "performance", builtin: true, tune: { fans: { profile: "performance" } } }],
    fans: { available: true, profile: "custom", mode: "curve", fans: [{ id: "a", role: "cpu", rpm: 800 }] },
  }
  assert.deepEqual(M.homeFans(st, "Edited").detail, [["  Custom curve", "w"]], "the Custom profile's own curve, whatever omarchy-fand calls its slot")
  assert.deepEqual(M.homeFans({ ...st, active: "performance" }, "Edited").detail, [["  Edited curve", "w"]], "the slot with no profile behind it")
  assert.deepEqual(M.homeFans({ ...st, active: "performance", fans: { ...st.fans, profile: "performance" } }, "Cool").detail, [["  Cool curve", "w"]])
  assert.deepEqual(M.homeFans({ ...st, fans: { ...st.fans, mode: "auto" } }, "Cool").detail, [["  BIOS control", "w"]], "the board runs them")
})

test("calibration text", () => {
  assert.equal(F.calibrationText(status), "")
  assert.equal(F.calibrationText({ ...status, calibration: { kind: "calibrate", step: "CPU fan: finding start", progress: 0.3 } }), "CPU fan: finding start · 30 %")
  assert.equal(F.calibrationText({ ...status, calibration: { kind: "calibrate", progress: 0.3 } }), "Calibrating 30 %")
  assert.equal(F.calibrationText({ ...status, calibration: { kind: "retest", progress: 0.5 } }), "Re-testing 50 %")
})

test("sensor row: every sensor but the header's, in °C, lost or critical as urgent", () => {
  const st = { ...status, sensors: [...status.sensors, { id: "vram", label: "VRAM", temp: 66, critical: 102, ok: true }, { id: "nvme", label: "NVMe", temp: null, critical: 75, ok: false }] }
  const rows = F.sensorRows(st, "cpu")
  assert.deepEqual(rows.map(r => r.label), ["GPU", "VRAM", "NVMe"])
  assert.deepEqual(rows.map(r => r.text), ["72 °C", "66 °C", "lost"])
  assert.deepEqual(rows.map(r => r.urgent), [false, false, true])
  assert.equal(F.sensorRows({ ...st, sensors: [{ id: "gpu", label: "GPU", temp: 97, critical: 97, ok: true }] }, "cpu")[0].urgent, true)
  assert.deepEqual(F.sensorRows(st, null).map(r => r.label), ["CPU", "GPU", "VRAM", "NVMe"])
  assert.deepEqual(F.sensorRows(null, "cpu"), [])
})

test("fan names match the Overview's (one name per fan everywhere)", () => {
  const fans = [
    { label: "CPU fan", role: "cpu" }, { label: "System fan 1", role: "case" }, { label: "System fan 2", role: "case" },
    { label: "GPU fan", role: "gpu" }, { label: "", id: "", role: "gpu" }, { label: "<i>x</i> fan" },
  ]
  assert.deepEqual(fans.map(F.fanName), ["CPU", "Case 1", "Case 2", "GPU", "GPU", "‹i›x‹/i›"], "the case fans named as the curve tabs name them")
  assert.deepEqual(fans.map(F.fanName), fans.map(M.fanName))
  assert.deepEqual(F.fanRows(status, null).map(r => r.name), ["CPU", "Case 1"])
})

test("the largest calibrated maximum for the Overview sparkline", () => {
  const two = { ...status, fans: [{ ...status.fans[0], max_rpm: 1650 }, { ...status.fans[1], max_rpm: 2100 }] }
  assert.equal(F.maxRpm(two), 2100, "any role: the largest")
  assert.equal(F.maxRpm(two, "cpu"), 1650)
  assert.equal(F.maxRpm({ ...status, fans: [{ ...status.fans[0], max_rpm: 1650 }] }, "cpu"), 1650)
  assert.equal(F.maxRpm(status, "cpu"), null, "uncalibrated: no max")
  assert.equal(F.maxRpm({ ...status, fans: [{ ...status.fans[0], max_rpm: 0 }] }, "cpu"), null)
  assert.equal(F.maxRpm(null, "cpu"), null)
})

test("curve section: source, axis label, stop zone and what 0 % means", () => {
  assert.equal(F.curveSource, undefined, "the Curve heading's hint is the commit model (instant), not the curve's name: the selector shows that")
  const tabs = F.curveTabs(status)
  assert.equal(F.axisLabel(status, tabs[0]), "CPU temperature", "the editor appends the arrow")
  assert.equal(F.axisLabel(status, tabs[2]), "GPU temperature")
  assert.equal(F.axisLabel(status, null), "")
  assert.equal(F.stopZoneEnd([[45, 0], [60, 12], [90, 100]]), 45)
  assert.equal(F.stopZoneEnd([[45, 0], [60, 0], [90, 100]]), 60, "the last 0 % point")
  assert.equal(F.stopZoneEnd([[40, 10], [85, 100]]), null, "never 0 %")
  assert.equal(F.stopZoneEnd([[40, 0], [85, 0]]), F.T_MAX, "always 0 %")
  assert.equal(F.stopZoneEnd([]), null)
  const st = { ...status, fans: [
    { id: "a", role: "cpu", connected: true, calibrated: true, allow_stop: false, rpm: 500, reason: "cpu" },
    { id: "b", role: "case", connected: true, calibrated: true, allow_stop: true, rpm: 500, reason: "gpu" },
    { id: "c", role: "case", connected: true, calibrated: true, allow_stop: false, rpm: 500, reason: "gpu" },
    { id: "g", role: "gpu", kind: "gpu", connected: true, allow_stop: true, rpm: 0, reason: "vram" },
  ] }
  const t = F.curveTabs(st)
  const cpu = F.findTab(t, "cpu:cpu"), cas = F.findTab(t, "case:gpu")
  assert.equal(F.stopMeaning(st, "cpu"), "floor")
  assert.equal(F.stopMeaning(st, "case"), "mixed")
  assert.equal(F.stopMeaning({ ...st, fans: [st.fans[1]] }, "case"), "stop")
  assert.equal(F.stopMeaning(st, "nvme"), "")
  assert.equal(F.stopZoneLabel(st, cpu), "slowest")
  assert.equal(F.stopZoneLabel({ ...st, fans: [st.fans[1]] }, cas), "off")
  assert.equal(F.stopZoneLabel(st, cas), "off or slowest")
  assert.equal(F.stopZoneLabel(st, null), "")
  assert.equal(F.stopText(st, cpu), "At 0 % the CPU fan runs at its slowest calibrated speed.")
  assert.equal(F.stopText({ ...st, fans: [st.fans[1]] }, cas), "At 0 % case fans stop.")
  assert.equal(F.stopText(st, cas), "At 0 % some case fans stop, the others run at their slowest speed.")
  assert.equal(F.stopText(st, null), "")
})

test("a role with several curves follows the highest; one dim line says so without naming the curves again", () => {
  const sensors = [{ id: "cpu", label: "CPU" }, { id: "gpu", label: "GPU" }, { id: "vram", label: "VRAM" }]
  const st = {
    curves: { cpu: { cpu: [[40, 0], [85, 100]] }, gpu: { gpu: [[55, 0], [93, 100]], vram: [[80, 0], [100, 100]] }, case: { cpu: [[1, 1]], gpu: [[1, 1]], nvme: [[1, 1]] } },
    sensors,
    fans: [
      { id: "it/pwm1", role: "cpu", connected: true, calibrated: true, rpm: 800, reason: "cpu" },
      { id: "it/pwm2", role: "case", connected: true, calibrated: true, rpm: 800, reason: "cpu" },
      { id: "xe/gpu", kind: "gpu", role: "gpu", label: "GPU fan", connected: true, allow_stop: true, rpm: 0, reason: "vram" },
    ],
  }
  const tabs = F.curveTabs(st)
  const both = "Case fans and the GPU fan follow whichever of their curves asks for more"
  assert.equal(F.followsText(st, F.findTab(tabs, "gpu:gpu")), both, "the same line on every tab")
  assert.equal(F.followsText(st, F.findTab(tabs, "cpu:cpu")), both)
  const gpuOnly = { ...st, curves: { cpu: st.curves.cpu, gpu: st.curves.gpu, case: { cpu: [[1, 1]] } } }
  assert.equal(F.followsText(gpuOnly, tabs[0]), "The GPU fan follows whichever of its curves asks for more", "a curve whose sensor is missing does not count")
  const none = { ...st, curves: { cpu: st.curves.cpu } }
  assert.equal(F.followsText(none, tabs[0]), "", "one curve each: nothing to say")
  assert.equal(F.followsText(null, tabs[0]), "")
})

test("never-spinning uncalibrated headers are hidden", () => {
  const st = { ...status, fans: [...status.fans, { id: "it8689/pwm5", label: "x", role: "case", connected: true, calibrated: false, seen_spinning: false, rpm: 0 }] }
  assert.deepEqual(F.connectedFans(st).map(f => f.id), ["it8689/pwm1", "it8689/pwm2"])
})

test("PWM-deaf fans stay listed (they still report RPM)", () => {
  const st = { ...status, fans: [{ id: "it8689/pwm2", label: "S", role: "case", connected: true, calibrated: true, responsive: false, rpm: 1149 }] }
  assert.equal(F.connectedFans(st).length, 1)
})

test("PWM-deaf fans get a tag, a fix hint (in the row's tooltip) and a re-test state", () => {
  const deaf = { id: "it/pwm2", label: "System fan 1", connected: true, responsive: false, calibrated: false }
  const ok = { id: "it/pwm3", connected: true, responsive: true, calibrated: true }
  const empty = { id: "it/pwm4", connected: false, responsive: true, calibrated: false }
  assert.equal(F.ignoresPwm(deaf), true)
  assert.equal(F.ignoresPwm(ok), false)
  assert.equal(F.ignoresPwm(empty), false)
  assert.equal(F.fanTag(deaf), "ignores PWM")
  assert.equal(F.fanTag(ok), "")
  assert.equal(F.fanTag({ connected: true, calibrated: false }), "uncalibrated")
  assert.match(F.fanHint(deaf), /Voltage mode in the BIOS/)
  assert.equal(F.fanHint(ok), "")
  assert.match(F.fanTip(deaf), /^Ignores PWM\. 3-pin fan: set this header to Voltage mode/, "the tooltip carries the fix; nothing under the row")
  assert.equal(F.fanTip({ ...ok, rpm: 903, max_rpm: 1580, percent: 35 }), "903 of 1580 rpm\nPWM 35 % commanded")
  assert.equal(F.fanTip({ ...ok, rpm: 903, max_rpm: 1580, percent: null }), "903 of 1580 rpm", "BIOS mode: no command to name")
  assert.equal(F.fanTip({ connected: true, calibrated: false, rpm: 500, percent: 20 }), "PWM 20 % commanded", "no 'no bar' note: every fan has a bar on the shared scale")
  assert.equal(F.fanTip(null), "")
  const st = { calibration: { kind: "retest", progress: 0.5, fans: ["it/pwm2"] } }
  assert.equal(F.retestRunning(st, "it/pwm2"), true)
  assert.equal(F.retestRunning(st, "it/pwm3"), false)
  assert.equal(F.retestRunning({ calibration: { kind: "calibrate", fans: ["it/pwm2"] } }, "it/pwm2"), false)
  assert.equal(F.modeLabel({ ...st, time: 1 }, true), "re-testing 50 %")
  assert.equal(F.modeLabel({ calibration: { progress: 0.25 } }, true), "calibrating 25 %")
})

test("GPU fan is listed at rest and gets its own curve tab", () => {
  const st = {
    curves: { cpu: { cpu: [[40, 10], [85, 100]] }, gpu: { gpu: [[55, 0], [93, 100]], vram: [[80, 0], [100, 100]] } },
    sensors: [{ id: "cpu", label: "CPU" }, { id: "gpu", label: "GPU" }, { id: "vram", label: "VRAM" }],
    fans: [
      { id: "it/pwm1", role: "cpu", connected: true, calibrated: true, rpm: 800 },
      { id: "xe/gpu", kind: "gpu", role: "gpu", label: "GPU fan", connected: true, calibrated: false, rpm: 0 },
    ],
  }
  assert.deepEqual(F.connectedFans(st).map(f => f.id), ["it/pwm1", "xe/gpu"])
  assert.deepEqual(F.curveTabs(st).map(t => t.label), ["CPU  CPU temp", "GPU  GPU temp", "GPU  VRAM temp"])
  assert.equal(F.fanTag(st.fans[1]), "", "no calibrated max: the row reads just \"off\"; the tooltip says why there is no bar")
  assert.equal(F.fanTip({ ...st.fans[1], percent: 0 }), "PWM 0 % commanded")
  assert.equal(F.rpmText(st.fans[1]), "off")
  assert.equal(F.fanTag({ ...st.fans[1], max_rpm: 3000 }), "", "with a max the GPU fan reads like any other")
  assert.equal(F.fanTip({ ...st.fans[1], max_rpm: 3000, rpm: 1500 }), "1500 of 3000 rpm")
})

test("fan labels from the daemon are shown as plain text, markup neutralised", () => {
  const st = { ...status, fans: [{ ...status.fans[0], label: "<img src=x>" }] }
  assert.equal(F.fanRows(st, null)[0].label, "‹img src=x›")
  assert.equal(F.curveTabs({ ...st, sensors: [{ id: "cpu", label: "<b>CPU</b>" }] })[0].label, "CPU  ‹b›CPU‹/b› temp")
})

test("keyboard on the curve: select the nearest point, nudge by 1 °C or 5 % within the daemon's rules", () => {
  const pts = [[30, 0], [50, 20], [70, 60], [90, 100]]
  assert.equal(F.nearestPoint(pts, 63), 2)
  assert.equal(F.nearestPoint(pts, NaN), 0)
  assert.equal(F.nearestPoint([], 50), -1)
  assert.deepEqual(F.KEY_MODES, ["select", "temp", "duty"])
  assert.equal(F.nextKeyMode("select"), "temp")
  assert.equal(F.nextKeyMode("temp"), "duty")
  assert.equal(F.nextKeyMode("duty"), "select")
  assert.equal(F.nextKeyMode("junk"), "select")
  assert.deepEqual(F.nudgePoint(pts, 1, 1, 0), [[30, 0], [51, 20], [70, 60], [90, 100]])
  assert.deepEqual(F.nudgePoint(pts, 1, 0, -5), [[30, 0], [50, 15], [70, 60], [90, 100]])
  // Clamped like a drag: a point never passes its neighbours.
  assert.deepEqual(F.nudgePoint([[30, 0], [31, 20]], 1, -1, 0), null)
  assert.deepEqual(F.nudgePoint(pts, 0, 0, -5), null)
  assert.deepEqual(F.nudgePoint(pts, 9, 1, 0), null)
  // The input is not touched.
  assert.deepEqual(pts, [[30, 0], [50, 20], [70, 60], [90, 100]])
  const words = { select: "Enter: move °C", temp: "←/→ 1 °C · Enter: move %", duty: "←/→ 5 % · Enter: done" }
  assert.equal(F.keyReadoutText(70, 60, "select", words), "70 °C → 60 % · Enter: move °C")
  assert.equal(F.keyReadoutText(70, 60, "duty", words), "70 °C → 60 % · ←/→ 5 % · Enter: done")
  assert.equal(F.keyReadoutText(70, 60, "select", {}), "70 °C → 60 %")
})

test("meterText: the rpm against the calibrated maximum", () => {
  assert.equal(F.meterText({ rpm: 903, max_rpm: 1580 }), "903 of 1580 rpm")
  assert.equal(F.meterText({ rpm: 902.6, max_rpm: 1580.2 }), "903 of 1580 rpm")
  assert.equal(F.meterText({ rpm: 0, max_rpm: 1580 }), "0 of 1580 rpm")
  assert.equal(F.meterText({ rpm: 903, max_rpm: null }), "", "no maximum: nothing to measure against")
  assert.equal(F.meterText({ rpm: null, max_rpm: 1580 }), "")
  assert.equal(F.meterText(null), "")
})

test("boardSensors: chipset and VRM from the it8689, gigabyte_wmi as the fallback, mapped names only", () => {
  const temps = [
    { chip: "Motherboard", id: "it8689_90030506/temp1", sensor: "temp1", temp: 47 },
    { chip: "Motherboard", id: "it8689_90030506/temp2", sensor: "temp2", temp: 73 },
    { chip: "Motherboard", id: "it8689_90030506/temp5", sensor: "temp5", temp: 60.4 },
    { chip: "USB controller", id: "prom21_xhci/temp1", sensor: "temp1", temp: 83.657 },
    { chip: "Motherboard (WMI)", id: "gigabyte_wmi/temp2", sensor: "temp2", temp: 72 },
    { chip: "Motherboard (WMI)", id: "gigabyte_wmi/temp5", sensor: "temp5", temp: 59 },
  ]
  const oc = { platform: { reading: { temps } } }
  assert.deepEqual(F.boardSensors(oc), [
    { id: "it8689_90030506/temp2", label: "Chipset", temp: 73, text: "73 °C", tip: "Board sensor (it8689 temp2, Gigabyte's usual wiring)" },
    { id: "it8689_90030506/temp5", label: "VRM", temp: 60.4, text: "60 °C", tip: "Board sensor (it8689 temp5, Gigabyte's usual wiring)" },
  ])
  const wmi = { platform: { reading: { temps: temps.filter(t => !t.id.startsWith("it8689")) } } }
  assert.deepEqual(F.boardSensors(wmi).map(s => [s.label, s.text, s.tip]), [
    ["Chipset", "72 °C", "Board sensor (gigabyte_wmi temp2, Gigabyte's usual wiring)"],
    ["VRM", "59 °C", "Board sensor (gigabyte_wmi temp5, Gigabyte's usual wiring)"],
  ])
  const lost = { platform: { reading: { temps: [{ id: "it8689_1/temp2", temp: null }, { id: "it8689_1/temp5", temp: 61 }] } } }
  assert.deepEqual(F.boardSensors(lost).map(s => s.label), ["VRM"], "a sensor with no reading is left out")
  assert.deepEqual(F.boardSensors({ platform: { reading: { temps: [temps[0], temps[3]] } } }), [], "unmapped sensors are not named")
  assert.deepEqual(F.boardSensors({}), [])
  assert.deepEqual(F.boardSensors(null), [])
})

test("boardSensors: the DIMMs' own sensors after the board's, when they read", () => {
  const one = { mem: { reading: { dimm_temps: [{ dimm: "DIMM 1", slot: 1, driver: "spd5118", temp: 43.4 }] } } }
  assert.deepEqual(F.boardSensors(one), [{ id: "dimm/0", label: "DIMM", temp: 43.4, text: "43 °C", tip: "Module sensor (spd5118, DIMM 1)" }])
  const two = { mem: { reading: { dimm_temps: [{ dimm: "DIMM 1", temp: 41 }, { dimm: "DIMM 3", temp: null }] } } }
  assert.deepEqual(F.boardSensors(two).map(s => [s.label, s.text]), [["DIMM 1", "41 °C"]], "named by the daemon; an unread one is left out")
  assert.deepEqual(F.boardSensors({ mem: { reading: { dimm_temps: [] } } }), [], "the live board has none")
})

// ---- the A+B page: fan picker, curve card, Sensors section ----

const abStatus = {
  mode: "curve", profile: "silent",
  curves: {
    cpu: { cpu: [[40, 0], [55, 0], [70, 30], [85, 60], [95, 100]] },
    case: { cpu: [[45, 10], [88, 100]], gpu: [[60, 10], [95, 100]] },
    gpu: { gpu: [[50, 0], [95, 100]], vram: [[70, 0], [100, 100]] },
  },
  sensors: [
    { id: "cpu", label: "CPU", temp: 52.2, held: 56, critical: 90, ok: true },
    { id: "gpu", label: "GPU", temp: 59, held: 59, critical: 97, ok: true },
    { id: "vram", label: "VRAM", temp: 68, held: 68, critical: 105, ok: true },
    { id: "nvme", label: "NVMe", temp: null, critical: 80, ok: false },
  ],
  fans: [
    { id: "it/pwm1", label: "CPU fan", role: "cpu", connected: true, calibrated: true, rpm: 549, percent: 9 },
    { id: "it/pwm2", label: "System fan 1", role: "case", connected: true, calibrated: true, rpm: 884, percent: 5 },
    { id: "it/pwm3", label: "System fan 2", role: "case", connected: true, calibrated: true, rpm: 257, percent: 5 },
    { id: "xe/gpu", label: "GPU fan", role: "gpu", kind: "gpu", connected: true, rpm: 0, percent: 0 },
  ],
}

test("fan picker columns: the name, live rpm and what the fan's curves follow", () => {
  const oc = { fans: { fans: [{ id: "it/pwm1", rpm: 874 }] } }
  const cols = F.fanColumns(abStatus, oc)
  assert.deepEqual(cols.map(c => c.name), ["CPU", "Case 1", "Case 2", "GPU"])
  assert.deepEqual(cols.map(c => c.follows), ["CPU temp", "CPU, GPU temp", "CPU, GPU temp", "GPU, VRAM temp"])
  assert.equal(cols[0].rpm, 874, "the push's rpm")
  assert.deepEqual(cols.map(c => c.hasCurve), [true, true, true, true])
  const noGpuCurve = { ...abStatus, curves: { cpu: abStatus.curves.cpu } }
  assert.deepEqual(F.fanColumns(noGpuCurve, null).map(c => [c.follows, c.hasCurve]), [["CPU temp", true], ["", false], ["", false], ["", false]])
  assert.deepEqual(F.fanColumns(null, oc), [])
  assert.deepEqual(F.rpmParts({ rpm: 874.4 }), ["874", "rpm"])
  assert.deepEqual(F.rpmParts({ rpm: 0 }), ["off", ""])
  assert.deepEqual(F.rpmParts({ rpm: 0, stalled: true }), ["stalled", ""])
  assert.deepEqual(F.rpmParts({ rpm: null }), ["—", ""])
})

test("picking a fan picks its role's curve; a role with two remembers which", () => {
  const tabs = F.curveTabs(abStatus)
  assert.deepEqual(F.roleTabs(tabs, "case").map(t => t.key), ["case:cpu", "case:gpu"])
  assert.equal(F.roleTab(tabs, "case").key, "case:cpu", "the role's first curve")
  assert.equal(F.roleTab(tabs, "case", "case:gpu").key, "case:gpu", "the one opened last")
  assert.equal(F.roleTab(tabs, "case", "gpu:vram").key, "case:cpu", "another role's key does not count")
  assert.equal(F.roleTab(tabs, "nvme"), null)
  assert.deepEqual(F.sensorOptions(abStatus, tabs, "gpu"), [{ value: "gpu:gpu", label: "GPU" }, { value: "gpu:vram", label: "VRAM" }])
  assert.deepEqual(F.sensorOptions(abStatus, tabs, "cpu"), [], "one curve: no switch")
})

test("the curve card's heading: whose curve and, once, what the chart plots", () => {
  assert.equal(F.curveOwner(abStatus, "cpu"), "CPU fan")
  assert.equal(F.curveOwner(abStatus, "gpu"), "GPU fan")
  assert.equal(F.curveOwner(abStatus, "case"), "Case fans", "the case curves drive every case fan")
  const oneCase = { ...abStatus, fans: abStatus.fans.filter(f => f.id !== "it/pwm3") }
  assert.equal(F.curveOwner(oneCase, "case"), "Case fan")
  assert.equal(F.followsVerb, undefined, "the heading says 'speed % by', no verb to agree")
  const tabs = F.curveTabs(abStatus)
  assert.equal(F.headingAxis(abStatus, F.findTab(tabs, "cpu:cpu"), false), "Speed % by CPU temperature", "the y axis is fan speed %, said once")
  assert.equal(F.headingAxis(abStatus, F.findTab(tabs, "case:gpu"), true), "Speed % by", "the switch names the sensors")
  assert.equal(F.headingAxis(abStatus, null, false), "")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.ok(!/Fans\.curveOwner\(/.test(page), "no 'CPU fan' title on the chart: the fan picker above it names the fan")
})

test("the drag hint lives behind the curve's '?', not on a permanent line", () => {
  const strings = require("../i18n/en.json")
  const t = k => strings[k]
  const fork = { fork: true, active: "Perf", target: "Custom" }
  assert.equal(F.curveHelp(t, fork, false, false, "", ""),
    "Drag a point to edit. Perf is built in, so the first change saves a copy as Custom with this curve as its own, and Custom becomes active. Double-click adds a point, right-click removes one. " + strings["fans.curve.help"])
  assert.match(F.curveHelp(t, { fork: false, active: "co-test", target: "co-test" }, false, false, "0 % stops the fan.", "Follows CPU"),
    /^Drag a point to edit; the curve is saved in co-test as its own\..* 0 % stops the fan\. Follows CPU\.$/)
  assert.match(F.curveHelp(t, null, false, false, "", ""), /^Drag a point to edit\. Double-click/)
  assert.match(F.curveHelp(t, fork, true, false, "", ""), /^Curves can be edited again/)
  assert.match(F.curveHelp(t, fork, false, true, "", ""), /^The BIOS runs the fans now/)
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.ok(!/id: curveHint/.test(page), "no hint line under the chart")
  assert.match(page, /HelpGlyph \{[^}]*curveHelp/, "the card's heading carries a visible '?' with it (? / F1 open it)")
})

test("the live marker is drawn over the handles, a dim diamond no handle looks like", () => {
  const editor = require("fs").readFileSync(require("path").join(__dirname, "../components/CurveEditor.qml"), "utf8")
  const handles = editor.indexOf("id: handleDot"), dot = editor.indexOf("id: liveDot")
  assert.ok(handles > 0 && dot > handles, "the live marker is a later sibling than the handles' Repeater")
  assert.ok(!/ctx\.arc\(cx, cy/.test(editor), "not painted on the canvas under them")
  const marker = editor.slice(dot, dot + 700)
  assert.match(marker, /rotation: 45/, "a diamond: handles are circles")
  assert.ok(!/radius:/.test(marker), "no rounding")
  assert.match(marker, /color: root\.liveColor/, "filled in the dim live colour, not fg or the accent")
  assert.match(editor, /property color liveColor: labelColor/)
})

test("the picker shows no 'follows' line: the picked fan's is the heading, every fan's its tooltip", () => {
  const cols = F.fanColumns(abStatus, null)
  assert.equal(F.fanTip(cols[1]).split("\n")[0], "Follows CPU, GPU temp")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.ok(!/modelData\.follows/.test(page), "no per-fan follows line under the picker")
  assert.ok(!/valueParts/.test(page), "no header temperature: the card's 'now' figure is the page's one")
})

test("the live readout is the temperature the curve is read at, and what it commands there", () => {
  const tabs = F.curveTabs(abStatus)
  const cpu = F.findTab(tabs, "cpu:cpu"), gpu = F.findTab(tabs, "gpu:gpu")
  assert.deepEqual(F.liveParts(abStatus, gpu), [["59", "n"], ["°C", "w"], ["→", "h"], ["20", "n"], ["%", "w"]], "59 °C → 20 %, at the dot: no 'now'")
  assert.deepEqual(F.liveParts(abStatus, cpu).slice(0, 1), [["56", "n"]], "the held (smoothed) temperature")
  assert.equal(F.liveParts(abStatus, cpu)[3][0], "2", "the curve at 56 °C")
  assert.equal(F.liveParts(abStatus, cpu, [[40, 50], [80, 50]])[3][0], "50", "a draft being dragged reads live")
  const lost = { ...abStatus, sensors: abStatus.sensors.map(s => s.id === "cpu" ? { ...s, ok: false } : s) }
  assert.deepEqual(F.liveParts(lost, cpu), [], "a lost sensor: no readout")
  assert.deepEqual(F.liveParts(abStatus, null), [])
  assert.match(F.liveTip(abStatus, cpu), /^Where the curve is now: the smoothed CPU temperature it reads, and the speed it sets there\. omarchy-fand smooths/)
  assert.match(F.liveTip(abStatus, cpu), /differ from the instantaneous reading \(the sensor reads 52 °C\)\.$/)
  assert.match(F.liveTip(abStatus, gpu), /\(the sensor reads 59 °C\)\.$/)
})

test("Sensors section: every sensor, the board's after fand's; the summary names the hottest or one in trouble", () => {
  const oc = { platform: { reading: { temps: [{ id: "it8689_1/temp2", temp: 74 }, { id: "it8689_1/temp5", temp: 59 }] } } }
  const list = F.sensorList(abStatus, oc)
  assert.deepEqual(list.map(s => [s.label, s.text, s.board]), [
    ["CPU", "52 °C", false], ["GPU", "59 °C", false], ["VRAM", "68 °C", false], ["NVMe", "lost", false],
    ["Chipset", "74 °C", true], ["VRM", "59 °C", true],
  ])
  assert.match(list[0].tip, /smoothed 56 °C/)
  assert.deepEqual(F.sensorSummary(list), [["NVMe", "f"], ["lost", "u"]], "a lost sensor first")
  const fine = list.filter(s => !s.lost)
  assert.deepEqual(F.sensorSummary(fine), [["hottest", "w"], ["Chipset", "h"], ["74", "n"], ["°C", "w"]])
  const hot = fine.map(s => s.label === "VRAM" ? { ...s, temp: 106, urgent: true } : s)
  assert.deepEqual(F.sensorSummary(hot), [["VRAM", "f"], ["106", "u"], ["°C", "u"]], "one at its critical temperature")
  assert.deepEqual(F.sensorSummary([]), [])
  assert.deepEqual(F.sensorList(null, null), [])
})

// ---- round 29: edit notice in the caption, picker duty, live label, smoothing, neutral marks ----

test("caption: the edit notice joins the subtitle, as on the CPU and GPU pages", () => {
  const strings = require("../i18n/en.json")
  const words = { fork: strings["fans.caption.fork"], own: strings["fans.caption.own"], it: strings["fans.caption.it"], active: strings["fans.caption.active"] }
  const perf = { fans: { profile: "performance" } }
  const fork = { fork: true, active: "Perf", target: "Custom" }
  assert.equal(F.caption({ ...status, profile: "performance" }, true, cs("performance", "curve", perf, "performance"), fork, words),
    "Cool curve · Perf active · edits save a copy as Custom", "the owner's example, one line, the CPU and GPU pages' words")
  assert.equal(F.caption(status, true, cs("balanced", "curve", perf, "performance"), fork, words),
    "Normal curve · Perf active · edits save a copy as Custom", "a preset the profile does not set names the active profile")
  const mine = { fork: false, active: "co-test", target: "co-test" }
  assert.equal(F.caption({ ...status, profile: "performance" }, true, cs("performance", "curve", perf, "co-test"), mine, words),
    "Cool curve · co-test active · edits save to it", "the line already names it")
  assert.equal(F.caption(status, true, cs("balanced", "curve", perf, "co-test"), mine, words),
    "Normal curve · co-test active · edits save to it", "a preset co-test leaves alone")
  assert.equal(F.caption({ ...status, profile: "custom" }, true, cs("custom", "curve", { fans: { profile: "custom", curves: own } }, "custom"),
    { fork: false, active: "Custom", target: "Custom" }, words), "Custom curve · hand-edited · edits save to it")
  assert.equal(F.caption({ ...status, profile: "custom" }, true, cs("custom", "curve", perf, "performance"), fork, words),
    "Edited curve · not in a profile · edits save a copy as Custom")
  assert.equal(F.caption({ ...status, profile: "custom" }, true, cs("custom", "curve", perf, "co-test"), mine, words),
    "Edited curve · not in a profile · edits save to co-test")
  assert.equal(F.caption({ ...status, mode: "auto" }, true, cs("balanced", "auto", perf, "performance"), fork, words), "BIOS control", "no curve runs: no notice")
  assert.equal(F.caption({ ...status, profile: "performance", calibration: { kind: "calibrate" } }, true, cs("performance", "curve", perf, "performance"), fork, words),
    "Cool curve · Perf active · edits save a copy as Custom · calibrating", "the busy word last")
  assert.equal(F.caption({ ...status, profile: "performance" }, true, cs("performance", "curve", perf, "performance"), fork), "Cool curve · Perf active · edits save a copy as Custom", "English without words")
  assert.equal(F.caption({ ...status, profile: "performance" }, true, cs("performance", "curve", perf, "performance"), { fork: true, active: "Perf", target: "<x>" }),
    "Cool curve · Perf active · edits save a copy as ‹x›", "neutralised")
  assert.ok(!/from /.test(F.caption({ ...status, profile: "performance" }, true, cs("performance", "curve", perf, "performance"), fork, words)), "one word for the active profile: 'active'")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.ok(!/EditStrip \{/.test(page), "no boxed strip: the notice is the caption's")
  assert.match(page, /caption: Fans\.caption\(page\.fst, page\.fansAlive, page\.curveState, page\.editView, page\.captionWords\)/)
})

test("fan picker: the picked fan reads rpm and commanded duty, marked like the selected tab; no 'shares' tint", () => {
  const f = { rpm: 928.4, percent: 43.2, stalled: false }
  assert.deepEqual(F.pickerParts(f, true), [["928", "n"], ["rpm", "w"], ["·", "h"], ["43", "n"], ["%", "w"]], "928 rpm · 43 %")
  assert.deepEqual(F.pickerParts(f, false), [["928", "n"], ["rpm", "w"]], "the others: rpm only")
  assert.deepEqual(F.pickerParts({ rpm: 900, percent: null }, true), [["900", "n"], ["rpm", "w"]], "BIOS mode: no duty commanded")
  assert.deepEqual(F.pickerParts({ rpm: 0, percent: 0 }, true), [["off", "w"], ["·", "h"], ["0", "n"], ["%", "w"]])
  assert.deepEqual(F.pickerParts({ rpm: 0, percent: 40, stalled: true }, true), [["stalled", "u"]], "a stalled fan says only that")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.ok(!/shares/.test(page), "the unused 'shares this curve' tint is gone")
  assert.match(page, /visible: fanCol\.isPicked[\s\S]{0,300}height: presetTabs\.markHeight[\s\S]{0,200}color: page\.accent/, "the tabs' selected marker under the picked fan")
})

test("live label: next to the dot, below-right where a rising curve leaves room, else above-left", () => {
  const plot = { left: 40, top: 8, right: 440, bottom: 206 }
  assert.deepEqual(F.liveLabelPos(200, 100, 80, 14, plot, 8), { x: 208, y: 108, side: "below-right" })
  assert.equal(F.liveLabelPos(200, 200, 80, 14, plot, 8).side, "above-left", "at 0 % there is no room below")
  assert.deepEqual(F.liveLabelPos(200, 200, 80, 14, plot, 8), { x: 112, y: 178, side: "above-left" })
  assert.equal(F.liveLabelPos(400, 100, 80, 14, plot, 8).side, "above-left", "near the right edge")
  const corner = F.liveLabelPos(42, 10, 80, 14, plot, 8)
  assert.ok(corner.x >= plot.left && corner.y >= plot.top, "clamped inside the plot as a last resort")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.ok(!/id: liveReadout/.test(page), "'now …' left the card heading")
  assert.match(page, /liveParts: page\.biosMode \? \[\] : Fans\.liveParts\(page\.fst, page\.tab, curveEditor\.shown\)/)
  const editor = require("fs").readFileSync(require("path").join(__dirname, "../components/CurveEditor.qml"), "utf8")
  assert.match(editor, /id: liveDot[\s\S]{0,400}width: Commons\.Style\.space\(7\)\n/, "a 7 px square turned 45°: under 10 px across, smaller than a handle")
  assert.match(editor, /id: liveLabel[\s\S]{0,700}Fans\.liveLabelPos\(liveDot\.cx, liveDot\.cy/)
})

test("smoothing: sweep times for omarchy-fand's ramp rates, within its ranges", () => {
  assert.deepEqual(F.TUNING_BOUNDS, { ramp_up: [1, 100], ramp_down: [0.5, 100], hysteresis: [0, 10] }, "omarchy-fand's clamps (daemon.rs tuning) and FanTune::validate")
  assert.equal(F.smoothSeconds(35), 100 / 35)
  assert.ok(isNaN(F.smoothSeconds(null)) && isNaN(F.smoothSeconds(0)))
  assert.equal(F.secondsText(F.smoothSeconds(35)), "3 s")
  assert.equal(F.secondsText(F.smoothSeconds(3)), "33 s", "Normal's ramp down")
  assert.equal(F.secondsText(F.smoothSeconds(100)), "1 s", "Full")
  assert.equal(F.smoothRate(3, "ramp_up"), 33.333)
  assert.equal(F.smoothRate(0.5, "ramp_up"), 100, "never past the range")
  assert.equal(F.smoothRate(200, "ramp_down"), 0.5)
  assert.equal(F.smoothRate(500, "ramp_down"), 0.5)
  assert.equal(F.smoothSteps("ramp_up").slice(-1)[0], 100, "1 %/s at the slowest")
  assert.equal(F.smoothSteps("ramp_down").slice(-1)[0], 200, "0.5 %/s at the slowest")
  assert.equal(F.smoothStep(100 / 3, 1, "ramp_down"), 40, "a preset's 33 s steps to its neighbours")
  assert.equal(F.smoothStep(100 / 3, -1, "ramp_down"), 30)
  assert.equal(F.smoothStep(3, 1, "ramp_up"), 4)
  assert.equal(F.smoothStep(1, -1, "ramp_up"), null, "the end of the range")
  assert.equal(F.smoothStep(100, 1, "ramp_up"), null)
  assert.equal(F.smoothIndex(100 / 3, "ramp_down"), F.smoothSteps("ramp_down").indexOf(30))
  for (const key of ["ramp_up", "ramp_down"]) {
    for (const s of F.smoothSteps(key)) {
      const r = F.smoothRate(s, key)
      assert.ok(r >= F.TUNING_BOUNDS[key][0] && r <= F.TUNING_BOUNDS[key][1], key + " " + s + " s is in range")
      assert.equal(F.secondsText(F.smoothSeconds(r)), s + " s", "round trip " + s + " s")
    }
  }
})

test("smoothing summary and edits: one row, saved like a curve edit", () => {
  const perf = { ramp_up: 35, ramp_down: 5, hysteresis: 2 }
  assert.deepEqual(F.smoothingParts(perf), [["speed up", "w"], ["3", "n"], ["s", "w"], ["·", "h"], ["slow down", "w"], ["20", "n"], ["s", "w"], ["·", "h"],
    ["ignore <", "w"], ["2", "n"], ["°C", "w"]], "speed up 3 s · slow down 20 s · ignore < 2 °C: the controls' own words")
  const strings = require("../i18n/en.json")
  assert.match(strings["fans.smooth.up"], /^Speed up/)
  assert.match(strings["fans.smooth.down"], /^Slow down/)
  assert.match(strings["fans.smooth.hold"], /^Ignore/)
  assert.deepEqual(F.smoothingParts(null), [])
  assert.deepEqual(F.smoothingParts({ ramp_up: 35 }), [], "incomplete: nothing to show")
  assert.deepEqual(F.withTuning(perf, "ramp_down", 30), { ramp_up: 35, ramp_down: 3.333, hysteresis: 2 })
  assert.deepEqual(F.withTuning(perf, "hysteresis", 12), { ramp_up: 35, ramp_down: 5, hysteresis: 10 }, "clamped to omarchy-fand's 0-10 °C")
  assert.equal(F.withTuning(perf, "hysteresis", -1).hysteresis, 0)
  assert.equal(F.withTuning(perf, "fan_speed", 3), null)
  assert.equal(F.withTuning(null, "ramp_up", 3), null)
  // Off a preset: the running set becomes the profile's own with the new
  // smoothing (on a built-in the daemon forks it into Custom, as for a drag).
  const t = F.withTuning(perf, "ramp_up", 5)
  const e = F.tuningEdit(status.curves, t, false)
  assert.equal(e["fans.profile"], "custom")
  assert.deepEqual(e["fans.curves"], status.curves, "the curves stay what they were")
  assert.notEqual(e["fans.curves"].cpu.cpu, status.curves.cpu.cpu, "a copy")
  assert.deepEqual(e["fans.tuning"], { ramp_up: 20, ramp_down: 5, hysteresis: 2 })
  assert.deepEqual(F.tuningEdit(status.curves, t, true), { "fans.tuning": { ramp_up: 20, ramp_down: 5, hysteresis: 2 } }, "own curves running: the tuning alone")
  assert.equal(F.tuningEdit({}, t, false), null, "no curves to keep")
  assert.equal(F.tuningEdit(status.curves, null, false), null)
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.match(page, /Section \{\s*id: smoothSection/, "one collapsed Section line")
  assert.match(page, /sendEdit\(function\(\) \{[\s\S]{0,120}Fans\.tuningEdit\(/, "through the live-edit queue a curve drag uses")
  const en = require("../i18n/en.json")
  assert.equal(en["fans.smooth"], "Smoothing")
  for (const k of ["fans.smooth", "fans.smooth.up", "fans.smooth.down", "fans.smooth.hold"]) assert.ok(!/ramp|hysteresis/i.test(en[k]), k + ": plain words on screen")
  assert.match(en["fans.smooth.info"], /ramp up and ramp down/, "the technical words only in the help")
  assert.match(strings["fans.smooth.info"], /hysteresis/)
})

test("data marks are neutral: chart lines, slider fills, the curve line; the handles (controls) are accent", () => {
  const read = f => require("fs").readFileSync(require("path").join(__dirname, "../components/" + f), "utf8")
  const chart = read("Chart.qml"), slider = read("LimitSlider.qml"), editor = read("CurveEditor.qml")
  assert.match(chart, /var c = chart\.markColor\(s,/, "a series line goes through markColor")
  assert.match(chart, /function markColor\(s, c\) \{\s*if \(s && s\.hot\) return c\s*return Qt\.rgba\(foreground\.r, foreground\.g, foreground\.b/, "fg, except a hot series")
  assert.match(slider, /readonly property color markColor: Qt\.rgba\(foreground\.r, foreground\.g, foreground\.b, 0\.5\)/)
  assert.match(slider, /: slider\.markColor\n/, "the fill draws the neutral mark")
  assert.match(editor, /property color dataColor: Qt\.rgba\(foreground\.r, foreground\.g, foreground\.b/, "the curve line is neutral")
  assert.match(editor, /border\.color: root\.accent\n/, "the handles are ringed in the accent")
  const page = require("fs").readFileSync(require("path").join(__dirname, "../pages/Fans.qml"), "utf8")
  assert.ok(!/dataColor: page\.root\.dataColor/.test(page), "the page leaves the curve's colour to the editor")
})
