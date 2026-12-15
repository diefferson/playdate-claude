-- Claude Remote: acompanha as mensagens do Claude Code, responde permissões e perguntas
-- e abre conversas antigas pelo Playdate, falando por Wi-Fi com a ponte no computador.

import "CoreLibs/graphics"
import "CoreLibs/keyboard"
import "strings"

local gfx = playdate.graphics
local net = playdate.network
local kb = playdate.keyboard

-- ------------------------------------------------------------ layout

local SCREEN_W, SCREEN_H = 400, 240
local HEADER_H = 24
local FOOTER_H = 22
local MARGIN = 8
local SCROLLBAR_W = 4
local BODY_TOP = HEADER_H + 3
local BODY_H = SCREEN_H - HEADER_H - FOOTER_H - 6
local BODY_W = SCREEN_W - 2 * MARGIN - SCROLLBAR_W - 4
local OPTION_INDENT = 6
local CHECK_INDENT = 30

local font = gfx.getSystemFont()
local bold = gfx.getSystemFont("bold")
local LINE_H = font:getHeight() + 2

-- ------------------------------------------------------------ ajustes

local POLL_MS = 1000          -- intervalo entre consultas à ponte
local REQUEST_TIMEOUT_MS = 12000
local RETRY_MS = 3000
local MAX_EVENTS = 30
local INPUT_GUARD_MS = 500    -- ignora botões logo que um pedido aparece, para evitar toque acidental
local CRANK_STEP = 30         -- graus de manivela por item nas listas
local VOICE_MAX_SECS = 20     -- duração máxima de uma gravação
local VOICE_MIN_SECS = 0.5
local VOICE_FILE = "voz.wav"
-- O Wi-Fi do Playdate envia uns 30 KB por segundo, e o microfone grava 88 KB por segundo de fala.
-- Por isso o áudio é reduzido aqui antes do envio: uma amostra a cada 4 (11 kHz) em 8 bits (lei mu),
-- 8 vezes menor e ainda bom para reconhecimento de fala.
local VOICE_DECIMATE = 4
local VOICE_SLICE = 4096      -- amostras de saída preparadas por quadro

local settings = playdate.datastore.read() or {}
if settings.awake == nil then settings.awake = true end
-- A fonte do sistema do Playdate não tem letras acentuadas, então o padrão é pedir texto sem acentos.
if settings.ascii == nil then settings.ascii = true end
local function saveSettings()
    playdate.datastore.write(settings)
end

-- Idioma dos textos: o escolhido no menu; senão inglês.
-- (O Playdate só informa inglês ou japonês como idioma do sistema, então não dá para segui-lo.)
local LANG_NAMES = { en = "English", pt = "Portugues" }
local lang = (settings.lang == "pt") and "pt" or "en"

-- A ponte com que este aparelho foi pareado: endereço, porta e token, guardados no aparelho.
-- Sem isso o app abre na tela de pareamento.
local DEFAULT_PORT = 8765
local link = nil
if type(settings.host) == "string" and type(settings.token) == "string" then
    link = { host = settings.host, port = math.floor(tonumber(settings.port) or DEFAULT_PORT), token = settings.token }
end

-- ------------------------------------------------------------ estado

-- Tela atual: "live" (mensagens ao vivo), "sessions" (lista de conversas),
-- "session" (mensagens de uma conversa), "reply" (menu de resposta), "voice" (resposta falada)
-- ou "pair" (pareamento com a ponte).
local screen = link and "live" or "pair"
local pair = nil         -- pareamento em andamento: { fields, cursor, sending, host, port }

local events = {}        -- ao vivo: { id, kind, who, text }
local cur = 0            -- índice do evento em exibição
local unseen = false     -- chegou evento novo enquanto se lia um antigo

local pending = nil      -- pedido aguardando resposta (aparece por cima de qualquer tela)
local pendingKey = nil
local sentKey = nil      -- pedido já respondido daqui, aguardando a ponte confirmar

local sessions = {}      -- conversas antigas: { sid, title, who, age }
local sessionsLoaded = false
local sessionsIndexing = false
local sessionsRefreshAt = nil
local sessionsCursor = 1
local replies = {}       -- respostas rápidas configuradas na ponte
local canSend = true
local canVoice = false
local voice = nil        -- resposta falada em andamento: { state, id, file, left, total, parts, body, text }
local micBuffer = nil
local current = nil      -- conversa aberta: { sid, title, who }
local message = nil      -- mensagem em exibição: { i, total, kind, text }
local replyCursor = 1
local loading = false
local crankAcc = 0
local repeatAt = {}

local view = nil         -- o que está na tela: linhas, rolagem, cursor
local dirty = true
local toast, toastUntil = nil, 0
local inputLockUntil = 0

local conn = nil
local dropConn = false
local busy = false
local busySince = 0
local busyTimeout = REQUEST_TIMEOUT_MS
local requestKind = nil
local requestPath = nil
local emptyRetried = false   -- a última resposta veio vazia e o pedido já foi repetido uma vez
local buffer = {}
local outbox = {}        -- pedidos à ponte na fila: { path, kind }
local lastPollAt = -100000
local retryAt = 0
local linkOk = false
local linkMessage = nil  -- por que não há ligação com a ponte (nil = ainda conectando)
local boot = ""
local lastId = 0

local function now()
    return playdate.getCurrentTimeMilliseconds()
end

-- ------------------------------------------------------------ texto

local ACCENTS = {
    ["á"] = "a", ["à"] = "a", ["â"] = "a", ["ã"] = "a", ["é"] = "e", ["ê"] = "e", ["í"] = "i",
    ["ó"] = "o", ["ô"] = "o", ["õ"] = "o", ["ú"] = "u", ["ç"] = "c",
    ["Á"] = "A", ["Ã"] = "A", ["É"] = "E", ["Í"] = "I", ["Ó"] = "O", ["Ú"] = "U", ["Ç"] = "C",
}

-- Textos da interface: sem acentos quando a opção do menu estiver ligada.
local function ui(s)
    if not settings.ascii then return s end
    return (s:gsub("\195[\128-\191]", ACCENTS))
end

-- Texto da interface no idioma escolhido. A chave é o texto em português; strings.lua tem o inglês.
local function L(s)
    if lang == "en" then s = STRINGS_EN[s] or s end
    return ui(s)
end

local UTF8_CHAR = "[\1-\127\194-\244][\128-\191]*"

