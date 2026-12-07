# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Bulkrax::OaiThumbnailUrl do
  let(:record) { double(header: double(identifier: 'oai:archive:MS42', datestamp: '2026-01-02 03:04:05')) }

  def render(template)
    described_class.render(template: template, record: record)
  end

  it 'uses the class-level header list for validation and lookup' do
    fields = Bulkrax::OaiRecordFields
    original = fields.header_fields
    fields.header_fields = %w[datestamp]

    expect { render('https://images.example.org/{header:identifier}') }.to raise_error(described_class::InvalidTemplate)
    expect { fields.new(record).fetch(:header, 'identifier') }.to raise_error(fields::UnresolvedField)
    expect(render('https://images.example.org/{header:datestamp}')).to eq('https://images.example.org/2026-01-02%2003%3A04%3A05')
  ensure
    fields.header_fields = original if original
  end

  it 'selects a positive position starting at one' do
    expect(render('https://images.example.org/{header:identifier | split(":", 2)}')).to eq('https://images.example.org/archive')
  end

  it 'selects a negative position from the end and applies pipes left to right' do
    url = 'https://images.example.org/{header:identifier | split(":", -1) | downcase}'
    expect(render(url)).to eq('https://images.example.org/ms42')
  end

  it 'removes exact prefixes and suffixes' do
    url = 'https://images.example.org/{header:identifier | remove_prefix("oai:") | remove_suffix(":MS42")}'
    expect(render(url)).to eq('https://images.example.org/archive')
  end

  it 'handles URL delimiters inside quoted arguments and encodes replacement text once' do
    url = 'https://images.example.org/?id={header:identifier | replace(":", "&=#?/")}&size=L#thumb'
    expect(render(url)).to eq('https://images.example.org/?id=oai%26%3D%23%3F%2Farchive%26%3D%23%3F%2FMS42&size=L#thumb')
  end

  it 'treats a space separator literally and accepts an explicit positive sign' do
    expect(render('https://images.example.org/{header:datestamp | split(" ", +1)}')).to eq('https://images.example.org/2026-01-02')
  end

  it 'treats a multi-character separator as literal text' do
    url = 'https://images.example.org/{header:identifier | replace(":", ".+") | split(".+", -2)}'
    expect(render(url)).to eq('https://images.example.org/archive')
  end

  it 'counts empty pieces when selecting a position' do
    url = 'https://images.example.org/{header:identifier | replace(":", "::") | split(":", 3)}'
    expect(render(url)).to eq('https://images.example.org/archive')
  end

  it 'does not interpret replacement backslashes or braces' do
    url = 'https://images.example.org/{header:identifier | split(":", -1) | replace("MS", "{x}\\\\1")}'
    expect(render(url)).to eq('https://images.example.org/%7Bx%7D%5C142')
  end

  ['split(":", 0)', 'split("", 1)', 'split(":", "1")', 'split(":", 1.5)', 'split(":")', 'replace("", "x")',
   'downcase("x")', 'unknown', ''].each do |pipeline|
    it "rejects malformed or unsupported transform #{pipeline.inspect}" do
      expect { render("https://images.example.org/{header:identifier | #{pipeline}}") }
        .to raise_error(described_class::InvalidTemplate)
    end
  end

  ['split(":", -4)', 'split(":", 4)', 'replace("MS42", "") | split(":", -1)'].each do |pipeline|
    it "treats an absent or empty result as unresolved: #{pipeline}" do
      expect { render("https://images.example.org/{header:identifier | #{pipeline}}") }
        .to raise_error(Bulkrax::OaiRecordFields::UnresolvedField)
    end
  end

  it 'still rejects a transform in the URL authority' do
    expect { render('https://{header:identifier | downcase}.example.org/thumb') }.to raise_error(described_class::InvalidTemplate)
  end

  it 'still rejects a transform in a query parameter name' do
    expect { render('https://images.example.org/?{header:identifier | replace(":", "&=?")}=1') }
      .to raise_error(described_class::InvalidTemplate)
  end

  describe 'a setting with no selectors' do
    ['https://images.example.org/thumb.png',
     'http://images.example.org',
     'http://images.example.org/',
     'https://images.example.org:8443/thumb.png?size=L&flag#top',
     'https://images.example.org/thumb/../cover.png',
     'https://images.example.org/caf%C3%A9%20thumb.png?q=a%26b'].each do |url|
      it "renders #{url.inspect} byte for byte" do
        expect(render(url)).to eq(url)
      end
    end

    ['file:///srv/thumbs/default.png',
     'ftp://images.example.org/thumb.png',
     'data:image/png;base64,AAAA',
     'images.example.org/thumb.png',
     '/thumbs/default.png',
     '//images.example.org/thumb.png',
     'https:///thumb.png',
     'https://images.example.org:/thumb.png',
     'https://images.example.org:abc/thumb.png',
     'https://images.example.org:70000/thumb.png',
     'https://images.example.org/thumb .png',
     "https://images.example.org/thumb\t.png",
     'https://images.example.org/thumb%zz.png',
     'not a url at all'].each do |setting|
      it "rejects #{setting.inspect} with migration guidance" do
        expect { render(setting) }.to raise_error(described_class::InvalidTemplate, /\{field:/)
      end
    end
  end

  describe 'the authority boundary' do
    ['https://images.example.org {header:identifier}',
     "https://images.example.org\t{header:identifier}",
     'https://images.example.org thumb/{header:identifier}',
     'https://images.example.org:8443 /{header:identifier}'].each do |template|
      it "rejects #{template.inspect} rather than inferring a path" do
        expect { render(template) }.to raise_error(described_class::InvalidTemplate, /'\/', '\?' or '#'/)
      end
    end

    it 'rejects whitespace inside a templated path' do
      expect { render('https://images.example.org/a b/{header:identifier}') }
        .to raise_error(described_class::InvalidTemplate, /not a valid http\(s\) URL/)
    end

    it 'accepts a selector in a path segment at the boundary' do
      expect(render('https://images.example.org/{header:identifier}')).to eq('https://images.example.org/oai%3Aarchive%3AMS42')
    end

    it 'accepts a selector in a query value at the boundary' do
      expect(render('https://images.example.org?id={header:identifier}')).to eq('https://images.example.org?id=oai%3Aarchive%3AMS42')
    end

    it 'accepts quoted whitespace in a transform argument next to the boundary' do
      expect(render('https://images.example.org/{header:datestamp | replace(" ", "T") | split("T", 2)}'))
        .to eq('https://images.example.org/03%3A04%3A05')
    end

    it 'accepts a quoted URL delimiter in a transform argument' do
      expect(render('https://images.example.org/?id={header:identifier | replace(":", " / ")}'))
        .to eq('https://images.example.org/?id=oai+%2F+archive+%2F+MS42')
    end
  end

  describe 'the rendered URL' do
    ['https://images.example.org/{header:identifier}',
     'https://images.example.org:8443/thumb/{header:identifier}?size=L',
     'https://images.example.org/?id={header:identifier | split(":", -1)}#top'].each do |template|
      it "keeps the scheme, host and port of #{template.inspect}" do
        rendered = URI.parse(render(template))
        literal = URI.parse(template[described_class::LITERAL_AUTHORITY])

        expect([rendered.scheme, rendered.host, rendered.port]).to eq([literal.scheme, literal.host, literal.port])
      end
    end
  end
end
