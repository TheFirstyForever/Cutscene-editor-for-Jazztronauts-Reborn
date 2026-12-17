-- =============================================
-- [NetLimit] Rate-limit входящих net.Receive (сервер)
-- =============================================
-- Любой клиент (забагованный скрипт, читер, зацикленный воркер)
-- может долбить net-сообщением сотни раз в секунду — каждый приёмник
-- без троттлинга жрёт кадр и даёт канал флуда. Стандартный приём:
-- скользящее окно "burst сообщений за window секунд" на пару
-- (канал, игрок). Лимиты подобраны по легитимной частоте каждого
-- канала с запасом; превышение просто дропает обработку — сама
-- сетевая доставка движка не трогается.
--
-- API: JazzReb.NetAllow(имя_канала, ply) -> true если можно обрабатывать.
-- Вызывать первой строкой внутри net.Receive.
-- jazz_reborn_netlimit 0 = пропускать всё (сток).
--
-- Gamemode jazztronauts + sandbox (net-приёмники катсцен-диспетчера
-- живут и там). Серверный realm.

local gm = engine.ActiveGamemode()
if gm ~= "jazztronauts" and gm ~= "sandbox" then return end

local cv_limit = CreateConVar("jazz_reborn_netlimit", "1", FCVAR_ARCHIVE,
	"Rate-limit входящих net-сообщений клиентов (0/1)")
local cv_log   = CreateConVar("jazz_reborn_netlimit_log", "0", FCVAR_ARCHIVE,
	"Логировать отброшенные превышения лимита (0/1)")

-- [канал] = { burst, window_sec }
local LIMITS = {
	jazz_ms_resync     = { 3, 10 },  -- ручка дозапроса снапшота — редкая
	jazz_ms_result     = { 40, 5 },  -- воркеры шлют по пакету, залп до ~30
	jazz_reb_tank_color     = { 4, 5 },   -- клиент шлёт раз в 4с
	jazz_turbo_request = { 4, 2 },   -- удержание E у рычага
	jazz_reb_bus_depart     = { 3, 10 },  -- разовый отъезд
	jazz_reb_cs_reqstart    = { 3, 10 },  -- отладочный запуск сцены
	jazz_reb_cs_end         = { 5, 5 },   -- конец сцены — разовый
	jazz_reb_cs_choice      = { 12, 2 },  -- клики выбора диалога
	jazz_reb_cs_mapact      = { 10, 2 },  -- действия карты из сцены
	jazz_reb_cs_mapreset    = { 3, 10 },  -- выход из редактора
	jazz_reb_cs_pvs         = { 15, 1 },  -- позиция камеры PVS (может тикать)
}
local DEFAULT = { 20, 1 }

local gates = {} -- key -> { n, reset }

JazzReb = JazzReb or {}
function JazzReb.NetAllow(name, ply)
	if not cv_limit:GetBool() then return true end

	local lim = LIMITS[name] or DEFAULT
	local id = IsValid(ply) and ply:SteamID64() or "?"
	local key = name .. "|" .. id
	local now = CurTime()

	local g = gates[key]
	if not g or now >= g.reset then
		g = { n = 0, reset = now + lim[2] }
		gates[key] = g
	end
	g.n = g.n + 1
	if g.n <= lim[1] then return true end

	if cv_log:GetBool() then
		print(("[jazz_reborn_core] NetLimit: дроп '%s' от %s (n=%d/%d за %.1fs)"):format(
			name, IsValid(ply) and ply:Nick() or "?", g.n, lim[1], lim[2]))
	end
	return false
end

-- Записи с истёкшим окном мусорятся; сносим их раз в минуту,
-- чтобы таблица не копилась на долгих картах с чужими игроками.
JazzReb.Sched.Every("jazz_reb_netlimit_gc", 60, function()
	local now = CurTime()
	for key, g in pairs(gates) do
		if now >= g.reset then gates[key] = nil end
	end
end)
