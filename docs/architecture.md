# Architecture Design

## Table of Contents

- [Architecture diagram](#architecture-diagram)
- [Software units](#software-units)
- [Software of Unknown Provenance](#software-of-unknown-provenance)
- [Critical algorithms](#critical-algorithms)
- [Risk controls](#risk-controls)

## Architecture diagram

```text
┌─────────────────────────────────────────────────────────────────────────────┐
│                              CLI Entry Point                                │
│                              bin/soup.rb                                    │
└─────────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                             SOUP::Application                               │
│                          lib/soup/application.rb                            │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────┐ │
│  │   detect    │  │    read     │  │    check    │  │       save          │ │
│  │  packages   │──│   cached    │──│  packages   │──│      files          │ │
│  │             │  │  packages   │  │             │  │                     │ │
│  └─────────────┘  └─────────────┘  └─────────────┘  └─────────────────────┘ │
└─────────────────────────────────────────────────────────────────────────────┘
         │                                   │
         ▼                                   ▼
┌─────────────────────────┐    ┌──────────────────────────────────────────────┐
│    SOUP::Options        │    │              SOUP::Package                   │
│  lib/soup/options.rb    │    │           lib/soup/package.rb                │
│                         │    │                                              │
│  Command-line parsing   │    │  Data model for package information          │
└─────────────────────────┘    └──────────────────────────────────────────────┘

              Application#detect_packages → SOUP::GenericParser
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                           Package Manager Parsers                           │
│                           lib/soup/parsers/                                 │
│  ┌────────────┐ ┌────────────┐ ┌────────────┐ ┌────────────┐ ┌────────────┐ │
│  │  Bundler   │ │  Composer  │ │   Gradle   │ │    NPM     │ │    PIP     │ │
│  │  (Ruby)    │ │   (PHP)    │ │  (Kotlin)  │ │   (JS)     │ │  (Python)  │ │
│  └────────────┘ └────────────┘ └────────────┘ └────────────┘ └────────────┘ │
│  ┌────────────┐ ┌────────────┐ ┌────────────┐ ┌────────────┐ ┌────────────┐ │
│  │    SPM     │ │    Yarn    │ │ Importmap  │ │   Manual   │ │  Actions   │ │
│  │  (Swift)   │ │   (JS)     │ │  (Rails)   │ │ (vendored) │ │   (GHA)    │ │
│  └────────────┘ └────────────┘ └────────────┘ └────────────┘ └────────────┘ │
└─────────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                             SOUP::HttpClient                                │
│                          lib/soup/http_client.rb                            │
│        Shared timeout, retry, and Etc.nprocessors thread-pool sizing        │
└─────────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                          External Package Registries                        │
│  ┌────────────┐ ┌────────────┐ ┌────────────┐ ┌────────────┐ ┌────────────┐ │
│  │ RubyGems   │ │   Maven    │ │    NPM     │ │   PyPI     │ │  GitHub    │ │
│  │    API     │ │    API     │ │  Registry  │ │    API     │ │    API     │ │
│  └────────────┘ └────────────┘ └────────────┘ └────────────┘ └────────────┘ │
└─────────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                              Output Files                                   │
│  ┌─────────────────────────────┐  ┌─────────────────────────────────────┐   │
│  │     .soup.json              │  │         docs/soup.md                │   │
│  │  (Cache for user choices)   │  │   (Generated SOUP documentation)    │   │
│  └─────────────────────────────┘  └─────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Component Interactions

1. **CLI Entry Point** (`bin/soup.rb`): Initializes the application and handles top-level error handling
2. **Application** (`lib/soup/application.rb`): Orchestrates the entire workflow from detection to output generation
3. **Options** (`lib/soup/options.rb`): Parses command-line arguments and configures application behavior
4. **Package** (`lib/soup/package.rb`): Data structure representing a third-party dependency with all IEC 62304 required metadata
5. **Parsers** (`lib/soup/parsers/`): Language-specific parsers that read lock files and fetch metadata from package registries; each inherits shared fetching, normalization, and parallelization logic from `SOUP::BaseParser`. The `ImportmapParser` resolves CDN-pinned dependencies from a Rails `config/importmap.rb`, the `ManualParser` reads manually-declared entries for vendored/proprietary components that no registry can resolve, and the `GHAParser` (only with `--gha`) records the GitHub Actions referenced by `uses:` in action and workflow files
6. **HttpClient** (`lib/soup/http_client.rb`): Single HTTP entry point used by every registry-backed parser (all but Composer and Manual, which read only local files); applies the shared timeout, retry, and thread-pool sizing. `Application#validate_config!` also calls `HttpClient.validate_env!` so a bad `SOUP_HTTP_*` override fails before detection starts
7. **Status** (`lib/soup/status.rb`): Defines exit codes for the application
8. **Errors** (`lib/soup/errors.rb`): Defines the `SOUP::Error` exception hierarchy raised throughout the application

## Software units

### CLI Entry Point

**Purpose:** Executable entry point that runs the application and converts any escaped exception into a reported error and a non-zero exit status.

**Location:** `bin/soup.rb`

**Key Components:**

- Forces UTF-8 for `Encoding.default_external` / `Encoding.default_internal` so registry metadata in any language renders correctly
- `TOP_FRAMES_TO_SHOW`: Number of backtrace frames (5) printed for an unhandled error; the full backtrace is printed only when `DEBUG` is set
- Top-level `rescue StandardError`: Warns with the message, prints the truncated backtrace, and exits with the error code — the single place every `SOUP::Error` subclass surfaces to the user

**Internal Dependencies:**

- `SOUP::Application`

### SOUP Module

**Purpose:** Root module defining the IEC 62304 risk level constants used throughout the application.

**Location:** `lib/soup.rb`

**Key Components:**

- `RISK_LEVELS_SCREEN`: Private constant holding the IEC 62304 risk level prompt choices (Low, Medium, High); the first entry is the default applied to transitive dependencies and by `--auto_reply`

### SOUP::Application

**Purpose:** Main application class that orchestrates the SOUP documentation workflow.

**Location:** `lib/soup/application.rb`

**Key Components:**

- `PARSER_REGISTRY`: Private module-level constant (`module SOUP`) mapping lock file names to parser classes and skip flags
- `GITHUB_ACTIONS_GLOBS`: Private module-level constant listing the files `--gha` scans: `**/action.{yml,yaml}`, `.github/**/action.{yml,yaml}` (the first glob never enters hidden directories), and `.github/workflows/*.{yml,yaml}`
- `DEPENDENCY_TEXT`: Private module-level constant (`module SOUP`) holding the value written into `requirements` and `verification_reasoning` for transitive dependencies
- `initialize(argv)`: Configures options and initializes state
- `execute`: Main entry point that runs the detection, checking, and output workflow. On success it calls `save_files` and marks the run complete; if it raises, the `ensure` block routes to `save_partial_state` instead, so a failed run can never take the full-overwrite path
- `validate_config!`: Validates that `--licenses_file` and `--exceptions_file` exist and contain a JSON array of strings (parsed by `validate_json!`, which returns the parsed value), then delegates to `validate_cache_file!` and `HttpClient.validate_env!`
- `validate_cache_file!`: Validates the cache file before any state exists, and only when `--soup` will actually read it (the cache is legitimately absent on a first run): it must be valid JSON whose top level is an object and whose every value is an object (a package entry). The shape check also has to precede `migrate_legacy_cache_keys`, which would otherwise crash on a JSON array. Deliberately runs here rather than in `read_cached_packages`: a parse error raised there would escape through the `ensure` block save, rewriting `.soup.json` with metadata-less entries and blanking `docs/soup.md`. Failing this early leaves `save_partial_state` with nothing verified to write, so both files stay untouched
- `detect_packages`: Scans for lock files and invokes appropriate parsers, then runs `parse_github_actions`, `parse_manual_entries` and `enforce_vendored_coverage`
- `excluded_path?(file)`: True for a file under `node_modules/` or `vendor/` that git does not track, or under an `--ignored_folders` entry (announcing the last; this check also drops a git-tracked file); shared by lock-file detection and `parse_github_actions`
- `git_tracked_files`: Memoized `Set` of the paths, relative to `Dir.pwd`, that `git -c safe.directory=<Dir.pwd> -c core.fsmonitor=false -C <Dir.pwd> ls-files -z` lists, so a lockfile committed under `vendor/` (e.g. a vendored JS build's `package-lock.json`) is parsed while downloaded `vendor/bundle`, Composer, Go and `node_modules/` trees stay skipped. Run lazily, once, the first time a `node_modules/` or `vendor/` path is seen; the `safe.directory` and `core.fsmonitor` overrides keep the Docker image (uid 1001 over a mounted checkout) from being refused. Returns `nil` and warns once on stderr when git is missing or the folder is not a git repository, in which case every `node_modules/` and `vendor/` path is skipped as before. Files inside a git submodule are not listed by `git ls-files`, so a lockfile in a submodule under `vendor/` stays skipped
- `parse_github_actions`: With `--gha`, collects the files matched by `GITHUB_ACTIONS_GLOBS`, drops excluded paths, and hands them to `GHAParser` in a single call; runs before `parse_manual_entries` so a manual entry can merge into a detected action
- `parse_manual_entries`: Invokes `ManualParser` on the manual entries file (default `config/soup-manual.json`) when it exists; parsed after auto-detected packages so a manual entry can merge into an auto-detected entry with the same language and package name (entries are keyed `<language>:<package>`, so a manual entry that omits `language` merges only into the `JS` entry of that name); see `SOUP::ManualParser` for how a manual entry merges into a lockfile entry with the same key
- `enforce_vendored_coverage`: Fails the run (sets the error exit code) when a committed file matched by `--vendored_globs` has no SOUP entry, matched on the entry's `file` path, or on the basename when that `file` is a bare filename
- `read_cached_packages`: Loads previously entered user choices from cache
- `build_license_pattern`: Compiles `--licenses_file` into the allowlist matcher, anchoring every entry on word boundaries so a license that merely contains an allowlisted entry (e.g. npm's proprietary `UNLICENSED` containing `Unlicense`) no longer passes the compliance gate; an empty allowlist matches nothing rather than everything
- `migrate_legacy_cache_keys(cache)`: Moves entries from caches written before packages were keyed by language (bare package-name keys) to their `<language>:<package>` key, using the `language` each entry recorded, so an entry is never applied to a same-named package from another ecosystem; an existing qualified key wins over a migrated one, and an entry with no recorded language keeps its bare key
- `apply_cached_metadata(key, package)`: Looks the package up by its qualified key (falling back to the bare name only for a legacy entry with no recorded language) and copies `risk_level`, `requirements`, and `verification_reasoning` from the cache onto the package, each coerced to a string so an entry lacking one of those keys leaves the field missing (prompted, defaulted by `--auto_reply`, or rejected by `--no_prompt`) rather than crashing. `last_verified_at` is copied only when the cached entry records the same version, so a version change is re-stamped with the current date instead of asserting the older verification. For a package whose registry lookup failed this run it first calls `restore_unresolved_metadata`
- `restore_unresolved_metadata(package, cached)`: Restores `license`, `description`, and `website` from the cached entry when the package is marked `unresolved`, so a transient registry outage never downgrades an already-verified entry to `NOASSERTION`. Applied only when the cached entry records the *same* version, since licenses change between releases and carrying an older version's license onto a newly pinned one would assert something never verified
- `validate_license(package, license_pattern, exceptions)`: With `--licenses`, skips packages listed in `--exceptions_file`, warns on an empty license, and warns on a license that does not match the allowlist, setting the error exit code unless the license is `NOASSERTION`
- `check_packages`: Validates licenses, then for each package applies cached metadata, applies the transitive-dependency defaults (`apply_dependency_defaults` writes the lowest risk level and `DEPENDENCY_TEXT`), prompts for anything still missing (a prompt answer is stripped, so a blank or whitespace-only answer counts as missing), stamps `last_verified_at` when it is still blank, and appends the markdown row
- `prompt_for_metadata` / `prompt_missing_field`: For each of risk level, requirements, and verification reasoning still blank, applies the `--auto_reply` default (lowest risk level, `DEPENDENCY_TEXT`), raises `MissingMetadataError` under `--no_prompt`, or asks through `TTY::Prompt` (a select menu of `RISK_LEVELS_SCREEN` for the risk level, free text for the other two)
- `ensure_metadata_complete!`: Raises `MissingMetadataError` when any of the three verification fields is still blank after the prompts
- `append_markdown_row` / `markdown_cell` / `sanitize_markdown_description`: Render one package as a row of the ten-column `docs/soup.md` table; the description is sanitized into a local (pipes removed, HTML entities decoded with Nokogiri) rather than mutating the package, and every cell has whitespace collapsed and code spans trimmed
- `save_files`: The success path. Writes cache and markdown documentation files, replacing both wholesale — which is what lets a removed dependency drop out of the register. Only reached when every package completed `check_packages`. A run that detected no packages at all (every parser skipped, invoked from the wrong directory, lockfiles missing) writes neither file and warns on stderr instead, so an empty detection set can never wipe the register
- `save_partial_state`: The failure path. Persists only the packages that finished the whole `check_packages` iteration (`Package#verified?`), merged over the cache read at startup, so an interrupted run keeps the verification work it did complete without blanking the metadata of packages it never reached. Deliberately does not write the markdown register, because `@markdown` holds only the rows appended before the failure and a stale-but-complete table beats a truncated one

**Internal Dependencies:**

- `SOUP` module (`RISK_LEVELS_SCREEN`)
- `SOUP::HttpClient` (`validate_env!`)
- `SOUP::Options`
- `SOUP::Package`
- `SOUP::Status`
- `SOUP::Error` hierarchy
- All parser classes

**External Dependencies:**

- `fileutils`
- `json`
- `nokogiri`
- `open3` (runs `git ls-files` in `git_tracked_files`)
- `set`
- `tty-prompt`
- The `git` CLI, optional: without it `node_modules/` and `vendor/` are skipped entirely

### SOUP::Options

**Purpose:** Command-line argument parsing and configuration management.

**Location:** `lib/soup/options.rb`

**Key Components:**

- `parse`: Parses command-line arguments and returns the configured options object. When neither `--licenses` nor `--soup` is given it enables both, so a bare `soup` invocation runs the full license check and register generation
- Configuration attributes: `cache_file`, `markdown_file`, `licenses_file`, `exceptions_file`, `manual_file`, `ignored_folders`, `vendored_globs`
- Skip flags: `skip_bundler`, `skip_composer`, `skip_gradle`, `skip_importmap`, `skip_npm`, `skip_pip`, `skip_spm`, `skip_yarn`
- Opt-in scan flag: `gha` (`--gha`), off by default so CI tooling is registered only by projects that ship it
- Mode flags: `licenses_check`, `soup_check`, `no_prompt`, `auto_reply`
- `-h` / `--help`: Prints the usage and exits with `Status::SUCCESS_EXIT_CODE`

**Internal Dependencies:**

- `SOUP::Status`

**External Dependencies:**

- `optparse`

### SOUP::Package

**Purpose:** Data model representing a third-party package with IEC 62304 required metadata.

**Location:** `lib/soup/package.rb`

**Key Components:**

- `self.sanitize_description(text, first_sentence:, strip_markdown:)`: Class method that sanitizes package descriptions by returning nil for nil/empty input, replacing Markdown reference links (`[text][label]`) with their text, extracting the first sentence, wrapping URLs, and stripping markdown characters
- Parser-produced attributes, written by `BaseParser#build_package` (which `ManualParser#build_entry` also goes through): `file`, `language`, `package`, `version`, `license`, `description`, `website`, `dependency`. `license`, `description`, and `website` are re-written by `Application#restore_unresolved_metadata` when this run could not reach the registry
- Verification attributes, filled in by `Application#check_packages` from the cache, the dependency defaults, or the prompts: `last_verified_at`, `risk_level`, `requirements`, `verification_reasoning`
- `unresolved`: True when this run's registry lookup failed (network fault, 404 for a package absent from the registry, 403 for a private one) so license/description/website could not be fetched. Drives `Application#restore_unresolved_metadata`. Deliberately not serialized by `as_json` — it describes the run, not the package
- `self.key_for(language, name)` / `key`: Build the `<language>:<package>` key every package is stored under, so a name that exists in two ecosystems (a `json` gem and a `json` npm package) does not overwrite itself in the packages hash or the cache
- `verified?`: Returns true when all four verification fields (`last_verified_at`, `risk_level`, `requirements`, `verification_reasoning`) are non-empty
- `as_json`: Serializes the package to JSON format — the ten register columns only; `file`, `dependency`, and `unresolved` are run/parse state and are excluded
- `to_json`: JSON string representation

### SOUP::Status

**Purpose:** Defines application exit codes.

**Location:** `lib/soup/status.rb`

**Key Components:**

- `SUCCESS_EXIT_CODE`: 0
- `ERROR_EXIT_CODE`: 1

### SOUP::Error Hierarchy

**Purpose:** Defines the structured exception hierarchy raised throughout the application. All errors descend from `SOUP::Error` (a `StandardError`) so the top-level rescue in `bin/soup.rb` catches every soup-internal error.

**Location:** `lib/soup/errors.rb`

**Key Components:**

- `Error`: Base class for all soup-raised errors
- `ConfigurationError`: Missing or malformed licenses/exceptions file, malformed cache file (an absent cache is not an error), or an out-of-range `SOUP_HTTP_*` value
- `InvalidLockfileError`: Structurally malformed or unsupported lock file
- `UnsupportedFormatError`: Recognized lock file with an unsupported format version (subclass of `InvalidLockfileError`)
- `RegistryError`: Abstract parent of the registry authentication and rate-limit aborts below. Never raised directly — a non-2xx registry response only warns and records the package as unresolved
- `AuthenticationError`: Registry authentication failure (subclass of `RegistryError`)
- `RateLimitError`: Registry rate-limit response (subclass of `RegistryError`)
- `MissingMetadataError`: Required IEC 62304 metadata missing in `--no_prompt` mode or after prompting

### SOUP::HttpClient

**Purpose:** Centralized HTTP GET utility with timeout and retry logic.

**Location:** `lib/soup/http_client.rb`

**Key Components:**

- `DEFAULT_MAX_RETRIES`: Default maximum retry attempts (3); private constant
- `DEFAULT_TIMEOUT_SECONDS`: Default HTTP request timeout in seconds (5); private constant
- `THREAD_COUNT`: Public constant set to `Etc.nprocessors`; used by `BaseParser#parallel_each` as the thread-pool size for parallel metadata fetching
- `self.validate_env!`: Parses `SOUP_HTTP_MAX_RETRIES` (integer >= 0) and `SOUP_HTTP_TIMEOUT` (integer >= 1) once, memoizing both values, and raises `ConfigurationError` naming the variable and the bad value otherwise; called from `Application#validate_config!` so a bad override fails before any package is detected
- `self.max_retries`: Returns the memoized retry count, overridable via the `SOUP_HTTP_MAX_RETRIES` environment variable
- `self.default_timeout`: Returns the memoized request timeout in seconds, overridable via the `SOUP_HTTP_TIMEOUT` environment variable
- `TRANSIENT_ERRORS`: Public constant listing every network fault treated as retryable — the timeouts (`Net::OpenTimeout`, `Net::ReadTimeout`, `Net::WriteTimeout`), dropped or refused connections (`Errno::ECONNRESET`, `Errno::EPIPE`, `Errno::ECONNREFUSED`, `Errno::EHOSTUNREACH`, `Errno::ENETUNREACH`), DNS failure (`SocketError`), TLS interruption (`OpenSSL::SSL::SSLError`), and truncated replies (`EOFError`, `Net::HTTPBadResponse`). It is the single source of truth: `self.get` retries this list and `BaseParser#registry_response` rescues this same constant, so the two can never drift apart. HTTP status codes are deliberately excluded — a 4xx/5xx is a response for the caller to inspect, not a transport failure
- `self.get(url, max_retries: nil, **options)`: Performs HTTP GET with automatic retry on every class in `TRANSIENT_ERRORS`, warning with the exception class and message on each attempt and re-raising once retries are exhausted

**External Dependencies:**

- `etc`
- `httparty`
- `net/http` (for the `Net::` timeout and bad-response classes in `TRANSIENT_ERRORS`)
- `openssl` (for `OpenSSL::SSL::SSLError` in `TRANSIENT_ERRORS`)

### SOUP::GenericParser

**Purpose:** Parser delegation wrapper that validates inputs and delegates to specific parsers.

**Location:** `lib/soup/parsers/generic.rb`

**Key Components:**

- `parse(parser, file, packages)`: Validates arguments and delegates to specific parser

**External Dependencies:**

- None; the class only validates its arguments and delegates

### SOUP::BaseParser

**Purpose:** Abstract base class providing the shared logic inherited by every language-specific parser: parallel metadata fetching, package construction, license normalization, and sibling-file resolution.

**Location:** `lib/soup/parsers/base.rb`

**Key Components:**

- `parse(file, packages)`: Abstract method that raises `NotImplementedError` unless overridden by a subclass
- `parallel_each(work_items, packages, &)`: Fetches metadata for the work items concurrently via `Parallel.map(..., in_threads: HttpClient::THREAD_COUNT)` and collects the results
- `collect_packages(results, packages)`: Compacts the fetched results and keys them by `Package#key` (`<language>:<package>`) into the packages hash, so same-named packages from different ecosystems do not overwrite each other
- `store_package(packages, package)`: Writes one package under its key; when the key is already present (a nested `node_modules` copy, a multi-version `yarn.lock` entry, several lockfiles in a monorepo) it joins the distinct versions, sorted, into one version string (`1.0.0, 2.0.0`), keeps the resolved entry's metadata over an unresolved one, and marks the package direct if any occurrence is direct (the merge itself is `merge_versions`). `collect_packages` and the Composer parser write through it; `ManualParser` assigns a new key directly and merges into an existing one with its own rule (`merge_into_lockfile_entry`)
- `build_package(...)`: Constructs a `SOUP::Package` with normalized fields
- `unresolved_package(name:, file:, language:, version:, dependency:)`: Records a package whose registry lookup failed, carrying everything the lock file already supplied (name, version, direct/transitive) with the license set to `NOASSERTION` and `Package#unresolved` set. A failed lookup is a metadata gap, not evidence the dependency is absent, so the entry stays in the register rather than being dropped (which would understate it) or aborting the run (which would discard every package resolved so far)
- `registry_response(url, label:, outcome:, **)`: The single GET entry point for every parser that talks to a registry. Absorbs the `HttpClient::TRANSIENT_ERRORS` fault `HttpClient.get` re-raises once its retries are exhausted, warning and returning nil — because `Parallel.map` propagates the first exception and aborts every other in-flight lookup, so one unreachable registry must not kill the whole scan. `label` names what is being skipped (the package for single-source parsers, the URL for Gradle's mirror loop) and `outcome` states what happens next, since most parsers record the package without registry metadata while Gradle only advances to the next repository
- `normalize_license(license)`: Maps URL-style license values (a link to a licence file names no licence) to `NOASSERTION`; every named identifier, `Unlicense` included, passes through so the `config/licenses.json` allowlist can match it
- `sibling_file(file, suffix)`: Resolves a sibling manifest path next to a lock file
- `manifest_mentions?(main_file, token)`: Token-boundary test for whether a dependency is declared directly in a source-code manifest; matches only when `token` is not flanked by identifier characters so a name that is a substring of another coordinate (e.g. `androidx.core:core` vs `androidx.core:core-ktx`) is not misclassified. Used by the Gradle and SPM parsers
- `lookup_npm_registry_version(payload, name:, version:)`: Extracts a specific version hash from an npm-style registry payload; shared by the NPM, Yarn, and Importmap parsers
- `successful_registry_response(url, label:, **)`: The shared lookup sequence every single-source parser runs — GET through `registry_response`, then return the response only when it is a usable 200 (`accepted_registry_response`). An `empty_response?` result returns nil, and a non-200 returns nil after warning with `http_error_message` naming `label`, so the caller records the package via `unresolved_package`. Extra keywords (e.g. `headers:`) reach `registry_response`. Used by the Bundler (latest-version lookup), Importmap, and PIP (latest-release fallback) parsers and by `resolve_npm_package`; the SPM and GHA parsers use `github_repository_response` instead, because GitHub's rate-limit and bad-credentials responses must abort before any warning
- `npm_registry_url(name)`: Builds the packument URL for an npm package name; shared by the three npm consumers (NPM, Yarn, Importmap)
- `parse_registry_json(response, label:)`: Parses a usable 200 body and returns it only when it is a JSON object. A body that is not JSON (a proxy or captive-portal HTML page, a truncated CDN response) or JSON that is not an object returns nil after warning with `label` and the first 200 characters of the body, so the caller records the package via `unresolved_package` instead of a `JSON::ParserError` aborting `Parallel.map`. Used by every registry-backed parser except Gradle, whose POMs are XML parsed with Nokogiri
- `accepted_registry_response(response, url:, label:)`: The acceptance half of `successful_registry_response`, for a caller that must inspect the raw response first (the PIP parser's 404 fallback): returns the response when it is a non-empty 200, otherwise nil, warning via `http_error_message` on a non-200
- `resolve_npm_package(file:, name:, version:, dependency:)`: The whole `fetch_package` of the NPM and Yarn parsers, which know the version up front — looks the packument up via `successful_registry_response` with a `name@version` label, parses it with `parse_registry_json`, extracts the pinned version with `lookup_npm_registry_version`, and builds it with `build_npm_registry_package`, recording the package via `unresolved_package` when the lookup fails or the version is absent. Importmap resolves the version from that very response and so calls the lower-level helpers itself, naming only the package
- `build_npm_registry_package(file:, name:, version:, package_details:, dependency:)`: Builds a `SOUP::Package` from an npm-registry per-version payload, sharing the `JS` language tag and the license/description/website extraction across the three npm consumers, which differ only in how the version became known and whether the package is direct
- `npm_registry_license(raw_license)`: Coerces the npm registry `license` field to a plain string, so the legacy object form (`{"type": "MIT", "url": ...}`) returned for older package versions does not reach `validate_license` as a Hash; reached through `build_npm_registry_package`, so it is shared by all three npm consumers (NPM, Yarn, Importmap)
- `empty_response?(response)`: The guard every registry-backed parser except Gradle (which checks for a 200 directly) applies to a `registry_response` result before parsing it — true when the lookup returned no response at all (a transient fault was swallowed) or returned an empty body, both of which are recorded via `unresolved_package`. It replaces the former `response.nil?` guard, which only covered the empty-body case because `HTTParty::Response` overrides `#nil?` to mean "body is nil or empty"; that override is deprecated, so the guard emitted a deprecation warning per lookup and would have silently narrowed to a plain object check on removal, letting empty bodies reach `JSON.parse`. It deliberately tests `unless response` rather than `response.nil?`, since calling `#nil?` on the response is itself the deprecated call
- `reason_phrase(response)`: Reads the HTTP reason phrase ("Not Found", "Service Unavailable") by reaching through to the underlying `Net::HTTPResponse` rather than calling `response.message`. `HTTParty::Response` does not define `#message`, so that call falls through `method_missing`, which first forces `parsed_response` and hands the body to HTTParty's own JSON parser — and that parser still passes `quirks_mode:`, a keyword `json` 3.0 removed. On Ruby 4 / `json` 3.x every 4xx or 5xx from a registry therefore aborted the whole scan with "unknown keyword: quirks_mode" instead of warning about the one package. Keeping the error path off `parsed_response` is the point of a diagnostic message; used by `http_error_message` and `github_error_message`
- `http_error_message(response, url:, package:)`: Builds an actionable error message (status code, reason phrase via `reason_phrase`, URL, package, truncated body) for non-2xx responses
- `github_repository_response(repo_path, label:)`: GETs `https://api.github.com/repos/<owner>/<repo>` through `registry_response`, sending `Authorization: token $GITHUB_TOKEN` when the variable is set, and returns the response only when it is a non-empty 200. A rate-limit or bad-credentials response raises `RateLimitError` / `AuthenticationError`, since every remaining lookup would fail the same way; any other non-200 warns and returns nil so the caller records the package via `unresolved_package`. Shared by the SPM and GHA parsers
- `github_error_message(response)`: Reads GitHub's actionable error text from the JSON body's `message` field — where the rate-limit and bad-credentials strings live, not in the HTTP reason phrase — joined ahead of `reason_phrase`
- `NOASSERTION_LICENSE`: Public constant for the `NOASSERTION` license value
- `NPM_REGISTRY_ROOT`: Private constant for the npm registry base URL consumed by `npm_registry_url`
- `GITHUB_API_ROOT`: Private constant for the GitHub API base URL consumed by `github_repository_response`

**External Dependencies:**

- `json`
- `parallel`

### SOUP::BundlerParser

**Purpose:** Parses Ruby Gemfile.lock files and fetches metadata from RubyGems API.

**Location:** `lib/soup/parsers/bundler.rb`

**Key Components:**

- `parse(file, packages)`: Parses lock file via `Bundler::LockfileParser` and fetches package details from RubyGems, fetching metadata for all specs in parallel via the inherited `parallel_each` helper (`BaseParser`). Direct dependencies are the lock file's `DEPENDENCIES` section, which lists exactly the gems declared in the `Gemfile`. `Bundler::LockfileParser#specs` never contains bundler itself, so when the `Gemfile` declares `bundler` the lock file's `BUNDLED WITH` version is fetched through `fetch_package` like any other direct gem (`declared_bundler`, which wraps it in the private `LockedGem` name/version value object); without a `BUNDLED WITH` section it is not recorded. Any other declared gem with no locked spec (e.g. a gem restricted to another platform) is skipped without a lookup
- `fetch_package(...)`: Builds the gem from `rubygems_response`, or records it via `unresolved_package` (its single unresolved exit) when that returns nil, rather than aborting the scan
- `rubygems_response(spec)`: Walks `rubygems_candidates` in order and returns the first 200. It queries the versioned RubyGems endpoint first; when that version is not published (e.g. a platform-specific or yanked release) the gem's latest version is resolved and that version's endpoint re-queried. A swallowed network fault or empty body at any step short-circuits the chain — the registry is unreachable after every retry, so the remaining fallbacks would fail identically — and every non-200 dead end warns via `http_error_message`
- `rubygems_candidates(spec)` / `rubygems_version_url(name, version)`: A lazy enumerator of `[url, label, final]` candidates — the pinned version URL, then the latest version URL, whose `latest.json` lookup (through `successful_registry_response`) only runs once the pinned version has failed and ends the chain when it fails

**External Dependencies:**

- `bundler`
- `json`

### SOUP::ComposerParser

**Purpose:** Parses PHP composer.lock files.

**Location:** `lib/soup/parsers/composer.rb`

**Key Components:**

- `parse(file, packages)`: Parses `packages` and `packages-dev` from the lock file and extracts metadata entirely from the lock file itself; one of the two parsers (with `ManualParser`) that makes no registry call, so it does not use `parallel_each`. Direct dependencies are the exact `require`/`require-dev` keys of the sibling `composer.json`
- `extract_composer_license(raw)`: Normalizes the Composer `license` field, which the schema permits as either a single string or an array of SPDX strings

**External Dependencies:**

- `json`

### SOUP::GradleParser

**Purpose:** Parses Kotlin/Gradle `buildscript-gradle.lockfile` (buildscript classpath) and `gradle.lockfile` (runtime classpath) files, and fetches metadata from Maven repositories.

**Location:** `lib/soup/parsers/gradle.rb`

**Key Components:**

- `parse(file, packages)`: Parses lock file and fetches package details, in parallel via the inherited `parallel_each` helper (`BaseParser`). Selects `classpath` entries for `buildscript-gradle.lockfile` and non-test, non-debug `RuntimeClasspath` entries for `gradle.lockfile`
- `fetch_package(...)`: Fetches the coordinate's POM from the repositories in `REPOSITORY_URLS` (Maven Central first) and reads the description and website from `/project/description` and `/project/url`, and the license through `pom_license`. The `search.maven.org` search API is not used: it returns no license, description, or website fields. A coordinate that no repository resolves is warned about and still recorded via `unresolved_package`, so the coordinate stays in the register and the scan continues
- `fetch_pom(group_id, artifact_id, version, repositories)`: Tries each repository in order and returns the first POM served with HTTP 200, together with the repository that served it; otherwise returns the last response and URL for the skip warning
- `pom_license(document, repository)`: Joins the POM's `<licenses>/<license>/<name>` values. When the POM declares none it follows `<parent>` (via `parent_pom`, looked up in the same repository then Maven Central), because many artifacts inherit their licenses from a parent POM (for example `guava` from `guava-parent`). Returns `NOASSERTION` when no POM within `MAX_POM_DEPTH` names a license, so the gap is reported rather than recorded as an empty license
- Repository failures are absorbed by the inherited `BaseParser#registry_response`, which swallows any `HttpClient::TRANSIENT_ERRORS` fault on one repository (warned, returns nil) so the caller falls through to the next source, instead of `Parallel.map` propagating the exception and aborting every other in-flight lookup. It is passed an explicit `outcome` (`trying the next repository`) so the warning does not claim the package was recorded
- `read_main_gradle_file(file)`: Resolves the build script next to the lock file, trying the Groovy DSL `build.gradle` then the Kotlin DSL `build.gradle.kts` (the Gradle 8.x+ default for new Android/Kotlin projects); raises `InvalidLockfileError` when neither exists. The contents are passed to `manifest_mentions?` for direct/transitive classification
- `unresolved_message(response, url:, package:)`: Builds the skip warning, falling back to a "network error on last Maven lookup" message when the last repository raised a transient network error and there is no HTTP status to report
- `REPOSITORY_URLS`: Private constant listing the Maven repository URLs tried in order (`repo1.maven.org/maven2`, `maven.google.com`, `plugins.gradle.org/m2`, `jitpack.io`, the Sonatype snapshots repo)
- `MAX_POM_DEPTH`: Private constant bounding how many POMs (the artifact's own plus its `<parent>` ancestors) `pom_license` inspects
- `MAIN_FILE_NAMES`: Private constant listing the build script names tried by `read_main_gradle_file`

**External Dependencies:**

- `net/http`
- `nokogiri`

### SOUP::NPMParser

**Purpose:** Parses JavaScript package-lock.json files and fetches metadata from NPM registry.

**Location:** `lib/soup/parsers/npm.rb`

**Key Components:**

- `parse(file, packages)`: Parses lock file and fetches package details from NPM registry in parallel via the inherited `parallel_each` helper (`BaseParser`). Requires `lockfileVersion` 2 or later (a lock file with no `packages` key raises `UnsupportedFormatError`); `dev` entries are excluded, and so are first-party entries that are never installed from the registry — workspace directories whose key carries no `node_modules/` segment (e.g. `packages/app`, and the root `""` key), `"link": true` workspace symlinks, and packages whose `resolved` is a `file:` path — so they are neither looked up nor recorded (`third_party_entry?`). Direct dependencies are the exact `dependencies`/`devDependencies` keys of the sibling `package.json`

**External Dependencies:**

- None; the registry fetching and parallelization are inherited from `SOUP::BaseParser`

### SOUP::PIPParser

**Purpose:** Parses Python requirements.txt files and fetches metadata from PyPI.

**Location:** `lib/soup/parsers/pip.rb`

**Key Components:**

- `parse(file, packages)`: Parses requirements file and fetches package details from PyPI in parallel via the inherited `parallel_each` helper (`BaseParser`). Only exact `==` pins are supported; comments and PEP 508 environment markers are stripped, and a line carrying a loose constraint (`>=`, `~=`, `!=`, `<`, `>`) is warned about and skipped
- `read_direct_dependencies(file)`: Reads the sibling `requirements.in` (the compiled-from source) for the direct dependency names; with no `.in` file every package stays transitive
- `normalize_pip_name(name)`: PEP 503 name normalization (lowercase, runs of `-`, `_`, `.` collapsed to `-`) so direct/transitive matching is case- and separator-insensitive
- `fetch_package(...)`: Looks the package up through `pypi_response` and builds it from the returned `info`, or records it via `unresolved_package`. Any PEP 508 extras (`package[extra]`) are dropped from the name first — extras select optional features of the same distribution, so they are not part of the name PyPI is queried for, nor of the name matched against the direct dependencies
- `pypi_response(distribution, version, label:)`: Queries the pinned release (`https://pypi.org/pypi/NAME/VERSION/json`, both segments escaped with `URI.encode_www_form_component` so a name needing escaping cannot alter the request path) so the recorded license, summary and website are those of the pinned version, not of the latest release. Only when PyPI answers 404 for that release (e.g. a deleted version) does it warn that metadata comes from the latest release and fall back to the unversioned `https://pypi.org/pypi/NAME/json` through `successful_registry_response`; any other non-200, network fault or empty body records the package via `unresolved_package` without a fallback
- `pypi_info(response, label:)`: Parses the PyPI response through `parse_registry_json` and returns its `info` object, warning and returning nil when the payload has none so the package is recorded via `unresolved_package`
- `extract_pip_license(info)`: Prefers the SPDX `license_expression` field (PEP 639), then the PyPI trove `License ::` classifiers, then the raw `license` field
- `extract_pip_website(info)`: Uses `home_page` when set, otherwise the `project_urls` entry labelled Homepage, Source, Source Code, Code, Repository or GitHub (labels compared case- and punctuation-insensitively), otherwise the first project URL
- `LOOSE_CONSTRAINT_PATTERN`: Private constant matching the `<`, `>`, `!`, `~` characters that mark an unsupported non-exact pin
- `REQUIREMENT_NAME_PATTERN`: Private constant matching the leading PEP 508 distribution name of a `requirements.in` line, before any extras, constraint, or environment marker
- `WEBSITE_URL_LABELS`: Private constant listing, in preference order, the normalized `project_urls` labels `extract_pip_website` accepts as the website

**External Dependencies:**

- `json`
- `uri` (for `URI.encode_www_form_component` in `pypi_response`)

### SOUP::SPMParser

**Purpose:** Parses Swift Package Manager Package.resolved files and fetches metadata from GitHub API.

**Location:** `lib/soup/parsers/spm.rb`

**Key Components:**

- `parse(file, packages)`: Parses resolved file (both the v1 `object` wrapper and the flat v2+ shape) and fetches package details from GitHub API in parallel via the inherited `parallel_each` helper (`BaseParser`). A pin that resolves to a private repository is warned about but still recorded with the metadata GitHub returned — the lookup succeeded, and a private component belongs in the register like any other
- `pin_version(pin)`: Resolves the pinned identifier, taking the state's `version`, `branch`, or `revision` so branch- and revision-based pins are recorded rather than left empty
- `github_repo_path(location)`: Extracts `owner/repo` from the HTTPS, HTTPS-with-`.git`, or SSH form of a pin location
- `pin_repo_name(repo_path, pin_id)`: Names a pin whose GitHub lookup failed (non-200, network error, or empty body) after the repository segment of `github_repo_path` — the same name a successful lookup records from GitHub's `name` field — rather than the lowercased SwiftPM `identity`, so both paths share one `Swift:<name>` key and a cached `.soup.json` entry is still restored during an outage. Falls back to the pin identity only when the location is not a GitHub URL. The same name drives the `manifest_mentions?` check and the warning labels
- `read_main_swift_file(file)`: Resolves the direct-dependency manifest for `Package.resolved` files that are nested inside an Xcode project bundle by trying, in order, a sibling `Package.swift` (or matching `<Name>.swift`), an enclosing `Tuist/Dependencies.swift` when the resolved file lives under a Tuist directory, a sibling `<Name>.xcodeproj/project.pbxproj`, and finally the `project.pbxproj` of an enclosing `*.xcodeproj` higher up the tree (`enclosing_xcodeproj_pbxproj` and `tuist_dependencies_path` are its helpers). `parse` raises `InvalidLockfileError` when none of them resolves; otherwise the manifest is passed to `manifest_mentions?` to classify direct vs transitive dependencies
- `GITHUB_URL_NOISE`: Private constant stripping the GitHub host prefix and `.git` suffix consumed by `github_repo_path`
- Looks each pin up through the inherited `BaseParser#github_repository_response`, which sends `GITHUB_TOKEN` when set and aborts on rate-limit and bad-credentials responses

**External Dependencies:**

- `json`

### SOUP::YarnParser

**Purpose:** Parses JavaScript yarn.lock files and fetches metadata from NPM registry.

**Location:** `lib/soup/parsers/yarn.rb`

**Key Components:**

- `parse(file, packages)`: Parses lock file and fetches package details from NPM registry in parallel via the inherited `parallel_each` helper (`BaseParser`). Only Yarn v1 lock files are supported — an unparseable file raises `UnsupportedFormatError`. Locally vendored packages whose `package.json` spec starts with `file:vendor` are excluded
- `manifest_dependency_specs(main_file_json)`: Merges the sibling `package.json` `dependencies`, `devDependencies`, `optionalDependencies`, and `peerDependencies` into a name-to-spec map that drives both the direct-dependency flag and the `file:vendor` exclusion
- `DEPENDENCY_SECTIONS`: Private constant listing the four `package.json` dependency sections read above

**External Dependencies:**

- `json`
- `yarn_lock_parser`

### SOUP::ImportmapParser

**Purpose:** Parses a Rails importmap pin file (`config/importmap.rb`) and treats CDN-pinned dependencies as third-party SOUP, fetching metadata from the NPM registry.

**Location:** `lib/soup/parsers/importmap.rb`

**Key Components:**

- `parse(file, packages)`: Reads `pin` directives and keeps only those whose `to:` target starts with `http` — the test is the protocol, not a CDN allowlist, so any CDN a project pins against (esm.sh, jspm.io, jsdelivr, and any other) is covered without a code change. It then derives the npm package name and version from the URL and fetches metadata in parallel via the inherited `parallel_each` helper (`BaseParser`). Pins whose target is a local asset path rather than a URL (e.g. `pin "application"`, or a `*.js` file served out of `vendor/`) are therefore skipped. Unpinned "latest" pins resolve to the registry's latest dist-tag
- `name_and_version_from_url(url)`: Strips the protocol/host and CDN routing prefix, then reads the scoped or plain npm package name and the optional `@version` that follows it
- `PIN_REGEX`: Private constant matching `pin "name", to: "url"` directives
- Reuses the npm helpers in `BaseParser` — `npm_registry_url`, `successful_registry_response`, `lookup_npm_registry_version`, and `build_npm_registry_package` — rather than holding its own registry URL. Every importmap pin is recorded as a direct dependency (`dependency: false`)

**External Dependencies:**

- None; the registry fetching and parallelization are inherited from `SOUP::BaseParser`

### SOUP::GHAParser

**Purpose:** Records the GitHub Actions a project references through `uses:` as SOUP entries when `--gha` is given.

**Location:** `lib/soup/parsers/gha.rb`

**Key Components:**

- `parse(files, packages)`: Takes every action and workflow file `Application#parse_github_actions` found — an array, unlike the lock-file parsers, so each repository is looked up once however many files use it — groups the references by repository, and fetches each repository's metadata in parallel via the inherited `parallel_each` helper
- `collect_references(files)`: Keeps every `uses:` value as an `<owner>/<repo>` reference with its ref, grouped case-insensitively. Sub-path actions (`github/codeql-action/init`) and reusable workflows (`org/repo/.github/workflows/ci.yml`) fold into their repository; local (`./`) and `docker://` references are skipped, and any other value that is not `<owner>/<repo>[/<path>]@<ref>` is warned about and skipped
- `load_workflow(file)`: `YAML.safe_load_file` with `Date`/`Time` permitted and aliases enabled; a file that is not valid YAML raises `InvalidLockfileError`
- `uses_values(node)`: Walks the parsed document for every `uses` key with a string value, covering job steps, composite action steps, and reusable-workflow jobs. Because the YAML is parsed rather than grepped, commented-out lines and `uses:` text inside `run:` scripts are never recorded
- `fetch_package(occurrences)`: Names the entry `<owner>/<repo>` in lowercase — GitHub resolves names case-insensitively, and a stable key keeps the cached verification fields when a file changes the spelling — joins the distinct refs, sorted, into the version (`v6, v7`), records the first referencing file, and looks the repository up via `BaseParser#github_repository_response`. The license is GitHub's `spdx_id`, the description the first sentence of the repository description, and the website its `html_url`. Every entry is direct (`dependency: false`), so its verification fields come from the cache or the prompt, never the transitive defaults
- `LANGUAGE`, `LOCAL_REFERENCE_PREFIXES`, `USES_REFERENCE`: Private constants for the `GHA` language tag, the skipped reference prefixes, and the reference pattern

**External Dependencies:**

- `date`
- `json`
- `yaml`

### SOUP::ManualParser

**Purpose:** Reads manually-declared SOUP entries from a JSON file (default `config/soup-manual.json`) for vendored files and proprietary/commercial components that no package manager or registry can resolve.

**Location:** `lib/soup/parsers/manual.rb`

**Key Components:**

- `parse(file, packages)`: Parses a JSON array of entry objects, raising `InvalidLockfileError` if the file is not an array or an entry lacks a non-empty `package`; each entry becomes a `SOUP::Package`, stored as is when no package has its `<language>:<package>` key yet and otherwise merged into the existing one by `merge_into_lockfile_entry`
- `merge_into_lockfile_entry(existing, manual)`: The lockfile entry wins, because it updates itself: it keeps its version, license, description and website, takes the manual `file` (so `--vendored_globs` coverage still matches), becomes a non-dependency (so `apply_dependency_defaults` leaves the manual verification fields alone), and copies the manual `risk_level`, `requirements` and `verification_reasoning` that are non-empty. When the lockfile entry is unresolved, its `NOASSERTION` license and blank description and website are filled from the manual entry (`fill_unresolved_metadata`)
- Each entry supports `package` (required), plus optional `language`, `version`, `license`, `description`, `website`, and `file`; the `file` path lets the vendored-file coverage check (`Application#enforce_vendored_coverage`) match a committed file to its entry. An omitted `language` defaults to `JS` (the vendored-asset case the parser exists for) and an omitted `file` falls back to the manual entries file itself, so an entry with no `file` satisfies no vendored glob
- `build_entry(file, entry)`: Builds the `SOUP::Package` for one entry, applying those defaults and copying the pre-declared verification fields onto it
- Entries may pre-declare verification fields (`risk_level`, `requirements`, `verification_reasoning`); a cached `.soup.json` entry for the same key overrides them in `Application#apply_cached_metadata`, and any field still missing is prompted for like any other package
- `REQUIRED_KEY`: Private constant for the required `package` field
- `REGISTRY_FIELDS` / `VERIFICATION_FIELDS`: Private constants naming the fields `merge_into_lockfile_entry` fills or copies

**External Dependencies:**

- None declared; `JSON` reaches this parser through the `SOUP::BaseParser` require chain, and the entries are read locally with no registry call

## Software of Unknown Provenance

See [soup.md](soup.md) for the complete list of third-party dependencies. The `soup.md` file is auto-generated by the `soup` tool itself; never edit it directly. All metadata is sourced from `.soup.json` (cache), the lock files found anywhere under the project directory, and the manual entries file, plus action and workflow files when `--gha` is given.

### Risk Level Classification (per IEC 62304)

| Level | Definition |
| :--- | :--- |
| Low | Cannot lead to harm |
| Medium | Can lead to reversible harm |
| High | Can lead to irreversible harm |

### Requirements

Explains why this library is needed. Examples:

- "HTTP client for REST API access"
- "Command-line argument parsing"
- "XML parsing"
- "Dependency" — used when the package is only present transitively, not directly required

### Verification Reasoning

Explains why this specific library was chosen over alternatives. Examples:

- "Industry standard with active maintenance"
- "Official SDK provided by vendor"
- "Most popular library on rubygems.org"
- "Dependency" — used when the package is only present transitively, not directly required

### Validation

All packages are validated against:

- Authorized license list (`config/licenses.json`)
- Package-specific exceptions (`config/exceptions.json`)

Validation criteria for SOUP entries: Accuracy (Requirements match actual usage), Completeness (all lock-file packages present in `.soup.json`), Staleness (removed packages absent), Risk Level (appropriate for the package's function).

## Critical algorithms

### Package Detection Algorithm

**Purpose:** Recursively scans the project directory for supported lock files.

**Location:** `lib/soup/application.rb` in `detect_packages` method

**Implementation:**

1. Iterates through the `PARSER_REGISTRY` lock file names
2. Uses glob pattern to find matching files recursively
3. Excludes `node_modules/` and `vendor/` directories, except files git tracks there (`git_tracked_files`)
4. Excludes user-specified ignored folders
5. Skips files whose package manager is disabled by a skip flag — the guard runs before the "Reading file" announcement so a dropped file is never announced
6. Delegates to the appropriate parser through `SOUP::GenericParser`, which type-checks the parser, file path, and packages hash
7. Runs `parse_github_actions` (only with `--gha`), `parse_manual_entries`, and then `enforce_vendored_coverage` once every lock file has been parsed

**Complexity:** O(n) where n is the number of files in the project

### License Validation Algorithm

**Purpose:** Validates that all dependencies use approved open-source licenses.

**Location:** `lib/soup/application.rb` in `validate_license` and `build_license_pattern` methods (both invoked from `check_packages`)

**Implementation:**

1. `build_license_pattern` loads the authorized licenses and compiles them into a single matcher, anchoring each entry on word boundaries (`(?<!\w)entry(?!\w)`, with `Regexp.escape` applied so operator-supplied entries cannot inject regex metacharacters)
2. Loads package-specific exceptions from configuration file
3. For each detected package:
   - Skips it if the package is in the exceptions list
   - Warns when the license is empty or missing, without failing the run (the same treatment as `NOASSERTION`), so a package that was never checked is visible in the output
   - Checks if the license matches any authorized entry on a word boundary (case-insensitive)
   - Reports error if license is not approved and not `NOASSERTION`

**Why word boundaries rather than substring or exact match:** allowlist entries are license *families* as often as exact identifiers — `Apache` is meant to cover `Apache-2.0`, `BSD` to cover `BSD-3-Clause` — so an exact-match test would reject nearly every real-world SPDX identifier. A plain substring test (the BUG-004 defect) went too far the other way: any license string that merely *contained* an entry passed the compliance gate, so npm's `UNLICENSED` (proprietary, no rights granted) passed on the strength of containing `Unlicense`. Word boundaries keep `apache` matching `apache-2.0` while stopping `unlicense` from matching `unlicensed`, because `-` and `.` are boundaries but a trailing letter is not.

Word-boundary anchoring cannot rescue an entry that is genuinely a substring of a non-compliant license *name*, so two allowlist entries were removed in the same change: bare `BSL` is replaced by the precise `BSL-1.0` and `BSL 1.0` for Boost, and `Copyright` (which matched virtually any proprietary notice) is dropped entirely. `BSL` is an abbreviation collision rather than a version series: `BSL-1.0` is the Boost Software License, permissive and the only version Boost has ever published, whereas "BSL 1.1" is the **Business** Source License — a different, source-available licence whose real SPDX identifier is `BUSL-1.1`. Both Boost spellings are listed because the `Boost` entry only covers the prose form, and neither `BSL` entry can match a `1.1` string — a bare copyright notice names no license, and `config/exceptions.json` is the intended mechanism for a package whose registry metadata is odd.

**A family entry cannot reach across a leading word character, so a prefixed identifier needs its own entry.** Word boundaries make `BSD` cover `BSD-3-Clause` (the `-` is a boundary) but not `0BSD`, because the leading `0` is a `\w` and the lookbehind rejects it. `0BSD` — the BSD Zero Clause License, OSI-approved and strictly more permissive than `BSD-2-Clause`, being that license with the attribution requirement removed — is therefore listed explicitly, alongside the `BSD Zero Clause` prose spelling that some registries emit. It is the only SPDX identifier in common use where an allowlisted family name is prefixed by an alphanumeric, which is why the lookbehind stays `(?<!\w)` rather than relaxing to `(?<![a-z])`: a named entry documents exactly what was approved, whereas admitting any digit prefix would loosen every entry in the file at once. When a future licence turns out to be prefixed the same way, add the identifier here — do not reach for `config/exceptions.json`, which is scoped to one package and would suppress genuine licence changes for it later.

### Direct vs Transitive Dependency Classification Algorithm

**Purpose:** Classifies each detected package as a direct dependency (declared in the project's manifest) or a transitive dependency (pulled in only by other packages), recorded in `SOUP::Package#dependency`.

**Location:** Per-parser, using helpers in `lib/soup/parsers/base.rb` (`SOUP::BaseParser`)

**Implementation:**

1. For parsers whose manifest is structured data that can be parsed into an exact dependency set (Bundler, Composer, NPM, PIP, Yarn), the direct dependency names are read from that data (the lock file's `DEPENDENCIES` section for Bundler, the sibling `composer.json`/`package.json` dependency sections, the sibling `requirements.in` for PIP) and matched against package names with an exact-name comparison — PEP 503-normalized for PIP so case and `-`/`_`/`.` separators compare equal
2. For parsers whose manifest is source code that cannot be parsed into an exact set (Gradle build scripts, Swift `Package.swift`/`pbxproj`), `manifest_mentions?(main_file, token)` performs a token-boundary regex match so a name that is a substring of another coordinate is not misclassified
3. A package is marked transitive (`dependency: true`) when it is not found among the direct dependencies

### Vendored Coverage Enforcement Algorithm

**Purpose:** Ensures that committed vendored JS files cannot silently bypass the SOUP register by requiring each one to have a corresponding entry.

**Location:** `lib/soup/application.rb` in `enforce_vendored_coverage` method

**Implementation:**

1. Returns early when no `--vendored_globs` are configured
2. Collects the `file` paths declared by detected/manual packages, plus the bare filenames (entries whose `file` has no directory)
3. For each glob, expands matching files under the project root
4. Reports an error and sets the error exit code for any matched file whose relative path is not declared and whose basename matches no bare-filename entry, instructing the user to add it to the manual entries file

### Markdown Sanitization Algorithm

**Purpose:** Sanitizes package descriptions for safe markdown table inclusion.

**Location:** `lib/soup/application.rb` in `markdown_cell` method

**Implementation:**

1. Returns a single space for nil/empty values
2. Collapses any whitespace run (including embedded newlines and tabs) to a single space so a multi-line package description does not break the markdown table
3. Fixes MD038 lint rule violations (spaces inside backtick code spans)
4. Uses regex pattern ``[^`]*`` instead of ``\s*(.*?)\s*`` to avoid ReDoS vulnerability

### HTTP Retry Algorithm

**Purpose:** Handles transient network failures when fetching package metadata.

**Location:** `lib/soup/http_client.rb` in `SOUP::HttpClient.get` method

**Implementation:**

1. Attempts HTTP GET request with the configured timeout (`DEFAULT_TIMEOUT_SECONDS`, 5 seconds by default; overridable via `SOUP_HTTP_TIMEOUT`)
2. On any class in `TRANSIENT_ERRORS` (timeouts, connection resets/refusals, DNS failures, TLS interruptions, truncated replies):
   - Increments retry counter
   - Logs the retry attempt with the exception class, message, and counter
   - Retries up to the configured maximum (`DEFAULT_MAX_RETRIES`, 3 by default; overridable via `SOUP_HTTP_MAX_RETRIES`)
   - Raises the exception after max retries are exhausted, for `BaseParser#registry_response` to convert into a per-package skip

   Restricting this list to the two timeout classes was the ERR-001 defect: every other transient fault bypassed the retry loop on its first attempt and escaped into `Parallel.map`, which propagates the first exception and drops every other in-flight result — so a single connection reset aborted an entire multi-hundred-package scan.

### Parallel Metadata Fetching Algorithm

**Purpose:** Speeds up registry lookups by fetching package metadata concurrently instead of serially.

**Location:** `parallel_each` in `lib/soup/parsers/base.rb` (`SOUP::BaseParser`), invoked from the `parse` method of the Bundler, GHA, Gradle, Importmap, NPM, PIP, SPM, and Yarn parsers. The Composer and Manual parsers resolve everything locally and so do not use it

**Implementation:**

1. Builds a work-item list of packages discovered in the lock file
2. Processes the list with `Parallel.map(work_items, in_threads: HttpClient::THREAD_COUNT)` inside `BaseParser#parallel_each`
3. `THREAD_COUNT` is `Etc.nprocessors`, sizing the thread pool to the available CPU cores
4. Each thread fetches metadata through `SOUP::HttpClient.get` (which applies its own timeout and retry logic)

## Risk controls

### Input Validation

| Control | Implementation | Location |
| :--- | :--- | :--- |
| Parser argument validation | Type checking for parser, file path, and packages hash | `lib/soup/parsers/generic.rb` in `parse` method |
| Package name validation | Raises error if package name is nil | `lib/soup/package.rb` in `initialize` method |
| File path validation | Configuration, cache, manual-entry, and sibling-manifest paths are checked for existence (or the read is rescued) before being read; lock file paths need no check because `Dir.glob` only yields files that exist | `lib/soup/application.rb` in `validate_config!` / `validate_cache_file!` / `parse_manual_entries` / `read_cached_packages`; `lib/soup/parsers/pip.rb` in `read_direct_dependencies`; `lib/soup/parsers/spm.rb` in `read_main_swift_file`; `lib/soup/parsers/gradle.rb` in `read_main_gradle_file` |
| Command-line option validation | Uses OptionParser with defined option types | `lib/soup/options.rb` |

### Error Handling

Recoverable failures raise a subclass of `SOUP::Error` (`lib/soup/errors.rb`); the top-level rescue in `bin/soup.rb` catches them and reports a message.

| Failure Mode | Handling | Location |
| :--- | :--- | :--- |
| Invalid command-line options | Catches `OptionParser::ParseError`, displays error, exits with error code | `lib/soup/application.rb` in `configure_options` method |
| Missing or malformed config file | Raises `ConfigurationError`, naming the file, when a configuration file is absent, contains invalid JSON, or is not a JSON array of strings; and, naming the variable, when `SOUP_HTTP_TIMEOUT` or `SOUP_HTTP_MAX_RETRIES` is not an integer in range | `lib/soup/application.rb` in `validate_config!` / `validate_json!` methods; `lib/soup/http_client.rb` in `validate_env!` |
| Malformed cache file | Raises `ConfigurationError`, naming the file, when the cache is invalid JSON or is not a JSON object of package-entry objects. Raised before any state exists, so the `ensure`-block save cannot rewrite `.soup.json` with metadata-less entries or blank `docs/soup.md` | `lib/soup/application.rb` in `validate_cache_file!` method |
| API rate limiting | Raises `RateLimitError` (and `AuthenticationError` for bad credentials), suggesting `GITHUB_TOKEN`; both are global conditions that would fail every remaining GitHub lookup identically, so they abort rather than skip one package | `lib/soup/parsers/base.rb` in `github_repository_response` / `github_error_message` methods, reached from the SPM and GHA parsers' `fetch_package` |
| Network timeouts | Retry up to 3 times via `SOUP::HttpClient`, then re-raise | `lib/soup/http_client.rb` in `get` method |
| Transient network fault after retries | Any `HttpClient::TRANSIENT_ERRORS` fault (timeout, connection reset/refusal, DNS failure, TLS interruption, truncated reply) is retried, then the single package is warned about and recorded as unresolved rather than aborting the scan | `lib/soup/parsers/base.rb` in `registry_response`, used by every registry-backed parser (all but Composer and Manual) |
| Empty registry response body | A response carrying no body has nothing for `JSON.parse` to read, so it is treated exactly like a swallowed network fault and the package is recorded as unresolved | `lib/soup/parsers/base.rb` in `empty_response?`, used by the Bundler, GHA, Importmap, NPM, PIP, SPM, and Yarn parsers |
| Non-JSON registry response | A 200 whose body is not a JSON object warns with the package and the start of the body, then records the single package via `unresolved_package`; PIP also does so when the payload has no `info` object | `lib/soup/parsers/base.rb` in `parse_registry_json`, used by the Bundler, GHA, Importmap, NPM, PIP, SPM, and Yarn parsers |
| Non-2xx registry response | Warns with the status, URL, package, and truncated body built by `http_error_message`, then records the single package via `unresolved_package` so the scan continues; the run is not aborted. The only exceptions are the SPM and GHA parsers' rate-limit and bad-credentials responses (see the API rate limiting row), which are global conditions that would fail every remaining lookup identically | `lib/soup/parsers/base.rb` in `successful_registry_response` (used by the Bundler, Importmap, NPM, PIP, and Yarn parsers) and in `github_repository_response` (used by the SPM and GHA parsers), and `lib/soup/parsers/bundler.rb` in `rubygems_response` |
| Unsupported lock file format | Raises `UnsupportedFormatError` for a `package-lock.json` below `lockfileVersion` 2 and for a `yarn.lock` that is not Yarn v1 | `lib/soup/parsers/npm.rb`, `yarn.rb` in `parse` methods |
| Malformed manual entries file | Raises `InvalidLockfileError` when the file is not a JSON array or an entry lacks a non-empty `package` | `lib/soup/parsers/manual.rb` in `parse` method |
| Malformed action or workflow file | Raises `InvalidLockfileError`, naming the file, when a file scanned by `--gha` is not valid YAML | `lib/soup/parsers/gha.rb` in `load_workflow` method |
| Missing Gradle build script | Raises `InvalidLockfileError` when neither `build.gradle` nor `build.gradle.kts` sits alongside the lock file | `lib/soup/parsers/gradle.rb` in `read_main_gradle_file` method |
| Missing Swift manifest | Raises `InvalidLockfileError` when no `Package.swift`, Tuist `Dependencies.swift`, or enclosing `project.pbxproj` can be resolved for a `Package.resolved` | `lib/soup/parsers/spm.rb` in `parse` / `read_main_swift_file` methods |
| Maven source unreachable | An unreachable Maven repository is skipped (warned) and the lookup falls through to the next repository; the scan is not aborted | `lib/soup/parsers/gradle.rb` in `fetch_pom`, via `BaseParser#registry_response` |
| Missing package metadata | Warns and records the single package via `unresolved_package`, so the scan continues with the remaining packages | Gradle, SPM, and GHA parsers; `lookup_npm_registry_version` in `lib/soup/parsers/base.rb`, used by the Importmap, NPM, and Yarn parsers |
| Registry outage for an already-recorded package | The unresolved entry keeps the license, description, and website a previous run recorded, restored from `.soup.json` and only when the cached entry pins the same version, so an outage cannot silently downgrade a verified component to `NOASSERTION` | `lib/soup/application.rb` in `apply_cached_metadata` / `restore_unresolved_metadata` methods |
| Missing required IEC 62304 fields | Raises `MissingMetadataError` in `--no_prompt` mode, prompts user otherwise; a cache entry lacking a field and a blank or whitespace-only prompt answer are both treated as missing, so they raise `MissingMetadataError` rather than `NoMethodError` | `lib/soup/application.rb` in `prompt_missing_field` / `ensure_metadata_complete!` methods |
| Partial execution failure | Persists only fully verified packages via the `ensure` block, merged over the existing cache, so progress is not lost and previously recorded IEC 62304 evidence is never blanked; the published markdown register is left untouched rather than truncated | `lib/soup/application.rb` in `execute` / `save_partial_state` methods |
| Unhandled exceptions | Displays error message and the top frames of the backtrace; full backtrace shown only when `ENV['DEBUG']` is set | `bin/soup.rb` top-level rescue |

### Security Controls

| Control | Description | Implementation |
| :--- | :--- | :--- |
| ReDoS prevention | Uses non-backtracking regex pattern for markdown sanitization | `lib/soup/application.rb` in `markdown_cell` method |
| HTML entity sanitization | Uses Nokogiri to decode HTML entities in descriptions | `lib/soup/application.rb` in `sanitize_markdown_description` method |
| License compliance | Validates all dependencies against approved license list | `lib/soup/application.rb` in `validate_license` method |
| Scan scope restriction | Excludes untracked `node_modules/` and `vendor/` files from the lock file glob, so downloaded third-party trees are never traversed as if they were the project, while lockfiles committed there still reach the register; the same test also gates the `--gha` file list. soup's own `git ls-files` call is scoped with `-c safe.directory=<scanned dir>` (never `*`) and `-c core.fsmonitor=false`, and runs without a shell | `lib/soup/application.rb` in `excluded_path?`, called from `detect_packages` and `parse_github_actions` |
| API token handling | Uses environment variable for GitHub token, never logged | `lib/soup/parsers/base.rb` in `github_repository_response` method |
| Container image scanning | Deliberately not performed on the built image; see [Container Image Scanning](#container-image-scanning) | `.github/workflows/build.yml` (`trivy`, `hadolint`, `Docker Build` jobs) |

### Container Image Scanning

The Docker image published to Docker Hub is deliberately **not** vulnerability-scanned (for example with Trivy in `image`
mode), neither on pull requests nor at publish time. This is a recorded decision, not a gap, and code reviews should not
raise it as a finding.

What the project controls is already checked on every pull request:

- **Ruby dependencies:** the `trivy` job in `.github/workflows/build.yml` scans the repository, including `Gemfile.lock`.
  The image installs exactly those locked gems (`bundle config set --local frozen true`), so an image scan would report
  the same gem findings
- **Dockerfile:** `hadolint` and Trivy's misconfiguration scanner check it
- **Image build:** the required `Docker Build (amd64)` and `Docker Build (arm64)` jobs build the image without publishing
  it, so a Dockerfile, apt or bundler regression fails the pull request instead of the release tag

An image scan adds only findings in the `ubuntu:26.04` base image and the distribution packages layered on it. The
project cannot fix those: they are resolved when Canonical publishes a rebuilt base image. When this was evaluated in
September 2026 (soup#443), every fixable HIGH finding was in `/usr/bin/pebble`, a Go binary Canonical ships unpackaged in
the base image and that soup never runs, and the latest 26.04.1 base still carried it. As a required check, an image scan
would block every pull request on upstream release timing without pointing at anything the project can change.

### Operational Controls

| Control | Description |
| :--- | :--- |
| Exit codes | Defined exit codes for success (0) and error (1) |
| Cache persistence | User-entered metadata cached in `.soup.json` to avoid re-entry |
| CI/CD mode | `--no_prompt` flag for non-interactive execution |
| Unattended defaults | `--auto_reply` fills missing metadata with the lowest risk level and `Dependency` instead of prompting |
| Debug diagnostics | `DEBUG` environment variable prints the full backtrace on an unhandled error |
| HTTP tuning | `SOUP_HTTP_TIMEOUT` and `SOUP_HTTP_MAX_RETRIES` override the request timeout and retry count for slow proxies or rate-limited mirrors |
| Selective parsing | Skip flags allow excluding specific package managers |
| Folder exclusion | `--ignored_folders` allows excluding directories from scanning |
| Vendored coverage gate | `--vendored_globs` fails the run when a committed vendored file has no SOUP entry |
| Manual SOUP entries | `--manual_file` declares vendored/proprietary components with no registry source |
