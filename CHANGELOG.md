# Changelog

All notable changes to zdoc are documented here. Version numbers follow the Zig
toolchain the binary is built against (currently 0.17.x).

## 0.17.1

### Added

- `zdoc wiki [dir]` builds a Markdown wiki tree (defaults to `wiki/`) with the
  same engine as `zdoc docs`.
- `[[Page]]` / `[[Page|label]]` wikilinks and page backlinks in docs, wiki, and
  ebook trees.
- `zdoc portal [dir]` builds the landing (`zine.ziggy`, including
  `content/blog/`), an optional sibling `blog/zine.ziggy`, plus `docs/`,
  `wiki/`, and `book/` into one `public/` tree with `/blog`, `/docs`, `/wiki`,
  and `/book` URL prefixes — the layout `zdoc init` writes.
- Shared `paths` helpers so `--output` stays absolute across `chdir` inside
  site / docs / ebook / portal.
- `titles` helpers so portal can name docs from `zine.ziggy` and the book from
  the cover H1 without extra flags.
- `portal-fixture` and `docs-fixture` are part of `zig build test`.
- `fatal.usage` for `--help` (clean exit 1; no debug panic).
- `ZDOC_DEBUG_TRACE=1` restores a debug stack dump on `fatal.msg`.
- GEO for docs / wiki / ebook: `llms.txt` beside `sitemap.xml`, per-page
  `TechArticle` JSON-LD via `$page.jsonLd()`, and optional `host` /
  `description` keys in `.zdoc-theme/site.yaml`.
- Ebook layouts also emit JSON-LD; `llms.txt` section headings are Docs /
  Wiki / Book. Live preview without `zine.ziggy` prefers `docs/`, then
  `wiki/`, then `book/`. `zdoc init` writes sample `site.yaml` under
  `docs/`, `wiki/`, and `book/`.
- Default `robots.txt` (Sitemap + `/llms.txt` note) when the tree does not
  already provide one via `static/`.
- `$site.llmsTxt()` and a `<link rel="alternate">` in the built-in theme so
  pages advertise the LLM instructions file.

### Changed

- Debug banner says ZDOC (not ZINE). Help text documents the portal command.
- Snapshot tests no longer delete golden HTML at configure time (`zig build`
  alone used to `rm -rf tests/*/snapshot/`).
- Worker pool is re-entrant: `portal` can run site then docs then ebook in one
  process. Failed queue puts and serve rebuild locks report via `fatal.msg`
  instead of `unreachable`.
- README notes that a missing `HOMEBREW_TAP_DEPLOY_KEY` lets the release job
  succeed without bumping the Homebrew formula.

### Fixed

- `zdoc --help` / command `--help` no longer panic in debug builds.
