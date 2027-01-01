import Foundation

/// Situação de um cartão segundo os registros, vista de HOJE: o relatório e os Recentes usam a mesma.
public enum CardVerdict: Equatable, Sendable {
    case failed(Int)                                  // arquivos que não passaram na conferência
    case interrupted                                  // a última cópia parou no meio
    case leftOnCard(count: Int?, cameras: [String])   // salvo o que foi pedido; o resto só existe no cartão
    case empty                                        // nenhuma cópia trouxe mídia
    case saved                                        // tudo salvo
    case formatted                                    // tudo salvo e o Cardflow já formatou
}

/// As cópias registradas de uma mesma gravação de um cartão, da mais antiga pra mais nova.
///
/// Cada cópia grava o seu registro, e ele não muda depois: "só vídeos" deixa 298 fotos no cartão e diz isso
/// pra sempre. Quem sabe como o cartão está é a ÚLTIMA cópia, que olhou pra ele inteiro; por isso o veredito
/// é do cartão, e não de cada registro.
public struct CardHistory: Equatable, Sendable {
    public let runs: [Manifest]
    public let verdict: CardVerdict
    /// O cartão foi usado de novo depois destas cópias: há outra gravação dele, mais nova.
    public let reused: Bool
    /// O que estas cópias deixaram já não está no cartão: ele foi usado de novo, ou formatado com arquivos sem cópia.
    public var erased: Bool { reused || (runs.last?.cardFormatted != nil && verdict != .formatted) }

    /// Agrupa registros (já sem repetição de `offloadId`) por cartão e, dentro dele, por gravação. Registro sem
    /// a identidade do volume fica sozinho: sem prova de que é o mesmo cartão, uma cópia não pode dar a outra
    /// por resolvida.
    public static func group(_ runs: [Manifest]) -> [CardHistory] {
        Dictionary(grouping: runs) { $0.source.volumeID.map { "volume:" + $0 } ?? "registro:" + $0.offloadId }.values
            .flatMap { card -> [CardHistory] in
                var recordings: [[Manifest]] = []
                for run in card.sorted(by: { $0.finishedAt < $1.finishedAt }) {
                    if let current = recordings.last, run.continues(current) { recordings[recordings.count - 1].append(run) }
                    else { recordings.append([run]) }
                }
                return recordings.enumerated().map { CardHistory($1, reused: $0 < recordings.count - 1) }
            }
            .sorted { ($0.runs.last?.finishedAt ?? .distantPast) < ($1.runs.last?.finishedAt ?? .distantPast) }
    }

    init(_ sorted: [Manifest], reused: Bool = false) {
        runs = sorted
        verdict = Self.verdict(sorted)
        self.reused = reused
    }

    /// Situação de uma cópia específica: resolvida se o cartão está resolvido; senão, o que ela registrou.
    public func verdict(of run: Manifest) -> CardVerdict {
        if run.offloadId == runs.last?.offloadId || verdict == .saved || verdict == .formatted { return verdict }
        return Self.verdict(runs.filter { $0.finishedAt <= run.finishedAt })
    }

    /// Onde o cartão INTEIRO está. A última cópia conferiu o cartão contra os destinos dela; nos registros
    /// antigos o veredito soma as cópias, então só vale o destino que aparece em todas.
    var savedIn: Set<String> {
        guard let last = runs.last else { return [] }
        if last.leftOnCard != nil { return Set(last.destinations) }
        return runs.reduce(Set(last.destinations)) { $0.intersection($1.destinations) }
    }

    private static func verdict(_ runs: [Manifest]) -> CardVerdict {
        guard let last = runs.last else { return .empty }
        guard last.cardFormatted != nil else { return copied(runs) }
        // até a 1.0.3, "só vídeos" liberava formatar: o que ficou sem cópia não vira "tudo salvo". Câmera deixada
        // de fora, não: essa a trava de lá já conferia.
        if last.leftOnCard == nil, case .leftOnCard(let n, let cameras) = copied(runs), cameras.isEmpty {
            return .leftOnCard(count: n, cameras: [])
        }
        return .formatted
    }

    private static func copied(_ runs: [Manifest]) -> CardVerdict {
        guard let last = runs.last else { return .empty }
        if last.failedCount > 0 { return .failed(last.failedCount) }
        if last.interrupted { return .interrupted }
        // nada copiado (filtro errado) não é "copiado em parte"
        guard runs.contains(where: { $0.files.contains { !$0.isAside } }) else { return .empty }
        let cameras = last.keptCameras ?? []
        // a partir da 1.0.4 a própria cópia registra quanto ficou, pela conta da trava
        if let left = last.leftOnCard {
            if left > 0 { return .leftOnCard(count: left, cameras: cameras) }
        } else if !cameras.isEmpty {
            return .leftOnCard(count: nil, cameras: cameras)
        } else {
            let saved = Set(runs.flatMap { $0.files.map(\.sourceRelPath) })
            let left = last.mediaLeftByChoice.filter { !saved.contains($0) }.count
            if left > 0 { return .leftOnCard(count: left, cameras: []) }
        }
        return .saved
    }
}

public extension Manifest {
    /// Arquivos que não passaram na conferência nesta cópia.
    var failedCount: Int { max(totals.failed, failedPaths?.count ?? 0) }

    /// O que ficou no cartão por escolha, sem os auxiliares (XML, THM…): contar os dois juntos parecia mídia
    /// faltando.
    var mediaLeftByChoice: [String] {
        let classifier = FileClassifier()
        return (excludedByChoice ?? []).filter { classifier.classify(fileName: ($0 as NSString).lastPathComponent) != .sidecar }
    }

    /// Esta cópia é da mesma gravação que as `earlier`? Quem responde é a própria cópia, que olhou o cartão; em
    /// registro antigo, os arquivos em comum têm de ser os mesmos.
    internal func continues(_ earlier: [Manifest]) -> Bool {
        if let same = sameRecordingAs { return earlier.contains { same.contains($0.offloadId) } }
        return earlier.allSatisfy { $0.agrees(with: self) }
    }

    /// Os arquivos em comum são os mesmos (tamanho e data)? Um cartão formatado na câmera pode manter a
    /// identidade do volume e repetir os nomes: o DSC00001 de antes não vale pelo de agora.
    internal func agrees(with other: Manifest) -> Bool {
        if offloadId == other.offloadId { return true }
        let theirs = Dictionary(other.files.map { ($0.sourceRelPath, $0) }, uniquingKeysWith: { a, _ in a })
        return files.filter(\.isMedia).allSatisfy { f in
            guard let t = theirs[f.sourceRelPath] else { return true }
            guard f.bytes == t.bytes else { return false }
            guard let a = f.sourceDate, let b = t.sourceDate else { return true }
            return abs(a.timeIntervalSince(b)) <= 1
        }
    }
}

public extension Manifest.FileRecord {
    /// Guardado na pasta oculta do projeto (auxiliares e não reconhecidos), fora da organização da mídia.
    var isAside: Bool { destRelPath.contains("/.cardflow/") }
    /// Foto, vídeo, áudio ou cinema, e não um arquivo de gestão da câmera (mesmo dentro de um pacote de cinema).
    var isMedia: Bool { [.photo, .video, .audio, .cinema].contains(type) }
}
