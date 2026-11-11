import QtQuick
import qs.Ui as Ui
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens

// An integer stepper: [label] [− value +] [clear] [hint]. The three middle
// parts sit in one strip drawn and sized like Segmented (the rest fill, a
// 2 px inset, cells as tall as a Segmented cell at the same `fontSize`),
// so a stepper and a pick-one strip on neighbouring rows read as the same
// kind of control. The step cells carry "−" / "+" drawn as equal bars;
// holding one repeats. The value's figures are in the mono and its unit in
// the sans ("98 °C": Tokens.parts), the unit dim.
//
// The caller owns the value: bind `value` and act on `changed(v)` (clamped
// to from..to) and `cleared()` (the clear button, shown when `clearText`
// is set and the value is not 0: a neutral ActionButton). `highlight` (an
// override, or a staged value) draws the figure bold in the accent, and 0
// ("±0", stock) is dimmed.
//
// `warn` draws the value in the urgent colour (over `highlight`) and
// `hint` is a dim caption after the strip: together they flag a value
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
  // `compact`: bodySmall figures and a narrower value, for several
  // steppers on one row. `valueWidth` sets the value column (the default
  // fits "100 °C" compact, "−30" otherwise).
  property bool compact: false
  property real valueWidth: compact ? Style.space(44) : Style.space(40)
  // The size of the value and the step glyphs; the strip's height follows
  // it as a Segmented strip's follows its fontSize (root.typeSmall beside
  // a Segmented on an A+B page).
  property real fontSize: compact ? Style.font.bodySmall : Style.font.body
  // The strip's height, when set (> 0): the panel's secondary control
  // height (Style.space(28) on the Safety page, as its pick-one strips
  // and buttons). 0: from `fontSize`, as a Segmented cell's.
  property real stripHeight: 0
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family
  // The words (label, unit, glyphs, the clear button, the hint) in a sans
  // of their own (root.sansFamily on an A+B page); the figures stay in the
  // mono.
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
  readonly property int pad: Style.space(2)
  readonly property var valueParts: Tokens.parts(valueText)

  HoverHandler { id: tipHover }
  Ui.PanelToolTip {
    visible: tipHover.hovered && stepper.tooltipText !== ""
    delay: 400
    text: stepper.tooltipText
    width: Math.min(implicitWidth, Style.space(320))
  }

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

  FontMetrics { id: glyphMetrics; font.family: stepper.sansFamily; font.pixelSize: stepper.fontSize }
  FontMetrics { id: monoMetrics; font.family: stepper.fontFamily; font.pixelSize: stepper.fontSize }

  // A cell of the strip: a Segmented cell's height, square-ish.
  component StepCell: Rectangle {
    id: cell
    property string glyph: ""
    property int delta: 0
    readonly property bool canStep: delta < 0 ? stepper.value > stepper.from : stepper.value < stepper.to
    height: stepper.stripHeight > 0 ? stepper.stripHeight - 2 * stepper.pad : Math.round(glyphMetrics.height) + Style.space(6)
    width: Math.max(height + Style.space(4), glyphMetrics.advanceWidth(glyph) + Style.space(16))
    radius: Style.cornerRadius > 0 ? Math.max(2, Style.cornerRadius - stepper.pad) : 0
    // On the strip's rest fill: the sum reads as the hover fill.
    color: area.containsMouse && canStep ? Qt.rgba(stepper.foreground.r, stepper.foreground.g, stepper.foreground.b, Tokens.HOVER_FILL - Tokens.REST_FILL)
      : Qt.rgba(stepper.foreground.r, stepper.foreground.g, stepper.foreground.b, 0)
    Behavior on color { ColorAnimation { duration: Style.duration(100) } }
    scale: area.pressed && canStep ? Tokens.PRESS_SCALE : 1
    Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

    // The glyph drawn, not typeset: the bar's mono draws "−" as a short
    // dash beside its "+", so both are bars of one length and weight
    // (the "+" adds the upright), centred in the cell. At the end of the
    // range the glyph sits back: nothing to step.
    Item {
      id: mark
      readonly property real len: Math.round(stepper.fontSize * 0.62)
      readonly property real thick: Math.max(1, Math.round(stepper.fontSize * 0.09))
      readonly property color tone: cell.canStep ? stepper.foreground : Qt.rgba(stepper.dim.r, stepper.dim.g, stepper.dim.b, 0.6)
      anchors.centerIn: parent
      width: len
      height: len
      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: mark.len
        height: mark.thick
        radius: height / 2
        color: mark.tone
      }
      Rectangle {
        visible: cell.delta > 0
        anchors.horizontalCenter: parent.horizontalCenter
        width: mark.thick
        height: mark.len
        radius: width / 2
        color: mark.tone
      }
    }

    MouseArea {
      id: area
      anchors.fill: parent
      enabled: stepper.enabled
      hoverEnabled: true
      cursorShape: cell.canStep ? Qt.PointingHandCursor : Qt.ArrowCursor
      onPressed: { stepper.stepBy(cell.delta); repeatDelay.restart() }
      onReleased: { repeatDelay.stop(); repeater.stop() }
      onCanceled: { repeatDelay.stop(); repeater.stop() }
    }
    Timer { id: repeatDelay; interval: 350; onTriggered: repeater.start() }
    Timer { id: repeater; interval: 70; repeat: true; onTriggered: stepper.stepBy(cell.delta) }
  }

  Row {
    id: row
    spacing: stepper.compact ? Style.space(4) : Style.space(8)

    Text {
      visible: stepper.label !== ""
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: stepper.label
      color: stepper.dim
      font.family: stepper.sansFamily
      font.pixelSize: Math.max(Style.font.bodySmall, stepper.wordSize)
    }

    // The strip: − value +.
    Rectangle {
      id: strip
      anchors.verticalCenter: parent.verticalCenter
      implicitWidth: stripRow.implicitWidth + 2 * stepper.pad
      implicitHeight: stripRow.implicitHeight + 2 * stepper.pad
      radius: Style.cornerRadius
      color: Qt.rgba(stepper.foreground.r, stepper.foreground.g, stepper.foreground.b, Tokens.REST_FILL)

      CursorRing { visible: stepper.hasCursor; baseRadius: strip.radius; foreground: stepper.foreground; accent: stepper.accent }

      Row {
        id: stripRow
        x: stepper.pad
        y: stepper.pad
        spacing: 0

        StepCell { glyph: "−"; delta: -1 }

        // "98 °C": the figure in the mono, the unit in the sans, on one
        // baseline, centred in the value column.
        Item {
          width: stepper.valueWidth
          height: parent.height
          Row {
            id: valueRow
            readonly property real ascent: Math.max(monoMetrics.ascent, glyphMetrics.ascent)
            anchors.centerIn: parent
            spacing: Style.space(3)
            Repeater {
              model: stepper.valueParts
              Text {
                required property var modelData
                readonly property bool figure: Tokens.partMono(modelData)
                y: valueRow.ascent - (figure ? monoMetrics.ascent : glyphMetrics.ascent)
                textFormat: Text.PlainText
                text: modelData.text
                // Stock ("±0") sits back like the core tiles do; a value
                // past the firmware's range is urgent whatever else it is.
                color: !figure ? stepper.dim
                  : stepper.warn ? stepper.urgent : stepper.highlight ? stepper.accent : stepper.value === 0 ? stepper.dim : stepper.foreground
                font.family: figure ? stepper.fontFamily : stepper.sansFamily
                font.pixelSize: stepper.fontSize
                font.bold: figure && (stepper.highlight || stepper.warn)
              }
            }
          }
        }

        StepCell { glyph: "+"; delta: 1 }
      }
    }

    // Hidden at 0: there is nothing to reset.
    ActionButton {
      visible: stepper.clearText !== "" && Number(stepper.value) !== 0
      anchors.verticalCenter: parent.verticalCenter
      primary: false
      height: strip.height
      text: stepper.clearText
      foreground: stepper.foreground
      accent: stepper.accent
      fontFamily: stepper.sansFamily
      fontSize: stepper.wordSize
      verticalPadding: 0
      enabled: stepper.enabled
      onClicked: stepper.cleared()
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
