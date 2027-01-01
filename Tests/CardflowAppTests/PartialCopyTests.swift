import Testing
import Foundation
import CardFormatKit
import CardFormatXPC
@testable import CardflowApp
@testable import OffloadKit

/// Nenhuma tela pode sugerir formatar um cartão com arquivos que só existem nele.
@MainActor @Suite struct PartialCopyTests {
    func preview(selected: Int, present: Int = 0, left: [FileType: Int] = [:], media: Bool = true) -> OffloadPreview {
        var pv = OffloadPreview(photos: 0, videos: selected, audios: 0, cinema: 0, junk: 0, selectedCount: selected,
                                totalBytes: 1, unrecognized: [], shortfalls: [], alreadyPresent: present)
        pv.leftAfterCopy = left; pv.cardHasMedia = media
        return pv
    }
    func outcome(left: Int, cameras: Int = 0) -> OffloadOutcome {
        OffloadOutcome(verifiedCount: 8, failures: [], unrecognized: [], skipped: [], filesLeft: left, cameraFilesLeft: cameras)
    }

    @Test func copiaParcialEhNeutraENuncaLiberaFormatar() throws {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.phase = .finished(outcome(left: 298))
        #expect(c.badge == .partial && !m.canFormat(c))
        #expect(c.statusLine.contains("298"))
        let done = try #require(CompletedCard.make(from: c, destinations: [], live: true, formattingAvailable: true))
        #expect(done.verdict == .partial(298) && done.badge == .partial)
        #expect(!done.steps.contains { $0.kind == .formatted })
        // com câmera de outra pessoa no cartão o aviso continua forte
        c.phase = .finished(outcome(left: 4, cameras: 4))
        #expect(c.badge == .warning && !m.canFormat(c))
    }

    @Test func jaCopiadoSoLiberaComOCartaoTodoSalvo() {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.phase = .ready
        c.preview = preview(selected: 3, present: 3, left: [.photo: 4])
        #expect(c.isAlreadyCopied && !c.isWholeCardSaved && !m.canFormat(c) && c.badge == .partial)
        c.preview = preview(selected: 3, present: 3)
        #expect(c.isWholeCardSaved && m.canFormat(c) && c.badge == .verified)
    }

    @Test func filtroQueEscondeTudoNaoEhCartaoVazio() {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.phase = .ready
        c.preview = preview(selected: 0, left: [.photo: 27])
        #expect(!c.isEmpty && c.isNothingSelected && !m.isFreshReady(c))
        c.preview = preview(selected: 0, media: false)
        #expect(c.isEmpty && !c.isNothingSelected)
    }

    @Test func copiarORestoTiraOsFiltrosEMandaCopiar() {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.mediaChoice = .video
        c.captureDateFilter = .singleDay(Date())
        c.phase = .finished(outcome(left: 298))
        #expect(m.canSelectEverything(c))
        m.copyEverything(c)
        #expect(c.phase == .ready && c.mediaChoice == .both && c.captureDateFilter == .all && c.copiesWhenReady)
        #expect(!m.canSelectEverything(c))
    }

    /// Arquivo novo com o cartão conectado: a contagem por câmera na tela tem de acompanhar.
    @Test func contagemPorCameraAcompanhaOCartao() {
        let c = AppModel.withTestCard().cards[0]
        func photos(_ n: Int) -> [MediaFile] {
            (0..<n).map { .init(sourceURL: URL(fileURLWithPath: "/x/\($0)"), relPath: "DCIM/100MSDCF/\($0).ARW", size: 1, type: .photo, captureDate: Date()) }
        }
        c.scanned = photos(1)
        #expect(c.cameraEntries.map(\.photos) == [1])
        final class Flag: @unchecked Sendable { var on = false }
        let redraws = Flag()
        withObservationTracking { _ = c.cameraEntries } onChange: { redraws.on = true }   // já guardada, como na tela
        c.scanned = photos(2)
        #expect(redraws.on && c.cameraEntries.map(\.photos) == [2])
    }

    @Test func filtrarUmCartaoNaoMudaOPadraoDoProximo() {
        let m = AppModel.withTestCard(), c = m.cards[0]
        m.setMediaChoice(.video, for: c)
        #expect(c.mediaChoice == .video && m.defaultMediaChoice == .both)
    }

