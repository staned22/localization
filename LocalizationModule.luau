--!strict

--[==[
	PetVerse Simulator - LocalizationModule (ModuleScript)
	Location: ReplicatedStorage/Localization/LocalizationModule

	PUBLIC CLIENT API (call with ":")
		Localization:Translate(key, parameters?)  -> string   "" when the key is unknown (never the raw key)
		Localization:GetLocale()                  -> string   always a supported locale ("en" until the server sends one)
		Localization:SetLocale(locale)            -> (boolean, string?)   asks the SERVER; active locale changes only after confirmation
		Localization:OnLocaleChanged(callback)    -> () -> ()  disconnect function
		Localization:GetSupportedLocales()        -> { string }  fresh copy

	RULES
		* The server is authoritative: subscribe to LocaleChanged first, then request the initial locale through GetLocale.
		* The client never writes profile data and never changes the locale before the server confirms.
		* Lookup order: active locale -> English -> "" (plus a once-per-key diagnostic warning).
		* Placeholders {Name} are replaced by plain string substitution. Unknown/missing placeholders stay as written.
		* Registering the same callback twice returns the existing disconnect (no duplicate listeners).
		* A callback fires when the locale changes and once when the first server locale arrives (even if it is "en").
		* The module can be required on the server too: Translate/GetLocale work, remote wiring is skipped.

	SetLocale error codes (strings): InvalidLocale, RequestInProgress, RemoteUnavailable, Timeout, InvalidResponse,
	plus the server codes: ServiceUnavailable, PlayerNotReady, PlayerLeaving, SaveFailed.
]==]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

----------------------------------------------------------------------
-- Constants
----------------------------------------------------------------------

local LOG_PREFIX = "[PetVerse Simulator][LocalizationModule]"
local DEFAULT_LOCALE = "en"
local SUPPORTED_LOCALES: { string } = { "en", "ru" }

local REMOTES_FOLDER_NAME = "Remotes"
local SET_LOCALE_NAME = "SetLocale"
local GET_LOCALE_NAME = "GetLocale"
local LOCALE_CHANGED_NAME = "LocaleChanged"

local REMOTE_WAIT_SECONDS = 15 -- per attempt, bounded
local INVOKE_TIMEOUT_SECONDS = 10
local MAX_WARNED_KEYS = 256 -- bounds the "already warned" set

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------

local supportedSet: { [string]: boolean } = {}
for _, code in SUPPORTED_LOCALES do
	supportedSet[code] = true
end

local dictionaries: { [string]: { [string]: string } } = {}
local activeLocale: string = DEFAULT_LOCALE
local initialLocaleReceived = false
local localeRevision = 0
local initialSyncStarted = false

local listeners: { [number]: (string) -> () } = {}
local listenerIds: { [(string) -> ()]: number } = {}
local nextListenerId = 1

local warnedKeys: { [string]: boolean } = {}
local warnedCount = 0

local requestInFlight = false
local connecting = false
local connection: RBXScriptConnection? = nil

local Module = {}

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function warnOnce(id: string, message: string)
	if warnedKeys[id] then
		return
	end
	if warnedCount >= MAX_WARNED_KEYS then
		return -- bounded memory: stop collecting new diagnostics
	end
	warnedKeys[id] = true
	warnedCount += 1
	warn(LOG_PREFIX .. " " .. message)
end

local function loadDictionaries()
	local folder = script.Parent and script.Parent:FindFirstChild("LocalizationData")
	for _, code in SUPPORTED_LOCALES do
		local loaded: { [string]: string } = {}
		local module = if folder then folder:FindFirstChild(code) else nil
		if module == nil or not module:IsA("ModuleScript") then
			warn(`{LOG_PREFIX} dictionary module "{code}" is missing`)
		else
			local ok, result = pcall(require, module)
			if not ok or type(result) ~= "table" then
				warn(`{LOG_PREFIX} dictionary "{code}" failed to load`)
			else
				for key, value in result :: any do
					if type(key) == "string" and type(value) == "string" then
						loaded[key] = value
					end
				end
			end
		end
		dictionaries[code] = loaded
	end
