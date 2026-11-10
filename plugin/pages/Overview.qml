import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import "../Model.js" as Model
import "../lib/fans.js" as Fans
import "../lib/focus.js" as Focus
import "../lib/test.js" as T
import "../components"

// Home, status first. It answers three questions in this order, and only
// then offers the profile list:
//
//   what is running, and does anything need me
//       components/StatusBlock.qml over Model.homeStatus: the active
//       profile in plain words, then one line per thing to do (a test to
//       run, limits an earlier profile left until reboot, a failure), each
//       with its own action, then what is fine. Always the first thing on
//       the page, so it is never scrolled away by a long list.
//   what the machine is doing
//       four meters (components/Meter.qml, Model.homeMeters), two a row:
//       a figure against its own limit, every number named; each opens its
//       page (Memory as a sub-page).
//   switch profile
//       the built-ins as one strip (components/ProfileCell.qml), then the
//       owner's named profiles as rows (components/ProfileRow.qml), each
//       described by how it differs from a built-in ("Max + CO −25 on 6
//       cores"). The panel's own forks ("custom", "custom-N") fold into
//       one line, "6 copies", that opens to rows with a trash button each
//       and one button that deletes the exact duplicates of a built-in.
//       The overclock mark (󱐋) is on every profile that changes voltage
//       or power limits; the legend by the heading says so once.
//
// A click applies a profile. One that sets SMU power limits is a
// two-click apply while the stock table is unreadable (Model.armBeforeApply):
// those limits stay until reboot and Keep/Revert cannot undo them. The
// first click arms it for 6 s, the second applies. Deleting is two clicks
// the same way.
//
// Keyboard: each status action, each meter, the strip (←/→ walk its
// cells), the list (↑/↓ walk its rows) and the copies' buttons are Tab
// stops; Enter activates the one under the cursor.
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, not on `alive`: the two are
  // not re-evaluated in a fixed order on disconnect (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property int typeCaption: Style.font.caption

  // omarchy-fand's profiles ({id, label}), asked once per panel open and
  // again now and then: the fan meter names the curve as the Fans page does.
  property var fanProfiles: null
  readonly property string fanCurve: {
    if (!st || !st.fans || !fanProfiles) return ""
    var opts = Fans.profileOptions({ profiles: fanProfiles })
    for (var i = 0; i < opts.length; i++) if (opts[i].value === String(st.fans.profile)) return opts[i].label
    return ""
  }

  readonly property var status: Model.homeStatus(st, strings.t, strings.tn, T.memVerdict(st))
  readonly property var meters: Model.homeMeters(st, strings.t, fanCurve)
  readonly property var profiles: Model.homeProfiles(st, strings.t)
  readonly property var activeEntry: st ? Model.profileEntry(st, st.active) : null
  // The test the active profile calls for: per core when it sets Curve
  // Optimizer (the Test page picks the same by default).
  readonly property string testKind: T.defaultKind(activeEntry ? activeEntry.tune : null)

  // The folded copies, opened by their line.
  property bool copiesOpen: false
  readonly property var listRows: profiles.mine.concat(copiesOpen ? profiles.copies : [])

  // The profile waiting for its second click ("" for none), and the copy
  // (or "*" for the duplicates) waiting for its second delete click.
  property string armed: ""
  property string deleting: ""

  spacing: 0

  // The active row does nothing: applying it again changes nothing, and
  // for a risky profile it would reopen Keep/Revert.
  function applyRow(name) {
    var action = Model.rowAction(st, name, armed)
    deleting = ""
    if (action === "arm") {
      armed = name
      armTimer.restart()
      return
    }
    armed = ""
    armTimer.stop()
    if (action === "apply") root.applyProfile(name)
  }

  function deleteRow(name) {
    armed = ""
    if (deleting !== name) {
      deleting = name
      armTimer.restart()
      return
    }
    deleting = ""
    armTimer.stop()
    if (name === "*") {
      var list = profiles.duplicates
      for (var i = 0; i < list.length; i++) root.deleteProfile(list[i])
    } else root.deleteProfile(name)
  }

  Timer { id: armTimer; interval: 6000; onTriggered: { page.armed = ""; page.deleting = "" } }

  // Esc disarms before it closes the panel (Panel.qml).
  function cancel() {
    if (armed === "" && deleting === "") return false
    armed = ""
    deleting = ""
    armTimer.stop()
    return true
  }

  // A status item's action: the Test page on the test it names, else the
  // page it points at. A meter's door: the rail pages directly, Memory as
  // a sub-page (its header offers "‹ Home").
  function actOn(item) {
    var a = item && item.action ? item.action : null
    if (!a) return
    if (a.kind === "test") root.openPage("test", { kind: page.testKind })
    else if (a.kind === "memtest") root.openPage("test", { kind: "mem" })
    else openDoor(a.door)
  }
  function openDoor(door) {
    if (door === "memory") root.openPage(door)
    else root.showPage(door)
  }

  onAliveChanged: if (!alive) { fanProfiles = null; armed = ""; deleting = "" }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, the arrows and Enter here) ----
  property int cursor: -1
  readonly property var focusables: {
    var out = statusBlock.stops.slice()
    for (var i = 0; i < meterRepeater.count; i++) out.push(meterRepeater.itemAt(i))
    out.push(strip, list, copiesToggle, cleanUp)
    if (copiesOpen)
      for (var j = 0; j < copyRepeater.count; j++) {
        var r = copyRepeater.itemAt(j)
        if (r) out.push(r.deleteItem)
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

  // One row of the list; `at` is its place in the list's keyboard order.
  component ListRow: ProfileRow {
    required property var modelData
    required property int index
    property int at: index
    width: list.width
    root: page.root
    icon: modelData.risky ? String.fromCodePoint(0xF140B) : ""
    iconAccent: true
    label: modelData.label
    effect: modelData.effect
    stateParts: modelData.state
    armedNote: page.strings.t("home.row.armed")
    active: modelData.on
    armed: page.armed !== "" && page.armed === modelData.name
    hasCursor: page.focused === list && list.keyAt === at
    tooltipText: modelData.tip
    onClicked: page.applyRow(modelData.name)
  }

  // ---- offline: the title alone (Panel.qml's card says why) ----
  PageHeader {
    visible: !page.st
    root: page.root
    width: parent.width
    title: page.strings.t("rail.home")
    caption: page.strings.t("overview.offline")
  }

  // ---- what is running, and what needs the owner ----
  StatusBlock {
    id: statusBlock
    visible: page.alive && page.status !== null
    x: -page.root.wellBleed
    width: parent.width + 2 * page.root.wellBleed
    root: page.root
    view: page.status
    cursorItem: page.focused
    onAct: function(item) { page.actOn(item) }
  }

  Item { visible: page.alive; width: 1; height: Style.space(14) }

  // ---- what the machine is doing ----
  Grid {
    id: meterGrid
    visible: page.alive
    width: parent.width
    columns: 2
    columnSpacing: Style.space(22)
    rowSpacing: Style.space(12)
    readonly property real cell: (width - columnSpacing) / 2
    Repeater {
      id: meterRepeater
      model: page.meters
      Meter {
        id: meterItem
        required property var modelData
        required property int index
        // Its fields from the page's array, not modelData, so a new status
        // updates the figures in place.
        readonly property var m: page.meters[index] || modelData
        width: meterGrid.cell
        root: page.root
        label: m.label
        figure: m.figure
        unit: m.unit
        frac: m.frac
        cap: m.cap
        detail: m.detail
        hot: m.hot
        tip: m.tip
        hasCursor: page.focused === meterItem
        onOpened: page.openDoor(m.door)
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(16) }

  // ---- switch profile ----
  Item {
    visible: page.alive
    width: parent.width
    implicitHeight: heading.implicitHeight
    Text {
      id: heading
      textFormat: Text.PlainText
      text: page.strings.t("home.switch", "Switch profile")
      color: page.root.fg
      font.family: page.root.sansFamily
      font.pixelSize: page.root.typeBody
      font.weight: Font.DemiBold
    }
    Row {
      anchors.right: parent.right
      anchors.bottom: heading.bottom
      anchors.bottomMargin: Style.space(1)
      spacing: Style.space(5)
      Text {
        textFormat: Text.PlainText
        text: String.fromCodePoint(0xF140B)
        color: page.root.accent
        font.family: page.root.fontFamily
        font.pixelSize: page.typeCaption
      }
      Text {
        textFormat: Text.PlainText
        text: page.strings.t("home.legend", "changes voltage or power limits")
        color: page.root.dim
        font.family: page.root.sansFamily
        font.pixelSize: page.typeCaption
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(8) }

  // The built-ins: one strip, one Tab stop (←/→ walk the cells).
  Row {
    id: strip
    visible: page.alive
    width: parent.width
    spacing: Style.space(6)
    readonly property int count: page.profiles.builtins.length
    readonly property real cell: count > 0 ? (width - (count - 1) * spacing) / count : 0

    property int keyIndex: 0
    readonly property bool keyEnabled: count > 0
    readonly property int keyAt: Focus.clamp(keyIndex, count)
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, count, dx) }
    function keyActivate() { if (keyAt >= 0) page.applyRow(page.profiles.builtins[keyAt].name) }
    function keyEnter() {
      for (var i = 0; i < count; i++) if (page.profiles.builtins[i].on) keyIndex = i
    }

    Repeater {
      model: page.profiles.builtins
      ProfileCell {
        required property var modelData
        required property int index
        width: strip.cell
        root: page.root
        label: modelData.label
        sub: modelData.sub
        risky: modelData.risky
        active: modelData.on
        armed: page.armed !== "" && page.armed === modelData.name
        armedNote: page.strings.t("home.cell.armed", "click again")
        hasCursor: page.focused === strip && strip.keyAt === index
        tooltipText: modelData.tip
        onClicked: page.applyRow(modelData.name)
      }
    }
  }

  // "Yours": the owner's own profiles, names as typed.
  Item {
    visible: page.alive && (page.profiles.mine.length > 0 || page.profiles.copies.length > 0)
    width: parent.width
    height: Style.space(20)
    Text {
      anchors.bottom: parent.bottom
      anchors.bottomMargin: Style.space(3)
      textFormat: Text.PlainText
      text: page.strings.t("home.yours")
      color: page.root.dim
      font.family: page.root.sansFamily
      font.pixelSize: page.typeCaption
    }
  }

  Column {
    id: list
    visible: page.alive
    width: parent.width

    // One keyboard stop: it starts on the active profile, ↑/↓ walk the
    // rows (the owner's, then the opened copies), Enter applies.
    property int keyIndex: 0
    readonly property int keyCount: page.listRows.length
    readonly property bool keyEnabled: keyCount > 0
    readonly property int keyAt: Focus.clamp(keyIndex, keyCount)
    function keyStep(dx) { keyIndex = Focus.moveIndex(keyIndex, keyCount, dx) }
    function keyActivate() { if (keyAt >= 0) page.applyRow(page.listRows[keyAt].name) }
    function keyEnter() {
      for (var i = 0; i < page.listRows.length; i++) if (page.listRows[i].on) keyIndex = i
    }

    Repeater {
      model: page.profiles.mine
      ListRow {}
    }

    // The folded copies: one line that opens, and the way to clear the
    // exact duplicates in one go.
    Item {
      id: copiesLine
      visible: page.profiles.copies.length > 0
      width: parent.width
      implicitHeight: Style.space(34)

      Item {
        id: copiesToggle
        readonly property bool keyEnabled: copiesLine.visible
        function keyActivate() { page.copiesOpen = !page.copiesOpen }
        anchors.left: parent.left
        anchors.right: cleanUp.visible ? cleanUp.left : parent.right
        anchors.rightMargin: Style.space(8)
        height: parent.height

        Rectangle {
          anchors.fill: parent
          radius: Style.cornerRadius * 0.7
          color: toggleMouse.containsMouse ? page.root.restFill : "transparent"
        }
        CursorRing { visible: page.focused === copiesToggle; baseRadius: Style.cornerRadius * 0.7; foreground: page.root.fg; accent: page.root.accent }
        Text {
          id: chevron
          x: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: String.fromCodePoint(page.copiesOpen ? 0xF0140 : 0xF0142)
          color: page.root.dim
          font.family: page.root.fontFamily
          font.pixelSize: page.root.typeBody
        }
        Text {
          id: copiesName
          x: Style.space(34)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: page.strings.tn("home.copies.count", page.profiles.copies.length, "%1 copies").replace("%1", page.profiles.copies.length)
          color: page.root.fg
          font.family: page.root.sansFamily
          font.pixelSize: page.root.typeBody
          font.weight: Font.DemiBold
        }
        Text {
          x: Math.max(Style.space(124), copiesName.x + copiesName.width + Style.space(12))
          width: parent.width - x - Style.space(4)
          anchors.baseline: copiesName.baseline
          elide: Text.ElideRight
          textFormat: Text.PlainText
          text: page.profiles.copiesNote
          color: page.root.dim
          font.family: page.root.sansFamily
          font.pixelSize: page.root.typeSmall
        }
        MouseArea {
          id: toggleMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: page.copiesOpen = !page.copiesOpen
          Controls.ToolTip.visible: containsMouse
          Controls.ToolTip.delay: 400
          Controls.ToolTip.text: page.strings.t("home.copies.tip", "Copies the panel made when you edited a built-in profile")
        }
      }

      ActionButton {
        id: cleanUp
        readonly property int n: page.profiles.duplicates.length
        readonly property bool keyEnabled: visible
        visible: copiesLine.visible && n > 0
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        primary: false
        foreground: page.deleting === "*" ? page.root.urgent : page.root.fg
        accent: page.root.accent
        hasCursor: page.focused === cleanUp
        text: page.deleting === "*" ? page.strings.tn("home.copies.clean.confirm", n, "Delete %1?").replace("%1", n)
          : page.strings.t("home.copies.clean", "Clean up")
        tooltipText: page.strings.tn("home.copies.clean.tip", n, "Deletes the %1 copies that set exactly what a built-in does").replace("%1", n)
        onClicked: page.deleteRow("*")
      }
    }

    Column {
      visible: page.copiesOpen && page.profiles.copies.length > 0
      width: parent.width
      Repeater {
        id: copyRepeater
        model: page.copiesOpen ? page.profiles.copies : []
        ListRow {
          at: page.profiles.mine.length + index
          canDelete: true
          deleteArmed: page.deleting === modelData.name
          deleteNote: page.strings.t("home.copies.confirm", "Click again to delete")
          deleteTip: page.strings.t("home.copies.delete.tip", "Delete this copy")
          deleteCursor: page.focused === deleteItem
          onDeleteClicked: page.deleteRow(modelData.name)
        }
      }
    }
  }

  Item { visible: page.alive; width: 1; height: Style.space(10) }

  Text {
    visible: page.alive
    width: parent.width
    wrapMode: Text.Wrap
    textFormat: Text.PlainText
    text: page.strings.t("home.hint", "Click a profile to switch · an overclock asks you to keep it within %1 s")
      .replace("%1", page.st && page.st.confirm_seconds ? page.st.confirm_seconds : 20)
    color: page.root.dim2
    font.family: page.root.sansFamily
    font.pixelSize: page.typeCaption
  }
}
