import QtQuick
import qs.Ui as Ui
import QtQuick.Controls as Controls
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model
import "../lib/test.js" as T
import "../lib/optimize.js" as Opt
import "../lib/focus.js" as Focus
import "../lib/gpu.js" as Gpu
import "../lib/chart.js" as ChartLib
import "../lib/tokens.js" as Tokens
import "../components"

// Test page (a sub-page: Home's profile "Test" action, CPU's "Test Curve
// Optimizer per core" line; root.pageArgs.kind may pick the test, e.g.
// { kind: "percore" }). Two jobs, top to bottom:
//
//   prove      the run card, the page's dominant element: what to prove as
//              tabs (CPU all cores · CPU per core · GPU · Memory) over a well that
//              says in one dim line what that test does (the full
//              description its tooltip), then "Run for
//              [length]" and Start on one row (the per-core test: "Each
//              core for [5 | 10 | 20 min]", its whole length under it,
//              "≈ 1 h for 6 cores"). While a test runs the same
//              card is the live run: headline (with the power draw), the
//              loaded part's temperature and clock trace, progress with
//              error ticks, the per-core verdicts and Stop. A failing
//              core's safer Curve Optimizer value follows the card.
//   optimize   the "Optimize CO" tab (CPU's "Optimize…", pageArgs.kind
//              "optimize"): the daemon's Curve Optimizer search in the
//              card's place (components/OptimizeCard.qml); it takes the
//              tab over while it runs or waits.
//   read       Results · risky profiles: Profile | CPU | GPU | last run, one
//              line per risky profile, tested or not; every pass its ✓ and
//              length ("✓ 40 min"), then dim words for what limits it ("✓ 2
//              min short", "✓ 2 min short · per-core untested" for a Curve
//              Optimizer profile's all-core pass, the last words on a line
//              of their own when the column is too narrow), "✗ 3 errors"
//              urgent, "untested" (dim) for none. The active profile first
//              (in the semibold; the header names it) with what its last
//              run measured. Only risky profiles carry test words, so a
//              safe one is not listed (unless a run on it failed) and the
//              header says "Perf needs no test · memory untested at 6400
//              MT/s" in place of "On Perf" (the machine's memory test
//              after it until that passed: never a false all-clear); the
//              memory verdict is the machine's, on the Memory page and Home. Each
//              profile keeps one result per part, so this is the whole
//              record (no separate history).
//
// The daemon owns the run (its test-progress / test-done events), so a
// closed panel loses nothing.
//
//   omarchy-shell qqq.oc.test start cpu 2     a 2-minute all-core CPU test
//   omarchy-shell qqq.oc.test start cpu-per-core 10   10 minutes per core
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
  readonly property string sans: root.sansFamily
  readonly property color okColor: root.okColor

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
      // A per-core run's phase per core (an older daemon: unknown, the
      // page splits `seconds` as it did).
      coreSeconds: stress.core_seconds === null || stress.core_seconds === undefined ? null : Number(stress.core_seconds),
      profile: String(stress.profile || ""),
      tune: p && p.tune ? p.tune : null
    }
  }
  property var run: null
  // The run's tab stays lit once it ends, over its verdict (also for a run
  // the page did not start: a memory test opened from the Memory page).
  onLiveRunChanged: if (liveRun !== null) {
    run = liveRun
    if (T.KINDS.indexOf(liveRun.kind) >= 0) pickedKind = liveRun.kind
  }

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
    coreSeconds: run ? run.coreSeconds : null,
    cores: coreList,
    tune: run ? run.tune : tune,
    running: running,
    elapsed: running ? elapsed : undefined
  })
  readonly property var tiles: T.tileStates(Model.coreTiles(st, run ? run.tune : tune, null, null), view,
    { pending: strings.t("test.core.pending"), testing: strings.t("test.core.testing") })
  readonly property bool showRun: view.running || view.done !== null
  // The profile the page is about: the running test's, else the active one.
  readonly property string shownProfile: running && run ? run.profile : root.active
  readonly property string shownProfileLabel: Model.plain(Model.profileLabel(shownProfile))
  // Results: a line per risky profile, the active one first.
  readonly property var results: T.resultsTable(st, root.active, Model.profileLabel)
  // The active profile has a Results line (risky, or a run on it failed).
  readonly property bool activeListed: results.some(function(r) { return r.active })
  // The active profile sets Curve Optimizer: the per-core test is the one
  // that checks it, so it is picked until the user picks another.
  readonly property bool hasCo: T.hasCo(tune)

  // The suggestion stands while the profile still has the core deeper than
  // the suggested value; once that value is staged the button says so.
  readonly property var suggestion: view.suggestion !== null && T.coFor(tune, view.suggestion.core) < view.suggestion.co ? view.suggestion : null
  readonly property string suggestionKey: suggestion ? "smu.co_cores." + suggestion.core : ""
  readonly property bool suggestionStaged: suggestion !== null && Model.stagedHas(stagedChanges, suggestionKey) && Model.num(stagedChanges[suggestionKey]) === suggestion.co

  property string seconds: String(T.DEFAULT_SECONDS)
  // The per-core test's length per core (T.CORE_LENGTHS).
  property string coreSeconds: String(T.DEFAULT_CORE_SECONDS)
  // The user's pick (or the opener's, root.pageArgs.kind); until there is
  // one, the kind the profile calls for.
  property string pickedKind: T.kindArg(root.pageArgs) || Opt.viewArg(root.pageArgs)
  readonly property string kind: pickedKind !== "" ? pickedKind : T.defaultKind(tune)
  property string startError: ""
  readonly property var kindOptions: T.KINDS.map(function(k) { return { value: k, label: strings.t("test.kind." + k) } })
  // The Curve Optimizer search (lib/optimize.js): a tab after the test
  // kinds when the daemon has one; it holds the tab while it runs or waits.
  readonly property var optJob: Opt.job(st)
  readonly property bool optActive: Opt.active(st)
  property string optError: ""
  readonly property var tabOptions: optJob === null ? kindOptions
    : kindOptions.concat([{ value: Opt.VIEW, label: strings.t("test.kind." + Opt.VIEW) }])
  // What the pickers show: the search while it runs or waits, the running
  // test's kind and length, else the choice for the next one.
  readonly property string shownKind: optActive ? Opt.VIEW : running && run !== null ? run.kind : kind
  readonly property bool isOpt: shownKind === Opt.VIEW && optJob !== null
  readonly property bool perCore: shownKind === "cpu-per-core"
  // The per-core test's whole length for the picked per-core length:
  // the warm-up plus every core ("≈ 1 h for 6 cores").
  readonly property real perCoreTotal: T.perCoreTotal(Number(coreSeconds) || T.DEFAULT_CORE_SECONDS, coreList.length)
  // The live trace: the GPU's series for a GPU run, else the CPU's, in the
  // panel's data roles; the per-core run's phases on the progress bar.
  readonly property bool traceIsGpu: shownKind === "gpu"
  // The clock in the data tint; the temperature (and the power, which is
  // only text) neutral until it runs hot, then urgent as on the CPU page
  // (the series' `tempHot`, which T.traceBands keeps).
  readonly property var traceColors: ({ clock: String(root.dataColor), temp: String(root.dim), tempHot: String(root.urgent), power: String(root.dim) })
  readonly property var traceSeries: !running ? [] : traceIsGpu
    ? Gpu.chartSeries(st, traceColors,
        { clock: strings.t("gpu.chart.clock"), temp: strings.t("gpu.chart.temp"), power: strings.t("gpu.chart.power"),
          idle: strings.t("gpu.idle"), limit: strings.t("gpu.chart.limit"), clockMax: strings.t("gpu.chart.max"),
          hot: strings.t("gpu.chart.hot"), vram: strings.t("gpu.vram") }, ChartLib.holdBlips)
    : Model.cpuChartSeries(st, run ? run.tune : tune, traceColors,
        { clock: strings.t("cpu.chart.clock"), temp: strings.t("gpu.chart.temp"), power: strings.t("gpu.chart.power"),
          max: strings.t("gpu.chart.max"), tctl: strings.t("cpu.chart.tctl"), ppt: strings.t("cpu.chart.ppt"),
          spec: strings.t("cpu.chart.spec"), peakCore: strings.t("cpu.chart.peak_core") })
  readonly property string tracePower: T.tracePower(traceSeries)
  readonly property var phases: T.phaseMarks(run ? run.kind : "", run ? run.seconds : null, coreList.map(function(c) { return c.core }),
    view.elapsed, view.running ? view.phase : "", run ? run.coreSeconds : null)

  // Require a fresh request after reconnect: clear any stale offline error
  // once the daemon is back.
  onAliveChanged: if (alive) { startError = ""; optError = "" }

  function requestFailure(ok, r) {
    if (ok) return ""
    if (r === Model.DISCONNECTED) return page.strings.t("offline.reason").arg(page.root.socketPath)
    return Model.requestError(ok, r)
  }

  // The per-core test goes by its length per core (`core_seconds`); the
  // others by their whole length. Returns a non-empty error string if the
  // request failed synchronously (e.g. daemon disconnected).
  function start(kind) {
    startError = ""
    page.pickedKind = String(kind)
    var req = String(kind) === "cpu-per-core"
      ? { kind: "cpu-per-core", core_seconds: Math.round(Number(coreSeconds)) || T.DEFAULT_CORE_SECONDS }
      : { kind: String(kind), seconds: Math.round(Number(seconds)) || T.DEFAULT_SECONDS }
    var syncError = ""
    root.client.request("test-start", req, function(ok, r) {
      if (!ok) {
        var err = page.requestFailure(ok, r)
        page.startError = err
        syncError = err
        return
      }
      page.events = []
    })
    return syncError
  }

  function stop() {
    var syncError = ""
    root.client.request("test-stop", null, function(ok, r) {
      if (!ok) {
        var err = page.requestFailure(ok, r)
        page.startError = err
        syncError = err
      }
    })
    return syncError
  }

  // The search's requests (optimize-start / -stop / -resume, the daemon's
  // defaults); "Use auto-co" is the normal apply, so Keep/Revert follows.
  function optimize(action) {
    optError = ""
    var syncError = ""
    root.client.request("optimize-" + action, null, function(ok, r) {
      if (!ok) {
        var err = page.requestFailure(ok, r)
        page.optError = err
        syncError = err
      }
    })
    return syncError
  }

  // "Set −15": a Curve Optimizer value is risky, so root.edit stages it.
  function applySuggestion() {
    var s = suggestion
    if (s === null) return
    root.edit("smu.co_cores." + s.core, s.co)
  }

  // The ended run in the Results' verdict form (T.doneHeadline).
  readonly property var done: T.doneHeadline(view.done, view.total, view.elapsed, {
    errors: function(n) { return strings.tn("test.errors", n) },
    unrecorded: strings.t("test.unrecorded"),
    stopped: strings.t("test.done.stopped"),
    short: strings.t("test.results.short")
  })
  // What a memory run started now covers (the daemon's sizing), null when
  // the daemon would refuse it.
  readonly property var memPlan: T.memTestPlan(st)

  function headline() {
    var v = view, s = strings
    if (!v.running) return ""
    var parts = [s.t("test.running")]
    if (run && run.seconds === null) parts.push(s.t("test.cli"))
    else if (v.phase === "") parts.push(s.t("test.starting"))
    // A memory run: the buffer being mapped in, then its size and pass.
    else if (v.mem !== null && v.mem.allocating) parts.push(s.t("test.phase.allocate").arg(v.mem.mib))
    else if (v.mem !== null) parts.push(s.t("test.mem.passes").arg(v.mem.mib).arg(v.mem.passes))
    else if (v.phase === "reference") parts.push(s.t("test.phase.reference"))
    else if (v.phase === "all cores") parts.push(s.t("test.phase.all"))
    else if (v.core !== null) parts.push(s.t("test.phase.core").arg(v.core))
    else parts.push(v.phase)
    if (v.rate !== "") parts.push(v.rate)
    // The loaded part's power: the trace has no power band.
    if (tracePower !== "") parts.push(tracePower)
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

  // The headline as Segments parts: words fg, figures mono, errors urgent.
  function headlineParts() {
    var sep = [["·", "w"]]
    var d = done
    var out = []
    if (view.done !== null) {
      out = Tokens.parts(d.text, "n", "f")
      // "✓ 2 min short": the word dim, as in Results.
      if (d.short !== "") out = out.concat([[d.short, "w"]])
      if (d.errors !== "") out = out.concat(sep, Tokens.parts(d.errors, "u", "u"))
      if (d.note !== "") out = out.concat(sep, [[d.note, "w"]])
      return out
    }
    var h = Tokens.parts(headline(), "n", "f")
    var e = runningErrors()
    return e !== "" ? h.concat(sep, Tokens.parts(e, "u", "u")) : h
  }

  function detail() {
    var v = view
    if (v.done !== null) return T.fmtDetail(v.done.detail)
    var parts = []
    if (v.gpu !== null) parts.push(strings.tn("test.iterations", v.gpu.iterations).arg(v.gpu.iterations))
    if (v.message !== "") parts.push(v.message)
    return parts.join(" · ")
  }

  function ipcTargetPage() {
    return page.root && typeof page.root.ipcPage === "function" ? page.root.ipcPage("test", page) : page
  }

  ShellIpc {
    target: "qqq.oc.test"
    // `minutes`: the whole run, or for cpu-per-core each core's phase.
    function start(kind: string, minutes: string): string {
      var p = page.ipcTargetPage()
      if (!p) return "error: test page not open"
      if (kind === "cpu-per-core") p.coreSeconds = String(Math.round(Number(minutes) * 60) || T.DEFAULT_CORE_SECONDS)
      else p.seconds = String(Math.round(Number(minutes) * 60) || T.DEFAULT_SECONDS)
      var err = p.start(kind)
      return err !== "" ? "error: " + err : "ok"
    }
    function stop(): string {
      var p = page.ipcTargetPage()
      if (!p) return "error: test page not open"
      var err = p.stop()
      return err !== "" ? "error: " + err : "ok"
    }
    function set(): void {
      var p = page.ipcTargetPage()
      if (p) p.applySuggestion()
    }
  }

  spacing: 0

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // The card's controls in reading order (the tabs and the length drop out
  // while a test runs; Stop takes Start's place), the suggestion's Set,
  // then the live trace.
  property int cursor: -1
  readonly property var focusables: [kindTabs, lengthSeg, actionButton, stopButton, setButton, traceChart].concat(optCard.focusItems)
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // Line widths for T.resultLines, at the small sans the lines are set in.
  FontMetrics { id: captionMetrics; font.family: page.sans; font.pixelSize: page.root.typeSmall }

  // Small dim prose.
  component Note: Text {
    width: parent ? parent.width : 0
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
  }

  // One Results cell (T.resultCell): every pass its ✓ (okColor) and its
  // length in fg, then what limits it as visible dim words: "✓ 2 min
  // short", "✓ 2 min short · per-core untested" (a Curve Optimizer
  // profile's all-core pass); the tooltip says what they mean. When the
  // words do not fit the column, the last goes on a line of its own under
  // the figure ("✓ 2 min short" over "per-core untested"). "✗ 3 errors" /
  // "✗ 2 min" in urgent for a failure; a dim "untested" for none. The
  // words elide at the cell's width, never the figure.
  component ResultCell: Item {
    id: cell
    property var result: null
    readonly property var shown: T.resultCell(result, {
      errors: function(n) { return page.strings.tn("test.errors", n) },
      short: page.strings.t("test.results.short"),
      shortTip: page.strings.t("test.results.short.tip"),
      coUntested: page.strings.t("test.results.percore.untested"),
      percore: page.strings.t("test.results.percore"),
      untested: page.strings.t("test.results.untested")
    })
    readonly property bool failed: shown.tone === "urgent"
    readonly property bool none: shown.tone === "none"
    readonly property var notes: shown.notes || []
    // All the words on the figure's line, or all but the last when they
    // would run past the cell.
    readonly property real fullWidth: (glyphText.visible ? glyphText.implicitWidth + cellRow.spacing : 0)
      + lengthText.implicitWidth + (notes.length ? cellRow.spacing + noteMetrics.advanceWidth : 0)
    readonly property bool wrapNote: notes.length > 1 && fullWidth > width
    readonly property string lineNote: wrapNote ? notes.slice(0, -1).join(" · ") : shown.note
    implicitWidth: cellRow.implicitWidth
    implicitHeight: cellColumn.implicitHeight
    TextMetrics { id: noteMetrics; font.family: page.sans; font.pixelSize: page.root.typeSmall; text: cell.shown.note }
    HoverHandler { id: cellHover }
    Ui.PanelToolTip {
      visible: cellHover.hovered && cell.shown.tip !== ""
      delay: 400
      text: cell.shown.tip
      width: Math.min(implicitWidth, Style.space(320))
    }
    Column {
      id: cellColumn
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width
      spacing: Style.space(1)
      Row {
        id: cellRow
        spacing: Style.space(5)
        Text {
          id: glyphText
          visible: cell.shown.glyph !== ""
          anchors.baseline: lengthText.baseline
          textFormat: Text.PlainText
          text: cell.shown.glyph
          color: cell.failed ? page.urgent : page.okColor
          font.family: page.sans
          font.pixelSize: page.root.typeBody
        }
        Segments {
          id: lengthText
          root: page.root
          parts: Tokens.parts(cell.shown.text, cell.failed ? "u" : "n", cell.failed ? "u" : cell.none ? "w" : "f")
          wordColor: cell.failed ? page.urgent : cell.none ? page.dim : page.fg
          numberColor: page.fg
        }
        Text {
          visible: cell.lineNote !== ""
          width: Math.max(0, Math.min(implicitWidth, cell.width - lengthText.width - (glyphText.visible ? glyphText.width + cellRow.spacing : 0) - cellRow.spacing))
          anchors.baseline: lengthText.baseline
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: cell.lineNote
          color: page.dim
          font.family: page.sans
          font.pixelSize: page.root.typeSmall
        }
      }
      // The last words, under the figure, when they did not fit beside it.
      Text {
        visible: cell.wrapNote
        x: lengthText.x
        width: Math.max(0, Math.min(implicitWidth, cell.width - x))
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: cell.wrapNote ? cell.notes[cell.notes.length - 1] : ""
        color: page.dim
        font.family: page.sans
        font.pixelSize: page.root.typeSmall
      }
    }
  }

  // ---- header ----
  // The caption names the profile a test runs on ("On co-test") when it is
  // one Results lists (risky, or a run on it failed) or a test runs; a safe
  // active profile says it needs none, then the machine's memory test
  // until that passed ("Perf needs no test · memory untested at 6400
  // MT/s", T.safeCaption: never a false all-clear). While a test runs the
  // corner figure is the elapsed clock.
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("test.title")
    caption: !page.st ? page.strings.t("overview.offline")
      : page.running || page.activeListed ? page.strings.t("test.profile").arg(page.shownProfileLabel)
      : T.safeCaption(page.st, page.shownProfileLabel, {
          safe: page.strings.t("test.safe"), untested: page.strings.t("test.safe.mem.untested"),
          partial: page.strings.t("test.safe.mem.partial"), failed: page.strings.t("test.safe.mem.failed"),
          at: page.strings.t("test.safe.mem.at")
        })
    value: page.st && page.running ? T.fmtClock(page.elapsed) : ""
    valueLabel: page.running ? page.strings.t("test.elapsed") : ""
  }

  Item { width: 1; height: Style.space(14) }

  // ---- what to prove: the tabs of the run card ----
  // The panel's shared card tabs (components/CurveTabs.qml, as on Fans).
  // Left/Right pick the neighbouring test (lib/focus.js keyStep); locked
  // while a test runs (the running kind stays lit).
  CurveTabs {
    id: kindTabs
    visible: page.alive
    enabled: page.alive && !page.running
    root: page.root
    hasCursor: page.focused === kindTabs
    options: page.tabOptions
    value: page.shownKind
    fill: page.root.wellFill
    radius: Style.cornerRadius + 2
    onChanged: function(v) { page.pickedKind = v }
  }


  // ---- the Curve Optimizer search, in the card's place ----
  OptimizeCard {
    id: optCard
    visible: page.alive && page.isOpt
    root: page.root
    width: parent.width
    job: page.optJob
    coreTiles: Model.coreTiles(page.st, page.tune, null, null)
    hasDense: page.hasDense
    canUse: Opt.canUse(page.st)
    error: page.optError
    cursor: page.focused
    onStartRequested: page.optimize("start")
    onStopRequested: page.optimize("stop")
    onResumeRequested: page.optimize("resume")
    onUseRequested: page.root.applyProfile(page.optJob ? String(page.optJob.profile || "auto-co") : "auto-co")
  }

  // ---- the run card ----
  // In the content column (one inset for cards), its text inset as far as
  // the tabs' labels.
  Item {
    id: card
    visible: page.alive && !page.isOpt
    width: parent.width
    implicitHeight: cardBody.implicitHeight + 2 * pad
    readonly property real pad: Style.space(12)
    readonly property real hpad: Style.space(14)

    Rectangle {
      width: card.width
      height: card.height
      radius: Style.cornerRadius + 2
      // Square under the first tab while it is the picked one.
      topLeftRadius: page.shownKind === T.KINDS[0] ? 0 : Style.cornerRadius + 2
      color: page.root.wellFill
    }

    Column {
      id: cardBody
      x: card.hpad
      y: card.pad
      width: card.width - 2 * card.hpad
      spacing: Style.space(12)

      // ---- the run: live, or the one that just ended ----
      Column {
        visible: page.showRun
        width: parent.width
        spacing: Style.space(10)

        // "Running · core 3 · 40 blocks/s · 84 W" then, from the first
        // error, the count in urgent; once it ended the Results' verdict
        // form, "✓ 30 min" / "✗ 2 min · 3 errors" / "Stopped at 1:10".
        // Figures in the mono, words and units in the sans.
        Row {
          width: parent.width
          spacing: Style.space(6)
          Text {
            id: doneGlyph
            visible: text !== ""
            anchors.baseline: headlineParts.baseline
            textFormat: Text.PlainText
            text: page.done.glyph
            color: page.done.state === "pass" ? page.okColor : page.urgent
            font.family: page.sans
            font.pixelSize: page.root.typeBody
            font.weight: Font.DemiBold
          }
          Segments {
            id: headlineParts
            root: page.root
            maxWidth: parent.width - (doneGlyph.visible ? doneGlyph.implicitWidth + parent.spacing : 0)
            parts: page.headlineParts()
          }
        }

        // The live trace while the run loads the part (the CPU page's
        // series, or the GPU page's for a GPU run), two bands
        // (T.traceBands): its temperature from 30 °C against the limit it
        // throttles at, and its clock from half the ceiling against that
        // ceiling, so a throttle reads as a drop, not a flat line. Lines
        // only, no fill; each band's tag says its floor ("Temp from
        // 30 °C"). The power is in the headline.
        Chart {
          id: traceChart
          hasCursor: page.focused === traceChart
          dim2: page.root.dim2
          visible: page.view.running && sampleCount > 1
          width: parent.width
          height: Style.space(130)
          color: "transparent"
          series: T.traceBands(page.traceSeries, page.traceIsGpu, { clock: page.traceColors.clock }, page.strings.t("test.trace.from"))
          weights: []
          tick: ChartLib.historyTick(page.st ? page.st.history : null)
          // The window, stated at the axis row's left end ("last 2 min").
          note: Gpu.windowText(page.st, page.strings.t("gpu.chart.last"))
          nowText: page.strings.t("gpu.chart.now")
          foreground: page.fg
          accent: page.accent
          fontFamily: page.fontFamily
          sansFamily: page.sans
        }

        // Elapsed | phases (per-core runs), errors as they came | time left.
        RunBar {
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
          background: Qt.tint(page.root.background !== undefined ? page.root.background : Commons.Color.popups.background, page.root.wellFill)
        }

        // The results grid: one tile per core with the Curve Optimizer
        // value under test and its verdict ("pending", "testing", "✓",
        // "3 ✗") in place of the clock, read-only; the core a per-core
        // phase loads adds its clock ("testing · 5100 MHz").
        CoreGrid {
          visible: page.view.cores.length > 0 && page.tiles.length > 0
          width: parent.width
          tiles: page.tiles
          hasDense: page.hasDense
          showClock: false
          interactive: false
          // A per-core run puts the loaded core's clock under its
          // "testing": every tile keeps the room for it.
          verdictLines: page.perCore ? 2 : 1
          okColor: page.okColor
          foreground: page.fg; accent: page.accent; urgent: page.urgent; fontFamily: page.fontFamily
        }

        Note { visible: text !== ""; text: page.detail() }

        // While it runs: what waits, and Stop.
        Item {
          visible: page.running
          width: parent.width
          implicitHeight: stopButton.implicitHeight
          Note {
            anchors.left: parent.left
            anchors.right: stopButton.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            width: undefined
            text: page.strings.t("test.wait")
          }
          ActionButton {
            id: stopButton
            visible: page.running
            anchors.right: parent.right
            primary: false
            hasCursor: page.focused === stopButton
            text: page.strings.t("test.stop")
            foreground: page.fg; accent: page.accent
            fontFamily: page.sans; fontSize: page.root.typeSmall
            onClicked: page.stop()
          }
        }
      }

      Rectangle {
        visible: page.showRun && !page.running
        width: parent.width
        height: 1
        color: page.root.lineColor
      }

      // ---- the next run: what it does, how long, Start ----
      Column {
        visible: !page.running
        width: parent.width
        spacing: Style.space(12)

        // What the picked test does, in one dim line; the full
        // description is its tooltip.
        Text {
          id: aboutText
          width: parent.width
          elide: Text.ElideRight
          maximumLineCount: 1
          textFormat: Text.PlainText
          text: page.strings.t("test.about." + page.kind)
          color: page.dim
          font.family: page.sans
          font.pixelSize: page.root.typeSmall
          HoverHandler { id: aboutHover }
          Ui.PanelToolTip {
            visible: aboutHover.hovered
            delay: 400
            text: page.strings.t("test.about." + page.kind + ".tip")
            width: Math.min(implicitWidth, Style.space(320))
          }
        }

        // "Run for [2 min | 10 min | 30 min | 1 h]" (the per-core test:
        // "Each core for [5 min | 10 min | 20 min]") and, at the row's
        // right end, the page's one primary action: Start (the tab and the
        // strip beside it say which test, how long).
        Item {
          width: parent.width
          implicitHeight: Math.max(lengthSeg.implicitHeight, actionButton.implicitHeight)
          Text {
            id: runForText
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: page.strings.t(page.perCore ? "test.runfor.percore" : "test.runfor")
            color: page.fg
            font.family: page.sans
            font.pixelSize: page.root.typeBody
          }
          Segmented {
            id: lengthSeg
            anchors.left: runForText.right
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            hasCursor: page.focused === lengthSeg
            options: page.perCore ? T.CORE_LENGTHS : T.LENGTHS
            value: page.perCore ? page.coreSeconds : page.seconds
            enabled: page.alive && !page.running
            foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.root.typeSmall
            onChanged: function(v) { if (page.perCore) page.coreSeconds = v; else page.seconds = v }
          }
          ActionButton {
            id: actionButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            hasCursor: page.focused === actionButton
            text: page.strings.t("test.start")
            primary: true
            enabled: page.alive && !page.running
            foreground: page.fg; accent: page.accent
            fontFamily: page.sans
            fontSize: page.root.typeBody
            horizontalPadding: Style.space(18)
            verticalPadding: Style.space(7)
            onClicked: page.start(page.kind)
          }
        }

        // Under the row: the per-core run's whole length (the warm-up and
        // every core, "≈ 1 h for 6 cores"), or a refusal from the daemon
        // (pending settings, a test already running) in urgent.
        Segments {
          visible: page.perCore
          root: page.root
          size: page.root.typeSmall
          maxWidth: parent.width
          parts: Tokens.parts(page.strings.t("test.length.percore")
            .arg(T.fmtApprox(page.perCoreTotal)).arg(Math.max(1, page.coreList.length)))
        }
        // The memory test: how much it will cover, sized as the daemon
        // sizes it ("Will test ≈ 4.9 of 15.2 GiB").
        Segments {
          visible: page.kind === "mem" && !!(page.st && page.st.mem && page.st.mem.reading)
          root: page.root
          size: page.root.typeSmall
          maxWidth: parent.width
          parts: Tokens.parts(page.memPlan !== null
            ? T.coverage(page.memPlan.mib, page.memPlan.totalMib, page.strings.t("test.mem.plan"))
            : page.strings.t("test.mem.toolittle"))
        }
        Note {
          visible: page.startError !== ""
          text: page.startError
          color: page.urgent
        }
      }
    }
  }

  // ---- suggestion ----
  // A failing core: its safer Curve Optimizer value, one click to stage.
  Item { visible: page.suggestion !== null && !page.isOpt; width: 1; height: Style.space(10) }
  Rectangle {
    visible: page.alive && page.suggestion !== null && !page.isOpt
    width: parent.width
    implicitHeight: suggestRow.implicitHeight + Style.space(18)
    radius: Style.cornerRadius + 2
    color: Qt.rgba(page.urgent.r, page.urgent.g, page.urgent.b, 0.12)
    border.width: 1
    border.color: Qt.rgba(page.urgent.r, page.urgent.g, page.urgent.b, 0.45)

    Row {
      id: suggestRow
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: Style.space(14)
      anchors.rightMargin: Style.space(14)
      spacing: Style.space(10)

      Text {
        width: parent.width - setButton.width - parent.spacing
        anchors.verticalCenter: parent.verticalCenter
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: page.suggestion
          ? page.strings.t("test.suggest").arg(page.suggestion.core).arg(page.suggestion.errors).arg(T.fmtCo(page.suggestion.from)).arg(T.fmtCo(page.suggestion.co))
          : ""
        color: page.fg
        font.family: page.sans
        font.pixelSize: page.root.typeBody
      }
      ActionButton {
        id: setButton
        primary: false
        anchors.verticalCenter: parent.verticalCenter
        text: page.suggestionStaged ? page.strings.t("test.staged") : page.strings.t("test.set").arg(page.suggestion ? T.fmtCo(page.suggestion.co) : "")
        // Staging is harmless mid-run, but Apply waits for the run to end.
        tooltipText: page.running ? page.strings.t("test.set.after") : ""
        foreground: page.fg
        accent: page.accent
        fontFamily: page.sans
        fontSize: page.root.typeSmall
        enabled: !page.suggestionStaged
        hasCursor: page.focused === setButton
        onClicked: page.applySuggestion()
      }
    }
  }

  // ---- results: a verdict per profile ----
  Item { visible: page.alive && !page.running; width: 1; height: Style.space(18) }

  // "Results · risky profiles" as Home labels its sections ("CPU",
  // "Memory"): the small sans a shade under fg, so it heads the table
  // instead of reading as one more profile row.
  Text {
    visible: page.alive && !page.running
    width: parent.width
    bottomPadding: Style.space(6)
    textFormat: Text.PlainText
    text: page.strings.t("test.results")
    color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.8)
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
  }

  // The column names, dim: Profile · CPU · GPU · last run (right-aligned
  // over the ages). The CPU column is the wide one: its cell may carry
  // "short · per-core untested" after the figure. A real gutter between
  // the columns: a cell ends `gutter` short of the next.
  Item {
    id: resultsHead
    visible: page.alive && !page.running && page.results.length > 0
    width: parent.width
    implicitHeight: Style.space(24)
    readonly property real gutter: Style.space(20)
    readonly property real cpuX: Math.round(width * 0.2)
    readonly property real gpuX: Math.round(width * 0.6)
    // A result cell's width: to the next column, less the gutter.
    readonly property real colWidth: gpuX - cpuX - gutter
    component ColumnName: Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
    }
    ColumnName { text: page.strings.t("test.results.profile") }
    ColumnName { x: resultsHead.cpuX; text: page.strings.t("test.results.cpu") }
    ColumnName { x: resultsHead.gpuX; text: page.strings.t("test.results.gpu") }
    ColumnName { anchors.right: parent.right; text: page.strings.t("test.results.last") }
  }

  Note {
    visible: page.alive && !page.running && page.results.length === 0
    bottomPadding: Style.space(10)
    text: page.strings.t("test.results.none")
  }

  Repeater {
    model: page.alive && !page.running ? page.results : []

    Column {
      id: resultRow
      required property var modelData
      width: parent.width
      spacing: 0
      readonly property var cpu: modelData.cpu
      readonly property var gpu: modelData.gpu
      readonly property bool untested: cpu === null && gpu === null

      Item {
        width: parent.width
        // Taller when a cell's last words take a line of their own.
        implicitHeight: Math.max(Style.space(40), cpuCell.implicitHeight + Style.space(16), gpuCell.implicitHeight + Style.space(16))
        Rectangle { width: parent.width; height: 1; color: page.root.lineColor }
        // The active profile: its name in the semibold (the header says
        // "On Perf", so no word follows it). Every cell is clipped to its
        // column: the name to the CPU column, the CPU result to the GPU
        // column, the GPU one to the "ago" at the right end.
        Text {
          anchors.verticalCenter: parent.verticalCenter
          width: Math.min(implicitWidth, resultsHead.cpuX - Style.space(10))
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: resultRow.modelData.label
          color: page.fg
          font.family: page.sans
          font.pixelSize: page.root.typeBody
          font.weight: resultRow.modelData.active ? Font.DemiBold : Font.Normal
        }
        // A part with no result reads a dim "untested".
        ResultCell { id: cpuCell; x: resultsHead.cpuX; width: resultsHead.colWidth; clip: true; anchors.verticalCenter: parent.verticalCenter; result: resultRow.cpu }
        ResultCell {
          id: gpuCell
          x: resultsHead.gpuX
          width: Math.max(0, Math.min(resultsHead.colWidth, (agoText.text !== "" ? agoText.x - resultsHead.gutter : parent.width) - resultsHead.gpuX))
          clip: true
          anchors.verticalCenter: parent.verticalCenter
          result: resultRow.gpu
        }
        Text {
          id: agoText
          visible: text !== ""
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: resultRow.modelData.ago
          color: page.dim
          font.family: page.sans
          font.pixelSize: page.root.typeSmall
        }
      }

      // The active profile's last runs: what the hardware did ("peak
      // 88 °C · 112 W · avg 4710 MHz"), a short all-core pass on a CO
      // profile pointing at the per-core test, a per-core run's clock per
      // core on the CPU page's tiles, and boots that went down with these
      // settings live (urgent).
      Column {
        visible: resultRow.modelData.active && (!resultRow.untested || resultRow.modelData.crashes > 0)
        width: parent.width
        spacing: Style.space(6)
        bottomPadding: Style.space(10)

        Repeater {
          model: resultRow.modelData.active ? [resultRow.cpu, resultRow.gpu].filter(function(r) { return r !== null }) : []
          Column {
            id: lastRun
            required property var modelData
            width: parent.width
            spacing: Style.space(6)
            Note {
              visible: text !== ""
              text: {
                var lines = T.resultLines(lastRun.modelData.detail, lastRun.modelData.peakPart, lastRun.modelData.clockPart,
                  function(s) { return captionMetrics.advanceWidth(s) }, width - Style.space(40))
                if (!lines.length) return ""
                // ("short" is the Results cell's word, above it.)
                return page.strings.t("test.last." + lastRun.modelData.kind) + " · " + lines.join(" · ")
              }
            }
            Note {
              visible: lastRun.modelData.coHint
              text: page.strings.t("test.last.cohint")
            }
            CoreGrid {
              readonly property var resultTiles: lastRun.modelData.kind === "cpu"
                ? T.resultCoreTiles(Model.coreTiles(page.st, page.tune, null, null), lastRun.modelData.result) : []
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
        Note {
          visible: resultRow.modelData.crashes > 0
          text: page.strings.t("test.crashes").arg(resultRow.modelData.crashes)
          color: page.urgent
        }
      }
    }
  }
}
