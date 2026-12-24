require "rails_helper"

RSpec.describe ImportedTransactions::Parsers::Csv do
  let(:parser) { described_class.new }

  it "parses Chase checking CSV with signed amounts into inflows and outflows" do
    csv = <<~CSV
      Details,Posting Date,Description,Amount,Type,Balance,Check or Slip #
      DEBIT,04/05/2026,HOME DEPOT #1234,-245.67,DEBIT_CARD,2604.33,
      CREDIT,04/02/2026,Zelle Payment From Arthur Dent Pnc999,2200.00,ACH_CREDIT,2850.00,Pnc999
      DSLIP,04/01/2026,ZERO ROW,0.00,OTHER,650.00,
    CSV

    results = parser.parse(csv)
    expect(results.size).to eq(2)
    expect(results).to all(be_success)

    outflow = results.first.value!
    expect(outflow.direction).to eq("outflow")
    expect(outflow.amount_cents).to eq(24_567)
    expect(outflow.occurred_on).to eq(Date.new(2026, 4, 5))
    expect(outflow.vendor_name).to include("HOME DEPOT")

    inflow = results.second.value!
    expect(inflow.direction).to eq("inflow")
    expect(inflow.amount_cents).to eq(220_000)
    expect(inflow.payer_name).to eq("Arthur Dent")
    expect(inflow.description).to include("Zelle Payment From Arthur Dent Pnc999")
    expect(inflow.payment_method).to eq("zelle")
    expect(inflow.external_reference).to eq("Pnc999")
  end

  it "pulls the sender's name out of Zelle and P2P bank descriptions" do
    csv = <<~CSV
      Details,Posting Date,Description,Amount,Type,Balance,Check or Slip #
      CREDIT,04/03/2026,Zelle Payment From Ford Prefect Pncaa0Yqh12Q,900.00,QUICKPAY_CREDIT,3750.00,
      CREDIT,04/04/2026,Oak Vly Com Bnk  P2P        Zaphod Beeblebrox     Web ID: 1770262278,1000.00,ACH_CREDIT,4750.00,
      CREDIT,04/05/2026,Trillian McMillan,500.00,ACH_CREDIT,5250.00,
    CSV

    payers = parser.parse(csv).map { |r| r.value!.payer_name }
    expect(payers).to eq([ "Ford Prefect", "Zaphod Beeblebrox", "Trillian McMillan" ])
  end

  it "keeps check numbers as description text instead of a transaction reference" do
    csv = <<~CSV
      Details,Posting Date,Description,Amount,Type,Balance,Check or Slip #
      CREDIT,04/03/2026,Deposit Arthur Dent,1200.00,CHECK_DEPOSIT,3750.00,1001
      CREDIT,04/09/2026,Deposit Ford Prefect,1300.00,CHECK_DEPOSIT,5050.00,1001
    CSV

    results = parser.parse(csv).map(&:value!)
    expect(results.map(&:external_reference)).to eq([ nil, nil ])
    expect(results.map(&:description)).to all(include("Check 1001"))
  end

  it "parses separate Debit and Credit columns and parenthesized negative amounts" do
    csv = <<~CSV
      Date,Payee,Memo,Debit,Credit,Reference,Type
      2026-04-10,PG&E Utility,Electric bill,$185.40,,REF-101,ACH
      2026-04-12,Trillian McMillan,April Rent,,"$2,400.00",REF-102,P2P
    CSV

    # Test Debit/Credit CSV first
    results = parser.parse(csv)
    expect(results.size).to eq(2)

    expect(results[0].value!.direction).to eq("outflow")
    expect(results[0].value!.amount_cents).to eq(18_540)
    expect(results[0].value!.occurred_on).to eq(Date.new(2026, 4, 10))
    expect(results[0].value!.description).to eq("PGE Utility — Electric bill")

    expect(results[1].value!.direction).to eq("inflow")
    expect(results[1].value!.amount_cents).to eq(240_000)
    expect(results[1].value!.payment_method).to eq("p2p")

    paren_csv = <<~CSV
      Transaction Date,Description,Amount,Type
      04/14/2026,Check Withdrawal,"($500.00)",CHECK_PAID
    CSV
    paren_res = parser.parse(paren_csv)
    expect(paren_res.size).to eq(1)
    expect(paren_res.first.value!.direction).to eq("outflow")
    expect(paren_res.first.value!.amount_cents).to eq(50_000)
    expect(paren_res.first.value!.payment_method).to eq("check")
  end

  it "returns a failure IngestionResult for malformed CSV" do
    results = parser.parse("Date,Description,Amount\n2026-04-01,\"Unclosed quote,-50.00\n")
    expect(results.size).to eq(1)
    expect(results.first).to be_failure
    expect(results.first.failure.error_message).to include("Malformed CSV")
  end

  it "handles empty CSV, invalid UTF-8, missing amount/date, and payment method keywords" do
    expect(parser.parse("")).to eq([])
    expect(parser.parse("\xFF\xFEbad".b)).to satisfy { |res| res.first.failure? }

    csv = <<~CSV
      Date,Description,Amount,Type
      not-a-date,Venmo Transfer,100.00,Venmo
      04/15/2026,ATM Cash,40.00,ATM
      04/16/2026,Card Purchase,-25.00,SALE CARD
      04/17/2026,Wire Transfer,-75.00,WIRE
      04/18/2026,Bad Amount,abc,OTHER
      ,Missing Date Only,,OTHER
    CSV

    results = parser.parse(csv)
    expect(results.size).to eq(4)

    dc_missing = <<~CSV
      Date,Description,Debit,Credit
      ,No Amounts,,
      04/19/2026,Blank Debit NonNumeric,xyz,
    CSV
    expect(parser.parse(dc_missing)).to eq([])
    expect(results[0].value!.occurred_on).to be_nil
    expect(results[0].value!.payment_method).to eq("venmo")
    expect(results[1].value!.payment_method).to eq("cash")
    expect(results[2].value!.payment_method).to eq("credit_card")
    expect(results[3].value!.payment_method).to eq("bank_transfer")
  end


  it "finds nothing when the header row is blank" do
    expect(parser.parse(",,\n2026-04-01,Cafe,-5.00\n")).to eq([])
  end

  it "ignores a column that has no header" do
    results = parser.parse("Date,,Description,Amount\n2026-04-01,ignored,Cafe,-5.00\n")

    expect(results.map { |r| r.value!.description }).to eq([ "Cafe" ])
  end

  it "skips a row whose debit and credit are both zero" do
    csv = <<~CSV
      Date,Payee,Debit,Credit
      2026-04-10,Interest,,0.00
      2026-04-11,Trillian McMillan,0.00,500.00
    CSV

    results = parser.parse(csv).map(&:value!)
    expect(results.map { |r| [ r.direction, r.amount_cents ] }).to eq([ [ "inflow", 50_000 ] ])
  end

  it "keeps a row whose date is missing or impossible, with no date" do
    csv = <<~CSV
      Date,Description,Amount
      ,Cafe,-5.00
      02/30/2026,Bakery,-6.00
    CSV

    results = parser.parse(csv).map(&:value!)
    expect(results.map { |r| [ r.amount_cents, r.occurred_on ] }).to eq([ [ 500, nil ], [ 600, nil ] ])
  end

  it "keeps the whole Zelle sender name when the description has no confirmation number" do
    csv = <<~CSV
      Date,Description,Amount
      2026-04-02,Zelle Payment From Arthur Dent,2200.00
    CSV

    expect(parser.parse(csv).first.value!).to have_attributes(payer_name: "Arthur Dent", external_reference: nil)
  end
end
