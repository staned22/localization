--!strict

--[==[
	PetVerse Simulator - LocalizationData/en (ModuleScript)
	Location: ReplicatedStorage/Localization/LocalizationData/en

	English dictionary. Flat table: ["Category.Key"] = "text".
	Placeholders use {Name}. The key set MUST be identical to the "ru" module.
	Approved categories: UI, Notifications, Common, Quests, Pets, Economy, Worlds, Errors.
]==]

return {
	-- UI
	["UI.Inventory"] = "Inventory",
	["UI.Settings"] = "Settings",
	["UI.Language"] = "Language",
	["UI.Pets"] = "Pets",
	["UI.Quests"] = "Quests",
	["UI.Upgrades"] = "Upgrades",
	["UI.ExclusiveShop"] = "Exclusive Shop",
	["UI.Egg"] = "Egg",
	["UI.EggStation"] = "Egg Station",
	["UI.MiningArea"] = "Mining Area",
	["UI.PlayerLevel"] = "Player Level",
	["UI.PetSlots"] = "Pet Slots",
	["UI.EggOpenSlots"] = "Egg Open Slots",
	["UI.CosmicAscension"] = "Cosmic Ascension",
	["UI.MyUniverse"] = "My Universe",
	["UI.Codex"] = "Codex",
	["UI.BoostItems"] = "Boost Items",
	["UI.UniverseIndex"] = "Universe Index",
	["UI.LanguageEnglish"] = "English",
	["UI.LanguageRussian"] = "Русский",

	-- Common
	["Common.Cancel"] = "Cancel",
	["Common.Confirm"] = "Confirm",
	["Common.Close"] = "Close",
	["Common.Back"] = "Back",
	["Common.Yes"] = "Yes",
	["Common.No"] = "No",

	-- Economy
	["Economy.StarEnergy"] = "Star Energy",
	["Economy.GalaxyCoins"] = "Galaxy Coins",
	["Economy.Stardust"] = "Stardust",
	["Economy.Starflux"] = "Starflux",
	["Economy.InsufficientFunds"] = "You don't have enough {Currency}.",

	-- Notifications
	["Notifications.RewardReceived"] = "You received {Amount} {Currency}!",
	["Notifications.LanguageChanged"] = "Language changed.",

	-- Quests
	["Quests.QuestCompleted"] = "Quest completed!",
	["Quests.StarfluxReward"] = "Quest reward: {Amount} Starflux",

	-- Pets
	["Pets.PetEquipped"] = "Pet equipped.",
	["Pets.PetUnequipped"] = "Pet unequipped.",
	["Pets.NoFreeSlots"] = "No free Pet Slots.",

	-- Worlds
	["Worlds.WorldLocked"] = "This world is locked.",
	["Worlds.WorldUnlocked"] = "World unlocked!",

	-- Errors
	["Errors.UnknownError"] = "An unknown error occurred.",
	["Errors.LanguageChangeFailed"] = "Couldn't change the language. Please try again.",
	["Errors.RequestInProgress"] = "Please wait for the previous request to finish.",
}
