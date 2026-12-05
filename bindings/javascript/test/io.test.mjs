import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { createConnection } from 'node:net';
import { createInterface } from 'node:readline';
import { once } from 'node:events';
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
const root = resolve(import.meta.dirname, '../../..');
const cli = resolve(root, 'target/debug/i');
const runner = resolve(root, 'bindings/javascript/run.mjs');
function build(name, project = resolve(root, 'examples', name)) {
  execFileSync(cli, ['build', '--target', 'nodejs', '--project', project], { cwd: root, stdio: 'pipe' });
  return resolve(project, 'build', name.replaceAll('-', '_') + '.wasm');
}
const run = (wasm, args = []) => execFileSync(process.execPath, [runner, wasm, ...args], { cwd: root, encoding: 'utf8', timeout: 100000 });
// These examples reach only 127.0.0.1 and the local machine.
for (const name of ['io-clock', 'io-fs', 'io-net', 'io-udp', 'io-process']) {
  test(name, { timeout: 120000 }, async () => {
    const wasm = build(name);
    // An unrelated run's child must not make the scope-cleanup check fail.
    const unrelated = name === 'io-process' ? spawn('sleep', ['30'], { stdio: 'ignore' }) : null;
    try {
      if (unrelated) await once(unrelated, 'spawn');
      const output = run(wasm, name === 'io-process' ? ['--', 'alpha', 'beta'] : []);
      assert.equal(output.trimEnd().split('\n').at(-1), name.slice(3) + ' ok');
    } finally {
      if (unrelated) { unrelated.kill(); await once(unrelated, 'close'); }
    }
  });
}
// The Node host's TLS, against a server in the same program on 127.0.0.1,
// with the test CA of fixtures/tls (valid to 2126). The project is
// fixtures/tls with the paths and the PEM text put in.
function tlsProject(main) {
  const fixtures = resolve(import.meta.dirname, 'fixtures/tls');
  const pem = file => JSON.stringify(readFileSync(join(fixtures, file), 'utf8')).slice(1, -1);
  const project = mkdtempSync(join(tmpdir(), 'i-tls-'));
  mkdirSync(join(project, 'src'));
  writeFileSync(join(project, 'i.toml'), readFileSync(join(fixtures, 'i.toml'), 'utf8').replace('@STDLIB@', resolve(root, 'stdlib')));
  writeFileSync(join(project, 'src/main.i'), readFileSync(join(fixtures, main), 'utf8')
    .replace('@SERVER_PEM@', pem('server.pem')).replace('@SERVER_KEY@', pem('server.key')).replace('@CA_PEM@', pem('ca.pem')));
  return project;
}
test('tls round trip on a local server', { timeout: 120000 }, () => {
  assert.equal(run(build('tls-local', tlsProject('main.i'))).trimEnd().split('\n').at(-1), 'tls ok');
});
// A client that does not trust the server goes away during the handshake:
// its dial fails with a certificate error, and the server's accept must fail
// too, not wait for ever.
test('tls accept fails when the client goes away in the handshake', { timeout: 120000 }, () => {
  assert.equal(run(build('tls-local', tlsProject('untrusted.i'))).trimEnd().split('\n').at(-1), 'client certificate, server handshake');
});
// examples/io-tls shows a real TLS connection: it dials example.com. A test in
// CI must not depend on an outside server, so here it is only built; the daily
// run (CHECKS_NETWORK_TESTS=1) also runs it.
test('io-tls', { timeout: 120000 }, (t) => {
  const wasm = build('io-tls');
  if (process.env.CHECKS_NETWORK_TESTS !== '1') {
    t.skip('it dials example.com; set CHECKS_NETWORK_TESTS=1 to run it (the daily run does)');
    return;
  }
  assert.equal(run(wasm).trimEnd().split('\n').at(-1), 'tls ok');
});
test('echo handles two simultaneous clients', { timeout: 120000 }, async () => {
  const wasm = build('echo');
  const server = spawn(process.execPath, [runner, wasm], { cwd: root, stdio: ['ignore', 'pipe', 'inherit'] });
  try {
    const lines = createInterface({ input: server.stdout });
    const [line] = await once(lines, 'line');
    const match = /^listening (\d+)$/.exec(line);
    assert.ok(match, line);
    const connect = async () => { const socket = createConnection({host:'127.0.0.1',port:Number(match[1])}); await once(socket,'connect'); return socket; };
    const [a,b] = await Promise.all([connect(),connect()]);
    const collect = socket => new Promise((resolve,reject) => { const chunks=[];socket.on('data',chunk=>chunks.push(chunk));socket.on('end',()=>resolve(Buffer.concat(chunks).toString()));socket.on('error',reject); });
    const replies = Promise.all([collect(a),collect(b)]);
    a.write('first '); b.write('second '); a.end('client'); b.end('connection');
    assert.deepEqual(await replies,['first client','second connection']);
  } finally { server.kill(); }
});
