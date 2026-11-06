import QtQuick
import qs.Commons
import "../lib/fans.js" as Fans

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
// Edits are reported through `edited(points)`; the Fans page sends them to
// omarchy-fand through the daemon's `fans` proxy, and omarchy-fand forks the
// active profile into "custom" on the first edit.
Item {
  id: root

  property var points: []
  // What the curve is evaluated at: omarchy-fand's smoothed (held)
  // temperature. The readout names it "smoothed".
  property real currentTemp: NaN
  // The sensor's reading now, which the smoothed value trails: a fainter
  // dashed line labelled "now" at its top when the two are apart.
  property real liveTemp: NaN
  // What the x axis measures: the sensor driving this curve ("GPU °C").
  property string axisLabel: ""
  // What the y axis measures ("% of range": a share of the fan's
  // calibrated speed range, not PWM duty). Drawn at the top-left of the
  // readout band, over the "100 %" label, and hidden while the readout
  // box sits on it.
  property string yAxisLabel: ""
  // The 0 % region is shaded up to `stopEnd` (°C; NaN for none) and
  // labelled with what 0 % does to the fan ("off" / "slowest").
  property real stopEnd: NaN
  property string stopLabel: ""
  property color foreground: Color.foreground
  // `accent` is state (the handle under the cursor); the curve itself is a
  // data mark in `dataColor` (the panel's tinted accent).
  property color accent: Color.accent
  property color dataColor: accent
  property string fontFamily: Style.font.family
  property bool editable: true

  // While dragging (and briefly after, until the daemon echoes the new
  // curve back) the chart shows the local draft instead of `points`.
  property var draft: null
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

  implicitHeight: Style.space(192)

  // Room for "100 %" left of the plot, half of "100 °C" right of it, and a
  // band above it for the readout box, so the live "63 °C → 17 %" never
  // sits on the 100 % line or covers a handle.
  readonly property real padL: Style.space(38)
  readonly property real padR: Style.space(20)
  readonly property real padT: readout.height + Style.space(4)
  readonly property real padB: Style.space(20)
  readonly property real plotW: Math.max(1, width - padL - padR)
  readonly property real plotH: Math.max(1, height - padT - padB)
  readonly property real handle: Style.space(9)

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
  onLiveTempChanged: canvas.requestPaint()
  onAxisLabelChanged: canvas.requestPaint()
  onStopEndChanged: canvas.requestPaint()
  onStopLabelChanged: canvas.requestPaint()
  onForegroundChanged: canvas.requestPaint()
  onAccentChanged: canvas.requestPaint()
  onDataColorChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHeightChanged: canvas.requestPaint()
  onPadTChanged: canvas.requestPaint()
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
      ctx.font = Math.round(Style.font.caption) + "px '" + root.fontFamily + "'"

      // stop zone: where the curve commands 0 %, shaded under the grid
      var stopW = 0
      if (isFinite(root.stopEnd) && root.stopEnd > Fans.T_MIN) {
        stopW = root.xOf(Math.min(Fans.T_MAX, root.stopEnd)) - root.padL
        ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.05)
        ctx.fillRect(root.padL, root.padT, stopW, root.plotH)
      }

      // grid + axis labels
      ctx.lineWidth = 1
      ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.10)
      ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.55)
      ctx.textAlign = "center"
      ctx.textBaseline = "top"
      for (var t = Fans.T_MIN; t <= Fans.T_MAX; t += 10) {
        var gx = Math.round(root.xOf(t)) + 0.5
        ctx.beginPath(); ctx.moveTo(gx, root.padT); ctx.lineTo(gx, root.padT + root.plotH); ctx.stroke()
        if ((t - Fans.T_MIN) % 20 === 0) ctx.fillText(t + " °C", gx, root.padT + root.plotH + Style.space(4))
      }
      ctx.textAlign = "right"
      ctx.textBaseline = "middle"
      for (var p = 0; p <= 100; p += 25) {
        var gy = Math.round(root.yOf(p)) + 0.5
        ctx.beginPath(); ctx.moveTo(root.padL, gy); ctx.lineTo(root.padL + root.plotW, gy); ctx.stroke()
        ctx.fillText(p + " %", root.padL - Style.space(5), gy)
      }

      // axis title, top-left of the plot (curves start low, so it is free)
      if (root.axisLabel !== "") {
        ctx.textAlign = "left"
        ctx.textBaseline = "top"
        ctx.fillText(root.axisLabel + " →", root.padL + Style.space(4), root.padT + Style.space(3))
      }
      // what 0 % means, inside the stop zone when it has the room
      if (stopW > 0 && root.stopLabel !== "") {
        var sw = ctx.measureText(root.stopLabel).width
        if (sw + Style.space(8) <= stopW) {
          ctx.textAlign = "left"
          ctx.textBaseline = "bottom"
          ctx.fillText(root.stopLabel, root.padL + Style.space(4), root.yOf(0) - Style.space(8))
        }
      }
      if (!pts || pts.length === 0) return

      // curve, extended flat to both chart edges like the daemon evaluates it
      function trace() {
        ctx.moveTo(root.xOf(Fans.T_MIN), root.yOf(Fans.interp(pts, Fans.T_MIN)))
        for (var i = 0; i < pts.length; i++) {
          if (pts[i][0] > Fans.T_MIN && pts[i][0] < Fans.T_MAX) ctx.lineTo(root.xOf(pts[i][0]), root.yOf(pts[i][1]))
        }
        ctx.lineTo(root.xOf(Fans.T_MAX), root.yOf(Fans.interp(pts, Fans.T_MAX)))
      }
      ctx.beginPath()
      trace()
      ctx.lineTo(root.xOf(Fans.T_MAX), root.yOf(0))
      ctx.lineTo(root.xOf(Fans.T_MIN), root.yOf(0))
      ctx.closePath()
      ctx.fillStyle = Qt.rgba(ac.r, ac.g, ac.b, 0.14)
      ctx.fill()
      ctx.beginPath()
      trace()
      ctx.lineWidth = Math.max(2, Style.space(2))
      ctx.strokeStyle = ac
      ctx.stroke()

      // the sensor now: a fainter dashed line with "now" at its top, just
      // under the readout band (its foot is where the handles sit), only
      // when it sits apart from the smoothed temperature. It drops a line
      // when it would run into the axis title.
      if (isFinite(root.liveTemp) && (!isFinite(root.currentTemp) || Math.abs(root.liveTemp - root.currentTemp) >= 0.5)) {
        var lt = Math.max(Fans.T_MIN, Math.min(Fans.T_MAX, root.liveTemp))
        var lx = root.xOf(lt)
        var nowY = root.padT + Style.space(3)
        var nowHalf = ctx.measureText("now").width / 2
        if (root.axisLabel !== "") {
          var titleEnd = root.padL + Style.space(4) + ctx.measureText(root.axisLabel + " →").width + Style.space(4)
          if (lx - nowHalf < titleEnd) nowY += Style.font.caption + Style.space(4)
        }
        ctx.fillStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.45)
        ctx.textAlign = "center"
        ctx.textBaseline = "top"
        ctx.fillText("now", lx, nowY)
        // The line starts under its label.
        ctx.setLineDash([2, 4])
        ctx.lineWidth = 1
        ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.28)
        ctx.beginPath(); ctx.moveTo(lx, nowY + Style.font.caption + Style.space(3)); ctx.lineTo(lx, root.padT + root.plotH); ctx.stroke()
        ctx.setLineDash([])
      }

      // the pointer's temperature: a faint solid hairline
      if (isFinite(root.probeTemp)) {
        var px = Math.round(root.xOf(root.probeTemp)) + 0.5
        ctx.lineWidth = 1
        ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.3)
        ctx.beginPath(); ctx.moveTo(px, root.padT); ctx.lineTo(px, root.padT + root.plotH); ctx.stroke()
      }

      // live operating point: the held temperature, where the curve is read
      if (isFinite(root.currentTemp)) {
        var ct = Math.max(Fans.T_MIN, Math.min(Fans.T_MAX, root.currentTemp))
        var cx = root.xOf(ct), cy = root.yOf(Fans.interp(pts, root.currentTemp))
        ctx.setLineDash([3, 3])
        ctx.lineWidth = 1
        ctx.strokeStyle = Qt.rgba(fg.r, fg.g, fg.b, 0.5)
        ctx.beginPath(); ctx.moveTo(cx, root.padT); ctx.lineTo(cx, root.padT + root.plotH); ctx.stroke()
        ctx.setLineDash([])
        ctx.fillStyle = fg
        ctx.beginPath(); ctx.arc(cx, cy, Style.space(4), 0, Math.PI * 2); ctx.fill()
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
      radius: width / 2
      color: hot ? root.accent : Color.popups.background
      border.width: Math.max(2, Style.space(2))
      border.color: hot ? root.accent : root.dataColor
      visible: root.editable || hot

      Rectangle {
        visible: handleDot.keyed
        anchors.centerIn: parent
        width: root.handle * 2.2
        height: width
        radius: width / 2
        color: "transparent"
        border.width: Math.max(2, Style.space(2))
        border.color: Style.focusBorderFor(root.foreground, root.accent)
      }
    }
  }

  // The y axis title, left of the readout band. The readout keeps its
  // place; the title steps aside (hides) while the box covers it.
  Text {
    id: yTitle
    visible: root.yAxisLabel !== ""
      && (!readout.visible || readout.x >= width + Style.space(6) || readout.y >= height + Style.space(2))
    x: 0
    // Centred in the band like the live readout's text.
    y: Math.max(0, (readout.height - height) / 2)
    textFormat: Text.PlainText
    text: root.yAxisLabel
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.55)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
  }

  // Value readout: the point under the cursor (or being dragged) above its
  // handle, boxed like a tooltip; with nothing hovered, the live operating
  // point as plain dim text at the top of its dashed line ("smoothed 57 °C
  // → 12 %": the smoothed temperature the curve is read at, and what it
  // commands there). It lives in the band above the plot (padT reserves
  // its height), so even a point at 100 % keeps it clear of the handle.
  // Its size is kept while hidden: padT depends on it.
  Rectangle {
    id: readout
    readonly property bool keyed: root.dragIndex < 0 && root.hoverIndex < 0 && root.hasCursor && root.keyPoint >= 0
    readonly property int idx: root.dragIndex >= 0 ? root.dragIndex : root.hoverIndex >= 0 ? root.hoverIndex : keyed ? root.keyPoint : -1
    readonly property var pt: idx >= 0 ? root.shown[idx] : null
    readonly property bool has: pt !== null && pt !== undefined
    // The pointer between handles: the curve at its temperature, plain.
    readonly property bool probe: !has && isFinite(root.probeTemp) && root.shown.length > 0
    readonly property bool live: !has && !probe && isFinite(root.currentTemp) && root.shown.length > 0
    readonly property real liveT: live ? Math.max(Fans.T_MIN, Math.min(Fans.T_MAX, root.currentTemp)) : 0
    readonly property real liveP: live ? Fans.interp(root.shown, root.currentTemp) : 0
    visible: has || probe || live
    color: has ? Color.tooltip.background : "transparent"
    border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
    border.width: has ? 1 : 0
    radius: Style.cornerRadius
    width: readoutText.implicitWidth + Style.space(10)
    height: readoutText.implicitHeight + Style.space(4)
    x: Math.min(root.width - width, Math.max(0, (has ? root.xOf(pt[0]) : probe ? root.xOf(root.probeTemp) : live ? root.xOf(liveT) : 0) - width / 2))
    y: has ? Math.max(0, root.yOf(pt[1]) - height - root.handle) : 0

    Text {
      id: readoutText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      // A placeholder of the real shape while nothing is shown keeps the
      // band's height steady.
      text: readout.has ? (readout.keyed ? Fans.keyReadoutText(readout.pt[0], readout.pt[1], root.keyMode, root.keyWords) : Fans.readoutText(readout.pt[0], readout.pt[1]))
        : readout.probe ? Fans.readoutText(root.probeTemp, Fans.interp(root.shown, root.probeTemp))
        : readout.live ? Fans.liveReadoutText(root.currentTemp, readout.liveP) : Fans.liveReadoutText(0, 0)
      color: readout.has ? Color.tooltip.text : Qt.darker(root.foreground, 1.4)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: readout.has
    }
  }

  MouseArea {
    anchors.fill: parent
    enabled: root.editable
    hoverEnabled: true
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
