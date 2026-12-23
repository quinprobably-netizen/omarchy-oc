import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/cpu.js" as CpuLib
import "../lib/qathode"

// The staged risky edits and their Apply, read from root.staged. Two
// places use it:
//
// Above the page (Panel.qml, `inPage: false`): "3 changes: PPT fast 65 W
// · Core 2 −15" then [ Discard ] [ Apply ], the count first so a cut line
// still says how much is staged; nothing while nothing is staged. It sits
// under the glance, above the scroller, so it never scrolls away. On a
// page that carries the bar itself (Model.stageInPage: CPU, GPU) this one
// stands aside.
//
// The CPU and GPU pages' bottom slot (`inPage: true`): at rest no box,
// only the page's own last live edit as plain dim text (`restText`, "Max
// Zen 4 → 4800 MHz · saved to Custom"; nothing at all while it is "");
// while changes wait, the Apply bar in its place:
//
//   ┌──────────────────────────────────────────────┐
//   │ PPT fast 88 → 100 W              [Discard] [Apply] │
//   │ after Apply: holds until reboot                    │
//   └──────────────────────────────────────────────┘
//
// what changes, from → to (Model.stageBarView), and exactly what Apply
// leads to (a Curve Optimizer or GPU PL1 change opens the Keep window, a
// power limit the firmware can't report back holds until reboot). The
// buttons are `discardItem` / `applyItem` for the page's own keyboard
// ring (keyActivate), ringed while `cursorOn` names them.
//
// apply() and discard() go to root.applyStaged() / root.discardStaged().
Item {
  id: bar

  required property var root

  // Keyboard cursor: "" or one of the button keys ("discard", "apply").
  property string cursorOn: ""
  property bool inPage: false
  property string restText: ""
  // Words for the bottom slot's bar (Model.stageBarView).
  property var labels: ({})
  property var words: ({})

  signal apply()
  signal discard()

  readonly property int count: Model.stagedCount(root.staged)
  readonly property string summary: Model.stagedSummary(root.staged)
  readonly property var view: inPage ? Model.stageBarView(root.status, root.staged, labels, words) : null
  // The profile the changes go to, by its shown name ("Perf", "Custom").
  readonly property string profile: root.staged && root.staged.profile ? Model.homeLabel(String(root.staged.profile)) : ""
  readonly property bool shown: count > 0 && (inPage || !Model.stageInPage(root.page))
  // The profile the edits go to when it is not the running one (OC-6).
  readonly property string target: Model.stageTarget(root.status, root.staged)
  readonly property color fg: root.fg
  readonly property color accent: root.accent
  readonly property string fontFamily: root.fontFamily
  // On a built-in the edit goes into a copy ("Custom"): the button says so.
  readonly property string copy: Model.editNote(root.status) !== ""
    ? CpuLib.editTarget(root.status, root.status.active, Model.profileLabel) : ""
  readonly property string applyText: target !== "" ? root.strings.t("stage.apply.to").arg(target)
    : copy !== "" ? root.strings.t("stage.apply.copy").arg(copy) : root.strings.t("stage.apply")
  readonly property string applyTip: target !== "" ? applyText : copy !== "" ? root.strings.t("stage.apply.fork").arg(copy) : profile !== "" ? root.strings.t("stage.apply.to").arg(profile) : ""

  readonly property alias discardItem: slotDiscard
  readonly property alias applyItem: slotApply
  readonly property alias discardButton: discardButton
  readonly property alias applyButton: applyButton

  implicitHeight: inPage ? slot.height : shown ? card.implicitHeight : 0
  visible: inPage || shown || card.opacity > 0
  clip: !inPage

  Behavior on implicitHeight {
    enabled: !bar.inPage
    NumberAnimation { duration: Commons.Style.duration(180); easing.type: Easing.OutCubic }
  }

  // ---- above the page ----
  //   ● 2 changes to fast: PPT fast 130 W · PPT slow 120 W
  //     [ Discard ]   [ Apply to "fast" ]  enter
  // "to fast" only when the edits are staged on a profile that is not the
  // one running (OC-6: they stay where they were made).
  Column {
    id: card
    visible: !bar.inPage && bar.shown
    width: parent.width
    spacing: Commons.Style.spacing.xs

    Row {
      width: parent.width
      spacing: Commons.Style.spacing.md
      Mark { id: stagedMark; tone: "note"; color: Phos.phosphor }
      Txt {
        objectName: "ocStageText"
        width: parent.width - stagedMark.width - parent.spacing
        wrapMode: Text.Wrap
        maximumLineCount: 2
        text: bar.target !== ""
          ? bar.root.strings.tn("stage.changes.to", bar.count).arg(bar.count).arg(bar.summary).arg(bar.target)
          : bar.root.strings.tn("stage.changes", bar.count).arg(bar.count).arg(bar.summary)
      }
    }
    Row {
      x: Commons.Style.spacing.md + stagedMark.width
      spacing: Commons.Style.spacing.xl
      ActionButton {
        id: discardButton
        text: bar.root.strings.t("stage.discard")
        key: ""
        focused: bar.cursorOn === "discard"
        onClicked: bar.discard()
      }
      ActionButton {
        id: applyButton
        text: bar.applyText
        key: bar.cursorOn === "apply" ? "enter" : ""
        focused: bar.cursorOn === "apply"
        onClicked: bar.apply()
      }
    }
  }

  // ---- the page's bottom slot ----
  Rectangle {
    id: slot
    visible: bar.inPage
    readonly property bool staging: bar.count > 0
    width: parent.width
    // At rest one line's room whether or not there is text, so the page
    // above never moves when an edit's line comes or goes.
    height: staging ? Math.max(Commons.Style.space(54), slotText.implicitHeight + Commons.Style.space(16)) : Commons.Style.space(20)
    color: "transparent"
    border.width: staging ? 1 : 0
    border.color: Phos.phosphor

    // At rest: the page's own last live edit, plain dim text, no box.
    Text {
      visible: !slot.staging
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: bar.restText
      color: bar.root.dim
      font.family: bar.root.sansFamily
      font.pixelSize: bar.root.typeSmall
    }

    Column {
      id: slotText
      visible: slot.staging
      anchors.left: parent.left
      anchors.right: slotButtons.left
      anchors.leftMargin: Commons.Style.space(12)
      anchors.rightMargin: Commons.Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Commons.Style.space(3)
      Text {
        id: whatText
        width: parent.width
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: bar.view ? bar.view.what : ""
        color: bar.fg
        font.family: bar.fontFamily
        font.pixelSize: bar.root.typeBody
        HoverHandler { id: whatHover }
        LazyTip {
          shown: whatHover.hovered && whatText.truncated
          delay: 400
          text: bar.view ? bar.view.items.join("\n") : ""
          maxWidth: Commons.Style.space(320)
        }
      }
      Text {
        width: parent.width
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: bar.view ? bar.view.does : ""
        color: bar.root.dim
        font.family: bar.root.sansFamily
        font.pixelSize: bar.root.typeSmall
      }
    }

    Row {
      id: slotButtons
      visible: slot.staging
      anchors.right: parent.right
      anchors.rightMargin: Commons.Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Commons.Style.space(6)
      TuneButton {
        id: slotDiscard
        visible: slot.staging
        function keyActivate() { bar.discard() }
        hasCursor: bar.cursorOn === "discard"
        primary: false
        text: bar.root.strings.t("stage.discard")
        foreground: bar.fg
        accent: bar.accent
        onClicked: bar.discard()
      }
      TuneButton {
        id: slotApply
        visible: slot.staging
        function keyActivate() { bar.apply() }
        hasCursor: bar.cursorOn === "apply"
        text: bar.target !== "" ? bar.applyText : bar.root.strings.t("stage.apply")
        tooltipText: bar.applyTip
        foreground: bar.fg
        accent: bar.accent
        onClicked: bar.apply()
      }
    }
  }
}
