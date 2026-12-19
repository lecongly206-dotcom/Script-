-- Fisch_AutoFish.lua | Luau, Roblox executor-side | PlaceId 16732694052
-- Remote names, argument shapes and timings are taken from RemoteSpy_16732694052_20261217_113525.lua (manual play, 2 catches):
--   cast : packages.Net["RF/FishingRod/Cast"]:InvokeServer(power, flag)  seen (24.9, false) and (98, true)
--   shake: packages.Net["RE/LureShake/Shake"]:FireServer()               9 and 5 times, 0.62-0.77s apart, 2.2-2.7s after the cast
--   reel : packages.Net["RE/Reel/Finish"]:FireServer({ e = 100.2, p = false, d = { SlashCount = 0 }, l = {} })
--          sent 10.0s and 16.8s after the last shake (e = 100.207 and 100.250 in the two samples)
--   sell : ReplicatedStorage.events.SellAll:InvokeServer({ attr = { NpcType = "Merchant", UID = "merchant_moosewood" }, uid = ..., idle = <npc>.description.idle,
--          tags = { "NewNpc" }, npc = workspace.world.npcs.Merchants["Marc Merchant"], voice = 12 })  (RemoteSpy_16732694052_20261217_165221.lua)
-- NOT in the spy (unknown): the names of the shake GUI, rod tool names, what `e` and the cast flag mean, how the server validates a finished reel,
--   whether SellAll needs you to stand near the NPC. Everything that depends on them is guarded and can be switched off in the menu.
--
-- v41: the leftover reel GUI (white bar) is deleted RIGHT AFTER the reel ends (Finish sent + the game had its 1.5-3s to close it), retried every 0.25s for 2s in case the game re-creates it; no menu items. v40 below.
-- v40: (1) the white bar is NOT hidden any more right after a reel; the leftover reel GUI is deleted N seconds later (fixed, cfg.hide_bar_delay = 5s, no menu items);
--   (2) the fish icon (ScreenGui "reel" > "bar" > "fish") is pinned to the middle of its bar every frame while a reel is on (cosmetic, local; FISH_CENTER = false below turns it off);
--   (3) the two menu items "Xóa GUI thanh trắng" (switch + seconds slider) are removed. NOT run in game.
-- v39: when Finish is sent to the server (or the game ended the reel itself) PlayerGui.resourcesBillboard.container (name and path from the user's tap-scanner
--   screenshot) is deleted at once and tried again every 0.2s for 3s, because the game may create it a moment later. It follows the existing "Xóa GUI thanh trắng khi câu xong"
--   switch: no new menu items, no new settings. Everything added in v37/v38 beyond that (extra switch, path list box, sweep slider, idle sweeper) is removed again.
-- v36 (white GUI): the reel GUI names now come from Fisch_ReelUI_dump.txt (taken during a reel): ScreenGui "reel" > Frame "bar" (the whole minigame bar) >
--   "playerbar" (the white bar), "fish", "progress" (+ "progress.bar" fill), "Shine", "modal", "mobile"/"pc" (hints), "progressspeed". Fisch_GUI_dump.txt (idle, no reel
--   open) has no reel GUI at all, so the game builds it per reel. The cleanup after a reel is rewritten:
--   (1) it no longer needs an ENABLED reel GUI to find the bar (reel_any() looks by the exact name "reel", then by *reel*), so a GUI that is still on screen but not "enabled"
--       is found too;
--   (2) right after the reel (Finish sent / game closed it) the white bar is hidden at once (bar.Visible = false, reversible);
--   (3) cfg.hide_bar_delay seconds later (slider, default 5s) the whole leftover reel ScreenGui is DELETED (Destroy), unless a new reel has started meanwhile;
--   (4) safety: the game is expected to build a new reel GUI for the next reel. If that does not happen two times in a row after a delete, the delete switches itself off
--       (cfg.hide_bar = false) and the status line says so, so the next reels are not broken.
--   The delete is local (nothing is sent to the server). Not verified in game: whether the game rebuilds the GUI (point 4 is the guard for that).
-- v35 (menu fix): the menu did not show up and nothing said why. Now:
--   (1) the whole script runs inside xpcall: ANY error while loading is printed to the console (warn) AND shown on screen in a red box (copied to the clipboard when the
--       executor has setclipboard), instead of the script dying silently;
--   (2) every tab is built inside its own pcall: a broken tab no longer stops the menu, a red banner names the tab and the error;
--   (3) the loading card no longer depends on RenderStepped and each step waits at most 3s; a watchdog shows the menu after 8s no matter what;
--   (4) progress lines "[FishAuto] ..." are printed, so the console shows where the script stopped;
--   (5) FORCE_PARENT below: if the menu is built but you cannot SEE it (some executors' gethui container does not draw), set it to "PlayerGui" or "CoreGui".
-- v34: menu restyled like the Banana Cat Hub screenshot (dark panels, yellow accent, section list + search box). Rainbow border OFF by default.
-- v29+fly: built on the v29 file (the v30-v33 edits are NOT in here); Fly in the Visual tab; "menu Khánh Script" toast. If the saved config comes from a later build
--   (ver > 29) finish_delay, hide_bar_delay, shake_gap are put back to the v29 defaults.
-- Older history in short: instant fishing only; Finish at a FIXED delay after the last Shake (spy: 10.0s / 9.95s / 16.8s; Finish at 1.8-2.0s froze the reel GUI);
--   bar steering with injected input; white bar hidden after the reel; rod remembered by name; character pinned while casting; Fix lag + Visual tabs (client side only).
-- There is no key system in this file.

local FISH_CENTER = true -- v40: pin the fish icon to the middle of the reel bar. false = leave the game's own fish movement alone.
local FORCE_PARENT = nil -- nil = automatic (gethui -> CoreGui -> PlayerGui). Put "PlayerGui" or "CoreGui" here if the menu loads but is invisible.

local function __fish_main()

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local player = Players.LocalPlayer

local env = (getgenv and getgenv()) or _G
if env.FishAuto and env.FishAuto.stop then pcall(env.FishAuto.stop) end
print("[FishAuto] v41 loading...")

-- ===================== config =====================
local UI_IMAGE_ID = "rbxassetid://135592383092587" -- logo + floating button
local UI_BG_ID = "rbxassetid://135592383092587"    -- menu background
local CFG_FILE = "FishAuto_16732694052.json"

local cfg = {
	auto_fish = false,
	auto_equip = true, auto_cast = true, auto_shake = true, auto_reel = true,
	cast_min = 94, cast_max = 100,
	auto_sell = false, sell_every = 20, -- SellAll after every N fish
	finish_delay = 3.8,                -- seconds from the end of the shake phase to Finish, fixed (spy: 9.95s, 10.0s, 16.8s; the user saw freezes at 1.8-2.0s)
	lag_light = false, lag_heavy = false, lag_fps = 0,   -- fix lag (see the "Fix lag" tab)
	auto_bar = true,                  -- steer the white bar with injected presses while waiting for Finish
	pick_wait = 1.5,                  -- seconds to rest after Finish before the next cast (was 2.0-4.5)
	shake_gap = 0.67,                 -- seconds between two Shake presses, fixed (the spy shows 0.62-0.77 with a human)
	ver = 29,
	hide_bar = true, hide_bar_delay = 5.0, -- white bar hidden right after the reel, the leftover reel GUI deleted this many seconds later
	pin_char = true,                  -- anchor the character while auto fishing + auto cast are on
	fly_speed = 50,                   -- Visual tab: fly speed (studs/s)
	vis_speed = 28, vis_jump = 80,    -- Visual tab: run speed (default game 16) and jump power (default game 50)
	jitter = 100,                     -- % of the observed spread used for random delays (0 = always the middle value)
	breaks = true, work_min = 25, rest_min = 3,
	stop_after = 0,                   -- 0 = never
	ui_image = true, ui_rainbow = false,
	style_ver = 0,
}
local SAVED_TYPES = {}
for k, v in pairs(cfg) do SAVED_TYPES[k] = type(v) end

local function save_config()
	if not writefile then return end
	local out = {}
	for k in pairs(SAVED_TYPES) do
		if k ~= "auto_fish" then out[k] = cfg[k] end
	end
	pcall(function() writefile(CFG_FILE, HttpService:JSONEncode(out)) end)
end
local loaded_ver = 0
local function load_config()
	if not (readfile and isfile) then return end
	local ok, data = pcall(function()
		if isfile(CFG_FILE) then return HttpService:JSONDecode(readfile(CFG_FILE)) end
	end)
	if ok and type(data) == "table" then
		loaded_ver = tonumber(data.ver) or 0
		for k, v in pairs(data) do
			if SAVED_TYPES[k] and type(v) == SAVED_TYPES[k] and k ~= "auto_fish" then cfg[k] = v end
		end
	end
end
load_config()
if loaded_ver < 8 then cfg.finish_delay = 10.0 end -- an older config would keep the 1.8-2.0s that froze the reel
if loaded_ver < 12 then cfg.finish_delay = 3.8 end
if loaded_ver > 29 then cfg.finish_delay, cfg.hide_bar_delay, cfg.shake_gap = 3.8, 5.0, 0.67 end -- config written by a later build: back to the v29 values
cfg.ver = 29
cfg.hide_bar, cfg.hide_bar_delay = true, 0 -- v41: leftover reel GUI deleted right after the reel; no menu switch any more
if cfg.style_ver < 2 then cfg.ui_rainbow, cfg.style_ver = false, 2 end -- new menu style: rainbow border off once

-- ===================== state =====================
local alive = true
local conns = {}
local function track(c) conns[#conns + 1] = c return c end
local stats = { casts = 0, shakes = 0, reels = 0, fails = 0, t0 = os.clock(), run_t0 = nil, state = "Idle", sells = 0 }
local reel_gui_ok = false -- reel GUI was closed when this cycle started, so its appearance really means "reel started"
local reel_seen = false -- becomes true once a GUI named *reel* was seen; until then the shake phase is timed instead
local set_running -- assigned below

-- ===================== remotes =====================
local packages = RS:FindFirstChild("packages")
local Net = packages and packages:FindFirstChild("Net")
local function net(name) return Net and Net:FindFirstChild(name) or nil end

-- ===================== fishing logic =====================
local function rnd(a, b) return a + (b - a) * math.random() end
-- random value inside [a, b]; cfg.jitter shrinks the spread around the middle
local function human(a, b)
	local mid, half = (a + b) / 2, (b - a) / 2 * (cfg.jitter / 100)
	return mid + (math.random() * 2 - 1) * half
end

local function sleep(t)
	local t0 = os.clock()
	while alive and cfg.auto_fish and os.clock() - t0 < t do task.wait(0.05) end
	return alive and cfg.auto_fish
end

local locked_rod = nil -- name of the rod in use: the game reorders tools after a catch, so "first rod found" could be another one
local function find_rod()
	local ch = player.Character
	if ch then
		for _, t in ipairs(ch:GetChildren()) do
			if t:IsA("Tool") and t.Name:lower():find("rod", 1, true) then locked_rod = t.Name return t end -- the rod in the hands wins (and is remembered)
		end
	end
	local bp = player:FindFirstChild("Backpack")
	local first = nil
	if bp then
		for _, t in ipairs(bp:GetChildren()) do
			if t:IsA("Tool") and t.Name:lower():find("rod", 1, true) then
				if locked_rod and t.Name == locked_rod then return t end
				first = first or t
			end
		end
	end
	if first then locked_rod = first.Name end -- remembered rod not in the bag (renamed / gone): take the first one and remember that
	return first
end

local function ensure_rod()
	local ch = player.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	local rod = find_rod()
	if not (hum and rod) then return nil end
	if rod.Parent ~= ch then
		pcall(function() hum:EquipTool(rod) end)
		task.wait(0.4)
	end
	return rod
end

local reel_hit, reel_miss_t = nil, 0
local function reel_gui()
	if reel_hit and reel_hit.Parent and reel_hit.Enabled then return reel_hit end -- same GUI still on: no scan
	reel_hit = nil
	local now = os.clock()
	if now - reel_miss_t < 0.1 then return nil end -- nothing found a moment ago: don't scan on every poll
	local pg = player:FindFirstChild("PlayerGui")
	if pg then
		for _, g in ipairs(pg:GetChildren()) do
			if g:IsA("ScreenGui") and g.Enabled and g.Name:lower():find("reel", 1, true) then reel_hit = g return g end
		end
	end
	reel_miss_t = now
	return nil
end
local function reel_ui_active() return reel_gui() ~= nil end

-- ---------- the white bar / leftover reel GUI (names from Fisch_ReelUI_dump.txt) ----------
-- ScreenGui "reel" > Frame "bar" (the whole minigame bar) > "playerbar" (the white bar), "fish", "progress" (+ "progress.bar"), "Shine", "modal", "mobile", "pc", "progressspeed"
local REEL_GUI_NAME, REEL_BAR_NAME = "reel", "bar"
local hidden_bar, reel_starts = nil, 0
local cleaned = { destroyed = 0, expect_new = false, bad = 0 }
local function reel_any() -- the reel ScreenGui in ANY state (reel_gui() only sees an enabled one): exact name first, then *reel*
	local pg = player:FindFirstChild("PlayerGui")
	if not pg then return nil end
	local g = pg:FindFirstChild(REEL_GUI_NAME)
	if g and g:IsA("ScreenGui") then return g end
	for _, c in ipairs(pg:GetChildren()) do
		if c:IsA("ScreenGui") and c.Name:lower():find("reel", 1, true) then return c end
	end
	return nil
end
local function restore_white_bar() -- the bar must be visible again for the next reel (a deleted GUI is simply rebuilt by the game)
	if hidden_bar and hidden_bar.Parent then pcall(function() hidden_bar.Visible = true end) end
	hidden_bar = nil
end

-- PlayerGui.resourcesBillboard.container: stays on screen after a catch. Deleted when the catch is done (Finish sent), see the v39 note.
local function post_catch_clean()
	if not cfg.hide_bar then return end
	task.spawn(function()
		local t0 = os.clock()
		repeat
			local pg = player:FindFirstChild("PlayerGui")
			local r = pg and pg:FindFirstChild("resourcesBillboard")
			local c = r and r:FindFirstChild("container")
			if c then
				pcall(function() c:Destroy() end)
				stats.state = "Đã xóa resourcesBillboard.container"
			end
			task.wait(0.2)
		until not alive or os.clock() - t0 > 3
	end)
end
local function schedule_bar_hide() -- not blocking: the next cast goes on; skipped if a new reel started meanwhile
	if not cfg.hide_bar then return end
	local mark = reel_starts
	task.spawn(function()
		local t0 = os.clock()
		while alive and reel_starts == mark and os.clock() - t0 < cfg.hide_bar_delay do task.wait(0.1) end
		local t1, deleted = os.clock(), false
		repeat
			if not (alive and reel_starts == mark) then return end
			local g2 = reel_any()
			if g2 then
				pcall(function() g2:Destroy() end)
				deleted = true
				hidden_bar = nil
				stats.state = "Đã xóa GUI thanh trắng"
			end
			task.wait(0.25)
		until os.clock() - t1 > 2
		if deleted then
			cleaned.destroyed = cleaned.destroyed + 1
			cleaned.expect_new = true
		end
	end)
end
-- keeps the fish inside the white bar: hold -> bar moves one way, release -> it drifts back (polarity is measured, not assumed)
local function start_bar_control()
	local info = {}
	local VIM = nil
	pcall(function() VIM = game:GetService("VirtualInputManager") end)
	if not VIM then info.msg = "Không có VirtualInputManager" return function() end, info end
	local held = false
	local function press(down)
		if down == held then return end
		held = down
		local cam = workspace.CurrentCamera
		if not cam then return end
		local v = cam.ViewportSize
		local x, y = v.X * 0.92, v.Y * 0.40 -- right edge, clear of our menu, the thumbstick and the fishing button
		pcall(function() VIM:SendMouseButtonEvent(x, y, 0, down, game, 0) end)
		if UIS.TouchEnabled then pcall(function() VIM:SendTouchEvent(1, down and 0 or 2, x, y) end) end
	end
	local sign, calibrated, cal_t0, cal_x0 = 1, false, nil, nil
	local prev_x, vel, hold_t0, hold_err0 = nil, 0, nil, nil
	local g_c, pb_c, fish_c = nil, nil, nil
	local conn = RunService.Heartbeat:Connect(function(dt)
		local g = reel_gui()
		if not g then press(false) pb_c, fish_c, g_c = nil, nil, nil return end
		if g ~= g_c or not (pb_c and pb_c.Parent and fish_c and fish_c.Parent) then
			g_c, pb_c, fish_c = g, g:FindFirstChild("playerbar", true), g:FindFirstChild("fish", true)
		end
		local pb, fish = pb_c, fish_c
		if not (pb and fish and pb:IsA("GuiObject") and fish:IsA("GuiObject")) then return end
		local now = os.clock()
		local bx = pb.AbsolutePosition.X + pb.AbsoluteSize.X / 2
		local fx = fish.AbsolutePosition.X + fish.AbsoluteSize.X / 2
		if prev_x then vel = vel * 0.8 + ((bx - prev_x) / math.max(dt, 1 / 240)) * 0.2 end
		prev_x = bx
		if not calibrated then
			if not cal_t0 then
				cal_t0, cal_x0 = now, bx
				press(true)
			elseif now - cal_t0 >= 0.35 then
				press(false)
				local dx = bx - cal_x0
				if math.abs(dx) >= 1.5 then sign = dx > 0 and 1 or -1 info.msg = (sign == 1) and "bấm = sang phải" or "bấm = sang trái"
				else info.msg = "chưa đo được chiều bấm (giả định bấm = sang phải)" end
				calibrated = true
			end
			return
		end
		local err_raw = fx - bx
		info.err = err_raw
		local dz = math.max(4, pb.AbsoluteSize.X * 0.08)
		local err = (fx - (bx + vel * 0.10)) * sign
		if err > dz then
			if not held then hold_t0, hold_err0 = now, math.abs(err_raw) end
			press(true)
		elseif err < -dz then
			press(false)
			hold_t0 = nil
		end
		-- pressed for a while and the fish got farther away: the direction was wrong, flip it
		if held and hold_t0 and now - hold_t0 > 0.8 and math.abs(err_raw) > hold_err0 + 10 then
			sign = -sign
			hold_t0, hold_err0 = now, math.abs(err_raw)
			info.msg = "đã đảo chiều bấm"
		end
	end)
	return function() conn:Disconnect() press(false) end, info
end

-- ---------- fish icon pinned to the middle of the bar (v40) ----------
-- Runs after the game's own GUI code (last render priority) and only moves the X position of "fish" so its centre = the centre of its parent bar.
if FISH_CENTER then
	local pin_gui, pin_fish = nil, nil
	pcall(function()
		RunService:BindToRenderStep("FA_fish_center", Enum.RenderPriority.Last.Value, function()
			if not alive then return end
			local g = reel_gui()
			if not g then pin_gui, pin_fish = nil, nil return end
			if g ~= pin_gui or not (pin_fish and pin_fish.Parent) then
				pin_gui, pin_fish = g, g:FindFirstChild("fish", true)
			end
			local f = pin_fish
			local p = f and f.Parent
			if not (f and f:IsA("GuiObject") and p and p:IsA("GuiObject")) then return end
			local pw = p.AbsoluteSize.X
			if pw <= 0 then return end
			local pos = f.Position
			f.Position = UDim2.new(0.5 - f.AnchorPoint.X * f.AbsoluteSize.X / pw, 0, pos.Y.Scale, pos.Y.Offset)
		end)
	end)
end

-- ---------- sell all fish to the merchant NPC ----------
local MERCHANT_NAME, MERCHANT_UID = "Marc Merchant", "merchant_moosewood" -- from the spy (Moosewood)
local function find_merchant()
	local w = workspace:FindFirstChild("world")
	local npcs = w and w:FindFirstChild("npcs")
	local merchants = npcs and npcs:FindFirstChild("Merchants")
	return merchants and merchants:FindFirstChild(MERCHANT_NAME) or nil
end
local function sell_all()
	local events = RS:FindFirstChild("events")
	local sell = events and events:FindFirstChild("SellAll")
	if not sell then stats.state = "Thiếu remote SellAll" return false end
	local npc = find_merchant()
	if not npc then stats.state = "Không thấy NPC " .. MERCHANT_NAME .. " (đến gần Moosewood?)" return false end
	local desc = npc:FindFirstChild("description")
	local idle = desc and desc:FindFirstChild("idle")
	local ok, res = pcall(function()
		return sell:InvokeServer({ attr = { NpcType = "Merchant", UID = MERCHANT_UID }, uid = MERCHANT_UID, idle = idle, tags = { "NewNpc" }, npc = npc, voice = 12 })
	end)
	if ok then
		stats.sells = stats.sells + 1
		stats.state = "Đã gửi bán cá (server trả: " .. tostring(res) .. ")"
	else
		stats.state = "Bán cá lỗi"
	end
	return ok
end

local function fail(msg)
	stats.fails = stats.fails + 1
	stats.state = msg
	if stats.fails >= 5 then
		stats.state = msg .. " (5 failures in a row: stopped)"
		set_running(false)
	end
end

local function one_cycle()
	-- 1. rod
	stats.state = "Đang cầm cần"
	if cfg.auto_equip and not ensure_rod() then
		stats.state = "Không thấy cần câu trong túi"
		return sleep(2)
	end
	reel_gui_ok = not reel_ui_active() -- a reel GUI already open while idle can't be used to detect the reel start
	-- 2. cast
	if cfg.auto_cast then
		local cast = net("RF/FishingRod/Cast")
		if not cast then fail("Thiếu remote Cast") return false end
		stats.state = "Quăng cần"
		local power = math.floor(rnd(cfg.cast_min, cfg.cast_max) * 10 + 0.5) / 10
		local ok = pcall(function() return cast:InvokeServer(power, true) end)
		stats.casts = stats.casts + 1
		if not ok then fail("Cast lỗi") return sleep(2) end
		stats.fails = 0
	end
	if not sleep(human(2.2, 2.7)) then return false end
	-- 3. shake until the reel starts
	local shake = net("RE/LureShake/Shake")
	local target = math.random(5, 9)
	local done, t_start = 0, os.clock()
	local saw_gui = false
	while alive and cfg.auto_fish do
		if reel_gui_ok and reel_ui_active() then reel_seen = true saw_gui = true break end
		if done >= target and not (reel_seen and reel_gui_ok) then break end -- reel GUI name unknown/unreliable: fall back to the observed 5-9 shakes
		if os.clock() - t_start > 25 then break end
		if cfg.auto_shake and shake then
			stats.state = "Shake " .. (done + 1)
			shake:FireServer()
			stats.shakes = stats.shakes + 1
			done = done + 1
		end
		local gap, t1 = math.max(cfg.shake_gap, 0.2), os.clock()
		while os.clock() - t1 < gap do
			if not (alive and cfg.auto_fish) then return false end
			if reel_gui_ok and reel_ui_active() then break end -- reel started: don't wait for the next shake slot
			task.wait(0.05)
		end
	end
	-- 4. reel
	reel_starts = reel_starts + 1
	restore_white_bar() -- the bar must be visible again for this reel
	if cleaned.expect_new then -- the last reel GUI was deleted: the game should have built a new one for this reel
		cleaned.expect_new = false
		if saw_gui or reel_ui_active() then
			cleaned.bad = 0
		else
			cleaned.bad = cleaned.bad + 1
			if cleaned.bad >= 2 then
				cfg.hide_bar = false
				save_config()
				stats.state = "Game không tạo lại GUI reel sau khi xóa: đã tắt tính năng xóa GUI"
			end
		end
	end
	if cfg.auto_reel then
		-- Finish after cfg.finish_delay (fixed); the bar is steered meanwhile when cfg.auto_bar is on
		local finish = net("RE/Reel/Finish")
		if not finish then fail("Thiếu remote Reel/Finish") return false end
		local function send_finish()
			local ok = pcall(function() finish:FireServer({ e = 100 + rnd(0.20, 0.35), p = false, d = { SlashCount = 0 }, l = {} }) end)
			stats.state = ok and "Đã gửi Finish lên server" or "Gửi Finish lỗi"
			if ok then post_catch_clean() end
		end
		local delay = cfg.finish_delay
		stats.state = string.format("Gửi Finish sau %.1fs", delay)
		local was_open = reel_gui_ok and reel_ui_active()
		local stop_ctl, ctl = function() end, {}
		if cfg.auto_bar then stop_ctl, ctl = start_bar_control() end
		local t_wait, gone_since = os.clock(), nil
		while os.clock() - t_wait < delay do
			if not (alive and cfg.auto_fish) then stop_ctl() return false end
			if ctl.err then stats.state = string.format("Giữ thanh: lệch %d px (%s)", math.floor(ctl.err + 0.5), ctl.msg or "") end
			if was_open and not reel_ui_active() then
				gone_since = gone_since or os.clock()
				if os.clock() - gone_since > 0.3 then break end -- closed for 0.3s straight: not a flicker
			else
				gone_since = nil
			end
			task.wait(0.05)
		end
		if gone_since and os.clock() - gone_since > 0.3 and not reel_ui_active() then
			stop_ctl()
			stats.state = "Cá đứt cần trước Finish, quăng lại"
			schedule_bar_hide() -- a leftover white bar (if any) is cleaned up too
			return sleep(0.5)
		end
		local detect = reel_gui_ok and reel_ui_active()
		stop_ctl()
		send_finish()
		stats.reels = stats.reels + 1
		-- give the game time to close its own GUI (reel GUI closing = done; without detection just wait 1.5s)
		local t0 = os.clock()
		while os.clock() - t0 < (detect and 3 or 1.5) do
			if not (alive and cfg.auto_fish) then return false end
			if detect and not reel_ui_active() then break end
			task.wait(0.05)
		end
		-- rejected Finish (GUI frozen): send it again at the marks of the game's own Finish (10s, 17s after the reel start) until the GUI closes
		if detect and reel_ui_active() then
			for _, mark in ipairs({ 10.0, 17.0 }) do
				stats.state = string.format("Finish bị từ chối, gửi lại ở giây %.0f", mark)
				while os.clock() - t_wait < mark and reel_ui_active() do
					if not (alive and cfg.auto_fish) then return false end
					task.wait(0.05)
				end
				if not reel_ui_active() then break end
				send_finish()
				local t1 = os.clock()
				while os.clock() - t1 < 3 and reel_ui_active() do
					if not (alive and cfg.auto_fish) then return false end
					task.wait(0.05)
				end
				if not reel_ui_active() then break end
			end
		end
		schedule_bar_hide()
	elseif cfg.auto_bar then
		-- Finish is OFF: steer the bar until the game closes the reel GUI itself (max 45s; it ends the reel when its progress is full)
		local stop_ctl, ctl = start_bar_control()
		stats.state = "Giữ thanh theo cá (game tự kết thúc)"
		local t0, seen, gone_since = os.clock(), false, nil
		while os.clock() - t0 < 45 do
			if not (alive and cfg.auto_fish) then stop_ctl() return false end
			if reel_ui_active() then
				seen, gone_since = true, nil
			else
				gone_since = gone_since or os.clock()
				if (seen and os.clock() - gone_since > 0.3) or (not seen and os.clock() - t0 > 3) then break end
			end
			if ctl.err then stats.state = string.format("Giữ thanh: lệch %d px (%s)", math.floor(ctl.err + 0.5), ctl.msg or "") end
			task.wait(0.05)
		end
		stop_ctl()
		if seen then
			stats.reels = stats.reels + 1
			post_catch_clean() -- Finish is off: the game ended the reel itself, same clean-up
		end
		schedule_bar_hide()
	end
	stats.state = "Nhặt cá"
	return sleep(cfg.pick_wait)
end

local function main_loop()
	local work_started = os.clock()
	local last_sold = stats.reels
	local work_len = cfg.work_min * 60 * rnd(0.8, 1.2)
	while alive and cfg.auto_fish do
		one_cycle()
		if cfg.auto_sell and cfg.sell_every > 0 and stats.reels - last_sold >= cfg.sell_every then
			last_sold = stats.reels
			sell_all()
		end
		if cfg.stop_after > 0 and stats.reels >= cfg.stop_after then
			stats.state = "Đã đủ số cá, dừng"
			set_running(false)
			break
		end
		if cfg.breaks and os.clock() - work_started > work_len and cfg.auto_fish then
			local rest = cfg.rest_min * 60 * rnd(0.8, 1.2)
			local t0 = os.clock()
			while alive and cfg.auto_fish and os.clock() - t0 < rest do
				stats.state = string.format("Nghỉ giải lao (%.0fs)", rest - (os.clock() - t0))
				task.wait(0.5)
			end
			work_started, work_len = os.clock(), cfg.work_min * 60 * rnd(0.8, 1.2)
		end
		task.wait(0.05)
	end
	if alive then stats.state = "Đã tắt" end
end

local loop_running = false
set_running = function(v)
	cfg.auto_fish = v and true or false
	if cfg.auto_fish then
		stats.fails = 0
		stats.run_t0 = stats.run_t0 or os.clock()
		if not loop_running then
			loop_running = true
			task.spawn(function()
				local ok, err = pcall(main_loop)
				loop_running = false
				if not ok then stats.state = "Lỗi: " .. tostring(err) cfg.auto_fish = false end
			end)
		end
	end
end
print("[FishAuto] logic ready")

-- ===================== UI =====================
-- Style taken from the Banana Cat Hub screenshot: dark panels, banana-yellow accent, check-box rows, a section list with a search box on the left,
-- page title on top of the content. The helper functions (add_tab / add_section / add_toggle / add_slider / add_status / add_info / add_button)
-- keep their old signatures, so the tab code below does not change.
local C = {
	bg = Color3.fromRGB(20, 20, 23), panel = Color3.fromRGB(30, 30, 35), panel2 = Color3.fromRGB(44, 44, 50), off = Color3.fromRGB(66, 66, 74),
	accent = Color3.fromRGB(247, 181, 0), accent2 = Color3.fromRGB(255, 214, 92), red = Color3.fromRGB(205, 62, 62),
	text = Color3.fromRGB(236, 236, 240), dim = Color3.fromRGB(152, 152, 162), ink = Color3.fromRGB(26, 22, 6),
}
local RAINBOW = ColorSequence.new({
	ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)), ColorSequenceKeypoint.new(0.17, Color3.fromRGB(255, 165, 0)),
	ColorSequenceKeypoint.new(0.33, Color3.fromRGB(255, 255, 0)), ColorSequenceKeypoint.new(0.5, Color3.fromRGB(0, 255, 0)),
	ColorSequenceKeypoint.new(0.67, Color3.fromRGB(0, 170, 255)), ColorSequenceKeypoint.new(0.83, Color3.fromRGB(140, 60, 255)),
	ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0)),
})

