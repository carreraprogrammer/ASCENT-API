module Finanzas
  module Repositories
    # ASC-10: ingresos extraordinarios esperados (la prima de diciembre).
    class ExpectedIncomeRepository
      def for_account(account_id:)
        ::ExpectedIncome.where(account_id: account_id).order(:date, :id).map { |r| to_h(r) }
      end

      def pending_for(account_id:)
        ::ExpectedIncome.pending.where(account_id: account_id).order(:date, :id).map { |r| to_h(r) }
      end

      def claimed_transaction_ids(account_id:)
        ::ExpectedIncome.where(account_id: account_id).where.not(fulfilled_transaction_id: nil).pluck(:fulfilled_transaction_id)
      end

      def create(attrs)
        to_h(::ExpectedIncome.create!(attrs))
      rescue ActiveRecord::RecordInvalid => e
        raise Finanzas::Errors::InvalidTransaction, e.message
      end

      def fulfill!(id, transaction_id:)
        record = ::ExpectedIncome.find(id)
        record.update!(status: "fulfilled", fulfilled_transaction_id: transaction_id)
        to_h(record)
      end

      def destroy(id, account_id:)
        record = ::ExpectedIncome.find_by(id: id, account_id: account_id)
        raise ActiveRecord::RecordNotFound, "ExpectedIncome #{id} not found" unless record

        record.destroy!
      end

      private

      def to_h(record)
        {
          id: record.id,
          name: record.name,
          date: record.date,
          amount: record.currency == FinancialAccount::MAIN_CURRENCY ? record.amount.to_i : record.amount.to_f,
          currency: record.currency,
          status: record.status,
          fulfilled_transaction_id: record.fulfilled_transaction_id
        }
      end
    end
  end
end
