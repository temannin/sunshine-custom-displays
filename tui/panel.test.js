import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { createElement } from 'react';
import { render } from 'ink';
import { App } from './panel.js';

test('changes only the edited settings, on save', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'vdd-tui-'));
  const file = path.join(dir, 'mods.json');
  const before = '\uFEFF{"pointer-speed":{"enabled":true,"speed":20,"custom":true},"smooth-scroll":{"enabled":true,"glide":1.6},"missing":{"enabled":true}}';
  fs.writeFileSync(file, before);
  fs.mkdirSync(path.join(dir, 'mods'));
  for (const mod of ['pointer-speed', 'smooth-scroll']) fs.writeFileSync(path.join(dir, 'mods', `${mod}.ps1`), '');

  let frame = '';
  const stdout = Object.assign(new EventEmitter(), { columns: 80, rows: 24, write: (text) => { if (text.trim()) frame = text; } });
  const keys = [];
  const stdin = Object.assign(new EventEmitter(), { isTTY: true, setEncoding() {}, setRawMode() {}, ref() {}, unref() {}, read: () => keys.shift() ?? null });
  const app = render(createElement(App, { dir }), { stdout, stdin, debug: true });
  const press = async (...all) => {
    for (const key of all) {
      keys.push(key);
      stdin.emit('readable');
      await new Promise((resolve) => setTimeout(resolve, 30));
    }
  };
  try {
    await press('');
    if (process.env.SHOW) console.log(frame);
    assert.doesNotMatch(frame, /missing/);
    const [up, down, right] = ['\x1b[A', '\x1b[B', '\x1b[C'];
    await press(down, right, up, up, right); // Speed is at its maximum; glide goes up a step.
    assert.match(frame, /glide +━+●─+ +1\.7 \*/);
    assert.match(frame, /How long a flick keeps going/);
    if (process.env.SHOW) console.log(frame);
    assert.equal(fs.readFileSync(file, 'utf8'), before);
    await press('s');
    assert.match(frame, /Saved/);
    const mods = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.deepEqual(mods['pointer-speed'], { enabled: true, speed: 20, custom: true });
    assert.deepEqual(mods['smooth-scroll'], { enabled: true, glide: 1.7 });
    assert.equal(fs.readdirSync(dir).filter((name) => name.includes('.bak-')).length, 1);
  } finally {
    app.unmount();
    fs.rmSync(dir, { recursive: true });
  }
});
