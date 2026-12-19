# ASC-14: contexto compartido de las pruebas de las herramientas nuevas del cromo (pagos a obligaciones, pagos a
# deudas, fuentes de ingreso). Mismo esquema que spec/requests/api/v1/cromo_spec.rb: service account del agente,
# delegación con scopes, cabeceras del cromo y respuestas en JSON.
RSpec.shared_context "cromo asc14" do
  include ActiveSupport::Testing::TimeHelpers

  let(:user) { create(:user, :confirmed) }
  let(:account) { user.default_account }
  let(:service_token) { "test-service-token" }
  let!(:service_account) do
    ServiceAccount.create!(name: "Ascent agents", slug: "ascent-agents").tap { |sa| sa.store_raw_token!(service_token) }
  end
  let!(:agent_type) { AgentType.create!(name: "Finance Coach", slug: "finance_coach") }
  let(:scopes) do
    %w[transactions:read transactions:update transactions:create debts:read debts:update
       recurring_obligations:read recurring_obligations:update income_sources:read income_sources:update summary:read]
  end
  let!(:delegation) do
    Delegation.create!(user: user, account: account, service_account: service_account, agent_type: agent_type,
                       scopes: scopes, granted_at: Time.current)
  end

  after { travel_back }

  def headers(key: nil, account_id: account.id)
    h = { "Authorization" => "Bearer #{service_token}", "X-Account-Id" => account_id.to_s,
          "X-Agent-Type" => "finance_coach", "X-Cromo-Actor" => "u_owner", "X-Cromo-Client" => "claude-chat" }
    h["Idempotency-Key"] = key if key
    h
  end

  def json = JSON.parse(response.body)

  def cromo_post(path, params, key: nil)
    post "/api/v1/cromo/#{path}", params: { cromo: params }, headers: headers(key: key), as: :json
  end

  def payment_txn(**attrs)
    create(:transaction, { user: user, account: account, date: "2026-12-18", year: 2026, month: 12,
                           concept: "Pago", amount: 100_000 }.merge(attrs))
  end

  def foreign_user
    @foreign_user ||= create(:user, :confirmed)
  end
end
