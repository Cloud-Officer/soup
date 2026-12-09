# frozen_string_literal: true

RSpec.describe(SOUP::ManualParser) do
  subject(:parser) { described_class.new }

  let(:entries) do
    [
      {
        package: 'tiptap-pro',
        file: 'vendor/javascript/tiptap-pro.js',
        language: 'JS',
        version: '1.0.0',
        license: 'Commercial',
        description: 'Tiptap Pro toolkit',
        website: 'https://tiptap.dev/',
        risk_level: 'Low',
        requirements: 'Editor toolkit',
        verification_reasoning: 'Commercial subscription'
      },
      {
        package: 'prismjs',
        file: 'app/javascript/prism.js',
        version: '1.30.0',
        license: 'MIT'
      }
    ]
  end

  let(:file) { write_fixture('config/soup-manual.json', entries.to_json) }

  let(:packages) do
    result = {}
    parser.parse(file, result)
    result
  end

  it 'builds packages for each declared entry', :aggregate_failures do
    expect(packages.keys).to(contain_exactly('JS:tiptap-pro', 'JS:prismjs'))
    expect(packages['JS:tiptap-pro'].license).to(eq('Commercial'))
    expect(packages['JS:tiptap-pro'].file).to(eq('vendor/javascript/tiptap-pro.js'))
    expect(packages['JS:tiptap-pro'].dependency).to(be(false))
  end

  it 'carries pre-declared verification fields through', :aggregate_failures do
    expect(packages['JS:tiptap-pro'].risk_level).to(eq('Low'))
    expect(packages['JS:tiptap-pro'].verification_reasoning).to(eq('Commercial subscription'))
  end

  it 'defaults language to JS when unspecified' do
    expect(packages['JS:prismjs'].language).to(eq('JS'))
  end

  describe 'an entry sharing its key with a lockfile entry' do
    let(:lockfile_entry) do
      package = SOUP::Package.new('tiptap-pro')
      package.file = '/repo/vendor/js-build/package-lock.json'
      package.language = 'JS'
      package.version = '2.0.0'
      package.license = 'MIT'
      package.description = 'From the registry'
      package.website = 'https://registry.example/tiptap-pro'
      package.dependency = true
      package
    end

    let(:packages) do
      result = { lockfile_entry.key => lockfile_entry }
      parser.parse(file, result)
      result
    end

    it 'keeps the resolved lockfile version, license, description and website', :aggregate_failures do
      merged = packages['JS:tiptap-pro']
      expect(merged).to(be(lockfile_entry))
      expect([merged.version, merged.license, merged.description, merged.website])
        .to(eq(['2.0.0', 'MIT', 'From the registry', 'https://registry.example/tiptap-pro']))
    end

    it 'takes the manual file and verification fields and clears the dependency flag', :aggregate_failures do
      merged = packages['JS:tiptap-pro']
      expect(merged.file).to(eq('vendor/javascript/tiptap-pro.js'))
      expect([merged.risk_level, merged.requirements, merged.verification_reasoning])
        .to(eq(['Low', 'Editor toolkit', 'Commercial subscription']))
      expect(merged.dependency).to(be(false))
    end

    it 'leaves the verification fields alone when the manual entry omits them' do
      lockfile_entry.risk_level = 'High'
      entries.first.delete(:risk_level)
      expect(packages['JS:tiptap-pro'].risk_level).to(eq('High'))
    end

    it 'stores a manual entry with no lockfile match unchanged', :aggregate_failures do
      expect(packages['JS:prismjs'].version).to(eq('1.30.0'))
      expect(packages['JS:prismjs'].file).to(eq('app/javascript/prism.js'))
    end

    context 'when the lockfile entry is unresolved' do
      before do
        lockfile_entry.unresolved = true
        lockfile_entry.license = SOUP::BaseParser::NOASSERTION_LICENSE
        lockfile_entry.description = nil
        lockfile_entry.website = 'https://kept.example/'
      end

      it 'fills the missing license and description from the manual entry but keeps the lockfile version and website', :aggregate_failures do
        merged = packages['JS:tiptap-pro']
        expect([merged.version, merged.license, merged.description, merged.website])
          .to(eq(['2.0.0', 'Commercial', 'Tiptap Pro toolkit', 'https://kept.example/']))
      end

      it 'keeps NOASSERTION when the manual entry declares no license' do
        entries.first.delete(:license)
        expect(packages['JS:tiptap-pro'].license).to(eq(SOUP::BaseParser::NOASSERTION_LICENSE))
      end
    end
  end

  context 'when the file is not a JSON array' do
    let(:file) { write_fixture('config/soup-manual.json', '{}') }

    it 'raises' do
      expect { packages }
        .to(raise_error(SOUP::InvalidLockfileError, /must contain a JSON array/))
    end
  end

  context 'when an entry has no package name' do
    let(:file) { write_fixture('config/soup-manual.json', [{ version: '1.0.0' }].to_json) }

    it 'raises' do
      expect { packages }
        .to(raise_error(SOUP::InvalidLockfileError, /non-empty/))
    end
  end
end
