local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local SoundService = game:GetService("SoundService")

local LocalPlayer = Players.LocalPlayer

-- Distinct blade spin speeds (radians/sec)
local TOOL_NAME = "Helicopter"
local CLIMB_SPIN_SPEED = 68   -- going up: fast climb RPM
local DESCEND_SPIN_SPEED = 34 -- going down: realistic controlled descent RPM
local IDLE_ON_SPIN_SPEED = 16 -- engine on / not moving: distinct idle rotor RPM
local CLIMB_SPEED = 34
local DESCEND_SPEED = 24
local MOVE_SPEED = 38

-- Exact delays (seconds)
local UP_DELAY = 0.001
local IDLE_ON_DELAY = 0.005
local DOWN_DELAY = 0.010

-- Sound 1 candidates
local SOUND_ID_CANDIDATES = {
	"rbxassetid://9118823104",
	"rbxassetid://9043887091",
	"rbxassetid://1847661821",
	"rbxassetid://9065523243",
	"rbxassetid://12222084",
}

-- Sound 2 candidates (second looped sound playing together with Sound 1)
local EXTRA_SOUND_ID_CANDIDATES = {
	"rbxassetid://9114221580",
	"rbxassetid://1838924124",
	"rbxassetid://9046863253",
	"rbxassetid://5153734507",
	"rbxassetid://12222222",
}

-- Blades brought back, red propeller hub removed, mast connected to blades, no extra back rope
local BLADE_LENGTH = 17.5
local RING_RADIUS = 0.54
local RING_TUBE_THICKNESS = 0.22
local BLADE_OFFSET_Y = 2.35
local RING_OFFSET_Y = 2.05
local MAST_HEIGHT = 2.47
local MAX_RING_PITCH_RAD = math.rad(24)

local isEquipped = false
local holdingUp = false
local holdingDown = false
local flightActive = false
local engineCut = true
local activeConn = nil
local audioLoopThread = nil
local savedAutoRotate = true
local customButtonsGui = nil
local engineBtn = nil
local hiddenJumpButtons = {}
local hiddenHeadParts = {}
local heliSound = nil
local heliLayerSound = nil
local candidateIndex = 1
local extraCandidateIndex = 1
local currentAudioMode = "stop"
local currentActiveSpin = 0

local function getRig()
	local char = LocalPlayer.Character
	if not char or not char.Parent then
		return nil, nil, nil, nil
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char:FindFirstChild("HumanoidRootPart")
	local head = char:FindFirstChild("Head")
	if not hum or not root or hum.Health <= 0 then
		return nil, nil, nil, nil
	end
	return char, hum, root, head
end

local function setOriginalHeadVisible(char, visible)
	if not char then
		return
	end

	if not visible then
		table.clear(hiddenHeadParts)
		local head = char:FindFirstChild("Head")
		if head then
			for _, desc in ipairs(head:GetDescendants()) do
				if desc:IsA("Decal") or desc:IsA("Texture") then
					if desc.Transparency < 1 then
						table.insert(hiddenHeadParts, { inst = desc, prop = "Transparency", val = desc.Transparency })
						desc.Transparency = 1
					end
				elseif desc:IsA("BasePart") then
					if desc.LocalTransparencyModifier < 1 then
						table.insert(hiddenHeadParts, { inst = desc, prop = "LocalTransparencyModifier", val = desc.LocalTransparencyModifier })
						desc.LocalTransparencyModifier = 1
					end
				end
			end
			if head:IsA("BasePart") then
				table.insert(hiddenHeadParts, { inst = head, prop = "Transparency", val = head.Transparency })
				table.insert(hiddenHeadParts, { inst = head, prop = "LocalTransparencyModifier", val = head.LocalTransparencyModifier })
				head.Transparency = 1
				head.LocalTransparencyModifier = 1
			end
		end
	else
		for _, item in ipairs(hiddenHeadParts) do
			if item.inst and item.inst.Parent then
				pcall(function()
					item.inst[item.prop] = item.val
				end)
			end
		end
		table.clear(hiddenHeadParts)
	end
end

