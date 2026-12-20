// swift-tools-version:5.9
// MU Stream — окрема програма під GPL-3.0 (див. LICENSE). Нічого з Mac Utils не імпортує.
import Foundation
import PackageDescription

// OpenSSL і Opus лінкуються статично з Homebrew; шляхи можна задати змінними середовища.
let env = ProcessInfo.processInfo.environment
let openssl = env["MUSTREAM_OPENSSL"] ?? "/opt/homebrew/opt/openssl@3"
let opus = env["MUSTREAM_OPUS"] ?? "/opt/homebrew/opt/opus"
let common = "moonlight-common-c"

let package = Package(
    name: "MUStream",
    platforms: [.macOS("15.0")],
    targets: [
        // moonlight-common-c + enet + nanors, без змін (Vendor/UPSTREAM.md).
        .target(
            name: "CMoonlight",
            path: "Vendor",
            exclude: ["UPSTREAM.md", "\(common)/LICENSE.txt", "\(common)/README.md", "\(common)/CMakeLists.txt",
                      "\(common)/enet/LICENSE", "\(common)/enet/README", "\(common)/enet/win32.c",
                      "\(common)/nanors/LICENSE", "\(common)/nanors/README.md"],
            sources: ["\(common)/src", "\(common)/enet", "\(common)/nanors/rs.c",
                      "\(common)/nanors/deps/obl/oblas_common.c", "\(common)/nanors/deps/obl/oblas_lite.c"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("\(common)/src"), .headerSearchPath("\(common)/enet/include"),
                .headerSearchPath("\(common)/nanors"), .headerSearchPath("\(common)/nanors/deps"),
                .headerSearchPath("\(common)/nanors/deps/obl"),
                .define("HAS_SOCKLEN_T"), .define("HAS_FCNTL"), .define("HAS_IOCTL"), .define("HAS_POLL"),
                .define("HAS_GETADDRINFO"), .define("HAS_GETNAMEINFO"), .define("HAS_INET_PTON"), .define("HAS_INET_NTOP"),
                .define("HAS_MSGHDR_FLAGS"), .define("NDEBUG"),
                .unsafeFlags(["-I\(openssl)/include", "-w"]),
            ],
            // -w: бібліотеки Homebrew зібрані під версію macOS цього Mac — попередження на кожен файл. Наслідок у README.
            linkerSettings: [.linkedLibrary("expat"), .unsafeFlags(["\(openssl)/lib/libssl.a", "\(openssl)/lib/libcrypto.a", "-Xlinker", "-w"])]
        ),
        // HTTP(S) до Sunshine з закріпленим сертифікатом, журнал бібліотеки, декодер Opus.
        .target(
            name: "CStreamGlue",
            dependencies: ["CMoonlight"],
            path: "Sources/CStreamGlue",
            cSettings: [.unsafeFlags(["-I\(openssl)/include", "-I\(opus)/include/opus"])],
            linkerSettings: [.unsafeFlags(["\(opus)/lib/libopus.a"])]
        ),
        // Логіка без системи й без C: протокол керування, стан підключення, клавіші, розбір відповідей ПК.
        .target(name: "MUStreamCore", path: "Sources/MUStreamCore"),
        // Мережа, відео, звук.
        .target(name: "MUStreamEngine", dependencies: ["MUStreamCore", "CMoonlight", "CStreamGlue"], path: "Sources/MUStreamEngine"),
        .executableTarget(name: "MUStream", dependencies: ["MUStreamCore", "MUStreamEngine"], path: "Sources/MUStream"),
        .testTarget(name: "MUStreamCoreTests", dependencies: ["MUStreamCore"], path: "Tests/MUStreamCoreTests"),
        // Несправжній Sunshine на 127.0.0.1 для тестів зв’язування й запитів. У програму не входить.
        .target(name: "CFakeHost", dependencies: ["CMoonlight"], path: "Tests/CFakeHost", cSettings: [.unsafeFlags(["-I\(openssl)/include"])]),
        .testTarget(name: "MUStreamEngineTests", dependencies: ["MUStreamEngine", "MUStreamCore", "CFakeHost"], path: "Tests/MUStreamEngineTests"),
        .testTarget(name: "MUStreamTests", dependencies: ["MUStream", "MUStreamCore", "MUStreamEngine", "CFakeHost"], path: "Tests/MUStreamTests"),
    ]
)