local function new(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end
local function corner(o, r) return new("UICorner", { CornerRadius = UDim.new(0, r) }, o) end
local function label(parent, text, size, color, font, xalign)
	return new("TextLabel", { BackgroundTransparency = 1, Text = text, TextSize = size, TextColor3 = color or C.text, Font = font or Enum.Font.Gotham, TextXAlignment = xalign or Enum.TextXAlignment.Left }, parent)
end

local gui = Instance.new("ScreenGui")
gui.Name = "FA_" .. tostring(math.random(100000, 999999))
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
local parent_name = "none"
do
	local getters = {
		{ "gethui", function() return gethui() end },
		{ "CoreGui", function() return game:GetService("CoreGui") end },
		{ "PlayerGui", function() return player:WaitForChild("PlayerGui", 5) end },
	}
	local order = {}
	for _, g in ipairs(getters) do if g[1] == FORCE_PARENT then order[#order + 1] = g end end
	for _, g in ipairs(getters) do if g[1] ~= FORCE_PARENT then order[#order + 1] = g end end
	for _, g in ipairs(order) do
		if parent_name == "none" then
			local ok = pcall(function() gui.Parent = g[2]() end)
			if ok and gui.Parent then parent_name = g[1] end
		end
	end
end
print("[FishAuto] UI parent: " .. parent_name)

-- strokes: a thin static colour by default; with "Viền cầu vồng" on they become a rotating rainbow
local UIFX = { grads = {} }
local function rainbow_stroke(inst, thickness, off_color)
	local st_ = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = thickness }, inst)
	local g = new("UIGradient", { Color = RAINBOW }, st_)
	UIFX.grads[#UIFX.grads + 1] = { grad = g, stroke = st_, off = off_color or C.accent }
	return st_
end

-- loading screen: 1% -> 100% while the menu is built; the menu itself is shown at 100%
-- (v35: the bar is driven by a plain loop, not RenderStepped, and every step waits at most 3s)
local loader = { target = 1, shown = 1, text = "Đang khởi tạo", run = true, finished = false }
do
	local card = new("Frame", { Size = UDim2.fromOffset(300, 104), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), BackgroundColor3 = C.bg, BorderSizePixel = 0, ZIndex = 100 }, gui)
	corner(card, 10)
	rainbow_stroke(card, 1.5, C.accent)
	local sc = new("UIScale", { Scale = 1 }, card)
	local lt1 = label(card, "KHÁNH SCRIPT FISH", 15, C.accent, Enum.Font.GothamBold, Enum.TextXAlignment.Center)
	lt1.Size, lt1.Position, lt1.ZIndex = UDim2.new(1, 0, 0, 22), UDim2.fromOffset(0, 10), 101
	local lt2 = label(card, "by Khánh Script", 11, C.dim, Enum.Font.GothamMedium, Enum.TextXAlignment.Center)
	lt2.Size, lt2.Position, lt2.ZIndex = UDim2.new(1, 0, 0, 16), UDim2.fromOffset(0, 32), 101
	local pct = label(card, "", 12, C.text, Enum.Font.GothamMedium, Enum.TextXAlignment.Center)
	pct.Size, pct.Position, pct.ZIndex = UDim2.new(1, 0, 0, 16), UDim2.fromOffset(0, 56), 101
	local bar = new("Frame", { Size = UDim2.new(1, -40, 0, 8), Position = UDim2.new(0, 20, 0, 82), BackgroundColor3 = C.panel2, BorderSizePixel = 0, ZIndex = 101 }, card)
	corner(bar, 4)
	local fill = new("Frame", { Size = UDim2.fromScale(0.01, 1), BackgroundColor3 = C.accent, BorderSizePixel = 0, ZIndex = 102 }, bar)
	corner(fill, 4)
	task.spawn(function()
		local last = os.clock()
		while loader.run and alive do
			local now = os.clock()
			local dt = now - last
			last = now
			if loader.shown < loader.target then loader.shown = math.min(loader.target, loader.shown + dt * 80) end
			pcall(function()
				fill.Size = UDim2.fromScale(math.clamp(loader.shown / 100, 0.01, 1), 1)
				pct.Text = string.format("%s... %d%%", loader.text, math.floor(loader.shown))
			end)
			task.wait()
		end
	end)
	loader.card, loader.scale = card, sc
end
local function loader_set(target, text) -- waits until the bar has caught up (max 3s), so every step is really drawn
	loader.target, loader.text = target, text or loader.text
	local t0 = os.clock()
	while alive and loader.shown < loader.target - 0.5 and os.clock() - t0 < 3 do task.wait() end
	print("[FishAuto] " .. tostring(loader.text) .. " (" .. tostring(target) .. "%)")
end

local W, H = 640, 360
local main = new("Frame", { Size = UDim2.fromOffset(W, H), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), BackgroundColor3 = C.bg, BorderSizePixel = 0, Active = true, ClipsDescendants = true }, gui)
corner(main, 8)
rainbow_stroke(main, 1.5, Color3.fromRGB(72, 72, 80))
main.Visible = false -- shown when the loading screen reaches 100%
local function loader_done()
	loader_set(100, "Hoàn tất")
	task.wait(0.15)
	loader.run = false
	if loader.card then
		pcall(function() TweenService:Create(loader.scale, TweenInfo.new(0.25), { Scale = 0 }):Play() end)
		task.wait(0.28)
		pcall(function() loader.card:Destroy() end)
		loader.card = nil
	end
	loader.finished = true
	main.Visible = true
	print("[FishAuto] menu visible")
