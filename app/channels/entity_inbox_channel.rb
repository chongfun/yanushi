class EntityInboxChannel < ActionCable::Channel::Base
  extend Turbo::Streams::Broadcasts, Turbo::Streams::StreamName
  include Turbo::Streams::StreamName::ClassMethods

  def self.inbox_stream_name(entity)
    stream_name_from([ entity, :inbox ])
  end

  def subscribed
    user = current_user
    entity = user&.entities&.find_by(id: params[:entity_id])
    stream_name = verified_stream_name_from_params

    if entity && stream_name.present? && stream_name == self.class.inbox_stream_name(entity)
      stream_from stream_name
    else
      reject
    end
  end
end
