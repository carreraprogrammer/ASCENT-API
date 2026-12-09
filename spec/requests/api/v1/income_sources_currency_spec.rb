require "rails_helper"

# ASC-8: la UI lee expected_amount_cop y currency de cada fuente; en USD el equivalente sale de la TRM.
RSpec.describe "Income sources: equivalente en COP (ASC-8)" do
  let(:user) { create(:user, :confirmed) }
  let(:headers) { auth_headers_for(user) }

  def row_named(name) = JSON.parse(response.body)["data"].find { |s| s["name"] == name }

  before { stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 10), valid_to: Date.new(2026, 12, 10)) }

  it "ASC-8 CA4: una fuente en USD emite currency USD y expected_amount_cop igual al monto en dolares por la TRM" do
    create(:income_source, user: user, name: "Fuente USD sintetica", currency: "USD", expected_amount: 1,
                           expected_amount_native: 1700, expected_day_from: 1, expected_day_to: 28)

    get "/api/v1/income_sources", headers: headers

    row = row_named("Fuente USD sintetica")
    expect(row["currency"]).to eq("USD")
    expect(row["expected_amount_cop"]).to eq(5_909_200)
  end

  it "ASC-8 CA4: una fuente en COP emite currency COP y expected_amount_cop igual a su monto" do
    create(:income_source, user: user, name: "Fuente COP sintetica", expected_amount: 3_335_000,
                           expected_day_from: 15, expected_day_to: 20)

    get "/api/v1/income_sources", headers: headers

    row = row_named("Fuente COP sintetica")
    expect(row["currency"]).to eq("COP")
    expect(row["expected_amount_cop"]).to eq(3_335_000)
  end
end
