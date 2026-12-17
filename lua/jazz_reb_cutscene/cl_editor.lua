-- =============================================
-- [Cutscene] Редактор сцен — ядро (client, dev)
-- =============================================
-- M4 полный: состояние проекта сцены, свободная камера, библиотека
-- ассетов, API актёров/шотов/битов, сериализация проекта, экспорт в
-- DSL-файл сцены, превью-прогон через основной рантайм, undo.
-- UI живёт в cl_editor_ui.lua и дёргает только это API.
--
-- Режим мыши: кликер включён всё время (модель PAC3) — курсор виден,
-- клики работают и по панелям, и в мир. Обзор камеры — зажатая ПКМ,
-- полёт WASD, переключателей режимов нет. Ввод камеры глушится, пока
-- фокус в текстовом поле — чтобы в поля можно было печатать.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene

CS.Editor = CS.Editor or {}
local ED = CS.Editor

ED.active = ED.active or false
ED.actors = ED.actors or {}   -- name -> { ent, model, skin, npcname, displayname, svc? }
-- svc = "whitedoor" — дверь-актёр: живёт в общем пуле как обычный актёр
-- (выбор/гизмо/поля те же), но спавнится не из библиотеки, а из
-- whitedoor-клипа ивент-дорожки и не сериализуется как актёр — данные
-- позы живут в клипе, энтити-прокси только ручка для гизмо/пикинга.
ED.shots = ED.shots or {}     -- name -> { pos, ang, fov }
ED.flow = ED.flow or {}       -- массив битов (plain tables, DSL-форма)
ED.meta = ED.meta or { id = "new_scene", once = true, priority = 0, gatecode = "" }
ED.camfov = ED.camfov or 75
ED.previewing = ED.previewing or false

-- кейфрейм-таймлайн (блендер-модель): у актёра keys — массив
-- { time, pos, ang, scale, anim } отсортированный по time.
ED.playhead = ED.playhead or 0               -- текущее время курсора таймлайна, сек
ED.playing = ED.playing or false            -- идёт ли воспроизведение
ED.timelength = ED.timelength or 30          -- видимая длина шкалы, сек

-- ---------- библиотека ассетов ----------

-- коты смоделированы лёжа: живые npc стоят с pitch -90 (проверено
-- по jazz_cat в баре). basepitch — базовый наклон модели, yaw крутится
-- вокруг вертикали поверх него.
-- anims — пресет-пак из скриптов оригинала: общие жесты у всех,
-- ролевые — только у своих (жадность по частоте использования).
local COMMON_ANIMS = {
	"idle",
	"gesture_agree", "gesture_disagree", "gesture_confused", "gesture_shrug",
	"gesture_laugh", "gesture_anger", "gesture_exchange", "gesture_sweep",
	"gesture_shock", "gesture_clap", "gesture_sigh", "gesture_foldarms",
	"gesture_jab", "gesture_facepalm", "gesture_embarass",
	"pose_sit01", "pose_sit02", "pose_passedout", "pose_elegant",
}

ED.AssetLibrary = {
	{ key = "bar",    title = "Барменша",      model = "models/andy/bartender/cat_bartender.mdl", npcname = "npc_cat_bar",   displayname = "Барменша",     basepitch = -90,
		anims = { "gesture_washing", "gesture_dryhands", "bartender_search" } },
	{ key = "piano",  title = "Пианист",       model = "models/andy/pianist/cat_pianist.mdl",     npcname = "npc_cat_piano", displayname = "Пианист",      basepitch = -90,
		anims = { "pianist_drunk_idle", "pianist_drunk_to_player", "pianist_drunk_to_idle" } },
	{ key = "cello",  title = "Виолончелист",  model = "models/andy/cellist/cat_cellist.mdl",     npcname = "npc_cat_cello", displayname = "Виолончелист", basepitch = -90,
		anims = {} },
	{ key = "singer", title = "Певица",        model = "models/andy/singer/cat_singer.mdl",       npcname = "npc_cat_sing",  displayname = "Певица",       basepitch = -90,
		anims = { "singer_showshard", "singer_whistle", "singer_survey", "singer_crawl" } },
	{ key = "cat",    title = "Кот (базовый)", model = "models/andy/basecat/cat_all.mdl",         npcname = nil,             displayname = "Кот",         basepitch = -90,
		anims = {} },
	-- model здесь только fallback/превью: при спавне и в рантайме isplayer
	-- берёт актуальную модель локального игрока
	{ key = "player", title = "Игрок",         model = "models/player/kleiner.mdl",                npcname = nil,             displayname = "Игрок",      basepitch = 0,
		isplayer = true, anims = {} },
}

