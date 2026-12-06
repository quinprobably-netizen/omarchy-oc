pragma Singleton
import QtQuick

QtObject {
  property var font: ({
    baseSize: 12,
    heading: 16,
    subtitle: 13,
    body: 12,
    bodySmall: 11,
    caption: 10,
    iconLarge: 18,
    family: "monospace"
  })
  property var spacing: ({ popupPadding: 14 })
  property real cornerRadius: 6
  property bool reduceMotion: true
  property var easeOut: [0.22, 1, 0.36, 1, 1, 1]
  function space(n) { return n }
  function duration(ms) { return 0 }
  function focusBorderFor(fg, accent) { return accent }
}
