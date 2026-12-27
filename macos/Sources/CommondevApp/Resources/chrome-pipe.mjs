// Private, NUL-delimited Chrome DevTools transport. No TCP listener, user profile,
// extension, shell, or ability for a tool argument to select a process.
import { spawn } from 'node:child_process';
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { StringDecoder } from 'node:string_decoder';

export class ChromePipe {
  #next = 0;
  #pending = new Map();
  #browser;
  #closed = false;

  constructor(onEvent, onExit) {
    const bin = ['Google Chrome', 'Chromium', 'Google Chrome for Testing']
      .map(name => '/Applications/' + name + '.app/Contents/MacOS/' + name).find(existsSync);
    if (!bin) throw new Error('chrome');
    const profile = mkdtempSync(join(tmpdir(), 'commondev-chrome-'));
    const child = this.#browser = spawn(bin, [
      '--headless=new', '--remote-debugging-pipe', '--user-data-dir=' + profile,
      '--no-first-run', '--no-default-browser-check', '--disable-background-networking',
      '--disable-component-update', '--disable-sync', '--disable-extensions', '--disable-breakpad',
      '--disable-default-apps', '--disable-notifications', '--password-store=basic',
      '--noerrdialogs', '--mute-audio', '--disable-features=Translate', 'about:blank'
    ], {stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe']});
    child.once('error', () => this.close());
    child.once('close', () => {
      this.#closed = true;
      for (const {reject} of this.#pending.values()) reject(new Error('closed'));
      this.#pending.clear();
      try { rmSync(profile, {recursive: true, force: true, maxRetries: 3}); } catch {}
      onExit();
    });
    child.stdio[3].on('error', () => this.close());
    child.stdio[4].on('error', () => this.close());
    const decoder = new StringDecoder('utf8');
    let buffer = '';
    child.stdio[4].on('data', chunk => {
      buffer += decoder.write(chunk);
      if (buffer.length > 16_000_000) return this.close();
      let end;
      while ((end = buffer.indexOf('\0')) >= 0) {
        let message;
        try { message = JSON.parse(buffer.slice(0, end)); } catch { return this.close(); }
        buffer = buffer.slice(end + 1);
        if (!message.id) { onEvent(message); continue; }
        const pending = this.#pending.get(message.id);
        if (!pending) continue;
        this.#pending.delete(message.id);
        clearTimeout(pending.timer);
        if (message.error) pending.reject(new Error('cdp'));
        else pending.resolve(message.result);
      }
    });
  }

  send(method, params = {}, sessionId) {
    if (this.#closed) return Promise.reject(new Error('closed'));
    const id = ++this.#next;
    return new Promise((resolve, reject) => {
      // Never retry an input whose outcome is uncertain.
      const timer = setTimeout(() => this.close(), 15000);
      this.#pending.set(id, {resolve, reject, timer});
      this.#browser.stdio[3].write(JSON.stringify({id, method, params, sessionId}) + '\0');
    });
  }

  close() {
    if (this.#closed) return;
    this.#closed = true;
    this.#browser.kill('SIGTERM');
    setTimeout(() => this.#browser.kill('SIGKILL'), 1500).unref();
  }
}
