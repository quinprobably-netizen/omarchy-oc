import QtQuick
import qs.Commons as Commons

// Stand-in for the shell's Ui/KeyboardPanel.qml, offscreen: the card the
// shell draws (popups background, a 2 px border, the panel padding) with
// the content inside, placed at the harness's panel slot. As in the shell,
// contentWidth/contentHeight are the card's size, padding and border
// included, and fittedContentHeight adds them to the content's height.
Item {
  id: root
  property var anchorItem: null
  property var owner: null
  property var bar: null
  property bool open: false
  property var focusTarget: null
  property int padding: Commons.Style.spacing.popupPadding
  property real contentWidth: 280
  property real contentHeight: 200
  default property alias content: inner.data
  readonly property alias contentItem: inner
  // The harness slot in a shot; in a QML test (no slot) it stays in the
  // panel that made it, as the shell's window belongs to it.
  parent: HarnessSlot.slot ? HarnessSlot.slot : owner
  visible: open
  readonly property int borderWidth: 2
  readonly property real inset: padding + borderWidth
  readonly property real verticalContentInset: 2 * inset
  width: contentWidth
  height: contentHeight
  function fittedContentWidth(w) { return Math.round(w) }
  function fittedContentHeight(h, max) {
    var want = (Number(h) || 0) + verticalContentInset
    return Math.round(Math.min(want, max !== undefined && max > 0 ? max : 900))
  }
  onOpenChanged: if (open && focusTarget) focusTarget.forceActiveFocus()
  Rectangle {
    anchors.fill: parent
    color: Commons.Color.popups.background
    border.width: root.borderWidth
    border.color: Commons.Color.popups.border
  }
  Item {
    id: inner
    x: root.inset
    y: root.inset
    width: root.contentWidth - 2 * root.inset
    height: root.contentHeight - 2 * root.inset
  }
}
