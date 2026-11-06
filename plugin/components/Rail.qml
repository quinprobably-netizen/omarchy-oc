import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The vertical page rail: one icon button per page.
Column {
  id: rail

  property var pages: []
  property string current: ""
  property int cursor: -1
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property string fontFamily: Style.font.family

  signal selected(string name)

  spacing: Style.space(6)
  // The first tile's top meets the page title's cap height, not the top
  // of its line box (the title's internal leading sits above the caps).
  // Panel.qml drops it to 0 while a card sits above the page.
  topPadding: Style.space(8)
  Behavior on topPadding { NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic } }

  Repeater {
    model: rail.pages
    Button {
      required property var modelData
      required property int index
      width: Style.space(36)
      implicitHeight: Style.space(34)
      horizontalPadding: 0
      verticalPadding: 0
      iconText: modelData.icon
      iconSize: Style.font.iconLarge
      tooltipText: modelData.label
      foreground: rail.foreground
      accent: rail.accent
      fontFamily: rail.fontFamily
      active: rail.current === modelData.key
      hasCursor: rail.cursor === index
      onClicked: rail.selected(modelData.key)
    }
  }
}
