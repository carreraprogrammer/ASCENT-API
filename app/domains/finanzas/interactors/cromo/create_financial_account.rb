module Finanzas
  module Interactors
    module Cromo
      # ASC-7 (crear_cuenta, sobre ASC-6): crea una cuenta de dinero (COP o USD, activo o pasivo) con
      # ManageFinancialAccounts. Si ya hay una cuenta con ese nombre (sin distinguir mayúsculas), no crea otra.
      class CreateFinancialAccount
        FIELDS = %i[name currency kind institution].freeze

        def initialize(audit_repo: Finanzas::Repositories::AuditEventRepository.new,
                       query_repo: Finanzas::Repositories::CromoQueryRepository.new,
                       manage: Finanzas::Interactors::ManageFinancialAccounts.new)
          @audit_repo, @query_repo, @manage = audit_repo, query_repo, manage
        end

        def call(account_id:, attrs:)
          attrs = attrs.to_h.symbolize_keys.slice(*FIELDS).compact_blank
          raise Finanzas::CromoErrors::Invalid, "la cuenta necesita un nombre" if attrs[:name].blank?

          existing = @query_repo.financial_account_id_by_name(attrs[:name], account_id: account_id)
          if existing
            same = @audit_repo.snapshot("FinancialAccount", existing, account_id: account_id)
            return { record_type: "FinancialAccount", record_id: existing, before: same, after: same }
          end

          id = @manage.create(account_id: account_id, **attrs)[:id]
          { record_type: "FinancialAccount", record_id: id, before: nil, created: true,
            after: @audit_repo.snapshot("FinancialAccount", id, account_id: account_id) }
        rescue ActiveRecord::RecordInvalid => e
          raise Finanzas::CromoErrors::Invalid, e.record.errors.full_messages.to_sentence
        end
      end
    end
  end
end
