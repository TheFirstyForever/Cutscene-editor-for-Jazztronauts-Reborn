-- =============================================
-- [Cutscene] Формат сцены: DSL + компилятор (shared)
-- =============================================
-- Сцена — плоский поток битов с метками. Файлы сцен исполняются в
-- кастомном окружении, где доступны конструкторы битов без префиксов.
-- Компиляция: разметка реплик в chars+events, резолв меток, валидация.
-- {player} в текстах подставляется per-realm: на клиенте — реальный ник.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene

-- ---------- разметка реплик ----------

-- Парсит "key:value" и "key:value@num" / "a>b" хвосты
local function ParseInlineTrigger(body, errctx)
	local key, rest = string.match(body, "^(%w+):(.*)$")
	if not key then
		-- не триггер — {player} обрабатывается до этого, прочее — ошибка
		ErrorNoHalt("[Cutscene] " .. errctx .. ": неизвестная разметка {" .. body .. "}\n")
		return nil
	end

	if key == "skin" then
		local n = tonumber(rest)
		if not n then ErrorNoHalt("[Cutscene] " .. errctx .. ": skin без номера\n") return nil end
		return { type = "skin", skin = n }
	elseif key == "anim" then
		local seq, fin = string.match(rest, "^([^>]+)>(.+)$")
		if seq then
			return { type = "anim", seq = seq, finishidle = fin }
		end
		return { type = "anim", seq = rest }
	elseif key == "snd" then
		return { type = "snd", path = rest }
	elseif key == "cam" then
		local shot, dur = string.match(rest, "^([^@]+)@([%d%.]+)$")
		if shot then
			return { type = "cam", shot = shot, dur = tonumber(dur) }
		end
		return { type = "cam", shot = rest }
	end

	ErrorNoHalt("[Cutscene] " .. errctx .. ": неизвестный триггер {" .. body .. "}\n")
	return nil
end

-- Компилирует размеченный текст реплики в chars + events.
-- events: {at = utf8-позиция (перед символом), type=..., ...} в порядке следования.
local function ParseSayText(text, errctx)
	local out = {}
	local events = {}
	local ucount = 0
	local pendingPause = 0
	local i = 1
	local len = #text

	local function flushPause()
		if pendingPause > 0 then
			table.insert(events, { type = "pause", dur = pendingPause, at = ucount + 1 })
			pendingPause = 0
		end
	end

	while i <= len do
		local c = string.sub(text, i, i)
		local b = string.byte(c)

		if c == "\\" then
			-- escape: следующий байт — литерал
			local nx = string.sub(text, i + 1, i + 1)
			if nx == "" then break end
			flushPause()
			table.insert(out, nx)
			ucount = ucount + 1
			i = i + 2
		elseif c == "%" then
			pendingPause = pendingPause + 0.2
			i = i + 1
		elseif c == "{" then
			local closepos = string.find(text, "}", i, true)
			if not closepos then
				ErrorNoHalt("[Cutscene] " .. errctx .. ": незакрытая '{'\n")
				break
			end
			local body = string.sub(text, i + 1, closepos - 1)
			flushPause()
			local ev = ParseInlineTrigger(body, errctx)
			if ev then
				ev.at = ucount + 1
				table.insert(events, ev)
			end
			i = closepos + 1
		else
			-- копируем utf8-символ целиком
			local clen = 1
			if b >= 240 then clen = 4
			elseif b >= 224 then clen = 3
			elseif b >= 192 then clen = 2 end
			flushPause()
			table.insert(out, string.sub(text, i, i + clen - 1))
			ucount = ucount + 1
			i = i + clen
		end
	end
	flushPause() -- хвостовые паузы (редко, но валидно)

	return table.concat(out), events
end
CS.ParseSayText = ParseSayText

-- ---------- конструкторы битов (env файлов сцен) ----------

local function say(actor, text, opts)
	return { type = "say", actor = actor, text = text, opts = opts }
end

local function choice(options)
	return { type = "choice", options = options }
end

local function cam(shot)
	return { type = "cam", shot = shot }
end

local function cammove(shot, dur, ease)
	return { type = "cammove", shot = shot, dur = dur or 1, ease = ease or "inout" }
end

local function camfov(fov, dur, ease)
	return { type = "camfov", fov = fov, dur = dur, ease = ease }
end

local function anim(actor, seq, rate, finishidle)
	return { type = "anim", actor = actor, seq = seq, rate = rate or 1, finishidle = finishidle }
end

local function skin(actor, n)
	return { type = "skin", actor = actor, skin = n }
end

