// Starts headless Chrome for the published page check and the browser tests and returns it with its DevTools address and `output()`,
// the last of what Chrome printed.
// When Chrome does not come up, the error says whether it exited or was still starting, and shows
// what Chrome itself printed. It stops waiting as soon as Chrome has exited, and removes the profile.
import { spawn } from 'node:child_process';
import { existsSync, readFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';

const LOG_CHARS = 4000;

// The limit only ends a start that will never succeed; a busy GitHub machine has needed more than 10 s.
// publish_research_topics.py counts these 30 s in the time it gives the whole page check.
export async function startChrome(chromePath, profileDir, ms = 30000) {
  const chrome = spawn(chromePath, [
    '--headless=new',
    '--disable-features=MacAppCodeSignClone',
    '--disable-gpu',
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-background-networking',
    '--remote-debugging-port=0',
    `--user-data-dir=${profileDir}`,
    'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });
  let log = '';
  chrome.stderr.setEncoding('utf8');
  chrome.stderr.on('data', (text) => { log = (log + text).slice(-LOG_CHARS); });
  let ended = null;
  chrome.on('error', (error) => { ended = `could not be started (${error.message})`; });
  // `close` comes after the last of stderr, so the message below is complete.
  chrome.on('close', (code, signal) => { ended ??= `exited (code ${code}, signal ${signal})`; });
  // Chrome's helper processes can outlive it and keep stderr open, and Node does not end while it is.
  chrome.on('exit', () => { setTimeout(() => chrome.stderr.destroy(), 1000).unref(); });

  const portFile = join(profileDir, 'DevToolsActivePort');
  const start = Date.now();
  while (!ended && Date.now() - start < ms) {
    if (existsSync(portFile)) {
      const [port, path] = readFileSync(portFile, 'utf8').trim().split('\n');
      if (port && path) return { chrome, wsUrl: `ws://127.0.0.1:${port}${path}`, output: () => log.trim() || '(none)' };
    }
    await new Promise((done) => setTimeout(done, 100));
  }
  const what = ended ?? 'was still starting';
  const waited = Date.now() - start;
  if (!ended) {
    chrome.kill('SIGKILL');
    await Promise.race([new Promise((done) => chrome.once('close', done)), new Promise((done) => setTimeout(done, 1000))]);
  }
  rmSync(profileDir, { recursive: true, force: true, maxRetries: 3 });
  throw new Error(`Chrome ${what} after ${waited} ms. Its output:\n${log.trim() || '(none)'}`);
}
