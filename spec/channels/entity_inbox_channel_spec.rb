require "rails_helper"

RSpec.describe EntityInboxChannel, type: :channel do
  let(:user) { create(:user) }
  let(:entity) { user.default_entity }
  let(:other_user) { create(:user) }
  let(:other_entity) { other_user.default_entity }

  it "subscribes when user belongs to entity and signed stream name matches" do
    stub_connection current_user: user
    signed = Turbo::StreamsChannel.signed_stream_name([ entity, :inbox ])

    subscribe(entity_id: entity.id, signed_stream_name: signed)

    expect(subscription).to be_confirmed
    expect(subscription).to have_stream_from(described_class.inbox_stream_name(entity))
  end

  it "rejects when user is not a member even with a valid signed stream name" do
    stub_connection current_user: other_user
    signed = Turbo::StreamsChannel.signed_stream_name([ entity, :inbox ])

    subscribe(entity_id: entity.id, signed_stream_name: signed)

    expect(subscription).to be_rejected
  end

  it "rejects when signed stream name is for a different entity than entity_id param" do
    other_member_entity = create(:entity, name: "Second Co")
    create(:membership, user: user, entity: other_member_entity, role: "owner")
    stub_connection current_user: user
    signed = Turbo::StreamsChannel.signed_stream_name([ other_member_entity, :inbox ])

    subscribe(entity_id: entity.id, signed_stream_name: signed)

    expect(subscription).to be_rejected
  end

  it "rejects when signed stream name is tampered or missing" do
    stub_connection current_user: user

    subscribe(entity_id: entity.id, signed_stream_name: "tampered")
    expect(subscription).to be_rejected

    subscribe(entity_id: entity.id)
    expect(subscription).to be_rejected
  end
end
