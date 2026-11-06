import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// "3 changes: PPT fast 65 W · Core 2 −15 · GPU power 190 W · Discard ·
// Apply": the staged risky edits, read from root.staged and named
// (Model.stagedSummary). The count leads so an elided line still says how
// much is staged. Collapses to nothing while there is nothing staged.
// Panel.qml wires apply() to root.applyStaged() and discard() to
// root.discardStaged().
Item {
  id: bar

  required property var root

  // Keyboard cursor from Panel.qml: "" or one of the button keys.
  property string cursorOn: ""
  // The slim copy Panel.qml pins over the viewport while this bar is
  // scrolled away: the count alone ("1 change"), less padding. It shows
  // only while `allowed`.
  property bool compact: false
  property bool allowed: true

  signal apply()
  signal discard()

  readonly property int count: Model.stagedCount(root.staged)
  readonly property string summary: Model.stagedSummary(root.staged)
  readonly property string profile: root.staged ? Model.plain(String(root.staged.profile || "")) : ""
  readonly property bool shown: count > 0 && allowed
  readonly property color fg: root.fg
  readonly property color accent: root.accent
  readonly property string fontFamily: root.fontFamily

  implicitHeight: shown ? card.implicitHeight : 0
  visible: shown || card.opacity > 0
  clip: true

  Behavior on implicitHeight { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

  Rectangle {
    id: card
    width: parent.width
    implicitHeight: row.implicitHeight + Style.space(bar.compact ? 8 : 14)
    radius: Style.cornerRadius
    color: Qt.rgba(bar.accent.r, bar.accent.g, bar.accent.b, 0.16)
    border.width: 1
    border.color: Qt.rgba(bar.accent.r, bar.accent.g, bar.accent.b, 0.5)
    opacity: bar.shown ? 1 : 0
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
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(3)
        onClicked: bar.discard()
      }
      ActionButton {
        id: applyButton
        hasCursor: bar.cursorOn === "apply"
        anchors.verticalCenter: parent.verticalCenter
        // On a built-in the edit forks into "custom": say so on the button.
        readonly property bool forks: Model.editNote(bar.root.status) !== ""
        text: forks ? bar.root.strings.t("stage.apply.custom") : bar.root.strings.t("stage.apply")
        tooltipText: forks ? bar.root.strings.t("stage.apply.fork") : bar.profile !== "" ? bar.root.strings.t("stage.apply.to").arg(bar.profile) : ""
        foreground: bar.fg
        accent: bar.accent
        fontFamily: bar.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(3)
        onClicked: bar.apply()
      }
    }
  }
}
