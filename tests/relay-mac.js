// node tests/relay-mac.js FOLDER: the app's test picture for the headset app's tests (tests/headset.sh).
// Starts the build with made-up Sunshine files and puts a relay before it that writes down what the
// headset sends. FOLDER gets the made-up client's key. Both listen on this Mac only.
const { spawn, execFileSync } = require('child_process'), tls = require('tls'), fs = require('fs'), path = require('path'), { pinOf } = require('./client')
const root = path.join(__dirname, '..'), dir = path.resolve(process.argv[2]), port = 24521
fs.mkdirSync(`${dir}/client`, { recursive: true }); fs.mkdirSync(`${dir}/instance-0`, { recursive: true })
const make = (key, cert) => execFileSync('/usr/bin/openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '30', '-subj', '/CN=test', '-keyout', key, '-out', cert], { stdio: 'ignore' })
make(`${dir}/host.key`, `${dir}/host.pem`); make(`${dir}/client/key.pem`, `${dir}/client/client.pem`)
const read = f => fs.readFileSync(`${dir}/${f}`, 'utf8')
fs.writeFileSync(`${dir}/instance-0/sunshine.conf`, `cert = ${dir}/host.pem\npkey = ${dir}/host.key\nfile_state = ${dir}/state.json\n`)
fs.writeFileSync(`${dir}/state.json`, JSON.stringify({ root: { named_devices: [{ name: 'a', cert: read('client/client.pem'), uuid: '1', enabled: true }] } }))
fs.writeFileSync(`${dir}/client/pin`, pinOf(read('host.pem')))
const app = spawn(`${root}/build/tests/MacFrames.app/Contents/MacOS/macframes`,
  ['--headless', '--only-pattern', ...process.argv.slice(3), '--listen', '127.0.0.1', '--port', port + 1, '--sunshine', dir], { stdio: ['ignore', 'inherit', 'inherit'] })
tls.createServer({ cert: read('host.pem'), key: read('host.key') }, s => {
  const mac = tls.connect({ port: port + 1, host: '127.0.0.1', cert: read('client/client.pem'), key: read('client/key.pem'), rejectUnauthorized: false })
  let buf = Buffer.alloc(0)
  s.on('data', d => {
    mac.write(d); buf = Buffer.concat([buf, d])
    while (buf.length >= 5 && buf.length >= 5 + buf.readUInt32BE(1)) {
      const n = buf.readUInt32BE(1); console.log('headset:', buf.subarray(5, 5 + n).toString()); buf = buf.subarray(5 + n)
    }
  })
  mac.on('data', d => s.write(d) || mac.pause()); s.on('drain', () => mac.resume())
  for (const [a, b] of [[s, mac], [mac, s]]) { a.on('error', () => {}); a.on('close', () => b.destroy()) }
}).listen(port, '127.0.0.1', () => console.log('ready'))
process.on('SIGTERM', () => { app.kill(); process.exit() }); process.on('SIGINT', () => { app.kill(); process.exit() })