-- Quebra o texto em linhas que cabem em maxW pixels. Não interpreta marcação.
local function wrap(text, f, maxW)
    local out = {}
    for para in (text .. "\n"):gmatch("(.-)\n") do
        local line = ""
        for token in para:gmatch("%S+") do
            local word = token
            local try = (line == "") and word or (line .. " " .. word)
            if f:getTextWidth(try) <= maxW then
                line = try
            else
                if line ~= "" then out[#out + 1] = line end
                -- palavra maior que a linha (caminhos, URLs): corta em caracteres inteiros
                while f:getTextWidth(word) > maxW do
                    local cut = ""
                    for ch in word:gmatch(UTF8_CHAR) do
                        if f:getTextWidth(cut .. ch) > maxW then break end
                        cut = cut .. ch
                    end
                    if cut == "" then break end
                    out[#out + 1] = cut
                    word = word:sub(#cut + 1)
                end
                line = word
            end
        end
        out[#out + 1] = line
    end
    return out
end

-- Uma linha só: corta com "..." o que não couber.
local function fit(text, f, maxW)
    if f:getTextWidth(text) <= maxW then return text end
    local cut = ""
    for ch in text:gmatch(UTF8_CHAR) do
        if f:getTextWidth(cut .. ch .. "...") > maxW then break end
        cut = cut .. ch
    end
    return cut .. "..."
end

local function addLines(lines, text, opts)
    opts = opts or {}
    local f = opts.bold and bold or font
    local wrapped = wrap(text, f, BODY_W - (opts.indent or 0))
    for i, t in ipairs(wrapped) do
        lines[#lines + 1] = { text = t, bold = opts.bold, indent = opts.indent, opt = opts.opt, first = (i == 1) }
    end
end

local function urlencode(s)
    return (s:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

-- ------------------------------------------------------------ som

local synth = playdate.sound.synth.new(playdate.sound.kWaveSquare)

local function beep(pitch, length)
    synth:playNote(pitch, 0.2, length)
end

-- ------------------------------------------------------------ telas

-- Traduzidos na hora de mostrar (L), porque o idioma pode mudar com o app aberto.
local KIND_TITLE = { claude = "Claude", user = "Você", notice = "Aviso" }

local function maxScroll()
    if not view then return 0 end
    return math.max(0, #view.lines * LINE_H - BODY_H)
end

local function setScroll(value)
    local clamped = math.max(0, math.min(maxScroll(), value))
    if view and clamped ~= view.scroll then
        view.scroll = clamped
        dirty = true
    end
end

local function showToast(text, ms)
    toast = ui(text)
    toastUntil = now() + (ms or 1800)
    dirty = true
end

local function ensureCursorVisible()
    local first, last
    for i, ln in ipairs(view.lines) do
        if ln.opt == view.cursor then
            first = first or i
            last = i
        end
    end
    if not first then return end
    local top = (first - 1) * LINE_H
    local bottom = last * LINE_H
    if top < view.scroll then
        setScroll(top)
    elseif bottom > view.scroll + BODY_H then
        setScroll(bottom - BODY_H)
    end
end

local function showLive()
    local e = events[cur]
    if not e then
        view = nil
        dirty = true
        return
    end
    local lines = {}
    addLines(lines, e.text)
    local title = L(KIND_TITLE[e.kind] or "Claude")
    if e.who and e.who ~= "" then title = title .. " - " .. e.who end
    view = { mode = "event", title = title, right = cur .. "/" .. #events, lines = lines, scroll = 0 }
    if cur == #events then unseen = false end
    dirty = true
end

local function showSessions()
    local lines = {}
    if #sessions == 0 then
        local text = L("Nenhuma conversa encontrada.")
        if loading or sessionsIndexing or not sessionsLoaded then text = L("Carregando conversas...") end
        addLines(lines, ui(text))
    else
        for i, s in ipairs(sessions) do
            lines[#lines + 1] = { text = fit(s.title, font, BODY_W - OPTION_INDENT), indent = OPTION_INDENT, opt = i, first = true }
            local detail = s.who .. "  " .. s.age
            if s.busy then detail = detail .. L("  (respondendo)") end
            lines[#lines + 1] = { text = fit(detail, font, BODY_W - OPTION_INDENT - 10), indent = OPTION_INDENT + 10, opt = i }
        end
    end
    local scroll = (view and view.mode == "sessions") and view.scroll or 0
    view = { mode = "sessions", title = L("Conversas"), right = (#sessions > 0) and tostring(#sessions) or nil,
        lines = lines, scroll = 0, cursor = sessionsCursor, count = #sessions }
    setScroll(scroll)
    ensureCursorVisible()
    dirty = true
end

local function showSession()
    local lines = {}
    local title = current.title
    local right = nil
    if message then
        addLines(lines, message.text)
        title = L(KIND_TITLE[message.kind] or "Claude") .. " - " .. current.title
        right = math.floor(message.i) .. "/" .. math.floor(message.total)
    else
        addLines(lines, L("Carregando..."))
    end
    view = { mode = "message", title = title, right = right, lines = lines, scroll = 0 }
    dirty = true
end

local function showReply()
    local lines = {}
    addLines(lines, L("Responder em:"), { bold = true })
    lines[#lines + 1] = { text = fit(current.title, font, BODY_W) }
    lines[#lines + 1] = { text = "" }
    for i, r in ipairs(replies) do
        addLines(lines, r, { indent = OPTION_INDENT, opt = i })
    end
    local count = #replies
    if canVoice then
        count = count + 1
        addLines(lines, L("Falar..."), { indent = OPTION_INDENT, opt = count })
    end
    count = count + 1
    addLines(lines, L("Escrever..."), { indent = OPTION_INDENT, opt = count })
    if replyCursor > count then replyCursor = 1 end
    view = { mode = "reply", title = L("Responder"), right = current.who, lines = lines, scroll = 0,
        cursor = replyCursor, count = count }
    ensureCursorVisible()
    dirty = true
end

local function showVoice()
    local lines = {}
    local scroll = 0
    if voice.state == "review" then
        if view and view.mode == "voice" and view.state == "review" then scroll = view.scroll end
        addLines(lines, L("Você disse:"), { bold = true })
        addLines(lines, voice.text)
    elseif voice.state == "recording" then
        local secs = math.floor((now() - voice.startedAt) / 1000)
        addLines(lines, string.format(L("Gravando... %d s de %d s"), secs, VOICE_MAX_SECS), { bold = true })
        addLines(lines, L("Fale perto do Playdate."))
    elseif voice.state == "encoding" then
        local percent = math.floor(100 * (voice.total - voice.left) / voice.total)
        addLines(lines, string.format(L("Preparando o áudio... %d%%"), percent), { bold = true })
    else
        addLines(lines, L("Enviando e transcrevendo..."), { bold = true })
        addLines(lines, string.format(L("%.0f s de áudio, %d KB"), voice.secs, math.ceil(#voice.body / 1024)))
    end
    view = { mode = "voice", state = voice.state, title = L("Falar"), right = current.who, lines = lines, scroll = 0 }
    setScroll(scroll)
    dirty = true
end

local function optionCount()
    if not pending or not pending.options then return 0 end
    return #pending.options + (pending.multi and 1 or 0)
end

local function showPending()
    local p = pending
    local lines = {}
    local title, right
    if p.kind == "question" then
        title = p.title
        if p.steps and p.steps > 1 then right = math.floor(p.step + 1) .. "/" .. math.floor(p.steps) end
        addLines(lines, p.text, { bold = true })
        lines[#lines + 1] = { text = "" }
        local indent = p.multi and CHECK_INDENT or OPTION_INDENT
        for i, o in ipairs(p.options) do
            addLines(lines, o.label, { indent = indent, opt = i })
            if o.desc and o.desc ~= "" then addLines(lines, o.desc, { indent = indent + 10, opt = i }) end
        end
        if p.multi then
            lines[#lines + 1] = { text = "" }
            addLines(lines, L("Confirmar"), { bold = true, indent = OPTION_INDENT, opt = #p.options + 1 })
        end
    else
        title = L("Permissão: ") .. p.title
        addLines(lines, p.text)
    end
    if p.who and p.who ~= "" and not right then right = p.who end
    view = { mode = p.kind, title = title, right = right, lines = lines, scroll = 0, cursor = 1, checked = {},
        count = optionCount() }
    dirty = true
end

-- Pareamento: os campos são os quatro números do endereço, a porta e os seis dígitos do código.
local PAIR_OCTETS, PAIR_PORT, PAIR_FIELDS = 4, 5, 11

local function parseHost(host)
    local a, b, c, d = tostring(host):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    local out = { tonumber(a), tonumber(b), tonumber(c), tonumber(d) }
    for _, n in ipairs(out) do
        if n > 255 then return nil end
    end
    return out
end

local function showPair()
    view = { mode = "pair", title = L("Parear"), lines = {}, scroll = 0 }
    dirty = true
end

-- Abre a tela de pareamento. Se já havia uma ponte, começa do endereço dela (o caso comum é o IP ter mudado).
local function openPair()
    local fields = { 192, 168, 0, 1, DEFAULT_PORT, 0, 0, 0, 0, 0, 0 }
    local known = link and parseHost(link.host)
    if known then
        for i = 1, PAIR_OCTETS do fields[i] = known[i] end
        fields[PAIR_PORT] = link.port
    end
    pair = { fields = fields, cursor = known and (PAIR_PORT + 1) or 3, sending = false }
    pending = nil
    pendingKey = nil
    crankAcc = 0
    screen = "pair"
    showPair()
end

-- Remonta a tela certa para o estado atual.
local function refreshView()
    if screen == "pair" and pair then
        showPair()
    elseif pending then
        showPending()
    elseif screen == "sessions" then
        showSessions()
    elseif screen == "session" and current then
        showSession()
    elseif screen == "voice" and current and voice then
        showVoice()
    elseif (screen == "reply" or screen == "voice") and current then
        screen = "reply"
        showReply()
    else
        screen = "live"
        showLive()
    end
end

-- Abandona a resposta falada em andamento (gravação, envio ou revisão).
local function dropVoice()
    local v = voice
    voice = nil
    if not v then return end
    if v.state == "recording" then
        playdate.sound.micinput.stopRecording()   -- o retorno da gravação vê voice == nil e não faz nada
        playdate.sound.micinput.stopListening()
    end
    if v.file then v.file:close() end
    for i = #outbox, 1, -1 do
        if outbox[i].kind == "voice" then table.remove(outbox, i) end
    end
end

local function setPending(p, key)
    if kb.isVisible() then kb.hide() end
    if voice and voice.state == "recording" then    -- um pedido do Claude interrompe a gravação
        dropVoice()
        screen = "reply"
    end
    pending = p
    pendingKey = key
    inputLockUntil = now() + INPUT_GUARD_MS
    showPending()
    beep(880, 0.12)
end

local function clearPending()
    pending = nil
    pendingKey = nil
    refreshView()
end

-- ------------------------------------------------------------ rede

local function request(kind, path, body, timeout)
    outbox[#outbox + 1] = { kind = kind, path = path, body = body, timeout = timeout }
end

-- Como a ponte deve escrever o que manda: sem acentos ou não, e em que idioma.
local function textFlags()
    return "ascii=" .. (settings.ascii and 1 or 0) .. "&lang=" .. lang
end

-- Troca o código de pareamento pelo token, no endereço digitado.
local function submitPair()
    local f = pair.fields
    pair.host = string.format("%d.%d.%d.%d", f[1], f[2], f[3], f[4])
    pair.port = math.floor(f[PAIR_PORT])
    local code = ""
    for i = PAIR_PORT + 1, PAIR_FIELDS do code = code .. math.floor(f[i]) end
    pair.sending = true
    -- o que estava em andamento era com a ponte de antes: larga tudo e abre uma conexão nova
    outbox = {}
    busy = false
    requestKind = nil
    buffer = {}
    dropConn = true
    retryAt = 0
    print("[claude-remote] pareando com " .. pair.host .. ":" .. pair.port)
    request("pair", "/pd/pair?code=" .. code .. "&" .. textFlags(), nil, 8000)
    dirty = true
end

local function onPaired(data)
    if not pair then return end
    pair.sending = false
    dirty = true
    if not data.ok or type(data.token) ~= "string" then
        showToast(data.error or L("Código recusado"), 4000)
        return
    end
    link = { host = pair.host, port = pair.port, token = data.token }
    settings.host, settings.port, settings.token = link.host, link.port, link.token
    saveSettings()
    print("[claude-remote] pareado com " .. link.host .. ":" .. link.port)
    pair = nil
    -- recomeça do zero com a ponte nova
    boot = ""
    lastId = 0
    events = {}
    cur = 0
    sessions = {}
    sessionsLoaded = false
    linkOk = false
    linkMessage = nil
    lastPollAt = -100000
    retryAt = 0
    screen = "live"
    showLive()
    showToast(L("Pareado"))
    beep(880, 0.12)
end

local function fail(reason, readable)
    print("[claude-remote] falha: " .. tostring(reason))
    local kind = requestKind
    busy = false
    requestKind = nil
    buffer = {}
    dropConn = true          -- fecha no próximo update(), fora do callback
    if kind == "pair" then
        -- o pareamento não mexe na ligação que já existia: só avisa e deixa tentar de novo
        if pair then pair.sending = false end
        showToast(readable and reason or L("Não achei a ponte nesse endereço"), 4000)
        return
    end
    linkOk = false
    linkMessage = reason
    retryAt = now() + RETRY_MS
    if kind == "answer" then sentKey = nil end   -- a resposta não chegou: o pedido volta a aparecer
    if kind == "voice" and voice and voice.state == "uploading" then
        if not voice.retried then
            voice.retried = true          -- uma segunda tentativa, numa conexão nova
            retryAt = now() + 500
            request("voice", voice.path, voice.body, 120000)
        else
            dropVoice()
            screen = "reply"
            showToast(L("Falha ao enviar o áudio"))
        end
    end
    if kind == "sessions" or kind == "msg" or kind == "send" or kind == "voice" then
        loading = false
        if kind == "send" then showToast(L("Não foi possível enviar")) end
        if not pending then refreshView() end
    end
    dirty = true
end

local function drain()
    if not conn then return end
    local n = conn:getBytesAvailable()
    while n and n > 0 do
        local chunk = conn:read(n)
        if not chunk or #chunk == 0 then break end
        buffer[#buffer + 1] = chunk
        n = conn:getBytesAvailable()
    end
end

local function onPoll(data)
    if type(data.boot) ~= "string" then return end   -- não é uma resposta de consulta
    if data.boot ~= boot then
        -- a ponte reiniciou (ou é a primeira consulta): recomeça a lista
        boot = data.boot
        lastId = 0
        events = {}
        cur = 0
    end

    local following = (cur == #events)
    local newest = nil
    if data.events then
        for _, e in ipairs(data.events) do
            if e.id > lastId then
                events[#events + 1] = e
                lastId = e.id
                newest = e
            end
        end
        while #events > MAX_EVENTS do
            table.remove(events, 1)
            if cur > 1 then cur = cur - 1 end
        end
    end
    if newest then
        if following then
            cur = #events
        else
            unseen = true
        end
        if screen == "live" and not pending then
            if following then
                showLive()
            elseif view and view.mode == "event" then
                view.right = cur .. "/" .. #events
            end
        end
        if newest.kind == "claude" then beep(523, 0.06) end
        dirty = true
    end

    local p = data.pending
    if p then
        local key = math.floor(p.id) .. ":" .. math.floor(p.step)
        if key ~= sentKey and key ~= pendingKey then setPending(p, key) end
    else
        sentKey = nil
        if pending then clearPending() end
    end
end

local function onSessions(data)
    loading = false
    if not data.ok then
        showToast(data.error or L("Erro ao listar"))
        return
    end
    sessions = data.sessions or {}
    replies = data.replies or {}
    canSend = data.canSend ~= false
    canVoice = data.canVoice == true and playdate.sound.micinput ~= nil
    sessionsIndexing = data.indexing == true
    sessionsLoaded = true
    sessionsRefreshAt = sessionsIndexing and (now() + 1500) or nil
    if sessionsCursor > #sessions then sessionsCursor = math.max(1, #sessions) end
    if screen == "sessions" and not pending then showSessions() end
end

local function onMessage(data)
    loading = false
    dirty = true
    if not data.ok then
        showToast(data.error or L("Erro ao abrir"))
        return
    end
    if not current or data.sid ~= current.sid then return end
    message = data
    if screen == "session" and not pending then showSession() end
end

local function onSend(data)
    loading = false
    if not data.ok then
        showToast(data.error or L("Não foi possível enviar"))
        return
    end
    -- a resposta do Claude chega pela tela ao vivo
    voice = nil
    screen = "live"
    cur = #events
    if not pending then showLive() end
    showToast(L("Enviado ao Claude"))
end

-- Lei mu (G.711): 16 bits viram 8, com mais precisão nos sons baixos.
local MU_EXP, MU_CHAR = {}, {}
for i = 0, 255 do
    local e = 0
    while (i >> (e + 1)) > 0 do e = e + 1 end
    MU_EXP[i] = e
    MU_CHAR[i] = string.char(i)
end

-- Converte amostras de 16 bits (little-endian) em lei mu, uma a cada `step` (a média delas).
local function encodeMu(data, step)
    local out, n = {}, 0
    local unpack = string.unpack
    local exp, chr = MU_EXP, MU_CHAR
    local fmt = "<" .. string.rep("i2", step)
    local sample
    for pos = 1, #data - 2 * step + 1, 2 * step do
        if step == 4 then
            local a, b, c, d = unpack(fmt, data, pos)
            sample = (a + b + c + d) // 4
        else
            local sum = 0
            for k = 0, step - 1 do sum = sum + unpack("<i2", data, pos + 2 * k) end
            sample = sum // step
        end
        local sign = 0
        if sample < 0 then
            sign = 0x80
            sample = -sample
        end
        if sample > 32635 then sample = 32635 end
        sample = sample + 132
        local e = exp[sample >> 7]
        n = n + 1
        out[n] = chr[~(sign | (e << 4) | ((sample >> (e + 3)) & 0x0F)) & 0xFF]
    end
    return table.concat(out)
end

local function voiceFailed(message_)
    dropVoice()
    screen = "reply"
    showToast(message_, 4000)
    if not pending then refreshView() end
end

-- Um passo da preparação do áudio por quadro, para a tela não travar; no fim, envia tudo de uma vez.
local function encodeVoiceStep()
    local v = voice
    local started = now()
    local want = math.min(v.left, VOICE_SLICE * 2 * VOICE_DECIMATE)
    local data = want > 0 and v.file:read(want) or nil
    if data and #data > 0 then
        v.parts[#v.parts + 1] = encodeMu(data, VOICE_DECIMATE)
        v.left = v.left - #data
        v.encodeMs = v.encodeMs + (now() - started)
    else
        v.left = 0
    end
    if v.left > 0 then
        showVoice()
        return
    end
    v.file:close()
    v.file = nil
    v.body = table.concat(v.parts)
    v.parts = nil
    if #v.body == 0 then
        voiceFailed(L("Não consegui ler a gravação"))
        return
    end
    print("[claude-remote] voz: " .. #v.body .. " bytes preparados em " .. v.encodeMs .. " ms")
    v.id = string.format("%d-%d", playdate.getSecondsSinceEpoch(), math.random(100000, 999999))
    v.path = string.format("/pd/voice?t=%s&id=%s&off=0&last=1&fmt=ulaw&rate=%d&%s",
        link.token, v.id, v.rate // VOICE_DECIMATE, textFlags())
    v.state = "uploading"
    v.uploadAt = now()
    request("voice", v.path, v.body, 120000)
    if not pending then showVoice() end
end

local function onVoice(data)
    local v = voice
    if not v or v.state ~= "uploading" or data.id ~= v.id then return end   -- cancelado no meio
    if not data.ok or data.got ~= #v.body then
        voiceFailed(data.error or L("Falha ao enviar o áudio"))
        return
    end
    print("[claude-remote] voz: enviado e transcrito em " .. (now() - v.uploadAt) .. " ms")
    v.state = "review"
    v.text = data.text or ""
    v.body = nil
    if not pending then showVoice() end
end

-- Chamado pelo sistema quando a gravação termina (botão A, ou buffer cheio).
local function onRecorded(sample)
    playdate.sound.micinput.stopListening()
    local v = voice
    if not v or v.state ~= "recording" then return end
    local secs = sample:getLength()
    if not secs or secs < VOICE_MIN_SECS then
        voice = nil
        screen = "reply"
        showToast(L("Gravação curta demais"))
        if not pending then refreshView() end
        return
    end
    sample:save(VOICE_FILE)
    v.file = playdate.file.open(VOICE_FILE, playdate.file.kFileRead)
    local header = v.file and v.file:read(128)
    local tag = header and header:find("data", 1, true)
    if not tag or #header < 44 or string.unpack("<I2", header, 23) ~= 1 or string.unpack("<I2", header, 35) ~= 16 then
        voiceFailed(L("Não consegui ler a gravação"))
        return
    end
    v.rate = string.unpack("<I4", header, 25)
    v.file:seek(tag + 7)                       -- começo das amostras
    v.secs = secs
    -- só o trecho gravado: o arquivo pode trazer o buffer inteiro
    local size = playdate.file.getSize(VOICE_FILE) or 0
    v.total = math.min(size - (tag + 7), 2 * math.floor(secs * v.rate))
    v.left = v.total
    v.parts = {}
    v.encodeMs = 0
    v.state = "encoding"
    print("[claude-remote] voz: gravados " .. string.format("%.1f", secs) .. " s a " .. v.rate .. " Hz")
    if v.total <= 0 then
        voiceFailed(L("Não consegui ler a gravação"))
        return
    end
    if not pending then showVoice() end
end

local function startVoice()
    local mic = playdate.sound.micinput
    if not micBuffer then micBuffer = playdate.sound.sample.new(VOICE_MAX_SECS, playdate.sound.kFormat16bitMono) end
    mic.startListening()     -- para o medidor de volume
    voice = { state = "recording", startedAt = now() }
    screen = "voice"
    if not mic.recordToSample(micBuffer, onRecorded, L("Gravar sua resposta para o Claude")) then
        mic.stopListening()
        voice = nil
        screen = "reply"
        showToast(L("Microfone indisponível"))
        return
    end
    voice.startedAt = now()   -- descontado o tempo do pedido de acesso ao microfone
    showVoice()
end

local function onComplete()
    if not busy then return end
    drain()
    local status = conn and conn:getResponseStatus()
    local body = table.concat(buffer)
    local kind = requestKind
    buffer = {}

    if status == 401 then
        fail(L("Token recusado: pareie de novo"))
        return
    end
    if kind == "pair" and status == 404 then      -- uma ponte de antes do pareamento
        fail(L("Atualize o plugin no computador"), true)
        return
    end
    if status ~= 200 then
        local err = conn and conn:getError()
        fail(err or string.format(L("Ponte fora do ar (%s)"), tostring(status)))
        return
    end
    -- Às vezes (visto logo depois de o menu do sistema fechar) chega um "200" sem corpo, que a ponte nunca
    -- manda. Para pedidos que só leem, tenta mais uma vez numa conexão nova, sem acusar falha.
    if body == "" and not emptyRetried and (kind == "poll" or kind == "sessions" or kind == "msg") then
        print("[claude-remote] resposta vazia (" .. kind .. "): tentando de novo")
        emptyRetried = true
        busy = false
        requestKind = nil
        dropConn = true
        if kind == "poll" then
            lastPollAt = -100000
        else
            table.insert(outbox, 1, { kind = kind, path = requestPath })
        end
        return
    end
    local ok, data = pcall(json.decode, body)
    if not ok or type(data) ~= "table" then
        print("[claude-remote] corpo com " .. #body .. " bytes: " .. body:sub(1, 80))
        fail(L("Resposta inesperada da ponte"), true)
        return
    end

    busy = false
    requestKind = nil
    emptyRetried = false
    if kind == "pair" then
        dropConn = true      -- a conexão do pareamento não serve para o resto
        onPaired(data)
        return
    end
    if not linkOk then
        print("[claude-remote] conectado a " .. link.host .. ":" .. link.port)
        linkOk = true
        dirty = true
    end
    if kind == "poll" then
        if screen ~= "pair" then onPoll(data) end
    elseif kind == "answer" then
        if not data.ok then
            sentKey = nil
            if data.gone then showToast(L("Já foi respondido")) end
        end
    elseif kind == "sessions" then
        onSessions(data)
    elseif kind == "msg" then
        onMessage(data)
    elseif kind == "send" then
        onSend(data)
    elseif kind == "voice" then
        -- no aparelho, o pedido seguinte a um POST na mesma conexão falha: recomeça com uma conexão nova
        dropConn = true
        onVoice(data)
    end
end

local function onClosed()
    -- o servidor fechou a conexão; se havia pedido em andamento, trata o que chegou
    if busy then onComplete() end
end

local function send(path, kind, body, timeout)
    if not conn then
        local to = (kind == "pair") and pair or link
        conn = net.http.new(to.host, to.port, false, L("Falar com a ponte do Claude no seu computador"))
        if not conn then
            requestKind = kind
            fail(L("Acesso à rede negado"), true)
            return
        end
        conn:setKeepAlive(true)
        conn:setConnectTimeout((kind == "pair") and 6 or 10)
        conn:setRequestCallback(drain)
        conn:setRequestCompleteCallback(onComplete)
        conn:setConnectionClosedCallback(onClosed)
    end
    buffer = {}
    requestKind = kind
    requestPath = path
    local ok, err
    if body then
        ok, err = conn:post(path, { ["Content-Type"] = "application/octet-stream" }, body)
    else
        ok, err = conn:get(path)
    end
    if not ok then
        fail(err or L("Falha ao enviar"))
        return
    end
    busy = true
    busySince = now()
    busyTimeout = timeout or REQUEST_TIMEOUT_MS
end

local function pump()
    local t = now()
    if dropConn then
        if conn then conn:close() end
        conn = nil
        dropConn = false
    end
    if busy then
        if t - busySince > busyTimeout then fail(L("Sem resposta da ponte")) end
        return
    end
    if t < retryAt then return end
    if net.getStatus() == net.kStatusNotAvailable then
        linkOk = false
        linkMessage = L("Wi-Fi não configurado")
        retryAt = t + RETRY_MS
        dirty = true
        if pair and pair.sending then
            outbox = {}
            pair.sending = false
            showToast(linkMessage, 4000)
        end
        return
    end
    if #outbox > 0 then
        local item = table.remove(outbox, 1)
        send(item.path, item.kind, item.body, item.timeout)
    elseif link and screen ~= "pair" and t - lastPollAt >= POLL_MS then
        lastPollAt = t
        send(string.format("/pd/poll?t=%s&boot=%s&since=%d&%s",
            link.token, boot, math.floor(lastId), textFlags()), "poll")
    end
end

local function answer(decision, selection)
    local p = pending
    if not p then return end
    request("answer", string.format("/pd/answer?t=%s&id=%d&step=%d&d=%s&sel=%s&lang=%s",
        link.token, math.floor(p.id), math.floor(p.step), decision, selection or "", lang))
    sentKey = pendingKey
    clearPending()
end

local function requestSessions()
    request("sessions", string.format("/pd/sessions?t=%s&%s", link.token, textFlags()))
end

local function requestMessage(i)
    loading = true
    dirty = true
    request("msg", string.format("/pd/msg?t=%s&s=%s&i=%d&%s", link.token, current.sid, math.floor(i), textFlags()))
end

local function sendReply(param)
    loading = true
    request("send", string.format("/pd/send?t=%s&s=%s&%s&%s", link.token, current.sid, param, textFlags()))
    showToast(L("Enviando..."))
end

-- ------------------------------------------------------------ navegação

local function openSessions()
    screen = "sessions"
    if not sessionsLoaded then loading = true end
    requestSessions()
    showSessions()
end

local function openSession(s)
    current = { sid = s.sid, title = s.title, who = s.who }
    message = nil
    screen = "session"
    requestMessage(0)     -- 0 = a mais recente
    showSession()
end

local function openReply()
    if not canSend then
        showToast(L("Envio desligado na ponte"))
        return
    end
    screen = "reply"
    showReply()
end

kb.textChangedCallback = function()
    dirty = true
end

kb.keyboardAnimatingCallback = function()
    dirty = true
end

kb.keyboardDidHideCallback = function()
    dirty = true
end

kb.keyboardWillHideCallback = function(ok)
    local text = (kb.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if ok and text ~= "" and current and not pending then
        sendReply("q=" .. urlencode(text))
    end
    dirty = true
end

-- ------------------------------------------------------------ entrada

-- Verdadeiro no toque e, se o botão continuar pressionado, repetidamente depois de uma pausa.
local function stepPressed(button)
    if playdate.buttonJustPressed(button) then
        repeatAt[button] = now() + 350
        return true
    end
    if playdate.buttonIsPressed(button) and repeatAt[button] and now() >= repeatAt[button] then
        repeatAt[button] = now() + 90
        return true
    end
    return false
end

-- Move o cursor de uma lista com cima/baixo ou com a manivela. Devolve true se mudou.
local function moveCursor(change)
    local step = 0
    if stepPressed(playdate.kButtonUp) then step = -1 end
    if stepPressed(playdate.kButtonDown) then step = 1 end
    crankAcc = crankAcc + change
    while crankAcc >= CRANK_STEP do
        crankAcc = crankAcc - CRANK_STEP
        step = step + 1
    end
    while crankAcc <= -CRANK_STEP do
        crankAcc = crankAcc + CRANK_STEP
        step = step - 1
    end
    if step == 0 then return false end
    local target = math.max(1, math.min(view.count, view.cursor + step))
    if target == view.cursor then return false end
    view.cursor = target
    dirty = true
    ensureCursorVisible()
    return true
end

-- Sem ligação com a ponte (e já tendo falhado ao menos uma vez), A na tela ao vivo abre o pareamento.
local function canRepair()
    return screen == "live" and not pending and not linkOk and linkMessage ~= nil
end

local function handlePairInput(change)
    if pair.sending then return end
    if playdate.buttonJustPressed(playdate.kButtonLeft) and pair.cursor > 1 then
        pair.cursor = pair.cursor - 1
        crankAcc = 0
        dirty = true
    elseif playdate.buttonJustPressed(playdate.kButtonRight) and pair.cursor < PAIR_FIELDS then
        pair.cursor = pair.cursor + 1
        crankAcc = 0
        dirty = true
    end
    -- cima/baixo e a manivela mudam o valor do campo; a manivela anda mais depressa nos números grandes
    local step = 0
    if stepPressed(playdate.kButtonUp) then step = 1 end
    if stepPressed(playdate.kButtonDown) then step = -1 end
    local per = (pair.cursor > PAIR_PORT) and CRANK_STEP or 6
    crankAcc = crankAcc + change
    while crankAcc >= per do
        crankAcc = crankAcc - per
        step = step + 1
    end
    while crankAcc <= -per do
        crankAcc = crankAcc + per
        step = step - 1
    end
    if step ~= 0 then
        local lo, hi = 0, 9
        if pair.cursor <= PAIR_OCTETS then hi = 255 elseif pair.cursor == PAIR_PORT then lo, hi = 1, 65535 end
        pair.fields[pair.cursor] = lo + (pair.fields[pair.cursor] - lo + step) % (hi - lo + 1)
        dirty = true
    end
    if playdate.buttonJustPressed(playdate.kButtonA) then
        submitPair()
    elseif playdate.buttonJustPressed(playdate.kButtonB) and link then
        -- desiste: volta à ponte que já estava pareada
        pair = nil
        screen = "live"
        lastPollAt = -100000
        refreshView()
    end
end

local function handleLiveInput()
    if playdate.buttonJustPressed(playdate.kButtonA) and canRepair() then
        openPair()
    elseif playdate.buttonJustPressed(playdate.kButtonLeft) and cur > 1 then
        cur = cur - 1
        showLive()
    elseif playdate.buttonJustPressed(playdate.kButtonRight) and cur < #events then
        cur = cur + 1
        showLive()
    elseif playdate.buttonJustPressed(playdate.kButtonA) and cur ~= #events then
        cur = #events
        showLive()
    elseif playdate.buttonJustPressed(playdate.kButtonB) then
        openSessions()
    end
end

local function handlePermissionInput()
    if playdate.buttonJustPressed(playdate.kButtonA) then
        answer("allow")
        showToast(L("Permitido"))
    elseif playdate.buttonJustPressed(playdate.kButtonB) then
        answer("deny")
        showToast(L("Negado"))
    end
end

local function handleQuestionInput()
    if playdate.buttonJustPressed(playdate.kButtonUp) and view.cursor > 1 then
        view.cursor = view.cursor - 1
        dirty = true
        ensureCursorVisible()
    elseif playdate.buttonJustPressed(playdate.kButtonDown) and view.cursor < view.count then
        view.cursor = view.cursor + 1
        dirty = true
        ensureCursorVisible()
    elseif playdate.buttonJustPressed(playdate.kButtonB) then
        answer("pass")
        showToast(L("Responda no computador"))
    elseif playdate.buttonJustPressed(playdate.kButtonA) then
        if not pending.multi then
            answer("select", tostring(view.cursor - 1))
            showToast(L("Resposta enviada"))
        elseif view.cursor <= #pending.options then
            view.checked[view.cursor] = not view.checked[view.cursor]
            dirty = true
        else
            local picked = {}
            for i = 1, #pending.options do
                if view.checked[i] then picked[#picked + 1] = tostring(i - 1) end
            end
            if #picked == 0 then
                showToast(L("Marque ao menos uma opção"))
            else
                answer("select", table.concat(picked, ","))
                showToast(L("Resposta enviada"))
            end
        end
    end
end

local function handleSessionsInput(change)
    if view.count > 0 and moveCursor(change) then sessionsCursor = view.cursor end
    if playdate.buttonJustPressed(playdate.kButtonB) then
        screen = "live"
        showLive()
    elseif playdate.buttonJustPressed(playdate.kButtonA) and sessions[sessionsCursor] then
        openSession(sessions[sessionsCursor])
    end
end

local function handleMessageInput()
    if playdate.buttonJustPressed(playdate.kButtonB) then
        openSessions()
    elseif playdate.buttonJustPressed(playdate.kButtonA) then
        openReply()
    elseif message and not loading then
        if playdate.buttonJustPressed(playdate.kButtonLeft) and message.i > 1 then
            requestMessage(message.i - 1)
        elseif playdate.buttonJustPressed(playdate.kButtonRight) then
            -- na última, pede de novo a mais recente: mostra o que chegou desde então
            requestMessage(message.i < message.total and (message.i + 1) or 0)
        end
    end
end

local function handleReplyInput(change)
    if moveCursor(change) then replyCursor = view.cursor end
    if playdate.buttonJustPressed(playdate.kButtonB) then
        screen = "session"
        showSession()
    elseif playdate.buttonJustPressed(playdate.kButtonA) and not loading then
        if view.cursor <= #replies then
            sendReply("r=" .. (view.cursor - 1))
        elseif canVoice and view.cursor == #replies + 1 then
            startVoice()
        else
            kb.show("")
            dirty = true
        end
    end
end

local function handleVoiceInput(change)
    if voice.state == "recording" then
        if playdate.buttonJustPressed(playdate.kButtonA) then
            playdate.sound.micinput.stopRecording()    -- chama onRecorded na hora
        elseif playdate.buttonJustPressed(playdate.kButtonB) then
            dropVoice()
            screen = "reply"
            showReply()
        end
        return
    end
    if voice.state == "review" then
        if change ~= 0 then setScroll(view.scroll + change * 0.7) end
        if playdate.buttonIsPressed(playdate.kButtonUp) then setScroll(view.scroll - 6) end
        if playdate.buttonIsPressed(playdate.kButtonDown) then setScroll(view.scroll + 6) end
        if playdate.buttonJustPressed(playdate.kButtonA) and not loading then
            sendReply("v=" .. voice.id)
            return
        end
    end
    if playdate.buttonJustPressed(playdate.kButtonB) then
        dropVoice()
        screen = "reply"
        showReply()
    end
end

local function handleInput()
    if kb.isVisible() then return end      -- o teclado cuida dos botões e da manivela

    local change = playdate.getCrankChange()
    if not view then
        if playdate.buttonJustPressed(playdate.kButtonA) and canRepair() then
            openPair()
        elseif screen == "live" and playdate.buttonJustPressed(playdate.kButtonB) then
            openSessions()
        end
        return
    end

    local locked = now() < inputLockUntil
    if view.mode == "pair" then
        if pair then handlePairInput(change) end
    elseif view.mode == "question" then
        if change ~= 0 then setScroll(view.scroll + change * 0.7) end
        if not locked then handleQuestionInput() end
    elseif view.mode == "sessions" then
        handleSessionsInput(change)
    elseif view.mode == "reply" then
        handleReplyInput(change)
    elseif view.mode == "voice" then
        if voice then handleVoiceInput(change) end
    else
        -- telas de texto: a manivela e cima/baixo rolam
        if change ~= 0 then setScroll(view.scroll + change * 0.7) end
        if playdate.buttonIsPressed(playdate.kButtonUp) then setScroll(view.scroll - 6) end
        if playdate.buttonIsPressed(playdate.kButtonDown) then setScroll(view.scroll + 6) end
        if view.mode == "permission" then
            if not locked then handlePermissionInput() end
        elseif view.mode == "message" then
            handleMessageInput()
        else
            handleLiveInput()
        end
    end
end

-- ------------------------------------------------------------ desenho

local function drawHeader()
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 0, SCREEN_W, HEADER_H)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    local title = view and view.title or "Claude Remote"
    local right = view and view.right or ""
    if view and view.mode == "event" and unseen then right = L("novo  ") .. right end
    local rightW = (right ~= "") and (font:getTextWidth(right) + 2 * MARGIN) or MARGIN
    gfx.setClipRect(0, 0, SCREEN_W - rightW, HEADER_H)
    bold:drawText(title, MARGIN, 3)
    gfx.clearClipRect()
    if right ~= "" then font:drawText(right, SCREEN_W - rightW + MARGIN, 3) end
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
end

local function footerText()
    if toast then return toast end
    if view and view.mode == "pair" then
        if pair and pair.sending then return L("Pareando...") end
        return link and L("< > campo    A parear    B voltar") or L("< > campo      A parear")
    end
    if canRepair() then return fit(L("A parear") .. "   " .. ui(linkMessage), font, SCREEN_W - 2 * MARGIN) end
    if not linkOk then return ui(linkMessage or L("Conectando...")) end
    if loading then return L("Carregando...") end
    if not view then return L("B conversas") end
    if view.mode == "permission" then return L("A permitir      B negar") end
    if view.mode == "question" then
        return (pending and pending.multi) and L("A marcar      B no computador") or L("A escolher      B no computador")
    end
    if view.mode == "sessions" then
        return sessionsIndexing and L("A abrir   B voltar   (lendo mais...)") or L("A abrir      B voltar")
    end
    if view.mode == "message" then
        return canSend and L("< >    A responder    B voltar") or L("< > mensagens      B voltar")
    end
    if view.mode == "reply" then return L("A enviar      B voltar") end
    if view.mode == "voice" then
        if view.state == "recording" then return L("A parar e transcrever    B cancelar") end
        if view.state == "review" then return L("A enviar      B descartar") end
        return L("Aguarde...      B cancelar")
    end
    if cur ~= #events then return L("< >    A última    B conversas") end
    return L("< > mensagens      B conversas")
end

local function drawFooter()
    local y = SCREEN_H - FOOTER_H
    gfx.setColor(gfx.kColorBlack)
    gfx.drawLine(0, y, SCREEN_W, y)
    font:drawText(footerText(), MARGIN, y + 2)
end

local PAIR_ROWS = {
    { label = "Endereço", from = 1, to = PAIR_OCTETS, width = 38, dot = true },
    { label = "Porta", from = PAIR_PORT, to = PAIR_PORT, width = 56 },
    { label = "Código", from = PAIR_PORT + 1, to = PAIR_FIELDS, width = 22 },
}

local function drawPair()
    local y = BODY_TOP + 1
    font:drawText(L("No computador, rode no Claude Code:"), MARGIN, y)
    bold:drawText("/playdate-remote:ponte pair", MARGIN, y + LINE_H)
    font:drawText(L("e copie aqui o que aparecer."), MARGIN, y + 2 * LINE_H)
    y = y + 3 * LINE_H + 6
    local boxH = LINE_H + 2
    for _, row in ipairs(PAIR_ROWS) do
        font:drawText(L(row.label), MARGIN, y + 2)
        local x = 96
        for i = row.from, row.to do
            local text = tostring(math.floor(pair.fields[i]))
            local selected = (i == pair.cursor) and not pair.sending
            gfx.setColor(gfx.kColorBlack)
            if selected then
                gfx.fillRect(x, y, row.width, boxH)
                gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
            else
                gfx.drawRect(x, y, row.width, boxH)
            end
            bold:drawText(text, x + (row.width - bold:getTextWidth(text)) // 2, y + 2)
            if selected then gfx.setImageDrawMode(gfx.kDrawModeCopy) end
            x = x + row.width + (row.dot and 12 or 6)
            if row.dot and i < row.to then bold:drawText(".", x - 9, y + 2) end
        end
        y = y + boxH + 5
    end
    font:drawText(L("Pela USB, isto se preenche sozinho."), MARGIN, y + 2)
end

local function drawBody()
    if not view then
        local text = L("Conectado. Aguardando o Claude...")
        if not linkOk then
            text = link and string.format(L("Procurando a ponte em %s:%d"), link.host, link.port) or L("Conectando...")
        end
        local lines = wrap(ui(text), font, BODY_W)
        for i, t in ipairs(lines) do
            font:drawText(t, MARGIN, BODY_TOP + 60 + (i - 1) * LINE_H)
        end
        return
    end
    if view.mode == "pair" then
        if pair then drawPair() end
        return
    end

    gfx.setClipRect(0, BODY_TOP, SCREEN_W, BODY_H)
    local y = BODY_TOP - math.floor(view.scroll)
    local rowW = BODY_W + 8
    local boxes = view.mode == "question" and pending and pending.multi
    for _, ln in ipairs(view.lines) do
        if y + LINE_H > BODY_TOP and y < BODY_TOP + BODY_H then
            local selected = ln.opt ~= nil and ln.opt == view.cursor
            if selected then
                gfx.setColor(gfx.kColorBlack)
                gfx.fillRect(MARGIN - 4, y, rowW, LINE_H)
                gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
            end
            if boxes and ln.first and ln.opt and ln.opt <= #pending.options then
                font:drawText(view.checked[ln.opt] and "[x]" or "[ ]", MARGIN, y + 1)
            end
            if ln.text ~= "" then
                local f = ln.bold and bold or font
                f:drawText(ln.text, MARGIN + (ln.indent or 0), y + 1)
            end
            if selected then gfx.setImageDrawMode(gfx.kDrawModeCopy) end
        end
        y = y + LINE_H
    end
    gfx.clearClipRect()

    if view.mode == "voice" and view.state == "recording" then
        local level = math.max(0, math.min(1, playdate.sound.micinput.getLevel() or 0))
        local y0 = BODY_TOP + #view.lines * LINE_H + 14
        gfx.setColor(gfx.kColorBlack)
        gfx.drawRect(MARGIN, y0, BODY_W, 16)
        gfx.fillRect(MARGIN + 2, y0 + 2, math.floor((BODY_W - 4) * math.min(1, 2 * math.sqrt(level))), 12)
    end

    local total = #view.lines * LINE_H
    if total > BODY_H then
        local barH = math.max(12, math.floor(BODY_H * BODY_H / total))
        local barY = BODY_TOP + math.floor((BODY_H - barH) * view.scroll / (total - BODY_H))
        gfx.setColor(gfx.kColorBlack)
        gfx.fillRect(SCREEN_W - SCROLLBAR_W - 2, barY, SCROLLBAR_W, barH)
    end
end

-- Com o teclado aberto só a faixa à esquerda dele é nossa: mostra o texto sendo digitado.
local function drawTyping()
    local w = math.floor(kb.left())
    if w <= 0 then return end
    gfx.setColor(gfx.kColorWhite)
    gfx.fillRect(0, 0, w, SCREEN_H)
    gfx.setColor(gfx.kColorBlack)
    gfx.fillRect(0, 0, w, HEADER_H)
    gfx.setClipRect(0, 0, w, SCREEN_H)
    gfx.setImageDrawMode(gfx.kDrawModeFillWhite)
    bold:drawText(L("Sua mensagem"), MARGIN, 3)
    gfx.setImageDrawMode(gfx.kDrawModeCopy)
    local lines = wrap((kb.text or "") .. "_", font, math.max(40, w - 2 * MARGIN))
    local first = math.max(1, #lines - 9)        -- mostra o fim do texto
    for i = first, #lines do
        font:drawText(lines[i], MARGIN, BODY_TOP + (i - first) * LINE_H)
    end
    gfx.clearClipRect()
end

local function draw()
    if kb.isVisible() then
        drawTyping()
        return
    end
    gfx.clear(gfx.kColorWhite)
    drawBody()
    drawHeader()
    drawFooter()
end

-- ------------------------------------------------------------ ciclo de vida

-- Volta à tela ao vivo e pede tudo de novo à ponte, já no formato (acentos, idioma) escolhido.
local function reloadTexts()
    boot = ""
    lastPollAt = -100000
    sessionsLoaded = false
    dropVoice()
    if screen == "pair" and pair then
        showPair()
        return
    end
    screen = "live"
    if pending then showPending() else showLive() end
    dirty = true
end

local menu = playdate.getSystemMenu()
local function buildMenu()
    menu:removeAllMenuItems()
    menu:addCheckmarkMenuItem(L("sem acentos"), settings.ascii, function(value)
        settings.ascii = value
        saveSettings()
        reloadTexts()
    end)
    menu:addCheckmarkMenuItem(L("tela ligada"), settings.awake, function(value)
        settings.awake = value
        saveSettings()
        playdate.setAutoLockDisabled(value)
    end)
    menu:addOptionsMenuItem(L("idioma"), { LANG_NAMES.en, LANG_NAMES.pt }, LANG_NAMES[lang], function(value)
        local chosen = (value == LANG_NAMES.pt) and "pt" or "en"
        if chosen == lang then return end
        lang = chosen
        settings.lang = chosen
        saveSettings()
        buildMenu()
        reloadTexts()
    end)
end
buildMenu()

print("[claude-remote] iniciando; " .. (link and ("ponte em " .. link.host .. ":" .. link.port) or "sem pareamento"))
if not link then openPair() end
playdate.display.setRefreshRate(20)
playdate.setAutoLockDisabled(settings.awake)

if net then
    net.setEnabled(true, function(err)
        if err then
            linkOk = false
            linkMessage = "Wi-Fi: " .. tostring(err)
            dirty = true
        end
    end)
end

-- A ponte, com o aparelho ligado por USB, manda "pair <endereço> <porta> <código>" pela porta serial:
-- o app preenche a tela de pareamento e confere o código com ela por Wi-Fi, como se tivesse sido digitado.
function playdate.serialMessageReceived(text)
    text = tostring(text):gsub("%s+$", "")
    local host, port, code = text:match("^pair (%S+) (%d+) (%d%d%d%d%d%d)$")
    local octets = host and parseHost(host)
    port = tonumber(port)
    if not octets or not port or port < 1 or port > 65535 then return end
    if kb.isVisible() then kb.hide() end
    dropVoice()
    openPair()
    for i = 1, PAIR_OCTETS do pair.fields[i] = octets[i] end
    pair.fields[PAIR_PORT] = port
    for i = 1, 6 do pair.fields[PAIR_PORT + i] = tonumber(code:sub(i, i)) end
    submitPair()
end

function playdate.deviceDidUnlock()
    lastPollAt = -100000
    dirty = true
end

function playdate.gameWillResume()
    dirty = true
end

function playdate.update()
    if not net then
        gfx.clear(gfx.kColorWhite)
        font:drawText(L("Este app precisa do Playdate OS 2.7 ou mais novo."), MARGIN, 100)
        return
    end

    pump()
    handleInput()

    local t = now()
    if screen == "sessions" and sessionsRefreshAt and t >= sessionsRefreshAt then
        sessionsRefreshAt = nil
        requestSessions()     -- a ponte ainda estava lendo conversas: busca a lista completa
    end
    if voice and voice.state == "encoding" then
        encodeVoiceStep()
    elseif voice and voice.state == "recording" and not pending then
        showVoice()           -- atualiza o tempo e o medidor de volume a cada quadro
    end
    if toast and t > toastUntil then
        toast = nil
        dirty = true
    end
    if dirty then
        dirty = false
        draw()
    end
end
