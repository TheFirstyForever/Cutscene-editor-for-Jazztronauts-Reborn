-- =============================================
-- [Cutscene] Runtime-проигрыватель (client)
-- =============================================
-- Секвенсор битов (стейт-машина, не корутина — проще дебажить и
-- переживать ошибки), клиентские актёры с ручным cycle анимаций,
-- камера через CalcView по трекам, фриз игрока затиранием usercmd.
-- Подмена живых jazz_cat: участвующие в сцене коты прячутся локально
-- на время сцены, их место занимают клиентские копии.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene
local UI = CS.UI

CS.Runtime = CS.Runtime or {}
local RT = CS.Runtime

RT.active = RT.active or nil

-- ---------- актёры ----------

local function lookupSeq(ent, seqname)
	if not seqname or seqname == "" then return nil end
	local seq = ent:LookupSequence(seqname)
	if seq == -1 then
		ErrorNoHalt("[Cutscene] модель " .. tostring(ent:GetModel()) .. ": нет секвенции '" .. seqname .. "'\n")
		return nil
	end
	return seq
end

local function setActorAnim(inst, name, seqname, rate, finishidle, loop)
	local a = inst.actors[name]
	if not a then
		ErrorNoHalt("[Cutscene] сцена '" .. inst.scene.id .. "': нет актёра '" .. tostring(name) .. "'\n")
		return
	end
	local seq = lookupSeq(a.ent, seqname)
	if not seq then return end
	a.anim = {
		seq = seq,
		rate = rate or 1,
		t0 = CurTime(),
		dur = a.ent:SequenceDuration(seq),
		finishidle = finishidle,
		loop = loop or nil,
	}
	a.ent:SetSequence(seq)
	a.ent:SetCycle(0)
end

local function spawnActors(inst)
	for name, def in pairs(inst.scene.actors) do
		local ply = LocalPlayer()
		local model = def.model
		if def.isplayer and IsValid(ply) then model = ply:GetModel() end
		local ent = ClientsideModel(model, RENDERGROUP_OPAQUE)
		if not IsValid(ent) then
			ErrorNoHalt("[Cutscene] не удалось создать актёра '" .. name .. "' (" .. tostring(model) .. ")\n")
		else
			ent:SetPos(def.pos or vector_origin)
			ent:SetAngles(def.ang or angle_zero)
			if def.isplayer and IsValid(ply) then
				ent:SetSkin(ply:GetSkin())
				for idx = 0, (ply:GetNumBodyGroups() or 0) - 1 do
					ent:SetBodygroup(idx, ply:GetBodygroup(idx))
				end
			else
				ent:SetSkin(def.skin or 0)
				for idx, val in pairs(def.bodygroups or {}) do ent:SetBodygroup(idx, val) end
			end
			if def.scale and def.scale ~= 1 then ent:SetModelScale(def.scale, 0.000001) end
			ent:Spawn()

			CS.ChannelStatic["actor." .. name] = { pos = def.pos, ang = def.ang }

			local actor = { ent = ent, def = def }
			inst.actors[name] = actor
			if def.idle then
				setActorAnim(inst, name, def.idle, 1, nil, true)
			elseif def.isplayer then
				local ok, seq = CS.ApplyPlayerIdle(ent)
				if ok then
					actor.anim = {
						seq = seq,
						rate = 1,
						t0 = CurTime(),
						dur = ent:SequenceDuration(seq),
						loop = true,
					}
				end
			end
		end
	end
end

-- прячем живых jazz_cat, чьи npcid задействованы в сцене
local function hideLivingCats(inst)
	for name, def in pairs(inst.scene.actors) do
		if def.npcname and missions and missions.GetNPCID then
			local npcid = missions.GetNPCID(def.npcname)
			if npcid then
				for _, cat in ipairs(JazzReb.ClassWatch.Watch("jazz_cat")) do
					if IsValid(cat) and cat.GetNPCID and cat:GetNPCID() == npcid and not cat:GetNoDraw() then
						cat:SetNoDraw(true)
						table.insert(inst.hidden, cat)
					end
				end
			end
		end
	end
end

