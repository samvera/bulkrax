# frozen_string_literal: true

require "bulkrax/version"
require "bulkrax/engine"
require 'active_support/all'

require 'coderay'
require 'csv'
require 'deprecation'
require 'denormalize_fields'
require 'erb'
require 'iso8601'
require 'language_list'
require 'marcel'
require 'nokogiri'
require 'ostruct'
require 'ssrf_filter'
require 'zip'

def conditional_require(gem_name)
  require gem_name
rescue LoadError
  ENV["BULKRAX_NO_#{gem_name.upcase}"] = 'true'
end

conditional_require 'bagit'
conditional_require 'rdf'

# rubocop:disable Metrics/ModuleLength
module Bulkrax
  extend self # rubocop:disable Style/ModuleFunction
  extend Forwardable

  def hyrax_loaded?
    defined?(::Hyrax::Engine) ? true : false
  end

  ##
  # @api public
  class Configuration # rubocop:disable Metrics/ClassLength
    attr_accessor :api_definition,
                  :bypass_download_cloud_files,
                  :default_field_mapping,
                  :export_path,
                  :field_mappings,
                  :filesystem_files_path,
                  :guided_import_enabled,
                  :guided_import_demo_scenarios_enabled,
                  :generated_metadata_mapping,
                  :import_path,
                  :object_factory,
                  :parsers,
                  :qa_controlled_properties,
                  :related_children_field_mapping,
                  :related_parents_field_mapping,
                  :relationship_job_class,
                  :removed_image_path,
                  :required_elements,
                  :reserved_properties,
                  :server_name

    ##
    # The default work type used when a CSV row has no `model` value. Bulkrax
    # treats this as a class name (String) — it's used for hash lookups, I18n
    # interpolation, and `.constantize`. Consumers historically sometimes
    # configured it as a Class constant (e.g. `config.default_work_type = MyWork`),
    # which silently broke validators that key on String model names. The reader
    # coerces to String so callers can stop scattering `.to_s` everywhere.
    # @return [String, nil]
    attr_writer :default_work_type

    def default_work_type
      return nil if @default_work_type.nil?
      @default_work_type.to_s
    end

    ##
    # @return [#call] with arity 2.  The first parameter is a {Bulkrax::ApplicationParser} and the
    #         second parameter is an Integer for the index of the record encountered in the import.
    attr_accessor :fill_in_blank_source_identifiers

    ##
    # @param [Hash{String => String}] each API token, mapped to the email of the user it acts as
    attr_writer :api_users

    # @return [Hash{String => String}] the configured map, or BULKRAX_API_TOKEN mapped to BULKRAX_API_USER_EMAIL
    def api_users
      return @api_users if @api_users

      token = ENV['BULKRAX_API_TOKEN']
      email = ENV['BULKRAX_API_USER_EMAIL']
      token.present? && email.present? ? { token => email } : {}
    end

    ##
    # @param [#call] called with an API request's token and the request, returning the user it acts as or nil
    attr_writer :api_user_resolver

    def api_user_resolver
      @api_user_resolver || Bulkrax::TokenUserResolver
    end

    ##
    # @param [String]
    attr_writer :solr_key_for_member_file_ids

    ##
    # @return [String]
    # @see https://github.com/samvera/hyrax/pull/6513
    def solr_key_for_member_file_ids
      return @solr_key_for_member_file_ids if @solr_key_for_member_file_ids.present?

      return "member_ids_ssim" if Bulkrax.hyrax_loaded?

      "#{file_model_class.name.to_s.underscore}_ids_ssim"
    end

    ##
    # @param coercer [#call]
    # @see Bulkrax::FactoryClassFinder
    attr_writer :factory_class_name_coercer

    ##
    # A function responsible for converting the name of a factory class to the corresponding
    # constant.
    #
    # @return [#call, Bulkrax::FactoryClassFinder::DefaultCoercer] an object responding to call,
    #         with one positional parameter (e.g. arity == 1)
    #
    # @example
    #   Bulkrax.factory_class_name_coercer.call("Work")
    #   => Work
    def factory_class_name_coercer
      @factory_class_name_coercer || Bulkrax::FactoryClassFinder::DefaultCoercer
    end

    def collection_model_class
      @collection_model_class ||= (Collection if Bulkrax.hyrax_loaded?)
    end

    def collection_model_class=(klass)
      @collection_model_names = nil
      @collection_model_class = klass
    end

    def collection_model_internal_resource
      # WARN: Using #try on :internal_resource can yield unexpected results.
      # If the method is undefined, it can return a truthy value instead of
      # the typical nil.
      #
      # E.g.
      # ```ruby
      # Hyrax::FileSet.try(:internal_resource) || 'hi'
      # => #<Dry::Types::Result::Failure input=:internal_resource error=...
      # ```
      instance = collection_model_class.new
      instance.respond_to?(:internal_resource) ? instance.internal_resource : collection_model_class.to_s
    end

    # A sheet written against either side of a Wings pair has to import, since
    # both names resolve to the same object.
    def collection_model_names
      @collection_model_names ||=
        model_names_for(collection_model_class, twin: curation_concern_twin_for(collection_model_class))
    end

    attr_writer :collection_model_names

    def collection_model_name?(model_name)
      name = model_name.to_s.strip
      return false if name.empty?

      collection_model_names.any? { |known| name.casecmp(known).zero? }
    end

    def file_model_class
      @file_model_class ||= Bulkrax.hyrax_loaded? ? ::FileSet : File
    end

    def file_model_class=(klass)
      @file_model_names = nil
      @file_model_class = klass
    end

    def file_model_internal_resource
      # WARN: Using #try on :internal_resource can yield unexpected results.
      # If the method is undefined, it can return a truthy value instead of
      # the typical nil.
      #
      # E.g.
      # ```ruby
      # Hyrax::FileSet.try(:internal_resource) || 'hi'
      # => #<Dry::Types::Result::Failure input=:internal_resource error=...
      # ```
      instance = file_model_class.new
      instance.respond_to?(:internal_resource) ? instance.internal_resource : file_model_class.to_s
    end

    # As #collection_model_names, for file set rows. Wings pairs file sets by
    # namespace rather than a `Resource` suffix: `Wings::ModelRegistry` maps
    # both `FileSet` and `Hyrax::FileSet` onto the same object, so whichever
    # one is configured, the other is its twin.
    def file_model_names
      @file_model_names ||= model_names_for(file_model_class, twin: file_set_twin_for(file_model_class))
    end

    attr_writer :file_model_names

    def file_model_name?(model_name)
      name = model_name.to_s.strip
      return false if name.empty?

      file_model_names.any? { |known| name.casecmp(known).zero? }
    end

    # Constantizing is what distinguishes a Wings install from a name that
    # merely looks like one.
    def model_names_for(klass, twin:)
      names = [klass.to_s]
      names << twin.to_s if twin.present? && twin.to_s.safe_constantize
      names.uniq
    end

    def curation_concern_twin_for(klass)
      name = klass.to_s
      name.end_with?('Resource') ? name.delete_suffix('Resource') : "#{name}Resource"
    end

    def file_set_twin_for(klass)
      name = klass.to_s
      name.start_with?('Hyrax::') ? name.delete_prefix('Hyrax::') : "Hyrax::#{name}"
    end

    def curation_concerns
      @curation_concerns ||= Bulkrax.hyrax_loaded? ? ::Hyrax.config.curation_concerns : []
    end

    attr_writer :curation_concerns

    def curation_concern_internal_resources
      curation_concerns.map do |cc|
        # WARN: Using #try on :internal_resource can yield unexpected results.
        # If the method is undefined, it can return a truthy value instead of
        # the typical nil.
        #
        # E.g.
        # ```ruby
        # Hyrax::FileSet.try(:internal_resource) || 'hi'
        # => #<Dry::Types::Result::Failure input=:internal_resource error=...
        # ```
        instance = cc.new
        instance.respond_to?(:internal_resource) ? instance.internal_resource : cc.to_s
      end.uniq
    end

    attr_writer :ingest_queue_name
    ##
    # @return [String, Proc]
    def ingest_queue_name
      return @ingest_queue_name if @ingest_queue_name.present?
      return Hyrax.config.ingest_queue_name if Bulkrax.hyrax_loaded?
      :import
    end

    attr_writer :use_locking

    def use_locking
      return @use_locking if defined?(@use_locking)

      ENV.key?("REDIS_HOST")
    end
    alias use_locking? use_locking

    alias bypass_download_cloud_files? bypass_download_cloud_files

    ##
    # @return [Array<#call>] callable validators invoked per-row during CSV validation.
    #   Each callable receives (record, row_number, context).
    #   Defaults to the built-in CsvRow:: validators.
    def csv_row_validators
      @csv_row_validators ||= [
        Bulkrax::CsvRow::MissingSourceIdentifier,
        Bulkrax::CsvRow::DuplicateIdentifier,
        Bulkrax::CsvRow::ParentReference,
        Bulkrax::CsvRow::ChildReference,
        Bulkrax::CsvRow::CircularReference,
        Bulkrax::CsvRow::RequiredValues,
        Bulkrax::CsvRow::ControlledVocabulary,
        Bulkrax::CsvRow::FileReference,
        Bulkrax::CsvRow::DeleteRecord,
        Bulkrax::CsvRow::Visibility,
        Bulkrax::CsvRow::FileSetFiles,
        Bulkrax::CsvRow::TrueFalseValues
      ]
    end

    attr_writer :csv_row_validators

    def register_csv_row_validator(callable)
      csv_row_validators << callable
    end

    attr_writer :multi_value_element_join_on, :multi_value_element_split_on

    # Specify the delimiter for joining an attribute's multi-value array into a string.
    #
    # @note the specific delimiter should likely be present in the multi_value_element_split_on
    #       expression.
    def multi_value_element_join_on
      @multi_value_element_join_on ||= DEFAULT_MULTI_VALUE_ELEMENT_JOIN_ON
    end

    # @return [RegexClass] the regular express to use to "split" an attribute's values.  If set to
    # `true` use the DEFAULT_MULTI_VALUE_ELEMENT_SPLIT_ON.
    #
    # @note The "true" value is to preserve backwards compatibility.
    def multi_value_element_split_on
      if @multi_value_element_split_on.is_a?(TrueClass)
        DEFAULT_MULTI_VALUE_ELEMENT_SPLIT_ON
      else
        @multi_value_element_split_on ||= DEFAULT_MULTI_VALUE_ELEMENT_SPLIT_ON
      end
    end
  end

  def config
    @config ||= Configuration.new
    yield @config if block_given?
    @config
  end
  alias setup config

  def_delegators :@config,
                 :api_definition=,
                 :api_user_resolver,
                 :api_user_resolver=,
                 :api_users,
                 :api_users=,
                 :bypass_download_cloud_files,
                 :bypass_download_cloud_files=,
                 :bypass_download_cloud_files?,
                 :collection_model_class,
                 :collection_model_internal_resource,
                 :collection_model_class=,
                 :collection_model_name?,
                 :collection_model_names,
                 :collection_model_names=,
                 :curation_concerns,
                 :curation_concerns=,
                 :curation_concern_internal_resources,
                 :default_field_mapping,
                 :default_field_mapping=,
                 :default_work_type,
                 :default_work_type=,
                 :export_path,
                 :export_path=,
                 :factory_class_name_coercer,
                 :factory_class_name_coercer=,
                 :field_mappings,
                 :field_mappings=,
                 :file_model_class,
                 :file_model_class=,
                 :file_model_internal_resource,
                 :file_model_name?,
                 :file_model_names,
                 :file_model_names=,
                 :filesystem_files_path,
                 :filesystem_files_path=,
                 :fill_in_blank_source_identifiers,
                 :fill_in_blank_source_identifiers=,
                 :generated_metadata_mapping,
                 :generated_metadata_mapping=,
                 :import_path,
                 :import_path=,
                 :multi_value_element_join_on,
                 :multi_value_element_join_on=,
                 :multi_value_element_split_on,
                 :multi_value_element_split_on=,
                 :object_factory,
                 :object_factory=,
                 :parsers,
                 :parsers=,
                 :qa_controlled_properties,
                 :qa_controlled_properties=,
                 :related_children_field_mapping,
                 :related_children_field_mapping=,
                 :related_parents_field_mapping,
                 :related_parents_field_mapping=,
                 :relationship_job_class,
                 :relationship_job_class=,
                 :removed_image_path,
                 :removed_image_path=,
                 :required_elements,
                 :required_elements=,
                 :reserved_properties,
                 :reserved_properties=,
                 :csv_row_validators,
                 :csv_row_validators=,
                 :register_csv_row_validator,
                 :server_name,
                 :server_name=,
                 :solr_key_for_member_file_ids,
                 :solr_key_for_member_file_ids=,
                 :use_locking,
                 :use_locking=,
                 :use_locking?

  config do |conf|
    conf.parsers = [
      { name: "OAI - Dublin Core", class_name: "Bulkrax::OaiDcParser", partial: "oai_fields" },
      { name: "OAI - Qualified Dublin Core", class_name: "Bulkrax::OaiQualifiedDcParser", partial: "oai_fields" },
      { name: "CSV - Comma Separated Values", class_name: "Bulkrax::CsvParser", partial: "csv_fields" },
      { name: "Bagit", class_name: "Bulkrax::BagitParser", partial: "bagit_fields" },
      { name: "XML", class_name: "Bulkrax::XmlParser", partial: "xml_fields" }
    ]

    conf.import_path = Bulkrax.import_path || 'tmp/imports'
    conf.export_path = Bulkrax.export_path || 'tmp/exports'
    conf.removed_image_path = Bulkrax::Engine.root.join('spec', 'fixtures', 'removed.png').to_s
    conf.server_name = 'bulkrax@example.com'
    conf.relationship_job_class = "Bulkrax::CreateRelationshipsJob"
    conf.required_elements = ['title']
    conf.guided_import_enabled = ActiveModel::Type::Boolean.new.cast(ENV.fetch('BULKRAX_GUIDED_IMPORTER', false))
    conf.guided_import_demo_scenarios_enabled = false
    conf.bypass_download_cloud_files = Bulkrax.bypass_download_cloud_files || false
    conf.filesystem_files_path = Bulkrax.filesystem_files_path || ''

    # Hash of Generic field_mappings for use in the view
    # There must be one field_mappings hash per view partial
    # Based on Hyrax CoreMetadata && BasicMetadata
    # Override at application level to change
    conf.field_mappings = {
      "Bulkrax::OaiDcParser" => {
        "contributor" => { from: ["contributor"] },
        # no appropriate mapping for coverage (based_near needs id)
        #  ""=>{:from=>["coverage"]},
        "creator" => { from: ["creator"] },
        "date_created" => { from: ["date"] },
        "description" => { from: ["description"] },
        # no appropriate mapping for format
        # ""=>{:from=>["format"]},
        "identifier" => { from: ["identifier"] },
        "language" => { from: ["language"], parsed: true },
        "publisher" => { from: ["publisher"] },
        "related_url" => { from: ["relation"] },
        "rights_statement" => { from: ["rights"] },
        "source" => { from: ["source"] },
        "subject" => { from: ["subject"], parsed: true },
        "title" => { from: ["title"] },
        "resource_type" => { from: ["type"], parsed: true },
        "remote_files" => { from: ["thumbnail_url"], parsed: true }
      },
      "Bulkrax::OaiQualifiedDcParser" => {
        "abstract" => { from: ["abstract"] },
        "alternative_title" => { from: ["alternative"] },
        "bibliographic_citation" => { from: ["bibliographicCitation"] },
        "contributor" => { from: ["contributor"] },
        "creator" => { from: ["creator"] },
        "date_created" => { from: ["created"] },
        "description" => { from: ["description"] },
        "language" => { from: ["language"] },
        "license" => { from: ["license"] },
        "publisher" => { from: ["publisher"] },
        "related_url" => { from: ["relation"] },
        "rights_holder" => { from: ["rightsHolder"] },
        "rights_statement" => { from: ["rights"] },
        "source" => { from: ["source"] },
        "subject" => { from: ["subject"], parsed: true },
        "title" => { from: ["title"] },
        "resource_type" => { from: ["type"], parsed: true },
        "remote_files" => { from: ["thumbnail_url"], parsed: true }
      },
      # When empty, a default_field_mapping will be generated
      "Bulkrax::CsvParser" => {},
      'Bulkrax::BagitParser' => {},
      'Bulkrax::XmlParser' => {}
    }

    # Lambda to set the default field mapping
    conf.default_field_mapping = lambda do |field|
      return if field.blank?
      {
        field.to_s =>
        {
          from: [field.to_s],
          split: false,
          parsed: Bulkrax::ApplicationMatcher.method_defined?("parse_#{field}"),
          if: nil,
          excluded: false
        }
      }
    end

    # Properties that should not be used in imports. They are reserved for use by Hyrax.
    conf.reserved_properties = %w[
      create_date
      modified_date
      date_modified
      date_uploaded
      depositor
      arkivo_checksum
      has_model
      head
      label
      import_url
      on_behalf_of
      proxy_depositor
      owner
      state
      tail
      original_url
      relative_path
    ]

    # List of Questioning Authority properties that are controlled via YAML files in
    # the config/authorities/ directory. For example, the :rights_statement property
    # is controlled by the active terms in config/authorities/rights_statements.yml
    conf.qa_controlled_properties = %w[rights_statement license]
  end

  def api_definition
    @api_definition ||= ActiveSupport::HashWithIndifferentAccess.new(
      YAML.safe_load(
        ERB.new(
          File.read(Rails.root.join('config', 'bulkrax_api.yml'))
        ).result
      )
    )
  end

  DEFAULT_MULTI_VALUE_ELEMENT_JOIN_ON = ' | '
  DEFAULT_MULTI_VALUE_ELEMENT_SPLIT_ON = /\s*[:;|]\s*/.freeze

  # Responsible for stripping hidden characters from the given string.
  #
  # @param value [#to_s]
  # @return [String] with hidden characters removed
  #
  # @see https://github.com/samvera-labs/bulkrax/issues/688
  def normalize_string(value)
    # Removing [Byte Order Mark (BOM)](https://en.wikipedia.org/wiki/Byte_order_mark)
    value.to_s.delete("\xEF\xBB\xBF")
  end

  def fallback_user_for_importer_exporter_processing
    return User.batch_user if Bulkrax.hyrax_loaded? && User.respond_to?(:batch_user)

    raise "We have no fallback user available for Bulkrax.fallback_user_for_importer_exporter_processing"
  end

  # This class confirms to the Active::Support.serialize interface.  It's job is to ensure that we
  # don't have keys with the tricksy Byte Order Mark character.
  #
  # @see https://api.rubyonrails.org/classes/ActiveRecord/AttributeMethods/Serialization/ClassMethods.html#method-i-serialize
  class NormalizedJson
    def self.normalize_keys(hash)
      return hash unless hash.respond_to?(:each_pair)
      returning_value = {}
      hash.each_pair do |key, value|
        returning_value[Bulkrax.normalize_string(key)] = value
      end
      returning_value
    end

    # When we write the serialized data to the database, we "dump" the value into that database
    # column.
    def self.dump(value)
      JSON.dump(normalize_keys(value))
    end

    # When we load the serialized data from the database, we pass the database's value into "load"
    # function.
    #
    # rubocop:disable Security/JSONLoad
    def self.load(string)
      normalize_keys(JSON.load(string))
    end
    # rubocop:enable Security/JSONLoad
  end
end
# rubocop:disable Metrics/ModuleLength
