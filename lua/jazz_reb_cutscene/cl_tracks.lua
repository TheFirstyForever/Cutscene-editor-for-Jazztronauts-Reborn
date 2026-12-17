-- =============================================
-- [Cutscene] Треки: интерполяция клипов с easing (client)
-- =============================================
-- Независимый движок клипов. Клип — интерполяция pos/ang/fov по времени
-- на канале (камера или актёр). Канал один клип за раз: новый клип
-- завершает старый рывком на его конечное состояние.

JazzReb = JazzReb or {}
JazzReb.Cutscene = JazzReb.Cutscene or {}
local CS = JazzReb.Cutscene

CS.Ease = {
	linear = function(t) return t end,
	["in"]     = function(t) return t * t end,
	out        = function(t) return 1 - (1 - t) * (1 - t) end,
	inout      = function(t) return t * t * (3 - 2 * t) end,
	incubic    = function(t) return t * t * t end,
	outcubic   = function(t) local u = 1 - t return 1 - u * u * u end,
}

local function easefn(ease)
	if type(ease) == "function" then return ease end
	return CS.Ease[ease] or CS.Ease.inout
end
CS.EaseFn = easefn

-- ---------- camera spline: бесшовная цепочка пролётов ----------
-- Цепь скреплённых cammove-клипов компилируется в один клип канала
-- с clip.spline = { points = { {pos, ang, fov}, ... }, durs = {d1..dn} }.
-- Узел P[0] — состояние канала на старте клипа (pos_from/ang_from/fov_from),
-- узлы P[1..n] — цели клипов цепи; сегмент i ведёт P[i-1] -> P[i] за durs[i].
-- Кривая — неоднородный Catmull-Rom через Эрмита: касательная во внутреннем
-- узле i = (P[i+1]-P[i-1])/(T[i+1]-T[i-1]) — деление на реальное время обоих
-- соседних сегментов выравнивает скорость на стыке между коротким и длинным
-- блоком (C1-непрерывность при неравных длительностях). Краевые касательные
-- нулевые: цепь разгоняется из покоя и плавно останавливается в конце.

local function splineTan(pv, nv, dt)
	if not pv then return Vector(0, 0, 0) end
	return (nv - pv) / math.max(dt, 1e-4)
end

local function splineTanF(pv, nv, dt)
	if pv == nil then return 0 end
	return (nv - pv) / math.max(dt, 1e-4)
end

-- points: массив {pos=Vector, ang=Angle, fov=number}; durs: сек на сегмент.
-- p0pos/p0ang/p0fov — стартовая поза канала (узел 0); nil компонент →
-- дублируется первый вейпоинт (деградация без стартовой позы камеры).
function CS.BakeSplineData(points, durs, p0pos, p0ang, p0fov)
	local n = #points
	local pos, angc, fov, kt = {}, {}, {}, {}
	pos[0] = p0pos or points[1].pos
	fov[0] = p0fov or points[1].fov or 70
	local a0 = p0ang or points[1].ang or Angle(0, 0, 0)
	angc[0] = { p = a0.p, y = a0.y, r = a0.r }
	kt[0] = 0
	for i = 1, n do
		local pt = points[i]
		pos[i] = pt.pos
		fov[i] = pt.fov or fov[i - 1]
		-- развёртка углов по кратчайшему пути: каждая компонента
		-- продолжается от предыдущей без скачков через ±180
		local ra = pt.ang or Angle(angc[i - 1].p, angc[i - 1].y, angc[i - 1].r)
		angc[i] = {
			p = angc[i - 1].p + math.AngleDifference(ra.p, angc[i - 1].p),
			y = angc[i - 1].y + math.AngleDifference(ra.y, angc[i - 1].y),
			r = angc[i - 1].r + math.AngleDifference(ra.r, angc[i - 1].r),
		}
		kt[i] = kt[i - 1] + math.max(durs[i] or 0.05, 0.05)
	end
	-- касательные в единицах/сек; границы нулевые = старт/стоп из покоя
	local mpos, mang, mfov = {}, {}, {}
	mpos[0], mpos[n] = Vector(0, 0, 0), Vector(0, 0, 0)
	mang[0], mang[n] = { p = 0, y = 0, r = 0 }, { p = 0, y = 0, r = 0 }
	mfov[0], mfov[n] = 0, 0
	for i = 1, n - 1 do
		local dt = kt[i + 1] - kt[i - 1]
		mpos[i] = splineTan(pos[i - 1], pos[i + 1], dt)
		mang[i] = {
			p = splineTanF(angc[i - 1].p, angc[i + 1].p, dt),
			y = splineTanF(angc[i - 1].y, angc[i + 1].y, dt),
			r = splineTanF(angc[i - 1].r, angc[i + 1].r, dt),
		}
		mfov[i] = splineTanF(fov[i - 1], fov[i + 1], dt)
	end
	return { n = n, pos = pos, angc = angc, fov = fov, kt = kt,
		mpos = mpos, mang = mang, mfov = mfov }
