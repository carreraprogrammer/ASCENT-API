require "rails_helper"

# ASC-12: la red de seguridad contra el mismo pago dos veces no cambia la idempotencia técnica.
RSpec.describe "Possible duplicate income over HTTP (ASC-12)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }

  def json = JSON.parse(response.body)

  before do
    stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 3), valid_to: Date.new(2026, 12, 8))
    post "/api/v1/financial_accounts", params: { name: "Cuenta USD", currency: "USD" }, headers: headers
  end

  let(:source) do
    create(:income_source, user: user, name: "Proveedor Ficticio Alfa", currency: "USD", expected_amount: 2_954_600,
                           expected_amount_native: 850, cadence: "weekly", is_variable: true,
                           expected_day_from: 1, expected_day_to: 28)
  end

  def post_income(date:, event:, status: "pending")
    post "/api/v1/transactions",
         params: { date: date, concept: "Payment received from Proveedor Ficticio Alfa", amount: 850, currency: "USD",
                   transaction_type: "income", status: status, source: "gmail", income_source_id: source.id,
                   metadata: { source_event_id: event } },
         headers: headers
  end

  it "ASC-12 CA6: a confirmed gmail income one day after an equal one answers 201 with a pending transaction pointing to the first" do
    post_income(date: "2026-12-03", event: "gmail:msg-aaa-1", status: "confirmed")
    expect(response).to have_http_status(:created)
    first_id = json.dig("data", "id")

    post_income(date: "2026-12-04", event: "gmail:msg-bbb-2", status: "confirmed")

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs["status"]).to eq("pending")
    expect(attrs.dig("metadata", "possible_duplicate_of").to_s).to eq(first_id.to_s)
  end

  it "ASC-12 CA7: a confirmed gmail income seven days after an equal one answers 201 and stays confirmed" do
    post_income(date: "2026-12-01", event: "gmail:msg-aaa-1", status: "confirmed")
    post_income(date: "2026-12-08", event: "gmail:msg-bbb-2", status: "confirmed")

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs["status"]).to eq("confirmed")
    expect(attrs["metadata"]).not_to have_key("possible_duplicate_of")
  end

  it "ASC-12 CA8: repeating the same source_event_id answers 409 and creates nothing" do
    post_income(date: "2026-12-03", event: "gmail:msg-aaa-1")
    expect(response).to have_http_status(:created)

    post_income(date: "2026-12-04", event: "gmail:msg-aaa-1")

    expect(response).to have_http_status(:conflict)
    expect(Transaction.where(transaction_type: "income").count).to eq(1)
  end

  it "ASC-12 CA6: a different source_event_id one day later answers 201 with a pending transaction pointing to the first" do
    post_income(date: "2026-12-03", event: "gmail:msg-aaa-1")
    first_id = json.dig("data", "id")

    post_income(date: "2026-12-04", event: "gmail:msg-bbb-2")

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs["status"]).to eq("pending")
    expect(attrs.dig("metadata", "possible_duplicate_of").to_s).to eq(first_id.to_s)
  end
end
