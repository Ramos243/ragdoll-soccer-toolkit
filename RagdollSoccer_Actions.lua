--!nonstrict
--[[
  RS Actions - auto DRIBLE e auto TACKLE (poke + carrinho) - Futebol Ragdoll / Ragdoll Soccer
  Modulo separado do RS Toolkit. Nao mexe no seu movimento nem na sua camera:
  ele so DISPARA a acao (botao do jogo ou remote) na hora calculada.

  STATUS HONESTO:
  - Nada aqui foi testado dentro do jogo. A decisao de timing (quando driblar,
    quando dar poke/carrinho) e matematica pura, testada isoladamente.
  - O COMO disparar cada acao NAO e conhecido (as fontes discordam das teclas).
    Por isso o script APRENDE: voce toca "Aprender: X" e, em seguida, faz a acao
    no botao do jogo; ele registra qual botao/remote foi usado.
  - Alcances, tempos e cooldowns em CONFIG sao PREMISSAS, nao medidos.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer

local genv = (getgenv and getgenv()) or _G
if genv.RS_ACTIONS_UNLOAD then
	pcall(genv.RS_ACTIONS_UNLOAD)
end

----------------------------------------------------------------------
-- CONFIG (PREMISSAS - nao medidas neste jogo)
----------------------------------------------------------------------
local CONFIG = {
	-- bola (mesma heuristica do RS Toolkit)
	BallPath = nil,
	BallNamePatterns = { "ball", "bola", "soccer", "football", "futebol" },
	BallSizeMin = 0.8,
	BallSizeMax = 12,
	BallAcceptScore = 6,
	BallRescanInterval = 1.0,
	BallRescanMax = 8.0,

	-- aprendizado
	LearnSeconds = 8,
	LearnSpamLimit = 6, -- remote chamado mais que isso na janela = ruido (movimento etc.)

	-- geral
	TickRate = 30, -- Hz da decisao
	ActionMinGap = 0.3, -- s entre quaisquer duas acoes
	DribbleCooldown = 1.2, -- s, nao medido
	PokeCooldown = 0.5, -- s, nao medido
	SlideCooldown = 2.5, -- s, nao medido
	ContactRadius = 3.5, -- studs entre centros para contar como contato, nao medido
	BlockedStates = { "Dead", "Ragdoll", "FallingDown", "GettingUp" }, -- nao dispara nesses estados
	TeamAttributeNames = { "Team", "TeamName", "team", "Side" }, -- se nao houver Player.Team

	-- auto DRIBLE (skill move para escapar do desarme)
	CarryDistance = 7, -- bola a menos disso de mim = estou com ela
	DribbleMaxRange = 12, -- studs ate o adversario
	DribbleLeadTime = 0.4, -- s antes do contato previsto
	DribbleThreatUnknownTeam = true, -- time desconhecido conta como ameaca (so no drible)

	-- auto TACKLE
	CarrierDistance = 6, -- adversario a menos disso da bola = portador
	CarrierBallMaxSpeed = 35, -- bola mais rapida que isso = solta, ninguem "porta"
	OwnBallMargin = 0.5,
	PokeRange = 4.5, -- bola a menos disso de mim
	PokeCarrierSlack = 3,
	SlideRange = 16,
	SlideMinRange = 3,
	SlideSpeedFactor = 1.8, -- velocidade do carrinho = WalkSpeed * fator, nao medido
	SlideLeadTime = 0.35, -- s: so mergulha quando faltar isso (mergulho cedo = isca)
	SlideBehindTolerance = 1, -- studs; atras do portador = nao desliza
	CarrierMinSpeed = 2,
	RequireFacing = true, -- so desliza se voce ja estiver virado pro portador
	SlideFacingDegrees = 50,
	TackleAssumeEnemyIfUnknown = false,

	-- override manual das acoes (opcional). Ex.:
	-- ActionOverrides = { slide = { button = "Players.SeuNome.PlayerGui.Tela.Carrinho" },
	--                     dribble = { remote = "ReplicatedStorage.Remotes.Skill", args = { "Z" } } }
	ActionOverrides = {},
}
if type(genv.RS_CONFIG) == "table" and genv.RS_CONFIG.BallPath then
	CONFIG.BallPath = genv.RS_CONFIG.BallPath
end
if type(genv.RS_ACTIONS_CONFIG) == "table" then
	for k, v in pairs(genv.RS_ACTIONS_CONFIG) do
		CONFIG[k] = v
	end
end

--[[PURE_BEGIN]]
----------------------------------------------------------------------
-- Logica pura (sem Roblox): testada isoladamente. Plano XZ.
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

-- Angulo em graus entre dois vetores; nil se algum for ~zero.
function Logic.angleBetweenDeg(ax, az, cx, cz)
	local la = math.sqrt(ax * ax + az * az)
	local lc = math.sqrt(cx * cx + cz * cz)
	if la < 1e-6 or lc < 1e-6 then
		return nil
	end
	local c = Logic.clamp((ax * cx + az * cz) / (la * lc), -1, 1)
	return math.deg(math.acos(c))
end

-- Menor t >= 0 em que dois corpos (a, b) com velocidades constantes ficam a distancia r.
-- 0 se ja estao dentro de r; nil se nunca chegam la.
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
		return nil -- se afastando
	end
	local disc = b * b - a * c
	if disc < 0 then
		return nil -- passa direto sem encostar
	end
	return (-b - math.sqrt(disc)) / a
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

-- Agrupa chamadas capturadas por assinatura, na ordem em que apareceram.
-- Retorna (mantidos, ruido): ruido = assinaturas chamadas mais que spamLimit vezes.
function Logic.groupCalls(keys, spamLimit)
	local order, info = {}, {}
	for i, k in ipairs(keys) do
		local g = info[k]
		if not g then
			g = { key = k, count = 0, first = i }
			info[k] = g
			order[#order + 1] = g
		end
		g.count = g.count + 1
	end
	local kept, spam = {}, {}
	for _, g in ipairs(order) do
		if g.count > spamLimit then
			spam[#spam + 1] = g
		else
			kept[#kept + 1] = g
		end
	end
	return kept, spam
end

-- me/threat: { x, z, vx, vz, who }. Retorna a ameaca mais urgente { ttc, dist, who } ou nil.
-- Dispara na janela [0, DribbleLeadTime] antes do contato previsto: nem cedo demais, nem tarde.
function Logic.dribbleDecision(me, threats, cfg)
	local best = nil
	for _, t in ipairs(threats) do
		local d = Logic.dist(me.x, me.z, t.x, t.z)
		if d <= cfg.DribbleMaxRange then
			local ttc = Logic.timeToContact(me.x, me.z, me.vx, me.vz, t.x, t.z, t.vx, t.vz, cfg.ContactRadius)
			if ttc ~= nil and ttc <= cfg.DribbleLeadTime then
				if not best or ttc < best.ttc then
					best = { ttc = ttc, dist = d, who = t.who }
				end
			end
		end
	end
	return best
end

-- ball: { x, z, speed }; enemies: lista de { x, z, ... }. Portador = adversario mais perto da bola.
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

-- me: { x, z, vx, vz, lx, lz (olhar, unitario), speed }; car/ball: { x, z, vx, vz }.
-- can = { poke = bool, slide = bool } (acao aprendida e fora de cooldown).
-- Retorna acao ("poke" | "slide" | nil), motivo, ttc.
function Logic.tackleDecision(me, car, ball, cfg, can)
	local dCar = Logic.dist(me.x, me.z, car.x, car.z)
	local dBall = Logic.dist(me.x, me.z, ball.x, ball.z)
	local dCarBall = Logic.dist(car.x, car.z, ball.x, ball.z)
	if dBall + cfg.OwnBallMargin < dCarBall then
		return nil, "bola esta comigo"
	end
	if can.poke and dBall <= cfg.PokeRange and dCar <= cfg.PokeRange + cfg.PokeCarrierSlack then
		return "poke", "bola ao alcance do poke", 0
	end
	if not can.slide then
		return nil, "carrinho indisponivel"
	end
	if dCar > cfg.SlideRange or dCar < cfg.SlideMinRange then
		return nil, "fora da faixa do carrinho"
	end

	local cs = math.sqrt(car.vx * car.vx + car.vz * car.vz)
	if cs >= cfg.CarrierMinSpeed then
		local hx, hz = car.vx / cs, car.vz / cs
		local ahead = (me.x - car.x) * hx + (me.z - car.z) * hz
		if ahead < -cfg.SlideBehindTolerance then
			return nil, "estou atras do portador"
		end
	end
	if cfg.RequireFacing then
		local ang = Logic.angleBetweenDeg(me.lx, me.lz, car.x - me.x, car.z - me.z)
		if ang == nil or ang > cfg.SlideFacingDegrees then
			return nil, "nao estou virado pro portador"
		end
	end

	local sp = math.max(me.speed, 1) * cfg.SlideSpeedFactor
	-- o carrinho vai para onde estou virado (o script nao gira voce); sem RequireFacing, assume direto no portador
	local ux, uz = me.lx, me.lz
	if not cfg.RequireFacing then
		ux, uz = (car.x - me.x) / dCar, (car.z - me.z) / dCar
	end
	local ttc = Logic.timeToContact(me.x, me.z, ux * sp, uz * sp, car.x, car.z, car.vx, car.vz, cfg.ContactRadius)
	if ttc == nil then
		return nil, "o carrinho nao alcanca"
	end
	if ttc > cfg.SlideLeadTime then
		return nil, "cedo demais, espere", ttc
	end
	return "slide", "no ponto de alcance", ttc
end
--[[PURE_END]]

----------------------------------------------------------------------
-- Estado
----------------------------------------------------------------------
local ACTIONS = { "dribble", "poke", "slide" }
local LABEL = { dribble = "DRIBLE", poke = "POKE", slide = "CARRINHO" }
local SIGS = { "Activated", "MouseButton1Down", "MouseButton1Click", "MouseButton1Up" }

local A = genv.RS_ACT_SHARED -- sobrevive a re-execucao: o hook so e instalado uma vez
if not A then
	A = { learning = false, queue = {}, hooked = false }
	genv.RS_ACT_SHARED = A
end

local connections = {}
local state = { ball = nil, lastBallScan = 0, scanInterval = CONFIG.BallRescanInterval }
local auto = { dribble = false, tackle = false, suppress = false, onChange = nil }
local recipes = {} -- acao -> { button, remotes = { {remote, method, args} }, how }
local cd = { dribble = 0, poke = 0, slide = 0 }
local lastAny = 0
local extraCooldown = {}
local fireCount = {}
local learn = nil
local warnedTeams = false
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
screenGui.Name = "RS_Actions"
screenGui.ResetOnSpawn = false
screenGui.IgnoreGuiInset = true
screenGui.DisplayOrder = 998
screenGui.Parent = makeGuiParent()

local logScroll, logBox
local function log(msg)
	fullLog[#fullLog + 1] = msg
	displayText = displayText .. msg .. "\n"
	if #displayText > 7000 then
		displayText = string.sub(displayText, #displayText - 6000)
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

local function isFiniteVec(v)
	return v.X == v.X and v.Y == v.Y and v.Z == v.Z and math.abs(v.X) < 1e6 and math.abs(v.Y) < 1e6 and math.abs(v.Z) < 1e6
end

----------------------------------------------------------------------
-- Bola (mesma heuristica do RS Toolkit; BallPath e compartilhado via RS_CONFIG)
----------------------------------------------------------------------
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

local function findBall()
	if CONFIG.BallPath then
		local inst = resolvePath(CONFIG.BallPath)
		if inst and inst:IsA("BasePart") then
			return inst
		elseif inst and inst:IsA("Model") then
			return inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart", true)
		end
		return nil
	end
	local best, bestScore = nil, CONFIG.BallAcceptScore - 1
	for _, d in ipairs(workspace:GetDescendants()) do
		if d:IsA("BasePart") then
			local s = d.Size
			local sc = Logic.scoreBallCandidate({
				name = d.Name,
				sx = s.X,
				sy = s.Y,
				sz = s.Z,
				anchored = d.Anchored,
				isBallShape = d:IsA("Part") and d.Shape == Enum.PartType.Ball,
				inCharacter = false,
			}, CONFIG)
			if sc > bestScore and not isInCharacter(d) then
				best, bestScore = d, sc
			end
		end
	end
	return best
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
		log("[!] Bola nao encontrada. Use o Scan do RS Toolkit e RS_CONFIG.BallPath.")
	end
	state.ball = nil
	state.scanInterval = math.min(state.scanInterval * 2, CONFIG.BallRescanMax)
	return nil
end

----------------------------------------------------------------------
-- Times e snapshots
----------------------------------------------------------------------
local function teamKey(pl)
	local t = pl.Team
	if t then
		return "T:" .. t.Name
	end
	for _, k in ipairs(CONFIG.TeamAttributeNames) do
		local v = pl:GetAttribute(k)
		if v == nil and pl.Character then
			v = pl.Character:GetAttribute(k)
		end
		if v ~= nil then
			return "A:" .. tostring(v)
		end
	end
	return nil
end

-- true = aliado, false = adversario, nil = desconhecido
local function allyOf(pl)
	local a, b = teamKey(LocalPlayer), teamKey(pl)
	if a ~= nil and b ~= nil then
		return a == b
	end
	return nil
end

local function mySnapshot()
	local char = LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (hum and hrp and hum.Health > 0) then
		return nil
	end
	local p, v, look = hrp.Position, hrp.AssemblyLinearVelocity, hrp.CFrame.LookVector
	if not (isFiniteVec(p) and isFiniteVec(v)) then
		return nil
	end
	local ll = math.sqrt(look.X * look.X + look.Z * look.Z)
	if ll < 1e-6 then
		return nil
	end
	return { x = p.X, z = p.Z, vx = v.X, vz = v.Z, lx = look.X / ll, lz = look.Z / ll, speed = hum.WalkSpeed, hum = hum }
end

local function snapshotOthers()
	local list = {}
	for _, pl in ipairs(Players:GetPlayers()) do
		if pl ~= LocalPlayer then
			local ch = pl.Character
			local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
			local hum = ch and ch:FindFirstChildOfClass("Humanoid")
			if hrp and hum and hum.Health > 0 then
				local p, v = hrp.Position, hrp.AssemblyLinearVelocity
				if isFiniteVec(p) and isFiniteVec(v) then
					list[#list + 1] = { who = pl.Name, x = p.X, z = p.Z, vx = v.X, vz = v.Z, ally = allyOf(pl) }
				end
			end
		end
	end
	return list
end

local function isBlocked(hum)
	local ok, st = pcall(function()
		return hum:GetState().Name
	end)
	if not ok then
		return false
	end
	for _, name in ipairs(CONFIG.BlockedStates) do
		if st == name then
			return true
		end
	end
	return false
end

----------------------------------------------------------------------
-- Disparo da acao (botao do jogo ou remote), sem tocar em movimento/camera
----------------------------------------------------------------------
local function triggerButton(btn)
	if typeof(btn) ~= "Instance" or btn.Parent == nil then
		return false, "botao sumiu"
	end
	local fired = 0
	for _, sn in ipairs(SIGS) do
		local sig = btn[sn]
		local got = false
		if getconnections then
			local ok, list = pcall(getconnections, sig)
			if ok and type(list) == "table" then
				for _, c in ipairs(list) do
					if pcall(function()
						c:Fire()
					end) then
						fired = fired + 1
						got = true
					end
				end
			end
		end
		if not got and firesignal then
			if pcall(firesignal, sig) then
				fired = fired + 1
			end
		end
	end
	return fired > 0, ("%d handler(s)"):format(fired)
end

local function replayRemote(r)
	local remote = r.remote
	if typeof(remote) ~= "Instance" or remote.Parent == nil then
		return false, "remote sumiu"
	end
	local n = r.args.n or #r.args
	if r.method == "InvokeServer" then
		task.spawn(function()
			pcall(function()
				remote:InvokeServer(table.unpack(r.args, 1, n))
			end)
		end)
		return true, "InvokeServer"
	end
	local ok, err = pcall(function()
		remote:FireServer(table.unpack(r.args, 1, n))
	end)
	return ok, ok and "FireServer" or tostring(err)
end

local function trigger(action)
	local rec = recipes[action]
	if not rec then
		return false, "acao nao aprendida"
	end
	if rec.button then
		local ok, how = triggerButton(rec.button)
		if ok then
			return true, "botao " .. how
		end
		if not rec.remotes then
			return false, "botao: " .. tostring(how)
		end
	end
	if rec.remotes then
		local allOk, n = true, 0
		for _, r in ipairs(rec.remotes) do
			local ok = replayRemote(r)
			allOk = allOk and ok
			n = n + 1
		end
		return allOk, ("replay de %d remote(s)"):format(n)
	end
	return false, "sem metodo"
end

----------------------------------------------------------------------
-- Hook de remotes (so grava durante a janela de aprendizado)
----------------------------------------------------------------------
local function installHook()
	if A.hooked then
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
				if A.learning and (method == "FireServer" or method == "InvokeServer") and typeof(self) == "Instance" then
					local q = A.queue
					if #q < 300 then
						q[#q + 1] = { remote = self, method = method, args = table.pack(...) }
					end
				end
				return old(self, ...)
			end)
		)
	end)
	if not ok then
		return false, tostring(err)
	end
	A.hooked = true
	return true
end

----------------------------------------------------------------------
-- Aprendizado: qual botao/remote o jogo usa para cada acao
----------------------------------------------------------------------
local function cancelLearn()
	if not learn then
		return
	end
	for _, c in ipairs(learn.conns) do
		pcall(function()
			c:Disconnect()
		end)
	end
	A.learning = false
	A.queue = {}
	learn = nil
end

local function startLearn(action)
	if learn then
		log("[!] Ja estou aprendendo '" .. LABEL[learn.action] .. "'")
		return
	end
	local sess = { action = action, endAt = os.clock() + CONFIG.LearnSeconds, conns = {}, button = nil, sigName = nil, hook = false }
	local n = 0
	local pg = LocalPlayer:FindFirstChild("PlayerGui")
	if pg then
		for _, d in ipairs(pg:GetDescendants()) do
			if n >= 500 then
				break
			end
			if d:IsA("GuiButton") and not d:IsDescendantOf(screenGui) then
				n = n + 1
				for _, sn in ipairs(SIGS) do
					sess.conns[#sess.conns + 1] = d[sn]:Connect(function()
						if not sess.button then
							sess.button, sess.sigName = d, sn
						end
					end)
				end
			end
		end
	end
	local okHook, why = installHook()
	if okHook then
		A.queue = {}
		A.learning = true
		sess.hook = true
	end
	learn = sess
	log(("[aprender %s] FACA A ACAO AGORA no botao do jogo (%ds). Ouvindo %d botoes%s."):format(LABEL[action], CONFIG.LearnSeconds, n, okHook and " + remotes" or (" (sem remotes: " .. tostring(why) .. ")")))
end

local function finishLearn()
	local sess = learn
	if not sess then
		return
	end
	local calls = A.queue
	cancelLearn()
	local action = sess.action
	local rec = {}
	local how = {}

	if sess.button then
		local conns = {}
		for _, sn in ipairs(SIGS) do
			local c = "?"
			if getconnections then
				local ok, list = pcall(getconnections, sess.button[sn])
				if ok and type(list) == "table" then
					c = tostring(#list)
				end
			end
			conns[#conns + 1] = sn .. "=" .. c
		end
		log(("[aprender %s] botao tocado: %s (sinal %s) | conexoes: %s"):format(LABEL[action], pathOf(sess.button), sess.sigName, table.concat(conns, " ")))
		if getconnections or firesignal then
			rec.button = sess.button
			how[#how + 1] = "botao"
		else
			log("  executor sem getconnections/firesignal: nao da pra disparar o botao")
		end
	else
		log(("[aprender %s] nenhum botao de PlayerGui foi tocado"):format(LABEL[action]))
	end

	if sess.hook then
		local keys = {}
		for i, c in ipairs(calls) do
			local types = {}
			for j = 1, c.args.n do
				types[j] = typeof(c.args[j])
			end
			keys[i] = pathOf(c.remote) .. "|" .. c.method .. "|" .. table.concat(types, ",")
		end
		local kept, spam = Logic.groupCalls(keys, CONFIG.LearnSpamLimit)
		for _, g in ipairs(spam) do
			log(("  ruido ignorado: %s (x%d)"):format(g.key, g.count))
		end
		for i, g in ipairs(kept) do
			local c = calls[g.first]
			local descs = {}
			for j = 1, c.args.n do
				descs[j] = Logic.describeValue(c.args[j])
			end
			log(("  remote %d: %s:%s(%s) x%d"):format(i, pathOf(c.remote), c.method, table.concat(descs, ", "), g.count))
		end
		if #kept >= 1 and #kept <= 3 then
			rec.remotes = {}
			for _, g in ipairs(kept) do
				local c = calls[g.first]
				rec.remotes[#rec.remotes + 1] = { remote = c.remote, method = c.method, args = c.args }
			end
			how[#how + 1] = (#kept == 1) and "remote" or ("remotes(" .. #kept .. ", ambiguo)")
		elseif #kept > 3 then
			log("  remotes demais para escolher; copie o log e me mande")
		else
			log("  nenhum remote capturado nessa janela")
		end
	end

	if rec.button or rec.remotes then
		rec.how = table.concat(how, "+")
		recipes[action] = rec
		log(("[ok] %s aprendido via %s. Teste com 'Testar acoes' (de preferencia em Practice)."):format(LABEL[action], rec.how))
	else
		log(("[!] %s: nada aprendido. Copie o log e me mande."):format(LABEL[action]))
	end
end

local function loadOverrides()
	for action, ov in pairs(CONFIG.ActionOverrides) do
		if LABEL[action] and type(ov) == "table" then
			local rec = {}
			if ov.button then
				local b = resolvePath(ov.button)
				if b and b:IsA("GuiButton") then
					rec.button = b
				else
					log("[!] override " .. action .. ": botao nao encontrado: " .. tostring(ov.button))
				end
			end
			if ov.remote then
				local r = resolvePath(ov.remote)
				if r then
					local args = table.pack(table.unpack(ov.args or {}))
					rec.remotes = { { remote = r, method = ov.method or "FireServer", args = args } }
				else
					log("[!] override " .. action .. ": remote nao encontrado: " .. tostring(ov.remote))
				end
			end
			if rec.button or rec.remotes then
				rec.how = "override"
				recipes[action] = rec
				log("[ok] override aplicado: " .. LABEL[action])
			end
		end
	end
end

----------------------------------------------------------------------
-- Loop automatico
----------------------------------------------------------------------
local function cooldownFor(action)
	if extraCooldown[action] then
		return extraCooldown[action]
	end
	if action == "dribble" then
		return CONFIG.DribbleCooldown
	elseif action == "poke" then
		return CONFIG.PokeCooldown
	end
	return CONFIG.SlideCooldown
end

local function fireAction(action, info)
	local now = os.clock()
	local ok, how = trigger(action)
	lastAny = now
	if ok then
		cd[action] = now + cooldownFor(action)
	else
		cd[action] = now + 2 -- falhou: nao fica tentando todo frame
	end
	fireCount[action] = (fireCount[action] or 0) + 1
	local n = fireCount[action]
	if n <= 15 or n % 10 == 0 then
		log(("[auto] %s #%d %s | %s | %s"):format(LABEL[action], n, ok and "ok" or "FALHOU", info, tostring(how)))
	end
end

local function autoStep()
	if auto.suppress or not (auto.dribble or auto.tackle) then
		return
	end
	local now = os.clock()
	if now - lastAny < CONFIG.ActionMinGap then
		return
	end
	local me = mySnapshot()
	if not me or isBlocked(me.hum) then
		return
	end
	local ball = getBall()
	if not ball then
		return
	end
	local bp, bv = ball.Position, ball.AssemblyLinearVelocity
	if not (isFiniteVec(bp) and isFiniteVec(bv)) then
		return
	end
	local ballT = { x = bp.X, z = bp.Z, vx = bv.X, vz = bv.Z, speed = math.sqrt(bv.X * bv.X + bv.Z * bv.Z) }
	local others = snapshotOthers()

	if auto.dribble and recipes.dribble and now >= cd.dribble and Logic.dist(me.x, me.z, ballT.x, ballT.z) <= CONFIG.CarryDistance then
		local threats = {}
		for _, o in ipairs(others) do
			if o.ally == false or (o.ally == nil and CONFIG.DribbleThreatUnknownTeam) then
				threats[#threats + 1] = o
			end
		end
		local hit = Logic.dribbleDecision(me, threats, CONFIG)
		if hit then
			fireAction("dribble", ("contato em %.2fs, dist %.1f, %s"):format(hit.ttc, hit.dist, hit.who))
			return
		end
	end

	if auto.tackle and (recipes.poke or recipes.slide) then
		local enemies, unknown = {}, false
		for _, o in ipairs(others) do
			if o.ally == false or (o.ally == nil and CONFIG.TackleAssumeEnemyIfUnknown) then
				enemies[#enemies + 1] = o
			elseif o.ally == nil then
				unknown = true
			end
		end
		if unknown and #enemies == 0 and not warnedTeams then
			warnedTeams = true
			log("[!] Auto TACKLE: nao sei quem e adversario (times desconhecidos). Rode o Scan do RS Toolkit e me mande 'Teams'/attrs, ou use RS_ACTIONS_CONFIG.TackleAssumeEnemyIfUnknown = true.")
		end
		local car = Logic.pickCarrier(ballT, enemies, CONFIG)
		if car then
			local can = { poke = recipes.poke ~= nil and now >= cd.poke, slide = recipes.slide ~= nil and now >= cd.slide }
			local act, why, ttc = Logic.tackleDecision(me, car, ballT, CONFIG, can)
			if act then
				fireAction(act, ("%s; portador %s a %.1f"):format(why, car.who, Logic.dist(me.x, me.z, car.x, car.z)) .. (ttc and ttc > 0 and (" ttc=%.2f"):format(ttc) or ""))
			end
		end
	end
end

----------------------------------------------------------------------
-- GUI
----------------------------------------------------------------------
local vpY = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize.Y or 400
if vpY < 100 then
	vpY = 400
end
local WIN_W = 300
local WIN_H = Logic.clamp(vpY - 70, 220, 400)
local CELL_W = math.floor((WIN_W - 12 - 10 - 6) / 2)
local WHITE = Color3.fromRGB(255, 255, 255)

local main = Instance.new("Frame")
main.Name = "main"
main.AnchorPoint = Vector2.new(1, 0)
main.Size = UDim2.new(0, WIN_W, 0, WIN_H)
main.Position = UDim2.new(1, -10, 0, 50)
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
title.Text = "  RS Actions - drible/tackle"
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
btnScroll.Size = UDim2.new(1, -12, 0.5, 0)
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

auto.onChange = function()
	setOn("aDrib", auto.dribble)
	setOn("aTack", auto.tackle)
end

local function copyLog()
	local text = table.concat(fullLog, "\n")
	if setclipboard then
		if pcall(setclipboard, text) then
			log(("[ok] Log copiado (%d caracteres)"):format(#text))
			return
		end
	end
	if writefile then
		if pcall(writefile, "RS_Actions_log.txt", text) then
			log("[ok] Sem clipboard: salvei RS_Actions_log.txt na pasta workspace do executor")
			return
		end
	end
	log("[!] Sem setclipboard/writefile: segure e arraste no texto do log pra copiar manualmente.")
end

local function testAll()
	task.spawn(function()
		local any = false
		for _, a in ipairs(ACTIONS) do
			if recipes[a] then
				any = true
				local ok, how = trigger(a)
				log(("[teste] %s -> %s (%s)"):format(LABEL[a], ok and "disparou" or "FALHOU", tostring(how)))
				task.wait(1.5)
			end
		end
		if not any then
			log("[!] Nenhuma acao aprendida ainda.")
		end
	end)
end

makeButton("lDrib", "Aprender: DRIBLE", 1, function()
	startLearn("dribble")
end)
makeButton("lPoke", "Aprender: POKE", 2, function()
	startLearn("poke")
end)
makeButton("lSlide", "Aprender: CARRINHO", 3, function()
	startLearn("slide")
end)
makeButton("test", "Testar acoes (1,5s cada)", 4, testAll)
makeButton("aDrib", "Auto DRIBLE", 5, function()
	if not auto.dribble and not recipes.dribble then
		log("[!] Aprenda o DRIBLE primeiro.")
		return
	end
	auto.dribble = not auto.dribble
	auto.onChange()
	log(auto.dribble and "[ok] Auto DRIBLE ligado (so dispara; nao mexe em movimento/camera)" or "[ok] Auto DRIBLE desligado")
end)
makeButton("aTack", "Auto TACKLE (poke+carrinho)", 6, function()
	if not auto.tackle and not (recipes.poke or recipes.slide) then
		log("[!] Aprenda o POKE e/ou o CARRINHO primeiro.")
		return
	end
	auto.tackle = not auto.tackle
	auto.onChange()
	log(auto.tackle and "[ok] Auto TACKLE ligado (poke de perto; carrinho so no ultimo momento e virado pro portador)" or "[ok] Auto TACKLE desligado")
end)
makeButton("copy", "Copiar log", 7, copyLog)

local unload
makeButton("unload", "Descarregar", 8, function()
	unload()
end)

logScroll = Instance.new("ScrollingFrame")
logScroll.Size = UDim2.new(1, -12, 0.5, -12)
logScroll.Position = UDim2.new(0, 6, 0.5, 8)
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
local acc = 0
connections[#connections + 1] = RunService.Heartbeat:Connect(function(dt)
	if learn and os.clock() >= learn.endAt then
		local ok, err = pcall(finishLearn)
		if not ok then
			cancelLearn()
			log("[erro] aprendizado: " .. tostring(err))
		end
	end
	acc = acc + dt
	if acc >= 1 / CONFIG.TickRate then
		acc = 0
		local ok, err = pcall(autoStep)
		if not ok then
			auto.dribble, auto.tackle = false, false
			auto.onChange()
			log("[erro] automatico desligado: " .. tostring(err))
		end
	end
end)

unload = function()
	auto.dribble, auto.tackle = false, false
	if genv.RS_KEEPER_UNLOAD then
		pcall(genv.RS_KEEPER_UNLOAD)
	end
	genv.RS_ACT_API = nil
	pcall(cancelLearn)
	for _, c in ipairs(connections) do
		pcall(function()
			c:Disconnect()
		end)
	end
	pcall(function()
		screenGui:Destroy()
	end)
	genv.RS_ACTIONS_UNLOAD = nil
end
genv.RS_ACTIONS_UNLOAD = unload

-- API para modulos extras (RS Keeper). Nao usada pelo proprio RS Actions.
genv.RS_ACT_API = {
	CONFIG = CONFIG,
	log = log,
	pathOf = pathOf,
	isFiniteVec = isFiniteVec,
	getBall = getBall,
	mySnapshot = mySnapshot,
	snapshotOthers = snapshotOthers,
	isBlocked = isBlocked,
	recipes = recipes,
	auto = auto,
	connections = connections,
	setOn = setOn,
	startLearn = startLearn,
	fire = fireAction,
	registerAction = function(name, label, cooldown)
		if not LABEL[name] then
			ACTIONS[#ACTIONS + 1] = name
		end
		LABEL[name] = label
		cd[name] = cd[name] or 0
		extraCooldown[name] = cooldown
	end,
	ready = function(name)
		return recipes[name] ~= nil and os.clock() >= (cd[name] or 0)
	end,
	addButton = function(key, text, order, onClick)
		return makeButton(key, text, order, onClick)
	end,
}

log("RS Actions carregado. Nada aqui foi testado dentro do jogo.")
log("1) 'Aprender' DRIBLE, POKE e CARRINHO: toque o botao e, em ate " .. CONFIG.LearnSeconds .. "s, faca a acao no botao do jogo.")
log("2) 'Testar acoes' (de preferencia em Practice).  3) Ligue Auto DRIBLE / Auto TACKLE.")
loadOverrides()
