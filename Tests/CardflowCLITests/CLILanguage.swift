import Testing
@testable import CardflowCLI

/// Fixa o idioma da linha de comando durante os testes. Sem isto eles só passavam num Mac em português.
struct CLILanguage: SuiteTrait, TestTrait, TestScoping {
    let tag: String
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        try await CLIStrings.$languagesOverride.withValue([tag]) { try await function() }
    }
}

extension Trait where Self == CLILanguage {
    static func cliLanguage(_ tag: String) -> Self { CLILanguage(tag: tag) }
}