end

-- кубический Эрмит для скаляра: касательные уже домножены на длительность
local function hermite(p0, p1, m0, m1, u)
	local u2, u3 = u * u, u * u * u
	return p0 * (2 * u3 - 3 * u2 + 1) + m0 * (u3 - 2 * u2 + u)
		+ p1 * (-2 * u3 + 3 * u2) + m1 * (u3 - u2)
end

-- Оценка запечённого сплайна на секунде t. Возвращает pos, ang, fov, done.
function CS.EvalBakedSpline(sp, t)
	local n, kt = sp.n, sp.kt
	if t <= 0 then
		local a = sp.angc[0]
		return sp.pos[0], Angle(a.p, a.y, a.r), sp.fov[0], n == 0
	end
	if t >= kt[n] then
		local a = sp.angc[n]
		return sp.pos[n], Angle(a.p, a.y, a.r), sp.fov[n], true
	end
	local i = 1
	while i < n and t >= kt[i] do i = i + 1 end
	local d = math.max(kt[i] - kt[i - 1], 1e-4)
	local u = (t - kt[i - 1]) / d
	local a, b = i - 1, i
	local pa, pb = sp.pos[a], sp.pos[b]
	local pos = Vector(
		hermite(pa.x, pb.x, sp.mpos[a].x * d, sp.mpos[b].x * d, u),
		hermite(pa.y, pb.y, sp.mpos[a].y * d, sp.mpos[b].y * d, u),
		hermite(pa.z, pb.z, sp.mpos[a].z * d, sp.mpos[b].z * d, u))
	local aa, ab = sp.angc[a], sp.angc[b]
	local am, bm = sp.mang[a], sp.mang[b]
	local ang = Angle(
		hermite(aa.p, ab.p, am.p * d, bm.p * d, u),
		hermite(aa.y, ab.y, am.y * d, bm.y * d, u),
		hermite(aa.r, ab.r, am.r * d, bm.r * d, u))
	local fov = hermite(sp.fov[a], sp.fov[b], sp.mfov[a] * d, sp.mfov[b] * d, u)
	return pos, ang, fov, false
end

-- Запекание сплайна клипа после того как StartClip резолвил *_from.
function CS.BakeClipSpline(clip)
	local sp = clip.spline
	if not sp or not sp.points or #sp.points < 1 then return end
	clip._spline = CS.BakeSplineData(sp.points, sp.durs or {},
		clip.pos_from, clip.ang_from, clip.fov_from)
end

-- ---------- bone pose: sparse offsets поверх секвенций ----------
-- Формат: bones[boneName] = { p=Vector, a=Angle, s=Vector, j=number }.
-- Entry — полная поза этой кости: отсутствующее поле означает нейтраль,
-- а не "оставить как было". Кости, которых нет в map, бит не трогает.

local BONE_ZERO_V = Vector(0, 0, 0)
local BONE_ZERO_A = Angle(0, 0, 0)
local BONE_ONE_V = Vector(1, 1, 1)

