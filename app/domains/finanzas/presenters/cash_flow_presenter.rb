module Finanzas
  module Presenters
    # ASC-8: GET /api/v1/cash_flow. Un solo recurso JSON:API con id fijo.
    class CashFlowPresenter
      def self.single(result)
        { data: { id: "cash_flow", type: "cash_flow", attributes: result } }
      end
    end
  end
end
