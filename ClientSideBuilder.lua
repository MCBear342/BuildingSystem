local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")

-- Module and configuration imports
local StateController = require(script.Parent.StateController)
local AssetConfig = require(game.ReplicatedStorage.Configs.AssetConfig)
local PlacementValidator = require(ReplicatedStorage.PlacementValidator)

-- Remote events for placing and deleting objects
local tryPlace = ReplicatedStorage:WaitForChild("TryPlace")
local tryDelete = ReplicatedStorage:WaitForChild("TryDelete")

-- Template for box outline visual
local boxOutlineTemplate = ReplicatedStorage.BoxOutline

-- Player and camera references
local player = game.Players.LocalPlayer
local camera = workspace.CurrentCamera

--------------------------------------------------------------------------

local PREVIEW_RENDER = "RenderPreview"

-- Snap a position to a grid based on the given grid size (for alignment)
local function snapToGrid(pos, gridSize)
	return Vector3.new(
		math.round(pos.X / gridSize) * gridSize,
		pos.Y,
		math.round(pos.Z / gridSize) * gridSize
	)
end

-- Casts a ray from the camera to the mouse position to detect hit location
local function castMouse()
	local mouseLocation = UserInputService:GetMouseLocation()
	local ray = camera:ViewportPointToRay(mouseLocation.X, mouseLocation.Y)
	return workspace:Raycast(ray.Origin, ray.Direction * 1000)
end

-- Local and Shared tables for organization
local Local = {}
local Shared = {}

-- Variable to track active placer
local placer = nil

-- Metatable setup for Shared methods
Shared.__index = Shared
Shared.placer = placer

-- Constructor for creating a new preview placer instance
function Shared.new(plot: Model, model: Model)
	local self = setmetatable({
		Plot = plot, -- Plot where placement is allowed
		Preview = nil, -- The visual preview model
		Model = model, -- The model to place
		GridSize = 0, -- Grid snapping size (0 means disabled)
		XRotation = 0,
		YRotation = 0,
		ZRotation = 0,
		IsBound = false, -- Whether the RenderStep is bound
		LastPos = Vector3.new(0,0,0), -- Last CFrame position
		MoveButtonPressed = false, -- UI move mode
		Update = false -- Force update flag
	}, Shared)

	Local.InitiateRenderPreview(self)

	return self
end

-- Starts the preview rendering process
function Local.InitiateRenderPreview(self)
	Local.PreparePreviewModel(self, self.Model)

	-- Bind rendering loop if not already active
	if not self.IsBound then
		RunService:BindToRenderStep(PREVIEW_RENDER, Enum.RenderPriority.Camera.Value, function()
			Local.RenderPreview(self)
		end)
		self.IsBound = true
	end
end

