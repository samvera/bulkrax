# frozen_string_literal: true

module Bulkrax
  # TODO: We need to rework this class some to address the Metrics/ClassLength rubocop offense.
  # We do too much in these entry classes. We need to extract the common logic from the various
  # entry models into a module that can be shared between them.
  class CsvEntry < Entry # rubocop:disable Metrics/ClassLength
    class CsvPathError < StandardError
      def initialize(message)
        super(message)
      end
    end

    class RecordNotFound < StandardError
      def initialize(message)
        super(message)
      end
    end

    class MissingMetadata < StandardError
      def initialize(message)
        super(message)
      end
    end

    if Rails.version < '7.1'
      serialize :raw_metadata, Bulkrax::NormalizedJson
    else
      serialize :raw_metadata, coder: Bulkrax::NormalizedJson
    end

    def self.fields_from_data(data)
      data.headers.flatten.compact.uniq
    end

    class_attribute(:csv_read_data_options, default: {})

    # there's a risk that this reads the whole file into memory and could cause a memory leak
    # we strip any special characters out of the headers. looking at you Excel
    def self.read_data(path)
      raise CsvPathError, 'CSV path empty' if path.blank?

      results = explaining_csv_errors(path) do
        if path.respond_to?(:read)
          path.rewind if path.respond_to?(:rewind)
          CSV.parse(path.read, **read_data_options)
        else
          CSV.read(path, **read_data_options)
        end
      end
      csv_wrapper_class.new(results)
    end

    def self.read_first_row(path)
      raise CsvPathError, 'CSV path empty' if path.blank?

      explaining_csv_errors(path) { CSV.foreach(path, **read_data_options).first }
    end

    # Older csv gems raise a plain MalformedCSVError for bad bytes, so the
    # message identifies an encoding problem where InvalidEncodingError is missing.
    def self.explaining_csv_errors(source)
      yield
    rescue CSV::MalformedCSVError => e
      encoding = (defined?(CSV::InvalidEncodingError) && e.is_a?(CSV::InvalidEncodingError)) || e.message.start_with?('Invalid byte sequence')
      if encoding
        row = first_invalid_row(source) || e.line_number
        raise CsvReadError.new(I18n.t('bulkrax.importer.csv_read.errors.invalid_encoding', row: row), e.line_number)
      end

      raise CsvReadError.new(I18n.t('bulkrax.importer.csv_read.errors.unreadable', error: e.message.chomp('.')), e.line_number)
    end
    private_class_method :explaining_csv_errors

    # The csv gem reports the file line where the bad record starts, which is
    # not the spreadsheet row once an earlier quoted cell spans lines, so count
    # line breaks outside quoted cells up to the first invalid byte.
    def self.first_invalid_row(source)
      if source.respond_to?(:read)
        source.rewind if source.respond_to?(:rewind)
        bytes = source.read
      else
        bytes = File.binread(source.to_s)
      end
      row = 1
      in_quotes = false
      previous = nil
      bytes.dup.force_encoding(Encoding::UTF_8).each_char do |char|
        return row unless char.valid_encoding?

        in_quotes = !in_quotes if char == '"'
        row += 1 if !in_quotes && (char == "\r" || (char == "\n" && previous != "\r"))
        previous = char
      end
      nil
    end
    private_class_method :first_invalid_row

    def self.read_data_options
      {
        headers: true,
        header_converters: ->(h) { h.to_s.gsub(/[^\w\d\. -]+/, '').strip.to_sym },
        encoding: 'utf-8'
      }.merge(csv_read_data_options)
    end

    # The purpose of this class is to reject empty lines.  This causes lots of grief in importing.
    # But why not use {CSV.read}'s `skip_lines` option?  Because for some CSVs, it will never finish
    # reading the file.
    #
    # There is a spec that demonstrates this approach works.
    class CsvWrapper
      include Enumerable
      def initialize(original)
        @original = original
      end

      delegate :headers, to: :@original

      def each
        @original.each do |row|
          next if all_fields_are_empty_for(row: row)
          yield(row)
        end
      end

      private

      def all_fields_are_empty_for(row:)
        row.to_hash.values.all?(&:blank?)
      end
    end
    class_attribute :csv_wrapper_class, default: CsvWrapper

    def self.data_for_entry(data, _source_id, parser)
      # If a multi-line CSV data is passed, grab the first row
      data = data.first if data.is_a?(CSV::Table)
      # model has to be separated so that it doesn't get mistranslated by to_h
      raw_data = data.to_h
      raw_data[:model] = data[:model] if data[:model].present?
      # If the parents/children field mapping uses a custom column name, alias it to the standard key
      # so downstream code can find it regardless of what the CSV column is named.
      raw_data[:parents] = raw_data[parser.related_parents_raw_mapping.to_sym] if parser.related_parents_raw_mapping.present? && raw_data.key?(parser.related_parents_raw_mapping.to_sym) && parser.related_parents_raw_mapping != 'parents'
      raw_data[:children] = raw_data[parser.related_children_raw_mapping.to_sym] if parser.related_children_raw_mapping.present? && raw_data.key?(parser.related_children_raw_mapping.to_sym) && parser.related_children_raw_mapping != 'children'
      return raw_data
    end

    # A record without a source identifier is exported with a blank one, so its id identifies the row
    def self.source_identifier_for(raw_row, source_identifier, mapping)
      source_identifier.presence || Bulkrax::FieldResolver.row_value(raw_row, mapping, 'id')&.last
    end

    def build_metadata
      validate_record

      self.parsed_metadata = {}
      add_identifier
      establish_factory_class
      add_ingested_metadata
      drop_linking_id
      # TODO(alishaevn): remove the collections stuff entirely and only reference collections via the new parents code
      add_collections
      add_visibility
      add_metadata_for_model
      add_rights_statement
      sanitize_controlled_uri_values!
      add_local

      self.parsed_metadata
    end

    # limited metadata is needed for delete jobs
    def build_metadata_for_delete
      self.parsed_metadata = {}
      establish_factory_class
      add_ingested_metadata
      drop_linking_id
      self.parsed_metadata
    end

    # An id that only links the sheet's rows names no record here, so the record is found by source identifier
    def drop_linking_id
      parsed_metadata.delete('id') if parser.create_new_records?
    end

    def validate_record
      raise RecordNotFound, 'Record not found' if record.nil?
      unless importerexporter.parser.required_elements?(record)
        raise MissingMetadata, "Missing required elements, missing element(s) are: "\
