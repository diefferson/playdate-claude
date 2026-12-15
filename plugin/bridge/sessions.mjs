// Índice das conversas salvas do Claude Code (~/.claude/projects/<projeto>/<sessão>.jsonl).
// Lê só o que interessa ao Playdate: título, pasta e o texto das mensagens.
// Os arquivos só crescem, então cada releitura continua de onde a anterior parou.

import fs from 'node:fs';
import path from 'node:path';

const KEEP_MESSAGES = 400;   // por conversa, as mais recentes
const KEEP_CHARS = 6000;     // por mensagem
const NEWLINE = 10;

// Só vale a pena interpretar as linhas destes tipos (algumas outras têm vários MB).
const MARKERS = ['"type":"user"', '"type":"assistant"', '"type":"custom-title"', '"type":"relocated"']
  .map((m) => Buffer.from(m));

const NOT_TYPED = /^<(command-name|command-message|command-args|local-command-|bash-input|bash-stdout|bash-stderr|task-notification|user-prompt-submit-hook)/;

function cleanUserText(text) {
  const s = String(text).replace(/<system-reminder>[\s\S]*?<\/system-reminder>/g, '').trim();
  if (!s || NOT_TYPED.test(s) || s.startsWith('[Request interrupted')) return '';
  return s;
}

function textBlocks(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content.filter((b) => b && b.type === 'text' && typeof b.text === 'string').map((b) => b.text).join('\n\n');
}

// O Claude Code guarda cada conversa numa pasta cujo nome é o caminho do projeto com "-" no lugar
// de tudo que não é letra ou número. Para retomar a conversa é preciso estar nesse mesmo caminho.
const encodeCwd = (cwd) => String(cwd).replace(/[^a-zA-Z0-9]/g, '-');

function newEntry(file) {
  return {
    id: file.id, path: file.path, dir: file.dir, mtime: file.mtime,
    offset: 0, ready: false, chain: Promise.resolve(),
    title: '', firstPrompt: '', cwd: '', cwdMatches: false, messages: [], dropped: 0,
  };
}

function push(entry, kind, text) {
  const t = text.length > KEEP_CHARS ? text.slice(0, KEEP_CHARS) + '\n[...]' : text;
  entry.messages.push({ kind, text: t });
  if (entry.messages.length > KEEP_MESSAGES) { entry.messages.shift(); entry.dropped++; }
}

function noteCwd(entry, cwd) {
  if (typeof cwd !== 'string' || !cwd || entry.cwdMatches) return;
  entry.cwd = cwd;
  entry.cwdMatches = encodeCwd(cwd) === entry.dir;
}

function applyRecord(entry, d) {
  switch (d.type) {
    case 'custom-title':
      if (typeof d.customTitle === 'string' && d.customTitle.trim()) entry.title = d.customTitle.trim();
      break;
    case 'relocated':
      noteCwd(entry, d.relocatedCwd);
      break;
    case 'user': {
      noteCwd(entry, d.cwd);
      if (d.isMeta || d.isSidechain || d.isCompactSummary || d.isVisibleInTranscriptOnly) break;
      const text = cleanUserText(textBlocks(d.message && d.message.content));
      if (!text) break;
      if (!entry.firstPrompt) entry.firstPrompt = text;
      push(entry, 'user', text);
      break;
    }
    case 'assistant': {
      noteCwd(entry, d.cwd);
      if (d.isSidechain || d.isApiErrorMessage) break;
      const text = textBlocks(d.message && d.message.content).trim();
      if (text) push(entry, 'claude', text);
      break;
    }
    default:
  }
}

function applyLine(entry, line) {
  if (!MARKERS.some((m) => line.includes(m))) return;
  let d;
  try { d = JSON.parse(line.toString('utf8')); } catch { return; }
  if (d && typeof d === 'object') applyRecord(entry, d);
}

async function readNew(entry) {
  let stat;
  try { stat = fs.statSync(entry.path); } catch { return; }
  entry.mtime = stat.mtimeMs;
  if (stat.size < entry.offset) Object.assign(entry, newEntry(entry), { chain: entry.chain });  // arquivo trocado
  if (stat.size > entry.offset) {
    const stream = fs.createReadStream(entry.path, { start: entry.offset, end: stat.size - 1, highWaterMark: 1 << 20 });
    let rest = Buffer.alloc(0);
    let pos = entry.offset;
    for await (const chunk of stream) {
      const buf = rest.length ? Buffer.concat([rest, chunk]) : chunk;
      let start = 0;
      for (let nl = buf.indexOf(NEWLINE, start); nl !== -1; nl = buf.indexOf(NEWLINE, start)) {
        applyLine(entry, buf.subarray(start, nl));
        pos += nl + 1 - start;
        start = nl + 1;
      }
      rest = buf.subarray(start);
    }
    entry.offset = pos;   // uma última linha ainda sem quebra fica para a próxima leitura
  }
  entry.ready = true;
}

export class SessionIndex {
  constructor(root, limit = 40) {
    this.root = root;
    this.limit = limit;
    this.entries = new Map();
    this.sweeping = false;
  }

  // As conversas mais recentes no disco (só arquivos direto na pasta do projeto; subpastas são de subagentes).
  recentFiles() {
    const files = [];
    let dirs = [];
    try { dirs = fs.readdirSync(this.root, { withFileTypes: true }); } catch { return files; }
    for (const dir of dirs) {
      if (!dir.isDirectory()) continue;
      let names = [];
      try { names = fs.readdirSync(path.join(this.root, dir.name)); } catch { continue; }
      for (const name of names) {
        if (!name.endsWith('.jsonl')) continue;
        const full = path.join(this.root, dir.name, name);
        try { files.push({ id: name.slice(0, -6), path: full, dir: dir.name, mtime: fs.statSync(full).mtimeMs }); } catch { /* sumiu */ }
      }
    }
    return files.sort((a, b) => b.mtime - a.mtime).slice(0, this.limit);
  }

  refresh(entry) {
    entry.chain = entry.chain.then(() => readNew(entry)).catch(() => {});
    return entry.chain;
  }

  // Atualiza a lista e lê em segundo plano, uma de cada vez, as conversas que ainda não foram lidas.
  scan() {
    const files = this.recentFiles();
    const seen = new Set();
    for (const file of files) {
      seen.add(file.id);
      const entry = this.entries.get(file.id);
      if (entry) entry.mtime = file.mtime; else this.entries.set(file.id, newEntry(file));
    }
    for (const id of [...this.entries.keys()]) if (!seen.has(id)) this.entries.delete(id);
    if (!this.sweeping) {
      this.sweeping = true;
      (async () => {
        for (const entry of [...this.entries.values()]) if (!entry.ready) await this.refresh(entry);
      })().finally(() => { this.sweeping = false; });
    }
  }

  list() {
    this.scan();
    const all = [...this.entries.values()].sort((a, b) => b.mtime - a.mtime);
    return {
      indexing: all.some((e) => !e.ready),
      sessions: all.filter((e) => e.ready && e.messages.length > 0),
    };
  }

  async open(id) {
    if (!this.entries.has(id)) this.scan();
    const entry = this.entries.get(id);
    if (!entry) return null;
    await this.refresh(entry);
    return entry;
  }
}
