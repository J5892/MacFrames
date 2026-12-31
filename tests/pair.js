// node tests/pair.js: this app's own pairing, from the headset's side, with made-up everything.
const { connect, pinOf } = require('./client'), { execFileSync, spawn } = require('child_process')
const fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert'), crypto = require('crypto')
const root = path.join(__dirname, '..'), dir = fs.mkdtempSync(path.join(os.tmpdir(), 'ftmw-')), port = 24551, own = 24552
const make = name => {
  execFileSync('/usr/bin/openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '30', '-subj', '/CN=' + name,
    '-keyout', `${dir}/${name}.key`, '-out', `${dir}/${name}.pem`], { stdio: 'ignore' })
  return { cert: fs.readFileSync(`${dir}/${name}.pem`, 'utf8'), key: fs.readFileSync(`${dir}/${name}.key`, 'utf8') }
}
const der = pem => new crypto.X509Certificate(pem).raw, sha = (...b) => crypto.createHash('sha256').update(Buffer.concat(b)).digest()
const sleep = ms => new Promise(r => setTimeout(r, ms)), json = p => JSON.parse(p.data)
let app, out = ''
const run = (...more) => {
  out = ''
  app = spawn(`${root}/build/tests/MacFrames.app/Contents/MacOS/macframes`,
    ['--headless', '--only-pattern', '--listen', '127.0.0.1', '--port', port, '--own-port', own, '--own', `${dir}/own`, ...more])
  app.stdout.on('data', d => out += d); app.stderr.on('data', d => out += d)
  return said('for headsets paired with this app')
}
const quit = () => new Promise(r => { app.on('exit', r); app.kill() })
const said = async (what, ms = 5000) => { for (const end = Date.now() + ms; Date.now() < end; await sleep(20)) if (out.includes(what)) return; throw new Error(`never said "${what}": ${out}`) }
const tell = async (line, answer) => { out = ''; app.stdin.write(line + '\n'); if (answer) await said(answer) }
const open = (who, p = own) => connect({ port: p, ...who })
const ask = async (who, body, p) => { const c = await open(who, p); c.send('J', { version: 1, ...body }); const a = await c.next(); c.close(); return a && json(a) }
// The headset's half of Proof. `as` lets it lie about whose certificates it saw.
const prove = async (c, code, mine, as = {}) => {
  const both = Buffer.concat([sha(der(as.headset || mine)), sha(as.mac || c.s.getPeerCertificate().raw)])
  const hash = (role, i, nonce) => sha(Buffer.from(`macframes pairing 1 ${role}`), Buffer.from([i, code >> (19 - i) & 1]), nonce, both)
  for (let i = 0; i < 20; i++) {
    const nonce = crypto.randomBytes(32)
    c.send('J', { commit: hash('headset', i, nonce).toString('base64') })
    const theirs = json(await c.next()); if (theirs.error) return { round: i, ...theirs }
    c.send('J', { nonce: nonce.toString('base64') })
    const opened = json(await c.next()); if (opened.error) return { round: i, ...opened }
    if (!hash('mac', i, Buffer.from(opened.nonce, 'base64')).equals(Buffer.from(theirs.commit, 'base64'))) return { round: i, error: 'the Mac has another code' }
  }
  return 'paired'
}
const pair = async (who, typed, shown = typed, as) => {
  const c = await open(who); c.send('J', { version: 1, op: 'pair', name: 'test frame' })
  assert.equal(json(await c.next()).pair, 'code')
  await tell('code ' + typed)
  assert.equal(json(await c.next()).pair, 'go')
  const r = await prove(c, shown, who.cert, as); await said('paired: '); c.close()
  return r
}
const [frame, other, sun, host] = ['frame', 'other', 'sun', 'host'].map(make), LIST = { op: 'list' }
const no = /isn't paired/, tests = {
  async 'a stranger gets nothing, and can pair only when asked to'() {
    for (const r of [LIST, { op: 'grid', width: 400, height: 250 }, { window: '{00000000-4d57-8000-0000-746573747061}', fps: 60, bitrate: 1000 }, { op: 'enroll', name: 'x', cert: der(frame.cert).toString('base64') }])
      assert.match((await ask(frame, r)).error, no)
    assert.match((await ask(frame, { op: 'pair', name: 'x' })).error, /Pair a headset/)
    await assert.rejects(async () => { const c = await open({}); c.send('J', { version: 1, ...LIST }); if (await c.next(1000) === null) throw new Error('nothing') })
  },
  async 'its files are only for this user'() {
    assert.equal(fs.statSync(`${dir}/own`).mode & 0o777, 0o700); assert.equal(fs.statSync(`${dir}/own/mac.key`).mode & 0o777, 0o600)
  },
  async 'wrong codes fail, whichever digit is wrong'() {
    await tell('pair', 'pairing')
    for (const [typed, shown] of [[123456, 123457], [234567, 654321], [1, 524289], [999999, 0]]) { const r = await pair(frame, typed, shown); assert(r.error, JSON.stringify(r)) }
    assert.match((await ask(frame, LIST)).error, no)
  },
  async 'someone in between fails with the right code'() {
    assert((await pair(frame, 111111, 111111, { mac: der(other.cert) })).error); assert((await pair(frame, 111112, 111112, { headset: other.cert })).error)
    assert.match((await ask(frame, LIST)).error, no)
  },
  async 'messages out of turn end it'() {
    let n = 500
    for (const bad of [{ nonce: Buffer.alloc(32).toString('base64') }, { commit: 'AAAA' }, {}]) {
      const c = await open(frame); c.send('J', { version: 1, op: 'pair', name: 'x' }); await c.next(); await tell('code ' + ++n); await c.next()
      c.send('J', bad); assert(json(await c.next()).error); c.close(); await said('paired: nobody')
    }
    const c = await open(frame); c.send('J', { version: 1, op: 'pair', name: 'x' }); await c.next(); c.send('J', LIST); assert(json(await c.next()).error); c.close()
  },
  async 'a code that failed once is never good again'() {
    const c = await open(frame); c.send('J', { version: 1, op: 'pair', name: 'x' }); assert.equal(json(await c.next()).pair, 'code')
    await tell('code 123456', 'tried already'); await sleep(200); assert(!c.closed && !c.packets.length, 'it got a try'); c.close(); await sleep(100)
  },
  async 'of several that wait, only the chosen one gets a try, and all start over when it fails'() {
    const all = []
    for (const who of [other, frame, other]) { const c = await open(who); c.send('J', { version: 1, op: 'pair', name: 'n' }); assert.equal(json(await c.next()).pair, 'code'); all.push(c) }
    await tell('code 700001', 'nobody, 3 waiting'); await sleep(200); assert(all.every(c => !c.packets.length), 'one got a try')
    await tell('code 700002 1'); assert.equal(json(await all[1].next()).pair, 'go'); const lost = await prove(all[1], 700003, frame.cert); assert(lost.error)
    await said('paired: nobody'); await sleep(300); assert(all.every(c => c.closed), 'one still waits'); assert(all[0].packets.length + all[2].packets.length === 0, 'another learned something')
  },
  async 'names can\'t hide or trick'() {
    const c = await open(frame); c.send('J', { version: 1, op: 'pair', name: '\u3164\u115f\u202e\n' }); const a = json(await c.next()); assert.equal(a.pair, 'code'); assert(a.name, 'the Mac has no name')
    await tell('code 700004'); await c.next(); assert.equal(await prove(c, 700004, frame.cert), 'paired'); await said('paired: Headset'); c.close()
    await tell('forget', 'forgot'); await tell('pair', 'pairing')
  },
  async 'connections that say nothing keep nobody out'() {
    const idle = Array.from({ length: 12 }, () => require('net').connect(own, '127.0.0.1')); idle.forEach(i => i.on('error', () => {})); await sleep(300)
    assert.match((await ask(frame, LIST)).error, no); await sleep(5300); assert(idle.every(i => i.destroyed || i.readyState !== 'open'), 'they stay'); idle.forEach(i => i.destroy())
  },
  async 'only ciphers with a new key each time'() {
    const raw = o => new Promise((ok, bad) => { const s = require('tls').connect({ host: '127.0.0.1', port: own, ...frame, rejectUnauthorized: false, ...o }, () => { ok(s.getCipher().name); s.destroy() }); s.on('error', bad) })
    assert.match(await raw({}), /ECDHE/); await assert.rejects(raw({ ciphers: 'AES128-GCM-SHA256:AES256-GCM-SHA384:AES128-SHA:@SECLEVEL=0', maxVersion: 'TLSv1.2' }))
  },
  async 'the right code pairs it, and nobody else'() {
    assert.equal(await pair(frame, 42), 'paired'); await said('paired: test frame')
    assert.equal((await ask(frame, LIST)).windows.length, 1); assert.match((await ask(other, LIST)).error, no)
    assert.equal(fs.statSync(`${dir}/own/headsets.json`).mode & 0o777, 0o600)
    await tell('close', 'closed'); assert.match((await ask(other, { op: 'pair', name: 'x' })).error, /Pair a headset/)
  },
  async 'without Sunshine, Frametop\'s port is closed'() { await assert.rejects(open(frame, port)) },
  async 'after a restart it has the same certificate and headsets'() {
    const pin = async () => { const c = await open(frame); const p = pinOf(c.s.getPeerCertificate().raw); c.close(); return p }
    const before = await pin(); await quit(); await run(); assert.equal(await pin(), before); assert.equal((await ask(frame, LIST)).windows.length, 1)
  },
  async 'a headset that Sunshine trusts gets in without a code'() {
    await quit(); fs.mkdirSync(`${dir}/instance-0`)
    fs.writeFileSync(`${dir}/instance-0/sunshine.conf`, `cert = ${dir}/host.pem\npkey = ${dir}/host.key\nfile_state = ${dir}/state.json\n`)
    fs.writeFileSync(`${dir}/state.json`, JSON.stringify({ root: { named_devices: [{ name: 'a', cert: sun.cert, uuid: '1', enabled: true }] } }))
    await run('--sunshine', dir); await said('for Frametop')
    assert.match((await ask(sun, LIST)).error, no); await assert.rejects(async () => { if (!await ask(other, LIST, port)) throw new Error('refused') })
    const got = await ask(sun, { op: 'enroll', name: 'enrolled', cert: der(other.cert).toString('base64') }, port)
    const c = await connect({ port: got.port, ...other, pin: got.pin }); c.send('J', { version: 1, ...LIST }); assert.equal(json(await c.next()).windows.length, 1); c.close()
    assert((await ask(other, { op: 'enroll', name: 'x', cert: der(host.cert).toString('base64') })).error, 'a paired one brought another')
    const state = devices => fs.writeFileSync(`${dir}/state.json`, JSON.stringify({ root: { named_devices: devices } })), its = JSON.parse(fs.readFileSync(`${dir}/state.json`)).root.named_devices
    state([]); assert.match((await ask(other, LIST)).error, no, 'out of Sunshine, but still in here'); assert.equal((await ask(frame, LIST)).windows.length, 1)
    state(its); assert.equal((await ask(other, LIST)).windows.length, 1)
    await ask(sun, { op: 'enroll', name: 'second', cert: der(host.cert).toString('base64') }, port); assert.match((await ask(other, LIST)).error, no, 'one client has two')
    assert((await ask(sun, { op: 'enroll', name: 'x', cert: 'AAAA' }, port)).error); assert.equal((await ask(sun, LIST, port)).windows.length, 1)
  },
  async 'the menu closes every panel, and nothing else'() {
    const start = async body => { const c = await open(frame); c.send('J', { version: 1, ...body }); await c.next(); return c }
    const stream = { window: '{00000000-4d57-8000-0000-746573747061}', width: 1280, height: 720, fps: 60, bitrate: 1000 }
    const panels = [await start(stream), await start(stream)], grid = await start({ op: 'grid', width: 400, height: 250 })
    await tell('panels'); for (let i = 0; i < 100 && !panels.every(c => c.closed); i++) await sleep(100)   // (a slow Mac is still starting them)
    for (const c of panels) { const last = json(c.packets.filter(p => p.type === 'J').at(-1)); assert(c.closed); assert.deepEqual([last.error, last.close], ['The selected window has closed', true]) }
    assert(!grid.closed); grid.close()
  },
  async 'a forgotten headset is out at once'() {
    const c = await open(frame); c.send('J', { version: 1, op: 'grid', width: 400, height: 250 }); await c.next(); await tell('forget', 'forgot'); await sleep(300)
    assert(c.closed); assert.match((await ask(frame, LIST)).error, no)
  },
}
;(async () => {
  let failed = 0
  await run()
  for (const [name, test] of Object.entries(tests)) try { await test(); console.log('ok  ', name) } catch (e) { failed++; console.log('FAIL', name, '\n', e.message) }
  await quit(); if (failed) console.log(out)
  fs.rmSync(dir, { recursive: true }); process.exit(failed ? 1 : 0)
})()
