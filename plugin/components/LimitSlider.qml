import QtQuick
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// One limit on one line: the label, a thin track with the stock value as a
// tick and the knob at the value, and the readout right of it, in a value
// column the track runs up to:
//
//   Max Zen 4   ━━━━━━━━━━━━━━━━━━━━━━●  5273 MHz firmware max
//   Max Zen 4   ━━━━━━━━━━━━━━━━━━●━━━|  4800 MHz (stock 5273)
//   PPT fast    ━━━━━━━━━━━━━━|━━━━●      100 W (spec 88)
//               needs Apply · holds until reboot
//
// The column: the figure right-aligned in `figureWidth` (the page's widest
// figure, so units line up down the page), the unit and tail after it;
// `readoutWidth` is the whole column, the track ends `readoutGap` before
// it. `figureNeed` and `restNeed` are this row's own widths (the figure at
// either end of the range; the unit and the longer of the tail and
// `reserveTail`, the tail an edit would bring, "(stock 5273)"): the page
// sizes every row's column to the widest so tracks end together and never
// move when a value leaves stock.
//
// At stock the fill and knob are neutral (a data mark); a value off stock
// (`changed`) draws them and the figure in accent, the tail saying what
// stock is; clicking that tail (`reset()`, offered while `resetText` is
// set and there is a value of one's own: Model.sliderNote) hands the row
// back to stock. `staged` (waits for Apply) rings the knob and puts
// `stagedText` under the track in accent; a drag past `stagedFrom` does
// the same before the release stages it. Otherwise `note` sits there, dim
// ("above 150 W needs Apply").
//
//   value           the limit in force (null: left to firmware; the knob
//                   sits on the stock tick)
//   figure, unitText, tail, tailKind   the readout (Model.rowReadout):
//                   "4800" "MHz" "(stock 5273)" "was"; tailKind "held" /
//                   "fail" draws the tail urgent
//   disabledReason  non-empty dims the control, refuses input and shows
//                   the reason as a tooltip
//
// `moved(v)` fires on every drag step and wheel notch, already snapped to
// `step` and clamped to from..to. The caller owns the value; while a drag
// is in progress the knob follows the pointer regardless. `hasCursor`
// rings the track as the page's keyboard cursor; Left/Right then move one
// `step` through `moved` (`keyStep`). The range ends show under the track
// while the row is hovered, focused or dragged (`showRange`).
Item {
  id: slider

  property string label: ""
  property var value: null
  property var stock: null
  property real from: 0
  property real to: 100
  property real step: 1
  property string unit: ""
  property string figure: ""
  property string unitText: unit.trim()
  property string tail: ""
  property string tailKind: "none"
  property string tailTip: ""
  property bool changed: false
  property string disabledReason: ""
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property color urgent: Phos.fault
  property color stockColor: Qt.darker(foreground, 1.4)
  property color lineColor: Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.LINE_ALPHA)
  // The neutral fill: a data mark.
  readonly property color markColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.5)
  property string resetText: ""
  signal reset()
  property bool staged: false
  property string stagedText: "staged"
  property string note: ""
  property bool showRange: false
  readonly property bool engaged: mouse.containsMouse || hasCursor || dragging
  property string fontFamily: Commons.Style.font.family
  property string sansFamily: fontFamily
  property real labelSize: Commons.Style.font.bodySmall
  property real valueSize: Commons.Style.font.subtitle
  property real noteSize: Commons.Style.font.caption
  property real labelWidth: Commons.Style.space(96)
  property real readoutWidth: Commons.Style.space(170)
  property real figureWidth: 0
  property real readoutGap: Commons.Style.space(14)
  property string reserveTail: ""
  property bool hasCursor: false
  // The page scrolls under the wheel (root.scrollable): a plain notch over
  // the track scrolls it, and only Shift+wheel (or Ctrl+wheel) steps the
  // value; `wheelHint` says so in a hover tooltip.
  property bool wheelScrolls: false
  property string wheelHint: ""
  signal wheelPassed()

  signal moved(real v)

  readonly property bool active: disabledReason === "" && enabled
  readonly property color dim: Qt.darker(foreground, 1.4)
  property color labelColor: dim
  property color dim2: Qt.rgba(dim.r, dim.g, dim.b, 0.78)
  property bool dragging: false
  property real liveValue: 0
  // The last value a key sent: held key repeats step from it, not from a
  // `value` the daemon has not echoed yet. Dropped shortly after.
  property var keyValue: null
  readonly property var shownValue: dragging ? liveValue : keyValue !== null ? keyValue : Model.num(value)
  readonly property bool hasValue: shownValue !== null
  readonly property real range: Math.max(0.0001, to - from)
  readonly property real knobSize: Commons.Style.space(12)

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

  // Where the knob sits with no value of its own: the stock tick.
  readonly property real ghostValue: Model.num(stock) !== null ? Number(stock) : from
  property var stagedFrom: null
  readonly property bool stagingNow: dragging && Model.num(stagedFrom) !== null && Number(liveValue) > Number(stagedFrom) - (Number(stagedFrom) === from ? 1 : 0)
  readonly property bool stagedNow: staged || stagingNow
  // A drag shows the value it will set: off stock is accent at once.
  readonly property bool hot: stagedNow || (dragging || keyValue !== null
    ? Model.num(stock) === null || Math.abs(Number(shownValue) - Number(stock)) >= step / 2
    : changed)
  readonly property color tone: tailKind === "held" ? urgent : hot ? accent : foreground

  // What hangs under the track, from the row's own state (never a child's
  // `visible`: that reads false under a hidden ancestor and would stick).
  readonly property var shows: Model.sliderNote(stagedNow, note, resetText, value, active)
  readonly property bool noteLine: stagedNow ? stagedText !== "" : shows.note
  readonly property real lineHeight: Commons.Style.space(24)
  readonly property real centreY: lineHeight / 2

  implicitHeight: lineHeight + (noteLine ? noteMetrics.height + Commons.Style.space(1) : 0)
  FontMetrics { id: noteMetrics; font.family: slider.sansFamily; font.pixelSize: slider.noteSize }
  opacity: active ? 1 : Tokens.DISABLED_OPACITY

  Text {
    id: labelText
    width: slider.labelWidth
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
    x: slider.labelWidth
    width: Math.max(0, slider.width - slider.labelWidth - slider.readoutWidth - slider.readoutGap)
    height: slider.lineHeight

    CursorRing { visible: slider.hasCursor }

    Item {
      id: track
      x: slider.knobSize / 2
      width: Math.max(0, parent.width - slider.knobSize)
      y: slider.centreY - Commons.Style.space(1)
      height: Math.max(2, Commons.Style.space(2))

      Rectangle { anchors.fill: parent; color: slider.lineColor }
      Rectangle {
        height: parent.height
        width: parent.width * slider.frac(slider.hasValue ? slider.shownValue : slider.ghostValue)
        color: slider.tailKind === "held" ? slider.urgent : slider.hot ? slider.accent : slider.markColor
        Behavior on width {
          enabled: !slider.dragging
          NumberAnimation { duration: Commons.Style.duration(140); easing.type: Easing.OutCubic }
        }
      }
      // The stock (or spec) value: a thin tick through the track.
      Rectangle {
        visible: Model.num(slider.stock) !== null
        x: Math.round(parent.width * slider.frac(slider.stock))
        y: parent.height / 2 - height / 2
        width: 1
        height: slider.knobSize
        color: slider.stockColor
      }
    }

    Rectangle {
      id: knob
      visible: slider.hasValue || Model.num(slider.stock) !== null
      width: slider.knobSize
      height: slider.knobSize
      x: track.x + track.width * slider.frac(slider.hasValue ? slider.shownValue : slider.ghostValue) - width / 2
      y: slider.centreY - height / 2
      color: slider.tone
      border.width: slider.stagedNow ? Math.max(2, Commons.Style.space(2)) : 0
      border.color: Phos.surface
      scale: mouse.containsMouse || slider.dragging ? 1.15 : 1
      Behavior on x {
        enabled: !slider.dragging
        NumberAnimation { duration: Commons.Style.duration(140); easing.type: Easing.OutCubic }
      }
      Behavior on scale { NumberAnimation { duration: Commons.Style.duration(110); easing.type: Easing.OutCubic } }
    }

    MouseArea {
      id: mouse
      anchors.fill: parent
      enabled: slider.active
      hoverEnabled: true
      // A page that scrolls would take a drag that drifts up or down for a
      // flick, and leave the value where it was then.
      preventStealing: true
      cursorShape: Qt.PointingHandCursor

      function valueFromX(x) {
        if (track.width <= 0) return slider.from
        var f = Math.max(0, Math.min(1, (x - track.x) / track.width))
        return slider.snap(slider.from + f * slider.range)
      }
      // A press on an unset limit only picks up the knob at stock: nothing
      // is set (or staged) until the pointer actually moves.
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
        if (fromUnset && Math.abs(m.x - pressX) < Commons.Style.space(4)) return
        fromUnset = false
        var v = valueFromX(m.x)
        if (v === slider.liveValue) return
        slider.liveValue = v
        slider.moved(v)
      }
      onReleased: slider.dragging = false
      onCanceled: slider.dragging = false
      // The part of a notch (120) turned so far: a touchpad and a fine wheel
      // send one in many small events. An event is one step at most.
      property real notch: 0
      onWheel: function(w) {
        var stepKey = (w.modifiers & (Qt.ShiftModifier | Qt.ControlModifier)) !== 0
        if (slider.wheelScrolls && !stepKey) { w.accepted = false; slider.wheelPassed(); return }
        var d = w.angleDelta.y !== 0 ? w.angleDelta.y : w.angleDelta.x
        notch = notch * d < 0 ? d : notch + d
        if (Math.abs(notch) < 120) return
        notch = 0
        var base = slider.baseValue()
        var v = slider.snap(base + (d > 0 ? slider.step : -slider.step))
        if (v !== base) slider.moved(v)
      }
    }
  }

  // The readout: figure (mono) · unit · tail, one baseline, right-aligned.
  FontMetrics { id: monoMetrics; font.family: slider.fontFamily; font.pixelSize: slider.valueSize; font.weight: Font.Medium }
  FontMetrics { id: sansMetrics; font.family: slider.sansFamily; font.pixelSize: slider.labelSize }
  readonly property string shownFigure: (dragging || keyValue !== null) && hasValue ? Model.fmt(shownValue, 0) : figure
  readonly property bool tailLive: !(dragging || keyValue !== null)
  readonly property real figureNeed: {
    void (monoMetrics.height)
    return Math.max(monoMetrics.advanceWidth(figure), monoMetrics.advanceWidth(Model.fmt(from, 0)), monoMetrics.advanceWidth(Model.fmt(to, 0)))
  }
  readonly property real restNeed: {
    void (sansMetrics.height)
    var w = unitText !== "" ? readout.spacing + sansMetrics.advanceWidth(unitText) : 0
    var t = Math.max(sansMetrics.advanceWidth(tail), sansMetrics.advanceWidth(reserveTail))
    return w + (t > 0 ? readout.spacing + t : 0)
  }
  Row {
    id: readout
    x: slider.width - slider.readoutWidth
    y: slider.centreY - monoMetrics.height / 2
    spacing: Commons.Style.space(4)
    readonly property real ascent: monoMetrics.ascent
    Text {
      width: slider.figureWidth > 0 ? Math.max(slider.figureWidth, implicitWidth) : implicitWidth
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: slider.shownFigure
      color: slider.tone
      font.family: slider.fontFamily
      font.pixelSize: slider.valueSize
      font.weight: Font.Medium
    }
    Text {
      y: readout.ascent - sansMetrics.ascent
      visible: slider.unitText !== ""
      textFormat: Text.PlainText
      text: slider.unitText
      color: slider.dim
      font.family: slider.sansFamily
      font.pixelSize: slider.labelSize
    }
    Text {
      id: tailText
      y: readout.ascent - sansMetrics.ascent
      visible: slider.tail !== "" && slider.tailLive
      textFormat: Text.PlainText
      text: slider.tail
      readonly property bool resets: slider.shows.reset && (slider.tailKind === "was" || slider.tailKind === "heldOwn")
      color: slider.tailKind === "held" || slider.tailKind === "fail" ? slider.urgent
        : slider.tailKind === "table" ? Phos.warn
        : resets && tailMouse.containsMouse ? slider.foreground : slider.dim2
      font.family: slider.sansFamily
      font.pixelSize: slider.labelSize
      font.underline: resets && tailMouse.containsMouse
      MouseArea {
        id: tailMouse
        anchors.fill: parent
        anchors.margins: -Commons.Style.space(3)
        hoverEnabled: true
        cursorShape: tailText.resets ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: if (tailText.resets) slider.reset()
      }
      LazyTip {
        shown: tailMouse.containsMouse && (tailText.resets ? slider.resetText !== "" : slider.tailTip !== "")
        delay: 400
        text: tailText.resets ? slider.resetText : slider.tailTip
        maxWidth: Commons.Style.space(320)
      }
    }
  }
  // Under the track: the staged word in accent, else the dim note.
  Text {
    visible: slider.noteLine
    x: slider.labelWidth + track.x
    y: slider.lineHeight - Commons.Style.space(3)
    textFormat: Text.PlainText
    text: slider.stagedNow ? slider.stagedText : slider.note
    color: slider.stagedNow ? slider.accent : slider.dim2
    font.family: slider.sansFamily
    font.pixelSize: slider.noteSize
  }

  // The range ends while engaged, under the track's ends (below the note
  // line when there is one), over whatever is under them.
  Repeater {
    model: slider.showRange && slider.engaged ? [slider.from, slider.to] : []
    Rectangle {
      required property var modelData
      required property int index
      x: index === 0 ? slider.labelWidth + track.x : slider.labelWidth + track.x + track.width - width
      y: slider.noteLine ? slider.lineHeight - Commons.Style.space(3) + noteMetrics.height : slider.centreY + slider.knobSize / 2
      z: 3
      width: rangeText.implicitWidth + Commons.Style.space(4)
      height: rangeText.implicitHeight
      color: Phos.surface
      Text {
        id: rangeText
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: Model.fmt(modelData, 0) + slider.unit
        color: slider.dim2
        font.family: slider.sansFamily
        font.pixelSize: slider.noteSize
      }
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
  LazyTip {
    readonly property bool why: slider.disabledReason !== "" && hover.containsMouse
    shown: why || (slider.wheelScrolls && slider.wheelHint !== "" && mouse.containsMouse && !slider.dragging)
    delay: why ? 400 : 900
    text: slider.disabledReason !== "" ? slider.disabledReason : slider.wheelHint
  }
}
