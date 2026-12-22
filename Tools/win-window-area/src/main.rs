//! win-window-area — область вікна Windows-програми для MU Stream (етап 0 ТЗ «окна Windows-программ на Mac»).
//! Знаходить вікно за частиною заголовка чи імені процесу й друкує його область (з меню й діалогами) у фізичних
//! пікселях відносно монітора: рядком `MU-AREA …` і JSON. Нічого не надсилає по мережі.

// Вне Windows бінарник лише пояснює, що він для Windows: функції області там не викликаються (тести — так).
#[cfg_attr(not(windows), allow(dead_code))]
mod area;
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
            return ExitCode::from(if message.is_empty() { 0 } else { 2 });
        }
    };
    ExitCode::from(run(&args))
}

#[cfg(windows)]
fn run(args: &area::Args) -> u8 {
    let code = u8::try_from(win::run(args)).unwrap_or(1);
    win::pause_if_own_console();
    code
}

#[cfg(not(windows))]
fn run(args: &area::Args) -> u8 {
    eprintln!("лише для Windows (шукали б «{}»)", args.needle);
    1
}
