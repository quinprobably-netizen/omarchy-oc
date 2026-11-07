import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/fans.js" as Fans
import "../lib/focus.js" as Focus
import "../components"

// Fans page (the A+B design): what the qqq.fans widget did, through
// omarchy-ocd's `fans` proxy to omarchy-fand.
//
//   Fans
//   Cool curve · set by Perf
//   Quiet  Normal ┌Cool┐ Full  Edited          (the curves: tabs on the card)
//   ┌─────────────┘    └───────────────────────┐
//   │ CPU     Case 1  Case 2  GPU                 (the fan picker: whose  │
//   │ 874 rpm …                                   curve the chart shows,  │
//   │                                             the picked name in      │
//   │                                             semibold; what each     │
//   │                                             follows: its tooltip)   │
//   │ Speed % by CPU temperature ?     held 41 °C → 38 % │
//   │ (the curve editor)                                     │
//   └─────────────────────────────────────────────┘
//   Sensors                          hottest Chipset 55 °C ⌄
//   [Calibrate fans]                      Hand fans to BIOS [ ]
//
// The card heading's "held 41 °C" is the page's one temperature for the
// picked fan (the smoothed one its curve reads); the header carries none.
// What a drag does is the "?"'s (and the ? / F1 key's), not a line.
//
// Two statuses: `st` is omarchy-ocd's pushed status (live rpm/percent in
// st.fans.fans every tick, the board sensors); `fst` is omarchy-fand's full
// status (curves, sensors, calibration), polled every 2 s while the panel
// is open.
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
  readonly property string sans: root.sansFamily
  // The mockup's hint size (12 at the 13 px small size): the card's hint
  // line, the picker's "follows" line, the rpm unit.
  readonly property int typeHint: Math.round(root.typeSmall * 12 / 13)

  property var fst: null
  property bool polled: false
  property bool polling: false
  property bool refreshAgain: false
  // `statusError` belongs to the status poll, `fansError` to the last
  // command: a rejected command stays on screen until the next one succeeds.
  property string statusError: ""
  property string fansError: ""

  readonly property bool fansAlive: alive && fst !== null
  // The fan picker's columns: every listed fan with its live rpm (the
  // push) and what its curves follow.
  readonly property var columns: Fans.fanColumns(fst, st)
  readonly property var tabs: Fans.curveTabs(fst)
  readonly property bool calibrating: fansAlive && !!fst.calibration
  readonly property bool biosMode: fansAlive && fst.mode === "auto"
  readonly property var sensorList: fansAlive ? Fans.sensorList(fst, st) : []

  // ---- which curve the card edits ----
  // The picked fan (by id) decides the role; a role with several curves
  // (case fans following CPU and GPU, the GPU fan following GPU and VRAM)
  // remembers which of them was last opened (`sensorFor`, role → tab key).
  property string pickedId: ""
  property var sensorFor: ({})
  readonly property int pickedIndex: {
    var first = -1
    for (var i = 0; i < columns.length; i++) {
      if (!columns[i].hasCurve) continue
      if (String(columns[i].id) === pickedId) return i
      if (first < 0) first = i
    }
    return first
  }
  readonly property var picked: pickedIndex >= 0 ? columns[pickedIndex] : null
  readonly property string role: picked ? String(picked.role) : ""
  readonly property var tab: picked ? Fans.roleTab(tabs, role, sensorFor[role]) : null
  readonly property var sensorOptions: Fans.sensorOptions(fst, tabs, role)
  readonly property string stopText: Fans.stopText(fst, tab)
  readonly property string followsText: Fans.followsText(fst, tab)
  // The curve's help (the card heading's "?"): what a drag does here
  // first, then what an edit does, what 0 % does, what the curve follows.
  readonly property string curveHelp: Fans.curveHelp(strings.t, fst, fansAlive, calibrating, biosMode, stopText, followsText)

  function pickFan(i) {
    if (i < 0 || i >= columns.length || !columns[i].hasCurve) return
    pickedId = String(columns[i].id)
  }
  // A curve of the picked role, by tab key or sensor id.
  function pickSensor(v) {
    var mine = Fans.roleTabs(tabs, role)
    for (var i = 0; i < mine.length; i++) {
      if (mine[i].key !== v && mine[i].sensor !== v) continue
      var m = {}
      for (var k in sensorFor) m[k] = sensorFor[k]
      m[role] = mine[i].key
      sensorFor = m
      return
    }
  }
  function sensorsOpen(on) { sensorsSection.setExpanded(on) }
  readonly property alias editorItem: curveEditor

  property bool confirmCalibrate: false

  spacing: Style.space(10)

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
  // Tab walks the page top to bottom: the curves (←/→ switch), the fan
  // picker over the chart (←/→ pick the fan whose curve the card shows),
  // the re-test buttons of PWM-deaf fans, the card's curve switch on a fan
  // with two curves, the curve's points, Sensors, Calibrate, the BIOS
  // switch.
  property int cursor: -1
  readonly property var focusables: [fandCard, presetTabs, fanPicker, retestStop, curveSwitch, curveEditor]
    .concat(sensorsSection.keys([]))
    .concat([calibrateButton, biosToggle])
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }

  // The keyboard help ("?" on a focused control, Panel.toggleHelp): an
  // invisible mark at the top of a block carries the block's help prose;
  // lib/focus.js helpFor finds the nearest one above the control.
  component HelpMark: Item {
    id: mark
    property string text: ""
    property bool keyOpen: false
    readonly property bool isInfoTip: true
    readonly property bool helpStop: true
    width: parent ? parent.width : 1
    height: 1
    Controls.ToolTip {
      visible: mark.keyOpen && mark.text !== ""
      y: Style.space(6)
      delay: 0
      width: Math.min(implicitWidth, Style.space(340))
      contentItem: Text {
        textFormat: Text.PlainText
        text: mark.text
        wrapMode: Text.WordWrap
        color: Commons.Color.tooltip.text
        font.family: page.sans
        font.pixelSize: page.root.typeSmall
      }
      background: Rectangle {
        color: Commons.Color.tooltip.background
        border.width: 1
        border.color: Commons.Color.tooltip.border
      }
    }
  }

  // A hover tooltip in the page's style (sans, small).
  component Tip: Controls.ToolTip {
    id: tipRoot
    delay: 400
    width: Math.min(implicitWidth, Style.space(340))
    contentItem: Text {
      textFormat: Text.PlainText
      text: tipRoot.text
      wrapMode: Text.WordWrap
      color: Commons.Color.tooltip.text
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }

  // A visible "?" (dim; fg on hover or while the keyboard holds it open):
  // the curve's help on hover, and the tip the "?" / F1 key opens for the
  // card's controls (lib/focus.js helpFor finds it as the nearest above).
  component HelpGlyph: Item {
    id: glyph
    property string text: ""
    property bool keyOpen: false
    readonly property bool isInfoTip: true
    visible: text !== ""
    implicitWidth: glyphText.implicitWidth + Style.space(6)
    implicitHeight: glyphText.implicitHeight
    Text {
      id: glyphText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: "?"
      color: glyphHover.hovered || glyph.keyOpen ? page.fg : page.root.dim2
      font.family: page.sans
      font.pixelSize: page.root.typeSmall
      font.weight: Font.DemiBold
    }
    HoverHandler { id: glyphHover; margin: Style.space(4) }
    // Under the glyph, over the chart it explains (above, it would cover
    // the fan picker and the tabs).
    Tip {
      visible: (glyphHover.hovered || glyph.keyOpen) && glyph.text !== ""
      delay: glyph.keyOpen ? 0 : 250
      y: glyph.height + Style.space(8)
      x: Math.round((glyph.width - width) / 2)
      text: glyph.text
    }
  }

  // ---- header ----
  // No corner figure: the temperature that matters is the picked fan's,
  // in the card's heading. A lost or critical sensor is the Sensors
  // summary's (urgent), a stalled fan its picker column's. The caption is
  // the curve in force and, when the active profile picked it (a profile
  // may set a curve: Perf sets Cool), which one: "Cool curve · set by Perf".
  readonly property var activeProfile: Model.profileEntry(st, root.active)
  readonly property string curveSetBy: Fans.curveSetBy(fst,
    activeProfile && activeProfile.tune && activeProfile.tune.fans ? activeProfile.tune.fans.profile : null,
    Model.profileLabel(root.active))
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("page.fans")
    caption: Fans.caption(page.fst, page.fansAlive, page.curveSetBy)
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

  Text {
    visible: page.fansAlive && page.columns.length === 0
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.strings.t("fans.none")
    color: page.dim
    font.family: page.sans
    font.pixelSize: page.root.typeSmall
  }

  // ---- the curves and the card ----
  // Everything here takes effect as it is touched. A tab picks the curve
  // (Quiet … Edited); in the card, the fan picker over the chart picks the
  // fan whose curve the chart shows.
  Column {
    id: curveBlock
    visible: page.fansAlive && (page.tab !== null || page.columns.length > 0)
    width: parent.width
    spacing: 0

    HelpMark {
      text: page.curveHelp + " " + page.strings.t("fans.bios.info")
    }

    CurveTabs {
      id: presetTabs
      root: page.root
      hasCursor: page.focused === presetTabs
      options: Fans.profileOptions(page.fst)
      // In BIOS mode no set is in force: no tab is selected.
      value: page.fansAlive && !page.biosMode ? String(page.fst.profile || "") : ""
      enabled: page.fansAlive && !page.calibrating
      fill: page.root.wellFill
      onChanged: function(v) { page.setProfile(v) }
    }

    Item {
      id: card
      width: parent.width
      height: cardColumn.implicitHeight + Style.space(14)

      Rectangle {
        anchors.fill: parent
        color: page.root.wellFill
        radius: presetTabs.radius
        topLeftRadius: presetTabs.firstSelected ? 0 : presetTabs.radius
      }

      Column {
        id: cardColumn
        y: Style.space(10)
        width: parent.width
        spacing: 0

        // ---- the fan picker: whose curve the chart shows ----
        // One plain readout per fan (name over rpm): the picked one's curve
        // is the chart's, its name in semibold fg; the fans that share that
        // curve (the case fans) read in fg too, the rest dim. No rule: the
        // curve tabs are the card's one tab style.
        Item {
          id: pickerBlock
          visible: page.columns.length > 0
          x: Style.space(12)
          width: parent.width - Style.space(24)
          height: fanPicker.height

          HelpMark { text: page.strings.t("fans.fans.info") }

          Item {
            id: fanPicker
            width: parent.width
            height: pickerRow.height

            // One keyboard stop: ←/→ pick the fan (a fan without a curve
            // is skipped).
            readonly property bool keyEnabled: page.columns.some(function(c) { return c.hasCurve })
            function keyStep(dx) {
              var i = page.pickedIndex
              for (var j = i + (dx < 0 ? -1 : 1); j >= 0 && j < page.columns.length; j += (dx < 0 ? -1 : 1)) {
                if (page.columns[j].hasCurve) { page.pickFan(j); return }
              }
            }

            CursorRing {
              visible: page.focused === fanPicker
              baseRadius: Style.cornerRadius
              foreground: page.fg
              accent: page.accent
            }

            Row {
              id: pickerRow
              width: parent.width

              Repeater {
                id: fanRepeater
                model: page.fansAlive ? page.columns : []

                Item {
                  id: fanCol
                  required property var modelData
                  required property int index
                  readonly property bool isPicked: index === page.pickedIndex
                  readonly property bool shares: !isPicked && modelData.hasCurve && String(modelData.role) === page.role
                  readonly property bool deaf: Fans.ignoresPwm(modelData)
                  readonly property bool retesting: Fans.retestRunning(page.fst, modelData.id)
                  readonly property var rpm: Fans.rpmParts(modelData)
                  readonly property bool hot: colMouse.containsMouse
                  readonly property bool last: index === page.columns.length - 1

                  width: fanPicker.width / Math.max(1, page.columns.length)
                  height: colStack.implicitHeight + Style.space(2)

                  MouseArea {
                    id: colMouse
                    width: parent.width - (fanCol.last ? 0 : Style.space(10))
                    height: parent.height
                    hoverEnabled: true
                    cursorShape: fanCol.modelData.hasCurve ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: page.pickFan(fanCol.index)
                  }
                  Tip {
                    visible: colMouse.containsMouse && text !== ""
                    text: Fans.fanTip(fanCol.modelData)
                  }

                  Column {
                    id: colStack
                    width: parent.width - Style.space(10)
                    spacing: Style.space(3)

                    Text {
                      width: parent.width
                      elide: Text.ElideRight
                      textFormat: Text.PlainText
                      text: fanCol.modelData.name
                      color: fanCol.isPicked || fanCol.shares || fanCol.hot ? page.fg : page.dim
                      font.family: page.sans
                      font.pixelSize: page.root.typeSmall
                      font.weight: fanCol.isPicked ? Font.DemiBold : Font.Normal
                    }
                    // "874 rpm"; "off" at rest, "stalled" (urgent) when it
                    // should spin.
                    Segments {
                      root: page.root
                      size: page.root.typeBody
                      parts: fanCol.rpm[1] !== "" ? [[fanCol.rpm[0], "n"], [fanCol.rpm[1], "w"]]
                        : [[fanCol.rpm[0], fanCol.modelData.stalled ? "u" : "w"]]
                      numberColor: fanCol.isPicked || fanCol.shares || fanCol.hot ? page.fg : Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.78)
                    }
                    // What a fan's curves follow is its tooltip; only a
                    // fault takes a line.
                    Text {
                      visible: fanCol.deaf
                      width: parent.width
                      elide: Text.ElideRight
                      textFormat: Text.PlainText
                      text: "ignores PWM"
                      color: page.dim
                      font.family: page.sans
                      font.pixelSize: page.typeHint
                    }
                    // Fans that ignored PWM: check again on demand
                    // (omarchy-fand also does this at every start, e.g.
                    // after a BIOS change).
                    ActionButton {
                      visible: fanCol.deaf
                      primary: false
                      compact: true
                      // The panel's plain secondary button; the glyph only
                      // turns while the re-test runs.
                      iconText: fanCol.retesting ? "󰑓" : ""
                      iconSpinning: fanCol.retesting
                      text: fanCol.retesting ? Fans.calibrationText(page.fst) : page.strings.t("fans.retest")
                      tooltipText: page.strings.t("fans.retest.tip")
                      foreground: page.fg
                      accent: page.accent
                      fontFamily: page.sans
                      enabled: !page.calibrating
                      hasCursor: page.focused === retestStop && retestStop.deafIds[retestStop.keyAt] === String(fanCol.modelData.id)
                      onClicked: page.retest(fanCol.modelData.id)
                    }
                  }
                }
              }
            }
          }

          // The re-test buttons of the fans that ignored PWM, one keyboard
          // stop (←/→ between them, Enter re-tests). The columns are
          // rebuilt with every status, so the stop keeps fan ids, not
          // delegates.
          QtObject {
            id: retestStop
            readonly property bool visible: pickerBlock.visible && curveBlock.visible
            readonly property var deafIds: page.fansAlive
              ? page.columns.filter(function(r) { return Fans.ignoresPwm(r) }).map(function(r) { return String(r.id) })
              : []
            property int keyIndex: 0
            readonly property int keyAt: Focus.clamp(keyIndex, deafIds.length)
            readonly property bool keyEnabled: deafIds.length > 0 && !page.calibrating
            function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, deafIds.length, dx) }
            function keyActivate() { if (keyAt >= 0) page.retest(deafIds[keyAt]) }
          }
        }

        Item { visible: page.tab !== null; width: 1; height: Style.space(14) }

        // "Speed % by CPU temperature ?          held 51 °C → 46 %": what
        // the chart plots (said once here: the y axis is fan speed %), the
        // curve's help behind the "?", and the live point. A role with two
        // curves names them in a small switch instead: "Speed % by
        // [CPU|GPU]".
        Item {
          visible: page.tab !== null
          x: Style.space(12)
          width: parent.width - Style.space(24)
          height: Math.max(Style.space(24), curveSwitch.visible ? curveSwitch.implicitHeight : 0)

          Row {
            id: ownerRow
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)
            Text {
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: Fans.headingAxis(page.fst, page.tab, curveSwitch.visible)
              color: page.fg
              font.family: page.sans
              font.pixelSize: page.root.typeSmall
            }
            Segmented {
              id: curveSwitch
              visible: page.sensorOptions.length > 1
              anchors.verticalCenter: parent.verticalCenter
              hasCursor: page.focused === curveSwitch
              options: page.sensorOptions
              value: page.tab ? page.tab.key : ""
              foreground: page.fg; accent: page.accent
              fontFamily: page.sans
              fontSize: Math.round(page.root.typeSmall * 0.92)
              onChanged: function(v) { page.pickSensor(v) }
              HoverHandler { id: switchHover }
              Tip {
                visible: switchHover.hovered && text !== ""
                text: page.followsText !== "" ? page.followsText + "." : ""
              }
            }
            // The curve's help: what a drag does here (it used to be a
            // line under the chart), what 0 % does, what the curve follows.
            HelpGlyph {
              anchors.verticalCenter: parent.verticalCenter
              text: page.curveHelp
            }
          }

          // The live operating point, "held 55 °C → 8 %": the temperature
          // the curve is read at (omarchy-fand's smoothed one, which is not
          // the sensor's instantaneous reading; the tooltip says so) and
          // the speed it sets there.
          Segments {
            id: liveReadout
            root: page.root
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            size: page.root.typeSmall
            // In BIOS mode no curve is in force: nothing to read off it.
            parts: page.biosMode ? [] : Fans.liveParts(page.fst, page.tab, curveEditor.shown)
            HoverHandler { id: liveHover }
            Tip {
              visible: liveHover.hovered && text !== ""
              text: Fans.liveTip(page.fst, page.tab)
            }
          }
        }

        Item { visible: page.tab !== null; width: 1; height: Style.space(8) }

        CurveEditor {
          id: curveEditor
          visible: page.tab !== null
          x: Style.space(4)
          width: parent.width - Style.space(22)
          height: Style.space(228)
          // The "Points" stop: ←/→ select, Enter moves (°C, then %), and
          // the readout over the point says which keys do what.
          hasCursor: page.focused === curveEditor
          keyWords: ({ select: page.strings.t("fans.curve.key.select"), temp: page.strings.t("fans.curve.key.temp"), duty: page.strings.t("fans.curve.key.duty") })
          points: page.tab ? page.tab.points : []
          currentTemp: page.tab ? Number((Fans.sensor(page.fst, page.tab.sensor) || {}).held) : NaN
          stopEnd: { var e = Fans.stopZoneEnd(page.tab ? page.tab.points : []); return e === null ? NaN : e }
          stopLabel: Fans.stopZoneLabel(page.fst, page.tab)
          foreground: page.fg
          accent: page.accent
          dataColor: page.root.dataColor
          labelColor: page.dim
          fontFamily: page.fontFamily
          sansFamily: page.sans
          handleFill: Qt.tint(Commons.Color.popups.background, page.root.wellFill)
          editable: page.fansAlive && !page.calibrating
          onEdited: function(points) { page.saveCurve(points) }
        }
      }
    }
  }

  // ---- sensors ----
  // Closed: the hottest reading (or one in trouble). Open: every sensor,
  // omarchy-fand's (the curve inputs) and the board's, two to a row.
  Item {
    visible: page.fansAlive
    width: parent.width
    height: sensorsSection.height

    Section {
      id: sensorsSection
      root: page.root
      width: parent.width
      name: page.strings.t("fans.sensors")
      summaryParts: Fans.sensorSummary(page.sensorList)
      info: page.strings.t("fans.sensors.info")
      hasCursor: page.focused === sensorsSection.header

      Grid {
        id: sensorGrid
        width: parent.width
        columns: 2
        columnSpacing: Style.space(24)
        rowSpacing: Style.space(8)
        Repeater {
          model: page.sensorList
          Item {
            id: sensorCell
            required property var modelData
            width: (sensorGrid.width - sensorGrid.columnSpacing) / 2
            height: Math.max(sensorName.implicitHeight, sensorValue.implicitHeight)
            Text {
              id: sensorName
              anchors.left: parent.left
              anchors.baseline: sensorValue.baseline
              textFormat: Text.PlainText
              text: sensorCell.modelData.label
              color: page.fg
              font.family: page.sans
              font.pixelSize: page.root.typeSmall
            }
            Text {
              anchors.left: sensorName.right
              anchors.leftMargin: Style.space(6)
              anchors.baseline: sensorValue.baseline
              visible: sensorCell.modelData.board
              textFormat: Text.PlainText
              text: page.strings.t("fans.sensors.board").toLowerCase()
              color: page.root.dim2
              font.family: page.sans
              font.pixelSize: page.typeHint
            }
            Segments {
              id: sensorValue
              root: page.root
              anchors.right: parent.right
              size: page.root.typeSmall
              parts: sensorCell.modelData.lost ? [["lost", "u"]]
                : isFinite(sensorCell.modelData.temp) ? [[String(Math.round(sensorCell.modelData.temp)), sensorCell.modelData.urgent ? "u" : "n"], ["°C", sensorCell.modelData.urgent ? "u" : "w"]]
                : [["—", "w"]]
            }
            HoverHandler { id: sensorHover }
            Tip {
              visible: sensorHover.hovered && text !== ""
              text: sensorCell.modelData.tip || ""
            }
          }
        }
      }
    }
  }

  // ---- calibrate, and the BIOS hand-over ----
  Item {
    visible: page.fansAlive
    width: parent.width
    height: Style.space(48)
    // The hairline sits in the gap above (the Section draws none below it).

    Rectangle {
      visible: !sensorsSection.expanded
      y: -page.spacing
      width: parent.width
      height: 1
      color: page.root.lineColor
    }
    HelpMark {
      y: -page.spacing
      text: page.strings.t("fans.calibrate.tip") + ". " + page.strings.t("fans.bios.info")
    }

    ActionButton {
      id: calibrateButton
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      // The panel's one outlined neutral button (as Add a rule, Stop):
      // no idle glyph, no colour of its own; the confirm step is words,
      // the glyph only turns while omarchy-fand measures.
      primary: false
      hasCursor: page.focused === calibrateButton
      iconText: page.calibrating ? "󰑓" : ""
      iconSpinning: page.calibrating
      text: page.calibrating
        ? Fans.calibrationText(page.fst)
        : page.strings.t(page.confirmCalibrate ? "fans.calibrate.confirm" : "fans.calibrate")
      tooltipText: page.strings.t("fans.calibrate.tip")
      foreground: page.fg
      accent: page.accent
      fontFamily: page.sans
      fontSize: page.root.typeSmall
      enabled: !page.calibrating
      onClicked: page.calibrate()
    }

    // The alternative to every curve: the BIOS runs the fans on its
    // own curve (then no tab is selected and the caption says so).
    Toggle {
      id: biosToggle
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      hasCursor: page.focused === biosToggle
      label: page.strings.t("fans.bios")
      checked: page.biosMode
      enabled: page.fansAlive && !page.calibrating
      foreground: page.fg; accent: page.accent
      fontFamily: page.sans
      fontSize: page.root.typeSmall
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
    font.family: page.sans
    font.pixelSize: page.typeHint
  }
}
