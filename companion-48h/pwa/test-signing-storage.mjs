/* 签名私钥存储自测（协议 v2.1）：node test-signing-storage.mjs
   覆盖：不可导出 CryptoKey 存 IndexedDB、旧 localStorage 明文私钥
   迁移并清除、session 来源不转长期存储、IndexedDB 不可用时仍清除
   明文、已有身份不被覆盖、可导出私钥记录被拒绝。
   IndexedDB 用最小 fake（真实浏览器里 CryptoKey 经结构化克隆存取；
   fake 存引用，断言的是记录形状与不可导出性，不是克隆语义）。 */
import assert from 'node:assert/strict';
import { createPublicKey } from 'node:crypto';
import {
  generateEd25519Identity, createSigningKeyStore, loadStoredEd25519Identity,
  migrateLegacySigningIdentity, signDecisionEnvelope,
  b64Encode, b64urlEncode, SIGNING_RECORD_ID,
} from './bridge-v2.mjs';
import { verifyEnvelope, ReplayGuard } from '../approval/src/signing.mjs';

let passed = 0;
const ok = (name) => { passed += 1; console.log('ok -', name); };
const LS_SIGNING = 'xisland-pwa-signing-v1';
const fingerprint = 'abcdef0123456789fedcba9876543210';

// --- fakes -------------------------------------------------------------------

function fakeStorage(initial = {}) {
  const map = new Map(Object.entries(initial));
  return {
    getItem: (k) => (map.has(k) ? map.get(k) : null),
    setItem: (k, v) => map.set(k, String(v)),
    removeItem: (k) => map.delete(k),
    dump: () => Object.fromEntries(map),
  };
}

function fakeIndexedDB() {
  const stores = new Map(); // storeName -> Map(id -> record)
  const later = (fn) => queueMicrotask(fn);
  function request(run) {
    const req = {};
    later(() => {
      try {
        req.result = run();
        req.onsuccess && req.onsuccess();
      } catch (err) {
        req.error = err;
        req.onerror && req.onerror();
      }
    });
    return req;
  }
  return {
    stores,
    open() {
      const req = {};
      later(() => {
        const db = {
          objectStoreNames: { contains: (name) => stores.has(name) },
          createObjectStore(name) {
            if (!stores.has(name)) stores.set(name, new Map());
            return {};
          },
          transaction(storeName) {
            const data = stores.get(storeName);
            const tx = {};
            tx.objectStore = () => ({
              get: (id) => request(() => data.get(id)),
              put: (record) => request(() => { data.set(record.id, record); return record.id; }),
              delete: (id) => request(() => { data.delete(id); }),
            });
            // 事务完成回调在请求之后触发
            later(() => later(() => tx.oncomplete && tx.oncomplete()));
            return tx;
          },
        };
        req.result = db;
        if (req.onupgradeneeded) req.onupgradeneeded();
        req.onsuccess && req.onsuccess();
      });
      return req;
    },
  };
}

/** 旧版身份：可导出生成 + PKCS8 明文（只为构造迁移输入，生产代码已无此路径）。 */
async function legacyIdentityRecord(extra = {}) {
  const pair = await crypto.subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify']);
  const publicSpki = new Uint8Array(await crypto.subtle.exportKey('spki', pair.publicKey));
  const privatePkcs8 = new Uint8Array(await crypto.subtle.exportKey('pkcs8', pair.privateKey));
  return {
    publicSpki,
    record: {
      edPrivatePkcs8: b64urlEncode(privatePkcs8),
      edPublicSpki: b64urlEncode(publicSpki),
      ...extra,
    },
  };
}

async function assertSignsAndVerifies(identity, publicSpki) {
  const { envelope } = await signDecisionEnvelope(
    { requestId: 'r1', sessionId: 's1', kind: 'approve' },
    { ed25519PrivateKey: identity.privateKey, deviceFingerprint: fingerprint });
  assert.equal(envelope.alg, 'EdDSA');
  const pub = createPublicKey({
    key: Buffer.from(b64Encode(publicSpki), 'base64'), format: 'der', type: 'spki',
  });
  verifyEnvelope(envelope, { keys: { [envelope.kid]: pub }, replayGuard: new ReplayGuard() });
}

