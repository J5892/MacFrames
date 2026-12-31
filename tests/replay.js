// node tests/replay.js FOLDER WxH...: plays FOLDER/WxH.hevc one after the other as one window whose size
// changes, for the headset app's tests, on PORT or 24531. After the last it drops the connection, so the next starts over.
const tls = require('tls'), fs = require('fs'), dir = process.argv[2], sizes = process.argv.slice(3), port = +process.env.PORT || 24531
const units = f => {
  const b = fs.readFileSync(f), at = []
  for (let i = b.indexOf(Buffer.from([0, 0, 1, 70])); i >= 0; i = b.indexOf(Buffer.from([0, 0, 1, 70]), i + 4)) at.push(b[i - 1] === 0 ? i - 1 : i)
  return at.map((a, i) => b.subarray(a, at[i + 1]))
}
const films = sizes.map(s => ({ size: s.split('x').map(Number), units: units(`${dir}/${s}.hevc`) }))
let connections = 0
const packet = (type, body) => { const h = Buffer.alloc(5); h.write(type); h.writeUInt32BE(body.length, 1); return Buffer.concat([h, body]) }
tls.createServer({ cert: fs.readFileSync(`${dir}/host.pem`), key: fs.readFileSync(`${dir}/host.key`) }, async s => {
  let open = true
  s.on('error', () => {}); s.on('close', () => open = false); const n = ++connections
  let rest = Buffer.alloc(0)
  s.on('data', d => { for (rest = Buffer.concat([rest, d]); rest.length >= 5 && rest.length >= 5 + rest.readUInt32BE(1); rest = rest.subarray(5 + rest.readUInt32BE(1))) console.log(`${n}: ${rest.subarray(5, 5 + rest.readUInt32BE(1))}`) })
  for (const { size: [width, height], units } of films) {
    s.write(packet('J', Buffer.from(JSON.stringify({ version: 1, codec: 'hevc', width, height, audio: false, window: { id: 'x', app: 'Replay' } }))))
    if (process.env.POINTER) s.write(packet('J', Buffer.from('{"version":1,"pointer":{"across":true,"gaze":true}}')))
    for (const u of units) { if (!open) return; s.write(packet('V', u)); await new Promise(r => setTimeout(r, 16)) }
  }
  s.destroy()
}).listen(port, '127.0.0.1')
