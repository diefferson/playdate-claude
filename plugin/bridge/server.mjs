#!/usr/bin/env node
// Ponte entre o Claude Code (hooks HTTP) e o app do Playdate (cliente HTTP por Wi-Fi).
//
//   Claude Code --POST /hook--> [ponte] <--GET /pd/poll, /pd/answer-- Playdate
//
// Sem dependências: só Node 18+.

import http from 'node:http';
import os from 'node:os';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { SessionIndex } from './sessions.mjs';
import { Voice, findCommand } from './voice.mjs';
import { langOf, tr, DEFAULT_REPLIES, VOICE_PROMPTS } from './texts.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));

// ---------------------------------------------------------------- opções

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) continue;
    const key = a.slice(2);
    const next = argv[i + 1];
    if (next === undefined || next.startsWith('--')) out[key] = true;
    else { out[key] = next; i++; }
  }
  return out;
}

const args = parseArgs(process.argv.slice(2));

// Pasta de dados (token, porta, modelo de voz, log): fixa na conta do usuário, para valer tanto para a
// ponte rodada daqui quanto para a instalada como plugin, que muda de pasta a cada atualização.
const DATA = path.resolve(typeof args.data === 'string' ? args.data
  : (process.env.PLAYDATE_CLAUDE_HOME || path.join(os.homedir(), '.playdate-claude')));
const CONFIG_PATH = path.join(DATA, 'config.json');
function loadConfig() {
  fs.mkdirSync(DATA, { recursive: true, mode: 0o700 });
  let cfg = {};
  let changed = false;
  try { cfg = JSON.parse(fs.readFileSync(CONFIG_PATH, 'utf8')); } catch { /* primeira execução */ }
  if (!cfg.token) { cfg.token = crypto.randomBytes(12).toString('hex'); changed = true; }
  if (!cfg.port) { cfg.port = 8765; changed = true; }
  if (changed) fs.writeFileSync(CONFIG_PATH, JSON.stringify(cfg, null, 2) + '\n', { mode: 0o600 });
  return cfg;
}

function lanAddress() {
  const ifaces = os.networkInterfaces();
  const names = Object.keys(ifaces).sort((a, b) => (a === 'en0' ? -1 : b === 'en0' ? 1 : a.localeCompare(b)));
  for (const name of names) {
    for (const info of ifaces[name] || []) {
      if (info.family === 'IPv4' && !info.internal && !info.address.startsWith('169.254.')) return info.address;
    }
  }
  return null;
}

const config = loadConfig();
const PORT = Number(args.port || config.port);
const TOKEN = config.token;
const HOST = typeof args.host === 'string' ? args.host : lanAddress();
// Quanto tempo (s) um pedido fica esperando o Playdate antes de voltar ao fluxo normal.
const WAIT_MS = Number(args.wait || 300) * 1000;
// O Playdate conta como "presente" se consultou a ponte nos últimos segundos.
const ONLINE_MS = 6000;

// Conversas antigas: onde o Claude Code as guarda, quantas listar e como responder a elas.
const PROJECTS_DIR = typeof args.projects === 'string' ? args.projects : path.join(os.homedir(), '.claude', 'projects');
const CLAUDE_NAME = typeof args.claude === 'string' ? args.claude : (config.claude || 'claude');
// Iniciada por um hook, a ponte pode não ter no PATH a pasta onde o claude foi instalado.
const CLAUDE_CMD = findCommand(CLAUDE_NAME) || CLAUDE_NAME;
const READ_ONLY = args['read-only'] === true;      // só leitura: o Playdate não envia mensagens ao Claude
const RUN_LIMIT_MS = 30 * 60 * 1000;
const CUSTOM_REPLIES = Array.isArray(config.replies) && config.replies.length ? config.replies.map(String).slice(0, 8) : null;
const repliesFor = (lang) => CUSTOM_REPLIES || DEFAULT_REPLIES[lang];
const index = new SessionIndex(PROJECTS_DIR, Number(args.sessions) || 40);

