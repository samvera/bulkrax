# frozen_string_literal: true

module Bulkrax
  # A read only index of the values an OAI record carries, built from the record's
  # already parsed XML.
  #
  # Field names are independent of the importer's mappings. Any scalar element
  # can be named. A name must resolve to one namespace URI and local name. Prefix
  # aliases for the same URI refer to the same field. For repeated fields, the
  # first nonblank value in document order wins.
  #
  # @see Bulkrax::OaiThumbnailUrl
  class OaiRecordFields
    # This record does not carry a usable value for the named field.
    class UnresolvedField < ::StandardError; end

    class_attribute :header_fields, instance_accessor: false, default: %w[identifier datestamp setSpec status].freeze

    # @param record [OAI::Record]
    def initialize(record)
      @record = record
    end

    # @param scope [:field, :header] :field for the record's metadata, :header for the OAI header
    # @param name [String] a qualified name as written in the feed (e.g. "dc:title"), a bare local
    #        name, or - for the :header scope - one of {header_fields}
    # @return [String] the value, as text
    # @raise [UnresolvedField] when the record has no single nonblank value for the name
    def fetch(scope, name)
      value = scope == :header ? header_value(name) : metadata_value(name)
      raise UnresolvedField, "#{scope}:#{name} is blank for this record" if value.blank?

      value
    end

    private

    def header_value(name)
      raise UnresolvedField, "header:#{name} is not an OAI header field" unless self.class.header_fields.include?(name)

      case name
      when 'identifier' then text_of(@record.header.identifier)
      when 'datestamp' then text_of(@record.header.datestamp)
      when 'status' then text_of(@record.header.status)
      when 'setSpec' then Array.wrap(@record.header.set_spec).map { |set| text_of(set) }.detect(&:present?)
      end
    end

    def metadata_value(name)
      candidates = index.fetch(:by_name).fetch(name, [])
      raise UnresolvedField, "field:#{name} is not in this record" if candidates.empty?

      raise UnresolvedField, "field:#{name} is ambiguous across XML namespaces" if candidates.length > 1

      index.fetch(:values)[candidates.first]
    end

    def index
      @index ||= build_index
    end

    def build_index
      values = {}
      by_name = Hash.new { |names, name| names[name] = [] }

      each_scalar_element(@record.metadata) do |node|
        local_name = node.name.to_s
        namespace = namespace_of(node)
        key = [namespace&.href.presence, local_name]
        prefix = namespace&.prefix.presence
        register_name(by_name, local_name, key)
        register_name(by_name, "#{prefix}:#{local_name}", key) if prefix

        values[key] ||= text_of(node).presence
      end

      { values: values, by_name: by_name }
    end

    def register_name(by_name, name, key)
      keys = by_name[name]
      keys << key unless keys.include?(key)
    end

    # @yieldparam node [Object<#name, #content>] an element without element children
    def each_scalar_element(node, &block)
      element_children(node).each do |child|
        if element_children(child).empty?
          yield(child)
        else
          each_scalar_element(child, &block)
        end
      end
    end

    def element_children(node)
      return [] unless node.respond_to?(:children)

      node.children.select { |child| element?(child) }
    end

    def element?(node)
      return node.element? if node.respond_to?(:element?)

      node.respond_to?(:node_type) && node.node_type == :element
    end

    def namespace_of(node)
      return node.namespace if node.respond_to?(:namespace)

      node.namespaces.namespace
    end

    def text_of(node)
      text = if node.respond_to?(:content)
               node.content
             elsif node.respond_to?(:text)
               node.text
             else
               node
             end
      text.to_s.strip
    end
  end
end
