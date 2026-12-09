# soup [![Build](https://github.com/Cloud-Officer/soup/actions/workflows/build.yml/badge.svg)](https://github.com/Cloud-Officer/soup/actions/workflows/build.yml)

## Table of Contents

* [Introduction](#introduction)
* [Installation](#installation)
  * [Prerequisites](#prerequisites)
  * [Install from Source](#install-from-source)
  * [Install with Homebrew](#install-with-homebrew)
  * [Install with Docker](#install-with-docker)
* [Usage](#usage)
  * [Environment Variables](#environment-variables)
  * [Examples](#examples)
* [Contributing](#contributing)

## Introduction

The IEC 62304 standard requires you to document your SOUP, which is short for Software of Unknown Provenance. In human language,
those are the third-party libraries you’re using in your code. This tool helps produce that list and also check for any
software licenses that may be dangerous in commercial products. It is intended to be used in interactive mode and in
continuous integration (CI) pipelines.

The `risk` shall be interpreted like that:

* Low (can’t lead to harm)
* Medium (can lead to reversible harm)
* High (can lead to irreversible harm)

The `requirement` question/column is why you need this library in your project. Something like to handle request and
communication with the backend.

The `verification reasoning` question/column is why you selected this among all other choices. Something like most
popular and highest rated GitHub library for networking written in Swift.

The following package managers are supported:

* Bundler (Gemfile.lock)
* Composer (composer.lock)
* Gradle (buildscript-gradle.lockfile, gradle.lockfile)
* Importmap (config/importmap.rb)
* NPM (package-lock.json)
* PIP (requirements.txt)
* SPM (Package.resolved)
* Yarn (yarn.lock)

Note: CocoaPods (`Podfile.lock`) support is not currently implemented, so `Podfile.lock` files are skipped silently. It was originally removed because `cocoapods-core` requires `activesupport < 8` while this project declared `activesupport >= 7.1.0`. That unused declaration has since been dropped, so the version conflict no longer applies; reinstating CocoaPods support is tracked separately.

For Rails projects using importmap-rails, each `pin '<name>', to: '<https…>'` in `config/importmap.rb` is treated as a
third-party JavaScript SOUP entry; its npm package and version are derived from the CDN URL and looked up on the npm
registry. Non-http pins (local first-party assets, `@hotwired/*`, vendored `*.js`) are skipped.

Components that no package manager can resolve — vendored files committed to the repo and proprietary/commercial
components with no public registry entry — are declared in a manual entries file (default `config/soup-manual.json`), a
JSON array of objects with at least a `package` key (plus optional `language`, `version`, `license`, `description`,
`website`, `file`, and the verification fields). When `--vendored_globs` is set, the run fails if any file matching those
globs has no manual entry, so dropping a new vendored library into the repo cannot silently bypass the register.
When a manual entry has the same `<language>:<package>` key as a package found in a lockfile, the lockfile's version,
license, description and website win; the manual entry's `file` and non-empty verification fields are kept, so it still
satisfies `--vendored_globs`.

Lockfiles under `node_modules/` and `vendor/` are skipped unless git tracks them: a manifest committed under `vendor/`
(for example the `package-lock.json` of a vendored JavaScript build) is parsed, while downloaded `vendor/bundle`,
Composer, Go and `node_modules/` trees are not. Outside a git repository, or without the `git` CLI, every file under
those folders is skipped and a warning is printed. `--ignored_folders` still excludes a tracked file.

GitHub Actions are opt-in with `--gha`. Every `uses: <owner>/<repo>[/<path>]@<ref>` found in `action.yml`/`action.yaml`
files and `.github/workflows` becomes a `GHA` entry keyed by the lowercase `<owner>/<repo>`, with every ref the repository is used at
listed as its version and the license, description and website read from the GitHub API. Local (`./`) and `docker://`
references are skipped. Enable it for projects whose actions ship as the product, such as a composite actions repository.

The soup file is generated in `./docs/soup.md` and a cache file `.soup.json` is used to preserve previously entered
choices.

Entries in `.soup.json` are keyed by `<language>:<package>` (for example `Ruby:json` and `JS:json`), so packages that
share a name across ecosystems are all kept in the register. Older caches keyed by the bare package name are still read:
each entry is matched to its package using the `language` it recorded, and the file is rewritten with the new keys on
the next successful `--soup` run.

## Installation

### Prerequisites

* Ruby >= 4.0
* Bundler

These apply to a source install only; the Homebrew formula and the Docker image bring their own Ruby.

### Install from Source

Clone the repository, install the dependencies and run the executable directly:

```bash
git clone https://github.com/Cloud-Officer/soup.git
cd soup
bundle install
./bin/soup.rb --help
```

To make it available as `soup` from anywhere, symlink the executable into your path:

```bash
ln -s "$(pwd)/bin/soup.rb" /usr/local/bin/soup
```

### Install with Homebrew

The [Cloud-Officer/homebrew-ci](https://github.com/Cloud-Officer/homebrew-ci) tap ships a `soup` formula:

```bash
brew install cloud-officer/ci/soup
```

Verify the installation with `soup --help`.

### Install with Docker

The [ydesgagne/soup](https://hub.docker.com/r/ydesgagne/soup) image is built from this repository and published on every tag. It has `soup` on its `PATH`:

```bash
docker pull ydesgagne/soup
```

Mount the project you want to scan into the container and run `soup` against it:

```bash
docker run --rm -v "$PWD:/src" -w /src ydesgagne/soup soup --licenses
```

## Usage

Run `soup` in the root of the project.

Running `soup` with no flags is equivalent to `soup --licenses --soup` — both
license compliance checking and SOUP file generation are enabled by default.
Pass `--licenses` alone (or `--soup` alone) to opt into a single mode.

```bash
Usage: soup options

options
        --cache_file file            Path to cached file
        --exceptions_file file       Path to exception file
        --gha                        Include GitHub Actions referenced by uses: in action.yml files and .github workflows
        --ignored_folders ignored_folders
                                     Comma separated list of folders to ignore
        --licenses                   Check for open source licenses compliance
        --licenses_file file         Path to authorized licenses file
        --manual_file file           Path to manually-declared SOUP entries (vendored/proprietary components)
        --markdown_file file         Path to generated markdown file
        --no_prompt                  Do not prompt for missing information and fail immediately
        --skip_bundler               Ignore Ruby/Bundler/Gemfile/Gemfile.lock even if detected
        --skip_composer              Ignore PHP/Composer/composer.json/composer.lock even if detected
        --skip_gradle                Ignore Kotlin/Gradle/build.gradle/buildscript-gradle.lockfile/gradle.lockfile even if detected
        --skip_importmap             Ignore Rails/importmap config/importmap.rb even if detected
        --skip_npm                   Ignore JS/NPM/package.json/package-lock.json even if detected
        --skip_pip                   Ignore Python/PIP/requirements.txt even if detected
        --skip_spm                   Ignore Swift/SPM/Package.swift/Package.resolved even if detected
        --skip_yarn                  Ignore JS/Yarn/package.json/yarn.lock even if detected
        --soup                       Check for missing information and generate the soup.md file
        --vendored_globs globs       Comma separated globs of vendored JS files that must each have a manual SOUP entry
        --auto_reply                 Auto reply to questions prompt
    -h, --help                       Show this message

```

### Environment Variables

| Variable                | Required | Description                                                                                                                                                                                               |
|-------------------------|----------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `GITHUB_TOKEN`          | Optional | GitHub personal access token for SPM and `--gha` lookups. Required when processing many Swift packages or actions to avoid GitHub API rate limits. [Create one here](https://github.com/settings/tokens). |
| `SOUP_HTTP_TIMEOUT`     | Optional | Per-request HTTP timeout in seconds (integer >= 1). Defaults to `5`. Raise this on slow corporate proxies or rate-limited mirrors. Invalid values fail at startup.                                        |
| `SOUP_HTTP_MAX_RETRIES` | Optional | Number of retries (integer >= 0) on transient network faults (timeouts, resets, unreachable hosts, DNS/TLS failures, truncated responses). Defaults to `3`. HTTP 4xx/5xx are not retried.                 |
| `DEBUG`                 | Optional | When set to any value, print the full backtrace on an unhandled error instead of the first few frames.                                                                                                    |

The tool works without `GITHUB_TOKEN` for projects with no SPM dependencies that do not pass `--gha`. Otherwise,
unauthenticated GitHub API requests are limited to 60 per hour. Setting `GITHUB_TOKEN` increases this to 5,000 per hour.

### Examples

Only check for licenses.

```bash
soup --licenses
```

Generate soup and check for licenses but skip Bundler.

```bash
soup --skip_bundler
```

Only check if list of soup is completed without prompting.

```bash
soup --soup --no_prompt
```

## Contributing

We love your input! We want to make contributing to this project as easy and transparent as possible, whether it's:

* Reporting a bug
* Discussing the current state of the code
* Submitting a fix
* Proposing new features
* Becoming a maintainer

Pull requests are the best way to propose changes to the codebase. We actively welcome your pull requests:

1. Fork the repo and create your branch from `master`.
2. If you've added code that should be tested, add tests. Ensure the test suite passes.
3. Update the documentation.
4. Make sure your code lints.
5. Issue that pull request!

When you submit code changes, your submissions are understood to be under the same [License](LICENSE) that covers the
project. Feel free to contact the maintainers if that's a concern.
