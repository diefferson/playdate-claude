#!/usr/bin/env node
// Faz o papel do Playdate no terminal: mostra as mensagens e deixa responder
// permissões e perguntas. Serve para testar a ponte e os hooks sem o aparelho.
//
//   node tools/simulador.mjs

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';

const DATA = process.env.PLAYDATE_CLAUDE_HOME || path.join(os.homedir(), '.playdate-claude');   // onde a ponte guarda a porta e o token
const config = JSON.parse(fs.readFileSync(path.join(DATA, 'config.json'), 'utf8'));
const BASE = `http://127.0.0.1:${config.port}`;

const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
const ask = (q) => new Promise((resolve) => rl.question(q, resolve));

async function get(pathname, params) {
  const url = new URL(pathname, BASE);
  url.searchParams.set('t', config.token);
  for (const [k, v] of Object.entries(params)) url.searchParams.set(k, String(v));
  const res = await fetch(url);
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json();
}

const NAMES = { claude: 'Claude', user: 'Você', notice: 'Aviso' };
let boot = '';
let since = 0;
let handled = '';

async function handlePending(p) {
  const key = `${p.id}:${p.step}`;
  if (key === handled) return;
  handled = key;
  console.log(`\n=== ${p.kind === 'question' ? p.title : 'Permissão: ' + p.title} (${p.who}) ===\n${p.text}`);
  let params;
  if (p.kind === 'permission') {
    const a = (await ask('[a] permitir  [b] negar  [enter] deixar no computador > ')).trim().toLowerCase();
    params = { d: a === 'a' ? 'allow' : a === 'b' ? 'deny' : 'pass' };
  } else {
    p.options.forEach((o, i) => console.log(`  ${i + 1}. ${o.label}${o.desc ? ' - ' + o.desc : ''}`));
    const hint = p.multi ? 'números separados por vírgula' : 'número';
    const a = (await ask(`${hint}  [enter] deixar no computador > `)).trim();
    const sel = a.split(',').map((x) => Number(x.trim()) - 1).filter((n) => Number.isInteger(n) && n >= 0);
    params = sel.length ? { d: 'select', sel: sel.join(',') } : { d: 'pass' };
  }
  const out = await get('/pd/answer', { id: p.id, step: p.step, ...params });
  console.log(out.ok ? '-> enviado' : out.gone ? '-> já tinha sido respondido' : `-> recusado: ${JSON.stringify(out)}`);
}

console.log(`Simulador conectado a ${BASE}. Ctrl+C para sair.`);
for (;;) {
  try {
    const data = await get('/pd/poll', { boot, since });
    if (data.boot !== boot) { boot = data.boot; since = 0; }
    for (const e of data.events) {
      if (e.id <= since) continue;
      since = e.id;
      console.log(`\n--- ${NAMES[e.kind] || e.kind} (${e.who}) ---\n${e.text}`);
    }
    if (data.pending) await handlePending(data.pending);
    else handled = '';
  } catch (err) {
    console.log(`(ponte fora do ar: ${err.message})`);
    await new Promise((r) => setTimeout(r, 2000));
  }
  await new Promise((r) => setTimeout(r, 1000));
}
