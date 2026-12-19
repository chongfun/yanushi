class Current < ActiveSupport::CurrentAttributes
  attribute :session, :entity, :membership
  delegate :user, to: :session, allow_nil: true
end
