// node tests/real.js picture|bubble|menus|cursor|input [APP]: the same from the headset's side with a real window, one of
// tests/target.swift. It uses the tests' build, which has the installed app's permissions if both are signed with one certificate; "input" takes the
// pointer and the keyboard for half a minute, "cursor" the pointer for a quarter of one.
const { connect, pinOf } = require('./client'), { execFileSync, spawn, execSync } = require('child_process')
const fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert')
const root = path.join(__dirname, '..'), dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ftmw-')), port = 24511
const phase = process.argv[2] || 'picture', app = process.argv[3] || `${root}/build/tests/MacFrames.app`
const make = name => {
  execFileSync('/usr/bin/openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '30', '-subj', '/CN=' + name,
    '-keyout', `${dir}/${name}.key`, '-out', `${dir}/${name}.pem`], { stdio: 'ignore' })
  return { cert: fs.readFileSync(`${dir}/${name}.pem`, 'utf8'), key: fs.readFileSync(`${dir}/${name}.key`, 'utf8') }
}
const host = make('host'), paired = make('paired'), sleep = ms => new Promise(r => setTimeout(r, ms))
fs.mkdirSync(`${dir}/instance-0`)
fs.writeFileSync(`${dir}/instance-0/sunshine.conf`, `cert = ${dir}/host.pem\npkey = ${dir}/host.key\nfile_state = ${dir}/state.json\n`)
fs.writeFileSync(`${dir}/state.json`, JSON.stringify({ root: { named_devices: [{ name: 'a', cert: paired.cert, uuid: '1', enabled: true }] } }))
const mine = () => { try { return execSync(`pgrep -f -- '--port ${port}'`).toString().trim().split('\n') } catch { return [] } }
const open = () => connect({ port, ...paired, pin: pinOf(host.cert) }), json = p => JSON.parse(p.data)

const target = spawn(`${root}/build/target`), events = []
let rest = ''
target.stdout.on('data', d => { rest += d; const l = rest.split('\n'); rest = l.pop(); events.push(...l.map(JSON.parse)) })
const tell = s => target.stdin.write(s + '\n')
const wait = async (f, ms = 3000) => { for (const end = Date.now() + ms; Date.now() < end; await sleep(10)) { const e = events.find(f); if (e) return e } return null }
const ask = async (command, name) => { const n = events.length; tell(command); return wait((e, i) => i >= n && e.event === name) }
const picture = (packets, name) => {
  fs.writeFileSync(`${dir}/${name}.hevc`, Buffer.concat(packets.filter(p => p.type === 'V').map(p => p.data)))
  return execFileSync(`${root}/build/decode`, [`${dir}/${name}.hevc`, `${root}/build/${name}.png`]).toString().trim()
}
const checks = []
const check = async (name, f) => { try { const r = await f(); checks.push(true); console.log('ok   ', name, r ?? '') } catch (e) { checks.push(false); console.log('FAIL ', name, e.message) } }