// Voz: o Playdate grava, a ponte transcreve com o whisper.cpp deste computador.
const voice = new Voice({
  command: typeof args.whisper === 'string' ? args.whisper : (config.whisper || 'whisper-cli'),
  model: path.resolve(DATA, typeof args.model === 'string' ? args.model : (config.model || 'models/ggml-large-v3-turbo-q5_0.bin')),
});
// Idioma da transcrição e dica de vocabulário: fixos se configurados; senão acompanham o idioma do app.
const VOICE_LANG = typeof args.lang === 'string' ? args.lang : (config.voiceLang || null);
const VOICE_PROMPT = typeof config.voicePrompt === 'string' ? config.voicePrompt : null;

// ---------------------------------------------------------------- texto

const PUNCT = new Map(Object.entries({
  '‘': "'", '’': "'", '‚': "'", '“': '"', '”': '"', '„': '"',
  '–': '-', '—': '-', '−': '-', '…': '...', '•': '-', '·': '-',
  '→': '->', '←': '<-', '⇒': '=>', '✓': 'ok', '✔': 'ok', '✗': 'x',
  ' ': ' ', ' ': ' ', ' ': ' ', '​': '', '﻿': '', '\t': '  ',
}));

// Deixa o texto legível numa tela de 400x240 com a fonte do sistema:
// tira a marcação Markdown, troca pontuação tipográfica e remove emoji.
function plain(text, { ascii = false, max = 2500 } = {}) {
  let s = String(text ?? '');
  s = s.replace(/\r\n?/g, '\n');
  s = s.replace(/^```[^\n]*$/gm, '');                  // cercas de código
  s = s.replace(/!?\[([^\]]*)\]\(([^)]*)\)/g, '$1');     // links e imagens
  s = s.replace(/^#{1,6}\s+/gm, '');                    // títulos
  s = s.replace(/\*\*([^*\n]+)\*\*/g, '$1').replace(/__([^_\n]+)__/g, '$1');
  s = s.replace(/`([^`\n]+)`/g, '$1');
  s = s.replace(/^\s*\|?[\s:|-]{3,}\|?\s*$/gm, '');      // linha separadora de tabela
  s = Array.from(s, (c) => PUNCT.get(c) ?? c).join('');
  if (ascii) s = s.normalize('NFD').replace(/[̀-ͯ]/g, '');
  s = Array.from(s).filter((c) => c === '\n' || (c >= ' ' && c <= 'ÿ' && c !== '\u007F')).join('');
  s = s.replace(/ {2,}/g, (m, at, all) => (at === 0 || all[at - 1] === '\n' ? m : ' '));  // sobras de emoji removido
  s = s.replace(/[ ]+$/gm, '').replace(/\n{3,}/g, '\n\n').trim();
  if (s.length > max) s = s.slice(0, max).trimEnd() + '\n[...]';
  return s;
}

// Uma linha só, para títulos e rótulos.
function oneLine(text, max, opts = {}) {
  const line = plain(text, { ...opts, max: max * 4 }).split('\n')[0].trim();
  return line.length > max ? line.slice(0, max - 3).trimEnd() + '...' : line;
}

function sessionLabel(body) {
  const name = body.cwd ? path.basename(String(body.cwd)) : '';
  return name.length > 22 ? name.slice(0, 21) + '~' : name;
}

function describeTool(name, input, lang) {
  const i = input || {};
  switch (name) {
    case 'Bash':
    case 'PowerShell':
      return [i.description, i.command].filter(Boolean).join('\n\n');
    case 'Edit':
    case 'Write':
    case 'NotebookEdit':
    case 'Read':
      return [i.file_path || i.notebook_path, i.new_string ?? i.content ?? ''].filter(Boolean).join('\n\n');
    case 'WebFetch':
      return [i.url, i.prompt].filter(Boolean).join('\n\n');
    case 'WebSearch':
      return String(i.query ?? '');
    case 'ExitPlanMode':
      return String(i.plan ?? tr(lang, 'Sair do modo de plano'));
    default:
      return JSON.stringify(i, null, 1);
  }
}

// ---------------------------------------------------------------- estado

const BOOT = crypto.randomBytes(4).toString('hex');
const MAX_EVENTS = 60;
const events = [];           // { id, kind: 'claude'|'user'|'notice', who, text }
let nextEventId = 1;
const pending = new Map();   // id -> pedido aguardando resposta
let nextPendingId = 1;
let lastPollAt = 0;
let wasOnline = false;

function log(...parts) {
  const t = new Date().toLocaleTimeString('pt-BR');
  console.log(`[${t}]`, ...parts);
}

function playdateOnline() {
  return Date.now() - lastPollAt < ONLINE_MS;
}

function addEvent(kind, who, text) {
  if (!text || !String(text).trim()) return;
  const body = String(text);
  // A mesma resposta pode chegar por dois caminhos (hook e saída do comando): fica só uma.
  const now = Date.now();
  if (events.slice(-10).some((e) => e.kind === kind && e.who === who && e.text.trim() === body.trim() && now - e.at < 15000)) return;
  events.push({ id: nextEventId++, kind, who, text: body, at: now });
  while (events.length > MAX_EVENTS) events.shift();
}

function settle(item, result, why) {
  if (!pending.has(item.id)) return;
  pending.delete(item.id);
  clearTimeout(item.timer);
  log(`${item.kind === 'question' ? 'pergunta' : 'permissão'} #${item.id} (${item.tool}): ${why}`);
  item.finish(result);
}

// Resposta vazia = "sem decisão": o Claude Code segue o fluxo normal dele.
const PASS = null;

function permissionOutput(item, behavior, lang) {
  if (item.event === 'PreToolUse') {
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: behavior, permissionDecisionReason: tr(lang, 'Decidido no Playdate') } };
  }
  const decision = { behavior };
  if (behavior === 'deny') decision.message = tr(lang, 'Negado pelo usuário no Playdate.');
  if (behavior === 'allow' && item.tool === 'ExitPlanMode') decision.updatedInput = item.input;
  return { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision } };
}

