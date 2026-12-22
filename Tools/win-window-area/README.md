# win-window-area

Утиліта Windows для етапу 0 («MU Stream показує лише вікно програми»). Знаходить вікно за частиною заголовка чи імені
процесу (типово `BRAVO`) і друкує його область — разом із меню й діалогами того ж процесу — у фізичних пікселях
відносно монітора, з урахуванням масштабу Windows (Per-Monitor DPI v2, `DWMWA_EXTENDED_FRAME_BOUNDS`).

```
win-window-area.exe [ІМ'Я] [--watch] [--json]
MU-AREA x=640 y=120 w=1280 h=900 screen=2560x1664 monitor=1
{"area":{"x":640,"y":120,"width":1280,"height":900},"screen":{"width":2560,"height":1664},"monitor":1,"process":"bravo.exe","title":"BRAVO Interface Shell"}
```

`--watch` — друкує заново щоразу, коли вікно, його меню чи діалоги зсуваються, змінюють розмір, з'являються чи
зникають (`SetWinEventHook`, без таймера). Рядок `MU-AREA …` вставляється в MU Stream: «Вікно → Показати лише область…».

Запущена подвійним клацанням — чекає Enter, щоб рядок можна було скопіювати. Вікно програми від адміністратора теж
має читатися, але його ім'я процесу може бути порожнім — тоді шукайте за заголовком.

Нічого не надсилає по мережі й нічого не встановлює. `unsafe` — лише в `src/win.rs` (WinAPI), з поясненнями.

Збірка: GitHub Actions `win-window-area` (windows-latest), артефакт `win-window-area.exe`.
Локально (будь-яка система): `cargo test`; перевірка коду Windows — `cargo clippy --target x86_64-pc-windows-msvc`.
