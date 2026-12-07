# frozen_string_literal: true

require 'json'
require 'uri'

require_relative 'base'

module SOUP
  class PIPParser < BaseParser
    LOOSE_CONSTRAINT_PATTERN = /[<>!~]/
    private_constant :LOOSE_CONSTRAINT_PATTERN

    # Leading distribution name of a requirement line, before any extras,
    # version constraint, or environment marker (PEP 508).
    REQUIREMENT_NAME_PATTERN = /\A[A-Za-z0-9._-]+/
    private_constant :REQUIREMENT_NAME_PATTERN

    WEBSITE_URL_LABELS = %w[homepage source sourcecode code repository github].freeze
    private_constant :WEBSITE_URL_LABELS

    def parse(file, packages)
      direct_deps = read_direct_dependencies(file)

      work_items = []
      File.foreach(file) do |line|
        # Strip inline/full-line comments first (mirrors read_direct_dependencies)
        # so pinned packages with trailing comments such as
        # `requests==2.31.0  # security pin` are not silently dropped.
        line = line.split('#', 2).first.to_s
        next if line.strip.empty?

        line = line.slice(0, line.index(';')) if line.include?(';')
        pip_package, version = line.strip.delete_suffix('\\').split('==', 2).map(&:strip)

        next if pip_package&.strip&.empty?

        if version.nil? || version.strip.empty?
          warn("Skipping `#{line.strip}` in #{file}: only exact `==` version pins are supported (loose constraints like >=/~=/!= are not supported)")
          next
        end

        next if pip_package.match?(LOOSE_CONSTRAINT_PATTERN)

        work_items << [pip_package, version]
      end

      parallel_each(work_items, packages) do |pip_package, version|
        fetch_package(file, direct_deps, pip_package, version)
      end
    end

    private

    # Direct dependencies are the names declared in the sibling requirements.in
    # (the compiled-from source). Returns PEP 503-normalized names for exact
    # comparison; an empty list (no .in file) leaves every package transitive,
    # matching the previous empty-main_file behavior.
    def read_direct_dependencies(file)
      # Anchored so a path that merely contains ".txt" (e.g. /builds/my.txt.d/
      # requirements.txt) is not corrupted, matching the gradle idiom. The .in
      # file keeps the lockfile's name stem (dev-requirements.txt ->
      # dev-requirements.in), so sibling_file's fixed-name form does not fit.
      in_file = file.sub(/\.txt\z/, '.in')
      return [] unless File.exist?(in_file)

      File.read(in_file).each_line.filter_map do |line|
        line = line.split('#', 2).first.to_s.strip
        next if line.empty?
        next if line.start_with?('-') # pip directives such as -r, -c, --hash

        match = line.match(REQUIREMENT_NAME_PATTERN)
        normalize_pip_name(match.to_s) if match
      end
    end

    # PEP 503 name normalization: lowercase, with runs of -, _ and . collapsed
    # to a single -, so e.g. "Foo.Bar" and "foo_bar" compare equal.
    def normalize_pip_name(name)
      name.downcase.gsub(/[-_.]+/, '-')
    end

    def fetch_package(file, direct_deps, pip_package, version)
      distribution = pip_package.sub(/\[[^\]]+\]/, '')
      dependency = !direct_deps.include?(normalize_pip_name(distribution))
      label = "#{pip_package}==#{version}"
      response = pypi_response(distribution, version, label: label)
      info = pypi_info(response, label: label)
      return unresolved_package(name: pip_package, file: file, language: 'Python', version: version, dependency: dependency) unless info

      build_package(
        name: pip_package,
        file: file,
        language: 'Python',
        version: version,
        license: extract_pip_license(info),
        description: Package.sanitize_description(info['summary'], first_sentence: true),
        website: extract_pip_website(info),
        dependency: dependency
      )
    end

    def pypi_response(distribution, version, label:)
      project_url = "https://pypi.org/pypi/#{URI.encode_www_form_component(distribution)}"
      release_url = "#{project_url}/#{URI.encode_www_form_component(version)}/json"
      response = registry_response(release_url, label: label)
      return accepted_registry_response(response, url: release_url, label: label) unless response && response.code == 404

      warn("#{label} not found on PyPI (HTTP 404, url=#{release_url}); recording metadata from the latest release instead")
      successful_registry_response("#{project_url}/json", label: label)
    end

    def pypi_info(response, label:)
      package_details = response && parse_registry_json(response, label: label)
      return unless package_details

      info = package_details['info']
      return info if info.is_a?(Hash)

      warn("Skipping #{label}: registry response has no info object; recorded without registry metadata")
      nil
    end

    def extract_pip_license(info)
      expression = info['license_expression'].to_s.strip
      return expression unless expression.empty?

      license = ''

      Array(info['classifiers']).each do |classifier|
        next unless classifier.include?('License') && classifier.split('::').length > 2

        classifier_license = classifier.split('::').last.strip.split("\n").first
        license = "#{license} #{classifier_license}".strip
      end

      return license unless license.empty?

      raw = info['license']
      return raw if raw.nil?

      raw.strip.split("\n").first
    end

    def extract_pip_website(info)
      home_page = info['home_page']&.strip
      return home_page unless home_page.to_s.empty?

      urls = {}
      (info['project_urls'] || {}).each do |label, url|
        urls[label.to_s.downcase.gsub(/[^a-z]/, '')] = url.to_s.strip unless url.to_s.strip.empty?
      end
      return home_page if urls.empty?

      urls[WEBSITE_URL_LABELS.find { |label| urls.key?(label) } || urls.keys.first]
    end
  end
end
