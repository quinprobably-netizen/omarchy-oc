import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/tokens.js" as Tokens

// One limit: label, a track with the stock value as a tick and the live
// draw as a strip underneath, and the value readout. With no value (left
// to firmware) there is no knob: just the track, the stock tick and the
// readout's emptyText; a press or wheel sets a value and the knob appears.
//
//   value           the limit in force (null: unknown, knob hidden)
//   stock           gold tick (null hides it)
//   use             green strip, in the slider's units (null hides it)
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
Item {
  id: slider

  property string label: ""
  property var value: null
  property var stock: null
  property var use: null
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
  property color useColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.5)
  // The filled part of the track: a data colour, not the state accent.
  property color fillColor: Qt.tint(foreground, Qt.rgba(accent.r, accent.g, accent.b, 0.55))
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
  // The fainter print (range ends, "via Apply"): root.dim2 in Panel.qml.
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

  readonly property bool hasUse: Model.num(use) !== null
  // Where an unset limit's hollow knob sits: on the stock tick, else the
  // start of the track.
  readonly property real ghostValue: Model.num(stock) !== null ? Number(stock) : from
  // Values above this go to the stage, not live: the fill turns accent
  // during a drag as soon as the value passes it, so a staged edit shows
  // before release. null: nothing on this row stages.
  property var stagedFrom: null
  // The caption under the label of a staging row ("via Apply", or "above
  // stock: Apply" where only part of the range stages). "" hides it.
  // The page passes it (i18n). `applyAlways`: shown at rest (a row that is
  // part live, part staged, like GPU PL1); otherwise only while the row is
  // hovered, focused or dragged, since its section hint already says it.
  property string applyText: ""
  property bool applyAlways: false
  readonly property bool stagingNow: dragging && Model.num(stagedFrom) !== null && Number(liveValue) > Number(stagedFrom) - (Number(stagedFrom) === from ? 1 : 0)
  // Values above this (a spec or rated limit) tint the track's tail.
  property var warnFrom: null
  property color warnColor: Commons.Color.urgent
  // Range ends sit under the live-use strip when there is one.
  readonly property real rangeY: Style.space(7) + Style.space(6) + (hasUse ? Style.space(11) : Style.space(5))
  implicitHeight: showRange ? (hasUse ? Style.space(40) : Style.space(34)) : Style.space(30)
  opacity: active ? 1 : Tokens.DISABLED_OPACITY

  Text {
    id: labelText
    width: slider.labelWidth
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: slider.label
    color: slider.dim
    font.family: slider.fontFamily
    font.pixelSize: Style.font.bodySmall
  }
  // Rows whose edits wait for Apply say so under the label, so the row is
  // known to stage before it is touched (the section hint says it too).
  Text {
    visible: slider.applyText !== "" && Model.num(slider.stagedFrom) !== null && (slider.applyAlways || slider.engaged)
    anchors.left: labelText.left
    anchors.top: labelText.bottom
    width: slider.labelWidth
    elide: Text.ElideRight
    textFormat: Text.PlainText
    text: slider.applyText
    color: slider.dim2
    font.family: slider.fontFamily
    font.pixelSize: Style.font.caption
  }

  Item {
    id: area
    anchors.left: labelText.right
    anchors.leftMargin: Style.space(8)
    anchors.right: readoutText.left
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
      y: Style.space(7)
      height: Style.space(6)
      radius: height / 2
      color: Qt.rgba(slider.foreground.r, slider.foreground.g, slider.foreground.b, slider.hasValue ? 0.1 : 0.06)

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

      Rectangle {
        id: fill
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        height: parent.height
        radius: parent.radius
        z: 0
        width: slider.hasValue ? parent.width * slider.frac(slider.shownValue) : 0
        color: slider.staged || slider.stagingNow ? slider.accent
          : Model.num(slider.warnFrom) !== null && slider.hasValue && Number(slider.shownValue) > Number(slider.warnFrom) ? slider.warnColor
          : slider.fillColor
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
        visible: Model.num(slider.stock) !== null
        width: Math.max(2, Style.space(2))
        height: parent.height + Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        x: parent.width * slider.frac(slider.stock) - width / 2
        radius: 1
        color: slider.stockColor
      }
    }

    // Unset: a faint hollow knob on the stock/spec tick says "an input
    // sitting at stock"; it strengthens on hover. With no reference value
    // there is no knob at all (a knob at the track's end would claim a value).
    Rectangle {
      visible: !slider.hasValue && slider.active && (Model.num(slider.stock) !== null || mouse.containsMouse || slider.hasCursor)
      opacity: mouse.containsMouse || slider.hasCursor ? 1 : 0.45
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
      border.width: Math.max(1, Style.space(2))
      border.color: Commons.Color.popups.background
      scale: mouse.containsMouse || slider.dragging ? 1.15 : 1
      Behavior on x {
        enabled: !slider.dragging
        NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
      }
      Behavior on scale { NumberAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic } }
    }

    // Live draw against the limit.
    Rectangle {
      id: useTrack
      visible: Model.num(slider.use) !== null
      anchors.left: track.left
      anchors.right: track.right
      y: track.y + track.height + Style.space(3)
      height: Style.space(4)
      radius: height / 2
      color: Qt.rgba(slider.foreground.r, slider.foreground.g, slider.foreground.b, Tokens.REST_FILL)

      Rectangle {
        anchors.left: parent.left
        height: parent.height
        radius: parent.radius
        width: parent.width * slider.frac(slider.use)
        color: slider.useColor
        Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
      }
    }

    // Range ends, only while engaged.
    Text {
      visible: slider.showRange && slider.engaged
      anchors.left: track.left
      y: slider.rangeY
      textFormat: Text.PlainText
      text: Model.fmt(slider.from, 0) + slider.unit
      color: slider.dim2
      font.family: slider.fontFamily
      font.pixelSize: Style.font.caption
    }
    Text {
      visible: slider.showRange && slider.engaged
      anchors.right: track.right
      y: slider.rangeY
      textFormat: Text.PlainText
      text: Model.fmt(slider.to, 0) + slider.unit
      color: slider.dim2
      font.family: slider.fontFamily
      font.pixelSize: Style.font.caption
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

  Column {
    id: readoutText
    width: slider.readoutWidth
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    spacing: 0

    Text {
      width: parent.width
      horizontalAlignment: Text.AlignRight
      elide: Text.ElideLeft
      textFormat: Text.PlainText
      text: slider.readout !== "" ? slider.readout
        : slider.hasValue ? Model.fmt(slider.shownValue, 0) + slider.unit
        : slider.emptyText
      // Line 1 is always the figure in force (a passed readout prints the
      // stock figure for an unset limit): foreground, like any reading;
      // only the bare emptyText is dim.
      color: slider.staged ? slider.accent : slider.hasValue || slider.readout !== "" ? slider.foreground : slider.dim
      font.family: slider.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: slider.staged
    }
    // Second line: a dim note ("88 W spec", "43 W now") and, while a value
    // is set, a "reset" link after it.
    Row {
      visible: !slider.staged && (noteText.visible || resetLink.visible)
      anchors.right: parent.right
      spacing: Style.space(6)
      Text {
        id: noteText
        visible: slider.note !== ""
        textFormat: Text.PlainText
        text: slider.note
        color: slider.dim
        font.family: slider.fontFamily
        font.pixelSize: Style.font.caption
        HoverHandler { id: noteHover; enabled: slider.noteTip !== "" }
        ToolTip.visible: noteHover.hovered && slider.noteTip !== ""
        ToolTip.delay: 400
        ToolTip.text: slider.noteTip
      }
      Text {
        id: resetLink
        visible: slider.resetText !== "" && Model.num(slider.value) !== null && slider.active
        textFormat: Text.PlainText
        text: slider.resetText
        color: resetMouse.containsMouse ? slider.foreground : slider.dim
        font.family: slider.fontFamily
        font.pixelSize: Style.font.caption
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
    Text {
      visible: slider.staged
      width: parent.width
      horizontalAlignment: Text.AlignRight
      textFormat: Text.PlainText
      text: slider.stagedText
      color: slider.accent
      font.family: slider.fontFamily
      font.pixelSize: Style.font.caption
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
      font.family: slider.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }
}
