// Voz: recebe do Playdate o áudio gravado (lei mu a 11 kHz, ou um WAV), converte para o formato
// do Whisper (16 kHz, mono, 16 bits) e transcreve com o whisper.cpp instalado no computador.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';

const TARGET_RATE = 16000;
const MAX_BYTES = 8 * 1024 * 1024;      // por gravação (o Playdate grava ~88 KB por segundo)
const UPLOAD_TTL_MS = 2 * 60 * 1000;    // envio abandonado no meio é descartado
const TRANSCRIBE_LIMIT_MS = 120 * 1000;
// Volume médio abaixo disto (de 0 a 1) é tratado como silêncio e nem vai para o Whisper. O ruído de fundo
// do microfone do Playdate ficou em 0,16% numa sala quieta; fala perto do aparelho fica bem acima.
const SILENCE_RMS = 0.0025;

// Maior valor (pico) e volume médio (RMS) das amostras, de 0 a 1.
export function levels(samples) {
  let peak = 0;
  let sum = 0;
  for (let i = 0; i < samples.length; i++) {
    const a = Math.abs(samples[i]);
    if (a > peak) peak = a;
    sum += a * a;
  }
  return { peak, rms: samples.length ? Math.sqrt(sum / samples.length) : 0 };
}

// Lê um WAV PCM (8 ou 16 bits, mono ou estéreo) e devolve amostras mono em ponto flutuante.
export function parseWav(buf) {
  if (buf.length < 12 || buf.toString('latin1', 0, 4) !== 'RIFF' || buf.toString('latin1', 8, 12) !== 'WAVE') {
    throw new Error('o áudio recebido não é um WAV');
  }
  let fmt = null;
  let data = null;
  for (let pos = 12; pos + 8 <= buf.length;) {
    const id = buf.toString('latin1', pos, pos + 4);
    const size = buf.readUInt32LE(pos + 4);
    const start = pos + 8;
    if (id === 'fmt ' && start + 16 <= buf.length) {
      fmt = { format: buf.readUInt16LE(start), channels: buf.readUInt16LE(start + 2), rate: buf.readUInt32LE(start + 4), bits: buf.readUInt16LE(start + 14) };
    } else if (id === 'data') {
      data = buf.subarray(start, Math.min(buf.length, start + size));   // tolera cabeçalho com tamanho maior que o enviado
      break;
    }
    pos = start + size + (size % 2);
  }
  if (!fmt || !data) throw new Error('WAV sem cabeçalho de formato ou sem dados');
  if (fmt.format !== 1 || (fmt.bits !== 8 && fmt.bits !== 16) || fmt.channels < 1 || fmt.channels > 2 || !fmt.rate) {
    throw new Error(`formato de WAV não suportado (código ${fmt.format}, ${fmt.bits} bits, ${fmt.channels} canais)`);
  }
  const step = (fmt.bits / 8) * fmt.channels;
  const frames = Math.floor(data.length / step);
  const samples = new Float32Array(frames);
  for (let i = 0; i < frames; i++) {
    let sum = 0;
    for (let c = 0; c < fmt.channels; c++) {
      sum += fmt.bits === 16 ? data.readInt16LE(i * step + c * 2) / 32768 : (data[i * step + c] - 128) / 128;
    }
    samples[i] = sum / fmt.channels;
  }
  return { rate: fmt.rate, samples };
}

// Lei mu (G.711), o formato compacto que o Playdate envia: cada byte vira uma amostra.
export function decodeUlaw(buf) {
  const samples = new Float32Array(buf.length);
  for (let i = 0; i < buf.length; i++) {
    const u = ~buf[i] & 0xff;
    const value = ((((u & 0x0f) << 3) + 0x84) << ((u >> 4) & 7)) - 0x84;
    samples[i] = (u & 0x80 ? -value : value) / 32768;
  }
  return samples;
}