local function ensureHeliAudio()
	if not heliSound or not heliSound.Parent then
		local s1 = Instance.new("Sound")
		s1.Name = "HelicopterRotorSound_1"
		s1.SoundId = SOUND_ID_CANDIDATES[candidateIndex] or SOUND_ID_CANDIDATES[1]
		s1.Looped = true
		s1.Volume = 0
		s1.PlaybackSpeed = 1.05
		s1.RollOffMode = Enum.RollOffMode.Linear
		s1.Parent = SoundService

		s1.AncestryChanged:Connect(function()
			if not s1.Parent then
				heliSound = nil
			end
		end)

		task.spawn(function()
			task.wait(0.75)
			if s1 and s1.Parent and not s1.IsLoaded and s1.TimeLength == 0 and candidateIndex < #SOUND_ID_CANDIDATES then
				candidateIndex += 1
				s1.SoundId = SOUND_ID_CANDIDATES[candidateIndex]
			end
		end)

		heliSound = s1
	end

	if not heliLayerSound or not heliLayerSound.Parent then
		local s2 = Instance.new("Sound")
		s2.Name = "HelicopterRotorSound_2"
		s2.SoundId = EXTRA_SOUND_ID_CANDIDATES[extraCandidateIndex] or EXTRA_SOUND_ID_CANDIDATES[1]
		s2.Looped = true
		s2.Volume = 0
		s2.PlaybackSpeed = 1.25
		s2.RollOffMode = Enum.RollOffMode.Linear
		s2.Parent = SoundService

		s2.AncestryChanged:Connect(function()
			if not s2.Parent then
				heliLayerSound = nil
			end
		end)

		task.spawn(function()
			task.wait(0.75)
			if s2 and s2.Parent and not s2.IsLoaded and s2.TimeLength == 0 and extraCandidateIndex < #EXTRA_SOUND_ID_CANDIDATES then
				extraCandidateIndex += 1
				s2.SoundId = EXTRA_SOUND_ID_CANDIDATES[extraCandidateIndex]
			end
		end)

		heliLayerSound = s2
	end

	return heliSound, heliLayerSound
end

local function stopHeliAudio()
	currentAudioMode = "stop"
	currentActiveSpin = 0
	if heliSound then
		heliSound.Volume = 0
		pcall(function()
			heliSound:Stop()
		end)
	end
	if heliLayerSound then
		heliLayerSound.Volume = 0
		pcall(function()
			heliLayerSound:Stop()
		end)
	end
end

local function getCurrentDelay(mode)
	if mode == "up" then
		return UP_DELAY
	elseif mode == "down" then
		return DOWN_DELAY
	else
		return IDLE_ON_DELAY
	end
end

local function startAudioDelayLoop()
	if audioLoopThread then
		return
	end
	audioLoopThread = task.spawn(function()
		while true do
			local running = isEquipped and not engineCut and currentActiveSpin > 0 and currentAudioMode ~= "stop"
			local delaySec = getCurrentDelay(currentAudioMode)

			if running then
				local s1, s2 = ensureHeliAudio()
				local vol1, speed1 = 0.42, 1.05
				local vol2, speed2 = 0.34, 1.25

				if currentAudioMode == "up" then
					vol1, speed1 = 0.9, 2.25
					vol2, speed2 = 0.75, 2.55
				elseif currentAudioMode == "down" then
					vol1, speed1 = 0.72, 1.55
					vol2, speed2 = 0.58, 1.75
				else
					vol1, speed1 = 0.42, 1.05
					vol2, speed2 = 0.34, 1.25
				end

				for _, pair in ipairs({
					{ sound = s1, vol = vol1, speed = speed1 },
					{ sound = s2, vol = vol2, speed = speed2 },
				}) do
					local snd = pair.sound
					if snd then
						snd.Looped = true
						snd.Volume = pair.vol
						snd.PlaybackSpeed = pair.speed
						if not snd.IsPlaying then
							pcall(function()
								snd:Play()
							end)
						else
							if snd.TimeLength > 0.08 then
								local nextPos = (snd.TimePosition + 0.025) % math.max(snd.TimeLength - 0.03, 0.02)
								pcall(function()
									snd.TimePosition = nextPos
								end)
							end
						end
					end
				end

				task.wait(delaySec)
			else
				if heliSound and heliSound.Volume > 0 then
					heliSound.Volume = 0
				end
				if heliLayerSound and heliLayerSound.Volume > 0 then
					heliLayerSound.Volume = 0
				end
				task.wait(0.02)
			end
		end
	end)
