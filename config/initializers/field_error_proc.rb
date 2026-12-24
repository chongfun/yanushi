# Rails wraps a field that failed validation in a div, which tells assistive
# tech nothing and breaks a money field's layout. The proc runs inside the
# view, so it hands the field to a helper that marks the field itself.
Rails.application.config.action_view.field_error_proc = proc do |html_tag, instance|
  mark_invalid_field(html_tag, instance.error_message.first)
end
