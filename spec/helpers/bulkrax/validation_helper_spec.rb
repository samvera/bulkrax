# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Bulkrax::ValidationHelper do
  describe 'VALID_COMMITS' do
    it 'matches the commit values the generated API definition documents' do
      template = File.read(Bulkrax::Engine.root.join('lib', 'generators', 'bulkrax', 'templates', 'config', 'bulkrax_api.yml'))
      definition = YAML.safe_load(ERB.new(template).result)
      expect(definition.dig('bulkrax', 'importer', 'commit', 'valid_values')).to eq(described_class::VALID_COMMITS)
    end
  end
end
