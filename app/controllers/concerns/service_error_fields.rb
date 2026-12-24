# Puts a service's failure message on the form field it is about, so the form
# can mark that field and print the message under it.
module ServiceErrorFields
  extend ActiveSupport::Concern

  private

  # Adds the message to the field whose prefix the message starts with. A
  # message that matches no prefix goes on the fallback, which is the form as
  # a whole unless the caller names a field.
  def add_service_error(record, message, prefixes, fallback: :base)
    field = prefixes.find { |prefix, _field| message.to_s.start_with?(prefix) }&.last
    record.errors.add(field || fallback, message.to_s)
  end
end
