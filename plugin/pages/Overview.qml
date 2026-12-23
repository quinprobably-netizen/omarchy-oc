import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/focus.js" as Focus
import "../lib/qathode"
import "../components"

// Profiles: switch profile. The glance above the tabs (Panel.qml) says
// what is running and what needs the owner, and the dyno trace what the
// machine is doing, so this page is only the switch:
//
//   the built-ins as one strip of names (components/ProfileCell.qml), then
//   the owner's named profiles as rows (components/ProfileRow.qml), each
//   described by how it differs from a built-in ("Max + CO −25 on 6
//   cores"). The panel's own forks ("custom", "custom-N") fold into one
//   line, "6 copies", that opens to rows with a delete each and one
//   button that deletes the exact duplicates of a built-in. The overclock
//   mark (󱐋) is on every profile that changes voltage or power limits;
//   its tooltip says what applying it asks of you.
//
// A click applies a profile. One that sets an SMU power limit the daemon
// has no stock value for (Model.armBeforeApply, Model.restorable) is a
// two-click apply: that limit stays until reboot and Keep/Revert cannot
// undo it. The first click arms it for 6 s, the second applies. Deleting
// is two clicks the same way.
//
// Keyboard: the strip (←/→ walk its cells), the list (↑/↓ walk its rows,
// and leave it at either end) and the copies' buttons are cursor stops;
// Enter activates the one under the cursor.
Column {
  id: page

  required property var root
  // Every dereference guards on `st` itself, not on `alive`: the two are
  // not re-evaluated in a fixed order on disconnect (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings

  readonly property var profiles: Model.homeProfiles(st, strings.t)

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
    var action = Model.rowAction(root.statusNow(), name, armed)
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

  // The bar's right click on a favourite that needs two clicks opens Home
  // with that row armed (root.pageArgs {arm: name}, Model.barRightClick):
  // the second click is made here, beside the warning.
  function armFrom(args) {
    var name = args && args.arm ? String(args.arm) : ""
    if (name === "" || Model.rowAction(root.statusNow(), name, "") !== "arm") return
    deleting = ""
    armed = name
    armTimer.restart()
  }
  Component.onCompleted: armFrom(root.pageArgs)
  Connections {
    target: page.root
    function onPageArgsChanged() { page.armFrom(page.root.pageArgs) }
  }

  // Esc disarms before it closes the panel (Panel.qml).
  function cancel() {
    if (armed === "" && deleting === "") return false
    armed = ""
    deleting = ""
    armTimer.stop()
    return true
  }

  onAliveChanged: if (!alive) { armed = ""; deleting = "" }

  // ---- keyboard (lib/focus.js; Panel.qml routes Tab, the arrows and Enter here) ----
  property int cursor: -1
  readonly property var focusables: {
    var out = [strip, list, copiesToggle, cleanUp]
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
  // ↑/↓ (Panel.qml asks before it moves the cursor): true when the list
  // took the key and moved its row; false at either end, so the cursor
  // goes on to the next stop.
  function stepFocusedVertical(dy) {
    if (focused !== list) return false
    var next = Focus.moveIndex(list.keyIndex, list.keyCount, dy)
    if (next === list.keyAt) return false
    list.keyIndex = next
    return true
  }
  function activate() { Focus.activate(focused) }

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
    armedNote: page.strings.t("home.row.armed").arg(modelData.stays || "")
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

  // ---- switch profile ----
  Caps {
    visible: page.alive
    text: page.strings.t("home.switch", "Switch profile")
  }

  Item { visible: page.alive; width: 1; height: Commons.Style.space(6) }

  // The built-ins: one strip, one Tab stop (←/→ walk the cells).
  Row {
    id: strip
    visible: page.alive
    width: parent.width
    spacing: Commons.Style.space(6)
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

  Item { visible: page.alive && page.listRows.length + page.profiles.copies.length > 0; width: 1; height: Commons.Style.space(8) }

  // The owner's own profiles, names as typed.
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
      implicitHeight: Commons.Style.space(34)

      Item {
        id: copiesToggle
        readonly property bool keyEnabled: copiesLine.visible
        function keyActivate() { page.copiesOpen = !page.copiesOpen }
        anchors.left: parent.left
        anchors.right: cleanUp.visible ? cleanUp.left : parent.right
        anchors.rightMargin: Commons.Style.space(8)
        height: parent.height

        Rectangle {
          anchors.fill: parent
          color: toggleMouse.containsMouse ? page.root.restFill : "transparent"
        }
        CursorRing { visible: page.focused === copiesToggle; foreground: page.root.fg; accent: page.root.accent }
        Text {
          id: chevron
          x: Commons.Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: String.fromCodePoint(page.copiesOpen ? 0xF0140 : 0xF0142)
          color: page.root.dim
          font.family: page.root.fontFamily
          font.pixelSize: page.root.typeBody
        }
        Text {
          id: copiesName
          x: Commons.Style.space(34)
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: page.strings.tn("home.copies.count", page.profiles.copies.length, "%1 copies").replace("%1", page.profiles.copies.length)
          color: page.root.fg
          font.family: page.root.sansFamily
          font.pixelSize: page.root.typeBody
          font.weight: Font.DemiBold
        }
        Text {
          x: Math.max(Commons.Style.space(124), copiesName.x + copiesName.width + Commons.Style.space(12))
          width: parent.width - x - Commons.Style.space(4)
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
          LazyTip {
            shown: toggleMouse.containsMouse
            delay: 400
            text: page.strings.t("home.copies.tip", "Copies the panel made when you edited a built-in profile")
            maxWidth: Commons.Style.space(320)
          }
        }
      }

      TuneButton {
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
}
