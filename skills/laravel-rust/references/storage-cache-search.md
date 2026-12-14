> Verified against the laravel-rust 0.3.0 crate docs (`docs/`) and https://laravel.com/rust/docs on 2026-12-14 — re-verify before relying on signatures if the project pins a different 0.3.x.

# Files, cache, Redis, search, feature flags, HTTP client

Official guides: `filesystem`, `cache`, `redis`, `search`, `feature-flags`, `http-client`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Absolute paths, `..` segments, or backslashes in disk paths. ✅ Relative to the disk root; rejected with `storage::InvalidPath`.
- ❌ `storage::get` on a huge file. ✅ It buffers into memory and rejects files over 8 MiB with `storage::TooLarge` — use `get_with_limit` or `read_stream`.
- ❌ Expecting a read-through disk to fall back when the primary read fails. ✅ Fallback only when the primary **lacks** the file.
- ❌ Assuming the cache backend must be reachable at boot. ✅ A store connects on its first read/write; keep it that way.
- ❌ Editing an S3 temporary URL's hostname. ✅ It breaks the signature; download URLs can't upload and upload URLs can't download.
- ❌ `features = ["search"]` alone. ✅ Also needs a database driver feature; `#[search]` on a non-text field or the model key is a compile error.
- ❌ Renaming the user type while feature values are stored. ✅ Values live under `User|42` (type name + ID) — renaming orphans them.
- ❌ `FEATURE_STORE` naming an unregistered store. ✅ The app refuses to boot; the `database` store fails on first check without its table.
- ❌ Installing a second rustls crypto provider after boot. ✅ Building the app installs `ring` unless one exists — install another in `main` before start.
- ❌ `client::get` and assuming a 404 is an error. ✅ Non-2xx still returns `Ok(response)`; use the error-handling helper to turn them into errors.

## Filesystem

```rust
use laravel::prelude::*;
use laravel::storage;

pub async fn store() -> laravel::Result<Redirect> {
    storage::put("reports/monthly.csv", "name,total\nTaylor,42\n").await?;

    Ok(Redirect::back())
}

storage::disk("s3")?.put("reports/monthly.csv", "..").await?;
```

Top-level functions use the default disk (`FILESYSTEM_DISK`); `storage::disk(name)` picks
another. Paths are relative to the disk root — `reports/monthly.csv` on `local` is
`storage/app/private/reports/monthly.csv`.

| Call | Does |
|---|---|
| `storage::put(path, contents)` | Write (atomic on local disks) |
| `storage::get(path)` / `get_with_limit(path, bytes)` | Read bytes |
| `storage::json::<T>(path)` | Read and deserialize |
| `storage::read_stream(path)` | Stream chunks (`stream.try_next()`) |
| `storage::exists(path)`, `missing`, `size`, `last_modified` | Metadata |
| `storage::delete(path)`, `copy`, `move_to`, `make_directory` | Mutations |
| `storage::files(dir)`, `all_files(dir)`, `directories(dir)` | Listing |
| `storage::download(path)`, `response(path)` | HTTP download / inline (HEAD + range) |
| `storage::url(path)`, `temporary_url(path, dur)`, `temporary_upload_url(..)` | URLs |
| `storage::fake()` | Test disk generating unsigned URLs under the app URL |

On-demand disks: `storage::build(LocalDisk::new("/var/imports"))?` — not HTTP-mounted and cannot
generate URLs (downloads still work). On-demand S3 disks generate both public and temporary URLs.

Local files are mode `0644` on public disks and `0600` elsewhere; the `.laravel-storage-` prefix
is reserved.

## Cache

```rust
use laravel::cache;

let users: u64 = cache::remember("users:count", 10.minutes(), async || {
    User::query().count().await
})
.await?;
```

| Store | Storage |
|---|---|
| `memory` | Per-process, for the process's lifetime (used when `CACHE_STORE` is unset) |
| `database` | A shared table (see the guide for its migration) |
| `redis` | A Redis server |
| `failover` | `database` then `memory` |
| `discard` | Stores nothing |

| Call | Does |
|---|---|
| `cache::get::<T>(key)` | `Option<T>` |
| `cache::put(key, &value, ttl)` | Store |
| `cache::remember(key, ttl, \|\| async { .. })` | Read or compute and store; errors propagate without caching |
| `cache::remember_forever`, `put_forever` | No expiry |
| `cache::pull::<T>(key)` | Read and remove |
| `cache::many([keys])` | Several values, same order |
| `cache::has(key)`, `forget(key)`, `flush()` | Presence / removal |
| `cache::increment(key, n)`, `decrement` | Counters |
| `cache::lock(key)` | Atomic lock shared by every process on the store |
| `cache::store("reports")?.remember(..)` | Named store |

Concurrent misses each run the closure — coordinate with an atomic lock when the work must run
once. Stale-while-revalidate exists for serving a stale value while refreshing.

## Redis

```rust
use laravel::redis::{self, Commands};

redis::set_ex("user:1:name", "Taylor", 1.minute()).await?;
let name = redis::get("user:1:name").await?;
let visits = redis::connection("cache")?.incr("visits", 1).await?;
```