end

local function setOriginalJumpButtonsVisible(visible)
	local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end

	if not visible then
		table.clear(hiddenJumpButtons)
		for _, desc in ipairs(playerGui:GetDescendants()) do
			if desc:IsA("GuiObject") and desc.Name == "JumpButton" and desc.Visible then
				table.insert(hiddenJumpButtons, desc)
				desc.Visible = false
			end
		end
	else
		for _, btn in ipairs(hiddenJumpButtons) do
			if btn and btn.Parent then
				btn.Visible = true
			end
		end
		table.clear(hiddenJumpButtons)
	end
end

local function refreshEngineButtonVisual()
	if not engineBtn then
		return
	end
	if engineCut then
		engineBtn.BackgroundColor3 = Color3.fromRGB(185, 45, 45)
		engineBtn.Text = "ENGINE: OFF"
	else
		engineBtn.BackgroundColor3 = Color3.fromRGB(30, 34, 42)
		engineBtn.Text = "engine actived"
	end
end

local function removeFlightMovers(root)
	if not root then
		return
	end
	local bv = root:FindFirstChild("HeliFlyVel")
	local bg = root:FindFirstChild("HeliFlyGyro")
	if bv then bv:Destroy() end
	if bg then bg:Destroy() end
end

local function ensureFlightMovers(root)
	if not root then
		return nil, nil
	end
	local bv = root:FindFirstChild("HeliFlyVel")
	if not bv then
		bv = Instance.new("BodyVelocity")
		bv.Name = "HeliFlyVel"
		bv.MaxForce = Vector3.new(1e6, 1e6, 1e6)
		bv.Velocity = Vector3.zero
		bv.Parent = root
	end

	local bg = root:FindFirstChild("HeliFlyGyro")
	if not bg then
		bg = Instance.new("BodyGyro")
		bg.Name = "HeliFlyGyro"
		bg.MaxTorque = Vector3.new(1e6, 1e6, 1e6)
		bg.P = 4500
		bg.CFrame = root.CFrame
		bg.Parent = root
	end
	return bv, bg
end

local function instantEngineStop()
	engineCut = true
	flightActive = false
	holdingUp = false
	holdingDown = false
	stopHeliAudio()
	refreshEngineButtonVisual()

	local _, hum, root = getRig()
	if hum then
		hum.PlatformStand = false
		hum.AutoRotate = savedAutoRotate
	end
	if root then
		removeFlightMovers(root)
	end
end

local function destroyCustomJumpButtons()
	holdingUp = false
	holdingDown = false
	engineBtn = nil
	if customButtonsGui and customButtonsGui.Parent then
		customButtonsGui:Destroy()
	end
	customButtonsGui = nil
end

local function makeJumpStyleCircle(parentGui, name, posY, upsideDown, activeColor)
	local btn = Instance.new("ImageButton")
	btn.Name = name
	btn.Size = UDim2.new(0, 74, 0, 74)
	btn.AnchorPoint = Vector2.new(1, 1)
	btn.Position = UDim2.new(1, -28, 1, posY)
	btn.BackgroundColor3 = Color3.fromRGB(22, 25, 30)
	btn.BackgroundTransparency = 0.42
	btn.BorderSizePixel = 0
	btn.Active = true
	btn.Parent = parentGui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = btn

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(255, 255, 255)
	stroke.Thickness = 2
	stroke.Transparency = 0.45
	stroke.Parent = btn

	local chevronHolder = Instance.new("Frame")
	chevronHolder.Size = UDim2.new(0, 28, 0, 18)
	chevronHolder.Position = UDim2.new(0.5, 0, 0.5, 0)
	chevronHolder.AnchorPoint = Vector2.new(0.5, 0.5)
	chevronHolder.BackgroundTransparency = 1
	chevronHolder.Parent = btn

	local leftBar = Instance.new("Frame")
	leftBar.Size = UDim2.new(0, 15, 0, 3.5)
	leftBar.Position = UDim2.new(0.5, -5, 0.5, 0)
	leftBar.AnchorPoint = Vector2.new(0.5, 0.5)
	leftBar.Rotation = upsideDown and 38 or -38
	leftBar.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	leftBar.BackgroundTransparency = 0.1
	leftBar.BorderSizePixel = 0
	leftBar.Parent = chevronHolder
	Instance.new("UICorner", leftBar).CornerRadius = UDim.new(1, 0)

	local rightBar = Instance.new("Frame")
	rightBar.Size = UDim2.new(0, 15, 0, 3.5)
	rightBar.Position = UDim2.new(0.5, 5, 0.5, 0)
	rightBar.AnchorPoint = Vector2.new(0.5, 0.5)
	rightBar.Rotation = upsideDown and -38 or 38
	rightBar.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	rightBar.BackgroundTransparency = 0.1
	rightBar.BorderSizePixel = 0
	rightBar.Parent = chevronHolder
	Instance.new("UICorner", rightBar).CornerRadius = UDim.new(1, 0)

	btn.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			if not upsideDown then
				engineCut = false
				refreshEngineButtonVisual()
				holdingUp = true
			else
				if not engineCut then
					holdingDown = true
				end
			end
			btn.BackgroundColor3 = activeColor
			btn.BackgroundTransparency = 0.25
		end
	end)

	btn.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			if upsideDown then
				holdingDown = false
			else
				holdingUp = false
			end
			btn.BackgroundColor3 = Color3.fromRGB(22, 25, 30)
			btn.BackgroundTransparency = 0.42
		end
	end)

	return btn
