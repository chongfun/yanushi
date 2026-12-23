require "rails_helper"

RSpec.describe ImportedTransactions::ConsistentRead do
  let(:entity) { create(:entity) }
  let(:reader) do
    Class.new do
      include ImportedTransactions::ConsistentRead

      def call(entity, &block) = read_consistently(entity, &block)
    end.new
  end

  it "runs the block once when the inbox does not change" do
    revisions = []
    result = reader.call(entity) { |revision| revisions << revision; :snapshot }

    expect(result).to eq(:snapshot)
    expect(revisions).to eq([ entity.reload.inbox_revision ])
  end

  it "discards a read that the inbox changed underneath" do
    start = entity.inbox_revision
    reads = 0
    result = reader.call(entity) do |revision|
      reads += 1
      Entity.find(entity.id).increment_inbox_revision! if reads == 1
      revision
    end

    expect(reads).to eq(2)
    expect(result).to eq(start + 1)
  end

  it "takes the row lock for a last read when every attempt is interrupted" do
    allow(entity).to receive(:lock!).and_call_original
    reads = 0
    result = reader.call(entity) do |revision|
      reads += 1
      Entity.find(entity.id).increment_inbox_revision! if reads <= described_class::MAX_ATTEMPTS
      revision
    end

    expect(entity).to have_received(:lock!).once
    expect(reads).to eq(described_class::MAX_ATTEMPTS + 1)
    expect(result).to eq(entity.reload.inbox_revision)
  end
end
