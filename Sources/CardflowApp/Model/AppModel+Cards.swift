import Foundation
import OffloadKit

/// Ciclo de vida de cada cartão: aparece -> é lido UMA vez -> prévia recalculada sobre a lista em memória
/// (trocar mídia, destino ou modelo não relê o cartão) -> sai do Mac.
extension AppModel {
    /// Sincroniza `cards` com as fontes montadas. O mesmo caminho com outro volume (outro "Untitled") é
    /// outro cartão: o anterior sai e o novo é lido do zero.
    func syncCards(with srcs: [ExternalVolume]) {
        var next: [CardSession] = []
        for v in srcs {
            if let existing = cards.first(where: { $0.id == v.id && Self.sameMedium($0.volume, v) }) {
                next.append(existing)
            } else if let renamed = cards.first(where: { Self.sameRenamedMedium($0.volume, v) }),
                      !next.contains(where: { $0 === renamed }) {
                // Volume renomeado pelo usuário no Finder: preserva a sessão e atualiza caminho/watcher.
                let oldID = renamed.id
                renamed.volume = v
                if selection == .card(oldID) { selection = .card(renamed.id) }
                renamed.watcher?.stop()
                startWatching(renamed)
                next.append(renamed)
            } else if let owner = cards.first(where: { Self.ownsRemount($0, v) }), !next.contains(where: { $0 === owner }) {
                // O volume que volta da formatação (mesmo disco físico) é o MESMO cartão, não um novo e vazio.
                // Atualiza `volume` (novo UUID/caminho) e limpa a flag única de remontagem.
                let oldID = owner.id
                owner.volume = v
                owner.remountedAfterFormat = true
                owner.awaitingPostFormatRemount = false
                if let bsd = v.physicalDeviceID, case .done = owner.formatState {
                    formattingWholeDiskBSDs.remove(bsd)
                }
                if selection == .card(oldID) { selection = .card(owner.id) }
                owner.watcher?.stop()
                startWatching(owner)
                next.append(owner)
            } else {
                let c = CardSession(volume: v, mediaChoice: defaultMediaChoice)
                c.defaultCamera = CameraMetadata.defaultName(avoiding: Set((cards + next).map(\.defaultCamera)))
                c.camera = c.defaultCamera
                next.append(c)
                startScan(c)
                startWatching(c)
            }
        }
        // Formatando (ou aguardando remontar 1x logo após formatar): o cartão desmonta e volta sem "sair".
        for c in cards where Self.isFormatInFlight(c) && !next.contains(where: { $0 === c }) { next.append(c) }
        let leaving = cards.filter { old in !next.contains { $0 === old } }
        let arrived = next.filter { new in !cards.contains { $0 === new } }
        cards = next
        for c in leaving { cardDidLeave(c) }
        // Seleção: sem nada escolhido, o primeiro cartão; cartão novo ganha a vez se o que está à vista
        // não está ocupado (copiando, na fila, formatando).
        let current: CardSession? = { if case .card(let id)? = selection { return card(id: id) }; return nil }()
        if !selectionByUser {
            if let first = cards.first { selection = .card(first.id) }
        } else if let new = arrived.first, current == nil || current?.isDone == true {
            selection = .card(new.id)
        } else if selection == nil || isCardSelectionGone, let first = cards.first {
            selection = .card(first.id)
        }
    }

    private var isCardSelectionGone: Bool {
        if case .card(let id)? = selection { return card(id: id) == nil }
        return false
    }

    /// Formatação em andamento (`.formatting`), ou recém-terminada ainda aguardando a 1ª remontagem.
    /// Nunca inclui `.checking` nem `.confirming`: tirar o cartão antes de confirmar cancela e remove o cartão.
    private static func isFormatInFlight(_ c: CardSession) -> Bool {
        switch c.formatState {
        case .formatting: return true
        case .done:
            return c.awaitingPostFormatRemount && !c.ejected
                && (c.formattedAt.map { Date().timeIntervalSince($0) < 30 } ?? false)
        default: return false
        }
    }

    /// Este cartão é dono do volume `v`? Exclusivamente durante `.formatting` ou na primeira remontagem
    /// pós-formatação (`awaitingPostFormatRemount`), para nunca absorver um cartão novo inserido depois.
    private static func ownsRemount(_ c: CardSession, _ v: ExternalVolume) -> Bool {
        guard let disk = c.volume.physicalDeviceID, disk == v.physicalDeviceID else { return false }
        switch c.formatState {
        case .formatting: return true
        case .done: return c.awaitingPostFormatRemount && !c.ejected
        default: return false
        }
    }

    private static func sameMedium(_ a: ExternalVolume, _ b: ExternalVolume) -> Bool {
        a.volumeUUID == b.volumeUUID && a.totalBytes == b.totalBytes
    }