end

local function createCustomJumpButtons()
	destroyCustomJumpButtons()
	setOriginalJumpButtonsVisible(false)

	local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui", 10)
	if not playerGui then
		return
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "HelicopterJumpButtonsGui"
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 1000
	gui.Parent = playerGui

	makeJumpStyleCircle(gui, "HeliUpJumpButton", -142, false, Color3.fromRGB(55, 175, 95))
	makeJumpStyleCircle(gui, "HeliDownJumpButton", -22, true, Color3.fromRGB(220, 75, 75))

	local stopBtn = Instance.new("TextButton")
	stopBtn.Name = "EngineCutButton"
	stopBtn.Size = UDim2.new(0, 96, 0, 30)
	stopBtn.AnchorPoint = Vector2.new(1, 0.5)
	stopBtn.Position = UDim2.new(1, -17, 1, -119)
	stopBtn.BackgroundColor3 = Color3.fromRGB(30, 34, 42)
	stopBtn.BackgroundTransparency = 0.2
	stopBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	stopBtn.Font = Enum.Font.GothamBold
	stopBtn.TextSize = 10.5
	stopBtn.Text = "engine actived"
	stopBtn.BorderSizePixel = 0
	stopBtn.Active = true
	stopBtn.Parent = gui
	Instance.new("UICorner", stopBtn).CornerRadius = UDim.new(0, 8)

	local stopStroke = Instance.new("UIStroke")
	stopStroke.Color = Color3.fromRGB(255, 90, 90)
	stopStroke.Thickness = 1.5
	stopStroke.Transparency = 0.35
	stopStroke.Parent = stopBtn

	engineBtn = stopBtn
	refreshEngineButtonVisual()

	stopBtn.MouseButton1Click:Connect(function()
		instantEngineStop()
	end)

	customButtonsGui = gui
end

local function resetStateEngineOff()
	flightActive = false
	holdingUp = false
	holdingDown = false
	engineCut = true
	currentAudioMode = "stop"
	currentActiveSpin = 0
	refreshEngineButtonVisual()
end

local function cleanupRig(char)
	if activeConn then
		activeConn:Disconnect()
		activeConn = nil
	end
	resetStateEngineOff()
	stopHeliAudio()
	destroyCustomJumpButtons()
	setOriginalJumpButtonsVisible(true)
	setOriginalHeadVisible(char, true)

	if char then
		local existing = char:FindFirstChild("HelicopterRig")
		if existing then
			existing:Destroy()
		end
		local hum = char:FindFirstChildOfClass("Humanoid")
		local root = char:FindFirstChild("HumanoidRootPart")
		if hum then
			hum.PlatformStand = false
			hum.AutoRotate = savedAutoRotate
		end
		if root then
			root.AssemblyAngularVelocity = Vector3.zero
			removeFlightMovers(root)
		end
	end
end

