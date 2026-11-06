import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/auto.js" as Auto
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens

// The page's one compact "pick a profile" control: a square-cornered pill
// showing the current choice. A click swaps the pick-one strip into its
// place; a pick, Esc, Enter or the pointer leaving puts the pill back.
// Keyboard (lib/focus.js): Enter opens and closes the strip, Left/Right
// step the choice whether it is open or not.
//
// `options` is Auto.profileOptions-shaped ({value, label[, warn]}); `live`
// is the real value. The caller acts on `picked(value)`; the choice just
// made shows at once until `live` agrees (the daemon echoes it up to ~1 s
// later) or 1.5 s pass.
Item {
  id: pick

  property var options: []
  property string live: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property string fontFamily: Style.font.family
  property bool hasCursor: false
  property bool warnMarks: false
  property real pressScale: Tokens.PRESS_SCALE

  signal picked(string value)

  property bool picking: false
  property string requested: ""
  readonly property string shown: requested !== "" ? requested : live
  readonly property bool keyEnabled: options.length > 0

  implicitWidth: picking ? strip.implicitWidth : pill.implicitWidth
  implicitHeight: Math.max(pill.implicitHeight, strip.implicitHeight)
  width: implicitWidth
  height: implicitHeight

  onLiveChanged: if (live === requested) requested = ""
  Timer { id: settle; interval: 1500; onTriggered: pick.requested = "" }

  function choose(v) {
    picking = false
    requested = v
    settle.restart()
    picked(v)
  }
  function keyActivate() { picking = !picking }
  function keyStep(dx) {
    var v = Focus.optionStep(Focus.optionValues(options), shown, dx)
    if (v !== null) choose(v)
  }
  HoverHandler { onHoveredChanged: if (!hovered) pick.picking = false }

  Rectangle {
    id: pill
    visible: !pick.picking
    anchors.verticalCenter: parent.verticalCenter
    implicitWidth: pillText.implicitWidth + Style.space(18)
    implicitHeight: pillText.implicitHeight + Style.space(6)
    radius: Style.cornerRadius
    color: area.containsMouse ? Qt.rgba(pick.accent.r, pick.accent.g, pick.accent.b, 0.4)
      : Qt.rgba(pick.accent.r, pick.accent.g, pick.accent.b, 0.25)
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    scale: area.pressed ? pick.pressScale : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
    CursorRing { visible: pick.hasCursor; baseRadius: pill.radius; foreground: pick.foreground; accent: pick.accent }
    Text {
      id: pillText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: Auto.optionLabel(pick.options, pick.shown)
      color: pick.foreground
      font.family: pick.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }
    MouseArea {
      id: area
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: pick.picking = true
    }
  }
  Segmented {
    id: strip
    visible: pick.picking
    anchors.verticalCenter: parent.verticalCenter
    hasCursor: pick.hasCursor
    options: pick.options
    value: pick.shown
    warnMarks: pick.warnMarks
    urgent: pick.urgent
    foreground: pick.foreground; accent: pick.accent; fontFamily: pick.fontFamily
    onChanged: function(v) { pick.choose(v) }
  }
}
