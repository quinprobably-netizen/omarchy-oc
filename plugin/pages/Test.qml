import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model
import "../lib/test.js" as T
import "../lib/focus.js" as Focus
import "../lib/gpu.js" as Gpu
import "../lib/chart.js" as ChartLib
import "../components"

// Test page: starts the daemon-run stability tests (CPU all cores, CPU per
// core, GPU) on the active profile, follows their progress from the
// daemon's test-progress / test-done events (the daemon owns the run, so a
// closed panel loses nothing), draws the per-core results live, offers a
// safer Curve Optimizer value for a failing core, and lists the results
// each profile keeps.
//
//   omarchy-shell qqq.oc.test start cpu 2     a 2-minute all-core CPU test
//   omarchy-shell qqq.oc.test stop
//   omarchy-shell qqq.oc.test set             stage the suggested CO value
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, never on `alive` (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property color accent: root.accent
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily
  readonly property color okColor: root.okColor
  readonly property real controlX: root.labelWidth + Style.space(8)

  readonly property var stress: st && st.stress ? st.stress : null
  readonly property bool running: stress !== null
  readonly property real stressStarted: stress ? (Number(stress.started) || 0) : 0
  readonly property real elapsed: running && st ? Math.max(0, (Number(st.time) || 0) - stressStarted) : 0
  readonly property var profile: Model.profileEntry(st, root.active)
  readonly property var tune: profile && profile.tune ? profile.tune : null
  readonly property var stagedChanges: root.staged ? root.staged.changes : null
  readonly property var coreList: st && st.cpu && st.cpu.cores ? st.cpu.cores : []
  readonly property bool hasDense: !!(st && st.cpu && st.cpu.knobs && st.cpu.knobs.has_dense)

  // The test in progress as the status reports it, with the tune it runs
  // on; `run` keeps the last one once it ends, so the result and its
  // suggestion refer to the settings that were tested.
  readonly property var liveRun: {
    if (!stress) return null
    var p = Model.profileEntry(st, stress.profile)
    return {
      kind: String(stress.kind || ""),
      seconds: stress.seconds === null || stress.seconds === undefined ? null : Number(stress.seconds),
      profile: String(stress.profile || ""),
      tune: p && p.tune ? p.tune : null
    }
  }
  property var run: null
  onLiveRunChanged: if (liveRun !== null) run = liveRun

  // The current test's lines, one per phase (T.pushEvent). A new test
  // drops the previous verdict.
  property var events: []
  // A refusal ("a test is already running") is about the test of the
  // moment: it goes when that test starts or ends.
  onStressStartedChanged: {
    startError = ""
    if (stressStarted > 0 && view && view.done !== null) events = []
  }

  // When this run's errors arrived (T.logErrors), for the urgent ticks on
  // the progress bar. A line that starts a new run starts it over.
  property var errorLog: ({ errors: 0, times: [] })

  Connections {
    target: page.root.client
    function onEvent(ev) {
      var fresh = T.startsRun(page.events, ev)
      page.events = T.pushEvent(page.events, ev)
      // The loaded part's temperature as the line arrives, for the error
      // tick's tooltip.
      var temp = String(ev && ev.kind) === "gpu" ? Model.gpuTemp(page.st) : Model.cpuTemp(page.st)
      page.errorLog = T.logErrors(fresh ? null : page.errorLog, ev, temp)
    }
  }

  readonly property var view: T.testView(events, {
    kind: run ? run.kind : "",
    seconds: run ? run.seconds : null,
    cores: coreList,
    tune: run ? run.tune : tune,
    running: running,
    elapsed: running ? elapsed : undefined
  })
  readonly property var tiles: T.tileStates(Model.coreTiles(st, run ? run.tune : tune, null, null), view,
    { pending: strings.t("test.core.pending"), testing: strings.t("test.core.testing") })
  readonly property bool showRun: view.running || view.done !== null
  readonly property var history: T.testHistory(st, Model.profileLabel)
  // The profile the page is about: the running test's, else the active one.
  readonly property string shownProfile: running && run ? run.profile : root.active
  readonly property string shownProfileLabel: Model.plain(Model.profileLabel(shownProfile))
  // Its recorded results (the "Last result" card) and their verdict (the
  // header figure while no test runs).
  readonly property var lastResults: T.profileResults(st, shownProfile, Model.profileLabel)
  // A recorded per-core run with each core's clock: its grid is in the
  // card, so the "results appear here" line goes.
  readonly property bool lastHasCoreGrid: lastResults.some(function(r) {
    return r.kind === "cpu" && T.resultCoreTiles([{ core: -1 }], r.result).length > 0
  })
  // Boots that went down with its settings live (profiles[i].crashes).
  readonly property int lastCrashes: T.profileCrashes(st, shownProfile)
  // "Stock · untested", "Stock · ✓ passed 1 h ago", "Max · ✗ failed".
  readonly property var verdictLine: T.verdictLine(st, shownProfile, shownProfileLabel, {
    pass: strings.t("test.result.pass"), fail: strings.t("test.result.fail"), none: strings.t("test.verdict.none")
  })
  // The active profile sets Curve Optimizer: the per-core test is the one
  // that checks it, so it is picked until the user picks another.
  readonly property bool hasCo: T.hasCo(tune)

  // The suggestion stands while the profile still has the core deeper than
  // the suggested value; once that value is staged the button says so.
  readonly property var suggestion: view.suggestion !== null && T.coFor(tune, view.suggestion.core) < view.suggestion.co ? view.suggestion : null
  readonly property string suggestionKey: suggestion ? "smu.co_cores." + suggestion.core : ""
  readonly property bool suggestionStaged: suggestion !== null && Model.stagedHas(stagedChanges, suggestionKey) && Model.num(stagedChanges[suggestionKey]) === suggestion.co

  property string seconds: String(T.DEFAULT_SECONDS)
  // The user's pick; until there is one, the kind the profile calls for.
  property string pickedKind: ""
  readonly property string kind: pickedKind !== "" ? pickedKind : T.defaultKind(tune)
  property string startError: ""
  readonly property var kindOptions: T.KINDS.map(function(k) { return { value: k, label: strings.t("test.kind." + k) } })
  // What the pickers show: the running test's kind and length, else the
  // choice for the next one.
  readonly property string shownKind: running && run !== null ? run.kind : kind
  readonly property real shownSeconds: running && run !== null && run.seconds !== null ? run.seconds : (Number(seconds) || T.DEFAULT_SECONDS)
  readonly property bool perCore: shownKind === "cpu-per-core"
  // The live trace: the GPU's series for a GPU run, else the CPU's, in the
  // panel's data roles; the per-core run's phases on the progress bar.
  readonly property bool traceIsGpu: shownKind === "gpu"
  readonly property var traceColors: ({ clock: String(root.dataColor), temp: String(root.tempColor), tempHot: String(root.urgent), power: String(root.powerColor) })
  readonly property var phases: T.phaseMarks(run ? run.kind : "", run ? run.seconds : null, coreList.map(function(c) { return c.core }),
    view.elapsed, view.running ? view.phase : "")

  function start(kind) {
    startError = ""
    page.pickedKind = String(kind)
    root.client.request("test-start", { kind: String(kind), seconds: Math.round(Number(seconds)) || T.DEFAULT_SECONDS }, function(ok, r) {
      if (!ok) { page.startError = Model.requestError(ok, r); return }
      page.events = []
    })
  }

  function stop() {
    root.client.request("test-stop", null, function(ok, r) { if (!ok) page.startError = Model.requestError(ok, r) })
  }

  // "Set −15": a Curve Optimizer value is risky, so root.edit stages it.
  function applySuggestion() {
    var s = suggestion
    if (s === null) return
    root.edit("smu.co_cores." + s.core, s.co)
  }

  function headline() {
    var v = view, s = strings
    if (v.done !== null) {
      let h = v.done.interrupted ? s.t("test.stopped") : v.done.passed ? s.t("test.passed") : s.t("test.failed")
      if (v.done.errors > 0) h += " · " + s.tn("test.errors", v.done.errors).arg(v.done.errors)
      if (!v.done.recorded) h += " · " + s.t("test.unrecorded")
      return h
    }
    if (!v.running) return ""
    var parts = [s.t("test.running")]
    if (run && run.seconds === null) parts.push(s.t("test.cli"))
    else if (v.phase === "") parts.push(s.t("test.starting"))
    else if (v.phase === "reference") parts.push(s.t("test.phase.reference"))
    else if (v.phase === "all cores") parts.push(s.t("test.phase.all"))
    else if (v.core !== null) parts.push(s.t("test.phase.core").arg(v.core))
    else parts.push(v.phase)
    if (v.rate !== "") parts.push(v.rate)
    // The time left is at the progress bar's right end; the error count
    // follows in urgent (runningErrors).
    return parts.join(" · ")
  }

  // "2 errors" after the running headline, from the first error on.
  function runningErrors() {
    var v = view
    if (!v.running || v.done !== null || !(v.errors > 0)) return ""
    return strings.tn("test.errors", v.errors).arg(v.errors)
  }

  function detail() {
    var v = view
    if (v.done !== null) return T.fmtDetail(v.done.detail)
    var parts = []
    if (v.gpu !== null) parts.push(strings.tn("test.iterations", v.gpu.iterations).arg(v.gpu.iterations))
    if (v.message !== "") parts.push(v.message)
    return parts.join(" · ")
  }

  IpcHandler {
    target: "qqq.oc.test"
    function start(kind: string, minutes: string): void {
      page.seconds = String(Math.round(Number(minutes) * 60) || T.DEFAULT_SECONDS)
      page.start(kind)
    }
    function stop(): void { page.stop() }
    function set(): void { page.applySuggestion() }
  }

  spacing: Style.space(8)

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // The kind and length pickers drop out while a test runs.
  property int cursor: -1
  // Controls first, the reading (the live trace) last.
  readonly property var focusables: [kindSeg, lengthSeg, actionButton, setButton, traceChart]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // Line widths at caption size (T.resultLines breaks a result's lines).
  FontMetrics { id: captionMetrics; font.family: page.fontFamily; font.pixelSize: Style.font.caption }

  component Caption: Text {
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

  // "✓ passed" / "✗ failed": the glyph carries the verdict, the colour
  // (root.okColor / urgent) seconds it.
  component Verdict: Text {
    property bool passed: false
    textFormat: Text.PlainText
    text: passed ? page.strings.t("test.result.pass") : page.strings.t("test.result.fail")
    color: passed ? page.okColor : page.urgent
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  // A dim tag ("short (<30 min)") after a result; the threshold is
  // T.SHORT_SECONDS, spelled out so the tag explains itself.
  readonly property string shortTag: strings.t("test.short").arg(T.fmtLength(T.SHORT_SECONDS))
  component Tag: Rectangle {
    property alias text: tagText.text
    implicitWidth: tagText.implicitWidth + Style.space(10)
    implicitHeight: tagText.implicitHeight + Style.space(4)
    radius: Style.cornerRadius > 0 ? height / 2 : 0
    color: page.root.restFill
    Text {
      id: tagText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // ---- header ----
  // The corner figure is the elapsed clock while a test runs (the display
  // slot holds numbers only). Otherwise plain text carries the profile's
  // verdict, named like the other pages' figures (no pill: it is a reading,
  // not a button): "Stock · untested" dim, "Stock · ✓ passed 1 h ago" in
  // root.okColor, "Max · ✗ failed" urgent. Words and ✓/✗ only; the hollow
  // ring is the Overview's never-kept mark.
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("test.title")
    caption: page.st
      ? page.strings.t("test.profile").arg(page.shownProfileLabel)
      : page.strings.t("overview.offline")
    value: page.st && page.running ? T.fmtClock(page.elapsed) : ""
    valueLabel: page.strings.t("test.elapsed")

    Text {
      id: verdictText
      visible: !!page.st && !page.running
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.verdictLine.text
      color: page.verdictLine.state === "fail" ? page.urgent : page.verdictLine.state === "pass" ? page.okColor : page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // ---- what to run: kind, length, the one start/stop button ----
  Row {
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)

    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("test.test") }
    Segmented {
      id: kindSeg
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === kindSeg
      options: page.kindOptions
      value: page.shownKind
      enabled: page.alive && !page.running
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.pickedKind = v }
    }
  }

  Row {
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)

    RowLabel { root: page.root; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("test.length") }
    Segmented {
      id: lengthSeg
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === lengthSeg
      options: T.LENGTHS
      value: page.running && page.run !== null ? String(page.run.seconds === null ? "" : page.run.seconds) : page.seconds
      enabled: page.alive && !page.running
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.seconds = v }
    }
    // The strip is dimmed while a test runs: say why, so it reads as locked.
    Text {
      visible: page.running
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.strings.t("test.length.running")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // A per-core run is the all-core phase and then each core alone: the
  // real total, so the length picked is not taken for the whole run.
  Caption {
    visible: page.alive && page.perCore
    x: page.controlX
    width: parent.width - x
    text: page.strings.t("test.length.percore")
      .arg(T.fmtSpan(T.totalSeconds("cpu-per-core", page.shownSeconds, page.coreList.length)))
      .arg(T.fmtSpan(T.perCoreSeconds(page.shownSeconds, page.coreList.length)))
  }

  ActionButton {
    id: actionButton
    visible: page.alive
    x: page.controlX
    hasCursor: page.focused === actionButton
    text: page.running
      ? page.strings.t("test.stop")
      : page.strings.t("test.start." + page.kind).arg(T.fmtLength(Number(page.seconds) || T.DEFAULT_SECONDS))
    primary: !page.running
    enabled: page.alive
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    onClicked: page.running ? page.stop() : page.start(page.kind)
  }

  // What the button does, under it in the control column; when the
  // per-core test was picked for the profile, why.
  Caption {
    visible: page.alive && !page.showRun
    x: page.controlX
    width: parent.width - x
    text: page.hasCo && page.pickedKind === "" && page.perCore
      ? page.strings.t("test.idle.co").arg(page.shownProfileLabel)
      : page.strings.t("test.idle")
  }

  // test-start refusals (pending settings, a test already running) and a
  // tester that could not be started.
  Text {
    visible: page.alive && page.startError !== ""
    x: page.controlX
    width: parent.width - x
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.startError
    color: page.urgent
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

  // ---- last result ----
  // The profile's recorded results while no test is shown: verdict, kind,
  // length, the tester's figure, when, and a "short" tag on a run under
  // 30 min. A short all-core pass on a Curve Optimizer profile points at
  // the per-core test. An untested profile keeps the card, with what a
  // run would check in place of the results.
  Rectangle {
    visible: page.alive && !page.showRun
    width: parent.width
    implicitHeight: lastBody.implicitHeight + Style.space(16)
    radius: Style.cornerRadius
    color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.06)

    Column {
      id: lastBody
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.margins: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        text: page.strings.t("test.last").arg(page.shownProfileLabel)
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
      }

      Caption {
        visible: page.lastResults.length === 0
        width: parent.width
        text: page.strings.t(page.kind === "gpu" ? "test.last.none.gpu" : "test.last.none.cpu")
          .arg(page.shownProfileLabel)
          .arg(T.fmtLength(Number(page.seconds) || T.DEFAULT_SECONDS))
      }

      Repeater {
        model: page.lastResults

        Column {
          id: lastRow
          required property var modelData
          width: parent.width
          spacing: Style.space(4)

          Row {
            width: parent.width
            spacing: Style.space(8)
            Verdict { anchors.verticalCenter: parent.verticalCenter; passed: lastRow.modelData.passed }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              width: Math.min(implicitWidth, parent.width - x)
              elide: Text.ElideRight
              textFormat: Text.PlainText
              // Line 1 like the History rows: what, how long, when, and
              // "short" as a word (the figures go to line 2, never elided).
              text: [
                page.strings.t("test.last." + lastRow.modelData.kind),
                lastRow.modelData.length,
                lastRow.modelData.errors > 0 ? page.strings.tn("test.errors", lastRow.modelData.errors).arg(lastRow.modelData.errors) : "",
                lastRow.modelData.ago,
                lastRow.modelData.short ? page.strings.t("test.short.word") : ""
              ].filter(function(s) { return s !== "" }).join(" · ")
              color: page.dim
              font.family: page.fontFamily
              font.pixelSize: Style.font.caption
            }
          }

          // What the hardware did during the run (a newer daemon only):
          // "peak 88 °C · 112 W · avg 4710 MHz (min 4380)"; a long tier line
          // goes under the peaks instead of wrapping mid-figure.
          Caption {
            visible: text !== ""
            width: parent.width
            text: T.resultLines(lastRow.modelData.detail, lastRow.modelData.peakPart, lastRow.modelData.clockPart,
              function(s) { return captionMetrics.advanceWidth(s) }, width).join("\n")
          }

          Caption {
            visible: lastRow.modelData.coHint
            width: parent.width
            text: page.strings.t("test.last.cohint")
          }

          // A per-core run: each core's own clock while it ran alone, over
          // its error count ("5120 MHz" / "0 err"), on the CPU page's tiles
          // (T.resultCoreTiles; none for an all-core run).
          CoreGrid {
            readonly property var resultTiles: lastRow.modelData.kind === "cpu"
              ? T.resultCoreTiles(Model.coreTiles(page.st, page.tune, null, null), lastRow.modelData.result) : []
            visible: resultTiles.length > 0
            width: parent.width
            tiles: resultTiles
            hasDense: page.hasDense
            showClock: false
            interactive: false
            verdictLines: 2
            okColor: page.okColor
            foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
          }
        }
      }

      // Boots that went down with these settings live: a fault, in urgent.
      Text {
        visible: page.lastCrashes > 0
        width: parent.width
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: page.strings.t("test.crashes").arg(page.lastCrashes)
        color: page.urgent
        font.family: page.fontFamily
        font.pixelSize: Style.font.caption
      }

      // No core grid until a run reports per-core results (live clocks in
      // the CPU page's tiles would look editable and mean nothing here):
      // the card's last line says where the results will go.
      Caption {
        visible: page.coreList.length > 0 && !page.lastHasCoreGrid
        width: parent.width
        text: page.strings.t("test.grid.preview")
      }
    }
  }

  // ---- progress ----
  // The headline, and while a run goes on its error count in urgent as
  // soon as there is one ("Running · core 3 · 40 blocks/s · 2 errors").
  Row {
    visible: page.alive && page.showRun
    width: parent.width

    Text {
      id: headlineText
      width: Math.min(implicitWidth, parent.width - (errorsText.visible ? errorsText.implicitWidth : 0))
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: page.headline()
      color: page.view.done !== null && !page.view.done.passed && !page.view.done.interrupted ? page.urgent
        : page.view.done !== null && page.view.done.passed ? page.okColor : page.fg
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }
    Text {
      id: errorsText
      visible: text !== ""
      textFormat: Text.PlainText
      text: page.runningErrors() !== "" ? " · " + page.runningErrors() : ""
      color: page.urgent
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }
  }

  // The live trace while the run loads the part (the CPU page's bands, or
  // the GPU page's for a GPU run), over the pushed history: its
  // temperature against the limit it throttles at, its clock against the
  // ceiling (CPU runs) and its power against the PPT or its spec (CPU) or
  // the PL1 (GPU).
  Chart {
    id: traceChart
    hasCursor: page.focused === traceChart
    dim2: page.root.dim2
    visible: page.alive && page.view.running && sampleCount > 1
    width: parent.width
    height: page.traceIsGpu ? Style.space(96) : Style.space(130)
    series: T.traceBands(page.traceIsGpu
      ? Gpu.chartSeries(page.st, page.traceColors,
          { clock: page.strings.t("gpu.chart.clock"), temp: page.strings.t("gpu.chart.temp"), power: page.strings.t("gpu.chart.power"),
            idle: page.strings.t("gpu.idle"), limit: page.strings.t("gpu.chart.limit"), clockMax: page.strings.t("gpu.chart.max"),
            hot: page.strings.t("gpu.chart.hot"), vram: page.strings.t("gpu.vram") }, ChartLib.holdBlips)
      : Model.cpuChartSeries(page.st, page.run ? page.run.tune : page.tune, page.traceColors,
          { clock: page.strings.t("cpu.chart.clock"), temp: page.strings.t("gpu.chart.temp"), power: page.strings.t("gpu.chart.power"),
            max: page.strings.t("gpu.chart.max"), tctl: page.strings.t("cpu.chart.tctl"), ppt: page.strings.t("cpu.chart.ppt"),
            spec: page.strings.t("cpu.chart.spec"), peakCore: page.strings.t("cpu.chart.peak_core") }), page.traceIsGpu)
    weights: []
    tick: ChartLib.historyTick(page.st ? page.st.history : null)
    // The window, stated at the axis row's left end ("last 2 min").
    note: Gpu.windowText(page.st, page.strings.t("gpu.chart.last"))
    nowText: page.strings.t("gpu.chart.now")
    foreground: page.fg
    accent: page.accent
    fontFamily: page.fontFamily
  }

  // Elapsed | phases (per-core runs), errors as they came | time left.
  RunBar {
    visible: page.alive && page.showRun
    width: parent.width
    pct: page.view.pct
    ticks: page.phases.ticks
    current: page.phases.current
    errorTicks: page.view.errors > 0 ? T.errorShares(page.errorLog.times, page.view.total) : []
    // Hovering a tick: "error at 1:12 · core 3 · 84 °C".
    errorTips: T.errorTips(page.errorLog.marks, page.strings.t("test.error.at"))
    // Errors with no known times (the page opened mid-run): the fill
    // turns urgent instead.
    failed: page.view.errors > 0 && errorTicks.length === 0
    elapsedText: page.view.elapsed !== null ? T.fmtClock(page.view.elapsed) : ""
    remainingText: page.view.running && page.view.left !== null ? page.strings.t("test.left").arg(T.fmtClock(page.view.left)) : ""
    foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
  }

  // The results grid: one tile per core with the Curve Optimizer value
  // under test and its verdict ("pending", "testing", "✓", "3 ✗") in
  // place of the clock, read-only (no hover, no pointer); the core a
  // per-core phase loads adds its clock ("testing · 5100 MHz").
  CoreGrid {
    visible: page.alive && page.showRun && page.view.cores.length > 0 && page.tiles.length > 0
    width: parent.width
    tiles: page.tiles
    hasDense: page.hasDense
    showClock: false
    interactive: false
    // A per-core run puts the loaded core's clock under its "testing":
    // every tile keeps the room for it, so nothing jumps between phases.
    verdictLines: page.perCore ? 2 : 1
    okColor: page.okColor
    foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
  }

  Caption {
    visible: page.alive && page.showRun && text !== ""
    width: parent.width
    text: page.detail()
  }

  // ---- suggestion ----
  Rectangle {
    visible: page.alive && page.suggestion !== null
    width: parent.width
    implicitHeight: suggestRow.implicitHeight + Style.space(16)
    radius: Style.cornerRadius
    color: Qt.rgba(page.urgent.r, page.urgent.g, page.urgent.b, 0.14)
    border.width: 1
    border.color: Qt.rgba(page.urgent.r, page.urgent.g, page.urgent.b, 0.5)

    Row {
      id: suggestRow
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.margins: Style.space(8)
      spacing: Style.space(8)

      Text {
        width: parent.width - setButton.width - parent.spacing
        anchors.verticalCenter: parent.verticalCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: page.suggestion
          ? page.strings.t("test.suggest").arg(page.suggestion.core).arg(page.suggestion.errors).arg(T.fmtCo(page.suggestion.from)).arg(T.fmtCo(page.suggestion.co))
          : ""
        color: page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      ActionButton {
        id: setButton
        primary: false
        anchors.verticalCenter: parent.verticalCenter
        text: page.suggestionStaged ? page.strings.t("test.staged") : page.strings.t("test.set").arg(page.suggestion ? T.fmtCo(page.suggestion.co) : "")
        // Staging is harmless mid-run, but Apply waits for the run to end.
        tooltipText: page.running ? page.strings.t("test.set.after") : ""
        compact: true
        foreground: page.fg
        accent: page.accent
        fontFamily: page.fontFamily
        enabled: !page.suggestionStaged
        hasCursor: page.focused === setButton
        onClicked: page.applySuggestion()
      }
    }
  }

  // ---- history ----
  SectionLabel {
    visible: page.alive
    root: page.root
    width: parent.width
    text: page.strings.t("test.history")
  }

  Caption {
    visible: page.alive && page.history.length === 0
    width: parent.width
    text: page.strings.t("test.history.none")
  }

  Repeater {
    model: page.alive ? page.history : []

    // Line 1: "co-test · CPU 2 min ........ 1 h ago  ✓ passed · 0 errors",
    // the same on every row, so the verdicts form one column. Then, dim,
    // the tester's figure ("AVX-512, 37878 blocks total"), the run's peaks
    // and its clock on as few lines as hold them, broken between figures
    // (T.resultLines). The label carries the length, so no "short" tag
    // here (the Last-result card keeps it).
    Column {
      id: historyRow
      required property var modelData
      width: parent.width
      spacing: Style.space(2)
      readonly property bool passed: modelData.passed === true
      readonly property var lines: T.resultLines(String(modelData.detail || ""), String(modelData.peakPart || ""),
        String(modelData.clockPart || ""), function(s) { return captionMetrics.advanceWidth(s) }, width)

      Item {
        width: parent.width
        implicitHeight: Math.max(historyLabel.implicitHeight, historyVerdict.implicitHeight)

        Text {
          id: historyLabel
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: historyRow.modelData.label
          color: page.fg
          font.family: page.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
        Text {
          id: historyAgo
          anchors.right: historyVerdict.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: historyRow.modelData.ago
          color: page.dim
          font.family: page.fontFamily
          font.pixelSize: Style.font.caption
        }
        // "✓ passed · 0 errors" / "✗ failed · 3 errors": the count on every
        // row, dim at 0 and urgent above it.
        Row {
          id: historyVerdict
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: 0
          Verdict { anchors.verticalCenter: parent.verticalCenter; passed: historyRow.passed }
          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: " · " + page.strings.tn("test.errors", historyRow.modelData.errors).arg(historyRow.modelData.errors)
            color: historyRow.modelData.errors > 0 ? page.urgent : page.dim
            font.family: page.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }
      }

      Repeater {
        model: historyRow.lines
        Caption {
          required property var modelData
          width: historyRow.width
          text: modelData
        }
      }
    }
  }

}
