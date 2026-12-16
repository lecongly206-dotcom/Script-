-- Luau, Roblox executor-side. REMOTE SPY PRO v3 (nang cap tu Remote Spy DEEP). Chua chay thu trong game / chua kiem tra cu phap bang Luau.
-- Giu nguyen: hook __namecall + hookfunction, code chay lai duoc cho moi call, tab Scan, tab Deep, export file.
-- Moi trong v3:
--   * Spy: o tim kiem (ten remote + noi dung arg), loc Event/Function/Incoming, gop call lap lai (xN), delta thoi gian giua 2 call,
--     view "Calls" (theo thoi gian) va view "Remotes" (gom theo remote: so call, call/giay, phan tich tung arg).
--   * Phan tich arg: arg nao HANG SO (token), arg nao thay doi, arg tang dan (dem/timestamp), enum-like, dai gia tri.
--   * Incoming: ghi ca OnClientEvent (server -> client).  Stack trace tuy chon. Auto-mute remote spam (vd Clock, Analytics).
--   * Run again (ban lai call dang chon), o code sua duoc + nut Run code, Export summary (bao cao gon: thong ke + timeline).
--   * Mute list luu ra file, tu nap lai lan sau.
-- Hook KHONG doi / chan / tri hoan call cua game: chi xep hang (remote, method, args) roi cho call di tiep nhu cu.
-- Can hookmetamethod + getnamecallmethod. Tuy chon: newcclosure, checkcaller, setclipboard, hookfunction, getcallingscript, writefile, loadstring.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")

local env = (getgenv and getgenv()) or _G
if env.RemoteSpyDeep and env.RemoteSpyDeep.stop then pcall(env.RemoteSpyDeep.stop) end

local player = Players.LocalPlayer
local alive = true
local conns = {}
local function track(c) conns[#conns + 1] = c return c end

local cfg = {
	menu_key = Enum.KeyCode.RightControl,   -- RightShift hay bi game dung cho shift-lock
	folder = "khánh script",                -- tao trong thu muc workspace cua executor
	folder_fallback = "khanh script",       -- dung neu executor khong tao duoc thu muc co dau
	settings_file = "RemoteSpyPro_settings.json",
	max_log = 6000,           -- so call giu trong bo nho
	view_rows = 150,          -- so dong hien thi toi da trong list
	max_queue = 3000,         -- call xep hang giua 2 frame
	per_frame = 20,           -- so call xu ly moi frame
	passive = false,          -- true = KHONG cai hook nao (tab Scan/Deep van chay)
	dedupe_window = 0.03,     -- namecall hook va function hook co the cung thay 1 call: ban sao bi bo
	noisy_rate = 6,           -- calls/giay (trung binh 5s) de Auto-mute
}

local flags = {
	paused = false, show_exec = false, capture_returns = false, autoscroll = true, autosave = false, deep_hook = false,
	collapse = true, stack = false, automute = false, incoming = false,
	view = "calls", f_event = true, f_func = true, f_in = true,
}

-- ===================== pure helpers: values -> runnable code =====================
local KEYWORDS = {}
for _, k in ipairs({ "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "if", "in", "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while", "continue" }) do KEYWORDS[k] = true end

local function is_ident(s)
	return type(s) == "string" and s:match("^[%a_][%w_]*$") ~= nil and not KEYWORDS[s]
end

local function quote(s) return string.format("%q", s) end

local function path_of(inst)
	if inst == nil then return "nil" end
	local chain, cur = {}, inst
	while cur and cur ~= game do
		table.insert(chain, 1, cur)
		cur = cur.Parent
	end
	if cur ~= game then return "nil --[[instance not in game: " .. tostring(inst.Name) .. "]]" end
	if #chain == 0 then return "game" end
	local first = chain[1]
	local s, start
	if first.ClassName == "Workspace" then
		s, start = "workspace", 2
	else
		s, start = 'game:GetService("' .. first.ClassName .. '")', 2
	end
	if first.ClassName == "Players" and chain[2] == player then
		s, start = s .. ".LocalPlayer", 3
	end
	for i = start, #chain do
		local n = chain[i].Name
		if is_ident(n) then s = s .. "." .. n else s = s .. "[" .. quote(n) .. "]" end
	end
	return s
end

local function num(n)
	if n ~= n then return "0/0" end
	if n == math.huge then return "math.huge" end
	if n == -math.huge then return "-math.huge" end
	if n % 1 == 0 and math.abs(n) < 1e15 then return string.format("%d", n) end
	return string.format("%.14g", n)
end

local to_code
to_code = function(v, indent, seen, depth)
	local t = typeof(v)
	if t == "string" then return quote(v) end
	if t == "number" then return num(v) end
	if t == "boolean" or t == "nil" then return tostring(v) end
	if t == "Instance" then return path_of(v) end
	if t == "Vector3" then return "Vector3.new(" .. num(v.X) .. ", " .. num(v.Y) .. ", " .. num(v.Z) .. ")" end
	if t == "Vector2" then return "Vector2.new(" .. num(v.X) .. ", " .. num(v.Y) .. ")" end
	if t == "CFrame" then
		local c = { v:GetComponents() }
		for i = 1, #c do c[i] = num(c[i]) end
		return "CFrame.new(" .. table.concat(c, ", ") .. ")"
	end
	if t == "Color3" then return "Color3.new(" .. num(v.R) .. ", " .. num(v.G) .. ", " .. num(v.B) .. ")" end
	if t == "UDim2" then return "UDim2.new(" .. num(v.X.Scale) .. ", " .. num(v.X.Offset) .. ", " .. num(v.Y.Scale) .. ", " .. num(v.Y.Offset) .. ")" end
	if t == "UDim" then return "UDim.new(" .. num(v.Scale) .. ", " .. num(v.Offset) .. ")" end
	if t == "EnumItem" then return tostring(v) end
	if t == "BrickColor" then return "BrickColor.new(" .. quote(v.Name) .. ")" end
	if t == "table" then
		if seen[v] then return "nil --[[cyclic table]]" end
		if depth > 12 then return "nil --[[too deep]]" end
		seen[v] = true
		local pad, pad_in = string.rep("\t", indent), string.rep("\t", indent + 1)
		local lines, n_array = {}, 0
		while v[n_array + 1] ~= nil do n_array = n_array + 1 end
		for i = 1, n_array do lines[#lines + 1] = pad_in .. to_code(v[i], indent + 1, seen, depth + 1) end
		for k, val in pairs(v) do
			local is_arr = type(k) == "number" and k >= 1 and k <= n_array and k % 1 == 0
			if not is_arr then
				local ks
				if is_ident(k) then ks = k elseif type(k) == "string" then ks = "[" .. quote(k) .. "]" else ks = "[" .. to_code(k, indent + 1, seen, depth + 1) .. "]" end
				lines[#lines + 1] = pad_in .. ks .. " = " .. to_code(val, indent + 1, seen, depth + 1)
			end
		end
		seen[v] = nil
		if #lines == 0 then return "{}" end
		return "{\n" .. table.concat(lines, ",\n") .. "\n" .. pad .. "}"
	end
	return "nil --[[" .. t .. "]]"
end

local function flat(s) return (s:gsub("%s*\n%s*", " ")) end
-- chu ky gon cua args (de tim kiem, gop call lap lai, timeline)
local function sig_of(args)
	local parts = {}
	for i = 1, math.min(args.n, 8) do
		local ok, s
		if typeof(args[i]) == "table" then ok, s = pcall(function() return "{" .. #args[i] .. " items}" end) else ok, s = pcall(to_code, args[i], 0, {}, 0) end
		s = ok and flat(s) or "?"
		if #s > 80 then s = s:sub(1, 77) .. "..." end
		parts[i] = s
	end
	if args.n > 8 then parts[#parts + 1] = "..." end
	return table.concat(parts, ", ")
end

local function build_code(e)
	local out = {}
	local kind = e.remote.ClassName
	local who = e.incoming and "server -> client" or (e.ours and "called by executor" or "called by game")
	out[#out + 1] = string.format("-- %s | %s | +%.2fs | %s%s", kind, e.method, e.t, who, ((e.count or 1) > 1) and (" | x" .. e.count) or "")
	if e.dt then out[#out + 1] = string.format("-- %.3fs after the previous call", e.dt) end
	if e.script then
		local ok, p = pcall(path_of, e.script)
		out[#out + 1] = "-- fired from script: " .. (ok and p or tostring(e.script))
	end
	if e.stack then out[#out + 1] = "-- stack:\n--   " .. (e.stack:gsub("\n", "\n--   ")) end
	local n = e.args.n
	if n > 0 then
		out[#out + 1] = "local args = {"
		local items = {}
		for i = 1, n do items[i] = "\t[" .. i .. "] = " .. to_code(e.args[i], 1, {}, 0) end
		out[#out + 1] = table.concat(items, ",\n")
		out[#out + 1] = "}"
	end
	if e.incoming then
		out[#out + 1] = "-- to react to it: " .. path_of(e.remote) .. ".OnClientEvent:Connect(function(...) end)"
	else
		out[#out + 1] = path_of(e.remote) .. ":" .. e.method .. "(" .. (n > 0 and ("table.unpack(args, 1, " .. n .. ")") or "") .. ")"
	end
	if e.ret then
		local rs = {}
		for i = 1, e.ret.n do rs[i] = to_code(e.ret[i], 0, {}, 0) end
		out[#out + 1] = "\n-- server returned: " .. (e.ret.n > 0 and table.concat(rs, ", ") or "(nothing)")
	elseif e.method:lower() == "invokeserver" and flags.capture_returns then
		out[#out + 1] = "\n-- server returned: (waiting / not captured)"
	end
	return table.concat(out, "\n")
end

local function block_of(e)
	return "do\n" .. build_code(e) .. "\nend"
end

local function safe_name(s)
	return (tostring(s):gsub("[^%w_%-]", "_"))
end

-- ===================== file export =====================
local folder_ready, active_folder = {}, nil

local function try_write(folder, name, text, append)
	if makefolder and isfolder and not folder_ready[folder] then
		if not isfolder(folder) then makefolder(folder) end
		folder_ready[folder] = true
	end
	local path = folder .. "/" .. name
	if append and appendfile then appendfile(path, text) else writefile(path, text) end
	return path
end

local function write_file(name, text, append)
	if not writefile then return nil, "this executor has no writefile" end
	local order = active_folder and { active_folder } or { cfg.folder, cfg.folder_fallback }
	local last_err = "unknown error"
	for _, folder in ipairs(order) do
		local ok, res = pcall(try_write, folder, name, text, append)
		if ok then active_folder = folder return res end
		last_err = tostring(res)
	end
	return nil, last_err
end

local function read_file(name)
	if not (readfile and isfile) then return nil end
	for _, folder in ipairs({ active_folder or cfg.folder, cfg.folder_fallback }) do
		local path = folder .. "/" .. name
		local ok, res = pcall(function() if isfile(path) then return readfile(path) end end)
		if ok and res then return res end
	end
end

-- mute list + vai tuy chon duoc luu giua cac lan chay
local ignored, automuted = {}, {}
local function save_settings()
	local list = {}
	for n in pairs(ignored) do list[#list + 1] = n end
	table.sort(list)
	pcall(write_file, cfg.settings_file, HttpService:JSONEncode({ ignored = list, collapse = flags.collapse, stack = flags.stack, automute = flags.automute }), false)
end
do
	local raw = read_file(cfg.settings_file)
	if raw then
		local ok, d = pcall(function() return HttpService:JSONDecode(raw) end)
		if ok and type(d) == "table" then
			for _, n in ipairs(d.ignored or {}) do if type(n) == "string" then ignored[n] = true end end
			if type(d.collapse) == "boolean" then flags.collapse = d.collapse end
			if type(d.stack) == "boolean" then flags.stack = d.stack end
			if type(d.automute) == "boolean" then flags.automute = d.automute end
		end
	end
end

-- ===================== UI (built first) =====================
local C = {
	bg = Color3.fromRGB(15, 15, 22), panel = Color3.fromRGB(26, 26, 38), off = Color3.fromRGB(58, 58, 76),
	accent = Color3.fromRGB(124, 92, 255), accent2 = Color3.fromRGB(64, 170, 255), orange = Color3.fromRGB(255, 170, 70),
	red = Color3.fromRGB(200, 70, 90), green = Color3.fromRGB(120, 230, 160), text = Color3.fromRGB(235, 235, 245), dim = Color3.fromRGB(150, 150, 172),
}

local function new(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end
local function corner(o, r) return new("UICorner", { CornerRadius = UDim.new(0, r) }, o) end

local gui = Instance.new("ScreenGui")
gui.Name = "RSP_" .. tostring(math.random(100000, 999999))
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
local parent_name = "none"
do
	local function try_parent(name, getter)
		if parent_name ~= "none" then return end
		local ok = pcall(function() gui.Parent = getter() end)
		if ok and gui.Parent then parent_name = name end
	end
	if syn and syn.protect_gui then pcall(syn.protect_gui, gui) end
	try_parent("gethui", function() return gethui() end)
	try_parent("CoreGui", function() return game:GetService("CoreGui") end)
	try_parent("PlayerGui", function() return player:WaitForChild("PlayerGui", 5) end)
end
print("[RemoteSpy PRO] UI parent: " .. parent_name)

local W, H = 720, 520
local main = new("Frame", { Size = UDim2.fromOffset(W, H), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), BackgroundColor3 = C.bg, Active = true }, gui)
corner(main, 14)
new("UIStroke", { Color = C.accent, Thickness = 1.5, Transparency = 0.3 }, main)
local scale = new("UIScale", {}, main)
do
	local cam = workspace.CurrentCamera
	if cam then scale.Scale = math.clamp(math.min(cam.ViewportSize.X / (W + 40), cam.ViewportSize.Y / (H + 40)), 0.5, 1) end
end

local top = new("Frame", { Size = UDim2.new(1, 0, 0, 42), BackgroundColor3 = C.panel }, main)
corner(top, 14)
local title = new("TextLabel", { BackgroundTransparency = 1, Text = "REMOTE SPY PRO  •  0 calls", Font = Enum.Font.GothamBold, TextSize = 16, TextColor3 = C.text, TextXAlignment = Enum.TextXAlignment.Left, Position = UDim2.fromOffset(14, 0), Size = UDim2.new(1, -110, 1, 0) }, top)
local btn_min = new("TextButton", { Text = "-", Font = Enum.Font.GothamBold, TextSize = 16, TextColor3 = C.text, BackgroundColor3 = C.off, Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, -72, 0, 7) }, top)
corner(btn_min, 8)
local btn_close = new("TextButton", { Text = "X", Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = C.text, BackgroundColor3 = C.red, Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, -38, 0, 7) }, top)
corner(btn_close, 8)

do
	local dragging, drag_start, start_pos = false, nil, nil
	track(top.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
			dragging, drag_start, start_pos = true, i.Position, main.Position
		end
	end))
	track(UserInputService.InputChanged:Connect(function(i)
		if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
			local d = (i.Position - drag_start) / scale.Scale
			main.Position = UDim2.new(start_pos.X.Scale, start_pos.X.Offset + d.X, start_pos.Y.Scale, start_pos.Y.Offset + d.Y)
		end
	end))
	track(UserInputService.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragging = false end
	end))
end

local body = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, -42), Position = UDim2.fromOffset(0, 42), ClipsDescendants = true }, main)

local tab_bar = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -20, 0, 28), Position = UDim2.fromOffset(10, 6) }, body)
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, tab_bar)
local function make_tab(text, order)
	local b = new("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = C.off, Size = UDim2.fromOffset(90, 28), LayoutOrder = order, AutoButtonColor = false }, tab_bar)
	corner(b, 8)
	return b
end
local tab_spy, tab_scan, tab_deep = make_tab("Spy", 1), make_tab("Scan", 2), make_tab("Deep", 3)
local spy_page = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, -80), Position = UDim2.fromOffset(0, 36) }, body)
local scan_page = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, -80), Position = UDim2.fromOffset(0, 36), Visible = false }, body)
local deep_page = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, -80), Position = UDim2.fromOffset(0, 36), Visible = false }, body)
local function show_tab(which)
	spy_page.Visible = which == "spy"
	scan_page.Visible = which == "scan"
	deep_page.Visible = which == "deep"
	tab_spy.BackgroundColor3 = which == "spy" and C.accent or C.off
	tab_scan.BackgroundColor3 = which == "scan" and C.accent or C.off
	tab_deep.BackgroundColor3 = which == "deep" and C.accent or C.off
