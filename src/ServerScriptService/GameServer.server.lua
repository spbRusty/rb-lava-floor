local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DataStoreService = game:GetService("DataStoreService")
local MarketplaceService = game:GetService("MarketplaceService")
local Lighting = game:GetService("Lighting")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local Config = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Config"))
local Sounds = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Sounds"))
local ArenaModule = require(script.Parent:WaitForChild("Modules"):WaitForChild("Arena"))
local BotsModule = require(script.Parent:WaitForChild("Modules"):WaitForChild("Bots"))

local function playSound(assetId, volume, parent)
	return Sounds.play(assetId, volume, parent)
end

local function getStore(kind, name)
	local ok, store = pcall(function()
		if kind == "ordered" then
			return DataStoreService:GetOrderedDataStore(name)
		end
		return DataStoreService:GetDataStore(name)
	end)
	if ok and store then
		return store
	end
	warn("[FloorIsLava] DataStore '" .. name .. "' unavailable - running without persistence.")
	return nil
end

local statsStore = getStore("regular", "FloorIsLava_PlayerStats_v1")
local winsOrderedStore = getStore("ordered", "FloorIsLava_GlobalWins_v1")

local function getOrCreate(parent, className, name)
	local object = parent:FindFirstChild(name)
	if not object then
		object = Instance.new(className)
		object.Name = name
		object.Parent = parent
	end
	return object
end

local remotes = getOrCreate(ReplicatedStorage, "Folder", "Remotes")
local roundState = getOrCreate(remotes, "RemoteEvent", "RoundState")
local shopPurchase = getOrCreate(remotes, "RemoteFunction", "ShopPurchase")
local shopCatalog = getOrCreate(remotes, "RemoteFunction", "ShopCatalog")
local world = getOrCreate(workspace, "Folder", "FloorIsLavaWorld")
local lobby = getOrCreate(world, "Folder", "Lobby")
local arenaFolder = getOrCreate(world, "Folder", "Arena")
local botFolder = getOrCreate(world, "Folder", "Bots")

local alive = {}
local participants = {}
local roundActive = false
local currentMapName = "GENERATED SECTOR"
local currentModifier = Config.MODIFIERS[1]
local botByModel = {}
local generatedPlatforms = {}
local lastLayoutSignature = nil
local secondChanceReady = {}
local pendingBuffs = {}

local PALETTE = {
	dark = Color3.fromRGB(38, 55, 92),
	slate = Color3.fromRGB(62, 91, 139),
	steel = Color3.fromRGB(91, 157, 205),
	blue = Color3.fromRGB(42, 145, 232),
	cyan = Color3.fromRGB(65, 225, 245),
	orange = Color3.fromRGB(255, 126, 38),
	gold = Color3.fromRGB(255, 215, 62),
	green = Color3.fromRGB(104, 224, 91),
	red = Color3.fromRGB(255, 65, 76),
	cream = Color3.fromRGB(255, 246, 220),
	purple = Color3.fromRGB(153, 105, 235),
	pink = Color3.fromRGB(255, 105, 180),
	lime = Color3.fromRGB(177, 238, 66),
}

local function makePart(parent, name, size, position, color, material, shape)
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.Position = position
	part.Anchored = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Color = color
	part.Material = material or Enum.Material.SmoothPlastic
	if shape then part.Shape = shape end
	part.Parent = parent
	return part
end

local function addNeonTrim(parent, name, size, position, color)
	local trim = makePart(parent, name, size, position, color, Enum.Material.Neon)
	trim.CanCollide = false
	trim.CastShadow = false
	return trim
end

local function addSign(parent, name, text, position, size, color, rotation, face)
	local board = makePart(parent, name, size, position, PALETTE.dark, Enum.Material.Metal)
	if rotation then board.CFrame = CFrame.new(position) * rotation end
	board.CanCollide = false
	local surface = Instance.new("SurfaceGui")
	surface.Name = "SignGui"
	surface.Face = face or Enum.NormalId.Back
	surface.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	surface.PixelsPerStud = 45
	surface.Parent = board
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Font = Enum.Font.GothamBlack
	label.Text = text
	label.TextColor3 = color
	label.TextScaled = true
	label.TextStrokeTransparency = 0.75
	label.Parent = surface
	return board
end

local function setupLighting()
	Lighting.ClockTime = 14.2
	Lighting.Brightness = 3
	Lighting.Ambient = Color3.fromRGB(145, 159, 190)
	Lighting.OutdoorAmbient = Color3.fromRGB(165, 178, 205)
	Lighting.EnvironmentDiffuseScale = 0.55
	Lighting.EnvironmentSpecularScale = 0.65
	Lighting.GlobalShadows = true
	local atmosphere = Lighting:FindFirstChildOfClass("Atmosphere") or Instance.new("Atmosphere")
	atmosphere.Density = 0.16
	atmosphere.Offset = 0.18
	atmosphere.Color = Color3.fromRGB(210, 230, 255)
	atmosphere.Decay = Color3.fromRGB(120, 155, 205)
	atmosphere.Glare = 0.12
	atmosphere.Haze = 0.55
	atmosphere.Parent = Lighting
