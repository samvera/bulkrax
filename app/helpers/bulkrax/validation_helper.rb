# frozen_string_literal: true

module Bulkrax
  module ValidationHelper
    def valid_create_params?
      valid_importer? && valid_commit? && valid_name? && valid_parser_klass? && no_file_in_parser_fields? && valid_parser_fields?
    end

    # An update that sends only a commit reruns the importer as it is
    def valid_update_params?
      params[:importer] = {} if params[:importer].nil?
      return false unless valid_importer?(allow_empty: true)
      check_admin_set if params[:importer].key?(:admin_set_id)
      valid_commit? && no_file_in_parser_fields?
    end

    # A JSON request cannot carry an upload
    def no_file_in_parser_fields?
      parser_fields = params[:importer][:parser_fields]
      return true unless parser_fields.respond_to?(:key?) && parser_fields.key?(:file)
      return_value('invalid', :unprocessable_entity, '[:importer][:parser_fields][:file] cannot be sent as JSON; give a server path in [:importer][:parser_fields][:import_file_path]')
      false
    end

    def check_admin_set
      return unless Bulkrax.hyrax_loaded?

      if params[:importer][:admin_set_id].blank?
        params[:importer][:admin_set_id] = Bulkrax.object_factory.find_or_create_default_admin_set_id
      else
        Bulkrax.object_factory.find(params[:importer][:admin_set_id])
      end
      return true
    rescue ActiveFedora::ObjectNotFoundError, Bulkrax::ObjectFactoryInterface::ObjectNotFoundError
      logger.warn("AdminSet #{params[:importer][:admin_set_id]} not found. Using default admin set.")
      params[:importer][:admin_set_id] = Bulkrax.object_factory.find_or_create_default_admin_set_id
      return true
    end

    def return_value(method, status, message)
      @return_value ||= [method, status, message]
    end

    def return_json_response
      json_response(@return_value[0], @return_value[1], @return_value[2])
    end

    def valid_importer?(allow_empty: false)
      return true if params[:importer].is_a?(ActionController::Parameters) && (allow_empty || params[:importer].present?)
      return_value('invalid',
                   :unprocessable_entity,
                   "Missing required parameters")
      return false
    end

    def valid_commit?
      return true if params[:commit].present? && valid_commit_message?(params[:commit])
      return_value('invalid',
                   :unprocessable_entity,
                   "[:commit] is required")
      return false
    end

    def valid_name?
      return true if params[:importer][:name].present?
      return_value('invalid',
                   :unprocessable_entity,
                   "[:importer][:name] is required")
      return false
    end

    def valid_parser_klass?
      return true if params[:importer][:parser_klass].present?
      return_value('invalid',
                   :unprocessable_entity,
                   "[:importer][:parser_klass] is required")
      return false
    end

    def valid_parser_fields?
      if params[:importer][:parser_fields].present?
        case params[:importer][:parser_klass]
        when 'Bulkrax::OaiParser'
          return valid_oai?
        when 'Bulkrax::CsvParser'
          return valid_csv?
        when 'Bulkrax::BagitParser'
          return valid_bagit?
        else
          return_value('invalid',
                       :unprocessable_entity,
                       "#{params[:importer][:parser_klass]} not recognised")
          return false
        end
      else
        return_value('invalid',
                     :unprocessable_entity,
                     "params[:importer][:parser_fields] is required")
        return false
      end
    end

    def valid_bagit?
      return true if params[:importer][:parser_fields][:metadata_format].present? &&
                     params[:importer][:parser_fields][:metadata_file_name].present? &&
                     params[:importer][:parser_fields][:import_file_path].present?
      return_value('invalid',
                   :unprocessable_entity,
                   "[:importer][:parser_fields] [:metadata_format], [:metadata_file_name] and [:import_file_path] are required")
      return false
    end

    def valid_csv?
      return true if params[:importer][:parser_fields][:import_file_path].present?
      return_value('invalid',
                   :unprocessable_entity,
                   "[:importer][:parser_fields] [:import_file_path] is required")
      return false
    end

    def valid_oai?
      return true if params[:base_url].present? &&
                     params[:importer][:parser_fields][:set].present? &&
                     params[:importer][:parser_fields][:collection_name].present?
      return_value('invalid',
                   :unprocessable_entity,
                   "[:base_url], [:importer][:parser_fields][:set] and [:importer][:parser_fields][:collection_name] are required")
      return false
    end

    def valid_commit_message?(commit)
      # @todo - manual list because this line causes the importer script to fail - why?
      # Bulkrax.api_definition['bulkrax']['importer']['commit']['valid_values'].include?(commit)
      [
        "Create",
        "Create and Import",
        "Update Importer",
        "Update and Re-Import (update metadata and replace files)",
        "Update and Harvest Updated Items",
        "Update and Re-Harvest All Items",
        "Update and Re-Import (update metadata only)",
        "Update and Import (importer has not yet been run)"
      ].include?(commit)
    end
  end
end
