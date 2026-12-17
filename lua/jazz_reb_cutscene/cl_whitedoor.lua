-- =============================================
-- [Cutscene] «Белая дверь» — эффект портала (client)
-- =============================================
-- Техника — дословно из аддона G-Man Sightings (StarFrost, workshop
-- 2787174848 — именно её кредитит G-Stalker за "white door thingy"):
-- дверь — НЕ модель, а белый render.DrawBox-объёмник (тонкая плита,
-- 0.2 юнита толщиной), вырастающий ВВЕРХ из pos в opaque-проходе через
-- render.SetColorMaterial(). Отсечение актёров — движковая плоскость
-- отсечения прямо на энтити: SetRenderClipPlaneEnabled/SetRenderClipPlane,
-- без ручного DrawModel. Звуки — doors/default_move.wav на подъём,
-- doors/default_stop.wav на окончательное закрытие.
--
-- Прогресс открытия — внешний: SetProgress / AnimateTo, никаких зашитых
-- таймингов. Источники: рантайм-бит whitedoor (сцена) и драйвер превью
-- редактора EvaluateMapTrack. Реестр живёт в CS.WhiteDoor.All — переживает
-- hot-reload файла (урок rndx/tank: file-local состояние рестартует,
-- объекты — нет).

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene

CS.WhiteDoor = CS.WhiteDoor or {}
local WD = CS.WhiteDoor

WD.All = WD.All or {}              -- ["owner|id"] -> fx
WD.ClippedEnts = WD.ClippedEnts or {} -- энтити, на которых мы включили clip plane
WD._nextlt = WD._nextlt or 0       -- раздача слотов DynamicLight

-- миграция старой реализации (модель door01 + NoDraw-обрезка): снять
-- NoDraw с актёров и снести устаревшие поля fx, чтобы пережившие
-- hot-reload объекты не спамили ошибками и не оставляли невидимок
if WD.HiddenEnts then
	for ent in pairs(WD.HiddenEnts) do
		if IsValid(ent) then ent:SetNoDraw(false) end
	end
	WD.HiddenEnts = nil
end
for key, fx in pairs(WD.All) do
	if IsValid(fx.ent) then fx.ent:Remove() end
	fx.ent = nil
	fx.hidden = nil
	fx.clipped = fx.clipped or {}
	fx.scale = fx.scale or 1
	fx.width = fx.width or 40
	fx.height = fx.height or 90
	fx.thick = fx.thick or 0.2
	fx._ltidx = fx._ltidx or WD._nextlt
	fx._rltidx = fx._rltidx or (fx._ltidx + 16) % 32
	fx.rooments = fx.rooments or {}
end

-- ---------- ноль аллокаций в per-frame коде ----------
-- Think и оба рендер-хука крутятся каждый кадр: все промежуточные
-- векторы — pre-аллоцированные scratch'и, базис угла двери кэшируется.

-- Кэш замеров текста (шрифт, строка): сам файл текста не рисует —
-- хелпер держим общим стилем проекта под будущие подписи/плашки.
local tsW, tsH, tsN = {}, {}, 0
local function TextSize(font, str)
	local key = font .. "|" .. str
	local w = tsW[key]
	if w then return w, tsH[key] end
	if tsN >= 256 then
		tsW, tsH = {}, {}
		tsN = 0
	end
	surface.SetFont(font)
	w, tsH[key] = surface.GetTextSize(str)
	tsW[key] = w
	tsN = tsN + 1
	return w, tsH[key]
end

-- Базис угла двери (Forward/Right/Up — движковые векторы): считаем
-- один раз на смену fx.ang. Инвалидация — по смене объекта или явный
-- fx._bas = nil (fxSetTransform мутирует англ на месте и сбрасывает).
local function fxBasis(fx)
	local b = fx._bas
	if not b or b.ang ~= fx.ang then
		b = { ang = fx.ang,
			f = fx.ang:Forward(),
			r = fx.ang:Right(),
			u = fx.ang:Up() }
		b.nf = Vector(-b.f.x, -b.f.y, -b.f.z)
		fx._bas = b
	end
	return b
end

-- нормаль «наружу из белого»: тонкая ось слеба — локальный X, наружу
-- в +Forward; flip разворачивает сторону света
local function fxNormal(fx)
	local b = fxBasis(fx)
	return fx.flip and b.nf or b.f
end

-- текущая высота поднявшейся части слеба
local function fxRaise(fx)
	return (fx.height or 90) * (fx.scale or 1) * fx.progress
end

