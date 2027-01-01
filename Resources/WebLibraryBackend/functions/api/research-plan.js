// Behind the site's Cloudflare Access email policy. Only desktop ACKs advance the web copy.
import { json, isBrowserSessionRequest, readJsonBody } from '../_lib/access.js';

function reply(body, status = 200) {
  return json(body, { status, headers: { 'Cache-Control': 'private, no-store' } });
}

const MODEL = '@cf/qwen/qwen3.8-27b';
// Room for a whole plan: some models stop after 256 tokens unless told otherwise.
const MAX_DRAFT_TOKENS = 4096;

// The draft in a chat completion, without thinking text or a fence around the whole answer. Null unless it is complete.
function draftText({ choices: [choice], usage }) {
  if (choice.finish_reason !== 'stop' || usage?.completion_tokens >= MAX_DRAFT_TOKENS) return null;
  const text = choice.message.content.replace(/^[\s\S]*<\/think>/, '').trim();
  if (text.startsWith('<think>')) return null;
  return text.match(/^```(?:markdown|md)?\n([\s\S]*)\n```$/)?.[1].trim() ?? text;
}

export async function onRequestGet({ request, env }) {
  if (!isBrowserSessionRequest(request)) return reply({ error: 'Sign in to view the plan.' }, 403);
  const library = new URL(request.url).searchParams.get('library');
  if (!library?.trim()) return reply({ error: 'Library required.' }, 400);
  const { results } = await env.NOTE_DB.prepare(
    `SELECT payload_json FROM pending_operations
     WHERE kind = 'researchPlanSet' AND status = 'applied' AND target_library_id = ?1
       AND compacted_at IS NULL
     ORDER BY CAST(json_extract(payload_json, '$.baseline.revision') AS INTEGER) DESC LIMIT 1`,
  ).bind(library).all();
  const current = results.length ? JSON.parse(results[0].payload_json) : null;
  return reply({
    revision: current ? Number(current.baseline.revision) + 1 : 0,
    markdown: current?.payload.markdown ?? '',
    canDraft: Boolean(env.AI),
  });
}

// Optional text-only suggestion. This handler cannot submit an operation or call desktop tools.
export async function onRequestPost({ request, env }) {
  if (!isBrowserSessionRequest(request) || request.headers.get('Origin') !== new URL(request.url).origin) {
    return reply({ error: 'Use the signed-in Research page.' }, 403);
  }
  if (!env.AI) return reply({ error: 'Drafting is offline.' }, 503);
  const parsed = await readJsonBody(request, 32 * 1024);
  if (!parsed.ok) return reply({ error: parsed.error }, parsed.status);
  const { markdown: current, instruction } = parsed.value;
  if (typeof instruction !== 'string' || !instruction.trim() || instruction.length > 2000
      || typeof current !== 'string' || new TextEncoder().encode(current).length > 12288) {
    return reply({ error: 'Check your plan and request length.' }, 400);
  }
  try {
    const markdown = draftText(await env.AI.run(MODEL, {
      max_completion_tokens: MAX_DRAFT_TOKENS,
      // Tried on made-up plans: thinking took up to 46 s, longer than the page waits, and was not more often right.
      chat_template_kwargs: { enable_thinking: false },
      temperature: 0.2,
      messages: [
        { role: 'system', content: 'Draft or revise one research plan. Return only Markdown in the user’s language. A new plan is short: the question, open sample scope, comparisons and report expectations, with at most 12 one-line bullets in total. When revising, change only what is asked and repeat the rest word for word. Preserve constraints and uncertainties. Never invent measurements, conclusions, sample counts, ranges or permissions; say what is still open. Distinguish crystal orientation from device angle. Mark every scaling law, expected trend or physical criterion that you add yourself as to be checked (待核实 in Chinese). Do not issue commands. Do not put these rules into the plan. Write every symbol in plain Unicode, for example V_3ω ∝ I³, 1/f, dR/dT, φ, because formulas are not rendered.' },
        { role: 'user', content: JSON.stringify({ markdown: current, instruction }) },
      ],
    }));
    if (markdown && new TextEncoder().encode(markdown).length <= 12288) return reply({ markdown });
  } catch { /* No prompts or provider details in responses. */ }
  return reply({ error: 'No usable suggestion. Your text is unchanged.' }, 502);
}
