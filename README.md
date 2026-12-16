# metacpan-grep-front-end

<p align="center">
  <a href="https://grep.metacpan.org">
    <img src="src/public/static/images/grep-cpan-logo-flat.png" alt="grep::metacpan" width="340">
  </a>
</p>

<p align="center">
  <a href="https://github.com/metacpan/metacpan-grep-front-end/actions/workflows/testsuite.yml">
    <img src="https://github.com/metacpan/metacpan-grep-front-end/actions/workflows/testsuite.yml/badge.svg?branch=master" alt="Testsuite status">
  </a>
  <a href="https://github.com/metacpan/metacpan-grep-front-end/actions/workflows/lint.yml">
    <img src="https://github.com/metacpan/metacpan-grep-front-end/actions/workflows/lint.yml/badge.svg?branch=master" alt="Lint status">
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-GPL--3.0-blue.svg" alt="License: GPL-3.0">
  </a>
</p>

The web application behind [grep.metacpan.org](https://grep.metacpan.org): a regular expression
search over the source of every current release on CPAN.

It is a Perl / [Dancer2](https://perldancer.org) app with a plain HTML front end. There is no search
index and no crawler. The application runs `git grep` against a local checkout of
[metacpan-cpan-extracted][extracted] — every latest distribution unpacked into one git repository —
and shows the matches grouped by distribution,
with line numbers and syntax highlighting. A match is the real text of the file, so the results are
complete and trustworthy, and a query the server has never seen is answered on the spot.

CPAN authors use it to find out who calls an API, a variable or an idiom before they change it.
Security researchers use it to find a risky pattern across all of CPAN. The project started during
the work to remove `.` from `@INC`.

## Quick start

Requirements: `git`, `make`, and Docker with Docker Compose.

```bash
git clone https://github.com/metacpan/metacpan-grep-front-end.git
cd metacpan-grep-front-end
make
```

Then open <http://127.0.0.1:5010>. `make` does two things:

1. Clones [metacpan-cpan-extracted-lite][lite] next to this repository
   (`../metacpan-cpan-extracted-lite`), if it is not there yet. Production searches the full
   ~20 GB extract; this small one is enough to develop — never clone the full extract for
   development.
2. Builds and starts the `development` container (`make up`), which reloads when a file in
   `src/lib` or `src/bin` changes. Stop it with `Ctrl-C`.

## What you can search

From the one search form (and the same parameters on `/search` and `/api/search`):

| Parameter | Meaning | Example |
| --------- | ------- | ------- |
| `q` | the query: fixed string, or PCRE when it parses as one | `Mo::(has\|with)` |
| `qft` | only in files matching these patterns | `*.pm, *.t` |
| `qd` | only in distributions matching this pattern | `^App-.*` |
| `qifl` | ignore files matching these patterns | `ppport.h, /t/*` |
| `qci` | case insensitive | `1` |
| `qls` | list the matching distributions and files, without the code | `1` |
| `p` | page number | `3` |

Two checkboxes add filters: *Perl files only*, and *common exclude rules* (`default-excludes=1`),
which drops tests, metadata, licences and other non-code files. The list of excluded patterns lives
in `src/config.yml` and is kept in sync with `src/public/javascripts/grepcpan.js` by a test.

Add `/api` to any URL for the same results as JSON:
<https://grep.metacpan.org/api/search?q=test&qd=&qft=>. The
[API page](https://grep.metacpan.org/api) documents the output format.

## How a search runs

1. The route in `src/lib/grepcpan.pm` takes the query parameters and sanitises them
   (`_sanitize_search` strips newlines and NULs, keeps everything else).
2. `_get_git_grep_flavor` picks `--fixed-string` or `-P`, and `_validate_pcre_pattern` rejects an
   invalid PCRE before grep runs.
3. `_get_match_cache` looks for a cached result (Sereal and raw files under `var/tmp/` of the app
   directory, keyed on the MD5 of the git command).
4. `run_git_cmd_limit` forks a child that runs `git grep -l` and streams the file list back through
   a pipe, while a `flock()` on numbered slots caps the number of concurrent greps. The parent
   reads what it needs, then sends `USR1`; the child detaches with `setsid()` and keeps writing the
   cache in the background.
5. Pagination picks the files of the current page; `_do_search` runs `git grep -C` on those files
   and parses the blocks the templates render.

A query new to the server is slow; a repeated one comes from the cache. Bump
`grepcpan.cache.version` in `src/config.yml` to invalidate every cache.

## The four repositories

| Repository | Role |
| ---------- | ---- |
| [metacpan-grep-front-end][fe] | this web application |
| [metacpan-grep-builder][builder] | refreshes the extracted CPAN from a CPAN mirror |
| [metacpan-cpan-extracted][extracted] | all of CPAN unpacked in one git repository; production searches it |
| [metacpan-cpan-extracted-lite][lite] | a small extract, for development and for CI |

[fe]: https://github.com/metacpan/metacpan-grep-front-end
[builder]: https://github.com/metacpan/metacpan-grep-builder
[extracted]: https://github.com/metacpan/metacpan-cpan-extracted
[lite]: https://github.com/metacpan/metacpan-cpan-extracted-lite

## Development

```bash
make test          # full test suite in Docker
make bash          # shell in the running container, then: prove -l -Ilib -r -v t
make design-system # copy design-system/ runtime files into src/public/
```

Inside the container, or on the host when the dependencies are installed, a single file runs with
`prove -l -Ilib -v t/GrepCpan-Grep-sanitize-search.t`. A template-only test such as
`src/t/last-search-xss.t` also runs outside Docker, from the repository root, with
`prove src/t/<file>.t`.

The suite is `Test2::Suite` under `src/t/`, run by `prove`. Fixtures use `File::Temp`; a git
repository is mocked with `git init`, `git add`, `git commit`. Every bug fix carries a test that
fails before the fix.

Style: `perltidy` (version 20250311) with `.perltidyrc`, `perlcritic` with `.perlcriticrc`. Tidy a
file you change — `perltidy --profile=.perltidyrc -b -bext=/ <file>` — CI refuses a file that was
tidy on `master` and is not now. Perl is 5.36+, every sub uses signatures, objects use
`Simple::Accessor` (no Moose, no Moo). JavaScript is vanilla, and templates are Template Toolkit
with `<% %>` tags.

A change a user can see starts in `DESIGN.md` (the source of truth) and `design-system/`, never in
`src/public/design-system/` — that copy is generated by `make design-system`. The
`/impeccable` skill reviews such pages: `/impeccable critique <page>`, `/impeccable audit <page>`.

See [AGENTS.md](AGENTS.md) for the full instructions for humans and AI agents, and
[AI_POLICY.md](AI_POLICY.md) for how this project uses AI.

## Configuration

`src/config.yml` holds the application settings; the main ones:

- `grepcpan.gitrepo`: path to the extracted CPAN git repository.
- `grepcpan.maxworkers`: concurrent grep slots (`flock`-controlled).
- `grepcpan.timeout.user_search` (18 s) and `grepcpan.timeout.grep_search` (900 s).
- `grepcpan.limit.files_per_search` (60) and `grepcpan.limit.files_git_run_bg` (2000).
- `grepcpan.cookie.history_name` and `history_size`: the "your recent searches" cookie.

Each environment overrides what it needs in `src/environments/<env>.yml`
(`development`, `metacpan`, `production`, `production-docker`, `unit-tests`); to tweak your own
development setup, edit `src/environments/development.yml` or add an environment of your own.
Container settings come from `config/docker-compose.<env>.env` — that is where `HOST_PORT` (5010 in
development, 5055 in production) and the path to the CPAN extract are set. `.env` is a symlink to
one of those files, made by `make up`; it is secret-free and never holds a token.

## Deployment

A merge to `master` is a release. `.github/workflows/build-container.yml` builds and pushes the
container image, then
[update-deployed-tag](https://github.com/metacpan/metacpan-actions) points the production deployment
at the new tag; the site serves it a few minutes later. A pull request only runs the test suite and
the lint checks — merge only what you would ship today.

## Contributing

Fork the repository, push a branch to your fork, open a pull request. Commit messages and PR titles
follow [Conventional Commits](https://www.conventionalcommits.org/) with a lowercase subject —
`fix: escape the query`, not `Fix: Escape the query` — and CI checks the title. Every file,
comment, commit message and pull request is in English.

Please report a vulnerability **privately**, as [SECURITY.md](SECURITY.md) says — never in a public
issue or pull request.

## License

GNU General Public License v3.0 — see [LICENSE](LICENSE). Part of the
[MetaCPAN](https://github.com/metacpan/) family.
