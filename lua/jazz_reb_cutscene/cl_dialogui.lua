-- =============================================
-- [Cutscene] Диалоговый UI (client)
-- =============================================
-- Стиль повторяет оригинал Jazztronauts: коробка chatbox.png с
-- хвостиком, имя спикера стилизованным шрифтом поверх, портрет спикера —
-- 3D-вырезка через cam.Start3D в кость головы, "Click to continue...",
-- выборы — кремовые кнопки на розовой подложке.
-- Печать с паузами (%) и inline-триггерами — как раньше.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene

CS.UI = CS.UI or {}
local UI = CS.UI

-- ---------- кэш текста: ноль аллокаций в per-frame коде ----------
-- SetFont/GetTextSize/string.upper дорогие для paint-хука — замеры
-- кэшируем по паре (шрифт, строка), перенос строк — по (шрифт, ширина,
-- текст). Кэши ограничены ~256 записями: при переполнении сбрасываем.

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

-- wrapText пересобирает строки только при смене входа: напечатанный текст
-- статичен большую часть кадров (между тиками печати и после неё)
local wrapKey, wrapLines = nil, nil

-- Имя спикера в верхнем регистре — кэш по исходной строке
local nameUpperSrc, nameUpper = nil, nil

-- Матрица повёрнутой подложки выбора — пересобираем только при смене
-- размера панели, а не каждый кадр её Paint
local choiceMatW, choiceMatH, choiceMat = nil, nil, nil

-- ---------- стиль (константы оригинала) ----------

local chatboxMat = Material("materials/ui/chatbox.png")
local chatboxNarrateMat = Material("materials/ui/chatbox_narrate.png")

local DialogColor = Color(64, 38, 49, 255)
local colPink = Color(238, 19, 122)
local colCream = Color(224, 209, 177)
local colCreamDark = Color(215, 195, 151)

local function SS(v) return ScreenScale(v) end

local TextX, TextY = SS(70), SS(25)
local PadTextR = SS(30)	-- правый внутренний отступ текста диалога
local NameTextX, NameTextY = SS(75), SS(20)
local BGOffX, BGOffY = SS(60), SS(10)
local BGW, BGH = SS(500), SS(90)
local CatW, CatH = SS(150), SS(170)
local CatCamOffset = Vector(-35, 60, 0):GetNormal() * 70

-- Свои имена шрифтов: оригинальные JazzDialog* зависят от внешних
-- аддонов/руспатча, а катсценовый UI обязан быть самодостаточным.
local function dialogFont(name, font, size)
	JazzReb.CreateFontOnce(name, {
		font = font,
		extended = true,
		size = size,
		weight = 500,
		antialias = true,
	})
end

dialogFont("JazzReb_CSDialogNameFont", "Toyz", SS(15))
dialogFont("JazzReb_CSDialogFont", "Underdog", SS(12))
dialogFont("JazzReb_CSDialogFontHint", "Underdog", SS(10))

-- per-model оффсеты камеры вырезки (из оригинала)
local CamOffsets = {
	["models/krio/jazzcat1.mdl"] = {pos = Vector(0, 0, 12), offset = Vector(-36, -60, 0):GetNormal() * 70},
	["models/andy/bartender/cat_bartender.mdl"] = {pos = Vector(0, 15, 0), offset = Vector(-60, 0, -36):GetNormal() * 90},
	["models/andy/pianist/cat_pianist.mdl"] = {pos = Vector(0, 15, 0), offset = Vector(-60, 0, -36):GetNormal() * 90},
	["models/andy/cellist/cat_cellist.mdl"] = {pos = Vector(0, 15, 0), offset = Vector(-60, 0, -36):GetNormal() * 90},
	["models/andy/singer/cat_singer.mdl"] = {pos = Vector(0, 15, 0), offset = Vector(-60, 0, -36):GetNormal() * 90},
	["models/andy/basecat/cat_all.mdl"] = {pos = Vector(0, 15, 0), offset = Vector(-60, 0, -36):GetNormal() * 90},
}

-- ---------- звуки печати (профили оригинала) ----------