"#{importerexporter.parser.missing_elements(record).join(', ')}"
      end
    end

    def add_identifier
      self.parsed_metadata[work_identifier] = [record[source_identifier]]
    end

    def establish_factory_class
      parser.model_field_mappings.each do |key|
        add_metadata('model', record[key]) if record.key?(key)
      end
    end

    def add_metadata_for_model
      if factory_class.present? && factory_class == Bulkrax.collection_model_class
        add_collection_type_gid if Bulkrax.hyrax_loaded?
        # add any additional collection metadata methods here
      elsif factory_class == Bulkrax.file_model_class
        validate_presence_of_filename!
        add_path_to_file
        validate_presence_of_parent!
      else
        add_file unless importerexporter.metadata_only?
        add_admin_set_id
      end
    end

    def add_ingested_metadata
      # we do not want to sort the values in the record before adding the metadata.
      # if we do, the factory_class will be set to the default_work_type for all values that come before "model" or "work type"
      record.each do |key, value|
        index = key[/\d+/].to_i - 1 if key[/\d+/].to_i != 0
        add_metadata(key_without_numbers(key), value, index)
      end
    end

    def add_file
      self.parsed_metadata['file'] ||= []
      if record['file']&.is_a?(String)
        self.parsed_metadata['file'] = record['file'].split(Bulkrax::CsvParser.file_split_pattern)
      elsif record['file'].is_a?(Array)
        self.parsed_metadata['file'] = record['file']
      end
      self.parsed_metadata['file'] = self.parsed_metadata['file'].map do |f|
        next if f.blank?

        path_to_file(f)
      end.compact
    end

    def build_export_metadata
      self.parsed_metadata = {}

      build_system_metadata
      build_files_metadata if Bulkrax.collection_model_class.present? && !hyrax_record.is_a?(Bulkrax.collection_model_class)
      build_relationship_metadata
      build_mapping_metadata
      build_visibility_metadata
      self.save!

      self.parsed_metadata
    end

    # Metadata required by Bulkrax for round-tripping
    def build_system_metadata
      self.parsed_metadata['id'] = hyrax_record.id
      source_id = hyrax_record.send(work_identifier)
      source_id = Array.wrap(Bulkrax.object_factory.export_values(source_id)).first
      self.parsed_metadata[source_identifier] = source_id
      model_name = Bulkrax.object_factory.model_name(resource: hyrax_record)
      self.parsed_metadata[key_for_export('model')] = model_name
    end

    # Last, so a mapped visibility column can't replace an embargo's or lease's
    def build_visibility_metadata
      Bulkrax.object_factory.visibility_values(resource: hyrax_record).each { |key, value| parsed_metadata[key_for_export(key)] = value }
    end

    def build_files_metadata
      # attaching files to the FileSet row only so we don't have duplicates when importing to a new tenant
      if hyrax_record.work?
        build_thumbnail_files
      else
        file_mapping = key_for_export('file')
        file_sets = hyrax_record.file_set? ? Array.wrap(hyrax_record) : hyrax_record.file_sets
        filenames = map_file_sets(file_sets)

        handle_join_on_export(file_mapping, filenames, mapping['file']&.[]('join')&.present?)
      end
    end

    def build_relationship_metadata
      # Includes all relationship methods for all exportable record types (works, Collections, FileSets)
      # @TODO: this logic assumes that the relationships are all available via a method that can be called
      #        on the object. With Valkyrie, this is only true for Hyrax-based models which include the
      #        ArResource module. We need to consider reworking this logic into an object factory method
      #        that can handle different types of models.
      relationship_methods = {
        related_parents_parsed_mapping => %i[member_of_collection_ids member_of_work_ids in_work_ids parent],
        related_children_parsed_mapping => %i[member_collection_ids member_work_ids file_set_ids member_ids]
      }

      relationship_methods.each do |relationship_key, methods|
        next if relationship_key.blank?

        values = []
        methods.each do |m|
          value = hyrax_record.public_send(m) if hyrax_record.respond_to?(m)
          value_id = value.try(:id)&.to_s || value # get the id if it's an object
          values << value_id if value_id.present?
        end
        values = values.flatten.uniq
        next if values.blank?

        handle_join_on_export(relationship_key, values, mapping[related_parents_parsed_mapping]['join'].present?)
      end
    end

    # The purpose of this helper module is to make easier the testing of the rather complex
    # switching logic for determining the method we use for building the value.
    module AttributeBuilderMethod
      # @param key [Symbol]
      # @param value [Hash<String, Object>]
      # @param entry [Bulkrax::Entry]
      #
      # @return [NilClass] when we won't be processing this field
      # @return [Symbol] (either :build_value or :build_object)
      def self.for(key:, value:, entry:)
        return if key == 'model'
        return if key == 'file'
        return if key == entry.related_parents_parsed_mapping
        return if key == entry.related_children_parsed_mapping
        return if value['excluded'] || value[:excluded]
        return if Bulkrax.reserved_properties.include?(key) && !entry.field_supported?(key)

        object_key = key if value.key?('object') || value.key?(:object)
        return unless entry.hyrax_record.respond_to?(key.to_s) || object_key.present?

        models_to_skip = Array.wrap(value['skip_object_for_model_names'] || value[:skip_object_for_model_names] || [])

        return :build_value if models_to_skip.detect { |model| entry.factory_class.model_name.name == model }
        return :build_object if object_key.present?

        :build_value
      end
    end

    def build_mapping_metadata
      mapping = fetch_field_mapping
      mapping.each do |key, value|
        method_name = AttributeBuilderMethod.for(key: key, value: value, entry: self)
        next unless method_name

        send(method_name, key, value)
      end
    end

    def build_object(_key, value)
      return unless hyrax_record.respond_to?(value['object'])

      data = hyrax_record.send(value['object'])
      return if data.empty?

      object_metadata(Array.wrap(Bulkrax.object_factory.export_values(data)), value['object'])
    end

    def build_value(property_name, mapping_config)
      return unless hyrax_record.respond_to?(property_name.to_s)

      data = hyrax_record.send(property_name.to_s)

      if mapping_config['join'] || !data.is_a?(Enumerable)
        self.parsed_metadata[key_for_export(property_name)] = prepare_export_data_with_join(data)
      else
        data.each_with_index do |d, i|
          self.parsed_metadata["#{key_for_export(property_name)}_#{i + 1}"] = prepare_export_data(d)
        end
      end
    end

    # On export the key becomes the from and the from becomes the destination. It is the opposite of the import because we are moving data the opposite direction
    # metadata that does not have a specific Bulkrax entry is mapped to the key name, as matching keys coming in are mapped by the csv parser automatically
    def key_for_export(key)
      clean_key = key_without_numbers(key)
      unnumbered_key = if mapping[clean_key]
                         Bulkrax::FieldResolver.headers_for_field(mapping, clean_key).first
                       else
                         clean_key
                       end
      # Bring the number back if there is one
      "#{unnumbered_key}#{key.sub(clean_key, '')}"
    end

    # The export column for a key inside an `object:` row. This is the inverse of
    # HasMatchers#object_row_key: a mapping that renames its in-row key with `name:` (so that two
    # objects can share one, as `creators` and `contributors` share `name` and `role`) exports under
    # its own `from` column rather than the bare in-row key, which would collide across objects and
    # map to nothing on re-import.
    def object_key_for_export(row_key, object_name)
      if object_name.present?
        _map_key, config = mapping.find do |map_key, cfg|
          cfg.is_a?(Hash) && cfg['object'] == object_name && object_row_key(map_key) == row_key
        end
        return config['from'].first if config&.dig('from').present?
      end

      key_for_export(row_key)
    end

    def prepare_export_data_with_join(data)
      # Yes...it's possible we're asking to coerce a multi-value but only have a single value.
      return data.to_s unless data.is_a?(Enumerable)
      return "" if data.empty?

      data.map { |d| prepare_export_data(d) }.join(Bulkrax.multi_value_element_join_on).to_s
    end

    def prepare_export_data(datum)
      Bulkrax.object_factory.export_value(datum)
    end

    def object_metadata(data, object_name = nil)
      # Each `d` may be either a stringified Ruby hash literal (legacy
      # ActiveFedora persistence) or a plain Hash (Valkyrie/Postgres
      # JSONB). For the legacy stringified form we eval to recover the
      # hash; for plain Hashes we pass through. Using eval is a very bad
      # idea as it will execute the value of `d` within the full Ruby
      # interpreter context — only do it when we know the input is a
      # stringified hash.
      data = data.map { |d| d.is_a?(Hash) ? d : eval(d) }.flatten # rubocop:disable Security/Eval

      data.each_with_index do |obj, index|
        next if obj.nil?
        # allow the object_key to be valid whether it's a string or symbol
        obj = obj.with_indifferent_access

        obj.each_key do |key|
          if obj[key].is_a?(Array)
            obj[key].each_with_index do |_nested_item, nested_index|
              self.parsed_metadata["#{object_key_for_export(key, object_name)}_#{index + 1}_#{nested_index + 1}"] = prepare_export_data(obj[key][nested_index])
            end
          else
            self.parsed_metadata["#{object_key_for_export(key, object_name)}_#{index + 1}"] = prepare_export_data(obj[key])
          end
        end
      end
    end

    def build_thumbnail_files
      return unless importerexporter.include_thumbnails
      thumbnail = Bulkrax.object_factory.thumbnail_for(resource: hyrax_record)
      return unless thumbnail

      filenames = map_file_sets(Array.wrap(thumbnail))
      thumbnail_mapping = 'thumbnail_file'
      handle_join_on_export(thumbnail_mapping, filenames, false)
    end

    def handle_join_on_export(key, values, join)
      if join
        parsed_metadata[key] = values.join(Bulkrax.multi_value_element_join_on)
      else
        values.each_with_index do |value, i|
          parsed_metadata["#{key}_#{i + 1}"] = value
        end
        parsed_metadata.delete(key)
      end
    end

    def record
      @record ||= raw_metadata
    end

    def self.matcher_class
      Bulkrax::CsvMatcher
    end

    def collection_identifiers
      return @collection_identifiers if @collection_identifiers.present?

      parent_field_mapping = self.class.parent_field(parser)
      return [] unless parent_field_mapping.present? && record[parent_field_mapping].present?

      identifiers = []
      split_references = record[parent_field_mapping].split(Bulkrax.multi_value_element_split_on)
      split_references.each do |c_reference|
        matching_collection_entries = importerexporter.entries.select do |e|
          (e.raw_metadata&.[](source_identifier) == c_reference) &&
            e.is_a?(CsvCollectionEntry)
        end
        raise ::StandardError, 'Only expected to find one matching entry' if matching_collection_entries.count > 1
        identifiers << matching_collection_entries.first&.identifier
      end
      @collection_identifiers = identifiers.compact.presence || []
    end

    def collections_created?
      # TODO: look into if this method is still needed after new relationships code
      true
    end

    def find_collection_ids
      return self.collection_ids if collections_created?
      if collection_identifiers.present?
        collection_identifiers.each do |collection_id|
          c = find_collection(collection_id)
          skip = c.blank? || self.collection_ids.include?(c.id)
          self.collection_ids << c.id unless skip
        end
      end

      self.collection_ids
    end

    # Finds the file under the files directory the way the preflight check
    # (CsvParser#file_paths) does, so a reference that passes it attaches.
    def path_to_file(file)
      return file if File.file?(file)

      path = importerexporter.parser.path_to_files
      raise "Could not determine path to files directory. Ensure the import package contains a zip or a valid import_file_path." if path.nil?

      found = Bulkrax::CsvParser.file_reference_candidates(file)
                                .map { |candidate| File.join(path, candidate) }
                                .find { |candidate| File.file?(candidate) }
      return found if found
      raise "File not found: #{File.join(path, file)}. Check the file column in your CSV and ensure the file exists in the import package or path_to_files directory."
    end

    private

    def map_file_sets(file_sets)
      # rubocop:disable Rails/Presence
      file_sets.map { |fs| filename(fs).to_s if filename(fs).present? }.compact
      # rubocop:enable Rails/Presence
    end
  end
end
