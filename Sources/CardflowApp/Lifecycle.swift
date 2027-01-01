import AppKit
import OffloadKit

extension AppModel {
    /// Alguma cópia, fila ou formatação em andamento, ou uma cópia já pedida que vai começar.
    /// A fila também conta: o cartão pode sair do Mac com a cópia dele ainda sendo conferida.
    var isWorking: Bool { cards.contains(where: { $0.isBusy || $0.copiesWhenReady }) || !queue.isIdle }

    enum QuitCheck: Equatable {
        case now            // nada em andamento
        case confirmStop    // copiando ou na fila: sair no meio deixa a cópia pela metade
        case waitFormatting // formatando: o cartão não pode ficar pela metade
    }
    var quitCheck: QuitCheck {
        if cards.contains(where: { if case .formatting = $0.formatState { return true }; return false }) { return .waitFormatting }
        return isWorking ? .confirmStop : .now
    }

    /// Para tudo e só volta quando cada cópia gravou o registro do que já tinha conferido.
    func stopAllCopies() async {
        for c in cards { c.copyWaitingFor = nil }
        for c in cards where c.phase == .queued { dequeue(c) }
        if let c = copyingCard { cancelOffload(c) }
        await queue.current?.value
    }
}

/// Fechar a janela ou sair no meio de uma cópia. Sem isto, as duas coisas encerravam o app na hora: a cópia
/// morria sem gravar o registro e ninguém perguntava nada.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    private var stopping = false
    private var canQuit = false

    /// Com trabalho em andamento, fechar a janela deixa o app vivo (ela volta pelo Dock).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !(model?.isWorking ?? false) }

    /// Nunca usa `.terminateLater`: se o pedido vier de dentro da fila principal (`DispatchQueue.main.async`),
    /// ela fica presa esperando e a cópia que precisa terminar nunca avança. Recusa, para, e pede de novo.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !canQuit else { return .terminateNow }
        if stopping {   // pediu de novo enquanto o registro é gravado: mostra a janela, que diz "Parando"
            sender.activate()
            sender.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        switch model.quitCheck {
        case .now:
            return .terminateNow
        case .waitFormatting:
            _ = ask("quit.formatting.title", "quit.formatting.detail", ["quit.formatting.ok"])
            return .terminateCancel
        case .confirmStop:
            guard ask("quit.copying.title", "quit.copying.detail", ["quit.copying.keep", "quit.copying.stop"]) == .alertSecondButtonReturn
            else { return .terminateCancel }
            stopping = true
            Task {
                await model.stopAllCopies()
                stopping = false
                canQuit = !model.isWorking   // se algo começou nesse meio-tempo, pergunta de novo
                NSApp.terminate(nil)
                canQuit = false              // não saiu (uma folha aberta segura o app): a próxima vez pergunta
            }
            return .terminateCancel
        }
    }

    /// O primeiro botão é o do Return: sempre o que não interrompe nada.
    private func ask(_ title: String.LocalizationValue, _ detail: String.LocalizationValue,
                     _ buttons: [String.LocalizationValue]) -> NSApplication.ModalResponse {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: title)
        alert.informativeText = String(localized: detail)
        for b in buttons { alert.addButton(withTitle: String(localized: b)) }
        return alert.runModal()
    }
}
