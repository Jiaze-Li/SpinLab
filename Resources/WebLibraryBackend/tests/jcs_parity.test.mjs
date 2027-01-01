// Verifies byte-for-byte JCS & operation_hash parity between:
//   - Resources/WebLibraryTemplate/op-crypto.js (Mobile)
//   - Resources/WebLibraryBackend/functions/_lib/jcs.js (Cloudflare Worker)
import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { computeOperationHash, canonicalizeJson } from '../functions/_lib/jcs.js';

const opCryptoSource = readFileSync(new URL('../../WebLibraryTemplate/op-crypto.js', import.meta.url), 'utf8');

function loadMobileCrypto(withSubtle = true) {
  const sandbox = {
    window: {
      crypto: withSubtle ? globalThis.crypto : undefined,
    },
    TextEncoder,
    Uint8Array,
    Uint32Array,
    DataView,
  };
  vm.createContext(sandbox);
  vm.runInContext(opCryptoSource, sandbox);
  return sandbox.window.SpinLabOpCrypto;
}

test('Mobile op-crypto.js matches Worker jcs.js across subtle and pure-JS fallback', async () => {
  const mobileSubtle = loadMobileCrypto(true);
  const mobileFallback = loadMobileCrypto(false);

  const envelope = {
    operation_id: 'op-parity-12345678',
    kind: 'addLayer',
    schema_version: 1,
    target_library_id: 'lib-uuid-1234',
    target: { batch_id: 'PN200', growth_id: null },
    baseline: { publish_version: 'pub_abc', observed_tail: -0 },
    payload: {
      growth: { material: 'SrRuO₃', temp: 700.5, pressure: 0.1 },
      sampleUIDs: ['smp_b', 'smp_a'],
      nested: { z: 1, a: [true, false, null, '中文'] },
    },
  };

  const workerHash = await computeOperationHash(envelope);
  const subtleHash = await mobileSubtle.computeOperationHash(envelope);
  const fallbackHash = await mobileFallback.computeOperationHash(envelope);

  assert.equal(subtleHash, workerHash);
  assert.equal(fallbackHash, workerHash);
  assert.equal(mobileSubtle.canonicalizeJson({ b: 1, a: -0 }), canonicalizeJson({ a: 0, b: 1 }));
});