-- Scratch-векторы: результат валиден до следующего вызова той же
-- функции — только для немедленного использования, хранить нельзя.
local fxCenterV = Vector()
local fxRoomCenterV = Vector()
local aabbMinV, aabbMaxV = Vector(), Vector()
local boxMinV, boxMaxV = Vector(), Vector()

-- центр поднявшейся части (для DynamicLight и радиуса отсечения)
local function fxCenter(fx)
	local u = fxBasis(fx).u
	local h = fxRaise(fx) * 0.5
	fxCenterV:SetUnpacked(fx.pos.x + u.x * h,
		fx.pos.y + u.y * h, fx.pos.z + u.z * h)
	return fxCenterV
end

-- ---------- геометрия комнаты ----------
-- fx.room = { w, d, h }: коробка за плоскостью двери, уходящая в «белое»
-- (против fxNormal) на d, шириной w по оси двери, высотой h от пола двери.
-- Снаружи невидима: внутренние грани рисуются только когда камера внутри —
-- «прозрачная, пропускает свет и показывает то, что за ней».

-- x-диапазон комнаты в локальных осях двери (door-local x = +Forward,
-- комната идёт в -fxNormal: без flip это [-d, 0], с flip — [0, d])
local function fxRoomSpan(fx)
	if fx.flip then return 0, fx.room.d end
	return -fx.room.d, 0
end

-- world→local по базису вручную: door-local x = +Forward, y = -Right,
-- z = +Up — та же геометрия, что у WorldToLocal, но без новых векторов
-- и нулевого Angle на каждый вызов.
local function fxInRoom(fx, pos)
	local r = fx.room
	if not r then return false end
	local b = fxBasis(fx)
	local dx, dy, dz = pos.x - fx.pos.x, pos.y - fx.pos.y, pos.z - fx.pos.z
	local lx = dx * b.f.x + dy * b.f.y + dz * b.f.z
	local ly = -(dx * b.r.x + dy * b.r.y + dz * b.r.z)
	local lz = dx * b.u.x + dy * b.u.y + dz * b.u.z
	local x0, x1 = fxRoomSpan(fx)
	return lx >= x0 and lx <= x1
		and math.abs(ly) <= r.w * 0.5
		and lz >= 0 and lz <= r.h
end

local function fxRoomCenter(fx)
	local x0, x1 = fxRoomSpan(fx)
	local b = fxBasis(fx)
	local xm, zm = (x0 + x1) * 0.5, fx.room.h * 0.5
	fxRoomCenterV:SetUnpacked(
		fx.pos.x + b.f.x * xm + b.u.x * zm,
		fx.pos.y + b.f.y * xm + b.u.y * zm,
		fx.pos.z + b.f.z * xm + b.u.z * zm)
	return fxRoomCenterV
end

-- габариты комнаты для каркаса редактора: pos/ang двери + локальные
-- mins/maxs коробки (та же геометрия, что у отрисовки).
-- mins/maxs — общие scratch-векторы: вызывающий код рисует ими
-- немедленно (DrawWireframeBox), хранить ссылки нельзя.
function WD.RoomBounds(fx)
	if not (fx and fx.room) then return nil end
	local x0, x1 = fxRoomSpan(fx)
	boxMinV:SetUnpacked(x0, -fx.room.w * 0.5, 0)
	boxMaxV:SetUnpacked(x1, fx.room.w * 0.5, fx.room.h)
	return fx.pos, fx.ang, boxMinV, boxMaxV
end

-- мировой AABB комнаты (коробка повёрнута — берём 8 углов): бродфаза
-- для «всё, что в комнате, скрывается» — пропы/npc, не только актёры.
-- Углы считаем скалярами, результат — общие scratch-векторы
-- (FindInBox копирует границы внутрь себя).
local function fxRoomAABB(fx)
	local r = fx.room
	local xfar = fx.flip and r.d or -r.d
	local hw = r.w * 0.5
	local b = fxBasis(fx)
	local mnx, mny, mnz = math.huge, math.huge, math.huge
	local mxx, mxy, mxz = -math.huge, -math.huge, -math.huge
	for ix = 0, 1 do
		for iy = 0, 1 do
			for iz = 0, 1 do
				local xf = ix == 0 and 0 or xfar
				local yv = iy == 0 and -hw or hw
				local zv = iz == 0 and 0 or r.h
				local px = fx.pos.x + b.f.x * xf + b.r.x * yv + b.u.x * zv
				local py = fx.pos.y + b.f.y * xf + b.r.y * yv + b.u.y * zv
				local pz = fx.pos.z + b.f.z * xf + b.r.z * yv + b.u.z * zv
				mnx = math.min(mnx, px) mny = math.min(mny, py) mnz = math.min(mnz, pz)
				mxx = math.max(mxx, px) mxy = math.max(mxy, py) mxz = math.max(mxz, pz)
			end
		end
	end
	aabbMinV:SetUnpacked(mnx, mny, mnz)
	aabbMaxV:SetUnpacked(mxx, mxy, mxz)
	return aabbMinV, aabbMaxV
