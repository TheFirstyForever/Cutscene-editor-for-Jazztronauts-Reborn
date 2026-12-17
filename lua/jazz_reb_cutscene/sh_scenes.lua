-- =============================================
-- [Cutscene] Реестр и загрузчик файлов сцен (shared)
-- =============================================
-- Сканирует jazz_reb_cutscene/scenes/*.lua и исполняет каждый файл в
-- окружении с DSL-конструкторами. Серверу нужны метаданные (gate,
-- once, priority), клиенту — ещё и весь flow.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene
CS.Scenes = CS.Scenes or {}

local SCENES_DIR = "jazz_reb_cutscene/scenes/"

local function LoadSceneFile(path)
	local fn = CompileFile(path)
	if not fn then
		ErrorNoHalt("[Cutscene] не удалось скомпилировать файл сцены: " .. path .. "\n")
		return
	end
	setfenv(fn, CS.SceneEnv())
	local ok, err = pcall(fn)
	if not ok then
		ErrorNoHalt("[Cutscene] ошибка в файле сцены " .. path .. ": " .. tostring(err) .. "\n")
	end
end

function CS.LoadAllScenes()
	-- при перезагрузке не очищаем старое: сцены перезапишутся по id
	local files = file.Find(SCENES_DIR .. "*.lua", "LUA")
	table.sort(files) -- детерминированный порядок
	for _, f in ipairs(files) do
		if SERVER then AddCSLuaFile(SCENES_DIR .. f) end
		LoadSceneFile(SCENES_DIR .. f)
	end
	if SERVER then
		print("[Cutscene] загружено сцен: " .. tostring(table.Count(CS.Scenes)))
	end
end

CS.LoadAllScenes()

-- Полный перезагруз (для отладки через lua_run)
function CS.ReloadScenes()
	CS.Scenes = {}
	CS.LoadAllScenes()
end
