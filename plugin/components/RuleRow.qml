import QtQuick
import qs.Ui as Ui
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// One automation rule, read as the sentence it is: "When ‹Any Steam game›
// runs, use [Max ⌄]  ✕". No box: the rule sits in the Automation section's
// well. Clicking the profile pill unfolds a pick-one strip under the row.
// The caller owns the values: bind `label`, `profile` and `profiles`, act
// on `picked(name)` and `removed()`. `label` is daemon text (a process
// name), so every sink is PlainText. `warn` marks a profile the rule cannot
// apply yet (risky and never kept): a dim ring after the name (a mark, not
// a fault) and, on hover, `warnTooltip`. The pill is the neutral outlined
// button; `urgent` is kept for callers but draws nothing. `whenText` / `useText` are the sentence's words ("When", "runs,
// use"); `pillX` is where the pill starts, so the pills of every rule form
// one column.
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
  property real pillX: Commons.Style.space(260)
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  property color urgent: Phos.fault
  property string fontFamily: Commons.Style.font.family
  property real fontSize: Commons.Style.font.bodySmall
  property string glyphFamily: Commons.Style.font.family
  // Owned by the caller too (the page keeps which row is open, so a
  // rebuilt delegate comes back open): bind it and act on `toggled()`.
  property bool picking: false
  // The page's keyboard cursor rings the row.
  property bool hasCursor: false
  // The pill's and the picker strip's height when set (> 0): the panel's
  // secondary control height (Commons.Style.space(28) on the Safety page).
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
    implicitHeight: Math.max(pill.implicitHeight, words.implicitHeight) + Commons.Style.space(10)

    CursorRing { visible: rule.hasCursor; foreground: rule.foreground; accent: rule.accent }

    // "When ‹program› runs, use": the program in fg medium, the joining
    // words dim; the program elides before the pill's column.
    Row {
      id: words
      anchors.verticalCenter: parent.verticalCenter
      width: rule.pillX - Commons.Style.space(10)
      spacing: Commons.Style.space(5)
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
      implicitWidth: pillRow.implicitWidth + Commons.Style.space(20)
      implicitHeight: rule.stripHeight > 0 ? rule.stripHeight : pillRow.implicitHeight + Commons.Style.space(8)
      // The neutral button (TuneButton primary: false): an outline, the
      // hover fill under the pointer (and while its picker is open);
      // accent is for the picked cell of the strip only.
      color: Qt.rgba(rule.foreground.r, rule.foreground.g, rule.foreground.b, rule.picking || pillArea.containsMouse ? Tokens.HOVER_FILL : 0)
      border.width: 1
      border.color: Qt.rgba(rule.foreground.r, rule.foreground.g, rule.foreground.b, rule.picking || pillArea.containsMouse ? 0.6 : 0.4)
      Behavior on color { ColorAnimation { duration: Commons.Style.duration(120) } }
      scale: pillArea.pressed ? Tokens.PRESS_SCALE : 1
      Behavior on scale { NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic } }

      Row {
        id: pillRow
        anchors.centerIn: parent
        spacing: Commons.Style.space(6)
        Text {
          anchors.verticalCenter: parent.verticalCenter
          // A long name gives way to the ✕.
          width: Math.min(implicitWidth, remove.x - pill.x - Commons.Style.space(rule.warn ? 46 : 32) - arrow.implicitWidth)
          elide: Text.ElideRight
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
          width: Commons.Style.space(8)
          height: width
          color: "transparent"
          border.width: Math.max(1, Commons.Style.space(1.5))
          border.color: rule.dim
        }
        Text {
          id: arrow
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
      LazyTip {
        shown: rule.warn && rule.warnTooltip !== "" && pillArea.containsMouse
        delay: 400
        text: rule.warnTooltip
      }
    }

    Rectangle {
      id: remove
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      width: Commons.Style.space(24)
      height: Commons.Style.space(24)
      // A bare glyph that takes the hover fill: removing a rule is no
      // fault, so no urgent.
      color: Qt.rgba(rule.foreground.r, rule.foreground.g, rule.foreground.b, removeArea.containsMouse ? Tokens.HOVER_FILL : 0)
      Behavior on color { ColorAnimation { duration: Commons.Style.duration(120) } }
      scale: removeArea.pressed ? Tokens.PRESS_SCALE : 1
      Behavior on scale { NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic } }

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
        // A double click is one press on this rule: its second click would
        // remove the next one, which has moved up by then.
        onDoubleClicked: {}
      }
      LazyTip {
        shown: rule.removeTooltip !== "" && removeArea.containsMouse
        delay: 400
        text: rule.removeTooltip
      }
    }
  }

  // The picker unfolds under the row, under the pill's column.
  Item {
    width: parent.width
    implicitHeight: rule.picking ? picker.implicitHeight + Commons.Style.space(6) : 0
    visible: rule.picking || picker.opacity > 0
    clip: true
    Behavior on implicitHeight { NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic } }

    Segmented {
      id: picker
      x: Math.max(0, Math.min(rule.pillX, parent.width - implicitWidth))
      y: Commons.Style.space(2)
      options: rule.profiles
      // A never-kept risky profile: the dim ring, as on the Overview chips.
      warnMarks: true
      urgent: rule.dim
      stripHeight: rule.stripHeight
      maxWidth: parent.width
      value: rule.profile
      enabled: rule.enabled
      opacity: rule.picking ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Commons.Style.duration(rule.picking ? 160 : 120); easing.type: Easing.OutCubic } }
      foreground: rule.foreground; accent: rule.accent; fontFamily: rule.fontFamily; fontSize: Math.round(rule.fontSize * 0.87)
      onChanged: function(v) { rule.picked(v) }
    }
  }
}
