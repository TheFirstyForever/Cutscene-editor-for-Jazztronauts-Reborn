JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}

JazzReb.Cutscene.RNDX = JazzReb.Cutscene.RNDX or include("jazz_reb_cutscene/rndx_vendor.lua")

local RNDXLIB = JazzReb.Cutscene.RNDX
local Style = {}
JazzReb.Cutscene.EditorStyle = Style
-- версия нужна обёрткам VGUI: guard вида «уже пропатчено» после hot reload
-- навсегда оставлял бы живые панели на старых замыканиях
JazzReb.Cutscene.EditorStyleVersion = (JazzReb.Cutscene.EditorStyleVersion or 0) + 1
Style.Version = JazzReb.Cutscene.EditorStyleVersion

Style.Font = "JazzRebCS_Blender"
Style.FontBold = "JazzRebCS_BlenderBold"
Style.FontSmall = "JazzRebCS_BlenderSmall"

JazzReb.CreateFontOnce(Style.Font, {
	font = "Inter",
	size = 15,
	weight = 500,
	antialias = true,
	extended = true,
})

JazzReb.CreateFontOnce(Style.FontBold, {
	font = "Inter SemiBold",
	size = 15,
	weight = 600,
	antialias = true,
	extended = true,
})

JazzReb.CreateFontOnce(Style.FontSmall, {
	font = "Inter",
	size = 13,
	weight = 500,
	antialias = true,
	extended = true,
})

Style.Unit = 20
Style.RadiusControl = 4
Style.RadiusPanel = 8

Style.C = {
	bg = Color(48, 48, 48, 255),
	panel = Color(61, 61, 61, 255),
	panelSub = Color(0, 0, 0, 31),
	popup = Color(24, 24, 24, 255),
	header = Color(48, 48, 48, 255),
	outline = Color(61, 61, 61, 255),
	outlinePanel = Color(255, 255, 255, 17),
	outlineDark = Color(29, 29, 29, 255),
	emboss = Color(0, 0, 0, 38),
	control = Color(84, 84, 84, 255),
	controlHover = Color(103, 103, 103, 255),
	controlDown = Color(64, 64, 64, 255),
	controlDisabled = Color(84, 84, 84, 128),
	selected = Color(71, 114, 179, 255),
	selectedSoft = Color(71, 114, 179, 90),
	input = Color(29, 29, 29, 255),
	inputActive = Color(24, 24, 24, 255),
	text = Color(230, 230, 230, 255),
	textHi = Color(255, 255, 255, 255),
	textMuted = Color(166, 166, 166, 255),
	textDim = Color(153, 153, 153, 255),
	textCursor = Color(113, 168, 255, 255),
	textSelection = Color(71, 114, 179, 128),
	grid = Color(22, 22, 22, 255),
	gridLine = Color(255, 255, 255, 8),
	channel = Color(25, 78, 128, 128),
	channelSub = Color(15, 44, 77, 128),
	channelAlt = Color(255, 255, 255, 10),
	channelSelected = Color(96, 192, 64, 68),
	playhead = Color(71, 114, 179, 255),
	keyframe = Color(191, 191, 191, 255),
	keyframeSelected = Color(255, 190, 51, 255),
	keyframeBreakdown = Color(179, 219, 232, 255),
	keyframeExtreme = Color(232, 179, 204, 255),
	keyframeJitter = Color(148, 229, 117, 255),
	keyBorder = Color(0, 0, 0, 255),
	longKey = Color(255, 255, 255, 31),
	longKeySelected = Color(255, 140, 0, 153),
	warnChanged = Color(210, 100, 0, 255),
	danger = Color(171, 60, 72, 255),
	warning = Color(230, 156, 123, 255),
	success = Color(148, 229, 117, 255),
}

Style.TypeColors = {
	red = Color(226, 96, 91, 255),
	orange = Color(241, 163, 85, 255),
	yellow = Color(241, 220, 85, 255),
	green = Color(123, 204, 123, 255),
	cyan = Color(93, 182, 234, 255),
	purple = Color(141, 89, 218, 255),
	pink = Color(198, 115, 184, 255),
	brown = Color(122, 84, 65, 255),
}

function Style.HoverColor(col, isText)
	local h, s, l = ColorToHSL(col)
	local out = HSLToColor(h, math.Clamp(s * 1.15, 0, 1), math.Clamp(l * (isText and 1.25 or 1.2), 0, 1))
	out.a = col.a
	return out
end

