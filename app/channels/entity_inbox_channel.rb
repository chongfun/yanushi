class EntityInboxChannel < ActionCable::Channel::Base
  extend Turbo::Streams::Broadcasts

  def self.broadcast_stream_to(entity, content:)
    broadcast_to(entity, content)
  end

  def subscribed
    user = current_user
    entity = user&.entities&.find_by(id: params[:entity_id])

    if entity
      stream_for entity
    else
      reject
    end
  end
end
