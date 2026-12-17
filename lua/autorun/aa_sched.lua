-- =============================================
-- [Sched] Бюджетный планировщик + консолидация Think (shared)
-- =============================================
-- Две проблемы, один модуль:
--
-- 1) Россыпь timer.Create с периодами 0.1-10с может выстрелить
--    в один кадр толпой → микрофриз. Sched.Every держит очередь
--    и отдаёт задачам бюджет миллисекунд на тик: просроченные
--    задачи идут по кругу, не влезшие ждут следующего тика.
--
-- 2) ~20 своих hook.Add("Think") — каждый стоит hook.Call
--    dispatch отдельно. Sched.Think регистрирует функцию в один
--    общий Think-диспетчер.
--
-- API:
--   JazzReb.Sched.Every(name, interval, fn)  — замена timer.Create
--     с reps=0. Идемпотентно: повтор с тем же name обновляет.
--   JazzReb.Sched.SetInterval(name, interval)
--   JazzReb.Sched.Remove(name)
--   JazzReb.Sched.Think(name, fn)            — замена hook.Add("Think")
--   JazzReb.Sched.Unthink(name)
--
-- Семантика отличается от timer.Create намеренно тонко: задача
-- считается «к следующему запуску» от времени ПОСЛЕДНЕГО запуска,
-- а падающая fn — pcall + ErrorNoHalt, задача живёт дальше
-- (как стоковый таймер). ВНИМАНИЕ: упавшая Think-функция
-- снимается — спам ошибкой каждый кадр хуже, чем однократный
-- ErrorNoHalt.

JazzReb = JazzReb or {}

if CLIENT then
	-- Шрифты живут в движке и переживают смену карты, а их
	-- пересоздание под тем же именем на каждой загрузке — лишний
	-- заход в vguimatsurface; CreateFont на свежезагружаемой карте
	-- ловит движковый краш (Facepunch/garrysmod-issues#5918).
	-- Реестр в глобале JazzReb: клиентский Lua-state переживает
	-- changelevel — «один раз за сессию» отсюда и берётся.
	-- Без гейта геймода: font-хелпер нужен потребителям при загрузке
	-- файла под любым геймодом (см. no-op стаб Sched ниже).
	JazzReb.FontsDone = JazzReb.FontsDone or {}
	function JazzReb.CreateFontOnce(name, data)
		if JazzReb.FontsDone[name] then return end
		JazzReb.FontsDone[name] = true
		surface.CreateFont(name, data)
	end
end

-- Планировщик живёт в jazztronauts и в sandbox — дев-инструменты
-- (редактор катсцен и т.п.) авторятся именно там. В прочих геймодах —
-- no-op стаб: потребители зовут Sched.*/ClassWatch.* на уровне
-- загрузки файла — без стаба они падают индексом nil ещё до своего
-- гейта в InitPostEntity.
local gm = engine.ActiveGamemode()
if gm ~= "jazztronauts" and gm ~= "sandbox" then
	JazzReb.Sched = JazzReb.Sched or {}
	for _, f in ipairs({ "Every", "SetInterval", "Remove", "Think", "Unthink" }) do
		JazzReb.Sched[f] = JazzReb.Sched[f] or function() end
	end
	return
end

JazzReb.Sched = JazzReb.Sched or {}

local cv_budget = CreateConVar("jazz_reborn_sched_budget", "2.0", FCVAR_ARCHIVE,
	"Бюджет планировщика на тик, мс: скан-задачи сверх него ждут следующего тика")

local tasks = {}
local taskByName = {}

function JazzReb.Sched.Every(name, interval, fn)
	local t = taskByName[name]
	if t then
		t.fn = fn
		t.interval = interval
		return t
	end
	t = { name = name, interval = interval, fn = fn, next = CurTime() + interval }
	taskByName[name] = t
	tasks[#tasks + 1] = t
	return t
end

function JazzReb.Sched.SetInterval(name, interval)
	local t = taskByName[name]
	if t then t.interval = interval end
end

function JazzReb.Sched.Remove(name)
	local t = taskByName[name]
	if not t then return end
	taskByName[name] = nil
	for i, v in ipairs(tasks) do
		if v == t then
			table.remove(tasks, i)
			break
		end
	end
end

-- Круговой обход: если бюджет кончился посреди очереди, следующий
-- тик продолжит с места остановки — хвост очереди не голодает.
local startIdx = 1
local function Pump()
	local n = #tasks
	if n == 0 then return end
	local now = CurTime()
	local deadline = SysTime() + cv_budget:GetFloat() * 0.001
	if startIdx > n then startIdx = 1 end
	for k = 0, n - 1 do
		local i = startIdx + k
		if i > n then i = i - n end
		local t = tasks[i]
		-- Задача может снять сама себя (Sched.Remove внутри fn):
		-- table.remove сдвигает массив, хвост по старому n = nil.
		if t and now >= t.next then
			local ok, err = pcall(t.fn)
			if not ok then
				ErrorNoHalt(("[jazz_reborn_core] Sched '%s': %s\n")
					:format(t.name, tostring(err)))
			end
			t.next = now + t.interval
			if SysTime() >= deadline then
				startIdx = i + 1
				if startIdx > n then startIdx = 1 end
				return
			end
		end
	end
	startIdx = startIdx + 1
	if startIdx > n then startIdx = 1 end
end

local thinkFns = {}
function JazzReb.Sched.Think(name, fn)
	thinkFns[name] = fn
end

function JazzReb.Sched.Unthink(name)
	thinkFns[name] = nil
end

local wrappedSet = {} -- fn -> true: метка "уже обёрнута" (на функцию
                      -- поле не навесишь — функции в Lua не индексируются)
hook.Add("Think", "jazz_reb_sched", function()
	Pump()
	for name, fn in pairs(thinkFns) do
		-- Ленивая обёртка под хитч-профайлер: он экспонирует
		-- JazzReb.ProfTimed — иначе все SchedThink сольются в
		-- один ключ "Think/jazz_reb_sched" в его отчёте.
		if JazzReb.ProfTimed and not wrappedSet[fn] then
			local wrapped = JazzReb.ProfTimed("Sched/" .. name, fn)
			wrappedSet[wrapped] = true
			thinkFns[name] = wrapped
			fn = wrapped
		end
		local ok, err = pcall(fn)
		if not ok then
			thinkFns[name] = nil
			ErrorNoHalt(("[jazz_reborn_core] SchedThink '%s' упал и снят: %s\n")
				:format(name, tostring(err)))
		end
	end
end)
