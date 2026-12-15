---
description: Mostra o estado da ponte do Playdate; aceita "start", "stop" ou "log"
argument-hint: "[start|stop|log]"
allowed-tools: Bash(sh:*)
---

Rode `sh "${CLAUDE_PLUGIN_ROOT}/scripts/bridge.sh" <ação>`, em que a ação é o argumento abaixo ou, sem argumento, `status`. Aceite só `status`, `start`, `stop` e `log`; para qualquer outro valor, diga quais são as ações aceitas e não rode nada.

Argumento: $ARGUMENTS

Diga o resultado em uma ou duas frases. Se a ponte estiver fora do ar, diga que `start` a inicia. Não mostre o conteúdo de `config.json` nem o token.