local catSounds = {
	Sound("jazztronauts/cats/cat_talk01.wav"),
	Sound("jazztronauts/cats/cat_talk02.wav"),
	Sound("jazztronauts/cats/cat_talk03.wav"),
	Sound("jazztronauts/cats/cat_talk04.wav"),
}
local keyboardSounds = {
	Sound("ambient/machines/keyboard1_clicks.wav"),
	Sound("ambient/machines/keyboard2_clicks.wav"),
	Sound("ambient/machines/keyboard3_clicks.wav"),
	Sound("ambient/machines/keyboard4_clicks.wav"),
	Sound("ambient/machines/keyboard5_clicks.wav"),
	Sound("ambient/machines/keyboard6_clicks.wav"),
}

-- дефолтные голоса по модели актёра: питч/громкость/задержка — как в оригинале
local VoiceByModel = {
	["models/andy/bartender/cat_bartender.mdl"] = { pitch = 120, vol = 0.5, delay = 0.05, snds = catSounds },
	["models/andy/cellist/cat_cellist.mdl"]     = { pitch = 50,  vol = 0.5, delay = 0.1,  snds = catSounds },
	["models/andy/pianist/cat_pianist.mdl"]     = { pitch = 100, vol = 0.5, delay = 0.05, snds = catSounds },
	["models/andy/singer/cat_singer.mdl"]       = { pitch = 200, vol = 1.0, delay = 0.2,  snds = keyboardSounds },
}
local narratorVoice = { pitch = 100, vol = 1.0, delay = 0.2, snds = keyboardSounds }

function UI.VoiceForModel(mdl)
	return VoiceByModel[mdl] or narratorVoice
end

local silentChars = {}
for _, ch in ipairs(string.Explode("", " .?!,:;\"'><()\n")) do
	silentChars[ch] = true
end

local nextPlay = 0
local function playTypeSound(voice)
	if not voice then return end
	if RealTime() < nextPlay then return end
	Entity(0):EmitSound(table.Random(voice.snds), 0, voice.pitch + math.random(-5, 5), voice.vol)
	nextPlay = RealTime() + voice.delay
end

-- ---------- состояние ----------

UI.line = nil
UI.choice = nil
UI.speakerName = nil
UI.speakerEnt = nil   -- энтити спикера для портрета
UI.openT = 0          -- анимация открытия 0..1

-- ---------- печать ----------

function UI.StartLine(compiled, speakername, speakerent, onfire, oncontinue, voice)
	UI.line = {
		chars = compiled.chars,
		events = compiled.events,
		rate = compiled.rate or 1,
		pos = 0,
		acc = 0,
		evidx = 1,
		pausethen = 0,
		done = false,
		skip = false,
		onfire = onfire,
		oncontinue = oncontinue,
		voice = voice,
	}
	UI.speakerName = speakername
	UI.speakerEnt = speakerent
end

function UI.ClearLine()
	UI.line = nil
	UI.speakerName = nil
	UI.speakerEnt = nil
end

local function fireRemaining(line)
	while line.evidx <= #line.events do
		local ev = line.events[line.evidx]
		line.evidx = line.evidx + 1
		if ev.type ~= "pause" then line.onfire(ev) end
	end
end

local function tickLine()
	local line = UI.line
	if not line or line.done then return end

	local now = CurTime()
	if now < line.pausethen and not line.skip then return end

	line.acc = line.acc + FrameTime() * 60 * line.rate
	if line.skip then line.acc = math.huge end

	local len = utf8.len(line.chars)
	while line.acc >= 1 do
		if line.pos >= len then break end
		local nextpos = line.pos + 1

		while line.evidx <= #line.events and line.events[line.evidx].at <= nextpos do
			local ev = line.events[line.evidx]
			line.evidx = line.evidx + 1
			if ev.type == "pause" then
				if not line.skip then
					line.pausethen = CurTime() + ev.dur / line.rate
				end
			else
				line.onfire(ev)
			end
		end
		if CurTime() < line.pausethen and not line.skip then break end

		line.pos = nextpos
		line.acc = line.acc - 1

		-- звук печати: на символ, кроме тихих (пробелы/знаки)
		if not line.skip then
			local b1 = utf8.offset(line.chars, nextpos)
			local b2 = utf8.offset(line.chars, nextpos + 1)
			local ch = b1 and string.sub(line.chars, b1, (b2 or (string.len(line.chars) + 1)) - 1) or ""
			if ch ~= "" and not silentChars[ch] then
				playTypeSound(line.voice)
			end
		end
	end

	if line.pos >= len and not (CurTime() < line.pausethen and not line.skip) then
		fireRemaining(line)
		line.done = true
	end
