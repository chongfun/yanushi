# A form object holds what someone typed, from the request until the page shows
# it again. It looks up the records the fields name inside one entity, calls one
# service, and puts each error on the field it is about.
#
# The rules about what can be saved stay in the models and services. A form adds
# only the checks they can't make, such as an id that isn't in the entity.
class ApplicationForm
  include ActiveModel::Model
  include ActiveModel::Attributes

  private

    # Puts a service's failure on the form. Returns nil, so `save` can end on it.
    #
    # A record that failed its own validations already has an error on each
    # field. Any other failure names one field, or none when it is about the
    # form as a whole.
    def add_failure(failure, record: nil)
      if record && record.errors.any?
        errors.merge!(record.errors)
      else
        errors.add(failure.field || :base, failure.error)
      end

      nil
    end
end