local function startBonePose(inst, name, bones, dur, ease, baseoverride)
	local a = inst.actors[name]
	if not a or not IsValid(a.ent) then
		ErrorNoHalt("[Cutscene] сцена '" .. inst.scene.id .. "': bonepose неизвестного актёра '" .. tostring(name) .. "'\n")
		return
	end
	if not bones or not next(bones) then return end
	-- baseoverride — явная стартовая поза вместо текущей (кейфрейм-цепочки:
	-- первый переход обязан стартовать точно из позы первого ключа,
	-- а не из того, где актёра оставили предыдущие биты)
	local base = CS.CopyBoneMap(baseoverride or a.bones)
	local target = CS.CopyBoneMap(bones)
	dur = math.max(dur or 0, 0)
	if dur <= 0 then
		a.bones = CS.MergeBoneMap(base, target)
		a.boneanim = nil
		CS.ApplyBonePose(a.ent, a.bones)
		return
	end
	a.boneanim = {
		base = base,
		target = target,
		t0 = CurTime(),
		dur = dur,
		easefn = CS.EaseFn(ease),
	}
end

-- тик анимаций, bone-поз и каналов движения актёров
local function tickActors(inst)
	local now = CurTime()
	for name, a in pairs(inst.actors) do
		if not IsValid(a.ent) then continue end

		-- движение по треку
		local pos, ang = CS.ReadChannel("actor." .. name)
		if pos then a.ent:SetPos(pos) end
		if ang then a.ent:SetAngles(ang) end

		-- ручной cycle, ClientsideModel сама не тикает
		if a.anim then
			local an = a.anim
			if an.dur and an.dur > 0 then
				local p = an.rate * (now - an.t0) / an.dur
				if p >= 1 and an.finishidle then
					setActorAnim(inst, name, an.finishidle, 1, nil, true)
				else
					a.ent:SetCycle(an.loop and p % 1 or math.min(p, 1))
				end
			end
		end

		if a.boneanim then
			local ba = a.boneanim
			local t = math.Clamp((now - ba.t0) / ba.dur, 0, 1)
			local f = ba.easefn and ba.easefn(t) or t
			local patch = CS.LerpBonePatch(ba.base, ba.target, f)
			a.bones = CS.MergeBoneMap(ba.base, patch)
			if t >= 1 then
				a.bones = CS.MergeBoneMap(ba.base, ba.target)
				a.boneanim = nil
			end
		end
		if a.bones then
			CS.ApplyBonePose(a.ent, a.bones)
		end
	end
end

-- ---------- камера ----------

local camstate = _G.JazzReb_CS_CAMSTATE or {}
_G.JazzReb_CS_CAMSTATE = camstate

local function setCamShot(inst, shotname, dur, ease)
	local shot = inst.scene.shots[shotname]
	if not shot then
		ErrorNoHalt("[Cutscene] сцена '" .. inst.scene.id .. "': нет шота '" .. tostring(shotname) .. "'\n")
		return
	end
	camstate.active = true
	CS.StartClip("camera", {
		pos_to = shot.pos, ang_to = shot.ang, fov_to = shot.fov,
		dur = dur or 0, ease = ease or "inout",
	})
	-- PVS: просим сервер прогрузить точку камеры
	net.Start("jazz_reb_cs_pvs")
	net.WriteVector(shot.pos)
	net.SendToServer()
end

hook.Add("CalcView", "JazzReb_CS_CamView", function(ply, origin, angles, fov)
	if not RT.active or not camstate.active then return end
	local pos, ang, cfov = CS.ReadChannel("camera")
	if not pos then return end
	return {
		origin = pos,
		angles = ang or angles,
		fov = cfov or fov,
		drawviewer = false,
	}
end)

hook.Add("PreDrawViewModel", "JazzReb_CS_HideViewmodel", function()
	if RT.active and camstate.active then return true end
end)

-- ---------- фриз игрока ----------

hook.Add("StartCommand", "JazzReb_CS_LockPlayer", function(ply, cmd)
	local inst = RT.active
	if not inst or ply ~= LocalPlayer() then return end
	if not inst.lockang then inst.lockang = ply:EyeAngles() end
	cmd:ClearMovement()
	cmd:ClearButtons()
	cmd:SetViewAngles(inst.lockang)
end)

-- ---------- переходы (fade, стиль оригинала) ----------
-- Чёрный экран с amount²-easing и звуками slide.wav. Применение:
-- переключение камеры/сцены происходит под полной чернотой —
-- глаз не ловит резкой смены кадра.

local txState = 0        -- 0 = нет, -1 = затемнение(out), 1 = прояснение(in)
local txStart = 0
local txRate = 0.75
local txGen = 0

