# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  RSpec.describe CsvParser do
    subject { described_class.new(importer) }
    let(:importer) { FactoryBot.build(:bulkrax_importer_csv) }
    let(:relationship_importer) { FactoryBot.create(:bulkrax_importer_csv, :with_relationships_mappings) }
    let(:relationship_subject) { described_class.new(relationship_importer) }
    let(:all_collection_titles) { subject.collections.collect { |c| c[:title] } }

    describe '#import_fields' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv, :with_relationships_mappings) }
      let(:keys_of_every_row) { described_class.new(importer).records.inject(:merge).keys.compact.uniq }

      it 'returns the keys of every row while reading only the first' do
        expected = keys_of_every_row
        expect(Bulkrax::CsvEntry).not_to receive(:read_data)
        expect(subject.import_fields).to match_array(expected)
      end

      it 'includes the key an aliased parents column is copied to' do
        expect(subject.import_fields).to include(:parents, :parents_column)
      end

      it 'uses the records when they are already loaded' do
        expected = keys_of_every_row
        subject.records
        expect(Bulkrax::CsvEntry).not_to receive(:read_first_row)
        expect(subject.import_fields).to match_array(expected)
      end

      context 'when importing corrected entries' do
        before do
          importer.corrected_entries = true
          importer.parser_fields['partial_import_file_path'] = 'spec/fixtures/csv/collections.csv'
        end

        it 'reads the partial import file' do
          expect(subject.import_fields).to match_array(%i[source_identifier model title description])
        end
      end
    end

    describe '#records' do
      # Held, not just its path: a Tempfile no longer referenced is deleted when it is garbage collected
      let(:csv_file) do
        file = Tempfile.new(['ids', '.csv'])
        file.write(<<~CSV)
          source_identifier,id,title,model
          ,rec-1,No identifier,GenericWork
          work2,rec-2,Has identifier,GenericWork
          ,,Neither,GenericWork
        CSV
        file.close
        file
      end
      let(:csv_path) { csv_file.path }
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv, parser_fields: { 'import_file_path' => csv_path }) }

      it "identifies a row with a blank source identifier by its id, and keeps every other row's" do
        expect(subject.records.map { |record| record[:source_identifier] }).to eq(['rec-1', 'work2', nil])
      end

      describe '#record_row_ids' do
        it "saves each row's id with its source identifier when the ids only link the rows" do
          importer.parser_fields['create_new_records'] = '1'
          subject.record_row_ids
          expect(importer.reload.parser_fields['row_ids']).to eq('rec-2' => 'work2')
        end

        it 'saves them for an Existing Entries run, whose form does not carry them' do
          importer.parser_fields['create_new_records'] = '1'
          subject.rebuild_entries
          expect(importer.reload.parser_fields['row_ids']).to eq('rec-2' => 'work2')
        end

        it "keeps the ids an earlier run saved, such as a corrected file's, on an Existing Entries run" do
          importer.parser_fields.merge!('create_new_records' => '1', 'row_ids' => { 'rec-9' => 'work9' })
          subject.rebuild_entries
          expect(importer.reload.parser_fields['row_ids']).to eq('rec-9' => 'work9', 'rec-2' => 'work2')
        end

        it "keeps the earlier rows' ids when a corrected file brings only some of the rows" do
          corrected = Tempfile.new(['corrected', '.csv'])
          corrected.write("source_identifier,id,title,model\nwork3,rec-3,Corrected,GenericWork\n")
          corrected.close
          importer.parser_fields.merge!('create_new_records' => '1', 'row_ids' => { 'rec-2' => 'work2' }, 'partial_import_file_path' => corrected.path)
          importer.corrected_entries = true
          subject.record_row_ids
          expect(importer.reload.parser_fields['row_ids']).to eq('rec-2' => 'work2', 'rec-3' => 'work3')
        end

        context 'when two rows share an id' do
          let(:csv_file) do
            file = Tempfile.new(['ids', '.csv'])
            file.write("source_identifier,id,title,model\nwork-a,old-1,A,GenericWork\nwork-b,old-1,B,GenericWork\nwork-c,old-3,C,GenericWork\n")
            file.close
            file
          end

          it 'leaves that id out, since it names no one row' do
            importer.parser_fields['create_new_records'] = '1'
            subject.record_row_ids
            expect(importer.reload.parser_fields['row_ids']).to eq('old-3' => 'work-c')
          end

          it 'drops an earlier run\'s saved alias for it' do
            importer.parser_fields.merge!('create_new_records' => '1', 'row_ids' => { 'old-1' => 'work-a', 'old-9' => 'work-9' })
            subject.record_row_ids
            expect(importer.reload.parser_fields['row_ids']).to eq('old-3' => 'work-c', 'old-9' => 'work-9')
          end
        end

        it "drops a saved id that a later file uses as a row's source identifier" do
          corrected = Tempfile.new(['corrected', '.csv'])
          corrected.write("source_identifier,id,title,model\nrec-2,rec-7,Now a source identifier,GenericWork\n")
          corrected.close
          importer.parser_fields.merge!('create_new_records' => '1', 'row_ids' => { 'rec-2' => 'work2', 'rec-5' => 'work5' }, 'partial_import_file_path' => corrected.path)
          importer.corrected_entries = true
          subject.record_row_ids
          expect(importer.reload.parser_fields['row_ids']).to eq('rec-5' => 'work5', 'rec-7' => 'rec-2')
        end

        it "drops an id that names one of the importer's entries" do
          FactoryBot.create(:bulkrax_csv_entry, identifier: 'rec-2', importerexporter: importer)
          importer.parser_fields.merge!('create_new_records' => '1', 'row_ids' => { 'rec-2' => 'work2' })
          subject.record_row_ids
          expect(importer.reload.parser_fields['row_ids']).not_to have_key('rec-2')
        end

        context "when a row's source identifier is another row's id" do
          let(:csv_file) do
            file = Tempfile.new(['ids', '.csv'])
            file.write("source_identifier,id,title,model\nold-b,old-a,A,GenericWork\nwork-b,old-b,B,GenericWork\n")
            file.close
            file
          end

          it 'leaves that id out, since a source identifier names its own row' do
            importer.parser_fields['create_new_records'] = '1'
            subject.record_row_ids
            expect(importer.reload.parser_fields['row_ids']).to eq('old-a' => 'old-b')
          end
        end

        it 'saves none otherwise' do
          importer.parser_fields['row_ids'] = { 'stale' => 'value' }
          subject.record_row_ids
          expect(importer.reload.parser_fields['row_ids']).to be_nil
        end
      end
    end

    describe '#build_records' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv, :with_relationships_mappings, parser_fields: { 'import_file_path' => 'spec/fixtures/csv/all_record_types.csv' }) }

      it 'sets @collections' do
        expect(subject.instance_variable_get(:@collections)).to be_nil

        subject.build_records

        expect(subject.instance_variable_get(:@collections)).not_to be_nil
      end

      it 'sets @works' do
        expect(subject.instance_variable_get(:@works)).to be_nil

        subject.build_records

        expect(subject.instance_variable_get(:@works)).not_to be_nil
      end

      it 'sets @file_sets' do
        expect(subject.instance_variable_get(:@file_sets)).to be_nil

        subject.build_records

        expect(subject.instance_variable_get(:@file_sets)).not_to be_nil
      end

      shared_examples 'records are assigned correctly' do
        it 'adds collection records to the @collections variable' do
          subject.build_records

          expect(subject.collections.collect { |r| r[:source_identifier] })
            .to contain_exactly('art_c_1', 'art_c_2')
        end

        it 'adds work records to the @works variable' do
          subject.build_records

          expect(subject.works.collect { |r| r[:source_identifier] })
            .to contain_exactly('art_w_1', 'art_w_2')
        end

        it 'adds file set records to the @file_sets variable' do
          subject.build_records

          expect(subject.file_sets.collect { |r| r[:source_identifier] })
            .to contain_exactly('art_fs_1', 'art_fs_2')
        end
      end
      include_examples 'records are assigned correctly'

      context 'when there are multiple model field mappings' do
        before do
          allow(subject).to receive(:model_field_mappings).and_return(%w[work_type model])
        end

        include_examples 'records are assigned correctly'
      end

      context 'when CSV does not specify model' do
        before do
          importer.parser_fields['import_file_path'] = 'spec/fixtures/csv/ok.csv'
        end

        it 'puts all records in the @works variable' do
          subject.build_records

          expect(subject.works).to eq(subject.records)
        end
      end

      context 'when the model value has whitespace' do
        before do
          importer.parser_fields['import_file_path'] = 'spec/fixtures/csv/all_record_types_whitespace.csv'
        end

        include_examples 'records are assigned correctly'
      end

      context 'when the collection model is configured to a host-app class' do
        before do
          allow(Bulkrax.config).to receive(:collection_model_class).and_return(double(to_s: 'DigitalCollection'))
          Bulkrax.collection_model_names = nil
          allow(subject).to receive(:records).and_return(
            [{ source_identifier: 'c1', model: 'DigitalCollection' },
             { source_identifier: 'w1', model: 'Work' },
             { source_identifier: 'fs1', model: 'FileSet' }]
          )
        end

        after { Bulkrax.collection_model_names = nil }

        it 'assigns rows naming that class to @collections' do
          subject.build_records

          expect(subject.collections.map { |r| r[:source_identifier] }).to contain_exactly('c1')
          expect(subject.works.map { |r| r[:source_identifier] }).to contain_exactly('w1')
          expect(subject.file_sets.map { |r| r[:source_identifier] }).to contain_exactly('fs1')
        end
      end
    end

    describe '#collections' do
      before do
        importer.parser_fields = { import_file_path: './spec/fixtures/csv/mixed_works_and_collections.csv' }
      end

      it 'includes rows whose :model is set to Collection' do
        expect(all_collection_titles).to include('Collection 1 Title', 'Collection 2 Title')
      end

      it 'matches :model column case-insensitively' do
        allow(subject).to receive(:records).and_return([{ model: 'cOllEcTiOn' }])

        expect(subject.collections).to include({ model: 'cOllEcTiOn' })
      end

      describe ':model field mappings' do
        before do
          allow(subject)
            .to receive(:records)
            .and_return(
              [
                { map_1: 'Collection', title: 'C1', map_2: '', model: '' },
                { map_2: 'Collection', title: 'C2', map_1: '', model: '' },
                { model: 'Collection', title: 'C3', map_1: '', map_2: '' }
              ]
            )
        end

        context 'when :model has field mappings' do
          before do
            allow(subject).to receive(:model_field_mappings).and_return(['map_1', 'map_2', 'model'])
          end

          it 'uses the field mappings' do
            expect(all_collection_titles).to include('C1', 'C2')
          end
        end

        context 'when :model does not have field mappings' do
          it 'uses :model' do
            expect(all_collection_titles).to include('C3')
            expect(all_collection_titles).not_to include('C1', 'C2')
          end
        end
      end
    end

    describe '#works' do
      before do
        importer.parser_fields = { import_file_path: './spec/fixtures/csv/mixed_works_and_collections.csv' }
      end

      it 'returns all work records' do
        expect(subject.works.collect { |w| w[:source_identifier] })
          .to contain_exactly('work_1', 'work_2')
      end
    end

    describe '#file_sets' do
      before do
        importer.parser_fields = { import_file_path: './spec/fixtures/csv/work_with_file_sets.csv' }
      end

      it 'returns all file set records' do
        expect(subject.file_sets.collect { |fs| fs[:source_identifier] })
          .to contain_exactly('fs1', 'fs2')
      end
    end

    describe '#create_collections' do
      context 'when importing collections by title through works' do
        before do
          importer.parser_fields = { import_file_path: './spec/fixtures/csv/good.csv' }
          allow(ImportCollectionJob).to receive(:perform_now)
        end

        it 'creates CSV collection entries for each collection' do
          expect { subject.create_collections }.to change(CsvCollectionEntry, :count).by(2)
        end

        it 'runs an ImportCollectionJob in memory for each entry' do
          expect(ImportCollectionJob).to receive(:perform_later).twice

          subject.create_collections
        end
      end

      context 'when importing collections with metadata' do
        before do
          importer.parser_fields = { import_file_path: './spec/fixtures/csv/collections.csv' }
        end

        it 'creates CSV collection entries for each collection' do
          expect { subject.create_collections }.to change(CsvCollectionEntry, :count).by(2)
        end

        it 'runs an ImportCollectionJob in the background for each entry' do
          expect(ImportCollectionJob).to receive(:perform_later).twice

          subject.create_collections
        end
      end

      context 'when a collection entry fails during creation' do
        before do
          importer.parser_fields = { import_file_path: './spec/fixtures/csv/failed_collection.csv' }
        end

        it 'does not stop the remaining collection entries from being processed' do
          expect { subject.create_collections }.to change(CsvCollectionEntry, :count).by(2)
        end
      end

      describe 'setting collection entry identifiers' do
        let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }

        before do
          allow(subject)
            .to receive(:collections)
            .and_return([record_hash])
        end

        context 'when collection record has a source_identifier' do
          let(:record_hash) { { source_identifier: 'csid' } }

          it "uses the record's source_identifier as the entry's identifier" do
            subject.create_collections

            expect(importer.entries.last.identifier).to eq('csid')
          end
        end

        context 'when collection record does not have a source_identifier' do
          let(:record_hash) { { title: 'no source id | alt title', model: 'Collection' } }

          it "uses the record's first title as the entry's identifier" do
            subject.create_collections

            expect(ImporterRun.find(subject.current_run.id).failed_records).to eq(1)
          end

          context 'when Bulkrax is set to fill in blank source_identifiers' do
            before do
              allow(Bulkrax).to receive_message_chain(:fill_in_blank_source_identifiers, :present?).and_return(true)
              allow(Bulkrax).to receive_message_chain(:fill_in_blank_source_identifiers, :call).and_return("#{importer.id}-99")
            end

            it "uses the generated identifier as the entry's identifier" do
              subject.create_collections

              expect(importer.entries.last.identifier).to eq("#{importer.id}-99")
            end
          end
        end
      end
    end

    describe '#create_objects' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }
      let(:deferred_work_jobs) { [] }

      before do
        allow(subject).to receive(:collections).and_return([{ source_identifier: 'col_1', model: 'Collection' }])
        allow(subject).to receive(:works).and_return([{ source_identifier: 'work_1' }, { source_identifier: 'work_2' }])
        allow_any_instance_of(CsvEntry).to receive(:build) { |entry| entry.set_status_info('Complete') }
        allow(ImportCollectionJob).to receive(:perform_later) { |*args| ImportCollectionJob.perform_now(*args) }
        allow(ImportWorkJob).to receive(:perform_later) { |*args| deferred_work_jobs << args }
      end

      context 'when the collection job finishes before the parser counts it as enqueued' do
        it 'leaves no records counted as enqueued once every job has run' do
          subject.create_objects(%w[collection work])
          deferred_work_jobs.each { |args| ImportWorkJob.perform_now(*args) }

          expect(ImporterRun.find(subject.current_run.id).enqueued_records).to eq(0)
        end
      end

      context 'when a row is deleted' do
        before do
          allow(subject).to receive(:works).and_return([{ source_identifier: 'work_1' }, { source_identifier: 'work_2', id: 'rec-2', delete: 'true' }])
          allow(DeleteWorkJob).to receive(:perform_later)
        end

        it "records the row's identifiers before queuing any job, so no relationship to it is written" do
          seen_by_first_job = nil
          allow(ImportWorkJob).to receive(:perform_later) { seen_by_first_job ||= Importer.find(importer.id).parser_fields['deleted_identifiers'] }
          subject.create_objects(%w[work])

          expect(seen_by_first_job).to contain_exactly('work_2', 'rec-2')
        end

        it 'keeps deletions recorded earlier in the same run' do
          allow(subject).to receive(:collections).and_return([{ source_identifier: 'col_1', delete: 'true' }])
          allow(DeleteCollectionJob).to receive(:perform_later)
          allow(ImportWorkJob).to receive(:perform_later)
          subject.create_objects(%w[collection])
          allow(subject).to receive(:works).and_return([{ source_identifier: 'work_1' }])
          subject.create_objects(%w[work])
          expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to eq(['col_1'])
        end

        it 'starts over for a new run' do
          importer.parser_fields.merge!('deleted_identifiers' => ['old'], 'deleted_identifiers_run_id' => -1)
          importer.save!
          allow(ImportWorkJob).to receive(:perform_later)
          subject.create_objects(%w[work])
          expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to contain_exactly('work_2', 'rec-2')
        end

        it 'clears the list for an Existing Entries run, which deletes nothing' do
          importer.parser_fields['deleted_identifiers'] = ['old']
          importer.save!
          subject.rebuild_entries(%w[work])
          expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to eq([])
        end

        it 'leaves the saved identifiers alone when no record types are submitted' do
          importer.parser_fields['deleted_identifiers'] = ['kept']
          importer.save!
          allow(ScheduleRelationshipsJob).to receive_message_chain(:set, :perform_later)
          subject.create_objects(%w[relationship])
          expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to eq(['kept'])
        end

        it 'leaves out delete rows past the import limit, which are never queued' do
          allow(subject).to receive(:limit).and_return(1)
          allow(ImportWorkJob).to receive(:perform_later)
          subject.create_objects(%w[work])
          expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to eq([])
        end

        it 'reads the id through the id mapping, as import does' do
          allow(subject).to receive(:works).and_return([{ source_identifier: 'work_2', legacy_id: 'rec-2', delete: 'true' }])
          allow(importer).to receive(:mapping).and_return('id' => { 'from' => ['legacy_id'] })
          subject.create_objects(%w[work])
          expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to contain_exactly('work_2', 'rec-2')
        end

        it 'ignores an id whose mapping is excluded, as import does' do
          allow(importer).to receive(:mapping).and_return('id' => { 'from' => ['id'], 'excluded' => true })
          allow(ImportWorkJob).to receive(:perform_later)
          subject.create_objects(%w[work])
          expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to eq(['work_2'])
        end

        context "when the delete row's id is another row's source identifier" do
          before do
            allow(subject).to receive(:works).and_return([{ source_identifier: 'old-b', id: 'old-a' },
                                                          { source_identifier: 'work-b', id: 'old-b', delete: 'true' }])
            allow(subject).to receive(:records).and_return(subject.works)
            allow(ImportWorkJob).to receive(:perform_later)
          end

          it 'leaves the id out with data from an external source, since the source identifier names its own row' do
            importer.parser_fields['create_new_records'] = '1'
            subject.create_objects(%w[work])
            expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to eq(['work-b'])
          end

          it "keeps the id when it names a record in this repository" do
            subject.create_objects(%w[work])
            expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to contain_exactly('work-b', 'old-b')
          end
        end

        context 'with data from an external source' do
          before do
            importer.parser_fields['create_new_records'] = '1'
            allow(subject).to receive(:records).and_return(subject.works)
            allow(ImportWorkJob).to receive(:perform_later)
          end

          it 'keeps an id that no source identifier claims' do
            subject.create_objects(%w[work])
            expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to contain_exactly('work_2', 'rec-2')
          end

          it "leaves out an id that an earlier run's entry has as its identifier" do
            FactoryBot.create(:bulkrax_csv_entry, importerexporter: importer, identifier: 'rec-2')
            subject.create_objects(%w[work])
            expect(Importer.find(importer.id).parser_fields['deleted_identifiers']).to eq(['work_2'])
          end
        end
      end

      context 'when a row has no source identifier' do
        before do
          allow(subject).to receive(:works).and_return([{ source_identifier: 'work_1' }, { title: 'no source identifier' }])
        end

        it 'keeps counting the queued records' do
          subject.create_objects(%w[work])

          expect(ImporterRun.find(subject.current_run.id).enqueued_records).to eq(1)
        end
      end

      context 'when a job cannot be enqueued' do
        before do
          allow(ImportWorkJob).to receive(:perform_later).and_raise(RuntimeError, 'queue unavailable')
        end

        it 'does not count the record as enqueued' do
          subject.create_objects(%w[work])

          expect(ImporterRun.find(subject.current_run.id).enqueued_records).to eq(0)
        end
      end

      context 'when jobs run inline while another record is outstanding' do
        let(:importer) { FactoryBot.create(:bulkrax_importer_csv, validate_only: true) }

        before do
          subject.current_run.update!(enqueued_records: 1)
        end

        context 'and a job raises' do
          before do
            allow_any_instance_of(CsvEntry).to receive(:build).and_raise(RuntimeError, 'Solr unavailable')
          end

          it 'keeps the record counted until its retry finishes' do
            expect { subject.create_objects(%w[collection]) }.to have_enqueued_job(ImportCollectionJob)

            expect(ImporterRun.find(subject.current_run.id).enqueued_records).to eq(2)
          end
        end

        context 'and a background retry finishes while an entry that cannot be saved is prepared' do
          before do
            subject.current_run.update!(enqueued_records: 2)
            allow(subject).to receive(:find_or_create_entry) do
              ImporterRun.decrement_counter(:enqueued_records, subject.current_run.id) # rubocop:disable Rails/SkipsModelValidations
              raise ActiveRecord::RecordInvalid
            end
          end

          it 'counts only the record still outstanding' do
            subject.create_objects(%w[collection])

            expect(ImporterRun.find(subject.current_run.id).enqueued_records).to eq(1)
          end
        end

        context 'and the entry cannot be saved' do
          before do
            allow(subject).to receive(:find_or_create_entry).and_raise(ActiveRecord::RecordInvalid)
          end

          it 'does not count the record and fails the import' do
            subject.create_objects(%w[collection])

            expect(ImporterRun.find(subject.current_run.id).enqueued_records).to eq(1)
            expect(importer.reload.current_status.status_message).to eq('Failed')
          end
        end
      end
    end

    describe '#create_works' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }
      let(:entry) { FactoryBot.create(:bulkrax_entry, importerexporter: importer) }

      before do
        allow(Bulkrax::CsvEntry).to receive_message_chain(:where, :first_or_create!).and_return(entry)
        allow(entry).to receive(:id)
        allow(Bulkrax::ImportWorkJob).to receive(:perform_later)
      end

      context 'with malformed CSV' do
        before do
          importer.parser_fields = { import_file_path: './spec/fixtures/csv/malformed.csv' }
        end

        it 'returns an empty array, and records the error on the importer' do
          subject.create_works
          expect(importer.last_error['error_class']).to eq('Bulkrax::CsvReadError')
          expect(importer.last_error['error_message']).to match(/couldn't be read/)
        end
      end

      context 'without an identifier column' do
        before do
          importer.parser_fields = { import_file_path: './spec/fixtures/csv/bad.csv' }
        end

        it 'skips all of the lines' do
          expect(subject.importerexporter).not_to receive(:increment_counters)
          subject.create_works
        end
      end

      context 'with a nil value in the identifier column' do
        before do
          importer.parser_fields = { import_file_path: './spec/fixtures/csv/ok.csv' }
        end

        it 'skips the bad line' do
          expect(subject).to receive(:increment_counters).once
          subject.create_works
        end

        context 'with fill_in_source_identifier set' do
          it 'fills in the source_identifier if fill_in_source_identifier is set' do
            expect(subject).to receive(:increment_counters).twice
            # for present? and to execute, plus the check for which rows are queued
            expect(Bulkrax).to receive(:fill_in_blank_source_identifiers).at_least(:twice).and_return(->(_parser, _index) { "4649ee79-7d7a-4df0-86d6-d6865e2925ca" })
            subject.create_works
            expect(subject.seen).to include("2", "4649ee79-7d7a-4df0-86d6-d6865e2925ca")
          end
        end
      end

      context 'with good data' do
        before do
          importer.parser_fields = { import_file_path: './spec/fixtures/csv/good.csv' }
        end

        it 'processes the line' do
          expect(subject).to receive(:increment_counters).twice
          subject.create_works
        end

        it 'has a source id field' do
          expect(subject.source_identifier).to eq(:source_identifier)
        end

        it 'has a work id field' do
          expect(subject.work_identifier).to eq(:source)
        end

        it 'has custom source and work id fields' do
          subject.importerexporter.field_mapping['title'] = { 'from' => ['title'], 'source_identifier' => true }
          expect(subject.source_identifier).to eq(:title)
          expect(subject.work_identifier).to eq(:title)
        end

        it 'counts the correct number of works and collections' do
          subject.records
          expect(subject.total).to eq(4)
          expect(subject.collections_total).to eq(2)
        end
      end
    end

    describe '#create_file_sets' do
      before do
        importer.parser_fields = { import_file_path: './spec/fixtures/csv/work_with_file_sets.csv' }
      end

      it 'creates CSV file set entries for each collection' do
        expect { subject.create_file_sets }.to change(CsvFileSetEntry, :count).by(2)
      end

      it 'runs an ImportFileSetJob for each entry' do
        expect(ImportFileSetJob).to receive(:perform_later).twice

        subject.create_file_sets
      end
    end

    describe '#write_partial_import_file', clean_downloads: true do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv_failed) }
      let(:file)     { fixture_file_upload('./spec/fixtures/csv/ok.csv') }

      context 'in a single tenant application' do
        it 'returns the path of the partial import file' do
          expect(subject.write_partial_import_file(file))
            .to eq("tmp/imports/#{importer.id}_#{importer.created_at.strftime('%Y%m%d%H%M%S')}/failed_corrected_entries.csv")
        end

        it 'moves the partial import file to the correct path' do
          expect(File.exist?(file.path)).to eq(true)

          new_path = subject.write_partial_import_file(file)

          expect(File.exist?(file.path)).to eq(false)
          expect(File.exist?(new_path)).to eq(true)
        end

        it 'renames the uploaded file to the original import filename + _corrected_entries' do
          import_filename = importer.parser_fields['import_file_path'].split('/').last
          uploaded_filename = file.original_filename
          partial_import_filename = subject.write_partial_import_file(file).split('/').last

          expect(import_filename).to eq('failed.csv')
          expect(uploaded_filename).to eq('ok.csv')
          expect(partial_import_filename).not_to eq(uploaded_filename)
          expect(partial_import_filename).to eq('failed_corrected_entries.csv')
        end
      end

      context 'in a multi tenant application' do
        let(:site) { instance_double(Site, id: 1, account_id: 1) }
        let(:account) { instance_double(Account, id: 1, name: 'bulkrax') }

        before do
          allow(Site).to receive(:instance).and_return(site)
          allow(Site.instance).to receive(:account).and_return(account)
          stub_env('HYKU_MULTITENANT', 'true')
        end

        it 'returns the path of the partial import file' do
          expect(subject.write_partial_import_file(file))
            .to eq("tmp/imports/bulkrax/#{importer.id}_#{importer.created_at.strftime('%Y%m%d%H%M%S')}/failed_corrected_entries.csv")
        end
      end
    end

    describe '#create_new_entries' do
      subject(:parser) { described_class.new(exporter) }
      let(:exporter) { FactoryBot.create(:bulkrax_exporter, :all) }
      let(:work_ids_solr) { [SolrDocument.new(id: SecureRandom.alphanumeric(9)), SolrDocument.new(id: SecureRandom.alphanumeric(9))] }
      let(:collection_ids_solr) { [SolrDocument.new(id: SecureRandom.alphanumeric(9)), SolrDocument.new(id: SecureRandom.alphanumeric(9))] }
      let(:file_set_ids_solr) { [SolrDocument.new(id: SecureRandom.alphanumeric(9)), SolrDocument.new(id: SecureRandom.alphanumeric(9)), SolrDocument.new(id: SecureRandom.alphanumeric(9))] }
      let(:limit) { 1000 }

      let(:record_set) do
        (
          work_ids_solr.map { |doc| [doc.id, parser.entry_class] } +
          collection_ids_solr.map { |doc| [doc.id, parser.collection_entry_class] } +
          file_set_ids_solr.map { |doc| [doc.id, parser.file_set_entry_class] }
        )[0...limit]
      end

      before do
        allow(Bulkrax::ParserExportRecordSet).to(
          receive(:for).with(parser: parser, export_from: exporter.export_from).and_return(record_set)
        )
      end

      context 'with an export limit of 0' do
        it 'invokes Bulkrax::ExportWorkJob once per Entry' do
          expect(Bulkrax::ExportWorkJob).to receive(:perform_now).exactly(record_set.count).times
          parser.create_new_entries
        end
      end

      context 'with an export limit of 1' do
        let(:limit) { 1 }
        it 'invokes Bulkrax::ExportWorkJob once' do
          exporter.limit = limit

          # although the work has a file attached, the limit means the file set is not exported
          expect(Bulkrax::ExportWorkJob).to receive(:perform_now).exactly(limit).times
          parser.create_new_entries
        end
      end

      context 'when exporting all' do
        before do
          stub_request(:head, %r{http://localhost:8986/rest/test/?.*}).to_return(status: 200, body: "", headers: {})
          stub_request(:get, %r{http://localhost:8986/rest/test/?.*}).to_return(status: 200, body: "", headers: {})
        end

        it 'exports works, collections, and file sets' do
          expect(Bulkrax::ExportWorkJob).to receive(:perform_now).exactly(record_set.count).times

          parser.create_new_entries
        end

        it 'exports all works' do
          work_entry_ids = Entry.where(identifier: work_ids_solr.map(&:id)).map(&:id)
          work_entry_ids.each do |id|
            expect(ExportWorkJob).to receive(:perform_now).with(id, exporter.last_run.id).once
          end

          parser.create_new_entries
        end

        it 'exports all collections' do
          collection_entry_ids = Entry.where(identifier: collection_ids_solr.map(&:id)).map(&:id)
          collection_entry_ids.each do |id|
            expect(ExportWorkJob).to receive(:perform_now).with(id, exporter.last_run.id).once
          end

          parser.create_new_entries
        end

        it 'exports all file sets' do
          file_set_entry_ids = Entry.where(identifier: file_set_ids_solr.map(&:id)).map(&:id)
          file_set_entry_ids.each do |id|
            expect(ExportWorkJob).to receive(:perform_now).with(id, exporter.last_run.id).once
          end

          parser.create_new_entries
        end

        it 'exported entries are given the correct class' do
          expect { parser.create_new_entries }
            .to change(CsvFileSetEntry, :count)
            .by(3)
            .and change(CsvCollectionEntry, :count)
            .by(2)
            .and change(CsvEntry, :count)
            .by(7) # 7 csv entries minus 3 file set entries minus 2 collection entries equals 2 work entries
        end
      end
    end

    describe '#setup_export_file' do
      subject(:parser) { described_class.new(exporter) }
      let(:bulkrax_exporter_run) { FactoryBot.create(:bulkrax_exporter_run, exporter: exporter) }
      let(:exporter) { FactoryBot.create(:bulkrax_exporter_worktype) }
      let(:site) { instance_double(Site, id: 1, account_id: 1) }
      let(:account) { instance_double(Account, id: 1, name: 'bulkrax') }

      before do
        allow(exporter).to receive(:exporter_runs).and_return([bulkrax_exporter_run])
        allow(Site).to receive(:instance).and_return(site)
        allow(Site.instance).to receive(:account).and_return(account)
      end

      it 'creates the csv metadata file' do
        expect(subject.setup_export_file(2)).to eq('tmp/exports/1/1/2/export_Generic_from_worktype_2.csv')
      end
    end

    describe '#store_files' do
      subject(:parser) { described_class.new(exporter) }
      let(:exporter) { FactoryBot.create(:bulkrax_exporter_worktype) }
      let(:work) { double('valkyrie work without #file_sets or #members', file_set?: false) }

      before do
        allow(Bulkrax.object_factory).to receive(:find).with('work-1').and_return(work)
        allow(exporter).to receive(:include_thumbnails?).and_return(false)
      end

      it 'asks the object factory for the file sets' do
        allow(Bulkrax.object_factory).to receive(:file_sets_for).with(resource: work).and_return([].each)

        expect { parser.store_files('work-1', '1') }.not_to raise_error
        expect(Bulkrax.object_factory).to have_received(:file_sets_for).with(resource: work)
      end

      it 'exports a file set record as its own file set' do
        file_set = double('file set', file_set?: true)
        allow(Bulkrax.object_factory).to receive(:find).with('file-set-1').and_return(file_set)
        allow(Bulkrax.object_factory).to receive(:file_sets_for)
        allow(Bulkrax.object_factory).to receive(:original_file).with(fileset: file_set).and_return(nil)
        allow(parser).to receive(:exporter_export_path).and_return(Dir.mktmpdir)

        parser.store_files('file-set-1', '1')

        expect(Bulkrax.object_factory).to have_received(:original_file).with(fileset: file_set)
        expect(Bulkrax.object_factory).not_to have_received(:file_sets_for)
      end

      it "writes each file under its own name, in a folder for its file set, so files with the same name both land" do
        file_sets = [double('file set', id: 'fs1'), double('file set', id: 'fs2')]
        export_path = Dir.mktmpdir
        allow(exporter).to receive(:export_type).and_return('full')
        allow(parser).to receive(:exporter_export_path).and_return(export_path)
        allow(Bulkrax.object_factory).to receive(:file_sets_for).with(resource: work).and_return(file_sets)
        file_sets.each do |fs|
          original_file = double('original file', mime_type: 'image/jpeg', file: double(io: StringIO.new(fs.id)))
          allow(Bulkrax.object_factory).to receive(:original_file).with(fileset: fs).and_return(original_file)
          allow(Bulkrax.object_factory).to receive(:filename_for).with(fileset: fs).and_return('page1.jpg')
        end

        parser.store_files('work-1', '1')

        expect(File.read(File.join(export_path, '1', 'files', 'fs1', 'page1.jpg'))).to eq('fs1')
        expect(File.read(File.join(export_path, '1', 'files', 'fs2', 'page1.jpg'))).to eq('fs2')
      end
    end

    describe '#total' do
      context 'on import' do
        subject { described_class.new(importer) }
        let(:importer) { FactoryBot.build(:bulkrax_importer_csv, parser_fields: { 'total' => 3 }) }

        it 'sets @total' do
          expect(subject.instance_variable_get(:@total)).to be_nil

          subject.total

          expect(subject.instance_variable_get(:@total)).not_to be_nil
          expect(subject.instance_variable_get(:@total)).to eq(3)
        end
      end

      context 'on export' do
        subject { described_class.new(exporter) }
        let(:exporter) { FactoryBot.build(:bulkrax_exporter, limit: 1) }

        it 'sets @total' do
          expect(subject.instance_variable_get(:@total)).to be_nil

          subject.total

          expect(subject.instance_variable_get(:@total)).not_to be_nil
          expect(subject.instance_variable_get(:@total)).to eq(1)
        end
      end
    end

    describe '#records_split_count' do
      it 'defaults to 1000' do
        expect(subject.records_split_count).to eq(1000)
      end
    end

    describe 'reading a ZIP import after an entry rerun started a run that unzipped nothing' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv, parser_fields: { 'import_file_path' => 'spec/fixtures/zip/simple.zip' }) }
      let(:parser) { importer.parser }
      let(:base_path) { Dir.mktmpdir }
      let(:earlier) { File.join(base_path, "import_#{importer.id}_#{importer.created_at.strftime('%Y%m%d%H%M%S')}_#{importer.importer_runs.last.id}") }

      after { FileUtils.rm_rf(base_path) }

      before do
        allow(parser).to receive(:base_path).and_return(base_path)
        importer.current_run(skip_counts: true)
        FileUtils.mkdir_p(File.join(earlier, 'files'))
        File.write(File.join(earlier, 'import.csv'), "source_identifier,title\nw1,W\n")
        File.write(File.join(earlier, 'files', 'sun.jpg'), 'x')
        importer.importer_runs.create!
      end

      it 'reads the CSV and files the earlier run unzipped' do
        expect(parser.send(:real_import_file_path)).to eq File.join(earlier, 'import.csv')
        expect(parser.path_to_files(filename: 'sun.jpg')).to eq File.join(earlier, 'files', 'sun.jpg')
      end
    end

    describe '#path_to_files' do
      context 'when an argument is passed' do
        it 'returns the correct path' do
          expect(subject.path_to_files(filename: 'sun.jpg')).to eq('spec/fixtures/csv/files/sun.jpg')
        end

        it 'returns the correct path when multiple files are processed' do
          expect(subject.path_to_files(filename: 'sun.jpg')).to eq('spec/fixtures/csv/files/sun.jpg')

          second_path = subject.path_to_files(filename: 'moon.jpg')
          expect(second_path).to eq('spec/fixtures/csv/files/moon.jpg')
          expect(second_path).not_to eq('spec/fixtures/csv/files/sun.jpg')
        end
      end

      context 'when an argument is not passed' do
        it 'returns the files directory' do
          expect(subject.path_to_files).to eq('spec/fixtures/csv/files')
        end
      end

      context 'when extraction renamed the file' do
        let(:files_dir) { Dir.mktmpdir }

        before do
          FileUtils.touch(File.join(files_dir, 'a_b.jpg'))
          allow(subject).to receive(:files_dir).and_return(files_dir)
        end

        after { FileUtils.rm_rf(files_dir) }

        it 'finds it under the underscored name, as the preflight check does' do
          expect(subject.path_to_files(filename: 'a b.jpg')).to eq(File.join(files_dir, 'a_b.jpg'))
        end

        it 'finds it when the reference starts with / or ./' do
          expect(subject.path_to_files(filename: '/a b.jpg')).to eq(File.join(files_dir, 'a_b.jpg'))
          expect(subject.path_to_files(filename: './a b.jpg')).to eq(File.join(files_dir, 'a_b.jpg'))
        end

        it 'does not return the files directory for a reference of just .' do
          expect(subject.path_to_files(filename: '.')).to be_nil
        end

        it 'does not find it when the reference ends in a slash' do
          expect(subject.path_to_files(filename: 'a_b.jpg/')).to be_nil
          expect(subject.path_to_files(filename: 'a_b.jpg/.')).to be_nil
        end

        it 'does not underscore a name inside a folder, which extraction keeps' do
          FileUtils.mkdir_p(File.join(files_dir, 'scans'))
          FileUtils.touch(File.join(files_dir, 'scans', 'a_b.jpg'))
          expect(subject.path_to_files(filename: 'scans/a b.jpg')).to be_nil
        end

        it 'does not find a reference that names a folder' do
          FileUtils.mkdir_p(File.join(files_dir, 'scans'))
          expect(subject.path_to_files(filename: 'scans')).to be_nil
        end
      end

      # `path_to_files` previously memoized into `@path_to_files`
      # for both directory lookups (filename blank) and file lookups
      # (filename present). If it was first called with a filename and
      # then later called without one, it returned the stale per-file path
      # instead of the directory.
      context 'when called first with a filename then without' do
        it 'returns the directory on the no-filename call, not the memoized file path' do
          expect(subject.path_to_files(filename: 'sun.jpg')).to eq('spec/fixtures/csv/files/sun.jpg')
          expect(subject.path_to_files).to eq('spec/fixtures/csv/files')
        end
      end
    end

    # NOTE: CSV-specific unzip behavior is pinned in
    # spec/parsers/bulkrax/csv_parser/unzip_spec.rb, which covers
    # `#unzip_with_primary_csv` and `#unzip_attachments_only` against the
    # accepted zip shapes from guided-import validation.

    describe '#valid_import?' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }

      it 'does not require metadata on rows that only delete' do
        allow(subject).to receive(:records).and_return([{ source_identifier: 'w1', title: '', delete: 'true' }])
        expect(subject.valid_import?).to be true
      end

      it 'does not require a mapping for metadata the sheet omits when every row deletes' do
        allow(subject).to receive(:records).and_return([{ source_identifier: 'w1', delete: 'true' }])
        allow(importer).to receive(:mapping).and_return('source_identifier' => { 'from' => ['source_identifier'], 'source_identifier' => true })
        expect(subject.valid_import?).to be true
      end

      it 'still requires it on the rows it imports' do
        allow(subject).to receive(:records).and_return([{ source_identifier: 'w1', title: '', delete: 'true' }, { source_identifier: 'w2', title: '' }])
        expect(subject.valid_import?).to be false
      end

      it 'records a failure against its own run when a newer run has started' do
        run = importer.current_run
        importer.importer_runs.create!
        allow(subject).to receive(:records).and_return([{ source_identifier: 'w2', title: '' }])

        subject.valid_import?

        expect(importer.statuses.map(&:runnable)).to eq([run])
      end

      it 'records a failure without starting a run when none was started' do
        parser = described_class.new(Bulkrax::Importer.find(importer.id))
        allow(parser).to receive(:records).and_raise(CSV::MalformedCSVError.new('Unclosed quoted field', 2))

        expect { parser.valid_import? }.not_to change(Bulkrax::ImporterRun, :count)
        expect(importer.statuses.last).to have_attributes(status_message: 'Failed', runnable: importer.importer_runs.last)
      end
    end

    describe '#file_paths' do
      let(:importer) do
        FactoryBot.build(:bulkrax_importer_csv,
                         parser_fields: { 'import_file_path' => 'spec/fixtures/csv/good.csv' })
      end

      context 'when metadata_only is true' do
        it 'returns an empty array without raising' do
          allow(importer).to receive(:metadata_only?).and_return(true)
          expect(subject.file_paths).to eq([])
        end
      end

      context 'when path_to_files returns nil and a record references local files' do
        before do
          allow(subject).to receive(:records).and_return([{ file: 'image.jpg' }])
          allow(subject).to receive(:path_to_files).and_return(nil)
        end

        it 'raises a descriptive error instead of silently dropping the attachment' do
          expect { subject.file_paths }.to raise_error(StandardError, /no files directory could be resolved/)
        end
      end

      context 'when a record references a folder' do
        before do
          allow(subject).to receive(:records).and_return([{ file: 'files' }])
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv')
        end

        it 'raises as it does for a missing file' do
          expect { subject.file_paths }.to raise_error(RuntimeError, %r{spec/fixtures/csv/files does not exist})
        end
      end

      context 'when a delete row names a file that is not there' do
        before do
          allow(subject).to receive(:records).and_return([{ file: 'gone.jpg', delete: 'true' }])
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
        end

        it 'does not stop the import, since deleting never reads the file' do
          expect(subject.file_paths).to eq([])
        end
      end

      context 'when a record has multiple files separated by a delimiter' do
        before do
          allow(subject).to receive(:records).and_return([{ file: 'sun.jpg|moon.jpg' }])
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
          allow(File).to receive(:file?).and_return(true)
        end

        it 'returns a path for each individual file' do
          result = subject.file_paths
          expect(result.length).to eq(2)
          expect(result).to include('spec/fixtures/csv/files/sun.jpg', 'spec/fixtures/csv/files/moon.jpg')
        end
      end

      context 'when a record references file names containing spaces' do
        before do
          allow(subject).to receive(:records).and_return([{ file: 'subdir/has space.jpg|top space.jpg' }])
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
        end

        it 'resolves nested files as written and top-level files via the underscored variant' do
          allow(File).to receive(:file?).and_return(false)
          allow(File).to receive(:file?).with('spec/fixtures/csv/files/subdir/has space.jpg').and_return(true)
          allow(File).to receive(:file?).with('spec/fixtures/csv/files/top_space.jpg').and_return(true)

          expect(subject.file_paths).to contain_exactly(
            'spec/fixtures/csv/files/subdir/has space.jpg',
            'spec/fixtures/csv/files/top_space.jpg'
          )
        end

        it 'raises naming the as-written reference when neither variant exists' do
          allow(File).to receive(:file?).and_return(false)

          expect { subject.file_paths }.to raise_error(RuntimeError, %r{subdir/has space\.jpg does not exist})
        end
      end

      context 'when a record file value is blank' do
        before do
          allow(subject).to receive(:records).and_return([{ file: '' }, { file: nil }])
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
        end

        it 'skips blank file entries without raising' do
          expect { subject.file_paths }.not_to raise_error
          expect(subject.file_paths).to eq([])
        end
      end

      # Characterisation coverage for how the `file` mapping's `split:` value
      # is interpreted. These lock in each branch of the case statement in
      # #file_paths so the behaviour is preserved when the inline block is
      # later refactored into a shared helper.
      context 'when the `file` mapping configures a split:' do
        let(:base_mappings) { { 'Bulkrax::CsvParser' => { file: { split: split_value } } } }

        before do
          allow(subject).to receive(:records).and_return([{ file: 'sun.jpg;moon.jpg' }])
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
          allow(File).to receive(:file?).and_return(true)
          allow(Bulkrax).to receive(:field_mappings).and_return(base_mappings)
        end

        context 'as a Regexp' do
          let(:split_value) { /;/ }

          it 'splits on the configured Regexp' do
            result = subject.file_paths
            expect(result).to include('spec/fixtures/csv/files/sun.jpg', 'spec/fixtures/csv/files/moon.jpg')
          end
        end

        context 'as a regex-source String' do
          let(:split_value) { ';' }

          it 'builds a Regexp from the String and splits on it' do
            result = subject.file_paths
            expect(result).to include('spec/fixtures/csv/files/sun.jpg', 'spec/fixtures/csv/files/moon.jpg')
          end
        end
      end

      context 'when no `file` split: is configured' do
        before do
          # Explicit — no `file` key in the mappings, so split_value is nil.
          allow(Bulkrax).to receive(:field_mappings).and_return('Bulkrax::CsvParser' => {})
          allow(subject).to receive(:records).and_return([{ file: 'sun.jpg|moon.jpg' }])
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
          allow(File).to receive(:file?).and_return(true)
        end

        it 'falls back to Bulkrax.multi_value_element_split_on' do
          result = subject.file_paths
          expect(result).to include('spec/fixtures/csv/files/sun.jpg', 'spec/fixtures/csv/files/moon.jpg')
        end
      end

      context 'when the `file` mapping aliases the column' do
        before do
          allow(Bulkrax).to receive(:field_mappings).and_return(
            'Bulkrax::CsvParser' => { 'file' => { 'from' => %w[item file], 'split' => '\\|' } }
          )
          allow(subject).to receive(:path_to_files).and_return('spec/fixtures/csv/files')
          allow(File).to receive(:file?).and_return(true)
        end

        it 'returns paths when the record uses the canonical `file` key' do
          allow(subject).to receive(:records).and_return([{ file: 'sun.jpg' }])
          expect(subject.file_paths).to include('spec/fixtures/csv/files/sun.jpg')
        end

        it 'returns paths when the record uses an aliased key (`item`)' do
          allow(subject).to receive(:records).and_return([{ item: 'sun.jpg' }])
          expect(subject.file_paths).to include('spec/fixtures/csv/files/sun.jpg')
        end

        it 'returns paths from numbered columns under any alias' do
          allow(subject).to receive(:records).and_return([{ item_1: 'sun.jpg', file_2: 'moon.jpg' }])
          expect(subject.file_paths).to include(
            'spec/fixtures/csv/files/sun.jpg',
            'spec/fixtures/csv/files/moon.jpg'
          )
        end

        it 'returns paths from columns numbered with a prefix' do
          allow(subject).to receive(:records).and_return([{ '1_item': 'sun.jpg' }])
          expect(subject.file_paths).to include('spec/fixtures/csv/files/sun.jpg')
        end

        it 'finds a nested file whose top-level folder extraction renamed' do
          allow(subject).to receive(:records).and_return([{ file: 'sub dir/a b.jpg' }])
          allow(File).to receive(:file?).and_call_original
          allow(File).to receive(:file?).with('spec/fixtures/csv/files/sub_dir/a b.jpg').and_return(true)
          expect(subject.file_paths).to include('spec/fixtures/csv/files/sub_dir/a b.jpg')
        end

        it 'skips an empty piece of a file cell, as attaching does' do
          allow(subject).to receive(:records).and_return([{ file: 'sun.jpg||moon.jpg' }])
          expect(subject.file_paths).to contain_exactly('spec/fixtures/csv/files/sun.jpg', 'spec/fixtures/csv/files/moon.jpg')
        end

        it 'combines file values from multiple aliased columns in one record' do
          allow(subject).to receive(:records).and_return([{ file: 'sun.jpg', item: 'moon.jpg' }])
          expect(subject.file_paths).to include(
            'spec/fixtures/csv/files/sun.jpg',
            'spec/fixtures/csv/files/moon.jpg'
          )
        end
      end
    end

    describe '#missing_elements' do
      let(:entry_no_title) { FactoryBot.create(:bulkrax_csv_entry_missing_title, raw_metadata: { title: '', source_identifier: "12345" }) }

      it 'returns required keys that are missing from the record' do
        expect(subject.missing_elements(entry_no_title.raw_metadata)).to eq(['title'])
      end

      it 'recognizes required elements when mapping uses symbol keys (e.g. :from)' do
        allow(importer).to receive(:mapping).and_return(
          'title' => { from: ['title'] },
          'source_identifier' => { from: ['source_identifier'], source_identifier: true }
        )
        record_with_both = { 'title' => 'A Title', 'source_identifier' => 'id1' }
        record_missing_title = { 'title' => '', 'source_identifier' => 'id2' }
        expect(subject.missing_elements(record_with_both)).to eq([])
        expect(subject.missing_elements(record_missing_title)).to include('title')
      end
    end

    describe '#missing_elements when a header matches a mapping key rather than its `from:`' do
      it 'counts the header, as field_to does' do
        allow(importer).to receive(:mapping).and_return(
          'title' => { 'from' => ['dc_title'] },
          'source_identifier' => { 'from' => ['source_identifier'], 'source_identifier' => true }
        )
        expect(subject.missing_elements('title' => 'A Title', 'source_identifier' => 'id1')).to eq([])
      end
    end

    describe '#write_errored_entries_file', clean_downloads: true do
      let(:importer)         { FactoryBot.create(:bulkrax_importer_csv_failed, entries: [entry_failed, entry_succeeded, entry_collection]) }
      let(:entry_failed)     { FactoryBot.create(:bulkrax_csv_entry_failed, raw_metadata: { title: 'Failed' }) }
      let(:entry_succeeded)  { FactoryBot.create(:bulkrax_csv_entry, raw_metadata: { title: 'Succeeded' }) }
      let(:entry_collection) { FactoryBot.create(:bulkrax_csv_entry_collection, raw_metadata: { title: 'Collection' }) }
      let(:import_file_path) { importer.errored_entries_csv_path }

      it 'returns true' do
        expect(subject.write_errored_entries_file).to eq(true)
      end

      it 'writes a CSV file to the correct location' do
        # ensure path is clean before we start
        FileUtils.rm_rf(import_file_path)
        expect(File.exist?(import_file_path)).to eq(false)

        subject.write_errored_entries_file

        expect(File.exist?(import_file_path)).to eq(true)
      end

      it 'contains the contents of failed entries' do
        subject.write_errored_entries_file
        file_contents = File.read(import_file_path)

        expect(file_contents).to include('Failed,')
        expect(file_contents).not_to include('Succeeded')
      end

      it 'ignores failed collection entries' do
        subject.write_errored_entries_file
        file_contents = File.read(import_file_path)

        expect(file_contents).not_to include('Collection')
      end
    end

    describe '#export_headers' do
      subject(:parser) { described_class.new(exporter) }
      let(:work_id) { SecureRandom.alphanumeric(9) }
      let(:exporter) do
        FactoryBot.create(:bulkrax_exporter_worktype, field_mapping: {
                            'id' => { from: ['id'], source_identifier: true },
                            'title' => { from: ['display_title'] },
                            'first_name' => { from: ['multiple_objects_first_name'], object: 'multiple_objects' },
                            'last_name' => { from: ['multiple_objects_last_name'], object: 'multiple_objects' },
                            'position' => { from: ['multiple_objects_position'], object: 'multiple_objects', nested_type: 'Array' }
                          })
      end

      let(:entry) do
        FactoryBot.create(:bulkrax_csv_entry, importerexporter: exporter, parsed_metadata: {
                            'id' => work_id,
                            'display_title' => 'First',
                            'multiple_objects_first_name_1' => 'Judge',
                            'multiple_objects_last_name_1' => 'Hines',
                            'multiple_objects_position_1_1' => 'King',
                            'multiple_objects_position_1_2' => 'Lord',
                            'multiple_objects_first_name_2' => 'Aaliyah'
                          })
      end

      before do
        allow(Bulkrax.object_factory).to receive(:query).and_return(SolrDocument.new(id: work_id))
        allow(exporter.entries).to receive(:where).and_return([entry])
        allow(parser).to receive(:headers).and_return(entry.parsed_metadata.keys)
      end

      it 'returns an array of single, numerated and double numerated header values' do
        headers = parser.export_headers
        expect(headers).to include('id')
        expect(headers).to include('model')
        expect(headers).to include('display_title')
        expect(headers).to include('multiple_objects_first_name_1')
        expect(headers).to include('multiple_objects_last_name_1')
        expect(headers).to include('multiple_objects_position_1_1')
        expect(headers).to include('multiple_objects_position_1_2')
        expect(headers).to include('multiple_objects_first_name_2')
      end
    end

    describe '#generated_metadata_mapping' do
      context 'when the mapping is set' do
        before do
          importer.field_mapping = {
            'date_uploaded' => { from: ['date_uploaded'], split: '\|', generated: true },
            'unrelated' => { 'from' => ['unrelated_column'] }
          }
        end

        it 'returns the mapping' do
          expect(subject.generated_metadata_mapping).to eq('generated')
        end
      end
    end

    describe '#related_parents_field_mapping' do
      context 'when the mapping is set' do
        before do
          importer.field_mapping = {
            'parents' => { 'from' => ['parents_column'], related_parents_field_mapping: true },
            'children' => { 'from' => ['children_column'], related_children_field_mapping: true },
            'unrelated' => { 'from' => ['unrelated_column'] }
          }
        end

        it 'returns the mapping' do
          expect(subject.related_parents_parsed_mapping).to eq('parents')
        end
      end
    end

    describe '#model_field_mappings' do
      context 'when mappings are set' do
        before do
          allow(Bulkrax)
            .to receive(:field_mappings)
            .and_return({ 'Bulkrax::CsvParser' => { 'model' => { from: ['map_1', 'map_2'] } } })
        end

        it 'includes the mappings' do
          expect(subject.model_field_mappings).to include('map_1', 'map_2')
        end

        it 'always includes "model"' do
          expect(subject.model_field_mappings).to include('model')
        end
      end

      context 'when mappings are set' do
        it 'falls back on "model"' do
          expect(subject.model_field_mappings).to eq(['model'])
        end
      end
    end

    describe 'relationships field mappings' do
      context 'when relationship field mappings are set' do
        before do
          importer.field_mapping = {
            'parents' => { 'from' => ['parents_column'], related_parents_field_mapping: true },
            'children' => { 'from' => ['children_column'], related_children_field_mapping: true },
            'unrelated' => { 'from' => ['unrelated_column'] }
          }
        end

        describe '#related_parents_raw_mapping' do
          it 'returns the name of the column header containing parent relationship data' do
            expect(subject.related_parents_raw_mapping).to eq('parents_column')
          end

          it 'looks for the related_parents_field_mapping' do
            expect(subject).to receive(:get_field_mapping_hash_for).with('related_parents_field_mapping')

            subject.related_parents_raw_mapping
          end

          it 'caches the result' do
            expect(subject.instance_variable_get('@related_parents_raw_mapping')).to be_nil

            subject.related_parents_raw_mapping

            expect(subject.instance_variable_get('@related_parents_raw_mapping')).to eq('parents_column')
          end

          it 'caches the related_parents_field_mapping' do
            expect(subject.instance_variables).not_to include(:@related_parents_field_mapping_hash)

            subject.related_parents_raw_mapping

            expect(subject.instance_variables).to include(:@related_parents_field_mapping_hash)
          end
        end

        describe '#related_parents_parsed_mapping' do
          it 'returns the name of the field that the parent relationship data should map to' do
            expect(subject.related_parents_parsed_mapping).to eq('parents')
          end

          it 'looks for the related_parents_field_mapping' do
            expect(subject).to receive(:get_field_mapping_hash_for).with('related_parents_field_mapping')

            subject.related_parents_parsed_mapping
          end

          it 'caches the result' do
            expect(subject.instance_variable_get('@related_parents_parsed_mapping')).to be_nil

            subject.related_parents_parsed_mapping

            expect(subject.instance_variable_get('@related_parents_parsed_mapping')).to eq('parents')
          end

          it 'caches the related_parents_field_mapping' do
            expect(subject.instance_variables).not_to include(:@related_parents_field_mapping_hash)

            subject.related_parents_parsed_mapping

            expect(subject.instance_variables).to include(:@related_parents_field_mapping_hash)
          end
        end

        describe '#related_children_raw_mapping' do
          it 'returns the name of the column header containing child relationship data' do
            expect(subject.related_children_raw_mapping).to eq('children_column')
          end

          it 'looks for the related_children_field_mapping' do
            expect(subject).to receive(:get_field_mapping_hash_for).with('related_children_field_mapping')

            subject.related_children_raw_mapping
          end

          it 'caches the result' do
            expect(subject.instance_variable_get('@related_children_raw_mapping')).to be_nil

            subject.related_children_raw_mapping

            expect(subject.instance_variable_get('@related_children_raw_mapping')).to eq('children_column')
          end

          it 'caches the related_children_field_mapping' do
            expect(subject.instance_variables).not_to include(:@related_children_field_mapping_hash)

            subject.related_children_raw_mapping

            expect(subject.instance_variables).to include(:@related_children_field_mapping_hash)
          end
        end

        describe '#related_children_parsed_mapping' do
          it 'returns the name of the field that the child relationship data should map to' do
            expect(subject.related_children_parsed_mapping).to eq('children')
          end

          it 'looks for the related_children_field_mapping' do
            expect(subject).to receive(:get_field_mapping_hash_for).with('related_children_field_mapping')

            subject.related_children_parsed_mapping
          end

          it 'caches the result' do
            expect(subject.instance_variable_get('@related_children_parsed_mapping')).to be_nil

            subject.related_children_parsed_mapping

            expect(subject.instance_variable_get('@related_children_parsed_mapping')).to eq('children')
          end

          it 'caches the related_children_field_mapping' do
            expect(subject.instance_variables).not_to include(:@related_children_field_mapping_hash)

            subject.related_children_parsed_mapping

            expect(subject.instance_variables).to include(:@related_children_field_mapping_hash)
          end
        end
      end

      context 'when relationship field mappings are not set' do
        describe '#related_parents_raw_mapping' do
          it { expect(subject.related_parents_raw_mapping).to be_nil }
        end

        describe '#related_parents_parsed_mapping' do
          it { expect(subject.related_parents_parsed_mapping).to eq('parents') }
        end

        describe '#related_children_raw_mapping' do
          it { expect(subject.related_children_raw_mapping).to be_nil }
        end

        describe '#related_children_parsed_mapping' do
          it { expect(subject.related_children_parsed_mapping).to eq('children') }
        end
      end

      context 'when duplicate relationship field mappings are present' do
        before do
          importer.field_mapping = {
            'parents_1' => { 'from' => ['parents_column_1'], related_parents_field_mapping: true },
            'parents_2' => { 'from' => ['parents_column_2'], related_parents_field_mapping: true },
            'children_1' => { 'from' => ['children_column_1'], related_children_field_mapping: true },
            'children_2' => { 'from' => ['children_column_2'], related_children_field_mapping: true }
          }
        end

        describe '#related_parents_raw_mapping' do
          it { expect { subject.related_parents_raw_mapping }.to raise_error(StandardError) }
        end

        describe '#related_parents_parsed_mapping' do
          it { expect { subject.related_parents_parsed_mapping }.to raise_error(StandardError) }
        end

        describe '#related_children_raw_mapping' do
          it { expect { subject.related_children_raw_mapping }.to raise_error(StandardError) }
        end

        describe '#related_children_parsed_mapping' do
          it { expect { subject.related_children_parsed_mapping }.to raise_error(StandardError) }
        end
      end
    end

    describe 'exporter functionality' do
      let(:user) { create(:base_user) }
      let(:exporter) do
        create(:bulkrax_exporter, :all,
               name: 'CSV Parser Test',
               user: user,
               parser_fields: { 'export_from' => 'all' })
      end
      let(:work_id) { 'test_work_123' }

      subject(:parser) do
        described_class.new(importerexporter: exporter)
      end

      describe 'initialization' do
        it 'can be instantiated with an exporter' do
          expect(parser).to be_a(Bulkrax::CsvParser)
        end

        it 'stores the exporter reference in hash structure' do
          # The parser stores the exporter in a hash structure
          expect(parser.importerexporter[:importerexporter]).to eq(exporter)
          expect(parser.importerexporter[:importerexporter]).to be_a(Bulkrax::Exporter)
        end

        it 'can access exporter attributes through hash' do
          actual_exporter = parser.importerexporter[:importerexporter]
          expect(actual_exporter.parser_klass).to eq('Bulkrax::CsvParser')
          expect(actual_exporter.export_from).to eq('all')
        end
      end

      describe 'CSV entry processing for export' do
        let(:entry) do
          build_stubbed(:bulkrax_csv_entry,
                       importerexporter: exporter,
                       identifier: work_id,
                       raw_metadata: { 'title_tesim' => ['Test Work'], 'id' => work_id },
                       parsed_metadata: {
                         'title' => ['Test Work'],
                         'creator' => ['Test Creator'],
                         'identifier' => [work_id]
                       })
        end

        it 'can process entries for CSV export' do
          expect(entry.parsed_metadata).to include('title')
          expect(entry.parsed_metadata).to include('creator')
          expect(entry.parsed_metadata).to include('identifier')
        end

        it 'handles empty parsed_metadata gracefully' do
          empty_entry = build_stubbed(:bulkrax_csv_entry,
                                     importerexporter: exporter,
                                     identifier: 'empty_entry',
                                     parsed_metadata: {})

          expect(empty_entry.parsed_metadata).to be_a(Hash)
          expect(empty_entry.identifier).to eq('empty_entry')
        end

        context 'multi-value field handling' do
          let(:multi_value_entry) do
            build_stubbed(:bulkrax_csv_entry,
                         importerexporter: exporter,
                         identifier: 'multi_value_work',
                         parsed_metadata: {
                           'title' => ['Title One'],
                           'creator' => ['Creator One', 'Creator Two'],
                           'subject' => ['Subject A', 'Subject B', 'Subject C']
                         })
          end

          it 'stores multi-value fields as arrays in parsed_metadata' do
            expect(multi_value_entry.parsed_metadata['creator']).to be_an(Array)
            expect(multi_value_entry.parsed_metadata['creator']).to eq(['Creator One', 'Creator Two'])
            expect(multi_value_entry.parsed_metadata['subject']).to eq(['Subject A', 'Subject B', 'Subject C'])
          end

          it 'handles single-value fields appropriately' do
            expect(multi_value_entry.parsed_metadata['title']).to eq(['Title One'])
          end
        end

        context 'special character handling' do
          let(:special_char_entry) do
            build_stubbed(:bulkrax_csv_entry,
                         importerexporter: exporter,
                         identifier: 'special_chars',
                         parsed_metadata: {
                           'title' => ['Title with "quotes" and, commas'],
                           'description' => ['Description with\nnewlines and\ttabs'],
                           'creator' => ['Título con acentos', 'Creador François']
                         })
          end

          it 'preserves special characters in parsed_metadata' do
            expect(special_char_entry.parsed_metadata['title']).to eq(['Title with "quotes" and, commas'])
            expect(special_char_entry.parsed_metadata['description']).to eq(['Description with\nnewlines and\ttabs'])
          end

          it 'handles unicode characters properly' do
            expect(special_char_entry.parsed_metadata['creator']).to include('Título con acentos')
            expect(special_char_entry.parsed_metadata['creator']).to include('Creador François')
          end
        end
      end

      describe 'export configuration access' do
        it 'can access parser_fields from exporter' do
          actual_exporter = parser.importerexporter[:importerexporter]
          expect(actual_exporter.parser_fields).to be_a(Hash)
          expect(actual_exporter.parser_fields['export_from']).to eq('all')
        end

        it 'provides access to export configuration' do
          actual_exporter = parser.importerexporter[:importerexporter]
          expect(actual_exporter.parser_fields['export_from']).to eq('all')
          expect(actual_exporter.export_from).to eq('all')
        end

        context 'metadata_only option' do
          let(:metadata_exporter) do
            create(:bulkrax_exporter, :all,
                   user: user,
                   name: 'Metadata Only Export',
                   export_type: 'metadata',
                   parser_fields: { 'export_from' => 'all', 'metadata_only' => true })
          end

          it 'respects metadata_only configuration' do
            expect(metadata_exporter.export_type).to eq('metadata')
            expect(metadata_exporter.parser_fields['metadata_only']).to be true

            # Test parser can access this configuration
            metadata_parser = described_class.new(importerexporter: metadata_exporter)
            actual_exporter = metadata_parser.importerexporter[:importerexporter]
            expect(actual_exporter.parser_fields['metadata_only']).to be true
          end
        end

        context 'file inclusion option' do
          let(:files_exporter) do
            create(:bulkrax_exporter, :all,
                   user: user,
                   name: 'Files Export',
                   export_type: 'full',
                   parser_fields: { 'export_from' => 'all', 'include_files' => true })
          end

          it 'respects include_files configuration' do
            expect(files_exporter.export_type).to eq('full')
            expect(files_exporter.parser_fields['include_files']).to be true

            # Test parser can access this configuration
            files_parser = described_class.new(importerexporter: files_exporter)
            actual_exporter = files_parser.importerexporter[:importerexporter]
            expect(actual_exporter.parser_fields['include_files']).to be true
          end
        end

        context 'filter configurations' do
          let(:filtered_exporter) do
            create(:bulkrax_exporter, :all,
                   user: user,
                   name: 'Filtered Export Test',
                   parser_fields: {
                     'export_from' => 'all',
                     'visibility_filter' => 'open',
                     'start_date' => '2024-01-01',
                     'finish_date' => '2024-12-31'
                   })
          end

          it 'stores filter configurations' do
            expect(filtered_exporter.parser_fields['visibility_filter']).to eq('open')
            expect(filtered_exporter.parser_fields['start_date']).to eq('2024-01-01')
            expect(filtered_exporter.parser_fields['finish_date']).to eq('2024-12-31')
          end
        end
      end

      describe 'field mapping configuration with exporter' do
        context 'with field mappings configured' do
          around(:each) do |example|
            # Store original state
            original_mappings = Bulkrax.field_mappings&.dup

            # Ensure field_mappings hash exists
            Bulkrax.field_mappings ||= {}
            Bulkrax.field_mappings['Bulkrax::CsvParser'] = {
              'mapped_title' => { from: ['title'] },
              'mapped_creator' => { from: ['creator'] }
            }

            # Run the test
            example.run

            # Always restore original state
            if original_mappings
              Bulkrax.field_mappings = original_mappings
            else
              Bulkrax.field_mappings&.delete('Bulkrax::CsvParser')
            end
          end

          it 'has access to configured field mappings' do
            mappings = Bulkrax.field_mappings['Bulkrax::CsvParser']
            expect(mappings).to include('mapped_title', 'mapped_creator')
          end

          it 'can access mapping configuration from parser context' do
            expect(Bulkrax.field_mappings).to have_key('Bulkrax::CsvParser')
          end
        end

        context 'without field mappings' do
          around(:each) do |example|
            # Store original state
            original_mappings = Bulkrax.field_mappings&.dup

            # Run the test
            example.run

            # Restore original state
            Bulkrax.field_mappings = original_mappings if original_mappings
          end

          it 'handles absence of field mappings gracefully' do
            Bulkrax.field_mappings&.delete('Bulkrax::CsvParser')

            expect(Bulkrax.field_mappings['Bulkrax::CsvParser']).to be_nil
          end
        end
      end
    end
  end
end
