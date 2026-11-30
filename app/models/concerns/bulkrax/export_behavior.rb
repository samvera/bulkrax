# frozen_string_literal: true

module Bulkrax
  module ExportBehavior
    extend ActiveSupport::Concern

    delegate :export_type, :exporter_export_path, to: :importerexporter

    def build_for_exporter
      build_export_metadata
    rescue RSolr::Error::Http, CollectionsCreatedError => e
      raise e
    rescue StandardError => e
      set_status_info(e)
    else
      set_status_info
    end

    def build_export_metadata
      raise StandardError, 'not implemented'
    end

    def hyrax_record
      @hyrax_record ||= Bulkrax.object_factory.find(self.identifier)
    end

    # The file's own name, in a folder named for its file set so that files with the same name can't
    # overwrite each other. A metadata-only CSV export writes no files, so its names take no folder.
    def filename(file_set)
      file = Bulkrax.object_factory.original_file(fileset: file_set)
      return '' if file.blank?

      name = File.basename(Bulkrax.object_factory.filename_for(fileset: file_set).to_s)
      name = file_set.id.to_s if name.blank? || %w[. ..].include?(name)
      mime_ext = file_extension(file: file, filename: name).presence&.then { |ext| ".#{ext}" } || ''
      name += mime_ext if File.extname(name).empty? && !name.start_with?('.')
      name = shortened_file_name(name, mime_ext) if name.bytesize > 220
      importerexporter.metadata_only? ? name : "#{file_set.id}/#{name}"
    end

    # File systems limit a name to 255 bytes. A longer ending than an extension has is part of the name,
    # so the shortened name takes the extension of the file's type instead.
    def shortened_file_name(name, mime_ext)
      ext = File.extname(name)
      ext = mime_ext if ext.length > 16
      "#{File.basename(name, ext).byteslice(0, 220 - ext.bytesize).scrub('')}#{ext}"
    end

    ##
    # Generate the appropriate file extension based on the mime type of the file
    # @return [String] the file extension for the given file
    def file_extension(file:, filename:)
      declared_mime = ::Marcel::MimeType.for(declared_type: file.mime_type)
      # validate the declared mime type
      declared_mime = ::Marcel::MimeType.for(name: filename) if declared_mime.nil? || declared_mime == "application/octet-stream"
      # convert the mime type to a file extension
      Mime::Type.lookup(declared_mime).symbol.to_s
    rescue Mime::Type::InvalidMimeType
      nil
    end
  end
end
