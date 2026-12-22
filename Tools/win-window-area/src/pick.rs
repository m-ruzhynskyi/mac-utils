//! Вибір програми без WinAPI: за частиною назви, за шляхом до exe, зі списку відкритих вікон; пам'ять про вибір.
//! Тестується на будь-якій системі.

use std::io::{self, BufRead, Write};

use crate::area::DEFAULTS;

/// Відкрита програма: один exe, скільки б у нього не було процесів і вікон.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Program {
    /// Заголовки самостійних вікон, верхнє — перше. Можуть бути порожні: є програми, що самі малюють заголовок.
    pub titles: Vec<String>,
    /// Вікна всередині головного (MDI) і мініатюри вкладок із панелі задач: окремо їх не показати, але людина знає саме
    /// ці назви.
    pub tabs: Vec<String>,
    /// Решта назв усередині програми — лише для пошуку.
    pub inner: Vec<String>,
    /// Ім'я exe; Windows дає його і тоді, коли шлях закрито.
    pub exe: String,
    /// Повний шлях; `None` — Windows не показує (зазвичай програма від адміністратора).
    pub path: Option<String>,
    /// Усі вікна згорнуто.
    pub minimized: bool,
}

/// Чи це та сама програма: шлях, а якщо його закрито — ім'я exe.
pub fn key(path: Option<&str>, exe: &str) -> String {
    path.map_or_else(|| exe.to_lowercase(), normal)
}

/// Що шукаємо.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Query {
    /// Частина заголовка, імені exe чи шляху.
    Name(String),
    /// Шлях до exe, саме ім'я `щось.exe` або тека програми.
    Path(String),
}

impl Query {
    /// Аргумент, перетягнутий файл чи вставлений рядок; лапки навколо шляху («Копіювати як шлях») не заважають.
    pub fn parse(text: &str) -> Option<Query> {
        let text = text.trim().trim_matches('"').trim();
        if text.is_empty() {
            return None;
        }
        let lower = text.to_lowercase();
        let is_path = lower.ends_with(".exe") || lower.ends_with(".lnk") || text.contains(['\\', '/']);
        Some(if is_path {
            Query::Path(text.to_string())
        } else {
            Query::Name(text.to_string())
        })
    }

    pub fn text(&self) -> &str {
        match self {
            Query::Name(t) | Query::Path(t) => t,
        }
    }

    pub fn is_shortcut(&self) -> bool {
        matches!(self, Query::Path(p) if p.to_lowercase().ends_with(".lnk"))
    }
}

fn normal(path: &str) -> String {
    let path = path.replace('/', "\\").to_lowercase();
    path.strip_prefix("\\\\?\\").map(str::to_string).unwrap_or(path)
}

pub fn file_name(path: &str) -> &str {
    path.rsplit(['\\', '/']).next().unwrap_or(path)
}

/// Консоль із самою утилітою («Командний рядок - win-window-area.exe …») — не програма для вибору.
pub fn is_own_console(title: &str) -> bool {
    title.to_lowercase().contains("win-window-area")
}

/// Усі програми, які підходять; від певнішого збігу до слабшого, далі йдемо, лише коли певніших немає.
/// Назва: заголовок вікна чи ім'я exe → вікна всередині програми → шлях (`C:\BRAVO\shell.exe`).
/// Шлях: той самий файл → будь-який exe в цій теці → таке саме ім'я exe (інша копія, шлях закрито).
pub fn find<'a>(list: &'a [Program], query: &Query) -> Vec<&'a Program> {
    let has = |text: &str, part: &str| text.to_lowercase().contains(part);
    let mut found: Vec<&Program> = Vec::new();
    for step in 0..3 {
        found = match query {
            Query::Name(name) => {
                let part = name.trim().to_lowercase();
                if part.is_empty() {
                    break;
                }
                list.iter()
                    .filter(|c| match step {
                        0 => has(&c.exe, &part) || c.titles.iter().any(|t| has(t, &part)),
                        1 => c.tabs.iter().chain(&c.inner).any(|t| has(t, &part)),
                        _ => c.path.as_ref().is_some_and(|p| has(p, &part)),
                    })
                    .collect()
            }
            Query::Path(path) => {
                let full = normal(path);
                let folder = format!("{}\\", full.trim_end_matches('\\'));
                let name = file_name(&full);
                list.iter()
                    .filter(|c| match (step, &c.path) {
                        (0, Some(p)) => normal(p) == full,
                        (1, Some(p)) => normal(p).starts_with(&folder),
                        (2, _) => !name.is_empty() && c.exe.to_lowercase() == name,
                        _ => false,
                    })
                    .collect()
            }
        };
        if !found.is_empty() {
            break;
        }
    }
    found.sort_by_key(|c| c.minimized); // решта — у порядку вікон: верхня програма перша
    found
}