    private static func sameRenamedMedium(_ a: ExternalVolume, _ b: ExternalVolume) -> Bool {
        guard let ua = a.volumeUUID, !ua.isEmpty, ua == b.volumeUUID else { return false }
        return a.physicalDeviceID == b.physicalDeviceID && a.totalBytes == b.totalBytes
    }

    /// O cartão saiu do Mac. Cancela tarefas pendentes, tira da fila e, se terminou bem, deixa resumo.
    func cardDidLeave(_ card: CardSession) {
        card.scanTask?.cancel()
        card.cameraTask?.cancel()
        card.watcher?.stop(); card.watcher = nil
        if let bsd = card.volume.physicalDeviceID { formattingWholeDiskBSDs.remove(bsd) }
        if case .checking = card.formatState { card.formatState = .idle }
        if case .confirming = card.formatState { card.formatState = .idle }
        if card.phase == .queued {
            batchCount = max(0, batchCount - 1)
        }
        queue.remove(card.sessionID.uuidString)
        let wasSelected: Bool = {
            switch selection {
            case .card(let id)?: return id == card.id
            case nil: return true   // sem escolha, o detalhe mostrava este cartão
            default: return false
            }
        }()
        reloadHistory()   // em segundo plano: Recentes ganha a cópia assim que a lista chega
        let doneID = UUID().uuidString
        let ctx = card.offloadContext ?? (card.isAlreadyCopied ? currentOffloadContext(for: card) : nil)
        let dests = ctx?.destinations ?? offloadDestinations
        if let done = CompletedCard.make(from: card, destinations: dests, manifestPaths: []) {
            let finalDone = CompletedCard(id: doneID, name: done.name, mediaKind: done.mediaKind,
                                          files: done.files, bytes: done.bytes, destinations: done.destinations,
                                          steps: done.steps, verdict: done.verdict, fileSystem: done.fileSystem,
                                          manifestPaths: done.manifestPaths, pathSegments: done.pathSegments)
            completed.insert(finalDone, at: 0)
            if completed.count > 6 { completed.removeLast(completed.count - 6) }
            // Se era cartão "já estava copiado" sem manifestPaths no phase, resolve caminhos fora da main thread.
            if finalDone.manifestPaths.isEmpty, let ctx, let scanned = card.scanned {
                Task.detached { [weak self] in
                    let paths = Self.findManifestPaths(scanned: scanned, ctx: ctx)
                    guard !paths.isEmpty else { return }
                    await MainActor.run { [weak self] in
                        guard let self, let idx = self.completed.firstIndex(where: { $0.id == doneID }) else { return }
                        let old = self.completed[idx]
                        self.completed[idx] = CompletedCard(id: old.id, name: old.name, mediaKind: old.mediaKind,
                                                            files: old.files, bytes: old.bytes, destinations: old.destinations,
                                                            steps: old.steps, verdict: old.verdict, fileSystem: old.fileSystem,
                                                            manifestPaths: paths, pathSegments: old.pathSegments)
                    }
                }
            }
            if wasSelected {
                selection = .completed(finalDone.id)
                selectionByUser = true   // fica no resumo; cartão novo que chegar toma a vez
            }
            return
        }
        guard wasSelected else { return }
        selection = cards.first.map { .card($0.id) }
    }

    /// Fecha o resumo de um cartão concluído.
    func dismissCompleted(_ id: String) {
        completed.removeAll { $0.id == id }
        if case .completed(let sel)? = selection, sel == id {
            selection = cards.first.map { .card($0.id) }
        }
    }

    // MARK: Mudanças no cartão conectado

    /// Relê o cartão quando algo muda nele (FSEvents), pra a prévia nunca ficar velha.
    func startWatching(_ card: CardSession) {
        card.watcher = FolderWatcher(path: card.volume.url.path) { [weak self, weak card] in
            guard let self, let card else { return }
            self.rescan(card)
        }
    }

    /// Dá pra reler agora? Não durante a leitura, a fila, a cópia ou a formatação (que troca o volume).
    func canRescan(_ card: CardSession) -> Bool {
        guard card.scanTask == nil, !card.isBusy else { return false }
        if case .unreadable = card.phase { return true }
        guard card.scanned != nil else { return false }
        switch card.formatState {
        case .checking, .confirming, .formatting, .done: return false
        default: break
        }
        switch card.phase {
        case .ready, .finished, .failed: return true
        default: return false
        }
    }

