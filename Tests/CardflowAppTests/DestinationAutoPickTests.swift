import Testing
import Foundation
@testable import CardflowApp
@testable import OffloadKit

@MainActor @Suite struct DestinationAutoPickTests {
    func tmpVolume(_ name: String, bytes: Int64, traits: DeviceTraits) -> ExternalVolume {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("autopick-\(UUID().uuidString)/\(name)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ExternalVolume(url: dir, name: name, isRemovable: true, isInternal: false, totalBytes: bytes,
                              physicalDeviceID: "disk-\(name)", traits: traits)
    }

    @Test func cartaoVazioNuncaEhDestinoMesmoSendoOMaior() {
        let sd = tmpVolume("Untitled", bytes: 128_000_000_000,
                           traits: DeviceTraits(protocolName: "Secure Digital", deviceModel: "SD Card Reader", mediaName: nil,
                                                isRemovableMedia: true, isInternalDevice: true, fileSystem: "exfat"))
        let ssd = tmpVolume("SSD", bytes: 12_000_000_000,
                            traits: DeviceTraits(protocolName: "USB", deviceModel: "Samsung PSSD T7", mediaName: nil,
                                                 isRemovableMedia: false, isInternalDevice: false, fileSystem: "apfs"))
        let m = AppModel(formatter: FakeFormatter())
        m.watcher.volumes = [sd, ssd]
        m.reconcileVolumes()
        #expect(m.destinations.allSatisfy { $0.url != sd.url })
        #expect(m.sources.contains { $0.url == sd.url })
        #expect(m.destinationURL == ssd.url)
    }

    @Test func cartaoForcadoComoDestinoNaoEhEscolhidoSozinho() {
        let sd = tmpVolume("Untitled", bytes: 128_000_000_000,
                           traits: DeviceTraits(protocolName: "Secure Digital", deviceModel: nil, mediaName: nil,
                                                isRemovableMedia: true, isInternalDevice: true, fileSystem: "exfat"))
        let m = AppModel(formatter: FakeFormatter())
        m.watcher.volumes = [sd]
        m.useAsDestination(sd)            // escolha explícita do usuário: entra na lista
        m.destinationURL = nil
        m.reconcileVolumes()
        #expect(m.destinations.contains { $0.url == sd.url })
        #expect(m.destinationURL != sd.url)   // mas o automático não pega cartão
    }
}

/// O destino que a pessoa escolheu volta quando ela reabre o app, também quando é uma pasta.
@MainActor @Suite(.serialized) struct RememberedDestinationTests {
    private func folder(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lembrado-\(UUID().uuidString)/\(name)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return AppModel.normalizeFolderURL(dir)
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }
    /// Um app que acabou de abrir, como o de verdade: as pastas são checadas em segundo plano.
    private func reopened(_ session: URL, folders: [URL]) -> AppModel {
        let m = AppModel(formatter: FakeFormatter(), sessionFile: session)
        m.customFolders = folders
        m.resolvedCustomFolders = []
        m.detectInBackground = true
        m.refreshCustomFolders()
        m.restoreSession()
        m.reconcileVolumes()
        return m
    }

    @Test func aPastaEscolhidaVoltaAoReabrirSemPassarPelaMesa() async throws {
        let dir = try folder("CAM A")
        let session = dir.deletingLastPathComponent().appendingPathComponent("session.json")
        let before = AppModel(formatter: FakeFormatter(), sessionFile: session)
        defer { before.customFolders = [] }
        before.customFolders = []
        before.addDestinationFolder(dir)
        #expect(before.destinationURL == dir)

        let m = reopened(session, folders: [dir])
        #expect(m.destinationURL == nil)          // ainda checando: não escolhe outro no lugar
        try await waitUntil { m.destinationURL != nil }
        #expect(m.destinationURL == dir)
        #expect(!m.destWasAutoSelected)
    }

    @Test func aPastaDeBackupTambemVolta() async throws {
        let main = try folder("SSD"), backup = try folder("BACKUP")
        let session = main.deletingLastPathComponent().appendingPathComponent("session.json")
        try SessionStore(fileURL: session).save(Session(destinationBindings: [
            "backup": DiskBinding(volumeUUID: nil, lastKnownPath: backup.path)]))
        let m = reopened(session, folders: [backup])
        defer { m.customFolders = [] }
        #expect(m.preferredBackup?.lastKnownPath == backup.path)
        try await waitUntil { !m.resolvedCustomFolders.isEmpty }
        #expect(m.backupURL == backup || m.samePhysicalDisk(backup, m.destinationURL))
    }

    @Test func pastaNumDiscoDesligadoVoltaQuandoODiscoEntra() throws {
        let dir = try folder("CAM B")
        let away = dir.deletingLastPathComponent().appendingPathComponent("fora")
        let m = AppModel(formatter: FakeFormatter())
        defer { m.customFolders = [] }
        m.customFolders = []
        m.addDestinationFolder(dir)
        try FileManager.default.moveItem(at: dir, to: away)      // o disco saiu
        m.volumesChanged()
        #expect(m.destinationURL != dir)
        #expect(m.destWasAutoSelected)
        try FileManager.default.moveItem(at: away, to: dir)      // e voltou
        m.volumesChanged()
        #expect(m.destinationURL == dir)
    }

    @Test func trocarOBackupNaoEsqueceOPrincipalDesligado() throws {
        let dir = try folder("SSD"), other = try folder("HD")
        let session = dir.deletingLastPathComponent().appendingPathComponent("session.json")
        let store = SessionStore(fileURL: session)
        try store.save(Session(destinationBindings: [
            "principal": DiskBinding(volumeUUID: "DESLIGADO", lastKnownPath: "/Volumes/SSD")]))
        let m = AppModel(formatter: FakeFormatter(), sessionFile: session)
        defer { m.customFolders = [] }
        m.customFolders = [other]
        m.restoreSession()
        m.reconcileVolumes()
        #expect(m.destWasAutoSelected)
        m.setBackup(nil)
        #expect(store.load()?.destinationBindings["principal"]?.volumeUUID == "DESLIGADO")
    }
}