end

local function printedText(line)
	if line.pos <= 0 then return "" end
	local bpos = utf8.offset(line.chars, line.pos + 1)
	if bpos then
		return string.sub(line.chars, 1, bpos - 1)
	end
	return line.chars
end

-- ---------- выбор ----------
-- Точная копия оригинала: vgui-панель в левом верхнем углу,
-- кремовая коробка на повёрнутой розовой подложке, текстовые
-- кнопки списком, ховер — инверсия розовый/кремовый.

function UI.ShowChoice(options, onchoose)
	UI.HideChoice()

	local frame = vgui.Create("DFrame")
	frame:MakePopup()
	frame:SetSizable(false)
	frame:ShowCloseButton(false)
	frame:SetTitle("")
	frame:SetPos(SS(20), SS(20))
	frame:SetSize(SS(400), SS(300))
	frame:NoClipping(true)
	frame:DockPadding(0, SS(20), 0, SS(20))
	frame.Paint = function(self, w, h)
		-- повёрнутая розовая подложка, сдвинутая чуть влево;
		-- матрица пересобирается только при смене размера панели
		if w ~= choiceMatW or h ~= choiceMatH then
			choiceMatW, choiceMatH = w, h
			choiceMat = Matrix()
			choiceMat:Translate(Vector(w / 2, h / 2, 0))
			choiceMat:Rotate(Angle(0, -2, 0))
			choiceMat:Translate(Vector(-w / 2, -h / 2, 0))
			choiceMat:Translate(Vector(SS(-5), 0, 0))
		end
		cam.PushModelMatrix(choiceMat)
			draw.RoundedBox(SS(19), 0, 0, w, h, colPink)
		cam.PopModelMatrix()
		-- кремовая коробка поверх, без поворота
		draw.RoundedBox(SS(10), 0, 0, w, h, colCream)
	end

	for i, opt in ipairs(options) do
		local btn = vgui.Create("DButton", frame)
		btn:SetFont("JazzReb_CSDialogFont")
		btn:SetText(opt.text)
		btn:SetTextColor(DialogColor)
		btn:SizeToContents()
		btn:SizeToContentsY(SS(5))
		btn:Dock(TOP)
		btn:DockMargin(SS(5), 0, SS(5), SS(8))
		btn.Paint = function(self, w, h)
			if self.Hovered then
				local thick = SS(1)
				surface.SetDrawColor(colPink)
				surface.DrawRect(0, 0, w, h)
				surface.SetDrawColor(colCreamDark)
				surface.DrawRect(thick, thick, w - thick * 2, h - thick * 2)
			end
		end
		btn.DoClick = function()
			UI.HideChoice()
			onchoose(i)
		end
	end

	frame:InvalidateLayout(true)
	frame:SizeToChildren(true, true)

	UI.choice = { options = options, onchoose = onchoose, frame = frame }
	gui.EnableScreenClicker(true)
end

function UI.HideChoice()
	if UI.choice and IsValid(UI.choice.frame) then
		UI.choice.frame:Remove()
	end
	UI.choice = nil
	gui.EnableScreenClicker(false)
end

-- ---------- ввод ----------
-- Два канала: PlayerButtonDown (IN-кнопки, бинды) + поллинг
-- input.IsMouseDown/IsKeyDown как фолбэк (прочие клавиши).
-- Дедупликация через wasdown: хук выставляет состояние, поллинг
-- повторно не срабатывает, пока кнопка реально зажата.

local wasdown = false

local function advanceLine()
	if not UI.line then return end
	if not UI.line.done then
		UI.line.skip = true
	else
		local cb = UI.line.oncontinue
		UI.ClearLine()
		if cb then cb() end
	end
end

-- выбор только через vgui-кнопки панели — клики мимо ничего не делают,
-- как в оригинале

