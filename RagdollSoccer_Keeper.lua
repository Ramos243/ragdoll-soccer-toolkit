--!nonstrict
--[[
  RS Keeper - auto SAVE (mergulho) e auto SAIDA (smother) para o goleiro
  Futebol Ragdoll / Ragdoll Soccer. Precisa do RS Actions carregado antes
  (ele fornece o aprendizado de acoes, o disparo e a janela).

  STATUS HONESTO:
  - Nada aqui foi testado dentro do jogo. A previsao da bola e as decisoes de
    timing sao matematica pura, testadas isoladamente (incluindo simulacao).
  - COMO disparar mergulho/smother NAO e conhecido (as fontes discordam das
    teclas). Voce ensina: "Aprender: MERGULHO ESQ/DIR/..." e faz a acao no
    botao do jogo. Sem isso nada dispara.
  - Geometria do gol: voce marca os dois postes (fique em cima de cada um).
  - Velocidade do mergulho, alcance, tempos e restituicao do quique em CONFIG
    sao PREMISSAS, nao medidas (a restituicao e medida em runtime se a bola quicar).
  - Nenhum "Save" e garantido: a previsao assume bola com aceleracao constante
    entre quiques e chute sem desvio de rede/lag.
]]

local RunService = game:GetService("RunService")
local LocalPlayer = game:GetService("Players").LocalPlayer

local genv = (getgenv and getgenv()) or _G
if genv.RS_KEEPER_UNLOAD then
	pcall(genv.RS_KEEPER_UNLOAD)
end

local api = genv.RS_ACT_API
if not api then
	warn("RS Keeper: carregue o RS Actions primeiro (RagdollSoccer_Actions.lua).")
	return
end

----------------------------------------------------------------------
-- CONFIG (PREMISSAS - nao medidas neste jogo)
----------------------------------------------------------------------
local CONFIG = {
	GoalHeight = 8, -- studs (travessao), premissa
	GoalMargin = 0.5, -- folga lateral/altura para considerar "no gol" (escolhida por simulacao, ver README)
	DiveLatPad = 1.0, -- studs somados ao deslocamento ao calcular a antecedencia (incerteza da previsao)
	GKZoneRadius = 45, -- so age a menos disso do centro do gol
	MinShotSpeed = 35, -- studs/s; abaixo disso nao e chute
	HorizonSeconds = 1.8,
	SampleWindow = 0.5, -- s de historico da bola
	KickJump = 22, -- salto de velocidade entre amostras = chute/quique (corta a janela de ajuste)
	FitMinSpan = 0.05,
	MaxFitAccel = 160, -- studs/s^2, limite da aceleracao horizontal ajustada
	Restitution = 0.55, -- premissa; vira mediana medida se a bola quicar
	PredictDt = 1 / 120,

	CatchReach = 3.0, -- studs: dentro disso eu ja cubro sem mergulhar
	CatchHeight = 5, -- studs
	DiveSpeed = 22, -- studs/s lateral durante o mergulho, premissa
	DiveStartup = 0.10, -- s ate o mergulho "pegar", premissa
	DiveMaxReach = 11, -- studs, premissa
	DiveFireMargin = 0.04,
	GuideDiveSeconds = 0.5,

	SmotherMaxHeight = 4.5, -- studs
	SmotherBlockRadius = 3.5,
	SmotherLead = 0.30, -- s
	SmotherSpeedFactor = 1.8, -- velocidade do smother = WalkSpeed * fator, premissa
	SmotherMinRange = 2.5,
	SmotherRange = 16,
	RushZone = 30, -- studs do centro do gol
	RushLaneHalf = 4, -- studs de meia-largura da faixa de chute
	FacingDegrees = 50,
	CarrierDistance = 6,
	CarrierBallMaxSpeed = 35,

	SaveCooldown = 1.0,
	SmotherCooldown = 2.0,
}
if type(genv.RS_KEEPER_CONFIG) == "table" then
	for k, v in pairs(genv.RS_KEEPER_CONFIG) do
		CONFIG[k] = v
	end
