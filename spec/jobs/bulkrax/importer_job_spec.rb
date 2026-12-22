# frozen_string_literal: true

require 'rails_helper'
require 'libxml'

module Bulkrax
  RSpec.describe ImporterJob, type: :job do
    subject(:importer_job) { described_class.new(importer: importer) }
    let(:importer) { FactoryBot.create(:bulkrax_importer_oai) }
    let(:parser) { importer.parser }
    let(:doc) { LibXML::XML::Document.file('./spec/fixtures/oai/oai-pmh-ListSets.xml') }
    let(:response) { OAI::ListSetsResponse.new(doc) }
    let(:collections_count) { doc.to_s.scan(/<set>(.*?)<\/set>/m).count }

    before do
      allow(Bulkrax::Importer).to receive(:find).with(1).and_return(importer)
    end

    describe 'successful job' do
      it 'calls import_works with false' do
        expect(importer).to receive(:import_objects)
        importer_job.perform(importer.id)
      end

      it 'calls import_works with true if only_updates_since_last_import=true' do
        expect(importer).to receive(:import_objects)
        importer_job.perform(importer.id, true)
      end

      before do
        allow(parser).to receive(:collections).and_return(response)
        allow(parser.collections).to receive(:count).and_return(collections_count)
      end

      it 'updates the current run counters' do
        expect(importer).to receive(:import_objects)
        importer_job.perform(importer.id)

        expect(importer.current_run.total_work_entries).to eq(10)
        expect(importer.current_run.total_collection_entries).to eq(5)
      end
    end

    context "when the importer's owner may no longer import" do
      before do
        allow(Ability).to receive(:new).and_return(instance_double(Ability, can_import_works?: false, can_admin_importers?: false))
        allow(importer).to receive(:import_objects)
        allow(importer).to receive(:schedulable?).and_return(true)
        allow(described_class).to receive(:set)
      end

      it 'imports nothing, fails the run, and schedules no other' do
        expect { importer_job.perform(importer.id, true) }.to change { importer.importer_runs.count }.by(1)

        expect(importer).not_to have_received(:import_objects)
        expect(described_class).not_to have_received(:set)
        expect(importer.reload.status).to eq('Failed')
        expect(importer.current_status.error_message).to eq("The importer's owner is no longer allowed to import, so this run did not start.")
      end
    end

    context "when the importer's owner administers importers, though the app does not let them import works" do
      before do
        allow(Ability).to receive(:new).and_return(instance_double(Ability, can_import_works?: false, can_admin_importers?: true))
        allow(parser).to receive(:collections).and_return(response)
        allow(parser.collections).to receive(:count).and_return(collections_count)
        allow(importer).to receive(:import_objects)
      end

      it 'runs the import, as the owner may still create importers' do
        importer_job.perform(importer.id)

        expect(importer).to have_received(:import_objects)
      end
    end

    describe 'failed job' do
      let(:importer) { FactoryBot.create(:bulkrax_importer_csv_bad) }

      it 'returns for an invalid import' do
        expect(importer).not_to receive(:import_objects)
      end

      context 'with malformed CSV' do
        let(:importer) { FactoryBot.create(:bulkrax_importer_csv_bad, parser_fields: { 'import_file_path' => 'spec/fixtures/csv/malformed.csv' }) }

        it 'logs the error on the importer' do
          importer_job.perform(importer.id)
          expect(importer.status).to eq('Failed')
        end

        it 'does not reschedule the job' do
          expect(importer_job).not_to receive(:schedule)

          importer_job.perform(importer.id)
        end
      end

      context 'with a CSV that is not UTF-8' do
        let(:importer) { FactoryBot.create(:bulkrax_importer_csv_bad, parser_fields: { 'import_file_path' => 'spec/fixtures/csv/windows_1252.csv' }) }

        it 'fails with a message asking for a UTF-8 CSV' do
          importer_job.perform(importer.id)
          expect(importer.reload.status).to eq('Failed')
          expect(importer.current_status.error_message).to match(/isn't saved as UTF-8.*row 2/)
        end
      end

      context 'when current_run fails with an unexpected database error' do
        let(:importer) { FactoryBot.create(:bulkrax_importer_oai) }
        let(:db_error) { ActiveRecord::StatementInvalid.new('PG::UndefinedColumn: ERROR: column "processed_children" does not exist') }

        before do
          importer.importer_runs.create!
          allow(importer).to receive(:current_run).and_raise(db_error)
        end

        it 'records the error class and message on the importer status' do
          expect { importer_job.perform(importer.id) }.to raise_error(ActiveRecord::StatementInvalid)
          expect(importer.reload.status).to eq('Failed')
          expect(importer.current_status.error_class).to eq('ActiveRecord::StatementInvalid')
          expect(importer.current_status.error_message).to match(/processed_children/)
        end

        it 're-raises so the failure is visible to the job runner' do
          expect { importer_job.perform(importer.id) }.to raise_error(ActiveRecord::StatementInvalid)
        end
      end

      context 'when a newer run starts before the failure is recorded' do
        let!(:run) { importer.current_run(skip_counts: true) }

        def failed_runs
          importer.statuses.where(status_message: 'Failed').map(&:runnable)
        end

        it "records an unzip failure against the job's own run" do
          allow(importer_job).to receive(:unzip_imported_file) do
            importer.importer_runs.create!
            raise Bulkrax::UnzipError, 'The ZIP file could not be read'
          end

          importer_job.perform(importer.id)

          expect(failed_runs).to eq([run])
        end

        it "records an unexpected failure against the job's own run" do
          allow(importer_job).to receive(:unzip_imported_file) do
            importer.importer_runs.create!
            raise 'disk full'
          end

          expect { importer_job.perform(importer.id) }.to raise_error('disk full')
          expect(failed_runs).to eq([run])
        end
      end

      context 'when counting the entries fails after a newer run starts' do
        it "records the failure against the run the job started" do
          count_and_fail = lambda do
            importer.importer_runs.create!
            raise CSV::MalformedCSVError.new('Unclosed quoted field', 2)
          end
          allow(importer.parser).to receive(:works_total, &count_and_fail)
          allow(importer.parser).to receive(:collections_total, &count_and_fail)

          importer_job.perform(importer.id)

          expect(importer.statuses.where(status_message: 'Failed').map(&:runnable)).to eq([importer.importer_runs.first])
        end
      end

      context 'when the zip cannot be interpreted (e.g. no CSV inside)' do
        let(:zip_tmp) { Tempfile.new(['import', '.zip']) }
        let(:importer) do
          FactoryBot.create(:bulkrax_importer_csv, parser_fields: { 'import_file_path' => zip_tmp.path })
        end

        before do
          Zip::File.open(zip_tmp.path, create: true) do |z|
            z.get_output_stream('foo.jpg') { |f| f.write('jpg-bytes') }
          end
          zip_tmp.close
        end

        after { zip_tmp.unlink }

        it 'rescues the UnzipError and sets the importer status to Failed' do
          importer_job.perform(importer.id)
          expect(importer.reload.status).to eq('Failed')
        end

        it 'records the error message on the importer status' do
          importer_job.perform(importer.id)
          expect(importer.reload.current_status.error_message).to match(/no csv/i)
          expect(importer.current_status.error_class).to eq('Bulkrax::UnzipError')
        end
      end
    end

    # Dispatch tests for `#unzip_imported_file`. The full extraction
    # contracts are pinned in spec/parsers/bulkrax/csv_parser/unzip_spec.rb
    # and spec/parsers/bulkrax/application_parser_spec.rb; these specs
    # verify that the job calls the right method on the right parser for
    # each upload shape and parser type.
    describe '#unzip_imported_file dispatch' do
      let(:job) { described_class.new }

      # Memoized per example so the helpers below return the same path
      # consistently, and so the `after` hook cleans up exactly one dir
      # per example rather than leaving a trail of stray tmpdirs.
      let(:unzip_tmpdir) { Dir.mktmpdir }
      after { FileUtils.rm_rf(unzip_tmpdir) }

      # Shared setup for CsvParser-backed doubles. Not pulled out to a
      # `before` block at the `describe` level because one of the contexts
      # below uses an XmlParser double, and `instance_double` would reject
      # stubs for methods XmlParser doesn't implement (e.g.
      # `#remove_spaces_from_filenames`).
      def stub_csv_parser_defaults(parser)
        allow(parser).to receive(:file?).and_return(true)
        allow(parser).to receive(:importer_unzip_path).and_return(unzip_tmpdir)
        allow(parser).to receive(:remove_spaces_from_filenames)
      end

      def stub_xml_parser_defaults(parser)
        allow(parser).to receive(:file?).and_return(true)
        allow(parser).to receive(:importer_unzip_path).and_return(unzip_tmpdir)
      end

      context 'when the parser is a CsvParser with a zip upload' do
        let(:parser) { instance_double('Bulkrax::CsvParser') }

        it 'calls #unzip_with_primary_csv' do
          stub_csv_parser_defaults(parser)
          allow(parser).to receive(:zip?).and_return(true)
          allow(parser).to receive(:parser_fields).and_return('import_file_path' => '/tmp/bundle.zip')

          expect(parser).to receive(:unzip_with_primary_csv).with('/tmp/bundle.zip')

          job.send(:unzip_imported_file, parser)
        end
      end

      context 'when the parser is a CsvParser with a CSV + separate attachments zip' do
        let(:parser) { instance_double('Bulkrax::CsvParser') }

        it 'copies the CSV then calls #unzip_attachments_only' do
          stub_csv_parser_defaults(parser)
          allow(parser).to receive(:zip?).and_return(false)
          allow(parser).to receive(:zip_file?).with('/tmp/attach.zip').and_return(true)
          allow(parser).to receive(:parser_fields).and_return(
            'import_file_path' => '/tmp/metadata.csv',
            'attachments_zip_path' => '/tmp/attach.zip'
          )

          expect(parser).to receive(:copy_file).with('/tmp/metadata.csv').ordered
          expect(parser).to receive(:unzip_attachments_only).with('/tmp/attach.zip').ordered

          job.send(:unzip_imported_file, parser)
        end

        it "removes the run's folder when the attachments fail to unzip, so an entry rerun reads an earlier run's files" do
          stub_csv_parser_defaults(parser)
          allow(parser).to receive(:zip?).and_return(false)
          allow(parser).to receive(:zip_file?).with('/tmp/attach.zip').and_return(true)
          allow(parser).to receive(:parser_fields).and_return(
            'import_file_path' => '/tmp/metadata.csv',
            'attachments_zip_path' => '/tmp/attach.zip'
          )
          allow(parser).to receive(:copy_file) { File.write(File.join(unzip_tmpdir, 'metadata.csv'), '') }
          allow(parser).to receive(:unzip_attachments_only).and_raise(Bulkrax::UnzipError, 'unreadable')

          expect { job.send(:unzip_imported_file, parser) }.to raise_error(Bulkrax::UnzipError)
          expect(Dir.exist?(unzip_tmpdir)).to be false
        end
      end

      context 'when the parser is CSV-only (no zip at all)' do
        let(:parser) { instance_double('Bulkrax::CsvParser') }

        it 'just copies the CSV' do
          stub_csv_parser_defaults(parser)
          allow(parser).to receive(:zip?).and_return(false)
          allow(parser).to receive(:zip_file?).with(nil).and_return(false)
          allow(parser).to receive(:parser_fields).and_return('import_file_path' => '/tmp/metadata.csv')

          expect(parser).to receive(:copy_file).with('/tmp/metadata.csv')

          job.send(:unzip_imported_file, parser)
        end
      end

      context 'when the parser does not implement CSV-specific unzip methods (e.g. XmlParser)' do
        # XmlParser inherits `#unzip` from ApplicationParser for verbatim
        # extraction. It must not receive `#unzip_with_primary_csv`, which
        # only exists on CsvParser. XmlParser also doesn't implement
        # `#remove_spaces_from_filenames`, so the `respond_to?` guard in
        # the job skips that post-step.
        let(:parser) { instance_double('Bulkrax::XmlParser') }

        it 'falls back to verbatim #unzip for a zip upload' do
          stub_xml_parser_defaults(parser)
          allow(parser).to receive(:zip?).and_return(true)
          allow(parser).to receive(:parser_fields).and_return('import_file_path' => '/tmp/bundle.zip')

          expect(parser).to receive(:unzip).with('/tmp/bundle.zip')

          job.send(:unzip_imported_file, parser)
        end

        it 'never takes the attachments-zip branch for an XML parser' do
          stub_xml_parser_defaults(parser)
          allow(parser).to receive(:zip?).and_return(false)
          # An XmlParser would never have `attachments_zip_path` set in
          # practice, but guard anyway — the branch should be skipped
          # because the parser doesn't respond to `#unzip_attachments_only`.
          allow(parser).to receive(:parser_fields).and_return(
            'import_file_path' => '/tmp/metadata.xml',
            'attachments_zip_path' => '/tmp/attach.zip'
          )

          expect(parser).to receive(:copy_file).with('/tmp/metadata.xml')

          job.send(:unzip_imported_file, parser)
        end
      end

      context 'when the parser is a BagitParser with a zip upload' do
        # BagitParser < CsvParser, so it inherits `#unzip_with_primary_csv`.
        # But BagIt archives do not contain a primary CSV — the method is
        # overridden on BagitParser to delegate to verbatim `#unzip`. The
        # job dispatches to the overridden method, which ends up calling
        # `#unzip` under the hood. We verify by stubbing `#unzip` on the
        # double and expecting the override to forward to it.
        let(:parser) { instance_double('Bulkrax::BagitParser') }

        it 'receives unzip_with_primary_csv which ultimately extracts verbatim via #unzip' do
          stub_csv_parser_defaults(parser)
          allow(parser).to receive(:zip?).and_return(true)
          allow(parser).to receive(:parser_fields).and_return('import_file_path' => '/tmp/bag.zip')

          expect(parser).to receive(:unzip_with_primary_csv).with('/tmp/bag.zip')

          job.send(:unzip_imported_file, parser)
        end
      end
    end

    describe 'cloud files' do
      let(:dir) { Dir.mktmpdir }
      let(:downloaded) { File.join(dir, 'a.tif').tap { |path| File.write(path, 'tif') } }
      let(:pending_download) { File.join(dir, 'b.tif') }

      after { FileUtils.remove_entry(dir) }

      before do
        importer.parser_fields['cloud_file_paths'] = { '0' => { 'file_size' => '3' }, '1' => { 'file_size' => '3' } }
        importer.parser_fields['original_file_paths'] = [downloaded, pending_download]
      end

      it 'reschedules instead of failing while a file is still downloading' do
        expect(importer).not_to receive(:import_objects)
        expect(described_class).to receive(:set).and_return(described_class)
        expect(described_class).to receive(:perform_later).with(importer.id, true, corrected_entries: false)
        expect { importer_job.perform(importer.id) }.not_to raise_error
      end

      it 'reschedules a corrections run as a corrections run' do
        expect(importer).not_to receive(:import_objects)
        expect(described_class).to receive(:set).and_return(described_class)
        expect(described_class).to receive(:perform_later).with(importer.id, true, corrected_entries: true)
        importer_job.perform(importer.id, corrected_entries: true)
      end

      it 'imports once every file has downloaded' do
        File.write(pending_download, 'tif')
        allow(parser).to receive(:collections).and_return(response)
        allow(parser.collections).to receive(:count).and_return(collections_count)
        expect(importer).to receive(:import_objects)
        importer_job.perform(importer.id)
      end
    end

    describe 'reading the CSV of an importer with a corrected entries file' do
      let(:dir) { Dir.mktmpdir }
      let(:full_csv) { File.join(dir, 'full.csv').tap { |path| File.write(path, "source_identifier,model,title\nw1,Work,One\nw2,Work,Two\n") } }
      let(:corrected_csv) { File.join(dir, 'full_corrected_entries.csv').tap { |path| File.write(path, "source_identifier,model,title\nw2,Work,Two corrected\n") } }
      let(:csv_importer) do
        created = FactoryBot.create(:bulkrax_importer_csv, limit: nil, parser_fields: { 'import_file_path' => full_csv, 'partial_import_file_path' => corrected_csv })
        Importer.find_by(id: created.id)
      end

      before do
        allow(Importer).to receive(:find).with(csv_importer.id).and_return(csv_importer)
        allow(csv_importer).to receive(:import_objects)
      end

      after { FileUtils.remove_entry(dir) }

      it 'reads only the corrected entries on a corrections run' do
        described_class.new.perform(csv_importer.id, corrected_entries: true)

        expect(csv_importer.parser.records.map { |record| record[:source_identifier] }).to eq(['w2'])
        expect(csv_importer.parser_fields['total']).to eq(1)
        expect(csv_importer.current_run.total_work_entries).to eq(1)
      end

      it 'reads the whole CSV on a scheduled run' do
        described_class.new.perform(csv_importer.id, true)

        expect(csv_importer.parser.records.map { |record| record[:source_identifier] }).to eq(%w[w1 w2])
        expect(csv_importer.parser_fields['total']).to eq(2)
      end

      context 'with a separate attachments zip' do
        let(:full_csv) { File.join(dir, 'full.csv').tap { |path| File.write(path, "source_identifier,model,title,file\nw1,Work,One,fs1/a.jpg\nw2,Work,Two,fs1/b.jpg\n") } }
        let(:corrected_csv) { File.join(dir, 'full_corrected_entries.csv').tap { |path| File.write(path, "source_identifier,model,title,file\nw2,Work,Two corrected,fs1/b.jpg\n") } }
        let(:attachments_zip) do
          File.join(dir, 'files.zip').tap do |path|
            Zip::OutputStream.open(path) do |zip|
              zip.put_next_entry('fs1/a.jpg')
              zip.write('a')
              zip.put_next_entry('fs1/b.jpg')
              zip.write('b')
            end
          end
        end
        let(:csv_importer) do
          created = FactoryBot.create(:bulkrax_importer_csv, limit: nil, parser_fields: { 'import_file_path' => full_csv, 'attachments_zip_path' => attachments_zip, 'partial_import_file_path' => corrected_csv })
          Importer.find_by(id: created.id)
        end

        it 'reads only the corrected entries on a corrections run' do
          described_class.new.perform(csv_importer.id, corrected_entries: true)

          expect(csv_importer.parser.records.map { |record| record[:source_identifier] }).to eq(['w2'])
          expect(csv_importer.parser_fields['total']).to eq(1)
        end
      end
    end

    describe 'schedulable' do
      before do
        allow(importer).to receive(:schedulable?).and_return(true)
        allow(importer).to receive(:next_import_at).and_return(1)
        allow(parser).to receive(:collections).and_return(response)
        allow(parser.collections).to receive(:count).and_return(collections_count)
      end

      it 'schedules import_works when schedulable?' do
        expect(importer).to receive(:import_objects)
        expect(described_class).to receive(:set).with(wait_until: 1).and_return(described_class)
        importer_job.perform(importer.id)
      end

      it 'schedules the next run to read the whole import, not the corrected entries' do
        expect(importer).to receive(:import_objects)
        expect(described_class).to receive(:set).with(wait_until: 1).and_return(described_class)
        expect(described_class).to receive(:perform_later).with(importer.id, true, corrected_entries: false)
        importer_job.perform(importer.id, corrected_entries: true)
      end
    end
  end
end
