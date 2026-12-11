import QtQuick
import qs.Commons as Commons
import "../lib/optimize.js" as Opt
import "../lib/test.js" as T
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// The Test page's "Optimize CO" view: the daemon's Curve Optimizer search
// (status.optimize, lib/optimize.js) in the run card's well.
//
//   idle / stopped   what it does in one paragraph with its own numbers
//                    (each core alone, 5 deeper per step of 2 min down to
//                    −30; a margin of one step back; then all together;
//                    hours; a crash is handled; the result is a candidate),
//                    "Candidate offsets save to auto-co" and Start
//   running          the headline ("Core 3 at −20", the paragraph behind its
//                    "?", the step's time left at the right), the whole
//                    search's progress by cores finished (load so far | up
//                    to … left), the core tiles (offset under test or found,
//                    testing / ✓ / ✗ / waiting, the trial that bounds it)
//                    and Stop
//   paused           the daemon's reason (a crash, the watchdog) over the
//                    tiles, Stop and Resume
//   done             "✓ Candidate offsets · all-core check passed", the tiles
//                    with each core's candidate (one step back from its
//                    deepest pass, "passed −25" under it), "per-core
//                    untested" and Use auto-co (the normal Keep/Revert
//                    apply), Search again. The search never counts as the
//                    per-core test: its steps are minutes long and one step
//                    deeper than the result.
//   failed           the reason in urgent, the tiles, Search again
//
// The page sends the requests (the signals); `cursor` is the page's
// keyboard cursor item, `focusItems` this card's controls in order.
Item {
  id: card

  required property var root
  property var job: null
  // Model.coreTiles for the active profile (lib/optimize.js tiles lays the
  // search on top).
  property var coreTiles: []
  property bool hasDense: true
  property bool canUse: false
  property string error: ""
  property var cursor: null

  signal startRequested()
  signal stopRequested()
  signal resumeRequested()
  signal useRequested()

  readonly property var strings: root.strings
  readonly property string searchState: job ? String(job.state || "") : ""
  readonly property bool live: searchState === "running" || searchState === "paused"
  readonly property bool hasRun: live || searchState === "done" || searchState === "failed"
  readonly property var head: Opt.headline(job, {
    core: strings.t("opt.core"), confirm: strings.t("opt.confirm"), final: strings.t("opt.final"),
    starting: strings.t("opt.starting"), done: strings.t("opt.done"), failed: strings.t("opt.failed"), paused: strings.t("opt.paused"),
    stopped: strings.t("opt.stopped") })
  readonly property var tiles: Opt.tiles(coreTiles, job,
    { testing: strings.t("opt.testing"), waiting: strings.t("opt.waiting"), skipped: "—",
      deepest: strings.t("opt.deepest"), failedAt: strings.t("opt.failed_at") })
  readonly property real pad: Commons.Style.space(12)
  readonly property real hpad: Commons.Style.space(14)
  // The paragraph: the options a Start uses before a search, the job's own
  // once there is one (the "?" by the headline).
  function about(next) {
    return Opt.aboutText(Opt.options(job, next), Opt.fmtAbout(job ? job.estimate : null) || strings.t("opt.hours"),
      strings.t("opt.about"), { marginOne: strings.t("opt.margin.one"), marginMany: strings.t("opt.margin.many") })
  }
  readonly property var focusItems: [startButton, stopButton, resumeButton, againButton, useButton]

  implicitHeight: body.implicitHeight + 2 * pad

  // In the content column (one inset for cards), its text inset as far as
  // the Test page's tab labels.
  Rectangle {
    width: card.width
    height: card.height
    color: card.root.wellFill
  }

  component Note: Text {
    width: parent ? parent.width : 0
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: card.root.dim
    font.family: card.root.sansFamily
    font.pixelSize: card.root.typeSmall
  }

  Column {
    id: body
    x: card.hpad
    y: card.pad
    width: card.width - 2 * card.hpad
    spacing: Commons.Style.space(12)

    // ---- what it does (before a search, after a stop) ----
    Text {
      visible: !card.hasRun
      width: parent.width
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: card.about(true)
      color: Qt.tint(card.root.dim, Qt.rgba(card.root.fg.r, card.root.fg.g, card.root.fg.b, 0.35))
      font.family: card.root.sansFamily
      font.pixelSize: card.root.typeBody
      lineHeight: 1.08
    }

    // ---- the search: headline, progress, tiles ----
    Item {
      visible: card.hasRun
      width: parent.width
      implicitHeight: Math.max(headRow.implicitHeight, stepLeftText.implicitHeight)
      Row {
        id: headRow
        width: parent.width - (stepLeftText.visible ? stepLeftText.implicitWidth + Commons.Style.space(10) : 0)
        spacing: Commons.Style.space(6)
        readonly property real tipWidth: aboutTip.implicitWidth + spacing
        Text {
          id: glyph
          visible: text !== ""
          anchors.baseline: headParts.baseline
          textFormat: Text.PlainText
          text: card.head.state === "pass" ? "✓" : card.head.state === "fail" ? "✗" : ""
          color: card.head.state === "pass" ? card.root.okColor : card.root.urgent
          font.family: card.root.sansFamily
          font.pixelSize: card.root.typeBody
          font.weight: Font.DemiBold
        }
        Segments {
          id: headParts
          root: card.root
          maxWidth: headRow.width - headRow.tipWidth - (glyph.visible ? glyph.implicitWidth + headRow.spacing : 0)
          parts: Tokens.parts(card.head.text, "n", "f")
          wordColor: card.head.state === "fail" ? card.root.urgent : card.root.fg
        }
        // How the search goes (its step, step length and margin) while the
        // paragraph is off screen.
        InfoTip {
          id: aboutTip
          root: card.root
          anchors.verticalCenter: headParts.verticalCenter
          text: card.hasRun ? card.about(false) : ""
        }
      }
      Text {
        id: stepLeftText
        readonly property var secs: Opt.stepLeft(card.job)
        visible: card.searchState === "running" && secs !== null
        anchors.right: parent.right
        anchors.verticalCenter: headRow.verticalCenter
        textFormat: Text.PlainText
        text: secs !== null ? card.strings.t("opt.step_left").arg(T.fmtClock(secs)) : ""
        color: card.root.dim
        font.family: card.root.sansFamily
        font.pixelSize: card.root.typeSmall
      }
    }

    RunBar {
      visible: card.live
      width: parent.width
      // By cores finished (and the final all-core run): it never moves back.
      pct: 100 * Opt.progress(card.job)
      // The load done so far (a pause does not count).
      elapsedText: card.job ? T.fmtClock(Opt.loadedSeconds(card.job)) : ""
      remainingText: card.job && Number(card.job.eta) > 0 ? card.strings.t("opt.left").arg(Opt.fmtLeft(card.job.eta)) : ""
      foreground: card.root.fg; accent: card.root.accent; urgent: card.root.urgent; fontFamily: card.root.fontFamily
      background: Qt.tint(card.root.background !== undefined ? card.root.background : Phos.surface, card.root.wellFill)
    }

    CoreGrid {
      visible: card.hasRun && card.tiles.length > 0
      width: parent.width
      tiles: card.tiles
      hasDense: card.hasDense
      showClock: false
      interactive: false
      verdictLines: 2
      okColor: card.root.okColor
      foreground: card.root.fg; accent: card.root.accent; urgent: card.root.urgent; fontFamily: card.root.fontFamily
      sansFamily: card.root.sansFamily
    }

    // The daemon's reason for a pause (a crash, the watchdog) or a
    // failure, as it says it.
    Note {
      visible: (card.searchState === "paused" || card.searchState === "failed") && text !== ""
      text: card.job ? String(card.job.message || "") : ""
      color: card.searchState === "failed" ? card.root.urgent : card.root.fg
      font.pixelSize: card.root.typeBody
    }

    Rectangle {
      visible: card.hasRun
      width: parent.width
      height: 1
      color: card.root.lineColor
    }

    // ---- the actions: one primary at most ----
    Item {
      width: parent.width
      implicitHeight: Math.max(actionNote.implicitHeight, buttons.implicitHeight)
      Note {
        id: actionNote
        anchors.left: parent.left
        anchors.right: buttons.left
        anchors.rightMargin: Commons.Style.space(10)
        anchors.verticalCenter: parent.verticalCenter
        width: undefined
        text: card.searchState === "running" ? card.strings.t("test.wait")
          : card.searchState === "done" ? card.strings.t("opt.saved").arg(card.job ? String(card.job.profile || "auto-co") : "auto-co")
          : card.live || card.searchState === "failed" ? ""
          : card.strings.t("opt.saves")
      }
      Row {
        id: buttons
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Commons.Style.space(8)
        TuneButton {
          id: againButton
          visible: card.searchState === "done" || card.searchState === "failed"
          primary: false
          hasCursor: card.cursor === againButton
          text: card.strings.t("opt.again")
          enabled: card.root.alive
          foreground: card.root.fg; accent: card.root.accent
          fontFamily: card.root.sansFamily; fontSize: card.root.typeSmall
          anchors.verticalCenter: parent.verticalCenter
          onClicked: card.startRequested()
        }
        TuneButton {
          id: stopButton
          visible: card.live
          primary: false
          hasCursor: card.cursor === stopButton
          text: card.strings.t("opt.stop")
          foreground: card.root.fg; accent: card.root.accent
          fontFamily: card.root.sansFamily; fontSize: card.root.typeSmall
          anchors.verticalCenter: parent.verticalCenter
          onClicked: card.stopRequested()
        }
        TuneButton {
          id: resumeButton
          visible: card.searchState === "paused"
          primary: true
          hasCursor: card.cursor === resumeButton
          text: card.strings.t("opt.resume")
          foreground: card.root.fg; accent: card.root.accent
          fontFamily: card.root.sansFamily; fontSize: card.root.typeBody
          horizontalPadding: Commons.Style.space(18); verticalPadding: Commons.Style.space(7)
          anchors.verticalCenter: parent.verticalCenter
          onClicked: card.resumeRequested()
        }
        TuneButton {
          id: useButton
          visible: card.searchState === "done"
          primary: card.canUse
          hasCursor: card.cursor === useButton
          text: card.canUse ? card.strings.t("opt.use").arg(card.job ? String(card.job.profile || "auto-co") : "auto-co") : card.strings.t("opt.in_use")
          enabled: card.canUse && card.root.alive
          foreground: card.root.fg; accent: card.root.accent
          fontFamily: card.root.sansFamily; fontSize: card.root.typeBody
          horizontalPadding: Commons.Style.space(18); verticalPadding: Commons.Style.space(7)
          anchors.verticalCenter: parent.verticalCenter
          onClicked: card.useRequested()
        }
        TuneButton {
          id: startButton
          visible: !card.hasRun
          primary: true
          hasCursor: card.cursor === startButton
          text: card.strings.t("opt.start")
          enabled: card.root.alive && !!card.job && card.job.available !== false
          tooltipText: card.job && card.job.available === false ? card.root.strings.t("cpu.limits.unavailable") : ""
          foreground: card.root.fg; accent: card.root.accent
          fontFamily: card.root.sansFamily; fontSize: card.root.typeBody
          horizontalPadding: Commons.Style.space(18); verticalPadding: Commons.Style.space(7)
          anchors.verticalCenter: parent.verticalCenter
          onClicked: card.startRequested()
        }
      }
    }

    Note {
      visible: card.error !== ""
      text: card.error
      color: card.root.urgent
    }
  }
}
