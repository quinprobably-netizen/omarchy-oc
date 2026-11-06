import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import "../Model.js" as Model
import "../lib/fans.js" as Fans
import "../lib/focus.js" as Focus
import "../components"

// Fans page: what the qqq.fans widget did, through omarchy-ocd's `fans`
// proxy to omarchy-fand. Profile strip and live RPM list, one curve editor
// tab per (fan role, sensor), calibrate / re-test and the BIOS hand-over.
//
// Two statuses: `st` is omarchy-ocd's pushed status (live rpm/percent in
// st.fans.fans every tick); `fst` is omarchy-fand's full status (curves,
// sensors, calibration), polled every 2 s while the panel is open.
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, never on `alive` (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property color accent: root.accent
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily

  property var fst: null
  property bool polled: false
  property bool polling: false
  property bool refreshAgain: false
  // `statusError` belongs to the status poll, `fansError` to the last
  // command: a rejected command stays on screen until the next one succeeds.
  property string statusError: ""
  property string fansError: ""

  readonly property bool fansAlive: alive && fst !== null
  readonly property var rows: Fans.fanRows(fst, st)
  readonly property var tabs: Fans.curveTabs(fst)
  property string tabKey: ""
  readonly property var tab: Fans.findTab(tabs, tabKey)
  readonly property bool calibrating: fansAlive && !!fst.calibration
  readonly property bool biosMode: fansAlive && fst.mode === "auto"
  readonly property bool critical: fansAlive && Fans.hasCritical(fst)
  readonly property bool stalled: fansAlive && Fans.hasStall(fst)
  // The header corner shows the CPU sensor; the row under it the rest.
  readonly property var cpuSensor: fansAlive ? Fans.sensor(fst, "cpu") : null
  readonly property var otherSensors: fansAlive ? Fans.sensorRows(fst, "cpu") : []
  // Motherboard sensors from omarchy-ocd's platform readings (chipset,
  // VRM), read-only context: no curve follows them.
  readonly property var boardSensors: Fans.boardSensors(st)
  readonly property string followsText: Fans.followsText(fst, tab)
  readonly property string stopText: Fans.stopText(fst, tab)

  property bool confirmCalibrate: false

  spacing: Style.space(8)

  // ---- omarchy-fand status, through the proxy ----

  Timer {
    interval: 2000
    repeat: true
    triggeredOnStart: true
    running: page.alive && page.root.opened
    onTriggered: page.refresh()
  }

  onAliveChanged: {
    if (alive) return
    fst = null
    polled = false
    polling = false
  }

  function refresh() {
    if (polling) { refreshAgain = true; return }
    polling = true
    root.client.request("fans", { req: { cmd: "status" } }, function(ok, r) {
      if (!page) return
      page.polling = false
      page.polled = true
      if (ok && r && typeof r === "object" && Array.isArray(r.fans)) {
        page.fst = r
        page.statusError = ""
      } else {
        page.fst = null
        page.statusError = Model.requestError(ok, r)
      }
      if (page.refreshAgain) { page.refreshAgain = false; page.refresh() }
    })
  }

  // Commands go out one at a time, in order, so a fast series of curve
  // edits lands on omarchy-fand in the order it was made. Each reply is
  // followed by a status refresh, which also resolves the editor's draft.
  // Calibrate and re-test reply at once too (omarchy-fand runs them on a
  // thread and reports progress in its status), so they take the same queue.
  property var queue: []
  property bool busy: false

  function send(req) {
    queue = queue.concat([req])
    pump()
  }

  function pump() {
    if (busy || queue.length === 0) return
    var req = queue[0]
    queue = queue.slice(1)
    busy = true
    root.client.request("fans", { req: req }, function(ok, r) {
      if (!page) return
      page.busy = false
      page.fansError = Model.requestError(ok, r)
      page.refresh()
      page.pump()
    })
  }

  function setProfile(id) {
    if (!id) return
    send({ cmd: "profile", name: String(id) })
  }

  function saveCurve(points) {
    var req = Fans.curveRequest(tab, points)
    if (req) send(req)
  }

  function setBios(on) {
    send({ cmd: "mode", mode: on ? "auto" : "curve" })
  }

  function calibrate() {
    if (!confirmCalibrate) {
      confirmCalibrate = true
      confirmTimer.restart()
      return
    }
    confirmCalibrate = false
    send({ cmd: "calibrate" })
  }

  function retest(fanId) {
    send({ cmd: "retest", fans: [String(fanId)] })
  }

  Timer { id: confirmTimer; interval: 4000; onTriggered: page.confirmCalibrate = false }

  // Esc disarms Calibrate, then takes the curve editor's keyboard out of
  // a move or a selected point (CurveEditor.keyCancel), before it closes
  // the panel (Panel.qml).
  function cancel() {
    if (confirmCalibrate) {
      confirmCalibrate = false
      confirmTimer.stop()
      return true
    }
    return curveEditor.keyCancel()
  }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // Tab walks the controls; the curve tabs are the strip above the editor,
  // so ←/→ on it switch curves.
  property int cursor: -1
  readonly property var focusables: [fandCard, profileSeg, biosToggle, fanRepeater, curveTabSeg, curveEditor, calibrateButton]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // ---- header ----
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.fans")
    caption: Fans.caption(page.fst, page.fansAlive)
    value: page.cpuSensor ? (page.cpuSensor.ok === false ? "lost" : Fans.formatTemp(Number(page.cpuSensor.temp))) : ""
    valueLabel: page.cpuSensor ? Fans.plain(page.cpuSensor.label) : ""
    valueUrgent: page.critical || page.stalled
  }

  // omarchy-fand away: the offline card's anatomy (the status poll is the
  // retry, every 2 s while the panel is open).
  OfflineCard {
    id: fandCard
    visible: page.alive && page.polled && !page.fansAlive
    copyCursor: page.focused === fandCard
    width: parent.width
    root: page.root
    reason: page.strings.t("offline.fand")
    command: Model.FAND_START
    retryText: (page.statusError !== "" ? page.statusError + " · " : "")
      + page.strings.t("offline.retry.plain").arg(2)
  }

  // ---- the other sensors (the CPU is the header figure) ----
  // Two labelled rows like every other, the readings starting at the
  // panel's control column: omarchy-fand's sensors, then the board's.
  component SensorReading: Row {
    property string label: ""
    property string value: ""
    property bool urgent: false
    spacing: Style.space(5)
    Text {
      textFormat: Text.PlainText
      text: parent.label
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    // A reading is data: fg, plain weight; urgent only lost or critical.
    Text {
      textFormat: Text.PlainText
      text: parent.value
      color: parent.urgent ? page.urgent : page.fg
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // A labelled row of readings, starting at the control column.
  component SensorLine: Item {
    id: sensorLine
    property string label: ""
    property var readings: []
    visible: page.fansAlive && readings.length > 0
    width: parent.width
    implicitHeight: Math.max(lineLabel.implicitHeight, lineFlow.implicitHeight)

    RowLabel { id: lineLabel; root: page.root; anchors.left: parent.left; anchors.top: parent.top; text: sensorLine.label }
    Flow {
      id: lineFlow
      anchors.left: lineLabel.right
      anchors.leftMargin: Style.space(8)
      anchors.right: parent.right
      anchors.top: parent.top
      spacing: Style.space(14)
      Repeater {
        model: sensorLine.readings
        SensorReading {
          required property var modelData
          label: modelData.label
          value: modelData.text
          urgent: !!modelData.urgent
          // Where a board reading comes from: a board sensor by its usual
          // wiring, or a DIMM's own sensor; not a curve input.
          HoverHandler { id: readingHover }
          Controls.ToolTip.visible: readingHover.hovered && !!modelData.tip
          Controls.ToolTip.delay: 400
          Controls.ToolTip.text: modelData.tip || ""
        }
      }
    }
  }

  // The fan daemon's sensors (GPU, VRAM, NVMe), then the board's own
  // (chipset, VRM, DIMM) on a row of their own.
  SensorLine {
    label: page.strings.t("fans.sensors")
    readings: page.otherSensors
  }
  SensorLine {
    label: page.strings.t("fans.sensors.board")
    readings: page.boardSensors
  }

  // ---- fan curve (omarchy-fand's profile; "profile" on this panel means
  // a CPU/GPU profile) ----
  // The curve in force, and at the row's end the alternative to any of
  // them: the BIOS running the fans on its own curve (then no curve is
  // selected and the caption says "BIOS mode").
  Item {
    visible: page.fansAlive
    width: parent.width
    implicitHeight: Math.max(profileLabel.implicitHeight, profileSeg.implicitHeight, biosToggle.implicitHeight)

    RowLabel { id: profileLabel; root: page.root; anchors.left: parent.left; anchors.verticalCenter: parent.verticalCenter; text: page.strings.t("fans.profile") }
    Segmented {
      id: profileSeg
      anchors.left: profileLabel.right
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === profileSeg
      options: Fans.profileOptions(page.fst)
      value: page.fansAlive && !page.biosMode ? String(page.fst.profile || "") : ""
      enabled: page.fansAlive && !page.calibrating
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onChanged: function(v) { page.setProfile(v) }
    }
    Toggle {
      id: biosToggle
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === biosToggle
      label: page.strings.t("fans.bios")
      checked: page.biosMode
      enabled: page.fansAlive && !page.calibrating
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onToggled: function(on) { page.setBios(on) }
    }
  }

  // ---- fans ----
  SectionLabel {
    visible: page.fansAlive && page.rows.length > 0
    root: page.root
    width: parent.width
    text: page.strings.t("fans.fans")
    info: page.strings.t("fans.fans.info")
  }

  Repeater {
    id: fanRepeater
    model: page.fansAlive ? page.rows : []

    // One keyboard stop: the re-test buttons of the fans that ignored PWM
    // (←/→ between them, Enter re-tests). The rows are rebuilt with every
    // status, so the stop keeps fan ids, not delegates.
    readonly property var deafIds: page.fansAlive
      ? page.rows.filter(function(r) { return Fans.ignoresPwm(r) }).map(function(r) { return String(r.id) })
      : []
    property int keyIndex: 0
    readonly property int keyAt: Focus.clamp(keyIndex, deafIds.length)
    readonly property bool keyEnabled: deafIds.length > 0 && !page.calibrating
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, deafIds.length, dx) }
    function keyActivate() { if (keyAt >= 0) page.retest(deafIds[keyAt]) }

    // One fan on the panel's meter grid: name (label column) | bar (rpm
    // over the calibrated maximum) | "549 rpm" right-aligned in the value
    // column. One quantity per bar: the commanded PWM, the maximum the bar
    // is measured on and why a bar is missing are the row's tooltip.
    Item {
      id: fanRow
      required property var modelData
      readonly property bool deaf: Fans.ignoresPwm(modelData)
      readonly property bool retesting: Fans.retestRunning(page.fst, modelData.id)
      readonly property bool resting: !modelData.stalled && Model.num(modelData.rpm) === 0
      // No calibrated maximum (the GPU fan): nothing to measure the rpm
      // against, so there is no track, only a hairline keeping the grid.
      readonly property bool hasMax: Fans.hasMax(modelData)
      width: parent.width
      implicitHeight: Math.max(nameLabel.implicitHeight, rpm.implicitHeight, retestButton.visible ? retestButton.implicitHeight : 0, Style.space(18))

      HoverHandler { id: fanHover }
      Controls.ToolTip.visible: fanHover.hovered && fanTip !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: fanTip
      readonly property string fanTip: Fans.fanTip(modelData)

      RowLabel {
        id: nameLabel
        root: page.root
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: fanRow.modelData.name
      }

      // The fill is what the fan measurably does (rpm over its calibrated
      // maximum), empty at rest. A fan with no known maximum gets no bar,
      // only a faint hairline that keeps the column grid: the scale is
      // absent, not drawn empty.
      Rectangle {
        id: track
        anchors.left: nameLabel.right
        anchors.leftMargin: Style.space(8)
        anchors.right: retestButton.visible ? retestButton.left : rpm.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        height: Style.space(6)
        radius: height / 2
        color: fanRow.hasMax ? Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1) : "transparent"
        Rectangle {
          visible: !fanRow.hasMax && !fanRow.modelData.stalled
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          height: 1
          color: page.root.hoverFill
        }
        Rectangle {
          visible: fanRow.hasMax || fanRow.modelData.stalled
          anchors.left: parent.left
          height: parent.height
          radius: parent.radius
          color: fanRow.modelData.stalled ? page.urgent : page.root.dataColor
          // Empty at rest; a stalled fan (0 rpm when it should spin) keeps
          // an urgent dot so the empty track is not mistaken for rest.
          width: fanRow.modelData.stalled ? height : parent.width * Fans.speedShare(fanRow.modelData)
          Behavior on width { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
        }
      }

      // Fans that ignored PWM: check again on demand (omarchy-fand also
      // does this at every start, e.g. after a BIOS change).
      ActionButton {
        id: retestButton
        primary: false
        visible: fanRow.deaf
        anchors.right: rpm.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        iconText: "󰑓"
        iconSpinning: fanRow.retesting
        text: fanRow.retesting ? Fans.calibrationText(page.fst) : page.strings.t("fans.retest")
        tooltipText: page.strings.t("fans.retest.tip")
        compact: true
        foreground: page.fg
        accent: page.accent
        fontFamily: page.fontFamily
        enabled: !page.calibrating
        hasCursor: page.focused === fanRepeater && fanRepeater.deafIds[fanRepeater.keyAt] === String(fanRow.modelData.id)
        onClicked: page.retest(fanRow.modelData.id)
      }

      // "549 rpm"; "off" at rest (dim), "stalled" when it should spin.
      Text {
        id: rpm
        width: page.root.meterValueWidth
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        horizontalAlignment: Text.AlignRight
        textFormat: Text.PlainText
        text: Fans.rpmText(fanRow.modelData)
        color: fanRow.modelData.stalled ? page.urgent : fanRow.resting ? page.dim : page.fg
        font.family: page.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: !fanRow.resting
      }
    }
  }

  Text {
    visible: page.fansAlive && page.rows.length === 0
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.strings.t("fans.none")
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  // ---- curve editor ----
  // Edits land on omarchy-fand as they are made ("instant"); how to edit,
  // that an edit to a built-in curve saves as Custom, what 0 % does, how
  // a role with several curves picks one and what the BIOS switch does
  // are the heading's "?".
  SectionLabel {
    visible: page.fansAlive && page.tab !== null
    root: page.root
    width: parent.width
    text: page.strings.t("fans.curve")
    hint: page.strings.t("fans.hint.instant")
    info: (page.fansAlive && page.fst.profile !== "custom"
      ? page.strings.t("fans.curve.hint.fork").arg(Fans.profileLabel(page.fst))
      : page.strings.t("fans.curve.hint"))
      + (page.stopText !== "" ? " " + page.stopText : "")
      + (page.followsText !== "" ? " " + page.followsText + "." : "")
      + " " + page.strings.t("fans.bios.info")
  }

  Segmented {
    id: curveTabSeg
    visible: page.fansAlive && page.tabs.length > 1
    hasCursor: page.focused === curveTabSeg
    options: page.tabs.map(function(t) { return { value: t.key, label: t.label } })
    value: page.tab ? page.tab.key : ""
    enabled: page.fansAlive
    foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
    onChanged: function(v) { page.tabKey = v }
  }

  // The curve is fed omarchy-fand's smoothed temperature (with
  // hysteresis), which trails the sensor the header shows; the editor
  // marks the smoothed one and names both in its readout, so the two
  // readings never look like a disagreement.
  CurveEditor {
    id: curveEditor
    visible: page.fansAlive && page.tab !== null
    width: parent.width
    // The "Points" stop: ←/→ select, Enter moves (°C, then %), and the
    // readout over the point says which keys do what.
    hasCursor: page.focused === curveEditor
    keyWords: ({ select: page.strings.t("fans.curve.key.select"), temp: page.strings.t("fans.curve.key.temp"), duty: page.strings.t("fans.curve.key.duty") })
    points: page.tab ? page.tab.points : []
    currentTemp: page.tab ? Number((Fans.sensor(page.fst, page.tab.sensor) || {}).held) : NaN
    liveTemp: page.tab ? Number((Fans.sensor(page.fst, page.tab.sensor) || {}).temp) : NaN
    axisLabel: Fans.axisLabel(page.fst, page.tab)
    // "fan %": the curve's share of the fan's calibrated range.
    yAxisLabel: page.strings.t("fans.curve.yaxis")
    stopEnd: { var e = Fans.stopZoneEnd(page.tab ? page.tab.points : []); return e === null ? NaN : e }
    stopLabel: Fans.stopZoneLabel(page.fst, page.tab)
    foreground: page.fg
    accent: page.accent
    dataColor: page.root.dataColor
    fontFamily: page.fontFamily
    editable: page.fansAlive && !page.calibrating
    onEdited: function(points) { page.saveCurve(points) }
  }

  // ---- calibrate ----
  ActionButton {
    id: calibrateButton
    visible: page.fansAlive
    primary: false
    hasCursor: page.focused === calibrateButton
    iconText: page.calibrating ? "󰑓" : "󰔛"
    iconSpinning: page.calibrating
    text: page.calibrating
      ? Fans.calibrationText(page.fst)
      : page.strings.t(page.confirmCalibrate ? "fans.calibrate.confirm" : "fans.calibrate")
    tooltipText: page.strings.t("fans.calibrate.tip")
    foreground: page.confirmCalibrate ? page.urgent : page.fg
    accent: page.accent
    fontFamily: page.fontFamily
    enabled: !page.calibrating
    onClicked: page.calibrate()
  }

  // omarchy-fand's own word: a rejected fan command, or its status message
  // (daemon errors and messages are the footer line in Panel.qml).
  Text {
    readonly property string msg: page.fansError !== "" ? page.fansError
      : (page.fansAlive ? Fans.plain(page.fst.message || "") : "")
    visible: msg !== ""
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: msg
    color: page.fansError !== "" || msg.indexOf("failed") >= 0 ? page.urgent : page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }
}
