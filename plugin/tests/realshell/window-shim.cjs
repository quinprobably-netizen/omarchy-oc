"use strict"
// Makes the shell's real KeyboardPanel.qml loadable offscreen, where
// Quickshell has no PanelWindow backend: each PanelWindow becomes a
// FloatingWindow and the layer-shell-only parts (WlrLayershell.*,
// exclusionMode, the screen-edge anchors, the input mask) are dropped.
// The card, its fade (`shown`), the morph, the lazy content Loader and the
// focus handling are the shell's own code, untouched. Fails when the file no
// longer has the shape this expects, so a shell update is noticed.
//   node window-shim.cjs <in KeyboardPanel.qml> <out>
const fs = require("node:fs")

const [, , src, out] = process.argv
const lines = fs.readFileSync(src, "utf8").split("\n")
const counts = { window: 0, layershell: 0, exclusion: 0, anchors: 0, mask: 0 }
const kept = []

function skipBlock(i) {
  // From a line ending in "{" to its matching "}".
  let depth = 0
  for (; i < lines.length; i++) {
    for (const ch of lines[i]) {
      if (ch === "{") depth++
      else if (ch === "}") depth--
    }
    if (depth === 0) return i
  }
  throw new Error("unbalanced block")
}

for (let i = 0; i < lines.length; i++) {
  const line = lines[i]
  if (/^\s*PanelWindow\s*\{\s*$/.test(line)) {
    kept.push(line.replace("PanelWindow", "FloatingWindow"))
    counts.window++
    continue
  }
  if (/^\s*WlrLayershell\.\w+\s*:/.test(line)) {
    counts.layershell++
    // A ternary continues on lines that start with ? or :.
    while (i + 1 < lines.length && /^\s*[?:]/.test(lines[i + 1])) i++
    continue
  }
  if (/^\s*exclusionMode\s*:/.test(line)) { counts.exclusion++; continue }
  if (/^\s*anchors\s*\{\s*$/.test(line)) {
    const end = skipBlock(i)
    const body = lines.slice(i + 1, end).join("\n")
    if (!/^\s*((top|bottom|left|right)\s*:\s*true\s*)+$/.test(body)) throw new Error("unexpected anchors block at " + (i + 1))
    counts.anchors++
    i = end
    continue
  }
  if (/^\s*mask\s*:\s*Region\s*\{\s*$/.test(line)) {
    i = skipBlock(i)
    counts.mask++
    continue
  }
  kept.push(line)
}

const want = { window: 2, exclusion: 2, anchors: 2, mask: 1 }
for (const [k, n] of Object.entries(want)) {
  if (counts[k] !== n) throw new Error(`KeyboardPanel.qml changed shape: ${k} ${counts[k]}, expected ${n}`)
}
if (counts.layershell < 4) throw new Error(`KeyboardPanel.qml changed shape: layershell ${counts.layershell}`)
fs.writeFileSync(out, kept.join("\n"))