    func rescan(_ card: CardSession) {
        guard canRescan(card) else { return }
        if case .unreadable = card.phase { startScan(card); return }
        let root = card.volume.url
        card.scanTask = Task.detached { [weak self] in
            let result = Result { try CardScanner(classifier: FileClassifier()).scan(cardRoot: root) }
            await MainActor.run { [weak self] in
                card.scanTask = nil
                guard let self, self.cards.contains(where: { $0 === card }) else { return }
                switch result {
                case .success(let files): _ = self.applyRescan(card, files: files)
                // a lista na tela deixou de ser confiável; uma cópia já terminada continua valendo
                case .failure(let error): if card.phase == .ready { self.markUnreadable(card, error) }
                }
            }
        }
    }

    /// Não deu pra ler o cartão inteiro. Mostra o motivo em vez de uma lista menor ou de "Vazio".
    func markUnreadable(_ card: CardSession, _ error: any Error) {
        card.previewGeneration &+= 1   // descarta uma prévia que ainda esteja a caminho
        card.scanned = nil; card.preview = nil; card.tree = []
        card.copyWaitingFor = nil; card.previewPending = false
        card.isCancelling = false
        card.formatState = .idle
        card.phase = .unreadable(Self.unreadableMessage(error))
    }
    static func unreadableMessage(_ error: any Error) -> String {
        localizedMessage(for: (error as? OffloadError) ?? .cardUnreadable(""))
    }

    /// Volta pra tela de escolha depois de uma cópia (ou de a trava recusar a formatação), com o cartão relido.
    func reopen(_ card: CardSession) {
        guard !card.isBusy, !card.ejected else { return }
        returnToReady(card)
        recomputePreview(card)
        rescan(card)
    }

    /// O resultado anterior não vale mais pra este cartão.
    private func returnToReady(_ card: CardSession) {
        card.phase = .ready
        card.finishedAt = nil; card.startedAt = nil; card.lastElapsed = nil
        card.frozenPathSegments = nil; card.frozenTotalBytes = nil
        card.formatState = .idle
    }

    /// Alguma escolha deste cartão está deixando arquivos de fora, e dá pra desfazer daqui? (um modelo que
    /// trava a mídia só muda no próprio modelo)
    func canSelectEverything(_ card: CardSession) -> Bool {
        card.captureDateFilter != .all || !card.excludedCameras.isEmpty
            || (workingPreset.media.mode != .locked && card.mediaChoice != .both)
    }

    /// "Copiar tudo" / "Copiar o resto": tira os filtros deste cartão e copia o que faltar.
    func copyEverything(_ card: CardSession) {
        guard !card.isBusy, !card.ejected, canSelectEverything(card) else { return }
        card.mediaChoice = .both
        card.captureDateFilter = .all
        card.excludedCameras = []
        returnToReady(card)
        card.copyWaitingFor = destinationPaths
        recomputePreview(card)
    }

    /// Aplica a releitura. Mudou alguma coisa: atualiza a lista e a prévia; um cartão que já tinha terminado
    /// e ganhou ou perdeu arquivos volta a "pronto pra copiar" (o resultado anterior não vale mais pra ele).
    @discardableResult
    func applyRescan(_ card: CardSession, files: [MediaFile]) -> Bool {
        func key(_ f: [MediaFile]) -> [String: Int64] { Dictionary(f.map { ($0.relPath, $0.size) }, uniquingKeysWith: { a, _ in a }) }
        guard key(files) != key(card.scanned ?? []) else { return false }
        let oldGroups = Set((card.scanned ?? []).map(CameraGroups.key(for:)))
        let newGroups = Set(files.map(CameraGroups.key(for:)))
        card.scanned = files
        if !newGroups.subtracting(oldGroups).isEmpty {
            // Chegaram pastas/câmeras novas no cartão: permite detectar câmera de novo.
            card.cameraDetected = false
        }
        switch card.phase {
        case .finished, .failed: returnToReady(card)
        default: break
        }
        autoDetectCamera(card)
        recomputePreview(card)
        return true
    }

    /// Ao voltar pro app: recheca permissões, espaço livre e relê cartões parados.
    func refreshOnActivate() {
        formatter.refreshPermission()
        probeInternalPermissions()
        refreshDiskSpaces()
        for c in cards {
            recomputePreview(c)
            if canRescan(c) { rescan(c) }
        }
    }

    func startScan(_ card: CardSession) {
        card.phase = .scanning
        let root = card.volume.url
        let bsd = card.volume.physicalDeviceID
        card.scanTask = Task.detached { [weak self] in
            let result = Result { try CardScanner(classifier: FileClassifier()).scan(cardRoot: root) }
            let diskBytes = bsd.flatMap { PhysicalDisk.wholeDiskSize(bsdName: $0) }
            await self?.scanFinished(card, result, wholeDiskBytes: diskBytes)
        }
    }

