// Closed-loop agent bridge test: fake mac-host implementing the stage-3
// endpoints + a simulated phone decision landing in the router receipt.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { requestApproval } from '../src/agent-bridge.mjs';

function fakeHost(decideAfterPolls = 2, decision = { status: 'approved', decision: 'approve' }) {
  const state = { submitted: null, polls: 0, cancelled: false, auth: [] };
  const server = http.createServer((req, res) => {
    state.auth.push(req.headers.authorization ?? null);
    let body = '';
    req.on('data', (c) => { body += c; });
    req.on('end', () => {
      const send = (status, obj) => {
        res.writeHead(status, { 'content-type': 'application/json' });
        res.end(JSON.stringify(obj));
      };
      if (req.method === 'POST' && req.url === '/api/approval-request') {
        state.submitted = JSON.parse(body);
        return send(202, { ok: true, request: { ...state.submitted, status: 'pending' } });
      }
      if (req.method === 'GET' && req.url.startsWith('/api/approval-requests/')) {
        state.polls += 1;
        const terminal = state.polls > decideAfterPolls;
        return send(200, {
          request: {
            id: state.submitted.id,
            sessionId: state.submitted.sessionId,
            status: terminal ? decision.status : 'pending',
            ...(terminal && decision.decision ? { decision: decision.decision } : {}),
            ...(terminal && decision.decisionText ? { decisionText: decision.decisionText } : {}),
          },
        });
      }
      if (req.method === 'POST' && req.url.endsWith('/cancel')) {
        state.cancelled = true;
        return send(200, { ok: true, request: { status: 'cancelled' } });
      }
      return send(404, { error: 'notFound' });
    });
  });
  return { server, state };
}

async function withHost(decision, fn) {
  const { server, state } = fakeHost(2, decision);
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  try {
    return await fn(`http://127.0.0.1:${server.address().port}`, state);
  } finally {
    server.close();
  }
}

const INPUT = {
  id: 'req-bridge-1', sessionId: 'codex-sess-1', agent: 'codex',
  title: 'Bash', action: 'rm build/', risk: 'high',
};

test('agent bridge: submit -> phone approves -> receipt + command', async () => {
  await withHost({ status: 'approved', decision: 'approve' }, async (hostBase, state) => {
    const { request, command } = await requestApproval(INPUT, {
      hostBase, token: 'host-token', pollMs: 1,
    });
    assert.equal(state.submitted.sessionId, 'codex-sess-1');
    assert.ok(state.auth.every((a) => a === 'Bearer host-token'));
    assert.equal(request.status, 'approved');
    assert.deepEqual(command, {
      kind: 'approve', sessionId: 'codex-sess-1', requestId: 'req-bridge-1',
    });
  });
});

test('agent bridge: deny carries no proceed command kind confusion', async () => {
  await withHost(
    { status: 'denied', decision: 'deny', decisionText: 'too risky' },
    async (hostBase) => {
      const { request, command } = await requestApproval(INPUT, {
        hostBase, token: 't', pollMs: 1,
      });
      assert.equal(request.status, 'denied');
      assert.equal(command.kind, 'deny');
    },
  );
});

test('agent bridge: expired yields null command (must not proceed)', async () => {
  await withHost({ status: 'expired' }, async (hostBase) => {
    const { command } = await requestApproval(INPUT, {
      hostBase, token: 't', pollMs: 1,
    });
    assert.equal(command, null);
  });
});

test('agent bridge: malformed input fails before I/O', async () => {
  await assert.rejects(
    requestApproval({ sessionId: 's' }, { hostBase: 'http://127.0.0.1:1', token: 't' }),
    /agent/,
  );
});
