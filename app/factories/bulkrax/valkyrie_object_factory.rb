# frozen_string_literal: true

module Bulkrax
  # rubocop:disable Metrics/ClassLength
  class ValkyrieObjectFactory < ObjectFactoryInterface
    class FileFactoryInnerWorkings < Bulkrax::FileFactory::InnerWorkings
      # A Valkyrie file set has no import_url to compare, so the checksum decides whether a
      # remote file changed (see ValkyrieObjectFactory#replace_original_file).
      def new_remote_files
        return super unless object.is_a?(Bulkrax.file_model_class) || replacing_files?
        return @new_remote_files if @new_remote_files

        remote_files = parsed_remote_files.select { |file| file[:url]&.match(URI::ABS_URI) }
        remote_files = remote_files.reject { |file| replaced?(file[:file_name], url: file[:url]) } if replacing_files?
        @new_remote_files = remote_files
      end

      def import_files
        return super unless replacing_files?

        replaced, uploaded = file_paths.partition { |path| replaced?(File.basename(path), path: path) }
        replaced_paths.concat(replaced)
        uploaded.map { |path| import_file(path) }.compact
      end

      # A row's thumbnail_url is imported as one more of its remote files
      def parsed_remote_files
        @parsed_remote_files_and_thumbnail ||= super + [parsed_thumbnail_url].compact
      end

      def replaced_paths
        @replaced_paths ||= []
      end

      # Applied by ValkyrieObjectFactory#update_work once the work's update succeeds
      def file_replacements
        @file_replacements ||= []
      end

      private

      def replacing_files?
        object.present? && !object.is_a?(Bulkrax.file_model_class) && object_factory.update_files?
      end

      def parsed_thumbnail_url
        value = attributes[:thumbnail_url]
        return HashWithIndifferentAccess.new(value) if value.is_a?(Hash)
        return unless value.is_a?(String) && value.present?

        # A signed or versioned URL keeps one name, so it still matches its file set
        HashWithIndifferentAccess.new(url: value, file_name: Bulkrax::Importer.uri_filename(value.split(/[?#]/, 2).first))
      end

      # Each of the work's file sets is replaced at most once, in the order the row lists its files.
      # A file set whose original file is not ingested yet has no name, so a same-named file is added.
      def replaced?(name, path: nil, url: nil)
        file_set = name.present? && file_sets_by_name[stored_name(name)]&.shift
        return false unless file_set

        file_replacements << { file_set: file_set, file_name: stored_name(name), path: path, url: url }
        true
      end

      def file_sets_by_name
        @file_sets_by_name ||= ordered_file_sets.group_by { |file_set| stored_name(object_factory.class.filename_for(fileset: file_set)) }
      end

      # An upload's file set takes the name CarrierWave stores it under, with spaces and punctuation replaced
      def stored_name(name)
        CarrierWave::SanitizedFile.new(tempfile: nil, filename: name).filename if name.present?
      end
    end

    # Customized create method for Valkyrie so that @object gets set
    def create
      reject_row_problems
      attrs = transform_attributes
      @object = klass.new
      conditionally_set_reindex_extent
      run_callbacks :save do
        run_callbacks :create do
          @object = if klass == Bulkrax.collection_model_class
                      create_collection(attrs)
                    elsif klass == Bulkrax.file_model_class
                      create_file_set(attrs)
                    else
                      create_work(attrs)
                    end
        end
      end

      apply_depositor_metadata
      log_created(@object)
    end

    # Customized update method for Valkyrie so that @object gets set
    def update
      raise "Object doesn't exist" unless object
      reject_row_problems
      conditionally_destroy_existing_files

      attrs = transform_attributes(update: true)
      run_callbacks :save do
        @object = if klass == Bulkrax.collection_model_class
                    update_collection(attrs)
                  elsif klass == Bulkrax.file_model_class
                    update_file_set(attrs)
                  else
                    update_work(attrs)
                  end
      end
      apply_depositor_metadata
      log_updated(@object)
    end

    # TODO: the following module needs revisiting for Valkyrie work.
    #       proposal is to create Bulkrax::ValkyrieFileFactory.
    include Bulkrax::FileFactory
    include Bulkrax::Lockable

    self.file_set_factory_inner_workings_class = Bulkrax::ValkyrieObjectFactory::FileFactoryInnerWorkings

    delegate :transactions, to: :class

    ##
    # When you want a different set of transactions you can change the
    # container.
    #
    # @note Within {Bulkrax::ValkyrieObjectFactory} there are several calls to
    #       transactions; so you'll need your container to register those
    #       transactions.
    def self.transactions
      @transactions || Hyrax::Transactions::Container
    end

    ##
    # @!group Class Method Interface

    # Hyrax 4 has no file set transaction, so a file set is built through its work
    def self.file_set_transaction?
      transactions.key?('change_set.update_file_set')
    end

    def self.file_sets_take_work_visibility?
      file_set_transaction?
    end

    def self.works_holding(file_set:)
      Hyrax.query_service.find_parents(resource: file_set).to_a
    end

    # The rows Hyrax's form and save step reject: see Hyrax::LeaseabilityBehavior#visibility_populator
    # and Hyrax::Transactions::Steps::Save#valid_future_date?. Hyrax 4's save step has no date check,
    # but a past date is rejected there too, since an embargo or lease that has already ended means
    # nothing. A collection's form takes only the visibilities in Hyrax's map, with no embargo or
    # lease, and Hyrax 4 does not apply a file set row's visibility.
    def self.visibility_problem(attributes, model:)
      return if Bulkrax.file_model_name?(model) && !file_set_transaction?

      attributes = attributes.with_indifferent_access
      visibility = attributes[:visibility].presence
      return if visibility.nil?
      return (:unknown_collection_visibility unless known_visibility?(visibility)) if Bulkrax.collection_model_name?(model)

      case visibility
      when 'embargo' then policy_problem(:embargo, attributes[:visibility_during_embargo], attributes[:embargo_release_date])
      when 'lease' then policy_problem(:lease, attributes[:visibility_during_lease], attributes[:lease_expiration_date])
      else :unknown_visibility unless known_visibility?(visibility)
      end
    end

    # A file set row makes one file set; a work row, or a file set row on Hyrax 4, makes one for each of its files
    def self.file_set_row_problem(file_count:)
      :more_than_one_file if file_set_transaction? && file_count > 1
    end

    def self.policy_problem(policy, visibility_during, date)
      return :"unknown_visibility_during_#{policy}" unless known_visibility?(visibility_during)
      return if date.blank?

      # The comparison Hyrax makes, which parses a date string or raises ArgumentError
      :"past_#{policy}_date" if date < Time.zone.now
    rescue ArgumentError
      :"invalid_#{policy}_date"
    end
    private_class_method :policy_problem

    def self.known_visibility?(visibility)
      Hyrax.config.visibility_map.visibilities.include?(visibility)
    end
    private_class_method :known_visibility?

    ##
    # When adding a child to a parent work, we save the parent.
    # Locking appears inconsistent, so we are finding the parent and
    # saving it with each child, but waiting until the end to reindex.
    # To do this we are bypassing the save! method defined below
    def self.add_child_to_parent_work(parent:, child:)
      parent = self.find(parent.id)
      return parent if parent.member_ids.include?(child.id)
      parent.member_ids += [child.id]
      # As Hyrax::WorkUploadsHandler#append_to_work does
      if child.try(:file_set?)
        parent.representative_id = child.id if parent.respond_to?(:representative_id) && parent.representative_id.blank?
        parent.thumbnail_id = child.id if parent.respond_to?(:thumbnail_id) && parent.thumbnail_id.blank?
      end
      Hyrax.persister.save(resource: parent)
    end

    ##
    # The resource added to a collection can be either a work or another collection.
    def self.add_resource_to_collection(collection:, resource:, user:)
      resource = self.find(resource.id)
      resource.member_of_collection_ids += [collection.id]
      save!(resource: resource, user: user)
    end

    def self.field_multi_value?(field:, model:, admin_set_id: nil)
      return false unless field_supported?(field: field, model: model, admin_set_id: admin_set_id)

      if model.respond_to?(:schema)
        schema = cached_schema_for(klass: model, admin_set_id: admin_set_id)
        dry_type = schema.key(field.to_sym)
        return true if dry_type.respond_to?(:primitive) && dry_type.primitive == Array

        false
      else
        Bulkrax::ObjectFactory.field_multi_value?(field: field, model: model)
      end
    end

    def self.visibility_values(resource:)
      embargo = Hyrax::EmbargoManager.new(resource: resource).embargo if resource.respond_to?(:embargo)
      # Newer Hyrax counts an embargo as in force through its release day, which import rejects as not in the future
      embargo_in_force = embargo&.active? && embargo.embargo_release_date.to_date.future?
      return policy_columns(:embargo, during: embargo.visibility_during_embargo, date: embargo.embargo_release_date, after: embargo.visibility_after_embargo) if embargo_in_force

      lease = Hyrax::LeaseManager.new(resource: resource).lease if resource.respond_to?(:lease)
      return policy_columns(:lease, during: lease.visibility_during_lease, date: lease.lease_expiration_date, after: lease.visibility_after_lease) if lease&.active?
      # A lapsed embargo or lease that still holds the record at its during visibility (Hyrax's enforced?) has not been
      # released yet, and Hyrax will give the record its after visibility when it is
      return { 'visibility' => embargo.visibility_after_embargo } if embargo&.embargo_release_date.present? && resource.visibility == embargo.visibility_during_embargo.to_s && embargo.visibility_after_embargo.present?
      return { 'visibility' => lease.visibility_after_lease } if lease&.lease_expiration_date.present? && resource.visibility == lease.visibility_during_lease.to_s && lease.visibility_after_lease.present?

      { 'visibility' => resource.visibility }
    end

    def self.field_supported?(field:, model:, admin_set_id: nil)
      if model.respond_to?(:schema)
        schema_properties(klass: model, admin_set_id: admin_set_id).include?(field)
      else
        # We *might* have a Fedora object, so we need to consider that approach as
        # well.
        Bulkrax::ObjectFactory.field_supported?(field: field, model: model)
      end
    end

    def self.file_sets_for(resource:)
      return [] if resource.blank?
      return [resource] if resource.is_a?(Bulkrax.file_model_class)

      Hyrax.query_service.custom_queries.find_child_file_sets(resource: resource)
    end

    def self.find(id)
      Hyrax.query_service.find_by(id: id)
      # Because Hyrax is not a hard dependency, we need to transform the Hyrax exception into a
      # common exception so that callers can handle a generalize exception.
    rescue Hyrax::ObjectNotFoundError, Valkyrie::Persistence::ObjectNotFoundError => e
      raise ObjectFactoryInterface::ObjectNotFoundError, e.message
    end

    # Neither lookup is limited to the row's model, so a record of another
    # model is reported rather than updated as if it were the row's.
    def self.record_of_row_model(record, klass:, identifier:)
      return record if record.nil? || record_of_model?(record, klass)

      raise ObjectFactoryInterface::ModelMismatchError.new(identifier: identifier, existing_model: record.class, model: klass)
    end

    def self.record_for_id(id, klass:) # rubocop:disable Lint/UnusedMethodArgument
      return false if id.blank?

      find(id)
    end

    def self.record_of_model?(record, klass)
      config = Bulkrax.config
      twin = config.file_model_name?(klass.to_s) ? config.file_set_twin_for(klass) : config.curation_concern_twin_for(klass)
      config.model_names_for(klass, twin: twin).include?(record.class.to_s)
    end
    private_class_method :record_of_model?

    def self.find_or_create_default_admin_set
      Hyrax::AdminSetCreateService.find_or_create_default_admin_set
    end

    def self.solr_name(field_name)
      # It's a bit unclear what this should be if we can't rely on Hyrax.
      raise NotImplementedError, "#{self}.#{__method__}" unless defined?(Hyrax)
      Hyrax.config.index_field_mapper.solr_name(field_name)
    end

    def self.publish(event:, **kwargs)
      # It's a bit unclear what this should be if we can't rely on Hyrax.
      raise NotImplementedError, "#{self}.#{__method__}" unless defined?(Hyrax)
      Hyrax.publisher.publish(event, **kwargs)
    end

    def self.query(q, **kwargs)
      # Someone could choose ActiveFedora::SolrService.  But I think we're
      # assuming Valkyrie is specifcally working for Hyrax.  Someone could make
      # another object factory.
      raise NotImplementedError, "#{self}.#{__method__}" unless defined?(Hyrax)
      Hyrax::SolrService.query(q, **kwargs)
    end

    def self.save!(resource:, user:)
      if defined?(Hyrax)
        result = Hyrax.persister.save(resource: resource)
        raise Valkyrie::Persistence::ObjectNotFoundError unless result
        Hyrax.index_adapter.save(resource: result)
        if result.collection?
          self.publish(event: 'collection.metadata.updated', collection: result, user: user)
        else
          self.publish(event: 'object.metadata.updated', object: result, user: user)
        end
      else
        resource.save!
      end
      resource
    end

    def self.update_index(resources:)
      Array(resources).each do |resource|
        Hyrax.index_adapter.save(resource: resource)
      end
    end

    def self.update_index_for_file_sets_of(resource:)
      file_sets = Hyrax.query_service.custom_queries.find_child_file_sets(resource: resource)
      update_index(resources: file_sets)
    end

    ##
    # If we always want the valkyrized resource name, even for unmigrated objects, we can
    # simply use resource.model_name.name. At this point, we are differentiating
    # to help identify items which have been migrated to Valkyrie vs those which have not.
    #
    # @return [String] the name of the model class for the given resource/object.
    def self.model_name(resource:)
      resource.class.to_s
    end

    ##
    # @return [File or FileMetadata] the thumbnail file for the given resource
    def self.thumbnail_for(resource:)
      # recursive call to parent if resource is a fileset - we want the work's thumbnail
      return thumbnail_for(resource: resource&.parent) if resource.is_a?(Bulkrax.file_model_class)

      return nil unless resource.respond_to?(:thumbnail_id) && resource.thumbnail_id.present?
      Bulkrax.object_factory.find(resource.thumbnail_id.to_s)
    rescue Bulkrax::ObjectFactoryInterface::ObjectNotFoundError
      nil
    end

    ##
    # @input [Fileset or FileMetadata]
    # @return [FileMetadata] the original file
    def self.original_file(fileset:)
      return fileset if fileset.is_a?(Hyrax::FileMetadata)
      return fileset.try(:original_file) if fileset.respond_to?(:original_file) || !fileset.is_a?(Hyrax::FileSet)
      # Hyrax 4's file set has no #original_file
      Hyrax.custom_queries.find_original_file(file_set: fileset)
    rescue Valkyrie::Persistence::ObjectNotFoundError
      nil
    end

    ##
    # #input [Fileset or FileMetadata]
    # @return [String] the file name for the given fileset
    def self.filename_for(fileset:)
      file = original_file(fileset: fileset)
      return nil unless file
      file.original_filename
    rescue NoMethodError
      nil
    end

    ##
    # @param value [String]
    # @param klass [Class, #where]
    # @param field [String, Symbol] A convenience parameter where we pass the
    #        same value to search_field and name_field.
    # @param name_field [String] the ActiveFedora::Base property name
    #        (e.g. "title")
    # @return [NilClass] when no object is found.
    # @return [Valkyrie::Resource] when a match is found, an instance of given
    #         :klass
    # rubocop:disable Metrics/ParameterLists
    def self.search_by_property(value:, field: nil, name_field: nil, search_field:, **)
      name_field ||= field
      raise "Expected named_field or field got nil" if name_field.blank?
      return if value.blank?
      # Return nil or a single object.
      Hyrax.query_service.custom_queries.find_by_property_value(property: name_field, value: value, search_field: search_field)
    end
    # rubocop:enable Metrics/ParameterLists

    def self.true_false_fields(klass:, admin_set_id: nil)
      true_false_fields_of(resource_form_for(klass.new, admin_set_id))
    end

    def self.true_false_fields_of(form)
      definitions = form.class.definitions
      definitions.keys.select do |name|
        type = definitions[name][:type]
        type.respond_to?(:primitive?) && type.primitive?(true) && type.primitive?(false) && !type.primitive?('')
      end
    end

    # Hyrax 5.3 and later take the admin set that a flexible metadata schema
    # depends on; Hyrax 5.0 to 5.2 take the resource alone, and Hyrax 4 takes it
    # as a positional argument.
    def self.resource_form_for(object, admin_set_id)
      parameters = Hyrax::Forms::ResourceForm.method(:for).parameters
      if parameters.any? { |type, name| name == :admin_set_id || type == :keyrest }
        Hyrax::Forms::ResourceForm.for(resource: object, admin_set_id: admin_set_id)
      elsif parameters.include?([:key, :resource])
        Hyrax::Forms::ResourceForm.for(resource: object)
      else
        Hyrax::Forms::ResourceForm.for(object)
      end
    end

    ##
    # Retrieve schema property names for a model, respecting admin set contexts
    # when using flexible metadata. Delegates context resolution to Hyrax so
    # Bulkrax does not need to know about HYRAX_FLEXIBLE or contexts.
    #
    # @param klass [Class] the model class
    # @param admin_set_id [String, nil] admin set used to resolve contexts
    # @return [Array<String>]
    def self.schema_properties(klass:, admin_set_id: nil)
      entry = schema_cache_entry(klass: klass, admin_set_id: admin_set_id)
      entry[:properties] ||= entry[:schema].map { |k| k.name.to_s }.freeze
    end

    ##
    # Returns the schema for a model, memoized per (tenant, klass, admin_set_id)
    # for the current request or job only, so a new metadata profile or a
    # change to an admin set's contexts is picked up without a restart.
    # Delegates to +Hyrax.schema_for+ when available so that context-gated
    # properties are included without Bulkrax knowing about flexibility internals.
    #
    # @param klass [Class]
    # @param admin_set_id [String, nil]
    # @return [Dry::Types::Hash]
    def self.cached_schema_for(klass:, admin_set_id: nil)
      schema_cache_entry(klass: klass, admin_set_id: admin_set_id)[:schema]
    end

    def self.schema_cache_entry(klass:, admin_set_id:)
      tenant = defined?(Apartment::Tenant) ? Apartment::Tenant.current : 'single'
      Bulkrax::Current.schema_cache ||= {}
      Bulkrax::Current.schema_cache[[tenant, klass, admin_set_id]] ||= { schema: resolve_schema(klass: klass, admin_set_id: admin_set_id) }
    end
    private_class_method :schema_cache_entry

    def self.resolve_schema(klass:, admin_set_id:)
      if admin_set_id.present? && defined?(Hyrax) && Hyrax.respond_to?(:schema_for)
        Hyrax.schema_for(klass: klass, admin_set_id: admin_set_id)
      else
        klass.new.singleton_class.schema || klass.schema
      end
    end
    private_class_method :resolve_schema

    def self.ordered_file_sets_for(object)
      return [] if object.blank?

      Hyrax.custom_queries.find_child_file_sets(resource: object)
    end

    def delete(user)
      obj = find
      raise ObjectFactoryInterface::ObjectNotFoundError, "Object not found to delete" unless obj

      return destroy_file_set(obj, user) if obj.file_set?
      return destroy_with_relations(obj, user) if obj.collection?

      destroy_work(obj, user)
    end

    def run!
      run
      # reload the object
      object = find
      return object if object&.persisted?

      raise(ObjectFactoryInterface::RecordInvalid, object)
    end

    private

    def apply_depositor_metadata
      return if @object.depositor.present?

      @object.depositor = @user.email
      object = Hyrax.persister.save(resource: @object)
      Hyrax.publisher.publish("object.metadata.updated", object: object, user: @user)
      object
    end

    def conditionall_apply_depositor_metadata
      # We handle this in transactions
      nil
    end

    def conditionally_set_reindex_extent
      # Valkyrie does not concern itself with the reindex extent; no nesting
      # indexers here!
      nil
    end

    # Fails the row before anything is saved, with the message guided validation gives it
    def reject_row_problems
      problem = self.class.visibility_problem(attributes, model: klass.to_s)
      raise StandardError, "#{source_identifier_value}: #{VisibilityProblem.message(problem, attributes)}" if problem
      return unless klass == Bulkrax.file_model_class

      # Every file prep_fileset_content uploads becomes a file set
      file_count = (Array.wrap(attributes[:file]) + Array.wrap(attributes[:remote_files]) + Array.wrap(attributes[:thumbnail_url])).count(&:present?)
      problem = self.class.file_set_row_problem(file_count: file_count)
      raise StandardError, "#{source_identifier_value}: #{I18n.t("#{CsvRow::FileSetFiles::SCOPE}.#{problem}.message", value: file_count)}" if problem
    end

    def create_file_set(attrs)
      attrs = HashWithIndifferentAccess.new(attrs)
      parent_object = find_record(attributes[related_parents_parsed_mapping].first, importer_run_id).last
      return create_file_set_through_work(parent_object, attrs) unless self.class.file_set_transaction?

      uploaded_files, = prep_fileset_content(attrs)
      uploaded_files.map { |upload| build_file_set(parent_object, upload, attrs) }.last
    end

    # Hyrax 4 has no file set transaction, so the file set is built through its work, by Hyrax's upload handler
    def create_file_set_through_work(parent_object, attrs)
      perform_transaction_for(object: parent_object, attrs: {}) do
        fs_attrs = attrs.merge(attributes).symbolize_keys
        uploaded_files, = prep_fileset_content(attrs)
        transactions['change_set.update_work']
          .with_step_args(
            'work_resource.add_file_sets' => { uploaded_files: uploaded_files, file_set_params: [fs_attrs] },
            'work_resource.save_acl' => { permissions_params: [attrs.try('visibility') || 'open'].compact }
          )
      end
    end

    # Starts from its work's permissions, so a visibility on the row applies on top of them,
    # in the order Hyrax::WorkUploadsHandler applies them.
    def build_file_set(parent, upload, attrs)
      # Locked before anything is saved, as Hyrax::WorkUploadsHandler#attach does, so a lock that can't be taken leaves no file set
      acquire_lock_for(parent.id) do
        # Read again under the lock: preparing the files, such as downloading them, takes time
        parent = self.class.find(parent.id)
        @object = Bulkrax.file_model_class.new(file_set_attributes(upload))
        assign_attributes_form_leaves_out(object, attrs)
        object.permission_manager.acl.permissions = parent.permission_manager.acl.permissions
        # A blank title or visibility would replace the file name and the work's visibility
        form_attrs = attrs.reject { |key, value| %w[title visibility].include?(key.to_s) && Array(value).all?(&:blank?) }
        file_set = perform_transaction_for(object: object, attrs: form_attrs) { transactions['change_set.update_file_set'] }
        upload.add_file_set!(file_set)
        file_set = inherit_work_visibility(parent, file_set) unless form_attrs.key?(:visibility)
        attach_to_work(parent, file_set, upload)
        file_set
      end
    end

    # The form keeps only the fields it defines, and an app's file set form, such as Hyrax's stock one,
    # may leave out properties the file set has. Those are set on the file set itself.
    def assign_attributes_form_leaves_out(file_set, attrs)
      form_fields = resource_form_for(file_set, form_admin_set_id(attrs)).class.definitions.keys
      managed = Valkyrie::Resource.reserved_attributes + %i[file_ids embargo_id lease_id]
      # transform_attributes turns based_near into the form's based_near_attributes
      locations = attrs[:based_near_attributes]&.values&.map { |location| location['id'] }
      attrs = attrs.merge(based_near: locations) if locations
      attrs.merge(work_identifier => source_identifier_value).each do |key, value|
        next if managed.include?(key.to_sym) || form_fields.include?(key.to_s) || !file_set.class.schema.key?(key.to_sym)
        # transform_attributes gives a row without a title a blank one, which would replace the file name or the stored title
        next if key.to_s == 'title' && Array(value).all?(&:blank?)

        # Added to, not replaced, since the file set may already have other alternate ids
        value = (file_set.alternate_ids + Array(value)).uniq(&:to_s) if key.to_s == 'alternate_ids'
        file_set.public_send("#{key}=", value)
      end
    end

    # Mirrors Hyrax::WorkUploadsHandler#file_set_args
    def file_set_attributes(upload)
      # A reloaded upload's uploader has no filename; its stored file does
      filename = upload.uploader.filename || upload.file.file&.filename
      { depositor: upload.user.user_key,
        creator: [upload.user.user_key],
        date_uploaded: upload.created_at,
        date_modified: Hyrax::TimeService.time_in_utc,
        label: filename,
        title: [filename] }
    end

    # Gives the file set its work's embargo or lease too, as
    # Hyrax::ResourceVisibilityPropagator does for a work's file sets
    def inherit_work_visibility(parent, file_set)
      file_set.visibility = parent.visibility
      Hyrax::EmbargoManager.new(resource: parent).copy_embargo_to(target: file_set)
      Hyrax::LeaseManager.new(resource: parent).copy_lease_to(target: file_set)
      file_set.permission_manager.acl.save
      Hyrax.persister.save(resource: file_set)
    end

    # Mirrors Hyrax::WorkUploadsHandler#attach for one file set
    def attach_to_work(parent, file_set, upload)
      work = self.class.add_child_to_parent_work(parent: parent, child: file_set)
      Hyrax.publisher.publish('object.metadata.updated', object: work, user: upload.user)
      ValkyrieIngestJob.perform_later(upload)
      Hyrax.publisher.publish('file.set.attached', file_set: file_set, user: upload.user)
    end

    def create_work(attrs)
      # NOTE: We do not add relationships here; that is part of the create relationships job.
      attrs = HashWithIndifferentAccess.new(attrs)
      perform_transaction_for(object: object, attrs: attrs) do
        uploaded_files, file_set_params = prep_fileset_content(attrs)
        transactions["change_set.create_work"]
          .with_step_args(
            'work_resource.add_file_sets' => { uploaded_files: uploaded_files, file_set_params: file_set_params },
            "change_set.set_user_as_depositor" => { user: @user },
            "work_resource.change_depositor" => { user: @user },
            'work_resource.save_acl' => { permissions_params: [attrs.try('visibility') || 'open'].compact }
          )
      end
    end

    ## Prepare fileset data in the required format for creating or updating a work
    # TODO: Determine why attrs is different from attributes?
    # TODO: Disabled s3 until we get additional details
    def prep_fileset_content(attrs)
      # remote_files, the row's thumbnail_url among them [Array < { url:, file_name:, * }]
      all_remote_files = attrs["remote_files"] || []
      # combine local & remote files [Array < Hash &/or String]
      # Uploads are paired with these by position, and a file that replaced a file set's file has no upload.
      # FileFactory#upload_ids set attributes[:file] to the same paths replaced_paths holds.
      all_local_files = Array(self.attributes['file']).dup
      file_set_factory_inner_workings.replaced_paths.each do |path|
        index = all_local_files.index(path)
        raise StandardError, "#{path} was replaced but isn't among the row's files" unless index
        all_local_files.delete_at(index)
      end
      all_files = all_local_files + all_remote_files

      # collect all uploaded files [Array < Hyrax::UploadedFile]
      uploaded_local = uploaded_local_files(uploaded_files: attrs[:uploaded_files])
      uploaded_remote = uploaded_remote_files(remote_files: all_remote_files)
      # uploaded_s3 = uploaded_s3_files(remote_files: attrs[:remote_files])
      uploaded_files = uploaded_local + uploaded_remote

      # add in other attributes
      file_set_params = file_set_params_for(uploads: uploaded_files, files: all_files)
      # return data for filesets
      [uploaded_files, file_set_params]
    end

    # formats file info and facilitates additional custom file_set attributes
    # To have the additional attributes appear on the file_set, they must be:
    # - included in the file_set_metadata.yaml
    # - overridden in file_set_args from Hyrax::WorkUploadsHandler
    # @param uploads [Array < Hyrax::UploadedFile]
    # @param files [Array < Hash or String]
    # @return [Array < Hash]
    def file_set_params_for(uploads:, files:)
      # remove url, file_name and paths from attributes
      additional_attributes = files.map do |f|
        case f
        when String
          {}
        else
          temp = f.reject { |key, _| key.to_s == 'url' || key.to_s == 'file_name' }
          temp['import_url'] = f['url']
          temp
        end
      end

      file_attrs = []
      uploads.each_with_index do |f, index|
        file_attrs << { uploaded_file_id: f["id"].to_s, filename: files[index]["file_name"] }.merge(additional_attributes[index])
      end
      file_attrs.compact.uniq
    end

    def create_collection(attrs)
      # TODO: Handle Collection Type
      #
      # NOTE: We do not add relationships here; that is part of the create
      # relationships job.
      perform_transaction_for(object: object, attrs: attrs) do
        transactions['change_set.create_collection']
          .with_step_args(
            'change_set.set_user_as_depositor' => { user: @user },
            'collection_resource.apply_collection_type_permissions' => { user: @user }
          )
      end
    end

    ##
    # @param object [Valkyrie::Resource]
    # @param attrs [Valkyrie::Resource]
    # @return [Valkyrie::Resource] when we successfully processed the
    #         transaction (e.g. the transaction's data was valid according to
    #         the derived form)
    #
    # @yield the returned value of the yielded block should be a
    #        {Hyrax::Transactions::Transaction}.  We yield because the we first
    #        want to check if the attributes are valid.  And if so, then process
    #        the transaction, which is something that could trigger expensive
    #        operations.  Put another way, don't do something expensive if the
    #        data is invalid.
    #
    # TODO What do we return when the calculated form fails?
    # @raise [StandardError] when there was a failure calling the translation.
    def perform_transaction_for(object:, attrs:)
      form = resource_form_for(object, form_admin_set_id(attrs)).prepopulate!
      carry_pending_permissions(object, form.model)
      attrs = true_false_values(form, attrs)

      # TODO: Handle validations
      form.validate(attrs)

      transaction = yield

      result = transaction.call(form)

      result.value_or do
        msg = result.failure[0].to_s
        msg += " - #{result.failure[1].full_messages.join(',')}" if result.failure[1].respond_to?(:full_messages)
        raise StandardError, msg, result.trace
      end
    end

    # Hyrax builds a flexible resource's form on a copy of it, which lacks permissions set in memory
    def carry_pending_permissions(object, model)
      return if model.equal?(object) || !object.respond_to?(:permission_manager)

      acl = object.permission_manager.acl
      model.permission_manager.acl.permissions = acl.permissions if acl.pending_changes?
    end

    def resource_form_for(object, admin_set_id)
      self.class.resource_form_for(object, admin_set_id)
    end

    # The form reads a true/false cell its own way and raises for an empty one, so these
    # cells are read as Bulkrax::TrueFalse reads them, and one that is neither fails the row
    def true_false_values(form, attrs)
      fields = self.class.true_false_fields_of(form)
      attrs.each_with_object(attrs.dup) do |(key, value), cast|
        next unless fields.include?(key.to_s)

        cast[key] = Bulkrax::TrueFalse.cast(Array.wrap(value).first)
        raise StandardError, "#{key}: \"#{value}\" is neither true nor false" if cast[key].nil?
      end
    end

    def form_admin_set_id(attrs)
      attrs[:admin_set_id] || attrs['admin_set_id'] || attributes[:admin_set_id] || attributes['admin_set_id']
    end

    ##
    # We accept attributes based on the model schema. Passes the admin set ID
    # so that context-restricted properties are included in the permitted list.
    #
    # @return [Array<Symbols>]
    def permitted_attributes
      @permitted_attributes ||= begin
        bare = base_permitted_attributes + if klass.respond_to?(:schema)
                                             admin_set_id = attributes[:admin_set_id] || attributes['admin_set_id']
                                             Bulkrax::ValkyrieObjectFactory.schema_properties(klass: klass, admin_set_id: admin_set_id).map(&:to_sym)
                                           else
                                             klass.properties.keys.map(&:to_sym)
                                           end
        (bare + nested_attributes_keys(bare)).uniq
      end
    end

    def update_work(attrs)
      attrs = HashWithIndifferentAccess.new(attrs)
      # Every download first and every replacement last, so a failed download or update leaves the files as they were
      replacements = file_set_factory_inner_workings.file_replacements.map { |file| file.merge(path: file[:path] || download_file(file[:url])) }
      work = perform_transaction_for(object: object, attrs: attrs) do
        uploaded_files, file_set_params = prep_fileset_content(attrs)
        transactions["change_set.update_work"]
          .with_step_args(
            'work_resource.add_file_sets' => { uploaded_files: uploaded_files, file_set_params: file_set_params },
            'work_resource.save_acl' => { permissions_params: [attrs.try('visibility') || 'open'].compact }
          )
      end
      # A failure partway leaves the earlier files replaced; a rerun skips those as unchanged and finishes the rest
      replacements.each { |file| replace_original_file(file[:file_set], file[:path], file[:file_name]) }
      work
    end

    def update_collection(attrs)
      # NOTE: We do not add relationships here; that is part of the create
      # relationships job.
      perform_transaction_for(object: object, attrs: attrs) do
        transactions['change_set.update_collection']
      end
    end

    def update_file_set(attrs)
      attrs = HashWithIndifferentAccess.new(attrs)
      remote_files = Array(attrs[:remote_files])
      raise StandardError, "#{source_identifier_value} lists #{remote_files.size} remote files; a file set takes one" if remote_files.size > 1

      parent = row_parent_to_attach(object)
      # Download before saving, so a failed download leaves the file set as it was
      path = download_file(remote_files.first[:url]) if remote_files.any?
      fs_attrs = attrs.merge(attributes).symbolize_keys
      assign_attributes_form_leaves_out(object, fs_attrs)
      file_set = perform_transaction_for(object: object, attrs: fs_attrs) do
        transactions['change_set.update_file_set']
      end
      file_set = replace_original_file(file_set, path, remote_files.first[:file_name]) if path
      parent ? attach_to_row_parent(file_set, parent, attrs) : file_set
    end

    # Raises before the update when another work holds the file set
    def row_parent_to_attach(file_set)
      parent_reference = Array(attributes[related_parents_parsed_mapping]).first
      parent = find_record(parent_reference, importer_run_id).last if parent_reference.present?
      parent if parent && needs_attaching?(file_set, parent)
    end

    # A row that stopped after saving its file set but before attaching it left the file set without its
    # work, and without its file, since the ingest is queued only once the file set is attached
    def attach_to_row_parent(file_set, parent, attrs)
      # Prepared before the lock, as create does: a download can outlast it
      upload = upload_for_missing_file(file_set, attrs)
      acquire_lock_for(parent.id) do
        # The query cache would otherwise give the work as read before the lock, losing another job's members
        ActiveRecord::Base.uncached do
          unless needs_attaching?(file_set, parent)
            upload&.destroy
            next
          end

          parent = self.class.find(parent.id)
          file_set = inherit_work_visibility(parent, file_set) if Array(attrs[:visibility]).all?(&:blank?)
          upload&.add_file_set!(file_set)
          upload ? attach_to_work(parent, file_set, upload) : attach_without_upload(parent, file_set)
        end
      end
      file_set
    end

    def needs_attaching?(file_set, parent)
      holders = self.class.works_holding(file_set: file_set)
      return false if holders.any? { |work| work.id == parent.id }
      raise StandardError, "#{source_identifier_value}: this file set belongs to #{holders.first.id}; a file set can't belong to more than one work" if holders.any?

      true
    end

    def upload_for_missing_file(file_set, attrs)
      remote_files = file_set_factory_inner_workings.parsed_remote_files
      return if file_set.original_file_id.present? || [attributes['file'], remote_files].all?(&:blank?)

      # A run that updates files has already uploaded the row's file
      local_uploads = attrs[:uploaded_files].presence || (attributes['file'].present? ? file_set_factory_inner_workings.upload_ids : [])
      uploaded_files, = prep_fileset_content(attrs.merge(uploaded_files: local_uploads, remote_files: remote_files))
      uploaded_files.last
    end

    # The parts of #attach_to_work that don't need an upload
    def attach_without_upload(parent, file_set)
      work = self.class.add_child_to_parent_work(parent: parent, child: file_set)
      Hyrax.publisher.publish('object.metadata.updated', object: work, user: @user)
      Hyrax.publisher.publish('file.set.attached', file_set: file_set, user: @user)
    end

    # Replace the file set's original file with the downloaded one, and drop the old original and the
    # derivatives made from it. Storage without versions adds a second original on upload, and a file
    # set's original is whichever one is found first.
    # @return [Hyrax::FileSet]
    def replace_original_file(file_set, path, file_name)
      previous = self.class.original_file(fileset: file_set)
      return file_set if previous && unchanged_file?(previous, path)

      stale = Hyrax.custom_queries.find_files(file_set: file_set).select { |file| derivative?(file) }
      # Before the upload, so the derivative jobs it starts cannot lose their output to the cleanup
      Hyrax::FileSetDerivativesService.new(file_set).cleanup_derivatives
      File.open(path) { |io| Hyrax::ValkyrieUpload.file(io: io, filename: file_name, file_set: file_set, user: @user) }
      file_set = Hyrax.query_service.find_by(id: file_set.id)
      # With versions, the upload became a new version of the same original, which stays
      stale << previous if previous && original_files(file_set).size > 1
      detach_files(file_set, stale)
    end

    # The checksum characterization records (MD5), or a SHA1 such as a migrated original may carry
    def unchanged_file?(file_metadata, path)
      (Array(file_metadata.checksum).map(&:to_s) & [Digest::MD5.file(path).hexdigest, Digest::SHA1.file(path).hexdigest]).any?
    end

    # The uses Hyrax saves generated derivatives under: thumbnails, extracted text, and audio/video service files
    def derivative?(file_metadata)
      uses = ::Valkyrie::Vocab::PCDMUse
      # Hyrax 4 names a file's use type
      file_uses = file_metadata.respond_to?(:pcdm_use) ? file_metadata.pcdm_use : file_metadata.type
      (Array(file_uses) & [uses.ThumbnailImage, uses.ExtractedText, uses.ServiceFile]).any?
    end

    def original_files(file_set)
      Hyrax.custom_queries.find_many_file_metadata_by_use(resource: file_set, use: Hyrax::FileMetadata::Use::ORIGINAL_FILE).to_a
    end

    def detach_files(file_set, files)
      return file_set if files.empty?

      ids = files.map { |file| file.id.to_s }
      file_set.file_ids = file_set.file_ids.reject { |id| ids.include?(id.to_s) }
      Hyrax.persister.save(resource: file_set).tap do |saved|
        Hyrax.index_adapter.save(resource: saved)
        kept = Hyrax.custom_queries.find_files(file_set: saved).map { |file| file.file_identifier.to_s }
        files.each { |file| kept.include?(file.file_identifier.to_s) ? delete_file_record(file) : destroy_file(file) }
      end
    end

    def destroy_file(file)
      return transactions['file_metadata.destroy'].call(file).value! if transactions.key?('file_metadata.destroy')

      # Hyrax 4 has no transaction for this, so the steps Hyrax 5's runs
      delete_file_record(file)
      Valkyrie::StorageAdapter.delete(id: file.file_identifier) if file.file_identifier.present?
    end

    # Disk storage keys a file by its name, so a same-named upload overwrote the old bytes in place
    # and only the record goes
    def delete_file_record(file)
      Hyrax.persister.delete(resource: file)
      Hyrax.publisher.publish('file.metadata.deleted', metadata: file)
    end

    def uploaded_local_files(uploaded_files: [])
      Array.wrap(uploaded_files).map do |file_id|
        Hyrax::UploadedFile.find(file_id)
      end
    end

    def uploaded_s3_files(remote_files: [])
      return [] if remote_files.blank?

      s3_bucket_name = ENV.fetch("STAGING_AREA_S3_BUCKET", "comet-staging-area-#{Rails.env}")
      s3_bucket = Rails.application.config.staging_area_s3_connection
                       .directories.get(s3_bucket_name)

      remote_files.map { |r| r["url"] }.map do |key|
        s3_bucket.files.get(key)
      end.compact
    end

    def uploaded_remote_files(remote_files: [])
      remote_files.map do |r|
        file_path = download_file(r["url"])
        next unless file_path
        create_uploaded_file(file_path, r["file_name"])
      end.compact
    end

    def download_file(url)
      require 'open-uri'
      require 'tempfile'

      begin
        file = Tempfile.new
        file.binmode
        file.write(URI.open(url).read)
        file.close
        # Hold the Tempfile, or garbage collection can delete it before the path is read
        (@downloads ||= []) << file
        file.path
      rescue => e
        raise "Failed to download file from #{url}: #{e.message}"
      end
    end

    def create_uploaded_file(file_path, file_name)
      file = File.open(file_path)
      # The download has a temporary name; the stored file takes the remote file's, which ingest
      # gives the file set as its label
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: file_name.presence || File.basename(file_path))
      uploaded_file = Hyrax::UploadedFile.create(file: upload, user: @user, filename: file_name)
      file.close
      uploaded_file
    rescue => e
      raise "Failed to create Hyrax::UploadedFile for #{file_name}: #{e.message}"
    end

    # Hyrax's own delete, giving the user to every step that takes one, including steps other gems add.
    # A step given an argument it doesn't take raises.
    def destroy_transaction_for(obj, user, without: [])
      name = if obj.file_set?
               'file_set.destroy'
             elsif obj.collection?
               'collection_resource.destroy'
             else
               'work_resource.destroy'
             end
      transaction = transactions[name].dup
      transaction.steps -= without
      steps_taking_user = transaction.steps.select { |step| takes_user?(transaction.container[step]) }
      transaction.with_step_args(**steps_taking_user.index_with { { user: user } })
    end

    # A Proc's or Method's own call method reports only a rest parameter, not the keywords it declares. A decorator
    # passing **options through to super is looked past, to the call it decorates.
    def takes_user?(step)
      callable = step.is_a?(Proc) || step.is_a?(Method) ? step : step.method(:call)
      loop do
        parameters = callable.parameters
        return true if parameters.any? { |type, param| param == :user && %i[key keyreq].include?(type) }
        return false unless parameters.any? { |type, _| type == :keyrest }
        return true unless callable.respond_to?(:super_method) && callable.super_method

        callable = callable.super_method
      end
    end

    # Hyrax 4's work delete leaves its file sets to a listener that skips Hyrax's file set delete. Hyrax 5's deletes
    # them under the work's lock, which a work with many file sets outlasts (Hyrax never renews it), letting another
    # job save the deleted work back; so they go first, outside that lock, once the work has left its parents, whose
    # locks can time out. Hyrax 5.4's own work delete, failing partway, unlinks the file sets it deleted; so does
    # this, for a failure anywhere after they go.
    def destroy_work(work, user)
      remove_from_relations(work, user)
      existing_members(work).select(&:file_set?).each { |file_set| destroy_child_file_set(file_set, work, user) }
      destroy_with_relations(work, user)
    rescue StandardError => e
      unlink_missing_members_after(e, work.id, user)
      raise
    end

    # The original failure is the one raised, even when the work's lock can't be taken again for the repair
    def unlink_missing_members_after(error, work_id, user)
      acquire_lock_for(work_id.to_s) { unlink_missing_members(work_id, user) }
    rescue StandardError => repair_error
      Rails.logger.error("Could not unlink deleted file sets from #{work_id} after #{error.class}: #{repair_error.message}")
    end

    def destroy_with_relations(obj, user)
      remove_from_relations(obj, user)
      # Another delete may be unlinking this record under its lock, and its save would bring the record back to Solr
      acquire_lock_for(obj.id.to_s) do
        obj = self.class.find(obj.id)
        # The work still lists the file sets deleted without leaving it, and Hyrax's delete would look them up
        obj.member_ids = existing_members(obj).map(&:id) unless obj.collection?
        destroy_transaction_for(obj, user).call(obj).value!
      end
    end

    def unlink_missing_members(work_id, user)
      work = Hyrax.query_service.find_by(id: work_id)
      member_ids = work.member_ids.map(&:to_s)
      missing_ids = member_ids - existing_members(work).map { |member| member.id.to_s }
      return if missing_ids.empty?

      work.member_ids = member_ids - missing_ids
      work.rendering_ids = work.rendering_ids.reject { |id| missing_ids.include?(id.to_s) } if work.respond_to?(:rendering_ids)
      work.representative_id = nil if missing_ids.include?(work.representative_id.to_s)
      work.thumbnail_id = nil if missing_ids.include?(work.thumbnail_id.to_s)
      Hyrax.publisher.publish('object.metadata.updated', object: Hyrax.persister.save(resource: work), user: user)
    rescue Valkyrie::Persistence::ObjectNotFoundError
      nil
    end

    # A delete that failed partway leaves its work listing deleted file sets, which find_members raises on in some adapters
    def existing_members(work)
      Hyrax.query_service.find_many_by_ids(ids: work.member_ids)
    end

    def destroy_file_set(file_set, user)
      parent_ids = hyrax_locks_file_set_parents? ? [] : parent_ids_of(file_set)
      with_locks_on(parent_ids) { destroy_transaction_for(file_set, user).call(file_set).value! }
    end

    # Hyrax with LockedWorkSaver locks each parent work itself while removing a file set from it. Its locks
    # can't be taken twice, so holding them around that would make it wait for ours to expire.
    def hyrax_locks_file_set_parents?
      defined?(Hyrax::LockedWorkSaver).present?
    end

    # A file set only in the work being deleted is not removed from it first, as Hyrax 5.4's own work delete
    # does: saving the work just before deleting it would only reindex it and queue events for a deleted
    # record. A file set also in another work is deleted as a file set row is, so the other work drops it.
    def destroy_child_file_set(file_set, work, user)
      return destroy_file_set(file_set, user) unless parent_ids_of(file_set) == [work.id.to_s]

      destroy_transaction_for(file_set, user, without: ['file_set.remove_from_work']).call(file_set).value!
    end

    # Unless hyrax_locks_file_set_parents?, Hyrax saves a file set's parent work without a lock, so two
    # deletes in one import could each save a stale copy of it. Locked in id order, so they can't deadlock.
    def parent_ids_of(obj)
      Hyrax.query_service.find_parents(resource: obj).map { |parent| parent.id.to_s }.uniq.sort
    end

    def with_locks_on(ids, &block)
      return yield if ids.empty?

      acquire_lock_for(ids.first) { with_locks_on(ids.drop(1), &block) }
    end

    # Hyrax 5 saves a deleted work's parent works (without LockedWorkSaver; Hyrax 4 leaves them listing it)
    # and a deleted collection's members (on every Hyrax) without a lock, and a large delete outlasts a lock
    # held around all of it. So each one is locked and read again on its own first, as CreateRelationshipsJob
    # adds members, leaving Hyrax's delete nothing to save. One deleted meanwhile is skipped. These locks are
    # taken one at a time, never while holding another, so they can't deadlock.
    def remove_from_relations(obj, user)
      related = if obj.collection?
                  Hyrax.custom_queries.find_members_of(collection: obj)
                else
                  Hyrax.query_service.find_parents(resource: obj)
                end
      related.each do |record|
        acquire_lock_for(record.id.to_s) do
          record = self.class.find_or_nil(record.id)
          next unless record

          if obj.collection?
            record.member_of_collection_ids -= [obj.id]
          else
            record.member_ids -= [obj.id]
          end
          self.class.save!(resource: record, user: user)
        end
      end
    end

    # @Override Destroy existing files with Hyrax::Transactions
    def destroy_existing_files(object: @object)
      destroyed_ids = []
      Hyrax.custom_queries.find_child_file_sets(resource: object).each do |fs|
        transactions["file_set.destroy"]
          .with_step_args("file_set.remove_from_work" => { user: @user },
                          "file_set.delete" => { user: @user })
          .call(fs)
          .value!
        destroyed_ids << fs.id
      end
      return if destroyed_ids.empty?

      object.member_ids -= destroyed_ids
      object.rendering_ids = []
      object.representative_id = nil
      object.thumbnail_id = nil
    end

    def transform_attributes(update: false)
      attrs = super.merge(alternate_ids: [source_identifier_value])
                   .symbolize_keys

      attrs[:title] = [] if attrs[:title].blank?
      attrs = convert_based_near_to_attributes(attrs)
      attrs
    end

    # Hyrax's ResourceForm strips the plain `based_near` key during validation
    # (BasedNearFieldBehavior#deserialize calls params.except('based_near')).
    # Values must be passed as `based_near_attributes` — a numbered hash of
    # { "0" => { "id" => uri, "_destroy" => "false" } } — so the populator
    # can set them. Hyrax accepts any valid URI; note that only GeoNames URIs
    # will resolve to a display label via LocationService.
    def convert_based_near_to_attributes(attrs)
      values = Array.wrap(attrs.delete(:based_near)).reject(&:blank?)
      return attrs if values.empty?

      invalid = values.reject { |v| v.to_s.match?(::URI::DEFAULT_PARSER.make_regexp) }
      if invalid.any?
        raise ::StandardError, "Invalid value(s) for location (based_near): #{invalid.join(', ')}. " \
                               "Values must be valid URIs (e.g. http://sws.geonames.org/5128581/)."
      end

      attrs[:based_near_attributes] = values.each_with_index.to_h do |uri, i|
        [i.to_s, { "id" => uri.to_s, "_destroy" => "false" }]
      end
      attrs
    end
  end
  # rubocop:enable Metrics/ClassLength
end