    @Test func extrasPendentesTiramOVerdeEDevolvemOBotaoCopiar() {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        var pv = preview(selected: 3, present: 3)
        pv.pendingExtras = 2
        c.preview = pv
        #expect(!c.isAlreadyCopied && !c.isWholeCardSaved && !m.canFormat(c) && c.isResume && c.badge != .verified)
        // com um filtro escondendo tudo, os extras também contam como "só no cartão"
        var none = preview(selected: 0)
        none.pendingExtras = 2
        c.preview = none
        #expect(c.isNothingSelected && c.onlyOnCardNow == 2 && !m.canStart(c))
    }

    /// Depois de "Voltar", a câmera deixada de fora mantém o aviso laranja.
    @Test func cameraDeixadaContinuaLaranjaDepoisDeVoltar() throws {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        var pv = preview(selected: 3, present: 3, left: [.photo: 4])
        c.preview = pv
        #expect(!c.leavesCameraBehind && c.badge == .partial)
        pv.cameraLeftAfterCopy = 4
        c.preview = pv
        #expect(c.leavesCameraBehind && c.badge == .warning && !m.canFormat(c))
        #expect(c.statusLine == String(localized: "card.status.verifiedKept"))
    }

    @Test func travaQueRecusaTiraOVerdeDeTodasAsTelas() throws {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.phase = .finished(outcome(left: 0))
        #expect(c.badge == .verified)
        c.formatState = .blocked(["DCIM/A.ARW", "DCIM/B.ARW"])
        let done = try #require(CompletedCard.make(from: c, destinations: [], live: true, formattingAvailable: true))
        #expect(c.badge == .warning && done.verdict == .refused(2) && done.badge == .warning)
        #expect(!done.steps.contains { $0.kind == .formatted })
    }

    /// A trava não conseguiu reler o cartão: não formata, e o resultado da cópia continua na tela.
    @Test func releituraQueFalhaNaoApagaOResultadoDaCopia() async throws {
        let fake = FakeFormatter(), m = AppModel.withTestCard(formatter: fake), c = m.cards[0]
        let gone = FileManager.default.temporaryDirectory.appendingPathComponent("nao-existe-" + UUID().uuidString)
        c.offloadContext = AppModel.OffloadContext(
            cardURL: gone, cardName: "A001", wholeDiskBSD: "disk99", volumeUUID: nil, preset: .factoryDefault,
            choices: CopyChoices(chosenMedia: .both, capturedIn: nil), destinations: [gone])
        c.phase = .finished(outcome(left: 0))
        m.requestFormat(c)
        while c.formatState == .checking { await Task.yield() }
        guard case .unreadable = c.formatState, case .finished = c.phase else { Issue.record("\(c.formatState) \(c.phase)"); return }
        #expect(c.badge == .warning && fake.requests.isEmpty)
    }

    /// Mexeu na escolha antes de a prévia do "Copiar o resto" chegar: a cópia não começa sozinha.
    @Test func mudarAEscolhaCancelaACopiaAutomatica() {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.mediaChoice = .video
        m.copyEverything(c)
        #expect(c.copiesWhenReady && !m.canSelectEverything(c))
        m.setMediaChoice(.photo, for: c)
        #expect(m.canSelectEverything(c) && !c.copiesWhenReady)
    }

    /// Mudou a escolha e mandou copiar logo em seguida: a cópia espera a conta nova, que decide se formata no fim.
    @Test func copiarLogoDepoisDeMudarAEscolhaEsperaAConta() throws {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        let ssd = ExternalVolume(url: URL(fileURLWithPath: "/Volumes/SSD"), name: "SSD", isRemovable: false, isInternal: false,
                                 physicalDeviceID: "disk9", volumeUUID: "SSD")
        m.watcher.volumes = [ssd]; m.forcedDestinations = [ssd.id]
        m.setUserDestination(ssd.url)
        c.preview = preview(selected: 3)
        m.setMediaChoice(.video, for: c)
        try #require(m.canStart(c) && c.previewPending)
        m.enqueueCopy(c)
        #expect(c.phase == .ready && c.copiesWhenReady && c.offloadContext == nil)
    }

