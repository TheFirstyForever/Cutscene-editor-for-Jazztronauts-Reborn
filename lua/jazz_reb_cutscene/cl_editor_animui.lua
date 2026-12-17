-- =============================================
-- [Cutscene] Редактор анимаций — keyframe editor (client, dev)
-- =============================================
-- Отдельное окно покадровой анимации anim-клипа, Blender-style action
-- editor: ключи на локальной шкале блока (0..dur), ромбики по каналам
-- (трансформ + кости), scrubbing ведёт общий playhead редактора, так
-- что 3D-превью обновляется живьём. Позинг — существующий воркфлоу
-- скелета (B + клик по суставу + G/R/S), I ставит ключ на playhead.
-- Только отрисовка и ввод; data-логика в cl_editor.lua.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}

JazzReb.Cutscene.RNDX = JazzReb.Cutscene.RNDX or include("jazz_reb_cutscene/rndx_vendor.lua")

local CS = JazzReb.Cutscene
if not CS.EditorStyle then include("jazz_reb_cutscene/cl_editor_style.lua") end
local Style = CS.EditorStyle
local ED = CS.Editor
if not ED or not Style then return end

local C = Style.C
local FONT = Style.Font or "DermaDefault"
local FONT_BOLD = Style.FontBold or "DermaDefaultBold"
local FONT_SMALL = Style.FontSmall or "DermaDefault"

local function refreshEditorStyle()
	if not CS.EditorStyle then return end
	Style = CS.EditorStyle
	C = Style.C
	FONT = Style.Font or "DermaDefault"
	FONT_BOLD = Style.FontBold or "DermaDefaultBold"
	FONT_SMALL = Style.FontSmall or "DermaDefault"
end

-- укорочение подписи под ширину (копия привата из cl_editor_ui)
local function fitTextAED(s, maxw, font)
	if maxw < 14 then return "" end
	surface.SetFont(font or FONT_SMALL)
	local tw = surface.GetTextSize(s)
	if not tw or tw <= maxw then return s end
	local len = utf8.len(s) or #s
	local keep = math.max(1, math.floor(len * maxw / math.max(tw, 1)) - 1)
	return utf8.sub(s, 1, keep) .. "…"
end

local HEAD_H = 28
local TRANS_H = 32
local RULER_H = 22
local STATUS_H = 18
local EDGE_W = 7
local CHAN_W = 168
local ROW_H = 20
local KEY_SNAP = 0.1

-- ---------- состояние/резолв ----------
-- ссылки на клип/дорожку по id, а не по объекту: undo заменяет таблицы,
-- протухшая ссылка редактировала бы мусор.

local function aedClip()
	local aed = ED.aed
	if not aed then return nil, nil end
	local c, _, tr = ED.FindClip(aed.track, aed.clip)
	if not c or c.type ~= "anim" then return nil, nil end
	return c, tr
end

local function aedActor(tr)
	if not tr or not tr.actor then return nil end
	return ED.actors[tr.actor]
end

-- локальное время клипа от общего playhead
local function clipLocalTime(c)
	return math.Clamp((ED.playhead or 0) - (c.start or 0), 0, math.max(c.dur or 0, 0))
end

