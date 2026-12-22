# frozen_string_literal: true

module Bulkrax
  class EntriesController < ApplicationController
    include Hyrax::ThemedLayoutController if Bulkrax.hyrax_loaded?
    before_action :authenticate_user!
    with_themed_layout 'dashboard' if Bulkrax.hyrax_loaded?

    def show
      if params[:importer_id].present?
        show_importer
      elsif params[:exporter_id].present?
        show_exporter
      end
    end

    def update
      @entry = Entry.find(params[:id])
      authorize! :update, @entry

      type = case @entry.type.downcase
             when /fileset/
               'file_set'
             when /collection/
               'collection'
             else
               'work'
             end
      # do not run counters as it loads the whole parser
      item = @entry.importerexporter
      item.clear_deleted_identifiers_unless_importing if item.is_a?(Bulkrax::Importer)
      current_run = item.current_run(skip_counts: true)
      @entry.set_status_info('Pending', current_run)
      ScheduleRelationshipsJob.set(wait: 5.minutes).perform_later(importer_id: @entry.importer.id)

      if params[:destroy_first]
        "Bulkrax::DeleteAndImport#{type.camelize}Job".constantize.perform_later(@entry, current_run)
      else
        "Bulkrax::Import#{type.camelize}Job".constantize.perform_later(@entry.id, current_run.id)
      end

      entry_path = item.class.to_s.include?('Importer') ? bulkrax.importer_entry_path(item.id, @entry.id) : bulkrax.exporter_entry_path(item.id, @entry.id)

      redirect_back fallback_location: entry_path, notice: "Entry #{@entry.id} update has been queued"
    end

    def destroy
      @entry = Entry.find(params[:id])
      authorize! :destroy, @entry

      item = @entry.importerexporter
      @status = ""
      begin
        @status = delete_record_of(@entry) ? "Entry and work deleted" : "Entry deleted"
        @entry.destroy
      rescue StandardError => e
        @status = "Error: #{e.message}"
      end

      entry_path = item.class.to_s.include?('Importer') ? bulkrax.importer_entry_path(item.id, @entry.id) : bulkrax.exporter_entry_path(item.id, @entry.id)

      redirect_back fallback_location: entry_path, notice: @status
    end

    protected

    # Deletes the record the way a delete row does: checked against this user, through Hyrax's own delete
    def delete_record_of(entry)
      return false unless entry.importerexporter.is_a?(Importer) && entry.factory

      entry.factory.delete(current_user)
      true
    rescue ObjectFactoryInterface::ObjectNotFoundError
      false
    end

    # GET /importers/1/entries/1
    def show_importer
      @importer = Importer.find(params[:importer_id])
      authorize! :read, @importer
      @entry = @importer.entries.find(params[:id])
      authorize! :read, @entry

      return unless Bulkrax.hyrax_loaded?
      add_breadcrumb t(:'hyrax.controls.home'), main_app.root_path
      add_breadcrumb t(:'hyrax.dashboard.breadcrumbs.admin'), hyrax.dashboard_path
      add_breadcrumb t(:'bulkrax.headings.importers'), bulkrax.importers_path
      add_breadcrumb @importer.name, bulkrax.importer_path(@importer.id)
      add_breadcrumb @entry.id
    end

    # GET /exporters/1/entries/1
    def show_exporter
      @exporter = Exporter.find(params[:exporter_id])
      authorize! :read, @exporter
      @entry = @exporter.entries.find(params[:id])
      authorize! :read, @entry

      return unless Bulkrax.hyrax_loaded?
      add_breadcrumb t(:'hyrax.controls.home'), main_app.root_path
      add_breadcrumb t(:'hyrax.dashboard.breadcrumbs.admin'), hyrax.dashboard_path
      add_breadcrumb t(:'bulkrax.headings.exporters'), bulkrax.exporters_path
      add_breadcrumb @exporter.name, bulkrax.exporter_path(@exporter.id)
      add_breadcrumb @entry.id
    end
  end
end
