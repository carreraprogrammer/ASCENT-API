require "rails_helper"

RSpec.describe Finanzas::Gateways::TrmClient do
  let(:ok_response) do
    instance_double(Net::HTTPOK, body: body).tap do |resp|
      allow(resp).to receive(:is_a?).and_return(false)
      allow(resp).to receive(:is_a?).with(Net::HTTPSuccess).and_return(true)
    end
  end
  let(:body) do
    '[{"valor":"3523.12","unidad":"COP","vigenciadesde":"2026-12-05T00:00:00.000","vigenciahasta":"2026-12-07T00:00:00.000"}]'
  end

  it "lee la TRM vigente de datos.gov.co sin salir a la red en el spec" do
    captured = nil
    allow(Net::HTTP).to receive(:start) { |host, *_args, **_kw, &_blk| captured = host; ok_response }

    row = described_class.new.latest_on_or_before(Date.new(2026, 12, 7))

    expect(captured).to eq("www.datos.gov.co")
    expect(row[:rate]).to eq(BigDecimal("3523.12"))
    expect(row[:valid_from]).to eq(Date.new(2026, 12, 5))
    expect(row[:valid_to]).to eq(Date.new(2026, 12, 7))
  end

  it "devuelve nil si la red falla" do
    allow(Net::HTTP).to receive(:start).and_raise(SocketError, "sin red")
    expect(described_class.new.latest_on_or_before(Date.new(2026, 12, 7))).to be_nil
  end
end