end
-- watchdog: whatever happens above, the menu is shown after 8s
task.delay(8, function()
	if alive and not loader.finished then
		loader.run, loader.finished = false, true
		if loader.card then pcall(function() loader.card:Destroy() end) loader.card = nil end
		main.Visible = true
		print("[FishAuto] watchdog: menu forced visible (the build was slower than 8s or stuck, see the red banner / console)")
	end
end)
loader_set(12, "Dựng khung menu")
local function toast(text, secs) -- banner at the top: slides in, stays secs seconds, slides out
	local card = new("Frame", { Size = UDim2.fromOffset(340, 44), AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, -60), BackgroundColor3 = C.bg, BorderSizePixel = 0, ZIndex = 120 }, gui)
	corner(card, 8)
	rainbow_stroke(card, 1.5, C.accent)
	local l = label(card, text, 14, C.accent, Enum.Font.GothamBold, Enum.TextXAlignment.Center)
	l.Size, l.Position, l.ZIndex = UDim2.new(1, -16, 1, 0), UDim2.fromOffset(8, 0), 121
	pcall(function() TweenService:Create(card, TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Position = UDim2.new(0.5, 0, 0, 24) }):Play() end)
	task.delay(secs or 4, function()
		if not card.Parent then return end
		pcall(function() TweenService:Create(card, TweenInfo.new(0.3), { Position = UDim2.new(0.5, 0, 0, -60) }):Play() end)
		task.wait(0.35)
		pcall(function() card:Destroy() end)
	end)
