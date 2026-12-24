require "rails_helper"

RSpec.describe ImportedTransactions::Parsers::Ofx do
  let(:parser) { described_class.new }

  it "parses OFX 1.x SGML statements into inflows and outflows" do
    sgml = <<~OFX
      OFXHEADER:100
      DATA:OFXSGML
      <OFX>
      <BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST>
      <STMTTRN>
      <TRNTYPE>DEBIT
      <DTPOSTED>20260405120000[0:GMT]
      <TRNAMT>-312.45
      <FITID>OFX-OUT-1
      <NAME>ACME PLUMBING
      <MEMO>EMERGENCY PIPE REPAIR
      <STMTTRN>
      <TRNTYPE>DEP
      <DTPOSTED>20260401
      <TRNAMT>2200.00
      <FITID>OFX-IN-1
      <NAME>ARTHUR DENT
      <MEMO>APRIL RENT
      </BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1>
      </OFX>
    OFX

    results = parser.parse(sgml)
    expect(results.size).to eq(2)
    expect(results).to all(be_success)

    r1 = results[0].value!
    expect(r1.document_type).to eq("ofx_statement")
    expect(r1.direction).to eq("outflow")
    expect(r1.amount_cents).to eq(31_245)
    expect(r1.occurred_on).to eq(Date.new(2026, 4, 5))
    expect(r1.external_reference).to eq("OFX-OUT-1")
    expect(r1.vendor_name).to eq("ACME PLUMBING")
    expect(r1.description).to eq("ACME PLUMBING — EMERGENCY PIPE REPAIR")

    r2 = results[1].value!
    expect(r2.direction).to eq("inflow")
    expect(r2.amount_cents).to eq(220_000)
    expect(r2.payer_name).to eq("ARTHUR DENT")
    expect(r2.external_reference).to eq("OFX-IN-1")
  end

  it "parses OFX 2.x XML format with closing tags" do
    xml = <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <OFX>
        <STMTTRN>
          <TRNTYPE>POS</TRNTYPE>
          <DTPOSTED>20260408</DTPOSTED>
          <TRNAMT>-89.99</TRNAMT>
          <FITID>XML-1</FITID>
          <NAME>LOWES #009</NAME>
        </STMTTRN>
      </OFX>
    XML

    results = parser.parse(xml)
    expect(results.size).to eq(1)
    r = results.first.value!
    expect(r.direction).to eq("outflow")
    expect(r.payment_method).to eq("credit_card")
    expect(r.amount_cents).to eq(8_999)
    expect(r.external_reference).to eq("XML-1")
  end

  it "maps CHECK/CASH TRNTYPE, skips invalid/zero amounts, and handles parser exceptions" do
    sgml = <<~OFX
      <STMTTRN><TRNTYPE>CHECK<DTPOSTED>20260432<TRNAMT>-120.00<NAME>CHECK 100
      <STMTTRN><TRNTYPE>ATM<DTPOSTED>20260410<TRNAMT>50.00<NAME>ATM
      <STMTTRN><TRNTYPE>OTHER<TRNAMT>0.00<NAME>ZERO
      <STMTTRN><TRNTYPE>OTHER<TRNAMT>not-num<NAME>BAD
    OFX

    results = parser.parse(sgml)
    expect(results.size).to eq(2)
    expect(results[0].value!.payment_method).to eq("check")
    expect(results[0].value!.occurred_on).to be_nil
    expect(results[1].value!.payment_method).to eq("cash")

    expect(parser.parse("<OFX></OFX>")).to eq([])
    expect(parser.parse("<STMTTRN><DTPOSTED>20260410<NAME>NOAMT")).to eq([])

    allow(parser).to receive(:extract_tag).and_raise(StandardError, "Bad OFX")
    err_res = parser.parse("<STMTTRN><TRNAMT>-10.00")
    expect(err_res.first).to be_failure
    expect(err_res.first.failure.error_message).to eq("Bad OFX")
  end


  it "keeps a transaction whose posted date can't be read, with no date" do
    dates = %w[20260230 April].map do |posted|
      results = parser.parse("OFXHEADER:100\n<OFX><STMTTRN><TRNTYPE>DEBIT<DTPOSTED>#{posted}<TRNAMT>-40.00<FITID>#{posted}<NAME>CITY WATER</STMTTRN></OFX>")
      expect(results.size).to eq(1)
      results.first.value!.occurred_on
    end

    expect(dates).to eq([ nil, nil ])
  end
end
