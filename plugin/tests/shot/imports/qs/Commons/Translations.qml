import QtQuick

QtObject {
  id: tr
  property url directory: ""
  property var _cache: ({ dir: "", table: null })

  function ensureLoaded() {
    var d = String(directory || "")
    if (d === "") return ({})
    if (_cache.dir === d && _cache.table !== null) return _cache.table
    var base = d.charAt(d.length - 1) === "/" ? d : (d + "/")
    var xhr = new XMLHttpRequest()
    xhr.open("GET", base + "en.json", false)
    var parsed = ({})
    try {
      xhr.send()
      if (xhr.status === 0 || xhr.status === 200) parsed = JSON.parse(xhr.responseText)
    } catch (e) {}
    _cache.dir = d
    _cache.table = parsed
    return parsed
  }

  function t(key, fallback) {
    var tbl = ensureLoaded()
    if (tbl[key] !== undefined && typeof tbl[key] === "string") return tbl[key]
    return fallback !== undefined ? String(fallback) : String(key)
  }

  function tn(key, n) {
    var tbl = ensureLoaded()
    var v = tbl[key]
    if (v && typeof v === "object") {
      if (n === 1 && typeof v.one === "string") return v.one
      if (typeof v.other === "string") return v.other
    }
    return t(key)
  }
}
