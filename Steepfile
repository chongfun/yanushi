D = Steep::Diagnostic

target :app do
  configure_code_diagnostics(D::Ruby.strict)

  signature "sig/app"
  signature "sig/rbs_rails"
  signature "sig/shims"

  library "date"
  library "bigdecimal"

  check "app/channels"
  check "app/controllers"
  check "app/forms"
  check "app/helpers"
  check "app/jobs"
  check "app/mailers"
  check "app/models"
  check "app/queries"
  check "app/services"
end