end
tab_spy.Activated:Connect(function() show_tab("spy") end)
tab_scan.Activated:Connect(function() show_tab("scan") end)
tab_deep.Activated:Connect(function() show_tab("deep") end)
show_tab("spy")

local status = new("TextLabel", { BackgroundTransparency = 1, Text = "", Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = C.dim, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, Size = UDim2.new(1, -20, 0, 34), Position = UDim2.new(0, 10, 1, -40) }, body)
local function set_status(text, color) status.Text = tostring(text) status.TextColor3 = color or C.dim end
local function paint_toggle(b, on) b.BackgroundColor3 = on and C.accent or C.off end

-- floating toggle (always visible) + hotkey + minimize
local fab = new("TextButton", { Text = "SPY", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = C.accent, Size = UDim2.fromOffset(46, 46), Position = UDim2.new(0, 14, 0.5, 30), ZIndex = 10 }, gui)
corner(fab, 23)
new("UIStroke", { Color = C.accent2, Thickness = 2 }, fab)
fab.Activated:Connect(function() main.Visible = not main.Visible end)
track(UserInputService.InputBegan:Connect(function(input, processed)
	if not processed and input.KeyCode == cfg.menu_key then main.Visible = not main.Visible end
end))
do
	local minimized = false
	btn_min.Activated:Connect(function()
		minimized = not minimized
		body.Visible = not minimized
		main.Size = UDim2.fromOffset(W, minimized and 42 or H)
	end)
end

local function copy_text(text, what)
	if setclipboard then
		local ok = pcall(setclipboard, text)
		set_status(ok and ("Copied " .. what .. ".") or "setclipboard failed.", ok and C.accent2 or C.red)
	else
		set_status("This executor has no setclipboard; select the text in the code box instead.", C.red)
	end
end

-- ===================== SPY TAB: widgets =====================
local UI = { query = "" }
UI.search = new("TextBox", { Size = UDim2.fromOffset(230, 26), Position = UDim2.fromOffset(10, 6), BackgroundColor3 = C.panel, PlaceholderText = "Search remote / args...", PlaceholderColor3 = C.dim, Text = "", ClearTextOnFocus = false, Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = C.text, TextXAlignment = Enum.TextXAlignment.Left, BorderSizePixel = 0 }, spy_page)
corner(UI.search, 8)
new("UIPadding", { PaddingLeft = UDim.new(0, 8) }, UI.search)

local chip_row = new("Frame", { BackgroundTransparency = 1, Size = UDim2.fromOffset(230, 24), Position = UDim2.fromOffset(10, 36) }, spy_page)
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, chip_row)
local refresh_view
local function make_chip(text, key, order)
	local b = new("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = flags[key] and C.accent or C.off, Size = UDim2.fromOffset(70, 24), LayoutOrder = order, AutoButtonColor = false }, chip_row)
	corner(b, 7)
	b.Activated:Connect(function()
		flags[key] = not flags[key]
		paint_toggle(b, flags[key])
		if refresh_view then refresh_view() end
	end)
	return b
end
make_chip("Events", "f_event", 1)
make_chip("Funcs", "f_func", 2)
make_chip("Incoming", "f_in", 3)

UI.list = new("ScrollingFrame", { Size = UDim2.new(0, 230, 1, -166), Position = UDim2.fromOffset(10, 66), BackgroundColor3 = C.panel, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, spy_page)
corner(UI.list, 8)
new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, UI.list)
new("UIPadding", { PaddingTop = UDim.new(0, 4), PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4) }, UI.list)

UI.codeframe = new("ScrollingFrame", { Size = UDim2.new(1, -258, 1, -106), Position = UDim2.fromOffset(248, 6), BackgroundColor3 = C.panel, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, spy_page)
corner(UI.codeframe, 8)
new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 6) }, UI.codeframe)
UI.code = new("TextBox", { BackgroundTransparency = 1, Text = "Click anything in the game. Calls appear on the left; click one to see its code (the box is editable: edit it and press Run code).\nView button: Calls (by time) / Remotes (grouped, with per-argument analysis).", Font = Enum.Font.Code, TextSize = 13, TextColor3 = C.text, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, TextWrapped = true, MultiLine = true, ClearTextOnFocus = false, TextEditable = true, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }, UI.codeframe)

