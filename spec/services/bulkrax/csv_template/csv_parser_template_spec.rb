# frozen_string_literal: true

require 'rails_helper'

# Tests for template generation and validation via CsvParser,
# which replaced CsvValidationService as the entry point.
RSpec.describe Bulkrax::CsvParser do
  let(:csv_content) do
    <<~CSV
      source_identifier,title,creator,model,parents,file,description
      work1,Test Work 1,Author 1,GenericWork,,image1.jpg,A test work
      work2,Test Work 2,Author 2,GenericWork,col1,,Another work
      col1,Test Collection,,,,,A collection
      fs1,File Set 1,,,work1,document.pdf,A file set
    CSV
  end

  let(:csv_file) do
    file = Tempfile.new(['test', '.csv'])
    file.write(csv_content)
    file.rewind
    file
  end

  let(:zip_file) do
    zip = Tempfile.new(['test', '.zip'])
    Zip::File.open(zip.path, create: true) do |zipfile|
      zipfile.get_output_stream('image1.jpg') { |f| f.write('fake image data') }
      zipfile.get_output_stream('document.pdf') { |f| f.write('fake pdf data') }
    end
    zip.rewind
    zip
  end

  after do
    csv_file.close
    csv_file.unlink
    zip_file.close
    zip_file.unlink
  end

  before(:each) do
    stub_bulkrax_models
  end

  describe '.generate_template' do
    context 'when Hyrax is not defined' do
      before { hide_const("Hyrax") }

      it 'raises NameError' do
        expect { described_class.generate_template }.to raise_error(NameError, "Hyrax is not defined")
      end
    end

    context 'when Hyrax is defined' do
      it 'returns a file path when output is file' do
        allow(CSV).to receive(:open).and_return(true)
        allow(FileUtils).to receive(:mkdir_p).and_return(true)

        result = described_class.generate_template(models: ['GenericWork'], output: 'file')
        expect(result.to_s).to be_a(String)
      end

      it 'returns a CSV string when output is csv_string' do
        result = described_class.generate_template(models: ['GenericWork'], output: 'csv_string')
        expect(result).to be_a(String)
      end

      context "with a multi-alias mapping like `file: { from: ['item','file'] }`" do
        before do
          allow(Bulkrax).to receive(:field_mappings).and_return(
            'Bulkrax::CsvParser' => {
              'title' => { 'from' => ['title'] },
              'model' => { 'from' => ['model'] },
              'parents' => { 'from' => ['parents'], 'related_parents_field_mapping' => true },
              'file' => { 'from' => %w[item file] },
              'source_identifier' => { 'from' => ['source_identifier'], 'source_identifier' => true }
            }
          )
        end

        it 'emits one of the file aliases as a column header' do
          template = described_class.generate_template(models: ['GenericWork'], output: 'csv_string')
          headers = template.lines.first.split(',').map(&:strip)
          expect(headers).to include(satisfy { |h| %w[file item].include?(h) })
        end
      end
    end
  end

  describe '.validate_csv' do
    it 'returns validation results hash with expected keys' do
      result = described_class.validate_csv(csv_file: csv_file, zip_file: zip_file)

      expect(result).to be_a(Hash)
      expect(result).to have_key(:headers)
      expect(result).to have_key(:missingRequired)
      expect(result).to have_key(:unrecognized)
      expect(result).to have_key(:rowCount)
      expect(result).to have_key(:isValid)
      expect(result).to have_key(:hasWarnings)
      expect(result).to have_key(:rowErrors)
      expect(result).to have_key(:collections)
      expect(result).to have_key(:works)
      expect(result).to have_key(:fileSets)
      expect(result).to have_key(:totalItems)
    end

    context "when a separate zip holds only the folder of one file set the CSV names" do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,model,file
          work1,Test Work 1,GenericWork,fs1/a.jpg
        CSV
      end
      let(:zip_file) do
        zip = Tempfile.new(['test', '.zip'])
        Zip::File.open(zip.path, create: true) { |zipfile| zipfile.get_output_stream('fs1/a.jpg') { |f| f.write('fake image data') } }
        zip
      end

      it 'finds the file in that folder' do
        result = described_class.validate_csv(csv_file: csv_file, zip_file: zip_file)

        expect(result[:rowErrors].pluck(:category)).not_to include('missing_file_reference')
      end
    end

    context 'when a row names an existing record only by its id' do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,model,id
          work1,Test Work 1,GenericWork,rec-1
        CSV
      end

      it 'warns that the row will update it and marks it existing in the tree' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import)
          .with(hash_including(id: 'rec-1', source_identifier: 'work1', klass: GenericWork)).and_return(double(id: 'rec-1'))
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:rowErrors]).to include(a_hash_including(category: 'existing_source_identifier', column: 'id', value: 'rec-1'))
        expect(result[:works].first[:existing]).to be true
      end
    end

    context "with an admin set the user can't deposit in" do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,creator,model
          work1,Test Work 1,Author 1,GenericWork
        CSV
      end

      it 'blocks the rows that would be deposited there' do
        ability = double('ability')
        admin_set = double('admin set')
        allow(Bulkrax.object_factory).to receive(:find_or_nil).with('as-1').and_return(admin_set)
        allow(ability).to receive(:can?).with(:deposit, admin_set).and_return(false)
        result = described_class.validate_csv(csv_file: csv_file, admin_set_id: 'as-1', ability: ability)
        expect(result[:isValid]).to be false
        expect(result[:rowErrors]).to include(a_hash_including(row: 2, category: 'admin_set_not_depositable', value: 'as-1'))
      end
    end

    context "with a parent collection the user can't deposit in" do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,creator,model,parents
          work1,Test Work 1,Author 1,GenericWork,col-1
        CSV
      end

      it 'blocks the row that would join it' do
        ability = double('ability', can?: true)
        collection = double('collection', id: 'col-1', collection?: true)
        allow(Bulkrax.object_factory).to receive(:find_or_nil).and_call_original
        allow(Bulkrax.object_factory).to receive(:find_or_nil).with('col-1').and_return(collection)
        allow(ability).to receive(:can?).with(:deposit, collection).and_return(false)
        result = described_class.validate_csv(csv_file: csv_file, ability: ability)
        expect(result[:isValid]).to be false
        expect(result[:rowErrors]).to include(a_hash_including(row: 2, category: 'relationship_not_permitted', column: 'parents', value: 'col-1'))
      end

      context 'when every row names it' do
        let(:csv_content) do
          <<~CSV
            source_identifier,title,creator,model,parents
            work1,Test Work 1,Author 1,GenericWork,col-1
            work2,Test Work 2,Author 2,GenericWork,col-1
            work3,Test Work 3,Author 3,GenericWork,col-1
          CSV
        end

        it 'looks the collection up once for the reference checks and once for the permission check' do
          collection = double('collection', id: 'col-1', collection?: true)
          allow(Bulkrax.object_factory).to receive(:find_or_nil).and_call_original
          allow(Bulkrax.object_factory).to receive(:find_or_nil).with('col-1').and_return(collection)
          described_class.validate_csv(csv_file: csv_file, ability: double('ability', can?: true))
          expect(Bulkrax.object_factory).to have_received(:find_or_nil).with('col-1').twice
        end
      end
    end

    context 'with a sheet that only deletes' do
      let(:csv_content) do
        <<~CSV
          source_identifier,model,delete
          work1,GenericWork,true
        CSV
      end

      it 'does not require the metadata columns of the models it deletes' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(double(id: 'rec-1'))
        allow(described_class).to receive(:build_validation_field_metadata).and_return(
          'GenericWork' => { properties: %w[source_identifier title model], required_terms: %w[source_identifier title], controlled_vocab_terms: [] }
        )
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:missingRequired]).to be_empty
        expect(result[:isValid]).to be true
      end
    end

    context 'with a row related by repository id to a row deleted by its source identifier' do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,model,delete,parents
          work1,W1,GenericWork,true,
          work2,W2,GenericWork,,rec-7
        CSV
      end

      it 'reports the relationship' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(nil)
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).with(hash_including(source_identifier: 'work1')).and_return(double(id: 'rec-7'))
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:rowErrors]).to include(a_hash_including(row: 3, category: 'deleted_record_reference', value: 'rec-7'))
      end
    end

    context 'with rows related to a row this import deletes' do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,model,id,delete,parents
          work1,W1,GenericWork,rec-1,true,
          work2,W2,GenericWork,,,work1
          work3,W3,GenericWork,,,rec-1
        CSV
      end

      it 'reports each relationship, by source identifier or id' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(nil)
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).with(hash_including(id: 'rec-1')).and_return(double(id: 'rec-1'))
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:rowErrors]).to include(a_hash_including(row: 3, category: 'deleted_record_reference', value: 'work1'),
                                              a_hash_including(row: 4, category: 'deleted_record_reference', value: 'rec-1'))
        expect(result[:works].select { |w| %w[work2 work3].include?(w[:id]) }.flat_map { |w| w.values_at(:parentIds, :existingParentIds) })
          .to all(be_empty)
      end
    end

    context 'with rows that have an id but no source identifier' do
      let(:csv_content) do
        <<~CSV
          source_identifier,id,title,model,children
          ,rec-1,W1,GenericWork,rec-2
          ,rec-2,W2,GenericWork,
        CSV
      end

      it "identifies each row by its id, so other rows can refer to it" do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(nil)
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:rowErrors].map { |error| error[:category] })
          .not_to include('missing_source_identifier', 'duplicate_source_identifier', 'invalid_child_reference')
      end
    end

    context 'without a source_identifier column, when every row has an id' do
      let(:csv_content) do
        <<~CSV
          id,title,model
          rec-1,W1,GenericWork
          rec-2,W2,GenericWork
        CSV
      end

      it 'does not ask for the column, since each row is identified by its id' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(nil)
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:missingRequired]).not_to include(a_hash_including(field: 'source_identifier'))
      end

      it 'counts the ids toward a required property the source identifier fills' do
        source_field = Bulkrax::FieldResolver.fields_for_header(Bulkrax::CsvTemplate::MappingManager.new.mappings, 'source_identifier').first
        allow_any_instance_of(Bulkrax::CsvTemplate::SchemaAnalyzer).to receive(:required_terms).and_return([source_field]) # rubocop:disable RSpec/AnyInstance
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(nil)
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:missingRequired]).to be_empty
      end
    end

    context 'with an export from another repository' do
      let(:csv_content) do
        <<~CSV
          source_identifier,id,title,model,parents,children
          col1,old-c,Collection,Collection,,old-w
          work1,old-w,Work,GenericWork,old-c,
          ,old-w2,Child work,GenericWork,old-w,
        CSV
      end

      before do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import) do |id:, **|
          raise Bulkrax::ObjectFactoryInterface::ObjectNotFoundError if id.present?
        end
      end

      it 'reports ids that name no record in this repository' do
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:rowErrors]).to include(a_hash_including(row: 2, category: 'existing_record_id_not_found'))
      end

      context 'when the rows are created as new records' do
        let(:result) { described_class.validate_csv(csv_file: csv_file, create_new_records: true) }

        it 'creates every row, and resolves relationships by the ids of other rows' do
          expect(result[:rowErrors].map { |error| error[:category] })
            .not_to include('existing_record_id_not_found', 'invalid_parent_reference', 'invalid_child_reference')
        end

        context 'when two rows share an id' do
          let(:csv_content) do
            <<~CSV
              source_identifier,id,title,model,parents
              work-a,old-1,A,GenericWork,
              work-b,old-1,B,GenericWork,
              child,old-c,C,GenericWork,old-1
            CSV
          end

          it 'reports a reference to that id, which names no one row' do
            expect(result[:rowErrors]).to include(a_hash_including(row: 4, category: 'invalid_parent_reference', value: 'old-1'))
          end
        end

        context "when a row's source identifier is another row's id" do
          let(:csv_content) do
            <<~CSV
              source_identifier,id,title,model,parents
              old-b,old-a,A,GenericWork,
              work-b,old-b,B,GenericWork,
              child,old-c,C,GenericWork,old-b
            CSV
          end

          it 'reads a reference to it as that row, not the row with that id' do
            parents = result[:works].to_h { |item| [item[:id], item[:parentIds]] }
            expect(parents['child']).to eq(['old-b'])
          end
        end

        it 'places each row under the row its relationship names' do
          parents = (result[:collections] + result[:works]).to_h { |item| [item[:id], item[:parentIds]] }
          expect(parents).to include('work1' => ['col1'], 'old-w2' => ['work1'])
        end
      end
    end

    context 'with true/false cells' do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,model,hide_from_catalog_search,delete
          work1,W1,GenericWork,No,No
          work2,W2,GenericWork,maybe,
        CSV
      end

      before do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(nil)
        allow(Bulkrax.object_factory).to receive(:true_false_fields).and_return(['hide_from_catalog_search'])
      end

      it 'reads "No" in delete as not deleting, and reports a value that is neither true nor false' do
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:works].map { |work| work[:deleting] }).to eq([false, false])
        expect(result[:rowErrors]).to contain_exactly(a_hash_including(row: 3, category: 'invalid_true_false', column: 'hide_from_catalog_search', value: 'maybe'))
      end
    end

    context 'with delete rows' do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,model,delete,remove_and_rerun
          work1,Test Work 1,GenericWork,true,
          work2,Test Work 2,GenericWork,true,
          work3,Test Work 3,GenericWork,,
        CSV
      end

      before do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import)
          .and_return(nil)
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import)
          .with(hash_including(source_identifier: 'work1')).and_return(double(id: 'rec-1'))
      end

      it 'accepts the delete and remove_and_rerun columns' do
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:unrecognized].keys).not_to include('delete', 'remove_and_rerun')
      end

      it 'warns about the record it deletes and blocks the row with nothing to delete' do
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:rowErrors]).to include(a_hash_including(row: 2, category: 'delete_record', severity: 'warning'),
                                              a_hash_including(row: 3, category: 'delete_record_not_found', severity: 'error'))
        expect(result[:rowErrors]).not_to include(a_hash_including(category: 'existing_source_identifier'))
        expect(result[:isValid]).to be false
      end

      it 'counts only the delete rows that match a record, and marks every delete row in the tree' do
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:deletionCount]).to eq(1)
        expect(result[:works].map { |w| w[:deleting] }).to eq([true, true, false])
      end

      it 'counts a delete row whose lookup failed, since the import still deletes it' do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import)
          .with(hash_including(source_identifier: 'work1')).and_raise(StandardError, 'Solr is down')

        expect(described_class.validate_csv(csv_file: csv_file)[:deletionCount]).to eq(1)
      end

      it 'counts every delete row when the app does not run DeleteRecord' do
        allow(Bulkrax).to receive(:csv_row_validators).and_return(Bulkrax.csv_row_validators - [Bulkrax::CsvRow::DeleteRecord])

        expect(described_class.validate_csv(csv_file: csv_file)[:deletionCount]).to eq(2)
      end
    end

    context 'with delete rows the import fails' do
      let(:csv_content) do
        <<~CSV
          source_identifier,title,model,id,delete
          work1,W1,GenericWork,,true
          work2,W2,GenericWork,rec-2,true
          work3,W3,GenericWork,rec-3,
          work4,W4,GenericWork,,true
        CSV
      end

      before do
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).and_return(double(id: 'rec-4'))
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).with(hash_including(source_identifier: 'work1'))
                                                                          .and_raise(Bulkrax::ObjectFactoryInterface::ModelMismatchError.new(identifier: 'work1', existing_model: 'Image', model: 'GenericWork'))
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).with(hash_including(id: 'rec-2'))
                                                                          .and_raise(Bulkrax::ObjectFactoryInterface::ObjectNotFoundError)
        allow(Bulkrax::ValkyrieObjectFactory).to receive(:find_for_import).with(hash_including(id: 'rec-3'))
                                                                          .and_raise(Bulkrax::ObjectFactoryInterface::ObjectNotFoundError)
      end

      it 'counts neither a record of another model nor an id that names no record' do
        result = described_class.validate_csv(csv_file: csv_file)
        expect(result[:rowErrors]).to include(a_hash_including(row: 2, category: 'existing_record_model_mismatch'),
                                              a_hash_including(row: 3, category: 'existing_record_id_not_found'),
                                              a_hash_including(row: 4, category: 'existing_record_id_not_found'))
        expect(result[:deletionCount]).to eq(1)
      end

      context 'when two delete rows share a source identifier' do
        let(:csv_content) do
          <<~CSV
            source_identifier,title,model,delete
            work4,W4,GenericWork,true
            work4,W4,GenericWork,true
          CSV
        end

        it 'counts the record once' do
          result = described_class.validate_csv(csv_file: csv_file)
          expect(result[:rowErrors]).to include(a_hash_including(row: 3, category: 'duplicate_source_identifier'))
          expect(result[:deletionCount]).to eq(1)
        end
      end
    end

    it 'extracts headers from CSV' do
      result = described_class.validate_csv(csv_file: csv_file, zip_file: zip_file)
      expect(result[:headers]).to include('source_identifier', 'title', 'creator', 'model', 'parents', 'file', 'description')
    end

    it 'counts rows correctly' do
      result = described_class.validate_csv(csv_file: csv_file, zip_file: zip_file)
      expect(result[:rowCount]).to eq(4)
    end

    it 'provides hierarchical item information' do
      result = described_class.validate_csv(csv_file: csv_file, zip_file: zip_file)
      expect(result[:works]).to be_an(Array)
      expect(result[:collections]).to be_an(Array)
      expect(result[:fileSets]).to be_an(Array)
      expect(result[:totalItems]).to be_a(Numeric)
    end

    it 'emits no file-reference row errors when every referenced file is in the ZIP' do
      result = described_class.validate_csv(csv_file: csv_file, zip_file: zip_file)
      expect(result[:rowErrors]).to be_an(Array)
      expect(result[:rowErrors]).to all(satisfy { |e| e[:category] != 'missing_file_reference' })
    end

    it 'emits a files_referenced_no_zip notice when files are referenced but no zip is uploaded' do
      result = described_class.validate_csv(csv_file: csv_file, zip_file: nil)
      expect(result[:notices]).to include(
        a_hash_including(category: 'files_referenced_no_zip')
      )
    end

    context 'when only rights_statement is missing (suppliable on Step 2)' do
      let(:metadata_only_rights_missing) do
        base = { properties: %w[source_identifier title creator model parents file description], controlled_vocab_terms: [] }
        {
          'GenericWork' => base.merge(required_terms: %w[source_identifier title creator model rights_statement]),
          'Collection' => base.merge(required_terms: %w[source_identifier title])
        }
      end

      before do
        allow(Bulkrax::CsvParser).to receive(:build_validation_field_metadata).and_return(metadata_only_rights_missing)
      end

      it 'treats validation as valid with warnings (isValid: true, hasWarnings: true)' do
        result = described_class.validate_csv(csv_file: csv_file, zip_file: zip_file)
        expect(result[:missingRequired]).to be_present
        expect(result[:missingRequired]).to all(satisfy { |h| h[:field].to_s == 'rights_statement' })
        expect(result[:isValid]).to be true
        expect(result[:hasWarnings]).to be true
      end
    end

    context 'with misspelled headers' do
      let(:csv_content) do
        <<~CSV
          source_idenifier,titel,creater,model,perents,fille,december
          work1,Test Work 1,Author 1,GenericWork,,image1.jpg,A test work
        CSV
      end

      it 'has unrecognized headers' do
        result = described_class.validate_csv(csv_file: csv_file, zip_file: nil)
        expect(result[:unrecognized]).to be_a(Hash)
        expect(result[:unrecognized].keys).to include('source_idenifier', 'titel', 'creater')
      end
    end

    context 'with a blank id column' do
      let(:csv_content) do
        <<~CSV
          source_identifier,id,title,model
          work1,,Test Work 1,GenericWork
        CSV
      end

      it 'accepts the id header and reports no row errors' do
        result = described_class.validate_csv(csv_file: csv_file, zip_file: nil)
        expect(result[:unrecognized].keys).not_to include('id')
        expect(result[:rowErrors]).to be_empty
      end
    end

    context 'with misspelled suffixed headers' do
      # Pre-2026, headers ending in `_<digits>` were unconditionally accepted
      # regardless of the base name. The validator now requires the base name
      # to be recognised, so a typo like `creater_1` is flagged the same way
      # `creater` (without the suffix) is.
      let(:csv_content) do
        <<~CSV
          source_identifier,title,creater_1,creater_2,model
          work1,Test Work 1,Author 1,Author 2,GenericWork
        CSV
      end

      it 'flags a numbered column whose base name is misspelled' do
        result = described_class.validate_csv(csv_file: csv_file, zip_file: nil)
        expect(result[:unrecognized].keys).to include('creater_1')
      end
    end

    context 'when the parents mapping stores its split under symbol keys' do
      before do
        allow(Bulkrax).to receive(:field_mappings).and_return(
          'Bulkrax::CsvParser' => {
            'title' => { 'from' => ['title'] },
            'model' => { 'from' => ['model'] },
            'parents' => { from: ['parents'], split: '\|', related_parents_field_mapping: true },
            'source_identifier' => { 'from' => ['source_identifier'], 'source_identifier' => true }
          }
        )
      end

      it 'splits a multi-parent cell, as import does' do
        csv = StringIO.new("source_identifier,title,model,parents\nc1,C1,Collection,\nc2,C2,Collection,\nw1,W1,GenericWork,c1|c2\n")
        result = described_class.validate_csv(csv_file: csv)
        expect(result[:rowErrors].map { |e| e[:category] }).not_to include('invalid_parent_reference')
      end
    end

    context 'when the `model` mapping reads an aliased column' do
      before do
        allow(Bulkrax).to receive(:field_mappings).and_return(
          'Bulkrax::CsvParser' => {
            'title' => { 'from' => ['title'] },
            'model' => { 'from' => %w[work_type model] },
            'source_identifier' => { 'from' => ['source_identifier'], 'source_identifier' => true }
          }
        )
      end

      let(:aliased_model_csv) do
        StringIO.new("source_identifier,title,work_type,model\nc1,Coll,Collection,\nw1,Work,,GenericWork\n")
      end

      it 'reads each row model from the first alias with a value, as import does' do
        result = described_class.validate_csv(csv_file: aliased_model_csv)
        expect(result[:collections].map { |c| c[:id] }).to eq(['c1'])
        expect(result[:works].map { |w| w[:id] }).to eq(['w1'])
      end

      it 'takes the last model column with a value, as import does' do
        csv = StringIO.new("source_identifier,title,model,work_type\nx1,X,GenericWork,Collection\n")
        result = described_class.validate_csv(csv_file: csv)
        expect(result[:collections].map { |c| c[:id] }).to eq(['x1'])
      end

      it 'reads a numbered model column without reporting the model column missing' do
        result = described_class.validate_csv(csv_file: StringIO.new("source_identifier,title,work_type_1\nc1,Coll,Collection\n"))
        expect(result[:collections].map { |c| c[:id] }).to eq(['c1'])
        expect(result[:notices]).to all(satisfy { |n| n[:field] != 'model' })
      end

      it 'checks only the models the rows name when an alias column holds them' do
        allow(described_class).to receive(:build_validation_field_metadata).and_call_original
        described_class.validate_csv(csv_file: StringIO.new("source_identifier,title,work_type\nc1,Coll,Collection\n"))
        expect(described_class).to have_received(:build_validation_field_metadata).with(['Collection'], anything)
      end

      it 'does not report the model column as missing' do
        result = described_class.validate_csv(csv_file: StringIO.new("source_identifier,title,work_type\nc1,Coll,Collection\n"))
        expect(result[:notices]).to all(satisfy { |n| n[:field] != 'model' })
      end
    end

    context 'source_identifier generation' do
      context 'when fill_in_blank_source_identifiers is not configured' do
        before { allow(Bulkrax).to receive(:fill_in_blank_source_identifiers).and_return(nil) }

        it 'does not include source_identifier in missingRequired when the column is present' do
          result = described_class.validate_csv(csv_file: csv_file, zip_file: nil)
          source_id_missing = result[:missingRequired].any? { |h| h[:field].to_s == 'source_identifier' }
          expect(source_id_missing).to be false
        end

        it 'treats a missing source_identifier column as an error' do
          csv_without_source_id = Tempfile.new(['no_source_id', '.csv'])
          csv_without_source_id.write("title,model\nTest Work,GenericWork\n")
          csv_without_source_id.rewind

          result = described_class.validate_csv(csv_file: csv_without_source_id, zip_file: nil)
          expect(result[:isValid]).to be false
          expect(result[:missingRequired]).to include(a_hash_including(field: 'source_identifier'))
        ensure
          csv_without_source_id.close
          csv_without_source_id.unlink
        end
      end

      context 'when fill_in_blank_source_identifiers is configured' do
        before do
          allow(Bulkrax).to receive(:fill_in_blank_source_identifiers)
            .and_return(->(_parser, _index) { SecureRandom.uuid })
        end

        it 'does not include source_identifier in missingRequired even when the column is present' do
          result = described_class.validate_csv(csv_file: csv_file, zip_file: nil)
          source_id_missing = result[:missingRequired].any? { |h| h[:field].to_s == 'source_identifier' }
          expect(source_id_missing).to be false
        end

        it 'does not treat a missing source_identifier column as an error' do
          csv_without_source_id = Tempfile.new(['no_source_id', '.csv'])
          csv_without_source_id.write("title,model\nTest Work,GenericWork\n")
          csv_without_source_id.rewind

          result = described_class.validate_csv(csv_file: csv_without_source_id, zip_file: nil)
          expect(result[:isValid]).to be true
          source_id_missing = result[:missingRequired].any? { |h| h[:field].to_s == 'source_identifier' }
          expect(source_id_missing).to be false
        ensure
          csv_without_source_id.close
          csv_without_source_id.unlink
        end
      end
    end
  end

  describe 'TemplateContext' do
    let(:template_context) { Bulkrax::CsvParser::CsvTemplateGeneration::TemplateContext.new(models: ['GenericWork']) }

    it 'initializes with models' do
      expect(template_context.all_models).to eq(['GenericWork'])
    end

    it 'initializes mapping manager' do
      expect(template_context.mappings).to be_a(Hash)
    end

    it 'initializes field analyzer' do
      expect(template_context.field_analyzer).to be_a(Bulkrax::CsvTemplate::FieldAnalyzer)
    end

    describe '#to_csv_string' do
      it 'returns a CSV string' do
        result = template_context.to_csv_string
        expect(result).to be_a(String)
      end
    end

    describe '#to_file' do
      let(:temp_path) { Rails.root.join('tmp', 'test_template.csv') }

      after do
        FileUtils.rm_f(temp_path) if File.exist?(temp_path)
      end

      it 'returns a file path' do
        allow(CSV).to receive(:open).and_return(true)
        allow(FileUtils).to receive(:mkdir_p).and_return(true)
        result = template_context.to_file(file_path: temp_path.to_s)
        expect(result).to eq(temp_path.to_s)
      end
    end

    describe '#field_metadata_for_all_models' do
      it 'returns metadata hash for all models' do
        metadata = template_context.field_metadata_for_all_models
        expect(metadata).to be_a(Hash)
        expect(metadata).to have_key('GenericWork')
        expect(metadata['GenericWork']).to have_key(:properties)
        expect(metadata['GenericWork']).to have_key(:required_terms)
        expect(metadata['GenericWork']).to have_key(:controlled_vocab_terms)
      end
    end
  end
end
