# Delivers tenant portal mail without logging the job's arguments. The
# invitation carries a raw token that works as a credential until it is used,
# and Active Job writes arguments to the log at the info level by default.
class TenantPortalDeliveryJob < ActionMailer::MailDeliveryJob
  self.log_arguments = false
end
