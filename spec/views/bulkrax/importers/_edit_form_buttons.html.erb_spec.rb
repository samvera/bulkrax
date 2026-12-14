# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'bulkrax/importers/_edit_form_buttons.html.erb', type: :view do
  def rendered_buttons(importer)
    view.extend(Bulkrax::ApplicationHelper)
    view.instance_variable_set(:@importer, importer)
    html = I18n.with_locale(:de) do
      view.simple_form_for(importer, url: '/importers') do |form|
        view.render partial: 'bulkrax/importers/edit_form_buttons', locals: { form: form }
      end
    end
    Nokogiri::HTML(html)
  end

  def buttons_for(importer)
    rendered_buttons(importer).css('[name=commit]').map { |button| [button['value'], button.text.strip.presence || button['value']] }
  end

  def german(action)
    I18n.t("helpers.action.importer.#{action}", locale: :de)
  end

  context 'with an importer that has not run' do
    let(:importer) { FactoryBot.create(:bulkrax_importer_csv).tap { |importer| importer.importer_runs.destroy_all } }

    it 'submits the action names the controller reads, under translated labels' do
      expect(buttons_for(importer)).to eq [['Update Importer', german(:update)], ['Update and Import', german(:update_and_import)]]
    end
  end

  context 'with an importer that has run' do
    let(:importer) { FactoryBot.create(:bulkrax_importer_csv).tap { |importer| FactoryBot.create(:bulkrax_importer_run, importer: importer) } }

    it 'submits the action names the controller reads, under translated labels' do
      expect(buttons_for(importer)).to eq [['Update Importer', german(:update)],
                                           ['Update Metadata', german(:update_metadata)],
                                           ['Update Metadata and Files', german(:update_metadata_and_files)],
                                           ['Update and Replace Files', german(:update_and_replace_files)],
                                           ['Remove and Rerun', german(:remove_and_rerun)]]
    end
  end

  context 'with an OAI importer that has run' do
    let(:importer) { FactoryBot.create(:bulkrax_importer_oai).tap { |importer| FactoryBot.create(:bulkrax_importer_run, importer: importer) } }

    it 'submits the action names the controller reads, under translated labels' do
      expect(buttons_for(importer)).to eq [['Update Importer', german(:update)],
                                           ['Update and Harvest Updated Items', german(:update_and_harvest_updated)],
                                           ['Update and Re-Harvest All Items', german(:update_and_re_harvest)]]
    end

    it 'asks before a full re-harvest, which replaces every file' do
      re_harvest = rendered_buttons(importer).at_css('[name=commit][value="Update and Re-Harvest All Items"]')

      expect(re_harvest['data-confirm']).to eq german(:update_and_replace_files_confirm)
    end
  end
end
