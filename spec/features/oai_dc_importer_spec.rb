# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  RSpec.describe 'Importing an oai feed' do
    let(:importer) { FactoryBot.build(:bulkrax_importer_oai) }

    it 'creates a work' do
      expect(importer).to receive(:import_objects)
      importer.import_works
    end

    context 'with a thumbnail URL that names a feed field' do
      let(:importer) do
        FactoryBot.create(:bulkrax_importer_oai,
                          parser_fields: {
                            'base_url' => 'http://oai.bulkrax.test/OAI-script',
                            'metadata_prefix' => 'oai_dc',
                            'thumbnail_url' => thumbnail_url
                          })
      end
      let(:thumbnail_url) { 'https://images.example.org/thumb/{field:dc:identifier}?label={field:dc:title}' }
      let(:entry) { importer.parser.entry_class.new(importerexporter: importer, identifier: 'oai:bulkrax.test:thumb-1') }
      # The fixture stands in for the GetRecord response, so no feed is contacted.
      let(:response) do
        OAI::GetRecordResponse.new(XML::Parser.string(File.read('./spec/fixtures/oai/oai_dc_record.xml')).parse)
      end

      before do
        client = instance_double(OAI::Client, get_record: response)
        allow(importer.parser).to receive(:client).and_return(client)
      end

      it 'renders the thumbnail from the record the importer fetched' do
        expect(entry.thumbnail_url)
          .to eq('https://images.example.org/thumb/ark%3A%2F12345%2Fabcde?label=A+Record+With+A+Thumbnail')
      end

      context 'when the saved setting still uses the removed template syntax' do
        let(:thumbnail_url) { 'https://images.example.org/?cover=<%= identifier.split(":").last %>' }

        it 'refuses to render it' do
          expect { entry.thumbnail_url }.to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate, /no longer/)
        end
      end
    end

    describe 'the thumbnail URL form help' do
      Dir['./config/locales/bulkrax.*.yml'].sort.each do |path|
        locale = File.basename(path, '.yml').delete_prefix('bulkrax.')

        it "parses and documents the migration in #{locale}" do
          help = YAML.safe_load(File.read(path)).fetch(locale).dig('bulkrax', 'importer', 'oai', 'hints', 'thumbnail_url_html')

          expect(help).to include('{field:NAME}', '{header:NAME}', '{header:identifier | split(":", -1)}')
          expect(help).to match(/\bhttp\b/) # the setting must be an http(s) URL in every translation
        end
      end
    end
  end
end
