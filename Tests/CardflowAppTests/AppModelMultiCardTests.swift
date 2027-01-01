import Testing
import Foundation
@testable import CardflowApp
@testable import OffloadKit

@MainActor @Suite struct AppModelMultiCardTests {
    func tmp(_ name: String) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("multi-\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    /// Pasta que parece cartão de câmera (DCIM com fotos).
    func cardDir(_ name: String, photos: Int = 3) throws -> ExternalVolume {
        let root = try tmp(name)
        let dcim = root.appendingPathComponent("DCIM/100MSDCF")
        try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)
        for i in 1...photos {
            try Data((0..<2048).map { UInt8(($0 + i + name.count) & 0xFF) }).write(to: dcim.appendingPathComponent("\(name)_\(i).JPG"))
        }
        return ExternalVolume(url: root, name: name, isRemovable: true, isInternal: false, totalBytes: 64_000_000_000,
                              physicalDeviceID: "disk-\(name)", volumeUUID: UUID().uuidString)
    }
    func destDir() throws -> ExternalVolume {
        ExternalVolume(url: try tmp("SSD"), name: "SSD", isRemovable: false, isInternal: false,
                       totalBytes: 2_000_000_000_000, physicalDeviceID: "disk-ssd", volumeUUID: UUID().uuidString)
    }
    func waitUntil(_ cond: () -> Bool) async {
        for _ in 0..<1000 where !cond() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    func isReady(_ c: CardSession) -> Bool { c.phase == .ready && c.preview != nil && !c.previewPending }

    @Test func umaSessaoPorCartaoESomeQuandoSai() async throws {
        let a = try cardDir("A001"), b = try cardDir("B002")
        let m = AppModel(formatter: FakeFormatter())
        m.watcher.volumes = [a, b]; m.reconcileVolumes()
        #expect(m.cards.map(\.volume.name) == ["A001", "B002"])
        #expect(m.selectedCard?.volume.name == "A001")
        await waitUntil { m.cards.allSatisfy { $0.phase == .ready } }
        #expect(m.cards.allSatisfy { $0.scanned?.count == 3 })
        m.selection = .card(b.id)
        #expect(m.selectedCard?.volume.name == "B002")
        m.watcher.volumes = [b]; m.reconcileVolumes()
        #expect(m.cards.map(\.volume.name) == ["B002"])
    }

    @Test func trocarMidiaRecalculaSemReler() async throws {
        let a = try cardDir("A001"), d = try destDir()
        let m = AppModel(formatter: FakeFormatter())
        m.watcher.volumes = [a, d]; m.reconcileVolumes()
        let card = try #require(m.cards.first)
        await waitUntil { isReady(card) }
        let scanned = card.scanned
        m.setMediaChoice(.video, for: card)
        await waitUntil { card.preview?.photos == 0 && card.preview?.selectedCount == 0 }
        #expect(card.preview?.selectedCount == 0)
        #expect(card.scanned == scanned)   // a lista do cartão não foi relida
    }

    /// Mandou copiar com a conta ainda a caminho e o backup caiu nesse intervalo: a cópia não pode começar
    /// sozinha só no principal (e formatar o cartão no fim). Com os mesmos discos, ela começa.
    @Test(arguments: [true, false])
    func copiaQueEsperaSoComecaComOsMesmosDiscos(_ backupFalls: Bool) async throws {
        let a = try cardDir("A001"), d = try destDir()
        let b = ExternalVolume(url: try tmp("BACKUP"), name: "BACKUP", isRemovable: false, isInternal: false,
                               totalBytes: 2_000_000_000_000, physicalDeviceID: "disk-backup", volumeUUID: UUID().uuidString)
        let m = AppModel(formatter: FakeFormatter())
        m.queue = CopyQueue { _ in }   // só interessa se a cópia foi pedida
        m.watcher.volumes = [a, d, b]; m.forcedDestinations = [d.id, b.id]
        m.reconcileVolumes()
        m.setUserDestination(d.url); m.setBackup(b.url)
        let card = try #require(m.cards.first)
        await waitUntil { isReady(card) }
        try #require(m.offloadDestinations.count == 2)

        m.setMediaChoice(.photo, for: card)
        m.enqueueCopy(card)
        #expect(card.copiesWhenReady && m.isWorking && m.quitCheck == .confirmStop)   // fechar a janela não joga o pedido fora
        m.watcher.volumes = backupFalls ? [a, d] : [a, b, d]
        m.reconcileVolumes()
        await waitUntil { !card.previewPending }
        #expect(!card.copiesWhenReady)
        #expect(card.phase == (backupFalls ? .ready : .queued))
        #expect(card.offloadContext?.destinations.count == (backupFalls ? nil : 2))
    }

    /// "Parar e sair" também desiste da cópia que ainda esperava a conta.
    @Test func pararTudoDesisteDaCopiaQueEspera() async throws {
        let a = try cardDir("A001"), d = try destDir()
        let m = AppModel(formatter: FakeFormatter())
        m.queue = CopyQueue { _ in }
        m.watcher.volumes = [a, d]; m.reconcileVolumes()
        let card = try #require(m.cards.first)
        await waitUntil { isReady(card) }
        m.setMediaChoice(.photo, for: card)
        m.enqueueCopy(card)
        try #require(card.copiesWhenReady)
        await m.stopAllCopies()
        #expect(!m.isWorking && m.quitCheck == .now)
        await waitUntil { !card.previewPending }
        #expect(card.phase == .ready && card.offloadContext == nil)
    }

    @Test func filaCopiaOsDoisCartoesUmDepoisDoOutro() async throws {
        let a = try cardDir("A001"), b = try cardDir("B002"), d = try destDir()
        let m = AppModel(formatter: FakeFormatter())
        m.watcher.volumes = [a, b, d]; m.reconcileVolumes()
        #expect(m.destinationURL == d.url)
        await waitUntil { m.cards.allSatisfy(isReady) }
        #expect(m.readyToCopyCount == 2)
        m.enqueueAll()
        #expect(m.cards.contains { $0.phase == .queued })   // o 2º espera a vez
        await waitUntil { m.cards.allSatisfy { if case .finished = $0.phase { return true }; return false } }
        for c in m.cards {
            guard case .finished(let o) = c.phase else { Issue.record("não terminou: \(c.volume.name)"); continue }
            #expect(o.verifiedCount == 3 && o.failures.isEmpty)
        }
        await waitUntil { m.history.items.count == 2 }
        #expect(m.history.items.count == 2)
        // o projeto tem um relatório só com os dois cartões
        let report = d.url.appendingPathComponent(m.effectiveEvento).appendingPathComponent(ProjectReport.fileName(locale: AppLocale.effective))
        let html = try String(contentsOf: report, encoding: .utf8)
        #expect(html.contains("A001") && html.contains("B002"))
    }

    @Test func cartaoQueSaiDepoisDeCopiadoViraConcluidoEEntraEmRecentes() async throws {
        let a = try cardDir("A001"), d = try destDir()
        let m = AppModel(formatter: FakeFormatter())
        m.watcher.volumes = [a, d]; m.reconcileVolumes()
        let card = try #require(m.cards.first)
        m.selection = .card(card.id)
        await waitUntil { isReady(card) }
        m.enqueueCopy(card)
        await waitUntil { if case .finished = card.phase { return true }; return false }
        m.watcher.volumes = [d]; m.reconcileVolumes()
        #expect(m.cards.isEmpty)
        guard case .completed(let id)? = m.selection, let done = m.completedCard(id: id) else {
            Issue.record("seleção não foi pro resumo de concluído"); return
        }
        #expect(done.name == "A001")
        #expect(done.steps.map(\.kind).starts(with: [.copied, .verified]))
        await waitUntil { !m.history.items.isEmpty }
        #expect(m.history.items.first?.title == "A001")
    }
}
