class TenantPortalAccess < ApplicationRecord
  INVITATION_TTL = 7.days
  DELIVERY_TOKEN_PURPOSE = :tenant_portal_invitation_delivery

  belongs_to :entity
  belongs_to :party
  belongs_to :user, optional: true
  belongs_to :invited_by_user, class_name: "User", optional: true

  normalizes :invited_email, with: ->(e) { e.to_s.strip.downcase }

  validates :invited_email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :invited_at, presence: true
  validates :expires_at, presence: true
  validate :party_belongs_to_entity
  validate :expires_after_invited
  validate :accepted_requires_user

  scope :active, -> { where(revoked_at: nil).where.not(accepted_at: nil) }
  scope :pending, -> { where(revoked_at: nil, accepted_at: nil) }

  def self.digest_token(raw_token)
    Digest::SHA256.hexdigest(raw_token.to_s)
  end

  def self.find_by_token(raw_token)
    return nil if raw_token.blank?

    find_by(token_digest: digest_token(raw_token))
  end

  def self.encrypt_delivery_token(raw_token, expires_at: nil)
    if expires_at
      delivery_token_encryptor.encrypt_and_sign(
        raw_token.to_s,
        expires_at: expires_at,
        purpose: DELIVERY_TOKEN_PURPOSE
      )
    else
      delivery_token_encryptor.encrypt_and_sign(
        raw_token.to_s,
        expires_in: INVITATION_TTL,
        purpose: DELIVERY_TOKEN_PURPOSE
      )
    end
  end

  def self.decrypt_delivery_token(encrypted_token)
    return nil if encrypted_token.blank?

    delivery_token_encryptor.decrypt_and_verify(
      encrypted_token,
      purpose: DELIVERY_TOKEN_PURPOSE
    )
  rescue ActiveSupport::MessageEncryptor::InvalidMessage, ActiveSupport::MessageVerifier::InvalidSignature
    nil
  end

  def self.delivery_token_encryptor
    secret = Rails.application.key_generator.generate_key(
      "tenant_portal_invitation_delivery",
      ActiveSupport::MessageEncryptor.key_len
    )
    ActiveSupport::MessageEncryptor.new(secret)
  end
  private_class_method :delivery_token_encryptor

  def active?
    revoked_at.nil? && accepted_at.present?
  end

  def pending?
    revoked_at.nil? && accepted_at.nil?
  end

  def expired?(now = Time.current)
    return false unless pending?

    exp = expires_at
    exp.nil? || exp <= now
  end

  def acceptable?(now = Time.current)
    pending? && !expired?(now)
  end

  def revoked?
    revoked_at.present?
  end

  def status(now = Time.current)
    return :revoked if revoked?
    return :active if active?
    return :expired if expired?(now)

    :pending
  end

  def accounting_entity
    entity
  end

  private

    def party_belongs_to_entity
      p = party
      e = entity
      return unless p && e

      if p.entity_id != e.id
        errors.add(:party, "must belong to the same entity")
      end
    end

    def expires_after_invited
      inv = invited_at
      exp = expires_at
      return unless inv && exp

      if exp <= inv
        errors.add(:expires_at, "must be after invited time")
      end
    end

    def accepted_requires_user
      if accepted_at.present? && user_id.nil?
        errors.add(:user, "is required once accepted")
      end
    end
end