end

-- ---------- жизненный цикл ----------

local function fxKey(owner, id)
	return tostring(owner) .. "|" .. tostring(id)
end

function WD.Get(id, owner)
	return WD.All[fxKey(owner, id or "door")]
end

-- owner: таблица inst сцены, строка "editor" или любой устойчивый ключ.
-- fx — чистая таблица, никакой энтити: слеб рисуется примитивом в хуке.
function WD.Ensure(id, owner)
	local key = fxKey(owner, id or "door")
	local fx = WD.All[key]
	if fx then return fx end
	WD._nextlt = (WD._nextlt + 1) % 32
	fx = {
		id = id or "door",
		owner = owner,
		pos = Vector(0, 0, 0),
		ang = Angle(0, 0, 0),
		scale = 1,
		width = 40,         -- ширина слеба (как в оригинале), до scale
		height = 90,        -- полная высота подъёма, до scale
		thick = 0.2,        -- толщина плиты, до scale
		progress = 0,
		flip = false,       -- сторона «белого» относительно +Forward
		light = true,       -- DynamicLight перед проёмом
		clipradius = 200,   -- зона действия отсечения актёров, юниты
		clipset = nil,      -- сет энтити под отсечение (nil = никого)
		noclip = false,     -- true — актёры вообще не отсекаются
		sndopen = "doors/default_move.wav",
		sndclose = "doors/default_stop.wav",
		sndhum = nil,       -- loop-путь гула; nil = без гула
		humvol = 0.7,
		room = nil,         -- {w,d,h} — белая комната за дверью (снаружи прозрачна)
		rooments = {},      -- актёры внутри комнаты (видны только камере в ней)
		roomcand = nil,     -- пул кандидатов на «жилку» комнаты
		clipped = {},       -- энтити, на которых этот fx включил clip plane
		_ltidx = WD._nextlt,
		_rltidx = (WD._nextlt + 16) % 32, -- слот света внутри комнаты
	}
	WD.All[key] = fx
	return fx
end

-- снять наши clip plane с энтити; сам флаг оставшихся fx пересчитает
-- свой захват на следующем тике Think
local function releaseEnt(ent)
	if IsValid(ent) then ent:SetRenderClipPlaneEnabled(false) end
	WD.ClippedEnts[ent] = nil
	for _, fx in pairs(WD.All) do fx.clipped[ent] = nil end
end

local function releaseAll(fx)
	for ent in pairs(fx.clipped or {}) do
		if IsValid(ent) then ent:SetRenderClipPlaneEnabled(false) end
		WD.ClippedEnts[ent] = nil
	end
	fx.clipped = {}
end

function WD.DestroyFx(fx)
	if not fx then return end
	releaseAll(fx)
	-- жильцы комнаты возвращаются в мир — спрятанные нами показываем обратно
	for ent in pairs(fx.rooments or {}) do
		if IsValid(ent) and ent.JazzRebRoomHidden then
			ent:SetNoDraw(false)
			ent.JazzRebRoomHidden = nil
		end
	end
	if IsValid(fx.ent) then fx.ent:Remove() end -- legacy: старый fx с моделью
	if IsValid(fx.hum) then pcall(function() fx.hum:Stop() end) end
	WD.All[fxKey(fx.owner, fx.id)] = nil
end

function WD.DestroyOwner(owner)
	for key, fx in pairs(WD.All) do
		if fx.owner == owner then WD.DestroyFx(fx) end
	end
end

function WD.DestroyAll()
	for key, fx in pairs(WD.All) do WD.DestroyFx(fx) end
end

-- ---------- внешнее управление ----------

local function fxSetTransform(fx, pos, ang)
	-- pos/ang пишем в существующие объекты: вызывается каждый кадр
	-- превью редактора — свежие Vector/Angle на кадр не нужны.
	if pos then fx.pos:SetUnpacked(pos.x, pos.y, pos.z) end
	if ang then
		fx.ang.p, fx.ang.y, fx.ang.r = ang.p, ang.y, ang.r
		fx._bas = nil	-- англ мутирован на месте — кэш базиса сбрасываем
	end
end

local function fxSetProgress(fx, p)
	fx.progress = math.Clamp(p or 0, 0, 1)
	fx.anim = nil
end

