; Выбор языка в установщике и передача его приложению — lang.nsh (рядом).
!include "${__FILEDIR__}\lang.nsh"

; MU Station (до 1.4 — Mac Utils Share): удаление убирает запись автозапуска (этап «Сервер», server/autostart.js LOGIN_NAME;
; подключён в package.json → build.nsis.include), иначе в «Диспетчере задач → Автозагрузка» остаётся мёртвый пункт.
; Запись — «Mac Utils Share» (как у 1.3.x, server/autostart.js); «MU Station» — на случай беты этапа «Имя и дизайн»,
; которая ставила запись под новым именем. При обновлении старый деинсталлятор тоже запускается — тогда не трогаем
; (isUpdated), иначе автозапуск пропадал бы после каждого обновления.
!macro customUnInstall
  ${ifNot} ${isUpdated}
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "MU Station"
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" "MU Station"
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Mac Utils Share"
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" "Mac Utils Share"
    ; «Отправить на Mac» в Проводнике (link/send-to-mac.js): пункт меню файлов и папок и ярлык в «Отправить».
    DeleteRegKey HKCU "Software\Classes\*\shell\MUStation.SendToMac"
    DeleteRegKey HKCU "Software\Classes\Directory\shell\MUStation.SendToMac"
    Delete "$APPDATA\Microsoft\Windows\SendTo\Mac (MU Station).lnk"
  ${endIf}
!macroend
