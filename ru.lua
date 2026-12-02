--!strict

--[==[
	PetVerse Simulator - LocalizationData/ru (ModuleScript)
	Location: ReplicatedStorage/Localization/LocalizationData/ru

	Русский словарь. Плоская таблица: ["Category.Key"] = "текст".
	Плейсхолдеры: {Name}. Набор ключей ДОЛЖЕН совпадать с модулем "en".
]==]

return {
	-- UI
	["UI.Inventory"] = "Инвентарь",
	["UI.Settings"] = "Настройки",
	["UI.Language"] = "Язык",
	["UI.Pets"] = "Питомцы",
	["UI.Quests"] = "Задания",
	["UI.Upgrades"] = "Улучшения",
	["UI.ExclusiveShop"] = "Эксклюзивный магазин",
	["UI.Egg"] = "Яйцо",
	["UI.EggStation"] = "Станция яиц",
	["UI.MiningArea"] = "Зона добычи",
	["UI.PlayerLevel"] = "Уровень игрока",
	["UI.PetSlots"] = "Слоты питомцев",
	["UI.EggOpenSlots"] = "Слоты открытия яиц",
	["UI.CosmicAscension"] = "Космическое возвышение",
	["UI.MyUniverse"] = "Моя вселенная",
	["UI.Codex"] = "Кодекс",
	["UI.BoostItems"] = "Усилители",
	["UI.UniverseIndex"] = "Индекс вселенной",
	["UI.LanguageEnglish"] = "English",
	["UI.LanguageRussian"] = "Русский",

	-- Common
	["Common.Cancel"] = "Отмена",
	["Common.Confirm"] = "Подтвердить",
	["Common.Close"] = "Закрыть",
	["Common.Back"] = "Назад",
	["Common.Yes"] = "Да",
	["Common.No"] = "Нет",

	-- Economy
	["Economy.StarEnergy"] = "Звёздная энергия",
	["Economy.GalaxyCoins"] = "Галактические монеты",
	["Economy.Stardust"] = "Звёздная пыль",
	["Economy.Starflux"] = "Старфлюкс",
	["Economy.InsufficientFunds"] = "Недостаточно: {Currency}.",

	-- Notifications
	["Notifications.RewardReceived"] = "Вы получили {Amount} {Currency}!",
	["Notifications.LanguageChanged"] = "Язык изменён.",

	-- Quests
	["Quests.QuestCompleted"] = "Задание выполнено!",
	["Quests.StarfluxReward"] = "Награда за задание: {Amount} Старфлюкс",

	-- Pets
	["Pets.PetEquipped"] = "Питомец экипирован.",
	["Pets.PetUnequipped"] = "Питомец снят.",
	["Pets.NoFreeSlots"] = "Нет свободных слотов питомцев.",

	-- Worlds
	["Worlds.WorldLocked"] = "Этот мир закрыт.",
	["Worlds.WorldUnlocked"] = "Мир открыт!",

	-- Errors
	["Errors.UnknownError"] = "Произошла неизвестная ошибка.",
	["Errors.LanguageChangeFailed"] = "Не удалось сменить язык. Попробуйте ещё раз.",
	["Errors.RequestInProgress"] = "Дождитесь завершения предыдущего запроса.",
}
