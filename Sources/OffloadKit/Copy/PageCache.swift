import Foundation

/// Memória de arquivos do macOS. Logo depois de gravar, o conteúdo inteiro continua na RAM, e uma releitura
/// comum (mesmo com `F_NOCACHE`, que só evita GUARDAR páginas novas) devolve essa memória sem tocar no disco.
enum PageCache {
    /// Descarta da memória as páginas do arquivo, pra a próxima leitura vir do disco. Só vale depois do
    /// `fsync`: página ainda não gravada fica. Melhor esforço: se o sistema recusar, a leitura segue normal.
    @discardableResult
    static func discard(_ fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size > 0 else { return false }
        let length = Int(info.st_size)
        guard let map = mmap(nil, length, PROT_READ, MAP_SHARED, fd, 0), map != MAP_FAILED else { return false }
        defer { munmap(map, length) }
        return msync(map, length, MS_INVALIDATE) == 0
    }
}
