# frozen_string_literal: true

require 'rails_helper'

RSpec.shared_context 'with a form rendered in German' do
  before do
    allow(Hyrax.config).to receive(:browse_everything?).and_return(false)
    view.extend(Bulkrax::Engine.routes.url_helpers, Bulkrax::ApplicationHelper)
    stub_template 'bulkrax/importers/_form.html.erb' => '', 'bulkrax/exporters/_form.html.erb' => ''
  end

  def commit_values
    I18n.with_locale(:de) { render }
    Nokogiri::HTML(rendered).css('[name=commit]').map { |button| button['value'] }
  end
end

RSpec.describe 'bulkrax/importers/new.html.erb', type: :view do
  include_context 'with a form rendered in German'

  it 'submits the action names the importers controller reads' do
    assign(:importer, Bulkrax::Importer.new)
    stub_const('ENV', ENV.to_h.merge('SHOW_CREATE_AND_VALIDATE' => 'true'))

    expect(commit_values).to eq ['Create and Validate', 'Create and Import', 'Create']
  end
end

RSpec.describe 'bulkrax/exporters/new.html.erb', type: :view do
  include_context 'with a form rendered in German'

  it 'submits the action names the exporters controller reads' do
    assign(:exporter, Bulkrax::Exporter.new)

    expect(commit_values).to eq ['Create and Export', 'Create']
  end
end

RSpec.describe 'bulkrax/exporters/edit.html.erb', type: :view do
  include_context 'with a form rendered in German'

  it 'submits the action names the exporters controller reads' do
    assign(:exporter, FactoryBot.create(:bulkrax_exporter))

    expect(commit_values).to eq ['Update Exporter', 'Update and Re-Export All Items']
  end
end
