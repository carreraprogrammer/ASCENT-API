module Finanzas
  module Errors
    class CategoryNotFound < StandardError; end
    class CategoryNotDeletable < StandardError; end
    class TransactionNotFound < StandardError; end
    class InvalidTransaction < StandardError; end
    class InvalidCategory < StandardError; end
    class InvalidSubcategory < StandardError; end
    class SubcategoryNotFound < StandardError; end
    class InvalidBudgetLine < StandardError; end
    class PlanNotFound < StandardError; end
    class PlanNotConfirmed < StandardError; end
    class SinkingFundNotFound < StandardError; end
    class InsufficientSinkingFundBalance < StandardError; end
    # ASC-6: errores de monedas y cuentas. `code` viaja en la respuesta 422/502.
    class CurrencyError < InvalidTransaction
      attr_reader :code
      def initialize(msg = nil, code: "validation_error")
        @code = code
        super(msg)
      end
    end
    # ASC-13: errores de la marca metadata.possible_transfer (invalid_possible_transfer, possible_transfer_unresolved).
    class PossibleTransferError < InvalidTransaction
      attr_reader :code
      def initialize(msg = nil, code: "invalid_possible_transfer")
        @code = code
        super(msg)
      end
    end
    class ExchangeRateUnavailable < StandardError; end
    class FinancialAccountNotFound < StandardError; end
    class DuplicateTransaction < StandardError
      attr_reader :existing_id
      def initialize(msg = nil, existing_id: nil)
        @existing_id = existing_id
        super(msg)
      end
    end
  end
end