function questionOutput(item) {
  const answers = {};
  item.questions.forEach((q, i) => {
    answers[q.question] = item.picked[i].map((n) => q.options[n].label).join(', ');
  });
  const updatedInput = { ...item.input, answers };
  if (item.event === 'PreToolUse') {
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'allow', updatedInput } };
  }
  return { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'allow', updatedInput } } };
}

// ---------------------------------------------------------------- hooks (Claude Code)

const SKIP_NOTIFICATIONS = new Set(['permission_prompt', 'elicitation_response', 'elicitation_complete', 'auth_success']);

function handleHook(body, res, req) {
  const event = body.hook_event_name;
  const who = sessionLabel(body);
  const reply = (obj) => {
    if (res.writableEnded) return;
    if (obj === PASS) { res.writeHead(200); res.end(); return; }
    const data = JSON.stringify(obj);
    res.writeHead(200, { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data) });
    res.end(data);
  };

  if (event === 'Stop' || event === 'UserPromptSubmit') {
    // O turno terminou (ou começou outro): o que estava pendente nessa sessão já foi resolvido em outro lugar.
    for (const item of [...pending.values()]) {
      if (item.session === body.session_id) settle(item, PASS, 'resolvido no computador');
    }
    if (event === 'Stop') { addEvent('claude', who, body.last_assistant_message); log(`Claude terminou (${who})`); }
    else { addEvent('user', who, body.prompt); log(`mensagem sua (${who})`); }
    return reply(PASS);
  }

  if (event === 'Notification') {
    if (!SKIP_NOTIFICATIONS.has(body.notification_type)) addEvent('notice', who, body.message);
    return reply(PASS);
  }

  const isQuestion = body.tool_name === 'AskUserQuestion';
  const holdable = event === 'PermissionRequest' || (event === 'PreToolUse' && isQuestion);
  if (!holdable) return reply(PASS);
  if (!playdateOnline()) { log(`${body.tool_name}: Playdate ausente, segue no computador`); return reply(PASS); }

  const input = body.tool_input || {};
  const item = {
    id: nextPendingId++,
    event,
    session: body.session_id,
    who,
    tool: body.tool_name,
    input,
    kind: 'permission',
    finish: reply,
  };

  if (isQuestion) {
    const questions = (Array.isArray(input.questions) ? input.questions : [])
      .filter((q) => q && q.question && Array.isArray(q.options) && q.options.length > 0);
    if (questions.length === 0) return reply(PASS);
    item.kind = 'question';
    item.questions = questions;
    item.picked = [];
  }

  item.timer = setTimeout(() => settle(item, PASS, 'sem resposta, volta ao computador'), WAIT_MS);
  // Se o Claude Code desistir do hook (por exemplo, você respondeu no computador), some do Playdate.
  res.on('close', () => { if (!res.writableEnded) settle(item, PASS, 'resolvido no computador'); });
  pending.set(item.id, item);
  log(`${item.kind === 'question' ? 'pergunta' : 'permissão'} #${item.id} (${item.tool}) enviada ao Playdate`);
}

