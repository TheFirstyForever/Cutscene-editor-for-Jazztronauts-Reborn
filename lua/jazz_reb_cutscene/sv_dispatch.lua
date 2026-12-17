-- =============================================
-- [Cutscene] Диспетчер (server)
-- =============================================
-- Сервер знает только: какие сцены есть, какие у них гейты, кто из
-- игроков уже смотрел. Запуск — net jazz_reb_cs_start, финиш — jazz_reb_cs_end,
-- выборы с серверными последствиями — jazz_reb_cs_choice, PVS — jazz_reb_cs_pvs.
-- Валидация всего, что приходит от клиента: active-флаг обязателен.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene

util.AddNetworkString("jazz_reb_cs_start")
util.AddNetworkString("jazz_reb_cs_end")
util.AddNetworkString("jazz_reb_cs_choice")
util.AddNetworkString("jazz_reb_cs_pvs")
util.AddNetworkString("jazz_reb_cs_reqstart")
util.AddNetworkString("jazz_reb_cs_mapact")
util.AddNetworkString("jazz_reb_cs_mapreset")

-- dev-smoke гейта M3: не архивируется специально, чтобы забытый флаг
-- не превращал тестовую сцену в постоянный автозапуск после перезахода.
CreateConVar("jazz_reb_cs_gate_smoke", "0", 0, "Разрешить тестовую gated-сцену cs_gate_smoke")
CreateConVar("jazz_reb_cs_fake_compile_pct", "0", 0, "Фиктивный процент Компилятора для smoke-гейта")

-- отладочный запуск от клиента (jazz_reb_cs_play) — dev-команда, валидация: админ
net.Receive("jazz_reb_cs_reqstart", function(len, ply)
	if not JazzReb.NetAllow("jazz_reb_cs_reqstart", ply) then return end
	local sceneid = net.ReadString()
	local variant = net.ReadUInt(8)
	if not ply:IsSuperAdmin() then return end
	CS.StartScene(ply, sceneid, variant)
end)

-- ply -> { id = sceneid, t0 = CurTime() }
local active = {}

-- ---------- запуск ----------

function CS.StartScene(ply, sceneid, variant)
	local scene = CS.Scenes[sceneid]
	if not scene then
		ErrorNoHalt("[Cutscene] StartScene: нет сцены '" .. tostring(sceneid) .. "'\n")
		return false
	end
	if not IsValid(ply) then return false end
	if active[ply] then
		ErrorNoHalt("[Cutscene] у " .. ply:Nick() .. " уже играет '" .. active[ply].id .. "', отклоняю '" .. sceneid .. "'\n")
		return false
	end

	active[ply] = { id = sceneid, t0 = CurTime() }

	-- каждый прогон начинается из исходного состояния карты: обратимые
	-- действия (панель и т.п.) сбрасываются, иначе повторные сцены слепы
	CS.ResetMapActions()

	net.Start("jazz_reb_cs_start")
	net.WriteString(sceneid)
	net.WriteUInt(variant or 0, 8)
	net.Send(ply)
	return true
end

function CS.IsSceneActive(ply)
	return active[ply] ~= nil
end

-- отладка: принудительный сброс зависших active-флагов
function CS.DebugResetActive()
	active = {}
end

-- ---------- one-shot реестр ----------
-- Используем unlocks геймода (SQL unlocklist_scripts), если он есть.

local function markSeen(ply, sceneid)
	if unlocks and unlocks.Unlock then
		local ok = unlocks.Unlock("scripts", ply, sceneid)
		if ok == false then
			ErrorNoHalt("[Cutscene] one-shot '" .. sceneid .. "' не сохранён: список unlocks.scripts недоступен\n")
		end
	else
		ErrorNoHalt("[Cutscene] unlocks геймода недоступен — one-shot '" .. sceneid .. "' не сохранён\n")
	end
end

function CS.HasSeen(ply, sceneid)
	if unlocks and unlocks.IsUnlocked then
		return unlocks.IsUnlocked("scripts", ply, sceneid)
	end
	return false
end

-- ---------- приём от клиентов ----------

net.Receive("jazz_reb_cs_end", function(len, ply)
	if not JazzReb.NetAllow("jazz_reb_cs_end", ply) then return end
	local sceneid = net.ReadString()
	local completed = net.ReadBit() == 1

	local a = active[ply]
	if not a or a.id ~= sceneid then
		-- клиент завершил то, что не начинал — игнорим, читеров не кормим
		return
	end
	active[ply] = nil

	if completed then
		local scene = CS.Scenes[sceneid]
		if scene and scene.once then
			markSeen(ply, sceneid)
		end
		hook.Run("JazzReb_CutsceneFinished", ply, sceneid, true)
	else
		hook.Run("JazzReb_CutsceneFinished", ply, sceneid, false)
	end
end)