end
local scale = new("UIScale", {}, main)
do
	local cam = workspace.CurrentCamera
	if cam then scale.Scale = math.clamp(math.min(cam.ViewportSize.X / (W + 40), cam.ViewportSize.Y / (H + 40)), 0.55, 1) end
end
local bg_img = new("ImageLabel", { Name = "BG", BackgroundTransparency = 1, Image = UI_BG_ID, ImageTransparency = 0.5, ScaleType = Enum.ScaleType.Crop, Size = UDim2.fromScale(1, 1), ZIndex = 0 }, main)
corner(bg_img, 8)
local bg_shade = new("Frame", { BackgroundColor3 = Color3.fromRGB(14, 14, 16), BackgroundTransparency = 0.12, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1), ZIndex = 0 }, main)
corner(bg_shade, 8)

-- title bar
local top = new("Frame", { Size = UDim2.new(1, 0, 0, 38), BackgroundColor3 = C.bg, BackgroundTransparency = 0.3, BorderSizePixel = 0 }, main)
UIFX.line = new("Frame", { Size = UDim2.new(1, 0, 0, 1), Position = UDim2.new(0, 0, 1, -1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, top)
UIFX.line_g = new("UIGradient", { Color = RAINBOW }, UIFX.line)
local title_row = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -110, 1, 0), Position = UDim2.fromOffset(12, 0), ClipsDescendants = true }, top)
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, VerticalAlignment = Enum.VerticalAlignment.Center, Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, title_row)
local logo = new("ImageLabel", { Image = UI_IMAGE_ID, BackgroundColor3 = C.panel, Size = UDim2.fromOffset(24, 24), ScaleType = Enum.ScaleType.Crop, LayoutOrder = 0 }, title_row)
corner(logo, 12)
rainbow_stroke(logo, 1.5, C.accent)
local t1 = label(title_row, "KHÁNH SCRIPT FISH (BETA)", 14, C.accent, Enum.Font.GothamBold)
t1.AutomaticSize, t1.Size, t1.LayoutOrder = Enum.AutomaticSize.X, UDim2.fromOffset(0, 20), 1
local t1b = label(title_row, "by Khánh Script", 10, C.dim, Enum.Font.GothamMedium)
t1b.AutomaticSize, t1b.Size, t1b.LayoutOrder = Enum.AutomaticSize.X, UDim2.fromOffset(0, 20), 2
local t2 = label(title_row, "F = bật/tắt  |  RShift = menu", 10, C.dim)
t2.AutomaticSize, t2.Size, t2.LayoutOrder = Enum.AutomaticSize.X, UDim2.fromOffset(0, 20), 3
local function top_btn(text, x, color)
	return new("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 15, TextColor3 = color or C.text, BackgroundTransparency = 1, Size = UDim2.fromOffset(34, 38), Position = UDim2.new(1, x, 0, 0), AutoButtonColor = false }, top)
end
local btn_close, btn_min = top_btn("X", -36), top_btn("-", -70)

do
	local dragging, drag_start, start_pos = false, nil, nil
	track(top.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
			dragging, drag_start, start_pos = true, i.Position, main.Position
		end
	end))
	track(UIS.InputChanged:Connect(function(i)
		if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
			local d = (i.Position - drag_start) / scale.Scale
			main.Position = UDim2.new(start_pos.X.Scale, start_pos.X.Offset + d.X, start_pos.Y.Scale, start_pos.Y.Offset + d.Y)
		end
	end))
	track(UIS.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragging = false end
	end))