-- union костей всех ключей клипа, по алфавиту — строки dope sheet
local function keyBoneRows(c)
	local set = {}
	for _, k in ipairs(c.keys or {}) do
		for bone in pairs(k.bones or {}) do set[bone] = true end
	end
	local out = {}
	for bone in pairs(set) do out[#out + 1] = bone end
	table.sort(out)
	return out
end

-- ---------- выделение ключей ----------
-- selkeys — сет времён всей выборки, selkey — активный ключ. Именно времена,
-- а не ссылки/индексы: undo пересобирает tracks глубокой копией, а массив
-- ключей пересортировывается во время drag'а. Уникальность времён в eps 0.06
-- уже поддерживается data-слоем ключей.
local KEY_EPS = 0.06

local function keyTimeEq(a, b)
	return a ~= nil and b ~= nil and math.abs(a - b) <= KEY_EPS
end

local function selectedTimeFor(t)
	local set = ED.aed and ED.aed.selkeys or nil
	if not set then return nil end
	for st in pairs(set) do
		if keyTimeEq(st, t) then return st end
	end
	return nil
end

local function keySelected(t)
	if selectedTimeFor(t) then return true end
	local set = ED.aed and ED.aed.selkeys or nil
	if set and next(set) then return false end
	return keyTimeEq(t, ED.aed and ED.aed.selkey)
end

local function setSingleKeySelection(t)
	ED.aed.selkey = t
	ED.aed.selkeys = t and { [t] = true } or {}
end

local function toggleKeySelection(t)
	ED.aed.selkeys = ED.aed.selkeys or {}
	local found = selectedTimeFor(t)
	if found then
		ED.aed.selkeys[found] = nil
		if keyTimeEq(ED.aed.selkey, t) then ED.aed.selkey = next(ED.aed.selkeys) end
	else
		ED.aed.selkeys[t] = true
		ED.aed.selkey = t
	end
end

-- массив живых ключей текущей выборки; fallback на активный — как SelActors/SelBones
function ED.AnimSelKeys(c)
	local out = {}
	if not c or not c.keys then return out end
	for _, k in ipairs(c.keys) do
		if selectedTimeFor(k.time) then out[#out + 1] = k end
	end
	if #out == 0 and ED.aed and ED.aed.selkey then
		for _, k in ipairs(c.keys) do
			if keyTimeEq(k.time, ED.aed.selkey) then out[#out + 1] = k break end
		end
	end
	return out
end

function ED.OpenAnimEditor(trackid, clipid)
	local c, _, tr = ED.FindClip(trackid, clipid)
	if not c or c.type ~= "anim" then print("[AnimEditor] это работает только для клипов анимации") return false end
	ED.aed = ED.aed or {}
	ED.aed.track = trackid
	ED.aed.clip = clipid
	ED.aed.selkey = nil
	ED.aed.selkeys = {}
	ED.aed.boxarmed = false
	if ED.aed.loop == nil then ED.aed.loop = true end
	-- актёр дорожки становится выбранным: позинг костей и трансформ
	-- работают по нему без лишнего клика в мир
	if tr and tr.actor and ED.actors[tr.actor] then
		ED.selected = tr.actor
	end
	-- скелет обязан быть виден, иначе не по чему кликать: включаем
	-- bone-режим сами и запоминаем, что это наша автоматика, чтобы
	-- при закрытии вернуть как было, если пользователь не трогал B
	if not ED.boneedit then
		ED.boneedit = true
		ED.aed.autobone = true
	else
		ED.aed.autobone = false
	end
	-- rotation-first: трансляция кости рвёт кожу неисправимо (shear),
	-- профессиональная поза — это вращения. Гизмо дефолтит на кольца.
	ED.gizmode = "rotate"
	ED.BuildAnimEditor()
	if ED.RefreshPanel then ED.RefreshPanel() end
	print("[AnimEditor] скелет виден: клик по суставу — кость, кольца/стрелки — поза, Alt+вращение — по цепочке, Alt+B — все кости, I — ключ, Ctrl+C/V — копипаст")
	return true
end

function ED.CloseAnimEditor()
	if IsValid(ED.aedpanel) then ED.aedpanel:Remove() end
	ED.aedpanel = nil
	if ED.aed then
		if ED.aed.autobone then
			ED.boneedit = false
			ED.selectedBone = nil
		end
		ED.aed.autobone = nil
		ED.aed.track = nil
		ED.aed.clip = nil
		ED.aed.selkey = nil
		ED.aed.selkeys = {}
		ED.aed.boxarmed = false
	end
end

function ED.AnimEditorOpen()
	return ED.aed and ED.aed.track ~= nil and IsValid(ED.aedpanel)
end

function ED.AnimEditorMouseOver()
	if not ED.AnimEditorOpen() then return false end
	local px, py = ED.aedpanel:LocalToScreen(0, 0)
	local mx, my = input.GetCursorPos()
	return mx >= px and mx < px + ED.aedpanel:GetWide()
		and my >= py and my < py + ED.aedpanel:GetTall()
end

function ED.AnimEditorToggleBoxSelect()
	if not ED.AnimEditorOpen() then return false end
	ED.aed.boxarmed = not ED.aed.boxarmed
	print("[AnimEditor] box-select: " .. (ED.aed.boxarmed and "вкл — тяни рамку" or "выкл"))
	return true
end

-- ---------- постановка/удаление ключей ----------

function ED.AnimEditorInsertKey()
	local c, tr = aedClip()
	if not c then return false end
	local a = aedActor(tr)
	if not a or not IsValid(a.ent) then print("[AnimEditor] нет актёра дорожки") return false end
	local lt = clipLocalTime(c)
	ED.UndoPush("insert_key", "постановка ключа")
	ED.AnimClipSetKey(c, a, lt)
	setSingleKeySelection(lt)
	if ED.RefreshPanel then ED.RefreshPanel() end
	print(string.format("[AnimEditor] ключ на %.2fs локального времени", lt))
	return true
end

function ED.AnimEditorDeleteKey()
	local c = aedClip()
	if not c then return false end
	local sel = ED.AnimSelKeys(c)
	if #sel == 0 then return false end
	ED.UndoPush("delete_keys", "удаление ключей (" .. #sel .. ")")
	local removed = 0
	for _, k in ipairs(sel) do
		if ED.AnimClipDeleteKey(c, k.time) then removed = removed + 1 end
	end
	if removed > 0 then
		print(string.format("[AnimEditor] удалено ключей: %d", removed))
		ED.aed.selkey = nil
		ED.aed.selkeys = {}
		if ED.RefreshPanel then ED.RefreshPanel() end
		return true
	end
	return false
end

-- anatomy lock per-keyframe: freeform-ключ — осознанное исключение из
-- анатомической защиты (мультяшные вывороты, нестандартные риги). Флаг
-- живёт на ключе, копируется с копипастом, потребляется солвером и
-- валидацией: в окрестности freeform-ключа клампы молчат.
function ED.AnimEditorToggleFreeform()
	local c = aedClip()
	if not c then return false end
	local sel = ED.AnimSelKeys(c)
	if #sel == 0 then print("[AnimEditor] выбери ключ для freeform-toggle") return false end
	ED.UndoPush("freeform_keys", "freeform ключей (" .. #sel .. ")")
	local on = 0
	for _, k in ipairs(sel) do
		k.freeform = not k.freeform or nil
		if k.freeform then on = on + 1 end
	end
	if ED.RefreshPanel then ED.RefreshPanel() end
	print(string.format("[AnimEditor] freeform: %d вкл / %d выкл — анатомическая защита у этих ключей %s",
		on, #sel - on, on > 0 and "ОТКЛЮЧЕНА" or "включена"))
	return true
end

-- ---------- копипаст ключей (Blender Ctrl+C/V) ----------
-- Vector/Angle ссылочные — без ручной глубокой копии вставленные ключи
-- делили бы объекты с оригиналами, и поза редактировалась бы в двух местах.
local function copyKeyData(k)
	local out = { time = k.time, freeform = k.freeform }
	if k.pos then out.pos = Vector(k.pos.x, k.pos.y, k.pos.z) end
	if k.ang then out.ang = Angle(k.ang.p, k.ang.y, k.ang.r) end
	if k.bones then
		out.bones = {}
		for bn, e in pairs(k.bones) do
			local ne = {}
			if e.p then ne.p = Vector(e.p.x, e.p.y, e.p.z) end
			if e.a then ne.a = Angle(e.a.p, e.a.y, e.a.r) end
			if e.s then ne.s = Vector(e.s.x, e.s.y, e.s.z) end
			if e.j ~= nil then ne.j = e.j end
			out.bones[bn] = ne
		end
	end
	return out
end

-- копирует выделенные ключи; пустая выборка — ключ под playhead, чтобы
-- типовой цикл «скопировал позу руки → перешёл дальше → вставил» не
-- требовал лишнего клика по ромбику. Отсчёт времён от самого раннего.
function ED.AnimEditorCopyKeys()
	local c = aedClip()
	if not c or not c.keys then return false end
	local sel = ED.AnimSelKeys(c)
	if #sel == 0 then
		local k = ED.AnimKeyAt(c, clipLocalTime(c))
		if k then sel = { k } end
	end
	if #sel == 0 then print("[AnimEditor] нечего копировать — нет ключей под playhead/в выборке") return false end
	table.sort(sel, function(x, y) return x.time < y.time end)
	local t0 = sel[1].time
	ED.aed.clipboard = {}
	for _, k in ipairs(sel) do
		local ck = copyKeyData(k)
		ck.reloff = k.time - t0
		ED.aed.clipboard[#ED.aed.clipboard + 1] = ck
	end
	print(string.format("[AnimEditor] скопировано ключей: %d", #ED.aed.clipboard))
	return true
end

-- вставка: самый ранний скопированный ключ встаёт на playhead, остальные
-- сохраняют взаимные интервалы (блендерский Frame Offset на текущий кадр).
-- Ключи под местом вставки перезаписываются — merge, как в блендере.
function ED.AnimEditorPasteKeys()
	local c = aedClip()
	local cb = ED.aed and ED.aed.clipboard
	if not c then return false end
	if not cb or #cb == 0 then print("[AnimEditor] буфер пуст — сначала Ctrl+C") return false end
	local lt = clipLocalTime(c)
	local dur = math.max(c.dur or 0, 0)
	-- если вся пачка не влезает справа, сдвигаем точку вставки влево:
	-- clamp каждого ключа по отдельности схлопывал бы их в один ключ на dur
	local maxrel = 0
	for _, ck in ipairs(cb) do maxrel = math.max(maxrel, ck.reloff or 0) end
	if maxrel > dur then
		print(string.format("[AnimEditor] буфер (%.2fs) длиннее клипа (%.2fs) — вставка отменена", maxrel, dur))
		return false
	end
	lt = math.Clamp(lt, 0, math.max(0, dur - maxrel))
	ED.UndoPush("paste_keys", "вставка ключей (" .. #cb .. ")")
	c.keys = c.keys or {}
	ED.aed.selkeys = {}
	local pasted = 0
	for _, ck in ipairs(cb) do
		local nt = math.Clamp(lt + (ck.reloff or 0), 0, dur)
		local k = ED.AnimKeyAt(c, nt)
		if not k then
			k = { time = nt }
			c.keys[#c.keys + 1] = k
		end
		k.time = nt
		k.pos = ck.pos and Vector(ck.pos.x, ck.pos.y, ck.pos.z) or nil
		k.ang = ck.ang and Angle(ck.ang.p, ck.ang.y, ck.ang.r) or nil
		k.freeform = ck.freeform
		if ck.bones then
			k.bones = {}
			for bn, e in pairs(ck.bones) do
				local ne = {}
				if e.p then ne.p = Vector(e.p.x, e.p.y, e.p.z) end
				if e.a then ne.a = Angle(e.a.p, e.a.y, e.a.r) end
				if e.s then ne.s = Vector(e.s.x, e.s.y, e.s.z) end
				if e.j ~= nil then ne.j = e.j end
				k.bones[bn] = ne
			end
		else
			k.bones = nil
		end
		ED.aed.selkeys[nt] = true
		ED.aed.selkey = nt
		pasted = pasted + 1
	end
	table.sort(c.keys, function(x, y) return x.time < y.time end)
	if ED.RefreshPanel then ED.RefreshPanel() end
	print(string.format("[AnimEditor] вставлено ключей: %d на %.2fs", pasted, lt))
	return true
end

-- прыжок playhead к соседнему ключу (dir=-1/1)
local function jumpToKey(c, dir)
	if not c.keys or #c.keys == 0 then return end
	local lt = clipLocalTime(c)
	local best
	for _, k in ipairs(c.keys) do
		if dir > 0 and k.time > lt + 0.001 and (not best or k.time < best) then best = k.time end
		if dir < 0 and k.time < lt - 0.001 and (not best or k.time > best) then best = k.time end
	end
	if best then ED.ScrubTo((c.start or 0) + best) end
end

-- ---------- построение окна ----------

function ED.BuildAnimEditor()
	if IsValid(ED.aedpanel) then ED.aedpanel:Remove() end
	local c0, tr0 = aedClip()
	if not c0 then return end
	refreshEditorStyle()

	local sw, sh = ScrW(), ScrH()
	local minw, minh = math.min(620, sw), math.min(260, sh)
	local W = math.Clamp(math.min(980, sw - 80), minw, sw)
	local H = math.Clamp(math.min(360, sh - 320), minh, sh)
	local sz = ED.aedpanelsize
	if type(sz) == "table" and tonumber(sz.w) and tonumber(sz.h) then
		W = math.Clamp(tonumber(sz.w), minw, sw)
		H = math.Clamp(tonumber(sz.h), minh, sh)
	end
	ED.aedpanelsize = ED.aedpanelsize or {}
	ED.aedpanelsize.w = W
	ED.aedpanelsize.h = H

	local win = vgui.Create("EditablePanel")
	win.JazzRebEditorTag = true
	win:SetSize(W, H)
	-- появление над таймлайном по центру; дальше пользователь таскает
	-- за заголовок, позиция хранится между перестройками
	local px = ED.aedpanelpos and ED.aedpanelpos.x or math.floor((sw - W) / 2)
	local py = ED.aedpanelpos and ED.aedpanelpos.y or math.max(30, sh - 252 - H - 16)
	-- позиция персистит, поэтому без клампа окно можно было навсегда увести за экран
	px = math.Clamp(px, 0, math.max(0, sw - 80))
	py = math.Clamp(py, 0, math.max(0, sh - 60))
	win:SetPos(px, py)
	win:MakePopup()
	win:SetKeyboardInputEnabled(true)
	win:SetMouseInputEnabled(true)
	ED.aedpanel = win

	-- заголовок-ручка: за него окно таскается
	win.Paint = function(self, w, h)
		Style.PaintWindow(w, h)
		Style.Rect(0, 0, w, HEAD_H, C.panel, 0, Style.RadiusPanel, Style.RadiusPanel, 0, 0)
		surface.SetDrawColor(C.input)
		surface.DrawRect(0, HEAD_H, w, TRANS_H)
		surface.SetDrawColor(C.outlineDark)
		surface.DrawLine(0, HEAD_H - 1, w, HEAD_H - 1)
		surface.SetDrawColor(C.popup)
		surface.DrawLine(0, HEAD_H + TRANS_H - 1, w, HEAD_H + TRANS_H - 1)
		surface.SetDrawColor(C.outlineDark)
		surface.DrawLine(0, h - STATUS_H, w, h - STATUS_H)
		surface.DrawLine(w - EDGE_W, HEAD_H + TRANS_H, w - EDGE_W, h - STATUS_H)
		local c, tr = aedClip()
		local title = "Редактор анимации"
		if c and tr then
			title = string.format("Анимация: %s · %.1f–%.1fs · ключей: %d",
				tostring(tr.actor or "?"), c.start or 0, (c.start or 0) + (c.dur or 0), #(c.keys or {}))
		end
		draw.SimpleText(fitTextAED(title, w - 48, FONT_BOLD), FONT_BOLD, 10, 6, C.text)
		local hint = "I — ключ · B — рамка · Shift+клик — мультивыбор · Delete — удалить · тяни ромбик — сдвиг · ПКМ по заголовку — закрыть"
		if ED.aed and ED.aed.boxarmed then hint = "BOX-SELECT: тяни рамку по ключам · Shift — добавить · Ctrl — убрать · B — выкл" end
		draw.SimpleText(fitTextAED(hint, w - 20), FONT_SMALL, 10, h - STATUS_H + 3, ED.aed and ED.aed.boxarmed and C.keyframeSelected or C.textDim)
	end
	win.PaintOver = function(self, w, h)
		Style.Outline(0, 0, w, h, C.outlinePanel, 1)
		return true
	end

	win.OnMousePressed = function(self, mc)
		local x, y = self:CursorPos()
		if mc == MOUSE_RIGHT and y <= HEAD_H then
			ED.CloseAnimEditor()
			return
		end
		if mc ~= MOUSE_LEFT then return end
		if y <= HEAD_H then
			self.windrag = true
			local sx, sy = self:GetPos()
			local mx, my = input.GetCursorPos()
			self.dragoffx = mx - sx
			self.dragoffy = my - sy
		end
	end
	win.OnMouseReleased = function(self, mc)
		if mc == MOUSE_LEFT then self.windrag = false end
	end

	-- кнопка закрытия
	local close = vgui.Create("DButton", win)
	close:SetSize(20, 20)
	close:SetText("×")
	close:SetFont(FONT_BOLD)
	close:SetTextColor(C.text)
	close.Paint = function(self, ww, hh)
		Style.PaintButton(self, ww, hh, { fill = self.Hovered and C.danger or C.control })
	end
	close.DoClick = function() ED.CloseAnimEditor() end
	win.closebtn = close

	-- ---------- транспортная строка ----------
	local function tbtn(x, y, w, text, fn, active)
		local b = vgui.Create("DButton", win)
		b:SetPos(x, y)
		b:SetSize(w, 22)
		b:SetText(text)
		b.DoClick = fn
		Style.ApplyButton(b, { active = active })
		return b
	end

	local ty = HEAD_H + 5
	tbtn(8, ty, 88, "+ Ключ (I)", function() ED.AnimEditorInsertKey() end)
	tbtn(100, ty, 100, "Удалить ключ", function() ED.AnimEditorDeleteKey() end)
	tbtn(204, ty, 30, "◀", function()
		local c = aedClip()
		if c then jumpToKey(c, -1) end
	end)
	tbtn(238, ty, 30, "▶", function()
		local c = aedClip()
		if c then jumpToKey(c, 1) end
	end)
	tbtn(272, ty, 48, "⏵/⏸", function() ED.TimelinePlay() end, function() return ED.playing end)

	local loopchk = vgui.Create("DCheckBoxLabel", win)
	loopchk:SetPos(330, ty + 3)
	loopchk:SetText("loop")
	loopchk:SetChecked(ED.aed.loop ~= false)
	loopchk.OnChange = function(self, v) ED.aed.loop = v and true or false end
	Style.ApplyCheckBoxLabel(loopchk)
	loopchk:SizeToContents()
	if IsValid(loopchk.Button) then
		loopchk.Button.Paint = function(self, ww, hh)
			Style.Rect(0, 0, ww, hh, self:GetChecked() and C.selected or C.input, Style.RadiusControl)
			Style.Outline(0, 0, ww, hh, self:GetChecked() and C.selected or C.outline, 1)
			if self:GetChecked() then
				surface.SetDrawColor(C.textHi)
				surface.DrawLine(3, math.floor(hh * 0.55), math.floor(ww * 0.42), hh - 4)
				surface.DrawLine(math.floor(ww * 0.42), hh - 4, ww - 3, 3)
			end
		end
	end

	-- ---------- переключатель типа анимации (режим позинга) ----------
	-- Три способа гнуть кости поверх одного клипа «Анимация»:
	--   bone   — простая: драг крутит/двигает выбранную кость напрямую;
	--   ik     — ИК: move-дрэг кости тянет её как ручку, предки сгибаются сами.
	local POSEMODES = {
		{ id = "bone",   title = "Простая" },
		{ id = "ik",     title = "ИК-анимация" },
		{ id = "puppet", title = "Тряпичная" },
	}
	local function poseTitle()
		for _, m in ipairs(POSEMODES) do
			if m.id == ED.posemode then return m.title end
		end
		return tostring(ED.posemode)
	end
	local limBtn -- кнопка лимитов живёт только в тряпичном режиме
	local pmodeBtn = vgui.Create("DButton", win)
	pmodeBtn:SetPos(400, ty)
	pmodeBtn:SetSize(150, 22)
	Style.ApplyButton(pmodeBtn)
	local function pmodeRefresh()
		pmodeBtn:SetText("Тип: " .. poseTitle() .. " ▾")
		if IsValid(limBtn) then limBtn:SetVisible(ED.posemode == "puppet") end
	end
	pmodeRefresh()
	pmodeBtn.DoClick = function()
		local menu = DermaMenu()
		for _, m in ipairs(POSEMODES) do
			menu:AddOption(m.title, function()
				ED.posemode = m.id
				-- тряпичной нужна видимость скелета для разметки маски
				if m.id == "puppet" then ED.boneedit = true end
				pmodeRefresh()
			end)
		end
		Style.ApplyMenu(menu)
		menu:Open()
	end

	-- кружок «?» — справка по режимам позинга: повторный клик закрывает
	local helpBtn = vgui.Create("DButton", win)
	helpBtn:SetPos(556, ty)
	helpBtn:SetSize(22, 22)
	helpBtn:SetText("?")
	Style.ApplyButton(helpBtn)
	local helpPanel
	helpBtn.DoClick = function()
		if IsValid(helpPanel) then helpPanel:Remove() helpPanel = nil return end
		local lines = {
			"Тип анимации — как гнуть кости:",
			"",
			"Простая — тянешь кость, двигается она одна.",
			"ИК-анимация — тянешь конечность за кончик,",
			"  суставы выше сгибаются сами (локоть, плечо).",
			"",
			"Тряпичная — ragdoll-физика на выбранных костях:",
			"  1) shift+клик по скелету размечает маску костей;",
			"  2) обычный ЛКМ по телу рядом со скелетом хватает",
			"     ближайшую кость — выделенное обмякает и",
			"     следует за курсором;",
			"  3) отпустил — поза мгновенно замерзает, ставь ключ.",
			"  Клик вне маски тащит актёра целиком по одной оси.",
			"  Esc/ПКМ посреди хвата не работают — это не баг.",
			"  Alt+B или «Все кости» — маска разом, повтор — снять.",
			"",
			"Лимиты — кнопка «Лимиты: вкл/выкл» рядом:",
			"  вкл — суставы не выгибаются дальше ~55° от покоя;",
			"  выкл — кости гнутся свободно (для щупалец, тряпок).",
		}
		local pw, ph = 340, #lines * 15 + 14
		helpPanel = vgui.Create("EditablePanel", win)
		helpPanel:SetPos(400, ty + 26)
		helpPanel:SetSize(pw, ph)
		helpPanel:SetZPos(100) -- поверх шкал/каналов внутри окна
		helpPanel:SetMouseInputEnabled(true)
		helpPanel.Paint = function(self, w, h)
			Style.Rect(0, 0, w, h, C.panel, Style.RadiusPanel)
			Style.Outline(0, 0, w, h, C.outline, 1)
			for i, ln in ipairs(lines) do
				draw.SimpleText(ln, FONT_SMALL, 8, 7 + (i - 1) * 15, C.text)
			end
		end
		helpPanel.OnMousePressed = function()
			helpPanel:Remove() helpPanel = nil
		end
	end

	-- тумблер режимов лимитов: Анатомия → Провод (лапки-трубки
	-- котов, равномерный сгиб) → Без лимитов. См. «?» выше.
	limBtn = vgui.Create("DButton", win)
	limBtn:SetPos(584, ty)
	limBtn:SetSize(96, 22)
	Style.ApplyButton(limBtn)
	local function limRefresh()
		local p = ED.puppet or {}
		limBtn:SetText(p.nolimits and "Без лимитов" or p.noodle and "Провод" or "Анатомия")
	end
	limRefresh()
	limBtn:SetVisible(ED.posemode == "puppet")
	limBtn.DoClick = function()
		ED.puppet = ED.puppet or {}
		if ED.puppet.nolimits then
			ED.puppet.nolimits, ED.puppet.noodle = false, false
		elseif ED.puppet.noodle then
			ED.puppet.nolimits, ED.puppet.noodle = true, false
		else
			ED.puppet.noodle = true
		end
		limRefresh()
	end

	-- «Все кости» — разметить/снять всю маску выделения разом
	-- (то же, что хоткей Alt+B): для тряпичной маски и мультидрэга
	local allBonesBtn = vgui.Create("DButton", win)
	allBonesBtn:SetPos(686, ty)
	allBonesBtn:SetSize(88, 22)
	Style.ApplyButton(allBonesBtn)
	allBonesBtn:SetText("Все кости")
	allBonesBtn.DoClick = function() ED.SelectAllBones() end

	-- ---------- ruler + строки ----------
	-- общая геометрия шкалы: локальное время lt -> x внутри шкалы
	local function geom(self)
		local w = self:GetWide()
		local x0 = CHAN_W
		local x1 = w - 12
		return x0, x1
	end
	local function ltToX(self, c, lt)
		local x0, x1 = geom(self)
		local dur = math.max(c.dur or 0, 0.001)
		return x0 + (x1 - x0) * math.Clamp(lt / dur, 0, 1)
	end
	local function xToLt(self, c, x)
		local x0, x1 = geom(self)
		local dur = math.max(c.dur or 0, 0.001)
		return math.Clamp((x - x0) / math.max(x1 - x0, 1) * dur, 0, dur)
	end

	local function scaleStep(dur)
		if dur > 40 then return 5 end
		if dur > 20 then return 2 end
		if dur > 8 then return 1 end
		return 0.5
	end

	-- ruler: клик/драг — скраббинг общего playhead внутри диапазона клипа
	local ruler = vgui.Create("DPanel", win)
	ruler:SetPos(EDGE_W, HEAD_H + TRANS_H)
	win.ruler = ruler
	ruler.Paint = function(self, w, h)
		local c = aedClip()
		if not c then return end
		surface.SetDrawColor(C.input)
		surface.DrawRect(0, 0, w, h)
		surface.SetDrawColor(C.popup)
		surface.DrawLine(0, h - 1, w, h - 1)
		surface.DrawLine(CHAN_W, 0, CHAN_W, h)
		local dur = math.max(c.dur or 0, 0.001)
		local lt = clipLocalTime(c)
		draw.SimpleText(string.format("%.2f / %.2f", lt, dur), FONT_SMALL, 8, 4, C.textMuted)
		-- деления: шаг подбирается под длину клипа, чтобы числа не слипались
		local step = scaleStep(dur)
		for t = 0, dur + 0.0001, step do
			local x = ltToX(self, c, t)
			local big = math.abs(t / (step * 2) - math.floor(t / (step * 2) + 0.5)) < 0.001
			surface.SetDrawColor(255, 255, 255, big and 42 or 20)
			surface.DrawLine(x, big and 8 or h - 7, x, h - 2)
			if big then
				local label = string.format("%.1f", t)
				surface.SetFont(FONT_SMALL)
				local tw = surface.GetTextSize(label)
				local tx = x + 3
				if tx + tw > w - 3 then tx = x - tw - 3 end
				draw.SimpleText(label, FONT_SMALL, tx, 3, C.textDim)
			end
		end
		-- маркер playhead на локальном времени
		local px = ltToX(self, c, lt)
		draw.NoTexture()
		surface.SetDrawColor(C.playhead)
		surface.DrawPoly({
			{ x = px - 5, y = 0 }, { x = px + 5, y = 0 }, { x = px, y = 7 },
		})
		surface.DrawRect(math.floor(px) - 1, 0, 2, h)
	end
	ruler.OnMousePressed = function(self, mc)
		if mc ~= MOUSE_LEFT then return end
		local c = aedClip()
		if not c then return end
		local x = self:CursorPos()
		ED.ScrubTo((c.start or 0) + xToLt(self, c, x))
		self.scrubbing = true
	end
	ruler.OnMouseReleased = function(self, mc)
		if mc == MOUSE_LEFT then self.scrubbing = false end
	end

	-- строки каналов: скролл, внутри канва с метками и ромбиками
	local scroll = vgui.Create("DScrollPanel", win)
	scroll:SetPos(EDGE_W, HEAD_H + TRANS_H + RULER_H)
	win.rowscroll = scroll
	local vbar = scroll:GetVBar()
	if IsValid(vbar) then
		vbar:SetWide(8)
		vbar:SetHideButtons(true)
		vbar.Paint = function(self, ww, hh)
			surface.SetDrawColor(C.input)
			surface.DrawRect(0, 0, ww, hh)
		end
		if IsValid(vbar.btnGrip) then
			vbar.btnGrip.Paint = function(self, ww, hh)
				local col = self.Depressed and C.selected or (self.Hovered and C.controlHover or C.control)
				Style.Rect(1, 0, ww - 2, hh, col, Style.RadiusControl)
			end
		end
	end

	local rows = vgui.Create("DPanel", scroll)
	rows:SetMouseInputEnabled(true)
	win.rows = rows

	rows.Paint = function(self, w, h)
		local c = aedClip()
		if not c then return end
		local bones = keyBoneRows(c)
		local lt = clipLocalTime(c)

		surface.SetDrawColor(C.grid)
		surface.DrawRect(CHAN_W + 1, 0, w - CHAN_W - 1, h)
		surface.SetDrawColor(C.bg)
		surface.DrawRect(0, 0, CHAN_W, h)

		-- строка трансформа + строки костей
		local function rowbg(i, label)
			local y = (i - 1) * ROW_H
			if i % 2 == 0 then
				surface.SetDrawColor(C.channelAlt)
				surface.DrawRect(0, y, w, ROW_H)
			end
			surface.SetDrawColor(C.outlineDark)
			surface.DrawLine(0, y + ROW_H - 1, w, y + ROW_H - 1)
			draw.SimpleText(fitTextAED(label, CHAN_W - 12), FONT_SMALL, 6, y + 3, i == 1 and C.text or C.textMuted)
			return y
		end

		rowbg(1, "◆ Трансформ актёра")
		for i, bone in ipairs(bones) do
			rowbg(i + 1, bone)
		end

		surface.SetDrawColor(C.outlineDark)
		surface.DrawLine(CHAN_W, 0, CHAN_W, h)

		-- вертикальные секундные направляющие
		local dur = math.max(c.dur or 0, 0.001)
		local step = scaleStep(dur)
		for t = 0, dur + 0.0001, step do
			local x = ltToX(self, c, t)
			local big = math.abs(t / (step * 2) - math.floor(t / (step * 2) + 0.5)) < 0.001
			surface.SetDrawColor(255, 255, 255, big and 13 or 7)
			surface.DrawLine(x, 0, x, h)
		end

		-- ромбики ключей: строка трансформа — все ключи; строка кости —
		-- только ключи, где эта кость есть.
		local function diamond(x, y, selected, active)
			x = math.floor(x + 0.5)
			y = math.floor(y + 0.5)
			draw.NoTexture()
			surface.SetDrawColor(C.keyBorder)
			local outer = {
				{ x = x, y = y - 7 }, { x = x + 7, y = y },
				{ x = x, y = y + 7 }, { x = x - 7, y = y },
			}
			surface.DrawPoly(outer)
			surface.SetDrawColor(selected and C.keyframeSelected or C.keyframe)
			local inner = {
				{ x = x, y = y - 5 }, { x = x + 5, y = y },
				{ x = x, y = y + 5 }, { x = x - 5, y = y },
			}
			surface.DrawPoly(inner)
			if active then
				surface.SetDrawColor(C.textHi)
				for i = 1, 4 do
					local p, q = outer[i], outer[i % 4 + 1]
					surface.DrawLine(p.x, p.y, q.x, q.y)
				end
			end
		end

		for _, k in ipairs(c.keys or {}) do
			local x = ltToX(self, c, k.time)
			local selected = keySelected(k.time)
			local active = keyTimeEq(k.time, ED.aed.selkey)
			diamond(x, ROW_H / 2, selected, active)
			for i, bone in ipairs(bones) do
				if k.bones and k.bones[bone] then
					diamond(x, i * ROW_H + ROW_H / 2, selected, active)
				end
			end
		end

		-- playhead поверх строк
		local px = ltToX(self, c, lt)
		surface.SetDrawColor(C.playhead)
		surface.DrawRect(math.floor(px) - 1, 0, 2, h)

		-- rubber band box-select
		local box = self.boxselect
		if box then
			local x1, x2 = math.min(box.x0, box.x1), math.max(box.x0, box.x1)
			local y1, y2 = math.min(box.y0, box.y1), math.max(box.y0, box.y1)
			surface.SetDrawColor(C.selectedSoft)
			surface.DrawRect(x1, y1, x2 - x1, y2 - y1)
			surface.SetDrawColor(C.selected)
			surface.DrawOutlinedRect(x1, y1, x2 - x1, y2 - y1)
		end
	end

	-- hit-test ромбика: координаты в канве, возвращает ключ и строку
	local function keyHitTest(self, c, x, y)
		local row = math.floor(y / ROW_H) + 1
		if row < 1 then return nil end
		local bones = keyBoneRows(c)
		local best, bestd
		for _, k in ipairs(c.keys or {}) do
			local kx = ltToX(self, c, k.time)
			local dist = math.abs(x - kx)
			if dist <= 7 then
				local hit = row == 1
				if not hit then
					local bone = bones[row - 1]
					hit = bone and k.bones and k.bones[bone] and true or false
				end
				if hit and (not best or dist < bestd) then
					best = k
					bestd = dist
				end
			end
		end
		return best
	end

	local function keyInClip(c, key)
		for _, k in ipairs(c.keys or {}) do
			if k == key then return true end
		end
		return false
	end

	local function applyBoxSelect(self, c, box)
		local minx, maxx = math.min(box.x0, box.x1), math.max(box.x0, box.x1)
		local miny, maxy = math.min(box.y0, box.y1), math.max(box.y0, box.y1)
		if maxx - minx < 4 and maxy - miny < 4 then
			if not box.shift and not box.ctrl then setSingleKeySelection(nil) end
			return
		end
		ED.aed.selkeys = ED.aed.selkeys or {}
		if not box.shift and not box.ctrl then ED.aed.selkeys = {} end
		local bones = keyBoneRows(c)
		local lasthit
		for _, k in ipairs(c.keys or {}) do
			local kx = ltToX(self, c, k.time)
			if kx + 7 >= minx and kx - 7 <= maxx then
				local hit = ROW_H / 2 + 7 >= miny and ROW_H / 2 - 7 <= maxy
				if not hit then
					for i, bone in ipairs(bones) do
						local cy = i * ROW_H + ROW_H / 2
						if k.bones and k.bones[bone] and cy + 7 >= miny and cy - 7 <= maxy then hit = true break end
					end
				end
				if hit then
					if box.ctrl then
						local found = selectedTimeFor(k.time)
						if found then ED.aed.selkeys[found] = nil end
					else
						ED.aed.selkeys[k.time] = true
						lasthit = k.time
					end
				end
			end
		end
		if box.ctrl then
			if ED.aed.selkey and not selectedTimeFor(ED.aed.selkey) then ED.aed.selkey = next(ED.aed.selkeys) end
		elseif lasthit then
			ED.aed.selkey = lasthit
		elseif not next(ED.aed.selkeys) then
			ED.aed.selkey = nil
		end
	end

	rows.OnMousePressed = function(self, mc)
		if mc ~= MOUSE_LEFT then return end
		local c = aedClip()
		if not c then return end
		local x, y = self:CursorPos()
		if x < CHAN_W then return end
		local shift = input.IsKeyDown(KEY_LSHIFT) or input.IsKeyDown(KEY_RSHIFT)
		local ctrl = input.IsKeyDown(KEY_LCONTROL) or input.IsKeyDown(KEY_RCONTROL)
		if ED.aed.boxarmed then
			self.dragkey = nil
			self.dragkeys = nil
			self.rowscrub = false
			self.boxselect = { x0 = x, y0 = y, x1 = x, y1 = y, shift = shift, ctrl = ctrl }
			return
		end
		local k = keyHitTest(self, c, x, y)
		if k then
			if shift then
				toggleKeySelection(k.time)
				self.dragkey = nil
			else
				if not keySelected(k.time) then
					setSingleKeySelection(k.time)
				else
					ED.aed.selkey = k.time
				end
				ED.ScrubTo((c.start or 0) + k.time)
				self.dragkey = k
				self.dragkeys = {}
				for _, sk in ipairs(ED.AnimSelKeys(c)) do
					self.dragkeys[#self.dragkeys + 1] = { k = sk, t0 = sk.time, grab = sk == k }
				end
				if #self.dragkeys == 0 then
					self.dragkeys[1] = { k = k, t0 = k.time, grab = true }
				end
				self.dragkeymoved = false
				self.dragkeystartx = x
				self.dragkeygraboff = xToLt(self, c, x) - k.time
			end
		else
			if not shift then setSingleKeySelection(nil) end
			ED.ScrubTo((c.start or 0) + xToLt(self, c, x))
			self.dragkey = nil
			self.dragkeys = nil
			self.rowscrub = true
		end
	end
	rows.OnMouseReleased = function(self, mc)
		if mc == MOUSE_LEFT then
			self.dragkey = nil
			self.dragkeys = nil
			self.rowscrub = false
		end
	end

	-- ---------- тик окна: drag, scrub, loop, размеры ----------
	win.Think = function(self)
		if not IsValid(ED.panel) or not ED.active then
			ED.CloseAnimEditor()
			return
		end
		local c, tr = aedClip()
		if not c then
			-- клип удалили/undo унёс — окну больше нечего редактировать
			ED.CloseAnimEditor()
			return
		end

		-- drag окна за заголовок (со snap-прилипанием к экрану и окнам)
		if self.windrag then
			if input.IsMouseDown(MOUSE_LEFT) then
				local mx, my = input.GetCursorPos()
				local nx, ny = mx - self.dragoffx, my - self.dragoffy
				nx, ny = Style.SnapWindowPos(nx, ny, self:GetWide(), self:GetTall(), self)
				self:SetPos(nx, ny)
			else
				self.windrag = false
			end
		end
		local wx, wy = self:GetPos()
		local cwx = math.Clamp(wx, 0, math.max(0, ScrW() - 80))
		local cwy = math.Clamp(wy, 0, math.max(0, ScrH() - 60))
		if cwx ~= wx or cwy ~= wy then self:SetPos(cwx, cwy) wx, wy = cwx, cwy end
		ED.aedpanelpos = ED.aedpanelpos or {}
		ED.aedpanelpos.x = wx
		ED.aedpanelpos.y = wy

		-- размеры: кнопка закрытия, ruler, скролл строк
		local w, h = self:GetWide(), self:GetTall()
		local maxw, maxh = ScrW(), ScrH()
		if w > maxw or h > maxh then
			self:SetSize(math.min(w, maxw), math.min(h, maxh))
			w, h = self:GetWide(), self:GetTall()
		end
		ED.aedpanelsize = ED.aedpanelsize or {}
		ED.aedpanelsize.w = w
		ED.aedpanelsize.h = h
		if IsValid(self.closebtn) then self.closebtn:SetPos(w - 28, 4) end
		local contentw = math.max(0, w - EDGE_W * 2)
		local rowsy = HEAD_H + TRANS_H + RULER_H
		local scrollh = math.max(0, h - rowsy - STATUS_H)
		if IsValid(self.rowscroll) then
			local sx, sy = self.rowscroll:GetPos()
			if sx ~= EDGE_W or sy ~= rowsy then self.rowscroll:SetPos(EDGE_W, rowsy) end
			if self.rowscroll:GetWide() ~= contentw or self.rowscroll:GetTall() ~= scrollh then
				self.rowscroll:SetSize(contentw, scrollh)
			end
		end
		local innerw = contentw
		if IsValid(self.rowscroll) then
			local canvasw = self.rowscroll:InnerWidth()
			if canvasw and canvasw > 0 then innerw = canvasw end
		end
		if IsValid(self.ruler) and (self.ruler:GetWide() ~= innerw or self.ruler:GetTall() ~= RULER_H) then
			self.ruler:SetSize(innerw, RULER_H)
		end
		if IsValid(self.rows) then
			local needh = math.max((1 + #keyBoneRows(c)) * ROW_H + 20, scrollh)
			if self.rows:GetWide() ~= innerw or self.rows:GetTall() ~= needh then
				self.rows:SetSize(innerw, needh)
			end
		end

		-- scrubbing по ruler/строкам
		if IsValid(self.ruler) and self.ruler.scrubbing then
			if input.IsMouseDown(MOUSE_LEFT) then
				local x = self.ruler:CursorPos()
				ED.ScrubTo((c.start or 0) + xToLt(self.ruler, c, x))
			else
				self.ruler.scrubbing = false
			end
		end
		if IsValid(self.rows) then
			if self.rows.boxselect then
				if input.IsMouseDown(MOUSE_LEFT) then
					local x, y = self.rows:CursorPos()
					self.rows.boxselect.x1 = x
					self.rows.boxselect.y1 = y
				else
					applyBoxSelect(self.rows, c, self.rows.boxselect)
					self.rows.boxselect = nil
					ED.aed.boxarmed = false
				end
			end
			if self.rows.rowscrub then
				if input.IsMouseDown(MOUSE_LEFT) then
					local x = self.rows:CursorPos()
					ED.ScrubTo((c.start or 0) + xToLt(self.rows, c, x))
				else
					self.rows.rowscrub = false
				end
			end
			-- drag ромбика: вся выборка движется как твёрдое тело. Дельта
			-- считается от исходных времён, поэтому snap захваченного ключа не
			-- разъезжается по остальным ключам и не схлопывает интервалы.
			if self.rows.dragkey then
				if not input.IsMouseDown(MOUSE_LEFT) then
					self.rows.dragkey = nil
					self.rows.dragkeys = nil
				else
					local items = self.rows.dragkeys or {
						{ k = self.rows.dragkey, t0 = self.rows.dragkey.time, grab = true },
					}
					self.rows.dragkeys = items
					local valid = true
					for _, item in ipairs(items) do
						if not keyInClip(c, item.k) then valid = false break end
					end
					if not valid then
						-- undo посреди drag'а пересобирает таблицы ключей: ссылки
						-- становятся сиротами, операцию надо оборвать, а не писать в мусор
						self.rows.dragkey = nil
						self.rows.dragkeys = nil
					else
						local grab = items[1]
						for _, item in ipairs(items) do
							if item.grab then grab = item break end
						end
						local x = self.rows:CursorPos()
						local nl = xToLt(self.rows, c, x) - (self.rows.dragkeygraboff or 0)
						nl = math.max(0, math.floor(nl / KEY_SNAP + 0.5) * KEY_SNAP)
						if not self.rows.dragkeymoved and self.rows.dragkeystartx and math.abs(x - self.rows.dragkeystartx) < 3 then
							nl = grab.t0
						end
						local delta = nl - grab.t0
						local mindelta, maxdelta = -math.huge, math.huge
						local dur = math.max(c.dur or 0, 0)
						for _, item in ipairs(items) do
							mindelta = math.max(mindelta, -item.t0)
							maxdelta = math.min(maxdelta, dur - item.t0)
						end
						delta = math.max(mindelta, math.min(maxdelta, delta))
						if math.abs((grab.t0 + delta) - grab.k.time) > 0.0001 then
							local inset = {}
							for _, item in ipairs(items) do inset[item.k] = true end
							-- группа не должна слипаться ни с одним невыделенным ключом;
							-- между собой выделенные не проверяются: общая дельта
							-- сохраняет их взаимные интервалы
							local clash = false
							for _, item in ipairs(items) do
								local nt = item.t0 + delta
								for _, o in ipairs(c.keys or {}) do
									if not inset[o] and math.abs(o.time - nt) <= KEY_EPS then clash = true break end
								end
								if clash then break end
							end
							if not clash then
								if not self.rows.dragkeymoved then
									ED.UndoPush("drag_keys", "сдвиг ключей")
									self.rows.dragkeymoved = true
								end
								for _, item in ipairs(items) do
									item.k.time = item.t0 + delta
								end
								table.sort(c.keys, function(p, q) return p.time < q.time end)
								ED.aed.selkeys = {}
								for _, item in ipairs(items) do
									ED.aed.selkeys[item.k.time] = true
								end
								ED.aed.selkey = grab.k.time
								ED.ScrubTo((c.start or 0) + grab.k.time)
							end
						end
					end
				end
			end
		end

		-- loop воспроизведения внутри диапазона клипа
		if ED.aed.loop ~= false and ED.playing then
			local en = (c.start or 0) + math.max(c.dur or 0, 0)
			if ED.playhead > en then
				-- ScrubTo при playing сам сбрасывает _playstart/_playbase
				ED.ScrubTo(c.start or 0)
			end
		end
	end

	if Style.EnableWindowResize then
		Style.EnableWindowResize(win, {
			margin = EDGE_W,
			minw = minw,
			minh = minh,
			maxw = sw,
			maxh = sh,
			onresize = function(self)
				ED.aedpanelsize = ED.aedpanelsize or {}
				ED.aedpanelsize.w = self:GetWide()
				ED.aedpanelsize.h = self:GetTall()
			end,
		})
	end

	return win
end
