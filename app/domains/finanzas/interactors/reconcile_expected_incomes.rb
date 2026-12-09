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

      # @return [Integer] cuántos esperados se cumplieron en esta llamada
      def call(account_id:)
        pending = @expected.pending_for(account_id: account_id)
        return 0 if pending.empty?

        today = (Time.now.utc - 5 * 3600).to_date
        claimed = @expected.claimed_transaction_ids(account_id: account_id)
        fulfilled = 0
        pending.each do |income|
          match = best_match(account_id, income, today, claimed)
          next unless match

          @expected.fulfill!(income[:id], transaction_id: match[:id])
          claimed << match[:id]
          fulfilled += 1
        end
        fulfilled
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
