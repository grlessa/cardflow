import Foundation

public extension OffloadOutcome {
    /// Tudo que foi pedido está salvo: nada falhou E algo foi de fato salvo (conferido agora OU já estava
    /// presente). Um cartão vazio, ou um filtro errado que não copiou nada, não conta como salvo.
    private var copiedWhatWasAsked: Bool {
        failures.isEmpty && manifestFailures.isEmpty && (verifiedCount > 0 || (skippedMediaCount ?? skipped.count) > 0)
    }

    /// O cartão pode ser formatado com segurança? Só com o pedido salvo E nada restando no cartão sem cópia,
    /// por falha ou por escolha.
    ///
    /// Esta é a decisão mais sensível do app, então é ÚNICA: a formatação automática, o veredito "Pode
    /// formatar", o selo do cartão, a notificação e a linha de comando chamam todos esta mesma função, pra a
    /// tela nunca dar luz verde divergindo do que a trava faz.
    var canSafelyFormatCard: Bool { copiedWhatWasAsked && filesLeft == 0 }

    /// O pedido está salvo e conferido, mas ficaram arquivos só no cartão (outra mídia, outra data, outra
    /// câmera). Não é falha: o cartão pode ser ejetado, só não pode ser formatado ainda.
    var copiedLeavingFiles: Bool { copiedWhatWasAsked && filesLeft > 0 }
}
