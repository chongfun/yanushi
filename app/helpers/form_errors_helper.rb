module FormErrorsHelper
  # Builds the one-line summary shown above a form that failed to save, such as
  # "Receipt couldn't be recorded. 2 fields need a fix."
  def form_error_summary(lead, errors)
    count = errors.count
    "#{lead}. #{count} #{count == 1 ? 'field needs' : 'fields need'} a fix."
  end

  # Lists each error as one sentence for the summary above a form. Adds the
  # field name to Rails messages such as "can't be blank". Leaves a message
  # that is already a sentence, such as "Amount must be greater than 0", as
  # written.
  def form_error_messages(errors)
    errors.map { |error| error.message.match?(/\A[A-Z]/) ? error.message : error.full_message }.uniq
  end
end
