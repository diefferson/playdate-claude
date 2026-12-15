// Teste de ponta a ponta da ponte: sobe o servidor numa porta de teste e
// faz o papel do Claude Code (hooks) e do Playdate (consultas e respostas).
//
//   node test/bridge.test.mjs

import { spawn, spawnSync } from 'node:child_process';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const { encodeWav, parseWav, resample, cleanTranscript, decodeUlaw } = await import(path.join(ROOT, 'plugin', 'bridge', 'voice.mjs'));
const PORT = 8799;
const BASE = `http://127.0.0.1:${PORT}`;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Conversas antigas de mentira: uma pasta de projetos no formato do Claude Code e um "claude" falso.
const TMP = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'ponte-teste-'));
const WORK = path.join(TMP, 'trabalho', 'meu.app');
const PROJECTS = path.join(TMP, 'projects');
const PROJECT = path.join(PROJECTS, WORK.replace(/[^a-zA-Z0-9]/g, '-'));
const SID_A = '11111111-aaaa-4aaa-8aaa-111111111111';
const SID_B = '22222222-bbbb-4bbb-8bbb-222222222222';
const FAKE_CLAUDE = path.join(TMP, 'claude-falso.sh');
const CALLS = path.join(TMP, 'chamadas.txt');
fs.mkdirSync(WORK, { recursive: true });
fs.mkdirSync(path.join(PROJECT, SID_A, 'subagents'), { recursive: true });
const jsonl = (records) => records.map((r) => JSON.stringify(r)).join('\n') + '\n';
const user = (content, extra = {}) => ({ type: 'user', cwd: WORK, message: { role: 'user', content }, ...extra });
const claude = (content, extra = {}) => ({ type: 'assistant', cwd: WORK, message: { role: 'assistant', content }, ...extra });
fs.writeFileSync(path.join(PROJECT, `${SID_A}.jsonl`), jsonl([
  { type: 'api-request-blob', blob: '"type":"user" '.repeat(5000) },
  user('<command-name>/clear</command-name>'),
  user('Lembrete interno', { isMeta: true }),
  user('Corrija o **login** do app'),
  claude([{ type: 'thinking', thinking: 'pensando' }, { type: 'text', text: 'Vou olhar o código.' }, { type: 'tool_use', id: 't1', name: 'Read', input: {} }]),
  user([{ type: 'tool_result', tool_use_id: 't1', content: 'conteúdo do arquivo' }]),
  claude([{ type: 'text', text: 'subagente falando' }], { isSidechain: true }),
  user([{ type: 'text', text: '<system-reminder>ignore</system-reminder>' }]),
  { type: 'custom-title', customTitle: 'Título velho' },
  claude([{ type: 'text', text: '## Feito\n\nCorrigi o `login` — testes passaram.' }]),
  claude([{ type: 'text', text: 'Falha de API' }], { isApiErrorMessage: true }),
  { type: 'custom-title', customTitle: 'Corrigir login' },
]));
fs.writeFileSync(path.join(PROJECT, SID_A, 'subagents', 'agent-1.jsonl'), jsonl([user('não é uma conversa')]));
fs.writeFileSync(path.join(PROJECT, `${SID_B}.jsonl`), jsonl([user('Qual é a capital da França?'), claude([{ type: 'text', text: 'Paris.' }])]));
fs.utimesSync(path.join(PROJECT, `${SID_B}.jsonl`), new Date(Date.now() - 3 * 3600e3), new Date(Date.now() - 3 * 3600e3));
fs.writeFileSync(FAKE_CLAUDE, `#!/bin/sh
printf '%s|%s|%s|%s|%s\\n' "$PWD" "$1" "$2" "$3" "$4" >> "${CALLS}"
sleep 0.4
case "$4" in
  *falhe*) echo "Failed to authenticate: sessao expirada" >&2; exit 1 ;;
esac
echo "Resposta do Claude de mentira"
`, { mode: 0o755 });

// Um "whisper" de mentira: guarda o áudio que recebeu e devolve uma frase fixa.
const FAKE_WHISPER = path.join(TMP, 'whisper-falso.sh');
const FAKE_MODEL = path.join(TMP, 'modelo.bin');
const HEARD = path.join(TMP, 'ouvido.wav');
const WHISPER_ARGS = path.join(TMP, 'whisper-args.txt');
fs.writeFileSync(FAKE_MODEL, 'x');
fs.writeFileSync(FAKE_WHISPER, `#!/bin/sh
echo "$*" > "${WHISPER_ARGS}"
cp "$4" "${HEARD}"
case "$(wc -c < "$4" | tr -d ' ')" in
  16044) echo " [BLANK_AUDIO]" ;;
  *) echo " Rode os testes, por favor. (risos)"; echo " Não faça o commit." ;;
esac
`, { mode: 0o755 });
// um segundo (ou o que for pedido) de tom, no formato em que o Playdate grava: 44,1 kHz, 16 bits, mono
const recording = (seconds = 1) => encodeWav(Float32Array.from({ length: Math.round(44100 * seconds) }, (_, i) => 0.05 * Math.sin(i / 20)), 44100);

