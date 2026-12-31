// node tests/run.js: starts the app on a spare port with made-up Sunshine files and checks the
// protocol from the headset's side. It uses the test picture, so it needs no permission.
const { connect, pinOf } = require('./client'), { execFileSync, spawn } = require('child_process')
const fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert'), crypto = require('crypto')
const root = path.join(__dirname, '..'), dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ftmw-')), port = 24501
const TEST = '{00000000-4d57-8000-0000-746573747061}'
const make = name => {
  execFileSync('/usr/bin/openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '30', '-subj', '/CN=' + name,
    '-keyout', `${dir}/${name}.key`, '-out', `${dir}/${name}.pem`], { stdio: 'ignore' })
  return { cert: fs.readFileSync(`${dir}/${name}.pem`, 'utf8'), key: fs.readFileSync(`${dir}/${name}.key`, 'utf8') }
}
const host = make('host'), paired = make('paired'), stranger = make('stranger'), disabled = make('disabled')
const state = devices => fs.writeFileSync(`${dir}/instance-1/state.json`, JSON.stringify({ root: { named_devices: devices } }))
for (const n of [0, 1]) {
  fs.mkdirSync(`${dir}/instance-${n}`)
  fs.writeFileSync(`${dir}/instance-${n}/sunshine.conf`, `# a comment = x\ncert = ${dir}/host.pem\npkey = ${dir}/host.key\nfile_state = ${dir}/instance-${n}/state.json\n`)
}
const both = [{ name: 'a', cert: paired.cert, uuid: '1', enabled: true }, { name: 'b', cert: disabled.cert, uuid: '2', enabled: 'false' }]
state(both)
const app = spawn(`${root}/build/tests/MacFrames.app/Contents/MacOS/macframes`,
  ['--headless', '--only-pattern', '--noise', '--listen', '127.0.0.1', '--port', port, '--sunshine', dir])
