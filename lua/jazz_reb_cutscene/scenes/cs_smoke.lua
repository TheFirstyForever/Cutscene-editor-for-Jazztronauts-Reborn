-- =============================================
-- [Cutscene] Smoke-сцена для живой проверки движка
-- =============================================
-- Не сюжетная. Проверяет спавн/подмену актёров, камеру, печать,
-- inline-камеру, выбор, ветвление и finish.

SCENE("cs_smoke", {
	once = true,
	priority = 0,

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
		singer = {
			model = "models/andy/singer/cat_singer.mdl",
			npcname = "npc_cat_sing",
			displayname = "Певица",
			pos = Vector(-48, 612, 36),
			ang = Angle(-90, 0, 0),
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
		close = {
			pos = Vector(45, 630, 65),
			ang = Angle(18.8, 127.8, 0),
			fov = 62,
		},
		stage = {
			pos = Vector(40, 560, 70),
			ang = Angle(11.1, 149.4, 0),
			fov = 62,
		},
	},

	flow = {
		cam("wide"),
		say("bar", "А, {player}.%%% У нас тут техническая проверка сцены.{cam:close@1.2}"),
		say("bar", "Не обращай внимания на серьёзные морды."),
		say("singer", "Слышишь?%%% Даже пустота сегодня притихла.{cam:stage@1.2}"),
		choice({
			{ text = "Спросить про бар", ["goto"] = "branch_bar" },
			{ text = "Спросить про сцену", ["goto"] = "branch_stage" },
		}),

		label("branch_bar"),
		say("bar", "Бар держится.%%% Стаканы чистые, счета грязные — всё как любишь."),
		jump("merge"),

		label("branch_stage"),
		say("singer", "Сцена тоже держится.%%% Правда, зрители иногда проваливаются в никуда."),
		jump("merge"),

		label("merge"),
		say("bar", "Ладно.%%% Если видишь этот текст, движок дожил до конца."),
		finish(),
	},
})