    func scanFinished(_ card: CardSession, _ result: Result<[MediaFile], any Error>, wholeDiskBytes: UInt64?) {
        guard cards.contains(where: { $0 === card }) else { return }
        if let wholeDiskBytes { card.wholeDiskBytes = wholeDiskBytes }
        card.scanTask = nil
        switch result {
        case .success(let files): card.scanned = files
        case .failure(let error): markUnreadable(card, error); return
        }
        if card.phase == .scanning { card.phase = .ready }
        autoDetectCamera(card)
        recomputePreview(card)
    }

    /// Mídia que a cópia deste cartão usa (o modelo pode travar).
    func effectiveMedia(_ card: CardSession) -> Preset.Media.Kind {
        let p = workingPreset
        return p.media.mode == .locked ? p.media.lockedTo : card.mediaChoice
    }

    /// Recalcula a prévia sobre a lista já lida, em segundo plano. Resultado antigo é descartado.
    /// Cartões já concluídos (`.finished` ou `.done`) mantêm seu resumo congelado.
    func recomputePreview(_ card: CardSession) {
        guard let scanned = card.scanned else { return }
        switch card.phase { case .running, .queued, .finished: return; default: break }
        if case .done = card.formatState { return }
        card.previewGeneration &+= 1
        card.previewPending = true
        let gen = card.previewGeneration
        let dests = offloadDestinations
        let preset = previewPreset
        let media = effectiveMedia(card)
        let interval = card.capturedIn
        let internalDests = Set(dests.filter { isInternalDestination($0) })
        let root = card.volume.url
        let camera = card.camera, cardName = card.volume.name
        let cameras = card.camerasByGroup, excluded = card.excludedGroups
        var session = sessionValues
        session["camera"] = camera
        Task.detached { [self] in
            let locale = AppLocale.effective
            let service = CopyService(preset: preset, spaceProvider: VolumeFreeSpace(), locale: locale)
            let pv = try? service.preview(scanned: scanned, cardRoot: root, chosenMedia: media, destinations: dests,
                                          capturedIn: interval, excludedGroups: excluded, internalDestinations: internalDests)
            let tree = OrganizationTree.build(files: service.selectedFiles(scanned, chosenMedia: media, capturedIn: interval,
                                                                           excludedGroups: excluded),
                                              preset: preset, camera: camera, cameras: cameras, cardName: cardName, sessionValues: session,
                                              lote: pv?.lote?.numero, locale: locale)
            await MainActor.run {
                guard card.previewGeneration == gen else { return }
                card.previewPending = false
                card.lastPreviewMedia = media
                card.preview = pv
                card.tree = tree
                if let asked = card.copyWaitingFor {
                    card.copyWaitingFor = nil
                    // não começa se algo impedir (sem espaço, sem destino, disco trocado): a tela diz o quê
                    if asked == self.destinationPaths { self.enqueueCopy(card) }
                }
            }
        }
    }

    func recomputeAllPreviews() {
        for c in cards {
            autoDetectCamera(c)
            recomputePreview(c)
        }
    }

    /// Vale só pra este cartão. O que um cartão novo traz marcado é escolhido nos Ajustes: antes, filtrar um
    /// cartão mudava também o próximo, sem avisar.
    func setMediaChoice(_ kind: Preset.Media.Kind, for card: CardSession) {
        card.mediaChoice = kind
        choiceChanged(card)
    }

    func setCaptureDateFilter(_ filter: CaptureDateFilter, for card: CardSession) {
        card.captureDateFilter = filter
        choiceChanged(card)
    }

    /// A pessoa mexeu na escolha: refaz a conta, e uma cópia que esperava por ela não começa sozinha.
    func choiceChanged(_ card: CardSession) {
        card.copyWaitingFor = nil
        recomputePreview(card)
    }

    /// Preenche a câmera pelo metadado (EXIF/QuickTime) dos arquivos legíveis. Não atropela ajuste manual.
    func autoDetectCamera(_ card: CardSession) {
        guard !card.cameraDetected, let scanned = card.scanned else { return }
        card.cameraDetected = true
        card.cameraTask?.cancel()
        card.cameraTask = Task { [weak self, weak card] in
            let byGroup = await CameraGroups.detect(in: scanned).mapValues(CameraMetadata.shortName)
            guard !Task.isCancelled, let self, let card,
                  self.cards.contains(where: { $0 === card }), !card.isBusy else { return }
            guard !byGroup.isEmpty else { return }
            card.detectedByGroup = byGroup
            if let main = card.cameraEntries.first(where: { $0.detected != nil })?.detected {
                card.detectedCamera = main
                if !card.cameraEdited { card.camera = main }
            }
            self.recomputePreview(card)
        }
    }
}
