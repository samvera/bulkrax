# frozen_string_literal: true

module Bulkrax
  module CsvRow
    ##
    # Blocks a row the import would refuse for the user's permissions: one
    # that updates or deletes a record the user can't edit or delete, or puts
    # a work in an admin set the user can't deposit in.
    module RecordPermission
      def self.call(record, row_index, context)
        ability = context[:ability]
        return unless ability

        match = context[:find_existing_record]&.call(record)
        match = nil unless match&.dig(:record_id)
        check_record(record, row_index, context, match) if match
        check_admin_set(record, row_index, context, match) unless record[:deleting]
      rescue StandardError => e
        # The import checks again, and retries while the index is down
        raise unless Bulkrax.object_factory.search_index_unavailable?(e)
      end

      def self.check_record(record, row_index, context, match)
        key = record[:deleting] ? 'delete' : 'update'
        return if Bulkrax.object_factory.permitted?(context[:ability], record[:deleting] ? :destroy : :edit, match[:record_id])

        scope = "bulkrax.importer.guided_import.validation.record_permission_validator.#{key}"
        context[:errors] << {
          row: row_index,
          source_identifier: record[:source_identifier],
          severity: 'error',
          category: 'record_not_editable',
          column: match[:field] || context[:source_identifier] || 'source_identifier',
          value: match[:value],
          message: I18n.t("#{scope}.message", value: match[:value]),
          suggestion: I18n.t("#{scope}.suggestion")
        }
      end

      # As the import does, a work row's own admin set wins over the importer's,
      # and a record already in that admin set isn't deposited again
      def self.check_admin_set(record, row_index, context, match)
        return unless Bulkrax.hyrax_loaded?
        return if Bulkrax.collection_model_name?(record[:model]) || Bulkrax.file_model_name?(record[:model])

        _column, row_admin_set = FieldResolver.row_value(record[:raw_row] || {}, context[:mappings], 'admin_set_id')
        admin_set_id = (row_admin_set || context[:admin_set_id]).to_s
        return if admin_set_id.blank?
        return if match && Bulkrax.object_factory.find_or_nil(match[:record_id]).try(:admin_set_id).to_s == admin_set_id
        return if Bulkrax.object_factory.permitted?(context[:ability], :deposit, admin_set_id)

        context[:errors] << {
          row: row_index,
          source_identifier: record[:source_identifier],
          severity: 'error',
          category: 'admin_set_not_depositable',
          column: 'admin_set_id',
          value: admin_set_id,
          message: I18n.t('bulkrax.importer.admin_set_not_depositable')
        }
      end
    end
  end
end
