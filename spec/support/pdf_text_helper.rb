# Reads back the text a PDF draws, one string for each run of text, so a spec
# can check what a document says.
module PdfTextHelper
  class Collector < HexaPDF::Content::Processor
    attr_reader :runs

    def initialize
      super
      @runs = []
    end

    def show_text(str)
      @runs << decode_text(str)
    end
    alias_method :show_text_with_positioning, :show_text
  end

  def pdf_text_runs(data)
    collector = Collector.new
    pdf_document(data).pages.each { |page| page.process_contents(collector) }
    collector.runs
  end

  def pdf_document(data)
    HexaPDF::Document.new(io: StringIO.new(data))
  end
end

RSpec.configure do |config|
  config.include PdfTextHelper, type: :service
  config.include PdfTextHelper, type: :request
end
