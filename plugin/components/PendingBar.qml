import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../Model.js" as Model

// "Keep "custom"? Reverts in 14 s · Keep · Revert": the Keep/Revert
// window, read from root.status.pending, under every page (the spec wants
// the countdown on the page and in the bar). Keep is the selected button:
// it is the answer the question expects. A window with nothing to revert
// (`confirming`) offers Keep alone. Collapses to nothing while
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
  // The pinned strip's question was clicked: bring the full bar back.
  signal reveal()

  readonly property var info: Model.pendingInfo(root.status)
  readonly property bool shown: info !== null && allowed
  readonly property var fraction: Model.pendingFraction(root.status)
  // Nothing to revert: the window only waits to confirm. Kept through the
  // fade-out, so Revert does not flash back as the bar closes.
  property bool confirming: false
  onInfoChanged: if (info) confirming = info.confirm
  Component.onCompleted: if (info) confirming = info.confirm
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

      // The question. On the pinned strip it is also a door back to the
      // full bar at the top of the page (a click scrolls there; "›" says
      // it goes somewhere), with the Tile hover fill behind it.
      Item {
        width: parent.width - keepButton.width - parent.spacing
          - (revertButton.visible ? revertButton.width + parent.spacing : 0)
        height: question.implicitHeight + (bar.compact ? Style.space(4) : 0)
        anchors.verticalCenter: parent.verticalCenter

        Rectangle {
          visible: bar.compact
          anchors.fill: parent
          anchors.leftMargin: -Style.space(4)
          radius: Style.cornerRadius
          color: doorMouse.containsMouse ? bar.root.hoverFill : "transparent"
          Behavior on color { ColorAnimation { duration: Style.duration(120) } }
        }
        Text {
          id: question
          anchors.left: parent.left
          anchors.right: doorChevron.visible ? doorChevron.left : parent.right
          anchors.rightMargin: doorChevron.visible ? Style.space(4) : 0
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
          textFormat: Text.PlainText
          // "Reverts in N s" only when Revert puts something back, else
          // what stays and when it confirms (Model.pendingLine).
          text: Model.pendingLine(bar.info, bar.compact, bar.root.strings.t)
          color: bar.fg
          font.family: bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
        Text {
          id: doorChevron
          visible: bar.compact
          anchors.right: parent.right
          anchors.rightMargin: Style.space(2)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "›"
          color: doorMouse.containsMouse ? bar.fg : bar.root.dim
          font.family: bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
        MouseArea {
          id: doorMouse
          enabled: bar.compact
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: bar.reveal()
        }
      }
      ActionButton {
        id: keepButton
        hasCursor: bar.cursorOn === "keep"
        anchors.verticalCenter: parent.verticalCenter
        text: bar.root.strings.t("pending.keep")
        foreground: bar.fg
        accent: bar.accent
        fontFamily: bar.fontFamily
        compact: true
        onClicked: bar.keep()
      }
      ActionButton {
        id: revertButton
        visible: !bar.confirming
        hasCursor: bar.cursorOn === "revert"
        anchors.verticalCenter: parent.verticalCenter
        primary: false
        text: bar.root.strings.t("pending.revert")
        foreground: bar.fg
        accent: bar.accent
        fontFamily: bar.fontFamily
        compact: true
        onClicked: bar.revert()
      }
    }

    // The time left as a 2 px rule along the bottom edge, shrinking to
    // the left as the window runs out (Model.pendingFraction); the pinned
    // compact strip keeps it too.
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
