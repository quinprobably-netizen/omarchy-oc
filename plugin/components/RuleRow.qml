import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// One automation rule, read as the sentence it is: "When ‹Any Steam game›
// runs, use [Max ⌄]  ✕". No box: the rule sits in the Automation section's
// well. Clicking the profile pill unfolds a pick-one strip under the row.
// The caller owns the values: bind `label`, `profile` and `profiles`, act
// on `picked(name)` and `removed()`. `label` is daemon text (a process
// name), so every sink is PlainText. `warn` marks a profile the rule cannot
// apply yet (risky and never kept): a dim ring after the name (a mark, not
// a fault) and, on hover, `warnTooltip`. The pill is the neutral outlined
// button; `urgent` is kept for callers but draws nothing. `whenText` / `useText` are the sentence's words ("When", "runs,
// use"); `pillX` is where the pill starts, so the pills of every rule (and
// the "Otherwise use" pick under them) form one column.
Column {
  id: rule

  property string label: ""
  property string profile: ""
  property string profileLabel: profile
  property var profiles: []
  property string removeTooltip: ""
  property bool warn: false
  property string warnTooltip: ""
  property string whenText: "When"
  property string useText: "runs, use"
  property real pillX: Style.space(260)
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property string fontFamily: Style.font.family
  property real fontSize: Style.font.bodySmall
  property string glyphFamily: Style.font.family
  // Owned by the caller too (the page keeps which row is open, so a
  // rebuilt delegate comes back open): bind it and act on `toggled()`.
  property bool picking: false
  // The page's keyboard cursor rings the row.
  property bool hasCursor: false
  // The pill's and the picker strip's height when set (> 0): the panel's
  // secondary control height (Style.space(28) on the Safety page).
  property real stripHeight: 0

  signal toggled()
  signal picked(string profile)
  signal removed()

  readonly property color dim: Qt.darker(foreground, 1.4)

  spacing: 0
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  Item {
    id: line
    width: parent.width
    implicitHeight: Math.max(pill.implicitHeight, words.implicitHeight) + Style.space(10)

    CursorRing { visible: rule.hasCursor; baseRadius: Style.cornerRadius; foreground: rule.foreground; accent: rule.accent }

    // "When ‹program› runs, use": the program in fg medium, the joining
    // words dim; the program elides before the pill's column.
    Row {
      id: words
      anchors.verticalCenter: parent.verticalCenter
      width: rule.pillX - Style.space(10)
      spacing: Style.space(5)
      Text {
        id: whenWord
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: rule.whenText
        color: rule.dim
        font.family: rule.fontFamily
        font.pixelSize: rule.fontSize
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, words.width - whenWord.implicitWidth - useWord.implicitWidth - 2 * words.spacing)
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: rule.label
        color: rule.foreground
        font.family: rule.fontFamily
        font.pixelSize: rule.fontSize
        font.weight: Font.Medium
      }
      Text {
        id: useWord
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: rule.useText
        color: rule.dim
        font.family: rule.fontFamily
        font.pixelSize: rule.fontSize
      }
    }

    // The profile pill: opens the picker.
    Rectangle {
      id: pill
      x: rule.pillX
      anchors.verticalCenter: parent.verticalCenter
      implicitWidth: pillRow.implicitWidth + Style.space(20)
      implicitHeight: rule.stripHeight > 0 ? rule.stripHeight : pillRow.implicitHeight + Style.space(8)
      radius: Style.cornerRadius
      // The neutral button (ActionButton primary: false): an outline, the
      // hover fill under the pointer (and while its picker is open);
      // accent is for the picked cell of the strip only.
      color: Qt.rgba(rule.foreground.r, rule.foreground.g, rule.foreground.b, rule.picking || pillArea.containsMouse ? Tokens.HOVER_FILL : 0)
      border.width: 1
      border.color: Qt.rgba(rule.foreground.r, rule.foreground.g, rule.foreground.b, rule.picking || pillArea.containsMouse ? 0.6 : 0.4)
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
      scale: pillArea.pressed ? Tokens.PRESS_SCALE : 1
      Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

      Row {
        id: pillRow
        anchors.centerIn: parent
        spacing: Style.space(6)
        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: rule.profileLabel
          color: rule.foreground
          font.family: rule.fontFamily
          font.pixelSize: rule.fontSize
          font.weight: Font.Medium
        }
        // Risky and never kept: the dim ring Chip draws (a mark, not a
        // fill and not a fault).
        Rectangle {
          visible: rule.warn
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(8)
          height: width
          radius: width / 2
          color: "transparent"
          border.width: Math.max(1, Style.space(1.5))
          border.color: rule.dim
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: rule.picking ? "󰅃" : "󰅀"
          color: rule.dim
          font.family: rule.glyphFamily
          font.pixelSize: Math.round(rule.fontSize * 0.9)
        }
      }
      MouseArea {
        id: pillArea
        anchors.fill: parent
        enabled: rule.enabled
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: rule.toggled()
      }
      ToolTip {
        visible: rule.warn && rule.warnTooltip !== "" && pillArea.containsMouse
        text: rule.warnTooltip
        delay: 400
        contentItem: Text {
          textFormat: Text.PlainText
          text: rule.warnTooltip
          color: Commons.Color.tooltip.text
          font.family: rule.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
        background: Rectangle {
          color: Commons.Color.tooltip.background
          border.width: 1
          border.color: Commons.Color.tooltip.border
        }
      }
    }

    Rectangle {
      id: remove
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(24)
      height: Style.space(24)
      radius: Style.cornerRadius
      // A bare glyph that takes the hover fill: removing a rule is no
      // fault, so no urgent.
      color: Qt.rgba(rule.foreground.r, rule.foreground.g, rule.foreground.b, removeArea.containsMouse ? Tokens.HOVER_FILL : 0)
      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
      scale: removeArea.pressed ? Tokens.PRESS_SCALE : 1
      Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

      Text {
        anchors.centerIn: parent
        textFormat: Text.PlainText
        text: "✕"
        color: removeArea.containsMouse ? rule.foreground : rule.dim
        font.family: rule.fontFamily
        font.pixelSize: rule.fontSize
      }
      MouseArea {
        id: removeArea
        anchors.fill: parent
        enabled: rule.enabled
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: rule.removed()
      }
      ToolTip {
        visible: rule.removeTooltip !== "" && removeArea.containsMouse
        text: rule.removeTooltip
        delay: 400
        contentItem: Text {
          textFormat: Text.PlainText
          text: rule.removeTooltip
          color: Commons.Color.tooltip.text
          font.family: rule.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
        background: Rectangle {
          color: Commons.Color.tooltip.background
          border.width: 1
          border.color: Commons.Color.tooltip.border
        }
      }
    }
  }

  // The picker unfolds under the row, under the pill's column.
  Item {
    width: parent.width
    implicitHeight: rule.picking ? picker.implicitHeight + Style.space(6) : 0
    visible: rule.picking || picker.opacity > 0
    clip: true
    Behavior on implicitHeight { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

    Segmented {
      id: picker
      x: Math.max(0, Math.min(rule.pillX, parent.width - implicitWidth))
      y: Style.space(2)
      options: rule.profiles
      // A never-kept risky profile: the dim ring, as on the Overview chips.
      warnMarks: true
      urgent: rule.dim
      stripHeight: rule.stripHeight
      value: rule.profile
      enabled: rule.enabled
      opacity: rule.picking ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(rule.picking ? 160 : 120); easing.type: Easing.OutCubic } }
      foreground: rule.foreground; accent: rule.accent; fontFamily: rule.fontFamily; fontSize: Math.round(rule.fontSize * 0.87)
      onChanged: function(v) { rule.picked(v) }
    }
  }
}
