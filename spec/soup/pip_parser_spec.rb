# frozen_string_literal: true

RSpec.describe(SOUP::PIPParser) do
  subject(:parser) { described_class.new }

  let(:requirements_content) do
    <<~TXT
      requests==2.31.0
      # this is a comment
      flask==3.0.0;python_version>="3.8"

      boto3[crt]==1.34.0
    TXT
  end

  let(:requests_response) do
    {
      info: {
        summary: 'HTTP library. For humans.',
        home_page: 'https://requests.readthedocs.io ',
        classifiers: ['License :: OSI Approved :: Apache Software License'],
        license: ''
      }
    }.to_json
  end

  let(:flask_response) do
    {
      info: {
        summary: 'Flask web framework',
        home_page: 'https://flask.palletsprojects.com',
        classifiers: [],
        license: "BSD-3-Clause\nSome additional text"
      }
    }.to_json
  end

  let(:boto3_response) do
    {
      info: {
        summary: 'AWS SDK for Python',
        home_page: 'https://aws.amazon.com/sdk-for-python/',
        classifiers: ['License :: OSI Approved :: Apache Software License'],
        license: 'Apache-2.0'
      }
    }.to_json
  end

  def requirements_path
    write_fixture('requirements.in', requirements_in_content) unless requirements_in_content.nil?
    write_fixture('requirements.txt', requirements_content)
  end

  def requirements_in_content = nil

  context 'when parsing all three packages' do
    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
      stub_request(:get, 'https://pypi.org/pypi/flask/3.0.0/json')
        .to_return(status: 200, body: flask_response)
      stub_request(:get, 'https://pypi.org/pypi/boto3/1.34.0/json')
        .to_return(status: 200, body: boto3_response)
    end

    let(:packages) do
      result = {}
      parser.parse(requirements_path, result)
      result
    end

    it 'parses requirements line by line, skips comments and empty lines', :aggregate_failures do
      expect(packages).to(have_key('Python:requests'))
      expect(packages).to(have_key('Python:flask'))
      expect(packages).to(have_key('Python:boto3[crt]'))
      expect(packages.size).to(eq(3))
    end

    it 'strips environment markers from line' do
      expect(packages['Python:flask'].version).to(eq('3.0.0'))
    end

    it 'strips extras brackets from package name in URL' do
      packages
      expect(a_request(:get, 'https://pypi.org/pypi/boto3/1.34.0/json')).to(have_been_made)
    end

    it 'extracts license from classifiers first' do
      expect(packages['Python:requests'].license).to(eq('Apache Software License'))
    end

    it 'falls back to license field when classifiers are empty' do
      expect(packages['Python:flask'].license).to(eq('BSD-3-Clause'))
    end

    it 'sets language to Python' do
      expect(packages['Python:requests'].language).to(eq('Python'))
    end
  end

  context 'when .in file exists for dependency detection' do
    let(:requirements_in_content) { "requests\n"                       }
    let(:requirements_content)    { "requests==2.31.0\nflask==3.0.0\n" }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
      stub_request(:get, 'https://pypi.org/pypi/flask/3.0.0/json')
        .to_return(status: 200, body: flask_response)
    end

    it 'uses .in file for dependency detection if it exists', :aggregate_failures do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:requests'].dependency).to(be(false))
      expect(packages['Python:flask'].dependency).to(be(true))
    end
  end

  context 'when the pinned release and the latest release have different metadata' do
    let(:requirements_content) { "requests==2.31.0\n" }
    let(:packages) { {} }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
      stub_request(:get, 'https://pypi.org/pypi/requests/json')
        .to_return(status: 200, body: { info: { summary: 'Relicensed', license_expression: 'BUSL-1.1' } }.to_json)
    end

    it 'records the pinned release metadata and never queries the latest release', :aggregate_failures do
      parser.parse(requirements_path, packages)
      expect(packages['Python:requests']).to(have_attributes(license: 'Apache Software License', description: 'HTTP library'))
      expect(a_request(:get, 'https://pypi.org/pypi/requests/json')).not_to(have_been_made)
    end
  end

  context 'when the pinned release is not on PyPI' do
    let(:requirements_content) { "requests==2.31.0\n" }
    let(:packages) { {} }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json').to_return(status: 404, body: 'Not Found')
      stub_request(:get, 'https://pypi.org/pypi/requests/json').to_return(status: 200, body: flask_response)
    end

    it 'warns and falls back to the latest release metadata', :aggregate_failures do
      expect { parser.parse(requirements_path, packages) }
        .to(output(%r{requests==2\.31\.0 not found on PyPI \(HTTP 404, url=https://pypi\.org/pypi/requests/2\.31\.0/json\); recording metadata from the latest release instead}).to_stderr)
      expect(packages['Python:requests']).to(have_attributes(version: '2.31.0', license: 'BSD-3-Clause', unresolved: false))
    end
  end

  context 'when neither the pinned release nor the project is on PyPI' do
    let(:requirements_content) { "requests==2.31.0\n" }
    let(:packages) { {} }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json').to_return(status: 404, body: 'Not Found')
      stub_request(:get, 'https://pypi.org/pypi/requests/json').to_return(status: 404, body: 'Not Found')
    end

    it 'warns and records the package as unresolved', :aggregate_failures do
      expect { parser.parse(requirements_path, packages) }
        .to(output(%r{HTTP 404.*requests==2\.31\.0.*url=https://pypi\.org/pypi/requests/json}m).to_stderr)
      expect(packages['Python:requests']).to(have_attributes(version: '2.31.0', language: 'Python', license: 'NOASSERTION'))
      expect(packages['Python:requests'].unresolved).to(be(true))
    end
  end

  context 'when the pinned release lookup returns a non-404 error' do
    let(:requirements_content) { "requests==2.31.0\n" }
    let(:packages) { {} }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json').to_return(status: 503, body: 'Service Unavailable')
      stub_request(:get, 'https://pypi.org/pypi/requests/json').to_return(status: 200, body: requests_response)
    end

    it 'warns, records the package as unresolved and does not fall back to the latest release', :aggregate_failures do
      expect { parser.parse(requirements_path, packages) }
        .to(output(/HTTP 503.*requests==2\.31\.0/m).to_stderr)
      expect(packages['Python:requests'].unresolved).to(be(true))
      expect(a_request(:get, 'https://pypi.org/pypi/requests/json')).not_to(have_been_made)
    end
  end

  context 'when the registry returns a 200 that is not JSON' do
    let(:requirements_content) { "requests==2.31.0\n" }
    let(:packages) { {} }

    before { stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json').to_return(status: 200, body: '<html>proxy</html>') }

    it 'warns and records the package as unresolved', :aggregate_failures do
      expect { parser.parse(requirements_path, packages) }
        .to(output(/Skipping requests==2\.31\.0: registry response is not a JSON object/).to_stderr)
      expect(packages['Python:requests']).to(have_attributes(version: '2.31.0', license: 'NOASSERTION', unresolved: true))
    end
  end

  context 'when the registry response has no info object' do
    let(:requirements_content) { "requests==2.31.0\n" }
    let(:packages) { {} }

    before { stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json').to_return(status: 200, body: '{"info":null}') }

    it 'warns and records the package as unresolved', :aggregate_failures do
      expect { parser.parse(requirements_path, packages) }
        .to(output(/Skipping requests==2\.31\.0: registry response has no info object/).to_stderr)
      expect(packages['Python:requests']).to(have_attributes(version: '2.31.0', license: 'NOASSERTION', unresolved: true))
    end
  end

  context 'when the registry times out' do
    let(:requirements_content) { "requests==2.31.0\n" }
    let(:packages) { {} }

    before { stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json').to_timeout }

    it 'records the package as unresolved instead of aborting the scan', :aggregate_failures do
      expect { parser.parse(requirements_path, packages) }
        .not_to(raise_error)
      expect(packages['Python:requests']).to(have_attributes(version: '2.31.0', language: 'Python', license: 'NOASSERTION'))
      expect(packages['Python:requests'].unresolved).to(be(true))
    end

    it 'names the package as name==version in the skip warning' do
      expect { parser.parse(requirements_path, packages) }
        .to(output(/Skipping requests==2\.31\.0: network error after retries/).to_stderr)
    end
  end

  context 'when the lockfile lives in a directory whose name contains ".txt"' do
    let(:requirements_in_content) { "requests\n"                       }
    let(:requirements_content)    { "requests==2.31.0\nflask==3.0.0\n" }

    def requirements_path
      write_fixture('my.txt.d/requirements.in', requirements_in_content)
      write_fixture('my.txt.d/requirements.txt', requirements_content)
    end

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
      stub_request(:get, 'https://pypi.org/pypi/flask/3.0.0/json')
        .to_return(status: 200, body: flask_response)
    end

    it 'still resolves the sibling requirements.in without corrupting the path', :aggregate_failures do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:requests'].dependency).to(be(false))
      expect(packages['Python:flask'].dependency).to(be(true))
    end
  end

  context 'when a transitive package name is a substring of a declared requirement' do
    let(:requirements_in_content) { "requests-oauthlib\n" }
    let(:requirements_content) { "requests==2.31.0\n" }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
    end

    it 'classifies the substring package as transitive' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:requests'].dependency).to(be(true))
    end
  end

  # The .in / lockfile names are compared with PEP 503 normalization, so a
  # declared "Flask_Login" still matches the resolved "flask-login".
  context 'when the declared name differs only by case and separators' do
    let(:requirements_in_content) { "Flask_Login\n" }
    let(:requirements_content) { "flask-login==0.6.3\n" }

    before do
      stub_request(:get, 'https://pypi.org/pypi/flask-login/0.6.3/json')
        .to_return(status: 200, body: flask_response)
    end

    it 'classifies the normalized match as a direct dependency' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:flask-login'].dependency).to(be(false))
    end
  end

  context 'when home_page is nil' do
    let(:requirements_content) { "simple==1.0.0\n" }

    let(:nil_homepage_response) do
      {
        info: {
          summary: 'A package',
          home_page: nil,
          classifiers: ['License :: OSI Approved :: MIT License'],
          license: ''
        }
      }.to_json
    end

    before do
      stub_request(:get, 'https://pypi.org/pypi/simple/1.0.0/json')
        .to_return(status: 200, body: nil_homepage_response)
    end

    it 'handles nil home_page' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:simple'].website).to(be_nil)
    end
  end

  # pypi.python.org is stubbed too, so hitting it fails the expectation rather than WebMock.
  context 'when resolving the PyPI registry host' do
    let(:requirements_content) { "requests==2.31.0\n" }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
      stub_request(:get, 'https://pypi.python.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
    end

    it 'queries pypi.org and never the retired pypi.python.org domain', :aggregate_failures do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(a_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')).to(have_been_made)
      expect(a_request(:get, 'https://pypi.python.org/pypi/requests/2.31.0/json')).not_to(have_been_made)
    end
  end

  context 'when a requirement uses a non-`==` constraint' do
    let(:requirements_content) { "requests>=2.31.0\nflask~=3.0.0\ndjango!=4.0\n" }

    it 'skips loose constraints with a stderr warning instead of issuing a doomed 404 request', :aggregate_failures do
      packages = {}
      expect { parser.parse(requirements_path, packages) }
        .to(output(/only exact `==` version pins are supported/).to_stderr)
      expect(WebMock).not_to(have_requested(:get, /pypi\.org/))
      expect(packages).to(be_empty)
    end
  end

  context 'when a requirement line has a trailing inline comment' do
    let(:requirements_content) do
      "# full-line comment\nrequests==2.31.0  # security pin\nflask==3.0.0  # pinned for CVE\n"
    end

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
      stub_request(:get, 'https://pypi.org/pypi/flask/3.0.0/json')
        .to_return(status: 200, body: flask_response)
    end

    it 'strips the inline comment and parses the package', :aggregate_failures do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:requests'].version).to(eq('2.31.0'))
      expect(packages['Python:flask'].version).to(eq('3.0.0'))
      expect(packages.size).to(eq(2))
    end
  end

  context 'when whitespace surrounds the `==` operator' do
    let(:requirements_content) { "requests == 2.31.0\nflask==3.0.0 \\\n" }

    before do
      stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
        .to_return(status: 200, body: requests_response)
      stub_request(:get, 'https://pypi.org/pypi/flask/3.0.0/json')
        .to_return(status: 200, body: flask_response)
    end

    it 'strips the package name and version before looking them up', :aggregate_failures do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages.keys).to(contain_exactly('Python:requests', 'Python:flask'))
      expect(packages['Python:requests'].version).to(eq('2.31.0'))
      expect(a_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')).to(have_been_made)
    end

    it 'drops a trailing line continuation from the version' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:flask'].version).to(eq('3.0.0'))
    end
  end

  context 'when a package name is not URI-safe' do
    let(:requirements_content) { "bad name==1.0.0\n" }
    let(:packages) { {} }

    before do
      stub_request(:get, 'https://pypi.org/pypi/bad+name/1.0.0/json').to_return(status: 404, body: 'Not Found')
      stub_request(:get, 'https://pypi.org/pypi/bad+name/json').to_return(status: 404, body: 'Not Found')
    end

    it 'encodes the name and records the package as unresolved instead of aborting the scan', :aggregate_failures do
      expect { parser.parse(requirements_path, packages) }
        .to(output(/HTTP 404/).to_stderr)
      expect(packages['Python:bad name'].unresolved).to(be(true))
    end
  end

  context 'when the package publishes PEP 639 metadata' do
    let(:requirements_content) { "attrs==26.1.0\n" }
    let(:packages) { {}.tap { |result| parser.parse(requirements_path, result) } }

    before do
      body =
        {
          info: {
            summary: 'Classes Without Boilerplate',
            home_page: nil,
            classifiers: ['Programming Language :: Python :: 3'],
            license: nil,
            license_expression: 'MIT',
            project_urls: {
              Changelog: 'https://www.attrs.org/en/stable/changelog.html',
              GitHub: 'https://github.com/python-attrs/attrs',
              Homepage: 'https://www.attrs.org/ '
            }
          }
        }.to_json
      stub_request(:get, 'https://pypi.org/pypi/attrs/26.1.0/json').to_return(status: 200, body: body)
    end

    it 'reads the license from license_expression' do
      expect(packages['Python:attrs'].license).to(eq('MIT'))
    end

    it 'reads the website from the Homepage project URL' do
      expect(packages['Python:attrs'].website).to(eq('https://www.attrs.org/'))
    end
  end

  context 'when license_expression and license classifiers are both present' do
    let(:requirements_content) { "dual==1.0.0\n" }

    before do
      body = { info: { summary: 'Dual', home_page: 'https://example.com', classifiers: ['License :: OSI Approved :: BSD License'], license: nil, license_expression: 'Apache-2.0 OR BSD-3-Clause' } }.to_json
      stub_request(:get, 'https://pypi.org/pypi/dual/1.0.0/json').to_return(status: 200, body: body)
    end

    it 'prefers the SPDX license_expression' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:dual'].license).to(eq('Apache-2.0 OR BSD-3-Clause'))
    end
  end

  context 'when home_page is empty and project_urls has no Homepage' do
    let(:requirements_content) { "urls==1.0.0\n" }

    before do
      body = { info: { summary: 'Urls', home_page: '', classifiers: [], license: nil, license_expression: 'MIT', project_urls: { Changelog: 'https://example.com/changes', 'Source Code': 'https://github.com/example/urls' } } }.to_json
      stub_request(:get, 'https://pypi.org/pypi/urls/1.0.0/json').to_return(status: 200, body: body)
    end

    it 'falls back to the source URL' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:urls'].website).to(eq('https://github.com/example/urls'))
    end
  end

  context 'when project_urls only has unrecognised labels' do
    let(:requirements_content) { "other==1.0.0\n" }

    before do
      body = { info: { summary: 'Other', home_page: nil, classifiers: [], license: nil, license_expression: 'MIT', project_urls: { Changelog: 'https://example.com/changes', Tracker: 'https://example.com/issues' } } }.to_json
      stub_request(:get, 'https://pypi.org/pypi/other/1.0.0/json').to_return(status: 200, body: body)
    end

    it 'uses the first project URL' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:other'].website).to(eq('https://example.com/changes'))
    end
  end

  context 'when license is empty and no classifiers exist' do
    let(:requirements_content) { "pkg==1.0.0\n" }

    let(:empty_license_response) do
      {
        info: {
          summary: 'A package',
          home_page: '',
          classifiers: [],
          license: nil
        }
      }.to_json
    end

    before do
      stub_request(:get, 'https://pypi.org/pypi/pkg/1.0.0/json')
        .to_return(status: 200, body: empty_license_response)
    end

    it 'handles empty license and no classifiers' do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages['Python:pkg'].license).to(be_nil)
    end
  end

  describe '#parse with malformed input' do
    let(:packages) { {} }

    context 'with an empty requirements.txt' do
      let(:requirements_content) { '' }

      it 'parses without raising and adds no packages', :aggregate_failures do
        expect { parser.parse(requirements_path, packages) }
          .not_to(raise_error)
        expect(packages).to(be_empty)
      end
    end

    context 'with a comment-and-blank-line-only requirements.txt' do
      let(:requirements_content) { "# header comment\n\n  \n# another comment\n" }

      it 'parses without raising and adds no packages', :aggregate_failures do
        expect { parser.parse(requirements_path, packages) }
          .not_to(raise_error)
        expect(packages).to(be_empty)
      end
    end

    context 'when requirements.txt cannot be read' do
      # A path inside the fixture dir that was never written, so the real
      # File.foreach raises ENOENT instead of a stub simulating it.
      def requirements_path = File.join(fixture_dir, 'gone', 'requirements.txt')

      it 'surfaces Errno::ENOENT' do
        expect { parser.parse(requirements_path, packages) }
          .to(raise_error(Errno::ENOENT))
      end
    end

    context 'with pins mixed among comments and blank lines' do
      before do
        body = {
          info: {
            summary: 'HTTP library',
            home_page: 'https://example.com',
            classifiers: ['License :: OSI Approved :: Apache Software License'],
            license: ''
          }
        }.to_json
        stub_request(:get, 'https://pypi.org/pypi/requests/2.31.0/json')
          .to_return(status: 200, body: body)
      end

      let(:requirements_content) { "# top-level comment\nrequests==2.31.0\n\n" }

      it 'reads pinned requirements from disk and skips comments/blanks' do
        parser.parse(requirements_path, packages)
        expect(packages['Python:requests']).to(have_attributes(language: 'Python', version: '2.31.0'))
      end
    end
  end

  context 'with 100 packages (Parallel.map fan-out)' do
    let(:requirements_content) do
      (1..100).map { |i| "pkg-#{i}==1.0.0\n" }
              .join
    end

    before do
      (1..100).each do |i|
        body = {
          info: {
            summary: "pkg-#{i}",
            home_page: 'https://example.com',
            classifiers: ['License :: OSI Approved :: MIT License'],
            license: ''
          }
        }.to_json
        stub_request(:get, "https://pypi.org/pypi/pkg-#{i}/1.0.0/json").to_return(status: 200, body: body)
      end
    end

    it 'parses all 100 requirements without raising and adds them to the hash', :aggregate_failures do
      packages = {}
      parser.parse(requirements_path, packages)
      expect(packages.size).to(eq(100))
      expect(packages['Python:pkg-1']).to(have_attributes(language: 'Python', version: '1.0.0'))
      expect(packages['Python:pkg-100']).to(have_attributes(language: 'Python', version: '1.0.0'))
    end
  end
end
