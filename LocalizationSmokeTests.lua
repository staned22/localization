--!strict

--[==[
	PetVerse Simulator - LocalizationSmokeTests (Script, development only)
	Place temporarily in ServerScriptService (NOT in the Bootstrap manifest) and press Play, or paste into the
	Studio command bar. Covers section 15.1 (dictionaries) and the offline parts of 15.6 (Translate).
	It does not touch DataService, PlayerService or the remotes. Prints PASS/FAIL per check.
]==]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local folder = ReplicatedStorage:WaitForChild("Localization")
local data = folder:WaitForChild("LocalizationData")

local passed, failed = 0, 0
local function check(name: string, condition: boolean)
	if condition then
		passed += 1
		print("PASS", name)
	else
		failed += 1
		warn("FAIL", name)
	end
end

local en = require(data:WaitForChild("en")) :: { [any]: any }
local ru = require(data:WaitForChild("ru")) :: { [any]: any }

local allStrings, nonEmpty = true, true
for _, dictionary in { en, ru } do
	for key, value in dictionary do
		if type(key) ~= "string" or type(value) ~= "string" then
			allStrings = false
		elseif value == "" then
			nonEmpty = false
		end
	end
end
check("dictionaries: keys and values are strings", allStrings)
check("dictionaries: no empty translations", nonEmpty)

local missingInRu, missingInEn = 0, 0
for key in en do
	if ru[key] == nil then
		missingInRu += 1
		warn("missing in ru:", key)
	end
end
for key in ru do
	if en[key] == nil then
		missingInEn += 1
		warn("missing in en:", key)
	end
end
check("dictionaries: identical key sets", missingInRu == 0 and missingInEn == 0)

local Localization = require(folder:WaitForChild("LocalizationModule")) :: any
check("GetLocale defaults to en", Localization:GetLocale() == "en")
check("Translate en", Localization:Translate("UI.Inventory") == en["UI.Inventory"])
check(
	"Translate with parameters",
	Localization:Translate("Notifications.RewardReceived", { Amount = 500, Currency = "Star Energy" })
		== "You received 500 Star Energy!"
)
check(
	"Missing parameter keeps placeholder",
	Localization:Translate("Notifications.RewardReceived", { Amount = 5 }) == "You received 5 {Currency}!"
)
check("nil parameters do not crash", Localization:Translate("Notifications.RewardReceived", nil) ~= "")
check("Unknown key returns empty string", Localization:Translate("Nope.Missing") == "")
check("Non-string key returns empty string", Localization:Translate(nil :: any) == "")

local supported = Localization:GetSupportedLocales()
supported[1] = "xx"
check("GetSupportedLocales returns a copy", Localization:GetSupportedLocales()[1] == "en")

local calls = 0
local function callback() calls += 1 end
local disconnect = Localization:OnLocaleChanged(callback)
local again = Localization:OnLocaleChanged(callback)
check("OnLocaleChanged returns disconnect", type(disconnect) == "function" and type(again) == "function")
disconnect()
check("OnLocaleChanged rejects non-functions", not pcall(function() Localization:OnLocaleChanged("x") end))

print(`Smoke tests finished: {passed} passed, {failed} failed`)
