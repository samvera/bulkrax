# frozen_string_literal: true

require 'rails_helper'

RSpec.shared_context 'with file style radios rendered in German' do
  let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }

  before do
    allow(Hyrax.config).to receive(:browse_everything?).and_return(true)
    stub_template 'bulkrax/importers/_browse_everything.html.erb' => ''
    view.extend(Bulkrax::ApplicationHelper)
    view.instance_variable_set(:@importer, importer)
  end

  def file_style_radios(partial)
    html = I18n.with_locale(:de) do
      view.simple_form_for(importer, url: '/importers') do |form|
        form.fields_for(:parser_fields) { |fi| view.render partial: partial, locals: { form: form, fi: fi, importer: importer } }
      end
    end
    Nokogiri::HTML(html).css('input[type=radio][name="importer[parser_fields][file_style]"]').map do |radio|
      [radio['value'], radio.parent.text.strip]
    end
  end

  def german(key)
    I18n.t(key, locale: :de)
  end
end

RSpec.describe 'bulkrax/importers/_csv_fields.html.erb', type: :view do
  include_context 'with file style radios rendered in German'

  it 'submits each file style in English under its German label' do
    expect(file_style_radios('bulkrax/importers/csv_fields')).to eq [
      ['Upload a File', german('bulkrax.importer.csv.file_style.upload')],
      ['Specify a Path on the Server', german('bulkrax.importer.csv.file_style.server_path')],
      ['Existing Entries', german('bulkrax.importer.csv.file_style.existing_entries')]
    ]
  end
end

RSpec.describe 'bulkrax/importers/_xml_fields.html.erb', type: :view do
  include_context 'with file style radios rendered in German'

  it 'submits each file style in English under its German label' do
    expect(file_style_radios('bulkrax/importers/xml_fields')).to eq [
      ['Upload a File', german('bulkrax.importer.xml.file_style.upload')],
      ['Specify a Path on the Server', german('bulkrax.importer.xml.file_style.server_path')],
      ['Add Cloud File', german('bulkrax.importer.xml.file_style.cloud')]
    ]
  end
end

RSpec.describe 'bulkrax/importers/_bagit_fields.html.erb', type: :view do
  include_context 'with file style radios rendered in German'

  it 'submits each file style in English under its German label' do
    expect(file_style_radios('bulkrax/importers/bagit_fields')).to eq [
      ['Upload a File', german('bulkrax.importer.bagit.file_style.upload')],
      ['Specify a Path on the Server', german('bulkrax.importer.bagit.file_style.server_path')],
      ['Add Cloud File', german('bulkrax.importer.bagit.file_style.cloud')]
    ]
  end
end
