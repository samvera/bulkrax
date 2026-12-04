# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Bulkrax::ZipPlacementPlanner do
  # A lightweight stand-in for a Zip::Entry; the planner only reads
  # `name`, so anything with a `name` attribute suffices.
  let(:entry_class) { Struct.new(:name) }

  def entry(name)
    entry_class.new(name)
  end

  describe '.plan with mode: :primary_csv' do
    context 'flat zip {metadata.csv, foo.jpg}' do
      let(:entries) { [entry('metadata.csv'), entry('foo.jpg')] }

      it 'primary extracts to root; other entries land under files/' do
        plan = described_class.plan(entries, mode: :primary_csv)
        expect(plan.primary_csv_entry.name).to eq('metadata.csv')
        expect(plan.placements.values).to contain_exactly('metadata.csv', 'files/foo.jpg')
      end

      it 'available_paths lists only non-CSV destinations under files/' do
        plan = described_class.plan(entries, mode: :primary_csv)
        expect(plan.available_paths).to contain_exactly('foo.jpg')
      end
    end

    context 'zip with a single wrapper directory {wrapper/metadata.csv, wrapper/files/foo.jpg}' do
      let(:entries) { [entry('wrapper/metadata.csv'), entry('wrapper/files/foo.jpg')] }

      it 'strips both the wrapper and the internal `files/` prefix' do
        plan = described_class.plan(entries, mode: :primary_csv)
        expect(plan.placements.values).to contain_exactly('metadata.csv', 'files/foo.jpg')
        expect(plan.available_paths).to contain_exactly('foo.jpg')
      end
    end

    context 'zip with CSV at root + nested file {metadata.csv, files/subdir/foo.jpg}' do
      let(:entries) { [entry('metadata.csv'), entry('files/subdir/foo.jpg')] }

      it 'preserves the nested path under files/' do
        plan = described_class.plan(entries, mode: :primary_csv)
        expect(plan.available_paths).to contain_exactly('subdir/foo.jpg')
      end
    end

    context 'when no CSV is present' do
      it 'raises Bulkrax::UnzipError' do
        expect { described_class.plan([entry('foo.jpg')], mode: :primary_csv) }
          .to raise_error(Bulkrax::UnzipError, /no_csv|No CSV/i)
      end
    end

    context 'when multiple CSVs share the shallowest level' do
      it 'raises Bulkrax::UnzipError' do
        entries = [entry('data1.csv'), entry('data2.csv')]
        expect { described_class.plan(entries, mode: :primary_csv) }
          .to raise_error(Bulkrax::UnzipError, /multiple_csv|Multiple CSV/i)
      end
    end
  end

  describe '.plan with mode: :attachments_only' do
    context 'flat zip {foo.jpg, bar.pdf}' do
      let(:entries) { [entry('foo.jpg'), entry('bar.pdf')] }

      it 'places every entry under files/ with no primary CSV' do
        plan = described_class.plan(entries, mode: :attachments_only)
        expect(plan.primary_csv_entry).to be_nil
        expect(plan.placements.values).to contain_exactly('files/foo.jpg', 'files/bar.pdf')
        expect(plan.available_paths).to contain_exactly('foo.jpg', 'bar.pdf')
      end
    end

    context 'zip with a single top-level wrapper {wrapper/foo.jpg, wrapper/bar.pdf}' do
      let(:entries) { [entry('wrapper/foo.jpg'), entry('wrapper/bar.pdf')] }

      it 'strips the wrapper so files land at files/foo.jpg, files/bar.pdf' do
        plan = described_class.plan(entries, mode: :attachments_only)
        expect(plan.available_paths).to contain_exactly('foo.jpg', 'bar.pdf')
      end
    end

    context "zip holding one file set's folder {fs1/a.jpg}" do
      let(:entries) { [entry('fs1/a.jpg')] }

      it 'keeps the folder when the CSV names a path in it' do
        plan = described_class.plan(entries, mode: :attachments_only, file_references: ['fs1/a.jpg'])
        expect(plan.available_paths).to contain_exactly('fs1/a.jpg')
      end

      it 'strips it when the CSV names only bare files' do
        plan = described_class.plan(entries, mode: :attachments_only, file_references: ['a.jpg'])
        expect(plan.available_paths).to contain_exactly('a.jpg')
      end
    end

    context 'zip whose single folder name has a space {my folder/a.jpg}' do
      it 'keeps the folder when the CSV names it with the space underscored' do
        plan = described_class.plan([entry('my folder/a.jpg')], mode: :attachments_only, file_references: ['my_folder/a.jpg'])
        expect(plan.available_paths).to contain_exactly('my folder/a.jpg')
      end
    end

    context 'zip whose single folder name is not ASCII, read as binary as rubyzip returns it {café/a.jpg}' do
      let(:entries) { [entry('café/a.jpg'.b)] }

      it 'keeps the folder when the CSV names a path in it' do
        plan = described_class.plan(entries, mode: :attachments_only, file_references: ['café/a.jpg'])
        expect(plan.available_paths).to contain_exactly('café/a.jpg'.b)
      end

      it 'strips it when the CSV names other files that are not ASCII' do
        plan = described_class.plan(entries, mode: :attachments_only, file_references: ['résumé.pdf'])
        expect(plan.available_paths).to contain_exactly('a.jpg')
      end
    end

    context "zip of an export's files folder {files/fs1/a.jpg}" do
      it 'strips files/ when the CSV names paths inside it' do
        plan = described_class.plan([entry('files/fs1/a.jpg')], mode: :attachments_only, file_references: ['fs1/a.jpg'])
        expect(plan.available_paths).to contain_exactly('fs1/a.jpg')
      end
    end

    context 'zip whose wrapper holds a folder of the same name {scans/scans/a.jpg}' do
      it 'strips the wrapper when the CSV names the inner folder' do
        plan = described_class.plan([entry('scans/scans/a.jpg')], mode: :attachments_only, file_references: ['scans/a.jpg'])
        expect(plan.available_paths).to contain_exactly('scans/a.jpg')
      end

      it 'strips it, as before, when as many references are found either way' do
        entries = [entry('scans/x.jpg'), entry('scans/scans/y.jpg')]
        plan = described_class.plan(entries, mode: :attachments_only, file_references: ['scans/x.jpg', 'scans/y.jpg'])
        expect(plan.available_paths).to contain_exactly('x.jpg', 'scans/y.jpg')
      end

      it 'keeps it when the CSV names the full path' do
        plan = described_class.plan([entry('scans/scans/a.jpg')], mode: :attachments_only, file_references: ['scans/scans/a.jpg'])
        expect(plan.available_paths).to contain_exactly('scans/scans/a.jpg')
      end
    end

    context 'zip with mixed top-level entries (no wrapper to strip)' do
      let(:entries) { [entry('foo.jpg'), entry('subdir/bar.pdf')] }

      it 'preserves all paths under files/' do
        plan = described_class.plan(entries, mode: :attachments_only)
        expect(plan.available_paths).to contain_exactly('foo.jpg', 'subdir/bar.pdf')
      end
    end
  end

  describe 'names that differ only by spaces versus underscores' do
    it 'raises naming both files' do
      expect { described_class.plan([entry('x y.jpg'), entry('x_y.jpg')], mode: :attachments_only) }
        .to raise_error(Bulkrax::UnzipError, /"x y\.jpg".*"x_y\.jpg"/)
    end

    it 'raises naming both folders' do
      entries = [entry('metadata.csv'), entry('files/my dir/a.jpg'), entry('files/my_dir/b.jpg')]
      expect { described_class.plan(entries, mode: :primary_csv) }
        .to raise_error(Bulkrax::UnzipError, /"my dir".*"my_dir"/)
    end

    it 'names non-ASCII entries read as binary in a translated message' do
      entries = [entry('café photo.jpg'.b), entry('café_photo.jpg'.b)]
      I18n.with_locale(:fr) do
        expect { described_class.plan(entries, mode: :attachments_only) }
          .to raise_error(Bulkrax::UnzipError, /"café photo\.jpg".*"café_photo\.jpg"/)
      end
    end

    it 'allows them inside a folder, where extraction keeps names as they are' do
      expect { described_class.plan([entry('scans/x y.jpg'), entry('scans/x_y.jpg'), entry('other.jpg')], mode: :attachments_only) }
        .not_to raise_error
    end

    it 'allows them in names starting with a dot, which extraction does not rename' do
      expect { described_class.plan([entry('.x y.jpg'), entry('.x_y.jpg')], mode: :attachments_only) }
        .not_to raise_error
    end
  end

  describe '.plan with an unknown mode' do
    it 'raises ArgumentError' do
      expect { described_class.plan([], mode: :garbage) }.to raise_error(ArgumentError, /Unknown mode/)
    end
  end

  describe 'entry names with `.` segments' do
    it 'lists the path extraction resolves them to' do
      plan = described_class.plan([entry('metadata.csv'), entry('files/subdir/./photo.jpg'), entry('./extra.jpg')], mode: :primary_csv)
      expect(plan.available_paths).to contain_exactly('subdir/photo.jpg', 'extra.jpg')
    end

    it 'lists the resolved path for a ZIP uploaded beside the CSV' do
      plan = described_class.plan([entry('photos/./a.jpg'), entry('b.jpg')], mode: :attachments_only)
      expect(plan.available_paths).to contain_exactly('photos/a.jpg', 'b.jpg')
    end
  end
end