/// Типова програма: перша з `DEFAULTS`, у якої є вікна.
pub fn find_default(list: &[Program]) -> (Query, Vec<&Program>) {
    let mut last = (Query::Name(String::new()), Vec::new());
    for query in DEFAULTS.iter().filter_map(|d| Query::parse(d)) {
        let found = find(list, &query);
        last = (query, found);
        if !last.1.is_empty() {
            break;
        }
    }
    last
}

/// Скільки заголовків показати в кожної програми.
const TITLES: usize = 4;
/// Скільки вікон усередині програми показати: за ними її й упізнають.
const TABS: usize = 10;

/// Список для людини: номер, exe, скільки вікон, шлях і заголовки верхніх вікон.
pub fn rows(list: &[Program]) -> String {
    let mut out = String::new();
    for (i, c) in list.iter().enumerate() {
        let exe = if c.exe.is_empty() { "exe невідомий" } else { &c.exe };
        let state = if c.minimized { ", усі згорнуто" } else { "" };
        let path = c.path.as_deref().unwrap_or("шлях закрито: програму, мабуть, запущено від адміністратора");
        out.push_str(&format!("{:>3}. {exe}  (вікон: {}{state})\n     {path}\n", i + 1, c.titles.len()));
        for (kind, titles, limit) in [("- ", &c.titles, TITLES), ("  усередині: ", &c.tabs, TABS)] {
            for title in titles.iter().take(limit) {
                let title = if title.trim().is_empty() {
                    "(без заголовка)"
                } else {
                    title.trim()
                };
                out.push_str(&format!("       {kind}{title}\n"));
            }
            if titles.len() > limit {
                out.push_str(&format!("       {kind}… ще {}\n", titles.len() - limit));
            }
        }
    }
    out
}

/// Що запам'ятати про вибір: шлях, а якщо Windows його не показує — ім'я exe.
pub fn remembered(c: &Program) -> Option<Query> {
    let text = c.path.clone().or_else(|| Some(c.exe.clone()).filter(|e| !e.is_empty()))?;
    Some(Query::Path(text))
}

/// Файл пам'яті: перший непорожній рядок (Блокнот міг додати BOM).
pub fn parse_saved(text: &str) -> Option<Query> {
    let line = text.trim_start_matches('\u{feff}').lines().find(|l| !l.trim().is_empty())?;
    Query::parse(line).map(|q| Query::Path(q.text().to_string()))
}

/// Нумерований список і відповідь людини: номер, шлях до exe чи частина назви. Порожній Enter — оновити список (програму
/// щойно відкрили). `None` — введення скінчилося.
pub fn ask(mut list: impl FnMut() -> Vec<Program>, input: &mut dyn BufRead, out: &mut dyn Write) -> io::Result<Option<Program>> {
    loop {
        let shown = list();
        if shown.is_empty() {
            writeln!(out, "Відкритих вікон не видно. Відкрийте програму й натисніть Enter.")?;
        } else {
            writeln!(out, "\nВідкриті програми:\n{}", rows(&shown))?;
        }
        loop {
            write!(out, "Номер програми (або вставте шлях до її exe; Enter — оновити список): ")?;
            out.flush()?;
            let mut line = Vec::new();
            if input.read_until(b'\n', &mut line)? == 0 {
                return Ok(None);
            }
            let line = String::from_utf8_lossy(&line);
            let Some(query) = Query::parse(line.trim_start_matches('\u{feff}')) else {
                break;
            };
            if let Ok(number) = query.text().parse::<usize>() {
                match number.checked_sub(1).and_then(|i| shown.get(i)) {
                    Some(c) => return Ok(Some(c.clone())),
                    None => writeln!(out, "Немає номера {number}.")?,
                }
                continue;
            }
            // Програму могли відкрити вже після показу списку.
            match find(&list(), &query).first() {
                Some(c) => return Ok(Some((*c).clone())),
                None => writeln!(out, "{}", not_found(&query))?,
            }
        }
    }
}

