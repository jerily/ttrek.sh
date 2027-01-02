# Package registry and search

[Documentation](readme.md) · [Project overview](../README.md)

The public package catalog lives independently in
[jerily/ttrek-registry](https://github.com/jerily/ttrek-registry).
CodeBuild runs `ttrek sync` into `build/public-registry` before installing
dependencies. The private registry supplies build tools, followed by this public
checkout for public packages. Website sync and dashboard refresh use
`ttrek-web-git` to clone the public registry over HTTPS at depth 1. Both read
recipes, scripts and patches from the same commit and remove the temporary
bare repository after reading it.

Recipes carry a top-level `description`, optional `tags`, project `url`, and SPDX `license` string.
The package overview shows the latest version's description, HTTP(S) project link, and license when present.
It also displays publication dates, download totals by OS/architecture, and cached
counts of machines downloading recipes or reporting install attempts. The
[Package Tracker](package-tracker.md) provides New, Recently Updated, Popular,
and Trending rankings at `/packages/tracker`, with a summary on `/packages`.

Both `task_refresh_registry` and `task_sync_website` store one row per version
in `packages`. It contains `description`, `url`, `license`, JSON `tags` and
`languages`, and the recipe JSON with its original script references and
arguments. Package names are stored in `package_names`. The `package_files`
table stores the bytes of each referenced script and each `.diff` patch once
per `(pkg_id, filename)`. Multiple commands can share a file without duplicating
its contents in the recipe. Single and batch requests read the recipe and
its files together, expand scripts and return base64 patch bytes.

Schema upgrades belong to `task_initdb_website`, independently of synchronization. Repeated imports
update changed metadata without replacing package IDs or installation history;
unchanged rows are not rewritten. Missing descriptions/URLs/licenses preserve existing values and
default to empty strings for new packages. Missing tags become an empty array.
The `listed` flag separates current recipes from telemetry-only names and withdrawn
versions without deleting installation history. Changes replace a version's recipe,
dependencies, scripts and patches in place; removed versions disappear from every
public page and API. Republication reuses the original row and ID. There is no
per-recipe revision history. The import and search publication commit together;
failed imports leave the previous database publication intact.
Old telemetry backups remain restorable;
run registry sync after restoring an older backup to repopulate the published catalog.

After `::telemetry::connect $settings` and an explicit `::telemetry::initdb`
when provisioning is needed, imports can include multiple local registries:

```tcl
::telemetry::sync_registry_metadata /path/to/ttrek-registry /path/to/private-ttrek-registry
```

Duplicate name/version pairs are rejected before writing. Private recipes are
imported only when their directory is explicitly supplied.

## Update package recipes

Publish package changes in `jerily/ttrek-registry`, then choose
**Account → Admin dashboard → Refresh Registry**. The action requires
`admin_dashboard.manage` and `git.sync`. Add `git.sync` to any custom admin
permission list and run `task_sync_access` or `site.setup` after deployment.
Locally, run `ttrek run -script sync-access-local`.

The deployed Lambda queues `task_refresh_registry`. Check its `patch_task_end`
log for completion. The direct server and local Lambda run it synchronously.
The task publishes recipes and search together and leaves wiki, blog and
Package Tracker data alone. Use `task_sync_website` to include content changes.
See [deployment](deployment.md#explicit-website-patch-tasks).

Both modes connect without provisioning or importing data. On upgrade, run
`site.setup`, or run `task_initdb_website` before `task_refresh_registry` to
create and populate `package_files`. After initialization, old inline scripts and
patches remain readable until the first refresh replaces them. Locally, use
`initdb-local` and `sync-local`. All public catalog
pages and registry APIs read the database. The old `[registry] directory` setting
is no longer used. The standalone source build keeps its own fixed Tink patch
inputs under `devops/patches/`.

Recipe scripts use file references, for example
`"scripts": {"demo": {"file": "demo.sh"}}`. Synchronization validates these UTF-8 files.
The API returns script strings for installed-script caching.
Only regular files directly in the recipe directory
are accepted; paths and symbolic links are rejected. Optional `args` are resolved
into literal shell arguments before runtime arguments. Inline scripts remain
accepted for compatibility. Missing referenced files fail the whole sync.

With an explicit package, for example `{"package":"<self>","file":"bin/demo"}`,
synchronization stores the reference and its optional arguments. At run time
ttrek resolves the path inside the installed package that declared the script.
A literal package name selects that installed package's versioned directory.

Registry recipes use `if: "+static"` for optional static build settings.
Enable them with `ttrek gen-script -static` or `useFlags: ["+static"]` in the project.
Without the flag, recipes keep their normal defaults.
Static Tcl extensions are intended for embedding, not `package require` loading.

## Batch requests

`GET /registry/batch/capabilities` advertises `{"batch":1,"recipeChecksum":1}`. A client can send up
to 64 names to `POST /registry/batch/packages` for version maps or existence
checks. After resolving dependencies, it can send exact name/version pairs and a
platform to `POST /registry/batch/plan`. Each item selects a build recipe, language labels, or the `recipeChecksum`
field. The checksum selector returns a digest for pinned recipes and JSON null
for recipes without an archive pin. Missing items have the value `false`. The request schemas are
in `schemas/registry-packages.json` and `schemas/registry-plan.json`.

A response containing multiple items that exceeds 2 MiB returns HTTP 413 so the
client can split it. Only successfully served recipes increment download counts.
`POST /telemetry/collect/batch` accepts up to 64 install outcomes using the same
environment identification as the individual telemetry endpoint.

Filter application logs on `event = "legacy_package_request"` to count individual
version, language, recipe, and install-outcome requests by `route`. Each JSON
entry includes the requested package and any version or platform in the path.
Clients that send a `ttrek/X.Y.Z` user agent also supply the `client_version` field.

## Recipe search

`GET /registry/search?q=web` returns JSON objects with `name`, `description`, `tags`, `languages`, and
`match`. Ranking: exact name, prefix, substring, literal description, literal tag,
name typo, description typo, tag typo. Ties prefer fewer edits, greater query-trigram coverage, less
unmatched name text, then name. `distance` is omitted for prefix/substring name
matches; `coverage` is shared/total unique query trigrams for description hits.
Tag hits use `field: "tags"` with the existing `description` or `description-fuzzy`
match value so older CLI clients can still consume the results.

`GET /registry/autocomplete?q=web` returns up to eight `{name, description}`
objects with the same ranking and validation. Both endpoints read the database catalog. `GET /search?q=web` shows 24 matches at a time in relevance order. Load more repeats the search with the same
`q` and language filter, starting after the package named by `after`. If that package no longer
matches, the page offers a fresh search.

`/packages` browses
packages alphabetically, 24 per page. Scrolling or selecting **Load more** appends the next group of packages. The control
links directly to the next page (for example, `/packages?after=tjson`) and preserves the
language filter, so crawlers and browsers without JavaScript can follow it.
The home and registry pages share an accessible search form with
keyboard navigation and a 200 ms `throttle-debounce` throttle. Pending lookups
are cancelled and stale responses ignored. Normal form submission works without
JavaScript, including when suggestions are unavailable.

Matching ignores ASCII case. Queries accept 1–255 ASCII letters, digits, spaces,
`.`, `_`, `+` and `-`, excluding empty queries, `.` and `..`. Encode literal `+`
as `%2B`. Invalid queries return 400; no matches returns `[]`. Queries of at most
three characters allow one edit, longer queries two. Description and tag suggestions
require a shared trigram and a verified substring distance; below three
characters descriptions and tags match literally. Tags are searched individually.

Search is a two-step operation. Workers rank matches using cached native indexes,
then fetch display metadata from the package tables only for those matches.
Autocomplete limits the ranked names to eight before fetching metadata. Package
listings and overviews read the database directly and do not load search indexes.

`task_sync_website` builds both indexes after importing the catalog, and commits
the catalog and complete snapshot together. The singleton `registry_search_snapshot`
row has separate binary `names` and `descriptions` columns (SQLite BLOB / PostgreSQL
bytea), a JSON `mapping` of names and document-to-package/version/field references,
format version, input fingerprint, and payload revision. It does not duplicate the
full catalog, descriptions, tags, or URLs in JSON. The native trigram index already
contains the searchable text. Unchanged search inputs, including URL-only edits,
skip rebuilding and publication. Publishers serialize on the singleton row.

Workers start with unloaded caches. The first search fetches the complete snapshot;
warm searches check only its revision and fetch blobs only when it changes. Native
loaders restore the structures without index construction. Validation covers the
format, checksum, mapping, document count and indexed names before both indexes
and their mapping replace the active generation. The fetched payload supplies its
own revision, even when publication races with the initial check.

Metadata retrieval validates the worker's revision within a consistent database
transaction (repeatable-read on PostgreSQL). Readers can keep using the committed
generation while a sync prepares its replacement. If publication occurred after ranking, search refreshes and retries
(up to three attempts). Failed refreshes log a diagnostic and retain the last good
indexes. They may serve requests only while the database still confirms that
revision; otherwise search returns 503 with `Retry-After: 30` and `Cache-Control:
no-store`. There is no request-time rebuild or full-catalog fallback. Keeping the
indexes cannot make unavailable database metadata available.

Use `task_publish_search` to publish directly edited database search fields without
reimporting recipes. This explicit maintenance task forces reconstruction, so it
also repairs a damaged snapshot with an unchanged input fingerprint.
Names, descriptions, tags and listing changes need publication;
display-only fields such as URLs remain immediately visible without rebuilding.
For atomic database maintenance, acquire `::telemetry::lock_search_snapshot` before
editing inside `::telemetry::transaction`, then call
`::telemetry::publish_search_snapshot` before committing. Requests never scan
recipe files or load `etc/search-index.json`. Each direct-server worker and Lambda
interpreter uses its own database connection, shared with telemetry and content.

All version descriptions and tags are indexed, with one result per package.
Description hits display the matched text; name and tag hits use the first nonempty
description in alphabetical order. Overviews use the latest published version's
metadata. Missing descriptions and tags are allowed. Tags are optional arrays of
nonempty, single-line strings of at most 255 UTF-8 bytes. Overviews and result cards
omit the tag list when no tags are present.

`ttrek run -script build-search` remains an optional offline snapshot helper for
registry inspection and regression tests. It defaults to the sibling
`../ttrek-registry` checkout; an explicit directory can be passed as its first
argument. Its output is not used by the website;
normal builds and Lambda packaging no longer require it.
The helper now writes format 3; regenerate older offline artifacts before loading
them with the new codec.

The recipe API returns the selected version's `scripts` object together with
its dependencies, build instructions, USE flags and patches. Both registry
endpoints omit recipe devDependencies, following npm semantics: development
dependencies are installed only for the root project. Missing scripts
are represented as an empty object. Script bodies remain JSON strings; the
website does not execute them. The CLI saves them with the installed package
for offline `ttrek run -package PACKAGE -script NAME` and
`ttrek scripts -package PACKAGE ls|describe` commands.

Programming languages use the latest version on package overviews, search results,
and the `/packages` language filter. `Any` includes all packages; `Only TCL`
excludes C/C++ extensions, `TCL and C/C++` requires TCL and either C or C++
(or both), and `Only C or C++` excludes TCL. Version pages
show the selected version's metadata. Missing or empty arrays have no label.
`GET /registry/NAME/VERSION/languages` returns an array without counting a recipe
download; build recipe responses also include `languages`. Search and autocomplete
accept the same optional `language` filter: `tcl-only`, `tcl-c-cpp`, or
`c-cpp-only`. Omit it or leave it empty for `Any`.

After deploying this schema change, run `task_initdb_website` and then
`task_sync_website` to import the registry language arrays into the catalog.
