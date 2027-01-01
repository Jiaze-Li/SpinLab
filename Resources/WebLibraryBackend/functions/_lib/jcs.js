// RFC 8785 JSON Canonicalization Scheme (JCS) + SHA-256 operation_hash helper.
// Shared contract with SpinLab WebLibraryTemplate (op-crypto.js).

export function canonicalizeJson(value) {
  if (value === null) return 'null';
  const type = typeof value;
  if (type === 'boolean') return value ? 'true' : 'false';
  if (type === 'number') {
    if (!Number.isFinite(value)) {
      throw new TypeError('Non-finite numbers are not valid in canonical JSON.');
    }
    return Object.is(value, -0) ? '0' : JSON.stringify(value);
  }
  if (type === 'string') return JSON.stringify(value);
  if (Array.isArray(value)) {
    return '[' + value.map((item) => (item === undefined ? 'null' : canonicalizeJson(item))).join(',') + ']';
  }
  if (type === 'object') {
    const keys = Object.keys(value)
      .filter((k) => value[k] !== undefined)
      .sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    return '{' + keys.map((k) => JSON.stringify(k) + ':' + canonicalizeJson(value[k])).join(',') + '}';
  }
  throw new TypeError(`Unsupported JSON value type: ${type}`);
}

export function operationHashInput(envelope) {
  return {
    schema_version: envelope.schema_version,
    kind: envelope.kind,
    target_library_id: envelope.target_library_id,
    target: envelope.target ?? {},
    baseline: envelope.baseline ?? {},
    payload: envelope.payload ?? {},
  };
}

export async function sha256Hex(text) {
  const bytes = new TextEncoder().encode(text);
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

export async function computeOperationHash(envelope) {
  const canonical = canonicalizeJson(operationHashInput(envelope));
  return 'sha256:' + (await sha256Hex(canonical));
}