end

local function pickModifier()
	local mods = Config.MODIFIERS
	local total = 0
	for _, m in ipairs(mods) do total += (m.Weight or 1) end
	local r = Random.new():NextNumber(0, total)
	local acc = 0
	for _, m in ipairs(mods) do
		acc += (m.Weight or 1)
		if r <= acc then return m end
	end
	return mods[1]
end

local function countAlive()
	local n, last = 0, nil
	for contestant, isAlive in pairs(alive) do
		if isAlive then
			local present = false
			if type(contestant) == "table" and contestant.IsBot then
				present = contestant.Model and contestant.Model.Parent ~= nil
			elseif typeof(contestant) == "Instance" then
				present = contestant.Parent == Players
			end
			if present then n += 1; last = contestant end
		end
	end
	return n, last
end

local function sendState(phaseOrTable, message, timeLeft, aliveCount)
	local payload
	if type(phaseOrTable) == "table" then
		payload = phaseOrTable
	else
		payload = {
			Phase = phaseOrTable or (roundActive and "Round" or "Intermission"),
			Message = message or "",
			TimeLeft = timeLeft or 0,
			Alive = aliveCount or select(1, countAlive()),
		}
	end
	payload.MapName = payload.MapName or currentMapName
	payload.Map = payload.Map or currentMapName
	payload.Modifier = payload.Modifier or (currentModifier and currentModifier.Name) or "STANDARD"
	payload.ModifierDescription = payload.ModifierDescription or (currentModifier and currentModifier.Description) or ""
	roundState:FireAllClients(payload)
end

local function getPlayerBuffs(player)
	local buffs = pendingBuffs[player]
	if not buffs then buffs = {}; pendingBuffs[player] = buffs end
	return buffs
end

local gameCtx = {
	Config = Config, PALETTE = PALETTE, makePart = makePart, addNeonTrim = addNeonTrim, addSign = addSign,
	playSound = playSound, arenaFolder = arenaFolder, botFolder = botFolder,
	generatedPlatforms = generatedPlatforms, botByModel = botByModel, alive = alive,
	secondChanceReady = secondChanceReady, currentModifier = currentModifier,
	lastLayoutSignature = lastLayoutSignature, currentMapName = currentMapName,
	roundActive = false, countAlive = countAlive, sendState = sendState,
}

local arenaApi = ArenaModule.create(gameCtx)
local botsApi = BotsModule.create(gameCtx)

local function buildArena()
	gameCtx.currentModifier = currentModifier
	gameCtx.roundActive = roundActive
	gameCtx.secondChanceReady = secondChanceReady
	gameCtx.lastLayoutSignature = lastLayoutSignature
	gameCtx.currentMapName = currentMapName
	gameCtx.generatedPlatforms = generatedPlatforms
	gameCtx.alive = alive
	local lava = arenaApi.build()
	generatedPlatforms = gameCtx.generatedPlatforms
	currentMapName = gameCtx.currentMapName
	lastLayoutSignature = gameCtx.lastLayoutSignature
	return lava
end

local function createBot(index, spawnPosition)
	return botsApi.createBot(index, spawnPosition)
end

local function runBotAI(bot)
	gameCtx.roundActive = roundActive
	gameCtx.generatedPlatforms = generatedPlatforms
	return botsApi.runBotAI(bot)
end

local function buildLobby()
	lobby:ClearAllChildren()
	makePart(lobby, "LobbyFloor", Vector3.new(150, 4, 150), Vector3.new(0, -2, 0), PALETTE.blue, Enum.Material.SmoothPlastic)
	makePart(lobby, "CentralStage", Vector3.new(48, 3, 34), Vector3.new(0, 1, -27), PALETTE.purple, Enum.Material.SmoothPlastic)
	addNeonTrim(lobby, "StageFrontGlow", Vector3.new(48, 0.35, 0.45), Vector3.new(0, 2.7, -44), PALETTE.orange)
	addSign(lobby, "MainTitle", "FLOOR  IS  LAVA", Vector3.new(0, 17, -48), Vector3.new(42, 10, 1), PALETTE.orange)
	addSign(lobby, "SubTitle", "CLIMB  •  SURVIVE  •  WIN", Vector3.new(0, 10, -48), Vector3.new(30, 3, 1), PALETTE.cream)
	local spawn = Instance.new("SpawnLocation")
	spawn.Name = "LobbySpawn"
	spawn.Size = Vector3.new(14, 1, 14)
	spawn.Position = Config.LOBBY_SPAWN - Vector3.new(0, 4, 0)
	spawn.Anchored = true
	spawn.Neutral = true
	spawn.Duration = 0
	spawn.Color = PALETTE.cyan
	spawn.Material = Enum.Material.Neon
	spawn.Parent = lobby
