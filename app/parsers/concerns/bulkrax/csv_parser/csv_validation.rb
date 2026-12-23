# frozen_string_literal: true

module Bulkrax
  class CsvParser < ApplicationParser
    module CsvValidation
      extend ActiveSupport::Concern

      included do
        # Lightweight struct used to satisfy the CsvTemplate::ColumnBuilder
        # interface without constructing a full template context.
        ValidationContext = Struct.new(:mapping_manager, :field_analyzer, :all_models, :mappings, keyword_init: true)
      end

      class_methods do
        include CsvValidationHelpers

        # Validate a CSV (and optional zip) without a persisted Importer record.
        #
        # @param csv_file [File, ActionDispatch::Http::UploadedFile, String] path or file object
        # @param zip_file [File, ActionDispatch::Http::UploadedFile, nil]
        # @param admin_set_id [String, nil]
        # @param csv_in_zip [Boolean] true when csv_file was extracted from zip_file
        # @param ability [Ability, nil] the importing user's, to report rows changing records they can't change
        # @return [Hash] validation result compatible with the guided import UI
        # @raise [Bulkrax::UnzipError] when zip_file can't be read
        def validate_csv(csv_file:, zip_file: nil, admin_set_id: nil, csv_in_zip: false, create_new_records: false, ability: nil) # rubocop:disable Metrics/ParameterLists
          raw_csv, headers, mapping_manager, mappings, source_id_key, csv_data, field_metadata, field_analyzer =
            parse_csv_inputs(csv_file, admin_set_id)

          all_ids          = csv_data.map { |r| r[:source_identifier] }.compact.to_set
          row_ids          = create_new_records ? row_ids_of(csv_data, mappings) : nil
          header_issues    = check_headers(headers, raw_csv, mapping_manager, mappings, field_metadata, field_analyzer,
                                           required_models: required_header_models(csv_data, headers, mappings))
          missing_required = header_issues[:missing_required]
          drop_identified_source_field!(missing_required, mappings, source_id_key, csv_data)
          notices, row_errors, collections, works, file_sets =
            run_validations(csv_data, all_ids, headers, source_id_key, mappings, field_metadata, missing_required, zip_file,
                            mapping_manager: mapping_manager, csv_in_zip: csv_in_zip, row_ids: row_ids, ability: ability, admin_set_id: admin_set_id)

          result = assemble_result(
            headers: headers, missing_required: missing_required, header_issues: header_issues,
            row_errors: row_errors, csv_data: csv_data,
            collections: collections, works: works, file_sets: file_sets, notices: notices
          )
          result[:raw_csv_data] = csv_data
          result
        end

        private

        # Builds a ZipPlacementPlanner::Plan for the uploaded zip so row
        # validators can check referenced file paths against the set of
        # paths that will actually exist under files/ after extraction.
        # The mode follows the upload, as in ImporterJob#unzip_imported_file:
        # a CSV extracted from the zip means :primary_csv, and a CSV uploaded
        # beside it means :attachments_only, which reads the same file
        # references as CsvParser#file_references. Returns nil only when no
        # zip was uploaded.
        def build_zip_plan(zip_file, csv_data, csv_in_zip: false)
          return nil if zip_file.nil?

          zip_path = zip_file.respond_to?(:path) ? zip_file.path : zip_file
          mode = csv_in_zip ? :primary_csv : :attachments_only
          file_references = csv_data.reject { |record| record[:deleting] }.flat_map { |record| Bulkrax::CsvRow::FileReference.referenced_paths(record) }
          Zip::File.open(zip_path) do |zf|
            Bulkrax::ZipPlacementPlanner.plan(Bulkrax::CsvParser.real_zip_entries(zf), mode: mode, file_references: file_references)
          end
        rescue Zip::Error, Errno::ENOENT => e
          raise Bulkrax::UnzipError, I18n.t('bulkrax.importer.guided_import.validation.zip_unreadable', error: e.message)
        end

        # Builds notices, runs row validators, and hierarchy extraction.
        # Returns [notices, row_errors, collections, works, file_sets].
        # `row_ids` is set when the sheet's ids only link its rows; see #row_ids_of
        def run_validations(csv_data, all_ids, headers, source_id_key, mappings, field_metadata, missing_required, zip_file, mapping_manager: nil, csv_in_zip: false, row_ids: nil, ability: nil, admin_set_id: nil) # rubocop:disable Metrics/ParameterLists
          find_record          = build_find_record
          find_existing_record = build_find_existing_record(mappings, create_new_records: !row_ids.nil?)
          notices              = []
          append_missing_source_id!(missing_required, headers, source_id_key, csv_data)
          append_missing_model_notice!(notices, headers, csv_data, model_headers: Bulkrax::FieldResolver.headers_for_field(mappings, 'model'))
          append_files_referenced_no_zip_notice!(notices, csv_data, zip_file)

          zip_plan                       = build_zip_plan(zip_file, csv_data, csv_in_zip: csv_in_zip)
          row_errors                     = run_row_validators(csv_data, all_ids, source_id_key, mappings, field_metadata, find_record, notices,
                                                              mapping_manager: mapping_manager, zip_plan: zip_plan, find_existing_record: find_existing_record,
                                                              row_ids: row_ids || {}, ability: ability, admin_set_id: admin_set_id)
          collections, works, file_sets  = extract_hierarchy_items(csv_data, all_ids, find_record, mappings, find_existing_record: find_existing_record, row_ids: row_ids || {})
          [notices, row_errors, collections, works, file_sets]
        end

        # Reads the CSV, resolves mappings, parses rows, and builds field metadata.
        # Returns the values needed by all subsequent validation steps.
        def parse_csv_inputs(csv_file, admin_set_id)
          # Use CsvEntry.read_data so header normalisation is identical to a real import.
          raw_csv = CsvEntry.read_data(csv_file)
          headers = raw_csv.headers.map(&:to_s)

          mapping_manager = CsvTemplate::MappingManager.new
          mappings        = mapping_manager.mappings

          source_id_key = resolve_validation_key(mapping_manager, flag: 'source_identifier', default: :source_identifier)
          parent_key    = resolve_validation_key(mapping_manager, flag: 'related_parents_field_mapping',  headers: headers, default: :parents)
          children_key  = resolve_validation_key(mapping_manager, flag: 'related_children_field_mapping', headers: headers, default: :children)

          csv_data       = parse_validation_rows(raw_csv, source_id_key, parent_key, children_key, mappings)
          all_models     = models_to_validate(csv_data, headers, model_headers: Bulkrax::FieldResolver.headers_for_field(mappings, 'model'))
          field_analyzer = CsvTemplate::FieldAnalyzer.new(mappings, admin_set_id)
          field_metadata = build_validation_field_metadata(all_models, field_analyzer)

          [raw_csv, headers, mapping_manager, mappings, source_id_key, csv_data, field_metadata, field_analyzer]
        end

        # Runs all header-level checks and returns a hash of results.
        def check_headers(headers, raw_csv, mapping_manager, mappings, field_metadata, field_analyzer, required_models: field_metadata.keys) # rubocop:disable Metrics/ParameterLists
          all_models    = field_metadata.keys
          valid_headers = build_valid_validation_headers(mapping_manager, field_analyzer,
                                                         all_models, mappings, field_metadata)
          # Only allow a numbered header (e.g. `creator_1`, `1_creator`)
          # when its base name is itself recognised. The blanket allow that
          # used to live here let through any *_<digits> column, which masked
          # typos in numbered columns at validation time even though the real
          # importer would fail to map them.
          known_property_keys = (field_metadata || {}).values.flat_map { |m| Array(m[:properties]) }.to_set
          suffixed = headers.select do |h|
            Bulkrax::FieldResolver.key_without_numbers(h) != h && header_base_recognized?(h, valid_headers, mapping_manager, known_property_keys)
          end
          valid_headers = (valid_headers + suffixed).uniq

          {
            missing_required: find_missing_required_headers(headers, field_metadata.slice(*required_models), mapping_manager),
            unrecognized: find_unrecognized_validation_headers(headers, valid_headers,
                                                               mapping_manager: mapping_manager,
                                                               field_metadata: field_metadata),
            empty_columns: find_empty_column_positions(headers, raw_csv)
          }
        end

        # Mirrors the recognition rule used by
        # find_unrecognized_validation_headers: a header's base name is
        # recognised if it appears in valid_headers directly or if its
        # mapping_manager#mapped_to_keys includes a known model property.
        # known_property_keys is precomputed by check_headers so this can be
        # called per-header without rebuilding the set each time.
        def header_base_recognized?(header, valid_headers, mapping_manager, known_property_keys)
          base = Bulkrax::FieldResolver.key_without_numbers(header)
          return true if valid_headers.include?(base)

          Array(mapping_manager&.mapped_to_keys(base)).any? { |key| known_property_keys.include?(key) }
        end

        def extract_hierarchy_items(csv_data, all_ids, find_record, mappings, find_existing_record: nil, row_ids: {}) # rubocop:disable Metrics/ParameterLists
          parent_columns, children_columns = relationship_columns(mappings)
          extract_validation_items(
            csv_data, all_ids, find_record,
            find_existing_record: find_existing_record,
            deleted_ids: deleted_identifiers(csv_data, mappings, find_existing_record),
            parent_split_pattern: resolve_parent_split_pattern(mappings),
            child_split_pattern: resolve_children_split_pattern(mappings),
            parent_columns: parent_columns,
            children_columns: children_columns,
            row_ids: row_ids
          )
        end

        def relationship_columns(mappings)
          [Bulkrax::CsvRow::RelationshipIds.columns(mappings, 'related_parents_field_mapping', 'parents'),
           Bulkrax::CsvRow::RelationshipIds.columns(mappings, 'related_children_field_mapping', 'children')]
        end

        # Runs all registered row validators and returns the collected errors.
        def run_row_validators(csv_data, all_ids, source_id_key, mappings, field_metadata, find_record, notices = [], mapping_manager: nil, zip_plan: nil, find_existing_record: nil, row_ids: {}, ability: nil, admin_set_id: nil) # rubocop:disable Metrics/ParameterLists
          context = {
            errors: [],
            warnings: [],
            seen_ids: {},
            all_ids: all_ids,
            source_identifier: source_id_key.to_s,
            mappings: mappings,
            mapping_manager: mapping_manager,
            field_metadata: field_metadata,
            find_record_by_source_identifier: find_record,
            find_existing_record: find_existing_record,
            notices: notices,
            zip_plan: zip_plan,
            ability: ability,
            admin_set_id: admin_set_id,
            **relationship_context(csv_data, mappings, find_existing_record, row_ids)
          }
          csv_data.each_with_index do |record, index|
            row_number = index + 2 # 1-indexed, plus header row
            Bulkrax.csv_row_validators.each { |v| v.call(record, row_number, context) }
          end
          context[:errors]
        end
      end
    end
  end
end