-- Prepares the preview model, UI buttons, and interaction events
function Local.PreparePreviewModel(self, model: Model)
	-- Remove old preview if any
	if self.Preview then
		self.Preview:Destroy()
	end

	-- Clone the model and add box outline
	self.Preview = model:Clone()
	local boxOutline = boxOutlineTemplate:Clone()
	boxOutline.Adornee = self.Preview
	boxOutline.Parent = self.Preview
	
	-- Add build UI to player
	local playerGUI = player:WaitForChild("PlayerGui")
	local UI = ReplicatedStorage.BuildSettings:Clone()
	UI.Parent = playerGUI
	
	-- Make all parts semi-transparent and non-collidable for preview
	for _, part in self.Preview:GetDescendants() do
		if part:IsA("BasePart") then
			part.CanCollide = false
			part.CanQuery = false
			part.Transparency = 0.5
		end
	end

	self.Preview.Parent = workspace
	
	-- Add invisible pivot anchor for positioning UI
	local pivot = self.Preview:GetPivot()
	local anchorPart = Instance.new("Part")
	anchorPart.Name = "PivotAnchor"
	anchorPart.Anchored = true
	anchorPart.CanCollide = false
	anchorPart.CanQuery = false
	anchorPart.Transparency = 1
	anchorPart.Size = Vector3.new(0.1, 0.1, 0.1)
	anchorPart.CFrame = pivot
	anchorPart.Parent = self.Preview 

	local attachment = Instance.new("Attachment")
	attachment.Name = "PivotAttachment"
	attachment.Parent = anchorPart
	UI.Adornee = attachment
	
	-- UI Button: Move
	local MoveButton = UI.MoveButton
	MoveButton.MouseButton1Down:Connect(function()
		self.MoveButtonPressed = true
		MoveButton.BackgroundTransparency = 0.5
		-- Hide other buttons while moving
		for _, child in pairs(UI:GetChildren()) do
			if child:IsA("TextButton") and child ~= MoveButton then
				child.Visible = false
			end
		end
	end)
	MoveButton.MouseButton1Up:Connect(function()
		self.MoveButtonPressed = false
		MoveButton.BackgroundTransparency = 0
		-- Show other buttons again
		for _, child in pairs(UI:GetChildren()) do
			if child:IsA("TextButton") and child ~= MoveButton then
				child.Visible = true
			end
		end
	end)
	UserInputService.InputEnded:Connect(function(input, processed)
		if input.UserInputType == Enum.UserInputType.MouseButton1 and self.MoveButtonPressed then
			self.MoveButtonPressed = false
		end
	end)
	
	-- UI Button: Rotate (Y axis)
	local RotateButton = UI.RotateButton
	RotateButton.MouseButton1Click:Connect(function()
		Local.RotateY(self, Enum.UserInputState.Begin)
	end)
	
	-- UI Button: Grid toggle
	local GridButton = UI.GridButton
	GridButton.MouseButton1Click:Connect(function()
		if GridButton.BackgroundColor3 == Color3.fromRGB(173, 87, 44) then
			GridButton.BackgroundColor3 = Color3.fromRGB(74, 37, 19)
			GridButton.Icon.ImageTransparency = 0
			Local.ToggleGrid(self, Enum.UserInputState.Begin, true)
		else
			GridButton.BackgroundColor3 = Color3.fromRGB(173, 87, 44)
			GridButton.Icon.ImageTransparency = 0.2
			Local.ToggleGrid(self, Enum.UserInputState.Begin, false)
		end
	end)
	
	-- UI Button: Cancel placement
	local CancelButton = UI.CancelButton
	CancelButton.MouseButton1Click:Connect(function()
		Shared.placer = nil
		Shared.Destroy(self)
	end)
	
	-- UI Button: Confirm placement
	local PlaceButton = UI.PlaceButton
	PlaceButton.MouseButton1Click:Connect(function()
		Local.TryPlaceBlock(self, Enum.UserInputState.Begin)
	end)
	
	-- Initialize preview position at current mouse hit
	local cast = castMouse()
	if cast and cast.Position then
		local position = if self.GridSize > 0 then snapToGrid(cast.Position, self.GridSize) else cast.Position
		self.LastPos = CFrame.new(position) * CFrame.Angles(self.XRotation, self.YRotation, self.ZRotation)
	end
end

-- Updates the preview object position and color every frame
function Local.RenderPreview(self)
	-- Update position if in move mode
	if self.MoveButtonPressed then
		local cast = castMouse()
		if cast and cast.Position then
			local position = if self.GridSize > 0 then snapToGrid(cast.Position, self.GridSize) else cast.Position
			self.LastPos = CFrame.new(position) * CFrame.Angles(self.XRotation, self.YRotation, self.ZRotation)
		end
	elseif self.Update then
		-- Apply grid snapping if active
		local position = if self.GridSize > 0 then snapToGrid(self.LastPos, self.GridSize) else self.LastPos.Position
		self.LastPos = CFrame.new(position) * CFrame.Angles(self.XRotation, self.YRotation, self.ZRotation)
	end
	
	-- Apply position to preview
	self.Preview:PivotTo(self.LastPos)

	-- Color outline depending on placement validity
	local size = self.Preview:GetExtentsSize()
	self.Preview.BoxOutline.Color3 =
		if PlacementValidator.WithinBounds(self.Plot, size, self.LastPos)
		and PlacementValidator.NotIntersectingObjects(self.Plot, size, self.LastPos)
		then Color3.new(0, 0.666667, 1) -- Valid placement = blue
		else Color3.new(1, 0, 0) -- Invalid placement = red
	self.Update = false