local function transitionOut()
	surface.PlaySound("jazztronauts/slide.wav")
	txState = -1
	txStart = CurTime()
	txGen = txGen + 1
	return txGen
end

local function transitionIn(gen)
	if gen ~= txGen then return end
	surface.PlaySound("jazztronauts/slide_reverse.wav")
	txState = 1
	txStart = CurTime()
end

local function resetTransition()
	txGen = txGen + 1
	txState = 0
end

-- полный цикл: затемнение и обратно; fn выполняется под полной
-- чернотой (она наступает через ~1.33с после старта out)
local function transitionWrap(fn, holdtime)
	local gen = transitionOut()
	local hold = holdtime or 1.5
	timer.Simple(hold - 0.05, function()
		if fn then fn() end
	end)
	timer.Simple(hold, function()
		transitionIn(gen)
	end)
end

hook.Add("PostRenderVGUI", "JazzReb_CS_Transition", function()
	if txState == 0 then return end
	local amount = (CurTime() - txStart) * txRate
	if txState == -1 then
		amount = 1 - amount -- out: от прозрачного к чёрному
	end
	if amount < 0 then
		if txState == -1 then
			surface.SetDrawColor(0, 0, 0, 255)
			surface.DrawRect(0, 0, ScrW(), ScrH())
		end
		return
	end
	if amount > 1 then
		if txState == -1 then
			-- out завершён: держим полную черноту, пока не пустят in
			surface.SetDrawColor(0, 0, 0, 255)
			surface.DrawRect(0, 0, ScrW(), ScrH())
		end
		return
	end
	amount = amount * amount
	surface.SetDrawColor(0, 0, 0, 255 - amount * 255)
	surface.DrawRect(0, 0, ScrW(), ScrH())
end)

-- ---------- музыка ----------

-- hot-reload обнуляет file-local переменные, но звуковой канал продолжает
-- играть. Держим ссылку в глобальном keep, иначе после перезагрузки файла
-- музыку уже ничем не остановить.
local audiokeep = _G.JazzReb_CS_AUDIO_KEEP or {}
_G.JazzReb_CS_AUDIO_KEEP = audiokeep
audiokeep.vol = audiokeep.vol or 1

local function soundFilePath(path)
	path = tostring(path or "")
	if string.sub(string.lower(path), 1, 6) == "sound/" then return path end
	return "sound/" .. path
end

local function bgmTimerName(station, suffix)
	return "JazzReb_CS_BGMFade_" .. tostring(station) .. "_" .. suffix
end

local function stopBGM(fadeout)
	local station = audiokeep.station
	audiokeep.station = nil
	if not station then return end
	fadeout = tonumber(fadeout) or 0
	if fadeout > 0 and IsValid(station) then
		local v0 = IsValid(station) and station:GetVolume() or audiokeep.vol or 1
		local t0 = CurTime()
		local tname = bgmTimerName(station, "out")
		timer.Remove(tname)
		timer.Create(tname, math.max(fadeout / 10, 0.02), 10, function()
			if not IsValid(station) then return end
			local f = math.Clamp(1 - (CurTime() - t0) / fadeout, 0, 1)
			station:SetVolume(v0 * f)
			if f <= 0 then station:Stop() end
		end)
	else
		pcall(function() station:Stop() end)
	end
end

local function playBGM(path, vol, fadein)
	stopBGM()
	vol = vol or 1
	fadein = tonumber(fadein) or 0
	sound.PlayFile(soundFilePath(path), "noblock", function(station, errid, errname)
		if IsValid(station) then
			station:EnableLooping(true)
			audiokeep.vol = vol
			audiokeep.station = station
			if fadein > 0 then
				local t0 = CurTime()
				local tname = bgmTimerName(station, "in")
				station:SetVolume(0)
				timer.Remove(tname)
				timer.Create(tname, math.max(fadein / 10, 0.02), 10, function()
					if audiokeep.station ~= station or not IsValid(station) then return end
					local f = math.Clamp((CurTime() - t0) / fadein, 0, 1)
					station:SetVolume(vol * f)
				end)
			else
				station:SetVolume(vol)
			end
		else
			ErrorNoHalt("[Cutscene] bgm не загрузился: " .. tostring(path) .. " (" .. tostring(errname) .. ")\n")
		end
	end)
end