local function fxAnimateTo(fx, target, dur, ease)
	target = math.Clamp(target or 0, 0, 1)
	dur = math.max(dur or 0, 0)
	if dur <= 0 then
		fxSetProgress(fx, target)
		return
	end
	fx.anim = {
		from = fx.progress, to = target,
		t0 = CurTime(), dur = dur,
		easefn = CS.EaseFn and CS.EaseFn(ease) or nil,
	}
end

local function fxSetClippedActors(fx, ents)
	-- сет переиспользуем на fx — вызывается из превью каждый кадр
	local set = fx.clipset or {}
	for e in pairs(set) do set[e] = nil end
	for _, e in ipairs(ents or {}) do
		if IsValid(e) then set[e] = true end
	end
	fx.clipset = set
end

-- пакетное применение параметров (клип/бит/скрипт)
local function fxApplyParams(fx, p)
	if not p then return end
	if p.scale ~= nil then fx.scale = tonumber(p.scale) or fx.scale end
	if p.width ~= nil then fx.width = tonumber(p.width) or fx.width end
	if p.height ~= nil then fx.height = tonumber(p.height) or fx.height end
	if p.thick ~= nil then fx.thick = tonumber(p.thick) or fx.thick end
	if p.flip ~= nil then fx.flip = p.flip and true or false end
	if p.light ~= nil then fx.light = p.light and true or false end
	if p.clipradius ~= nil then fx.clipradius = tonumber(p.clipradius) or fx.clipradius end
	if p.noclip ~= nil then
		fx.noclip = p.noclip and true or false
		if fx.noclip then fx.clipset = nil end
	end
	if p.sndopen then fx.sndopen = p.sndopen end
	if p.sndclose then fx.sndclose = p.sndclose end
	if p.sndhum ~= nil then fx.sndhum = p.sndhum end
	if p.humvol ~= nil then fx.humvol = tonumber(p.humvol) or fx.humvol end
	-- room — строго флаг/таблица: true включает комнату с размерами
	-- roomw/roomd/roomh (дефолты клипа), таблица {w,d,h} задаёт их же
	if p.room ~= nil then
		if p.room == false then
			fx.room = nil
		else
			local t = type(p.room) == "table" and p.room or nil
			fx.room = {
				w = tonumber(p.roomw) or (t and tonumber(t.w or t.width)) or 200,
				d = tonumber(p.roomd) or (t and tonumber(t.d or t.depth)) or 200,
				h = tonumber(p.roomh) or (t and tonumber(t.h or t.height)) or 110,
			}
		end
	end
	if p.actors then fxSetClippedActors(fx, p.actors) end
	if p.pos or p.ang then fxSetTransform(fx, p.pos, p.ang) end
end

WD.SetTransform = fxSetTransform
WD.SetProgress = fxSetProgress
WD.AnimateTo = fxAnimateTo
WD.SetClippedActors = fxSetClippedActors
WD.ApplyParams = fxApplyParams

-- мировой звук в точке двери (оригинал играет level 60, pitch 100)
local function playDoorSound(fx, snd)
	if not snd or snd == "" then return end
	sound.Play(snd, fx.pos, 60, 100, 1)
end

-- ---------- рантайм-бит ----------

-- bit: {type="whitedoor", doorid, pos, ang, scale, width, height, thick,
--       from, to, dur, ease, flip, light, clipradius, noclip,
--       sndopen, sndclose, sndhum, humvol, room={w,d,h}}
function WD.Bit(inst, bit)
	local fx = WD.Ensure(bit.doorid or "door", inst)
	if not fx then return end
	fxApplyParams(fx, bit)
	-- актёры сцены под отсечение и в пул жильцов комнаты (тот же набор —
	-- комната с noclip тоже прячет актёров внутри себя), если клип не
	-- задаёт свой список
	if not bit.actors then
		local set = {}
		for _, a in pairs(inst.actors or {}) do
			if IsValid(a.ent) then set[a.ent] = true end
		end
		if not fx.noclip then fx.clipset = set end
		fx.roomcand = set
	else
		fx.roomcand = fx.clipset
	end
	local from = tonumber(bit.from) or 0
	local to = tonumber(bit.to)
	if to == nil then to = from end
	playDoorSound(fx, to > from and fx.sndopen or fx.sndclose)
	fxSetProgress(fx, from)
	fxAnimateTo(fx, to, bit.dur or 0, bit.ease)
end

-- ---------- превью редактора ----------
-- Сканирует event-дорожки на предмет whitedoor-клипов и сводит
-- реестр к желаемому состоянию на время t. Семантика: t < старта
-- первого клипа doorid → двери нет; внутри клипа → lerp(from,to);
-- после клипа → держит последнее to. Выбранный whitedoor-клип показывает
-- дверь поднятой даже до своего старта — иначе гизмо правит невидимку.
-- Ходит каждый кадр превью — want-записи лежат в пуле по doorid,
-- сеты актёров переиспользуются на fx, а не создаются заново.
local evalWant, evalPool = {}, {}