end

local function teleportToLobby(player)
	local character = player.Character
	if character then character:PivotTo(CFrame.new(Config.LOBBY_SPAWN + Vector3.new(0, 2, 0))) end
end

local function loadStats(player)
	local leaderstats = Instance.new("Folder")
	leaderstats.Name = "leaderstats"
	leaderstats.Parent = player
	local coins = Instance.new("IntValue"); coins.Name = "Coins"; coins.Value = 0; coins.Parent = leaderstats
	local wins = Instance.new("IntValue"); wins.Name = "Wins"; wins.Value = 0; wins.Parent = leaderstats
	if statsStore then
		local success, data = pcall(function() return statsStore:GetAsync("player_" .. player.UserId) end)
		if success and type(data) == "table" then
			coins.Value = math.max(0, tonumber(data.Coins) or 0)
			wins.Value = math.max(0, tonumber(data.Wins) or 0)
		end
	end
end

local function saveStats(player)
	if not statsStore then return end
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats then return end
	local coins = leaderstats:FindFirstChild("Coins")
	local wins = leaderstats:FindFirstChild("Wins")
	local data = { Coins = coins and coins.Value or 0, Wins = wins and wins.Value or 0 }
	pcall(function() statsStore:UpdateAsync("player_" .. player.UserId, function() return data end) end)
end

local function reward(player, amount, won)
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats then return end
	local coins = leaderstats:FindFirstChild("Coins")
	local wins = leaderstats:FindFirstChild("Wins")
	if coins then coins.Value += amount end
	if won and wins then wins.Value += 1 end
end

shopCatalog.OnServerInvoke = function(player)
	local catalog = {}
	for _, item in pairs(Config.SHOP) do
		table.insert(catalog, { Id = item.Id, Name = item.Name, Price = item.Price, Description = item.Description })
	end
	table.sort(catalog, function(a, b) return a.Price < b.Price end)
	local owned = {}
	for id, active in pairs(getPlayerBuffs(player)) do
		if active then owned[id] = true end
	end
	return catalog, owned
end

shopPurchase.OnServerInvoke = function(player, itemId)
	if type(itemId) ~= "string" then return false end
	local item = Config.SHOP[itemId]
	if not item then return false end
	if roundActive and participants[player] then return false end
	local buffs = getPlayerBuffs(player)
	if buffs[itemId] then return false end
	local leaderstats = player:FindFirstChild("leaderstats")
	local coins = leaderstats and leaderstats:FindFirstChild("Coins")
	if not coins or coins.Value < item.Price then return false end
	coins.Value -= item.Price
	buffs[itemId] = true
	playSound(Config.SOUND_SHOP, 0.5)
	saveStats(player)
	return true
end

