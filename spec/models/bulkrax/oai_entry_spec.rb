# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  RSpec.describe OaiEntry, type: :model do
    let(:entry) { described_class.new(importerexporter: importer) }
    let(:importer) { FactoryBot.build(:bulkrax_importer_oai) }
    let(:collection) { FactoryBot.build(:collection) }

    describe 'collections created' do
      context 'All' do
        before do
          importer.parser_fields['set'] = 'all'
        end

        it 'expects 0 collections where sets are blank' do
          allow(entry).to receive(:sets).and_return(nil)
          expect(entry.collections_created?).to be_truthy
        end

        it 'expects collections for all sets' do
          allow(entry).to receive_message_chain(:sets, :exist?).and_return(true)
          allow(entry).to receive_message_chain(:sets, :size).and_return(5)
          expect(entry.collections_created?).to be_falsey
        end

        it 'expects collections for all sets' do
          entry.collection_ids = [1, 2, 3, 4, 5]
          allow(entry).to receive_message_chain(:sets, :exist?).and_return(true)
          allow(entry).to receive_message_chain(:sets, :size).and_return(5)
          expect(entry.collections_created?).to be_truthy
        end
      end

      context 'Single Set' do
        before do
          importer.parser_fields['set'] = 'some_set'
        end

        it 'expects only one collection - false if there are none' do
          expect(entry.collections_created?).to be_falsey
        end

        it 'expects only one collection - false if there are more' do
          entry.collection_ids = [1, 2]
          expect(entry.collections_created?).to be_falsey
        end

        it 'expects only one collection' do
          entry.collection_ids = [1]
          expect(entry.collections_created?).to be_truthy
        end
      end
    end

    describe "find_collection_ids" do
      before do
        importer.parser_fields['set'] = 'MyCollection'
        allow(entry).to receive_message_chain(:sets, :blank?).and_return(false)
      end

      it 'expects only one collection' do
        allow(Bulkrax.object_factory).to receive(:search_by_property).and_return(collection)
        entry.find_collection_ids
        expect(entry.collection_ids.length).to eq(1)
      end
      it 'fails if there is no collection' do
        allow(Bulkrax.object_factory).to receive(:search_by_property).and_return(nil)
        entry.find_collection_ids
        expect(entry.collection_ids.length).to eq(0)
      end
    end

    describe '#build_metadata' do
      before do
        # NOTE: Not up for messing with the thumbnail url
        importer.parser_fields['thumbnail_url'] = ''
        class ::Avacado < Work
          property :shape, predicate: ::RDF::Vocab::DC.format
        end
      end
      after do
        Object.send(:remove_const, :Avacado)
      end

      # rubocop:disable RSpec/VerifiedDoubles
      let(:nodes) do
        [double(children:
                # NOTE: The order of these matter.  I need to process "shape" first to
                # verify that we are properly setting the factory_class before delving into
                # the other metadata.
                [
                  double(name: "shape", content: "Lumpy and Kind of Brown"),
                  double(name: "model", content: "Avacado")
                ])]
      end
      # rubocop:enable RSpec/VerifiedDoubles

      it 'derives the factory class before proceeding with adding other metadata' do
        # In changing the memoization mechanism, I was encountering a case where the application was
        # attempting to call SOLR.  Something previous not required due to implementation details.
        # As we're not testing collection id related things, this "hack" seems acceptable.
        entry.instance_variable_set("@called_find_collection_ids", true)

        # TODO: Not a big fan of this method chain antics.  Ideally we'd pass in the object at
        # instantiation time.  However I'm cribbing past work and trying to get this fix out into
        # the wild.
        allow(entry).to receive_message_chain(:record, :header, :identifier).and_return("some_identifier")
        allow(entry).to receive_message_chain(:record, :header, :set_spec).and_return([])
        allow(entry).to receive_message_chain(:record, :metadata, :children).and_return(nodes)
        allow(entry).to receive_message_chain(:raw_metadata, :[]).and_return({ children: [], parents: [] })
        # Verifying that I have field mappings
        expect(entry.parser.model_field_mappings).to eq(["model"])
        entry.build_metadata
        expect(entry.factory_class).to eq(Avacado)
        expect(entry.parsed_metadata["shape"]).to eq(["Lumpy and Kind of Brown"])
      end
    end

    describe 'thumbnail_url substitution' do
      # Builds a "real" entry from a local fixture; no network access is involved.
      def entry_for(thumbnail_url:, fixture: 'oai_dc_record.xml', identifier: 'oai:bulkrax.test:thumb-1',
                    parser_class_name: 'Bulkrax::OaiDcParser', metadata_prefix: 'oai_dc')
        Bulkrax::EntrySpecHelper.entry_for(
          data: File.read("./spec/fixtures/oai/#{fixture}"),
          identifier: identifier,
          parser_class_name: parser_class_name,
          parser_fields: {
            'base_url' => 'http://oai.bulkrax.test/OAI-script',
            'metadata_prefix' => metadata_prefix,
            'thumbnail_url' => thumbnail_url
          }
        )
      end

      describe '#thumbnail_url' do
        context 'when the setting is blank' do
          it 'is nil for an empty string' do
            expect(entry_for(thumbnail_url: '').thumbnail_url).to be_nil
          end

          it 'is nil when unset' do
            expect(entry_for(thumbnail_url: nil).thumbnail_url).to be_nil
          end
        end

        context 'when the setting has no selectors' do
          it 'returns the literal URL unchanged' do
            url = 'https://images.example.org/static/thumb.png?size=L&flag'
            expect(entry_for(thumbnail_url: url).thumbnail_url).to eq(url)
          end

          it 'keeps an encoded literal URL byte for byte' do
            url = 'https://images.example.org:8443/caf%C3%A9/thumb.png?q=a%26b#top'
            expect(entry_for(thumbnail_url: url).thumbnail_url).to eq(url)
          end

          it 'rejects a non-http(s) literal URL rather than passing it along' do
            entry = entry_for(thumbnail_url: 'file:///srv/thumbs/default.png')
            expect { entry.thumbnail_url }
              .to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate, /scheme, host and port/)
          end

          ['ftp://images.example.org/thumb.png',
           'images.example.org/thumb.png',
           '/thumbs/default.png',
           'https://images.example.org:70000/thumb.png',
           'https://images.example.org:abc/thumb.png',
           'https://images.example.org/thumb .png'].each do |url|
            it "rejects the malformed literal URL #{url.inspect} with migration guidance" do
              entry = entry_for(thumbnail_url: url)
              expect { entry.thumbnail_url }
                .to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate, /\{field:/)
            end
          end
        end

        context 'with a named metadata field' do
          it 'substitutes and encodes a path segment' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/thumb/{field:dc:identifier}')
            expect(entry.thumbnail_url).to eq('https://images.example.org/thumb/ark%3A%2F12345%2Fabcde')
          end

          it 'substitutes and encodes a query value' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/thumb?cover={field:dc:identifier}&size=L')
            expect(entry.thumbnail_url).to eq('https://images.example.org/thumb?cover=ark%3A%2F12345%2Fabcde&size=L')
          end

          it 'keeps a literal port and multiple selectors' do
            entry = entry_for(thumbnail_url: 'https://images.example.org:8443/{field:dc:identifier}/full?label={field:dc:title}')
            expect(entry.thumbnail_url)
              .to eq('https://images.example.org:8443/ark%3A%2F12345%2Fabcde/full?label=A+Record+With+A+Thumbnail')
          end

          it 'uses the first nonblank value when the field repeats' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/?id={field:dc:identifier}')
            expect(entry.thumbnail_url).to eq('https://images.example.org/?id=ark%3A%2F12345%2Fabcde')
          end

          it 'encodes reserved URL characters so they cannot add delimiters' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{field:dc:subject}?q={field:dc:subject}')
            expect(entry.thumbnail_url)
              .to eq('https://images.example.org/maps%2Fcharts%20%26%20plans?q=maps%2Fcharts+%26+plans')
          end

          it 'does not rescan a field value that looks like a selector' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{field:dc:description}')
            expect(entry.thumbnail_url).to eq('https://images.example.org/%7Bfield%3Adc%3Atitle%7D')
          end

          it 'encodes a value that is only dots so it cannot move the path' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/thumb/{field:bulkrax:segment}/full.png')
            expect(entry.thumbnail_url).to eq('https://images.example.org/thumb/%2E%2E/full.png')
          end

          it 'reads a nested field that Bulkrax does not map' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{field:bulkrax:code}')
            expect(entry.thumbnail_url).to eq('https://images.example.org/LOC%207%2F9')
          end
        end

        context 'with a header selector' do
          it 'uses the OAI header identifier rather than a metadata identifier' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/?h={header:identifier}&m={field:dc:identifier}')
            expect(entry.thumbnail_url)
              .to eq('https://images.example.org/?h=oai%3Abulkrax.test%3Athumb-1&m=ark%3A%2F12345%2Fabcde')
          end

          it 'supports the other literal header fields' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/?d={header:datestamp}&s={header:setSpec}')
            expect(entry.thumbnail_url).to eq('https://images.example.org/?d=2026-01-02T03%3A04%3A05Z&s=bulkrax%3Abooks')
          end

          it 'rejects an unknown header field' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{header:nope}')
            expect { entry.thumbnail_url }.to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate, /header/)
          end
        end

        context 'with a qualified Dublin Core record' do
          def qdc_entry_for(thumbnail_url:)
            entry_for(thumbnail_url: thumbnail_url,
                      fixture: 'oai_qdc_record.xml',
                      identifier: 'oai:bulkrax.test:qdc-1',
                      parser_class_name: 'Bulkrax::OaiQualifiedDcParser',
                      metadata_prefix: 'oai_qdc')
          end

          it 'distinguishes qualified names that share a local name' do
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/?i={field:dc:identifier}').thumbnail_url)
              .to eq('https://images.example.org/?i=dc-identifier-1')
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/?i={field:dcterms:identifier}').thumbnail_url)
              .to eq('https://images.example.org/?i=dcterms-identifier-1')
          end

          it 'skips the thumbnail when a bare local name is ambiguous' do
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/?i={field:identifier}').thumbnail_url).to be_nil
          end

          it 'accepts a bare local name that is unambiguous' do
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/?t={field:thumbnail}').thumbnail_url)
              .to eq('https://images.example.org/?t=unqualified-thumb')
          end

          it 'reads a nested qualified field' do
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/?s={field:dcterms:title}').thumbnail_url)
              .to eq('https://images.example.org/?s=Series+One')
          end

          it 'treats aliases for the same namespace as one field' do
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/{field:language}').thumbnail_url)
              .to eq('https://images.example.org/English')
          end

          it 'skips fields with the same name in distinct default namespaces' do
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/{field:cover}').thumbnail_url).to be_nil
          end

          it 'skips a qualified name bound to distinct namespaces in the record' do
            expect(qdc_entry_for(thumbnail_url: 'https://images.example.org/{field:dc:format}').thumbnail_url).to be_nil
          end
        end

        context 'when the field cannot be resolved for a record' do
          it 'skips the thumbnail when the field is absent' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{field:dc:spatial}')
            expect(entry.thumbnail_url).to be_nil
          end

          it 'skips the thumbnail when the field is blank' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{field:dc:rights}')
            expect(entry.thumbnail_url).to be_nil
          end

          it 'skips only the records that are missing the field' do
            template = 'https://images.example.org/thumb/{field:dc:identifier}'
            first = entry_for(thumbnail_url: template)
            second = entry_for(thumbnail_url: template,
                               fixture: 'oai_dc_record_without_identifier.xml',
                               identifier: 'oai:bulkrax.test:thumb-2')
            third = entry_for(thumbnail_url: template)

            expect(first.thumbnail_url).to eq('https://images.example.org/thumb/ark%3A%2F12345%2Fabcde')
            expect(second.thumbnail_url).to be_nil
            expect(third.thumbnail_url).to eq('https://images.example.org/thumb/ark%3A%2F12345%2Fabcde')
          end
        end

        context 'with legacy template syntax' do
          ['http://images.example.org/?cover=<%= identifier %>',
           'http://images.example.org/?cover=<%= record.header.identifier %>',
           'http://images.example.org/?cover=%>'].each do |template|
            it "rejects #{template.inspect} with a migration hint" do
              entry = entry_for(thumbnail_url: template)
              expect { entry.thumbnail_url }
                .to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate, /\{field:/)
            end
          end
        end

        context 'with a malformed selector' do
          ['https://images.example.org/{field}',
           'https://images.example.org/{field:}',
           'https://images.example.org/{ field:dc:title }',
           'https://images.example.org/{fields:dc:title}',
           'https://images.example.org/{record:dc:title}',
           'https://images.example.org/{field:dc:title',
           'https://images.example.org/field:dc:title}',
           'https://images.example.org/{{field:dc:title}}'].each do |template|
            it "rejects #{template.inspect}" do
              entry = entry_for(thumbnail_url: template)
              expect { entry.thumbnail_url }.to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate)
            end
          end
        end

        context 'with a selector outside the path or query value' do
          ['https://{field:dc:identifier}.example.org/thumb',
           'https://images.example.org:{field:dc:identifier}/thumb',
           'https://user{field:dc:title}@images.example.org/thumb',
           '{field:dc:identifier}://images.example.org/thumb',
           'images.example.org/{field:dc:identifier}',
           '/thumbs/{field:dc:identifier}',
           '//images.example.org/{field:dc:identifier}',
           'ftp://images.example.org/{field:dc:identifier}',
           'https://images.example.org/thumb?{field:dc:title}=1',
           'https://images.example.org/thumb#frag-{field:dc:title}'].each do |template|
            it "rejects #{template.inspect}" do
              entry = entry_for(thumbnail_url: template)
              expect { entry.thumbnail_url }.to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate)
            end
          end
        end
      end

      describe 'templated URL authority' do
        %w[https://:8443 https://images.example.org:abc https://images.example.org:70000 https://images.example.org:].each do |origin|
          it "rejects an invalid authority: #{origin}" do
            entry = entry_for(thumbnail_url: "#{origin}/{field:dc:title}")
            expect { entry.thumbnail_url }.to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate, /scheme, host and port/)
          end
        end

        it 'preserves a bracketed IPv6 host and explicit port' do
          entry = entry_for(thumbnail_url: 'https://[2001:db8::1]:8443/{field:dc:title}')
          expect(entry.thumbnail_url).to eq('https://[2001:db8::1]:8443/A%20Record%20With%20A%20Thumbnail')
        end

        context 'at the boundary between the host and the rest of the URL' do
          ['https://images.example.org {field:dc:identifier}',
           "https://images.example.org\t{field:dc:identifier}",
           'https://images.example.org thumb/{field:dc:identifier}',
           'https://images.example.org:8443 ?id={field:dc:identifier}'].each do |template|
            it "rejects #{template.inspect} rather than inferring a path" do
              entry = entry_for(thumbnail_url: template)
              expect { entry.thumbnail_url }
                .to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate, /'\/', '\?' or '#'/)
            end
          end

          it 'accepts a path selector immediately after the host' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{field:dc:identifier}')
            expect(entry.thumbnail_url).to eq('https://images.example.org/ark%3A%2F12345%2Fabcde')
          end

          it 'accepts a query selector immediately after the host' do
            entry = entry_for(thumbnail_url: 'https://images.example.org?id={field:dc:identifier}')
            expect(entry.thumbnail_url).to eq('https://images.example.org?id=ark%3A%2F12345%2Fabcde')
          end

          it 'accepts quoted whitespace and delimiters in a transform argument' do
            entry = entry_for(thumbnail_url: 'https://images.example.org/{field:dc:title | replace(" ", "-") | downcase}')
            expect(entry.thumbnail_url).to eq('https://images.example.org/a-record-with-a-thumbnail')
          end
        end
      end

      describe '#add_thumbnail_url' do
        before do
          allow(Bulkrax.object_factory).to receive(:search_by_property).and_return(nil)
          # Keeps the remote file name lookup (a HEAD request) out of these examples.
          allow(Bulkrax::Importer).to receive(:safe_uri_filename).and_return('thumb.png')
        end

        it 'adds the resolved URL as a remote file' do
          entry = entry_for(thumbnail_url: 'https://images.example.org/thumb/{field:dc:identifier}')
          entry.build_metadata

          remote_files = entry.parsed_metadata['remote_files']
          expect(remote_files.length).to eq(1)
          expect(remote_files.first.symbolize_keys[:url]).to eq('https://images.example.org/thumb/ark%3A%2F12345%2Fabcde')
        end

        it 'omits thumbnail metadata when the setting is blank' do
          entry = entry_for(thumbnail_url: '')
          entry.build_metadata

          expect(entry.parsed_metadata['remote_files']).to be_blank
          expect(entry.parsed_metadata).not_to have_key('thumbnail_url')
        end

        it 'omits thumbnail metadata when the field is missing for the record' do
          entry = entry_for(thumbnail_url: 'https://images.example.org/thumb/{field:dc:spatial}')
          entry.build_metadata

          expect(entry.parsed_metadata['remote_files']).to be_blank
          expect(entry.parsed_metadata).not_to have_key('thumbnail_url')
        end

        it 'produces no metadata and no attachment when the setting is invalid' do
          entry = entry_for(thumbnail_url: 'https://images.example.org/?cover=<%= identifier %>')

          expect { entry.build_metadata }.to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate)
          expect(entry.parsed_metadata['remote_files']).to be_blank
          expect(entry.parsed_metadata).not_to have_key('thumbnail_url')
        end

        ['file:///srv/thumbs/default.png',
         'https://images.example.org {field:dc:identifier}'].each do |setting|
          it "never hands #{setting.inspect} to attachment handling" do
            entry = entry_for(thumbnail_url: setting)

            expect { entry.build_metadata }.to raise_error(Bulkrax::OaiThumbnailUrl::InvalidTemplate)
            expect(Bulkrax::Importer).not_to have_received(:safe_uri_filename)
            expect(entry.parsed_metadata['remote_files']).to be_blank
            expect(entry.parsed_metadata).not_to have_key('thumbnail_url')
          end
        end

        it 'skips only the thumbnail when the record cannot supply the value' do
          entry = entry_for(thumbnail_url: 'https://images.example.org/thumb/{field:dc:spatial}')
          entry.build_metadata

          expect(Bulkrax::Importer).not_to have_received(:safe_uri_filename)
          expect(entry.parsed_metadata['remote_files']).to be_blank
          expect(entry.parsed_metadata[entry.work_identifier]).to eq(['oai:bulkrax.test:thumb-1'])
        end

        it 'fails the entry rather than the rest of the import when the setting is invalid' do
          entry = entry_for(thumbnail_url: 'https://images.example.org/?cover=<%= identifier %>')
          entry.save! # a status can only be recorded for a persisted entry

          expect { entry.build_for_importer }.not_to raise_error
          expect(entry.status).to eq('Failed')
          expect(entry.parsed_metadata['remote_files']).to be_blank
        end
      end
    end

    context 'with specified admin set' do
      let(:mapping) do
        {
          'parents' => { 'from' => ['parents'], related_parents_field_mapping: true },
          'children' => { 'from' => ['children'], related_children_field_mapping: true }
        }
      end

      before do
        importer.parser_fields['thumbnail_url'] = ''
        allow(entry).to receive(:mapping).and_return(mapping)
        allow(importer).to receive(:mapping).and_return(mapping)
      end

      it 'adds admin set id to parsed metadata' do
        # In changing the memoization mechanism, I was encountering a case where the application was
        # attempting to call SOLR.  Something previous not required due to implementation details.
        # As we're not testing collection id related things, this "hack" seems acceptable.
        entry.instance_variable_set("@called_find_collection_ids", true)

        allow(entry).to receive_message_chain(:record, :header, :identifier).and_return("some_identifier")
        allow(entry).to receive_message_chain(:record, :header, :set_spec).and_return([])
        allow(entry).to receive_message_chain(:record, :metadata, :children).and_return([])
        allow(entry).to receive_message_chain(:raw_metadata, :[]).and_return({ children: [], parents: [] })
        entry.build_metadata
        expect(entry.parsed_metadata['admin_set_id']).to eq 'MyString'
      end
    end
  end
end