function WD.EvaluateMapTrack(tracks, t)
	for id in pairs(evalWant) do evalWant[id] = nil end
	local want = evalWant -- doorid -> {pos,ang,progress,clip}
	local ed = CS.Editor
	local selid = ed and ed.selclip and ed.selclip.clip
	-- дверь-актёр в пуле редактора: её выбор тоже показывает слеб поднятым —
	-- гизмо не должно править невидимку, даже если playhead до клипа
	local selactor = ed and ed.selected and ed.actors and ed.actors[ed.selected]
	local seldoorid = (selactor and selactor.svc == "whitedoor") and selactor.doorid or nil
	for _, tr in ipairs(tracks or {}) do
		if tr.kind == "map" then
			for _, c in ipairs(tr.clips or {}) do
				if c.type == "whitedoor" then
					local id = c.doorid or "door"
					local st, dur = c.start or 0, math.max(c.dur or 0, 0)
					if t >= st then
						local f = dur > 0 and math.Clamp((t - st) / dur, 0, 1) or 1
						local efn = CS.EaseFn and CS.EaseFn(c.ease)
						local ef = efn and efn(f) or f
						local from = tonumber(c.from) or 0
						local to = tonumber(c.to)
						if to == nil then to = from end
						local w = evalPool[id]
						if not w then w = {} evalPool[id] = w end
						w.clip, w.progress = c, from + (to - from) * ef
						want[id] = w
					elseif (selid == c.id or seldoorid == id) and not want[id] then
						local w = evalPool[id]
						if not w then w = {} evalPool[id] = w end
						w.clip, w.progress = c, 1
						want[id] = w
					end
				end
			end
		end
	end
	-- убить editor-двери без драйвера, обновить живые
	for key, fx in pairs(WD.All) do
		if fx.owner == "editor" and not want[fx.id] then WD.DestroyFx(fx) end
	end
	-- актёры редактора — те же черновые ClientsideModel, что играет сцена
	for id, w in pairs(want) do
		local fx = WD.Ensure(id, "editor")
		if fx then
			local c = w.clip
			local waszero = fx.progress <= 0.001
			fxApplyParams(fx, c)
			if not c.actors and ed and ed.actors then
				-- сет переиспользуем на fx: и roomcand, и clipset смотрят
				-- в одну таблицу — перезаполняем её на месте
				local set = fx.roomcand or {}
				for e in pairs(set) do set[e] = nil end
				for _, a in pairs(ed.actors) do
					-- svc-прокси самих дверей под отсечение/комнату не идёт
					if IsValid(a.ent) and not a.svc then set[a.ent] = true end
				end
				if not fx.noclip then fx.clipset = set end
				fx.roomcand = set
			elseif c.actors then
				fx.roomcand = fx.clipset
			end
			-- звук подъёма при въезде playhead в клип с анимацией (с кулдауном
			-- от спама при дёрганье скраббера туда-сюда)
			if waszero and w.progress > 0.001 and (fx._sndcd or 0) < CurTime() then
				fx._sndcd = CurTime() + 0.4
				playDoorSound(fx, fx.sndopen)
			end
			fx.progress = w.progress
		end
	end
end

-- ---------- тик: анимация, свет, звук, отсечение ----------

-- Сеты переиспользуем между тиками — свежих таблиц на кадр не плодим.
-- Позиции DynamicLight хранятся движком по ссылке на вектор — у каждого
-- fx свой вектор в fx._dlpos/_rdlpos, а не общий scratch.
local claimedSet, candSet = {}, {}

