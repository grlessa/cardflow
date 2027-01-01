import Testing
import Foundation
@testable import OffloadKit

/// A promessa central do app: só libera formatar quando TUDO que está no cartão tem cópia conferida.
@Suite struct WholeCardSavedTests {
    let base = Date(timeIntervalSince1970: 1_790_000_000)
    let fm = FileManager.default

    func temp() throws -> URL {
        let d = fm.temporaryDirectory.appendingPathComponent("inteiro-" + UUID().uuidString)
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func put(_ card: URL, _ rel: String, _ seconds: TimeInterval, size: Int) throws {
        let u = card.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<size).map { UInt8(($0 * 31 + rel.count) & 0xFF) }).write(to: u)
        let d = base.addingTimeInterval(seconds)
        try fm.setAttributes([.creationDate: d, .modificationDate: d], ofItemAtPath: u.path)
    }
    /// Cartão no formato da FX30: clipes com XML e miniatura, fotos RAW e os arquivos de gestão da câmera.
    func fx30(_ root: URL) throws -> URL {
        let c = root.appendingPathComponent("CARD")
        for i in 1...3 {
            try put(c, "PRIVATE/M4ROOT/CLIP/C000\(i).MP4", Double(i) * 600, size: 5000 + i)
            try put(c, "PRIVATE/M4ROOT/CLIP/C000\(i)M01.XML", Double(i) * 600, size: 700)
            try put(c, "PRIVATE/M4ROOT/THMBNL/C000\(i)T01.JPG", Double(i) * 600, size: 900)
        }
        try put(c, "PRIVATE/M4ROOT/MEDIAPRO.XML", 1, size: 300)
        try put(c, "PRIVATE/M4ROOT/STATUS.BIN", 1, size: 30)
        for i in 1...4 { try put(c, "DCIM/100MSDCF/DSC0000\(i).ARW", 9000 + Double(i), size: 8000) }
        return c
    }
    var preset: Preset { var p = Preset.factoryDefault; p.evento = "Job"; return p }
    /// Relógio que anda um minuto por consulta: o registro guarda segundos, e aqui as cópias levam milésimos.
    private let time = TestClock()
    var service: CopyService { service(preset) }
    func service(_ preset: Preset) -> CopyService {
        var s = CopyService(preset: preset, spaceProvider: WholeCardSpace(),
                            clock: { [time] in time.next() }, activityKeeper: NoopActivityKeeper())
        s.cardIdentityOverride = "CARTAO"
        return s
    }
    func copy(_ card: URL, _ media: Preset.Media.Kind, _ dest: URL, capturedIn: DateInterval? = nil,
              leaving groups: Set<String> = []) throws -> OffloadOutcome {
        try service.run(cardRoot: card, chosenMedia: media, destinations: [dest], camera: "FX30", excludedGroups: groups,
                        capturedIn: capturedIn)
    }
    func wipe(_ card: URL, _ dest: URL) throws -> CardWipeReport {
        try CardWipeCheck.evaluate(cardRoot: card, preset: preset, destinations: [dest], cardIdentity: "CARTAO")
    }
    func report(_ dest: URL) throws -> String {
        try String(contentsOf: dest.appendingPathComponent("Job/Relatório Cardflow.html"), encoding: .utf8)
    }
    func records(_ dest: URL) throws -> [Manifest] {
        try ManifestStore().loadAll(eventRootIn: dest, eventName: "Job").sorted { $0.finishedAt < $1.finishedAt }
    }

    @Test func cartaoCompletoComModeloDeFabricaLibera() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        let o = try copy(c, .both, d), r = try wipe(c, d)
        #expect(o.failures.isEmpty && o.filesLeft == 0 && o.canSafelyFormatCard && !o.copiedLeavingFiles)
        #expect(r.canWipe && r.saved == 7, "\(r)")
        #expect(try records(d).map(\.leftOnCard) == [0])
        #expect(try report(d).contains("pode ser formatado"))
    }

    @Test func soVideoDepoisFotoNovaDepoisSoFoto() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")

        let videos = try copy(c, .video, d)
        #expect(videos.verifiedCount == 3 && videos.filesLeft == 4)
        #expect(!videos.canSafelyFormatCard && videos.copiedLeavingFiles)
        #expect(try !wipe(c, d).canWipe)
        #expect(try records(d).map(\.leftOnCard) == [4])
        var html = try report(d)
        #expect(html.contains("4 arquivos existem só no cartão") && html.contains("Copiado em parte"))
        #expect(!html.contains("pode ser formatado") && !html.contains("Tudo conferido"))

        // fotografou mais depois da cópia: também não pode passar como "deixada por escolha"
        try put(c, "DCIM/100MSDCF/DSC00099.ARW", 99_999, size: 8000)
        #expect(try wipe(c, d).notVerified.count == 5)

        // o resto: agora a soma das duas cópias cobre o cartão
        let photos = try copy(c, .photo, d)
        #expect(photos.verifiedCount == 5 && photos.filesLeft == 0 && photos.canSafelyFormatCard)
        #expect(try wipe(c, d).canWipe)
        html = try report(d)
        #expect(html.contains("Tudo conferido") && html.contains("O cartão está salvo"))
        #expect(!html.contains("Copiado em parte") && !html.contains("existem só"))
    }

    @Test func filtroDeDataTambemDeixaParcial() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        let o = try copy(c, .both, d, capturedIn: DateInterval(start: base, duration: 1300))
        #expect(o.verifiedCount == 2 && o.filesLeft == 5 && !o.canSafelyFormatCard)
    }

    @Test func cameraDeForaEDepoisTudoResolveOAviso() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        let first = try copy(c, .both, d, leaving: ["DCIM/100MSDCF"])
        #expect(first.cameraFilesLeft == 4 && first.filesLeft == 4 && !first.canSafelyFormatCard)
        #expect(try report(d).contains("não formate"))
        #expect(try copy(c, .both, d).canSafelyFormatCard)
        #expect(try !report(d).contains("não formate"))
    }

    @Test func previaDizOQueFicaDescontandoOQueJaFoiSalvo() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        func left(_ media: Preset.Media.Kind) throws -> [FileType: Int] {
            try service.preview(cardRoot: c, chosenMedia: media, destinations: [d]).leftAfterCopy
        }
        #expect(try left(.both).isEmpty)
        #expect(try left(.video) == [.photo: 4])
        _ = try copy(c, .photo, d)
        #expect(try left(.video).isEmpty)
    }

    /// Formato que o app não conhece: vai junto com a mídia, e enquanto não foi não pode parecer tudo salvo.
    @Test func naoReconhecidoNovoContaComoPendente() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        func pending() throws -> Int { try service.preview(cardRoot: c, chosenMedia: .both, destinations: [d]).pendingExtras }
        _ = try copy(c, .both, d)
        #expect(try pending() == 0)
        try put(c, "DCIM/100MSDCF/CLIP0001.XYZ", 20_000, size: 9000)
        #expect(try pending() == 1)
        #expect(try copy(c, .both, d).canSafelyFormatCard)
        #expect(try pending() == 0)
    }

    /// O disco foi limpo e o DSC00001 de outro cartão ocupou o caminho do nosso: o registro antigo não prova nada.
    /// `gap` 0: os dois arquivos têm até a data igual, e só o conteúdo separa. `lateClock`: o segundo cartão foi
    /// copiado num Mac de relógio atrasado, e o registro dele parece o mais antigo.
    @Test(arguments: [60.0, 0], [false, true])
    func caminhoReocupadoPorOutroCartaoNaoVale(gap: TimeInterval, lateClock: Bool) throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let d = w.appendingPathComponent("SSD"), rel = "DCIM/100MSDCF/DSC00001.ARW"
        let a = w.appendingPathComponent("A/CARD"), b = w.appendingPathComponent("B/CARD")
        try put(a, rel, 0, size: 8000); try put(b, rel, gap, size: 8000)
        try Data(repeating: 9, count: 8000).write(to: b.appendingPathComponent(rel))
        let date = base.addingTimeInterval(gap)
        try fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: b.appendingPathComponent(rel).path)
        func service(_ id: String) -> CopyService {
            guard id == "B", lateClock else { var s = self.service; s.cardIdentityOverride = id; return s }
            var s = CopyService(preset: preset, spaceProvider: WholeCardSpace(), clock: { base }, activityKeeper: NoopActivityKeeper())
            s.cardIdentityOverride = id
            return s
        }
        func run(_ id: String, _ card: URL) throws -> OffloadOutcome {
            try service(id).run(cardRoot: card, chosenMedia: .both, destinations: [d], camera: "FX30")
        }
        func canWipe(_ id: String, _ card: URL) throws -> Bool {
            try CardWipeCheck.evaluate(cardRoot: card, preset: preset, destinations: [d], cardIdentity: id).canWipe
        }
        #expect(try run("A", a).canSafelyFormatCard)
        let saved = d.appendingPathComponent(try #require(try records(d).first?.files.first).destRelPath)
        try fm.removeItem(at: saved)
        #expect(try run("B", b).canSafelyFormatCard)
        #expect(fm.fileExists(atPath: saved.path))   // o mesmo caminho, com o conteúdo do outro cartão

        #expect(try !canWipe("A", a) && canWipe("B", b))
        #expect(try service("A").preview(cardRoot: a, chosenMedia: .both, destinations: [d]).alreadyPresent == 0)
        #expect(try run("A", a).verifiedCount == 1)   // copia de novo, sem sobrescrever o outro
        #expect(try canWipe("A", a) && canWipe("B", b))
    }

    /// "Só vídeos", formatado na câmera e usado de novo: a cópia completa da gravação nova não salva as fotos da antiga.
    @Test func cartaoRegravadoNaoDaPorSalvoOQueFicouAntes() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        #expect(try copy(c, .video, d).filesLeft == 4)
        try fm.removeItem(at: c)
        for i in 50...52 { try put(c, "DCIM/100MSDCF/DSC000\(i).ARW", 90_000 + Double(i), size: 8000) }
        #expect(try copy(c, .both, d).canSafelyFormatCard)
        let all = try records(d), h = CardHistory.group(all)
        #expect(all.map(\.sameRecordingAs) == [[], []])
        #expect(h.map(\.verdict) == [.leftOnCard(count: 4, cameras: []), .saved] && h.map(\.erased) == [true, false])
        let html = try report(d)
        #expect(!html.contains("Tudo conferido") && html.contains("tinha arquivos que não foram copiados para este projeto"))
        #expect(!html.contains("existem só no cartão"))
    }

    /// "Tudo" parado antes do primeiro arquivo e refeito em duas cópias: o registro vazio é do mesmo cartão, e o
    /// relatório não pode acusar falta de arquivo.
    @Test func copiaParadaNoInicioNaoViraGravacaoApagada() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = w.appendingPathComponent("CARD"), d = w.appendingPathComponent("SSD")
        for i in 1...3 { try put(c, "DCIM/100CANON/IMG_000\(i).CR3", Double(i), size: 4000 + i) }
        try put(c, "DCIM/100CANON/MVI_0004.MP4", 50, size: 9000)
        #expect(throws: OffloadError.self) {
            try service.run(cardRoot: c, chosenMedia: .both, destinations: [d], camera: "R6", isCancelled: { true })
        }
        #expect(try records(d).map(\.interrupted) == [true] && records(d)[0].files.isEmpty)
        _ = try copy(c, .video, d)
        #expect(try copy(c, .photo, d).canSafelyFormatCard)
        #expect(CardHistory.group(try records(d)).map(\.verdict) == [.saved])
        let html = try report(d)
        #expect(html.contains("Tudo conferido") && !html.contains("não foram copiados"))
    }

    /// O pacote de cinema pode ser o cartão inteiro: parar não pode esperar ele ser lido dos dois lados.
    @Test func pararNaoEsperaLerOPacoteDeCinema() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = w.appendingPathComponent("CARD"), d = w.appendingPathComponent("SSD")
        let clip = "A001.RDM/A001_C001.RDC/A001_C001_001.R3D"
        try put(c, clip, 30_000, size: 4000)
        #expect(try copy(c, .both, d).verifiedCount == 1)
        try fm.removeItem(at: d.appendingPathComponent("Job/.cardflow"))             // sem registro: teria de reler tudo
        let source = c.appendingPathComponent(clip).path
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: source)            // e ler daria outro erro
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source) }
        #expect(throws: OffloadError.cancelled) {
            try service.run(cardRoot: c, chosenMedia: .both, destinations: [d], camera: "RED", isCancelled: { true })
        }
    }

    /// Num modelo que copia os auxiliares: a câmera reescreve o índice a cada clipe novo. Isso não é cartão apagado, e o relatório não pode acusar falta.
    @Test(arguments: [false, true]) func gravarMaisClipesNaoViraCartaoApagado(registroAntigo: Bool) throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        var p = preset; p.copySidecars = .aside
        let withAux = service(p)
        func copy(_ media: Preset.Media.Kind) throws -> OffloadOutcome {
            try withAux.run(cardRoot: c, chosenMedia: media, destinations: [d], camera: "FX30")
        }
        #expect(try copy(.video).filesLeft == 4)
        try put(c, "PRIVATE/M4ROOT/CLIP/C0004.MP4", 2400, size: 5004)
        try put(c, "PRIVATE/M4ROOT/MEDIAPRO.XML", 2400, size: 420)
        #expect(try copy(.both).canSafelyFormatCard)
        var all = try records(d)
        #expect(all.allSatisfy { $0.files.contains { $0.sourceRelPath.hasSuffix("MEDIAPRO.XML") } })
        if registroAntigo { for i in all.indices { all[i].sameRecordingAs = nil } }   // 1.0.3: só os arquivos provam
        #expect(CardHistory.group(all).map(\.verdict) == [.saved])
        let html = ProjectReport.html(manifests: all, projectName: "Job", locale: Locale(identifier: "pt-BR"))
        #expect(html.contains("Tudo conferido") && !html.contains("Ao ser apagado"))
    }

    /// Parar em qualquer ponto da retomada: nunca falha com outro erro nem cria "CARD (2)" por ter parado.
    @Test func pararEmQualquerMomentoNaoDuplicaOPacote() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = w.appendingPathComponent("CARD"), d = w.appendingPathComponent("SSD")
        try put(c, "A001.RDM/A001_C001.RDC/A001_C001_001.R3D", 30_000, size: 9_000_000)   // mais de um bloco de leitura
        #expect(try copy(c, .both, d).verifiedCount == 1)
        let records = d.appendingPathComponent("Job/.cardflow")
        var stops = 0
        for limit in 0..<60 {
            try? fm.removeItem(at: records)   // sem registro, relê os dois lados
            var calls = 0
            do {
                _ = try service.run(cardRoot: c, chosenMedia: .both, destinations: [d], camera: "RED",
                                    isCancelled: { calls += 1; return calls > limit })
                break
            } catch { #expect(error as? OffloadError == .cancelled, "parada \(limit): \(error)"); stops += 1 }
        }
        #expect(stops > 4 && stops < 60)
        let all = (fm.enumerator(at: d, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).map(\.path)
        #expect(all.filter { $0.hasSuffix(".R3D") }.count == 1 && !all.contains { $0.contains("(2)") || $0.contains("partial") })
    }

    /// Duas câmeras no cartão, copiadas uma de cada vez: nenhum caminho em comum, e mesmo assim é a mesma gravação.
    @Test func umaCameraDeCadaVezFechaOCartao() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        _ = try copy(c, .both, d, leaving: ["DCIM/100MSDCF"])
        let videos = Set(try CardScanner(classifier: FileClassifier()).scan(cardRoot: c).filter { $0.type == .video }.map(CameraGroups.key(for:)))
        #expect(try copy(c, .both, d, leaving: videos).canSafelyFormatCard)
        #expect(CardHistory.group(try records(d)).map(\.verdict) == [.saved])
        #expect(try report(d).contains("Tudo conferido"))
    }

    /// Cartão inteiro no SSD e só os vídeos no backup: falta copiar, mas as fotos não existem "só no cartão".
    @Test func faltaSoNoBackupNaoViraExisteSoNoCartao() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), ssd = w.appendingPathComponent("SSD"), backup = w.appendingPathComponent("BACKUP")
        _ = try copy(c, .both, ssd)
        let o = try service.run(cardRoot: c, chosenMedia: .video, destinations: [ssd, backup], camera: "FX30")
        #expect(o.filesLeft == 4 && !o.canSafelyFormatCard)
        #expect(try report(ssd).contains("4 arquivos ainda sem cópia em todos os destinos") && !report(ssd).contains("existem só"))
    }

    @Test func nadaCopiadoNaoViraCopiadoEmParte() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        #expect(try copy(c, .audio, d).verifiedCount == 0)
        #expect(CardHistory.group(try records(d)).map(\.verdict) == [.empty])
        let html = try report(d)
        #expect(html.contains("Nenhum arquivo copiado") && !html.contains("foi copiado e conferido"))
    }

    /// A câmera ficou de fora desta cópia, mas uma anterior já tinha salvado tudo dela.
    @Test func cameraJaSalvaAntesNaoApareceComoDeixada() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        _ = try copy(c, .photo, d)
        let o = try copy(c, .both, d, capturedIn: DateInterval(start: base, duration: 1300), leaving: ["DCIM/100MSDCF"])
        #expect(o.cameraFilesLeft == 0 && o.filesLeft == 1)
        #expect(try records(d).last?.keptCameras == nil)
        #expect(try !report(d).contains("não formate"))
    }

    @Test func seloVerdeNaoConviveComNotaDeSobra() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        _ = try copy(c, .video, d)
        #expect(try report(d).contains("4 ficaram no cartão por escolha"))
        _ = try copy(c, .both, d)
        #expect(try report(d).contains("Tudo conferido") && !report(d).contains("no cartão por escolha"))
    }

    /// Vídeos nos dois discos, o resto só no SSD: o cartão inteiro está em UM destino.
    @Test func relatorioSoContaDestinoQueTemOCartaoInteiro() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), ssd = w.appendingPathComponent("SSD"), backup = w.appendingPathComponent("BACKUP")
        _ = try service.run(cardRoot: c, chosenMedia: .video, destinations: [ssd, backup], camera: "FX30")
        #expect(try copy(c, .both, ssd).canSafelyFormatCard)
        #expect(try report(ssd).contains("está salvo em 1 destino e"))
        #expect(try !report(backup).contains("Tudo conferido"))
    }

    /// A prévia e o resultado falam a mesma unidade: arquivos, também nos pacotes de cinema.
    @Test func cinemaContaArquivosAntesEDepois() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD")
        for i in 1...6 { try put(c, "A001.RDM/A001_C001.RDC/A001_C001_00\(i).R3D", 30_000, size: 4000 + i) }
        let before = try service.preview(cardRoot: c, chosenMedia: .photo, destinations: [d]).leftAfterCopyTotal
        #expect(try copy(c, .photo, d).filesLeft == before && before == 9)
    }

    // MARK: leitura do cartão

    @Test func pastaIlegivelEhErroENaoCartaoMenor() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), d = w.appendingPathComponent("SSD"), closed = c.appendingPathComponent("DCIM/100MSDCF")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        #expect(throws: OffloadError.cardUnreadable("DCIM/100MSDCF")) { try copy(c, .both, d) }
        #expect(throws: OffloadError.cardUnreadable("DCIM/100MSDCF")) { try wipe(c, d) }
        #expect(!fm.fileExists(atPath: d.appendingPathComponent("Job").path))
    }

    @Test func pastaOcultaDoSistemaIlegivelNaoImpede() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w), trash = c.appendingPathComponent(".Trashes")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: trash.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: trash.path) }
        #expect(try copy(c, .both, w.appendingPathComponent("SSD")).canSafelyFormatCard)
    }

    @Test func cartaoQueSumiuEhErroENaoVazio() throws {
        let gone = fm.temporaryDirectory.appendingPathComponent("nao-existe-" + UUID().uuidString)
        #expect(throws: (any Error).self) { try CardScanner(classifier: FileClassifier()).scan(cardRoot: gone) }
    }

    // MARK: registro

    @Test func anotarFormatacaoPreservaCamposDeVersoesNovas() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = try fx30(w)
        let url = URL(fileURLWithPath: try copy(c, .both, w.appendingPathComponent("SSD")).manifestPaths[0])
        func json() throws -> [String: Any] { try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]) }
        var fields = try json()
        fields["campoDaVersaoNova"] = ["a": 1]
        try JSONSerialization.data(withJSONObject: fields).write(to: url)
        let record = CardFormatRecord(at: base, fileSystem: "exFAT", clusterBytes: 131_072, label: "A001")
        #expect(ManifestStore().annotateCardFormatted(record, manifestJSONPaths: [url.path]).isEmpty)
        #expect(try json()["campoDaVersaoNova"] != nil)
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        #expect(try dec.decode(Manifest.self, from: Data(contentsOf: url)).cardFormatted == record)
    }

    // MARK: conferência

    /// Depois de conferir, o arquivo não pode mais estar na memória: se está, foi dela que a leitura veio.
    @Test func conferenciaDescartaACopiaQueFicouNaMemoria() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let u = w.appendingPathComponent("clipe.mp4")
        let h = try { fm.createFile(atPath: u.path, contents: nil); return try FileHandle(forWritingTo: u) }()
        try h.write(contentsOf: Data(repeating: 7, count: 16 << 20)); try h.synchronize(); try h.close()
        #expect(residentPercent(u) > 90)
        _ = try XXHash64.hash(fileAt: u, bypassCache: true)
        #expect(residentPercent(u) < 10)
    }

    /// "Conferir tudo" de um clipe que alguém acabou de abrir: tem que ler o disco, e não a memória.
    @Test func conferirTudoReleODestinoDoDisco() throws {
        let w = try temp(); defer { try? fm.removeItem(at: w) }
        let c = w.appendingPathComponent("CARD"), d = w.appendingPathComponent("SSD")
        try put(c, "PRIVATE/M4ROOT/CLIP/C0001.MP4", 0, size: 16 << 20)
        _ = try copy(c, .both, d)
        let saved = d.appendingPathComponent(try #require(try records(d).first?.files.first).destRelPath)
        _ = try Data(contentsOf: saved)
        #expect(residentPercent(saved) > 90)
        let o = try service.run(cardRoot: c, chosenMedia: .both, destinations: [d], camera: "FX30", fastResume: false)
        #expect(o.skipped.count == 1 && o.canSafelyFormatCard)
        #expect(residentPercent(saved) < 10)
    }

    private func residentPercent(_ url: URL) -> Int {
        let fd = open(url.path, O_RDONLY); defer { close(fd) }
        let length = Int(lseek(fd, 0, SEEK_END)), page = Int(getpagesize())
        guard let map = mmap(nil, length, PROT_READ, MAP_SHARED, fd, 0), map != MAP_FAILED else { return -1 }
        defer { munmap(map, length) }
        var pages = [CChar](repeating: 0, count: (length + page - 1) / page)
        guard mincore(map, length, &pages) == 0 else { return -1 }
        return pages.filter { $0 & 1 != 0 }.count * 100 / pages.count
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now = Date(timeIntervalSince1970: 1_790_100_000)
    func next() -> Date { lock.withLock { now += 60; return now } }
}

private struct WholeCardSpace: FreeSpaceProviding {
    func availableBytes(at url: URL) throws -> Int64 { .max }
}

/// Registros da 1.0.3 para trás não dizem quanto ficou: o veredito sai do que eles dizem ter deixado.
@Suite struct CardHistoryTests {
    func run(_ id: String, at t: TimeInterval, volume: String? = "V1", saved: [String], left: [String]? = nil,
             leftOnCard: Int? = nil, bytes: Int64 = 10) -> Manifest {
        var m = Manifest(schemaVersion: 2, offloadId: id, appVersion: "1.0.3", presetName: "P", camera: "A",
            startedAt: Date(timeIntervalSince1970: t), finishedAt: Date(timeIntervalSince1970: t + 60),
            source: .init(volumeName: "A001", fingerprint: id, fileCount: saved.count, bytes: 10), destinations: ["/Volumes/SSD"],
            files: saved.map { .init(sourceRelPath: $0, destRelPath: "EV/\($0)", type: .video, bytes: bytes, xxhash64: "00",
                                     status: "verified", sourceDate: Date(timeIntervalSince1970: 1000)) },
            unrecognized: [], totals: .init(photos: 0, videos: saved.count, audio: 0, sidecars: 0, verified: saved.count, failed: 0, skipped: 0))
        m.source.volumeID = volume; m.excludedByChoice = left; m.leftOnCard = leftOnCard
        return m
    }

    @Test func registroAntigoComFotoDeixadaNaoDizSalvo() {
        let h = CardHistory.group([run("a", at: 0, saved: ["C1.MP4"], left: ["D1.ARW", "D2.ARW", "C1M01.XML"])])
        #expect(h.map(\.verdict) == [.leftOnCard(count: 2, cameras: [])])
    }

    @Test func copiaSeguinteDoMesmoCartaoResolveAAnterior() {
        let a = run("a", at: 0, saved: ["C1.MP4"], left: ["D1.ARW"]), b = run("b", at: 900, saved: ["D1.ARW"], left: ["C1.MP4"])
        let h = CardHistory.group([b, a])
        #expect(h.count == 1 && h[0].verdict == .saved && h[0].verdict(of: a) == .saved)
    }

    @Test func semIdentidadeDoVolumeUmaCopiaNaoResolveAOutra() {
        let a = run("a", at: 0, volume: nil, saved: ["C1.MP4"], left: ["D1.ARW"])
        let b = run("b", at: 900, volume: nil, saved: ["D1.ARW"], left: ["C1.MP4"])
        #expect(CardHistory.group([a, b]).map(\.verdict) == [.leftOnCard(count: 1, cameras: []), .leftOnCard(count: 1, cameras: [])])
    }

    @Test func cartaoReusadoNaoHerdaOsNomesDaGravacaoAnterior() {
        // formatado na câmera: mesmo volume, mesmos nomes, arquivos de outro tamanho
        let old = run("a", at: 0, saved: ["C1.MP4", "D1.ARW"], leftOnCard: nil)
        let new = run("b", at: 90_000, saved: ["C1.MP4"], left: ["D1.ARW"], bytes: 99)
        let h = CardHistory.group([new, old])            // são duas gravações, cada uma com a sua situação
        #expect(h.map(\.verdict) == [.saved, .leftOnCard(count: 1, cameras: [])] && h.map(\.erased) == [true, false])
    }

    /// Até a 1.0.3, "só vídeos" liberava formatar. O relatório refeito não pode passar a dizer que salvou tudo.
    @Test func formatadoSemAsFotosNaoViraTudoConferido() {
        func formatted(_ m: Manifest) -> Manifest {
            var m = m; m.cardFormatted = .init(at: m.finishedAt, fileSystem: "exFAT", clusterBytes: 131_072, label: "A001"); return m
        }
        let partial = formatted(run("a", at: 0, saved: ["C1.MP4"], left: ["D1.ARW", "D2.ARW"]))
        let h = CardHistory.group([partial])
        #expect(h.map(\.verdict) == [.leftOnCard(count: 2, cameras: [])] && h[0].erased && !h[0].reused)
        func html(_ runs: [Manifest]) -> String {
            ProjectReport.html(manifests: runs, projectName: "EV", locale: Locale(identifier: "pt-BR"))
        }
        let one = html([partial])
        #expect(one.contains("Ao ser apagado, A001 tinha arquivos") && one.contains("2 ficaram no cartão por escolha"))
        #expect(!one.contains("Tudo conferido") && !one.contains("Copie o resto antes de formatar"))
        var other = formatted(run("b", at: 900, volume: "V2", saved: ["C1.MP4"], left: ["D1.ARW"]))
        other.source.volumeName = "A002"
        #expect(html([partial, other]).contains("Ao serem apagados, A001 e A002 tinham arquivos"))
        // câmera deixada de fora: a trava da 1.0.3 só formatava com ela salva
        var camera = formatted(run("e", at: 0, saved: ["C1.MP4"]))
        camera.keptCameras = ["ZV-E10"]
        #expect(CardHistory.group([camera]).map(\.verdict) == [.formatted])
        // cópia parada antes do primeiro arquivo, de um cartão que depois mudou: não há o que acusar
        var stopped = run("f", at: 0, saved: [])
        stopped.interrupted = true
        var whole = run("g", at: 900, saved: ["C1.MP4"], leftOnCard: 0)
        whole.sameRecordingAs = []
        #expect(html([stopped, whole]).contains("Tudo conferido"))
        // com o resto salvo por outra cópia, ou pela conta da própria trava (1.0.4), é "tudo salvo"
        let rest = formatted(run("c", at: 900, saved: ["D1.ARW", "D2.ARW"], left: ["C1.MP4"]))
        #expect(CardHistory.group([partial, rest]).map(\.verdict) == [.formatted])
        #expect(CardHistory.group([formatted(run("d", at: 0, saved: ["C1.MP4"], leftOnCard: 4))]).map(\.verdict) == [.formatted])
    }

    @Test func numeroGravadoPelaCopiaMandaMaisQueADeducao() {
        let a = run("a", at: 0, saved: ["C1.MP4"], left: ["D1.ARW"], leftOnCard: 0)
        #expect(CardHistory.group([a])[0].verdict == .saved)
        let b = run("b", at: 0, saved: ["C1.MP4"], leftOnCard: 7)
        #expect(CardHistory.group([b])[0].verdict == .leftOnCard(count: 7, cameras: []))
    }
}
