pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons as Commons
import "nav.js" as Nav

// The page tabs under the glance: "1 NODES  2 COMPUTE  3 UPLINKS". The
// open section uses a two-unit accent underline and readable accent ink;
// inactive tabs use secondaryText, with a quiet track hover and a separate
// keyboard focus outline. The host owns `current`: a click, an arrow or a
// number key emits picked(page) and the host sets current from it.
//   PageTabs { id: tabs; pages: ["nodes", "compute", "uplinks"]; labels: [...]
//              current: root.page; onPicked: function(p) { root.page = p } }
//   // in the panel's key handler:
//   onMoveRequested: function(dx, dy) { if (dx !== 0) tabs.handleMove(dx) ... }
//   onTextKey: function(t) { if (tabs.handleText(t)) return ... }
Row {
  id: root

  property var pages: []
  // Shown names, one per page; the page keys when empty.
  property var labels: []
  property string current: ""
  property bool numbered: true

  signal picked(string page)

  readonly property int count: (pages || []).length
  readonly property var numberKey: Nav.numbers(count)

  // The page an arrow (±1) or a number key ("1".."9") would pick, or "".
  function step(dir) { return Nav.step(pages, current, dir) }
  function forKey(text) { return Nav.forKey(pages, text) }

  // For a panel's key handler: picks and returns true when the key was a
  // page key.
  function handleMove(dx) {
    if (dx === 0 || count === 0) return false
    picked(step(dx > 0 ? 1 : -1))
    return true
  }
  function handleText(text) {
    var p = forKey(text)
    if (p === "") return false
    picked(p)
    return true
  }

  function tab(i) { return tabs.itemAt(i) }

  Keys.onLeftPressed: handleMove(-1)
  Keys.onRightPressed: handleMove(1)

  spacing: Commons.Style.spacing.md
  topPadding: Commons.Style.spacing.xs

  Repeater {
    id: tabs
    model: root.pages

    delegate: Item {
      id: tab
      required property string modelData
      required property int index
      readonly property bool isCurrent: root.current === modelData
      readonly property bool hovered: area.containsMouse
      readonly property bool keyboardFocused: tab.activeFocus || (root.activeFocus && tab.isCurrent)
      readonly property alias label: caption
      readonly property alias face: face
      readonly property alias underline: line
      readonly property alias focusRing: focusOutline

      implicitWidth: caption.implicitWidth + 2 * Commons.Style.spacing.xs
      implicitHeight: caption.implicitHeight + 2 * Commons.Style.spacing.xs

      Keys.onReturnPressed: root.picked(tab.modelData)
      Keys.onEnterPressed: root.picked(tab.modelData)
      Keys.onSpacePressed: root.picked(tab.modelData)

      Rectangle {
        id: face
        anchors.fill: parent
        color: tab.hovered ? Phos.track : "transparent"
      }
      Rectangle {
        id: focusOutline
        visible: tab.keyboardFocused
        anchors.fill: parent
        color: "transparent"
        border.width: 1
        border.color: caption.color
      }
      Rectangle {
        id: line
        visible: tab.isCurrent
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: Commons.Style.space(2)
        color: Phos.phosphor
      }
      Caps {
        id: caption
        anchors.centerIn: parent
        text: (root.numbered ? (tab.index + 1) + " " : "")
          + (root.labels && root.labels.length > tab.index ? root.labels[tab.index] : tab.modelData)
        color: tab.isCurrent
          ? (tab.hovered ? Phos.textRoles.accentTextOnTrack : Phos.accentText)
          : (tab.hovered ? Phos.textRoles.bodyTextOnTrack : Phos.secondaryText)
      }
      MouseArea {
        id: area
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.picked(tab.modelData)
      }
    }
  }
}
