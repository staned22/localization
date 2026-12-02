--!strict

--[==[
	PetVerse Simulator - LocalizationService v1.0 (ModuleScript)
	Location: ServerScriptService/Core/LocalizationService

	PURPOSE
		Decides each player's UI language, saves a manual choice and tells the client. No gameplay logic, no UI.

	BOOTSTRAP v1.2.0 CONTRACT
		Initialize(context)  Start()  Shutdown()
		Direct dependencies (ServiceManifest DependsOn): LoggingService, DataService, PlayerService.
		Never calls BindToClose, never edits DataService's template/DataVersion/DataStore.

	REMOTES (existing folder ReplicatedStorage/Remotes; created in Start only if absent)
		SetLocale      RemoteFunction   client -> server request, returns a result table
		GetLocale      RemoteFunction   client -> server request, returns the player's current locale
		LocaleChanged  RemoteEvent      server -> client, FireClient(player, locale)
		An existing object with the right name but wrong class makes Start fail; it is never replaced.
		Remotes are shared and are NOT destroyed on Shutdown.

	LOCALE RULES
		Stored value (Settings.Locale, "en" | "ru") wins. Otherwise Player.LocaleId starting with "ru"
		(case-insensitive) -> "ru", anything else -> "en". Automatic detection is NEVER saved.
		A missing Settings.Locale ("PathNotFound") is normal for new profiles and is not logged as a problem.

	RESULT TABLE (remote and SetPlayerLocale)
		{ Success = true,  Locale = "ru" }
		{ Success = false, Error = "<code>" }
	Error codes:
		ServiceUnavailable  service not running / shutting down / unexpected internal error
		PlayerNotReady      not a Player, or PlayerService does not report the player as ready
		InvalidLocale       not exactly "en" or "ru" (nil, wrong type, extra arguments)
		SaveFailed          DataService:SetData refused the write (previous locale stays active)
		PlayerLeaving       player disconnected or the profile started closing during the request
		RequestInProgress   this player already has a locale save running
	No stack traces or DataService messages are sent to clients (they go to the log only).

	PUBLIC API (":")
		GetPlayerLocale(player)       -> string?   active server-side locale, nil if not assigned yet
		SetPlayerLocale(player, loc)  -> result table (see above)
		GetSupportedLocales()         -> { string }   fresh copy
		IsLocaleSupported(locale)     -> boolean      exact match only
		GetStats()                    -> fresh table (no profile reads, no player data)

	PLAYERSERVICE USAGE (OnPlayerLeaving never touches DataService)
		OnPlayerReady -> subscribe first, then process GetPlayers(true); duplicates are skipped.
		OnPlayerLeaving -> temporary state cleanup only.
]==]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

----------------------------------------------------------------------
-- Constants
----------------------------------------------------------------------

local SERVICE_NAME = "LocalizationService"
local LOGGING_SERVICE = "LoggingService"
local DATA_SERVICE = "DataService"
local PLAYER_SERVICE = "PlayerService"

local REMOTES_FOLDER_NAME = "Remotes"
local SET_LOCALE_REMOTE = "SetLocale"
local GET_LOCALE_REMOTE = "GetLocale"
local LOCALE_CHANGED_REMOTE = "LocaleChanged"
local LOCALIZATION_FOLDER_NAME = "Localization"
local DATA_FOLDER_NAME = "LocalizationData"

local LOCALE_PATH = "Settings.Locale"
local DEFAULT_LOCALE = "en"
local SUPPORTED_LOCALES: { string } = { "en", "ru" }
local MAX_REPORTED_DICTIONARY_PROBLEMS = 20

local E_UNAVAILABLE = "ServiceUnavailable"
local E_NOT_READY = "PlayerNotReady"
local E_INVALID = "InvalidLocale"
local E_SAVE = "SaveFailed"
local E_LEAVING = "PlayerLeaving"
local E_BUSY = "RequestInProgress"

----------------------------------------------------------------------
-- Types and state
----------------------------------------------------------------------

type Result = { Success: boolean, Locale: string?, Error: string? }

-- Created -> Initialized -> Running -> Stopped (final). Stopped is also used after a failed Start.
local phase = "Created"
local shutdownDone = false

local supportedSet: { [string]: boolean } = {}
for _, code in SUPPORTED_LOCALES do
	supportedSet[code] = true