local function makePart(parent, name, size, color, material, shape)
	local p = Instance.new("Part")
	p.Name = name
	if shape then
		p.Shape = shape
	end
	p.Size = size
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.CanCollide = false
	p.Massless = true
	p.Anchored = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

local function weld(part0, part1, c0)
	local w = Instance.new("Weld")
	w.Part0 = part0
	w.Part1 = part1
	w.C0 = c0
	w.Parent = part1
	return w
end

local function createRingSegments(parent, centerPart, radius, thickness, color)
	local segments = 16
	local segLen = (2 * math.pi * radius) / segments + 0.12
	for i = 1, segments do
		local angle = ((i - 1) / segments) * math.pi * 2
		local seg = makePart(parent, "TopRingSeg_" .. i, Vector3.new(segLen, thickness, thickness), color, Enum.Material.Metal)
		weld(centerPart, seg, CFrame.new(math.cos(angle) * radius, 0, math.sin(angle) * radius) * CFrame.Angles(0, -angle + math.pi * 0.5, 0))
	end
end

local function buildCreativeEngine(rig, anchorPart, baseOffset)
	local engineCore = makePart(rig, "HeadEngineBlock", Vector3.new(1.44, 1.36, 1.44), Color3.fromRGB(22, 25, 31), Enum.Material.Metal)
	weld(anchorPart, engineCore, baseOffset)

	local coreAccent = makePart(rig, "EngineCoreAccent", Vector3.new(0.24, 0.54, 1.5), Color3.fromRGB(255, 138, 36), Enum.Material.Neon)
	weld(engineCore, coreAccent, CFrame.new(0, 0.04, 0))

	for f = -2, 2 do
		local fin = makePart(rig, "EngineCoolingFin_" .. (f + 3), Vector3.new(1.58, 0.065, 1.28), Color3.fromRGB(98, 106, 120), Enum.Material.Metal)
		weld(engineCore, fin, CFrame.new(0, f * 0.22, 0))
	end

	for _, side in ipairs({ -1, 1 }) do
		local turbo = makePart(rig, "EngineTurbo_" .. (side < 0 and "L" or "R"), Vector3.new(0.46, 0.46, 0.52), Color3.fromRGB(64, 70, 82), Enum.Material.DiamondPlate, Enum.PartType.Cylinder)
		weld(engineCore, turbo, CFrame.new(side * 0.94, 0.06, -0.18) * CFrame.Angles(0, 0, math.rad(90)))

		local turboRing = makePart(rig, "TurboBrassRing_" .. (side < 0 and "L" or "R"), Vector3.new(0.12, 0.5, 0.5), Color3.fromRGB(212, 162, 58), Enum.Material.Metal)
		weld(turbo, turboRing, CFrame.new(side * 0.14, 0, 0))
	end

	local intakeScoop = makePart(rig, "EngineIntakeScoop", Vector3.new(0.76, 0.46, 0.44), Color3.fromRGB(46, 52, 64), Enum.Material.DiamondPlate)
	weld(engineCore, intakeScoop, CFrame.new(0, 0.06, -0.86))

	local lineL = makePart(rig, "EngineOilLineL", Vector3.new(0.1, 0.84, 0.1), Color3.fromRGB(215, 158, 56), Enum.Material.Metal)
	local lineR = makePart(rig, "EngineOilLineR", Vector3.new(0.1, 0.84, 0.1), Color3.fromRGB(215, 158, 56), Enum.Material.Metal)
	weld(engineCore, lineL, CFrame.new(-0.76, 0.08, 0.12))
	weld(engineCore, lineR, CFrame.new(0.76, 0.08, 0.12))

	local exhaustL = makePart(rig, "ExhaustPipeL", Vector3.new(0.24, 0.24, 0.98), Color3.fromRGB(122, 108, 94), Enum.Material.CorrodedMetal)
	local exhaustR = makePart(rig, "ExhaustPipeR", Vector3.new(0.24, 0.24, 0.98), Color3.fromRGB(122, 108, 94), Enum.Material.CorrodedMetal)
	weld(engineCore, exhaustL, CFrame.new(-0.5, -0.14, 1.02) * CFrame.Angles(math.rad(-16), math.rad(-8), 0))
	weld(engineCore, exhaustR, CFrame.new(0.5, -0.14, 1.02) * CFrame.Angles(math.rad(-16), math.rad(8), 0))

	return engineCore
