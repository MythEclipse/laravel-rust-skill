> Verified against docs.rs/laravel-rust/0.1.1 on 2026-12-01 — re-verify before
> relying on signatures if the project pins a newer 0.1.x.

# Storage, cache, search & feature flags

Modules: `storage`, `cache`, `redis`, `search`, `feature`.

## Patterns ✅ / Anti-Patterns ❌

- ❌ Absolute paths, `..` segments, or backslashes in disk paths → `InvalidPath`.
- ✅ Paths relative to the disk's root; local operations never follow symlinks outside the root.
- ❌ Assuming a cancelled local operation stopped — once started, a directory deletion can finish after the caller stops waiting.
- ✅ Local writes replace the file only after every byte is written; S3/cloud uploads stream in 8 MiB parts (≤10,000, ≈78 GiB), aborted on failure — add a bucket lifecycle rule for crashed processes.
- ❌ Expecting a read-through disk to fall back when the primary has the file but the read fails.
- ✅ Fallback only when the primary lacks the file; a failed primary read fails.
- ❌ Booting depends on the cache backend — a store connects on its first read/write, so an unreachable database never stops boot; keep it that way.
- ✅ Pick stores by name: default from `CACHE_STORE`, others via `cache::store("reports")`.
- ❌ Editing an S3 temporary URL's hostname (e.g. to a CDN) — breaks its signature.
- ✅ Temporary download URLs can't upload and upload URLs can't download; S3 temporary URLs send the browser to the S3 endpoint.
- ❌ `features = ["search"]` alone — the `search` feature needs a database driver feature too.
- ✅ `features = ["search", "database-postgres"]`; `#[search]` on a non-text field, on the model's key, or on an `embedding` field is a compile error.
- ❌ Marking fields with unknown `#[search]` marks or marks on a model that isn't `searchable` — compile errors (`E0277`, `E0080`).
- ✅ `#[search]` text, `#[search(prefix)]` starts-with, `#[search(full_text)]` ranked long text, `#[search(weight = 3)]`, `#[search(filterable)]`, `#[search(sortable)]`.
- ❌ Renaming the user type with feature values stored — the store files values under `User|42` (type name + ID), renaming loses them.
- ✅ Within one request/command/`Application::scope`, checks for one scope reuse the first stored value.
- ❌ `FEATURE_STORE` naming a store no one registered → the application doesn't boot; the `database` store fails on first check if its table doesn't exist.
- ✅ Run migrations for the features table before the first check; pin test values with `feature::fake()` instead of `Lottery::fix` when `ShareFeatures` runs.
- ❌ Installing a second rustls crypto provider after boot.
- ✅ Building the app installs rustls's `ring` provider unless one is installed; install another (e.g. `aws-lc-rs`) in `main` before the application starts.

## API surface

`laravel::storage` — files live on named disks from `config.filesystems`; module functions use the
default disk (`FILESYSTEM_DISK`), `storage::disk("local")?` picks another → `Disk`:
`put(path, contents)`, `get(path)`, `download`, `response` (HEAD + single byte range), `url`,
`build` (an unmounted local disk; S3 disks from `build` still generate URLs), `fake()` (test disk
that still generates unsigned URLs under the application URL, e.g. `https://example.com/s3/avatar.png`).
Read-through disks (`config::filesystems::ReadThroughDisk`): writes go to the primary, deletes
touch the fallback first, URLs prefer whichever disk has the file — no copying.

`laravel::cache` — typed values in named stores; drivers `memory`, `database`, `redis`,
`failover`, `discard`, or custom via `Drivers::extend`. Module functions use the default store;
`cache::store(name)?` picks one; `cache::lock` gives an atomic lock shared by every process using
the store. `put(key, &value, ttl)`, `get::<T>(key)`, `store.remember(key, ttl, || async { .. })`.

`laravel::redis` — named connections from `config.redis`; `redis::connection("cache")?` →
`Connection` running any command of the `client` crate (typed `Commands`, pipelines, scripts).
Looking up a connection never opens it; the first command does. `redis::set_ex(key, value, ttl)`,
`redis::get(key)`. TLS uses rustls.

`laravel::search` — declare with `#[model(searchable)]`, mark fields with `#[search]` marks,
implement `Searchable` (empty impl is fine). `Post::search(terms)` → `Query` taking the same
`filter`, `order_by`, `latest`, `oldest` as a model query; returns models and paginators.
Sync after each `create!`, `update!`, `delete`, `destroy` commit, inline or queued with
`SEARCH_QUEUE=true`; `search::sync` syncs query writes, `search::without_syncing` skips;
commands `search:import` and `search:flush`. Embeddings are declared in `#[model(..)]` and kept in
an unmapped `embedding` column.

`laravel::feature` — a feature is a function marked `#[flag]` deciding the first value per scope;
the store keeps it so later checks read it back. `user.features().active(flag).await?` via
`HasFeatures` (every `Authenticatable` has it); free functions like `feature::active` check
application-wide flags; `feature::guest` for visitors; `RequireFeature` guards routes;
`ShareFeatures` shares a user's features with templates (checks every feature of the user's type
each request); `feature::fake()` / `fake_using` pin values in tests.

## Worked example

```no_run
# async fn example() -> laravel::Result<()> {
use laravel::storage;

let invoices = storage::disk("local")?;
invoices.put("invoices/paid.txt", "Paid").await?;
assert_eq!(invoices.get("invoices/paid.txt").await?, "Paid");
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/storage/index.html

```no_run
# #[derive(serde::Serialize, serde::Deserialize)] struct User;
# #[derive(serde::Serialize, serde::Deserialize)] struct Report;
# async fn generate_report() -> laravel::Result<Report> { Ok(Report) }
use laravel::cache;
use laravel::time::ToSpan;

# async fn example(user: User) -> laravel::Result<()> {
cache::put("user:42", &user, 5.minutes()).await?;
let user: Option<User> = cache::get("user:42").await?;

let report: Report = cache::store("reports")?
    .remember("monthly", 10.minutes(), || async { generate_report().await })
    .await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/cache/index.html

```no_run
# async fn example() -> laravel::Result<()> {
use laravel::prelude::*;
use laravel::redis::{self, Commands};

redis::set_ex("user:1:name", "Taylor", 1.minute()).await?;
let name = redis::get("user:1:name").await?;
let visits = redis::connection("cache")?.incr("visits", 1).await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/redis/index.html

```no_run
use laravel::model::model;
use laravel::search::Searchable;
use laravel::time::Timestamp;

#[model(searchable)]
pub struct Post {
    pub id: i64,
    #[search(weight = 3)]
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

# async fn example() -> laravel::Result<()> {
let posts = Post::search("rust").filter(Post::published.eq(true)).paginate(15).await?;
# Ok(()) }
```
https://docs.rs/laravel-rust/0.1.1/laravel/search/index.html

## Configuration

- Storage: disks from `config.filesystems`; default disk named by `FILESYSTEM_DISK`; local files
  mode `0644` on public disks, `0600` on others; the `.laravel-storage-` prefix is reserved.
- Cache: default store named by `CACHE_STORE`; custom stores via `Drivers::extend`.
- Redis: connections from `config.redis`; rustls TLS, `ring` provider installed at build.
- Search: `SEARCH_ENGINE` chooses the engine (`database`, the default, searches the model's
  table); `SEARCH_QUEUE=true` queues index syncs; `search:import` / `search:flush` fill and
  empty an index; the `search` feature requires a database driver feature.
- Feature flags: `FEATURE_STORE` names the store; the `database` store's table must exist before
  the first check.
