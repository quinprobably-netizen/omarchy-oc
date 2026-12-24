import QtQuick
import "../lib/focus.js" as Focus

// What every page has: the status, words and looks it reads from the panel,
// and the keyboard cursor over its controls (Panel.qml routes Tab, ←/→ and
// Enter here).
Column {
  required property var root
  // Every dereference guards on `st` itself, never on `alive`: the two are
  // not re-evaluated in a fixed order on disconnect (see Panel.qml).
  readonly property var st: root.status
  readonly property bool alive: root.alive
  readonly property var strings: root.strings
  readonly property color fg: root.fg
  readonly property color dim: root.dim
  readonly property color accent: root.accent
  readonly property color urgent: root.urgent
  readonly property string fontFamily: root.fontFamily
  readonly property string sans: root.sansFamily

  // The page's controls, in the order drawn (lib/focus.js).
  property var focusables: []
  property int cursor: -1
  readonly property var focused: Focus.current(focusables, cursor)
  function tabRequested(direction) {
    cursor = Focus.next(focusables, cursor, direction)
    Focus.enter(Focus.current(focusables, cursor))
  }
  function stepFocused(dx) { Focus.step(focused, dx) }
  function activate() { Focus.activate(focused) }
}