local toolbar = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -20, 0, 94), Position = UDim2.new(0, 10, 1, -98) }, spy_page)
new("UIGridLayout", { CellSize = UDim2.fromOffset(82, 28), CellPadding = UDim2.fromOffset(5, 5), SortOrder = Enum.SortOrder.LayoutOrder }, toolbar)
local function tb(text, order, color)
	local b = new("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = color or C.off, Size = UDim2.fromOffset(82, 28), LayoutOrder = order, AutoButtonColor = true }, toolbar)
	corner(b, 8)
	return b
end
local B = {}
B.pause = tb("Pause", 1)
B.copy = tb("Copy text", 2, C.accent)
B.path = tb("Copy path", 3, C.accent)
B.again = tb("Run again", 4, C.accent2)
B.runcode = tb("Run code", 5, C.accent2)
B.mute = tb("Mute", 6)
B.unmute = tb("Unmute all", 7)
B.clear = tb("Clear", 8, C.red)
B.view = tb("View: Calls", 9, C.accent)
B.collapse = tb("Collapse", 10)
B.exec = tb("Exec calls", 11)
B.ret = tb("Returns", 12)
B.stack = tb("Stack", 13)
B.automute = tb("Auto-mute", 14)
B.incoming = tb("Incoming", 15)
B.scroll = tb("Autoscroll", 16)
B.save = tb("Save call", 17, C.accent2)
B.all = tb("Export all", 18, C.accent2)
B.summary = tb("Summary", 19, C.accent2)
B.auto = tb("Auto-save", 20)
paint_toggle(B.pause, false) paint_toggle(B.collapse, flags.collapse) paint_toggle(B.exec, flags.show_exec) paint_toggle(B.ret, flags.capture_returns)
paint_toggle(B.stack, flags.stack) paint_toggle(B.automute, flags.automute) paint_toggle(B.incoming, flags.incoming) paint_toggle(B.scroll, flags.autoscroll) paint_toggle(B.auto, false)

-- ===================== SPY TAB: data =====================
local log, queue, rstats, rrows = {}, {}, {}, {}
local vis = {}
local selected_e, selected_r = nil, nil
local total, next_id, rcount, last_event_t = 0, 0, 0, nil
local start_clock = os.clock()
local script_paths = {}
local spy_old, hooked, deep_installed = nil, false, false
local last_rec = { remote = nil, method = "", t = 0, args = nil, entry = nil }
local select_entry, rebuild_list, rebuild_remotes

local function flat_key(v)
	local t = typeof(v)
	if t == "table" then return "table(" .. tostring(#v) .. ")" end
	local ok, s = pcall(to_code, v, 0, {}, 0)
	s = ok and flat(s) or "?"
	if #s > 60 then s = s:sub(1, 57) .. "..." end
	return s
end

local function stats_of(remote)
	local s = rstats[remote]
	if not s then
		s = { name = remote.Name, class = remote.ClassName, count = 0, first = nil, last = nil, times = {}, min_dt = math.huge, max_dt = 0, sum_dt = 0, scripts = {}, methods = {}, args = {}, last_entry = nil }
		rstats[remote] = s
		rcount = rcount + 1
	end
	return s
end

local function update_stats(e)
	local s = stats_of(e.remote)
	s.count = s.count + 1
	if s.last then
		local dt = e.t - s.last
		s.sum_dt = s.sum_dt + dt
		if dt < s.min_dt then s.min_dt = dt end
		if dt > s.max_dt then s.max_dt = dt end
	end
	if not s.first then s.first = e.t end
	s.last = e.t
	local tm = s.times
	tm[#tm + 1] = e.t
	if #tm > 40 then table.remove(tm, 1) end
	s.methods[e.method] = (s.methods[e.method] or 0) + 1
	if e.script then
		local p = script_paths[e.script]
		if not p then
			local ok, r = pcall(path_of, e.script)
			p = ok and r or tostring(e.script)
			script_paths[e.script] = p
		end
		s.scripts[p] = (s.scripts[p] or 0) + 1
	end
	for i = 1, math.min(e.args.n, 12) do
		local a = s.args[i]
		if not a then
			a = { types = {}, distinct = {}, nd = 0, over = false, min = nil, max = nil, inc = true, last = nil, seen = 0 }
			s.args[i] = a
		end
		local v = e.args[i]
		local t = typeof(v)
		a.types[t] = (a.types[t] or 0) + 1
		a.seen = a.seen + 1
		if t == "number" and v == v then
			if not a.min or v < a.min then a.min = v end
			if not a.max or v > a.max then a.max = v end
			if type(a.last) == "number" and v <= a.last then a.inc = false end
		end
		a.last = v
		if not a.over then
			local key = flat_key(v)
			if a.distinct[key] == nil then
				if a.nd >= 24 then a.over = true else a.distinct[key] = 0 a.nd = a.nd + 1 end
			end
			if a.distinct[key] ~= nil then a.distinct[key] = a.distinct[key] + 1 end
		end
	end
	s.last_entry = e
end

local function rate_of(s, now)
	local n = 0
	for i = #s.times, 1, -1 do
		if now - s.times[i] <= 5 then n = n + 1 else break end
	end
	return n / 5
end

local function arg_line(i, a)
	local types = {}
	for t, c in pairs(a.types) do types[#types + 1] = t .. (c < a.seen and (" x" .. c) or "") end
	table.sort(types)
	local desc
	if a.nd == 1 and not a.over then
		desc = "CONSTANT " .. tostring(next(a.distinct)) .. "   <- same every call (token / id / fixed flag?)"
	elseif not a.over and a.nd <= 6 then
		local items = {}
		for k, c in pairs(a.distinct) do items[#items + 1] = { k, c } end
		table.sort(items, function(x, y) return x[2] > y[2] end)
		local parts = {}
		for _, it in ipairs(items) do parts[#parts + 1] = it[1] .. " (x" .. it[2] .. ")" end
		desc = "ENUM-LIKE: " .. table.concat(parts, ", ")
	else
		desc = "VARIES (" .. (a.over and "24+" or tostring(a.nd)) .. " distinct values)"
		if a.min then
			desc = desc .. string.format(", range %s..%s", num(a.min), num(a.max))
			if a.inc and a.seen > 2 then desc = desc .. ", strictly increasing (counter / timestamp?)" end
		end
	end
	return string.format("  [%d] %s | %s", i, table.concat(types, "/"), desc)
end

local function analysis_text(remote, s, with_code)
	local L = {}
	local okp, p = pcall(path_of, remote)
	L[#L + 1] = "Remote: " .. (okp and p or s.name)
	local ms = {}
	for m, c in pairs(s.methods) do ms[#ms + 1] = m .. " x" .. c end
	table.sort(ms)
	L[#L + 1] = string.format("Class: %s | %s", s.class, table.concat(ms, ", "))
	local now = os.clock() - start_clock
	L[#L + 1] = string.format("Calls: %d | first +%.2fs | last +%.2fs | rate(5s): %.1f/s", s.count, s.first or 0, s.last or 0, rate_of(s, now))
	if s.count > 1 and s.min_dt < math.huge then
		L[#L + 1] = string.format("Interval: avg %.3fs | min %.3fs | max %.3fs", s.sum_dt / (s.count - 1), s.min_dt, s.max_dt)
	end
	local cl = {}
	for sp, c in pairs(s.scripts) do cl[#cl + 1] = { sp, c } end
	table.sort(cl, function(a, b) return a[2] > b[2] end)
	for i = 1, math.min(#cl, 4) do L[#L + 1] = string.format("Caller: %s (x%d)", cl[i][1], cl[i][2]) end
	local maxn = 0
	for i in pairs(s.args) do if i > maxn then maxn = i end end
	if maxn == 0 then
		L[#L + 1] = "Args: none"
	else
		L[#L + 1] = "Args (heuristic, from the calls seen so far):"
		for i = 1, maxn do if s.args[i] then L[#L + 1] = arg_line(i, s.args[i]) end end
	end
	if with_code and s.last_entry then L[#L + 1] = "\n-- last call:\n" .. build_code(s.last_entry) end
	return table.concat(L, "\n")
end

local function build_summary()
	local L = { string.format("-- Remote Spy PRO summary | PlaceId %d | %s | %d raw calls | %d remotes", game.PlaceId, os.date("%Y-%m-%d %H:%M:%S"), total, rcount) }
	local list = {}
	for r, s in pairs(rstats) do list[#list + 1] = { r = r, s = s } end
	table.sort(list, function(a, b) return a.s.count > b.s.count end)
	L[#L + 1] = "\n== REMOTES (most calls first) =="
	for _, it in ipairs(list) do
		local tag = (ignored[it.s.name] or automuted[it.s.name]) and "  [muted]" or ""
		L[#L + 1] = "\n" .. analysis_text(it.r, it.s, false) .. tag
	end
	L[#L + 1] = "\n== TIMELINE (last 100 shown calls: time | delta | remote(args)) =="
	local picked = {}
	for i = #log, 1, -1 do
		local e = log[i]
		if not ignored[e.rname] and not automuted[e.rname] then
			picked[#picked + 1] = e
			if #picked >= 100 then break end
		end
	end
	for i = #picked, 1, -1 do
		local e = picked[i]
		L[#L + 1] = string.format("%8.2f  +%.2f  %s%s%s(%s)", e.t, e.dt or 0, e.incoming and "<- " or "", e.rname, ((e.count or 1) > 1) and (" x" .. e.count) or "", e.sig)
	end
	return table.concat(L, "\n")
end

-- ===================== SPY TAB: list =====================
local function row_text(e)
	local tag = e.incoming and "<- " or (e.remote.ClassName == "RemoteFunction" and "[F] " or "[E] ")
	return tag .. e.rname .. (((e.count or 1) > 1) and (" x" .. e.count) or "")
end

local function entry_matches(e)
	if e.incoming then
		if not flags.f_in then return false end
	elseif e.remote.ClassName == "RemoteFunction" then
		if not flags.f_func then return false end
	elseif not flags.f_event then
		return false
	end
	if ignored[e.rname] or automuted[e.rname] then return false end
	if UI.query ~= "" then
		if not e.hay then e.hay = string.lower(e.rname .. " " .. e.sig) end
		if not e.hay:find(UI.query, 1, true) then return false end
	end
	return true
end

local function clear_list()
	for _, e in ipairs(vis) do e.row = nil end
	vis, rrows = {}, {}
	for _, c in ipairs(UI.list:GetChildren()) do
		if c:IsA("TextButton") then c:Destroy() end
	end
end

local function make_row(e)
	local is_func = e.remote.ClassName == "RemoteFunction"
	local col = e.ours and C.dim or (e.incoming and C.green or (is_func and C.orange or C.accent2))
	local row = new("TextButton", { Text = row_text(e), Font = Enum.Font.Code, TextSize = 12, TextColor3 = col, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, BackgroundColor3 = (e == selected_e) and C.accent or C.bg, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = e.id, AutoButtonColor = true }, UI.list)
	corner(row, 6)
	new("UIPadding", { PaddingLeft = UDim.new(0, 6) }, row)
	e.row = row
	row.Activated:Connect(function() select_entry(e) end)
end

local function add_visible(e)
	make_row(e)
	vis[#vis + 1] = e
	while #vis > cfg.view_rows do
		local old = table.remove(vis, 1)
		if old.row then old.row:Destroy() old.row = nil end
	end
	if flags.autoscroll then UI.list.CanvasPosition = Vector2.new(0, 1e6) end
end

select_entry = function(e)
	selected_e, selected_r = e, nil
	for _, x in ipairs(vis) do
		if x.row then x.row.BackgroundColor3 = (x == e) and C.accent or C.bg end
	end
	UI.code.Text = build_code(e)
	UI.codeframe.CanvasPosition = Vector2.new(0, 0)
end

rebuild_list = function()
	clear_list()
	local picked = {}
	for i = #log, 1, -1 do
		local e = log[i]
		if entry_matches(e) then
			picked[#picked + 1] = e
			if #picked >= cfg.view_rows then break end
		end
	end
	for i = #picked, 1, -1 do add_visible(picked[i]) end
end

rebuild_remotes = function(full)
	if full then clear_list() end
	local now = os.clock() - start_clock
	local q = UI.query
	local items = {}
	for r, s in pairs(rstats) do items[#items + 1] = { r = r, s = s } end
	table.sort(items, function(a, b) return a.s.count > b.s.count end)
	for i, it in ipairs(items) do
		local s = it.s
		local is_func = s.class == "RemoteFunction"
		local show = (is_func and flags.f_func or (not is_func and flags.f_event)) and not ignored[s.name] and (q == "" or string.lower(s.name):find(q, 1, true) ~= nil)
		local row = rrows[it.r]
		if show and not row then
			row = new("TextButton", { Text = "", Font = Enum.Font.Code, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, BackgroundColor3 = C.bg, Size = UDim2.new(1, 0, 0, 24), AutoButtonColor = true }, UI.list)
			corner(row, 6)
			new("UIPadding", { PaddingLeft = UDim.new(0, 6) }, row)
			rrows[it.r] = row
			row.Activated:Connect(function()
				selected_r, selected_e = it.r, nil
				UI.code.Text = analysis_text(it.r, it.s, true)
				UI.codeframe.CanvasPosition = Vector2.new(0, 0)
			end)
		end
		if row then
			row.Visible = show
			row.LayoutOrder = i
			row.Text = string.format("%s%s  x%d  %.1f/s", is_func and "[F] " or "[E] ", s.name, s.count, rate_of(s, now))
			row.TextColor3 = automuted[s.name] and C.dim or (is_func and C.orange or C.accent2)
			row.BackgroundColor3 = (it.r == selected_r) and C.accent or C.bg
		end
	end
end

refresh_view = function()
	if flags.view == "calls" then rebuild_list() else rebuild_remotes(true) end
end
track(UI.search:GetPropertyChangedSignal("Text"):Connect(function()
	UI.query = string.lower(UI.search.Text)
	refresh_view()
end))

-- ===================== SPY TAB: capture =====================
local function ingest(e)
	e.t = e.t - start_clock
	local okn, nm = pcall(function() return e.remote.Name end)
	e.rname = okn and nm or "?"
	e.sig = sig_of(e.args)
	e.key = e.rname .. "|" .. e.method .. "|" .. e.sig
	e.dt = last_event_t and (e.t - last_event_t) or nil
	last_event_t = e.t
	next_id = next_id + 1
	e.id = next_id
	total = total + 1
	pcall(update_stats, e)
	if flags.automute and not ignored[e.rname] and not automuted[e.rname] then
		local s = rstats[e.remote]
		if s and #s.times >= 12 and rate_of(s, e.t) >= cfg.noisy_rate then
			automuted[e.rname] = true
			set_status("Auto-muted noisy remote: " .. e.rname .. " (still counted in Remotes view / Summary)", C.orange)
			refresh_view()
		end
	end
	if ignored[e.rname] or automuted[e.rname] then return end
	local prev = log[#log]
	if flags.collapse and prev and prev.key == e.key and prev.remote == e.remote and prev.incoming == e.incoming then
		prev.count = (prev.count or 1) + 1
		if prev.row then prev.row.Text = row_text(prev) end
		prev.dirty = true
		return
	end
	e.count = 1
	log[#log + 1] = e
	if #log > cfg.max_log + 500 then
		local keep = {}
		table.move(log, 501, #log, 1, keep)
		log = keep
	end
	if flags.view == "calls" and entry_matches(e) then add_visible(e) end
end

local function enqueue_call(self, method, ...)
	local cn = self.ClassName
	if cn ~= "RemoteEvent" and cn ~= "RemoteFunction" and cn ~= "UnreliableRemoteEvent" then return nil end
	local ours = checkcaller and checkcaller() or false
	if not ((flags.show_exec or not ours) and #queue < cfg.max_queue) then return nil end
	local now = os.clock()
	local packed = table.pack(...)
	-- with both hooks active the same call is seen twice: drop the copy
	if flags.deep_hook and last_rec.remote == self and string.lower(last_rec.method) == string.lower(method)
		and now - last_rec.t < cfg.dedupe_window and last_rec.args.n == packed.n then
		local same = true
		for i = 1, packed.n do
			if last_rec.args[i] ~= packed[i] then same = false break end
		end
		if same then return last_rec.entry end
	end
	local entry = { t = now, remote = self, method = method, args = packed, ours = ours }
	if getcallingscript then
		local ok, cs = pcall(getcallingscript)
		if ok and typeof(cs) == "Instance" then entry.script = cs end
	end
	if flags.stack then
		local ok, tb_text = pcall(debug.traceback, "", 3)
		if ok and type(tb_text) == "string" then entry.stack = tb_text:sub(1, 700) end
	end
	queue[#queue + 1] = entry
	last_rec = { remote = self, method = method, t = now, args = packed, entry = entry }
	return entry
end

local function is_invoke(method) return method == "InvokeServer" or method == "invokeServer" end

local function install_hook()
	if hooked then return true end
	if cfg.passive then return false end
	if not (hookmetamethod and getnamecallmethod) then return false end
	local fn = function(self, ...)
		local method = getnamecallmethod()
		if alive and not flags.paused and typeof(self) == "Instance"
			and (method == "FireServer" or method == "fireServer" or method == "InvokeServer" or method == "invokeServer") then
			local entry = enqueue_call(self, method, ...)
			if entry and flags.capture_returns and is_invoke(method) and not entry.ret then
				local r = table.pack(spy_old(self, ...)) -- same call, same args; results are handed back unchanged
				entry.ret = r
				entry.dirty = true
				return table.unpack(r, 1, r.n)
			end
		end
		return spy_old(self, ...)
	end
	spy_old = hookmetamethod(game, "__namecall", newcclosure and newcclosure(fn) or fn)
	hooked = true
	return true
end

-- function-level hook: also sees calls written as remote.FireServer(remote, ...) or through a cached reference
local function install_deep_hook()
	if deep_installed then return true end
	if cfg.passive or not hookfunction then return false end
	local count = 0
	local function hook_method(class_name, method_name)
		local ok = pcall(function()
			local inst = Instance.new(class_name)
			local target = inst[method_name]
			local old
			local function fn(self, ...)
				if alive and flags.deep_hook and not flags.paused and typeof(self) == "Instance" then
					local entry = enqueue_call(self, method_name, ...)
					if entry and flags.capture_returns and is_invoke(method_name) and not entry.ret then
						local r = table.pack(old(self, ...))
						entry.ret = r
						entry.dirty = true
						return table.unpack(r, 1, r.n)
					end
				end
				return old(self, ...)
			end
			old = hookfunction(target, newcclosure and newcclosure(fn) or fn)
			inst:Destroy()
		end)
		if ok then count = count + 1 end
	end
	hook_method("RemoteEvent", "FireServer")
	hook_method("RemoteFunction", "InvokeServer")
	hook_method("UnreliableRemoteEvent", "FireServer")
	deep_installed = count > 0
	return deep_installed
end

-- incoming (server -> client): connect OnClientEvent of every RemoteEvent, only after you turn "Incoming" on once
local in_hooked, in_conns, in_watch = {}, {}, nil
local function hook_incoming(remote)
	if in_hooked[remote] then return end
	if not (remote:IsA("RemoteEvent") or remote:IsA("UnreliableRemoteEvent")) then return end
	in_hooked[remote] = true
	local ok, c = pcall(function()
		return remote.OnClientEvent:Connect(function(...)
			if not (alive and flags.incoming and not flags.paused) or #queue >= cfg.max_queue then return end
			queue[#queue + 1] = { t = os.clock(), remote = remote, method = "OnClientEvent", args = table.pack(...), ours = false, incoming = true }
		end)
	end)
	if ok and c then in_conns[#in_conns + 1] = c end
end
local function enable_incoming()
	for _, root in ipairs({ game:GetService("ReplicatedStorage"), player, workspace }) do
		for _, d in ipairs(root:GetDescendants()) do
			if d:IsA("RemoteEvent") or d:IsA("UnreliableRemoteEvent") then hook_incoming(d) end
		end
	end
	if getnilinstances then
		pcall(function()
			for _, d in ipairs(getnilinstances()) do
				if typeof(d) == "Instance" and (d:IsA("RemoteEvent") or d:IsA("UnreliableRemoteEvent")) then hook_incoming(d) end
			end
		end)
	end
	if not in_watch then
		in_watch = game.DescendantAdded:Connect(function(d)
			if flags.incoming and (d:IsA("RemoteEvent") or d:IsA("UnreliableRemoteEvent")) then hook_incoming(d) end
		end)
	end
end

-- auto-save: every shown call is appended to one session file
local session = { name = nil, header = "", pending = {}, all = {}, last = 0 }
local function session_add(e)
	local blk = block_of(e) .. "\n\n"
	session.pending[#session.pending + 1] = blk
	session.all[#session.all + 1] = blk
end
local function flush_session(force)
	if not session.name or #session.pending == 0 then return end
	if not force and os.clock() - session.last < 1 then return end
	session.last = os.clock()
	local path, err
	if appendfile then
		path, err = write_file(session.name, table.concat(session.pending), true)
	else
		path, err = write_file(session.name, session.header .. table.concat(session.all), false)
	end
	session.pending = {}
	if not path then set_status("Auto-save failed: " .. tostring(err), C.red) end
end

-- turn queued calls into rows outside the hook, a few per frame
track(RunService.Heartbeat:Connect(function()
	local n = 0
	while #queue > 0 and n < cfg.per_frame do
		local e = table.remove(queue, 1)
		n = n + 1
		local ok, err = pcall(ingest, e)
		if not ok then set_status("ingest error: " .. tostring(err), C.red) end
		if ok and flags.autosave and e.count == 1 then session_add(e) end
	end
	if n > 0 then title.Text = string.format("REMOTE SPY PRO  •  %d calls  •  %d remotes", total, rcount) end
	flush_session(false)
	if selected_e and selected_e.dirty and not UI.code:IsFocused() then
		selected_e.dirty = false
		UI.code.Text = build_code(selected_e)
	end
end))

task.spawn(function()
	while alive do
		task.wait(1)
		if flags.view == "remotes" then
			pcall(rebuild_remotes, false)
			if selected_r and rstats[selected_r] and not UI.code:IsFocused() then
				UI.code.Text = analysis_text(selected_r, rstats[selected_r], true)
			end
		end
	end
end)

-- ===================== SPY TAB: buttons =====================
local function current_entry()
	if selected_e then return selected_e end
	local s = selected_r and rstats[selected_r]
	return s and s.last_entry or nil
end
local function current_remote()
	if selected_e then return selected_e.remote end
	return selected_r
end

local function replay(e)
	if e.incoming then set_status("Incoming calls come from the server and cannot be replayed.", C.red) return end
	local r = e.remote
	if not r then return end
	if is_invoke(e.method) then
		task.spawn(function()
			local ok, res = pcall(function() return table.pack(r:InvokeServer(table.unpack(e.args, 1, e.args.n))) end)
			if ok then
				local rs = {}
				for i = 1, res.n do rs[i] = to_code(res[i], 0, {}, 0) end
				set_status("InvokeServer returned: " .. (res.n > 0 and flat(table.concat(rs, ", ")) or "(nothing)"), C.accent2)
			else
				set_status("InvokeServer error: " .. tostring(res), C.red)
			end
		end)
	else
		local ok, err = pcall(function() r:FireServer(table.unpack(e.args, 1, e.args.n)) end)
		set_status(ok and ("Fired " .. e.rname .. " again.") or ("FireServer error: " .. tostring(err)), ok and C.accent2 or C.red)
	end
end

B.pause.Activated:Connect(function()
	flags.paused = not flags.paused
	B.pause.Text = flags.paused and "Resume" or "Pause"
	paint_toggle(B.pause, flags.paused)
	set_status(flags.paused and "Paused: new calls are not recorded (they still go through normally)." or "Recording.")
end)
B.copy.Activated:Connect(function() copy_text(UI.code.Text, "text") end)
B.path.Activated:Connect(function()
	local r = current_remote()
	if r then copy_text(path_of(r), "remote path") else set_status("Select a call or remote first.", C.red) end
end)
B.again.Activated:Connect(function()
	local e = current_entry()
	if e then replay(e) else set_status("Select a call or remote first.", C.red) end
end)
B.runcode.Activated:Connect(function()
	if not loadstring then set_status("This executor has no loadstring.", C.red) return end
	local fn, err = loadstring(UI.code.Text)
	if not fn then set_status("Syntax error: " .. tostring(err), C.red) return end
	local ok, e2 = pcall(fn)
	set_status(ok and "Ran the code in the box." or ("Runtime error: " .. tostring(e2)), ok and C.accent2 or C.red)
end)
B.mute.Activated:Connect(function()
	local r = current_remote()
	if not r then set_status("Select a call or remote first.", C.red) return end
	local name = r.Name
	if ignored[name] then ignored[name] = nil set_status("Unmuted '" .. name .. "'.") else ignored[name] = true set_status("Muted '" .. name .. "' (it is only hidden, calls are untouched). Saved to the mute list.") end
	save_settings()
	selected_e, selected_r = nil, nil
	refresh_view()
end)
B.unmute.Activated:Connect(function()
	for k in pairs(ignored) do ignored[k] = nil end
	for k in pairs(automuted) do automuted[k] = nil end
	save_settings()
	refresh_view()
	set_status("All remotes unmuted.")
end)
B.clear.Activated:Connect(function()
	log, queue, rstats = {}, {}, {}
	selected_e, selected_r, total, rcount, last_event_t = nil, nil, 0, 0, nil
	for k in pairs(automuted) do automuted[k] = nil end
	clear_list()
	title.Text = "REMOTE SPY PRO  •  0 calls"
	UI.code.Text = "Cleared (your mute list is kept; press Unmute all to reset it)."
	set_status("Cleared.")
end)
B.view.Activated:Connect(function()
	flags.view = (flags.view == "calls") and "remotes" or "calls"
	B.view.Text = (flags.view == "calls") and "View: Calls" or "View: Remotes"
	selected_e, selected_r = nil, nil
	refresh_view()
	set_status(flags.view == "calls" and "Calls view: every call in time order (repeats merged when Collapse is on)." or "Remotes view: one row per remote, click it for the per-argument analysis.")
end)
B.collapse.Activated:Connect(function()
	flags.collapse = not flags.collapse
	paint_toggle(B.collapse, flags.collapse)
	save_settings()
	set_status(flags.collapse and "Collapse ON: identical back-to-back calls become one row (xN)." or "Collapse OFF: every call is its own row.")
end)
B.exec.Activated:Connect(function()
	flags.show_exec = not flags.show_exec
	paint_toggle(B.exec, flags.show_exec)
	set_status(flags.show_exec and "Also showing calls made by executor scripts (grey)." or "Showing only calls made by the game.")
end)
B.ret.Activated:Connect(function()
	flags.capture_returns = not flags.capture_returns
	paint_toggle(B.ret, flags.capture_returns)
	set_status(flags.capture_returns and "Capturing InvokeServer replies for new calls (the call is forwarded and its result returned unchanged)." or "Not capturing replies.")
end)
B.stack.Activated:Connect(function()
	flags.stack = not flags.stack
	paint_toggle(B.stack, flags.stack)
	save_settings()
	set_status(flags.stack and "Stack ON: new calls store a short traceback (slower)." or "Stack OFF.")
end)
B.automute.Activated:Connect(function()
	flags.automute = not flags.automute
	paint_toggle(B.automute, flags.automute)
	save_settings()
	set_status(flags.automute and ("Auto-mute ON: remotes above " .. cfg.noisy_rate .. " calls/s are hidden from the list (still counted).") or "Auto-mute OFF.")
end)
B.incoming.Activated:Connect(function()
	flags.incoming = not flags.incoming
	paint_toggle(B.incoming, flags.incoming)
	if flags.incoming then
		enable_incoming()
		set_status("Incoming ON: OnClientEvent of every RemoteEvent is recorded (rows start with <-).", C.accent2)
	else
		set_status("Incoming OFF.")
	end
end)
B.scroll.Activated:Connect(function()
	flags.autoscroll = not flags.autoscroll
	paint_toggle(B.scroll, flags.autoscroll)
end)
B.save.Activated:Connect(function()
	local e = current_entry()
	if not e then set_status("Select a call or remote first.", C.red) return end
	local name = string.format("Call_%s_%s.lua", safe_name(e.rname), os.date("%Y%m%d_%H%M%S"))
	local path, err = write_file(name, build_code(e) .. "\n", false)
	if path then set_status("Saved: " .. path .. "  (inside your executor's workspace folder)", C.accent2)
	else set_status("Save failed: " .. tostring(err), C.red) end
end)
B.all.Activated:Connect(function()
	if #log == 0 then set_status("Nothing to export yet.", C.red) return end
	local parts, n = {}, 0
	for _, e in ipairs(log) do
		if not ignored[e.rname] and not automuted[e.rname] then
			n = n + 1
			parts[#parts + 1] = block_of(e) .. "\n"
		end
	end
	table.insert(parts, 1, string.format("-- Remote Spy export | PlaceId %d | %s | %d calls\n", game.PlaceId, os.date("%Y-%m-%d %H:%M:%S"), n))
	local name = string.format("RemoteSpy_%d_%s.lua", game.PlaceId, os.date("%Y%m%d_%H%M%S"))
	local path, err = write_file(name, table.concat(parts, "\n"), false)
	if path then set_status(string.format("Exported %d calls: %s", n, path), C.accent2)
	else set_status("Export failed: " .. tostring(err), C.red) end
end)
B.summary.Activated:Connect(function()
	if rcount == 0 then set_status("Nothing to summarize yet.", C.red) return end
	local name = string.format("Summary_%d_%s.txt", game.PlaceId, os.date("%Y%m%d_%H%M%S"))
	local path, err = write_file(name, build_summary(), false)
	if path then set_status(string.format("Summary of %d remotes: %s  (compact: stats + per-arg analysis + timeline)", rcount, path), C.accent2)
	else set_status("Summary failed: " .. tostring(err), C.red) end
end)
B.auto.Activated:Connect(function()
	if not flags.autosave then
		session.name = string.format("Session_%d_%s.lua", game.PlaceId, os.date("%Y%m%d_%H%M%S"))
		session.header = string.format("-- Remote Spy session | PlaceId %d | started %s\n\n", game.PlaceId, os.date("%Y-%m-%d %H:%M:%S"))
		session.pending, session.all = {}, {}
		local path, err = write_file(session.name, session.header, false)
		if not path then set_status("Auto-save failed: " .. tostring(err), C.red) return end
		flags.autosave = true
		paint_toggle(B.auto, true)
		set_status("Auto-save ON: new calls are appended to " .. path)
	else
		flush_session(true)
		flags.autosave = false
		paint_toggle(B.auto, false)
		set_status("Auto-save OFF. File kept: " .. tostring(session.name))
	end
end)

-- ===================== scan tab: NPCs, mobs, quests, islands, chests =====================
do
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local results, result_keys, sel_res, scanning = {}, {}, nil, false
local auto_npc = false
local CAT_COLOR = {
	NPC = C.accent2, Prompt = C.dim, Island = C.orange, Location = C.orange, Unloaded = C.dim,
	Chest = Color3.fromRGB(255, 215, 90), Mob = Color3.fromRGB(255, 110, 110), Spawn = Color3.fromRGB(255, 160, 160),
	Quest = Color3.fromRGB(120, 230, 160),
}
local KINDS = {
	npc = { NPC = true, Prompt = true }, mobs = { Mob = true, Spawn = true }, quests = { Quest = true },
	islands = { Island = true, Location = true, Unloaded = true }, chests = { Chest = true },
}
local ACCUM = { NPC = true, Prompt = true } -- NPC results are merged across scans so other islands add up as you travel

-- quest-giver dialogue keys found in ReplicatedStorage.DialoguesList [dump]
local QUEST_GIVER_KEYS = {
	"BanditQuestGiver", "AdventureQuestGiver", "PirateAdventureQuestGiver", "DesertQuestGiver", "SnowQuestGiver",
	"MarineQuestGiver", "SkyQuestGiver", "PrisonerQuestGiver", "MagmaQuestGiver", "ImpelQuestGiver",
	"ColosseumQuestGiver", "FreezeburgQuestGiver", "StarterHunterQuestGiver", "Bartilo", "PlayerHunter", "Citizen",
}
local giver_norm = {}
local function norm(s) return (tostring(s):lower():gsub("[^%a%d]", "")) end
for _, k in ipairs(QUEST_GIVER_KEYS) do giver_norm[#giver_norm + 1] = { norm(k), k } end
local function giver_hint(name)
	local n = norm(name)
	for _, g in ipairs(giver_norm) do
		if n:find(g[1], 1, true) then return g[2] end
	end
	if n:find("quest", 1, true) then return "name contains 'quest'" end
	return nil
end

local function pos_of(inst)
	if inst:IsA("BasePart") then return inst.Position end
	if inst:IsA("Model") then
		local ok, cf = pcall(function() return inst:GetPivot() end)
		if ok then return cf.Position end
	end
	local part = inst:FindFirstChildWhichIsA("BasePart", true)
	return part and part.Position or nil
end

local function player_pos()
	local c = player.Character
	local r = c and c:FindFirstChild("HumanoidRootPart")
	return r and r.Position or nil
end

local function dist_to(pos)
	local o = player_pos()
	if o and pos then return (pos - o).Magnitude end
	return nil
end

local function attr_string(inst)
	local parts = {}
	for k, v in pairs(inst:GetAttributes()) do parts[#parts + 1] = k .. "=" .. tostring(v) end
	table.sort(parts)
	return table.concat(parts, ", ")
end

local function result_key(cat, name, pos)
	if pos then
		return string.format("%s|%s|%d,%d,%d", cat, name, math.floor(pos.X + 0.5), math.floor(pos.Y + 0.5), math.floor(pos.Z + 0.5))
	end
	return cat .. "|" .. name
end

local function push(r)
	local k = result_key(r.cat, r.name, r.pos)
	if result_keys[k] then return false end
	result_keys[k] = true
	results[#results + 1] = r
	return true
end

local function add_result(cat, inst, info)
	info = info or ""
	if cat == "NPC" or cat == "Prompt" then
		local g = giver_hint(inst.Name)
		if g then info = info .. " | quest giver? (" .. g .. ")" end
	end
	local req
	if cat == "Spawn" or cat == "Mob" then req = tonumber(inst.Name:match("%[Lv%. (%d+)%]")) end
	return push({ cat = cat, name = inst.Name, pos = pos_of(inst), path = path_of(inst), class = inst.ClassName, info = info, req = req })
end

local function scan_npcs_light()
	local added = 0
	local npcs = workspace:FindFirstChild("NPCs")
	if npcs then
		for _, n in ipairs(npcs:GetChildren()) do
			if add_result("NPC", n, "Workspace.NPCs") then added = added + 1 end
		end
	end
	return added
end

local function scan_npcs()
	scan_npcs_light()
	local seen = {}
	local enemies_f, chars_f = workspace:FindFirstChild("Enemies"), workspace:FindFirstChild("Characters")
	local counter, prompts = 0, 0
	for _, d in ipairs(workspace:GetDescendants()) do
		counter = counter + 1
		if counter % 2000 == 0 then task.wait() end
		if d:IsA("Humanoid") then
			local m = d.Parent
			if m and m:IsA("Model") and not seen[m]
				and not (enemies_f and m:IsDescendantOf(enemies_f))
				and not (chars_f and m:IsDescendantOf(chars_f))
				and not Players:GetPlayerFromCharacter(m) then
				seen[m] = true
				add_result("NPC", m, "humanoid model outside Enemies/Characters")
			end
		elseif d:IsA("ProximityPrompt") and d.ActionText ~= "" and d.Parent and prompts < 300 then
			prompts = prompts + 1
			add_result("Prompt", d.Parent, string.format("Action=%q Object=%q", d.ActionText, d.ObjectText))
		end
	end
end

local function scan_mobs()
	local enemies_f = workspace:FindFirstChild("Enemies")
	if enemies_f then
		for _, m in ipairs(enemies_f:GetChildren()) do
			local hum = m:FindFirstChildOfClass("Humanoid")
			add_result("Mob", m, hum and string.format("alive now, HP %.0f/%.0f", hum.Health, hum.MaxHealth) or "no humanoid")
		end
	end
	local origin = workspace:FindFirstChild("_WorldOrigin")
	local spawns = origin and origin:FindFirstChild("EnemySpawns")
	if spawns then
		for _, sp in ipairs(spawns:GetChildren()) do add_result("Spawn", sp, attr_string(sp)) end
	end
end

local function scan_quests()
	local mods = ReplicatedStorage:FindFirstChild("Modules")
	local sources = {}
	local q1 = mods and mods:FindFirstChild("Quests")
	if q1 and q1:IsA("ModuleScript") then sources[#sources + 1] = { "ReplicatedStorage.Modules.Quests", q1 } end
	local q2 = ReplicatedStorage:FindFirstChild("QuestData")
	if q2 and q2:IsA("ModuleScript") then sources[#sources + 1] = { "ReplicatedStorage.QuestData", q2 } end
	for _, src in ipairs(sources) do
		local ok, data = pcall(require, src[2])
		if ok and type(data) == "table" then
			for quest_name, list in pairs(data) do
				if type(list) == "table" then
					for index, entry in ipairs(list) do
						if type(entry) == "table" and entry.LevelReq then
							local tasks, enemies_list = {}, {}
							for en, cnt in pairs(entry.Task or {}) do
								tasks[#tasks + 1] = en .. " x" .. tostring(cnt)
								enemies_list[#enemies_list + 1] = en
							end
							local reward = entry.Reward or {}
							push({
								cat = "Quest", req = tonumber(entry.LevelReq) or 0, enemies = enemies_list, class = "quest entry",
								name = string.format("Lv%s %s #%d", tostring(entry.LevelReq), tostring(quest_name), index),
								path = src[1] .. "." .. tostring(quest_name) .. "[" .. index .. "]",
								info = string.format("Name=%s | Task: %s | Beli=%s Exp=%s", tostring(entry.Name), table.concat(tasks, ", "), tostring(reward.Beli), tostring(reward.Exp)),
							})
						end
					end
				end
			end
		end
	end
end

local function scan_islands()
	local map = workspace:FindFirstChild("Map")
	if map then for _, c in ipairs(map:GetChildren()) do add_result("Island", c, "Workspace.Map") end end
	local origin = workspace:FindFirstChild("_WorldOrigin")
	local loc = origin and origin:FindFirstChild("Locations")
	if loc then for _, c in ipairs(loc:GetChildren()) do add_result("Location", c, "_WorldOrigin.Locations") end end
	local unl = workspace:FindFirstChild("Unloaded")
	if unl then for _, c in ipairs(unl:GetChildren()) do add_result("Unloaded", c, "Workspace.Unloaded (map streamed out)") end end
end

local function scan_chests()
	local f = workspace:FindFirstChild("Chests")
	if f then for _, c in ipairs(f:GetChildren()) do add_result("Chest", c, "Workspace.Chests") end end
end

-- scan page UI
local scan_bar = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -20, 0, 66), Position = UDim2.fromOffset(10, 8) }, scan_page)
new("UIGridLayout", { CellSize = UDim2.fromOffset(82, 30), CellPadding = UDim2.fromOffset(5, 5), SortOrder = Enum.SortOrder.LayoutOrder }, scan_bar)
local function scan_button(text, order, color)
	local b = new("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = color or C.off, LayoutOrder = order, AutoButtonColor = true }, scan_bar)
	corner(b, 8)
	return b
end
local s_npc = scan_button("Scan NPCs", 1, C.accent)
local s_mobs = scan_button("Scan mobs", 2, C.accent)
local s_quest = scan_button("Scan quests", 3, C.accent)
local s_isl = scan_button("Scan islands", 4, C.accent)
local s_chest = scan_button("Scan chests", 5, C.accent)
local s_all = scan_button("Scan all", 6, C.accent2)
local s_auto = scan_button("Auto NPC", 7)
local s_copy = scan_button("Copy pos", 8)
local s_save = scan_button("Save scan", 9, C.accent2)
local s_clear = scan_button("Clear", 10, C.red)

local res_list = new("ScrollingFrame", { Size = UDim2.new(0, 220, 1, -88), Position = UDim2.fromOffset(10, 80), BackgroundColor3 = C.panel, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, scan_page)
corner(res_list, 8)
new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, res_list)
new("UIPadding", { PaddingTop = UDim.new(0, 4), PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4) }, res_list)
local res_detail = new("ScrollingFrame", { Size = UDim2.new(1, -250, 1, -88), Position = UDim2.fromOffset(238, 80), BackgroundColor3 = C.panel, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, scan_page)
corner(res_detail, 8)
new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 6) }, res_detail)
local INTRO = "Scan NPCs / mobs / quests / islands / chests. Results are sorted by distance from you (quests by level).\nOnly objects the game has loaded around you can be found: NPCs on other islands appear once you are near them.\nTurn on Auto NPC and travel: new NPCs are added to the list every few seconds."
local res_text = new("TextBox", { BackgroundTransparency = 1, Text = INTRO, Font = Enum.Font.Code, TextSize = 13, TextColor3 = C.text, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, TextWrapped = true, MultiLine = true, ClearTextOnFocus = false, TextEditable = false, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }, res_detail)

local function detail_of(r)
	local lines = {
		"Name: " .. r.name,
		"Category: " .. r.cat,
		"Class: " .. tostring(r.class),
		"Path: " .. tostring(r.path),
		"Position: " .. (r.pos and to_code(r.pos, 0, {}, 0) or "none"),
	}
	local d = dist_to(r.pos)
	if d then lines[#lines + 1] = string.format("Distance: %.1f studs", d) end
	lines[#lines + 1] = "Info: " .. r.info
	if r.cat == "Quest" and r.enemies then
		lines[#lines + 1] = "\nWhere to fight:"
		for _, en in ipairs(r.enemies) do
			local prefix, count, best, best_d = en .. " [", 0, nil, nil
			for _, o in ipairs(results) do
				if o.cat == "Spawn" and o.name:sub(1, #prefix) == prefix then
					count = count + 1
					local od = dist_to(o.pos) or 0
					if not best or od < best_d then best, best_d = o, od end
				end
			end
			if count > 0 then
				lines[#lines + 1] = string.format("  %s: %d spawns, nearest %s", en, count, best.pos and to_code(best.pos, 0, {}, 0) or "?")
			else
				lines[#lines + 1] = "  " .. en .. ": no spawn scanned yet (press Scan mobs)"
			end
		end
	end
	return table.concat(lines, "\n")
end

local function render_results()
	for _, c in ipairs(res_list:GetChildren()) do
		if c:IsA("TextButton") then c:Destroy() end
	end
	local origin = player_pos()
	table.sort(results, function(a, b)
		local da = origin and a.pos and (a.pos - origin).Magnitude or nil
		local db = origin and b.pos and (b.pos - origin).Magnitude or nil
		if da and db then
			if da ~= db then return da < db end
			return a.name < b.name
		end
		if da then return true end
		if db then return false end
		local ra, rb = a.req or 1e9, b.req or 1e9
		if ra ~= rb then return ra < rb end
		return a.name < b.name
	end)
	for i, r in ipairs(results) do
		if i > 600 then break end
		local d = dist_to(r.pos)
		local row = new("TextButton", { Text = string.format("[%s] %s  %s", r.cat, r.name, d and (math.floor(d) .. "m") or ""), Font = Enum.Font.Code, TextSize = 12, TextColor3 = CAT_COLOR[r.cat] or C.text, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, BackgroundColor3 = C.bg, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = i, AutoButtonColor = true }, res_list)
		corner(row, 6)
		new("UIPadding", { PaddingLeft = UDim.new(0, 6) }, row)
		row.Activated:Connect(function()
			sel_res = r
			for _, c in ipairs(res_list:GetChildren()) do
				if c:IsA("TextButton") then c.BackgroundColor3 = C.bg end
			end
			row.BackgroundColor3 = C.accent
			res_text.Text = detail_of(r)
			res_detail.CanvasPosition = Vector2.new(0, 0)
		end)
	end
end

local function count_summary()
	local counts, order = {}, {}
	for _, r in ipairs(results) do
		if not counts[r.cat] then counts[r.cat] = 0 order[#order + 1] = r.cat end
		counts[r.cat] = counts[r.cat] + 1
	end
	local parts = {}
	for _, c in ipairs(order) do parts[#parts + 1] = c .. " " .. counts[c] end
	return #parts > 0 and table.concat(parts, " | ") or "nothing found"
end

local function run_scan(kind)
	if scanning then set_status("A scan is already running...", C.red) return end
	scanning = true
	set_status("Scanning...")
	task.spawn(function()
		local keep = {}
		result_keys = {}
		for _, r in ipairs(results) do
			if ACCUM[r.cat] or (kind ~= "all" and not KINDS[kind][r.cat]) then
				keep[#keep + 1] = r
				result_keys[result_key(r.cat, r.name, r.pos)] = true
			end
		end
		results = keep
		local ok, err = pcall(function()
			if kind == "npc" or kind == "all" then scan_npcs() end
			if kind == "mobs" or kind == "all" then scan_mobs() end
			if kind == "quests" or kind == "all" then scan_quests() end
			if kind == "islands" or kind == "all" then scan_islands() end
			if kind == "chests" or kind == "all" then scan_chests() end
		end)
		scanning = false
		sel_res = nil
		if not ok then set_status("Scan error: " .. tostring(err), C.red) return end
		render_results()
		res_text.Text = "Click a result to see its name, path, position and (for quests) where to fight."
		set_status("Scan done: " .. count_summary(), C.accent2)
	end)
end

s_npc.Activated:Connect(function() run_scan("npc") end)
s_mobs.Activated:Connect(function() run_scan("mobs") end)
s_quest.Activated:Connect(function() run_scan("quests") end)
s_isl.Activated:Connect(function() run_scan("islands") end)
s_chest.Activated:Connect(function() run_scan("chests") end)
s_all.Activated:Connect(function() run_scan("all") end)
s_auto.Activated:Connect(function()
	auto_npc = not auto_npc
	paint_toggle(s_auto, auto_npc)
	set_status(auto_npc and "Auto NPC ON: checking Workspace.NPCs every 4s. Travel to other islands to collect their NPCs." or "Auto NPC OFF.")
end)
s_copy.Activated:Connect(function()
	if sel_res and sel_res.pos then copy_text(to_code(sel_res.pos, 0, {}, 0), "position")
	else set_status("Select a result that has a position first.", C.red) end
end)
s_clear.Activated:Connect(function()
	results, result_keys, sel_res = {}, {}, nil
	render_results()
	res_text.Text = INTRO
	set_status("Scan results cleared.")
end)
s_save.Activated:Connect(function()
	if #results == 0 then set_status("Nothing to save: run a scan first.", C.red) return end
	local lines = { string.format("-- Scan | PlaceId %d | %s | %s", game.PlaceId, os.date("%Y-%m-%d %H:%M:%S"), count_summary()) }
	for _, r in ipairs(results) do
		lines[#lines + 1] = string.format("[%s] %s | %s | %s | %s", r.cat, r.name, r.pos and to_code(r.pos, 0, {}, 0) or "no position", tostring(r.path), r.info)
	end
	-- enemy summary: one line per mob type with spawn count and the nearest spawn
	local groups, order = {}, {}
	for _, r in ipairs(results) do
		if r.cat == "Spawn" then
			local g = groups[r.name]
			if not g then g = { n = 0, first = r.pos } groups[r.name] = g order[#order + 1] = r.name end
			g.n = g.n + 1
		end
	end
	if #order > 0 then
		table.sort(order, function(a, b)
			local la, lb = tonumber(a:match("%[Lv%. (%d+)%]")) or 0, tonumber(b:match("%[Lv%. (%d+)%]")) or 0
			if la ~= lb then return la < lb end
			return a < b
		end)
		lines[#lines + 1] = "\n-- ENEMY SPAWN SUMMARY (by level): name | spawns | first position"
		for _, name in ipairs(order) do
			local g = groups[name]
			lines[#lines + 1] = string.format("%s | %d | %s", name, g.n, g.first and to_code(g.first, 0, {}, 0) or "no position")
		end
	end
	local name = string.format("Scan_%d_%s.txt", game.PlaceId, os.date("%Y%m%d_%H%M%S"))
	local path, err = write_file(name, table.concat(lines, "\n"), false)
	if path then set_status(string.format("Saved %d results: %s", #results, path), C.accent2)
	else set_status("Save failed: " .. tostring(err), C.red) end
end)

task.spawn(function()
	while alive do
		task.wait(4)
		if auto_npc and not scanning then
			local ok, added = pcall(scan_npcs_light)
			if ok and added and added > 0 then
				render_results()
				set_status(string.format("Auto NPC: +%d new NPC (total results %d).", added, #results), C.accent2)
			end
		end
	end
end)
end -- scan tab

-- ===================== deep tab =====================
local DS = { watch = nil }
do
local dres, dsel, dscanning, deep_dirty = {}, nil, false, false
local function is_remote(d)
	return typeof(d) == "Instance" and (d:IsA("RemoteEvent") or d:IsA("RemoteFunction") or d:IsA("UnreliableRemoteEvent"))
end
local function safe_path(inst)
	local ok, p = pcall(path_of, inst)
	return ok and p or ("<" .. tostring(inst) .. ">")
end
local function fn_where(f)
	local ok, src, line, name = pcall(function() return debug.info(f, "sln") end)
	if ok and src then return string.format("%s:%s %s", tostring(src), tostring(line), tostring(name ~= "" and name or "?")) end
	local ok2, i = pcall(function() return debug.getinfo(f) end)
	if ok2 and type(i) == "table" then
		return string.format("%s:%s %s", tostring(i.short_src or i.source), tostring(i.currentline or i.linedefined), tostring(i.name or "?"))
	end
	return "?"
end
local function dpush(cat, name, path, info, inst)
	if #dres >= 1500 then return end
	dres[#dres + 1] = { cat = cat, name = tostring(name), path = tostring(path), info = tostring(info or ""), inst = inst }
end

local function caps_text()
	local names = { "hookmetamethod", "getnamecallmethod", "hookfunction", "newcclosure", "checkcaller", "getcallingscript",
		"getnilinstances", "getinstances", "getscripts", "getloadedmodules", "getgc", "getupvalues", "getconnections", "decompile",
		"setclipboard", "writefile", "appendfile", "readfile", "loadstring" }
	local genv = getgenv and getgenv() or {}
	local have, missing = {}, {}
	for _, n in ipairs(names) do
		if genv[n] ~= nil then have[#have + 1] = n else missing[#missing + 1] = n end
	end
	return "Executor functions found: " .. (#have > 0 and table.concat(have, ", ") or "none")
		.. "\nMissing (the matching buttons will say so): " .. (#missing > 0 and table.concat(missing, ", ") or "none")
end

local deep_bar = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -20, 0, 66), Position = UDim2.fromOffset(10, 8) }, deep_page)
new("UIGridLayout", { CellSize = UDim2.fromOffset(82, 30), CellPadding = UDim2.fromOffset(5, 5), SortOrder = Enum.SortOrder.LayoutOrder }, deep_bar)
local function deep_button(text, order, color)
	local b = new("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = Color3.new(1, 1, 1), BackgroundColor3 = color or C.off, LayoutOrder = order, AutoButtonColor = true }, deep_bar)
	corner(b, 8)
	return b
end
local d_hook = deep_button("Func hook", 1)
local d_nil = deep_button("Nil objects", 2, C.accent)
local d_hidden = deep_button("All remotes", 3, C.accent)
local d_scripts = deep_button("Scripts", 4, C.accent)
local d_gc = deep_button("GC refs", 5, C.accent)
local d_listen = deep_button("Listeners", 6, C.accent)
local d_watch = deep_button("Watch new", 7)
local d_decomp = deep_button("Decompile", 8, C.accent2)
local d_save = deep_button("Save deep", 9, C.accent2)
local d_clear = deep_button("Clear", 10, C.red)
paint_toggle(d_hook, false) paint_toggle(d_watch, false)

local dlist = new("ScrollingFrame", { Size = UDim2.new(0, 220, 1, -88), Position = UDim2.fromOffset(10, 80), BackgroundColor3 = C.panel, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, deep_page)
corner(dlist, 8)
new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, dlist)
new("UIPadding", { PaddingTop = UDim.new(0, 4), PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4), PaddingBottom = UDim.new(0, 4) }, dlist)
local ddetail = new("ScrollingFrame", { Size = UDim2.new(1, -250, 1, -88), Position = UDim2.fromOffset(238, 80), BackgroundColor3 = C.panel, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, deep_page)
corner(ddetail, 8)
new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 6) }, ddetail)
local D_INTRO = "Deep tools. Each needs an executor function; none of them can hide you from a game.\nFunc hook: also catch remote.FireServer(remote, ...) calls that bypass __namecall (Spy tab then shows them).\nNil objects / All remotes: remotes and scripts that have no parent or live outside the normal tree.\nScripts: running scripts and loaded modules. Decompile saves the selected script to a file.\nGC refs: functions/tables that hold a remote, so you can see which script uses an obfuscated remote.\nListeners: scripts that handle each OnClientEvent.\nWatch new: logs remotes the game creates later.\n\n" .. caps_text()
local dtext = new("TextBox", { BackgroundTransparency = 1, Text = D_INTRO, Font = Enum.Font.Code, TextSize = 13, TextColor3 = C.text, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, TextWrapped = true, MultiLine = true, ClearTextOnFocus = false, TextEditable = false, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y }, ddetail)

local D_COLOR = { Nil = C.orange, Remote = C.accent2, Script = Color3.fromRGB(120, 230, 160), ["GC fn"] = Color3.fromRGB(255, 215, 90), ["GC table"] = Color3.fromRGB(255, 215, 90), Listener = Color3.fromRGB(255, 160, 160), New = Color3.fromRGB(255, 110, 110), Summary = C.dim }

local function render_deep()
	for _, c in ipairs(dlist:GetChildren()) do
		if c:IsA("TextButton") then c:Destroy() end
	end
	table.sort(dres, function(a, b)
		if a.cat ~= b.cat then return a.cat < b.cat end
		return a.name < b.name
	end)
	for i, r in ipairs(dres) do
		if i > 600 then break end
		local row = new("TextButton", { Text = string.format("[%s] %s", r.cat, r.name), Font = Enum.Font.Code, TextSize = 12, TextColor3 = D_COLOR[r.cat] or C.text, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, BackgroundColor3 = C.bg, Size = UDim2.new(1, 0, 0, 24), LayoutOrder = i, AutoButtonColor = true }, dlist)
		corner(row, 6)
		new("UIPadding", { PaddingLeft = UDim.new(0, 6) }, row)
		row.Activated:Connect(function()
			dsel = r
			for _, c in ipairs(dlist:GetChildren()) do
				if c:IsA("TextButton") then c.BackgroundColor3 = C.bg end
			end
			row.BackgroundColor3 = C.accent
			dtext.Text = string.format("Name: %s\nCategory: %s\nPath: %s\nInfo: %s", r.name, r.cat, r.path, r.info)
			ddetail.CanvasPosition = Vector2.new(0, 0)
		end)
	end
end

local function run_deep(label, fn)
	if dscanning then set_status("A deep scan is already running...", C.red) return end
	dscanning = true
	set_status("Deep scan: " .. label .. "...")
	task.spawn(function()
		local ok, err = pcall(fn)
		dscanning = false
		if not ok then set_status("Deep scan error: " .. tostring(err), C.red) return end
		render_deep()
		set_status(string.format("%s done: %d results in total.", label, #dres), C.accent2)
	end)
end

local function deep_nil()
	assert(getnilinstances, "this executor has no getnilinstances")
	local counts, order, n = {}, {}, 0
	for _, inst in ipairs(getnilinstances()) do
		n = n + 1
		if n % 2000 == 0 then task.wait() end
		if typeof(inst) == "Instance" then
			local cn = inst.ClassName
			if not counts[cn] then counts[cn] = 0 order[#order + 1] = cn end
			counts[cn] = counts[cn] + 1
			if is_remote(inst) or inst:IsA("LuaSourceContainer") then
				dpush("Nil", inst.Name, safe_path(inst), cn .. " with no parent", inst)
			end
		end
	end
	table.sort(order, function(x, y) return counts[x] > counts[y] end)
	local parts = {}
	for i = 1, math.min(#order, 15) do parts[#parts + 1] = order[i] .. " x" .. counts[order[i]] end
	dpush("Summary", "nil-parented instances: " .. n, "getnilinstances()", table.concat(parts, ", "), nil)
end

local function deep_remotes()
	assert(getinstances, "this executor has no getinstances")
	local n = 0
	for _, inst in ipairs(getinstances()) do
		n = n + 1
		if n % 3000 == 0 then task.wait() end
		if is_remote(inst) then
			dpush("Remote", inst.Name, safe_path(inst), inst.ClassName .. (inst.Parent and " | in the game tree" or " | NO PARENT (hidden)"), inst)
		end
	end
end

local function deep_scripts()
	assert(getscripts or getloadedmodules, "this executor has neither getscripts nor getloadedmodules")
	local seen = {}
	local function add(list, label)
		for _, sc in ipairs(list) do
			if typeof(sc) == "Instance" and not seen[sc] then
				seen[sc] = true
				dpush("Script", sc.Name, safe_path(sc), sc.ClassName .. " (" .. label .. ")", sc)
			end
		end
	end
	if getscripts then add(getscripts(), "running") end
	if getloadedmodules then add(getloadedmodules(), "loaded module") end
end

local function deep_gc()
	assert(getgc, "this executor has no getgc")
	local seen, n, added = {}, 0, 0
	for _, obj in ipairs(getgc(true)) do
		n = n + 1
		if n % 3000 == 0 then task.wait() end
		if added >= 400 then break end
		local t = type(obj)
		if t == "function" and getupvalues and not (iscclosure and iscclosure(obj)) then
			local ok, ups = pcall(getupvalues, obj)
			if ok and type(ups) == "table" then
				for _, up in pairs(ups) do
					if is_remote(up) then
						local where = fn_where(obj)
						local key = safe_path(up) .. "|" .. where
						if not seen[key] then
							seen[key] = true
							added = added + 1
							dpush("GC fn", up.Name, safe_path(up), "upvalue of the function at " .. where, up)
						end
					end
				end
			end
		elseif t == "table" then
			pcall(function()
				local k_count = 0
				for k, v in pairs(obj) do
					k_count = k_count + 1
					if k_count > 60 then break end
					if is_remote(v) then
						local key = safe_path(v) .. "|table|" .. tostring(k)
						if not seen[key] then
							seen[key] = true
							added = added + 1
							dpush("GC table", v.Name, safe_path(v), "stored in a table under the key " .. tostring(k), v)
						end
					end
				end
			end)
		end
	end
end

local function deep_listeners()
	assert(getconnections, "this executor has no getconnections")
	local n = 0
	for _, d in ipairs(game:GetService("ReplicatedStorage"):GetDescendants()) do
		if d:IsA("RemoteEvent") or d:IsA("UnreliableRemoteEvent") then
			n = n + 1
			if n % 200 == 0 then task.wait() end
			local ok, list = pcall(getconnections, d.OnClientEvent)
			if ok and type(list) == "table" and #list > 0 then
				local where = {}
				for i, c in ipairs(list) do
					if i > 4 then break end
					local f
					pcall(function() f = c.Function end)
					where[#where + 1] = f and fn_where(f) or "?"
				end
				dpush("Listener", d.Name, safe_path(d), #list .. " handler(s): " .. table.concat(where, " ; "), d)
			end
		end
	end
end

d_hook.Activated:Connect(function()
	if flags.deep_hook then
		flags.deep_hook = false
		paint_toggle(d_hook, false)
		set_status("Function hook OFF (it stays installed but passes every call through unrecorded).")
		return
	end
	if cfg.passive then set_status("Passive mode is on: no hooks are installed.", C.red) return end
	if not install_deep_hook() then set_status("This executor has no hookfunction (or hooking the remote methods failed).", C.red) return end
	flags.deep_hook = true
	paint_toggle(d_hook, true)
	set_status("Function hook ON: calls that skip __namecall are recorded too (duplicates are merged).", C.accent2)
end)
d_nil.Activated:Connect(function() run_deep("Nil objects", deep_nil) end)
d_hidden.Activated:Connect(function() run_deep("All remotes", deep_remotes) end)
d_scripts.Activated:Connect(function() run_deep("Scripts", deep_scripts) end)
d_gc.Activated:Connect(function() run_deep("GC refs", deep_gc) end)
d_listen.Activated:Connect(function() run_deep("Listeners", deep_listeners) end)
d_watch.Activated:Connect(function()
	if DS.watch then
		DS.watch:Disconnect()
		DS.watch = nil
		paint_toggle(d_watch, false)
		set_status("Watch new OFF.")
	else
		DS.watch = game.DescendantAdded:Connect(function(d)
			if is_remote(d) then
				dpush("New", d.Name, safe_path(d), d.ClassName .. " created at runtime", d)
				deep_dirty = true
			end
		end)
		paint_toggle(d_watch, true)
		set_status("Watch new ON: remotes the game creates from now on are logged in this list.", C.accent2)
	end
end)
d_decomp.Activated:Connect(function()
	local r = dsel
	if not r or typeof(r.inst) ~= "Instance" or not r.inst:IsA("LuaSourceContainer") then set_status("Select a Script row first.", C.red) return end
	if not decompile then set_status("This executor has no decompile.", C.red) return end
	set_status("Decompiling " .. r.name .. " (large scripts can take a while)...")
	task.spawn(function()
		local ok, src = pcall(decompile, r.inst)
		if not ok or type(src) ~= "string" then set_status("Decompile failed: " .. tostring(src), C.red) return end
		local name = string.format("Decomp_%s_%s.lua", safe_name(r.name), os.date("%Y%m%d_%H%M%S"))
		local path, err = write_file(name, "-- " .. r.path .. "\n" .. src, false)
		if path then set_status("Saved decompile: " .. path, C.accent2) else set_status("Save failed: " .. tostring(err), C.red) end
	end)
end)
d_save.Activated:Connect(function()
	if #dres == 0 then set_status("Nothing to save: run a deep scan first.", C.red) return end
	local lines = { string.format("-- Deep scan | PlaceId %d | %s | %d results", game.PlaceId, os.date("%Y-%m-%d %H:%M:%S"), #dres) }
	for _, r in ipairs(dres) do
		lines[#lines + 1] = string.format("[%s] %s | %s | %s", r.cat, r.name, r.path, r.info)
	end
	local name = string.format("Deep_%d_%s.txt", game.PlaceId, os.date("%Y%m%d_%H%M%S"))
	local path, err = write_file(name, table.concat(lines, "\n"), false)
	if path then set_status(string.format("Saved %d results: %s", #dres, path), C.accent2)
	else set_status("Save failed: " .. tostring(err), C.red) end
end)
d_clear.Activated:Connect(function()
	dres, dsel = {}, nil
	render_deep()
	dtext.Text = D_INTRO
	set_status("Deep results cleared.")
end)

task.spawn(function()
	while alive do
		task.wait(1)
		if deep_dirty then
			deep_dirty = false
			render_deep()
		end
	end
end)
end -- deep tab

-- ===================== stop + start =====================
local function stop()
	if not alive then return end
	if DS.watch then pcall(function() DS.watch:Disconnect() end) end
	if in_watch then pcall(function() in_watch:Disconnect() end) end
	for _, c in ipairs(in_conns) do pcall(function() c:Disconnect() end) end
	pcall(flush_session, true)
	alive = false
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	pcall(function() gui:Destroy() end)
end
btn_close.Activated:Connect(stop)
env.RemoteSpyDeep = { stop = stop } -- the namecall hook stays installed but passes everything through once stopped

do
	local ok, res = pcall(install_hook)
	if ok and res then
		set_status("Recording. Click around in the game; calls show up on the left. (UI parent: " .. parent_name .. ")", C.accent2)
	elseif ok and cfg.passive then
		set_status("Passive mode: no hooks installed. The Scan and Deep tabs still work.", C.accent2)
	elseif ok then
		set_status("This executor lacks hookmetamethod/getnamecallmethod, so the spy cannot hook remotes. Scan and Deep tabs still work.", C.red)
	else
		set_status("Hook error: " .. tostring(res), C.red)
	end
end
