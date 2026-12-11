"use strict"
// A stand-in omarchy-ocd for the real-shell check: listens on a socket in
// the check's own runtime directory (never /run/omarchy-oc), sends one
// status line from the fixture to each client, answers every request with
// a refusal (nothing it is asked to do happens anywhere), and after
// `stopMs` closes every connection and stops listening, so the panel goes
// to NO CARRIER.
//   node fake-ocd.cjs <socket path> <status.json> <stopMs>
const net = require("node:net")
const fs = require("node:fs")

const [, , sock, fixture, stopArg] = process.argv
if (!sock || sock.startsWith("/run/omarchy-oc")) throw new Error("refusing the real daemon's socket path: " + sock)
const status = JSON.parse(fs.readFileSync(fixture, "utf8"))
status.event = "status"
const clients = new Set()

const server = net.createServer(c => {
  clients.add(c)
  c.on("close", () => clients.delete(c))
  c.on("error", () => {})
  c.write(JSON.stringify(status) + "\n")
  let buf = ""
  c.on("data", d => {
    buf += d
    let i
    while ((i = buf.indexOf("\n")) >= 0) {
      const line = buf.slice(0, i); buf = buf.slice(i + 1)
      let msg = null
      try { msg = JSON.parse(line) } catch (e) { continue }
      console.log("FAKE got " + (msg && msg.cmd))
      if (msg && msg.id !== undefined && msg.cmd !== "subscribe")
        c.write(JSON.stringify({ id: msg.id, ok: false, error: "realshell fake daemon" }) + "\n")
      else if (msg && msg.id !== undefined)
        c.write(JSON.stringify({ id: msg.id, ok: true, result: {} }) + "\n")
    }
  })
})
server.listen(sock, () => console.log("FAKE listening"))
setTimeout(() => {
  server.close()
  for (const c of clients) c.destroy()
  try { fs.unlinkSync(sock) } catch (e) {}
  console.log("FAKE stopped")
}, Number(stopArg) || 6000)
setTimeout(() => process.exit(0), (Number(stopArg) || 6000) + 20000).unref()
