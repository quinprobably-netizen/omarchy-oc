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
// the profile grid dominates. Built-ins on one row (icon, name, a verdict
// word), the user's own under them, larger, with what they change; a
// click applies, the active one is outlined in accent with a ✓. Under the
// grid the active profile's test record and a Test action (the Test
// page); then four compact readouts (CPU, GPU, Fans, Memory), each a door
// to its page, and the Automation and Watchdog lines, doors to Safety.
//
// A profile that sets SMU power limits is a two-click apply while the
// stock table is unreadable (Model.armBeforeApply): those limits stay
// until reboot and Keep/Revert cannot undo them. The first click arms the
// tile (an urgent outline; the test line under the grid says why and asks
// for the second click, so nothing moves) for 6 s or until another tile
// is clicked; the second applies. Enter needs two presses too.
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

  readonly property var tiles: Model.profileTiles(st)
  readonly property var allTiles: tiles.builtins.concat(tiles.mine)
  readonly property var activeEntry: st ? Model.profileEntry(st, st.active) : null
  readonly property var testLine: Model.activeTestLine(st)
  // The test the active profile calls for: per core when it sets Curve
  // Optimizer (the Test page picks the same by default).
  readonly property string testKind: T.defaultKind(activeEntry ? activeEntry.tune : null)

  readonly property var cpu: Model.homeCpu(st)
  readonly property var gpu: Model.homeGpu(st, strings.t("gpu.idle"))
  readonly property var fans: Model.homeFans(st, fanCurve)
  readonly property var mem: Model.homeMemory(st)
  readonly property string held: Model.heldUntilReboot(st)
  readonly property var automation: Model.homeAutomation(st)
  readonly property var watchdog: Model.homeWatchdog(st)
  // The watchdog line's tooltip: its last trip in full ("2 h ago · CPU
  // 99 °C → Stock") and the kernel's error reports.
  readonly property string watchdogTip: {
    var trip = Auto.lastTrip(st ? st.watchdog : null, st ? st.time : null, Model.profileLabel)
    return [trip.state === "trip" ? trip.text : "", Model.healthTip(st)].filter(function(s) { return s !== "" }).join("\n")
  }

  // The profile waiting for its second click ("" for none).
  property string armed: ""

  spacing: 0

  // The active tile does nothing: applying it again changes nothing, and
  // for a risky profile it would reopen Keep/Revert.
  function applyTile(name) {
    var action = Model.tileAction(st, name, armed)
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

  // Esc disarms an armed tile before it closes the panel (Panel.qml).
  function cancel() {
    if (armed === "") return false
    armed = ""
    armTimer.stop()
    return true
  }

  // A readout's page: the rail pages directly, Memory as a sub-page
  // (its header offers "‹ Home").
  function openRow(door) {
    if (door === "memory") root.openPage("memory")
    else if (door === "automation") root.openPage("safety", { section: "automation" })
    else root.showPage(door)
  }
  function openTest() { root.openPage("test", { kind: page.testKind }) }

  onAliveChanged: if (!alive) { fanProfiles = null; armed = "" }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, ←/→ and Enter here) ----
  // The grid is one stop (←/→ walk the tiles in reading order, starting on
  // the active one); every other door is a stop of its own.
  property int cursor: -1
  readonly property var focusables: [heldLine, grid, testButton, cpuRow, gpuRow, fansRow, memRow, autoRow, watchdogRow]
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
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
    function keyActivate() { page.openRow(door) }

    implicitHeight: Style.space(58)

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
    Text {
      id: roLabel
      width: parent.width - roChevron.width - Style.space(6)
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: ro.label
      color: ro.hot ? page.fg : Qt.rgba(page.fg.r, page.fg.g, page.fg.b, 0.8)
      font.family: page.root.sansFamily
      font.pixelSize: page.root.typeSmall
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

  // The big figure and its small detail on one baseline: "52 °C  19 W  5273 MHz".
  component Figure: Item {
    property var reading: null
    implicitHeight: big.height
    Text {
      id: big
      textFormat: Text.PlainText
      text: parent.reading ? parent.reading.figure : "—"
      color: page.fg
      font.family: page.root.fontFamily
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

  // A door to another page, one line between hairlines: name left, what
  // it is set to and on/off right, a chevron.
  component DoorLine: Item {
    id: dl
    property string name: ""
    property string summary: ""
    property bool summaryUrgent: false
    property bool on: false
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
      Text {
        anchors.baseline: dlValue.baseline
        width: Math.min(implicitWidth, dl.width - dlName.width - dlValue.width - dlChevron.width - Style.space(40))
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: dl.summary
        color: dl.summaryUrgent ? page.urgent : dl.hot ? page.fg : page.dim
        font.family: page.root.sansFamily
        font.pixelSize: page.root.typeSmall
      }
      Text {
        id: dlValue
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: page.strings.t(dl.on ? "home.on" : "home.off")
        color: dl.on ? page.accent : page.dim
        font.family: page.root.fontFamily
        font.pixelSize: page.root.typeSmall
        font.weight: Font.Medium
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

  // One tile of the grid; `offset` is where its list starts in the
  // grid's keyboard order.
  component GridTile: ProfileTile {
    required property var modelData
    required property int index
    property int offset: 0
    root: page.root
    icon: modelData.icon
    label: modelData.label
    verdictKind: modelData.verdict.kind
    verdictText: modelData.verdict.text
    changeItems: modelData.changeItems
    active: modelData.on
    armed: page.armed !== "" && page.armed === modelData.name
    hasCursor: page.focused === grid && grid.keyAt === offset + index
    tooltipText: Model.profileTileTip(modelData, Model.armBeforeApply(page.st, modelData.name), grid.tipWords)
    onClicked: page.applyTile(modelData.name)
  }

  // ---- header ----
  // No figure on the right: Home's headline is the grid itself.
  PageHeader {
    root: page.root
    width: parent.width
    title: page.strings.t("home.title")
    caption: page.st ? "" : page.strings.t("overview.offline")
  }

  Item { width: 1; height: Style.space(14) }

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

  // ---- the profile grid ----
  Column {
    id: grid
    visible: page.alive
    width: parent.width
    spacing: Style.space(8)

    // One keyboard stop: it starts on the active profile, ←/→ walk the
    // tiles (built-ins, then the user's), Enter applies the focused one.
    property int keyIndex: 0
    readonly property int keyCount: page.allTiles.length
    readonly property bool keyEnabled: keyCount > 0
    readonly property int keyAt: Focus.clamp(keyIndex, keyCount)
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, keyCount, dx) }
    function keyActivate() { if (keyAt >= 0) page.applyTile(page.allTiles[keyAt].name) }
    function keyEnter() {
      for (var i = 0; i < page.allTiles.length; i++) if (page.allTiles[i].on) keyIndex = i
    }

    readonly property var tipWords: ({
      active: page.strings.t("profiles.active"),
      crashed: page.strings.t("profiles.crashed"),
      neverkept: page.strings.t("profiles.neverkept").arg(page.st && page.st.confirm_seconds ? page.st.confirm_seconds : 20),
      armed: page.strings.t("profiles.armed.tip")
    })

    Row {
      id: builtinRow
      spacing: Style.space(8)
      readonly property int n: Math.max(1, page.tiles.builtins.length)
      readonly property real cell: (grid.width - (n - 1) * spacing) / n
      Repeater {
        model: page.tiles.builtins
        GridTile { width: builtinRow.cell }
      }
    }

    Grid {
      id: mineGrid
      visible: page.tiles.mine.length > 0
      columns: 2
      spacing: Style.space(8)
      readonly property real cell: (grid.width - spacing) / 2
      Repeater {
        model: page.tiles.mine
        GridTile { width: mineGrid.cell; offset: page.tiles.builtins.length }
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(14) }

  // ---- the active profile's test record, and the Test action ----
  // While a tile is armed this line says what its second click does.
  Item {
    id: proof
    visible: page.alive
    width: parent.width
    implicitHeight: Math.max(proofText.implicitHeight, testButton.height)

    Column {
      id: proofText
      anchors.left: parent.left
      anchors.right: testButton.left
      anchors.rightMargin: Style.space(12)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)
      Text {
        width: parent.width
        wrapMode: Text.Wrap
        maximumLineCount: 2
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: page.armed !== ""
          ? page.strings.t("home.armed").arg(Model.plain(Model.profileLabel(page.armed)))
          : page.testLine.text
        color: page.armed !== "" || page.testLine.state === "fail" ? page.urgent : page.fg
        font.family: page.root.sansFamily
        font.pixelSize: page.root.typeSmall
      }
      Text {
        visible: page.armed === "" && text !== ""
        width: parent.width
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: page.testLine.hint
        color: page.dim
        font.family: page.root.sansFamily
        font.pixelSize: page.root.typeSmall
      }
    }

    // An accent outline, not a fill: the grid holds the page's one
    // primary action (switching), this one opens a page.
    Rectangle {
      id: testButton
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: testLabel.implicitWidth + Style.space(24)
      height: testLabel.implicitHeight + Style.space(12)
      radius: Style.cornerRadius
      color: testMouse.containsMouse ? Qt.rgba(page.accent.r, page.accent.g, page.accent.b, 0.12) : "transparent"
      border.width: 1
      border.color: Qt.rgba(page.accent.r, page.accent.g, page.accent.b, testMouse.containsMouse ? 0.9 : 0.6)
      scale: testMouse.pressed ? page.root.pressScale : 1
      Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
      function keyActivate() { page.openTest() }

      CursorRing { visible: page.focused === testButton; baseRadius: testButton.radius; foreground: page.fg; accent: page.accent }
      Row {
        id: testLabel
        anchors.centerIn: parent
        spacing: Style.space(6)
        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: String.fromCodePoint(0xF0093)  // 󰂓 flask
          color: page.accent
          font.family: page.root.fontFamily
          font.pixelSize: page.root.typeSmall
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: page.strings.t(page.testKind === "cpu-per-core" ? "home.test.percore" : "home.test")
          color: page.accent
          font.family: page.root.sansFamily
          font.pixelSize: page.root.typeSmall
        }
      }
      MouseArea {
        id: testMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: page.openTest()
        Controls.ToolTip.visible: containsMouse
        Controls.ToolTip.delay: 400
        Controls.ToolTip.text: page.strings.t("home.test.tip")
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(16) }
  Rectangle { visible: page.alive; width: parent.width; height: 1; color: page.root.lineColor }
  Item { visible: page.alive; width: 1; height: Style.space(16) }

  // ---- live readouts ----
  Grid {
    id: readouts
    visible: page.alive
    width: parent.width
    columns: 2
    columnSpacing: Style.space(24)
    rowSpacing: Style.space(16)
    readonly property real cell: (width - columnSpacing) / 2

    Readout {
      id: cpuRow
      width: readouts.cell
      label: page.strings.t("home.cpu")
      door: "cpu"
      tip: Model.tilePeaks(page.st, "cpu").tip
      hasCursor: page.focused === cpuRow
      Figure { width: parent.width; reading: page.cpu }
    }
    Readout {
      id: gpuRow
      width: readouts.cell
      label: page.gpu.label
      door: "gpu"
      tip: Model.tilePeaks(page.st, "gpu").tip
      hasCursor: page.focused === gpuRow
      Figure { width: parent.width; reading: page.gpu }
    }
    Readout {
      id: fansRow
      width: readouts.cell
      label: page.strings.t("home.fans")
      door: "fans"
      tip: [page.fans.tip, Model.tilePeaks(page.st, "fans").tip].filter(function(s) { return s !== "" }).join("\n")
      hasCursor: page.focused === fansRow
      Figure { width: parent.width; reading: page.fans }
    }
    Readout {
      id: memRow
      width: readouts.cell
      label: page.strings.t("home.memory")
      door: "memory"
      hasCursor: page.focused === memRow
      Column {
        width: parent.width
        y: Style.space(2)
        spacing: Style.space(7)
        Repeater {
          model: page.mem
          Item {
            id: memLine
            required property var modelData
            required property int index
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
              x: Style.space(46)
              anchors.verticalCenter: parent.verticalCenter
              width: Math.max(0, memFig.x - x - Style.space(10))
              height: Math.max(3, Style.space(4))
              radius: height / 2
              color: page.root.restFill
              Rectangle {
                width: parent.width * (memLine.modelData.frac || 0)
                height: parent.height
                radius: parent.radius
                color: page.root.dataColor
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
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(20) }

  // ---- automation and watchdog (doors to Safety) ----
  DoorLine {
    id: autoRow
    visible: page.alive
    width: parent.width
    name: page.strings.t("home.automation")
    summary: page.automation.summary
    on: page.automation.on
    door: "automation"
    tip: page.strings.t("home.automation.tip")
    hasCursor: page.focused === autoRow
  }
  DoorLine {
    id: watchdogRow
    visible: page.alive
    width: parent.width
    name: page.strings.t("home.watchdog")
    summary: page.watchdog.summary
    summaryUrgent: page.watchdog.urgent
    on: page.watchdog.on
    door: "safety"
    tip: page.watchdogTip
    hasCursor: page.focused === watchdogRow
  }
}
