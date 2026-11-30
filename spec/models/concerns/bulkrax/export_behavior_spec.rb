# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  RSpec.describe ExportBehavior do
    subject(:entry) { CsvEntry.new(importerexporter: exporter) }
    let(:exporter) { FactoryBot.create(:bulkrax_exporter, export_type: 'full') }
    let(:file_set) { double('file set', id: 'fs1') }
    let(:original_file) { double('original file', mime_type: 'image/jpeg') }
    let(:original_name) { 'k1-sun2.jpg' }

    before do
      allow(Bulkrax.object_factory).to receive(:original_file).with(fileset: file_set).and_return(original_file)
      allow(Bulkrax.object_factory).to receive(:filename_for).with(fileset: file_set).and_return(original_name)
    end

    describe '#filename' do
      it "is the file's own name in a folder named for its file set, keeping its extension" do
        expect(entry.filename(file_set)).to eq('fs1/k1-sun2.jpg')
      end

      context 'when the name has no extension' do
        let(:original_name) { 'k1-sun2' }

        it "takes the extension from the file's type" do
          expect(entry.filename(file_set)).to eq('fs1/k1-sun2.jpeg')
        end
      end

      context 'when the file has no stored name' do
        let(:original_name) { nil }

        it "is named for its file set, with the extension from the file's type" do
          expect(entry.filename(file_set)).to eq('fs1/fs1.jpeg')
        end
      end

      context 'when the stored name is a reference to a folder, and the type gives no extension' do
        let(:original_name) { '..' }
        let(:original_file) { double('original file', mime_type: 'application/octet-stream') }

        it 'is named for its file set, so it stays in its folder' do
          expect(entry.filename(file_set)).to eq('fs1/fs1')
        end
      end

      context 'when the name starts with a dot' do
        let(:original_name) { '.gitignore' }
        let(:original_file) { double('original file', mime_type: 'text/plain') }

        it 'keeps the name as it is' do
          expect(entry.filename(file_set)).to eq('fs1/.gitignore')
        end
      end

      context 'when the stored name holds a path' do
        let(:original_name) { '../../k1-sun2.jpg' }

        it 'keeps only the name, so the file stays in its folder' do
          expect(entry.filename(file_set)).to eq('fs1/k1-sun2.jpg')
        end
      end

      context 'when the name is longer than a file system allows' do
        let(:original_name) { "#{'a' * 300}.jpg" }

        it 'shortens the name and keeps its extension' do
          name = File.basename(entry.filename(file_set))
          expect(name.length).to eq(220)
          expect(name).to end_with('.jpg')
        end
      end

      context 'when a name that long is in a script of several bytes a character' do
        let(:original_name) { "#{'a' * 180}#{"\u{1F600}" * 20}.jpg" }

        it 'shortens the name by bytes, without splitting a character' do
          name = File.basename(entry.filename(file_set))
          expect(name.bytesize).to be <= 220
          expect(name).to be_valid_encoding.and end_with('.jpg')
        end
      end

      context 'when a short name has a long extension' do
        let(:original_name) { 'project.sublime-workspace' }

        it 'keeps the name as it is' do
          expect(entry.filename(file_set)).to eq('fs1/project.sublime-workspace')
        end
      end

      context 'when a name that long has a dot near its start' do
        let(:original_name) { "Dr. #{'a' * 300}" }

        it "shortens the whole name, taking the extension from the file's type" do
          name = File.basename(entry.filename(file_set))
          expect(name.length).to eq(220)
          expect(name).to start_with('Dr. ').and end_with('.jpeg')
        end
      end

      context 'when the export holds only metadata' do
        before { exporter.export_type = 'metadata' }

        it "is the file's own name, since no files are written" do
          expect(entry.filename(file_set)).to eq('k1-sun2.jpg')
        end
      end

      context 'when the file set has no file' do
        let(:original_file) { nil }

        it 'is blank' do
          expect(entry.filename(file_set)).to eq('')
        end
      end
    end
  end
end
