// A stand-in for Frametop's ft-stream (stream/kwin-window.h): the same requests, checks and limits.
const net = require('net'), tls = require('tls'), fs = require('fs'), crypto = require('crypto')
const pinOf = cert => 'sha256//' + crypto.createHash('sha256').update(crypto.createPublicKey(
  new crypto.X509Certificate(cert).toString()).export({ type: 'spki', format: 'der' })).digest('base64')
exports.pinOf = pinOf
exports.connect = ({ port, cert, key, pin }) => new Promise((ok, no) => {
  const raw = net.connect(port, '127.0.0.1'), s = tls.connect({ socket: raw, cert, key, rejectUnauthorized: false, minVersion: 'TLSv1.2', ciphers: 'DEFAULT@SECLEVEL=2' })
  const c = { s, raw, packets: [], wake: () => {}, closed: false, bytes: 0 }
  let buf = Buffer.alloc(0)
  raw.on('error', () => {})
  s.on('error', e => { c.closed = true; no(e); c.wake() })
  s.on('close', () => { c.closed = true; no(new Error('closed')); c.wake() })
  s.on('secureConnect', () => {
    if (pin && pinOf(s.getPeerCertificate().raw) !== pin) return s.destroy(new Error('wrong pin'))
    ok(c)
  })
  s.on('data', d => {
    c.bytes += d.length
    buf = Buffer.concat([buf, d])
    while (buf.length >= 5) {
      const type = String.fromCharCode(buf[0]), n = buf.readUInt32BE(1)
      if (!'JVP'.includes(type) || !n || n > (type === 'J' ? 1 << 20 : 4 << 20)) return s.destroy(new Error('malformed frame'))
      if (buf.length < 5 + n) break
      c.packets.push({ type, data: buf.subarray(5, 5 + n), at: Date.now() })
      buf = buf.subarray(5 + n)
    }
    c.wake()
  })
  c.send = (type, body) => {
    const b = Buffer.from(typeof body === 'string' ? body : JSON.stringify(body)), h = Buffer.alloc(5)
    h.write(type); h.writeUInt32BE(b.length, 1)
    s.write(Buffer.concat([h, b]))
  }
  c.next = async (ms = 5000) => {
    const end = Date.now() + ms
    while (!c.packets.length) {
      if (c.closed || Date.now() > end) return null
      await new Promise(r => { c.wake = r; setTimeout(r, 50) })
    }
    return c.packets.shift()
  }
  c.collect = async ms => { await new Promise(r => setTimeout(r, ms)); return c.packets.splice(0) }
  c.close = () => s.destroy()
})
