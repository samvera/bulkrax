# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'bulkrax/importers/upload_corrected_entries.html.erb', type: :view do
  let(:importer) { FactoryBot.create(:bulkrax_importer_csv_failed) }

  before do
    view.extend(Bulkrax::Engine.routes.url_helpers)
    controller.request.path_parameters[:importer_id] = importer.id.to_s
    assign(:importer, importer)
  end

  it 'shows the file input, so the chosen file is named and the keyboard can reach it' do
    render

    input = Nokogiri::HTML(rendered).at_css('input[type=file][name="importer[parser_fields][file]"]')
    expect(input['style'].to_s).not_to include('display:none')
    expect(Nokogiri::HTML(rendered).at_css("label[for=#{input['id']}]").text).to include('Add file')
  end
end
