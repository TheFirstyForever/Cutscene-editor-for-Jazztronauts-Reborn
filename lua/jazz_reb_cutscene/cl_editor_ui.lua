-- =============================================
-- [Cutscene] Редактор сцен — UI (client, dev)
-- =============================================
-- Табbed-панель редактора: Сцена / Актёры / Шоты / Поток.
-- Только отрисовка и ввод — вся логика в cl_editor.lua (ED.* API).

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}

-- ---------- RNDX-порт отрисовки ----------
-- Весь хром рисуется шейдерными SDF-примитивами RNDX вместо стокового
-- draw.RoundedBox: гладкое скругление без ступенек. Внутренний стек не
-- тронут — подменён только примитив через файловый локал draw, который
-- делегирует всё остальное (SimpleText и пр.) в настоящий draw.
JazzReb.Cutscene.RNDX = JazzReb.Cutscene.RNDX or include("jazz_reb_cutscene/rndx_vendor.lua")
local RNDXLIB = JazzReb.Cutscene.RNDX
local function rbox(radius, x, y, w, h, col)
	RNDXLIB().Rect(x, y, w, h):Rad(radius):Color(col):Draw()
end
local function rboxex(radius, x, y, w, h, col, tl, tr, bl, br)
	RNDXLIB().Rect(x, y, w, h)
		:Radii(tl and radius or 0, tr and radius or 0, bl and radius or 0, br and radius or 0)
		:Color(col):Draw()
end
local realdraw = draw
-- именно LOCAL и именно на верхнем уровне файла: глобальную draw всей
-- игры трогать нельзя, а подмена должна покрывать файл целиком
local draw = setmetatable({ RoundedBox = rbox, RoundedBoxEx = rboxex }, {
	__index = function(t, k) return realdraw[k] end,
})
local CS = JazzReb.Cutscene
local ED = CS.Editor
if not ED then return end

if not CS.EditorStyle then include("jazz_reb_cutscene/cl_editor_style.lua") end
local Style = CS.EditorStyle

-- высота нижней панели таймлайна: главная панель укорачивается над ней,
-- чтобы не перекрывать дорожки и инспектор (см. BuildPanel/BuildTimeline)
local TL_H = 252

-- ---------- мелкие фабрики ----------

local function makeBtn(parent, x, y, w, text, fn)
	local btn = vgui.Create("DButton", parent)
	btn:SetPos(x, y)
	btn:SetSize(w, 20)
	btn:SetText(text)
	Style.ApplyButton(btn)
	btn.DoClick = fn
	return btn
end

local function makeEntry(parent, x, y, w, placeholder, multiline)
	local e = vgui.Create("DTextEntry", parent)
	e:SetPos(x, y)
	e:SetSize(w, multiline and 60 or 20)
	if multiline then e:SetMultiline(true) end
	e:SetPlaceholderText(placeholder or "")
	e:SetUpdateOnType(false)
	Style.ApplyEntry(e)
	return e
end

local function makeLabel(parent, x, y, text)
	local l = vgui.Create("DLabel", parent)
	l:SetPos(x, y)
	l:SetText(text)
	Style.ApplyLabel(l)
	l:SizeToContents()
	return l
end