function Style.DisabledColor(col)
	return Color(col.r, col.g, col.b, math.floor(col.a * 0.5))
end

function Style.Rect(x, y, w, h, col, radius, tl, tr, bl, br)
	local b = RNDXLIB().Rect(x, y, w, h)
	if tl ~= nil or tr ~= nil or bl ~= nil or br ~= nil then
		b:Radii(tl or 0, tr or 0, bl or 0, br or 0)
	else
		b:Rad(radius or 0)
	end
	b:Color(col):Draw()
end

function Style.Outline(x, y, w, h, col, thick)
	surface.SetDrawColor(col or Style.C.outline)
	surface.DrawOutlinedRect(x, y, w, h, thick or 1)
end

function Style.PaintPanel(w, h, fill, radius)
	Style.Rect(0, 0, w, h, fill or Style.C.panel, radius or Style.RadiusPanel)
	Style.Outline(0, 0, w, h, Style.C.outlinePanel, 1)
end

function Style.PaintWindow(w, h)
	Style.Rect(0, 0, w, h, Style.C.bg, Style.RadiusPanel)
	Style.Outline(0, 0, w, h, Style.C.outlinePanel, 1)
end

function Style.PaintButton(btn, w, h, opts)
	opts = opts or {}
	local col = opts.fill or Style.C.control
	if btn.GetDisabled and btn:GetDisabled() then
		col = Style.DisabledColor(col)
	elseif opts.active and opts.active(btn) then
		col = Style.C.selected
	elseif btn.Depressed then
		col = Style.C.controlDown
	elseif btn.Hovered then
		col = Style.HoverColor(col)
	end
	Style.Rect(0, 0, w, h, col, opts.radius or Style.RadiusControl)
	Style.Outline(0, 0, w, h, opts.outline or Style.C.outlineDark, 1)
	if h >= 8 then
		surface.SetDrawColor(Style.C.emboss)
		surface.DrawRect(2, h - 1, math.max(0, w - 4), 1)
	end
end

function Style.ApplyButton(btn, opts)
	if not IsValid(btn) then return btn end
	btn:SetFont(Style.Font)
	btn:SetTextColor(Style.C.text)
	btn.Paint = function(self, w, h)
		Style.PaintButton(self, w, h, opts)
	end
	return btn
end

function Style.ApplyLabel(label, bright)
	if not IsValid(label) then return label end
	label:SetFont(Style.Font)
	label:SetTextColor(bright and Style.C.text or Style.C.textMuted)
	return label
end

function Style.ApplyEntry(entry)
	if not IsValid(entry) then return entry end
	entry:SetFont(Style.Font)
	entry:SetTextColor(Style.C.text)
	entry:SetHighlightColor(Style.C.textSelection)
	entry:SetCursorColor(Style.C.textCursor)
	entry:SetPlaceholderColor(Style.C.textDim)
	entry.Paint = function(self, w, h)
		local editing = self.IsEditing and self:IsEditing()
		Style.Rect(0, 0, w, h, editing and Style.C.inputActive or Style.C.input, Style.RadiusControl)
		Style.Outline(0, 0, w, h, editing and Style.C.selected or Style.C.outline, 1)
		-- placeholder рендерится тем же хаком, что и в стоковом skin:
		-- временно подменяем текст только на время DrawTextEntryText
		if self.GetPlaceholderText and self.GetPlaceholderColor then
			local ph = self:GetPlaceholderText()
			if ph and string.Trim(ph) ~= "" and self:GetPlaceholderColor() and (not self:GetText() or self:GetText() == "") then
				local oldtext = self:GetText()
				if string.StartsWith(ph, "#") then ph = string.sub(ph, 2) end
				ph = language.GetPhrase(ph)
				self:SetText(ph)
				self:DrawTextEntryText(self:GetPlaceholderColor(), self:GetHighlightColor(), self:GetCursorColor())
				self:SetText(oldtext)
				return
			end
		end
		self:DrawTextEntryText(self:GetTextColor(), self:GetHighlightColor(), self:GetCursorColor())
	end
	return entry
end

