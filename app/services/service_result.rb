require "dry/monads"
require "dry/struct"

class ServiceResult < Dry::Struct
  extend Dry::Monads[:result]

  attribute? :data, ServiceResultTypes::Any.optional
  attribute? :error, ServiceResultTypes::String.optional
  attribute? :code, ServiceResultTypes::Symbol.optional
  attribute? :field, ServiceResultTypes::Symbol.optional

  def self.success(data = nil)
    Success(new(data: data, error: nil, code: nil))
  end

  # `field` names the form field the error is about, such as :payer_party_id. It
  # stays nil when the error is about the whole form, or the service doesn't say.
  def self.failure(error:, code:, data: nil, field: nil)
    Failure(new(data: data, error: error.to_s, code: code, field: field))
  end
end