net.Receive("jazz_reb_cs_choice", function(len, ply)
	if not JazzReb.NetAllow("jazz_reb_cs_choice", ply) then return end
	local sceneid = net.ReadString()
	local optidx = net.ReadUInt(8)

	local a = active[ply]
	if not a or a.id ~= sceneid then return end

	-- серверный эффект выбора — интеграции подписываются на хук
	hook.Run("JazzReb_CutsceneChoice", ply, sceneid, optidx)
end)

-- ---------- действия карты из сцен ----------
-- Сюжетным катсценам нужны серверные эффекты на карте (ронять панели,
-- открывать двери, дёргать триггеры). Клиентский рантайм исполняет бит
-- mapaction и шлёт сюда имя действия; сервер валидирует активную сцену —
-- иначе любой клиент смог бы дёргать карту когда угодно.
-- Реестр пополняется по мере появления взаимодействий; регистрация здесь,
-- а не в файлах карты: ленивый lookup глобала снимает проблему load order.

CS.MapActions = CS.MapActions or {}

-- resetfn необязателен: только ОБРАТИМЫЕ действия сбрасываются при старте
-- сцены. Необратимые (прогрессия, разблокировки) reset не регистрируют.
function CS.RegisterMapAction(name, fn, resetfn)
	CS.MapActions[name] = { run = fn, reset = resetfn }
end

-- возвращает карту в исходное для сцены состояние: каждый прогон должен
-- начинаться из одной точки, иначе повторные запуски слепы к дропам
function CS.ResetMapActions()
	for name, a in pairs(CS.MapActions) do
		if a.reset then
			local ok, err = pcall(a.reset)
			if not ok then
				ErrorNoHalt("[Cutscene] reset действия карты '" .. name .. "' упал: " .. tostring(err) .. "\n")
			end
		end
	end
end

-- панель машины в jazz_bar_reborn (sh_jz_machine_niche.lua)
CS.RegisterMapAction("drop_machine_panel", function(ply)
	if not JzDropMachinePanel then
		ErrorNoHalt("[Cutscene] mapaction drop_machine_panel: JzDropMachinePanel недоступен на этой карте\n")
		return false
	end
	return JzDropMachinePanel()
end, function()
	if JzRestoreMachinePanel then return JzRestoreMachinePanel() end
	return false
end)

net.Receive("jazz_reb_cs_mapact", function(len, ply)
	if not JazzReb.NetAllow("jazz_reb_cs_mapact", ply) then return end
	local sceneid = net.ReadString()
	local action = net.ReadString()

	-- продакшн-путь: сцена обязана быть активной у этого игрока.
	-- дев-путь: превью редактора идёт чисто клиентским PlayScene без
	-- серверного active — пускаем суперадмина с его sceneid превью.
	local a = active[ply]
	local allowed = (a and a.id == sceneid)
		or (sceneid == "_editor_preview" and ply:IsSuperAdmin())
	if not allowed then return end

	local act = CS.MapActions[action]
	if not act then
		ErrorNoHalt("[Cutscene] неизвестное действие карты '" .. tostring(action) .. "' из сцены '" .. tostring(sceneid) .. "'\n")
		return
	end
	local ok, err = pcall(act.run, ply)
	if not ok then
		ErrorNoHalt("[Cutscene] действие карты '" .. tostring(action) .. "' упало: " .. tostring(err) .. "\n")
	end
end)

-- запрос сброса действий карты от клиента — только редактор (dev-инструмент):
-- выход из редактора и старт превью обязаны вернуть мир в исходное
net.Receive("jazz_reb_cs_mapreset", function(len, ply)
	if not JazzReb.NetAllow("jazz_reb_cs_mapreset", ply) then return end
	if not ply:IsSuperAdmin() then return end
	CS.ResetMapActions()
end)

-- PVS: прогружаем точку камеры, иначе актёры/мир вне PVS игрока не видны
net.Receive("jazz_reb_cs_pvs", function(len, ply)
	if not JazzReb.NetAllow("jazz_reb_cs_pvs", ply) then return end
	local pos = net.ReadVector()
	if not active[ply] then return end
	ply.JazzReb_CS_PVS = pos
end)

hook.Add("SetupPlayerVisibility", "JazzReb_CS_PVS", function(ply)
	if ply.JazzReb_CS_PVS and active[ply] then
		AddOriginToPVS(ply.JazzReb_CS_PVS)
	end
end)

-- ---------- уборка ----------

local function dropPlayer(ply)
	if active[ply] then
		hook.Run("JazzReb_CutsceneFinished", ply, active[ply].id, false)
		active[ply] = nil
	end
	ply.JazzReb_CS_PVS = nil
end

