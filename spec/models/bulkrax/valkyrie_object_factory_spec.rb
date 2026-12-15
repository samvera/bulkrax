# frozen_string_literal: false

require 'rails_helper'

module Bulkrax
  # NOTE: Unable to put this file in spec/factories/bulkrax (where it would mirror the path in app/) because
  # (presumably) FactoryBot autoloads all files in spec/factories, which would always run this spec.
  # Why aren't there more tests?  In part because so much of the ObjectFactory require that we boot
  # up Fedora and SOLR; something that remains non-desirous due to speed.

  RSpec.describe ValkyrieObjectFactory do
    describe 'instance methods' do
      subject(:object_factory) { build(:valkyrie_object_factory) }

      it { is_expected.to respond_to(:create) }
      it { is_expected.to respond_to(:update) }
      it { is_expected.to respond_to(:delete) }
      it { is_expected.to respond_to(:run) }
      it { is_expected.to respond_to(:transactions) }
    end

    describe 'class methods' do
      subject(:object_factory) { ValkyrieObjectFactory }

      it { is_expected.to respond_to(:find) }
      it { is_expected.to respond_to(:find_or_create_default_admin_set) }
      it { is_expected.to respond_to(:save!) }
      it { is_expected.to respond_to(:update_index) }
      it { is_expected.to respond_to(:update_index_for_file_sets_of) }
      it { is_expected.to respond_to(:add_child_to_parent_work) }
      it { is_expected.to respond_to(:add_resource_to_collection) }
      it { is_expected.to respond_to(:file_sets_for) }
      it { is_expected.to respond_to(:ordered_file_sets_for) }
      it { is_expected.to respond_to(:model_name) }
      it { is_expected.to respond_to(:thumbnail_for) }
      it { is_expected.to respond_to(:filename_for) }
      it { is_expected.to respond_to(:original_file) }
      it { is_expected.to respond_to(:field_multi_value?) }
      it { is_expected.to respond_to(:field_supported?) }
      it { is_expected.to respond_to(:schema_properties) }
      it { is_expected.to respond_to(:cached_schema_for) }
      it { is_expected.to respond_to(:search_by_property) }
      it { is_expected.to respond_to(:transactions) }
      it { is_expected.to respond_to(:solr_name) }
      it { is_expected.to respond_to(:publish) }
      it { is_expected.to respond_to(:query) }
    end

    describe '.cached_schema_for' do
      let(:field) { double('Field', name: :title) }
      let(:test_klass) do
        schema_fields = [field]
        klass = Class.new do
          def self.name
            'TestWork'
          end

          def self.schema
            nil
          end
        end
        klass.define_singleton_method(:schema) { schema_fields }
        klass
      end

      before do
        # rubocop:disable Lint/UnusedBlockArgument
        Hyrax.define_singleton_method(:schema_for) { |klass:, admin_set_id: nil| klass.new.singleton_class.schema || klass.schema } unless Hyrax.respond_to?(:schema_for)
        # rubocop:enable Lint/UnusedBlockArgument
      end

      it 'returns the schema without admin_set_id' do
        expect(described_class.cached_schema_for(klass: test_klass)).to eq([field])
      end

      it 'delegates to Hyrax.schema_for when admin_set_id is present' do
        schema = double('schema')
        allow(Hyrax).to receive(:schema_for).with(klass: test_klass, admin_set_id: 'set-1').and_return(schema)
        expect(described_class.cached_schema_for(klass: test_klass, admin_set_id: 'set-1')).to eq(schema)
      end

      it 'memoizes the result and only calls Hyrax.schema_for once per (klass, admin_set_id)' do
        schema = double('schema')
        allow(Hyrax).to receive(:schema_for).with(klass: test_klass, admin_set_id: 'set-memo').and_return(schema)
        described_class.cached_schema_for(klass: test_klass, admin_set_id: 'set-memo')
        described_class.cached_schema_for(klass: test_klass, admin_set_id: 'set-memo')
        expect(Hyrax).to have_received(:schema_for).once
      end

      it 'resolves the schema again in a later request or job' do
        old_schema = double('old schema')
        new_schema = double('new schema')
        allow(Hyrax).to receive(:schema_for).with(klass: test_klass, admin_set_id: 'set-exec').and_return(old_schema, new_schema)
        schemas = Array.new(2) do
          Rails.application.executor.wrap { described_class.cached_schema_for(klass: test_klass, admin_set_id: 'set-exec') }
        end
        expect(schemas).to eq([old_schema, new_schema])
      end

      it 'resolves the schema separately for each admin set' do
        schema_a = double('admin set A schema')
        schema_b = double('admin set B schema')
        allow(Hyrax).to receive(:schema_for).with(klass: test_klass, admin_set_id: 'set-a').and_return(schema_a)
        allow(Hyrax).to receive(:schema_for).with(klass: test_klass, admin_set_id: 'set-b').and_return(schema_b)
        schemas = %w[set-a set-b].map { |id| described_class.cached_schema_for(klass: test_klass, admin_set_id: id) }
        expect(schemas).to eq([schema_a, schema_b])
      end

      context 'when the tenant changes within one request or job' do
        let(:tenant) { Struct.new(:current).new('tenant-a') }

        before { stub_const('Apartment::Tenant', tenant) }

        it 'resolves the schema separately for each tenant' do
          schema_a = double('tenant A schema')
          schema_b = double('tenant B schema')
          allow(Hyrax).to receive(:schema_for).with(klass: test_klass, admin_set_id: 'admin_set/default').and_return(schema_a, schema_b)
          first = described_class.cached_schema_for(klass: test_klass, admin_set_id: 'admin_set/default')
          tenant.current = 'tenant-b'
          second = described_class.cached_schema_for(klass: test_klass, admin_set_id: 'admin_set/default')
          expect([first, second]).to eq([schema_a, schema_b])
        end
      end
    end

    describe '.schema_properties' do
      let(:field) { double('Field', name: :title) }
      let(:test_klass) do
        schema_fields = [field]
        klass = Class.new do
          def self.name
            'PropWork'
          end
        end
        klass.define_singleton_method(:schema) { schema_fields }
        klass
      end

      before do
        # rubocop:disable Lint/UnusedBlockArgument
        Hyrax.define_singleton_method(:schema_for) { |klass:, admin_set_id: nil| klass.new.singleton_class.schema || klass.schema } unless Hyrax.respond_to?(:schema_for)
        # rubocop:enable Lint/UnusedBlockArgument
      end

      it 'returns field names from the schema' do
        expect(described_class.schema_properties(klass: test_klass)).to eq(['title'])
      end

      it 'builds the field names once per request or job' do
        allow(field).to receive(:name).and_return(:title)
        2.times { described_class.schema_properties(klass: test_klass) }
        expect(field).to have_received(:name).once
      end

      it 'returns field names that callers cannot mutate for later lookups' do
        expect(described_class.schema_properties(klass: test_klass)).to be_frozen
      end

      it 'includes context-specific fields when admin_set_id is provided' do
        context_field = double('Field', name: :dimensions)
        schema = double('schema')
        allow(schema).to receive(:map) { |&block| [field, context_field].map(&block) }
        allow(Hyrax).to receive(:schema_for).with(klass: test_klass, admin_set_id: 'set-ctx').and_return(schema)
        result = described_class.schema_properties(klass: test_klass, admin_set_id: 'set-ctx')
        expect(result).to include('title', 'dimensions')
      end
    end

    describe '#permitted_attributes' do
      let(:test_klass) do
        fields = [double('Field', name: :title), double('Field', name: :id)]
        Class.new do
          define_singleton_method(:name) { 'PermittedWork' }
          define_singleton_method(:schema) { fields }
        end
      end
      let(:factory) do
        described_class.new(attributes: {},
                            source_identifier_value: 123,
                            work_identifier: 'title',
                            work_identifier_search_field: 'title_sim',
                            klass: test_klass)
      end

      it 'returns schema properties as symbols without duplicating base attributes' do
        expect(factory.send(:permitted_attributes)).to include(:title).and(all(be_a(Symbol)))
        expect(factory.send(:permitted_attributes).count(:id)).to eq(1)
      end
    end

    describe '#find' do
      let(:factory) do
        described_class.new(attributes: { id: id },
                            source_identifier_value: 'src-1',
                            work_identifier: :source,
                            work_identifier_search_field: 'bulkrax_identifier_sim',
                            klass: ImageResource)
      end

      before do
        stub_const('ImageResource', Class.new)
        allow(described_class).to receive(:search_by_property).and_return(nil)
      end

      [nil, ''].each do |blank_id|
        context "when the id is #{blank_id.inspect}" do
          let(:id) { blank_id }

          it 'finds nothing without looking up the id' do
            expect(described_class).not_to receive(:find)
            expect(factory.find).to be_nil
          end

          it 'finds the record by its source identifier' do
            record = ImageResource.new
            allow(described_class).to receive(:search_by_property).and_return(record)
            expect(factory.find).to eq(record)
          end
        end
      end

      context 'when the id is present' do
        let(:id) { 'existing-id' }
        let(:record) { ImageResource.new }

        it 'returns the record with that id' do
          allow(described_class).to receive(:find).with('existing-id').and_return(record)
          expect(factory.find).to eq(record)
        end
      end
    end

    describe '#find when the record found is of another model' do
      let(:id) { nil }
      let(:factory) do
        described_class.new(attributes: { id: id },
                            source_identifier_value: 'src-1',
                            work_identifier: :source,
                            work_identifier_search_field: 'bulkrax_identifier_sim',
                            klass: ImageResource)
      end

      before do
        stub_const('ImageResource', Class.new)
        stub_const('Image', Class.new)
        stub_const('EtdResource', Class.new)
      end

      it 'raises instead of updating it' do
        allow(described_class).to receive(:search_by_property).and_return(EtdResource.new)
        expect { factory.find }.to raise_error(ObjectFactoryInterface::ModelMismatchError, /src-1.*EtdResource.*ImageResource/)
      end

      context 'when it was found by id' do
        let(:id) { 'existing-id' }

        it 'raises naming the id' do
          allow(described_class).to receive(:find).with('existing-id').and_return(EtdResource.new)
          expect { factory.find }.to raise_error(ObjectFactoryInterface::ModelMismatchError, /existing-id.*EtdResource/)
        end
      end

      it 'checks the record a subclass override of #find_by_id returns' do
        subclass = Class.new(described_class) do
          def find_by_id
            EtdResource.new
          end
        end
        factory = subclass.new(attributes: {}, source_identifier_value: 'src-1', work_identifier: :source,
                               work_identifier_search_field: 'bulkrax_identifier_sim', klass: ImageResource)
        expect { factory.find }.to raise_error(ObjectFactoryInterface::ModelMismatchError)
      end

      it "returns it when it is the row's model under its other name" do
        record = Image.new
        allow(described_class).to receive(:search_by_property).and_return(record)
        expect(factory.find).to eq(record)
      end
    end

    describe '#create_file_set' do
      let(:parent_id) { "gw-123" }
      let(:of_attributes) do
        {
          "parents" => [parent_id]
        }
      end
      let(:valkyrie_object_factory) do
        described_class.new(
          attributes: of_attributes,
          source_identifier_value: 'fs-123',
          work_identifier: :bulkrax_identifier,
          work_identifier_search_field: "bulkrax_identifier_tesim",
          related_parents_parsed_mapping: "parents",
          importer_run_id: importer_run.id
        )
      end
      let(:importer_run) { FactoryBot.create(:bulkrax_importer_run) }
      before do
        stub_request(:head, %r{http://localhost:8986/rest/test.*}).to_return(status: 200, body: "", headers: {})
        stub_request(:get, %r{http://localhost:8986/rest/test.*}).to_return(status: 200, body: "", headers: {})
      end
      it 'builds the file set through its work when Hyrax has no file set transaction' do
        allow(described_class).to receive(:file_set_transaction?).and_return(false)
        expect(valkyrie_object_factory).to receive(:perform_transaction_for).with(object: satisfy { |data| data.id == parent_id }, attrs: {}).once

        valkyrie_object_factory.send(:create_file_set, of_attributes)
      end
    end

    describe '.file_set_row_problem' do
      before { allow(described_class).to receive(:file_set_transaction?).and_return(true) }

      it 'is :more_than_one_file for a row listing more than one file' do
        expect(described_class.file_set_row_problem(file_count: 2)).to eq :more_than_one_file
      end

      it 'is nil for a row listing one file' do
        expect(described_class.file_set_row_problem(file_count: 1)).to be_nil
      end

      it 'is nil when Hyrax has no file set transaction, as its work makes a file set for each file' do
        allow(described_class).to receive(:file_set_transaction?).and_return(false)

        expect(described_class.file_set_row_problem(file_count: 2)).to be_nil
      end
    end

    describe '.file_set_transaction?' do
      before { allow(Hyrax::Transactions::Container).to receive(:key?).and_call_original }

      it "is true where Hyrax has the file set transaction, and new file sets take their work's visibility" do
        allow(Hyrax::Transactions::Container).to receive(:key?).with('change_set.update_file_set').and_return(true)

        expect([described_class.file_set_transaction?, described_class.file_sets_take_work_visibility?]).to eq [true, true]
      end

      it 'is false on Hyrax 4, which builds file sets through their work and gives them the importer visibility' do
        allow(Hyrax::Transactions::Container).to receive(:key?).with('change_set.update_file_set').and_return(false)

        expect([described_class.file_set_transaction?, described_class.file_sets_take_work_visibility?]).to eq [false, false]
      end
    end

    describe '.visibility_problem' do
      let(:future) { 1.month.from_now.to_date.to_s }

      {
        "a visibility Hyrax doesn't know" => [{ visibility: 'bogus' }, :unknown_visibility],
        'an embargo whose during visibility is missing' => [{ visibility: 'embargo', embargo_release_date: :future }, :unknown_visibility_during_embargo],
        "an embargo whose during visibility Hyrax doesn't know" =>
          [{ visibility: 'embargo', embargo_release_date: :future, visibility_during_embargo: 'bogus' }, :unknown_visibility_during_embargo],
        'an embargo date of today' => [{ visibility: 'embargo', embargo_release_date: :today, visibility_during_embargo: 'restricted' }, :past_embargo_date],
        'an embargo date that is not a date' =>
          [{ visibility: 'embargo', embargo_release_date: '12/19/2026', visibility_during_embargo: 'restricted' }, :invalid_embargo_date],
        'a lease whose during visibility is missing' => [{ visibility: 'lease', lease_expiration_date: :future }, :unknown_visibility_during_lease],
        'a past lease date' => [{ visibility: 'lease', lease_expiration_date: :yesterday, visibility_during_lease: 'open' }, :past_lease_date],
        'an embargo with no date' => [{ visibility: 'embargo', visibility_during_embargo: 'restricted' }, nil],
        "an after visibility Hyrax doesn't know" =>
          [{ visibility: 'embargo', embargo_release_date: :future, visibility_during_embargo: 'restricted', visibility_after_embargo: 'bogus' }, nil],
        'a known visibility' => [{ visibility: 'open' }, nil],
        'no visibility' => [{}, nil]
      }.each do |row, (attributes, problem)|
        it "is #{problem.inspect} for #{row}" do
          dates = { future: future, today: Time.zone.today.to_s, yesterday: Time.zone.yesterday.to_s }
          attributes = attributes.transform_values { |value| dates.fetch(value, value) }

          expect(described_class.visibility_problem(attributes, model: 'WorkResource')).to eq problem
        end
      end

      { 'bogus' => :unknown_collection_visibility, 'embargo' => :unknown_collection_visibility, 'open' => nil }.each do |visibility, problem|
        it "is #{problem.inspect} for a collection whose visibility is #{visibility}, as its form takes no embargo or lease" do
          expect(described_class.visibility_problem({ visibility: visibility, embargo_release_date: '2020-01-01' }, model: Bulkrax.collection_model_class.to_s))
            .to eq problem
        end
      end

      it "is nil for a file set on Hyrax 4, which does not apply its row's visibility" do
        allow(described_class).to receive(:file_set_transaction?).and_return(false)

        expect(described_class.visibility_problem({ visibility: 'bogus' }, model: Bulkrax.file_model_class.to_s)).to be_nil
      end
    end

    describe '.visibility_values' do
      include_context 'with the Valkyrie memory adapter'

      def work_with(visibility:, embargo: nil, lease: nil)
        skip "Hyrax 4's resources hold no embargo or lease" if (embargo || lease) && !WorkResource.method_defined?(:embargo_id=)
        work = WorkResource.new(title: ['w'])
        work.embargo_id = Hyrax.persister.save(resource: embargo).id if embargo
        work.lease_id = Hyrax.persister.save(resource: lease).id if lease
        work.visibility = visibility
        work
      end

      it 'is the visibility of a record without an embargo or lease' do
        expect(described_class.visibility_values(resource: work_with(visibility: 'restricted'))).to eq('visibility' => 'restricted')
      end

      it 'is the embargo while one is in force' do
        embargo = Hyrax::Embargo.new(embargo_release_date: Time.zone.parse('2099-01-02'), visibility_during_embargo: 'restricted', visibility_after_embargo: 'open')

        expect(described_class.visibility_values(resource: work_with(visibility: 'restricted', embargo: embargo)))
          .to eq('visibility' => 'embargo', 'visibility_during_embargo' => 'restricted', 'embargo_release_date' => '2099-01-02', 'visibility_after_embargo' => 'open')
      end

      it 'is the lease while one is in force' do
        lease = Hyrax::Lease.new(lease_expiration_date: Time.zone.parse('2099-03-04'), visibility_during_lease: 'open', visibility_after_lease: 'restricted')

        expect(described_class.visibility_values(resource: work_with(visibility: 'open', lease: lease)))
          .to eq('visibility' => 'lease', 'visibility_during_lease' => 'open', 'lease_expiration_date' => '2099-03-04', 'visibility_after_lease' => 'restricted')
      end

      it 'is the visibility after an embargo on its release day, where newer Hyrax still counts it as in force' do
        embargo = Hyrax::Embargo.new(embargo_release_date: Time.zone.today.to_datetime, visibility_during_embargo: 'restricted', visibility_after_embargo: 'open')
        allow(embargo).to receive(:active?).and_return(true)
        work = work_with(visibility: 'restricted', embargo: embargo)
        allow(Hyrax::EmbargoManager).to receive(:new).and_return(instance_double(Hyrax::EmbargoManager, embargo: embargo))

        expect(described_class.visibility_values(resource: work)).to eq('visibility' => 'open')
      end

      it 'is the visibility after an embargo that has lapsed but Hyrax has not yet released' do
        embargo = Hyrax::Embargo.new(embargo_release_date: Time.zone.parse('2020-01-02'), visibility_during_embargo: 'restricted', visibility_after_embargo: 'open')

        expect(described_class.visibility_values(resource: work_with(visibility: 'restricted', embargo: embargo))).to eq('visibility' => 'open')
      end

      it 'is the visibility after a lease that has lapsed but Hyrax has not yet released' do
        lease = Hyrax::Lease.new(lease_expiration_date: Time.zone.parse('2020-03-04'), visibility_during_lease: 'open', visibility_after_lease: 'restricted')

        expect(described_class.visibility_values(resource: work_with(visibility: 'open', lease: lease))).to eq('visibility' => 'restricted')
      end

      it "is the record's own visibility once Hyrax has released its embargo, which keeps the date, and the visibility has since changed" do
        embargo = Hyrax::Embargo.new(embargo_release_date: Time.zone.parse('2020-01-02'), visibility_during_embargo: 'restricted', visibility_after_embargo: 'open')

        expect(described_class.visibility_values(resource: work_with(visibility: 'authenticated', embargo: embargo))).to eq('visibility' => 'authenticated')
      end

      it "is the record's own visibility once Hyrax has released its lease, which keeps the date, and the visibility has since changed" do
        lease = Hyrax::Lease.new(lease_expiration_date: Time.zone.parse('2020-03-04'), visibility_during_lease: 'open', visibility_after_lease: 'restricted')

        expect(described_class.visibility_values(resource: work_with(visibility: 'authenticated', lease: lease))).to eq('visibility' => 'authenticated')
      end
    end

    describe '#perform_transaction_for' do
      include_context 'with the Valkyrie memory adapter'

      let(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['before'])) }
      let(:factory) do
        described_class.new(attributes: {}, source_identifier_value: 'work-1', work_identifier: :bulkrax_identifier,
                            work_identifier_search_field: 'bulkrax_identifier_tesim', user: create(:user), klass: WorkResource)
      end

      it "saves the record through Hyrax's form and transaction" do
        saved = factory.send(:perform_transaction_for, object: work, attrs: { title: ['after'] }) { factory.transactions['change_set.apply'] }

        expect(saved.title).to eq ['after']
      end

      context 'when the form has a true/false field' do
        let(:form_class) { Class.new(Hyrax::Forms::ResourceForm(WorkResource)) { property :hidden, virtual: true, type: Dry::Types['params.bool'] } }
        # Hyrax 4's form takes the resource as a positional argument
        let(:form) { form_class.instance_method(:initialize).parameters.include?([:key, :resource]) ? form_class.new(resource: work) : form_class.new(work) }

        before { allow(factory).to receive(:resource_form_for).and_return(form) }

        { '' => false, 'No' => false, 'False' => false, ' YES ' => true }.each do |cell, value|
          it "reads #{cell.inspect} as #{value}" do
            factory.send(:perform_transaction_for, object: work, attrs: { hidden: cell }) { factory.transactions['change_set.apply'] }

            expect(form.hidden).to be value
          end
        end

        it 'fails the row for a value that is neither true nor false' do
          expect { factory.send(:perform_transaction_for, object: work, attrs: { hidden: 'maybe' }) { factory.transactions['change_set.apply'] } }
            .to raise_error(StandardError, /hidden.*maybe/)
        end

        it 'lists the field among the true/false fields of its model' do
          allow(described_class).to receive(:resource_form_for).and_return(form)

          expect(described_class.true_false_fields(klass: WorkResource)).to eq ['hidden']
        end
      end
    end

    describe 'importing a file set row' do
      include_context 'with the Valkyrie memory adapter'

      let(:user) { create(:user) }
      let(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['parent'], depositor: user.user_key)) }
      let(:fixture_path) { Bulkrax::Engine.root.join('spec', 'fixtures', 'removed.png').to_s }
      let(:release_date) { 1.month.from_now.to_date }

      before do
        skip 'Hyrax 4 has no file set transaction' unless described_class.file_set_transaction?
        # Hyrax's lock manager needs Redis
        allow_any_instance_of(Hyrax::LockManager).to receive(:lock).and_yield # rubocop:disable RSpec/AnyInstance
      end

      def build_factory(klass: Hyrax::FileSet, **row)
        attributes = { 'title' => ['first'], 'parents' => [work.id.to_s], 'file' => [fixture_path] }.merge(row)
        described_class.new(attributes: attributes, source_identifier_value: 'fs-1', work_identifier: :bulkrax_identifier,
                            work_identifier_search_field: 'bulkrax_identifier_tesim', related_parents_parsed_mapping: 'parents',
                            user: user, klass: klass).tap do |factory|
          allow(factory).to receive(:find_record) { [nil, reloaded(work)] }
        end
      end

      def import(**row)
        build_factory(**row).tap { |factory| factory.send(:create) }
        file_sets.last
      end

      def file_sets
        Hyrax.query_service.find_all_of_model(model: Hyrax::FileSet).to_a
      end

      def reloaded(resource)
        Hyrax.query_service.find_by(id: resource.id)
      end

      def save_work_with(visibility: nil, embargo: nil)
        work.visibility = visibility if visibility
        work.embargo = Hyrax.persister.save(resource: embargo) if embargo
        Hyrax::EmbargoManager.apply_embargo_for(resource: work)
        work.permission_manager.acl.save
        Hyrax.persister.save(resource: work)
      end

      it "gives the file set the row's metadata, shaped as a work's would be" do
        file_set = import('description' => ['A description'], 'keyword' => [''])

        expect(file_set).to have_attributes(title: ['first'], description: ['A description'], keyword: [])
      end

      it 'attaches the file set to its work' do
        file_set = import

        expect(reloaded(work).member_ids).to eq [file_set.id]
      end

      it "saves nothing when the work's lock can't be taken" do
        allow_any_instance_of(Hyrax::LockManager).to receive(:lock).and_raise(Hyrax::LockManager::UnableToAcquireLockError) # rubocop:disable RSpec/AnyInstance

        expect { import }.to raise_error(Bulkrax::Lockable::RecordLockedError)
        expect(file_sets).to be_empty
      end

      it "queues the file's ingest and announces the attachment" do
        file_set = nil
        expect { file_set = import }.to have_enqueued_job(ValkyrieIngestJob)
        expect(Hyrax.publisher).to have_received(:publish).with('file.set.attached', hash_including(file_set: file_set))
      end

      it "keeps its work's permissions, as well as the row's visibility" do
        work.permission_manager.edit_groups = ['editors']
        work.permission_manager.acl.save

        file_set = import('visibility' => 'open')

        expect(file_set).to have_attributes(edit_groups: include('editors'), visibility: 'open')
      end

      it "gives the file set the row's visibility" do
        save_work_with(visibility: 'restricted')

        expect(import('visibility' => 'open').visibility).to eq 'open'
      end

      it "applies the row's embargo" do
        file_set = import('visibility' => 'embargo', 'embargo_release_date' => release_date.to_s,
                          'visibility_during_embargo' => 'authenticated', 'visibility_after_embargo' => 'open')

        expect(file_set.visibility).to eq 'authenticated'
        expect(file_set.embargo).to have_attributes(visibility_during_embargo: 'authenticated', visibility_after_embargo: 'open')
        expect(file_set.embargo.embargo_release_date.to_date).to eq release_date
      end

      it "applies the row's lease" do
        file_set = import('visibility' => 'lease', 'lease_expiration_date' => release_date.to_s,
                          'visibility_during_lease' => 'open', 'visibility_after_lease' => 'restricted')

        expect(file_set.visibility).to eq 'open'
        expect(file_set.lease).to have_attributes(visibility_during_lease: 'open', visibility_after_lease: 'restricted')
      end

      it 'fails a row that lists more than one file, without creating a file set' do
        expect { import('file' => [fixture_path, fixture_path]) }
          .to raise_error(StandardError, 'fs-1: This file set row lists 2 files; a file set row takes one.')
        expect(file_sets).to be_empty
      end

      it 'fails a row that lists a file and a remote file, without creating a file set' do
        allow_any_instance_of(described_class).to receive(:download_file).and_return(fixture_path) # rubocop:disable RSpec/AnyInstance

        expect { import('file' => [fixture_path], 'remote_files' => [{ url: 'https://example.com/other.png', file_name: 'other.png' }]) }
          .to raise_error(StandardError, 'fs-1: This file set row lists 2 files; a file set row takes one.')
        expect(file_sets).to be_empty
      end

      it 'makes one file set from a thumbnail given as a url and file name' do
        allow_any_instance_of(described_class).to receive(:download_file).and_return(fixture_path) # rubocop:disable RSpec/AnyInstance

        import('file' => [], 'thumbnail_url' => { url: 'https://example.com/thumbnail.png', file_name: 'thumbnail.png' })

        expect(file_sets.size).to eq 1
      end

      it 'fails a row whose embargo date has passed, without creating a file set' do
        yesterday = Time.zone.yesterday.to_s
        expect do
          import('visibility' => 'embargo', 'embargo_release_date' => yesterday,
                 'visibility_during_embargo' => 'restricted', 'visibility_after_embargo' => 'open')
        end.to raise_error(StandardError, "fs-1: The embargo release date #{yesterday} is not after today.")
        expect(file_sets).to be_empty
      end

      it 'fails a row naming an embargo without its visibility while in effect, without creating a file set' do
        expect { import('visibility' => 'embargo', 'embargo_release_date' => release_date.to_s, 'visibility_after_embargo' => 'open') }
          .to raise_error(StandardError, 'fs-1: The visibility during the embargo is "", not open, authenticated or restricted.')
        expect(file_sets).to be_empty
      end

      context 'when the row is imported again' do
        def reimport(file_set, **row)
          attributes = { 'id' => file_set.id.to_s, 'title' => ['first'], 'parents' => [work.id.to_s] }.merge(row)
          factory = described_class.new(attributes: attributes, source_identifier_value: 'fs-1', work_identifier: :bulkrax_identifier,
                                        work_identifier_search_field: 'bulkrax_identifier_tesim', related_parents_parsed_mapping: 'parents',
                                        user: user, klass: Hyrax::FileSet)
          allow(factory).to receive(:find_record) { [nil, reloaded(work)] }
          factory.instance_variable_set(:@object, file_set)
          factory.send(:update)
          reloaded(file_set)
        end

        it 'fails a row that lists more than one file, leaving the file set as it was' do
          file_set = import('description' => ['A description'])

          expect { reimport(file_set, 'description' => ['New description'], 'file' => [fixture_path, fixture_path.sub('removed', 'other')]) }
            .to raise_error(StandardError, 'fs-1: This file set row lists 2 files; a file set row takes one.')
          expect(reloaded(file_set).description).to eq ['A description']
        end

        it 'clears a blank cell when blank values are removed before the form, as for a work' do
          allow_any_instance_of(described_class).to receive(:transformation_removes_blank_hash_values?).and_return(true) # rubocop:disable RSpec/AnyInstance
          file_set = import('description' => ['A description'])

          expect(reimport(file_set, 'description' => ['']).description).to eq []
        end

        it 'clears a field whose cell is blank' do
          file_set = import('description' => ['A description'])

          expect(reimport(file_set, 'description' => ['']).description).to eq []
        end

        it "updates the row's metadata" do
          file_set = import('description' => ['A description'])

          expect(reimport(file_set, 'description' => ['New description']).description).to eq ['New description']
        end

        context "with a property Hyrax's file set form leaves out" do
          let(:rights) { ['http://rightsstatements.org/vocab/InC/1.0/'] }
          let(:file_set) { import('rights_statement' => rights) }

          it 'updates it' do
            other_rights = ['http://rightsstatements.org/vocab/NoC-US/1.0/']

            expect(reimport(file_set, 'rights_statement' => other_rights).rights_statement).to eq other_rights
          end

          it 'clears it when its cell is blank' do
            expect(reimport(file_set, 'rights_statement' => ['']).rights_statement).to eq []
          end

          it 'clears it when its cell is blank and blank values are removed before the form, as for a work' do
            allow_any_instance_of(described_class).to receive(:transformation_removes_blank_hash_values?).and_return(true) # rubocop:disable RSpec/AnyInstance

            expect(reimport(file_set, 'rights_statement' => ['']).rights_statement).to eq []
          end

          it 'leaves it alone when the row has no column for it' do
            expect(reimport(file_set, 'description' => ['New description']).rights_statement).to eq rights
          end
        end

        it 'keeps the alternate ids it already has, adding its source identifier' do
          file_set = import
          file_set.alternate_ids = ['legacy-1']
          Hyrax.persister.save(resource: file_set)

          expect(reimport(file_set).alternate_ids.map(&:to_s)).to contain_exactly('legacy-1', 'fs-1')
        end

        it 'keeps its source identifier among its alternate ids once' do
          expect(reimport(import).alternate_ids.map(&:to_s)).to eq ['fs-1']
        end
      end

      context 'when the file set form has none of its metadata fields' do
        before do
          stub_const('UntitledFormFileSet', Class.new(Hyrax::FileSet))
          stub_const('UntitledFormFileSetForm', Class.new(Hyrax::Forms::ResourceForm))
          allow(Bulkrax).to receive(:file_model_class).and_return(UntitledFormFileSet)
        end

        it 'titles a file set whose row has no title with its file name' do
          build_factory(klass: UntitledFormFileSet, 'title' => []).send(:create)

          expect(Hyrax.query_service.find_all_of_model(model: UntitledFormFileSet).map(&:title)).to eq [['removed.png']]
        end

        it "keeps the row's location" do
          location = 'http://sws.geonames.org/5128581/'
          build_factory(klass: UntitledFormFileSet, 'based_near' => [location]).send(:create)

          expect(Hyrax.query_service.find_all_of_model(model: UntitledFormFileSet).map { |file_set| file_set.based_near.map(&:to_s) }).to eq [[location]]
        end
      end

      it 'titles a file set whose row has no title with its file name' do
        expect(import('title' => []).title).to eq ['removed.png']
      end

      it 'titles a file set whose title cell is blank with its file name' do
        expect(import('title' => ['']).title).to eq ['removed.png']
      end

      it "stores a remote file under its own name, not the download's" do
        download = Tempfile.new.tap { |file| file.binmode && file.write(File.binread(fixture_path)) && file.close }
        allow_any_instance_of(described_class).to receive(:download_file).and_return(download.path) # rubocop:disable RSpec/AnyInstance

        file_set = import('title' => [], 'file' => [], 'remote_files' => [{ url: 'https://example.com/cover.png', file_name: 'cover.png' }])

        expect(file_set).to have_attributes(title: ['cover.png'], label: 'cover.png')
        expect(Hyrax::UploadedFile.last.file.file.original_filename).to eq 'cover.png'
      end

      it "keeps its work's permissions when Hyrax builds the form on a copy, as for flexible metadata" do
        allow_any_instance_of(described_class).to receive(:resource_form_for).and_wrap_original do |original, resource, admin_set_id| # rubocop:disable RSpec/AnyInstance
          original.call(resource.class.new(resource.attributes), admin_set_id)
        end
        work.permission_manager.edit_groups = ['editors']
        work.permission_manager.acl.save

        expect(import('visibility' => 'open')).to have_attributes(edit_groups: include('editors'), visibility: 'open')
      end

      context 'when the file set has the source identifier property but its form has no field for it' do
        before do
          stub_const('IdentifiedFileSet', Class.new(Hyrax::FileSet) { attribute :bulkrax_identifier, Valkyrie::Types::String })
          stub_const('IdentifiedFileSetForm', Class.new(Hyrax::Forms::FileSetForm))
          allow(Bulkrax).to receive(:file_model_class).and_return(IdentifiedFileSet)
        end

        it 'keeps the source identifier, so a later import can find the file set' do
          build_factory(klass: IdentifiedFileSet, 'bulkrax_identifier' => ['fs-1']).send(:create)

          expect(Hyrax.query_service.find_all_of_model(model: IdentifiedFileSet).map(&:bulkrax_identifier)).to eq ['fs-1']
        end
      end

      it "keeps the row's values for file set properties that Hyrax's file set form leaves out" do
        rights = ['http://rightsstatements.org/vocab/InC/1.0/']
        file_set = import('rights_statement' => rights, 'resource_type' => ['Image'], 'abstract' => ['An abstract'])

        expect(file_set).to have_attributes(rights_statement: rights, resource_type: ['Image'], abstract: ['An abstract'])
      end

      it "takes no repository id from the row's id column" do
        expect(import('id' => 'id-from-the-csv').id.to_s).not_to eq 'id-from-the-csv'
      end

      it 'keeps its source identifier among its alternate ids' do
        expect(import.alternate_ids.map(&:to_s)).to eq ['fs-1']
      end

      context 'without a visibility on the row' do
        it "takes its work's visibility when the visibility cell is blank" do
          save_work_with(visibility: 'open')

          expect(import('visibility' => '').visibility).to eq 'open'
        end

        it "takes its work's visibility when the row has no visibility column" do
          save_work_with(visibility: 'open')

          expect(import.visibility).to eq 'open'
        end

        it "takes the embargo its work has once locked, not when the row was read" do
          save_work_with(visibility: 'open')
          read_before_the_embargo = reloaded(work)
          save_work_with(embargo: Hyrax::Embargo.new(embargo_release_date: release_date, visibility_during_embargo: 'restricted',
                                                     visibility_after_embargo: 'open'))
          factory = build_factory
          allow(factory).to receive(:find_record).and_return([nil, read_before_the_embargo])

          factory.send(:create)

          expect(file_sets.last.embargo).to have_attributes(visibility_after_embargo: 'open')
        end

        it "takes its work's embargo" do
          save_work_with(embargo: Hyrax::Embargo.new(embargo_release_date: release_date, visibility_during_embargo: 'restricted',
                                                     visibility_after_embargo: 'open'))
          file_set = import

          expect(file_set.visibility).to eq 'restricted'
          expect(file_set.embargo).to have_attributes(visibility_after_embargo: 'open')
        end
      end

      context 'when the row runs again after stopping before its file set was attached' do
        let(:file_set) do
          Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'], creator: [user.user_key], depositor: user.user_key))
        end

        def run_again(saved, update_files: false, **row)
          build_factory(**row).tap do |factory|
            factory.instance_variable_set(:@object, saved)
            factory.update_files = update_files
            yield factory if block_given?
            factory.send(:update)
          end
        end

        it 'attaches the file set to its work' do
          run_again(file_set)

          expect(reloaded(work).member_ids).to eq [file_set.id]
        end

        it "ingests the row's file, which the file set never got" do
          expect { run_again(file_set) }.to have_enqueued_job(ValkyrieIngestJob)
        end

        it "gives the file set its work's visibility" do
          save_work_with(visibility: 'open')
          run_again(file_set)

          expect(reloaded(file_set).visibility).to eq 'open'
        end

        it 'fails the row when another work holds the file set, and moves nothing' do
          other = WorkResource.new(title: ['other'], member_ids: [file_set.id])
          other = Hyrax.persister.save(resource: other)

          expect { run_again(file_set) }.to raise_error(StandardError, /belongs to #{other.id}.*can't belong to more than one work/)
          expect(reloaded(work).member_ids).to be_empty
          expect(reloaded(other).member_ids).to eq [file_set.id]
        end

        context 'when another work holds the file set' do
          before { Hyrax.persister.save(resource: WorkResource.new(title: ['other'], member_ids: [file_set.id])) }

          it "fails the row before changing the file set's metadata" do
            expect { run_again(file_set, 'title' => ['changed']) }.to raise_error(StandardError, /can't belong to more than one work/)
            expect(reloaded(file_set).title).to eq ['first']
          end

          it "fails the row before downloading a replacement for the file set's file" do
            remote_file = { 'url' => 'https://example.com/remote.png', 'file_name' => 'remote.png' }
            factory = nil

            expect do
              run_again(file_set, update_files: true, 'file' => [], 'remote_files' => [remote_file]) do |f|
                factory = f
                allow(f).to receive(:download_file)
              end
            end.to raise_error(StandardError, /can't belong to more than one work/)
            expect(factory).not_to have_received(:download_file)
          end
        end

        it 'attaches nothing when the row names no parent' do
          run_again(file_set, 'parents' => [])

          expect(reloaded(work).member_ids).to be_empty
        end

        it 'leaves a file set its work already holds as it is' do
          attached = import

          expect { run_again(attached) }.not_to have_enqueued_job(ValkyrieIngestJob)
          expect(reloaded(work).member_ids).to eq [attached.id]
        end

        it "ingests the row's remote file, which the file set never got" do
          remote_file = { 'url' => 'https://example.com/remote.png', 'file_name' => 'remote.png' }
          download = Tempfile.new(['remote', '.png'], binmode: true).tap { |f| f.write(File.binread(fixture_path)) && f.close }

          expect do
            run_again(file_set, 'file' => [], 'remote_files' => [remote_file]) do |factory|
              allow(factory).to receive(:download_file).and_return(download.path)
            end
          end.to have_enqueued_job(ValkyrieIngestJob)
          expect(reloaded(work).member_ids).to eq [file_set.id]
        end

        it "ingests the row's thumbnail url when that is its only file" do
          thumbnail_url = { 'url' => 'https://example.com/thumbnail.png', 'file_name' => 'thumbnail.png' }
          download = Tempfile.new(['thumbnail', '.png'], binmode: true).tap { |f| f.write(File.binread(fixture_path)) && f.close }

          expect do
            run_again(file_set, 'file' => [], 'thumbnail_url' => thumbnail_url) do |factory|
              allow(factory).to receive(:download_file).and_return(download.path)
            end
          end.to have_enqueued_job(ValkyrieIngestJob)
        end

        it 'attaches nothing more when another run of the row attached the file set while this one waited for the lock' do
          expect do
            run_again(file_set) do |factory|
              allow(factory).to receive(:acquire_lock_for).and_wrap_original do |original, *args, &block|
                described_class.add_child_to_parent_work(parent: work, child: file_set)
                original.call(*args, &block)
              end
            end
          end.not_to have_enqueued_job(ValkyrieIngestJob)
          expect(reloaded(work).member_ids).to eq [file_set.id]
        end

        it "removes the file it prepared when another run of the row attached the file set while this one waited for the lock" do
          expect do
            run_again(file_set) do |factory|
              allow(factory).to receive(:acquire_lock_for).and_wrap_original do |original, *args, &block|
                described_class.add_child_to_parent_work(parent: work, child: file_set)
                original.call(*args, &block)
              end
            end
          end.not_to change(Hyrax::UploadedFile, :count)
        end

        it "prepares the file before locking its work, as a download can outlast the lock" do
          prepared = false
          run_again(file_set) do |factory|
            allow(factory).to receive(:prep_fileset_content).and_wrap_original { |original, *args| original.call(*args).tap { prepared = true } }
            allow(factory).to receive(:acquire_lock_for).and_wrap_original do |original, *args, &block|
              expect(prepared).to be true
              original.call(*args, &block)
            end
          end
        end

        it 'makes one upload of the file when the run updates files' do
          expect { run_again(file_set, update_files: true) }.to change(Hyrax::UploadedFile, :count).by(1)
        end

        context 'when the file set already has its file' do
          let(:with_original) do
            original = Hyrax.persister.save(resource: Hyrax::FileMetadata.new(file_set_id: file_set.id, pcdm_use: [Hyrax::FileMetadata::Use::ORIGINAL_FILE]))
            file_set.file_ids = [original.id]
            Hyrax.persister.save(resource: file_set)
          end

          it 'attaches the file set without uploading the file again' do
            expect { run_again(with_original) }.not_to have_enqueued_job(ValkyrieIngestJob)
            expect(reloaded(work).member_ids).to eq [file_set.id]
          end
        end

        it "keeps the row's own visibility" do
          save_work_with(visibility: 'open')
          run_again(file_set, 'visibility' => 'restricted')

          expect(reloaded(file_set).visibility).to eq 'restricted'
        end

        it "takes its work's embargo" do
          save_work_with(embargo: Hyrax::Embargo.new(embargo_release_date: release_date, visibility_during_embargo: 'restricted',
                                                     visibility_after_embargo: 'open'))
          run_again(file_set)

          expect(reloaded(file_set).visibility).to eq 'restricted'
          expect(reloaded(file_set).embargo).to have_attributes(visibility_after_embargo: 'open')
        end

        it "takes its work's lease" do
          work.lease = Hyrax.persister.save(resource: Hyrax::Lease.new(lease_expiration_date: release_date, visibility_during_lease: 'open',
                                                                       visibility_after_lease: 'restricted'))
          Hyrax::LeaseManager.apply_lease_for(resource: work)
          work.permission_manager.acl.save
          Hyrax.persister.save(resource: work)
          run_again(file_set)

          expect(reloaded(file_set).visibility).to eq 'open'
          expect(reloaded(file_set).lease).to have_attributes(visibility_after_lease: 'restricted')
        end
      end
    end

    describe 'updating a work whose row lists files, in a run that updates files' do
      include_context 'with the Valkyrie memory adapter'

      let(:user) { create(:user) }
      let(:dir) { Dir.mktmpdir }
      let!(:file_set_a) { file_set_with_original('a.png') }
      let!(:file_set_b) { file_set_with_original('b.png') }
      let!(:work) do
        Hyrax.persister.save(resource: WorkResource.new(title: ['work'], depositor: user.user_key, member_ids: [file_set_a.id, file_set_b.id]))
      end
      let(:replaced) { [] }
      let(:remote_url) { 'https://example.com/files/b.png' }

      before do
        # Hyrax's lock manager needs Redis
        allow_any_instance_of(Hyrax::LockManager).to receive(:lock).and_yield # rubocop:disable RSpec/AnyInstance
      end

      after { FileUtils.rm_rf(dir) }

      def file_set_with_original(name)
        file_set = Hyrax.persister.save(resource: Hyrax::FileSet.new(title: [name]))
        original = Hyrax.persister.save(resource: Hyrax::FileMetadata.new(file_set_id: file_set.id, original_filename: name,
                                                                          pcdm_use: [Hyrax::FileMetadata::Use::ORIGINAL_FILE]))
        file_set.file_ids = [original.id]
        Hyrax.persister.save(resource: file_set)
      end

      def new_file(name, folder: '.', content: "new #{name}")
        FileUtils.mkdir_p(File.join(dir, folder))
        File.join(dir, folder, name).tap { |path| File.write(path, content) }
      end

      def build_factory(update_files: true, stub_replacement: true, **row)
        attributes = { 'title' => ['work'] }.merge(row)
        described_class.new(attributes: attributes, source_identifier_value: 'work-1', work_identifier: :bulkrax_identifier,
                            work_identifier_search_field: 'bulkrax_identifier_tesim', user: user, klass: WorkResource).tap do |factory|
          factory.instance_variable_set(:@object, work)
          factory.update_files = update_files
          next unless stub_replacement
          allow(factory).to receive(:replace_original_file) do |file_set, path, name|
            replaced << [file_set.id, name, File.read(path)]
            file_set
          end
        end
      end

      def update_work(**row)
        build_factory(**row).tap { |factory| factory.send(:update) }
      end

      def reloaded(resource)
        Hyrax.query_service.find_by(id: resource.id)
      end

      it "replaces each same-named file set's file, in whatever order the row lists them, without adding file sets" do
        expect { update_work('file' => [new_file('b.png'), new_file('a.png')]) }.not_to change(Hyrax::UploadedFile, :count)

        expect(replaced).to eq [[file_set_b.id, 'b.png', 'new b.png'], [file_set_a.id, 'a.png', 'new a.png']]
        expect(reloaded(work).member_ids).to eq [file_set_a.id, file_set_b.id]
      end

      it "adds a file the work has no file set for, leaving the file sets the row doesn't list" do
        expect { update_work('file' => [new_file('c.png')]) }.to change(Hyrax::UploadedFile, :count).by(1)

        expect(replaced).to be_empty
        expect(reloaded(work).member_ids).to include(file_set_a.id, file_set_b.id)
      end

      it 'replaces a file set once when the row names its file twice, and adds the other copy' do
        expect { update_work('file' => [new_file('a.png', folder: 'first'), new_file('a.png', folder: 'second')]) }
          .to change(Hyrax::UploadedFile, :count).by(1)

        expect(replaced).to eq [[file_set_a.id, 'a.png', 'new a.png']]
      end

      it 'replaces a file set once when the row names the same path twice, and adds the other copy' do
        path = new_file('a.png')

        expect { update_work('file' => [path, path]) }.to change(Hyrax::UploadedFile, :count).by(1)
        expect(replaced).to eq [[file_set_a.id, 'a.png', 'new a.png']]
      end

      it 'matches a file whose name the upload stored with its spaces and punctuation replaced, and stores the new file the same way' do
        file_set_c = file_set_with_original('My_Photo__1_.png')
        Hyrax.persister.save(resource: work.tap { |w| w.member_ids += [file_set_c.id] })

        expect { update_work('file' => [new_file('My Photo (1).png')]) }.not_to change(Hyrax::UploadedFile, :count)
        expect(replaced).to eq [[file_set_c.id, 'My_Photo__1_.png', 'new My Photo (1).png']]
      end

      it 'matches a file whose stored name kept its spaces and punctuation' do
        file_set_c = file_set_with_original('My Photo (1).png')
        Hyrax.persister.save(resource: work.tap { |w| w.member_ids += [file_set_c.id] })

        expect { update_work('file' => [new_file('My Photo (1).png')]) }.not_to change(Hyrax::UploadedFile, :count)
        expect(replaced).to eq [[file_set_c.id, 'My_Photo__1_.png', 'new My Photo (1).png']]
      end

      it "leaves the work's files as they were when the row's metadata is invalid" do
        expect { update_work('file' => [new_file('a.png')], 'based_near' => ['not-a-uri']) }.to raise_error(/based_near/)
        expect(replaced).to be_empty
      end

      it "leaves the work's files as they were when the work's update fails" do
        factory = build_factory('file' => [new_file('a.png')])
        allow(factory).to receive(:perform_transaction_for).and_raise(StandardError, 'update failed')

        expect { factory.send(:update) }.to raise_error('update failed')
        expect(replaced).to be_empty
      end

      it "leaves the work's files as they were when one of the row's remote files fails to download" do
        factory = build_factory('file' => [new_file('a.png')], 'remote_files' => [{ 'url' => remote_url, 'file_name' => 'b.png' }])
        allow(factory).to receive(:download_file).with(remote_url).and_raise(StandardError, 'download failed')

        expect { factory.send(:update) }.to raise_error('download failed')
        expect(replaced).to be_empty
      end

      it "replaces a same-named file set's file with a remote file, downloading only that one" do
        factory = build_factory('file' => [], 'remote_files' => [{ 'url' => remote_url, 'file_name' => 'b.png' }])
        allow(factory).to receive(:download_file).with(remote_url).and_return(new_file('b.png'))

        expect { factory.send(:update) }.not_to change(Hyrax::UploadedFile, :count)
        expect(replaced).to eq [[file_set_b.id, 'b.png', 'new b.png']]
      end

      it "gives a remote file listed after a replaced file its own name and url" do
        remote_file = { 'url' => 'https://example.com/files/c.png', 'file_name' => 'c.png' }
        factory = build_factory('file' => [new_file('a.png')], 'remote_files' => [remote_file])
        allow(factory).to receive(:download_file).and_return(new_file('c.png'))
        file_set_params = nil
        allow(factory).to receive(:prep_fileset_content).and_wrap_original do |original, *args|
          original.call(*args).tap { |_uploads, params| file_set_params = params }
        end

        factory.send(:update)

        expect(file_set_params).to contain_exactly(hash_including(filename: 'c.png', 'import_url' => remote_file['url']))
      end

      context 'with a thumbnail url' do
        let(:thumbnail_url) { 'https://example.com/thumbs/b.png' }

        it 'adds no thumbnail in a run that updates only metadata' do
          factory = build_factory(update_files: false, 'thumbnail_url' => { 'url' => thumbnail_url, 'file_name' => 'b.png' })
          allow(factory).to receive(:download_file)

          expect { factory.send(:update) }.not_to change(Hyrax::UploadedFile, :count)
          expect(factory).not_to have_received(:download_file)
        end

        it "replaces a same-named file set's file with the thumbnail instead of adding one" do
          factory = build_factory('thumbnail_url' => { 'url' => thumbnail_url, 'file_name' => 'b.png' })
          allow(factory).to receive(:download_file).with(thumbnail_url).and_return(new_file('b.png'))

          expect { factory.send(:update) }.not_to change(Hyrax::UploadedFile, :count)
          expect(replaced).to eq [[file_set_b.id, 'b.png', 'new b.png']]
        end

        it "adds a thumbnail the work has no file set for, keeping the thumbnail's own settings" do
          factory = build_factory('thumbnail_url' => { 'url' => 'https://example.com/thumbs/c.png', 'file_name' => 'c.png', 'default_thumbnail' => 'true' })
          allow(factory).to receive(:download_file).and_return(new_file('c.png'))
          file_set_params = nil
          allow(factory).to receive(:prep_fileset_content).and_wrap_original do |original, *args|
            original.call(*args).tap { |_uploads, params| file_set_params = params }
          end

          expect { factory.send(:update) }.to change(Hyrax::UploadedFile, :count).by(1)
          expect(file_set_params).to contain_exactly(hash_including(filename: 'c.png', 'default_thumbnail' => 'true'))
        end

        it "names a thumbnail given as a plain url after the url, without requesting it to find a name" do
          factory = build_factory('thumbnail_url' => thumbnail_url)
          allow(factory).to receive(:download_file).with(thumbnail_url).and_return(new_file('b.png'))
          allow(Faraday).to receive(:head)

          factory.send(:update)

          expect(replaced).to eq [[file_set_b.id, 'b.png', 'new b.png']]
          expect(Faraday).not_to have_received(:head)
        end

        it "names a plain url thumbnail without its query or fragment, downloading the whole url" do
          signed_url = "#{thumbnail_url}?token=first#top"
          factory = build_factory('thumbnail_url' => signed_url)
          allow(factory).to receive(:download_file).with(signed_url).and_return(new_file('b.png'))

          factory.send(:update)

          expect(replaced).to eq [[file_set_b.id, 'b.png', 'new b.png']]
        end

        it "skips a thumbnail whose url isn't an absolute URL, as it does a remote file" do
          factory = build_factory('thumbnail_url' => { 'url' => '/tmp/c.png', 'file_name' => 'c.png' })
          allow(factory).to receive(:download_file)

          expect { factory.send(:update) }.not_to change(Hyrax::UploadedFile, :count)
          expect(factory).not_to have_received(:download_file)
        end
      end

      it "raises rather than pair uploads with the wrong files when a replaced path isn't among the row's files" do
        factory = build_factory('file' => [new_file('a.png')])
        allow(factory.file_set_factory_inner_workings).to receive(:replaced_paths).and_return(['/elsewhere/a.png'])

        expect { factory.send(:prep_fileset_content, {}) }.to raise_error(StandardError, %r{/elsewhere/a.png was replaced but isn't among the row's files})
      end

      context 'with files in disk storage' do
        let(:storage_dir) { Dir.mktmpdir }
        let(:storage) { Valkyrie::Storage::Disk.new(base_path: storage_dir) }
        let!(:file_set_a) { stored_file_set('a.png') }
        let!(:file_set_b) { stored_file_set('My Photo (1).png') }

        before do
          Valkyrie::StorageAdapter.register(storage, :bulkrax_spec_disk)
          allow(Hyrax).to receive(:storage_adapter).and_return(storage)
          allow(Hyrax.index_adapter).to receive(:save)
        end

        after do
          Valkyrie::StorageAdapter.unregister(:bulkrax_spec_disk)
          FileUtils.rm_rf(storage_dir)
        end

        def stored_file_set(name)
          file_set = Hyrax.persister.save(resource: Hyrax::FileSet.new(title: [name]))
          File.open(new_file(name, folder: 'old', content: "old #{name}")) do |io|
            Hyrax::ValkyrieUpload.file(io: io, filename: name, file_set: file_set, user: user, storage_adapter: storage)
          end
          reloaded(file_set)
        end

        def stored_originals(file_set)
          Hyrax.custom_queries.find_many_file_metadata_by_use(resource: reloaded(file_set), use: Hyrax::FileMetadata::Use::ORIGINAL_FILE).to_a
        end

        def stored_bytes(file_metadata)
          storage.find_by(id: file_metadata.file_identifier).read
        end

        it "replaces the file set's file where storage keeps the new file in the old file's place" do
          update_work(stub_replacement: false, 'file' => [new_file('a.png')])

          originals = stored_originals(file_set_a)
          expect(originals.map(&:original_filename)).to eq ['a.png']
          expect(stored_bytes(originals.first)).to eq 'new a.png'
          expect(reloaded(work).member_ids).to eq [file_set_a.id, file_set_b.id]
        end

        it "replaces the file set's file and deletes the old file where the new one is stored elsewhere" do
          old_identifier = stored_originals(file_set_b).first.file_identifier

          update_work(stub_replacement: false, 'file' => [new_file('My Photo (1).png')])

          originals = stored_originals(file_set_b)
          expect(originals.map(&:original_filename)).to eq ['My_Photo__1_.png']
          expect(stored_bytes(originals.first)).to eq 'new My Photo (1).png'
          expect { storage.find_by(id: old_identifier) }.to raise_error(Valkyrie::StorageAdapter::FileNotFound)
        end

        it 'deletes the old file without a transaction for it, as on Hyrax 4' do
          allow(described_class.transactions).to receive(:key?).and_call_original
          allow(described_class.transactions).to receive(:key?).with('file_metadata.destroy').and_return(false)
          old_original = stored_originals(file_set_b).first

          update_work(stub_replacement: false, 'file' => [new_file('My Photo (1).png')])

          expect(stored_originals(file_set_b).map(&:original_filename)).to eq ['My_Photo__1_.png']
          expect { storage.find_by(id: old_original.file_identifier) }.to raise_error(Valkyrie::StorageAdapter::FileNotFound)
          expect { Hyrax.query_service.find_by(id: old_original.id) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end
      end
    end

    describe '.add_child_to_parent_work' do
      include_context 'with the Valkyrie memory adapter'

      let(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['parent'])) }
      let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
      let(:other_file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['other'])) }

      it 'returns the work as saved, not the copy passed in, when the child is already a member' do
        stale = work.class.new(work.attributes)
        saved = Hyrax.persister.save(resource: work.tap { |w| w.member_ids = [file_set.id, other_file_set.id] })

        expect(described_class.add_child_to_parent_work(parent: stale, child: file_set).member_ids).to eq saved.member_ids
      end

      it 'makes a file set the representative and thumbnail of a work that has none' do
        expect(described_class.add_child_to_parent_work(parent: work, child: file_set))
          .to have_attributes(member_ids: [file_set.id], representative_id: file_set.id, thumbnail_id: file_set.id)
      end

      it "keeps the work's representative and thumbnail" do
        described_class.add_child_to_parent_work(parent: work, child: file_set)

        expect(described_class.add_child_to_parent_work(parent: work, child: other_file_set))
          .to have_attributes(member_ids: [file_set.id, other_file_set.id], representative_id: file_set.id, thumbnail_id: file_set.id)
      end

      it 'does not make a child work the representative or thumbnail' do
        child_work = Hyrax.persister.save(resource: WorkResource.new(title: ['child']))

        expect(described_class.add_child_to_parent_work(parent: work, child: child_work))
          .to have_attributes(member_ids: [child_work.id], representative_id: nil, thumbnail_id: nil)
      end
    end

    describe '#update_file_set' do
      let(:orig_file_set) do
        double(FileSet, bulkrax_identifier: 'fs-123', title: ["Custom File Set Title"], id: 'some-long-identifier')
      end
      let(:valkyrie_object_factory) do
        described_class.new(
          attributes: {},
          source_identifier_value: 'fs-123',
          work_identifier: :bulkrax_identifier,
          work_identifier_search_field: "bulkrax_identifier_tesim",
          related_parents_parsed_mapping: "parents",
          importer_run_id: importer_run.id
        )
      end
      let(:importer_run) { FactoryBot.create(:bulkrax_importer_run) }
      before do
        stub_request(:head, %r{http://localhost:8986/rest/test.*}).to_return(status: 200, body: "", headers: {})
        stub_request(:get, %r{http://localhost:8986/rest/test.*}).to_return(status: 200, body: "", headers: {})
        allow(valkyrie_object_factory).to receive(:assign_attributes_form_leaves_out)
      end
      it 'creates transactions for the file_set object' do
        allow(valkyrie_object_factory).to receive(:object).and_return(orig_file_set)
        expect(valkyrie_object_factory).to receive(:perform_transaction_for).with(object: satisfy { |data| data.id == 'some-long-identifier' }, attrs: {}).once

        valkyrie_object_factory.send(:update_file_set, {})
      end

      context 'with a remote file' do
        let(:remote_file) { { url: 'https://example.com/new.jpg', file_name: 'new.jpg' } }
        let(:path) { Rails.root.join('tmp', 'new.jpg').to_s }
        let(:use) { ::Valkyrie::Vocab::PCDMUse }
        let(:previous) { double('FileMetadata', id: 'old-original', checksum: ['0' * 32], file_identifier: 'disk://old.jpg', pcdm_use: [use.OriginalFile]) }
        let(:thumbnail) { double('FileMetadata', id: 'old-thumbnail', file_identifier: 'disk://thumbnail.jpeg', pcdm_use: [use.ThumbnailImage]) }
        let(:service_file) { double('FileMetadata', id: 'old-mp4', file_identifier: 'disk://old.mp4', pcdm_use: [use.ServiceFile]) }
        let(:transcript) { double('FileMetadata', id: 'transcript', file_identifier: 'disk://transcript.txt', pcdm_use: [use.Transcript]) }
        let(:new_original) { double('FileMetadata', id: 'new-original', file_identifier: 'disk://new.jpg') }
        let(:file_set) { double('FileSet', id: 'fs-id', original_file: previous, file_ids: %w[old-original old-thumbnail old-mp4 transcript]) }
        let(:uploaded) { double('FileSet', id: 'fs-id', file_ids: %w[old-original old-thumbnail old-mp4 transcript new-original]) }
        let(:custom_queries) { double('custom_queries') }
        let(:derivatives) { double('FileSetDerivativesService', cleanup_derivatives: true) }
        let(:destroy_transaction) { double('transaction') }
        let(:originals) { [previous, new_original] }

        before do
          File.write(path, 'new bytes')
          allow(valkyrie_object_factory).to receive(:object).and_return(orig_file_set)
          allow(valkyrie_object_factory).to receive(:perform_transaction_for).and_return(file_set)
          allow(valkyrie_object_factory).to receive(:download_file).with(remote_file[:url]).and_return(path)
          allow(valkyrie_object_factory).to receive(:transactions).and_return('file_metadata.destroy' => destroy_transaction)
          allow(Hyrax).to receive(:custom_queries).and_return(custom_queries)
          allow(custom_queries).to receive(:find_files).with(file_set: file_set).and_return([previous, thumbnail, service_file, transcript])
          allow(custom_queries).to receive(:find_files).with(file_set: uploaded).and_return([transcript, new_original])
          allow(custom_queries).to receive(:find_many_file_metadata_by_use) { originals }
          allow(Hyrax::FileSetDerivativesService).to receive(:new).with(file_set).and_return(derivatives)
          allow(Hyrax::ValkyrieUpload).to receive(:file)
          allow(Hyrax.query_service).to receive(:find_by).with(id: 'fs-id').and_return(uploaded)
          allow(uploaded).to receive(:file_ids=)
          allow(Hyrax.persister).to receive(:save).with(resource: uploaded).and_return(uploaded)
          allow(destroy_transaction).to receive(:call) { |file| Dry::Monads::Success(file) }
          allow(Hyrax.index_adapter).to receive(:save)
          allow(Hyrax.persister).to receive(:delete)
          allow(Hyrax.publisher).to receive(:publish)
        end

        after { FileUtils.rm_f(path) }

        it 'uploads the remote file as the new original' do
          valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file])

          expect(Hyrax::ValkyrieUpload).to have_received(:file).with(hash_including(filename: 'new.jpg', file_set: file_set))
        end

        it "clears the old file's derivatives before the upload" do
          valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file])

          expect(derivatives).to have_received(:cleanup_derivatives).ordered
          expect(Hyrax::ValkyrieUpload).to have_received(:file).ordered
        end

        it "fails a row whose download fails before saving the file set's metadata" do
          allow(valkyrie_object_factory).to receive(:download_file).and_raise('Failed to download file')

          expect { valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file]) }.to raise_error('Failed to download file')
          expect(valkyrie_object_factory).not_to have_received(:perform_transaction_for)
        end

        it 'detaches the old original and its derivative records, keeping the new original and other files' do
          valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file])

          expect(uploaded).to have_received(:file_ids=).with(%w[transcript new-original])
          expect(destroy_transaction).to have_received(:call).with(previous)
          expect(destroy_transaction).to have_received(:call).with(thumbnail)
          expect(destroy_transaction).to have_received(:call).with(service_file)
          expect(destroy_transaction).not_to have_received(:call).with(transcript)
          expect(Hyrax.index_adapter).to have_received(:save).with(resource: uploaded)
        end

        context 'when storage keeps the new file at the old path' do
          let(:new_original) { double('FileMetadata', id: 'new-original', file_identifier: 'disk://old.jpg') }

          it "deletes the old original's record but not the bytes, which are now the new file" do
            valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file])

            expect(destroy_transaction).not_to have_received(:call).with(previous)
            expect(Hyrax.persister).to have_received(:delete).with(resource: previous)
            expect(Hyrax.publisher).to have_received(:publish).with('file.metadata.deleted', metadata: previous)
          end
        end

        context 'when storage keeps versions' do
          let(:originals) { [previous] }

          it 'keeps the original, now holding the new version, and detaches its derivatives' do
            valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file])

            expect(uploaded).to have_received(:file_ids=).with(%w[old-original transcript new-original])
            expect(destroy_transaction).not_to have_received(:call).with(previous)
            expect(destroy_transaction).to have_received(:call).with(thumbnail)
          end
        end

        { 'MD5' => Digest::MD5, 'SHA1' => Digest::SHA1 }.each do |name, digest|
          it "leaves the file set alone when the remote file matches its original's #{name}" do
            allow(previous).to receive(:checksum).and_return([digest.hexdigest('new bytes')])

            expect(valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file])).to eq file_set
            expect(derivatives).not_to have_received(:cleanup_derivatives)
            expect(Hyrax::ValkyrieUpload).not_to have_received(:file)
          end
        end

        it 'fails a row with more than one remote file before changing anything' do
          expect { valkyrie_object_factory.send(:update_file_set, remote_files: [remote_file, remote_file]) }
            .to raise_error(StandardError, 'fs-123 lists 2 remote files; a file set takes one')
          expect(valkyrie_object_factory).not_to have_received(:perform_transaction_for)
        end
      end
    end

    describe 'FileFactoryInnerWorkings#new_remote_files' do
      let(:file_set) { Hyrax::FileSet.new }
      let(:object_factory) do
        instance_double(described_class, object: file_set, klass: Hyrax::FileSet, attributes: { remote_files: ['https://example.com/new.jpg', 'not a url'] })
      end

      before do
        allow(Bulkrax).to receive(:file_model_class).and_return(Hyrax::FileSet)
        allow(Bulkrax::Importer).to receive(:safe_uri_filename) { |url| File.basename(url) }
      end

      it "keeps a file set's valid remote files without comparing an import_url" do
        inner = described_class::FileFactoryInnerWorkings.new(object_factory: object_factory)

        expect(inner.new_remote_files.map { |file| file[:url] }).to eq ['https://example.com/new.jpg']
      end
    end

    describe 'updating a file set row with a thumbnail url' do
      let(:thumbnail_url) { { 'url' => 'https://example.com/thumbs/new.png', 'file_name' => 'new.png' } }

      before { allow(Bulkrax).to receive(:file_model_class).and_return(Hyrax::FileSet) }

      def attributes_for_update(update_files:)
        factory = described_class.new(attributes: { 'thumbnail_url' => thumbnail_url }, source_identifier_value: 'fs-1', work_identifier: :bulkrax_identifier,
                                      work_identifier_search_field: 'bulkrax_identifier_tesim', klass: Hyrax::FileSet, update_files: update_files)
        factory.instance_variable_set(:@object, Hyrax::FileSet.new)
        factory.send(:transform_attributes, update: true)
      end

      it "gives the thumbnail to the file set as its remote file in a run that updates files" do
        expect(attributes_for_update(update_files: true)[:remote_files]).to contain_exactly(hash_including('url' => thumbnail_url['url'], 'file_name' => 'new.png'))
      end

      it 'leaves the file set its file in a run that updates only metadata' do
        expect(attributes_for_update(update_files: false)).not_to have_key(:remote_files)
      end
    end

    describe '#destroy_existing_files' do
      let(:valkyrie_object_factory) do
        described_class.new(
          attributes: {},
          source_identifier_value: 'fs-123',
          work_identifier: :bulkrax_identifier,
          work_identifier_search_field: "bulkrax_identifier_tesim",
          related_parents_parsed_mapping: "parents",
          importer_run_id: importer_run.id
        )
      end
      let(:importer_run) { FactoryBot.create(:bulkrax_importer_run) }
      let(:object) { double('work', id: 'wk-1') }
      let(:custom_queries) { double('custom_queries') }

      before { allow(Hyrax).to receive(:custom_queries).and_return(custom_queries) }

      it 'handles a lazy enumerator of file sets without raising' do
        allow(custom_queries).to receive(:find_child_file_sets).with(resource: object).and_return([].lazy)

        expect { valkyrie_object_factory.send(:destroy_existing_files, object: object) }.not_to raise_error
      end

      context 'when the work has file sets' do
        let(:file_sets) { [double('file_set', id: 'fs-1'), double('file_set', id: 'fs-2')] }
        let(:other_member_id) { 'wk-child' }
        let(:object) do
          Struct.new(:id, :member_ids, :rendering_ids, :representative_id, :thumbnail_id)
                .new('wk-1', ['fs-1', other_member_id, 'fs-2'], ['fs-1'], 'fs-1', 'fs-1')
        end
        let(:destroy_transaction) { double('file_set.destroy') }
        let(:processing_log) { [] }

        before do
          loaded_file_sets = file_sets.lazy.map do |fs|
            processing_log << [:load, fs.id]
            fs
          end
          allow(custom_queries).to receive(:find_child_file_sets).with(resource: object).and_return(loaded_file_sets)
          allow(valkyrie_object_factory).to receive(:transactions).and_return('file_set.destroy' => destroy_transaction)
          allow(destroy_transaction).to receive(:with_step_args).and_return(destroy_transaction)
          allow(destroy_transaction).to receive(:call) do |fs|
            processing_log << [:destroy, fs.id]
            double('result', value!: fs)
          end
        end

        it 'loads each file set once and destroys it before loading the next' do
          valkyrie_object_factory.send(:destroy_existing_files, object: object)

          expect(processing_log).to eq([[:load, 'fs-1'], [:destroy, 'fs-1'], [:load, 'fs-2'], [:destroy, 'fs-2']])
        end

        it 'destroys each file set and removes them from the work' do
          valkyrie_object_factory.send(:destroy_existing_files, object: object)

          expect(destroy_transaction).to have_received(:call).with(file_sets[0])
          expect(destroy_transaction).to have_received(:call).with(file_sets[1])
          expect(object.member_ids).to eq([other_member_id])
          expect(object).to have_attributes(rendering_ids: [], representative_id: nil, thumbnail_id: nil)
        end
      end
    end

    describe 'Hyrax-dependent methods' do
      context 'with Hyrax available' do
        describe '#solr_name' do
          it 'passes the method to Hyrax' do
            allow(Hyrax).to receive_message_chain(:config, :index_field_mapper, :solr_name).with('anything')
            described_class.solr_name('anything')
            expect(Hyrax.config.index_field_mapper).to have_received(:solr_name).with('anything')
          end
        end
        describe '#publish' do
          it 'passes the method to Hyrax' do
            publisher_double = double("Hyrax::Publisher")
            allow(Hyrax).to receive(:publisher).and_return(publisher_double)
            allow(publisher_double).to receive(:publish)
            described_class.publish(event: 'something')
            expect(Hyrax.publisher).to have_received(:publish).with("something", any_args)
          end
        end
        describe '#query' do
          it 'passes the method to Hyrax' do
            allow(Hyrax::SolrService).to receive(:query).with('anything', any_args)
            ValkyrieObjectFactory.query('anything')
            expect(Hyrax::SolrService).to have_received(:query).with('anything', any_args)
          end
        end
        describe '#save!' do
          context 'without a returned object' do
            it 'raises an error' do
              our_mock = double(Object, { id: 123 })
              allow(Hyrax.persister).to receive(:save).with(resource: our_mock).and_return(nil)
              expect do
                described_class.save!(resource: our_mock, user: create(:user))
              end.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
            end
          end
        end
      end
      context 'with no Hyrax available' do
        around do |example|
          # Store original state
          had_constant = defined?(Hyrax)
          original_value = Hyrax if had_constant
          # Remove for test
          Object.send(:remove_const, :Hyrax) if had_constant
          example.run
          # Restore
          Object.const_set(:Hyrax, original_value) if had_constant
        end
        describe '#solr_name' do
          it 'raises an error' do
            expect do
              described_class.solr_name('anything')
            end.to raise_error(NotImplementedError)
          end
        end
        describe '#publish' do
          it 'raises an error' do
            expect do
              described_class.publish(event: 'anything')
            end.to raise_error(NotImplementedError)
          end
        end
        describe '#query' do
          it 'raises an error' do
            expect do
              described_class.query('anything')
            end.to raise_error(NotImplementedError)
          end
        end
        describe '#save!' do
          it 'just does a plain old save' do
            our_mock = double(Object)
            allow(our_mock).to receive(:save!)
            described_class.save!(resource: our_mock, user: create(:user))
            expect(our_mock).to have_received(:save!)
          end
        end
      end
    end

    describe '#delete' do
      include_context 'with the Valkyrie memory adapter'

      let(:user) { create(:user) }
      let(:locked_ids) { [] }

      # on_lock stands in for another job that saves the record just before this delete gets the lock
      def delete_record(record, on_lock: ->(_id) {})
        factory = described_class.new(attributes: {}, source_identifier_value: 'row-1', work_identifier: :bulkrax_identifier,
                                      work_identifier_search_field: 'bulkrax_identifier_tesim', user: user, klass: record.class)
        allow(factory).to receive(:find).and_return(record)
        allow(factory).to receive(:acquire_lock_for) do |id, &block|
          locked_ids << id
          on_lock.call(id)
          block.call
        end
        factory.delete(user)
      end

      # A copy, since the memory adapter hands out the stored record itself
      def retitle(id)
        record = Hyrax.query_service.find_by(id: id)
        Hyrax.persister.save(resource: record.class.new(record.attributes.merge(title: ['changed meanwhile'])))
      end

      def reloaded(resource)
        Hyrax.query_service.find_by(id: resource.id)
      end

      context "with a file set that is its work's thumbnail" do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
        let(:other_file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['other'])) }
        let!(:work) do
          Hyrax.persister.save(resource: WorkResource.new(title: ['parent'], member_ids: [file_set.id, other_file_set.id],
                                                          thumbnail_id: file_set.id, representative_id: file_set.id))
        end

        before do
          hide_const('Hyrax::LockedWorkSaver')
          delete_record(file_set, on_lock: ->(id) { retitle(id) })
        end

        it 'locks its work, and keeps a change another job saved to the work meanwhile' do
          expect(locked_ids).to eq [work.id.to_s]
          expect(reloaded(work).title).to eq ['changed meanwhile']
        end

        it 'deletes the file set' do
          expect { reloaded(file_set) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end

        it 'removes it from the work and clears the thumbnail and representative' do
          expect(reloaded(work)).to have_attributes(member_ids: [other_file_set.id], thumbnail_id: nil, representative_id: nil)
        end

        it 'publishes the updated work, so the work is reindexed' do
          expect(Hyrax.publisher).to have_received(:publish)
            .with('object.metadata.updated', hash_including(object: having_attributes(id: work.id, member_ids: [other_file_set.id])))
        end
      end

      context 'with a collection that has a member work' do
        let(:collection) { Hyrax.persister.save(resource: Hyrax::PcdmCollection.new(title: ['collection'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['member'], member_of_collection_ids: [collection.id])) }

        let!(:other_work) { Hyrax.persister.save(resource: WorkResource.new(title: ['other'], member_of_collection_ids: [collection.id])) }

        before { delete_record(collection, on_lock: ->(id) { retitle(id) }) }

        it 'locks each member work on its own, then the collection, and keeps a change another job saved to a member meanwhile' do
          expect(locked_ids).to contain_exactly(work.id.to_s, other_work.id.to_s, collection.id.to_s)
          expect(locked_ids.last).to eq collection.id.to_s
          expect([reloaded(work), reloaded(other_work)].map(&:title)).to all(eq ['changed meanwhile'])
        end

        it 'publishes each updated member work, so it is reindexed' do
          expect(Hyrax.publisher).to have_received(:publish)
            .with('object.metadata.updated', hash_including(object: having_attributes(id: work.id, member_of_collection_ids: [])))
        end

        it 'deletes the collection' do
          expect { reloaded(collection) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end

        it 'removes the collection from its member work' do
          expect(reloaded(work).member_of_collection_ids).to be_empty
        end
      end

      context 'with a collection whose member is deleted while the delete waits for its lock' do
        let(:collection) { Hyrax.persister.save(resource: Hyrax::PcdmCollection.new(title: ['collection'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['member'], member_of_collection_ids: [collection.id])) }

        before { delete_record(collection, on_lock: ->(_id) { Hyrax.persister.delete(resource: work) }) }

        it 'skips the member and deletes the collection' do
          expect { reloaded(collection) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end
      end

      context 'with a collection that has a child collection' do
        let(:collection) { Hyrax.persister.save(resource: Hyrax::PcdmCollection.new(title: ['collection'])) }
        let!(:child) { Hyrax.persister.save(resource: Hyrax::PcdmCollection.new(title: ['child'], member_of_collection_ids: [collection.id])) }

        before { delete_record(collection) }

        it 'publishes the child as an updated collection' do
          expect(Hyrax.publisher).to have_received(:publish)
            .with('collection.metadata.updated', hash_including(collection: having_attributes(id: child.id, member_of_collection_ids: [])))
        end
      end

      context 'with a work that has a file set and a parent work' do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['child'], member_ids: [file_set.id])) }
        let!(:parent_work) { Hyrax.persister.save(resource: WorkResource.new(title: ['parent'], member_ids: [work.id])) }

        before { delete_record(work, on_lock: ->(id) { retitle(id) }) }

        it "locks the parent work, then the work, and keeps a change another job saved to the parent meanwhile" do
          expect(locked_ids).to eq [parent_work.id.to_s, work.id.to_s]
          expect(reloaded(parent_work).title).to eq ['changed meanwhile']
        end

        it 'removes the work from its parent and publishes the parent' do
          expect(reloaded(parent_work).member_ids).to be_empty
          expect(Hyrax.publisher).to have_received(:publish)
            .with('object.metadata.updated', hash_including(object: having_attributes(id: parent_work.id, member_ids: [])))
        end

        it 'deletes the work and its file set' do
          expect { reloaded(work) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
          expect { reloaded(file_set) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end
      end

      context 'with a work that has several file sets' do
        let(:file_sets) { %w[first second].map { |title| Hyrax.persister.save(resource: Hyrax::FileSet.new(title: [title])) } }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: file_sets.map(&:id))) }
        let(:file_sets_left_at_the_lock) { [] }

        before do
          delete_record(work, on_lock: ->(_id) { file_sets_left_at_the_lock << Hyrax.query_service.find_all_of_model(model: Hyrax::FileSet).count })
        end

        it "deletes its file sets before taking the work's lock, so the work's own delete has none left" do
          expect(locked_ids).to eq [work.id.to_s]
          expect(file_sets_left_at_the_lock).to eq [0]
        end

        it 'does not save or reindex the work for each file set it is about to lose' do
          expect(Hyrax.publisher).not_to have_received(:publish).with('object.metadata.updated', hash_including(object: having_attributes(id: work.id)))
        end

        it 'deletes the work and its file sets' do
          expect { reloaded(work) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
          file_sets.each { |file_set| expect { reloaded(file_set) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError) }
        end
      end

      context 'with a work that still lists a file set an earlier, failed delete of it removed' do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['left'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: [Valkyrie::ID.new('already-deleted'), file_set.id])) }

        before { delete_record(work) }

        it 'deletes the work and its remaining file set' do
          expect { reloaded(work) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
          expect { reloaded(file_set) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end
      end

      context 'with a work whose file set is also in another work' do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['shared'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['deleted'], member_ids: [file_set.id])) }
        let!(:other_work) { Hyrax.persister.save(resource: WorkResource.new(title: ['other'], member_ids: [file_set.id])) }

        before do
          hide_const('Hyrax::LockedWorkSaver')
          # Hyrax after 5.3.1 deletes a work's file sets without unlinking them from other works; this suite runs released Hyrax
          allow(Hyrax::Transactions::Container).to receive(:[]).and_call_original
          allow(Hyrax::Transactions::Container).to receive(:[]).with('work_resource.delete_all_file_sets').and_return(
            lambda do |resource, **|
              Hyrax.custom_queries.find_child_file_sets(resource: resource).each { |child| Hyrax.persister.delete(resource: child) }
              Dry::Monads::Success(resource)
            end
          )
          delete_record(work)
        end

        it 'locks both its works for the file set, then the work' do
          expect(locked_ids).to eq [work.id.to_s, other_work.id.to_s].sort + [work.id.to_s]
        end

        it 'removes the deleted file set from the other work and publishes that work' do
          expect(reloaded(other_work).member_ids).to be_empty
          expect(Hyrax.publisher).to have_received(:publish)
            .with('object.metadata.updated', hash_including(object: having_attributes(id: other_work.id, member_ids: [])))
        end
      end

      context "when another gem adds steps to Hyrax's file set delete" do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: [file_set.id])) }
        let(:users_given) { [] }
        let(:resources_given) { [] }
        let(:step_taking_a_user) do
          given = users_given
          Class.new { define_method(:call) { |resource, user: nil| given << user && Dry::Monads::Success(resource) } }.new
        end
        let(:step_taking_no_user) do
          given = resources_given
          Class.new { define_method(:call) { |resource| given << resource.id && Dry::Monads::Success(resource) } }.new
        end

        let(:lambda_step_requiring_a_user) do
          given = users_given
          ->(resource, user:) { given << user && Dry::Monads::Success(resource) }
        end

        before do
          allow(Hyrax::Transactions::Container).to receive(:[]).and_call_original
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.taking_a_user').and_return(step_taking_a_user)
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.taking_no_user').and_return(step_taking_no_user)
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.lambda_requiring_a_user').and_return(lambda_step_requiring_a_user)
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.destroy').and_wrap_original do |original, name|
            transaction = original.call(name)
            transaction.steps = %w[file_set.taking_a_user file_set.taking_no_user file_set.lambda_requiring_a_user] + transaction.steps
            transaction
          end
        end

        it "gives the importing user to a file set row's steps that take one, lambdas included" do
          delete_record(file_set)

          expect(users_given).to eq([user, user])
          expect(resources_given).to eq([file_set.id])
        end

        it "gives the importing user to a deleted work's file sets' steps that take one, lambdas included" do
          delete_record(work)

          expect(users_given).to eq([user, user])
          expect(resources_given).to eq([file_set.id])
        end
      end

      context "when another gem decorates Hyrax's file set delete steps with pass-through keywords" do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
        let(:users_given) { [] }
        let(:resources_given) { [] }
        let(:pass_through) do
          Module.new do
            def call(resource, **options)
              super
            end
          end
        end
        let(:decorated_step_taking_a_user) do
          given = users_given
          Class.new { define_method(:call) { |resource, user: nil| given << user && Dry::Monads::Success(resource) } }.prepend(pass_through).new
        end
        let(:decorated_step_taking_no_user) do
          given = resources_given
          Class.new { define_method(:call) { |resource| given << resource.id && Dry::Monads::Success(resource) } }.prepend(pass_through).new
        end
        let(:step_taking_any_keyword) do
          given = users_given
          Class.new { define_method(:call) { |resource, **options| given << options[:user] && Dry::Monads::Success(resource) } }.new
        end

        before do
          Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: [file_set.id]))
          allow(Hyrax::Transactions::Container).to receive(:[]).and_call_original
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.decorated_taking_a_user').and_return(decorated_step_taking_a_user)
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.decorated_taking_no_user').and_return(decorated_step_taking_no_user)
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.taking_any_keyword').and_return(step_taking_any_keyword)
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.destroy').and_wrap_original do |original, name|
            transaction = original.call(name)
            transaction.steps = %w[file_set.decorated_taking_a_user file_set.decorated_taking_no_user file_set.taking_any_keyword] + transaction.steps
            transaction
          end
        end

        it 'gives the importing user to a step whose decorated call takes one, and to a step taking any keyword' do
          delete_record(file_set)

          expect(users_given).to eq([user, user])
        end

        it 'gives no user to a step whose decorated call takes none' do
          delete_record(file_set)

          expect(resources_given).to eq([file_set.id])
        end
      end

      context "with a work whose second file set fails to delete after its first was deleted" do
        let(:file_sets) { %w[first second].map { |title| Hyrax.persister.save(resource: Hyrax::FileSet.new(title: [title])) } }
        let!(:work) do
          Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: file_sets.map(&:id),
                                                          thumbnail_id: file_sets.first.id, representative_id: file_sets.first.id))
        end
        let(:step_failing_on_the_second) do
          Class.new { define_method(:call) { |resource| resource.title == ['second'] ? Dry::Monads::Failure(:failed) : Dry::Monads::Success(resource) } }.new
        end

        before do
          allow(Hyrax::Transactions::Container).to receive(:[]).and_call_original
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.failing_on_the_second').and_return(step_failing_on_the_second)
          allow(Hyrax::Transactions::Container).to receive(:[]).with('file_set.destroy').and_wrap_original do |original, name|
            transaction = original.call(name)
            transaction.steps = ['file_set.failing_on_the_second'] + transaction.steps
            transaction
          end
        end

        it 'fails, leaving the work without the deleted file set, as its thumbnail or as its representative' do
          expect { delete_record(work) }.to raise_error(Dry::Monads::UnwrapError)

          expect(reloaded(work)).to have_attributes(member_ids: [file_sets.last.id], thumbnail_id: nil, representative_id: nil)
          expect(Hyrax.publisher).to have_received(:publish)
            .with('object.metadata.updated', hash_including(object: having_attributes(id: work.id, member_ids: [file_sets.last.id]), user: user))
        end

        it "raises the file set's failure when the work is deleted meanwhile" do
          expect { delete_record(work, on_lock: ->(_id) { Hyrax.persister.delete(resource: work) }) }.to raise_error(Dry::Monads::UnwrapError)
        end

        it "raises the file set's failure when the work's lock times out for the repair" do
          work_lock_times_out = ->(id) { raise Bulkrax::Lockable::RecordLockedError, 'timed out' if id == work.id.to_s }

          expect { delete_record(work, on_lock: work_lock_times_out) }.to raise_error(Dry::Monads::UnwrapError)
        end
      end

      context "with a work whose parent work's lock times out" do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: [file_set.id])) }
        let!(:parent_work) { Hyrax.persister.save(resource: WorkResource.new(title: ['parent'], member_ids: [work.id])) }
        let(:parent_lock_times_out) do
          ->(id) { raise Bulkrax::Lockable::RecordLockedError, 'timed out' if id == parent_work.id.to_s }
        end

        it 'fails before deleting any of its file sets' do
          expect { delete_record(work, on_lock: parent_lock_times_out) }.to raise_error(Bulkrax::Lockable::RecordLockedError)

          expect(reloaded(work).member_ids).to eq [file_set.id]
          expect(reloaded(file_set)).to be_present
        end
      end

      context "with a work whose own lock times out after its file sets were deleted" do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
        let!(:work) do
          Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: [file_set.id],
                                                          thumbnail_id: file_set.id, representative_id: file_set.id))
        end
        let(:first_work_lock_times_out) do
          timed_out = false
          lambda do |id|
            next if timed_out || id != work.id.to_s

            timed_out = true
            raise Bulkrax::Lockable::RecordLockedError, 'timed out'
          end
        end

        it 'fails, leaving the work without the deleted file set, as its thumbnail or as its representative' do
          expect { delete_record(work, on_lock: first_work_lock_times_out) }.to raise_error(Bulkrax::Lockable::RecordLockedError)

          expect(reloaded(work)).to have_attributes(member_ids: [], thumbnail_id: nil, representative_id: nil)
        end
      end

      context "when Hyrax's work and collection deletes have only their ACL and delete steps, as on Hyrax 4" do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['first'])) }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: [file_set.id])) }
        let(:collection) { Hyrax.persister.save(resource: Hyrax::PcdmCollection.new(title: ['collection'])) }

        before do
          allow(Hyrax::Transactions::Container).to receive(:[]).and_call_original
          %w[work_resource collection_resource].each do |type|
            allow(Hyrax::Transactions::Container).to receive(:[]).with("#{type}.destroy")
                                                                 .and_return(Hyrax::Transactions::Transaction.new(steps: ["#{type}.delete_acl", "#{type}.delete"]))
          end
        end

        it 'deletes a work and its file sets' do
          delete_record(work)

          expect { reloaded(work) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
          expect { reloaded(file_set) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end

        it 'deletes a collection' do
          delete_record(collection)

          expect { reloaded(collection) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
        end
      end

      context 'with a file set in two works' do
        let(:file_set) { Hyrax.persister.save(resource: Hyrax::FileSet.new(title: ['shared'])) }

        before do
          hide_const('Hyrax::LockedWorkSaver')
          Hyrax.persister.save(resource: WorkResource.new(id: 'b-work', title: ['b'], member_ids: [file_set.id]))
          Hyrax.persister.save(resource: WorkResource.new(id: 'a-work', title: ['a'], member_ids: [file_set.id]))
          delete_record(file_set)
        end

        it 'locks a-work before b-work, though it finds b-work first' do
          expect(locked_ids).to eq %w[a-work b-work]
        end
      end

      context "when Hyrax locks a file set's works itself while removing it from them" do
        let(:file_sets) { %w[first second].map { |title| Hyrax.persister.save(resource: Hyrax::FileSet.new(title: [title])) } }
        let!(:work) { Hyrax.persister.save(resource: WorkResource.new(title: ['work'], member_ids: file_sets.map(&:id))) }

        before { stub_const('Hyrax::LockedWorkSaver', Class.new) }

        it "deletes a file set without taking its work's lock, which Hyrax would wait out" do
          delete_record(file_sets.first)

          expect(locked_ids).to be_empty
          expect(reloaded(work).member_ids).to eq [file_sets.last.id]
        end

        it 'deletes a work whose file set is also in another work, locking only the emptied work' do
          other_work = Hyrax.persister.save(resource: WorkResource.new(title: ['other'], member_ids: [file_sets.first.id]))
          delete_record(work)

          expect(locked_ids).to eq [work.id.to_s]
          expect { reloaded(work) }.to raise_error(Valkyrie::Persistence::ObjectNotFoundError)
          expect(reloaded(other_work).member_ids).to be_empty
        end
      end
    end
  end

  describe '#convert_based_near_to_attributes' do
    subject(:factory) { build(:valkyrie_object_factory) }

    context 'when based_near is absent' do
      it 'returns attrs unchanged' do
        attrs = { title: ['A Title'] }
        result = factory.send(:convert_based_near_to_attributes, attrs)
        expect(result).to eq(title: ['A Title'])
        expect(result).not_to have_key(:based_near_attributes)
      end
    end

    context 'when based_near is blank' do
      it 'removes based_near and returns attrs without based_near_attributes' do
        attrs = { based_near: [] }
        result = factory.send(:convert_based_near_to_attributes, attrs)
        expect(result).not_to have_key(:based_near)
        expect(result).not_to have_key(:based_near_attributes)
      end
    end

    context 'when based_near contains valid URIs' do
      let(:uri1) { 'http://sws.geonames.org/5128581/' }
      let(:uri2) { 'http://sws.geonames.org/4930956/' }

      it 'removes based_near and adds based_near_attributes' do
        attrs = { based_near: [uri1, uri2] }
        result = factory.send(:convert_based_near_to_attributes, attrs)
        expect(result).not_to have_key(:based_near)
        expect(result[:based_near_attributes]).to eq(
          '0' => { 'id' => uri1, '_destroy' => 'false' },
          '1' => { 'id' => uri2, '_destroy' => 'false' }
        )
      end

      it 'works with a single URI' do
        attrs = { based_near: [uri1] }
        result = factory.send(:convert_based_near_to_attributes, attrs)
        expect(result[:based_near_attributes]).to eq(
          '0' => { 'id' => uri1, '_destroy' => 'false' }
        )
      end
    end

    context 'when based_near contains invalid (non-URI) values' do
      it 'raises a StandardError with a helpful message' do
        attrs = { based_near: ['not-a-uri'] }
        expect { factory.send(:convert_based_near_to_attributes, attrs) }
          .to raise_error(StandardError, /Invalid value\(s\) for location \(based_near\).*not-a-uri/)
      end

      it 'raises even when mixed with valid URIs' do
        attrs = { based_near: ['http://sws.geonames.org/5128581/', 'plaintext'] }
        expect { factory.send(:convert_based_near_to_attributes, attrs) }
          .to raise_error(StandardError, /plaintext/)
      end
    end
  end
end