local function move(actor, pos, ang, dur, ease, sync)
	return { type = "move", actor = actor, pos = pos, ang = ang, dur = dur or 1, ease = ease or "inout", sync = sync }
end

-- bones — sparse map имя кости -> полная поза этой кости:
-- { p=Vector, a=Angle, s=Vector, j=number }; опущенные поля = нейтраль.
local function bonepose(actor, bones, dur, ease, sync)
	return { type = "bonepose", actor = actor, bones = bones or {}, dur = dur or 0, ease = ease or "inout", sync = sync }
end

local function bgm(path, vol, fadein)
	return { type = "bgm", path = path, vol = vol or 1, fadein = fadein or 0 }
end

local function bgmstop(fadeout)
	return { type = "bgmstop", fadeout = fadeout or 0 }
end

local function snd(path, vol, pitch)
	return { type = "snd", path = path, vol = vol or 1, pitch = pitch or 100 }
end

local function cs_wait(dur)
	return { type = "wait", dur = dur }
end

-- барьер «после всех лайнов»: лайн стоит, пока остальные цепочки
-- не дошли до конца — ручной эпилог с ветвлениями стартует после треков
local function waitlanes()
	return { type = "waitlanes" }
end

local function label(name)
	return { type = "label", name = name }
end

local function jump(target)
	return { type = "jump", target = target }
end

local function call(fn)
	return { type = "call", fn = fn }
end

local function finish()
	return { type = "finish" }
end

-- действие карты: имя из серверного реестра CS.MapActions (sv_dispatch).
-- Рантайм клиентский, действия серверные — бит шлёт net, сервер валидирует
-- активную сцену и вызывает зарегистрированную функцию.
local function mapaction(name)
	return { type = "mapaction", action = name }
end

-- белая дверь-портал (cl_whitedoor): клиентский эффект, сервер не нужен.
-- pos/ang — поза двери; from/to — прогресс открытия 0..1; dur — время
-- анимации; остальные поля опционально через opts-таблицу:
-- whitedoor("door1", pos, ang, { to=1, dur=3, ease="inout", scale=1,
-- width=u, height=u, thick=u, flip=bool, light=bool, clipradius=u,
-- noclip=bool, sndopen=.., sndclose=.., sndhum=.., humvol=x,
-- room={w=..,d=..,h=..} })
-- room — белая комната за плоскостью двери, вглубь «белого» на d;
-- снаружи полностью прозрачна, внутри белая.
local function whitedoor(doorid, pos, ang, opts)
	opts = opts or {}
	local b = {
		type = "whitedoor", doorid = doorid or "door",
		pos = pos or Vector(0, 0, 0), ang = ang or Angle(0, 0, 0),
		from = opts.from or 0, to = opts.to, dur = opts.dur or 0,
		ease = opts.ease or "inout",
	}
	for _, k in ipairs({ "scale", "width", "height", "thick", "flip",
		"light", "clipradius", "noclip", "sndopen", "sndclose", "sndhum", "humvol",
		"room", "roomw", "roomd", "roomh" }) do
		if opts[k] ~= nil then b[k] = opts[k] end
	end
	return b
end

-- Окружение файлов сцен: конструкторы впереди, остальное — глобалы
local function SceneEnv()
	return setmetatable({
		SCENE = SCENE, -- перекрывается ниже глобальной
		say = say, choice = choice,
		cam = cam, cammove = cammove, camfov = camfov,
		anim = anim, skin = skin, move = move, bonepose = bonepose,
		bgm = bgm, bgmstop = bgmstop, snd = snd,
		wait = cs_wait, waitlanes = waitlanes, label = label, jump = jump,
		call = call, finish = finish, mapaction = mapaction,
		whitedoor = whitedoor,
	}, { __index = _G })
end
CS.SceneEnv = SceneEnv

-- ---------- компилятор ----------

