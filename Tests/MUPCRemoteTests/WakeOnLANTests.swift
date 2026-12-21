import XCTest
import MUL10n
@testable import MUPCRemote

/// «Разбудить ПК» (§6.7): пакет, «та же сеть», подписи.
final class WakeOnLANTests: XCTestCase {
    func testMagicPacket() throws {
        let mac: [UInt8] = [0x0A, 0x1B, 0x2C, 0x3D, 0x4E, 0x5F]
        let p = try XCTUnwrap(WakeOnLAN.packet(mac: mac))
        XCTAssertEqual(p.count, 102)
        XCTAssertEqual(Array(p.prefix(6)), [UInt8](repeating: 0xFF, count: 6))
        for i in 0..<16 { XCTAssertEqual(Array(p[(6 + i * 6)..<(12 + i * 6)]), mac) }
        XCTAssertNil(WakeOnLAN.packet(mac: [1, 2, 3]))
    }

    func testSameNetworkGivesBroadcast() {
        let home = [WakeOnLAN.Interface(address: "192.168.1.31", prefix: 24)]
        XCTAssertEqual(WakeOnLAN.broadcast(pcIP: "192.168.1.20", pcPrefix: 24, mac: home), "192.168.1.255")
        XCTAssertEqual(WakeOnLAN.broadcast(pcIP: "10.0.5.20", pcPrefix: 22, mac: [.init(address: "10.0.6.1", prefix: 22)]), "10.0.7.255")
    }

    func testOtherNetworkOrTailscaleOnlyGivesNil() {
        XCTAssertNil(WakeOnLAN.broadcast(pcIP: "192.168.1.20", pcPrefix: 24, mac: [.init(address: "192.168.0.31", prefix: 24)]), "другая сеть")
        XCTAssertNil(WakeOnLAN.broadcast(pcIP: "192.168.1.20", pcPrefix: 24, mac: []), "только Tailscale (его адаптер не в списке)")
        XCTAssertNil(WakeOnLAN.broadcast(pcIP: "192.168.1.20", pcPrefix: 16, mac: [.init(address: "192.168.2.31", prefix: 24)]),
                     "по маске Mac — другая сеть")
        XCTAssertNil(WakeOnLAN.broadcast(pcIP: "192.168.1.20", pcPrefix: 24, mac: [.init(address: "192.168.1.20", prefix: 24)]),
                     "свой же адрес — не ПК")
        XCTAssertNil(WakeOnLAN.broadcast(pcIP: "pc", pcPrefix: 24, mac: [.init(address: "192.168.1.31", prefix: 24)]))
    }

    func testIPv4Parsing() {
        XCTAssertEqual(WakeOnLAN.ipv4("192.168.1.20"), 0xC0A8_0114)
        XCTAssertEqual(WakeOnLAN.text(0xC0A8_01FF), "192.168.1.255")
        for bad in ["1.2.3", "1.2.3.256", "a.b.c.d", "1..2.3", ""] { XCTAssertNil(WakeOnLAN.ipv4(bad), bad) }
        XCTAssertEqual(WakeOnLAN.mask(24), 0xFFFF_FF00)
    }

    func testWakeShownOnlyForPairedOfflinePC() {
        var pc = PCRemoteInfo(id: "main", name: "ПК", host: "pc", link: .offline(since: nil), rdpPort: false, wake: .ready)
        XCTAssertTrue(pc.showsWake)
        pc.rdpPort = true
        XCTAssertFalse(pc.showsWake, "порт RDP отвечает — ПК в сети")
        pc.rdpPort = false; pc.link = .online
        XCTAssertFalse(pc.showsWake)
        pc.link = .offline(since: nil); pc.wake = nil
        XCTAssertFalse(pc.showsWake, "без связи MU Link будить некого")
    }

    /// «Разбудить» в строке ПК — только если включено в Параметрах (по умолчанию нет, решение 21.12) и ПК её предлагает.
    @MainActor
    func testWakeRowOnlyWhenEnabled() {
        var pc = PCRemoteInfo(id: "main", name: "ПК", host: "pc", link: .offline(since: nil), rdpPort: false, wake: .ready)
        XCTAssertFalse(PCRemoteMenuSection.wakeVisible(pc, enabled: false), "по умолчанию — не показывать")
        XCTAssertTrue(PCRemoteMenuSection.wakeVisible(pc, enabled: true))
        pc.wake = .otherNetwork
        XCTAssertTrue(PCRemoteMenuSection.wakeVisible(pc, enabled: true), "серая кнопка с подсказкой — тоже по настройке")
        XCTAssertFalse(PCRemoteMenuSection.wakeVisible(pc, enabled: false))
        pc.rdpPort = true
        XCTAssertFalse(PCRemoteMenuSection.wakeVisible(pc, enabled: true), "ПК в сети — будить нечего")
    }

    func testWakeHints() {
        let before = MUL10n.language
        defer { MUL10n.language = before }
        MUL10n.language = .ru
        XCTAssertEqual(PCRemoteText.wakeHint(.otherNetwork), "Mac не в той же сети, что ПК — через Tailscale не разбудить")
        XCTAssertEqual(PCRemoteText.wokeUp("Мини-ПК"), "«Мини-ПК» проснулся")
        MUL10n.language = .en
        XCTAssertEqual(PCRemoteText.wakeHint(.otherNetwork), "This Mac isn’t on the PC’s network — can’t wake it over Tailscale")
    }
}
