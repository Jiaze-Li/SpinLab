// Shared HTTP, JSON, and fail-closed Cloudflare Access cryptographic/service-token verification.

export function json(body, init = {}) {
  const headers = new Headers(init.headers);
  headers.set('Content-Type', 'application/json; charset=utf-8');
  return new Response(JSON.stringify(body), { ...init, headers });
}

export async function readJsonBody(request, maxBytes) {
  const declared = Number(request.headers.get('Content-Length'));
  if (Number.isFinite(declared) && declared > maxBytes) {
    return { ok: false, status: 413, error: 'Payload too large.' };
  }
  const buffer = await request.arrayBuffer().catch(() => null);
  if (buffer === null) {
    return { ok: false, status: 400, error: 'Invalid request body.' };
  }
  if (buffer.byteLength > maxBytes) {
    return { ok: false, status: 413, error: 'Payload too large.' };
  }
  const text = new TextDecoder().decode(buffer);
  try {
    const value = JSON.parse(text);
    if (!value || typeof value !== 'object' || Array.isArray(value)) {
      return { ok: false, status: 400, error: 'JSON object body is required.' };
    }
    return { ok: true, value };
  } catch {
    return { ok: false, status: 400, error: 'Invalid JSON body.' };
  }
}

function base64UrlToUint8Array(b64url) {
  const b64 = b64url.replaceAll('-', '+').replaceAll('_', '/');
  const padded = b64 + '='.repeat((4 - (b64.length % 4)) % 4);
  const binary = atob(padded);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function decodeJwtUnverified(token) {
  if (typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  try {
    const header = JSON.parse(new TextDecoder().decode(base64UrlToUint8Array(parts[0])));
    const payload = JSON.parse(new TextDecoder().decode(base64UrlToUint8Array(parts[1])));
    return { header, payload, signingInput: `${parts[0]}.${parts[1]}`, signature: base64UrlToUint8Array(parts[2]) };
  } catch {
    return null;
  }
}

function constantTimeEqual(a, b) {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  if (ab.length !== bb.length) return false;
  let diff = 0;
  for (let i = 0; i < ab.length; i += 1) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

let cachedJwks = { url: null, keys: null, fetchedAt: 0 };

async function loadJwksKeys(env) {
  if (env.CF_ACCESS_JWKS_JSON) {
    const parsed = typeof env.CF_ACCESS_JWKS_JSON === 'string'
      ? JSON.parse(env.CF_ACCESS_JWKS_JSON)
      : env.CF_ACCESS_JWKS_JSON;
    return parsed?.keys ?? [];
  }
  if (env.CF_ACCESS_TEAM_DOMAIN) {
    const certsUrl = `https://${env.CF_ACCESS_TEAM_DOMAIN.replace(/^https?:\/\//, '')}/cdn-cgi/access/certs`;
    const now = Date.now();
    if (cachedJwks.url === certsUrl && cachedJwks.keys && now - cachedJwks.fetchedAt < 300_000) {
      return cachedJwks.keys;
    }
    const res = await fetch(certsUrl);
    if (!res.ok) throw new Error(`Failed to fetch Cloudflare Access certs (${res.status})`);
    const body = await res.json();
    cachedJwks = { url: certsUrl, keys: body.keys ?? [], fetchedAt: now };
    return cachedJwks.keys;
  }
  return null;
}

async function verifyAccessJwt(token, env) {
  const decoded = decodeJwtUnverified(token);
  if (!decoded || decoded.header?.alg !== 'RS256') return null;

  const keys = await loadJwksKeys(env);
  if (!Array.isArray(keys) || keys.length === 0) return null;

  const matchingKeys = decoded.header.kid
    ? keys.filter((k) => k.kid === decoded.header.kid)
    : keys;
  const signingBytes = new TextEncoder().encode(decoded.signingInput);

  let verified = false;
  for (const jwk of matchingKeys) {
    try {
      const cryptoKey = await crypto.subtle.importKey(
        'jwk',
        jwk,
        { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
        false,
        ['verify'],
      );
      if (await crypto.subtle.verify('RSASSA-PKCS1-v1_5', cryptoKey, decoded.signature, signingBytes)) {
        verified = true;
        break;
      }
    } catch {
      // Try next key.
    }
  }
  if (!verified) return null;

  const claims = decoded.payload;
  const nowSec = Math.floor(Date.now() / 1000);
  if (typeof claims.exp !== 'number' || claims.exp <= nowSec) return null;
  if (typeof claims.nbf === 'number' && claims.nbf > nowSec) return null;

  if (env.CF_ACCESS_AUD) {
    const audList = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (!audList.includes(env.CF_ACCESS_AUD)) return null;
  }
  return claims;
}

export function isBrowserSessionRequest(request) {
  const userEmail = request.headers.get('Cf-Access-Authenticated-User-Email');
  if (userEmail && userEmail.trim().length > 0) {
    return true;
  }
  const jwt = request.headers.get('Cf-Access-Jwt-Assertion');
  if (jwt) {
    const decoded = decodeJwtUnverified(jwt);
    if (decoded?.payload && typeof decoded.payload.email === 'string' && decoded.payload.email.trim().length > 0) {
      return true;
    }
  }
  return false;
}

/**
 * Fail-closed verification for `/api/desktop/*` endpoints:
 * - Always rejects browser user sessions (`403`).
 * - Verifies either:
 *   (a) RS256 `Cf-Access-Jwt-Assertion` against Cloudflare Access JWKS + `CF_ACCESS_AUD` (requiring non-email Service Auth claims), OR
 *   (b) `CF-Access-Client-Id` + `CF-Access-Client-Secret` against configured `DESKTOP_SERVICE_CLIENT_IDS` + `DESKTOP_SERVICE_CLIENT_SECRETS`.
 * - Fails closed (`503`) if no verification configuration exists on the server.
 */
export async function requireDesktopServiceAuth(request, env = {}) {
  if (isBrowserSessionRequest(request)) {
    return json({ error: 'Browser sessions are not authorized for desktop endpoints.' }, { status: 403 });
  }

  const hasJwtConfig = Boolean(env.CF_ACCESS_AUD && (env.CF_ACCESS_JWKS_JSON || env.CF_ACCESS_TEAM_DOMAIN));
  const allowedIds = (env.DESKTOP_SERVICE_CLIENT_IDS ?? '')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);
  const allowedSecrets = (env.DESKTOP_SERVICE_CLIENT_SECRETS ?? '')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean);
  const hasSecretConfig = allowedIds.length > 0 && allowedSecrets.length > 0;

  if (!hasJwtConfig && !hasSecretConfig) {
    return json({ error: 'Desktop service auth is not configured on server (fail-closed).' }, { status: 503 });
  }

  const jwt = request.headers.get('Cf-Access-Jwt-Assertion')?.trim() ?? '';
  if (jwt && hasJwtConfig) {
    const claims = await verifyAccessJwt(jwt, env);
    if (!claims) {
      return json({ error: 'Invalid or expired Cloudflare Access JWT.' }, { status: 403 });
    }
    if (typeof claims.email === 'string' && claims.email.trim().length > 0) {
      return json({ error: 'Browser user JWT is not authorized for desktop endpoints.' }, { status: 403 });
    }
    if (!claims.common_name && !claims.sub) {
      return json({ error: 'JWT lacks service identity claims.' }, { status: 403 });
    }
    if (allowedIds.length > 0 && claims.common_name && !allowedIds.includes(claims.common_name)) {
      return json({ error: 'Desktop service client is not authorized.' }, { status: 403 });
    }
    return null;
  }

  const clientId = request.headers.get('CF-Access-Client-Id')?.trim() ?? '';
  const clientSecret = request.headers.get('CF-Access-Client-Secret')?.trim() ?? '';
  if (hasSecretConfig && clientId && clientSecret) {
    const idOk = allowedIds.some((id) => constantTimeEqual(id, clientId));
    const secretOk = allowedSecrets.some((sec) => constantTimeEqual(sec, clientSecret));
    if (idOk && secretOk) {
      return null;
    }
  }

  return json({ error: 'Desktop service authentication failed.' }, { status: 403 });
}
