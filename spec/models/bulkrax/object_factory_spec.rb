# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  # NOTE: Unable to put this file in spec/factories/bulkrax (where it would mirror the path in app/) because
  # (presumably) FactoryBot autoloads all files in spec/factories, which would always run this spec.
  # Why aren't there more tests?  In part because so much of the ObjectFactory require that we boot
  # up Fedora and SOLR; something that remains non-desirous due to speed.

  RSpec.describe ObjectFactory do
    subject(:object_factory) { build(:object_factory) }

    describe '.search_by_property' do
      let(:collections) do
        [
          FactoryBot.build(:collection, title: ["Specific Title"]),
          FactoryBot.build(:collection, title: ["Title"])
        ]
      end
      let(:klass) { double(where: collections) }

      it 'does find the collection with a partial match' do
        collection = described_class.search_by_property(value: "Title", field: :title, klass: klass)
        expect(collection.title).to eq(["Title"])
      end
    end
    describe '#find' do
      let(:record) { double('record') }
      let(:klass) { double('klass', exist?: false, where: []) }
      let(:factory) do
        described_class.new(attributes: { id: 'existing-id' },
                            source_identifier_value: 'src-1',
                            work_identifier: :source,
                            work_identifier_search_field: 'source_sim',
                            klass: klass)
      end

      it "returns the record with the row's id when it is of the row's model" do
        allow(klass).to receive(:exist?).with('existing-id').and_return(true)
        allow(klass).to receive(:find).with('existing-id').and_return(record)
        expect(factory.find).to eq(record)
      end

      it "returns the record with the row's source identifier in the row's model" do
        found = double('record', source: ['src-1'])
        allow(klass).to receive(:where).with('source_sim' => 'src-1').and_return([found])
        expect(factory.find).to eq(found)
      end

      it "finds nothing when neither matches a record of the row's model" do
        expect(klass).not_to receive(:find)
        expect(factory.find).to be_nil
      end
    end

    describe '#delete' do
      let(:file_set) { double('file set', destroy: true) }
      let(:other_file_set) { double('other file set') }
      let(:parent) { double('parent', ordered_members: [file_set, other_file_set], 'ordered_members=': nil, save: true) }
      let(:factory) do
        described_class.new(attributes: {}, source_identifier_value: 'fs-1', work_identifier: :source,
                            work_identifier_search_field: 'source_sim', klass: Bulkrax.file_model_class)
      end

      before do
        allow(Ability).to receive(:new).and_return(instance_double(Ability, can?: true))
        allow(file_set).to receive(:parent).and_return(parent)
        allow(factory).to receive(:find).and_return(file_set)
        factory.delete(nil)
      end

      it "removes a file set from its work's ordered members and saves the work" do
        expect(parent).to have_received(:ordered_members=).with([other_file_set])
        expect(parent).to have_received(:save)
      end

      it "destroys the file set, running Hyrax's cleanup, and frees its id for a later import" do
        expect(file_set).to have_received(:destroy).with(eradicate: true)
      end
    end

    describe '#delete of a record whose destroy callbacks refuse it' do
      let(:admin_set) { double('admin set', destroy: false, errors: double(full_messages: ['Administrative set cannot be deleted as it is not empty'])) }
      let(:factory) do
        described_class.new(attributes: {}, source_identifier_value: 'set-1', work_identifier: :source,
                            work_identifier_search_field: 'source_sim', klass: AdminSet)
      end

      before do
        allow(Ability).to receive(:new).and_return(instance_double(Ability, can?: true))
        allow(factory).to receive(:find).and_return(admin_set)
      end

      it 'fails with the reason instead of reporting the record deleted' do
        expect { factory.delete(nil) }.to raise_error(StandardError, 'set-1: Administrative set cannot be deleted as it is not empty')
      end
    end

    describe "changing records the importer's user may not change" do
      let(:user) { create(:user) }
      let(:ability) { instance_double(Ability) }
      let(:record) { double('record', id: 'record-1') }
      let(:klass) { double('klass', exist?: false, where: []) }
      let(:factory) do
        described_class.new(attributes: {}, source_identifier_value: 'row-1', work_identifier: :source,
                            work_identifier_search_field: 'source_sim', user: user, klass: klass)
      end

      before do
        allow(Ability).to receive(:new).with(user).and_return(ability)
        allow(ability).to receive(:can?).and_return(false)
        allow(factory).to receive(:find).and_return(record)
        allow(factory).to receive(:update)
        allow(record).to receive(:destroy).and_return(true)
      end

      it "refuses to update a record the user can't edit" do
        expect { factory.run }.to raise_error(Bulkrax::AccessDenied, /row-1: .* edit record-1/)
        expect(factory).not_to have_received(:update)
      end

      it 'updates a record the user can edit' do
        allow(ability).to receive(:can?).with(:edit, record).and_return(true)
        factory.run
        expect(factory).to have_received(:update)
      end

      it "refuses to delete a record the user can't delete" do
        expect { factory.delete(user) }.to raise_error(Bulkrax::AccessDenied, /row-1: .* destroy record-1/)
        expect(record).not_to have_received(:destroy)
      end

      it "checks the user deleting the record, when it is not the importer's" do
        other_user = create(:user)
        allow(ability).to receive(:can?).with(:destroy, record).and_return(true)
        allow(Ability).to receive(:new).with(other_user).and_return(instance_double(Ability, can?: false))
        expect { factory.delete(other_user) }.to raise_error(Bulkrax::AccessDenied, /destroy record-1/)
        expect(record).not_to have_received(:destroy)
      end

      it "checks the importer's user when the delete names no user" do
        allow(ability).to receive(:can?).with(:destroy, record).and_return(true)
        factory.delete(nil)
        expect(record).to have_received(:destroy)
      end

      context 'when the row places a work in an admin set or collection' do
        let(:row) { { admin_set_id: 'as-1', member_of_collections_attributes: { '0' => { id: 'col-1' } } } }
        let(:factory) do
          described_class.new(attributes: row, source_identifier_value: 'row-1', work_identifier: :source,
                              work_identifier_search_field: 'source_sim', user: user, klass: klass)
        end
        let(:record) { double('record', id: 'record-1', admin_set_id: 'as-1', member_of_collection_ids: ['col-1']) }

        let(:targets) { Hash.new { |found, id| found[id] = double("admin set or collection #{id}") } }

        before do
          allow(described_class).to receive(:find_or_nil) { |id| targets[id] }
          allow(factory).to receive(:create)
          allow(ability).to receive(:can?).with(:deposit, targets['col-1']).and_return(true)
        end

        it "refuses to create a work in an admin set the user can't deposit in" do
          allow(factory).to receive(:find).and_return(nil)
          expect { factory.run }.to raise_error(Bulkrax::AccessDenied, /row-1: .* deposit in as-1/)
          expect(factory).not_to have_received(:create)
        end

        it "refuses to create a work in a collection the user can't deposit in" do
          allow(factory).to receive(:find).and_return(nil)
          allow(ability).to receive(:can?).with(:deposit, targets['as-1']).and_return(true)
          allow(ability).to receive(:can?).with(:deposit, targets['col-1']).and_return(false)
          expect { factory.run }.to raise_error(Bulkrax::AccessDenied, /deposit in col-1/)
        end

        it "refuses an admin set that names no record" do
          allow(factory).to receive(:find).and_return(nil)
          allow(described_class).to receive(:find_or_nil).with('as-1').and_return(nil)
          expect { factory.run }.to raise_error(Bulkrax::AccessDenied, /deposit in as-1/)
        end

        it 'checks deposit on the admin set itself, since Hyku has no deposit rule for an id' do
          allow(factory).to receive(:find).and_return(nil)
          allow(ability).to receive(:can?).with(:deposit, targets['as-1']).and_return(true)
          allow(ability).to receive(:can?).with(:deposit, 'as-1').and_return(false)
          factory.run
          expect(factory).to have_received(:create)
        end

        it 'creates a work where the user can deposit' do
          allow(factory).to receive(:find).and_return(nil)
          allow(ability).to receive(:can?).with(:deposit, targets['as-1']).and_return(true)
          factory.run
          expect(factory).to have_received(:create)
        end

        it 'updates a work that stays in an admin set and collection the user can no longer deposit in' do
          allow(ability).to receive(:can?).with(:edit, record).and_return(true)
          allow(ability).to receive(:can?).with(:deposit, targets['col-1']).and_return(false)
          factory.run
          expect(factory).to have_received(:update)
        end

        context 'when the row lists members' do
          let(:row) { { member_ids: ['kept-1', 'other-1'] } }
          let(:record) { double('record', id: 'record-1', member_ids: ['kept-1']) }

          before { allow(ability).to receive(:can?).with(:edit, record).and_return(true) }

          it "refuses to add a member the user can't edit, before changing the record" do
            expect { factory.run }.to raise_error(Bulkrax::AccessDenied, /row-1: .* edit other-1/)
            expect(factory).not_to have_received(:update)
            expect(ability).not_to have_received(:can?).with(:edit, targets['kept-1'])
          end

          it 'adds a member the user can edit, asking about the member itself' do
            allow(ability).to receive(:can?).with(:edit, targets['other-1']).and_return(true)
            factory.run
            expect(factory).to have_received(:update)
          end
        end

        context 'with a collection row' do
          let(:klass) { Bulkrax.collection_model_class }

          it "checks only the collections it joins, since collections have no admin set" do
            allow(factory).to receive(:find).and_return(nil)
            factory.run
            expect(ability).not_to have_received(:can?).with(:deposit, targets['as-1'])
            expect(ability).to have_received(:can?).with(:deposit, targets['col-1'])
            expect(factory).to have_received(:create)
          end
        end

        context 'when the row names another admin set' do
          let(:row) { { admin_set_id: 'as-2' } }

          it "refuses to move a work to an admin set the user can't deposit in" do
            allow(ability).to receive(:can?).with(:edit, record).and_return(true)
            expect { factory.run }.to raise_error(Bulkrax::AccessDenied, /deposit in as-2/)
            expect(factory).not_to have_received(:update)
          end
        end
      end

      context 'with a file set row' do
        let(:work) { double('work', id: 'work-1') }
        let(:file_set) { double('file set', id: 'fs-id', attributes: {}, in_works: [], changed?: false, save!: true) }
        let(:actor) { instance_double(Hyrax::Actors::FileSetActor, update_metadata: true, attach_to_work: true) }
        let(:factory) do
          described_class.new(attributes: { 'parents' => ['work-1'] }, source_identifier_value: 'row-1', work_identifier: :source,
                              work_identifier_search_field: 'source_sim', related_parents_parsed_mapping: 'parents', user: user,
                              klass: Bulkrax.file_model_class)
        end

        before do
          factory.instance_variable_set(:@object, file_set)
          allow(factory).to receive(:find_record).with('work-1', anything).and_return([nil, work])
          allow(Hyrax::Actors::FileSetActor).to receive(:new).and_return(actor)
          allow(ability).to receive(:can?).with(:edit, file_set).and_return(true)
        end

        it "refuses to attach the file set to a work the user can't edit, before changing the file set" do
          expect { factory.send(:update_file_set, {}) }.to raise_error(Bulkrax::AccessDenied, /edit work-1/)
          expect(actor).not_to have_received(:update_metadata)
          expect(actor).not_to have_received(:attach_to_work)
        end

        it "refuses to create a file set in a work the user can't edit" do
          allow(work).to receive(:permissions).and_return([])
          expect { factory.send(:create_file_set, {}) }.to raise_error(Bulkrax::AccessDenied, /edit work-1/)
          expect(Hyrax::Actors::FileSetActor).not_to have_received(:new)
        end
      end
    end

    describe '#update_file_set' do
      let(:work) { double('work', id: 'work-1') }
      let(:holders) { [] }
      let(:file_set) { double('file set', id: 'fs-id', attributes: {}, in_works: holders, changed?: false, save!: true) }
      let(:actor) { instance_double(Hyrax::Actors::FileSetActor, update_metadata: true, attach_to_work: true) }
      let(:row) { { 'parents' => ['work-1'] } }
      let(:factory) do
        described_class.new(attributes: row, source_identifier_value: 'fs-1', work_identifier: :source, work_identifier_search_field: 'source_sim',
                            related_parents_parsed_mapping: 'parents', klass: Bulkrax.file_model_class)
      end

      before do
        allow(Ability).to receive(:new).and_return(instance_double(Ability, can?: true))
        factory.instance_variable_set(:@object, file_set)
        allow(factory).to receive(:find_record).with('work-1', anything).and_return([nil, work])
        allow(Hyrax::Actors::FileSetActor).to receive(:new).and_return(actor)
        allow(actor).to receive(:attach_to_work) { allow(file_set).to receive(:in_works).and_return([work]) }
        allow(factory).to receive(:acquire_lock_for) { |&block| block.call }
      end

      it "attaches a file set no work holds to the row's work, as the row stopped before attaching it" do
        factory.send(:update_file_set, {})

        expect(actor).to have_received(:attach_to_work).with(work, {})
      end

      it "saves the work's visibility, which attaching gives the file set" do
        allow(actor).to receive(:attach_to_work) do
          allow(file_set).to receive_messages(in_works: [work], changed?: true)
        end

        factory.send(:update_file_set, {})

        expect(file_set).to have_received(:save!)
      end

      it 'attaches nothing when another run of the row attached it while this one waited for the lock' do
        allow(factory).to receive(:acquire_lock_for) do |&block|
          allow(file_set).to receive(:in_works).and_return([work])
          block.call
        end

        factory.send(:update_file_set, {})

        expect(actor).not_to have_received(:attach_to_work)
      end

      it "fails the row when the work's save did not keep the file set" do
        allow(actor).to receive(:attach_to_work)

        expect { factory.send(:update_file_set, {}) }
          .to raise_error(StandardError, 'fs-1: could not attach this file set to work-1')
      end

      context 'when its work already holds it' do
        let(:holders) { [work] }

        it 'attaches nothing' do
          factory.send(:update_file_set, {})

          expect(actor).not_to have_received(:attach_to_work)
        end
      end

      context 'when another work holds it' do
        let(:holders) { [double('other work', id: 'work-2')] }

        it 'fails the row, moving nothing' do
          expect { factory.send(:update_file_set, {}) }
            .to raise_error(StandardError, "fs-1: this file set belongs to work-2; a file set can't belong to more than one work")
          expect(actor).not_to have_received(:attach_to_work)
        end

        it "fails the row before updating the file set's metadata" do
          expect { factory.send(:update_file_set, {}) }.to raise_error(StandardError, /can't belong to more than one work/)
          expect(actor).not_to have_received(:update_metadata)
        end

        it "fails the row before importing a replacement for the file set's file" do
          allow(ImportUrlJob).to receive(:perform_now)
          allow(actor).to receive(:file_set).and_return(file_set)
          allow(file_set).to receive_messages('label=': nil, 'import_url=': nil)

          expect { factory.send(:update_file_set, { 'remote_files' => [{ 'url' => 'https://example.com/f.png', 'file_name' => 'f.png' }] }) }
            .to raise_error(StandardError, /can't belong to more than one work/)
          expect(ImportUrlJob).not_to have_received(:perform_now)
        end
      end

      context 'when the row names no parent' do
        let(:row) { {} }

        it 'attaches nothing' do
          factory.send(:update_file_set, {})

          expect(actor).not_to have_received(:attach_to_work)
        end
      end
    end

    describe '.add_child_to_parent_work' do
      let(:child) { double('child') }
      let(:parent) { double('parent', ordered_members: []) }

      it 'adds the child and returns the work' do
        expect(described_class.add_child_to_parent_work(parent: parent, child: child)).to eq parent
        expect(parent.ordered_members).to eq [child]
      end

      it 'returns the work, adding nothing, when the child is already a member' do
        parent.ordered_members << child

        expect(described_class.add_child_to_parent_work(parent: parent, child: child)).to eq parent
        expect(parent.ordered_members).to eq [child]
      end
    end

    describe '.authorize_membership!' do
      let(:ability) { instance_double(Ability) }
      let(:work) { double('work', id: 'work-1', collection?: false) }
      let(:parent_work) { double('parent work', id: 'work-0', collection?: false) }
      let(:collection) { double('collection', id: 'col-1', collection?: true) }

      before { allow(ability).to receive(:can?).and_return(false) }

      def add(parent)
        described_class.authorize_membership!(ability, parent: parent, child: work)
      end

      it 'lets a user who may deposit in a collection add a record they can only read, as Hyrax does' do
        allow(ability).to receive(:can?).with(:deposit, collection).and_return(true)
        allow(ability).to receive(:can?).with(:read, work).and_return(true)
        expect { add(collection) }.not_to raise_error
      end

      it "refuses to add to a collection the user can't deposit in, even one they can edit" do
        allow(ability).to receive(:can?).with(:edit, collection).and_return(true)
        allow(ability).to receive(:can?).with(:read, work).and_return(true)
        expect { add(collection) }.to raise_error(Bulkrax::AccessDenied, /deposit col-1/)
      end

      it "refuses to add a record the user can't read to a collection" do
        allow(ability).to receive(:can?).with(:deposit, collection).and_return(true)
        expect { add(collection) }.to raise_error(Bulkrax::AccessDenied, /read work-1/)
      end

      it 'needs edit access to the work going into another' do
        allow(ability).to receive(:can?).with(:edit, parent_work).and_return(true)
        allow(ability).to receive(:can?).with(:read, work).and_return(true)
        expect { add(parent_work) }.to raise_error(Bulkrax::AccessDenied, /edit work-1/)
      end

      it 'needs edit access to the work taking another in' do
        allow(ability).to receive(:can?).with(:edit, work).and_return(true)
        expect { add(parent_work) }.to raise_error(Bulkrax::AccessDenied, /edit work-0/)
      end
    end

    describe '.member_of?' do
      let(:work) { double('work', id: 'work-1', collection?: false, member_of_collection_ids: [Valkyrie::ID.new('col-1')]) }
      let(:parent_work) { double('parent work', id: 'work-0', collection?: false, member_ids: [Valkyrie::ID.new('work-1')]) }
      let(:other_work) { double('other work', id: 'work-2', collection?: false, member_ids: []) }

      it "reads a collection's members from the record joining it" do
        expect(described_class.member_of?(parent: double('collection', id: 'col-1', collection?: true), child: work)).to be true
        expect(described_class.member_of?(parent: double('collection', id: 'col-2', collection?: true), child: work)).to be false
      end

      it "reads a work's members from the parent work" do
        expect(described_class.member_of?(parent: parent_work, child: work)).to be true
        expect(described_class.member_of?(parent: other_work, child: work)).to be false
      end
    end

    describe '.permitted?' do
      let(:ability) { instance_double(Ability) }
      let(:record) { double('record', id: 'rec-1') }

      it 'lets an unavailable search index through, so the import retries instead of refusing' do
        allow(ability).to receive(:can?).and_raise(RSolr::Error::Http.new({ uri: URI('http://solr.example/select') }, { status: 503, body: +'' }))
        expect { described_class.permitted?(ability, :edit, record) }.to raise_error(RSolr::Error::Http)
      end

      it "refuses a record whose permissions can't be checked, such as one missing from the index" do
        allow(ability).to receive(:can?).and_raise(StandardError, 'no Solr document')
        expect(described_class.permitted?(ability, :edit, record)).to be false
      end
    end

    describe '.file_sets_for' do
      it "returns a work's file sets" do
        file_sets = [double('file set')]
        work = double('work', file_sets: file_sets)

        expect(described_class.file_sets_for(resource: work)).to eq(file_sets)
      end

      it 'returns no file sets for a record without them, such as a collection' do
        collection = double('collection')

        expect(described_class.file_sets_for(resource: collection)).to eq([])
      end
    end

    describe '.visibility_values' do
      include ActiveSupport::Testing::TimeHelpers

      it 'is the visibility of a record without an embargo or lease' do
        expect(described_class.visibility_values(resource: Work.new(visibility: 'authenticated'))).to eq('visibility' => 'authenticated')
      end

      it 'is the embargo while one is in force' do
        work = Work.new
        work.apply_embargo(Date.parse('2099-01-02'), 'restricted', 'open')

        expect(described_class.visibility_values(resource: work))
          .to eq('visibility' => 'embargo', 'visibility_during_embargo' => 'restricted', 'embargo_release_date' => '2099-01-02', 'visibility_after_embargo' => 'open')
      end

      it 'is the visibility after an embargo on its release day, since import rejects a release date that is not in the future' do
        work = Work.new
        work.apply_embargo(Date.current, 'restricted', 'open')

        expect(described_class.visibility_values(resource: work)).to eq('visibility' => 'open')
      end

      context 'when an embargo or lease has lapsed but Hyrax has not yet released it' do
        it 'is the visibility after the embargo' do
          work = Work.new
          work.apply_embargo(Date.current + 1, 'restricted', 'open')

          travel_to(Date.current + 3) do
            expect(described_class.visibility_values(resource: work)).to eq('visibility' => 'open')
          end
        end

        it 'is the visibility after the lease' do
          work = Work.new
          work.apply_lease(Date.current + 1, 'open', 'restricted')

          travel_to(Date.current + 3) do
            expect(described_class.visibility_values(resource: work)).to eq('visibility' => 'restricted')
          end
        end
      end

      it "is the record's own visibility once it no longer has a lapsed embargo's during visibility" do
        work = Work.new
        work.apply_embargo(Date.current + 1, 'restricted', 'open')
        allow(work).to receive(:visibility).and_return('authenticated')

        travel_to(Date.current + 3) do
          expect(described_class.visibility_values(resource: work)).to eq('visibility' => 'authenticated')
        end
      end

      it 'is the lease while one is in force' do
        work = Work.new
        work.apply_lease(Date.parse('2099-03-04'), 'open', 'restricted')

        expect(described_class.visibility_values(resource: work))
          .to eq('visibility' => 'lease', 'visibility_during_lease' => 'open', 'lease_expiration_date' => '2099-03-04', 'visibility_after_lease' => 'restricted')
      end
    end

    describe 'is capable of looking up records dynamically' do
      include_examples 'dynamic record lookup'
    end

    describe "#transform_attributes" do
      context 'default behavior' do
        it "does not empty arrays that only have empty values" do
          attributes = { empty_array: ["", ""], empty_string: "", filled_array: ["A", "B"], filled_string: "A" }
          factory = described_class.new(attributes: attributes,
                                        source_identifier_value: 123,
                                        work_identifier: "filled_string",
                                        work_identifier_search_field: 'filled_string_sim')
          factory.base_permitted_attributes = %i[empty_array empty_string filled_array filled_string]
          expect(factory.send(:transform_attributes)).to eq(attributes.stringify_keys)
        end
      end

      context 'when :transformation_removes_blank_hash_values = true' do
        it "empties arrays that only have empty values" do
          attributes = { empty_array: ["", ""], empty_string: "", filled_array: ["A", "B"], filled_string: "A" }
          factory = described_class.new(attributes: attributes,
                                        source_identifier_value: 123,
                                        work_identifier: "filled_string",
                                        work_identifier_search_field: 'filled_string_sim')
          factory.base_permitted_attributes = %i[empty_array empty_string filled_array filled_string]
          factory.transformation_removes_blank_hash_values = true
          expect(factory.send(:transform_attributes))
            .to eq({ empty_array: [], empty_string: nil, filled_array: ["A", "B"], filled_string: "A" }.stringify_keys)
        end
      end

      context 'with `*_attributes` keys whose bare property is permitted' do
        # When a field mapping declares `nested_attributes: true`, parsed_metadata
        # arrives at the factory with a `<name>_attributes` key. The transform
        # must keep that key even though it's not declared on the model schema —
        # otherwise the slice in #transform_attributes drops it before the form
        # populator can consume it.
        it 'preserves the `<name>_attributes` key alongside the bare property' do
          attributes = {
            redirects_attributes: {
              '0' => { 'path' => '/foo', '_destroy' => 'false' }
            },
            title: ['Test']
          }
          factory = described_class.new(attributes: attributes,
                                        source_identifier_value: 123,
                                        work_identifier: "title",
                                        work_identifier_search_field: 'title_sim')
          factory.base_permitted_attributes = %i[redirects title]

          result = factory.send(:transform_attributes)
          expect(result.keys).to include('redirects_attributes', 'title')
          expect(result['redirects_attributes']).to eq('0' => { 'path' => '/foo', '_destroy' => 'false' })
        end

        it 'drops `*_attributes` keys whose bare property is not permitted' do
          attributes = {
            unknown_attributes: { '0' => { 'foo' => 'bar' } },
            title: ['Test']
          }
          factory = described_class.new(attributes: attributes,
                                        source_identifier_value: 123,
                                        work_identifier: "title",
                                        work_identifier_search_field: 'title_sim')
          factory.base_permitted_attributes = %i[title]

          result = factory.send(:transform_attributes)
          expect(result.keys).not_to include('unknown_attributes')
        end
      end
    end
  end
end
