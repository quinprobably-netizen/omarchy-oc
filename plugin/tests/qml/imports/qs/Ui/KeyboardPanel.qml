import QtQuick

Item {
  property var anchorItem: null
  property var owner: null
  property var bar: null
  property bool open: false
  property var focusTarget: null
  property real padding: 14
  property real contentWidth: 560
  property real contentHeight: 650
  width: contentWidth
  height: contentHeight
  function fittedContentWidth(w) { return w }
  function fittedContentHeight(h, max) { return max !== undefined ? Math.min(h, max) : h }
  onOpenChanged: if (open && focusTarget) focusTarget.forceActiveFocus()
}