end

-- Plain substitution. gsub keeps the original "{Name}" when the callback returns nil,
-- and the replacement text is never rescanned, so values cannot inject placeholders.
local function substitute(text: string, parameters: any): string
	if type(parameters) ~= "table" or string.find(text, "{", 1, true) == nil then
		return text
	end
	local replaced = string.gsub(text, "{([%w_]+)}", function(name: string): string?
		local value = (parameters :: any)[name]
		local valueType = type(value)
		if valueType == "string" then
			return value
		elseif valueType == "number" then
			if value == math.floor(value) and math.abs(value) < 2 ^ 53 then
				return string.format("%d", value)
			end
			return tostring(value)
		end
		return nil
	end)
	return replaced
end

local function fireListeners(locale: string)
	-- Snapshot ids first so callbacks can disconnect themselves or others safely.
	local ids: { number } = {}
	for id in listeners do
		table.insert(ids, id)
	end
	table.sort(ids)
	for _, id in ids do
		local callback = listeners[id]
		if callback ~= nil then -- skip callbacks disconnected by an earlier callback
			local ok, err = pcall(callback, locale)
			if not ok then
				warn(`{LOG_PREFIX} OnLocaleChanged callback error: {tostring(err)}`)
			end
		end
	end
end

-- Applies a server-confirmed locale. Idempotent: fires listeners on change or on first receipt.
local function applyServerLocale(locale: any)
	if type(locale) ~= "string" or not supportedSet[locale] then
		warnOnce("badlocale", "ignored an unsupported locale from the server")
		return
	end
	local changed = locale ~= activeLocale
	local first = not initialLocaleReceived
	activeLocale = locale
	initialLocaleReceived = true
	localeRevision += 1
	if changed or first then
		fireListeners(locale)
	end
end

local function waitForRemote(name: string, className: string): Instance?
	local remotes = ReplicatedStorage:WaitForChild(REMOTES_FOLDER_NAME, REMOTE_WAIT_SECONDS)
	if remotes == nil or not remotes:IsA("Folder") then
		return nil
	end
	local remote = remotes:WaitForChild(name, REMOTE_WAIT_SECONDS)
	if remote == nil or remote.ClassName ~= className then
		return nil
	end
	return remote
end

-- Runs a RemoteFunction call with a bounded wait. A late reply is ignored.
local function invokeWithTimeout(remote: RemoteFunction, ...: any): (boolean, any)
	local caller = coroutine.running()
	local finished = false
	local callOk = false
	local response: any = nil
	local args = table.pack(...)

	task.spawn(function()
		local ok, result = pcall(function()
			return remote:InvokeServer(table.unpack(args, 1, args.n))
		end)
		if finished then
			return
		end
		finished = true
		callOk, response = ok, result
		task.defer(caller)
	end)

	task.delay(INVOKE_TIMEOUT_SECONDS, function()
		if finished then
			return
		end
		finished = true
		callOk, response = false, "Timeout"
		task.defer(caller)
	end)

	coroutine.yield()
	return callOk, response
end

local function synchronizeInitialLocale()
	if initialSyncStarted or not RunService:IsClient() then
		return
	end
	initialSyncStarted = true
	task.spawn(function()
		local remote = waitForRemote(GET_LOCALE_NAME, "RemoteFunction")
		if remote == nil then
			warn(`{LOG_PREFIX} GetLocale remote is unavailable; initial locale sync could not complete`)
			return
		end

		for attempt = 1, 4 do
			local revisionAtRequest = localeRevision
			local ok, response = invokeWithTimeout(remote :: RemoteFunction)
			if ok and type(response) == "table" then
				local result = response :: { [string]: any }
				if result.Success == true and type(result.Locale) == "string" and supportedSet[result.Locale] then
					-- Do not overwrite a newer LocaleChanged event received while InvokeServer yielded.
					if localeRevision == revisionAtRequest then
						applyServerLocale(result.Locale)
					end
					return
				elseif result.Error ~= "PlayerNotReady" then
					warn(`{LOG_PREFIX} initial locale sync rejected: {tostring(result.Error)}`)
					return
				end
			elseif response == "Timeout" then
				warn(`{LOG_PREFIX} initial locale sync timed out`)
				return
			else
				warn(`{LOG_PREFIX} initial locale sync failed`)
				return
			end

			if attempt < 4 then
				task.wait(0.25)
			end
		end
		warn(`{LOG_PREFIX} initial locale sync stopped: player profile was not ready`)
	end)
