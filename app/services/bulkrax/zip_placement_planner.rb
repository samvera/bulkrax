# frozen_string_literal: true

module Bulkrax
  # Decides where each zip entry lands under `importer_unzip_path/` when a
  # user uploads a CSV+zip (or a zip containing the CSV) through the guided
  # importer. The plan is pure metadata (no IO, no extraction), so both
  # the import-time extraction path and the validator can rely on the
  # same placement rules.
  #
  # The two call sites are:
  #
  # * {Bulkrax::CsvParser#unzip_with_primary_csv} /
  #   {#unzip_attachments_only}: execute the plan by writing each entry
  #   to its planned destination.
  # * {Bulkrax::CsvRow::FileReference} (validator): compares
  #   `record[:file_values]` paths against the set of paths the plan will make
  #   available under `files/`.
  #
  # Modes:
  #
  # * `:primary_csv`: zip contains the CSV. The CSV at the shallowest
  #   directory depth is the primary; it extracts to the root of the
  #   destination, everything else goes under `files/` preserving its
  #   path relative to the primary CSV's directory.
  # * `:attachments_only`: zip accompanies a separately-uploaded CSV.
  #   Every entry lands under `files/`. If every entry shares a single
  #   top-level wrapper directory, that wrapper is stripped, unless the
  #   CSV's file references name paths inside it.
  module ZipPlacementPlanner
    # The output of a planning run.
    #
    # @!attribute primary_csv_entry
    #   @return [Zip::Entry, nil] the chosen primary CSV (nil in
    #     `:attachments_only` mode)
    # @!attribute placements
    #   @return [Hash{Zip::Entry => String}] every entry keyed to its
    #     destination path relative to the unzip dest dir
    # @!attribute available_paths
    #   @return [Array<String>] the relative paths that will exist under
    #     `files/` after extraction. Does not include the primary CSV.
    Plan = Struct.new(:primary_csv_entry, :placements, :available_paths, keyword_init: true)

    # Builds a placement plan for a list of zip entries.
    #
    # @param entries [Array<Zip::Entry>] entries already filtered to real
    #   files (no directories, no macOS junk) and validated for Zip Slip
    #   safety; see {Bulkrax::CsvParser.real_zip_entries}.
    # @param mode [Symbol] `:primary_csv` or `:attachments_only`
    # @param file_references [Array<String>] the CSV's file cells, split;
    #   read only in `:attachments_only` mode
    # @return [Plan]
    # @raise [Bulkrax::UnzipError] in `:primary_csv` mode when no CSV is
    #   present or multiple CSVs share the shallowest level, and in either
    #   mode when top-level names under `files/` differ only by spaces versus
    #   underscores.
    def self.plan(entries, mode:, file_references: [])
      case mode
      when :primary_csv then plan_with_primary_csv(entries)
      when :attachments_only then plan_attachments_only(entries, file_references)
      else raise ArgumentError, "Unknown mode: #{mode.inspect}"
      end
    end

    def self.plan_with_primary_csv(entries)
      primary = select_primary_csv!(entries)
      primary_dir = File.dirname(primary.name)
      placements = {}
      entries.each do |entry|
        placements[entry] = if entry == primary
                              File.basename(entry.name)
                            else
                              without_dot_segments(File.join('files', relative_to(primary_dir, entry.name)))
                            end
      end
      Plan.new(
        primary_csv_entry: primary,
        placements: placements,
        available_paths: available_paths!(placements)
      )
    end
    private_class_method :plan_with_primary_csv

    def self.plan_attachments_only(entries, file_references)
      wrapper = single_top_level_wrapper(entries)
      wrapper = nil if wrapper && keep_wrapper?(entries, wrapper, file_references)
      placements = {}
      entries.each do |entry|
        relative = wrapper ? entry.name.delete_prefix("#{wrapper}/") : entry.name
        next if relative.empty?

        placements[entry] = without_dot_segments(File.join('files', relative))
      end
      Plan.new(
        primary_csv_entry: nil,
        placements: placements,
        available_paths: available_paths!(placements)
      )
    end
    private_class_method :plan_attachments_only

    # A zip of one file set's folder from an export (`fs1/a.jpg`, referenced as `fs1/a.jpg`) has a single top
    # folder that is part of the referenced path, not a wrapper. The folder is kept only when more references name
    # a file that exists with it than without it, so a wrapper holding a folder of the same name is still stripped.
    def self.keep_wrapper?(entries, wrapper, file_references)
      kept = paths_on_disk(entries.map(&:name))
      stripped = paths_on_disk(entries.map { |entry| entry.name.delete_prefix("#{wrapper}/") })
      references_found(file_references, kept) > references_found(file_references, stripped)
    end
    private_class_method :keep_wrapper?

    # The paths as extraction leaves them under `files/` (CsvParser#remove_spaces_from_filenames), as bytes:
    # rubyzip gives entry names as binary, and a binary name that is not ASCII cannot be compared with UTF-8 text.
    def self.paths_on_disk(names)
      names.to_set do |name|
        top, rest = without_dot_segments(name).split('/', 2)
        top = top.tr(' ', '_') unless top.start_with?('.')
        [top, rest].compact.join('/').b
      end
    end
    private_class_method :paths_on_disk

    def self.references_found(file_references, paths)
      file_references.count do |reference|
        Bulkrax::CsvParser.file_reference_candidates(reference).any? { |candidate| paths.include?(candidate.b) }
      end
    end
    private_class_method :references_found

    # Picks the single primary CSV, enforcing the shallowest-level rule.
    def self.select_primary_csv!(entries)
      csvs = entries.select { |e| e.name.end_with?('.csv') }
      raise Bulkrax::UnzipError, I18n.t('bulkrax.importer.unzip.errors.no_csv') if csvs.empty?

      by_depth = csvs.group_by { |e| e.name.count('/') }
      shallowest = by_depth[by_depth.keys.min]

      raise Bulkrax::UnzipError, I18n.t('bulkrax.importer.unzip.errors.multiple_csv') if shallowest.size > 1

      shallowest.first
    end
    private_class_method :select_primary_csv!

    # If every entry shares a single top-level directory, returns that
    # directory name; otherwise nil.
    def self.single_top_level_wrapper(entries)
      tops = entries.map { |e| e.name.split('/').first }.uniq
      return nil unless tops.size == 1
      # A single top segment that is itself a file (no directory) isn't a wrapper.
      return nil if entries.any? { |e| e.name == tops.first }

      tops.first
    end
    private_class_method :single_top_level_wrapper

    # Returns `path` with `prefix/` removed from the front, if present,
    # and a leading `files/` segment also stripped so callers can join
    # under `files/` without doubling when the zip already uses that
    # convention.
    def self.relative_to(prefix, path)
      remaining = prefix == '.' || prefix.empty? ? path : path.delete_prefix("#{prefix}/")
      remaining.delete_prefix('files/')
    end
    private_class_method :relative_to

    # Extraction resolves `.` segments (ApplicationParser#safe_extract_path),
    # so report the path the file will actually have.
    def self.without_dot_segments(path)
      path.split('/').reject { |part| part.empty? || part == '.' }.join('/')
    end
    private_class_method :without_dot_segments

    def self.available_paths!(placements)
      paths = placements.values.filter_map { |rel| rel.delete_prefix('files/') if rel.start_with?('files/') }
      reject_name_collisions!(paths)
      paths
    end
    private_class_method :available_paths!

    # Extraction underscores the spaces in each top-level name under `files/`
    # except dot names (CsvParser#remove_spaces_from_filenames), so names that
    # differ only by spaces versus underscores would land on the same path.
    def self.reject_name_collisions!(paths)
      tops = paths.map { |path| path.split('/').first }.uniq.reject { |top| top.start_with?('.') }
      colliding = tops.group_by { |top| top.tr(' ', '_') }.values.select { |names| names.size > 1 }
      return if colliding.empty?

      names = colliding.flat_map(&:sort).map { |name| %("#{name.dup.force_encoding(Encoding::UTF_8).scrub}") }.join(', ')
      raise Bulkrax::UnzipError, I18n.t('bulkrax.importer.unzip.errors.name_collision', names: names)
    end
    private_class_method :reject_name_collisions!
  end
end
