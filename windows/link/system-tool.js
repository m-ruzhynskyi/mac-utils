"use strict";
const path = require("path");

/**
 * Полный путь к программе Windows: короткое имя Windows ищет сначала в текущей папке и в PATH — там мог лежать чужой
 * файл с тем же именем (аудит F11). Все системные программы MU Station запускаются только так.
 */
function systemTool(name, env = process.env) {
  const sys32 = path.win32.join(env.SystemRoot || env.windir || "C:\\Windows", "System32");
  return name === "powershell.exe" ? path.win32.join(sys32, "WindowsPowerShell", "v1.0", name) : path.win32.join(sys32, name);
}

module.exports = { systemTool };
