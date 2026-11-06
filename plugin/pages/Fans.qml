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
  readonly property var focusables: [fandCard, profileSeg, fanRepeater, curveTabSeg, curveEditor, calibrateButton, biosToggle]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  component Hint: Text {
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    color: page.dim
    font.family: page.fontFamily
    font.pixelSize: Style.font.caption
  }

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
  // A labelled row like every other: the readings start at the panel's
  // control column. omarchy-fand's sensors first, then the board's
  // (chipset, VRM) as one group, so a wrap moves the board pair together
  // onto a second line.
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
    Text {
      textFormat: Text.PlainText
      text: parent.value
      color: parent.urgent ? page.urgent : page.fg
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }
  }

  Item {
    visible: page.fansAlive && page.otherSensors.length + page.boardSensors.length > 0
    width: parent.width
    implicitHeight: Math.max(sensorsLabel.implicitHeight, sensorFlow.implicitHeight)

    RowLabel { id: sensorsLabel; root: page.root; anchors.left: parent.left; anchors.top: parent.top; text: page.strings.t("fans.sensors") }
    Flow {
      id: sensorFlow
      anchors.left: sensorsLabel.right
      anchors.leftMargin: Style.space(8)
      anchors.right: parent.right
      anchors.top: parent.top
      spacing: Style.space(14)
      Repeater {
        model: page.otherSensors
        SensorReading {
          required property var modelData
          label: modelData.label
          value: modelData.text
          urgent: modelData.urgent
        }
      }
      // Board and module sensors flow on with the rest, each reading
      // free to wrap on its own, so the lines fill.
      Repeater {
        model: page.boardSensors
        SensorReading {
          required property var modelData
          label: modelData.label
          value: modelData.text
          // Where the reading comes from: a board sensor by its usual
          // wiring, or a DIMM's own sensor; not a curve input.
          HoverHandler { id: boardHover }
          Controls.ToolTip.visible: boardHover.hovered
          Controls.ToolTip.delay: 400
          Controls.ToolTip.text: modelData.tip
        }
      }
    }
  }

  // ---- profile ----
  Item {
    visible: page.fansAlive
    width: parent.width
    implicitHeight: Math.max(profileLabel.implicitHeight, profileSeg.implicitHeight)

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
    // What a curve edit does to a built-in profile (omarchy-fand forks it
    // into Custom), right of the strip, only when the row has the room;
    // the hint under the chart says the same at length.
    Text {
      id: forkNote
      readonly property real room: parent.width - profileSeg.x - profileSeg.width - Style.space(10)
      visible: text !== "" && implicitWidth <= room
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: Fans.forkNote(page.fst)
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // ---- fans ----
  SectionLabel {
    visible: page.fansAlive && page.rows.length > 0
    root: page.root
    width: parent.width
    text: page.strings.t("fans.fans")
    hint: page.strings.t("fans.fans.hint")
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

    // One fan: name | meter | rpm (bold: what the meter shows) | "cmd 7 %"
    // (dim: what omarchy-fand asks). The name is a RowLabel and the meter
    // starts at root.labelWidth and stretches, so this column lines up
    // with every other settings row in the panel.
    Item {
      id: fanRow
      required property var modelData
      readonly property bool deaf: Fans.ignoresPwm(modelData)
      readonly property bool retesting: Fans.retestRunning(page.fst, modelData.id)
      readonly property string tag: Fans.fanTag(modelData)
      readonly property bool resting: !modelData.stalled && Model.num(modelData.rpm) === 0
      // No calibrated maximum (the GPU fan): nothing to measure the rpm
      // against, so the track is an empty outline and the command column
      // says "no max".
      readonly property bool hasMax: Fans.hasMax(modelData)
      width: parent.width
      implicitHeight: line.implicitHeight + (fanHint.visible ? Style.space(2) + fanHint.implicitHeight : 0)

      Item {
        id: line
        width: parent.width
        implicitHeight: Math.max(nameLabel.implicitHeight, readouts.implicitHeight, Style.space(18))

        RowLabel {
          id: nameLabel
          root: page.root
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          text: fanRow.modelData.name
        }

        // A read-only meter, the same anatomy as the Memory usage bars: the
        // fill is what the fan measurably does (rpm over its calibrated
        // maximum), empty at rest. The commanded duty is the "cmd" column
        // only: a duty mark on an rpm track is a different scale and reads
        // as a fault (omarchy-fand's status carries no floor rpm, so the
        // rpm a duty should give cannot be placed). The tooltip says so.
        // A fan with no known maximum gets no bar, only a faint hairline
        // that keeps the column grid: the scale is absent, not drawn empty
        // (the row says "max unknown").
        Rectangle {
          id: track
          anchors.left: nameLabel.right
          anchors.leftMargin: Style.space(8)
          anchors.right: readouts.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          height: Style.space(6)
          radius: height / 2
          color: fanRow.hasMax ? Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.1) : "transparent"
          border.width: 0
          border.color: Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.22)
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
          MouseArea {
            anchors.fill: parent
            anchors.topMargin: -Style.space(5)
            anchors.bottomMargin: -Style.space(5)
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
            Controls.ToolTip.visible: containsMouse
            Controls.ToolTip.delay: 400
            // "903 of 1580 rpm" (the maximum the bar is measured on), then
            // what the bar and cmd are.
            Controls.ToolTip.text: fanRow.hasMax
              ? [Fans.meterText(fanRow.modelData), page.strings.t("fans.bar.tip")].filter(function(s) { return s !== "" }).join("\n")
              : page.strings.t("fans.bar.nomax.tip")
          }
        }

        Row {
          id: readouts
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(8)

          Text {
            id: rpm
            width: Style.space(64)
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            textFormat: Text.PlainText
            text: Fans.rpmText(fanRow.modelData)
            color: fanRow.modelData.stalled ? page.urgent : fanRow.resting ? page.dim : page.fg
            font.family: page.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.bold: !fanRow.resting
          }

          // The command ("cmd 7 %"), or why there is none to compare with
          // ("uncalibrated", "ignores PWM", "no max": the meter has no
          // scale to fill).
          Text {
            id: cmd
            width: Style.space(80)
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: fanRow.tag !== "" ? fanRow.tag : Fans.commandText(fanRow.modelData)
            color: page.dim
            font.family: page.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          // Fans that ignored PWM: check again on demand (omarchy-fand also
          // does this at every start, e.g. after a BIOS change).
          ActionButton {
            id: retestButton
            primary: false
            visible: fanRow.deaf
            anchors.verticalCenter: parent.verticalCenter
            iconText: "󰑓"
            iconSpinning: fanRow.retesting
            text: fanRow.retesting ? Fans.calibrationText(page.fst) : page.strings.t("fans.retest")
            tooltipText: page.strings.t("fans.retest.tip")
            fontSize: Style.font.caption
            foreground: page.fg
            accent: page.accent
            fontFamily: page.fontFamily
            horizontalPadding: Style.space(6)
            verticalPadding: Style.space(2)
            enabled: !page.calibrating
            hasCursor: page.focused === fanRepeater && fanRepeater.deafIds[fanRepeater.keyAt] === String(fanRow.modelData.id)
            onClicked: page.retest(fanRow.modelData.id)
          }
        }
      }

      Hint {
        id: fanHint
        visible: fanRow.deaf
        anchors.top: line.bottom
        anchors.topMargin: Style.space(2)
        text: Fans.fanHint(fanRow.modelData)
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
  SectionLabel {
    visible: page.fansAlive && page.tab !== null
    root: page.root
    width: parent.width
    text: page.strings.t("fans.curve")
    hint: Fans.curveSource(page.fst)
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
  // marks both so the two readings never look like a disagreement.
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
    // The curve's % is a share of the calibrated range, not PWM duty.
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

  Hint {
    visible: page.fansAlive && page.tab !== null
    text: (page.fansAlive && page.fst.profile !== "custom"
      ? page.strings.t("fans.curve.hint.fork").arg(Fans.profileLabel(page.fst))
      : page.strings.t("fans.curve.hint"))
      + (page.stopText !== "" ? " " + page.stopText : "")
      // A role with several curves runs at the highest of them; said here,
      // in the explanatory slot, rather than as a line above the plot.
      + (page.followsText !== "" ? " " + page.followsText + "." : "")
  }

  // ---- actions ----
  Row {
    visible: page.fansAlive
    width: parent.width
    spacing: Style.space(14)

    ActionButton {
      id: calibrateButton
      primary: false
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === calibrateButton
      iconText: page.calibrating ? "󰑓" : "󰔛"
      iconSpinning: page.calibrating
      text: page.calibrating
        ? Fans.calibrationText(page.fst)
        : page.strings.t(page.confirmCalibrate ? "fans.calibrate.confirm" : "fans.calibrate")
      tooltipText: page.strings.t("fans.calibrate.tip")
      fontSize: Style.font.caption
      foreground: page.confirmCalibrate ? page.urgent : page.fg
      accent: page.accent
      fontFamily: page.fontFamily
      horizontalPadding: Style.space(8)
      verticalPadding: Style.space(3)
      enabled: !page.calibrating
      onClicked: page.calibrate()
    }

    Toggle {
      id: biosToggle
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === biosToggle
      label: page.strings.t("fans.bios")
      checked: page.biosMode
      enabled: page.fansAlive && !page.calibrating
      foreground: page.fg; accent: page.accent; fontFamily: page.fontFamily
      onToggled: function(on) { page.setBios(on) }
    }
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