end

local logger: any = nil
local dataService: any = nil
local playerService: any = nil
local lifecycle: any = nil

local setLocaleRemote: RemoteFunction? = nil
local getLocaleRemote: RemoteFunction? = nil
local localeChangedRemote: RemoteEvent? = nil
local disconnectReady: (() -> ())? = nil
local disconnectLeaving: (() -> ())? = nil

local playerLocales: { [Player]: string } = {}
local pendingRequests: { [Player]: { any } } = {} -- value = unique token of the running request
local activeRequests = 0

local Service = {}

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function log(level: string, message: string, data: { [string]: any }?)
	local current = logger
	if current == nil then
		return
	end
	local method = current[level]
	if type(method) ~= "function" then
		return
	end
	pcall(method, current, message, data)
end

local function errorText(value: any): string
	local ok, text = pcall(tostring, value)
	if not ok then
		return "unprintable error"
	end
	return string.sub(text, 1, 200)
end

local function isCancelled(): boolean
	local current = lifecycle
	if current == nil then
		return true
	end
	local ok, cancelled = pcall(current.IsCancelled)
	return not ok or cancelled == true
end

local function isRunning(): boolean
	return phase == "Running" and not isCancelled()
end

local function isPlayerInstance(value: any): boolean
	return typeof(value) == "Instance" and (value :: Instance):IsA("Player")
end

local function isPlayerReady(player: Player): boolean
	local service = playerService
	if service == nil then
		return false
	end
	local ok, ready = pcall(function()
		return service:IsReady(player)
	end)
	return ok and ready == true
end

local function detectLocale(localeId: any): string
	if type(localeId) == "string" and string.sub(string.lower(localeId), 1, 2) == "ru" then
		return "ru"
	end
	return DEFAULT_LOCALE
end

local function failure(code: string): Result
	return { Success = false, Error = code }
end

local function releaseRequest(player: Player, token: { any })
	if pendingRequests[player] == token then
		pendingRequests[player] = nil
		activeRequests -= 1
	end
end

local function fireLocale(player: Player, locale: string)
	local remote = localeChangedRemote
	if remote == nil then
		log("Error", "LocaleChanged remote is unavailable", { UserId = player.UserId })
		return
	end
	local ok, err = pcall(function()
		remote:FireClient(player, locale)
	end)
	if not ok then
		log("Warn", "LocaleChanged delivery failed", { UserId = player.UserId, Error = errorText(err) })
	end
end

local function disconnectAll()
	local ready, leaving = disconnectReady, disconnectLeaving
	disconnectReady, disconnectLeaving = nil, nil
	if ready ~= nil then
		pcall(ready)
	end
	if leaving ~= nil then
		pcall(leaving)
	end
end

----------------------------------------------------------------------
-- Dictionary validation (server side diagnostics)
----------------------------------------------------------------------

local REQUIRED_CATEGORIES: { [string]: boolean } = {
	UI = true,
	Notifications = true,
	Common = true,
	Quests = true,
	Pets = true,
	Economy = true,
	Worlds = true,
	Errors = true,
}

local function extractPlaceholders(value: string): ({ [string]: boolean }?, string?)
	local placeholders: { [string]: boolean } = {}
	local _, openCount = string.gsub(value, "{", "")
	local _, closeCount = string.gsub(value, "}", "")
	local tokenCount = 0

	for name in string.gmatch(value, "{([^{}]*)}") do
		tokenCount += 1
		if not string.match(name, "^[%a][%w_]*$") then
			return nil, "invalid placeholder name"
		end
		placeholders[name] = true
	end

	if openCount ~= closeCount or tokenCount ~= openCount then
		return nil, "unbalanced or malformed placeholder braces"
	end
	return placeholders, nil
end

