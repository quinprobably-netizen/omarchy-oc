import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// "Keep "custom"? Reverts in 14 s · Keep · Revert": the Keep/Revert
// window, read from root.status.pending, under every page (the spec wants
// the countdown on the page and in the bar). Keep is the selected button:
// it is the answer the question expects. Collapses to nothing while
// nothing is pending. Panel.qml wires keep() to root.keep() and revert()
// to root.revert().
Item {
  id: bar

  required property var root

  // Keyboard cursor from Panel.qml: "" or one of the button keys.
  property string cursorOn: ""
  // The slim copy Panel.qml pins over the viewport while this bar is
  // scrolled away: a short question with the seconds left ("Keep
  // "custom"? 14 s"), less padding. It shows only while `allowed`.
  property bool compact: false
  property bool allowed: true

  signal keep()
  signal revert()

  readonly property var info: Model.pendingInfo(root.status)
  readonly property bool shown: info !== null && allowed
  readonly property var fraction: Model.pendingFraction(root.status)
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
    color: Qt.rgba(bar.accent.r, bar.accent.g, bar.accent.b, 0.14)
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
        width: parent.width - keepButton.width - revertButton.width - parent.spacing * 2
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: bar.info ? bar.root.strings.t(bar.compact ? "pending.short" : "pending.bar").arg(bar.info.label).arg(bar.info.remaining) : ""
        color: bar.fg
        font.family: bar.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      ActionButton {
        id: keepButton
        hasCursor: bar.cursorOn === "keep"
        anchors.verticalCenter: parent.verticalCenter
        text: bar.root.strings.t("pending.keep")
        foreground: bar.fg
        accent: bar.accent
        fontFamily: bar.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(3)
        onClicked: bar.keep()
      }
      ActionButton {
        id: revertButton
        hasCursor: bar.cursorOn === "revert"
        anchors.verticalCenter: parent.verticalCenter
        primary: false
        text: bar.root.strings.t("pending.revert")
        foreground: bar.fg
        accent: bar.accent
        fontFamily: bar.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(3)
        onClicked: bar.revert()
      }
    }

    // The time left as a 2 px rule along the bottom edge, shrinking to
    // the left as the window runs out (Model.pendingFraction).
    Rectangle {
      id: countdown
      visible: bar.fraction !== null
      anchors.left: parent.left
      anchors.bottom: parent.bottom
      anchors.leftMargin: card.border.width
      anchors.bottomMargin: card.border.width
      height: Math.max(2, Style.space(2))
      width: (parent.width - card.border.width * 2) * (bar.fraction === null ? 0 : bar.fraction)
      color: bar.accent
      // Each status (one a second) moves it on smoothly; a fresh window
      // starts full at once instead of growing from nothing.
      Behavior on width {
        enabled: countdown.visible && countdown.width > 0
        NumberAnimation { duration: 1000; easing.type: Easing.Linear }
      }
    }
  }
}
