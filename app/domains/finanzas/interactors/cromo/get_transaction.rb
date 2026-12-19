module Finanzas
  module Interactors
    module Cromo
      # ASC-14: lee un movimiento de la cuenta (clasificación y razonamiento guardado) para que el agente explique por
      # qué se clasificó así. 404 si no existe o es de otra cuenta.
      class GetTransaction
        def initialize(query_repo: Finanzas::Repositories::CromoQueryRepository.new)
          @query_repo = query_repo
        end

        def call(account_id:, id:)
          @query_repo.transaction_for_reading(id, account_id: account_id) ||
            raise(Finanzas::CromoErrors::NotFound, "movimiento no encontrado")
        end
      end
    end
  end
end
