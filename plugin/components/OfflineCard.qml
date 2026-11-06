import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons

// A daemon that is not there: an urgent-tinted card (the anatomy of the
// pending and stage bars) with the reason, the command that starts it on
// its own line with a small Copy button, and a dim retry line.
//
//   omarchy-ocd is not running (no daemon at /run/omarchy-oc/control.sock).
//   sudo systemctl enable --now omarchy-ocd                          [Copy]
//   retrying every 2 s · 4 attempts
//
// Panel.qml shows one above every page while the control socket is down
// (its Copy joins the top bars' keyboard ring as "copy"); the Fans page
// uses one for omarchy-fand.
Rectangle {
  id: card

  required property var root
  property string reason: ""
  property string command: ""
  property string retryText: ""
  property bool copyCursor: false

  readonly property color fg: root.fg
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily

  // The button says "Copied" for a moment after a copy.
  property bool copied: false
  Timer { id: copiedTimer; interval: 1500; onTriggered: card.copied = false }
  function copy() {
    if (command === "") return
    Quickshell.execDetached(["wl-copy", "--", command])
    copied = true
    copiedTimer.restart()
  }
  // As a page's focusable (lib/focus.js): Enter copies.
  function keyActivate() { copy() }

  implicitHeight: column.implicitHeight + Style.space(16)
  radius: Style.cornerRadius
  color: Qt.rgba(urgent.r, urgent.g, urgent.b, 0.14)
  border.width: 1
  border.color: Qt.rgba(urgent.r, urgent.g, urgent.b, 0.5)

  Column {
    id: column
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    anchors.margins: Style.space(8)
    spacing: Style.space(6)

    Text {
      width: parent.width
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: card.reason
      color: card.urgent
      font.family: card.fontFamily
      font.pixelSize: Style.font.bodySmall
    }

    // The command, in the mono font on a faint code well, and Copy.
    Row {
      visible: card.command !== ""
      width: parent.width
      spacing: Style.space(8)

      Rectangle {
        width: parent.width - copyButton.width - parent.spacing
        height: Math.max(commandText.implicitHeight + Style.space(6), copyButton.height)
        anchors.verticalCenter: parent.verticalCenter
        radius: Style.cornerRadius
        color: Qt.rgba(card.fg.r, card.fg.g, card.fg.b, 0.06)

        Text {
          id: commandText
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: Style.space(6)
          anchors.rightMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: card.command
          color: card.fg
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }
      }

      // Wide enough for either word, so "Copied" never moves anything.
      TextMetrics {
        id: copyMetrics
        font.family: card.fontFamily
        font.pixelSize: Style.font.caption
        text: card.root.strings.t("offline.copied").length > card.root.strings.t("offline.copy").length
          ? card.root.strings.t("offline.copied") : card.root.strings.t("offline.copy")
      }
      ActionButton {
        id: copyButton
        width: Math.max(implicitWidth, copyMetrics.advanceWidth + horizontalPadding * 2)
        anchors.verticalCenter: parent.verticalCenter
        primary: false
        hasCursor: card.copyCursor
        text: card.copied ? card.root.strings.t("offline.copied") : card.root.strings.t("offline.copy")
        tooltipText: card.root.strings.t("offline.copy.tip")
        foreground: card.fg
        accent: card.root.accent
        fontFamily: card.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(3)
        onClicked: card.copy()
      }
    }

    Text {
      visible: card.retryText !== ""
      width: parent.width
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: card.retryText
      color: card.root.dim
      font.family: card.fontFamily
      font.pixelSize: Style.font.caption
    }
  }
}