local function validateDictionaries(): string?
	local root = ReplicatedStorage:FindFirstChild(LOCALIZATION_FOLDER_NAME)
	if root == nil or not root:IsA("Folder") then
		return `ReplicatedStorage/{LOCALIZATION_FOLDER_NAME} is missing or is not a Folder`
	end
	local folder = root:FindFirstChild(DATA_FOLDER_NAME)
	if folder == nil or not folder:IsA("Folder") then
		return `ReplicatedStorage/{LOCALIZATION_FOLDER_NAME}/{DATA_FOLDER_NAME} is missing or is not a Folder`
	end

	-- Load both dictionaries into temporary memory. Nothing is accepted until every check passes.
	local loaded: { [string]: { [string]: any } } = {}
	for _, code in SUPPORTED_LOCALES do
		local module = folder:FindFirstChild(code)
		if module == nil or not module:IsA("ModuleScript") then
			return `dictionary module "{code}" is missing or is not a ModuleScript`
		end
		local ok, result = pcall(require, module)
		if not ok or type(result) ~= "table" then
			return `dictionary module "{code}" failed to load or did not return a table`
		end
		loaded[code] = result :: any
	end

	local problems = 0
	local function report(message: string)
		problems += 1
		if problems <= MAX_REPORTED_DICTIONARY_PROBLEMS then
			log("Error", "Dictionary problem: " .. message, nil)
		end
	end

	for code, dictionary in loaded do
		local categoriesFound: { [string]: boolean } = {}
		for key, value in dictionary do
			if type(key) ~= "string" then
				report(`[{code}] dictionary key is not a string`)
				continue
			end
			local category, name = string.match(key, "^([%a]+)%.([%w_]+)$")
			if category == nil or name == nil or REQUIRED_CATEGORIES[category] ~= true then
				report(`[{code}] invalid translation key "{key}" (expected Category.Key)`)
			else
				categoriesFound[category] = true
			end
			if type(value) ~= "string" then
				report(`[{code}] value of "{key}" is not a string`)
			elseif string.match(value, "^%s*$") ~= nil then
				report(`[{code}] empty translation for "{key}"`)
			else
				local _, placeholderProblem = extractPlaceholders(value)
				if placeholderProblem ~= nil then
					report(`[{code}] "{key}": {placeholderProblem}`)
				end
			end
		end
		for category in REQUIRED_CATEGORIES do
			if categoriesFound[category] ~= true then
				report(`[{code}] required category "{category}" has no translations`)
			end
		end
	end

	local base = loaded[DEFAULT_LOCALE]
	local other = loaded["ru"]
	for key in base do
		if other[key] == nil then
			report(`key "{tostring(key)}" exists in {DEFAULT_LOCALE} but is missing in ru`)
		end
	end
	for key in other do
		if base[key] == nil then
			report(`key "{tostring(key)}" exists in ru but is missing in {DEFAULT_LOCALE}`)
		end
	end

	for key, englishValue in base do
		local russianValue = other[key]
		if type(englishValue) == "string" and type(russianValue) == "string" then
			local englishPlaceholders, englishProblem = extractPlaceholders(englishValue)
			local russianPlaceholders, russianProblem = extractPlaceholders(russianValue)
			if englishProblem == nil and russianProblem == nil and englishPlaceholders ~= nil and russianPlaceholders ~= nil then
				for name in englishPlaceholders do
					if russianPlaceholders[name] ~= true then
						report(`placeholder "{name}" for "{key}" is missing in ru`)
					end
				end
				for name in russianPlaceholders do
					if englishPlaceholders[name] ~= true then
						report(`unexpected placeholder "{name}" for "{key}" in ru`)
					end
				end
			end
		end
	end

	if problems > 0 then
		if problems > MAX_REPORTED_DICTIONARY_PROBLEMS then
			log("Error", "Additional dictionary problems were omitted", { Total = problems })
		end
		return `dictionary validation failed with {problems} problem(s)`
	end

	log("Info", "Dictionaries validated", { Locales = #SUPPORTED_LOCALES })
	return nil
end

----------------------------------------------------------------------
-- Remotes
----------------------------------------------------------------------

local function resolveRemote(folder: Folder, name: string, className: string): Instance
	local existing = folder:FindFirstChild(name)
	if existing ~= nil then
		if existing.ClassName ~= className then
			error(`{SERVICE_NAME}: {REMOTES_FOLDER_NAME}.{name} exists but is a {existing.ClassName}, not a {className}`, 0)
		end
		return existing
	end
	local ok, created = pcall(function(): Instance
		local remote = Instance.new(className)
		remote.Name = name
		remote.Parent = folder
		return remote
	end)
	if not ok then
		error(`{SERVICE_NAME}: failed to create {name}: {errorText(created)}`, 0)
	end
	return created :: Instance
end

----------------------------------------------------------------------
-- Locale assignment and change
----------------------------------------------------------------------

local function assignInitialLocale(player: any)
	if not isRunning() or not isPlayerInstance(player) then
		return
	end
	local target = player :: Player
	if playerLocales[target] ~= nil then
		return -- already processed (snapshot + event overlap)
	end
	if target.Parent ~= Players or not isPlayerReady(target) then
		return
	end

	local locale = DEFAULT_LOCALE
	local ok, stored = dataService:GetData(target, LOCALE_PATH)
	if ok then
		if type(stored) == "string" and supportedSet[stored] then
			locale = stored
		else
			log("Warn", "Stored locale is invalid; using automatic detection", { UserId = target.UserId })
			locale = detectLocale(target.LocaleId)
		end
	else
		-- "PathNotFound" = the player never chose a language: normal, silent.
		local reason = errorText(stored)
		if string.sub(reason, 1, 12) ~= "PathNotFound" then
			log("Warn", "Could not read the saved locale; using automatic detection", {
				UserId = target.UserId,
				Reason = reason,
			})
		end
		locale = detectLocale(target.LocaleId)
	end

	-- GetData is synchronous, but re-check anyway: state may have changed.
	if not isRunning() or target.Parent ~= Players or not isPlayerReady(target) or playerLocales[target] ~= nil then
		return
	end
	playerLocales[target] = locale
	fireLocale(target, locale) -- automatic detection is deliberately not saved
end

local function performChange(player: Player, locale: string, token: { any }): Result
	-- Skip the write when the saved value already equals the request.
	local readOk, stored = dataService:GetData(player, LOCALE_PATH)
	local needsSave = not (readOk and stored == locale)

	if needsSave then
		local saveOk, saveError = dataService:SetData(player, LOCALE_PATH, locale)
		if not isRunning() then
			return failure(E_UNAVAILABLE)
		end
		if player.Parent ~= Players or pendingRequests[player] ~= token then
			return failure(E_LEAVING)
		end
		if not saveOk then
			local reason = errorText(saveError)
			log("Warn", "Saving the locale failed", { UserId = player.UserId, Reason = reason })
			local prefix = string.sub(reason, 1, 14)
			if prefix == "ProfileClosing" or prefix == "ProfileRelease" then
				return failure(E_LEAVING)
			end
			return failure(E_SAVE)
		end
	end

	if not isRunning() then
		return failure(E_UNAVAILABLE)
	end
	if player.Parent ~= Players or pendingRequests[player] ~= token or not isPlayerReady(player) then
		return failure(E_LEAVING)
	end
	playerLocales[player] = locale -- only after a successful save
	fireLocale(player, locale)
	return { Success = true, Locale = locale }
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------

function Service:GetSupportedLocales(): { string }
	return table.clone(SUPPORTED_LOCALES)
end

function Service:IsLocaleSupported(locale: any): boolean
	return type(locale) == "string" and supportedSet[locale] == true
end

function Service:GetPlayerLocale(player: any): string?
	if not isPlayerInstance(player) then
		return nil
	end
	return playerLocales[player :: Player]
end

function Service:SetPlayerLocale(player: any, locale: any): Result
	if not isRunning() then
		return failure(E_UNAVAILABLE)
	end
	if not isPlayerInstance(player) then
		return failure(E_NOT_READY)
	end
	local target = player :: Player
	if target.Parent ~= Players then
		return failure(E_LEAVING)
	end
	if not isPlayerReady(target) then
		return failure(E_NOT_READY)
	end
	if type(locale) ~= "string" or not supportedSet[locale] then
		return failure(E_INVALID)
	end
	if pendingRequests[target] ~= nil then
		return failure(E_BUSY)
	end

	local token: { any } = {}
	pendingRequests[target] = token
	activeRequests += 1

	-- pcall guarantees the lock is released even if something unexpected throws.
	local ok, result = pcall(performChange, target, locale, token)
	releaseRequest(target, token)
	if not ok then
		log("Error", "Unexpected error while changing the locale", { UserId = target.UserId, Error = errorText(result) })
		return failure(E_UNAVAILABLE)
	end
	return result :: Result
end

function Service:GetStats(): { [string]: any }
	local assigned, english, russian = 0, 0, 0
	for _, locale in playerLocales do
		assigned += 1
		if locale == "en" then
			english += 1
		elseif locale == "ru" then
			russian += 1
		end
	end
	return {
		Initialized = phase == "Initialized" or phase == "Running",
		Running = phase == "Running",
		PlayersWithLocale = assigned,
		EnglishPlayers = english,
		RussianPlayers = russian,
		ActiveRequests = activeRequests,
		SupportedLocales = #SUPPORTED_LOCALES,
	}
end

----------------------------------------------------------------------
-- Remote handler
----------------------------------------------------------------------

local function unavailableHandler(): Result
	return failure(E_UNAVAILABLE)
end

local function onGetLocaleInvoke(player: any): Result
	if not isRunning() then
		return failure(E_UNAVAILABLE)
	end
	if not isPlayerInstance(player) then
		return failure(E_NOT_READY)
	end
	local target = player :: Player
	if target.Parent ~= Players then
		return failure(E_LEAVING)
	end
	if not isPlayerReady(target) then
		return failure(E_NOT_READY)
	end
	local locale = playerLocales[target]
	if locale == nil then
		-- A ready player can be initialized lazily if the initial ready callback raced this request.
		local ok, err = pcall(assignInitialLocale, target)
		if not ok then
			log("Error", "GetLocale initialization failed", { UserId = target.UserId, Error = errorText(err) })
			return failure(E_UNAVAILABLE)
		end
		locale = playerLocales[target]
	end
	if locale == nil or not supportedSet[locale] then
		return failure(E_NOT_READY)
	end
	return { Success = true, Locale = locale }
end

local function onSetLocaleInvoke(player: any, ...: any): Result
	local ok, result = pcall(function(...: any): Result
		if select("#", ...) ~= 1 then
			return failure(E_INVALID)
		end
		-- Only the invoking player can be changed; no client-supplied target exists.
		return Service:SetPlayerLocale(player, (...))
	end, ...)
	if not ok then
		log("Error", "SetLocale handler error", { Error = errorText(result) })
		return failure(E_UNAVAILABLE)
	end
	return result :: Result
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

local function stopService()
	phase = "Stopped"
	disconnectAll()
	local remote = setLocaleRemote
	local getRemote = getLocaleRemote
	if remote ~= nil then
		-- A RemoteFunction without a callback would leave client calls hanging, so install a stub.
		pcall(function()
			remote.OnServerInvoke = unavailableHandler
		end)
	end
	if getRemote ~= nil then
		pcall(function()
			getRemote.OnServerInvoke = unavailableHandler
		end)
	end
	setLocaleRemote = nil
	getLocaleRemote = nil
	localeChangedRemote = nil
	table.clear(playerLocales)
	table.clear(pendingRequests)
	activeRequests = 0
end

local function startInner()
	local problem = validateDictionaries()
	if problem ~= nil then
		error(`{SERVICE_NAME}: {problem}`, 0)
	end

	local remotes = ReplicatedStorage:FindFirstChild(REMOTES_FOLDER_NAME)
	if remotes == nil or not remotes:IsA("Folder") then
		error(`{SERVICE_NAME}: ReplicatedStorage/{REMOTES_FOLDER_NAME} is missing or is not a Folder`, 0)
	end
	local functionRemote = resolveRemote(remotes :: Folder, SET_LOCALE_REMOTE, "RemoteFunction")
	local getFunctionRemote = resolveRemote(remotes :: Folder, GET_LOCALE_REMOTE, "RemoteFunction")
	local eventRemote = resolveRemote(remotes :: Folder, LOCALE_CHANGED_REMOTE, "RemoteEvent")
	setLocaleRemote = functionRemote :: RemoteFunction
	getLocaleRemote = getFunctionRemote :: RemoteFunction
	localeChangedRemote = eventRemote :: RemoteEvent

	phase = "Running"	
	;(functionRemote :: RemoteFunction).OnServerInvoke = onSetLocaleInvoke
	;(getFunctionRemote :: RemoteFunction).OnServerInvoke = onGetLocaleInvoke

	-- 1) Subscribe first so nobody who becomes ready afterwards is missed.
	local readyDisconnect = playerService:OnPlayerReady(function(player: any)
		local ok, err = pcall(assignInitialLocale, player)
		if not ok then
			log("Error", "Initial locale assignment failed", { Error = errorText(err) })
		end
	end)
	if type(readyDisconnect) ~= "function" then
		error(`{SERVICE_NAME}: PlayerService:OnPlayerReady did not return a disconnect function`, 0)
	end
	disconnectReady = readyDisconnect

	-- Cleanup subscription is registered before the snapshot so no state can outlive a leaving player.
	local leavingDisconnect = playerService:OnPlayerLeaving(function(player: any)
		-- Temporary state only. No DataService access here (the profile may already be closing).
		if isPlayerInstance(player) then
			local target = player :: Player
			playerLocales[target] = nil
			if pendingRequests[target] ~= nil then
				pendingRequests[target] = nil
				activeRequests -= 1
			end
		end
	end)
	if type(leavingDisconnect) ~= "function" then
		error(`{SERVICE_NAME}: PlayerService:OnPlayerLeaving did not return a disconnect function`, 0)
	end
	disconnectLeaving = leavingDisconnect

	-- 2) Then process players that were already ready. assignInitialLocale skips duplicates.
	local snapshot = playerService:GetPlayers(true)
	if type(snapshot) == "table" then
		for key, value in snapshot :: any do
			local candidate = if isPlayerInstance(value) then value elseif isPlayerInstance(key) then key else nil
			if candidate ~= nil then
				local ok, err = pcall(assignInitialLocale, candidate)
				if not ok then
					log("Error", "Initial locale assignment failed", { Error = errorText(err) })
				end
			end
		end
	end
