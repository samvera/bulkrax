# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  RSpec.describe BagitParser do
    context 'when importing a bagit file' do
      let(:rdf_importer) { FactoryBot.create(:bulkrax_importer_bagit_rdf) }
      let(:csv_importer) { FactoryBot.create(:bulkrax_importer_bagit_csv) }

      describe '.export_supported?' do
        it 'returns true' do
          expect(described_class.export_supported?).to be true
        end
      end

      context 'as an RDF entry' do
        subject { described_class.new(rdf_importer) }
        describe '#valid_import?' do
          it 'returns true if importer_fields are present' do
            expect(subject.valid_import?).to be true
          end

          it 'returns false if importer_fields are not present' do
            rdf_importer.parser_fields = nil
            expect(subject.valid_import?).to be false
          end

          it 'records a failure against its own run when a newer run has started' do
            run = rdf_importer.current_run(skip_counts: true)
            rdf_importer.importer_runs.create!
            allow(subject).to receive(:import_fields).and_raise(StandardError, 'unreadable bag')

            subject.valid_import?

            expect(rdf_importer.statuses.map(&:runnable)).to eq([run])
          end
        end

        describe 'Bag or Bags with RDF Metadata' do
          let(:entry) { FactoryBot.create(:bulkrax_rdf_entry, importerexporter: rdf_importer) }

          before do
            allow(Bulkrax::RdfEntry).to receive_message_chain(:where, :first_or_create!).and_return(entry)
          end

          context 'Bag containing RDF' do
            it 'creates the entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end
          end

          context 'Bag with no metadata' do
            it 'Raises an error' do
              rdf_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/bag_nometadata"

              subject.create_works
              expect(rdf_importer.last_error['error_class']).to eq('StandardError')
            end
          end

          context 'Invalid - not a bag' do
            it 'Raises an error' do
              rdf_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/spec/fixtures/bags/not_a_bag"

              subject.create_works
              expect(rdf_importer.last_error['error_class']).to eq('StandardError')
            end
          end

          context 'Bag containing folders' do
            it 'creates the entry and increments the counters' do
              rdf_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/bag_of_folders_with_rdf"

              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end
          end

          context 'Folder containing bags' do
            it 'creates the entry and increments the counters' do
              rdf_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/folder_of_bags_with_rdf"

              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end
          end
        end

        describe 'Bag with CSV' do
          let(:entry) { FactoryBot.create(:bulkrax_csv_entry, importerexporter: rdf_importer) }
          let(:parser_fields) do
            {
              'import_file_path' => './spec/fixtures/bags/bag_with_csv',
              'metadata_file_name' => 'metadata.csv',
              'metadata_format' => 'Bulkrax::CsvEntry'
            }
          end

          before do
            allow(Bulkrax::CsvEntry).to receive_message_chain(:where, :first_or_create!).and_return(entry)
            rdf_importer.parser_fields = parser_fields
          end

          context 'Bag containing CSV' do
            it 'creates the collection entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_collections
            end

            it 'creates the work entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end

            it 'creates the file set entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_file_sets
            end
          end

          context 'Incorrect metadata filename' do
            before do
              rdf_importer.parser_fields['metadata_file_name'] = 'metadata.nt'
            end

            it 'Raises an error' do
              subject.create_works
              expect(rdf_importer.last_error['error_class']).to eq('StandardError')
            end
          end
        end
      end

      context 'as a CSV entry' do
        subject { described_class.new(csv_importer) }

        before do
          allow(::Hyrax.config).to receive(:curation_concerns).and_return([Work])
        end

        describe '#valid_import?' do
          it 'returns true if importer_fields are present' do
            expect(subject.valid_import?).to be true
          end

          it 'returns false if importer_fields are not present' do
            csv_importer.parser_fields = nil
            expect(subject.valid_import?).to be false
          end
        end

        describe '#records' do
          context "when a row's model cell says Work and the importer creates a WorkResource for it" do
            let(:work_row) { subject.records.find { |record| record[:source_identifier] == 'ghijkl' } }
            let(:collection_row) { subject.records.find { |record| record[:source_identifier] == 'abcdef' } }

            before do
              allow(Bulkrax).to receive(:factory_class_name_coercer).and_return(Bulkrax::FactoryClassFinder::ValkyrieMigrationCoercer)
            end

            it 'attaches the bag files to that row when WorkResource is registered as a curation concern' do
              allow(Bulkrax).to receive(:curation_concerns).and_return([WorkResource])

              expect(work_row[:file]).to be_present
            end

            it 'attaches the bag files to that row when Work is registered as a curation concern' do
              allow(Bulkrax).to receive(:curation_concerns).and_return([Work])

              expect(work_row[:file]).to be_present
            end

            it 'does not attach the bag files to the row whose model cell says Collection' do
              allow(Bulkrax).to receive(:curation_concerns).and_return([Work])

              expect(collection_row[:file]).to be_blank
            end
          end
        end

        describe 'Bag or Bags with CSV Metadata' do
          let(:entry) { FactoryBot.create(:bulkrax_csv_entry, importerexporter: csv_importer) }

          before do
            allow(Bulkrax::CsvEntry).to receive_message_chain(:where, :first_or_create!).and_return(entry)
          end

          context 'Bag containing CSV' do
            it 'creates the work entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end

            it 'creates the collection entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_collections
            end

            it 'creates the file_set entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_file_sets
            end
          end

          context 'Bag with no metadata' do
            it 'Raises an error' do
              csv_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/bag_nometadata"

              subject.create_works
              expect(csv_importer.last_error['error_class']).to eq('StandardError')
            end
          end

          context 'Invalid - not a bag' do
            it 'Raises an error' do
              csv_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/spec/fixtures/bags/not_a_bag"

              subject.create_works
              expect(csv_importer.last_error['error_class']).to eq('StandardError')
            end
          end

          context 'Bag containing folders' do
            before do
              csv_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/bag_of_folders_with_csv"
            end

            it 'creates the collection entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_collections
            end

            it 'creates the work entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end

            it 'creates the file set entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_file_sets
            end
          end

          context 'Folder containing bags' do
            before do
              csv_importer.parser_fields['import_file_path'] = "./spec/fixtures/bags/folder_of_bags_with_csv"
            end

            it 'creates the collection entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_collections
            end

            it 'creates the work entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end

            it 'creates the file set entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_file_sets
            end
          end
        end

        describe 'Bag with CSV' do
          let(:entry) { FactoryBot.create(:bulkrax_csv_entry, importerexporter: csv_importer) }

          before do
            allow(Bulkrax::CsvEntry).to receive_message_chain(:where, :first_or_create!).and_return(entry)
          end

          context 'Bag containing CSV' do
            it 'creates the collection entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_collections
            end

            it 'creates the work entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_works
            end

            it 'creates the file set entry and increments the counters' do
              expect(subject).to receive(:increment_counters).once
              subject.create_file_sets
            end
          end

          context 'Incorrect metadata filename' do
            before do
              csv_importer.parser_fields['metadata_file_name'] = 'metadata.nt'
            end

            it 'Raises an error' do
              subject.create_works
              expect(csv_importer.last_error['error_class']).to eq('StandardError')
            end
          end
        end

        describe '#path_to_files' do
          context 'when an argument is passed' do
            it 'returns the correct path' do
              expect(subject.path_to_files(filename: 'moon.jpg')).to eq('spec/fixtures/bags/bag_with_csv/data/moon.jpg')
            end
          end
        end

        # BagitParser inherits `#unzip_with_primary_csv` and
        # `#unzip_attachments_only` from CsvParser, but BagIt archives
        # don't contain a primary CSV at a shallowest level. BagitParser
        # overrides both to delegate to the base-class verbatim `#unzip`,
        # preserving the BagIt layout (bagit.txt + data/ + manifests).
        describe 'CSV-flavored unzip overrides' do
          it '#unzip_with_primary_csv delegates to verbatim #unzip' do
            expect(subject).to receive(:unzip).with('/tmp/bag.zip')
            subject.unzip_with_primary_csv('/tmp/bag.zip')
          end

          it '#unzip_attachments_only delegates to verbatim #unzip' do
            expect(subject).to receive(:unzip).with('/tmp/bag.zip')
            subject.unzip_attachments_only('/tmp/bag.zip')
          end
        end
      end

      context 'when an entry rerun started a run that unzipped nothing' do
        let(:importer) { FactoryBot.create(:bulkrax_importer_bagit_rdf, parser_fields: { 'import_file_path' => 'spec/fixtures/zip/simple.zip' }) }
        let(:parser) { importer.parser }
        let(:base_path) { Dir.mktmpdir }
        let(:earlier) { File.join(base_path, "import_#{importer.id}_#{importer.created_at.strftime('%Y%m%d%H%M%S')}_#{importer.importer_runs.last.id}") }

        after { FileUtils.rm_rf(base_path) }

        before do
          allow(parser).to receive(:base_path).and_return(base_path)
          importer.current_run(skip_counts: true)
          FileUtils.mkdir_p(earlier)
          File.write(File.join(earlier, 'bagit.txt'), '')
          importer.importer_runs.create!
        end

        it 'reads the bag the earlier run unzipped' do
          expect(parser.send(:real_import_file_path)).to eq earlier
        end
      end
    end

    context 'when exporting a bagit file' do
      # Use OpenStructs to simulate the behavior of ActiveFedora::SolrHit instances.
      subject { described_class.new(exporter) }
      let(:exporter) { FactoryBot.create(:bulkrax_exporter_worktype_bagit) }
      let(:work_ids_solr) { [OpenStruct.new(id: SecureRandom.alphanumeric(9)), OpenStruct.new(id: SecureRandom.alphanumeric(9))] }
      let(:collection_ids_solr) { [OpenStruct.new(id: SecureRandom.alphanumeric(9))] }
      let(:file_set_ids_solr) { [OpenStruct.new(id: SecureRandom.alphanumeric(9)), OpenStruct.new(id: SecureRandom.alphanumeric(9)), OpenStruct.new(id: SecureRandom.alphanumeric(9))] }

      describe '#write_files' do
        let(:work_entry_1) { FactoryBot.create(:bulkrax_csv_entry, importerexporter: exporter) }
        let(:work_entry_2) { FactoryBot.create(:bulkrax_csv_entry, importerexporter: exporter) }
        let(:fileset_entry_1) { FactoryBot.create(:bulkrax_csv_entry_file_set, importerexporter: exporter) }
        let(:fileset_entry_2) { FactoryBot.create(:bulkrax_csv_entry_file_set, importerexporter: exporter) }

        before do
          allow(Bulkrax.object_factory).to receive(:query).and_return(work_ids_solr)
          allow(exporter.entries).to receive(:where).and_return([work_entry_1, work_entry_2, fileset_entry_1, fileset_entry_2])
        end

        it 'attempts to find the related record' do
          expect(Bulkrax.object_factory).to receive(:find).with('csv_entry').and_return(nil)

          subject.write_files
        end
      end

      describe '#add_file_to_bag' do
        let(:source) { Tempfile.new(['source', '.jpg']).tap { |f| f.write('image') && f.close } }
        let(:original_file) { double('original file', mime_type: 'image/jpeg', uri: source.path) }
        let(:file_set) { double('file set', id: '0b0fa435-f8c6-471c-ba78-7cd0868d4da6', original_file: original_file) }
        let(:bag) { BagIt::Bag.new(Dir.mktmpdir) }

        before do
          allow(exporter).to receive(:export_type).and_return('full')
          allow(Bulkrax.object_factory).to receive(:original_file).with(fileset: file_set).and_return(original_file)
          allow(Bulkrax.object_factory).to receive(:filename_for).with(fileset: file_set).and_return(original_name)
        end

        context 'with a name as long as an export allows' do
          let(:original_name) { "#{'a' * 300}.jpg" }

          it 'adds the file in a folder for its file set' do
            subject.add_file_to_bag(bag, file_set, FactoryBot.create(:bulkrax_csv_entry, importerexporter: exporter))

            expect(File.read(File.join(bag.data_dir, file_set.id, "#{'a' * 216}.jpg"))).to eq('image')
          end
        end
      end

      context 'folders and files for export' do
        let(:bulkrax_exporter_run) { FactoryBot.create(:bulkrax_exporter_run, exporter: exporter) }
        let(:site) { instance_double(Site, id: 1, account_id: 1) }
        let(:account) { instance_double(Account, id: 1, name: 'bulkrax') }

        before do
          allow(exporter).to receive(:exporter_runs).and_return([bulkrax_exporter_run])
          allow(Site).to receive(:instance).and_return(site)
          allow(Site.instance).to receive(:account).and_return(account)
        end

        describe '#setup_csv_metadata_export_file' do
          it 'creates the csv metadata file' do
            expect(subject.setup_csv_metadata_export_file(2, '3')).to eq('tmp/exports/1/1/2/3/metadata.csv')
          end
        end

        describe '#setup_triple_metadata_export_file' do
          it 'creates the csv metadata file' do
            expect(subject.setup_triple_metadata_export_file(2, '3')).to eq('tmp/exports/1/1/2/3/metadata.nt')
          end
        end

        describe '#setup_bagit_folder' do
          it 'creates the csv metadata file' do
            expect(subject.setup_bagit_folder(2, '3')).to eq('tmp/exports/1/1/2/3')
          end
        end
      end
    end
  end
end
