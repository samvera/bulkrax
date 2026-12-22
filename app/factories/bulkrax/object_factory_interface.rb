# frozen_string_literal: true

module Bulkrax
  ##
  # @abstract
  #
  # The purpose of the object factory is to provide an interface for interacting
  # with the underlying data repository's storage.  Each application that mounts
  # Bulkrax should configure the appropriate object factory (via
  # `Bulkrax.object_factory=`).
  #
  # The class methods are for issueing query/commands to the underlying
  # repository.
  #
  # The instance methods are for mapping a {Bulkrax::Entry} to a corresponding
  # data repository object (e.g. a Fedora Commons record or a Postgresql record
  # via ActiveFedora::Base and/or Valkyrie).
  #
  # rubocop:disable Metrics/ClassLength
  class ObjectFactoryInterface
    extend ActiveModel::Callbacks
    include DynamicRecordLookup
    include Loggable

    # We're inheriting from an ActiveRecord exception as that is something we
    # know will be here; and something that the main_app will be expect to be
    # able to handle.
    class ObjectNotFoundError < ActiveRecord::RecordNotFound
    end

    # We're inheriting from an ActiveRecord exception as that is something
    # we know will be here; and something that the main_app will be expect to be
    # able to handle.
    class RecordInvalid < ActiveRecord::RecordInvalid
    end

    ##
    # Raised when the record a row's id or source identifier finds is of a
    # different model than the row's, so the import neither updates nor
    # deletes it.
    class ModelMismatchError < StandardError
      attr_reader :existing_model, :model

      def initialize(identifier:, existing_model:, model:)
        @existing_model = existing_model.to_s
        @model = model.to_s
        super("#{identifier} matches an existing #{@existing_model}, but the row's model is #{@model}")
      end
    end

    ##
    # Adds the child to the parent work's members, unless it is one already.
    #
    # @return [Object] the parent work, which the relationship job saves after
    #         adding all of its children
    def self.add_child_to_parent_work(parent:, child:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    def self.add_resource_to_collection(collection:, resource:, user:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # Add the user to the collection; assuming the given collection is a
    # Collection.  This is also only something we use in Hyrax.
    #
    # @param collection [#id]
    # @param user [User]
    # @see Bulkrax.collection_model_class
    def self.add_user_to_collection_permissions(collection:, user:)
      return unless collection.is_a?(Bulkrax.collection_model_class)
      return unless defined?(Hyrax)

      permission_template = Hyrax::PermissionTemplate.find_or_create_by!(source_id: collection.id)

      # NOTE: Should we extract the specific logic here?  Also, does it make
      # sense to apply permissions to the permission template (and then update)
      # instead of applying permissions directly to the collection?
      Hyrax::PermissionTemplateAccess.find_or_create_by!(
        permission_template_id: permission_template.id,
        agent_id: user.user_key,
        agent_type: 'user',
        access: 'manage'
      )

      # NOTE: This is a bit surprising that we'd add admin as a group.
      Hyrax::PermissionTemplateAccess.find_or_create_by!(
        permission_template_id: permission_template.id,
        agent_id: 'admin',
        agent_type: 'group',
        access: 'manage'
      )

      if permission_template.respond_to?(:reset_access_controls_for)
        # Hyrax 4+
        # must pass interpret_visibility: true to avoid clobbering provided visibility
        permission_template.reset_access_controls_for(collection: collection, interpret_visibility: true)
      elsif collection.respond_to?(:reset_access_controls!)
        # Hyrax 3 or earlier
        collection.reset_access_controls!
      else
        raise "Unable to reset access controls for #{collection.class} ID=#{collection.id}"
      end
    end

    ##
    # @yield when Rails application is running in test environment.
    def self.clean!
      return true unless Rails.env.test?
      yield
    end

    ##
    # @return [String]
    def self.default_admin_set_id
      if defined?(Hyrax::AdminSetCreateService::DEFAULT_ID)
        return Hyrax::AdminSetCreateService::DEFAULT_ID
      elsif defined?(AdminSet::DEFAULT_ID)
        return AdminSet::DEFAULT_ID
      else
        return 'admin_set/default'
      end
    end

    ##
    # @return [Object] when we have an existing admin set.
    # @return [NilClass] when we the default admin set does not exist.
    #
    # @see .find_or_nil
    def self.default_admin_set_or_nil
      find_or_nil(default_admin_set_id)
    end

    ##
    # @return [Array<String>]
    def self.export_properties
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @param values [Object] a property's values, as the record returns them
    # @return [Object] the values, as a plain list when the record returns a
    #         list type of its own
    def self.export_values(values)
      values
    end

    ##
    # @param value [Object] one of a property's values
    # @return [Object] the value as written to an export, such as a URI string
    #         for a linked resource
    def self.export_value(value)
      value
    end

    ##
    # @return [Boolean] true when a new file set whose row names no visibility
    #         takes its work's visibility, embargo and lease; false when it takes
    #         the importer's visibility
    def self.file_sets_take_work_visibility?
      false
    end

    ##
    # @param file_set [Object]
    # @return [Array] the works that hold the file set
    def self.works_holding(file_set:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @param attributes [Hash] a row's visibility, embargo and lease values
    # @param model [String] the row's model
    # @return [Symbol, nil] what in them would fail the row's import, such as
    #         :past_embargo_date; nil when they would import
    def self.visibility_problem(attributes, model:) # rubocop:disable Lint/UnusedMethodArgument
      nil
    end

    ##
    # @param klass [Class] a model
    # @return [Array<String>] the fields whose cells import reads as true or false (Bulkrax::TrueFalse)
    def self.true_false_fields(klass:, admin_set_id: nil) # rubocop:disable Lint/UnusedMethodArgument
      []
    end

    ##
    # @param file_count [Integer] the files a file set row lists
    # @return [Symbol, nil] :more_than_one_file when the row's import would fail
    #         for listing more than one; nil otherwise
    def self.file_set_row_problem(file_count:) # rubocop:disable Lint/UnusedMethodArgument
      nil
    end

    ##
    # @param field [String]
    # @param model [Class]
    #
    # @return [TrueClass] when the given :field is a valid property on the given
    #         :model.

    # @return [FalseClass] when the given :field is **not** a valid property on
    #         the given :model.
    def self.field_supported?(field:, model:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @param field [String]
    # @param model [Class]
    #
    # @return [TrueClass] when the given :field is a multi-value property on the
    #         given :model.
    # @return [FalseClass] when given :field is **not** a scalar (not
    #         multi-value) property on the given :model.
    def self.field_multi_value?(field:, model:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    def self.find_or_create_default_admin_set
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @param resource [Object]
    #
    # @return [Array<Object>] interrogate the given :object and return an array
    #         of object's file sets.  When the object is a file set, return that
    #         file set as an Array of one element.
    def self.file_sets_for(resource:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @see ActiveFedora::Base.find
    def self.find(id)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    def self.find_or_nil(id)
      find(id)
    rescue NotImplementedError => e
      raise e
    rescue
      nil
    end

    def self.publish(event:, **kwargs)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    def self.query(q, **kwargs)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    def self.save!(resource:, user:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    # rubocop:disable Metrics/ParameterLists
    def self.search_by_property(value:, klass:, field: nil, search_field: nil, name_field: nil, verify_property: false)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # The record an import of a row updates or deletes, found as {#find}
    # finds it: by the row's id, then its source identifier. Guided
    # validation calls it, so validation reports what the import will do.
    #
    # @return [Object] the existing record
    # @return [NilClass] when the import would create a record
    def self.find_for_import(id:, source_identifier:, klass:, search_field:, name_field:)
      record = record_for_id(id, klass: klass) ||
               record_for_source_identifier(source_identifier, klass: klass, search_field: search_field, name_field: name_field)
      record_of_row_model(record || nil, klass: klass, identifier: id.presence || source_identifier)
    end

    ##
    # The record found for a row, or nil, as the import acts on it. A factory
    # whose lookups can find another model's record raises
    # {ModelMismatchError} here instead.
    def self.record_of_row_model(record, klass:, identifier:) # rubocop:disable Lint/UnusedMethodArgument
      record
    end

    ##
    # @abstract
    #
    # @return [Object] the record with this id
    # @return [FalseClass] when there is none to update
    def self.record_for_id(id, klass:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    def self.record_for_source_identifier(value, klass:, search_field:, name_field:)
      return false if value.blank?

      search_by_property(klass: klass, search_field: search_field, value: value, name_field: name_field)
    end

    def self.solr_name(field_name)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @param resources [Array<Object>]
    def self.update_index(resources: [])
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @param resource [Object] something that *might* have file_sets members.
    def self.update_index_for_file_sets_of(resource:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end
    # rubocop:enable Metrics/ParameterLists

    ##
    # @param resource [Object] a work, collection or file set
    # @return [Hash{String => String}] its visibility, and its embargo or lease while one is in force,
    #   under the column names import reads. An ended embargo or lease is left out, since import
    #   rejects a release date in the past; one that Hyrax has not yet released gives its after visibility.
    def self.visibility_values(resource:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    def self.policy_columns(policy, during:, date:, after:)
      { 'visibility' => policy.to_s,
        "visibility_during_#{policy}" => during,
        "#{policy == :embargo ? 'embargo_release' : 'lease_expiration'}_date" => date.to_date.iso8601,
        "visibility_after_#{policy}" => after }
    end
    private_class_method :policy_columns

    ##
    # @return [String] the name of the model class for the given resource/object.
    def self.model_name(resource:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @return [File or FileMetadata] the thumbnail file for the given resource
    def self.thumbnail_for(resource:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @input [Fileset or FileMetadata]
    # @return [File or FileMetadata] the original file
    def self.original_file(fileset:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # #input [Fileset or FileMetadata]
    # @return [String] the file name for the given fileset
    def self.filename_for(fileset:)
      raise NotImplementedError, "#{self}.#{__method__}"
    end

    ##
    # @api private
    #
    # These are the attributes that we assume all "work type" classes (e.g. the
    # given :klass) will have in addition to their specific attributes.
    #
    # @return [Array<Symbol>]
    # @see #permitted_attributes
    class_attribute :base_permitted_attributes,
                    default: %i[
                      admin_set_id
                      edit_groups
                      edit_users
                      id
                      read_groups
                      visibility
                      visibility_during_embargo
                      embargo_release_date
                      visibility_after_embargo
                      visibility_during_lease
                      lease_expiration_date
                      visibility_after_lease
                      work_members_attributes
                    ]

    # @return [Boolean]
    #
    # @example
    #   Bulkrax::ObjectFactory.transformation_removes_blank_hash_values = true
    #
    # @see #transform_attributes
    # @see https://github.com/samvera-labs/bulkrax/pull/708 For discussion concerning this feature
    # @see https://github.com/samvera-labs/bulkrax/wiki/Interacting-with-Metadata For documentation
    #      concerning default behavior.
    class_attribute :transformation_removes_blank_hash_values, default: false

    define_model_callbacks :save, :create
    attr_reader(
      :attributes,
      :importer_run_id,
      :klass,
      :object,
      :related_parents_parsed_mapping,
      :replace_files,
      :source_identifier_value,
      :update_files,
      :user,
      :work_identifier,
      :work_identifier_search_field
    )

    # rubocop:disable Metrics/ParameterLists
    def initialize(attributes:, source_identifier_value:, work_identifier:, work_identifier_search_field:, related_parents_parsed_mapping: nil, replace_files: false, user: nil, klass: nil, importer_run_id: nil, update_files: false)
      @attributes = ActiveSupport::HashWithIndifferentAccess.new(attributes)
      @replace_files = replace_files
      @update_files = update_files
      @user = user || User.batch_user
      @work_identifier = work_identifier
      @work_identifier_search_field = work_identifier_search_field
      @related_parents_parsed_mapping = related_parents_parsed_mapping
      @source_identifier_value = source_identifier_value
      @klass = klass || Bulkrax.default_work_type.constantize
      @importer_run_id = importer_run_id
    end
    # rubocop:enable Metrics/ParameterLists

    ##
    # NOTE: There has been a long-standing implementation where we might reset
    # the @update_files when we call #file_attributes.  As we refactor
    # towards extracting a class, this attr_writer preserves the behavior.
    #
    # Jeremy here, I think the behavior of setting the instance variable when
    # calling file_attributes is wrong, but now is not the time to untwine.
    attr_writer :update_files

    alias update_files? update_files

    # An ActiveFedora bug when there are many habtm <-> has_many associations
    # means they won't all get saved.
    # https://github.com/projecthydra/active_fedora/issues/874 9+ years later,
    # still open!
    def create
      attrs = transform_attributes
      @object = klass.new
      conditionally_set_reindex_extent
      run_callbacks :save do
        run_callbacks :create do
          if klass == Bulkrax.collection_model_class
            create_collection(attrs)
          elsif klass == Bulkrax.file_model_class
            create_file_set(attrs)
          else
            create_work(attrs)
          end
        end
      end

      apply_depositor_metadata
      log_created(object)
    end

    def delete(_user)
      raise NotImplementedError, "#{self.class}##{__method__}"
    end

    # An import may change only the records its user could change in the repository's own pages
    def authorize_record!(action, record, acting_user = user)
      acting_user ||= user
      return if record.nil? || self.class.permitted?(ability_for(acting_user), action, record)

      raise AccessDenied, "#{source_identifier_value}: #{acting_user} is not allowed to #{action} #{record.try(:id) || record}"
    end

    # A row naming members takes them into the record, so a later delete of the record would delete them
    def authorize_new_members!
      (Array(attributes[:member_ids]).compact_blank.map(&:to_s) - Array(object.try(:member_ids)).map(&:to_s)).uniq.each do |id|
        authorize_record!(:edit, id)
      end
    end

    # Hyrax's forms ask for deposit access to put a work in an admin set or collection, but not to keep it there
    def authorize_deposits!
      return unless Bulkrax.hyrax_loaded?

      (deposit_targets - current_placements).each do |id|
        next if self.class.permitted?(ability, :deposit, id)

        raise AccessDenied, "#{source_identifier_value}: #{user} is not allowed to deposit in #{id}"
      end
    end

    # Asks about the record itself, since Hyku's ability has no deposit rule for an id. A check
    # Hyrax can't make, such as for a record missing from the index or an admin set with no
    # permission template, refuses; an unavailable index raises, so the import retries.
    # Apps without Hyrax override this with their own rule.
    def self.permitted?(ability, action, record)
      record = find_or_nil(record.to_s) if record.is_a?(String) || (defined?(Valkyrie::ID) && record.is_a?(Valkyrie::ID))
      record.present? && ability.can?(action, record)
    rescue StandardError => e
      raise if search_index_unavailable?(e)
      Rails.logger.error("#{self}.permitted?: checking #{action} on #{record.try(:id) || record} failed: #{e.message}")
      false
    end

    def self.search_index_unavailable?(error)
      defined?(RSolr::Error::Http) && error.is_a?(RSolr::Error::Http)
    end

    # Hyrax's rules: deposit in a collection and read the record joining it, or edit both works
    def self.membership_actions(parent_is_collection)
      parent_is_collection ? %i[deposit read] : %i[edit edit]
    end

    # Hyrax's forms ask for no access to keep a membership a record already has
    def self.member_of?(parent:, child:)
      ids, member = parent.try(:collection?) ? [child.try(:member_of_collection_ids), parent.id] : [parent.try(:member_ids), child.id]
      Array(ids).map(&:to_s).include?(member.to_s)
    end

    def self.authorize_membership!(ability, parent:, child:)
      parent_action, child_action = membership_actions(parent.try(:collection?))
      [[parent_action, parent], [child_action, child]].each do |action, record|
        next if permitted?(ability, action, record)

        raise AccessDenied, "Not allowed to #{action} #{record.id}"
      end
    end

    def ability
      @ability ||= ::Ability.new(user)
    end

    def ability_for(acting_user)
      acting_user == user ? ability : ::Ability.new(acting_user)
    end

    ##
    # @api public
    #
    # @return [Object] when we've found the object by the entry's :id or by it's
    #         source_identifier
    # @return [NilClass] when we cannot find the object.
    def find
      self.class.record_of_row_model(find_by_id || search_by_identifier || nil,
                                     klass: klass, identifier: attributes[:id].presence || source_identifier_value)
    end

    ##
    # @return [Object] when we've found the object by the entry's :id
    # @return [FalseClass] when we cannot find the object.
    def find_by_id
      self.class.record_for_id(attributes[:id], klass: klass)
    end

    ##
    # @return [Object] either the one found in persistence or the one created
    #         via the run method.
    # @see .save!
    def find_or_create
      # Do we need to call save!   This was how we previously did this but it
      # seems odd that we'd not find it.  Also, why not simply call create.
      find || self.class.save!(object: run, user: @user)
    end

    def run
      arg_hash = { id: attributes[:id], name: 'UPDATE', klass: klass }

      @object = find
      authorize_record!(:edit, object)
      authorize_deposits! unless klass == Bulkrax.file_model_class
      authorize_new_members!
      if object
        conditionally_set_reindex_extent
        ActiveSupport::Notifications.instrument('import.importer', arg_hash) { update }
      else
        ActiveSupport::Notifications.instrument('import.importer', arg_hash.merge(name: 'CREATE')) { create }
      end
      yield(object) if block_given?
      object
    end

    def run!
      self.run
      # Create the error exception if the object is not validly saved for some
      # reason
      raise ObjectFactoryInterface::RecordInvalid, object if !object.persisted? || object.changed?
      object
    end

    ##
    # @return [FalseClass] when :source_identifier_value is blank or is not
    #         found via {.search_by_property} query.
    # @return [Object] when we have a source_identifier_value value and we can
    #         find it in the data store.
    def search_by_identifier
      self.class.record_for_source_identifier(
        source_identifier_value, klass: klass, search_field: work_identifier_search_field, name_field: work_identifier
      )
    end

    def update
      raise "Object doesn't exist" unless object
      conditionally_destroy_existing_files

      attrs = transform_attributes(update: true)
      run_callbacks :save do
        if klass == Bulkrax.collection_model_class
          update_collection(attrs)
        elsif klass == Bulkrax.file_model_class
          update_file_set(attrs)
        else
          update_work(attrs)
        end
      end
      apply_depositor_metadata
      log_updated(object)
    end

    def add_user_to_collection_permissions(*args)
      arguments = args.first
      self.class.add_user_to_collection_permissions(**arguments)
    end

    private

    def deposit_targets
      collections = Array(attributes[:member_of_collection_ids]) +
                    Array(attributes[:member_of_collections_attributes]&.values).map { |c| c[:id] }
      collections.unshift(attributes[:admin_set_id]) unless klass == Bulkrax.collection_model_class
      collections.compact_blank.map(&:to_s).uniq
    end

    def current_placements
      return [] unless object

      [object.try(:admin_set_id), *Array(object.try(:member_of_collection_ids))].compact.map(&:to_s)
    end

    def apply_depositor_metadata
      object.apply_depositor_metadata(@user) && object.save! if object.depositor.nil?
    end

    def clean_attrs(attrs)
      # avoid the "ArgumentError: Identifier must be a string of size > 0 in
      # order to be treeified" error when setting object.attributes
      attrs.delete('id') if attrs['id'].blank?
      attrs
    end

    def collection_type(attrs)
      return attrs if attrs['collection_type_gid'].present?

      attrs['collection_type_gid'] = Hyrax::CollectionType.find_or_create_default_collection_type.to_global_id.to_s
      attrs
    end

    def conditionally_set_reindex_extent
      return unless defined?(Hyrax::Adapters::NestingIndexAdapter)
      return unless object.respond_to?(:reindex_extent)
      object.reindex_extent = Hyrax::Adapters::NestingIndexAdapter::LIMITED_REINDEX
    end

    def conditionally_destroy_existing_files
      return unless @replace_files

      return if [Bulkrax.collection_model_class, Bulkrax.file_model_class].include?(klass)

      destroy_existing_files
    end

    # Regardless of what the Parser gives us, these are the properties we are
    # prepared to accept.
    def permitted_attributes
      bare = klass.properties.keys.map(&:to_sym) + base_permitted_attributes
      bare + nested_attributes_keys(bare)
    end

    # Permits `*_attributes` virtual keys when the corresponding bare property
    # is itself permitted. Field mappings declaring `nested_attributes: true`
    # (see Bulkrax::HasMatchers#set_parsed_object_data) emit data under keys
    # like `redirects_attributes`; without this, the slice in
    # #transform_attributes would drop them and downstream form populators
    # would receive nothing.
    def nested_attributes_keys(bare_permitted)
      bare_set = bare_permitted.map(&:to_sym).to_set
      attributes.keys.filter_map do |key|
        key_str = key.to_s
        next unless key_str.end_with?('_attributes')
        bare_name = key_str.sub(/_attributes\z/, '').to_sym
        key.to_sym if bare_set.include?(bare_name)
      end.uniq
    end

    # Return a copy of the given attributes, such that all values that are empty
    # or an array of all empty values are fully emptied.  (See implementation
    # details)
    #
    # @param attributes [Hash]
    # @return [Hash]
    #
    # @see https://github.com/emory-libraries/dlp-curate/issues/1973
    def remove_blank_hash_values(attributes)
      dupe = attributes.dup
      dupe.each do |key, values|
        if values.is_a?(Array) && values.all? { |value| value.is_a?(String) && value.empty? }
          dupe[key] = []
        elsif values.is_a?(String) && values.empty?
          dupe[key] = nil
        end
      end
      dupe
    end

    # Override if we need to map the attributes from the parser in
    # a way that is compatible with how the factory needs them.
    def transform_attributes(update: false)
      @transform_attributes = attributes.slice(*permitted_attributes)
      @transform_attributes.merge!(file_attributes(update_files?)) if with_files
      @transform_attributes = remove_blank_hash_values(@transform_attributes) if transformation_removes_blank_hash_values?
      update ? @transform_attributes.except(:id) : @transform_attributes
    end

    # update files is set, replace files is set or this is a create
    def with_files
      update_files || replace_files || !object
    end
  end
  # rubocop:enable Metrics/ClassLength
end
