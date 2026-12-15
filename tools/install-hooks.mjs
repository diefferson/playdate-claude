#!/usr/bin/env node
// Liga (ou desliga) os hooks do Claude Code que falam com a ponte, direto no settings.json.
// É o caminho manual: quem instala o plugin (pasta plugin/) não precisa disto, e deve rodar
// com --remove se já tinha ligado os hooks assim, para os avisos não chegarem em dobro.
// Mexe só nas entradas que apontam para a ponte e guarda uma cópia do arquivo antes.
//
//   node tools/install-hooks.mjs            liga
//   node tools/install-hooks.mjs --remove   desliga
//   node tools/install-hooks.mjs --file <caminho do settings.json>

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const DATA = process.env.PLAYDATE_CLAUDE_HOME || path.join(os.homedir(), '.playdate-claude');   // onde a ponte guarda a porta e o token
const argv = process.argv.slice(2);
const remove = argv.includes('--remove');
const fileArg = argv.indexOf('--file');
const file = fileArg >= 0 ? argv[fileArg + 1] : path.join(os.homedir(), '.claude', 'settings.json');

let port = 8765;
try { port = JSON.parse(fs.readFileSync(path.join(DATA, 'config.json'), 'utf8')).port || port; } catch { /* ponte ainda não rodou */ }
const URL_HOOK = `http://127.0.0.1:${port}/hook`;

// Evento -> tempo máximo (s). O de permissão espera a sua resposta no Playdate.
const EVENTS = { PermissionRequest: 330, Stop: 10, Notification: 10, UserPromptSubmit: 10 };

let settings = {};
if (fs.existsSync(file)) {
  settings = JSON.parse(fs.readFileSync(file, 'utf8'));
  const backup = `${file}.antes-do-playdate`;
  if (!fs.existsSync(backup)) fs.copyFileSync(file, backup);
}

// Hook do tipo "command" com curl, e não do tipo "http": com o sandbox do Claude Code ligado,
// hooks HTTP passam pelo proxy do sandbox, que recusa 127.0.0.1 com erro 403.
// Se a ponte estiver desligada, o curl falha em silêncio e o Claude segue normalmente.
const command = (timeout) =>
  `/usr/bin/curl -s -m ${timeout - 5} -X POST -H 'Content-Type: application/json' --data-binary @- ${URL_HOOK} 2>/dev/null || true`;

const BRIDGE_URL = /http:\/\/127\.0\.0\.1:\d+\/hook\b/;
const isOurs = (group) => (group.hooks || []).some((h) =>
  (h.type === 'http' && BRIDGE_URL.test(h.url || '')) || (h.type === 'command' && BRIDGE_URL.test(h.command || '')));
const hooks = settings.hooks && typeof settings.hooks === 'object' ? settings.hooks : {};
const changed = [];

for (const [event, timeout] of Object.entries(EVENTS)) {
  const groups = Array.isArray(hooks[event]) ? hooks[event] : [];
  const kept = groups.filter((g) => !isOurs(g));
  if (remove) {
    if (kept.length !== groups.length) changed.push(event);
    if (kept.length) hooks[event] = kept; else delete hooks[event];
  } else {
    hooks[event] = [...kept, { hooks: [{ type: 'command', command: command(timeout), timeout }] }];
    changed.push(event);
  }
}

if (Object.keys(hooks).length) settings.hooks = hooks; else delete settings.hooks;
fs.mkdirSync(path.dirname(file), { recursive: true });
fs.writeFileSync(file, JSON.stringify(settings, null, 2) + '\n');

console.log(remove
  ? `Hooks da ponte removidos de ${file}: ${changed.join(', ') || 'nenhum encontrado'}.`
  : `Hooks da ponte ligados em ${file}: ${changed.join(', ')} -> ${URL_HOOK}`);
console.log('Vale para as sessões abertas a partir de agora.');