local function copyBoneEntry(e)
	local out = {}
	if e.p then out.p = Vector(e.p.x, e.p.y, e.p.z) end
	if e.a then out.a = Angle(e.a.p, e.a.y, e.a.r) end
	if e.s then out.s = Vector(e.s.x, e.s.y, e.s.z) end
	if e.j then out.j = e.j end
	return out
end

function CS.CopyBoneMap(map)
	local out = {}
	for name, e in pairs(map or {}) do
		out[name] = copyBoneEntry(e)
	end
	return out
end

function CS.LerpBoneEntry(from, to, f)
	from = from or {}
	to = to or {}
	local out = {}
	if from.p or to.p then
		out.p = LerpVector(f, from.p or BONE_ZERO_V, to.p or BONE_ZERO_V)
	end
	if from.a or to.a then
		out.a = LerpAngle(f, from.a or BONE_ZERO_A, to.a or BONE_ZERO_A)
	end
	if from.s or to.s then
		out.s = LerpVector(f, from.s or BONE_ONE_V, to.s or BONE_ONE_V)
	end
	if from.j or to.j then
		-- дискретный тип jiggle ведёт себя как anim-ключ: держим левое
		-- значение весь сегмент и переключаемся только на целевом ключе
		out.j = f < 1 and (from.j or 0) or (to.j or 0)
	end
	return out
end

-- Полная keyframe-интерполяция: union костей обеих поз; отсутствие кости
-- в keyframe считается нейтралью (редактор пишет явные reset-entry).
function CS.LerpBoneMap(from, to, f)
	local out = {}
	for name, e in pairs(from or {}) do
		out[name] = CS.LerpBoneEntry(e, (to or {})[name], f)
	end
	for name, e in pairs(to or {}) do
		if not (from or {})[name] then
			out[name] = CS.LerpBoneEntry(nil, e, f)
		end
	end
	return out
end

-- Переход sparse-патча runtime-бита: интерполируются только кости,
-- явно перечисленные в target; остальные продолжают жить в base.
function CS.LerpBonePatch(base, target, f)
	local out = {}
	for name, e in pairs(target or {}) do
		out[name] = CS.LerpBoneEntry((base or {})[name], e, f)
	end
	return out
end

function CS.MergeBoneMap(base, patch)
	local out = CS.CopyBoneMap(base)
	for name, e in pairs(patch or {}) do
		out[name] = copyBoneEntry(e)
	end
	return out
end

function CS.ApplyBonePose(ent, bones)
	if not IsValid(ent) or not bones then return end
	if (ent:GetBoneCount() or 0) <= 0 then ent:SetupBones() end
	ent.JazzReb_BoneIDs = ent.JazzReb_BoneIDs or {}
	for name, e in pairs(bones) do
		local id = ent.JazzReb_BoneIDs[name]
		if id == nil then
			id = ent:LookupBone(name) or -1
			ent.JazzReb_BoneIDs[name] = id
		end
		if id >= 0 then
			ent:ManipulateBonePosition(id, e.p or BONE_ZERO_V)
			ent:ManipulateBoneAngles(id, e.a or BONE_ZERO_A)
			ent:ManipulateBoneScale(id, e.s or BONE_ONE_V)
			ent:ManipulateBoneJiggle(id, e.j or 0)
		end
	end
end

function CS.PlayerIdleSequence(ent)
	if not IsValid(ent) then return nil end
	if ACT_HL2MP_IDLE and ent.SelectWeightedSequence then
		local seq = ent:SelectWeightedSequence(ACT_HL2MP_IDLE)
		if seq and seq >= 0 then return seq end
	end
	for _, want in ipairs({ "idle_all_01", "idle", "cidle_all" }) do
		local seq = ent:LookupSequence(want)
		if seq and seq >= 0 then return seq end
	end
	for _, seqname in pairs(ent:GetSequenceList() or {}) do
		if string.find(string.lower(tostring(seqname)), "idle", 1, true) then
			local seq = ent:LookupSequence(seqname)
			if seq and seq >= 0 then return seq end
		end
	end
	return nil
