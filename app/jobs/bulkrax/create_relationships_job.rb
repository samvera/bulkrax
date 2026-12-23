# frozen_string_literal: true

module Bulkrax
  ##
  # Responsible for creating parent-child relationships between Works and Collections.
  #
  # Handles three kinds of relationships:
  # - Work to Collection
  # - Collection to Collection
  # - Work to Work
  #
  # These can be established from either side of the relationship (i.e. from parent to child or from child to parent).
  # This job only creates one relationship at a time. If a record needs multiple parents or children or both, individual
  # jobs should be run for each of those relationships.
  #
  # NOTE: In the context of this job, "record" is used to generically refer
  #       to either an instance of a Work or an instance of a Collection.
  # NOTE: In the context of this job, "identifier" is used to generically refer
  #       to either a record's ID or an Bulkrax::Entry's source_identifier.
  # Please override with your own job for custom/non-hyrax applications
  # set Bulkrax config variable :relationship_job to your custom class
  class CreateRelationshipsJob < ApplicationJob # rubocop:disable Metrics/ClassLength
    ##
    # @api public
    # @since v5.0.1
    #
    # Once we've created the relationships, should we then index the works's file_sets to ensure
    # that we have the proper indexed values.  This can help set things like `is_page_of_ssim` for
    # IIIF manifest and search results of file sets.
    #
    # @note As of v5.0.1 the default behavior is to not perform this.  That preserves past
    #       implementations.  However, we might determine that we want to change the default
    #       behavior.  Which would likely mean a major version change.
    #
    # @example
    #   # In config/initializers/bulkrax.rb
    #   Bulkrax::CreateRelationshipsJob.update_child_records_works_file_sets = true
    #
    # @see https://github.com/scientist-softserv/louisville-hyku/commit/128a9ef
    class_attribute :update_child_records_works_file_sets, default: false
    class_attribute :max_failure_count, default: 6
    # The size of bulkrax_pending_relationships.status_message on databases
    # that enforce string limits, such as MySQL.
    STATUS_MESSAGE_LIMIT = 255

    include DynamicRecordLookup
    # It's not certain that Hyrax's lock works, so resources are also reloaded before they are updated
    include Bulkrax::Lockable

    queue_as Bulkrax.config.ingest_queue_name

    attr_accessor :user, :importer_run, :errors, :importer_run_id, :ability, :number_of_successes, :number_of_failures
    ##
    # @param parent_identifier [String] Work/Collection ID or Bulkrax::Entry source_identifiers
    # @param importer_run [Bulkrax::ImporterRun] current importer run (needed to properly update counters)
    #
    # The entry_identifier is used to lookup the @base_entry for the job (a.k.a. the entry the job was called from).
    # The @base_entry defines the context of the relationship (e.g. "this entry (@base_entry) should have a parent").
    # Whether the @base_entry is the parent or the child in the relationship is determined by the presence of a
    # parent_identifier or child_identifier param. For example, if a parent_identifier is passed, we know @base_entry
    # is the child in the relationship, and vice versa if a child_identifier is passed.
    #
    # rubocop:disable Metrics/MethodLength
    def perform(parent_identifier:, importer_run_id: nil, run_user: nil, failure_count: 0) # rubocop:disable Metrics/AbcSize
      @importer_run_id = importer_run_id
      @importer_run = Bulkrax::ImporterRun.find(@importer_run_id) if @importer_run_id
      @user = run_user || importer_run&.user
      @ability = Ability.new(@user)

      @number_of_successes = 0
      @number_of_failures = 0
      @errors = []
      @refusals = []
      @parent_record_members_added = false
      @parent_record_reindex_only = false
      @last_attempt = failure_count + 1 >= max_failure_count

      parent_entry, parent_record = find_record(parent_identifier, @importer_run_id)
      if parent_record
        # Works and collections are different breeds of animals:
        # - works know both their children (file_sets and child works) in member_ids
        # - works and collections know their parents (collections) in member_of_collection_ids
        # We need to handle the two differently by locking the records appropriately to avoid race condition errors.
        begin
          if Bulkrax.collection_model_class && parent_record.is_a?(Bulkrax.collection_model_class)
            process_parent_as_collection(parent_record: parent_record, parent_identifier: parent_identifier)
          else
            process_parent_as_work(parent_record: parent_record, parent_identifier: parent_identifier)
          end
        rescue Lockable::RecordLockedError => e
          @number_of_failures += 1
          @errors << e
        end
      else
        @number_of_failures = 1
        @errors = ["Parent record #{parent_identifier} not yet available for creating relationships with children records."]
      end

      fail_refused_relationships(parent_entry) if @refusals.present?
      if @errors.present?
        failure_count += 1
        # Waiting on a lock isn't a failure until the retries run out
        parent_entry&.set_status_info(@errors.last, importer_run) unless failure_count < max_failure_count && @errors.all?(Lockable::RecordLockedError)

        if failure_count < max_failure_count
          reschedule(
            parent_identifier: parent_identifier,
            importer_run_id: @importer_run_id,
            run_user: @user,
            failure_count: failure_count
          )
          recount_if_failures_counted
        else
          fail_relationships(parent_identifier)
        end
        return @errors # stop current job from continuing to run after rescheduling
      else
        # rubocop:disable Rails/SkipsModelValidations
        ImporterRun.update_counters(@importer_run_id, processed_relationships: @number_of_successes)
        # rubocop:enable Rails/SkipsModelValidations
        recount_if_failures_counted
      end
    end
    # rubocop:enable Metrics/MethodLength

    private

    # When the parent is a collection, we save the relationship on each child.
    # The parent does not need to be saved, as the relationship is stored on the child.
    # but we do reindex the parent after all the children are added.
    # rubocop:disable Layout/RescueEnsureAlignment
    def process_parent_as_collection(parent_record:, parent_identifier:)
      ActiveRecord::Base.uncached do
        Bulkrax::PendingRelationship.where(parent_id: parent_identifier, importer_run_id: @importer_run_id)
                                    .ordered.find_each do |rel|
          raise "#{rel} needs a child to create relationship" if rel.child_id.nil?
          raise "#{rel} needs a parent to create relationship" if rel.parent_id.nil?
          add_to_collection(relationship: rel, parent_record: parent_record, ability: ability)
          @number_of_successes += 1
        rescue => e
          record_relationship_error(rel, e)
        end
      end
      # if collection members were added, we reindex the collection
      # The collection members have already saved the relationships
      # To index the parent, we want to make sure we have the latest version of the parent,
      # because another job may have updated it in the meantime.
      return unless @parent_record_members_added
      reloaded_parent = Bulkrax.object_factory.find(parent_record.id)
      Bulkrax.object_factory.update_index(resources: [reloaded_parent])
      Bulkrax.object_factory.publish(event: 'object.membership.updated', object: reloaded_parent, user: @user)
    end
    # rubocop:enable Layout/RescueEnsureAlignment

    # When the parent is a work, we save the relationship on the parent.
    # We prefer to save all of the member relationships and then save the parent once. Concurrent
    # jobs may be trying to save the parent at the same time, so we need to lock the parent
    # record while we are adding the children to it.
    # However the locking appears to not be working so as a workaround we will save each member as we go,
    # but only index the parent once at the end.
    # rubocop:disable Layout/RescueEnsureAlignment
    def process_parent_as_work(parent_record:, parent_identifier:)
      conditionally_acquire_lock_for(parent_record.id.to_s) do
        ActiveRecord::Base.uncached do
          Bulkrax::PendingRelationship.where(parent_id: parent_identifier, importer_run_id: @importer_run_id)
                                      .ordered.find_each do |rel|
            raise "#{rel} needs a child to create relationship" if rel.child_id.nil?
            raise "#{rel} needs a parent to create relationship" if rel.parent_id.nil?
            # depending on the object factory, we may not save the actual parent record, so we update it here
            # after each relationship to ensure that we don't lose the membership.
            parent_record = add_to_work(relationship: rel, parent_record: parent_record, ability: ability)
            self.number_of_successes += 1
          rescue => e
            record_relationship_error(rel, e)
          end
        end

        # save record if members were added and update the index.
        # For valkyrie, we should only need to reindex, but for active fedora, both the save
        # and the reindex are needed to ensure the relationships are properly persisted.
        if @parent_record_members_added
          Bulkrax.object_factory.save!(resource: parent_record, user: @user)
          reloaded_parent = Bulkrax.object_factory.find(parent_record.id)
          Bulkrax.object_factory.update_index(resources: [reloaded_parent])
          Bulkrax.object_factory.publish(event: 'object.membership.updated', object: reloaded_parent, user: @user)
        elsif @parent_record_reindex_only
          Bulkrax.object_factory.update_index(resources: [Bulkrax.object_factory.find(parent_record.id)])
        end
      end
    end
    # rubocop:enable Layout/RescueEnsureAlignment

    # NOTE: the child changes are saved in the object factory.
    def add_to_collection(relationship:, parent_record:, ability:)
      ActiveRecord::Base.uncached do
        _child_entry, child_record = find_record(relationship.child_id, @importer_run_id)
        raise child_not_found(relationship) unless child_record
        raise "Cannot add child collection (ID=#{relationship.child_id}) to parent work (ID=#{relationship.parent_id})" if child_record.collection? && parent_record.work?
        # Asks nothing and saves nothing; the reindex repairs an earlier attempt that saved but failed to index
        if Bulkrax.object_factory.member_of?(parent: parent_record, child: child_record)
          Bulkrax.object_factory.update_index(resources: [child_record])
          return relationship.destroy
        end

        Bulkrax.object_factory.authorize_membership!(ability, parent: parent_record, child: child_record)
        # It is important to lock the child records as they are the ones being saved.
        # However, locking doesn't seem to be working so we will reload the child record before saving.
        # This is a workaround for the fact that the lock manager doesn't seem to be working.
        conditionally_acquire_lock_for(child_record.id.to_s) do
          Bulkrax.object_factory.add_resource_to_collection(
            collection: parent_record,
            resource: child_record,
            user: @user
          )
        end
        relationship.destroy
        @parent_record_members_added = true
      end
    end

    # NOTE: we only update the parent's member_ids and prefer to not save the parent until all children are added.
    # However, the locking appears to be working so as a workaround we will save each member as we go.
    # This is a workaround for the fact that the lock manager doesn't seem to be working.
    # To avoid having to reload the parent, we return the updated parent to the calling method.
    def add_to_work(relationship:, parent_record:, ability:)
      _child_entry, child_record = find_record(relationship.child_id, @importer_run_id)
      raise child_not_found(relationship) unless child_record
      raise "Cannot add child collection (ID=#{relationship.child_id}) to parent work (ID=#{relationship.parent_id})" if child_record.collection? && parent_record.work?
      if Bulkrax.object_factory.member_of?(parent: parent_record, child: child_record)
        @parent_record_reindex_only = true
        Bulkrax.object_factory.update_index_for_file_sets_of(resource: child_record) if update_child_records_works_file_sets?
        relationship.destroy
        return parent_record
      end

      Bulkrax.object_factory.authorize_membership!(ability, parent: parent_record, child: child_record)
      updated_parent = Bulkrax.object_factory.add_child_to_parent_work(
        parent: parent_record,
        child: child_record
      )
      # default is false for this... do not typically need to index file sets of child records
      Bulkrax.object_factory.update_index_for_file_sets_of(resource: child_record) if update_child_records_works_file_sets?
      relationship.destroy
      @parent_record_members_added = true

      updated_parent
    end

    # A refusal won't change on a retry, so it fails the relationship at once
    def record_relationship_error(relationship, error)
      refused = error.is_a?(AccessDenied)
      relationship.update(status_message: error.message.truncate(STATUS_MESSAGE_LIMIT)) if @last_attempt || refused
      @number_of_failures += 1
      (refused ? @refusals : @errors) << error
    end

    def fail_refused_relationships(parent_entry)
      parent_entry&.set_status_info(@refusals.last, importer_run)
      record_relationship_failures
    end

    def child_not_found(relationship)
      "Child record #{relationship.child_id} could not be found for parent #{relationship.parent_id}"
    end

    # Only the last attempt records errors on relationships, so a relationship
    # that is no longer Pending failed for good and one that links on a retry
    # is never reported. A missing parent leaves its relationships untried, so
    # they get the parent's error here.
    def fail_relationships(parent_identifier)
      relationships = Bulkrax::PendingRelationship.where(parent_id: parent_identifier, importer_run_id: @importer_run_id)
      # rubocop:disable Rails/SkipsModelValidations
      relationships.pending.update_all(status_message: @errors.last.to_s.truncate(STATUS_MESSAGE_LIMIT))
      # rubocop:enable Rails/SkipsModelValidations
      record_relationship_failures
    end

    # Counts failed relationships from their rows rather than adding to the
    # counter, because a later run of this job may fail or link the same ones.
    # The run's row stays locked through the importer status, as it does in the
    # import jobs, so jobs finishing together count and record in turn.
    def record_relationship_failures
      return unless @importer_run_id

      ImporterRun.transaction do
        failed = ImporterRun.lock.find(@importer_run_id).pending_relationships.where.not(status_message: 'Pending').count
        # rubocop:disable Rails/SkipsModelValidations
        ImporterRun.where(id: @importer_run_id).update_all(failed_relationships: failed)
        # rubocop:enable Rails/SkipsModelValidations
        record_importer_status
      end
    end

    # Linking a relationship that any run of this job failed must clear it,
    # even when this attempt loaded it while it was still Pending. The counter
    # is read under the run's lock, so a run of this job that is recording a
    # failure finishes first.
    def recount_if_failures_counted
      return unless @importer_run_id && @number_of_successes.positive?

      ImporterRun.transaction do
        record_relationship_failures if ImporterRun.lock.find(@importer_run_id).failed_relationships.to_i.positive?
      end
    end

    # A chain from an earlier run must not set the status of a newer one.
    def record_importer_status
      importer = importer_run&.importer
      return unless importer && importer.last_run == importer_run

      importer.current_run = importer_run
      importer.record_status
    end

    def reschedule(**kargs)
      wait = @errors&.all?(Lockable::RecordLockedError) ? Lockable.retry_wait(kargs[:failure_count]) : 10.minutes
      CreateRelationshipsJob.set(wait: wait).perform_later(**kargs)
    end
  end
end
