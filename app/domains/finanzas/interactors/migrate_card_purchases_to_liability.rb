module Finanzas
  module Interactors
    # ASC-8: pasa al pasivo de su tarjeta las compras con tarjeta que ya estaban dentro de los ajustes de saldo
    # (las posteriores al corte), y corrige esos ajustes por la suma exacta reasignada en la MISMA operación.
    # Invariante: el saldo de cada cuenta un instante antes y después es idéntico; si no lo es, la operación
    # aborta y no queda nada escrito. Aditiva: no borra transacciones ni cambia monto, fecha ni concepto
    # (solo financial_account_id), deja auditoría de cada reasignación y es idempotente (la segunda corrida
    # no encuentra nada que mover). Solo las tarjetas listadas en card_adjustment_ids se migran; una tarjeta
    # sin ajuste (la segunda) parte de cero. La cuenta demo solo recibe el esquema.
    #
    # @param principal_adjustment_id [Integer] ajuste de saldo de la Principal que absorbió las compras
    # @param card_adjustment_ids [Hash{String=>Integer}] terminación => ajuste del pasivo de esa tarjeta
    # @param apply [Boolean] false = solo calcula (no escribe nada)
    # @return [Hash] { applied:, already:, reassigned:, total_reassigned:, by_card: }
    class MigrateCardPurchasesToLiability
      CARD_TEXT = /(?:\btc\s*#?|\*{2,}\s*)(\d{4})\b/i.freeze
      AUDIT_TOOL = "migrate_card_purchases_to_liability".freeze

      def initialize(accounts: Finanzas::Repositories::FinancialAccountRepository.new,
                     audit: Finanzas::Repositories::AuditEventRepository.new)
        @accounts = accounts
        @audit = audit
      end

      def call(account_id:, since:, principal_adjustment_id:, card_adjustment_ids:, apply: false)
        account = ::Account.find(account_id)
        raise ArgumentError, "La cuenta demo solo recibe el esquema: no se migra" if account.owner_user&.demo

        since = since.to_date
        cards = @accounts.cards_for(account_id: account_id).index_by { |c| c[:metadata]["card_last4"].to_s }
        card_adjustment_ids = card_adjustment_ids.to_h.transform_keys(&:to_s)
        plan = purchases_to_move(account_id, since, cards, card_adjustment_ids)
        total = plan.sum { |p| p[:txn].amount.to_i }

        outcome = { applied: false, already: plan.empty?, reassigned: plan.size, total_reassigned: total,
                    by_card: plan.group_by { |p| p[:last4] }.transform_values { |rows| rows.sum { |r| r[:txn].amount.to_i } } }
        return outcome if plan.empty? || !apply

        ActiveRecord::Base.transaction do
          before = @accounts.native_balances(account_id: account_id).transform_values(&:to_d)
          move(account_id, plan, principal_adjustment_id, card_adjustment_ids)
          after = @accounts.native_balances(account_id: account_id).transform_values(&:to_d)
          unless same_balances?(before, after)
            raise Finanzas::Errors::InvalidTransaction, "Invariante de saldos rota: la migración se revierte"
          end
        end
        outcome.merge(applied: true, already: false)
      end

      private

      def purchases_to_move(account_id, since, cards, card_adjustment_ids)
        ::Transaction.where(account_id: account_id, transaction_type: "expense", status: "confirmed", payment_source: "credit_card",
                            financial_account_id: nil, currency: FinancialAccount::MAIN_CURRENCY)
                     .where("date >= ?", since.iso8601).order(:id).filter_map do |txn|
          last4 = card_of(txn)
          card = cards[last4]
          next unless card && card_adjustment_ids.key?(last4)

          { txn: txn, last4: last4, card: card }
        end
      end

      def card_of(txn)
        meta = txn.metadata.to_h["card_last4"].to_s.gsub(/\D/, "").last(4).presence
        meta || [ txn.product, txn.concept ].compact.join(" ")[CARD_TEXT, 1]
      end

      def move(account_id, plan, principal_adjustment_id, card_adjustment_ids)
        plan.each do |row|
          txn = row[:txn]
          before = @audit.snapshot("Transaction", txn.id, account_id: account_id)
          txn.update_columns(financial_account_id: row[:card][:id], updated_at: Time.current)
          record(account_id, "Transaction", txn.id, before, @audit.snapshot("Transaction", txn.id, account_id: account_id))
        end

        correct(account_id, principal_adjustment_id, -plan.sum { |r| r[:txn].amount.to_i })
        plan.group_by { |r| r[:last4] }.each do |last4, rows|
          correct(account_id, card_adjustment_ids.fetch(last4), -rows.sum { |r| r[:txn].amount.to_i })
        end
      end

      def correct(account_id, adjustment_id, delta)
        adjustment = ::BalanceAdjustment.lock.find_by!(id: adjustment_id, account_id: account_id)
        before = @audit.snapshot("BalanceAdjustment", adjustment.id, account_id: account_id)
        adjustment.update_columns(amount: adjustment.amount + delta, updated_at: Time.current)
        record(account_id, "BalanceAdjustment", adjustment.id, before, @audit.snapshot("BalanceAdjustment", adjustment.id, account_id: account_id))
      end

      def record(account_id, type, id, before, after)
        @audit.create!(account_id: account_id, actor: "system", tool: AUDIT_TOOL, record_type: type, record_id: id.to_s,
                       before: before, after: after)
      end

      def same_balances?(before, after)
        (before.keys | after.keys).all? { |k| before.fetch(k, 0).to_d == after.fetch(k, 0).to_d }
      end
    end
  end
end
