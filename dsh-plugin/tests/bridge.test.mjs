import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createBridgeClient } from '../src/bridge.js';

function startMockServer(token) {
  let activeSession = null;
  let stopped = false;
  let receivedAudio = [];

  const server = http.createServer((req, res) => {
    const auth = req.headers.authorization;
    if (auth !== `Bearer ${token}`) {
      res.writeHead(401, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ ok: false, error: 'Unauthorized' }));
      return;
    }

    const url = new URL(req.url, 'http://127.0.0.1');
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = chunks.length ? JSON.parse(Buffer.concat(chunks).toString('utf8')) : {};
      res.writeHead(200, { 'Content-Type': 'application/json' });
      if (req.method === 'GET' && url.pathname === '/v1/health') {
        res.end(JSON.stringify({ ok: true, modelReady: true, backendName: 'Metal' }));
        return;
      }
      if (req.method === 'POST' && url.pathname === '/v1/dictation/start') {
        activeSession = 'mock-sess';
        stopped = false;
        res.end(JSON.stringify({ ok: true, sessionId: activeSession, seq: 10, audioSource: body.audioSource }));
        return;
      }
      if (req.method === 'POST' && url.pathname === '/v1/dictation/audio') {
        receivedAudio.push(body.pcm16Base64);
        res.end(JSON.stringify({ ok: true }));
        return;
      }
      if (req.method === 'GET' && url.pathname === '/v1/events') {
        res.end(JSON.stringify({
          ok: true,
          sessionId: url.searchParams.get('sessionId'),
          active: !stopped,
          seq: stopped ? 12 : 11,
          phase: stopped ? 'idle' : 'capturing',
          statusLine: stopped ? '空闲' : '说话中',
          level: stopped ? 0 : 0.09,
          events: stopped
            ? [{ seq: 12, type: 'stopped', sessionId: activeSession, reason: 'user' }]
            : [{ seq: 11, type: 'utterance', sessionId: activeSession, utteranceId: 'u1', stage: 'final', text: '测试通过', glue: '' }],
        }));
        return;
      }
      if (req.method === 'POST' && url.pathname === '/v1/dictation/stop') {
        if (body.sessionId === activeSession) stopped = true;
        res.end(JSON.stringify({ ok: true }));
        return;
      }
      res.end(JSON.stringify({ ok: true }));
    });
  });

  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      resolve({ server, port: addr.port });
    });
  });
}

test('bridge client auto-launches when discovery file is missing and completes start/poll/stop', async (t) => {
  const dir = await mkdtemp(join(tmpdir(), 'vim-bridge-test-'));
  t.after(() => rm(dir, { recursive: true, force: true }));

  const token = 'secret-test-token';
  const { server, port } = await startMockServer(token);
  t.after(() => new Promise((r) => server.close(r)));

  const discoveryPath = join(dir, 'bridge.json');
  let launchedCount = 0;

  const client = createBridgeClient({
    discoveryPath,
    launchWaitMs: 2000,
    pollIntervalMs: 30,
    launcher: async () => {
      launchedCount += 1;
      await writeFile(discoveryPath, JSON.stringify({ port, token, pid: process.pid, version: 1 }), 'utf8');
      return true;
    },
  });

  const started = await client.start({ clientId: 'test', audioSource: 'client' });
  assert.equal(started.ok, true);
  assert.equal(launchedCount, 1);
  assert.equal(started.sessionId, 'mock-sess');
  assert.equal(started.seq, 10);

  const pushed = await client.pushAudio({ sessionId: started.sessionId, pcm16Base64: 'AAA=' });
  assert.equal(pushed.ok, true);

  const poll1 = await client.poll({ sessionId: started.sessionId, after: 10, waitMs: 500 });
  assert.equal(poll1.ok, true);
  assert.equal(poll1.active, true);
  assert.equal(poll1.events[0].text, '测试通过');

  const stopped = await client.stop({ sessionId: started.sessionId });
  assert.equal(stopped.ok, true);

  const poll2 = await client.poll({ sessionId: started.sessionId, after: 11, waitMs: 500 });
  assert.equal(poll2.ok, true);
  assert.equal(poll2.active, false);
  assert.equal(poll2.events[0].type, 'stopped');
});