const main = async () => {
  execFileSync('/usr/bin/open', ['-n', '-g', app, '--args', '--headless', '--listen', '127.0.0.1', '--port', port, '--sunshine', dir])
  let place = await wait(e => e.event === 'place'), c, meta, id, all = []
  for (let i = 0; i < 50 && !c; i++) { c = await open().catch(() => null); if (!c) await sleep(100) }
  c.send('J', { version: 1, op: 'list' })
  await check('the window is listed', async () => {
    const w = json(await c.next()).windows.find(w => parseInt(w.id.slice(1, 9), 16) === place.id)
    id = w.id; assert.equal(w.title, 'Window panel test'); return `${w.width}x${w.height}`
  })
  c.close(); c = await open()
  const t0 = Date.now()
  c.send('J', { version: 1, window: id, width: 1280, height: 720, fps: 60, bitrate: 30000, follow_window: true })
  meta = json(await c.next())
  if (meta.error) throw new Error(meta.error)
  if (phase === 'picture') await pictures()
  else if (phase === 'bubble') await bubble()
  else if (phase === 'menus') await menus()
  else if (phase === 'cursor') await cursor()
  else await inputs()

  async function pictures() {
    await check('a still, covered window shows', async () => {
      const first = await c.next(); const v = [first, ...await c.collect(2500)]
      return `${picture(v, 'still')}, first after ${first.at - t0} ms, ${v.length} pictures`
    })
    await check('a moving one is smooth', async () => {
      tell('animate 1'); await c.collect(500); const a = await ask('where', 'place'), v = await c.collect(4000), b = await ask('where', 'place'); tell('animate 0'); await c.collect(700)
      const drawn = (b.drawn - a.drawn) / 4, hist = {}; v.slice(1).forEach((p, i) => { const g = Math.round((p.at - v[i].at) / 4) * 4; hist[g] = (hist[g] || 0) + 1 }); console.log('    drawn', drawn, 'a second; gaps', JSON.stringify(hist))
      const gaps = v.slice(1).map((p, i) => p.at - v[i].at).sort((a, b) => a - b)
      assert(v.length > drawn * 4 * .9, v.length + ' pictures'); return `${v.length / 4} a second, gaps median ${gaps[gaps.length >> 1]} 99% ${gaps[gaps.length * .99 | 0]} ms, ${(v.reduce((n, p) => n + p.data.length, 0) * 8 / 4e6).toFixed(1)} Mbit/s`
    })
    await check('two panels at once', async () => {
      const d = await open(); d.send('J', { version: 1, window: id, width: 1280, height: 720, fps: 60, bitrate: 30000, follow_window: true })
      tell('front'); tell('animate 1'); await sleep(700); c.packets.length = d.packets.length = 0; await sleep(3000)
      const r = [c, d].map(x => x.packets.length / 3); tell('animate 0'); tell('back'); d.close(); await c.collect(700)
      assert(r.every(x => x > 50), r.join()); return r.map(x => x.toFixed(0)).join(' and ') + ' a second'
    })
    await check('a resize starts it over at the new size', async () => {
      const at = Date.now(); place = await ask('size 1000 700', 'place'); const v = await c.collect(1800), i = v.findIndex(p => p.type === 'J')
      assert(i >= 0, 'no J'); const m = json(v[i]); assert.deepEqual([m.width, m.height], [1000, 700]); return `${picture(v.slice(i), 'resized')}, after ${v[i].at - at} ms`
    })
    await check('a pop-up over it shows', async () => {
      tell('panel 1'); await c.collect(1500); c.send('C', 'attention hidden'); await c.collect(1300); c.send('C', 'attention view')
      const r = picture(await c.collect(2000), 'panel'); tell('panel 0'); await c.collect(1000); return r
    })
    await check('closing it says so', async () => { tell('quit'); const v = await c.collect(1500); assert.match(v.filter(p => p.type === 'J').map(p => json(p).error).join(), /closed/) })
  }
  async function cursor() {   // the Mac's own pointer, up into the strip, and a menu from there; then the same with the laser
    const m = spawn(`${root}/build/mouse`), b = await open(), g = await open(), said = []; let rest = ''
    m.stdout.on('data', d => { rest += d; const l = rest.split('\n'); rest = l.pop(); said.push(...l.map(JSON.parse)) })
    const mouse = async line => { const n = said.length; m.stdin.write(line + '\n'); for (let i = 0; i < 400 && said.length <= n; i++) await sleep(10); return said.at(-1) }
    const home = await mouse('by 0 0'), chosen = async () => (await ask('text', 'text')).selected
    g.send('J', { version: 1, op: 'grid', width: 400, height: 250, pointer: 1 }); await g.collect(1500); g.send('C', `menus ${id} 1`)
    b.send('J', { version: 1, window: id, width: 1920, height: 1080, fps: 60, bitrate: 30000, pointer: 1 }); await b.collect(1800)
    tell('front'); await sleep(500); place = await ask('where', 'place'); let bar, menu
    await check('past the top of the window it goes to the real menu bar', async () => {
      await mouse(`to ${place.x + 100} ${place.top + 40}`); await sleep(500); bar = await mouse('by 0 -60'); await sleep(200); bar = await mouse('by 1 0'); assert(Math.abs(bar.x - place.x - 100) > 20 || bar.y < place.top - 60, 'it is at ' + [bar.x, bar.y]); return `${bar.x},${bar.y}`
    })
    await check('a click there opens the menu, and it shows on the window', async () => {
      b.packets.length = 0; const r = await mouse('click'); await sleep(500); menu = (await mouse('by 0 0')).menus[0]; assert(menu, 'no menu is open: ' + JSON.stringify(r)); const v = await b.collect(900); fs.writeFileSync(`${dir}/cursor.hevc`, Buffer.concat(v.filter(p => p.type === 'V').map(p => p.data))); return `at ${menu}`
    })
    await check('out of the menu it goes into the window, and back into the menu from there', async () => {
      const inWindow = p => p.x >= place.x && p.x < place.x + place.w && p.y >= place.top && p.y < place.top + place.h, inMenu = p => p.x >= menu[0] && p.x < menu[0] + menu[2] && p.y >= menu[1] && p.y < menu[1] + menu[3]
      await mouse(`to ${menu[0] + 60} ${menu[1] + 30}`); await sleep(200); await mouse(`to ${menu[0] + menu[2] - 6} ${menu[1] + 30}`); await sleep(200); await mouse('by 20 0'); await sleep(200); const out = await mouse('by 2 0')
      assert(inWindow(out) && !inMenu(out), `it is at ${[out.x, out.y]}, the window ${[place.x, place.top, place.w, place.h]}`); assert.equal(out.menus.length, 1, 'the menu is gone')
      await mouse('by -40 0'); await sleep(200); const back = await mouse('by -1 0'); assert(inMenu(back), `and then at ${[back.x, back.y]}, the menu ${menu}`); return `${[out.x, out.y]}, then ${[back.x, back.y]}`
    })
    await check('it goes down into the menu and picks from it', async () => { await mouse(`to ${menu[0] + 60} ${menu[1] + menu[3] - 14}`); await sleep(200); tell('clear'); await mouse('click'); await sleep(500); assert.equal((await mouse('by 0 0')).menus.length, 0, 'the menu is still open') })
    await check('and after that it is back in the window', async () => { const p = await mouse('by 0 6'); assert(p.x >= place.x && p.x < place.x + place.w && p.y >= place.top && p.y < place.top + place.h, 'it is at ' + [p.x, p.y]) })
    const send = s => b.send('C', s)
    await check('the laser opens a menu, and the mouse can go into it from the window', async () => {
      await mouse(`to ${place.x + 300} ${place.top + 300}`); await sleep(1300); send('move 90 14'); await sleep(150); send('button 272 1'); await sleep(60); send('button 272 0'); await sleep(900); menu = (await mouse('by 0 0')).menus[0]; assert(menu, 'no menu')
      send('move 95 52'); await sleep(200); const p = await mouse('by 1 0'); assert(p.x > menu[0] && p.x < menu[0] + menu[2] && p.y > menu[1] && p.y < menu[1] + menu[3], `at ${[p.x, p.y]}, the menu ${menu}`)
      send('move 500 500'); send('button 272 1'); send('button 272 0'); await sleep(500); assert.equal((await mouse('by 0 0')).menus.length, 0, 'a click beside it leaves it open')
    })
    await mouse(`to ${home.x} ${home.y}`); m.kill(); b.close(); g.close()
  }
  async function menus() {   // the strip with the app's menus, for this project's own headset app
    const b = await open(), v = [], g = await open(); let m
    const listed = async () => (await g.collect(900)).filter(p => p.type === 'J').map(json).filter(j => j.windows).at(-1)?.windows.find(w => w.id === id)
    await check('the grid says that its menus are off, and can put them on', async () => {
      g.send('J', { version: 1, op: 'grid', width: 400, height: 250, pointer: 1 }); assert.equal((await listed()).menus, false); await g.collect(1500); g.send('C', `menus ${id} 1`); assert.equal((await listed())?.menus, true)
    })
    await check('its menus are in a strip on top of the window', async () => {
      b.send('J', { version: 1, window: id, width: 1280, height: 720, fps: 60, bitrate: 30000, pointer: 1 }); v.push(...await b.collect(3500)); m = json(v.find(p => p.type === 'J')); assert(!m.error, m.error)
      assert.deepEqual([m.width, m.height], [meta.width, meta.height + 28]); fs.writeFileSync(`${dir}/menus.hevc`, Buffer.concat(v.filter(p => p.type === 'V').map(p => p.data)))
      const out = execFileSync(`${root}/build/decode`, [`${dir}/menus.hevc`, `${root}/build/menus.png`, 'parts', JSON.stringify([[300, 0, 4, 4], [100, 100, 4, 4], [300, 100, 4, 4], [500, 100, 4, 4]])]).toString()
      const [strip, red, green, blue] = out.split('\n').filter(l => l.startsWith('part')).map(l => l.split(' ').slice(1).map(Number))
      assert(Math.max(...strip) < 70 && strip[2] > 25, 'the strip is ' + strip); assert(red[0] > 200 && green[1] > 200 && blue[2] > 200, 'the window is ' + [red, green, blue].join(' | ')); return `${m.width}x${m.height}`
    })
    await check('one too tall for the headset\'s screen is made smaller than that, not just as tall', async () => {
      const d = await open(); d.send('J', { version: 1, window: id, width: 1280, height: 600, fps: 60, bitrate: 30000, pointer: 1 }); const j = json(await d.next()); d.close(); assert(!j.error, j.error)
      assert(j.height < 599 && j.height > 590, j.height + ' high'); assert(Math.abs(j.width / j.height - m.width / m.height) < .01, 'another shape'); return `${j.width}x${j.height}`
    })
    await check('and off again while it is shown', async () => {
      await g.collect(1500); b.packets.length = 0; g.send('C', `menus ${id} 0`); const j = (await b.collect(1500)).filter(p => p.type === 'J').map(json).find(j => j.width); assert(j, 'no new size'); assert.deepEqual([j.width, j.height], [meta.width, meta.height])
    })
    b.close(); g.close()
  }
  async function bubble() {
    const v = []
    const start = async () => { v.push(...await c.collect(1800)); v.splice(0, v.map(p => p.type).lastIndexOf('J')) }
    // Every picture since the start, against the first: what changed in a thousand of the pixels inside, and at the edges.
    const changes = name => execFileSync(`${root}/build/decode`, (picture(v, name), [`${dir}/${name}.hevc`, `${root}/build/${name}.png`, 'each'])).toString()
      .split('\n').filter(l => l.startsWith('picture')).map(l => l.split(' ').slice(2).map(Number))
    const still = all => { const i = all.findIndex(([inside, edge]) => inside > 3 || edge > 20); assert(i < 0, `picture ${i + 1} of ${all.length} changed: ${all[i]} in a thousand`); return `${all.length} pictures` }
    await check('a bubble that comes and goes leaves the rest of every picture as it was', async () => {
      await ask('size 1001 701', 'place'); await start()
      tell('bubble 1'); v.push(...await c.collect(1500)); picture(v, 'bubble'); tell('bubble 0'); v.push(...await c.collect(1500)); return still(changes('after'))
    })
    await check('and so do many, one right after the other', async () => {
      for (let i = 0; i < 12; i++) { tell('bubble 1'); v.push(...await c.collect(60 + i * 35)); tell('bubble 0'); v.push(...await c.collect(60 + i * 20)) }
      v.push(...await c.collect(1200)); return still(changes('after'))
    })
    await check('a menu shows, and is gone after', async () => {
      tell('panel 2'); v.push(...await c.collect(1300)); const [open] = changes('menu').slice(-1); tell('panel 0'); v.push(...await c.collect(1300)); const [shut] = changes('after').slice(-1)
      assert(open[0] > 60 && open[1] < 20, 'with it ' + open); assert(shut[0] <= 3, 'after it ' + shut); return `${open[0]} in a thousand of the pixels changed, then ${shut[0]}`
    })
    await check('a sheet shows (macOS dims the window under it)', async () => {
      tell('sheet'); v.push(...await c.collect(1800)); const [open] = changes('sheet').slice(-1); assert(open[0] > 30, 'with it ' + open); tell('unsheet'); v.push(...await c.collect(1200)); return `${open[0]} in a thousand`
    })
    for (const [name, command] of [['a dialog to choose a file shows, and is gone after', 'files'], ['and one that isn\'t attached to the window', 'files alone']]) await check(name, async () => {
      tell(command); v.push(...await c.collect(3500)); const [open] = changes(command.replace(' ', '-')).slice(-1); tell('files done'); v.push(...await c.collect(1800)); const [shut] = changes('after').slice(-1)
      // (the title bar may look active after, or not)
      assert(open[0] > 60 && open[0] < 900, 'with it ' + open); assert(shut[0] < 45, 'after it ' + shut); return `${open[0]} in a thousand of the pixels changed, then ${shut[0]}`
    })
    await check('it goes on while the window shrinks and grows', async () => {
      const sizes = []
      for (const [w, h] of [[900, 601], [1001, 701], [1200, 760]]) {
        await ask(`size ${w} ${h}`, 'place'); const got = await c.collect(1800), i = got.map(p => p.type).lastIndexOf('J')
        assert(i >= 0, 'no word of the new size'); const m = json(got[i]); assert(!m.error, m.error); assert.deepEqual([m.width, m.height], [w & ~1, h & ~1])
        sizes.push(picture(got.slice(i), 'resized'))
      }
      return sizes.join('; ')
    })
  }
  async function inputs() {
    const send = s => c.send('C', s), at = ([x, y]) => [x * meta.width / place.w, y * meta.height / place.h].map(v => v.toFixed(1)).join(' ')
    const spot = (fx, fy) => [place.canvas[0] + (fx - .5) * place.canvasSize[0], place.canvas[1] + (fy - .5) * place.canvasSize[1]]
    const press = async (b = 272) => { send(`button ${b} 1`); await sleep(40); send(`button ${b} 0`); await sleep(60) }
    const near = (e, x, y) => { assert(e, 'nothing came'); assert(Math.abs(e.x - x) <= 1.5 && Math.abs(e.y - y) <= 1.5, `came at ${e.x},${e.y} for ${x},${y}`) }
    const n = () => { const k = events.length; return (name, ms) => wait((e, i) => i >= k && e.event === name, ms) }
    const keep = setInterval(() => all.push(...c.packets.splice(0)), 20)
    await check('a click raises a covered window and lands', async () => {
      const got = n(), t = Date.now(); send('move ' + at(spot(.25, .5))); await press(); const e = await got('down'); near(e, 200, 130); return `${Date.now() - t} ms with the release`
    })
    await sleep(700)
    await check('a double-click', async () => { const k = events.length; send('move ' + at(spot(.5, .5))); await press(); await press(); assert(await wait((e, i) => i >= k && e.event === 'down' && e.clicks === 2)) })
    await check('a drag', async () => {
      const got = n(); await sleep(600); send('move ' + at(spot(.1, .3))); send('button 272 1')
      for (let i = 1; i <= 20; i++) { send('move ' + at(spot(.1 + i * .03, .3 + i * .02))); await sleep(10) }
      send('button 272 0'); assert(await got('drag'), 'no drag'); near(await got('up'), 560, 182)
    })
    await check('scrolling', async () => { const got = n(); send('move ' + at(spot(.5, .5))); send('scroll 0 1'); const e = await got('scroll'); assert(e, 'nothing came'); assert(e.dy < 0, 'the wrong way: ' + e.dy); return `dy ${e.dy}` })
    await check('the middle button', async () => { const got = n(); await press(274); assert.equal((await got('other'))?.number, 2) })
    await check('a right-click menu shows and takes a choice', async () => {
      const got = n(); await sleep(600); send('move ' + at(spot(.3, .3))); await press(273); await sleep(700)
      const from = all.length; c.send('C', 'move ' + at([spot(.3, .3)[0] + 60, spot(.3, .3)[1] + 40])); await sleep(500)
      const i = all.map(p => p.type).lastIndexOf('J'), shown = picture(all.slice(Math.max(0, i)), 'menu')
      await press(); const e = await got('chosen'); assert(e, `no choice came (${shown})`); return `chose ${e.tag}, ${all.length - from} pictures`
    })
    await check('a pop-up button', async () => {
      const got = n(); await sleep(600); send('move ' + at(place.choice)); await press(); await sleep(600)
      send('move ' + at([place.choice[0], place.choice[1] + 48])); await sleep(200); await press(); const e = await got('picked'); assert(e, 'no choice came'); return e.title
    })
    await check('typing', async () => {
      await sleep(600); send('move ' + at(place.text)); await press(); tell('clear'); await sleep(200)
      const key = async (k, ...held) => { for (const h of held) send(`key ${h} 1`); send(`key ${k} 1`); await sleep(15); send(`key ${k} 0`); for (const h of held) send(`key ${h} 0`); await sleep(15) }
      await key(35, 42); for (const k of [18, 38, 38, 24, 57]) await key(k); await key(2, 42); await key(51); await key(3); await key(28); await key(21)
      await sleep(200); const e = await ask('text', 'text'); assert.equal(e.text, 'Hello !,2\ny')
      await key(30, 125); await sleep(150); const s = await ask('text', 'text'); assert.equal(s.selected, 11, 'Command-A chose ' + s.selected)
      await key(14); await sleep(100); assert.equal((await ask('text', 'text')).text, '')
    })
    await check('a held letter offers its accents, as on a Mac keyboard', async () => {
      send('key 49 1'); await sleep(1200); send('key 49 0'); await sleep(300); const i = all.map(p => p.type).lastIndexOf('J'), t = await ask('text', 'text')
      const r = picture(all.slice(Math.max(0, i)), 'accents'); send('key 1 1'); send('key 1 0'); await sleep(200); tell('clear'); return `${t.text.length} letters, ${r}`
    })
    await check('a held key repeats and stops', async () => {
      send('key 57 1'); await sleep(1200); send('blur'); await sleep(150); const a = (await ask('text', 'text')).text.length; await sleep(500); const b = (await ask('text', 'text')).text.length
      assert(a > 2, a + ' letters'); assert.equal(a, b, 'it went on'); return a + ' letters'
    })
    await check('dragging the title bar moves the window', async () => {
      const before = await ask('where', 'place'); await sleep(600); send('move ' + at([before.w / 2, 14])); send('button 272 1'); await sleep(60)
      for (let i = 1; i <= 20; i++) { send('move ' + at([before.w / 2 + i * 5, 14 + i * 3])); await sleep(16) }
      send('button 272 0'); await sleep(300); place = await ask('where', 'place'); const d = [place.x - before.x, place.top - before.top]
      assert(Math.abs(d[0] - 100) < 4 && Math.abs(d[1] - 60) < 4, 'moved ' + d); return 'by ' + d
    })
    await check('clicks still land after the move', async () => { const got = n(); send('move ' + at(spot(.75, .5))); await press(); near(await got('down'), 600, 130) })
    await check('a sheet shows and takes a click', async () => {
      const got = n(); tell('sheet'); const { button } = await got('sheet'); await sleep(500)
      const r = picture(all.slice(Math.max(0, all.map(p => p.type).lastIndexOf('J'))), 'sheet'); send('move ' + at(button)); await press()
      assert((await got('answered'))?.first, 'not pressed, ' + r); return r
    })
    clearInterval(keep); assert(!c.closed, 'the connection ended')
  }
  c.close()
}
main().catch(e => { console.log('FAIL ', e); checks.push(false) }).finally(() => {
  target.kill(); for (const p of mine()) try { process.kill(+p) } catch {}
  fs.rmSync(dir, { recursive: true, force: true })  // (made above)
  process.exit(checks.every(Boolean) ? 0 : 1)
})