local function runRound()
	table.clear(alive)
	table.clear(participants)
	table.clear(secondChanceReady)
	local lava = buildArena()
	playSound(Config.SOUND_ROUND_START, 0.6)

	local roster = Players:GetPlayers()
	for index, player in ipairs(roster) do
		participants[player] = true
		alive[player] = true
		local character = player.Character
		if not character or not character:FindFirstChild("HumanoidRootPart") then
			player:LoadCharacter()
			character = player.Character or player.CharacterAdded:Wait()
		end
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		local buffs = getPlayerBuffs(player)
		local jumpPower = Config.PLAYER_JUMP_POWER + ((currentModifier and currentModifier.JumpPowerBonus) or 0)
		local walkSpeed = 16
		if buffs.JumpBoost then jumpPower += 12 end
		if buffs.SpeedBoost then walkSpeed += 4 end
		if buffs.SecondChance then secondChanceReady[player] = true end
		pendingBuffs[player] = {}
		if humanoid then
			humanoid.UseJumpPower = true
			humanoid.JumpPower = jumpPower
			humanoid.WalkSpeed = walkSpeed
			humanoid.Died:Connect(function()
				alive[player] = false
				task.delay(2, function()
					if player.Parent == Players and not roundActive then teleportToLobby(player) end
				end)
			end)
		end
		if character then
			local angle = math.pi * 2 * (index - 1) / math.max(#roster, 1)
			character:PivotTo(CFrame.new(Config.ARENA_CENTER + Vector3.new(math.cos(angle) * 5, 9.5, math.sin(angle) * 5)))
		end
	end

	local botCount = (#roster <= 1) and (Config.SOLO_BOT_COUNT or 2) or 0
	for index = 1, botCount do
		local angle = math.pi * 2 * index / (botCount + 1)
		local bot = createBot(index, Config.ARENA_CENTER + Vector3.new(math.cos(angle) * 6, 9, math.sin(angle) * 6))
		if bot then
			alive[bot] = true
			task.spawn(function()
				while roundActive and bot.Model and bot.Model.Parent and bot.Humanoid and bot.Humanoid.Health > 0 do
					runBotAI(bot)
					task.wait(0.12)
				end
				alive[bot] = false
			end)
		end
	end

	roundActive = true
	gameCtx.roundActive = true
	sendState("Round", "MAP: " .. currentMapName, Config.ROUND_SECONDS, select(1, countAlive()))

	local lavaY = lava.Position.Y
	for remaining = Config.ROUND_SECONDS, 1, -1 do
		local aliveCount, lastContestant = countAlive()
		if aliveCount <= 1 and remaining < Config.ROUND_SECONDS - 4 then
			if lastContestant and typeof(lastContestant) == "Instance" and lastContestant:IsA("Player") then
				reward(lastContestant, Config.WIN_REWARD, true)
				playSound(Config.SOUND_WIN, 0.7, lastContestant.Character and lastContestant.Character:FindFirstChild("HumanoidRootPart"))
				sendState("Winner", lastContestant.Name .. " WINS!", 0, 1)
			elseif aliveCount == 0 then
				sendState("Finished", "Nobody survived this round.", 0, 0)
			else
				sendState("Winner", "BOT survives!", 0, 1)
			end
			break
		end
		local riseInterval = math.max(1, Config.LAVA_RISE_INTERVAL * ((currentModifier and currentModifier.LavaIntervalMul) or 1))
		local riseAmount = Config.LAVA_RISE_AMOUNT * ((currentModifier and currentModifier.LavaAmountMul) or 1)
		if remaining % math.max(1, math.floor(riseInterval)) == 0 then
			lavaY += riseAmount
			lava.Position = Vector3.new(lava.Position.X, lavaY, lava.Position.Z)
		end
		sendState("Round", "DODGE THE SWEEPERS  •  THE LAVA IS RISING!", remaining, aliveCount)
		task.wait(1)
	end

	roundActive = false
	gameCtx.roundActive = false

	local aliveCount, lastContestant = countAlive()
	if aliveCount == 1 and lastContestant and typeof(lastContestant) == "Instance" and lastContestant:IsA("Player") then
		reward(lastContestant, Config.WIN_REWARD, true)
		sendState("Winner", lastContestant.Name .. " WINS!", 0, 1)
	elseif aliveCount > 1 then
		for contestant in pairs(alive) do
			if typeof(contestant) == "Instance" and contestant:IsA("Player") and alive[contestant] then
				reward(contestant, Config.WIN_REWARD, true)
			end
		end
		sendState("Finished", "Time's up! Survivors win.", 0, aliveCount)
	end
	for contestant in pairs(participants) do
		if typeof(contestant) == "Instance" and contestant:IsA("Player") and not alive[contestant] then
			reward(contestant, Config.PARTICIPATION_REWARD, false)
		end
	end

	task.wait(Config.POST_ROUND_SECONDS or 6)
	for _, player in ipairs(Players:GetPlayers()) do
		teleportToLobby(player)
		saveStats(player)
	end
	sendState("Finished", "Next round soon...", 3, 0)
	task.wait(3)
end

Players.PlayerAdded:Connect(function(player)
	loadStats(player)
	pendingBuffs[player] = {}
	player.CharacterAdded:Connect(function()
		task.wait(0.5)
		if not roundActive then teleportToLobby(player) end
	end)
end)

Players.PlayerRemoving:Connect(function(player)
	saveStats(player)
	alive[player] = nil
	participants[player] = nil
	pendingBuffs[player] = nil
	secondChanceReady[player] = nil
end)

setupLighting()
buildLobby()

for _, player in ipairs(Players:GetPlayers()) do
	if not player:FindFirstChild("leaderstats") then loadStats(player) end
	pendingBuffs[player] = pendingBuffs[player] or {}
end

while true do
	while #Players:GetPlayers() < Config.MIN_PLAYERS do
		sendState("Waiting", "WAITING FOR PLAYERS", 0, 0)
		task.wait(2)
	end
	currentModifier = pickModifier()
	gameCtx.currentModifier = currentModifier
	for remaining = Config.INTERMISSION_SECONDS, 1, -1 do
		local modName = currentModifier and currentModifier.Name or "STANDARD"
		sendState("Intermission", "MODIFIER: " .. modName .. " — get ready! Open SHOP for buffs.", remaining, 0)
		task.wait(1)
	end
	local ok, err = pcall(runRound)
	if not ok then
		warn("[FloorIsLava] Round error: " .. tostring(err))
		roundActive = false
		task.wait(2)
	end
end
