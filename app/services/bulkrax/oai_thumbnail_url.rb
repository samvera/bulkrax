# frozen_string_literal: true

module Bulkrax
  # Renders the OAI importer's "Thumbnail URL" setting as data; the setting is
  # never evaluated as code.
  #
  # A setting is either a plain URL, used exactly as written, or a URL that names
  # values from the record being harvested:
  #
  #   https://images.example.org/thumb/{field:dc:identifier}
  #   https://images.example.org/thumb?cover={field:dc:identifier}&label={field:dc:title}
  #   https://images.example.org/thumb/{header:identifier}
  #
  # +{field:NAME}+ names an element of the record's metadata and +{header:NAME}+ an
  # OAI header field, so a metadata identifier cannot be confused with the header's.
  # Names are looked up as literal keys (see {Bulkrax::OaiRecordFields}).
  #
  # Every setting must be an http(s) URL with a literal host and a usable port, whether
  # or not it names any values; a valid plain URL is used byte for byte.
  #
  # A selector may only appear in a path segment or a query value; the scheme, host
  # and port must be literal. Each value is encoded once for the component it lands
  # in, and the rendered URL is never rescanned, so feed text cannot introduce URL
  # delimiters, change the destination, or supply a selector of its own.
  class OaiThumbnailUrl
    # The setting cannot be used as written and the operator needs to change it.
    class InvalidTemplate < ::StandardError; end

    MIGRATION_HINT = 'Bulkrax no longer evaluates the OAI thumbnail URL. Use a plain http(s) URL, or name ' \
                     'a field from the feed, e.g. https://images.example.org/thumb/{field:dc:identifier}'

    LEGACY_SYNTAX = /<%|%>|\#\{/.freeze
    PLACEHOLDER = /\{(?:[^{}"]|#{OaiThumbnailTransforms::QUOTED_STRING})*\}/.freeze
    # Index of a hidden selector; the capture is the index into the placeholder store.
    PLACEHOLDER_TOKEN = /\{([0-9]+)\}/.freeze
    SELECTOR = /\A(field|header):([^\s|]+)\z/.freeze
    LITERAL_AUTHORITY = %r{\Ahttps?://[^\s/?\#]+}i.freeze

    # @param template [String] the importer's thumbnail_url setting
    # @param record [OAI::Record] the record being harvested
    # @return [String] the rendered URL
    # @raise [InvalidTemplate] when the setting is malformed
    # @raise [Bulkrax::OaiRecordFields::UnresolvedField] when the record cannot supply a named value
    def self.render(template:, record:)
      new(template).render(record: record)
    end

    # @param template [String]
    # @raise [InvalidTemplate]
    def initialize(template)
      @template = template.to_s
      @tokens = parse
    end

    # @param record [OAI::Record]
    # @return [String]
    def render(record:)
      fields = Bulkrax::OaiRecordFields.new(record)

      @tokens.map { |token| render_token(token, fields) }.join
    end

    private

    def render_token(token, fields)
      kind, *rest = token
      return rest.first if kind == :literal

      scope, name, component, transforms = rest
      value = fields.fetch(scope, name)
      value = transforms.apply(value) if transforms
      raise OaiRecordFields::UnresolvedField, "#{scope}:#{name} has no usable transformed value" unless value

      encode(value, component)
    end

    # Encodes for the component the value lands in, exactly once.
    def encode(value, component)
      case component
      when :query then CGI.escape(value)
      else encode_path_segment(value)
      end
    end

    # url_encode covers everything that could add or cross a URL delimiter, but it leaves dots alone,
    # and a segment of only dots would move the path when a server normalized it.
    def encode_path_segment(value)
      encoded = ERB::Util.url_encode(value)
      return encoded unless encoded.match?(/\A\.+\z/)

      encoded.gsub('.', '%2E')
    end

    def parse
      invalid!('uses template syntax Bulkrax no longer supports') if @template.match?(LEGACY_SYNTAX)

      # The authority is read from the setting as written, so a selector can never stand in
      # for the scheme, host or port, however the rest of the URL parses.
      authority, rest = authority_and_remainder

      # Hide quoted URL delimiters inside selectors from the URL parser. Tokens
      # are restored by index before parsing the selector, never after rendering.
      placeholders = []
      remainder = rest.gsub(PLACEHOLDER) { |placeholder| "{#{placeholders.push(placeholder).length - 1}}" }
      URI.parse(authority + remainder.gsub(PLACEHOLDER_TOKEN, 'x')) # Validate literal URL syntax without selector text.
      return [[:literal, @template]] unless templated?

      [[:literal, authority]] + component_tokens(remainder, placeholders)
    rescue URI::Error
      invalid!('is not a valid http(s) URL')
    end

    # @return [Array<String>] the literal authority and the remaining URL components
    # @raise [InvalidTemplate]
    def authority_and_remainder
      authority = @template[LITERAL_AUTHORITY]
      invalid!('must begin with a literal http(s) scheme, host and port') unless valid_authority?(authority)

      remainder = @template[authority.length..]
      return [authority, remainder] if remainder.empty? || remainder.start_with?('/', '?', '#')

      invalid!("must separate its host from the rest of the URL with '/', '?' or '#'")
    end

    def invalid!(reason)
      raise InvalidTemplate, "The OAI thumbnail URL #{reason}. #{MIGRATION_HINT}"
    end

    def valid_authority?(authority)
      return false if authority.nil? || braces?(authority) || authority.end_with?(':')

      uri = URI.parse(authority)
      uri.is_a?(URI::HTTP) && uri.host.present? && (1..65_535).cover?(uri.port)
    rescue URI::Error
      false
    end

    # Splits everything after the authority into its path, query and fragment.
    def component_tokens(remainder, placeholders)
      fragment_index = remainder.index('#')
      fragment = fragment_index ? remainder[fragment_index..] : ''
      path_and_query = fragment_index ? remainder[0...fragment_index] : remainder
      path, separator, query = path_and_query.partition('?')

      if braces?(fragment)
        raise InvalidTemplate, "#{@template.inspect} names a field in its fragment; only path segments " \
                               "and query values may name a field. #{MIGRATION_HINT}"
      end

      tokens = tokenize(path, :path, placeholders)
      tokens += [[:literal, separator]] + query_tokens(query, placeholders) if separator.present?
      tokens << [:literal, fragment] if fragment.present?
      tokens
    end

    def query_tokens(query, placeholders)
      query.split('&', -1).each_with_index.flat_map do |parameter, index|
        name, separator, value = parameter.partition('=')
        if braces?(name)
          raise InvalidTemplate, "#{@template.inspect} names a field outside a query value; only path " \
                                 "segments and query values may name a field. #{MIGRATION_HINT}"
        end

        tokens = index.positive? ? [[:literal, '&']] : []
        tokens << [:literal, name + separator] if (name + separator).present?
        tokens + tokenize(value, :query, placeholders)
      end
    end

    def tokenize(text, component, placeholders)
      tokens = []
      position = 0

      while (match = PLACEHOLDER_TOKEN.match(text, position))
        tokens << literal_token(text[position...match.begin(0)])
        tokens << selector_token(placeholders.fetch(match[1].to_i), component)
        position = match.end(0)
      end
      tokens << literal_token(text[position..])

      tokens.compact
    end

    def literal_token(text)
      return nil if text.blank?
      raise InvalidTemplate, "#{@template.inspect} has an unmatched '{' or '}'. #{MIGRATION_HINT}" if braces?(text)

      [:literal, text]
    end

    def selector_token(placeholder, component)
      selector, pipe, pipeline = placeholder[1..-2].partition('|')
      match = SELECTOR.match(pipe.empty? ? selector : selector.rstrip)
      raise InvalidTemplate, "#{placeholder} is not a field or header selector. #{MIGRATION_HINT}" if match.nil?

      scope = match[1].to_sym
      name = match[2]
      if scope == :header && !Bulkrax::OaiRecordFields.header_fields.include?(name)
        raise InvalidTemplate, "#{placeholder} is not an OAI header field; the header fields are " \
                               "#{Bulkrax::OaiRecordFields.header_fields.join(', ')}. #{MIGRATION_HINT}"
      end

      transforms = OaiThumbnailTransforms.new(pipe + pipeline) unless pipe.empty?
      [:selector, scope, name, component, transforms]
    rescue OaiThumbnailTransforms::InvalidPipeline => e
      raise InvalidTemplate, "#{e.message}. #{MIGRATION_HINT}"
    end

    def templated?
      braces?(@template)
    end

    def braces?(text)
      text.to_s.match?(/[{}]/)
    end
  end
end
