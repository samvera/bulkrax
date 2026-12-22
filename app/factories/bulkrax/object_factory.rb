# frozen_string_literal: true

module Bulkrax
  # rubocop:disable Metrics/ClassLength
  class ObjectFactory < ObjectFactoryInterface
    include Bulkrax::FileFactory
    include Bulkrax::Lockable

    ##
    # @!group Class Method Interface

    ##
    # @note This does not save either object.  We need to do that in another
    #       loop.  Why?  Because we might be adding many items to the parent.
    def self.add_child_to_parent_work(parent:, child:)
      parent.ordered_members << child unless parent.ordered_members.to_a.include?(child)
      parent
    end

    def self.add_resource_to_collection(collection:, resource:, user:)
      collection.try(:reindex_extent=, Hyrax::Adapters::NestingIndexAdapter::LIMITED_REINDEX) if
        defined?(Hyrax::Adapters::NestingIndexAdapter)
      resource.member_of_collections << collection
      save!(resource: resource, user: user)
    end

    def self.update_index_for_file_sets_of(resource:)
      resource.file_sets.each(&:update_index) if resource.respond_to?(:file_sets)
    end

    def self.visibility_values(resource:)
      # hydra-access-controls counts an embargo as in force through its release day, which import rejects as not in the future
      embargo_in_force = resource.try(:under_embargo?) && resource.embargo_release_date.to_date.future?
      return policy_columns(:embargo, during: resource.visibility_during_embargo, date: resource.embargo_release_date, after: resource.visibility_after_embargo) if embargo_in_force
      return policy_columns(:lease, during: resource.visibility_during_lease, date: resource.lease_expiration_date, after: resource.visibility_after_lease) if resource.try(:active_lease?)
      # A lapsed embargo or lease that still holds the record at its during visibility (Hyrax's enforced?) has not been
      # released yet, and Hyrax will give the record its after visibility when it is
      return { 'visibility' => resource.visibility_after_embargo } if resource.try(:embargo_release_date).present? && resource.visibility == resource.visibility_during_embargo.to_s && resource.visibility_after_embargo.present?
      return { 'visibility' => resource.visibility_after_lease } if resource.try(:lease_expiration_date).present? && resource.visibility == resource.visibility_during_lease.to_s && resource.visibility_after_lease.present?

      { 'visibility' => resource.visibility }
    end

    ##
    # @return [String] the name of the model class for the given resource/object.
    def self.model_name(resource:)
      resource.has_model.first
    end

    ##
    # A thumbnail is linked to a work rather than the file set itself.
    # @return [File or FileMetadata] the thumbnail file for the given resource
    def self.thumbnail_for(resource:)
      return nil unless resource.respond_to?(:thumbnail)
      return resource.thumbnail if resource.thumbnail.present?
      return nil unless resource.respond_to?(:parent) && resource.parent.present?
      return nil unless resource.parent.respond_to?(:thumbnail)
      resource.parent.thumbnail
    end

    ##
    # @input [Fileset]
    # @return [File] the original file.
    def self.original_file(fileset:)
      fileset.try(:original_file)
    end

    ##
    # #input [Fileset or FileMetadata]
    # @return [String] the file name for the given fileset
    def self.filename_for(fileset:)
      file = original_file(fileset: fileset)
      file.file_name.first
    rescue NoMethodError
      nil
    end

    ##
    # @see Bulkrax::ObjectFactoryInterface
    def self.export_properties
      # TODO: Consider how this may or may not work for Valkyrie
      properties = Bulkrax.curation_concerns.map { |work| work.properties.keys }.flatten.uniq.sort
      properties.reject { |prop| Bulkrax.reserved_properties.include?(prop) }
    end

    def self.export_values(values)
      # ActiveTriples::Relation does not respond to #to_ary, so Array.wrap would not unwrap it
      values.is_a?(ActiveTriples::Relation) ? values.to_a : values
    end

    def self.export_value(value)
      value.is_a?(ActiveTriples::Resource) ? value.to_uri.to_s : value
    end

    #  Unused admin set included to support flexible contexts in the Valkyrie version
    def self.field_multi_value?(field:, model:, admin_set_id: nil) # rubocop:disable Lint/UnusedMethodArgument
      return false unless field_supported?(field: field, model: model)
      return false unless model.singleton_methods.include?(:properties)

      model&.properties&.[](field)&.[]("multiple")
    end

    def self.field_supported?(field:, model:, admin_set_id: nil) # rubocop:disable Lint/UnusedMethodArgument
      model.method_defined?(field) && model.properties[field].present?
    end

    def self.file_sets_for(resource:)
      return [] if resource.blank?
      return [resource] if resource.is_a?(Bulkrax.file_model_class)
      return [] unless resource.respond_to?(:file_sets)

      resource.file_sets
    end

    def self.works_holding(file_set:)
      file_set.in_works
    end

    ##
    #
    # @see Bulkrax::ObjectFactoryInterface
    def self.find(id)
      ActiveFedora::Base.find(id)
    rescue ActiveFedora::ObjectNotFoundError => e
      raise ObjectFactoryInterface::ObjectNotFoundError, e.message
    end

    def self.record_for_id(id, klass:)
      return false if id.blank?
      # Rails / Ruby upgrade, we moved from :exists? to :exist?  However we want to continue (for a
      # bit) to support older versions.
      method_name = klass.respond_to?(:exist?) ? :exist? : :exists?
      klass.find(id) if klass.send(method_name, id)
    rescue Valkyrie::Persistence::ObjectNotFoundError
      false
    end

    def self.find_or_create_default_admin_set
      # NOTE: Hyrax 5+ removed this method
      AdminSet.find_or_create_default_admin_set_id
    end

    def self.publish(**)
      return true
    end

    ##
    # @param value [String]
    # @param klass [Class, #where]
    # @param field [String, Symbol] A convenience parameter where we pass the
    #        same value to search_field and name_field.
    # @param search_field [String, Symbol] the Solr field name
    #        (e.g. "title_tesim")
    # @param name_field [String] the ActiveFedora::Base property name
    #        (e.g. "title")
    # @param verify_property [TrueClass] when true, verify that the given :klass
    #
    # @return [NilClass] when no object is found.
    # @return [ActiveFedora::Base] when a match is found, an instance of given
    #         :klass
    # rubocop:disable Metrics/ParameterLists
    #
    # @note HEY WE'RE USING THIS FOR A WINGS CUSTOM QUERY.  BE CAREFUL WITH
    #       REMOVING IT.
    #
    # @see # {Wings::CustomQueries::FindBySourceIdentifier#find_by_property_value}
    def self.search_by_property(value:, klass:, field: nil, search_field: nil, name_field: nil, verify_property: false)
      return nil unless klass.respond_to?(:where)
      # We're not going to try to match nil nor "".
      return if value.blank?
      return if verify_property && !klass.properties.keys.include?(search_field)

      search_field ||= field
      name_field ||= field
      raise "You must provide either (search_field AND name_field) OR field parameters" if search_field.nil? || name_field.nil?
      # NOTE: Query can return partial matches (something6 matches both
      # something6 and something68) so we need to weed out any that are not the
      # correct full match. But other items might be in the multivalued field,
      # so we have to go through them one at a time.
      #
      # A ssi field is string, so we're looking at exact matches.
      # A tesi field is text, so partial matches work.
      #
      # We need to wrap the result in an Array, else we might have a scalar that
      # will result again in partial matches.
      match = klass.where(search_field => value).detect do |m|
        # Don't use Array.wrap as we likely have an ActiveTriples::Relation
        # which defiantly claims to be an Array yet does not behave consistently
        # with an Array.  Hopefully the name_field is not a Date or Time object,
        # Because that too will be a mess.
        Array(m.send(name_field)).include?(value)
      end
      return match if match
    end
    # rubocop:enable Metrics/ParameterLists

    def self.query(q, **kwargs)
      ActiveFedora::SolrService.query(q, **kwargs)
    end

    def self.clean!
      super do
        ActiveFedora::Cleaner.clean!
      end
    end

    def self.solr_name(field_name)
      if defined?(Hyrax) && Hyrax.respond_to?(:config) && Hyrax.config.respond_to?(:index_field_mapper)
        Hyrax.config.index_field_mapper.solr_name(field_name)
      else
        ActiveFedora.index_field_mapper.solr_name(field_name)
      end
    end

    def self.ordered_file_sets_for(object)
      object&.ordered_members.to_a.select(&:file_set?)
    end

    def self.save!(resource:, **)
      resource.save!
    end

    def self.update_index(resources: [])
      Array(resources).each(&:update_index)
    end
    # @!endgroup Class Method Interface
    ##

    def delete(deleting_user)
      obj = find
      raise ObjectFactoryInterface::ObjectNotFoundError, "Object not found to delete" unless obj

      authorize_record!(:destroy, obj, deleting_user)
      remove_file_set_from_parent(obj) if klass == Bulkrax.file_model_class
      return if obj.destroy(eradicate: true)
      raise StandardError, "#{source_identifier_value}: #{obj.errors.full_messages.to_sentence.presence || 'not deleted'}"
    end

    private

    def remove_file_set_from_parent(file_set)
      parent = file_set.parent
      return unless parent.respond_to?(:ordered_members)

      om = parent.ordered_members.to_a
      om.delete(file_set)
      parent.ordered_members = om
      parent.save
    end

    # @param [Hash] attrs the attributes to put in the environment
    # @return [Hyrax::Actors::Environment]
    def environment(attrs)
      Hyrax::Actors::Environment.new(object, Ability.new(@user), attrs)
    end

    def work_actor
      Hyrax::CurationConcern.actor
    end

    def create_work(attrs)
      work_actor.create(environment(attrs))
    end

    def update_work(attrs)
      work_actor.update(environment(attrs))
    end

    def create_collection(attrs)
      attrs = clean_attrs(attrs)
      attrs = collection_type(attrs)
      object.attributes = attrs
      object.save!
    end

    def update_collection(attrs)
      object.attributes = attrs
      object.save!
    end

    # This method is heavily inspired by Hyrax's AttachFilesToWorkJob
    def create_file_set(attrs)
      _, work = find_record(attributes[related_parents_parsed_mapping].first, importer_run_id)
      authorize_record!(:edit, work)
      work_permissions = work.permissions.map(&:to_hash)
      attrs = clean_attrs(attrs)
      file_set_attrs = attrs.slice(*object.attributes.keys)
      object.assign_attributes(file_set_attrs)

      attrs['uploaded_files']&.each do |uploaded_file_id|
        uploaded_file = ::Hyrax::UploadedFile.find(uploaded_file_id)
        next if uploaded_file.file_set_uri.present?

        create_file_set_actor(attrs, work, work_permissions, uploaded_file)
      end
      attrs['remote_files']&.each do |remote_file|
        create_file_set_actor(attrs, work, work_permissions, nil, remote_file)
      end

      object.save!
    end

    def create_file_set_actor(attrs, work, work_permissions, uploaded_file, remote_file = nil)
      actor = ::Hyrax::Actors::FileSetActor.new(object, @user)
      uploaded_file&.update(file_set_uri: actor.file_set.uri)
      actor.file_set.permissions_attributes = work_permissions
      actor.create_metadata(attrs)
      actor.create_content(uploaded_file) if uploaded_file
      actor.attach_to_work(work, attrs)
      handle_remote_file(remote_file: remote_file, actor: actor) if remote_file
    end

    def update_file_set(attrs)
      work = row_parent_to_attach
      file_set_attrs = attrs.slice(*object.attributes.keys)
      actor = ::Hyrax::Actors::FileSetActor.new(object, @user)
      attrs['remote_files']&.each do |remote_file|
        handle_remote_file(remote_file: remote_file, actor: actor)
      end
      actor.update_metadata(file_set_attrs)
      attach_to_row_parent(actor, work, attrs) if work
    end

    # Raises before the update when another work holds the file set
    def row_parent_to_attach
      parent_reference = Array(attributes[related_parents_parsed_mapping]).first
      work = find_record(parent_reference, importer_run_id).last if parent_reference.present?
      return unless work && needs_attaching?(work)

      authorize_record!(:edit, work)
      work
    end

    def needs_attaching?(work)
      holders = self.class.works_holding(file_set: object)
      return false if holders.any? { |holder| holder.id == work.id }
      raise StandardError, "#{source_identifier_value}: this file set belongs to #{holders.first.id}; a file set can't belong to more than one work" if holders.any?

      true
    end

    # A row that stopped after Hyrax saved its file set and queued its file, but before attaching it,
    # left the file set without its work
    def attach_to_row_parent(actor, work, attrs)
      # Hyrax's actor locks the work but appends without checking membership, so two runs of the row at once
      # would both add the file set
      acquire_lock_for(object.id) do
        next unless needs_attaching?(work)

        # Gives the file set the work's visibility without saving it, and ignores a failed save of the work
        actor.attach_to_work(work, attrs)
        object.save! if object.changed?
        raise StandardError, "#{source_identifier_value}: could not attach this file set to #{work.id}" if needs_attaching?(work)
      end
    end

    def handle_remote_file(remote_file:, actor:)
      actor.file_set.label = remote_file['file_name']
      actor.file_set.import_url = remote_file['url']
      auth_header = remote_file.fetch('auth_header', {})

      ImportUrlJob.perform_now(actor.file_set, file_set_operation_for(user: @user), auth_header)
    end

    def file_set_operation_for(user:)
      Hyrax::Operation.create!(user: user,
                               operation_type: "Attach Remote File")
    end
  end
  # rubocop:enable Metrics/ClassLength
end