function Style.ApplyMenu(menu)
	if not IsValid(menu) then return menu end
	menu.Paint = function(self, w, h)
		Style.Rect(0, 0, w, h, Style.C.popup, 4)
		Style.Outline(0, 0, w, h, Style.C.outlineDark, 1)
		return true
	end
	Style.ApplyScrollPanel(menu)
	if menu.GetCanvas and IsValid(menu:GetCanvas()) then
		for _, pnl in ipairs(menu:GetCanvas():GetChildren()) do
			if pnl.SetFont and pnl.SetTextColor then
				pnl:SetFont(Style.Font)
				pnl:SetTextColor(Style.C.text)
				pnl.UpdateColours = function(self)
					self:SetTextStyleColor(self.Hovered and Style.C.textHi or Style.C.text)
				end
				pnl.Paint = function(self, w, h)
					if self.Hovered or self.Highlight then
						Style.Rect(0, 0, w, h, Style.C.selected, 0)
					end
					return false
				end
			else
				pnl.Paint = function(self, w, h)
					surface.SetDrawColor(Style.C.outline)
					surface.DrawRect(0, 0, w, h)
				end
			end
		end
	end
	return menu
end

function Style.ApplyCombo(combo)
	if not IsValid(combo) then return combo end
	combo:SetFont(Style.Font)
	combo:SetTextColor(Style.C.text)
	combo.Paint = function(self, w, h)
		Style.PaintButton(self, w, h, { radius = 3 })
	end
	local oldmenuopened = combo.OnMenuOpened
	combo.OnMenuOpened = function(self, menu)
		Style.ApplyMenu(menu)
		if oldmenuopened then return oldmenuopened(self, menu) end
	end
	if IsValid(combo.DropButton) then
		combo.DropButton.Paint = function(self, w, h)
			local cx, cy = w / 2, h / 2 + 1
			draw.NoTexture()
			surface.SetDrawColor(Style.C.textMuted)
			surface.DrawPoly({
				{ x = cx - 4, y = cy - 2 },
				{ x = cx + 4, y = cy - 2 },
				{ x = cx, y = cy + 3 },
			})
		end
	end
	return combo
end

function Style.ApplyCheckBoxLabel(chk)
	if not IsValid(chk) then return chk end
	chk:SetFont(Style.Font)
	chk:SetTextColor(Style.C.textMuted)
	if IsValid(chk.Button) then
		chk.Button.Paint = function(self, w, h)
			Style.Rect(0, 0, w, h, Style.C.input, 3)
			Style.Outline(0, 0, w, h, self.Hovered and Style.C.selected or Style.C.outlineDark, 1)
			if self:GetChecked() then
				surface.SetDrawColor(Style.C.selected)
				surface.DrawLine(3, h * 0.52, w * 0.42, h - 4)
				surface.DrawLine(w * 0.42, h - 4, w - 3, 3)
				surface.DrawLine(3, h * 0.52 + 1, w * 0.42, h - 3)
				surface.DrawLine(w * 0.42, h - 3, w - 3, 4)
			end
		end
	end
	return chk
end

function Style.ApplyVBar(bar)
	if not IsValid(bar) then return bar end
	bar:SetHideButtons(true)
	bar.Paint = function(self, w, h)
		Style.Rect(0, 0, w, h, Color(0, 0, 0, 28), 5)
	end
	if IsValid(bar.btnGrip) then
		bar.btnGrip.Paint = function(self, w, h)
			local col = Style.C.control
			if self.Depressed then col = Style.C.selected elseif self.Hovered then col = Style.HoverColor(col) end
			Style.Rect(2, 0, math.max(1, w - 4), h, col, 5)
		end
	end
	return bar
end

function Style.ApplyScrollPanel(scroll)
	if not IsValid(scroll) then return scroll end
	if scroll.GetVBar and IsValid(scroll:GetVBar()) then Style.ApplyVBar(scroll:GetVBar()) end
	return scroll
end

function Style.ApplyListViewLine(line)
	if not IsValid(line) then return line end
	line.Paint = function(self, w, h)
		local col = nil
		if self:IsLineSelected() then
			col = Style.C.selected
		elseif self.Hovered then
			col = Color(255, 255, 255, 14)
		elseif self.GetAltLine and self:GetAltLine() then
			col = Color(255, 255, 255, 5)
		end
		if col then Style.Rect(0, 0, w, h, col, 0) end
	end
	for _, col in pairs(line.Columns or {}) do
		if IsValid(col) and col.SetFont then
			col:SetFont(Style.FontSmall)
			col.UpdateColours = function(label)
				label:SetTextStyleColor(line:IsLineSelected() and Style.C.textHi or Style.C.text)
			end
			-- SetTextColor здесь специально не используется: он в DLabel
			-- перекрывает TextStyleColor и ломал бы bright-состояние выбранной строки
			col:ApplySchemeSettings()
		end
	end
	return line
end

