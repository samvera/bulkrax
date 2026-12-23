# frozen_string_literal: true

module Bulkrax
  module CsvRow
    ##
    # Blocks a row the import would refuse for the user's permissions: one
    # that updates or deletes a record the user can't edit or delete, puts
    # a work in an admin set the user can't deposit in, or relates records
    # against the relationship job's rules.
    module RecordPermission
      def self.call(record, row_index, context)
        ability = context[:ability]
        return unless ability

        match = context[:find_existing_record]&.call(record)
        match = nil unless match&.dig(:record_id)
        check_record(record, row_index, context, match) if match
        return if record[:deleting]

        check_admin_set(record, row_index, context, match)
        check_relationships(record, row_index, context, match)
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

      # Only records already in the repository: a record the row or another row
      # creates belongs to the user, and an update is checked as the row's own
      def self.check_relationships(record, row_index, context, match)
        return if context[:find_referenced_record].nil? || Bulkrax.file_model_name?(record[:model])

        own = match && Bulkrax.object_factory.find_or_nil(match[:record_id])
        ParentReference.collect_parent_ids(record, context).each do |id|
          parent = referenced_record(id, context)
          next if parent.nil? || (own && Bulkrax.object_factory.member_of?(parent: parent, child: own))

          action, = Bulkrax.object_factory.membership_actions(parent.try(:collection?))
          check_relationship(record, row_index, context, action, parent, column: 'parents', value: id)
        end
        check_children(record, row_index, context, match, own)
      end

      def self.check_children(record, row_index, context, match, own)
        children = ChildReference.collect_child_ids(record, context).map { |id| [id, referenced_record(id, context)] }.select(&:last)
        children.reject! { |_id, child| Bulkrax.object_factory.member_of?(parent: own, child: child) } if own
        return if children.empty?

        own_action, child_action = Bulkrax.object_factory.membership_actions(own ? own.try(:collection?) : Bulkrax.collection_model_name?(record[:model]))
        check_relationship(record, row_index, context, own_action, own, column: 'children', value: match[:value]) if own && own_action == :deposit
        children.each { |id, child| check_relationship(record, row_index, context, child_action, child, column: 'children', value: id) }
      end

      def self.referenced_record(id, context)
        return if context[:all_ids]&.include?(id) || context[:deleted_ids]&.include?(id)

        context[:find_referenced_record].call(id)
      end

      def self.check_relationship(record, row_index, context, action, related, column:, value:) # rubocop:disable Metrics/ParameterLists
        return if Bulkrax.object_factory.permitted?(context[:ability], action, related)

        scope = 'bulkrax.importer.guided_import.validation.record_permission_validator.relationship'
        context[:errors] << {
          row: row_index,
          source_identifier: record[:source_identifier],
          severity: 'error',
          category: 'relationship_not_permitted',
          column: column,
          value: value,
          message: I18n.t("#{scope}.#{action}", value: value),
          suggestion: I18n.t("#{scope}.suggestion")
        }
      end
      private_class_method :check_children, :referenced_record, :check_relationship
    end
  end
end
