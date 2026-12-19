# frozen_string_literal: true

module Bulkrax
  module API
    private

    def api_request?
      request.media_type == 'application/json'
    end

    # Resolves the request's token to the user it acts as (Bulkrax.api_user_resolver). Devise and CanCan memoize
    # current_user and current_ability in these variables, so both follow the token for the rest of the request.
    def token_authenticate!
      header = request.headers['Authorization'].to_s
      user = Bulkrax.api_user_resolver.call(header.delete_prefix('Token:').strip, request) if header.start_with?('Token:')
      if user
        @current_ability = nil
        return @current_user = user
      end

      json_response('invalid', :unauthorized, "Please supply the authorization token")
    end

    def json_response(method, status = :ok, message = nil)
      case method
      when 'index'
        render json: @importers, status: status
      when 'new', 'edit'
        render json: message, status: :method_not_allowed
      when 'destroy', 'invalid'
        render json: message, status: status
      else
        render json: message || @importer, status: status
      end
    end
  end
end
