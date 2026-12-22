# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Bulkrax::CsvRow::RecordPermission do
  let(:ability) { instance_double(Ability) }

  def make_context(match, user_ability = ability)
    { errors: [], source_identifier: 'source_identifier', ability: user_ability, find_existing_record: ->(_row) { match } }
  end

  def make_record(deleting: false)
    { source_identifier: 'work1', model: 'GenericWork', raw_row: {}, deleting: deleting }
  end

  let(:records) { Hash.new { |found, id| found[id] = double("record #{id}") } }

  before do
    allow(ability).to receive(:can?).and_return(false)
    allow(Bulkrax.object_factory).to receive(:find_or_nil) { |id| records[id] }
  end

  it "blocks a row that would update a record the user can't edit" do
    context = make_context(field: nil, value: 'work1', record_id: 'rec-1')
    described_class.call(make_record, 2, context)
    expect(ability).to have_received(:can?).with(:edit, records['rec-1'])
    expect(context[:errors].first).to include(row: 2, severity: 'error', category: 'record_not_editable',
                                              column: 'source_identifier', value: 'work1')
  end

  it "blocks a delete row for a record the user can't delete" do
    context = make_context(field: 'id', value: 'rec-1', record_id: 'rec-1')
    described_class.call(make_record(deleting: true), 2, context)
    expect(ability).to have_received(:can?).with(:destroy, records['rec-1'])
    expect(context[:errors].first).to include(category: 'record_not_editable', column: 'id', value: 'rec-1')
  end

  it "blocks the row when the permission check fails, as for a record missing from the search index" do
    allow(ability).to receive(:can?).and_raise(StandardError, 'no Solr document')
    context = make_context(field: nil, value: 'work1', record_id: 'rec-1')
    described_class.call(make_record, 2, context)
    expect(context[:errors].first).to include(row: 2, severity: 'error', category: 'record_not_editable')
  end

  it 'leaves the check to the import when the search index is unavailable' do
    allow(ability).to receive(:can?).and_raise(RSolr::Error::Http.new({ uri: URI('http://solr.example/select') }, { status: 503, body: +'' }))
    context = make_context(field: nil, value: 'work1', record_id: 'rec-1')
    described_class.call(make_record, 2, context)
    expect(context[:errors]).to be_empty
  end

  it 'reports nothing for a record the user can change' do
    allow(ability).to receive(:can?).with(:edit, records['rec-1']).and_return(true)
    context = make_context(field: nil, value: 'work1', record_id: 'rec-1')
    described_class.call(make_record, 2, context)
    expect(context[:errors]).to be_empty
  end

  it 'reports nothing for a row that creates a record, or whose match the existing-record checks report' do
    [nil, { field: 'id', value: 'rec-1', missing: true }, { lookup_failed: true }].each do |match|
      context = make_context(match)
      described_class.call(make_record, 2, context)
      expect(context[:errors]).to be_empty
    end
  end

  it 'checks nothing when validation runs without a user' do
    context = make_context({ field: nil, value: 'work1', record_id: 'rec-1' }, nil)
    described_class.call(make_record, 2, context)
    expect(context[:errors]).to be_empty
  end

  context "with the importer's admin set" do
    def make_deposit_context(match = nil)
      make_context(match).merge(admin_set_id: 'as-1', mappings: {})
    end

    it "blocks a work row that creates a record in an admin set the user can't deposit in" do
      context = make_deposit_context
      described_class.call(make_record, 2, context)
      expect(ability).to have_received(:can?).with(:deposit, records['as-1'])
      expect(context[:errors].first).to include(row: 2, severity: 'error', category: 'admin_set_not_depositable',
                                                column: 'admin_set_id', value: 'as-1')
    end

    it 'checks the admin set the row names instead of the importer\'s' do
      context = make_deposit_context
      described_class.call(make_record.merge(raw_row: { 'admin_set_id' => 'as-2' }), 2, context)
      expect(ability).to have_received(:can?).with(:deposit, records['as-2'])
      expect(context[:errors].first).to include(value: 'as-2')
    end

    it 'reports nothing for an admin set the user can deposit in' do
      allow(ability).to receive(:can?).with(:deposit, records['as-1']).and_return(true)
      context = make_deposit_context
      described_class.call(make_record, 2, context)
      expect(context[:errors]).to be_empty
    end

    it 'reports nothing for a record that is already in the admin set, as the import does not deposit it again' do
      records['rec-1'] = double('work', admin_set_id: 'as-1')
      allow(ability).to receive(:can?).with(:edit, records['rec-1']).and_return(true)
      context = make_deposit_context(field: nil, value: 'work1', record_id: 'rec-1')
      described_class.call(make_record, 2, context)
      expect(context[:errors]).to be_empty
    end

    it 'blocks a row that moves a record into an admin set the user cannot deposit in' do
      records['rec-1'] = double('work', admin_set_id: 'as-0')
      allow(ability).to receive(:can?).with(:edit, records['rec-1']).and_return(true)
      context = make_deposit_context(field: nil, value: 'work1', record_id: 'rec-1')
      described_class.call(make_record, 2, context)
      expect(context[:errors].map { |e| e[:category] }).to eq(['admin_set_not_depositable'])
    end

    it 'checks no admin set for collection, file set or delete rows' do
      [make_record.merge(model: Bulkrax.collection_model_class.to_s), make_record.merge(model: Bulkrax.file_model_class.to_s),
       make_record(deleting: true)].each do |record|
        context = make_deposit_context
        described_class.call(record, 2, context)
        expect(context[:errors]).to be_empty
      end
      expect(ability).not_to have_received(:can?).with(:deposit, anything)
    end
  end

  context 'with relationships' do
    let(:collection) { double('collection', id: 'col-1', collection?: true) }
    let(:parent_work) { double('parent work', id: 'pw-1', collection?: false) }
    let(:member) { double('member', id: 'm-1', collection?: false) }
    let(:referenced) { { 'col-1' => collection, 'pw-1' => parent_work, 'm-1' => member, 'row-2' => parent_work, 'gone-1' => member } }

    def make_relationship_context(match = nil)
      make_context(match).merge(all_ids: Set['work1', 'row-2'], deleted_ids: Set['gone-1'], parent_columns: ['parents'],
                                children_columns: ['children'], find_referenced_record: ->(id) { referenced[id] })
    end

    def make_row(parent: nil, children: nil, model: 'GenericWork')
      make_record.merge(model: model, parent: parent, children: children)
    end

    def categories(context)
      context[:errors].map { |e| e[:category] }
    end

    it "blocks a row joining a collection the user can't deposit in" do
      context = make_relationship_context
      described_class.call(make_row(parent: 'col-1'), 2, context)
      expect(ability).to have_received(:can?).with(:deposit, collection)
      expect(context[:errors].first).to include(row: 2, severity: 'error', category: 'relationship_not_permitted',
                                                column: 'parents', value: 'col-1')
    end

    it 'lets a new record join a collection the user can deposit in' do
      allow(ability).to receive(:can?).with(:deposit, collection).and_return(true)
      context = make_relationship_context
      described_class.call(make_row(parent: 'col-1'), 2, context)
      expect(context[:errors]).to be_empty
    end

    it "blocks a row placing its work under a work the user can't edit" do
      context = make_relationship_context
      described_class.call(make_row(parent: 'pw-1'), 2, context)
      expect(ability).to have_received(:can?).with(:edit, parent_work)
      expect(context[:errors].first).to include(category: 'relationship_not_permitted', column: 'parents', value: 'pw-1')
    end

    it "blocks a work row taking in a record the user can't edit" do
      context = make_relationship_context
      described_class.call(make_row(children: 'm-1'), 2, context)
      expect(ability).to have_received(:can?).with(:edit, member)
      expect(context[:errors].first).to include(category: 'relationship_not_permitted', column: 'children', value: 'm-1')
    end

    it 'needs only read access to a record a new collection takes in' do
      record = make_row(children: 'm-1', model: Bulkrax.collection_model_class.to_s)
      context = make_relationship_context
      described_class.call(record, 2, context)
      expect(context[:errors].first).to include(category: 'relationship_not_permitted', column: 'children', value: 'm-1')

      allow(ability).to receive(:can?).with(:read, member).and_return(true)
      context = make_relationship_context
      described_class.call(record, 2, context)
      expect(context[:errors]).to be_empty
    end

    it "blocks an existing collection taking in records when the user can't deposit in it" do
      records['rec-1'] = double('collection', id: 'rec-1', collection?: true)
      allow(ability).to receive(:can?).with(:edit, records['rec-1']).and_return(true)
      allow(ability).to receive(:can?).with(:read, member).and_return(true)
      context = make_relationship_context(field: nil, value: 'work1', record_id: 'rec-1')
      described_class.call(make_row(children: 'm-1', model: Bulkrax.collection_model_class.to_s), 2, context)
      expect(context[:errors].map { |e| e.values_at(:category, :column, :value) }).to eq([['relationship_not_permitted', 'children', 'work1']])
    end

    it 'asks nothing about memberships the row\'s record already has' do
      records['rec-1'] = double('collection', id: 'rec-1', collection?: true, member_of_collection_ids: ['col-1'], member_ids: [])
      allow(ability).to receive(:can?).with(:edit, records['rec-1']).and_return(true)
      allow(member).to receive(:member_of_collection_ids).and_return(['rec-1'])
      context = make_relationship_context(field: nil, value: 'work1', record_id: 'rec-1')
      described_class.call(make_row(parent: 'col-1', children: 'm-1', model: Bulkrax.collection_model_class.to_s), 2, context)
      expect(context[:errors]).to be_empty
    end

    it 'leaves references to rows of the sheet, deleted rows and unknown records to the other checks' do
      context = make_relationship_context
      described_class.call(make_row(parent: 'row-2', children: 'gone-1'), 2, context)
      described_class.call(make_row(parent: 'unknown-1'), 3, context)
      expect(context[:errors]).to be_empty
      expect(ability).not_to have_received(:can?)
    end

    it 'checks no relationships on file set or delete rows' do
      [make_row(parent: 'pw-1', model: Bulkrax.file_model_class.to_s), make_row(parent: 'col-1').merge(deleting: true)].each do |record|
        context = make_relationship_context
        described_class.call(record, 2, context)
        expect(categories(context)).not_to include('relationship_not_permitted')
      end
    end
  end
end