JazzReb.Sched.Think("JazzReb_WhiteDoor_Think", function()
	if not next(WD.All) then
		-- страховка от брошенных clip plane (hot-reload убивал реестр раньше)
		for ent in pairs(WD.ClippedEnts) do
			if IsValid(ent) then ent:SetRenderClipPlaneEnabled(false) end
			WD.ClippedEnts[ent] = nil
		end
		return
	end
	local now = CurTime()
	for ent in pairs(claimedSet) do claimedSet[ent] = nil end
	for key, fx in pairs(WD.All) do
		-- анимация прогресса
		if fx.anim then
			local a = fx.anim
			local tt = math.Clamp((now - a.t0) / a.dur, 0, 1)
			local e = a.easefn and a.easefn(tt) or tt
			fx.progress = a.from + (a.to - a.from) * e
			if tt >= 1 then fx.anim = nil end
		end
		-- DynamicLight перед проёмом
		if fx.light and fx.progress > 0.01 then
			local dl = DynamicLight(fx._ltidx or 0)
			if dl then
				fx._dlpos = fx._dlpos or Vector()
				local c, n = fxCenter(fx), fxNormal(fx)
				fx._dlpos:SetUnpacked(c.x + n.x * 40, c.y + n.y * 40, c.z + n.z * 40)
				dl.pos = fx._dlpos
				dl.r, dl.g, dl.b = 255, 255, 255
				dl.brightness = 4 * fx.progress
				dl.size = 120 + 400 * fx.progress
				dl.decay = 1000
				dl.dietime = now + 0.3
			end
		end
		-- мягкий белый свет внутри комнаты — при открытой двери всегда:
		-- интерьер виден снаружи через проём и должен быть освещён
		if fx.room and fx.light and fx.progress > 0.01 then
			local r = fx.room
			local dl = DynamicLight(fx._rltidx or 16)
			if dl then
				fx._rdlpos = fx._rdlpos or Vector()
				fx._rdlpos:Set(fxRoomCenter(fx))
				dl.pos = fx._rdlpos
				dl.r, dl.g, dl.b = 255, 255, 255
				dl.brightness = 3 * fx.progress
				dl.size = math.max(r.w, r.d, r.h) * 0.9
				dl.decay = 1000
				dl.dietime = now + 0.3
			end
		end
		-- гул пустоты: громкость следует за прогрессом
		if fx.sndhum and not IsValid(fx.hum) and fx.progress > 0.01 then
			local path = fx.sndhum
			sound.PlayFile("sound/" .. path, "noplay noblock", function(st)
				if IsValid(st) and WD.All[key] == fx then
					fx.hum = st
					st:EnableLooping(true)
					st:SetVolume(0)
					st:Play()
				elseif IsValid(st) then st:Stop() end
			end)
		end
		if IsValid(fx.hum) then
			fx.hum:SetVolume(fx.humvol * fx.progress)
			if fx.progress <= 0.001 then
				pcall(function() fx.hum:Stop() end)
				fx.hum = nil
			end
		end
		-- жильцы комнаты: актёр внутри объёма виден только камере в комнате —
		-- снаружи он «за порталом», а не торчит сквозь прозрачные стены.
		-- Членство живое, по позиции: вошёл в объём — в комнате (плоскость
		-- проёма с него снимается), вышел — обратно под обычные правила.
		if fx.room or next(fx.rooments or {}) then
			local camin = fx.room and fxInRoom(fx, EyePos())
			-- кандидаты: явный пул актёров + ВСЁ в объёме комнаты —
			-- «всё что в белой комнате скрывается» (пропы/npc тоже)
			for e in pairs(candSet) do candSet[e] = nil end
			for e in pairs(fx.roomcand or {}) do candSet[e] = true end
			if fx.room then
				local mn, mx = fxRoomAABB(fx)
				for _, e in ipairs(ents.FindInBox(mn, mx)) do candSet[e] = true end
			end
			for ent in pairs(candSet) do
				if IsValid(ent) then
					local inside = fx.room and fxInRoom(fx, ent:GetPos())
					if inside and not fx.rooments[ent] then
						fx.rooments[ent] = true
						releaseEnt(ent)
					elseif not inside and fx.rooments[ent] then
						fx.rooments[ent] = nil
						if ent.JazzRebRoomHidden then
							ent:SetNoDraw(false)
							ent.JazzRebRoomHidden = nil
						end
					end
				end
			end
			for ent in pairs(fx.rooments) do
				if not IsValid(ent) then
					fx.rooments[ent] = nil
				elseif camin then
					if ent.JazzRebRoomHidden then
						ent:SetNoDraw(false)
						ent.JazzRebRoomHidden = nil
					end
				else
					if not ent:GetNoDraw() then ent.JazzRebRoomHidden = true end
					ent:SetNoDraw(true)
				end
			end
		end
		-- отсечение актёров движковой плоскостью (оригинал: plane по
		-- нормали слеба на актёре — движок сам режет геометрию за ней)
		if fx.clipset and fx.progress > 0.01 then
			local n = fxNormal(fx)
			local dist = n:Dot(fx.pos)
			local r2 = fx.clipradius * fx.clipradius
			for ent in pairs(fx.clipset) do
				if IsValid(ent) and not claimedSet[ent] and not fx.rooments[ent]
					and ent:GetPos():DistToSqr(fx.pos) < r2 then
					claimedSet[ent] = true
					fx.clipped[ent] = true
					WD.ClippedEnts[ent] = fx
					ent:SetRenderClipPlaneEnabled(true)
					ent:SetRenderClipPlane(n, dist)
				end
			end
		end
	end
	-- снять плоскости со всех, кого больше никто не держит отсечённым
	for ent in pairs(WD.ClippedEnts) do
		if not IsValid(ent) then
			WD.ClippedEnts[ent] = nil
		elseif not claimedSet[ent] then
			releaseEnt(ent)
		end
	end
end)