end

local function buildBrownXBlades(parent, spinnerAnchor)
	local bladeWidth = 0.4
	local bladeThick = 0.12
	local brownBladeColor = Color3.fromRGB(115, 72, 42)
	local brownTipColor = Color3.fromRGB(168, 104, 56)

	local blade1 = makePart(parent, "XBlade_1", Vector3.new(BLADE_LENGTH, bladeThick, bladeWidth), brownBladeColor, Enum.Material.Neon)
	weld(spinnerAnchor, blade1, CFrame.new(0, 0.08, 0) * CFrame.Angles(0, math.rad(45), 0))

	local tip1A = makePart(parent, "XBlade1_TipA", Vector3.new(0.95, bladeThick + 0.02, bladeWidth), brownTipColor, Enum.Material.Neon)
	local tip1B = makePart(parent, "XBlade1_TipB", Vector3.new(0.95, bladeThick + 0.02, bladeWidth), brownTipColor, Enum.Material.Neon)
	weld(blade1, tip1A, CFrame.new(-(BLADE_LENGTH * 0.5 - 0.45), 0, 0))
	weld(blade1, tip1B, CFrame.new((BLADE_LENGTH * 0.5 - 0.45), 0, 0))

	local blade2 = makePart(parent, "XBlade_2", Vector3.new(BLADE_LENGTH, bladeThick, bladeWidth), brownBladeColor, Enum.Material.Neon)
	weld(spinnerAnchor, blade2, CFrame.new(0, 0.11, 0) * CFrame.Angles(0, math.rad(-45), 0))

	local tip2A = makePart(parent, "XBlade2_TipA", Vector3.new(0.95, bladeThick + 0.02, bladeWidth), brownTipColor, Enum.Material.Neon)
	local tip2B = makePart(parent, "XBlade2_TipB", Vector3.new(0.95, bladeThick + 0.02, bladeWidth), brownTipColor, Enum.Material.Neon)
	weld(blade2, tip2A, CFrame.new(-(BLADE_LENGTH * 0.5 - 0.45), 0, 0))
	weld(blade2, tip2B, CFrame.new((BLADE_LENGTH * 0.5 - 0.45), 0, 0))
end

