import QtQuick
import QtQuick.Controls as Controls

// The shell's Ui.TextField, its own properties only (no border spec).
Controls.TextField {
  property color foreground: "white"
  property color accent: "white"
  property bool password: false
  property bool revealed: false
  property real horizontalPadding: 8
  property real trailingPadding: 0
  property real verticalPadding: 4
  property bool hasCursor: false
}