function Style.ApplyListView(list)
	if not IsValid(list) then return list end
	list.Paint = function(self, w, h)
		Style.Rect(0, 0, w, h, Style.C.input, Style.RadiusControl)
		Style.Outline(0, 0, w, h, Style.C.outlineDark, 1)
	end
	for _, col in ipairs(list.Columns or {}) do
		if IsValid(col) then
			col.Paint = function(self, w, h)
				Style.Rect(0, 0, w, h, Style.C.panelSub, 0)
			end
			if IsValid(col.Header) then
				col.Header:SetFont(Style.FontSmall)
				col.Header:SetTextColor(Style.C.textMuted)
				col.Header.Paint = function(self, w, h)
					if self.Hovered then Style.Rect(0, 0, w, h, Color(255, 255, 255, 8), 0) end
				end
			end
		end
	end
	if IsValid(list.VBar) then Style.ApplyVBar(list.VBar) end
	if list._jazz_rebblenderlines ~= Style.Version then
		-- оригинал сохраняем один раз: повторный Apply после hot reload
		-- перевешивает обёртку, а не наслаивает её на прошлую версию
		list._jazz_reborigaddline = list._jazz_reborigaddline or list.AddLine
		local oldadd = list._jazz_reborigaddline
		list.AddLine = function(self, ...)
			local line = oldadd(self, ...)
			Style.ApplyListViewLine(line)
			return line
		end
		list._jazz_rebblenderlines = Style.Version
	end
	return list
end

function Style.ApplyNumSlider(ns)
	if not IsValid(ns) then return ns end
	if IsValid(ns.TextArea) then Style.ApplyEntry(ns.TextArea) end
	if IsValid(ns.Label) then Style.ApplyLabel(ns.Label) end
	if IsValid(ns.Slider) then
		ns.Slider.Paint = function(self, w, h)
			local cy = math.floor(h * 0.5)
			surface.SetDrawColor(Style.C.outlineDark)
			surface.DrawRect(4, cy, math.max(0, w - 8), 1)
			local kx = self.Knob and self.Knob:GetPos() or 0
			surface.SetDrawColor(Style.C.selected)
			surface.DrawRect(4, cy, math.max(0, math.min(kx + 7, w - 8)), 1)
		end
		if IsValid(ns.Slider.Knob) then
			ns.Slider.Knob.Paint = function(self, w, h)
				Style.Rect(1, 1, w - 2, h - 2, self.Hovered and Style.C.selected or Style.C.control, 4)
				Style.Outline(1, 1, w - 2, h - 2, Style.C.outlineDark, 1)
			end
		end
	end
	return ns
end

local function clampnum(v, mn, mx)
	if mn and v < mn then return mn end
	if mx and v > mx then return mx end
	return v
end

local resizeZones = {
	se = "sizenwse", nw = "sizenwse",
	ne = "sizenesw", sw = "sizenesw",
	e = "sizewe", w = "sizewe",
	n = "sizens", s = "sizens",
}

local function resizeZoneAt(panel, margin)
	local sx, sy = panel:LocalToScreen(0, 0)
	local mx, my = gui.MouseX(), gui.MouseY()
	local x, y = mx - sx, my - sy
	local w, h = panel:GetWide(), panel:GetTall()
	local left = x >= -2 and x <= margin
	local right = x >= w - margin and x <= w + 2
	local top = y >= -2 and y <= margin
	local bottom = y >= h - margin and y <= h + 2
	if left and top then return "nw" end
	if right and top then return "ne" end
	if left and bottom then return "sw" end
	if right and bottom then return "se" end
	if left then return "w" end
	if right then return "e" end
	if top then return "n" end
	if bottom then return "s" end
	return nil
end

local function hoveredInside(panel)
	local hov = vgui.GetHoveredPanel()
	while IsValid(hov) do
		if hov == panel then return true end
		hov = hov:GetParent()
	end
	return false
end

local function applyResizeDrag(panel)
	local st = panel._jazz_rebresizestart
	local zone = panel._jazz_rebresizing
	if not st or not zone then return end
	local mx, my = input.GetCursorPos()
	local dx, dy = mx - st.mx, my - st.my
	local cfg = panel._jazz_rebresizecfg or {}
	local nw, nh = st.w, st.h
	local nx, ny = st.x, st.y
	if string.find(zone, "e") then nw = st.w + dx end
	if string.find(zone, "s") then nh = st.h + dy end
	if string.find(zone, "w") then nw = st.w - dx end
	if string.find(zone, "n") then nh = st.h - dy end
	nw = clampnum(nw, cfg.minw or 240, cfg.maxw)
	nh = clampnum(nh, cfg.minh or 160, cfg.maxh)
	if string.find(zone, "w") then nx = st.x + st.w - nw end
	if string.find(zone, "n") then ny = st.y + st.h - nh end
	panel:SetPos(math.floor(nx + 0.5), math.floor(ny + 0.5))
	panel:SetSize(math.floor(nw + 0.5), math.floor(nh + 0.5))
