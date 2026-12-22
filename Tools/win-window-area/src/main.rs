//! win-window-area — область вікна Windows-програми для MU Stream (етап 0 ТЗ «окна Windows-программ на Mac»).
//! Знаходить програму за шляхом до exe чи частиною назви, а не знайшла — дає вибрати зі списку. Друкує область її
//! активного вікна (з меню й діалогами) або всіх вікон у фізичних пікселях відносно монітора: рядком `MU-AREA …` і JSON.
//! Нічого не надсилає по мережі.

// Вне Windows бінарник лише пояснює, що він для Windows: функції області там не викликаються (тести — так).
#[cfg_attr(not(windows), allow(dead_code))]
mod area;
#[cfg_attr(not(windows), allow(dead_code))]
mod family;
#[cfg_attr(not(windows), allow(dead_code))]
mod fit;
#[cfg_attr(not(windows), allow(dead_code))]
mod pick;
#[cfg(windows)]
mod win;

use std::process::ExitCode;

fn main() -> ExitCode {
    let args = match area::parse_args(std::env::args().skip(1)) {
        Ok(args) => args,
        Err(message) => {
            if !message.is_empty() {
                eprintln!("{message}");
            }
            eprintln!("{}", area::USAGE);
            #[cfg(windows)]
            win::pause_if_own_console();
            return ExitCode::from(if message.is_empty() { 0 } else { 2 });
        }
    };
    ExitCode::from(run(&args))
}

#[cfg(windows)]
fn run(args: &area::Args) -> u8 {
    u8::try_from(win::run(args)).unwrap_or(1)
}

#[cfg(not(windows))]
fn run(args: &area::Args) -> u8 {
    eprintln!(
        "лише для Windows (шукали б «{}»)",
        args.query.as_ref().map_or(area::DEFAULTS[0], |q| q.text())
    );
    1
}
