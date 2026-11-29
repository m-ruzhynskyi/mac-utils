# Наблюдатель буфера Windows для общего буфера с Mac (MOON-1, docs/mu-link-protocol.md §6.4).
# Буфер НЕ открывается и не держится: только AddClipboardFormatListener (уведомление WM_CLIPBOARDUPDATE) и
# IsClipboardFormatAvailable (без OpenClipboard). На каждое изменение — одна строка в stdout:
#   change <seq> <text 0|1> <image 0|1> <files 0|1> <concealed 0|1> <ours 0|1>
# Читает содержимое сам Share (Electron), один раз, сразу отпуская буфер. Пустая строка в stdin или закрытый stdin — выход.
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class MuClipWatch : NativeWindow {
  [DllImport("user32.dll", SetLastError = true)] static extern bool AddClipboardFormatListener(IntPtr hwnd);
  [DllImport("user32.dll", SetLastError = true)] static extern bool RemoveClipboardFormatListener(IntPtr hwnd);
  [DllImport("user32.dll")] static extern bool IsClipboardFormatAvailable(uint format);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint RegisterClipboardFormat(string name);
  [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
  const int WM_CLIPBOARDUPDATE = 0x031D;
  static readonly IntPtr HWND_MESSAGE = new IntPtr(-3);
  readonly uint exclude, history, cloud, png, ours;

  public MuClipWatch() {
    exclude = RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing");
    history = RegisterClipboardFormat("CanIncludeInClipboardHistory");
    cloud = RegisterClipboardFormat("CanUploadToCloudClipboard");
    png = RegisterClipboardFormat("PNG");
    ours = RegisterClipboardFormat("MacUtilsFromMac");
    CreateHandle(new CreateParams { Parent = HWND_MESSAGE });
    if (!AddClipboardFormatListener(Handle)) throw new Exception("AddClipboardFormatListener " + Marshal.GetLastWin32Error());
    Console.Out.WriteLine("ready " + GetClipboardSequenceNumber());
    Console.Out.Flush();
  }

  static string B(bool v) { return v ? "1" : "0"; }

  protected override void WndProc(ref Message m) {
    if (m.Msg == WM_CLIPBOARDUPDATE) {
      bool text = IsClipboardFormatAvailable(13) || IsClipboardFormatAvailable(1);           // CF_UNICODETEXT, CF_TEXT
      bool image = IsClipboardFormatAvailable(8) || IsClipboardFormatAvailable(17) || IsClipboardFormatAvailable(png); // CF_DIB, CF_DIBV5, PNG
      bool files = IsClipboardFormatAvailable(15);                                           // CF_HDROP
      // Пароли и скрытое: менеджеры паролей и «не сохранять в журнал» ставят эти форматы (содержимое не читаем).
      bool concealed = IsClipboardFormatAvailable(exclude) || IsClipboardFormatAvailable(history) || IsClipboardFormatAvailable(cloud);
      Console.Out.WriteLine("change " + GetClipboardSequenceNumber() + " " + B(text) + " " + B(image) + " " + B(files) + " " + B(concealed) + " " + B(IsClipboardFormatAvailable(ours)));
      Console.Out.Flush();
    }
    base.WndProc(ref m);
  }

  public void Stop() { RemoveClipboardFormatListener(Handle); DestroyHandle(); }
}
'@ -ReferencedAssemblies System.Windows.Forms

$watch = New-Object MuClipWatch
# Выход, когда Share закрыл stdin (процесс Share завершился или синхронизацию выключили).
$reader = [Console]::In.ReadLineAsync()
while (-not $reader.IsCompleted) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 50 }
$watch.Stop()