-- Компиляция одного потока битов (плоский flow legacy или flow одного лайна).
-- Возвращает bits + labels; метки локальны потоку, jump/choice-goto
-- резолвятся в индексы ВНУТРИ него — лайн прыгает по своей цепочке.
local function compileFlow(flowbits, errctx, subst, actors, shots)
	local bits = {}
	local labels = {}
	local pendingjumps = {}

	for _, bit in ipairs(flowbits or {}) do
		if type(bit) ~= "table" or not bit.type then
			ErrorNoHalt("[Cutscene] " .. errctx .. ": мусор в flow, пропускаю\n")
		elseif bit.type == "label" then
			if labels[bit.name] then
				ErrorNoHalt("[Cutscene] " .. errctx .. ": дубль метки '" .. bit.name .. "'\n")
			end
			labels[bit.name] = #bits + 1
		else
			local b = bit
			if bit.type == "say" then
				if not actors[bit.actor] then
					ErrorNoHalt("[Cutscene] " .. errctx .. ": say от неизвестного актёра '" .. tostring(bit.actor) .. "'\n")
				end
				local text = string.Replace(bit.text or "", "{player}", subst)
				local chars, events = ParseSayText(text, errctx)
				b = {
					type = "say", actor = bit.actor,
					chars = chars, events = events,
					rawtext = bit.text or "",
					needgate = bit.needgate,
					skin = bit.opts and bit.opts.skin,
					anim = bit.opts and bit.opts.anim,
					rate = bit.opts and bit.opts.rate,
				}
			elseif bit.type == "choice" then
				local opts = {}
				for oi, opt in ipairs(bit.options or {}) do
					local o = {
						text = string.Replace(opt.text or "?", "{player}", subst),
						rawtext = opt.text or "?",
						effect = opt.effect,
						goto_target = opt["goto"],
						goto_idx = nil,
					}
					if o.goto_target then
						table.insert(pendingjumps, { opt = o })
					end
					opts[oi] = o
				end
				b = { type = "choice", options = opts, needgate = bit.needgate }
			elseif bit.type == "jump" then
				b = { type = "jump", target = bit.target, idx = nil }
				table.insert(pendingjumps, { bit = b })
			end
			table.insert(bits, b)
		end
	end

	-- резолв прыжков — с валидацией (оригинал молча умирал, мы кричим)
	for _, pj in ipairs(pendingjumps) do
		local holder = pj.bit or pj.opt
		local target = pj.bit and pj.bit.target or pj.opt.goto_target
		local idx = labels[target]
		if not idx then
			ErrorNoHalt("[Cutscene] " .. errctx .. ": прыжок на несуществующую метку '" .. tostring(target) .. "'\n")
			idx = #bits + 1 -- fail-safe: конец потока
		end
		if pj.bit then pj.bit.idx = idx else pj.opt.goto_idx = idx end
	end

	-- валидация ссылок на шоты
	for _, b in ipairs(bits) do
		if (b.type == "cam" or b.type == "cammove") and not shots[b.shot] then
			ErrorNoHalt("[Cutscene] " .. errctx .. ": бит камеры ссылается на несуществующий шот '" .. tostring(b.shot) .. "'\n")
		end
		if b.type == "say" then
			for _, ev in ipairs(b.events) do
				if ev.type == "cam" and not shots[ev.shot] then
					ErrorNoHalt("[Cutscene] " .. errctx .. ": inline-камера на несуществующий шот '" .. tostring(ev.shot) .. "'\n")
				end
			end
		end
	end

	return bits, labels
end

-- playername: подстановка для {player}; на сервере nil -> "player"
local function CompileScene(id, def, playername)
	local errctx = "сцена '" .. tostring(id) .. "'"
	local scene = {
		id = id,
		once = def.once ~= false,
		priority = def.priority or 0,
		gate = def.gate,
		-- стандартный контракт диспетчера: сцены по умолчанию живут в баре;
		-- специальная сцена может задать map строкой или таблицей имён карт
		map = def.map or "jazz_bar",
		actors = def.actors or {},
		shots = def.shots or {},
		params = def.params or {},
		bits = {},
		labels = {},
	}

	local subst = playername or "player"

	if def.lanes then
		-- реактивный формат: массив независимых цепочек битов
		scene.lanes = {}
		for li, lanedef in ipairs(def.lanes) do
			local bits, labels = compileFlow(lanedef.flow, errctx .. " лайн " .. li, subst, scene.actors, scene.shots)
			scene.lanes[li] = { bits = bits, labels = labels }
		end
	else
		scene.bits, scene.labels = compileFlow(def.flow, errctx, subst, scene.actors, scene.shots)
	end

	return scene
end
CS.CompileScene = CompileScene

-- Точка регистрации: вызывается из файлов сцен
function SCENE(id, def)
	if CS.Scenes[id] then
		ErrorNoHalt("[Cutscene] дубль сцены '" .. tostring(id) .. "', перезаписываю\n")
	end
	local playername = CLIENT and IsValid(LocalPlayer()) and LocalPlayer():Nick() or nil
	local ok, scene = pcall(CompileScene, id, def, playername)
	if ok then
		CS.Scenes[id] = scene
	else
		ErrorNoHalt("[Cutscene] ошибка компиляции '" .. tostring(id) .. "': " .. tostring(scene) .. "\n")
	end
end