end

--[[PURE_BEGIN]]
----------------------------------------------------------------------
-- Logica pura (sem Roblox). Plano XZ horizontal, Y vertical.
----------------------------------------------------------------------
local Logic = {}

function Logic.clamp(v, lo, hi)
	if v < lo then
		return lo
	elseif v > hi then
		return hi
	end
	return v
end

function Logic.dist(ax, az, bx, bz)
	local dx, dz = bx - ax, bz - az
	return math.sqrt(dx * dx + dz * dz)
end

function Logic.angleBetweenDeg(ax, az, cx, cz)
	local la = math.sqrt(ax * ax + az * az)
	local lc = math.sqrt(cx * cx + cz * cz)
	if la < 1e-6 or lc < 1e-6 then
		return nil
	end
	return math.deg(math.acos(Logic.clamp((ax * cx + az * cz) / (la * lc), -1, 1)))
end

function Logic.timeToContact(ax, az, avx, avz, bx, bz, bvx, bvz, r)
	local dx, dz = bx - ax, bz - az
	local vx, vz = bvx - avx, bvz - avz
	local c = dx * dx + dz * dz - r * r
	if c <= 0 then
		return 0
	end
	local a = vx * vx + vz * vz
	if a < 1e-9 then
		return nil
	end
	local b = dx * vx + dz * vz
	if b >= 0 then
		return nil
	end
	local disc = b * b - a * c
	if disc < 0 then
		return nil
	end
	return (-b - math.sqrt(disc)) / a
end

-- Distancia de um ponto ao segmento (a -> b).
function Logic.distPointSegment(px, pz, ax, az, bx, bz)
	local abx, abz = bx - ax, bz - az
	local len2 = abx * abx + abz * abz
	if len2 < 1e-12 then
		return Logic.dist(px, pz, ax, az)
	end
	local t = Logic.clamp(((px - ax) * abx + (pz - az) * abz) / len2, 0, 1)
	return Logic.dist(px, pz, ax + abx * t, az + abz * t)
end

function Logic.median(list)
	local n = #list
	if n == 0 then
		return nil
	end
	local c = {}
	for i = 1, n do
		c[i] = list[i]
	end
	table.sort(c)
	if n % 2 == 1 then
		return c[(n + 1) / 2]
	end
	return (c[n / 2] + c[n / 2 + 1]) / 2
end

local function det3(a, b, c, d, e, f, g, h, i)
	return a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
end

-- Minimos quadrados: v(tau) = c0 + c1*tau + 0.5*c2*tau^2 (tau = t - t_ultima, <= 0).
-- Retorna c0 (valor na ultima amostra), c1 (derivada), c2 (segunda derivada).
function Logic.fitQuadratic(taus, vals)
	local n = #taus
	if n < 3 then
		return nil
	end
	local S00, S01, S02, S11, S12, S22 = 0, 0, 0, 0, 0, 0
	local B0, B1, B2 = 0, 0, 0
	for i = 1, n do
		local t, v = taus[i], vals[i]
		local q = 0.5 * t * t
		S00 = S00 + 1
		S01 = S01 + t
		S02 = S02 + q
		S11 = S11 + t * t
		S12 = S12 + t * q
		S22 = S22 + q * q
		B0 = B0 + v
		B1 = B1 + t * v
		B2 = B2 + q * v
	end
	local D = det3(S00, S01, S02, S01, S11, S12, S02, S12, S22)
	if math.abs(D) < 1e-14 then
		return nil
	end
	local c0 = det3(B0, S01, S02, B1, S11, S12, B2, S12, S22) / D
	local c1 = det3(S00, B0, S02, S01, B1, S12, S02, B2, S22) / D
	local c2 = det3(S00, S01, B0, S01, S11, B1, S02, S12, B2) / D
	return c0, c1, c2
