require("./pragma.js")
"use strict"

// Phosphor rules for this plugin's own QML (the vendored kit has its own
// lint in qathode): no hard-coded colours, the shell's singletons qualified
// (QtQuick's Color shadows qs.Commons' Color; qs.Ui has a Toggle of its
// own), square corners, no shader or layer effects, no Controls import,
// and the kit imported rather than re-implemented or shadowed.

const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")

const pluginDir = path.join(__dirname, "..")
const files = ["Panel.qml", "Client.qml"]
for (const dir of ["components", "pages"]) {
  const dirPath = path.join(pluginDir, dir)
  if (!fs.existsSync(dirPath)) continue
  for (const f of fs.readdirSync(dirPath)) if (f.endsWith(".qml")) files.push(path.join(dir, f))
}
const sources = files.map(f => [f, fs.readFileSync(path.join(pluginDir, f), "utf8")])
// Code only: a word in a comment is not a use.
const code = s => s.split("\n").filter(l => !/^\s*\/\//.test(l)).map(l => l.replace(/\s\/\/ .*$/, "")).join("\n")
const kitTypes = fs.readFileSync(path.join(pluginDir, "lib/qathode/qmldir"), "utf8")
  .split("\n").map(l => l.trim().split(/\s+/)).filter(p => /^[A-Z]/.test(p[0]) || p[0] === "singleton")
  .map(p => (p[0] === "singleton" ? p[1] : p[0]))

test("no hex colours: every colour comes from the theme through Phos", () => {
  for (const [f, s] of sources) assert.doesNotMatch(s, /#[0-9a-fA-F]{3,8}\b/, f)
})

test("qs.Commons and qs.Ui are always imported qualified", () => {
  for (const [f, s] of sources) {
    assert.doesNotMatch(s, /^import qs\.Commons\s*$/m, f)
    assert.doesNotMatch(s, /^import qs\.Ui\s*$/m, f)
    assert.doesNotMatch(code(s), /(^|[^.\w])Color\.(accent|foreground|background|urgent|tooltip|popups)/, f + ": Phos roles, not the shell's Color")
  }
})

test("square corners and no shader, layer or alpha-tinted fills", () => {
  for (const [f, s] of sources) {
    assert.doesNotMatch(s, /\bradius\s*:/, f)
    assert.doesNotMatch(s, /layer\.enabled|ShaderEffect|MultiEffect/, f)
    assert.doesNotMatch(s, /Qt\.alpha\(/, f)
  }
})

test("no QtQuick.Controls; tooltips are LazyTip, made only while they show", () => {
  for (const [f, s] of sources) {
    assert.doesNotMatch(s, /^import QtQuick\.Controls/m, f)
    if (f !== "components/LazyTip.qml") assert.doesNotMatch(code(s), /PanelToolTip\s*\{/, f + ": a LazyTip, not a standing popup")
  }
})

test("the kit is imported where its pieces are used", () => {
  const kitUse = new RegExp("(^|[^.\\w])(" + kitTypes.join("|") + ")(\\s*\\{|\\.)", "m")
  for (const [f, s] of sources) {
    if (kitUse.test(code(s))) assert.match(s, /import "(\.\.\/)?lib\/qathode"/, f)
  }
  assert.ok(fs.existsSync(path.join(pluginDir, "lib/qathode/VERSION")))
})

test("no local component shares a kit type's name", () => {
  assert.ok(kitTypes.includes("ActionButton") && kitTypes.includes("Phos"), "read the kit's qmldir")
  for (const f of fs.readdirSync(path.join(pluginDir, "components")))
    assert.ok(!kitTypes.includes(f.replace(/\.qml$/, "")), "components/" + f)
  for (const [f, s] of sources)
    for (const m of s.matchAll(/^\s*component (\w+)\s*:/gm)) assert.ok(!kitTypes.includes(m[1]), f + ": component " + m[1])
})
