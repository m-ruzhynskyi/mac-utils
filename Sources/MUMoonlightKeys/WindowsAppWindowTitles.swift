/// Заголовки окон самого Windows App (данные, не текст интерфейса): Connection Center называется как программа,
/// настройки — «Settings» / «Preferences» и их переводы в Windows App. Такие окна — не сеанс: замен клавиш там нет.
enum WindowsAppWindowTitles {
    static let own: Set<String> = ["Windows App", "Microsoft Remote Desktop", "Connection Center", "Settings", "Preferences",
                                   "Настройки", "Параметры", "Налаштування", "Параметри"]
}