// Muda a taxa de amostragem: para baixo, tira a média de cada trecho; para cima, interpola.
// Filtros simples, suficientes para fala.
export function resample(samples, from, to = TARGET_RATE) {
  if (from === to) return samples;
  if (from < to) {
    if (from < 8000) throw new Error(`taxa de amostragem baixa demais (${from} Hz)`);
    const up = new Float32Array(Math.floor(samples.length * to / from));
    for (let i = 0; i < up.length; i++) {
      const x = i * from / to;
      const a = Math.floor(x);
      const b = Math.min(samples.length - 1, a + 1);
      up[i] = samples[a] + (samples[b] - samples[a]) * (x - a);
    }
    return up;
  }
  const ratio = from / to;
  const out = new Float32Array(Math.floor(samples.length / ratio));
  for (let i = 0; i < out.length; i++) {
    const a = Math.floor(i * ratio);
    const b = Math.max(a + 1, Math.min(samples.length, Math.floor((i + 1) * ratio)));
    let sum = 0;
    for (let j = a; j < b; j++) sum += samples[j];
    out[i] = sum / (b - a);
  }
  return out;
}

// O microfone do Playdate grava baixo: leva o pico para perto do máximo, sem exagerar no ruído.
export function normalize(samples) {
  let peak = 0;
  for (let i = 0; i < samples.length; i++) peak = Math.max(peak, Math.abs(samples[i]));
  if (peak < 0.001) return samples;
  const gain = Math.min(0.9 / peak, 20);
  if (gain <= 1) return samples;
  const out = new Float32Array(samples.length);
  for (let i = 0; i < samples.length; i++) out[i] = samples[i] * gain;
  return out;
}

export function encodeWav(samples, rate = TARGET_RATE) {
  const buf = Buffer.alloc(44 + samples.length * 2);
  buf.write('RIFF', 0, 'latin1');
  buf.writeUInt32LE(36 + samples.length * 2, 4);
  buf.write('WAVEfmt ', 8, 'latin1');
  buf.writeUInt32LE(16, 16);
  buf.writeUInt16LE(1, 20);
  buf.writeUInt16LE(1, 22);
  buf.writeUInt32LE(rate, 24);
  buf.writeUInt32LE(rate * 2, 28);
  buf.writeUInt16LE(2, 32);
  buf.writeUInt16LE(16, 34);
  buf.write('data', 36, 'latin1');
  buf.writeUInt32LE(samples.length * 2, 40);
  for (let i = 0; i < samples.length; i++) {
    buf.writeInt16LE(Math.round(Math.max(-1, Math.min(1, samples[i])) * 32767), 44 + i * 2);
  }
  return buf;
}

// O Whisper marca trechos sem fala com textos entre colchetes ou parênteses; isso não é o que foi dito.
export function cleanTranscript(text) {
  return String(text)
    .replace(/\[[^\]\n]*\]|\([^)\n]*\)/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

// Caminho completo de um programa: procura no PATH e nas pastas de instalação mais comuns.
export function findCommand(name) {
  if (name.includes('/')) return fs.existsSync(name) ? name : null;
  const dirs = [...(process.env.PATH || '').split(path.delimiter), '/opt/homebrew/bin', '/usr/local/bin', path.join(os.homedir(), '.local', 'bin')];
  for (const dir of dirs) {
    if (dir && fs.existsSync(path.join(dir, name))) return path.join(dir, name);
  }
  return null;
}

export class Voice {
  constructor({ command = 'whisper-cli', model, language = 'pt', prompt = '' }) {
    this.command = findCommand(command);
    this.model = model;
    this.language = language;
    this.prompt = prompt;
    this.uploads = new Map();   // id -> { data, at }
    this.texts = new Map();     // id -> transcrição original (com acentos), para enviar ao Claude
    this.busy = false;
    this.keep = false;          // para diagnóstico: não apaga o áudio depois de transcrever
  }

  // Motivo de a voz não estar disponível, ou null se estiver.
  problem() {
    if (!this.command) return 'whisper.cpp não instalado (brew install whisper-cpp)';
    if (!this.model || !fs.existsSync(this.model)) return 'modelo do Whisper não encontrado';
    return null;
  }

