require "rails_helper"

RSpec.describe EntityInboxChannel, type: :channel do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:other_user) { create(:user) }

  it "subscribes when user belongs to entity using a channel-private stream" do
    stub_connection current_user: user

    subscribe(entity_id: entity.id)

    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_for(entity)
  end

  it "rejects when user is not a member of the entity" do
    stub_connection current_user: other_user

    subscribe(entity_id: entity.id)

    expect(subscription).to be_rejected
  end

  it "rejects when entity_id is missing or unknown" do
    stub_connection current_user: user

    subscribe
    expect(subscription).to be_rejected

    subscribe(entity_id: 999_999)
    expect(subscription).to be_rejected
  end

  it "rejects when current_user is nil" do
    stub_connection current_user: nil

    subscribe(entity_id: entity.id)
    expect(subscription).to be_rejected
  end

  it "broadcasts to EntityInboxChannel.broadcasting_for(entity) rather than a Turbo::StreamsChannel stream name" do
    channel_stream = described_class.broadcasting_for(entity)
    turbo_stream_name = Turbo::StreamsChannel.verified_stream_name(
      Turbo::StreamsChannel.signed_stream_name([ entity, :inbox ])
    )

    expect(channel_stream).not_to eq(turbo_stream_name)
    expect {
      described_class.broadcast_stream_to(entity, content: "<turbo-stream action=\"remove\" target=\"row_1\"></turbo-stream>")
    }.to have_broadcasted_to(channel_stream).with("<turbo-stream action=\"remove\" target=\"row_1\"></turbo-stream>")
  end
end