end

function CS.ApplyPlayerIdle(ent)
	local seq = CS.PlayerIdleSequence(ent)
	if not seq then return false end
	ent:ResetSequence(seq)
	ent:SetCycle(0)
	return true, seq
end

-- каналы: произвольный ключ (строка) -> клип
-- клип: {pos_from,pos_to, ang_from,ang_to, fov_from,fov_to, t0, dur, ease, ondone}
CS.Tracks = CS.Tracks or {}

-- Старт клипа. Все компоненты опциональны: nil-компонент не интерполируется.
-- from по умолчанию — текущее состояние канала (или явно переданное).
function CS.StartClip(channel, clip)
	local old = CS.Tracks[channel]
	-- новый клип стартует от текущего (прерванного) состояния канала,
	-- а при отсутствии активного клипа — от статичного остатка
	local curpos, curang, curfov
	if old then
		curpos, curang, curfov = CS.EvalClip(old)
	else
		local st = CS.ChannelStatic[channel]
		if st then curpos, curang, curfov = st.pos, st.ang, st.fov end
	end

	clip.pos_from = clip.pos_from or curpos
	clip.ang_from = clip.ang_from or curang
	clip.fov_from = clip.fov_from or curfov
	if clip.spline then CS.BakeClipSpline(clip) end
	clip.t0 = CurTime()
	clip.easefn = easefn(clip.ease)
	if old and old.ondone then pcall(old.ondone, true) end -- interrupted=true
	CS.Tracks[channel] = clip
end

-- Вычисляет состояние клипа на момент now (или CurTime()).
-- Возвращает pos, ang, fov (nil для незаданных компонентов) и флаг done.
function CS.EvalClip(clip, now)
	now = now or CurTime()
	if clip._spline then
		return CS.EvalBakedSpline(clip._spline, now - clip.t0)
	end
	local t = clip.dur > 0 and math.Clamp((now - clip.t0) / clip.dur, 0, 1) or 1
	local e = clip.easefn and clip.easefn(t) or t

	local pos, ang, fov
	if clip.pos_to then
		pos = LerpVector(e, clip.pos_from or clip.pos_to, clip.pos_to)
	end
	if clip.ang_to then
		ang = LerpAngle(e, clip.ang_from or clip.ang_to, clip.ang_to)
	end
	if clip.fov_to then
		fov = Lerp(e, clip.fov_from or clip.fov_to, clip.fov_to)
	end
	return pos, ang, fov, t >= 1
end

-- Текущее состояние канала (или nil если клипа нет)
function CS.GetChannelState(channel)
	local clip = CS.Tracks[channel]
	if not clip then return nil end
	local pos, ang, fov = CS.EvalClip(clip)
	return pos, ang, fov
end

-- Тик: завершённые клипы удаляются, их состояние переносится в "статичное"
-- хранилище канала, чтобы чтение после конца клипа давало финальные значения.
CS.ChannelStatic = CS.ChannelStatic or {}

JazzReb.Sched.Think("JazzReb_CS_TrackThink", function()
	for channel, clip in pairs(CS.Tracks) do
		local pos, ang, fov, done = CS.EvalClip(clip)
		if done then
			CS.ChannelStatic[channel] = {
				pos = pos or (CS.ChannelStatic[channel] or {}).pos,
				ang = ang or (CS.ChannelStatic[channel] or {}).ang,
				fov = fov or (CS.ChannelStatic[channel] or {}).fov,
			}
			CS.Tracks[channel] = nil
			if clip.ondone then pcall(clip.ondone, false) end
		end
	end
end)

-- Чтение актуального состояния: активный клип или статичный остаток
function CS.ReadChannel(channel)
	local clip = CS.Tracks[channel]
	if clip then
		return CS.EvalClip(clip)
	end
	local st = CS.ChannelStatic[channel]
	if st then return st.pos, st.ang, st.fov end
	return nil
end

function CS.ClearTracks()
	CS.Tracks = {}
	CS.ChannelStatic = {}
end
