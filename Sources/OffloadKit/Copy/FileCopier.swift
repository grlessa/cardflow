import Foundation

/// Cópia + verificação de um arquivo. Protocolo pra permitir injetar um copiador de teste
/// (ex.: que força o verify a falhar) e cobrir o caminho crítico de detecção de corrupção.
public protocol FileCopying {
    @discardableResult
    func copy(source: URL, to destinations: [URL], onChunk: (Int) -> Void, isCancelled: () -> Bool) throws -> UInt64
    func verify(expectedHash: UInt64, fileAt url: URL) throws -> Bool
    /// Igual, mas para no meio do arquivo se a pessoa mandar parar. Lança `CancellationError`.
    func verify(expectedHash: UInt64, fileAt url: URL, isCancelled: () -> Bool) throws -> Bool
}

public extension FileCopying {
    func verify(expectedHash: UInt64, fileAt url: URL, isCancelled: () -> Bool) throws -> Bool {
        if isCancelled() { throw CancellationError() }
        return try verify(expectedHash: expectedHash, fileAt: url)
    }
}

public struct FileCopier: FileCopying {
    private let chunkSize: Int
    public init(chunkSize: Int = 1 << 22) { self.chunkSize = chunkSize }   // 4 MB

    /// Lê a origem UMA vez: grava em todos os destinos e calcula o xxHash64 da origem no caminho.
    /// Cria os diretórios intermediários. Retorna o hash da origem.
    /// `onChunk` recebe o nº de bytes de cada bloco gravado — pra mostrar progresso DENTRO de um
    /// arquivo grande (senão a barra fica parada até o arquivo inteiro terminar).
    @discardableResult
    public func copy(source: URL, to destinations: [URL], onChunk: (Int) -> Void = { _ in },
                     isCancelled: () -> Bool = { false }) throws -> UInt64 {
        let fm = FileManager.default
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }

        var writers: [FileHandle] = []
        defer { for w in writers { try? w.close() } }
        for dest in destinations {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            // POSIX open com O_TRUNC preserva o errno real (EACCES/EPERM/ENOSPC/EROFS) em vez de
            // mascarar a falha do FileManager.createFile como NSFileNoSuchFileError.
            let fd = open(dest.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            guard fd >= 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                              userInfo: [NSFilePathErrorKey: dest.path])
            }
            writers.append(FileHandle(fileDescriptor: fd, closeOnDealloc: true))
        }

        var hasher = XXHash64()
        var done = false
        while !done {
            // Parar responsivo: checa cancelamento a cada bloco (não só entre arquivos), pra interromper
            // no meio de um vídeo grande. O parcial em escrita é varrido depois (atomicidade garante segurança).
            if isCancelled() { throw CancellationError() }
            // autoreleasepool: sem ele, os `Data` autoreleased de cada read acumulam na
            // memória em thread de fundo (copiando dezenas de GB = dezenas de GB de RAM).
            try autoreleasepool {
                guard let data = try reader.read(upToCount: chunkSize), !data.isEmpty else { done = true; return }
                data.withUnsafeBytes { hasher.update($0) }
                for w in writers { try w.write(contentsOf: data) }
                onChunk(data.count)
            }
        }
        // fsync: entrega os bytes ao disco. Só depois disso a conferência consegue descartar a cópia que
        // ficou na memória (`PageCache`) e reler do disco de verdade. Não força o cache interno do drive
        // (isso seria F_FULLFSYNC, bem mais lento).
        for w in writers { try w.synchronize() }

        // preserva data de modificação/criação da origem (uma cópia do Finder faz isso). Sem isto,
        // tudo ficaria datado do momento do offload, quebrando "ordenar por data" no Finder. Não afeta
        // a conferência (que confere o CONTEÚDO, não a metadata). best-effort: nunca derruba a cópia.
        if let attrs = try? fm.attributesOfItem(atPath: source.path) {
            var keep: [FileAttributeKey: Any] = [:]
            if let m = attrs[.modificationDate] { keep[.modificationDate] = m }
            if let c = attrs[.creationDate] { keep[.creationDate] = c }
            if !keep.isEmpty { for dest in destinations { try? fm.setAttributes(keep, ofItemAtPath: dest.path) } }
        }
        return hasher.finalize()
    }

    /// Relê o arquivo de destino do disco, não da memória, e confirma que o hash bate com o esperado.
    public func verify(expectedHash: UInt64, fileAt url: URL) throws -> Bool {
        try verify(expectedHash: expectedHash, fileAt: url, isCancelled: { false })
    }

    public func verify(expectedHash: UInt64, fileAt url: URL, isCancelled: () -> Bool) throws -> Bool {
        try XXHash64.hash(fileAt: url, bypassCache: true, isCancelled: isCancelled) == expectedHash
    }
}
