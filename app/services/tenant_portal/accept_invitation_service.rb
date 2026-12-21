module TenantPortal
  class AcceptInvitationService
    MIN_PASSWORD_LENGTH = 8

    def self.call(token:, password: nil, password_confirmation: nil, current_user: nil)
      new(
        token: token,
        password: password,
        password_confirmation: password_confirmation,
        current_user: current_user
      ).call
    end

    def initialize(token:, password: nil, password_confirmation: nil, current_user: nil)
      @token = token
      @password = password
      @password_confirmation = password_confirmation
      @current_user = current_user
    end

    def call
      access = TenantPortalAccess.find_by_token(token)
      return ServiceResult.failure(error: "This invitation link is invalid or has expired.", code: :invalid_or_expired) unless access

      target_user = nil # : User?
      failure_result = nil # : Dry::Monads::Result::Failure?

      access.with_lock do
        unless access.acceptable?
          failure_result = ServiceResult.failure(error: "This invitation link is invalid or has expired.", code: :invalid_or_expired)
          raise ActiveRecord::Rollback
        end

        existing_user = User.find_by(email: access.invited_email)
        resolved_user = if existing_user
          if current_user && current_user.id == existing_user.id
            existing_user
          else
            authenticated = User.authenticate_by(email: access.invited_email, password: password.to_s)
            unless authenticated
              failure_result = ServiceResult.failure(
                error: "An account already exists for #{access.invited_email}. Enter your existing password to link this tenancy.",
                code: :authentication_required
              )
              raise ActiveRecord::Rollback
            end
            authenticated
          end
        else
          pw = password.to_s
          pw_conf = password_confirmation.to_s
          if pw.length < MIN_PASSWORD_LENGTH
            failure_result = ServiceResult.failure(
              error: "Password must be at least #{MIN_PASSWORD_LENGTH} characters.",
              code: :invalid_password
            )
            raise ActiveRecord::Rollback
          end

          if pw != pw_conf
            failure_result = ServiceResult.failure(
              error: "Passwords did not match.",
              code: :invalid_password
            )
            raise ActiveRecord::Rollback
          end

          begin
            user = User.new(
              email: access.invited_email,
              password: pw,
              password_confirmation: pw_conf,
              skip_default_entity_provisioning: true
            )
            unless user.save
              failure_result = ServiceResult.failure(
                error: user.errors.full_messages.to_sentence,
                code: :invalid_password
              )
              raise ActiveRecord::Rollback
            end
            user
          rescue ActiveRecord::RecordNotUnique
            failure_result = ServiceResult.failure(
              error: "An account already exists for #{access.invited_email}. Enter your existing password to link this tenancy.",
              code: :authentication_required
            )
            raise ActiveRecord::Rollback
          end
        end

        access.update!(user: resolved_user, accepted_at: Time.current, token_digest: nil)
        target_user = resolved_user
      end

      return failure_result if failure_result

      if target_user
        ServiceResult.success({ tenant_portal_access: access, user: target_user })
      else
        ServiceResult.failure(error: "Could not accept invitation.", code: :accept_failed)
      end
    end

    private

      attr_reader :token, :password, :password_confirmation, :current_user
  end
end