hook.Add("PlayerDisconnected", "JazzReb_CS_Disconnect", dropPlayer)

-- changelevel: клиентская сцена жёстко сбрасывается на новой карте,
-- поэтому серверный active тоже обязан умирать сразу, а не висеть
-- до десятиминутного таймаута и блокировать следующие гейты.
hook.Add("InitPostEntity", "JazzReb_CS_ServerMapReset", function()
	for ply in pairs(active) do
		if IsValid(ply) then dropPlayer(ply) else active[ply] = nil end
	end
end)

-- таймаут зависших сцен (страховка: клиент умер молча)
JazzReb.Sched.Every("JazzReb_CS_Timeout", 5, function()
	for ply, a in pairs(active) do
		if not IsValid(ply) then
			active[ply] = nil
		elseif CurTime() - a.t0 > 600 then
			ErrorNoHalt("[Cutscene] сцена '" .. a.id .. "' у " .. ply:Nick() .. " висит >10 минут, сбрасываю\n")
			active[ply] = nil
		end
	end
end)

-- ---------- отладочный запуск ----------

-- jazz_reb_cs_play <sceneid> [variant] — запуск первому игроку (listen-хост)
concommand.Add("jazz_reb_cs_play", function(ply, cmd, args)
	if IsValid(ply) and not ply:IsSuperAdmin() then return end
	if not args[1] then
		print("сцены: " .. table.concat(table.GetKeys(CS.Scenes), ", "))
		return
	end
	local _, _plys = player.Iterator()
	local target = IsValid(ply) and ply or _plys[1]
	if not target then
		print("[Cutscene] нет игроков")
		return
	end
	CS.StartScene(target, args[1], tonumber(args[2] or "0") or 0)
end)

-- ---------- автодиспетчер гейтов ----------
-- Сканирует реестр: первая сцена по убыванию priority, у которой
-- gate(ply)==true, сцена не просмотрена (once) и в этой сессии
-- ещё не запускалась. Оборвал просмотр — до перезахода не предлагаем
-- повторно (анти-спам), после смены карты попытка сбрасывается сама.

local attempted = {} -- ply -> { [sceneid] = true }

local function mapAllowed(scene)
	local want = scene.map or "jazz_bar"
	local map = game.GetMap()
	-- reborn-хаб эквивалентен ванильному бару для сцен
	if map == "jazz_bar_reborn" then map = "jazz_bar" end
	if isstring(want) then return want == map end
	if istable(want) then
		if want[map] then return true end
		for _, name in ipairs(want) do
			if name == map then return true end
		end
	end
	return false
end

local function standardGate(scene)
	if not mapAllowed(scene) then return false end
	if JazzReb.Collapse and JazzReb.Collapse.Active then return false end
	return true
end

local function tryDispatch(ply)
	if not IsValid(ply) or not ply:Alive() then return end
	if ply:InVehicle() then return end
	if active[ply] then return end
	attempted[ply] = attempted[ply] or {}

	local list = {}
	for id, scene in pairs(CS.Scenes or {}) do
		if scene.gate and standardGate(scene) and not attempted[ply][id] then
			if not (scene.once and CS.HasSeen(ply, id)) then
				list[#list + 1] = scene
			end
		end
	end
	if #list == 0 then return end
	table.sort(list, function(a, b) return (a.priority or 0) > (b.priority or 0) end)

	for _, scene in ipairs(list) do
		local ok, res = pcall(scene.gate, ply)
		if not ok then
			ErrorNoHalt("[Cutscene] gate сцены '" .. scene.id .. "' упал: " .. tostring(res) .. "\n")
		elseif res then
			attempted[ply][scene.id] = true
			CS.StartScene(ply, scene.id, 0)
			return
		end
	end
end

-- периодический скан: прогрессионные гейты могут стать true в любой
-- момент (игрок вернулся из рейда, вырос процент Компилятора).
-- Автостарт сцен — продакшн-фича геймода: в sandbox и прочих геймодах
-- сцены не дергаем сами (дев-запуск: jazz_reb_cs_play / превью редактора).
if engine.ActiveGamemode() == "jazztronauts" then
	JazzReb.Sched.Every("JazzReb_CS_AutoDispatch", 10, function()
		for _, ply in player.Iterator() do
			tryDispatch(ply)
		end
	end)

	hook.Add("PlayerInitialSpawn", "JazzReb_CS_FirstDispatch", function(ply)
		-- даём клиенту загрузиться: сцену запускаем не раньше, чем он
		-- реально в игре и аддоны отработали
		timer.Simple(15, function()
			if IsValid(ply) then tryDispatch(ply) end
		end)
	end)
end

hook.Add("PlayerDisconnected", "JazzReb_CS_ForgetAttempts", function(ply)
	attempted[ply] = nil
end)