-- диагностика ввода: по умолчанию выключена, включается jazz_reb_cs_input_debug 1.
_G.JazzRebCSINPUT = _G.JazzRebCSINPUT or { events = {} }
local inputdebug = CreateClientConVar("jazz_reb_cs_input_debug", "0", true, false)
local function ilog(msg)
	if not inputdebug:GetBool() then return end
	local ev = _G.JazzRebCSINPUT.events
	ev[#ev + 1] = string.format("%.2f %s", CurTime(), msg)
	if #ev > 200 then table.remove(ev, 1) end
end

-- Внимание: PlayerButtonDown передаёт BUTTON_CODE (MOUSE_LEFT=107,
-- KEY_SPACE=65...), а НЕ IN-флаги. Сравнивать с IN_ATTACK нельзя —
-- это была причина мёртвого ввода вживую при рабочих автотестах.
local function isAdvanceButton(button)
	return button == MOUSE_LEFT
		or button == MOUSE_RIGHT
		or button == KEY_SPACE
		or button == KEY_ENTER
		or button == KEY_E
end

hook.Add("PlayerButtonDown", "JazzReb_CS_UIInput", function(ply, button)
	if ply ~= LocalPlayer() then return end
	ilog("PBD button=" .. tostring(button) .. " line=" .. tostring(UI.line ~= nil) .. " choice=" .. tostring(UI.choice ~= nil))
	if not UI.line and not UI.choice then return end
	if not isAdvanceButton(button) then return end

	wasdown = true -- поллинг-фолбэк не должен сработать повторно

	if UI.choice then return end

	advanceLine()
end)

local function pollAdvance()
	return input.IsMouseDown(MOUSE_LEFT)
		or input.IsMouseDown(MOUSE_RIGHT)
		or input.IsKeyDown(KEY_SPACE)
		or input.IsKeyDown(KEY_ENTER)
		or input.IsKeyDown(KEY_E)
end

-- сырой пробник ввода удалён после расследования; включённая cvar'ом
-- диагностика выше оставлена только для событий диалогового UI.
JazzReb.Sched.Think("JazzReb_CS_UIThink", function()
	tickLine()

	if UI.line or UI.choice then
		local down = pollAdvance()
		if down and not wasdown and not UI.choice then
			ilog("poll fire line=" .. tostring(UI.line ~= nil))
			advanceLine()
		end
		wasdown = down
	end

	-- анимация открытия коробки: коробка — только под строку,
	-- выбор живёт в собственной плашке и коробку не держит
	local target = UI.line and 1 or 0
	local speed = 6
	if UI.openT < target then
		UI.openT = math.min(target, UI.openT + FrameTime() * speed)
	elseif UI.openT > target then
		UI.openT = math.max(target, UI.openT - FrameTime() * speed)
	end
end)

-- ---------- портрет спикера (3D-вырезка) ----------

-- Scratch-векторы вырезки: позиция камеры и направление собираются
-- в них SetUnpacked'ом — без промежуточных векторов на каждый кадр
local cutHead, cutPos, cutDir = Vector(), Vector(), Vector()

local function renderEntityCutIn(ent, x, y, w, h)
	if not IsValid(ent) then return end

	local headpos = ent:GetPos()
	local entangs = ent:GetAngles()
	local rgt, fwd = entangs:Right(), entangs:Forward()

	local bone = ent:LookupBone("ValveBiped.Bip01_Neck1")
		or ent:LookupBone("ValveBiped.Bip01_Head1")
		or ent:LookupBone("Head")
		or ent:LookupBone("rig_cat:j_head")

	if bone then
		local bp = ent:GetBonePosition(bone)
		if bp and bp ~= headpos then headpos = bp end
	end

	local posang = CamOffsets[ent:GetModel()]
	local ox, oy, oz
	if posang then
		local up = entangs:Up()
		cutHead:SetUnpacked(
			headpos.x + rgt.x * posang.pos.x + fwd.x * posang.pos.y + up.x * posang.pos.z,
			headpos.y + rgt.y * posang.pos.x + fwd.y * posang.pos.y + up.y * posang.pos.z,
			headpos.z + rgt.z * posang.pos.x + fwd.z * posang.pos.y + up.z * posang.pos.z)
		ox = rgt.x * posang.offset.x + fwd.x * posang.offset.y + up.x * posang.offset.z
		oy = rgt.y * posang.offset.x + fwd.y * posang.offset.y + up.y * posang.offset.z
		oz = rgt.z * posang.offset.x + fwd.z * posang.offset.y + up.z * posang.offset.z
	else
		cutHead:Set(headpos)
		ox = rgt.x * CatCamOffset.x + fwd.x * CatCamOffset.y
		oy = rgt.y * CatCamOffset.x + fwd.y * CatCamOffset.y
		oz = rgt.z * CatCamOffset.x + fwd.z * CatCamOffset.y
	end

	cutPos:SetUnpacked(cutHead.x + ox, cutHead.y + oy, cutHead.z + oz)
	cutDir:SetUnpacked(-ox, -oy, -oz)	-- (headpos - pos) = -offset

	cam.Start3D(cutPos, cutDir:Angle(), 25, x, y, w, h)
		render.SetColorModulation(1, 1, 1)
		ent:DrawModel()
	cam.End3D()
end

-- ---------- рендер ----------

local function wrapText(text, font, maxw)
	-- Вход статичен большую часть кадров — отдаём кэшированные строки
	-- без повторного Explode/мерджа/замеров.
	local key = font .. "|" .. maxw .. "|" .. text
	if wrapKey == key then return wrapLines end
	wrapKey = key
	local words = string.Explode(" ", text)
	local linesout = {}
	local cur = ""
	for _, w in ipairs(words) do
		local trial = cur == "" and w or (cur .. " " .. w)
		if TextSize(font, trial) <= maxw then
			cur = trial
		else
			if cur ~= "" then linesout[#linesout + 1] = cur end
			cur = w
		end
	end
	if cur ~= "" then linesout[#linesout + 1] = cur end
	if #linesout == 0 then linesout[1] = "" end
	wrapLines = linesout
	return linesout
end

hook.Add("HUDPaint", "JazzReb_CS_UIPaint", function()
	local sw, sh = ScrW(), ScrH()

	-- коробка диалога — только когда есть строка
	if UI.openT > 0 and UI.line then
		local open = math.sqrt(math.sin(UI.openT * math.pi / 2))

		local w = BGW * open
		local h = BGH * open
		local x = sw / 2 + BGOffX
		local y = sh - h / 2 - BGOffY

	-- коробка
	local mat = IsValid(UI.speakerEnt) and chatboxMat or chatboxNarrateMat
	surface.SetMaterial(mat)
	surface.SetDrawColor(255, 255, 255, 255 * open)
	surface.DrawTexturedRectUV(x - w / 2, y - h / 2, w, h, 0, 0, 1, 1)

	-- имя спикера
	if UI.speakerName and UI.speakerName ~= "" then
		if UI.speakerName ~= nameUpperSrc then
			nameUpperSrc = UI.speakerName
			nameUpper = string.upper(UI.speakerName)
		end
		surface.SetTextColor(DialogColor.r, DialogColor.g, DialogColor.b, 255 * open)
		surface.SetFont("JazzReb_CSDialogNameFont")
		local _, nameH = TextSize("JazzReb_CSDialogNameFont", nameUpper)
		surface.SetTextPos(x - w / 2 + NameTextX, y - h / 2 + NameTextY - nameH)
		surface.DrawText(nameUpper)
	end

	-- текст
	surface.SetFont("JazzReb_CSDialogFont")
	local _, lineh = TextSize("JazzReb_CSDialogFont", "a")
	local linesout = wrapText(printedText(UI.line), "JazzReb_CSDialogFont", w - TextX - PadTextR)
	for i, ln in ipairs(linesout) do
		surface.SetTextColor(DialogColor.r, DialogColor.g, DialogColor.b, 255 * open)
		surface.SetTextPos(x - w / 2 + TextX, y - h / 2 + TextY + lineh * (i - 1))
		surface.DrawText(ln)
	end

	-- continue hint
	if UI.line.done then
		surface.SetFont("JazzReb_CSDialogFontHint")
		local contstr = "Click to continue..."
		local tw, th = TextSize("JazzReb_CSDialogFontHint", contstr)
		surface.SetTextColor(38, 38, 38, 255 * open)
		surface.SetTextPos(x + w / 2 - tw, y + h / 2 - th)
		surface.DrawText(contstr)
	end

	-- портрет спикера слева внизу
	if IsValid(UI.speakerEnt) then
		renderEntityCutIn(UI.speakerEnt, 0, sh - CatH * math.EaseInOut(UI.openT, 0, 1), CatW, CatH)
	end
	end

end)

function UI.IsBusy()
	return UI.line ~= nil or UI.choice ~= nil
end

function UI.Reset()
	UI.ClearLine()
	if UI.choice then UI.HideChoice() end
end
