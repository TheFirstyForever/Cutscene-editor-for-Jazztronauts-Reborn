-- =============================================
-- [Cutscene] Smoke-сцена серверного гейта M3
-- =============================================
-- Не сюжетная. Автозапуск возможен только при явно включённом
-- незаархивированном jazz_reb_cs_gate_smoke и фиктивном проценте >= 25.

SCENE("cs_gate_smoke", {
	once = true,
	priority = -100,

	gate = function(ply)
		local enabled = GetConVar("jazz_reb_cs_gate_smoke")
		local fakepct = GetConVar("jazz_reb_cs_fake_compile_pct")
		return enabled and enabled:GetBool() and fakepct and fakepct:GetFloat() >= 25 or false
	end,

	actors = {
		bar = {
			model = "models/andy/bartender/cat_bartender.mdl",
			npcname = "npc_cat_bar",
			displayname = "Барменша",
			pos = Vector(0, 688, 24),
			ang = Angle(-90, 180, 0),
			skin = 0,
			idle = "idle",
		},
	},

	shots = {
		wide = {
			pos = Vector(120, 540, 90),
			ang = Angle(18.3, 142.6, 0),
			fov = 70,
		},
	},

	flow = {
		cam("wide"),
		say("bar", "Гейт сработал.%%% Это только проверка автозапуска, не смотри так."),
		finish(),
	},
})
