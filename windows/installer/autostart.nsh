; Mac Utils Share: удаление убирает запись автозапуска (этап «Сервер», server/index.js LOGIN_NAME; подключён в package.json → build.nsis.include), иначе в «Диспетчере
; задач → Автозагрузка» остаётся мёртвый пункт. При обновлении старый деинсталлятор тоже запускается — тогда не трогаем
; (isUpdated), иначе автозапуск пропадал бы после каждого обновления.
!macro customUnInstall
  ${ifNot} ${isUpdated}
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "Mac Utils Share"
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run" "Mac Utils Share"
  ${endIf}
!macroend