RT.DebugAudioState = function()
	local st = audiokeep.station
	local snd = audiokeep.lastsnd
	return {
		bgm = IsValid(st) and true or false,
		vol = IsValid(st) and st:GetVolume() or nil,
		rate = IsValid(st) and st:GetPlaybackRate() or nil,
		time = IsValid(st) and st:GetTime() or nil,
		snd = IsValid(snd) and true or false,
		sndvol = IsValid(snd) and snd:GetVolume() or nil,
		sndrate = IsValid(snd) and snd:GetPlaybackRate() or nil,
	}
end

-- ---------- секвенсор ----------

local function playSnd(path, vol, pitch)
	vol = vol or 1
	local rate = (pitch or 100) / 100
	sound.PlayFile(soundFilePath(path), "noplay", function(station, errid, errname)
		if IsValid(station) then
			audiokeep.lastsnd = station
			station:SetVolume(vol)
			station:SetPlaybackRate(rate)
			station:Play()
		else
			ErrorNoHalt("[Cutscene] snd не загрузился: " .. tostring(path) .. " (" .. tostring(errname) .. ")\n")
		end
	end)
end

local function speakerName(inst, name)
	local def = inst.scene.actors[name]
	if not def then return name end
	if def.displayname then return def.displayname end
	if def.npcname and missions and missions.GetNPCID and missions.GetNPCPrettyName then
		local npcid = missions.GetNPCID(def.npcname)
		local pretty = npcid and missions.GetNPCPrettyName(npcid)
		if pretty then return pretty end
	end
	return name
end

-- завершение диалога отпускает анимации с флагом loopdialog:
-- актёры возвращаются в заданную стойку (или свою idle) с лупом
local function releaseDialogLoops(inst)
	if not inst.dialogloops then return end
	for _, dl in ipairs(inst.dialogloops) do
		local a = inst.actors[dl.actor]
		if a and IsValid(a.ent) and a.anim then
			local idle = dl.finishidle or (a.def and a.def.idle) or "idle"
			setActorAnim(inst, dl.actor, idle, 1, nil, true)
		end
	end
	inst.dialogloops = nil
end

-- исполнение inline-триггера реплики
local function fireInlineEvent(inst, actorname, ev)
	if ev.type == "skin" then
		local a = inst.actors[actorname]
		if a and IsValid(a.ent) then a.ent:SetSkin(ev.skin) end
	elseif ev.type == "anim" then
		setActorAnim(inst, actorname, ev.seq, 1, ev.finishidle)
	elseif ev.type == "cam" then
		setCamShot(inst, ev.shot, ev.dur or 0)
	elseif ev.type == "snd" then
		playSnd(ev.path, ev.vol, ev.pitch)
	end
end

local function cleanupScene(inst)
	-- живые коты обратно
	for _, cat in ipairs(inst.hidden) do
		if IsValid(cat) then cat:SetNoDraw(false) end
	end

	-- актёры — явное удаление, без GC-лотереи оригинала
	for name, a in pairs(inst.actors) do
		if IsValid(a.ent) then a.ent:Remove() end
	end

	-- белые двери сцены: модели/свет/гул/отсечение уходят вместе с ней
	if CS.WhiteDoor then CS.WhiteDoor.DestroyOwner(inst) end

	CS.ClearTracks()
	UI.Reset()
	stopBGM()
	camstate.active = false
	gui.EnableScreenClicker(false)
end

local function endScene(inst, completed)
	if RT.active ~= inst then return end
	if inst.finishing then return end

	inst.halted = true

	-- аварийный выход (смерть, ошибка) — убираемся мгновенно, без театра.
	-- Нормальный финиш — под переходом: экран темнеет, под чернотой
	-- уборка, камера и управление возвращаются незаметно для глаза.
	if not completed then
		if not inst.silent then
			net.Start("jazz_reb_cs_end")
			net.WriteString(inst.scene.id)
			net.WriteBit(false)
			net.SendToServer()
		end
		RT.active = nil
		resetTransition()
		cleanupScene(inst)
		return
	end

	inst.finishing = true
	local gen = transitionOut()
	timer.Simple(1.45, function()
		if RT.active ~= inst then return end
		if not inst.silent then
			net.Start("jazz_reb_cs_end")
			net.WriteString(inst.scene.id)
			net.WriteBit(true)
			net.SendToServer()
		end
		RT.active = nil
		cleanupScene(inst)
	end)
	timer.Simple(1.5, function()
		transitionIn(gen)
	end)
end
RT.Stop = function() if RT.active then endScene(RT.active, false) end end