// ---------------------------------------------------------------- Playdate

// Como escrever a resposta a um pedido do Playdate: sem acentos ou não, e em que idioma.
const textOpts = (query) => ({ ascii: query.get('ascii') === '1', lang: langOf(query.get('lang')) });

function pendingView(item, opts) {
  const short = { ...opts, max: 1800 };
  if (item.kind === 'question') {
    const step = item.picked.length;
    const q = item.questions[step];
    return {
      id: item.id,
      step,
      steps: item.questions.length,
      kind: 'question',
      who: item.who,
      title: plain(q.header || tr(opts.lang, 'Pergunta'), { ...opts, max: 30 }),
      text: plain(q.question, short),
      multi: q.multiSelect === true,
      options: q.options.slice(0, 8).map((o) => ({
        label: plain(o.label, { ...opts, max: 120 }),
        desc: plain(o.description || '', { ...opts, max: 240 }),
      })),
    };
  }
  return {
    id: item.id,
    step: 0,
    steps: 1,
    kind: 'permission',
    who: item.who,
    title: plain(item.tool, { ...opts, max: 30 }),
    text: plain(describeTool(item.tool, item.input, opts.lang), short),
  };
}

function handlePoll(query) {
  lastPollAt = Date.now();
  if (!wasOnline) { wasOnline = true; log('Playdate conectado'); }
  const opts = textOpts(query);
  let since = Number(query.get('since')) || 0;
  if (query.get('boot') !== BOOT) since = 0;
  let fresh = events.filter((e) => e.id > since);
  if (since === 0) fresh = fresh.slice(-5);
  fresh = fresh.slice(0, 3);   // respostas pequenas: o Playdate busca o resto na próxima consulta
  const out = {
    boot: BOOT,
    events: fresh.map((e) => ({ id: e.id, kind: e.kind, who: e.who, text: plain(e.text, opts) })),
    waiting: pending.size,
  };
  const first = pending.values().next().value;
  if (first) out.pending = pendingView(first, opts);
  return out;
}

function handleAnswer(query) {
  const lang = langOf(query.get('lang'));
  const item = pending.get(Number(query.get('id')));
  if (!item) return { ok: false, gone: true };
  const decision = query.get('d');
  if (decision === 'pass') { settle(item, PASS, 'passado ao computador pelo Playdate'); return { ok: true }; }

  if (item.kind === 'permission') {
    if (decision !== 'allow' && decision !== 'deny') return { ok: false, error: tr(lang, 'decisão inválida') };
    settle(item, permissionOutput(item, decision, lang), decision === 'allow' ? 'PERMITIDO no Playdate' : 'NEGADO no Playdate');
    return { ok: true };
  }

  const step = item.picked.length;
  if (Number(query.get('step')) !== step) return { ok: false, stale: true };
  const count = Math.min(item.questions[step].options.length, 8);
  const sel = String(query.get('sel') || '').split(',').filter((x) => x !== '').map(Number);
  const valid = sel.length > 0 && sel.every((n) => Number.isInteger(n) && n >= 0 && n < count);
  if (decision !== 'select' || !valid) return { ok: false, error: tr(lang, 'seleção inválida') };
  if (!item.questions[step].multiSelect && sel.length !== 1) return { ok: false, error: tr(lang, 'seleção inválida') };
  item.picked.push([...new Set(sel)]);
  if (item.picked.length === item.questions.length) settle(item, questionOutput(item), 'respondida no Playdate');
  return { ok: true };
}

