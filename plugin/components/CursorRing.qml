import QtQuick
import qs.Commons
import qs.Commons as Commons

// The page's keyboard cursor (lib/focus.js): a 2 px ring a few pixels
// outside its parent, in the kit's focus border colour (Style.focusBorderFor,
// what a Ui Button's cursor uses). Bind `visible` to the control's
// `hasCursor` and `baseRadius` to its corner radius.
Rectangle {
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property real baseRadius: Style.cornerRadius
  readonly property real gap: Style.space(3)

  visible: false
  anchors.fill: parent
  anchors.margins: -gap
  radius: baseRadius > 0 ? baseRadius + gap : 0
  color: "transparent"
  border.width: Math.max(2, Style.space(2))
  border.color: Style.focusBorderFor(foreground, accent)
}
