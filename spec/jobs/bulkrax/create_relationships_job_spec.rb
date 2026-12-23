# frozen_string_literal: true

require 'rails_helper'

module Bulkrax
  RSpec.describe CreateRelationshipsJob, type: :job do
    include ActiveSupport::Testing::TimeHelpers

    let(:create_relationships_job) { described_class.new }
    let(:importer) { FactoryBot.create(:bulkrax_importer_csv_complex) }
    let(:ability) { instance_double(Ability) }

    # create objects
    let(:collection1) { build(:collection, id: 'collection1_id') }
    let(:collection2) { build(:collection, id: 'collection2_id') }
    let(:work1) { build(:work, id: 'work1_id') }
    let(:work2) { build(:work, id: 'work1_id') }
    let(:updated_parent) { double('updated_parent') }

    # create entries
    let(:collection1_entry) { create(:bulkrax_csv_entry_collection, identifier: 'collection1_entry', importerexporter: importer) }
    let(:collection2_entry) { create(:bulkrax_csv_entry_collection, identifier: 'collection2_entry', importerexporter: importer) }
    let(:work1_entry) { create(:bulkrax_csv_entry_work, identifier: 'work1_entry', importerexporter: importer) }
    let(:work2_entry) { create(:bulkrax_csv_entry_work, identifier: 'work2_entry', importerexporter: importer) }

    before do
      allow(ImporterRun).to receive(:update_counters).and_return(true)
      allow(Ability).to receive(:new).and_return(ability)
      allow(ability).to receive(:can?).and_return(true)
      # The real work happens in the object factory. Each object factory
      # should have its own tests to verify that it does the right thing.
      allow(Bulkrax.object_factory).to receive(:add_resource_to_collection).and_return(true)
      allow(Bulkrax.object_factory).to receive(:update_index).and_return(true)
      allow(Bulkrax.object_factory).to receive(:publish).and_return(true)
      allow(create_relationships_job).to receive(:reschedule)
      allow(Bulkrax.object_factory).to receive(:add_child_to_parent_work).and_return(updated_parent)
      allow(Bulkrax.object_factory).to receive(:save!).and_return(true)
      allow(Bulkrax.object_factory).to receive(:find).with(collection1.id).and_return(collection1)
      allow(Bulkrax.object_factory).to receive(:find).with(collection2.id).and_return(collection2)
      allow(Bulkrax.object_factory).to receive(:find).with(work1.id).and_return(work1)
      allow(Bulkrax.object_factory).to receive(:find).with(work2.id).and_return(work2)
    end

    around do |spec|
      old = Bulkrax.object_factory
      Bulkrax.object_factory = Bulkrax::MockObjectFactory
      spec.run
      Bulkrax.object_factory = old
    end

    shared_context 'when records stay locked' do
      around do |spec|
        use_locking = Bulkrax.use_locking?
        Bulkrax.use_locking = true
        spec.run
      ensure
        Bulkrax.use_locking = use_locking
      end

      before do
        allow(create_relationships_job).to receive(:reschedule).and_call_original
        allow_any_instance_of(Hyrax::LockManager).to receive(:lock).and_raise(Hyrax::LockManager::UnableToAcquireLockError) # rubocop:disable RSpec/AnyInstance
      end
    end

    describe 'is capable of looking up records dynamically' do
      include_examples 'dynamic record lookup'
    end

    describe '#perform' do
      subject(:perform) do
        create_relationships_job.perform(
          parent_identifier: parent_identifier, # source_identifier
          importer_run_id: importer.current_run.id
        )
      end

      context 'when adding a child work to a parent collection' do
        let(:pending_rel_test) do
          create(:pending_relationship,
                 importer_run_id: importer.current_run.id,
                 parent_id: parent_identifier,
                 child_id: work1_entry.identifier,
                 order: 1)
        end
        let(:parent_identifier) { collection1_entry.identifier }

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([collection1_entry, collection1])
          allow(create_relationships_job).to receive(:find_record).with(work1_entry.identifier, importer.current_run.id).and_return([work1_entry, work1])
          pending_rel_test
        end

        it 'calls the object factory to assign the child work to the collection' do
          expect(Bulkrax.object_factory).to receive(:add_resource_to_collection).with(collection: collection1, resource: work1, user: importer.current_run.user)
          expect(Bulkrax.object_factory).to receive(:update_index).with(resources: [collection1])
          expect(Bulkrax.object_factory).to receive(:publish).with(event: 'object.membership.updated', object: collection1, user: importer.current_run.user)
          expect(ImporterRun).to receive(:update_counters).with(importer.current_run.id, processed_relationships: 1)
          perform
        end

        it "checks the work against the collection with the factory's membership rule" do
          allow(Bulkrax.object_factory).to receive(:authorize_membership!)
          perform
          expect(Bulkrax.object_factory).to have_received(:authorize_membership!).with(ability, parent: collection1, child: work1)
        end

        it 'deletes the pending relationship' do
          expect { perform }.to change(Bulkrax::PendingRelationship, :count).by(-1)
        end

        it 'does not reschedule the job' do
          perform
          expect(create_relationships_job).not_to have_received(:reschedule)
        end

        context "when the child work's lock can't be taken" do
          include_context 'when records stay locked'

          it 'tries again in about a minute' do
            freeze_time do
              expect { perform }.to have_enqueued_job(described_class)
                .with(hash_including(failure_count: 1))
                .at(a_value_between(1.minute.from_now, 1.minute.from_now + 30.seconds))
            end
          end

          context 'and another child is not imported yet' do
            before do
              create(:pending_relationship, importer_run_id: importer.current_run.id, parent_id: parent_identifier, child_id: 'missing_child', order: 2)
              allow(create_relationships_job).to receive(:find_record).with('missing_child', importer.current_run.id).and_return([nil, nil])
            end

            it 'waits the usual ten minutes, so the missing child has time to import' do
              freeze_time do
                expect { perform }.to have_enqueued_job(described_class).at(10.minutes.from_now)
              end
            end
          end
        end
      end

      context 'when adding a child collection to a parent collection' do
        let(:pending_rel_test) do
          create(:pending_relationship,
                 importer_run_id: importer.current_run.id,
                 parent_id: parent_identifier,
                 child_id: collection2_entry.identifier,
                 order: 1)
        end
        let(:parent_identifier) { collection1_entry.identifier }

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([collection1_entry, collection1])
          allow(create_relationships_job).to receive(:find_record).with(collection2_entry.identifier, importer.current_run.id).and_return([collection2_entry, collection2])
          pending_rel_test
        end

        it 'calls the object factory to assign the child collection to the collection' do
          expect(Bulkrax.object_factory).to receive(:add_resource_to_collection).with(collection: collection1, resource: collection2, user: importer.current_run.user)
          expect(Bulkrax.object_factory).to receive(:update_index).with(resources: [collection1])
          expect(Bulkrax.object_factory).to receive(:publish).with(event: 'object.membership.updated', object: collection1, user: importer.current_run.user)
          expect(ImporterRun).to receive(:update_counters).with(importer.current_run.id, processed_relationships: 1)
          perform
        end

        it 'deletes the pending relationship' do
          expect { perform }.to change(Bulkrax::PendingRelationship, :count).by(-1)
        end

        it 'does not reschedule the job' do
          perform
          expect(create_relationships_job).not_to have_received(:reschedule)
        end
      end

      context 'when adding a child work to a parent work' do
        let(:pending_rel_test) do
          create(:pending_relationship,
                 importer_run_id: importer.current_run.id,
                 parent_id: parent_identifier,
                 child_id: work2_entry.identifier,
                 order: 1)
        end
        let(:parent_identifier) { work1_entry.identifier }
        let(:update_child_records_works_file_sets?) { false }
        let(:updated_parent) { work1 }

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([work1_entry, work1])
          allow(create_relationships_job).to receive(:find_record).with(work2_entry.identifier, importer.current_run.id).and_return([work2_entry, work2])
          pending_rel_test
        end

        it 'calls the object factory to assign the child work to the parent_work' do
          expect(Bulkrax.object_factory).to receive(:add_child_to_parent_work).with(parent: work1, child: work2)
          expect(Bulkrax.object_factory).to receive(:update_index).with(resources: [work1])
          expect(Bulkrax.object_factory).not_to receive(:update_index_for_file_sets_of)
          expect(ImporterRun).to receive(:update_counters).with(importer.current_run.id, processed_relationships: 1)
          perform
        end

        it "checks the child work against the parent with the factory's membership rule" do
          allow(Bulkrax.object_factory).to receive(:authorize_membership!)
          perform
          expect(Bulkrax.object_factory).to have_received(:authorize_membership!).with(ability, parent: work1, child: work2)
        end

        it 'deletes the pending relationship' do
          expect { perform }.to change(Bulkrax::PendingRelationship, :count).by(-1)
        end

        it 'does not reschedule the job' do
          perform
          expect(create_relationships_job).not_to have_received(:reschedule)
        end

        context "when the parent work's lock can't be taken" do
          include_context 'when records stay locked'

          it 'tries again in about a minute' do
            freeze_time do
              expect { perform }.to have_enqueued_job(described_class)
                .with(hash_including(failure_count: 1))
                .at(a_value_between(1.minute.from_now, 1.minute.from_now + 30.seconds))
            end
          end

          it 'retries five times, waiting 1, 2, 4, 8 and then 16 minutes' do
            allow(Bulkrax::Lockable).to receive(:rand).and_return(7)
            waits = []
            allow(described_class).to receive(:set).and_wrap_original do |original, **options|
              waits << options[:wait].to_i
              original.call(**options)
            end

            (0...described_class.max_failure_count).each do |failure_count|
              create_relationships_job.perform(parent_identifier: parent_identifier, importer_run_id: importer.current_run.id, failure_count: failure_count)
            end

            expect(waits).to eq([1, 2, 4, 8, 16].map { |minutes| minutes.minutes.to_i + 7 })
          end

          it "leaves the parent entry's status alone while retries remain" do
            perform

            expect(work1_entry.reload.status).to eq('Pending')
          end

          it 'names the locked work on the relationship and the parent entry once the retries run out' do
            create_relationships_job.perform(parent_identifier: parent_identifier, importer_run_id: importer.current_run.id,
                                             failure_count: described_class.max_failure_count - 1)

            expect(pending_rel_test.reload.status_message).to include(work1.id.to_s)
            expect(work1_entry.reload.current_status.error_message).to include(work1.id.to_s)
          end
        end
      end

      context 'when adding a child collection to a parent work' do
        let(:pending_rel_test) do
          create(:pending_relationship,
                 importer_run_id: importer.current_run.id,
                 parent_id: parent_identifier,
                 child_id: collection1_entry.identifier,
                 order: 1)
        end
        let(:parent_identifier) { work1_entry.identifier }

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([work1_entry, work1])
          allow(create_relationships_job).to receive(:find_record).with(collection1_entry.identifier, importer.current_run.id).and_return([collection1_entry, collection1])
          pending_rel_test
        end

        it 'logs an error to the parent entry' do
          expect { perform }.to change(work1_entry, :failed?).to(true)
        end

        it 'does not count the failure while attempts remain' do
          expect(ImporterRun).not_to receive(:update_counters).with(importer.current_run.id, hash_including(:failed_relationships))
          perform
        end
      end

      context 'when adding a child record that is not found' do
        let(:pending_rel_test) do
          create(:pending_relationship,
                 importer_run_id: importer.current_run.id,
                 parent_id: parent_identifier,
                 child_id: child_id,
                 order: 1)
        end
        let(:parent_identifier) { collection1_entry.identifier }
        let(:child_id) { 'not_found' }

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([work1_entry, work1])
          allow(create_relationships_job).to receive(:find_record).with(child_id, importer.current_run.id).and_return([nil, nil])
          pending_rel_test
        end

        it 'reschedules the job' do
          expect(ImporterRun).not_to receive(:update_counters).with(importer.current_run.id, hash_including(:failed_relationships))
          expect(create_relationships_job).to receive(:reschedule).with(parent_identifier: parent_identifier, importer_run_id: importer.current_run.id, run_user: importer.current_run.user, failure_count: 1)
          result = perform
          # Expect the result to be an array containing one RuntimeError
          expect(result).to match([an_instance_of(RuntimeError)])
        end
      end

      context 'when a child never resolves and the last attempt fails' do
        subject(:perform) do
          create_relationships_job.perform(
            parent_identifier: parent_identifier,
            importer_run_id: run.id,
            failure_count: described_class.max_failure_count - 1
          )
        end
        let(:run) { importer.current_run }
        let(:parent_identifier) { work1_entry.identifier }
        let!(:relationship) do
          create(:pending_relationship, importer_run_id: run.id, parent_id: parent_identifier, child_id: 'no-such-child', order: 1)
        end

        before do
          allow(ImporterRun).to receive(:update_counters).and_call_original
          allow(create_relationships_job).to receive(:find_record).and_call_original
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, run.id).and_return([work1_entry, work1])
          allow(Bulkrax.object_factory).to receive(:find).with('no-such-child')
                                                         .and_raise(Bulkrax::ObjectFactoryInterface::ObjectNotFoundError)
          importer.set_status_info('Complete', run)
        end

        it 'leaves no pending relationship' do
          perform
          expect(Bulkrax::PendingRelationship.pending.where(importer_run_id: run.id)).to be_empty
        end

        it 'names the missing child on the relationship and the parent entry' do
          perform
          expect(relationship.reload.status_message).to include('no-such-child')
          expect(work1_entry.reload.current_status.error_message).to include('no-such-child')
        end

        it 'counts the failed relationship once' do
          expect { perform }.to change { run.reload.failed_relationships }.by(1)
        end

        context 'when an earlier chain already failed a relationship for this parent' do
          before do
            earlier = create(:pending_relationship, importer_run_id: run.id, parent_id: parent_identifier, child_id: 'earlier-child', order: 2)
            earlier.update!(status_message: 'Child record earlier-child could not be found for parent work1_entry')
            run.update!(failed_relationships: 1)
            allow(Bulkrax.object_factory).to receive(:find).with('earlier-child')
                                                           .and_raise(Bulkrax::ObjectFactoryInterface::ObjectNotFoundError)
          end

          it 'counts each failed relationship once' do
            perform
            expect(run.reload.failed_relationships).to eq(2)
          end
        end

        it 'marks the importer as complete with failures' do
          perform
          expect(importer.reload.status).to eq('Complete (with failures)')
        end

        context 'when the importer has started a newer run' do
          let!(:newer_run) { importer.importer_runs.create! }

          before { importer.set_status_info('Complete', newer_run) }

          it 'leaves the newer run\'s status alone' do
            perform
            expect(Importer.find(importer.id).status).to eq('Complete')
          end
        end

        context 'when the identifiers are long' do
          let(:long_child) { "https://example.com/#{'c' * 230}" }
          let!(:relationship) do
            create(:pending_relationship, importer_run_id: run.id, parent_id: parent_identifier, child_id: long_child, order: 1)
          end

          before do
            allow(Bulkrax.object_factory).to receive(:find).with(long_child)
                                                           .and_raise(Bulkrax::ObjectFactoryInterface::ObjectNotFoundError)
          end

          it 'keeps the message within the column limit' do
            perform
            expect(relationship.reload.status_message.length).to be <= 255
          end
        end

        context 'when attempts remain' do
          subject(:perform) do
            create_relationships_job.perform(parent_identifier: parent_identifier, importer_run_id: run.id)
          end

          it 'does not count the failure yet' do
            expect { perform }.not_to change { run.reload.failed_relationships }
          end

          it 'leaves the relationship Pending' do
            perform
            expect(relationship.reload.status_message).to eq('Pending')
          end

          it 'leaves the importer complete' do
            perform
            expect(importer.reload.status).to eq('Complete')
          end
        end
      end

      context 'when the child is already in the parent collection' do
        let(:parent_identifier) { collection1_entry.identifier }
        let!(:relationship) do
          create(:pending_relationship, importer_run_id: importer.current_run.id, parent_id: parent_identifier, child_id: work1_entry.identifier, order: 1)
        end

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([collection1_entry, collection1])
          allow(create_relationships_job).to receive(:find_record).with(work1_entry.identifier, importer.current_run.id).and_return([work1_entry, work1])
          allow(work1).to receive(:member_of_collection_ids).and_return([collection1.id])
          allow(ability).to receive(:can?).and_return(false)
        end

        it 'drops the relationship without asking or saving either record' do
          perform
          expect(Bulkrax.object_factory).not_to have_received(:add_resource_to_collection)
          expect(Bulkrax.object_factory).not_to have_received(:publish)
          expect(ability).not_to have_received(:can?)
          expect(Bulkrax::PendingRelationship.exists?(relationship.id)).to be false
        end

        it 'reindexes the child, in case an earlier attempt saved it but failed to index it' do
          perform
          expect(Bulkrax.object_factory).to have_received(:update_index).with(resources: [work1])
        end
      end

      context 'when the child work is already in the parent work' do
        let(:parent_identifier) { work1_entry.identifier }
        let(:child_work) { build(:work, id: 'work2_id') }
        let!(:relationship) do
          create(:pending_relationship, importer_run_id: importer.current_run.id, parent_id: parent_identifier, child_id: work2_entry.identifier, order: 1)
        end

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([work1_entry, work1])
          allow(create_relationships_job).to receive(:find_record).with(work2_entry.identifier, importer.current_run.id).and_return([work2_entry, child_work])
          allow(work1).to receive(:member_ids).and_return([child_work.id])
          allow(ability).to receive(:can?).and_return(false)
        end

        it 'drops the relationship without asking or saving either work' do
          perform
          expect(Bulkrax.object_factory).not_to have_received(:add_child_to_parent_work)
          expect(Bulkrax.object_factory).not_to have_received(:save!)
          expect(Bulkrax.object_factory).not_to have_received(:publish)
          expect(ability).not_to have_received(:can?)
          expect(Bulkrax::PendingRelationship.exists?(relationship.id)).to be false
        end

        it 'reindexes the parent work, in case an earlier attempt saved it but failed to index it' do
          perform
          expect(Bulkrax.object_factory).to have_received(:update_index).with(resources: [work1])
        end

        it "reindexes the child's file sets when the app asks for that on every link" do
          allow(create_relationships_job).to receive(:update_child_records_works_file_sets?).and_return(true)
          allow(Bulkrax.object_factory).to receive(:update_index_for_file_sets_of)
          perform
          expect(Bulkrax.object_factory).to have_received(:update_index_for_file_sets_of).with(resource: child_work)
        end
      end

      shared_examples 'a refused relationship' do
        let(:run) { importer.current_run }
        let!(:relationship) do
          create(:pending_relationship, importer_run_id: run.id, parent_id: parent_identifier, child_id: work2_entry.identifier, order: 1)
        end

        before do
          allow(ImporterRun).to receive(:update_counters).and_call_original
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, run.id).and_return([parent_entry, parent_record])
          allow(create_relationships_job).to receive(:find_record).with(work2_entry.identifier, run.id).and_return([work2_entry, work2])
          allow(Bulkrax.object_factory).to receive(:authorize_membership!).and_raise(Bulkrax::AccessDenied, "Not allowed to edit #{parent_record.id}")
          importer.set_status_info('Complete', run)
        end

        it 'fails it on the first attempt' do
          perform
          expect(create_relationships_job).not_to have_received(:reschedule)
          expect(relationship.reload.status_message).to eq("Not allowed to edit #{parent_record.id}")
        end

        it 'counts it as failed' do
          expect { perform }.to change { run.reload.failed_relationships }.by(1)
          expect(importer.reload.status).to eq('Complete (with failures)')
        end

        it 'names the refusal on the parent entry' do
          perform
          expect(Bulkrax::Entry.find(parent_entry.id).current_status.error_message).to eq("Not allowed to edit #{parent_record.id}")
        end

        context 'when another child of the parent is not imported yet' do
          before do
            create(:pending_relationship, importer_run_id: run.id, parent_id: parent_identifier, child_id: 'missing_child', order: 2)
            allow(create_relationships_job).to receive(:find_record).with('missing_child', run.id).and_return([nil, nil])
          end

          it 'still waits for the missing child' do
            perform
            expect(create_relationships_job).to have_received(:reschedule).with(hash_including(failure_count: 1))
          end

          it 'fails the refused one now' do
            perform
            expect(relationship.reload.status_message).to eq("Not allowed to edit #{parent_record.id}")
            expect(run.reload.failed_relationships).to eq(1)
          end
        end
      end

      context 'when the user may not put a record in the parent collection' do
        let(:parent_identifier) { collection1_entry.identifier }
        let(:parent_entry) { collection1_entry }
        let(:parent_record) { collection1 }

        it_behaves_like 'a refused relationship'
      end

      context 'when the user may not put a work in the parent work' do
        let(:parent_identifier) { work1_entry.identifier }
        let(:parent_entry) { work1_entry }
        let(:parent_record) { work1 }

        it_behaves_like 'a refused relationship'
      end

      shared_examples 'a failed relationship that links later' do
        let(:run) { importer.current_run }
        let!(:relationship) do
          create(:pending_relationship, importer_run_id: run.id, parent_id: parent_entry.identifier, child_id: child_entry.identifier, order: 1)
        end

        subject(:perform) { create_relationships_job.perform(parent_identifier: parent_entry.identifier, importer_run_id: run.id) }

        before do
          relationship.update!(status_message: "Child record #{child_entry.identifier} could not be found for parent #{parent_entry.identifier}")
          run.update!(failed_relationships: 1)
          importer.set_status_info('Complete (with failures)', run)
          allow(ImporterRun).to receive(:update_counters).and_call_original
          allow(create_relationships_job).to receive(:find_record).with(parent_entry.identifier, run.id).and_return([parent_entry, parent_record])
          allow(create_relationships_job).to receive(:find_record).with(child_entry.identifier, run.id).and_return([child_entry, child_record])
        end

        it 'no longer counts it as failed' do
          perform
          expect(run.reload.failed_relationships).to eq(0)
        end

        it 'marks the importer complete' do
          perform
          expect(Importer.find(importer.id).status).to eq('Complete')
        end

        context 'when another relationship for the parent still needs a retry' do
          before do
            create(:pending_relationship, importer_run_id: run.id, parent_id: parent_entry.identifier, child_id: 'not-yet-imported', order: 2)
            allow(create_relationships_job).to receive(:find_record).with('not-yet-imported', run.id).and_return([nil, nil])
          end

          it 'no longer counts the one that linked' do
            perform
            expect(run.reload.failed_relationships).to eq(0)
          end

          it 'marks the importer complete' do
            perform
            expect(Importer.find(importer.id).status).to eq('Complete')
          end
        end
      end

      context 'when an overlapping run of the job fails a relationship that this one then links' do
        let(:run) { importer.current_run }
        let(:parent_identifier) { work1_entry.identifier }
        let(:updated_parent) { work1 }
        let!(:relationship) do
          create(:pending_relationship, importer_run_id: run.id, parent_id: parent_identifier, child_id: work2_entry.identifier, order: 1)
        end

        subject(:perform) { create_relationships_job.perform(parent_identifier: parent_identifier, importer_run_id: run.id) }

        before do
          importer.set_status_info('Complete', run)
          allow(ImporterRun).to receive(:update_counters).and_call_original
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, run.id).and_return([work1_entry, work1])
          allow(create_relationships_job).to receive(:find_record).with(work2_entry.identifier, run.id).and_return([work2_entry, work2])
          allow(Bulkrax.object_factory).to receive(:add_child_to_parent_work) do
            Bulkrax::PendingRelationship.where(id: relationship.id).update_all(status_message: 'Child record work2_entry could not be found for parent work1_entry') # rubocop:disable Rails/SkipsModelValidations
            ImporterRun.where(id: run.id).update_all(failed_relationships: 1) # rubocop:disable Rails/SkipsModelValidations
            importer.set_status_info('Complete (with failures)', run)
            work1
          end
        end

        it 'no longer counts it as failed' do
          perform
          expect(run.reload.failed_relationships).to eq(0)
        end

        it 'marks the importer complete' do
          perform
          expect(Importer.find(importer.id).status).to eq('Complete')
        end
      end

      context 'when a failed relationship to a parent work links on a later run of the job' do
        let(:parent_entry) { work1_entry }
        let(:parent_record) { work1 }
        let(:child_entry) { work2_entry }
        let(:child_record) { work2 }
        let(:updated_parent) { work1 }

        it_behaves_like 'a failed relationship that links later'
      end

      context 'when a failed relationship to a parent collection links on a later run of the job' do
        let(:parent_entry) { collection1_entry }
        let(:parent_record) { collection1 }
        let(:child_entry) { work1_entry }
        let(:child_record) { work1 }

        it_behaves_like 'a failed relationship that links later'
      end

      context 'when called without an importer run' do
        subject(:perform) do
          create_relationships_job.perform(parent_identifier: 'missing-parent', failure_count: described_class.max_failure_count - 1)
        end

        before { allow(create_relationships_job).to receive(:find_record).with('missing-parent', nil).and_return([nil, nil]) }

        it 'returns the error on the last attempt instead of raising' do
          expect(perform).to match([a_string_including('missing-parent')])
        end
      end

      context 'when a parent never resolves and the last attempt fails' do
        subject(:perform) do
          create_relationships_job.perform(
            parent_identifier: 'no-such-parent',
            importer_run_id: run.id,
            failure_count: described_class.max_failure_count - 1
          )
        end
        let(:run) { importer.current_run }
        let!(:relationship) do
          create(:pending_relationship, importer_run_id: run.id, parent_id: 'no-such-parent', child_id: work1_entry.identifier, order: 1)
        end

        before do
          allow(ImporterRun).to receive(:update_counters).and_call_original
          allow(create_relationships_job).to receive(:find_record).with('no-such-parent', run.id).and_return([nil, nil])
          importer.set_status_info('Complete', run)
        end

        it 'names the missing parent on the relationship' do
          perform
          expect(relationship.reload.status_message).to include('no-such-parent')
        end

        it 'marks the importer as complete with failures' do
          perform
          expect(importer.reload.status).to eq('Complete (with failures)')
        end
      end

      context 'when adding a parent record that is not found' do
        let(:pending_rel_test) do
          create(:pending_relationship,
                 importer_run_id: importer.current_run.id,
                 parent_id: parent_identifier,
                 child_id: child_id,
                 order: 1)
        end
        let(:parent_identifier) { 'not_found' }
        let(:child_id) { work1_entry.identifier }

        before do
          allow(create_relationships_job).to receive(:find_record).with(parent_identifier, importer.current_run.id).and_return([nil, nil])
          allow(create_relationships_job).to receive(:find_record).with(child_id, importer.current_run.id).and_return([work1_entry, work1])
          pending_rel_test
        end

        it 'reschedules the job' do
          expect(ImporterRun).not_to receive(:update_counters).with(importer.current_run.id, hash_including(:failed_relationships))
          expect(create_relationships_job).to receive(:reschedule).with(parent_identifier: parent_identifier, importer_run_id: importer.current_run.id, run_user: importer.current_run.user, failure_count: 1)
          result = perform
          expect(result).to eq(["Parent record #{parent_identifier} not yet available for creating relationships with children records."])
        end
      end
    end
  end
end