pub fn not_found(query: &Query) -> String {
    match query {
        q if q.is_shortcut() => format!("«{}» — це ярлик, а потрібен сам exe. Виберіть програму зі списку.", file_name(q.text())),
        Query::Path(p) => format!("Немає відкритих вікон програми «{p}». Можливо, вікно відкриває інший exe — подивіться у списку."),
        Query::Name(n) => format!("Немає вікна, де «{n}» є в заголовку, назвах вікон усередині програми, імені exe чи шляху."),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn app(titles: &[&str], path: &str) -> Program {
        Program {
            titles: titles.iter().map(|t| t.to_string()).collect(),
            exe: file_name(path).into(),
            path: Some(path.into()),
            ..Default::default()
        }
    }

    fn found(list: &[Program], query: &str) -> Vec<usize> {
        let hits = Query::parse(query).map_or(Vec::new(), |q| find(list, &q));
        hits.iter().filter_map(|h| list.iter().position(|c| c == *h)).collect()
    }

    const NONE: [usize; 0] = [];

    #[test]
    fn query_kinds() {
        assert_eq!(Query::parse(" BRAVO \r\n"), Some(Query::Name("BRAVO".into())));
        assert_eq!(
            Query::parse("\"C:\\Мої програми\\a.exe\"\r\n"),
            Some(Query::Path("C:\\Мої програми\\a.exe".into()))
        );
        assert_eq!(Query::parse("shell.EXE"), Some(Query::Path("shell.EXE".into())));
        assert_eq!(Query::parse(" \"\" "), None);
        assert!(Query::parse("C:\\a\\BRAVO.lnk").is_some_and(|q| q.is_shortcut()));
    }

    #[test]
    fn name_in_any_title_exe_or_path() {
        // Жоден заголовок назви програми не містить — вона лише в теці.
        let list = [
            app(&["Документ"], "C:\\Windows\\notepad.exe"),
            app(&["Журнал А - Приклад", "Журнал Б - Приклад"], "C:\\Bravo\\shell.exe"),
        ];
        assert_eq!(found(&list, "BRAVO"), [1]);
        assert_eq!(found(&list, "журнал б"), [1], "будь-яке вікно, кирилиця без регістру");
        assert_eq!(found(&list, "excel"), NONE);
        let list = [app(&["x"], "C:\\BRAVO\\upd.exe"), app(&["BRAVO Shell"], "C:\\p\\s.exe")];
        assert_eq!(found(&list, "bravo"), [1], "заголовок важить більше за шлях");
        assert!(is_own_console("Командний рядок - Win-Window-Area.exe BRAVO"));
    }

    #[test]
    fn path_then_exe_name() {
        let hidden = Program {
            path: None,
            ..app(&["Каса"], "D:\\x\\admin.exe")
        };
        let list = [app(&["a"], "C:\\A\\shell.exe"), app(&["b"], "C:\\B\\Shell.exe"), hidden];
        assert_eq!(found(&list, "c:/a/SHELL.exe"), [0]);
        assert_eq!(found(&list, "\\\\?\\C:\\B\\shell.exe"), [1]);
        assert_eq!(found(&list, "E:\\інше\\shell.exe"), [0, 1], "іншого файла немає — за іменем");
        assert_eq!(found(&list, "D:\\x\\admin.exe"), [2], "шлях закрито — за іменем exe");
        assert_eq!(key(Some("C:/A/Shell.exe"), "x"), key(Some("c:\\a\\shell.EXE"), "y"));
        assert_eq!(key(None, "Admin.exe"), "admin.exe");
    }

    #[test]
    fn inner_windows_lead_to_their_program() {
        // Одне головне вікно з іншим заголовком; журнали — всередині нього.
        let mdi = Program {
            tabs: vec!["Журнал А - Приклад".into()],
            inner: vec!["Довідник".into()],
            ..app(&["Головне"], "D:\\Programs\\Lab\\shell.exe")
        };
        let list = [app(&["Документ"], "C:\\Windows\\notepad.exe"), mdi];
        assert_eq!(found(&list, "журнал а"), [1]);
        assert_eq!(found(&list, "довідник"), [1]);
        assert!(
            rows(&list).contains("       - Головне\n         усередині: Журнал А - Приклад\n"),
            "{}",
            rows(&list)
        );
        assert!(!rows(&list).contains("Довідник"), "службові назви не показуємо");
        let titled = [list[1].clone(), app(&["Журнал А"], "C:\\x.exe")];
        assert_eq!(found(&titled, "журнал а"), [1], "власний заголовок певніший");
    }

    #[test]
    fn default_programs_in_order() {
        let (bis, bravo) = (app(&["Головне"], "D:\\Programs\\Lab\\bis.EXE"), app(&["BRAVO Shell"], "C:\\s.exe"));
        let other = app(&["Документ"], "C:\\notbis.exe");
        let first = |list: &[Program]| find_default(list).1.first().map(|c| c.exe.clone());
        assert_eq!(first(&[other.clone(), bravo.clone(), bis]), Some("bis.EXE".into()));
        assert_eq!(first(&[other.clone(), bravo]), Some("s.exe".into()));
        assert_eq!(first(&[other]), None, "лише повне ім'я exe");
    }

    #[test]
    fn folder_of_the_program() {
        let list = [app(&["x"], "D:\\Programs\\Lab2\\a.exe"), app(&["y"], "D:\\Programs\\Lab\\bin\\shell.exe")];
        assert_eq!(found(&list, "d:\\programs\\lab"), [1]);
        assert_eq!(found(&list, "\"D:\\Programs\\Lab\\\""), [1]);
        assert_eq!(found(&list, "D:\\Other"), NONE);
    }

    #[test]
    fn minimized_goes_last() {
        let list = [
            Program {
                minimized: true,
                ..app(&["BRAVO"], "C:\\a.exe")
            },
            app(&["BRAVO"], "C:\\b.exe"),
        ];
        assert_eq!(found(&list, "BRAVO"), [1, 0]);
    }

    #[test]
    fn list_is_grouped_by_program() {
        let hidden = Program {
            path: None,
            minimized: true,
            ..app(&[" "], "admin.exe")
        };
        let text = rows(&[app(&["А", "Б", "В", "Г", "Ґ", "Д"], "C:\\Каса\\k.exe"), hidden]);
        assert!(text.starts_with("  1. k.exe  (вікон: 6)\n     C:\\Каса\\k.exe\n       - А\n"), "{text}");
        assert!(text.contains("       - Г\n       - … ще 2\n"), "{text}");
        assert!(text.contains("  2. admin.exe  (вікон: 1, усі згорнуто)\n     шлях закрито"), "{text}");
        assert!(text.ends_with("- (без заголовка)\n"), "{text}");
    }

    #[test]
    fn memory_keeps_only_the_path() {
        let c = app(&["Таємний документ"], "C:\\Каса\\k.exe");
        let q = remembered(&c);
        assert_eq!(q, Some(Query::Path("C:\\Каса\\k.exe".into())));
        assert_eq!(parse_saved("\u{feff}\r\nC:\\Каса\\k.exe\r\n"), q);
        assert_eq!(parse_saved(" \n"), None);
        assert_eq!(remembered(&Program { path: None, ..c }), Some(Query::Path("k.exe".into())));
        assert_eq!(remembered(&Program::default()), None);
    }

    fn answer(input: &str) -> (Option<String>, String) {
        let list = || vec![app(&["Перша"], "C:\\a\\one.exe"), app(&["Друга"], "C:\\b\\two.exe")];
        let mut out = Vec::new();
        let got = ask(list, &mut input.as_bytes(), &mut out).ok().flatten().map(|c| c.exe);
        (got, String::from_utf8_lossy(&out).into_owned())
    }

    #[test]
    fn asking() {
        let (one, two) = (Some("one.exe".to_string()), Some("two.exe".to_string()));
        assert_eq!(answer("2\r\n").0, two);
        assert_eq!(answer("\"C:\\a\\ONE.exe\"\n").0, one);
        assert_eq!(answer("друга\n").0, two);
        let (got, text) = answer("0\n7\nC:\\немає.exe\nC:\\x\\a.lnk\n1\n");
        assert_eq!(got, one);
        assert!(
            text.contains("Немає номера 0.") && text.contains("Немає номера 7.") && text.contains("це ярлик"),
            "{text}"
        );
        let (got, text) = answer("\n1\n");
        assert_eq!(got, one);
        assert_eq!(text.matches("Відкриті програми:").count(), 2, "Enter — список заново");
        assert_eq!(answer("").0, None, "введення скінчилося — не зависає");
        assert_eq!(answer("99999999999999999999999\n2\n").0, two);
    }
}
