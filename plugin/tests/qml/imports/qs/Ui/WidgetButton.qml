import QtQuick

Item {
  property var bar: null
  property string text: ""
  property int fontSize: 10
  property real horizontalMargin: 6
  property bool active: false
  property color activeColor: "red"
  property bool dimmed: false
  property string tooltipText: ""
  signal pressed(int b)
  implicitWidth: 80
  implicitHeight: 24
}
