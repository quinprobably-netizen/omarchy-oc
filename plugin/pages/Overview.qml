import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/fans.js" as Fans
import "../lib/focus.js" as Focus
import "../lib/test.js" as T
import "../lib/auto.js" as Auto
import "../components"

// Home (the A+B design): the owner's daily task is switching profile, so
// the profile list dominates. The header is one plain sentence on where
// things stand, the profile's name as the title: "Perf active", "Max
// active · not kept · untested" (only a risky profile carries test
// words; the automation is the Safety line's). Then one row per
// profile (components/ProfileRow.qml, Model.profileRows), the built-ins
// then the owner's own under "Yours": icon, name, what it does ("full
// speed · Cool curve"), and on the right "active" or, on a risky one,
// "risky · untested" / "risky · ✓ 2 min short" / "risky · ✗ failed", with
// a second dim line saying what applying it does ("20 s to keep or revert
// · PPT stays until reboot"). A click applies; the active row is filled
// and outlined in accent. Under the list four
// compact readouts (CPU and GPU with their bare draw, "14 W"; CPU fan;
// Memory: the RAM's bar and the machine's memory test, "6400 MT/s ·
// untested"; the second pair the same height), each a door to its page,
// their marks neutral (the RAM bar in dim: accent is for state only);
// the Safety line, a door to Safety ("Watchdog on · Automation off",
// "Automation: 2 rules"); and the Stability test line, a door to the Test
// page (on the active profile's own test, per core for a Curve Optimizer
// profile) with the ACTIVE profile's test state on its right
// (Model.homeTestSummary): a risky one's own verdict ("co-test · per-core
// untested", "Max · ✓ 30 min · 2 h ago"), a safe one's "Perf: no test
// needed · memory untested" (the memory part until the memory test
// passed: never a false all-clear).
//
// A profile that sets SMU power limits is a two-click apply while the
// stock table is unreadable (Model.armBeforeApply): those limits stay
// until reboot and Keep/Revert cannot undo them. The first click arms the
// row (an urgent outline; its second line turns urgent and asks for the
// second click) for 6 s or until another row is clicked; the second
// applies. Enter needs two presses too.
//
// Keyboard: the list is one Tab stop; it starts on the active row, ↑/↓
// (and ←/→) walk the rows, Enter applies the focused one.
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, not on `alive`: the two are
  // not re-evaluated in a fixed order on disconnect (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property color accent: root.accent
  readonly property color urgent: root.urgent
  // The fourth type size: the "Yours" group label.
  readonly property int typeCaption: Style.font.caption

  // omarchy-fand's profiles ({id, label}), asked once per panel open and
  // again now and then: the Fans readout names the curve in force as the
  // Fans page does.
  property var fanProfiles: null
  readonly property string fanCurve: {
    if (!st || !st.fans || !fanProfiles) return ""
    var opts = Fans.profileOptions({ profiles: fanProfiles })
    for (var i = 0; i < opts.length; i++) if (opts[i].value === String(st.fans.profile)) return opts[i].label
    return ""
  }

  readonly property var rows: Model.profileRows(st, strings.t)
  readonly property var allRows: rows.builtins.concat(rows.mine)
  readonly property var activeEntry: st ? Model.profileEntry(st, st.active) : null
  // The Stability test line's summary and tooltip: the active profile's,
  // the memory test's verdict after a safe one.
  readonly property var testState: Model.homeTestSummary(st, strings.t, memTest.state)
  // The test the active profile calls for: per core when it sets Curve
  // Optimizer (the Test page picks the same by default).
  readonly property string testKind: T.defaultKind(activeEntry ? activeEntry.tune : null)

  readonly property var cpu: Model.homeCpu(st)
  readonly property var gpu: Model.homeGpu(st, strings.t("gpu.idle"))
  readonly property var fans: Model.homeFans(st, fanCurve)
  readonly property var mem: Model.homeMemory(st)
  // The machine's memory test under the RAM bar (a BIOS setting, not a
  // profile's): "6400 MT/s · untested" and "· partial" dim (no fault),
  // "✓ passed", "✗ failed" in urgent (T.homeMemTest).
  readonly property var memTest: T.homeMemTest(st, {
    untested: strings.t("home.memory.untested"), partial: strings.t("home.memory.partial"),
    pass: strings.t("home.memory.passed"), fail: strings.t("home.memory.failed")
  })
  // The memory test's line in full, the Memory page's words, for the
  // readout's tooltip.
  readonly property string memTip: T.memTestLine(st, {
    pass: strings.t("memory.test.pass"), partial: strings.t("memory.test.partial"), fail: strings.t("memory.test.fail"),
    coverage: strings.t("memory.test.coverage"), retest: strings.t("memory.test.retest"), when: strings.t("memory.test.when"),
    none: strings.t("memory.test.none"), noneBare: strings.t("memory.test.none.bare")
  }).text
  readonly property string held: Model.heldUntilReboot(st)
  readonly property var safety: Model.homeSafety(st, strings.t, strings.tn)
  // The Safety line's tooltip: the watchdog's last trip in full ("Last
  // tripped 2 h ago · CPU 99 °C → Stock"), the kernel's error reports,
  // and what the page holds.
  readonly property string safetyTip: {
    var trip = Auto.lastTrip(st ? st.watchdog : null, st ? st.time : null, Model.profileLabel)
    return [trip.state === "trip" ? strings.t("safety.watchdog.tripped").arg(trip.text) : "", Model.healthTip(st), strings.t("home.safety.tip")]
      .filter(function(s) { return s !== "" }).join("\n")
  }
  // Home's header: the state sentence laid out (Model.homeHead).
  readonly property var head: Model.homeHead(st, strings.t)

  // The profile waiting for its second click ("" for none).
  property string armed: ""

  spacing: 0

  // The active row does nothing: applying it again changes nothing, and
  // for a risky profile it would reopen Keep/Revert.
  function applyRow(name) {
    var action = Model.rowAction(st, name, armed)
    if (action === "arm") {
      armed = name
      armTimer.restart()
      return
    }
    armed = ""
    armTimer.stop()
    if (action === "apply") root.applyProfile(name)
  }

  Timer { id: armTimer; interval: 6000; onTriggered: page.armed = "" }

  // Esc disarms an armed row before it closes the panel (Panel.qml).
  function cancel() {
    if (armed === "") return false
    armed = ""
    armTimer.stop()
    return true
  }

  // A readout's page: the rail pages directly, Memory and Test as
  // sub-pages (their header offers "‹ Home"); Test on the active
  // profile's own test.
  function openRow(door) {
    if (door === "test") openTest()
    else if (door === "memory") root.openPage(door)
    else root.showPage(door)
  }
  function openTest() { root.openPage("test", { kind: page.testKind }) }

  onAliveChanged: if (!alive) { fanProfiles = null; armed = "" }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, the arrows and Enter here) ----
  // The list is one stop (↑/↓ and ←/→ walk the rows, starting on the
  // active one); every other door is a stop of its own.
  property int cursor: -1
  readonly property var focusables: [heldLine, list, cpuRow, gpuRow, fansRow, memRow, safetyRow, testRow]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  // ↑/↓ (Panel.qml asks before it walks the rail): true when the focused
  // control took the key, the list moving its row (it stops at its ends).
  function stepFocusedVertical(dy) {
    if (focused !== list) return false
    list.keyStep(dy)
    return true
  }
  function activate() { Focus.activate(focused) }

  Timer {
    interval: 30000
    repeat: true
    triggeredOnStart: true
    running: page.alive && page.root.opened
    onTriggered: page.fetchFanProfiles()
  }

  function fetchFanProfiles() {
    root.client.request("fans", { req: { cmd: "status" } }, function(ok, r) {
      if (!page) return
      page.fanProfiles = ok && r && typeof r === "object" && Array.isArray(r.profiles) ? r.profiles : null
    })
  }

  // ---- shared pieces ----

  // 󰅂, the trailing mark of every door.
  component Chevron: Text {
    property bool hot: false
    textFormat: Text.PlainText
    text: String.fromCodePoint(0xF0142)
    color: hot ? page.fg : page.dim
    font.family: page.root.fontFamily
    font.pixelSize: page.root.typeSmall
  }

  // A hover fill that reaches `wellBleed` past the column on each side, as
  // a Section header's does.
  component HoverFill: Rectangle {
    property bool shown: false
    x: -page.root.wellBleed
    width: parent.width + 2 * page.root.wellBleed
    height: parent.height
    radius: Style.cornerRadius
    color: shown ? page.root.restFill : "transparent"
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
  }

  // A compact readout: its name and a chevron on top, the content under.
  component Readout: Item {
    id: ro
    property string label: ""
    property string door: ""
    property string tip: ""
    property bool hasCursor: false
    default property alias content: body.data
    readonly property bool hot: roMouse.containsMouse || hasCursor
    // Where the content starts, under the name.
    readonly property real bodyY: body.y
    function keyActivate() { page.openRow(door) }

    implicitHeight: Style.space(60)

    // Inside the column's bleed, so the right column's ring is not clipped.
    Item {
      x: -Style.space(5)
      y: -Style.space(6)
      width: parent.width + Style.space(10)
      height: parent.height + Style.space(10)
      Rectangle {
        anchors.fill: parent
        radius: Style.cornerRadius
        color: roMouse.containsMouse ? page.root.restFill : "transparent"
        Behavior on color { ColorAnimation { duration: Style.duration(120) } }
      }
      CursorRing { visible: ro.hasCursor; baseRadius: Style.cornerRadius; foreground: page.fg; accent: page.accent }
    }
    // The name at the row-name tier, as "Safety" and "Stability test".
    Text {
      id: roLabel
      width: parent.width - roChevron.width - Style.space(6)
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: ro.label
      color: page.fg
      font.family: page.root.sansFamily
      font.pixelSize: page.root.typeBody
    }
    Chevron { id: roChevron; anchors.right: parent.right; anchors.verticalCenter: roLabel.verticalCenter; hot: ro.hot }
    Item {
      id: body
      y: roLabel.height + Style.space(6)
      width: parent.width
      height: parent.height - y
    }
    MouseArea {
      id: roMouse
      anchors.fill: parent
      anchors.margins: -Style.space(6)
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: page.openRow(ro.door)
      Controls.ToolTip.visible: containsMouse && ro.tip !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: ro.tip
    }
  }

  // The big figure and its small detail on one baseline: "52 °C  17 / 88 W".
  // A word in the figure's place (a resting fan's "off") is in the sans.
  // A reading's `sub` (the CPU's clock per core type, the GPU's clock and
  // VRAM temperature) is a small line under it.
  component Figure: Item {
    property var reading: null
    readonly property string figureText: reading ? String(reading.figure) : "—"
    readonly property var subParts: reading && reading.sub ? reading.sub : []
    readonly property real subHeight: subParts.length ? subLine.height : 0
    implicitHeight: big.height + subHeight
    Segments {
      id: subLine
      visible: parent.subParts.length > 0
      y: big.height
      root: page.root
      size: page.root.typeSmall
      maxWidth: parent.width
      parts: parent.subParts
    }
    Text {
      id: big
      textFormat: Text.PlainText
      text: parent.figureText
      color: page.fg
      font.family: /[A-Za-z]/.test(parent.figureText) ? page.root.sansFamily : page.root.fontFamily
      font.pixelSize: page.root.typeTitle
      font.weight: Font.DemiBold
    }
    Segments {
      x: big.width + Style.space(5)
      y: big.baselineOffset - baselineOffset
      root: page.root
      size: page.root.typeSmall
      maxWidth: Math.max(0, parent.width - x)
      parts: parent.reading ? [[parent.reading.unit, "w"]].concat(parent.reading.detail) : []
    }
  }

  // A door to another page, one line between hairlines: name left; on the
  // right an urgent alert (if any), what it is set to (`summary`, or
  // Segments `parts` for one with figures), a chevron.
  component DoorLine: Item {
    id: dl
    property string name: ""
    property string summary: ""
    property var parts: []
    property string alert: ""
    property string door: ""
    property string tip: ""
    property bool hasCursor: false
    readonly property bool hot: dlMouse.containsMouse || hasCursor
    function keyActivate() { page.openRow(door) }

    implicitHeight: Style.space(44)

    HoverFill { y: 1; height: parent.height - 1; shown: dlMouse.containsMouse }
    Rectangle { width: parent.width; height: 1; color: page.root.lineColor }
    Item {
      x: -page.root.wellBleed + Style.space(3)
      y: Style.space(4)
      width: parent.width + 2 * page.root.wellBleed - 2 * Style.space(3)
      height: parent.height - Style.space(8)
      CursorRing { visible: dl.hasCursor; baseRadius: Style.cornerRadius; foreground: page.fg; accent: page.accent }
    }
    Text {
      id: dlName
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: dl.name
      color: page.fg
      font.family: page.root.sansFamily
      font.pixelSize: page.root.typeBody
    }
    Row {
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(10)
      // The alert keeps its room; the summary gives way (elides) first.
      Row {
        id: dlSummary
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(4)
        readonly property real room: Math.max(0, dl.width - dlName.width - dlChevron.width - Style.space(40))
        Text {
          id: dlAlert
          visible: dl.alert !== ""
          width: Math.min(implicitWidth, dlSummary.room)
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: dl.alert
          color: page.urgent
          font.family: page.root.sansFamily
          font.pixelSize: page.root.typeSmall
        }
        Segments {
          readonly property var shown: dl.parts.length ? dl.parts : dl.summary !== "" ? [[dl.summary, "w"]] : []
          visible: shown.length > 0
          anchors.verticalCenter: parent.verticalCenter
          root: page.root
          size: page.root.typeSmall
          maxWidth: Math.max(0, dlSummary.room - (dlAlert.visible ? dlAlert.width + dlSummary.spacing : 0))
          parts: (dl.alert !== "" ? [["·", "w"]] : []).concat(shown)
          wordColor: dl.hot ? page.fg : page.dim
        }
      }
      Chevron { id: dlChevron; anchors.verticalCenter: parent.verticalCenter; hot: dl.hot }
    }
    MouseArea {
      id: dlMouse
      x: -page.root.wellBleed
      width: parent.width + 2 * page.root.wellBleed
      height: parent.height
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: page.openRow(dl.door)
      Controls.ToolTip.visible: containsMouse && dl.tip !== ""
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: dl.tip
    }
  }

  // One row of the list; `offset` is where its group starts in the
  // list's keyboard order.
  component ListRow: ProfileRow {
    required property var modelData
    required property int index
    property int offset: 0
    width: list.width
    root: page.root
    icon: modelData.icon
    label: modelData.label
    effect: modelData.effect
    stateParts: modelData.state
    note: modelData.note
    armedNote: page.strings.t("home.row.armed")
    active: modelData.on
    armed: page.armed !== "" && page.armed === modelData.name
    hasCursor: page.focused === list && list.keyAt === offset + index
    tooltipText: Model.profileRowTip(modelData, list.tipWords)
    onClicked: page.applyRow(modelData.name)
  }

  // ---- header ----
  // Offline, the plain page header; else the state sentence is the
  // header: the active profile's name at the title's place and size,
  // "active" in accent after it, then what else holds for that profile
  // ("· kept · ✓ 30 min", dim). The automation is the Safety line's.
  PageHeader {
    visible: !page.alive || page.head.name === ""
    root: page.root
    width: parent.width
    title: page.strings.t("home.title")
    caption: page.st ? "" : page.strings.t("overview.offline")
  }

  Item {
    id: headLine
    visible: page.alive && page.head.name !== ""
    width: parent.width
    implicitHeight: headName.implicitHeight + Style.space(16)

    Text {
      id: headName
      width: Math.min(implicitWidth, parent.width * 0.5)
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: page.head.name
      color: page.fg
      font.family: page.root.sansFamily
      font.pixelSize: page.root.typeTitle
      font.weight: Font.DemiBold
    }
    Text {
      id: headWord
      x: headName.width + Style.space(8)
      anchors.baseline: headName.baseline
      textFormat: Text.PlainText
      text: page.head.word
      color: page.accent
      font.family: page.root.sansFamily
      font.pixelSize: page.root.typeBody
    }
    Segments {
      x: headWord.x + headWord.width + Style.space(6)
      y: headName.baselineOffset - baselineOffset
      visible: page.head.detail.length > 0
      root: page.root
      size: page.root.typeSmall
      maxWidth: Math.max(0, parent.width - x)
      parts: page.head.detail
    }
  }

  // ---- limits held until reboot (a door to the CPU page) ----
  // The SMU keeps an earlier profile's limits when their stock values
  // could not be read back (no PM table): the grid's "Stock" would lie.
  Item {
    id: heldLine
    visible: page.alive && page.held !== ""
    width: parent.width
    implicitHeight: heldText.implicitHeight + Style.space(12)
    function keyActivate() { page.root.showPage("cpu") }

    HoverFill { y: -Style.space(4); height: parent.height - Style.space(4); shown: heldMouse.containsMouse }
    Item {
      x: -Style.space(4); y: -Style.space(4)
      width: parent.width + Style.space(8); height: parent.height - Style.space(4)
      CursorRing { visible: page.focused === heldLine; foreground: page.fg; accent: page.accent }
    }
    Text {
      id: heldText
      anchors.left: parent.left
      anchors.right: heldChevron.left
      anchors.rightMargin: Style.space(6)
      wrapMode: Text.Wrap
      textFormat: Text.PlainText
      text: Model.HELD_MARK + " " + page.strings.t("overview.reboot").arg(page.held)
      color: page.urgent
      font.family: page.root.sansFamily
      font.pixelSize: page.root.typeSmall
    }
    Chevron { id: heldChevron; anchors.right: parent.right; anchors.top: heldText.top; hot: heldMouse.containsMouse }
    MouseArea {
      id: heldMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: page.root.showPage("cpu")
      Controls.ToolTip.visible: containsMouse
      Controls.ToolTip.delay: 400
      Controls.ToolTip.text: page.strings.t("overview.reboot.tip")
    }
  }

  // ---- the profile list ----
  // One row a profile: the built-ins, then the owner's own under "Yours".
  Column {
    id: list
    visible: page.alive
    width: parent.width

    // One keyboard stop: it starts on the active profile, ↑/↓ (and ←/→)
    // walk the rows (built-ins, then the owner's), Enter applies the
    // focused one.
    property int keyIndex: 0
    readonly property int keyCount: page.allRows.length
    readonly property bool keyEnabled: keyCount > 0
    readonly property int keyAt: Focus.clamp(keyIndex, keyCount)
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, keyCount, dx) }
    function keyActivate() { if (keyAt >= 0) page.applyRow(page.allRows[keyAt].name) }
    function keyEnter() {
      for (var i = 0; i < page.allRows.length; i++) if (page.allRows[i].on) keyIndex = i
    }

    readonly property var tipWords: ({
      active: page.strings.t("profiles.active"),
      crashed: page.strings.t("profiles.crashed"),
      neverkept: page.strings.t("profiles.neverkept").arg(page.st && page.st.confirm_seconds ? page.st.confirm_seconds : 20),
      armed: page.strings.t("profiles.armed.tip")
    })

    Repeater {
      model: page.rows.builtins
      ListRow {}
    }
    // "Yours": the owner's own profiles, names as typed.
    Item {
      visible: page.rows.mine.length > 0
      width: parent.width
      height: Style.space(30)
      Text {
        x: Style.space(10)
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(5)
        textFormat: Text.PlainText
        text: page.strings.t("home.yours")
        color: page.root.dim2
        font.family: page.root.sansFamily
        font.pixelSize: page.typeCaption
        font.capitalization: Font.AllUppercase
        font.letterSpacing: 1
      }
    }
    Repeater {
      model: page.rows.mine
      ListRow { offset: page.rows.builtins.length }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(18) }

  // ---- live readouts ----
  Grid {
    id: readouts
    visible: page.alive
    width: parent.width
    columns: 2
    columnSpacing: Style.space(24)
    rowSpacing: Style.space(16)
    readonly property real cell: (width - columnSpacing) / 2
    // The second pair (CPU fan, Memory) one height: the taller content
    // (the Memory card's bar and test line), so their hover fills and
    // cursor rings match.
    readonly property real lowerHeight: Math.max(Style.space(60),
      Math.max(fansFigure.implicitHeight, memRows.y + memRows.implicitHeight) + fansRow.bodyY + Style.space(6))

    Readout {
      id: cpuRow
      width: readouts.cell
      label: page.strings.t("home.cpu")
      door: "cpu"
      tip: Model.tilePeaks(page.st, "cpu").tip
      hasCursor: page.focused === cpuRow
      // Taller by the clock line under a figure, when there is one: the
      // pair one height, as the lower pair.
      implicitHeight: Style.space(60) + Math.max(cpuFigure.subHeight, gpuFigure.subHeight)
      Figure { id: cpuFigure; width: parent.width; reading: page.cpu }
    }
    Readout {
      id: gpuRow
      width: readouts.cell
      label: page.gpu.label
      door: "gpu"
      tip: Model.tilePeaks(page.st, "gpu").tip
      hasCursor: page.focused === gpuRow
      implicitHeight: Style.space(60) + Math.max(cpuFigure.subHeight, gpuFigure.subHeight)
      Figure { id: gpuFigure; width: parent.width; reading: page.gpu }
    }
    Readout {
      id: fansRow
      width: readouts.cell
      label: page.strings.t("home.fans")
      door: "fans"
      tip: [page.fans.tip, Model.tilePeaks(page.st, "fans").tip].filter(function(s) { return s !== "" }).join("\n")
      hasCursor: page.focused === fansRow
      implicitHeight: readouts.lowerHeight
      Figure { id: fansFigure; width: parent.width; reading: page.fans }
    }
    Readout {
      id: memRow
      width: readouts.cell
      label: page.strings.t("home.memory")
      door: "memory"
      tip: page.memTip
      hasCursor: page.focused === memRow
      implicitHeight: readouts.lowerHeight
      // The RAM's bar (a name column, the track, the figure right
      // aligned), then the memory test's state on a line of its own. The
      // VRAM's use is the GPU card's and page's.
      Column {
        id: memRows
        readonly property real figureWidth: {
          var w = 0
          for (var i = 0; i < memRepeater.count; i++) {
            var line = memRepeater.itemAt(i)
            if (line) w = Math.max(w, line.figureWidth)
          }
          return Math.ceil(w)
        }
        readonly property real trackX: Style.space(46)
        readonly property real trackWidth: Math.max(0, width - trackX - figureWidth - Style.space(10))
        width: parent.width
        y: Style.space(2)
        spacing: Style.space(7)
        Repeater {
          id: memRepeater
          model: page.mem
          Item {
            id: memLine
            required property var modelData
            required property int index
            readonly property real figureWidth: memFig.implicitWidth
            width: parent.width
            height: memLabel.implicitHeight
            Text {
              id: memLabel
              textFormat: Text.PlainText
              text: memLine.modelData.label
              color: page.dim
              font.family: page.root.sansFamily
              font.pixelSize: page.root.typeSmall
            }
            Rectangle {
              visible: memLine.modelData.frac !== null
              x: memRows.trackX
              anchors.verticalCenter: parent.verticalCenter
              width: memRows.trackWidth
              height: Math.max(3, Style.space(4))
              radius: height / 2
              color: page.root.restFill
              Rectangle {
                width: parent.width * (memLine.modelData.frac || 0)
                height: parent.height
                radius: parent.radius
                // A data mark: neutral, as on the Memory page (DECISION LOG).
                color: page.dim
              }
            }
            Segments {
              id: memFig
              anchors.right: parent.right
              y: memLabel.baselineOffset - baselineOffset
              root: page.root
              size: page.root.typeSmall
              // From the page's array, not modelData: a Repeater hands nested
              // arrays over as sequences, which Segments does not read.
              parts: page.mem[memLine.index] ? page.mem[memLine.index].parts : []
            }
          }
        }
        // "6400 MT/s · untested": the speed mono, the verdict word dim
        // while untested or partial, fg once passed, urgent on a fail (the
        // only warning: DECISION LOG).
        Row {
          id: memTestLine
          spacing: memSpeed.spacing
          Segments {
            id: memSpeed
            visible: page.memTest.parts.length > 0
            root: page.root
            size: page.root.typeSmall
            parts: page.memTest.parts
          }
          Text {
            anchors.baseline: memSpeed.visible ? memSpeed.baseline : undefined
            textFormat: Text.PlainText
            text: page.memTest.word
            color: page.memTest.state === "fail" ? page.urgent : page.memTest.state === "pass" ? page.fg : page.dim
            font.family: page.root.sansFamily
            font.pixelSize: page.root.typeSmall
          }
        }
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(20) }

  // ---- Safety (a door to the Safety page) ----
  DoorLine {
    id: safetyRow
    visible: page.alive
    width: parent.width
    name: page.strings.t("home.safety")
    summary: page.safety.summary
    alert: page.safety.alert
    door: "safety"
    tip: page.safetyTip
    hasCursor: page.focused === safetyRow
  }

  // ---- Stability test (a door to the Test page, as a sub-page) ----
  DoorLine {
    id: testRow
    visible: page.alive
    width: parent.width
    name: page.strings.t("home.stability")
    parts: page.testState.parts
    door: "test"
    tip: [page.testState.tip, page.strings.t("home.stability.tip")].filter(function(s) { return s !== "" }).join("\n")
    hasCursor: page.focused === testRow
  }
}