end

-- Connects LocaleChanged once, then performs an authoritative initial sync.
local function ensureConnected()
	if connection ~= nil or connecting or not RunService:IsClient() then
		return
	end
	connecting = true
	task.spawn(function()
		local remote = waitForRemote(LOCALE_CHANGED_NAME, "RemoteEvent")
		if remote ~= nil and connection == nil then
			connection = (remote :: RemoteEvent).OnClientEvent:Connect(applyServerLocale)
			synchronizeInitialLocale()
		elseif remote == nil then
			warn(`{LOG_PREFIX} LocaleChanged remote is unavailable; will retry on the next SetLocale call`)
		end
		connecting = false
	end)
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------

function Module:Translate(key: any, parameters: any?): string
	if type(key) ~= "string" then
		warnOnce("badkeytype", "Translate called with a non-string key")
		return ""
	end
	local current = dictionaries[activeLocale]
	local text = if current then current[key] else nil
	if text == nil and activeLocale ~= DEFAULT_LOCALE then
		local fallback = dictionaries[DEFAULT_LOCALE]
		text = if fallback then fallback[key] else nil
	end
	if text == nil then
		warnOnce("missing:" .. key, `missing translation key "{string.sub(key, 1, 64)}"`)
		return "" -- never the raw key
	end
	return substitute(text, parameters)
end

function Module:GetLocale(): string
	return activeLocale
end

function Module:GetSupportedLocales(): { string }
	return table.clone(SUPPORTED_LOCALES)
end

function Module:OnLocaleChanged(callback: any): () -> ()
	if type(callback) ~= "function" then
		error(LOG_PREFIX .. " OnLocaleChanged expects a function", 2)
	end
	local fn = callback :: (string) -> ()
	local existing = listenerIds[fn]
	local id: number
	if existing ~= nil then
		id = existing -- same callback registered again: no duplicate listener
	else
		id = nextListenerId
		nextListenerId += 1
		listeners[id] = fn
		listenerIds[fn] = id
	end
	return function()
		local registered = listeners[id]
		if registered ~= nil then
			listeners[id] = nil
			listenerIds[registered] = nil
		end
	end
end

function Module:SetLocale(locale: any): (boolean, string?)
	if type(locale) ~= "string" or not supportedSet[locale] then
		return false, "InvalidLocale"
	end
	if not RunService:IsClient() then
		return false, "RemoteUnavailable"
	end
	if requestInFlight then
		return false, "RequestInProgress"
	end
	requestInFlight = true
	ensureConnected()

	local remote = waitForRemote(SET_LOCALE_NAME, "RemoteFunction")
	if remote == nil then
		requestInFlight = false
		return false, "RemoteUnavailable"
	end

	-- InvokeServer cannot be cancelled; the helper bounds how long this caller waits.
	local callOk, response = invokeWithTimeout(remote :: RemoteFunction, locale)
	requestInFlight = false

	if not callOk then
		if response == "Timeout" then
			return false, "Timeout"
		end
		warnOnce("invokefail", "SetLocale remote call failed")
		return false, "RemoteUnavailable"
	end
	if type(response) ~= "table" then
		return false, "InvalidResponse"
	end
	local result = response :: { [string]: any }
	if result.Success == true and type(result.Locale) == "string" and supportedSet[result.Locale] then
		applyServerLocale(result.Locale)
		return true, nil
	end
	local errorCode = result.Error
	if type(errorCode) == "string" and #errorCode <= 32 then
		return false, errorCode
	end
	return false, "InvalidResponse"
end

----------------------------------------------------------------------
-- Module initialization (runs once on require)
----------------------------------------------------------------------

loadDictionaries()
ensureConnected()

return Module