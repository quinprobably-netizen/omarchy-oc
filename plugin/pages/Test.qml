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
import "../lib/tokens.js" as Tokens
import "../components"

// Test page (a sub-page: Home's profile "Test" action, CPU's "Test Curve
// Optimizer per core" line; root.pageArgs.kind may pick the test, e.g.
// { kind: "percore" }). Two jobs, top to bottom:
//
//   prove      the run card, the page's dominant element: what to prove as
//              tabs (CPU all cores · CPU per core · GPU) over a well that
//              says in one sentence what that test does, how long to run
//              it and one large Start. While a test runs the same card is
//              the live run: headline, the loaded part's trace, progress
//              with error ticks, the per-core verdicts and Stop. A failing
//              core's safer Curve Optimizer value follows the card.
//   read       Results: one line per profile with its CPU and GPU verdict
//              ("✓ 40 min", "✗ 2 min · 3 errors"), the active profile first
//              with what its last run measured; then History, a Section
//              ("4 runs · last passed 7 h ago") with every recorded run.
//
// The daemon owns the run (its test-progress / test-done events), so a
// closed panel loses nothing.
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
  // Results: a line per profile, the active one first.
  readonly property var results: T.resultsTable(st, root.active, Model.profileLabel)
  // The active profile sets Curve Optimizer: the per-core test is the one
  // that checks it, so it is picked until the user picks another.
  readonly property bool hasCo: T.hasCo(tune)

  // The suggestion stands while the profile still has the core deeper than
  // the suggested value; once that value is staged the button says so.
  readonly property var suggestion: view.suggestion !== null && T.coFor(tune, view.suggestion.core) < view.suggestion.co ? view.suggestion : null
  readonly property string suggestionKey: suggestion ? "smu.co_cores." + suggestion.core : ""
  readonly property bool suggestionStaged: suggestion !== null && Model.stagedHas(stagedChanges, suggestionKey) && Model.num(stagedChanges[suggestionKey]) === suggestion.co

  property string seconds: String(T.DEFAULT_SECONDS)
  // The user's pick (or the opener's, root.pageArgs.kind); until there is
  // one, the kind the profile calls for.
  property string pickedKind: T.kindArg(root.pageArgs)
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

  // Opens the History section (the harness, a future pageArgs).
  function openHistory() { historySection.setExpanded(true) }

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

  spacing: 0

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // The card's controls in reading order (the tabs and the length drop out
  // while a test runs; Stop takes Start's place), the suggestion's Set,
  // the live trace, then the History header.
  property int cursor: -1
  readonly property var focusables: [kindTabs, lengthSeg, actionButton, stopButton, setButton, traceChart]
    .concat(historySection.keys([]))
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

  // One recorded result in a Results cell: "✓ 40 min" (the glyph in
  // okColor), "✗ 2 min · 3 errors" (urgent), "—" when none.
  component ResultCell: Row {
    property var result: null
    spacing: Style.space(5)
    Text {
      anchors.baseline: lengthText.baseline
      textFormat: Text.PlainText
      text: parent.result === null ? "—" : parent.result.passed ? "✓" : "✗"
      color: parent.result === null ? page.dim : parent.result.passed ? page.okColor : page.urgent
      font.family: page.sans
      font.pixelSize: page.root.typeBody
    }
    Segments {
      id: lengthText
      visible: parent.result !== null
      root: page.root
      parts: parent.result === null ? [] : Tokens.parts(parent.result.length)
      wordColor: page.dim
    }
    Text {
      visible: parent.result !== null && parent.result.errors > 0
      anchors.baseline: lengthText.baseline
      textFormat: Text.PlainText
      text: parent.result !== null && parent.result.errors > 0 ? "· " + page.strings.tn("test.errors", parent.result.errors).arg(parent.result.errors) : ""
      color: page.urgent
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
    }
  }

  // ---- header ----
  // The caption names the profile ("On co-test"); while a test runs the
  // corner figure is the elapsed clock.
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("test.title")
    caption: page.st ? page.strings.t("test.profile").arg(page.shownProfileLabel) : page.strings.t("overview.offline")
    value: page.st && page.running ? T.fmtClock(page.elapsed) : ""
    valueLabel: page.running ? page.strings.t("test.elapsed") : ""
  }

  Item { width: 1; height: Style.space(14) }

  // ---- what to prove: the tabs of the run card ----
  // Left/Right pick the neighbouring test (lib/focus.js keyStep); locked
  // while a test runs (the running kind stays lit).
  Item {
    id: kindTabs
    visible: page.alive
    x: -page.root.wellBleed
    enabled: page.alive && !page.running
    implicitWidth: tabRow.implicitWidth
    implicitHeight: tabRow.implicitHeight

    readonly property bool keyEnabled: enabled
    function keyStep(dx) {
      var v = Focus.optionStep(Focus.optionValues(page.kindOptions), page.shownKind, dx)
      if (v !== null) page.pickedKind = v
    }

    CursorRing { visible: page.focused === kindTabs; foreground: page.fg; accent: page.accent }

    Row {
      id: tabRow
      spacing: 0
      Repeater {
        model: page.kindOptions
        Item {
          id: tab
          required property var modelData
          readonly property bool on: modelData.value === page.shownKind
          width: tabText.implicitWidth + Style.space(28)
          height: Style.space(38)
          // The picked tab is part of the card: the well's fill runs up
          // into it, an accent line on its top edge.
          Rectangle {
            visible: tab.on
            width: parent.width
            height: parent.height
            topLeftRadius: Style.cornerRadius + 2
            topRightRadius: Style.cornerRadius + 2
            color: page.root.wellFill
          }
          Rectangle {
            visible: tab.on
            x: Style.space(14)
            y: Style.space(2)
            width: parent.width - Style.space(28)
            height: Math.max(2, Style.space(2))
            radius: height / 2
            color: page.accent
          }
          Text {
            id: tabText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: tab.modelData.label
            color: tab.on || tabMouse.containsMouse && kindTabs.enabled ? page.fg : page.running ? Qt.rgba(page.dim.r, page.dim.g, page.dim.b, 0.6) : page.dim
            font.family: page.sans
            font.pixelSize: page.root.typeBody
            font.weight: tab.on ? Font.DemiBold : Font.Normal
          }
          MouseArea {
            id: tabMouse
            anchors.fill: parent
            enabled: kindTabs.enabled
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: page.pickedKind = tab.modelData.value
          }
        }
      }
    }
  }

  // ---- the run card ----
  Item {
    id: card
    visible: page.alive
    width: parent.width
    implicitHeight: cardBody.implicitHeight + 2 * pad
    readonly property real pad: Style.space(12)

    Rectangle {
      x: -page.root.wellBleed
      width: card.width + 2 * page.root.wellBleed
      height: card.height
      radius: Style.cornerRadius + 2
      // Square under the first tab while it is the picked one.
      topLeftRadius: page.shownKind === T.KINDS[0] ? 0 : Style.cornerRadius + 2
      color: page.root.wellFill
    }

    Column {
      id: cardBody
      y: card.pad
      width: card.width
      spacing: Style.space(12)

      // ---- the run: live, or the one that just ended ----
      Column {
        visible: page.showRun
        width: parent.width
        spacing: Style.space(10)

        // "Running · core 3 · 40 blocks/s" then, from the first error, the
        // count in urgent; "Passed" / "Failed · 2 errors" once it ended.
        Row {
          width: parent.width
          Text {
            width: Math.min(implicitWidth, parent.width - (errorsText.visible ? errorsText.implicitWidth : 0))
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: page.headline()
            color: page.view.done !== null && !page.view.done.passed && !page.view.done.interrupted ? page.urgent
              : page.view.done !== null && page.view.done.passed ? page.okColor : page.fg
            font.family: page.sans
            font.pixelSize: page.root.typeBody
            font.weight: Font.DemiBold
          }
          Text {
            id: errorsText
            visible: text !== ""
            textFormat: Text.PlainText
            text: page.runningErrors() !== "" ? " · " + page.runningErrors() : ""
            color: page.urgent
            font.family: page.sans
            font.pixelSize: page.root.typeBody
            font.weight: Font.DemiBold
          }
        }

        // The live trace while the run loads the part (the CPU page's
        // bands, or the GPU page's for a GPU run): its temperature against
        // the limit it throttles at, its clock against the ceiling (CPU
        // runs) and its power against the PPT or its spec (CPU) or the
        // PL1 (GPU).
        Chart {
          id: traceChart
          hasCursor: page.focused === traceChart
          dim2: page.root.dim2
          visible: page.view.running && sampleCount > 1
          width: parent.width
          height: page.traceIsGpu ? Style.space(96) : Style.space(130)
          color: "transparent"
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

        // What the picked test does, in one sentence (and, for the
        // per-core test picked for a CO profile, that it was picked).
        Text {
          width: parent.width
          wrapMode: Text.Wrap
          textFormat: Text.PlainText
          text: page.strings.t("test.about." + page.kind)
          color: Qt.tint(page.dim, Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.35))
          font.family: page.sans
          font.pixelSize: page.root.typeBody
          lineHeight: 1.08
        }

        Row {
          width: parent.width
          spacing: Style.space(12)
          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: page.strings.t("test.runfor")
            color: page.fg
            font.family: page.sans
            font.pixelSize: page.root.typeBody
          }
          Segmented {
            id: lengthSeg
            anchors.verticalCenter: parent.verticalCenter
            hasCursor: page.focused === lengthSeg
            options: T.LENGTHS
            value: page.seconds
            enabled: page.alive && !page.running
            foreground: page.fg; accent: page.accent; fontFamily: page.sans; fontSize: page.root.typeSmall
            onChanged: function(v) { page.seconds = v }
          }
        }

        // The one large Start; on its left, the per-core run's real total
        // (the length is each phase's, so the run takes longer) or a
        // refusal from the daemon (pending settings, a test already
        // running) in urgent.
        Item {
          width: parent.width
          implicitHeight: actionButton.implicitHeight
          Column {
            anchors.left: parent.left
            anchors.right: actionButton.left
            anchors.rightMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)
            Segments {
              visible: page.perCore
              root: page.root
              size: page.root.typeSmall
              maxWidth: parent.width
              parts: Tokens.parts(page.strings.t("test.length.percore")
                .arg(T.fmtSpan(T.totalSeconds("cpu-per-core", page.shownSeconds, page.coreList.length)))
                .arg(T.fmtSpan(T.perCoreSeconds(page.shownSeconds, page.coreList.length))))
            }
            Note {
              visible: page.startError !== ""
              text: page.startError
              color: page.urgent
            }
          }
          ActionButton {
            id: actionButton
            anchors.right: parent.right
            hasCursor: page.focused === actionButton
            text: page.strings.t("test.start." + page.kind).arg(T.fmtLength(Number(page.seconds) || T.DEFAULT_SECONDS))
            primary: true
            enabled: page.alive && !page.running
            foreground: page.fg; accent: page.accent
            fontFamily: page.sans
            fontSize: page.root.typeBody
            horizontalPadding: Style.space(18)
            verticalPadding: Style.space(9)
            onClicked: page.start(page.kind)
          }
        }
      }
    }
  }

  // ---- suggestion ----
  // A failing core: its safer Curve Optimizer value, one click to stage.
  Item { visible: page.suggestion !== null; width: 1; height: Style.space(10) }
  Rectangle {
    visible: page.alive && page.suggestion !== null
    x: -page.root.wellBleed
    width: parent.width + 2 * page.root.wellBleed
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
      anchors.leftMargin: page.root.wellBleed
      anchors.rightMargin: page.root.wellBleed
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

  Item {
    id: resultsHead
    visible: page.alive && !page.running
    width: parent.width
    implicitHeight: Style.space(30)
    readonly property real cpuX: Math.round(width * 0.33)
    readonly property real gpuX: Math.round(width * 0.67)
    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.strings.t("test.results")
      color: page.fg
      font.family: page.sans
      font.pixelSize: page.root.typeBody
      font.weight: Font.Medium
    }
    Text {
      visible: page.results.length > 0
      x: resultsHead.cpuX
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.strings.t("test.results.cpu")
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
    }
    Text {
      visible: page.results.length > 0
      x: resultsHead.gpuX
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: page.strings.t("test.results.gpu")
      color: page.dim
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
    }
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

      Item {
        width: parent.width
        implicitHeight: Style.space(40)
        Rectangle { width: parent.width; height: 1; color: page.root.lineColor }
        // The active profile: the accent bar a changed Section carries.
        Rectangle {
          visible: resultRow.modelData.active
          x: -Style.space(12)
          anchors.verticalCenter: parent.verticalCenter
          width: Math.max(2, Style.space(3))
          height: Style.space(20)
          radius: width / 2
          color: page.accent
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          width: resultsHead.cpuX - Style.space(10)
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: resultRow.modelData.label
          color: page.fg
          font.family: page.sans
          font.pixelSize: page.root.typeBody
          font.weight: resultRow.modelData.active ? Font.DemiBold : Font.Normal
        }
        ResultCell { x: resultsHead.cpuX; anchors.verticalCenter: parent.verticalCenter; result: resultRow.cpu }
        ResultCell { x: resultsHead.gpuX; anchors.verticalCenter: parent.verticalCenter; result: resultRow.gpu }
        Text {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: resultRow.cpu === null && resultRow.gpu === null ? page.strings.t("test.results.untested") : resultRow.modelData.ago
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
        visible: resultRow.modelData.active && (children.length > 0)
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
                return page.strings.t("test.last." + lastRun.modelData.kind) + " · " + lines.join(" · ")
                  + (lastRun.modelData.short ? " · " + page.strings.t("test.short.word") : "")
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

  // ---- history ----
  Section {
    id: historySection
    visible: page.alive
    root: page.root
    width: parent.width
    hasCursor: page.focused === historySection.header
    name: page.strings.t("test.history")
    summaryParts: Tokens.parts(page.history.length === 0 ? page.strings.t("test.history.none")
      : T.historySummary(page.history, {
          runs: function(n) { return page.strings.tn("test.runs", n) },
          pass: page.strings.t("test.history.pass"),
          fail: page.strings.t("test.history.fail")
        }))
    contentSpacing: Style.space(10)

    // "co-test · CPU 2 min ........ 1 h ago  ✓ passed · 0 errors", the
    // same on every row so the verdicts form one column; then, dim, the
    // tester's figure, the run's peaks and its clock on as few lines as
    // hold them (T.resultLines).
    Repeater {
      model: page.history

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
            anchors.right: historyAgo.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: historyRow.modelData.label
            color: page.fg
            font.family: page.sans
            font.pixelSize: page.root.typeBody
          }
          Text {
            id: historyAgo
            anchors.right: historyVerdict.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: historyRow.modelData.ago
            color: page.dim
            font.family: page.sans
            font.pixelSize: page.root.typeSmall
          }
          // "✓ passed · 0 errors" / "✗ failed · 3 errors": the count on
          // every row, dim at 0 and urgent above it.
          Row {
            id: historyVerdict
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 0
            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: historyRow.passed ? page.strings.t("test.result.pass") : page.strings.t("test.result.fail")
              color: historyRow.passed ? page.okColor : page.urgent
              font.family: page.sans
              font.pixelSize: page.root.typeSmall
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: " · " + page.strings.tn("test.errors", historyRow.modelData.errors).arg(historyRow.modelData.errors)
              color: historyRow.modelData.errors > 0 ? page.urgent : page.dim
              font.family: page.sans
              font.pixelSize: page.root.typeSmall
            }
          }
        }

        Repeater {
          model: historyRow.lines
          Note {
            required property var modelData
            width: historyRow.width
            text: modelData
          }
        }
      }
    }
  }
}
