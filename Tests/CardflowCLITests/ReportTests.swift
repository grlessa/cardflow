import Testing
@testable import CardflowCLI
@testable import OffloadKit
import Foundation

@Suite(.cliLanguage("pt-BR")) struct ReportTests {
    @Test func verdictOkWhenNoFailures() {
        let o = OffloadOutcome(verifiedCount: 6, failures: [], unrecognized: [], skipped: [])
        let v = Report.verdict(o)
        #expect(v.ok == true)
        #expect(v.line.contains("Pode formatar"))
    }

    /// Cópia parcial dá certo (código de saída 0), mas a frase não pode sugerir formatar, em nenhum idioma.
    @Test(arguments: [("pt-BR", "não formate"), ("en-US", "do not format"), ("es-MX", "no la formatees")])
    func verdictComArquivosNoCartao(_ tag: String, _ warning: String) {
        var o = OffloadOutcome(verifiedCount: 6, failures: [], unrecognized: [], skipped: [])
        o.filesLeft = 298
        let v = CLIStrings.$languagesOverride.withValue([tag]) { Report.verdict(o) }
        #expect(v.ok && v.line.contains("298") && v.line.contains(warning), "\(v.line)")
    }

    /// A frase tem de ficar certa também quando sobra um arquivo só.
    @Test(arguments: [("pt-BR", "falta copiar 1 arquivo"), ("es-MX", "Falta copiar 1 archivo")])
    func verdictComUmArquivoNoCartao(_ tag: String, _ phrase: String) {
        var o = OffloadOutcome(verifiedCount: 6, failures: [], unrecognized: [], skipped: [])
        o.filesLeft = 1
        let v = CLIStrings.$languagesOverride.withValue([tag]) { Report.verdict(o) }
        #expect(v.line.contains(phrase), "\(v.line)")
    }

    @Test func verdictNotOkWhenFailures() {
        let o = OffloadOutcome(verifiedCount: 4, failures: ["E/FOTO/x.jpg"], unrecognized: [], skipped: [])
        let v = Report.verdict(o)
        #expect(v.ok == false)
        #expect(v.line.contains("NÃO formate"))
    }

    @Test func verdictNotOkWhenNothingWasSaved() {
        let o = OffloadOutcome(verifiedCount: 0, failures: [], unrecognized: [], skipped: [])
        let v = Report.verdict(o)
        #expect(v.ok == false)
        #expect(v.line.contains("NÃO formate"))
    }

    @Test func summaryMentionsCountsAndShortfall() {
        let pv = OffloadPreview(photos: 2, videos: 1, audios: 0, cinema: 0, junk: 0, selectedCount: 3, totalBytes: 7168,
                                unrecognized: ["MISC/notas.txt"], shortfalls: [])
        let s = Report.summary(preview: pv, destinations: [URL(fileURLWithPath: "/Volumes/SSD")])
        #expect(s.contains("2 foto"))
        #expect(s.contains("1 vídeo"))
        #expect(s.contains("notas.txt"))
        #expect(s.contains("copiados para .cardflow/desconhecidos"))
        #expect(!s.contains("não serão copiados"))
    }

    @Test func summaryMentionsCinemaClipsWhenPresent() {
        let comCinema = OffloadPreview(photos: 0, videos: 0, audios: 0, cinema: 2, junk: 0, selectedCount: 14,
                                       totalBytes: 9_000_000, unrecognized: [], shortfalls: [])
        #expect(Report.summary(preview: comCinema, destinations: [URL(fileURLWithPath: "/Volumes/SSD")]).contains("2 clipe(s) de cinema"))
        // sem cinema, a linha não menciona clipes
        let semCinema = OffloadPreview(photos: 1, videos: 0, audios: 0, cinema: 0, junk: 0, selectedCount: 1,
                                       totalBytes: 100, unrecognized: [], shortfalls: [])
        #expect(!Report.summary(preview: semCinema, destinations: [URL(fileURLWithPath: "/x")]).contains("clipe"))
    }

    @Test func outcomeMentionsSidecarsAndManifest() {
        let o = OffloadOutcome(verifiedCount: 4, failures: [], unrecognized: [], skipped: [],
                               sidecarsCopied: 2,
                               manifestPaths: ["/Volumes/SSD/Conf/.cardflow/manifest-x.json"])
        let s = Report.outcome(o)
        #expect(s.contains("Arquivos auxiliares: 2"))
        #expect(s.contains("manifest-x.json"))
    }

    @Test func verdictWhenNothingSavedDoesNotClaimZeroFailures() {
        let o = OffloadOutcome(verifiedCount: 0, failures: [], unrecognized: [], skipped: [])
        let v = Report.verdict(o)
        #expect(v.ok == false)
        #expect(v.line.contains("NÃO formate"))
        #expect(!v.line.contains("0 falha"))
    }

    @Test func errorReportLocalizesOffloadAndNamingErrors() {
        let line1 = CLIErrorReport.line(for: OffloadError.diskFullDuringCopy)
        #expect(!line1.contains("cli.error."))
        #expect(line1.contains("erro:"))
        let line2 = CLIErrorReport.line(for: NamingError.unknownToken("foo"))
        #expect(!line2.contains("cli.error."))
        #expect(line2.contains("{foo}"))
    }

    @Test func outcomeMentionsRelocatedCinema() {
        let o = OffloadOutcome(verifiedCount: 2, failures: [], unrecognized: [], skipped: [],
                               sidecarsCopied: 0, manifestPaths: [],
                               relocatedCinema: ["A001.RDM"])
        let s = Report.outcome(o)
        #expect(s.contains("movido"))
        #expect(s.contains("A001.RDM"))
        // sem relocados, nenhuma linha de aviso
        let limpo = OffloadOutcome(verifiedCount: 1, failures: [], unrecognized: [], skipped: [])
        #expect(!Report.outcome(limpo).contains("movido"))
    }

    // O catálogo resolve os 3 idiomas. O ambiente de teste roda em pt-BR (idioma-base), então
    // estas asserções confirmam que a chave RESOLVE pra string traduzida — não o literal da chave
    // — e que os placeholders (%lld, %@) viram os valores. (Inglês/espanhol foram validados à mão
    // via `cardflow --help -AppleLanguages`; aqui travamos o pt-BR pra pegar regressão de chave.)
    @Test func verdictResolvesCatalogKeyNotRawKey() {
        let ok = Report.verdict(OffloadOutcome(verifiedCount: 6, failures: [], unrecognized: [], skipped: []))
        #expect(!ok.line.contains("report.verdict"))   // não vazou o nome da chave
        #expect(ok.line.contains("✅"))
        let bad = Report.verdict(OffloadOutcome(verifiedCount: 0, failures: ["x", "y"], unrecognized: [], skipped: []))
        #expect(!bad.line.contains("report.verdict"))
        #expect(bad.line.contains("2"))                // o count entrou no %lld
    }

    @Test func summaryResolvesKeysAndInterpolates() {
        let pv = OffloadPreview(photos: 3, videos: 2, audios: 1, cinema: 0, junk: 0, selectedCount: 6,
                                totalBytes: 1024, unrecognized: [], shortfalls: [])
        let s = Report.summary(preview: pv, destinations: [URL(fileURLWithPath: "/Volumes/SSD")])
        #expect(!s.contains("report.summary"))   // nenhuma chave crua vazou
        #expect(s.contains("3 foto"))
        #expect(s.contains("2 vídeo"))
        #expect(s.contains("1 áudio"))
        #expect(s.contains("/Volumes/SSD"))
    }
}
