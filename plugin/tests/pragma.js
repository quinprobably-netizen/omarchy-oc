"use strict"
// The plugin's scripts are `.pragma library` (one shared copy per engine,
// not one per QML instance that imports them) and pull each other in with
// `.import`. Neither line is JavaScript, so under node this hook blanks
// them (keeping line numbers) for every script outside tests/. Each test
// file requires it first.
const Module = require("module")
const fs = require("fs")
const path = require("path")
const pluginDir = path.join(__dirname, "..")
const testsDir = path.join(__dirname, path.sep)
const original = Module._extensions[".js"]
Module._extensions[".js"] = function (module, filename) {
  if (filename.startsWith(pluginDir + path.sep) && !filename.startsWith(testsDir)) {
    let src = fs.readFileSync(filename, "utf8").replace(/^\.(pragma|import)\b.*$/gm, "")
    // A QML library with no node export of its own (the vendored kit):
    // export its top-level functions and vars.
    if (!/\bmodule\.exports\b/.test(src)) {
      const names = [...src.matchAll(/^(?:function|var)\s+([A-Za-z_$][\w$]*)/gm)].map(m => m[1])
      src += "\nmodule.exports = { " + names.join(", ") + " }\n"
    }
    return module._compile(src, filename)
  }
  return original(module, filename)
}
