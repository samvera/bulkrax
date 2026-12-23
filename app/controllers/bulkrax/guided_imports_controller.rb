# frozen_string_literal: true

module Bulkrax
  class GuidedImportsController < ::Bulkrax::ApplicationController
    include Hyrax::ThemedLayoutController if Bulkrax.hyrax_loaded?
    include Bulkrax::GuidedImportDemoScenarios if Bulkrax.config.guided_import_demo_scenarios_enabled
    include Bulkrax::ImporterFileHandler
    helper Bulkrax::ImportersHelper

    before_action :authenticate_user!
    before_action { authorize! :create, Bulkrax::Importer }
    with_themed_layout 'dashboard' if Bulkrax.hyrax_loaded?

    # trigger form to allow upload
    def new
      @importer = Importer.new
      return unless Bulkrax.hyrax_loaded?
      add_importer_breadcrumbs
      add_breadcrumb I18n.t('bulkrax.importer.guided_import.breadcrumb')
    end

    # AJAX endpoint to validate uploaded files
    def validate
      set_locale_from_params

      files, error = resolve_validation_files
      return render json: error, status: :ok if error
      return render json: StepperResponseFormatter.error(message: I18n.t('bulkrax.importer.guided_import.validation.no_files_uploaded')), status: :ok unless files.any?

      csv_file, zip_file = select_csv_and_zip(files)
      csv_in_zip = csv_file.nil?

      if csv_in_zip
        return render json: StepperResponseFormatter.error(message: I18n.t('bulkrax.importer.guided_import.validation.no_csv_uploaded')), status: :ok unless zip_file

        csv_file, error = extract_csv_from_zip(zip_file)
        return render json: error, status: :ok if error
      end

      admin_set_id = params[:importer]&.[](:admin_set_id)
      create_new_records = ApplicationParser.flag_set?(params[:importer]&.[](:parser_fields)&.[](:create_new_records))
      validation_result = run_validation(csv_file, zip_file, admin_set_id: admin_set_id, csv_in_zip: csv_in_zip, create_new_records: create_new_records)
      raw_csv_data = validation_result.delete(:raw_csv_data)
      cache_key = cache_validation_errors(validation_result, raw_csv_data, csv_file)
      formatted = StepperResponseFormatter.format(validation_result)
      formatted[:validationErrorsCacheKey] = cache_key
      render json: formatted, status: :ok
    rescue Bulkrax::UnzipError, Bulkrax::CsvReadError => e
      render json: StepperResponseFormatter.error(message: e.message), status: :ok
    rescue Zip::Error => e
      render json: StepperResponseFormatter.error(message: I18n.t('bulkrax.importer.guided_import.validation.zip_unreadable', error: e.message)), status: :ok
    ensure
      close_file_handles(files)
    end

    def download_validation_errors
      set_locale_from_params

      cache_key = params[:key].to_s
      expected_prefix = "guided_import_errors:#{session.id}:"
      return head :not_found unless cache_key.start_with?(expected_prefix)

      cached = Rails.cache.read(cache_key)
      return head :not_found unless cached

      csv = ValidationErrorCsvBuilder.build(
        headers: cached[:headers],
        csv_data: cached[:csv_data],
        row_errors: cached[:row_errors],
        file_errors: cached[:file_errors]
      )
      send_data csv, filename: error_csv_filename(cached[:original_filename]), type: 'text/csv', disposition: 'attachment'
    end

    def create
      files = nil
      files = resolve_create_files
      return render_invalid_uploaded_files_response if params[:uploaded_files].present? && files.empty?

      @importer = Importer.new(importer_params)
      @importer.parser_klass = 'Bulkrax::CsvParser'
      @importer.user = current_user if respond_to?(:current_user) && current_user.present?
      apply_field_mapping

      if @importer.save
        write_files(files)
        Bulkrax::ImporterJob.perform_later(@importer.id)

        respond_to do |format|
          format.html { redirect_to bulkrax.importers_path, notice: I18n.t('bulkrax.importer.guided_import.flash.import_started') }
          format.json { render json: { success: true, importer_id: @importer.id }, status: :created }
        end
      else
        respond_to do |format|
          format.html { render :new, status: :unprocessable_entity }
          format.json { render json: { errors: @importer.errors.full_messages }, status: :unprocessable_entity }
        end
      end
    ensure
      close_file_handles(files)
    end

    private

    def render_invalid_uploaded_files_response
      respond_to do |format|
        format.html { render :new, status: :unprocessable_entity }
        format.json { render json: { errors: ['No valid uploaded files found'] }, status: :unprocessable_entity }
      end
    end

    # Runs validation via the real service.
    # @param csv_file [File, StringIO] the CSV to validate
    # @param zip_file [File, nil] an optional ZIP containing file attachments
    # @param admin_set_id [String, nil] optional admin set ID for validation context
    # @return [Hash] validation result data
    def cache_validation_errors(validation_result, raw_csv_data, csv_file)
      has_errors = validation_result[:rowErrors]&.any? ||
                   validation_result[:missingRequired]&.any? ||
                   validation_result[:unrecognized]&.any? ||
                   validation_result[:emptyColumns]&.any?
      return nil unless has_errors

      key = "guided_import_errors:#{session.id}:#{Time.now.to_i}"
      Rails.cache.write(
        key,
        {
          headers: validation_result[:headers],
          csv_data: raw_csv_data,
          row_errors: validation_result[:rowErrors] || [],
          file_errors: {
            missing_required: validation_result[:missingRequired] || [],
            unrecognized: validation_result[:unrecognized] || {},
            empty_columns: validation_result[:emptyColumns] || []
          },
          original_filename: filename_for(csv_file)
        },
        expires_in: 1.hour
      )
      key
    end

    def run_validation(csv_file, zip_file, admin_set_id: nil, csv_in_zip: false, create_new_records: false)
      CsvParser.validate_csv(csv_file: csv_file, zip_file: zip_file, admin_set_id: admin_set_id, csv_in_zip: csv_in_zip,
                             create_new_records: create_new_records, ability: current_ability)
    end

    def importer_params
      params.require(:importer).permit(
        :name,
        :admin_set_id,
        :limit,
        parser_fields: [:visibility, :rights_statement, :override_rights_statement, :import_file_path, :file_style, :create_new_records]
      )
    end

    def apply_field_mapping
      @importer.field_mapping = Bulkrax.field_mappings['Bulkrax::CsvParser']
    end

    def error_csv_filename(original_filename)
      return 'import_errors.csv' if original_filename.blank?

      base = File.basename(original_filename, '.*')
      "#{base}_errors.csv"
    end

    def set_locale_from_params
      I18n.locale = params[:locale] if params[:locale].present? && I18n.available_locales.include?(params[:locale].to_sym)
    end

    def add_importer_breadcrumbs
      add_breadcrumb t(:'hyrax.controls.home'), main_app.root_path
      add_breadcrumb t(:'hyrax.dashboard.breadcrumbs.admin'), hyrax.dashboard_path
      add_breadcrumb t(:'bulkrax.headings.importers'), bulkrax.importers_path
    end
  end
end
