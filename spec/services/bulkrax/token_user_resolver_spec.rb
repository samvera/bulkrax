# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  RSpec.describe TokenUserResolver do
    let(:alice) { FactoryBot.create(:user) }
    let(:etl) { FactoryBot.create(:user) }
    let(:request) { instance_double(ActionDispatch::Request) }

    before { allow(Bulkrax).to receive(:api_users).and_return('alice-token' => alice.email, 'etl-token' => etl.email) }

    it 'finds the user each token is mapped to' do
      expect([described_class.call('alice-token', request), described_class.call('etl-token', request)]).to eq([alice, etl])
    end

    it 'finds no user for an unknown token' do
      expect(described_class.call('other', request)).to be_nil
    end

    it 'never matches a blank token' do
      allow(Bulkrax).to receive(:api_users).and_return('' => alice.email)
      expect(described_class.call('', request)).to be_nil
    end
  end

  RSpec.describe Configuration do
    describe '#api_users' do
      it 'maps BULKRAX_API_TOKEN to BULKRAX_API_USER_EMAIL' do
        stub_env('BULKRAX_API_TOKEN', 'secret')
        stub_env('BULKRAX_API_USER_EMAIL', 'api@example.com')
        expect(described_class.new.api_users).to eq('secret' => 'api@example.com')
      end

      it 'maps nothing without an email' do
        stub_env('BULKRAX_API_TOKEN', 'secret')
        stub_env('BULKRAX_API_USER_EMAIL', nil)
        expect(described_class.new.api_users).to eq({})
      end

      it 'uses the configured map instead' do
        config = described_class.new
        config.api_users = { 'a' => 'a@example.com' }
        expect(config.api_users).to eq('a' => 'a@example.com')
      end
    end
  end
end