end

-- Minimos quadrados: v(tau) = c0 + c1*tau.
function Logic.fitLinear(taus, vals)
	local n = #taus
	if n < 2 then
		return nil
	end
	local st, sv, stt, stv = 0, 0, 0, 0
	for i = 1, n do
		local t, v = taus[i], vals[i]
		st = st + t
		sv = sv + v
		stt = stt + t * t
		stv = stv + t * v
	end
	local D = n * stt - st * st
	if math.abs(D) < 1e-14 then
		return nil
	end
	local c1 = (n * stv - st * sv) / D
	return (sv - c1 * st) / n, c1
end

-- samples: { {t,x,y,z}, ... } em ordem. Retorna o indice inicial da janela SEM chute/quique:
-- um salto de velocidade (diferencas finitas) maior que J corta tudo ate o intervalo seguinte.
function Logic.trimStart(samples, J)
	local n = #samples
	local start = 1
	local pvx, pvy, pvz
	for i = 1, n - 1 do
		local dt = samples[i + 1].t - samples[i].t
		if dt > 1e-4 then
			local vx = (samples[i + 1].x - samples[i].x) / dt
			local vy = (samples[i + 1].y - samples[i].y) / dt
			local vz = (samples[i + 1].z - samples[i].z) / dt
			if pvx then
				local dv = math.sqrt((vx - pvx) ^ 2 + (vy - pvy) ^ 2 + (vz - pvz) ^ 2)
				if dv > J then
					start = i + 1
				end
			end
			pvx, pvy, pvz = vx, vy, vz
		end
	end
	return start
end

