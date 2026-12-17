-- =============================================
-- [ClassWatch] Живые реестры энтитей по классам (shared)
-- =============================================
-- Замена периодических ents.FindByClass: вместо полного скана
-- таблицы энтитей каждые 0.3-1с держим инкрементальный реестр —
-- OnEntityCreated добавляет, EntityRemoved удаляет (swap-remove
-- O(1) по индекс-таблице). Регистрация класса делается один раз
-- при первом Watch() — существующие энтити подхватываются
-- единственным FindByClass на старте.
--
-- API:
--   JazzReb.ClassWatch.Watch(cls)      -> ЖИВОЙ массив (не копия!
--      порядок меняется при удалениях; мёртвые записи возможны
--      редко — потребители обязаны IsValid-проверять).
--   JazzReb.ClassWatch.OnAdd(cls, fn)  -> fn(ent) на КАЖДУЮ поздно
--      созданную энтити (отложено на тик — SENT-таблица инстанса
--      к тому моменту уже заполнена). Срабатывает и на те, что
--      появились после Watch().
--
-- Gamemode jazztronauts + sandbox (дев-инструменты). Оба realm'а.

JazzReb = JazzReb or {}

-- Вне jazztronauts и sandbox — no-op стаб (см. aa_sched.lua): Watch
-- отдаёт пустой список, OnAdd ничего не регистрирует.
local gm = engine.ActiveGamemode()
if gm ~= "jazztronauts" and gm ~= "sandbox" then
	JazzReb.ClassWatch = JazzReb.ClassWatch or {}
	JazzReb.ClassWatch.Watch = JazzReb.ClassWatch.Watch
		or function() return {} end
	JazzReb.ClassWatch.OnAdd = JazzReb.ClassWatch.OnAdd or function() end
	return
end

JazzReb.ClassWatch = JazzReb.ClassWatch or {}

local regs = {} -- cls -> { list, idx, cbs }

local function GetReg(cls)
	local r = regs[cls]
	if r then return r end

	r = { list = {}, idx = {}, cbs = {} }
	regs[cls] = r
	for _, e in ipairs(ents.FindByClass(cls)) do
		if not r.idx[e] then
			r.list[#r.list + 1] = e
			r.idx[e] = #r.list
		end
	end
	return r
end

function JazzReb.ClassWatch.Watch(cls)
	return GetReg(cls).list
end

function JazzReb.ClassWatch.OnAdd(cls, fn)
	local r = GetReg(cls)
	r.cbs[#r.cbs + 1] = fn
end

hook.Add("OnEntityCreated", "jazz_reb_classwatch", function(ent)
	if not IsValid(ent) then return end
	local r = regs[ent:GetClass()]
	if not r then return end

	if not r.idx[ent] then
		r.list[#r.list + 1] = ent
		r.idx[ent] = #r.list
	end

	if #r.cbs > 0 then
		-- OnEntityCreated идёт ДО заполнения таблицы инстанса у
		-- SENT — откладываем колбэки на тик, чтобы патчеры видели
		-- уже готовую энтити.
		timer.Simple(0, function()
			if not IsValid(ent) then return end
			for _, cb in ipairs(r.cbs) do
				local ok, err = pcall(cb, ent)
				if not ok then
					ErrorNoHalt("[jazz_reborn_core] ClassWatch cb '" .. tostring(ent) .. "': "
						.. tostring(err) .. "\n")
				end
			end
		end)
	end
end)

hook.Add("EntityRemoved", "jazz_reb_classwatch", function(ent)
	local r = regs[ent:GetClass()]
	if not r then return end
	local i = r.idx[ent]
	if not i then return end
	local n = #r.list
	local last = r.list[n]
	r.list[i] = last
	if last then r.idx[last] = i end
	r.list[n] = nil
	r.idx[ent] = nil
end)
