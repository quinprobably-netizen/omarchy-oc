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
// The column: the figure right-aligned in the page's `figureColumn` (its
// widest figure, so units line up down the page), the unit and tail after
// it; its `readoutWidth` is the whole column, the track ends `readoutGap`
// before it. `figureNeed` and `restNeed` are this row's own widths (the figure at
// either end of the range; the unit and the longer of the tail and
// `reserveTail`, the tail an edit would bring, "(stock 5273)"): the page
// sizes every row's column to the widest so tracks end together and never
// move when a value leaves stock.
//
// At stock the fill and knob are neutral (a data mark); a value off stock
// (`ro.changed`) draws them and the figure in accent, the tail saying what
// stock is; clicking that tail (`reset()`, offered while `resetText` is
// set and there is a value of one's own: Model.sliderNote) hands the row
// back to stock. `staged` (waits for Apply) rings the knob and puts
// `stagedText` under the track in accent; a drag past `stagedFrom` does
// the same before the release stages it. Otherwise `note` sits there, dim
// ("above 150 W needs Apply").
//
//   host            required: the page (root, strings, focused; its type
//                   `small` and `noteSize`; the value column's widths)
//   value           the limit in force (null: left to firmware; the knob
//                   sits on the stock tick)
//   ro              required: the readout {figure, unit, tail, kind,
//                   changed} (Model.rowReadout, lib/gpu.js readout):
//                   "4800" "MHz" "(stock 5273)" "was"
//   failed          its last write failed: the tail says so
//   tail, tailKind  the readout's unless the page has another; tailKind
//                   "held" / "fail" draws the tail urgent
//   disabledReason  non-empty dims the control, refuses input and shows
//                   the reason as a tooltip
//
// `moved(v)` fires on every drag step and wheel notch, already snapped to
// `step` and clamped to from..to. The caller owns the value; while a drag
// is in progress the knob follows the pointer regardless. The page's
// keyboard cursor rings the track; Left/Right then move one `step` through
// `moved` (`keyStep`). The range ends show under the track while the row
// is hovered, focused or dragged.
Item {
  id: slider

  required property var host
  property string label: ""
  property var value: null
  property var stock: null
  property real from: 0
  property real to: 100
  property real step: 1
  property string unit: ""
  required property var ro
  property bool failed: false
  property string tail: failed ? host.strings.t("cpu.limit.failed") : ro.tail
  property string tailKind: failed ? "fail" : ro.kind
  property string tailTip: ""
  property string disabledReason: ""
  readonly property color foreground: Phos.ink
  // The neutral fill: a data mark.
  readonly property color markColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.5)
  property string resetText: ""
  signal reset()
  property bool staged: false
  property string stagedText: "staged"
  property string note: ""
  readonly property bool hasCursor: host.focused === slider
  readonly property bool engaged: mouse.containsMouse || hasCursor || dragging
  readonly property string sansFamily: host.sans
  readonly property real labelSize: host.small
  readonly property real noteSize: host.noteSize
  readonly property real labelWidth: host.root.labelWidth
  readonly property real readoutGap: Commons.Style.space(14)
  property string reserveTail: ""
  // The page scrolls under the wheel: a plain notch over the track scrolls
  // it, and only Shift+wheel (or Ctrl+wheel) steps the value; a hover
  // tooltip says so.
  readonly property bool wheelScrolls: host.root.scrollable

  signal moved(real v)

  readonly property bool active: disabledReason === "" && enabled
  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property color dim2: Qt.rgba(dim.r, dim.g, dim.b, 0.78)
  property bool dragging: false
  property real liveValue: 0
  readonly property var shownValue: dragging ? liveValue : Model.num(value)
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
    if (v !== base) moved(v)
  }

  // Where the knob sits with no value of its own: the stock tick.
  readonly property real ghostValue: Model.num(stock) !== null ? Number(stock) : from
  property var stagedFrom: null
  readonly property bool stagingNow: dragging && Model.num(stagedFrom) !== null && Number(liveValue) > Number(stagedFrom) - (Number(stagedFrom) === from ? 1 : 0)
  readonly property bool stagedNow: staged || stagingNow
  // A drag shows the value it will set: off stock is accent at once.
  readonly property bool hot: stagedNow || (dragging
    ? Model.num(stock) === null || Math.abs(Number(shownValue) - Number(stock)) >= step / 2
    : ro.changed)
  readonly property color tone: tailKind === "held" ? Phos.fault : hot ? Phos.phosphor : foreground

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
    color: slider.dim
    font.family: slider.sansFamily
    font.pixelSize: slider.labelSize
  }

  Item {
    id: area
    x: slider.labelWidth
    width: Math.max(0, slider.width - slider.labelWidth - slider.host.readoutWidth - slider.readoutGap)
    height: slider.lineHeight

    CursorRing { visible: slider.hasCursor }

    Item {
      id: track
      x: slider.knobSize / 2
      width: Math.max(0, parent.width - slider.knobSize)
      y: slider.centreY - Commons.Style.space(1)
      height: Math.max(2, Commons.Style.space(2))

      Rectangle { anchors.fill: parent; color: Phos.track }
      Rectangle {
        height: parent.height
        width: parent.width * slider.frac(slider.hasValue ? slider.shownValue : slider.ghostValue)
        color: slider.tailKind === "held" ? Phos.fault : slider.hot ? Phos.phosphor : slider.markColor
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
        color: Phos.inkDim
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
        if (slider.wheelScrolls && !stepKey) { w.accepted = false; slider.host.root.wheelPassed(); return }
        var d = w.angleDelta.y !== 0 ? w.angleDelta.y : w.angleDelta.x
        notch = notch * d < 0 ? d : notch + d
        if (Math.abs(notch) < 120) return
        notch = 0
        slider.keyStep(d)
      }
    }
  }

  // The readout: figure (mono) · unit · tail, one baseline, right-aligned.
  FontMetrics { id: monoMetrics; font.family: slider.host.fontFamily; font.pixelSize: slider.host.root.typeBody; font.weight: Font.Medium }
  FontMetrics { id: sansMetrics; font.family: slider.sansFamily; font.pixelSize: slider.labelSize }
  readonly property string shownFigure: dragging && hasValue ? Model.fmt(shownValue, 0) : ro.figure
  readonly property real figureNeed: {
    void (monoMetrics.height)
    return Math.max(monoMetrics.advanceWidth(ro.figure), monoMetrics.advanceWidth(Model.fmt(from, 0)), monoMetrics.advanceWidth(Model.fmt(to, 0)))
  }
  readonly property real restNeed: {
    void (sansMetrics.height)
    var w = ro.unit !== "" ? readout.spacing + sansMetrics.advanceWidth(ro.unit) : 0
    var t = Math.max(sansMetrics.advanceWidth(tail), sansMetrics.advanceWidth(reserveTail))
    return w + (t > 0 ? readout.spacing + t : 0)
  }
  Row {
    id: readout
    x: slider.width - slider.host.readoutWidth
    y: slider.centreY - monoMetrics.height / 2
    spacing: Commons.Style.space(4)
    readonly property real ascent: monoMetrics.ascent
    Text {
      width: Math.max(slider.host.figureColumn, implicitWidth)
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: slider.shownFigure
      color: slider.tone
      font.family: slider.host.fontFamily
      font.pixelSize: slider.host.root.typeBody
      font.weight: Font.Medium
    }
    Text {
      y: readout.ascent - sansMetrics.ascent
      visible: slider.ro.unit !== ""
      textFormat: Text.PlainText
      text: slider.ro.unit
      color: slider.dim
      font.family: slider.sansFamily
      font.pixelSize: slider.labelSize
    }
    Text {
      id: tailText
      y: readout.ascent - sansMetrics.ascent
      visible: slider.tail !== "" && !slider.dragging
      textFormat: Text.PlainText
      text: slider.tail
      readonly property bool resets: slider.shows.reset && (slider.tailKind === "was" || slider.tailKind === "heldOwn")
      color: slider.tailKind === "held" || slider.tailKind === "fail" ? Phos.fault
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
    color: slider.stagedNow ? Phos.phosphor : slider.dim2
    font.family: slider.sansFamily
    font.pixelSize: slider.noteSize
  }

  // The range ends while engaged, under the track's ends (below the note
  // line when there is one), over whatever is under them.
  Repeater {
    model: slider.engaged ? [slider.from, slider.to] : []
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
    shown: why || (slider.wheelScrolls && mouse.containsMouse && !slider.dragging)
    delay: why ? 400 : 900
    text: slider.disabledReason !== "" ? slider.disabledReason : slider.host.strings.t("slider.wheel")
  }
}
