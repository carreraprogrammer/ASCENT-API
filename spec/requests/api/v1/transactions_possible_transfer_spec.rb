require "rails_helper"

# ASC-13: un ingreso que parece un traslado entre cuentas propias llega marcado en metadata.possible_transfer.
# La API garantiza que un ingreso marcado nace pendiente, que no se confirma sin reconocer la marca y que la ruta
# recomendada (convertir_en_traslado) lo saca de los ingresos del mes. Datos y nombres ficticios.
RSpec.describe "Possible transfer income over HTTP (ASC-13)" do
  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let(:headers) { auth_headers_for(user) }
  let(:service_token) { "test-service-token" }
  let!(:service_account) do
    ServiceAccount.create!(name: "Ascent agents", slug: "ascent-agents").tap { |sa| sa.store_raw_token!(service_token) }
  end
  let!(:agent_type) { AgentType.create!(name: "Finance Coach", slug: "finance_coach") }
  let!(:delegation) do
    Delegation.create!(user: user, account: account, service_account: service_account, agent_type: agent_type,
                       scopes: %w[transactions:read transactions:create transactions:update summary:read],
                       granted_at: Time.current)
  end

  def json = JSON.parse(response.body)

  def cromo_headers
    { "Authorization" => "Bearer #{service_token}", "X-Account-Id" => account.id.to_s,
      "X-Agent-Type" => "finance_coach", "X-Cromo-Actor" => "u_owner", "X-Cromo-Client" => "claude-chat" }
  end

  let(:mark) do
    { reason: "x", signals: [ "gateway_sender", "near_outflow" ], counterpart_transaction_id: nil,
      suggested_account: nil }
  end

  def post_income(possible_transfer: mark, status: "confirmed", extra: {})
    metadata = { source_event_id: "gmail:msg-ft-#{SecureRandom.hex(3)}" }
    metadata[:possible_transfer] = possible_transfer unless possible_transfer.nil?
    post "/api/v1/transactions",
         params: { date: "2026-12-10", concept: "Incoming from Intermediario Ficticio", amount: 1_000_000,
                   currency: "COP", transaction_type: "income", status: status, source: "gmail",
                   metadata: metadata }.merge(extra),
         headers: headers, as: :json
  end

  before { stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 10), valid_to: Date.new(2026, 12, 10)) }

  describe "creating a marked income" do
    it "ASC-13 CA1: a confirmed COP income with possible_transfer.reason 'x' answers 201, status pending and review_reason possible_transfer" do
      post_income

      expect(response).to have_http_status(:created)
      attrs = json.dig("data", "attributes")
      expect(attrs["status"]).to eq("pending")
      expect(attrs.dig("metadata", "review_reason")).to eq("possible_transfer")
      expect(attrs.dig("metadata", "possible_transfer", "reason")).to eq("x")
      expect(attrs.dig("metadata", "possible_transfer", "signals")).to eq(%w[gateway_sender near_outflow])
    end

    it "ASC-13 CA1: the marked income does not count in the month's confirmed income" do
      post_income

      get "/api/v1/transactions/balance", params: { month: 12, year: 2026 }, headers: headers
      expect(json["data"]).to include("income_confirmed" => 0)
    end

    it "ASC-13 CA2: the same POST with an empty reason answers 422 invalid_possible_transfer and creates nothing" do
      post_income(possible_transfer: mark.merge(reason: ""))

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json["errors"].first["code"]).to eq("invalid_possible_transfer")
      expect(Transaction.where(account_id: account.id, transaction_type: "income").count).to eq(0)
    end

    it "ASC-13 CA2: a mark without reason key answers 422 invalid_possible_transfer" do
      post_income(possible_transfer: mark.except(:reason))

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json["errors"].first["code"]).to eq("invalid_possible_transfer")
    end

    it "ASC-13 CA3: a COP income without financial_account_id is stored in the default account" do
      post_income

      expect(response).to have_http_status(:created)
      default_id = FinancialAccount.find_by(account_id: account.id, is_default: true).id
      expect(json.dig("data", "attributes", "financial_account_id")).to eq(default_id)
    end
  end

  describe "confirming a marked income" do
    let!(:marked) do
      post_income
      Transaction.find(json.dig("data", "id"))
    end

    it "ASC-13 CA4: PATCH to confirmed without acknowledge answers 422 possible_transfer_unresolved and stays pending" do
      patch "/api/v1/transactions/#{marked.id}", params: { status: "confirmed" }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json["errors"].first["code"]).to eq("possible_transfer_unresolved")
      expect(marked.reload.status).to eq("pending")
    end

    it "ASC-13 CA4: PATCH to confirmed with acknowledge_possible_transfer true confirms and stores possible_transfer_acknowledged_at" do
      patch "/api/v1/transactions/#{marked.id}",
            params: { status: "confirmed", acknowledge_possible_transfer: true }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(marked.reload.status).to eq("confirmed")
      expect(marked.metadata["possible_transfer_acknowledged_at"]).to be_present
    end

    it "ASC-13 CA4: the cromo confirm tool without acknowledge answers 422 possible_transfer_unresolved and stays pending" do
      post "/api/v1/cromo/transactions/#{marked.id}/confirm", headers: cromo_headers, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json["errors"].first["code"]).to eq("possible_transfer_unresolved")
      expect(marked.reload.status).to eq("pending")
    end

    it "ASC-13 CA4: the cromo confirm tool with acknowledge_possible_transfer true confirms" do
      post "/api/v1/cromo/transactions/#{marked.id}/confirm",
           params: { cromo: { acknowledge_possible_transfer: true } }, headers: cromo_headers, as: :json

      expect(response).to have_http_status(:ok).or have_http_status(:created)
      expect(marked.reload.status).to eq("confirmed")
      expect(marked.metadata["possible_transfer_acknowledged_at"]).to be_present
    end
  end

  describe "convertir_en_traslado with a marked income" do
    let!(:destination) { FinancialAccount.create!(account: account, name: "Cuenta Destino", currency: "COP", kind: "asset") }
    let!(:outflow) do
      create(:transaction, user: user, account: account, date: "2026-12-10", year: 2026, month: 12,
                           concept: "Outgoing to Intermediario Ficticio", amount: 1_000_000, transaction_type: "expense")
    end
    let!(:salary) do
      create(:transaction, user: user, account: account, date: "2026-12-01", year: 2026, month: 12,
                           concept: "Nomina ficticia", amount: 5_000_000, transaction_type: "income")
    end

    it "ASC-13 CA5: the marked income and the outflow both become transfer and neither counts in the month's income" do
      post_income(possible_transfer: mark.merge(counterpart_transaction_id: outflow.id))
      incoming = Transaction.find(json.dig("data", "id"))
      expect(incoming.status).to eq("pending")

      post "/api/v1/cromo/transactions/convert_to_transfer",
           params: { cromo: { transaction_ids: [ outflow.id, incoming.id ], to_account_id: destination.id } },
           headers: cromo_headers, as: :json

      expect(response).to have_http_status(:created)
      expect(incoming.reload.status).to eq("transfer")
      expect(outflow.reload.status).to eq("transfer")

      get "/api/v1/transactions/balance", params: { month: 12, year: 2026 }, headers: headers
      expect(json["data"]).to include("income_confirmed" => 5_000_000, "expense_confirmed" => 0)
    end
  end

  describe "income without the mark" do
    it "ASC-13 CA6: a confirmed COP income without possible_transfer stays confirmed, with no review_reason" do
      post_income(possible_transfer: nil)

      expect(response).to have_http_status(:created)
      attrs = json.dig("data", "attributes")
      expect(attrs["status"]).to eq("confirmed")
      expect(attrs["metadata"]).not_to have_key("review_reason")
      expect(attrs["metadata"]).not_to have_key("possible_transfer")
    end

    it "ASC-13 CA6: a COP income without the mark and without financial_account_id keeps financial_account_id null" do
      post_income(possible_transfer: nil)

      expect(response).to have_http_status(:created)
      expect(json.dig("data", "attributes", "financial_account_id")).to be_nil
      expect(Transaction.find(json.dig("data", "id")).financial_account_id).to be_nil
    end

    it "ASC-13 CA6: a pending income without the mark confirms with PATCH and no acknowledge" do
      post_income(possible_transfer: nil, status: "pending")
      id = json.dig("data", "id")

      patch "/api/v1/transactions/#{id}", params: { status: "confirmed" }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(Transaction.find(id).status).to eq("confirmed")
    end

    it "ASC-13 CA6: the cromo confirm tool confirms an unmarked pending income without acknowledge" do
      post_income(possible_transfer: nil, status: "pending")
      id = json.dig("data", "id")

      post "/api/v1/cromo/transactions/#{id}/confirm", headers: cromo_headers, as: :json

      expect(response).to have_http_status(:ok).or have_http_status(:created)
      expect(Transaction.find(id).status).to eq("confirmed")
    end
  end
end