-- «?»-шпаргалка в стиле тряпичного режима: кнопка тогглит панель-подсказку
-- поверх родителя; повторный клик по «?» или клик по самой панели закрывает.
local function hintBtn(parent, x, y, px, py, lines)
	local panel
	return makeBtn(parent, x, y, 20, "?", function()
		if IsValid(panel) then panel:Remove() panel = nil return end
		local pw = math.min(340, parent:GetWide() - 8)
		panel = vgui.Create("EditablePanel", parent)
		panel:SetPos(math.Clamp(px, 4, math.max(4, parent:GetWide() - pw - 4)), py)
		panel:SetSize(pw, #lines * 15 + 14)
		panel:SetZPos(100) -- поверх контролов вкладки
		panel:SetMouseInputEnabled(true)
		panel.Paint = function(self, w, h)
			Style.Rect(0, 0, w, h, Style.C.panel, Style.RadiusPanel)
			Style.Outline(0, 0, w, h, Style.C.outlinePanel, 1)
			for i, ln in ipairs(lines) do
				draw.SimpleText(ln, Style.FontSmall, 8, 7 + (i - 1) * 15, Style.C.text)
			end
		end
		panel.OnMousePressed = function() panel:Remove() panel = nil end
	end)
end

local function makeCombo(parent, x, y, w)
	local c = vgui.Create("DComboBox", parent)
	c:SetPos(x, y)
	c:SetSize(w, 20)
	Style.ApplyCombo(c)
	return c
end

local function sectionPaint(self, w, hh)
	Style.Rect(0, 0, w, hh, Style.C.panelSub, Style.RadiusPanel)
end

local function tabPaint(self, w, hh)
	Style.Rect(0, 0, w, hh, Style.C.bg, 0)
end

local function applyFontDeep(panel)
	for _, child in ipairs(panel:GetChildren()) do
		-- fallback только для нестилизованных контролов: апплаеры Style
		-- иногда ставят FontSmall нарочно, перетирать его общим Font нельзя
		if child.SetFont and child.GetFont and child:GetFont() == "DermaDefault" then
			child:SetFont(Style.Font)
		end
		applyFontDeep(child)
	end
end

local function styleSheetTabs(sheet)
	for _, item in ipairs(sheet:GetItems()) do
		local tab = item.Tab
		if IsValid(tab) then
			tab:SetFont(Style.Font)
			tab.UpdateColours = function(self)
				self:SetTextStyleColor(self:IsActive() and Style.C.textHi or Style.C.textDim)
			end
			tab.Paint = function(self, w, h)
				local active = self:IsActive()
				local fill = active and Style.C.bg or Style.C.input
				if self.Hovered and not active then fill = Style.HoverColor(fill) end
				Style.Rect(0, 0, w, h, fill, 0, 4, 4, 0, 0)
				if active then
					surface.SetDrawColor(Style.C.selected)
					surface.DrawRect(0, h - 1, w, 1)
				end
			end
			tab:ApplySchemeSettings()
		end
	end
end

-- ============================================================
-- вкладка СЦЕНА
-- ============================================================

local function buildSceneTab(sheet)
	local tab = vgui.Create("DPanel")
	tab.Paint = tabPaint
	local W = math.max(320, sheet:GetWide() - 20)

	makeLabel(tab, 10, 8, "ID сцены")
	local idEntry = makeEntry(tab, 100, 6, W - 112, "new_scene")
	tab.idEntry = idEntry

	local onceChk = vgui.Create("DCheckBoxLabel", tab)
	onceChk:SetPos(10, 34)
	onceChk:SetText("once — один просмотр на игрока")
	onceChk:SetTextColor(Style.C.textMuted)
	onceChk:SizeToContents()
	onceChk:SetChecked(true)
	Style.ApplyCheckBoxLabel(onceChk)
	tab.onceChk = onceChk

	makeLabel(tab, 10, 60, "Приоритет")
	local prioEntry = makeEntry(tab, 100, 58, 50, "0")
	prioEntry:SetNumeric(true)
	tab.prioEntry = prioEntry

	makeLabel(tab, 10, 86, "gate — код lua (необяз.)")
	local gateEntry = makeEntry(tab, 10, 104, W - 20, "return true", true)
	tab.gateEntry = gateEntry

	-- мета-поля применяются сразу при потере фокуса/enter
	local function applyMeta()
		if not IsValid(idEntry) then return end
		local newid = idEntry:GetValue()
		if newid ~= "" then ED.meta.id = newid end
		ED.meta.once = onceChk:GetChecked()
		ED.meta.priority = tonumber(prioEntry:GetValue() or "0") or 0
		ED.meta.gatecode = gateEntry:GetValue()
	end
	ED.ApplyMeta = applyMeta
	idEntry.OnLoseFocus = applyMeta
	gateEntry.OnLoseFocus = applyMeta
	prioEntry.OnLoseFocus = applyMeta
	onceChk.OnChange = applyMeta

	local y = 176
	makeLabel(tab, 10, y, "Загрузить проект:")
	local loadCombo = makeCombo(tab, 130, y - 2, W - 260)
	loadCombo:SetValue("...")
	tab.loadCombo = loadCombo
	local function repopulateProjects()
		loadCombo:Clear()
		for _, id in ipairs(ED.ProjectList()) do
			loadCombo:AddChoice(id, id)
		end
	end
	tab.repopulateProjects = repopulateProjects
	repopulateProjects()
	makeBtn(tab, W - 116, y - 2, 106, "Загрузить", function()
		local _, id = loadCombo:GetSelected()
		id = id or loadCombo:GetValue()
		if not id or id == "..." then return end
		local ok, err = ED.LoadProject(id)
		print("[Editor] загрузка: " .. (ok and "ок" or tostring(err)))
		ED.RefreshPanel()
	end)
	loadCombo.OnSelect = function() end

	y = y + 32
	makeBtn(tab, 10, y, 88, "Новая", function()
		ED.UndoPush()
		ED.NewScene("new_scene")
		ED.RefreshPanel()
	end)
	makeBtn(tab, 102, y, 120, "Сохранить проект", function()
		applyMeta()
		local ok, path = ED.SaveProject()
		print("[Editor] проект: " .. tostring(path))
		ED.RefreshPanel()
	end)
	makeBtn(tab, 226, y, W - 236, "Экспорт .lua", function()
		applyMeta()
		local ok, path = ED.ExportSceneLua()
		print("[Editor] экспорт: " .. tostring(path) .. " — скопируй в lua/jazz_reb_cutscene/scenes/ и задеплой")
	end)

	y = y + 40
	local btnPreview = makeBtn(tab, 10, y, 150, "▶ Превью сцены", function()
		applyMeta()
		local ok, err = ED.Preview()
		if not ok then print("[Editor] превью: " .. tostring(err)) end
	end)
	tab.btnPreview = btnPreview
	makeBtn(tab, 166, y, 120, "Стоп превью", function()
		ED.EndPreview()
	end)

	makeLabel(tab, 10, y + 32, "Превью играет черновик через основной")
	makeLabel(tab, 10, y + 46, "рантайм — как в игре. По концу редактор")
	makeLabel(tab, 10, y + 60, "возвращается сам.")

	y = y + 92
	makeBtn(tab, 10, y, 110, "Отмена (Ctrl+Z)", function()
		local ok, entry = ED.Undo()
		if ok then
			ED.RefreshPanel()
			print("[Editor] отмена: " .. tostring(entry and entry.desc or "?"))
		else
			print("[Editor] нечего отменять")
		end
	end)

	return tab
end

local function refreshSceneTab(tab)
	if tab.repopulateProjects then tab.repopulateProjects() end
	tab.idEntry:SetText(ED.meta.id or "")
	tab.onceChk:SetChecked(ED.meta.once and true or false)
	tab.prioEntry:SetText(tostring(ED.meta.priority or 0))
	tab.gateEntry:SetText(ED.meta.gatecode or "")
end

-- ============================================================
-- полноэкранная галерея пропов (Q-menu стайл)
-- ============================================================
-- Превью — штатные SpawnIcon: движковый ModelImage сам рендерит и кеширует
-- иконки моделей, автогенерация недостающих — та же механика, что в
-- спавн-меню. Моделей в контенте тысячи, поэтому: живой поиск, лимит
-- показа и чанкованное добавление иконок (потоком, без фриза кадра).
local GALLERY_MAXICONS = 800

local function openPropGallery()
	if IsValid(ED._propgallery) then ED._propgallery:Remove() end
	local scrw, scrh = ScrW(), ScrH()
	local win = vgui.Create("DFrame")
	win.JazzRebEditorTag = true
	win:SetSize(scrw, scrh)
	win:SetPos(0, 0)
	win:SetTitle("")
	win:SetDraggable(false)
	win:MakePopup()
	win:SetDeleteOnClose(true)
	if IsValid(win.btnMinim) then win.btnMinim:SetVisible(false) end
	if IsValid(win.btnMaxim) then win.btnMaxim:SetVisible(false) end
	if IsValid(win.btnClose) then
		win.btnClose:SetText("×")
		win.btnClose:SetFont(Style.FontBold)
		win.btnClose:SetTextColor(Style.C.text)
		win.btnClose.Paint = function(self, w, h)
			Style.PaintButton(self, w, h, { fill = self.Hovered and Style.C.danger or Style.C.control, radius = 3 })
		end
	end
	win.Paint = function(self, w, h)
		Style.Rect(0, 0, w, h, Style.C.bg, 0)
	end
	ED._propgallery = win

	makeLabel(win, 12, 8, "Пропы из всего контента игры — клик спавнит актёра в сцену, Esc/крест закрывает")

	local search = makeEntry(win, 12, 32, 340, "поиск: chair, table, props_c17...")
	search:RequestFocus()

	local countLbl = vgui.Create("DLabel", win)
	countLbl:SetPos(370, 34)
	Style.ApplyLabel(countLbl)
	countLbl:SetText("...")

	local scroll = vgui.Create("DScrollPanel", win)
	scroll:SetPos(8, 60)
	scroll:SetSize(scrw - 16, scrh - 68)
	Style.ApplyScrollPanel(scroll)

	local layout = vgui.Create("DIconLayout", scroll)
	layout:SetWide(scrw - 40)
	layout:SetSpaceX(4)
	layout:SetSpaceY(4)
	layout:SetBorder(2)

	local function spawnProp(mdl)
		ED.UndoPush()
		local ok, err = ED.SpawnPropActor(mdl)
		if not ok then
			print("[Editor] " .. tostring(err))
		else
			print("[Editor] проп заспавнен: " .. mdl)
		end
		ED.RefreshPanel()
		win:Close()
	end

	local function rebuild()
		layout:Clear()
		win.added = 0
		win.models = {}
		win.totalmatch = 0
		local f = string.lower(string.Trim(search:GetValue() or ""))
		for _, mdl in ipairs(ED.PropScan.list) do
			if f == "" or string.find(string.lower(mdl), f, 1, true) then
				win.totalmatch = win.totalmatch + 1
				if #win.models < GALLERY_MAXICONS then
					win.models[#win.models + 1] = mdl
				end
			end
		end
	end

	search.OnChange = rebuild

	win.Think = function(self)
		-- скан ещё идёт: показываем прогресс, ребилдим по завершении
		if ED.PropScan.state == "scanning" then
			countLbl:SetText("сканирую контент: " .. #ED.PropScan.list .. " моделей...")
			countLbl:SizeToContents()
			return
		end
		if ED.PropScan.state == "done" and not self.models then rebuild() end
		if not self.models then return end
		-- потоковое добавление иконок чанками — как Q-menu при первом открытии
		if self.added < #self.models then
			local batch = 20
			while batch > 0 and self.added < #self.models do
				self.added = self.added + 1
				local mdl = self.models[self.added]
				local icon = layout:Add("SpawnIcon")
				icon:SetModel(mdl)
				icon:SetTooltip(string.GetFileFromFilename(mdl) .. "\n" .. mdl)
				icon.DoClick = function() spawnProp(mdl) end
				batch = batch - 1
			end
		end
		local shown = math.min(self.added, #self.models)
		local txt = shown .. " / " .. self.totalmatch .. " моделей"
		if self.totalmatch > GALLERY_MAXICONS then
			txt = txt .. " — показаны первые " .. GALLERY_MAXICONS .. ", уточни поиск"
		end
		countLbl:SetText(txt)
		countLbl:SizeToContents()
	end

	-- Esc закрывает галерею (DFrame сам не ловит)
	win.OnKeyCodePressed = function(self, key)
		if key == KEY_ESCAPE then self:Close() end
	end

	if ED.PropScan.state == "idle" then ED.ScanPropModels() end
	if ED.PropScan.state == "done" then rebuild() end
end

ED.OpenPropGallery = openPropGallery

-- ============================================================
-- вкладка АКТЁРЫ
-- ============================================================

local function buildActorsTab(sheet)
	local tab = vgui.Create("DPanel")
	tab.Paint = tabPaint
	local W = math.max(320, sheet:GetWide() - 20)

	-- ---------- библиотека: иконки-превью моделей как в Q-menu ----------
	makeLabel(tab, 10, 8, "Библиотека (клик — добавить в сцену):")
	local ISIZE = 58
	-- раскладка по всей ширине вкладки: первая иконка у левого края,
	-- последняя у правого, промежутки между ними равные. Вся ширина
	-- заполнена равномерно — визуально это и есть «по центру». Если
	-- ассетов станет больше — шаг сожмётся; при overlap переносим строки
	local CELLH = ISIZE + 26 + 4
	local MARGIN = 10
	local nassets = #ED.AssetLibrary
	local avail = W - 2 * MARGIN
	local maxper = math.max(1, math.floor((avail + 2) / (ISIZE + 2)))
	local rows = math.ceil(nassets / maxper)
	for i, asset in ipairs(ED.AssetLibrary) do
		local row = math.floor((i - 1) / maxper)
		local col = (i - 1) % maxper
		local inrow = math.min(maxper, nassets - row * maxper)
		local step = inrow > 1 and (avail - ISIZE) / (inrow - 1) or 0
		local x = MARGIN + col * step
		local cell = vgui.Create("DPanel", tab)
		cell:SetPos(math.floor(x), 26 + row * CELLH)
		cell:SetSize(ISIZE, ISIZE + 16)
		cell.Paint = function(self, w, h)
			if self.Hovered then
				Style.Rect(0, 0, w, ISIZE, Style.C.selectedSoft, 4)
			end
		end
		-- 3D-превью модели, техника spawnicon: DModelPanel с камерой
		-- по render-bounds модели; коты смоделированы лёжа — LayoutEntity
		-- ставит basepitch, как в сцене
		local mp = vgui.Create("DModelPanel", cell)
		mp:SetPos(0, 0)
		mp:SetSize(ISIZE, ISIZE)
		local iconmodel = asset.model
		if asset.isplayer and IsValid(LocalPlayer()) then iconmodel = LocalPlayer():GetModel() end
		mp:SetModel(iconmodel)
		mp:SetFOV(30)
		if IsValid(mp.Entity) then
			local pitch = asset.basepitch or 0
			-- bounds модели отдаются в исходной позе, а коты смоделированы
			-- лёжа и в превью повёрнуты basepitch'ом — центр исходных bounds
			-- уводит модель в угол. Поворачиваем углы бокса на тот же угол
			-- и центрируем уже по ПОВЁРНУТОМУ боксу
			local mn, mx = mp.Entity:GetRenderBounds()
			local ang = Angle(pitch, 0, 0)
			local omin, omax
			for cx = 0, 1 do for cy = 0, 1 do for cz = 0, 1 do
				local v = Vector(cx == 0 and mn.x or mx.x, cy == 0 and mn.y or mx.y, cz == 0 and mn.z or mx.z)
				v:Rotate(ang)
				if not omin then omin = Vector(v) omax = Vector(v) end
				omin.x = math.min(omin.x, v.x) omin.y = math.min(omin.y, v.y) omin.z = math.min(omin.z, v.z)
				omax.x = math.max(omax.x, v.x) omax.y = math.max(omax.y, v.y) omax.z = math.max(omax.z, v.z)
			end end end
			local center = (omin + omax) * 0.5
			local radius = math.max((omax - omin):Length() * 0.5, 1)
			mp:SetLookAt(center)
			mp:SetCamPos(center + Vector(radius * 2.6, radius * 2.6, radius * 1.2))
			mp.LayoutEntity = function(self, ent)
				ent:SetAngles(Angle(pitch, CurTime() * 20 % 360, 0))
			end
		end
		mp:SetTooltip(asset.title .. "\n" .. asset.model)
		-- клик по иконке — сразу спавн в сцену, поведение Q-menu
		mp.OnMousePressed = function(self, mc)
			if mc ~= MOUSE_LEFT then return end
			ED.UndoPush()
			local ok, err = ED.SpawnFromLibrary(asset.key)
			if not ok then print("[Editor] " .. tostring(err)) end
			ED.RefreshPanel()
		end
		-- подпись по ширине шага ячеек, wrap в 2 строки мелким шрифтом:
		-- при широком окне текст полный, при узком переносится/обрезается
		local lbl = vgui.Create("DLabel", cell)
		lbl:SetPos(0, ISIZE)
		lbl:SetSize(math.max(ISIZE, math.floor(step)), 26)
		lbl:SetFont(Style.FontSmall)
		lbl:SetText(asset.title)
		lbl:SetTextColor(Style.C.textMuted)
		lbl:SetWrap(true)
		lbl:SetAutoStretchVertical(true)
		lbl:SetContentAlignment(5)
		lbl:SetMouseInputEnabled(false)
	end

	local y = 26 + rows * CELLH + 8
	-- ручной спавн произвольной модели
	local cnEntry = makeEntry(tab, 10, y, 66, "имя")
	local cmEntry = makeEntry(tab, 80, y, 200, "models/...mdl")
	makeBtn(tab, 284, y, W - 294, "Спавн", function()
		ED.UndoPush()
		local ok, err = ED.SpawnActor(cnEntry:GetValue(), cmEntry:GetValue())
		if not ok then print("[Editor] " .. tostring(err)) end
		ED.RefreshPanel()
	end)
	tab.customName = cnEntry
	tab.customMdl = cmEntry

	-- ---------- актёры сцены ----------
	y = y + 28
	makeLabel(tab, 10, y, "Актёры сцены:")
	y = y + 18
	local actorList = vgui.Create("DListView", tab)
	actorList:SetPos(10, y)
	actorList:SetSize(W - 20, 90)
	actorList:AddColumn("Имя")
	actorList:AddColumn("Модель")
	Style.ApplyListView(actorList)
	actorList.OnRowSelected = function(self, idx, row)
		ED.selected = row:GetValue(1)
		-- выбор актёра переносит фокус с таймлайна на сцену (как WorldSelect),
		-- иначе выбранный whitedoor-клип привязывал бы селекцию к своей двери
		ED.selclip = nil
		ED.RefreshPanel()
	end
	tab.actorList = actorList

	y = y + 96
	makeBtn(tab, 10, y, 74, "Удалить", function()
		if ED.selected then
			ED.UndoPush()
			ED.DeleteActor(ED.selected)
			ED.RefreshPanel()
		end
	end)
	makeBtn(tab, 92, y, 112, "Другие актёры", function()
		openPropGallery()
	end)
	makeLabel(tab, 212, y + 4, "гизмо — шторка сверху")

	-- live-координаты актёра: поля двусторонние — ввод применяет к энтити,
	-- а пока поле не в фокусе, в нём отображается ТЕКУЩЕЕ значение (дрэг
	-- гизмо/modal виден в цифрах в реальном времени). Синк общий для всех
	-- координатных полей вкладки, включая костяные ниже.
	-- трансформ в стиле Blender N-панели: Location/Rotation, у каждого
	-- поля цветная буква оси (X красная, Y зелёная, Z синяя — как оси
	-- гизмо). Rotation в градусах: X=крен(roll) Y=тангаж(pitch) Z=рыскание(yaw).
	-- Поля двусторонние: ввод применяет к энтити, а пока поле не в фокусе
	-- в нём живёт ТЕКУЩЕЕ значение (дрэг гизмо виден в цифрахно).
	local function axisLbl(x, letter, col, rowy)
		local l = vgui.Create("DLabel", tab)
		l:SetPos(x, rowy + 4)
		l:SetText(letter)
		l:SetTextColor(col)
		l:SizeToContents()
		return l
	end
	local AXISX, AXISY, AXISZ = Color(255, 80, 80), Color(100, 210, 100), Color(90, 150, 255)
	local function transformRow(rowy, label)
		makeLabel(tab, 10, rowy + 4, label)
		axisLbl(86, "X", AXISX, rowy)
		local ex = makeEntry(tab, 98, rowy, 46, "0")
		axisLbl(150, "Y", AXISY, rowy)
		local ey = makeEntry(tab, 162, rowy, 46, "0")
		axisLbl(214, "Z", AXISZ, rowy)
		local ez = makeEntry(tab, 226, rowy, 46, "0")
		return ex, ey, ez
	end

	y = y + 24
	local apx, apy, apz = transformRow(y, "Позиция")
	y = y + 26
	local arx, ary, arz = transformRow(y, "Поворот°")
	makeLabel(tab, 280, y + 4, "градусы")
	-- числовой ввод = relocation (как драг): дельта применяется к homepos
	-- и всем ключам анимации разом. Голый SetPos жил бы до первого
	-- прогона EvaluateTracks — он ставит актёра обратно в homepos, и
	-- введённые координаты «сбрасывались»
	local function syncApplyPos()
		local a = ED.selected and ED.actors[ED.selected]
		if not a or not IsValid(a.ent) then return end
		local p = a.ent:GetPos()
		local target = Vector(tonumber(apx:GetValue()) or p.x, tonumber(apy:GetValue()) or p.y, tonumber(apz:GetValue()) or p.z)
		local dpos = target - p
		if dpos:LengthSqr() < 0.0001 then return end
		ED.UndoPush()
		if ED.MoveActorAnimation then ED.MoveActorAnimation(ED.selected, dpos) end
		a.ent:SetPos(target)
	end
	-- поворот числами идёт через тот же relocation и пивот центра модели,
	-- что гизмо — иначе числовой ввод и drag вращали бы вокруг разных точек
	local function syncApplyRot()
		local a = ED.selected and ED.actors[ED.selected]
		if not a or not IsValid(a.ent) then return end
		local an = a.ent:GetAngles()
		local target = Angle(tonumber(ary:GetValue()) or an.p, tonumber(arz:GetValue()) or an.y, tonumber(arx:GetValue()) or an.r)
		if target.p == an.p and target.y == an.y and target.r == an.r then return end
		ED.UndoPush("rotate_actor_ui", "поворот актёра числами")
		if ED.RotateActorAnimation then
			ED.RotateActorAnimation(ED.selected, target)
		elseif ED.PivotCenteredRot then
			ED.PivotCenteredRot(a.ent, function() a.ent:SetAngles(target) end)
		else
			a.ent:SetAngles(target)
		end
	end
	for _, e in ipairs({ apx, apy, apz }) do
		e.OnLoseFocus = syncApplyPos
		e.OnEnter = syncApplyPos
	end
	for _, e in ipairs({ arx, ary, arz }) do
		e.OnLoseFocus = syncApplyRot
		e.OnEnter = syncApplyRot
	end
	tab.actorPosEntries = { apx, apy, apz }
	tab.actorRotEntries = { arx, ary, arz }

	-- ---------- домашняя позиция ----------
	-- «дом» = база актёра: EvaluateTracks ставит энтити в homepos каждый
	-- прогон там, где ни один клип его не двигает. Поля «Позиция» выше —
	-- relocation всей анимации разом; этот блок — точечная правка базы.
	y = y + 26
	local hpx, hpy, hpz = transformRow(y, "Дом XYZ")
	makeBtn(tab, 280, y, 62, "Закрепить", function()
		local a = ED.selected and ED.actors[ED.selected]
		if not a or not IsValid(a.ent) then return end
		ED.UndoPush("pin_actor_home", "закрепить дом актёра")
		ED.SetActorHome(ED.selected, a.ent:GetPos(), a.ent:GetAngles())
	end)
	hintBtn(tab, 348, y, 280, y + 24, {
		"«Закрепить» — дом = где актёр стоит сейчас:",
		"  копирует текущую позицию (и угол) актёра",
		"  в поля «Дом XYZ» и в его домашнюю точку.",
		"",
		"  Зачем: передвинул персонажа гизмо — жмёшь",
		"  «Закрепить», и это место становится домом.",
		"  Не надо угадывать цифры вслепую.",
	})
	y = y + 22
	makeLabel(tab, 10, y + 4, "дом — база актёра там, где его не двигает анимация")
	hintBtn(tab, W - 30, y, W - 348, y + 24, {
		"«Дом» — базовая позиция актёра:",
		"  редактор ставит его туда каждый прогон",
		"  таймлайна, где ни один анимационный клип",
		"  его не двигает.",
		"",
		"Поля «Позиция» выше двигают всю анимацию",
		"  актёра разом (перестановка). Поля «Дом»",
		"  меняют только базовую точку — ключи",
		"  анимации остаются как были.",
	})
	local function syncApplyHome()
		local a = ED.selected and ED.actors[ED.selected]
		if not a or not IsValid(a.ent) then return end
		local p = a.homepos or a.ent:GetPos()
		local target = Vector(tonumber(hpx:GetValue()) or p.x, tonumber(hpy:GetValue()) or p.y, tonumber(hpz:GetValue()) or p.z)
		if (target - p):LengthSqr() < 0.0001 then return end
		ED.UndoPush("set_actor_home", "дом актёра числами")
		ED.SetActorHome(ED.selected, target)
	end
	for _, e in ipairs({ hpx, hpy, hpz }) do
		e.OnLoseFocus = syncApplyHome
		e.OnEnter = syncApplyHome
	end
	tab.actorHomeEntries = { hpx, hpy, hpz }
	y = y + 22

	-- живой синк координатных полей: раз в 0.15с переписывает значения из
	-- энтити, кроме поля в фокусе (не драться с печатающим пользователем).
	tab.Think = function(self)
		local now = CurTime()
		if self._nextsync and now < self._nextsync then return end
		self._nextsync = now + 0.15
		local a = ED.selected and ED.actors[ED.selected]
		if not a or not IsValid(a.ent) then return end
		local focus = vgui.GetKeyboardFocus()
		local function setnum(e, v)
			if IsValid(e) and e ~= focus then e:SetText(string.format("%.1f", v)) end
		end
		local p = a.ent:GetPos()
		local an = a.ent:GetAngles()
		if self.actorPosEntries then
			setnum(self.actorPosEntries[1], p.x)
			setnum(self.actorPosEntries[2], p.y)
			setnum(self.actorPosEntries[3], p.z)
		end
		-- поворот в блендер-разметке осей: X=roll, Y=pitch, Z=yaw
		if self.actorRotEntries then
			setnum(self.actorRotEntries[1], an.r)
			setnum(self.actorRotEntries[2], an.p)
			setnum(self.actorRotEntries[3], an.y)
		end
		if self.actorHomeEntries then
			local hp = a.homepos or p
			setnum(self.actorHomeEntries[1], hp.x)
			setnum(self.actorHomeEntries[2], hp.y)
			setnum(self.actorHomeEntries[3], hp.z)
		end
		if ED.selectedBone and self.boneAp then
			local id = a.ent:LookupBone(ED.selectedBone)
			if id then
				local ba = a.ent:GetManipulateBoneAngles(id)
				local bp = a.ent:GetManipulateBonePosition(id)
				setnum(self.boneAp, ba.p) setnum(self.boneAy, ba.y) setnum(self.boneAr, ba.r)
				setnum(self.bonePx, bp.x) setnum(self.bonePy, bp.y) setnum(self.bonePz, bp.z)
			end
		end
	end

	y = y + 28
	makeLabel(tab, 10, y + 4, "Имя отображ.")
	local dnEntry = makeEntry(tab, 100, y, 130, "Барменша")
	tab.dnEntry = dnEntry
	makeLabel(tab, 236, y + 4, "npc класс")
	local npcEntry = makeEntry(tab, 296, y, W - 306, "npc_cat_bar")
	tab.npcEntry = npcEntry
	y = y + 24
	makeBtn(tab, 10, y, 100, "Применить", function()
		local a = ED.selected and ED.actors[ED.selected]
		if a then
			local dn = dnEntry:GetValue()
			local nn = npcEntry:GetValue()
			a.displayname = dn ~= "" and dn or nil
			a.npcname = nn ~= "" and nn or nil
			print("[Editor] мета актёра обновлена")
		end
	end)
	makeLabel(tab, 118, y + 4, "лицо:")
	local skinEntry = makeEntry(tab, 152, y, 26, "0")
	skinEntry:SetNumeric(true)
	tab.skinEntry = skinEntry
	-- степпер лиц: у котов мимика зашита в скины (флексов у моделей нет),
	-- стрелки листают их с wraparound и сразу применяют — превью живое,
	-- прямо на модели в мире. Поле остаётся для прямого ввода номера.
	local function stepSkin(d)
		local a = ED.selected and ED.actors[ED.selected]
		if not a or not IsValid(a.ent) then return end
		local n = math.max(a.ent:SkinCount() or 1, 1)
		local nv = ((a.skin or 0) + d) % n
		ED.SetSkin(ED.selected, nv)
		skinEntry:SetText(tostring(nv))
		if IsValid(tab.skinCountLbl) then tab.skinCountLbl:SetText("из " .. (n - 1)) end
	end
	makeBtn(tab, 182, y, 20, "<", function() stepSkin(-1) end)
	makeBtn(tab, 204, y, 20, ">", function() stepSkin(1) end)
	makeBtn(tab, 228, y, 40, "Скин", function()
		ED.SetSkin(ED.selected, tonumber(skinEntry:GetValue() or "0") or 0)
	end)
	local cntLbl = makeLabel(tab, 272, y + 4, "")
	tab.skinCountLbl = cntLbl

	-- ---------- менеджер анимаций: список без превью ----------
	-- тот же паттерн, что старый менеджер актёров: DListView-список.
	-- пресеты со звёздой наверху, ниже все секвенции модели по алфавиту.
	-- клик по строке сразу играет анимацию на выбранном актёре,
	-- выбор запоминается в ED.selectedAnim — anim-клип берёт его дефолтом.
	y = y + 30
	makeLabel(tab, 10, y, "Анимации актёра (клик — играть):")
	y = y + 18
	local animList = vgui.Create("DListView", tab)
	animList:SetPos(10, y)
	animList:SetSize(W - 20, 150)
	animList:AddColumn("Анимация")
	animList:SetMultiSelect(false)
	Style.ApplyListView(animList)
	animList.OnRowSelected = function(self, idx, row)
		local seq = row.animseq
		if not seq then return end
		ED.selectedAnim = seq
		if ED._inrefresh then return end
		ED.PlayAnim(ED.selected, seq)
	end
	tab.animList = animList

	-- ---------- минимальный bone-позинг ----------
	-- без 3D-гизмо, но уже рабочий производственный путь: выбрал кость,
	-- выставил offsets числами на живом актёре, затем захватил их
	-- в ключ кейфрейм-анимации (редактор анимации, клавиша I).
	y = y + 166
	makeLabel(tab, 10, y, "Кость (offsets поверх анимации):")
	local boneCombo = makeCombo(tab, 190, y - 2, W - 200)
	tab.boneCombo = boneCombo

	y = y + 26
	makeLabel(tab, 10, y + 4, "Угол p/y/r")
	local apEntry = makeEntry(tab, 90, y, 42, "0")
	local ayEntry = makeEntry(tab, 136, y, 42, "0")
	local arEntry = makeEntry(tab, 182, y, 42, "0")
	tab.boneAp, tab.boneAy, tab.boneAr = apEntry, ayEntry, arEntry

	y = y + 24
	makeLabel(tab, 10, y + 4, "Сдвиг x/y/z")
	local pxEntry = makeEntry(tab, 90, y, 42, "0")
	local pyEntry = makeEntry(tab, 136, y, 42, "0")
	local pzEntry = makeEntry(tab, 182, y, 42, "0")
	tab.bonePx, tab.bonePy, tab.bonePz = pxEntry, pyEntry, pzEntry

	local function selectedBone()
		local a = ED.selected and ED.actors[ED.selected]
		if not a or not IsValid(a.ent) or not ED.selectedBone then return nil, nil end
		local id = a.ent:LookupBone(ED.selectedBone)
		if not id then return nil, nil end
		return a, id
	end

	local function boneNum(e)
		return tonumber(e:GetValue() or "0") or 0
	end

	local function applyAngle()
		local a, id = selectedBone()
		if not a then print("[Editor] выбери актёра и кость") return end
		a.ent:ManipulateBoneAngles(id, Angle(boneNum(apEntry), boneNum(ayEntry), boneNum(arEntry)))
	end
	local function applyPos()
		local a, id = selectedBone()
		if not a then print("[Editor] выбери актёра и кость") return end
		a.ent:ManipulateBonePosition(id, Vector(boneNum(pxEntry), boneNum(pyEntry), boneNum(pzEntry)))
	end

	makeBtn(tab, 230, y - 24, 70, "Угол", applyAngle)
	makeBtn(tab, 230, y, 70, "Сдвиг", applyPos)
	makeBtn(tab, 304, y, W - 314, "Анатомия", function()
		if not ED.selected then print("[Editor] выбери актёра") return end
		ED.UndoPush()
		ED.FixActorAnatomy(ED.selected)
		if tab.fillBoneInputs then tab.fillBoneInputs() end
	end)
	makeBtn(tab, 304, y - 24, W - 314, "Сброс", function()
		local a, id = selectedBone()
		if not a then return end
		a.ent:ManipulateBonePosition(id, Vector(0, 0, 0))
		a.ent:ManipulateBoneAngles(id, Angle(0, 0, 0))
		a.ent:ManipulateBoneScale(id, Vector(1, 1, 1))
		a.ent:ManipulateBoneJiggle(id, 0)
		if tab.fillBoneInputs then tab.fillBoneInputs() end
	end)

	tab.fillBoneInputs = function()
		local a, id = selectedBone()
		if not a then return end
		local an = a.ent:GetManipulateBoneAngles(id)
		local pos = a.ent:GetManipulateBonePosition(id)
		apEntry:SetText(string.format("%.2f", an.p))
		ayEntry:SetText(string.format("%.2f", an.y))
		arEntry:SetText(string.format("%.2f", an.r))
		pxEntry:SetText(string.format("%.2f", pos.x))
		pyEntry:SetText(string.format("%.2f", pos.y))
		pzEntry:SetText(string.format("%.2f", pos.z))
	end

	boneCombo.OnSelect = function(self, idx, value, data)
		ED.selectedBone = data or value
		tab.fillBoneInputs()
	end

	makeLabel(tab, 10, y + 30, "Поза живёт на актёре; зафиксировать — в ключ:")
	makeLabel(tab, 10, y + 44, "anim-клип → редактор анимации → клавиша I.")

	return tab
end

local function refreshActorsTab(tab)
	tab.actorList:Clear()
	for name, a in pairs(ED.actors) do
		local line = tab.actorList:AddLine(name, a.model)
		if name == ED.selected then
			tab.actorList:SelectItem(line)
		end
	end
	local a = ED.selected and ED.actors[ED.selected]
	if a and IsValid(a.ent) then
		tab.dnEntry:SetText(a.displayname or "")
		tab.npcEntry:SetText(a.npcname or "")
		tab.skinEntry:SetText(tostring(a.skin or 0))
		if IsValid(tab.skinCountLbl) then
			tab.skinCountLbl:SetText("из " .. math.max((a.ent:SkinCount() or 1) - 1, 0))
		end
	end
	-- перестройка менеджера анимаций под выбранного актёра
	if tab.animList then
		local selrow = nil
		tab.animList:Clear()
		local seen = {}
		if a then
			for _, seq in ipairs(ED.AnimPresetsFor(ED.selected)) do
				-- пресет только если реально есть в модели
				if IsValid(a.ent) and a.ent:LookupSequence(seq) >= 0 then
					local line = tab.animList:AddLine("★ " .. seq)
					line.animseq = seq
					seen[seq] = true
					if seq == ED.selectedAnim then selrow = line end
				end
			end
			local rest = ED.ActorSequenceList(ED.selected)
			table.sort(rest)
			for _, seq in ipairs(rest) do
				if not seen[seq] then
					local line = tab.animList:AddLine("   " .. seq)
					line.animseq = seq
					if seq == ED.selectedAnim then selrow = line end
				end
			end
		end
		if selrow then tab.animList:SelectItem(selrow) end
	end

	-- кости выбранного актёра
	if tab.boneCombo then
		tab.boneCombo:Clear()
		local first, preferred, found = nil, nil, false
		if a and IsValid(a.ent) then
			a.ent:SetupBones()
			for i = 0, (a.ent:GetBoneCount() or 0) - 1 do
				local bn = a.ent:GetBoneName(i)
				if bn and bn ~= "" then
					first = first or bn
					if bn == "rig_cat:j_head" then preferred = bn end
					if bn == ED.selectedBone then found = true end
					tab.boneCombo:AddChoice(bn, bn)
				end
			end
		end
		if not found then ED.selectedBone = preferred or first end
		if ED.selectedBone then tab.boneCombo:SetValue(ED.selectedBone) end
		if tab.fillBoneInputs then tab.fillBoneInputs() end
	end
end

-- ============================================================
-- вкладка ШОТЫ
-- ============================================================

local function buildShotsTab(sheet)
	local tab = vgui.Create("DPanel")
	tab.Paint = tabPaint
	local W = math.max(320, sheet:GetWide() - 20)

	makeLabel(tab, 10, 8, "FOV камеры редактора:")
	local fovSlider = vgui.Create("DNumSlider", tab)
	fovSlider:SetPos(10, 26)
	fovSlider:SetSize(W - 20, 26)
	fovSlider:SetText("fov")
	fovSlider:SetMinMax(20, 120)
	fovSlider:SetDecimals(0)
	fovSlider:SetValue(ED.camfov or 75)
	Style.ApplyNumSlider(fovSlider)
	fovSlider.OnValueChanged = function(self, val)
		ED.camfov = val
	end
	tab.fovSlider = fovSlider

	makeLabel(tab, 10, 58, "Шоты (клик — телепорт камеры):")
	local shotList = vgui.Create("DListView", tab)
	shotList:SetPos(10, 76)
	shotList:SetSize(W - 20, 140)
	shotList:AddColumn("Имя")
	shotList:AddColumn("fov")
	Style.ApplyListView(shotList)
	shotList.OnRowSelected = function(self, idx, row)
		ED.TeleportToShot(row:GetValue(1))
	end
	tab.shotList = shotList

	local y = 226
	local shotEntry = makeEntry(tab, 10, y, 120, "имя шота")
	tab.shotEntry = shotEntry
	makeBtn(tab, 134, y, 90, "Сохранить", function()
		if shotEntry:GetValue() == "" then return end
		ED.UndoPush()
		ED.SaveShot(shotEntry:GetValue())
		ED.RefreshPanel()
	end)
	makeBtn(tab, 228, y, 80, "Удалить", function()
		ED.UndoPush()
		ED.shots[shotEntry:GetValue()] = nil
		ED.RefreshPanel()
	end)

	y = y + 32
	makeLabel(tab, 10, y, "Перелети камерой в кадр (ПКМ — обзор, WASD — полёт),")
	makeLabel(tab, 10, y + 14, "выстави fov, впиши имя и сохрани. Клик по")
	makeLabel(tab, 10, y + 28, "шоту в списке возвращает камеру в кадр.")

	return tab
end

local function refreshShotsTab(tab)
	tab.shotList:Clear()
	for name, s in pairs(ED.shots) do
		tab.shotList:AddLine(name, tostring(math.floor((s.fov or 70) + 0.5)))
	end
end

-- ============================================================
-- вкладка ПОТОК
-- ============================================================

-- типы битов в меню добавления: { type, title, конструктор по умолчанию }
local BITTYPES = {
	{ "say", "Реплика (say)", function() return { type = "say", actor = ED.selected or "bar", text = "" } end },
	{ "choice", "Выбор (choice)", function() return { type = "choice", options = { { text = "Вариант 1" }, { text = "Вариант 2" } } } end },
	{ "cam", "Камера: шот (cam)", function() return { type = "cam", shot = "wide" } end },
	{ "cammove", "Камера: перелёт (cammove)", function() return { type = "cammove", shot = "wide", dur = 1.5, ease = "inout" } end },
	{ "camfov", "Камера: fov (camfov)", function() return { type = "camfov", fov = 70, dur = 1 } end },
	{ "anim", "Анимация: базовая (anim)", function() return { type = "anim", actor = ED.selected or "bar", seq = "idle" } end },
	{ "skin", "Лицо (skin)", function() return { type = "skin", actor = ED.selected or "bar", skin = 0 } end },
	{ "move", "Перемещение (move)", function() return { type = "move", actor = ED.selected or "bar", pos = Vector(0, 0, 0), ang = Angle(0, 0, 0), dur = 1 } end },
	{ "wait", "Пауза (wait)", function() return { type = "wait", dur = 0.5 } end },
	{ "label", "Метка (label)", function() return { type = "label", name = "lbl" .. #ED.flow } end },
	{ "jump", "Прыжок (jump)", function() return { type = "jump", target = "" } end },
	{ "snd", "Звук (snd)", function() return { type = "snd", path = "" } end },
	{ "bgm", "Музыка (bgm)", function() return { type = "bgm", path = "", vol = 1 } end },
	{ "bgmstop", "Стоп музыки (bgmstop)", function() return { type = "bgmstop", fadeout = 1 } end },
	{ "mapaction", "Ивенты: действие (mapaction)", function() return { type = "mapaction", action = "drop_machine_panel" } end },
	{ "finish", "Конец (finish)", function() return { type = "finish" } end },
}

-- спецификации полей для формы редактирования бита
local function actorValues()
	local out = {}
	for name in pairs(ED.actors) do out[#out + 1] = name end
	table.sort(out)
	return out
end
local function shotValues()
	local out = {}
	for name in pairs(ED.shots) do out[#out + 1] = name end
	table.sort(out)
	return out
end

local function bitFields(bit)
	local t = bit.type
	if t == "say" then
		return {
			{ key = "actor", label = "Актёр", kind = "combo", values = actorValues },
			{ key = "text", label = "Текст (разметка % {…})", kind = "multiline" },
		}
	elseif t == "cam" then
		return { { key = "shot", label = "Шот", kind = "combo", values = shotValues } }
	elseif t == "cammove" then
		return {
			{ key = "shot", label = "Шот", kind = "combo", values = shotValues },
			{ key = "dur", label = "Длит., с", kind = "number" },
			{ key = "ease", label = "ease", kind = "combo", values = function() return { "inout", "in", "out", "linear" } end },
		}
	elseif t == "camfov" then
		return {
			{ key = "fov", label = "fov", kind = "number" },
			{ key = "dur", label = "Длит., с", kind = "number" },
		}
	elseif t == "anim" then
		return {
			{ key = "actor", label = "Актёр", kind = "combo", values = actorValues },
			{ key = "seq", label = "Секвенция", kind = "text" },
			{ key = "rate", label = "Rate", kind = "number" },
			{ key = "finishidle", label = "finishidle (необ.)", kind = "text" },
		}
	elseif t == "skin" then
		return {
			{ key = "actor", label = "Актёр", kind = "combo", values = actorValues },
			{ key = "skin", label = "Лицо", kind = "facestep" },
		}
	elseif t == "move" then
		return {
			{ key = "actor", label = "Актёр", kind = "combo", values = actorValues },
			{ key = "_posgrab", label = "", kind = "posgrab" },
			{ key = "posx", label = "pos x", kind = "number" },
			{ key = "posy", label = "pos y", kind = "number" },
			{ key = "posz", label = "pos z", kind = "number" },
			{ key = "angy", label = "yaw", kind = "number" },
			{ key = "dur", label = "Длит., с", kind = "number" },
		}
	elseif t == "wait" then
		return { { key = "dur", label = "Длит., с", kind = "number" } }
	elseif t == "label" then
		return { { key = "name", label = "Имя метки", kind = "text" } }
	elseif t == "jump" then
		return { { key = "target", label = "На метку", kind = "combo", values = ED.LabelNames } }
	elseif t == "snd" then
		return {
			{ key = "path", label = "Путь звука", kind = "text" },
			{ key = "vol", label = "Громкость", kind = "number" },
			{ key = "pitch", label = "Питч", kind = "number" },
		}
	elseif t == "bgm" then
		return {
			{ key = "path", label = "Путь музыки", kind = "text" },
			{ key = "vol", label = "Громкость", kind = "number" },
			{ key = "fadein", label = "fadein, с", kind = "number" },
		}
	elseif t == "bgmstop" then
		return { { key = "fadeout", label = "fadeout, с", kind = "number" } }
	elseif t == "mapaction" then
		-- имена — из серверного реестра CS.MapActions (sv_dispatch.lua);
		-- клиент реестр не видит, поэтому текст, а не комбо
		return { { key = "action", label = "Действие (drop_machine_panel)", kind = "text" } }
	end
	return {}
end

-- форма редактора бита; возвращает высоту
local function buildBitForm(form, bit, idx, refreshfn)
	form:Clear()
	local W = 392
	local y = 4

	local title = vgui.Create("DLabel", form)
	title:SetPos(4, y)
	title:SetText("Бит #" .. idx .. " — " .. bit.type)
	title:SetTextColor(Style.C.textHi)
	title:SetFont(Style.FontBold)
	title:SizeToContents()
	y = y + 20

	-- choice редактируется особо: список вариантов
	if bit.type == "choice" then
		bit.options = bit.options or {}
		local rows = {}
		local function rebuildOpts()
			for _, r in ipairs(rows) do if IsValid(r.panel) then r.panel:Remove() end end
			rows = {}
			local oy = y
			for i, opt in ipairs(bit.options) do
				local row = vgui.Create("DPanel", form)
				row:SetPos(4, oy)
				row:SetSize(W - 16, 24)
				row.Paint = function() end
				local te = vgui.Create("DTextEntry", row)
				te:SetPos(0, 2) te:SetSize(W - 200, 20)
				te:SetText(opt.text or "")
				Style.ApplyEntry(te)
				te.opt = opt
				te.OnLoseFocus = function(self) opt.text = self:GetValue() refreshfn() end
				local ge = vgui.Create("DTextEntry", row)
				ge:SetPos(W - 196, 2) ge:SetSize(90, 20)
				ge:SetPlaceholderText("goto")
				ge:SetText(opt["goto"] or "")
				Style.ApplyEntry(ge)
				ge.OnLoseFocus = function(self)
					local v = self:GetValue()
					opt["goto"] = v ~= "" and v or nil
					refreshfn()
				end
				local xb = vgui.Create("DButton", row)
				xb:SetPos(W - 100, 2) xb:SetSize(20, 20) xb:SetText("X")
				Style.ApplyButton(xb)
				xb.DoClick = function()
					table.remove(bit.options, i)
					rebuildOpts()
					refreshfn()
				end
				rows[#rows + 1] = { panel = row }
				oy = oy + 26
			end
			local addb = vgui.Create("DButton", form)
			addb:SetPos(4, oy) addb:SetSize(140, 20)
			addb:SetText("+ вариант")
			Style.ApplyButton(addb)
			addb.DoClick = function()
				bit.options[#bit.options + 1] = { text = "Вариант " .. (#bit.options + 1) }
				rebuildOpts()
				refreshfn()
			end
			rows[#rows + 1] = { panel = addb }
			form:SetTall(oy + 28)
		end
		rebuildOpts()
		return
	end

	local refs = {}
	for _, f in ipairs(bitFields(bit)) do
		if f.kind == "posgrab" then
			local gb = vgui.Create("DButton", form)
			gb:SetPos(120, y) gb:SetSize(240, 20)
			gb:SetText("взять текущую позу актёра")
			Style.ApplyButton(gb)
			gb.DoClick = function()
				local a = bit.actor and ED.actors[bit.actor]
				if a and IsValid(a.ent) then
					local p = a.ent:GetPos()
					local an = a.ent:GetAngles()
					if IsValid(refs.posx) then refs.posx:SetText(string.format("%.2f", p.x)) end
					if IsValid(refs.posy) then refs.posy:SetText(string.format("%.2f", p.y)) end
					if IsValid(refs.posz) then refs.posz:SetText(string.format("%.2f", p.z)) end
					if IsValid(refs.angy) then refs.angy:SetText(string.format("%.1f", an.y)) end
				end
			end
			y = y + 24
		elseif f.kind == "multiline" then
			local l = vgui.Create("DLabel", form)
			l:SetPos(4, y) l:SetText(f.label) l:SetTextColor(Style.C.textMuted) l:SizeToContents()
			y = y + 16
			local e = vgui.Create("DTextEntry", form)
			e:SetPos(4, y) e:SetSize(W - 16, 88)
			e:SetMultiline(true)
			e:SetText(tostring(bit[f.key] or ""))
			Style.ApplyEntry(e)
			refs[f.key] = e
			y = y + 92
		elseif f.kind == "combo" then
			local l = vgui.Create("DLabel", form)
			l:SetPos(4, y + 3) l:SetText(f.label) l:SetTextColor(Style.C.textMuted) l:SizeToContents()
			local c = vgui.Create("DComboBox", form)
			c:SetPos(120, y) c:SetSize(W - 136, 20)
			local vals = isfunction(f.values) and f.values() or f.values or {}
			for _, v in ipairs(vals) do c:AddChoice(v) end
			c:SetValue(tostring(bit[f.key] or ""))
			Style.ApplyCombo(c)
			refs[f.key] = c
			y = y + 24
		else
			local l = vgui.Create("DLabel", form)
			l:SetPos(4, y + 3) l:SetText(f.label) l:SetTextColor(Style.C.textMuted) l:SizeToContents()
			local e = vgui.Create("DTextEntry", form)
			e:SetPos(120, y) e:SetSize(W - 136, 20)
			if f.kind == "number" then e:SetNumeric(true) end
			-- спец-ключи pos/x/y/z и angy хранятся не напрямую
			local v = bit[f.key]
			if f.key == "posx" then v = bit.pos and bit.pos.x end
			if f.key == "posy" then v = bit.pos and bit.pos.y end
			if f.key == "posz" then v = bit.pos and bit.pos.z end
			if f.key == "angy" then v = bit.ang and bit.ang.y end
			e:SetText(v ~= nil and tostring(v) or "")
			Style.ApplyEntry(e)
			refs[f.key] = e
			y = y + 24
		end
	end

	if #bitFields(bit) > 0 then
		local ap = vgui.Create("DButton", form)
		ap:SetPos(4, y) ap:SetSize(120, 22)
		ap:SetText("Применить")
		Style.ApplyButton(ap)
		ap.DoClick = function()
			ED.UndoPush()
			for _, f in ipairs(bitFields(bit)) do
				local ctrl = refs[f.key]
				if IsValid(ctrl) then
					if f.kind == "number" then
						local n = tonumber(ctrl:GetValue() or "")
						if f.key == "posx" or f.key == "posy" or f.key == "posz" then
							bit.pos = bit.pos or Vector(0, 0, 0)
							if n then
								if f.key == "posx" then bit.pos.x = n end
								if f.key == "posy" then bit.pos.y = n end
								if f.key == "posz" then bit.pos.z = n end
							end
						elseif f.key == "angy" then
							bit.ang = bit.ang or Angle(0, 0, 0)
							if n then bit.ang.y = n end
						elseif n then
							bit[f.key] = n
						end
					else
						local v = ctrl:GetValue()
						bit[f.key] = v ~= "" and v or nil
					end
				end
			end
			refreshfn()
			print("[Editor] бит #" .. idx .. " обновлён")
		end
		y = y + 26
	end

	form:SetTall(y + 4)
end

local function buildFlowTab(sheet)
	local tab = vgui.Create("DPanel")
	tab.Paint = tabPaint
	local W = math.max(320, sheet:GetWide() - 20)

	local bitsList = vgui.Create("DListView", tab)
	bitsList:SetPos(10, 8)
	bitsList:SetSize(W - 20, 190)
	bitsList:AddColumn("#"):SetFixedWidth(30)
	bitsList:AddColumn("Тип"):SetFixedWidth(70)
	bitsList:AddColumn("Описание")
	Style.ApplyListView(bitsList)
	bitsList.OnRowSelected = function(self, idx, row)
		ED.selfbit = tonumber(row:GetValue(1))
		-- SelectItem внутри RefreshPanel тоже дёргает этот колбэк —
		-- без сторожка уходим в бесконечную рекурсию
		if ED._inrefresh then return end
		ED.RefreshPanel()
	end
	tab.bitsList = bitsList

	local y = 202
	makeBtn(tab, 10, y, 80, "+ бит", function()
		local menu = DermaMenu()
		for _, bt in ipairs(BITTYPES) do
			menu:AddOption(bt[2], function()
				ED.UndoPush()
				ED.AddBit(bt[3](), ED.selfbit or #ED.flow)
				ED.RefreshPanel()
			end)
		end
		Style.ApplyMenu(menu)
		menu:Open()
	end)
	makeBtn(tab, 94, y, 60, "Вверх", function()
		if ED.selfbit then
			ED.UndoPush()
			ED.MoveBit(ED.selfbit, -1)
			ED.RefreshPanel()
		end
	end)
	makeBtn(tab, 158, y, 60, "Вниз", function()
		if ED.selfbit then
			ED.UndoPush()
			ED.MoveBit(ED.selfbit, 1)
			ED.RefreshPanel()
		end
	end)
	makeBtn(tab, 222, y, 70, "Удалить", function()
		if ED.selfbit then
			ED.UndoPush()
			ED.DeleteBit(ED.selfbit)
			ED.RefreshPanel()
		end
	end)

	makeLabel(tab, 10, y + 28, "Новый бит вставляется после выбранного.")
	makeLabel(tab, 10, y + 42, "Редактор выбранного бита:")

	local formScroll = vgui.Create("DScrollPanel", tab)
	formScroll:SetPos(10, y + 58)
	formScroll:SetSize(W - 20, 240)
	Style.ApplyScrollPanel(formScroll)
	tab.formScroll = formScroll

	local form = vgui.Create("DPanel", formScroll)
	form:SetSize(W - 36, 300)
	form.Paint = function() end
	tab.form = form

	return tab
end

local function refreshFlowTab(tab)
	ED._inrefresh = true
	tab.bitsList:Clear()
	for i, bit in ipairs(ED.flow) do
		local line = tab.bitsList:AddLine(i, bit.type, ED.BitSummary(bit))
		if i == ED.selfbit then
			tab.bitsList:SelectItem(line)
		end
	end
	tab.form:Clear()
	if ED.selfbit and ED.flow[ED.selfbit] then
		buildBitForm(tab.form, ED.flow[ED.selfbit], ED.selfbit, function()
			ED.RefreshPanel()
		end)
	end
	ED._inrefresh = false
end

-- ============================================================
-- главная панель
-- ============================================================

function ED.BuildPanel()
	-- rebuild не должен выкидывать пользователя на первую вкладку
	local activetabidx
	if IsValid(ED.panel) and IsValid(ED.panel.sheet) then
		local active = ED.panel.sheet:GetActiveTab()
		for i, item in ipairs(ED.panel.sheet:GetItems() or {}) do
			if item.Tab == active then activetabidx = i break end
		end
	end
	if IsValid(ED.panel) then ED.panel:Remove() end
	-- защита от сирот: после hot-reload RunString ED.panel теряет ссылку
	-- на панели прошлой копии кода — выносим все панели редактора по тегу.
	-- Валидные живые toolbar/timeline/anim editor не сироты и сохраняются.
	for _, p in ipairs(vgui.GetWorldPanel():GetChildren()) do
		if p.JazzRebEditorTag and p ~= ED.aedpanel and p ~= ED.toolbar and p ~= ED.timeline then p:Remove() end
	end

	-- высота до низа экрана: таймлайн теперь подвижный, окнам разрешено
	-- перекрываться — как настоящие окна, хозяин расположения юзер
	local maxh = ScrH() - 8
	local maxw = math.max(420, ScrW() - 80)
	local pw = math.Clamp(ED.panelw or 420, 360, maxw)
	local ph = math.Clamp(ED.panelh or maxh, 360, maxh)
	-- EditablePanel обязателен: по wiki DTextEntry не получает keyboard-focus
	-- внутри popup, у которого ни один родитель не является EditablePanel.
	-- Обычный DPanel визуально работает, но все поля ввода остаются мёртвыми.
	local frame = vgui.Create("EditablePanel")
	frame.JazzRebEditorTag = true
	frame:SetSize(pw, ph)
	-- resize за левый/верхний край двигает окно; позицию сохраняем через
	-- rebuild, иначе она залипала только до отпускания мыши
	local maxpx = math.max(0, ScrW() - pw)
	local maxpy = math.max(0, ScrH() - ph)
	local pos = ED.panelpos
	local px = pos and math.Clamp(pos.x or 0, 0, maxpx) or math.max(0, ScrW() - pw - 12)
	local py = pos and math.Clamp(pos.y or 30, 0, maxpy) or 30
	frame:SetPos(px, py)
	ED.panelpos = { x = px, y = py }
	frame:MakePopup()
	-- keyboard input обязателен: без него текстовые поля не получают
	-- фокус по клику и печать не работает (проверено вживую)
	frame:SetKeyboardInputEnabled(true)
	frame.Paint = function(self, w, h)
		Style.PaintWindow(w, h)
	end
	ED.panel = frame

	makeBtn(frame, pw - 88, 8, 80, "Выйти", function()
		RunConsoleCommand("jazz_reb_cs_editor")
	end)

	local sheet = vgui.Create("DPropertySheet", frame)
	sheet:SetPos(8, 36)
	sheet:SetSize(pw - 16, ph - 44)
	sheet.Paint = function(self, w, h) end

	local tabScene = buildSceneTab(sheet)
	local tabActors = buildActorsTab(sheet)
	local tabShots = buildShotsTab(sheet)
	local tabFlow = buildFlowTab(sheet)
	-- скрытая служебная вкладка не добавляется в sheet, но обязана быть его
	-- ребёнком: иначе каждый rebuild оставлял целое дерево контролов в worldpanel
	tabFlow:SetParent(sheet)
	tabFlow:SetVisible(false)

	sheet:AddSheet("Сцена", tabScene, nil)
	sheet:AddSheet("Актёры", tabActors, nil)
	sheet:AddSheet("Шоты", tabShots, nil)
	if activetabidx and sheet:GetItems()[activetabidx] then
		sheet:SetActiveTab(sheet:GetItems()[activetabidx].Tab)
	end
	styleSheetTabs(sheet)
	frame.sheet = sheet
	applyFontDeep(frame)
	-- вкладка Поток (ручная правка битов) снята с показа: таймлайн теперь
	-- единственный интерфейс монтажа, биты остаются внутренним форматом
	-- компиляции. buildFlowTab всё ещё строится — refreshFlowTab ходит
	-- в её контролы при обновлении панели, а невидимой она не мешает.

	frame.tabScene = tabScene
	frame.tabActors = tabActors
	frame.tabShots = tabShots
	frame.tabFlow = tabFlow

	Style.EnableWindowResize(frame, {
		minw = 360,
		minh = 360,
		maxw = maxw,
		maxh = maxh,
		margin = 7,
		onresize = function(fr)
			ED.panelw = math.Clamp(fr:GetWide(), 360, maxw)
			ED.panelh = math.Clamp(fr:GetTall(), 360, maxh)
			local fx, fy = fr:GetPos()
			ED.panelpos = { x = fx, y = fy }
			-- Перестроение откладываем на следующий кадр: callback стреляет
			-- из Think/mouse-release самого ресайзимого фрейма.
			timer.Simple(0, function()
				if ED.active then
					ED.BuildPanel()
					ED.RefreshPanel()
				end
			end)
		end,
	})

	-- move после resize: его обёртка снаружи и уступает краевым зонам.
	-- drag-зона — верхняя полоса окна (заголовок), snap к экрану и окнам
	Style.EnableWindowMove(frame, {
		zone = 30,
		onmove = function(fr)
			local fx, fy = fr:GetPos()
			ED.panelpos = { x = fx, y = fy }
		end,
	})

	if not IsValid(ED.toolbar) then ED.BuildToolbar() end
	if not IsValid(ED.timeline) then ED.BuildTimeline() end
	if IsValid(ED.aedpanel) then ED.aedpanel:MoveToFront() end

	return frame
end

function ED.RefreshPanel()
	local frame = ED.panel
	if not IsValid(frame) then return end
	if ED._inrefresh then return end
	ED._inrefresh = true
	refreshSceneTab(frame.tabScene)
	refreshActorsTab(frame.tabActors)
	refreshShotsTab(frame.tabShots)
	refreshFlowTab(frame.tabFlow)
	if IsValid(ED.toolbar) and ED.toolbar.refreshBtn then ED.toolbar.refreshBtn() end
	-- инспектор клипа тоже зависит от проекта: undo/загрузка/удаление
	-- дорожек и актёров могут обесценить выбранный клип или его поля
	if ED.RefreshTimeline then ED.RefreshTimeline() end
	ED._inrefresh = false
end

-- =============================================
-- верхняя шторка: выбор режима гизмо (блендер-стиль)
-- =============================================
-- плашка по центру верха экрана: кнопка открывает меню с режимами
-- перемещение/вращение/масштаб. Актуально для выбранного актёра.

local GIZMODES = {
	{ id = "move",   title = "Перемещение" },
	{ id = "rotate", title = "Вращение" },
	{ id = "scale",  title = "Масштаб" },
}

function ED.BuildToolbar()
	if IsValid(ED.toolbar) then ED.toolbar:Remove() end

	local tw, th = 260, 34
	local bar = vgui.Create("DPanel")
	bar.JazzRebEditorTag = true
	bar:SetSize(tw, th)
	local tpos = ED.toolbarpos
	bar:SetPos(tpos and tpos.x or ScrW() / 2 - tw / 2, tpos and tpos.y or 8)
	bar:MakePopup()
	bar:SetKeyboardInputEnabled(false)
	bar.Paint = function(self, w, h)
		Style.PaintPanel(w, h, Style.C.bg, 6)
	end
	ED.toolbar = bar

	-- вся плашка — drag-зона: кнопки и метки перехватывают свои клики сами
	Style.EnableWindowMove(bar, {
		zone = th,
		onmove = function(fr)
			local fx, fy = fr:GetPos()
			ED.toolbarpos = { x = fx, y = fy }
		end,
	})

	local lbl = vgui.Create("DLabel", bar)
	lbl:SetPos(10, 9)
	lbl:SetText("Гизмо:")
	Style.ApplyLabel(lbl)
	lbl:SizeToContents()

	local btn = vgui.Create("DButton", bar)
	btn:SetPos(64, 6)
	btn:SetSize(tw - 76, 20)
	Style.ApplyButton(btn)
	bar.modeBtn = btn

	local function modeTitle()
		for _, m in ipairs(GIZMODES) do
			if m.id == ED.gizmode then return m.title end
		end
		return ED.gizmode
	end

	local function refreshBtn()
		local sel = ED.selected and (" — " .. ED.selected) or ""
		btn:SetText(modeTitle() .. " ▾" .. sel)
	end
	bar.refreshBtn = refreshBtn
	refreshBtn()

	btn.DoClick = function()
		if not ED.selected then
			print("[Editor] сначала выбери актёра кликом в мире")
			return
		end
		local menu = DermaMenu()
		for _, m in ipairs(GIZMODES) do
			menu:AddOption(m.title, function()
				ED.gizmode = m.id
				refreshBtn()
			end)
		end
		Style.ApplyMenu(menu)
		menu:Open()
	end

	-- шторка убирается вместе с панелью
	function bar:Think()
		if not IsValid(ED.panel) then self:Remove() end
	end
end

-- =============================================
-- нижняя шторка: трек-таймлайн в духе CapCut
-- =============================================
-- Многострочный таймлайн: слева имена дорожек, справа инспектор клипа,
-- по центру полосы дорожек с цветными блоками клипов. Клик по пустому —
-- scrubbing playhead; клип тащится мышью по времени и между совместимыми
-- дорожками (kind/actor должны совпадать); правый край — растяжение
-- длительности. Delete удаляет выбранный клип. Выбранная дорожка — цель
-- кнопки «+ Клип». Все операции идут через ED.* API и накрыты undo.

local TOP_H = 40      -- транспортная строка кнопок
local RULER_H = 22    -- линейка времени
local LANE_X = 150    -- ширина колонки имён дорожек
local LANE_H = 30     -- высота дорожки
local INSP_W = 256    -- инспектор клипа справа
local LANE_END = 20   -- правый зазор полос (под скроллбар)
local SNAP = 0.05     -- шаг прилипания drag'а, сек

-- ширина рабочей зоны полос. Верхняя панель ещё содержит инспектор,
-- а canvas внутри scroll уже урезан на его ширину — вычитать INSP_W
-- второй раз нельзя, иначе ruler и клипы получают разные масштабы.
local function lanesPx(panel)
	local w = panel:GetWide()
	if panel == ED.timeline then w = w - INSP_W end
	return w - LANE_X - LANE_END
end

local function tlX(panel, t)
	return LANE_X + lanesPx(panel) * (t / ED.timelength)
end

local function tlTimeAt(panel, x)
	return math.max(0, (x - LANE_X) / lanesPx(panel) * ED.timelength)
end

local function laneAtY(y)
	return math.floor(y / LANE_H) + 1
end

-- цвета типов клипов: различимы с первого взгляда, как дорожки CapCut
local CLIP_COLORS = {
	anim = Style.TypeColors.green,
	playanim = Color(64, 200, 170),
	say = Style.TypeColors.pink,

	skin = Color(198, 115, 184),
	cam = Style.TypeColors.red,
	cammove = Style.TypeColors.orange,
	camfov = Style.TypeColors.yellow,
	snd = Color(93, 182, 234),
	bgm = Color(241, 163, 85),
	bgmstop = Style.TypeColors.brown,
	mapaction = Color(241, 220, 85),
	whitedoor = Color(240, 244, 255),
	wait = Color(88, 92, 110),
}

local CLIP_TYPE_NAMES = {
	anim = "Анимация: процедурная", playanim = "Анимация: базовая", say = "Реплика",
	skin = "Лицо", cam = "Камера", cammove = "Перелёт", camfov = "FOV",
	snd = "Звук", bgm = "Музыка", bgmstop = "Стоп музыки",
	mapaction = "Ивенты: действие", whitedoor = "Белая дверь", wait = "Пауза",
}

local function pathTail(p)
	p = tostring(p or "")
	local tail = string.match(p, "([^/\\]+)$")
	return tail or p
end

local function clipLabel(c)
	local t = c.type
	if t == "anim" then
		if c.ik then
			local n = c.keys and #c.keys or 0
			return "Проц IK" .. (n > 0 and (" " .. n .. "к") or "")
		end
		return "Проц: " .. tostring(c.seq or "?")
	end
	if t == "playanim" then
		return "Базовая: " .. tostring(c.seq or "?")
	end
	if t == "say" then
		local s = tostring(c.text or "")
		if s == "" then return "Реплика" end
		return "«" .. s .. "»"
	end
	if t == "cam" or t == "cammove" then
		return (t == "cammove" and c.chain and "≈ " or "") ..
			(CLIP_TYPE_NAMES[t] or t) .. ": " .. tostring(c.shot or "?")
	end
	if t == "camfov" then return "FOV " .. tostring(c.fov or 70) end
	if t == "skin" then return "Лицо " .. tostring(c.skin or 0) end
	if t == "snd" or t == "bgm" then
		if not c.path or c.path == "" then return CLIP_TYPE_NAMES[t] end
		return CLIP_TYPE_NAMES[t] .. ": " .. pathTail(c.path)
	end
	if t == "mapaction" then return "Ивенты: " .. tostring(c.action or "?") end
	if t == "whitedoor" then return "Дверь: " .. tostring(c.doorid or "?") end
	return CLIP_TYPE_NAMES[t] or tostring(t)
end

-- укорочение подписи под ширину блока: scissor-clip в vgui ненадёжен,
-- а пропорциональная оценка для коротких лейблов достаточна
local function fitText(s, maxw)
	if maxw < 14 then return "" end
	surface.SetFont(Style.FontSmall)
	local tw = surface.GetTextSize(s)
	if not tw or tw <= maxw then return s end
	local len = utf8.len(s) or #s
	local keep = math.max(1, math.floor(len * maxw / math.max(tw, 1)) - 1)
	return utf8.sub(s, 1, keep) .. "…"
end

local function snapT(t)
	return math.max(0, math.floor(t / SNAP + 0.5) * SNAP)
end

-- ---------- инспектор клипа (правая колонка) ----------

-- спецификация типо-полей инспектора; start/dur рисуются всегда
local function clipSpec(c)
	local t = c.type
	if t == "anim" or t == "playanim" then
		return {
			{ key = "seq", label = "Секвенция", kind = "text" },
			{ key = "rate", label = "rate", kind = "number" },
			{ key = "finishidle", label = "finishidle", kind = "text" },
		}
	elseif t == "say" then
		return { { key = "text", label = "Текст реплики", kind = "multiline" } }
	elseif t == "skin" then
		return { { key = "skin", label = "Лицо", kind = "facestep" } }
	elseif t == "cam" then
		return { { key = "shot", label = "Шот", kind = "shots" } }
	elseif t == "cammove" then
		return {
			{ key = "shot", label = "Шот", kind = "shots" },
			{ key = "ease", label = "ease", kind = "combo", values = { "inout", "in", "out", "linear" } },
		}
	elseif t == "camfov" then
		return { { key = "fov", label = "fov", kind = "number" } }
	elseif t == "snd" then
		return {
			{ key = "path", label = "Путь звука", kind = "text" },
			{ key = "vol", label = "Громкость", kind = "number" },
			{ key = "pitch", label = "Питч", kind = "number" },
		}
	elseif t == "bgm" then
		return {
			{ key = "path", label = "Путь музыки", kind = "text" },
			{ key = "vol", label = "Громкость", kind = "number" },
			{ key = "fadein", label = "fadein, с", kind = "number" },
		}
	elseif t == "bgmstop" then
		return { { key = "fadeout", label = "fadeout, с", kind = "number" } }
	elseif t == "mapaction" then
		return { { key = "action", label = "Действие (drop_machine_panel)", kind = "text" } }
	elseif t == "whitedoor" then
		local f = {
			{ key = "doorid", label = "ID двери", kind = "text" },
			{ key = "from", label = "от 0..1", kind = "number" },
			{ key = "to", label = "до 0..1", kind = "number" },
			{ key = "ease", label = "ease", kind = "combo", values = { "inout", "in", "out", "linear", "incubic", "outcubic" } },
			{ key = "scale", label = "масштаб ×", kind = "number" },
			{ key = "width", label = "ширина", kind = "number" },
			{ key = "height", label = "высота", kind = "number" },
			{ key = "thick", label = "толщина", kind = "number" },
			{ key = "clipradius", label = "радиус отсеч.", kind = "number" },
			{ key = "sndopen", label = "звук открытия", kind = "text" },
			{ key = "sndclose", label = "звук закрытия", kind = "text" },
			{ key = "sndhum", label = "гул (loop)", kind = "text" },
			{ key = "humvol", label = "громк. гула", kind = "number" },
			{ key = "room", label = "комната за дверью", kind = "check" },
		}
		if c.room then
			f[#f + 1] = { key = "roomw", label = "комната: ширина", kind = "number" }
			f[#f + 1] = { key = "roomd", label = "комната: глубина", kind = "number" }
			f[#f + 1] = { key = "roomh", label = "комната: высота", kind = "number" }
		end
		return f
	end
	return {}
end

local function shotList()
	local out = {}
	for n in pairs(ED.shots) do out[#out + 1] = n end
	table.sort(out)
	return out
end

-- перестройка содержимого инспектора под выбранный клип
local function buildInspector(insp)
	-- позиция скролла переживает перестройку — иначе чекбокс внизу длинного
	-- списка после клика улетал бы наверх. GetScroll положителен,
	-- OnVScroll-оффсет отрицателен — храним именно GetScroll.
	local oldscroll = insp.inscroll
	insp.scrollpos = IsValid(oldscroll) and oldscroll:GetVBar():GetScroll() or insp.scrollpos or 0
	insp:Clear()
	local W = INSP_W
	-- поля с кнопками у отдельных типов не влезают в панель — весь контент
	-- строится на канве внутри скролла (тот же паттерн, что у дорожек)
	local scroll = vgui.Create("DScrollPanel", insp)
	insp.inscroll = scroll
	scroll:SetPos(0, 0)
	scroll:SetSize(insp:GetWide(), insp:GetTall())
	Style.ApplyScrollPanel(scroll)
	local body = vgui.Create("DPanel", scroll)
	body:SetSize(INSP_W - 8, insp:GetTall())
	body.Paint = function() end
	local c, _, tr = ED.SelectedClip()

	local function ilabel(x, y, text, col)
		local l = vgui.Create("DLabel", body)
		l:SetPos(x, y)
		l:SetText(text)
		Style.ApplyLabel(l)
		l:SetTextColor(col or Style.C.textMuted)
		l:SizeToContents()
		return l
	end

	if not c then
		ilabel(10, 10, "Клип не выбран", Style.C.textHi)
		ilabel(10, 30, "Клик по блоку — выбор.")
		ilabel(10, 44, "Тяни блок — порядок в цепочке,")
		ilabel(10, 58, "вверх/вниз — на другую дорожку")
		ilabel(10, 72, "того же актёра/типа.")
		ilabel(10, 86, "Delete — удалить клип.")
		ilabel(10, 108, "Лайн играет цепочкой: следующий")
		ilabel(10, 122, "клип стартует по завершении")
		ilabel(10, 136, "предыдущего. Реплика живёт до")
		ilabel(10, 150, "клика игрока и держит барьер:")
		ilabel(10, 164, "всё, что позже неё на всех")
		ilabel(10, 178, "лайнах, ждёт её прочтения.")
		ilabel(10, 200, "Сцена кончается сама, когда")
		ilabel(10, 214, "кончилось последнее событие.")
		body:SetTall(232)
		-- диапазон скролла считается от канвы на следующий кадр —
		-- восстановление в том же кадре клампится в 0
		timer.Simple(0, function()
			if IsValid(scroll) and insp.scrollpos then scroll:GetVBar():SetScroll(insp.scrollpos) end
		end)
		return
	end

	local y = 6
	ilabel(10, y, (CLIP_TYPE_NAMES[c.type] or c.type) .. "  ·  " .. (tr and tr.name or "?"), Style.C.textHi)
	y = y + 20

	-- start/dur — общие поля любого клипа
	ilabel(10, y + 4, "старт, с")
	local es = vgui.Create("DTextEntry", body)
	es:SetPos(70, y) es:SetSize(60, 20)
	es:SetNumeric(true)
	es:SetText(string.format("%.2f", c.start or 0))
	Style.ApplyEntry(es)
	-- реактивная модель: реплика не имеет собственной длительности — живёт
	-- до прочтения игроком. Ширина блока на лайне — оценка по скорости
	-- печати (только ориентир), вручную не редактируется и ничего не таймит
	local isSay = c.type == "say"
	if isSay then
		c.dur = ED.EstimateSayDur(c.text or "", c.rate)
	end
	ilabel(138, y + 4, isSay and "оценка, с" or "длина, с")
	local ed = vgui.Create("DTextEntry", body)
	ed:SetPos(190, y) ed:SetSize(56, 20)
	ed:SetNumeric(true)
	ed:SetText(string.format("%.2f", c.dur or 0))
	Style.ApplyEntry(ed)
	if isSay then
		ed:SetEnabled(false)
		ed:SetTooltip("Реплика живёт до click-to-continue — это лишь оценка для раскладки")
	end
	y = y + 26

	-- undo для полей ввода: OnLoseFocus/OnEnter стреляют ДО записи в клип,
	-- поэтому UndoPush корректен — снапшот ещё не содержит правки. Пушим
	-- только когда значение реально меняется, иначе стек засоряется
	-- снапшотами без изменений от бессмысленных потерь фокуса.
	local function commitNumber(key, minv)
		return function(self)
			local n = tonumber(self:GetValue() or "")
			if n and c[key] ~= n then
				ED.UndoPush()
				c[key] = math.max(minv or -math.huge, n)
			end
		end
	end
	local function commitText(key)
		return function(self)
			local v = self:GetValue()
			local nv = v ~= "" and v or nil
			if c[key] ~= nv then
				ED.UndoPush()
				c[key] = nv
			end
		end
	end

	es.OnLoseFocus = commitNumber("start", 0)
	-- в цепочке правка длительности раздвигает хвост лайна
	local basedurcommit = commitNumber("dur", 0.05)
	ed.OnLoseFocus = function(self)
		basedurcommit(self)
		if ED.ChainMode() and tr then ED.ReflowLane(tr) ED.RefreshTimeline() end
	end
	es.OnEnter = es.OnLoseFocus
	ed.OnEnter = ed.OnLoseFocus

	local function ibtn(x, yy, w, text, fn)
		local b = vgui.Create("DButton", body)
		b:SetPos(x, yy)
		b:SetSize(w, 20)
		b:SetText(text)
		Style.ApplyButton(b)
		b.DoClick = fn
		return b
	end

	for _, f in ipairs(clipSpec(c)) do
		if f.kind == "multiline" then
			ilabel(10, y + 2, f.label)
			y = y + 16
			local e = vgui.Create("DTextEntry", body)
			e:SetPos(10, y) e:SetSize(W - 28, 56)
			e:SetMultiline(true)
			e:SetText(tostring(c[f.key] or ""))
			Style.ApplyEntry(e)
			if c.type == "say" and f.key == "text" then
				local basecommit = commitText(f.key)
				e.OnLoseFocus = function(self)
					basecommit(self)
					-- ширина реплики на лайне — производная текста: пересчёт оценки
					c.dur = ED.EstimateSayDur(c.text or "", c.rate)
					if ED.ChainMode() and tr then ED.ReflowLane(tr) ED.RefreshTimeline() end
				end
			else
				e.OnLoseFocus = commitText(f.key)
			end
			y = y + 62
		elseif f.kind == "combo" or f.kind == "shots" then
			ilabel(10, y + 4, f.label)
			local cb = vgui.Create("DComboBox", body)
			cb:SetPos(90, y) cb:SetSize(W - 108, 20)
			local vals = f.kind == "shots" and shotList() or f.values or {}
			for _, v in ipairs(vals) do cb:AddChoice(v) end
			cb:SetValue(tostring(c[f.key] or ""))
			Style.ApplyCombo(cb)
			cb.OnSelect = function(self, idx, val)
				if c[f.key] ~= val then
					ED.UndoPush()
					c[f.key] = val
				end
			end
			y = y + 24
		elseif f.kind == "check" then
			-- флаг-поле: та же рамочная галочка, что у «once» в шапке сцены
			ilabel(10, y + 4, f.label)
			local chk = vgui.Create("DCheckBoxLabel", body)
			chk:SetPos(90, y + 1)
			chk:SetText("")
			chk:SetWide(18)
			chk:SetChecked(c[f.key] and true or false)
			Style.ApplyCheckBoxLabel(chk)
			chk.OnChange = function(_, v)
				ED.UndoPush()
				c[f.key] = v or nil
				buildInspector(insp)
			end
			y = y + 24
		elseif f.kind == "facestep" then
			-- степпер лиц: лица котов зашиты в скины модели, флексов нет.
			-- стрелки листают с wraparound и применяют скин на живую энтити
			-- для превью; если playhead за клипом, EvaluateTracks при скрабе
			-- перезапишет по таймлайну — это корректно.
			ilabel(10, y + 4, f.label)
			local a = tr and tr.actor and ED.actors[tr.actor]
			local n = (a and IsValid(a.ent)) and math.max(a.ent:SkinCount() or 1, 1) or 1
			local cnt = ilabel(142, y + 4, tostring(c[f.key] or 0) .. " из " .. (n - 1), Style.C.textDim)
			local function stepFace(d)
				ED.UndoPush()
				c[f.key] = ((c[f.key] or 0) + d) % n
				if a and IsValid(a.ent) then a.ent:SetSkin(c[f.key]) end
				cnt:SetText(tostring(c[f.key]) .. " из " .. (n - 1))
				cnt:SizeToContents()
			end
			ibtn(90, y, 22, "<", function() stepFace(-1) end)
			ibtn(114, y, 22, ">", function() stepFace(1) end)
			y = y + 24
		else
			ilabel(10, y + 4, f.label)
			local e = vgui.Create("DTextEntry", body)
			e:SetPos(90, y) e:SetSize(W - 108, 20)
			if f.kind == "number" then e:SetNumeric(true) end
			e:SetText(c[f.key] ~= nil and tostring(c[f.key]) or "")
			Style.ApplyEntry(e)
			if f.kind == "number" then
				e.OnLoseFocus = commitNumber(f.key)
			else
				e.OnLoseFocus = commitText(f.key)
			end
			e.OnEnter = e.OnLoseFocus
			-- плей-аним: длина блока держится равной длине проигрыша —
			-- смена секвенции или rate пересчитывает dur и раздвигает лайн
			if c.type == "playanim" and (f.key == "seq" or f.key == "rate") then
				local basecommit = e.OnLoseFocus
				e.OnLoseFocus = function(self)
					basecommit(self)
					local a = tr and tr.actor and ED.actors[tr.actor]
					local sid = a and IsValid(a.ent) and a.ent:LookupSequence(c.seq) or -1
					local sd = sid >= 0 and a.ent:SequenceDuration(sid) or 0
					if sd and sd > 0 then
						c.dur = math.max(sd / math.max(c.rate or 1, 0.01), 0.05)
						if ED.ChainMode() and tr then ED.ReflowLane(tr) ED.RefreshTimeline() end
						buildInspector(insp)
					end
				end
				e.OnEnter = e.OnLoseFocus
			end
			y = y + 24
		end
	end

	-- бесшовная цепь: подряд идущие скреплённые перелёты собираются в один
	-- сплайн-пролёт без остановок на стыках (cl_tracks EvalBakedSpline)
	if c.type == "cammove" then
		ibtn(10, y, W - 28, (c.chain and "☑" or "☐") .. " Бесшовный (цепочка)", function()
			ED.UndoPush()
			c.chain = not c.chain or nil
			buildInspector(insp)
			if ED.RefreshTimeline then ED.RefreshTimeline() end
		end)
		y = y + 24
		ilabel(10, y, "2+ подряд скреплённых = один пролёт", Style.C.textDim)
		y = y + 16
	end

	-- anim-клип — вход в keyframe-редактор анимации (Blender-style)
	if c.type == "anim" then
		local nkeys = #(c.keys or {})
		ibtn(10, y, W - 28, "◆ Редактор анимации (" .. nkeys .. " ключ.)", function()
			ED.OpenAnimEditor(tr.id, c.id)
		end)
		y = y + 24
	end
	if c.type == "anim" or c.type == "playanim" then
		-- тумблер «крутить до конца диалога»: анимация лупится, пока игрок
		-- не прочитает ближайшую реплику, затем актёр вернётся в стойку
		ibtn(10, y, W - 28, (c.loopdialog and "☑" or "☐") .. " Крутить до конца диалога", function()
			ED.UndoPush()
			c.loopdialog = not c.loopdialog or nil
			buildInspector(insp)
		end)
		y = y + 24
	end

	-- белая дверь: захват позы прицелом и переключатели флагов эффекта —
	-- тумблеры повторяют паттерн loopdialog выше
	if c.type == "whitedoor" then
		ilabel(10, y, "Слеб двигается гизмо — как актёр")
		y = y + 18
		ibtn(10, y, W - 28, "◎ Поза двери — с прицела", function()
			ED.UndoPush()
			local trc = ED.EyeTrace and ED.EyeTrace()
			c.pos = (trc and trc.Hit) and trc.HitPos or Vector(ED.campos or vector_origin)
			c.ang = Angle(0, (ED.camang or Angle(0, 0, 0)).y + 180, 0)
			if ED.RefreshTimeline then ED.RefreshTimeline() end
		end)
		y = y + 24
		ibtn(10, y, W - 28, (c.flip and "☑" or "☐") .. " Обратная сторона света", function()
			ED.UndoPush()
			c.flip = not c.flip or nil
			buildInspector(insp)
		end)
		y = y + 24
		ibtn(10, y, W - 28, ((c.light ~= false) and "☑" or "☐") .. " Динамический свет", function()
			ED.UndoPush()
			c.light = (c.light == false) and true or false
			buildInspector(insp)
		end)
		y = y + 24
		ibtn(10, y, W - 28, (c.noclip and "☐" or "☑") .. " Отсекать актёров в проёме", function()
			ED.UndoPush()
			c.noclip = not c.noclip or nil
			buildInspector(insp)
		end)
		y = y + 24
	end

	y = y + 6
	ibtn(10, y, 110, "Дублировать", function()
		ED.UndoPush()
		local nc = table.Copy(c)
		nc.id = ED.nextclipid
		ED.nextclipid = ED.nextclipid + 1
		nc.start = (c.start or 0) + (c.dur or 1)
		tr.clips[#tr.clips + 1] = nc
		ED.selclip = { track = tr.id, clip = nc.id }
		buildInspector(insp)
	end)
	ibtn(126, y, 110, "Удалить клип", function()
		ED.UndoPush()
		ED.DeleteClip(tr.id, c.id)
		buildInspector(insp)
	end)
	body:SetTall(y + 30)
	-- диапазон скролла считается от канвы на следующий кадр —
	-- восстановление в том же кадре клампится в 0
	timer.Simple(0, function()
		if IsValid(scroll) and insp.scrollpos then scroll:GetVBar():SetScroll(insp.scrollpos) end
	end)
end

function ED.RefreshTimeline()
	if IsValid(ED.timeline) and IsValid(ED.timeline.insp) then
		buildInspector(ED.timeline.insp)
	end
end

-- ---------- построение нижней панели ----------

function ED.BuildTimeline()
	if IsValid(ED.timeline) then ED.timeline:Remove() end

	local sw, sh = ScrW(), ScrH()
	-- См. главную панель выше: таймлайн содержит поля инспектора,
	-- поэтому его корень тоже обязан быть EditablePanel, а не DPanel.
	local tl = vgui.Create("EditablePanel")
	tl.JazzRebEditorTag = true
	local tsz = ED.timelinesize
	local tpos = ED.timelinepos
	local tw2 = tsz and tsz.w or sw
	local th2 = tsz and tsz.h or TL_H
	tl:SetSize(tw2, th2)
	tl:SetPos(tpos and tpos.x or 0, tpos and tpos.y or sh - th2)
	tl:MakePopup()
	-- keyboard input обязателен: без него текстовые поля инспектора
	-- не получают фокус по клику и печать мертва (урок M4).
	-- камера редактора защищена сторожком typingInField на своей стороне.
	tl:SetKeyboardInputEnabled(true)
	tl:SetMouseInputEnabled(true)
	ED.timeline = tl

	-- ресайз за края + drag за транспортную строку; внутренний лейаут
	-- таймлайна и так считает всё от w/h панели — живой ресайз работает
	Style.EnableWindowResize(tl, {
		minw = 400,
		minh = 140,
		margin = 6,
		onresize = function(fr)
			local fx, fy = fr:GetPos()
			ED.timelinesize = { w = fr:GetWide(), h = fr:GetTall() }
			ED.timelinepos = { x = fx, y = fy }
		end,
	})
	Style.EnableWindowMove(tl, {
		zone = TOP_H,
		onmove = function(fr)
			local fx, fy = fr:GetPos()
			ED.timelinepos = { x = fx, y = fy }
		end,
	})

	-- ---------- линейка + playhead-маркер (верх панели) ----------
	tl.Paint = function(self, w, h)
		Style.Rect(0, 0, w, h, Style.C.bg, 0, 8, 8, 0, 0)
		Style.Outline(0, 0, w, h, Style.C.outlinePanel, 1)
		surface.SetDrawColor(Style.C.input)
		surface.DrawRect(0, TOP_H, w - INSP_W, RULER_H)

		-- линейка времени: мелкие деления каждую секунду, крупные+числа каждые 5
		local ry = TOP_H
		for t = 0, ED.timelength do
			local x = tlX(self, t)
			if x > w - INSP_W - 4 then break end
			local big = (t % 5 == 0)
			surface.SetDrawColor(big and Style.C.textDim or Style.C.grid)
			surface.DrawLine(x, ry + (big and 2 or 10), x, ry + RULER_H - 2)
			if big then
				draw.SimpleText(t .. "s", Style.FontSmall, x + 3, ry + 3, Style.C.textDim)
			end
		end
		surface.SetDrawColor(Style.C.outlineDark)
		surface.DrawLine(LANE_X, ry + RULER_H - 1, w - INSP_W - 4, ry + RULER_H - 1)

		-- маркер playhead на линейке (сама линия — в canvas поверх клипов)
		local px = tlX(self, ED.playhead)
		draw.NoTexture()
		surface.SetDrawColor(Style.C.playhead)
		surface.DrawPoly({
			{ x = px - 6, y = ry }, { x = px + 6, y = ry }, { x = px, y = ry + 8 },
		})

		-- метка времени и состояние справа от транспорта, не под кнопками
		draw.SimpleText(string.format("%.2f / %.0fs%s", ED.playhead, ED.timelength, ED.playing and " ▶" or ""),
			Style.FontSmall, 604, 13, Style.C.text)
	end

	-- scrubbing по линейке: клик/драг в зоне ruler над скроллом
	tl.OnMousePressed = function(self, mc)
		if mc ~= MOUSE_LEFT then return end
		local x, y = self:CursorPos()
		if y < TOP_H or y > TOP_H + RULER_H + 4 then return end
		if x < LANE_X or x > self:GetWide() - INSP_W then return end
		ED.ScrubTo(math.min(tlTimeAt(self, x), ED.timelength))
		self.rulerscrub = true
	end
	tl.OnMouseReleased = function(self, mc)
		if mc == MOUSE_LEFT then self.rulerscrub = false end
	end

	-- ---------- скролл дорожек ----------
	local scroll = vgui.Create("DScrollPanel", tl)
	scroll:SetPos(0, TOP_H + RULER_H)
	scroll:SetSize(sw - INSP_W, TL_H - TOP_H - RULER_H)
	Style.ApplyScrollPanel(scroll)
	tl.scroll = scroll

	local canvas = vgui.Create("DPanel", scroll)
	canvas:SetMouseInputEnabled(true)
	tl.canvas = canvas

	-- ширина блока на экране: в режиме цепочки блок занимает весь свой
	-- слот (минимум 1с — комфортная цель для мыши), в свободном — свой dur
	local function clipW(c)
		if ED.ChainMode() then return ED.ClipEffDur(c) end
		return math.max(c.dur or 0, 0)
	end

	-- содержимое дорожек рисуем одним проходом в paint канвы
	canvas.Paint = function(self, w, h)
		-- колонка имён дорожек
		surface.SetDrawColor(Style.C.input)
		surface.DrawRect(0, 0, LANE_X, h)
		surface.SetDrawColor(Style.C.outlineDark)
		surface.DrawLine(LANE_X, 0, LANE_X, h)

		-- полосы дорожек + имена
		for i, tr in ipairs(ED.tracks) do
			local y = (i - 1) * LANE_H
			local selected = (tr.id == ED.seltrack)
			if selected then
				surface.SetDrawColor(Style.C.selectedSoft)
			elseif i % 2 == 0 then
				surface.SetDrawColor(Style.C.channelAlt)
			else
				surface.SetDrawColor(Color(0, 0, 0, 22))
			end
			surface.DrawRect(LANE_X + 1, y, w - LANE_X - LANE_END, LANE_H - 2)
			-- сетка-секундомер: лёгкие вертикали каждую секунду
			for tt = 1, ED.timelength do
				local gx = tlX(self, tt)
				if gx > w - LANE_END then break end
				surface.SetDrawColor(Style.C.gridLine)
				surface.DrawLine(gx, y, gx, y + LANE_H - 2)
			end
			local namecol = selected and Style.C.textHi or Style.C.textMuted
			draw.SimpleText(fitText(tostring(tr.name or "?"), LANE_X - 12), Style.FontSmall, 6, y + 3, namecol)
			local sub = tr.kind == "actor" and "актёр" or tr.kind == "camera" and "камера" or "звук"
			draw.SimpleText(sub, Style.FontSmall, 6, y + 16, Style.C.textDim)
		end

		-- подсветка целевой дорожки при переносе клипа
		local drag = self.drag
		if drag and drag.hovertrack then
			for i, tr in ipairs(ED.tracks) do
				if tr == drag.hovertrack then
					surface.SetDrawColor(Style.C.selectedSoft)
					surface.DrawRect(LANE_X + 1, (i - 1) * LANE_H, w - LANE_X - LANE_END, LANE_H - 2)
				end
			end
		end

		-- клипы
		-- конфликт: клипы ОДНОГО типа ОДНОГО актёра на РАЗНЫХ дорожках
		-- пересекаются по времени — на скелете физически играет только один,
		-- второй молча глушится (репорт 2026-12-08). Показываем красным.
		local CONFLICT_TYPES = { anim = true, playanim = true }
		local function clipConflict(tr, c)
			if not CONFLICT_TYPES[c.type] or tr.kind ~= "actor" then return false end
			local s0, e0 = c.start or 0, (c.start or 0) + clipW(c)
			for _, tr2 in ipairs(ED.tracks) do
				if tr2 ~= tr and tr2.kind == "actor" and tr2.actor == tr.actor then
					for _, c2 in ipairs(tr2.clips) do
						if CONFLICT_TYPES[c2.type] then
							local s1, e1 = c2.start or 0, (c2.start or 0) + clipW(c2)
							if s0 < e1 and s1 < e0 then return true end
						end
					end
				end
			end
			return false
		end
		for i, tr in ipairs(ED.tracks) do
			local y = (i - 1) * LANE_H
			for _, c in ipairs(tr.clips) do
				local x0 = tlX(self, c.start or 0)
				local x1 = tlX(self, (c.start or 0) + clipW(c))
				if x1 - x0 < 7 then x1 = x0 + 7 end
				local col = CLIP_COLORS[c.type] or Color(120, 120, 120)
				Style.Rect(x0, y + 2, x1 - x0, LANE_H - 6, col, 3)
				-- ручка растяжения: правый край светлее
				surface.SetDrawColor(255, 255, 255, 42)
				surface.DrawRect(x1 - 5, y + 2, 5, LANE_H - 6)
				-- бесшовная цепь: бирюзовая полоса по низу блока, у соседних
				-- скреплённых полосы сливаются в одну — читается как цепь
				if c.type == "cammove" and c.chain then
					surface.SetDrawColor(90, 220, 235, 235)
					surface.DrawRect(x0, y + LANE_H - 9, x1 - x0, 3)
				end
				if clipConflict(tr, c) then
					surface.SetDrawColor(255, 60, 50, 235)
					surface.DrawOutlinedRect(x0 - 1, y + 1, x1 - x0 + 2, LANE_H - 4, 2)
					draw.SimpleText("!", Style.FontSmall, x1 - 12, y + 4, Color(255, 60, 50))
				end
				if ED.selclip and ED.selclip.clip == c.id then
					surface.SetDrawColor(Style.C.selected)
					surface.DrawOutlinedRect(x0 - 1, y + 1, x1 - x0 + 2, LANE_H - 4, 1)
				end
				draw.SimpleText(fitText(clipLabel(c), x1 - x0 - 10), Style.FontSmall,
					x0 + 4, y + (LANE_H - 4) / 2 - 6, Style.C.textHi)
			end
		end

		-- playhead поверх клипов на всю высоту дорожек
		local px = tlX(self, ED.playhead)
		surface.SetDrawColor(Style.C.playhead)
		surface.DrawRect(px - 1, 0, 2, h)
	end

	-- hit-test клипа на дорожке: возвращает клип и режим захвата
	local function clipHitTest(self, tr, x)
		for i = #tr.clips, 1, -1 do
			local c = tr.clips[i]
			local x0 = tlX(self, c.start or 0)
			local x1 = tlX(self, (c.start or 0) + clipW(c))
			if x1 - x0 < 7 then x1 = x0 + 7 end
			if x >= x0 and x <= x1 then
				-- реплику ресайзить нельзя: у неё нет собственной длительности,
				-- ширина — производная оценка от текста
				local resize = c.type ~= "say" and (x1 - x) <= 7 and (x1 - x0) > 12
				return c, resize
			end
		end
		return nil, false
	end

	-- завершение drag'а: перенос на другую дорожку применяется здесь,
	-- а в режиме цепочки — ещё и переупорядочивание с перекладкой вплотную
	local function finishDrag()
		local drag = canvas.drag
		if not drag then return end
		canvas.drag = nil
		if drag.mode == "move" and drag.moved then
			local c = drag.clip
			local targettrack = drag.track
			if drag.hovertrack then
				for i, oc in ipairs(drag.track.clips) do
					if oc == c then table.remove(drag.track.clips, i) break end
				end
				table.insert(drag.hovertrack.clips, c)
				ED.seltrack = drag.hovertrack.id
				ED.selclip = { track = drag.hovertrack.id, clip = c.id }
				targettrack = drag.hovertrack
			end
			if ED.ChainMode() then
				-- во время драга блок летал свободно, а остальные стояли
				-- вплотную: место в цепочке — это то, куда его притащили
				-- относительно соседей. Сортировка по start восстанавливает
				-- порядок, reflow раскладывает без зазоров
				table.sort(targettrack.clips, function(a, b)
					if (a.start or 0) ~= (b.start or 0) then return (a.start or 0) < (b.start or 0) end
					return (a.id or 0) < (b.id or 0)
				end)
				ED.ReflowLane(targettrack)
				if targettrack ~= drag.track then ED.ReflowLane(drag.track) end
			end
			if drag.hovertrack or ED.ChainMode() then ED.RefreshTimeline() end
		end
	end

	canvas.OnMousePressed = function(self, mc)
		if mc ~= MOUSE_LEFT then return end
		local x, y = self:CursorPos()
		local li = laneAtY(y)
		local tr = ED.tracks[li]
		if x < LANE_X then
			-- колонка имён: выбор дорожки
			if tr then
				ED.seltrack = tr.id
				ED.selclip = nil
				ED.RefreshTimeline()
			end
			return
		end
		local t = tlTimeAt(self, x)
		if tr then
			local c, resize = clipHitTest(self, tr, x)
			if c then
				-- double-click по anim-клипу открывает keyframe-редактор;
				-- drag при этом не стартует, чтобы блок не дёргался
				if c.type == "anim" and not resize then
					local now = CurTime()
					if self._lastclipclick and self._lastclipclick.clip == c.id and now - self._lastclipclick.t < 0.4 then
						self._lastclipclick = nil
						ED.seltrack = tr.id
						ED.selclip = { track = tr.id, clip = c.id }
						ED.RefreshTimeline()
						ED.OpenAnimEditor(tr.id, c.id)
						return
					end
					self._lastclipclick = { clip = c.id, t = now }
				end
				ED.seltrack = tr.id
				ED.selclip = { track = tr.id, clip = c.id }
				ED.RefreshTimeline()
				self.drag = {
					mode = resize and "resize" or "move",
					track = tr, clip = c,
					offdt = t - (c.start or 0),
					tl0 = ED.timelength,
					moved = false, undopushed = false,
				}
				return
			end
		end
		-- пустое место — scrubbing
		self.drag = { mode = "scrub", tl0 = ED.timelength }
		ED.ScrubTo(math.min(t, ED.timelength))
	end

	canvas.OnMouseReleased = function(self, mc)
		if mc == MOUSE_LEFT then finishDrag() end
	end

	-- ---------- транспортная строка ----------
	local function tbtn(x, y, w, text, fn)
		local b = vgui.Create("DButton", tl)
		b:SetPos(x, y)
		b:SetSize(w, 20)
		b:SetText(text)
		Style.ApplyButton(b)
		b.DoClick = fn
		return b
	end

	tbtn(6, 10, 28, "◀", function()
		ED.playing = false
		ED.playhead = 0
		ED.EvaluateTracks(0)
	end)
	tbtn(38, 10, 44, "▶/⏸", function()
		ED.TimelinePlay()
	end)

	local loopbtn = tbtn(88, 10, 52, "Луп", function()
		ED.loopplayback = not ED.loopplayback
	end)
	loopbtn:SetTooltip("Повторять сцену по кругу")
	loopbtn.Paint = function(self, ww, hh)
		Style.PaintButton(self, ww, hh, { active = function() return ED.loopplayback end })
	end

	-- тумблер цепочки: блоки лайна упираются друг в друга, зазоров нет —
	-- порядок в цепочке и есть единственная правда лайна. Выключение —
	-- свободное размещение для ручной подгонки барьеров между лайнами
	local chainbtn = tbtn(146, 10, 46, "Цепь", function()
		ED.UndoPush()
		ED.chainmode = not ED.ChainMode()
		if ED.ChainMode() then ED.ReflowAllLanes() end
		ED.RefreshTimeline()
	end)
	chainbtn:SetTooltip("Цепочка: блоки упираются друг в друга, паузы — явными блоками. Выкл — свободное размещение")
	chainbtn.Paint = function(self, ww, hh)
		Style.PaintButton(self, ww, hh, { active = function() return ED.ChainMode() end })
	end

	local bx = 196
	tbtn(bx, 10, 62, "+ Клип", function()
		local tr = ED.TrackById(ED.seltrack)
		if not tr then print("[Editor] выбери дорожку кликом по её имени слева") return end
		local menu = DermaMenu()
		for _, ctype in ipairs(ED.TrackClipTypes[tr.kind] or {}) do
			menu:AddOption(CLIP_TYPE_NAMES[ctype] or ctype, function()
				ED.UndoPush()
				local c, err = ED.AddClip(tr.id, ctype, ED.playhead)
				if not c then print("[Editor] " .. tostring(err)) return end
				ED.RefreshTimeline()
			end)
		end
		Style.ApplyMenu(menu)
		menu:Open()
	end)
	bx = bx + 66
	tbtn(bx, 10, 82, "+ Дорожка", function()
		local menu = DermaMenu()
		for name in pairs(ED.actors) do
			menu:AddOption("Линия актёра: " .. name, function()
				ED.UndoPush()
				-- имя = имя актёра без нумерации: линии одного актёра
				-- называются одинаково и стакаются группой (см. AddTrack)
				ED.AddTrack("actor", name)
				ED.RefreshTimeline()
			end)
		end
		menu:AddOption("Камера", function()
			ED.UndoPush()
			ED.AddTrack("camera")
			ED.RefreshTimeline()
		end)
		menu:AddOption("Звук", function()
			ED.UndoPush()
			ED.AddTrack("audio")
			ED.RefreshTimeline()
		end)
		menu:AddOption("Ивенты", function()
			ED.UndoPush()
			ED.AddTrack("map")
			ED.RefreshTimeline()
		end)
		Style.ApplyMenu(menu)
		menu:Open()
	end)
	bx = bx + 86
	tbtn(bx, 10, 60, "Дубль", function()
		if not ED.seltrack then print("[Editor] выбери дорожку") return end
		ED.UndoPush()
		ED.DuplicateTrack(ED.seltrack)
		ED.RefreshTimeline()
	end)
	bx = bx + 64
	tbtn(bx, 10, 24, "−", function()
		ED.timelength = math.max(5, ED.timelength - 5)
	end)
	bx = bx + 28
	tbtn(bx, 10, 24, "+", function()
		ED.timelength = ED.timelength + 5
	end)
	bx = bx + 28
	tbtn(bx, 10, 30, "⤢", function()
		ED.timelength = math.max(10, math.ceil(ED.TimelineEnd() + 2))
	end)

	-- ---------- инспектор клипа справа ----------
	local insp = vgui.Create("DPanel", tl)
	insp:SetPos(sw - INSP_W + 4, 2)
	insp:SetSize(INSP_W - 8, TL_H - 4)
	insp.Paint = function(self, w, h)
		Style.PaintPanel(w, h, Style.C.panel)
	end
	tl.insp = insp
	buildInspector(insp)

	-- ---------- тик: drag, хоткеи, размеры ----------
	tl.Think = function(self)
		if not IsValid(ED.panel) then self:Remove() return end

		-- синк размеров скролла/канвы с шириной экрана и числом дорожек
		local w = self:GetWide()
		if IsValid(self.insp) then
			local ix, iy = self.insp:GetPos()
			if ix ~= w - INSP_W + 4 then self.insp:SetPos(w - INSP_W + 4, 2) end
		end
		if IsValid(self.scroll) and self.scroll:GetWide() ~= w - INSP_W then
			self.scroll:SetWide(w - INSP_W)
		end
		if IsValid(self.canvas) then
			local needh = math.max(#ED.tracks * LANE_H + 30, self.scroll:GetTall())
			if self.canvas:GetWide() ~= w - INSP_W or self.canvas:GetTall() ~= needh then
				self.canvas:SetSize(w - INSP_W, needh)
			end
		end

		-- scrub по линейке
		if self.rulerscrub then
			if input.IsMouseDown(MOUSE_LEFT) then
				local x = self:CursorPos()
				ED.ScrubTo(math.min(tlTimeAt(self, x), ED.timelength))
			else
				self.rulerscrub = false
			end
		end

		-- drag внутри канвы. Release над другой панелью может не дойти —
		-- та же страховка input.IsMouseDown, что у гизмо-редактора.
		local drag = self.canvas.drag
		if drag then
			if not input.IsMouseDown(MOUSE_LEFT) then
				finishDrag()
			else
				local x, y = self.canvas:CursorPos()
				-- без клампа в timelength: клип можно тянуть за правый край,
				-- но система координат drag'а фиксируется на стартовой шкале,
				-- иначе рост timelength сам разгоняет курсорное время каждый кадр
				local dragtl = drag.tl0 or ED.timelength
				local t = math.max(0, (x - LANE_X) / lanesPx(self.canvas) * dragtl)
				if drag.mode == "scrub" then
					ED.ScrubTo(t)
				elseif drag.mode == "move" then
					local ns = snapT(t - drag.offdt)
					if math.abs(ns - (drag.clip.start or 0)) > 0.0001 then
						if not drag.undopushed then ED.UndoPush() drag.undopushed = true end
						drag.clip.start = ns
						drag.moved = true
					end
					-- доращивание шкалы: клип, вытянутый за край, не упирается
					-- в потолок — timelength следует за контентом с запасом
					local endt = (drag.clip.start or 0) + (drag.clip.dur or 0)
					if endt > ED.timelength then ED.timelength = math.ceil(endt + 2) end
					-- вертикальный перенос: совместимость kind/actor,
					-- несовместимая цель просто не засчитывается.
					-- пуш при первом появлении цели тоже: чисто вертикальный
					-- перенос не трогает start, и без этого пуша undo
					-- переноса не существовало бы вовсе
					local target = ED.tracks[laneAtY(y)]
					drag.hovertrack = nil
					if target and target ~= drag.track then
						local okkind = target.kind == drag.track.kind
						local okactor = target.kind ~= "actor" or target.actor == drag.track.actor
						if okkind and okactor then
							drag.hovertrack = target
							if not drag.undopushed then ED.UndoPush() drag.undopushed = true end
							drag.moved = true
						end
					end
				elseif drag.mode == "resize" then
					-- пол минимума унифицирован с инспектором: 0.05с, короче
					-- уже бессмысленно — шаг снапа тот же. Секунда и меньше —
					-- запросто; потолка нет, шкала дорастает следом
					local nd = math.max(0.05, snapT(t - (drag.clip.start or 0)))
					if math.abs(nd - (drag.clip.dur or 0)) > 0.0001 then
						if not drag.undopushed then ED.UndoPush() drag.undopushed = true end
						drag.clip.dur = nd
						drag.moved = true
						-- в цепочке растяжение блока раздвигает хвост лайна вживую
						if ED.ChainMode() then ED.ReflowLane(drag.track) end
					end
					local endt = (drag.clip.start or 0) + nd
					if endt > ED.timelength then ED.timelength = math.ceil(endt + 2) end
				end
			end
		end

		-- Delete удаляет выбранный клип; в редакторе анимации с выбранным
		-- ключом приоритет у удаления ключа — клип при этом не трогается
		if input.IsKeyDown(KEY_DELETE) and not (ED.TypingInField and ED.TypingInField()) then
			if not self._delheld then
				self._delheld = true
				if ED.AnimEditorOpen and ED.AnimEditorOpen() and ED.aed and ED.aed.selkey then
					ED.AnimEditorDeleteKey()
				elseif ED.selclip then
					ED.UndoPush()
					ED.DeleteClip(ED.selclip.track, ED.selclip.clip)
					ED.RefreshTimeline()
				elseif ED.seltrack then
					-- ни ключ, ни клип — удаляем выбранную дорожку целиком
					ED.UndoPush()
					ED.DeleteTrack(ED.seltrack)
					ED.RefreshTimeline()
				else
					-- ключей/клипов не выбрано — Delete работает по актёрам
					-- сцены (блендер: X удаляет выделенное). Вся выборка разом,
					-- один undo-шаг на всю пачку.
					local victims = ED.SelActors and ED.SelActors() or {}
					if #victims > 0 then
						ED.UndoPush()
						for _, name in ipairs(victims) do ED.DeleteActor(name) end
						ED.selactors = {}
						ED.selected = nil
						if ED.RefreshTimeline then ED.RefreshTimeline() end
						if ED.RefreshPanel then ED.RefreshPanel() end
						print("[Editor] удалено актёров: " .. #victims)
					end
				end
			end
		else
			self._delheld = false
		end
	end

	return tl
end