// ---------------------------------------------------------------- conversas antigas

// Há quanto tempo a conversa foi usada. `phrase`: a frase inteira ("há 5min", "5min ago"), para o app
// com idiomas; o app de antes escrevia o "há" por conta própria e recebe só o tempo.
function age(mtime, lang, phrase) {
  const minutes = Math.max(0, (Date.now() - mtime) / 60000);
  if (minutes < 1) return tr(lang, 'agora');
  const span = minutes < 60 ? `${Math.floor(minutes)}min` : minutes < 1440 ? `${Math.floor(minutes / 60)}h` : `${Math.floor(minutes / 1440)}d`;
  return phrase ? tr(lang, 'há {0}', span) : span;
}

const sessionTitle = (entry, opts = {}) => oneLine(entry.title || entry.firstPrompt || tr(opts.lang, 'Sem título'), 60, opts);
const sessionWho = (entry, opts) => oneLine(path.basename(entry.cwd || ''), 22, opts);
// Recusa com o motivo no idioma do app (`message` é a chave em português de texts.mjs).
const refuse = (message, opts, ...values) => ({ ok: false, error: plain(tr(opts.lang, message, ...values), opts) });

function handleSessions(query) {
  const opts = textOpts(query);
  const { indexing, sessions } = index.list();
  return {
    ok: true,
    indexing,
    canSend: !READ_ONLY,
    canVoice: !READ_ONLY && !voice.problem(),
    replies: repliesFor(opts.lang).map((r) => oneLine(r, 60, opts)),
    sessions: sessions.slice(0, 30).map((e) => ({
      sid: e.id, title: sessionTitle(e, opts), who: sessionWho(e, opts), age: plain(age(e.mtime, opts.lang, query.has('lang')), opts), busy: runs.has(e.id),
    })),
  };
}

async function handleMessage(query) {
  const opts = textOpts(query);
  const entry = await index.open(String(query.get('s') || ''));
  if (!entry || entry.messages.length === 0) return refuse('Conversa não encontrada', opts);
  const total = entry.messages.length;
  let i = Number(query.get('i'));
  if (!Number.isInteger(i) || i < 1 || i > total) i = total;
  const message = entry.messages[i - 1];
  return {
    ok: true, sid: entry.id, i, total, kind: message.kind,
    text: plain(message.text, { ...opts, max: 3500 }),
    title: sessionTitle(entry, opts), who: sessionWho(entry, opts),
  };
}

// Respostas enviadas pelo Playdate: continuam a conversa com `claude -p --resume`, na pasta dela.
// A resposta do Claude volta pelos hooks, como em qualquer outra sessão.
const runs = new Map();

async function handleSend(query) {
  const opts = textOpts(query);
  if (READ_ONLY) return refuse('Envio desligado na ponte', opts);
  const entry = await index.open(String(query.get('s') || ''));
  if (!entry) return refuse('Conversa não encontrada', opts);
  const quick = query.get('r');
  const spoken = query.get('v');
  const raw = spoken ? voice.text(spoken)
    : quick !== null && quick !== '' ? repliesFor(opts.lang)[Number(quick)] : query.get('q');
  const text = String(raw || '').trim().slice(0, 1000);
  if (!text) return refuse('Mensagem vazia', opts);
  if (runs.has(entry.id)) return refuse('O Claude ainda está respondendo nesta conversa', opts);
  if (!entry.cwd || !fs.existsSync(entry.cwd)) return refuse('A pasta desta conversa não existe mais', opts);

  const who = sessionLabel({ cwd: entry.cwd });   // o mesmo rótulo que os hooks dão a esta pasta
  const child = spawn(CLAUDE_CMD, ['-p', '--resume', entry.id, text], { cwd: entry.cwd, stdio: ['ignore', 'pipe', 'pipe'] });
  runs.set(entry.id, child);
  log(`resposta do Playdate enviada à conversa "${sessionTitle(entry)}" (${who})`);
  let out = '';
  let err = '';
  let done = false;
  child.stdout.on('data', (d) => { if (out.length < 200000) out += d; });
  child.stderr.on('data', (d) => { if (err.length < 20000) err += d; });
  const timer = setTimeout(() => child.kill(), RUN_LIMIT_MS);
  const finish = (problem) => {
    if (done) return;
    done = true;
    clearTimeout(timer);
    runs.delete(entry.id);
    if (problem) {
      log(`o Claude não respondeu na conversa "${sessionTitle(entry)}": ${problem}`);
      addEvent('notice', who, tr(opts.lang, 'O Claude não respondeu: {0}', problem));
    } else {
      log(`o Claude respondeu na conversa "${sessionTitle(entry)}"`);
      addEvent('claude', who, out);
    }
  };
  child.on('error', (e) => finish(tr(opts.lang, 'não consegui rodar "{0}" ({1})', CLAUDE_CMD, e.message)));
  child.on('close', (code) => finish(code === 0 ? null : ((err || out).trim().split('\n').slice(-3).join(' ') || tr(opts.lang, 'código {0}', code))));
  return { ok: true };
}

