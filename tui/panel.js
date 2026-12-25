// Terminal panel for the mods in mods.json. Usage: node panel.js [install directory]
import fs from 'node:fs';
import path from 'node:path';
import { createElement as h, useEffect, useState } from 'react';
import { Box, Text, render, useApp, useInput } from 'ink';

// Number settings: [min, max, step]
const RANGES = {
  'pointer-speed': { speed: [1, 20, 1] },
  'smooth-scroll': { speed: [0.25, 4, 0.25], glide: [0, 3, 0.1] },
};

const readMods = (dir) => JSON.parse(fs.readFileSync(path.join(dir, 'mods.json'), 'utf8').replace(/^\uFEFF/, ''));

// One row per mod, and one per number setting below it.
export function load(dir) {
  return Object.entries(readMods(dir))
    .filter(([mod]) => fs.existsSync(path.join(dir, 'mods', `${mod}.ps1`)))
    .flatMap(([mod, settings]) => [
      { mod, key: 'enabled', value: settings.enabled === true },
      ...Object.entries(RANGES[mod] ?? {})
        .filter(([key]) => typeof settings[key] === 'number')
        .map(([key, range]) => ({ mod, key, range, value: settings[key] })),
    ]);
}

export function save(dir, rows) {
  const file = path.join(dir, 'mods.json');
  const mods = readMods(dir); // Again, to keep changes made elsewhere.
  for (const { mod, key, value } of rows) mods[mod][key] = value;
  fs.closeSync(fs.openSync(file, 'r+')); // Fails before the backup if the file is read-only.
  fs.copyFileSync(file, `${file}.bak-${new Date().toISOString().replace(/\D/g, '').slice(0, 14)}`);
  fs.writeFileSync(file, `${JSON.stringify(mods, null, 2)}\n`);
}

function step({ range, value }, by) {
  if (!range) return !value;
  const [min, max, size] = range;
  return Number(Math.min(max, Math.max(min, value + by * size)).toFixed(2));
}

export function App({ dir }) {
  const { exit } = useApp();
  const [rows, setRows] = useState(() => load(dir));
  const [at, setAt] = useState(0);
  const [changed, setChanged] = useState(new Set());
  const [note, setNote] = useState('');
  const isLive = () => fs.existsSync(path.join(dir, 'state', 'state.json'));
  const [live, setLive] = useState(isLive);
  useEffect(() => {
    const timer = setInterval(() => setLive(isLive()), 2000);
    return () => clearInterval(timer);
  }, []);

  useInput((input, key) => {
    if (input === 'q') exit();
    if (!rows.length) return;
    if (key.upArrow || key.downArrow) setAt((at + (key.upArrow ? rows.length - 1 : 1)) % rows.length);
    if (key.leftArrow || key.rightArrow || (input === ' ' && !rows[at].range)) {
      setRows(rows.with(at, { ...rows[at], value: step(rows[at], key.leftArrow ? -1 : 1) }));
      setChanged(new Set(changed).add(at));
      setNote('');
    }
    if (input === 's' && changed.size) {
      try {
        save(dir, rows.filter((_, i) => changed.has(i)));
        setChanged(new Set());
        setNote('Saved. Applies from the next session.');
      } catch (error) {
        setNote(['EPERM', 'EACCES'].includes(error.code) ? 'Not saved: run this terminal as administrator.' : `Not saved: ${error.message}`);
      }
    }
  });

  return h(Box, { flexDirection: 'column', padding: 1 },
    h(Text, null, h(Text, { bold: true }, 'Sunshine displays  '), h(Text, { color: live ? 'green' : 'gray' }, live ? '● streaming' : '○ idle')),
    h(Box, { flexDirection: 'column', marginY: 1 },
      rows.length ? rows.map((row, i) => h(Text, { key: `${row.mod}.${row.key}`, color: i === at ? 'yellow' : undefined },
        i === at ? '› ' : '  ',
        (row.range ? `  ${row.key}` : row.mod).padEnd(26),
        row.range ? row.value : h(Text, { color: row.value ? 'green' : 'gray' }, row.value ? 'on' : 'off'),
        changed.has(i) ? ' *' : '')) : h(Text, null, 'No mods installed.')),
    h(Text, { dimColor: !note }, note || '↑↓ move   ←→ change   s save   q quit'));
}

if (import.meta.main) {
  const dir = process.argv[2] ?? path.join(process.env.ProgramData, 'SunshineVirtualDisplay');
  if (fs.existsSync(path.join(dir, 'mods.json'))) render(h(App, { dir }));
  else console.error(`No mods.json in ${dir}. Run the main installer first.`);
}
