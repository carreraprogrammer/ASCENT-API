module Finanzas
  module Repositories
    # ASC-14: lecturas y escrituras de la aplicación de un pago a una deuda (la transacción y el saldo de la deuda).
    class DebtApplicationRepository
      BOGOTA = "America/Bogota".freeze

      # La transacción de la cuenta bloqueada: { id:, amount:, debt_id:, application: Hash | nil }.
      def lock_transaction(id, account_id:)
        record = ::Transaction.lock.find_by(id: id, account_id: account_id)
        return nil unless record

        meta = record.metadata.is_a?(Hash) ? record.metadata : {}
        { id: record.id, amount: record.amount.to_i, debt_id: record.debt_id, application: meta["debt_application"] }
      end

      # La deuda de la cuenta bloqueada: { id:, balance:, rate: BigDecimal }.
      def lock_debt(id, account_id:)
        record = ::Debt.lock.find_by(id: id, account_id: account_id)
        return nil unless record

        { id: record.id, balance: record.current_balance.to_i, rate: record.interest_rate.to_d }
      end

      # Liga la transacción a la deuda y guarda la aplicación en su metadata; mueve el saldo si new_balance viene.
      def apply!(transaction_id:, debt_id:, application:, new_balance: nil)
        transaction = ::Transaction.find(transaction_id)
        meta = transaction.metadata.is_a?(Hash) ? transaction.metadata : {}
        transaction.update!(debt_id: debt_id, metadata: meta.merge("debt_application" => application))
        ::Debt.find(debt_id).update!(current_balance: new_balance) if new_balance
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::InvalidTransaction, e.message
      end

      # Quita la aplicación de la metadata de la transacción y, si new_balance viene, devuelve ese saldo a la deuda.
      def unapply!(transaction_id:, debt_id: nil, new_balance: nil)
        transaction = ::Transaction.find(transaction_id)
        meta = transaction.metadata.is_a?(Hash) ? transaction.metadata : {}
        transaction.update!(metadata: meta.except("debt_application"))
        ::Debt.find(debt_id).update!(current_balance: new_balance) if debt_id && new_balance
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::InvalidTransaction, e.message
      end

      # El día (Bogotá) del último ajuste manual del saldo de la deuda hecho con crear_o_editar_deuda, o nil.
      def last_manual_adjustment_on(debt_id:, account_id:)
        events = ::AuditEvent.where(account_id: account_id, record_type: "Debt", record_id: debt_id.to_s,
                                    tool: "crear_o_editar_deuda").order(created_at: :desc)
        event = events.find do |e|
          e.before.is_a?(Hash) && e.after.is_a?(Hash) && e.before["current_balance"].to_i != e.after["current_balance"].to_i
        end
        event&.created_at&.in_time_zone(BOGOTA)&.to_date
      end
    end
  end
end