// --- IndexedDB 存取：不可导出、记录无明文 --------------------------------------

{
  const idb = fakeIndexedDB();
  const store = createSigningKeyStore({ indexedDB: idb });
  assert.equal(store.available, true);
  assert.equal(await loadStoredEd25519Identity(store), null);

  const identity = await generateEd25519Identity();
  await store.put(identity);
  const raw = idb.stores.get('keys').get(SIGNING_RECORD_ID);
  assert.equal(raw.version, 2);
  assert.equal(raw.privateKey.extractable, false);
  assert.ok(!JSON.stringify(Object.keys(raw)).includes('pkcs8'));
  assert.equal(typeof raw.publicSpki, 'string');

  const loaded = await loadStoredEd25519Identity(store);
  assert.equal(loaded.fromStorage, true);
  assert.equal(loaded.storedIn, 'indexeddb');
  assert.equal(loaded.privatePkcs8, null);
  await assert.rejects(() => crypto.subtle.exportKey('pkcs8', loaded.privateKey));
  await assertSignsAndVerifies(loaded, identity.publicSpki);

  // 可导出私钥不许进存储（防旧代码/篡改把明文等价物塞回来）
  const extractablePair = await crypto.subtle.generateKey(
    { name: 'Ed25519' }, true, ['sign', 'verify']);
  await assert.rejects(
    () => store.put({ privateKey: extractablePair.privateKey, publicSpki: identity.publicSpki }),
    TypeError);

  await store.delete();
  assert.equal(await loadStoredEd25519Identity(store), null);
  ok('IndexedDB 存不可导出 CryptoKey / 记录无明文 / 可导出私钥拒绝入库');
}

// --- 旧 localStorage 明文迁移：进 IndexedDB + 明文清除 + HS256 转标注 -----------

{
  const { publicSpki, record } = await legacyIdentityRecord({ hs256KeyB64url: 'legacy-hs256' });
  const local = fakeStorage({ [LS_SIGNING]: JSON.stringify(record) });
  const session = fakeStorage();
  const idb = fakeIndexedDB();
  const store = createSigningKeyStore({ indexedDB: idb });

  const result = await migrateLegacySigningIdentity({
    local, session, storageKey: LS_SIGNING, keyStore: store,
  });
  assert.equal(result.migrated, true);
  assert.equal(result.stored, true);
  assert.equal(result.clearedPlaintext, true);
  assert.equal(result.source, 'local');
  assert.equal(result.identity.privateKey.extractable, false);
  await assertSignsAndVerifies(result.identity, publicSpki);

  const after = JSON.parse(local.getItem(LS_SIGNING));
  assert.equal(after.edPrivatePkcs8, undefined, '明文私钥必须清除');
  assert.equal(after.edPublicSpki, undefined);
  assert.equal(after.hs256KeyB64url, undefined, '旧扁平 HS256 字段必须清除');
  assert.equal(after.hs256.keyB64url, 'legacy-hs256');
  assert.equal(after.hs256.downgrade, true, 'HS256 保留时必须带降级标注');

  const loaded = await loadStoredEd25519Identity(store);
  assert.equal(b64urlEncode(loaded.publicSpki), b64urlEncode(publicSpki),
    '迁移后登记公钥不变，已配对 host 仍可验签');
  ok('旧明文私钥迁移到 IndexedDB 并清除 / 公钥不变 / HS256 转标注');
}

// --- session 来源：只进内存，不擅自转长期存储，明文照样清除 ----------------------

{
  const { record } = await legacyIdentityRecord();
  const local = fakeStorage();
  const session = fakeStorage({ [LS_SIGNING]: JSON.stringify(record) });
  const idb = fakeIndexedDB();
  const store = createSigningKeyStore({ indexedDB: idb });

  const result = await migrateLegacySigningIdentity({
    local, session, storageKey: LS_SIGNING, keyStore: store,
  });
  assert.equal(result.migrated, true);
  assert.equal(result.stored, false, 'session 身份不得擅自持久化');
  assert.equal(await loadStoredEd25519Identity(store), null);
  assert.equal(session.getItem(LS_SIGNING), null, 'session 明文必须清除');
  assert.ok(result.identity.privateKey, '内存身份本次会话可用');
  ok('session 明文迁移只进内存并清除');
}