end

function Style.EnableWindowResize(frame, opts)
	if not IsValid(frame) then return end
	opts = opts or {}
	if not frame._jazz_rebresizeoriginals then
		frame._jazz_rebresizeoriginals = {
			press = frame.OnMousePressed,
			release = frame.OnMouseReleased,
			think = frame.Think,
		}
	end
	frame._jazz_rebresizehooked = Style.Version
	frame._jazz_rebresizecfg = {
		margin = opts.margin or 6,
		minw = opts.minw or 240,
		minh = opts.minh or 160,
		maxw = opts.maxw,
		maxh = opts.maxh,
		onresize = opts.onresize,
	}

	local oldpress = frame._jazz_rebresizeoriginals.press
	frame.OnMousePressed = function(self, mc)
		if mc == MOUSE_LEFT then
			local zone = resizeZoneAt(self, self._jazz_rebresizecfg.margin)
			if zone then
				local mx, my = input.GetCursorPos()
				local x, y = self:GetPos()
				self._jazz_rebresizing = zone
				self._jazz_rebresizestart = {
					mx = mx, my = my, x = x, y = y,
					w = self:GetWide(), h = self:GetTall(),
				}
				return
			end
		end
		if oldpress then return oldpress(self, mc) end
	end

	local oldrelease = frame._jazz_rebresizeoriginals.release
	frame.OnMouseReleased = function(self, mc)
		if mc == MOUSE_LEFT and self._jazz_rebresizing then
			local st = self._jazz_rebresizestart
			local x, y = self:GetPos()
			local changed = st and (x ~= st.x or y ~= st.y or self:GetWide() ~= st.w or self:GetTall() ~= st.h)
			self._jazz_rebresizing = nil
			self._jazz_rebresizestart = nil
			local cfg = self._jazz_rebresizecfg
			if changed and cfg and cfg.onresize then cfg.onresize(self) end
			return
		end
		if oldrelease then return oldrelease(self, mc) end
	end

	local oldthink = frame._jazz_rebresizeoriginals.think
	frame.Think = function(self)
		if self._jazz_rebresizing then
			if input.IsMouseDown(MOUSE_LEFT) then
				applyResizeDrag(self)
				self:SetCursor(resizeZones[self._jazz_rebresizing] or "arrow")
				self._jazz_rebresizecursor = true
			else
				local st = self._jazz_rebresizestart
				local x, y = self:GetPos()
				local changed = st and (x ~= st.x or y ~= st.y or self:GetWide() ~= st.w or self:GetTall() ~= st.h)
				local cfg = self._jazz_rebresizecfg
				self._jazz_rebresizing = nil
				self._jazz_rebresizestart = nil
				if changed and cfg and cfg.onresize then cfg.onresize(self) end
			end
		else
			local zone = resizeZoneAt(self, self._jazz_rebresizecfg.margin)
			if zone and hoveredInside(self) then
				self:SetCursor(resizeZones[zone] or "arrow")
				self._jazz_rebresizecursor = true
			elseif self._jazz_rebresizecursor then
				self:SetCursor("arrow")
				self._jazz_rebresizecursor = false
			end
		end
		if oldthink then return oldthink(self) end
	end
end

-- ============================================================
-- move-перемещение окон за заголовочную зону + snap-прилипание
-- ============================================================

local SNAP_DEFAULT = 12

-- snap одной оси: v — сырая координата окна, targets — позиции чужих краёв,
-- size — размер окна по этой оси (прилипаем и левым и правым краем)
local function snapAxis(v, targets, size, margin)
	local best, bestd = v, margin + 1
	for _, t in ipairs(targets) do
		for _, nv in ipairs({ t, t - size }) do
			local d = math.abs(nv - v)
			if d < bestd then bestd, best = d, nv end
		end
	end
	return math.floor(best + 0.5)
end