-- ---------- рендер: белый слеб ----------
-- Opaque-проход как в оригинале: плита пишет в depth и сама затыкает
-- проём. Белизна — render.SetColorMaterial() + color_white, никаких
-- материалов/моделей/RenderOverride не нужно.

local WHITE = Color(255, 255, 255, 255)

-- комната рисуется тонкими панелями inside-out. Видимая грань inside-out
-- бокса — его ДАЛЬНЯЯ от камеры сторона: поэтому каждый бокс «топорщится»
-- НАРУЖУ из объёма, а видимая грань сидит на границе комнаты (+eps,
-- чтобы не зи-файтить с настоящим полом/косяком на z=0 и x=0).
-- Передняя стена — рамка с ПРОЁМОМ размером со слеб: дверь это окно,
-- с обеих сторон через него видна вторая сторона.
local function drawRoomPanels(fx)
	local r = fx.room
	local x0, x1 = fxRoomSpan(fx)
	local hw = r.w * 0.5
	local sw = math.min((fx.width or 40) * (fx.scale or 1) * 0.5, hw)
	-- проём растёт вместе с поднятием двери (анимация открытия), как раньше
	-- рос белый слеб; закрытая часть проёма остаётся глухой стеной
	local sh = math.min(fxRaise(fx), r.h)
	local thk, eps = 0.5, 0.5
	-- x-диапазоны стен: плоскость двери всегда local x=0; комната лежит
	-- в -x (обычный) или +x (flip), видимая грань = дальняя сторона бокса
	local da, db -- передняя (дверная) стена
	local fa, fb -- задняя стена (xfar)
	if fx.flip then
		da, db = eps, eps + thk
		fa, fb = r.d - eps - thk, r.d - eps
	else
		da, db = -eps - thk, -eps
		fa, fb = -r.d + eps, -r.d + eps + thk
	end
	local pos, ang = fx.pos, fx.ang
	-- mins/maxs для каждого DrawBox пишем в общие scratch-векторы:
	-- движок строит бокс немедленно, хранить ссылки ему незачем
	render.CullMode(MATERIAL_CULLMODE_CW)
	boxMinV:SetUnpacked(fa, -hw - thk, -thk)
	boxMaxV:SetUnpacked(fb, hw + thk, r.h + thk)
	render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- задняя стена
	boxMinV:SetUnpacked(x0 - thk, -hw - thk, eps)
	boxMaxV:SetUnpacked(x1 + thk, hw + thk, eps + thk)
	render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- пол
	boxMinV:SetUnpacked(x0 - thk, -hw - thk, r.h - eps - thk)
	boxMaxV:SetUnpacked(x1 + thk, hw + thk, r.h - eps)
	render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- потолок
	boxMinV:SetUnpacked(x0 - thk, hw - eps - thk, -thk)
	boxMaxV:SetUnpacked(x1 + thk, hw - eps, r.h + thk)
	render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- стена +y
	boxMinV:SetUnpacked(x0 - thk, -hw + eps, -thk)
	boxMaxV:SetUnpacked(x1 + thk, -hw + eps + thk, r.h + thk)
	render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- стена -y
	-- передняя стена: рамка вокруг проёма [±sw × 0..sh]
	boxMinV:SetUnpacked(da, -hw - thk, -thk)
	boxMaxV:SetUnpacked(db, -sw, r.h + thk)
	render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- лево от проёма
	boxMinV:SetUnpacked(da, sw, -thk)
	boxMaxV:SetUnpacked(db, hw + thk, r.h + thk)
	render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- право от проёма
	if sh < r.h then
		boxMinV:SetUnpacked(da, -sw, sh)
		boxMaxV:SetUnpacked(db, sw, r.h + thk)
		render.DrawBox(pos, ang, boxMinV, boxMaxV, WHITE) -- перемычка над проёмом
	end
	render.CullMode(MATERIAL_CULLMODE_CCW)
end

