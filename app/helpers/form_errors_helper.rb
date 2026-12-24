module FormErrorsHelper
  include ActionView::Helpers::TagHelper
  include ActionView::Helpers::OutputSafetyHelper

  # Builds the one-line summary shown above a form that failed to save, such as
  # "Receipt couldn't be recorded. 2 fields need a fix." Errors on amount and
  # amount_cents, or on tenancy and tenancy_id, are about one field and count
  # once. A message about the whole form adds no field.
  def form_error_summary(lead, errors)
    fields = errors.map { |error| error.attribute.to_s.delete_suffix("_cents").delete_suffix("_id") }
    count = fields.uniq.without("base").size
    return "#{lead}." if count.zero?

    "#{lead}. #{count} #{count == 1 ? 'field needs' : 'fields need'} a fix."
  end

  # Lists each error as one sentence for the summary above a form. Adds the
  # field name to Rails messages such as "can't be blank". Leaves a message
  # that is already a sentence, such as "Amount must be greater than 0", as
  # written.
  def form_error_messages(errors)
    errors.map { |error| error.message.match?(/\A[A-Z]/) ? error.message : error.full_message }.uniq
  end

  # Marks a form builder field that failed validation, in place of the div
  # Rails wraps around one. Sets aria-invalid, and prints the message under
  # the field. Leaves labels and fields a view has already marked alone.
  def mark_invalid_field(html_tag, message)
    return html_tag if message.blank?

    fragment = Nokogiri::HTML5.fragment(html_tag)
    field = fragment.at_css("input, select, textarea")
    return html_tag if field.nil? || field["aria-invalid"]

    field["aria-invalid"] = "true"
    return fragment.to_html.html_safe if %w[checkbox radio].include?(field["type"]) || field["id"].blank?

    error_id = "#{field['id']}-error"
    field["class"] = [ field["class"], "yn-field-invalid" ].compact.join(" ")
    field["aria-describedby"] = [ field["aria-describedby"], error_id ].compact.join(" ")
    safe_join([ fragment.to_html.html_safe, content_tag(:p, message, id: error_id, class: "yn-error-text") ])
  end
end