end

function Service:Initialize(context: any)
	if phase ~= "Created" then
		log("Warn", "Initialize ignored: already initialized", { Phase = phase })
		return
	end
	if type(context) ~= "table" or type(context.GetService) ~= "function" or type(context.Lifecycle) ~= "table" then
		error(`{SERVICE_NAME}: invalid Bootstrap context`, 0)
	end
	lifecycle = context.Lifecycle

	local function getDependency(name: string): any
		local ok, dependency = pcall(context.GetService, name)
		if not ok or type(dependency) ~= "table" then
			error(`{SERVICE_NAME}: dependency {name} is unavailable (declare it in DependsOn)`, 0)
		end
		return dependency
	end

	local logging = getDependency(LOGGING_SERVICE)
	if type(logging.GetLogger) ~= "function" then
		error(`{SERVICE_NAME}: LoggingService has no GetLogger`, 0)
	end
	local okLogger, bound = pcall(logging.GetLogger, logging, SERVICE_NAME)
	if not okLogger or type(bound) ~= "table" then
		error(`{SERVICE_NAME}: could not create a logger`, 0)
	end
	logger = bound

	local data = getDependency(DATA_SERVICE)
	if type(data.GetData) ~= "function" or type(data.SetData) ~= "function" then
		error(`{SERVICE_NAME}: DataService must provide GetData and SetData`, 0)
	end
	local players = getDependency(PLAYER_SERVICE)
	for _, method in { "OnPlayerReady", "OnPlayerLeaving", "GetPlayers", "IsReady" } do
		if type(players[method]) ~= "function" then
			error(`{SERVICE_NAME}: PlayerService is missing {method}`, 0)
		end
	end
	dataService, playerService = data, players

	table.clear(playerLocales)
	table.clear(pendingRequests)
	activeRequests = 0
	phase = "Initialized"
	log("Info", "LocalizationService initialized", { Locales = #SUPPORTED_LOCALES })
end

function Service:Start()
	if phase ~= "Initialized" then
		return -- repeated Start (or Start without Initialize) is a no-op
	end
	if isCancelled() then
		return
	end
	local ok, err = pcall(startInner)
	if not ok then
		stopService() -- never leave a half-started service running
		error(if type(err) == "string" then err else `{SERVICE_NAME}: Start failed: {errorText(err)}`, 0)
	end
	log("Info", "LocalizationService started", nil)
end

function Service:Shutdown()
	if shutdownDone then
		return
	end
	shutdownDone = true
	local wasStarted = phase ~= "Created"
	stopService() -- no profile writes, no BindToClose
	if wasStarted then
		log("Info", "LocalizationService shut down", nil)
	end
	logger, dataService, playerService, lifecycle = nil, nil, nil, nil
end

return table.freeze(Service)