Named connections come from `config.redis`; looking one up never opens it — the first command
does. `Connection` runs any command from the `client` crate (typed `Commands`, pipelines,
scripts). TLS uses rustls.

## Search

```rust
use laravel::model::model;
use laravel::search::Searchable;
use laravel::time::Timestamp;

#[model(searchable)]
pub struct Post {
    pub id: i64,
    #[search]
    pub title: String,
    #[search(full_text)]
    pub body: String,
    #[search(filterable)]
    pub published: bool,
    #[search(filterable, sortable)]
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

impl Searchable for Post {}

let posts = Post::search(terms)
    .filter(Post::published.eq(true))
    .limit(15)
    .get()
    .await?;
```

Marks: `#[search]` text, `#[search(prefix)]` starts-with, `#[search(full_text)]` ranked long
text, `#[search(weight = 3)]`, `#[search(filterable)]`, `#[search(sortable)]`. A `#[search]` mark
on a non-text field, on the model's key, or on an `embedding` field is a compile error.

`Post::search(terms)` returns a `Query` accepting the same `filter`, `order_by`, `latest`,
`oldest` as a model query, plus `get`, `paginate`, and relationship loading.

| `SEARCH_ENGINE` | Needs |
|---|---|
| `database` (default) | Nothing — runs `LIKE` + full-text indexes on the model's table |
| `discard` | Nothing — indexes and searches nothing |
| `meilisearch` | `MEILISEARCH_HOST` (default `http://localhost:7700`), `MEILISEARCH_KEY` |
| `typesense` | `TYPESENSE_HOST`, `TYPESENSE_PORT`, `TYPESENSE_PROTOCOL`, `TYPESENSE_API_KEY` |
| `turbopuffer` | `TURBOPUFFER_API_KEY`, `TURBOPUFFER_REGION` |

Index sync happens after each `create!`/`update!`/`delete` commit — inline, or queued with
`SEARCH_QUEUE=true`. `search::sync` forces it for query-builder writes, `search::without_syncing`
skips it. `search:import` and `search:flush` fill and empty an index.

Semantic search declares embeddings in `#[model(..)]`, keeps them in an unmapped `embedding`
column, and supports hybrid (keyword + meaning) queries.

## Feature flags

```rust
// src/features.rs
use laravel::feature::flag;
use laravel::lottery::Lottery;

use crate::models::User;

#[flag]
pub fn new_api(user: &User) -> bool {
    user.is_staff || Lottery::odds(1, 100).draw()
}
```

The function runs once per scope on the first check and the result is stored, so a lottery draw
happens once and sticks. `#[flag]` generates a unit struct with the function's name — pass it when
checking, and reference it through the module (`features::new_api`) because a bare `let new_api`
binds the struct.

```rust
use crate::features;

let active = user.features().active(features::new_api).await?;
```

`#[flag(name = "new_api")]` preserves the stored name across a rename — renaming without it
orphans existing rows.

| Call | Checks |
|---|---|
| `user.features().active(flag)` | Per-user (every `Authenticatable` has `HasFeatures`) |
| `feature::active(flag)` | Application-wide |
| `feature::guest(flag)` | Visitors |
| `RequireFeature` middleware | Guards a route |
| `ShareFeatures` | Shares a user's features with templates |
| `feature::fake()` / `fake_using(..)` | Pin values in tests |

`FEATURE_STORE` names the store; the `database` store's table (`laravel::feature::table!()`) must
exist before the first check. Migrate before checking, and prefer `feature::fake()` over
`Lottery::fix` when `ShareFeatures` runs.

## HTTP client

```rust
use laravel::http::client;

let response = client::get("https://example.com/users").await?;
```

Start with `get`, `post`, `put`, `patch`, `delete`, or `head`, chain options, and await. Awaiting
sends the request and buffers the body. **Non-2xx statuses still return `Ok(response)`** — `?`
only fails when the request couldn't be sent or timed out.

| Method | Returns |
|---|---|
| `status()` | `StatusCode`, compares with integers (`== 404`) |
| `successful()`, `redirect()`, `failed()`, `client_error()`, `server_error()` | `bool` |
| `header("x-name")`, `headers()` | Header value / map |
| `url()` | Final URL after redirects |
| `bytes()`, `text()` | Body (`&Bytes` / `&str`), synchronous since already buffered |
| `json::<T>()` | Deserialized body |

Options include `timeout`, `retry`, headers, query parameters, JSON/form bodies, bearer/basic
auth, and a per-request client. Use `task::spawn` rather than `tokio::spawn` so a spawned task
inherits the HTTP client context.

Guides: <https://laravel.com/rust/docs/filesystem> ·
<https://laravel.com/rust/docs/cache> ·
<https://laravel.com/rust/docs/redis> ·
<https://laravel.com/rust/docs/search> ·
<https://laravel.com/rust/docs/feature-flags> ·
<https://laravel.com/rust/docs/http-client>
