-- Teste da lógica do app do Playdate fora do aparelho: simula a API do SDK
-- (tela, botões, rede) e confere o que o app desenha e envia à ponte.
--
--   lua test/app.test.lua        (a partir da pasta do projeto)

local clock = 0
local pressed, held = {}, {}
local crank = 0
local drawn = {}          -- textos desenhados no último quadro
local requests = {}       -- caminhos pedidos à ponte
local bodies = {}         -- "corpos" das respostas simuladas
local conn = nil
local closed = 0
local saved = nil
local menuItems = {}
local menuOptions = nil    -- opções e valor inicial do item de idioma
local beeps = 0
local keyboardOpen = false
local posts = {}          -- corpos enviados por POST
local mic = { recording = nil, listening = false, allow = true, level = 0.25 }
local files = {}          -- arquivos gravados pelo app: nome -> conteúdo

local function fontMock()
    return {
        getHeight = function() return 18 end,
        getTextWidth = function(_, t) return utf8.len(t) * 8 end,
        drawText = function(_, t) drawn[#drawn + 1] = t end,
    }
end

local normalFont, boldFont = fontMock(), fontMock()
local noop = function() end

import = noop
-- O que o aparelho tem guardado: os ajustes e o pareamento com a ponte.
local stored = { ascii = false, awake = true, lang = "pt", host = "192.168.0.10", port = 8765, token = "tok" }
local target = nil        -- endereço da conexão aberta por último
json = { decode = function(key) return assert(bodies[key], "corpo desconhecido") end }

playdate = {
    kButtonA = "a", kButtonB = "b", kButtonUp = "up", kButtonDown = "down", kButtonLeft = "left", kButtonRight = "right",
    getCurrentTimeMilliseconds = function() return clock end,
    buttonJustPressed = function(b) return pressed[b] == true end,
    buttonIsPressed = function(b) return held[b] == true end,
    getCrankChange = function() local c = crank; crank = 0; return c, c end,
    setAutoLockDisabled = noop,
    getSystemMenu = function()
        return {
            addCheckmarkMenuItem = function(_, title, _, cb) menuItems[title] = cb end,
            addOptionsMenuItem = function(_, title, options, initial, cb) menuItems[title] = cb; menuOptions = { options = options, initial = initial } end,
            removeAllMenuItems = function() menuItems = {} end,
        }
    end,
    keyboard = {
        text = "",
        isVisible = function() return keyboardOpen end,
        show = function(text) keyboardOpen = true; playdate.keyboard.text = text or "" end,
        hide = function() keyboardOpen = false; playdate.keyboard.keyboardWillHideCallback(false) end,
        left = function() return 180 end,
        width = function() return 220 end,
    },
    datastore = { read = function() return stored end, write = function(t) saved = t end },
    display = { setRefreshRate = noop },
    getSecondsSinceEpoch = function() return 1800000000 end,
    sound = {
        kWaveSquare = 1, kFormat16bitMono = 2,
        synth = { new = function() return { playNote = function() beeps = beeps + 1 end } end },
        sample = {
            new = function(seconds, format)
                assert(format == 2, "a gravacao precisa ser 16 bits mono")
                local smp = { capacity = seconds, seconds = 0 }
                function smp:getLength() return self.seconds, self.capacity end
                -- um WAV de 16 bits mono a 44,1 kHz com o buffer inteiro (não só o trecho falado), em grupos de
                -- 4 amostras iguais: 0, -1, 32767 e 1000, que em lei mu são os bytes FF, 7F, 80 e CE
                function smp:save(name)
                    local group = string.pack("<i2i2i2i2", 0, 0, 0, 0) .. string.pack("<i2i2i2i2", -1, -1, -1, -1)
                        .. string.pack("<i2i2i2i2", 32767, 32767, 32767, 32767) .. string.pack("<i2i2i2i2", 1000, 1000, 1000, 1000)
                    local data = string.rep(group, self.capacity * 44100 // 16)
                    files[name] = string.pack("<c4I4c4c4I4I2I2I4I4I2I2c4I4", "RIFF", 36 + #data, "WAVE", "fmt ", 16, 1, 1, 44100, 88200, 2, 16,
                        "data", #data) .. data
                end
                return smp
            end,
        },
        micinput = {
            startListening = function() mic.listening = true; return true, "device" end,
            stopListening = function() mic.listening = false end,
            getLevel = function() return mic.level end,
            recordToSample = function(buffer, callback)
                if not mic.allow then return false end
                mic.recording = { buffer = buffer, callback = callback }
                return true
            end,
            stopRecording = function()
                local r = mic.recording
                mic.recording = nil
                if r then r.buffer.seconds = mic.spoken or 0; r.callback(r.buffer) end
            end,
        },
    },
    file = {
        kFileRead = 1,
        getSize = function(name) return files[name] and #files[name] end,
        open = function(name)
            if not files[name] then return nil end
            local f = { pos = 0 }
            function f:read(n) local d = files[name]:sub(self.pos + 1, self.pos + n); self.pos = self.pos + #d; return d, #d end
            function f:seek(offset) self.pos = offset end
            function f:close() end
            return f
        end,
    },
    graphics = {
        kColorBlack = 0, kColorWhite = 1, kDrawModeFillWhite = 2, kDrawModeCopy = 3,
        getSystemFont = function(variant) return variant == "bold" and boldFont or normalFont end,
        clear = function() drawn = {} end,
        setColor = noop, fillRect = noop, drawLine = noop, drawRect = noop,
        setClipRect = noop, clearClipRect = noop, setImageDrawMode = noop,
    },
    network = {
        kStatusNotConnected = 0, kStatusConnected = 1, kStatusNotAvailable = 2,
        getStatus = function() return 1 end,
        setEnabled = noop,
        http = {
            new = function(host, port, ssl)
                assert(type(host) == "string" and math.type(port) == "integer" and ssl == false)
                target = host .. ":" .. port
                conn = { cb = {}, data = "", status = nil }
                function conn:setKeepAlive() end
                function conn:setConnectTimeout() end
                function conn:setRequestCallback(f) self.cb.data = f end
                function conn:setRequestCompleteCallback(f) self.cb.complete = f end
                function conn:setConnectionClosedCallback(f) self.cb.closed = f end
                function conn:get(path) requests[#requests + 1] = path; return true end
                function conn:post(path, headers, data)
                    assert(type(headers) == "table" and type(data) == "string")
                    requests[#requests + 1] = path
                    posts[#requests] = data
                    return true
                end
                function conn:getBytesAvailable() return #self.data end
                function conn:read(n) local d = self.data:sub(1, n); self.data = self.data:sub(n + 1); return d end
                function conn:getResponseStatus() return self.status end
                function conn:getError() return nil end
                function conn:close() closed = closed + 1 end
                return conn
            end,
        },
    },
}

dofile("playdate/Source/strings.lua")
dofile("playdate/Source/main.lua")

-- ------------------------------------------------------------ utilitários

local failures = 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then print("ok   " .. name) else failures = failures + 1; print("FAIL " .. name .. "\n     " .. tostring(err)) end
end

-- Ponte simulada: responde a cada pedido do app um quadro depois de ele ser feito.
local bridge = { boot = "b1", queue = {}, pending = nil, down = false, answers = {}, polls = {}, sent = {}, asked = {},
    indexing = false, canVoice = false, voice = {}, voiceDrop = 0, pairs = {},
    sessions = {
        { sid = "aaa-111", title = "Corrigir login", who = "loja", age = "ha 2h" },
        { sid = "bbb-222", title = "Um titulo bem comprido que certamente nao cabe em uma unica linha da tela do Playdate", who = "site", age = "ha 3d" },
    },
    replies = { "Continue", "Rode os testes" },
    messages = {
        { kind = "user", text = "Corrija o login" },
        { kind = "claude", text = "Vou olhar o codigo." },
        { kind = "claude", text = "Corrigi o login e os testes passaram." },
    } }
local answered = 0
local bodyCount = 0

local function reply(status, tbl)
    bodyCount = bodyCount + 1
    local key = "body" .. bodyCount
    bodies[key] = tbl
    conn.status = status
    conn.data = key
    conn.cb.complete()
end

local function serve()
    if #requests == answered then return end
    answered = #requests
    local path = requests[answered]
    if bridge.down then
        conn.status = nil
        conn.data = ""
        conn.cb.complete()
    elseif bridge.empty and bridge.empty > 0 and not path:find("/pd/poll", 1, true) then
        bridge.empty = bridge.empty - 1      -- um "200" sem corpo, como o Playdate às vezes entrega
        conn.status = 200
        conn.data = ""
        conn.cb.complete()
    elseif path:find("/pd/poll", 1, true) then
        bridge.polls[#bridge.polls + 1] = path
        local events = bridge.queue
        bridge.queue = {}
        reply(200, { boot = bridge.boot, events = events, pending = bridge.pending, waiting = bridge.pending and 1 or 0 })
    elseif path:find("/pd/sessions", 1, true) then
        bridge.sessionsPath = path
        reply(200, { ok = true, indexing = bridge.indexing, canSend = true, canVoice = bridge.canVoice, replies = bridge.replies, sessions = bridge.sessions })
    elseif path:find("/pd/msg", 1, true) then
        bridge.asked[#bridge.asked + 1] = path
        local i = tonumber(path:match("&i=(%d+)"))
        if i < 1 or i > #bridge.messages then i = #bridge.messages end
        local m = bridge.messages[i]
        reply(200, { ok = true, sid = path:match("&s=([^&]+)"), i = i, total = #bridge.messages, kind = m.kind, text = m.text,
            title = "Corrigir login", who = "loja" })
    elseif path:find("/pd/voice", 1, true) then
        local id = path:match("&id=([^&]+)")
        bridge.voice[#bridge.voice + 1] = { id = id, path = path, body = posts[answered] }
        if bridge.voiceDrop > 0 then
            bridge.voiceDrop = bridge.voiceDrop - 1      -- a conexão cai no meio do envio
            conn.status = nil
            conn.data = ""
            conn.cb.complete()
        elseif bridge.voiceError then
            reply(200, { ok = false, id = id, error = bridge.voiceError })
        else
            reply(200, { ok = true, id = id, got = #posts[answered], text = "rode os testes de novo" })
        end
    elseif path:find("/pd/pair", 1, true) then
        bridge.pairs[#bridge.pairs + 1] = { path = path, target = target }
        reply(200, bridge.pairReply or { ok = true, token = "novo" })
    elseif path:find("/pd/send", 1, true) then
        bridge.sent[#bridge.sent + 1] = path
        reply(200, bridge.sendReply or { ok = true })
    else
        bridge.answers[#bridge.answers + 1] = path
        bridge.pending = bridge.afterAnswer
        bridge.afterAnswer = nil
        reply(200, { ok = true })
    end
end

local function frame(ms, buttons)
    clock = clock + (ms or 50)
    pressed = {}
    for _, b in ipairs(buttons or {}) do pressed[b] = true end
    playdate.update()
    pressed = {}
    serve()
end

local function run(ms)
    for _ = 1, math.ceil(ms / 50) do frame(50) end
end

local function press(button) frame(50, { button }) end

local function screen() return table.concat(drawn, "\n") end
local function has(text) return screen():find(text, 1, true) ~= nil end
local function expect(cond, message) if not cond then error(tostring(message) .. "\n     tela:\n" .. screen(), 2) end end
local function lastAnswer() return bridge.answers[#bridge.answers] end
local function lastPoll() return bridge.polls[#bridge.polls] end

-- ------------------------------------------------------------ cenários

test("primeira consulta e tela de espera", function()
    clock = clock + 50
    playdate.update()
    expect(requests[1] == "/pd/poll?t=tok&boot=&since=0&ascii=0&lang=pt", "caminho: " .. tostring(requests[1]))
    expect(has("192.168.0.10:8765"), "deveria mostrar onde procura a ponte")
    serve()
    run(100)
    expect(has("Aguardando o Claude"), "deveria avisar que conectou")
end)

test("mensagens aparecem e a navegação funciona", function()
    bridge.queue = {
        { id = 1, kind = "user", who = "proj", text = "Rode os testes" },
        { id = 2, kind = "claude", who = "proj", text = "Pronto.\n\nOs testes passaram." },
    }
    run(1500)
    expect(has("Claude - proj") and has("2/2") and has("Os testes passaram."), "deveria mostrar a última mensagem")
    expect(beeps == 1, "um aviso sonoro para a mensagem do Claude")
    press("left")
    expect(has("Você - proj") and has("1/2") and has("Rode os testes"), "esquerda mostra a anterior")
    bridge.queue = { { id = 3, kind = "notice", who = "proj", text = "Aguardando você" } }
    run(1500)
    expect(has("1/3") and has("novo"), "lendo uma antiga, só sinaliza a nova")
    expect(lastPoll():find("since=3", 1, true), "consulta deve pedir só o que é novo: " .. lastPoll())
    press("a")
    expect(has("Aviso - proj") and has("3/3"), "A pula para a última")
end)

test("texto longo é quebrado e rola com a manivela", function()
    local long = string.rep("palavra ", 200) .. "FIM " .. string.rep("x", 120)
    bridge.queue = { { id = 4, kind = "claude", who = "proj", text = long } }
    run(1500)
    expect(has("4/4") and not has("FIM"), "o fim não deveria caber na primeira tela")
    for _, line in ipairs(drawn) do
        expect(utf8.len(line) * 8 <= 400, "linha larga demais: " .. line)
    end
    for _ = 1, 30 do crank = 360; frame(50) end
    expect(has("FIM"), "a manivela deveria levar ao fim")
    expect(has(string.rep("x", 40)), "palavra gigante deveria ser cortada em pedaços")
end)

test("permissão: guarda contra toque acidental, depois permite", function()
    bridge.pending = { id = 7, step = 0, steps = 1, kind = "permission", who = "proj", title = "Bash", text = "Instala\n\nnpm install" }
    local n = 0
    while not has("Permissão: Bash") and n < 40 do frame(50); n = n + 1 end
    expect(has("Permissão: Bash") and has("npm install") and has("A permitir"), "deveria mostrar o pedido")
    press("a")
    expect(has("Permissão: Bash") and #bridge.answers == 0, "toque imediato deve ser ignorado")
    run(600)
    press("a")
    expect(not has("Permissão: Bash") and has("Permitido"), "deveria confirmar")
    run(1500)
    expect(lastAnswer() == "/pd/answer?t=tok&id=7&step=0&d=allow&sel=&lang=pt", "resposta enviada: " .. tostring(lastAnswer()))
    expect(#bridge.answers == 1, "uma única resposta")
    expect(not has("Permissão"), "não deveria reaparecer")
end)

test("pedido já respondido não reaparece se a ponte ainda o lista", function()
    bridge.pending = { id = 8, step = 0, steps = 1, kind = "permission", who = "proj", title = "Write", text = "/x/a.txt" }
    bridge.afterAnswer = bridge.pending     -- a ponte segue listando o pedido por um tempo
    run(1500)
    expect(has("Permissão: Write"), "deveria mostrar")
    press("b")
    expect(has("Negado"), "deveria confirmar")
    run(2500)
    expect(lastAnswer() == "/pd/answer?t=tok&id=8&step=0&d=deny&sel=&lang=pt", "resposta: " .. tostring(lastAnswer()))
    expect(#bridge.answers == 2 and not has("Permissão"), "não deveria mostrar nem responder de novo")
    bridge.pending = nil
    run(1500)
end)

test("pergunta em duas etapas: escolha única e depois múltipla", function()
    bridge.pending = { id = 9, step = 0, steps = 2, kind = "question", who = "proj", title = "Framework", text = "Qual framework?",
        multi = false, options = { { label = "React", desc = "Biblioteca" }, { label = "Vue", desc = "" } } }
    bridge.afterAnswer = { id = 9, step = 1, steps = 2, kind = "question", who = "proj", title = "Extras", text = "Quais extras?",
        multi = true, options = { { label = "Testes", desc = "" }, { label = "Lint", desc = "" }, { label = "CI", desc = "" } } }
    run(2000)
    expect(has("Framework") and has("1/2") and has("Qual framework?") and has("React") and has("Vue"), "deveria listar as opções")
    press("down")
    press("a")
    run(2000)
    expect(lastAnswer() == "/pd/answer?t=tok&id=9&step=0&d=select&sel=1&lang=pt", "resposta: " .. tostring(lastAnswer()))
    expect(has("Extras") and has("2/2") and has("[ ]") and has("Confirmar"), "deveria mostrar a segunda etapa com caixas")
    press("down"); press("down"); press("down")
    press("a")
    expect(has("Marque ao menos uma"), "confirmar vazio deve avisar")
    press("up"); press("a")                 -- marca CI
    press("up"); press("up"); press("a")    -- marca Testes
    expect(has("[x]"), "deveria mostrar marcadas")
    press("down"); press("down"); press("down"); press("a")
    run(2000)
    expect(lastAnswer() == "/pd/answer?t=tok&id=9&step=1&d=select&sel=0,2&lang=pt", "resposta: " .. tostring(lastAnswer()))
    expect(not has("Extras"), "pergunta deveria sair da tela")
end)

test("pergunta: B deixa para responder no computador", function()
    bridge.pending = { id = 11, step = 0, steps = 1, kind = "question", who = "proj", title = "Cor", text = "Qual?",
        multi = false, options = { { label = "Azul", desc = "" } } }
    run(2000)
    press("b")
    run(1500)
    expect(lastAnswer() == "/pd/answer?t=tok&id=11&step=0&d=pass&sel=&lang=pt", "resposta: " .. tostring(lastAnswer()))
end)

test("pedido resolvido no computador some da tela", function()
    bridge.pending = { id = 10, step = 0, steps = 1, kind = "permission", who = "proj", title = "Bash", text = "ls" }
    run(1500)
    expect(has("Permissão: Bash"), "deveria mostrar")
    bridge.pending = nil
    run(1500)
    expect(not has("Permissão") and has("4/4"), "deveria voltar às mensagens")
end)

test("queda da ponte: avisa, fecha a conexão e volta sozinho", function()
    bridge.down = true
    run(1500)
    expect(has("Ponte fora do ar"), "deveria avisar no rodapé")
    expect(closed >= 1, "deveria fechar a conexão")
    local before = #requests
    run(2000)
    expect(#requests == before, "não deve insistir antes do intervalo")
    bridge.down = false
    run(4000)
    expect(not has("Ponte fora do ar") and has("4/4"), "deveria voltar ao normal com as mensagens")
end)

test("resposta perdida na queda: o pedido volta a aparecer", function()
    bridge.pending = { id = 12, step = 0, steps = 1, kind = "permission", who = "proj", title = "Bash", text = "make" }
    run(2000)
    expect(has("Permissão: Bash"), "deveria mostrar")
    local count = #bridge.answers
    bridge.down = true
    press("a")
    run(2000)
    expect(#bridge.answers == count, "a resposta não chegou")
    bridge.down = false
    run(5000)
    expect(has("Permissão: Bash"), "deveria pedir de novo")
    press("a")
    run(1500)
    expect(lastAnswer() == "/pd/answer?t=tok&id=12&step=0&d=allow&sel=&lang=pt", "resposta: " .. tostring(lastAnswer()))
end)

test("ponte reiniciada: a lista recomeça", function()
    bridge.boot = "b2"
    bridge.queue = { { id = 1, kind = "claude", who = "outro", text = "Nova sessão" } }
    run(1500)
    expect(has("Claude - outro") and has("1/1") and has("Nova sessão"), "deveria mostrar só o que veio da nova ponte")
end)

test("menu 'sem acentos' grava a escolha e pede as mensagens de novo", function()
    menuItems["sem acentos"](true)
    expect(saved and saved.ascii == true, "deveria gravar")
    bridge.queue = { { id = 1, kind = "user", who = "outro", text = "ola" } }
    run(1500)
    local found = false
    for _, path in ipairs(bridge.polls) do
        if path:find("boot=&", 1, true) and path:find("ascii=1", 1, true) then found = true end
    end
    expect(found, "deveria consultar sem 'boot' (a ponte reenvia as últimas) e com ascii=1")
    expect(has("Voce - outro"), "título sem acento")
end)

test("B abre a lista de conversas antigas", function()
    bridge.boot = "b2"
    press("b")
    run(300)
    expect(has("Conversas") and has("Corrigir login") and has("loja  ha 2h"), "deveria listar as conversas")
    expect(has("Um titulo bem comprido") and has("..."), "titulo longo cortado em uma linha")
    for _, line in ipairs(drawn) do
        expect(utf8.len(line) * 8 <= 400, "linha larga demais: " .. line)
    end
    press("down")
    press("down")
    press("up")
    press("up")
    press("a")
    run(300)
    expect(bridge.asked[#bridge.asked]:find("s=aaa-111&i=0", 1, true), "deveria pedir a mensagem mais recente: " .. tostring(bridge.asked[#bridge.asked]))
    expect(has("Claude - Corrigir login") and has("3/3") and has("os testes passaram"), "deveria mostrar a ultima mensagem")
end)

test("navega pelas mensagens da conversa", function()
    press("left")
    run(300)
    expect(has("2/3") and has("Vou olhar o codigo."), "esquerda mostra a anterior")
    press("left")
    run(300)
    expect(has("Voce - Corrigir login") and has("1/3") and has("Corrija o login"), "mostra a mensagem do usuario")
    local before = #bridge.asked
    press("left")
    run(300)
    expect(#bridge.asked == before, "na primeira nao ha anterior")
    press("right"); run(300); press("right"); run(300)
    expect(has("3/3"), "direita avanca")
    bridge.messages[4] = { kind = "claude", text = "Mensagem nova." }
    press("right")
    run(300)
    expect(has("4/4") and has("Mensagem nova."), "direita na ultima busca o que chegou depois")
end)

test("responde com uma resposta rapida", function()
    press("a")
    expect(has("Responder em:") and has("Continue") and has("Rode os testes") and has("Escrever..."), "deveria abrir o menu de resposta")
    press("down")
    press("a")
    run(300)
    expect(bridge.sent[#bridge.sent] == "/pd/send?t=tok&s=aaa-111&r=1&ascii=1&lang=pt", "envio: " .. tostring(bridge.sent[#bridge.sent]))
    expect(has("Enviado ao Claude"), "deveria confirmar")
    expect(not has("Responder em:"), "deveria voltar para a tela ao vivo")
end)

test("responde digitando no teclado", function()
    press("b"); run(300)
    press("a"); run(300)
    press("a")
    press("down"); press("down")
    press("a")
    expect(keyboardOpen, "deveria abrir o teclado")
    playdate.keyboard.text = "  ola, tudo bem?  "
    playdate.keyboard.textChangedCallback()
    frame(50, { "a" })
    expect(has("Sua mensagem") and has("ola, tudo bem?"), "deveria mostrar o texto digitado")
    expect(#bridge.sent == 1, "botoes nao devem agir com o teclado aberto")
    keyboardOpen = false
    playdate.keyboard.keyboardWillHideCallback(true)
    run(300)
    expect(bridge.sent[#bridge.sent] == "/pd/send?t=tok&s=aaa-111&q=ola%2C%20tudo%20bem%3F&ascii=1&lang=pt", "envio: " .. tostring(bridge.sent[#bridge.sent]))
end)

test("teclado cancelado nao envia nada", function()
    press("b"); run(300)
    press("a"); run(300)
    press("a")
    press("down"); press("down")
    press("a")
    playdate.keyboard.text = "rascunho"
    keyboardOpen = false
    playdate.keyboard.keyboardWillHideCallback(false)
    run(300)
    expect(#bridge.sent == 2, "nao deveria enviar")
    expect(has("Responder em:"), "continua no menu de resposta")
    press("b")
    expect(has("Corrigir login") and not has("Responder em:"), "B volta para a conversa")
end)

test("recusa da ponte aparece como aviso", function()
    bridge.sendReply = { ok = false, error = "O Claude ainda esta respondendo nesta conversa" }
    press("a")
    press("up"); press("up")
    press("a")
    run(300)
    expect(has("ainda esta respondendo"), "deveria mostrar o motivo")
    expect(has("Responder em:"), "continua no menu")
    bridge.sendReply = nil
end)

test("pedido de permissao aparece por cima da lista e depois ela volta", function()
    press("b"); press("b")
    run(300)
    expect(has("Conversas"), "na lista")
    bridge.pending = { id = 20, step = 0, steps = 1, kind = "permission", who = "loja", title = "Bash", text = "make" }
    run(1500)
    expect(has("Permissao: Bash"), "pedido por cima")
    press("a")
    run(1500)
    expect(lastAnswer() == "/pd/answer?t=tok&id=20&step=0&d=allow&sel=&lang=pt", "resposta: " .. tostring(lastAnswer()))
    expect(has("Conversas") and has("Corrigir login"), "volta para a lista")
    press("b")
    expect(not has("Conversas"), "B volta ao vivo")
end)

test("lista ainda sendo lida pela ponte e atualizada sozinha", function()
    bridge.indexing = true
    local saved = bridge.sessions
    bridge.sessions = {}
    press("b")
    run(300)
    expect(has("Carregando conversas"), "avisa que esta carregando")
    bridge.indexing = false
    bridge.sessions = saved
    run(2500)
    expect(has("Corrigir login"), "busca de novo sozinho")
    press("b")
end)

local function openReplyMenu()
    press("b"); run(300)        -- lista de conversas
    press("a"); run(300)        -- abre a primeira
    press("a")                  -- menu de resposta
end

test("voz: sem transcricao na ponte, o menu nao oferece falar", function()
    openReplyMenu()
    expect(has("Escrever...") and not has("Falar..."), "nao deveria oferecer voz")
    press("b"); press("b"); press("b")
end)

local function noVoiceRequestsSince(first)
    for i = first + 1, #requests do
        expect(not requests[i]:find("/pd/voice", 1, true), "nao deveria enviar audio")
    end
end

test("voz: grava, compacta, envia num pedido so e mostra o texto para conferir", function()
    bridge.canVoice = true
    openReplyMenu()
    expect(has("Falar...") and has("Escrever..."), "deveria oferecer voz")
    press("down"); press("down")
    press("a")
    expect(mic.recording and mic.listening, "deveria estar gravando")
    expect(has("Gravando... 0 s de 20 s") and has("A parar e transcrever    B cancelar"), "tela de gravacao")
    run(2100)
    expect(has("Gravando... 2 s de 20 s"), "o tempo deveria andar")
    mic.spoken = 2
    bridge.voice = {}
    local closedBefore = closed
    press("a")
    expect(not mic.recording and not mic.listening, "deveria parar o microfone")
    expect(has("Preparando o audio..."), "deveria mostrar a preparacao")
    run(1500)
    expect(#bridge.voice == 1, "um pedido so: " .. #bridge.voice)
    local up = bridge.voice[1]
    -- 2 s a 44,1 kHz viram 22050 bytes: uma amostra a cada 4, em lei mu
    expect(#up.body == 22050, "tamanho do audio compactado: " .. #up.body)
    expect(up.body:sub(1, 8) == "\xFF\x7F\x80\xCE\xFF\x7F\x80\xCE", "lei mu errada")
    expect(up.path:find("&off=0&last=1&fmt=ulaw&rate=11025&ascii=1&lang=pt", 1, true), "pedido: " .. up.path)
    expect(has("Voce disse:") and has("rode os testes de novo") and has("A enviar      B descartar"), "tela de conferencia")
    expect(closed == closedBefore + 1, "depois do audio a conexao deveria ser trocada")
    press("a")
    run(300)
    expect(bridge.sent[#bridge.sent] == "/pd/send?t=tok&s=aaa-111&v=" .. up.id .. "&ascii=1&lang=pt", "envio: " .. tostring(bridge.sent[#bridge.sent]))
    expect(has("Enviado ao Claude") and not has("Voce disse:"), "volta para a tela ao vivo")
end)

test("voz: B descarta o texto e B durante a gravacao cancela", function()
    openReplyMenu()
    press("a")                   -- o cursor ficou em "Falar..."
    mic.spoken = 1
    press("a")
    run(1500)
    expect(has("Voce disse:"), "na conferencia")
    local sent = #bridge.sent
    press("b")
    expect(has("Responder em:") and #bridge.sent == sent, "B descarta e volta ao menu")
    press("a")
    expect(mic.recording, "gravando de novo")
    local before = #requests
    press("b")
    run(1500)
    expect(not mic.recording and has("Responder em:"), "B cancela a gravacao")
    noVoiceRequestsSince(before)
end)

test("voz: B durante a preparacao cancela o envio", function()
    press("a")
    mic.spoken = 20
    local before = #requests
    press("a")
    frame(50)
    expect(has("Preparando o audio..."), "preparando")
    press("b")
    run(3000)
    expect(has("Responder em:"), "volta ao menu")
    noVoiceRequestsSince(before)
end)

test("voz: gravacao curta demais nao e enviada", function()
    press("a")
    mic.spoken = 0.2
    local before = #requests
    press("a")
    run(600)
    expect(has("Gravacao curta demais") and has("Responder em:"), "deveria avisar")
    noVoiceRequestsSince(before)
end)

test("voz: se a conexao cai no envio, tenta mais uma vez", function()
    run(2000)
    bridge.voice = {}
    bridge.voiceDrop = 1
    press("a")
    mic.spoken = 1
    press("a")
    run(3000)
    expect(#bridge.voice == 2 and bridge.voice[1].id == bridge.voice[2].id and bridge.voice[1].body == bridge.voice[2].body,
        "deveria reenviar o mesmo audio: " .. #bridge.voice)
    expect(has("Voce disse:"), "e chegar na conferencia")
    press("b")
    bridge.voice = {}
    bridge.voiceDrop = 2
    press("a")
    press("a")
    run(6000)
    expect(#bridge.voice == 2, "so duas tentativas: " .. #bridge.voice)
    expect(has("Responder em:") and not has("Voce disse:"), "desiste e volta ao menu")
end)

test("voz: erro da ponte e microfone negado viram aviso", function()
    bridge.voiceError = "Nao entendi nada na gravacao"
    press("a")
    mic.spoken = 1
    press("a")
    run(1500)
    expect(has("Nao entendi nada na gravacao") and has("Responder em:"), "erro da ponte")
    bridge.voiceError = nil
    run(2000)
    mic.allow = false
    press("a")
    expect(has("Microfone indisponivel") and has("Responder em:") and not mic.listening, "microfone negado")
    mic.allow = true
end)

test("voz: pedido de permissao interrompe a gravacao", function()
    run(2000)
    press("a")
    expect(mic.recording, "gravando")
    bridge.pending = { id = 30, step = 0, steps = 1, kind = "permission", who = "loja", title = "Bash", text = "make" }
    run(1500)
    expect(has("Permissao: Bash") and not mic.recording and not mic.listening, "gravacao interrompida")
    press("b")
    run(1500)
    expect(has("Responder em:"), "volta ao menu de resposta")
    press("b"); press("b"); press("b")
end)

test("resposta vazia da ponte: tenta de novo sem acusar falha; duas seguidas viram falha", function()
    run(1500)
    bridge.empty = 1
    press("b")
    run(1500)
    expect(has("Conversas") and has("Corrigir login") and has("A abrir      B voltar"), "a lista deveria chegar na segunda tentativa")
    expect(not has("Resposta inesperada"), "sem aviso de falha")
    press("b")
    run(500)
    bridge.empty = 2
    press("b")
    run(1500)
    expect(has("Resposta inesperada da ponte"), "duas vazias seguidas: falha")
    bridge.empty = 0
    run(5000)
    expect(not has("Resposta inesperada"), "a ligação volta sozinha")
    press("b")
    run(1500)
end)

test("idiomas: todo texto da interface tem tradução em inglês", function()
    local source = io.open("playdate/Source/main.lua"):read("a")
    local count, missing = 0, {}
    for key in source:gmatch('L%("(.-)"%)') do
        count = count + 1
        if not STRINGS_EN[key] then missing[#missing + 1] = key end
    end
    for _, key in ipairs({ "Você", "Aviso" }) do          -- títulos traduzidos por variável, não por texto fixo
        if not STRINGS_EN[key] then missing[#missing + 1] = key end
    end
    expect(count > 50, "deveria achar os textos em main.lua, achou " .. count)
    expect(#missing == 0, "sem tradução: " .. table.concat(missing, " | "))
    for key, value in pairs(STRINGS_EN) do
        local _, a = key:gsub("%%[%a%.%d]", "")
        local _, b = value:gsub("%%[%a%.%d]", "")
        expect(a == b, "campos de formato diferentes em: " .. key)
    end
end)

test("idiomas: o menu troca para inglês, grava a escolha e avisa a ponte", function()
    expect(menuOptions.initial == "Portugues" and menuItems["idioma"], "o menu começa em português")
    bridge.queue = {}
    bridge.polls = {}
    menuItems["idioma"]("English")
    expect(saved and saved.lang == "en", "deveria gravar o idioma")
    expect(menuItems["language"] and menuItems["no accents"] and menuItems["stay awake"] and not menuItems["idioma"], "itens do menu em inglês")
    expect(menuOptions.initial == "English", "opção marcada")
    bridge.queue = { { id = 1, kind = "user", who = "proj", text = "hello" } }
    run(1500)
    local found = false
    for _, path in ipairs(bridge.polls) do
        if path:find("boot=&", 1, true) and path:find("&lang=en", 1, true) then found = true end
    end
    expect(found, "deveria pedir as mensagens de novo, com lang=en")
    expect(has("You - proj") and has("< > messages      B conversations"), "tela ao vivo em inglês")
    press("b")
    run(1500)
    expect(has("Conversations") and has("A open      B back"), "lista em inglês")
    expect(bridge.sessionsPath and bridge.sessionsPath:find("&lang=en", 1, true), "lista pedida em inglês")
    press("a")
    run(1500)
    press("a")
    expect(has("Reply in:") and has("Speak...") and has("Type...") and has("A send      B back"), "menu de resposta em inglês")
    bridge.pending = { id = 40, step = 0, steps = 1, kind = "permission", who = "loja", title = "Bash", text = "make" }
    run(1500)
    expect(has("Permission: Bash") and has("A allow      B deny"), "pedido em inglês")
    press("a")
    expect(has("Allowed"), "aviso em inglês")
    run(500)
    expect(lastAnswer():find("&id=40&", 1, true) and lastAnswer():find("&d=allow", 1, true) and lastAnswer():find("&lang=en", 1, true), "resposta: " .. tostring(lastAnswer()))
    bridge.pending = nil
    run(1500)

    menuItems["language"]("Portugues")
    expect(saved.lang == "pt" and menuItems["idioma"], "volta ao português")
    run(1500)
    expect(has("B conversas"), "tela em português de novo")
end)

local function lastPair() return bridge.pairs[#bridge.pairs] end

test("pareamento: sem a ponte, A abre a tela já com o endereço atual; código errado vira aviso", function()
    bridge.down = true
    run(4000)
    expect(has("A parear"), "sem ligação, o rodapé deveria oferecer o pareamento")
    press("a")
    expect(has("Parear") and has("/playdate-remote:ponte pair") and has("192") and has("10") and has("8765"), "tela de pareamento com o endereço atual")
    expect(has("< > campo    A parear    B voltar"), "rodapé do pareamento")
    bridge.down = false
    local polls = #bridge.polls
    -- o cursor começa no primeiro dígito do código: monta 400007
    for _ = 1, 4 do press("up") end
    for _ = 1, 5 do press("right") end
    for _ = 1, 3 do press("down") end          -- 0, 9, 8, 7
    -- e muda o fim do endereço com a manivela: 10 vira 12
    for _ = 1, 7 do press("left") end
    crank = 12
    frame(50)
    expect(has("12"), "a manivela deveria mudar o campo do endereço")
    bridge.pairReply = { ok = false, error = "Codigo errado" }
    press("a")
    expect(has("Pareando..."), "deveria avisar que está pareando")
    run(300)
    expect(lastPair() and lastPair().path:match("^/pd/pair%?code=400007&ascii=%d&lang=pt$"), "pedido: " .. tostring(lastPair() and lastPair().path))
    expect(lastPair().target == "192.168.0.12:8765", "destino: " .. tostring(lastPair().target))
    expect(has("Codigo errado") and has("Parear"), "o motivo aparece e a tela continua")
    run(3000)
    expect(#bridge.polls == polls, "na tela de pareamento o app não consulta a ponte")
end)

test("pareamento: código certo grava endereço e token e passa a usar a ponte nova", function()
    bridge.pairReply = nil
    saved = nil
    bridge.boot = "b9"
    bridge.queue = { { id = 1, kind = "claude", who = "novo", text = "Ola da ponte nova" } }
    run(2000)                                   -- o aviso anterior sai da tela
    press("a")
    run(300)
    expect(saved and saved.host == "192.168.0.12" and saved.port == 8765 and saved.token == "novo", "deveria gravar o pareamento")
    expect(has("Pareado"), "deveria confirmar")
    run(1500)
    expect(lastPoll():find("t=novo", 1, true) and target == "192.168.0.12:8765", "consultas com o token novo: " .. lastPoll() .. " em " .. tostring(target))
    expect(has("Claude - novo") and has("Ola da ponte nova"), "mensagens da ponte nova")
end)

test("pareamento: B desiste e volta à ponte de antes", function()
    bridge.down = true
    run(4000)
    press("a")
    expect(has("Parear"), "tela de pareamento")
    bridge.down = false
    local pairs = #bridge.pairs
    press("b")
    run(1500)
    expect(not has("Parear") and has("Claude - novo"), "deveria voltar às mensagens")
    expect(#bridge.pairs == pairs and lastPoll():find("t=novo", 1, true), "sem novo pareamento, e consultando de novo")
end)

test("pareamento pela USB: a ponte manda endereço e código e o app pareia sozinho", function()
    local pairs = #bridge.pairs
    playdate.serialMessageReceived("oi")
    playdate.serialMessageReceived("pair 999.1.1.1 80 123456")
    playdate.serialMessageReceived("pair 10.0.0.7 9000 12345")
    run(300)
    expect(#bridge.pairs == pairs, "mensagens estranhas são ignoradas")
    playdate.serialMessageReceived("pair 10.0.0.7 9000 123456\r\n")
    run(300)
    expect(lastPair().path:match("^/pd/pair%?code=123456&ascii=%d&lang=pt$") and lastPair().target == "10.0.0.7:9000", "pedido: " .. lastPair().path .. " em " .. lastPair().target)
    expect(saved.host == "10.0.0.7" and saved.port == 9000, "pareamento gravado")
    run(1500)
    expect(target == "10.0.0.7:9000", "passa a falar com o endereço novo")
end)

test("aparelho sem pareamento: o app abre na tela de pareamento, em inglês, e não chama a ponte", function()
    stored = { ascii = false, awake = true }
    saved = nil
    local before = #requests
    dofile("playdate/Source/main.lua")
    frame(50)
    expect(has("Pair") and has("On your computer, run in Claude Code:") and has("/playdate-remote:ponte pair"), "tela de pareamento")
    expect(has("192") and has("168") and has("8765") and has("< > field      A pair"), "campos e rodapé")
    press("b")
    run(3000)
    expect(has("Pair") and #requests == before, "B não sai dela e nada é pedido à ponte")
    playdate.serialMessageReceived("pair 192.168.1.20 8765 654321")
    run(300)
    expect(lastPair().path == "/pd/pair?code=654321&ascii=0&lang=en" and lastPair().target == "192.168.1.20:8765", "pedido: " .. lastPair().path)
    expect(saved and saved.host == "192.168.1.20" and saved.token == "novo", "pareamento gravado")
    run(1500)
    expect(lastPoll():find("t=novo", 1, true) and lastPoll():find("&lang=en", 1, true), "consulta depois de parear: " .. lastPoll())
end)

print(failures == 0 and "\nTudo certo." or ("\n" .. failures .. " teste(s) falharam"))
os.exit(failures == 0 and 0 or 1)