// --- IndexedDB 不可用：仍清除明文，身份退内存 -----------------------------------

{
  const { record } = await legacyIdentityRecord();
  const local = fakeStorage({ [LS_SIGNING]: JSON.stringify(record) });
  const store = createSigningKeyStore({ indexedDB: null });
  assert.equal(store.available, false);

  const result = await migrateLegacySigningIdentity({
    local, session: fakeStorage(), storageKey: LS_SIGNING, keyStore: store,
  });
  assert.equal(result.migrated, true);
  assert.equal(result.stored, false);
  assert.equal(local.getItem(LS_SIGNING), null, '存不下也不能把明文留在盘上');
  ok('IndexedDB 不可用时迁移退内存且明文清除');
}

// --- 非安全上下文（subtle:null）：明文清掉，落 HS256 -----------------------------

{
  const { record } = await legacyIdentityRecord({ hs256KeyB64url: 'keep-me' });
  const local = fakeStorage({ [LS_SIGNING]: JSON.stringify(record) });
  const result = await migrateLegacySigningIdentity({
    local, session: fakeStorage(), storageKey: LS_SIGNING,
    keyStore: createSigningKeyStore({ indexedDB: fakeIndexedDB() }),
    subtle: null,
  });
  assert.equal(result.identity, null);
  assert.equal(result.clearedPlaintext, true);
  const after = JSON.parse(local.getItem(LS_SIGNING));
  assert.equal(after.edPrivatePkcs8, undefined);
  assert.equal(after.hs256.keyB64url, 'keep-me', 'HS256 降级材料保留并标注');
  ok('非安全上下文迁移清私钥明文、保留标注 HS256');
}

// --- IndexedDB 已有不同身份：不覆盖，明文清除，冲突如实报告 ----------------------

{
  const existing = await generateEd25519Identity();
  const idb = fakeIndexedDB();
  const store = createSigningKeyStore({ indexedDB: idb });
  await store.put(existing);

  const { record } = await legacyIdentityRecord();
  const local = fakeStorage({ [LS_SIGNING]: JSON.stringify(record) });
  const result = await migrateLegacySigningIdentity({
    local, session: fakeStorage(), storageKey: LS_SIGNING, keyStore: store,
  });
  assert.equal(result.conflict, true);
  assert.equal(b64urlEncode(result.identity.publicSpki), b64urlEncode(existing.publicSpki));
  assert.equal(local.getItem(LS_SIGNING), null);
  ok('已有 IndexedDB 身份不被旧明文覆盖');
}

// --- 损坏/可导出记录：拒绝使用并删除 ---------------------------------------------

{
  const idb = fakeIndexedDB();
  const store = createSigningKeyStore({ indexedDB: idb });
  const pair = await crypto.subtle.generateKey({ name: 'Ed25519' }, true, ['sign', 'verify']);
  const publicSpki = new Uint8Array(await crypto.subtle.exportKey('spki', pair.publicKey));
  // 绕过 put 的校验直接塞可导出私钥，模拟旧代码/篡改
  idb.stores.set('keys', new Map([[SIGNING_RECORD_ID, {
    id: SIGNING_RECORD_ID, version: 2,
    privateKey: pair.privateKey, publicSpki: b64urlEncode(publicSpki),
  }]]));
  assert.equal(await loadStoredEd25519Identity(store), null,
    '可导出私钥记录不得被使用');
  assert.equal(idb.stores.get('keys').size, 0, '坏记录应被删除');
  ok('可导出私钥的存储记录被拒绝并删除');
}

// --- 无旧明文：迁移是 no-op -------------------------------------------------------

{
  const result = await migrateLegacySigningIdentity({
    local: fakeStorage(), session: fakeStorage(), storageKey: LS_SIGNING,
    keyStore: createSigningKeyStore({ indexedDB: fakeIndexedDB() }),
  });
  assert.deepEqual(
    [result.identity, result.migrated, result.clearedPlaintext], [null, false, false]);
  ok('无旧明文时迁移 no-op');
}

console.log(`\n全部通过：${passed} 组`);
