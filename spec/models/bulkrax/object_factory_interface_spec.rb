# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Bulkrax::ObjectFactoryInterface do
  describe '.find_or_create_default_admin_set_id' do
    it "returns the id of the default admin set an app's own factory finds" do
      factory = Class.new(described_class) do
        def self.find_or_create_default_admin_set
          Struct.new(:id).new(Valkyrie::ID.new('6793e5a8'))
        end
      end
      expect(factory.find_or_create_default_admin_set_id).to eq('6793e5a8')
    end
  end
end