end

-- body: left = search box + section list, right = page title + page
local body = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, -38), Position = UDim2.fromOffset(0, 38), ClipsDescendants = true }, main)
local search_holder = new("Frame", { Size = UDim2.fromOffset(150, 28), Position = UDim2.fromOffset(8, 8), BackgroundColor3 = C.panel2, BackgroundTransparency = 0.1, BorderSizePixel = 0 }, body)
corner(search_holder, 6)
local search_box = new("TextBox", { Text = "", PlaceholderText = "Tìm mục hoặc chức năng", PlaceholderColor3 = C.dim, Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = C.text, ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left, BackgroundTransparency = 1, Size = UDim2.new(1, -16, 1, 0), Position = UDim2.fromOffset(10, 0) }, search_holder)
local side = new("ScrollingFrame", { BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.new(0, 150, 1, -52), Position = UDim2.fromOffset(8, 44), ScrollBarThickness = 2, ScrollBarImageColor3 = C.accent, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, body)
new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, side)
new("Frame", { Size = UDim2.new(0, 1, 1, -16), Position = UDim2.fromOffset(164, 8), BackgroundColor3 = C.off, BackgroundTransparency = 0.4, BorderSizePixel = 0 }, body)
local page_title = label(body, "", 15, C.text, Enum.Font.GothamBold)
page_title.Size, page_title.Position = UDim2.new(1, -190, 0, 26), UDim2.fromOffset(176, 8)
local pages_holder = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -184, 1, -44), Position = UDim2.fromOffset(176, 38) }, body)

local tabs, pages, tab_order, tab_list, page_ids = {}, {}, 0, {}, {}
local search_index = {} -- every row / section label, for the search box
local function select_tab(name)
	for n, page in pairs(pages) do page.Visible = (n == name) end
	for n, info in pairs(tabs) do
		local on = (n == name)
		info.btn.TextColor3 = on and C.text or C.dim
		info.btn.BackgroundTransparency = on and 0.55 or 1
		info.bar.Visible = on
	end
	if name and tabs[name] then page_title.Text = tabs[name].name end
end
local function add_tab(id, text)
	tab_order = tab_order + 1
	local holder = new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, -4, 0, 28), LayoutOrder = tab_order }, side)
	local b = new("TextButton", { Text = text, Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = C.dim, BackgroundColor3 = C.panel2, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), AutoButtonColor = false, TextXAlignment = Enum.TextXAlignment.Left }, holder)
	corner(b, 6)
	new("UIPadding", { PaddingLeft = UDim.new(0, 16) }, b)
	local bar = new("Frame", { Size = UDim2.fromOffset(3, 16), Position = UDim2.new(0, 4, 0.5, -8), BackgroundColor3 = C.accent, BorderSizePixel = 0, Visible = false, ZIndex = 2 }, holder)
	corner(bar, 2)
	local page = new("ScrollingFrame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = C.accent, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = false }, pages_holder)
	new("UIListLayout", { Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder }, page)
	new("UIPadding", { PaddingTop = UDim.new(0, 2), PaddingLeft = UDim.new(0, 2), PaddingRight = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8) }, page)
	tabs[id], pages[id], page_ids[page] = { btn = b, bar = bar, holder = holder, name = text }, page, id
	tab_list[#tab_list + 1] = id
	b.Activated:Connect(function() select_tab(id) end)
	return page
end

-- search: tabs without a match are hidden, rows without a match are hidden, a tab whose NAME matches shows all its rows
local function apply_filter()
	local q = search_box.Text:lower()
	local tab_hit, row_hit = {}, {}
	for id, t in pairs(tabs) do tab_hit[id] = q ~= "" and t.name:lower():find(q, 1, true) ~= nil end
	for _, e in ipairs(search_index) do
		if q ~= "" and e.text:lower():find(q, 1, true) then row_hit[e.id] = true end
	end
	for _, e in ipairs(search_index) do
		if e.section then
			e.frame.Visible = (q == "")
		else
			e.frame.Visible = (q == "") or tab_hit[e.id] or (e.text:lower():find(q, 1, true) ~= nil)
		end
	end
	local current_visible, first_visible = false, nil
	for _, id in ipairs(tab_list) do
		local vis_ = (q == "") or tab_hit[id] or row_hit[id]
		tabs[id].holder.Visible = vis_ and true or false
		if vis_ and not first_visible then first_visible = id end
		if vis_ and pages[id].Visible then current_visible = true end
	end
	if not current_visible and first_visible then select_tab(first_visible) end
end
search_box:GetPropertyChangedSignal("Text"):Connect(apply_filter)

local function reg(page, frame, text, section)
	search_index[#search_index + 1] = { frame = frame, text = tostring(text), id = page_ids[page], section = section }
end
local function make_row(page, h, text)
	local r = new("Frame", { Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = C.panel, BackgroundTransparency = 0.12, BorderSizePixel = 0 }, page)
	corner(r, 6)
	if text then reg(page, r, text, false) end
	return r
end
local function add_section(page, text)
	local l = label(page, text, 12, C.accent2, Enum.Font.GothamBold, Enum.TextXAlignment.Center)
	l.Size, l.AutomaticSize, l.TextWrapped = UDim2.new(1, 0, 0, 22), Enum.AutomaticSize.Y, true
	new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 2) }, l)
	reg(page, l, text, true)
end
-- check box on the right, like the reference menu; returns set(value, silent)
local function add_toggle(page, text, initial, on_change)
	local r = make_row(page, 38, text)
	local l = label(r, text, 12, C.text, Enum.Font.GothamMedium) l.Size, l.Position, l.TextWrapped = UDim2.new(1, -58, 1, 0), UDim2.fromOffset(12, 0), true
	local box = new("TextButton", { Text = "", Size = UDim2.fromOffset(22, 22), Position = UDim2.new(1, -34, 0.5, -11), BackgroundColor3 = C.panel2, AutoButtonColor = false }, r)
	corner(box, 5)
	local stroke = new("UIStroke", { Color = C.off, Thickness = 1.5 }, box)
	local tick = new("TextLabel", { BackgroundTransparency = 1, Text = "✓", Font = Enum.Font.GothamBold, TextSize = 15, TextColor3 = C.ink, Size = UDim2.fromScale(1, 1), Visible = false }, box)
	local value = initial and true or false
	local function paint(v)
		box.BackgroundColor3 = v and C.accent or C.panel2
		stroke.Color = v and C.accent or C.off
		tick.Visible = v
	end
	paint(value)
	local function set(v, silent)
		value = v and true or false
		paint(value)
		if not silent then on_change(value) end
	end
	box.Activated:Connect(function() set(not value) end)
	return set