-- прилипание окна: края экрана + края других tagged-окон верхнего уровня
function Style.SnapWindowPos(x, y, w, h, self, margin)
	margin = margin or SNAP_DEFAULT
	local xt = { 0, ScrW() }
	local yt = { 0, ScrH() }
	local world = vgui.GetWorldPanel()
	if IsValid(world) then
		for _, p in ipairs(world:GetChildren()) do
			if p ~= self and p.JazzRebEditorTag and p:IsVisible() then
				local px, py = p:GetPos()
				xt[#xt + 1] = px
				xt[#xt + 1] = px + p:GetWide()
				yt[#yt + 1] = py
				yt[#yt + 1] = py + p:GetTall()
			end
		end
	end
	return snapAxis(x, xt, w, margin), snapAxis(y, yt, h, margin)
end

local function moveZoneHit(cfg, lx, ly)
	local z = cfg.zone
	if type(z) == "function" then return z(cfg._frame, lx, ly) end
	return ly < (z or 28)
end

-- drag окна за заголовочную зону (zone = высота полосы или функция
-- (frame, lx, ly) -> bool). Вызывать ПОСЛЕ EnableWindowResize: эта обёртка
-- снаружи и уступает resize-зонам. onmove(frame) — после реального сдвига.
function Style.EnableWindowMove(frame, opts)
	if not IsValid(frame) then return end
	opts = opts or {}
	if not frame._jazz_rebmoveoriginals then
		frame._jazz_rebmoveoriginals = {
			press = frame.OnMousePressed,
			release = frame.OnMouseReleased,
			think = frame.Think,
		}
	end
	frame._jazz_rebmovehooked = Style.Version
	frame._jazz_rebmovecfg = {
		zone = opts.zone or 28,
		snap = opts.snap ~= false,
		snapmargin = opts.snapmargin or SNAP_DEFAULT,
		onmove = opts.onmove,
		_frame = frame,
	}

	local oldpress = frame._jazz_rebmoveoriginals.press
	frame.OnMousePressed = function(self, mc)
		if mc == MOUSE_LEFT and not self._jazz_rebresizing then
			local rcfg = self._jazz_rebresizecfg
			local inresize = rcfg and resizeZoneAt(self, rcfg.margin)
			if not inresize then
				local lx, ly = self:ScreenToLocal(input.GetCursorPos())
				if moveZoneHit(self._jazz_rebmovecfg, lx, ly) then
					local mx, my = input.GetCursorPos()
					local px, py = self:GetPos()
					self._jazz_rebmoving = { offx = mx - px, offy = my - py, x = px, y = py }
					return
				end
			end
		end
		if oldpress then return oldpress(self, mc) end
	end

	local oldrelease = frame._jazz_rebmoveoriginals.release
	frame.OnMouseReleased = function(self, mc)
		if mc == MOUSE_LEFT and self._jazz_rebmoving then
			local st = self._jazz_rebmoving
			local x, y = self:GetPos()
			local moved = x ~= st.x or y ~= st.y
			self._jazz_rebmoving = nil
			if moved and self._jazz_rebmovecfg.onmove then self._jazz_rebmovecfg.onmove(self) end
			return
		end
		if oldrelease then return oldrelease(self, mc) end
	end

	local oldthink = frame._jazz_rebmoveoriginals.think
	frame.Think = function(self)
		if self._jazz_rebmoving then
			if input.IsMouseDown(MOUSE_LEFT) then
				local mx, my = input.GetCursorPos()
				local st = self._jazz_rebmoving
				local w, h = self:GetWide(), self:GetTall()
				local nx = math.Clamp(mx - st.offx, 40 - w, ScrW() - 40)
				local ny = math.Clamp(my - st.offy, 0, ScrH() - 20)
				if self._jazz_rebmovecfg.snap then
					nx, ny = Style.SnapWindowPos(nx, ny, w, h, self, self._jazz_rebmovecfg.snapmargin)
				end
				self:SetPos(nx, ny)
				self:SetCursor("sizeall")
				self._jazz_rebmovecursor = true
			else
				local st = self._jazz_rebmoving
				local x, y = self:GetPos()
				local moved = st and (x ~= st.x or y ~= st.y)
				self._jazz_rebmoving = nil
				if moved and self._jazz_rebmovecfg.onmove then self._jazz_rebmovecfg.onmove(self) end
				if self._jazz_rebmovecursor then
					self:SetCursor("arrow")
					self._jazz_rebmovecursor = false
				end
			end
		elseif self._jazz_rebmovecursor then
			self:SetCursor("arrow")
			self._jazz_rebmovecursor = false
		end
		if oldthink then return oldthink(self) end
	end
end
