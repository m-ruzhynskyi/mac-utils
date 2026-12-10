import AVFoundation
import AppKit
import ApplicationServices

@MainActor
package enum Permissions {
    /// «Универсальный доступ»: нужен для перехвата клавиш и прокрутки.
    package static var accessibility: Bool { AXIsProcessTrusted() }

    package static func requestAccessibility() {
        PermissionsModel.shared.awaitGrant()
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// «Запись экрана»: нужна для снимков.
    package static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    package enum Level: Equatable { case granted, notAsked, denied }

    /// Статус микрофона macOS → наш: нужен записи встреч и записи экрана с микрофоном.
    package static func microphoneLevel(_ status: AVAuthorizationStatus) -> Level {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    package static var microphone: Level { microphoneLevel(AVCaptureDevice.authorizationStatus(for: .audio)) }

    package static func requestMicrophone() {
        PermissionsModel.shared.awaitGrant()
        AVCaptureDevice.requestAccess(for: .audio) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { PermissionsModel.shared.refresh() } }
        }
    }

    /// Камера: нужна только «Взгляду в камеру», и только пока он включён.
    package static var camera: Level { microphoneLevel(AVCaptureDevice.authorizationStatus(for: .video)) }

    package static func requestCamera(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    /// «Полный доступ к диску»: пробуем прочитать защищённые TCC места.
    /// nil — проверить не на чем (ни одного такого пути нет).
    package static var fullDiskAccess: Bool? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probes = [
            "\(home)/Library/Safari/CloudTabs.db",
            "\(home)/Library/Safari/Bookmarks.plist",
            "\(home)/Library/Containers/com.apple.stocks/Data",
            "\(home)/Library/Mail",
            "\(home)/Library/Safari",
        ]
        var sawProtected = false
        for path in probes {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                if let dir = opendir(path) {
                    closedir(dir)
                    return true
                }
            } else {
                let fd = Darwin.open(path, O_RDONLY)
                if fd >= 0 {
                    close(fd)
                    return true
                }
            }
            if errno == EPERM || errno == EACCES { sawProtected = true }
        }
        return sawProtected ? false : nil
    }

    package static func openFullDiskAccess() {
        PermissionsModel.shared.awaitGrant()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Перезапуск: «Полный доступ к диску» вступает в силу только после него.
    /// `arguments` — ключи запуска нового процесса (например, `--languages`, пока выбор языка скрыт).
    package static func relaunch(arguments: [String] = []) {
        let path = Bundle.main.bundlePath
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = arguments.isEmpty ? "sleep 1; /usr/bin/open \"$0\"" : "sleep 1; /usr/bin/open \"$0\" --args \"$@\""
        process.arguments = ["-c", script, path] + arguments
        try? process.run()
        AppTermination.terminate()
    }

    package static func requestScreenRecording() {
        PermissionsModel.shared.awaitGrant()
        _ = CGRequestScreenCaptureAccess()
    }

    package enum Pane: String {
        case accessibility = "Privacy_Accessibility"
        case screenRecording = "Privacy_ScreenCapture"
        case automation = "Privacy_Automation"
        case microphone = "Privacy_Microphone"
        case camera = "Privacy_Camera"
        case speechRecognition = "Privacy_SpeechRecognition"
    }

    package static func open(_ pane: Pane) {
        PermissionsModel.shared.awaitGrant()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }
}
