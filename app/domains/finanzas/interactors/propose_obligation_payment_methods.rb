module Finanzas
  module Interactors
    # ASC-10: valor inicial del medio de pago de cada obligación recurrente vigente (de los pesos o de una tarjeta),
    # mirando con qué se pagaron las últimas 3 veces (transacciones ligadas a la obligación):
    #   las 3 con la misma tarjeta -> card con esa tarjeta; las 3 en pesos -> cash;
    #   mezcla, tarjeta desconocida o menos de 3 pagos -> queda en cash y por revisar (payment_method_needs_review).
    # No toca las que ya tienen medio de pago fijado (payment_method_reviewed_at): lo que Daniel revisó no se cambia.
    # Las cuotas de las deudas ligadas a una tarjeta no se proponen: salen en el pago de esa tarjeta.
    # Con apply: false cuenta lo que haría sin escribir.
    class ProposeObligationPaymentMethods
      HISTORY = 3

      def initialize(obligations: Finanzas::Repositories::RecurringObligationRepository.new,
                     accounts: Finanzas::Repositories::FinancialAccountRepository.new)
        @obligations = obligations
        @accounts = accounts
      end

      # @return [Hash] { card: n, cash: n, needs_review: n }
      def call(account_id:, apply: true)
        cards = @accounts.cards_for(account_id: account_id)
        card_ids = cards.map { |c| c[:id] }
        linked_debts = cards.flat_map { |c| Array(c[:metadata]["installment_debt_ids"]).map(&:to_i) }
        counts = { card: 0, cash: 0, needs_review: 0 }

        @obligations.pending_payment_method(account_id).each do |obligation|
          next if obligation[:source_type] == "Debt" && linked_debts.include?(obligation[:source_id].to_i)

          proposal = propose(@obligations.recent_payments(obligation[:id], limit: HISTORY), card_ids)
          counts[proposal[:kind]] += 1
          @obligations.set_payment_method(obligation[:id], proposal[:attrs]) if apply
        end
        counts
      end

      private

      def propose(payments, card_ids)
        return review if payments.size < HISTORY

        kinds = payments.map { |payment| kind_of(payment, card_ids) }
        if kinds.all?(:cash)
          { kind: :cash, attrs: { payment_method: "cash", payment_card_id: nil, payment_method_needs_review: false } }
        elsif kinds.all?(Integer) && kinds.uniq.size == 1
          { kind: :card, attrs: { payment_method: "card", payment_card_id: kinds.first, payment_method_needs_review: false } }
        else
          review
        end
      end

      # La obligación queda en cash y por revisar; no se asigna payment_method (no se da por fijado).
      def review
        { kind: :needs_review, attrs: { payment_method_needs_review: true } }
      end

      # id de la tarjeta, :cash (pesos) o :unknown (con tarjeta, pero sin saber cuál).
      def kind_of(payment, card_ids)
        return payment[:financial_account_id] if payment[:financial_account_id] && card_ids.include?(payment[:financial_account_id])
        return :unknown if payment[:payment_source] == "credit_card"

        :cash
      end
    end
  end
end
