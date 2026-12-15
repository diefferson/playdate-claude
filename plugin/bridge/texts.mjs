// Textos que a ponte manda ao Playdate (e ao Claude, quando nega algo), nos idiomas do app.
// A chave é o texto em português; {0}, {1}... são preenchidos por quem chama.

const EN = {
  'agora': 'now',
  'há {0}': '{0} ago',
  'Sem título': 'Untitled',
  'Pergunta': 'Question',
  'Sair do modo de plano': 'Exit plan mode',
  'Conversa não encontrada': 'Conversation not found',
  'Envio desligado na ponte': 'Sending is off on the bridge',
  'Mensagem vazia': 'Empty message',
  'O Claude ainda está respondendo nesta conversa': 'Claude is still replying in this conversation',
  'A pasta desta conversa não existe mais': "This conversation's folder no longer exists",
  'O Claude não respondeu: {0}': 'Claude did not reply: {0}',
  'não consegui rodar "{0}" ({1})': 'could not run "{0}" ({1})',
  'código {0}': 'exit code {0}',
  'Erro na ponte': 'Bridge error',
  'decisão inválida': 'invalid decision',
  'seleção inválida': 'invalid selection',
  'Decidido no Playdate': 'Decided on the Playdate',
  'Negado pelo usuário no Playdate.': 'Denied by the user on the Playdate.',
  // pareamento
  'Pareamento fechado: peça um código novo no computador': 'Pairing is closed: ask for a new code on your computer',
  'Código errado': 'Wrong code',
  'Código errado demais: peça um código novo no computador': 'Too many wrong codes: ask for a new code on your computer',
  // voz
  'Gravação sem identificação': 'Recording has no id',
  'Voz indisponível: {0}': 'Voice unavailable: {0}',
  'Não ouvi nada. Fale mais perto do Playdate.': 'I heard nothing. Speak closer to the Playdate.',
  'Não entendi nada na gravação': 'Could not make out any speech',
  'Pedaço de áudio grande demais': 'Audio chunk too large',
  'whisper.cpp não instalado (brew install whisper-cpp)': 'whisper.cpp is not installed (brew install whisper-cpp)',
  'modelo do Whisper não encontrado': 'Whisper model not found',
  'pedaço de áudio fora de ordem': 'audio chunk out of order',
  'gravação grande demais': 'recording too large',
  'gravação não encontrada': 'recording not found',
  'ainda transcrevendo a gravação anterior': 'still transcribing the previous recording',
  'taxa de amostragem inválida': 'invalid sample rate',
  'gravação curta demais': 'recording too short',
  'o áudio recebido não é um WAV': 'the audio received is not a WAV file',
};

export const LANGS = ['pt', 'en'];

// Idioma de um pedido do Playdate. Sem o parâmetro é o app de antes dos idiomas, que era em português.
export function langOf(value) {
  return value === 'en' ? 'en' : 'pt';
}

// O texto no idioma pedido; um texto sem tradução sai em português.
export function tr(lang, text, ...values) {
  const base = lang === 'en' ? (EN[text] ?? text) : text;
  return base.replace(/\{(\d)\}/g, (_, n) => String(values[Number(n)] ?? ''));
}

// Respostas prontas do menu "Responder" (a chave "replies" do config.json troca as dos dois idiomas).
export const DEFAULT_REPLIES = {
  pt: ['Continue', 'Sim, pode seguir', 'Não, pare por aqui', 'Resuma o que você fez', 'Rode os testes'],
  en: ['Continue', 'Yes, go ahead', 'No, stop here', 'Summarize what you did', 'Run the tests'],
};

// Dica de vocabulário para o Whisper: sem ela ele escreve "comite" em vez de "commit", por exemplo.
export const VOICE_PROMPTS = {
  pt: 'Mensagem para um assistente de programação. Termos comuns: commit, push, pull request, branch, merge, deploy, bug, endpoint.',
  en: 'Message for a coding assistant. Common terms: commit, push, pull request, branch, merge, deploy, bug, endpoint.',
};