local function execBit(inst, lane, bit)
	local t = bit.type

	if t == "say" then
		-- опциональные skin/anim в начале реплики
		if bit.skin then
			local a = inst.actors[bit.actor]
			if a and IsValid(a.ent) then a.ent:SetSkin(bit.skin) end
		end
		if bit.anim then
			setActorAnim(inst, bit.actor, bit.anim, 1)
		end
		lane.wait = { type = "say" }
		local actor = inst.actors[bit.actor]
		local speakerent = actor and actor.ent
		local voice = actor and UI.VoiceForModel(actor.def and actor.def.model or (IsValid(speakerent) and speakerent:GetModel()))
		UI.StartLine(bit, speakerName(inst, bit.actor), speakerent,
			function(ev) fireInlineEvent(inst, bit.actor, ev) end,
			function()
				if RT.active ~= inst then return end
				lane.wait = nil
				-- диалог — глобальный барьер: его завершение отпирает
				-- биты с needgate на ВСЕХ лайнах, поэтому шагаем всё
				inst.dialoggate = (inst.dialoggate or 0) + 1
				releaseDialogLoops(inst)
				CS.RuntimeStep(inst)
			end, voice)

	elseif t == "choice" then
		lane.wait = { type = "choice" }
		local texts = {}
		for i, o in ipairs(bit.options) do texts[i] = { text = o.text } end
		UI.ShowChoice(texts, function(i)
			if RT.active ~= inst then return end
			local opt = bit.options[i]
			if not opt then return end
			if opt.effect then
				net.Start("jazz_reb_cs_choice")
				net.WriteString(inst.scene.id)
				net.WriteUInt(i, 8)
				net.SendToServer()
			end
			if opt.goto_idx then lane.idx = opt.goto_idx end

			-- как в оригинале: выбранный вариант проговаривается печатью
			-- от имени игрока, потом секвенсор идёт в ветку
			local function gotoBranch()
				if RT.active ~= inst then return end
				lane.wait = nil
				inst.dialoggate = (inst.dialoggate or 0) + 1
				releaseDialogLoops(inst)
				CS.RuntimeStep(inst)
			end
			if opt.text and opt.text ~= "" then
				local chars, events = CS.ParseSayText(escapeMarkup(opt.text), "choice-echo " .. inst.scene.id)
				local echo = { chars = chars, events = events, rate = 1.5 }
				lane.wait = { type = "say" }
				local nick = IsValid(LocalPlayer()) and LocalPlayer():Nick() or "player"
				UI.StartLine(echo, nick, nil,
					function() end,
					gotoBranch,
					UI.VoiceForModel(nil))
			else
				gotoBranch()
			end
		end)

	elseif t == "cam" then
		setCamShot(inst, bit.shot, 0)

	elseif t == "cammove" then
		setCamShot(inst, bit.shot, bit.dur, bit.ease)
		if bit.sync then
			lane.wait = { type = "time", til = CurTime() + bit.dur }
		end

	elseif t == "camspline" then
		-- бесшовная цепь пролётов: один сплайн-клип на канале камеры,
		-- скорость на стыках не сбрасывается (cl_tracks CS.EvalBakedSpline)
		camstate.active = true
		CS.StartClip("camera", {
			spline = { points = bit.points, durs = bit.durs },
			dur = bit.dur or 1,
		})
		-- PVS по каждому вейпоинту: цепь может протягиваться через весь уровень
		for _, p in ipairs(bit.points or {}) do
			if isvector(p.pos) then
				net.Start("jazz_reb_cs_pvs")
				net.WriteVector(p.pos)
				net.SendToServer()
			end
		end
		if bit.sync then
			lane.wait = { type = "time", til = CurTime() + (bit.dur or 0) }
		end

	elseif t == "camfov" then
		if bit.dur and bit.dur > 0 then
			CS.StartClip("camera", { fov_to = bit.fov, dur = bit.dur, ease = bit.ease })
		else
			CS.ChannelStatic["camera"] = CS.ChannelStatic["camera"] or {}
			CS.ChannelStatic["camera"].fov = bit.fov
			if CS.Tracks["camera"] then CS.Tracks["camera"].fov_to = bit.fov end
		end

	elseif t == "anim" then
		-- loopdialog: анимация крутится по кругу, пока ближайший диалог
		-- не будет прочитан игроком, затем актёр возвращается в стойку
		if bit.loopdialog then
			setActorAnim(inst, bit.actor, bit.seq, bit.rate, nil, true)
			inst.dialogloops = inst.dialogloops or {}
			inst.dialogloops[#inst.dialogloops + 1] = { actor = bit.actor, finishidle = bit.finishidle }
		else
			setActorAnim(inst, bit.actor, bit.seq, bit.rate, bit.finishidle)
		end

	elseif t == "skin" then
		local a = inst.actors[bit.actor]
		if a and IsValid(a.ent) then a.ent:SetSkin(bit.skin) end

	elseif t == "bonepose" then
		startBonePose(inst, bit.actor, bit.bones, bit.dur, bit.ease, bit.base)
		if bit.sync then
			lane.wait = { type = "time", til = CurTime() + (bit.dur or 0) }
		end

	elseif t == "move" then
		CS.StartClip("actor." .. bit.actor, {
			pos_to = bit.pos, ang_to = bit.ang,
			pos_from = bit.pos_from, ang_from = bit.ang_from,
			dur = bit.dur, ease = bit.ease,
		})
		if bit.sync then
			lane.wait = { type = "time", til = CurTime() + bit.dur }
		end

	elseif t == "bgm" then
		playBGM(bit.path, bit.vol, bit.fadein)

	elseif t == "bgmstop" then
		stopBGM(bit.fadeout)

	elseif t == "snd" then
		playSnd(bit.path, bit.vol, bit.pitch)

	elseif t == "mapaction" then
		-- действие карты живёт на сервере; шлём и идём дальше не дожидаясь —
		-- как snd: эффект мгновенный, синхронизировать нечего
		net.Start("jazz_reb_cs_mapact")
		net.WriteString(inst.scene.id)
		net.WriteString(bit.action or "")
		net.SendToServer()

	elseif t == "whitedoor" then
		-- белая дверь-портал: целиком клиентский эффект (cl_whitedoor),
		-- серверную сторону не трогает. dur бита — длительность анимации
		-- распаха; лайн держим только при sync, иначе идём дальше
		if CS.WhiteDoor then
			CS.WhiteDoor.Bit(inst, bit)
			if bit.sync then
				lane.wait = { type = "time", til = CurTime() + (bit.dur or 0) }
			end
		end

	elseif t == "waitlanes" then
		-- барьер «после всех лайнов»: лайн стоит, пока остальные лайны
		-- не дошли до конца своих цепочек (ручной flow с ветвлениями
		-- стартует после того как отыграли трековые лайны)
		lane.wait = { type = "lanes" }

	elseif t == "wait" then
		lane.wait = { type = "time", til = CurTime() + bit.dur }

	elseif t == "call" then
		local ok, err = pcall(bit.fn, inst)
		if not ok then ErrorNoHalt("[Cutscene] call в сцене '" .. inst.scene.id .. "': " .. tostring(err) .. "\n") end

	elseif t == "jump" then
		lane.idx = bit.idx or (#lane.bits + 1)

	elseif t == "finish" then
		endScene(inst, true)

	else
		ErrorNoHalt("[Cutscene] неизвестный бит '" .. tostring(t) .. "' в сцене '" .. inst.scene.id .. "'\n")
	end
end

-- шаг одного лайна: крутим его биты, пока они неблокирующие.
-- Лайн останавливается на: блокирующем бите (lane.wait), диалоговом
-- барьере (needgate — ждём click-to-continue раньше идущего диалога)
-- или на конце цепочки. needgate-бит НЕ потребляется — следующий
-- RuntimeStep (после завершения диалога) вернётся к нему снова.
local function LaneStep(inst, lane)
	local guard = 0
	while not lane.wait and RT.active == inst and not inst.halted do
		guard = guard + 1
		if guard > 500 then
			ErrorNoHalt("[Cutscene] сцена '" .. inst.scene.id .. "': зацикливание секвенсора, аварийный стоп\n")
			endScene(inst, false)
			return
		end
		local bit = lane.bits[lane.idx]
		if not bit then
			lane.done = true
			return
		end
		if bit.needgate and bit.needgate > (inst.dialoggate or 0) then
			return -- диалоговый барьер: ждём, RuntimeStep перепроверит
		end
		lane.idx = lane.idx + 1
		local ok, err = pcall(execBit, inst, lane, bit)
		if not ok then
			ErrorNoHalt("[Cutscene] бит '" .. tostring(bit.type) .. "' сцены '" .. inst.scene.id .. "' упал: " .. tostring(err) .. "\n")
			endScene(inst, false)
			return
		end
	end
end

function CS.RuntimeStep(inst)
	-- стартовое затемнение: актёры ещё не заспавнены (spawnActors в
	-- timer.Simple(1.45)), а Think-хук зовёт нас каждый кадр — биты не
	-- исполняем, иначе anim/move упадут 'нет актёра' и лайны дойдут
	-- до конца до старта сцены
	if inst.entering then return end
	-- снятие барьеров waitlanes: лайн отпускаем, когда все ПРОЧИЕ
	-- лайны закончили цепочки и ничего не ждут
	for li, lane in ipairs(inst.lanes) do
		if lane.wait and lane.wait.type == "lanes" then
			local alldone = true
			for oi, other in ipairs(inst.lanes) do
				if oi ~= li and (not other.done or other.wait) then
					alldone = false
					break
				end
			end
			if alldone then lane.wait = nil end
		end
	end
	for _, lane in ipairs(inst.lanes) do
		if not lane.done then LaneStep(inst, lane) end
		if RT.active ~= inst or inst.halted then return end
	end
	-- конец сцены: ВСЕ лайны дошли до конца цепочек и ничего не ждут —
	-- никакого хвостового таймера, последнее событие и есть финал
	for _, lane in ipairs(inst.lanes) do
		if not lane.done or lane.wait then return end
	end
	endScene(inst, true)
end

-- сторожок: если сцена умерла аномально (перезагрузка lua-стейта,
-- ошибка до endScene) — живые коты не должны остаться невидимыми.
-- В геймоде у jazz_cat нет штатных невидимых состояний, так что безопасно.
local lastWatch = 0
JazzReb.Sched.Think("JazzReb_CS_CatWatch", function()
	if RT.active or (CS.Editor and CS.Editor.active) then return end
	if CurTime() - lastWatch < 2 then return end
	lastWatch = CurTime()
	for _, cat in ipairs(JazzReb.ClassWatch.Watch("jazz_cat")) do
		if IsValid(cat) and cat:GetNoDraw() then cat:SetNoDraw(false) end
	end
end)

-- тик ожиданий, актёров и аварийной смерти игрока
JazzReb.Sched.Think("JazzReb_CS_RuntimeThink", function()
	local inst = RT.active
	if not inst then return end

	local ply = LocalPlayer()
	if not IsValid(ply) or not ply:Alive() then
		endScene(inst, false)
		return
	end

	tickActors(inst)

	-- тик ожиданий всех лайнов: time-wait дотикал — лайн идёт дальше
	for _, lane in ipairs(inst.lanes or {}) do
		if lane.wait and lane.wait.type == "time" and CurTime() >= lane.wait.til then
			lane.wait = nil
		end
		-- аварийное состояние: лайн ждёт реплику, а строки нет —
		-- значит что-то пошло не так в execBit/UI. Не висим слепыми.
		if lane.wait and lane.wait.type == "say" and not UI.line then
			ErrorNoHalt("[Cutscene] сцена '" .. inst.scene.id .. "': wait=say без строки UI, аварийный выход\n")
			endScene(inst, false)
			return
		elseif lane.wait and lane.wait.type == "choice" and not UI.choice then
			ErrorNoHalt("[Cutscene] сцена '" .. inst.scene.id .. "': wait=choice без панели выбора, аварийный выход\n")
			endScene(inst, false)
			return
		end
	end
	-- снятые time-wait'ы могли отпереть лайны (или сцена завершилась)
	CS.RuntimeStep(inst)
end)

-- ---------- запуск ----------

local function escapeMarkup(text)
	return (string.gsub(text or "", "([\\%%{}])", "\\%1"))
end

-- report: если true — при отказе отвечаем серверу end(false), чтобы
-- он снял active-флаг и не висел в рассинхроне вечно
function CS.PlayScene(sceneid, variant, report)
	local function fail(reason)
		ErrorNoHalt("[Cutscene] " .. reason .. "\n")
		if report then
			net.Start("jazz_reb_cs_end")
			net.WriteString(sceneid)
			net.WriteBit(false)
			net.SendToServer()
		end
		return false
	end

	local scene = CS.Scenes[sceneid]
	if not scene then
		return fail("неизвестная сцена '" .. tostring(sceneid) .. "'")
	end
	if RT.active then
		return fail("сцена '" .. RT.active.scene.id .. "' уже играет, отклоняю '" .. sceneid .. "'")
	end

	-- {player} подставляем реальным ником здесь, в рантайме: на момент
	-- загрузки файлов сцен LocalPlayer ещё не существует. Пересобираем
	-- разметку say/choice битов, где встречается плейсхолдер.
	local nick = IsValid(LocalPlayer()) and LocalPlayer():Nick() or "player"
	local nicksafe = escapeMarkup(nick)
	for _, bit in ipairs(scene.bits) do
		if bit.type == "say" and string.find(bit.rawtext, "{player}", 1, true) then
			local chars, events = CS.ParseSayText(string.Replace(bit.rawtext, "{player}", nicksafe), "runtime " .. sceneid)
			bit.chars = chars
			bit.events = events
		elseif bit.type == "choice" then
			for _, o in ipairs(bit.options) do
				if string.find(o.rawtext, "{player}", 1, true) then
					o.text = string.Replace(o.rawtext, "{player}", nick)
				end
			end
		end
	end

	-- реактивные лайны: каждый — независимая цепочка битов со своим
	-- курсором и ожиданием. Legacy-сцена без scene.lanes исполняется
	-- как один линейный лайн поверх плоского flow (старое поведение).
	local lanes = {}
	if scene.lanes then
		for _, ld in ipairs(scene.lanes) do
			lanes[#lanes + 1] = { bits = ld.bits or ld, idx = 1 }
		end
	else
		lanes[1] = { bits = scene.bits, idx = 1 }
	end

	local inst = {
		scene = scene,
		variant = variant or 0,
		lanes = lanes,
		dialoggate = 0,
		actors = {},
		hidden = {},
		startt = CurTime(),
		silent = not report,
	}
	RT.active = inst

	-- старт под переходом: экран темнеет, под чернотой спавним
	-- актёров и включаем камеру/секвенсор, затем прояснение
	inst.entering = true
	local gen = transitionOut()
	timer.Simple(1.45, function()
		if RT.active ~= inst then return end
		spawnActors(inst)
		hideLivingCats(inst)
		inst.entering = nil
		CS.RuntimeStep(inst)
	end)
	timer.Simple(1.5, function()
		transitionIn(gen)
	end)
	return true
end

net.Receive("jazz_reb_cs_start", function()
	local sceneid = net.ReadString()
	local variant = net.ReadUInt(8)
	CS.PlayScene(sceneid, variant, true)
end)

-- клиентский Lua-стейт при changelevel сохраняется, а серверный active
-- уже умер. Без жёсткого сброса сцена продолжала бы зомби-камеру и
-- StartCommand-фриз на новой карте, а end-отчёт всё равно был бы отклонён.
hook.Add("InitPostEntity", "JazzReb_CS_MapReset", function()
	local inst = RT.active
	RT.active = nil
	resetTransition()
	-- клиентский стейт переживает changelevel: реестр дверей ссылается
	-- на мёртвые энтити старой карты — чистим целиком, независимо от inst
	if CS.WhiteDoor then CS.WhiteDoor.DestroyAll() end
	if inst then
		cleanupScene(inst)
	else
		CS.ClearTracks()
		UI.Reset()
		stopBGM()
		camstate.active = false
		gui.EnableScreenClicker(false)
	end
end)

-- аварийный стоп для отладки
concommand.Add("jazz_reb_cs_stop", function()
	if RT.active then
		RT.Stop()
		print("[Cutscene] остановлено")
	else
		print("[Cutscene] нет активной сцены")
	end
end)

-- запуск сцены: форвард на сервер (сервер — авторитет запуска)
concommand.Add("jazz_reb_cs_play", function(ply, cmd, args)
	if not args[1] then
		print("[Cutscene] сцены: " .. table.concat(table.GetKeys(CS.Scenes), ", "))
		return
	end
	net.Start("jazz_reb_cs_reqstart")
	net.WriteString(args[1])
	net.WriteUInt(tonumber(args[2] or "0") or 0, 8)
	net.SendToServer()
	print("[Cutscene] запрошен запуск '" .. args[1] .. "'")
end)

-- локальный запуск в обход сервера (отладка)
concommand.Add("jazz_reb_cs_play_local", function(ply, cmd, args)
	if not args[1] then
		print("[Cutscene] сцены: " .. table.concat(table.GetKeys(CS.Scenes), ", "))
		return
	end
	CS.PlayScene(args[1], 0)
end)
