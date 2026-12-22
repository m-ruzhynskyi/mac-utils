//! Журнал в stderr, который не может остановить помощника. MU Station могла перестать читать или упасть:
//! запись в забитый канал ждала бы вечно, а в разорванный — роняла бы процесс.
use std::io::Write;
use std::sync::atomic::{AtomicU32, Ordering::SeqCst};
use std::sync::mpsc::{sync_channel, SyncSender};
use std::sync::OnceLock;
use windows::Win32::System::Threading::{GetCurrentProcess, TerminateProcess};

static TO: OnceLock<SyncSender<String>> = OnceLock::new();
static WAITING: AtomicU32 = AtomicU32::new(0);

/// Строка журнала. Не ждёт: не помещается — теряется.
pub fn say(line: String) {
    let to = TO.get_or_init(|| {
        let (tx, rx) = sync_channel::<String>(64);
        std::thread::spawn(move || {
            for l in rx {
                let _ = std::io::stderr().write_all(format!("{l}\n").as_bytes());
                WAITING.fetch_sub(1, SeqCst);
            }
        });
        tx
    });
    WAITING.fetch_add(1, SeqCst);
    if to.try_send(line).is_err() {
        WAITING.fetch_sub(1, SeqCst);
    }
}

/// Выход, который не ждёт никого: обычный `exit` может застрять, если другой поток завис внутри Windows.
pub fn quit(code: u32) -> ! {
    for _ in 0..20 {
        if WAITING.load(SeqCst) == 0 {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    loop {
        // SAFETY: завершаем самих себя; всё нужное уже записано.
        let _ = unsafe { TerminateProcess(GetCurrentProcess(), code) };
    }
}

/// Сбой не должен оставить на диске снимок памяти: в ней кадры чужой работы.
pub fn no_dumps() {
    use windows::Win32::System::Diagnostics::Debug::{SetErrorMode, SEM_FAILCRITICALERRORS, SEM_NOGPFAULTERRORBOX};
    use windows::Win32::System::ErrorReporting::{WerSetFlags, WER_FAULT_REPORTING_FLAG_NOHEAP};
    // SAFETY: настройки своего процесса. Дочерние их наследуют: запускать программы надо с CREATE_DEFAULT_ERROR_MODE.
    unsafe {
        SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
        // Запасное: аварийный выход Rust идёт мимо первой настройки, тогда отчёт хотя бы без кучи.
        let _ = WerSetFlags(WER_FAULT_REPORTING_FLAG_NOHEAP);
    }
    // Паника кончается обычным завершением, а не аварийным: отчёту взяться неоткуда. Текст паники не пишем, только место.
    std::panic::set_hook(Box::new(|i| {
        say(i.location().map_or("паника".into(), |l| format!("паника: {}:{}", l.file(), l.line())));
        quit(4);
    }));
}
