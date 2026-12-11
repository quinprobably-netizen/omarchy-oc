import QtQuick

QtObject {
  id: sock
  property string path: ""
  property bool connected: false
  property var parser: null
  property var written: []
  signal connectionStateChanged()
  signal error(string err)

  onConnectedChanged: connectionStateChanged()
  function write(line) { written = written.concat([String(line)]) }
  function flush() {}
  function clearWritten() { written = [] }
  function deliver(obj) {
    if (parser && parser.feed) parser.feed(JSON.stringify(obj) + "\n")
  }
}
