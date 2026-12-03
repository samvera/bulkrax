# frozen_string_literal: true

module Bulkrax
  # A bounded pipeline of literal text operations, never Ruby expressions.
  class OaiThumbnailTransforms
    class InvalidPipeline < StandardError; end

    QUOTED_STRING = %r{"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"}.freeze
    ARGUMENTS = {
      'split' => [:string, :position].freeze,
      'downcase' => [].freeze,
      'remove_prefix' => [:string].freeze,
      'remove_suffix' => [:string].freeze,
      'replace' => [:string, :string].freeze
    }.freeze
    MAX_STEPS = 8
    MAX_ARGUMENT_BYTES = 128
    MAX_VALUE_BYTES = 16_384

    def initialize(pipeline)
      @scanner = StringScanner.new(pipeline)
      @steps = parse
    end

    def apply(value)
      @steps.each do |name, arguments|
        return nil if value.blank? || value.bytesize > MAX_VALUE_BYTES

        value = transform(value, name, arguments)
      end
      value if value.present? && value.bytesize <= MAX_VALUE_BYTES
    end

    private

    def parse
      steps = []
      until @scanner.eos?
        consume(/\|/)
        @scanner.skip(/\s*/)
        name = @scanner.scan(/[a-z_]+/)
        types = ARGUMENTS[name]
        raise InvalidPipeline, 'Unknown thumbnail transform' unless types
        raise InvalidPipeline, 'Too many thumbnail transforms' if steps.size >= MAX_STEPS

        arguments = types.empty? ? [] : parse_arguments(types)
        raise InvalidPipeline, 'Search text must not be empty' if %w[split replace].include?(name) && arguments.first.empty?

        steps << [name, arguments]
        @scanner.skip(/\s*/)
      end
      steps
    end

    def parse_arguments(types)
      consume(/\(/)
      arguments = types.each_with_index.map do |type, index|
        consume(/,/) unless index.zero?
        @scanner.skip(/\s*/)
        type == :string ? parse_string : parse_position
      end
      consume(/\)/)
      arguments
    end

    def consume(pattern)
      @scanner.skip(/\s*/)
      raise InvalidPipeline, 'Malformed thumbnail transform' unless @scanner.skip(pattern)
    end

    def parse_string
      token = @scanner.scan(QUOTED_STRING)
      raise InvalidPipeline, 'Expected a double-quoted string' unless token

      value = JSON.parse(token)
      raise InvalidPipeline, 'Thumbnail transform argument is too long' if value.bytesize > MAX_ARGUMENT_BYTES

      value
    rescue JSON::ParserError
      raise InvalidPipeline, 'Invalid escape in thumbnail transform string'
    end

    def parse_position
      token = @scanner.scan(/[+-]?[0-9]{1,9}/)
      raise InvalidPipeline, 'Split position must be a nonzero integer' unless token

      position = Integer(token, 10)
      raise InvalidPipeline, 'Split position must be a nonzero integer' if position.zero?

      position
    end

    def transform(value, name, arguments)
      case name
      when 'split' then split_at(value, *arguments)
      when 'downcase' then value.downcase
      when 'remove_prefix' then value.delete_prefix(arguments.first)
      when 'remove_suffix' then value.delete_suffix(arguments.first)
      when 'replace' then value.gsub(arguments.first) { arguments.last }
      end
    end

    def split_at(value, separator, position)
      # A string separator of one space has special behavior in Ruby's split.
      # An escaped internal pattern keeps every separator literal.
      index = position.positive? ? position - 1 : position
      value.split(Regexp.new(Regexp.escape(separator)), -1)[index]
    end
  end
end
