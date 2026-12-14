# frozen_string_literal: true

module SOUP
  class Package
    CODE_SPAN_OR_REFERENCE_LINK = /`[^`]*`|!?\[([^\[\]]+)\]\[[^\[\]]*\]/
    private_constant :CODE_SPAN_OR_REFERENCE_LINK

    def self.sanitize_description(text, first_sentence: false, strip_markdown: false)
      return if text.nil? || text.empty?

      text = text.gsub(CODE_SPAN_OR_REFERENCE_LINK) { |match| Regexp.last_match(1) || match }
      text = text.split(/\n|\. /).first if first_sentence
      return if text.nil?

      text = text.gsub(%r{((?:f|ht)tps?:/\S+)}, '<\1>')
      text = text.delete('_[]!|') if strip_markdown
      text
    end

    def self.key_for(language, name)
      "#{language}:#{name}"
    end

    def initialize(package)
      raise('No package specified!') if package.nil?

      @file = ''
      @language = ''
      @package = package
      @version = ''
      @license = ''
      @description = ''
      @website = ''
      @last_verified_at = ''
      @risk_level = ''
      @requirements = ''
      @verification_reasoning = ''
      @dependency = false
      @unresolved = false
    end

    # Parser-produced fields. Written by BaseParser#build_package (which
    # ManualParser#build_entry also goes through); license, description and
    # website are re-written by Application#restore_unresolved_metadata when
    # this run could not reach the registry.
    attr_accessor :file, :language, :package, :version, :license, :description, :website, :dependency

    # Verification fields. Filled in by Application#check_packages from the
    # cache, dependency defaults, or interactive prompts.
    attr_accessor :last_verified_at, :risk_level, :requirements, :verification_reasoning

    # True when the registry lookup failed this run (timeout, 404 for a package
    # absent from the registry, 403 for a private one) so license/description/
    # website could not be fetched. The entry still belongs in the register --
    # the dependency exists either way -- so Application#apply_cached_metadata
    # restores those three fields from .soup.json when a previous run resolved
    # them. Deliberately not serialized: it describes this run, not the package.
    attr_accessor :unresolved

    # Names collide across ecosystems (a `json` gem and a `json` npm package).
    def key
      Package.key_for(language, package)
    end

    # True when all four verification fields are non-empty (i.e. the package is
    # ready to be rendered into the SOUP markdown). Use this instead of
    # ad-hoc presence checks across application.rb.
    def verified?
      !last_verified_at.to_s.empty? &&
        !risk_level.to_s.empty? &&
        !requirements.to_s.empty? &&
        !verification_reasoning.to_s.empty?
    end

    def as_json(_options = {})
      {
        language: @language,
        package: @package,
        version: @version,
        license: @license,
        description: @description,
        website: @website,
        last_verified_at: @last_verified_at,
        risk_level: @risk_level,
        requirements: @requirements,
        verification_reasoning: @verification_reasoning
      }
    end

    def to_json(*options)
      as_json(*options).to_json(*options)
    end
  end
end
