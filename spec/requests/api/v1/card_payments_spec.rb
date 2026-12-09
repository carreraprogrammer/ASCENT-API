require "rails_helper"

# ASC-8: POST /api/v1/account_transfers con kind=credit_card_payment.
# 201 cuando se crea algo (traslado aplicado o movimiento pendiente por revisar); 200 solo en una repetición.
RSpec.describe "Credit card payments API (ASC-8)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }
  let(:account) { user.default_account }

  def json = JSON.parse(response.body)

  def pay(amount:, key:)
    post "/api/v1/account_transfers",
         params: { kind: "credit_card_payment", from_amount: amount, date: "2026-12-25",
                   description: "Descuento Pago Tarjeta de Credito", client_key: key },
         headers: headers
  end

  before do
    seed_principal_month(user)
    principal_for(account)
    create_card(account, last4: "7248", name: "LifeMiles gastos", opening: 1_200_000)
  end

  it "ASC-8 CA2: un pago que cuadra con una tarjeta responde 201 al crearse y 200 al repetirse" do
    pay(amount: 1_200_000, key: "gmail:pago-ok")

    expect(response).to have_http_status(:created)
    expect(json.dig("data", "attributes", "status")).to eq("applied")

    expect { pay(amount: 1_200_000, key: "gmail:pago-ok") }.not_to change { AccountTransfer.count }
    expect(response).to have_http_status(:ok)
  end

  it "ASC-8 CA2: un pago ambiguo (needs_review) responde 201 cuando crea el pendiente" do
    expect { pay(amount: 123_456, key: "gmail:pago-amb") }.to change { Transaction.where(status: "pending").count }.by(1)

    expect(response).to have_http_status(:created)
    attrs = json.dig("data", "attributes")
    expect(attrs["status"]).to eq("needs_review")
    expect(attrs["kind"]).to eq("credit_card_payment")
    expect(json.dig("data", "id")).to eq(Transaction.where(status: "pending").last.id.to_s)
  end

  it "ASC-8 CA2: repetir el mismo pago ambiguo responde 200 y no crea otro pendiente" do
    pay(amount: 123_456, key: "gmail:pago-amb-2")
    expect(response).to have_http_status(:created)
    first_id = json.dig("data", "id")

    expect { pay(amount: 123_456, key: "gmail:pago-amb-2") }.not_to change { Transaction.count }

    expect(response).to have_http_status(:ok)
    expect(json.dig("data", "attributes", "status")).to eq("needs_review")
    expect(json.dig("data", "id")).to eq(first_id)
  end
end
