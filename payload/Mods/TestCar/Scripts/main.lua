-- TestCar v12: машина-призрак сквозь стены + полоска-указатель. Поиск по НОМЕРУ машины.
--
-- /tcar plate <номер>      показать машину с этим номером; регион можно дописать слитно (А123ВС или А123ВС77).
--                          Пробелы, регистр и похожие буквы (рус./лат.) не важны
-- /tcar nums on|off        номера текстом над всеми прогруженными машинами
-- /tcar off                убрать всё и вернуть материалы машины
-- /tcar car real|box|off   real = настоящая машина-призрак, box = каркас, off = без машины
-- /tcar line on|off        мягкая полоска + точка на машине
-- /tcar occ off|on         off = отключить occlusion culling (если машина пропадает за стеной); on = вернуть как было
-- /tcar far on|off         on = увеличить дальность прорисовки (r.ViewDistanceScale), чтобы призрак не пропадал вдали
-- /tcar swap | col         только для каркаса box (повернуть оси / габариты по коллизии)
-- /tcar cars | dump        список машин в логе / поля VehiclePool
local UEHelpers = require("UEHelpers")
local TEMP = os.getenv("TEMP")
local CHAT = TEMP .. "\\tcar_chat.txt"
local DUMP = TEMP .. "\\tcar_dump.txt"
local LOG = TEMP .. "\\tcar_log.txt"
local target, ui, lastState = nil, nil, ""
local carMode, showLine = "real", true
local onlyCol, swapAxes = false, false
local dims = {}
local frameNo = 0
local dumpedFor = nil
local uid = 0

-- внешний вид (можно править)
local COLOR_BOX  = { R = 0.25, G = 1.00, B = 0.45, A = 0.85 }
local COLOR_LINE = { R = 0.45, G = 0.85, B = 1.00, A = 0.50 } -- мягкая голубая полоска
local COLOR_DOT  = { R = 0.45, G = 0.85, B = 1.00, A = 0.85 }
local COLOR_LAST = { R = 1.00, G = 0.60, B = 0.10, A = 0.70 } -- оранжевая: «последняя известная позиция»
local FAR_SCALE  = 10
local lastSeen, tracerIsLast = {}, false
local THICK_BOX, THICK_LINE, DOT_SIZE = 2, 2, 8
local NEAR = 10
local MAXL = 25
local TRACER = MAXL

-- призрак машины
local MATPATH = "/DatasmithContent/Materials/StdTranslucent/M_StdTranslucent.M_StdTranslucent"
local SORT_PRIORITY = 100
local xr = { saved = {}, sortSaved = {}, mat = nil, carAddr = nil, tick = 0, retryAt = 0 }

os.remove(CHAT)

local function flog(s)
    local f = io.open(LOG, "a")
    if f then f:write(os.date("%H:%M:%S ") .. s .. "\n"); f:close() end
end
local function log(s) print("[TestCar] " .. s .. "\n"); flog(s) end
local function state(s) if s ~= lastState then lastState = s; log(s) end end
-- номер лежит в обычных (не UPROPERTY) полях компонента: объявляем их по смещениям.
-- Смещения сняты с текущей сборки HassleOnline-Win64-Shipping.exe, после обновления игры перепроверить.
local plateReady, plateErr = pcall(function()
    for _, p in ipairs({
        { "AhkPlateType",   PropertyTypes.ByteProperty, 0xC0 },
        { "AhkPlateNumber", PropertyTypes.StrProperty,  0xC8 },
        { "AhkPlateRegion", PropertyTypes.StrProperty,  0xD8 },
    }) do
        RegisterCustomProperty({ Name = p[1], Type = p[2], OffsetInternal = p[3],
            BelongsToClass = "/Script/HassleOnline.LicensePlateComponent" })
    end
end)
if not plateReady then log("поля номера не объявлены: " .. tostring(plateErr)) end

local function valid(o)
    local ok, r = pcall(function() return o ~= nil and o:IsValid() end)
    return ok and r
end
local function prop(o, p)
    local ok, v = pcall(function() return o[p] end)
    if ok then return v end
end
local function vecXYZ(v)
    if v == nil then return nil end
    local ok, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then return x, y, z end
    return nil
end