// ---------------------------------------------------------------- voz

// O Playdate manda a gravação (lei mu, num pedido só; ou em pedaços, cada um dizendo onde começa);
// o último pedaço (last=1) dispara a transcrição.
async function handleVoice(query, body) {
  const opts = textOpts(query);
  const id = String(query.get('id') || '');
  if (!/^[\w-]{1,40}$/.test(id)) return refuse('Gravação sem identificação', opts);
  const fail = (message, ...values) => ({ id, ...refuse(message, opts, ...values) });
  if (READ_ONLY) return fail('Envio desligado na ponte');
  const problem = voice.problem();
  if (problem) return fail('Voz indisponível: {0}', tr(opts.lang, problem));
  try {
    const got = voice.add(id, body, Number(query.get('off') || 0));
    if (query.get('last') !== '1') return { ok: true, id, got };
    const result = await voice.finish(id, {
      format: query.get('fmt') === 'ulaw' ? 'ulaw' : 'wav',
      rate: Number(query.get('rate')),
      seconds: Number(query.get('dur')) / 1000,
      language: VOICE_LANG || opts.lang,
      prompt: VOICE_PROMPT ?? VOICE_PROMPTS[opts.lang],
    });
    const volume = `pico ${(result.peak * 100).toFixed(1)}%, média ${(result.rms * 100).toFixed(2)}%`;
    if (result.silent) {
      log(`voz: ${result.duration.toFixed(1)} s de áudio sem som (${volume})`);
      return { ...fail('Não ouvi nada. Fale mais perto do Playdate.'), got };
    }
    log(`voz: ${result.duration.toFixed(1)} s de áudio (${Math.ceil(got / 1024)} KB, ${volume}) transcritos em ${result.took.toFixed(1)} s`);
    if (result.file) log(`voz: áudio guardado em ${result.file}`);
    if (!result.text) return { ...fail('Não entendi nada na gravação'), got };
    return { ok: true, id, got, text: plain(result.text, { ...opts, max: 1500 }) };
  } catch (err) {
    voice.discard(id);
    log('voz:', err.message);
    const reason = tr(opts.lang, err.message);
    return fail(reason.charAt(0).toUpperCase() + reason.slice(1));
  }
}

// ---------------------------------------------------------------- pareamento

// O app não traz endereço nem token: na primeira vez ele pede o endereço deste computador e um código
// de 6 dígitos, que só vale por alguns minutos depois de pedido aqui (POST /pair, só deste computador).
// Com o código certo o app recebe o token e o guarda no aparelho.
const PAIR_MINUTES = 5;
const PAIR_TRIES = 5;
let pairing = null;       // { code, until, tries }

function openPairing() {
  pairing = { code: String(crypto.randomInt(0, 1000000)).padStart(6, '0'), until: Date.now() + PAIR_MINUTES * 60000, tries: 0 };
  log(`pareamento aberto por ${PAIR_MINUTES} minutos`);
  return { ok: true, host: HOST, port: PORT, code: pairing.code, minutes: PAIR_MINUTES, usb: usbPair(pairing.code) };
}

