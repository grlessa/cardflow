import Testing
import Foundation
import OffloadKit
@testable import CardflowApp

/// A suíte já gravou discos de mentira por cima dos discos que o dono tinha escolhido no app de verdade.
/// Estes testes existem pra isso não voltar: um modelo criado em teste nunca aponta pros arquivos do app.
@MainActor @Suite struct IsolationTests {
    /// Vale também quando a suíte roda dentro de um .app com outro nome, como nas capturas de tela.
    @Test func theTestBundleIsWhatTellsATestApart() {
        #expect(Bundle(for: AppModel.self).bundlePath.contains(".xctest"))
    }

    @Test func testModelNeverTouchesTheRealFiles() {
        #expect(AppModel.runningTests)
        let m = AppModel(formatter: FakeFormatter())
        #expect(m.sessionStore.fileURL != SessionStore.appSessionFile())
        #expect(m.presetStore.directory != PresetStore.appPresetsDirectory())
    }

    @Test func choosingADiskInATestLeavesTheRealSessionAlone() {
        let real = SessionStore.appSessionFile()
        let before = try? Data(contentsOf: real)
        let m = AppModel(formatter: FakeFormatter())
        m.setUserDestination(URL(fileURLWithPath: "/Volumes/DiscoDeMentira"))
        m.savePresetSelection()
        #expect(FileManager.default.fileExists(atPath: m.sessionStore.fileURL.path))
        #expect((try? Data(contentsOf: real)) == before)
    }

    @Test func twoTestModelsDoNotShareASession() {
        let a = AppModel(formatter: FakeFormatter()), b = AppModel(formatter: FakeFormatter())
        #expect(a.sessionStore.fileURL != b.sessionStore.fileURL)
    }
}
