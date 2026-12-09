require "rails_helper"

# ASC-8: POST /api/v1/transaction_reversals ("Compra Reversada" de una tarjeta). Anula la compra sin borrarla:
# pasa a status "transfer" con metadata.reversal. Idempotente por client_key.
RSpec.describe "Transaction reversals API (ASC-8)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }

  def json = JSON.parse(response.body)

  def balance_of(name)
    get "/api/v1/financial_accounts", headers: headers
    json["data"].find { |r| r["attributes"]["name"] == name }["attributes"]["balance"]
  end

  def purchase!(amount:, last4: "7248", key: "r1")
    post "/api/v1/transactions",
         params: { date: "2026-12-10", concept: "Compra sintetica " + key, amount: amount, transaction_type: "expense",
                   payment_source: "credit_card", status: "confirmed", source: "gmail",
                   metadata: { card_last4: last4, source_event_id: "gmail:" + key } },
         headers: headers
    json.dig("data", "id")
  end

  def reverse(params, hdrs = headers)
    post "/api/v1/transaction_reversals", params: params, headers: hdrs
  end

  before do
    seed_principal_month(user)
    principal_for(account)
    create_card(account, last4: "7248", name: "LifeMiles gastos", opening: 1_000_000)
  end

  it "ASC-8 reversión: reversa la compra, la deja en status transfer con metadata.reversal y baja el pasivo" do
    id = purchase!(amount: 200_000)

    reverse(card_last4: "7248", amount: 200_000, date: "2026-12-11", client_key: "gmail:rev-1")

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs).to include("status" => "reversed", "created" => true)
    expect(attrs["transaction_id"].to_s).to eq(id.to_s)
    expect(attrs["card_financial_account_id"]).to eq(FinancialAccount.find_by(name: "LifeMiles gastos").id)

    row = Transaction.find(id)
    expect(row.status).to eq("transfer")
    expect(row.metadata.dig("reversal", "client_key")).to eq("gmail:rev-1")
    expect(row.metadata.dig("reversal", "previous_status")).to eq("confirmed")
    expect(balance_of("LifeMiles gastos")).to eq(1_000_000.0)
    expect(balance_of("Principal")).to eq(2_500_000.0)
  end

  it "ASC-8 reversión: es idempotente por client_key y no reversa otra compra del mismo monto" do
    first = purchase!(amount: 200_000, key: "r2a")
    second = purchase!(amount: 200_000, key: "r2b")
    params = { card_last4: "7248", amount: 200_000, date: "2026-12-11", client_key: "gmail:rev-2" }

    reverse(params)
    expect(response).to have_http_status(:created)
    reversed_id = json.dig("data", "attributes", "transaction_id")

    expect { reverse(params) }.not_to change { Transaction.where(status: "transfer").count }

    expect(response).to have_http_status(:ok)
    expect(json.dig("data", "attributes", "created")).to be(false)
    expect(json.dig("data", "attributes", "transaction_id")).to eq(reversed_id)
    expect([ first.to_i, second.to_i ]).to include(reversed_id.to_i)
    expect(Transaction.where(id: [ first, second ], status: "confirmed").count).to eq(1)
    expect(balance_of("LifeMiles gastos")).to eq(1_200_000.0)
  end

  it "ASC-8 reversión: responde 404 purchase_not_found si no hay compra de ese monto en la tarjeta" do
    purchase!(amount: 200_000, key: "r3")

    reverse(card_last4: "7248", amount: 99_999, date: "2026-12-11", client_key: "gmail:rev-3")

    expect(response).to have_http_status(:not_found)
    expect(json.dig("errors", 0, "code")).to eq("purchase_not_found")
    expect(Transaction.where(status: "transfer").count).to eq(0)
    expect(balance_of("LifeMiles gastos")).to eq(1_200_000.0)
  end

  it "ASC-8 reversión: responde 422 unknown_card si ninguna tarjeta termina en esos dígitos" do
    reverse(card_last4: "0000", amount: 200_000, date: "2026-12-11", client_key: "gmail:rev-4")

    expect(response).to have_http_status(:unprocessable_entity)
    expect(json.dig("errors", 0, "code")).to eq("unknown_card")
  end

  describe "scopes de un agente delegado" do
    let(:service_token) { "test-service-token" }
    let(:service_account) do
      ServiceAccount.create!(name: "Ascent agents", slug: "ascent-agents").tap { |sa| sa.store_raw_token!(service_token) }
    end
    let(:agent_type) { AgentType.create!(name: "Finance Coach", slug: "finance_coach") }

    def agent_headers
      { "Authorization" => "Bearer " + service_token, "X-Account-Id" => account.id.to_s, "X-Agent-Type" => "finance_coach" }
    end

    def delegate(scopes)
      Delegation.create!(user: user, account: account, service_account: service_account, agent_type: agent_type,
                         scopes: scopes, granted_at: Time.current)
    end

    it "ASC-8 reversión: un token que solo puede crear (transactions:create) recibe 403 y no anula el gasto" do
      id = purchase!(amount: 200_000, key: "r5")
      delegate(%w[transactions:create])

      reverse({ card_last4: "7248", amount: 200_000, date: "2026-12-11", client_key: "gmail:rev-5" }, agent_headers)

      expect(response).to have_http_status(:forbidden)
      expect(json.dig("errors", 0, "code")).to eq("forbidden")
      expect(Transaction.find(id).status).to eq("confirmed")
    end

    it "ASC-8 reversión: con el scope de actualización (transactions:update) la reversa se aplica" do
      id = purchase!(amount: 200_000, key: "r6")
      delegate(%w[transactions:update])

      reverse({ card_last4: "7248", amount: 200_000, date: "2026-12-11", client_key: "gmail:rev-6" }, agent_headers)

      expect(response).to have_http_status(:created)
      expect(Transaction.find(id).status).to eq("transfer")
    end
  end
end