// Com o Playdate ligado por USB (macOS), manda o endereço e o código ao app pela porta serial,
// para ninguém precisar digitar. O app confere o código com a ponte por Wi-Fi do mesmo jeito.
function usbPair(code) {
  if (!HOST || process.platform !== 'darwin' || args.usb === 'off') return false;
  let sent = false;
  let names = [];
  try { names = fs.readdirSync('/dev').filter((n) => n.startsWith('cu.usbmodemPD')); } catch { /* sem /dev */ }
  for (const name of names) {
    try {
      const fd = fs.openSync(`/dev/${name}`, fs.constants.O_RDWR | fs.constants.O_NOCTTY | fs.constants.O_NONBLOCK);
      fs.writeSync(fd, `msg pair ${HOST} ${PORT} ${code}\n`);
      setTimeout(() => { try { fs.closeSync(fd); } catch { /* já fechou */ } }, 300);
      sent = true;
    } catch (err) {
      log(`pareamento: não consegui usar a USB (${err.code || err.message})`);
    }
  }
  if (sent) log('pareamento: endereço e código enviados ao Playdate pela USB');
  return sent;
}

function handlePair(query, req) {
  const opts = textOpts(query);
  if (!pairing || Date.now() > pairing.until) {
    pairing = null;
    return refuse('Pareamento fechado: peça um código novo no computador', opts);
  }
  const given = Buffer.from(String(query.get('code') || ''));
  const wanted = Buffer.from(pairing.code);
  if (given.length !== wanted.length || !crypto.timingSafeEqual(given, wanted)) {
    pairing.tries += 1;
    if (pairing.tries < PAIR_TRIES) return refuse('Código errado', opts);
    pairing = null;
    log('pareamento fechado: códigos errados demais');
    return refuse('Código errado demais: peça um código novo no computador', opts);
  }
  pairing = null;
  log(`Playdate pareado (${req.socket.remoteAddress})`);
  return { ok: true, token: TOKEN };
}

// ---------------------------------------------------------------- servidor

function isLoopback(req) {
  const a = req.socket.remoteAddress || '';
  return a === '127.0.0.1' || a === '::1' || a === '::ffff:127.0.0.1';
}