local function startHelicopter(char, hum, root, head)
	cleanupRig(char)
	setOriginalHeadVisible(char, false)
	createCustomJumpButtons()
	ensureHeliAudio()
	startAudioDelayLoop()

	savedAutoRotate = hum.AutoRotate
	resetStateEngineOff()

	local anchorPart = head or root
	local baseOffset = head and CFrame.new(0, 0, 0) or CFrame.new(0, 1.5, 0)

	local rig = Instance.new("Model")
	rig.Name = "HelicopterRig"
	rig.Parent = char

	local bottomEngineBlock = buildCreativeEngine(rig, anchorPart, baseOffset)

	local controllerBlock = makePart(rig, "DirectionControllerBlock", Vector3.new(1.25, 0.58, 1.25), Color3.fromRGB(24, 27, 32), Enum.Material.SmoothPlastic)
	local controllerWeld = weld(bottomEngineBlock, controllerBlock, CFrame.new(0, 0.92, 0))

	-- Continuous mast/line reaching straight into the blades with no floating gap
	local upperMast = makePart(rig, "UpperRotorMast", Vector3.new(0.2, MAST_HEIGHT, 0.2), Color3.fromRGB(105, 112, 124), Enum.Material.Metal)
	weld(controllerBlock, upperMast, CFrame.new(0, MAST_HEIGHT * 0.5, 0))

	local topRingAnchor = makePart(rig, "TopRingAnchor", Vector3.new(0.2, 0.2, 0.2), Color3.fromRGB(105, 112, 124), Enum.Material.Metal)
	topRingAnchor.Transparency = 1
	local ringTiltWeld = weld(controllerBlock, topRingAnchor, CFrame.new(0, RING_OFFSET_Y, 0))

	createRingSegments(rig, topRingAnchor, RING_RADIUS, RING_TUBE_THICKNESS, Color3.fromRGB(130, 138, 152))

	local ropeDirections = {
		Vector3.new(-1, 0, -1).Unit,
		Vector3.new(1, 0, -1).Unit,
		Vector3.new(-1, 0, 1).Unit,
		Vector3.new(1, 0, 1).Unit,
	}
	local ropes = {}
	for i, dirVec in ipairs(ropeDirections) do
		local rope = makePart(rig, "ControlRope_" .. i, Vector3.new(0.1, 1, 0.1), Color3.fromRGB(225, 185, 95), Enum.Material.SmoothPlastic)
		local ropeWeld = Instance.new("Weld")
		ropeWeld.Part0 = controllerBlock
		ropeWeld.Part1 = rope
		ropeWeld.Parent = rope
		table.insert(ropes, { part = rope, weld = ropeWeld, dir = dirVec })
	end

	local bladeSpinMotor = Instance.new("Motor6D")
	bladeSpinMotor.Name = "XBladeSpin"
	bladeSpinMotor.Part0 = controllerBlock

	local rotorSpinnerAnchor = makePart(rig, "RotorSpinnerAnchor", Vector3.new(0.2, 0.2, 0.2), Color3.fromRGB(115, 72, 42), Enum.Material.Metal)
	rotorSpinnerAnchor.Transparency = 1
	bladeSpinMotor.Part1 = rotorSpinnerAnchor
	bladeSpinMotor.C0 = CFrame.new(0, BLADE_OFFSET_Y, 0)
	bladeSpinMotor.Parent = rotorSpinnerAnchor

	buildBrownXBlades(rig, rotorSpinnerAnchor)

	local bladeAngle = 0
	local controllerYaw = 0
	local currentPitchX = 0
	local currentRollZ = 0

	local function updateRopesVisual()
		local blockCF = controllerBlock.CFrame
		local ringCF = topRingAnchor.CFrame
		for _, rData in ipairs(ropes) do
			local pStart = blockCF:PointToWorldSpace(rData.dir * 0.5 + Vector3.new(0, 0.2, 0))
			local pEnd = ringCF:PointToWorldSpace(rData.dir * RING_RADIUS)
			local delta = pEnd - pStart
			local dist = delta.Magnitude
			if dist > 0.01 then
				rData.part.Size = Vector3.new(0.1, dist, 0.1)
				local midWorldCF = CFrame.lookAt((pStart + pEnd) * 0.5, pEnd) * CFrame.Angles(math.pi * 0.5, 0, 0)
				rData.weld.C0 = blockCF:ToObjectSpace(midWorldCF)
			end
		end
	end

	hum.Died:Connect(function()
		cleanupRig(char)
	end)

	activeConn = RunService.Heartbeat:Connect(function(dt)
		if not isEquipped then
			currentAudioMode = "stop"
			currentActiveSpin = 0
			return
		end
		local c, h, r = getRig()
		if not c or not h or not r then
			resetStateEngineOff()
			stopHeliAudio()
			return
		end

		local upHeld = holdingUp or UserInputService:IsKeyDown(Enum.KeyCode.Space)
		local downHeld = holdingDown or UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.C)
		local moveDir = h.MoveDirection

		local flatMove = Vector3.zero
		if moveDir.Magnitude > 0.05 then
			local f = Vector3.new(moveDir.X, 0, moveDir.Z)
			if f.Magnitude > 0.001 then
				flatMove = f.Unit
				controllerYaw = math.atan2(-flatMove.X, -flatMove.Z)
			end
		elseif workspace.CurrentCamera then
			local cl = workspace.CurrentCamera.CFrame.LookVector
			local flatCam = Vector3.new(cl.X, 0, cl.Z)
			if flatCam.Magnitude > 0.001 then
				controllerYaw = math.atan2(-flatCam.X, -flatCam.Z)
			end
		end
		controllerWeld.C0 = CFrame.new(0, 0.92, 0) * CFrame.Angles(0, controllerYaw, 0)

		local targetPitchX = 0
		local targetRollZ = 0
		if flatMove.Magnitude > 0.05 then
			local localDir = controllerBlock.CFrame:VectorToObjectSpace(flatMove)
			targetPitchX = math.clamp(localDir.Z, -1, 1) * MAX_RING_PITCH_RAD
			targetRollZ = math.clamp(-localDir.X, -1, 1) * MAX_RING_PITCH_RAD
		end

		local alpha = math.clamp(dt * 12, 0, 1)
		currentPitchX = currentPitchX + (targetPitchX - currentPitchX) * alpha
		currentRollZ = currentRollZ + (targetRollZ - currentRollZ) * alpha
		ringTiltWeld.C0 = CFrame.new(0, RING_OFFSET_Y, 0) * CFrame.Angles(currentPitchX, 0, currentRollZ)

		if engineCut then
			flightActive = false
			h.PlatformStand = false
			h.AutoRotate = savedAutoRotate
			removeFlightMovers(r)
			currentAudioMode = "stop"
			currentActiveSpin = 0
			updateRopesVisual()
			return
		end

		if upHeld or downHeld then
			flightActive = true
		end

		local activeSpinSpeed = IDLE_ON_SPIN_SPEED
		local audioMode = "idle"

		if flightActive then
			h.PlatformStand = true
			h.AutoRotate = false
			local bv, bg = ensureFlightMovers(r)

			local horizVel = flatMove * MOVE_SPEED
			local vertVel = 0

			if upHeld then
				vertVel = CLIMB_SPEED
				activeSpinSpeed = CLIMB_SPIN_SPEED
				audioMode = "up"
			elseif downHeld then
				vertVel = -DESCEND_SPEED
				activeSpinSpeed = DESCEND_SPIN_SPEED
				audioMode = "down"
			else
				vertVel = 0
				activeSpinSpeed = IDLE_ON_SPIN_SPEED
				audioMode = "idle"
			end

			if bv then
				bv.Velocity = Vector3.new(horizVel.X, vertVel, horizVel.Z)
			end
			if bg then
				local cam = workspace.CurrentCamera
				local faceDir = horizVel.Magnitude > 0.1 and horizVel.Unit
					or (cam and Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z) or Vector3.new(0, 0, -1))
				if faceDir.Magnitude < 0.001 then
					faceDir = Vector3.new(0, 0, -1)
				end
				bg.CFrame = CFrame.lookAt(r.Position, r.Position + faceDir.Unit)
			end
		else
			h.PlatformStand = false
			h.AutoRotate = savedAutoRotate
			removeFlightMovers(r)
			activeSpinSpeed = IDLE_ON_SPIN_SPEED
			audioMode = "idle"
		end

		bladeAngle = (bladeAngle + activeSpinSpeed * dt) % (math.pi * 2)
		bladeSpinMotor.C0 = CFrame.new(0, BLADE_OFFSET_Y, 0) * CFrame.Angles(0, bladeAngle, 0)

		currentAudioMode = audioMode
		currentActiveSpin = activeSpinSpeed
		updateRopesVisual()
	end)
