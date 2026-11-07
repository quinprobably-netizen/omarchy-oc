import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import "../Model.js" as Model
import "../lib/fans.js" as Fans
import "../lib/focus.js" as Focus
import "../lib/test.js" as T
import "../lib/auto.js" as Auto
import "../components"

// Home ("glance + health well"): the owner's daily task is switching
// profile, so the profile list leads; under it what the machine is doing
// and whether anything needs attention.
//
//   Profiles                              the title, as every page's
//   Stock active · Automation off         one dim line on where things
//                                         stand (Model.homeSubtitle: "Max
//                                         active · reverting in 14 s · …")
//   the list                              one fixed-height row a profile
//                                         (components/ProfileRow.qml,
//                                         Model.profileRows), the built-ins
//                                         then the owner's own under
//                                         "Yours": icon, name, what it does,
//                                         on the right "active" or "risky ·
//                                         untested"; the active row filled
//                                         and outlined in accent, the only
//                                         one with a second line (its Keep
//                                         window); another risky row's
//                                         caveat is its tooltip (hover and
//                                         keyboard focus). A click applies.
//   CPU 󰅂  GPU 󰅂  CPU fan 󰅂  Memory 󰅂     four unboxed readout columns
//                                         (components/HomeReadout.qml,
//                                         Model.homeReadouts): a big figure,
//                                         a detail line, a neutral mini
//                                         trace over the daemon's history
//                                         (Memory: a neutral bar); each
//                                         opens its page (Memory as a
//                                         sub-page)
//   Health                                one well (components/
//                                         HealthRow.qml, Model.homeHealth):
//                                         the watchdog (a door to Safety),
//                                         then what needs a test: the
//                                         active profile's own, else the
//                                         memory's, each with a Test button
//                                         (the Test page on that test); a
//                                         failure or a trip in urgent; all
//                                         fine, the one watchdog line says
//                                         so ("never tripped · memory ✓
//                                         passed")
//
// A profile that sets SMU power limits is a two-click apply while the
// stock table is unreadable (Model.armBeforeApply): those limits stay
// until reboot and Keep/Revert cannot undo them. The first click arms the
// row (an urgent outline; in place of its effect what the second click
// does) for 6 s or until another row is clicked; the second applies.
// Enter needs two presses too.
//
// Keyboard: the list is one Tab stop; it starts on the active row, ↑/↓
// (and ←/→) walk the rows, Enter applies the focused one. Then each
// readout column, each Health line and its Test button are stops of their
// own.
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
  // again now and then: the CPU fan column names the curve in force as the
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
  // The test the active profile calls for: per core when it sets Curve
  // Optimizer (the Test page picks the same by default).
  readonly property string testKind: T.defaultKind(activeEntry ? activeEntry.tune : null)

  readonly property var subtitle: Model.homeSubtitle(st, strings.t, strings.tn)
  readonly property var readouts: Model.homeReadouts(st, strings.t, fanCurve)
  // The machine's memory test (a BIOS setting, not a profile's).
  readonly property var memVerdict: T.memVerdict(st)
  readonly property var health: Model.homeHealth(st, strings.t, strings.tn, memVerdict)
  // The memory test's line in full, the Memory page's words, for the
  // memory column's and the memory line's tooltips.
  readonly property string memTip: T.memTestLine(st, {
    pass: strings.t("memory.test.pass"), partial: strings.t("memory.test.partial"), fail: strings.t("memory.test.fail"),
    coverage: strings.t("memory.test.coverage"), retest: strings.t("memory.test.retest"), when: strings.t("memory.test.when"),
    none: strings.t("memory.test.none"), noneBare: strings.t("memory.test.none.bare")
  }).text
  readonly property string held: Model.heldUntilReboot(st)
  // The watchdog line's tooltip: its last trip in full ("Last tripped
  // 2 h ago · CPU 99 °C → Stock"), the kernel's error reports, and what
  // the Safety page holds.
  readonly property string safetyTip: {
    var trip = Auto.lastTrip(st ? st.watchdog : null, st ? st.time : null, Model.profileLabel)
    return [trip.state === "trip" ? strings.t("safety.watchdog.tripped").arg(trip.text) : "", Model.healthTip(st), strings.t("home.safety.tip")]
      .filter(function(s) { return s !== "" }).join("\n")
  }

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

  // A door's page: the rail pages directly, Memory and Test as sub-pages
  // (their header offers "‹ Home"); Test on the active profile's own test
  // or on the memory tab.
  function openDoor(door) {
    if (door === "test") openTest(page.testKind)
    else if (door === "memory") root.openPage(door)
    else root.showPage(door)
  }
  function openTest(kind) { root.openPage("test", { kind: kind }) }

  onAliveChanged: if (!alive) { fanProfiles = null; armed = "" }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, the arrows and Enter here) ----
  // The list is one stop (↑/↓ and ←/→ walk the rows, starting on the
  // active one); every column, Health line and Test button is a stop of
  // its own. Hidden ones (a Health line that is not there) are skipped.
  property int cursor: -1
  readonly property var focusables: {
    var out = [heldLine, list]
    for (var i = 0; i < columnRepeater.count; i++) out.push(columnRepeater.itemAt(i))
    for (var j = 0; j < healthRepeater.count; j++) {
      var r = healthRepeater.itemAt(j)
      if (r) out.push(r, r.testItem)
    }
    return out
  }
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
    noteHot: modelData.noteHot
    armedNote: page.strings.t("home.row.armed")
    active: modelData.on
    armed: page.armed !== "" && page.armed === modelData.name
    hasCursor: page.focused === list && list.keyAt === offset + index
    tooltipText: Model.profileRowTip(modelData, list.tipWords)
    onClicked: page.applyRow(modelData.name)
  }

  // ---- header: the title, and where things stand under it ----
  PageHeader {
    id: header
    root: page.root
    width: parent.width
    title: page.strings.t("home.title")
    caption: page.st ? "" : page.strings.t("overview.offline")
  }
  Item {
    visible: page.alive && page.subtitle.length > 0
    width: parent.width
    height: subtitleLine.height + Style.space(2)
    Segments {
      id: subtitleLine
      y: Style.space(2)
      root: page.root
      size: page.root.typeSmall
      maxWidth: parent.width
      parts: page.subtitle
    }
  }

  Item { width: 1; height: Style.space(10) }

  // ---- limits held until reboot (a door to the CPU page) ----
  // The SMU keeps an earlier profile's limits when their stock values
  // could not be read back (no PM table): the list's "Stock" would lie.
  Item {
    id: heldLine
    visible: page.alive && page.held !== ""
    width: parent.width
    implicitHeight: heldText.implicitHeight + Style.space(12)
    function keyActivate() { page.root.showPage("cpu") }

    Rectangle {
      x: -page.root.wellBleed
      y: -Style.space(4)
      width: parent.width + 2 * page.root.wellBleed
      height: parent.height - Style.space(4)
      radius: Style.cornerRadius
      color: heldMouse.containsMouse ? page.root.restFill : "transparent"
    }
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
    Text {
      id: heldChevron
      anchors.right: parent.right
      anchors.top: heldText.top
      textFormat: Text.PlainText
      text: String.fromCodePoint(0xF0142)
      color: heldMouse.containsMouse ? page.fg : page.dim
      font.family: page.root.fontFamily
      font.pixelSize: page.root.typeSmall
    }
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
      height: Style.space(22)
      Text {
        x: Style.space(34)
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(1)
        textFormat: Text.PlainText
        text: page.strings.t("home.yours")
        color: page.root.dim2
        font.family: page.root.sansFamily
        font.pixelSize: page.typeCaption
      }
    }
    Repeater {
      model: page.rows.mine
      ListRow { offset: page.rows.builtins.length }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(22) }

  // ---- the readout columns ----
  Row {
    id: columns
    visible: page.alive
    width: parent.width
    spacing: Style.space(12)
    readonly property real cell: (width - 3 * spacing) / 4
    Repeater {
      id: columnRepeater
      model: page.readouts
      HomeReadout {
        id: readoutColumn
        required property var modelData
        required property int index
        // Its parts from the page's array, not modelData: a Repeater
        // hands nested arrays over as sequences.
        readonly property var view: page.readouts[index] || modelData
        width: columns.cell
        root: page.root
        label: modelData.label
        figure: view.figure
        detail: view.detail
        values: view.trace ? view.trace.values : []
        max: modelData.trace ? modelData.trace.max : 100
        limit: modelData.trace ? modelData.trace.limit : null
        bar: modelData.bar
        tip: modelData.key === "memory" ? [modelData.tip, page.memTip].filter(function(s) { return s !== "" }).join("\n") : modelData.tip
        hasCursor: page.focused === readoutColumn
        onOpened: page.openDoor(modelData.door)
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(22) }

  // ---- Health: the watchdog, then what needs a test ----
  Rectangle {
    visible: page.alive
    width: parent.width
    height: healthColumn.implicitHeight + 2 * Style.space(6)
    radius: Style.cornerRadius
    color: page.root.wellFill

    Column {
      id: healthColumn
      y: Style.space(6)
      width: parent.width
      Repeater {
        id: healthRepeater
        model: page.health.rows
        HealthRow {
          id: healthRow
          required property var modelData
          required property int index
          readonly property var view: page.health.rows[index] || modelData
          width: healthColumn.width
          root: page.root
          mark: modelData.mark
          glyph: modelData.key === "watchdog" ? String.fromCodePoint(0xF0565)
            : modelData.mark === "fail" ? "✗" : String.fromCodePoint(0xF0766)
          title: view.title
          detail: view.detail
          stateParts: view.state
          divider: index > 0
          testText: modelData.test !== "" ? page.strings.t("home.health.test") : ""
          testTip: page.strings.t(modelData.test === "mem" ? "home.health.test.mem.tip" : "home.health.test.profile.tip")
          tip: modelData.key === "watchdog" ? page.safetyTip
            : [modelData.key === "memory" ? page.memTip : modelData.tip,
               page.strings.t(modelData.key === "memory" ? "home.health.mem.tip" : "home.health.profile.tip")]
              .filter(function(s) { return s !== "" }).join("\n")
          hasCursor: page.focused === healthRow
          testCursor: page.focused === healthRow.testItem
          onOpened: page.openDoor(modelData.door)
          onTest: page.openTest(modelData.test === "mem" ? "mem" : page.testKind)
        }
      }
    }
  }
}
