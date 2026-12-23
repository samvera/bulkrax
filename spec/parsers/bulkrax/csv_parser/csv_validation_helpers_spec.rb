# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Bulkrax::CsvParser::CsvValidationHelpers do
  # Minimal host object that mixes in the concern under test.
  let(:host) do
    Object.new.tap { |o| o.extend(described_class) }
  end

  # All specs in this file exercise the Valkyrie path. ActiveFedora / Wings is
  # not verified to work with this feature, so we configure the factory
  # globally for the file rather than repeating it in every context.
  before { Bulkrax.object_factory = Bulkrax::ValkyrieObjectFactory }
  after  { Bulkrax.object_factory = Bulkrax::ObjectFactory }

  describe '#parse_validation_rows' do
    let(:raw_csv) do
      Bulkrax::CsvEntry.read_data(StringIO.new("source_identifier,item,file_1\nw1,a.jpg,b.jpg\n"))
    end

    let(:record) do
      host.parse_validation_rows(raw_csv, :source_identifier, :parents, :children, { 'file' => { 'from' => ['item'] } }).first
    end

    it 'keeps `file` as the cell under the first file alias' do
      expect(record[:file]).to eq('a.jpg')
    end

    it 'lists every file cell, numbered columns included, in `file_values`' do
      expect(record[:file_values]).to eq(%w[a.jpg b.jpg])
    end

    it 'marks a row deleting when its delete cell is truthy, as import reads it' do
      csv = Bulkrax::CsvEntry.read_data(StringIO.new("source_identifier,delete\nw1,true\nw2,false\nw3,0\nw4,\nw5,yes\n"))
      rows = host.parse_validation_rows(csv, :source_identifier, :parents, :children, {})
      expect(rows.map { |r| r[:deleting] }).to eq([true, false, false, false, true])
    end

    it 'marks a row rerunning when its remove_and_rerun cell is truthy' do
      csv = Bulkrax::CsvEntry.read_data(StringIO.new("source_identifier,remove_and_rerun\nw1,true\nw2,\n"))
      rows = host.parse_validation_rows(csv, :source_identifier, :parents, :children, {})
      expect(rows.map { |r| r[:rerunning] }).to eq([true, false])
    end

    it 'strips the model value, as import does' do
      csv = Bulkrax::CsvEntry.read_data(StringIO.new("source_identifier,model,work_type\nw1,Collection,Collection \n"))
      row = host.parse_validation_rows(csv, :source_identifier, :parents, :children, { 'model' => { 'from' => ['work_type'] } }).first
      expect(row[:model]).to eq('Collection')
    end
  end

  describe "#append_files_referenced_no_zip_notice!" do
    it "adds the notice when files are listed only under a later or numbered file column" do
      notices = []
      host.append_files_referenced_no_zip_notice!(notices, [{ file: nil, file_values: ["a.jpg"] }], nil)
      expect(notices.map { |n| n[:category] }).to eq(["files_referenced_no_zip"])
    end

    it "adds no notice when only delete rows list files" do
      notices = []
      host.append_files_referenced_no_zip_notice!(notices, [{ file: nil, file_values: ["a.jpg"], deleting: true }], nil)
      expect(notices).to be_empty
    end
  end

  describe '#find_referenced_record' do
    let(:work_identifier)        { 'source' }
    let(:work_identifier_search) { 'source_sim' }

    def find(id)
      host.find_referenced_record(id, work_identifier, work_identifier_search)
    end

    context 'when the identifier is blank' do
      it 'returns nothing for nil' do
        expect(find(nil)).to be_nil
      end

      it 'returns nothing for an empty string' do
        expect(find('')).to be_nil
      end
    end

    context 'when a matching Bulkrax::Entry exists in the database but no repository object does' do
      let!(:importer) { FactoryBot.create(:bulkrax_importer) }
      let!(:entry)    { FactoryBot.create(:bulkrax_csv_entry, identifier: 'entry_id_001', importerexporter: importer) }

      before do
        allow(Hyrax.query_service).to receive(:find_by).and_raise(Hyrax::ObjectNotFoundError)
        allow(Bulkrax).to receive(:collection_model_class).and_return(Collection)
        allow(Bulkrax).to receive(:curation_concerns).and_return([Work])
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).and_return(nil)
      end

      it 'returns nothing — a Bulkrax Entry alone does not confirm the object exists in the repo' do
        expect(find('entry_id_001')).to be_nil
      end
    end

    context 'when no Entry exists but the repository has a matching object by ID' do
      # ValkyrieObjectFactory.find_or_nil calls ValkyrieObjectFactory.find which
      # calls Hyrax.query_service.find_by(id:). Stub at that level so we verify
      # the full Valkyrie call chain.
      before do
        allow(Hyrax.query_service).to receive(:find_by)
          .with(id: 'repo-uuid-001')
          .and_return(repo_work)
      end

      let(:repo_work) { instance_double(Hyrax::Work) }

      it 'returns the record' do
        expect(find('repo-uuid-001')).to be repo_work
      end

      it 'does not fall through to search_by_property' do
        expect(Bulkrax::ValkyrieObjectFactory).not_to receive(:search_by_property)
        find('repo-uuid-001')
      end
    end

    context 'when no Entry exists and find_or_nil returns nil' do
      # ValkyrieObjectFactory.find raises ObjectNotFoundError when the object
      # does not exist; find_or_nil rescues that to nil.
      before do
        allow(Hyrax.query_service).to receive(:find_by)
          .and_raise(Hyrax::ObjectNotFoundError)
      end

      context 'when search_by_property finds a match on one of the model classes' do
        before do
          allow(Bulkrax).to receive(:collection_model_class).and_return(Collection)
          allow(Bulkrax).to receive(:curation_concerns).and_return([Work])

          # Collection misses, Work hits.
          allow(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property)
            .with(value: 'custom_source_001', klass: Collection,
                  search_field: work_identifier_search, name_field: work_identifier)
            .and_return(nil)
          allow(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property)
            .with(value: 'custom_source_001', klass: Work,
                  search_field: work_identifier_search, name_field: work_identifier)
            .and_return(found_work)
        end

        let(:found_work) { instance_double(Hyrax::Work) }

        it 'returns the record' do
          expect(find('custom_source_001')).to be found_work
        end
      end

      context 'when search_by_property finds nothing across all model classes' do
        before do
          allow(Bulkrax).to receive(:collection_model_class).and_return(Collection)
          allow(Bulkrax).to receive(:curation_concerns).and_return([Work])
          allow(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).and_return(nil)
        end

        it 'returns nothing' do
          expect(find('nonexistent_id')).to be_nil
        end
      end

      context 'when search_by_property is called with the correct field arguments' do
        let(:work_identifier)        { 'local_id' }
        let(:work_identifier_search) { 'local_id_sim' }

        before do
          allow(Bulkrax).to receive(:collection_model_class).and_return(Collection)
          allow(Bulkrax).to receive(:curation_concerns).and_return([])
          allow(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).and_return(nil)
        end

        it 'passes the resolved work_identifier and search field through to search_by_property' do
          expect(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).with(
            value: 'some_local_id',
            klass: Collection,
            search_field: 'local_id_sim',
            name_field: 'local_id'
          )
          find('some_local_id')
        end
      end
    end

    context 'when an exception is raised during lookup' do
      before do
        allow(Bulkrax).to receive(:collection_model_class).and_return(Collection)
        allow(Bulkrax).to receive(:curation_concerns).and_return([Work])
        # Simulate an unexpected error in search_by_property that bypasses find_or_nil's rescue
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).and_raise(StandardError, 'Solr unavailable')
        allow(Hyrax.query_service).to receive(:find_by).and_raise(Hyrax::ObjectNotFoundError)
      end

      it 'returns nothing instead of propagating the error' do
        expect(find('some_id')).to be_nil
      end
    end
  end

  describe '#build_valid_validation_headers' do
    let(:mapping_manager) { instance_double(Bulkrax::CsvTemplate::MappingManager) }
    let(:field_analyzer)  { instance_double(Bulkrax::CsvTemplate::FieldAnalyzer) }
    let(:field_metadata)  { { 'GenericWork' => { properties: %w[title creator] } } }
    let(:mappings)        { {} }

    context 'when ColumnBuilder raises' do
      before do
        allow(Bulkrax::CsvTemplate::ColumnBuilder).to receive(:new).and_raise(StandardError, 'boom')
        allow(mapping_manager).to receive(:mappings).and_return(mappings)
      end

      it 'falls back to a standard header list that includes both parents and children' do
        result = host.build_valid_validation_headers(mapping_manager, field_analyzer, [], mappings, field_metadata)
        expect(result).to include('parents', 'children')
      end

      it 'does not include the legacy singular parent column in the fallback' do
        result = host.build_valid_validation_headers(mapping_manager, field_analyzer, [], mappings, field_metadata)
        expect(result).not_to include('parent')
      end

      it 'includes model fields from field_metadata in the fallback' do
        result = host.build_valid_validation_headers(mapping_manager, field_analyzer, [], mappings, field_metadata)
        expect(result).to include('title', 'creator')
      end
    end

    context 'when ColumnBuilder succeeds (happy path)' do
      let(:mapping_manager) { Bulkrax::CsvTemplate::MappingManager.new }
      let(:field_analyzer)  { instance_double(Bulkrax::CsvTemplate::FieldAnalyzer) }
      let(:mappings) do
        {
          'title' => { 'from' => ['title'] },
          'file' => { 'from' => ['file'] },
          'parents' => { 'from' => ['parents'], 'related_parents_field_mapping' => true },
          'children' => { 'from' => ['children'], 'related_children_field_mapping' => true }
        }
      end
      let(:field_metadata) do
        { 'GenericWorkResource' =>
          { properties: %w[title], required_terms: [], controlled_vocab_terms: [] } }
      end

      before do
        allow(Bulkrax).to receive(:field_mappings).and_return('Bulkrax::CsvParser' => mappings)
        allow(field_analyzer).to receive(:find_or_create_field_list_for)
          .with(model_name: 'GenericWorkResource')
          .and_return('GenericWorkResource' => { 'properties' => %w[title] })
      end

      it 'does not hit the rescue branch' do
        expect(Rails.logger).not_to receive(:error).with(/error building valid headers/)
        host.build_valid_validation_headers(mapping_manager, field_analyzer,
                                            %w[GenericWorkResource], mappings, field_metadata)
      end

      it 'includes the core visibility and embargo columns' do
        result = host.build_valid_validation_headers(mapping_manager, field_analyzer,
                                                    %w[GenericWorkResource], mappings, field_metadata)
        expect(result).to include('visibility', 'embargo_release_date',
                                  'visibility_during_embargo', 'visibility_after_embargo')
      end
    end

    # Regression: ColumnBuilder emits only the first `from:` alias per
    # non-property key (core/file/relationship). When a tenant maps `file`
    # as `from: ['item', 'file']`, a CSV header `file` was wrongly flagged
    # unrecognised because only `item` made it into valid_headers.
    context 'when a non-property mapping has multiple `from:` aliases' do
      let(:mapping_manager) { Bulkrax::CsvTemplate::MappingManager.new }
      let(:field_analyzer)  { instance_double(Bulkrax::CsvTemplate::FieldAnalyzer) }
      let(:mappings) do
        {
          'title' => { 'from' => ['title'] },
          'file' => { 'from' => %w[item file], 'split' => '\\|' },
          'parents' => { 'from' => ['parents'], 'related_parents_field_mapping' => true },
          'children' => { 'from' => ['children'], 'related_children_field_mapping' => true }
        }
      end
      let(:field_metadata) do
        { 'GenericWorkResource' =>
          { properties: %w[title], required_terms: [], controlled_vocab_terms: [] } }
      end

      before do
        allow(Bulkrax).to receive(:field_mappings).and_return('Bulkrax::CsvParser' => mappings)
        allow(field_analyzer).to receive(:find_or_create_field_list_for)
          .with(model_name: 'GenericWorkResource')
          .and_return('GenericWorkResource' => { 'properties' => %w[title] })
      end

      it 'includes every `from:` alias for the file mapping' do
        result = host.build_valid_validation_headers(mapping_manager, field_analyzer,
                                                    %w[GenericWorkResource], mappings, field_metadata)
        expect(result).to include('item', 'file')
      end
    end
  end

  describe '#resolve_validation_key' do
    let(:mapping_manager) { Bulkrax::CsvTemplate::MappingManager.new }
    let(:mappings) do
      {
        'title' => { 'from' => ['title'] },
        'parents' => { 'from' => %w[collection parents], 'related_parents_field_mapping' => true },
        'children' => { 'from' => ['children'], 'related_children_field_mapping' => true },
        'source_identifier' => { 'from' => ['source_identifier'], 'source_identifier' => true }
      }
    end

    before { allow(Bulkrax).to receive(:field_mappings).and_return('Bulkrax::CsvParser' => mappings) }

    context 'with a flag-resolved mapping that has multiple `from:` aliases' do
      it 'resolves to the alias that appears in the CSV headers (canonical present)' do
        key = host.resolve_validation_key(mapping_manager,
                                          flag: 'related_parents_field_mapping',
                                          headers: %w[parents title],
                                          default: :parents)
        expect(key).to eq(:parents)
      end

      it 'resolves to the alias that appears in the CSV headers (alias present)' do
        key = host.resolve_validation_key(mapping_manager,
                                          flag: 'related_parents_field_mapping',
                                          headers: %w[collection title],
                                          default: :parents)
        expect(key).to eq(:collection)
      end

      it 'falls back to the first `from:` alias when no candidate matches the headers' do
        key = host.resolve_validation_key(mapping_manager,
                                          flag: 'related_parents_field_mapping',
                                          headers: %w[title],
                                          default: :parents)
        expect(key).to eq(:collection)
      end
    end
  end

  describe '#find_unrecognized_validation_headers (respects all `from` aliases)' do
    let(:mappings) do
      {
        'creator' => { 'from' => %w[author creator], 'split' => '\\|' },
        'resource_type' => { 'from' => ['type', 'resource type'], 'split' => '\\|' },
        'title' => { 'from' => ['title'], 'split' => '\\|' }
      }
    end
    let(:mapping_manager) { Bulkrax::CsvTemplate::MappingManager.new }
    let(:field_analyzer)  { instance_double(Bulkrax::CsvTemplate::FieldAnalyzer) }
    let(:field_metadata)  do
      { 'GenericWorkResource' =>
        { properties: %w[title creator resource_type], required_terms: [], controlled_vocab_terms: [] } }
    end

    before do
      allow(Bulkrax).to receive(:field_mappings).and_return('Bulkrax::CsvParser' => mappings)
      allow(field_analyzer).to receive(:find_or_create_field_list_for)
        .with(model_name: 'GenericWorkResource')
        .and_return('GenericWorkResource' => { 'properties' => %w[title creator resource_type] })
    end

    def valid_headers
      host.build_valid_validation_headers(mapping_manager, field_analyzer,
                                          %w[GenericWorkResource], mappings, field_metadata)
    end

    def unrecognized(headers)
      host.find_unrecognized_validation_headers(headers, valid_headers,
                                                mapping_manager: mapping_manager,
                                                field_metadata: field_metadata)
    end

    it 'does not flag a header matching a non-first `from` alias ("creator")' do
      expect(unrecognized(%w[title creator])).not_to have_key('creator')
    end

    it 'does not flag a header matching a non-first `from` alias ("resource_type")' do
      expect(unrecognized(%w[title resource_type])).not_to have_key('resource_type')
    end

    context 'when a header also feeds a mapping that is not a model property' do
      let(:mappings) do
        {
          'author_note' => { 'from' => ['author'] },
          'creator' => { 'from' => %w[creator author] },
          'title' => { 'from' => ['title'] }
        }
      end

      it 'does not flag it, or its numbered form' do
        expect(unrecognized(%w[title author author_1])).to be_empty
      end
    end

    it 'does not flag a column numbered with a prefix ("1_creator")' do
      expect(unrecognized(%w[title 1_creator])).not_to have_key('1_creator')
    end

    it 'still flags a header that matches no alias of any known property' do
      expect(unrecognized(%w[title totally_made_up])).to have_key('totally_made_up')
    end

    # `nested_attributes: true` mappings (introduced for objects whose form
    # populator strips the bare property name) emit data through the
    # `<object>_attributes` key. The CSV side still uses the per-child
    # column names (e.g. `redirect_path`, `redirect_display_url`) — both
    # bare and numbered — and the validator must accept both forms.
    context 'when a mapping declares nested_attributes: true' do
      let(:mappings) do
        {
          'title' => { 'from' => ['title'], 'split' => '\\|' },
          'path' => { 'from' => ['redirect_path'], 'object' => 'redirects', 'nested_attributes' => true },
          'display_url' => { 'from' => ['redirect_display_url'], 'object' => 'redirects', 'nested_attributes' => true }
        }
      end
      let(:field_metadata) do
        { 'GenericWorkResource' =>
          { properties: %w[title redirects], required_terms: [], controlled_vocab_terms: [] } }
      end

      before do
        allow(field_analyzer).to receive(:find_or_create_field_list_for)
          .with(model_name: 'GenericWorkResource')
          .and_return('GenericWorkResource' => { 'properties' => %w[title redirects] })
      end

      it 'does not flag the bare per-child column name' do
        expect(unrecognized(%w[title redirect_path])).not_to have_key('redirect_path')
      end

      it 'does not flag a numbered per-child column' do
        expect(unrecognized(%w[title redirect_path_1])).not_to have_key('redirect_path_1')
      end

      it 'does not flag any of the per-child columns together' do
        result = unrecognized(%w[title redirect_path_1 redirect_display_url_1 redirect_path_2 redirect_display_url_2])
        expect(result).to be_empty
      end

      it 'still flags an unrelated column even when nested_attributes mappings are present' do
        expect(unrecognized(%w[title redirect_path totally_made_up])).to have_key('totally_made_up')
      end
    end

    # Bulkrax ships `rights_statement` with `generated: true`. The validator
    # must still honour its `from:` aliases so a CSV with a `rights` column
    # isn't flagged as unrecognised (and, via #find_missing_required_headers,
    # `rights_statement` isn't reported missing when `rights` is present).
    context 'when a mapping is flagged generated: true' do
      let(:mappings) do
        {
          'title' => { 'from' => ['title'], 'split' => '\\|' },
          'rights_statement' => { 'from' => %w[rights rights_statement], 'split' => '\\|', 'generated' => true }
        }
      end
      let(:field_metadata) do
        { 'GenericWorkResource' =>
          { properties: %w[title rights_statement], required_terms: ['rights_statement'], controlled_vocab_terms: [] } }
      end

      before do
        allow(field_analyzer).to receive(:find_or_create_field_list_for)
          .with(model_name: 'GenericWorkResource')
          .and_return('GenericWorkResource' => { 'properties' => %w[title rights_statement] })
      end

      it 'does not flag a `from:` alias ("rights") as unrecognised' do
        expect(unrecognized(%w[title rights])).not_to have_key('rights')
      end

      it 'does not report rights_statement as missing when `rights` alias is present' do
        missing = host.find_missing_required_headers(%w[title rights], field_metadata, mapping_manager)
        expect(missing).to be_empty
      end
    end
  end

  describe '#find_missing_required_headers' do
    let(:mapping_manager) { Bulkrax::CsvTemplate::MappingManager.new }
    let(:field_metadata) do
      { 'GenericWorkResource' => { properties: %w[title creator], required_terms: %w[title creator], controlled_vocab_terms: [] } }
    end

    before { allow(Bulkrax).to receive(:field_mappings).and_return('Bulkrax::CsvParser' => mappings) }

    context 'when a numbered column uses a `from:` alias' do
      let(:mappings) { { 'title' => { 'from' => ['title'] }, 'creator' => { 'from' => %w[author creator] } } }

      it 'counts `author_1` as the creator column' do
        expect(host.find_missing_required_headers(%w[title_1 author_1], field_metadata, mapping_manager)).to be_empty
      end
    end

    context 'when a column is numbered with a prefix' do
      let(:mappings) { { 'title' => { 'from' => ['title'] }, 'creator' => { 'from' => %w[author creator] } } }

      it 'counts `1_author` as the creator column' do
        expect(host.find_missing_required_headers(%w[title 1_author], field_metadata, mapping_manager)).to be_empty
      end
    end

    context 'when one header feeds two mappings' do
      let(:mappings) { { 'creator' => { 'from' => ['author'] }, 'title' => { 'from' => ['creator'] } } }

      it 'counts the header for every field it feeds' do
        expect(host.find_missing_required_headers(%w[creator], field_metadata, mapping_manager)).to be_empty
      end
    end

    context 'when a required field has no column' do
      let(:mappings) { { 'title' => { 'from' => ['title'] }, 'creator' => { 'from' => %w[author creator] } } }

      it 'reports it' do
        expect(host.find_missing_required_headers(%w[title], field_metadata, mapping_manager))
          .to eq([{ model: 'GenericWorkResource', field: 'creator' }])
      end
    end
  end

  describe '#models_to_validate' do
    let(:headers) { %w[source_identifier model title] }

    around do |example|
      original = Bulkrax.default_work_type
      Bulkrax.default_work_type = 'StillImage'
      example.run
      Bulkrax.default_work_type = original
    end

    it 'counts a model alias column as the model column' do
      csv_data = [{ model: 'DigitalCollection' }]

      expect(host.models_to_validate(csv_data, %w[source_identifier title work_type], model_headers: %w[work_type model]))
        .to eq(['DigitalCollection'])
    end

    it 'is the models the rows name when every row names one' do
      csv_data = [{ model: 'DigitalCollection' }, { model: 'Book' }]

      expect(host.models_to_validate(csv_data, headers)).to contain_exactly('DigitalCollection', 'Book')
    end

    it 'adds the default work type when a row leaves the model blank' do
      csv_data = [{ model: 'DigitalCollection' }, { model: '' }]

      expect(host.models_to_validate(csv_data, headers)).to contain_exactly('DigitalCollection', 'StillImage')
    end

    it 'adds the default work type when the sheet has no model column' do
      csv_data = [{ model: nil }]

      expect(host.models_to_validate(csv_data, %w[source_identifier title])).to eq(['StillImage'])
    end

    it 'is empty when there is no default work type and no row names a model' do
      Bulkrax.default_work_type = nil

      expect(host.models_to_validate([{ model: '' }], headers)).to be_empty
    end
  end

  describe '#resolve_children_split_pattern' do
    it 'returns nil when no split is configured for children' do
      mappings = {}
      expect(host.resolve_children_split_pattern(mappings)).to be_nil
    end

    it 'returns nil when children mapping has no split key' do
      mappings = { 'children' => { 'from' => ['children'] } }
      expect(host.resolve_children_split_pattern(mappings)).to be_nil
    end

    it 'returns DEFAULT_MULTI_VALUE_ELEMENT_SPLIT_ON when split is true' do
      mappings = { 'children' => { 'split' => true } }
      expect(host.resolve_children_split_pattern(mappings))
        .to eq(Bulkrax::DEFAULT_MULTI_VALUE_ELEMENT_SPLIT_ON)
    end

    it 'treats a String split value as a regex source (matching ApplicationMatcher)' do
      # The shared SplitPatternCoercion.coerce contract: any String becomes
      # Regexp.new(str). This keeps relationship-field splitting consistent
      # with the long-standing ApplicationMatcher#process_split behaviour.
      mappings = { 'children' => { 'split' => ';' } }
      result   = host.resolve_children_split_pattern(mappings)
      expect(result).to be_a(Regexp)
      expect('a;b;c'.split(result)).to eq(%w[a b c])
    end
  end

  # Hyku persists field_mapping as JSON; a Regexp configured via the UI
  # serialises to its `Regexp#to_s` form (e.g. "(?-mix:\\s*[;|]\\s*)",
  # "(?i-mx:foo)", etc. — any valid Regexp is fair game) and round-trips
  # back as a String. Callers pass the result of these resolvers into
  # String#split, which treats a String argument as a literal substring,
  # so a serialised Regexp never matches real content and cells are never
  # split. The resolver must coerce any `Regexp#to_s`-shaped String back
  # into an equivalent Regexp.
  #
  # We exercise a representative set of Regexp forms rather than pinning to
  # one particular delimiter, so the fix is general rather than tailored to
  # the one pattern that prompted this bug report.
  # Each case pairs an original Regexp with a sample String whose split
  # result we can predict. We only care that the coerced Regexp splits the
  # same way as the original — the internal `.source` / `.options` may
  # legitimately differ (Regexp.new of a "(?-mix:...)" string keeps the
  # wrapper), so assert behaviour rather than internal representation.
  shared_examples 'coerces a serialised Regexp back into a Regexp' do |resolver, key|
    {
      /\s*[;|]\s*/ => ['coll1 | coll2', %w[coll1 coll2]], # original bug repro
      /\|/ => ['a|b|c',         %w[a b c]], # plain pipe
      /,\s*/ => ['a, b, c', %w[a b c]], # comma + optional space
      /\A\s*foo\s*\z/i => ['FOO', []] # flagged (case-insensitive): split consumes entire string
    }.each do |original, (sample, expected_split)|
      it "rebuilds a Regexp that splits like #{original.inspect} (serialised as #{original.to_s.inspect})" do
        mappings = { key.to_s => { 'split' => original.to_s } }
        result   = host.public_send(resolver, mappings)
        expect(result).to be_a(Regexp)
        expect(sample.split(result)).to eq(sample.split(original))
        expect(sample.split(result)).to eq(expected_split)
      end
    end
  end

  describe '#resolve_parent_split_pattern (JSON-serialised Regexp)' do
    include_examples 'coerces a serialised Regexp back into a Regexp',
                     :resolve_parent_split_pattern, :parents
  end

  describe '#resolve_children_split_pattern (JSON-serialised Regexp)' do
    include_examples 'coerces a serialised Regexp back into a Regexp',
                     :resolve_children_split_pattern, :children
  end

  describe 'relationship split patterns across mapping shapes' do
    it 'reads a children split stored as symbol options under a string key' do
      mappings = { 'children' => { from: ['children'], related_children_field_mapping: true, split: '\|' } }
      expect('w1|w2'.split(host.resolve_children_split_pattern(mappings))).to eq(%w[w1 w2])
    end

    it 'reads a parents split stored under symbol keys' do
      mappings = { 'parents' => { from: ['parents'], split: '\|', related_parents_field_mapping: true } }
      expect('c1|c2'.split(host.resolve_parent_split_pattern(mappings))).to eq(%w[c1 c2])
    end

    it 'reads the parents split from the flagged mapping, whatever its key' do
      mappings = { 'collection' => { 'from' => ['collection'], 'split' => ';', 'related_parents_field_mapping' => true } }
      expect('c1;c2'.split(host.resolve_parent_split_pattern(mappings))).to eq(%w[c1 c2])
    end

    it 'reads the children split from the flagged mapping, whatever its key' do
      mappings = { 'members' => { from: ['members'], split: ';', related_children_field_mapping: true } }
      expect('w1;w2'.split(host.resolve_children_split_pattern(mappings))).to eq(%w[w1 w2])
    end
  end

  describe '#build_relationship_graph' do
    let(:mappings) { {} }

    def record(source_identifier, parent: nil, children: nil, raw_row: {})
      { source_identifier: source_identifier, parent: parent, children: children, raw_row: raw_row }
    end

    def graph(csv_data)
      host.build_relationship_graph(csv_data, mappings)
    end

    it "leaves out a delete row's relationships, which the import never records" do
      data = [record('a', parent: 'b').merge(deleting: true), record('b', children: 'a').merge(deleting: true), record('c', parent: 'a')]
      expect(graph(data)).to eq('c' => ['a'])
    end

    context 'with only parent declarations' do
      it 'maps each record to its declared parents' do
        data = [record('child', parent: 'parent1'), record('parent1')]
        expect(graph(data)).to include('child' => ['parent1'], 'parent1' => [])
      end
    end

    context 'with suffixed parent columns (parents_1, parents_2)' do
      it 'includes all suffixed parent values' do
        data = [
          record('child', raw_row: { 'parents_1' => 'p1', 'parents_2' => 'p2' }),
          record('p1'),
          record('p2')
        ]
        result = graph(data)
        expect(result['child']).to contain_exactly('p1', 'p2')
      end
    end

    context 'with only children declarations' do
      it 'inverts children into parent edges on the child records' do
        data = [record('parent1', children: 'child1'), record('child1')]
        result = graph(data)
        expect(result['child1']).to include('parent1')
      end
    end

    context 'with suffixed children columns (children_1, children_2)' do
      it 'inverts all suffixed children into parent edges' do
        data = [
          record('parent1', raw_row: { 'children_1' => 'c1', 'children_2' => 'c2' }),
          record('c1'),
          record('c2')
        ]
        result = graph(data)
        expect(result['c1']).to include('parent1')
        expect(result['c2']).to include('parent1')
      end
    end

    context 'with a cycle declared via children columns (matching rel-circular-ref.csv pattern)' do
      # child1 declares children=child2; child2 declares children=child1
      # After inversion: child1 → [child2] and child2 → [child1]
      it 'builds a graph that allows cycle detection to flag both nodes' do
        data = [
          record('parent1'),
          record('parent2'),
          record('child1', children: 'child2', raw_row: { 'parents_1' => 'parent1', 'parents_2' => 'parent2' }),
          record('child2', children: 'child1')
        ]
        result = graph(data)
        expect(result['child1']).to include('child2')
        expect(result['child2']).to include('child1')
      end
    end

    context 'when a child is already declared as a parent of the same record' do
      it 'does not add duplicate edges' do
        data = [
          record('a', parent: 'b'),
          record('b', children: 'a')
        ]
        result = graph(data)
        expect(result['a'].count('b')).to eq(1)
      end
    end

    context 'with blank source_identifier' do
      it 'skips the record' do
        data = [record(nil, parent: 'p1'), record('p1')]
        result = graph(data)
        expect(result.keys).not_to include(nil)
      end
    end
  end

  describe '#build_find_existing_record' do
    let(:raw_row) { { 'source_identifier' => 'src-1', 'model' => 'Image' } }
    let(:row) { { source_identifier: 'src-1', model: raw_row['model'], raw_row: raw_row } }
    let(:find_existing_record) { host.build_find_existing_record({}) }

    before do
      stub_const('Image', Class.new)
      allow(Bulkrax).to receive(:field_mappings).and_return('Bulkrax::CsvParser' => {})
      allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(nil)
    end

    it "looks the row up as the importer does, in the row's model" do
      find_existing_record.call(row)
      expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import)
        .with(id: nil, source_identifier: 'src-1', klass: Image, search_field: 'source_sim', name_field: 'source')
    end

    it 'resolves the model name the way the importer does' do
      stub_const('GenericWork', Class.new)
      raw_row['model'] = 'Generic Work'
      find_existing_record.call(row)
      expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).with(hash_including(klass: GenericWork))
    end

    it 'uses the default work type for a row without a model' do
      raw_row.delete('model')
      allow(Bulkrax).to receive(:default_work_type).and_return('Image')
      find_existing_record.call(row)
      expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).with(hash_including(klass: Image))
    end

    it 'reports nothing when the import would create a record' do
      expect(find_existing_record.call(row)).to be_nil
    end

    it 'reports a match by source identifier' do
      allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(double(id: 'rec-9'))
      expect(find_existing_record.call(row)).to eq(field: nil, value: 'src-1', record_id: 'rec-9')
    end

    context 'when the row has an id' do
      before { raw_row['id'] = 'rec-1' }

      it 'looks it up by that id and reports the match under the id column' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(double(id: 'rec-1'))
        expect(find_existing_record.call(row)).to eq(field: 'id', value: 'rec-1', record_id: 'rec-1')
        expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).with(hash_including(id: 'rec-1'))
      end

      it 'looks up the id without surrounding spaces, as import reads it' do
        raw_row['id'] = ' rec-1 '
        find_existing_record.call(row)
        expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).with(hash_including(id: 'rec-1'))
      end

      context 'when several columns map to id' do
        let(:find_existing_record) { host.build_find_existing_record({ 'id' => { 'from' => %w[legacy_id id] } }) }

        it 'uses the last of them, as import does' do
          raw_row.replace('legacy_id' => 'rec-A', 'source_identifier' => 'src-1', 'id' => 'rec-B', 'model' => 'Image')
          find_existing_record.call(row)
          expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).with(hash_including(id: 'rec-B'))
        end

        it 'has no id when the last of them is blank' do
          raw_row.replace('id' => 'rec-A', 'source_identifier' => 'src-1', 'legacy_id' => '', 'model' => 'Image')
          find_existing_record.call(row)
          expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).with(hash_including(id: nil))
        end
      end

      it 'ignores the id when its mapping is excluded, as import does' do
        host.build_find_existing_record({ 'id' => { 'from' => ['id'], 'excluded' => true } }).call(row)
        expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).with(hash_including(id: nil))
      end

      it 'reports an id that names no record, which the import cannot update' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import)
          .and_raise(Bulkrax::ObjectFactoryInterface::ObjectNotFoundError)
        expect(find_existing_record.call(row)).to eq(field: 'id', value: 'rec-1', missing: true)
      end
    end

    it 'reports a record of another model, which the import will not update' do
      allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import)
        .and_raise(Bulkrax::ObjectFactoryInterface::ModelMismatchError.new(identifier: 'src-1', existing_model: 'Etd', model: 'Image'))
      expect(find_existing_record.call(row)).to eq(field: nil, value: 'src-1', existing_model: 'Etd', model: 'Image')
    end

    it 'reports a lookup that failed, rather than no match' do
      allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_raise(RuntimeError, 'Solr is down')
      expect(find_existing_record.call(row)).to eq(lookup_failed: true)
    end

    it 'looks each row up once' do
      2.times { find_existing_record.call(row) }
      expect(Bulkrax::ValkyrieObjectFactory).to have_received(:find_for_import).once
    end
  end

  describe '#build_find_record' do
    before do
      allow(Hyrax.query_service).to receive(:find_by).and_raise(Hyrax::ObjectNotFoundError)
      allow(Bulkrax).to receive(:collection_model_class).and_return(Collection)
      allow(Bulkrax).to receive(:curation_concerns).and_return([Work])
      allow(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).and_return(nil)
    end

    context 'when no source_identifier entry exists in the raw mappings' do
      before do
        allow(Bulkrax).to receive(:field_mappings).and_return({ 'Bulkrax::CsvParser' => {} })
      end

      it 'returns a callable lambda' do
        expect(host.build_find_record).to respond_to(:call)
      end

      it 'falls back to "source" with "source_sim" search field' do
        lam = host.build_find_record
        expect(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).with(
          hash_including(search_field: 'source_sim', name_field: 'source')
        ).and_return(nil)
        lam.call('anything')
      end
    end

    context 'when a non-generated source_identifier mapping exists' do
      before do
        allow(Bulkrax).to receive(:field_mappings).and_return({
                                                                'Bulkrax::CsvParser' => {
                                                                  'local_id' => { 'from' => ['source_identifier'], 'source_identifier' => true, 'search_field' => 'local_id_tesim' }
                                                                }
                                                              })
      end

      it 'uses the mapped search_field' do
        lam = host.build_find_record
        expect(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).with(
          hash_including(search_field: 'local_id_tesim', name_field: 'local_id')
        ).and_return(nil)
        lam.call('anything')
      end
    end

    context 'when the source_identifier mapping uses symbol keys' do
      before do
        allow(Bulkrax).to receive(:field_mappings).and_return(
          'Bulkrax::CsvParser' => { 'local_id' => { from: ['source_identifier'], source_identifier: true, search_field: 'local_id_tesim' } }
        )
      end

      it 'uses the mapped identifier and search_field' do
        lam = host.build_find_record
        expect(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).with(
          hash_including(search_field: 'local_id_tesim', name_field: 'local_id')
        ).and_return(nil)
        lam.call('anything')
      end
    end

    context 'when the source_identifier mapping is a generated entry (e.g. bulkrax_identifier)' do
      before do
        allow(Bulkrax).to receive(:field_mappings).and_return({
                                                                'Bulkrax::CsvParser' => {
                                                                  'bulkrax_identifier' => {
                                                                    'from' => ['source_identifier'], 'source_identifier' => true,
                                                                    'generated' => true, 'search_field' => 'bulkrax_identifier_tesim'
                                                                  }
                                                                }
                                                              })
      end

      it 'resolves the identifier and search_field despite generated:true' do
        lam = host.build_find_record
        expect(Bulkrax::ValkyrieObjectFactory).to receive(:search_by_property).with(
          hash_including(search_field: 'bulkrax_identifier_tesim', name_field: 'bulkrax_identifier')
        ).and_return(nil)
        lam.call('star_wars_movie_collection')
      end
    end
  end

  describe '#assemble_result' do
    let(:header_issues) { { unrecognized: {}, empty_columns: [] } }
    let(:csv_data) { [{ source_identifier: 'w1' }] }
    let(:headers) { %w[source_identifier title] }

    def assemble(missing_required:, row_errors: [], notices: [])
      host.send(
        :assemble_result,
        headers: headers, missing_required: missing_required, header_issues: header_issues,
        row_errors: row_errors, csv_data: csv_data,
        collections: [], works: [], file_sets: [], notices: notices
      )
    end

    context 'when only rights_statement is missing' do
      let(:missing_required) { [{ model: 'Work', field: 'rights_statement' }] }

      it 'is valid-with-warnings since rights_statement can be supplied on Step 2' do
        result = assemble(missing_required: missing_required)
        expect(result[:isValid]).to be true
        expect(result[:hasWarnings]).to be true
      end

      it 'is not valid when a row-level error is also present' do
        result = assemble(
          missing_required: missing_required,
          row_errors: [{ severity: 'error', column: 'parent', row: 2 }]
        )
        expect(result[:isValid]).to be false
      end

      it 'stays valid-with-warnings when only row-level warnings are present' do
        result = assemble(
          missing_required: missing_required,
          row_errors: [{ severity: 'warning', column: 'source_identifier', row: 2 }]
        )
        expect(result[:isValid]).to be true
        expect(result[:hasWarnings]).to be true
      end
    end

    context 'when another required field is missing alongside rights_statement' do
      it 'is not valid — the Step 2 fallback only covers rights_statement' do
        result = assemble(missing_required: [
                            { model: 'Work', field: 'rights_statement' },
                            { model: 'Work', field: 'title' }
                          ])
        expect(result[:isValid]).to be false
      end
    end
  end
end
