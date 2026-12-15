# frozen_string_literal: true

module Bulkrax
  class Importer < ApplicationRecord # rubocop:disable Metrics/ClassLength
    include Bulkrax::ImporterExporterBehavior
    include Bulkrax::StatusInfo

    if Rails.version < '7.1'
      serialize :parser_fields, JSON
      serialize :field_mapping, JSON
    else
      serialize :parser_fields, coder: JSON
      serialize :field_mapping, coder: JSON
    end

    belongs_to :user
    has_many :importer_runs, dependent: :destroy
    has_many :entries, as: :importerexporter, dependent: :destroy

    validates :name, presence: true
    validates :admin_set_id, presence: true if Bulkrax.hyrax_loaded?
    validates :parser_klass, presence: true

    delegate :create_parent_child_relationships, :valid_import?, :write_errored_entries_file, :visibility, to: :parser

    after_save :set_last_imported_at_from_importer_run
    after_save :set_next_import_at_from_importer_run

    # Saved as parser_fields['file_style'] in English whatever the interface language, because
    # importers.js binds to the radio ids simple_form derives from these values
    FILE_STYLES = {
      upload: 'Upload a File',
      server_path: 'Specify a Path on the Server',
      cloud: 'Add Cloud File',
      existing_entries: 'Existing Entries'
    }.freeze

    attr_accessor :only_updates, :corrected_entries, :file_style, :file
    attr_writer :current_run

    def self.safe_uri_filename(uri)
      r = Faraday.head(uri.to_s)
      return CGI.parse(r.headers['content-disposition'])["filename"][0].delete("\"")
    rescue
      uri_filename(uri)
    end

    # The name the end of the URL gives, without requesting it
    def self.uri_filename(uri)
      filename = File.basename(uri.to_s)
      filename.delete!('/')
      filename.presence || SecureRandom.uuid
    end

    def status
      if self.validate_only
        'Validated'
      else
        super
      end
    end

    def record_status
      importer_run = ImporterRun.find(current_run.id) # make sure fresh
      return if importer_run.enqueued_records.positive? # still processing
      # A run finishing after a newer one started leaves the status to the newer run. The status is still recorded
      # against its own run, in case a newer run starts before it is written.
      return unless importer_run.id == importer_runs.maximum(:id)
      return if parse_failed?(importer_run) # a parse failure outranks the records that finished
      if importer_run.failed_records.positive? || failed_relationships?(importer_run)
        if importer_run.invalid_records.present?
          e = Bulkrax::ImportFailed.new('Failed with Invalid Records', importer_run.invalid_records.split("\n"))
          importer_run.importer.set_status_info(e, importer_run)
        else
          importer_run.importer.set_status_info('Complete (with failures)', importer_run)
        end
      else
        importer_run.importer.set_status_info('Complete', importer_run)
      end
    end

    # An earlier run's parse failure can be recorded after the newest run's statuses, so read the newest run's own
    def current_status
      last_status_of(last_run)
    end

    def parse_failed?(importer_run)
      last_status_of(importer_run)&.status_message == 'Failed'
    end

    # A relationship that links is deleted, so any row no longer Pending failed.
    # The failed_relationships counter is not used: runs from older releases
    # counted retries that later linked.
    def failed_relationships?(importer_run)
      importer_run.pending_relationships.where.not(status_message: 'Pending').exists?
    end

    # If field_mapping is empty, setup a default based on the export_properties
    def mapping
      # rubocop:disable Style/IfUnlessModifier
      @mapping ||= if self.field_mapping.blank? || self.field_mapping == [{}]
                     if parser.import_fields.present? || self.field_mapping == [{}]
                       default_field_mapping
                     end
                   else
                     default_field_mapping.merge(self.field_mapping)
                   end

      # rubocop:enable Style/IfUnlessModifier
    end

    def default_field_mapping
      return self.field_mapping if parser.import_fields.nil?

      ActiveSupport::HashWithIndifferentAccess.new(
        parser.import_fields.reject(&:nil?).map do |m|
          Bulkrax.default_field_mapping.call(m)
        end.inject(:merge)
      )
    end

    def parser_fields
      self[:parser_fields] || {}
    end

    def self.frequency_enums
      # these duration values use ISO 8601 Durations (https://en.wikipedia.org/wiki/ISO_8601#Durations)
      # TLDR; all durations are prefixed with 'P' and the parts are a number with the type of duration.
      # i.e. P1Y2M3W4DT5H6M7S == 1 Year, 2 Months, 3 Weeks, 4 Days, 5 Hours, 6 Minutes, 7 Seconds
      [['Daily', 'P1D'], ['Monthly', 'P1M'], ['Yearly', 'P1Y'], ['Once (on save)', 'PT0S']]
    end

    def frequency=(frequency)
      self[:frequency] = ISO8601::Duration.new(frequency).to_s
    end

    def frequency
      f = self[:frequency] || "PT0S"
      ISO8601::Duration.new(f)
    end

    def schedulable?
      frequency.to_seconds != 0
    end

    def current_run(skip_counts: false)
      return @current_run if @current_run.present?

      @current_run = self.importer_runs.create!
      return @current_run if file? && zip?
      return @current_run if skip_counts

      entry_counts = {
        total_work_entries: self.limit || parser.works_total,
        total_collection_entries: parser.collections_total,
        total_file_set_entries: parser.file_sets_total
      }
      @current_run.update!(entry_counts)

      @current_run
    end

    # The run #current_run started, without starting one: #current_run saves the run before counting the
    # entries, so it is set even when counting fails
    def started_run
      @current_run
    end

    def last_run
      @last_run ||= self.importer_runs.last
    end

    def failed_entries?
      entries.failed.any?
    end

    def failed_statuses
      @failed_statuses ||= Bulkrax::Status.latest_by_statusable
                                          .includes(:statusable)
                                          .where('bulkrax_statuses.statusable_id IN (?) AND bulkrax_statuses.statusable_type = ? AND status_message = ?', self.entries.pluck(:id), 'Bulkrax::Entry', 'Failed')
    end

    def failed_messages
      failed_statuses.each_with_object({}) do |e, i|
        i[e.error_message] ||= []
        i[e.error_message] << e.id
      end
    end

    def completed_statuses
      @completed_statuses ||= Bulkrax::Status.latest_by_statusable
                                             .includes(:statusable)
                                             .where('bulkrax_statuses.statusable_id IN (?) AND bulkrax_statuses.statusable_type = ? AND status_message = ?', self.entries.pluck(:id), 'Bulkrax::Entry', 'Complete')
    end

    def seen
      @seen ||= {}
    end

    def import_file_path
      self.parser_fields['import_file_path']
    end

    def original_file?
      import_file_path && File.exist?(import_file_path)
    end

    def original_file
      import_file_path if original_file?
    end

    # Returns all available original files (CSV and ZIP if present)
    # @return [Array<Hash>] Array of hashes with :path and :name keys
    def original_files
      files = []

      if import_file_path && File.exist?(import_file_path)
        files << {
          path: import_file_path,
          name: File.basename(import_file_path),
          type: :csv
        }
      end

      if parser_fields['attachments_zip_path'] && File.exist?(parser_fields['attachments_zip_path'])
        files << {
          path: parser_fields['attachments_zip_path'],
          name: File.basename(parser_fields['attachments_zip_path']),
          type: :zip
        }
      end

      files
    end

    def replace_files
      self.parser_fields['replace_files']
    end

    def update_files
      self.parser_fields['update_files']
    end

    def remove_and_rerun
      self.parser_fields['remove_and_rerun']
    end

    def metadata_only?
      parser.parser_fields['metadata_only'] == true
    end

    def existing_entries?
      parser.parser_fields['file_style']&.include?(FILE_STYLES[:existing_entries])
    end

    def import_works
      import_objects(['work'])
    end

    def import_collections
      import_objects(['collection'])
    end

    def import_file_sets
      import_objects(['file_set'])
    end

    def import_relationships
      import_objects(['relationship'])
    end

    DEFAULT_OBJECT_TYPES = %w[collection work file_set relationship].freeze

    # A single entry re-run after the import finished may relate records a
    # later import recreated, so the finished run's deleted identifiers
    # (CsvParser#record_deleted_identifiers) no longer apply. While entries
    # are still Pending, the run's own jobs still need them.
    def clear_deleted_identifiers_unless_importing
      return if parser_fields['deleted_identifiers'].blank? || entries.pending.exists?

      parser_fields['deleted_identifiers'] = []
      save
    end

    def import_objects(types_array = nil)
      self.only_updates ||= false
      self.save if self.new_record? # Object needs to be saved for statuses
      types = types_array || DEFAULT_OBJECT_TYPES
      # Hold one extra count while parsing, so a job that finishes before the
      # remaining records are enqueued cannot mark the importer complete.
      ImporterRun.increment_counter(:enqueued_records, current_run.id) # rubocop:disable Rails/SkipsModelValidations
      begin
        existing_entries? ? parser.rebuild_entries(types) : parser.create_objects(types)
        mark_unseen_as_skipped
      rescue StandardError => e
        # Recorded while the hold is still in place, so no finishing job can mark the run complete first.
        set_status_info(e, current_run)
      ensure
        ImporterRun.decrement_enqueued_records(current_run.id)
      end
      record_status
    rescue StandardError => e
      set_status_info(e, @current_run)
    end

    # After an import any entries we did not touch are skipped.
    # They are not really pending, complete for the last run, or failed
    def mark_unseen_as_skipped
      entries.where.not(identifier: seen.keys).find_each do |entry|
        entry.set_status_info('Skipped')
      end
    end

    # Prepend the base_url to ensure unique set identifiers
    # @todo - move to parser, as this is OAI specific
    def unique_collection_identifier(id)
      "#{self.parser_fields['base_url'].split('/')[2]}_#{id}"
    end

    # The format for metadata for the incoming import; corresponds to an Entry class
    def import_metadata_format
      [['CSV', 'Bulkrax::CsvEntry'], ['RDF (N-Triples)', 'Bulkrax::RdfEntry']]
    end

    # The type of metadata for the incoming import, either one file for all works, or one file per work
    # def import_metadata_type
    #   [['Single Metadata File for all works', 'single'], ['Multiple Files, one per Work', 'multi']]
    # end

    def importer_unzip_path(mkdir: false)
      path = File.join(parser.base_path, "import_#{path_string}")
      FileUtils.mkdir_p(path) if mkdir
      path
    end

    # Where to read the unzipped files from. Each run of the importer unzips into its own folder, but a run
    # started by rerunning one entry unzips nothing, so it reads from the newest folder an earlier run made.
    # Empty folders are skipped: an unzip that stopped before writing anything can leave one.
    # Writers keep #importer_unzip_path, so a full run never reuses an earlier run's folder.
    def unzipped_path
      current = importer_unzip_path
      return current if Dir.exist?(current)

      prefix = File.join(parser.base_path, "import_#{id}_#{created_at.strftime('%Y%m%d%H%M%S')}_")
      run_folders = Dir.glob("#{prefix}*").select { |path| File.directory?(path) && path.delete_prefix(prefix).match?(/\A\d+\z/) && !Dir.empty?(path) }
      run_folders.max_by { |path| path.delete_prefix(prefix).to_i } || current
    end

    def errored_entries_csv_path
      @errored_entries_csv_path ||= File.join(parser.base_path, "import_#{path_string}_errored_entries.csv")
    end

    def path_string
      "#{self.id}_#{self.created_at.strftime('%Y%m%d%H%M%S')}_#{self.importer_runs.last.id}"
    rescue
      "#{self.id}_#{self.created_at.strftime('%Y%m%d%H%M%S')}"
    end

    private

    def last_status_of(importer_run)
      statuses.where(runnable: importer_run).order(:id).last
    end

    # Adding this here since we can update the importer without running the importer.
    # When we simply save the importer (as in just updating the importer from the options),
    # it does not trigger the after_save callback in the importer_run.
    def set_last_imported_at_from_importer_run
      return if @skip_set_last_imported_at # Prevent infinite loop

      @skip_set_last_imported_at = true
      importer_runs.last&.set_last_imported_at
      @skip_set_last_imported_at = false
    end

    # @see #set_last_imported_at_from_importer_run
    def set_next_import_at_from_importer_run
      return if @skip_set_next_import_at # Prevent infinite loop

      @skip_set_next_import_at = true
      importer_runs.last&.set_next_import_at
      @skip_set_next_import_at = false
    end
  end
end
