# frozen_string_literal: true

RSpec.describe(SOUP::Package) do
  describe '.sanitize_description' do
    it 'returns nil for nil input' do
      expect(described_class.sanitize_description(nil)).to(be_nil)
    end

    it 'returns nil for empty string input' do
      expect(described_class.sanitize_description('')).to(be_nil)
    end

    it 'returns nil for empty string with first_sentence' do
      expect(described_class.sanitize_description('', first_sentence: true)).to(be_nil)
    end

    it 'returns nil when first_sentence splits to empty result' do
      expect(described_class.sanitize_description("\n", first_sentence: true)).to(be_nil)
    end

    it 'extracts first sentence when first_sentence is true' do
      text = 'First sentence. Second sentence'
      expect(described_class.sanitize_description(text, first_sentence: true)).to(eq('First sentence'))
    end

    it 'extracts first line when first_sentence is true' do
      text = "First line\nSecond line"
      expect(described_class.sanitize_description(text, first_sentence: true)).to(eq('First line'))
    end

    it 'wraps URLs in angle brackets' do
      text = 'Visit https://example.com for details'
      expect(described_class.sanitize_description(text)).to(eq('Visit <https://example.com> for details'))
    end

    it 'wraps http URLs in angle brackets' do
      text = 'Visit http://example.com for details'
      expect(described_class.sanitize_description(text)).to(eq('Visit <http://example.com> for details'))
    end

    it 'strips markdown characters when strip_markdown is true' do
      text = '_bold_ [link](url) !image |table|'
      expect(described_class.sanitize_description(text, strip_markdown: true)).to(eq('bold link(url) image table'))
    end

    it 'applies first_sentence and strip_markdown together' do
      text = '_First_ sentence. Second sentence'
      result = described_class.sanitize_description(text, first_sentence: true, strip_markdown: true)
      expect(result).to(eq('First sentence'))
    end

    it 'replaces reference links with their text' do
      text = 'Implementation of [JSON Patch][1] and [JSON Pointer][2] RFC.'
      expect(described_class.sanitize_description(text, first_sentence: true)).to(eq('Implementation of JSON Patch and JSON Pointer RFC.'))
    end

    it 'drops reference labels when strip_markdown is true' do
      text = 'Implementation of [JSON Patch][1] and [JSON Pointer][2] RFC.'
      expect(described_class.sanitize_description(text, strip_markdown: true)).to(eq('Implementation of JSON Patch and JSON Pointer RFC.'))
    end

    it 'replaces collapsed and image references with their text' do
      text = '![Logo][logo] for [JSON Patch][]'
      expect(described_class.sanitize_description(text)).to(eq('Logo for JSON Patch'))
    end

    it 'leaves no dangling bracket when the first sentence ends inside reference link text' do
      text = 'Client for [Acme Inc. API][1]'
      expect(described_class.sanitize_description(text, first_sentence: true)).to(eq('Client for Acme Inc'))
    end

    it 'keeps brackets that are not reference links' do
      text = '[WIP] Reads `hash[a][b]` values'
      expect(described_class.sanitize_description(text)).to(eq(text))
    end
  end

  describe '#initialize' do
    it 'raises on nil package' do
      expect { described_class.new(nil) }
        .to(raise_error('No package specified!'))
    end

    context 'with default values' do
      let(:package) { described_class.new('test-package') }

      it 'sets package name and empty string defaults', :aggregate_failures do
        expect(package.package).to(eq('test-package'))
        expect(package.file).to(eq(''))
        expect(package.language).to(eq(''))
        expect(package.version).to(eq(''))
        expect(package.license).to(eq(''))
      end

      it 'sets remaining empty string defaults', :aggregate_failures do
        expect(package.description).to(eq(''))
        expect(package.website).to(eq(''))
        expect(package.last_verified_at).to(eq(''))
        expect(package.risk_level).to(eq(''))
        expect(package.requirements).to(eq(''))
      end

      it 'sets verification_reasoning and dependency defaults', :aggregate_failures do
        expect(package.verification_reasoning).to(eq(''))
        expect(package.dependency).to(be(false))
      end
    end
  end

  describe '#as_json' do
    let(:package) { described_class.new('test-package') }

    context 'when file and dependency are set' do
      before do
        package.file = 'Gemfile.lock'
        package.dependency = true
      end

      it 'excludes file and dependency fields', :aggregate_failures do
        json = package.as_json
        expect(json).not_to(have_key(:file))
        expect(json).not_to(have_key(:dependency))
      end
    end

    context 'when all fields are populated' do
      before do
        package.language = 'Ruby'
        package.version = '1.0.0'
        package.license = 'MIT'
        package.description = 'A test package'
        package.website = 'https://example.com'
      end

      it 'includes all other fields', :aggregate_failures do
        expect(package.as_json[:language]).to(eq('Ruby'))
        expect(package.as_json[:package]).to(eq('test-package'))
        expect(package.as_json[:version]).to(eq('1.0.0'))
        expect(package.as_json[:license]).to(eq('MIT'))
        expect(package.as_json[:description]).to(eq('A test package'))
      end

      it 'includes the website field' do
        json = package.as_json
        expect(json[:website]).to(eq('https://example.com'))
      end
    end
  end

  describe '#to_json' do
    let(:package) do
      p = described_class.new('test-package')
      p.language = 'Ruby'
      p
    end

    it 'returns valid JSON string', :aggregate_failures do
      parsed = JSON.parse(package.to_json)
      expect(parsed['package']).to(eq('test-package'))
      expect(parsed['language']).to(eq('Ruby'))
    end
  end

  describe '#key' do
    def package_in(language)
      package = described_class.new('json')
      package.language = language
      package
    end

    it 'qualifies the package name with its language' do
      expect(package_in('Ruby').key).to(eq('Ruby:json'))
    end

    it 'differs for same-named packages from different ecosystems' do
      expect(package_in('Ruby').key).not_to(eq(package_in('JS').key))
    end
  end

  describe '#verified?' do
    subject(:package) { described_class.new('test-package') }

    it 'is false on a freshly constructed package' do
      expect(package.verified?).to(be(false))
    end

    it 'is false when only some verification fields are set', :aggregate_failures do
      package.last_verified_at = '2026-01-01'
      package.risk_level = 'Low'
      expect(package.verified?).to(be(false))
      package.requirements = 'Required for HTTP'
      expect(package.verified?).to(be(false))
    end

    it 'is true once all four verification fields are non-empty' do
      package.last_verified_at = '2026-01-01'
      package.risk_level = 'Low'
      package.requirements = 'Required for HTTP'
      package.verification_reasoning = 'Well known'
      expect(package.verified?).to(be(true))
    end
  end
end