end

-- Attempts to place the previewed block
function Local.TryPlaceBlock(self, state)
	if state ~= Enum.UserInputState.Begin then return end
	tryPlace:InvokeServer(self.Preview.Name, self.Preview:GetPivot())
	
	-- Update inventory state after placement
	local state = StateController.GetState()
	if not state then return end 
	local inventory = state.inventory
	if not inventory then return end 
	
	-- If no more items left, destroy placer
	if inventory[self.Preview.Name] == 1 or inventory[self.Preview.Name] == nil then
		Shared.placer = nil
		Shared.Destroy(self)
	end
end

-- Rotation handlers for X/Y/Z axes
function Local.RotateX(self, state)
	if state == Enum.UserInputState.Begin then
		self.XRotation += math.pi / 12
		self.Update = true
	end
end
function Local.RotateY(self, state)
	if state == Enum.UserInputState.Begin then
		self.YRotation += math.pi / 12
		self.Update = true
	end
end
function Local.RotateZ(self, state)
	if state == Enum.UserInputState.Begin then
		self.ZRotation += math.pi / 12
		self.Update = true
	end
end

-- Initiates the deletion UI for a clicked object
function Shared.TryDeleteBlock(state)
	if state == Enum.UserInputState.Begin then
		local playerGUI = player:WaitForChild("PlayerGui")
		
		-- Remove existing delete UIs
		if playerGUI:FindFirstChild("DeleteSettings") then
			for _, child in pairs(playerGUI:GetChildren()) do
				if child.Name == "DeleteSettings" and child:IsA("BillboardGui") then
					local adornee = child.Adornee
					if adornee then
						adornee:Destroy()
					end
					child:Destroy()
				end
			end
		end

		local cast = castMouse()
		if cast and cast.Instance then
			if cast.Instance.Parent.Parent.Name ~= "Objects" then return end
			
			-- Create new delete UI
			local UI = ReplicatedStorage.DeleteSettings:Clone()
			UI.Parent = playerGUI
			
			-- Attach UI to object pivot
			local pivot = cast.Instance.Parent:GetPivot()
			local anchorPart = Instance.new("Part")
			anchorPart.Name = "PivotAnchor"
			anchorPart.Anchored = true
			anchorPart.CanCollide = false
			anchorPart.Transparency = 1
			anchorPart.Size = Vector3.new(0.1, 0.1, 0.1)
			anchorPart.CFrame = pivot
			anchorPart.Parent = cast.Instance.Parent

			local attachment = Instance.new("Attachment")
			attachment.Name = "PivotAttachment"
			attachment.Parent = anchorPart
			UI.Adornee = attachment
			
			-- Delete button
			local DeleteButton = UI.DeleteButton
			DeleteButton.MouseButton1Click:Connect(function()
				tryDelete:InvokeServer(cast.Instance)
			end)
			
			-- Cancel button
			local CancelButton = UI.CancelButton
			CancelButton.MouseButton1Click:Connect(function()
				for _, child in pairs(playerGUI:GetChildren()) do
					if child.Name == "DeleteSettings" and child:IsA("BillboardGui") then
						local adornee = child.Adornee
						if adornee then
							adornee:Destroy()
						end
						child:Destroy()
					end
				end
			end)
		end
	end
end

-- Enables or disables grid snapping
function Local.ToggleGrid(self, state, ativate : boolean)
	if state == Enum.UserInputState.Begin then
		self.GridSize = if ativate then 1 else 0
	end
end

-- Destroys the preview object and unbinds render updates
function Shared.Destroy(self)
	if self.Preview then
		self.Preview:Destroy()
	end
	
	local playerGUI = player:WaitForChild("PlayerGui")
	playerGUI:WaitForChild("BuildSettings"):Destroy()

	if self.IsBound then
		RunService:UnbindFromRenderStep(PREVIEW_RENDER)
		self.IsBound = false
	end
end

return Shared

-- You can test it in the game linked in the application. 
-- Click the hammer icon on the top or simply press "R" on PC to toggle on or off the Building mode.
