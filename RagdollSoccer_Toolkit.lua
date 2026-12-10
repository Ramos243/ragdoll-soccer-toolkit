--!nonstrict
--[[
  RS Toolkit - Futebol Ragdoll / Ragdoll Soccer (Ragdoll Athletics)
  Arquivo unico, feito pra colar no Delta (mobile).

  STATUS HONESTO:
  - Nada aqui foi testado dentro do jogo. A logica pura (matematica de
    posicionamento, pontuacao de candidatos, formatacao do spy) foi testada
    isoladamente em Luau; o resto depende do jogo/executor.
  - Nomes de objetos, remotes e posicao dos gols NAO sao conhecidos. Em vez de
    inventar, o script ACHA/MEDE em runtime (botao "Scan" e "Espiar remotes").
  - Chute/slide/passe automaticos NAO existem aqui: dependem do remote que o
    jogo usa, que so o "Espiar remotes" revela.

  Valores em CONFIG sao PREMISSAS (marcadas), nao medidas.
  v2: gol adversario automatico ('SCORE HERE', heuristica), previsao/interceptacao da bola,
  HUD de mira, ESP de NPCs/goleiros e multiplicador de velocidade (nada disso verificado no jogo).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local LocalPlayer = Players.LocalPlayer

local genv = (getgenv and getgenv()) or _G
if genv.RS_TOOLKIT_UNLOAD then
	pcall(genv.RS_TOOLKIT_UNLOAD)
end

----------------------------------------------------------------------
-- CONFIG (PREMISSAS - nao medidas neste jogo)
----------------------------------------------------------------------
local CONFIG = {
	BallPath = nil, -- ex.: "Workspace.Ball" (se o auto-detect falhar, use o caminho do Scan)
	BallNamePatterns = { "ball", "bola", "soccer", "football", "futebol" }, -- premissa
	BallSizeMin = 0.8, -- studs, premissa
	BallSizeMax = 12, -- studs, premissa
	BallAcceptScore = 6, -- pontuacao minima pra aceitar uma bola (ver scoreBallCandidate)
	BallRescanInterval = 1.0, -- s; dobra a cada falha ate BallRescanMax
	BallRescanMax = 8.0,

	GoalNamePatterns = { "goal", "gol" }, -- premissa
	MaxGoalCandidates = 6,

	ChaseStopDistance = 3, -- studs, nao calibrado
	DefendFraction = 0.35, -- fracao da distancia gol->bola, nao calibrado
	DefendMinFromGoal = 10, -- studs, nao calibrado
	DefendMaxFromGoal = 40, -- studs, nao calibrado
	DefendClearRadius = 12, -- se a bola chegar nesse raio de mim, vou nela
	DefendHoldDistance = 2,
	AttackBehindDistance = 5, -- studs atras da bola, nao calibrado
	AttackAlignDegrees = 25, -- tolerancia de alinhamento, nao calibrado
	AttackOrbitStepDegrees = 35,

	SpyMaxLogPerSignature = 2,
	SpyQueueMax = 200,

	Lookahead = 0.2, -- s de previsao da bola em Defender/Atacar, nao calibrado
	InterceptMaxTime = 2.0, -- s, limite da previsao de interceptacao
	BallMaxPlausibleSpeed = 250, -- studs/s; acima disso a velocidade lida e ignorada

	AutoEnemyGoal = true, -- procura o texto "SCORE HERE" (seta do gol que seu time ataca, segundo um guia)
	AutoGoalPollInterval = 2.0,
	AutoGoalWorkspaceEvery = 5, -- a cada N leituras tambem varre o Workspace (mais pesado)

	KickReadyDistance = 8, -- studs ate a bola pra acender o aviso de chute, premissa
	AimAlignDegrees = 20, -- tolerancia da camera em relacao ao gol, nao calibrado
	AimPredictTime = 0.5, -- s, ponto amarelo = onde a bola estara

	SpeedMultiplier = 1.25, -- nao calibrado
	SpeedMultiplierSteps = { 1.15, 1.25, 1.4, 1.6 },
	SpeedCap = 60, -- studs/s, teto de seguranca

	NpcEspMax = 6,
}
if type(genv.RS_CONFIG) == "table" then
	for k, v in pairs(genv.RS_CONFIG) do
		CONFIG[k] = v
	end
end

--[[PURE_BEGIN]]
----------------------------------------------------------------------
-- Logica pura (sem Roblox): testada isoladamente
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

-- c = { name, sx, sy, sz, anchored, isBallShape, inCharacter }
function Logic.scoreBallCandidate(c, cfg)
	if c.inCharacter then
		return 0
	end
	local mx = math.max(c.sx, c.sy, c.sz)
	local mn = math.min(c.sx, c.sy, c.sz)
	if mx ~= mx or mn ~= mn or mn <= 0 or mx > cfg.BallSizeMax or mx < cfg.BallSizeMin then
		return 0
	end
	local score = 0
	local lname = string.lower(c.name)
	for _, p in ipairs(cfg.BallNamePatterns) do
		if string.find(lname, p, 1, true) then
			score = score + 4
			break
		end
	end
	if c.isBallShape then
		score = score + 2
	end
	if mx / mn <= 1.25 then
		score = score + 2
	end
	if not c.anchored then
		score = score + 1
	end
	return score
end

function Logic.describeValue(v, depth)
	depth = depth or 0
	local t = typeof(v)
	if t == "nil" then
		return "nil"
	elseif t == "boolean" then
		return tostring(v)
	elseif t == "number" then
		if v ~= v then
			return "NaN"
		elseif v == math.huge then
			return "inf"
		elseif v == -math.huge then
			return "-inf"
		end
		return string.format("%.4g", v)
	elseif t == "string" then
		if #v > 60 then
			return string.format("%q", string.sub(v, 1, 60)) .. "..."
		end
		return string.format("%q", v)
	elseif t == "Vector3" then
		return string.format("V3(%.2f,%.2f,%.2f)", v.X, v.Y, v.Z)
	elseif t == "CFrame" then
		local p = v.Position
		return string.format("CF(%.2f,%.2f,%.2f)", p.X, p.Y, p.Z)
	elseif t == "Instance" then
		return "Instance<" .. v.ClassName .. ":" .. v.Name .. ">"
	elseif t == "table" then
		if depth >= 2 then
			return "{...}"
		end
		local parts, n = {}, 0
		for k, val in pairs(v) do
			n = n + 1
			if n > 8 then
				parts[#parts + 1] = "..."
				break
			end
			parts[#parts + 1] = tostring(k) .. "=" .. Logic.describeValue(val, depth + 1)
		end
		return "{" .. table.concat(parts, ", ") .. "}"
	end
	return t
end

-- Ponto na linha gol->bola. Plano XZ (Y e a vertical; sem sinal de handedness necessario).
function Logic.defendTarget(gx, gz, bx, bz, frac, minD, maxD)
	local dx, dz = bx - gx, bz - gz
	local dist = math.sqrt(dx * dx + dz * dz)
	if dist < 1e-6 then
		return gx, gz
	end
	local d = Logic.clamp(dist * frac, minD, maxD)
	if d > dist then
		d = dist
	end
	return gx + dx / dist * d, gz + dz / dist * d
end

-- Retorna modo ("push" | "orbit" | "approach"), alvo x, alvo z.
-- Ideia: ficar do lado oposto ao gol adversario em relacao a bola e correr
-- atraves da bola em direcao ao gol.
function Logic.attackPlan(px, pz, bx, bz, gx, gz, behind, alignDeg, stepDeg)
	local ux, uz = bx - gx, bz - gz -- do gol para a bola
	local ul = math.sqrt(ux * ux + uz * uz)
	if ul < 1e-6 then
		return "approach", bx, bz
	end
	ux, uz = ux / ul, uz / ul

	local tx, tz = bx - px, bz - pz
	local pd = math.sqrt(tx * tx + tz * tz)
	local R = behind + 1

	if pd > 1e-6 then
		local cosA = (tx / pd) * (-ux) + (tz / pd) * (-uz)
		if cosA >= math.cos(math.rad(alignDeg)) and pd <= R * 1.8 then
			return "push", gx, gz
		end
	end

	if pd > R * 2.5 then
		return "approach", bx + ux * behind, bz + uz * behind
	end

	local thetaP = math.atan2(pz - bz, px - bx)
	local thetaT = math.atan2(uz, ux)
	local diff = (thetaT - thetaP + math.pi) % (2 * math.pi) - math.pi
	local step = math.rad(stepDeg)
	local th = thetaP + Logic.clamp(diff, -step, step)
	return "orbit", bx + R * math.cos(th), bz + R * math.sin(th)
end

-- Angulo em graus entre dois vetores no plano XZ; nil se algum for ~zero.
function Logic.angleBetweenDeg(ax, az, cx, cz)
	local la = math.sqrt(ax * ax + az * az)
	local lc = math.sqrt(cx * cx + cz * cz)
	if la < 1e-6 or lc < 1e-6 then
		return nil
	end
	local c = Logic.clamp((ax * cx + az * cz) / (la * lc), -1, 1)
	return math.deg(math.acos(c))
end

-- Menor t > 0 em que um jogador com velocidade s alcanca a bola (b + v*t), limitado a tMax.
-- Retorna x, z do ponto de interceptacao e o t usado. Sem solucao: ponto da bola em tMax.
function Logic.interceptPoint(px, pz, bx, bz, vx, vz, s, tMax)
	if s < 1e-3 then
		s = 1e-3
	end
	local dx, dz = bx - px, bz - pz
	local a = vx * vx + vz * vz - s * s
	local b = 2 * (dx * vx + dz * vz)
	local c = dx * dx + dz * dz
	local t = nil
	if math.abs(a) < 1e-9 then
		if math.abs(b) > 1e-9 then
			local cand = -c / b
			if cand > 1e-6 then
				t = cand
			end
		end
	else
		local disc = b * b - 4 * a * c
		if disc >= 0 then
			local sq = math.sqrt(disc)
			local t1, t2 = (-b - sq) / (2 * a), (-b + sq) / (2 * a)
			if t1 > t2 then
				t1, t2 = t2, t1
			end
			if t1 > 1e-6 then
				t = t1
			elseif t2 > 1e-6 then
				t = t2
			end
		end
	end
	if c < 1e-12 then
		t = 0 -- ja estou na bola
	elseif t == nil or t > tMax then
		t = tMax
	end
	return bx + vx * t, bz + vz * t, t
end

-- Multiplica a velocidade que o JOGO definiu. `applied` = ultimo valor que eu escrevi.
-- Se o valor lido difere do que escrevi, o jogo mudou (corrida, respawn): vira a nova base.
-- Retorna base, alvo, changed (true quando o jogo trocou o valor).
function Logic.nextSpeed(cur, applied, base, mult, cap)
	local changed = false
	if applied == nil or base == nil or math.abs(cur - applied) > 1e-3 then
		base = cur
		changed = applied ~= nil
	end
	local target = base * mult
	if target > cap then
		target = math.max(cap, base) -- o teto nunca deixa mais lento que o valor original do jogo
	end
	return base, target, changed
end
--[[PURE_END]]

----------------------------------------------------------------------
-- Estado compartilhado (sobrevive a re-execucao; o hook do spy e instalado 1x)
----------------------------------------------------------------------
local shared = genv.RS_SHARED
if not shared then
	shared = { spyEnabled = false, queue = {}, dropped = 0, hooked = false }
	genv.RS_SHARED = shared
end

local connections = {}
local STEP_NAME = "RS_Toolkit_Move"

local state = {
	ball = nil,
	lastBallScan = 0,
	scanInterval = CONFIG.BallRescanInterval,
	ownGoal = nil, -- { x, z }
	enemyGoal = nil, -- { x, z }
	enemyGoalSource = nil, -- "auto" | "manual" | nil
	mode = nil, -- "chase" | "defend" | "attack" | nil
	esp = { ball = false, players = false, npcs = false, goals = false },
}
local spyStats = {}
local fullLog = {}
local displayText = ""

----------------------------------------------------------------------
-- GUI base + log
----------------------------------------------------------------------
local function makeGuiParent()
	local ok, hui = pcall(function()
		return gethui and gethui()
	end)
	if ok and hui then
		return hui
	end
	local ok2, core = pcall(function()
		return game:GetService("CoreGui")
	end)
	if ok2 and core then
		return core
	end
	return LocalPlayer:WaitForChild("PlayerGui")
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "RS_Toolkit"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 999
screenGui.Parent = makeGuiParent()

local espFolder = Instance.new("Folder")
espFolder.Name = "esp"
espFolder.Parent = screenGui

local logScroll, logBox
local function log(msg)
	fullLog[#fullLog + 1] = msg
	displayText = displayText .. msg .. "\n"
	if #displayText > 9000 then
		displayText = string.sub(displayText, #displayText - 8000)
	end
	if logBox then
		logBox.Text = displayText
		task.defer(function()
			if logScroll and logScroll.Parent then
				logScroll.CanvasPosition = Vector2.new(0, 1e6)
			end
		end)
	end
end

local function pathOf(inst)
	local ok, n = pcall(function()
		return inst:GetFullName()
	end)
	return ok and n or tostring(inst)
end

----------------------------------------------------------------------
-- Deteccao: bola e gols (heuristica sobre premissas de CONFIG)
----------------------------------------------------------------------
local function isFiniteVec(v)
	return v.X == v.X and v.Y == v.Y and v.Z == v.Z and math.abs(v.X) < 1e6 and math.abs(v.Y) < 1e6 and math.abs(v.Z) < 1e6
end

local function isInCharacter(part)
	local cur = part.Parent
	local depth = 0
	while cur and cur ~= workspace and depth < 10 do
		if cur:IsA("Model") and cur:FindFirstChildOfClass("Humanoid") then
			return true
		end
		cur = cur.Parent
		depth = depth + 1
	end
	return false
end

local function collectBallCandidates(minScore)
	local out = {}
	for _, d in ipairs(workspace:GetDescendants()) do
		if d:IsA("BasePart") then
			local s = d.Size
			local c = {
				name = d.Name,
				sx = s.X,
				sy = s.Y,
				sz = s.Z,
				anchored = d.Anchored,
				isBallShape = d:IsA("Part") and d.Shape == Enum.PartType.Ball,
				inCharacter = false,
			}
			local sc = Logic.scoreBallCandidate(c, CONFIG)
			if sc >= minScore then
				if isInCharacter(d) then
					sc = 0
				end
				if sc >= minScore then
					out[#out + 1] = { part = d, score = sc }
				end
			end
		end
	end
	table.sort(out, function(a, b)
		return a.score > b.score
	end)
	return out
end

local function toPart(inst)
	if not inst then
		return nil
	end
	if inst:IsA("BasePart") then
		return inst
	end
	if inst:IsA("Model") then
		return inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

local function resolvePath(path)
	local cur = game
	for seg in string.gmatch(path, "[^%.]+") do
		cur = cur and cur:FindFirstChild(seg)
		if not cur then
			return nil
		end
	end
	return cur
end

local function isValidBall(p)
	if typeof(p) ~= "Instance" or not p:IsA("BasePart") then
		return false
	end
	if p.Parent == nil or not p:IsDescendantOf(workspace) then
		return false
	end
	return isFiniteVec(p.Position)
end

local function findBall()
	if CONFIG.BallPath then
		return toPart(resolvePath(CONFIG.BallPath))
	end
	local list = collectBallCandidates(CONFIG.BallAcceptScore)
	return list[1] and list[1].part or nil
end

local function getBall()
	if state.ball and isValidBall(state.ball) then
		return state.ball
	end
	local now = os.clock()
	if now - state.lastBallScan < state.scanInterval then
		return nil
	end
	state.lastBallScan = now
	local found = findBall()
	if found and isValidBall(found) then
		if found ~= state.ball then
			log("[ok] Bola: " .. pathOf(found))
		end
		state.ball = found
		state.scanInterval = CONFIG.BallRescanInterval
		return found
	end
	if state.ball ~= nil or state.scanInterval == CONFIG.BallRescanInterval then
		log("[!] Bola nao encontrada (premissa de nome/tamanho). Rode o Scan e use CONFIG.BallPath.")
	end
	state.ball = nil
	state.scanInterval = math.min(state.scanInterval * 2, CONFIG.BallRescanMax)
	return nil
end

local function collectGoalCandidates(limit)
	local out, seen = {}, {}
	local function add(part, why)
		if part and not seen[part] and #out < limit then
			seen[part] = true
			out[#out + 1] = { part = part, why = why }
		end
	end
	for _, d in ipairs(workspace:GetDescendants()) do
		if #out >= limit then
			break
		end
		if d:IsA("BasePart") then
			local lname = string.lower(d.Name)
			for _, p in ipairs(CONFIG.GoalNamePatterns) do
				if string.find(lname, p, 1, true) and not isInCharacter(d) then
					add(d, "nome")
					break
				end
			end
		elseif d:IsA("TextLabel") and string.find(string.lower(d.Text), "score", 1, true) then
			local g = d:FindFirstAncestorWhichIsA("SurfaceGui") or d:FindFirstAncestorWhichIsA("BillboardGui")
			local adornee = g and (g.Adornee or g.Parent)
			if adornee and adornee:IsA("BasePart") then
				add(adornee, "texto 'score'")
			end
		end
	end
	return out
end

----------------------------------------------------------------------
-- Scan (mede a estrutura do jogo; saida pra colar de volta)
----------------------------------------------------------------------
local function worldPosOf(inst)
	if typeof(inst) ~= "Instance" then
		return nil
	end
	if inst:IsA("BasePart") then
		return inst.Position
	elseif inst:IsA("Attachment") then
		return inst.WorldPosition
	elseif inst:IsA("Model") then
		local ok, cf = pcall(function()
			return inst:GetPivot()
		end)
		if ok then
			return cf.Position
		end
	end
	return nil
end

-- Procura o texto "SCORE HERE" (seta verde que, segundo um guia, aponta o gol que seu time ataca).
-- Retorna { label, gui, pos, shown }. `pos` e nil se o texto esta numa tela 2D (sem posicao no mundo).
local function findScoreHere(includeWorkspace)
	local roots = {}
	local pg = LocalPlayer:FindFirstChild("PlayerGui")
	if pg then
		roots[#roots + 1] = pg
	end
	if includeWorkspace then
		roots[#roots + 1] = workspace
	end
	local out = {}
	for _, root in ipairs(roots) do
		for _, d in ipairs(root:GetDescendants()) do
			if d:IsA("TextLabel") and string.find(string.lower(d.Text), "score here", 1, true) then
				local g = d:FindFirstAncestorWhichIsA("BillboardGui") or d:FindFirstAncestorWhichIsA("SurfaceGui")
				local pos = nil
				local shown = d.Visible
				if g then
					pos = worldPosOf(g.Adornee) or worldPosOf(g.Parent)
					if not g.Enabled then
						shown = false
					end
				end
				local sg = d:FindFirstAncestorWhichIsA("ScreenGui")
				if sg and not sg.Enabled then
					shown = false
				end
				out[#out + 1] = { label = d, gui = g, pos = pos, shown = shown }
			end
		end
	end
	return out
end

-- Modelos com Humanoid que NAO sao jogadores (goleiros/NPCs, se existirem).
local function listNpcModels(limit)
	local out = {}
	for _, d in ipairs(workspace:GetDescendants()) do
		if d:IsA("Humanoid") then
			local m = d.Parent
			if m and m:IsA("Model") and Players:GetPlayerFromCharacter(m) == nil then
				out[#out + 1] = m
				if #out >= limit then
					break
				end
			end
		end
	end
	return out
end

local goalPolls = 0
local function pollEnemyGoal()
	if state.enemyGoalSource == "manual" then
		return
	end
	goalPolls = goalPolls + 1
	local list = findScoreHere(goalPolls % CONFIG.AutoGoalWorkspaceEvery == 1)
	for _, f in ipairs(list) do
		if f.pos and f.shown and isFiniteVec(f.pos) then
			local prev = state.enemyGoal
			state.enemyGoal = { x = f.pos.X, z = f.pos.Z }
			state.enemyGoalSource = "auto"
			if not prev or math.abs(prev.x - f.pos.X) + math.abs(prev.z - f.pos.Z) > 10 then
				log(("[ok] Gol adversario (SCORE HERE) em x=%.1f z=%.1f via %s"):format(f.pos.X, f.pos.Z, pathOf(f.label)))
			end
			return
		end
	end
end
local function ballDetail(p)
	local sz = p.Size
	log(("  %s [%s] size=%.2f,%.2f,%.2f"):format(pathOf(p), p.ClassName, sz.X, sz.Y, sz.Z))
	log(
		("    anchored=%s canCollide=%s mass=%.2f speed=%.1f"):format(
			tostring(p.Anchored),
			tostring(p.CanCollide),
			p.AssemblyMass,
			p.AssemblyLinearVelocity.Magnitude
		)
	)
	if isnetworkowner then
		local ok, r = pcall(isnetworkowner, p)
		log("    isnetworkowner=" .. (ok and tostring(r) or "erro"))
	end
	local kinds, n = {}, 0
	for _, ch in ipairs(p:GetChildren()) do
		n = n + 1
		if n <= 12 then
			kinds[#kinds + 1] = ch.ClassName .. ":" .. ch.Name
		end
	end
	log("    filhos(" .. n .. "): " .. table.concat(kinds, ", "))
	for k, v in pairs(p:GetAttributes()) do
		log("    attr " .. k .. " = " .. Logic.describeValue(v))
	end
end

local function runScan()
	log("=== SCAN ===")
	local ex = "?"
	if identifyexecutor then
		local ok, a, b = pcall(identifyexecutor)
		if ok then
			ex = tostring(a) .. (b and (" " .. tostring(b)) or "")
		end
	end
	log(("Executor: %s"):format(ex))
	log(("PlaceId=%s GameId=%s PlaceVersion=%s"):format(game.PlaceId, game.GameId, game.PlaceVersion))

	local caps = {}
	for _, n in ipairs({ "hookmetamethod", "getnamecallmethod", "newcclosure", "setclipboard", "writefile", "gethui", "isnetworkowner", "decompile", "firetouchinterest", "Drawing" }) do
		caps[#caps + 1] = n .. "=" .. (genv[n] ~= nil and "sim" or "nao")
	end
	log("Funcoes do executor: " .. table.concat(caps, " "))

	local char = LocalPlayer.Character
	if char then
		local hum = char:FindFirstChildOfClass("Humanoid")
		local counts = { parts = 0, Motor6D = 0, BallSocketConstraint = 0, HingeConstraint = 0 }
		for _, d in ipairs(char:GetDescendants()) do
			if d:IsA("BasePart") then
				counts.parts = counts.parts + 1
			elseif counts[d.ClassName] then
				counts[d.ClassName] = counts[d.ClassName] + 1
			end
		end
		log(("Personagem: %s parts=%d Motor6D=%d BallSocket=%d Hinge=%d"):format(char.Name, counts.parts, counts.Motor6D, counts.BallSocketConstraint, counts.HingeConstraint))
		if hum then
			log(("Humanoid: RigType=%s WalkSpeed=%.1f JumpPower=%.1f JumpHeight=%.1f HipHeight=%.2f state=%s"):format(hum.RigType.Name, hum.WalkSpeed, hum.JumpPower, hum.JumpHeight, hum.HipHeight, hum:GetState().Name))
		else
			log("Humanoid: NAO ENCONTRADO (movimento do jogo e custom; Perseguir/Defender/Atacar nao vao funcionar)")
		end
		for k, v in pairs(char:GetAttributes()) do
			log("  attr char " .. k .. " = " .. Logic.describeValue(v))
		end
	else
		log("Personagem: ainda nao carregou")
	end
	for k, v in pairs(LocalPlayer:GetAttributes()) do
		log("  attr player " .. k .. " = " .. Logic.describeValue(v))
	end

	local teamNames = {}
	local okT, teamsSvc = pcall(function()
		return game:GetService("Teams")
	end)
	if okT then
		for _, t in ipairs(teamsSvc:GetTeams()) do
			teamNames[#teamNames + 1] = t.Name
		end
	end
	log("Teams: [" .. table.concat(teamNames, ", ") .. "] meu time: " .. (LocalPlayer.Team and LocalPlayer.Team.Name or "nenhum"))
	for _, pl in ipairs(Players:GetPlayers()) do
		log(("  jogador %s time=%s char=%s"):format(pl.Name, pl.Team and pl.Team.Name or "-", tostring(pl.Character ~= nil)))
	end

	log("--- Workspace (filhos diretos) ---")
	local n = 0
	for _, ch in ipairs(workspace:GetChildren()) do
		n = n + 1
		if n <= 60 then
			log(("  %s [%s] filhos=%d"):format(ch.Name, ch.ClassName, #ch:GetChildren()))
		end
	end
	log("  total: " .. n)

	log("--- Candidatas a bola (nome/forma/tamanho) ---")
	local balls = collectBallCandidates(4)
	if #balls == 0 then
		log("  nenhuma com pontuacao >= 4")
	end
	for i = 1, math.min(#balls, 6) do
		log(("  #%d score=%d"):format(i, balls[i].score))
		ballDetail(balls[i].part)
	end

	log("--- Candidatas a gol ---")
	local goals = collectGoalCandidates(12)
	for _, g in ipairs(goals) do
		local p = g.part.Position
		log(("  %s [%s] pos=%.1f,%.1f,%.1f (%s)"):format(pathOf(g.part), g.part.ClassName, p.X, p.Y, p.Z, g.why))
	end
	if #goals == 0 then
		log("  nenhuma")
	end

	log("--- 'SCORE HERE' (seta do gol adversario, segundo guia) ---")
	local sh = findScoreHere(true)
	for _, f in ipairs(sh) do
		log(
			("  %s | gui=%s shown=%s pos=%s"):format(
				pathOf(f.label),
				f.gui and f.gui.ClassName or "nenhum",
				tostring(f.shown),
				f.pos and ("%.1f,%.1f,%.1f"):format(f.pos.X, f.pos.Y, f.pos.Z) or "sem posicao no mundo"
			)
		)
	end
	if #sh == 0 then
		log("  nao encontrado agora (pode so aparecer no kickoff)")
	end

	log("--- NPCs com Humanoid (goleiros?) ---")
	local npcs = listNpcModels(12)
	for _, m in ipairs(npcs) do
		local root = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
		log(("  %s pos=%s"):format(pathOf(m), root and ("%.1f,%.1f,%.1f"):format(root.Position.X, root.Position.Y, root.Position.Z) or "?"))
	end
	if #npcs == 0 then
		log("  nenhum")
	end

	log("--- Remotes em ReplicatedStorage ---")
	local rc = 0
	for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
		local c = d.ClassName
		if c == "RemoteEvent" or c == "RemoteFunction" or c == "UnreliableRemoteEvent" then
			rc = rc + 1
			if rc <= 150 then
				log(("  %s [%s]"):format(pathOf(d), c))
			end
		end
	end
	log("  total: " .. rc)

	log("--- LocalScripts/ModuleScripts do jogador (so nomes) ---")
	local sc = 0
	local function listScripts(root)
		if not root then
			return
		end
		for _, d in ipairs(root:GetDescendants()) do
			if d:IsA("LocalScript") or d:IsA("ModuleScript") then
				sc = sc + 1
				if sc <= 40 then
					log("  " .. pathOf(d) .. " [" .. d.ClassName .. "]")
				end
			end
		end
	end
	listScripts(LocalPlayer:FindFirstChild("PlayerGui"))
	listScripts(LocalPlayer:FindFirstChild("PlayerScripts"))
	log("  total: " .. sc)
	log("=== FIM DO SCAN ===")
end

----------------------------------------------------------------------
-- Spy de remotes (descobre o remote do chute/slide/passe)
----------------------------------------------------------------------
local function installSpy()
	if shared.hooked then
		return true
	end
	if not (hookmetamethod and getnamecallmethod and newcclosure) then
		return false, "executor sem hookmetamethod/getnamecallmethod/newcclosure"
	end
	local ok, err = pcall(function()
		local old
		old = hookmetamethod(
			game,
			"__namecall",
			newcclosure(function(self, ...)
				local method = getnamecallmethod()
				if shared.spyEnabled and (method == "FireServer" or method == "InvokeServer") and typeof(self) == "Instance" then
					local q = shared.queue
					if #q < CONFIG.SpyQueueMax then
						q[#q + 1] = { remote = self, method = method, args = table.pack(...) }
					else
						shared.dropped = shared.dropped + 1
					end
				end
				return old(self, ...)
			end)
		)
	end)
	if not ok then
		return false, tostring(err)
	end
	shared.hooked = true
	return true
end

local function drainSpy()
	local q = shared.queue
	if #q == 0 then
		return
	end
	shared.queue = {}
	for _, e in ipairs(q) do
		local okc, cls = pcall(function()
			return e.remote.ClassName
		end)
		if okc and (cls == "RemoteEvent" or cls == "RemoteFunction" or cls == "UnreliableRemoteEvent") then
			local full = pathOf(e.remote)
			local types = {}
			for i = 1, e.args.n do
				types[i] = typeof(e.args[i])
			end
			local sig = full .. "|" .. e.method .. "|" .. table.concat(types, ",")
			local st = spyStats[sig]
			if not st then
				st = { count = 0, logged = 0 }
				spyStats[sig] = st
			end
			st.count = st.count + 1
			if st.logged < CONFIG.SpyMaxLogPerSignature then
				st.logged = st.logged + 1
				local descs = {}
				for i = 1, e.args.n do
					descs[i] = Logic.describeValue(e.args[i])
				end
				log(("[SPY] %s:%s(%s)"):format(full, e.method, table.concat(descs, ", ")))
			end
		end
	end
end

----------------------------------------------------------------------
-- ESP
----------------------------------------------------------------------
local GREEN, RED, YELLOW, WHITE = Color3.fromRGB(60, 220, 90), Color3.fromRGB(240, 70, 70), Color3.fromRGB(255, 210, 60), Color3.fromRGB(255, 255, 255)

local function sameTeam(a, b)
	if a.Team ~= nil and b.Team ~= nil then
		return a.Team == b.Team
	end
	return nil -- desconhecido
end

local function makeHighlight(adornee, color)
	local hl = Instance.new("Highlight")
	hl.Adornee = adornee
	hl.FillColor = color
	hl.OutlineColor = color
	hl.FillTransparency = 0.6
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.Parent = espFolder
	return hl
end

local function makeLabel(adornee, text, color)
	local bb = Instance.new("BillboardGui")
	bb.Adornee = adornee
	bb.AlwaysOnTop = true
	bb.Size = UDim2.new(0, 160, 0, 22)
	bb.StudsOffset = Vector3.new(0, 3, 0)
	bb.Parent = espFolder
	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, 0, 1, 0)
	lbl.BackgroundTransparency = 1
	lbl.TextColor3 = color
	lbl.TextStrokeTransparency = 0.3
	lbl.Font = Enum.Font.GothamBold
	lbl.TextSize = 14
	lbl.Text = text
	lbl.Parent = bb
	return bb, lbl
end

local ballEsp = nil
local playerEsp = {}
local goalEsp = {}

local function destroyBallEsp()
	if ballEsp then
		pcall(function()
			ballEsp.hl:Destroy()
			ballEsp.bb:Destroy()
		end)
		ballEsp = nil
	end
end

local function updateBallEsp()
	local ball = getBall()
	if not ball then
		destroyBallEsp()
		return
	end
	if not ballEsp or ballEsp.target ~= ball then
		destroyBallEsp()
		local hl = makeHighlight(ball, YELLOW)
		local bb, lbl = makeLabel(ball, "BOLA", YELLOW)
		ballEsp = { hl = hl, bb = bb, lbl = lbl, target = ball }
	end
	local hrp = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
	if hrp then
		ballEsp.lbl.Text = ("BOLA %d"):format((ball.Position - hrp.Position).Magnitude)
	end
end

local function refreshPlayerEsp()
	local seen = {}
	for _, pl in ipairs(Players:GetPlayers()) do
		if pl ~= LocalPlayer and pl.Character then
			seen[pl] = true
			local rec = playerEsp[pl]
			if not rec or rec.char ~= pl.Character or rec.hl.Parent == nil then
				if rec then
					rec.hl:Destroy()
				end
				rec = { hl = makeHighlight(pl.Character, WHITE), char = pl.Character }
				playerEsp[pl] = rec
			end
			local st = sameTeam(LocalPlayer, pl)
			local col = (st == true and GREEN) or (st == false and RED) or YELLOW
			rec.hl.FillColor = col
			rec.hl.OutlineColor = col
		end
	end
	for pl, rec in pairs(playerEsp) do
		if not seen[pl] then
			rec.hl:Destroy()
			playerEsp[pl] = nil
		end
	end
end

local function destroyPlayerEsp()
	for pl, rec in pairs(playerEsp) do
		pcall(function()
			rec.hl:Destroy()
		end)
		playerEsp[pl] = nil
	end
end

local function buildGoalEsp()
	for _, g in ipairs(collectGoalCandidates(CONFIG.MaxGoalCandidates)) do
		local bb = makeLabel(g.part, "GOL? " .. g.part.Name, WHITE)
		goalEsp[#goalEsp + 1] = bb
	end
	log(("[ok] ESP gols: %d candidato(s) (heuristica por nome/texto)"):format(#goalEsp))
end

local function destroyGoalEsp()
	for i, bb in ipairs(goalEsp) do
		pcall(function()
			bb:Destroy()
		end)
		goalEsp[i] = nil
	end
end

local ORANGE = Color3.fromRGB(255, 150, 40)
local npcEsp = {}

local function refreshNpcEsp()
	local seen = {}
	for _, m in ipairs(listNpcModels(CONFIG.NpcEspMax)) do
		seen[m] = true
		local hl = npcEsp[m]
		if not hl or hl.Parent == nil then
			hl = makeHighlight(m, ORANGE)
			npcEsp[m] = hl
		end
	end
	for m, hl in pairs(npcEsp) do
		if not seen[m] then
			pcall(function()
				hl:Destroy()
			end)
			npcEsp[m] = nil
		end
	end
end

local function destroyNpcEsp()
	for m, hl in pairs(npcEsp) do
		pcall(function()
			hl:Destroy()
		end)
		npcEsp[m] = nil
	end
end

----------------------------------------------------------------------
-- Movimento assistido (Perseguir / Defender / Atacar)
----------------------------------------------------------------------
local controls = nil
task.spawn(function()
	local ps = LocalPlayer:WaitForChild("PlayerScripts", 5)
	local pm = ps and ps:WaitForChild("PlayerModule", 5)
	if pm then
		local ok, mod = pcall(require, pm)
		if ok and type(mod) == "table" and mod.GetControls then
			controls = mod:GetControls()
		end
	end
	if not controls then
		log("[!] PlayerModule indisponivel: o assistente nao detecta seu joystick (ele dirige sempre que ligado).")
	end
end)

local function userIsSteering()
	if not controls then
		return false
	end
	local ok, v = pcall(function()
		return controls:GetMoveVector()
	end)
	return ok and typeof(v) == "Vector3" and v.Magnitude > 0.05
end

local function setMode(newMode)
	state.mode = newMode
end

local function stepAssist()
	local mode = state.mode
	if not mode then
		return
	end
	local char = LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (hum and hrp and hum.Health > 0) then
		return
	end
	local ball = getBall()
	if not ball then
		return
	end
	if userIsSteering() then
		return
	end

	local pp, bp = hrp.Position, ball.Position
	local vel = ball.AssemblyLinearVelocity
	local vx, vz = vel.X, vel.Z
	if vx ~= vx or vz ~= vz or math.sqrt(vx * vx + vz * vz) > CONFIG.BallMaxPlausibleSpeed then
		vx, vz = 0, 0
	end
	local px, pz, bx, bz = pp.X, pp.Z, bp.X, bp.Z
	local speed = math.max(hum.WalkSpeed, 1)
	local fx, fz = bx + vx * CONFIG.Lookahead, bz + vz * CONFIG.Lookahead -- bola prevista (curto prazo)
	local tx, tz, stop

	if mode == "chase" then
		tx, tz = Logic.interceptPoint(px, pz, bx, bz, vx, vz, speed, CONFIG.InterceptMaxTime)
		stop = CONFIG.ChaseStopDistance
	elseif mode == "defend" and state.ownGoal then
		local bd = math.sqrt((fx - px) ^ 2 + (fz - pz) ^ 2)
		if bd <= CONFIG.DefendClearRadius then
			tx, tz = Logic.interceptPoint(px, pz, bx, bz, vx, vz, speed, CONFIG.InterceptMaxTime)
			stop = CONFIG.ChaseStopDistance
		else
			tx, tz = Logic.defendTarget(state.ownGoal.x, state.ownGoal.z, fx, fz, CONFIG.DefendFraction, CONFIG.DefendMinFromGoal, CONFIG.DefendMaxFromGoal)
			stop = CONFIG.DefendHoldDistance
		end
	elseif mode == "attack" and state.enemyGoal then
		local _, ax, az = Logic.attackPlan(px, pz, fx, fz, state.enemyGoal.x, state.enemyGoal.z, CONFIG.AttackBehindDistance, CONFIG.AttackAlignDegrees, CONFIG.AttackOrbitStepDegrees)
		tx, tz, stop = ax, az, 1
	else
		return
	end

	local dx, dz = tx - px, tz - pz
	local dist = math.sqrt(dx * dx + dz * dz)
	if dist ~= dist or dist < stop then
		hum:Move(Vector3.zero, false)
		return
	end
	hum:Move(Vector3.new(dx / dist, 0, dz / dist), false)
end

RunService:BindToRenderStep(STEP_NAME, Enum.RenderPriority.Character.Value + 1, function()
	local ok, err = pcall(stepAssist)
	if not ok then
		state.mode = nil
		log("[erro] assistente desligado: " .. tostring(err))
	end
end)

----------------------------------------------------------------------
-- Velocidade (multiplica o WalkSpeed que o jogo definir)
----------------------------------------------------------------------
local speedState = { on = false, base = nil, applied = nil, warned = false, windowStart = 0, windowChanges = 0 }

local function myHumanoid()
	local c = LocalPlayer.Character
	return c and c:FindFirstChildOfClass("Humanoid")
end

local function stepSpeed()
	if not speedState.on then
		return
	end
	local hum = myHumanoid()
	if not hum then
		return
	end
	local cur = hum.WalkSpeed
	if cur ~= cur then
		return
	end
	local base, target, changed = Logic.nextSpeed(cur, speedState.applied, speedState.base, CONFIG.SpeedMultiplier, CONFIG.SpeedCap)
	speedState.base = base
	if changed then
		speedState.windowChanges = speedState.windowChanges + 1
	end
	local now = os.clock()
	if now - speedState.windowStart >= 3 then
		if speedState.windowChanges >= 60 and not speedState.warned then
			speedState.warned = true
			log("[!] O jogo reescreve WalkSpeed quase todo frame; o multiplicador pode ser anulado ou causar tremida.")
		end
		speedState.windowStart, speedState.windowChanges = now, 0
	end
	hum.WalkSpeed = target
	speedState.applied = target
end

local function setSpeed(on)
	if on == speedState.on then
		return
	end
	speedState.on = on
	if not on then
		local hum = myHumanoid()
		if hum and speedState.applied and speedState.base and math.abs(hum.WalkSpeed - speedState.applied) < 1e-3 then
			hum.WalkSpeed = speedState.base
		end
		speedState.base, speedState.applied, speedState.warned = nil, nil, false
	end
end

----------------------------------------------------------------------
-- HUD de mira (ponto da bola prevista, linha bola->gol, aviso de chute)
----------------------------------------------------------------------
local hud = { on = false }

local hudRoot = Instance.new("Frame")
hudRoot.Name = "hud"
hudRoot.Size = UDim2.new(1, 0, 1, 0)
hudRoot.BackgroundTransparency = 1
hudRoot.Active = false
hudRoot.Visible = false
hudRoot.Parent = screenGui

local hudLine = Instance.new("Frame")
hudLine.AnchorPoint = Vector2.new(0.5, 0.5)
hudLine.BackgroundColor3 = WHITE
hudLine.BackgroundTransparency = 0.35
hudLine.BorderSizePixel = 0
hudLine.Visible = false
hudLine.Parent = hudRoot

local hudDot = Instance.new("Frame")
hudDot.AnchorPoint = Vector2.new(0.5, 0.5)
hudDot.Size = UDim2.new(0, 14, 0, 14)
hudDot.BackgroundColor3 = YELLOW
hudDot.BorderSizePixel = 0
hudDot.Visible = false
hudDot.Parent = hudRoot
Instance.new("UICorner", hudDot).CornerRadius = UDim.new(1, 0)

local hudText = Instance.new("TextLabel")
hudText.AnchorPoint = Vector2.new(0.5, 0)
hudText.Position = UDim2.new(0.5, 0, 0, 6)
hudText.Size = UDim2.new(0, 320, 0, 24)
hudText.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
hudText.BackgroundTransparency = 0.45
hudText.BorderSizePixel = 0
hudText.Font = Enum.Font.GothamBold
hudText.TextSize = 14
hudText.TextColor3 = WHITE
hudText.Text = ""
hudText.Parent = hudRoot
Instance.new("UICorner", hudText).CornerRadius = UDim.new(0, 6)

local function toScreen(pos)
	local cam = workspace.CurrentCamera
	if not cam then
		return nil
	end
	local v = cam:WorldToViewportPoint(pos)
	if v.Z <= 0 then
		return nil -- atras da camera
	end
	return Vector2.new(v.X, v.Y)
end

local function placeLine(frame, a, b)
	local d = b - a
	local len = d.Magnitude
	if len ~= len or len > 5000 then
		frame.Visible = false
		return
	end
	frame.Size = UDim2.new(0, len, 0, 2)
	frame.Position = UDim2.new(0, (a.X + b.X) / 2, 0, (a.Y + b.Y) / 2)
	frame.Rotation = math.deg(math.atan2(d.Y, d.X))
	frame.Visible = true
end

local function updateHud()
	hudDot.Visible, hudLine.Visible = false, false
	local cam = workspace.CurrentCamera
	local ball = getBall()
	local hrp = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
	if not (cam and ball and hrp) then
		hudText.Text = "HUD: sem bola/personagem"
		return
	end
	local bp, pp = ball.Position, hrp.Position
	local vel = ball.AssemblyLinearVelocity
	local vx, vz = vel.X, vel.Z
	if vx ~= vx or vz ~= vz or math.sqrt(vx * vx + vz * vz) > CONFIG.BallMaxPlausibleSpeed then
		vx, vz = 0, 0
	end
	local sp = toScreen(Vector3.new(bp.X + vx * CONFIG.AimPredictTime, bp.Y, bp.Z + vz * CONFIG.AimPredictTime))
	if sp then
		hudDot.Position = UDim2.new(0, sp.X, 0, sp.Y)
		hudDot.Visible = true
	end

	local g = state.enemyGoal
	if not g then
		hudText.TextColor3 = YELLOW
		hudText.Text = "HUD: gol adversario nao definido"
		return
	end
	local a, b = toScreen(bp), toScreen(Vector3.new(g.x, bp.Y, g.z))
	if a and b then
		placeLine(hudLine, a, b)
	end

	local look = cam.CFrame.LookVector
	local camAng = Logic.angleBetweenDeg(look.X, look.Z, g.x - bp.X, g.z - bp.Z)
	local bodyAng = Logic.angleBetweenDeg(bp.X - pp.X, bp.Z - pp.Z, g.x - bp.X, g.z - bp.Z)
	local dBall = math.sqrt((bp.X - pp.X) ^ 2 + (bp.Z - pp.Z) ^ 2)
	local dGoal = math.sqrt((g.x - bp.X) ^ 2 + (g.z - bp.Z) ^ 2)
	local ready = camAng ~= nil and camAng <= CONFIG.AimAlignDegrees and dBall <= CONFIG.KickReadyDistance
	hudText.TextColor3 = ready and GREEN or YELLOW
	hudText.Text = ("%scam %s | corpo %s | bola %d | gol %d"):format(ready and "CHUTA!  " or "", camAng and ("%d deg"):format(camAng) or "?", bodyAng and ("%d deg"):format(bodyAng) or "?", dBall, dGoal)
end

----------------------------------------------------------------------
-- GUI (botoes, drag, log) - janela se adapta a telas pequenas
----------------------------------------------------------------------
local vpY = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize.Y or 400
if vpY < 100 then
	vpY = 400
end
local WIN_W = 330
local WIN_H = Logic.clamp(vpY - 70, 220, 440)
local CELL_W = math.floor((WIN_W - 12 - 10 - 6) / 2)

local main = Instance.new("Frame")
main.Name = "main"
main.Size = UDim2.new(0, WIN_W, 0, WIN_H)
main.Position = UDim2.new(0, 10, 0, 50)
main.BackgroundColor3 = Color3.fromRGB(24, 26, 32)
main.BorderSizePixel = 0
main.Active = true
main.Parent = screenGui
Instance.new("UICorner", main).CornerRadius = UDim.new(0, 8)

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -32, 0, 28)
title.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
title.BorderSizePixel = 0
title.Font = Enum.Font.GothamBold
title.TextSize = 14
title.TextColor3 = WHITE
title.Text = "  RS Toolkit v2 - Futebol Ragdoll"
title.TextXAlignment = Enum.TextXAlignment.Left
title.Active = true
title.Parent = main

local body = Instance.new("Frame")
body.Size = UDim2.new(1, 0, 1, -28)
body.Position = UDim2.new(0, 0, 0, 28)
body.BackgroundTransparency = 1
body.Parent = main

local minimized = false
do
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0, 32, 0, 28)
	b.Position = UDim2.new(1, -32, 0, 0)
	b.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
	b.BorderSizePixel = 0
	b.Font = Enum.Font.GothamBold
	b.TextSize = 16
	b.TextColor3 = WHITE
	b.Text = "-"
	b.Parent = main
	b.Activated:Connect(function()
		minimized = not minimized
		body.Visible = not minimized
		main.Size = minimized and UDim2.new(0, WIN_W, 0, 28) or UDim2.new(0, WIN_W, 0, WIN_H)
	end)
end

local btnScroll = Instance.new("ScrollingFrame")
btnScroll.Size = UDim2.new(1, -12, 0.56, 0)
btnScroll.Position = UDim2.new(0, 6, 0, 4)
btnScroll.BackgroundTransparency = 1
btnScroll.BorderSizePixel = 0
btnScroll.ScrollBarThickness = 4
btnScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
btnScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
btnScroll.ScrollingDirection = Enum.ScrollingDirection.Y
btnScroll.Parent = body

local layout = Instance.new("UIGridLayout")
layout.CellSize = UDim2.new(0, CELL_W, 0, 34)
layout.CellPadding = UDim2.new(0, 6, 0, 4)
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Parent = btnScroll

local OFF_COLOR, ON_COLOR = Color3.fromRGB(52, 58, 72), Color3.fromRGB(34, 140, 70)
local buttons = {}

local function makeButton(key, text, order, onClick)
	local b = Instance.new("TextButton")
	b.LayoutOrder = order
	b.BackgroundColor3 = OFF_COLOR
	b.BorderSizePixel = 0
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 12
	b.TextColor3 = WHITE
	b.TextWrapped = true
	b.Text = text
	b.Parent = btnScroll
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
	b.Activated:Connect(function()
		local ok, err = pcall(onClick, b)
		if not ok then
			log("[erro] " .. key .. ": " .. tostring(err))
		end
	end)
	buttons[key] = b
	return b
end

local function setOn(key, on)
	buttons[key].BackgroundColor3 = on and ON_COLOR or OFF_COLOR
end

local function refreshModeButtons()
	setOn("chase", state.mode == "chase")
	setOn("defend", state.mode == "defend")
	setOn("attack", state.mode == "attack")
end

local function currentXZ()
	local hrp = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
	if not hrp then
		return nil
	end
	local p = hrp.Position
	if not isFiniteVec(p) then
		return nil
	end
	return { x = p.X, z = p.Z }
end

local function copyLog()
	local lines = table.clone(fullLog)
	lines[#lines + 1] = "--- SPY resumo (assinatura: contagem) ---"
	for sig, st in pairs(spyStats) do
		lines[#lines + 1] = sig .. " : " .. st.count
	end
	if shared.dropped > 0 then
		lines[#lines + 1] = "spy descartou " .. shared.dropped .. " chamadas (fila cheia)"
	end
	local text = table.concat(lines, "\n")
	if setclipboard then
		if pcall(setclipboard, text) then
			log(("[ok] Log copiado (%d caracteres)"):format(#text))
			return
		end
	end
	if writefile then
		if pcall(writefile, "RS_Toolkit_log.txt", text) then
			log("[ok] Sem clipboard: salvei RS_Toolkit_log.txt na pasta workspace do executor")
			return
		end
	end
	log("[!] Sem setclipboard/writefile: segure e arraste no texto do log pra copiar manualmente.")
end

local function toggleEsp(key, btnKey, onDisable)
	state.esp[key] = not state.esp[key]
	setOn(btnKey, state.esp[key])
	if not state.esp[key] then
		onDisable()
	end
end

makeButton("scan", "1. Scan do jogo", 1, function()
	runScan()
end)
makeButton("spy", "2. Espiar remotes", 2, function()
	if shared.spyEnabled then
		shared.spyEnabled = false
		setOn("spy", false)
		log("[ok] Spy desligado")
		return
	end
	local ok, why = installSpy()
	if not ok then
		log("[!] Spy indisponivel: " .. tostring(why))
		return
	end
	shared.spyEnabled = true
	setOn("spy", true)
	log("[ok] Spy ligado. Faca: chute (segure e solte), lob, carrinho, passe. Limite: so captura FireServer/InvokeServer chamados com ':'.")
end)
makeButton("copy", "3. Copiar log", 3, function()
	copyLog()
end)
makeButton("ballEsp", "ESP bola", 4, function()
	toggleEsp("ball", "ballEsp", destroyBallEsp)
end)
makeButton("playerEsp", "ESP jogadores", 5, function()
	toggleEsp("players", "playerEsp", destroyPlayerEsp)
end)
makeButton("npcEsp", "ESP NPCs (goleiros?)", 6, function()
	toggleEsp("npcs", "npcEsp", destroyNpcEsp)
end)
makeButton("goalEsp", "ESP gols (candidatos)", 7, function()
	toggleEsp("goals", "goalEsp", destroyGoalEsp)
	if state.esp.goals then
		buildGoalEsp()
	end
end)
makeButton("hud", "HUD de mira", 8, function()
	hud.on = not hud.on
	hudRoot.Visible = hud.on
	setOn("hud", hud.on)
	if hud.on then
		log("[ok] HUD: ponto amarelo = bola prevista; linha = bola->gol; CHUTA! = camera alinhada ao gol e bola perto (premissa: direcao do chute segue a camera).")
	end
end)
makeButton("speed", "Velocidade", 9, function()
	setSpeed(not speedState.on)
	setOn("speed", speedState.on)
	if speedState.on then
		log(("[ok] Velocidade x%.2f sobre o WalkSpeed do jogo (nao verificado: o servidor pode anular)."):format(CONFIG.SpeedMultiplier))
	end
end)

local speedIdx = 1
for i, v in ipairs(CONFIG.SpeedMultiplierSteps) do
	if math.abs(v - CONFIG.SpeedMultiplier) < 1e-6 then
		speedIdx = i
	end
end
makeButton("speedMult", ("Mult. velocidade: x%.2f"):format(CONFIG.SpeedMultiplier), 10, function(b)
	speedIdx = speedIdx % #CONFIG.SpeedMultiplierSteps + 1
	CONFIG.SpeedMultiplier = CONFIG.SpeedMultiplierSteps[speedIdx]
	b.Text = ("Mult. velocidade: x%.2f"):format(CONFIG.SpeedMultiplier)
end)

makeButton("markOwn", "Marcar MEU gol", 11, function()
	local p = currentXZ()
	if not p then
		log("[!] Personagem indisponivel")
		return
	end
	state.ownGoal = p
	log(("[ok] Meu gol marcado em x=%.1f z=%.1f (fique no centro, na frente do gol, ao marcar)"):format(p.x, p.z))
end)
makeButton("markEnemy", "Marcar gol ADVERSARIO", 12, function()
	local p = currentXZ()
	if not p then
		log("[!] Personagem indisponivel")
		return
	end
	state.enemyGoal = p
	state.enemyGoalSource = "manual"
	setOn("autoGoal", false)
	log(("[ok] Gol adversario marcado a mao em x=%.1f z=%.1f"):format(p.x, p.z))
end)
makeButton("autoGoal", "Gol adv. AUTO", 13, function()
	if CONFIG.AutoEnemyGoal and state.enemyGoalSource ~= "manual" then
		CONFIG.AutoEnemyGoal = false
		setOn("autoGoal", false)
		log("[ok] Gol adversario AUTO desligado")
	else
		CONFIG.AutoEnemyGoal = true
		state.enemyGoalSource = nil
		setOn("autoGoal", true)
		log("[ok] Gol adversario AUTO ligado (procura o texto 'SCORE HERE')")
	end
end)
setOn("autoGoal", CONFIG.AutoEnemyGoal)

local function toggleMode(name, requires, requiresMsg)
	if state.mode == name then
		setMode(nil)
		pcall(function()
			local hum = myHumanoid()
			if hum then
				hum:Move(Vector3.zero, false)
			end
		end)
	else
		if requires and not state[requires] then
			log("[!] " .. requiresMsg)
			refreshModeButtons()
			return
		end
		setMode(name)
		if not myHumanoid() then
			log("[!] Sem Humanoid no personagem: se o jogo usa movimento proprio, este modo nao tera efeito.")
		end
	end
	refreshModeButtons()
end

makeButton("chase", "Perseguir bola (intercepta)", 14, function()
	toggleMode("chase")
end)
makeButton("defend", "Defender (entre bola e meu gol)", 15, function()
	toggleMode("defend", "ownGoal", "Marque o MEU gol primeiro.")
end)
makeButton("attack", "Atacar (conduz a bola pro gol)", 16, function()
	toggleMode("attack", "enemyGoal", "Gol adversario ainda nao definido: espere o SCORE HERE aparecer ou use 'Marcar gol ADVERSARIO'.")
end)

local unload
makeButton("unload", "Descarregar", 17, function()
	unload()
end)

logScroll = Instance.new("ScrollingFrame")
logScroll.Size = UDim2.new(1, -12, 0.44, -12)
logScroll.Position = UDim2.new(0, 6, 0.56, 8)
logScroll.BackgroundColor3 = Color3.fromRGB(14, 15, 19)
logScroll.BorderSizePixel = 0
logScroll.ScrollBarThickness = 5
logScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
logScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
logScroll.Parent = body

logBox = Instance.new("TextBox")
logBox.Size = UDim2.new(1, -6, 0, 0)
logBox.AutomaticSize = Enum.AutomaticSize.Y
logBox.BackgroundTransparency = 1
logBox.Font = Enum.Font.Code
logBox.TextSize = 11
logBox.TextColor3 = Color3.fromRGB(200, 205, 215)
logBox.TextXAlignment = Enum.TextXAlignment.Left
logBox.TextYAlignment = Enum.TextYAlignment.Top
logBox.TextWrapped = true
logBox.MultiLine = true
logBox.TextEditable = false
logBox.ClearTextOnFocus = false
logBox.Text = displayText
logBox.Parent = logScroll

-- arrastar pelo titulo (toque ou mouse)
do
	local dragging, dragStart, startPos = false, nil, nil
	connections[#connections + 1] = title.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStart = input.Position
			startPos = main.Position
			input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
				end
			end)
		end
	end)
	connections[#connections + 1] = UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement) then
			local d = input.Position - dragStart
			main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end)
end

----------------------------------------------------------------------
-- Loops e limpeza
----------------------------------------------------------------------
local function guarded(name, fn, disable)
	local ok, err = pcall(fn)
	if not ok then
		disable()
		log("[erro] " .. name .. " desligado: " .. tostring(err))
	end
end

local acc, accPlayers, accNpc, accGoal = 0, 0, 0, 0
connections[#connections + 1] = RunService.Heartbeat:Connect(function(dt)
	acc, accPlayers, accNpc, accGoal = acc + dt, accPlayers + dt, accNpc + dt, accGoal + dt

	if hud.on then
		guarded("HUD", updateHud, function()
			hud.on = false
			hudRoot.Visible = false
			setOn("hud", false)
		end)
	end

	if acc >= 0.1 then
		acc = 0
		if state.esp.ball then
			guarded("ESP bola", updateBallEsp, function()
				state.esp.ball = false
				setOn("ballEsp", false)
				destroyBallEsp()
			end)
		end
		drainSpy()
	end
	if accPlayers >= 1 then
		accPlayers = 0
		if state.esp.players then
			guarded("ESP jogadores", refreshPlayerEsp, function()
				state.esp.players = false
				setOn("playerEsp", false)
				destroyPlayerEsp()
			end)
		end
	end
	if accNpc >= 3 then
		accNpc = 0
		if state.esp.npcs then
			guarded("ESP NPCs", refreshNpcEsp, function()
				state.esp.npcs = false
				setOn("npcEsp", false)
				destroyNpcEsp()
			end)
		end
	end
	if accGoal >= CONFIG.AutoGoalPollInterval then
		accGoal = 0
		if CONFIG.AutoEnemyGoal and state.enemyGoalSource ~= "manual" then
			guarded("Gol AUTO", pollEnemyGoal, function()
				CONFIG.AutoEnemyGoal = false
				setOn("autoGoal", false)
			end)
		end
	end
end)

connections[#connections + 1] = RunService.Stepped:Connect(function()
	guarded("Velocidade", stepSpeed, function()
		setSpeed(false)
		setOn("speed", false)
	end)
end)

unload = function()
	state.mode = nil
	shared.spyEnabled = false
	pcall(function()
		RunService:UnbindFromRenderStep(STEP_NAME)
	end)
	for _, c in ipairs(connections) do
		pcall(function()
			c:Disconnect()
		end)
	end
	pcall(function()
		setSpeed(false)
		local hum = myHumanoid()
		if hum then
			hum:Move(Vector3.zero, false)
		end
	end)
	pcall(function()
		screenGui:Destroy()
	end)
	genv.RS_TOOLKIT_UNLOAD = nil
end
genv.RS_TOOLKIT_UNLOAD = unload

log("RS Toolkit v2 carregado. Nada aqui foi testado dentro do jogo.")
log("Comece por: 1. Scan  ->  2. Espiar remotes (segure/solte chute, lob, carrinho, passe)  ->  3. Copiar log.")
log("Gol adversario: automatico via 'SCORE HERE' (heuristica). Meu gol: fique no centro dele e toque 'Marcar MEU gol'.")
