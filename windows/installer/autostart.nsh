; Выбор языка в установщике и передача его приложению — lang.nsh (рядом).
!include "${__FILEDIR__}\lang.nsh"

; MU Station (до 1.4 — Mac Utils Share): удаление убирает запись автозапуска (этап «Сервер», server/autostart.js LOGIN_NAME;
; подключён в package.json → build.nsis.include), иначе в «Диспетчере задач → Автозагрузка» остаётся мёртвый пункт.
; Обе записи: «MU Station» и прежняя «Mac Utils Share» (её переносит на новый exe первый запуск MU Station; если MU Station
; удалили, не запустив, — остаётся она). При обновлении старый деинсталлятор тоже запускается — тогда не трогаем
; (isUpdated), иначе автозапуск пропадал бы после каждого обновления.
!macro customUnInstall
  ${ifNot} ${isUpdated}
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "MU Station"
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" "MU Station"
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Mac Utils Share"
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" "Mac Utils Share"
  ${endIf}
!macroend