    /// Duas cópias do mesmo cartão, com a câmera gravando (e reescrevendo o índice) no meio: formatar anota as
    /// duas. A de antes de ele ser apagado, não.
    @Test func formatarAnotaSoOsRegistrosDaGravacaoAtual() throws {
        func record(_ id: String, _ files: [(String, FileType, Int64)]) -> Manifest {
            Manifest(schemaVersion: 2, offloadId: id, appVersion: "1.0.4", presetName: "P", camera: "FX30",
                     startedAt: Date(), finishedAt: Date(),
                     source: .init(volumeName: "A001", fingerprint: id, fileCount: files.count, bytes: 1, volumeID: "V"), destinations: [],
                     files: files.map { .init(sourceRelPath: $0.0, destRelPath: "Job/" + $0.0, type: $0.1, bytes: $0.2,
                                              xxhash64: "00", status: "verified") },
                     unrecognized: [], totals: .init(photos: 0, videos: 1, audio: 0, sidecars: 1, verified: 1, failed: 0, skipped: 0))
        }
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("anota-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: d) }
        var preset = Preset.factoryDefault; preset.evento = "Job"
        let store = ManifestStore()
        for m in [record("antes", [("C1.MP4", .video, 999)]), record("a", [("C1.MP4", .video, 10), ("MEDIAPRO.XML", .sidecar, 3)]),
                  record("b", [("C2.MP4", .video, 20), ("MEDIAPRO.XML", .sidecar, 5)])] {
            _ = try store.write(m, eventRootIn: d, eventName: "Job")
        }
        let card = [("C1.MP4", FileType.video, Int64(10)), ("C2.MP4", .video, 20), ("MEDIAPRO.XML", .sidecar, 5)].map {
            MediaFile(sourceURL: d.appendingPathComponent($0.0), relPath: $0.0, size: $0.2, type: $0.1, captureDate: Date())
        }
        let ctx = AppModel.OffloadContext(cardURL: d, cardName: "A001", wholeDiskBSD: nil, volumeUUID: "V", preset: preset,
                                          choices: CopyChoices(chosenMedia: .both, capturedIn: nil), destinations: [d])
        let found = Set(AppModel.findManifestPaths(scanned: card, ctx: ctx))
        let ids = store.loadAllWithURLs(eventRootIn: d, eventName: "Job").filter { found.contains($0.url.path) }.map(\.manifest.offloadId)
        #expect(Set(ids) == ["a", "b"])
    }

    /// Até a 1.0.3, filtrar um cartão gravava a escolha como padrão. Quem atualiza não pode ficar preso nela.
    @Test func filtroHerdadoDaVersaoAnteriorNaoViraPadrao() throws {
        let m = AppModel.withTestCard()
        try m.sessionStore.save(Session(lastMediaChoice: "video"))
        m.restoreSession()
        #expect(m.defaultMediaChoice == .both)
        m.defaultMediaChoice = .photo   // escolhido nos Ajustes: esse vale na próxima abertura
        m.savePresetSelection()
        m.defaultMediaChoice = .both
        m.restoreSession()
        #expect(m.defaultMediaChoice == .photo)
    }

    /// Outro cartão ocupou o caminho do que foi copiado: o app não pode ejetar esse outro.
    @Test func naoEjetaOutroCartaoNoMesmoCaminho() throws {
        let here = URL(fileURLWithPath: "/"), id = try #require(CardFingerprint.volumeIdentity(of: here))
        func session(_ uuid: String?, disk: String? = nil) -> CardSession {
            CardSession(volume: ExternalVolume(url: here, name: "X", isRemovable: true, isInternal: false,
                                               physicalDeviceID: disk, volumeUUID: uuid))
        }
        #expect(AppModel.stillHolds(session(id)) && AppModel.stillHolds(session(nil)))
        let other = session("OUTRO-CARTAO")
        #expect(!AppModel.stillHolds(other))
        // formatar troca a identidade do volume: aí quem responde é o disco físico
        other.formattedAt = Date()
        #expect(AppModel.stillHolds(other))
        let disk: String = try #require(PhysicalDisk.wholeDiskBSD(for: here))
        let same = session("ANTES", disk: disk)
        same.formattedAt = Date()
        #expect(AppModel.stillHolds(same))
        let taken = session(id, disk: "disk-de-outro-leitor")
        taken.formattedAt = Date()
        #expect(!AppModel.stillHolds(taken))
    }

    // MARK: cartão que não abre

    @Test func erroDeLeituraNaoViraVazio() {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.phase = .scanning
        m.scanFinished(c, .failure(OffloadError.cardUnreadable("DCIM/100MSDCF")), wholeDiskBytes: nil)
        guard case .unreadable(let message) = c.phase else { Issue.record("fase \(c.phase)"); return }
        #expect(message.contains("DCIM/100MSDCF"))
        #expect(!c.isEmpty && !m.canStart(c) && !m.canFormat(c) && c.badge == .warning && m.canRescan(c))
    }

    // MARK: confirmação que ficou aberta

    /// Entre abrir a confirmação e clicar em Formatar, apareceu uma foto: tem que recusar.
    @Test func confirmarConfereDeNovo() async throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("confirma-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let cardURL = root.appendingPathComponent("CARD"), dest = root.appendingPathComponent("SSD")
        func put(_ rel: String) throws {
            let u = cardURL.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(rel.utf8).write(to: u)
        }
        try put("DCIM/100MSDCF/DSC00001.ARW")
        var preset = Preset.factoryDefault; preset.evento = "Job"
        _ = try CopyService(preset: preset, spaceProvider: VolumeFreeSpace())
            .run(cardRoot: cardURL, chosenMedia: .both, destinations: [dest], camera: "A")

        let fake = FakeFormatter(), m = AppModel.withTestCard(formatter: fake), c = m.cards[0]
        c.offloadContext = AppModel.OffloadContext(
            cardURL: cardURL, cardName: "A001", wholeDiskBSD: "disk99", volumeUUID: nil, preset: preset,
            choices: CopyChoices(chosenMedia: .both, capturedIn: nil), destinations: [dest], wholeDiskBytes: 64_000_000_000)
        c.formatState = .confirming(CardWipeReport())
        try put("DCIM/100MSDCF/DSC00002.ARW")
        await m.confirmFormat(c)
        #expect(c.formatState == .blocked(["DCIM/100MSDCF/DSC00002.ARW"]))
        #expect(fake.requests.isEmpty)
    }

    // MARK: sair no meio

    @Test func sairPerguntaDuranteACopiaEEsperaAFormatacao() {
        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0], delegate = AppDelegate()
        delegate.model = m
        #expect(m.quitCheck == .now && delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
        c.phase = .running(OffloadProgress(phase: .copying, filesDone: 0, filesTotal: 1, bytesDone: 0, bytesTotal: 1))
        #expect(m.quitCheck == .confirmStop && !delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
        c.phase = .queued
        #expect(m.quitCheck == .confirmStop)
        c.formatState = .formatting(.validating)
        #expect(m.quitCheck == .waitFormatting && !delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
    }

