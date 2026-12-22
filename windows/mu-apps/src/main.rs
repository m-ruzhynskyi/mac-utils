//! `mu-apps.exe` запускает MU Station и говорит с ним через stdin и stdout (см. `wire`).
//! На диск ничего не пишет; в stderr — только шаги и коды ошибок, без заголовков окон.
#[cfg(windows)]
fn main() -> std::process::ExitCode {
    mu_apps::win::run::main()
}

#[cfg(not(windows))]
fn main() {
    eprintln!("mu-apps работает только в Windows");
}
