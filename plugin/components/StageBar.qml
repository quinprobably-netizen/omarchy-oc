import QtQuick
import qs.Ui as Ui
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// The staged risky edits and their Apply, read from root.staged. Two
// places use it:
//
// Above the page (Panel.qml, `inPage: false`): "3 changes: PPT fast 65 W
// · Core 2 −15 · Discard · Apply", the count first so an elided line still
// says how much is staged; nothing while nothing is staged. Panel.qml also
// pins a slim copy (`compact`, the count alone) while the bar is scrolled
// away. On a page that carries the bar itself (Model.stageInPage: CPU,
// GPU) this one stands aside.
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
  property bool compact: false
  property bool allowed: true
  property bool inPage: false
  property string restText: ""
  property bool restUrgent: false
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
  readonly property bool shown: count > 0 && allowed && (inPage || !Model.stageInPage(root.page))
  readonly property color fg: root.fg
  readonly property color accent: root.accent
  readonly property string fontFamily: root.fontFamily
  // On a built-in the edit forks into Custom: the button says so.
  readonly property bool forks: Model.editNote(root.status) !== ""
  readonly property string applyText: forks ? root.strings.t("stage.apply.custom") : root.strings.t("stage.apply")
  readonly property string applyTip: forks ? root.strings.t("stage.apply.fork") : profile !== "" ? root.strings.t("stage.apply.to").arg(profile) : ""

  readonly property alias discardItem: slotDiscard
  readonly property alias applyItem: slotApply

  implicitHeight: inPage ? slot.height : shown ? card.implicitHeight : 0
  visible: inPage || shown || card.opacity > 0
  clip: !inPage

  Behavior on implicitHeight {
    enabled: !bar.inPage
    NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
  }

  // ---- above the page ----
  Rectangle {
    id: card
    visible: !bar.inPage
    width: parent.width
    implicitHeight: row.implicitHeight + Style.space(bar.compact ? 8 : 14)
    radius: Style.cornerRadius
    color: Qt.rgba(bar.accent.r, bar.accent.g, bar.accent.b, 0.16)
    border.width: 1
    border.color: Qt.rgba(bar.accent.r, bar.accent.g, bar.accent.b, 0.5)
    opacity: bar.shown && !bar.inPage ? 1 : 0
    scale: bar.shown ? 1 : 0.97
    transformOrigin: Item.Top

    Behavior on opacity { NumberAnimation { duration: Style.duration(bar.shown ? 180 : 120); easing.type: Easing.OutCubic } }
    Behavior on scale {
      NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }

    Row {
      id: row
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.margins: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)

      Text {
        width: parent.width - discardButton.width - applyButton.width - parent.spacing * 2
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: bar.compact ? bar.root.strings.tn("stage.count", bar.count).arg(bar.count)
          : bar.root.strings.tn("stage.changes", bar.count).arg(bar.count).arg(bar.summary)
        color: bar.fg
        font.family: bar.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      ActionButton {
        id: discardButton
        hasCursor: bar.cursorOn === "discard"
        anchors.verticalCenter: parent.verticalCenter
        primary: false
        text: bar.root.strings.t("stage.discard")
        foreground: bar.fg
        accent: bar.accent
        fontFamily: bar.fontFamily
        compact: true
        onClicked: bar.discard()
      }
      ActionButton {
        id: applyButton
        hasCursor: bar.cursorOn === "apply"
        anchors.verticalCenter: parent.verticalCenter
        text: bar.applyText
        tooltipText: bar.applyTip
        foreground: bar.fg
        accent: bar.accent
        fontFamily: bar.fontFamily
        compact: true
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
    height: staging ? Math.max(Style.space(54), slotText.implicitHeight + Style.space(16)) : Style.space(20)
    radius: Style.cornerRadius
    color: "transparent"
    border.width: staging ? 1 : 0
    border.color: bar.accent

    // At rest: the page's own last live edit, plain dim text, no box.
    Text {
      visible: !slot.staging
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: bar.restText
      color: bar.restUrgent ? bar.root.urgent : bar.root.dim
      font.family: bar.root.sansFamily
      font.pixelSize: bar.root.typeSmall
    }

    Column {
      id: slotText
      visible: slot.staging
      anchors.left: parent.left
      anchors.right: slotButtons.left
      anchors.leftMargin: Style.space(12)
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(3)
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
        Ui.PanelToolTip {
          visible: whatHover.hovered && whatText.truncated
          delay: 400
          text: bar.view ? bar.view.items.join("\n") : ""
          width: Math.min(implicitWidth, Style.space(320))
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
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)
      ActionButton {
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
      ActionButton {
        id: slotApply
        visible: slot.staging
        function keyActivate() { bar.apply() }
        hasCursor: bar.cursorOn === "apply"
        text: bar.root.strings.t("stage.apply")
        tooltipText: bar.applyTip
        foreground: bar.fg
        accent: bar.accent
        background: Commons.Color.popups.background
        onClicked: bar.apply()
      }
    }
  }
}
