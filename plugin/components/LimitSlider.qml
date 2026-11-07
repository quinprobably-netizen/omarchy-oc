import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens

// One limit: label, a track filled to the value with the stock value as a
// tick, and the value readout. Every row reads the same way: the fill
// runs to the value in force, or to stock when nothing is set; the knob
// is solid for a value and hollow (sitting on the stock tick) for a limit
// left to firmware, and a press or wheel then sets one. State never
// changes the track: set or stock is the knob and the readout's second
// line; staged is the accent (fill, readout) until Apply.
//
//   value           the limit in force (null: left to firmware, hollow knob)
//   stock           the tick (null hides it, and the hollow knob with it)
//   disabledReason  non-empty dims the control, refuses input and shows
//                   the reason as a tooltip
//
// `moved(v)` fires on every drag step and wheel notch, already snapped to
// `step` and clamped to from..to. The caller owns the value; while a drag
// is in progress the knob follows the pointer regardless.
//
// `hasCursor` rings it as the page's keyboard cursor; Left/Right then
// move one `step` through `moved` (`keyStep`), the knob following the keys
// at once like a drag until the caller's value catches up.
//
// Type (the A+B rule): the label and the notes in `sansFamily`, the
// readout's figures in `fontFamily` (the bar's mono) with their unit in
// the sans, dim ("88 W" → mono 88, sans W). Sizes: `labelSize` for the
// label and readout, `noteSize` for the notes and range ends.
Item {
  id: slider

  property string label: ""
  property var value: null
  property var stock: null
  property real from: 0
  property real to: 100
  property real step: 1
  property string unit: ""
  property string emptyText: "—"
  property string readout: ""
  property string disabledReason: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color stockColor: foreground
  // The filled part of the track is a data mark: neutral (`markColor`, the
  // foreground half strength), never a tint of the accent, which stays for
  // state (a staged value) and the knob ring follows it. `fillColor` is
  // kept for callers that still set it (pages pass root.dataColor) and is
  // not drawn.
  property color fillColor: markColor
  readonly property color markColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.5)
  // A small "reset" link on the readout's second line while a value is
  // set; reset() asks the caller to hand the limit back to stock.
  property string resetText: ""
  signal reset()
  // The shown value is staged (waits for Apply): the readout says so.
  property bool staged: false
  property string stagedText: "staged"
  // A dim second line under the readout ("88 W spec") when nothing is staged.
  property string note: ""
  // Range ends printed small under the track while the row is hovered,
  // focused or dragged, so a limit being moved has a scale to aim at; at
  // rest the row is label, track and readout only.
  property bool showRange: false
  readonly property bool engaged: mouse.containsMouse || hasCursor || dragging
  property string fontFamily: Style.font.family
  // Words (label, notes, units); the mono `fontFamily` keeps the figures.
  property string sansFamily: fontFamily
  property real labelSize: Style.font.bodySmall
  property real noteSize: Style.font.caption
  property real labelWidth: Style.space(96)
  property real readoutWidth: Style.space(70)
  property bool hasCursor: false
  // The page scrolls under the wheel (root.scrollable): a plain notch
  // over the track scrolls it, and only Shift+wheel (or Ctrl+wheel) steps
  // the value. `wheelHint` says so in a hover tooltip. Not scrolling,
  // every notch steps, as before.
  property bool wheelScrolls: false
  property string wheelHint: ""
  // A plain notch went on to the page (the panel uses it to say once,
  // in the open, that Shift+wheel adjusts a slider).
  signal wheelPassed()
  // A tooltip on the readout's dim second line ("5273 MHz is the driver's
  // maximum; AMD rates 5000"); "" for none.
  property string noteTip: ""
  readonly property bool noteHovered: noteHover.hovered

  signal moved(real v)

  readonly property bool active: disabledReason === "" && enabled
  readonly property color dim: Qt.darker(foreground, 1.4)
  // The row's name: a softer foreground than a value, brighter than a note.
  property color labelColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.78)
  // The fainter print (range ends): root.dim2 in Panel.qml.
  property color dim2: Qt.rgba(dim.r, dim.g, dim.b, 0.78)
  property bool dragging: false
  property real liveValue: 0
  // The last value a key sent: held key repeats step from it, not from a
  // `value` the daemon has not echoed yet. Dropped shortly after.
  property var keyValue: null
  readonly property var shownValue: dragging ? liveValue : keyValue !== null ? keyValue : Model.num(value)
  readonly property bool hasValue: shownValue !== null
  readonly property real range: Math.max(0.0001, to - from)
  readonly property real knobSize: Style.space(14)
  readonly property real trackHeight: Math.max(3, Style.space(4))

  function frac(v) {
    var n = Model.num(v)
    return n === null ? 0 : Math.max(0, Math.min(1, (n - from) / range))
  }

  function snap(raw) {
    var v = step > 0 ? Math.round(raw / step) * step : raw
    return Math.max(from, Math.min(to, v))
  }

  // A wheel notch or a key starts from the shown value, else the stock
  // tick, else the bottom of the range.
  function baseValue() {
    return hasValue ? Number(shownValue) : (Model.num(stock) !== null ? Number(stock) : from)
  }

  function keyStep(dx) {
    if (!active) return
    var base = baseValue()
    var v = snap(base + (dx < 0 ? -step : step))
    if (v === base) return
    keyValue = v
    keyHold.restart()
    moved(v)
  }

  Timer { id: keyHold; interval: 1500; onTriggered: slider.keyValue = null }

  // Where an unset limit's hollow knob sits, and how far the track fills
  // then: the stock tick, else the start of the track (no fill).
  readonly property real ghostValue: Model.num(stock) !== null ? Number(stock) : from
  // Values above this go to the stage, not live: the fill turns accent
  // during a drag as soon as the value passes it, and the readout's
  // second line says `stagedText`, so a staged edit shows before release.
  // null: nothing on this row stages.
  property var stagedFrom: null
  readonly property bool stagingNow: dragging && Model.num(stagedFrom) !== null && Number(liveValue) > Number(stagedFrom) - (Number(stagedFrom) === from ? 1 : 0)
  readonly property bool stagedNow: staged || stagingNow
  // Values above this (a spec or rated limit) tint the track's tail.
  property var warnFrom: null
  property color warnColor: Commons.Color.urgent
  // One centre line carries the label, the track and the main value; the
  // note and the range ends hang below it.
  readonly property real centreY: Math.max(knobSize / 2 + Style.space(2), Math.ceil(valueRow.height / 2) + Style.space(2))
  readonly property real rangeY: centreY + knobSize / 2 + Style.space(1)
  // The knob sits on the stock tick (within one step): no tick drawn.
  readonly property bool onStock: Model.num(stock) !== null && ghostOrShown !== null && Math.abs(Number(ghostOrShown) - Number(stock)) < step
  readonly property var ghostOrShown: hasValue ? shownValue : Model.num(stock)
  // The centre line, then whichever hangs lower: the readout's second line
  // or the range ends.
  implicitHeight: Math.max(centreY * 2, readoutText.y + readoutText.height,
    showRange ? rangeY + rangeMetrics.height : 0) + Style.space(2)
  FontMetrics { id: rangeMetrics; font.family: slider.sansFamily; font.pixelSize: slider.noteSize }
  opacity: active ? 1 : Tokens.DISABLED_OPACITY

  Text {
    id: labelText
    width: slider.labelWidth
    anchors.left: parent.left
    y: slider.centreY - height / 2
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: slider.label
    color: slider.labelColor
    font.family: slider.sansFamily
    font.pixelSize: slider.labelSize
  }

  Item {
    id: area
    anchors.left: labelText.right
    anchors.leftMargin: Style.space(8)
    anchors.right: valueRow.left
    anchors.rightMargin: Style.space(8)
    anchors.top: parent.top
    anchors.bottom: parent.bottom

    // The keyboard cursor rings the part ←/→ move: the track, not the
    // label and readout.
    CursorRing { visible: slider.hasCursor; foreground: slider.foreground; accent: slider.accent }

    Rectangle {
      id: track
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.leftMargin: slider.knobSize / 2
      anchors.rightMargin: slider.knobSize / 2
      y: slider.centreY - height / 2
      height: slider.trackHeight
      radius: height / 2
      color: Qt.rgba(slider.foreground.r, slider.foreground.g, slider.foreground.b, 0.1)

      // Past spec: the tail of the track beyond `warnFrom`. Hidden at rest
      // (nothing is wrong at stock), faint while hovering or dragging, and
      // urgent once the value is actually past it.
      Rectangle {
        readonly property bool past: slider.hasValue && Number(slider.shownValue) > Number(slider.warnFrom)
        visible: Model.num(slider.warnFrom) !== null && slider.frac(slider.warnFrom) < 1
        x: parent.width * slider.frac(slider.warnFrom)
        width: parent.width - x
        height: parent.height
        radius: parent.radius
        color: Qt.rgba(slider.warnColor.r, slider.warnColor.g, slider.warnColor.b, past ? 0.22 : slider.dragging || mouse.containsMouse ? Tokens.REST_FILL : 0)
      }

      // To the value in force, else to stock (the hollow knob's seat).
      Rectangle {
        id: fill
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        height: parent.height
        radius: parent.radius
        z: 0
        width: parent.width * slider.frac(slider.hasValue ? slider.shownValue : slider.ghostValue)
        color: slider.stagedNow ? slider.accent
          : Model.num(slider.warnFrom) !== null && slider.hasValue && Number(slider.shownValue) > Number(slider.warnFrom) ? slider.warnColor
          : slider.markColor
        Behavior on width {
          enabled: !slider.dragging
          NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
        }
      }

      // Stock / spec value: a short tick through the track (never knob-sized,
      // so an unset limit does not read as set). Z-order: track, fill,
      // tick, knob. Where the fill runs under it, a 1 px cut in the
      // surface colour either side keeps the tick reading above the fill.
      Rectangle {
        z: 1
        visible: stockTick.visible && slider.hasValue && slider.frac(slider.shownValue) > slider.frac(slider.stock)
        width: stockTick.width + 2
        height: parent.height
        anchors.verticalCenter: parent.verticalCenter
        x: stockTick.x - 1
        color: Commons.Color.popups.background
      }
      Rectangle {
        id: stockTick
        z: 2
        visible: Model.num(slider.stock) !== null && !slider.onStock
        width: Math.max(2, Style.space(2))
        height: slider.knobSize
        anchors.verticalCenter: parent.verticalCenter
        x: parent.width * slider.frac(slider.stock) - width / 2
        radius: width / 2
        color: slider.stockColor
      }
    }

    // Unset: a hollow knob on the stock/spec tick says "an input sitting
    // at stock"; it strengthens on hover. With no reference value there is
    // no knob at all (a knob at the track's end would claim a value).
    Rectangle {
      visible: !slider.hasValue && slider.active && (Model.num(slider.stock) !== null || mouse.containsMouse || slider.hasCursor)
      opacity: mouse.containsMouse || slider.hasCursor ? 1 : 0.7
      width: slider.knobSize
      height: slider.knobSize
      radius: width / 2
      anchors.verticalCenter: track.verticalCenter
      x: track.x + track.width * slider.frac(slider.ghostValue) - width / 2
      color: "transparent"
      border.width: Math.max(1, Style.space(1))
      border.color: Qt.rgba(slider.foreground.r, slider.foreground.g, slider.foreground.b, mouse.containsMouse ? 0.9 : 0.55)
    }

    Rectangle {
      id: knob
      visible: slider.hasValue
      width: slider.knobSize
      height: slider.knobSize
      radius: width / 2
      anchors.verticalCenter: track.verticalCenter
      x: track.x + track.width * slider.frac(slider.shownValue) - width / 2
      color: slider.foreground
      border.width: Math.max(2, Style.space(3))
      border.color: fill.color
      scale: mouse.containsMouse || slider.dragging ? 1.15 : 1
      Behavior on x {
        enabled: !slider.dragging
        NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
      }
      Behavior on scale { NumberAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
    }

    // Range ends, only while engaged.
    Text {
      visible: slider.showRange && slider.engaged
      anchors.left: track.left
      y: slider.rangeY
      textFormat: Text.PlainText
      text: Model.fmt(slider.from, 0) + slider.unit
      color: slider.dim2
      font.family: slider.sansFamily
      font.pixelSize: slider.noteSize
    }
    Text {
      visible: slider.showRange && slider.engaged
      anchors.right: track.right
      y: slider.rangeY
      textFormat: Text.PlainText
      text: Model.fmt(slider.to, 0) + slider.unit
      color: slider.dim2
      font.family: slider.sansFamily
      font.pixelSize: slider.noteSize
    }

    MouseArea {
      id: mouse
      anchors.fill: parent
      enabled: slider.active
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor

      function valueFromX(x) {
        if (track.width <= 0) return slider.from
        var f = Math.max(0, Math.min(1, (x - track.x) / track.width))
        return slider.snap(slider.from + f * slider.range)
      }

      // A press on an unset limit only picks up the knob at stock: nothing
      // is set (or staged) until the pointer actually moves, so a stray
      // click never stages a value.
      property bool fromUnset: false
      property real pressX: 0
      onPressed: function(m) {
        slider.keyValue = null
        fromUnset = Model.num(slider.value) === null
        pressX = m.x
        slider.dragging = true
        if (fromUnset) {
          slider.liveValue = slider.ghostValue
          return
        }
        slider.liveValue = valueFromX(m.x)
        slider.moved(slider.liveValue)
      }
      onPositionChanged: function(m) {
        if (!slider.dragging) return
        if (fromUnset && Math.abs(m.x - pressX) < Style.space(4)) return
        fromUnset = false
        var v = valueFromX(m.x)
        if (v === slider.liveValue) return
        slider.liveValue = v
        slider.moved(v)
      }
      onReleased: slider.dragging = false
      onCanceled: slider.dragging = false
      onWheel: function(w) {
        var stepKey = (w.modifiers & (Qt.ShiftModifier | Qt.ControlModifier)) !== 0
        // A plain notch on a scrolling page goes on to the Flickable.
        if (slider.wheelScrolls && !stepKey) { w.accepted = false; slider.wheelPassed(); return }
        // Shift+wheel may arrive as a horizontal delta.
        var d = w.angleDelta.y !== 0 ? w.angleDelta.y : w.angleDelta.x
        if (d === 0) return
        var base = slider.baseValue()
        var v = slider.snap(base + (d > 0 ? slider.step : -slider.step))
        if (v !== base) slider.moved(v)
      }
    }
  }

  // The main value on the centre line, figures mono and units sans
  // ("88" "W"); the note (and reset link) or the staged word hang
  // right-aligned below it.
  readonly property string valueString: slider.readout !== "" ? slider.readout
    : slider.hasValue ? Model.fmt(slider.shownValue, 0) + slider.unit
    : slider.emptyText
  // The figure in force: foreground, like any reading; only the bare
  // emptyText is dim. Staged goes accent.
  readonly property color valueColor: slider.stagedNow ? slider.accent : slider.hasValue || slider.readout !== "" ? slider.foreground : slider.dim
  readonly property var valueParts: Tokens.parts(valueString)
  FontMetrics { id: monoMetrics; font.family: slider.fontFamily; font.pixelSize: slider.labelSize; font.weight: Font.Medium }
  FontMetrics { id: sansMetrics; font.family: slider.sansFamily; font.pixelSize: slider.labelSize }
  Item {
    id: valueRow
    width: slider.readoutWidth
    height: Math.ceil(Math.max(monoMetrics.height, sansMetrics.height))
    anchors.right: parent.right
    y: slider.centreY - height / 2
    readonly property real ascent: Math.max(monoMetrics.ascent, sansMetrics.ascent)
    // The whole string as one item for code that reads the readout.
    readonly property string text: slider.valueString
    Row {
      id: valuePartsRow
      anchors.right: parent.right
      spacing: Math.max(2, Math.round(slider.labelSize * 0.3))
      Repeater {
        model: slider.valueParts
        Text {
          required property var modelData
          readonly property bool mono: Tokens.partMono(modelData)
          y: valueRow.ascent - (mono ? monoMetrics.ascent : sansMetrics.ascent)
          textFormat: Text.PlainText
          text: modelData.text
          color: mono || slider.stagedNow ? slider.valueColor : slider.dim
          font.family: mono ? slider.fontFamily : slider.sansFamily
          font.pixelSize: slider.labelSize
          font.weight: mono ? Font.Medium : Font.Normal
          font.bold: slider.stagedNow && mono
        }
      }
    }
  }

  Item {
    id: readoutText
    width: slider.readoutWidth
    anchors.right: parent.right
    y: valueRow.y + valueRow.height + Style.space(1)
    height: Math.max(noteRow.implicitHeight, stagedLabel.implicitHeight)

    // A dim note ("88 W spec", "43 W now") and, while a value is set, a
    // "reset" link after it. Shown from the slider's own state
    // (Model.sliderNote), never from noteText/resetLink.visible: a child's
    // `visible` is its effective visibility, false under a hidden parent,
    // so the row would stay hidden for good after one staged moment or a
    // build under a closed panel.
    readonly property var shows: Model.sliderNote(slider.stagedNow, slider.note, slider.resetText, slider.value, slider.active)
    Row {
      id: noteRow
      visible: readoutText.shows.row
      anchors.right: parent.right
      spacing: Style.space(6)
      Text {
        id: noteText
        visible: readoutText.shows.note
        textFormat: Text.PlainText
        text: slider.note
        color: slider.dim
        font.family: slider.sansFamily
        font.pixelSize: slider.noteSize
        HoverHandler { id: noteHover; enabled: slider.noteTip !== "" }
        ToolTip.visible: noteHover.hovered && slider.noteTip !== ""
        ToolTip.delay: 400
        ToolTip.text: slider.noteTip
      }
      Text {
        id: resetLink
        visible: readoutText.shows.reset
        textFormat: Text.PlainText
        text: slider.resetText
        color: resetMouse.containsMouse ? slider.foreground : slider.dim
        font.family: slider.sansFamily
        font.pixelSize: slider.noteSize
        font.underline: true
        MouseArea {
          id: resetMouse
          anchors.fill: parent
          anchors.margins: -Style.space(3)
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: slider.reset()
        }
      }
    }
    // The staged word ("staged"), from the moment a drag passes `stagedFrom`.
    Text {
      id: stagedLabel
      visible: slider.stagedNow
      width: parent.width
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: slider.stagedText
      color: slider.accent
      font.family: slider.sansFamily
      font.pixelSize: slider.noteSize
    }
  }

  // Hover over a disabled control (the track's area is off then).
  MouseArea {
    id: hover
    anchors.fill: parent
    enabled: slider.disabledReason !== ""
    hoverEnabled: true
    acceptedButtons: Qt.NoButton
  }

  // Why the control is off, or (on a scrolling page) how the wheel works.
  ToolTip {
    readonly property bool why: slider.disabledReason !== "" && hover.containsMouse
    visible: why || (slider.wheelScrolls && slider.wheelHint !== "" && mouse.containsMouse && !slider.dragging)
    delay: why ? 400 : 900
    contentItem: Text {
      textFormat: Text.PlainText
      text: slider.disabledReason !== "" ? slider.disabledReason : slider.wheelHint
      color: Commons.Color.tooltip.text
      font.family: slider.sansFamily
      font.pixelSize: Style.font.bodySmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }
}
