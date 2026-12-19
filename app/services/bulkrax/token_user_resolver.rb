# frozen_string_literal: true

module Bulkrax
  # The default Bulkrax.api_user_resolver: the user whose email Bulkrax.api_users maps the request's token to
  module TokenUserResolver
    # @param token [String] the token the request sent
    # @param _request [ActionDispatch::Request]
    # @return [User, nil]
    def self.call(token, _request)
      return if token.blank?

      _token, email = Bulkrax.api_users.find { |configured, _email| ActiveSupport::SecurityUtils.secure_compare(configured.to_s, token) }
      User.find_by(email: email) if email.present?
    end
  end
end
