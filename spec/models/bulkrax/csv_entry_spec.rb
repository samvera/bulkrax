# frozen_string_literal: true
# rubocop: disable Metrics/BlockLength

require 'rails_helper'

module Bulkrax
  RSpec.describe CsvEntry, type: :model do
    describe '.read_data' do
      before do
        allow(Bulkrax.object_factory).to receive(:search_by_property).and_return(nil)
      end
      it 'handles mixed case and periods for column names' do
        path = File.expand_path('../../fixtures/csv/mixed-case.csv', __dir__)
        data = described_class.read_data(path)
        expect(data.headers).to match_array([
                                              "title".to_sym,
                                              "title.alternate".to_sym,
                                              "collection.isPartOf".to_sym,
                                              "source_location".to_sym
                                            ])
      end

      it 'skips lines that do not have data' do
        path = File.expand_path('../../fixtures/csv/with_empty_rows.csv', __dir__)
        data = described_class.read_data(path)
        expect(data.count).to eq(2)
      end

      it 'handles a CSV that if we used a skip_lines option would never finishing parsing the CSV' do
        path = File.expand_path('../../fixtures/csv/entry-causing-problems-in-2.7.6.csv', __dir__)
        data = described_class.read_data(path)
        expect(data.count).to eq(1)
      end
      context 'without a path' do
        it 'raises an error' do
          expect { described_class.read_data(nil) }.to raise_error(CsvEntry::CsvPathError, 'CSV path empty')
        end
      end

      context 'when the CSV is not UTF-8' do
        let(:path) { File.expand_path('../../fixtures/csv/windows_1252.csv', __dir__) }

        it 'asks for a UTF-8 CSV and names the first bad row' do
          expect { described_class.read_data(path) }
            .to raise_error(Bulkrax::CsvReadError, /isn't saved as UTF-8.*row 2/)
        end

        it 'can still be rescued as a CSV::MalformedCSVError, keeping the line number' do
          expect { described_class.read_data(path) }.to raise_error(CSV::MalformedCSVError) { |error|
            expect(error.line_number).to eq(2)
            expect(error.message).to eq(I18n.t('bulkrax.importer.csv_read.errors.invalid_encoding', row: 2))
          }
        end

        it 'recognizes the encoding problem from older csv gems, which raise a plain MalformedCSVError' do
          allow(CSV).to receive(:read).and_raise(CSV::MalformedCSVError.new('Invalid byte sequence in UTF-8 in line 2.', 2))
          expect { described_class.read_data(path) }
            .to raise_error(Bulkrax::CsvReadError, /isn't saved as UTF-8.*row 2/)
        end

        it 'says the same for an uploaded file' do
          File.open(path) do |upload|
            expect { described_class.read_data(upload) }
              .to raise_error(Bulkrax::CsvReadError, /isn't saved as UTF-8.*row 2/)
          end
        end

        context 'when an earlier quoted cell spans two lines' do
          around do |example|
            Tempfile.create(['multiline', '.csv'], binmode: true) do |file|
              file.write("a,b\n\"x\ny\",z\nw,R\xE9my\n".b)
              file.flush
              @multiline_path = file.path
              example.run
            end
          end

          it 'names the spreadsheet row, not the line in the file' do
            expect { described_class.read_data(@multiline_path) }
              .to raise_error(Bulkrax::CsvReadError, /isn't saved as UTF-8.*row 3\)/)
          end

          it 'names the spreadsheet row for an uploaded file' do
            File.open(@multiline_path, 'rb') do |upload|
              expect { described_class.read_data(upload) }
                .to raise_error(Bulkrax::CsvReadError, /isn't saved as UTF-8.*row 3\)/)
            end
          end
        end
      end

      context 'when the CSV cannot be parsed' do
        let(:path) { File.expand_path('../../fixtures/csv/malformed.csv', __dir__) }

        it 'says the CSV could not be read and why' do
          expect { described_class.read_data(path) }
            .to raise_error(Bulkrax::CsvReadError, /couldn't be read.*line 1/)
        end
      end

      it 'reads a UTF-8 CSV that starts with a byte-order mark' do
        Tempfile.create(['bom', '.csv']) do |file|
          file.write("\xEF\xBB\xBFsource_identifier,title\nw1,Saint Rémy\n")
          file.flush
          data = described_class.read_data(file.path)
          expect(data.headers).to eq(%i[source_identifier title])
          expect(data.first[:title]).to eq('Saint Rémy')
        end
      end
    end

    describe '.read_first_row' do
      it 'asks for a UTF-8 CSV when the first row is not UTF-8' do
        path = File.expand_path('../../fixtures/csv/windows_1252.csv', __dir__)
        expect { described_class.read_first_row(path) }
          .to raise_error(Bulkrax::CsvReadError, /isn't saved as UTF-8.*row 2/)
      end
    end

    describe '.data_for_entry' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv, :with_relationships_mappings) }
      let(:parser) { importer.parser }

      # Simulate a CSV::Row with a custom-named column mapped to 'parents'/'children'
      def make_row(hash)
        headers = hash.keys
        CSV::Row.new(headers, hash.values_at(*headers))
      end

      context 'when the parents column uses the default name "parents"' do
        it 'does not alias raw_data[:parents] (already correct key)' do
          row = make_row({ source_identifier: '1', title: 'test', parents: 'parent_1' })
          result = described_class.data_for_entry(row, nil, parser)
          expect(result[:parents]).to eq('parent_1')
        end
      end

      context 'when the parents column uses a custom name matching the field mapping' do
        it 'aliases the custom column to raw_data[:parents]' do
          row = make_row({ source_identifier: '1', title: 'test', parents_column: 'parent_1' })
          result = described_class.data_for_entry(row, nil, parser)
          expect(result[:parents]).to eq('parent_1')
        end
      end

      context 'when the children column uses the default name "children"' do
        it 'does not alias raw_data[:children] (already correct key)' do
          row = make_row({ source_identifier: '1', title: 'test', children: 'child_1' })
          result = described_class.data_for_entry(row, nil, parser)
          expect(result[:children]).to eq('child_1')
        end
      end

      context 'when the children column uses a custom name matching the field mapping' do
        it 'aliases the custom column to raw_data[:children]' do
          row = make_row({ source_identifier: '1', title: 'test', children_column: 'child_1' })
          result = described_class.data_for_entry(row, nil, parser)
          expect(result[:children]).to eq('child_1')
        end
      end

      context 'when both parents and children use custom column names' do
        it 'aliases both to their standard keys' do
          row = make_row({ source_identifier: '1', title: 'test', parents_column: 'parent_1', children_column: 'child_1' })
          result = described_class.data_for_entry(row, nil, parser)
          expect(result[:parents]).to eq('parent_1')
          expect(result[:children]).to eq('child_1')
        end
      end
    end

    context 'AttributeBuilderMethod.for' do
      # Why is this spec here?  Because we have a LOT of before blocks that are saying stubbing and
      # allowing different things.  When I had this method in a more logical place, it was getting
      # the following error:
      #
      #   ArgumentError: Cannot proxy frozen objects. Symbols such as build_value cannot be mocked
      #                  or stubbed.
      context 'with valid field that is declared as an object but model skips object' do
        let(:my_model) { FileSet }
        let(:hyrax_record) { my_model.new }
        let(:value) { { object: "creator", skip_object_for_model_names: [my_model.model_name.name.to_s] } }
        let(:entry) do
          double(described_class,
                 hyrax_record: hyrax_record,
                 related_parents_parsed_mapping: 'parents',
                 related_children_parsed_mapping: 'children',
                 factory_class: my_model,
                 field_supported?: true)
        end
        subject { described_class::AttributeBuilderMethod.for(key: "creator", value: value, entry: entry) }

        it { is_expected.to eq :build_value }
      end
    end

    describe '#build_metadata' do
      around do |spec|
        # Why am I doing this instead of passing it into the parser?  Because of
        # Bulkrax::ApplicationParser#model_field_mappings.  It uses the bulkrax configuration.
        old = Bulkrax.field_mappings['Bulkrax::CsvParser']
        Bulkrax.field_mappings['Bulkrax::CsvParser'] = {
          "model" => { from: ["model", "work_type"] },
          "title" => { from: ["title"] },
          "shape" => { from: ["shape"] },
          'source_identifier' => { from: ['source_identifier'], source_identifier: true }
        }
        class ::Avocado < Work
          property :shape, predicate: ::RDF::Vocab::DC.format
        end
        spec.run
        Object.send(:remove_const, :Avocado)
        Bulkrax.field_mappings['Bulkrax::CsvParser'] = old
      end
      let(:path) { File.expand_path('../../fixtures/csv/factory_class_test.csv', __dir__) }
      let(:importer) do
        FactoryBot.build(
          :bulkrax_importer_csv,
          parser_fields: { "import_file_path" => path }
        )
      end
      let(:data) { { work_type: "Avocado", title: "A Yummy Friend", shape: "Kind of Lumpy", source_identifier: "1234-5678" } }
      subject(:entry) { described_class.new(importerexporter: importer, raw_metadata: data, identifier: data.fetch(:source_identifier)) }

      it "must establish a factory class before attempting to add other metadata" do
        entry.build_metadata
        expect(entry.factory_class).to eq(Avocado)
      end
    end

    describe 'builds entry' do
      subject { described_class.new(importerexporter: importer) }
      let(:collection) { FactoryBot.build(:collection) }
      let(:hyrax_record) do
        OpenStruct.new(
          file_sets: [],
          member_of_collections: [],
          member_of_work_ids: [],
          in_work_ids: [],
          member_work_ids: []
        )
      end

      before do
        allow_any_instance_of(described_class).to receive(:collections_created?).and_return(true)
        allow_any_instance_of(described_class).to receive(:find_collection).and_return(collection)
        allow(subject).to receive(:hyrax_record).and_return(hyrax_record)
      end
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }

      context 'without required metadata' do
        before do
          allow(subject).to receive(:raw_metadata).and_return(source_identifier: '1', some_field: 'some data')
        end

        it 'fails and stores an error' do
          expect { subject.build_metadata }.to raise_error(CsvEntry::MissingMetadata, "Missing required elements, missing element(s) are: title")
        end
      end

      context 'with required metadata' do
        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return('source_identifier' => '2', 'title' => 'some title')
        end

        it 'succeeds' do
          subject.build
          expect(subject.status).to eq('Complete')
          expect(subject.parsed_metadata['admin_set_id']).to eq 'MyString'
        end

        it 'has a source id field' do
          expect(subject.source_identifier).to eq('source_identifier')
        end

        context "with the row's id" do
          before do
            allow(subject).to receive(:raw_metadata).and_return('source_identifier' => '2', 'title' => 'some title', 'id' => 'old-1')
          end

          it 'looks for the record with that id' do
            expect(subject.build_metadata['id']).to eq('old-1')
          end

          it 'leaves it out when the sheet only uses ids to link its rows' do
            importer.parser_fields['create_new_records'] = '1'
            expect(subject.build_metadata).not_to have_key('id')
          end

          it 'leaves it out of a delete row when the sheet only uses ids to link its rows' do
            importer.parser_fields['create_new_records'] = '1'
            expect(subject.build_metadata_for_delete).not_to have_key('id')
          end
        end

        it 'has a work id field' do
          expect(subject.work_identifier).to eq('source')
        end

        context 'when the title is mapped as the source identifier' do
          let(:importer) { FactoryBot.create(:bulkrax_importer_csv, field_mapping: { 'title' => { 'from' => ['title'], 'source_identifier' => true } }) }

          it 'has custom source and work id fields' do
            expect(subject.source_identifier).to eq('title')
            expect(subject.work_identifier).to eq('title')
          end
        end
      end

      describe 'importing controlled questioning authority fields' do
        before do
          allow(subject).to receive(:raw_metadata).and_return('source_identifier' => 'qa_1', 'title' => 'some title')
        end

        it 'calls #sanitize_controlled_uri_values!' do
          expect(subject).to receive(:sanitize_controlled_uri_values!).once

          subject.build_metadata
        end

        describe 'single valued field with controlled vocabulary' do
          let(:original_value) { 'http://example.com/obj/' }
          let(:corrected_value) { 'https://example.com/obj/' }
          # Mock 'single_object' as a controlled vocab field
          before do
            allow(Bulkrax).to receive(:qa_controlled_properties).and_return(['rights_statement', 'license', 'single_object'])
            allow(subject).to receive(:raw_metadata).and_return('single_object' => original_value, 'source_identifier' => 'qa_1', 'title' => 'some title')
            allow(subject).to receive(:active_id_for_authority?).with(original_value, 'single_object').and_return(false)
            allow(subject).to receive(:active_id_for_authority?).with(corrected_value, 'single_object').and_return(true)
          end

          it 'replaces http with https for single valued field' do
            subject.build_metadata

            expect(subject.parsed_metadata['single_object']).to eq(corrected_value)
          end
        end

        describe 'importing :rights_statement' do
          context 'when the http/https does not match' do
            context 'when the authority ID has https' do
              let(:auth_id) { 'https://rightsstatements.org/vocab/fake/1.0/' }

              before do
                allow(subject).to receive(:raw_metadata).and_return('rights_statement' => 'http://rightsstatements.org/vocab/fake/1.0/', 'source_identifier' => 'qa_1', 'title' => 'some title')
              end

              it 'replaces http with https' do
                subject.build_metadata

                expect(subject.parsed_metadata['rights_statement']).to eq([auth_id])
              end
            end

            context 'when the authority ID has http' do
              let(:auth_id) { 'http://rightsstatements.org/vocab/InC/1.0/' }

              before do
                allow(subject).to receive(:raw_metadata).and_return('rights_statement' => 'https://rightsstatements.org/vocab/InC/1.0/', 'source_identifier' => 'qa_1', 'title' => 'some title')
              end

              it 'replaces https with http' do
                subject.build_metadata

                expect(subject.parsed_metadata['rights_statement']).to eq([auth_id])
              end
            end
          end

          context 'when the value does not have a forward slash at the end' do
            before do
              allow(subject).to receive(:raw_metadata).and_return('rights_statement' => 'http://rightsstatements.org/vocab/InC/1.0', 'source_identifier' => 'qa_1', 'title' => 'some title')
            end

            it 'adds a trailing forward slash' do
              subject.build_metadata

              expect(subject.parsed_metadata['rights_statement']).to eq(['http://rightsstatements.org/vocab/InC/1.0/'])
            end
          end

          context 'when the value does not match an existing, active authority ID' do
            before do
              allow(subject).to receive(:raw_metadata).and_return('rights_statement' => 'hello world', 'source_identifier' => 'qa_1', 'title' => 'some title')
            end

            it 'raises a StandardError' do
              expect { subject.build_metadata }
                .to raise_error(StandardError, %("hello world" is not a valid and/or active authority ID for the :rights_statement field))
            end
          end
        end

        describe 'importing :license' do
          context 'when the http/https does not match' do
            context 'when the authority ID has https' do
              let(:auth_id) { 'https://creativecommons.org/licenses/by/4.0/' }

              before do
                allow(subject).to receive(:raw_metadata).and_return('license' => 'http://creativecommons.org/licenses/by/4.0/', 'source_identifier' => 'qa_1', 'title' => 'some title')
              end

              it 'replaces http with https' do
                subject.build_metadata

                expect(subject.parsed_metadata['license']).to eq([auth_id])
              end
            end

            context 'when the authority ID has http' do
              let(:auth_id) { 'http://creativecommons.org/publicdomain/mark/1.0/' }

              before do
                allow(subject).to receive(:raw_metadata).and_return('license' => 'https://creativecommons.org/publicdomain/mark/1.0/', 'source_identifier' => 'qa_1', 'title' => 'some title')
              end

              it 'replaces https with http' do
                subject.build_metadata

                expect(subject.parsed_metadata['license']).to eq([auth_id])
              end
            end
          end

          context 'when the value does not have a forward slash at the end' do
            before do
              allow(subject).to receive(:raw_metadata).and_return('license' => 'https://creativecommons.org/licenses/by/4.0', 'source_identifier' => 'qa_1', 'title' => 'some title')
            end

            it 'adds a trailing forward slash' do
              subject.build_metadata

              expect(subject.parsed_metadata['license']).to eq(['https://creativecommons.org/licenses/by/4.0/'])
            end
          end

          context 'when the value does not match an existing, active authority ID' do
            before do
              allow(subject).to receive(:raw_metadata).and_return('license' => 'hello world', 'source_identifier' => 'qa_1', 'title' => 'some title')
            end

            it 'raises a StandardError' do
              expect { subject.build_metadata }
                .to raise_error(StandardError, %("hello world" is not a valid and/or active authority ID for the :license field))
            end
          end
        end
      end

      context 'with parent-child relationships' do
        let(:importer) { FactoryBot.create(:bulkrax_importer_csv, :with_relationships_mappings) }
        let(:required_data) do
          {
            'source_identifier' => '1',
            'title' => 'test'
          }
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(data)
        end

        context 'with multiple values split by a pipe character' do
          let(:data) do
            required_data.merge(
              {
                'parents_column' => 'parent_1 | parent_2',
                'children_column' => 'child_1|child_2'
              }
            )
          end

          it 'succeeds' do
            metadata = subject.build_metadata
            expect(metadata['parents']).to include('parent_1', 'parent_2')
            expect(metadata['children']).to include('child_1', 'child_2')
          end
        end

        context 'with enumerated columns appended' do
          let(:data) do
            required_data.merge(
              {
                'parents_column_1' => 'parent_1',
                'parents_column_2' => 'parent_2',
                'children_column_1' => 'child_1',
                'children_column_2' => 'child_2'
              }
            )
          end

          it 'succeeds' do
            metadata = subject.build_metadata
            expect(metadata['parents']).to include('parent_1', 'parent_2')
            expect(metadata['children']).to include('child_1', 'child_2')
          end
        end

        context 'with enumerated columns prepended' do
          let(:data) do
            required_data.merge(
              {
                '1_parents_column' => 'parent_1',
                '2_parents_column' => 'parent_2',
                '1_children_column' => 'child_1',
                '2_children_column' => 'child_2'
              }
            )
          end

          it 'succeeds' do
            metadata = subject.build_metadata
            expect(metadata['parents']).to include('parent_1', 'parent_2')
            expect(metadata['children']).to include('child_1', 'child_2')
          end
        end
      end

      context 'with enumerated columns appended' do
        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return('source_identifier' => '2', 'title_1' => 'some title', 'title_2' => 'another title')
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['title']).to include('some title')
          expect(metadata['title']).to include('another title')
        end
      end

      context 'with enumerated columns prepended' do
        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return('source_identifier' => '2', '1_title' => 'some title', '2_title' => 'another title')
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['title']).to include('some title')
          expect(metadata['title']).to include('another title')
        end
      end

      context 'with files containing spaces' do
        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)

          allow(subject).to receive(:raw_metadata).and_return('source_identifier' => '3', 'title' => 'some title')
          allow(File).to receive(:exist?).with('./spec/fixtures/csv/test_file.csv').and_return(true)
        end

        it 'sets up the file_path and removes spaces from filenames' do
          subject.build
          expect(subject.status).to eq('Complete')
        end
      end

      context 'with object fields prefixed' do
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'single_object_first_name' => { from: ['single_object_first_name'], object: 'single_object' },
                              'single_object_last_name' => { from: ['single_object_last_name'], object: 'single_object' },
                              'single_object_position' => { from: ['single_object_position'], object: 'single_object' },
                              'single_object_language' => { from: ['single_object_language'], object: 'single_object', parsed: true }
                            })
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'single_object_first_name' => 'Fake',
            'single_object_last_name' => 'Fakerson',
            'single_object_position' => 'Leader, Jester, Queen',
            'single_object_language' => 'english'
          )
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['single_object']['single_object_first_name']).to eq('Fake')
          expect(metadata['single_object']['single_object_last_name']).to eq('Fakerson')
          expect(metadata['single_object']['single_object_position']).to include('Leader', 'Jester', 'Queen')
          expect(metadata['single_object']['single_object_language']).to eq('English')
        end
      end

      context 'with object fields and no prefix' do
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'first_name' => { from: ['single_object_first_name'], object: 'single_object' },
                              'last_name' => { from: ['single_object_last_name'], object: 'single_object' },
                              'position' => { from: ['single_object_position'], object: 'single_object' },
                              'language' => { from: ['single_object_language'], object: 'single_object', parsed: true }
                            })
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'single_object_first_name' => 'Fake',
            'single_object_last_name' => 'Fakerson',
            'single_object_position' => 'Leader, Jester, Queen',
            'single_object_language' => 'english'
          )
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['single_object']['first_name']).to eq('Fake')
          expect(metadata['single_object']['last_name']).to eq('Fakerson')
          expect(metadata['single_object']['position']).to include('Leader', 'Jester', 'Queen')
          expect(metadata['single_object']['language']).to eq('English')
        end
      end

      context 'with multiple objects and fields prefixed' do
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'multiple_objects_first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'multiple_objects_last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'multiple_objects_position' => { from: ['multiple_objects_position'], object: 'multiple_objects' },
                              'multiple_objects_language' => { from: ['multiple_objects_language'], object: 'multiple_objects', parsed: true }
                            })
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'multiple_objects_first_name_1' => 'Fake',
            'multiple_objects_last_name_1' => 'Fakerson',
            'multiple_objects_position_1' => 'Leader, Jester, Queen',
            'multiple_objects_language_1' => 'english',
            'multiple_objects_first_name_2' => 'Judge',
            'multiple_objects_last_name_2' => 'Hines',
            'multiple_objects_position_2' => 'King, Lord, Duke'
          )
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['multiple_objects'][0]['multiple_objects_first_name']).to eq('Fake')
          expect(metadata['multiple_objects'][0]['multiple_objects_last_name']).to eq('Fakerson')
          expect(metadata['multiple_objects'][0]['multiple_objects_position']).to include('Leader', 'Jester', 'Queen')
          expect(metadata['multiple_objects'][0]['multiple_objects_language']).to eq('English')
          expect(metadata['multiple_objects'][1]['multiple_objects_first_name']).to eq('Judge')
          expect(metadata['multiple_objects'][1]['multiple_objects_last_name']).to eq('Hines')
          expect(metadata['multiple_objects'][1]['multiple_objects_position']).to include('King', 'Lord', 'Duke')
        end
      end

      context 'with multiple objects and no fields prefixed' do
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'position' => { from: ['multiple_objects_position'], object: 'multiple_objects' },
                              'language' => { from: ['multiple_objects_language'], object: 'multiple_objects', parsed: true }
                            })
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'multiple_objects_first_name_1' => 'Fake',
            'multiple_objects_last_name_1' => '',
            'multiple_objects_position_1' => 'Leader, Jester, Queen',
            'multiple_objects_language_1' => 'english',
            'multiple_objects_first_name_2' => 'Judge',
            'multiple_objects_last_name_2' => 'Hines',
            'multiple_objects_position_2' => 'King, Lord, Duke'
          )
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['multiple_objects'][0]['first_name']).to eq('Fake')
          expect(metadata['multiple_objects'][0]['last_name']).to eq('')
          expect(metadata['multiple_objects'][0]['position']).to include('Leader', 'Jester', 'Queen')
          expect(metadata['multiple_objects'][0]['language']).to eq('English')
          expect(metadata['multiple_objects'][1]['first_name']).to eq('Judge')
          expect(metadata['multiple_objects'][1]['last_name']).to eq('Hines')
          expect(metadata['multiple_objects'][1]['position']).to include('King', 'Lord', 'Duke')
        end
      end

      context 'with object fields prefixed and properties with multiple values' do
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'multiple_objects_first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'multiple_objects_last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'multiple_objects_position' => { from: ['multiple_objects_position'], object: 'multiple_objects', nested_type: 'Array' }
                            })
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'multiple_objects_first_name_1' => 'Fake',
            'multiple_objects_last_name_1' => 'Fakerson',
            'multiple_objects_position_1_1' => 'Leader',
            'multiple_objects_position_1_2' => 'Jester',
            'multiple_objects_last_name_2' => 'Hines',
            'multiple_objects_position_2_1' => 'Queen'
          )
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['multiple_objects'][0]['multiple_objects_first_name']).to eq('Fake')
          expect(metadata['multiple_objects'][0]['multiple_objects_last_name']).to eq('Fakerson')
          expect(metadata['multiple_objects'][0]['multiple_objects_position'][0]).to eq('Leader')
          expect(metadata['multiple_objects'][0]['multiple_objects_position'][1]).to eq('Jester')
          expect(metadata['multiple_objects'][1]['multiple_objects_last_name']).to eq('Hines')
          expect(metadata['multiple_objects'][1]['multiple_objects_position'][0]).to eq('Queen')
        end
      end

      context 'with multiple objects and the nested_attributes: true flag' do
        # When the field-mapping declares nested_attributes: true, Bulkrax
        # writes to parsed_metadata['<name>_attributes'] as a numbered-key
        # hash with '_destroy' markers — the shape Hyrax form populators
        # built on Reform's nested-attributes machinery consume.
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects', nested_attributes: true },
                              'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects', nested_attributes: true }
                            })
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'multiple_objects_first_name_1' => 'Fake',
            'multiple_objects_last_name_1' => 'Fakerson',
            'multiple_objects_first_name_2' => 'Judge',
            'multiple_objects_last_name_2' => 'Hines'
          )
        end

        it 'writes a numbered-key hash to <object>_attributes with _destroy markers' do
          metadata = subject.build_metadata
          # The bare object key is not populated when the flag is on.
          expect(metadata).not_to have_key('multiple_objects')
          # Routed to the _attributes key for Hyrax form populators.
          expect(metadata['multiple_objects_attributes']).to be_a(Hash)
          expect(metadata['multiple_objects_attributes'].keys).to contain_exactly('0', '1')

          row0 = metadata['multiple_objects_attributes']['0']
          expect(row0['first_name']).to eq('Fake')
          expect(row0['last_name']).to eq('Fakerson')
          expect(row0['_destroy']).to eq('false')

          row1 = metadata['multiple_objects_attributes']['1']
          expect(row1['first_name']).to eq('Judge')
          expect(row1['last_name']).to eq('Hines')
          expect(row1['_destroy']).to eq('false')
        end
      end

      # Compound metadata is a Valkyrie-only feature: the in-row `name:` option
      # supports compounds whose sub-property keys collide across parents
      # (e.g. a `title` shared by two compounds). Exercise it against a Valkyrie
      # resource whose schema declares `type: hash, multiple: true` parents.
      context 'when a mapping declares name: to set the in-row key (Valkyrie compound)' do
        # `name:` (alias `row_key:`) decouples the in-row key from the globally
        # unique mapping key, so two mappings with distinct keys can write the
        # same in-row key into different compounds.
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'compound_one_title' => { from: ['compound_one_title'], object: 'compound_one', nested_attributes: true, name: 'title' },
                              'compound_two_title' => { from: ['compound_two_title'], object: 'compound_two', nested_attributes: true, name: 'title' }
                            })
        end

        around do |example|
          previous = Bulkrax.object_factory
          Bulkrax.object_factory = Bulkrax::ValkyrieObjectFactory
          example.run
          Bulkrax.object_factory = previous
        end

        before do
          allow(subject).to receive(:factory_class).and_return(WorkResource)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'compound_one_title_1' => 'Title A',
            'compound_two_title_1' => 'Title B'
          )
        end

        it 'writes each value under the configured in-row key, independently per compound' do
          metadata = subject.build_metadata
          expect(metadata['compound_one_attributes']['0']['title']).to eq('Title A')
          expect(metadata['compound_two_attributes']['0']['title']).to eq('Title B')
          # The unique mapping key is not used as the in-row key.
          expect(metadata['compound_one_attributes']['0']).not_to have_key('compound_one_title')
        end
      end

      context 'with object fields not prefixed and properties with multiple values' do
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, field_mapping: {
                              'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'position' => { from: ['multiple_objects_position'], object: 'multiple_objects', nested_type: 'Array' }
                            })
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:raw_metadata).and_return(
            'source_identifier' => '2',
            'title' => 'some title',
            'multiple_objects_first_name_1' => 'Fake',
            'multiple_objects_last_name_1' => 'Fakerson',
            'multiple_objects_position_1_1' => 'Leader',
            'multiple_objects_position_1_2' => 'Jester',
            'multiple_objects_last_name_2' => 'Hines',
            'multiple_objects_position_2_1' => 'Queen'
          )
        end

        it 'succeeds' do
          metadata = subject.build_metadata
          expect(metadata['multiple_objects'][0]['first_name']).to eq('Fake')
          expect(metadata['multiple_objects'][0]['last_name']).to eq('Fakerson')
          expect(metadata['multiple_objects'][0]['position'][0]).to eq('Leader')
          expect(metadata['multiple_objects'][0]['position'][1]).to eq('Jester')
          expect(metadata['multiple_objects'][1]['last_name']).to eq('Hines')
          expect(metadata['multiple_objects'][1]['position'][0]).to eq('Queen')
        end
      end
    end

    describe 'reads entry' do
      subject { described_class.new(importerexporter: exporter) }

      context "with the record's visibility" do
        let(:exporter) { FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: { 'id' => { from: ['id'], source_identifier: true }, 'visibility' => { from: ['visibility'] } }) }
        let(:work_obj) { Work.new(title: ['test'], visibility: 'restricted') }

        before do
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive_messages(member_of_work_ids: [], in_work_ids: [], member_work_ids: [])
          allow(Bulkrax.object_factory).to receive(:visibility_values).with(resource: work_obj)
                                                                      .and_return('visibility' => 'embargo', 'embargo_release_date' => '2099-01-02')
        end

        it 'exports it, over a mapped visibility column, so an embargo keeps its visibility' do
          metadata = subject.build_export_metadata
          expect(metadata).to include('visibility' => 'embargo', 'embargo_release_date' => '2099-01-02')
        end
      end

      context 'with object fields prefixed' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'single_object_first_name' => { from: ['single_object_first_name'], object: 'single_object' },
                              'single_object_last_name' => { from: ['single_object_last_name'], object: 'single_object' },
                              'single_object_position' => { from: ['single_object_position'], object: 'single_object' },
                              'single_object_language' => { from: ['single_object_language'], object: 'single_object', parsed: true }
                            })
        end

        let(:work_obj) do
          Work.new(
            title: ['test'],
            single_object: [{
              'single_object_first_name' => 'Fake',
              'single_object_last_name' => 'Fakerson',
              'single_object_position' => 'Leader, Jester, Queen',
              'single_object_language' => 'english'
            }].to_s
          )
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'succeeds' do
          metadata = subject.build_export_metadata
          expect(metadata['single_object_first_name_1']).to eq('Fake')
          expect(metadata['single_object_last_name_1']).to eq('Fakerson')
          expect(metadata['single_object_position_1']).to include('Leader', 'Jester', 'Queen')
          expect(metadata['single_object_language_1']).to eq('english')
        end
      end

      context 'with object fields and no prefix' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'first_name' => { from: ['single_object_first_name'], object: 'single_object' },
                              'last_name' => { from: ['single_object_last_name'], object: 'single_object' },
                              'position' => { from: ['single_object_position'], object: 'single_object' },
                              'language' => { from: ['single_object_language'], object: 'single_object', parsed: true }
                            })
        end

        let(:work_obj) do
          Work.new(
            title: ['test'],
            single_object: [{
              'first_name' => 'Fake',
              'last_name' => 'Fakerson',
              'position' => 'Leader, Jester, Queen',
              'language' => 'english'
            }].to_s
          )
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'succeeds' do
          metadata = subject.build_export_metadata
          expect(metadata['single_object_first_name_1']).to eq('Fake')
          expect(metadata['single_object_last_name_1']).to eq('Fakerson')
          expect(metadata['single_object_position_1']).to include('Leader', 'Jester', 'Queen')
          expect(metadata['single_object_language_1']).to eq('english')
        end
      end

      context 'with multiple objects and fields prefixed' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'multiple_objects_first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'multiple_objects_last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'multiple_objects_position' => { from: ['multiple_objects_position'], object: 'multiple_objects' },
                              'multiple_objects_language' => { from: ['multiple_objects_language'], object: 'multiple_objects', parsed: true }
                            })
        end

        let(:work_obj) do
          Work.new(
            title: ['test'],
            multiple_objects: [
              [
                {
                  'multiple_objects_first_name' => 'Fake',
                  'multiple_objects_last_name' => 'Fakerson',
                  'multiple_objects_position' => 'Leader, Jester, Queen',
                  'multiple_objects_language' => 'english'
                },
                {
                  'multiple_objects_first_name' => 'Judge',
                  'multiple_objects_last_name' => 'Hines',
                  'multiple_objects_position' => 'King, Lord, Duke'
                }
              ].to_s
            ]
          )
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'succeeds' do
          metadata = subject.build_export_metadata
          expect(metadata['multiple_objects_first_name_1']).to eq('Fake')
          expect(metadata['multiple_objects_last_name_1']).to eq('Fakerson')
          expect(metadata['multiple_objects_position_1']).to include('Leader, Jester, Queen')
          expect(metadata['multiple_objects_language_1']).to eq('english')
          expect(metadata['multiple_objects_first_name_2']).to eq('Judge')
          expect(metadata['multiple_objects_last_name_2']).to eq('Hines')
          expect(metadata['multiple_objects_position_2']).to include('King, Lord, Duke')
        end
      end

      context 'with multiple objects and no fields prefixed' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'position' => { from: ['multiple_objects_position'], object: 'multiple_objects' },
                              'language' => { from: ['multiple_objects_language'], object: 'multiple_objects', parsed: true }
                            })
        end

        let(:work_obj) do
          Work.new(
            title: ['test'],
            multiple_objects: [
              [
                {
                  'first_name' => 'Fake',
                  'last_name' => 'Fakerson',
                  'position' => 'Leader, Jester, Queen',
                  'language' => 'english'
                },
                {
                  'first_name' => 'Judge',
                  'last_name' => 'Hines',
                  'position' => 'King, Lord, Duke'
                }
              ].to_s
            ]
          )
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'succeeds' do
          metadata = subject.build_export_metadata
          expect(metadata['multiple_objects_first_name_1']).to eq('Fake')
          expect(metadata['multiple_objects_last_name_1']).to eq('Fakerson')
          expect(metadata['multiple_objects_position_1']).to include('Leader, Jester, Queen')
          expect(metadata['multiple_objects_language_1']).to eq('english')
          expect(metadata['multiple_objects_first_name_2']).to eq('Judge')
          expect(metadata['multiple_objects_last_name_2']).to eq('Hines')
          expect(metadata['multiple_objects_position_2']).to include('King, Lord, Duke')
        end
      end

      context 'with object fields prefixed and properties with multiple values' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'multiple_objects_first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'multiple_objects_last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'multiple_objects_position' => { from: ['multiple_objects_position'], object: 'multiple_objects', nested_type: 'Array' }
                            })
        end

        let(:work_obj) do
          Work.new(
            title: ['test'],
            multiple_objects: [
              [
                {
                  'multiple_objects_first_name' => 'Fake',
                  'multiple_objects_last_name' => 'Fakerson'
                },
                {
                  'multiple_objects_first_name' => 'Judge',
                  'multiple_objects_last_name' => 'Hines',
                  'multiple_objects_position' => ['King', 'Lord', 'Duke']
                }
              ].to_s
            ]
          )
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'succeeds' do
          metadata = subject.build_export_metadata
          expect(metadata['multiple_objects_first_name_1']).to eq('Fake')
          expect(metadata['multiple_objects_last_name_1']).to eq('Fakerson')
          expect(metadata['multiple_objects_first_name_2']).to eq('Judge')
          expect(metadata['multiple_objects_last_name_2']).to eq('Hines')
          expect(metadata['multiple_objects_position_2_1']).to eq('King')
          expect(metadata['multiple_objects_position_2_2']).to eq('Lord')
          expect(metadata['multiple_objects_position_2_3']).to eq('Duke')
        end
      end

      context 'with object fields not prefixed and properties with multiple values' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                              'position' => { from: ['multiple_objects_position'], object: 'multiple_objects', nested_type: 'Array' }
                            })
        end

        let(:work_obj) do
          Work.new(
            title: ['test'],
            multiple_objects: [
              [
                {
                  'first_name' => 'Fake',
                  'last_name' => 'Fakerson'
                },
                {
                  'first_name' => 'Judge',
                  'last_name' => 'Hines',
                  'position' => ['King', 'Lord', 'Duke']
                }
              ].to_s
            ]
          )
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'succeeds' do
          metadata = subject.build_export_metadata
          expect(metadata['multiple_objects_first_name_1']).to eq('Fake')
          expect(metadata['multiple_objects_last_name_1']).to eq('Fakerson')
          expect(metadata['multiple_objects_first_name_2']).to eq('Judge')
          expect(metadata['multiple_objects_last_name_2']).to eq('Hines')
          expect(metadata['multiple_objects_position_2_1']).to eq('King')
          expect(metadata['multiple_objects_position_2_2']).to eq('Lord')
          expect(metadata['multiple_objects_position_2_3']).to eq('Duke')
        end
      end

      context 'when the resource returns plain hashes (no stringification)' do
        # Valkyrie / Postgres JSONB attributes return Ruby hashes directly,
        # not the legacy stringified-hash literal that ActiveFedora produced.
        # object_metadata must accept either form.
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                              'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' }
                            })
        end

        let(:work_obj) { Work.new(title: ['test']) }

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
          # Simulate the Valkyrie/JSONB shape: the accessor returns plain
          # hashes directly, not the stringified form ActiveFedora produces.
          allow(work_obj).to receive(:multiple_objects).and_return([
                                                                     { 'first_name' => 'Fake', 'last_name' => 'Fakerson' },
                                                                     { 'first_name' => 'Judge', 'last_name' => 'Hines' }
                                                                   ])
        end

        it 'produces numbered columns from plain-hash entries without eval' do
          metadata = subject.build_export_metadata
          expect(metadata['multiple_objects_first_name_1']).to eq('Fake')
          expect(metadata['multiple_objects_last_name_1']).to eq('Fakerson')
          expect(metadata['multiple_objects_first_name_2']).to eq('Judge')
          expect(metadata['multiple_objects_last_name_2']).to eq('Hines')
        end
      end

      context 'when two objects rename the same in-row keys with name:' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'], source_identifier: true },
                              'creator_name' => { from: ['creator_name'], object: 'creators', nested_attributes: true, name: 'name' },
                              'creator_role' => { from: ['creator_role'], object: 'creators', nested_attributes: true, name: 'role' },
                              'contributor_name' => { from: ['contributor_name'], object: 'contributors', nested_attributes: true, name: 'name' },
                              'contributor_role' => { from: ['contributor_role'], object: 'contributors', nested_attributes: true, name: 'role' }
                            })
        end

        let(:work_obj) do
          Work.new(title: ['test']).tap do |work|
            work.define_singleton_method(:creators) { [{ 'name' => 'Delaney, Beauford', 'role' => 'Creator' }] }
            work.define_singleton_method(:contributors) do
              [{ 'name' => 'Ruskin Co-operative Association', 'role' => 'Contributor' },
               { 'name' => 'Wayland, J. A.', 'role' => 'Contributor' }]
            end
          end
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'exports each object under the columns it imports from' do
          metadata = subject.build_export_metadata

          expect(metadata).to include('creator_name_1' => 'Delaney, Beauford', 'creator_role_1' => 'Creator',
                                      'contributor_name_1' => 'Ruskin Co-operative Association',
                                      'contributor_role_1' => 'Contributor',
                                      'contributor_name_2' => 'Wayland, J. A.', 'contributor_role_2' => 'Contributor')
          expect(metadata.keys).not_to include('name_1', 'role_1')
        end
      end

      context 'with source_identifier field with returns a relationship' do
        let(:exporter) do
          FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                              'id' => { from: ['id'] },
                              'multiple_objects' => { from: ['multiple_objects'], source_identifier: true }
                            })
        end
        let(:source_id_rel) { double }

        let(:work_obj) do
          Work.new(
            title: ['test']
          )
        end

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(subject).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
          allow(work_obj).to receive(:multiple_objects).and_return(source_id_rel)
          allow(source_id_rel).to receive(:is_a?).with(ActiveTriples::Relation).and_return(true)
          allow(source_id_rel).to receive(:is_a?).with(Enumerable).and_return(true)
          allow(source_id_rel).to receive(:to_a).and_return(['test_work_source_id'])
          allow(source_id_rel).to receive(:each_with_index).and_return(['test_work_source_id', 0])
        end

        it 'succeeds' do
          metadata = subject.build_export_metadata
          expect(metadata['multiple_objects']).to eq('test_work_source_id')
        end
      end
    end

    describe 'round-tripping' do
      context 'a nested_attributes mapping (import -> resource -> export)' do
        # Confirms a single mapping declaration drives both directions:
        # imported numbered columns become _attributes-shaped data the form
        # consumes, and the persisted plain-hash array exports back to the
        # same numbered columns.
        let(:import_field_mapping) do
          {
            'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects', nested_attributes: true },
            'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects', nested_attributes: true }
          }
        end

        let(:export_field_mapping) do
          import_field_mapping.merge('id' => { from: ['id'], source_identifier: true })
        end

        let(:csv_columns) do
          {
            'source_identifier' => '2',
            'title' => 'some title',
            'multiple_objects_first_name_1' => 'Fake',
            'multiple_objects_last_name_1' => 'Fakerson',
            'multiple_objects_first_name_2' => 'Judge',
            'multiple_objects_last_name_2' => 'Hines'
          }
        end

        let(:importer) { FactoryBot.create(:bulkrax_importer_csv, field_mapping: import_field_mapping) }
        let(:exporter) { FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: export_field_mapping) }
        let(:import_entry) { described_class.new(importerexporter: importer) }
        let(:export_entry) { described_class.new(importerexporter: exporter) }
        let(:work_obj) { Work.new(title: ['test']) }

        before do
          allow_any_instance_of(ObjectFactory).to receive(:run!)
          allow(import_entry).to receive(:raw_metadata).and_return(csv_columns)

          allow(export_entry).to receive(:hyrax_record).and_return(work_obj)
          allow(work_obj).to receive(:id).and_return('test123')
          allow(work_obj).to receive(:member_of_work_ids).and_return([])
          allow(work_obj).to receive(:in_work_ids).and_return([])
          allow(work_obj).to receive(:member_work_ids).and_return([])
        end

        it 'produces the original numbered columns on export' do
          # Import: the flag routes data to multiple_objects_attributes in
          # numbered-key form. A form populator would consume this and
          # ultimately assign the plain-hash array to the resource.
          import_metadata = import_entry.build_metadata
          expect(import_metadata['multiple_objects_attributes']['0']).to include('first_name' => 'Fake', 'last_name' => 'Fakerson')
          expect(import_metadata['multiple_objects_attributes']['1']).to include('first_name' => 'Judge', 'last_name' => 'Hines')

          # Simulate the form populator's effect: the resource's accessor
          # returns the plain-hash array (Valkyrie/JSONB shape).
          persisted = import_metadata['multiple_objects_attributes'].values.map { |row| row.except('_destroy') }
          allow(work_obj).to receive(:multiple_objects).and_return(persisted)

          # Export: the same mapping reads from the bare accessor and
          # produces the original numbered-column shape.
          export_metadata = export_entry.build_export_metadata
          expect(export_metadata['multiple_objects_first_name_1']).to eq('Fake')
          expect(export_metadata['multiple_objects_last_name_1']).to eq('Fakerson')
          expect(export_metadata['multiple_objects_first_name_2']).to eq('Judge')
          expect(export_metadata['multiple_objects_last_name_2']).to eq('Hines')
        end
      end
    end

    describe '#build_relationship_metadata' do
      subject(:entry) { described_class.new(importerexporter: exporter) }
      let(:exporter) { create(:bulkrax_exporter, :with_relationships_mappings) }
      let(:hyrax_record) do
        OpenStruct.new(
          has_model: ['Work'],
          source: 'test',
          member_of_collections: [],
          file_sets: []
        )
      end

      before do
        allow(entry).to receive(:hyrax_record).and_return(hyrax_record)
        allow(entry).to receive(:source_identifier).and_return('source_identifier')
        allow(entry).to receive(:work_identifier).and_return('source')
      end

      it 'gets called by #build_export_metadata' do
        expect(entry).to receive(:build_relationship_metadata).once
        entry.build_export_metadata
      end

      context 'when parser does not have relationship field mappings' do
        it 'does not raise an error' do
          expect { entry.build_relationship_metadata }.not_to raise_error
        end

        it "does not change the entry's parsed_metadata" do
          expect { entry.build_relationship_metadata }.not_to change { entry.parsed_metadata }
        end
      end

      context 'when parser has relationship field mappings' do
        let(:exporter) { create(:bulkrax_exporter, :with_relationships_mappings) }

        before do
          entry.parsed_metadata = {}
          entry.build_relationship_metadata
        end

        context "when the entry's record does not have any relationships" do
          it 'does not add any relationships to the parsed_metadata' do
            expect(entry.parsed_metadata.keys).not_to include('parents')
            expect(entry.parsed_metadata.keys).not_to include('children')
          end
        end

        context "when the entry's record has relationships" do
          let(:hyrax_record) do
            OpenStruct.new(
              member_of_collection_ids: %w[pc1 pc2],
              member_of_work_ids: %w[pw1 pw2],
              in_work_ids: %w[pw3 pw4], # used by FileSets
              member_collection_ids: %w[cc1 cc2],
              member_work_ids: %w[cw1 cw2],
              file_set_ids: %w[cfs1 cfs2]
            )
          end

          it 'adds all the parent relationships to the parent field mapping' do
            expect(entry.parsed_metadata['parents_1']).to eq('pc1')
            expect(entry.parsed_metadata['parents_2']).to eq('pc2')
            expect(entry.parsed_metadata['parents_3']).to eq('pw1')
            expect(entry.parsed_metadata['parents_4']).to eq('pw2')
            expect(entry.parsed_metadata['parents_5']).to eq('pw3')
            expect(entry.parsed_metadata['parents_6']).to eq('pw4')
          end

          it 'adds all the child relationships to the child field mapping' do
            expect(entry.parsed_metadata['children_1']).to eq('cc1')
            expect(entry.parsed_metadata['children_2']).to eq('cc2')
            expect(entry.parsed_metadata['children_3']).to eq('cw1')
            expect(entry.parsed_metadata['children_4']).to eq('cw2')
            expect(entry.parsed_metadata['children_5']).to eq('cfs1')
            expect(entry.parsed_metadata['children_6']).to eq('cfs2')
          end

          context 'with a join setting' do
            let(:exporter) { create(:bulkrax_exporter, field_mapping: field_mapping) }
            let(:field_mapping) do
              {
                'parents' => { 'from' => ['parents_column'], join: true, split: /\s*[|]\s*/, related_parents_field_mapping: true },
                'children' => { 'from' => ['children_column'], join: true, split: /\s*[|]\s*/, related_children_field_mapping: true }
              }
            end

            it 'joins the values into a single column' do
              expect(entry.parsed_metadata['parents']).to eq('pc1 | pc2 | pw1 | pw2 | pw3 | pw4')
              expect(entry.parsed_metadata['children']).to eq('cc1 | cc2 | cw1 | cw2 | cfs1 | cfs2')
            end
          end
        end
      end
    end

    describe '#build_files_metadata' do
      subject(:entry) { described_class.new(importerexporter: exporter) }
      let(:exporter) { create(:bulkrax_exporter, :with_relationships_mappings) }

      before do
        allow(entry).to receive(:hyrax_record).and_return(hyrax_record)
      end

      context 'when entry#hyrax_record is a Collection' do
        let(:hyrax_record) do
          OpenStruct.new(
            has_model: ['Collection'],
            source: 'test',
            member_of_collections: [],
            file_set?: false
          )
        end

        before do
          allow(hyrax_record).to receive(:is_a?).with(FileSet).and_return(false)
          allow(hyrax_record).to receive(:is_a?).with(Collection).and_return(true)
          allow(entry).to receive(:source_identifier).and_return('source_identifier')
          allow(entry).to receive(:work_identifier).and_return('source')
        end

        it 'does not get called by #build_export_metadata' do
          expect(entry).not_to receive(:build_files_metadata)
          entry.build_export_metadata
        end
      end

      context 'when entry#hyrax_record is a FileSet' do
        let(:hyrax_record) do
          OpenStruct.new(
            has_model: ['FileSet'],
            file_set?: true
          )
        end

        before do
          entry.parsed_metadata = {}
          allow(hyrax_record).to receive(:is_a?).with(FileSet).and_return(true)
          allow(hyrax_record).to receive(:is_a?).with(Collection).and_return(false)
          allow(entry).to receive(:filename).and_return('hello.png')
        end

        it 'gets called by #build_export_metadata' do
          expect(entry).to receive(:build_files_metadata).once
          entry.build_export_metadata
        end

        context 'when the parser has a file field mapping' do
          context 'with join set to true' do
            let(:exporter) { create(:bulkrax_exporter, field_mapping: { 'file' => { from: ['filename'], join: true } }) }

            it "adds the file set's filename to the file mapping in parsed_metadata" do
              entry.build_files_metadata

              expect(entry.parsed_metadata['filename']).to eq('hello.png')
            end
          end
        end

        context 'when the parser does not have a file field mapping' do
          it "adds the file set's filename to the 'file' key in parsed_metadata" do
            entry.build_files_metadata

            expect(entry.parsed_metadata['file_1']).to eq('hello.png')
          end
        end
      end

      context 'when entry#hyrax_record is a Work' do
        let(:hyrax_record) do
          OpenStruct.new(
            has_model: ['Work'],
            work?: true,
            file_set?: false,
            file_sets: [file_set_1, file_set_2],
            member_of_collections: []
          )
        end
        let(:file_set_1) do
          OpenStruct.new(
            id: 'file_set_1',
            original_file: OpenStruct.new(
              file_name: ['hello.png'],
              mime_type: 'image/png'
            )
          )
        end
        let(:file_set_2) do
          OpenStruct.new(
            id: 'file_set_2',
            original_file: OpenStruct.new(
              file_name: ['world.jpg'],
              mime_type: 'image/jpeg'
            )
          )
        end

        before do
          entry.parsed_metadata = {}
          allow(hyrax_record).to receive(:is_a?).with(FileSet).and_return(false)
          allow(hyrax_record).to receive(:is_a?).with(Collection).and_return(false)
        end

        it 'gets called by #build_export_metadata' do
          expect(entry).to receive(:build_files_metadata).once
          entry.build_export_metadata
        end

        it 'calls #build_thumbnail_files' do
          expect(entry).to receive(:build_thumbnail_files).once
          entry.build_files_metadata
        end

        context 'when the parser has a file field mapping' do
          context 'with join set to true' do
            let(:exporter) { create(:bulkrax_exporter, field_mapping: { 'file' => { from: ['filename'], join: true } }) }

            it "does not add the work's file set's filenames to the file mapping in parsed_metadata" do
              entry.build_files_metadata

              expect(entry.parsed_metadata).to eq({})
            end
          end
        end

        context 'when the parser does not have a file field mapping' do
          it "adds the work's file set's filenames to the 'file' key in parsed_metadata" do
            entry.build_files_metadata

            expect(entry.parsed_metadata).to eq({})
          end
        end
      end
    end

    describe '#build_thumbnail_files' do
      subject(:entry) { described_class.new(importerexporter: exporter) }
      let(:exporter) { create(:bulkrax_exporter, :with_relationships_mappings, include_thumbnails: false) }

      before do
        allow(entry).to receive(:hyrax_record).and_return(hyrax_record)
      end

      context 'when record is a work' do
        let(:hyrax_record) do
          OpenStruct.new(
            has_model: ['Work'],
            work?: true,
            thumbnail: [file_set_1],
            file_sets: [file_set_2],
            member_of_collections: []
          )
        end
        let(:file_set_1) do
          OpenStruct.new(
            id: 'file_set_1',
            original_file: OpenStruct.new(
              file_name: ['hello.png'],
              mime_type: 'image/png'
            )
          )
        end
        let(:file_set_2) do
          OpenStruct.new(
            id: 'file_set_2',
            original_file: OpenStruct.new(
              file_name: ['world.jpg'],
              mime_type: 'image/jpeg'
            )
          )
        end

        before do
          entry.parsed_metadata = {}
          allow(hyrax_record).to receive(:is_a?).with(FileSet).and_return(false)
        end

        it 'gets called by #build_files' do
          expect(entry).to receive(:build_thumbnail_files).once
          entry.build_files_metadata
        end

        context 'when exporter does not include thumbnails' do
          it 'does not include a thumbnail_file header' do
            entry.build_thumbnail_files

            expect(entry.parsed_metadata).to eq({})
          end
        end

        context 'when exporter includes thumbnails' do
          it "adds the work's file set's filenames to the 'thumbnail_file' key in parsed_metadata" do
            exporter.include_thumbnails = true

            entry.build_thumbnail_files

            expect(entry.parsed_metadata["thumbnail_file_1"]).to eq('hello.png')
          end
        end
      end
    end

    describe '#handle_join_on_export' do
      subject(:entry) { described_class.new(importerexporter: exporter, parsed_metadata: {}) }
      let(:exporter) { create(:bulkrax_exporter) }

      context 'when a field mapping is configured to join values' do
        it 'joins the values into a single column' do
          entry.handle_join_on_export('dummy', %w[a1 b2 c3], true)

          expect(entry.parsed_metadata['dummy']).to eq('a1 | b2 | c3')
        end
      end

      context 'when a field mapping is not configured to join values' do
        it 'lists the values in separate, numerated columns' do
          entry.handle_join_on_export('dummy', %w[a1 b2 c3], false)

          expect(entry.parsed_metadata['dummy']).to be_nil
          expect(entry.parsed_metadata['dummy_1']).to eq('a1')
          expect(entry.parsed_metadata['dummy_2']).to eq('b2')
          expect(entry.parsed_metadata['dummy_3']).to eq('c3')
        end
      end
    end

    describe 'exposing embargo attributes for parser' do
      let(:data) do
        {
          'model': 'Work',
          'title': 'Image',
          'creator': 'user A',
          'source_identifier': '123456789',
          'visibility': 'embargo',
          'visibility_during_embargo': 'restricted',
          'embargo_release_date': '2054-04-19',
          'visibility_after_embargo': 'open'
        }
      end
      let(:entry) do
        Bulkrax::EntrySpecHelper.entry_for(identifier: '123456789',
                                           data: data,
                                           parser_class_name: 'Bulkrax::CsvParser',
                                           parser_fields: { 'import_file_path': 'spec/fixtures/csv/embargo-lease.csv' })
      end

      it 'embargo attributes are included in the parsed metadata' do
        entry.build_metadata

        expect(entry.parsed_metadata['visibility']).to eq('embargo')
        expect(entry.parsed_metadata['visibility_during_embargo']).to eq('restricted')
        expect(entry.parsed_metadata['embargo_release_date']).to eq('2054-04-19')
        expect(entry.parsed_metadata['visibility_after_embargo']).to eq('open')
      end
    end

    describe 'exposing lease attributes for parser' do
      let(:data) do
        {
          'model': 'Work',
          'title': 'Image',
          'creator': 'user A',
          'source_identifier': '987654321',
          'visibility': 'lease',
          'visibility_during_lease': 'restricted',
          'lease_expiration_date': '2054-04-19',
          'visibility_after_lease': 'open'
        }
      end
      let(:entry) do
        Bulkrax::EntrySpecHelper.entry_for(identifier: '123456789',
                                           data: data,
                                           parser_class_name: 'Bulkrax::CsvParser',
                                           parser_fields: { 'import_file_path': 'spec/fixtures/csv/embargo-lease.csv' })
      end

      it 'lease attributes are included in the parsed metadata' do
        entry.build_metadata

        expect(entry.parsed_metadata['visibility']).to eq('lease')
        expect(entry.parsed_metadata['visibility_during_lease']).to eq('restricted')
        expect(entry.parsed_metadata['lease_expiration_date']).to eq('2054-04-19')
        expect(entry.parsed_metadata['visibility_after_lease']).to eq('open')
      end
    end
    # Ingestion writes to parsed_metadata['file'] via Bulkrax::CsvParser.
    # file_split_pattern, so any `split:` configured on the `file` mapping is
    # honored, matching #file_paths.
    describe '#add_file' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }
      subject(:entry) do
        described_class.new(importerexporter: importer, raw_metadata: raw_metadata, identifier: 'id-1')
      end
      let(:parser) { importer.parser }

      before do
        allow(parser).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
        allow(entry).to receive(:path_to_file) { |name| "spec/fixtures/csv/files/#{name}" }
        entry.parsed_metadata = {}
      end

      context 'with a pipe-separated `file` cell and no configured split' do
        let(:raw_metadata) { { 'source_identifier' => 'id-1', 'file' => 'sun.jpg|moon.jpg' } }

        it 'falls back to Bulkrax.multi_value_element_split_on and writes an array' do
          entry.send(:add_file)
          expect(entry.parsed_metadata['file']).to eq(%w[spec/fixtures/csv/files/sun.jpg spec/fixtures/csv/files/moon.jpg])
        end
      end

      # Use a delimiter (`,`) that the default pattern /\s*[:;|]\s*/ does NOT
      # match, so this spec genuinely distinguishes honouring-the-config from
      # falling back to the default.
      context 'when the `file` mapping configures a non-default split' do
        let(:raw_metadata) { { 'source_identifier' => 'id-1', 'file' => 'sun.jpg,moon.jpg' } }

        around do |spec|
          old = Bulkrax.field_mappings['Bulkrax::CsvParser']
          Bulkrax.field_mappings['Bulkrax::CsvParser'] = { 'file' => { split: ',' } }
          spec.run
          Bulkrax.field_mappings['Bulkrax::CsvParser'] = old
        end

        it 'honours the configured split' do
          entry.send(:add_file)
          expect(entry.parsed_metadata['file'])
            .to eq(%w[spec/fixtures/csv/files/sun.jpg spec/fixtures/csv/files/moon.jpg])
        end
      end

      context 'when a name inside a folder has a space' do
        let(:raw_metadata) { { 'source_identifier' => 'id-1', 'file' => 'scans/my photo.jpg' } }
        let(:files_dir) { Dir.mktmpdir }

        before do
          FileUtils.mkdir_p(File.join(files_dir, 'scans'))
          FileUtils.touch(File.join(files_dir, 'scans', 'my photo.jpg'))
          allow(parser).to receive(:path_to_files).and_return(files_dir)
          allow(entry).to receive(:path_to_file).and_call_original
        end

        after { FileUtils.rm_rf(files_dir) }

        it 'attaches the file by the name the zip gives it' do
          entry.send(:add_file)
          expect(entry.parsed_metadata['file']).to eq([File.join(files_dir, 'scans/my photo.jpg')])
        end
      end

      context 'when the `file` cell is already an Array' do
        let(:raw_metadata) { { 'source_identifier' => 'id-1', 'file' => ['sun.jpg', 'moon.jpg'] } }

        it 'passes the array through without splitting' do
          entry.send(:add_file)
          expect(entry.parsed_metadata['file']).to eq(%w[spec/fixtures/csv/files/sun.jpg spec/fixtures/csv/files/moon.jpg])
        end
      end
    end

    describe 'relationships to a record this import deletes' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }
      let(:entry) { described_class.new(importerexporter: importer, identifier: 'work_1') }

      before do
        importer.current_run
        importer.parser_fields['deleted_identifiers'] = ['gone']
        importer.save!
      end

      it 'writes no pending relationship to a deleted parent' do
        entry.parsed_metadata = { 'parents' => %w[gone kept] }
        entry.parent_jobs
        expect(PendingRelationship.where(child_id: 'work_1').pluck(:parent_id)).to eq(['kept'])
      end

      it 'writes no pending relationship to a deleted child' do
        entry.parsed_metadata = { 'children' => %w[gone kept] }
        entry.child_jobs
        expect(PendingRelationship.where(parent_id: 'work_1').pluck(:child_id)).to eq(['kept'])
      end
    end

    describe '#path_to_file' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }
      subject(:entry) { described_class.new(importerexporter: importer) }
      let(:parser) { importer.parser }

      context 'when path_to_files returns nil' do
        before { allow(parser).to receive(:path_to_files).and_return(nil) }

        it 'raises a descriptive error rather than a TypeError' do
          expect { entry.send(:path_to_file, 'image.jpg') }
            .to raise_error(RuntimeError, /Could not determine path to files directory/)
        end
      end

      context 'when the file exists at the constructed path' do
        let(:files_dir) { 'spec/fixtures/csv/files' }

        before { allow(parser).to receive(:path_to_files).and_return(files_dir) }

        it 'returns the full path without raising' do
          result = entry.send(:path_to_file, 'sun.jpg')
          expect(result).to eq(File.join(files_dir, 'sun.jpg'))
        end
      end

      context 'when the reference includes folders' do
        let(:files_dir) { Dir.mktmpdir }

        before do
          FileUtils.mkdir_p(File.join(files_dir, 'scans'))
          FileUtils.touch(File.join(files_dir, 'scans', 'a.jpg'))
          FileUtils.mkdir_p(File.join(files_dir, 'sub_dir'))
          FileUtils.touch(File.join(files_dir, 'sub_dir', 'a b.jpg'))
          allow(parser).to receive(:path_to_files).and_return(files_dir)
        end

        after { FileUtils.rm_rf(files_dir) }

        it 'finds the file under the files directory, as the preflight check does' do
          expect(entry.send(:path_to_file, 'scans/a.jpg')).to eq(File.join(files_dir, 'scans/a.jpg'))
        end

        it 'finds a file whose top-level folder extraction renamed' do
          expect(entry.send(:path_to_file, 'sub dir/a b.jpg')).to eq(File.join(files_dir, 'sub_dir/a b.jpg'))
        end

        it 'does not find a reference that names a folder' do
          expect { entry.send(:path_to_file, 'scans') }.to raise_error(RuntimeError, /File not found/)
        end

        it 'does not return a full path to a folder' do
          expect { entry.send(:path_to_file, File.join(files_dir, 'scans')) }.to raise_error(RuntimeError, /File not found/)
        end
      end

      context 'when the file does not exist at the constructed path' do
        before { allow(parser).to receive(:path_to_files).and_return('spec/fixtures/csv/files') }

        it 'raises a descriptive error' do
          expect { entry.send(:path_to_file, 'missing.jpg') }
            .to raise_error(RuntimeError, /File not found/)
        end
      end
    end

    describe '#validate_record' do
      context 'with no raw_metadata' do
        before do
          allow(subject).to receive(:raw_metadata).and_return(nil)
        end

        it 'raises an error' do
          expect { subject.validate_record }.to raise_error(CsvEntry::RecordNotFound, 'Record not found')
        end
      end
    end
  end
end
# rubocop: enable Metrics/BlockLength
