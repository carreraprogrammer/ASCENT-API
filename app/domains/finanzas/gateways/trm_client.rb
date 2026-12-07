require "net/http"

module Finanzas
  module Gateways
    # ASC-6: TRM oficial (Banco de la República) publicada en datos abiertos de Colombia,
    # dataset 32sa-8pi3. Cada fila trae valor y vigencia (vigenciadesde..vigenciahasta).
    class TrmClient
      URL = "https://www.datos.gov.co/resource/32sa-8pi3.json".freeze

      # Fila vigente más reciente con vigenciadesde <= date, o nil si la fuente no responde.
      # @return [Hash, nil] { rate: BigDecimal, valid_from: Date, valid_to: Date }
      def latest_on_or_before(date)
        uri = URI(URL)
        uri.query = URI.encode_www_form(
          "$where" => "vigenciadesde <= '#{date.to_date.iso8601}T00:00:00.000'",
          "$order" => "vigenciadesde DESC",
          "$limit" => 1
        )
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 10) do |http|
          http.request(Net::HTTP::Get.new(uri))
        end
        return nil unless response.is_a?(Net::HTTPSuccess)

        row = JSON.parse(response.body).first
        return nil unless row

        {
          rate: BigDecimal(row.fetch("valor").to_s),
          valid_from: Date.parse(row.fetch("vigenciadesde")),
          valid_to: Date.parse(row.fetch("vigenciahasta"))
        }
      rescue StandardError => e
        Rails.logger.warn("[TrmClient] TRM no disponible date=#{date} error=#{e.class}")
        nil
      end
    end
  end
end