-- Estado da bola na ultima amostra: posicao suavizada, velocidade e aceleracao (curva/atrito).
-- cfg: KickJump, FitMinSpan, MaxFitAccel, Gravity. Retorna est ou nil, motivo.
function Logic.estimateBallState(samples, cfg)
	local s0 = Logic.trimStart(samples, cfg.KickJump)
	local n = #samples - s0 + 1
	if n < 3 then
		return nil, "poucas amostras apos o chute"
	end
	local tl = samples[#samples].t
	local taus, xs, ys, zs = {}, {}, {}, {}
	for i = s0, #samples do
		local k = #taus + 1
		taus[k] = samples[i].t - tl
		xs[k], ys[k], zs[k] = samples[i].x, samples[i].y, samples[i].z
	end
	local span = -taus[1]
	if span < 1e-3 then
		return nil, "janela curta demais"
	end
	local est = { mode = "linear", n = n, span = span, ax = 0, az = 0, ay = -cfg.Gravity }
	if n >= 5 and span >= cfg.FitMinSpan * 2 then
		local x0, vx, ax = Logic.fitQuadratic(taus, xs)
		local y0, vy, ay = Logic.fitQuadratic(taus, ys)
		local z0, vz, az = Logic.fitQuadratic(taus, zs)
		if x0 and y0 and z0 then
			est.mode = "quad"
			est.x, est.y, est.z = x0, y0, z0
			est.vx, est.vy, est.vz = vx, vy, vz
			local ah = math.sqrt(ax * ax + az * az)
			if ah > cfg.MaxFitAccel then
				ax, az = ax * cfg.MaxFitAccel / ah, az * cfg.MaxFitAccel / ah
			end
			est.ax, est.az = ax, az
			if math.abs(ay + cfg.Gravity) <= 0.5 * cfg.Gravity then
				est.ay = ay
			end
		end
	end
	if est.mode == "linear" then
		local x0, vx = Logic.fitLinear(taus, xs)
		local y0, vy = Logic.fitLinear(taus, ys)
		local z0, vz = Logic.fitLinear(taus, zs)
		if not (x0 and y0 and z0) then
			return nil, "ajuste linear falhou"
		end
		est.x, est.y, est.z, est.vx, est.vy, est.vz = x0, y0, z0, vx, vy, vz
	end
	est.speed = math.sqrt(est.vx ^ 2 + est.vy ^ 2 + est.vz ^ 2)
	return est
end

-- goal a partir dos dois postes (A e B). Normal escolhida depois (orientGoal).
function Logic.goalFromPosts(ax, az, bx, bz)
	local w = Logic.dist(ax, az, bx, bz)
	if w < 4 then
		return nil
	end
	local tx, tz = (bx - ax) / w, (bz - az) / w
	return { cx = (ax + bx) / 2, cz = (az + bz) / 2, tx = tx, tz = tz, nx = -tz, nz = tx, halfWidth = w / 2, oriented = false }
end

-- Aponta a normal para o lado do campo (rx, rz = um ponto do campo, ex.: a bola).
function Logic.orientGoal(goal, rx, rz)
	local s = (rx - goal.cx) * goal.nx + (rz - goal.cz) * goal.nz
	if math.abs(s) < 1e-6 then
		return false
	end
	if s < 0 then
		goal.nx, goal.nz = -goal.nx, -goal.nz
	end
	goal.oriented = true
	return true
end

-- Integra a trajetoria ate cruzar a linha do gol (do lado do campo para o lado de dentro).
-- est: { x,y,z,vx,vy,vz,ax,az }; phys: { gravity, radius, floorY, restitution, horizon, dt }.
-- Retorna { t, lat, h, onTarget, x, z } ou nil, motivo.
function Logic.predictCrossing(est, goal, phys, cfg)
	local dt = phys.dt
	local x, y, z = est.x, est.y, est.z
	local vx, vy, vz = est.vx, est.vy, est.vz
	local ax, az = est.ax or 0, est.az or 0
	local side = (x - goal.cx) * goal.nx + (z - goal.cz) * goal.nz
	if side <= 0 then
		return nil, "bola ja esta do lado do gol"
	end
	local t = 0
	local floorTop = phys.floorY + phys.radius
	while t < phys.horizon do
		local ovx, ovz = vx, vz
		vx, vz = vx + ax * dt, vz + az * dt
		if vx * ovx + vz * ovz < 0 then
			vx, vz = 0, 0 -- atrito nao inverte o sentido
		end
		vy = vy - phys.gravity * dt
		local nx_, ny_, nz_ = x + vx * dt, y + vy * dt, z + vz * dt
		if ny_ < floorTop and vy < 0 then
			ny_ = floorTop
			vy = -vy * phys.restitution
			if vy < 2 then
				vy = 0
			end
		end
		local sideNew = (nx_ - goal.cx) * goal.nx + (nz_ - goal.cz) * goal.nz
		if sideNew <= 0 then
			local f = side / (side - sideNew)
			local cx_, cy_, cz_ = x + (nx_ - x) * f, y + (ny_ - y) * f, z + (nz_ - z) * f
			local lat = (cx_ - goal.cx) * goal.tx + (cz_ - goal.cz) * goal.tz
			local h = cy_ - floorTop
			local onTarget = math.abs(lat) <= goal.halfWidth + cfg.GoalMargin and h <= cfg.GoalHeight + cfg.GoalMargin and h >= -cfg.GoalMargin
			return { t = t + f * dt, lat = lat, h = h, onTarget = onTarget, x = cx_, z = cz_ }
		end
		x, y, z, side = nx_, ny_, nz_, sideNew
		t = t + dt
	end
	return nil, "nao cruza a linha no horizonte"
end

-- Bloqueio com smother: o smother parte na direcao do meu olhar; contato com a bola na altura certa.
-- Retorna ttc (s) ou nil.
function Logic.smotherBlock(me, est, cfg, gravity)
	local sp = math.max(me.speed, 1) * cfg.SmotherSpeedFactor
	local ttc = Logic.timeToContact(me.x, me.z, me.lx * sp, me.lz * sp, est.x, est.z, est.vx, est.vz, cfg.SmotherBlockRadius)
	if ttc == nil or ttc > cfg.HorizonSeconds then
		return nil
	end
	local hAt = est.y + est.vy * ttc - 0.5 * gravity * ttc * ttc
	if hAt > cfg.SmotherMaxHeight then
		return nil
	end
	return ttc
end

-- me: { x,z,lx,lz (olhar unitario),speed }. can = { diveL, diveR, dive, smother } (bool).
-- Retorna { action, side, delta, lead, fireNow, ... } ou nil, motivo.
function Logic.saveDecision(me, goal, est, pred, cfg, can, gravity)
	local myLat = (me.x - goal.cx) * goal.tx + (me.z - goal.cz) * goal.tz
	local delta = pred.lat - myLat
	local ad = math.abs(delta)
	if ad <= cfg.CatchReach and pred.h <= cfg.CatchHeight then
		return nil, "ja cubro o canto"
	end
	if can.smother and pred.h <= cfg.SmotherMaxHeight then
		local ttc = Logic.smotherBlock(me, est, cfg, gravity)
		if ttc then
			return { action = "smother", ttc = ttc, lead = cfg.SmotherLead, fireNow = ttc <= cfg.SmotherLead, reason = "bloqueio baixo" }
		end
	end
	if ad > cfg.DiveMaxReach * 1.4 then
		return nil, "canto inalcancavel"
	end
	local rx, rz = -me.lz, me.lx -- direita do meu olhar
	local side = (goal.tx * delta * rx + goal.tz * delta * rz) >= 0 and "R" or "L"
	local action
	if side == "L" and can.diveL then
		action = "diveL"
	elseif side == "R" and can.diveR then
		action = "diveR"
	elseif can.dive then
		action = "dive"
	else
		return nil, "nenhum mergulho aprendido para esse lado"
	end
	local lead = cfg.DiveStartup + (ad + (cfg.DiveLatPad or 0)) / cfg.DiveSpeed
	return { action = action, side = side, delta = delta, lead = lead, fireNow = pred.t <= lead + cfg.DiveFireMargin, reason = "mergulho" }
end

-- Portador adversario mais perto da bola.
function Logic.pickCarrier(ball, enemies, cfg)
	if ball.speed > cfg.CarrierBallMaxSpeed then
		return nil
	end
	local best, bestD = nil, math.huge
	for _, e in ipairs(enemies) do
		local d = Logic.dist(e.x, e.z, ball.x, ball.z)
		if d <= cfg.CarrierDistance and d < bestD then
			best, bestD = e, d
		end
	end
	return best
end

-- Saida do gol: portador vindo, eu entre ele e o gol, na faixa de chute, virado pra ele,
-- e o smother so dispara no ultimo momento em que ainda alcanca (nao cedo demais).
function Logic.rushDecision(me, goal, car, cfg, can)
	if not can.smother then
		return nil, "smother nao aprendido"
	end
	if Logic.dist(car.x, car.z, goal.cx, goal.cz) > cfg.RushZone then
		return nil, "portador longe do gol"
	end
	local depthCar = (car.x - goal.cx) * goal.nx + (car.z - goal.cz) * goal.nz
	local depthMe = (me.x - goal.cx) * goal.nx + (me.z - goal.cz) * goal.nz
	if depthCar <= 0 then
		return nil, "portador atras da linha"
	end
	if depthMe >= depthCar then
		return nil, "nao estou entre o portador e o gol"
	end
	if Logic.distPointSegment(me.x, me.z, car.x, car.z, goal.cx, goal.cz) > cfg.RushLaneHalf then
		return nil, "fora da faixa de chute"
	end
	local dCar = Logic.dist(me.x, me.z, car.x, car.z)
	if dCar > cfg.SmotherRange or dCar < cfg.SmotherMinRange then
		return nil, "fora do alcance do smother"
	end
	local ang = Logic.angleBetweenDeg(me.lx, me.lz, car.x - me.x, car.z - me.z)
	if ang == nil or ang > cfg.FacingDegrees then
		return nil, "nao estou virado pro portador"
	end
	local sp = math.max(me.speed, 1) * cfg.SmotherSpeedFactor
	-- o smother vai para onde estou virado (o script nao gira voce)
	local ttc = Logic.timeToContact(me.x, me.z, me.lx * sp, me.lz * sp, car.x, car.z, car.vx, car.vz, cfg.SmotherBlockRadius)
	if ttc == nil then
		return nil, "o smother nao alcanca"
	end
	if ttc > cfg.SmotherLead then
		return nil, "cedo demais, espere", ttc
	end
	return "smother", "ultimo momento que ainda alcanca", ttc
end
--[[PURE_END]]

----------------------------------------------------------------------
-- Estado do goleiro
----------------------------------------------------------------------
local log = api.log
local gk = { save = false, rush = false, guide = false }
local goalState = { a = nil, b = nil, goal = nil }
local samples = {}
local lastBallInst = nil
local bounceRatios = {}
local shotLockUntil = 0
local guideMove = nil
local GUIDE_STEP = "RS_Keeper_Guide"

api.registerAction("diveL", "MERGULHO ESQ", CONFIG.SaveCooldown)
api.registerAction("diveR", "MERGULHO DIR", CONFIG.SaveCooldown)
api.registerAction("dive", "MERGULHO (generico)", CONFIG.SaveCooldown)
api.registerAction("smother", "SMOTHER (saida)", CONFIG.SmotherCooldown)

local function myPos()
	local char = LocalPlayer.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not hrp then
		return nil
	end
	local p = hrp.Position
	if not api.isFiniteVec(p) then
		return nil
	end
	return p
end

local function markPost(which)
	local p = myPos()
	if not p then
		log("[!] Personagem indisponivel")
		return
	end
	goalState[which] = { x = p.X, z = p.Z }
	log(("[ok] Poste %s marcado em x=%.1f z=%.1f (fique EM CIMA do poste)"):format(which == "a" and "1" or "2", p.X, p.Z))
	if goalState.a and goalState.b then
		local g = Logic.goalFromPosts(goalState.a.x, goalState.a.z, goalState.b.x, goalState.b.z)
		if g then
			goalState.goal = g
			log(("[ok] Gol: largura %.1f studs, centro x=%.1f z=%.1f (lado do campo definido quando a bola aparecer longe)"):format(g.halfWidth * 2, g.cx, g.cz))
		else
			goalState.goal = nil
			log("[!] Postes muito proximos (<4 studs): marque de novo")
		end
	end
end

local function canFlags()
	return {
		diveL = api.ready("diveL"),
		diveR = api.ready("diveR"),
		dive = api.ready("dive"),
		smother = api.ready("smother"),
	}
end

local function tick()
	if not (gk.save or gk.rush) or not goalState.goal then
		api.auto.suppress = false
		return
	end
	local goal = goalState.goal
	local now = os.clock()
	local me = api.mySnapshot()
	if not me or api.isBlocked(me.hum) then
		return
	end
	local inZone = Logic.dist(me.x, me.z, goal.cx, goal.cz) <= CONFIG.GKZoneRadius
	api.auto.suppress = inZone
	if not inZone then
		samples = {}
		return
	end
	local ball = api.getBall()
	if not ball then
		samples = {}
		return
	end
	local bp = ball.Position
	if not api.isFiniteVec(bp) then
		return
	end
	if ball ~= lastBallInst then
		samples, lastBallInst = {}, ball
	end
	if not goal.oriented and Logic.dist(bp.X, bp.Z, goal.cx, goal.cz) >= 15 then
		Logic.orientGoal(goal, bp.X, bp.Z)
	end

	samples[#samples + 1] = { t = now, x = bp.X, y = bp.Y, z = bp.Z }
	while #samples > 2 and now - samples[1].t > CONFIG.SampleWindow do
		table.remove(samples, 1)
	end
	if not goal.oriented then
		return
	end

	local gravity = workspace.Gravity
	local radius = math.max(ball.Size.X, ball.Size.Y, ball.Size.Z) / 2
	local root = me.hum.RootPart
	local floorY = root and (root.Position.Y - me.hum.HipHeight - root.Size.Y / 2) or (bp.Y - radius)

	-- restituicao medida: razao entre velocidade vertical depois/antes de um quique
	if #samples >= 3 then
		local s1, s2, s3 = samples[#samples - 2], samples[#samples - 1], samples[#samples]
		local d1, d2 = s2.t - s1.t, s3.t - s2.t
		if d1 > 1e-4 and d2 > 1e-4 then
			local v1, v2 = (s2.y - s1.y) / d1, (s3.y - s2.y) / d2
			if v1 < -6 and v2 > 1 and (s2.y - radius - floorY) < 1.5 then
				bounceRatios[#bounceRatios + 1] = Logic.clamp(v2 / -v1, 0.1, 0.95)
				if #bounceRatios > 5 then
					table.remove(bounceRatios, 1)
				end
			end
		end
	end
	local restitution = (#bounceRatios >= 2) and Logic.median(bounceRatios) or CONFIG.Restitution

	local estCfg = { KickJump = CONFIG.KickJump, FitMinSpan = CONFIG.FitMinSpan, MaxFitAccel = CONFIG.MaxFitAccel, Gravity = gravity }
	local est = Logic.estimateBallState(samples, estCfg)
	local meL = { x = me.x, z = me.z, lx = me.lx, lz = me.lz, speed = me.speed }

	-- 1) bola em voo: prever cruzamento e decidir mergulho/smother
	if gk.save and est and est.speed >= CONFIG.MinShotSpeed and now >= shotLockUntil then
		local phys = { gravity = gravity, radius = radius, floorY = floorY, restitution = restitution, horizon = CONFIG.HorizonSeconds, dt = CONFIG.PredictDt }
		local pred = Logic.predictCrossing(est, goal, phys, CONFIG)
		if pred and pred.onTarget then
			local d = Logic.saveDecision(meL, goal, est, pred, CONFIG, canFlags(), gravity)
			if d and d.fireNow then
				shotLockUntil = now + 1.2
				if d.action == "dive" and gk.guide then
					local sgn = d.delta >= 0 and 1 or -1
					guideMove = { x = goal.tx * sgn, z = goal.tz * sgn, untilT = now + CONFIG.GuideDiveSeconds }
				end
				api.fire(d.action, ("chute %.0f st/s [%s] cruza em %.2fs lat %.1f alt %.1f (eu em %.1f) %s"):format(est.speed, est.mode, pred.t, pred.lat, pred.h, pred.lat - (d.delta or 0), d.reason))
				return
			end
		end
	end

	-- 2) saida com smother: portador vindo na faixa de chute
	if gk.rush and now >= shotLockUntil and api.ready("smother") then
		local enemies = {}
		for _, o in ipairs(api.snapshotOthers()) do
			if o.ally == false then
				enemies[#enemies + 1] = o
			end
		end
		local ballT = { x = bp.X, z = bp.Z, speed = est and est.speed or 0 }
		local car = Logic.pickCarrier(ballT, enemies, CONFIG)
		if car then
			local act, why, ttc = Logic.rushDecision(meL, goal, car, CONFIG, { smother = true })
			if act then
				shotLockUntil = now + 0.8
				api.fire("smother", ("saida: %s a %.1f; %s ttc=%.2f"):format(car.who, Logic.dist(me.x, me.z, car.x, car.z), why, ttc or 0))
			end
		end
	end
end

local function guideStep()
	if not guideMove then
		return
	end
	if os.clock() > guideMove.untilT then
		guideMove = nil
		return
	end
	local char = LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if hum then
		hum:Move(Vector3.new(guideMove.x, 0, guideMove.z), false)
	end
end
RunService:BindToRenderStep(GUIDE_STEP, Enum.RenderPriority.Character.Value + 1, function()
	pcall(guideStep)
end)

local keeperConn = RunService.Heartbeat:Connect(function()
	local ok, err = pcall(tick)
	if not ok then
		gk.save, gk.rush = false, false
		api.auto.suppress = false
		api.setOn("kSave", false)
		api.setOn("kRush", false)
		log("[erro] goleiro desligado: " .. tostring(err))
	end
end)
api.connections[#api.connections + 1] = keeperConn

----------------------------------------------------------------------
-- Botoes (na janela do RS Actions)
----------------------------------------------------------------------
api.addButton("kLDL", "Aprender: MERGULHO ESQ", 20, function()
	api.startLearn("diveL")
end)
api.addButton("kLDR", "Aprender: MERGULHO DIR", 21, function()
	api.startLearn("diveR")
end)
api.addButton("kLD", "Aprender: MERGULHO (generico)", 22, function()
	api.startLearn("dive")
end)
api.addButton("kLS", "Aprender: SMOTHER (saida)", 23, function()
	api.startLearn("smother")
end)
api.addButton("kP1", "GK: marcar POSTE 1", 24, function()
	markPost("a")
end)
api.addButton("kP2", "GK: marcar POSTE 2", 25, function()
	markPost("b")
end)
api.addButton("kSave", "Auto SAVE (mergulho)", 26, function()
	if not gk.save then
		if not goalState.goal then
			log("[!] Marque os dois postes primeiro.")
			return
		end
		local f = canFlags()
		if not (f.diveL or f.diveR or f.dive or f.smother) then
			log("[!] Aprenda ao menos um mergulho (ou o SMOTHER) primeiro.")
			return
		end
	end
	gk.save = not gk.save
	api.setOn("kSave", gk.save)
	log(gk.save and "[ok] Auto SAVE ligado (so dispara; so age dentro de " .. CONFIG.GKZoneRadius .. " studs do gol)" or "[ok] Auto SAVE desligado")
end)
api.addButton("kRush", "Auto SAIDA (smother)", 27, function()
	if not gk.rush then
		if not goalState.goal then
			log("[!] Marque os dois postes primeiro.")
			return
		end
		if not api.ready("smother") then
			log("[!] Aprenda o SMOTHER primeiro.")
			return
		end
	end
	gk.rush = not gk.rush
	api.setOn("kRush", gk.rush)
	log(gk.rush and "[ok] Auto SAIDA ligada (smother so no ultimo momento, na faixa de chute, virado pro portador)" or "[ok] Auto SAIDA desligada")
end)
api.addButton("kGuide", "Guiar mergulho generico (Move)", 28, function()
	gk.guide = not gk.guide
	api.setOn("kGuide", gk.guide)
	log(gk.guide and "[ok] Mergulho generico vai mover seu personagem para o lado do canto por 0,5s (so nesse caso)" or "[ok] Guia de mergulho desligada")
end)

local function unload()
	gk.save, gk.rush = false, false
	api.auto.suppress = false
	guideMove = nil
	pcall(function()
		RunService:UnbindFromRenderStep(GUIDE_STEP)
	end)
	pcall(function()
		keeperConn:Disconnect()
	end)
	genv.RS_KEEPER_UNLOAD = nil
end
genv.RS_KEEPER_UNLOAD = unload

log("RS Keeper carregado. Nada aqui foi testado dentro do jogo.")
log("GK: 1) marque POSTE 1 e POSTE 2 (em cima de cada poste)  2) 'Aprender' mergulhos/smother  3) ligue Auto SAVE / Auto SAIDA.")
