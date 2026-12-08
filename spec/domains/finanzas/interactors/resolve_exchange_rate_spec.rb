require "rails_helper"

RSpec.describe Finanzas::Interactors::ResolveExchangeRate do
  subject(:resolver) { described_class.new }

  it "usa la TRM del día y la cachea en exchange_rates" do
    stub_trm(rate: 3476, valid_from: Date.new(2026, 12, 3), valid_to: Date.new(2026, 12, 3))

    rate = resolver.call(currency: "USD", date: Date.new(2026, 12, 3))

    expect(rate).to include(currency: "USD", rate: 3476.0, rate_date: "2026-12-03",
                            source_date: "2026-12-03", fallback: false, source: "trm")
    expect(ExchangeRate.where(currency: "USD", date: Date.new(2026, 12, 3)).count).to eq(1)
  end

  it "no vuelve a consultar la fuente si el día ya está en caché" do
    ExchangeRate.create!(currency: "USD", date: Date.new(2026, 12, 3), rate: 3400, source_date: Date.new(2026, 12, 3),
                         fallback: false, source: "trm")
    expect_any_instance_of(Finanzas::Gateways::TrmClient).not_to receive(:latest_on_or_before)

    expect(resolver.call(currency: "USD", date: Date.new(2026, 12, 3))[:rate]).to eq(3400.0)
  end

  it "si el día no tiene TRM usa la del último día hábil y lo anota" do
    # La última TRM publicada venció el viernes 4; se pide el martes 8 (aún sin publicar).
    stub_trm(rate: 3517.43, valid_from: Date.new(2026, 12, 4), valid_to: Date.new(2026, 12, 4))

    rate = resolver.call(currency: "USD", date: Date.new(2026, 12, 8))

    expect(rate[:fallback]).to be(true)
    expect(rate[:source_date]).to eq("2026-12-04")
    expect(rate[:rate_date]).to eq("2026-12-08")
    expect(rate[:rate]).to eq(3517.43)
  end

  it "si la fuente no responde usa la última TRM en caché y lo marca como fallback" do
    stub_trm_unavailable
    ExchangeRate.create!(currency: "USD", date: Date.new(2026, 12, 1), rate: 3450, source_date: Date.new(2026, 12, 1),
                         fallback: false, source: "trm")

    rate = resolver.call(currency: "USD", date: Date.new(2026, 12, 8))

    expect(rate).to include(rate: 3450.0, source_date: "2026-12-01", fallback: true)
  end

  it "falla con ExchangeRateUnavailable si no hay fuente ni caché" do
    stub_trm_unavailable
    expect { resolver.call(currency: "USD", date: Date.new(2026, 12, 8)) }
      .to raise_error(Finanzas::Errors::ExchangeRateUnavailable)
  end

  it "COP vale 1" do
    expect(resolver.call(currency: "COP", date: Date.new(2026, 12, 8))[:rate]).to eq(1.0)
  end
end
