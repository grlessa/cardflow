import Foundation

/// O que a pessoa escolheu copiar de um cartão.
public struct CopyChoices: Equatable, Sendable {
    public var chosenMedia: Preset.Media.Kind
    public var capturedIn: DateInterval?
    /// Grupos de origem (`CameraGroups.key`) deixados de fora: a câmera de outra pessoa no mesmo cartão.
    public var excludedGroups: Set<String>
    public init(chosenMedia: Preset.Media.Kind, capturedIn: DateInterval?, excludedGroups: Set<String> = []) {
        self.chosenMedia = chosenMedia; self.capturedIn = capturedIn; self.excludedGroups = excludedGroups
    }
}

public struct CardWipeReport: Equatable, Sendable {
    public var saved = 0
    public var junk = 0
    /// Auxiliares da câmera (XML, THM) que o modelo manda não copiar. Somem na formatação, mas não a impedem.
    public var auxiliary = 0
    /// Arquivos do cartão sem cópia conferida em todos os destinos. Um só já impede formatar.
    public var notVerified: [String] = []
    public var canWipe: Bool { notVerified.isEmpty && saved > 0 }
    public init() {}
}

/// TRAVA antes de formatar. Cada arquivo do cartão é (a) conferido em TODOS os destinos (caminho, tamanho e
/// data), somando todas as cópias já feitas deste cartão no projeto, (b) lixo que o classificador já ignora,
/// (c) auxiliar que o modelo manda não copiar ou (d) sem cópia conferida, que BLOQUEIA.
///
/// Não recebe as escolhas da cópia de propósito: "só vídeos" diz o que copiar, não que as fotos podem ser
/// apagadas. Deixar de copiar por escolha já liberou a formatação com as fotos só no cartão.
public enum CardWipeCheck {
    /// Relê o cartão e confere. Falha se não conseguir ler o cartão inteiro.
    public static func evaluate(cardRoot: URL, preset: Preset, destinations: [URL],
                                manifestStore: ManifestStore = ManifestStore(),
                                cardIdentity: String? = nil) throws -> CardWipeReport {
        evaluate(files: try CardScanner(classifier: FileClassifier(preset: preset)).scan(cardRoot: cardRoot),
                 preset: preset, destinations: destinations, manifestStore: manifestStore,
                 cardIdentity: cardIdentity ?? CardFingerprint.volumeIdentity(of: cardRoot))
    }

    /// Confere uma lista do cartão já lida. É a mesma conta do fim da cópia e do botão Formatar.
    public static func evaluate(files: [MediaFile], preset: Preset, destinations: [URL],
                                manifestStore: ManifestStore = ManifestStore(),
                                cardIdentity: String?) -> CardWipeReport {
        let eventoRoot = CopyService.sanitizedEventRoot(preset.evento)
        // por destino: registros por origem, só os DESTE cartão (um cartão gêmeo de outra câmera não pode
        // liberar a formatação) e só os que ainda valem no disco
        let cardFiles = Dictionary(files.map { ($0.relPath, $0) }, uniquingKeysWith: { a, _ in a })
        var byDest: [URL: [String: [Manifest.FileRecord]]] = [:]
        for dest in destinations {
            let recs = CopyService.savedRecords(in: dest, eventoRoot: eventoRoot, cardFiles: cardFiles, cardID: cardIdentity,
                                                manifestStore: manifestStore)
            byDest[dest] = Dictionary(grouping: recs, by: \.sourceRelPath)
        }
        func savedEverywhere(_ f: MediaFile) -> Bool {
            !destinations.isEmpty && destinations.allSatisfy { dest in
                (byDest[dest]?[f.relPath] ?? []).contains { $0.matchesSource(size: f.size, date: f.captureDate) == true }
            }
        }
        var r = CardWipeReport()
        for f in files {
            if f.type == .junk && !f.preserve { r.junk += 1; continue }
            if savedEverywhere(f) { r.saved += 1; continue }
            if isSkippedAuxiliary(f, preset: preset) { r.auxiliary += 1; continue }
            r.notVerified.append(f.relPath)
        }
        r.notVerified.sort()
        return r
    }

    /// Auxiliar solto (XML, THM) com "copiar auxiliares" desligado no modelo. Dentro de um pacote de cinema
    /// (`preserve`) nunca é auxiliar: faz parte do clipe.
    static func isSkippedAuxiliary(_ f: MediaFile, preset: Preset) -> Bool {
        f.type == .sidecar && !f.preserve && preset.copySidecars == .skip
    }

    /// Ficou de fora desta cópia porque o operador escolheu: mídia não selecionada, fora do filtro de data, ou
    /// auxiliar (XML/THM…) desligado no modelo. Vai pro registro da cópia; não decide se pode formatar.
    static func isExcludedByChoice(_ f: MediaFile, service: CopyService, choices: CopyChoices, preset: Preset,
                                   dateOK: (MediaFile) -> Bool) -> Bool {
        let byMedia = (f.preserve || [.photo, .video, .audio, .cinema].contains(f.type))
            && !service.isSelected(f, choices.chosenMedia)
        let byDate = !dateOK(f)
        return byMedia || byDate || isSkippedAuxiliary(f, preset: preset)
    }
}
