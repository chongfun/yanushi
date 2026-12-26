# Reads the summary on a statement page as labels and amounts, in page order.
module StatementSummaryHelper
  def statement_summary(html = response.body)
    Nokogiri::HTML(html).css("section[aria-labelledby='statement-summary-heading'] dl > div").to_h do |line|
      [ line.at_css("dt").text.strip, line.at_css("dd").text.strip ]
    end
  end
end

RSpec.configure do |config|
  config.include StatementSummaryHelper, type: :request
end