// --host fixo para o teste não depender da rede; --wait curto para testar o tempo esgotado.
// --data numa pasta temporária: o teste não toca no token de verdade. --usb off: não fala com um Playdate ligado na USB.
const DATA = path.join(TMP, 'dados');
const SERVER = path.join('plugin', 'bridge', 'server.mjs');
const server = spawn(process.execPath, [SERVER, '--data', DATA, '--usb', 'off', '--port', String(PORT), '--wait', '2', '--host', '127.0.0.1',
  '--projects', PROJECTS, '--claude', FAKE_CLAUDE, '--whisper', FAKE_WHISPER, '--model', FAKE_MODEL],
  { cwd: ROOT, stdio: ['ignore', 'pipe', 'inherit'] });
let logs = '';
server.stdout.on('data', (d) => { logs += d; });

let failed = 0;
async function test(name, fn) {
  try { await fn(); console.log(`ok   ${name}`); } catch (err) { failed++; console.log(`FAIL ${name}\n     ${err.message}`); }
}

try {
  for (let i = 0; i < 50 && !logs.includes('Aguardando'); i++) await sleep(100);
  const token = JSON.parse(fs.readFileSync(path.join(DATA, 'config.json'), 'utf8')).token;

  const hook = async (body, signal) => {
    const res = await fetch(`${BASE}/hook`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), signal });
    const text = await res.text();
    return text === '' ? null : JSON.parse(text);
  };
  const pd = async (pathname, params = {}) => {
    const url = new URL(pathname, BASE);
    url.searchParams.set('t', params.t ?? token);
    for (const [k, v] of Object.entries(params)) if (k !== 't') url.searchParams.set(k, String(v));
    const res = await fetch(url);
    return { status: res.status, body: await res.json() };
  };
  const base = { session_id: 's1', cwd: '/x/meu-projeto' };
  const permission = (extra = {}) => ({ ...base, hook_event_name: 'PermissionRequest', tool_name: 'Bash', tool_input: { command: 'npm install', description: 'Instala dependências' }, ...extra });
  let boot = '';
  const poll = async (extra = {}) => (await pd('/pd/poll', { boot, since: 9999, ...extra })).body;

  await test('token errado é recusado', async () => {
    assert.equal((await pd('/pd/poll', { t: 'errado' })).status, 401);
  });

  await test('sem Playdate, a permissão volta na hora sem decisão', async () => {
    const t0 = Date.now();
    assert.equal(await hook(permission()), null);
    assert.ok(Date.now() - t0 < 500);
  });

  await test('mensagens chegam limpas ao Playdate', async () => {
    await pd('/pd/poll', { since: 0 });
    await hook({ ...base, hook_event_name: 'UserPromptSubmit', prompt: 'Rode os testes' });
    await hook({ ...base, hook_event_name: 'Stop', last_assistant_message: '## Pronto\n\nOs **testes** passaram — veja `npm test` e o [relatório](http://x). “Citação” → fim \u{1F389}\n\n```bash\nnpm test\n```' });
    await hook({ ...base, hook_event_name: 'Notification', notification_type: 'permission_prompt', message: 'ignorar' });
    const { body } = await pd('/pd/poll', { since: 0 });
    boot = body.boot;
    assert.deepEqual(body.events.map((e) => e.kind), ['user', 'claude']);
    assert.equal(body.events[0].who, 'meu-projeto');
    assert.equal(body.events[1].text, 'Pronto\n\nOs testes passaram - veja npm test e o relatório. "Citação" -> fim\n\nnpm test');
    assert.equal(body.pending, undefined);
  });

  await test('opção "sem acentos" translitera', async () => {
    const { body } = await pd('/pd/poll', { boot, since: 0, ascii: 1 });
    assert.match(body.events[1].text, /relatorio\. "Citacao"/);
  });

  await test('consulta com "since" só traz o que é novo', async () => {
    const { body } = await pd('/pd/poll', { boot, since: 1 });
    assert.deepEqual(body.events.map((e) => e.id), [2]);
  });

  await test('permissão: permitir', async () => {
    const waiting = hook(permission());
    await sleep(200);
    const p = (await poll()).pending;
    assert.equal(p.kind, 'permission');
    assert.equal(p.title, 'Bash');
    assert.equal(p.text, 'Instala dependências\n\nnpm install');
    assert.deepEqual((await pd('/pd/answer', { id: p.id, step: 0, d: 'allow' })).body, { ok: true });
    assert.deepEqual(await waiting, { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'allow' } } });
    assert.equal((await poll()).pending, undefined);
  });

  await test('permissão: negar', async () => {
    const waiting = hook(permission({ tool_name: 'Write', tool_input: { file_path: '/x/a.txt', content: 'oi' } }));
    await sleep(200);
    const p = (await poll()).pending;
    await pd('/pd/answer', { id: p.id, step: 0, d: 'deny' });
    const out = await waiting;
    assert.equal(out.hookSpecificOutput.decision.behavior, 'deny');
    assert.ok(out.hookSpecificOutput.decision.message);
  });

  await test('resposta repetida diz que já foi respondido', async () => {
    assert.deepEqual((await pd('/pd/answer', { id: 1, step: 0, d: 'allow' })).body, { ok: false, gone: true });
  });

  const questions = [
    { question: 'Qual framework?', header: 'Framework', options: [{ label: 'React', description: 'Biblioteca' }, { label: 'Vue', description: 'Progressivo' }], multiSelect: false },
    { question: 'Quais extras?', header: 'Extras', options: [{ label: 'Testes' }, { label: 'Lint' }, { label: 'CI' }], multiSelect: true },
  ];

  await test('pergunta em duas etapas, a segunda com múltipla escolha', async () => {
    const waiting = hook({ ...base, hook_event_name: 'PermissionRequest', tool_name: 'AskUserQuestion', tool_input: { questions } });
    await sleep(200);
    let p = (await poll()).pending;
    assert.equal(p.kind, 'question');
    assert.equal(p.steps, 2);
    assert.equal(p.multi, false);
    assert.deepEqual(p.options.map((o) => o.label), ['React', 'Vue']);
    assert.equal((await pd('/pd/answer', { id: p.id, step: 0, d: 'select', sel: '0,1' })).body.ok, false);
    assert.equal((await pd('/pd/answer', { id: p.id, step: 0, d: 'select', sel: '7' })).body.ok, false);
    assert.equal((await pd('/pd/answer', { id: p.id, step: 0, d: 'select', sel: '1' })).body.ok, true);
    p = (await poll()).pending;
    assert.equal(p.step, 1);
    assert.equal(p.multi, true);
    assert.equal((await pd('/pd/answer', { id: p.id, step: 0, d: 'select', sel: '1' })).body.stale, true);
    assert.equal((await pd('/pd/answer', { id: p.id, step: 1, d: 'select', sel: '0,2' })).body.ok, true);
    const out = await waiting;
    assert.deepEqual(out.hookSpecificOutput.decision, {
      behavior: 'allow',
      updatedInput: { questions, answers: { 'Qual framework?': 'Vue', 'Quais extras?': 'Testes, CI' } },
    });
  });

  await test('pergunta via PreToolUse usa o formato desse evento', async () => {
    const waiting = hook({ ...base, hook_event_name: 'PreToolUse', tool_name: 'AskUserQuestion', tool_input: { questions: [questions[0]] } });
    await sleep(200);
    const p = (await poll()).pending;
    await pd('/pd/answer', { id: p.id, step: 0, d: 'select', sel: '0' });
    const out = (await waiting).hookSpecificOutput;
    assert.equal(out.hookEventName, 'PreToolUse');
    assert.equal(out.permissionDecision, 'allow');
    assert.deepEqual(out.updatedInput.answers, { 'Qual framework?': 'React' });
  });

  await test('"responder no computador" devolve sem decisão', async () => {
    const waiting = hook({ ...base, hook_event_name: 'PermissionRequest', tool_name: 'AskUserQuestion', tool_input: { questions: [questions[0]] } });
    await sleep(200);
    const p = (await poll()).pending;
    await pd('/pd/answer', { id: p.id, step: 0, d: 'pass' });
    assert.equal(await waiting, null);
  });

  await test('PreToolUse de outras ferramentas não é segurado', async () => {
    assert.equal(await hook({ ...base, hook_event_name: 'PreToolUse', tool_name: 'Bash', tool_input: { command: 'ls' } }), null);
    assert.equal((await poll()).pending, undefined);
  });

  await test('hook abandonado pelo Claude Code some do Playdate', async () => {
    const abort = new AbortController();
    const waiting = hook(permission({ session_id: 's2' }), abort.signal).catch(() => 'abortado');
    await sleep(200);
    assert.ok((await poll()).pending);
    abort.abort();
    assert.equal(await waiting, 'abortado');
    await sleep(200);
    assert.equal((await poll()).pending, undefined);
  });

  await test('fim do turno limpa pedidos pendentes da sessão', async () => {
    const waiting = hook(permission({ session_id: 's3' }));
    await sleep(200);
    await hook({ session_id: 's3', cwd: '/x/p', hook_event_name: 'Stop', last_assistant_message: 'fim' });
    assert.equal(await waiting, null);
    assert.equal((await poll()).pending, undefined);
  });

  await test('sem resposta, o pedido volta ao computador após o tempo limite', async () => {
    const t0 = Date.now();
    const waiting = hook(permission({ session_id: 's4' }));
    await sleep(200);
    await poll();
    assert.equal(await waiting, null);
    assert.ok(Date.now() - t0 >= 1900);
    assert.equal((await poll()).pending, undefined);
  });

  const sessionsList = async (extra = {}) => {
    for (let i = 0; i < 30; i++) {
      const { body } = await pd('/pd/sessions', extra);
      if (!body.indexing) return body;
      await sleep(100);
    }
    throw new Error('a ponte não terminou de ler as conversas');
  };
  // a ponte entrega poucos eventos por consulta: segue pedindo até chegar ao mais recente
  const lastEvent = async () => {
    let last = null;
    for (let since = 0; ;) {
      const { events } = (await pd('/pd/poll', { boot, since })).body;
      const fresh = events.filter((e) => !last || e.id > last.id);
      if (fresh.length === 0) return last;
      last = fresh.at(-1);
      since = last.id;
    }
  };

  await test('lista as conversas antigas, da mais recente para a mais antiga', async () => {
    const body = await sessionsList({ ascii: 1 });
    assert.equal(body.ok, true);
    assert.equal(body.canSend, true);
    assert.deepEqual(body.sessions.map((s) => s.sid), [SID_A, SID_B]);
    assert.deepEqual(body.sessions[0], { sid: SID_A, title: 'Corrigir login', who: 'meu.app', age: 'agora', busy: false });
    assert.equal(body.sessions[1].title, 'Qual e a capital da Franca?');
    assert.equal(body.sessions[1].age, '3h');
    assert.ok(body.replies.length >= 1);
  });

  await test('lê as mensagens de uma conversa, só o que foi dito', async () => {
    const last = (await pd('/pd/msg', { s: SID_A })).body;
    assert.deepEqual([last.ok, last.i, last.total, last.kind], [true, 3, 3, 'claude']);
    assert.equal(last.text, 'Feito\n\nCorrigi o login - testes passaram.');
    assert.equal(last.title, 'Corrigir login');
    const first = (await pd('/pd/msg', { s: SID_A, i: 1 })).body;
    assert.deepEqual([first.kind, first.text], ['user', 'Corrija o login do app']);
    assert.equal((await pd('/pd/msg', { s: SID_A, i: 2 })).body.text, 'Vou olhar o código.');
    assert.equal((await pd('/pd/msg', { s: SID_A, i: 99 })).body.i, 3);
    assert.equal((await pd('/pd/msg', { s: 'nao-existe' })).body.ok, false);
    assert.equal((await pd('/pd/msg', { s: '../../etc/passwd' })).body.ok, false);
    assert.equal((await pd('/pd/msg', { s: SID_A, t: 'errado' })).status, 401);
  });

  await test('mensagem nova gravada na conversa aparece na próxima leitura', async () => {
    fs.appendFileSync(path.join(PROJECT, `${SID_B}.jsonl`), jsonl([user('E a da Itália?'), claude([{ type: 'text', text: 'Roma.' }])]));
    const last = (await pd('/pd/msg', { s: SID_B })).body;
    assert.deepEqual([last.i, last.total, last.text], [4, 4, 'Roma.']);
    assert.deepEqual((await sessionsList()).sessions.map((s) => s.sid), [SID_B, SID_A]);
  });

  // Espera o claude de mentira terminar naquela conversa (tempo fixo falhava com o computador ocupado).
  const idle = async (sid) => {
    for (let i = 0; i < 100 && (await pd('/pd/sessions')).body.sessions.find((x) => x.sid === sid).busy; i++) await sleep(50);
  };

  await test('resposta rápida continua a conversa na pasta dela', async () => {
    const { replies } = await sessionsList();
    assert.deepEqual((await pd('/pd/send', { s: SID_A, r: 0 })).body, { ok: true });
    const again = (await pd('/pd/send', { s: SID_A, r: 0 })).body;
    assert.equal(again.ok, false);
    assert.match(again.error, /ainda está respondendo/);
    assert.equal((await pd('/pd/sessions')).body.sessions.find((s) => s.sid === SID_A).busy, true);
    await idle(SID_A);
    assert.equal(fs.readFileSync(CALLS, 'utf8'), `${WORK}|-p|--resume|${SID_A}|${replies[0]}\n`);
    assert.deepEqual(await lastEvent().then((e) => [e.kind, e.who, e.text]), ['claude', 'meu.app', 'Resposta do Claude de mentira']);
  });

  await test('resposta que também chega pelo hook não aparece duas vezes', async () => {
    const before = (await lastEvent()).id;
    await hook({ session_id: SID_A, cwd: WORK, hook_event_name: 'Stop', last_assistant_message: 'Resposta do Claude de mentira' });
    assert.equal((await lastEvent()).id, before);
  });

  await test('texto digitado é enviado; falha do claude vira aviso', async () => {
    assert.deepEqual((await pd('/pd/send', { s: SID_B, q: 'falhe; $(touch x) `id`' })).body, { ok: true });
    await idle(SID_B);
    assert.ok(fs.readFileSync(CALLS, 'utf8').endsWith(`${WORK}|-p|--resume|${SID_B}|falhe; $(touch x) \`id\`\n`));
    assert.ok(!fs.existsSync(path.join(WORK, 'x')));
    const event = await lastEvent();
    assert.equal(event.kind, 'notice');
    assert.match(event.text, /O Claude não respondeu: Failed to authenticate: sessao expirada/);
  });

  await test('envio sem texto ou para conversa inexistente é recusado', async () => {
    assert.equal((await pd('/pd/send', { s: SID_A, q: '   ' })).body.ok, false);
    assert.equal((await pd('/pd/send', { s: SID_A, r: 99 })).body.ok, false);
    assert.equal((await pd('/pd/send', { s: 'nao-existe', r: 0 })).body.ok, false);
    assert.equal((await pd('/pd/send', { s: SID_A, r: 0, t: 'errado' })).status, 401);
  });

  const voicePost = async (params, body) => {
    const url = new URL('/pd/voice', BASE);
    for (const [k, v] of Object.entries({ t: token, ...params })) url.searchParams.set(k, String(v));
    const res = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/octet-stream' }, body });
    return { status: res.status, body: await res.json() };
  };

  // o que o app faz no Playdate: uma amostra a cada 4 (11 kHz), em lei mu
  const compact = (seconds) => Buffer.from(Array.from({ length: Math.round(11025 * seconds) }, (_, i) => (i % 40 < 20 ? 0xce : 0x4e)));

  await test('voz: áudio compacto do Playdate é convertido para 16 kHz e transcrito', async () => {
    assert.equal((await sessionsList()).canVoice, true);
    const audio = compact(1.5);
    const done = await voicePost({ id: 'v1', off: 0, last: 1, fmt: 'ulaw', rate: 11025, ascii: 1 }, audio);
    assert.deepEqual(done.body, { ok: true, id: 'v1', got: audio.length, text: 'Rode os testes, por favor. Nao faca o commit.' });
    const heard = parseWav(fs.readFileSync(HEARD));
    assert.equal(heard.rate, 16000);
    assert.equal(heard.samples.length, 24000);
    assert.ok(Math.max(...heard.samples) > 0.5, 'o volume baixo do microfone deveria ser aumentado');
    assert.match(fs.readFileSync(WHISPER_ARGS, 'utf8'), /^-m .*modelo\.bin -f .*\.wav -l pt -nt -np --prompt /);
  });

  await test('voz: WAV em pedaços; pedaço repetido substitui o anterior; a duração corta a sobra', async () => {
    const wav = recording(3);
    assert.deepEqual((await voicePost({ id: 'v2', off: 0, last: 0 }, wav.subarray(0, 60000))).body, { ok: true, id: 'v2', got: 60000 });
    assert.equal((await voicePost({ id: 'v2', off: 60000, last: 0 }, wav.subarray(60000, 90000))).body.got, 90000);
    assert.equal((await voicePost({ id: 'v2', off: 60000, last: 0 }, wav.subarray(60000, 120000))).body.got, 120000);
    const done = await voicePost({ id: 'v2', off: 120000, last: 1, dur: 2000 }, wav.subarray(120000));
    assert.equal(done.body.got, wav.length);
    assert.equal(done.body.text, 'Rode os testes, por favor. Não faça o commit.');
    assert.equal(parseWav(fs.readFileSync(HEARD)).samples.length, 32000);
    assert.equal((await voicePost({ id: 'v2b', off: 500, last: 0 }, wav.subarray(0, 100))).body.error, 'Pedaço de áudio fora de ordem');
  });

  await test('voz: o texto transcrito é enviado à conversa com os acentos', async () => {
    assert.deepEqual((await pd('/pd/send', { s: SID_A, v: 'v1' })).body, { ok: true });
    await idle(SID_A);
    assert.ok(fs.readFileSync(CALLS, 'utf8').endsWith(`${WORK}|-p|--resume|${SID_A}|Rode os testes, por favor. Não faça o commit.\n`));
    assert.equal((await pd('/pd/send', { s: SID_A, v: 'nao-existe' })).body.ok, false);
  });

  await test('voz: silêncio, áudio inválido e token errado são recusados', async () => {
    const blank = await voicePost({ id: 'v3', last: 1 }, recording(0.5));
    assert.equal(blank.body.ok, false);
    assert.match(blank.body.error, /Não entendi nada/);
    // só ruído de fundo: não chega a ser transcrito (o Whisper inventaria uma frase)
    fs.rmSync(WHISPER_ARGS, { force: true });
    const noise = encodeWav(Float32Array.from({ length: 44100 }, (_, i) => 0.002 * Math.sin(i / 3)), 44100);
    assert.match((await voicePost({ id: 'v3b', last: 1 }, noise)).body.error, /Não ouvi nada/);
    assert.ok(!fs.existsSync(WHISPER_ARGS));
    const junk = await voicePost({ id: 'v4', last: 1 }, Buffer.from('isto não é um WAV'));
    assert.deepEqual(junk.body, { id: 'v4', ok: false, error: 'O áudio recebido não é um WAV' });
    assert.equal((await voicePost({ id: 'v5', last: 1 }, encodeWav(new Float32Array(2000), 44100))).body.error, 'Gravação curta demais');
    assert.equal((await voicePost({ id: '../x', last: 1 }, recording())).body.ok, false);
    assert.equal((await voicePost({ id: 'v7', last: 1, fmt: 'ulaw', rate: 100 }, compact(1))).body.error, 'Taxa de amostragem inválida');
    assert.equal((await voicePost({ id: 'v6', last: 1, t: 'errado' }, recording())).status, 401);
  });

  await test('voz: leitura de WAV, redução de taxa e limpeza do texto', async () => {
    const stereo8 = Buffer.concat([encodeWav(new Float32Array(0), 8000).subarray(0, 44), Buffer.from([255, 255, 0, 0, 128, 128])]);
    stereo8.writeUInt16LE(2, 22); stereo8.writeUInt16LE(8, 34); stereo8.writeUInt32LE(6, 40);
    const parsed = parseWav(stereo8);
    assert.deepEqual([parsed.rate, [...parsed.samples].map((x) => Math.round(x * 100) / 100)], [8000, [0.99, -1, 0]]);
    assert.deepEqual([...resample(Float32Array.from([1, 1, 0, 0, 1, 1, 0, 0]), 32000)], [1, 0, 1, 0]);
    assert.equal(resample(new Float32Array(44100), 44100).length, 16000);
    assert.deepEqual([...resample(Float32Array.from([0, 1, 0, 1]), 8000, 16000)], [0, 0.5, 1, 0.5, 0, 0.5, 1, 1]);
    assert.deepEqual([...decodeUlaw(Buffer.from([0xff, 0x7f, 0x80, 0xce]))].map((x) => Math.round(x * 32768) + 0), [0, 0, 32124, 988]);
    assert.equal(cleanTranscript(' [BLANK_AUDIO]\n (música)  Olá,\n mundo. '), 'Olá, mundo.');
  });

  // ---- idiomas: o app diz o idioma em cada pedido (lang=); sem ele vale o português do app antigo
  await test('idiomas: lista, recusas e respostas prontas saem no idioma pedido', async () => {
    const en = (await pd('/pd/sessions', { lang: 'en' })).body;
    assert.deepEqual(en.replies, ['Continue', 'Yes, go ahead', 'No, stop here', 'Summarize what you did', 'Run the tests']);
    assert.ok(en.sessions.every((x) => x.age === 'now' || / ago$/.test(x.age)), JSON.stringify(en.sessions.map((x) => x.age)));
    const pt = (await pd('/pd/sessions', { lang: 'pt', ascii: 1 })).body;
    assert.equal(pt.replies[2], 'Nao, pare por aqui');
    assert.ok(pt.sessions.every((x) => x.age === 'agora' || /^ha /.test(x.age)));
    const old = (await pd('/pd/sessions', {})).body;      // app de antes dos idiomas: ele mesmo escreve o "há"
    assert.equal(old.replies[1], 'Sim, pode seguir');
    assert.ok(old.sessions.every((x) => x.age === 'agora' || /^\d+(min|h|d)$/.test(x.age)));

    assert.equal((await pd('/pd/send', { s: 'nao-existe', r: 0, lang: 'en' })).body.error, 'Conversation not found');
    assert.equal((await pd('/pd/send', { s: 'nao-existe', r: 0, lang: 'pt' })).body.error, 'Conversa não encontrada');
    assert.equal((await pd('/pd/send', { s: SID_A, q: ' ', lang: 'en' })).body.error, 'Empty message');
    assert.equal((await pd('/pd/msg', { s: 'nao-existe', lang: 'en' })).body.error, 'Conversation not found');
  });

  await test('idiomas: resposta pronta em inglês é a que vai para o Claude', async () => {
    const before = fs.readFileSync(CALLS, 'utf8');
    assert.equal((await pd('/pd/send', { s: SID_A, r: 4, lang: 'en' })).body.ok, true);
    let calls = before;
    for (let i = 0; i < 40 && calls === before; i++) { await sleep(50); calls = fs.readFileSync(CALLS, 'utf8'); }
    assert.ok(calls.slice(before.length).includes('Run the tests'), calls.slice(before.length));
    for (let i = 0; i < 40 && (await pd('/pd/sessions', {})).body.sessions.some((x) => x.busy); i++) await sleep(50);
  });

  await test('idiomas: a voz transcreve no idioma do app e os erros acompanham', async () => {
    const done = await voicePost({ id: 'v-en', off: 0, last: 1, fmt: 'ulaw', rate: 11025, lang: 'en' }, compact(1.5));
    assert.equal(done.body.ok, true);
    assert.match(fs.readFileSync(WHISPER_ARGS, 'utf8'), /-l en -nt -np --prompt Message for a coding assistant/);
    const quiet = await voicePost({ id: 'v-en2', off: 0, last: 1, fmt: 'ulaw', rate: 11025, lang: 'en' }, Buffer.alloc(11025, 0xff));
    assert.equal(quiet.body.error, 'I heard nothing. Speak closer to the Playdate.');
    assert.equal((await voicePost({ id: 'v-en3', off: 0, last: 1, fmt: 'ulaw', rate: 11025, lang: 'en' }, Buffer.alloc(100, 0xff))).body.error, 'Recording too short');
    assert.equal((await voicePost({ id: 'v-en4', off: 500, last: 0, lang: 'en' }, Buffer.alloc(100))).body.error, 'Audio chunk out of order');
  });

  await test('idiomas: permissão negada em inglês leva o motivo em inglês ao Claude', async () => {
    await poll();
    const asked = hook(permission({ tool_input: { command: 'make deploy' } }));
    let item;
    for (let i = 0; i < 30 && !item; i++) { item = (await poll({ lang: 'en' })).pending; if (!item) await sleep(50); }
    await pd('/pd/answer', { id: item.id, step: 0, d: 'deny', lang: 'en' });
    assert.equal((await asked).hookSpecificOutput.decision.message, 'Denied by the user on the Playdate.');
  });

  // ---- scripts do plugin (plugin/scripts), com a pasta de dados do teste
  const script = (name, args, input = '') => spawnSync('sh', [path.join(ROOT, 'plugin', 'scripts', name), ...args],
    { input, encoding: 'utf8', env: { ...process.env, PLAYDATE_CLAUDE_HOME: DATA } });

  await test('plugin: a ponte grava porta e processo na pasta de dados', async () => {
    assert.equal(fs.readFileSync(path.join(DATA, 'port'), 'utf8').trim(), String(PORT));
    assert.equal(fs.readFileSync(path.join(DATA, 'pid'), 'utf8').trim(), String(server.pid));
  });

  await test('plugin: hook.sh repassa o evento e devolve a decisão', async () => {
    await poll();   // Playdate presente
    script('hook.sh', ['5'], JSON.stringify({ ...base, hook_event_name: 'Stop', last_assistant_message: 'Veio pelo script do plugin' }));
    assert.equal((await lastEvent()).text, 'Veio pelo script do plugin');

    const asked = new Promise((resolve) => {
      const child = spawn('sh', [path.join(ROOT, 'plugin', 'scripts', 'hook.sh'), '5'], { env: { ...process.env, PLAYDATE_CLAUDE_HOME: DATA }, stdio: ['pipe', 'pipe', 'ignore'] });
      let out = '';
      child.stdout.on('data', (d) => { out += d; });
      child.on('close', () => resolve(out));
      child.stdin.end(JSON.stringify(permission({ tool_input: { command: 'ls plugin' } })));
    });
    let pending;
    for (let i = 0; i < 30 && !pending; i++) { pending = (await poll()).pending; if (!pending) await sleep(50); }
    assert.ok(pending, 'o pedido não chegou ao Playdate');
    await pd('/pd/answer', { id: pending.id, step: 0, d: 'allow' });
    assert.equal(JSON.parse(await asked).hookSpecificOutput.decision.behavior, 'allow');
  });

  await test('plugin: hook.sh não atrapalha com a ponte desligada', async () => {
    const off = path.join(TMP, 'desligada');
    fs.mkdirSync(off);
    fs.writeFileSync(path.join(off, 'port'), '9\n');
    const r = spawnSync('sh', [path.join(ROOT, 'plugin', 'scripts', 'hook.sh'), '2'], { input: '{}', encoding: 'utf8', env: { ...process.env, PLAYDATE_CLAUDE_HOME: off } });
    assert.equal(r.status, 0);
    assert.equal(r.stdout, '');
  });

  await test('plugin: bridge.sh informa o estado e não sobe uma segunda ponte', async () => {
    await poll();
    const status = script('bridge.sh', ['status']);
    assert.equal(status.status, 0);
    assert.match(status.stdout, new RegExp(`porta ${PORT}; Playdate conectado`));
    assert.equal(script('bridge.sh', ['auto']).status, 0);
    assert.match(script('bridge.sh', ['start']).stdout, /Ponte no ar/);
    assert.equal(fs.readFileSync(path.join(DATA, 'pid'), 'utf8').trim(), String(server.pid));
  });

  // Pareamento: o app chega sem token e o troca por um código pedido neste computador.
  const pairWith = async (code, extra = {}) => (await fetch(`${BASE}/pd/pair?${new URLSearchParams({ code, ...extra })}`)).json();
  const openPairing = async () => (await fetch(`${BASE}/pair`, { method: 'POST' })).json();

  await test('pareamento: o código pedido no computador vale uma vez e entrega o token', async () => {
    const closed = await pairWith('000000');
    assert.equal(closed.ok, false);
    assert.match(closed.error, /Pareamento fechado/);
    assert.match((await pairWith('000000', { lang: 'en', ascii: 1 })).error, /Pairing is closed/);

    const opened = await openPairing();
    assert.equal(opened.ok, true);
    assert.equal(opened.host, '127.0.0.1');
    assert.equal(opened.port, PORT);
    assert.equal(opened.minutes, 5);
    assert.equal(opened.usb, false);
    assert.match(opened.code, /^\d{6}$/);
    const wrong = opened.code === '123456' ? '654321' : '123456';
    assert.deepEqual(await pairWith(wrong), { ok: false, error: 'Código errado' });
    assert.deepEqual(await pairWith(wrong, { lang: 'en' }), { ok: false, error: 'Wrong code' });
    assert.deepEqual(await pairWith(opened.code), { ok: true, token });
    assert.equal((await pairWith(opened.code)).ok, false, 'o código não vale duas vezes');
    assert.match(logs, /Playdate pareado/);
    assert.ok(!logs.includes(opened.code), 'o código não vai para o registro');
  });

  await test('pareamento: códigos errados demais fecham a janela; um pedido novo troca o código', async () => {
    const first = await openPairing();
    const wrong = first.code === '123456' ? '654321' : '123456';
    for (let i = 0; i < 4; i++) assert.equal((await pairWith(wrong)).error, 'Código errado');
    assert.match((await pairWith(wrong)).error, /Código errado demais/);
    assert.match((await pairWith(first.code)).error, /Pareamento fechado/);

    const second = await openPairing();
    const third = await openPairing();
    if (second.code !== third.code) assert.equal((await pairWith(second.code)).ok, false, 'só o último código vale');
    assert.equal((await pairWith(third.code)).token, token);
  });

  await test('plugin: bridge.sh pair mostra endereço, porta e código que funcionam', async () => {
    const out = script('bridge.sh', ['pair']);
    assert.equal(out.status, 0);
    assert.match(out.stdout, /endereço: 127\.0\.0\.1\n/);
    assert.match(out.stdout, new RegExp(`porta:    ${PORT}\\n`));
    assert.match(out.stdout, /Pareamento aberto por 5 minutos/);
    const code = out.stdout.match(/código:   (\d{6})\n/)[1];
    assert.equal((await pairWith(code)).token, token);
    assert.ok(!out.stdout.includes(token));
  });

  await test('--read-only: lista e lê, mas não envia', async () => {
    const port = PORT + 1;
    const ro = spawn(process.execPath, [SERVER, '--data', DATA, '--usb', 'off', '--port', String(port), '--host', '127.0.0.1',
      '--projects', PROJECTS, '--claude', FAKE_CLAUDE, '--read-only'], { cwd: ROOT, stdio: ['ignore', 'pipe', 'inherit'] });
    try {
      let out = '';
      ro.stdout.on('data', (d) => { out += d; });
      for (let i = 0; i < 50 && !out.includes('Aguardando'); i++) await sleep(100);
      const get = async (pathname, params) => (await fetch(`http://127.0.0.1:${port}${pathname}?${new URLSearchParams({ t: token, ...params })}`)).json();
      const calls = fs.readFileSync(CALLS, 'utf8');
      assert.equal((await get('/pd/sessions', {})).canSend, false);
      assert.equal((await get('/pd/sessions', {})).canVoice, false);
      assert.equal((await get('/pd/msg', { s: SID_A })).ok, true);
      assert.equal((await get('/pd/send', { s: SID_A, r: 0 })).ok, false);
      await sleep(300);
      assert.equal(fs.readFileSync(CALLS, 'utf8'), calls);
    } finally {
      ro.kill();
    }
  });
} finally {
  server.kill();
  fs.rmSync(TMP, { recursive: true, force: true });
}

console.log(failed ? `\n${failed} teste(s) falharam` : '\nTudo certo.');
process.exit(failed ? 1 : 0);
