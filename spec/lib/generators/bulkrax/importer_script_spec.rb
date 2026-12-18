# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'the generated bin/importer script' do
  let(:templates) { Bulkrax::Engine.root.join('lib', 'generators', 'bulkrax', 'templates') }
  let(:importers_url) { 'http://example.com/importers' }

  before do
    definition = YAML.safe_load(ERB.new(File.read(templates.join('config', 'bulkrax_api.yml'))).result)
    allow(Bulkrax).to receive(:api_definition).and_return(definition)
  end

  def run_script(*arguments)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p([File.join(dir, 'bin'), File.join(dir, 'config')])
      FileUtils.touch(File.join(dir, 'config', 'environment.rb'))
      FileUtils.cp(templates.join('bin', 'importer'), File.join(dir, 'bin', 'importer'))
      stub_const('ARGV', arguments)
      load(File.join(dir, 'bin', 'importer'), true)
    end
  end

  it 'sends a create request with the token' do
    create = stub_request(:post, importers_url)
             .with(headers: { 'Authorization' => 'Token: secret', 'Content-Type' => 'application/json' },
                   body: hash_including('commit' => 'Create and Import'))
             .to_return(status: 201, body: '{}')

    expect do
      run_script('--name', 'My Import', '--parser_klass', 'Bulkrax::CsvParser', '--commit', 'Create and Import',
                 '--auth_token', 'secret', '--url', 'http://example.com')
    end.to output(/201/).to_stdout
    expect(create).to have_been_requested
  end

  it 'sends an update request to the importer' do
    update = stub_request(:put, "#{importers_url}/1")
             .with { |request| JSON.parse(request.body)['commit'] == 'Update Metadata' && (JSON.parse(request.body)['importer'].keys & %w[parser_fields admin_set_id user_id]).empty? }
             .to_return(status: 200, body: '{}')

    expect do
      run_script('--importer_id', '1', '--commit', 'Update Metadata', '--auth_token', 'secret', '--url', 'http://example.com')
    end.to output(/200/).to_stdout
    expect(update).to have_been_requested
  end

  it "sends an OAI endpoint and metadata prefix with the parser's fields" do
    oai_fields = { 'base_url' => 'http://oai.example.com/oai', 'metadata_prefix' => 'oai_qdc' }
    create = stub_request(:post, importers_url)
             .with(body: hash_including('importer' => hash_including('parser_fields' => hash_including(oai_fields))))
             .to_return(status: 201, body: '{}')

    expect do
      run_script('--name', 'Harvest', '--parser_klass', 'Bulkrax::OaiQualifiedDcParser', '--commit', 'Create', '--base_url', 'http://oai.example.com/oai',
                 '--metadata_prefix', 'oai_qdc', '--set', 'all', '--collection_name', 'All', '--auth_token', 'secret', '--url', 'http://example.com')
    end.to output(/201/).to_stdout
    expect(create).to have_been_requested
  end

  it 'leaves the port out of the importer parameters' do
    update = stub_request(:put, "#{importers_url}/1")
             .with { |request| !JSON.parse(request.body)['importer'].key?('port') }
             .to_return(status: 200, body: '{}')

    expect do
      run_script('--importer_id', '1', '--commit', 'Update Metadata', '--port', '3000', '--auth_token', 'secret', '--url', 'http://example.com')
    end.to output(/200/).to_stdout
    expect(update).to have_been_requested
  end

  it 'stops without a token' do
    expect { expect { run_script('--importer_id', '1', '--commit', 'Update Metadata') }.to raise_error(SystemExit) }
      .to output(/Missing Authentication Token/).to_stdout
  end
end