function tokenOk(given) {
  const a = Buffer.from(String(given || ''));
  const b = Buffer.from(TOKEN);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function sendJson(res, status, obj) {
  const data = JSON.stringify(obj);
  res.writeHead(status, { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(data) });
  res.end(data);
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x');

  if (url.pathname === '/hook' && req.method === 'POST') {
    if (!isLoopback(req)) {
      log(`hook recusado: veio de ${req.socket.remoteAddress}, não deste computador`);
      return sendJson(res, 403, { error: 'somente local' });
    }
    const chunks = [];
    let size = 0;
    req.on('data', (c) => { size += c.length; if (size < 5e6) chunks.push(c); });
    req.on('end', () => {
      let body;
      try { body = JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { body = null; }
      if (!body || typeof body !== 'object') { res.writeHead(200); res.end(); return; }
      try { handleHook(body, res, req); } catch (err) {
        log('erro no hook:', err.message);
        if (!res.writableEnded) { res.writeHead(200); res.end(); }
      }
    });
    return;
  }

  if (url.pathname === '/pair' && req.method === 'POST') {
    if (!isLoopback(req)) return sendJson(res, 403, { error: 'somente local' });
    req.resume();
    return sendJson(res, 200, HOST ? openPairing() : { ok: false, error: 'sem rede' });
  }

  // O único pedido do Playdate sem token: é ele que entrega o token, em troca do código de pareamento.
  if (url.pathname === '/pd/pair' && req.method === 'GET') return sendJson(res, 200, handlePair(url.searchParams, req));

  if (url.pathname.startsWith('/pd/') && req.method === 'GET') {
    if (!tokenOk(url.searchParams.get('t'))) return sendJson(res, 401, { error: 'token' });
    if (url.pathname === '/pd/poll') return sendJson(res, 200, handlePoll(url.searchParams));
    if (url.pathname === '/pd/answer') return sendJson(res, 200, handleAnswer(url.searchParams));
    const slow = { '/pd/sessions': handleSessions, '/pd/msg': handleMessage, '/pd/send': handleSend }[url.pathname];
    if (slow) {
      Promise.resolve().then(() => slow(url.searchParams)).then(
        (out) => sendJson(res, 200, out),
        (err) => { log('erro:', err.message); sendJson(res, 200, { ok: false, error: tr(langOf(url.searchParams.get('lang')), 'Erro na ponte') }); },
      );
      return;
    }
  }

  if (url.pathname === '/pd/voice' && req.method === 'POST') {
    if (!tokenOk(url.searchParams.get('t'))) return sendJson(res, 401, { error: 'token' });
    const chunks = [];
    let size = 0;
    const began = Date.now();
    const debug = process.env.PD_DEBUG === '1';
    if (debug) log(`voz: pedido iniciado, content-length ${req.headers['content-length']}`);
    // enquanto envia o áudio o Playdate não consulta a ponte, mas continua presente
    req.on('data', (c) => { lastPollAt = Date.now(); size += c.length; if (size <= 2e6) chunks.push(c); });
    req.on('close', () => { if (debug && !req.complete) log(`voz: pedido interrompido com ${size} bytes após ${Date.now() - began} ms`); });
    req.on('end', () => {
      voice.keep = debug;
      if (debug) log(`voz: pedaço de ${size} bytes recebido em ${Date.now() - began} ms`);
      if (size > 2e6) return sendJson(res, 200, { ok: false, error: tr(langOf(url.searchParams.get('lang')), 'Pedaço de áudio grande demais') });
      handleVoice(url.searchParams, Buffer.concat(chunks)).then(
        (out) => sendJson(res, 200, out),
        (err) => { log('erro:', err.message); sendJson(res, 200, { ok: false, error: tr(langOf(url.searchParams.get('lang')), 'Erro na ponte') }); },
      );
    });
    return;
  }

  if (url.pathname === '/status' && isLoopback(req)) {
    return sendJson(res, 200, { ok: true, playdate: playdateOnline(), events: events.length, waiting: pending.size });
  }

  sendJson(res, 404, { error: 'não encontrado' });
});

setInterval(() => {
  if (wasOnline && !playdateOnline()) { wasOnline = false; log('Playdate desconectado'); }
}, 2000).unref();

// Para os scripts do plugin: em que porta a ponte está e qual é o processo dela.
const PORT_FILE = path.join(DATA, 'port');
const PID_FILE = path.join(DATA, 'pid');
function forget() {
  try { if (fs.readFileSync(PID_FILE, 'utf8').trim() === String(process.pid)) fs.rmSync(PID_FILE, { force: true }); } catch { /* já não existe */ }
}
process.on('exit', forget);
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, () => process.exit(0));

// O Playdate reaproveita a conexão entre uma consulta e outra.
server.keepAliveTimeout = 30000;

server.on('error', (err) => {
  console.error(err.code === 'EADDRINUSE'
    ? `A porta ${PORT} já está em uso: a ponte provavelmente já está rodando.`
    : `Não consegui abrir a porta ${PORT}: ${err.message}`);
  process.exit(1);
});

server.listen(PORT, '0.0.0.0', () => {
  fs.writeFileSync(PORT_FILE, `${PORT}\n`);
  fs.writeFileSync(PID_FILE, `${process.pid}\n`);
  console.log(`[${new Date().toLocaleString()}] Ponte Claude <-> Playdate no ar.`);
  console.log(`  Hooks do Claude Code:  http://127.0.0.1:${PORT}/hook`);
  console.log(`  Playdate conecta em:   ${HOST ? `http://${HOST}:${PORT}` : '(nenhum IP de rede encontrado; use --host)'}`);
  index.scan();   // começa a ler as conversas antigas em segundo plano
  console.log(`  Conversas antigas:     ${PROJECTS_DIR}${READ_ONLY ? ' (só leitura)' : ''}`);
  console.log(`  Dados (token, modelo): ${DATA}`);
  console.log(`  Voz:                   ${voice.problem() ? `desligada (${voice.problem()})` : `whisper.cpp, ${path.basename(voice.model)}, idioma ${VOICE_LANG || 'o do app'}`}`);
  console.log('Aguardando o Playdate... (para parear um aparelho: sh plugin/scripts/bridge.sh pair)');
});