let log = ''
app.stdout.on('data', d => log += d); app.stderr.on('data', d => log += d)
// GitHub's Macs are shared and encode slowly, so there how fast it is doesn't count, only that it's right.
const slowMac = !!process.env.CI, fast = (ok, message) => assert(ok || slowMac, message)
const pin = pinOf(host.cert), sleep = ms => new Promise(r => setTimeout(r, ms))
const open = (who = paired, more = {}) => connect({ port, ...who, pin, ...more })
const json = p => JSON.parse(p.data)
const start = async (more = {}, request = {}) => {
  const c = await open(paired, more)
  c.send('J', { version: 1, window: TEST, width: 1280, height: 720, fps: 60, bitrate: 20000, follow_window: true, ...request })
  return c
}
const refused = async who => { try { const c = await open(who); c.send('J', { version: 1, op: 'list' }); return await c.next(1500) === null } catch { return true } }
const tests = {
  async 'a paired client gets the list'() {
    const c = await open(); c.send('J', { version: 1, op: 'list' })
    const { windows, version } = json(await c.next())
    console.log('   ', c.s.getProtocol(), c.s.getCipher().name)
    assert.equal(version, 1)
    for (const w of windows) {
      assert.match('kwin:' + w.id, /^kwin:\{[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\}$/)
      assert(w.width % 2 === 0 && w.height % 2 === 0 && w.title && typeof w.minimized === 'boolean')
    }
    assert(windows.some(w => w.id === TEST)); console.log('   ', windows.length, 'windows')
  },
  async 'others are refused: unpaired, disabled, no certificate, one removed since'() {
    assert(await refused(stranger), 'stranger'); assert(await refused(disabled), 'disabled'); assert(await refused({}), 'none')
    // The paired client's certificate without its key: one with the same modulus, so that TLS here
    // takes the pair, but which signs wrong. A certificate is no secret; the key is what counts.
    const jwk = crypto.createPrivateKey(paired.key).export({ format: 'jwk' }), other = crypto.createPrivateKey(stranger.key).export({ format: 'jwk' })
    const forged = crypto.createPrivateKey({ key: { ...other, n: jwk.n, e: jwk.e }, format: 'jwk' }).export({ type: 'pkcs1', format: 'pem' })
    assert(await refused({ cert: paired.cert, key: forged }), 'forged')
    state(both.slice(1)); assert(await refused(paired), 'removed'); state(both)
  },
  async 'headsets that vanish mid-picture end their stream only'() {
    for (let i = 0; i < 12; i++) { const c = await start({}, { bitrate: 100000 }); await c.next(); c.raw.pause(); await sleep(150); c.raw.resetAndDestroy() }
    const c = await start(); assert.equal((await c.next()).type, 'J'); c.close()
  },
  async 'the picture plays: J first, 60 fps, one keyframe'() {
    const c = await start(), j = await c.next(), meta = json(j)
    assert.deepEqual([j.type, meta.version, meta.codec, meta.width, meta.height, meta.audio], ['J', 1, 'hevc', 1280, 720, false])
    const v = (await c.collect(4000)).filter(p => p.type === 'V'); c.close()
    fs.writeFileSync(`${dir}/out.hevc`, Buffer.concat(v.map(p => p.data)))
    const vps = v.filter(p => (p.data[4] >> 1 & 63) === 32).length
    assert.equal(vps, 1); assert(v.length > 10); fast(v.length > 200, v.length + ' frames')
    const out = execFileSync(`${root}/build/decode`, [`${dir}/out.hevc`, `${root}/build/picture.png`]).toString().trim()
    console.log('   ', v.length, 'frames,', out); assert(out.startsWith(`decoded ${v.length}, failed 0, 1280x720`))
  },
  async 'hidden for a second stops it, and seen again starts it over'() {
    const c = await start(); await c.next(); await c.collect(500)
    c.send('C', 'attention hidden'); await c.collect(1500); assert.equal((await c.collect(1000)).length, 0)
    c.send('C', 'attention view'); const back = await c.collect(1000); c.close()
    assert.equal(back[0].type, 'J'); assert.equal(back[1].data[4] >> 1 & 63, 32); fast(back.length > 30, back.length + ' frames')
  },
  async 'the switches for the pointer, only for an app that knows them'() {
    const c = await open(), lists = async () => (await c.collect(700)).filter(p => p.type === 'J').map(json).filter(j => j.windows)
    c.send('J', { version: 1, op: 'grid', width: 400, height: 250, pointer: 1 }); assert.deepEqual((await lists())[0].pointer, { across: false, gaze: false })
    c.send('C', 'pointer across 1'); assert.deepEqual((await lists()).at(-1).pointer, { across: true, gaze: false })
    c.send('C', 'pointer gaze 1'); assert.deepEqual((await lists()).at(-1).pointer, { across: true, gaze: true })
    c.send('C', 'pointer across 0'); await lists(); c.send('C', 'pointer gaze 0'); assert.deepEqual((await lists()).at(-1).pointer, { across: false, gaze: false })
    c.send('C', 'pointer sideways 1'); assert(json((await c.collect(500)).at(-1)).error); c.close()
    const old = await open(); old.send('J', { version: 1, op: 'grid', width: 400, height: 250 }); assert(!('pointer' in json(await old.next()))); await old.collect(300)
    old.send('C', 'pointer across 1'); assert(json((await old.collect(500)).at(-1)).error); old.close()
  },
  async 'places and looks are taken, nonsense ends it, and an older app can\'t send them'() {
    const c = await start({}, { pointer: 1 }); await c.next()
    c.send('C', 'place -0.5 0.9 -1.3 0.98 0 0 0 0.55 0 0 1.2 0'); c.send('C', 'gaze 0 1.2 0 0 0 -1'); c.send('C', 'place off'); c.send('C', 'gaze off')
    assert((await c.collect(500)).every(p => p.type === 'V')); assert(!c.closed)
    for (const bad of ['place 1 2 3', 'place 0 0 0 0 0 0 0 0 0 0 0 0', 'place nan 0 0 1 0 0 0 1 0 0 0 0', 'gaze 0 0 0 0 0 0', 'gaze 1 2', 'place 1e9 0 0 1 0 0 0 1 0 0 0 0']) {
      const b = await start({}, { pointer: 1 }); await b.next(); b.send('C', bad); assert((await b.collect(600)).some(p => p.type === 'J' && json(p).error), bad); b.close()
    }
  },
  async 'the grid: the list, a picture of each window, and a new one when asked again'() {
    const c = await open(); c.send('J', { version: 1, op: 'grid', width: 400, height: 250 })
    const picture = p => { const n = p.data[0]; return { name: p.data.subarray(1, 1 + n).toString(), jpeg: p.data.subarray(1 + n) } }
    const list = json(await c.next()), first = picture(await c.next()), round = json(await c.next())
    assert.deepEqual(list.windows.map(w => w.id), [TEST]); assert.equal(first.name, TEST); assert(round.round)
    fs.writeFileSync(`${root}/build/grid.jpg`, first.jpeg)
    const size = execFileSync('/usr/bin/sips', ['-g', 'pixelWidth', '-g', 'pixelHeight', `${root}/build/grid.jpg`]).toString().match(/\d+(?=\n)/g).slice(-2)
    assert.deepEqual(size, ['400', '225'])
    assert.equal((await c.collect(500)).length, 0, 'unasked')
    c.send('C', 'again')
    const p = await c.next(), second = picture(p); assert.equal(p.type, 'P', 'the same list again'); assert(!second.jpeg.equals(first.jpeg)); c.close()
    console.log('   ', first.jpeg.length, 'bytes')
  },
  async 'a short look away does not'() {
    const c = await start(); await c.next(); c.send('C', 'attention hidden'); await c.collect(400); c.send('C', 'attention focused')
    const v = await c.collect(1500); c.close(); assert(v.every(p => p.type === 'V'))
  },
  async 'bad requests get an error, not a stream'() {
    for (const r of [{ version: 2 }, { version: 1, op: 'audio' }, { version: 1, op: 'grid', width: 9999, height: 250 }, { version: 1, window: '{00000001-4d57-8000-0000-000000000000}', fps: 60, bitrate: 1000 },
      { version: 1, window: TEST, fps: 0, bitrate: 1000 }, { version: 1, window: TEST }]) {
      const c = await open(); c.send('J', r); assert(json(await c.next()).error, JSON.stringify(r)); c.close()
    }
    const c = await open(); c.s.write(Buffer.from([67, 255, 255, 255, 255])); assert(json(await c.next()).error); c.close()
  },
  async 'a slow link gets fewer pictures and bits, not old ones'() {
    // 30 Mbit/s, for a stream that wants 100
    const relay = spawn('/usr/bin/python3', ['-I', `${__dirname}/relay.py`, port + 1, port, 3_750_000]); await Promise.race([new Promise(r => relay.stdout.once('data', r)), sleep(20000)])
    const c = await start({ port: port + 1 }, { bitrate: 100000 }); await c.next()
    await c.collect(7000); const before = c.bytes, v = (await c.collect(5000)).filter(p => p.type === 'V'); c.close(); relay.kill()
    const age = v.map(p => p.at - Number(p.data.subarray(p.data.lastIndexOf(Buffer.from([0, 0, 0, 1, 124, 1])) + 6).toString())).sort((a, b) => a - b)
    const [mid, late] = [age[age.length >> 1], age[Math.floor(age.length * 0.95)]]
    console.log('   ', Math.round((c.bytes - before) * 8 / 5000), 'kbit/s,', v.length / 5, 'fps,', mid, 'ms old,', late, 'at worst')
    assert(v.length > 10); fast(late < 400, late + ' ms old')
  },
}
;(async () => {
  let failed = 0
  for (let i = 0; i < 50 && !log.includes('listening'); i++) await sleep(100)
  const only = process.argv[2]
  const run = async ([name, test]) => {
    if (only && !name.includes(only)) return
    try { await test(); console.log('ok  ', name) } catch (e) { failed++; console.log('FAIL', name, '\n', e.message) }
  }
  // The first ones change who's paired, and the third loads the Mac, so they go alone; the rest wait more than they work.
  const all = Object.entries(tests)
  const alone = slowMac ? all.length : 3
  for (const t of all.slice(0, alone)) await run(t)
  await Promise.all(all.slice(alone).map(run))
  app.kill('SIGTERM')
  const code = await Promise.race([new Promise(r => app.on('exit', r)), sleep(3000).then(() => 'still running')])
  if (code !== 0) { failed++; console.log('FAIL quits cleanly:', code); app.kill('SIGKILL') }
  if (failed || process.env.LOG) console.log(log)
  fs.rmSync(dir, { recursive: true })
  process.exit(failed ? 1 : 0)
})()
