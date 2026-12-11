import QtQuick

// Stand-in for the shell's Commons/WatchedFile.qml: `text` is the file's
// contents, read again on reread() and whenever `path` changes. Offscreen
// there is nothing to watch; tests call reread() after changing a file.
QtObject {
  id: root

  property string path: ""
  property string text: ""

  function reread() {
    if (path === "" || path.charAt(0) !== "/") { text = ""; return }
    var xhr = new XMLHttpRequest()
    xhr.open("GET", "file://" + path, false)
    try { xhr.send() } catch (e) { text = ""; return }
    text = (xhr.status === 200 || xhr.status === 0) ? xhr.responseText : ""
  }

  onPathChanged: reread()
}