local function allVehicles()
    local out, seen = {}, {}
    for _, cn in ipairs({ "Automobile", "Vehicle" }) do
        for _, v in ipairs(FindAllOf(cn) or {}) do
            if valid(v) then
                local ok, addr = pcall(function() return v:GetAddress() end)
                local okN, name = pcall(function() return v:GetFullName() end)
                if ok and not seen[addr] and not (okN and name:find("Default__", 1, true)) then
                    seen[addr] = true
                    out[#out + 1] = v
                end
            end
        end
    end
    return out
end

local function netId(v)
    local ok, id = pcall(function() return v.NetworkID end)
    if ok and type(id) == "number" then return math.tointeger(id) or id end
end

---------------------------------------------------------------------------
-- номер машины
---------------------------------------------------------------------------
-- русские буквы, которые на номерах выглядят как латинские
local LOOKALIKE = { [0x410] = "A", [0x412] = "B", [0x415] = "E", [0x41A] = "K", [0x41C] = "M", [0x41D] = "H",
    [0x41E] = "O", [0x420] = "P", [0x421] = "C", [0x422] = "T", [0x423] = "Y", [0x425] = "X", [0x406] = "I" }

-- к одному виду: без пробелов и дефисов, заглавные, кириллица-двойники -> латиница
local function normPlate(s)
    local out = {}
    local ok = pcall(function()
        for _, c in utf8.codes(s or "") do
            if c < 128 then
                local ch = string.char(c)
                if ch:match("%w") then out[#out + 1] = ch:upper() end
            elseif c >= 0x400 and c <= 0x4FF then
                if c >= 0x430 and c <= 0x44F then c = c - 32
                elseif c >= 0x450 and c <= 0x45F then c = c - 80 end
                if c == 0x401 then c = 0x415 end
                out[#out + 1] = LOOKALIKE[c] or utf8.char(c)
            end
        end
    end)
    return ok and table.concat(out) or ""
end

-- номер и регион машины; nil, если прочитать нельзя
local function plateOf(car)
    if not plateReady then return nil end
    local ok, num, reg = pcall(function()
        local c = car.LicensePlateComponent
        if not c:IsValid() then return nil end
        return c.AhkPlateNumber:ToString(), c.AhkPlateRegion:ToString()
    end)
    if ok then return num, reg end
end

local function plateMatch(car, want)
    local num, reg = plateOf(car)
    local n = normPlate(num)
    return n ~= "" and (want == n or want == n .. normPlate(reg))
end

---------------------------------------------------------------------------
-- тип (модель) машины
---------------------------------------------------------------------------
-- свойства объекта вместе с родительскими классами (без базовых классов движка)
local STOP = { Object = true, Actor = true, Pawn = true, DataAsset = true, PrimaryDataAsset = true }
local function allProps(obj)
    local out = {}
    pcall(function()
        local cls = obj:GetClass()
        while valid(cls) and not STOP[cls:GetFName():ToString()] do
            cls:ForEachProperty(function(p)
                out[#out + 1] = { name = p:GetFName():ToString(), type = p:GetClass():GetFName():ToString() }
            end)
            cls = cls:GetSuperStruct()
        end
    end)
    return out
end

local TYPE_NAMES = { modelid = true, model = true, typeid = true, vehiclemodel = true, vehicletypeid = true, id = true }
local NUMERIC = { IntProperty = true, UInt16Property = true, Int16Property = true, UInt32Property = true, ByteProperty = true }
local fieldByClass = {} -- класс -> имя поля с номером типа или false

local function numberField(obj)
    local ok, cn = pcall(function() return obj:GetClass():GetFullName() end)
    if not ok then return nil end
    local f = fieldByClass[cn]
    if f == nil then
        f = false
        for _, p in ipairs(allProps(obj)) do
            if NUMERIC[p.type] and TYPE_NAMES[p.name:lower()] then f = p.name; break end
        end
        fieldByClass[cn] = f
    end
    if f then
        local v = prop(obj, f)
        if type(v) == "number" then return math.tointeger(v), f end
    end
end

local function cfgName(car)
    local cfg = prop(car, "Config")
    if valid(cfg) then
        local ok, n = pcall(function() return cfg:GetFName():ToString() end)
        if ok then return n, cfg end
    end
end

-- номер типа и откуда он взят
local function typeOf(car)
    local t, f = numberField(car)
    if t then return t, "машина." .. f end
    local name, cfg = cfgName(car)
    if not name then return nil end
    t, f = numberField(cfg)
    if t then return t, "Config." .. f end
    local digits = name:match("^(%d+)$") or name:match("_(%d%d%d+)$")
    if digits then return math.tointeger(tonumber(digits)), "имя Config " .. name end
end

local function carsInfo()
    local list, parts = allVehicles(), {}
    for i = 1, math.min(30, #list) do
        local v = list[i]
        local num, reg = plateOf(v)
        parts[#parts + 1] = string.format("[номер=%s регион=%s net=%s type=%s]", tostring(num), tostring(reg), tostring(netId(v)), tostring((typeOf(v))))
    end
    return "машин в мире: " .. #list .. " " .. table.concat(parts, " ")
end

-- читаем только простые типы, чтобы дамп не уронил игру
local SIMPLE = { IntProperty = true, UInt16Property = true, Int16Property = true, UInt32Property = true, Int64Property = true,
    ByteProperty = true, EnumProperty = true, FloatProperty = true, DoubleProperty = true, BoolProperty = true }

local function dumpObject(f, title, obj)
    if not valid(obj) then f:write("  " .. title .. ": нет\n"); return end
    local ok, full = pcall(function() return obj:GetFullName() end)
    f:write("  " .. title .. ": " .. (ok and full or "?") .. "\n")
    for _, p in ipairs(allProps(obj)) do
        local value = ""
        pcall(function()
            if SIMPLE[p.type] then value = " = " .. tostring(obj[p.name])
            elseif p.type == "NameProperty" or p.type == "StrProperty" or p.type == "TextProperty" then
                value = " = " .. obj[p.name]:ToString()
            elseif p.type == "ObjectProperty" then
                local o = obj[p.name]
                if valid(o) then value = " = " .. o:GetFullName() end
            end
        end)
        f:write("    " .. p.name .. " : " .. p.type .. value .. "\n")
    end
end

local function dump()
    local f = io.open(DUMP, "w")
    local list = allVehicles()
    f:write("машин в мире: " .. #list .. "\n")
    for i = 1, math.min(6, #list) do
        local v = list[i]
        f:write("\n== машина " .. i .. " net=" .. tostring(netId(v)) .. " ==\n")
        dumpObject(f, "актор", v)
        dumpObject(f, "Config", prop(v, "Config"))
    end
    dumpObject(f, "VehiclePool", FindFirstOf("VehiclePool"))
    f:close()
    log("дамп записан в " .. DUMP)
end

-- ближайшая к камере машина с нужным номером (своя не считается)
local pickAddr, foundCount = nil, 0
local function findCar(want)
    local pc = UEHelpers.GetPlayerController()
    local cam = pc.PlayerCameraManager:GetCameraLocation()
    local myAddr
    pcall(function() myAddr = pc.Pawn.Vehicle:GetAddress() end)
    local best, bestD, cur, curD
    foundCount = 0
    for _, v in ipairs(allVehicles()) do
        if plateMatch(v, want) and prop(v, "bHidden") ~= true and v:GetAddress() ~= myAddr then
            local ok, x, y, z = pcall(function() return vecXYZ(v:K2_GetActorLocation()) end)
            if ok and x and math.abs(x) + math.abs(y) + math.abs(z) >= 1 and z > -20000 then
                local d = math.sqrt((x - cam.X) ^ 2 + (y - cam.Y) ^ 2 + (z - cam.Z) ^ 2)
                foundCount = foundCount + 1
                if not bestD or d < bestD then best, bestD = v, d end
                if v:GetAddress() == pickAddr then cur, curD = v, d end
            end
        end
    end
    -- не прыгаем между машинами: меняем цель, только если другая ближе на 10 м
    if cur and curD <= bestD + 1000 then best = cur end
    pickAddr = best and best:GetAddress() or nil
    return best
end

---------------------------------------------------------------------------
-- призрак настоящей машины: M_StdTranslucent + bDisableDepthTest
---------------------------------------------------------------------------
local function carComps(car)
    local out, seen = {}, {}
    local addr = car:GetAddress()
    for _, cls in ipairs({ "SkeletalMeshComponent", "StaticMeshComponent", "VehiclePartMeshComponent" }) do
        for _, c in ipairs(FindAllOf(cls) or {}) do
            if valid(c) then
                local okO, outer = pcall(function() return c:GetOuter() end)
                if okO and valid(outer) and outer:GetAddress() == addr then
                    local a = c:GetAddress()
                    if not seen[a] then seen[a] = true; out[#out + 1] = c end
                end
            end
        end
    end
    return out
end

local function getGhostMat()
    local m = StaticFindObject(MATPATH)
    if valid(m) then return m end
    for _, x in ipairs(FindAllOf("Material") or {}) do
        local ok, n = pcall(function() return x:GetFullName() end)
        if ok and n:find("M_StdTranslucent", 1, true) then return x end
    end
end

local function newObj(cls, outer)
    uid = uid + 1
    return StaticConstructObject(StaticFindObject("/Script/UMG." .. cls), outer, FName("TCar" .. cls .. os.time() .. "_" .. uid))
end

local function same(x, y)
    local ok, r = pcall(function() return x:GetAddress() == y:GetAddress() end)
    return ok and r
end

-- пока на машине призрак, родные материалы может удалить сборщик мусора UE: держим их в скрытом виджете
local function keepAlive(list)
    local w = newObj("UserWidget", UEHelpers.GetGameViewportClient().GameInstance)
    w.WidgetTree = newObj("WidgetTree", w)
    local canvas = newObj("CanvasPanel", w.WidgetTree)
    w.WidgetTree.RootWidget = canvas
    for _, s in ipairs(list) do
        local b = newObj("Border", w.WidgetTree)
        canvas:AddChildToCanvas(b)
        b:SetBrushFromMaterial(s.orig)
    end
    w:SetVisibility(1)
    w:AddToViewport(-100)
    return w
end

local function xrayRestore()
    local n, total = 0, #xr.saved
    for _, s in ipairs(xr.saved) do
        if valid(s.comp) then
            local okC, cur = pcall(function() return s.comp:GetMaterial(s.slot) end)
            -- слот, который игра уже сменила сама (покраска, повреждения), не трогаем
            if okC and same(cur, xr.mat) then
                local orig = nil -- если родной пропал, ставим материал меша, но не оставляем призрака
                if valid(s.orig) then orig = s.orig end
                if pcall(function() s.comp:SetMaterial(s.slot, orig) end) and orig then n = n + 1 end
            end
        end
    end
    for _, s in ipairs(xr.sortSaved) do
        if valid(s.comp) then pcall(function() s.comp:SetTranslucentSortPriority(s.old) end) end
    end
    if valid(xr.mat) then pcall(function() xr.mat.bDisableDepthTest = xr.depthWas == true end) end
    if valid(xr.keeper) then pcall(function() xr.keeper:RemoveFromParent() end) end
    if total > 0 then log("материалы восстановлены: " .. n .. " из " .. total) end
    xr.saved, xr.sortSaved, xr.mat, xr.carAddr, xr.keeper = {}, {}, nil, nil, nil
end

local function xrayApply(car)
    xrayRestore()
    local mat = getGhostMat()
    if not mat then log("M_StdTranslucent не найден в памяти — призрак недоступен"); xr.retryAt = xr.tick + 150; return end
    local comps, saved, sorts = carComps(car), {}, {}
    for _, comp in ipairs(comps) do
        if prop(comp, "bVisible") ~= false then
            local okN, n = pcall(function() return comp:GetNumMaterials() end)
            if okN and type(n) == "number" then
                local old = prop(comp, "TranslucencySortPriority")
                if type(old) == "number" then sorts[#sorts + 1] = { comp = comp, old = old } end
                for i = 0, n - 1 do
                    local okM, orig = pcall(function() return comp:GetMaterial(i) end)
                    if okM and valid(orig) then
                        if same(orig, mat) then pcall(function() comp:SetMaterial(i, nil) end) -- остаток от прошлого раза
                        else saved[#saved + 1] = { comp = comp, slot = i, orig = orig } end
                    end
                end
            end
        end
    end
    -- без сохранённых ссылок материалы не трогаем
    local ok, keeper = pcall(keepAlive, saved)
    if not ok then log("призрак отменён, материалы не сохранить: " .. tostring(keeper)); xr.retryAt = xr.tick + 150; return end
    xr.keeper, xr.mat, xr.depthWas = keeper, mat, prop(mat, "bDisableDepthTest")
    xr.saved, xr.sortSaved = saved, sorts
    pcall(function() mat.bDisableDepthTest = true end) -- флаг ставим ДО замены материалов
    for _, s in ipairs(sorts) do pcall(function() s.comp.TranslucencySortPriority = SORT_PRIORITY end) end
    local slots = 0
    for _, s in ipairs(saved) do
        if pcall(function() s.comp:SetMaterial(s.slot, mat) end) then slots = slots + 1 end
    end
    xr.carAddr = car:GetAddress()
    if slots == 0 then xr.retryAt = xr.tick + 150 end
    log(string.format("призрак: компонентов %d, слотов заменено %d", #comps, slots))
end

-- материалы могли сбросить (покраска, повреждения) — проверяем первый слот
local function xrayStillApplied()
    local s = xr.saved[1]
    if not s or not valid(s.comp) or not valid(xr.mat) then return false end
    local ok, cur = pcall(function() return s.comp:GetMaterial(s.slot) end)
    if not ok or not valid(cur) then return false end
    local okA, a = pcall(function() return cur:GetAddress() end)
    local okB, b = pcall(function() return xr.mat:GetAddress() end)
    return okA and okB and a == b
end

---------------------------------------------------------------------------
-- occlusion culling (если машина пропадает за стеной)
---------------------------------------------------------------------------
local occSaved = nil
local function setOcclusion(disable)
    local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local function get(n)
        local ok, v = pcall(function() return ksl:GetConsoleVariableIntValue(n) end)
        if ok and type(v) == "number" then return v end
    end
    local function run(cmd)
        pcall(function() ksl:ExecuteConsoleCommand(UEHelpers.GetWorld(), cmd, UEHelpers.GetPlayerController()) end)
    end
    if disable then
        if not occSaved then
            occSaved = { q = get("r.AllowOcclusionQueries") or 1, h = get("r.HZBOcclusion") or 0 }
        end
        run("r.AllowOcclusionQueries 0"); run("r.HZBOcclusion 0")
        log("occlusion culling отключён (было: queries=" .. occSaved.q .. ", hzb=" .. occSaved.h .. "). Вернуть: /tcar occ on")
    else
        if not occSaved then return end
        local q, h = occSaved.q, occSaved.h
        run("r.AllowOcclusionQueries " .. q); run("r.HZBOcclusion " .. h)
        occSaved = nil
        log("occlusion culling возвращён (queries=" .. q .. ", hzb=" .. h .. ")")
    end
end

---------------------------------------------------------------------------
-- дальняя прорисовка: призрак не должен пропадать из-за distance culling
---------------------------------------------------------------------------
local farSaved = nil
local function setFar(enable)
    local ksl = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local function get(n)
        local ok, v = pcall(function() return ksl:GetConsoleVariableFloatValue(n) end)
        if ok and type(v) == "number" then return v end
        ok, v = pcall(function() return ksl:GetConsoleVariableIntValue(n) end)
        if ok and type(v) == "number" then return v end
    end
    local function run(cmd)
        pcall(function() ksl:ExecuteConsoleCommand(UEHelpers.GetWorld(), cmd, UEHelpers.GetPlayerController()) end)
    end
    if enable then
        if not farSaved then farSaved = { v = get("r.ViewDistanceScale") or 1 } end
        run("r.ViewDistanceScale " .. FAR_SCALE)
        log("дальняя прорисовка включена: r.ViewDistanceScale " .. FAR_SCALE .. " (было " .. tostring(farSaved.v) .. "). Вернуть: /tcar far off")
    else
        if not farSaved then return end
        local v = farSaved.v
        run("r.ViewDistanceScale " .. v)
        farSaved = nil
        log("дальняя прорисовка возвращена: r.ViewDistanceScale " .. v)
    end
end

---------------------------------------------------------------------------
-- UI: пул линий + точка на машине
---------------------------------------------------------------------------
local function makeUI()
    local new = newObj
    local w = new("UserWidget", UEHelpers.GetGameViewportClient().GameInstance)
    w.WidgetTree = new("WidgetTree", w)
    local canvas = new("CanvasPanel", w.WidgetTree)
    w.WidgetTree.RootWidget = canvas
    local lines = {}
    for i = 1, MAXL do
        local b = new("Border", w.WidgetTree)
        b:SetBrushColor(i == TRACER and COLOR_LINE or COLOR_BOX)
        b:SetRenderTransformPivot({ X = 0, Y = 0.5 })
        local slot = canvas:AddChildToCanvas(b)
        b:SetVisibility(1)
        lines[i] = { b = b, slot = slot, vis = false, frame = 0 }
    end
    local d = new("Border", w.WidgetTree)
    d:SetBrushColor(COLOR_DOT)
    d:SetRenderTransformPivot({ X = 0.5, Y = 0.5 })
    local dslot = canvas:AddChildToCanvas(d)
    dslot:SetSize({ X = DOT_SIZE, Y = DOT_SIZE })
    d:SetRenderTransformAngle(45)
    d:SetVisibility(1)
    w:AddToViewport(100)
    w:SetVisibility(3)
    tracerIsLast = false
    return { w = w, lines = lines, dot = { b = d, slot = dslot, vis = false, frame = 0 } }
end

local function hide()
    if ui and valid(ui.w) then ui.w:SetVisibility(1) end
end

local function setLine(i, x1, y1, x2, y2, thick)
    local L = ui.lines[i]
    local dx, dy = x2 - x1, y2 - y1
    L.slot:SetPosition({ X = x1, Y = y1 - thick / 2 })
    L.slot:SetSize({ X = math.sqrt(dx * dx + dy * dy), Y = thick })
    L.b:SetRenderTransformAngle(math.deg(math.atan(dy, dx)))
    if not L.vis then L.b:SetVisibility(3); L.vis = true end
    L.frame = frameNo
end

local function setDot(x, y)
    local D = ui.dot
    D.slot:SetPosition({ X = x - DOT_SIZE / 2, Y = y - DOT_SIZE / 2 })
    if not D.vis then D.b:SetVisibility(3); D.vis = true end
    D.frame = frameNo
end

local function hideUnused()
    for i = 1, MAXL do
        local L = ui.lines[i]
        if L.vis and L.frame ~= frameNo then L.b:SetVisibility(1); L.vis = false end
    end
    local D = ui.dot
    if D.vis and D.frame ~= frameNo then D.b:SetVisibility(1); D.vis = false end
end

---------------------------------------------------------------------------
-- габариты (для каркаса box и центра машины)
---------------------------------------------------------------------------
local boxWarned = false
local function getBox(car, id)
    local o, e = {}, {}
    pcall(function() car:GetActorBounds(onlyCol, o, e, false) end)
    local ox, oy, oz = vecXYZ(o.Origin or o)
    local ex, ey, ez = vecXYZ(e.BoxExtent or e)
    local measured = ox ~= nil and ex ~= nil and ex > 1
    if not measured then -- габариты не прочитались: каркас стандартного размера вокруг машины
        local okL, l = pcall(function() return car:K2_GetActorLocation() end)
        if not okL then return nil end
        ox, oy, oz = vecXYZ(l)
        if not ox then return nil end
        ez = 75
        if not boxWarned then boxWarned = true; flog("габариты не читаются, каркас стандартного размера") end
    end

    local fx, fy = 1, 0
    local okF, fw = pcall(function() return car:GetActorForwardVector() end)
    if okF then
        local x, y = vecXYZ(fw)
        if x then
            local n = math.sqrt(x * x + y * y)
            if n > 0.05 then fx, fy = x / n, y / n end
        end
    end

    local c, s = math.abs(fx), math.abs(fy)
    local det = c * c - s * s
    local d = dims[id] or { a = 230, b = 95 }
    if measured and math.abs(det) > 0.3 then
        local a = (ex * c - ey * s) / det
        local b = (ey * c - ex * s) / det
        if a > 40 and b > 20 and a < 2000 and b < 1000 then
            d = { a = a, b = b }
            dims[id] = d
        end
    end
    local a, b = d.a, d.b
    if swapAxes then a, b = b, a end
    return { cx = ox, cy = oy, cz = oz, a = a, b = b, h = ez, fx = fx, fy = fy }
end

local function boxCorners(bx, off, hl, hw, z0, z1)
    local rx, ry = -bx.fy, bx.fx
    local mx, my = bx.cx + bx.fx * off, bx.cy + bx.fy * off
    local pts = {}
    for _, sl in ipairs({ -1, 1 }) do
        for _, sw in ipairs({ -1, 1 }) do
            for _, z in ipairs({ z0, z1 }) do
                pts[#pts + 1] = {
                    mx + bx.fx * hl * sl + rx * hw * sw,
                    my + bx.fy * hl * sl + ry * hw * sw,
                    z,
                }
            end
        end
    end
    return pts
end

local EDGES = {
    { 1, 2 }, { 3, 4 }, { 5, 6 }, { 7, 8 },
    { 1, 3 }, { 2, 4 }, { 5, 7 }, { 6, 8 },
    { 1, 5 }, { 2, 6 }, { 3, 7 }, { 4, 8 },
}

---------------------------------------------------------------------------
-- камера и экранная точка
---------------------------------------------------------------------------
local function cameraCtx()
    local pc = UEHelpers.GetPlayerController()
    local cam = pc.PlayerCameraManager
    local c, r = cam:GetCameraLocation(), cam:GetCameraRotation()
    local fov = math.rad(cam:GetFOVAngle())
    local lib = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
    local size, scale = lib:GetViewportSize(pc), lib:GetViewportScale(pc)
    local W, H = size.X / scale, size.Y / scale
    local focal = (W / 2) / math.tan(fov / 2)
    local yaw, pitch = math.rad(r.Yaw), math.rad(r.Pitch)
    local cy, sy, cp, sp = math.cos(yaw), math.sin(yaw), math.cos(pitch), math.sin(pitch)
    local function toCam(x, y, z)
        local dx, dy, dz = x - c.X, y - c.Y, z - c.Z
        local fwd = dx * cp * cy + dy * cp * sy + dz * sp
        local right = -dx * sy + dy * cy
        local up = -dx * sp * cy - dy * sp * sy + dz * cp
        return right, up, fwd
    end
    return { c = c, W = W, H = H, focal = focal, toCam = toCam }
end

-- Точка на экране для мировой точки. Вне экрана (в т.ч. за спиной) — на краю экрана в НАСТОЯЩЕМ направлении
-- (раньше X и Y обрезались по отдельности, и полоска уходила в угол, не указывая на машину).
local function screenPoint(ctx, right, up, fwd)
    local W, H, m = ctx.W, ctx.H, 24
    local dx, dy
    if fwd > 1 then
        local k = ctx.focal / fwd
        local x, y = W / 2 + right * k, H / 2 - up * k
        if x >= m and x <= W - m and y >= m and y <= H - m then return x, y end
        dx, dy = x - W / 2, y - H / 2
    else
        dx, dy = right, -up
        if math.abs(dx) < 1 and math.abs(dy) < 1 then dx, dy = 0, 1 end
    end
    local hw, hh = W / 2 - m, H / 2 - m
    local t = math.min(hw / math.max(math.abs(dx), 1e-6), hh / math.max(math.abs(dy), 1e-6))
    return W / 2 + dx * t, H / 2 + dy * t
end

local function setTracerColor(isLast)
    if tracerIsLast == isLast then return end
    tracerIsLast = isLast
    pcall(function() ui.lines[TRACER].b:SetBrushColor(isLast and COLOR_LAST or COLOR_LINE) end)
    pcall(function() ui.dot.b:SetBrushColor(isLast and COLOR_LAST or COLOR_DOT) end)
end

local function pointTo(ctx, x, y, z, isLast)
    local right, up, fwd = ctx.toCam(x, y, z)
    local sx, sy = screenPoint(ctx, right, up, fwd)
    setTracerColor(isLast)
    setLine(TRACER, ctx.W / 2, ctx.H - 10, sx, sy, THICK_LINE)
    setDot(sx, sy)
end

---------------------------------------------------------------------------
-- номера над всеми машинами (отдельно от поиска)
---------------------------------------------------------------------------
local showNums, tags = false, nil
local nums = { list = {}, tick = 0 }

local function makeTags()
    local w = newObj("UserWidget", UEHelpers.GetGameViewportClient().GameInstance)
    w.WidgetTree = newObj("WidgetTree", w)
    local canvas = newObj("CanvasPanel", w.WidgetTree)
    w.WidgetTree.RootWidget = canvas
    w:AddToViewport(99)
    return { w = w, canvas = canvas, list = {} }
end

local function newTag()
    local t = newObj("TextBlock", tags.w.WidgetTree)
    pcall(function() t.Font.Size = 14 end)
    t:SetShadowOffset({ X = 1, Y = 1 })
    t:SetShadowColorAndOpacity({ R = 0, G = 0, B = 0, A = 1 })
    local slot = tags.canvas:AddChildToCanvas(t)
    slot:SetAutoSize(true)
    slot:SetAlignment({ X = 0.5, Y = 1 })
    t:SetVisibility(1)
    return { b = t, slot = slot, vis = false }
end

-- список машин и тексты обновляем раз в ~1 с, позиции каждый кадр
local function refreshNums()
    local mine
    pcall(function() mine = UEHelpers.GetPlayerController().Pawn.Vehicle:GetAddress() end)
    nums.list = {}
    for _, v in ipairs(allVehicles()) do
        local num, reg = plateOf(v)
        if num and num ~= "" and v:GetAddress() ~= mine then
            nums.list[#nums.list + 1] = { car = v, text = num .. " " .. (reg or "") }
        end
    end
end

local function drawNums()
    if not showNums then
        if tags and valid(tags.w) then tags.w:SetVisibility(1) end
        return
    end
    if not tags or not valid(tags.w) then tags = makeTags(); nums.tick = 0 end
    if nums.tick % 30 == 0 then refreshNums() end
    nums.tick = nums.tick + 1
    local ctx, used = cameraCtx(), 0
    for _, e in ipairs(nums.list) do
        if valid(e.car) and prop(e.car, "bHidden") ~= true then
            local ok, x, y, z = pcall(function() return vecXYZ(e.car:K2_GetActorLocation()) end)
            if ok and x and math.abs(x) + math.abs(y) + math.abs(z) >= 1 and z > -20000 then
                local right, up, fwd = ctx.toCam(x, y, z + 130)
                if fwd > NEAR then
                    local sx, sy = ctx.W / 2 + right * ctx.focal / fwd, ctx.H / 2 - up * ctx.focal / fwd
                    if sx >= 0 and sx <= ctx.W and sy >= 0 and sy <= ctx.H then
                        used = used + 1
                        local T = tags.list[used]
                        if not T then T = newTag(); tags.list[used] = T end
                        if T.text ~= e.text then T.b:SetText(FText(e.text)); T.text = e.text end
                        T.slot:SetPosition({ X = sx, Y = sy })
                        if not T.vis then T.b:SetVisibility(3); T.vis = true end
                    end
                end
            end
        end
    end
    for i = used + 1, #tags.list do
        local T = tags.list[i]
        if T.vis then T.b:SetVisibility(1); T.vis = false end
    end
    tags.w:SetVisibility(3)
end

---------------------------------------------------------------------------
-- отрисовка
---------------------------------------------------------------------------
local function draw()
    xr.tick = xr.tick + 1
    if not target then return hide() end
    local car = findCar(target)

    -- машина «есть», но позиция мусорная (актор в пуле / не прогружена) — считаем, что её нет
    local px, py, pz, junk
    if car then
        local okL, l = pcall(function() return car:K2_GetActorLocation() end)
        if okL then px, py, pz = vecXYZ(l) end
        if not px or (math.abs(px) + math.abs(py) + math.abs(pz) < 1) or pz < -20000 then junk = true end
    end

    if not car or junk then
        if xr.carAddr then xrayRestore() end
        local ls = lastSeen[target]
        if ls then
            local ctx = cameraCtx()
            if not ui or not valid(ui.w) then ui = makeUI() end
            frameNo = frameNo + 1
            pointTo(ctx, ls.x, ls.y, ls.z, true)
            hideUnused()
            ui.w:SetVisibility(3)
            state(string.format("машина %s %s — оранжевая полоска на последнюю известную позицию (%d с назад)",
                tostring(target), car and "в пуле (позиция недействительна)" or "не прогружена", os.time() - ls.t))
            return
        end
        state(plateReady and ("машины с номером " .. target .. " рядом нет") or "номера читать нечем, см. начало лога")
        if dumpedFor ~= target and #allVehicles() > 0 then dumpedFor = target; log(carsInfo()); dump() end
        return hide()
    end

    -- настоящая машина-призрак
    if carMode == "real" then
        local addr = car:GetAddress()
        if xr.tick >= xr.retryAt and (xr.carAddr ~= addr or (xr.tick % 30 == 0 and not xrayStillApplied())) then
            xrayApply(car)
        end
    elseif xr.carAddr then
        xrayRestore()
    end

    local ctx = cameraCtx()
    local toCam, W, H, focal = ctx.toCam, ctx.W, ctx.H, ctx.focal

    if not ui or not valid(ui.w) then ui = makeUI() end
    frameNo = frameNo + 1

    local bx = getBox(car, target)
    local drawn = 0

    if carMode == "box" and bx then
        local zBot = bx.cz - bx.h
        local zBody = zBot + bx.h * 1.1
        local zTop = bx.cz + bx.h
        local boxes = {
            boxCorners(bx, 0, bx.a, bx.b, zBot, zBody),
            boxCorners(bx, -0.1 * bx.a, 0.5 * bx.a, 0.88 * bx.b, zBody, zTop),
        }
        for _, pts in ipairs(boxes) do
            for _, e in ipairs(EDGES) do
                local p, q = pts[e[1]], pts[e[2]]
                local r1, u1, f1 = toCam(p[1], p[2], p[3])
                local r2, u2, f2 = toCam(q[1], q[2], q[3])
                if not (f1 <= NEAR and f2 <= NEAR) then
                    if f1 <= NEAR then
                        local t = (NEAR - f1) / (f2 - f1)
                        r1, u1, f1 = r1 + (r2 - r1) * t, u1 + (u2 - u1) * t, NEAR
                    elseif f2 <= NEAR then
                        local t = (NEAR - f2) / (f1 - f2)
                        r2, u2, f2 = r2 + (r1 - r2) * t, u2 + (u1 - u2) * t, NEAR
                    end
                    local k1, k2 = focal / f1, focal / f2
                    drawn = drawn + 1
                    setLine(drawn, W / 2 + r1 * k1, H / 2 - u1 * k1, W / 2 + r2 * k2, H / 2 - u2 * k2, THICK_BOX)
                end
            end
        end
    end

    -- мягкая полоска + точка. В режиме box полоска показывается и как указатель, если каркас не виден
    local lx, ly, lz = px, py, pz
    if bx then lx, ly, lz = bx.cx, bx.cy, bx.cz end
    if showLine or (carMode == "box" and drawn == 0) then
        pointTo(ctx, lx, ly, lz, false)
    end
    lastSeen[target] = { x = lx, y = ly, z = lz, t = os.time() }
    if xr.tick % 100 == 0 then
        local dist = math.sqrt((lx - ctx.c.X) ^ 2 + (ly - ctx.c.Y) ^ 2 + (lz - ctx.c.Z) ^ 2) / 100
        flog(string.format("поз id=%s: (%.0f, %.0f, %.0f) до камеры %.0f м, hidden=%s", tostring(target), lx, ly, lz, dist, tostring(prop(car, "bHidden"))))
    end

    hideUnused()
    ui.w:SetVisibility(3)
    state(string.format("номер %s: найдено %d, показана ближайшая net=%s, car=%s, line=%s", tostring(target), foundCount, tostring(netId(car)), carMode, tostring(showLine)))
end

---------------------------------------------------------------------------
-- команды
---------------------------------------------------------------------------
local function command(arg)
    flog("получена команда: '" .. tostring(arg) .. "'")
    local a1, a2 = tostring(arg):match("^(%S+)%s*(%S*)")
    a1 = a1 or ""
    a2 = a2 or ""
    if a1 == "status" or a1 == "cars" then log(carsInfo()); return end
    if a1 == "dump" then return dump() end
    if a1 == "off" then target = nil; lastSeen = {}; pickAddr, dumpedFor = nil, nil; xrayRestore(); log("выключено"); return end
    if a1 == "nums" then
        if a2 == "on" or a2 == "off" then showNums = (a2 == "on"); nums.tick = 0; log("номера над машинами: " .. a2)
        else log("использование: tcar nums on|off") end
        return
    end
    if a1 == "far" then
        if a2 == "on" then setFar(true) elseif a2 == "off" then setFar(false)
        else log("использование: tcar far on|off") end
        return
    end
    if a1 == "car" then
        if a2 == "real" or a2 == "box" or a2 == "off" then
            carMode = a2; lastState = ""; log("car: " .. carMode)
        else log("использование: tcar car real|box|off") end
        return
    end
    if a1 == "line" then
        if a2 == "on" or a2 == "off" then showLine = (a2 == "on"); lastState = ""; log("line: " .. a2)
        else log("использование: tcar line on|off") end
        return
    end
    if a1 == "occ" then
        if a2 == "off" then setOcclusion(true)
        elseif a2 == "on" then setOcclusion(false)
        else log("использование: tcar occ off|on  (off = отключить occlusion culling)") end
        return
    end
    if a1 == "swap" then swapAxes = not swapAxes; log("swap осей каркаса: " .. tostring(swapAxes)); return end
    if a1 == "col" then
        onlyCol = not onlyCol; dims = {}
        log("габариты только по коллизии: " .. tostring(onlyCol))
        return
    end
    local plate = a1 == "plate" and normPlate(a2) or ""
    if plate ~= "" then target = plate; lastSeen = {}; lastState = ""; pickAddr, dumpedFor = nil, nil; log("ищу машину с номером " .. plate)
    else log("использование: tcar plate <номер> | off | car real|box|off | line on|off | occ off|on | swap | col | dump | cars") end
end

local busy = false
LoopAsync(30, function()
    if busy then return false end
    busy = true
    ExecuteInGameThread(function()
        local ok, err = pcall(function()
            local f = io.open(CHAT, "r")
            if f then
                local text = f:read("*a"); f:close(); os.remove(CHAT)
                for line in text:gmatch("[^\r\n]+") do
                    command(line:match("^/%a+%s+(.+)$") or "")
                end
            end
            local okN, errN = pcall(drawNums)
            if not okN then flog("ошибка номеров: " .. tostring(errN)) end
            draw()
        end)
        if not ok then state("ошибка: " .. tostring(err)); flog("ошибка: " .. tostring(err)) end
        busy = false
    end)
    return false
end)

os.remove(LOG)
log("загружен v12 (призрак машины + полоска, поиск по номеру) (лог: " .. LOG .. "): /tcar plate <номер> | off | car real|box|off | line on|off | occ off|on | far on|off | swap | col | dump | cars")