  // Junta um pedaço do áudio, que começa no byte `offset` da gravação (repetir um pedaço substitui o anterior).
  // Devolve quantos bytes desta gravação já chegaram.
  add(id, chunk, offset) {
    const now = Date.now();
    for (const [key, up] of this.uploads) if (now - up.at > UPLOAD_TTL_MS) this.uploads.delete(key);
    let up = this.uploads.get(id);
    if (!up) { up = { data: Buffer.alloc(0), at: now }; this.uploads.set(id, up); }
    if (!Number.isInteger(offset) || offset < 0 || offset > up.data.length) { this.uploads.delete(id); throw new Error('pedaço de áudio fora de ordem'); }
    if (offset + chunk.length > MAX_BYTES) { this.uploads.delete(id); throw new Error('gravação grande demais'); }
    up.data = Buffer.concat([up.data.subarray(0, offset), chunk]);
    up.at = now;
    return up.data.length;
  }

  discard(id) {
    this.uploads.delete(id);
  }

  // Transcreve a gravação completa. `format` é 'ulaw' (com `rate`) ou 'wav'; `seconds`, se informado,
  // corta o que passar dessa duração.
  // `language` e `prompt` valem só para esta gravação (o padrão é o que foi dado ao criar).
  async finish(id, { format = 'wav', rate = 0, seconds = 0, language, prompt } = {}) {
    const up = this.uploads.get(id);
    this.uploads.delete(id);
    if (!up) throw new Error('gravação não encontrada');
    const problem = this.problem();
    if (problem) throw new Error(problem);
    if (this.busy) throw new Error('ainda transcrevendo a gravação anterior');

    if (format === 'ulaw' && !(rate >= 8000 && rate <= 48000)) throw new Error('taxa de amostragem inválida');
    const wav = format === 'ulaw' ? { rate, samples: decodeUlaw(up.data) } : parseWav(up.data);
    let samples = wav.samples;
    if (seconds > 0 && samples.length > seconds * wav.rate) samples = samples.subarray(0, Math.ceil(seconds * wav.rate));
    const duration = samples.length / wav.rate;
    if (duration < 0.3) throw new Error('gravação curta demais');
    const level = levels(samples);
    // Em silêncio o Whisper inventa frases; melhor avisar do que mostrar um texto que ninguém disse.
    if (level.rms < SILENCE_RMS) return { text: '', duration, took: 0, ...level, silent: true };

    const file = path.join(os.tmpdir(), `playdate-voz-${process.pid}-${Date.now()}.wav`);
    fs.writeFileSync(file, encodeWav(normalize(resample(samples, wav.rate))), { mode: 0o600 });
    this.busy = true;
    const started = Date.now();
    try {
      const text = cleanTranscript(await this.run(file, { language, prompt }));
      if (this.texts.size >= 20) this.texts.delete(this.texts.keys().next().value);
      this.texts.set(id, text);
      return { text, duration, took: (Date.now() - started) / 1000, ...level, file: this.keep ? file : undefined };
    } finally {
      this.busy = false;
      if (!this.keep) fs.rm(file, { force: true }, () => {});
    }
  }

  run(file, { language = this.language, prompt = this.prompt } = {}) {
    const args = ['-m', this.model, '-f', file, '-l', language, '-nt', '-np'];
    if (prompt) args.push('--prompt', prompt);
    return new Promise((resolve, reject) => {
      const child = spawn(this.command, args, { stdio: ['ignore', 'pipe', 'pipe'] });
      let out = '';
      let err = '';
      child.stdout.on('data', (d) => { out += d; });
      child.stderr.on('data', (d) => { if (err.length < 20000) err += d; });
      const timer = setTimeout(() => child.kill(), TRANSCRIBE_LIMIT_MS);
      child.on('error', (e) => { clearTimeout(timer); reject(new Error(`não consegui rodar o whisper.cpp (${e.message})`)); });
      child.on('close', (code) => {
        clearTimeout(timer);
        if (code === 0) resolve(out);
        else reject(new Error(`o whisper.cpp falhou: ${err.trim().split('\n').slice(-2).join(' ') || `código ${code}`}`));
      });
    });
  }

  // O texto original de uma transcrição já feita.
  text(id) {
    return this.texts.get(id) || '';
  }
}
