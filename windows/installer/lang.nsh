; Язык MU Station в установщике (i18n/): первая страница ручной установки — выбор «Українська / English / Русский»
; (package.json → build.nsis.displayLanguageSelector + installerLanguages; окно — MUI_LANGDLL_DISPLAY в .onInit шаблона
; electron-builder, в тихом режиме его нет). Выбор уходит приложению файлом %APPDATA%\Mac Utils Share\install-lang.txt
; (код языка Windows: 1058 / 1033 / 1049) — первый запуск читает его, сохраняет в station.json и удаляет (main.js).
; Тихая установка и тихое обновление (--updated /S) файл не пишут: язык остаётся прежним.
; Файл подключён из autostart.nsh — до MUI2 шаблона, поэтому !define ниже действуют на окно выбора.
!define MUI_LANGDLL_WINDOWTITLE "MU Station"
!define MUI_LANGDLL_INFO "Мова · Language · Язык"
; Все три языка всегда, без отбора по кодовой странице Windows (иначе на английской Windows не видно украинского и русского).
!define MUI_LANGDLL_ALLLANGUAGES

!macro customInstall
  ${ifNot} ${isUpdated}
  ${AndIfNot} ${Silent}
    CreateDirectory "$APPDATA\Mac Utils Share"
    ClearErrors
    FileOpen $0 "$APPDATA\Mac Utils Share\install-lang.txt" w
    ${ifNot} ${Errors}
      FileWrite $0 "$LANGUAGE"
      FileClose $0
    ${endIf}
  ${endIf}
!macroend
