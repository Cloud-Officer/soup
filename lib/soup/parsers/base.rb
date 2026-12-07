# frozen_string_literal: true

require 'json'
require 'parallel'

require_relative '../errors'
require_relative '../http_client'
require_relative '../package'

module SOUP
  class BaseParser
    NOASSERTION_LICENSE = 'NOASSERTION'
    public_constant :NOASSERTION_LICENSE

    NPM_REGISTRY_ROOT = 'https://registry.npmjs.org'
    private_constant :NPM_REGISTRY_ROOT

    GITHUB_API_ROOT = 'https://api.github.com'
    private_constant :GITHUB_API_ROOT

    def parse(_file, _packages)
      raise(NotImplementedError, "#{self.class} must implement #parse")
    end

    protected

    def parallel_each(work_items, packages, &)
      results = Parallel.map(work_items, in_threads: HttpClient::THREAD_COUNT, &)
      collect_packages(results, packages)
    end

    def collect_packages(results, packages)
      results.compact.each { |package| store_package(packages, package) }
    end

    def store_package(packages, package)
      existing = packages[package.key]
      packages[package.key] = existing ? merge_versions(existing, package) : package
    end

    def merge_versions(existing, package)
      kept = package.unresolved && !existing.unresolved ? existing : package
      versions = [existing.version, package.version].flat_map { |version| version.to_s.split(', ') }
      versions.reject!(&:empty?)
      versions.uniq!
      versions.sort!
      kept.version = versions.join(', ')
      kept.dependency = existing.dependency && package.dependency
      kept
    end

    def github_repository_response(repo_path, label:)
      url = "#{GITHUB_API_ROOT}/repos/#{repo_path}"
      token = ENV.fetch('GITHUB_TOKEN', '')
      response =
        if token.empty?
          registry_response(url, label: label)
        else
          registry_response(url, label: label, headers: { Authorization: "token #{token}" })
        end

      return if empty_response?(response)
      return response if response.code == 200

      combined = github_error_message(response)
      raise(RateLimitError, 'GitHub API: rate limit exceeded. Please set GITHUB_TOKEN to raise the rate limit.') if combined.include?('rate limit')
      raise(AuthenticationError, 'GitHub API: Bad credentials. Please verify GITHUB_TOKEN.') if combined.downcase.include?('bad credentials')

      warn(http_error_message(response, url: url, package: label))
      nil
    end

    # GitHub puts the rate-limit and bad-credentials text in the body's message, not the reason phrase.
    def github_error_message(response)
      body_message =
        begin
          parsed = JSON.parse(response.body.to_s)
          parsed.is_a?(Hash) ? parsed['message'].to_s : ''
        rescue JSON::ParserError
          ''
        end

      [body_message, reason_phrase(response)].reject(&:empty?).join(' ')
    end

    def build_package(name:, file:, language:, version:, license:, description:, website:, dependency:)
      package = Package.new(name)
      package.file = file
      package.language = language
      package.version = version
      package.license = normalize_license(license)
      package.description = description
      package.website = website
      package.dependency = dependency
      package
    end

    # Record a package whose registry lookup failed -- a timeout, a 404 for a
    # package that is simply not in the public registry, or a 403 for a private
    # one. A SOUP register must enumerate every component, so a failed lookup is
    # a metadata gap, not evidence the dependency is absent: dropping the entry
    # would understate the register, and aborting the run would discard every
    # other package resolved so far.
    #
    # The entry carries everything the lockfile already told us (name, version,
    # direct/transitive) and marks the license NOASSERTION, which
    # Application#validate_license reports without failing the build. When a
    # previous run resolved this package, Application restores the richer
    # metadata from .soup.json, so a transient outage never blanks the register.
    def unresolved_package(name:, file:, language:, version:, dependency:)
      package = build_package(
        name: name,
        file: file,
        language: language,
        version: version,
        license: NOASSERTION_LICENSE,
        description: nil,
        website: nil,
        dependency: dependency
      )
      package.unresolved = true
      package
    end

    # Downgrade a license value that carries no usable identity to NOASSERTION.
    #
    # Only a URL qualifies: registries let publishers point at a licence file
    # instead of naming one ("https://github.com/x/y/blob/main/LICENSE"), and a
    # URL states nothing Application#validate_license can match against the
    # allowlist -- NOASSERTION is the honest SPDX answer.
    #
    # Everything else passes through verbatim, "Unlicense" included. It is a
    # real SPDX identifier (the public-domain dedication) and config/licenses.json
    # allowlists it, so rewriting it here made that entry unreachable and warned
    # "Invalid license NOASSERTION" on every run for a licence the project had
    # deliberately accepted.
    def normalize_license(license)
      return license if license.nil?
      return license if license.respond_to?(:empty?) && license.empty?
      return NOASSERTION_LICENSE if license.to_s.start_with?('http')

      license
    end

    # Return the path of a sibling file next to `file` (in the same directory).
    # Uses dirname/basename so a path containing the substring of the lockfile
    # name (e.g. /Users/blocker/composer.lock) is not corrupted, and preserves
    # the caller's "relative or absolute" shape: a bare 'composer.lock' yields
    # 'composer.json' (not './composer.json') so File.read stubs and callers
    # that pass bare basenames keep working.
    def sibling_file(file, suffix)
      dir = File.dirname(file)
      return suffix if dir.nil? || dir.empty? || dir == '.'

      File.join(dir, suffix)
    end

    # Token-boundary test for "is this dependency declared directly in the
    # manifest". A bare String#include? misclassifies a package whose name is a
    # substring of another manifest token (e.g. coordinate androidx.core:core
    # matching androidx.core:core-ktx, or repo Alamofire matching AlamofireImage).
    # `token` matches only when it is not flanked by identifier characters
    # (letters, digits, '_', '-'); '.', ':', '/', and quotes therefore act as
    # boundaries, so Gradle "group:artifact" still matches "group:artifact:1.2.3"
    # and a Swift repo name still matches ".../Alamofire.git".
    #
    # Used only by parsers whose manifest is source code (Gradle build scripts,
    # Swift Package.swift/pbxproj) and so cannot be parsed into an exact
    # dependency set the way the npm/yarn/composer/bundler manifests can.
    def manifest_mentions?(main_file, token)
      main_file.match?(/(?<![\w-])#{Regexp.escape(token)}(?![\w-])/)
    end

    # Look up a specific package version inside an npm-style registry payload
    # (whose shape is `{ "versions": { "<version>": { ... } } }`). Returns the
    # per-version hash, or nil + a stderr warn if the registry response is
    # malformed or the version is missing. Shared by NPM and Yarn parsers.
    def lookup_npm_registry_version(payload, name:, version:)
      versions = payload['versions']

      if versions.nil?
        warn("Skipping #{name}@#{version}: registry response has no versions key; recorded without registry metadata")
        return
      end

      package_details = versions[version]

      if package_details.nil?
        warn("Skipping #{name}@#{version}: version not present in registry; recorded without registry metadata")
        return
      end

      package_details
    end

    # Coerce an npm-registry `license` field to a plain string. The registry
    # returns it as a String ("MIT") for modern packages but as the legacy
    # object form `{ "type": "MIT", "url": "..." }` for older versions. Left
    # untouched, a Hash flows through normalize_license and reaches
    # Application#validate_license, where `license.downcase` raises
    # NoMethodError and aborts the whole run. Shared by the NPM, Yarn, and
    # Importmap parsers, which consume the identical registry.npmjs.org
    # per-version payload.
    def npm_registry_license(raw_license)
      raw_license.is_a?(Hash) ? raw_license['type'].to_s : raw_license.to_s
    end

    # Packument URL for an npm package name.
    def npm_registry_url(name)
      "#{NPM_REGISTRY_ROOT}/#{name}"
    end

    # GET a registry URL, absorbing the network fault HttpClient re-raises once
    # its retries are exhausted. Parallel.map propagates the first exception and
    # aborts every other in-flight lookup, so one unreachable registry must not
    # kill the whole scan. Returns nil on failure, so callers guard with
    # `return if empty_response?(response)` -- or, for a multi-source loop, fall
    # through to the next source. Every parser that talks to a registry routes
    # through here.
    #
    # `label` names what is being skipped: the package for the single-source
    # parsers, the URL itself for gradle's mirror loop. `outcome` states what
    # happens next, because most parsers record the package without registry
    # metadata while gradle only advances to the next repository -- claiming
    # either outcome for the other would be false.
    #
    # A nil return and a non-200 are handled the same way by every caller: warn,
    # then record the package via unresolved_package. GitHub rate-limit and
    # bad-credentials responses (SPM and GHA) abort instead.
    #
    # The rescue list is HttpClient::TRANSIENT_ERRORS itself rather than a
    # hand-copied set, so it can never again fall behind what `.get` retries --
    # the drift that let a connection reset abort an entire scan. The warning
    # names the exception class because "timeout" was previously claimed for
    # every fault, which misdescribed resets, DNS failures and TLS errors.
    def registry_response(url, label:, outcome: 'recorded without registry metadata', **)
      HttpClient.get(url, **)
    rescue *HttpClient::TRANSIENT_ERRORS => e
      warn("Skipping #{label}: network error after retries (#{e.class}: #{e.message}); #{outcome}")
      nil
    end

    # True when a registry lookup produced nothing worth parsing: either no
    # response at all (registry_response above swallowed a network fault), or a
    # response whose body is empty, which JSON.parse would only reject. Both
    # mean the same thing to every caller -- record the package via
    # unresolved_package.
    #
    # This guard used to be spelled `response.nil?`, which covered both cases
    # only because HTTParty::Response overrides #nil? to mean "body is nil or
    # empty". That override is deprecated: it prints a [DEPRECATION] line on
    # every single registry lookup, and once HTTParty drops it the same call
    # would silently narrow to a plain object check, letting an empty body reach
    # JSON.parse and abort the scan with a JSON::ParserError. Asking both
    # questions explicitly preserves today's behaviour past that removal.
    #
    # Note the `unless response` rather than `response.nil?` -- calling #nil? on
    # the Response is itself the deprecated call, so it cannot appear here.
    def empty_response?(response)
      return true unless response

      body = response.body
      body.nil? || body.empty?
    end

    # The response when it is a non-empty 200; otherwise nil (warning on a non-200) so the caller records the package unresolved.
    def successful_registry_response(url, label:, **)
      accepted_registry_response(registry_response(url, label: label, **), url: url, label: label)
    end

    def accepted_registry_response(response, url:, label:)
      return if empty_response?(response)

      if response.code != 200
        warn(http_error_message(response, url: url, package: label))
        return
      end

      response
    end

    def parse_registry_json(response, label:)
      payload =
        begin
          JSON.parse(response.body)
        rescue JSON::ParserError
          nil
        end
      return payload if payload.is_a?(Hash)

      warn("Skipping #{label}: registry response is not a JSON object (body=#{response.body.to_s.strip[0, 200]}); recorded without registry metadata")
      nil
    end

    # Resolve a lockfile-pinned npm package (NPM and Yarn), unresolved when the lookup fails or the version is absent.
    def resolve_npm_package(file:, name:, version:, dependency:)
      label = "#{name}@#{version}"
      response = successful_registry_response(npm_registry_url(name), label: label)
      payload = response && parse_registry_json(response, label: label)
      package_details = payload && lookup_npm_registry_version(payload, name: name, version: version)
      return unresolved_package(name: name, file: file, language: 'JS', version: version, dependency: dependency) if package_details.nil?

      build_npm_registry_package(
        file: file,
        name: name,
        version: version,
        package_details: package_details,
        dependency: dependency
      )
    end

    # Build a Package from an npm-registry per-version payload. The three npm
    # consumers share the JS language tag and the license/description/website
    # extraction; they differ only in how the version became known and whether
    # the package is a direct dependency.
    def build_npm_registry_package(file:, name:, version:, package_details:, dependency:)
      build_package(
        name: name,
        file: file,
        language: 'JS',
        version: version,
        license: npm_registry_license(package_details['license']),
        description: Package.sanitize_description(package_details['description'], strip_markdown: true),
        website: package_details['homepage'],
        dependency: dependency
      )
    end

    # The HTTP reason phrase ("Not Found", "Service Unavailable").
    #
    # Deliberately NOT `response.message`: HTTParty::Response does not define
    # #message, so that call falls through method_missing, which first forces
    # #parsed_response -- handing the body to HTTParty's own JSON parser. That
    # parser still passes `quirks_mode:`, a keyword json 3.0 removed, so on
    # Ruby 4 / json 3.x every 4xx or 5xx from a registry aborted the whole scan
    # with "unknown keyword: quirks_mode" instead of warning about one package.
    # Reaching through to the underlying Net::HTTPResponse keeps the error path
    # off parsed_response entirely, which is the point of a diagnostic message.
    def reason_phrase(response)
      response.response.message.to_s
    end

    # Build an actionable error message for a non-2xx response.
    #
    # Includes status code, reason phrase, URL, the package being processed (when
    # known), and a truncated body snippet so registry-side failures can be
    # diagnosed without rerunning under DEBUG.
    def http_error_message(response, url:, package: nil)
      parts = ["HTTP #{response.code} #{reason_phrase(response)}"]
      parts << "package=#{package}" if package
      parts << "url=#{url}"
      body = response.body.to_s.strip
      parts << "body=#{body[0, 200]}" unless body.empty?
      parts.join(' | ')
    end
  end
end
