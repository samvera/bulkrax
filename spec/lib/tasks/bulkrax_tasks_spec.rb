# frozen_string_literal: true

require 'rails_helper'
require 'rake'

RSpec.describe 'bulkrax:update_status_messages' do
  before(:all) do
    Rake.application.rake_require('tasks/bulkrax_tasks', [Bulkrax::Engine.root.join('lib').to_s])
    Rake::Task.define_task(:environment)
  end

  subject(:task) { Rake::Task['bulkrax:update_status_messages'] }

  after { task.reenable }

  let(:importer) { FactoryBot.create(:bulkrax_importer_csv) }
  let(:earlier_run) { importer.importer_runs.first }

  it "copies an importer's newest run's status, not an earlier run's status recorded after it" do
    newer_run = importer.importer_runs.create!
    importer.set_status_info('Complete', newer_run)
    importer.set_status_info(StandardError.new('earlier run unreadable'), earlier_run)

    task.invoke

    expect(Bulkrax::Importer.find(importer.id)).to have_attributes(status_message: 'Complete', error_class: nil)
  end

  it "shows Pending for an importer whose newest run has no status yet" do
    importer.set_status_info('Complete', earlier_run)
    importer.importer_runs.create!

    task.invoke

    expect(Bulkrax::Importer.find(importer.id)).to have_attributes(status_message: 'Pending', error_class: nil)
  end

  it 'copies an entry its newest status, as before' do
    entry = FactoryBot.create(:bulkrax_csv_entry, importerexporter: importer)
    entry.set_status_info('Complete', earlier_run)
    entry.update_columns(status_message: 'stale') # rubocop:disable Rails/SkipsModelValidations

    task.invoke

    expect(entry.reload.status_message).to eq('Complete')
  end
end