end

local function giveHelicopterTool()
	local backpack = LocalPlayer:FindFirstChild("Backpack") or LocalPlayer:WaitForChild("Backpack", 10)
	if not backpack then
		return
	end

	local oldPackTool = backpack:FindFirstChild(TOOL_NAME)
	if oldPackTool then
		oldPackTool:Destroy()
	end
	if LocalPlayer.Character then
		local oldCharTool = LocalPlayer.Character:FindFirstChild(TOOL_NAME)
		if oldCharTool then
			oldCharTool:Destroy()
		end
	end

	local tool = Instance.new("Tool")
	tool.Name = TOOL_NAME
	tool.RequiresHandle = false
	tool.CanBeDropped = true

	tool.Equipped:Connect(function()
		isEquipped = true
		resetStateEngineOff()
		local char, hum, root, head = getRig()
		if char and hum and root then
			startHelicopter(char, hum, root, head)
		end
	end)

	tool.Unequipped:Connect(function()
		isEquipped = false
		resetStateEngineOff()
		cleanupRig(LocalPlayer.Character)
	end)

	tool.Destroying:Connect(function()
		isEquipped = false
		resetStateEngineOff()
		cleanupRig(LocalPlayer.Character)
	end)

	tool.Parent = backpack
	local _, hum = getRig()
	if hum then
		pcall(function()
			hum:EquipTool(tool)
		end)
	end
end

LocalPlayer.CharacterAdded:Connect(function()
	isEquipped = false
	resetStateEngineOff()
	cleanupRig(LocalPlayer.Character)
	task.wait(0.2)
	giveHelicopterTool()
end)

giveHelicopterTool()
