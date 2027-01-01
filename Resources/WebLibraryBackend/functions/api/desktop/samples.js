// Desktop Service-Auth wrapper for legacy /api/samples pickup & ACK during Phase 1 transition.

import { requireDesktopServiceAuth } from '../../_lib/access.js';
import { onRequestGet as legacyGet, onRequestPut as legacyPut } from '../samples.js';

export async function onRequestGet(context) {
  const authError = await requireDesktopServiceAuth(context.request, context.env);
  if (authError) return authError;
  return legacyGet(context);
}

export async function onRequestPut(context) {
  const authError = await requireDesktopServiceAuth(context.request, context.env);
  if (authError) return authError;
  return legacyPut(context);
}
