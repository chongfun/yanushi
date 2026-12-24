module FormErrorsHelper
  # Builds the one-line summary shown above a form that failed to save, such as
  # "Receipt couldn't be recorded. 2 fields need a fix."
  def form_error_summary(lead, errors)
    count = errors.count
    "#{lead}. #{count} #{count == 1 ? 'field needs' : 'fields need'} a fix."
  end
end
