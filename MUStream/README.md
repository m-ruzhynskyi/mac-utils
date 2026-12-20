# MU Stream

Робочий стіл Windows-ПК у вікні Mac: приймає відео та звук від [Sunshine](https://github.com/LizardByte/Sunshine), надсилає клавіші й мишу.
Прототип. Лише Apple silicon.

**Ліцензія — GPL-3.0** (`LICENSE`). Решта репозиторію, в якому лежить ця папка, — закрита програма Mac Utils з власною ліцензією.
MU Stream її коду не містить і не лінкує; Mac Utils запускає MU Stream окремим процесом. Складники — `THIRD_PARTY.md`.

## Збірка

```bash
brew install openssl@3 opus
./build.sh          # build/MU Stream.app, підпис ad-hoc
swift test          # мережа — лише 127.0.0.1; вікна не показуються, звук не грає
```

OpenSSL і Opus з Homebrew зібрані під версію macOS, на якій їх встановлено, тож і програма працює від цієї версії.
Для випуску їх треба зібрати самим під старішу macOS.

## Будова

- `Vendor/` — moonlight-common-c, enet, nanors без змін; оновлення — `scripts/vendor.sh`.
- `Sources/MUStreamCore` — логіка без системи: стан сеансу, клавіші, протокол керування, розбір відповідей ПК.
- `Sources/CStreamGlue`, `Sources/MUStreamEngine` — запити до Sunshine, зв’язування, відео (VideoToolbox), звук (Opus).
- `Sources/MUStream` — вікна.

## Запуск

- без аргументів — вікно підключення;
- `--connect <адреса>` — одразу, з останніми параметрами;
- `--help`, `--self-test` — відповідь у термінал, без вікон, мережі та звуку;
- `--control` — рядки JSON через stdin/stdout: команди `connect`, `disconnect`, `show`, `quit`; події `hello`, `state`, `stats`
  (`Sources/MUStreamCore/ControlProtocol.swift`).

Під час сеансу ⌃⌥⇧Q відключає, ⌃⌥⇧F перемикає повний екран, ⌃⌥⇧M захоплює й відпускає мишу (на весь екран захоплено одразу). «Завершити сеанс на ПК» у меню закриває робочий стіл на ПК.

Свій ключ і сертифікати зв’язаних ПК — `~/Library/Application Support/MU Stream/`, журнал — `~/Library/Logs/MU Stream/last.log`.
Файли Moonlight програма не читає.
