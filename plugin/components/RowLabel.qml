import QtQuick
import qs.Commons
import qs.Commons as Commons

// The left label of a settings row. One width for the whole panel
// (root.labelWidth) so every control on every page starts at the same x.
Text {
  id: lbl
  required property var root
  width: root.labelWidth
  elide: Text.ElideRight
  textFormat: Text.PlainText
  color: root.dim
  font.family: root.fontFamily
  font.pixelSize: Style.font.bodySmall
}
