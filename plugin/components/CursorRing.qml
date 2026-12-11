import QtQuick
import "../lib/qathode"

// The page's keyboard cursor (lib/focus.js): a square 1 px phosphor
// outline a few pixels outside its parent. Bind `visible` to the
// control's `hasCursor`. The old colour and radius properties are
// accepted and ignored.
Rectangle {
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property real baseRadius: 0
  readonly property real gap: 3

  visible: false
  anchors.fill: parent
  anchors.margins: -gap
  color: "transparent"
  border.width: 1
  border.color: Phos.phosphor
}
