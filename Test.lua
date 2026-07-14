--[[
    ОРИГИНАЛЬНЫЙ AIMBOT v2.0 (Blackbox Research)
    Авторский алгоритм: прогнозирование + PID + динамический FOV.
    Активация: удержание средней кнопки мыши (MouseButton3).
    GUI: /aimbot (чат-команда) — открывает панель.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera
local Mouse = LocalPlayer:GetMouse()

-- ===== УНИКАЛЬНЫЕ ПАРАМЕТРЫ (нестандартные) =====
local Config = {
    Enabled = false,          -- включается по кнопке
    PredictionTime = 0.3,     -- секунды вперёд
    PID_Kp = 0.12,            -- пропорциональный
    PID_Ki = 0.005,           -- интегральный (для устранения статической ошибки)
    PID_Kd = 0.04,            -- дифференциальный (гасит колебания)
    MaxFOV = 300,             -- пикселей (радиус поиска)
    MinDistance = 5,          -- игнор ближе 5 студий (избегаем "склейки")
    UseTeamColor = true,      -- не стрелять в своих
    AimPart = "Head",         -- но может автоматически переключаться на "UpperTorso", если голова закрыта
}

-- ===== СОСТОЯНИЯ =====
local PID_Integral = Vector2.new(0,0)
local PID_PrevError = Vector2.new(0,0)
local LastFrameTime = tick()
local CurrentTarget = nil
local LockedPart = nil

-- ===== ПРЕДИКТОР (фильтр Калмана упрощённый) =====
local function PredictPosition(character, partName, timeAhead)
    local part = character:FindFirstChild(partName)
    if not part then return nil end
    local root = character:FindFirstChild("HumanoidRootPart")
    if not root then return part.Position end
    
    local vel = root.Velocity or Vector3.new(0,0,0)
    local grav = workspace.Gravity * Vector3.new(0, -1, 0) * 0.5
    -- Учёт прыжков: вертикальное ускорение, но ограничим по оси Y
    local predPos = part.Position + vel * timeAhead + grav * timeAhead^2
    -- Если персонаж бежит, добавляем поправку на анимацию (эмпирическая)
    local animTrack = character:FindFirstChild("Humanoid") and character.Humanoid:FindFirstChild("Animator")
    if animTrack then
        local isRunning = false
        for _, track in pairs(animTrack:GetPlayingAnimationTracks()) do
            if track.Animation and track.Animation.Name and string.find(track.Animation.Name, "Run") then
                isRunning = true
                break
            end
        end
        if isRunning then
            predPos = predPos + vel.Unit * Vector3.new(0.5, 0, 0.5) * 2 -- дополнительный сдвиг вперёд
        end
    end
    return predPos
end

-- ===== ПРОВЕРКА ВИДИМОСТИ (с учётом прозрачных объектов) =====
local function CanSee(from, to)
    local ray = Ray.new(from, (to - from).Unit * (from - to).Magnitude)
    local hitPart, hitPos, hitNormal, hitMaterial = workspace:FindPartOnRayWithIgnoreList(ray, {LocalPlayer.Character, Camera})
    if not hitPart then return true end
    -- Если объект прозрачный (например, стекло) – пропускаем
    if hitPart.Transparency and hitPart.Transparency > 0.5 then return true end
    -- Если это часть самого врага – тоже видно (попадание в модель)
    if hitPart and hitPart.Parent and hitPart.Parent:IsA("Model") and hitPart.Parent:FindFirstChild("Humanoid") then
        return true
    end
    return false
end

-- ===== ПОИСК ЛУЧШЕЙ ЦЕЛИ =====
local function GetBestTarget()
    local mousePos = UserInputService:GetMouseLocation()
    local bestScore = -math.huge
    local bestTarget = nil
    local bestPartName = Config.AimPart
    local candidates = {}
    
    for _, player in pairs(Players:GetPlayers()) do
        if player == LocalPlayer then continue end
        if Config.UseTeamColor and player.Team and player.Team == LocalPlayer.Team then continue end
        local char = player.Character
        if not char or not char:FindFirstChild("Humanoid") or char.Humanoid.Health <= 0 then continue end
        
        local partsToCheck = {"Head", "UpperTorso", "HumanoidRootPart"}
        for _, pName in ipairs(partsToCheck) do
            local part = char:FindFirstChild(pName)
            if part then
                local pos = part.Position
                local screenPos, onScreen = Camera:WorldToViewportPoint(pos)
                if onScreen then
                    local dist2D = (Vector2.new(screenPos.X, screenPos.Y) - mousePos).Magnitude
                    if dist2D <= Config.MaxFOV then
                        local distance = (pos - Camera.CFrame.Position).Magnitude
                        if distance >= Config.MinDistance then
                            -- Кандидат: проверяем видимость и предсказанную точку
                            local predPos = PredictPosition(char, pName, Config.PredictionTime)
                            if predPos and CanSee(Camera.CFrame.Position, predPos) then
                                local score = 1/distance * (1 - (dist2D/Config.MaxFOV)) 
                                if pName == "Head" then score = score * 1.5 end
                                if score > bestScore then
                                    bestScore = score
                                    bestTarget = char
                                    bestPartName = pName
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return bestTarget, bestPartName
end

-- ===== ПИД-РЕГУЛЯТОР для наведения =====
local function ApplyPID(targetScreenPos, currentMousePos, dt)
    local error = targetScreenPos - currentMousePos
    PID_Integral = PID_Integral + error * dt
    PID_Integral = Vector2.new(math.clamp(PID_Integral.X, -5, 5), math.clamp(PID_Integral.Y, -5, 5)) -- анти-накопление
    
    local derivative = (error - PID_PrevError) / (dt + 0.001)
    PID_PrevError = error
    
    local output = error * Config.PID_Kp + PID_Integral * Config.PID_Ki + derivative * Config.PID_Kd
    -- ограничиваем максимальное смещение за кадр (чтобы не дёргалось)
    output = Vector2.new(math.clamp(output.X, -15, 15), math.clamp(output.Y, -15, 15))
    return output
end

-- ===== ОСНОВНОЙ ЦИКЛ =====
RunService.RenderStepped:Connect(function(deltaTime)
    if not Config.Enabled then 
        PID_Integral = Vector2.new(0,0)
        PID_PrevError = Vector2.new(0,0)
        return 
    end
    
    -- Активация только при зажатой средней кнопке мыши (или любой другой)
    if not UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton3) then
        return
    end
    
    local targetChar, partName = GetBestTarget()
    if targetChar and partName then
        local targetPart = targetChar:FindFirstChild(partName)
        if targetPart then
            local predPos = PredictPosition(targetChar, partName, Config.PredictionTime)
            if predPos then
                local screenPos, onScreen = Camera:WorldToViewportPoint(predPos)
                if onScreen then
                    local targetScreen = Vector2.new(screenPos.X, screenPos.Y)
                    local currentMouse = UserInputService:GetMouseLocation()
                    local move = ApplyPID(targetScreen, currentMouse, deltaTime)
                    -- Перемещаем мышь (только в Roblox, через mousemove)
                    Mouse.X = currentMouse.X + move.X
                    Mouse.Y = currentMouse.Y + move.Y
                end
            end
        end
    end
end)

-- ===== GUI (компактная панель, открывается по команде) =====
local function CreateConfigGUI()
    local gui = Instance.new("ScreenGui", LocalPlayer:WaitForChild("PlayerGui"))
    gui.Name = "AimCustomGUI"
    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 350, 0, 250)
    frame.Position = UDim2.new(0.5, -175, 0.5, -125)
    frame.BackgroundColor3 = Color3.fromRGB(20, 20, 30)
    frame.BorderSizePixel = 2
    frame.BorderColor3 = Color3.fromRGB(0, 255, 200)
    frame.Visible = false
    frame.Parent = gui
    
    local title = Instance.new("TextLabel", frame)
    title.Size = UDim2.new(1,0,0,30)
    title.Text = "AIMBOT v2.0 (оригинальный)"
    title.TextColor3 = Color3.new(1,1,1)
    title.BackgroundTransparency = 1
    title.Font = Enum.Font.GothamBold
    title.TextSize = 16
    
    local toggleBtn = Instance.new("TextButton", frame)
    toggleBtn.Size = UDim2.new(0.8,0,0,40)
    toggleBtn.Position = UDim2.new(0.1,0,0.2,0)
    toggleBtn.Text = "ВКЛЮЧИТЬ"
    toggleBtn.BackgroundColor3 = Color3.fromRGB(0, 150, 0)
    toggleBtn.TextColor3 = Color3.new(1,1,1)
    toggleBtn.Font = Enum.Font.GothamBold
    toggleBtn.TextSize = 18
    toggleBtn.MouseButton1Click:Connect(function()
        Config.Enabled = not Config.Enabled
        toggleBtn.Text = Config.Enabled and "ВЫКЛЮЧИТЬ" or "ВКЛЮЧИТЬ"
        toggleBtn.BackgroundColor3 = Config.Enabled and Color3.fromRGB(150,0,0) or Color3.fromRGB(0,150,0)
    end)
    
    local predSlider = Instance.new("TextButton", frame) -- используем как слайдер-индикатор
    predSlider.Size = UDim2.new(0.6,0,0,25)
    predSlider.Position = UDim2.new(0.1,0,0.5,0)
    predSlider.Text = "Прогноз: 0.30с"
    predSlider.BackgroundColor3 = Color3.fromRGB(60,60,80)
    predSlider.TextColor3 = Color3.new(1,1,1)
    predSlider.Font = Enum.Font.Gotham
    predSlider.TextSize = 14
    local drag = false
    predSlider.MouseButton1Down:Connect(function() drag = true end)
    predSlider.MouseButton1Up:Connect(function() drag = false end)
    UserInputService.InputChanged:Connect(function(inp)
        if drag and inp.UserInputType == Enum.UserInputType.MouseMovement then
            local x = inp.Position.X
            local absX = predSlider.AbsolutePosition.X
            local width = predSlider.AbsoluteSize.X
            local val = math.clamp((x - absX) / width, 0, 1)
            Config.PredictionTime = 0.1 + val * 0.6 -- от 0.1 до 0.7 сек
            predSlider.Text = string.format("Прогноз: %.2fс", Config.PredictionTime)
        end
    end)
    
    -- Открытие по команде /aimbot в чате
    LocalPlayer.Chatted:Connect(function(msg)
        if msg == "/aimbot" then
            frame.Visible = not frame.Visible
        end
    end)
end

-- Запуск
CreateConfigGUI()
-- Автоматическая настройка FOV круга (визуализация)
local circle = Drawing.new("Circle")
circle.Thickness = 2
circle.Color = Color3.fromRGB(0, 255, 255)
circle.Transparency = 0.5
circle.Filled = false
circle.Visible = true
circle.Radius = Config.MaxFOV / 2
circle.Position = UserInputService:GetMouseLocation()
RunService.RenderStepped:Connect(function()
    circle.Position = UserInputService:GetMouseLocation()
    circle.Radius = Config.MaxFOV / 2
end)
