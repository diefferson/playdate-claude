# Claude Remote para Playdate

Acompanhe as mensagens do Claude Code, responda permissões e perguntas, e abra e continue conversas antigas pelo Playdate, por Wi-Fi. O app tem português e inglês.

Projeto não oficial, sem vínculo com a Anthropic nem com a Panic. Testado só em macOS.

```
Claude Code --plugin (hooks)--> ponte no computador <--Wi-Fi-- app no Playdate
```

- `plugin/`: o plugin do Claude Code. Traz os hooks (`hooks/hooks.json`), os scripts que sobem a ponte e repassam os avisos (`scripts/`) e a ponte (`bridge/`). Só precisa de Node 18+.
  - `bridge/server.mjs`: a ponte. Recebe os hooks do Claude Code e atende o Playdate.
  - `bridge/sessions.mjs`: lê as conversas salvas do Claude Code em `~/.claude/projects`.
  - `bridge/voice.mjs`: recebe o áudio gravado no Playdate e transcreve com o whisper.cpp.
  - `bridge/texts.mjs`: os textos que a ponte manda ao Playdate, em português e inglês.
- `.claude-plugin/marketplace.json`: faz desta pasta um marketplace de plugins, para instalar a partir dela ou de um repositório no GitHub.
- `playdate/Source/`: o app (Lua); `strings.lua` tem os textos em inglês.
- `tools/simulador.mjs`: faz o papel do Playdate no terminal, para testar sem o aparelho.
- `tools/install-hooks.mjs`: o caminho manual, sem plugin: liga e desliga os hooks direto no `settings.json` (`hooks.example.json` mostra o que ele grava).

A ponte guarda o que é seu em `~/.playdate-claude`: `config.json` (porta e token), o modelo de voz em `models/` e o registro em `bridge.log`. Outra pasta: variável `PLAYDATE_CLAUDE_HOME`.

## 1. Instalar o plugin

```bash
claude plugin marketplace add diefferson/playdate-claude
```

```bash
claude plugin install playdate-remote@playdate-claude
```

Com uma cópia local do repositório, o primeiro comando recebe o caminho da pasta, que precisa começar com `./` (por exemplo `./playdate-claude`; só `.` é recusado). Vale para sessões abertas depois, no terminal e no aplicativo.

O plugin faz duas coisas:

- quando uma sessão começa, sobe a ponte em segundo plano se ela ainda não estiver rodando (ela continua depois que a sessão fecha);
- repassa à ponte as suas mensagens, o fim de cada turno, os avisos e os pedidos de permissão. Com a ponte desligada isso falha em silêncio e o Claude segue normalmente.

Dentro do Claude Code, `/playdate-remote:ponte` mostra o estado da ponte; com `start`, `stop` ou `log` ele a inicia, encerra ou mostra o registro. Fora dele, o mesmo com `sh plugin/scripts/bridge.sh status`. Para o plugin não subir a ponte sozinho, crie o arquivo `~/.playdate-claude/no-autostart`. Se o macOS perguntar se o Node pode receber conexões, permita.

Se você já tinha ligado os hooks pelo caminho manual, desligue-os, senão cada aviso chega duas vezes:

```bash
node tools/install-hooks.mjs --remove
```

Para testar o plugin numa sessão só, sem instalar: `claude --plugin-dir plugin`.

## 2. Rodar a ponte à mão (opcional)

```bash
node plugin/bridge/server.mjs
```

Serve para ver o registro ao vivo ou mudar opções: `--port 8765`, `--host <ip>` (se ela escolher a interface de rede errada), `--wait 300` (segundos que um pedido espera o Playdate), `--read-only` (o Playdate lê as conversas antigas mas não envia mensagens), `--sessions 40` (quantas conversas listar), `--claude <comando>` (o `claude` a usar para responder), `--data <pasta>` (outra pasta de dados). A porta também pode ser trocada em `config.json`.

Sem plugin, os hooks podem ser ligados com `node tools/install-hooks.mjs`, que acrescenta ao seu `~/.claude/settings.json` os quatro hooks de `hooks.example.json`, sem mexer nos que já existem, e guarda uma cópia em `settings.json.antes-do-playdate`.

Os hooks são do tipo `command` e chamam a ponte com `curl`. Hooks do tipo `http` não servem aqui: com o sandbox do Claude Code ligado, eles passam pelo proxy do sandbox, que recusa `127.0.0.1` com erro 403.

## 3. Testar sem o Playdate

Com a ponte rodando, em outro terminal:

```bash
node tools/simulador.mjs
```

As mensagens do Claude aparecem ali, e pedidos de permissão podem ser respondidos com `a` ou `b`.

## 4. Instalar no Playdate

