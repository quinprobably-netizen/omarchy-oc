pragma Singleton
import QtQuick

QtObject {
  property color accent: "#7aa2f7"
  property color foreground: "#c0caf5"
  property color background: "#1a1b26"
  property color urgent: "#f7768e"
  property var popups: ({ background: Qt.color("#1a1b26"), text: Qt.color("#c0caf5") })
  property var tooltip: ({ text: Qt.color("#c0caf5"), background: Qt.color("#1a1b26"), border: Qt.color("#414868") })
}