end
-- label + typed value box on top, track below; dragging or typing both work
local function add_slider(page, text, min, max, step, initial, on_change)
	local r = make_row(page, 54, text)
	local l = label(r, text, 12, C.text, Enum.Font.GothamMedium) l.Size, l.Position, l.TextWrapped = UDim2.new(1, -96, 0, 30), UDim2.fromOffset(12, 2), true
	local val = new("TextBox", { Text = "", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = C.text, BackgroundColor3 = C.panel2, ClearTextOnFocus = true, Size = UDim2.fromOffset(66, 22), Position = UDim2.new(1, -78, 0, 6) }, r)
	corner(val, 5)
	local tr_f = new("Frame", { Size = UDim2.new(1, -24, 0, 5), Position = UDim2.new(0, 12, 1, -14), BackgroundColor3 = C.off, BorderSizePixel = 0 }, r) corner(tr_f, 3)
	local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.accent, BorderSizePixel = 0 }, tr_f) corner(fill, 3)
	local knob = new("Frame", { Size = UDim2.fromOffset(13, 13), BackgroundColor3 = Color3.fromRGB(245, 245, 245), BorderSizePixel = 0, ZIndex = 2 }, tr_f) corner(knob, 7)
	local hit = new("TextButton", { Text = "", BackgroundTransparency = 1, Size = UDim2.new(1, -24, 0, 22), Position = UDim2.new(0, 12, 1, -24) }, r)
	local cur = initial
	local function paint(v)
		cur = v
		local pct = math.clamp((v - min) / (max - min), 0, 1)
		fill.Size, knob.Position, val.Text = UDim2.fromScale(pct, 1), UDim2.new(pct, -6, 0.5, -6), tostring(math.floor(v * 100 + 0.5) / 100)
	end
	local function set(v)
		v = math.clamp(math.floor(v / step + 0.5) * step, min, max)
		v = math.floor(v * 1000 + 0.5) / 1000
		paint(v)
		on_change(v)
	end
	local function apply(x) set(min + math.clamp((x - tr_f.AbsolutePosition.X) / math.max(tr_f.AbsoluteSize.X, 1), 0, 1) * (max - min)) end
	local active = false
	hit.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then active = true apply(i.Position.X) end
	end)
	track(UIS.InputChanged:Connect(function(i)
		if active and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then apply(i.Position.X) end
	end))
	track(UIS.InputEnded:Connect(function(i)
		if active and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
			active = false
			save_config()
		end
	end))
	val.FocusLost:Connect(function()
		local n = tonumber(val.Text)
		if n then
			set(n)
			save_config()
		else
			paint(cur)
		end
	end)
	paint(initial)
end
local function add_status(page, text)
	local r = make_row(page, 28, text)
	local l = label(r, text, 12, C.dim) l.Size, l.Position = UDim2.new(0.5, -12, 1, 0), UDim2.fromOffset(12, 0)
	local v = label(r, "-", 12, C.text, Enum.Font.GothamMedium, Enum.TextXAlignment.Right) v.Size, v.Position = UDim2.new(0.5, -12, 1, 0), UDim2.new(0.5, 0, 0, 0)
	v.TextTruncate = Enum.TextTruncate.AtEnd
	return v
end
local function add_info(page, text)
	local r = make_row(page, 44, text)
	local l = label(r, text, 12, C.text, Enum.Font.GothamBold) l.Size, l.Position = UDim2.new(1, -24, 0, 18), UDim2.fromOffset(12, 5)
	local v = label(r, "-", 11, C.accent, Enum.Font.GothamMedium) v.Size, v.Position = UDim2.new(1, -24, 0, 16), UDim2.fromOffset(12, 24)
	v.TextTruncate = Enum.TextTruncate.AtEnd
	return v
