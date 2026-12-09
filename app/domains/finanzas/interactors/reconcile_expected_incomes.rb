module Finanzas
  module Interactors
    # ASC-10: un ingreso extraordinario esperado se cumple cuando llega el ingreso real. Busca, para cada esperado
    # pendiente, un ingreso confirmado de la misma moneda, sin fuente de ingreso propia (el sueldo y GEM no cuentan),
    # que no haya cumplido otro esperado, con fecha entre 3 días antes y 15 días después de la esperada (sin pasar de
    # hoy) y un monto dentro del 10% del esperado. El más cercano en monto lo cumple: queda "fulfilled" con la
    # transacción y sale de la proyección, así el ingreso no cuenta dos veces. Idempotente.
    class ReconcileExpectedIncomes
      DAYS_BEFORE = 3
      DAYS_AFTER = 15
      AMOUNT_TOLERANCE = BigDecimal("0.10")

      def initialize(expected: Finanzas::Repositories::ExpectedIncomeRepository.new,
                     transactions: Finanzas::Repositories::TransactionRepository.new)
        @expected = expected
        @transactions = transactions
      end

      # Lectura pura: qué esperados pendientes ya tienen su ingreso real. No escribe.
      # @return [Array<Array(Hash, Hash)>] pares [esperado, transacción]
      def matches(account_id:)
        pending = @expected.pending_for(account_id: account_id)
        return [] if pending.empty?

        today = (Time.now.utc - 5 * 3600).to_date
        claimed = @expected.claimed_transaction_ids(account_id: account_id)
        pending.filter_map do |income|
          match = best_match(account_id, income, today, claimed)
          next unless match

          claimed << match[:id]
          [ income, match ]
        end
      end

      # Los esperados de la cuenta con el cumplimiento calculado en memoria (no escribe).
      def preview(account_id:)
        found = matches(account_id: account_id).to_h { |income, tx| [ income[:id], tx[:id] ] }
        @expected.for_account(account_id: account_id).map do |e|
          found.key?(e[:id]) ? e.merge(status: "fulfilled", fulfilled_transaction_id: found[e[:id]]) : e
        end
      end

      # Persiste el cumplimiento (acción explícita, no una lectura).
      # @return [Integer] cuántos esperados se cumplieron en esta llamada
      def call(account_id:)
        pairs = matches(account_id: account_id)
        pairs.each { |income, tx| @expected.fulfill!(income[:id], transaction_id: tx[:id]) }
        pairs.size
      end

      private

      def best_match(account_id, income, today, claimed)
        from = income[:date] - DAYS_BEFORE
        to = [ income[:date] + DAYS_AFTER, today ].min
        return nil if from > to

        expected_amount = income[:amount].to_d
        candidates = @transactions.income_candidates(account_id: account_id, currency: income[:currency], from: from, to: to)
        candidates.reject { |t| claimed.include?(t[:id]) }
                  .select { |t| (t[:amount] - expected_amount).abs <= expected_amount * AMOUNT_TOLERANCE }
                  .min_by { |t| [ (t[:amount] - expected_amount).abs, t[:date] ] }
      end
    end
  end
end
