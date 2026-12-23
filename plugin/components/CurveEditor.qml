import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../lib/fans.js" as Fans
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// Temperature -> fan speed chart with draggable points (ported from the
// qqq.fans widget).
//
//   drag a point      move it (kept monotonic, same rules as omarchy-fand)
//   double-click      add a point
//   right-click       remove a point (keeps at least two)
//   hover the plot    a hairline and "72 °C → 48 %" at the pointer
//   keyboard          ←/→ select a point; Enter: move it ←/→ 1 °C, Enter
//                     again: 5 %, Enter again: back to selecting
//
// Edits are reported through `edited(points)`; the Fans page saves them as
// the active profile's own curve (a live edit: a built-in forks into
// Custom on the first edit), which the daemon runs through omarchy-fand.
//
// The live operating point is a small dim filled diamond where the dashed
// line meets the curve (over the handles, a shape no handle has), labelled
// beside it ("48 °C → 43 %", `liveParts`) below-right, where a curve that
// never falls leaves room (above-left when that leaves the plot:
// Fans.liveLabelPos). The curve line is a data mark, neutral (`dataColor`,
// fg); the handles are controls, accent-ringed circles. The
// ticks ("100%", "40°") and the readout follow the type rule: figures in
// the mono (`fontFamily`), units and words in the sans (`sansFamily`).
Item {
  id: root

  property var points: []
  // What the curve is evaluated at: omarchy-fand's smoothed (held)
  // temperature, marked with the dot and the dashed line.
  property real currentTemp: NaN
  // An optional x axis title drawn top-left in the plot ("GPU temperature
  // →"); the Fans page names the sensor in the card's heading instead.
  property string axisLabel: ""
  // Tick labels and the stop-zone word.
  property color labelColor: Qt.darker(foreground, 1.6)
  property string sansFamily: fontFamily
  // The handles' fill: the surface the chart sits on, so a hollow handle
  // hides the curve under it.
  property color handleFill: Phos.surface
  // The 0 % region is shaded up to `stopEnd` (°C; NaN for none) and
  // labelled with what 0 % does to the fan ("off" / "slowest").
  property real stopEnd: NaN
  property string stopLabel: ""
  property color foreground: Phos.ink
  // `accent` is the controls' (the handles' rings, the handle under the
  // cursor filled); the curve line is a data mark in `dataColor`, neutral.
  property color accent: Phos.phosphor
  property color dataColor: Qt.rgba(foreground.r, foreground.g, foreground.b, 0.82)
  // The live operating point's marker: dim, as the readout beside it.
  property color liveColor: labelColor
  // The live operating point's label: Segments parts ("48 °C → 43 %",
  // Fans.liveParts; [] for none) and its tooltip.
  property var liveParts: []
  property string liveTip: ""
  property string fontFamily: Commons.Style.font.family
  property bool editable: true

  // While dragging (and briefly after, until the daemon echoes the new
  // curve back) the chart shows the local draft instead of `points`. It is
  // a draft of one curve (`curveKey`, the page's tab key), dropped when the
  // page shows another.
  property var draft: null
  property string curveKey: ""
  onCurveKeyChanged: { dragIndex = -1; draft = null }
  property int dragIndex: -1
  property int hoverIndex: -1
  readonly property var shown: draft || points || []
  // The pointer over the plot between handles: a faint hairline there and
  // "72 °C → 48 %" (the curve read at that temperature) in the readout
  // slot, plain like the live readout. NaN when off the plot.
  property real probeTemp: NaN

  // ---- keyboard: the page's "Points" stop (lib/focus.js) ----
  // ←/→ select a point (ringed); Enter steps select → move °C (←/→ 1 °C)
  // → move % (←/→ 5 %) → select. The readout above the point says which
  // (`keyWords`, Fans.keyReadoutText). Nudges commit like a drag, through
  // `edited`.
  property bool hasCursor: false
  property int keyPoint: -1
  property string keyMode: "select"
  property var keyWords: ({})
  readonly property bool keyEnabled: editable && shown.length > 0
  function keyEnter() {
    keyMode = "select"
    keyPoint = Fans.nearestPoint(shown, currentTemp)
  }
  function keyActivate() {
    if (keyPoint < 0) keyPoint = Fans.nearestPoint(shown, currentTemp)
    keyMode = Fans.nextKeyMode(keyMode)
  }
  function keyStep(dx) {
    var n = shown.length
    if (n === 0) return
    if (keyPoint < 0 || keyPoint >= n) { keyPoint = Fans.nearestPoint(shown, currentTemp); return }
    if (keyMode === "select") { keyPoint = Math.max(0, Math.min(n - 1, keyPoint + (dx < 0 ? -1 : 1))); return }
    var d = dx < 0 ? -1 : 1
    var next = keyMode === "temp" ? Fans.nudgePoint(shown, keyPoint, d * Fans.KEY_STEP_C, 0) : Fans.nudgePoint(shown, keyPoint, 0, d * Fans.KEY_STEP_PCT)
    if (next === null) return
    draft = next
    draftTimeout.restart()
    edited(draft)
  }
  onHasCursorChanged: if (!hasCursor) { keyPoint = -1; keyMode = "select" }
  // Esc (the page's cancel()): out of a move and off the selected point,
  // the cursor staying on the editor. True when there was something to
  // leave; ←/→ then select the nearest point again.
  function keyCancel() {
    if (!hasCursor || (keyMode === "select" && keyPoint < 0)) return false
    keyMode = "select"
    keyPoint = -1
    return true
  }

  signal edited(var points)

  implicitHeight: Commons.Style.space(228)

  // Room for "100%" left of the plot, half of "100°" right of it, half a
  // handle above the 100 % line and the °C ticks below. A point's readout
  // floats over the plot (above its handle, below it at the top).
  readonly property real padL: Commons.Style.space(40)
  readonly property real padR: Commons.Style.space(16)
  readonly property real padT: Commons.Style.space(8)
  readonly property real padB: Commons.Style.space(22)
  readonly property real plotW: Math.max(1, width - padL - padR)
  readonly property real plotH: Math.max(1, height - padT - padB)
  readonly property real handle: Commons.Style.space(12)

  function xOf(t) { return padL + (t - Fans.T_MIN) / (Fans.T_MAX - Fans.T_MIN) * plotW }
  function yOf(p) { return padT + (1 - p / 100) * plotH }
  function tOf(x) { return Fans.T_MIN + (x - padL) / plotW * (Fans.T_MAX - Fans.T_MIN) }
  function pOf(y) { return (1 - (y - padT) / plotH) * 100 }

  function hit(mx, my) {
    var best = -1, bestD = handle * 1.6
    for (var i = 0; i < shown.length; i++) {
      var d = Math.hypot(xOf(shown[i][0]) - mx, yOf(shown[i][1]) - my)
      if (d < bestD) { best = i; bestD = d }
    }
    return best
  }

  onPointsChanged: {
    // The daemon echoed our edit back (or something else changed it):
    // drop the draft unless a drag is still in progress.
    if (dragIndex < 0 && draft && JSON.stringify(draft) === JSON.stringify(points)) draft = null
    canvas.requestPaint()
  }
  onShownChanged: canvas.requestPaint()
  onCurrentTempChanged: canvas.requestPaint()
  onAxisLabelChanged: canvas.requestPaint()
  onStopEndChanged: canvas.requestPaint()
  onStopLabelChanged: canvas.requestPaint()
  onForegroundChanged: canvas.requestPaint()
  onAccentChanged: canvas.requestPaint()
  onDataColorChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHeightChanged: canvas.requestPaint()
  onLabelColorChanged: canvas.requestPaint()
  onProbeTempChanged: canvas.requestPaint()

  // Never leave a stale draft on screen if the daemon rejected the edit.
  Timer {
    id: draftTimeout
    interval: 4000
    onTriggered: if (root.dragIndex < 0) root.draft = null
  }

  Canvas {
    id: canvas
    anchors.fill: parent

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var fg = root.foreground, ac = root.dataColor
      var pts = root.shown
      var monoFont = Math.round(Commons.Style.font.bodySmall) + "px '" + root.fontFamily + "'"
      var sansFont = Math.round(Commons.Style.font.bodySmall) + "px '" + root.sansFamily + "'"
      ctx.font = monoFont

      // stop zone: where the curve commands 0 %, shaded under the grid
      var stopW = 0
      if (isFinite(root.stopEnd) && root.stopEnd > Fans.T_MIN) {
        stopW = root.xOf(Math.min(Fans.T_MAX, root.stopEnd)) - root.padL
        ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.05)
        ctx.fillRect(root.padL, root.padT, stopW, root.plotH)
      }

      // grid + axis labels ("100%", "40°"): a line every 20 °C and 25 %;
      // the figure in the mono, its unit in the sans right after it
      ctx.lineWidth = 1
      ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.09)
      ctx.fillStyle = root.labelColor
      ctx.textAlign = "left"
      ctx.textBaseline = "top"
      ctx.font = sansFont
      var degW = ctx.measureText("°").width
      var pctW = ctx.measureText("%").width
      for (var t = Fans.T_MIN; t <= Fans.T_MAX; t += 20) {
        var gx = Math.round(root.xOf(t)) + 0.5
        ctx.beginPath(); ctx.moveTo(gx, root.padT); ctx.lineTo(gx, root.padT + root.plotH); ctx.stroke()
        ctx.font = monoFont
        var tw = ctx.measureText(String(t)).width
        var tx = gx - (tw + degW) / 2
        var ty = root.padT + root.plotH + Commons.Style.space(6)
        ctx.fillText(String(t), tx, ty)
        ctx.font = sansFont
        ctx.fillText("°", tx + tw, ty)
      }
      ctx.textAlign = "right"
      ctx.textBaseline = "middle"
      for (var p = 0; p <= 100; p += 25) {
        var gy = Math.round(root.yOf(p)) + 0.5
        ctx.beginPath(); ctx.moveTo(root.padL, gy); ctx.lineTo(root.padL + root.plotW, gy); ctx.stroke()
        ctx.font = sansFont
        ctx.fillText("%", root.padL - Commons.Style.space(8), gy)
        ctx.font = monoFont
        ctx.fillText(String(p), root.padL - Commons.Style.space(8) - pctW, gy)
      }

      // words in the sans
      ctx.font = sansFont
      // axis title, top-left of the plot (curves start low, so it is free)
      if (root.axisLabel !== "") {
        ctx.textAlign = "left"
        ctx.textBaseline = "top"
        ctx.fillText(root.axisLabel + " →", root.padL + Commons.Style.space(4), root.padT + Commons.Style.space(3))
      }
      // what 0 % means, inside the stop zone when it has the room: at its
      // top, as the band's name (the live label takes the bottom of the
      // zone when the curve is read at 0 %, above-left of its dot)
      if (stopW > 0 && root.stopLabel !== "") {
        var sw = ctx.measureText(root.stopLabel).width
        if (sw + Commons.Style.space(8) <= stopW) {
          ctx.textAlign = "left"
          ctx.textBaseline = "top"
          ctx.fillText(root.stopLabel, root.padL + Commons.Style.space(4), root.padT + Commons.Style.space(4))
        }
      }
      if (!pts || pts.length === 0) return

      // curve, extended flat to both chart edges like the daemon evaluates
      // it: a line only (no fill under it; the stop zone is the one shade)
      ctx.beginPath()
      ctx.moveTo(root.xOf(Fans.T_MIN), root.yOf(Fans.interp(pts, Fans.T_MIN)))
      for (var i = 0; i < pts.length; i++) {
        if (pts[i][0] > Fans.T_MIN && pts[i][0] < Fans.T_MAX) ctx.lineTo(root.xOf(pts[i][0]), root.yOf(pts[i][1]))
      }
      ctx.lineTo(root.xOf(Fans.T_MAX), root.yOf(Fans.interp(pts, Fans.T_MAX)))
      ctx.lineWidth = Math.max(2, Commons.Style.space(2))
      ctx.strokeStyle = ac
      ctx.stroke()

      // the pointer's temperature: a faint solid hairline
      if (isFinite(root.probeTemp)) {
        var px = Math.round(root.xOf(root.probeTemp)) + 0.5
        ctx.lineWidth = 1
        ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.3)
        ctx.beginPath(); ctx.moveTo(px, root.padT); ctx.lineTo(px, root.padT + root.plotH); ctx.stroke()
      }

      // live operating point: the held temperature, where the curve is
      // read; the dashed line here, the dot over the handles (liveDot)
      if (isFinite(root.currentTemp)) {
        var cx = root.xOf(Math.max(Fans.T_MIN, Math.min(Fans.T_MAX, root.currentTemp)))
        ctx.setLineDash([3, 3])
        ctx.lineWidth = 1
        ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.45)
        ctx.beginPath(); ctx.moveTo(cx, root.padT); ctx.lineTo(cx, root.padT + root.plotH); ctx.stroke()
        ctx.setLineDash([])
      }
    }
  }

  Repeater {
    model: root.shown.length
    Rectangle {
      id: handleDot
      required property int index
      readonly property var pt: root.shown[index] || [0, 0]
      // The keyboard's point: ringed while selected, filled while moving.
      readonly property bool keyed: root.hasCursor && index === root.keyPoint
      readonly property bool hot: index === root.dragIndex || index === root.hoverIndex || (keyed && root.keyMode !== "select")
      x: root.xOf(Math.max(Fans.T_MIN, Math.min(Fans.T_MAX, pt[0]))) - width / 2
      y: root.yOf(pt[1]) - height / 2
      width: hot ? root.handle * 1.4 : root.handle
      height: width
      color: hot ? root.accent : root.handleFill
      border.width: Math.max(2, Commons.Style.space(2))
      border.color: root.accent
      visible: root.editable || hot

      Rectangle {
        visible: handleDot.keyed
        anchors.centerIn: parent
        width: root.handle * 2.2
        height: width
        color: "transparent"
        border.width: Math.max(2, Commons.Style.space(2))
        border.color: Commons.Style.focusBorderFor(root.foreground, root.accent)
      }
    }
  }

  // The live operating point: a small diamond (a 7 px square turned 45°,
  // smaller across than a handle) filled in the dim `liveColor`, on the
  // dashed line where it meets the curve. Clearly not a handle (those are accent-ringed circles), and
  // drawn over them (a later sibling) with a thin edge in the chart's
  // surface colour, so it stays readable when the curve is read right at
  // or next to a point. Under the readout, and it takes no input.
  Rectangle {
    id: liveDot
    readonly property real at: Math.max(Fans.T_MIN, Math.min(Fans.T_MAX, root.currentTemp))
    readonly property real cx: root.xOf(at)
    readonly property real cy: root.yOf(visible ? Fans.interp(root.shown, root.currentTemp) : 0)
    visible: isFinite(root.currentTemp) && root.shown.length > 0
    width: Commons.Style.space(7)
    height: width
    rotation: 45
    antialiasing: true
    x: cx - width / 2
    y: cy - height / 2
    color: root.liveColor
    border.width: Math.max(1, Commons.Style.space(1))
    border.color: root.handleFill
  }

  // "48 °C → 43 %" beside the live dot: the temperature the curve is read
  // at and the speed it sets there. Below-right of the dot, where the
  // curve never is (Fans.liveLabelPos); figures in the mono, units in the
  // sans, no box. Hidden while a point's readout is up, so one value
  // reads at a time.
  Item {
    id: liveLabel
    // Clear of a handle on a flat stretch beside the dot.
    readonly property real gap: root.handle / 2 + Commons.Style.space(2)
    readonly property var plot: ({ left: root.padL + Commons.Style.space(2), top: root.padT, right: root.padL + root.plotW - Commons.Style.space(2),
      bottom: root.padT + root.plotH - Commons.Style.space(2) })
    readonly property var pos: Fans.liveLabelPos(liveDot.cx, liveDot.cy, width, height, plot, gap)
    readonly property var typeRoot: ({ sansFamily: root.sansFamily, fontFamily: root.fontFamily, typeBody: Commons.Style.font.bodySmall,
      fg: root.foreground, dim: root.labelColor, dim2: root.labelColor, accent: root.accent, urgent: root.accent })
    visible: liveDot.visible && root.liveParts.length > 0 && !readout.visible
    width: liveText.implicitWidth
    height: liveText.implicitHeight
    x: pos.x
    y: pos.y
    Segments {
      id: liveText
      root: liveLabel.typeRoot
      size: Commons.Style.font.bodySmall
      parts: root.liveParts
    }
    HoverHandler { id: liveHover }
    LazyTip {
      shown: liveHover.hovered && root.liveTip !== ""
      delay: 400
      text: root.liveTip
      maxWidth: Commons.Style.space(320)
    }
  }

  // Value readout: the point under the pointer, being dragged or held by
  // the keyboard, boxed like a tooltip above its handle (below it when
  // the point is too high for that); the pointer between handles reads
  // the curve at its temperature ("72 °C → 48 %") the same way. The live
  // operating point's figures are the page's (the card's heading).
  Rectangle {
    id: readout
    readonly property bool keyed: root.dragIndex < 0 && root.hoverIndex < 0 && root.hasCursor && root.keyPoint >= 0
    readonly property int idx: root.dragIndex >= 0 ? root.dragIndex : root.hoverIndex >= 0 ? root.hoverIndex : keyed ? root.keyPoint : -1
    readonly property var pt: idx >= 0 ? root.shown[idx] : null
    readonly property bool has: pt !== null && pt !== undefined
    // The pointer between handles: the curve at its temperature.
    readonly property bool probe: !has && isFinite(root.probeTemp) && root.shown.length > 0
    readonly property real at: has ? pt[0] : probe ? root.probeTemp : 0
    readonly property real atP: has ? pt[1] : probe ? Fans.interp(root.shown, root.probeTemp) : 0
    readonly property real above: root.yOf(atP) - height - root.handle
    // What Segments reads off the panel root: the two families, in the
    // tooltip's one text colour.
    readonly property var typeRoot: ({ sansFamily: root.sansFamily, fontFamily: root.fontFamily, typeBody: Commons.Style.font.bodySmall,
      fg: Phos.ink, dim: Phos.ink, dim2: Phos.ink,
      accent: root.accent, urgent: root.accent })
    visible: has || probe
    color: Phos.surface
    border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
    border.width: 1
    width: readoutText.implicitWidth + Commons.Style.space(10)
    height: readoutText.implicitHeight + Commons.Style.space(4)
    x: Math.min(root.width - width, Math.max(0, root.xOf(at) - width / 2))
    y: above >= 0 ? above : root.yOf(atP) + root.handle

    // "72 °C → 48 %": figures mono, units and key words sans.
    Segments {
      id: readoutText
      anchors.centerIn: parent
      root: readout.typeRoot
      size: Commons.Style.font.bodySmall
      wordColor: Phos.ink
      numberColor: Phos.ink
      hintColor: Phos.ink
      parts: Tokens.parts(readout.has && readout.keyed ? Fans.keyReadoutText(readout.at, readout.atP, root.keyMode, root.keyWords)
        : Fans.readoutText(readout.at, readout.atP))
    }
  }

  MouseArea {
    anchors.fill: parent
    enabled: root.editable
    hoverEnabled: true
    // A page that scrolls would take a point's drag for a flick.
    preventStealing: root.dragIndex >= 0
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    cursorShape: root.dragIndex >= 0 ? Qt.ClosedHandCursor : (root.hoverIndex >= 0 ? Qt.OpenHandCursor : Qt.CrossCursor)

    onPressed: function(mouse) {
      var idx = root.hit(mouse.x, mouse.y)
      if (mouse.button === Qt.RightButton) {
        if (idx >= 0 && root.shown.length > 2) {
          root.draft = Fans.removePoint(root.shown, idx)
          root.hoverIndex = -1
          draftTimeout.restart()
          root.edited(root.draft)
        }
        return
      }
      if (idx >= 0) {
        root.dragIndex = idx
        root.probeTemp = NaN
        root.draft = Fans.clonePoints(root.shown)
      }
    }
    onPositionChanged: function(mouse) {
      if (root.dragIndex >= 0) {
        root.draft = Fans.movePoint(root.draft, root.dragIndex, root.tOf(mouse.x), root.pOf(mouse.y))
        root.probeTemp = NaN
      } else {
        root.hoverIndex = root.hit(mouse.x, mouse.y)
        var inPlot = mouse.x >= root.padL && mouse.x <= root.padL + root.plotW && mouse.y >= root.padT && mouse.y <= root.padT + root.plotH
        root.probeTemp = root.hoverIndex < 0 && inPlot ? Math.round(root.tOf(mouse.x)) : NaN
      }
    }
    onReleased: function(mouse) {
      if (root.dragIndex < 0) return
      var changed = JSON.stringify(root.draft) !== JSON.stringify(root.points)
      root.dragIndex = -1
      if (changed) {
        draftTimeout.restart()
        root.edited(root.draft)
      } else {
        root.draft = null
      }
    }
    onCanceled: { root.dragIndex = -1; root.draft = null }
    onDoubleClicked: function(mouse) {
      if (root.hit(mouse.x, mouse.y) >= 0 || root.shown.length >= 8) return
      var t = root.tOf(mouse.x)
      if (t < Fans.T_MIN || t > Fans.T_MAX) return
      root.draft = Fans.addPoint(root.shown, t, root.pOf(mouse.y))
      draftTimeout.restart()
      root.edited(root.draft)
    }
    onExited: {
      root.probeTemp = NaN
      if (root.dragIndex < 0) root.hoverIndex = -1
    }
  }
}