hook.Add("PostDrawOpaqueRenderables", "JazzReb_WhiteDoor_Draw", function(bDepth, bSky)
	if bSky then return end
	if not next(WD.All) then return end
	render.SetColorMaterial()
	-- чужие хуки в том же проходе могут оставить пониженный blend —
	-- слеб от этого рисуется почти невидимым призраком; возвращаем единицу
	render.SetBlend(1)
	local eye = EyePos()	-- один движковый вектор на весь цикл дверей
	for key, fx in pairs(WD.All) do
		local raise = fxRaise(fx)
		-- камера внутри комнаты видит её панели и при закрытой двери:
		-- изнутри запертая комната — белый короб, а не прозрачная дыра
		local camin = fx.room and fxInRoom(fx, eye)
		if fx.room and camin then
			-- внутренние панели рисует JazzReb_WhiteDoor_DrawIn в
			-- translucent-проходе: геометрия карты внутри объёма
			-- комнаты (пропы/браши) доходит сюда только после
			-- opaque, иначе белый короб её не перекроет
		elseif raise > 0.05 then
			local s = fx.scale or 1
			local hw = (fx.width or 40) * s * 0.5
			local ht = math.max((fx.thick or 0.2) * s, 0.05) * 0.5
			if fx.room then
				-- снаружи проём глухо белый: плита-подъём + залив проёма
				-- до верха комнаты — наружу ничего не просвечивает
				local sw = math.min(hw, fx.room.w * 0.5)
				boxMinV:SetUnpacked(-ht, -sw, 0)
				boxMaxV:SetUnpacked(ht, sw, fx.room.h)
				render.DrawBox(fx.pos, fx.ang, boxMinV, boxMaxV, WHITE)
			end
			boxMinV:SetUnpacked(-ht, -hw, 0)
			boxMaxV:SetUnpacked(ht, hw, raise)
			render.DrawBox(fx.pos, fx.ang, boxMinV, boxMaxV, WHITE)
		end
	end
end)

-- Вид изнутри комнаты: белый вакуум. Рисуется в translucent-проходе —
-- самый поздний 3D-проход — потому что в объёме комнаты может
-- оказаться геометрия карты (пропы/браши бара): прозрачные её куски
-- идут после opaque-прохода и перекрыли бы обычные стены. Трюк с
-- глубиной: транслюцентные пропы не пишут depth — панели с обычным
-- z-тестом проходят против геометрии за ними и закрашивают их. А
-- непрозрачные жильцы комнаты (кот-актёр и пр.) пишут depth ближе
-- стен и выживают сами — вручную их дорисовывать не нужно.
hook.Add("PostDrawTranslucentRenderables", "JazzReb_WhiteDoor_DrawIn", function(bDepth, bSky)
	if bSky then return end
	local campos = EyePos()	-- один движковый вектор на весь цикл дверей
	for key, fx in pairs(WD.All) do
		if not fx.room then continue end
		if fxInRoom(fx, campos) then
			render.SetColorMaterial()
			render.SetBlend(1)
			drawRoomPanels(fx)
			-- транслюцентные жильцы (кот-C_BaseFlex и пр.) depth не пишут
			-- и стены их закрасили бы — дорисовываем поверх вручную
			for ent in pairs(fx.rooments or {}) do
				if IsValid(ent) then ent:DrawModel() end
			end
		else
			-- обратная сторона двери (та, что смотрит внутрь комнаты):
			-- пропы комнаты/бара между камерой и дверной плоскостью
			-- рисуются в этом проходе поверх opaque-залива — дублируем
			-- залив проёма и слеб с IgnoreZ, чтобы ничего не просвечивало.
			-- localX = локальная x камеры — тот же скаляр, что считает fxInRoom
			local f = fxBasis(fx).f
			local localX = (campos.x - fx.pos.x) * f.x
				+ (campos.y - fx.pos.y) * f.y
				+ (campos.z - fx.pos.z) * f.z
			local roomSide = fx.flip and localX > 0 or (not fx.flip and localX < 0)
			local raise = fxRaise(fx)
			if roomSide and raise > 0.05 then
				render.SetColorMaterial()
				render.SetBlend(1)
				local s = fx.scale or 1
				local hw = (fx.width or 40) * s * 0.5
				local ht = math.max((fx.thick or 0.2) * s, 0.05) * 0.5
				local sw = math.min(hw, fx.room.w * 0.5)
				cam.IgnoreZ(true)
				boxMinV:SetUnpacked(-ht, -sw, 0)
				boxMaxV:SetUnpacked(ht, sw, fx.room.h)
				render.DrawBox(fx.pos, fx.ang, boxMinV, boxMaxV, WHITE)
				boxMinV:SetUnpacked(-ht, -hw, 0)
				boxMaxV:SetUnpacked(ht, hw, raise)
				render.DrawBox(fx.pos, fx.ang, boxMinV, boxMaxV, WHITE)
				cam.IgnoreZ(false)
			end
		end
	end
end)