Com o [Playdate SDK](https://play.date/dev/) instalado, o aparelho ligado por USB e desbloqueado, e o Playdate Simulator fechado:

```bash
./build.sh && ./install-usb.sh
```

O app é copiado para o aparelho e aberto. Na primeira vez, aceite no Playdate o pedido de acesso à rede.

Sem cabo: envie `build/ClaudeRemote.pdx.zip` em <https://play.date/account/sideload/> e baixe o app no aparelho (Configurações > Jogos).

O IP do computador e o token ficam gravados no app na compilação (`./build.sh` lê `~/.playdate-claude/config.json`): se o IP mudar, rode `./build.sh` e reinstale. Por isso o app ainda não pode ser distribuído pronto; falta um passo de pareamento que grave esses dados no aparelho.

## Controles

| Tela | Controles |
|---|---|
| Mensagens ao vivo | Manivela ou cima/baixo rolam; esquerda/direita trocam de mensagem; A volta à última; B abre as conversas |
| Conversas | Manivela ou cima/baixo escolhem; A abre; B volta |
| Conversa aberta | Manivela ou cima/baixo rolam; esquerda/direita trocam de mensagem; A responde; B volta |
| Responder | Cima/baixo escolhem uma resposta pronta, "Falar..." (voz) ou "Escrever..." (teclado do Playdate); A envia; B volta |
| Falar | Gravando: A para e transcreve, B cancela. Conferindo o texto: A envia, B descarta |
| Permissão | A permite, B nega |
| Pergunta | Cima/baixo escolhem, A confirma (ou marca, em múltipla escolha), B deixa para responder no computador |

No menu do sistema: "sem acentos" (ligado por padrão, porque a fonte do sistema do Playdate não tem letras acentuadas), "tela ligada" (desliga o bloqueio automático; gasta mais bateria) e "idioma".

## Idiomas

O app tem inglês e português, trocados no item "idioma" do menu do sistema; a escolha fica gravada no aparelho. O Playdate só informa inglês ou japonês como idioma do sistema, então o app não tem como segui-lo: ele nasce em inglês, ou no idioma da chave `"lang"` (`"pt"` ou `"en"`) de `~/.playdate-claude/config.json`, gravada no app na compilação.

O idioma vale para as telas, os avisos da ponte, as respostas prontas e a transcrição da voz. O app informa o idioma em cada pedido, e a ponte responde nele; o registro da ponte no computador é sempre em português.

Para acrescentar ou mudar textos: `playdate/Source/strings.lua` (app; a chave é o texto em português usado em `L("...")`) e `plugin/bridge/texts.mjs` (ponte). `lua test/app.test.lua` acusa texto do app sem tradução.

## Conversas antigas

A ponte lista as 40 conversas mais recentes do Claude Code neste computador, de todos os projetos, e mostra só o que você e o Claude escreveram (sem chamadas de ferramenta). Na última mensagem, direita busca o que chegou depois.

Responder roda `claude -p --resume <conversa> "<texto>"` na pasta da conversa, então:

- o `claude` da linha de comando precisa estar instalado e com login feito (`claude` e depois `/login`). Se falhar, o motivo aparece no Playdate como aviso;
- a resposta do Claude chega na tela de mensagens ao vivo;
- esse turno roda fora do aplicativo: uma conversa que estiver aberta no app do Claude não mostra a mensagem nova até ser reaberta, e é melhor não responder pelo Playdate a uma conversa em que o Claude esteja trabalhando naquele momento;
- uma resposta por vez em cada conversa, com limite de 30 minutos.

As respostas prontas podem ser trocadas em `~/.playdate-claude/config.json`, na chave `"replies"` (lista de até 8 textos, usada nos dois idiomas).

## Responder por voz

Em "Responder", escolha "Falar...": o Playdate grava pelo microfone (até 20 segundos), manda o áudio à ponte, e o texto transcrito volta para você conferir antes de enviar. Na primeira vez o Playdate pede acesso ao microfone. Fale perto do aparelho: a barra na tela mostra o volume, e uma gravação só com ruído de fundo volta como "Não ouvi nada".

O Wi-Fi do Playdate envia cerca de 30 KB por segundo, então o app compacta o áudio antes (11 kHz, 8 bits em lei mu: 11 KB por segundo de fala) e manda tudo num pedido só. Medido no aparelho, depois de parar a gravação: 4 segundos de áudio levam uns 5 segundos até o texto aparecer; 12 segundos levam uns 10.

A transcrição roda neste computador com o [whisper.cpp](https://github.com/ggml-org/whisper.cpp); o áudio não sai da sua rede. Para preparar:

```bash
brew install whisper-cpp
```

```bash
mkdir -p ~/.playdate-claude/models && curl -L -o ~/.playdate-claude/models/ggml-large-v3-turbo-q5_0.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
```

Ao ligar, a ponte diz se a voz está ativa. Sem o whisper.cpp ou sem o modelo, "Falar..." não aparece no Playdate.

Ajustes em `~/.playdate-claude/config.json`: `"voiceLang"` (por padrão a voz é transcrita no idioma do app; `"pt"` ou `"en"` fixa um, `"auto"` detecta), `"model"` (caminho de outro modelo, relativo à pasta de dados), `"whisper"` (outro executável) e `"voicePrompt"` (dica de vocabulário; a padrão, que existe nos dois idiomas, ensina termos como "commit" e "pull request"). Na linha de comando: `--whisper`, `--model`, `--lang`.

A primeira transcrição depois de ligar o computador demora mais (uns 8 segundos aqui); as seguintes levam cerca de 2 segundos. A ponte registra o volume de cada gravação (pico e média), o que ajuda a ajustar o limite de silêncio em `plugin/bridge/voice.mjs` (`SILENCE_RMS`).

## Segurança

Com as conversas antigas, quem tiver o token também lê o histórico das suas conversas e pode mandar instruções ao Claude nas pastas dos seus projetos. Para só leitura, ligue a ponte com `--read-only`.

Quem tiver o token pode aprovar permissões do Claude. Ele trafega em HTTP sem criptografia na rede local, então use só em redes de confiança. O token também fica em `~/.playdate-claude/config.json`, legível por qualquer programa que rode na sua conta. Para trocá-lo, apague esse arquivo, reinicie a ponte e recompile o app.

A ponte iniciada pelo plugin escuta na rede local enquanto o computador estiver ligado, mesmo sem sessão do Claude aberta. Para encerrá-la: `sh plugin/scripts/bridge.sh stop`.

## Testes

```bash
node test/bridge.test.mjs
```

```bash
lua test/app.test.lua
```

O segundo roda a lógica do app contra uma imitação do SDK.

Com o aparelho na USB, `test/device.py` captura a tela, simula botões e mostra o log do app:

```bash
python3 test/device.py shot tela.png
```

## Licença

[MIT](LICENSE).
