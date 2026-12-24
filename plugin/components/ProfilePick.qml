import QtQuick
import qs.Commons as Commons
import "../lib/auto.js" as Auto
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// The Safety page's one compact "pick a profile" control: a pill showing
// the current choice and a chevron. A click swaps the pick-one strip into
// its place; a pick, Esc, Enter or the pointer leaving the row (`hovered`)
// puts the pill back.
// Keyboard (lib/focus.js): Enter opens and closes the strip, Left/Right
// step the choice whether it is open or not.
//
// `options` is Auto.profileOptions-shaped ({value, label[, warn]}); `live`
// is the real value. The caller acts on `picked(value)`; the choice just
// made shows at once until `live` agrees (the daemon echoes it up to ~1 s
// later) or 1.5 s pass. `fontFamily` / `fontSize` set the label (the sans
// and root.typeSmall on the A+B pages); `glyphFamily` the chevron's font
// (the bar's mono, a Nerd Font). Anchored by its right edge, the open
// strip grows leftwards.
Item {
  id: pick

  property var options: []
  // What the open strip lists, when it differs from the pill's `options`
  // (the same values): the boot picker's seven names without their
  // glyphs, so the strip fits the content column.
  property var stripOptions: options
  property string live: ""
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property color urgent: Phos.fault
  property string fontFamily: Commons.Style.font.family
  property real fontSize: Commons.Style.font.caption
  property string glyphFamily: Commons.Style.font.family
  property bool hasCursor: false
  // The pointer is on the pick's row. Not on the pick itself: the open strip
  // can take another place than the pill, away from the click that opened it.
  property bool hovered: false
  property bool warnMarks: false
  property real pressScale: Tokens.PRESS_SCALE
  // The pill's and the open strip's height when set (> 0): the panel's
  // secondary control height (Commons.Style.space(28) on the Safety page).
  property real stripHeight: 0
  // The most room the open strip may take (Segmented `maxWidth`).
  property real maxWidth: 0

  signal picked(string value)

  property bool picking: false
  property string requested: ""
  readonly property string shown: requested !== "" ? requested : live
  readonly property bool keyEnabled: options.length > 0
  readonly property color dim: Qt.darker(foreground, 1.4)

  readonly property alias closedWidth: pill.implicitWidth
  implicitWidth: picking ? strip.implicitWidth : closedWidth
  implicitHeight: picking ? strip.implicitHeight : pill.implicitHeight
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
  onHoveredChanged: if (!hovered) picking = false

  Rectangle {
    id: pill
    visible: !pick.picking
    anchors.verticalCenter: parent.verticalCenter
    implicitWidth: pillRow.implicitWidth + Commons.Style.space(20)
    implicitHeight: pick.stripHeight > 0 ? pick.stripHeight : pillRow.implicitHeight + Commons.Style.space(8)
    // The neutral button (TuneButton primary: false): an outline, the
    // hover fill under the pointer; accent is for the picked cell of the
    // open strip only.
    color: Qt.rgba(pick.foreground.r, pick.foreground.g, pick.foreground.b, area.containsMouse ? Tokens.HOVER_FILL : 0)
    border.width: 1
    border.color: Qt.rgba(pick.foreground.r, pick.foreground.g, pick.foreground.b, area.containsMouse ? 0.6 : 0.4)
    Behavior on color { ColorAnimation { duration: Commons.Style.duration(120) } }
    scale: area.pressed ? pick.pressScale : 1
    Behavior on scale { NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic } }
    CursorRing { visible: pick.hasCursor; foreground: pick.foreground; accent: pick.accent }
    // The choice, then a chevron: the pill says "click to pick".
    Row {
      id: pillRow
      anchors.centerIn: parent
      spacing: Commons.Style.space(6)
      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: Auto.optionLabel(pick.options, pick.shown)
        color: pick.foreground
        font.family: pick.fontFamily
        font.pixelSize: pick.fontSize
        font.weight: Font.Medium
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: "󰅀"
        color: pick.dim
        font.family: pick.glyphFamily
        font.pixelSize: Math.round(pick.fontSize * 0.9)
      }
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
    options: pick.stripOptions
    value: pick.shown
    warnMarks: pick.warnMarks
    urgent: pick.urgent
    stripHeight: pick.stripHeight
    maxWidth: pick.maxWidth
    foreground: pick.foreground; accent: pick.accent; fontFamily: pick.fontFamily; fontSize: pick.fontSize
    onChanged: function(v) { pick.choose(v) }
  }
}
