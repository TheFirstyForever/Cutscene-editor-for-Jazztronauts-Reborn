-- =============================================
-- [Cutscene] Bootstrap движка катсцен JazzReb
-- =============================================
-- Загрузчик модуля lua/jazz_reb_cutscene/. Авторан shared: include по
-- реалму, клиентские файлы уходят через AddCSLuaFile.
-- Полная клиентская модель: сервер решает только КОГДА запускать
-- сцену и помечает просмотры; вся постановка исполняется на клиенте.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}

local PREFIX = "jazz_reb_cutscene/"

local function SharedFile(f)
	if SERVER then AddCSLuaFile(PREFIX .. f) end
	include(PREFIX .. f)
end

local function ClientFile(f)
	if SERVER then
		AddCSLuaFile(PREFIX .. f)
		return
	end
	include(PREFIX .. f)
end

local function ClientDepFile(f)
	if SERVER then AddCSLuaFile(PREFIX .. f) end
end

local function ServerFile(f)
	if SERVER then include(PREFIX .. f) end
end

-- shared: формат, реестр, сцены
SharedFile("sh_scenefmt.lua")
SharedFile("sh_scenes.lua")

-- сервер: диспетчер
ServerFile("sv_dispatch.lua")

-- клиент: треки, UI, проигрыватель, редактор
ClientDepFile("rndx_vendor.lua")
ClientFile("cl_tracks.lua")
ClientFile("cl_whitedoor.lua")
ClientFile("cl_dialogui.lua")
ClientFile("cl_runtime.lua")
ClientFile("cl_editor.lua")
ClientFile("cl_editor_style.lua")
ClientFile("cl_editor_ui.lua")
ClientFile("cl_editor_animui.lua")