end
-- yellow = main action, dark with a yellow outline = secondary, red = dangerous
local function add_button(page, text, color, on_click)
	local primary = (color == nil or color == C.accent)
	local danger = (color == C.red)
	local b = new("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = primary and C.ink or C.text, BackgroundColor3 = primary and C.accent or (danger and C.red or C.panel2), Size = UDim2.new(1, 0, 0, 32), BorderSizePixel = 0, AutoButtonColor = true }, page)
	corner(b, 6)
	if not primary and not danger then new("UIStroke", { Color = C.accent, Thickness = 1 }, b) end
	reg(page, b, text, false)
	b.Activated:Connect(on_click)
	return b
end

-- v35: defaults, so a tab that failed to build cannot break the live-label loop or the F key
local state_label, set_main_switch = { Text = "" }, function() end
local st = setmetatable({}, { __index = function() return { Text = "" } end })
local apply_theme

local build_errors = {}
local function build_tab(name, fn)
	local ok, err = pcall(fn)
	if not ok then
		build_errors[#build_errors + 1] = name .. ": " .. tostring(err)
		warn("[FishAuto] lỗi khi dựng tab '" .. name .. "': " .. tostring(err))
	end
end

-- ---------- fix lag: client-side only, reversible ----------
local Lighting = game:GetService("Lighting")
local lag = { orig = {}, conn = {}, level = 0, no3d = false }
local function lag_set(inst, prop, value)
	local ok, old = pcall(function() return inst[prop] end)
	if not ok or old == value then return end
	local o = lag.orig[inst]
	if not o then o = {} lag.orig[inst] = o end
	if o[prop] == nil then o[prop] = old end
	pcall(function() inst[prop] = value end)
end
local function lag_inst(d, level)
	if d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam") or d:IsA("Smoke") or d:IsA("Fire") or d:IsA("Sparkles") or d:IsA("PostEffect") then
		lag_set(d, "Enabled", false)
	elseif d:IsA("Atmosphere") then
		lag_set(d, "Density", 0) lag_set(d, "Haze", 0)
	elseif level >= 2 then
		local ch = player.Character
		if d:IsA("BasePart") and not (ch and d:IsDescendantOf(ch)) then
			lag_set(d, "Material", Enum.Material.SmoothPlastic)
			lag_set(d, "CastShadow", false)
			lag_set(d, "Reflectance", 0)
		elseif d:IsA("Decal") or d:IsA("Texture") then
			lag_set(d, "Transparency", 1)
		end
	end
end
local function lag_restore()
	for _, c in ipairs(lag.conn) do pcall(function() c:Disconnect() end) end
	lag.conn, lag.level = {}, 0
	for inst, props in pairs(lag.orig) do
		for prop, old in pairs(props) do pcall(function() inst[prop] = old end) end
	end
	lag.orig = {}
end
local function lag_apply(level)
	lag_restore()
	if level <= 0 then return end
	lag.level = level
	lag_set(Lighting, "GlobalShadows", false)
	lag_set(Lighting, "EnvironmentSpecularScale", 0)
	lag_set(Lighting, "EnvironmentDiffuseScale", 0)
	pcall(function() lag_set(settings().Rendering, "QualityLevel", Enum.QualityLevel.Level01) end)
	local terrain = workspace:FindFirstChildOfClass("Terrain")
	if terrain then
		lag_set(terrain, "WaterWaveSize", 0) lag_set(terrain, "WaterWaveSpeed", 0) lag_set(terrain, "WaterReflectance", 0)
		lag_set(terrain, "Decoration", false)
	end
	for _, root in ipairs({ Lighting, workspace }) do
		lag.conn[#lag.conn + 1] = root.DescendantAdded:Connect(function(d) if lag.level > 0 then lag_inst(d, lag.level) end end)
	end
	local n = 0
	for _, root in ipairs({ Lighting, workspace }) do
		for _, d in ipairs(root:GetDescendants()) do
			if not alive or lag.level ~= level then return end -- switched off or changed while working
			lag_inst(d, level)
			n = n + 1
			if n % 250 == 0 then task.wait() end -- spread the work over frames, no hitch
		end
	end
end
local function lag_level() return cfg.lag_heavy and 2 or (cfg.lag_light and 1 or 0) end
local function lag_fps_apply()
	if type(setfpscap) ~= "function" then return end
	if not lag.fps_orig then
		lag.fps_orig = 60
		if type(getfpscap) == "function" then pcall(function() lag.fps_orig = getfpscap() end) end
	end
	pcall(setfpscap, cfg.lag_fps > 0 and cfg.lag_fps or lag.fps_orig)
end
local function lag_cleanup()
	lag_restore()
	if lag.fps_orig and type(setfpscap) == "function" then pcall(setfpscap, lag.fps_orig) end
	if lag.no3d then pcall(function() RunService:Set3dRenderingEnabled(true) end) lag.no3d = false end
end
if lag_level() > 0 then task.spawn(lag_apply, lag_level()) end
if cfg.lag_fps > 0 then lag_fps_apply() end

-- pin the character while auto fishing + auto cast are on: anchored root, so the cast cannot nudge it (local only)
local pinned_root = nil
track(RunService.Heartbeat:Connect(function()
	if not alive then return end
	local want = cfg.pin_char and cfg.auto_fish and cfg.auto_cast
	local ch = player.Character
	local root = ch and ch:FindFirstChild("HumanoidRootPart")
	if want and root then
		if not root.Anchored then root.Anchored = true pinned_root = root end -- only what we anchored is released later
	elseif pinned_root then
		if pinned_root.Parent then pinned_root.Anchored = false end
		pinned_root = nil
	end
end))
local function pin_cleanup()
	if pinned_root and pinned_root.Parent then pcall(function() pinned_root.Anchored = false end) end
	pinned_root = nil
end

loader_set(24, "Tab Fix lag")
build_tab("Fix lag", function() -- tab: fix lag
	local pg = add_tab("lag", "Fix lag")
	add_section(pg, "Chỉ đổi đồ họa trên máy bạn, không gửi gì lên server")
	add_toggle(pg, "Giảm lag nhẹ (bóng, hiệu ứng, hạt, sóng nước)", cfg.lag_light, function(v) cfg.lag_light = v save_config() task.spawn(lag_apply, lag_level()) end)
	add_toggle(pg, "Giảm lag mạnh (vật liệu nhẵn, ẩn decal)", cfg.lag_heavy, function(v) cfg.lag_heavy = v save_config() task.spawn(lag_apply, lag_level()) end)
	add_slider(pg, "Giới hạn FPS (0 = mặc định)", 0, 60, 5, cfg.lag_fps, function(v) cfg.lag_fps = v lag_fps_apply() end)
	add_toggle(pg, "Tắt hiển thị 3D khi treo máy (không lưu)", false, function(v)
		lag.no3d = v
		pcall(function() RunService:Set3dRenderingEnabled(not v) end)
	end)
end)

-- ---------- visual: movement, client side, reversible ----------
local vis = { speed = false, jump = false, water = false, orig = nil, platform = nil }
local function vis_char()
	local ch = player.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	local root = ch and ch:FindFirstChild("HumanoidRootPart")
	return ch, hum, root
end
local function vis_remember(hum)
	if not vis.orig or vis.orig.hum ~= hum then
		vis.orig = { hum = hum, ws = hum.WalkSpeed, jp = hum.JumpPower, jh = hum.JumpHeight }
	end
end
local function vis_restore(what) -- "speed" | "jump" | nil = both
	local _, hum = vis_char()
	local o = vis.orig
	if not (hum and o and o.hum == hum) then return end
	if what ~= "jump" then pcall(function() hum.WalkSpeed = o.ws end) end
	if what ~= "speed" then pcall(function() hum.JumpPower = o.jp hum.JumpHeight = o.jh end) end
end
local function vis_platform()
	if vis.platform and vis.platform.Parent then return vis.platform end
	local pt = Instance.new("Part")
	pt.Name, pt.Anchored, pt.CanCollide, pt.CanQuery, pt.CanTouch = "FA_water", true, false, false, false
	pt.Transparency, pt.Size, pt.CastShadow = 1, Vector3.new(10, 1, 10), false
	pt.CFrame = CFrame.new(0, -10000, 0)
	pt.Parent = workspace
	vis.platform = pt
	return pt
end
local vis_params = RaycastParams.new()
pcall(function() vis_params.FilterType = Enum.RaycastFilterType.Exclude end)
vis_params.IgnoreWater = false
track(RunService.Heartbeat:Connect(function()
	if not alive then return end
	local ch, hum, root = vis_char()
	if not hum then return end
	if vis.speed or vis.jump then vis_remember(hum) end
	if vis.speed then hum.WalkSpeed = cfg.vis_speed end
	if vis.jump then
		if hum.UseJumpPower then hum.JumpPower = cfg.vis_jump
		else hum.JumpHeight = cfg.vis_jump * cfg.vis_jump / (2 * workspace.Gravity) end
	end
	if vis.water and root then
		local pt = vis_platform()
		vis_params.FilterDescendantsInstances = { ch, pt }
		local hit = workspace:Raycast(root.Position, Vector3.new(0, -25, 0), vis_params)
		if hit and hit.Material == Enum.Material.Water and root.Position.Y > hit.Position.Y - 1 then
			pt.CFrame = CFrame.new(root.Position.X, hit.Position.Y - 0.5, root.Position.Z) -- top face = water surface
			pt.CanCollide = true
		else
			pt.CanCollide = false
		end
	elseif vis.platform and vis.platform.CanCollide then
		vis.platform.CanCollide = false
	end
end))
local function vis_cleanup()
	vis.speed, vis.jump, vis.water = false, false, false
	vis_restore()
	if vis.platform then pcall(function() vis.platform:Destroy() end) vis.platform = nil end
end

-- ---------- fly: client side, the switch is not saved ----------
-- Stick/WASD moves along the camera (looking up + pushing forward climbs), Space = up and LeftShift = down on a keyboard, no input = hover.
local fly = { on = false, hum = nil }
local function fly_stop()
	if fly.hum and fly.hum.Parent then pcall(function() fly.hum.PlatformStand = false end) end
	fly.hum = nil
end
track(RunService.Heartbeat:Connect(function()
	if not alive then return end
	local _, hum, root = vis_char()
	local cam_ = workspace.CurrentCamera
	if not (fly.on and hum and root and cam_) then
		if fly.hum then fly_stop() end
		return
	end
	fly.hum = hum
	hum.PlatformStand = true
	local look, right = cam_.CFrame.LookVector, cam_.CFrame.RightVector
	local flat = Vector3.new(look.X, 0, look.Z)
	local flat_r = Vector3.new(right.X, 0, right.Z)
	local dir = hum.MoveDirection -- world space, horizontal: from the touch stick or WASD
	local move = Vector3.zero
	if dir.Magnitude > 0.05 and flat.Magnitude > 0.01 and flat_r.Magnitude > 0.01 then
		move = look * dir:Dot(flat.Unit) + flat_r.Unit * dir:Dot(flat_r.Unit)
	end
	local up = (UIS:IsKeyDown(Enum.KeyCode.Space) and 1 or 0) - (UIS:IsKeyDown(Enum.KeyCode.LeftShift) and 1 or 0)
	move = move + Vector3.new(0, up, 0)
	root.AssemblyLinearVelocity = move.Magnitude > 0.05 and move.Unit * cfg.fly_speed or Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	if flat.Magnitude > 0.01 then root.CFrame = CFrame.lookAt(root.Position, root.Position + flat) end
end))

loader_set(40, "Tab Visual")
build_tab("Visual", function() -- tab: visual
	local pg = add_tab("visual", "Visual")
	add_section(pg, "Chỉ đổi trên máy bạn, server vẫn thấy tốc độ và vị trí nhân vật")
	add_toggle(pg, "Chạy nhanh", false, function(v) vis.speed = v if not v then vis_restore("speed") end end)
	add_slider(pg, "Tốc độ chạy (mặc định game: 16)", 16, 80, 1, cfg.vis_speed, function(v) cfg.vis_speed = v end)
	add_toggle(pg, "Nhảy cao", false, function(v) vis.jump = v if not v then vis_restore("jump") end end)
	add_slider(pg, "Sức nhảy (mặc định game: 50)", 50, 200, 5, cfg.vis_jump, function(v) cfg.vis_jump = v end)
	add_toggle(pg, "Đứng trên nước", false, function(v) vis.water = v end)
	add_toggle(pg, "Bay (Fly)", false, function(v) fly.on = v end)
	add_slider(pg, "Tốc độ bay", 10, 200, 5, cfg.fly_speed, function(v) cfg.fly_speed = v end)
end)

loader_set(55, "Tab Câu cá")
build_tab("Câu cá", function() -- tab: fishing
	local pg = add_tab("fish", "Câu cá")
	add_section(pg, "Tự động câu")
	state_label = add_info(pg, "Trạng thái")
	set_main_switch = add_toggle(pg, "Bật auto câu  (F)", false, function(v) set_running(v) end)
	add_toggle(pg, "Tự cầm cần câu", cfg.auto_equip, function(v) cfg.auto_equip = v save_config() end)
	add_toggle(pg, "Tự quăng cần", cfg.auto_cast, function(v) cfg.auto_cast = v save_config() end)
	add_toggle(pg, "Ghim nhân vật khi tự quăng cần (không bị nhích)", cfg.pin_char, function(v) cfg.pin_char = v save_config() end)
	add_toggle(pg, "Tự bấm Shake", cfg.auto_shake, function(v) cfg.auto_shake = v save_config() end)
	add_toggle(pg, "Tự giữ thanh trắng theo cá (bấm giả)", cfg.auto_bar, function(v) cfg.auto_bar = v save_config() end)
	add_toggle(pg, "Gửi Finish lên server", cfg.auto_reel, function(v) cfg.auto_reel = v save_config() end)
	add_slider(pg, "Finish sau Shake cuối (giây, cố định)", 1, 20, 0.1, cfg.finish_delay, function(v) cfg.finish_delay = v end)
	add_slider(pg, "Nghỉ sau khi lấy cá (giây)", 0.5, 5, 0.1, cfg.pick_wait, function(v) cfg.pick_wait = v end)
	add_slider(pg, "Bấm Shake cách nhau (giây, cố định)", 0.3, 1.5, 0.01, cfg.shake_gap, function(v) cfg.shake_gap = v end)
	add_section(pg, "Bán cá")
	add_toggle(pg, "Tự bán cá cho NPC (SellAll)", cfg.auto_sell, function(v) cfg.auto_sell = v save_config() end)
	add_slider(pg, "Bán sau mỗi N cá", 5, 100, 5, cfg.sell_every, function(v) cfg.sell_every = v end)
	add_button(pg, "Bán cá ngay", C.panel2, function() task.spawn(sell_all) end)
	add_section(pg, "Quăng cần")
	add_slider(pg, "Lực quăng thấp nhất", 50, 100, 1, cfg.cast_min, function(v) cfg.cast_min = v if cfg.cast_max < v then cfg.cast_max = v end end)
	add_slider(pg, "Lực quăng cao nhất", 50, 100, 1, cfg.cast_max, function(v) cfg.cast_max = v if cfg.cast_min > v then cfg.cast_min = v end end)
end)

loader_set(68, "Tab Anti band")
build_tab("Anti band", function() -- tab: human-like timing
	local pg = add_tab("human", "Anti band")
	add_section(pg, "Giảm rủi ro bị phát hiện")
	add_slider(pg, "Độ ngẫu nhiên thời gian (%)", 0, 100, 5, cfg.jitter, function(v) cfg.jitter = v end)
	add_toggle(pg, "Nghỉ giải lao định kỳ", cfg.breaks, function(v) cfg.breaks = v save_config() end)
	add_slider(pg, "Làm việc (phút)", 5, 90, 1, cfg.work_min, function(v) cfg.work_min = v end)
	add_slider(pg, "Nghỉ (phút)", 1, 15, 1, cfg.rest_min, function(v) cfg.rest_min = v end)
	add_slider(pg, "Dừng sau N cá (0 = không)", 0, 500, 10, cfg.stop_after, function(v) cfg.stop_after = v end)
end)

loader_set(78, "Tab Thống kê")
build_tab("Thống kê", function() -- tab: stats
	local pg = add_tab("stats", "Thống kê")
	add_section(pg, "Phiên này")
	st.casts, st.shakes, st.reels = add_status(pg, "Lần quăng"), add_status(pg, "Lần Shake"), add_status(pg, "Cá đã lấy")
	st.time, st.rate = add_status(pg, "Thời gian chạy"), add_status(pg, "Tốc độ (cá / giờ)")
	add_section(pg, "Remote của game")
	st.r_net, st.r_cast = add_status(pg, "packages.Net"), add_status(pg, "RF/FishingRod/Cast")
	st.r_shake, st.r_finish = add_status(pg, "RE/LureShake/Shake"), add_status(pg, "RE/Reel/Finish")
	st.r_sell = add_status(pg, "events.SellAll")
end)

loader_set(88, "Tab Khác")
build_tab("Khác", function() -- tab: misc
	local pg = add_tab("misc", "Khác")
	add_section(pg, "Giao diện")
	add_toggle(pg, "Ảnh nền menu", cfg.ui_image, function(v) cfg.ui_image = v if apply_theme then apply_theme() end save_config() end)
	add_toggle(pg, "Viền cầu vồng", cfg.ui_rainbow, function(v) cfg.ui_rainbow = v if apply_theme then apply_theme() end save_config() end)
	add_section(pg, "Thông tin")
	local credit = add_info(pg, "Made by")
	credit.Text = "Khánh Script"
	add_section(pg, "Script")
	add_button(pg, "Gỡ script", C.red, function() env.FishAuto.stop() end)
end)
loader_set(94, "Giao diện")
select_tab(tabs.fish and "fish" or tab_list[1])

-- floating button + theme
local fab = new("ImageButton", { Image = UI_IMAGE_ID, ScaleType = Enum.ScaleType.Crop, BackgroundColor3 = C.accent, Size = UDim2.fromOffset(44, 44), Position = UDim2.new(0, 14, 0.5, -22), ZIndex = 10 }, gui)
corner(fab, 22)
rainbow_stroke(fab, 2, C.accent)
fab.Activated:Connect(function() main.Visible = not main.Visible end)

apply_theme = function()
	local on = cfg.ui_rainbow
	for _, e in ipairs(UIFX.grads) do
		e.grad.Enabled = on
		e.stroke.Color = on and Color3.new(1, 1, 1) or e.off
	end
	UIFX.line_g.Enabled = on
	UIFX.line.BackgroundColor3 = on and Color3.new(1, 1, 1) or C.off
	bg_img.Visible, bg_shade.Visible, logo.Visible = cfg.ui_image, cfg.ui_image, cfg.ui_image
	fab.Image = cfg.ui_image and (UIFX.logo_url or UI_IMAGE_ID) or ""
end
apply_theme()
loader_done()
toast("✓ Kích hoạt menu Khánh Script thành công!", 4)

-- v35: if a tab failed to build, say which one and why (on screen + console + clipboard)
if #build_errors > 0 then
	local msg = table.concat(build_errors, "\n")
	if setclipboard then pcall(setclipboard, msg) end
	local banner = new("TextLabel", { Size = UDim2.fromOffset(440, 96), AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 76), BackgroundColor3 = C.red, BorderSizePixel = 0, Text = "⚠ Một số tab dựng lỗi (đã copy vào clipboard nếu executor hỗ trợ). Gửi dòng này cho người sửa:\n" .. msg:sub(1, 420), TextWrapped = true, TextSize = 11, Font = Enum.Font.Code, TextColor3 = Color3.new(1, 1, 1), TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 130 }, gui)
	corner(banner, 8)
	new("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), PaddingTop = UDim.new(0, 6) }, banner)
	task.delay(40, function() pcall(function() banner:Destroy() end) end)
end

-- a Decal asset id does not draw in an ImageLabel: GetObjects turns it into the Image id it points at (Image ids stay as they are)
local function resolve_image(url)
	local ok, objs = pcall(function() return game:GetObjects(url) end)
	if ok and type(objs) == "table" and objs[1] then
		local o = objs[1]
		local tex = (o:IsA("Decal") or o:IsA("Texture")) and o.Texture or nil
		pcall(function() o:Destroy() end)
		if tex and tex ~= "" then return tex end
	end
	return url
end
task.spawn(function()
	local bg_url, logo_url = resolve_image(UI_BG_ID), resolve_image(UI_IMAGE_ID)
	if not alive then return end
	UIFX.logo_url = logo_url
	bg_img.Image, logo.Image = bg_url, logo_url
	if cfg.ui_image then fab.Image = logo_url end
end)

track(RunService.RenderStepped:Connect(function(dt)
	if not cfg.ui_rainbow then return end
	for _, e in ipairs(UIFX.grads) do e.grad.Rotation = (e.grad.Rotation + dt * 90) % 360 end
	UIFX.line_g.Offset = Vector2.new(math.sin(os.clock() * 0.9) * 0.5, 0)
end))

do
	local minimized = false
	btn_min.Activated:Connect(function()
		minimized = not minimized
		body.Visible = not minimized
		main.Size = UDim2.fromOffset(W, minimized and 38 or H)
	end)
end

-- live labels
task.spawn(function()
	local last_sw = nil
	while alive and gui.Parent do
		pcall(function()
			if last_sw ~= cfg.auto_fish then
				last_sw = cfg.auto_fish
				set_main_switch(cfg.auto_fish, true) -- keeps the switch in sync when the script stops itself (N fish reached, failures)
			end
			state_label.Text = stats.state
			st.casts.Text, st.shakes.Text, st.reels.Text = tostring(stats.casts), tostring(stats.shakes), tostring(stats.reels)
			local run = stats.run_t0 and (os.clock() - stats.run_t0) or 0
			st.time.Text = string.format("%02d:%02d:%02d", math.floor(run / 3600), math.floor(run / 60) % 60, math.floor(run) % 60)
			st.rate.Text = run > 60 and string.format("%.0f", stats.reels / run * 3600) or "-"
			st.r_net.Text = Net and "OK" or "THIẾU"
			st.r_cast.Text = net("RF/FishingRod/Cast") and "OK" or "THIẾU"
			st.r_shake.Text = net("RE/LureShake/Shake") and "OK" or "THIẾU"
			st.r_finish.Text = net("RE/Reel/Finish") and "OK" or "THIẾU"
			local ev = RS:FindFirstChild("events")
			st.r_sell.Text = (ev and ev:FindFirstChild("SellAll")) and "OK" or "THIẾU"
		end)
		task.wait(0.5)
	end
end)

-- keys
track(UIS.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == Enum.KeyCode.RightShift then
		main.Visible = not main.Visible
	elseif input.KeyCode == Enum.KeyCode.F then
		set_running(not cfg.auto_fish)
		set_main_switch(cfg.auto_fish, true)
	end
end))

local function stop()
	if not alive then return end
	alive = false
	cfg.auto_fish = false
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	pcall(lag_cleanup)
	pcall(vis_cleanup)
	pcall(pin_cleanup)
	fly.on = false
	pcall(fly_stop)
	pcall(restore_white_bar)
	pcall(function() RunService:UnbindFromRenderStep("FA_fish_center") end)
	pcall(function() gui:Destroy() end)
end
btn_close.Activated:Connect(stop)
env.FishAuto = { stop = stop }
print("[FishAuto] v41 ready")

end -- __fish_main

-- ===================== run, and make any load error visible =====================
local ok_main, err_main = xpcall(__fish_main, function(e) return tostring(e) .. "\n" .. tostring(debug.traceback()) end)
if not ok_main then
	warn("[FishAuto] LỖI khi khởi động:\n" .. tostring(err_main))
	if setclipboard then pcall(setclipboard, tostring(err_main)) end
	pcall(function()
		local Players_ = game:GetService("Players")
		local g = Instance.new("ScreenGui")
		g.Name, g.ResetOnSpawn, g.DisplayOrder, g.IgnoreGuiInset = "FA_error", false, 1000, true
		local placed = false
		local getters = {
			{ "gethui", function() return gethui() end },
			{ "CoreGui", function() return game:GetService("CoreGui") end },
			{ "PlayerGui", function() return Players_.LocalPlayer:WaitForChild("PlayerGui", 5) end },
		}
		local order = {}
		for _, x in ipairs(getters) do if x[1] == FORCE_PARENT then order[#order + 1] = x end end
		for _, x in ipairs(getters) do if x[1] ~= FORCE_PARENT then order[#order + 1] = x end end
		for _, x in ipairs(order) do
			if not placed then
				local ok = pcall(function() g.Parent = x[2]() end)
				placed = ok and g.Parent ~= nil
			end
		end
		local box = Instance.new("TextLabel")
		box.Size, box.AnchorPoint, box.Position = UDim2.fromOffset(520, 220), Vector2.new(0.5, 0.5), UDim2.fromScale(0.5, 0.5)
		box.BackgroundColor3, box.BorderSizePixel = Color3.fromRGB(150, 30, 30), 0
		box.TextColor3, box.Font, box.TextSize = Color3.new(1, 1, 1), Enum.Font.Code, 12
		box.TextWrapped, box.TextXAlignment, box.TextYAlignment = true, Enum.TextXAlignment.Left, Enum.TextYAlignment.Top
		box.Text = "Khánh Script Fish: LỖI KHI KHỞI ĐỘNG (đã copy vào clipboard nếu executor hỗ trợ):\n\n" .. tostring(err_main):sub(1, 900)
		box.Parent = g
		task.delay(60, function() pcall(function() g:Destroy() end) end)
	end)
end