    /// O cartão saiu do Mac com a cópia ainda sendo conferida: sair do app continua perguntando.
    @Test func cartaoTiradoNoMeioAindaContaComoTrabalho() async {
        let m = AppModel.withTestCard(), gate = AsyncStream<Void>.makeStream()
        m.queue = CopyQueue { _ in for await _ in gate.stream {} }
        m.queue.enqueue("cartao-que-saiu")
        m.cards = []
        #expect(m.isWorking && m.quitCheck == .confirmStop)
        gate.continuation.finish()
        await m.stopAllCopies()
        #expect(!m.isWorking && m.quitCheck == .now)
    }

    /// "Parar e sair" só segue depois que o registro parcial existe no destino.
    @Test func pararTudoEsperaORegistroDaCopia() async throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("parar-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let cardURL = root.appendingPathComponent("CARD/DCIM/100MSDCF"), dest = root.appendingPathComponent("SSD")
        try fm.createDirectory(at: cardURL, withIntermediateDirectories: true)
        for i in 1...60 { try Data(repeating: UInt8(i), count: 4 << 20).write(to: cardURL.appendingPathComponent("DSC000\(10 + i).ARW")) }
        var preset = Preset.factoryDefault; preset.evento = "Job"

        let m = AppModel.withTestCard(formatter: FakeFormatter()), c = m.cards[0]
        c.offloadContext = AppModel.OffloadContext(
            cardURL: root.appendingPathComponent("CARD"), cardName: "A001", wholeDiskBSD: nil, volumeUUID: nil, preset: preset,
            choices: CopyChoices(chosenMedia: .both, capturedIn: nil), destinations: [dest])
        c.phase = .queued
        m.queue.enqueue(c.sessionID.uuidString)
        while c.offloadTask == nil { await Task.yield() }
        let copy = try #require(c.offloadTask)
        // fora da linha principal: cancela assim que o primeiro arquivo fica pronto no destino
        let firstArrived = await Task.detached {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                let files = fm.enumerator(at: dest, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
                if files.contains(where: { $0.pathExtension == "ARW" }) { copy.cancel(); return true }
                usleep(500)
            }
            return false
        }.value
        #expect(firstArrived)
        await m.stopAllCopies()
        #expect(!m.isWorking && m.quitCheck == .now)
        let record = try #require(try ManifestStore().loadAll(eventRootIn: dest, eventName: "Job").first)
        #expect(record.interrupted && !record.files.isEmpty && record.files.count < 60 && record.leftOnCard == nil)
    }
}
