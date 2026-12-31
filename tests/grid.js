// node tests/grid.js FOLDER: a made-up Mac with a dozen windows for the headset app's grid (tests/headset.sh).
// Pictures are macOS's own wallpapers and icons, cut to different shapes; two windows have none.
const tls = require('tls'), fs = require('fs'), { execFileSync } = require('child_process'), dir = process.argv[2], port = 24541
const sips = (...a) => execFileSync('/usr/bin/sips', a, { stdio: 'ignore' })
const papers = fs.readdirSync('/System/Library/Desktop Pictures/.thumbnails').filter(f => f.endsWith('.heic')).map(f => '/System/Library/Desktop Pictures/.thumbnails/' + f)
const apps = [['Calculator', '', 1], ['Finder', 'Projects', 1.6], ['Finder', 'Downloads', 1.9], ['Maps', 'A window whose title is far too long to fit under its picture in the grid', 1.6],
  ['Music', 'Music', 1.3], ['Notes', 'Einkaufsliste – 買い物リスト 🛒', 0.7], ['Notes', 'Second note', 2.6], ['Preview', 'Scan 4.pdf', 0.6], ['System Settings', 'Displays', 0.8],
  ['Terminal', 'dev — zsh — 80×24', 1.5], ['TextEdit', 'Untitled', 1.4], ['Weather', '', 1.6]]
// "demo" after the folder: made-up apps instead, from art/draw.sh mocks, for the README's picture.
const demo = process.argv[3] === 'demo' && [['Editor', 'orbit.swift', 'editor'], ['Notes', 'Weekend trip', 'notes'], ['Calendar', 'January', 'calendar'], ['Music', 'Night drive', 'music'], ['Messages', 'Saturday plans', 'chat'], ['Budget', 'Monthly budget', 'budget']]
if (demo) apps.splice(0, apps.length, ...demo.map(([app, title, file]) => { const b = fs.readFileSync(`${dir}/${file}.png`); return [app, title, b.readUInt32BE(16) / b.readUInt32BE(20)] }))
const packet = (type, body) => { const h = Buffer.alloc(5); h.write(type); h.writeUInt32BE(body.length, 1); return Buffer.concat([h, body]) }
const named = (name, data) => packet('P', Buffer.concat([Buffer.from([Buffer.byteLength(name)]), Buffer.from(name), data]))
const id = i => `{0000000${i.toString(16)}-4d57-8000-0000-000000000000}`
const windows = apps.map(([app, title, shape], i) => ({ id: id(i), app, title: title || app, width: 1200, height: Math.round(1200 / shape / 2) * 2, minimized: !demo && i === 7, elsewhere: !demo && i === 8, menus: app === 'Notes' }))
const pictures = apps.map(([app, , shape], i) => {
  if (!demo && (i === 7 || i === 8)) return null
  const [w, h] = shape > 5 / 3 ? [396, Math.round(396 / shape)] : [Math.round(237 * shape), 237], out = `${dir}/shot-${i}.jpg`
  sips('-s', 'format', 'jpeg', '-z', h, w, demo ? `${dir}/${demo[i][2]}.png` : papers[i % papers.length], '--out', out)
  return fs.readFileSync(out)
})
const icons = demo ? Object.fromEntries(demo.map(([app, , file]) => [app, fs.readFileSync(`${dir}/icon-${file}.png`)])) : Object.fromEntries([...new Set(apps.map(a => a[0]))].map(app => {
  const at = app === 'Finder' ? '/System/Library/CoreServices/Finder.app' : [`/System/Applications/${app}.app`, `/System/Applications/Utilities/${app}.app`].find(fs.existsSync)
  const r = at + '/Contents/Resources/', all = fs.readdirSync(r).filter(f => f.endsWith('.icns')), icns = all.find(f => /icon|finder/i.test(f)) || all[0], out = `${dir}/icon-${app}.png`
  if (icns) sips('-s', 'format', 'png', '-z', 96, 96, r + icns, '--out', out)
  return [app, fs.existsSync(out) ? fs.readFileSync(out) : null]
}))
tls.createServer({ cert: fs.readFileSync(`${dir}/host.pem`), key: fs.readFileSync(`${dir}/host.key`) }, s => {
  s.on('error', () => {})
  let first = true
  s.on('data', d => {
    const said = d.subarray(5).toString()
    if (said.includes('"window":"{0000000c-')) return s.write(packet('J', Buffer.from('{"error":"The selected window has closed","close":true}')))   // (as the Mac's menu does)
    console.log('grid:', said)
    if (first) {
      const [w, h] = [JSON.parse(said).width, JSON.parse(said).height]
      if (!(w > 100 && h > 100)) return s.destroy()
      s.write(packet('J', Buffer.from(JSON.stringify({ version: 1, windows, pointer: { across: true, gaze: false }, ...(process.env.NEWEST && { app: { version: process.env.NEWEST, newest: process.env.NEWEST } }) }))))
      for (const [app, png] of Object.entries(icons)) if (png) s.write(named('icon:' + app, png))
      pictures.forEach((p, i) => p && s.write(named(id(i), p)))
    } else s.write(named(id(0), pictures[demo ? 0 : 1]))   // (the first window looks different the second time)
    first = false
    s.write(packet('J', Buffer.from('{"version":1,"round":true}')))
  })
}).listen(port, '127.0.0.1', () => console.log('ready'))
