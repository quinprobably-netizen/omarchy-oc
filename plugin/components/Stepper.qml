import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens

// An integer stepper: [label] [−] value [+] [clear]. Holding a step button
// repeats. The caller owns the value: bind `value` and act on
// `changed(v)` (clamped to from..to) and `cleared()` (the clear button,
// shown when `clearText` is set). The value is body size; `highlight`
// (an override, or a staged value) draws it bold in the accent, and 0
// ("±0", stock) is dimmed.
//
// `warn` draws the value in the urgent colour (over `highlight`) and
// `hint` is a dim caption after the buttons: together they flag a value
// outside what the firmware offers ("beyond −30: outside the BIOS range").
//
// `hasCursor` rings it as the page's keyboard cursor; Left/Right then
// step −/+ (`keyStep`); Enter does nothing.
Item {
  id: stepper

  property string label: ""
  property int value: 0
  property int from: -50
  property int to: 30
  property string clearText: ""
  property string valueText: Model.fmtCo(value)
  property bool highlight: false
  property bool warn: false
  property string hint: ""
  property color urgent: Commons.Color.urgent
  // `compact`: smaller buttons, tighter spacing and a narrower value at
  // bodySmall, for several steppers on one row. `valueWidth` sets the
  // value column (the default fits "100 °C" compact, "−30" otherwise).
  property bool compact: false
  property real valueWidth: compact ? Style.space(44) : Style.space(40)
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  // The words (label, the clear button, the hint) in a sans of their own
  // (root.sansFamily on an A+B page); the value stays in the mono.
  property string sansFamily: fontFamily
  property real wordSize: Style.font.caption
  property bool hasCursor: false
  // A tooltip over the whole stepper, for a fact about the value that has
  // no room on the row ("The GPU trip is active; xe reports no throttle
  // point."). "" for none.
  property string tooltipText: ""

  signal changed(int v)
  signal cleared()

  readonly property color dim: Qt.darker(foreground, 1.4)

  HoverHandler { id: tipHover }
  Controls.ToolTip.visible: tipHover.hovered && tooltipText !== ""
  Controls.ToolTip.delay: 400
  Controls.ToolTip.text: tooltipText

  implicitWidth: row.implicitWidth
  implicitHeight: row.implicitHeight
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  function stepBy(d) {
    var v = Math.max(from, Math.min(to, value + d))
    if (v !== value) changed(v)
  }

  function keyStep(dx) { stepBy(dx) }
  // Enter does nothing on a stepper: ←/→ step it, and the reset button
  // is a mouse action, so a confirming Enter never wipes a value.
  function keyActivate() {}

  component StepButton: Rectangle {
    id: btn
    property string glyph: ""
    property int delta: 0
    width: stepper.compact ? Style.space(18) : Style.space(24)
    height: stepper.compact ? Style.space(20) : Style.space(22)
    radius: Style.cornerRadius
    color: Qt.rgba(stepper.foreground.r, stepper.foreground.g, stepper.foreground.b, Tokens.fillAlpha(area.containsMouse))
    Behavior on color { ColorAnimation { duration: Style.duration(100) } }
    scale: area.pressed ? Tokens.PRESS_SCALE : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: btn.glyph
      color: stepper.foreground
      font.family: stepper.fontFamily
      font.pixelSize: Style.font.body
      font.bold: true
    }

    MouseArea {
      id: area
      anchors.fill: parent
      enabled: stepper.enabled
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onPressed: { stepper.stepBy(btn.delta); repeatDelay.restart() }
      onReleased: { repeatDelay.stop(); repeater.stop() }
      onCanceled: { repeatDelay.stop(); repeater.stop() }
    }
    Timer { id: repeatDelay; interval: 350; onTriggered: repeater.start() }
    Timer { id: repeater; interval: 70; repeat: true; onTriggered: stepper.stepBy(btn.delta) }
  }

  CursorRing { visible: stepper.hasCursor; foreground: stepper.foreground; accent: stepper.accent }

  Row {
    id: row
    spacing: stepper.compact ? Style.space(4) : Style.space(6)

    Text {
      visible: stepper.label !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: stepper.label
      color: stepper.dim
      font.family: stepper.sansFamily
      font.pixelSize: Math.max(Style.font.bodySmall, stepper.wordSize)
    }

    StepButton { glyph: "−"; delta: -1; anchors.verticalCenter: parent.verticalCenter }

    Text {
      width: stepper.valueWidth
      anchors.verticalCenter: parent.verticalCenter
      horizontalAlignment: Text.AlignHCenter
      textFormat: Text.PlainText
      text: stepper.valueText
      // Stock ("±0") sits back like the core tiles do; a value past the
      // firmware's range is urgent whatever else it is.
      color: stepper.warn ? stepper.urgent : stepper.highlight ? stepper.accent : stepper.value === 0 ? stepper.dim : stepper.foreground
      font.family: stepper.fontFamily
      font.pixelSize: stepper.compact ? Style.font.bodySmall : Style.font.body
      font.bold: stepper.highlight || stepper.warn
    }

    StepButton { glyph: "+"; delta: 1; anchors.verticalCenter: parent.verticalCenter }

    Rectangle {
      // Hidden at 0: there is nothing to reset.
      visible: stepper.clearText !== "" && Number(stepper.value) !== 0
      anchors.verticalCenter: parent.verticalCenter
      width: clearLabel.implicitWidth + Style.space(14)
      height: Style.space(22)
      radius: Style.cornerRadius
      color: Qt.rgba(stepper.foreground.r, stepper.foreground.g, stepper.foreground.b, Tokens.fillAlpha(clearArea.containsMouse))
      Behavior on color { ColorAnimation { duration: Style.duration(100) } }
      scale: clearArea.pressed ? Tokens.PRESS_SCALE : 1
      Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

      Text {
        id: clearLabel
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: stepper.clearText
        color: stepper.dim
        font.family: stepper.sansFamily
        font.pixelSize: stepper.wordSize
      }
      MouseArea {
        id: clearArea
        anchors.fill: parent
        enabled: stepper.enabled
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: stepper.cleared()
      }
    }

    Text {
      visible: stepper.hint !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: stepper.hint
      color: stepper.dim
      font.family: stepper.sansFamily
      font.pixelSize: stepper.wordSize
    }
  }
}