-- пресеты анимаций для актёра: ролевые его модели + общие жесты
function ED.AnimPresetsFor(name)
	local a = name and ED.actors[name]
	if not a then return COMMON_ANIMS end
	if a.isplayer then return {} end
	for _, asset in ipairs(ED.AssetLibrary) do
		if asset.model == a.model then
			local out = {}
			for _, v in ipairs(asset.anims or {}) do out[#out + 1] = v end
			for _, v in ipairs(COMMON_ANIMS) do out[#out + 1] = v end
			return out
		end
	end
	return COMMON_ANIMS
end

-- ---------- утилиты ----------

local function ensureEditorCamera()
	if isvector(ED.campos) and ED.camang then return true end
	local ply = LocalPlayer()
	if not IsValid(ply) then return false end
	ED.campos = ply:EyePos()
	ED.camang = ply:EyeAngles()
	return true
end
ED.EnsureCamera = ensureEditorCamera

local function eyeTrace()
	local tr = {}
	tr.start = ED.campos or LocalPlayer():EyePos()
	tr.endpos = tr.start + (ED.camang or LocalPlayer():EyeAngles()):Forward() * 4096
	tr.filter = { LocalPlayer() }
	for _, a in pairs(ED.actors) do
		if IsValid(a.ent) then table.insert(tr.filter, a.ent) end
	end
	return util.TraceLine(tr)
end
ED.EyeTrace = eyeTrace

-- кавычение строки для генерации Lua (в отличие от %q корректно
-- обрабатывает переводы строк и utf8 не ломает)
local function qstr(s)
	s = tostring(s or "")
	return '"' .. s:gsub('[\\"%c]', function(c)
		if c == '"' then return '\\"' end
		if c == '\\' then return '\\\\' end
		if c == '\n' then return '\\n' end
		if c == '\r' then return '\\r' end
		if c == '\t' then return '\\t' end
		return string.format('\\%d', string.byte(c))
	end) .. '"'
end
ED.qstr = qstr

-- ---------- сериализация таблиц в Lua ----------

local function serval(v, indent, out)
	local t = type(v)
	if t == "number" or t == "boolean" then
		out[#out + 1] = tostring(v)
	elseif t == "string" then
		out[#out + 1] = qstr(v)
	elseif t == "Vector" then
		out[#out + 1] = string.format("Vector(%.4f, %.4f, %.4f)", v.x, v.y, v.z)
	elseif t == "Angle" then
		out[#out + 1] = string.format("Angle(%.4f, %.4f, %.4f)", v.p, v.y, v.r)
	elseif t == "table" then
		out[#out + 1] = "{\n"
		local pad = string.rep("\t", indent + 1)
		-- целочисленные ключи по порядку, потом остальные по алфавиту
		local n = 0
		while v[n + 1] ~= nil do n = n + 1 end
		for i = 1, n do
			out[#out + 1] = pad
			serval(v[i], indent + 1, out)
			out[#out + 1] = ",\n"
		end
		local keys = {}
		for k in pairs(v) do
			if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then
				keys[#keys + 1] = k
			end
		end
		table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
		for _, k in ipairs(keys) do
			out[#out + 1] = pad
			if type(k) == "string" and string.match(k, "^[%a_][%w_]*$") then
				out[#out + 1] = k .. " = "
			else
				out[#out + 1] = "[" .. (type(k) == "string" and qstr(k) or tostring(k)) .. "] = "
			end
			serval(v[k], indent + 1, out)
			out[#out + 1] = ",\n"
		end
		out[#out + 1] = string.rep("\t", indent) .. "}"
	else
		out[#out + 1] = "nil"
	end
end

function ED.Serialize(tbl)
	local out = {}
	serval(tbl, 0, out)
	return table.concat(out)
end

function ED.Deserialize(text)
	if not text or text == "" then return nil end
	local fn = CompileString("return " .. text, "jazz_reb_cs_project", false)
	if not isfunction(fn) then return nil, fn end
	local ok, res = pcall(fn)
	if not ok then return nil, res end
	return res
end

-- ---------- актёры ----------

function ED.SpawnActor(name, mdl, meta)
	if not name or not mdl or name == "" then return false, "нужны имя и модель" end
	if ED.actors[name] and IsValid(ED.actors[name].ent) then ED.actors[name].ent:Remove() end
	local ent = ClientsideModel(mdl, RENDERGROUP_OPAQUE)
	if not IsValid(ent) then return false, "не удалось создать модель '" .. tostring(mdl) .. "'" end
	ent.JazzRebEditorActor = true
	local tr = eyeTrace()
	local pitch = (meta and meta.basepitch) or 0
	ent:SetPos(tr.HitPos)
	ent:SetAngles(Angle(pitch, (ED.camang or angle_zero).y + 180, 0))
	local skin = (meta and meta.skin) or 0
	ent:SetSkin(skin)
	if meta and meta.bodygroups then
		for idx, val in pairs(meta.bodygroups) do ent:SetBodygroup(idx, val) end
	end
	ent:Spawn()
	local idleseqname
	if meta and meta.isplayer then
		local idleok, idleseq = CS.ApplyPlayerIdle(ent)
		if idleok and idleseq then idleseqname = ent:GetSequenceName(idleseq) end
	elseif ent:LookupSequence("idle") >= 0 then
		idleseqname = "idle"
	end
	ED.actors[name] = {
		ent = ent, model = mdl, skin = skin,
		npcname = meta and meta.npcname,
		displayname = meta and meta.displayname,
		basepitch = pitch,
		scale = (meta and meta.scale) or 1,
		isplayer = meta and meta.isplayer or nil,
		idleseqname = idleseqname,
		homeseqname = ent:GetSequenceName(ent:GetSequence()),
		bodygroups = meta and meta.bodygroups or nil,
		-- домашняя (стартовая) поза трек-модели: то, где актёр стоит
		-- до первого move-клипа; move-цепочка симулируется от неё
		homepos = meta and meta.homepos or ent:GetPos(),
		homeang = meta and meta.homeang or ent:GetAngles(),
	}
	-- статичная база: актёр спавнится застывшим в кадре 0 idle —
	-- встроенная секвенция живёт только пока её играет аним-блок,
	-- иначе манекен (удобнее позировать, чем T-pose)
	do
		local seq = idleseqname and ent:LookupSequence(idleseqname) or -1
		if seq >= 0 then ent:ResetSequence(seq) end
		ent:SetCycle(0)
		ent:SetPlaybackRate(0)
	end
	if meta and meta.scale and meta.scale ~= 1 then
		ent:SetModelScale(meta.scale, 0.000001)
	end
	ED.selected = name
	-- у каждого актёра сцены минимум одна дорожка на таймлайне
	ED.EnsureActorTrack(name)
	return true
end

-- спавн из библиотеки: свободное имя key или keyN
function ED.SpawnFromLibrary(key)
	local asset
	for _, a in ipairs(ED.AssetLibrary) do
		if a.key == key then asset = a break end
	end
	if not asset then return false, "нет ассета '" .. tostring(key) .. "'" end
	local name = key
	local i = 2
	while ED.actors[name] do
		name = key .. i
		i = i + 1
	end
	local model, meta = asset.model, asset
	if asset.isplayer then
		meta = table.Copy(asset)
		local ply = LocalPlayer()
		if IsValid(ply) then
			model = ply:GetModel()
			meta.displayname = ply:Nick()
			meta.skin = ply:GetSkin()
			meta.bodygroups = {}
			for idx = 0, (ply:GetNumBodyGroups() or 0) - 1 do
				meta.bodygroups[idx] = ply:GetBodygroup(idx)
			end
		end
	end
	return ED.SpawnActor(name, model, meta)
end

-- спавн произвольного пропа из галереи: имя генерируется из файла модели,
-- basepitch нулевой (кошачья лёжа-compensation к пропам не относится)
function ED.SpawnPropActor(mdl)
	local base = string.GetFileFromFilename(mdl) or "prop"
	base = string.gsub(base, "%.mdl$", "")
	base = string.gsub(base, "[^%w_]", "")
	if base == "" then base = "prop" end
	local name = base
	local i = 2
	while ED.actors[name] do
		name = base .. i
		i = i + 1
	end
	return ED.SpawnActor(name, mdl, { displayname = base })
end

-- ---------- скан всех моделей контента для галереи пропов ----------
-- рекурсивный обход models/ всего смонтированного (hl2/css/tf2/аддоны —
-- то, что видит Q-menu). Дерево огромное, поэтому обход чанкуется по
-- директориям в таймере, иначе скан фризил бы кадр. Результат кешируется
-- в ED.PropScan — повторные открытия галереи мгновенные.
ED.PropScan = ED.PropScan or { state = "idle", list = {} }

function ED.ScanPropModels()
	local st = ED.PropScan
	if st.state ~= "idle" then return end
	st.state = "scanning"
	st.list = {}
	local queue = { "models" }
	local inqueue = { models = true }
	JazzReb.Sched.Every("JazzReb_CS_PropScan", 0.02, function()
		local budget = 8
		while budget > 0 and #queue > 0 do
			local dir = table.remove(queue, 1)
			budget = budget - 1
			local files, dirs = file.Find(dir .. "/*", "GAME")
			for _, f in ipairs(files or {}) do
				if string.EndsWith(f, ".mdl") then
					st.list[#st.list + 1] = dir .. "/" .. f
				end
			end
			for _, d in ipairs(dirs or {}) do
				local sub = dir .. "/" .. d
				if not inqueue[sub] then
					inqueue[sub] = true
					queue[#queue + 1] = sub
				end
			end
		end
		if #queue == 0 then
			JazzReb.Sched.Remove("JazzReb_CS_PropScan")
			table.sort(st.list)
			st.state = "done"
			hook.Run("JazzReb_CS_PropScanDone")
		end
	end)
end

function ED.DeleteActor(name)
	local a = ED.actors[name]
	if a and a.svc == "whitedoor" then
		-- дверь-актёр — проекция ивент-клипов: её удаление = удаление
		-- всех whitedoor-клипов этого doorid, иначе SyncDoorActors
		-- воскресил бы её обратно на следующем же тике
		for _, tr in ipairs(ED.tracks) do
			if tr.kind == "map" then
				for i = #tr.clips, 1, -1 do
					local c = tr.clips[i]
					if c.type == "whitedoor" and (c.doorid or "door") == a.doorid then
						table.remove(tr.clips, i)
						if ED.selclip and ED.selclip.clip == c.id then ED.selclip = nil end
					end
				end
			end
		end
	end
	if a and IsValid(a.ent) then a.ent:Remove() end
	ED.actors[name] = nil
	if ED.selected == name then ED.selected = nil end
	if ED.selactors then ED.selactors[name] = nil end
	-- дорожки актёра уходят вместе с ним: клипы без актёра — мусор
	for i = #ED.tracks, 1, -1 do
		if ED.tracks[i].kind == "actor" and ED.tracks[i].actor == name then
			ED.DeleteTrack(ED.tracks[i].id)
		end
	end
end

-- ---------- двери-актёры (whitedoor в общем пуле) ----------
-- У каждой белой двери ивент-дорожек есть запись в ED.actors с
-- невидимым ClientsideModel-прокси: через неё работает штатный
-- конвейер актёров — пикинг в мире, гизмо move/rotate/scale, хоткеи
-- G/R/S, поля трансформа в панели — всё пишет в энтити, а SyncDoorActors
-- каждый тик сносит изменения обратно в клипы. Поза клипа — источник
-- правды: изменённый снаружи (инспектор/undo/загрузка) клип тянет
-- прокси за собой. Направление синка определяется сравнением с
-- прошлым тиком (a._pos/_ang/_scale), поэтому гизмо и инспектор не
-- дерутся за одно значение.
local DOOR_PROXY_MDL = "models/props_c17/door01_left.mdl"

local function doorActorName(doorid)
	local name = tostring(doorid or "door")
	local a = ED.actors[name]
	if a and a.svc ~= "whitedoor" then name = "wd_" .. name end
	return name
end

local function ensureDoorProxy(name, c)
	local a = ED.actors[name]
	if a and not IsValid(a.ent) then
		ED.actors[name] = nil
		a = nil
	end
	if a then return a end
	local ent = ClientsideModel(DOOR_PROXY_MDL, RENDERGROUP_OPAQUE)
	if not IsValid(ent) then return nil end
	ent.JazzRebEditorActor = true
	ent:Spawn()
	-- прокси невидим: визуал двери — белый слеб cl_whitedoor, энтити —
	-- только рамка для пикинга (OBB) и точка орджина гизмо
	ent:SetNoDraw(true)
	a = {
		ent = ent, model = DOOR_PROXY_MDL, skin = 0,
		svc = "whitedoor", doorid = c.doorid,
		displayname = "Белая дверь",
		scale = c.scale or 1,
		homepos = isvector(c.pos) and Vector(c.pos) or Vector(0, 0, 0),
		homeang = c.ang and Angle(c.ang) or Angle(0, 0, 0),
	}
	ED.actors[name] = a
	return a
end

function ED.SyncDoorActors()
	-- whitedoor-клипы по doorid; primary — самый ранний клип двери
	-- (его поза = «домашняя» поза двери), выбранный клип перекрывает
	local doors = {}
	for _, tr in ipairs(ED.tracks or {}) do
		if tr.kind == "map" then
			for _, c in ipairs(tr.clips or {}) do
				if c.type == "whitedoor" then
					local id = c.doorid or "door"
					local d = doors[id]
					if not d then
						d = { clip = c, clips = {} }
						doors[id] = d
					end
					d.clips[#d.clips + 1] = c
					if (c.start or 0) < (d.clip.start or 0) then d.clip = c end
				end
			end
		end
	end
	local selc = ED.SelectedClip()
	if selc and selc.type == "whitedoor" then
		local d = doors[selc.doorid or "door"]
		if d then d.clip = selc end
	end

	for id, d in pairs(doors) do
		local name = doorActorName(id)
		local a = ensureDoorProxy(name, d.clip)
		if a then
			local c = d.clip
			a.doorid = id
			a.doorclip = c
			-- прокси навсегда невидим: самолечение от любых мест, которые
			-- могли бы развернуть его как обычного актёра
			if not a.ent:GetNoDraw() then a.ent:SetNoDraw(true) end
			-- клик по whitedoor-клипу на таймлайне выбирает и его дверь:
			-- гизмо сразу на ней, инспектор остаётся на клипе
			if selc == c then ED.selected = name end
			local cs = c.scale or 1
			-- смена ведущего клипа (выбрали другой клип этой же двери):
			-- поза энтити устарела — побеждает поза клипа, иначе старый
			-- трансформ прокси записался бы во все клипы двери
			local clipchanged = a._drivenclip ~= c
				or (c.pos ~= nil) ~= (a._pos ~= nil)
				or (c.pos and a._pos and c.pos ~= a._pos)
				or (c.ang ~= nil) ~= (a._ang ~= nil)
				or (c.ang and a._ang and c.ang ~= a._ang)
				or cs ~= (a._scale or 1)
			if clipchanged then
				if c.pos then a.ent:SetPos(c.pos) end
				if c.ang then a.ent:SetAngles(c.ang) end
				a.scale = cs
				a.ent:SetModelScale(cs, 0.0001)
			else
				local p, an = a.ent:GetPos(), a.ent:GetAngles()
				if p ~= c.pos or an ~= c.ang or (a.scale or 1) ~= cs then
					-- одна дверь = одно место: драг пишет позу во ВСЕ
					-- клипы doorid (повторные появления двери — там же)
					for _, oc in ipairs(d.clips) do
						oc.pos = Vector(p)
						oc.ang = Angle(an)
						oc.scale = a.scale or 1
					end
					c.pos, c.ang, c.scale = Vector(p), Angle(an), a.scale or 1
				end
			end
			a._drivenclip = c
			-- _pos/_ang — КОПИИ: инспектор может заменить вектор целиком,
			-- сравнение ссылкой на один и тот же объект перемены бы не ловило
			a._pos = c.pos and Vector(c.pos) or nil
			a._ang = c.ang and Angle(c.ang) or nil
			a._scale = c.scale or 1
			-- домашняя поза = поза клипа: EvaluateTracks ставит каждого
			-- актёра в homepos каждый прогон, иначе скраб отбивал бы дверь
			a.homepos = a._pos and Vector(a._pos) or a.homepos
			a.homeang = a._ang and Angle(a._ang) or a.homeang
		end
	end

	-- приборка: актёр без клипов или под чужим именем (освободилось
	-- каноническое) умирает — при живом doorid его переведут на новое имя
	for name, a in pairs(ED.actors) do
		if a.svc == "whitedoor" then
			local keep = doors[a.doorid or ""] and doorActorName(a.doorid) == name
			if not keep then
				if IsValid(a.ent) then a.ent:Remove() end
				ED.actors[name] = nil
				if ED.selected == name then ED.selected = nil end
				if ED.selactors then ED.selactors[name] = nil end
			end
		end
	end
end

function ED.MoveSelected()
	local a = ED.selected and ED.actors[ED.selected]
	if not a or not IsValid(a.ent) then return false end
	local tr = eyeTrace()
	a.ent:SetPos(tr.HitPos)
	return true
end

function ED.SetYaw(deg)
	local a = ED.selected and ED.actors[ED.selected]
	if not a or not IsValid(a.ent) then return false end
	local ang = a.ent:GetAngles()
	ang.y = deg
	a.ent:SetAngles(ang)
	return true
end

function ED.PlayAnim(name, seqname)
	local a = name and ED.actors[name]
	if not a or not IsValid(a.ent) then return false, "нет актёра" end
	local seq = a.ent:LookupSequence(seqname or "idle")
	if seq < 0 then return false, "нет секвенции '" .. tostring(seqname) .. "'" end
	a.ent:SetPlaybackRate(1) -- явное «играть аним» размораживает кадр
	a.ent:ResetSequence(seq)
	a.ent:SetCycle(0)
	return true
end

function ED.SetSkin(name, k)
	local a = name and ED.actors[name]
	if not a or not IsValid(a.ent) then return false end
	a.ent:SetSkin(k)
	a.skin = k
	return true
end

function ED.ActorSequenceList(name)
	local a = name and ED.actors[name]
	if not a or not IsValid(a.ent) then return {} end
	return a.ent:GetSequenceList() or {}
end

-- ---------- кейфрейм-таймлайн ----------

local function sortKeys(a)
	table.sort(a.keys, function(x, y) return x.time < y.time end)
end

-- ключ актёра на времени time (в пределах eps) или nil
function ED.KeyAt(name, time, eps)
	local a = name and ED.actors[name]
	if not a or not a.keys then return nil end
	eps = eps or 0.06
	for _, k in ipairs(a.keys) do
		if math.abs(k.time - time) <= eps then return k end
	end
	return nil
end

local function boneNamesInKeys(a)
	local names = {}
	for _, k in ipairs(a.keys or {}) do
		for bone in pairs(k.bones or {}) do names[bone] = true end
	end
	return names
end

-- снимок текущих manipulate-offsets актёра. Включаем и кости из прошлых
-- ключей, даже если сейчас они нейтральны: это явный reset при переходе.
function ED.CaptureBonePose(a, extra)
	local ent = a and a.ent
	if not IsValid(ent) then return nil end
	ent:SetupBones()
	local include = boneNamesInKeys(a)
	if extra then for bone in pairs(extra) do include[bone] = true end end
	local actorname
	for n, cand in pairs(ED.actors or {}) do
		if cand == a then actorname = n break end
	end
	if actorname and ED.ActorTracks then
		for _, tr in ipairs(ED.ActorTracks(actorname)) do
			for _, c in ipairs(tr.clips or {}) do
				if c.type == "anim" and c.keys then
					for _, k in ipairs(c.keys) do
						for bone in pairs(k.bones or {}) do include[bone] = true end
					end
				end
			end
		end
	end
	for i = 0, (ent:GetBoneCount() or 0) - 1 do
		local p = ent:GetManipulateBonePosition(i)
		local an = ent:GetManipulateBoneAngles(i)
		local s = ent:GetManipulateBoneScale(i)
		local j = ent:GetManipulateBoneJiggle(i)
		if (p and p:LengthSqr() > 0.000001) or (an and (an.p ~= 0 or an.y ~= 0 or an.r ~= 0))
			or (s and (s.x ~= 1 or s.y ~= 1 or s.z ~= 1)) or (j and j ~= 0) then
			local name = ent:GetBoneName(i)
			if name and name ~= "" then include[name] = true end
		end
	end
	if not next(include) then return nil end

	local out = {}
	for i = 0, (ent:GetBoneCount() or 0) - 1 do
		local name = ent:GetBoneName(i)
		if name and include[name] then
			local e = {}
			local p = ent:GetManipulateBonePosition(i)
			local an = ent:GetManipulateBoneAngles(i)
			local s = ent:GetManipulateBoneScale(i)
			local j = ent:GetManipulateBoneJiggle(i)
			if p and p:LengthSqr() > 0.000001 then e.p = Vector(p.x, p.y, p.z) end
			if an and (an.p ~= 0 or an.y ~= 0 or an.r ~= 0) then e.a = Angle(an.p, an.y, an.r) end
			if s and (s.x ~= 1 or s.y ~= 1 or s.z ~= 1) then e.s = Vector(s.x, s.y, s.z) end
			if j and j ~= 0 then e.j = j end
			-- keyframed-кость не должна джиглить: физика дралась бы с ключами
			-- каждый кадр. Поза без явного j получает force-disable автоматом;
			-- осознанный jiggle (j=1 через boneset) пользовательским решением живёт
			if not e.j and (e.p or e.a or e.s) then e.j = 2 end
			out[name] = e -- пустая entry тоже значима: вернуть кость в нейтраль
		end
	end
	return out
end

-- записать/обновить ключ актёра на времени time из текущей позы энтити.
-- anim — секвенция: если не передана, наследуется с прошлого ключа.
function ED.SetKey(name, time, anim)
	local a = name and ED.actors[name]
	if not a or not IsValid(a.ent) then return false, "нет актёра" end
	a.keys = a.keys or {}
	local k = ED.KeyAt(name, time)
	if not k then
		k = { time = time }
		a.keys[#a.keys + 1] = k
	end
	k.pos = a.ent:GetPos()
	k.ang = a.ent:GetAngles()
	k.scale = a.scale or 1
	k.bones = ED.CaptureBonePose(a)
	if anim ~= nil then
		k.anim = anim ~= "" and anim or nil
	elseif k.anim == nil then
		-- наследуем анимацию ближайшего ключа слева
		local best, bestt = nil, -1
		for _, o in ipairs(a.keys) do
			if o ~= k and o.anim and o.time <= time and o.time > bestt then
				best, bestt = o.anim, o.time
			end
		end
		k.anim = best
	end
	sortKeys(a)
	return true
end

function ED.DeleteKey(name, time)
	local a = name and ED.actors[name]
	if not a or not a.keys then return false end
	for i, k in ipairs(a.keys) do
		if math.abs(k.time - time) <= 0.06 then
			table.remove(a.keys, i)
			return true
		end
	end
	return false
end

-- ---------- кейфреймы на anim-клипе (Blender-like action) ----------
-- c.keys — массив { time, pos, ang, bones }; time локальный внутри
-- блока (0..dur). Вне диапазона клипа ключи не действуют; пока клип
-- активен, ключи перекрывают позу/кости этого актёра.
-- Секвенция клипа продолжает играть базовым слоем под ключами.

local function sortAnimKeys(c)
	table.sort(c.keys, function(x, y) return x.time < y.time end)
end

function ED.AnimKeyAt(c, time, eps)
	eps = eps or 0.06
	if not c or not c.keys then return nil end
	for _, k in ipairs(c.keys) do
		if math.abs(k.time - time) <= eps then return k end
	end
	return nil
end

-- захват текущей позы актёра (pos/ang/кости) в ключ клипа на локальном
-- времени ltime; ключ на этом времени (±0.06с) перезаписывается
function ED.AnimClipSetKey(c, a, ltime)
	if not c or not a or not IsValid(a.ent) then return false end
	c.keys = c.keys or {}
	ltime = math.Clamp(ltime or 0, 0, math.max(c.dur or 0, 0))
	local k = ED.AnimKeyAt(c, ltime)
	if not k then
		k = { time = ltime }
		c.keys[#c.keys + 1] = k
	end
	k.time = ltime
	k.pos = a.ent:GetPos()
	k.ang = a.ent:GetAngles()
	-- кости, задействованные в других ключах этого клипа, захватываются
	-- всегда: иначе возврат кости в нейтраль не писал бы reset-entry,
	-- и в интерполяции она залипала бы в позе прошлого ключа навсегда
	local incl = {}
	for _, o in ipairs(c.keys) do
		for bone in pairs(o.bones or {}) do incl[bone] = true end
	end
	k.bones = ED.CaptureBonePose(a, incl)
	sortAnimKeys(c)
	return true
end

function ED.AnimClipDeleteKey(c, ltime)
	if not c or not c.keys then return false end
	for i, k in ipairs(c.keys) do
		if math.abs(k.time - ltime) <= 0.06 then
			table.remove(c.keys, i)
			return true
		end
	end
	return false
end

-- интерполяция ключей клипа на локальном времени lt: clamp по краям,
-- линейная между ключами — как у legacy-ключей актёра.
function ED.EvalAnimKeys(c, lt)
	local keys = c.keys
	if not keys or #keys == 0 then return nil end
	if #keys == 1 or lt <= keys[1].time then
		local k = keys[1]
		return k.pos, k.ang, k.bones
	end
	if lt >= keys[#keys].time then
		local k = keys[#keys]
		return k.pos, k.ang, k.bones
	end
	for i = 1, #keys - 1 do
		local k1, k2 = keys[i], keys[i + 1]
		if lt >= k1.time and lt <= k2.time then
			local span = k2.time - k1.time
			local f = span > 0 and (lt - k1.time) / span or 0
			local pos = k1.pos and k2.pos and LerpVector(f, k1.pos, k2.pos) or k1.pos or k2.pos
			local ang = k1.ang and k2.ang and LerpAngle(f, k1.ang, k2.ang) or k1.ang or k2.ang
			local bones = nil
			if k1.bones or k2.bones then bones = CS.LerpBoneMap(k1.bones, k2.bones, f) end
			return pos, ang, bones
		end
	end
	local k = keys[#keys]
	return k.pos, k.ang, k.bones
end

-- активный кейфрейм-клип актёра на мировом времени t: anim-клип с
-- ключами, чей диапазон [start, start+dur] содержит t. При пересечении
-- нескольких побеждает более поздний — как ступенчатая семантика anim.
function ED.ActiveKeyanimClip(name, t)
	local best
	for _, tr in ipairs(ED.ActorTracks(name)) do
		for _, c in ipairs(tr.clips) do
			if c.type == "anim" and c.keys and #c.keys > 0 then
				local st = c.start or 0
				local en = st + math.max(c.dur or 0, 0)
				if t >= st and t <= en and (not best or st > (best.start or 0)) then
					best = c
				end
			end
		end
	end
	return best
end

-- интерполированная поза актёра на времени t.
-- До первого ключа и после последнего — кламп на крайнюю позу.
local function evalKeys(a, t)
	local keys = a.keys
	if not keys or #keys == 0 then return nil end
	if #keys == 1 or t <= keys[1].time then
		local k = keys[1]
		return k.pos, k.ang, k.scale, k.anim, k.bones, k
	end
	if t >= keys[#keys].time then
		local k = keys[#keys]
		return k.pos, k.ang, k.scale, k.anim, k.bones, k
	end
	for i = 1, #keys - 1 do
		local k1, k2 = keys[i], keys[i + 1]
		if t >= k1.time and t <= k2.time then
			local span = k2.time - k1.time
			local f = span > 0 and (t - k1.time) / span or 0
			local pos = LerpVector(f, k1.pos, k2.pos)
			local ang = LerpAngle(f, k1.ang, k2.ang)
			local scale = Lerp(f, k1.scale or 1, k2.scale or 1)
			-- анимация — ступенчатая: последний ключ с anim слева от t
			local anim = k1.anim
			if k2.anim and t >= k2.time - 0.001 then anim = k2.anim end
			local bones = nil
			if k1.bones or k2.bones then bones = CS.LerpBoneMap(k1.bones, k2.bones, f) end
			return pos, ang, scale, anim, bones, k1
		end
	end
	local k = keys[#keys]
	return k.pos, k.ang, k.scale, k.anim, k.bones, k
end

-- bone-manipulations перзистентны на живой редакторской энтити: кости,
-- которые таймлайн больше не позирует, надо явно вернуть в нейтраль.
local function applyEditorBones(a, bones)
	if not IsValid(a.ent) then return end
	local release = {}
	for bone in pairs(a._appliedbones or {}) do
		if not bones or not bones[bone] then release[bone] = {} end
	end
	if next(release) then CS.ApplyBonePose(a.ent, release) end
	if bones then CS.ApplyBonePose(a.ent, bones) end
	a._appliedbones = {}
	for bone in pairs(bones or {}) do a._appliedbones[bone] = true end
end

-- применить таймлайн-позы всех актёров на времени t.
-- trackanim — внутренний кэш последней применённой секвенции,
-- чтобы не дёргать ResetSequence каждый кадр.
function ED.EvaluateTimeline(t)
	ED._animcache = ED._animcache or {}
	for name, a in pairs(ED.actors) do
		if IsValid(a.ent) and (not a.keys or #a.keys == 0) and a._appliedbones then
			applyEditorBones(a, nil)
		end
		if IsValid(a.ent) and a.keys and #a.keys > 0 then
			local pos, ang, scale, anim, bones = evalKeys(a, t)
			if pos then
				a.ent:SetPos(pos)
				a.ent:SetAngles(ang)
				applyEditorBones(a, bones)
				if scale and scale ~= (a._appliedscale or 1) then
					a.ent:SetModelScale(scale, 0.000001)
					a._appliedscale = scale
					a.scale = scale
				end
				if anim and ED._animcache[name] ~= anim then
					local seq = a.ent:LookupSequence(anim)
					if seq and seq >= 0 then
						a.ent:SetPlaybackRate(1)
						a.ent:ResetSequence(seq)
						a.ent:SetCycle(0)
					end
					ED._animcache[name] = anim
				elseif not anim and ED._animcache[name] then
					-- аним-блок кончился → назад в статичный кадр 0 idle
					local seq = a.ent:LookupSequence(a.idleseqname or "idle")
					if seq and seq >= 0 then
						a.ent:ResetSequence(seq)
						a.ent:SetCycle(0)
					end
					a.ent:SetPlaybackRate(0)
					ED._animcache[name] = nil
				end
			end
		end
	end
end

-- старт/стоп воспроизведения таймлайна
function ED.TimelinePlay()
	if ED.playing then
		ED.playing = false
	else
		ED.playing = true
		ED._playstart = CurTime()
		ED._playbase = ED.playhead
		-- новый прогон с начала таймлайна: мир возвращается в исходное,
		-- иначе одноразовые дропы видны только в первом запуске.
		-- резюм после паузы (playhead не у нуля) мир НЕ трогает
		if ED.playhead < 0.05 then
			ED._mapfired = {}
			net.Start("jazz_reb_cs_mapreset")
			net.SendToServer()
		end
	end
end

-- стрельба mapaction-клипами при прямом ходе playhead: каждый клип —
-- один раз за прогон (сет _mapfired), скраббинг сюда не попадает
function ED.FireMapClips(t0, t1)
	ED._mapfired = ED._mapfired or {}
	for _, tr in ipairs(ED.tracks or {}) do
		if tr.kind == "map" then
			for _, c in ipairs(tr.clips or {}) do
				local st = c.start or 0
				-- только серверные mapaction: whitedoor — клиентский эффект,
				-- его играет EvaluateTracks, без фильтра улетал бы пустой action
				if c.type == "mapaction" and st >= t0 and st <= t1 and not ED._mapfired[c] then
					ED._mapfired[c] = true
					net.Start("jazz_reb_cs_mapact")
					net.WriteString("_editor_preview")
					net.WriteString(c.action or "")
					net.SendToServer()
				end
			end
		end
	end
end

function ED.TimelineStop()
	ED.playing = false
	ED.playhead = 0
	ED.EvaluateTracks(0)
end

function ED.ScrubTo(t)
	ED.playhead = math.max(0, math.min(t or 0, ED.timelength or 0))
	if ED.playing then
		ED._playstart = CurTime()
		ED._playbase = ED.playhead
	end
	ED.EvaluateTracks(ED.playhead)
end

-- конец таймлайна: конец самого позднего клипа (плюс legacy-ключи,
-- если такие ещё не сконвертированы). Нужен для длины шкалы/превью.
function ED.TimelineEnd()
	local mx = 0
	for _, tr in ipairs(ED.tracks) do
		for _, c in ipairs(tr.clips) do
			mx = math.max(mx, (c.start or 0) + (c.dur or 0))
		end
	end
	for _, a in pairs(ED.actors) do
		if a.keys and #a.keys > 0 then
			mx = math.max(mx, a.keys[#a.keys].time)
		end
	end
	return mx
end

-- конвертация ключей в поток битов: move асинхронный, поэтому
-- движения разных актёров идут параллельно. Для каждого актёра:
-- в момент ключа i запускается move к ключу i+1 с dur разницы.
-- Стартовая поза ставится мгновенным move dur=0 на время 0.
-- Между событиями — wait дельт; конец — финальный wait до конца шкалы.
function ED.TimelineToBits()
	local events = {} -- time -> { moves = {}, anims = {} }
	local function evat(t)
		events[t] = events[t] or { moves = {}, anims = {}, bones = {} }
		return events[t]
	end
	for name, a in pairs(ED.actors) do
		if a.keys and #a.keys > 0 then
			local ks = a.keys
			-- мгновенная установка первой позы в нуле
			local e0 = evat(0)
			table.insert(e0.moves, { actor = name, pos = ks[1].pos, ang = ks[1].ang, dur = 0, ease = "linear" })
			if ks[1].bones and next(ks[1].bones) then
				table.insert(e0.bones, { actor = name, bones = CS.CopyBoneMap(ks[1].bones), dur = 0, ease = "linear" })
			end
			if ks[1].anim then table.insert(e0.anims, { actor = name, seq = ks[1].anim }) end
			for i = 1, #ks - 1 do
				local k1, k2 = ks[i], ks[i + 1]
				local e = evat(k1.time)
				table.insert(e.moves, {
					actor = name, pos = k2.pos, ang = k2.ang,
					dur = math.max(k2.time - k1.time, 0.01),
					ease = "linear",
				})
				if k2.bones and next(k2.bones) then
					table.insert(e.bones, {
						actor = name, bones = CS.CopyBoneMap(k2.bones),
						dur = math.max(k2.time - k1.time, 0.01), ease = "linear",
					})
				end
				if k2.anim and k2.anim ~= k1.anim then
					local e2 = evat(k2.time)
					table.insert(e2.anims, { actor = name, seq = k2.anim })
				end
			end
		end
	end
	local times = {}
	for t in pairs(events) do times[#times + 1] = t end
	table.sort(times)
	local bits = {}
	local prev = 0
	for _, t in ipairs(times) do
		if t - prev > 0.01 then
			table.insert(bits, { type = "wait", dur = t - prev })
		end
		for _, m in ipairs(events[t].moves) do
			m.type = "move"
			table.insert(bits, m)
		end
		for _, bp in ipairs(events[t].bones) do
			bp.type = "bonepose"
			table.insert(bits, bp)
		end
		for _, an in ipairs(events[t].anims) do
			an.type = "anim"
			table.insert(bits, an)
		end
		prev = t
	end
	local tail = ED.TimelineEnd() - prev
	if tail > 0.01 then
		table.insert(bits, { type = "wait", dur = tail })
	end
	return bits
end

-- ---------- треки: capcut-модель клипов на дорожках ----------
-- ED.tracks — массив дорожек:
--   { id, kind="actor"|"camera"|"audio", actor=имя|nil, name=отображаемое,
--     clips = { { id, type, start, dur, ...типо-поля } } }
-- Клип actor-дорожки: anim/say/skin/wait; camera: cam/cammove/camfov;
-- audio: snd/bgm/bgmstop. dur — длина полосы на дорожке; у cammove/
-- camfov это ещё и реальная длительность интерполяции, у say —
-- оценка длительности реплики для конца таймлайна, у мгновенных типов —
-- чисто визуальная ширина блока.
-- Компиляция в поток — ED.TracksToBits; скраббинг-превью — ED.EvaluateTracks.

ED.tracks = ED.tracks or {}
ED.nexttrackid = ED.nexttrackid or 1
ED.nextclipid = ED.nextclipid or 1
ED.seltrack = ED.seltrack or nil   -- id выбранной дорожки
ED.selclip = ED.selclip or nil     -- { track = id, clip = id }

-- допустимые типы клипов по kind дорожки
-- wait (пауза) живёт на любой дорожке: в режиме цепочки зазоров нет,
-- тишина внутри лайна выражается явным блоком
ED.TrackClipTypes = {
	actor = { "anim", "playanim", "say", "skin", "wait" },
	camera = { "cam", "cammove", "camfov", "wait" },
	audio = { "snd", "bgm", "bgmstop", "wait" },
	map = { "mapaction", "whitedoor", "wait" },
}

function ED.ClipTypeAllowed(kind, ctype)
	for _, t in ipairs(ED.TrackClipTypes[kind] or {}) do
		if t == ctype then return true end
	end
	return false
end

function ED.TrackById(id)
	for _, tr in ipairs(ED.tracks) do
		if tr.id == id then return tr end
	end
	return nil
end

-- позиция вставки новой дорожки: актёрские стакаются за последней
-- дорожкой ТОГО ЖЕ актёра (линии одного актёра всегда сгруппированы,
-- внутри группы — по времени добавления), прочие — в конец списка
local function trackInsertPos(kind, actor)
	if kind == "actor" and actor then
		local pos
		for i, t in ipairs(ED.tracks) do
			if t.kind == "actor" and t.actor == actor then pos = i + 1 end
		end
		if pos then return pos end
	end
	return #ED.tracks + 1
end

function ED.AddTrack(kind, actor, name)
	local tr = {
		id = ED.nexttrackid,
		kind = kind,
		actor = actor,
		name = name or (kind == "actor" and tostring(actor) or kind == "camera" and "Камера" or kind == "map" and "Ивенты" or "Звук"),
		clips = {},
	}
	ED.nexttrackid = ED.nexttrackid + 1
	table.insert(ED.tracks, trackInsertPos(kind, actor), tr)
	ED.seltrack = tr.id
	return tr
end

function ED.DuplicateTrack(id)
	local src = ED.TrackById(id)
	if not src then return nil end
	-- глубокая копия клипов со свежими id, иначе два клипа разделят судьбу
	local copy = {
		id = ED.nexttrackid,
		kind = src.kind,
		actor = src.actor,
		-- актёрские линии называются одинаково по актёру — дубль не исключение
		name = src.kind == "actor" and src.name or (src.name or "?") .. " копия",
		clips = {},
	}
	ED.nexttrackid = ED.nexttrackid + 1
	for _, c in ipairs(src.clips) do
		local nc = table.Copy(c)
		nc.id = ED.nextclipid
		ED.nextclipid = ED.nextclipid + 1
		copy.clips[#copy.clips + 1] = nc
	end
	-- актёрский дубль стакается в группу актёра (за последней его линией),
	-- прочие — сразу за исходной дорожкой
	if copy.kind == "actor" and copy.actor then
		table.insert(ED.tracks, trackInsertPos(copy.kind, copy.actor), copy)
	else
		for i, tr in ipairs(ED.tracks) do
			if tr.id == id then
				table.insert(ED.tracks, i + 1, copy)
				break
			end
		end
	end
	ED.seltrack = copy.id
	return copy
end

function ED.DeleteTrack(id)
	for i, tr in ipairs(ED.tracks) do
		if tr.id == id then
			table.remove(ED.tracks, i)
			if ED.seltrack == id then ED.seltrack = nil end
			if ED.selclip and ED.selclip.track == id then ED.selclip = nil end
			return true
		end
	end
	return false
end

-- все дорожки актёра в порядке следования
function ED.ActorTracks(name)
	local out = {}
	for _, tr in ipairs(ED.tracks) do
		if tr.kind == "actor" and tr.actor == name then out[#out + 1] = tr end
	end
	return out
end

-- первая дорожка актёра, при отсутствии — создаёт.
-- актёры-наследники старых проектов могут не иметь homepos:
-- фиксируем его разово при появлении первой дорожки, пока
-- превью-скраббинг не сдвинул энтити с позы спавна.
function ED.EnsureActorTrack(name)
	local a = ED.actors[name]
	if a and IsValid(a.ent) then
		if not a.homepos then a.homepos = a.ent:GetPos() end
		if not a.homeang then a.homeang = a.ent:GetAngles() end
	end
	local trs = ED.ActorTracks(name)
	if #trs > 0 then return trs[1] end
	return ED.AddTrack("actor", name)
end

-- дефолтные общие дорожки нового проекта
function ED.AddDefaultTracks()
	ED.AddTrack("camera")
	ED.AddTrack("audio")
	ED.seltrack = nil
end

function ED.FindClip(trackid, clipid)
	local tr = ED.TrackById(trackid)
	if not tr then return nil, nil end
	for i, c in ipairs(tr.clips) do
		if c.id == clipid then return c, i, tr end
	end
	return nil, nil, tr
end

function ED.SelectedClip()
	if not ED.selclip then return nil end
	return ED.FindClip(ED.selclip.track, ED.selclip.clip)
end

-- первый сохранённый шот проекта (для дефолтов клипов камеры)
local function firstShotName()
	local names = {}
	for n in pairs(ED.shots) do names[#names + 1] = n end
	table.sort(names)
	return names[1] or ""
end

-- дефолтная длина полосы по типу клипа
local CLIP_DEFAULT_DUR = {
	anim = 1, say = 2, skin = 0.2,
	cam = 0.5, cammove = 2, camfov = 1,
	snd = 1.5, bgm = 5, bgmstop = 1, wait = 1,
	whitedoor = 3,
}

-- anim-клип не должен рождаться с чужой/несуществующей секвенцией:
-- selectedAnim глобален для всех актёров, а у playermodel часто нет ни
-- cat-пресетов, ни буквального "idle". Берём выбранную только если она
-- есть у этой модели, иначе первый валидный пресет/первую секвенцию.
local function validAnimForActor(a, actorname)
	if a and IsValid(a.ent) then
		if ED.selectedAnim and a.ent:LookupSequence(ED.selectedAnim) >= 0 then return ED.selectedAnim end
		for _, seq in ipairs(ED.AnimPresetsFor(actorname) or {}) do
			if a.ent:LookupSequence(seq) >= 0 then return seq end
		end
		local list = a.ent:GetSequenceList() or {}
		for _, want in ipairs({ "idle", "idle_all_01", "cidle_all" }) do
			if a.ent:LookupSequence(want) >= 0 then return want end
		end
		for _, seq in ipairs(list) do
			if string.find(string.lower(seq), "idle", 1, true) then return seq end
		end
		if list[1] then return list[1] end
	end
	return ED.selectedAnim or "idle"
end

-- создать клип на дорожке. start по умолчанию — playhead.
-- ---------- режим цепочки (chainmode) ----------
-- В реактивной модели лайн — цепочка домино: следующий клип стартует
-- по завершении предыдущего, зазоры ничего не значат. Поэтому по
-- умолчанию блоки визуально упираются друг в друга: start каждого —
-- конец предыдущего. Позиции при этом остаются хранимыми полями
-- (компилятор needgate раскладывает по ним), но редактор поддерживает
-- их автоматически reflow после каждой мутации. Настройка chainmode
-- в мете проекта отключает это — свободное размещение для ручной
-- подгонки барьеров между лайнами.

-- chainmode — состояние редактора, а не проекта: при каждом открытии
-- редактора цепочка включена (см. OpenEditor), внутри сессии юзер может
-- выключить кнопкой «Цепь» для ручной подгонки барьеров
ED.chainmode = ED.chainmode ~= false

function ED.ChainMode()
	return ED.chainmode ~= false
end

-- эффективная ширина клипа в цепочке: реплика — производная оценка
-- от текста, остальные — своя длительность. Но блок никогда не
-- сжимается в точку: минимум CLIP_MIN_W секунды на шкале, чтобы в него
-- было комфортно целиться мышью. Реактивность от этого не страдает —
-- рантайм играет по событиям, а ширина слота лишь визуальный ориентир
local CLIP_MIN_W = 1.0
function ED.ClipEffDur(c)
	if c.type == "say" then
		return math.max(ED.EstimateSayDur(c.text or "", c.rate), CLIP_MIN_W)
	end
	return math.max(c.dur or 0, CLIP_MIN_W)
end

local function effDur(c)
	return ED.ClipEffDur(c)
end

-- перекладка лайна вплотную: порядок цепочки = порядок массива clips
-- (его задаёт драг-переупорядочивание), start вычисляются, не хранятся
-- самостоятельно. Возвращает true если что-то реально сдвинулось.
function ED.ReflowLane(tr)
	if not tr or not tr.clips then return end
	local pos = 0
	for _, c in ipairs(tr.clips) do
		c.start = pos
		pos = pos + effDur(c)
	end
end

function ED.ReflowAllLanes()
	if not ED.ChainMode() then return end
	for _, tr in ipairs(ED.tracks) do ED.ReflowLane(tr) end
end

function ED.AddClip(trackid, ctype, start)
	local tr = ED.TrackById(trackid)
	if not tr then return nil, "нет дорожки" end
	if not ED.ClipTypeAllowed(tr.kind, ctype) then return nil, "тип '" .. tostring(ctype) .. "' не живёт на дорожке " .. tr.kind end
	local a = tr.actor and ED.actors[tr.actor] or nil
	local c = {
		id = ED.nextclipid,
		type = ctype,
		start = math.max(0, start or ED.playhead or 0),
		dur = CLIP_DEFAULT_DUR[ctype] or 1,
	}
	ED.nextclipid = ED.nextclipid + 1
	if ctype == "anim" then
		c.seq = validAnimForActor(a, tr.actor)
		c.rate = 1
	elseif ctype == "playanim" then
		c.seq = validAnimForActor(a, tr.actor)
		c.rate = 1
		-- «плей-аним»: длина блока = реальной длительности секвенции —
		-- один проигрыш строго от начала до конца, синхрон с таймлайном
		local sid = a and IsValid(a.ent) and a.ent:LookupSequence(c.seq) or -1
		if sid >= 0 then
			local sd = a.ent:SequenceDuration(sid)
			if sd and sd > 0 then c.dur = sd end
		end
	elseif ctype == "say" then
		c.text = ""
	elseif ctype == "skin" then
		c.skin = a and a.ent and IsValid(a.ent) and a.ent:GetSkin() or 0
	elseif ctype == "cam" then
		c.shot = firstShotName()
	elseif ctype == "cammove" then
		c.shot = firstShotName()
		c.ease = "inout"
	elseif ctype == "camfov" then
		c.fov = ED.camfov or 70
	elseif ctype == "snd" then
		c.path = ""
	elseif ctype == "bgm" then
		c.path = ""
		c.vol = 1
	elseif ctype == "bgmstop" then
		c.fadeout = 1
	elseif ctype == "mapaction" then
		c.action = "drop_machine_panel"
	elseif ctype == "whitedoor" then
		-- белая дверь сразу встаёт в точку под прицелом камеры,
		-- плоскостью к оператору; двигается/вращается/скейлится гизмо
		-- при выбранном клипе, сторона «белого» — flip в инспекторе
		local trc = eyeTrace()
		c.doorid = "door1"
		c.pos = (trc and trc.Hit) and trc.HitPos or Vector(ED.campos or vector_origin)
		c.ang = Angle(0, (ED.camang or Angle(0, 0, 0)).y + 180, 0)
		c.from = 0
		c.to = 1
		c.ease = "inout"
		c.scale = 1
		c.clipradius = 200
		c.light = true
		c.roomw = 200
		c.roomd = 200
		c.roomh = 110
	end
	tr.clips[#tr.clips + 1] = c
	ED.seltrack = tr.id
	ED.selclip = { track = tr.id, clip = c.id }
	if ED.ChainMode() then ED.ReflowLane(tr) end
	return c
end

function ED.DeleteClip(trackid, clipid)
	local c, i, tr = ED.FindClip(trackid, clipid)
	if not c then return false end
	table.remove(tr.clips, i)
	if ED.selclip and ED.selclip.clip == clipid then ED.selclip = nil end
	if ED.ChainMode() then ED.ReflowLane(tr) end
	return true
end

function ED.DuplicateClip(trackid, clipid)
	local c, _, tr = ED.FindClip(trackid, clipid)
	if not c or not tr then return nil end
	local nc = table.Copy(c)
	nc.id = ED.nextclipid
	ED.nextclipid = ED.nextclipid + 1
	nc.start = (c.start or 0) + math.max(c.dur or 0.1, 0.1)
	tr.clips[#tr.clips + 1] = nc
	if ED.ChainMode() then ED.ReflowLane(tr) end
	ED.seltrack = tr.id
	ED.selclip = { track = tr.id, clip = nc.id }
	return nc
end

-- ---------- треки: скраббинг-превью ----------

-- применить трек-позы всех актёров на времени t.
-- anim — последний клип слева от t (ступенчато, как в ключах).
function ED.EvaluateTracks(t)
	ED._animcache = ED._animcache or {}
	for name, a in pairs(ED.actors) do
		if IsValid(a.ent) then
			local anims = {}
			local latestskin = nil
			for _, tr in ipairs(ED.ActorTracks(name)) do
				for _, c in ipairs(tr.clips) do
					if c.type == "anim" or c.type == "playanim" then anims[#anims + 1] = c end
					if c.type == "skin" and (c.start or 0) <= t then
						if not latestskin or (c.start or 0) >= (latestskin.start or 0) then latestskin = c end
					end
				end
			end
			a.ent:SetSkin(latestskin and latestskin.skin or a.skin or 0)
			-- позиционная база актёра — домашняя поза: её сдвигает
			-- relocation-дрэг, кейфрейм-клипы перекрывают её в своём диапазоне
			if a.homepos and a.homeang then
				a.ent:SetPos(a.homepos)
				a.ent:SetAngles(a.homeang)
			end
			if a._appliedbones then
				applyEditorBones(a, nil)
			end
			local best
			for _, c in ipairs(anims) do
				-- плей-аним одноразовый: живёт строго внутри своего блока,
				-- по выходе актёр возвращается в статичный idle; клип с
				-- loopdialog крутится до конца диалога — без границы dur
				if c.start <= t and (c.loopdialog or t < (c.start + (c.dur or 0)))
					and (not best or c.start > best.start) then best = c end
			end
			local seq = best and best.seq or nil
			if not seq then seq = a.isplayer and a.idleseqname or a.homeseqname end
			if seq and ED._animcache[name] ~= seq then
				local s = a.ent:LookupSequence(seq)
				if s and s >= 0 then
					a.ent:ResetSequence(s)
					a.ent:SetCycle(0)
				end
				ED._animcache[name] = seq
				-- rate ставится ПОСЛЕ ResetSequence: движок сам сбрасывает его
				-- в 1. И только при переходе — постоянный rate=0 задушил бы
				-- ручной PlayAnim-превью из панели анимаций
				a.ent:SetPlaybackRate(best and 1 or 0)
			end
			if best and seq then
				local s = a.ent:LookupSequence(seq)
				if s and s >= 0 then
					local dur = a.ent:SequenceDuration(s)
					if dur and dur > 0 then
						local phase = (t - (best.start or 0)) * (best.rate or 1) / dur
						a.ent:SetCycle(math.Clamp(phase, 0, 1))
					end
				end
			end
			-- кейфрейм-клип перекрывает базовую позу, пока активен:
			-- pos/ang/кости считаются его ключами поверх базовой секвенции
			local kc = ED.ActiveKeyanimClip(name, t)
			if kc then
				local lt = math.Clamp(t - (kc.start or 0), 0, math.max(kc.dur or 0, 0))
				local kpos, kang, kbones = ED.EvalAnimKeys(kc, lt)
				if kpos then a.ent:SetPos(kpos) end
				if kang then a.ent:SetAngles(kang) end
				if kbones then applyEditorBones(a, kbones) end
			end
		end
	end
	-- белые двери map-дорожек — оценочный клип: прогресс двери — значение
	-- от t, скраббинг играет его так же, как проигрывание
	if CS.WhiteDoor then
		CS.WhiteDoor.EvaluateMapTrack(ED.tracks, t)
	end
end

-- ---------- треки: конвертация legacy-ключей в клипы ----------
-- Поза ключа — абсолютная точка во времени; конвертация складывает
-- все ключи в один кейфрейм anim-клип (время ключей — локальное, от
-- первого ключа; линейная интерполяция — семантика EvalAnimKeys).
-- Домашняя поза фиксируется первым ключом. anim — ступенчатые клипы
-- при смене секвенции. После конвертации keys очищаются — двойного
-- владения позой быть не должно.
function ED.KeysToClips(name)
	local a = ED.actors[name]
	if not a or not a.keys or #a.keys == 0 then return 0 end
	local ks = a.keys
	table.sort(ks, function(x, y) return x.time < y.time end)
	local tr = ED.EnsureActorTrack(name)
	local made = 0

	a.homepos = Vector(ks[1].pos.x, ks[1].pos.y, ks[1].pos.z)
	a.homeang = Angle(ks[1].ang.p, ks[1].ang.y, ks[1].ang.r)

	local function put(ctype, start, dur, fill)
		local c = {
			id = ED.nextclipid, type = ctype,
			start = math.max(0, start), dur = math.max(dur, 0),
		}
		ED.nextclipid = ED.nextclipid + 1
		fill(c)
		tr.clips[#tr.clips + 1] = c
		made = made + 1
	end

	-- позиционные ключи → один кейфрейм anim-клип
	local keys = {}
	for i, k in ipairs(ks) do
		keys[i] = {
			time = math.max(0, k.time - ks[1].time),
			pos = Vector(k.pos.x, k.pos.y, k.pos.z),
			ang = Angle(k.ang.p, k.ang.y, k.ang.r),
			bones = k.bones and CS.CopyBoneMap(k.bones) or nil,
		}
	end
	put("anim", ks[1].time, math.max(ks[#ks].time - ks[1].time, 0.01), function(c)
		c.seq = ks[1].anim or validAnimForActor(a, name)
		c.rate = 1
		c.keys = keys
	end)
	-- anim-ступеньки: где секвенция появляется или меняется
	local curseq = nil
	for _, k in ipairs(ks) do
		if k.anim and k.anim ~= curseq then
			put("anim", k.time, 1, function(c)
				c.seq = k.anim
				c.rate = 1
			end)
			curseq = k.anim
		end
	end

	a.keys = nil
	return made
end

function ED.ConvertAllKeys()
	local total = 0
	for name in pairs(ED.actors) do
		total = total + ED.KeysToClips(name)
	end
	return total
end

-- ---------- треки: компиляция в поток битов ----------
-- События группируются по времени старта: все клипы одного времени
-- идут подряд без пауз — async move/bonepose/cammove/camfov запускаются
-- и секвенсор сразу идёт дальше, то есть они реально играют параллельно
-- (в том числе поверх блокирующей реплики say, стартовавшей рядом).
-- Между временами — wait дельт. В конце — wait до окончания самого
-- позднего блока, иначе сцена финишировала бы в момент старта последнего
-- async-клипа, не дав ему доиграть. Блокирующий say ломает точное
-- время следующих wait'ов (отсчёт начнётся после конца реплики) —
-- принятое ограничение секвенсора, scheduler не усложняем.
function ED.TracksToBits()
	local events = {}
	local maxend = 0
	for ti, tr in ipairs(ED.tracks) do
		for _, c in ipairs(tr.clips) do
			local t = math.max(0, c.start or 0)
			events[t] = events[t] or {}
			table.insert(events[t], { tr = tr, clip = c, ord = ti })
			maxend = math.max(maxend, t + (c.dur or 0))
			-- кейфреймы anim-клипа разворачиваются в цепочку move/bonepose
			-- битов: linear-переходы key[i] -> key[i+1] повторяют превью.
			-- Первый переход несёт pos_from/ang_from/base первого ключа —
			-- так runtime стартует точно из его позы (как превью-override),
			-- а не из того состояния, где актёра оставили прежние биты.
			-- Следующие переходы цепляются автоматически: каждый стартует
			-- ровно когда предыдущий финиширует в точной позе ключа.
			if c.type == "anim" and c.keys and #c.keys > 0 then
				local ks = c.keys
				local base = math.max(0, c.start or 0)
				local function synth(at, bit)
					at = math.max(0, at)
					events[at] = events[at] or {}
					table.insert(events[at], { tr = tr, clip = c, ord = ti, bit = bit })
				end
				if #ks == 1 then
					-- одиночный ключ: превью клампит его позу на весь клип —
					-- статичный move/bonepose из его же позы в неё же
					local k1 = ks[1]
					if k1.pos then
						synth(base, { type = "move", actor = tr.actor, pos = k1.pos, ang = k1.ang,
							pos_from = k1.pos, ang_from = k1.ang, dur = 0.05, ease = "linear" })
					end
					if k1.bones and next(k1.bones) then
						synth(base, { type = "bonepose", actor = tr.actor, bones = CS.CopyBoneMap(k1.bones),
							base = CS.CopyBoneMap(k1.bones), dur = 0.05, ease = "linear" })
					end
				end
				for i = 1, #ks - 1 do
					local ka, kb = ks[i], ks[i + 1]
					local dt = math.max(kb.time - ka.time, 0)
					if dt > 0.01 then
						local at = base + ka.time
						if kb.pos then
							local bit = { type = "move", actor = tr.actor, pos = kb.pos, ang = kb.ang, dur = dt, ease = "linear" }
							if i == 1 and ka.pos then
								bit.pos_from = ka.pos
								bit.ang_from = ka.ang
							end
							synth(at, bit)
						end
						if kb.bones and next(kb.bones) then
							local bit = { type = "bonepose", actor = tr.actor, bones = CS.CopyBoneMap(kb.bones), dur = dt, ease = "linear" }
							if i == 1 and ka.bones and next(ka.bones) then
								bit.base = CS.CopyBoneMap(ka.bones)
							end
							synth(at, bit)
						end
					end
				end
			end
		end
	end

	local function clipBit(ev)
		local c, tr = ev.clip, ev.tr
		local ty = c.type
		if ty == "anim" or ty == "playanim" then
			return { type = "anim", actor = tr.actor, seq = c.seq or "idle",
				rate = c.rate or 1, finishidle = c.finishidle }
		elseif ty == "say" then
			return { type = "say", actor = tr.actor, text = c.text or "" }
		elseif ty == "skin" then
			return { type = "skin", actor = tr.actor, skin = c.skin or 0 }
		elseif ty == "cam" then
			return { type = "cam", shot = c.shot }
		elseif ty == "cammove" then
			return { type = "cammove", shot = c.shot,
				dur = math.max(c.dur or 1, 0.05), ease = c.ease or "inout" }
		elseif ty == "camfov" then
			return { type = "camfov", fov = c.fov or 70,
				dur = c.dur and c.dur > 0.01 and c.dur or nil }
		elseif ty == "snd" then
			if not c.path or c.path == "" then return nil end
			return { type = "snd", path = c.path, vol = c.vol, pitch = c.pitch }
		elseif ty == "bgm" then
			if not c.path or c.path == "" then return nil end
			return { type = "bgm", path = c.path, vol = c.vol or 1, fadein = c.fadein }
		elseif ty == "bgmstop" then
			return { type = "bgmstop", fadeout = c.fadeout or 1 }
		elseif ty == "mapaction" then
			if not c.action or c.action == "" then return nil end
			return { type = "mapaction", action = c.action }
		elseif ty == "whitedoor" then
			if not isvector(c.pos) then return nil end
			return { type = "whitedoor", doorid = c.doorid or "door",
				pos = c.pos, ang = c.ang or Angle(0, 0, 0),
				from = c.from or 0, to = c.to, dur = math.max(c.dur or 0, 0),
				ease = c.ease or "inout", scale = c.scale, flip = c.flip,
				width = c.width, height = c.height, thick = c.thick,
				light = c.light, clipradius = c.clipradius,
				noclip = c.noclip, sndopen = c.sndopen, sndclose = c.sndclose,
				sndhum = c.sndhum, humvol = c.humvol,
				room = c.room and { w = c.roomw or 200, d = c.roomd or 200,
					h = c.roomh or 110 } or nil }
		end
		return nil
	end

	local times = {}
	for tt in pairs(events) do times[#times + 1] = tt end
	table.sort(times)
	local bits = {}
	local prev = 0
	for _, tt in ipairs(times) do
		if tt - prev > 0.01 then
			table.insert(bits, { type = "wait", dur = tt - prev })
		end
		table.sort(events[tt], function(x, y) return x.ord < y.ord end)
		for _, ev in ipairs(events[tt]) do
			local b = ev.bit or clipBit(ev)
			if b then table.insert(bits, b) end
		end
		prev = tt
	end
	local tail = maxend - prev
	if tail > 0.01 then
		table.insert(bits, { type = "wait", dur = tail })
	end
	return bits
end

-- ---------- треки: компиляция в реактивные лайны ----------
-- Концепция: дорожка = независимая цепочка. Следующий клип лайна
-- стартует по ЗАВЕРШЕНИИ предыдущего — move/cammove/bonepose занимают
-- лайн на свою dur (sync), диалоги — до click-to-continue, мгновенные
-- типы цепочку не держат. Абсолютные start нужны только для порядка
-- и диалоговых барьеров: бит ждёт все say/choice, чей start строго
-- раньше его (needgate). Диалоги нумеруются глобально и не идут
-- параллельно: диалог N ждёт N-1. Никаких таймеров «на всякий случай» —
-- сцена кончается, когда кончилось последнее событие.

-- Оценка длительности реплики по разметке: печать 60 симв/с * rate
-- (cl_dialogui), плюс 0.2с за каждый '%'. Для needgate say считается
-- занимающим своё место на шкале — но время в расчёт барьеров не входит:
-- диалог бессрочен, потому он барьер, а не таймер.
function ED.EstimateSayDur(text, rate)
	local chars = CS.ParseSayText(text or "", "оценка")
	local cps = 60 * (rate or 1)
	local dur = #chars / cps
	for _ in string.gmatch(text or "", "%%") do dur = dur + 0.2 end
	return math.max(dur, 0.4)
end

function ED.ClipToBit(c, tr)
	local ty = c.type
	if ty == "anim" or ty == "playanim" then
		return { type = "anim", actor = tr.actor, seq = c.seq or "idle",
			rate = c.rate or 1, finishidle = c.finishidle, loopdialog = c.loopdialog or nil }
	elseif ty == "say" then
		return { type = "say", actor = tr.actor, text = c.text or "" }
	elseif ty == "skin" then
		return { type = "skin", actor = tr.actor, skin = c.skin or 0 }
	elseif ty == "cam" then
		return { type = "cam", shot = c.shot }
	elseif ty == "cammove" then
		return { type = "cammove", shot = c.shot,
			dur = math.max(c.dur or 1, 0.05), ease = c.ease or "inout", sync = true }
	elseif ty == "camfov" then
		return { type = "camfov", fov = c.fov or 70,
			dur = c.dur and c.dur > 0.01 and c.dur or nil }
	elseif ty == "snd" then
		if not c.path or c.path == "" then return nil end
		return { type = "snd", path = c.path, vol = c.vol, pitch = c.pitch }
	elseif ty == "bgm" then
		if not c.path or c.path == "" then return nil end
		return { type = "bgm", path = c.path, vol = c.vol or 1, fadein = c.fadein }
	elseif ty == "bgmstop" then
		return { type = "bgmstop", fadeout = c.fadeout or 1 }
	elseif ty == "mapaction" then
		if not c.action or c.action == "" then return nil end
		return { type = "mapaction", action = c.action }
	elseif ty == "whitedoor" then
		if not isvector(c.pos) then return nil end
		return { type = "whitedoor", doorid = c.doorid or "door",
			pos = c.pos, ang = c.ang or Angle(0, 0, 0),
			from = c.from or 0, to = c.to, dur = math.max(c.dur or 0, 0),
			ease = c.ease or "inout", scale = c.scale, flip = c.flip,
			width = c.width, height = c.height, thick = c.thick,
			light = c.light, clipradius = c.clipradius,
			noclip = c.noclip, sndopen = c.sndopen, sndclose = c.sndclose,
			sndhum = c.sndhum, humvol = c.humvol,
			room = c.room and { w = c.roomw or 200, d = c.roomd or 200,
				h = c.roomh or 110 } or nil }
	elseif ty == "wait" then
		return { type = "wait", dur = math.max(c.dur or 0.5, 0.05) }
	end
	return nil
end

-- Бесшовные цепи камеры: максимальные серии подряд идущих cammove
-- с флагом chain на одной дорожке. Зазор до следующего блока <= 0.06 —
-- стык, больший — разрыв цепи. Возвращает map clip -> run
-- (run = массив клипов в порядке следования); серии из одного клипа
-- цепью не считаются — одиночный chain-блок играет по-старому.
function ED.CameraChainRuns(tr)
	local cliprun, runs = {}, {}
	if tr.kind ~= "camera" then return cliprun end
	local sorted = {}
	for _, c in ipairs(tr.clips or {}) do sorted[#sorted + 1] = c end
	table.sort(sorted, function(a, b)
		if math.abs((a.start or 0) - (b.start or 0)) > 0.001 then
			return (a.start or 0) < (b.start or 0)
		end
		return (a.id or 0) < (b.id or 0)
	end)
	local run = nil
	for _, c in ipairs(sorted) do
		if c.type == "cammove" and c.chain then
			local prev = run and run[#run]
			if prev and (c.start or 0) - ((prev.start or 0) + (prev.dur or 0)) > 0.06 then
				run = nil -- дыра на таймлайне разрывает цепь
			end
			if not run then
				run = {}
				runs[#runs + 1] = run
			end
			run[#run + 1] = c
			cliprun[c] = run
		else
			run = nil
		end
	end
	for _, r in ipairs(runs) do
		if #r < 2 then
			for _, c in ipairs(r) do cliprun[c] = nil end
		end
	end
	return cliprun
end

function ED.TracksToLanes()
	-- 1. глобальная нумерация диалогов по start (при равенстве — по индексу
	-- дорожки): диалоги физически не могут идти параллельно, они образуют
	-- единую последовательность барьеров
	local dialogs = {}
	for ti, tr in ipairs(ED.tracks) do
		for _, c in ipairs(tr.clips) do
			if c.type == "say" then
				dialogs[#dialogs + 1] = { start = math.max(0, c.start or 0), ord = ti, clip = c }
			end
		end
	end
	table.sort(dialogs, function(a, b)
		if math.abs(a.start - b.start) > 0.001 then return a.start < b.start end
		return a.ord < b.ord
	end)
	local dnum = {}
	for k, d in ipairs(dialogs) do dnum[d.clip] = k end

	-- число диалогов со start СТРОГО раньше t (выровненные с событием —
	-- не барьер: идут вместе с ним)
	local function gateAt(t)
		local n = 0
		for k, d in ipairs(dialogs) do
			if d.start < t - 0.001 then n = k end
		end
		return n or 0
	end

	-- 2. каждая дорожка — лайн: клипы по start (стабильно), цепочка битов
	local lanes = {}
	for ti, tr in ipairs(ED.tracks) do
		local idx = {}
		for ci, c in ipairs(tr.clips) do idx[ci] = c end
		table.sort(idx, function(a, b)
			if math.abs((a.start or 0) - (b.start or 0)) > 0.001 then
				return (a.start or 0) < (b.start or 0)
			end
			return (a.id or 0) < (b.id or 0)
		end)

		local bits = {}
		local function emit(bit, at)
			if not bit then return end
			bit.needgate = gateAt(at)
			bits[#bits + 1] = bit
		end
		-- бесшовные цепи камеры дорожки: clip -> массив run (или nil)
		local cliprun = ED.CameraChainRuns(tr)

		for _, c in ipairs(idx) do
			local cstart = math.max(0, c.start or 0)
			-- клип мёртвого актёра (удалён или энтити невалиден):
			-- его биты не компилируем — иначе рантайм сыплет
			-- 'нет актёра <name>' на каждый такой бит
			local deadactor = tr.actor and c.type ~= "wait"
				and not (ED.actors[tr.actor] and IsValid(ED.actors[tr.actor].ent))
			if not deadactor then
			if c.type == "say" then
				-- диалог ждёт все предыдущие диалоги глобально
				local b = ED.ClipToBit(c, tr)
				if b then
					b.needgate = (dnum[c] or 1) - 1
					bits[#bits + 1] = b
				end
			elseif c.type == "anim" and c.keys and #c.keys > 0 then
				-- кейфрейм-клип: мгновенный запуск секвенции + последовательная
				-- цепочка move/bonepose-переходов (sync — каждый занимает свой dt)
				emit(ED.ClipToBit(c, tr), cstart)
				local ks = c.keys
				if #ks == 1 then
					local k1 = ks[1]
					if k1.pos then
						emit({ type = "move", actor = tr.actor, pos = k1.pos, ang = k1.ang,
							pos_from = k1.pos, ang_from = k1.ang, dur = 0.05, ease = "linear", sync = true }, cstart)
					end
					if k1.bones and next(k1.bones) then
						emit({ type = "bonepose", actor = tr.actor, bones = CS.CopyBoneMap(k1.bones),
							base = CS.CopyBoneMap(k1.bones), dur = 0.05, ease = "linear", sync = true }, cstart)
					end
				end
				for i = 1, #ks - 1 do
					local ka, kb = ks[i], ks[i + 1]
					local dt = math.max(kb.time - ka.time, 0)
					if dt > 0.01 then
						local at = cstart + ka.time
						if kb.pos then
							local bit = { type = "move", actor = tr.actor, pos = kb.pos, ang = kb.ang,
								dur = dt, ease = "linear", sync = true }
							if i == 1 and ka.pos then
								bit.pos_from = ka.pos
								bit.ang_from = ka.ang
							end
							emit(bit, at)
						end
						if kb.bones and next(kb.bones) then
							local bit = { type = "bonepose", actor = tr.actor, bones = CS.CopyBoneMap(kb.bones),
								dur = dt, ease = "linear", sync = true }
							if i == 1 and ka.bones and next(kb.bones) then
								bit.base = CS.CopyBoneMap(ka.bones)
							end
							emit(bit, at)
						end
					end
				end
			elseif cliprun[c] then
				-- скреплённый cammove: вся цепь компилируется в один
				-- сплайн-бит на первом клипе серии, остальные проглочены.
				-- Тайминг = сумма длительностей самих блоков, сплайн
				-- проходит через шоты всех клипов цепи.
				local run = cliprun[c]
				if run[1] == c then
					local points, durs, total, miss = {}, {}, 0, false
					for _, rc in ipairs(run) do
						local s = ED.shots[rc.shot]
						if not s or not isvector(s.pos) then miss = true break end
						points[#points + 1] = { pos = s.pos, ang = s.ang, fov = s.fov }
						local d = math.max(rc.dur or 1, 0.05)
						durs[#durs + 1] = d
						total = total + d
					end
					if miss then
						-- битый шот в цепи: деградация до обычных пролётов
						for _, rc in ipairs(run) do
							emit(ED.ClipToBit(rc, tr), math.max(0, rc.start or 0))
						end
					else
						emit({ type = "camspline", points = points, durs = durs,
							dur = total, sync = true }, cstart)
					end
				end
			else
				emit(ED.ClipToBit(c, tr), cstart)
			end
			end
		end

		if #bits > 0 then
			lanes[#lanes + 1] = { flow = bits }
		end
	end
	return lanes
end

-- ---------- шоты ----------

function ED.SaveShot(name)
	if not name or name == "" then return false end
	ED.shots[name] = { pos = ED.campos, ang = ED.camang, fov = ED.camfov }
	return true
end

function ED.TeleportToShot(name)
	local s = ED.shots[name]
	if not s or not isvector(s.pos) or not s.ang then return false end
	ED.campos = s.pos
	ED.camang = s.ang
	ED.camfov = s.fov or 75
	local ply = LocalPlayer()
	if IsValid(ply) then ply:SetEyeAngles(s.ang) end
	return true
end

-- ---------- биты потока ----------

function ED.AddBit(bit, afteridx)
	afteridx = afteridx or #ED.flow
	table.insert(ED.flow, afteridx + 1, bit)
	ED.selfbit = afteridx + 1
end

function ED.DeleteBit(idx)
	table.remove(ED.flow, idx)
	if ED.selfbit == idx then ED.selfbit = nil end
end

function ED.MoveBit(idx, dir)
	local j = idx + dir
	if j < 1 or j > #ED.flow then return end
	ED.flow[idx], ED.flow[j] = ED.flow[j], ED.flow[idx]
	ED.selfbit = j
end

function ED.LabelNames()
	local out = {}
	for _, b in ipairs(ED.flow) do
		if b.type == "label" then out[#out + 1] = b.name end
	end
	return out
end

function ED.BitSummary(bit)
	local t = bit.type
	if t == "say" then
		local txt = tostring(bit.text or "")
		if #txt > 42 then txt = string.sub(txt, 1, 42) .. "…" end
		return tostring(bit.actor) .. ": " .. txt
	elseif t == "choice" then
		return "вариантов: " .. #(bit.options or {})
	elseif t == "cam" then return "shot " .. tostring(bit.shot)
	elseif t == "cammove" then return "shot " .. tostring(bit.shot) .. " за " .. tostring(bit.dur or 1) .. "с"
	elseif t == "camfov" then return "fov " .. tostring(bit.fov)
	elseif t == "anim" then return tostring(bit.actor) .. " -> " .. tostring(bit.seq)
	elseif t == "skin" then return tostring(bit.actor) .. " skin " .. tostring(bit.skin)
	elseif t == "move" then return tostring(bit.actor) .. " за " .. tostring(bit.dur or 1) .. "с"
	elseif t == "wait" then return tostring(bit.dur or 0) .. "с"
	elseif t == "label" then return ":: " .. tostring(bit.name)
	elseif t == "jump" then return "-> " .. tostring(bit.target)
	elseif t == "snd" then return tostring(bit.path)
	elseif t == "bgm" then return tostring(bit.path)
	elseif t == "bgmstop" then return "fade " .. tostring(bit.fadeout or 0) .. "с"
	elseif t == "mapaction" then return "ивент: " .. tostring(bit.action)
	elseif t == "finish" then return "конец сцены"
	end
	return t
end

-- ---------- сборка def сцены из состояния редактора ----------

function ED.BuildSceneDef()
	local actors = {}
	for name, a in pairs(ED.actors) do
		if IsValid(a.ent) then
			-- стартовая поза сцены — домашняя поза трек-модели (она же
			-- база симуляции move-цепочки): scrubbing оставляет энтити
			-- в превью-позе, а не в позе спавна. У ключированного актёра
			-- (legacy, ещё не сконвертирован) — первый ключ.
			local pos, ang, scale = a.ent:GetPos(), a.ent:GetAngles(), a.scale or 1
			if a.homepos then pos = a.homepos end
			if a.homeang then ang = a.homeang end
			if a.keys and a.keys[1] then
				pos = a.keys[1].pos or pos
				ang = a.keys[1].ang or ang
				scale = a.keys[1].scale or scale
			end
			actors[name] = {
				model = a.model,
				npcname = a.npcname,
				displayname = a.displayname,
				pos = pos,
				ang = ang,
				skin = a.skin or 0,
				scale = scale,
				isplayer = a.isplayer,
				idle = a.idleseqname,
				bodygroups = a.bodygroups,
			}
		end
	end
	local shots = {}
	for name, s in pairs(ED.shots) do
		shots[name] = { pos = s.pos, ang = s.ang, fov = s.fov or 70 }
	end
	-- реактивная компиляция: треки — независимые лайны-цепочки, ручные
	-- биты вкладки «Поток» (ветвления/finish-эпилог) — отдельный лайн,
	-- стартующий после завершения всех трековых лайнов (waitlanes)
	local lanes = ED.TracksToLanes()
	if #ED.flow > 0 then
		local manual = { { type = "waitlanes" } }
		for _, b in ipairs(ED.flow) do manual[#manual + 1] = b end
		lanes[#lanes + 1] = { flow = manual }
	end
	return {
		once = ED.meta.once,
		priority = ED.meta.priority or 0,
		actors = actors,
		shots = shots,
		lanes = lanes,
	}
end

-- ---------- экспорт в DSL-файл сцены ----------

local function sayOptsToLua(opts)
	if not istable(opts) then return nil end
	local f = {}
	if isnumber(opts.skin) then f[#f + 1] = "skin = " .. tostring(opts.skin) end
	if isstring(opts.anim) and opts.anim ~= "" then f[#f + 1] = "anim = " .. qstr(opts.anim) end
	if isnumber(opts.rate) and opts.rate ~= 1 then f[#f + 1] = "rate = " .. tostring(opts.rate) end
	if #f == 0 then return nil end
	return "{ " .. table.concat(f, ", ") .. " }"
end

local function boneMapToLua(bones)
	if not bones or not next(bones) then return nil end
	local keys = {}
	for name in pairs(bones) do keys[#keys + 1] = name end
	table.sort(keys)
	local parts = {}
	for _, name in ipairs(keys) do
		local e = bones[name] or {}
		local f = {}
		if e.p then f[#f + 1] = string.format("p = Vector(%.2f, %.2f, %.2f)", e.p.x, e.p.y, e.p.z) end
		if e.a then f[#f + 1] = string.format("a = Angle(%.2f, %.2f, %.2f)", e.a.p, e.a.y, e.a.r) end
		if e.s then f[#f + 1] = string.format("s = Vector(%.2f, %.2f, %.2f)", e.s.x, e.s.y, e.s.z) end
		if e.j then f[#f + 1] = "j = " .. tostring(e.j) end
		parts[#parts + 1] = "[" .. qstr(name) .. "] = { " .. table.concat(f, ", ") .. " }"
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end

local function bodygroupsToLua(groups)
	if not groups or not next(groups) then return nil end
	local keys = {}
	for idx in pairs(groups) do keys[#keys + 1] = idx end
	table.sort(keys)
	local parts = {}
	for _, idx in ipairs(keys) do
		parts[#parts + 1] = "[" .. tostring(idx) .. "] = " .. tostring(groups[idx])
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end

local function bitToDSL(bit, out)
	local t = bit.type
	if t == "say" then
		local opts = sayOptsToLua(bit.opts)
		out[#out + 1] = "say(" .. qstr(bit.actor) .. ", " .. qstr(bit.text or "") ..
			(opts and ", " .. opts or "") .. "),"
	elseif t == "choice" then
		out[#out + 1] = "choice({"
		for _, o in ipairs(bit.options or {}) do
			local s = "{ text = " .. qstr(o.text or "?")
			if isstring(o.effect) and o.effect ~= "" then
				s = s .. ", effect = " .. qstr(o.effect)
			end
			if o["goto"] and o["goto"] ~= "" then
				s = s .. ", [\"goto\"] = " .. qstr(o["goto"])
			end
			out[#out + 1] = s .. " },"
		end
		out[#out + 1] = "}),"
	elseif t == "cam" then
		out[#out + 1] = "cam(" .. qstr(bit.shot) .. "),"
	elseif t == "cammove" then
		out[#out + 1] = "cammove(" .. qstr(bit.shot) .. ", " .. tostring(bit.dur or 1) ..
			(bit.ease and bit.ease ~= "inout" and ", " .. qstr(bit.ease) or "") .. "),"
	elseif t == "camfov" then
		out[#out + 1] = "camfov(" .. tostring(bit.fov or 70) .. (bit.dur and ", " .. tostring(bit.dur) or "") .. "),"
	elseif t == "anim" then
		-- finishidle — четвёртый аргумент DSL-конструктора, поэтому при его
		-- наличии rate обязан стоять числом даже когда дефолтный: иначе
		-- строка finishidle попадает в числовой rate
		local ratearg = ((bit.rate and bit.rate ~= 1) or bit.finishidle) and ", " .. tostring(bit.rate or 1) or ""
		out[#out + 1] = "anim(" .. qstr(bit.actor) .. ", " .. qstr(bit.seq) .. ratearg ..
			(bit.finishidle and ", " .. qstr(bit.finishidle) or "") .. "),"
	elseif t == "skin" then
		out[#out + 1] = "skin(" .. qstr(bit.actor) .. ", " .. tostring(bit.skin or 0) .. "),"
	elseif t == "bonepose" then
		local bones = boneMapToLua(bit.bones)
		if bones then
			local args = qstr(bit.actor) .. ", " .. bones .. ", " .. tostring(bit.dur or 0)
			if bit.sync or (bit.ease and bit.ease ~= "inout") then
				args = args .. ", " .. qstr(bit.ease or "inout")
			end
			if bit.sync then args = args .. ", true" end
			out[#out + 1] = "bonepose(" .. args .. "),"
		end
	elseif t == "move" then
		local pos = bit.pos or Vector(0, 0, 0)
		local ang = bit.ang or Angle(0, 0, 0)
		out[#out + 1] = string.format("move(%s, Vector(%.2f, %.2f, %.2f), Angle(%.2f, %.2f, %.2f), %.2f%s),",
			qstr(bit.actor), pos.x, pos.y, pos.z, ang.p, ang.y, ang.r, bit.dur or 1,
			bit.ease and bit.ease ~= "inout" and ", " .. qstr(bit.ease) or "")
	elseif t == "wait" then
		out[#out + 1] = "wait(" .. tostring(bit.dur or 0.5) .. "),"
	elseif t == "label" then
		out[#out + 1] = "label(" .. qstr(bit.name) .. "),"
	elseif t == "jump" then
		out[#out + 1] = "jump(" .. qstr(bit.target) .. "),"
	elseif t == "snd" then
		local args = qstr(bit.path)
		if bit.vol or bit.pitch then args = args .. ", " .. tostring(bit.vol or 1) end
		if bit.pitch then args = args .. ", " .. tostring(bit.pitch) end
		out[#out + 1] = "snd(" .. args .. "),"
	elseif t == "bgm" then
		local args = qstr(bit.path)
		if bit.vol or bit.fadein then args = args .. ", " .. tostring(bit.vol or 1) end
		if bit.fadein then args = args .. ", " .. tostring(bit.fadein) end
		out[#out + 1] = "bgm(" .. args .. "),"
	elseif t == "bgmstop" then
		out[#out + 1] = "bgmstop(" .. tostring(bit.fadeout or 1) .. "),"
	elseif t == "mapaction" then
		out[#out + 1] = "mapaction(" .. qstr(bit.action or "") .. "),"
	elseif t == "finish" then
		out[#out + 1] = "finish(),"
	end
end

-- Сериализация бита в raw-таблицу Lua: lanes экспортируются в «честном»
-- скомпилированном виде — needgate/sync/pos_from ничего не теряют,
-- compileFlow принимает такие таблицы напрямую. Разметка say остаётся
-- в text и перекомпилируется при загрузке файла сцены.
local function bitToRaw(bit, out)
	local t = bit.type
	local function extras(s)
		if bit.needgate and bit.needgate > 0 then s = s .. ", needgate = " .. bit.needgate end
		if bit.sync then s = s .. ", sync = true" end
		return s
	end
	if t == "say" then
		local s = "{ type = \"say\", actor = " .. qstr(bit.actor) .. ", text = " .. qstr(bit.rawtext or bit.text or "")
		if bit.rate and bit.rate ~= 1 then s = s .. ", opts = { rate = " .. tostring(bit.rate) .. " }" end
		out[#out + 1] = extras(s) .. " },"
	elseif t == "choice" then
		local s = "{ type = \"choice\", options = {"
		for _, o in ipairs(bit.options or {}) do
			local os = "{ text = " .. qstr(o.rawtext or o.text or "?")
			if isstring(o.effect) and o.effect ~= "" then os = os .. ", effect = " .. qstr(o.effect) end
			local gt = o.goto_target or o["goto"]
			if isstring(gt) and gt ~= "" then os = os .. ", [\"goto\"] = " .. qstr(gt) end
			s = s .. os .. " }, "
		end
		out[#out + 1] = extras(s .. "}") .. " },"
	elseif t == "cam" then
		out[#out + 1] = extras("{ type = \"cam\", shot = " .. qstr(bit.shot)) .. " },"
	elseif t == "cammove" then
		out[#out + 1] = extras(string.format("{ type = \"cammove\", shot = %s, dur = %.2f, ease = %s",
			qstr(bit.shot), bit.dur or 1, qstr(bit.ease or "inout"))) .. " },"
	elseif t == "camspline" then
		-- бесшовная цепь: вейпоинты запечены векторами, ссылки на шоты
		-- уже разрешены — экспорт самодостаточен и не зависит от реестра
		local pts, ds = {}, {}
		for _, p in ipairs(bit.points or {}) do
			local a = p.ang or Angle(0, 0, 0)
			pts[#pts + 1] = string.format("{ pos = Vector(%.2f, %.2f, %.2f), ang = Angle(%.2f, %.2f, %.2f), fov = %.1f }",
				p.pos.x, p.pos.y, p.pos.z, a.p, a.y, a.r, p.fov or 70)
		end
		for _, d in ipairs(bit.durs or {}) do ds[#ds + 1] = string.format("%.2f", d) end
		out[#out + 1] = extras(string.format("{ type = \"camspline\", dur = %.2f, points = { %s }, durs = { %s }",
			bit.dur or 1, table.concat(pts, ", "), table.concat(ds, ", "))) .. " },"
	elseif t == "camfov" then
		local s = "{ type = \"camfov\", fov = " .. tostring(bit.fov or 70)
		if bit.dur then s = s .. ", dur = " .. tostring(bit.dur) end
		out[#out + 1] = extras(s) .. " },"
	elseif t == "anim" then
		local s = "{ type = \"anim\", actor = " .. qstr(bit.actor) .. ", seq = " .. qstr(bit.seq or "idle")
		if bit.rate and bit.rate ~= 1 then s = s .. ", rate = " .. tostring(bit.rate) end
		if bit.finishidle then s = s .. ", finishidle = " .. qstr(bit.finishidle) end
		if bit.loopdialog then s = s .. ", loopdialog = true" end
		out[#out + 1] = extras(s) .. " },"
	elseif t == "skin" then
		out[#out + 1] = extras("{ type = \"skin\", actor = " .. qstr(bit.actor) .. ", skin = " .. tostring(bit.skin or 0)) .. " },"
	elseif t == "bonepose" then
		local bones = boneMapToLua(bit.bones)
		if bones then
			out[#out + 1] = extras(string.format("{ type = \"bonepose\", actor = %s, bones = %s, dur = %.2f, ease = %s",
				qstr(bit.actor), bones, bit.dur or 0, qstr(bit.ease or "inout"))) .. " },"
		end
	elseif t == "move" then
		local pos = bit.pos or Vector(0, 0, 0)
		local ang = bit.ang or Angle(0, 0, 0)
		local s = string.format("{ type = \"move\", actor = %s, pos = Vector(%.2f, %.2f, %.2f), ang = Angle(%.2f, %.2f, %.2f), dur = %.2f, ease = %s",
			qstr(bit.actor), pos.x, pos.y, pos.z, ang.p, ang.y, ang.r, bit.dur or 1, qstr(bit.ease or "inout"))
		if bit.pos_from then
			s = s .. string.format(", pos_from = Vector(%.2f, %.2f, %.2f), ang_from = Angle(%.2f, %.2f, %.2f)",
				bit.pos_from.x, bit.pos_from.y, bit.pos_from.z,
				(bit.ang_from or Angle(0, 0, 0)).p, (bit.ang_from or Angle(0, 0, 0)).y, (bit.ang_from or Angle(0, 0, 0)).r)
		end
		out[#out + 1] = extras(s) .. " },"
	elseif t == "wait" then
		out[#out + 1] = extras("{ type = \"wait\", dur = " .. tostring(bit.dur or 0.5)) .. " },"
	elseif t == "waitlanes" then
		out[#out + 1] = "{ type = \"waitlanes\" },"
	elseif t == "label" then
		out[#out + 1] = "{ type = \"label\", name = " .. qstr(bit.name) .. " },"
	elseif t == "jump" then
		out[#out + 1] = "{ type = \"jump\", target = " .. qstr(bit.target or bit.target_label or "") .. " },"
	elseif t == "snd" then
		local s = "{ type = \"snd\", path = " .. qstr(bit.path)
		if bit.vol then s = s .. ", vol = " .. tostring(bit.vol) end
		if bit.pitch then s = s .. ", pitch = " .. tostring(bit.pitch) end
		out[#out + 1] = extras(s) .. " },"
	elseif t == "bgm" then
		local s = "{ type = \"bgm\", path = " .. qstr(bit.path)
		if bit.vol then s = s .. ", vol = " .. tostring(bit.vol) end
		if bit.fadein then s = s .. ", fadein = " .. tostring(bit.fadein) end
		out[#out + 1] = extras(s) .. " },"
	elseif t == "bgmstop" then
		out[#out + 1] = "{ type = \"bgmstop\", fadeout = " .. tostring(bit.fadeout or 1) .. " },"
	elseif t == "mapaction" then
		out[#out + 1] = extras("{ type = \"mapaction\", action = " .. qstr(bit.action or "")) .. " },"
	elseif t == "whitedoor" then
		local pos = bit.pos or Vector(0, 0, 0)
		local ang = bit.ang or Angle(0, 0, 0)
		local s = string.format("{ type = \"whitedoor\", doorid = %s, pos = Vector(%.2f, %.2f, %.2f), ang = Angle(%.2f, %.2f, %.2f), from = %.3f, dur = %.2f, ease = %s",
			qstr(bit.doorid or "door"), pos.x, pos.y, pos.z, ang.p, ang.y, ang.r,
			bit.from or 0, bit.dur or 0, qstr(bit.ease or "inout"))
		if bit.to then s = s .. ", to = " .. tostring(bit.to) end
		if bit.scale then s = s .. ", scale = " .. tostring(bit.scale) end
		if bit.width then s = s .. ", width = " .. tostring(bit.width) end
		if bit.height then s = s .. ", height = " .. tostring(bit.height) end
		if bit.thick then s = s .. ", thick = " .. tostring(bit.thick) end
		if bit.flip then s = s .. ", flip = true" end
		if bit.light == false then s = s .. ", light = false" end
		if bit.clipradius then s = s .. ", clipradius = " .. tostring(bit.clipradius) end
		if bit.noclip then s = s .. ", noclip = true" end
		if bit.sndopen then s = s .. ", sndopen = " .. qstr(bit.sndopen) end
		if bit.sndclose then s = s .. ", sndclose = " .. qstr(bit.sndclose) end
		if bit.sndhum then s = s .. ", sndhum = " .. qstr(bit.sndhum) end
		if bit.humvol then s = s .. ", humvol = " .. tostring(bit.humvol) end
		if bit.room then
			s = s .. string.format(", room = { w = %s, d = %s, h = %s }",
				tostring(bit.room.w or bit.room.width or 0),
				tostring(bit.room.d or bit.room.depth or 0),
				tostring(bit.room.h or bit.room.height or 0))
		end
		out[#out + 1] = extras(s) .. " },"
	elseif t == "finish" then
		out[#out + 1] = "{ type = \"finish\" },"
	end
end

local function validSceneId(id)
	return isstring(id) and string.match(id, "^[%w_%-]+$") ~= nil
end

local function validateSceneForExport(def)
	local errors = {}
	local allbits = {}
	for _, lane in ipairs(def.lanes or {}) do
		for _, bit in ipairs(lane.flow or lane.bits or {}) do allbits[#allbits + 1] = bit end
	end
	for _, bit in ipairs(def.flow or {}) do allbits[#allbits + 1] = bit end
	for _, bit in ipairs(allbits) do
		if bit.actor and not def.actors[bit.actor] then
			errors[#errors + 1] = bit.type .. " ссылается на неизвестного актёра '" .. tostring(bit.actor) .. "'"
		end
		if (bit.type == "cam" or bit.type == "cammove") and not def.shots[bit.shot] then
			errors[#errors + 1] = bit.type .. " ссылается на неизвестный шот '" .. tostring(bit.shot) .. "'"
		end
		if bit.type == "anim" and bit.actor and def.actors[bit.actor] then
			local a = ED.actors[bit.actor]
			if a and IsValid(a.ent) and a.ent:LookupSequence(bit.seq or "") < 0 then
				errors[#errors + 1] = "у актёра '" .. tostring(bit.actor) .. "' нет секвенции '" .. tostring(bit.seq) .. "'"
			end
		end
		if bit.type == "mapaction" and (not bit.action or bit.action == "") then
			errors[#errors + 1] = "mapaction без имени действия"
		end
		if bit.type == "whitedoor" then
			if not isvector(bit.pos) then
				errors[#errors + 1] = "whitedoor без позиции двери"
			end
			if not bit.doorid or bit.doorid == "" then
				errors[#errors + 1] = "whitedoor без doorid"
			end
		end
	end
	return errors
end

local function writeTextChecked(path, text)
	file.Write(path, text)
	if file.Read(path, "DATA") ~= text then
		return false, "файл не записался или читается не так, как был записан"
	end
	return true
end

function ED.ExportSceneLua()
	local def = ED.BuildSceneDef()
	local id = ED.meta.id or "new_scene"
	if not validSceneId(id) then
		return false, "id сцены '" .. tostring(id) .. "' небезопасен для пути: только буквы/цифры/подчёркивание/дефис"
	end
	local validation = validateSceneForExport(def)
	if #validation > 0 then
		return false, "preflight:\n" .. table.concat(validation, "\n")
	end
	local o = {}
	o[#o + 1] = "-- ============================================="
	o[#o + 1] = "-- [Cutscene] Сцена '" .. id .. "' — сгенерирована редактором M4"
	o[#o + 1] = "-- ============================================="
	o[#o + 1] = ""
	o[#o + 1] = 'SCENE(' .. qstr(id) .. ', {'
	o[#o + 1] = "\tonce = " .. tostring(def.once) .. ","
	o[#o + 1] = "\tpriority = " .. tostring(def.priority) .. ","
	if ED.meta.gatecode and ED.meta.gatecode ~= "" then
		o[#o + 1] = ""
		o[#o + 1] = "\tgate = function(ply)"
		for line in string.gmatch(ED.meta.gatecode, "[^\n]+") do
			o[#o + 1] = "\t\t" .. line
		end
		o[#o + 1] = "\tend,"
	end
	o[#o + 1] = ""
	o[#o + 1] = "\tactors = {"
	for name, a in pairs(def.actors) do
		o[#o + 1] = "\t\t[" .. qstr(name) .. "] = {"
		o[#o + 1] = "\t\t\tmodel = " .. qstr(a.model) .. ","
		if a.npcname then o[#o + 1] = "\t\t\tnpcname = " .. qstr(a.npcname) .. "," end
		if a.displayname then o[#o + 1] = "\t\t\tdisplayname = " .. qstr(a.displayname) .. "," end
		o[#o + 1] = string.format("\t\t\tpos = Vector(%.4f, %.4f, %.4f),", a.pos.x, a.pos.y, a.pos.z)
		o[#o + 1] = string.format("\t\t\tang = Angle(%.4f, %.4f, %.4f),", a.ang.p, a.ang.y, a.ang.r)
		o[#o + 1] = "\t\t\tskin = " .. tostring(a.skin or 0) .. ","
		if a.scale and a.scale ~= 1 then o[#o + 1] = string.format("\t\t\tscale = %.3f,", a.scale) end
		if a.isplayer then o[#o + 1] = "\t\t\tisplayer = true," end
		if a.idle then o[#o + 1] = "\t\t\tidle = " .. qstr(a.idle) .. "," end
		local bg = bodygroupsToLua(a.bodygroups)
		if bg then o[#o + 1] = "\t\t\tbodygroups = " .. bg .. "," end
		o[#o + 1] = "\t\t},"
	end
	o[#o + 1] = "\t},"
	o[#o + 1] = ""
	o[#o + 1] = "\tshots = {"
	for name, s in pairs(def.shots) do
		o[#o + 1] = string.format("\t\t[%s] = { pos = Vector(%.4f, %.4f, %.4f), ang = Angle(%.4f, %.4f, %.4f), fov = %.1f },",
			qstr(name), s.pos.x, s.pos.y, s.pos.z, s.ang.p, s.ang.y, s.ang.r, s.fov)
	end
	o[#o + 1] = "\t},"
	o[#o + 1] = ""
	o[#o + 1] = "\tlanes = {"
	for li, lane in ipairs(def.lanes or {}) do
		if li == 1 then
			o[#o + 1] = "\t\t-- трековые лайны: каждый — независимая цепочка событий"
		end
		o[#o + 1] = "\t\t{ flow = {"
		local flowout = {}
		for _, bit in ipairs(lane.flow or lane.bits or {}) do bitToRaw(bit, flowout) end
		for _, line in ipairs(flowout) do
			o[#o + 1] = "\t\t\t" .. line
		end
		o[#o + 1] = "\t\t} },"
	end
	o[#o + 1] = "\t},"
	o[#o + 1] = "})"
	o[#o + 1] = ""
	local text = table.concat(o, "\n")
	local fn, cerr = CompileString(text, "jazz_reb_cs_export", false)
	if not fn then return false, "экспорт не компилируется: " .. tostring(cerr) end
	if not file.IsDir("jazz_reb_cs", "DATA") then file.CreateDir("jazz_reb_cs") end
	if not file.IsDir("jazz_reb_cs/scenes", "DATA") then file.CreateDir("jazz_reb_cs/scenes") end
	-- .lua в data писать нельзя (защита движка) — пишем .txt,
	-- при копировании в addon переименовать в .lua
	local rel = "jazz_reb_cs/scenes/" .. id .. ".txt"
	local ok, werr = writeTextChecked(rel, text)
	if not ok then return false, werr end
	return true, "data/" .. rel
end

-- ---------- проект: сохранение/загрузка ----------

function ED.ProjectTable()
	local actors = {}
	for name, a in pairs(ED.actors) do
		-- svc-акторы (двери) не сериализуются: они производные клипов и
		-- восстанавливаются SyncDoorActors после загрузки проекта
		if IsValid(a.ent) and not a.svc then
			actors[name] = {
				model = a.model, skin = a.skin or 0,
				npcname = a.npcname, displayname = a.displayname,
				basepitch = a.basepitch,
				scale = a.scale or 1,
				isplayer = a.isplayer,
				bodygroups = a.bodygroups,
				pos = a.ent:GetPos(), ang = a.ent:GetAngles(),
				homepos = a.homepos, homeang = a.homeang,
				keys = a.keys and table.Copy(a.keys) or nil,
			}
		end
	end
	return {
		meta = table.Copy(ED.meta),
		actors = actors,
		shots = table.Copy(ED.shots),
		flow = table.Copy(ED.flow),
		tracks = table.Copy(ED.tracks),
	}
end

function ED.SaveProject()
	if not file.IsDir("jazz_reb_cs", "DATA") then file.CreateDir("jazz_reb_cs") end
	if not file.IsDir("jazz_reb_cs/projects", "DATA") then file.CreateDir("jazz_reb_cs/projects") end
	local id = ED.meta.id or "new_scene"
	if not validSceneId(id) then
		return false, "id проекта '" .. tostring(id) .. "' небезопасен для пути: только буквы/цифры/подчёркивание/дефис"
	end
	local rel = "jazz_reb_cs/projects/" .. id .. ".txt"
	local ok, err = writeTextChecked(rel, ED.Serialize(ED.ProjectTable()))
	if not ok then return false, err end
	return true, "data/" .. rel
end

-- применяет проектную таблицу к редактору: пересоздаёт актёров
-- нормализация дорожек: линии одного актёра собираются в непрерывную
-- группу (позиция группы = где она впервые встретилась, внутри — в
-- прежнем относительном порядке = по времени добавления) и все
-- называются одинаково — именем актёра. Ручного reorder'а в редакторе
-- нет, поэтому любое расслоение — артефакт старых проектов с именами
-- "bar 1"/"bar 2" и вставкой строго в конец; нормализация безопасна.
function ED.NormalizeTrackOrder()
	local groups, order = {}, {}
	for _, tr in ipairs(ED.tracks) do
		local key = tr.kind == "actor" and tr.actor ~= nil and ("a:" .. tostring(tr.actor)) or ("t:" .. tostring(tr.id))
		if tr.kind == "actor" and tr.actor ~= nil then
			tr.name = tostring(tr.actor) -- одинаковые имена внутри группы
		end
		if not groups[key] then
			groups[key] = {}
			order[#order + 1] = key
		end
		table.insert(groups[key], tr)
	end
	local out = {}
	for _, key in ipairs(order) do
		for _, tr in ipairs(groups[key]) do out[#out + 1] = tr end
	end
	ED.tracks = out
end

function ED.ApplyProject(proj)
	if type(proj) ~= "table" then return false, "пустой проект" end
	for name in pairs(ED.actors) do ED.DeleteActor(name) end
	ED.shots = table.Copy(proj.shots or {})
	ED.flow = table.Copy(proj.flow or {})
	ED.meta = table.Copy(proj.meta or { id = "new_scene", once = true, priority = 0, gatecode = "" })
	ED.selfbit = nil
	ED.tracks = table.Copy(proj.tracks or {})
	-- миграция имён: event-дорожка раньше называлась «Карта»
	for _, tr in ipairs(ED.tracks) do
		if tr.kind == "map" and tr.name == "Карта" then tr.name = "Ивенты" end
	end
	ED.NormalizeTrackOrder()
	ED.seltrack = nil
	ED.selclip = nil
	-- счётчики id пересчитываются за загруженными, иначе новые клипы
	-- перехватят чужие id и hit-test/выбор перепутает блоки
	local maxt, maxc = 0, 0
	for _, tr in ipairs(ED.tracks) do
		maxt = math.max(maxt, tr.id or 0)
		tr.clips = tr.clips or {}
		for _, c in ipairs(tr.clips) do
			maxc = math.max(maxc, c.id or 0)
		end
	end
	ED.nexttrackid = maxt + 1
	ED.nextclipid = maxc + 1
	for name, a in pairs(proj.actors or {}) do
		local ok = ED.SpawnActor(name, a.model, a)
		if ok then
			local ent = ED.actors[name].ent
			if IsValid(ent) then
				if a.pos then ent:SetPos(a.pos) end
				if a.ang then ent:SetAngles(a.ang) end
			end
			ED.actors[name].skin = a.skin or 0
			if IsValid(ent) then ent:SetSkin(a.skin or 0) end
			if a.homepos then ED.actors[name].homepos = a.homepos end
			if a.homeang then ED.actors[name].homeang = a.homeang end
			if a.keys then
				ED.actors[name].keys = table.Copy(a.keys)
				sortKeys(ED.actors[name])
			end
		end
	end
	-- старый проект без треков: даём дефолтные общие дорожки,
	-- а legacy-ключи актёров конвертируются в клипы раз и навсегда
	if proj.tracks == nil then
		ED.AddDefaultTracks()
	end
	ED.ConvertAllKeys()
	-- открытие проекта в режиме цепочки: лайны раскладываются вплотную.
	-- предварительная сортировка по start сохраняет хронологию старых
	-- проектов, у которых порядок массива мог разойтись с позициями;
	-- в уже цепочечных проектах она безвредна — порядок монотонен
	if ED.ChainMode() then
		for _, tr in ipairs(ED.tracks) do
			table.sort(tr.clips, function(a, b)
				if (a.start or 0) ~= (b.start or 0) then return (a.start or 0) < (b.start or 0) end
				return (a.id or 0) < (b.id or 0)
			end)
			ED.ReflowLane(tr)
		end
	end
	ED.playhead = 0
	ED.playing = false
	ED.selected = nil
	ED.EvaluateTracks(0)
	return true
end

function ED.LoadProject(id)
	local text = file.Read("jazz_reb_cs/projects/" .. id .. ".txt", "DATA")
	if not text then return false, "нет файла проекта" end
	local proj, err = ED.Deserialize(text)
	if not proj then return false, "проект не читается: " .. tostring(err) end
	ED.UndoPush("load_project", "загрузка проекта " .. tostring(id))
	return ED.ApplyProject(proj)
end

function ED.ProjectList()
	local files = file.Find("jazz_reb_cs/projects/*.txt", "DATA") or {}
	local out = {}
	for _, f in ipairs(files) do
		out[#out + 1] = string.StripExtension(f)
	end
	return out
end

function ED.NewScene(id)
	for name in pairs(ED.actors) do ED.DeleteActor(name) end
	ED.shots = {}
	ED.flow = {}
	ED.meta = { id = id or "new_scene", once = true, priority = 0, gatecode = "" }
	ED.selfbit = nil
	ED.selected = nil
	ED.tracks = {}
	ED.nexttrackid = 1
	ED.nextclipid = 1
	ED.seltrack = nil
	ED.selclip = nil
	ED.AddDefaultTracks()
end

-- ---------- undo: глобальный журнал действий ----------
-- Каждая мутирующая операция редактора обязана звать UndoPush ДО изменения.
-- Запись журнала: тип действия + человекочитаемое описание + снапшот проекта.
-- Откат — восстановление снапшота: ProjectTable покрывает actors/tracks/shots/
-- flow/meta целиком, поэтому любое проектное действие откатывается корректно
-- без персональных inverse-операций. Тип нужен журналу/логу и будущему redo.
-- Журнал живёт в ED и переживает hot-reload; НЕ сериализуется в проект.

ED.journal = ED.journal or {}
local UNDO_LIMIT = 50

function ED.UndoPush(action, desc)
	if not action then
		-- авторазметка по месту вызова: даже забытый безликий push попадает
		-- в журнал с координатой, а не молчаливым пятном
		local info = debug.getinfo(2, "Sl")
		action = info and (tostring(info.short_src or "?") .. ":" .. tostring(info.currentline or 0)) or "unknown"
	end
	ED.journal[#ED.journal + 1] = {
		action = action,
		desc = desc or action,
		snap = ED.Serialize(ED.ProjectTable()),
		time = CurTime(),
	}
	if #ED.journal > UNDO_LIMIT then table.remove(ED.journal, 1) end
end

-- возвращает true, entry — запись отменённого действия (для сообщения юзеру)
function ED.Undo()
	local entry = table.remove(ED.journal)
	if not entry then return false end
	local proj = ED.Deserialize(entry.snap)
	if proj then
		ED.ApplyProject(proj)
		return true, entry
	end
	return false
end

-- размер журнала/последние записи — для отладки и будущей панели истории
function ED.UndoJournal()
	return ED.journal
end

-- ---------- превью-прогон ----------

-- все панели редактора (главная, верхняя шторка, таймлайн) помечены
-- JazzRebEditorTag и висят на worldpanel — прячем/показываем разом, не удаляя
function ED.SetUIVisible(vis)
	for _, p in ipairs(vgui.GetWorldPanel():GetChildren()) do
		if p.JazzRebEditorTag then p:SetVisible(vis) end
	end
end

function ED.Preview()
	if ED.previewing then return false, "уже играет" end
	if CS.Runtime.active then return false, "другая сцена активна" end

	local def = ED.BuildSceneDef()
	local ok, scene = pcall(CS.CompileScene, "_editor_preview", def, LocalPlayer():Nick())
	if not ok then return false, "ошибка компиляции: " .. tostring(scene) end
	CS.Scenes["_editor_preview"] = scene

	-- прячем редакторских актёров: рантайм спавнит своих в тех же позах
	for _, a in pairs(ED.actors) do
		if IsValid(a.ent) then a.ent:SetNoDraw(true) end
	end
	-- редакторские белые двери гасим: рантайм создаст свои из тех же клипов
	if CS.WhiteDoor then CS.WhiteDoor.DestroyOwner("editor") end

	ED.prepreviewcampos = ED.campos
	ED.prepreviewcamang = ED.camang
	ED.prepreviewcamfov = ED.camfov
	ED.previewing = true
	ED.active = false
	ED.SetUIVisible(false)
	gui.EnableScreenClicker(false)

	-- превью обходит серверный StartScene, поэтому сброс действий карты
	-- просим явно: каждый прогон стартует из исходного состояния мира
	net.Start("jazz_reb_cs_mapreset")
	net.SendToServer()

	local started = CS.PlayScene("_editor_preview", 0)
	if not started then
		ED.EndPreview()
		return false, "рантайм отклонил запуск"
	end

	JazzReb.Sched.Every("JazzReb_CS_EditorPreview", 0.5, function()
		if not CS.Runtime.active then
			JazzReb.Sched.Remove("JazzReb_CS_EditorPreview")
			ED.EndPreview()
		end
	end)
	return true
end

function ED.EndPreview()
	if not ED.previewing then return end
	ED.previewing = false
	JazzReb.Sched.Remove("JazzReb_CS_EditorPreview")
	if CS.Runtime.active and CS.Runtime.active.scene and CS.Runtime.active.scene.id == "_editor_preview" then
		CS.Runtime.Stop()
	end
	for _, a in pairs(ED.actors) do
		-- svc-прокси (двери) невидимы навсегда — их не разворачиваем
		if IsValid(a.ent) and not a.svc then a.ent:SetNoDraw(false) end
	end
	if isvector(ED.prepreviewcampos) and ED.prepreviewcamang then
		ED.campos = ED.prepreviewcampos
		ED.camang = ED.prepreviewcamang
		ED.camfov = ED.prepreviewcamfov or ED.camfov
	else
		ED.EnsureCamera()
	end
	ED.prepreviewcampos = nil
	ED.prepreviewcamang = nil
	ED.prepreviewcamfov = nil
	ED.active = true
	ED.SetUIVisible(true)
	gui.EnableScreenClicker(true)
	ED.HideWorldCharacters()
end

-- ---------- свободная камера: архитектура скопирована с PAC3 ----------
-- (CapsAdmin/pac3, lua/pac3/editor/client/view.lua — годами проверенный
-- редактор с тем же UX: видимый курсор + клики в мир + летающая камера).
--
-- Ключевые принципы PAC3:
--  * кликер включён ВСЁ время работы редактора, не переключается никогда;
--  * клики в мир — GM:GUIMousePressed/Released: движок сам не шлёт их
--    при клике по vgui-панелям, ручная фильтрация не нужна;
--  * вращение камеры — НЕ через движковый mouse-look: на press фиксируются
--    углы и позиция курсора, в тике считается дельта от input.GetCursorPos(),
--    у краёв экрана курсор телепортируется input.SetCursorPos (бесконечное
--    вращение); курсор при этом виден — и это нормально;
--  * WASD — input.IsKeyDown в том же тике (при кликере работает);
--  * страховка от потерянного GUIMouseReleased — fallback input.IsMouseDown;
--  * ввод игнорируется, пока фокус в текстовом поле.
--
-- Персонаж заморожен через StartCommand — как в рантайме катсцен.

ED.camhold = nil   -- код кнопки вращения (MOUSE_RIGHT) пока зажата
ED.heldang = nil   -- углы камеры на момент нажатия
ED.heldmpos = nil  -- позиция курсора на момент нажатия {x, y}

hook.Add("CalcView", "JazzReb_CS_EditorCam", function(ply, origin, angles, fov)
	if not ED.active or not ED.campos then return end
	return { origin = ED.campos, angles = ED.camang, fov = ED.camfov, drawviewer = true }
end)

-- печатает ли пользователь в текстовом поле — тогда ввод камеры глушим.
-- Точная эвристика PAC3 (view.lua): имя сфокусированной панели содержит
-- textentry. Проверять просто IsValid(focus) нельзя — панель редактора
-- сама держит фокус валидным всегда, и ввод камеры умирал бы целиком.
local function isTextEntryPanel(panel)
	if not IsValid(panel) then return false end
	local name = panel.GetName and panel:GetName() or ""
	return string.find(string.lower(name), "textentry") ~= nil
end

local function typingInField()
	return isTextEntryPanel(vgui.GetKeyboardFocus())
end
-- экспорт для UI таймлайна: там хоткеи не должны стрелять при печати
ED.TypingInField = typingInField

-- Стоковый TextEntryLoseFocus рассчитан на один editable-root и ненадёжен
-- при двух popup-корнях редактора (главная панель + таймлайн). Клик вне
-- текстового поля переводим фокус дальше через FocusNext: тогда keyboard
-- focus возвращается корню, а редакторские hotkeys снова разрешаются.
hook.Add("VGUIMousePressed", "JazzReb_CS_EditorTextFocus", function(panel, mcode)
	if not ED.active or mcode ~= MOUSE_LEFT then return end
	if isTextEntryPanel(panel) then return end
	local focus = vgui.GetKeyboardFocus()
	if not isTextEntryPanel(focus) then return end
	if focus == panel or focus:IsOurChild(panel) then return end
	-- KillFocus нельзя звать прямо в mouse press: VGUI ещё не закончил
	-- собственный focus flow текущего клика и перезатирает результат.
	-- Вызывать надо именно у текстового поля, а не у editable-root.
	local expected = focus
	timer.Simple(0, function()
		if not ED.active then return end
		if IsValid(expected) and expected.KillFocus then expected:KillFocus() end
	end)
end)

hook.Add("GUIMousePressed", "JazzReb_CS_EditorMouse", function(code)
	if not ED.active or ED.previewing then return end
	-- тряпичный драг живёт до отпускания ЛКМ: Esc/ПКМ/повторный ЛКМ
	-- посреди хвата игнорируются, чтобы не потерять зафиксированную позу
	if ED.puppet and ED.puppet.drag then return end
	if ED.drag and ED.drag.modal then
		if code == MOUSE_LEFT then ED.ConfirmModalTransform() return end
		if code == MOUSE_RIGHT then ED.CancelModalTransform() return end
	end
	if code == MOUSE_RIGHT then
		-- старт вращения: фиксируем базу дельты (PAC3)
		ED.camhold = MOUSE_RIGHT
		local a = Angle(ED.camang.p, ED.camang.y, ED.camang.r)
		a:Normalize()
		ED.heldang = a
		local x, y = input.GetCursorPos()
		ED.heldmpos = { x = x, y = y }
	elseif code == MOUSE_LEFT then
		-- гизмо важнее пикинга: клик по стрелке/кольцу у сустава обязан
		-- захватывать ручку, а не переключать выбранную кость. Исключение —
		-- shift+клик мультивыделения: он не должен превращаться в drag ручки,
		-- даже если другая кость легла поверх активного гизмо.
		local shift = input.IsKeyDown(KEY_LSHIFT) or input.IsKeyDown(KEY_RSHIFT)
		if ED.posemode == "puppet" then
			-- режим «Тряпичная»: клик по телу — захват солвера, shift+клик
			-- внутри PuppetPress проксируется в обычный bone-pick маски
			if ED.PuppetPress and ED.PuppetPress(shift) then return end
			-- промах по капсулам НЕ проваливается в TryBonePick: там клик
			-- без shift заменяет всю выборку одной костью — разметка
			-- маски схлопывалась бы от случайного тычка в мясо
			if not shift then
				if ED.WorldSelect then ED.WorldSelect() end
				return
			end
		elseif not shift and ED.TryGizmoGrab and ED.TryGizmoGrab() then return end
		if ED.TryBonePick and ED.TryBonePick() then return end
		if ED.WorldSelect then ED.WorldSelect() end
	end
end)

hook.Add("GUIMouseReleased", "JazzReb_CS_EditorMouseUp", function(code)
	if code == MOUSE_LEFT and ED.PuppetRelease then ED.PuppetRelease() end
	if code == MOUSE_LEFT and not (ED.drag and ED.drag.modal) then ED.drag = nil end
	if code == ED.camhold then
		ED.camhold = nil
		ED._camholdend = CurTime()
	end
end)

-- клики в мир при активном кликере не должны стрелять/использовать
-- оружие (World Clicker фича sandbox-базы, см. GM:PreventScreenClicks)
hook.Add("PreventScreenClicks", "JazzReb_CS_EditorNoFire", function()
	if ED.active then return true end
end)

-- ресинк базы после телепорта курсора, чтобы вращение не дёргалось (PAC3)
local function setCursorPos(x, y)
	input.SetCursorPos(x, y)
	local a = Angle(ED.camang.p, ED.camang.y, ED.camang.r)
	a:Normalize()
	ED.heldang = a
	ED.heldmpos = { x = x, y = y }
end

-- тик камеры: вращение по дельте курсора + полёт WASD
JazzReb.Sched.Think("JazzReb_CS_EditorCamTick", function()
	if not ED.active then
		ED.camhold = nil
		return
	end

	-- GUIMouseReleased теряется, если кнопку отпустили над vgui-панелью
	-- редактора. input.IsMouseDown при кликере в Think всё же живой
	-- (перепроверено зондом), поэтому это обязательная страховка от
	-- залипшего вращения/драга.
	if ED.camhold and not input.IsMouseDown(ED.camhold) then
		ED.camhold = nil
		ED._camholdend = CurTime()
	end

	if typingInField() then return end
	-- тряпичный драг тоже драг: иначе WASD-полёт камеры двигает
	-- hit-точку замороженной плоскости от параллакса, и pinned-частица
	-- с телом уезжают без движения мыши
	if ED.drag or (ED.puppet and ED.puppet.drag) then return end

	-- вращение при зажатой ПКМ — дельта экранных координат (PAC3 CalcDrag)
	if ED.camhold == MOUSE_RIGHT and ED.heldang and ED.heldmpos then
		local mx, my = input.GetCursorPos()
		-- wrapping: курсор у края — телепорт к противоположному (PAC3)
		if mx >= ScrW() - 1 then
			mx, my = 1, gui.MouseY()
			setCursorPos(mx, my)
		elseif mx < 1 then
			mx, my = ScrW() - 2, gui.MouseY()
			setCursorPos(mx, my)
		end
		if my >= ScrH() - 1 then
			mx, my = gui.MouseX(), 1
			setCursorPos(mx, my)
		elseif my < 1 then
			mx, my = gui.MouseX(), ScrH() - 2
			setCursorPos(mx, my)
		end

		local dx = (ED.heldmpos.x - mx) / 5 * math.rad(ED.camfov)
		local dy = (ED.heldmpos.y - my) / 5 * math.rad(ED.camfov)
		ED.camang = Angle(
			math.Clamp(ED.heldang.p - dy, -89, 89),
			ED.heldang.y + dx,
			0
		)
		ED.camang:Normalize()
	end

	-- полёт WASD/Space/Ctrl живёт только внутри ПКМ-hold. Иначе эти же
	-- клавиши невозможно отдать Blender-like редакторским hotkeys без
	-- постоянных ложных срабатываний при короткой корректировке камеры.
	if ED.camhold == MOUSE_RIGHT then
		local speed = 300 * FrameTime()
		if input.IsKeyDown(KEY_LSHIFT) then speed = speed * 3 end
		local move = Vector(0, 0, 0)
		local ang = ED.camang
		if input.IsKeyDown(KEY_W) then move = move + ang:Forward() end
		if input.IsKeyDown(KEY_S) then move = move - ang:Forward() end
		if input.IsKeyDown(KEY_D) then move = move + ang:Right() end
		if input.IsKeyDown(KEY_A) then move = move - ang:Right() end
		if input.IsKeyDown(KEY_SPACE) then move = move + Vector(0, 0, 1) end
		if input.IsKeyDown(KEY_LCONTROL) then move = move - Vector(0, 0, 1) end
		ED.campos = ED.campos + move * speed
	end
end)

-- авторитетный фриз как в рантайме катсцен: персонаж не шевелится
hook.Add("StartCommand", "JazzReb_CS_EditorFreeze", function(ply, cmd)
	if not ED.active or ply ~= LocalPlayer() then return end
	cmd:ClearMovement()
	cmd:ClearButtons()
end)

hook.Add("PreDrawViewModel", "JazzReb_CS_EditorHideVM", function()
	if ED.active then return true end
end)

-- ---------- выделение: клик в мире + оранжевый контур ----------

-- курсор → мировое направление. Копия LPCameraScreenToVector из PAC3
-- (mctrl.lua): gui.ScreenToVector зависит от движкового fov, а у камеры
-- редактора он свой — поэтому PAC3 считает вручную, и мы тоже.
local function cursorVec(px, py, ang, fovdeg)
	local w, h = ScrW(), ScrH()
	local d = 4 * h / (6 * math.tan(0.5 * math.rad(fovdeg)))
	return (d * ang:Forward() + (px - 0.5 * w) * ang:Right() + (0.5 * h - py) * ang:Up()):GetNormalized()
end

-- луч из камеры через позицию курсора
local function mouseRay()
	if not ensureEditorCamera() then return nil, nil end
	local x, y = input.GetCursorPos()
	return ED.campos, cursorVec(x, y, ED.camang, ED.camfov)
end
ED.mouseRay = mouseRay

-- мировая позиция → экранные координаты. Обратная проекция к cursorVec
-- (та же математика, что VectorToLPCameraScreen у PAC3): клиентские
-- модели не участвуют в трейсах, поэтому picking только 2D-проекциями.
local function worldToScreen(pos)
	if not pos or not ensureEditorCamera() then return nil end
	local v = pos - ED.campos
	local z = v:Dot(ED.camang:Forward())
	if z <= 1 then return nil end
	local w, h = ScrW(), ScrH()
	local d = 4 * h / (6 * math.tan(0.5 * math.rad(ED.camfov)))
	return w / 2 + d * v:Dot(ED.camang:Right()) / z,
		h / 2 - d * v:Dot(ED.camang:Up()) / z
end
ED.worldToScreen = worldToScreen

local function screenPoint(pos)
	local x, y = worldToScreen(pos)
	return { x = x or 0, y = y or 0, visible = x ~= nil }
end

-- экранный rect всей модели по 8 углам локального OBB. Клик по телу актёра
-- не обязан попадать в 50px от центра — именно центр-only picking и делал
-- выделение мертвым на вытянутых/повернутых моделях.
local function entityScreenRect(ent)
	local mins, maxs = ent:OBBMins(), ent:OBBMaxs()
	if not mins or not maxs then return nil end
	local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
	local any = false
	for xi = 0, 1 do
		for yi = 0, 1 do
			for zi = 0, 1 do
				local lp = Vector(
					xi == 0 and mins.x or maxs.x,
					yi == 0 and mins.y or maxs.y,
					zi == 0 and mins.z or maxs.z
				)
				local sx, sy = worldToScreen(ent:LocalToWorld(lp))
				if sx then
					any = true
					x1 = math.min(x1, sx) y1 = math.min(y1, sy)
					x2 = math.max(x2, sx) y2 = math.max(y2, sy)
				end
			end
		end
	end
	if not any then return nil end
	return x1, y1, x2, y2
end

-- выбор актёра кликом в мир: сначала hit-test по экранному rect модели,
-- fallback — старый порог у центра. Трейсы не работают: ClientsideModel
-- не участвует в них даже с solid, поэтому picking остаётся 2D-проекциями.
-- ---------- мультивыделение (M9, блендер-модель) ----------
-- ED.selected/ED.selectedBone — АКТИВНЫЙ элемент (последний кликнутый);
-- сеты хранят ВСЮ выборку включая активный. Без шифта — замена выборки,
-- с шифтом — toggle членства, как в блендере.
ED.selactors = ED.selactors or {}
ED.selbones = ED.selbones or {}

local function selEnt()
	local a = ED.selected and ED.actors[ED.selected]
	return a and IsValid(a.ent) and a.ent or nil, a
end

function ED.SelActors()
	local out = {}
	for name in pairs(ED.selactors) do
		if ED.actors[name] then out[#out + 1] = name end
	end
	if #out == 0 and ED.selected and ED.actors[ED.selected] then out[1] = ED.selected end
	return out
end

function ED.SelBones(ent)
	local out = {}
	for bn in pairs(ED.selbones) do
		local id = ent:LookupBone(bn)
		if id then out[#out + 1] = { id = id, name = bn } end
	end
	if #out == 0 and ED.selectedBone then
		local id = ent:LookupBone(ED.selectedBone)
		if id then out[1] = { id = id, name = ED.selectedBone } end
	end
	return out
end

-- «выделить всё» по костям (Blender A): если маска уже полная —
-- снимает выделение, иначе размечает все кости актёра разом.
-- Одна маска на всё: мультидрэг костей + маска тряпичного солвера.
function ED.SelectAllBones()
	local ent = selEnt()
	if not ent then print("[Editor] сначала выбери актёра") return false end
	ent:SetupBones()
	local n = ent:GetBoneCount() or 0
	if n == 0 then return false end
	local cnt = 0
	for _ in pairs(ED.selbones or {}) do cnt = cnt + 1 end
	if cnt >= n then
		ED.selbones = {}
		print("[Editor] выделение костей снято")
	else
		local set = {}
		for i = 0, n - 1 do set[ent:GetBoneName(i)] = true end
		ED.selbones = set
		if not ED.selectedBone or not set[ED.selectedBone] then
			ED.selectedBone = ent:GetBoneName(0)
		end
		print("[Editor] выделены все кости: " .. n)
	end
	if ED.RefreshPanel then ED.RefreshPanel() end
	return true
end

function ED.WorldSelect()
	local mx, my = input.GetCursorPos()
	local best, bestdepth = nil, math.huge
	local margin = 8
	for name, a in pairs(ED.actors) do
		if IsValid(a.ent) then
			local x1, y1, x2, y2 = entityScreenRect(a.ent)
			if x1 and mx >= x1 - margin and mx <= x2 + margin and my >= y1 - margin and my <= y2 + margin then
				local center = a.ent:LocalToWorld(a.ent:OBBCenter())
				local depth = (center - ED.campos):Dot(ED.camang:Forward())
				if depth < bestdepth then
					bestdepth = depth
					best = name
				end
			end
		end
	end
	if not best then
		local bestd = 50
		for name, a in pairs(ED.actors) do
			if IsValid(a.ent) then
				local center = a.ent:LocalToWorld(a.ent:OBBCenter())
				local sx, sy = worldToScreen(center)
				if sx then
					local d = math.sqrt((sx - mx) ^ 2 + (sy - my) ^ 2)
					if d < bestd then
						bestd = d
						best = name
					end
				end
			end
		end
	end
	if input.IsKeyDown(KEY_LSHIFT) and best then
		-- shift+клик: toggle членства, добавленный становится активным
		if ED.selactors[best] then
			ED.selactors[best] = nil
			if ED.selected == best then ED.selected = next(ED.selactors) end
		else
			ED.selactors[best] = true
			ED.selected = best
		end
	else
		ED.selactors = best and { [best] = true } or {}
		ED.selected = best
		ED.selbones = {}
	end
	-- выбор в мире переносит фокус селекции с таймлайна на сцену:
	-- иначе Delete молча удалял бы старый клип вместо выбранного актёра
	if best then ED.selclip = nil end
	if ED.RefreshPanel then ED.RefreshPanel() end
	return best
end

-- оранжевый контур выбранного, как в блендере
hook.Add("PreDrawHalos", "JazzReb_CS_EditorHalo", function()
	if not ED.active then return end
	-- вся выборка получает halo; активный — ярче (блендер: активный светлее)
	local ents, activeent = {}, nil
	for _, name in ipairs(ED.SelActors and ED.SelActors() or {}) do
		local a = ED.actors[name]
		if a and IsValid(a.ent) then
			if name == ED.selected then activeent = a.ent else ents[#ents + 1] = a.ent end
		end
	end
	if #ents > 0 then halo.Add(ents, Color(255, 140, 0), 1, 1, 1, true, true) end
	if IsValid(activeent) then halo.Add({ activeent }, Color(255, 170, 30), 2, 2, 2, true, true) end
end)

-- тик анимаций редакторских актёров + воспроизведение таймлайна
JazzReb.Sched.Think("JazzReb_CS_EditorTick", function()
	if not ED.active then return end
	-- двери-актёры: прокси живут в общем пуле, синк с клипами каждый тик
	ED.SyncDoorActors()
	-- белые двери пересчитываются каждый тик, а не только при скрабе или
	-- проигрывании: правки гизмо/инспектора видны без движения ползунка.
	-- при playback за это отвечает EvaluateTracks на свежем playhead
	if CS.WhiteDoor and not ED.playing then
		CS.WhiteDoor.EvaluateMapTrack(ED.tracks, ED.playhead or 0)
	end
	if CurTime() >= (ED._hideworldnext or 0) then
		ED._hideworldnext = CurTime() + 1
		ED.HideWorldCharacters()
	end
	if ED.playing then
		local prevt = ED.playhead
		ED.playhead = ED._playbase + (CurTime() - ED._playstart)
		local tail = ED.TimelineEnd()
		if ED.playhead >= tail then
			if ED.loopplayback and tail > 0 then
				-- луп: переносим остаток за хвост в начало следующего круга,
				-- чтобы фаза не дребезжала на границе повтора.
				-- новый круг = новый прогон: мир в исходное, клипы перевзведены
				ED._playbase = ED.playhead - tail
				ED._playstart = CurTime()
				ED.playhead = ED._playbase
				ED._mapfired = {}
				net.Start("jazz_reb_cs_mapreset")
				net.SendToServer()
				prevt = 0
			else
				local animloopstart
				if ED.AnimEditorOpen and ED.AnimEditorOpen() and ED.aed and ED.aed.loop ~= false then
					local c = ED.FindClip(ED.aed.track, ED.aed.clip)
					if c and c.type == "anim" then
						local en = (c.start or 0) + math.max(c.dur or 0, 0)
						if en > 0 and ED.playhead >= en and tail - en <= 0.0001 then
							animloopstart = c.start or 0
						end
					end
				end
				if animloopstart then
					ED.ScrubTo(animloopstart)
					prevt = ED.playhead
				else
					ED.playhead = tail
					ED.playing = false
				end
			end
		end
		ED.EvaluateTracks(ED.playhead)
		if ED.playhead > prevt then
			ED.FireMapClips(prevt, ED.playhead)
		end
	end
	for _, a in pairs(ED.actors) do
		if IsValid(a.ent) then a.ent:FrameAdvance() end
	end
end)

hook.Add("HUDPaint", "JazzReb_CS_EditorHUD", function()
	if not ED.active then return end
	draw.SimpleText("EDITOR | G/R/S — transform, B — кости, X — удалить, Space — play, Ctrl+S — save", "DermaDefaultBold", 10, 10, Color(255, 220, 100))
	-- IK-индикация: солвер молча подменяет move-дрэг кости только внутри
	-- Аним-IK клипа, без хинта фича внешне необнаружима
	if ED.boneedit and ED.selected then
		local ikc = ED.ActiveIkClip and ED.ActiveIkClip(ED.selected, ED.playhead or 0)
		if ikc then
			local dragging = ED.drag and ED.drag.ik
			draw.SimpleText(
				dragging and "IK-ДРЭГ: предки гнутся к цели" or "IK активен (Аним-IK клип): G-дрэг кости согнёт цепочку к курсору",
				"DermaDefaultBold", 10, 26,
				dragging and Color(255, 170, 30) or Color(80, 210, 255))
		end
	end
end)

-- ---------- скрытие живых персонажей на время редактирования ----------

local function isWorldCharacter(ent)
	if not IsValid(ent) or ent.JazzRebEditorActor then return false end
	if ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot() or ent:GetClass() == "jazz_cat" then return true end
	if ent:IsWeapon() then
		local owner = ent:GetOwner()
		return IsValid(owner) and (owner:IsPlayer() or owner:IsNPC() or owner:IsNextBot())
	end
	return false
end

-- SetNoDraw на серверных энтити здесь намеренно клиентский: редактор —
-- чисто локальный инструмент, серверное состояние мира не меняется.
function ED.HideWorldCharacters()
	for _, ent in ents.Iterator() do
		if isWorldCharacter(ent) then
			if ent.JazzRebEditorHidden == nil then ent.JazzRebEditorHidden = ent:GetNoDraw() end
			ent:SetNoDraw(true)
		end
	end
end

function ED.RestoreWorldCharacters()
	for _, ent in ents.Iterator() do
		if IsValid(ent) and ent.JazzRebEditorHidden ~= nil then
			ent:SetNoDraw(ent.JazzRebEditorHidden and true or false)
			ent.JazzRebEditorHidden = nil
		end
	end
end

-- ---------- вход/выход ----------

local function toggleEditor()
	if ED.previewing then return end
	ED.active = not ED.active
	local ply = LocalPlayer()
	if ED.active then
		-- цепочка включена при каждом старте редактора: дефолтное и
		-- рекомендуемое состояние. Выключение кнопкой «Цепь» — на одну
		-- сессию правок, для ручной подгонки барьеров
		ED.chainmode = true
		ED.ReflowAllLanes()
		if IsValid(ply) then
			ED.campos = ply:EyePos()
			ED.camang = ply:EyeAngles()
		end
		if ED.BuildPanel then
			ED.BuildPanel()
			ED.RefreshPanel()
		end
		-- актёры проекта прятались при выходе — разворачиваем обратно
		-- (svc-прокси дверей невидимы навсегда — пропускаем)
		for _, a in pairs(ED.actors) do
			if IsValid(a.ent) and not a.svc then a.ent:SetNoDraw(false) end
		end
		gui.EnableScreenClicker(true)
		-- глушим sandbox world clicker — как PAC3 при открытии редактора,
		-- иначе клики в мир уходят в инструмент/оружие
		vgui.GetWorldPanel():SetWorldClicker(false)
		ED.HideWorldCharacters()
		print("[Editor] ВКЛ — G/R/S transform, B кости, X удалить актёра, Space play/pause, Shift+D дублировать клип, Ctrl+S сохранить, Ctrl+Shift+S экспорт")
	else
		ED.camhold = nil
		ED.drag = nil
		ED.RestoreWorldCharacters()
		-- всё построенное редактором уходит вместе с ним: панели по тегу
		-- (главная, таймлайн, редактор анимации) и сами актёры-черновики.
		-- Актёры не удаляются — проект в памяти, при входе разворачиваются.
		for _, p in ipairs(vgui.GetWorldPanel():GetChildren()) do
			if p.JazzRebEditorTag then p:Remove() end
		end
		ED.panel = nil
		if ED.CloseAnimEditor then ED.CloseAnimEditor() end
		for _, a in pairs(ED.actors) do
			if IsValid(a.ent) then a.ent:SetNoDraw(true) end
		end
		gui.EnableScreenClicker(false)
		vgui.GetWorldPanel():SetWorldClicker(true)
		-- мир возвращается в исходное: дропнутые в превью действия карты
		-- (панель машины и т.п.) не должны оставаться разрушенными в игре
		net.Start("jazz_reb_cs_mapreset")
		net.SendToServer()
		-- клиентские белые двери превью умирают вместе с редактором
		if CS.WhiteDoor then CS.WhiteDoor.DestroyOwner("editor") end
		print("[Editor] ВЫКЛ — проект в памяти, сохрани через панель при следующем входе")
	end
end

concommand.Add("jazz_reb_cs_editor", toggleEditor)

-- ---------- M6 probe: дамп костей актёра ----------
-- Не система позинга, а инструмент разведки модели: ClientsideModel
-- отдаёт кости только после SetupBones, поэтому дёргаем его явно.
function ED.DumpBones(ent)
	if not IsValid(ent) then return false, "нет энтити" end
	ent:SetupBones()
	local count = ent:GetBoneCount() or 0
	if count <= 0 then return false, "костей нет или скелет не собран" end

	local lines = {
		"model = " .. tostring(ent:GetModel()),
		"bones = " .. tostring(count),
	}
	for i = 0, count - 1 do
		local name = ent:GetBoneName(i)
		local parent = ent:GetBoneParent(i)
		local mat = ent:GetBoneMatrix(i)
		local pos, ang = Vector(0, 0, 0), Angle(0, 0, 0)
		if mat then
			pos = mat:GetTranslation()
			ang = mat:GetAngles()
		end
		lines[#lines + 1] = string.format("%3d %-32s parent=%3d pos=(%.2f %.2f %.2f) ang=(%.1f %.1f %.1f)",
			i, tostring(name), parent or -1, pos.x, pos.y, pos.z, ang.p, ang.y, ang.r)
	end

	local text = table.concat(lines, "\n")
	if not file.IsDir("jazz_reb_cs", "DATA") then file.CreateDir("jazz_reb_cs") end
	file.Write("jazz_reb_cs/bonedump.txt", text .. "\n")
	print(text)
	print("[Editor] дамп костей: data/jazz_reb_cs/bonedump.txt")
	return true
end

concommand.Add("jazz_reb_cs_bonedump", function(ply, cmd, args)
	local ent
	local name = args[1]
	if name and ED.actors[name] then
		ent = ED.actors[name].ent
	elseif not name and ED.selected and ED.actors[ED.selected] then
		ent = ED.actors[ED.selected].ent
	else
		local tr = eyeTrace()
		ent = tr and tr.Entity or nil
	end
	local ok, err = ED.DumpBones(ent)
	if not ok then print("[Editor] bonedump: " .. tostring(err)) end
end)

-- Минимальный интерфейс позинга до полноценного bone-гизмо:
-- jazz_reb_cs_boneset <actor> <bone> ang|pos|scale [x y z]
-- jazz_reb_cs_boneset <actor> <bone> jiggle <0|1|2>
-- jazz_reb_cs_bonereset <actor> [bone]
local function boneActor(name)
	local a
	if name and name ~= "" then
		a = ED.actors[name]
	elseif ED.selected then
		a = ED.actors[ED.selected]
	end
	return a and IsValid(a.ent) and a or nil
end

concommand.Add("jazz_reb_cs_boneset", function(ply, cmd, args)
	local a = boneActor(args[1])
	if not a then print("[Editor] boneset: нет актёра '" .. tostring(args[1]) .. "'") return end
	local bone = a.ent:LookupBone(args[2] or "")
	if not bone then print("[Editor] boneset: нет кости '" .. tostring(args[2]) .. "'") return end
	local mode = args[3] or "ang"
	local x = tonumber(args[4] or "0") or 0
	local y = tonumber(args[5] or "0") or 0
	local z = tonumber(args[6] or "0") or 0
	if mode == "ang" then
		a.ent:ManipulateBoneAngles(bone, Angle(x, y, z))
	elseif mode == "pos" then
		a.ent:ManipulateBonePosition(bone, Vector(x, y, z))
	elseif mode == "scale" then
		a.ent:ManipulateBoneScale(bone, Vector(
			tonumber(args[4] or "1") or 1,
			tonumber(args[5] or "1") or 1,
			tonumber(args[6] or "1") or 1
		))
	elseif mode == "jiggle" then
		a.ent:ManipulateBoneJiggle(bone, math.floor(x))
	else
		print("[Editor] boneset: mode ang|pos|scale|jiggle")
		return
	end
	print("[Editor] boneset " .. tostring(args[2]) .. " " .. mode)
end)

concommand.Add("jazz_reb_cs_bonereset", function(ply, cmd, args)
	local a = boneActor(args[1])
	if not a then print("[Editor] bonereset: нет актёра '" .. tostring(args[1]) .. "'") return end
	a.ent:SetupBones()
	if args[2] then
		local bone = a.ent:LookupBone(args[2])
		if not bone then print("[Editor] bonereset: нет кости '" .. tostring(args[2]) .. "'") return end
		a.ent:ManipulateBonePosition(bone, Vector(0, 0, 0))
		a.ent:ManipulateBoneAngles(bone, Angle(0, 0, 0))
		a.ent:ManipulateBoneScale(bone, Vector(1, 1, 1))
		a.ent:ManipulateBoneJiggle(bone, 0)
	else
		for i = 0, (a.ent:GetBoneCount() or 0) - 1 do
			a.ent:ManipulateBonePosition(i, Vector(0, 0, 0))
			a.ent:ManipulateBoneAngles(i, Angle(0, 0, 0))
			a.ent:ManipulateBoneScale(i, Vector(1, 1, 1))
			a.ent:ManipulateBoneJiggle(i, 0)
		end
	end
	print("[Editor] bonereset")
end)

-- Ctrl+Z — undo по журналу действий. Гейт строго на активный редактор:
-- закрыт (toggleEditor) или ушёл в превью — ED.active=false и клавиша
-- свободна для остальной игры. typingInField — исключение, чтобы не рвать
-- ввод текста откатом всего проекта.
JazzReb.Sched.Think("JazzReb_CS_EditorUndoKey", function()
	if not ED.active then ED._undoheld = false return end
	if typingInField() then return end
	if input.IsKeyDown(KEY_LCONTROL) and input.IsKeyDown(KEY_Z) then
		if not ED._undoheld then
			ED._undoheld = true
			local ok, entry = ED.Undo()
			if ok then
				print("[Editor] отмена: " .. tostring(entry and entry.desc or "?"))
				if ED.RefreshPanel then ED.RefreshPanel() end
			else
				print("[Editor] нечего отменять")
			end
		end
	else
		ED._undoheld = false
	end
end)

-- concommand-обёртки для скриптинга/моста. Это тоже действия редактора —
-- журналируются наравне с UI-кнопками, иначе мостовые тесты неоткатны.
concommand.Add("jazz_reb_cs_ed_spawn", function(ply, cmd, args)
	ED.UndoPush("spawn_actor", "спавн актёра " .. tostring(args[1] or "?"))
	local ok, err = ED.SpawnActor(args[1], args[2])
	if not ok then print("[Editor] " .. tostring(err)) end
	if ED.RefreshPanel then ED.RefreshPanel() end
end)
concommand.Add("jazz_reb_cs_ed_move", function()
	ED.UndoPush("move_actor", "телепорт актёра к прицелу")
	ED.MoveSelected()
end)
concommand.Add("jazz_reb_cs_ed_yaw", function(ply, cmd, args)
	ED.UndoPush("rotate_actor", "поворот актёра (yaw)")
	ED.SetYaw(tonumber(args[1] or "0") or 0)
end)
concommand.Add("jazz_reb_cs_ed_shot", function(ply, cmd, args)
	ED.UndoPush("save_shot", "сохранение шота " .. tostring(args[1] or "?"))
	ED.SaveShot(args[1])
	if ED.RefreshPanel then ED.RefreshPanel() end
end)
concommand.Add("jazz_reb_cs_ed_export", function()
	local ok, path = ED.ExportSceneLua()
	print("[Editor] экспорт: " .. tostring(path))
end)

-- =============================================
-- гизмо в стиле блендера: перемещение/вращение/масштаб
-- =============================================
-- режим переключается в верхней шторке. move — три цветные стрелки
-- осей, тянешь за стрелку — актёр едет вдоль оси. rotate — три цветных
-- кольца вращения вокруг мировых X/Y/Z. scale — равномерный масштаб.

ED.gizmode = ED.gizmode or "move"
-- режим позинга костей — тип анимации: "bone" (простой драг одной кости),
-- "ik" (move-дрэг кости тянет её как энд-эффектор — SolveIK гнёт предков).
-- Переключается в окне анимаций; раньше выбирался неявно по контексту.
ED.posemode = ED.posemode or "ik"
-- ED.drag намеренно не сбрасывается на уровне файла: таблица переживает
-- hot-reload, а dragStateValid в Think отбросит только повреждённую схему.

local AXES = {
	{ dir = Vector(1, 0, 0), col = Color(230, 60, 60),  name = "x" },
	{ dir = Vector(0, 1, 0), col = Color(90, 200, 80),  name = "y" },
	{ dir = Vector(0, 0, 1), col = Color(80, 120, 240), name = "z" },
}
local GIZMO_LEN = 42

-- пересечение луча мыши с плоскостью переноса. Для Blender-like drag'а
-- оно стабильнее closest-point-on-axis: чувствительность одинаковая на
-- любой глубине и не зависит от угла между камерой и осью.
local function rayPlaneHit(r0, rd, planepos, normal)
	if not r0 or not rd or not planepos or not normal then return nil end
	local den = rd:Dot(normal)
	if math.abs(den) < 1e-6 then return nil end
	return r0 + rd * ((planepos - r0):Dot(normal) / den)
end

local function gizmoLen(ent, a)
	local scale = (a and a.scale or 1)
	if not ensureEditorCamera() then return GIZMO_LEN * scale end
	local dist = math.max((ent:GetPos() - ED.campos):Dot(ED.camang:Forward()), 1)
	return math.max(GIZMO_LEN * scale, dist * 0.16)
end

-- расстояние от курсора до экранного отрезка (в пикселях)
local function screenSegDist(a2d, b2d, mx, my)
	if not a2d.visible or not b2d.visible then return math.huge end
	local ax, ay, bx, by = a2d.x, a2d.y, b2d.x, b2d.y
	local dx, dy = bx - ax, by - ay
	local len2 = dx * dx + dy * dy
	if len2 < 1e-6 then return math.huge end
	local t = ((mx - ax) * dx + (my - ay) * dy) / len2
	t = math.max(0, math.min(1, t))
	local px, py = ax + dx * t, ay + dy * t
	return math.sqrt((mx - px) ^ 2 + (my - py) ^ 2)
end

local function ringBasis(axis)
	if axis.x ~= 0 then return Vector(0, 1, 0), Vector(0, 0, 1) end
	if axis.y ~= 0 then return Vector(0, 0, 1), Vector(1, 0, 0) end
	return Vector(1, 0, 0), Vector(0, 1, 0)
end

local function ringPoint(origin, axis, radius, deg)
	local u, v = ringBasis(axis)
	local rad = math.rad(deg)
	return origin + (u * math.cos(rad) + v * math.sin(rad)) * radius
end

local function normalizeDeg(delta)
	return (delta + 180) % 360 - 180
end

local function screenPolar(cx, cy, x, y)
	return math.deg(math.atan2(y - cy, x - cx))
end

local function rotateVecAroundAxis(vec, axis, deg)
	local rad = math.rad(deg)
	local c, s = math.cos(rad), math.sin(rad)
	return vec * c + axis:Cross(vec) * s + axis * (axis:Dot(vec) * (1 - c))
end

-- пивот вращения — визуальный центр модели, а не точка ориджина:
-- у пропов ориджин часто в углу/под моделью, и вращение вокруг него
-- выглядит как орбитальная ерунда. Центр инвариантен при самом вращении
-- (компенсация держит его на месте), поэтому читается в любой момент.
local function rotPivotWorld(ent)
	return ent:LocalToWorld(ent:OBBCenter())
end

-- поворот вокруг центра модели: измеряем смещение OBBCenter до/после
-- мутации углов и компенсируем позицию — пуленепробиваемо независимо
-- от семантики композиции углов, центр не уезжает никогда
local function pivotCenteredRot(ent, mut)
	if not IsValid(ent) then mut() return end
	local c0 = rotPivotWorld(ent)
	mut()
	local c1 = rotPivotWorld(ent)
	ent:SetPos(ent:GetPos() + (c0 - c1))
end

-- UI-файлы грузятся отдельными чанками — локалы недоступны, экспортируем
ED.PivotCenteredRot = pivotCenteredRot
ED.RotPivotWorld = rotPivotWorld

local function rotationScreenSign(origin, axis)
	local cx, cy = worldToScreen(origin)
	if not cx then return 1 end
	local ref = axis:Cross(ED.camang:Forward())
	if ref:LengthSqr() < 0.0001 then
		ref = axis:Cross(math.abs(axis.z) > 0.9 and Vector(1, 0, 0) or Vector(0, 0, 1))
	end
	if ref:LengthSqr() < 0.0001 then return 1 end
	ref:Normalize()

	local radius = 10
	local x0, y0 = worldToScreen(origin + ref * radius)
	local x1, y1 = worldToScreen(origin + rotateVecAroundAxis(ref, axis, 8) * radius)
	if not x0 or not x1 then return 1 end
	local delta = normalizeDeg(screenPolar(cx, cy, x1, y1) - screenPolar(cx, cy, x0, y0))
	if math.abs(delta) < 0.001 then return 1 end
	return delta >= 0 and 1 or -1
end

-- ---------- relocation: равномерный сдвиг всей анимации актёра ----------
-- Дрэг актёра сдвигает ВСЕ позиционные данные разом (homepos и все
-- ключи anim-клипов) — тогда интерполированная позиция в ЛЮБОЙ
-- момент времени смещается ровно на дельту дрэга и актёр не отбрасывается
-- обратно при скрабе. Снапшот нужен дважды: база идемпотентного применения
-- в тиках (не копит ошибку) и восстановление при отмене modal.
local function snapAnimPosData(name)
	local a = ED.actors[name]
	local snap = { clips = {} }
	if not a then return snap end
	if a.homepos then snap.homepos = Vector(a.homepos.x, a.homepos.y, a.homepos.z) end
	if a.homeang then snap.homeang = Angle(a.homeang.p, a.homeang.y, a.homeang.r) end
	for _, tr in ipairs(ED.ActorTracks(name)) do
		for _, c in ipairs(tr.clips) do
			if c.type == "anim" and c.keys then
				local ks = {}
				for i, k in ipairs(c.keys) do
					ks[i] = {
						pos = k.pos and Vector(k.pos.x, k.pos.y, k.pos.z) or nil,
						ang = k.ang and Angle(k.ang.p, k.ang.y, k.ang.r) or nil,
					}
				end
				snap.clips[c] = { keys = ks }
			end
		end
	end
	return snap
end

local function restoreAnimPosData(name, snap)
	local a = ED.actors[name]
	if not a or not snap then return end
	a.homepos = snap.homepos
	a.homeang = snap.homeang
	for c, data in pairs(snap.clips) do
		if data.keys then
			for i, k in ipairs(c.keys or {}) do
				local kd = data.keys[i]
				if kd then k.pos, k.ang = kd.pos, kd.ang end
			end
		else
			c.pos, c.ang = data.pos, data.ang
		end
	end
end

-- применить трансформ дрэга ко всем данным ОТ СНАПШОТА (идемпотентно —
-- безопасно звать каждый тик дрэга). dpos — мировой сдвиг, axis/angdeg —
-- вращение дрэга вокруг pivot (стартовая позиция актёра: individual
-- origins для мультивыделения). rotangDirect — готовый дельта-угол
-- (числовой ввод из панели): обходит одноосный путь axis/angdeg.
local function applyAnimPosOffset(name, snap, dpos, axis, angdeg, pivot, rotangDirect)
	local a = ED.actors[name]
	if not a or not snap then return end
	local rotang = rotangDirect
	if not rotang and axis and angdeg and math.abs(angdeg) > 0.001 then
		rotang = Angle(0, 0, 0)
		rotang:RotateAroundAxis(axis, angdeg)
	end
	local function xpos(pos)
		if not pos then return nil end
		local p = Vector(pos.x, pos.y, pos.z)
		if rotang and pivot then
			local rel = p - pivot
			rel:Rotate(rotang)
			p = pivot + rel
		end
		p:Add(dpos)
		return p
	end
	local function xang(ang)
		if not ang then return nil end
		local out = Angle(ang.p, ang.y, ang.r)
		if rotangDirect then
			-- общий дельта-угол: new = rotang * out через матрицу
			-- (у углов нет композиции, у матриц есть)
			local m = Matrix()
			m:SetAngles(rotangDirect)
			m:Rotate(out)
			out = m:GetAngles()
		elseif rotang then
			out:RotateAroundAxis(axis, angdeg)
		end
		return out
	end
	if snap.homepos then a.homepos = xpos(snap.homepos) end
	if snap.homeang then a.homeang = xang(snap.homeang) end
	for c, data in pairs(snap.clips) do
		if data.keys then
			for i, k in ipairs(c.keys or {}) do
				local kd = data.keys[i]
				if kd then
					if kd.pos then k.pos = xpos(kd.pos) end
					if kd.ang then k.ang = xang(kd.ang) end
				end
			end
		else
			if data.pos then c.pos = xpos(data.pos) end
			if data.ang then c.ang = xang(data.ang) end
		end
	end
end

function ED.MoveActorAnimation(name, dpos)
	-- скриптовый relocation без дрэга (concommand/тесты): снапшот + apply.
	local snap = snapAnimPosData(name)
	applyAnimPosOffset(name, snap, dpos, nil, 0, nil)
end

-- числовой поворот из панели: тот же relocation, что и дрэг-вращение —
-- дельта cur→target прикладывается ко всем вращательным данным актёра
-- (homeang + углы ключей), позиции ключей облетают пивот центра модели.
-- Без этого EvaluateTracks вернёт актёра в homeang при первом же скрабе.
function ED.RotateActorAnimation(name, targetAng)
	local a = ED.actors[name]
	if not a or not IsValid(a.ent) then return end
	local cur = a.ent:GetAngles()
	-- delta = target * cur^-1: для чистой ротационной матрицы Invert
	-- корректен (обратный поворот), сдвиговой компоненты нет
	local tm = Matrix()
	tm:SetAngles(targetAng)
	local cm = Matrix()
	cm:SetAngles(cur)
	cm:Invert()
	tm:Mul(cm)
	local pivot = rotPivotWorld(a.ent)
	local snap = snapAnimPosData(name)
	applyAnimPosOffset(name, snap, Vector(0, 0, 0), nil, 0, pivot, tm:GetAngles())
	pivotCenteredRot(a.ent, function() a.ent:SetAngles(targetAng) end)
end

-- «дом» актёра — базовая поза, куда EvaluateTracks возвращает его вне
-- клипов: котов пишем homepos/homeang и сразу переоцениваем кадр
-- (актор встаёт в базу визуально); дверей — через прокси-энтити, их
-- дом = поза whitedoor-клипа, SyncDoorActors разнесёт на следующем тике.
function ED.SetActorHome(name, pos, ang)
	local a = ED.actors[name]
	if not a or not IsValid(a.ent) then return end
	if a.svc == "whitedoor" then
		a.ent:SetPos(pos)
		if ang then a.ent:SetAngles(ang) end
		return
	end
	a.homepos = Vector(pos.x, pos.y, pos.z)
	if ang then a.homeang = Angle(ang.p, ang.y, ang.r) end
	ED.EvaluateTracks(ED.playhead or 0)
end

local function capturePoseSync(drag)
	-- кейфрейм-клип владеет позой в своём диапазоне: drag двигает энтити
	-- только визуально для захвата в ключ через I — авторинг ключей иначе
	-- разрушался бы relocation'ом (все ключи сдвигались бы при каждом
	-- позировании). Alt при старте дрэга = принудительный relocation
	-- даже внутри кейфрейм-клипа (перестановка актёра целиком).
	if ED.ActiveKeyanimClip and ED.ActiveKeyanimClip(ED.selected, ED.playhead)
		and not input.IsKeyDown(KEY_LALT) then
		drag.keyanim = true
	end
	drag.animsnap = snapAnimPosData(ED.selected)
end

-- ---------- интерактивный bone-pose режим ----------
-- B включает кость-режим для выбранного актёра: скелет рисуется поверх
-- мира, клик по суставу выбирает кость, G/R/S запускают modal-transform
-- уже manipulate-offsets кости, а не позиции актёра.

local function selectedBone(ent)
	if not IsValid(ent) or not ED.selectedBone then return nil end
	local id = ent:LookupBone(ED.selectedBone)
	if not id or id < 0 then return nil end
	return id
end

local function boneWorldPos(ent, bone)
	ent:SetupBones()
	local m = ent:GetBoneMatrix(bone)
	return m and m:GetTranslation() or ent:GetPos()
end

local function boneAxes(ent, bone)
	local m = ent:GetBoneMatrix(bone)
	if not m then return Vector(1, 0, 0), Vector(0, 1, 0), Vector(0, 0, 1) end
	return m:GetForward(), m:GetRight(), m:GetUp()
end

local function worldVecToBone(ent, bone, vec)
	local f, r, u = boneAxes(ent, bone)
	return Vector(vec:Dot(f), vec:Dot(r), vec:Dot(u))
end

local function boneLocalAxis(ent, bone, axis)
	local v = worldVecToBone(ent, bone, axis)
	if v:LengthSqr() < 1e-8 then return Vector(0, 0, 1) end
	v:Normalize()
	return v
end

-- (IK-солвер перенесён ниже clampBoneAng — Lua требует порядок определений)

-- ---------- jiggle-гигиена и лимиты углов (M11) ----------
-- Джигл-кости физикой перезаписываются каждый кадр — позировать их в
-- болтающемся состоянии невозможно. На время дрэга force-disable (2),
-- по завершении восстанавливаем исходное значение (обычно 0 — дефолт).
local function backupJiggleAndDisable(ent, drag, boneid)
	drag.jbackup = drag.jbackup or {}
	if drag.jbackup[boneid] ~= nil then return end
	drag.jbackup[boneid] = ent:GetManipulateBoneJiggle(boneid) or 0
	ent:ManipulateBoneJiggle(boneid, 2)
end

local function restoreJiggle(ent, drag)
	if not drag or not drag.jbackup or not IsValid(ent) then return end
	for id, j in pairs(drag.jbackup) do
		ent:ManipulateBoneJiggle(id, j)
	end
	drag.jbackup = nil
end

-- жёсткий потолок углов: LBS сечение схлопывается как cos(θ/2), к 180°
-- в ноль. ±150 — за гранью уже физический коллапс, а не эстетика.
-- Per-bone перекрытие: ED.bonelimits[boneName] = { minp=, maxp=, ... } —
-- анатомическая таблица под конкретный риг (колено в одну сторону).
ED.bonelimits = ED.bonelimits or {}
local function clampBoneAng(bonename, ang)
	local lim = bonename and ED.bonelimits[bonename] or nil
	local minp = lim and lim.minp or -150
	local maxp = lim and lim.maxp or 150
	local miny = lim and lim.miny or -150
	local maxy = lim and lim.maxy or 150
	local minr = lim and lim.minr or -150
	local maxr = lim and lim.maxr or 150
	local cp = math.Clamp(ang.p, minp, maxp)
	local cy = math.Clamp(ang.y, miny, maxy)
	local cr = math.Clamp(ang.r, minr, maxr)
	local clamped = cp ~= ang.p or cy ~= ang.y or cr ~= ang.r
	ang.p, ang.y, ang.r = cp, cy, cr
	return ang, clamped
end

-- ---------- IK: двухкостный CCD-солвер ----------
-- CCD-солвер: тянет кость-effid (её СУСТАВ, не меш) к мировой точке
-- target вращениями предков. Цепочка — 2 предка (parent, grandparent) —
-- классический two-bone IK из индустрии: бедро+колено, плечо+локоть.
--
-- Реализация — численный coordinate descent, а не аналитический CCD:
-- костные VMatrix в Source имеют нестандартные соглашения осей, и
-- аналитический перевод world->manip доказанно пляшет по знакам
-- (проверено живьём: x совпадает, y инвертирован). Вместо перевода —
-- зондирование: меряем реальное смещение эффектора от пробного поворота
-- каждой euler-компоненты и проецируем ошибку на него. Дороже, но
-- корректно по построению и не зависит от соглашений движка.
function ED.SolveIK(ent, effid, target, iterations)
	if not IsValid(ent) or not effid or effid < 0 or not target then return false end
	local chain = {}
	local p = ent:GetBoneParent(effid)
	while p and p >= 0 and #chain < 2 do
		chain[#chain + 1] = p
		p = ent:GetBoneParent(p)
	end
	if #chain == 0 then return false, "кость слишком близко к корню — некуда гнуть" end
	local eps = 4 -- probe-шаг в градусах: достаточно большой против float-шума
	for _ = 1, iterations or 4 do
		for _, joint in ipairs(chain) do
			for comp = 1, 3 do
				local epos = boneWorldPos(ent, effid)
				local err = target - epos
				if err:LengthSqr() < 0.04 then return true end
				local base = ent:GetManipulateBoneAngles(joint)
				local probe = Angle(base.p, base.y, base.r)
				if comp == 1 then probe.p = probe.p + eps
				elseif comp == 2 then probe.y = probe.y + eps
				else probe.r = probe.r + eps end
				ent:ManipulateBoneAngles(joint, probe)
				ent:SetupBones()
				local v = (boneWorldPos(ent, effid) - epos) / eps
				-- проекция ошибки на направление компоненты: точный шаг
				-- для одной оси, демпфированный против межосевой связки
				local vv = v:Dot(v)
				if vv > 0.00001 then
					local alpha = math.Clamp(v:Dot(err) / vv * 0.55, -40, 40)
					local apply = Angle(base.p, base.y, base.r)
					if comp == 1 then apply.p = apply.p + alpha
					elseif comp == 2 then apply.y = apply.y + alpha
					else apply.r = apply.r + alpha end
					apply = clampBoneAng(nil, apply)
					ent:ManipulateBoneAngles(joint, apply)
				else
					-- компонента не двигает эффектор — откат зонда
					ent:ManipulateBoneAngles(joint, base)
				end
				ent:SetupBones()
			end
		end
	end
	return true
end

-- anatomy lock: playhead в окрестности freeform-ключа активного anim-клипа
-- — анатомические клампы молчат. Окно ±0.15s: клампинг относится к позе,
-- которую ключ представляет, а не к микросекунде его времени.
function ED.FreeformKeyAtPlayhead()
	if not ED.selected then return false end
	local c = ED.ActiveIkClip and ED.ActiveIkClip(ED.selected, ED.playhead or 0)
	if not c or not c.keys then return false end
	local lt = (ED.playhead or 0) - (c.start or 0)
	for _, k in ipairs(c.keys) do
		if k.freeform and math.abs((k.time or 0) - lt) < 0.15 then return true end
	end
	return false
end

-- активный анимационный клип актёра на playhead, внутри которого живьём
-- позируются кости (IK/одиночные дрэги). Унификация: это ЛЮБОЙ
-- anim-клип, чей диапазон содержит время — флаг c.ik отмер, все методы
-- позинга суть режимы ввода поверх единого блока «Анимация». Ключи не
-- требуются — иначе первый ключ нельзя было бы поставить (курица-яйцо).
-- Старые клипы с c.ik=true читаются как обычные — миграция бесплатная.
function ED.ActiveIkClip(name, t)
	local best
	for _, tr in ipairs(ED.ActorTracks(name)) do
		for _, c in ipairs(tr.clips) do
			if c.type == "anim" then
				local st = c.start or 0
				local en = st + math.max(c.dur or 0, 0)
				if t >= st and t <= en and (not best or st > (best.start or 0)) then
					best = c
				end
			end
		end
	end
	return best
end

-- ---------- автоисправление анатомии (M12) ----------
-- Индустриальный подход к joint limits: для шаровых суставов per-axis
-- Euler-кламп некорректен (лимит одной оси зависит от вращения других),
-- правильное разложение — swing-twist: twist вокруг продольной оси кости
-- (локальный X — проверено численно: чистый roll не двигает Forward) и
-- swing — оставшееся отклонение от rest. Клампим twist в диапазон, swing —
-- в конус. Матрица вращения Angle = столбцы [F, -R, U] (X×Y=Z сходится).
local function angToQuat(a)
	local f, r, u = a:Forward(), a:Right(), a:Up()
	local m00, m01, m02 = f.x, -r.x, u.x
	local m10, m11, m12 = f.y, -r.y, u.y
	local m20, m21, m22 = f.z, -r.z, u.z
	local tr = m00 + m11 + m22
	local w, x, y, z
	if tr > 0 then
		local s = math.sqrt(tr + 1) * 2
		w = s / 4; x = (m21 - m12) / s; y = (m02 - m20) / s; z = (m10 - m01) / s
	elseif m00 > m11 and m00 > m22 then
		local s = math.sqrt(1 + m00 - m11 - m22) * 2
		w = (m21 - m12) / s; x = s / 4; y = (m01 + m10) / s; z = (m02 + m20) / s
	elseif m11 > m22 then
		local s = math.sqrt(1 + m11 - m00 - m22) * 2
		w = (m02 - m20) / s; x = (m01 + m10) / s; y = s / 4; z = (m12 + m21) / s
	else
		local s = math.sqrt(1 + m22 - m00 - m11) * 2
		w = (m10 - m01) / s; x = (m02 + m20) / s; y = (m12 + m21) / s; z = s / 4
	end
	return w, x, y, z
end

local function quatMul(w1, x1, y1, z1, w2, x2, y2, z2)
	return w1 * w2 - x1 * x2 - y1 * y2 - z1 * z2,
		w1 * x2 + x1 * w2 + y1 * z2 - z1 * y2,
		w1 * y2 - x1 * z2 + y1 * w2 + z1 * x2,
		w1 * z2 + x1 * y2 - y1 * x2 + z1 * w2
end

-- quat -> Angle. Порядок композиции Source выведен из проб: R = Rz(y)·Ry(p)·Rx(r)
-- (pitch 90 уводит Forward в -Z, roll не трогает Forward). Извлечение:
-- sp = -m20, y = atan2(m10, m00), r = atan2(m21, m22).
local function quatToAng(w, x, y, z)
	local len = math.sqrt(w * w + x * x + y * y + z * z)
	if len < 1e-9 then return Angle(0, 0, 0) end
	w, x, y, z = w / len, x / len, y / len, z / len
	local m00 = 1 - 2 * (y * y + z * z)
	local m10 = 2 * (x * y + w * z)
	local m20 = 2 * (x * z - w * y)
	local m21 = 2 * (y * z + w * x)
	local m22 = 1 - 2 * (x * x + y * y)
	local sp = math.Clamp(-m20, -1, 1)
	local p = math.deg(math.asin(sp))
	local cp = math.cos(math.rad(p))
	local yy, rr
	if math.abs(cp) > 1e-4 then
		yy = math.deg(math.atan2(m10, m00))
		rr = math.deg(math.atan2(m21, m22))
	else
		-- gimbal lock: pitch ±90, roll обнуляем, yaw вытягиваем из остатка
		yy = math.deg(math.atan2(-2 * (x * y - w * z), 1 - 2 * (x * x + z * z)))
		rr = 0
	end
	return Angle(p, yy, rr)
end

-- анатомические лимиты рига кота по паттернам имён костей.
-- cone — максимальное swing-отклонение от rest в любую сторону (градусы),
-- twistmin/max — крутка вокруг продольной оси, posbudget — бюджет сдвига
-- в юнитах (трансляция рвёт кожу shear'ом, поэтому маленький),
-- scalemin/max — допустимый масштаб по осям. Числа — биомеханика ROM,
-- зауженная под стилизованного кота; конус симметричен (v1 не различает
-- сгиб/разгиб — гиперэкстензия внутри конуса пройдёт, это документированный
-- компромисс: разнонаправленные лимиты требуют знания осей сгиба рига).
-- force-assign осознанно (не `or`): иначе hot-reload не обновляет таблицу —
-- старые паттерны переживают редеплой (поймано живьём).
ED.anatomylimits = {
	-- числа — AAOS/Norkin&White ROM-таблицы (ресерч 2026-11-28), адаптированные
	-- под стилизованного кота: elbow twist ±80 = пронация/супинация предплечья,
	-- spine ±10 на сегмент (×3 сегмента ≈ табличные 30°), knee ±10 — колено
	-- почти не скручивается. Кошачий позвоночник гибче человеческого — конусы
	-- слегка шире человеческих.
	-- режим «плотный плюш» (anti-pinch): все лимиты зажаты ниже
	-- зоны LBS-деградации меша (залом ~60°, кручение ~40°) —
	-- сустав физически не доходит до сплющивания
	{ pat = "j_head", cone = 25, twistmin = -20, twistmax = 20, posbudget = 1 },
	{ pat = "j_neck", cone = 25, twistmin = -20, twistmax = 20, posbudget = 1 },
	{ pat = "j_spine", cone = 25, twistmin = -20, twistmax = 20, posbudget = 1 },
	{ pat = "j_pelvis", cone = 20, twistmin = -15, twistmax = 15, posbudget = 2 },
	{ pat = "j_root", cone = 10, twistmin = -10, twistmax = 10, posbudget = 2 },
	{ pat = "clavicle", cone = 25, twistmin = -15, twistmax = 15, posbudget = 0.5 },
	{ pat = "shoulder", cone = 55, twistmin = -30, twistmax = 30, posbudget = 1 },
	-- локти разнесены по сторонам: ось yaw у зеркальных костей
	-- имеет обратный знак — проверено скриншотами: левый flex=+y
	-- (предплечье к груди), правый flex=-y; -y/+y = выворот назад
	{ pat = "l_elbow", cone = 65, twistmin = -25, twistmax = 25, posbudget = 0.5, bend = { { axis = "p", min = 0, max = 65 }, { axis = "y", min = 0, max = 65 } } },
	{ pat = "r_elbow", cone = 65, twistmin = -25, twistmax = 25, posbudget = 0.5, bend = { { axis = "p", min = 0, max = 65 }, { axis = "y", min = -65, max = 0 } } },
	{ pat = "elbow", cone = 65, twistmin = -25, twistmax = 25, posbudget = 0.5, bend = { { axis = "p", min = 0, max = 65 } } },
	{ pat = "wrist", cone = 35, twistmin = -15, twistmax = 15, posbudget = 0.5 },
	{ pat = "femur", cone = 55, twistmin = -30, twistmax = 30, posbudget = 1 },
	{ pat = "knee", cone = 65, twistmin = -25, twistmax = 25, posbudget = 0.5, bend = { axis = "p", min = 0, max = 65 } },
	{ pat = "heel", cone = 35, twistmin = -15, twistmax = 15, posbudget = 0.5 },
	{ pat = "foot", cone = 35, twistmin = -15, twistmax = 15, posbudget = 0.5 },
	{ pat = "tail", cone = 80, twistmin = -90, twistmax = 90, posbudget = 1 },
	{ pat = "ear", cone = 50, twistmin = -30, twistmax = 30, posbudget = 0.5 },
}
local ANAT_DEFAULT = { cone = 45, twistmin = -25, twistmax = 25, posbudget = 2 }

function ED.AnatomyLimitsFor(bonename)
	for _, l in ipairs(ED.anatomylimits) do
		if string.find(bonename or "", l.pat, 1, true) then return l end
	end
	return ANAT_DEFAULT
end

-- нормализация угла манипуляции кости в анатомические рамки.
-- Возвращает исправленный Angle и отчёт (или nil если ничего не резалось).
local function normAngle360(x)
	x = (x + 180) % 360 - 180
	return x
end

function ED.ClampBoneAnatomy(bonename, ang, lim)
	lim = lim or ED.AnatomyLimitsFor(bonename)
	local w, x, y, z = angToQuat(ang)
	-- twist = проекция векторной части на ось X кости
	local tw_len = math.sqrt(w * w + x * x)
	local tw, tx
	if tw_len < 1e-9 then tw, tx = 1, 0 else tw, tx = w / tw_len, x / tw_len end
	-- swing = q * conj(twist)
	local sw, sx, sy, sz = quatMul(w, x, y, z, tw, -tx, 0, 0)
	-- угол twist: 2·atan2(tx, tw) в [-180,180]
	local twistdeg = normAngle360(math.deg(2 * math.atan2(tx, tw)))
	-- угол swing: 2·acos(sw), знак через векторную часть
	local swlen = math.sqrt(sx * sx + sy * sy + sz * sz)
	local swingdeg = math.deg(2 * math.atan2(swlen, sw))
	if swingdeg > 180 then swingdeg = swingdeg - 360 end
	local report = {}
	local ctw = math.Clamp(twistdeg, lim.twistmin, lim.twistmax)
	if ctw ~= twistdeg then report[#report + 1] = string.format("twist %.0f→%.0f", twistdeg, ctw) end
	local csw = swingdeg
	if swingdeg > lim.cone then
		csw = lim.cone
		report[#report + 1] = string.format("swing %.0f→%.0f", swingdeg, csw)
	end
	-- пересборка: twist' из ctw вокруг X
	local hr = math.rad(ctw / 2)
	local ntw, ntx = math.cos(hr), math.sin(hr)
	-- swing' = тот же swing, масштабированный до csw вокруг своей оси
	local nsw, nsx, nsy, nsz
	if swlen < 1e-9 or swingdeg == csw then
		nsw, nsx, nsy, nsz = sw, sx, sy, sz
	else
		local ax, ay, az = sx / swlen, sy / swlen, sz / swlen
		local hs = math.rad(csw / 2)
		local s = math.sin(hs)
		nsw, nsx, nsy, nsz = math.cos(hs), ax * s, ay * s, az * s
	end
	-- q' = swing' · twist'
	local fw, fx, fy, fz = quatMul(nsw, nsx, nsy, nsz, ntw, ntx, 0, 0)
	local out = quatToAng(fw, fx, fy, fz)
	-- шарнирные суставы (elbow/knee): односторонний сгиб — каждая
	-- ось из списка клампится в свой [min, max]; 0 = прямой сустав,
	-- выворот в обратную сторону запрещён. bend — список или одиночная
	if lim.bend then
		local bends = lim.bend.axis and { lim.bend } or lim.bend
		for _, b in ipairs(bends) do
			local v = normAngle360(out[b.axis] or 0)
			local cv = math.Clamp(v, b.min, b.max)
			if cv ~= v then
				out[b.axis] = cv
				report[#report + 1] = string.format("bend %s %.0f→%.0f", b.axis, v, cv)
			end
		end
	end
	return out, (#report > 0) and table.concat(report, ", ") or nil
end

-- полное исправление одной кости: rotation через swing-twist, position —
-- кламп длины в бюджет (shear-кiller), scale — в диапазон по осям.
-- Применяет на энтити и возвращает отчёт строкой или nil.
function ED.FixBoneAnatomy(ent, boneid, bonename)
	if not IsValid(ent) then return nil end
	bonename = bonename or ent:GetBoneName(boneid)
	local lim = ED.AnatomyLimitsFor(bonename)
	local parts = {}
	local ang = ent:GetManipulateBoneAngles(boneid)
	if math.abs(ang.p) > 0.01 or math.abs(ang.y) > 0.01 or math.abs(ang.r) > 0.01 then
		local fixed, rep = ED.ClampBoneAnatomy(bonename, ang)
		if rep then
			ent:ManipulateBoneAngles(boneid, fixed)
			parts[#parts + 1] = "ang[" .. rep .. "]"
		end
	end
	local pos = ent:GetManipulateBonePosition(boneid)
	local plen = pos:Length()
	if plen > lim.posbudget then
		local np = pos * (lim.posbudget / plen)
		ent:ManipulateBonePosition(boneid, np)
		parts[#parts + 1] = string.format("pos %.1f→%.1f", plen, lim.posbudget)
	end
	local sc = ent:GetManipulateBoneScale(boneid)
	local smin, smax = lim.scalemin or 0.6, lim.scalemax or 1.6
	local nsx = math.Clamp(sc.x, smin, smax)
	local nsy = math.Clamp(sc.y, smin, smax)
	local nsz = math.Clamp(sc.z, smin, smax)
	-- epsilon: float-погрешность геттера (1.6000000238) не считается правкой
	if math.abs(nsx - sc.x) > 0.001 or math.abs(nsy - sc.y) > 0.001 or math.abs(nsz - sc.z) > 0.001 then
		ent:ManipulateBoneScale(boneid, Vector(nsx, nsy, nsz))
		parts[#parts + 1] = string.format("scale (%.1f %.1f %.1f)", sc.x, sc.y, sc.z)
	end
	if #parts == 0 then return nil end
	return table.concat(parts, " ")
end

-- исправление всех костей актёра: валидные позы проходят без изменений
-- (кламп не трогает то, что в рамках), резаться будет только сломанное.
function ED.FixActorAnatomy(name)
	local a = name and ED.actors[name]
	if not a or not IsValid(a.ent) then return 0 end
	local ent = a.ent
	ent:SetupBones()
	local fixed = 0
	for i = 0, (ent:GetBoneCount() or 0) - 1 do
		local rep = ED.FixBoneAnatomy(ent, i)
		if rep then
			fixed = fixed + 1
			print("[Анатомия] " .. ent:GetBoneName(i) .. ": " .. rep)
		end
	end
	if fixed == 0 then print("[Анатомия] всё в рамках, резать нечего") end
	return fixed
end

function ED.TryBonePick()
	if not ED.boneedit then return false end
	local ent = selEnt()
	if not ent then return false end
	ent:SetupBones()
	local mx, my = input.GetCursorPos()
	local best, bestd = nil, 16
	for i = 0, (ent:GetBoneCount() or 0) - 1 do
		local pos = boneWorldPos(ent, i)
		local sx, sy = worldToScreen(pos)
		if sx then
			local d = math.sqrt((sx - mx) ^ 2 + (sy - my) ^ 2)
			if d < bestd then
				bestd = d
				best = i
			end
		end
	end
	if not best then return false end
	local bname = ent:GetBoneName(best)
	if input.IsKeyDown(KEY_LSHIFT) then
		-- shift+клик: toggle кости в выборке, добавленная становится активной
		if ED.selbones[bname] and bname ~= ED.selectedBone then
			ED.selbones[bname] = nil
		else
			ED.selbones[bname] = true
			ED.selectedBone = bname
		end
	else
		ED.selbones = { [bname] = true }
		ED.selectedBone = bname
	end
	if ED.RefreshPanel then ED.RefreshPanel() end
	print("[Editor] кость: " .. tostring(bname))
	return true
end

function ED.StartBoneModalTransform(kind)
	local ent = selEnt()
	if not ent then print("[Editor] сначала выбери актёра") return false end
	local bone = selectedBone(ent)
	if not bone then print("[Editor] сначала выбери кость кликом по скелету или в списке") return false end
	if ED.drag and ED.drag.modal then ED.CancelModalTransform() end
	ED.UndoPush("bone_modal_" .. kind, "bone-" .. kind .. " (modal)")

	local mx, my = input.GetCursorPos()
	local bp = boneWorldPos(ent, bone)
	local cx, cy = worldToScreen(bp)
	local bpos = ent:GetManipulateBonePosition(bone)
	local bang = ent:GetManipulateBoneAngles(bone)
	local bscale = ent:GetManipulateBoneScale(bone)
	local viewaxis = ED.camang:Forward()
	local drag = {
		kind = "bone" .. kind, modal = true, bone = bone, bonename = ED.selectedBone,
		startx = mx, starty = my,
		startpos = bp,
		startbonepos = Vector(bpos.x, bpos.y, bpos.z),
		startboneang = Angle(bang.p, bang.y, bang.r),
		startbonescale = Vector(bscale.x, bscale.y, bscale.z),
		plane = ED.camang:Forward(),
		centerx = cx or mx,
		centery = cy or my,
		lastpolar = screenPolar(cx or mx, cy or my, mx, my),
		axis = kind == "rotate" and viewaxis or nil,
		rotsign = kind == "rotate" and rotationScreenSign(bp, viewaxis) or 1,
	}
	if drag.axis then drag.localaxis = boneLocalAxis(ent, bone, drag.axis) end
	if kind == "move" then
		local r0, rd = ED.mouseRay()
		drag.starthit = rayPlaneHit(r0, rd, bp, drag.plane)
	end
	ED.drag = drag
	print("[Editor] bone-" .. kind .. " modal: ЛКМ/Enter — применить, ПКМ/Esc — отмена")
	return true
end

-- ---------- Blender-modal transform ----------
-- G/R/S запускают transform без захвата ручки гизмо: мышь уже управляет
-- позой, ЛКМ/Enter подтверждают, ПКМ/Esc отменяют. Во время modal X/Y/Z
-- выбирают мировую ось; повторное нажатие снимает ограничение.
local MODAL_AXES = {
	[KEY_X] = Vector(1, 0, 0),
	[KEY_Y] = Vector(0, 1, 0),
	[KEY_Z] = Vector(0, 0, 1),
}

local function modalAxisName(axis)
	if not axis then return "свободно" end
	if axis.x ~= 0 then return "X" end
	if axis.y ~= 0 then return "Y" end
	return "Z"
end

function ED.StartModalTransform(kind)
	local ent, a = selEnt()
	if not ent then print("[Editor] сначала выбери актёра") return false end
	if ED.drag and ED.drag.modal then ED.CancelModalTransform() end
	ED.UndoPush("modal_" .. kind, kind .. "-трансформ (modal)")

	local mx, my = input.GetCursorPos()
	local pos, ang = ent:GetPos(), ent:GetAngles()
	local drag = {
		kind = kind, modal = true,
		startpos = Vector(pos.x, pos.y, pos.z),
		startang = Angle(ang.p, ang.y, ang.r),
		startscale = a.scale or 1,
		startx = mx, starty = my,
		plane = ED.camang:Forward(),
	}
	if kind == "move" then
		local r0, rd = ED.mouseRay()
		drag.starthit = rayPlaneHit(r0, rd, pos, drag.plane)
	elseif kind == "rotate" then
		local cx, cy = worldToScreen(pos)
		drag.axis = ED.camang:Forward()
		drag.centerx, drag.centery = cx or mx, cy or my
		drag.lastpolar = screenPolar(drag.centerx, drag.centery, mx, my)
		drag.accum = 0
		drag.rotsign = rotationScreenSign(pos, drag.axis)
	end
	capturePoseSync(drag)
	ED.drag = drag
	print("[Editor] " .. kind .. "-modal: ЛКМ/Enter — применить, ПКМ/Esc — отмена, X/Y/Z — ось")
	return true
end

function ED.CancelModalTransform()
	local drag = ED.drag
	if not drag or not drag.modal then return end
	local ent, a = selEnt()
	if drag.bone then
		if ent then
			ent:ManipulateBonePosition(drag.bone, drag.startbonepos)
			ent:ManipulateBoneAngles(drag.bone, drag.startboneang)
			ent:ManipulateBoneScale(drag.bone, drag.startbonescale)
			-- отмена обязана вернуть ВСЮ выборку, не только активную кость
			for _, b in ipairs(drag.bonelist or {}) do
				ent:ManipulateBonePosition(b.id, b.pos)
				ent:ManipulateBoneAngles(b.id, b.ang)
				ent:ManipulateBoneScale(b.id, b.scale)
			end
			-- IK-дрэг крутит предков энд-эффектора — их откат отдельно
			for _, cb in ipairs(drag.ikchain or {}) do
				ent:ManipulateBoneAngles(cb.id, cb.ang)
			end
			if drag.ikchain then ent:SetupBones() end
			restoreJiggle(ent, drag)
		end
		ED.drag = nil
		print("[Editor] bone-transform отменён")
		return
	end
	if ent then
		ent:SetPos(drag.startpos)
		ent:SetAngles(drag.startang)
		a.scale = drag.startscale
		ent:SetModelScale(drag.startscale, 0.000001)
		-- и остальные выделенные актёры — та же симметрия отмены
		for name, st in pairs(drag.multi or {}) do
			local aa = ED.actors[name]
			if aa and IsValid(aa.ent) then
				aa.ent:SetPos(st.pos)
				aa.ent:SetAngles(st.ang)
				aa.scale = st.scale
				aa.ent:SetModelScale(st.scale, 0.000001)
			end
		end
	end
	-- данные анимации восстанавливаются из снапшотов целиком: relocation
	-- писал во все клипы/ключи, отмена обязана быть симметричной
	if drag.animsnap then restoreAnimPosData(ED.selected, drag.animsnap) end
	for name, msnap in pairs(drag.multisnaps or {}) do
		restoreAnimPosData(name, msnap)
	end
	ED.drag = nil
	print("[Editor] transform отменён")
end

function ED.ConfirmModalTransform()
	local drag = ED.drag
	if not drag or not drag.modal then return end
	if drag.bone then
		local ent, a = selEnt()
		if ent then restoreJiggle(ent, drag) end
		print("[Editor] bone-transform применён; захват — ключом в редакторе анимации (I)")
		ED.drag = nil
		return
	end
	ED.drag = nil
	print("[Editor] transform применён")
end

function ED.ModalSetAxis(axiskey)
	local drag = ED.drag
	if not drag or not drag.modal then return end
	local axis = MODAL_AXES[axiskey]
	if not axis then return end
	if drag.bone then
		if drag.kind == "bonescale" then return end
		if drag.kind == "bonemove" then
			drag.axis = drag.axis == axis and nil or axis
		elseif drag.kind == "bonerotate" then
			local ent = selEnt()
			if not ent then return end
			if drag.axis == axis then
				drag.axis = ED.camang:Forward()
			else
				drag.axis = axis
			end
			drag.localaxis = boneLocalAxis(ent, drag.bone, drag.axis)
			local bp = boneWorldPos(ent, drag.bone)
			local cx, cy = worldToScreen(bp)
			local mx, my = input.GetCursorPos()
			drag.centerx, drag.centery = cx or mx, cy or my
			drag.lastpolar = screenPolar(drag.centerx, drag.centery, mx, my)
			drag.rotsign = rotationScreenSign(bp, drag.axis)
		end
		print("[Editor] bone-ось: " .. modalAxisName(drag.axis))
		return
	end
	if drag.kind == "scale" then return end
	if drag.kind == "move" then
		drag.axis = drag.axis == axis and nil or axis
	elseif drag.kind == "rotate" then
		local ent = selEnt()
		if not ent then return end
		if drag.axis == axis then
			drag.axis = ED.camang:Forward()
		else
			drag.axis = axis
		end
		-- смена оси продолжается от уже достигнутого угла без скачка назад
		local ang = ent:GetAngles()
		drag.startang = Angle(ang.p, ang.y, ang.r)
		drag.accum = 0
		local cx, cy = worldToScreen(ent:GetPos())
		local mx, my = input.GetCursorPos()
		drag.centerx, drag.centery = cx or mx, cy or my
		drag.lastpolar = screenPolar(drag.centerx, drag.centery, mx, my)
		drag.rotsign = rotationScreenSign(ent:GetPos(), drag.axis)
	end
	print("[Editor] ось: " .. modalAxisName(drag.axis))
end

-- tap-хоткеи Blender. Срабатывание по короткому отпусканию, а не по
-- нажатию: удержание S должно остаться камерным полётом назад.
local function modalKeyTap(key, dt)
	dt = dt or 0.22
	if input.IsKeyDown(key) then return false, true end
	return true, false
end

local function startTransformHotkey(kind)
	if ED.boneedit then return ED.StartBoneModalTransform(kind) end
	return ED.StartModalTransform(kind)
end

JazzReb.Sched.Think("JazzReb_CS_EditorModalHotkeys", function()
	if not ED.active or ED.previewing or typingInField() then
		ED._modalkeyheld = {}
		return
	end
	ED._modalkeyheld = ED._modalkeyheld or {}
	if ED.camhold or CurTime() - (ED._camholdend or -10) < 0.18 then
		ED._modalkeyheld = {}
		return
	end

	local drag = ED.drag
	if drag and drag.modal then
		for key in pairs(MODAL_AXES) do
			local down = input.IsKeyDown(key)
			if down and not ED._modalkeyheld[key] then ED.ModalSetAxis(key) end
			ED._modalkeyheld[key] = down
		end
		local enter = input.IsKeyDown(KEY_ENTER)
		if enter and not ED._modalkeyheld[KEY_ENTER] then ED.ConfirmModalTransform() end
		ED._modalkeyheld[KEY_ENTER] = enter
		local esc = input.IsKeyDown(KEY_ESCAPE)
		if esc and not ED._modalkeyheld[KEY_ESCAPE] then ED.CancelModalTransform() end
		ED._modalkeyheld[KEY_ESCAPE] = esc
		return
	end

	-- тряпичный драг: все tap-команды молчат — посреди хвата иначе
	-- стартует modal-трансформ, который нельзя ни завершить, ни
	-- отменить (мышиный ввод до конца драга заблокирован)
	if ED.puppet and ED.puppet.drag then return end

	local ctrl = input.IsKeyDown(KEY_LCONTROL) or input.IsKeyDown(KEY_RCONTROL)
	local shift = input.IsKeyDown(KEY_LSHIFT) or input.IsKeyDown(KEY_RSHIFT)
	local sdown = input.IsKeyDown(KEY_S)
	if ctrl and sdown and not ED._modalkeyheld.ctrls then
		ED._savetaptime = CurTime()
		if ED.ApplyMeta then ED.ApplyMeta() end
		if shift then
			local ok, path = ED.ExportSceneLua()
			print("[Editor] экспорт: " .. tostring(path))
		else
			local ok, path = ED.SaveProject()
			print("[Editor] проект: " .. tostring(path))
		end
	end
	ED._modalkeyheld.ctrls = ctrl and sdown

	-- Ctrl+C/V — копипаст ключей редактора анимации (блендер). Edge на
	-- keydown, не tap: комбо с модификатором не обязано быть коротким.
	if ED.AnimEditorOpen and ED.AnimEditorOpen() then
		local cdown = input.IsKeyDown(KEY_C)
		if ctrl and cdown and not ED._modalkeyheld.ctrlc then
			ED.AnimEditorCopyKeys()
		end
		ED._modalkeyheld.ctrlc = ctrl and cdown
		local vdown = input.IsKeyDown(KEY_V)
		if ctrl and vdown and not ED._modalkeyheld.ctrlv then
			ED.AnimEditorPasteKeys()
		end
		ED._modalkeyheld.ctrlv = ctrl and vdown
		-- F — freeform-toggle выбранных ключей: per-keyframe отключение
		-- анатомической защиты (осознанные вывороты вне лимитов)
		local fdown = input.IsKeyDown(KEY_F)
		if fdown and not ED._modalkeyheld.freeform then
			ED.AnimEditorToggleFreeform()
		end
		ED._modalkeyheld.freeform = fdown
	end

	-- X удаляет актёра — но НЕ во время тяги: в modal-трансформе X/Y/Z
	-- выбирают ось, и удаление актёра посреди дрэга было бы катастрофой.
	-- С открытым редактором анимации и выбранным ключом X работает как в
	-- Blender по выделению области — удаляет ключ, а не актёра.
	local xdown = input.IsKeyDown(KEY_X)
	if xdown and not ED._modalkeyheld[KEY_X] and not ED.drag then
		if ED.AnimEditorOpen and ED.AnimEditorOpen() and ED.aed and ED.aed.selkey then
			ED.AnimEditorDeleteKey()
		elseif ED.selected then
			ED.UndoPush("delete_actor", "удаление актёра " .. tostring(ED.selected))
			ED.DeleteActor(ED.selected)
			if ED.RefreshPanel then ED.RefreshPanel() end
			print("[Editor] актёр удалён")
		end
	end
	ED._modalkeyheld[KEY_X] = xdown

	-- Alt+B — выделить/снять все кости разом (все кости в маску
	-- тряпички/мультидрэга одной комбинацией, голый B — bone-режим).
	-- altb — метка «комбо живо в последний тик»: B-тап после
	-- отпускания комбо ею глушится, иначе bone-режим переключался бы.
	local altb = (input.IsKeyDown(KEY_LALT) or input.IsKeyDown(KEY_RALT))
		and input.IsKeyDown(KEY_B)
	if altb then
		if not ED._modalkeyheld.altbheld then ED.SelectAllBones() end
		ED._modalkeyheld.altbheld = true
		ED._modalkeyheld.altb = CurTime()
	else
		ED._modalkeyheld.altbheld = nil
	end

	-- Tap-действия не мешают камере: удержание WASD/Space по-прежнему
	-- полёт, а короткий тап — редакторская команда.
	local taps = {
		[KEY_G] = function() startTransformHotkey("move") end,
		[KEY_R] = function() startTransformHotkey("rotate") end,
		[KEY_S] = function()
			if ctrl or CurTime() - (ED._savetaptime or -10) < 0.5 then return end
			startTransformHotkey("scale")
		end,
		[KEY_B] = function()
			-- Alt+B недавно выделил все кости — отпускание B не должно
			-- дёргать bone-режим (тап на той же клавише)
			if CurTime() - (ED._modalkeyheld.altb or -9) < 0.4 then return end
			-- как в Blender хоткеи контекстные по editor area: над dope sheet
			-- B армирует box-select ключей, в 3D-вью — переключает bone-режим
			if ED.AnimEditorMouseOver and ED.AnimEditorMouseOver() then
				ED.AnimEditorToggleBoxSelect()
				return
			end
			ED.boneedit = not ED.boneedit
			print("[Editor] bone-режим: " .. (ED.boneedit and "вкл" or "выкл"))
		end,
		[KEY_SPACE] = function() ED.TimelinePlay() end,
		[KEY_I] = function()
			-- ключ в редакторе анимации на текущем playhead (Blender: I)
			if ED.AnimEditorOpen and ED.AnimEditorOpen() then
				ED.AnimEditorInsertKey()
			end
		end,
		[KEY_D] = function()
			if not shift or not ED.selclip then return end
			ED.UndoPush()
			if ED.DuplicateClip(ED.selclip.track, ED.selclip.clip) then
				if ED.RefreshTimeline then ED.RefreshTimeline() end
				print("[Editor] клип продублирован")
			end
		end,
	}
	for key, fn in pairs(taps) do
		local down = input.IsKeyDown(key)
		local t = ED._modalkeyheld[key]
		if down and not t then
			ED._modalkeyheld[key] = CurTime()
		elseif not down and t then
			ED._modalkeyheld[key] = nil
			if type(t) == "number" and CurTime() - t < 0.28 then fn() end
		end
	end
end)

-- захват гизмо кости: те же стрелки/кольца/кубики, что у актёра,
-- но на выбранном суставе. Дрэг удержанием, не modal.
local function tryBoneGizmoGrab(ent, a)
	local bone = selectedBone(ent)
	if not bone then return false end
	local mx, my = gui.MouseX(), gui.MouseY()
	local bp = boneWorldPos(ent, bone)
	local len = gizmoLen(ent, a) * 0.55

	if ED.gizmode == "move" then
		local o2d = screenPoint(bp)
		for _, ax in ipairs(AXES) do
			local tip = bp + ax.dir * len
			if screenSegDist(o2d, screenPoint(tip), mx, my) < 14 then
				local r0, rd = ED.mouseRay()
				local plane = ED.camang:Forward()
				local bpos = ent:GetManipulateBonePosition(bone)
				ED.drag = {
					kind = "bonemove", bone = bone, bonename = ED.selectedBone,
					axis = ax.dir,
					startpos = bp,
					startbonepos = Vector(bpos.x, bpos.y, bpos.z),
					plane = plane,
					starthit = rayPlaneHit(r0, rd, bp, plane),
				}
				ED.UndoPush("drag_bone_move", "сдвиг кости")
				return true
			end
		end
	elseif ED.gizmode == "rotate" then
		local segments = 48
		local radius = len * 0.8
		local bestd, bestaxis = math.huge, nil
		for _, ax in ipairs(AXES) do
			for i = 1, segments do
				local p1 = ringPoint(bp, ax.dir, radius, i / segments * 360)
				local p2 = ringPoint(bp, ax.dir, radius, (i + 1) / segments * 360)
				local d = screenSegDist(screenPoint(p1), screenPoint(p2), mx, my)
				if d < bestd then
					bestd = d
					bestaxis = ax
				end
			end
		end
		if bestd < 14 and bestaxis then
			local cx, cy = worldToScreen(bp)
			if not cx then return false end
			local bang = ent:GetManipulateBoneAngles(bone)
			ED.drag = {
				kind = "bonerotate", bone = bone, bonename = ED.selectedBone,
				axis = bestaxis.dir,
				localaxis = boneLocalAxis(ent, bone, bestaxis.dir),
				startboneang = Angle(bang.p, bang.y, bang.r),
				centerx = cx, centery = cy,
				lastpolar = screenPolar(cx, cy, mx, my),
				accum = 0,
				rotsign = rotationScreenSign(bp, bestaxis.dir),
			}
			ED.UndoPush("drag_bone_rotate", "поворот кости")
			return true
		end
	elseif ED.gizmode == "scale" then
		local o2d = screenPoint(bp)
		for _, ax in ipairs(AXES) do
			local tip = bp + ax.dir * len
			if screenSegDist(o2d, screenPoint(tip), mx, my) < 14 then
				local bs = ent:GetManipulateBoneScale(bone)
				ED.drag = {
					kind = "bonescale", bone = bone, bonename = ED.selectedBone,
					startx = mx,
					startbonescale = Vector(bs.x, bs.y, bs.z),
				}
				ED.UndoPush("drag_bone_scale", "масштаб кости")
				return true
			end
		end
	end
	return false
end

-- попытка захвата гизмо кликом; true если захватили
function ED.TryGizmoGrab()
	local ent, a = selEnt()
	if not ent then return false end
	if ED.boneedit then return tryBoneGizmoGrab(ent, a) end
	local mx, my = gui.MouseX(), gui.MouseY()
	local origin = ent:GetPos()
	if ED.gizmode == "rotate" then origin = rotPivotWorld(ent) end
	local len = gizmoLen(ent, a)

	if ED.gizmode == "move" then
		local o2d = screenPoint(origin)
		for _, ax in ipairs(AXES) do
			local tip = origin + ax.dir * len
			if screenSegDist(o2d, screenPoint(tip), mx, my) < 14 then
				local r0, rd = ED.mouseRay()
				local plane = ED.camang:Forward()
				ED.drag = {
					kind = "move",
					axis = ax.dir,
					startpos = ent:GetPos(),
					plane = plane,
					starthit = rayPlaneHit(r0, rd, origin, plane),
					undopushed = true,
				}
				capturePoseSync(ED.drag)
				ED.UndoPush("drag_move", "перемещение актёра")
				return true
			end
		end
	elseif ED.gizmode == "rotate" then
		local segments = 48
		local radius = len * 0.8
		local bestd, bestaxis = math.huge, nil
		for _, ax in ipairs(AXES) do
			for i = 0, segments - 1 do
				local p1 = ringPoint(origin, ax.dir, radius, i / segments * 360)
				local p2 = ringPoint(origin, ax.dir, radius, (i + 1) / segments * 360)
				local d = screenSegDist(screenPoint(p1), screenPoint(p2), mx, my)
				if d < bestd then
					bestd = d
					bestaxis = ax
				end
			end
		end
		if bestd < 14 and bestaxis then
			local cx, cy = worldToScreen(origin)
			if not cx then return false end
			local ang = ent:GetAngles()
			ED.drag = {
				kind = "rotate",
				axis = bestaxis.dir,
				startang = Angle(ang.p, ang.y, ang.r),
				centerx = cx,
				centery = cy,
				lastpolar = screenPolar(cx, cy, mx, my),
				accum = 0,
				rotsign = rotationScreenSign(origin, bestaxis.dir),
			}
			capturePoseSync(ED.drag)
			ED.UndoPush("drag_rotate", "поворот актёра")
			return true
		end
	elseif ED.gizmode == "scale" then
		-- кубики на концах осей; захват любого — единый uniform-дрэг
		local o2d = screenPoint(origin)
		for _, ax in ipairs(AXES) do
			local tip = origin + ax.dir * len
			if screenSegDist(o2d, screenPoint(tip), mx, my) < 14 then
				ED.drag = {
					kind = "scale",
					startx = mx,
					startscale = a.scale or 1,
				}
				ED.UndoPush("drag_scale", "масштаб актёра")
				return true
			end
		end
	end
	return false
end

-- drag живёт в глобальном ED и переживает hot-reload. Если старая/тестовая
-- таблица не соответствует текущей схеме, её надо один раз отбросить,
-- а не падать в per-frame хуке тысячами ошибок.
local function dragStateValid(drag)
	if type(drag) ~= "table" or type(drag.kind) ~= "string" then return false end
	local function num(v) return type(v) == "number" end
	if drag.bone then
		if type(drag.bone) ~= "number" then return false end
		if drag.kind == "bonemove" then
			return isvector(drag.startpos) and isvector(drag.plane) and isvector(drag.startbonepos)
		elseif drag.kind == "bonerotate" then
			return drag.startboneang and num(drag.centerx) and num(drag.centery) and num(drag.lastpolar) and num(drag.rotsign)
		elseif drag.kind == "bonescale" then
			return num(drag.startx) and isvector(drag.startbonescale)
		end
		return false
	end
	if drag.kind == "move" then
		return isvector(drag.startpos) and isvector(drag.plane) and (drag.modal or isvector(drag.axis))
	elseif drag.kind == "rotate" then
		return drag.startang and isvector(drag.axis) and num(drag.centerx) and num(drag.centery) and num(drag.lastpolar) and num(drag.rotsign) and (drag.modal or num(drag.accum))
	elseif drag.kind == "scale" then
		return num(drag.startx) and num(drag.startscale)
	end
	return false
end

-- ведение дрэга каждый кадр. Курсор виден (состояние CURSOR) —
-- gui.MousePos/ScreenToVector валидны. Основной release — GUIMouseReleased,
-- а input.IsMouseDown здесь только страховка от release, потерянного
-- при отпускании кнопки над vgui-панелью.
JazzReb.Sched.Think("JazzReb_CS_EditorGizmoDrag", function()
	if not ED.active then ED.drag = nil return end
	local drag = ED.drag
	if not drag then return end
	if not dragStateValid(drag) then
		if not drag._badstatewarned then
			drag._badstatewarned = true
			print("[Editor] отброшен повреждённый drag-state типа " .. tostring(drag.kind))
		end
		ED.drag = nil
		return
	end
	-- release над панелью не доходит до GUIMouseReleased; без этой
	-- страховки актёр навсегда едет за курсором
	if not drag.modal and not input.IsMouseDown(MOUSE_LEFT) then
		-- дрэг завершён отпусканием: возвращаем джигл-костям физику
		local ent2 = selEnt()
		if ent2 then restoreJiggle(ent2, drag) end
		ED.drag = nil
		return
	end

	local ent, a = selEnt()
	if not ent then ED.drag = nil return end

	if drag.bone then
		-- ленивый захват стартовых поз остальных выделенных костей:
		-- одно место вместо четырёх точек захвата (урок экономии диффа)
		if not drag.bonelist then
			drag.bonelist = {}
			-- джигл-кости глушим на время дрэга: физика перезаписывает
			-- манипуляцию каждый кадр, позировать болтающуюся кость нельзя
			backupJiggleAndDisable(ent, drag, drag.bone)
			if ED.SelBones then
				for _, b in ipairs(ED.SelBones(ent)) do
					if b.id ~= drag.bone then
						backupJiggleAndDisable(ent, drag, b.id)
						drag.bonelist[#drag.bonelist + 1] = {
							id = b.id,
							pos = ent:GetManipulateBonePosition(b.id),
							ang = ent:GetManipulateBoneAngles(b.id),
							scale = ent:GetManipulateBoneScale(b.id),
							localaxis = drag.axis and boneLocalAxis(ent, b.id, drag.axis) or nil,
						}
					end
				end
			end
		end
		if drag.kind == "bonemove" then
			local r0, rd = ED.mouseRay()
			local hit = drag.starthit and rayPlaneHit(r0, rd, drag.startpos, drag.plane) or nil
			if hit then
				local delta = hit - drag.starthit
				if input.IsKeyDown(KEY_LSHIFT) then delta = delta * 0.25 end
				if drag.axis then
					local amount = delta:Dot(drag.axis)
					if input.IsKeyDown(KEY_LCONTROL) then amount = math.floor(amount + 0.5) end
					delta = drag.axis * amount
				end
				-- IK-режим: move-дрэг кости в активном Аним-IK клипе тянет её
				-- сустав как энд-эффектор — солвер гнёт предков, shear-офсетов
				-- в позицию нет вообще. Режим определяется один раз на дрэг:
				-- переключение посреди тяги дало бы скачок позы.
				if drag.ik == nil then
					drag.ik = (ED.posemode == "ik") and ED.ActiveIkClip(ED.selected, ED.playhead) and true or false
					if drag.ik then
						drag.ikstart = boneWorldPos(ent, drag.bone)
						-- снапшот цепочки ДО первого солва: солвер крутит предков,
						-- а не саму кость — без этого отмена (Esc/ПКМ) оставила бы
						-- согнутую позу (стандартный откат покрывает только drag.bone)
						drag.ikchain = {}
						local pp = ent:GetBoneParent(drag.bone)
						while pp and pp >= 0 and #drag.ikchain < 2 do
							local pa = ent:GetManipulateBoneAngles(pp)
							drag.ikchain[#drag.ikchain + 1] = { id = pp, ang = Angle(pa.p, pa.y, pa.r) }
							pp = ent:GetBoneParent(pp)
						end
						print("[Editor] IK-дрэг: предки гнутся к цели, вращение кистью — обычное")
					end
				end
				if drag.ik then
					ED.SolveIK(ent, drag.bone, drag.ikstart + delta, 6)
					return
				end
				local localdelta = worldVecToBone(ent, drag.bone, delta)
				ent:ManipulateBonePosition(drag.bone, drag.startbonepos + localdelta)
				-- остальные выделенные кости получают тот же мировой сдвиг,
				-- пересчитанный в их собственное локальное пространство
				for _, b in ipairs(drag.bonelist) do
					ent:ManipulateBonePosition(b.id, b.pos + worldVecToBone(ent, b.id, delta))
				end
				-- трансляция кости неисправимо рвёт кожу между родителем и
				-- ребёнком (shear, не лечится ничем) — сторож, не запрет:
				-- иногда стретч нужен осознанно (cartoon, корневая кость)
				if not drag.poswarned and delta:Length() > 8 then
					drag.poswarned = true
					print("[Editor] position-манипуляция >8u — кожа неизбежно тянется. Обычно кости ВРАЩАЮТ, а не двигают")
				end
			end
		elseif drag.kind == "bonerotate" then
			local mx, my = gui.MouseX(), gui.MouseY()
			local polar = screenPolar(drag.centerx, drag.centery, mx, my)
			local step = normalizeDeg(polar - drag.lastpolar)
			local dist = math.sqrt((mx - drag.centerx) ^ 2 + (my - drag.centery) ^ 2)
			drag.lastpolar = polar
			if dist <= 10 then step = 0 end
			if input.IsKeyDown(KEY_LSHIFT) then step = step * 0.25 end
			if step ~= 0 then
				if input.IsKeyDown(KEY_LCONTROL) then step = math.floor(step / 5 + 0.5) * 5 end
				local finstep = step * drag.rotsign
				if input.IsKeyDown(KEY_LALT) and #drag.bonelist == 0 then
					-- twist-эмуляция (Alt): шаг разносится по цепочке предков —
					-- на каждом стыке угол в разы меньше, candy-wrapper LBS
					-- (сечение жмётся как cos(θ/2)) почти исчезает. Индустриальный
					-- ответ на деформацию, рантайм-аналог twist bones.
					local chain = { drag.bone }
					local p = ent:GetBoneParent(drag.bone)
					while p and p >= 0 and #chain < 3 do
						chain[#chain + 1] = p
						p = ent:GetBoneParent(p)
					end
					local share = finstep / #chain
					for _, cb in ipairs(chain) do
						local lax = boneLocalAxis(ent, cb, drag.axis or Vector(0, 0, 1))
						local cc = ent:GetManipulateBoneAngles(cb)
						local ca = Angle(cc.p, cc.y, cc.r)
						ca:RotateAroundAxis(lax, share)
						ca = clampBoneAng(nil, ca)
						ent:ManipulateBoneAngles(cb, ca)
					end
				else
					local cur = ent:GetManipulateBoneAngles(drag.bone)
					local ang = Angle(cur.p, cur.y, cur.r)
					ang:RotateAroundAxis(drag.localaxis or Vector(0, 0, 1), finstep)
					local cl
					ang, cl = clampBoneAng(drag.bonename, ang)
					if cl and not drag.clampwarned then
						drag.clampwarned = true
						print("[Editor] угол упёрся в лимит ±150° — дальше LBS схлопывает меш физически")
					end
					ent:ManipulateBoneAngles(drag.bone, ang)
					for _, b in ipairs(drag.bonelist) do
						local c2 = ent:GetManipulateBoneAngles(b.id)
						local a2 = Angle(c2.p, c2.y, c2.r)
						a2:RotateAroundAxis(b.localaxis or drag.localaxis or Vector(0, 0, 1), finstep)
						a2 = clampBoneAng(nil, a2)
						ent:ManipulateBoneAngles(b.id, a2)
					end
				end
				-- мягкий сторож угла: после ~90° LBS теряет объём заметно,
				-- к 180° сечение схлопывается в ноль физически
				if not drag.anglewarned then
					local chk = ent:GetManipulateBoneAngles(drag.bone)
					if math.abs(chk.p) > 90 or math.abs(chk.y) > 90 or math.abs(chk.r) > 90 then
						drag.anglewarned = true
						print("[Editor] угол кости >90° — меш будет терять объём (LBS). Alt при вращении разносит угол по цепочке")
					end
				end
			end
		elseif drag.kind == "bonescale" then
			local mx = gui.MouseX()
			local mul = input.IsKeyDown(KEY_LSHIFT) and 0.00125 or 0.005
			local factor = 1 + (mx - drag.startx) * mul
			if input.IsKeyDown(KEY_LCONTROL) then factor = math.floor(factor / 0.05 + 0.5) * 0.05 end
			factor = math.max(0.2, math.min(3, factor))
			local s = drag.startbonescale
			if input.IsKeyDown(KEY_LALT) then
				-- squash & stretch с сохранением объёма (блендер Maintain
				-- Volume): растяжение вдоль кости (локальный X) на n
				-- компенсируется поперечными осями на 1/√n — объём не
				-- теряется, стретч выглядит мультяшно, а не как разрыв
				local comp = 1 / math.sqrt(math.max(factor, 0.01))
				ent:ManipulateBoneScale(drag.bone, Vector(s.x * factor, s.y * comp, s.z * comp))
				for _, b in ipairs(drag.bonelist) do
					ent:ManipulateBoneScale(b.id, Vector(b.scale.x * factor, b.scale.y * comp, b.scale.z * comp))
				end
				if not drag.volhinted then
					drag.volhinted = true
					print("[Editor] volume-stretch: вдоль кости x" .. string.format("%.2f", factor) .. ", поперёк компенсация 1/√n")
				end
			else
				ent:ManipulateBoneScale(drag.bone, Vector(s.x * factor, s.y * factor, s.z * factor))
				for _, b in ipairs(drag.bonelist) do
					ent:ManipulateBoneScale(b.id, Vector(b.scale.x * factor, b.scale.y * factor, b.scale.z * factor))
				end
			end
			-- скейл кости наследуется детьми (их трансформы в её пространстве):
			-- раздутая спина тянет голову и руки. Для листьев безопасно.
			if not drag.scalewarned and factor ~= 1 then
				for i = 0, (ent:GetBoneCount() or 0) - 1 do
					if ent:GetBoneParent(i) == drag.bone then
						drag.scalewarned = true
						print("[Editor] скейл кости наследуется дочерними — не-листовые кости лучше не скейлить")
						break
					end
				end
			end
		end
		return
	end

	-- ленивый захват стартовых состояний остальных выделенных актёров
	if not drag.multi then
		drag.multi = {}
		drag.multisnaps = {}
		if ED.SelActors then
			for _, name in ipairs(ED.SelActors()) do
				local aa = ED.actors[name]
				if aa and IsValid(aa.ent) and name ~= ED.selected then
					drag.multi[name] = {
						pos = aa.ent:GetPos(),
						ang = Angle(aa.ent:GetAngles().p, aa.ent:GetAngles().y, aa.ent:GetAngles().r),
						scale = aa.scale or 1,
					}
					drag.multisnaps[name] = snapAnimPosData(name)
				end
			end
		end
	end

	if drag.kind == "move" then
		local r0, rd = ED.mouseRay()
		local hit = drag.starthit and rayPlaneHit(r0, rd, drag.startpos, drag.plane) or nil
		if hit then
			local delta = hit - drag.starthit
			if drag.modal then
				if input.IsKeyDown(KEY_LSHIFT) then delta = delta * 0.25 end
				if drag.axis then
					local amount = delta:Dot(drag.axis)
					if input.IsKeyDown(KEY_LCONTROL) then amount = math.floor(amount + 0.5) end
					delta = drag.axis * amount
				end
			else
				delta = drag.axis * delta:Dot(drag.axis)
			end
			local newpos = drag.startpos + delta
			if not drag.modal and not drag.undopushed and (newpos - drag.startpos):Length() > 0.5 then
				ED.UndoPush()
				drag.undopushed = true
			end
			ent:SetPos(newpos)
			-- мультивыделение: тот же мировой сдвиг от собственных стартовых точек
			local d2 = newpos - drag.startpos
			for name, st in pairs(drag.multi) do
				local aa = ED.actors[name]
				if aa and IsValid(aa.ent) then aa.ent:SetPos(st.pos + d2) end
			end
		end
	elseif drag.kind == "rotate" then
		local mx, my = gui.MouseX(), gui.MouseY()
		local polar = screenPolar(drag.centerx, drag.centery, mx, my)
		local step = normalizeDeg(polar - drag.lastpolar)
		local dist = math.sqrt((mx - drag.centerx) ^ 2 + (my - drag.centery) ^ 2)
		drag.lastpolar = polar
		if dist <= 10 then step = 0 end
		if input.IsKeyDown(KEY_LSHIFT) then step = step * 0.25 end
		drag.laststep = step
		if drag.modal then
			if step ~= 0 then
				if input.IsKeyDown(KEY_LCONTROL) then step = math.floor(step / 5 + 0.5) * 5 drag.laststep = step end
				-- суммарный поворот нужен relocation'у: modal крутит инкрементами,
				-- а сдвиг данных анимации применяется одним суммарным углом
				drag.totalrot = (drag.totalrot or 0) + step
				pivotCenteredRot(ent, function()
					local ang = ent:GetAngles()
					ang:RotateAroundAxis(drag.axis, step * drag.rotsign)
					ent:SetAngles(ang)
				end)
				for name, st in pairs(drag.multi) do
					local aa = ED.actors[name]
					if aa and IsValid(aa.ent) then
						pivotCenteredRot(aa.ent, function()
							local a2 = aa.ent:GetAngles()
							a2:RotateAroundAxis(drag.axis, step * drag.rotsign)
							aa.ent:SetAngles(a2)
						end)
					end
				end
			end
		else
			drag.accum = drag.accum + step
			pivotCenteredRot(ent, function()
				local ang = Angle(drag.startang.p, drag.startang.y, drag.startang.r)
				ang:RotateAroundAxis(drag.axis, drag.accum * drag.rotsign)
				ent:SetAngles(ang)
			end)
			-- individual origins: каждый крутится вокруг своего центра на тот же угол
			for name, st in pairs(drag.multi) do
				local aa = ED.actors[name]
				if aa and IsValid(aa.ent) then
					pivotCenteredRot(aa.ent, function()
						local a2 = Angle(st.ang.p, st.ang.y, st.ang.r)
						a2:RotateAroundAxis(drag.axis, drag.accum * drag.rotsign)
						aa.ent:SetAngles(a2)
					end)
				end
			end
		end
	elseif drag.kind == "scale" then
		local mx = gui.MouseX()
		local mul = input.IsKeyDown(KEY_LSHIFT) and 0.00125 or 0.005
		local s = drag.startscale + (mx - drag.startx) * mul
		if input.IsKeyDown(KEY_LCONTROL) then s = math.floor(s / 0.05 + 0.5) * 0.05 end
		s = math.max(0.2, math.min(3, s))
		a.scale = s
		ent:SetModelScale(s, 0.000001)
		local factor = drag.startscale ~= 0 and (s / drag.startscale) or 1
		for name, st in pairs(drag.multi) do
			local aa = ED.actors[name]
			if aa and IsValid(aa.ent) then
				local ns = math.max(0.2, math.min(3, st.scale * factor))
				aa.scale = ns
				aa.ent:SetModelScale(ns, 0.000001)
			end
		end
	end
	-- relocation-синк: дельта дрэга применяется ко ВСЕМ позиционным данным
	-- актёра разом (homepos + все ключи anim-клипов) от
	-- снапшота — интерполированная позиция в любой момент смещается ровно
	-- на дельту, и актёр не отбрасывается обратно при скрабе. Применение
	-- идемпотентно, поэтому живёт прямо в тике: превью сдвигается живьём.
	-- keyanim-режим (без Alt) — визуальный авторинг ключей, данных не касается.
	if not drag.bone and drag.kind ~= "scale" and not drag.keyanim then
		-- startpos ставится только у move-дрэгов; у rotate его нет, а dpos
		-- всё равно обнуляется ниже — нет startpos = нет relocation-дельты
		local dpos = drag.startpos and (ent:GetPos() - drag.startpos) or Vector(0, 0, 0)
		local axis, angdeg = nil, 0
		local rotating = drag.kind == "rotate"
		if rotating then
			axis = drag.axis
			local total = drag.modal and (drag.totalrot or 0) or (drag.accum or 0)
			angdeg = total * (drag.rotsign or 1)
			-- сдвиг ориджина при пивот-вращении — артефакт компенсации, а не
			-- реальное перемещение: ключи крутятся вокруг того же центра
			-- модели БЕЗ дополнительного dpos, иначе двойная трансформация
			dpos = Vector(0, 0, 0)
		end
		if dpos:LengthSqr() > 0.0001 or math.abs(angdeg) > 0.01 then
			local pivot = rotating and rotPivotWorld(ent) or drag.startpos
			applyAnimPosOffset(ED.selected, drag.animsnap, dpos, axis, angdeg, pivot)
			-- мультивыделение: та же мировая дельта, пивот — собственный центр
			for name, st in pairs(drag.multi or {}) do
				local msnap = drag.multisnaps and drag.multisnaps[name]
				if msnap then
					local mpivot = st.pos
					if rotating then
						local aa = ED.actors[name]
						if aa and IsValid(aa.ent) then mpivot = rotPivotWorld(aa.ent) end
					end
					applyAnimPosOffset(name, msnap, dpos, axis, angdeg, mpivot)
				end
			end
		end
	end
end)

-- отрисовка гизмо поверх мира
hook.Add("PostDrawOpaqueRenderables", "JazzReb_CS_EditorGizmo", function()
	if not ED.active or ED.previewing then return end

	local ent, a = selEnt()
	if not ent then return end

	local origin = ent:GetPos()
	local len = gizmoLen(ent, a)
	-- в bone-режиме гизмо живёт на выбранном суставе и мельче: суставы
	-- крошечные рядом с актёрским масштабом стрелок
	local bonegizmo = false
	if ED.boneedit then
		local bone = selectedBone(ent)
		if bone then
			origin = boneWorldPos(ent, bone)
			len = len * 0.55
			bonegizmo = true
		end
	end
	-- кольца вращения рисуются там, где реальный пивот — центр модели,
	-- иначе визуал врёт про то, вокруг чего крутится актёр
	if not bonegizmo and ED.gizmode == "rotate" then
		origin = rotPivotWorld(ent)
	end

	render.SetColorMaterial()
	-- войд-стены jazz_bar жрут depth — без IgnoreZ гизмо не видно (урок bubble-редактора)
	cam.IgnoreZ(true)

	-- дверь-актёр невидима (NoDraw-прокси): её «оранжевая обводка» —
	-- каркас габаритов слеба, halo по ней не проходит
	if a.svc == "whitedoor" then
		local c = a.doorclip
		local fx = CS.WhiteDoor and CS.WhiteDoor.Get and CS.WhiteDoor.Get(a.doorid, "editor")
		local w = (fx and fx.width) or (c and c.width) or 40
		local h = (fx and fx.height) or (c and c.height) or 90
		local t = (fx and fx.thick) or (c and c.thick) or 0.2
		local s = a.scale or 1
		local hw = w * s * 0.5
		local ht = math.max(t * s, 0.4) * 0.5
		render.DrawWireframeBox(a.ent:GetPos(), a.ent:GetAngles(),
			Vector(-ht, -hw, 0), Vector(ht, hw, h * s),
			Color(255, 170, 30, 255), true)
		-- комната: каркас объёма — сама она в редакторе невидима, без
		-- обводки её границы было бы не расставить вслепую
		if CS.WhiteDoor.RoomBounds then
			local rp, ra, rmins, rmaxs = CS.WhiteDoor.RoomBounds(fx)
			if rp then
				render.DrawWireframeBox(rp, ra, rmins, rmaxs, Color(80, 210, 255, 255), true)
			end
		end
	end

	-- скелет актёра в bone-режиме: отрезки между суставами и кресты на костях.
	-- во время тряпичного драга скрыт: кости — маска солвера, не ручки.
	-- в тряпичном режиме скелет всплывает только пока зажат shift (разметка маски)
	local skelshow = ED.boneedit and not (ED.puppet and ED.puppet.drag)
	if ED.posemode == "puppet" then
		skelshow = skelshow and (input.IsKeyDown(KEY_LSHIFT) or input.IsKeyDown(KEY_RSHIFT))
	end
	if skelshow then
		ent:SetupBones()
		local positions = {}
		for i = 0, (ent:GetBoneCount() or 0) - 1 do
			local m = ent:GetBoneMatrix(i)
			if m then positions[i] = m:GetTranslation() end
		end
		for i, pos in pairs(positions) do
			local bname = ent:GetBoneName(i)
			local parent = ent:GetBoneParent(i)
			if parent and parent >= 0 and positions[parent] then
				render.DrawLine(positions[parent], pos, Color(80, 210, 255, 220), true)
			end
			local active = ED.selectedBone and bname == ED.selectedBone
			local insel = (ED.selbones and ED.selbones[bname]) or active
			local r = active and 3.5 or (insel and 2.5 or 1.5)
			local col = active and Color(255, 190, 40, 255) or (insel and Color(255, 150, 70, 255) or Color(170, 235, 255, 230))
			render.DrawLine(pos - Vector(r, 0, 0), pos + Vector(r, 0, 0), col, true)
			render.DrawLine(pos - Vector(0, r, 0), pos + Vector(0, r, 0), col, true)
			render.DrawLine(pos - Vector(0, 0, r), pos + Vector(0, 0, r), col, true)
		end
	end

	-- тряпичный режим: гизмо мертво полностью — ни стрелок, ни колец,
	-- ни пикинга; управление только через захват тела солвером.
	-- Рисуем лишь сферу-манипулятор — 3D-интерпретацию курсора.
	if ED.posemode == "puppet" then
		local drag = ED.puppet and ED.puppet.drag
		if drag and drag.mode == "soft" and drag.sphere then
			local s, r = drag.sphere, 3
			local ru, uu = ED.camang:Right(), ED.camang:Up()
			local prev
			for i = 0, 24 do
				local a = i / 24 * math.pi * 2
				local pt = s + ru * (math.cos(a) * r) + uu * (math.sin(a) * r)
				if prev then render.DrawLine(prev, pt, Color(255, 170, 60, 240), true) end
				prev = pt
			end
		end
		cam.IgnoreZ(false)
		return
	end

	if (not ED.boneedit or bonegizmo) and ED.gizmode == "move" then
		for _, ax in ipairs(AXES) do
			local tip = origin + ax.dir * len
			render.DrawLine(origin, tip, ax.col, true)
			-- стрелка-наконечник: два коротких усика назад
			local back = ax.dir * -len * 0.15
			local side1 = Vector(-ax.dir.y, ax.dir.x, 0) * len * 0.07
			local side2 = Vector(0, 0, 1):Cross(ax.dir) * len * 0.07
			render.DrawLine(tip, tip + back + side1, ax.col, true)
			render.DrawLine(tip, tip + back - side1, ax.col, true)
		end
	elseif (not ED.boneedit or bonegizmo) and ED.gizmode == "rotate" then
		local segments = 48
		local radius = len * 0.8
		for _, ax in ipairs(AXES) do
			for i = 0, segments - 1 do
				local p1 = ringPoint(origin, ax.dir, radius, i / segments * 360)
				local p2 = ringPoint(origin, ax.dir, radius, (i + 1) / segments * 360)
				render.DrawLine(p1, p2, ax.col, true)
			end
		end
	elseif (not ED.boneedit or bonegizmo) and ED.gizmode == "scale" then
		for _, ax in ipairs(AXES) do
			local tip = origin + ax.dir * len
			render.DrawLine(origin, tip, ax.col, true)
			-- кубик на конце: крест из двух перпендикуляров
			local side1 = Vector(-ax.dir.y, ax.dir.x, 0) * len * 0.08
			render.DrawLine(tip - side1, tip + side1, ax.col, true)
			render.DrawLine(tip - side1 * 0.5 + Vector(0, 0, len * 0.05), tip + side1 * 0.5 - Vector(0, 0, len * 0.05), ax.col, true)
		end
	end

	cam.IgnoreZ(false)
end)

-- =============================================
-- Тряпичный режим (puppet): прямой IK-драг «как окно на рабочем столе»
-- =============================================
-- Спека: docs/puppet-redesign.md. Выделенные кости (ED.selbones) —
-- маска суставов, имеющих право гнуться. Один луч в момент нажатия ЛКМ
-- находит точку касания на капсулах «мяса»; по замаскированной кости в
-- ней создаётся сфера-манипулятор — 3D-интерпретация курсора: едет 1:1
-- по экранным X/Y на зафиксированной глубине клика, без рейкастов и
-- пересечений в тике. Схваченная точка поверхности жёстко привязана к
-- локалке кости; прямой CCD-солвер в том же кадре сгибает цепь
-- замаскированных предков, чтобы она сидела на сфере — никакой физики,
-- гравитации, инерции, провисания и фризов. Захват вне маски — жёсткий
-- драг актёра по одной оси (грань невидимого куба с макс. видимостью от
-- камеры, ничья = актёр стоит). Esc/ПКМ посреди хвата игнорируются —
-- завершение только отпусканием ЛКМ, поза фиксируется как есть.

ED.puppet = ED.puppet or { nolimits = false, noodle = false, drag = nil }

local PUP_IK_ITERS = 12  -- проходов CCD за кадр: цепь сгибается мгновенно

-- пиксель экрана + глубина вдоль взгляда → мировая точка. Обратная
-- проекция к worldToScreen (та же математика, что у cursorVec): при
-- пикселе и глубине точки клика возвращает ровно точку касания обратно.
local function screenToWorldAtDepth(px, py, depth)
	local w, h = ScrW(), ScrH()
	local d = 4 * h / (6 * math.tan(0.5 * math.rad(ED.camfov)))
	local vec = d * ED.camang:Forward()
		+ (px - 0.5 * w) * ED.camang:Right()
		+ (0.5 * h - py) * ED.camang:Up()
	return ED.campos + vec * (depth / d)
end

-- ближайшие точки двух отрезков — ядро теста капсула-капсула
local function pupSegSeg(p1, q1, p2, q2)
	local d1, d2 = q1 - p1, q2 - p2
	local r = p1 - p2
	local a = d1:Dot(d1)
	local e = d2:Dot(d2)
	local f = d2:Dot(r)
	if a <= 1e-8 and e <= 1e-8 then return p1, p2 end
	local s, t
	if a <= 1e-8 then
		s = 0
		t = math.Clamp(f / e, 0, 1)
	else
		local c = d1:Dot(r)
		if e <= 1e-8 then
			t = 0
			s = math.Clamp(-c / a, 0, 1)
		else
			local b = d1:Dot(d2)
			local den = a * e - b * b
			s = den > 1e-8 and math.Clamp((b * f - c * e) / den, 0, 1) or 0
			t = (b * s + f) / e
			if t < 0 then
				t = 0
				s = math.Clamp(-c / a, 0, 1)
			elseif t > 1 then
				t = 1
				s = math.Clamp((b - c) / a, 0, 1)
			end
		end
	end
	return p1 + d1 * s, p2 + d2 * t
end

-- дистанция от луча до капсульного ребра + глубина хита вдоль луча
local function pupRaySeg(r0, rd, a, b)
	local p1, p2 = pupSegSeg(r0, r0 + rd * 8192, a, b)
	return (p2 - p1):Length(), (p1 - r0):Dot(rd)
end

function ED.PuppetPress(shift)
	local ent = selEnt()
	if not ent then return false end
	if shift then
		-- разметка маски остаётся на обычном bone-pick (shift+клик)
		return ED.TryBonePick and ED.TryBonePick() or false
	end
	ent:SetupBones()
	local nb = ent:GetBoneCount() or 0
	if nb == 0 then return false end
	local joints = {}
	for i = 0, nb - 1 do
		local m = ent:GetBoneMatrix(i)
		if m then joints[i] = m:GetTranslation() end
	end
	-- капсулы «мяса» по всему скелету — поверхность тела для захвата
	local masked = {}
	for bn in pairs(ED.selbones or {}) do
		local id = ent:LookupBone(bn)
		if id then masked[id] = true end
	end
	local r0, rd = ED.mouseRay()
	if not r0 then return false end
	-- две лиги скоринга: задетая замаскированная капсула ВСЕГДА
	-- побеждает немаскированную — юзер разметил рабочую часть тела,
	-- клик рядом с ней означает хват именно её, а не «всего скелета»
	-- по оси. Радиус хита жирнее коллизионного (4-12): целиться можно
	-- по видимому мешу, невидимый стержень тоньше него.
	local hitbone, hitpar, hitray, hitscore = nil, nil, math.huge, math.huge
	local mbone, mray, mscore = nil, math.huge, math.huge
	for i = 0, nb - 1 do
		local par = ent:GetBoneParent(i)
		if par and par >= 0 and joints[i] and joints[par] then
			local a, b = joints[par], joints[i]
			local len = (b - a):Length()
			if len > 0.5 then
				local rad = math.Clamp(len * 0.5, 4, 12)
				local d, rt = pupRaySeg(r0, rd, a, b)
				-- rt <= 0: капсула позади камеры — ложный захват в пустоту
				if rt > 0 and d < rad then
					local score = d / rad
					if masked[i] then
						if score < mscore then
							mscore = score
							mray = rt
							mbone = i
						end
					elseif score < hitscore then
						hitscore = score
						hitray = rt
						hitbone, hitpar = i, par
					end
				end
			end
		end
	end
	-- замаскированная побеждает при паритете и проигрыше до 0.35
	-- пронзения; мёртвое попадание в торс крайнее касание края
	-- маскированной капсулы не отдаёт
	if mbone and mscore <= hitscore + 0.35 then hitbone, hitray = mbone, mray end
	if not hitbone then return false end -- промах по телу → обычный путь

	local hpos = r0 + rd * hitray
	local drag = {
		ent = ent, actor = ED.selected,
		-- сфера-манипулятор стартует в точке касания и живёт на её
		-- глубине от камеры — дальше движется только за курсором
		depth = (hpos - r0):Dot(ED.camang:Forward()),
		sphere = Vector(hpos),
		starthit = hpos, startpos = ent:GetPos(),
		animsnap = snapAnimPosData(ED.selected),
	}
	if masked[hitbone] then
		drag.mode = "soft"
		drag.grabbone = hitbone
		-- точка касания в локальных координатах схваченной кости:
		-- жёсткая привязка — тянем ровно за то место поверхности,
		-- куда кликнули, без телепорта сустава под курсор
		local m = ent:GetBoneMatrix(hitbone)
		drag.hitlocal = m and (m:GetInverseTR() * hpos) or Vector(0, 0, 0)
		-- цепь IK: схваченная кость + замаскированные предки до первого
		-- немаскированного — он неподвижный якорь. Кисть/стопа
		-- (конечная кость) — только крепление эффектора: не выламываем
		-- её под курсор, гнутся исключительно предки
		drag.chain = {}
		local hn = ent:GetBoneName(hitbone) or ""
		local cur = (hn:find("wrist") or hn:find("foot")) and ent:GetBoneParent(hitbone) or hitbone
		-- «плотный плюш»: один сустав ограничен 45–65°, поэтому
		-- амплитуда собирается из хвоста предков — до 5 костей вверх
		-- (ключица/позвоночник догоняют на пониженных весах)
		while cur and cur >= 0 and masked[cur] and #drag.chain < 5 do
			drag.chain[#drag.chain + 1] = cur
			backupJiggleAndDisable(ent, drag, cur)
			cur = ent:GetBoneParent(cur)
		end
		print("[Тряпичная] мягкий захват " .. tostring(ent:GetBoneName(hitbone)) .. " — тяни, отпускание зафиксирует")
	else
		-- жёсткий захват: грань невидимого куба с макс. видимостью от камеры
		local ang = ent:GetAngles()
		local faces = { ang:Forward(), -ang:Forward(), ang:Right(), -ang:Right(), ang:Up(), -ang:Up() }
		local camf = ED.camang:Forward()
		local s1, s2, axis = -2, -2, nil
		for _, n in ipairs(faces) do
			local s = -n:Dot(camf)
			if s > s1 then
				s2 = s1
				s1 = s
				axis = Vector(n)
			elseif s > s2 then
				s2 = s
			end
		end
		drag.mode = "rigid"
		drag.axis = axis
		drag.axisok = (s1 - s2) > 0.02
		print(drag.axisok and "[Тряпичная] жёсткий захват: одна ось" or "[Тряпичная] ракурс неоднозначен — актёр стоит")
	end
	ED.puppet.drag = drag
	return true
end

function ED.PuppetRelease()
	local drag = ED.puppet and ED.puppet.drag
	if not drag then return false end
	-- восстанавливать jiggle строго той энтити, у которой забирали:
	-- выделение за время драга могло смениться или актёр пересоздаться
	if IsValid(drag.ent) then restoreJiggle(drag.ent, drag) end
	ED.puppet.drag = nil
	print("[Тряпичная] поза заморожена — ставь ключ")
	return true
end

-- мировая позиция эффектора: точка effLocal в локалке кости effid.
-- Схваченное место поверхности едет с вращением кости — солвер тянет
-- именно его, а не центр сустава (хват «за край» без телепорта).
local function pupEffPos(ent, effid, effLocal)
	local m = ent:GetBoneMatrix(effid)
	return m and (m * effLocal) or ent:GetPos()
end

-- CCD-солвер по мотивам ED.SolveIK: эффектор — произвольная точка кости
-- (effLocal), цепь — ВСЕ замаскированные предки схваченной кости
-- (немаскированные — неподвижный якорь). Шаг жирнее и без потолка
-- угловой скорости: сфера едет 1:1 в этом же кадре, без резинки.
-- «Провод / Трубка»: единый плюшевый лимит на ВСЕ суставы цепи —
-- лапа гнётся как цельный провод в оплётке, без выделенного локтя
local PUP_NOODLE_LIM = { cone = 35, twistmin = -15, twistmax = 15, posbudget = 0.5 }

-- веса суставов против заломов рукава: ключица доворачивает на
-- треть амплитуды, спина — лёгкий наклон корпуса при вытягивании
local function pupJointWeight(jname)
	if jname then
		if jname:find("clavicle") then return 0.35 end
		if jname:find("spine") then return 0.15 end
	end
	return 1.0
end

local function pupSolveIK(ent, chain, effid, effLocal, target, iterations)
	local eps = 4 -- probe-шаг в градусах
	local wrote = false
	for _ = 1, iterations or PUP_IK_ITERS do
		for _, joint in ipairs(chain) do
		if joint then
			local jname = ent:GetBoneName(joint)
			local jw = ED.puppet.noodle and 1.0 or pupJointWeight(jname)
			for comp = 1, 3 do
				local epos = pupEffPos(ent, effid, effLocal)
				local err = target - epos
				if err:LengthSqr() < 0.04 then return wrote end
				local base = ent:GetManipulateBoneAngles(joint)
				local probe = Angle(base.p, base.y, base.r)
				if comp == 1 then probe.p = probe.p + eps
				elseif comp == 2 then probe.y = probe.y + eps
				else probe.r = probe.r + eps end
				ent:ManipulateBoneAngles(joint, probe)
				ent:SetupBones()
				local v = (pupEffPos(ent, effid, effLocal) - epos) / eps
				local vv = v:Dot(v)
				if vv > 0.00001 then
					local alpha = math.Clamp(v:Dot(err) / vv * 0.8, -80, 80) * jw
					local apply = Angle(base.p, base.y, base.r)
					local cn = comp == 1 and "p" or comp == 2 and "y" or "r"
					apply[cn] = apply[cn] + alpha
					-- анатомические лимиты: мягкое торможение у границы
					-- (после 60% допустимого угла шаг тает к нулю — сустав
					-- не бьётся о стену рывком) + жёсткий кламп сверху;
					-- bonename нужен таблице ED.anatomylimits
					if not ED.puppet.nolimits then
						local lim = ED.puppet.noodle and PUP_NOODLE_LIM or ED.AnatomyLimitsFor(jname)
						local lo, hi = -150, 150
						local bends = lim.bend and (lim.bend.axis and { lim.bend } or lim.bend)
						for _, b in ipairs(bends or {}) do
							if b.axis == cn then lo, hi = b.min, b.max end
						end
						local bnd = alpha > 0 and hi or lo
						if bnd ~= 0 then
							local frac = apply[cn] / bnd
							if frac > 0.6 then
								apply[cn] = base[cn] + (apply[cn] - base[cn]) * math.Clamp((1 - frac) / 0.4, 0, 1)
							end
						end
						apply = ED.ClampBoneAnatomy(jname, apply, lim)
					end
					ent:ManipulateBoneAngles(joint, apply)
					wrote = true
				else
					ent:ManipulateBoneAngles(joint, base)
				end
				ent:SetupBones()
			end
		end
		end
		-- «Провод»: сглаживание в C-дугу — каждая кость подтягивается
		-- на 25% к повороту родителя (chain[i+1] — сторона предка),
		-- соседние суставы не гнутся врозь, нет зигзага «бицепса»
		if ED.puppet.noodle then
			for i = 1, #chain - 1 do
				local ca = ent:GetManipulateBoneAngles(chain[i])
				local pa = ent:GetManipulateBoneAngles(chain[i + 1])
				ent:ManipulateBoneAngles(chain[i], Angle(
					ca.p + normAngle360(pa.p - ca.p) * 0.25,
					ca.y + normAngle360(pa.y - ca.y) * 0.25,
					ca.r + normAngle360(pa.r - ca.r) * 0.25))
			end
			ent:SetupBones()
		end
	end
	return wrote
end

JazzReb.Sched.Think("JazzReb_CS_PuppetDrag", function()
	local drag = ED.puppet and ED.puppet.drag
	if not drag then return end
	if not ED.active or ED.posemode ~= "puppet" or not input.IsMouseDown(MOUSE_LEFT) then
		ED.PuppetRelease()
		return
	end
	if not IsValid(drag.ent) then ED.puppet.drag = nil return end
	local ent = drag.ent
	-- сфера-манипулятор едет строго за курсором: 2D-координаты экрана +
	-- глубина, зафиксированная в момент клика. Ни рейкастов, ни плоскостей.
	local px, py = input.GetCursorPos()
	drag.sphere = screenToWorldAtDepth(px, py, drag.depth)
	if drag.mode == "soft" then
		ent:SetupBones()
		-- прямой солвер: цепь замаскированных предков сгибается в этом же
		-- кадре, чтобы схваченная точка поверхности сидела на сфере
		if pupSolveIK(ent, drag.chain, drag.grabbone, drag.hitlocal, drag.sphere) and not drag.undopushed then
			ED.UndoPush("drag_puppet", "тряпичный драг")
			drag.undopushed = true
		end
	elseif drag.mode == "rigid" and drag.axisok then
		local amt = (drag.sphere - drag.starthit):Dot(drag.axis)
		-- как у обычного move-дрэга: дельта идемпотентно прошивается
		-- в homepos/ключи от снапшота, иначе первый же скраб
		-- таймлайна отбросит актёра обратно на старое место
		if not drag.undopushed and math.abs(amt) > 0.5 then
			ED.UndoPush("drag_puppet", "тряпичный драг")
			drag.undopushed = true
		end
		ent:SetPos(drag.startpos + drag.axis * amt)
		applyAnimPosOffset(drag.actor, drag.animsnap, drag.axis * amt, nil, 0, nil)
	end
end)

-- ---------- траектория камеры в 3D ----------
-- Для выбранного cammove-клипа рисуем его маршрут. Входит в бесшовную
-- цепь — вся цепь одной плавной кривой через все вейпоинты; одиночный
-- клип — отрезок от стартовой позы к шоту.
local function camTrackPoseBefore(tr, t)
	local pos, ang, fov
	for _, c in ipairs(tr.clips or {}) do
		if (c.start or 0) < t and (c.type == "cam" or c.type == "cammove") then
			local s = ED.shots[c.shot]
			if s and isvector(s.pos) then
				pos, ang, fov = s.pos, s.ang, s.fov
			end
		end
	end
	return pos, ang, fov
end

hook.Add("PostDrawOpaqueRenderables", "JazzReb_CS_EditorCamPath", function()
	if not ED.active or ED.previewing then return end
	local c, _, tr = ED.SelectedClip()
	if not c or c.type ~= "cammove" or not tr then return end

	local run = ED.CameraChainRuns(tr)[c] or { c }
	local points, durs = {}, {}
	for _, rc in ipairs(run) do
		local s = ED.shots[rc.shot]
		if s and isvector(s.pos) then
			points[#points + 1] = { pos = s.pos, ang = s.ang, fov = s.fov }
			durs[#durs + 1] = math.max(rc.dur or 1, 0.05)
		end
	end
	if #points == 0 then return end

	-- узел P0 = состояние камеры перед цепью: шот последнего
	-- камера-клипа до старта run на этой дорожке, иначе текущий
	-- вью редактора (руантайм берёт из живого канала — то же самое)
	local p0pos, p0ang, p0fov = camTrackPoseBefore(tr, run[1].start or 0)
	p0pos = p0pos or ED.campos
	p0ang = p0ang or ED.camang
	p0fov = p0fov or ED.camfov
	if not isvector(p0pos) then return end

	local sp = CS.BakeSplineData(points, durs, p0pos, p0ang, p0fov)
	local ischain = #run >= 2
	local col = ischain and Color(90, 220, 235, 240) or Color(255, 170, 60, 200)

	render.SetColorMaterial()
	cam.IgnoreZ(true)
	local total = sp.kt[sp.n]
	local steps = math.max(16, math.floor(total * 14))
	local prev
	for i = 0, steps do
		local pt = CS.EvalBakedSpline(sp, total * i / steps)
		if prev then render.DrawLine(prev, pt, col, true) end
		prev = pt
	end
	-- вейпоинты: кресты + короткий отрезок взгляда, чтобы видеть
	-- направление камеры в каждой точке маршрута
	for i = 0, sp.n do
		local p, a = CS.EvalBakedSpline(sp, sp.kt[i])
		render.DrawLine(p - Vector(4, 0, 0), p + Vector(4, 0, 0), col, true)
		render.DrawLine(p - Vector(0, 4, 0), p + Vector(0, 4, 0), col, true)
		render.DrawLine(p - Vector(0, 0, 4), p + Vector(0, 0, 4), col, true)
		if a then
			render.DrawLine(p, p + a:Forward() * 26, Color(255, 255, 255, 200), true)
		end
	end
	cam.IgnoreZ(false)
end)
