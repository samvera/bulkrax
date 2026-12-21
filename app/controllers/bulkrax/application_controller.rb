# frozen_string_literal: true

module Bulkrax
  class ApplicationController < ::ApplicationController
    helper Rails.application.class.helpers
    protect_from_forgery with: :exception

    # Rescue CanCan::AccessDenied in all Bulkrax controllers.  HTML requests are
    # redirected to the host-app root with an alert; JSON requests receive a 403
    # response.  Defining the handler here (rather than in individual controllers)
    # keeps error handling in one place and consistent across all resources.
    rescue_from CanCan::AccessDenied do |exception|
      respond_to do |format|
        format.html do
          flash[:alert] = exception.message
          redirect_to main_app.root_path
        end
        format.json { render json: { error: exception.message }, status: :forbidden }
      end
    end

    protected

    # Single auth before_action for ImportersController and ExportersController.
    # Authenticates the request, then loads and authorizes the record targeted
    # by the current action, assigning it to @importer / @exporter (derived
    # from +klass+).
    #
    # * Authentication: API requests (see Bulkrax::API) use the token;
    #   everything else uses authenticate_user!.
    # * new/create: build a new record (from +<name>_params+ on create) and
    #   authorize it. Skipped for API requests, which validate params and build
    #   the record inside the action.
    # * Member actions: find by :id or :<name>_id (e.g. continue, download,
    #   entry_table) and authorize action_name. Custom actions resolve through
    #   the alias_action mappings in Bulkrax::AbilityBehavior (e.g. :export_errors ->
    #   :read, :continue -> :update).
    # * Browser collection actions (no id param, e.g. index, *_table): check
    #   the controller-supplied capability predicate. The action scopes records
    #   with accessible_by after authorization. API collection actions remain
    #   compatible until token-to-user wiring is available.
    #
    # @param klass [Class] Bulkrax::Importer or Bulkrax::Exporter
    # @param collection_ability [Symbol] ability predicate for collection actions
    def authenticate_and_authorize!(klass, collection_ability)
      return unless authenticate_request!

      name = klass.model_name.element
      record = case action_name
               when 'new', 'create'
                 return if api_request?
                 klass.new(action_name == 'create' ? send(:"#{name}_params") : {})
               else
                 id = params[:id] || params[:"#{name}_id"]
                 return if id.blank? && api_request?
                 return authorize_collection!(collection_ability) if id.blank?
                 klass.find(id)
               end
      instance_variable_set(:"@#{name}", record)

      # TODO(#1237): API requests have no current_user until the token is
      # resolved to a user, so API actions addressed by :id (and entry_table)
      # skip authorization to keep existing consumers working. Other
      # :<name>_id actions are authorized.
      return if api_request? && (params[:id].present? || action_name == 'entry_table')

      authorize! action_name.to_sym, record
    end

    # cancancan 1.x, which hydra-editor 6.1 still requires, builds its default message with an I18n call Ruby 3 rejects,
    # so a refusal without a message failed with a 500
    def authorize!(action, subject, *args)
      return super if args.last.is_a?(Hash) && args.last.key?(:message)

      super(action, subject, *args, message: I18n.t(:'unauthorized.default', default: 'You are not authorized to access this page.'))
    end

    private

    def authorize_collection!(ability_method)
      return if current_ability.public_send(ability_method)

      raise CanCan::AccessDenied, 'Not authorized'
    end

    # Overridden by Bulkrax::API in controllers that accept token-authenticated
    # JSON requests.
    def api_request?
      false
    end

    # Returns false when authentication rendered or redirected, so the caller
    # can halt.
    def authenticate_request!
      api_request? ? token_authenticate! : authenticate_user!
      !performed?
    end
  end
end
