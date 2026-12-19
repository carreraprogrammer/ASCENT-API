module Finanzas
  module Interactors
    module Cromo
      # ASC-14 (aplicar_pago_a_obligacion / desaplicar_pago_a_obligacion): liga una transacción a una obligación y fija
      # el período (YYYY-MM) que cubre. Sin period, el vencimiento más cercano que otro pago no cubra. Desaplicar solo
      # suelta el vínculo y el período: la transacción no se toca ni se borra. Repetir no cambia nada.
      class ApplyObligationPayment
        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       update: Finanzas::Interactors::UpdateTransaction.new)
          @audit_repo, @query_repo, @update = audit_repo, query_repo, update
        end

        def apply(account_id:, transaction_id:, obligation_id:, period: nil)
          before = @audit_repo.snapshot("Transaction", transaction_id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "movimiento no encontrado" unless before
          raise Finanzas::CromoErrors::NotFound, "obligación no encontrada" unless obligation_id.present? &&
                                                                                    @query_repo.obligation_in_account?(obligation_id, account_id: account_id)

          explicit = period.presence&.to_s
          if explicit && !Finanzas::Interactors::ObligationSchedule.valid_period?(explicit)
            raise Finanzas::CromoErrors::Invalid, "period debe tener formato YYYY-MM"
          end

          self.class.assign(account_id: account_id, transaction_id: transaction_id, obligation_id: obligation_id,
                            period: explicit, before: before, query_repo: @query_repo, update: @update)
          outcome(transaction_id, account_id, before)
        rescue Finanzas::Errors::InvalidTransaction => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        def unapply(account_id:, transaction_id:)
          before = @audit_repo.snapshot("Transaction", transaction_id, account_id: account_id)
          raise Finanzas::CromoErrors::NotFound, "movimiento no encontrado" unless before

          if before["recurring_obligation_id"].present? || before["obligation_period"].present?
            @update.call(id: transaction_id, account_id: account_id, recurring_obligation_id: nil, obligation_period: nil)
          end
          outcome(transaction_id, account_id, before)
        rescue Finanzas::Errors::InvalidTransaction => e
          raise Finanzas::CromoErrors::Invalid, e.message
        end

        # Liga la transacción y fija su período (también lo usa reclasificar_transaccion). Sin cambios, no escribe.
        def self.assign(account_id:, transaction_id:, obligation_id:, period:, before:, query_repo:, update:)
          same = before["recurring_obligation_id"].to_s == obligation_id.to_s
          return if same && before["obligation_period"].present? && period.blank?

          period ||= suggest(account_id, transaction_id, obligation_id, before, query_repo)
          return if same && before["obligation_period"].to_s == period.to_s

          update.call(id: transaction_id, account_id: account_id, recurring_obligation_id: obligation_id.to_i,
                      obligation_period: period)
        end

        def self.suggest(account_id, transaction_id, obligation_id, before, query_repo)
          obligation = query_repo.obligation(obligation_id, account_id: account_id)
          payments = query_repo.obligation_payments(account_id: account_id, obligation_ids: [ obligation.id ])
          schedule = Finanzas::Interactors::ObligationSchedule.new(payments: payments)
          schedule.suggest_period(obligation, query_repo.date_of(before), except_id: transaction_id.to_i)
        end

        private

        def outcome(transaction_id, account_id, before)
          { record_type: "Transaction", record_id: transaction_id, before: before,
            after: @audit_repo.snapshot("Transaction", transaction_id, account_id: account_id) }
        end
      end
    end
  end
end
