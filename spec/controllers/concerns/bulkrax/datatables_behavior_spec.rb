# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Bulkrax::ImportersController, type: :controller do
  before do
    module Bulkrax::Auth
      def authenticate_user!
        @current_user = User.first
        true
      end

      def current_user
        @current_user
      end
    end
    described_class.prepend Bulkrax::Auth
    allow(Bulkrax::ImporterJob).to receive(:perform_later).and_return(true)
  end

  controller do
    include Bulkrax::DatatablesBehavior
  end

  describe '#table_per_page' do
    it 'returns 30 when params[:length] is less than 1' do
      get :index, params: { length: '0' }
      expect(controller.table_per_page).to eq(30)
    end

    it 'returns params[:length] when it is greater than 0' do
      get :index, params: { length: '10' }
      expect(controller.table_per_page).to eq(10)
    end
  end

  describe '#order_value' do
    it 'returns the value of the specified column' do
      get :index, params: { columns: { '0' => { data: 'some_data' } } }
      expect(controller.order_value('0')).to eq('some_data')
    end
  end

  describe '#table_order' do
    it 'returns the order value and direction' do
      get :index, params: { order: { '0' => { column: '0', dir: 'asc' } }, columns: { '0' => { data: 'some_data' } } }
      expect(controller.table_order).to eq('some_data asc')
    end
  end

  describe '#table_page' do
    it 'returns 1 when params[:start] is blank' do
      get :index, params: { start: '' }
      expect(controller.table_page).to eq(1)
    end

    it 'returns the page number when params[:start] is not blank' do
      get :index, params: { start: '10', length: '5' }
      expect(controller.table_page).to eq(3)
    end
  end

  describe '#entry_table_search' do
    it 'returns false when params[:search][:value] is blank' do
      get :index, params: { search: { value: '' } }
      expect(controller.entry_table_search).to eq(false)
    end

    it 'returns a Arel::Nodes::Grouping node when params[:search][:value] is not blank' do
      get :index, params: { search: { value: 'some_value' } }
      expect(controller.entry_table_search).to be_a(Arel::Nodes::Grouping)
    end
  end

  describe '#format_entries' do
    let(:item) { FactoryBot.create(:bulkrax_importer) }
    let(:entry_1) { FactoryBot.create(:bulkrax_entry, importerexporter: item) }
    let(:entry_2) { FactoryBot.create(:bulkrax_entry, importerexporter: item) }
    let(:entries) { [entry_1, entry_2] }

    it 'returns a hash with the correct structure' do
      get :index
      result = controller.format_entries(entries, item)
      expect(result).to be_a(Hash)
      expect(result.keys).to contain_exactly(:data, :recordsTotal, :recordsFiltered)
      expect(result[:data]).to be_a(Array)
      expect(result[:data].first.keys).to contain_exactly(:identifier, :id, :status_message, :type, :updated_at, :errors, :actions)
    end

    it 'returns the correct number of entries' do
      get :index
      result = controller.format_entries(entries, item)
      expect(result[:recordsTotal]).to eq(entries.size)
      expect(result[:recordsFiltered]).to eq(entries.size)
    end
  end

  describe '#entry_util_links' do
    include Bulkrax::Engine.routes.url_helpers

    let(:item) { FactoryBot.create(:bulkrax_importer) }
    let(:entry) { FactoryBot.create(:bulkrax_entry, importerexporter: item) }

    before do
      # Force item and entry creation so User.first is set before authenticate_user! runs
      entry
    end

    it 'returns a string of HTML links' do
      get :index
      result = controller.entry_util_links(entry, item)
      expect(result).to be_a(String)
      expect(result).to include('fa-info-circle')
      expect(result).to include('fa-repeat')
      expect(result).to include('fa-trash')
    end

    it 'includes a link to the entry' do
      get :index
      result = controller.entry_util_links(entry, item)
      expect(result).to include(importer_entry_path(item, entry))
    end

    it 'includes a delete link to the entry' do
      get :index
      result = controller.entry_util_links(entry, item)
      expect(result).to include(importer_entry_path(item, entry))
      expect(result).to include('method="delete"')
    end

    context 'with an exporter entry' do
      let(:item) { FactoryBot.create(:bulkrax_exporter) }

      it 'has no delete link, since an export does not own the records it lists' do
        get :index
        allow(controller).to receive(:can?).and_return(true)
        result = controller.entry_util_links(entry, item)
        expect(result).to include(exporter_entry_path(item, entry))
        expect(result).not_to include('fa-trash')
      end
    end
  end

  describe '#download_zip' do
    let(:exporter) { instance_double(Bulkrax::Exporter, id: 1, exporter_export_zip_path: Dir.tmpdir, exporter_export_zip_files: zip_files) }

    before { allow(controller).to receive(:view_context).and_return(double(exporter_download_path: '/exporters/1/download')) }

    context 'when the export folder exists but no zip was written' do
      let(:zip_files) { [] }

      it 'offers nothing to download' do
        expect(controller.download_zip(exporter)).to be_nil
      end
    end

    context 'when the export wrote a zip' do
      let(:zip_files) { [['export_1_1_1.zip']] }

      it 'offers it for download' do
        expect(controller.download_zip(exporter)).to include("<option value='export_1_1_1.zip'>")
      end
    end
  end

  describe '#status_message_for' do
    let(:item) { FactoryBot.create(:bulkrax_importer) }

    it 'returns a string of HTML with a green checkmark when status_message is "Complete"' do
      entry = FactoryBot.create(:bulkrax_entry, importerexporter: item, status_message: 'Complete')
      get :index
      result = controller.status_message_for(entry)
      expect(result).to include('<span class=\'fa fa-check\' style=\'color: green;\'></span> Complete')
    end

    it 'returns a string of HTML with a blue "horizontal ellipsis" icon when status_message is "Pending"' do
      entry = FactoryBot.create(:bulkrax_entry, importerexporter: item, status_message: 'Pending')
      get :index
      result = controller.status_message_for(entry)
      expect(result).to include('<span class=\'fa fa-ellipsis-h\' style=\'color: blue;\'></span> Pending')
    end

    it 'returns a string of HTML with a red "remove" icon when status_message is neither "Complete" nor "Pending"' do
      entry = FactoryBot.create(:bulkrax_entry, importerexporter: item, status_message: 'Error')
      get :index
      result = controller.status_message_for(entry)
      expect(result).to include('<span class=\'fa fa-remove\' style=\'color: red;\'></span> Error')
    end

    it 'returns a string of HTML with a red "remove" icon when status_message is "Deleted"' do
      entry = FactoryBot.create(:bulkrax_entry, importerexporter: item, status_message: 'Deleted')
      get :index
      result = controller.status_message_for(entry)
      expect(result).to include('<span class=\'fa fa-remove\' style=\'color: red;\'></span> Deleted')
    end
  end
end
